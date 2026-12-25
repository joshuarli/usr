import { assertBridgeEnabled, assertFxRuntimeEnabled, bridgeDelegationEnabled, fxRuntimeEnabled, type HarnessSwitches } from "./harnesses.ts"
import { spawn, spawnSync, execFileSync, type ChildProcess } from "node:child_process"
import { randomUUID, createHash } from "node:crypto"
import { mkdirSync, readFileSync, readdirSync, writeFileSync, realpathSync, openSync, readSync, closeSync, statSync, copyFileSync, chmodSync, existsSync } from "node:fs"
import { join, relative, isAbsolute } from "node:path"
import { fileURLToPath } from "node:url"
import { groupAlive, processStartTime, processIdentity, workerAlive, type CommandRun, type CommandResult } from "./process-run.ts"
import { plannedCommand, type LaunchRequest } from "./launch.ts"
import { isRecord, jsonText } from "./scope.ts"
import { FX_GATEWAY_PROVIDER, FX_VERSION, FX_WORKER_RUNTIME_VERSION, isBannedModel, type CliPin } from "./policy.ts"
import { ensureTokenPassApiKey, TOKEN_PASS_MISSING_KEY } from "./token-pass.ts"
import { FX_HOOKS_PATH, contributorAllowed, contributorModel } from "./worker-env.ts"
import { deadlineTimeout } from "./steer-deadline.ts"
import { CHILD_SERVER, CHILD_TOOLS, cancelChildRun, childConfigPath, childTerminal, childrenQuiescent, readChildLedger, type FxChildConfig, type FxChildLimits } from "./fx-children.ts"
import { PI_RUN_DEADLINE_MS, type BridgeTier } from "./tier-policy.ts"
import { PreAdmissionError } from "./bridge.ts"
import { awaitAdmission, isRefusal, leafOf, refusal, refusalReason, workerCommand } from "./admission.ts"

export const FX_CAPABILITIES = { steering: "interrupt-resume", resume: "bound native session and worktree", nativeNesting: "denied", readOnly: "tool permission prevention", hostContainment: false } as const
/** Production FX budget aligned with Pi workers: the four-hour worker deadline. */
export const FX_DEFAULT_WALL_MS = PI_RUN_DEADLINE_MS
export const FX_MAX_WALL_MS = PI_RUN_DEADLINE_MS
/** Pi workers have no model-step cap; FX needs a finite safety bound. 1000 steps approximates a four-hour run at ~14s/step. */
export const FX_DEFAULT_MAX_STEPS = 1000
export const FX_MAX_STEPS = 2000

type FxBudget = { readonly wallMs?: number; readonly maxSteps?: number }
function budgetLimit(value: unknown, name: string, max: number): number {
  if (!Number.isSafeInteger(value) || (value as number) < 1 || (value as number) > max)
    throw new Error(`Invalid FX ${name} budget: must be an integer between 1 and ${String(max)}`)
  return value as number
}
export type FxSelection = CliPin & { readonly provider: string; readonly runtimeVersion: string }
export type FxLaunch = Omit<LaunchRequest, "selection"> & {
  readonly selection: FxSelection
  /** Exact child pins from the root's admitted policy; only honored for an ACP adapter with delegation enabled. */
  readonly delegation?: { readonly selections: Partial<Record<BridgeTier, FxSelection>> }
  /** A child run never outlives its root: its wall budget is capped at this epoch-millisecond deadline. */
  readonly deadlineAt?: number
  /** Per-job budget override bounded by the hard safety ceilings; omitted fields use the adapter policy. */
  readonly budget?: FxBudget
  /** Launch the supervisor outside the caller's process tree, so the caller's termination sweep cannot kill it. */
  readonly orphan?: boolean
}
/** `cli` runs one `fx ask --json` per turn; `acp` drives `fx acp` over stdio from the supervisor. */
export type FxTransport = "cli" | "acp"
export type FxOptions = {
  transport: FxTransport
  binary: string; binarySha256: string; home: string; provider: string
  /** Absolute login shell for FX's shell tool; FX 0.0.20 still cannot snapshot busybox ash on Alpine, so Linux pins bash. */
  shell: string
  /** Custom connection settings; omit for FX built-in providers (gateway, codex, grok). */
  connection?: object | null
  wallMs?: number; maxSteps?: number
  /** Extra PATH entries for the qualified toolchain; defaults to the minimal fixture PATH. */
  pathEnv?: string
  /** Environment variables delivered through 0600 files so job records never serialize secrets. */
  secretEnvFiles?: Record<string, string>
  /** Credential files copied into each fresh FX profile home (e.g. chatgpt-auth.json). */
  authFiles?: string[]
  /** Additional non-secret environment for the qualified toolchain (e.g. CARGO_HOME). Never secrets. */
  extraEnv?: Record<string, string>
  /** Enables controlled one-generation children for ACP roots admitted with child pins. */
  delegation?: FxChildLimits
}
type Job = { transport: FxTransport; nonce: string; cwd: string; fxHome: string; selection: FxSelection; output: string; errors: string; resume?: string; maxSteps?: number }
/**
 * Built-in web tools kept as a detection stop: FX 0.0.20 honors deny rules before execution for web_fetch in ask,
 * auto, tool_placement-hidden and toolbox-denied paths (USR-88 requalified), but a reported call still stops the run.
 */
export const FX_UNGATED_TOOLS = ["web_fetch", "web_search"] as const
const children = new Map<number, { child: ChildProcess; run: CommandRun }>()
const RESERVED_ENV_PREFIX = /^(?:FX_|LD_|DYLD_|GIT_)/
const RESERVED_ENV_NAMES = new Set(["HOME", "PATH", "SHELL", "TMPDIR", "BASH_ENV", "ENV", "ZDOTDIR", "NODE_OPTIONS", "PYTHONPATH", "PYTHONSTARTUP", "PYTHONHOME", "PERL5OPT", "RUBYOPT", "USR_SCOPED_WORKER"])
function invalidEnvName(name: string): boolean {
  return !/^[A-Z_][A-Z0-9_]*$/.test(name) || RESERVED_ENV_PREFIX.test(name) || RESERVED_ENV_NAMES.has(name)
}
function fxUsage(raw: unknown, inclusive: unknown, source: unknown): unknown {
  const base = isRecord(inclusive) ? inclusive : raw
  if (!isRecord(base)) return base ?? null
  const origin = typeof source === "string" && source ? source : "receipt"
  return { ...base, acp_usage: raw ?? null, usage_source: origin }
}
const read = (path: string): unknown => {
  if (statSync(path).size > 16_777_216) throw new Error("Oversized FX record")
  return JSON.parse(readFileSync(path, "utf8"))
}
function jobFor(run: CommandRun): Job {
  const value = read(run.output + ".job.json")
  if (!isRecord(value) || typeof value.nonce !== "string" || typeof value.cwd !== "string" || typeof value.fxHome !== "string" || (value.output !== run.output || value.errors !== run.errors) || !isRecord(value.selection)) throw new Error("Invalid FX admission record")
  const selection = value.selection
  if (typeof selection.model !== "string" || !selection.model || typeof selection.provider !== "string" || !selection.provider || typeof selection.runtimeVersion !== "string" || !FX_VERSION.test(selection.runtimeVersion) || !["low", "medium", "high", "xhigh", "max"].includes(String(selection.effort)) || !isAbsolute(value.cwd) || !isAbsolute(value.fxHome)) throw new Error("Invalid FX identity/pin record")
  return { ...(value as Job), transport: value.transport === "acp" ? "acp" : "cli" }
}
const SESSION_ID = /^[a-zA-Z0-9_-]{1,128}$/
const RESET_TIME = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/
const RESUME_PREFIX = `fx:${FX_WORKER_RUNTIME_VERSION}:`
function nativeSession(job: Job): string | null {
  try {
    const sessions = join(job.fxHome, "sessions/v2")
    const names = readdirSync(sessions, { withFileTypes: true }).filter(entry => entry.isDirectory() && entry.name !== ".tmp").map(entry => entry.name)
    return names.length === 1 ? boundSession(job, names[0]!) : null
  } catch { return null }
}
/** The saved FX session exists, is a root session and was created for this job's worktree. */
function boundSession(job: Job, id: string): string | null {
  try {
    if (!SESSION_ID.test(id)) return null
    const sessions = join(job.fxHome, "sessions/v2")
    const fd = openSync(join(sessions, id, "log.jsonl"), "r"), buffer = Buffer.alloc(8192)
    let line: string
    try { line = buffer.subarray(0, readSync(fd, buffer, 0, buffer.length, 0)).toString("utf8").split("\n")[0]! } finally { closeSync(fd) }
    const first = JSON.parse(line) as Record<string, unknown>
    return first.v === 1 && first.kind === "session_created" && first.id === id && first.workspace === job.cwd && first.role === "root" ? id : null
  } catch { return null }
}
function token(job: Job, id: string): string {
  return `fx:${job.selection.runtimeVersion}:` + Buffer.from(JSON.stringify({ cwd: job.cwd, fxHome: job.fxHome, selection: job.selection, ...(job.maxSteps === undefined ? {} : { maxSteps: job.maxSteps }), id })).toString("base64url")
}
/** The ACP supervisor publishes the session it opened; only that exact identity is ever used. */
function acpSession(run: CommandRun, job: Job): string | null {
  try {
    const value = read(run.output + ".native.json")
    if (!isRecord(value) || value.nonce !== job.nonce || value.supervisor_pid !== run.pid || typeof value.session_id !== "string") return null
    if (job.resume !== undefined && value.session_id !== job.resume) return null
    return boundSession(job, value.session_id)
  } catch { return null }
}
function ownSession(run: CommandRun, job: Job): string | null {
  return job.transport === "acp" ? acpSession(run, job) : nativeSession(job)
}
export function fxSession(run: CommandRun, expected: FxSelection): string | null {
  const job = jobFor(run), id = ownSession(run, job)
  if (!sameSelection(job.selection, expected)) throw new Error("FX admitted pin mismatch")
  return id ? token(job, id) : null
}
function continuation(run: CommandRun, job: Job): string | undefined {
  const id = ownSession(run, job)
  return id && (job.resume === undefined || job.resume === id) ? token(job, id) : undefined
}
/** Children of the root that owns this run: lease release waits until every one is verified terminal. */
export function fxChildren(run: CommandRun): { quiescent: boolean; active: string[] } {
  let fxHome: string
  try { fxHome = jobFor(run).fxHome } catch { return { quiescent: true, active: [] } }
  return childrenQuiescent(fxHome, fxResult)
}
/** FX leads its own process group, so it can outlive a supervisor that was killed. */
function executableGone(run: CommandRun, job: Job): boolean {
  if (!existsSync(run.output + ".native.json")) return true
  const native = read(run.output + ".native.json")
  if (!isRecord(native) || native.nonce !== job.nonce) return false
  return native.child_pid === null || (typeof native.child_pid === "number" && !groupAlive(native.child_pid))
}
/**
 * True when neither this root nor any child it spawned can still be running: no recorded process is live,
 * every spawn is accounted for, and each ACP receipt that exists confirms its process tree stopped.
 */
export function fxRunGone(run: CommandRun): boolean {
  const gone = (candidate: CommandRun): boolean => {
    const job = jobFor(candidate)
    if (workerAlive(candidate, false) || !executableGone(candidate, job)) return false
    if (!existsSync(candidate.output) || job.transport !== "acp") return true
    const receipt = read(candidate.output)
    return isRecord(receipt) && receipt.termination === "verified"
  }
  try {
    return gone(run) && readChildLedger(jobFor(run).fxHome).children.every(child => child.spawn === "started" && child.run && gone(child.run))
  } catch { return false }
}
/** Signal every non-terminal child of this root whose recorded process identity still matches. */
export function cancelFxChildren(run: CommandRun): number {
  let fxHome: string
  try { fxHome = jobFor(run).fxHome } catch { return 0 }
  let signaled = 0
  for (const child of readChildLedger(fxHome).children)
    if (child.run && !childTerminal(fxResult(child.run, child.selection).state) && cancelChildRun(child.run)) signaled++
  return signaled
}
/** Budgets persisted at admission; records written before budgets were persisted report null. */
export function fxBudget(run: CommandRun): { run_deadline_ms: number | null; run_step_limit: number | null } {
  const limit = (value: unknown) => Number.isSafeInteger(value) && (value as number) > 0 ? value as number : null
  try {
    const value = read(run.output + ".job.json")
    return isRecord(value) ? { run_deadline_ms: limit(value.wallMs), run_step_limit: limit(value.maxSteps) } : { run_deadline_ms: null, run_step_limit: null }
  } catch { return { run_deadline_ms: null, run_step_limit: null } }
}
export function fxResult(run: CommandRun, expected: FxSelection): Status {
  if (workerAlive(run, false)) return { state: "running", result: null, stderr: null }
  try {
    const job = jobFor(run), receipt = read(run.output)
    if (!sameSelection(job.selection, expected)) throw new Error("FX admitted pin mismatch")
    if (job.transport === "acp") return acpResult(run, job, receipt)
    if (!isRecord(receipt) || receipt.schema !== 1 || receipt.nonce !== job.nonce || receipt.supervisor_pid !== run.pid || typeof receipt.stdout !== "string" || typeof receipt.stderr !== "string") throw new Error("Invalid FX termination receipt")
    const stderr = receipt.stderr
    const stopped = (state: "cancelled" | "timed_out" | "failed", error: string) => {
      const sessionId = continuation(run, job)
      const result: CommandResult = { subtype: "error", error, finalText: "", ...(sessionId ? { sessionId } : {}) }
      return { state, result, stderr }
    }
    if (receipt.reason === "cancelled") return stopped("cancelled", "FX run cancelled; supervisor verified termination")
    if (receipt.reason === "deadline") return stopped("timed_out", `FX run reached its ${String(fxBudget(run).run_deadline_ms)} ms wall deadline and was stopped`)
    if (receipt.reason === "exhausted") return stopped("failed", exhaustedError(receipt))
    if (receipt.reason !== "exit" || receipt.signal !== null || receipt.code !== 0) return stopped("failed", `${String(receipt.reason)}: FX exited ${String(receipt.code)} with signal ${String(receipt.signal)}`)
    const value: unknown = JSON.parse(receipt.stdout)
    const ungated = isRecord(value) && Array.isArray(value.tool_calls) ? value.tool_calls.find(call => isRecord(call) && (FX_UNGATED_TOOLS as readonly unknown[]).includes(call.name)) : undefined
    if (isRecord(ungated)) return stopped("failed", `FX used the built-in tool ${String(ungated.name)}; the run is not accepted`)
    const id = nativeSession(job)
    if (!isRecord(value) || value.exit_code !== receipt.code || value.model !== job.selection.model || !id || value.session_id !== id || (job.resume !== undefined && job.resume !== id) || typeof value.final_output !== "string" || !value.final_output.trim()) throw new Error("FX result/native session mismatch or missing final response")
    const result: CommandResult = { subtype: "success", sessionId: token(job, id), finalText: value.final_output, usage: fxUsage(value.usage, null, "receipt") }
    return { state: "succeeded", result, stderr: receipt.stderr }
  } catch (error) { return { state: "unknown_or_interrupted", result: null, stderr: String(error) } }
}
function exhaustedError(receipt: Record<string, unknown>): string {
  const at = receipt.quota_resets_at
  return "provider quota exhaustion: FX reported a quota failure or a retry delay beyond this job's bound; terminated early" +
    (typeof at === "string" && RESET_TIME.test(at) ? "; resets at " + at : "")
}
type Status = { state: string; result: CommandResult | null; stderr: string | null }
function acpResult(run: CommandRun, job: Job, receipt: unknown): Status {
  if (!isRecord(receipt) || receipt.schema !== 2 || receipt.transport !== "acp" || receipt.nonce !== job.nonce || receipt.supervisor_pid !== run.pid || typeof receipt.final_text !== "string" || typeof receipt.stderr !== "string" || typeof receipt.reason !== "string")
    throw new Error("Invalid FX ACP termination receipt")
  const stderr = receipt.stderr
  if (receipt.inclusive_usage !== undefined && receipt.inclusive_usage !== null && !isRecord(receipt.inclusive_usage)) throw new Error("Invalid FX ACP termination receipt")
  if (receipt.usage_source !== undefined && receipt.usage_source !== "acp+events" && receipt.usage_source !== "events" && receipt.usage_source !== "receipt") throw new Error("Invalid FX ACP termination receipt")
  if (receipt.termination !== "verified") return { state: "unknown_or_interrupted", result: null, stderr: "FX process tree termination unverified; inspect before resuming. " + stderr }
  const id = continuation(run, job)
  if (receipt.session_id !== null && (typeof receipt.session_id !== "string" || (id !== undefined && receipt.session_id !== ownSession(run, job))))
    throw new Error("FX ACP receipt names a different native session")
  const withSession = (result: CommandResult): CommandResult => id ? { ...result, sessionId: id } : result
  const receiptUsage = fxUsage(receipt.usage, receipt.inclusive_usage, receipt.usage_source)
  const stopped = (state: string, error: string): Status => {
    const result: CommandResult = { subtype: "error", error, finalText: receipt.final_text as string }
    if (receiptUsage !== null) result.usage = receiptUsage
    return { state, result: withSession(result), stderr }
  }
  const steps = fxBudget(run).run_step_limit
  switch (receipt.reason) {
    case "end_turn":
      if (!id) throw new Error("FX ACP completed without a bound native session")
      return { state: "succeeded", result: withSession({ subtype: "success", finalText: receipt.final_text, usage: receiptUsage }), stderr }
    case "step_limit": return { state: "turn_limit", result: withSession({ subtype: "max_turns", error: `FX reached its ${String(steps)}-step budget before finishing`, finalText: receipt.final_text, usage: receiptUsage }), stderr }
    case "cancelled": return stopped("cancelled", "FX run cancelled; supervisor verified termination")
    case "deadline": return stopped("timed_out", `FX run reached its ${String(fxBudget(run).run_deadline_ms)} ms wall deadline and was stopped`)
    case "exhausted": return stopped("failed", exhaustedError(receipt))
    case "permission": return stopped("failed", "FX requested interactive permission; the request was denied and the run stopped as blocked")
    case "policy": return stopped("failed", `FX attempted the built-in tool ${String(receipt.policy_violation)}; the run was stopped by the policy detection stop`)
    case "pin_mismatch": return stopped("failed", "FX effective provider/model/effort differed from the admitted pins; stopped before prompting")
    case "stream_error":
      if (typeof receipt.stream_error !== "string" || !receipt.stream_error) throw new Error("Invalid FX ACP termination receipt")
      return stopped("failed", `FX provider stream error: ${receipt.stream_error}`)
    default: return stopped("failed", `${receipt.reason}: FX ACP run ended without completing (stop reason ${String(receipt.stop_reason)})`)
  }
}
export function makeFxAdapter(options: FxOptions, switches?: HarnessSwitches) {
  if (options.transport !== "cli" && options.transport !== "acp") throw new Error("Unknown FX transport")
  const home = realpathSync(options.home)
  if (!isAbsolute(options.binary)) throw new Error("Invalid FX qualification configuration")
  const policyWallMs = budgetLimit(options.wallMs ?? FX_DEFAULT_WALL_MS, "wall", FX_MAX_WALL_MS)
  const policyMaxSteps = budgetLimit(options.maxSteps ?? FX_DEFAULT_MAX_STEPS, "step", FX_MAX_STEPS)
  function jobBudget(request: Omit<FxLaunch, "prompt">, stepsOverride?: number): { wallMs: number; maxSteps: number } {
    return {
      wallMs: budgetLimit(request.budget?.wallMs ?? policyWallMs, "wall", FX_MAX_WALL_MS),
      maxSteps: budgetLimit(stepsOverride ?? request.budget?.maxSteps ?? policyMaxSteps, "step", FX_MAX_STEPS),
    }
  }
  if (!isAbsolute(options.shell)) throw new Error("FX shell must be an absolute path")
  const pathEnv = options.pathEnv ?? "/usr/bin:/bin"
  if (!pathEnv.split(":").every(part => isAbsolute(part))) throw new Error("FX PATH entries must be absolute")
  const secretEnvFiles = options.secretEnvFiles ?? {}
  for (const [name, path] of Object.entries(secretEnvFiles)) {
    if (invalidEnvName(name) || !isAbsolute(path)) throw new Error("Invalid FX secret env file mapping")
  }
  const authFiles = options.authFiles ?? []
  for (const path of authFiles) if (!isAbsolute(path)) throw new Error("FX auth files must be absolute")
  for (const name of Object.keys(options.extraEnv ?? {})) {
    if (invalidEnvName(name)) throw new Error("Invalid FX extra env name: " + name)
  }
  const env: NodeJS.ProcessEnv = { HOME: home, PATH: pathEnv, SHELL: options.shell, FX_AUTO_UPGRADE: "0", FX_DISABLE_KEYCHAIN: "1", FX_HERDR: "0", FX_SOUND: "off", FX_MAX_AGENT_STEPS: String(policyMaxSteps), USR_SCOPED_WORKER: "1", GIT_EDITOR: ":", GIT_SEQUENCE_EDITOR: ":", GIT_MERGE_AUTOEDIT: "no", ...options.extraEnv }
  for (const name of Object.keys(secretEnvFiles)) {
    if (name in env || name === "FX_HOME" || name === "TMPDIR") throw new Error("FX secret env name collides with the qualified environment: " + name)
  }
  /** The built-in gateway provider rides the same adapter; it needs the dedicated Token Pass key, never a metered Gateway key. */
  function gatewaySelection(selection: FxSelection): boolean {
    return selection.provider === FX_GATEWAY_PROVIDER && options.provider !== FX_GATEWAY_PROVIDER
  }
  function available(selection: FxSelection): boolean {
    if (!bridgeDelegationEnabled(switches) || !fxRuntimeEnabled(switches)) return false
    if (isBannedModel(selection.model) || selection.runtimeVersion !== FX_WORKER_RUNTIME_VERSION) return false
    if (gatewaySelection(selection)) { if (!ensureTokenPassApiKey()) return false }
    else if (selection.provider !== options.provider) return false
    try { return createHash("sha256").update(readFileSync(options.binary)).digest("hex") === options.binarySha256 && execFileSync(options.binary, ["--version"], { env, encoding: "utf8", timeout: deadlineTimeout(5000) }).trim() === selection.runtimeVersion } catch { return false }
  }
  function shellHooked(request: Omit<FxLaunch, "prompt">): boolean {
    return options.transport === "acp" && request.access.kind === "write"
  }
  /** FX takes its shell from the password database, not SHELL, and falls back to zsh there; the approved hook makes zsh run each command as sh. */
  function installShellHook(fxHome: string, logDirectory: string): void {
    copyFileSync(FX_HOOKS_PATH, join(fxHome, "hooks.json"))
    chmodSync(join(fxHome, "hooks.json"), 0o600)
    try { execFileSync(options.binary, ["hook", "trust", "--json"], { cwd: logDirectory, env: { ...env, FX_HOME: fxHome }, stdio: ["ignore", "pipe", "pipe"], timeout: deadlineTimeout(5000) }) }
    catch (error) { throw new PreAdmissionError("FX did not approve the worker's shell hook: " + String(error), { cause: error }) }
  }
  function admitted(request: Omit<FxLaunch, "prompt">, delegating: boolean, stepsOverride?: number, hooked = shellHooked(request)): { cwd: string; settings: string; maxSteps: number } {
    if (!available(request.selection)) throw new Error("Pinned FX binary/provider unavailable")
    if (contributorModel(request.selection.provider, request.selection.model) && !contributorAllowed(request.directory))
      throw new Error("Contributor-model data-use policy forbids this FX worker")
    const cwd = realpathSync(request.directory), underHome = relative(home, cwd)
    if (!underHome || underHome.startsWith("..") || isAbsolute(underHome)) throw new Error("FX qualification worktree must be beneath its private HOME")
    const readOnly = request.access.kind === "read-only"
    if (gatewaySelection(request.selection) && !ensureTokenPassApiKey()) throw new Error(TOKEN_PASS_MISSING_KEY)
    const connection = gatewaySelection(request.selection) || options.connection == null ? {} : { providers: { [options.provider]: options.connection } }
    const maxSteps = jobBudget(request, stepsOverride).maxSteps
    // FX 0.0.20 allow rules match only single static commands, and full-access mode ignores deny rules. An ask rule
    // matches every command, so the ACP supervisor decides each writer call. `fx ask` has no client to ask.
    // FX checks polling, typing into and stopping a running command under `terminal`, not `shell`.
    const shell = readOnly ? "deny" : options.transport === "acp" ? "ask" : "allow"
    const settings = JSON.stringify({ auto_upgrade: false, cache_warming: false, session_titles: false, max_agent_steps: maxSteps, provider: request.selection.provider, models: { [request.selection.provider]: request.selection.model }, ...connection, permission: { "*": "deny", read: "allow", glob: "allow", grep: "allow", edit: readOnly ? "deny" : "allow", bash: shell, shell, terminal: shell, subagent: "deny", toolbox: "deny", web_fetch: "deny", web_search: "deny", ...(delegating ? Object.fromEntries(CHILD_TOOLS.map(tool => [`mcp_${CHILD_SERVER}_${tool}`, "allow"])) : {}) }, workspaces: { [cwd]: { enableAllProjectMcpServers: false } }, ...(hooked ? { experimental: { hooks: true } } : {}) })
    return { cwd, settings, maxSteps }
  }
  /** Validates a continuation without effects: token, worktree, pins and the saved private configuration. */
  function preflightResume(request: Omit<FxLaunch, "prompt"> & { resume: string }): { cwd: string; settings: string; fxHome: string; resume: string; maxSteps: number } {
    assertBridgeEnabled(switches)
    assertFxRuntimeEnabled(switches)
    if (!request.resume.startsWith(RESUME_PREFIX)) throw new Error("Unsupported FX resume token")
    const saved: unknown = JSON.parse(Buffer.from(request.resume.slice(RESUME_PREFIX.length), "base64url").toString("utf8"))
    const savedHome = isRecord(saved) && typeof saved.fxHome === "string" && saved.fxHome.startsWith(request.logDirectory + "/") ? saved.fxHome : null
    const tokenSteps = isRecord(saved) && saved.maxSteps !== undefined ? budgetLimit(saved.maxSteps, "step", FX_MAX_STEPS) : undefined
    const requestedSteps = request.budget?.maxSteps === undefined ? undefined : budgetLimit(request.budget.maxSteps, "step", FX_MAX_STEPS)
    if (requestedSteps !== undefined && tokenSteps !== undefined && requestedSteps !== tokenSteps)
      throw new Error("FX saved connection/control configuration changed; refusing to resume")
    const stepsForSettings = requestedSteps ?? tokenSteps ?? policyMaxSteps
    const { cwd, settings, maxSteps } = admitted(request, savedHome !== null && existsSync(childConfigPath(savedHome)), stepsForSettings, savedHome !== null && existsSync(join(savedHome, "hooks.json")))
    if (!isRecord(saved) || saved.cwd !== cwd || (!isRecord(saved.selection) || saved.selection.model !== request.selection.model || saved.selection.effort !== request.selection.effort || saved.selection.provider !== request.selection.provider || saved.selection.runtimeVersion !== request.selection.runtimeVersion) || typeof saved.id !== "string" || !SESSION_ID.test(saved.id) || typeof saved.fxHome !== "string" || !saved.fxHome.startsWith(request.logDirectory + "/")) throw new Error("FX resume identity/worktree/pin mismatch")
    let current: string
    try { current = readFileSync(join(saved.fxHome, "settings.json"), "utf8") } catch { throw new Error("FX saved configuration is missing; refusing to resume") }
    if (current !== settings) throw new Error("FX saved connection/control configuration changed; refusing to resume")
    return { cwd, settings, fxHome: saved.fxHome, resume: saved.id, maxSteps }
  }
  function start(request: FxLaunch): CommandRun {
    assertBridgeEnabled(switches)
    assertFxRuntimeEnabled(switches)
    const continued = request.resume ? preflightResume({ ...request, resume: request.resume }) : null
    const selections = request.delegation?.selections ?? {}
    const delegating = options.transport === "acp" && options.delegation !== undefined && Object.keys(selections).length > 0
    const admission = continued ?? admitted(request, delegating)
    const { cwd, settings } = admission, maxSteps = admission.maxSteps
    const budget = jobBudget(request, maxSteps)
    const admittedAt = Date.now(), runWall = request.deadlineAt === undefined ? budget.wallMs : Math.min(budget.wallMs, request.deadlineAt - admittedAt)
    if (request.deadlineAt !== undefined && runWall < 1000) throw new Error("The root's remaining wall time is exhausted; no child can be admitted")
    const nonce = randomUUID(), output = request.planned_run?.output ?? join(request.logDirectory, nonce + ".fx.json"), errors = request.planned_run?.errors ?? output + ".stderr"
    const fxHome = continued?.fxHome ?? join(request.logDirectory, nonce + ".fx-home"), resume = continued?.resume
    if (!continued) {
      mkdirSync(fxHome, { mode: 0o700 })
      writeFileSync(join(fxHome, "settings.json"), settings, { mode: 0o600 })
      if (shellHooked(request)) installShellHook(fxHome, request.logDirectory)
      for (const path of authFiles) {
        const target = join(fxHome, path.split("/").pop()!)
        if (existsSync(target)) continue
        copyFileSync(path, target)
        chmodSync(target, 0o600)
      }
      if (delegating) {
        const { delegation: _limits, ...adapter } = options
        const config: FxChildConfig = { schema: 1, adapter, selections, limits: options.delegation!, cwd, logDirectory: request.logDirectory }
        writeFileSync(childConfigPath(fxHome), JSON.stringify(config), { mode: 0o600 })
      }
    }
    const childConfig = childConfigPath(fxHome)
    const mcpServers = options.transport === "acp" && existsSync(childConfig)
      ? [{ name: CHILD_SERVER, command: process.execPath, args: [fileURLToPath(new URL("./fx-children-mcp.ts", import.meta.url)), childConfig, output + ".job.json"], env: [] }]
      : []
    const job: Job = { transport: options.transport, nonce, cwd, fxHome, selection: request.selection, output, errors, ...(resume ? { resume } : {}) }
    const acpLog = output + ".acp.log"
    // FX 0.0.20 honors `acp --provider <configured name> --model <id>` in session/new (0.0.17 failed with -32603);
    // the supervisor still verifies the effective provider/model/effort from session configOptions before prompting.
    const acp = { args: ["acp", "--provider", request.selection.provider, "--model", request.selection.model, "--effort", request.selection.effort, "--log-file", acpLog], prompt: request.prompt, acp_log: acpLog, events: output + ".events.ndjson", ungated_tools: FX_UNGATED_TOOLS, approve_shell: request.access.kind === "write", mcp_servers: mcpServers }
    const cliArgs = ["ask", "--json", "--provider", request.selection.provider, "--model", request.selection.model, "--effort", request.selection.effort, "--config", "max_agent_steps=" + String(maxSteps), ...(resume ? ["--resume", resume] : []), "--", request.prompt]
    const jobEnv = { ...env, FX_HOME: fxHome, TMPDIR: request.logDirectory, FX_MAX_AGENT_STEPS: String(maxSteps) }
    const jobPath = output + ".job.json"
    const transport = options.transport === "acp" ? acp : { args: cliArgs }
    let launchSecretEnvFiles = secretEnvFiles
    if (gatewaySelection(request.selection)) {
      const key = ensureTokenPassApiKey()
      if (!key) throw new Error(TOKEN_PASS_MISSING_KEY)
      const keyFile = join(fxHome, ".token-pass-key")
      writeFileSync(keyFile, key, { mode: 0o600 })
      launchSecretEnvFiles = { ...secretEnvFiles, AI_GATEWAY_API_KEY: keyFile }
    }
    writeFileSync(jobPath, jsonText({ ...job, ...transport, executable: options.binary, env: jobEnv, env_files: launchSecretEnvFiles, wallMs: runWall, deadlineAt: admittedAt + runWall, maxSteps, exhaustion: { dir: join(fxHome, "sessions/v2"), retry_after_seconds: Math.max(1, Math.floor(runWall / 1000)) } }), { mode: 0o600 })
    const sourceRoot = fileURLToPath(new URL("../../../", import.meta.url))
    const supervisorScript = fileURLToPath(new URL(options.transport === "acp" ? "./fx_acp_supervisor.xsh" : "./process_supervisor.xsh", import.meta.url))
    const supervisor = plannedCommand("sh", xshInvocation(sourceRoot, supervisorScript, jobPath), request.planned_run)
    const xshCache = process.env.SYNC_XSH_CACHE ?? join(process.env.XDG_CACHE_HOME ?? join(process.env.HOME ?? home, ".cache"), "usr-xsh")
    const launchEnv = { ...env, PATH: process.env.PATH, XSH_MODULE_PATH: join(sourceRoot, "tools/policy"), SYNC_XSH_CACHE: xshCache }
    const leaf = leafOf("fx", output)
    if (request.orphan) {
      const orphanCommand = [...xshInvocation(sourceRoot, supervisorScript, "--orphan"), supervisor.executable, ...supervisor.args]
      const orphan = workerCommand("sh", orphanCommand, leaf, null, launchEnv)
      const launched = spawnSync(orphan.executable, orphan.args, { cwd, env: orphan.env, encoding: "utf8", timeout: deadlineTimeout(10000) })
      if (orphan.kind === "admitted" && isRefusal(launched.status)) throw refusal(launched.status, leaf, refusalReason(launched.stderr))
      const pid = Number(launched.stdout.trim())
      if (launched.status !== 0 || !Number.isSafeInteger(pid) || pid <= 0) throw new Error("FX child supervisor admission uncertain")
      return { pid, output, errors, started_at: request.planned_run?.started_at ?? new Date().toISOString(), proc_start: processStartTime(pid) }
    }
    const invocation = workerCommand(supervisor.executable, supervisor.args, leaf, request.logDirectory, launchEnv)
    const child = spawn(invocation.executable, invocation.args, { detached: true, stdio: "ignore", env: invocation.env, cwd })
    child.once("error", error => writeFileSync(errors, error.message))
    if (!child.pid) throw new Error("FX supervisor admission uncertain")
    const pid = child.pid
    awaitAdmission(pid, invocation, cwd)
    const run: CommandRun = { pid, output, errors, started_at: request.planned_run?.started_at ?? new Date().toISOString(), proc_start: processStartTime(pid) }
    const ownership = { child, run: { ...run } }
    children.set(pid, ownership)
    child.once("close", () => { if (children.get(pid) === ownership) children.delete(pid) })
    child.unref()
    return run
  }
  return { capabilities: FX_CAPABILITIES, available, preflightResume, start, status: fxResult, session: fxSession, cancel(run: CommandRun) {
    const owned = children.get(run.pid)?.run
    if (!owned || owned.output !== run.output || owned.started_at !== run.started_at || owned.proc_start !== run.proc_start || processIdentity(run) !== "same") return false
    try { process.kill(-run.pid, "SIGTERM"); return true } catch { return false }
  } }
}
export type FxAdapter = ReturnType<typeof makeFxAdapter>

function sameSelection(a: FxSelection, b: FxSelection): boolean {
  return a.model === b.model && a.effort === b.effort && a.provider === b.provider && a.runtimeVersion === b.runtimeVersion
}
function xshTarget(): string {
  if (process.platform === "darwin" && process.arch === "arm64") return "aarch64-apple-darwin"
  if (process.platform === "linux" && process.arch === "x64") return "x86_64-unknown-linux-musl"
  if (process.platform === "linux" && process.arch === "arm64") return "aarch64-unknown-linux-musl"
  throw new Error("Unsupported XSH host for the FX supervisor")
}
export function xshInvocation(sourceRoot: string, script: string, jobPath: string): string[] {
  return [join(sourceRoot, "bootstrap/xsh-run"), xshTarget(), join(sourceRoot, "bootstrap/xsh-runtime.lock"), script, jobPath]
}
