import { cancelFxChildren, fxBudget, fxChildren, fxResult, type FxAdapter, type FxSelection } from "./fx.ts"
import type { PiAdapter } from "./pi-adapter.ts"
import { randomUUID } from "node:crypto"
import { execFileSync } from "node:child_process"
import { existsSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { PreAdmissionError, checkedRepositoryPath, checkedWorktree } from "./bridge.ts"
import { LANE_PUSH_PERMISSION } from "./lane-contract.ts"
import { cancelCommand, commandEnvironment, commandResult, commandSession, processStartTime, startCommand, type CommandRun } from "./command.ts"
import { codexAvailable, codexResult, codexSession, cancelCodex, startCodex } from "./codex.ts"
import { activeWorktreeOwner, claimWorktree, ensureWorktree, releaseWorktree } from "./worktree-lease.ts"
import { releaseOwnTerminalLease } from "./inspect.ts"
import { acquireLock } from "./session-lock.ts"
import { resolveSessionLocation, type SessionLocation } from "./session-location.ts"

import { DELEGATION, DEVIN_BRIDGE_DISABLED, isBridgeTier, type BridgeTier } from "./tier-policy.ts"
import { diagnoseGoModel } from "./optional-pi.ts"
import { devinPreflight } from "./devin-provider.ts"
import { changes, clearHarnessState, currentBranch, git, laneHead, outside, readStateDir, stateDir } from "./git.ts"
import {
  acceptanceClaim, attentionOf, fallbackNotice, fallbackSource, incompleteContinuation, inspectSession, observeExecution, piSteerReceipt, quota,
  runnerStatus, settledState, type Inspection, type InspectionDeps, type Known,
} from "./inspect.ts"
import { ExhaustionStore, type ExhaustedRoute, type RouteRef } from "./exhaustion.ts"
import {
  STEER_LIMIT, TURN_LIMIT_CONTINUATIONS, activatePi, activateProcess, admittingParentFrom, backendOf, decodeSession, encodeSession,
  executorOf, isSessionId, piFallbackPlan, processRun, processTarget, targetOf, transition, type AdmittedPlan, type PiFallbackPlan,
  type ProcessExecution, type ProcessTarget, type ExecutionPlan, type Session, type SessionOwner, type Target,
} from "./session.ts"
import { PI_RUN_DEADLINE_MS } from "./tier-policy.ts"
import type { Access, PlannedRun } from "./launch.ts"
import { assertBridgeEnabled, assertBridgeParent, bridgeDelegationEnabled, assertHarnessEnabled, harnessEnabled, piProviderEnabled, type HarnessSwitches } from "./harnesses.ts"
import { ROOT_PLANS, selectableRoutes, type CliExecutor, type CliPin, type PiSelection, type RootPlan, type SelectableRoute } from "./policy.ts"
import { parseScope, requiredText as required, type Scope } from "./scope.ts"
import { beforeDeadline, deadlineTimeout, steerCleanup, steerDeadline, SteerDeadlineError } from "./steer-deadline.ts"
import { workerEnvironment, contributorAllowed, contributorModel } from "./worker-env.ts"
import { questionNotice, questionsForSession, replyToQuestion } from "./pi-supervisor.ts"
import { ownerRecordStatus } from "./owner-record.ts"
export type RoutedTier = BridgeTier
export type { Scope } from "./scope.ts"
const TERMINATION_WAIT_MS = 2000

function scopeFor(value: unknown, tier: RoutedTier, cwd: string, checkHead = true): Scope {
  return parseScope(value, tier, checkHead ? git(cwd, "rev-parse", "HEAD") : undefined)
}
/** The effective wall-clock budget: explicit for Pi, unbounded elsewhere. */
function runBudget(s: Session): { run_deadline_ms: number | null; run_step_limit: number | null } {
  if (s.execution.kind === "process" && s.execution.executor === "fx") return fxBudget(s.execution.run)
  return { run_deadline_ms: targetOf(s).executor === "pi" ? PI_RUN_DEADLINE_MS : null, run_step_limit: null }
}
/** The command that blocks until the session's executor finishes; run it as a background task. */
function watchCommand(s: Session): string {
  return "pi-subagent-bridge watch " + JSON.stringify(dirname(dirname(stateDir(s.cwd)))) + " " + s.id
}
function pathFor(cwd: string, id: string): string {
  if (!isSessionId(id)) throw new Error("Invalid worker ID")
  return join(stateDir(cwd), id + ".json")
}
type ExhaustibleTarget = ProcessTarget | { readonly executor: "pi"; readonly selection: PiSelection }
function routeRef(target: ExhaustibleTarget): RouteRef | null {
  if (target.executor === "fx") return null
  if (target.executor === "pi") return { executor: "pi", providerID: target.selection.providerID, id: target.selection.id }
  return { executor: target.executor, model: target.selection.model }
}
function activeExhaustion(cwd: string, target: ExhaustibleTarget): ExhaustedRoute | null {
  const ref = routeRef(target)
  return ref ? new ExhaustionStore(stateDir(cwd)).activeRoute(ref) : null
}
function exhaustionLabel(target: ExhaustibleTarget, entry: ExhaustedRoute): string {
  const name = target.executor === "pi" ? target.selection.providerID + "/" + target.selection.id : target.executor
  const reason = entry.reason.split("\n", 1)[0].slice(0, 120)
  return name + " (exhausted until " + new Date(entry.until).toISOString() + (reason ? ": " + reason : "") + ")"
}
function save(s: Session): void {
  const path = pathFor(s.cwd, s.id), tmp = path + "." + randomUUID() + ".tmp"
  try {
    writeFileSync(tmp, JSON.stringify(encodeSession(s)), { mode: 0o600 })
    renameSync(tmp, path)
  } finally {
    rmSync(tmp, { force: true })
  }
}
function decodeAt(location: SessionLocation, sessionId: string): Session {
  const raw: unknown = JSON.parse(readFileSync(join(location.stateDirectory, sessionId + ".json"), "utf8"))
  return decodeSession(raw, location.worktree, sessionId)
}
function load(cwd: unknown, id: unknown): Session {
  const location = resolveSessionLocation(cwd, id, { mutating: false })
  const sessionId = required(id, "session_id", 64)
  return decodeAt(location, sessionId)
}
function callerAlive(pid: number): boolean {
  try { process.kill(pid, 0); return true } catch (error) { return (error as NodeJS.ErrnoException).code !== "ESRCH" }
}
function finishSteer(s: Session, outcome: "completed" | "failed"): void {
  if (!s.pending_steer) return
  const pending = s.pending_steer, previous = s.last_steer
  const { note, requested_at } = pending
  s.last_steer = { note, requested_at, outcome, at: new Date().toISOString() }
  delete s.pending_steer
  try { save(s) } catch (error) {
    s.pending_steer = pending
    if (previous) s.last_steer = previous
    else delete s.last_steer
    throw error
  }
}
function recoveredRun(planned: PlannedRun): CommandRun | null {
  const readPid = () => { try { return Number(readFileSync(planned.output + ".pid", "utf8").trim()) } catch { return 0 } }
  let pid = readPid()
  if (!pid) {
    try {
      const processes = execFileSync("ps", ["-eo", "pid=,args="], { encoding: "utf8", timeout: deadlineTimeout(2000), maxBuffer: 4_000_000 })
      const marker = "bridge-launch " + planned.output + ".pid "
      const line = processes.split("\n").find(value => value.includes(marker))
      pid = Number(line?.trim().split(/\s+/, 1)[0] ?? 0) || readPid()
    } catch { pid = readPid() }
  }
  if (!Number.isSafeInteger(pid) || pid <= 0) return null
  let events = false
  try { events = statSync(planned.output).size > 0 } catch {}
  if (!callerAlive(pid) && !events) return null
  return { ...planned, pid, proc_start: processStartTime(pid) }
}

async function withSessionLock<T>(cwd: unknown, id: unknown, work: (session: Session) => Promise<T>, options?: { mutating?: boolean }): Promise<T> {
  const location = resolveSessionLocation(cwd, id, { mutating: options?.mutating ?? true })
  const sessionID = required(id, "session_id", 64)
  const recordPath = join(location.stateDirectory, sessionID + ".json")
  const lock = acquireLock(recordPath + ".lock")
  if (lock.kind === "busy") {
    if (lock.holder === "unverified")
      throw new Error("Worker session lock has no recorded holder; remove " + recordPath + ".lock once no bridge process is running")
    if (decodeAt(location, sessionID).pending_steer) throw new Error("A steer is already pending for this session")
    throw new Error("Worker session transition in progress or interrupted; inspect and retry safely")
  }
  try {
    return await work(decodeAt(location, sessionID))
  } finally {
    lock.release()
  }
}
function cmdAvailable(switches?: HarnessSwitches, bridgeAdmitted = false): boolean {
  if (!bridgeDelegationEnabled(switches)) return false
  try {
    // A PATH shim can exist before its underlying executable is installed.
    execFileSync("cmd", ["--version"], { timeout: 5000, stdio: "ignore", env: bridgeAdmitted ? commandEnvironment() : workerEnvironment() })
    return true
  } catch { return false }
}
function admittedAttribution(s: Session): string {
  const target = targetOf(s)
  if (target.executor === "pi") return target.selection.providerID + "/" + target.selection.id
  if (target.executor === "fx") return target.selection.provider + "/" + target.selection.model
  if (target.executor === "codex") return "openai/" + target.selection.model
  return target.selection.model
}
function prompt(s: Session): string {
  return [
    "You execute a single scoped task using the pinned tier model. The parent harness coordinates.",
    "Tier: " + s.tier + ". Task: " + s.task,
    "Use only worktree " + s.cwd + " at base revision " + s.scope.base_revision,
    "Writable paths: " + (s.scope.writable_paths.join(", ") || "NONE: READ ONLY"),
    "Required acceptance proof: " + s.scope.acceptance_proof,
    "Attempt limit: " + s.scope.attempt_limit + ". Stop on: " + s.scope.stop_on,
    ...(s.tier === "scout" && executorOf(s) === "codex" ? ["Use bridge_scout tools to inspect the actual files. Never claim a shell command ran; report only tool output you observed."] : []),
    ...(executorOf(s) === "pi" ? [
      "You may delegate at most one generation to equal-or-weaker typed tiers within the assigned worktree and scope.",
      "A nested child may not delegate again; never launch a new pi-subagent-bridge CLI/MCP session yourself.",
    ] : executorOf(s) === "fx" ? [] : ["You are a leaf worker: do not spawn subagents."]),
    ...(s.tier !== "scout" && executorOf(s) === "codex" ? ["Before other work, call create_goal with the required acceptance proof as its objective. Mark the goal complete only when that proof is met; a listed stop condition ends the run with the goal still active."] : []),
    s.tier === "scout" ? "Do not commit, switch branches, merge, push, add dependencies, or edit outside writable paths." :
      `You may commit your work on the current branch of this worktree (Conventional Commits, explaining why) and ${LANE_PUSH_PERMISSION}; do not amend or rewrite commits that existed at admission, merge, rebase, switch branches, add dependencies, or edit outside writable paths.`,
    "When committing, add a Co-Authored-By trailer naming exactly the admitted provider/model id from this record: \"Co-Authored-By: " + admittedAttribution(s) + "\". Never substitute a self-described model name.",
    "The brief's acceptance proof is the goal: keep working until it is met or a listed stop condition truly applies. Resolve ambiguity from the brief, code, or repository conventions; that ambiguity is not a stop condition. A needed commit, missing scratch directory, slow command, or recoverable tool error is not a blocker. Stopping early without a named stop condition from the brief counts as an incomplete run.",
    "Stop if blocked or if the requirements demand more scope. Do not broaden the task.",
    "A slow or still-running required command is not a blocker: run it detached, poll its log until it exits, and never end your turn while a required command is still running.",
    "Rerun a command once after an environmental failure such as a toolchain crash or interruption before reporting it as a blocker.",
    "Return a PROOF RECORD instead of a summary: changed paths; exact commands, exit codes and decisive output;",
    "file:line evidence for research; and explicit unverified cases and blockers. Never invent a passing check.",
    "End with exactly one final line: `ACCEPTANCE: met` only when every required acceptance command ran and passed, otherwise `ACCEPTANCE: not met`.",
    "When acceptance is not met, put `STOPPED_ON: <the stop condition, quoted verbatim from the scope's stop_on>` immediately before that final line.",
  ].join("\n")
}
function untouched(s: Session): boolean {
  return git(s.cwd, "rev-parse", "HEAD") === s.scope.base_revision &&
    changes(s.cwd, s.scope.base_revision).length === 0
}
/** Name each condition that blocks a resume or steer. */
function describeDrift(s: Session): string {
  const details: string[] = []
  const lane = laneHead(s)
  if (lane.drift) details.push(lane.drift)
  const paths = outside(changes(s.cwd, s.scope.base_revision), s.scope.writable_paths)
  if (paths.length) details.push("out-of-scope: " + paths.slice(0, 5).join(", ") + (paths.length > 5 ? " (+" + (paths.length - 5) + " more)" : ""))
  return details.join("; ") || "work drifted from the admitted scope"
}
export type OwnerResolver = (stateDirectory: string) => Promise<SessionOwner | undefined> | SessionOwner | undefined
export type OwnerEffectAdmit = () => Promise<void> | void
export type OwnerPrecheckReason = "not-running"
export class OwnerPrecheckError extends Error {
  readonly reason: OwnerPrecheckReason
  constructor(reason: OwnerPrecheckReason, message: string) {
    super(message)
    this.reason = reason
  }
}
export type HybridOwnerOps = {
  readonly inspection: InspectionDeps
  setOwnerResolver(resolver: OwnerResolver | undefined): void
  resumeForOwner(cwd: unknown, id: unknown, feedback: unknown, admitEffect: OwnerEffectAdmit): Promise<unknown>
  steerForOwner(cwd: unknown, id: unknown, note: unknown, admitEffect: OwnerEffectAdmit): Promise<unknown>
  cancelForOwner(cwd: unknown, id: unknown, admitEffect: OwnerEffectAdmit): Promise<{ interrupted: boolean }>
}

const ownerOpsRegistry = new WeakMap<object, HybridOwnerOps>()

export function hybridOwnerOps(bridge: object): HybridOwnerOps | undefined {
  return ownerOpsRegistry.get(bridge)
}

export function makeHybridBridge(api: PiAdapter, command = {
  start: startCommand, status: commandResult, cancel: cancelCommand, available: cmdAvailable,
}, codex = { start: startCodex, status: codexResult, cancel: cancelCodex, available: codexAvailable, session: codexSession },
  resolvePolicy: (tier: BridgeTier) => ExecutionPlan = tier => ROOT_PLANS[tier], fx?: FxAdapter, switches?: HarnessSwitches) {
  const inspection: InspectionDeps = { api, command, codex, fx: { status: fxResult } }
  let ownerResolver: OwnerResolver | undefined
  function runnerFor(executor: CliExecutor) {
    switch (executor) {
      case "fx": { if (!fx) throw new Error("FX adapter unavailable"); return fx }
      case "codex": return codex
      case "command-code": return command
    }
  }
  function commandAdmittedByBridge(plan?: ExecutionPlan | AdmittedPlan): boolean {
    return !!plan && plan.kind !== "leaf" && plan.kind !== "pi-only" &&
      "bridgeCommand" in plan && plan.bridgeCommand === true
  }
  function commandPlanAdmitted(plan?: ExecutionPlan | AdmittedPlan): boolean {
    if (plan?.kind === "leaf") return harnessEnabled("command-code", switches)
    if (plan?.kind === "pi-only") return false
    return commandAdmittedByBridge(plan) || harnessEnabled("command-code", switches)
  }
  function targetEnabled(target: ExhaustibleTarget, plan?: ExecutionPlan | AdmittedPlan): boolean {
    if (!bridgeDelegationEnabled(switches)) return false
    if (target.executor === "pi") return piProviderEnabled(target.selection.providerID, switches)
    if (target.executor === "command-code") return commandPlanAdmitted(plan)
    return harnessEnabled(target.executor, switches)
  }
  function assertTargetEnabled(target: ExhaustibleTarget, plan?: ExecutionPlan | AdmittedPlan): void {
    assertBridgeEnabled(switches)
    if (target.executor === "pi") {
      if (!targetEnabled(target, plan)) throw new Error(`Pi provider ${target.selection.providerID} is disabled in harnesses.json`)
      return
    }
    if (target.executor === "command-code") {
      if (!commandPlanAdmitted(plan)) throw new Error("Command Code is disabled in harnesses.json")
      return
    }
    assertHarnessEnabled(target.executor, switches)
  }
  function planEnabled(plan: ExecutionPlan): boolean {
    if (!bridgeDelegationEnabled(switches)) return false
    if (plan.kind === "leaf") return targetEnabled(plan.target, plan)
    return plan.pi.some(selection => targetEnabled({ executor: "pi", selection }, plan)) ||
      (plan.kind !== "pi-only" && (commandPlanAdmitted(plan) || harnessEnabled("codex", switches) ||
        (plan.kind === "fx-fallback" && harnessEnabled("fx", switches))))
  }
  function targetAvailable(target: ProcessTarget, plan?: ExecutionPlan | AdmittedPlan): boolean {
    if (!targetEnabled(target, plan)) return false
    if (target.executor === "fx") return fx?.available(target.selection) === true
    return target.executor === "codex" ? codex.available(switches) : command.available(switches, commandAdmittedByBridge(plan))
  }
  type RouteChoice = { readonly id: string; readonly default: boolean; readonly optIn?: true; readonly target: Target }
  function sameTarget(a: Target, b: Target): boolean {
    if (a.executor !== b.executor) return false
    if (a.executor === "pi" && b.executor === "pi")
      return a.selection.providerID === b.selection.providerID && a.selection.id === b.selection.id && a.selection.variant === b.selection.variant
    if (a.executor === "fx" && b.executor === "fx")
      return a.selection.provider === b.selection.provider && a.selection.model === b.selection.model &&
        a.selection.effort === b.selection.effort && a.selection.runtimeVersion === b.selection.runtimeVersion
    if (a.executor === "pi" || a.executor === "fx" || b.executor === "pi" || b.executor === "fx") return false
    return a.selection.model === b.selection.model && a.selection.effort === b.selection.effort
  }
  function targetOfSelectable(route: SelectableRoute): Target {
    if (route.executor === "pi")
      return { executor: "pi", selection: { providerID: route.providerID, id: route.model, variant: route.effort } }
    return { executor: route.executor, selection: { model: route.model, effort: route.effort } }
  }
  function planChoices(plan: ExecutionPlan | AdmittedPlan): RouteChoice[] {
    if (plan.kind === "codex-last" || plan.kind === "pi-only")
      return selectableRoutes(plan, switches).map(route => ({ id: route.id, default: route.default,
        ...(route.optIn ? { optIn: true as const } : {}), target: targetOfSelectable(route) }))
    const choices: RouteChoice[] = []
    const add = (id: string, target: Target) => choices.push({ id, target, default: choices.length === 0 })
    if (plan.kind === "leaf") {
      add(plan.target.executor === "fx" ? "fx" : plan.target.executor, plan.target)
      return choices
    }
    if (plan.kind !== "fx-fallback") return choices
    if (harnessEnabled("fx", switches)) add("fx", { executor: "fx", selection: plan.fx })
    if (harnessEnabled("codex", switches)) add("codex", { executor: "codex", selection: plan.codex })
    if (commandPlanAdmitted(plan)) add("command-code", { executor: "command-code", selection: plan.command })
    for (const [index, pin] of plan.pi.filter(pin => piProviderEnabled(pin.providerID, switches)).entries())
      add(index === 0 ? "pi" : `pi:${pin.providerID}/${pin.id}`, { executor: "pi", selection: pin })
    return choices
  }
  function describeChoice(choice: RouteChoice): string {
    const target = choice.target
    if (target.executor === "pi") return `${target.selection.providerID}/${target.selection.id} (${target.selection.variant})`
    return `${target.selection.model} (${target.selection.effort})`
  }
  function findChoice(plan: ExecutionPlan, requested: string): RouteChoice {
    const choices = planChoices(plan)
    const byId = choices.find(choice => choice.id === requested)
    if (byId) return byId
    const byModel = choices.find(choice => {
      const target = choice.target
      if (target.executor === "pi") return target.selection.id === requested || `${target.selection.providerID}/${target.selection.id}` === requested
      return target.selection.model === requested
    })
    if (byModel) return byModel
    const selectable = choices.map(choice => choice.id).join(", ") || "none"
    throw new Error(`Route ${JSON.stringify(requested)} is not admitted for this tier plan; selectable routes: ${selectable}`)
  }
  async function choiceAvailability(choice: RouteChoice, plan: ExecutionPlan, directory: string): Promise<{ available: boolean; issue?: string }> {
    if (!bridgeDelegationEnabled(switches)) return { available: false, issue: "pi-subagent-bridge is disabled" }
    const target = choice.target
    if (target.executor === "pi") {
      if (!piProviderEnabled(target.selection.providerID, switches))
        return { available: false, issue: `Pi provider ${target.selection.providerID} is disabled in harnesses.json` }
      if (target.selection.providerID === "devin") return { available: false, issue: DEVIN_BRIDGE_DISABLED }
      if (contributorModel(target.selection.providerID, target.selection.id) && !contributorAllowed(directory))
        return { available: false, issue: "Contributor models disallowed by repository or environment policy" }
      try {
        const check = await api(target.selection).modelCheck(directory)
        if (check.available) return { available: true }
        const issue = await diagnoseGoModel(target.selection, switches).catch(() => null)
        return { available: false, issue: issue ?? undefined }
      } catch (error) { return { available: false, issue: String(error) } }
    }
    if (target.executor === "fx")
      return fx?.available(target.selection) ? { available: true } : { available: false, issue: "FX runtime unavailable" }
    if (!targetEnabled(target, plan))
      return { available: false, issue: target.executor === "command-code" ? "Command Code is disabled in harnesses.json" : "Selected harness is disabled in harnesses.json" }
    if (targetAvailable(target, plan)) return { available: true }
    return { available: false, issue: target.executor === "codex" ? "Codex subscription unavailable" : "Command Code CLI is unavailable" }
  }
  function targetRouteId(plan: ExecutionPlan | AdmittedPlan, target: Target): string | undefined {
    return planChoices(plan).find(choice => sameTarget(choice.target, target))?.id
  }
  function observe(execution: ProcessExecution) {
    return runnerStatus(inspection, execution)
  }
  function accessFor(s: Session): Access {
    return s.tier === "scout" ? { kind: "read-only" } : { kind: "write" }
  }
  /** Child pins come from the bridge's own policy for each tier the root may delegate to, never from the model. */
  function childPins(tier: BridgeTier): Partial<Record<BridgeTier, FxSelection>> {
    const pins: Partial<Record<BridgeTier, FxSelection>> = {}
    for (const child of DELEGATION[tier]) {
      if (!isBridgeTier(child)) continue
      let plan: ExecutionPlan
      try { plan = resolvePolicy(child) } catch { continue }
      const selection = plan.kind === "leaf" && plan.target.executor === "fx" ? plan.target.selection : plan.kind === "fx-fallback" ? plan.fx : undefined
      if (selection) pins[child] = selection
    }
    return pins
  }
  function launch(s: Session, target: ProcessTarget, text: string, resume?: string, planned_run?: PlannedRun): CommandRun {
    assertTargetEnabled(target, s.plan)
    const request = { directory: s.cwd, logDirectory: stateDir(s.cwd), prompt: text, selection: target.selection, resume, ...(planned_run ? { planned_run } : {}),
      ...(target.executor === "command-code" && commandAdmittedByBridge(s.plan) ? { bridgeAdmitted: true as const } : {}) }
    switch (target.executor) {
      case "fx": { if (!fx) throw new Error("FX adapter unavailable"); return fx.start({ ...request, selection: target.selection, access: accessFor(s), delegation: { selections: childPins(s.tier) } }) }
      case "codex": return codex.start({ ...request, access: accessFor(s) }, switches)
      case "command-code": return command.start({ ...request, access: accessFor(s) }, switches)
    }
  }
  function fallbackToProcess(s: Session, target: ProcessTarget, reason: string, detail?: unknown): Session {
    if (!targetAvailable(target, s.plan)) throw new Error(reason + "; " + target.executor + " unavailable")
    if (!untouched(s)) throw new Error("Fallback forbidden after partial edits; inspect the worktree")
    clearHarnessState(s.cwd)
    ensureWorktree(stateDir(s.cwd), s.cwd, s.id)
    transition(s, target)
    const routeId = targetRouteId(s.plan, target)
    if (routeId !== undefined) s.route_id = routeId
    s.fallback_reason = reason
    if (detail !== undefined) s.fallback_detail = (typeof detail === "string" ? detail : JSON.stringify(detail)).slice(0, 2000)
    s.attempts = 1
    save(s)
    activateProcess(s, target, launch(s, target, prompt(s)))
    save(s)
    return s
  }
  function fallbackToCommand(s: Session, pin: CliPin, reason: string, detail?: unknown): Session {
    return fallbackToProcess(s, { executor: "command-code", selection: pin }, reason, detail)
  }
  async function availablePi(plan: PiFallbackPlan, from: number, cwd: string, skipped: string[] = []): Promise<{ selection: PiSelection; next: number } | null> {
    assertBridgeEnabled(switches)
    const store = new ExhaustionStore(stateDir(cwd))
    for (let index = from; index < plan.pi.length; index++) {
      assertBridgeEnabled(switches)
      const candidate = plan.pi[index]
      if (!piProviderEnabled(candidate.providerID, switches)) continue
      if (candidate.providerID === "devin") continue // Existing bridge restriction is independent of the global switch.
      if (contributorModel(candidate.providerID, candidate.id) && !contributorAllowed(cwd)) continue
      const target = { executor: "pi" as const, selection: candidate }
      const exhausted = store.activeRoute(routeRef(target)!)
      if (exhausted) { skipped.push(exhaustionLabel(target, exhausted)); continue }
      try {
        if ((await api(candidate).modelCheck(cwd)).available) return { selection: candidate, next: index + 1 }
      } catch { }
    }
    return null
  }
  class PiUnavailableError extends Error {}
  /** The final Codex route of a codex-last plan, taken only when every earlier route is unavailable or failed before edits. */
  function fallbackToCodex(s: Session, plan: RootPlan, reason: string, detail?: unknown): Session {
    const target: ProcessTarget = { executor: "codex", selection: plan.codex }
    const exhausted = activeExhaustion(s.cwd, target)
    if (exhausted) throw new Error("Codex is " + exhaustionLabel(target, exhausted) + "; no unexhausted bridge route remains")
    return fallbackToProcess(s, target, reason, detail)
  }
  async function fallbackToPiThenCodex(s: Session, plan: PiFallbackPlan, reason: string, detail?: unknown, skipped: string[] = []): Promise<Session> {
    try {
      return await fallbackToPi(s, plan, reason, detail, skipped)
    } catch (error) {
      if (!(error instanceof PiUnavailableError) || plan.kind !== "codex-last") throw error
      return fallbackToCodex(s, plan, "Earlier enabled routes are unavailable; continued on Codex before edits.", detail)
    }
  }
  async function fallbackToPi(s: Session, plan: PiFallbackPlan, reason: string, detail?: unknown, skipped: string[] = []): Promise<Session> {
    assertBridgeEnabled(switches)
    if (!untouched(s)) throw new Error("Fallback forbidden after partial edits; inspect the worktree")
    // An in-flight, interrupted, or ambiguous Command Code process must never be duplicated.
    const previousRun = processRun(s)
    if (previousRun && command.status(previousRun).state !== "failed")
      throw new Error("Worker process is not known terminal; Pi fallback refused")
    clearHarnessState(s.cwd)
    ensureWorktree(stateDir(s.cwd), s.cwd, s.id)
    let next = 0
    for (;;) {
      const available = await availablePi(plan, next, s.cwd, skipped)
      if (!available) throw new PiUnavailableError("Pinned Pi fallback models are unavailable")
      const { selection } = available
      assertTargetEnabled({ executor: "pi", selection }, s.plan)
      next = available.next
      const worker = api(selection)
      transition(s, { executor: "pi", selection }, true)
      const routeId = targetRouteId(s.plan, { executor: "pi", selection })
      if (routeId !== undefined) s.route_id = routeId
      s.fallback_reason = reason
      if (detail !== undefined)
        s.fallback_detail = (typeof detail === "string" ? detail : JSON.stringify(detail)).slice(0, 2000)
      s.attempts = 1
      save(s)
      try {
        const admitted = await worker.start(s.cwd, s.title, prompt(s), s.tier === "scout")
        activatePi(s, selection, admitted.session_id)
        save(s)
        return s
      } catch (error) {
        if (error instanceof PreAdmissionError && next < plan.pi.length) {
          transition(s, { executor: "command-code", selection: plan.command })
          save(s)
          continue
        }
        if (String(error).includes("created but prompt admission failed"))
          throw new Error(String(error) + "; worktree lease retained for session " + s.id)
        throw error
      }
    }
  }
  /** Refreshes the worktree's lease holder so a session that already ended releases its lease before a new admission. */
  async function settleHolder(leaseDir: string, dir: string): Promise<void> {
    const holder = activeWorktreeOwner(leaseDir, dir)
    if (holder === null) return
    try { await advance(dir, holder) } catch { /* claimWorktree reports the holder */ }
  }
  /** Persist ownership before launch; execution failures stay outside this lease rollback boundary. */
  async function claimAdmission(s: Session, leaseDir: string): Promise<void> {
    assertBridgeEnabled(switches)
    await settleHolder(leaseDir, s.cwd)
    assertBridgeEnabled(switches)
    claimWorktree(leaseDir, s.cwd, s.id)
    try {
      const owner = await ownerResolver?.(leaseDir)
      if (owner) s.owner = owner
      save(s)
    } catch (error) {
      releaseWorktree(leaseDir, s.cwd, s.id)
      throw error
    }
  }
  async function advance(cwd: unknown, id: unknown, reconcileDetached = false, options?: { mutating?: boolean }): Promise<{ session: Session; known?: Known }> {
    assertBridgeEnabled(switches)
    return withSessionLock(cwd, id, async (s) => {
      if (s.pending_steer && (!callerAlive(s.pending_steer.caller_pid) || (reconcileDetached && s.pending_steer.phase === "relaunching"))) {
        const pending = s.pending_steer
        const recovered = pending.planned_run && s.execution.kind === "process" && s.execution.run.output === pending.previous_output
          ? recoveredRun(pending.planned_run) : null
        if (recovered && s.execution.kind === "process") activateProcess(s, processTarget(s.execution), recovered)
        const completed = recovered !== null || (s.execution.kind === "process" && pending.previous_output !== null && s.execution.run.output !== pending.previous_output)
        if (completed) s.steers = (s.steers ?? 0) + 1
        finishSteer(s, completed ? "completed" : "failed")
      }
      const pendingPi = s.pending_steer?.request_id !== undefined && s.execution.kind === "pi" ? { requestId: s.pending_steer.request_id, piId: s.execution.session_id } : null
      if (pendingPi) {
        const answer = piSteerReceipt(stateDir(s.cwd), pendingPi.piId, pendingPi.requestId)
        if (answer === "accepted") {
          s.steers = (s.steers ?? 0) + 1
          finishSteer(s, "completed")
        } else if (answer === "rejected") finishSteer(s, "failed")
      }
      const observation = await observeExecution(s, stateDir(s.cwd), inspection)
      if (s.pending_steer && s.execution.kind === "pi" && attentionOf(observation.state) !== "active") finishSteer(s, "failed")
      if (quota(observation.error) && s.execution.kind !== "transition") {
        const target = s.execution.kind === "process" ? processTarget(s.execution) : { executor: "pi" as const, selection: s.execution.selection }
        const ref = routeRef(target)
        if (ref) await new ExhaustionStore(stateDir(s.cwd)).record(ref, observation.error)
      }
      const source = fallbackSource(s, observation)
      const clean = source === null || untouched(s)
      let state = settledState(s, observation, clean).state
      let known: Known | undefined = { observation }
      if (source?.kind === "pi" && clean && source.plan.kind === "pi-first" &&
          targetAvailable({ executor: "command-code", selection: source.plan.command }, source.plan)) {
        fallbackToCommand(s, source.plan.command, "Primary Pi runner unavailable during execution (provider usage limit); no edits existed, so the task continued on Command Code.", observation.error)
        state = "running"
        known = undefined
      } else if (source?.kind === "pi" && clean && source.plan.kind === "codex-last" && targetAvailable({ executor: "codex", selection: source.plan.codex }, source.plan)) {
        try {
          fallbackToCodex(s, source.plan, "Pi provider/model unavailable during execution; no edits existed, so the task continued on Codex, the final approved route.", observation.error)
          state = "running"
          known = undefined
        } catch (fallbackError) {
          s.fallback_blocked = "Codex fallback blocked: " + String(fallbackError)
          save(s)
          state = "blocked_fallback"
          known = { observation, blocked: { state, notice: s.fallback_blocked } }
        }
      } else if (source?.kind === "fx" && clean) {
        try {
          transition(s, source.from)
          save(s)
          const codexTarget: ProcessTarget = { executor: "codex", selection: source.plan.codex }
          if (targetAvailable(codexTarget, source.plan)) fallbackToProcess(s, codexTarget, "FX provider/model exhausted or unavailable; continued on Codex before edits.", observation.error)
          else if (targetAvailable({ executor: "command-code", selection: source.plan.command }, source.plan)) fallbackToCommand(s, source.plan.command, "FX provider/model exhausted or unavailable and Codex is unavailable; continued on Command Code before edits.", observation.error)
          else await fallbackToPi(s, source.plan, "Earlier enabled routes unavailable; continued on an approved Pi provider.", observation.error)
          state = "running"
          known = undefined
        } catch (fallbackError) {
          s.fallback_blocked = "Fallback blocked: " + String(fallbackError)
          save(s)
          state = s.execution.kind === "transition" ? "blocked_admission" : "blocked_fallback"
          known = { observation, blocked: { state, notice: s.fallback_blocked } }
        }
      } else if (source?.kind === "codex" && clean) {
        try {
          transition(s, source.from)
          save(s)
          if (targetAvailable({ executor: "command-code", selection: source.plan.command }, source.plan)) fallbackToCommand(s, source.plan.command, "Codex provider/model unavailable; continued on Command Code before edits.", observation.error)
          else await fallbackToPi(s, piFallbackPlan(source.plan), "Earlier enabled routes unavailable; continued on an approved Pi provider.", observation.error)
          state = "running"
          known = undefined
        } catch (fallbackError) {
          s.fallback_blocked = "Fallback blocked: " + String(fallbackError)
          save(s)
          state = s.execution.kind === "transition" ? "blocked_admission" : "blocked_fallback"
          known = { observation, blocked: { state, notice: s.fallback_blocked } }
        }
      } else if (source?.kind === "command-code" && clean) {
        try {
          await fallbackToPiThenCodex(s, piFallbackPlan(source.plan),
            "Primary Command Code provider/model unavailable; continued on an approved Pi provider before edits.", observation.error)
          state = "running"
          known = undefined
        } catch (fallbackError) {
          s.fallback_blocked = "Pi fallback blocked: " + String(fallbackError)
          save(s)
          state = s.execution.kind === "transition" && s.execution.to.executor === "pi" ? "blocked_admission" : "blocked_fallback"
          known = { observation, blocked: { state, notice: s.fallback_blocked } }
        }
      }
      releaseOwnTerminalLease(stateDir(s.cwd), s, state)
      return { session: s, ...(known ? { known } : {}) }
    }, options)
  }
  function statusResponse(i: Inspection, stateDirectory: string) {
    const s = i.session
    if (i.worktree.kind === "omitted") throw new Error("Worktree inspection omitted")
    const read = i.worktree.kind === "read" ? i.worktree : null
    const head_unchanged = read ? read.head === s.scope.base_revision : "unknown"
    const lane = read ? laneHead(s) : { head_on_lane: "unknown" as const, commits_since_base: "unknown" as const }
    const last_assistant_text = i.observation.final_text?.slice(-5000) ?? null
    const state = i.state === "succeeded" && i.acceptance_claim !== "met" ? "incomplete" : i.state
    const changed_paths = read ? read.changed_paths : "unknown"
    const out_of_scope_paths = read ? read.out_of_scope_paths : "unknown"
    return {
      session_id: s.id, backend: backendOf(s), tier: s.tier, model: i.route.model, effort: i.route.effort,
      route_id: s.route_id ?? null,
      selected_route_id: s.selected_route_id ?? null,
      state, last_assistant_text, error: i.observation.error, usage: i.observation.usage,
      ...runBudget(s),
      children_active: s.execution.kind === "process" && s.execution.executor === "fx" ? fxChildren(s.execution.run).active : [],
      changed_paths, out_of_scope_paths, head_unchanged, head_on_lane: lane.head_on_lane, commits_since_base: lane.commits_since_base,
      acceptance_claim: i.acceptance_claim, stopped_on: i.stopped_on, stop_condition_valid: i.stop_condition_valid,
      incomplete_reason: i.incomplete_reason,
      attention: i.observation.pending_questions.length ? "needs_attention" : attentionOf(state),
      pending_questions: i.observation.pending_questions,
      tool: i.observation.tool,
      pid: i.observation.pid,
      last_activity: i.observation.last_activity_ms === null ? null : new Date(i.observation.last_activity_ms).toISOString(),
      last_event: i.observation.last_event,
      reason: questionNotice(i.observation.pending_questions) ??
        (i.notice === "stopped without a listed stop condition" ? i.notice : null),
      acceptance_blocked: !read || lane.head_on_lane !== true || (typeof out_of_scope_paths === "string" ? out_of_scope_paths === "unknown" : out_of_scope_paths.length > 0) || i.acceptance_claim !== "met",
      continuations: s.continuations ?? 0, continuation_limit: TURN_LIMIT_CONTINUATIONS,
      attempt_extensions: (s.attempt_extensions ?? []).reduce((sum, entry) => sum + entry.added, 0),
      steers: s.steers ?? 0, steer_limit: STEER_LIMIT, pending_steer: s.pending_steer ?? null, last_steer: s.last_steer ?? null,
      fallback_reason: s.fallback_reason ?? null,
      fallback_notice: i.notice,
      fallback_detail: s.fallback_detail ?? null,
      owner_id: s.owner?.owner_id ?? null,
      owner_generation: s.owner?.owner_generation ?? null,
      owner_active: s.owner ? ownerRecordStatus(stateDirectory, s.owner.owner_id).alive : null,
      note: "Proof must be checked independently. Review the diff once before integration.",
    }
  }
  function admission(s: Session) {
    return {
      session_id: s.id, backend: backendOf(s), status: "admitted", watch: watchCommand(s),
      route_id: s.route_id ?? null,
      selected_route_id: s.selected_route_id ?? null,
      ...runBudget(s),
      fallback_reason: s.fallback_reason ?? null,
      fallback_notice: s.fallback_reason ? fallbackNotice(s) : null,
    }
  }
  const bridge = {
    async modelCheck(cwd: unknown, tierInput: unknown) {
      assertBridgeEnabled(switches)
      const dir = checkedRepositoryPath(cwd)
      if (!isBridgeTier(tierInput)) throw new Error("Unknown bridge tier")
      const plan = resolvePolicy(tierInput)
      const none = { backend: "none", model: null, available: false, issue: "No enabled routes for this tier in harnesses.json" }
      if (plan.kind === "leaf") {
        const target = plan.target
        const enabled = targetEnabled(target, plan)
        const available = enabled ? targetAvailable(target, plan) : false
        return { primary: enabled
          ? { backend: target.executor, ...target.selection, available }
          : none, fallback: null,
          selectable: enabled ? [{ id: target.executor === "fx" ? "fx" : target.executor, default: true,
            backend: target.executor, ...target.selection, available }] : [] }
      }
      const enabledPi = plan.pi.filter(pin => piProviderEnabled(pin.providerID, switches))
      const goModel = enabledPi.find(pin => pin.providerID === "opencode-go")
      const devinModel = enabledPi.find(pin => pin.providerID === "devin")
      let goAvailable = false, goIssue: string | null = null
      if (goModel && contributorModel(goModel.providerID, goModel.id) && !contributorAllowed(dir))
        goIssue = "Contributor models disallowed by repository or environment policy"
      else if (goModel) {
        try { goAvailable = (await api(goModel).modelCheck(dir)).available }
        catch (e) { goIssue = String(e) }
      }
      assertBridgeEnabled(switches)
      if (goModel && !goAvailable && !goIssue) goIssue = await diagnoseGoModel(goModel, switches)
      const piLanes = enabledPi.map(model => ({ backend: "pi", model,
        available: model.providerID === "devin" ? false : goAvailable,
        issue: model.providerID === "devin" ? DEVIN_BRIDGE_DISABLED : goIssue }))
      const piLane = piLanes[0] ?? null
      const devin = devinModel ? { backend: "pi", model: devinModel, available: false, issue: DEVIN_BRIDGE_DISABLED } : null
      const selectableEntries = plan.kind === "codex-last" || plan.kind === "pi-only" ? selectableRoutes(plan, switches) : []
      const optInAvailability = new Map<string, { available: boolean; issue?: string }>()
      if (plan.kind === "codex-last") {
        const store = new ExhaustionStore(readStateDir(dir))
        for (const route of selectableEntries) {
          if (route.executor !== "command-code" || route.optIn !== true) continue
          const exhausted = store.activeRoute({ executor: "command-code", model: route.model })
          if (exhausted) {
            optInAvailability.set(route.id, { available: false,
              issue: "Exhausted: " + exhaustionLabel({ executor: "command-code", selection: { model: route.model, effort: route.effort } }, exhausted) })
            continue
          }
          try {
            optInAvailability.set(route.id, command.available(switches, true)
              ? { available: true } : { available: false, issue: "Command Code CLI is unavailable" })
          } catch (error) { optInAvailability.set(route.id, { available: false, issue: String(error) }) }
        }
      }
      const selectableFor = (commandAvailable: boolean, commandIssue: string | null,
        codexAvailable: boolean, codexIssue: string | null) =>
        selectableEntries.map(route => {
          const common = { id: route.id, default: route.default, ...(route.optIn ? { optIn: true } : {}), backend: route.executor, effort: route.effort }
          if (route.executor === "pi") {
            const model = { providerID: route.providerID, id: route.model, variant: route.effort }
            const devinRoute = route.providerID === "devin"
            const issue = devinRoute ? DEVIN_BRIDGE_DISABLED : goIssue
            return { ...common, model, available: devinRoute ? false : goAvailable, ...(issue ? { issue } : {}) }
          }
          if (route.executor === "command-code") {
            if (route.optIn === true) {
              const status = optInAvailability.get(route.id) ?? { available: false, issue: "Command Code CLI is unavailable" }
              return { ...common, model: route.model, ...status }
            }
            return { ...common, model: route.model, available: commandAvailable,
              ...(commandAvailable ? {} : commandIssue ? { issue: commandIssue } : {}) }
          }
          return { ...common, model: route.model, available: codexAvailable,
            ...(codexAvailable ? {} : codexIssue ? { issue: codexIssue } : {}) }
        })
      if (plan.kind === "pi-only") return {
        primary: piLane ?? none, fallback: null, command_code: null, codex: null,
        pi_fallback: null, opencode_go: null, devin,
        selectable: selectableFor(false, null, false, null),
        note: "The expert lane admits only its pinned provider; when it is disabled or unavailable, admission is blocked without fallback.",
      }
      const commandEnabled = commandPlanAdmitted(plan)
      const commandAvailable = commandEnabled
        ? targetAvailable({ executor: "command-code", selection: plan.command }, plan) : false
      const commandLane = commandEnabled
        ? { backend: "command-code", ...plan.command, available: commandAvailable } : null
      const codexAvailable = harnessEnabled("codex", switches)
        ? targetAvailable({ executor: "codex", selection: plan.codex }, plan) : false
      const codexLane = harnessEnabled("codex", switches)
        ? { backend: "codex", ...plan.codex, available: codexAvailable } : null
      const fxAvailable = plan.kind === "fx-fallback" && harnessEnabled("fx", switches)
        ? targetAvailable({ executor: "fx", selection: plan.fx }, plan) : false
      const fxLane = plan.kind === "fx-fallback" && harnessEnabled("fx", switches)
        ? { backend: "fx", ...plan.fx, available: fxAvailable } : null
      const lanes = (plan.kind === "fx-fallback" ? [fxLane, codexLane, commandLane, ...piLanes]
        : plan.kind === "codex-last" ? [commandLane, ...piLanes, codexLane] : [codexLane, commandLane, ...piLanes])
        .filter(lane => lane !== null)
      return {
        primary: lanes[0] ?? none, fallback: lanes[1] ?? null,
        command_code: commandLane, codex: codexLane, pi_fallback: piLane,
        opencode_go: goModel ? { backend: "pi", model: goModel, available: goAvailable, issue: goIssue } : null,
        devin,
        selectable: selectableFor(commandEnabled && commandAvailable, commandEnabled && !commandAvailable ? "Command Code CLI is unavailable" : null,
          codexAvailable, codexAvailable ? null : "Codex subscription unavailable"),
      }
    },
    async start(cwd: unknown, title: unknown, tierInput: unknown, scopeInput: unknown, brief: unknown, routeInput?: unknown) {
      assertBridgeEnabled(switches)
      const dir = checkedWorktree(cwd, true)
      if (!isBridgeTier(tierInput)) throw new Error("Unknown bridge tier")
      if (git(dir, "status", "--porcelain", "--untracked-files=all")) throw new Error("Worker worktree must start clean")
      const task = required(brief, "brief", 32000)
      const admitting_parent = admittingParentFrom(process.env)
      const basePlan = resolvePolicy(tierInput)
      const requestedRoute = routeInput === undefined ? undefined : required(routeInput, "route", 64)
      const selected = requestedRoute === undefined ? undefined : findChoice(basePlan, requestedRoute)
      if (selected === undefined && !planEnabled(basePlan)) throw new Error("No enabled routes for this tier in harnesses.json")
      const plan: ExecutionPlan = selected && basePlan.kind === "codex-last" && selected.target.executor === "command-code"
        ? { ...basePlan, command: { model: selected.target.selection.model, effort: selected.target.selection.effort },
            commandId: selected.id, ...(selected.optIn ? { bridgeCommand: true as const } : {}) }
        : basePlan
      if (selected) {
        const store = new ExhaustionStore(readStateDir(dir))
        const ref = selected.target.executor === "fx" ? null : routeRef(selected.target)
        const exhausted = ref === null ? null : store.activeRoute(ref)
        if (exhausted)
          throw new Error(`Selected route ${selected.id} (${describeChoice(selected)}) is exhausted: ${exhaustionLabel(selected.target, exhausted)}; admission failed without fallback.`)
        const availability = await choiceAvailability(selected, plan, dir)
        if (!availability.available)
          throw new Error(`Selected route ${selected.id} (${describeChoice(selected)}) is unavailable` +
            (availability.issue ? ": " + availability.issue : "") + "; admission failed without fallback.")
        assertBridgeEnabled(switches)
        const leaseDir = stateDir(dir)
        const s: Session = { id: "usrw_" + randomUUID(), cwd: dir, tier: tierInput,
          title: required(title, "title", 100), scope: scopeFor(scopeInput, tierInput, dir),
          task, lane_branch: currentBranch(dir), plan, execution: { kind: "transition", to: selected.target }, attempts: 0,
          route_id: selected.id, selected_route_id: selected.id, ...(admitting_parent === undefined ? {} : { admitting_parent }) }
        await claimAdmission(s, leaseDir)
        if (selected.target.executor === "pi") {
          try {
            assertTargetEnabled(selected.target, s.plan)
            const started = await api(selected.target.selection).start(s.cwd, s.title, prompt(s), s.tier === "scout")
            activatePi(s, selected.target.selection, started.session_id)
            s.attempts = 1
            save(s)
          } catch (error) {
            if (String(error).includes("created but prompt admission failed"))
              throw new Error(String(error) + "; worktree lease retained for session " + s.id)
            releaseWorktree(leaseDir, dir, s.id)
            throw error
          }
        } else {
          assertTargetEnabled(selected.target, s.plan)
          activateProcess(s, selected.target, launch(s, selected.target, prompt(s)))
          s.attempts = 1
          save(s)
        }
        return admission(s)
      }
      if (plan.kind === "leaf") {
        if (activeWorktreeOwner(stateDir(dir), dir)) throw new Error("Worktree already has an active worker")
        const target: ProcessTarget = plan.target
        const available = targetAvailable(target, plan)
        if (!available) throw new Error("Pinned leaf runtime/model unavailable. No fallback.")
        const routeId = targetRouteId(plan, target)
        const s: Session = { id: "usrw_" + randomUUID(), cwd: dir, tier: tierInput,
          title: required(title, "title", 100), scope: scopeFor(scopeInput, tierInput, dir),
          task, lane_branch: currentBranch(dir), plan, execution: { kind: "transition", to: target }, attempts: 0,
          ...(routeId === undefined ? {} : { route_id: routeId }),
          ...(admitting_parent === undefined ? {} : { admitting_parent }) }
        const leaseDir = stateDir(dir)
        await claimAdmission(s, leaseDir)
        activateProcess(s, target, launch(s, target, prompt(s)))
        s.attempts = 1
        save(s)
        return admission(s)
      }
      if (plan.kind === "pi-only") {
        // The expert lane admits exactly its pinned Pi destinations and nothing else.
        // An unavailable or exhausted provider blocks admission outright: there is no
        // Command Code, OpenCode Go, Codex or FX route to fall back to, before or after edits.
        const leaseDir = stateDir(dir)
        if (activeWorktreeOwner(leaseDir, dir)) throw new Error("Worktree already has an active worker")
        const store = new ExhaustionStore(leaseDir)
        const blocked: string[] = []
        let selection: PiSelection | undefined
        for (const candidate of plan.pi) {
          const target = { executor: "pi" as const, selection: candidate }
          if (!targetEnabled(target, plan)) continue
          if (candidate.providerID === "devin") { blocked.push("devin/" + candidate.id + " (" + DEVIN_BRIDGE_DISABLED + ")"); continue }
          const exhausted = store.activeRoute(routeRef(target)!)
          if (exhausted) { blocked.push(exhaustionLabel(target, exhausted)); continue }
          if (contributorModel(candidate.providerID, candidate.id) && !contributorAllowed(dir)) {
            blocked.push(candidate.providerID + "/" + candidate.id + " (contributor models disallowed by repository or environment policy)")
            continue
          }
          let available = false, issue: string | null = null
          try { available = (await api(candidate).modelCheck(dir)).available }
          catch (error) { issue = String(error) }
          if (!available && !issue && candidate.providerID === "devin")
            issue = devinPreflight().issue ?? "Devin SWE-2.1 is not authenticated in the Pi SDK"
          if (!available) {
            blocked.push(candidate.providerID + "/" + candidate.id + " variant " + candidate.variant + (issue ? " (" + issue + ")" : " (pinned Pi provider/model unavailable)"))
            continue
          }
          selection = candidate
          break
        }
        if (!selection)
          throw new Error("Expert admission blocked: the pinned Devin lane is unavailable or exhausted: " + blocked.join("; ") +
            ". This expert lane has no fallback; retry when its pinned provider recovers.")
        const admitted: PiSelection = selection
        const routeId = targetRouteId(plan, { executor: "pi", selection: admitted })
        const s: Session = { id: "usrw_" + randomUUID(), cwd: dir, tier: tierInput,
          title: required(title, "title", 100), scope: scopeFor(scopeInput, tierInput, dir),
          task, lane_branch: currentBranch(dir), plan, execution: { kind: "transition", to: { executor: "pi", selection: admitted } }, attempts: 0,
          ...(routeId === undefined ? {} : { route_id: routeId }),
          ...(admitting_parent === undefined ? {} : { admitting_parent }) }
        await claimAdmission(s, leaseDir)
        try {
          assertTargetEnabled({ executor: "pi", selection: admitted }, plan)
          const started = await api(admitted).start(s.cwd, s.title, prompt(s), s.tier === "scout")
          activatePi(s, admitted, started.session_id)
          s.attempts = 1
          save(s)
        } catch (error) {
          if (String(error).includes("created but prompt admission failed"))
            throw new Error(String(error) + "; worktree lease retained for session " + s.id)
          releaseWorktree(leaseDir, dir, s.id)
          throw error
        }
        return admission(s)
      }
      if (plan.kind === "codex-last") {
        const commandTarget: ProcessTarget = { executor: "command-code", selection: plan.command }
        const initialRouteId = targetRouteId(plan, commandTarget)
        const s: Session = { id: "usrw_" + randomUUID(), cwd: dir, tier: tierInput,
          title: required(title, "title", 100), scope: scopeFor(scopeInput, tierInput, dir),
          task, lane_branch: currentBranch(dir), plan, execution: { kind: "transition", to: commandTarget }, attempts: 0,
          ...(initialRouteId === undefined ? {} : { route_id: initialRouteId }),
          ...(admitting_parent === undefined ? {} : { admitting_parent }) }
        const leaseDir = stateDir(dir)
        await claimAdmission(s, leaseDir)
        const store = new ExhaustionStore(leaseDir)
        const skipped: string[] = []
        const commandExhausted = targetEnabled(commandTarget, plan) ? store.activeRoute(routeRef(commandTarget)!) : null
        if (commandExhausted) skipped.push(exhaustionLabel(commandTarget, commandExhausted))
        if (!commandExhausted && targetAvailable(commandTarget, plan)) {
          activateProcess(s, commandTarget, launch(s, commandTarget, prompt(s)))
          s.attempts = 1
          save(s)
          return admission(s)
        }
        const reason = skipped.length
          ? "Exhausted routes skipped at admission: " + skipped.join("; ") + "."
          : commandPlanAdmitted(plan) ? "Command Code CLI is unavailable; continued on an approved Pi provider." : "Selected the first enabled route."
        await fallbackToPiThenCodex(s, plan, reason, skipped.length ? skipped.join("; ") : undefined, skipped)
        if (skipped.length) {
          const notice = "Exhausted routes skipped at admission: " + skipped.join("; ") + "."
          s.fallback_reason = notice + " " + (s.fallback_reason ?? "")
        }
        const routeId = targetRouteId(s.plan, targetOf(s))
        if (routeId !== undefined) s.route_id = routeId
        save(s)
        return admission(s)
      }
      const codexTarget: ProcessTarget = { executor: "codex", selection: plan.codex }
      const fxTarget: ProcessTarget | undefined = plan.kind === "fx-fallback" ? { executor: "fx", selection: plan.fx } : undefined
      const first: ProcessTarget = fxTarget ?? codexTarget
      const firstRouteId = targetRouteId(plan, first)
      const s: Session = { id: "usrw_" + randomUUID(), cwd: dir, tier: tierInput,
        title: required(title, "title", 100), scope: scopeFor(scopeInput, tierInput, dir),
        task, lane_branch: currentBranch(dir), plan, execution: { kind: "transition", to: first }, attempts: 0,
        ...(firstRouteId === undefined ? {} : { route_id: firstRouteId }),
        ...(admitting_parent === undefined ? {} : { admitting_parent }) }
      const leaseDir = stateDir(dir)
      await claimAdmission(s, leaseDir)
      if (targetAvailable(first, plan)) {
        activateProcess(s, first, launch(s, first, prompt(s)))
        s.attempts = 1
        save(s)
        return admission(s)
      }
      s.fallback_reason = fxTarget
        ? "Pinned FX runtime/provider unavailable; continued on the next approved provider."
        : "Codex subscription unavailable; continued on the next approved provider."
      const commandTarget: ProcessTarget = { executor: "command-code", selection: plan.command }
      for (const target of fxTarget ? [codexTarget, commandTarget] : [commandTarget]) {
        if (!targetAvailable(target, plan)) continue
        transition(s, target)
        const routeId = targetRouteId(plan, target)
        if (routeId !== undefined) s.route_id = routeId
        save(s)
        // Commit an admission transition before spawning. If the launch is ambiguous, retain the lease.
        activateProcess(s, target, launch(s, target, prompt(s)))
        s.attempts = 1
        save(s)
        return admission(s)
      }
      await fallbackToPi(s, plan, fxTarget
        ? "Earlier enabled routes are unavailable; continued on an approved Pi provider."
        : "Selected an enabled Pi provider.")
      const fallbackRouteId = targetRouteId(s.plan, targetOf(s))
      if (fallbackRouteId !== undefined) s.route_id = fallbackRouteId
      save(s)
      return admission(s)
    },
    async status(cwd: unknown, id: unknown) {
      assertBridgeEnabled(switches)
      const location = resolveSessionLocation(cwd, id, { mutating: false })
      const sessionID = required(id, "session_id", 64)
      const current = decodeAt(location, sessionID)
      const alive = current.pending_steer && callerAlive(current.pending_steer.caller_pid)
      const unlocked = !existsSync(join(location.stateDirectory, current.id + ".json.lock"))
      const detached = alive && unlocked && (current.pending_steer?.phase === "relaunching" || current.pending_steer?.request_id !== undefined)
      if (alive && !detached) return statusResponse(await inspectSession(current, location.stateDirectory, inspection), location.stateDirectory)
      if (!location.worktreeExists) {
        const inspected = await inspectSession(current, location.stateDirectory, inspection)
        releaseOwnTerminalLease(location.stateDirectory, current, inspected.state)
        return statusResponse(inspected, location.stateDirectory)
      }
      const advanced = await advance(cwd, id, !!detached, { mutating: false })
      const stateDirectory = readStateDir(advanced.session.cwd)
      return statusResponse(await inspectSession(advanced.session, stateDirectory, inspection, advanced.known), stateDirectory)
    },
    async resume(cwd: unknown, id: unknown, feedback: unknown, extension?: { extend_attempts: number; extension_reason: string }) {
      return runResume(cwd, id, feedback, undefined, extension)
    },
    async cancel(cwd: unknown, id: unknown) {
      return runCancel(cwd, id, false)
    },
    async steer(cwd: unknown, id: unknown, note: unknown) {
      return runSteer(cwd, id, note)
    },
    async answer(cwd: unknown, id: unknown, questionId: unknown, message: unknown) {
      assertBridgeEnabled(switches)
      return withSessionLock(cwd, id, async (s) => {
        assertTargetEnabled(targetOf(s), s.plan)
        if (s.execution.kind !== "pi") throw new Error("Pending questions apply only to Pi execution")
        const directory = stateDir(s.cwd), sessionId = s.execution.session_id
        const question = questionsForSession(directory, sessionId).find(candidate => candidate.id === questionId)
        if (!question) throw new Error("No pending question for this session: " + String(questionId))
        const receipt = replyToQuestion(directory, sessionId, question.id, required(message, "message", 65536))
        return { session_id: s.id, backend: "pi", status: "answered", ...receipt }
      })
    },
    async handoff(cwd: unknown, id: unknown) {
      assertBridgeEnabled(switches)
      return withSessionLock(cwd, id, async (s) => {
        const directory = stateDir(s.cwd)
        const owner = await ownerResolver?.(directory)
        if (!owner) throw new Error("No current owner identity is available; run worker_handoff through the owning MCP server")
        if (s.owner?.owner_id === owner.owner_id && s.owner.owner_generation === owner.owner_generation)
          return { session_id: s.id, changed: false, owner, previous_owner: s.owner }
        if (s.owner) {
          const previous = ownerRecordStatus(directory, s.owner.owner_id)
          if (previous.alive)
            throw new Error("The recorded owner process is still running; stop it before handing off job " + s.id)
        }
        const previous = s.owner ?? null
        s.owner = owner
        save(s)
        return { session_id: s.id, changed: true, owner, previous_owner: previous,
          verification: previous ? "recorded owner process is gone" : "session had no owner" }
      })
    },
  }
  async function runResume(cwd: unknown, id: unknown, feedback: unknown, admitEffect?: OwnerEffectAdmit, extension?: { extend_attempts: number; extension_reason: string }) {
    assertBridgeEnabled(switches)
    return withSessionLock(cwd, id, async (s) => {
      assertTargetEnabled(targetOf(s), s.plan)
      const correction = required(feedback, "feedback", 32000)
      const added = extension?.extend_attempts ?? 0
      if (extension && (added !== 1 && added !== 2)) throw new Error("extend_attempts must be 1 or 2")
      const reason = extension ? required(extension.extension_reason, "extension_reason", 2000) : undefined
      const total = (s.attempt_extensions ?? []).reduce((sum, entry) => sum + entry.added, 0)
      let observedState = "unknown", observedText: string | null = null
      if (s.execution.kind === "process") {
        const status = observe(s.execution)
        observedState = status.state
        observedText = status.result?.finalText ?? null
      } else if (s.execution.kind === "pi") {
        const observation = await observeExecution(s, stateDir(s.cwd), inspection)
        observedState = observation.state
        observedText = observation.final_text
      }
      const turnLimit = observedState === "turn_limit"
      const incompleteTurn = observedState === "succeeded" && incompleteContinuation(observedText)
      if (turnLimit && (s.continuations ?? 0) >= TURN_LIMIT_CONTINUATIONS)
        throw new Error("Turn-limit continuation limit reached")
      const continuation = turnLimit || (incompleteTurn && (s.continuations ?? 0) < TURN_LIMIT_CONTINUATIONS)
      if (!continuation && total + added > 2) throw new Error("Attempt extension limit reached")
      if (!laneHead(s).head_on_lane ||
        outside(changes(s.cwd, s.scope.base_revision), s.scope.writable_paths).length)
        throw new Error("Cannot resume changed HEAD or out-of-scope work: " + describeDrift(s))
      if (s.execution.kind === "transition" || s.fallback_blocked)
        throw new Error("Worker transition interrupted; inspect session before resuming")
      if (!continuation && s.attempts >= s.scope.attempt_limit + total + added) throw new Error("Task attempt limit reached")
      const useExtension = extension !== undefined && !continuation
      if (s.execution.kind === "pi") {
        const { selection, session_id: sessionId } = s.execution
        const feedbackPrefix = continuation
          ? (turnLimit ? "Turn-limit continuation; same scope and write boundaries: " : "Continue after the turn ended without an acceptance line; same scope and write boundaries: ")
          : "Same-scope correction only: "
        const dispatch = await api(selection).preflightResume(s.cwd, sessionId, feedbackPrefix + correction)
        await admitEffect?.()
        assertTargetEnabled({ executor: "pi", selection }, s.plan)
        ensureWorktree(stateDir(s.cwd), s.cwd, s.id)
        if (useExtension && reason) s.attempt_extensions = [...s.attempt_extensions ?? [], { added, reason, at: new Date().toISOString() }]
        if (continuation) s.continuations = (s.continuations ?? 0) + 1
        else s.attempts++
        transition(s, { executor: "pi", selection }, true)
        save(s)
        await dispatch()
        activatePi(s, selection, sessionId)
        save(s)
      } else {
        const execution = s.execution
        const previous = observe(execution)
        if (previous.state === "running" || previous.state === "unknown_or_interrupted" || previous.state === "interrupted")
          throw new Error("Worker run not known complete")
        if (!previous.result?.sessionId) throw new Error("No resumable worker session")
        runnerFor(execution.executor)
        if (execution.executor === "fx") {
          if (!fx?.available(execution.selection)) throw new Error("Pinned FX runtime unavailable; cannot resume")
          fx.preflightResume({ directory: s.cwd, logDirectory: stateDir(s.cwd), selection: execution.selection, access: accessFor(s), resume: previous.result.sessionId })
        }
        await admitEffect?.()
        ensureWorktree(stateDir(s.cwd), s.cwd, s.id)
        if (useExtension && reason) s.attempt_extensions = [...s.attempt_extensions ?? [], { added, reason, at: new Date().toISOString() }]
        if (continuation) s.continuations = (s.continuations ?? 0) + 1
        else s.attempts++
        const target: ProcessTarget = processTarget(execution)
        transition(s, target)
        s.cancel_requested = false
        save(s)
        const continuationText = turnLimit
          ? "\nCONTINUE THE SAME TASK FROM WHERE THE TURN LIMIT STOPPED IT: "
          : "\nCONTINUE THE SAME TASK FROM WHERE THE PREVIOUS TURN ENDED WITHOUT AN ACCEPTANCE LINE: "
        const text = prompt(s) + (continuation ? continuationText : "\nSAME-SCOPE CORRECTION ONLY: ") + correction
        activateProcess(s, target, launch(s, target, text, previous.result.sessionId))
        save(s)
      }
      return {
        session_id: s.id, backend: backendOf(s), status: "admitted", watch: watchCommand(s),
        ...(extension === undefined ? {} : {
          extension_used: useExtension,
          ...(useExtension ? {} : { extension_note: "Attempt extension was not used because this resume is a free continuation." }),
        }),
      }
    })
  }
  async function runCancel(cwd: unknown, id: unknown, ownerMode: boolean, admitEffect?: OwnerEffectAdmit) {
    assertBridgeParent()
    return withSessionLock(cwd, id, async (s) => {
      const observation = await observeExecution(s, stateDir(s.cwd), inspection)
      const state = settledState(s, observation, untouched(s)).state
      if (!ownerMode && state === "blocked_partial_work") {
        s.cancel_requested = true
        save(s)
        const leaseDir = stateDir(s.cwd)
        const released = activeWorktreeOwner(leaseDir, s.cwd) === s.id
          ? releaseWorktree(leaseDir, s.cwd, s.id)
          : false
        return { session_id: s.id, interrupted: false, released,
          note: "Worker already ended at a provider usage limit with partial edits; the worktree lease is released and the edits are left untouched. Preserve the work before dispatching again." }
      }
      if (ownerMode && state !== "running" && state !== "queued") {
        throw new OwnerPrecheckError("not-running", "Worker run is not running (state " + state + ")")
      }
      let interrupted = false
      if (s.execution.kind === "pi") {
        await admitEffect?.()
        interrupted = (await api(s.execution.selection).cancel(s.cwd, s.execution.session_id)).interrupted
      } else {
        const run = processRun(s)
        const executor = executorOf(s)
        if (run && executor !== "pi") {
          const runner = runnerFor(executor)
          await admitEffect?.()
          s.cancel_requested = true
          save(s)
          interrupted = runner.cancel(run, s.cwd)
          if (!interrupted) { s.cancel_requested = false; save(s) }
          if (executor === "fx") interrupted = cancelFxChildren(run) > 0 || interrupted
        } else if (ownerMode) {
          throw new OwnerPrecheckError("not-running", "Worker run is not running")
        }
      }
      return { session_id: s.id, interrupted,
        note: "A run is signaled only while its recorded PID identity still matches; an unverified or reused PID is never signaled." }
    })
  }
  async function runSteer(cwd: unknown, id: unknown, note: unknown, admitEffect?: OwnerEffectAdmit) {
    assertBridgeEnabled(switches)
    return steerDeadline(() => withSessionLock(cwd, id, async (s) => {
      assertTargetEnabled(targetOf(s), s.plan)
      const steering = required(note, "note", 32000)
      if (s.pending_steer) throw new Error("A steer is already pending for this session")
      if (s.execution.kind === "transition" || s.fallback_blocked)
        throw new Error("Worker transition interrupted; inspect session before steering")
      if ((s.steers ?? 0) >= STEER_LIMIT) throw new Error("Steer limit reached for this session")
      if (!laneHead(s).head_on_lane ||
        outside(changes(s.cwd, s.scope.base_revision), s.scope.writable_paths).length)
        throw new Error("Cannot steer changed HEAD or out-of-scope work: " + describeDrift(s))
      if (s.execution.kind === "pi") {
        const sessionId = s.execution.session_id
        const questions = questionsForSession(stateDir(s.cwd), sessionId)
        if (questions.length) throw new Error("Pi worker is blocked on " + questionNotice(questions) +
          "; answer it with worker_reply " + s.cwd + " " + s.id + " " + questions[0].id + " REPLY_FILE")
        const worker = api(s.execution.selection)
        const observed = await beforeDeadline(worker.status(s.cwd, sessionId))
        const observedState = typeof observed.state === "string" ? observed.state : "unknown"
        if (observedState !== "running" && observedState !== "queued")
          throw new Error("Pi worker is not running (state " + observedState + "); use worker_resume for a finished session")
        await beforeDeadline(admitEffect?.())
        assertTargetEnabled(targetOf(s), s.plan)
        ensureWorktree(stateDir(s.cwd), s.cwd, s.id)
        s.pending_steer = { note: steering, requested_at: new Date().toISOString(), phase: "signaling", caller_pid: process.pid, previous_output: null }
        save(s)
        let receipt: Awaited<ReturnType<typeof worker.steer>>
        try {
          receipt = await beforeDeadline(worker.steer(s.cwd, sessionId, steering))
          if (receipt.receipt.accepted === false) {
            const requestId = receipt.receipt.request_id
            if (typeof requestId === "string" && requestId !== "") {
              s.pending_steer.request_id = requestId
              save(s)
            }
            return { session_id: s.id, backend: backendOf(s), status: "pending", interrupted: false,
              steers: s.steers ?? 0, steer_limit: STEER_LIMIT, receipt }
          }
          s.steers = (s.steers ?? 0) + 1
          finishSteer(s, "completed")
        } catch (error) {
          if (error instanceof SteerDeadlineError) return { session_id: s.id, backend: backendOf(s), status: "pending", interrupted: false,
            steers: s.steers ?? 0, steer_limit: STEER_LIMIT }
          finishSteer(s, "failed"); throw error
        }
        return { session_id: s.id, backend: backendOf(s), status: "steered", interrupted: false,
          steers: s.steers, steer_limit: STEER_LIMIT, receipt }
      }
      const execution = s.execution
      const { executor: backend, run } = execution
      const runner = runnerFor(backend)
      const previous = observe(execution)
      if (previous.state !== "running")
        throw new Error("Worker run is not running (state " + previous.state +
          "); use worker_resume for a finished session")
      const sessionId = execution.executor === "fx" ? fx?.session(run, execution.selection) : backend === "command-code" ? commandSession(run) : codex.session(run)
      if (!sessionId)
        throw new Error(execution.executor === "fx" ? "FX native session identity is not bound; steering is unavailable until it is recorded" : "Worker session identity is not recorded; cannot restart after steering")
      if (execution.executor === "fx") fx?.preflightResume({ directory: s.cwd, logDirectory: stateDir(s.cwd), selection: execution.selection, access: accessFor(s), resume: sessionId })
      await beforeDeadline(admitEffect?.())
      ensureWorktree(stateDir(s.cwd), s.cwd, s.id)
      s.pending_steer = { note: steering, requested_at: new Date().toISOString(), phase: "signaling", caller_pid: process.pid, previous_output: run.output }
      save(s)
      let plannedSaved = false, counted = false, planned: PlannedRun | undefined
      try {
      if (!runner.cancel(run, s.cwd))
        throw new Error("Worker run is not owned by this bridge process; refusing to signal an unverified PID")
      let state = observe(execution).state
      const deadline = Date.now() + TERMINATION_WAIT_MS
      while (state === "running" && Date.now() < deadline) {
        await beforeDeadline(new Promise((resolve) => setTimeout(resolve, Math.min(100, deadlineTimeout(100)))))
        state = observe(execution).state
      }
      if (state === "running")
        throw new Error("Worker process did not terminate after interruption; inspect it before retrying")
      s.pending_steer.phase = "relaunching"
      const target: ProcessTarget = processTarget(execution)
      const output = join(stateDir(s.cwd), randomUUID() + (target.executor === "fx" ? ".fx.json" : ".ndjson"))
      planned = { output, errors: output + ".stderr", started_at: new Date().toISOString() }
      s.pending_steer.planned_run = planned
      save(s)
      plannedSaved = true
      activateProcess(s, target, launch(s, target,
        prompt(s) + "\nPARENT STEERING (same scope and write boundaries): " + steering, sessionId, planned))
      save(s)
      s.steers = (s.steers ?? 0) + 1
      counted = true
      finishSteer(s, "completed")
      return { session_id: s.id, backend: backendOf(s), status: "steered", interrupted: true,
        steers: s.steers, steer_limit: STEER_LIMIT }
      } catch (error) {
        if (plannedSaved && s.pending_steer?.phase === "relaunching" && (error instanceof SteerDeadlineError || (error as NodeJS.ErrnoException).code === "ETIMEDOUT"))
          return { session_id: s.id, backend: backendOf(s), status: "steering", interrupted: true,
            steers: s.steers ?? 0, steer_limit: STEER_LIMIT }
        const replacement = plannedSaved && planned ?
          (s.execution.kind === "process" && s.execution.run.output === planned.output ? s.execution.run : recoveredRun(planned)) : null
        if (replacement && s.execution.kind === "process") {
          activateProcess(s, processTarget(s.execution), replacement)
          if (!counted) s.steers = (s.steers ?? 0) + 1
          steerCleanup(() => finishSteer(s, "completed"))
          return { session_id: s.id, backend: backendOf(s), status: "steered", interrupted: true,
            steers: s.steers, steer_limit: STEER_LIMIT }
        }
        steerCleanup(() => finishSteer(s, "failed")); throw error
      }
    }))
  }
  ownerOpsRegistry.set(bridge, {
    inspection,
    setOwnerResolver(resolver) {
      ownerResolver = resolver
    },
    resumeForOwner(cwd, id, feedback, admitEffect) {
      return runResume(cwd, id, feedback, admitEffect)
    },
    steerForOwner(cwd, id, note, admitEffect) {
      return runSteer(cwd, id, note, admitEffect)
    },
    async cancelForOwner(cwd, id, admitEffect) {
      const result = await runCancel(cwd, id, true, admitEffect)
      return { interrupted: result.interrupted }
    },
  })
  return bridge
}
