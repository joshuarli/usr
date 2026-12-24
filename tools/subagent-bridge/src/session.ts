import { realpathSync } from "node:fs"
import type { FxSelection } from "./fx.ts"
import type { CommandRun } from "./process-run.ts"
import type { PlannedRun } from "./launch.ts"
import {
  FX_GATEWAY_PROVIDER, FX_VERSION, isBannedModel, type CliExecutor, type CliPin, type Executor, type FxWorkerPin, type PiDestinations, type PiOnlyPlan, type PiSelection,
  type RootPlan,
} from "./policy.ts"
import { isRecord, parseScope, requiredText, type Scope } from "./scope.ts"
import { isBridgeTier, type BridgeTier, type Effort } from "./tier-policy.ts"

export const TURN_LIMIT_CONTINUATIONS = 2
export const STEER_LIMIT = 2
export const SESSION_VERSION = 5

const SESSION_ID = /^usrw_[a-f0-9-]{36}$/
export function isSessionId(value: string): boolean {
  return SESSION_ID.test(value)
}

export type ProcessTarget =
  | { readonly executor: Exclude<CliExecutor, "fx">; readonly selection: CliPin }
  | { readonly executor: "fx"; readonly selection: FxSelection }
export type LeafPlan = { readonly kind: "leaf"; readonly target: ProcessTarget }
export type FxFallbackPlan = {
  readonly kind: "fx-fallback"
  readonly fx: FxSelection
  /** FX on the Vercel Token Pass gateway, after the OpenCode Go FX route. */
  readonly fxGateway?: FxSelection
  readonly codex: CliPin
  readonly pi: PiDestinations
}
export type ExecutionPlan = RootPlan | LeafPlan | FxFallbackPlan | PiOnlyPlan
/** `admitting` is the historical Pi admission state; only legacy records carry it. */
export type PiTarget = { readonly executor: "pi"; readonly selection: PiSelection; readonly admitting?: true }
export type Target = ProcessTarget | PiTarget

export type Execution =
  | (ProcessTarget & { kind: "process"; run: CommandRun })
  | { kind: "pi"; selection: PiSelection; session_id: string }
  | { kind: "transition"; to: Target; previous_run?: CommandRun; pi_id?: string }
export type ProcessExecution = Extract<Execution, { kind: "process" }>

export type AdmittedPlan = ExecutionPlan
export type PiFallbackPlan = RootPlan | FxFallbackPlan
export type LadderPlan = RootPlan | FxFallbackPlan

export function piFallbackPlan(plan: LadderPlan): PiFallbackPlan {
  return plan
}

export type SessionOwner = {
  readonly owner_id: string
  readonly owner_generation: number
}
export type PendingSteer = { note: string; requested_at: string; phase: "signaling" | "relaunching"; caller_pid: number; previous_output: string | null; planned_run?: PlannedRun; request_id?: string }
export type SteerOutcome = { note: string; requested_at: string; outcome: "completed" | "failed"; at: string }

const OWNER_ID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/

export function isOwnerId(value: unknown): value is string {
  return typeof value === "string" && OWNER_ID_RE.test(value)
}

export const ADMITTING_PARENT_ENV = "USR_BRIDGE_PARENT_ID"
const ADMITTING_PARENT_MAX = 256
const LINE_BREAKING = /[\p{Cc}\p{Zl}\p{Zp}]/u

function admittingParent(value: unknown): string | undefined {
  return typeof value === "string" && value.length > 0 && value.length <= ADMITTING_PARENT_MAX && value === value.trim() &&
    !LINE_BREAKING.test(value) && value !== "unknown" ? value : undefined
}
export function admittingParentFrom(env: Readonly<Record<string, string | undefined>>): string | undefined {
  const value = env[ADMITTING_PARENT_ENV]
  if (value === undefined) return undefined
  const parent = admittingParent(value)
  if (parent === undefined)
    throw new Error(ADMITTING_PARENT_ENV + " must be one line of at most " + ADMITTING_PARENT_MAX + " characters without control characters or surrounding whitespace, and not \"unknown\"")
  return parent
}

export type Session = {
  id: string; cwd: string; title: string; tier: BridgeTier; scope: Scope; task: string
  plan: AdmittedPlan; execution: Execution; attempts: number
  owner?: SessionOwner
  admitting_parent?: string
  lane_branch?: string | null
  fallback_reason?: string; fallback_detail?: string; fallback_blocked?: string
  continuations?: number; steers?: number; cancel_requested?: boolean
  attempt_extensions?: { added: number; reason: string; at: string }[]
  pending_steer?: PendingSteer
  last_steer?: SteerOutcome
}

export function executorOf(s: Session): Executor {
  const execution = s.execution
  return execution.kind === "pi" ? "pi" : execution.kind === "process" ? execution.executor : execution.to.executor
}
export function backendOf(s: Session): string {
  const execution = s.execution
  if (execution.kind === "pi") return "pi"
  if (execution.kind === "process") return execution.executor
  const to = execution.to
  if (to.executor === "pi") return to.admitting ? "pi-admitting" : "pi-transition"
  return to.executor + "-transition"
}
export function processTarget(execution: ProcessExecution): ProcessTarget {
  return execution.executor === "fx" ? { executor: "fx", selection: execution.selection } : { executor: execution.executor, selection: execution.selection }
}
function destinationOf(execution: Execution): Target {
  if (execution.kind === "transition") return execution.to
  if (execution.kind === "pi") return { executor: "pi", selection: execution.selection }
  return processTarget(execution)
}
export function targetOf(s: Session): Target {
  return destinationOf(s.execution)
}
export function processRun(s: Session): CommandRun | undefined {
  return s.execution.kind === "process" ? s.execution.run :
    s.execution.kind === "transition" ? s.execution.previous_run : undefined
}
export function piId(s: Session): string | undefined {
  return s.execution.kind === "pi" ? s.execution.session_id :
    s.execution.kind === "transition" ? s.execution.pi_id : undefined
}
export function transition(s: Session, to: Target, keepPrevious = false): void {
  const previous_run = keepPrevious ? processRun(s) : undefined
  const pi_id = to.executor === "pi" ? piId(s) : undefined
  s.execution = { kind: "transition", to, ...(previous_run ? { previous_run } : {}), ...(pi_id ? { pi_id } : {}) }
}
export function activateProcess(s: Session, target: ProcessTarget, run: CommandRun): void {
  s.execution = { ...target, kind: "process", run }
}
export function activatePi(s: Session, selection: PiSelection, session_id: string): void {
  s.execution = { kind: "pi", selection, session_id }
}
export function admittedModel(s: Session): string | PiSelection {
  const target = targetOf(s)
  return target.executor === "pi" ? target.selection : target.selection.model
}
export function admittedEffort(s: Session): Effort {
  const target = targetOf(s)
  return target.executor === "pi" ? target.selection.variant : target.selection.effort
}

/** Flat watcher fields stay as derived projections; decoding ignores them. */
export function encodeSession(s: Session) {
  return { schema_version: s.plan.kind === "codex-last" || s.plan.kind === "pi-only" ? SESSION_VERSION : 3, ...s, backend: backendOf(s), command_run: processRun(s), pi_id: piId(s) }
}

function optionalText(value: unknown, name: string): string | undefined {
  return value === undefined ? undefined : requiredText(value, name, 32000)
}
function counter(value: unknown, name: string): number {
  if (typeof value !== "number" || !Number.isSafeInteger(value) || value < 0)
    throw new Error("Invalid persisted " + name)
  return value
}
function effort(value: unknown): Effort {
  if (value !== "off" && value !== "low" && value !== "medium" && value !== "high" && value !== "xhigh" && value !== "max")
    throw new Error("Invalid persisted effort")
  return value
}
function model(value: unknown): string {
  const id = requiredText(value, "persisted model", 512)
  if (isBannedModel(id)) throw new Error("Prohibited persisted model; manual reconciliation required: " + id)
  return id
}
function pin(value: unknown): CliPin {
  if (!isRecord(value)) throw new Error("Invalid persisted model pin")
  return { model: model(value.model), effort: effort(value.effort) }
}
function fxPin(value: unknown): FxSelection {
  if (!isRecord(value) || typeof value.runtimeVersion !== "string" || !FX_VERSION.test(value.runtimeVersion)) throw new Error("Invalid persisted FX version")
  return { ...pin(value), provider: requiredText(value.provider, "FX provider", 128), runtimeVersion: value.runtimeVersion }
}
function workerFxPin(value: unknown): FxWorkerPin {
  const selection = fxPin(value)
  if (selection.provider !== "opencode-go" && selection.provider !== FX_GATEWAY_PROVIDER) throw new Error("Unsupported persisted FX worker provider")
  return { ...selection, provider: selection.provider as FxWorkerPin["provider"] }
}
function piSelection(value: unknown): PiSelection {
  if (!isRecord(value)) throw new Error("Invalid persisted Pi model")
  if (value.variant === undefined) throw new Error("Missing admitted Pi effort; manual reconciliation required")
  return { providerID: requiredText(value.providerID, "Pi provider", 512), id: model(value.id), variant: effort(value.variant) }
}
function commandRun(value: unknown): CommandRun {
  if (!isRecord(value) || typeof value.pid !== "number" || !Number.isSafeInteger(value.pid) || value.pid <= 0 ||
      (value.proc_start !== undefined && value.proc_start !== null && typeof value.proc_start !== "string"))
    throw new Error("Invalid persisted worker process")
  return { pid: value.pid, output: requiredText(value.output, "process output", 4096),
    errors: requiredText(value.errors, "process errors", 4096), started_at: requiredText(value.started_at, "process start"),
    ...(value.proc_start === undefined ? {} : { proc_start: value.proc_start }) }
}
function piSelections(value: unknown): PiSelection[] {
  if (!Array.isArray(value) || value.length > 8) throw new Error("Invalid persisted Pi plan")
  return value.map(piSelection)
}
function piList(selections: readonly PiSelection[]): [PiSelection, ...PiSelection[]] {
  const [first, ...rest] = selections
  if (!first) throw new Error("Invalid persisted Pi plan")
  return [first, ...rest]
}
function cliExecutor(value: unknown): Exclude<CliExecutor, "fx"> {
  if (value !== "codex")
    throw new Error("Invalid persisted worker lifecycle; manual reconciliation required")
  return value
}

function samePin(a: CliPin, b: CliPin): boolean {
  return a.model === b.model && a.effort === b.effort
}
function samePi(a: PiSelection, b: PiSelection): boolean {
  return a.providerID === b.providerID && a.id === b.id && a.variant === b.variant
}
function sameFx(a: FxSelection, b: FxSelection): boolean {
  return a.model === b.model && a.effort === b.effort && a.provider === b.provider && a.runtimeVersion === b.runtimeVersion
}
function coherent(plan: AdmittedPlan, to: Target): boolean {
  switch (plan.kind) {
    case "leaf":
      if (to.executor === "pi" || to.executor !== plan.target.executor || !samePin(to.selection, plan.target.selection)) return false
      return to.executor !== "fx" || (plan.target.executor === "fx" && to.selection.provider === plan.target.selection.provider && to.selection.runtimeVersion === plan.target.selection.runtimeVersion)
    case "fx-fallback":
      if (to.executor === "fx") return sameFx(to.selection, plan.fx) || (plan.fxGateway !== undefined && sameFx(to.selection, plan.fxGateway))
      return to.executor === "codex" ? samePin(to.selection, plan.codex) :
        to.executor === "pi" && plan.pi.some(candidate => samePi(candidate, to.selection))
    case "pi-only":
      return to.executor === "pi" && (plan.pi.some(candidate => samePi(candidate, to.selection)) ||
        (plan.terminal !== undefined && samePi(plan.terminal, to.selection)))
    case "codex-last":
      return to.executor === "codex" ? samePin(to.selection, plan.codex) :
        to.executor === "fx" ? (plan.fx !== undefined && sameFx(to.selection, plan.fx)) ||
          (plan.fxGateway !== undefined && sameFx(to.selection, plan.fxGateway)) :
        to.executor === "pi" && (plan.pi.some(candidate => samePi(candidate, to.selection)) ||
          (plan.terminal !== undefined && samePi(plan.terminal, to.selection)))
  }
}

function decodePlan(value: unknown): AdmittedPlan {
  if (!isRecord(value)) throw new Error("Invalid persisted worker plan")
  switch (value.kind) {
    case "leaf": {
      const target = decodeTarget(value.target)
      if (target.executor === "pi") throw new Error("A leaf plan requires a subprocess runtime")
      return { kind: "leaf", target }
    }
    case "fx-fallback": {
      if ("command" in value) throw new Error("Persisted retired executor plan; manual reconciliation required")
      const fx = decodeTarget({ executor: "fx", selection: value.fx })
      if (fx.executor !== "fx") throw new Error("Invalid persisted FX plan")
      const fxGateway = value.fxGateway === undefined ? undefined : decodeTarget({ executor: "fx", selection: value.fxGateway })
      if (value.fxGateway !== undefined && fxGateway?.executor !== "fx") throw new Error("Invalid persisted FX gateway plan")
      return { kind: "fx-fallback", fx: fx.selection, ...(fxGateway?.executor === "fx" ? { fxGateway: fxGateway.selection } : {}),
        codex: pin(value.codex), pi: piList(piSelections(value.pi)) }
    }
    case "codex-last":
      if ("command" in value) throw new Error("Persisted retired executor plan; manual reconciliation required")
      return { kind: "codex-last", pi: piList(piSelections(value.pi)), codex: pin(value.codex),
        ...(value.fx === undefined ? {} : { fx: workerFxPin(value.fx) }),
        ...(value.fxGateway === undefined ? {} : { fxGateway: workerFxPin(value.fxGateway) }),
        ...(value.terminal === undefined ? {} : { terminal: piSelection(value.terminal) }) }
    case "pi-only":
      return { kind: "pi-only", pi: piList(piSelections(value.pi)),
        ...(value.terminal === undefined ? {} : { terminal: piSelection(value.terminal) }) }
    default: throw new Error("Invalid persisted worker plan")
  }
}
function decodeTarget(value: unknown): Target {
  if (!isRecord(value)) throw new Error("Invalid persisted worker lifecycle; manual reconciliation required")
  if (value.executor === "fx") return { executor: "fx", selection: fxPin(value.selection) }
  if (value.executor === "pi")
    return { executor: "pi", selection: piSelection(value.selection), ...(value.admitting === true ? { admitting: true } : {}) }
  return { executor: cliExecutor(value.executor), selection: pin(value.selection) }
}
function decodeExecution(value: unknown): Execution {
  if (!isRecord(value)) throw new Error("Invalid persisted worker lifecycle; manual reconciliation required")
  switch (value.kind) {
    case "process": {
      const target = decodeTarget(value)
      if (target.executor === "pi") throw new Error("Pi is not a subprocess execution")
      return { ...target, kind: "process", run: commandRun(value.run) }
    }
    case "pi":
      return { kind: "pi", selection: piSelection(value.selection), session_id: requiredText(value.session_id, "Pi session", 32000) }
    case "transition": {
      const previous_run = value.previous_run === undefined ? undefined : commandRun(value.previous_run)
      const pi_id = optionalText(value.pi_id, "Pi session")
      return { kind: "transition", to: decodeTarget(value.to), ...(previous_run ? { previous_run } : {}), ...(pi_id ? { pi_id } : {}) }
    }
    default: throw new Error("Invalid persisted worker lifecycle; manual reconciliation required")
  }
}


function decodeCurrent(value: Record<string, unknown>): { plan: AdmittedPlan; execution: Execution } {
  return { plan: decodePlan(value.plan), execution: decodeExecution(value.execution) }
}

// Sessions admitted before Codex ran unsandboxed may carry the retired `network` scope flag.
function withoutRetiredScopeFields(scope: unknown): unknown {
  if (!isRecord(scope) || !Object.hasOwn(scope, "network")) return scope
  const { network: _network, ...rest } = scope
  return rest
}

function sameDirectory(recorded: string, cwd: string): boolean {
  if (recorded === cwd) return true
  try { return realpathSync(recorded) === realpathSync(cwd) } catch { return false }
}

export function decodeSession(value: unknown, cwd: string, id: string): Session {
  if (!isRecord(value)) throw new Error("Invalid persisted worker session")
  const version = value.schema_version
  if (version !== 2 && version !== 3 && version !== 4 && version !== SESSION_VERSION)
    throw new Error("Unsupported worker session version; manual reconciliation required")
  if (typeof value.cwd !== "string" || !sameDirectory(value.cwd, cwd)) throw new Error("Persisted worker session belongs to a different worktree; manual reconciliation required")
  if (value.id !== id) throw new Error("Persisted worker session id does not match; manual reconciliation required")
  if (!isBridgeTier(value.tier)) throw new Error("Unsupported persisted worker tier; manual reconciliation required")
  // Expert admission is pi-only and begins at schema 4; older record shapes predate it.
  if (value.tier === "expert" && version !== 4 && version !== SESSION_VERSION)
    throw new Error("Unsupported persisted worker tier; manual reconciliation required")
  const { plan, execution } = decodeCurrent(value)
  if (version === 2 && (plan.kind === "leaf" || plan.kind === "fx-fallback" || destinationOf(execution).executor === "fx"))
    throw new Error("FX/leaf routes require session schema 3; manual reconciliation required")
  if (version !== SESSION_VERSION && plan.kind === "codex-last")
    throw new Error("The codex-last plan requires session schema 5; manual reconciliation required")
  if (!coherent(plan, destinationOf(execution)))
    throw new Error("Execution leaves the admitted plan; manual reconciliation required")
  const s: Session = {
    id, cwd, tier: value.tier, title: requiredText(value.title, "title", 100), task: requiredText(value.task, "task", 32000),
    scope: parseScope(withoutRetiredScopeFields(value.scope), value.tier), plan, execution, attempts: counter(value.attempts, "attempts"),
  }
  if (value.lane_branch !== undefined) {
    s.lane_branch = value.lane_branch === null ? null : requiredText(value.lane_branch, "persisted lane branch", 1024)
  }
  for (const key of ["fallback_reason", "fallback_detail", "fallback_blocked"] as const) {
    if (value[key] !== undefined) {
      if (typeof value[key] !== "string" || value[key].length > 32000) throw new Error("Invalid persisted " + key)
      s[key] = value[key]
    }
  }
  for (const key of ["continuations", "steers"] as const) {
    if (value[key] !== undefined) s[key] = counter(value[key], key)
  }
  if (value.attempt_extensions !== undefined) {
    if (!Array.isArray(value.attempt_extensions)) throw new Error("Invalid persisted attempt extensions")
    s.attempt_extensions = value.attempt_extensions.map((entry: unknown) => {
      if (!isRecord(entry) || (entry.added !== 1 && entry.added !== 2)) throw new Error("Invalid persisted attempt extension")
      return { added: entry.added, reason: requiredText(entry.reason, "extension reason", 2000), at: requiredText(entry.at, "extension time") }
    })
    if (s.attempt_extensions.reduce((sum, entry) => sum + entry.added, 0) > 2) throw new Error("Invalid persisted attempt extensions")
  }
  if (value.pending_steer !== undefined) {
    const pending = value.pending_steer
    if (!isRecord(pending) || (pending.phase !== "signaling" && pending.phase !== "relaunching") ||
        !Number.isSafeInteger(pending.caller_pid) || (pending.caller_pid as number) <= 0 ||
        (pending.previous_output !== null && typeof pending.previous_output !== "string")) throw new Error("Invalid persisted pending steer")
    s.pending_steer = { note: requiredText(pending.note, "steer note", 32000), requested_at: requiredText(pending.requested_at, "steer time"),
      phase: pending.phase, caller_pid: pending.caller_pid as number, previous_output: pending.previous_output as string | null }
    if (pending.request_id !== undefined) s.pending_steer.request_id = requiredText(pending.request_id, "steer request", 128)
    if (pending.planned_run !== undefined) {
      if (!isRecord(pending.planned_run)) throw new Error("Invalid planned steer run")
      s.pending_steer.planned_run = { output: requiredText(pending.planned_run.output, "planned output", 4096),
        errors: requiredText(pending.planned_run.errors, "planned errors", 4096), started_at: requiredText(pending.planned_run.started_at, "planned start") }
    }
  }
  if (value.last_steer !== undefined) {
    const last = value.last_steer
    if (!isRecord(last) || (last.outcome !== "completed" && last.outcome !== "failed")) throw new Error("Invalid persisted steer outcome")
    s.last_steer = { note: requiredText(last.note, "steer note", 32000), requested_at: requiredText(last.requested_at, "steer time"),
      outcome: last.outcome, at: requiredText(last.at, "steer outcome time") }
  }
  if (value.cancel_requested !== undefined) {
    if (typeof value.cancel_requested !== "boolean") throw new Error("Invalid persisted cancellation state")
    s.cancel_requested = value.cancel_requested
  }
  if (value.owner !== undefined) {
    if (typeof value.owner !== "object" || value.owner === null || Array.isArray(value.owner)) {
      throw new Error("Invalid persisted session owner")
    }
    const raw = value.owner as Record<string, unknown>
    if (!isOwnerId(raw.owner_id) || typeof raw.owner_generation !== "number" ||
      !Number.isInteger(raw.owner_generation) || raw.owner_generation < 1) {
      throw new Error("Invalid persisted session owner")
    }
    s.owner = { owner_id: raw.owner_id, owner_generation: raw.owner_generation }
  }
  if (value.admitting_parent !== undefined) {
    const parent = admittingParent(value.admitting_parent)
    if (parent === undefined) throw new Error("Invalid persisted admitting parent")
    s.admitting_parent = parent
  }
  return s
}
