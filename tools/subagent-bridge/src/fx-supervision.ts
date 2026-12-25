import { closeSync, openSync, readFileSync, readdirSync, readSync, renameSync, statSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { jsonText } from "./scope.ts"

export type ExhaustionWatch = { dir: string; retry_after_seconds: number }
/** A spent provider allowance and when it returns, or null when the provider gave no time. */
export type Exhaustion = { readonly resets_at: string | null }

/**
 * Scan appended FX session-log records for a quota failure or a provider-declared retry delay
 * beyond the job's bound. Content predating the watcher (resumed sessions) is baselined, never matched.
 */
export function exhaustionWatcher(exhaustion: ExhaustionWatch): {
  /** The first exhaustion since the last look, in any model call. */
  hit(): Exhaustion | null
  /** The exhaustion that failed the newest turn call, for a run that ended by itself. */
  ended(): Exhaustion | null
} {
  const exhaustionOffsets = new Map<string, number>()
  let newestTurn: Exhaustion | null = null
  function exhaustionIn(line: string): Exhaustion | null {
    const retry = /"retry_after_s":(\d{1,10})\b/.exec(line), seconds = retry ? Number(retry[1]) : null
    if (!/"failure":"quota(?:_exhausted)?"/.test(line) && (seconds === null || seconds <= exhaustion.retry_after_seconds)) return null
    const at = /"ts":(\d{13})\b/.exec(line)
    return { resets_at: at && seconds !== null ? new Date(Number(at[1]) + seconds * 1000).toISOString() : null }
  }
  function scan(baseline = false): Exhaustion | null {
    let first: Exhaustion | null = null
    let entries
    try { entries = readdirSync(exhaustion.dir, { withFileTypes: true }) } catch { return null }
    for (const entry of entries) {
      if (!entry.isDirectory()) continue
      const path = join(exhaustion.dir, entry.name, "log.jsonl")
      let stat
      try { stat = statSync(path) } catch { continue }
      let offset = exhaustionOffsets.get(path)
      if (offset === undefined) {
        offset = baseline ? stat.size : 0
        exhaustionOffsets.set(path, offset)
      }
      if (stat.size <= offset) { if (stat.size < offset) exhaustionOffsets.set(path, 0); continue }
      let chunk = ""
      try {
        const fd = openSync(path, "r")
        try {
          const buffer = Buffer.alloc(stat.size - offset)
          const got = readSync(fd, buffer, 0, buffer.length, offset)
          chunk = buffer.subarray(0, got).toString("utf8")
        } finally { closeSync(fd) }
      } catch { continue }
      const lastNewline = chunk.lastIndexOf("\n")
      if (lastNewline < 0) continue
      exhaustionOffsets.set(path, offset + lastNewline + 1)
      for (const line of chunk.slice(0, lastNewline).split("\n")) {
        const found = exhaustionIn(line)
        first ??= found
        if (line.includes('"type":"model_call"') && !/"purpose":"(?!turn")/.test(line)) newestTurn = found
      }
    }
    return first
  }
  scan(true)
  return { hit: () => scan(), ended: () => { scan(); return newestTurn } }
}

const MAX_SECRET_BYTES = 16_384

/** Read secret environment values from their 0600 files at spawn time so job records never hold them. */
export function secretEnvironment(base: NodeJS.ProcessEnv, files: Record<string, string> | undefined): NodeJS.ProcessEnv {
  const env = { ...base }
  for (const [name, path] of Object.entries(files ?? {})) {
    const content = readFileSync(path, "utf8")
    if (Buffer.byteLength(content) > MAX_SECRET_BYTES) throw new Error("secret env file too large: " + name)
    env[name] = content.trimEnd()
  }
  return env
}

export function writeReceipt(output: string, receipt: Record<string, unknown>): void {
  const temporary = output + ".tmp"
  writeFileSync(temporary, jsonText(receipt), { mode: 0o600 })
  renameSync(temporary, output)
}
