import { isRecord } from "./scope.ts"

export type UsageTokens = {
  readonly input_tokens: number | null
  readonly output_tokens: number | null
  readonly reasoning_tokens: number | null
  readonly cache_read_tokens: number | null
  readonly cache_write_tokens: number | null
  readonly total_tokens: number | null
}

export type UsageCost = {
  readonly usd: number
  readonly kind: "reported" | "estimated"
}

export type UsageRecord = {
  readonly wall_ms: number | null
  readonly tokens: UsageTokens | null
  readonly cost: UsageCost | null
  readonly provenance: "reported" | "estimated" | "mixed" | "unknown"
  readonly native: unknown
}

const REPORTED_COST = ["cost_reported_usd", "total_cost_usd", "cost_usd", "costUSD", "cost"] as const
const ESTIMATED_COST = ["cost_estimated_usd", "estimated_cost_usd", "estimatedCostUSD"] as const
const TOKEN_CONTAINERS = ["tokens", "usage", "token_usage", "tokenUsage"] as const
const TOKEN_KEYS = {
  input_tokens: ["input_tokens", "input", "prompt_tokens", "inputTokens"],
  output_tokens: ["output_tokens", "output", "completion_tokens", "outputTokens"],
  reasoning_tokens: ["reasoning_tokens", "reasoning", "reasoning_output_tokens", "reasoningTokens"],
  cache_read_tokens: ["cache_read_tokens", "cache_read", "cached_input_tokens", "cache_read_input_tokens", "cacheRead", "cacheReadTokens"],
  cache_write_tokens: ["cache_write_tokens", "cache_write", "cache_creation_input_tokens", "cacheWrite", "cacheWriteTokens"],
  total_tokens: ["total_tokens", "total", "totalTokens"],
} as const

function count(record: Record<string, unknown>, keys: readonly string[]): number | null {
  for (const key of keys) {
    const value = record[key]
    if (typeof value === "number" && Number.isFinite(value) && value >= 0) return value
  }
  return null
}

function container(native: Record<string, unknown>, keys: readonly string[]): Record<string, unknown> | null {
  for (const key of keys) {
    const value = native[key]
    if (isRecord(value)) return value
  }
  return null
}

function tokensFrom(native: unknown): UsageTokens | null {
  if (!isRecord(native)) return null
  const candidates = [container(native, TOKEN_CONTAINERS), native].filter((value): value is Record<string, unknown> => value !== null)
  for (const source of candidates) {
    const tokens: UsageTokens = {
      input_tokens: count(source, TOKEN_KEYS.input_tokens),
      output_tokens: count(source, TOKEN_KEYS.output_tokens),
      reasoning_tokens: count(source, TOKEN_KEYS.reasoning_tokens),
      cache_read_tokens: count(source, TOKEN_KEYS.cache_read_tokens),
      cache_write_tokens: count(source, TOKEN_KEYS.cache_write_tokens),
      total_tokens: count(source, TOKEN_KEYS.total_tokens),
    }
    if (Object.values(tokens).some(value => value !== null)) return tokens
  }
  return null
}

function costFrom(native: unknown): UsageCost | null {
  if (!isRecord(native)) return null
  const candidates = [native, container(native, ["cost"]), container(native, ["usage", "tokens", "token_usage", "tokenUsage"])]
    .filter((value): value is Record<string, unknown> => value !== null)
  for (const source of candidates) {
    const reported = count(source, REPORTED_COST)
    if (reported !== null) return { usd: reported, kind: "reported" }
    const estimated = count(source, ESTIMATED_COST)
    if (estimated !== null) return { usd: estimated, kind: "estimated" }
  }
  return null
}

function wallMs(startedAt: string | null, observedAt: string): number | null {
  if (startedAt === null) return null
  const started = Date.parse(startedAt)
  const observed = Date.parse(observedAt)
  if (!Number.isFinite(started) || !Number.isFinite(observed)) return null
  return Math.max(0, observed - started)
}

/** Normalize a backend-shaped usage value without inventing missing categories or costs. */
export function usageRecord(native: unknown, startedAt: string | null, observedAt: string): UsageRecord {
  const tokens = tokensFrom(native)
  const cost = costFrom(native)
  const reported = tokens !== null || cost?.kind === "reported"
  const estimated = cost?.kind === "estimated"
  const provenance = reported && estimated ? "mixed" : reported ? "reported" : estimated ? "estimated" : "unknown"
  return { wall_ms: wallMs(startedAt, observedAt), tokens, cost, provenance, native: native ?? null }
}
