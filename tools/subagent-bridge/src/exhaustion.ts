import { randomUUID } from "node:crypto"
import { mkdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { isRecord } from "./scope.ts"

export const DEFAULT_EXHAUSTION_MS = 60 * 60 * 1000
export const ACCOUNT_EXHAUSTION_MS = 24 * 60 * 60 * 1000
export const MAX_EXHAUSTION_MS = 30 * 24 * 60 * 60 * 1000
export const TRANSIENT_EXHAUSTION_MS = 60 * 1000
export const PROBE_LEASE_MS = 2 * 60 * 1000

export type RouteRef =
  | { readonly executor: "codex"; readonly model: string }
  | { readonly executor: "fx"; readonly provider: string; readonly model: string }
  | { readonly executor: "pi"; readonly providerID: string; readonly id: string }

export type ExhaustedRoute = { readonly until: number; readonly reason: string; readonly recorded_at: string }
export type ProbeLease = { readonly until: number; readonly holder: string; readonly acquired_at: string }

type StoreFile = {
  readonly schema_version: 1
  readonly routes: Record<string, ExhaustedRoute>
  readonly probes: Record<string, ProbeLease>
}

const UNIT = "days?|hours?|minutes?|mins?|seconds?|secs?|d|h|m|s"
const RESET_PHRASE = new RegExp(`(?:resets?|try again|retry[\\s_-]?after)\\s*(?:in|after|:)?\\s*(?:about\\s+)?((?:\\d+\\s*(?:${UNIT})\\s*){1,6})`, "i")
const PART = new RegExp(`(\\d+)\\s*(${UNIT})\\b`, "gi")
const RETRY_FIELD = new RegExp(`retry[\\s_-]?after[\\s_-]?s?\\s*[:=]\\s*(\\d+)(?:\\s*(${UNIT}))?`, "i")
const UNIT_MS: Record<string, number> = {
  d: 86_400_000, day: 86_400_000, days: 86_400_000,
  h: 3_600_000, hour: 3_600_000, hours: 3_600_000,
  m: 60_000, min: 60_000, mins: 60_000, minute: 60_000, minutes: 60_000,
  s: 1000, sec: 1000, secs: 1000, second: 1000, seconds: 1000,
}

export function routeKey(route: RouteRef): string {
  if (route.executor === "pi") return `pi:${route.providerID}/${route.id}`
  if (route.executor === "fx") return `fx:${route.provider}/${route.model}`
  return `codex:${route.model}`
}

/**
 * The account-wide key for a route's executor or Pi provider. Credit and billing
 * failures are not model-scoped: the provider account is out of credit for every
 * model it serves, so they are recorded under this key and every lookup for the
 * same executor or provider consults it.
 */
export function accountKey(route: RouteRef): string {
  if (route.executor === "pi") return `pi:${route.providerID}/*`
  if (route.executor === "fx") return `fx:${route.provider}/*`
  return `codex:*`
}

/** The shared free-tier quota pool for an OpenRouter route, or null for other routes. */
export function freePoolKey(route: RouteRef): string | null {
  return route.executor === "pi" && route.providerID === "openrouter" ? "pi:openrouter/free-pool" : null
}

export function poolKeys(route: RouteRef): readonly string[] {
  const free = freePoolKey(route)
  return free ? [free] : []
}

/** Structured OpenRouter limit classification carried in provider error metadata. */
export function limitSource(error: unknown): string | null {
  const text = errorText(error)
  const match = /"limit_source"\s*:\s*"([^"]+)"/.exec(text) ?? /\blimit_source\s*[:=]\s*([a-z0-9_]+)/i.exec(text)
  return match ? match[1]!.toLowerCase() : null
}

/** Authoritative Retry-After delay in ms: delta-seconds or HTTP-date header forms. */
export function retryAfterMs(error: unknown, now: number): number | null {
  const text = errorText(error)
  const match = /retry-after\s*:\s*([^\n\r]+)/i.exec(text)
  if (!match) return null
  const value = match[1]!.trim()
  if (/^\d+$/.test(value)) return Math.min(MAX_EXHAUSTION_MS, Math.max(1000, Number(value) * 1000))
  const date = Date.parse(value)
  if (Number.isFinite(date) && date > now) return Math.min(MAX_EXHAUSTION_MS, Math.max(1000, date - now))
  return null
}

/** X-RateLimit-Reset as an absolute epoch-ms deadline (seconds epochs are scaled up). */
export function rateLimitResetUntil(error: unknown): number | null {
  const match = /x-ratelimit-reset\s*:\s*(\d{10,16})/i.exec(errorText(error))
  if (!match) return null
  const raw = Number(match[1])
  const until = match[1]!.length <= 10 ? raw * 1000 : raw
  return until > 0 && until <= Date.now() + MAX_EXHAUSTION_MS ? until : null
}

/** A reset stated as an absolute time, which a late look at the failure cannot move. */
function statedResetUntil(error: unknown, now: number): number | null {
  const match = /\bresets at (\d{4}-\d{2}-\d{2}T[\d:.]+Z)/i.exec(errorText(error))
  const until = match ? Date.parse(match[1]!) : NaN
  return Number.isFinite(until) ? Math.min(now + MAX_EXHAUSTION_MS, until) : null
}

/** The latest authoritative reset deadline stated by any supported hint, or null. */
export function authoritativeUntil(error: unknown, now: number): number | null {
  const candidates: number[] = []
  const retry = retryAfterMs(error, now)
  if (retry !== null) candidates.push(now + retry)
  const reset = rateLimitResetUntil(error)
  if (reset !== null) candidates.push(reset)
  const stated = statedResetUntil(error, now)
  if (stated !== null) candidates.push(stated)
  const phrase = resetDurationMs(error)
  if (phrase !== null) candidates.push(now + phrase)
  return candidates.length ? Math.max(...candidates) : null
}

export function nextUtcMidnight(now: number): number {
  const date = new Date(now)
  return Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate() + 1)
}

/** Credit or billing exhaustion, which disables the whole provider account rather than one model. */
const CREDIT = /\b(?:insufficient credits|credits? exhausted|buy extra usage|billing)\b/i
export function creditExhaustion(error: unknown): boolean {
  return CREDIT.test(errorText(error))
}

/** A provider-stated reset delay, or null when the error gives none. */
export function resetDurationMs(error: unknown): number | null {
  const text = typeof error === "string" ? error : JSON.stringify(error ?? "")
  const field = RETRY_FIELD.exec(text)
  let total = 0, parts = 0
  if (field) {
    const unitMs = UNIT_MS[(field[2] ?? "s").toLowerCase()]
    if (unitMs && Number(field[1]) > 0) { total = Number(field[1]) * unitMs; parts++ }
  }
  if (!parts) {
    const phrase = RESET_PHRASE.exec(text)
    if (phrase) {
      for (const match of phrase[1].matchAll(PART)) {
        const unit = UNIT_MS[match[2].toLowerCase()]
        if (unit) { total += Number(match[1]) * unit; parts++ }
      }
    }
  }
  if (!parts) return null
  return Math.min(MAX_EXHAUSTION_MS, Math.max(1000, total))
}

export function exhaustionUntil(error: unknown, now: number): number {
  return now + (resetDurationMs(error) ?? DEFAULT_EXHAUSTION_MS)
}

function errorText(error: unknown): string {
  return typeof error === "string" ? error : JSON.stringify(error ?? "")
}

type LockState = "alive" | "dead" | "unknown"

/** A lock whose holder has not published its pid yet is "unknown", never "dead": the publisher may still be between mkdir and write. */
function lockState(lock: string): LockState {
  let pid: number
  try { pid = Number(readFileSync(join(lock, "pid"), "utf8").trim()) }
  catch { return "unknown" }
  if (!Number.isSafeInteger(pid) || pid <= 0) return "unknown"
  try { process.kill(pid, 0); return "alive" }
  catch (error) { return (error as NodeJS.ErrnoException).code === "ESRCH" ? "dead" : "alive" }
}

const LOCK_PUBLICATION_GRACE_MS = 250

async function withLock<T>(lock: string, work: () => T): Promise<T> {
  const deadline = Date.now() + 2000
  for (;;) {
    try {
      mkdirSync(lock, { mode: 0o700 })
      try { writeFileSync(join(lock, "pid"), String(process.pid), { mode: 0o600 }) }
      catch (error) { rmSync(lock, { recursive: true, force: true }); throw error }
      break
    } catch (error) {
      if (!(error instanceof Error && "code" in error && error.code === "EEXIST")) throw error
      const state = lockState(lock)
      if (state === "dead") { rmSync(lock, { recursive: true, force: true }); continue }
      if (state === "unknown") {
        let stale = false
        try { stale = Date.now() - statSync(lock).mtimeMs > LOCK_PUBLICATION_GRACE_MS } catch { stale = true }
        if (stale) { rmSync(lock, { recursive: true, force: true }); continue }
      }
      if (Date.now() >= deadline) throw new Error("Provider exhaustion store is locked; inspect and retry safely")
      await new Promise(resolve => setTimeout(resolve, 10))
    }
  }
  try { return work() } finally { rmSync(lock, { recursive: true, force: true }) }
}

export class ExhaustionStore {
  private readonly file: string
  private readonly lock: string
  private readonly clock: () => number
  constructor(dir: string, clock: () => number = Date.now) {
    this.file = join(dir, "exhaustion.json")
    this.lock = join(dir, "exhaustion.lock")
    this.clock = clock
  }

  private read(): StoreFile {
    let raw: string
    try { raw = readFileSync(this.file, "utf8") }
    catch (error) {
      if ((error as NodeJS.ErrnoException).code === "ENOENT") return { schema_version: 1, routes: {}, probes: {} }
      throw error
    }
    const value: unknown = JSON.parse(raw)
    if (!isRecord(value) || value.schema_version !== 1 || !isRecord(value.routes))
      throw new Error("Invalid provider exhaustion store " + this.file + "; remove it to reset")
    if (value.probes !== undefined && !isRecord(value.probes))
      throw new Error("Invalid provider exhaustion store " + this.file + "; remove it to reset")
    const routes: Record<string, ExhaustedRoute> = {}
    for (const [key, entry] of Object.entries(value.routes)) {
      if (!isRecord(entry) || typeof entry.until !== "number" || !Number.isFinite(entry.until) ||
          typeof entry.reason !== "string" || typeof entry.recorded_at !== "string")
        throw new Error("Invalid provider exhaustion entry " + key + " in " + this.file)
      routes[key] = { until: entry.until, reason: entry.reason, recorded_at: entry.recorded_at }
    }
    const probes: Record<string, ProbeLease> = {}
    for (const [key, entry] of Object.entries(value.probes ?? {})) {
      if (!isRecord(entry) || typeof entry.until !== "number" || !Number.isFinite(entry.until) ||
          typeof entry.holder !== "string" || typeof entry.acquired_at !== "string")
        throw new Error("Invalid provider exhaustion probe " + key + " in " + this.file)
      probes[key] = { until: entry.until, holder: entry.holder, acquired_at: entry.acquired_at }
    }
    return { schema_version: 1, routes, probes }
  }

  private write(data: StoreFile): void {
    const tmp = this.file + "." + randomUUID() + ".tmp"
    try {
      writeFileSync(tmp, JSON.stringify(data), { mode: 0o600 })
      renameSync(tmp, this.file)
    } finally {
      rmSync(tmp, { force: true })
    }
  }

  active(key: string): ExhaustedRoute | null {
    const entry = this.read().routes[key]
    return entry && entry.until > this.clock() ? entry : null
  }

  /** The active exhaustion for a route, consulting its per-model key, shared pool keys, then its account-wide key. */
  activeRoute(route: RouteRef): ExhaustedRoute | null {
    const routes = this.read().routes, now = this.clock()
    for (const key of [routeKey(route), ...poolKeys(route), accountKey(route)]) {
      const entry = routes[key]
      if (entry && entry.until > now) return entry
    }
    return null
  }

  /** The most recent expired entry among the route's keys, for half-open probe decisions. */
  expiredEntry(route: RouteRef): ExhaustedRoute | null {
    const routes = this.read().routes, now = this.clock()
    let found: ExhaustedRoute | null = null
    for (const key of [routeKey(route), ...poolKeys(route), accountKey(route)]) {
      const entry = routes[key]
      if (entry && entry.until <= now && (!found || entry.until > found.until)) found = entry
    }
    return found
  }

  /** Take the single half-open probe lease for a pool key. Leases expire on their own, so a dead holder cannot wedge the pool. */
  async acquireProbe(key: string, ttlMs: number = PROBE_LEASE_MS): Promise<boolean> {
    return withLock(this.lock, () => {
      const data = this.read(), now = this.clock()
      const existing = data.probes[key]
      if (existing && existing.until > now) return false
      data.probes[key] = {
        until: now + ttlMs, holder: process.pid + ":" + randomUUID(), acquired_at: new Date(now).toISOString(),
      }
      this.write(data)
      return true
    })
  }

  async releaseProbe(key: string): Promise<void> {
    await withLock(this.lock, () => {
      const data = this.read()
      if (!(key in data.probes)) return
      const probes = { ...data.probes }
      delete probes[key]
      this.write({ ...data, probes })
    })
  }

  /** All still-active entries, for admission notices; expired entries are ignored, not silently rewritten. */
  activeRoutes(): Array<{ key: string; route: ExhaustedRoute }> {
    const now = this.clock()
    return Object.entries(this.read().routes).filter(([, route]) => route.until > now)
      .map(([key, route]) => ({ key, route }))
  }

  async record(route: RouteRef, error: unknown): Promise<ExhaustedRoute> {
    return withLock(this.lock, () => {
      const data = this.read(), now = this.clock()
      const source = limitSource(error)
      const hinted = authoritativeUntil(error, now)
      let key: string
      let until: number
      if (source === "openrouter_free_tier_per_minute" || source === "openrouter_free_tier_daily") {
        key = freePoolKey(route) ?? routeKey(route)
        until = source === "openrouter_free_tier_daily"
          ? Math.min(now + MAX_EXHAUSTION_MS, Math.max(hinted ?? 0, nextUtcMidnight(now)))
          : hinted ?? now + TRANSIENT_EXHAUSTION_MS
      } else if (source === "openrouter_in_flight_budget") {
        key = routeKey(route)
        until = hinted ?? now + TRANSIENT_EXHAUSTION_MS
      } else if (source === "openrouter_key_limit" || source === "openrouter_credits" ||
          (source === null && creditExhaustion(error))) {
        key = accountKey(route)
        until = hinted ?? now + ACCOUNT_EXHAUSTION_MS
      } else {
        key = routeKey(route)
        until = hinted ?? exhaustionUntil(error, now)
      }
      const existing = data.routes[key]
      if (existing && existing.until > now) return existing
      const entry: ExhaustedRoute = {
        until,
        reason: errorText(error).slice(0, 500),
        recorded_at: new Date(now).toISOString(),
      }
      data.routes[key] = entry
      this.write(data)
      return entry
    })
  }
}
