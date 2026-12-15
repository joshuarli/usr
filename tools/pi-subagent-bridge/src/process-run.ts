import { execFileSync, type ChildProcess } from "node:child_process"
import { readFileSync, readlinkSync } from "node:fs"
import { deadlineTimeout } from "./steer-deadline.ts"

export type CommandRun = { pid: number; output: string; errors: string; started_at: string; proc_start?: string | null }
export type CommandResult = {
  subtype: "success" | "error" | "max_turns"
  sessionId?: string
  stopReason?: string
  usage?: unknown
  finalText?: string
  error?: unknown
}

export function groupAlive(pid: number): boolean {
  try { process.kill(-pid, 0); return true }
  catch (error) { return (error as NodeJS.ErrnoException).code !== "ESRCH" }
}

export function workerAlive(run: CommandRun, owned: boolean): boolean {
  const identity = owned ? "same" : processIdentity(run)
  return identity === "same" || identity === "unknown" || (identity === "gone" && groupAlive(run.pid))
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

function processAlive(pid: number): boolean {
  try {
    process.kill(pid, 0)
    return true
  } catch (error) {
    return (error as NodeJS.ErrnoException).code === "EPERM"
  }
}
