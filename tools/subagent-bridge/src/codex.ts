import { readBoundedLog } from "./bounded-log.ts"
import { spawnSync, spawn, type ChildProcess } from "node:child_process"
import { appendFileSync, closeSync, openSync, readFileSync } from "node:fs"
import { randomUUID } from "node:crypto"
import { workerAlive, processStartTime, verifiedSignal, type CommandResult, type CommandRun } from "./process-run.ts"
import { plannedCommand, type LaunchRequest } from "./launch.ts"
import { fileURLToPath } from "node:url"
import { isBannedModel } from "./policy.ts"
import { assertBridgeEnabled, bridgeDelegationEnabled, assertCodexBridgeWorkerEnabled, codexBridgeWorkerEnabled, type HarnessSwitches } from "./harnesses.ts"
import { workerEnvironment } from "./worker-env.ts"
import { awaitAdmission, leafOf, workerCommand } from "./admission.ts"
const children = new Map<number, ChildProcess>()
type ExitStatus = { pid: number; code: number | null; signal: NodeJS.Signals | null }
/** What a shell reports for a command ended by SIGHUP, SIGINT, SIGKILL or SIGTERM: someone or the host stopped it, so no other route may take over. */
const STOPPED_STATUSES = new Set([129, 130, 137, 143])
const CRASH_SIGNALS = new Set(["SIGABRT", "SIGBUS", "SIGFPE", "SIGILL", "SIGSEGV", "SIGSYS", "SIGTRAP", "SIGXCPU", "SIGXFSZ"])
function exitStatusPath(output: string): string { return output + ".exit.json" }
/** Marks a run whose process only waits for Codex, its child; `process_table.xsh` looks for the same text. */
export const EXIT_RECORDER = "subagent-bridge exit recorder"
/**
 * Runs its arguments and records how they ended, because the bridge call that starts a worker does not outlive it.
 * It stays the run's process, so a signal to the run's group ends it before it can record anything.
 * A shell cannot tell a signal from an exit status above 128, so it records the status it saw.
 */
const RECORD_EXIT = `# ${EXIT_RECORDER}
record=$1; shift
"$@"
status=$?
umask 077
printf '{"pid":%s,"code":%s,"signal":null}' "$$" "$status" > "$record.tmp" && mv -f "$record.tmp" "$record"
exit "$status"`
function recordedExit(run: CommandRun): ExitStatus | null {
  try {
    const value: unknown = JSON.parse(readFileSync(exitStatusPath(run.output), "utf8"))
    if (!value || typeof value !== "object") return null
    const { pid, code, signal } = value as Record<string, unknown>
    if (typeof pid !== "number" || pid !== run.pid) return null
    if (code !== null && (typeof code !== "number" || !Number.isInteger(code))) return null
    if (signal !== null && typeof signal !== "string") return null
    if (code === null && signal === null) return null
    return { pid, code: code as number | null, signal: signal as NodeJS.Signals | null }
  } catch { return null }
}
function silentExitError(exit: ExitStatus): string {
  return exit.code !== null
    ? "Codex exited with status " + exit.code + " without a terminal event"
    : "Codex exited on " + exit.signal + " without a terminal event"
}
export function codexAvailable(switches?: HarnessSwitches): boolean {
  if (!bridgeDelegationEnabled(switches) || !codexBridgeWorkerEnabled(switches)) return false
  try {
    const env = workerEnvironment()
    delete env.OPENAI_API_KEY
    delete env.CODEX_API_KEY
    const result = spawnSync("codex", ["login", "status"], { encoding: "utf8", timeout: 5000, env, stdio: ["ignore", "pipe", "pipe"] })
    return result.status === 0 && (result.stdout + result.stderr).includes("Logged in using ChatGPT")
  } catch { return false }
}
function scoutArguments(): string[] {
  const machine = process.arch === "arm64" ? "aarch64" : "x86_64"
  const target = process.platform === "darwin" ? machine + "-apple-darwin" : machine + "-unknown-linux-musl"
  const bootstrap = fileURLToPath(new URL("../../../bootstrap/", import.meta.url))
  return [bootstrap + "xsh-run", target, bootstrap + "xsh-runtime.lock", fileURLToPath(new URL("./codex_scout.xsh", import.meta.url)), "--"]
}
export function startCodex(request: LaunchRequest, switches?: HarnessSwitches): CommandRun {
  assertBridgeEnabled(switches)
  assertCodexBridgeWorkerEnabled(switches)
  const { directory, logDirectory, prompt: text, resume, selection: { model, effort }, access } = request
  if (isBannedModel(model)) throw new Error("Prohibited Codex model: " + model)
  const readOnly = access.kind === "read-only"
  const suffix = randomUUID(), output = request.planned_run?.output ?? `${logDirectory}/${suffix}.codex.ndjson`, errors = request.planned_run?.errors ?? `${logDirectory}/${suffix}.codex.stderr`
  const stdout = openSync(output, "wx", 0o600), stderr = openSync(errors, "wx", 0o600)
  // Write runs load the user's Codex config so its goals, memories and instructions apply; the
  // flags below still pin the model, effort, sandbox and approval, and keep the worker a leaf.
  // Read-only scouts ignore it: their guarantee rests on having no tools, and the user config can
  // add plugins and MCP servers.
  const userConfig = readOnly ? ["--ignore-user-config"] : ["--enable", "goals", "-c", "agents.enabled=false"]
  const args = ["exec", "--json", ...userConfig, "--disable", "multi_agent", "-c", 'model_provider="openai"',
    "-c", `model_reasoning_effort="${effort}"`, "-c", 'approval_policy="never"',
    "--sandbox", "danger-full-access", "--model", model,
    ...(readOnly ? ["--disable", "shell_tool", "--disable", "unified_exec",
      "--disable", "computer_use", "--disable", "browser_use", "--disable", "in_app_browser",
      "-c", `mcp_servers.bridge_scout.command="/bin/sh"`,
      "-c", `mcp_servers.bridge_scout.args=${JSON.stringify(scoutArguments())}`] : []),
    ...(resume ? ["resume", resume, text] : [text])]
  const env = workerEnvironment()
  delete env.OPENAI_API_KEY
  delete env.CODEX_API_KEY
  try {
    const planned = plannedCommand("/bin/sh", ["-c", RECORD_EXIT, "bridge-codex", exitStatusPath(output), "codex", ...args], request.planned_run)
    const leaf = leafOf("codex", output)
    const invocation = workerCommand(planned.executable, planned.args, leaf, logDirectory, env)
    const child = spawn(invocation.executable, invocation.args, { cwd: directory, env: invocation.env, detached: true, stdio: ["ignore", stdout, stderr] })
    const pid = child.pid
    child.on("error", (error) => {
      if (pid !== undefined) children.delete(pid)
      appendFileSync(errors, "spawn error: " + error.message + "\n")
    })
    child.on("close", () => { if (pid !== undefined) children.delete(pid) })
    if (pid === undefined) throw new Error("Cannot start Codex")
    awaitAdmission(pid, invocation, directory, "See " + errors + ".")
    children.set(pid, child)
    child.unref()
    return { pid, output, errors, started_at: request.planned_run?.started_at ?? new Date().toISOString(), proc_start: processStartTime(pid) }
  } finally { closeSync(stdout); closeSync(stderr) }
}
type Event = { type?: string; thread_id?: string; item?: { type?: string; text?: string }; error?: unknown; usage?: unknown }
function events(run: CommandRun): Event[] {
  let content: string
  try {
    content = readBoundedLog(run.output)
  } catch { return [] }
  return content.split("\n").flatMap((line) => {
    try { const event: unknown = JSON.parse(line); return event && typeof event === "object" ? [event as Event] : [] }
    catch { return [] }
  })
}
export function codexSession(run: CommandRun): string | null {
  return events(run).find((event) => event.type === "thread.started")?.thread_id ?? null
}
export function codexResult(run: CommandRun): { state: string; result: CommandResult | null; stderr: string | null } {
  if (workerAlive(run, children.has(run.pid))) return { state: "running", result: null, stderr: null }
  const stream = events(run), terminal = stream.findLast((event) => event.type === "turn.completed" || event.type === "turn.failed")
  const sessionId = stream.find((event) => event.type === "thread.started")?.thread_id
  if (!terminal) {
    const exit = recordedExit(run)
    if (exit !== null && (exit.code !== null ? !STOPPED_STATUSES.has(exit.code) : CRASH_SIGNALS.has(exit.signal ?? ""))) {
      const result: CommandResult = { subtype: "error", ...(sessionId ? { sessionId } : {}), error: silentExitError(exit) }
      return { state: "failed", result, stderr: null }
    }
    return { state: "interrupted", result: null, stderr: null }
  }
  if (!sessionId) return { state: "interrupted", result: null, stderr: null }
  const finalText = stream.findLast((event) => event.type === "item.completed" && event.item?.type === "agent_message")?.item?.text
  const success = terminal.type === "turn.completed"
  const result: CommandResult = { subtype: success ? "success" : "error", sessionId, finalText, error: terminal.error, usage: terminal.usage }
  return { state: success ? "succeeded" : "failed", result, stderr: null }
}
export function cancelCodex(run: CommandRun, cwd?: string): boolean {
  return verifiedSignal(run, cwd, children, "codex")
}
