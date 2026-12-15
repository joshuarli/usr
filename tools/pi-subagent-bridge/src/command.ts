import { execFileSync, spawn, type ChildProcess } from "node:child_process"
import { appendFileSync, closeSync, openSync, readFileSync, readlinkSync, readSync, statSync } from "node:fs"
import { randomUUID } from "node:crypto"

import { plannedCommand, type LaunchRequest } from "./launch.ts"
import { isBannedModel } from "./policy.ts"
import { assertBridgeEnabled, assertHarnessEnabled, type HarnessSwitches } from "./harnesses.ts"
import { workerEnvironment } from "./worker-env.ts"
import { deadlineTimeout } from "./steer-deadline.ts"
import { readBoundedLog } from "./bounded-log.ts"
export { COMMAND_MODEL, COMMAND_EMBER_MODEL, type Effort } from "./policy.ts"
export type CommandRun = { pid: number; output: string; errors: string; started_at: string; proc_start?: string | null }
export type CommandResult = {
  subtype: "success" | "error" | "max_turns"
  sessionId?: string
  stopReason?: string
  usage?: unknown
  finalText?: string
  error?: unknown
}

const children = new Map<number, ChildProcess>()
const MAX_TURNS = 100_000
/** Marker read by the managed cmd shim so a bridge-admitted leaf runs while the top-level harness is off. */
export const BRIDGE_LEAF_ENV = "USR_BRIDGE_LEAF"
export const BRIDGE_LEAF_COMMAND_CODE = "command-code"
export function commandEnvironment(source: NodeJS.ProcessEnv = process.env): NodeJS.ProcessEnv {
  return { ...workerEnvironment(source), [BRIDGE_LEAF_ENV]: BRIDGE_LEAF_COMMAND_CODE }
}

export function startCommand(request: LaunchRequest, switches?: HarnessSwitches): CommandRun {
  assertBridgeEnabled(switches)
  if (request.bridgeAdmitted !== true) assertHarnessEnabled("command-code", switches)
  const { directory, logDirectory, prompt: text, resume, selection: { model, effort }, access } = request
  if (isBannedModel(model)) throw new Error("Prohibited Command Code model: " + model)
  const suffix = randomUUID()
  const output = request.planned_run?.output ?? `${logDirectory}/${suffix}.ndjson`
  const errors = request.planned_run?.errors ?? `${logDirectory}/${suffix}.stderr`
  const stdout = openSync(output, "wx", 0o600)
  const stderr = openSync(errors, "wx", 0o600)
  const args = [
    "-p", text,
    "--model", model,
    "--effort", effort,
    "--output-format", "json",
    "--verbose",
    "--max-turns", String(MAX_TURNS),
    "--skip-onboarding", "--no-auto-update", "--trust", "--no-skills",
    ...(access.kind === "read-only" ? ["--plan"] : ["--yolo"]),
    ...(resume ? ["--resume", resume] : []),
  ]
  try {
    const invocation = plannedCommand("cmd", args, request.planned_run)
    const child = spawn(invocation.executable, invocation.args, {
      cwd: directory, detached: true,
      env: commandEnvironment(),
      stdio: ["ignore", stdout, stderr],
    })
    const pid = child.pid
    child.on("error", (error: Error) => {
      if (pid !== undefined) children.delete(pid)
      appendFileSync(errors, "spawn error: " + error.message + "\n")
    })
    child.on("close", () => {
      if (pid !== undefined) children.delete(pid)
    })
    if (pid === undefined) throw new Error("Cannot start Command Code: cmd missing or not executable")
    children.set(pid, child)
    child.unref()
    return { pid, output, errors, started_at: request.planned_run?.started_at ?? new Date().toISOString(), proc_start: processStartTime(pid) }
  } finally {
    closeSync(stdout)
    closeSync(stderr)
  }
}

export function groupAlive(pid: number): boolean {
  try { process.kill(-pid, 0); return true }
  catch (error) { return (error as NodeJS.ErrnoException).code !== "ESRCH" }
}

export function workerAlive(run: CommandRun, owned: boolean): boolean {
  const identity = owned ? "same" : processIdentity(run)
  return identity === "same" || identity === "unknown" || (identity === "gone" && groupAlive(run.pid))
}

export function commandResult(run: CommandRun): { state: string; result: CommandResult | null; stderr: string | null } {
  if (workerAlive(run, children.has(run.pid))) return { state: "running", result: null, stderr: null }
  let tail = ""
  try {
    const fs = statSync(run.output)
    const max = 1024 * 1024
    const size = Math.min(max, fs.size)
    const fh = openSync(run.output, "r")
    try {
      const buf = Buffer.alloc(size)
      const got = readSync(fh, buf, 0, buf.length, fs.size - size)
      tail = buf.subarray(0, got).toString("utf8")
    } finally { closeSync(fh) }
  } catch { /* A failed spawn can produce no stdout. */ }
  let last: CommandResult | null = null
  for (const line of tail.split("\n")) {
    if (!line.trim().startsWith("{")) continue
    try {
      const raw: unknown = JSON.parse(line)
      if (raw && typeof raw === "object" && "type" in raw && raw.type === "result" &&
        "subtype" in raw && (raw.subtype === "success" || raw.subtype === "error" || raw.subtype === "max_turns")) {
        last = raw as CommandResult
      }
    } catch { /* Unfinished stream write. */ }
  }
  let stderr: string | null = null
  if (last === null) {
    try { stderr = readBoundedLog(run.errors).slice(-2000) || null } catch { /* No stderr yet. */ }
  }
  if (last) {
    const state = last.subtype === "success" ? "succeeded" : last.subtype === "max_turns" ? "turn_limit" : "failed"
    return { state, result: last, stderr }
  }
  if (stderr?.includes("spawn error:")) return { state: "failed", result: null, stderr }
  return { state: "interrupted", result: null, stderr }
}

export function processCommandLine(pid: number): string | null {
  try {
    return execFileSync("ps", ["-o", "command=", "-p", String(pid)], {
      encoding: "utf8", timeout: deadlineTimeout(1000), maxBuffer: 1 << 16,
    }).trim() || null
  } catch { return null }
}

export function processCwd(pid: number): string | null {
  if (process.platform === "linux") {
    try { return readlinkSync("/proc/" + pid + "/cwd") } catch { return null }
  }
  try {
    const out = execFileSync("lsof", ["-a", "-p", String(pid), "-d", "cwd", "-Fn"], {
      encoding: "utf8", timeout: deadlineTimeout(1000),
    })
    return out.split("\n").find(line => line.startsWith("n"))?.slice(1) ?? null
  } catch { return null }
}

/** Identity of the recorded process against live state, whatever bridge spawned it. */
export function verifiedProcess(run: CommandRun, cwd: string, executable: string): "same" | "different" | "gone" | "unknown" {
  if (!processAlive(run.pid)) return "gone"
  if (run.proc_start === undefined || run.proc_start === null) return "unknown"
  const current = processStartTime(run.pid)
  if (current === null) return "unknown"
  if (current !== run.proc_start) return "different"
  const worktree = processCwd(run.pid)
  if (worktree !== null && worktree !== cwd) return "different"
  const command = processCommandLine(run.pid)
  if (command !== null && !command.toLowerCase().includes(executable)) return "different"
  return "same"
}

/** Signal the recorded process group only when this bridge spawned it or its identity still checks out; a group whose leader exited stays signalable because its pgid cannot be reused while the group lives. */
export function verifiedSignal(run: CommandRun, cwd: string | undefined, children: Map<number, ChildProcess>, executable: string): boolean {
  if (children.get(run.pid)) {
    try { process.kill(-run.pid, "SIGTERM"); return true } catch { return false }
  }
  if (cwd === undefined) return false
  const identity = verifiedProcess(run, cwd, executable)
  if (identity !== "same" && !(identity === "gone" && groupAlive(run.pid))) return false
  try { process.kill(-run.pid, "SIGTERM"); return true } catch { return false }
}

export function processStartTime(pid: number): string | null {
  if (process.platform === "linux") {
    try {
      const stat = readFileSync("/proc/" + pid + "/stat", "utf8")
      const end = stat.lastIndexOf(")")
      if (end < 0) return null
      return stat.slice(end + 1).trim().split(/\s+/)[19] || null
    } catch { return null }
  }
  try {
    const value = execFileSync("ps", ["-o", "lstart=", "-p", String(pid)], {
      encoding: "utf8", timeout: deadlineTimeout(1000),
    }).trim()
    return value || null
  } catch { return null }
}

export function processIdentity(run: CommandRun): "same" | "different" | "gone" | "unknown" {
  if (!processAlive(run.pid)) return "gone"
  if (!run.proc_start) return "unknown"
  const current = processStartTime(run.pid)
  if (current === null) return "unknown"
  return current === run.proc_start ? "same" : "different"
}

export function commandSession(run: CommandRun): string | null {
  const result = commandResult(run).result
  if (result?.sessionId) return result.sessionId
  try {
    return /^session:[ \t]*(\S+)[ \t]*$/m.exec(readBoundedLog(run.errors))?.[1] ?? null
  } catch { return null }
}

function processAlive(pid: number): boolean {
  try {
    process.kill(pid, 0)
    return true
  } catch (error) {
    return (error as NodeJS.ErrnoException).code === "EPERM"
  }
}

export function cancelCommand(run: CommandRun, cwd?: string): boolean {
  return verifiedSignal(run, cwd, children, "cmd")
}
