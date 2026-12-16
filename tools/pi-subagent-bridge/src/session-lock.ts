import { randomUUID } from "node:crypto"
import { linkSync, readFileSync, renameSync, rmSync, unlinkSync, writeFileSync } from "node:fs"
import { processStartTime } from "./process-run.ts"

type Holder = { pid: number; proc_start: string | null; token: string }
export type SessionLock =
  | { kind: "held"; release(): void }
  | { kind: "busy"; holder: "live" | "unverified" }

let ownStart: string | null | undefined
function self(): Holder {
  if (ownStart === undefined) ownStart = processStartTime(process.pid)
  return { pid: process.pid, proc_start: ownStart, token: randomUUID() }
}

function readHolder(path: string): Holder | "absent" | "unverified" {
  let text: string
  try { text = readFileSync(path, "utf8") }
  catch (error) { return (error as NodeJS.ErrnoException).code === "ENOENT" ? "absent" : "unverified" }
  try {
    const value: unknown = JSON.parse(text)
    if (value && typeof value === "object" && "pid" in value && "proc_start" in value && "token" in value &&
      typeof value.pid === "number" && Number.isSafeInteger(value.pid) && value.pid > 0 &&
      (typeof value.proc_start === "string" || value.proc_start === null) && typeof value.token === "string")
      return { pid: value.pid, proc_start: value.proc_start, token: value.token }
  } catch { /* an unparseable record is unverified */ }
  return "unverified"
}

function holderGone(holder: Holder): boolean {
  try { process.kill(holder.pid, 0) }
  catch (error) { return (error as NodeJS.ErrnoException).code === "ESRCH" }
  if (holder.proc_start === null) return false
  const current = processStartTime(holder.pid)
  return current !== null && current !== holder.proc_start
}

function reclaim(path: string, token: string): void {
  const moved = path + "." + randomUUID() + ".dead"
  try { renameSync(path, moved) }
  catch (error) { if ((error as NodeJS.ErrnoException).code === "ENOENT") return; throw error }
  const seen = readHolder(moved)
  if (!(typeof seen === "object" && seen.token === token)) {
    try { linkSync(moved, path) } catch { /* another holder already replaced it */ }
  }
  rmSync(moved, { force: true })
}

function release(path: string, token: string): void {
  const current = readHolder(path)
  if (typeof current !== "object" || current.token !== token) return
  try { unlinkSync(path) } catch (error) { if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error }
}

/**
 * Take the lock file at path, recording this process as its holder. A lock
 * whose recorded holder is provably gone (no such PID, or the PID now has a
 * different start time) is recovered; a live or unrecorded holder is never
 * displaced, and release removes only the lock this call created.
 */
export function acquireLock(path: string): SessionLock {
  const holder = self()
  const staging = path + "." + holder.token + ".tmp"
  writeFileSync(staging, JSON.stringify(holder), { mode: 0o600, flag: "wx" })
  try {
    for (let attempt = 0; attempt < 3; attempt++) {
      try {
        linkSync(staging, path)
        return { kind: "held", release: () => release(path, holder.token) }
      } catch (error) {
        if ((error as NodeJS.ErrnoException).code !== "EEXIST") throw error
      }
      const current = readHolder(path)
      if (current === "absent") continue
      if (current === "unverified") return { kind: "busy", holder: "unverified" }
      if (!holderGone(current)) return { kind: "busy", holder: "live" }
      reclaim(path, current.token)
    }
    return { kind: "busy", holder: "live" }
  } finally {
    rmSync(staging, { force: true })
  }
}
