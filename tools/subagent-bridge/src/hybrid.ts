import { cancelFxChildren, fxBudget, fxChildren, fxResult, fxRunGone, type FxAdapter, type FxSelection } from "./fx.ts"
import type { PiAdapter } from "./pi-adapter.ts"
import { randomUUID } from "node:crypto"
import { execFileSync } from "node:child_process"
import { existsSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { PreAdmissionError, checkedRepositoryPath, checkedWorktree } from "./bridge.ts"
import { LANE_PUSH_PERMISSION } from "./policy-data.generated.ts"
import { processStartTime, type CommandRun } from "./process-run.ts"
import { codexAvailable, codexResult, codexSession, cancelCodex, startCodex } from "./codex.ts"
import { activeWorktreeOwner, claimWorktree, ensureWorktree, releaseWorktree } from "./worktree-lease.ts"
import { releaseOwnTerminalLease } from "./inspect.ts"
import { acquireLock } from "./session-lock.ts"
import { resolveSessionLocation, type SessionLocation } from "./session-location.ts"

import { DELEGATION, isBridgeTier, type BridgeTier } from "./tier-policy.ts"
import { changes, currentBranch, git, laneHead, outside, readStateDir, stateDir } from "./git.ts"
import {
  acceptanceClaim, attentionOf, fallbackNotice, fallbackSource, incompleteContinuation, inspectSession, invalidStopContinuation, observeExecution, piRun, piSteerReceipt, quota,
  runnerStatus, settledState, type Inspection, type InspectionDeps, type Known,
} from "./inspect.ts"
import { ExhaustionStore, accountKey, type ExhaustedRoute, type RouteRef } from "./exhaustion.ts"
import { ensureOpenRouterApiKey, preflightOpenRouter } from "./openrouter.ts"
import {
  STEER_LIMIT, TURN_LIMIT_CONTINUATIONS, activatePi, activateProcess, admittingParentFrom, backendOf, decodeSession, encodeSession,
  executorOf, isSessionId, piFallbackPlan, processRun, processTarget, targetOf, transition, type FxFallbackPlan, type PiFallbackPlan, type ProcessExecution,
  type ProcessTarget, type ExecutionPlan, type Session, type SessionOwner,
} from "./session.ts"
import { PI_RUN_DEADLINE_MS } from "./tier-policy.ts"
import type { Access, PlannedRun } from "./launch.ts"
import { assertBridgeEnabled, assertBridgeParent, assertFxRuntimeEnabled, assertFxWorkerEnabled, bridgeDelegationEnabled, assertCodexBridgeWorkerEnabled, bridgePiProviderEnabled, codexBridgeWorkerEnabled, fxRuntimeEnabled, fxWorkerEnabled, readHarnessSwitches, type HarnessSwitches } from "./harnesses.ts"
import { FX_GATEWAY_PROVIDER, ROOT_PLANS, selectedPlan, type CliExecutor, type CliPin, type PiSelection, type RootPlan } from "./policy.ts"
import { jsonText, parseScope, requiredText as required, type Scope } from "./scope.ts"
import { beforeDeadline, deadlineTimeout, steerCleanup, steerDeadline, SteerDeadlineError } from "./steer-deadline.ts"
import { workerEnvironment, contributorAllowed, contributorModel } from "./worker-env.ts"
import { questionNotice, questionsForSession, replyToQuestion } from "./pi-supervisor.ts"
import { ownerRecordStatus } from "./owner-record.ts"
import { BUDGET_WAIT, HostBudgetBusyError, launchWhenAdmitted, leafOf, notAdmittedByHost, releaseLeaf, waitingForBudget, type BudgetWait } from "./admission.ts"
export type RoutedTier = BridgeTier
export type { Scope } from "./scope.ts"
const TERMINATION_WAIT_MS = 2000
const INVALID_STOP_CONTINUATION_NOTE = "No listed stop condition applies; continue until the acceptance proof holds or a listed stop condition is established"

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
  return "subagent-bridge watch " + JSON.stringify(dirname(dirname(stateDir(s.cwd)))) + " " + s.id
}
function pathFor(cwd: string, id: string): string {
  if (!isSessionId(id)) throw new Error("Invalid worker ID")
  return join(stateDir(cwd), id + ".json")
}
type ExhaustibleTarget = ProcessTarget | { readonly executor: "pi"; readonly selection: PiSelection }
function routeRef(target: ExhaustibleTarget): RouteRef | null {
  if (target.executor === "fx") return { executor: "fx", provider: target.selection.provider, model: target.selection.model }
  if (target.executor === "pi") return { executor: "pi", providerID: target.selection.providerID, id: target.selection.id }
  return { executor: target.executor, model: target.selection.model }
}
function activeExhaustion(cwd: string, target: ExhaustibleTarget): ExhaustedRoute | null {
  const ref = routeRef(target)
  return ref ? new ExhaustionStore(stateDir(cwd)).activeRoute(ref) : null
}
function exhaustionLabel(target: ExhaustibleTarget, entry: ExhaustedRoute): string {
  const name = target.executor === "pi" ? target.selection.providerID + "/" + target.selection.id
    : target.executor === "fx" ? target.selection.provider + "/" + target.selection.model : target.executor
  const reason = entry.reason.split("\n", 1)[0].slice(0, 120)
  return name + " (exhausted until " + new Date(entry.until).toISOString() + (reason ? ": " + reason : "") + ")"
}
function save(s: Session): void {
  const path = pathFor(s.cwd, s.id), tmp = path + "." + randomUUID() + ".tmp"
  try {
    writeFileSync(tmp, jsonText(encodeSession(s)), { mode: 0o600 })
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
/** A fallback must not compete for memory with the ended run it replaces. */
async function releaseEndedLeaf(s: Session): Promise<void> {
  if (s.execution.kind === "transition") return
  const executor = s.execution.kind === "pi" ? "pi" : s.execution.executor
  const output = s.execution.kind === "pi" ? piRun(stateDir(s.cwd), s.execution.session_id)?.output : s.execution.run.output
  if (output) await releaseLeaf(leafOf(executor, output))
}
function admittedAttribution(s: Session): string {
  const target = targetOf(s)
  if (target.executor === "pi") return target.selection.providerID + "/" + target.selection.id
  if (target.executor === "fx") return target.selection.provider + "/" + target.selection.model
  if (target.executor === "codex") return "openai/" + target.selection.model
  throw new Error("Unknown executor")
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
      "A nested child may not delegate again; never launch a new subagent-bridge CLI/MCP session yourself.",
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

export function makeHybridBridge(api: PiAdapter, codex = { start: startCodex, status: codexResult, cancel: cancelCodex, available: codexAvailable, session: codexSession },
  resolvePolicy: ((tier: BridgeTier) => ExecutionPlan) | undefined = undefined, fx?: FxAdapter, switches?: HarnessSwitches,
  gates: { readonly openRouter?: () => Promise<string | null>; readonly budgetWait?: BudgetWait } = {}) {
  const planFor = (tier: BridgeTier): ExecutionPlan => resolvePolicy?.(tier) ?? selectedPlan(ROOT_PLANS[tier], switches ?? readHarnessSwitches())
  const inspection: InspectionDeps = { api, codex, fx: { status: fxResult } }
  let ownerResolver: OwnerResolver | undefined
  function runnerFor(executor: CliExecutor) {
    switch (executor) {
      case "fx": { if (!fx) throw new Error("FX adapter unavailable"); return fx }
      case "codex": return codex
    }
  }
  function tokenPassEnabled(): boolean {
    return (switches ?? readHarnessSwitches())["vercel-token-pass"]
  }
  function fxGatewayTargetFor(plan: RootPlan | FxFallbackPlan): ProcessTarget | undefined {
    if (plan.fxGateway === undefined || !fxWorkerEnabled(switches) || !tokenPassEnabled()) return undefined
    return { executor: "fx", selection: plan.fxGateway }
  }
  function targetEnabled(target: ExhaustibleTarget): boolean {
    return bridgeDelegationEnabled(switches) && (target.executor === "pi" ? bridgePiProviderEnabled(target.selection.providerID, switches)
      : target.executor === "fx" ? fxWorkerEnabled(switches) && (target.selection.provider === FX_GATEWAY_PROVIDER ? tokenPassEnabled() : true)
      : codexBridgeWorkerEnabled(switches))
  }
  function assertTargetEnabled(target: ExhaustibleTarget): void {
    assertBridgeEnabled(switches)
    if (target.executor === "fx") {
      assertFxWorkerEnabled(switches)
      if (target.selection.provider === FX_GATEWAY_PROVIDER && !tokenPassEnabled())
        throw new Error("FX Vercel Token Pass provider is disabled in harnesses.json")
      return
    }
    if (target.executor !== "pi") { assertCodexBridgeWorkerEnabled(switches); return }
    if (!targetEnabled(target)) throw new Error(`Pi provider ${target.selection.providerID} is disabled in harnesses.json`)
  }
  /** An admitted FX session continues while the FX runtime is enabled, even after new admissions move off FX. */
  function targetContinuable(target: ExhaustibleTarget): boolean {
    return target.executor === "fx" ? bridgeDelegationEnabled(switches) && fxRuntimeEnabled(switches) : targetEnabled(target)
  }
  function assertTargetContinuable(target: ExhaustibleTarget): void {
    if (target.executor !== "fx") { assertTargetEnabled(target); return }
    assertBridgeEnabled(switches)
    assertFxRuntimeEnabled(switches)
  }
  function fxTargetFor(plan: RootPlan): ProcessTarget | undefined {
    if (plan.fx === undefined || !fxWorkerEnabled(switches)) return undefined
    return { executor: "fx", selection: plan.fx }
  }
  function planEnabled(plan: ExecutionPlan): boolean {
    if (!bridgeDelegationEnabled(switches)) return false
    if (plan.kind === "leaf") return targetEnabled(plan.target)
    return plan.pi.some(selection => targetEnabled({ executor: "pi", selection })) ||
      ("terminal" in plan && plan.terminal !== undefined && targetEnabled({ executor: "pi", selection: plan.terminal })) ||
      (plan.kind !== "pi-only" && (codexBridgeWorkerEnabled(switches) ||
        (plan.kind === "fx-fallback" && fxWorkerEnabled(switches)) ||
        (plan.kind === "codex-last" && fxTargetFor(plan) !== undefined)))
  }
  async function openRouterGate(): Promise<string | null> {
    if (gates.openRouter) return gates.openRouter()
    try {
      if (!ensureOpenRouterApiKey()) return "OpenRouter credentials unavailable (vault OPENROUTER_API_KEY)"
      await preflightOpenRouter({ key: process.env.OPENROUTER_API_KEY ?? "" })
      return null
    } catch (error) { return String(error) }
  }
  /** After a pool cooldown expires, exactly one worker may probe the route; others select another route immediately. */
  async function tryOpenRouterProbe(store: ExhaustionStore, ref: RouteRef): Promise<"acquired" | "free" | "held"> {
    if (!store.expiredEntry(ref)) return "free"
    return await store.acquireProbe(accountKey(ref)) ? "acquired" : "held"
  }
  async function releaseOpenRouterProbe(cwd: string, ref: RouteRef): Promise<void> {
    try { await new ExhaustionStore(stateDir(cwd)).releaseProbe(accountKey(ref)) } catch { /* lease expires on its own */ }
  }
  function runnerAvailable(target: ProcessTarget): boolean {
    return target.executor === "fx" ? fx?.available(target.selection) === true : codex.available(switches)
  }
  function targetAvailable(target: ProcessTarget): boolean {
    return targetEnabled(target) && runnerAvailable(target)
  }
  function observe(execution: ProcessExecution) {
    return runnerStatus(inspection, execution)
  }
  function accessFor(s: Session): Access {
    return s.tier === "scout" ? { kind: "read-only" } : { kind: "write" }
  }
  /** Child pins come from the bridge's own policy for each tier the root may delegate to, never from the model. */
  function childPins(tier: BridgeTier, provider?: string): Partial<Record<BridgeTier, FxSelection>> {
    const pins: Partial<Record<BridgeTier, FxSelection>> = {}
    for (const child of DELEGATION[tier]) {
      if (!isBridgeTier(child)) continue
      let plan: ExecutionPlan
      try { plan = planFor(child) } catch { continue }
      const ladderFx = plan.kind === "fx-fallback" || plan.kind === "codex-last" ? plan : undefined
      const selection = plan.kind === "leaf" && plan.target.executor === "fx" ? plan.target.selection
        : ladderFx && fxWorkerEnabled(switches)
          ? (provider === FX_GATEWAY_PROVIDER ? ladderFx.fxGateway ?? ladderFx.fx : ladderFx.fx)
          : undefined
      if (selection) pins[child] = selection
    }
    return pins
  }
  function launch(s: Session, target: ProcessTarget, text: string, resume?: string, planned_run?: PlannedRun): CommandRun {
    if (resume === undefined) assertTargetEnabled(target)
    else assertTargetContinuable(target)
    const request = { directory: s.cwd, logDirectory: stateDir(s.cwd), prompt: text, selection: target.selection, resume, ...(planned_run ? { planned_run } : {}) }
    switch (target.executor) {
      case "fx": { if (!fx) throw new Error("FX adapter unavailable"); return fx.start({ ...request, selection: target.selection, access: accessFor(s), delegation: { selections: childPins(s.tier, target.selection.provider) } }) }
      case "codex": return codex.start({ ...request, access: accessFor(s) }, switches)
    }
  }
  async function fallbackToProcess(s: Session, target: ProcessTarget, reason: string, detail?: unknown): Promise<Session> {
    if (!targetAvailable(target)) throw new NothingAdmittedError(reason + "; " + target.executor + " unavailable")
    if (!untouched(s)) throw new Error("Fallback forbidden after partial edits; inspect the worktree")
    ensureWorktree(stateDir(s.cwd), s.cwd, s.id)
    transition(s, target)
    s.fallback_reason = reason
    if (detail !== undefined) s.fallback_detail = (typeof detail === "string" ? detail : JSON.stringify(detail)).slice(0, 2000)
    s.attempts = 1
    save(s)
    activateProcess(s, target, await launchWhenAdmitted(() => launch(s, target, prompt(s))))
    save(s)
    return s
  }
  async function availablePi(plan: PiFallbackPlan, from: number, cwd: string, skipped: string[] = [], candidates: readonly PiSelection[] = plan.pi): Promise<{ selection: PiSelection; next: number } | null> {
    assertBridgeEnabled(switches)
    const store = new ExhaustionStore(stateDir(cwd))
    for (let index = from; index < candidates.length; index++) {
      assertBridgeEnabled(switches)
      const candidate = candidates[index]
      if (!bridgePiProviderEnabled(candidate.providerID, switches)) continue
      if (contributorModel(candidate.providerID, candidate.id) && !contributorAllowed(cwd)) continue
      const target = { executor: "pi" as const, selection: candidate }
      const exhausted = store.activeRoute(routeRef(target)!)
      if (exhausted) { skipped.push(exhaustionLabel(target, exhausted)); continue }
      let probeHeld = false
      if (candidate.providerID === "openrouter") {
        const gate = await openRouterGate()
        if (gate) { skipped.push(candidate.providerID + "/" + candidate.id + " (" + gate + ")"); continue }
        const probe = await tryOpenRouterProbe(store, routeRef(target)!)
        if (probe === "held") { skipped.push(candidate.providerID + "/" + candidate.id + " (half-open probe in flight)"); continue }
        probeHeld = probe === "acquired"
      }
      try {
        if ((await api(candidate).modelCheck(cwd)).available) return { selection: candidate, next: index + 1 }
      } catch { }
      if (probeHeld) await releaseOpenRouterProbe(cwd, routeRef(target)!)
    }
    return null
  }
  /** No route was admitted and no worker process was started, so the worktree lease can be released. */
  class NothingAdmittedError extends Error {}
  /** Runs a relaunch. When the host admits no worker, the session record and its lease return to their state before it. */
  async function relaunch(s: Session, launchWorker: () => Promise<void>): Promise<void> {
    const before = structuredClone(s), leaseDir = stateDir(s.cwd)
    const held = activeWorktreeOwner(leaseDir, s.cwd) === s.id
    try { await launchWorker() } catch (error) {
      if (notAdmittedByHost(error)) {
        save(before)
        if (!held) releaseWorktree(leaseDir, s.cwd, s.id)
      }
      throw error
    }
  }
  class PiUnavailableError extends NothingAdmittedError {}
  /** The final Codex route of a codex-last plan, taken only when every earlier route is unavailable or failed before edits. */
  async function fallbackToCodex(s: Session, plan: RootPlan, reason: string, detail?: unknown): Promise<Session> {
    const target: ProcessTarget = { executor: "codex", selection: plan.codex }
    const exhausted = activeExhaustion(s.cwd, target)
    if (exhausted) throw new NothingAdmittedError("Codex is " + exhaustionLabel(target, exhausted) + "; no unexhausted bridge route remains")
    return fallbackToProcess(s, target, reason, detail)
  }
  async function fallbackToFx(s: Session, target: ProcessTarget, reason: string, detail?: unknown): Promise<Session> {
    const exhausted = activeExhaustion(s.cwd, target)
    if (exhausted) throw new NothingAdmittedError("FX is " + exhaustionLabel(target, exhausted) + "; no unexhausted bridge route remains")
    return fallbackToProcess(s, target, reason, detail)
  }
  /** Continue on Codex, then FX when opted in, or on the terminal OpenRouter route when earlier routes are unavailable. Pre-edits only; fallbackToPi/fallbackToProcess enforce that. */
  async function continueAfterPiUnavailable(s: Session, plan: RootPlan, reason: string, detail?: unknown, skipped: string[] = []): Promise<Session> {
    const codexTarget: ProcessTarget = { executor: "codex", selection: plan.codex }
    if (targetAvailable(codexTarget) && !activeExhaustion(s.cwd, codexTarget))
      return fallbackToCodex(s, plan, reason, detail)
    const fxTarget = fxTargetFor(plan)
    const fxExhausted = fxTarget ? activeExhaustion(s.cwd, fxTarget) : null
    if (fxTarget && !fxExhausted && targetAvailable(fxTarget))
      return fallbackToFx(s, fxTarget, reason.includes("continued on Codex") ? reason.replace("continued on Codex", "continued on FX") : "Earlier enabled routes are unavailable; continued on FX before edits.", detail)
    if (fxTarget && fxExhausted) skipped.push(exhaustionLabel(fxTarget, fxExhausted))
    const codexExhausted = activeExhaustion(s.cwd, codexTarget)
    const fxReason = fxTarget ? (fxExhausted ? exhaustionLabel(fxTarget, fxExhausted) : "is unavailable") : null
    const gatewayTarget = fxGatewayTargetFor(plan)
    const gatewayExhausted = gatewayTarget ? activeExhaustion(s.cwd, gatewayTarget) : null
    if (gatewayTarget && !gatewayExhausted && targetAvailable(gatewayTarget))
      return fallbackToFx(s, gatewayTarget, "Earlier enabled routes unavailable; continued on FX Vercel Token Pass before edits.", detail)
    if (gatewayTarget && gatewayExhausted) skipped.push(exhaustionLabel(gatewayTarget, gatewayExhausted))
    const gatewayReason = gatewayTarget ? (gatewayExhausted ? exhaustionLabel(gatewayTarget, gatewayExhausted) : "is unavailable") : null
    if (plan.terminal && bridgePiProviderEnabled(plan.terminal.providerID, switches)) {
      try {
        return await fallbackToPi(s, plan, "Earlier enabled routes are unavailable; continued on the terminal OpenRouter route before edits.", detail, skipped, [plan.terminal])
      } catch (error) {
        if (!(error instanceof PiUnavailableError)) throw error
        const routes = ["Codex route " + (codexExhausted ? exhaustionLabel(codexTarget, codexExhausted) : "is unavailable")]
        if (fxReason !== null) routes.push("FX route " + fxReason)
        if (gatewayReason !== null) routes.push("FX gateway route " + gatewayReason)
        throw new NothingAdmittedError(routes.join("; ") + "; terminal OpenRouter route also unavailable: " + error.message)
      }
    }
    if (fxTarget || gatewayTarget) {
      const routes = ["Codex route " + (codexExhausted ? exhaustionLabel(codexTarget, codexExhausted) : "is unavailable")]
      if (fxReason !== null) routes.push("FX route " + fxReason)
      if (gatewayReason !== null) routes.push("FX gateway route " + gatewayReason)
      throw new NothingAdmittedError(routes.join("; ") + "; no unexhausted bridge route remains")
    }
    if (!codexBridgeWorkerEnabled(switches)) throw new NothingAdmittedError("No enabled bridge route remains; Codex bridge worker is disabled")
    return fallbackToCodex(s, plan, reason, detail)
  }
  async function fallbackToPiThenCodex(s: Session, plan: PiFallbackPlan, reason: string, detail?: unknown, skipped: string[] = []): Promise<Session> {
    try {
      return await fallbackToPi(s, plan, reason, detail, skipped)
    } catch (error) {
      if (!(error instanceof PiUnavailableError) || plan.kind !== "codex-last") throw error
      return continueAfterPiUnavailable(s, plan, "Earlier enabled routes are unavailable; continued on Codex before edits.", detail, skipped)
    }
  }
  async function fallbackToPi(s: Session, plan: PiFallbackPlan, reason: string, detail?: unknown, skipped: string[] = [], candidates: readonly PiSelection[] = plan.pi): Promise<Session> {
    assertBridgeEnabled(switches)
    if (!untouched(s)) throw new Error("Fallback forbidden after partial edits; inspect the worktree")
    if (s.execution.kind === "process" && observe(s.execution).state !== "failed")
      throw new Error("Worker process is not known terminal; Pi fallback refused")
    ensureWorktree(stateDir(s.cwd), s.cwd, s.id)
    let next = 0
    for (;;) {
      const available = await availablePi(plan, next, s.cwd, skipped, candidates)
      if (!available) throw new PiUnavailableError("Pinned Pi fallback models are unavailable" +
        (skipped.length ? ": " + skipped.join("; ") : ""))
      const { selection } = available
      assertTargetEnabled({ executor: "pi", selection })
      next = available.next
      const worker = api(selection)
      transition(s, { executor: "pi", selection }, true)
      s.fallback_reason = reason
      if (detail !== undefined)
        s.fallback_detail = (typeof detail === "string" ? detail : JSON.stringify(detail)).slice(0, 2000)
      s.attempts = 1
      save(s)
      try {
        const admitted = await worker.start(s.cwd, s.title, prompt(s), s.tier === "scout")
        activatePi(s, selection, admitted.session_id)
        save(s)
        if (selection.providerID === "openrouter")
          await releaseOpenRouterProbe(s.cwd, { executor: "pi", providerID: selection.providerID, id: selection.id })
        return s
      } catch (error) {
        if (selection.providerID === "openrouter")
          await releaseOpenRouterProbe(s.cwd, { executor: "pi", providerID: selection.providerID, id: selection.id })
        if (notAdmittedByHost(error)) throw error
        if (error instanceof PreAdmissionError) {
          if (plan.kind === "codex-last" && codexBridgeWorkerEnabled(switches)) transition(s, { executor: "codex", selection: plan.codex })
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
  async function admitOrRelease(s: Session, leaseDir: string, admit: () => Promise<Session>): Promise<void> {
    try { await admit() } catch (error) {
      if (error instanceof NothingAdmittedError || error instanceof PreAdmissionError || notAdmittedByHost(error)) {
        try { releaseWorktree(leaseDir, s.cwd, s.id) } catch (releaseError) {
          throw new Error(String(error) + "; the worktree lease was not released: " + String(releaseError), { cause: error })
        }
      }
      throw error
    }
  }
  async function continuePiInvalidStop(s: Session, selection: PiSelection, sessionId: string): Promise<void> {
    const dispatch = await api(selection).preflightResume(s.cwd, sessionId, INVALID_STOP_CONTINUATION_NOTE)
    await relaunch(s, async () => {
      ensureWorktree(stateDir(s.cwd), s.cwd, s.id)
      s.continuations = (s.continuations ?? 0) + 1
      transition(s, { executor: "pi", selection }, true)
      save(s)
      await dispatch()
      activatePi(s, selection, sessionId)
      save(s)
    })
  }
  async function continueProcessInvalidStop(s: Session, execution: ProcessExecution, target: ProcessTarget, sessionId: string): Promise<void> {
    if (execution.executor === "fx") {
      if (!fx?.available(execution.selection)) throw new Error("Pinned FX runtime unavailable; cannot continue")
      fx.preflightResume({ directory: s.cwd, logDirectory: stateDir(s.cwd), selection: execution.selection, access: accessFor(s), resume: sessionId })
    }
    const text = prompt(s) + "\nCONTINUE THE SAME TASK FROM WHERE THE PREVIOUS TURN ENDED WITHOUT A LISTED STOP CONDITION: " + INVALID_STOP_CONTINUATION_NOTE
    await relaunch(s, async () => {
      ensureWorktree(stateDir(s.cwd), s.cwd, s.id)
      s.continuations = (s.continuations ?? 0) + 1
      transition(s, target)
      s.cancel_requested = false
      save(s)
      activateProcess(s, target, launch(s, target, text, sessionId))
      save(s)
    })
  }
  async function advance(cwd: unknown, id: unknown, reconcileDetached = false, options?: { mutating?: boolean; continueInvalidStop?: boolean }): Promise<{ session: Session; known?: Known }> {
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
      const ended = structuredClone(s)
      const stopped = (error: unknown, label: string, blocked: string): NonNullable<Known["blocked"]> => {
        if (error instanceof HostBudgetBusyError) {
          s = ended
          save(s)
          return { state: "queued", notice: "The fallback waits for room on this host, and the next worker_status starts it: " + error.message }
        }
        s.fallback_blocked = label + String(error)
        save(s)
        return { state: blocked, notice: s.fallback_blocked }
      }
      if (source && clean) await releaseEndedLeaf(s)
      const currentPi = s.execution.kind === "pi" ? s.execution.selection : undefined
      const currentPiIndex = source?.kind === "pi" && currentPi ? source.plan.pi.findIndex(pin =>
        pin.providerID === currentPi.providerID && pin.id === currentPi.id && pin.variant === currentPi.variant) : -1
      const remainingPi = source?.kind === "pi" && currentPiIndex >= 0 ? source.plan.pi.slice(currentPiIndex + 1) : []
      if (source?.kind === "pi" && clean && source.plan.kind === "codex-last" &&
          (remainingPi.some(pin => bridgePiProviderEnabled(pin.providerID, switches)) || targetAvailable({ executor: "codex", selection: source.plan.codex }) ||
           fxTargetFor(source.plan) !== undefined ||
           (source.plan.terminal !== undefined && targetEnabled({ executor: "pi", selection: source.plan.terminal })))) {
        try {
          const reason = "Pi provider/model unavailable during execution; no edits existed, so the task continued on an approved route."
          try {
            await fallbackToPi(s, source.plan, reason, observation.error, [], remainingPi)
          } catch (error) {
            if (!(error instanceof PiUnavailableError)) throw error
            await continueAfterPiUnavailable(s, source.plan, reason, observation.error)
          }
          state = "running"
          known = undefined
        } catch (fallbackError) {
          const blocked = stopped(fallbackError, "Codex fallback blocked: ", "blocked_fallback")
          known = { observation, blocked }
          state = blocked.state
        }
      } else if (source?.kind === "pi" && clean && source.plan.kind === "fx-fallback") {
        const current = s.execution.kind === "pi" ? s.execution.selection : undefined
        const at = current === undefined ? -1 : source.plan.pi.findIndex(pin =>
          pin.providerID === current.providerID && pin.id === current.id && pin.variant === current.variant)
        try {
          await fallbackToPi(s, source.plan, "Pi provider/model unavailable during execution; no edits existed, so the task continued on the next approved Pi route.", observation.error, [], source.plan.pi.slice(at + 1))
          state = "running"
          known = undefined
        } catch (fallbackError) {
          const blocked = stopped(fallbackError, "Fallback blocked: ", "blocked_fallback")
          known = { observation, blocked }
          state = blocked.state
        }
      } else if (source?.kind === "fx" && clean) {
        try {
          transition(s, source.from)
          save(s)
          if (source.plan.kind === "fx-fallback") {
            const codexTarget: ProcessTarget = { executor: "codex", selection: source.plan.codex }
            const gatewayTarget = fxGatewayTargetFor(source.plan)
            const currentProvider = s.execution.kind === "process" && s.execution.executor === "fx" ? s.execution.selection.provider : undefined
            if (gatewayTarget && currentProvider !== FX_GATEWAY_PROVIDER && targetAvailable(gatewayTarget) && !activeExhaustion(s.cwd, gatewayTarget))
              await fallbackToProcess(s, gatewayTarget, "FX OpenCode Go provider exhausted or unavailable; continued on FX Vercel Token Pass before edits.", observation.error)
            else if (targetAvailable(codexTarget) && !activeExhaustion(s.cwd, codexTarget))
              await fallbackToProcess(s, codexTarget, "FX provider/model exhausted or unavailable; continued on Codex before edits.", observation.error)
            else await fallbackToPi(s, source.plan, "Earlier enabled routes unavailable; continued on an approved Pi provider.", observation.error)
          } else if (source.plan.terminal && bridgePiProviderEnabled(source.plan.terminal.providerID, switches)) {
            try {
              await fallbackToPi(s, source.plan, "FX provider/model exhausted or unavailable; continued on the terminal OpenRouter route before edits.", observation.error, [], [source.plan.terminal])
            } catch (error) {
              if (!(error instanceof PiUnavailableError)) throw error
              throw new Error("FX route exhausted or unavailable; terminal OpenRouter route also unavailable: " + error.message)
            }
          } else {
            throw new Error("FX provider/model exhausted or unavailable; no approved fallback route remains")
          }
          state = "running"
          known = undefined
        } catch (fallbackError) {
          const blocked = stopped(fallbackError, "Fallback blocked: ", s.execution.kind === "transition" ? "blocked_admission" : "blocked_fallback")
          known = { observation, blocked }
          state = blocked.state
        }
      } else if (source?.kind === "codex" && clean) {
        try {
          const plan = source.plan
          const fxTarget = plan.kind === "codex-last" ? fxTargetFor(plan) : undefined
          if (fxTarget && !activeExhaustion(s.cwd, fxTarget) && targetAvailable(fxTarget)) {
            await fallbackToFx(s, fxTarget, "Codex provider/model unavailable; continued on FX before edits.", observation.error)
          } else {
            try {
              await fallbackToPi(s, piFallbackPlan(plan), "Codex provider/model unavailable; continued on an approved Pi provider before edits.", observation.error)
            } catch (error) {
              if (!(error instanceof PiUnavailableError) || !("terminal" in plan) || plan.terminal === undefined) throw error
              try {
                await fallbackToPi(s, plan, "Earlier enabled routes are unavailable; continued on the terminal OpenRouter route before edits.", observation.error, [], [plan.terminal])
              } catch (terminalError) {
                if (!(terminalError instanceof PiUnavailableError) || !fxTarget) throw terminalError
                const exhausted = activeExhaustion(s.cwd, fxTarget)
                throw new Error(terminalError.message + " (FX route " + (exhausted ? exhaustionLabel(fxTarget, exhausted) : "is unavailable") + ")")
              }
            }
          }
          state = "running"
          known = undefined
        } catch (fallbackError) {
          const blocked = stopped(fallbackError, "Fallback blocked: ", s.execution.kind === "transition" ? "blocked_admission" : "blocked_fallback")
          known = { observation, blocked }
          state = blocked.state
        }
      }
      if (options?.continueInvalidStop && state === "succeeded" &&
          invalidStopContinuation(observation.final_text, s.scope.stop_on) && untouched(s) &&
          (s.continuations ?? 0) < TURN_LIMIT_CONTINUATIONS && observation.pending_questions.length === 0) {
        const execution = s.execution
        if (execution.kind === "pi") {
          if (targetEnabled({ executor: "pi", selection: execution.selection })) {
            await continuePiInvalidStop(s, execution.selection, execution.session_id)
            state = "running"
            known = undefined
          }
        } else if (execution.kind === "process") {
          const target = processTarget(execution)
          if (targetContinuable(target) && runnerAvailable(target)) {
            const sessionId = observation.session_id ?? (execution.executor === "codex"
              ? codex.session(execution.run) : fx?.session(execution.run, execution.selection) ?? null)
            if (sessionId) {
              await continueProcessInvalidStop(s, execution, target, sessionId)
              state = "running"
              known = undefined
            }
          }
        }
      }
      releaseOwnTerminalLease(stateDir(s.cwd), s, state)
      return { session: s, ...(known ? { known } : {}) }
    }, options)
  }
  function statusResponse(i: Inspection, stateDirectory: string) {
    const s = i.session
    const read = i.worktree.kind === "read" ? i.worktree : null
    const head_unchanged = read ? read.head === s.scope.base_revision : "unknown"
    const lane = read ? laneHead(s) : { head_on_lane: "unknown" as const, commits_since_base: "unknown" as const }
    const last_assistant_text = i.observation.final_text?.slice(-5000) ?? null
    const state = i.state === "succeeded" && i.acceptance_claim !== "met" ? "incomplete" : i.state
    const changed_paths = read ? read.changed_paths : "unknown"
    const out_of_scope_paths = read ? read.out_of_scope_paths : "unknown"
    return {
      session_id: s.id, backend: backendOf(s), tier: s.tier, model: i.route.model, effort: i.route.effort,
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
      const plan = planFor(tierInput)
      function processLane(target: ProcessTarget) {
        return { backend: target.executor, ...target.selection, ...quotaOf(target, targetAvailable(target)) }
      }
      function quotaOf(target: ExhaustibleTarget, available: boolean): { available: boolean; issue?: string } {
        const exhausted = activeExhaustion(dir, target)
        return exhausted ? { available: false, issue: exhaustionLabel(target, exhausted) } : { available }
      }
      if (plan.kind === "leaf") return { primary: targetEnabled(plan.target)
        ? processLane(plan.target)
        : { backend: "none", model: null, available: false, issue: "No enabled routes for this tier in harnesses.json" }, fallback: null }
      const terminalPin = "terminal" in plan && plan.terminal !== undefined ? plan.terminal
        : plan.kind === "fx-fallback" ? plan.pi.find(pin => pin.providerID === "openrouter") : undefined
      const enabledPi = plan.pi.filter(pin => (plan.kind !== "fx-fallback" || pin !== terminalPin) && bridgePiProviderEnabled(pin.providerID, switches))
      const piLanes = await Promise.all(enabledPi.map(async model => {
        if (model.providerID === "openrouter") return { backend: "pi", model, available: false, issue: "OpenRouter ZDR/budget preflight required at admission" }
        try { return { backend: "pi", model, ...quotaOf({ executor: "pi", selection: model }, (await api(model).modelCheck(dir)).available) } }
        catch (error) { return { backend: "pi", model, available: false, issue: String(error) } }
      }))
      const piLane = piLanes[0] ?? null
      const none = { backend: "none", model: null, available: false, issue: "No enabled routes for this tier in harnesses.json" }
      const terminal = terminalPin !== undefined && bridgePiProviderEnabled(terminalPin.providerID, switches) ? terminalPin : null
      const terminalLane = terminal ? { backend: "pi", model: terminal,
        available: false,
        issue: "Terminal OpenRouter route: admitted only after every included route, and only when the ZDR/budget preflight passes at admission" } : null
      if (plan.kind === "pi-only") return {
        primary: piLane ?? none, fallback: piLanes[1] ?? terminalLane, codex: null,
        pi_fallback: null, terminal: terminalLane,
        note: terminal || piLanes.length > 1
          ? "The expert lane admits its pinned Max routes in order; fallback is admission-only, and no other model may substitute."
          : "The expert lane admits only its pinned provider; when it is disabled or unavailable, admission is blocked without fallback.",
      }
      const codexLane = codexBridgeWorkerEnabled(switches)
        ? processLane({ executor: "codex", selection: plan.codex }) : null
      const fxTarget = plan.kind === "fx-fallback" ? { executor: "fx" as const, selection: plan.fx }
        : fxTargetFor(plan)
      const fxLane = fxTarget
        ? processLane(fxTarget) : null
      const fxGatewayTarget = fxGatewayTargetFor(plan)
      const fxGatewayLane = fxGatewayTarget ? processLane(fxGatewayTarget) : null
      const lanes = (plan.kind === "fx-fallback" ? [fxLane, fxGatewayLane, codexLane, ...piLanes, terminalLane]
        : plan.kind === "codex-last" ? [...piLanes, codexLane, fxLane, fxGatewayLane, terminalLane] : [codexLane, ...piLanes])
        .filter(lane => lane !== null)
      return {
        primary: lanes[0] ?? none, fallback: lanes[1] ?? null,
        codex: codexLane, fx: fxLane, fx_gateway: fxGatewayLane, pi_fallback: piLane,
        terminal: terminalLane,
      }
    },
    async start(cwd: unknown, title: unknown, tierInput: unknown, scopeInput: unknown, brief: unknown) {
      return waitingForBudget(gates.budgetWait ?? BUDGET_WAIT, () => runStart(cwd, title, tierInput, scopeInput, brief))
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
      const advanced = await advance(cwd, id, !!detached, { mutating: false, continueInvalidStop: true })
      const stateDirectory = readStateDir(advanced.session.cwd)
      return statusResponse(await inspectSession(advanced.session, stateDirectory, inspection, advanced.known), stateDirectory)
    },
    async resume(cwd: unknown, id: unknown, feedback: unknown, extension?: { extend_attempts: number; extension_reason: string }) {
      return waitingForBudget(gates.budgetWait ?? BUDGET_WAIT, () => runResume(cwd, id, feedback, undefined, extension))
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
        assertTargetContinuable(targetOf(s))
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
  async function runStart(cwd: unknown, title: unknown, tierInput: unknown, scopeInput: unknown, brief: unknown) {
    assertBridgeEnabled(switches)
    const dir = checkedWorktree(cwd, true)
    if (!isBridgeTier(tierInput)) throw new Error("Unknown bridge tier")
    if (git(dir, "status", "--porcelain", "--untracked-files=all")) throw new Error("Worker worktree must start clean")
    const task = required(brief, "brief", 32000)
    const admitting_parent = admittingParentFrom(process.env)
    const plan = planFor(tierInput)
    if (!planEnabled(plan)) throw new Error("No enabled routes for this tier in harnesses.json")
    if (plan.kind === "leaf") {
      if (activeWorktreeOwner(stateDir(dir), dir)) throw new Error("Worktree already has an active worker")
      const target: ProcessTarget = plan.target
      const available = targetAvailable(target)
      if (!available) throw new Error("Pinned leaf runtime/model unavailable. No fallback.")
      const s: Session = { id: "usrw_" + randomUUID(), cwd: dir, tier: tierInput,
        title: required(title, "title", 100), scope: scopeFor(scopeInput, tierInput, dir),
        task, lane_branch: currentBranch(dir), plan, execution: { kind: "transition", to: target }, attempts: 0,
        ...(admitting_parent === undefined ? {} : { admitting_parent }) }
      const leaseDir = stateDir(dir)
      await claimAdmission(s, leaseDir)
      await admitOrRelease(s, leaseDir, async () => {
        activateProcess(s, target, await launchWhenAdmitted(() => launch(s, target, prompt(s))))
        return s
      })
      s.attempts = 1
      save(s)
      return admission(s)
    }
    if (plan.kind === "pi-only") {
      const leaseDir = stateDir(dir)
      if (activeWorktreeOwner(leaseDir, dir)) throw new Error("Worktree already has an active worker")
      const store = new ExhaustionStore(leaseDir)
      const blocked: string[] = []
      let selection: PiSelection | undefined
      const expertCandidates: readonly PiSelection[] = plan.terminal ? [...plan.pi, plan.terminal] : plan.pi
      for (const candidate of expertCandidates) {
        const target = { executor: "pi" as const, selection: candidate }
        if (!targetEnabled(target)) continue
        const exhausted = store.activeRoute(routeRef(target)!)
        if (exhausted) { blocked.push(exhaustionLabel(target, exhausted)); continue }
        if (contributorModel(candidate.providerID, candidate.id) && !contributorAllowed(dir)) {
          blocked.push(candidate.providerID + "/" + candidate.id + " (contributor models disallowed by repository or environment policy)")
          continue
        }
        let probeHeld = false
        if (candidate.providerID === "openrouter") {
          const gate = await openRouterGate()
          if (gate) { blocked.push(candidate.providerID + "/" + candidate.id + " (" + gate + ")"); continue }
          const probe = await tryOpenRouterProbe(store, routeRef(target)!)
          if (probe === "held") { blocked.push(candidate.providerID + "/" + candidate.id + " (half-open probe in flight)"); continue }
          probeHeld = probe === "acquired"
        }
        let available = false, issue: string | null = null
        try { available = (await api(candidate).modelCheck(dir)).available }
        catch (error) { issue = String(error) }
        if (!available) {
          if (probeHeld) await releaseOpenRouterProbe(dir, routeRef(target)!)
          blocked.push(candidate.providerID + "/" + candidate.id + " variant " + candidate.variant + (issue ? " (" + issue + ")" : " (pinned Pi provider/model unavailable)"))
          continue
        }
        selection = candidate
        break
      }
      if (!selection)
        throw new Error("Expert admission blocked: no pinned lane could be admitted: " + blocked.join("; ") +
          (plan.terminal || expertCandidates.length > 1
            ? ". Retry when a pinned provider recovers; no other model may substitute for this lane."
            : ". This expert lane has no fallback; retry when its pinned provider recovers."))
      const admitted: PiSelection = selection
      const s: Session = { id: "usrw_" + randomUUID(), cwd: dir, tier: tierInput,
        title: required(title, "title", 100), scope: scopeFor(scopeInput, tierInput, dir),
        task, lane_branch: currentBranch(dir), plan, execution: { kind: "transition", to: { executor: "pi", selection: admitted } }, attempts: 0,
        ...(admitting_parent === undefined ? {} : { admitting_parent }) }
      await claimAdmission(s, leaseDir)
      try {
        assertTargetEnabled({ executor: "pi", selection: admitted })
        const started = await api(admitted).start(s.cwd, s.title, prompt(s), s.tier === "scout")
        activatePi(s, admitted, started.session_id)
        s.attempts = 1
        save(s)
        if (admitted.providerID === "openrouter")
          await releaseOpenRouterProbe(s.cwd, { executor: "pi", providerID: admitted.providerID, id: admitted.id })
      } catch (error) {
        if (String(error).includes("created but prompt admission failed"))
          throw new Error(String(error) + "; worktree lease retained for session " + s.id)
        releaseWorktree(leaseDir, dir, s.id)
        throw error
      }
      return admission(s)
    }
    if (plan.kind === "codex-last") {
      const s: Session = { id: "usrw_" + randomUUID(), cwd: dir, tier: tierInput,
        title: required(title, "title", 100), scope: scopeFor(scopeInput, tierInput, dir),
        task, lane_branch: currentBranch(dir), plan, execution: { kind: "transition", to: { executor: "pi", selection: plan.pi[0] } }, attempts: 0,
        ...(admitting_parent === undefined ? {} : { admitting_parent }) }
      const leaseDir = stateDir(dir)
      await claimAdmission(s, leaseDir)
      await admitOrRelease(s, leaseDir, () => fallbackToPiThenCodex(s, plan, "Selected the first enabled route."))
      return admission(s)
    }
    const codexTarget: ProcessTarget = { executor: "codex", selection: plan.codex }
    const fxTarget: ProcessTarget | undefined = plan.kind === "fx-fallback" ? { executor: "fx", selection: plan.fx } : undefined
    const gatewayTarget: ProcessTarget | undefined = plan.kind === "fx-fallback" ? fxGatewayTargetFor(plan) : undefined
    const first: ProcessTarget = fxTarget ?? codexTarget
    const s: Session = { id: "usrw_" + randomUUID(), cwd: dir, tier: tierInput,
      title: required(title, "title", 100), scope: scopeFor(scopeInput, tierInput, dir),
      task, lane_branch: currentBranch(dir), plan, execution: { kind: "transition", to: first }, attempts: 0,
      ...(admitting_parent === undefined ? {} : { admitting_parent }) }
    const leaseDir = stateDir(dir)
    await claimAdmission(s, leaseDir)
    if (targetAvailable(first) && !activeExhaustion(s.cwd, first)) {
      await admitOrRelease(s, leaseDir, async () => {
        activateProcess(s, first, await launchWhenAdmitted(() => launch(s, first, prompt(s))))
        return s
      })
      s.attempts = 1
      save(s)
      return admission(s)
    }
    s.fallback_reason = fxTarget
      ? "Pinned FX runtime/provider unavailable; continued on the next approved provider."
      : "Codex subscription unavailable; continued on the next approved provider."
    for (const target of fxTarget ? [...(gatewayTarget ? [gatewayTarget] : []), codexTarget] : []) {
      if (!targetAvailable(target) || activeExhaustion(s.cwd, target)) continue
      transition(s, target)
      save(s)
      // Commit an admission transition before spawning. If the launch is ambiguous, retain the lease.
      await admitOrRelease(s, leaseDir, async () => {
        activateProcess(s, target, await launchWhenAdmitted(() => launch(s, target, prompt(s))))
        return s
      })
      s.attempts = 1
      save(s)
      return admission(s)
    }
    await admitOrRelease(s, leaseDir, () => fallbackToPi(s, plan, fxTarget
      ? "Earlier enabled routes are unavailable; continued on an approved Pi provider."
      : "Selected an enabled Pi provider."))
    return admission(s)
  }
  async function runResume(cwd: unknown, id: unknown, feedback: unknown, admitEffect?: OwnerEffectAdmit, extension?: { extend_attempts: number; extension_reason: string }) {
    assertBridgeEnabled(switches)
    return withSessionLock(cwd, id, async (s) => {
      assertTargetContinuable(targetOf(s))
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
        assertTargetEnabled({ executor: "pi", selection })
        await relaunch(s, async () => {
          ensureWorktree(stateDir(s.cwd), s.cwd, s.id)
          if (useExtension && reason) s.attempt_extensions = [...s.attempt_extensions ?? [], { added, reason, at: new Date().toISOString() }]
          if (continuation) s.continuations = (s.continuations ?? 0) + 1
          else s.attempts++
          transition(s, { executor: "pi", selection }, true)
          save(s)
          await dispatch()
          activatePi(s, selection, sessionId)
          save(s)
        })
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
        const resumeId = previous.result.sessionId
        await admitEffect?.()
        const target: ProcessTarget = processTarget(execution)
        const continuationText = turnLimit
          ? "\nCONTINUE THE SAME TASK FROM WHERE THE TURN LIMIT STOPPED IT: "
          : "\nCONTINUE THE SAME TASK FROM WHERE THE PREVIOUS TURN ENDED WITHOUT AN ACCEPTANCE LINE: "
        const text = prompt(s) + (continuation ? continuationText : "\nSAME-SCOPE CORRECTION ONLY: ") + correction
        await relaunch(s, async () => {
          ensureWorktree(stateDir(s.cwd), s.cwd, s.id)
          if (useExtension && reason) s.attempt_extensions = [...s.attempt_extensions ?? [], { added, reason, at: new Date().toISOString() }]
          if (continuation) s.continuations = (s.continuations ?? 0) + 1
          else s.attempts++
          transition(s, target)
          s.cancel_requested = false
          save(s)
          activateProcess(s, target, await launchWhenAdmitted(() => launch(s, target, text, resumeId)))
          save(s)
        })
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
      const unadmitted = state === "blocked_admission"
      if (!ownerMode && (unadmitted || state === "blocked_partial_work")) {
        const target = targetOf(s)
        if (unadmitted && target.executor === "pi" && (await api(target.selection).mayBeLive(s.cwd)).length)
          throw new Error("A Pi run is live or was interrupted while launching in this worktree; the lease is retained. Inspect it before cancelling")
        s.cancel_requested = true
        save(s)
        const leaseDir = stateDir(s.cwd)
        const released = activeWorktreeOwner(leaseDir, s.cwd) === s.id
          ? releaseWorktree(leaseDir, s.cwd, s.id)
          : false
        return { session_id: s.id, interrupted: false, released,
          note: unadmitted
            ? "No worker was admitted; the worktree lease is released and the worktree is left untouched."
            : "Worker already ended at a provider usage limit with partial edits; the worktree lease is released and the edits are left untouched. Preserve the work before dispatching again." }
      }
      if (!ownerMode && state === "unknown_or_interrupted") {
        const run = processRun(s), leaseDir = stateDir(s.cwd)
        const kept = run && executorOf(s) === "fx" && !fxRunGone(run)
          ? "part of its FX process tree is live or was not confirmed stopped"
          : git(s.cwd, "status", "--porcelain", "--untracked-files=all") !== ""
            ? "the worktree has uncommitted changes; commit or remove them, then cancel again" : null
        const released = kept === null && activeWorktreeOwner(leaseDir, s.cwd) === s.id && releaseWorktree(leaseDir, s.cwd, s.id)
        return { session_id: s.id, interrupted: false, released,
          note: kept === null
            ? "The run ended without a result and no recorded process is live; the worktree is clean and holds no lease for this session."
            : "The run ended without a result, but the worktree lease is kept: " + kept + "." }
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
      assertTargetContinuable(targetOf(s))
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
        assertTargetContinuable(targetOf(s))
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
      const sessionId = execution.executor === "fx" ? fx?.session(run, execution.selection) : codex.session(run)
      if (!sessionId)
        throw new Error(execution.executor === "fx" ? "FX native session identity is not bound; steering is unavailable until it is recorded" : "Worker session identity is not recorded; cannot restart after steering")
      if (execution.executor === "fx") fx?.preflightResume({ directory: s.cwd, logDirectory: stateDir(s.cwd), selection: execution.selection, access: accessFor(s), resume: sessionId })
      await beforeDeadline(admitEffect?.())
      assertTargetContinuable(targetOf(s))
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
