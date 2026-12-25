import { assertBridgeEnabled, assertFxRuntimeEnabled } from "./harnesses.ts"
import { spawn, execFileSync } from "node:child_process"
import { appendFileSync, closeSync, openSync, readFileSync, readSync, statSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { exhaustionWatcher, secretEnvironment, writeReceipt, type ExhaustionWatch } from "./fx-supervision.ts"
import { GIT_GUARD_PATH, SHELL_RULE_PATH } from "./worker-env.ts"

type AcpJob = {
  nonce: string; executable: string; args: string[]; cwd: string; env: NodeJS.ProcessEnv; env_files?: Record<string, string>
  wallMs: number; output: string; errors: string; prompt: string; resume?: string; acp_log: string; events: string
  fxHome?: string; selection: { provider: string; model: string; effort: string; runtimeVersion: string }; exhaustion?: ExhaustionWatch; ungated_tools: string[]
  approve_shell: boolean
  mcp_servers?: Array<{ name: string; command: string; args: string[]; env: Array<{ name: string; value: string }> }>
}
type Reason = "end_turn" | "step_limit" | "refused" | "max_tokens" | "max_turn_requests" | "cancelled" | "deadline" | "exhausted"
  | "permission" | "policy" | "pin_mismatch" | "stream_error" | "protocol" | "crash" | "spawn" | "supervision"
// FX ends a turn that the provider's quota failed as refused, or as end_turn when it kept the turn's work.
const ENDED_ITSELF: ReadonlySet<Reason> = new Set<Reason>(["end_turn", "refused", "stream_error", "protocol", "crash"])
const PROVIDER_STREAM_ERROR = "ConflictingIdentity"
function namedProviderStreamError(error: unknown): string | null {
  if (typeof error !== "object" || error === null) return null
  const rpc = error as { code?: unknown; message?: unknown }
  return rpc.code === -32603 && rpc.message === PROVIDER_STREAM_ERROR ? PROVIDER_STREAM_ERROR : null
}

type UsageTotals = {
  readonly inputTokens: number | null
  readonly outputTokens: number | null
  readonly cacheReadTokens: number | null
  readonly cacheWriteTokens: number | null
  readonly reasoningTokens: number | null
}
type UsageSource = "acp+events" | "events" | "receipt"
type ModelCallPurpose = "turn" | "auxiliary"
type ModelCallUsage = { readonly purpose: ModelCallPurpose; readonly tokens: UsageTotals }
const TOKEN_KEYS: Record<keyof UsageTotals, readonly string[]> = {
  inputTokens: ["inputTokens", "input_tokens"],
  outputTokens: ["outputTokens", "output_tokens"],
  cacheReadTokens: ["cacheReadTokens", "cache_read_tokens"],
  cacheWriteTokens: ["cacheWriteTokens", "cache_write_tokens"],
  reasoningTokens: ["reasoningTokens", "reasoning_tokens"],
}
const MAX_SESSION_LOG_BYTES = 33_554_432
function recordValue(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value)
}
function usageCount(record: Record<string, unknown>, keys: readonly string[]): number | null {
  for (const key of keys) {
    const value = record[key]
    if (typeof value === "number" && Number.isFinite(value) && value >= 0) return value
  }
  return null
}
function tokensOf(source: unknown): UsageTotals | null {
  if (!recordValue(source)) return null
  const tokens: UsageTotals = {
    inputTokens: usageCount(source, TOKEN_KEYS.inputTokens),
    outputTokens: usageCount(source, TOKEN_KEYS.outputTokens),
    cacheReadTokens: usageCount(source, TOKEN_KEYS.cacheReadTokens),
    cacheWriteTokens: usageCount(source, TOKEN_KEYS.cacheWriteTokens),
    reasoningTokens: usageCount(source, TOKEN_KEYS.reasoningTokens),
  }
  return Object.values(tokens).some(value => value !== null) ? tokens : null
}
function mapTokens(transform: (field: keyof UsageTotals) => number | null): UsageTotals {
  return {
    inputTokens: transform("inputTokens"),
    outputTokens: transform("outputTokens"),
    cacheReadTokens: transform("cacheReadTokens"),
    cacheWriteTokens: transform("cacheWriteTokens"),
    reasoningTokens: transform("reasoningTokens"),
  }
}
function sumTokens(rows: readonly UsageTotals[]): UsageTotals {
  return mapTokens(field => {
    let total: number | null = null
    for (const row of rows) {
      const value = row[field]
      if (value !== null) total = (total ?? 0) + value
    }
    return total
  })
}
function addTokens(base: UsageTotals, extra: UsageTotals): UsageTotals {
  return mapTokens(field => {
    const a = base[field], b = extra[field]
    return a === null ? b : b === null ? a : a + b
  })
}
function modelCallPurpose(value: unknown): ModelCallPurpose {
  if (value === undefined || value === "turn") return "turn"
  if (value === "compaction" || value === "cache_warming" || value === "auxiliary") return "auxiliary"
  accountingNote(`unknown model_call purpose ${JSON.stringify(value)} counted as auxiliary`)
  return "auxiliary"
}

const job = JSON.parse(readFileSync(process.argv[2]!, "utf8")) as AcpJob
const MAX_LINE = 8_388_608, MAX_FINAL = 1_048_576, MAX_EVENTS = 16_777_216, MAX_STDERR = 65_536
const CANCEL_WAIT_MS = 5000, EXIT_WAIT_MS = 2000
let reason: Reason | null = null, stopReason: string | null = null, sessionId: string | null = null
let finalText = "", usage: unknown = null, stderr = "", eventBytes = 0, permissionRequests = 0, finished = false
let policyViolation: string | null = null, streamError: string | null = null, quotaResetsAt: string | null = null
let sessionLogPath: string | null = null, sessionLogBaseline: number | null = null

function sessionModelCalls(): ModelCallUsage[] | null {
  if (!sessionLogPath || sessionLogBaseline === null) return null
  let size: number
  try { size = statSync(sessionLogPath).size } catch (failure) { accountingNote(`session log unreadable (${failure instanceof Error ? failure.message : String(failure)})`); return null }
  const length = size - sessionLogBaseline
  if (length < 0 || length > MAX_SESSION_LOG_BYTES) { accountingNote(`session log delta ${length} outside accounting bounds`); return null }
  if (length === 0) return []
  const bytes = Buffer.alloc(length)
  let got = 0
  try {
    const fd = openSync(sessionLogPath, "r")
    try { got = readSync(fd, bytes, 0, length, sessionLogBaseline) } finally { closeSync(fd) }
  } catch (failure) { accountingNote(`session log read failed (${failure instanceof Error ? failure.message : String(failure)})`); return null }
  const chunk = bytes.subarray(0, got).toString("utf8")
  const lastNewline = chunk.lastIndexOf("\n")
  if (lastNewline < 0) return []
  const rows: ModelCallUsage[] = []
  for (const line of chunk.slice(0, lastNewline).split("\n")) {
    if (!line.trim()) continue
    let value: unknown
    try { value = JSON.parse(line) } catch (failure) { accountingNote(`session log line unparseable (${failure instanceof Error ? failure.message : String(failure)})`); return null }
    if (!recordValue(value) || value.type !== "model_call" || !recordValue(value.data)) continue
    const tokens = tokensOf(value.data)
    rows.push({ purpose: modelCallPurpose(value.data.purpose), tokens: tokens ?? {
      inputTokens: null, outputTokens: null, cacheReadTokens: null, cacheWriteTokens: null, reasoningTokens: null,
    } })
  }
  return rows
}
function sameInputOutput(left: UsageTotals, right: UsageTotals): boolean {
  return left.inputTokens !== null && right.inputTokens !== null && left.outputTokens !== null && right.outputTokens !== null
    && left.inputTokens === right.inputTokens && left.outputTokens === right.outputTokens
}
function addAuxiliaryUnlessInclusive(acp: UsageTotals, all: UsageTotals, auxiliary: UsageTotals): UsageTotals {
  return mapTokens(field => {
    const base = acp[field], total = all[field], extra = auxiliary[field]
    if (extra === null) return base
    if (base === null) return extra
    return base === total ? base : base + extra
  })
}
function accountingNote(message: string): void {
  stderr += `accounting: ${message}; `
}
function inclusiveUsage(): { inclusive_usage: UsageTotals | null; usage_source: UsageSource } {
  const rows = sessionModelCalls()
  if (rows === null || rows.length === 0) return { inclusive_usage: null, usage_source: "receipt" }
  const acp = tokensOf(usage)
  const auxiliary = sumTokens(rows.filter(row => row.purpose === "auxiliary").map(row => row.tokens))
  const all = sumTokens(rows.map(row => row.tokens))
  if (acp !== null) {
    const turns = sumTokens(rows.filter(row => row.purpose === "turn").map(row => row.tokens))
    if (sameInputOutput(acp, turns)) return { inclusive_usage: addAuxiliaryUnlessInclusive(acp, all, auxiliary), usage_source: "acp+events" }
    if (sameInputOutput(acp, all)) return { inclusive_usage: acp, usage_source: "receipt" }
    return { inclusive_usage: addAuxiliaryUnlessInclusive(acp, all, auxiliary), usage_source: "acp+events" }
  }
  if (Object.values(all).some(value => value !== null)) return { inclusive_usage: all, usage_source: "events" }
  return { inclusive_usage: null, usage_source: "receipt" }
}
function logFileSize(path: string): number {
  try { return statSync(path).size } catch { return 0 }
}
function receipt(termination: "verified" | "unverified", childPid: number | null) {
  const accounting = inclusiveUsage()
  writeReceipt(job.output, { schema: 2, transport: "acp", nonce: job.nonce, supervisor_pid: process.pid, child_pid: childPid, session_id: sessionId,
    reason, stop_reason: stopReason, stream_error: streamError, quota_resets_at: quotaResetsAt, final_text: finalText, usage, ...accounting, termination, permission_requests: permissionRequests, policy_violation: policyViolation, stderr: stderr.slice(-4096) })
}

try { assertBridgeEnabled(); assertFxRuntimeEnabled() } catch (error) {
  reason = "spawn"; stderr = String(error)
  receipt("verified", null); process.exit(1)
}
const errorFd = openSync(job.errors, "wx", 0o600)
let env: NodeJS.ProcessEnv, shellRule: (command: string) => string | null, checkGitCommand: (command: string) => { block?: true; reason?: string }
try {
  env = secretEnvironment(job.env, job.env_files)
  ;({ shellRule } = await import(SHELL_RULE_PATH) as { shellRule: typeof shellRule })
  ;({ checkGitCommand } = await import(GIT_GUARD_PATH) as { checkGitCommand: typeof checkGitCommand })
} catch (error) {
  reason = "spawn"; stderr = String(error)
  closeSync(errorFd); receipt("verified", null); process.exit(1)
}
const child = spawn(job.executable, job.args, { cwd: job.cwd, env, detached: true, stdio: ["pipe", "pipe", "pipe"] })
const childPid = child.pid ?? null
const exited = new Promise<void>(resolve => child.once("close", () => resolve()))
child.once("error", error => { if (!reason) reason = "spawn"; stderr += error.message })
child.stderr.setEncoding("utf8")
child.stderr.on("data", (chunk: string) => {
  if (stderr.length < MAX_STDERR) stderr += chunk
  try { writeFileSync(errorFd, chunk) } catch { void stop("supervision") }
})

let nextId = 0
const pending = new Map<number, { resolve(value: Record<string, unknown>): void }>()
let buffer = ""
child.stdout.setEncoding("utf8")
child.stdout.on("data", (chunk: string) => {
  buffer += chunk
  if (buffer.length > MAX_LINE && !buffer.includes("\n")) { void stop("protocol"); return }
  let index: number
  while ((index = buffer.indexOf("\n")) >= 0) {
    const line = buffer.slice(0, index); buffer = buffer.slice(index + 1)
    if (!line.trim()) continue
    let message: Record<string, unknown>
    try { message = JSON.parse(line) as Record<string, unknown> } catch { void stop("protocol"); return }
    handle(message)
  }
})
function send(message: Record<string, unknown>): void {
  if (child.stdin.writable) child.stdin.write(JSON.stringify({ jsonrpc: "2.0", ...message }) + "\n")
}
function call(method: string, params: unknown): Promise<Record<string, unknown>> {
  const id = ++nextId
  return new Promise(resolve => { pending.set(id, { resolve }); send({ id, method, params }) })
}
function record(update: unknown): void {
  const line = JSON.stringify({ at: Date.now(), update }) + "\n"
  if (eventBytes + line.length > MAX_EVENTS) return
  eventBytes += line.length
  try { appendFileSync(job.events, line, { mode: 0o600 }) } catch { void stop("supervision") }
}
type ShellDecision = { readonly optionId: "allow_once" } | { readonly optionId: "reject_once"; readonly reason: string }
const EMULATION_PREFIX = "__usr_agent_cmd="
const EMULATION_SUFFIX = "; if [ -n \"${ZSH_VERSION-}\" ]; then emulate sh -c \"unset __usr_agent_cmd; $__usr_agent_cmd\"; else eval \"unset __usr_agent_cmd; $__usr_agent_cmd\"; fi"
/** The command the worker wrote, without the sh emulation `usr-hook shellrule` wraps it in; the guards cannot see through that quoting. */
function agentCommand(text: string): string {
  let command = text.trim()
  while (command.startsWith(EMULATION_PREFIX)) {
    const quoted = command.endsWith(EMULATION_SUFFIX) ? command.slice(EMULATION_PREFIX.length, -EMULATION_SUFFIX.length) : ""
    if (!/^'(?:[^']|'\\'')*'$/.test(quoted)) throw new Error("unrecognized shell emulation wrapper")
    command = quoted.slice(1, -1).replaceAll("'\\''", "'").trim()
  }
  return command
}
/** Decides a writer's shell call as Pi's shell-rule and Git guard extensions do; null for every request this job may not answer. */
function shellDecision(params: unknown): ShellDecision | null {
  if (!job.approve_shell || !recordValue(params) || !recordValue(params.toolCall)) return null
  const { name, rawInput } = params.toolCall
  if (name !== "shell" || !recordValue(rawInput)) return null
  const { action } = rawInput
  if (action === "stop" || (action === "interact" && rawInput.chars == null)) return { optionId: "allow_once" }
  const text = action === "run" ? rawInput.command : action === "interact" ? rawInput.chars : undefined
  if (typeof text !== "string") return null
  try {
    const command = agentCommand(text)
    const git = checkGitCommand(command)
    const reason = shellRule(command) ?? (git.block ? git.reason ?? "Git command blocked" : null)
    return reason === null ? { optionId: "allow_once" } : { optionId: "reject_once", reason }
  } catch (error) { return { optionId: "reject_once", reason: "shell guard failed: " + String(error) } }
}
function handle(message: Record<string, unknown>): void {
  const id = message.id, method = message.method
  if (typeof method !== "string") {
    if (typeof id === "number") { pending.get(id)?.resolve(message); pending.delete(id) }
    return
  }
  if (id !== undefined) {
    if (method === "session/request_permission") {
      permissionRequests++
      const decision = shellDecision(message.params)
      if (decision) {
        record({ sessionUpdate: "permission_request_decided", decision, params: message.params })
        send({ id, result: { outcome: { outcome: "selected", optionId: decision.optionId } } })
        return
      }
      record({ sessionUpdate: "permission_request_denied", params: message.params })
      send({ id, result: { outcome: { outcome: "cancelled" } } })
      void stop("permission")
    } else send({ id, error: { code: -32601, message: "Client method not provided: " + method } })
    return
  }
  if (method !== "session/update") return
  const params = message.params as { update?: Record<string, unknown> } | undefined
  const update = params?.update
  if (!update) return
  record(update)
  if (update.sessionUpdate === "tool_call") {
    finalText = ""
    if (typeof update.name === "string" && job.ungated_tools.includes(update.name)) { policyViolation = update.name; void stop("policy") }
  }
  else if (update.sessionUpdate === "agent_message_chunk") {
    const content = update.content as { type?: string; text?: unknown } | undefined
    if (content?.type === "text" && typeof content.text === "string" && finalText.length + content.text.length <= MAX_FINAL) finalText += content.text
  }
}

function descendants(root: number): Map<number, string> {
  const found = new Map<number, string>()
  try {
    const rows = execFileSync("ps", ["-A", "-o", "pid=,ppid=,lstart="], { encoding: "utf8", timeout: 2000, maxBuffer: 8_000_000 })
    const children = new Map<number, Array<{ pid: number; start: string }>>()
    for (const row of rows.split("\n")) {
      const match = /^\s*(\d+)\s+(\d+)\s+(.+?)\s*$/.exec(row)
      if (!match) continue
      const list = children.get(Number(match[2])) ?? []
      list.push({ pid: Number(match[1]), start: match[3]! })
      children.set(Number(match[2]), list)
    }
    const queue = [root]
    while (queue.length) for (const entry of children.get(queue.shift()!) ?? []) { found.set(entry.pid, entry.start); queue.push(entry.pid) }
  } catch { /* an empty snapshot leaves termination to the group check */ }
  return found
}
function startOf(pid: number): string | null {
  try { return execFileSync("ps", ["-o", "lstart=", "-p", String(pid)], { encoding: "utf8", timeout: 2000 }).trim() || null } catch { return null }
}
function groupAlive(pgid: number): boolean {
  try { process.kill(-pgid, 0); return true } catch (error) { return (error as NodeJS.ErrnoException).code === "EPERM" }
}
const wait = (ms: number) => new Promise<void>(resolve => setTimeout(resolve, ms))
async function settle(promise: Promise<unknown>, ms: number): Promise<boolean> {
  return Promise.race([promise.then(() => true), wait(ms).then(() => false)])
}

let promptCall: Promise<Record<string, unknown>> | null = null
let stopping: Promise<void> | null = null
function stop(why: Reason): Promise<void> {
  if (!reason) reason = why
  stopping ??= shutdown()
  return stopping
}
async function shutdown(): Promise<void> {
  clearTimeout(deadline); if (exhaustionTimer) clearInterval(exhaustionTimer)
  const tree = childPid ? descendants(childPid) : new Map<number, string>()
  if (promptCall && !finished && sessionId) {
    send({ method: "session/cancel", params: { sessionId } })
    const answered = await settle(promptCall, CANCEL_WAIT_MS)
    if (answered) finished = true
  }
  child.stdin.end()
  if (!await settle(exited, EXIT_WAIT_MS) && childPid) {
    try { process.kill(-childPid, "SIGTERM") } catch { /* already gone */ }
    if (!await settle(exited, EXIT_WAIT_MS)) {
      try { process.kill(-childPid, "SIGKILL") } catch { /* already gone */ }
      await settle(exited, EXIT_WAIT_MS)
    }
  }
  for (const [pid, start] of tree) if (startOf(pid) === start) { try { process.kill(pid, "SIGKILL") } catch { /* exited */ } }
  await wait(100)
  const survivors = [...tree].filter(([pid, start]) => startOf(pid) === start)
  const verified = child.exitCode !== null || child.signalCode !== null
  try { closeSync(errorFd) } catch { /* closed */ }
  const spent = reason && ENDED_ITSELF.has(reason) ? quotaWatch?.ended() : null
  if (spent) { reason = "exhausted"; quotaResetsAt = spent.resets_at }
  receipt(verified && survivors.length === 0 && !(childPid && groupAlive(childPid)) ? "verified" : "unverified", childPid)
  process.exit(0)
}

for (const signal of ["SIGTERM", "SIGINT", "SIGHUP", "SIGQUIT"] as const) process.on(signal, () => void stop("cancelled"))
const deadline = setTimeout(() => void stop("deadline"), job.wallMs)
const quotaWatch = job.exhaustion ? exhaustionWatcher(job.exhaustion) : null
const exhaustionTimer = quotaWatch ? setInterval(() => {
  const spent = quotaWatch.hit()
  if (!spent || reason) return
  quotaResetsAt = spent.resets_at
  void stop("exhausted")
}, 2000) : undefined
void exited.then(() => { if (!finished) void stop("crash") })

function logSize(): number { try { return statSync(job.acp_log).size } catch { return 0 } }
function logSince(offset: number): string {
  try {
    const fd = openSync(job.acp_log, "r")
    try {
      const length = Math.min(Math.max(0, logSize() - offset), MAX_LINE)
      const bytes = Buffer.alloc(length)
      return bytes.subarray(0, readSync(fd, bytes, 0, length, offset)).toString("utf8")
    } finally { closeSync(fd) }
  } catch { return "" }
}

async function run(): Promise<void> {
  const init = await call("initialize", { protocolVersion: 1, clientCapabilities: { fs: { readTextFile: false, writeTextFile: false }, terminal: false } })
  const info = (init.result as { agentInfo?: { version?: unknown } } | undefined)?.agentInfo
  if (info?.version !== job.selection.runtimeVersion) { stderr += "unexpected ACP agent: " + JSON.stringify(init).slice(0, 500); return stop("protocol") }
  const opened = job.resume
    ? await call("session/resume", { sessionId: job.resume, cwd: job.cwd, mcpServers: job.mcp_servers ?? [] })
    : await call("session/new", { cwd: job.cwd, mcpServers: job.mcp_servers ?? [] })
  const result = opened.result as { sessionId?: unknown; configOptions?: Array<{ id?: unknown; currentValue?: unknown }> } | undefined
  if (!result) { stderr += "ACP session admission failed: " + JSON.stringify(opened.error ?? opened).slice(0, 500); return stop("protocol") }
  const id = job.resume ?? result.sessionId
  if (typeof id !== "string" || !/^[a-zA-Z0-9_-]{1,128}$/.test(id)) { stderr += "ACP session identity missing"; return stop("protocol") }
  sessionId = id
  writeFileSync(job.output + ".native.json", JSON.stringify({ nonce: job.nonce, supervisor_pid: process.pid, child_pid: childPid, session_id: id }), { mode: 0o600 })
  const effective = Object.fromEntries((result.configOptions ?? []).map(option => [String(option.id), option.currentValue]))
  for (const key of ["provider", "model", "effort"] as const) if (effective[key] !== job.selection[key]) {
    stderr += `ACP effective ${key} ${JSON.stringify(effective[key])} differs from admitted ${JSON.stringify(job.selection[key])}`
    return stop("pin_mismatch")
  }
  const fxHome = typeof job.fxHome === "string" ? job.fxHome : typeof job.env.FX_HOME === "string" ? job.env.FX_HOME : null
  sessionLogPath = fxHome ? join(fxHome, "sessions/v2", id, "log.jsonl") : null
  sessionLogBaseline = sessionLogPath ? logFileSize(sessionLogPath) : null
  const offset = logSize()
  promptCall = call("session/prompt", { sessionId: id, prompt: [{ type: "text", text: job.prompt }] })
  const response = await promptCall
  finished = true
  const outcome = response.result as { stopReason?: unknown; usage?: unknown } | undefined
  if (!outcome || typeof outcome.stopReason !== "string") {
    stderr += "ACP prompt failed: " + JSON.stringify(response.error ?? response).slice(0, 500)
    const named = namedProviderStreamError(response.error)
    if (named) {
      streamError = named
      return stop("stream_error")
    }
    return stop("protocol")
  }
  stopReason = outcome.stopReason; usage = outcome.usage ?? null
  // FX 0.0.20 reports stopReason max_turn_requests at max_agent_steps; 0.0.17 used refused with outcome_kind=step_limit.
  if (stopReason === "max_turn_requests" || stopReason === "refused" && /outcome_kind=step_limit/.test(logSince(offset))) return stop("step_limit")
  const known: Record<string, Reason> = { end_turn: "end_turn", refused: "refused", max_tokens: "max_tokens", cancelled: "cancelled" }
  return stop(known[stopReason] ?? "protocol")
}
run().catch(error => { stderr += String(error); void stop("supervision") })
