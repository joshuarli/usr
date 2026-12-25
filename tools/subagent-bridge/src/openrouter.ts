import { execFileSync } from "node:child_process"
import { readFileSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import {
  OPENROUTER_MODEL_ID, OPENROUTER_PROVIDER_ID, OPENROUTER_ROUTING, OPENROUTER_THINKING_LEVEL_MAP,
} from "./tier-policy.ts"

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value)
}

export const OPENROUTER_BASE_URL = "https://openrouter.ai/api/v1"
export const OPENROUTER_PREFLIGHT_TTL_MS = 5 * 60 * 1000
const KEY_PATTERN = /^sk-or-v1-[A-Za-z0-9_-]+$/

export const OPENROUTER_MISSING_KEY =
  "OpenRouter credentials are not configured in this worker (vault OPENROUTER_API_KEY unavailable; run `vault set OPENROUTER_API_KEY`, then `vault unlock OPENROUTER_API_KEY --for 30m` or start the worker through `vault OPENROUTER_API_KEY --`); admission refused"

const VAULT_FAILURE_CACHE_MS = 60_000
let vaultFailureUntil = 0

/** Resolve the OpenRouter key into this process's environment only. Never logs or returns the secret to callers that persist it. */
export function ensureOpenRouterApiKey(env: NodeJS.ProcessEnv = process.env): boolean {
  const current = env.OPENROUTER_API_KEY
  if (typeof current === "string" && KEY_PATTERN.test(current) && current.length < 4096) return true
  if (Date.now() < vaultFailureUntil) return false
  try {
    const raw = execFileSync("vault", ["get", "OPENROUTER_API_KEY"], {
      encoding: "utf8", timeout: 15_000, maxBuffer: 4096,
      stdio: ["ignore", "pipe", "ignore"],
    }).trim()
    if (KEY_PATTERN.test(raw) && raw.length < 4096) {
      env.OPENROUTER_API_KEY = raw
      return true
    }
  } catch { /* fail closed below */ }
  vaultFailureUntil = Date.now() + VAULT_FAILURE_CACHE_MS
  return false
}

export function openRouterModelDefinition(): Record<string, unknown> {
  return {
    id: OPENROUTER_MODEL_ID,
    name: "DeepSeek: DeepSeek V4.1 Flash 1214",
    api: "openai-completions",
    reasoning: true,
    input: ["text", "image"],
    contextWindow: 1_048_576,
    maxTokens: 943_718,
    cost: { input: 0.035, output: 0.5, cacheRead: 0.035, cacheWrite: 0 },
    thinkingLevelMap: { ...OPENROUTER_THINKING_LEVEL_MAP },
    compat: {
      thinkingFormat: "openrouter",
      supportsStrictMode: true,
      requiresReasoningContentOnAssistantMessages: true,
      openRouterRouting: {
        zdr: OPENROUTER_ROUTING.zdr,
        data_collection: OPENROUTER_ROUTING.data_collection,
        require_parameters: OPENROUTER_ROUTING.require_parameters,
        allow_fallbacks: OPENROUTER_ROUTING.allow_fallbacks,
        max_price: { ...OPENROUTER_ROUTING.max_price },
      },
    },
  }
}

/** Merge the pinned model into an existing models.json value, preserving every other provider verbatim. */
export function openRouterModelsJson(existing: unknown): Record<string, unknown> {
  const root: Record<string, unknown> = isRecord(existing) ? { ...existing } : {}
  const providers: Record<string, unknown> = isRecord(root.providers) ? { ...root.providers } : {}
  const provider: Record<string, unknown> = isRecord(providers[OPENROUTER_PROVIDER_ID])
    ? { ...providers[OPENROUTER_PROVIDER_ID] } : {}
  const models = Array.isArray(provider.models) ? provider.models : []
  provider.models = [
    ...models.filter(entry => !(isRecord(entry) && entry.id === OPENROUTER_MODEL_ID)),
    openRouterModelDefinition(),
  ]
  providers[OPENROUTER_PROVIDER_ID] = provider
  root.providers = providers
  return root
}

/** Write the merged models config for one worker run and return its path. The file contains no credential. */
export function writeOpenRouterModelsPath(dir: string, existingPath?: string): string {
  let existing: unknown
  if (existingPath) {
    try {
      existing = JSON.parse(readFileSync(existingPath, "utf8")) as unknown
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "ENOENT")
        throw new Error("Existing Pi models.json cannot be read or parsed; OpenRouter admission refused")
    }
  }
  const path = join(dir, "openrouter-models.json")
  writeFileSync(path, JSON.stringify(openRouterModelsJson(existing)), { mode: 0o600 })
  return path
}

export type OpenRouterEligibility = { readonly zdrEndpoints: number }
export function openRouterZdrEligibility(payload: unknown): OpenRouterEligibility {
  const data = isRecord(payload) ? payload.data : undefined
  if (!Array.isArray(data) || !data.every(endpoint => isRecord(endpoint) && typeof endpoint.model_id === "string"))
    throw new Error("OpenRouter ZDR inventory response is malformed; admission refused")
  const eligible = data.filter(endpoint =>
    isRecord(endpoint) && endpoint.model_id === OPENROUTER_MODEL_ID && endpoint.safety_retention === false)
  return { zdrEndpoints: eligible.length }
}

export type OpenRouterKeyState = { readonly limitRemainingUsd: number; readonly expiresAt: string }
export function openRouterKeyState(payload: unknown, now: number): OpenRouterKeyState {
  const data = isRecord(payload) ? payload.data : undefined
  if (!isRecord(data)) throw new Error("OpenRouter key metadata response is malformed; admission refused")
  if (data.is_management_key === true || data.is_provisioning_key === true)
    throw new Error("OpenRouter management/provisioning keys cannot run inference lanes; admission refused")
  const expiresAt = typeof data.expires_at === "string" ? data.expires_at : ""
  const expiry = Date.parse(expiresAt)
  if (!Number.isFinite(expiry) || expiry <= now)
    throw new Error("OpenRouter key is expired or carries no expiry; admission refused")
  const effective = isRecord(data.effective_budget) ? data.effective_budget : undefined
  const remaining = typeof effective?.remaining_usd === "number" ? effective.remaining_usd
    : typeof data.limit_remaining === "number" ? data.limit_remaining : Number.NaN
  if (!Number.isFinite(remaining) || remaining <= 0)
    throw new Error("OpenRouter key has no verified remaining budget; paid admission refused")
  return { limitRemainingUsd: remaining, expiresAt }
}

export type OpenRouterPreflight = OpenRouterEligibility & OpenRouterKeyState
export type OpenRouterFetch = (url: string, init?: { headers?: Record<string, string>; signal?: AbortSignal }) =>
  Promise<{ ok: boolean; status: number; json: () => Promise<unknown> }>

let cached: { readonly at: number; readonly result: OpenRouterPreflight } | undefined

/** Fail-closed admission gate: cached ZDR inventory and key budget, refreshed after the TTL. */
export async function preflightOpenRouter(deps: {
  readonly key: string
  readonly fetchFn?: OpenRouterFetch
  readonly now?: number
  readonly ttlMs?: number
} = { key: "" }): Promise<OpenRouterPreflight> {
  const now = deps.now ?? Date.now()
  const ttlMs = deps.ttlMs ?? OPENROUTER_PREFLIGHT_TTL_MS
  if (cached && now - cached.at < ttlMs && now >= cached.at) return cached.result
  if (!deps.key) throw new Error(OPENROUTER_MISSING_KEY)
  const fetchFn: OpenRouterFetch = deps.fetchFn ?? fetch
  const zdrResponse = await fetchFn(`${OPENROUTER_BASE_URL}/endpoints/zdr`, { signal: AbortSignal.timeout(10_000) })
  if (!zdrResponse.ok) throw new Error(`OpenRouter ZDR inventory request failed (HTTP ${zdrResponse.status}); admission refused`)
  const eligibility = openRouterZdrEligibility(await zdrResponse.json())
  if (eligibility.zdrEndpoints < 1)
    throw new Error(`No ZDR endpoint with Safety Retention disabled serves ${OPENROUTER_MODEL_ID}; admission refused`)
  const keyResponse = await fetchFn(`${OPENROUTER_BASE_URL}/auth/key`, {
    headers: { authorization: `Bearer ${deps.key}` }, signal: AbortSignal.timeout(10_000),
  })
  if (!keyResponse.ok) throw new Error(`OpenRouter key metadata request failed (HTTP ${keyResponse.status}); admission refused`)
  const result = { ...eligibility, ...openRouterKeyState(await keyResponse.json(), now) }
  cached = { at: now, result }
  return result
}

export function clearOpenRouterPreflightCache(): void {
  cached = undefined
}
