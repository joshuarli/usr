import { fxChildren, fxResult } from "./fx.ts"
import { activeWorktreeOwner, releaseWorktree } from "./worktree-lease.ts"
import type { PiAdapter } from "./pi-adapter.ts"
import { closeSync, fstatSync, openSync, readFileSync, readSync, statSync } from "node:fs"
import { execFileSync } from "node:child_process"
import { join } from "node:path"
import { questionNotice, questionsForSession, type PendingQuestion } from "./pi-supervisor.ts"
import { usageRecord, type UsageRecord } from "./usage-record.ts"
import { type ModelRef } from "./bridge.ts"
import { creditExhaustion } from "./exhaustion.ts"
import type { CommandResult, CommandRun } from "./command.ts"
import { inspectionChanges, inspectionGit, laneHead, outside, stateDir } from "./git.ts"
import { ownerRecordStatus } from "./owner-record.ts"
import type { PiSelection, RootPlan } from "./policy.ts"
import { isRecord } from "./scope.ts"
import { HARNESS_IDS, HARNESS_LABELS } from "./harnesses.ts"
import {
  STEER_LIMIT, TURN_LIMIT_CONTINUATIONS, admittedEffort, admittedModel, backendOf, decodeSession, targetOf, processTarget,
  type FallbackPlan, type FallbackUnresolvedPiPlan, type FxFallbackPlan, type LadderPlan, type PiFirstPlan, type ProcessExecution, type ProcessTarget, type Session,
} from "./session.ts"
import type { Effort, Tier } from "./tier-policy.ts"

const QUOTA = /\b(429|rate[ -]?limit(ed)?|quota|usage[ -]?limit|allowance exhausted|insufficient credits|credits? exhausted|resource_exhausted|too many requests)\b/i
const PROVIDER_UNAVAILABLE = /\b(model (?:is |was )?(?:unavailable|not available|not found|unsupported)|unknown model|unsupported model|no such model|model does not exist|provider unavailable|provider not found|not logged in|not authenticated|authentication required|missing credentials|flagged for possible cybersecurity risk)\b/i
const PI_LOG_TAIL_BYTES = 500
const EVENT_LOG_TAIL_BYTES = 65536
const EVENT_LOG_TAIL_LINES = 50
const EVENT_DESCRIPTION_CHARS = 160

type OrUnknown<T> = T | "unknown"

type DetailedState = "running" | "queued" | "idle_or_queued" | "succeeded" | "incomplete" | "failed" | "turn_limit" | "cancelled" | "canceled" | "interrupted" | "unknown_or_interrupted" | "timed_out" | "blocked_partial_work" | "blocked_admission" | "blocked_transition" | "blocked_fallback" | "unknown"
export type Attention = "active" | "finished" | "gone" | "needs_attention" | "unknown"
export function attentionOf(state: string): Attention {
  const detailed = state as DetailedState
  switch (detailed) {
    case "running": case "queued": case "idle_or_queued": return "active"
    case "succeeded": case "incomplete": case "failed": case "turn_limit": case "cancelled": case "canceled": case "timed_out": return "finished"
    case "interrupted": case "unknown_or_interrupted": return "gone"
    case "blocked_partial_work": case "blocked_admission": case "blocked_transition": case "blocked_fallback": return "needs_attention"
    case "unknown": return "unknown"
    default: { const exhaustive: never = detailed; void exhaustive; return "unknown" }
  }
}

export type ToolActivity = { pid: number; command: string; running_ms: number }

type ProcessRow = { pid: number; ppid: number; running_ms: number; command: string }

function elapsedMs(value: string): number | null {
  const match = value.trim().match(/^(?:(\d+)-)?(?:(\d+):)?(\d+):(\d+)$/)
  if (!match) return null
  const [, days, hours, minutes, seconds] = match
  return (((Number(days ?? 0) * 24 + Number(hours ?? 0)) * 60 + Number(minutes)) * 60 + Number(seconds)) * 1000
}

function processRows(): ProcessRow[] | null {
  try {
    const output = execFileSync("ps", ["-eo", "pid=,ppid=,etime=,command="], {
      encoding: "utf8", timeout: 1000, maxBuffer: 4_000_000,
    })
    const rows: ProcessRow[] = []
    for (const line of output.split("\n")) {
      const match = line.match(/^\s*(\d+)\s+(\d+)\s+(\S+)\s+(.*)$/)
      if (!match) continue
      const running = elapsedMs(match[3])
      if (running === null) continue
      rows.push({ pid: Number(match[1]), ppid: Number(match[2]), running_ms: running, command: match[4].trim() })
    }
    return rows
  } catch { return null }
}

/** The oldest live descendant of a worker process. A live child is tool activity, not a stall. */
export function processActivity(rootPid: number | null | undefined): ToolActivity | null {
  if (!rootPid || !Number.isSafeInteger(rootPid) || rootPid <= 0) return null
  const rows = processRows()
  if (!rows) return null
  const children = new Map<number, ProcessRow[]>()
  for (const row of rows) {
    const list = children.get(row.ppid)
    if (list) list.push(row)
    else children.set(row.ppid, [row])
  }
  let best: ProcessRow | null = null
  const pending = [...(children.get(rootPid) ?? [])]
  const seen = new Set<number>()
  while (pending.length) {
    const row = pending.pop()!
    if (seen.has(row.pid)) continue
    seen.add(row.pid)
    if (!best || row.running_ms > best.running_ms) best = row
    pending.push(...(children.get(row.pid) ?? []))
  }
  return best ? { pid: best.pid, command: best.command.slice(0, 160), running_ms: best.running_ms } : null
}

export type RunnerStatus = { state: string; result: CommandResult | null; stderr: string | null }
export type InspectionDeps = {
  fx?: { status: typeof fxResult }
  api: PiAdapter
  command: { status(run: CommandRun): RunnerStatus }
  codex: { status(run: CommandRun): RunnerStatus }
}

export type Observation = {
  state: string
  final_text: string | null
  error: unknown
  usage: UsageRecord
  pid: number | null
  last_activity_ms: number | null
  last_event: string
  tool: ToolActivity | null
  pending_questions: PendingQuestion[]
}
export type Claim = "met" | "not_met" | "missing"
export type FallbackSource =
  | { readonly kind: "fx"; readonly from: ProcessTarget; readonly plan: FxFallbackPlan }
  | { readonly kind: "codex"; readonly from: ProcessTarget; readonly plan: FallbackPlan | FallbackUnresolvedPiPlan | FxFallbackPlan }
  | { readonly kind: "command-code"; readonly from: ProcessTarget; readonly plan: LadderPlan }
  | { readonly kind: "pi"; readonly plan: PiFirstPlan | RootPlan }
export type Known = { observation: Observation; blocked?: { state: string; notice: string } }

type Route = { model: string | PiSelection; effort: Effort }
type Worktree =
  | { kind: "read"; head: string; changed_paths: string[]; out_of_scope_paths: string[] }
  | { kind: "omitted" }
  | { kind: "unreadable"; reason: string }
export type Inspection = {
  observed_at: string
  session: Session
  observation: Observation
  state: string
  notice: string | null
  route: Route
  worktree: Worktree
  acceptance_claim: Claim
  stopped_on: string | null
  stop_condition_valid: boolean
  incomplete_reason: string | null
}
export type Snapshot = {
  observed_at: string
  id: string
  admitting_parent: OrUnknown<string>
  title: OrUnknown<string>
  tier: OrUnknown<Tier>
  worktree: OrUnknown<string>
  base_revision: OrUnknown<string>
  head: OrUnknown<string>
  backend: OrUnknown<string>
  model: OrUnknown<string | ModelRef>
  effort: OrUnknown<string>
  execution_state: string
  attention: Attention
  last_assistant_text: OrUnknown<string | null>
  error: unknown
  usage: UsageRecord | "unknown"
  pid: OrUnknown<number>
  last_activity: OrUnknown<string>
  last_event: OrUnknown<string>
  tool: ToolActivity | null
  pending_questions: PendingQuestion[]
  changed_paths: OrUnknown<string[]>
  out_of_scope_paths: OrUnknown<string[]>
  head_unchanged: OrUnknown<boolean>
  head_on_lane: OrUnknown<boolean>
  commits_since_base: OrUnknown<number>
  acceptance_claim: OrUnknown<Claim>
  stopped_on: OrUnknown<string | null>
  stop_condition_valid: OrUnknown<boolean>
  incomplete_reason: string | null
  continuations: OrUnknown<number>
  attempt_extensions: OrUnknown<number>
  continuation_limit: number
  steers: OrUnknown<number>
  pending_steer: Session["pending_steer"] | null
  last_steer: Session["last_steer"] | null
  steer_limit: number
  fallback_reason: OrUnknown<string | null>
  fallback_notice: OrUnknown<string | null>
  fallback_detail: OrUnknown<string | null>
  reason: string | null
  owner_id: string | null
  owner_generation: number | null
  owner_active: OrUnknown<boolean>
}

export function quota(value: unknown): boolean {
  return QUOTA.test(typeof value === "string" ? value : JSON.stringify(value ?? ""))
}
function providerUnavailable(value: unknown): boolean {
  return PROVIDER_UNAVAILABLE.test(typeof value === "string" ? value : JSON.stringify(value ?? ""))
}

export function acceptanceClaim(text: string | null): Claim {
  const last = text?.trimEnd().split("\n").at(-1)?.replace(/[`*]/g, "").trim().toLowerCase()
  return last === "acceptance: met" ? "met" : last === "acceptance: not met" ? "not_met" : "missing"
}

function stopCondition(text: string | null, scope: string): { stopped_on: string | null; stop_condition_valid: boolean } {
  const lines = text?.trimEnd().split("\n") ?? []
  const match = lines.at(-2)?.replace(/[`*]/g, "").trim().match(/^STOPPED_ON:\s*(.+)$/i)
  const stopped_on = match?.[1]?.trim() || null
  const normalize = (value: string) => value.trim().replace(/\s+/g, " ").toLowerCase()
  return { stopped_on, stop_condition_valid: stopped_on !== null && normalize(scope).includes(normalize(stopped_on)) }
}
function hasStopCondition(text: string | null): boolean {
  return text?.split("\n").some(line => /^STOPPED_ON:/i.test(line.replace(/[`*]/g, "").trim())) ?? false
}
export function incompleteContinuation(finalText: string | null): boolean {
  const tail = finalText?.slice(-5000) ?? null
  return acceptanceClaim(tail) === "missing" && !hasStopCondition(tail)
}
function incompleteReason(finalText: string | null, claim: Claim, validStop: boolean, state: string): string | null {
  if (state !== "incomplete" && !(state === "succeeded" && claim !== "met")) return null
  if (claim === "missing") {
    const text = finalText?.slice(-5000).trim() ?? ""
    return "turn ended without an acceptance line; last assistant text: " + (text ? text.slice(0, 200) : "(none)")
  }
  if (claim === "not_met" && !validStop) return "stopped without a listed stop condition"
  return null
}

function providerLabel(providerID: string): string {
  const id = HARNESS_IDS.find(known => known === providerID)
  return id === undefined ? providerID : HARNESS_LABELS[id]
}

function continuedOn(s: Session): string {
  const target = targetOf(s)
  if (target.executor === "pi") return providerLabel(target.selection.providerID) + " via the Pi SDK"
  return { codex: "Codex", "command-code": "Command Code", fx: "FX" }[target.executor]
}

function explicitReplacementReason(s: Session): string {
  const detail = (s.fallback_detail ?? "").trim()
  const cause = detail === "" ? "provider failure"
    : creditExhaustion(detail) ? "credit/billing exhaustion"
    : quota(detail) ? "quota/usage limit"
    : providerUnavailable(detail) ? "provider/model unavailable"
    : detail.split("\n", 1)[0].slice(0, 160)
  const first = detail.split("\n", 1)[0].trim().slice(0, 160)
  const causeText = first && !cause.includes(first) ? `${cause} (${first})` : cause
  return `The explicitly selected route ${s.selected_route_id} was replaced before edits because of ${causeText}.`
}
export function fallbackNotice(s: Session): string {
  if (s.selected_route_id) return [
    s.fallback_reason,
    explicitReplacementReason(s),
    "The worktree was verified untouched before switching, so no work was lost or replayed.",
    "The task continues on " + continuedOn(s) + " with the same scope and approved tier pins; verify it normally with worker_status.",
    "Do not retry and do not start a duplicate worker.",
  ].join(" ")
  return [
    s.fallback_reason,
    "Automatic fallback is expected and needs no parent action.",
    "The worktree was verified untouched before switching, so no work was lost or replayed.",
    "The task continues on " + continuedOn(s) +
      " with the same scope and approved tier pins; verify it normally with worker_status.",
    "Do not retry and do not start a duplicate worker.",
  ].join(" ")
}
export function blockedPartialNotice(): string {
  return [
    "The primary runner hit a provider usage limit, but the worktree already has edits, so no automatic switch happened.",
    "Inspect the worktree and decide manually; do not start a duplicate worker.",
  ].join(" ")
}

export function runnerStatus(deps: InspectionDeps, execution: ProcessExecution): RunnerStatus {
  if (execution.executor === "fx") return (deps.fx?.status ?? fxResult)(execution.run, execution.selection)
  return (execution.executor === "codex" ? deps.codex : deps.command).status(execution.run)
}

function modifiedAt(path: string | undefined): number | null {
  if (!path) return null
  try { return statSync(path).mtimeMs } catch { return null }
}
function lastActivity(paths: Array<string | undefined>, sessionFile: string): number | null {
  const times = paths.map(modifiedAt).filter((time) => time !== null)
  return times.length ? Math.max(...times) : modifiedAt(sessionFile)
}
function readTail(path: string, bytes: number): string {
  try {
    const fd = openSync(path, "r")
    try {
      const size = fstatSync(fd).size, length = Math.min(size, bytes)
      const buffer = Buffer.alloc(length)
      const got = readSync(fd, buffer, 0, length, size - length)
      return buffer.subarray(0, got).toString("utf8")
    } finally { closeSync(fd) }
  } catch { return "" }
}
function lastToolEvent(output: string): string {
  const lines = readTail(output, EVENT_LOG_TAIL_BYTES).split("\n").filter(Boolean).slice(-EVENT_LOG_TAIL_LINES)
  for (const line of lines.reverse()) {
    let record: unknown
    try { record = JSON.parse(line) } catch { continue }
    if (!isRecord(record) || record.type !== "event" || !isRecord(record.event) || record.event.type !== "tool_queued") continue
    const input = isRecord(record.event.input) ? record.event.input : {}
    const detail = input.description ?? input.command ?? ""
    const text = typeof detail === "string" ? detail : JSON.stringify(detail)
    return String(record.event.toolName) + ": " + text.slice(0, EVENT_DESCRIPTION_CHARS)
  }
  return ""
}
function piRun(directory: string, piId: string): { pid: number | null; output?: string; errors?: string; receipts?: string; started_at?: string } | null {
  try {
    const record: unknown = JSON.parse(readFileSync(join(directory, piId + ".pi.json"), "utf8"))
    const run = isRecord(record) && isRecord(record.run) ? record.run : null
    if (!run) return null
    return {
      pid: typeof run.pid === "number" ? run.pid : null,
      ...(typeof run.output === "string" ? { output: run.output } : {}),
      ...(typeof run.errors === "string" ? { errors: run.errors } : {}),
      ...(typeof run.receipts === "string" ? { receipts: run.receipts } : {}),
      ...(typeof run.started_at === "string" ? { started_at: run.started_at } : {}),
    }
  } catch { return null }
}
/** How the Pi worker's steer-receipts file answers a steer request: null while it has not answered. */
export function piSteerReceipt(directory: string, piId: string, requestId: string): "accepted" | "rejected" | null {
  const path = piRun(directory, piId)?.receipts
  if (!path) return null
  let text: string
  try { text = readFileSync(path, "utf8") } catch { return null }
  for (const line of text.split("\n")) {
    let record: unknown
    try { record = JSON.parse(line) } catch { continue }
    if (isRecord(record) && record.id === requestId) return record.ok === true ? "accepted" : "rejected"
  }
  return null
}
function withheld(state: string, error: string, sessionFile: string): Observation {
  return { state, final_text: null, error, usage: usageRecord(null, null, new Date().toISOString()), pid: null,
    last_activity_ms: modifiedAt(sessionFile), last_event: "", tool: null, pending_questions: [] }
}

export async function observeExecution(s: Session, directory: string, deps: InspectionDeps): Promise<Observation> {
  const sessionFile = join(directory, s.id + ".json")
  const execution = s.execution
  if (execution.kind === "transition" && execution.to.executor === "pi")
    return withheld("blocked_admission", "Pi admission interrupted or uncertain; inspect this session before recovery", sessionFile)
  if (execution.kind === "transition")
    return withheld("blocked_transition",
      execution.to.executor + " transition interrupted; inspect persisted state and worktree before recovery", sessionFile)
  if (execution.kind === "pi") {
    const response = await deps.api(execution.selection).status(s.cwd, execution.session_id)
    const run = piRun(directory, execution.session_id)
    return {
      state: typeof response.state === "string" ? response.state : "unknown",
      final_text: response.last_assistant_text, error: response.error,
      usage: usageRecord({ tokens: response.tokens, cost_reported_usd: response.cost_reported_usd ?? null,
        cost_estimated_usd: response.cost_estimated_usd ?? null },
        run?.started_at ?? null, new Date().toISOString()),
      pid: run?.pid ?? null,
      last_activity_ms: lastActivity([run?.output, run?.errors], sessionFile),
      last_event: run?.errors ? readTail(run.errors, PI_LOG_TAIL_BYTES).trimEnd() : "",
      tool: processActivity(run?.pid),
      pending_questions: questionsForSession(directory, execution.session_id),
    }
  }
  const { run } = execution
  const response = runnerStatus(deps, execution)
  let state = response.state, error: unknown = response.state === "interrupted"
    ? "Worker process is gone or its recorded PID identity changed; the run is terminal and cannot be replayed"
    : response.state === "failed" ? response.result?.error ?? response.stderr : null
  if (s.cancel_requested && (state === "failed" || state === "interrupted")) { state = "cancelled"; error = null }
  return {
    state, final_text: response.result?.finalText ?? null, error,
    usage: usageRecord(response.result?.usage ?? null, run.started_at, new Date().toISOString()),
    pid: run.pid, last_activity_ms: lastActivity([run.output, run.errors], sessionFile),
    last_event: lastToolEvent(run.output), tool: processActivity(run.pid), pending_questions: [],
  }
}

export function fallbackSource(s: Session, observation: Observation): FallbackSource | null {
  const execution = s.execution, plan = s.plan
  if (execution.kind === "pi") {
    const finished = !["running", "queued", "succeeded"].includes(observation.state)
    if (plan.kind === "pi-first") return finished && quota(observation.error) ? { kind: "pi", plan } : null
    if (plan.kind === "codex-last" && !s.fallback_blocked && observation.state === "failed" &&
        (quota(observation.error) || providerUnavailable(observation.error)))
      return { kind: "pi", plan }
    return null
  }
  if (execution.kind !== "process" || s.fallback_blocked) return null
  if (observation.state !== "failed" || !(quota(observation.error) || providerUnavailable(observation.error))) return null
  const from: ProcessTarget = processTarget(execution)
  if (execution.executor === "fx")
    return plan.kind === "fx-fallback" ? { kind: "fx", from, plan } : null
  if (execution.executor === "codex")
    return plan.kind === "fallback" || plan.kind === "fallback-unresolved-pi" || plan.kind === "fx-fallback" ? { kind: "codex", from, plan } : null
  if (execution.executor === "command-code" && (plan.kind === "codex-last" || plan.kind === "fallback" || plan.kind === "fallback-unresolved-pi" ||
      plan.kind === "command-first" || plan.kind === "command-first-unresolved-pi" || plan.kind === "fx-fallback"))
    return { kind: "command-code", from, plan }
  return null
}

export function settledState(s: Session, observation: Observation, clean: boolean | null): { state: string; notice: string | null } {
  if (s.execution.kind === "process" && s.fallback_blocked) return { state: "blocked_fallback", notice: s.fallback_blocked }
  if (fallbackSource(s, observation) !== null && clean === false)
    return { state: "blocked_partial_work", notice: blockedPartialNotice() }
  return { state: observation.state, notice: null }
}

function inheritedNotice(s: Session, state: string): string | null {
  if (!s.fallback_reason) return null
  if (state.startsWith("blocked")) return "Provider transition blocked; inspect the owned session before retrying."
  const target = targetOf(s)
  if (target.executor === "pi" && state === "timed_out") {
    return "The Pi run reached its pinned run deadline and was stopped; the worktree may hold partial work and the bridge will not re-dispatch automatically. Inspect changed_paths, then resume with worker_resume (same scope) or preserve the work before dispatching again."
  }
  if (target.executor === "pi" && ["failed", "interrupted", "cancelled", "canceled"].includes(state)) {
    const provider = "the pinned " + providerLabel(target.selection.providerID) + " fallback"
    const replacement = s.selected_route_id ? explicitReplacementReason(s) + " " : ""
    return replacement + "The task was admitted to " + provider + " after earlier approved lanes failed or were unavailable, but that Pi run ended in " + state +
      " (see error; it may have left partial edits). The worktree is retained and the lease is released. No automatic retry will occur: a fresh dispatch" +
      " re-admits with the best available lane, and a provider usage-limit error (for example 429) means every pinned lane is exhausted —" +
      " per the orchestrate quota-fallback rule, delegate to the harness's native subagents instead of restarting the bridge."
  }
  return fallbackNotice(s)
}

function readWorktree(s: Session): Worktree {
  try {
    const changed_paths = inspectionChanges(s.cwd, s.scope.base_revision)
    return { kind: "read", head: inspectionGit(s.cwd, "rev-parse", "HEAD"), changed_paths,
      out_of_scope_paths: outside(changed_paths, s.scope.writable_paths) }
  } catch (error) {
    return { kind: "unreadable", reason: error instanceof Error ? error.message : String(error) }
  }
}
function routeOf(s: Session): Route {
  return { model: admittedModel(s), effort: admittedEffort(s) }
}

function compose(s: Session, observation: Observation, blocked?: Known["blocked"], omitRunningWorktree = false): Inspection {
  const worktree: Worktree = omitRunningWorktree && attentionOf(observation.state) === "active" ? { kind: "omitted" } : readWorktree(s)
  const clean = worktree.kind === "read" ? worktree.head === s.scope.base_revision && worktree.changed_paths.length === 0 : null
  const settled = blocked ?? settledState(s, observation, clean)
  const claim = acceptanceClaim(observation.final_text?.slice(-5000) ?? null)
  const stop = stopCondition(observation.final_text?.slice(-5000) ?? null, s.scope.stop_on)
  const invalidStop = attentionOf(settled.state) === "finished" && claim === "not_met" && !stop.stop_condition_valid
  const state = invalidStop ? "incomplete" : settled.state
  return {
    observed_at: new Date().toISOString(), session: s, observation, state,
    notice: invalidStop ? "stopped without a listed stop condition" : settled.notice ?? inheritedNotice(s, settled.state), route: routeOf(s), worktree,
    acceptance_claim: claim, ...stop,
    incomplete_reason: incompleteReason(observation.final_text, claim, stop.stop_condition_valid, state),
  }
}

export async function inspectSession(s: Session, directory: string, deps: InspectionDeps, known?: Known): Promise<Inspection> {
  return compose(s, known?.observation ?? await observeExecution(s, directory, deps), known?.blocked)
}

export function sessionPath(directory: string, id: string): string {
  return join(directory, id + ".json")
}

function describe(error: unknown): string {
  return error instanceof Error ? error.message : String(error)
}
function inspectionReason(i: Inspection): string | null {
  const question = questionNotice(i.observation.pending_questions)
  if (question) return question
  if (i.worktree.kind === "unreadable") return i.worktree.reason
  if (i.notice === "stopped without a listed stop condition") return i.notice
  return i.observation.state === "unknown" ? describe(i.observation.error ?? "execution state is unknown") : null
}

export function toSnapshot(i: Inspection): Snapshot {
  const s = i.session, route = i.route, worktree = i.worktree
  const read = worktree.kind === "read" ? worktree : null
  const activity = i.observation.last_activity_ms
  const ownerActive: OrUnknown<boolean> = s.owner ? ownerRecordStatus(stateDir(s.cwd), s.owner.owner_id).alive : "unknown"
  return {
    observed_at: i.observed_at, id: s.id, admitting_parent: s.admitting_parent ?? "unknown", title: s.title, tier: s.tier, worktree: s.cwd,
    base_revision: s.scope.base_revision, head: read?.head ?? "unknown", backend: backendOf(s),
    model: route.model, effort: route.effort,
    execution_state: i.state, attention: i.observation.pending_questions.length ? "needs_attention" : attentionOf(i.state),
    last_assistant_text: i.observation.final_text?.slice(-5000) ?? null,
    error: i.observation.error, usage: i.observation.usage,
    pid: i.observation.pid ?? "unknown", last_activity: activity === null ? "unknown" : new Date(activity).toISOString(),
    last_event: i.observation.last_event, tool: i.observation.tool, pending_questions: i.observation.pending_questions,
    changed_paths: read?.changed_paths ?? "unknown", out_of_scope_paths: read?.out_of_scope_paths ?? "unknown",
    head_unchanged: read ? read.head === s.scope.base_revision : "unknown",
    head_on_lane: read ? laneHead(s, inspectionGit).head_on_lane : "unknown",
    commits_since_base: read ? laneHead(s, inspectionGit).commits_since_base : "unknown",
    acceptance_claim: i.acceptance_claim, stopped_on: i.stopped_on, stop_condition_valid: i.stop_condition_valid,
    incomplete_reason: i.incomplete_reason,
    continuations: s.continuations ?? 0, attempt_extensions: (s.attempt_extensions ?? []).reduce((sum, entry) => sum + entry.added, 0), continuation_limit: TURN_LIMIT_CONTINUATIONS,
    steers: s.steers ?? 0, steer_limit: STEER_LIMIT, pending_steer: s.pending_steer ?? null, last_steer: s.last_steer ?? null,
    fallback_reason: s.fallback_reason ?? null, fallback_notice: i.notice, fallback_detail: s.fallback_detail ?? null,
    reason: inspectionReason(i),
    owner_id: s.owner?.owner_id ?? null, owner_generation: s.owner?.owner_generation ?? null, owner_active: ownerActive,
  }
}

function unreadableSnapshot(id: string, raw: unknown, reason: string): Snapshot {
  const record = isRecord(raw) ? raw : {}
  const text = (value: unknown) => typeof value === "string" && value ? value : "unknown"
  return {
    observed_at: new Date().toISOString(), id, admitting_parent: "unknown", title: text(record.title), tier: "unknown", worktree: text(record.cwd),
    base_revision: "unknown", head: "unknown", backend: text(record.backend), model: "unknown", effort: "unknown",
    execution_state: "unknown", attention: "unknown", last_assistant_text: "unknown", error: reason, usage: "unknown", pid: "unknown",
    last_activity: "unknown", last_event: "unknown", tool: null, pending_questions: [], changed_paths: "unknown", out_of_scope_paths: "unknown",
    head_unchanged: "unknown", head_on_lane: "unknown", commits_since_base: "unknown", acceptance_claim: "unknown", stopped_on: "unknown", stop_condition_valid: "unknown", incomplete_reason: null, continuations: "unknown",
    continuation_limit: TURN_LIMIT_CONTINUATIONS, attempt_extensions: "unknown", steers: "unknown", steer_limit: STEER_LIMIT, pending_steer: null, last_steer: null,
    fallback_reason: "unknown", fallback_notice: "unknown", fallback_detail: "unknown", reason,
    owner_id: null, owner_generation: null, owner_active: "unknown",
  }
}

const TERMINAL_RELEASE_STATES = new Set(["succeeded", "failed", "turn_limit", "cancelled", "canceled", "interrupted", "timed_out"])

export function releaseOwnTerminalLease(directory: string, session: Session, state: string): void {
  if (!TERMINAL_RELEASE_STATES.has(state)) return
  if (session.execution.kind === "process" && session.execution.executor === "fx" && !fxChildren(session.execution.run).quiescent) return
  if (activeWorktreeOwner(directory, session.cwd) === session.id) releaseWorktree(directory, session.cwd, session.id)
}

export async function inspectStored(directory: string, id: string, deps: InspectionDeps, options?: { omitRunningWorktree?: boolean; settleLease?: boolean }): Promise<Snapshot> {
  const path = sessionPath(directory, id)
  let raw: unknown
  try {
    raw = JSON.parse(readFileSync(path, "utf8"))
  } catch (error) {
    const missing = error instanceof Error && "code" in error && error.code === "ENOENT"
    return unreadableSnapshot(id, undefined, missing ? "no session record at " + path : "unreadable session record at " + path + ": " + describe(error))
  }
  let session: Session
  try {
    if (!isRecord(raw) || typeof raw.cwd !== "string") throw new Error("Invalid persisted worker session")
    session = decodeSession(raw, raw.cwd, id)
  } catch (error) {
    return unreadableSnapshot(id, raw, describe(error))
  }
  let observation: Observation
  try {
    observation = await observeExecution(session, directory, deps)
  } catch (error) {
    observation = withheld("unknown", describe(error), path)
  }
  if (options?.settleLease) {
    try { releaseOwnTerminalLease(directory, session, observation.state) } catch { /* inspection reports the run even when its lease cannot be released */ }
  }
  return toSnapshot(compose(session, observation, undefined, options?.omitRunningWorktree))
}
