import test from "node:test"
import assert from "node:assert/strict"
import {
  OPENROUTER_MISSING_KEY, clearOpenRouterPreflightCache, ensureOpenRouterApiKey,
  openRouterKeyState, openRouterModelsJson, openRouterZdrEligibility, preflightOpenRouter,
  type OpenRouterFetch,
} from "../src/openrouter.ts"
import { OPENROUTER_THINKING_LEVEL_MAP } from "../src/tier-policy.ts"

const NOW = Date.parse("2026-12-16T00:00:00.000Z")
const KEY = "sk-or-v1-test-key-value"

function fetchReturning(zdrBody: unknown, keyBody: unknown, counts: { zdr: number; key: number }): OpenRouterFetch {
  return async (url) => {
    if (url.endsWith("/endpoints/zdr")) { counts.zdr++; return { ok: true, status: 200, json: async () => zdrBody } }
    if (url.endsWith("/auth/key")) { counts.key++; return { ok: true, status: 200, json: async () => keyBody } }
    throw new Error("unexpected url " + url)
  }
}

const MODEL = "deepseek/deepseek-v4.1-flash-1214"
// The live inventory is one flat list of endpoints across all models.
const zdrOk = { data: [
  { model_id: "other/model", provider_name: "Other", safety_retention: false },
  { model_id: MODEL, provider_name: "Eligible", safety_retention: false },
  { model_id: MODEL, provider_name: "Retains", safety_retention: true },
] }
const keyOk = { data: { is_management_key: false, is_provisioning_key: false, expires_at: "2027-01-15T00:00:00.000Z", limit_remaining: 10, effective_budget: { remaining_usd: 10 } } }

test("the generated models config pins the exact model with strict routing and preserves other providers", () => {
  const merged = openRouterModelsJson({
    providers: {
      anthropic: { models: [{ id: "keep-me" }] },
      openrouter: { models: [{ id: "deepseek/deepseek-v4.1-flash-1214", name: "stale" }, { id: "other/model" }] },
    },
  }) as { providers: Record<string, { models: Array<Record<string, unknown>> }> }
  assert.deepEqual(merged.providers.anthropic.models, [{ id: "keep-me" }])
  const ids = merged.providers.openrouter.models.map(model => model.id)
  assert.equal(ids.filter(id => id === "deepseek/deepseek-v4.1-flash-1214").length, 1)
  const model = merged.providers.openrouter.models.find(entry => entry.id === "deepseek/deepseek-v4.1-flash-1214")!
  assert.deepEqual(model.thinkingLevelMap, { ...OPENROUTER_THINKING_LEVEL_MAP })
  assert.equal(model.contextWindow, 1_048_576)
  const compat = model.compat as { openRouterRouting: unknown }
  assert.deepEqual(compat.openRouterRouting, {
    zdr: true, data_collection: "deny", require_parameters: true, allow_fallbacks: false,
    max_price: { prompt: "0.15", completion: "0.60" },
  })
  assert.deepEqual(openRouterModelsJson(undefined), openRouterModelsJson({}))
  assert.ok((openRouterModelsJson({}) as { providers: Record<string, unknown> }).providers.openrouter)
})

test("ZDR eligibility requires a Safety-Retention-disabled endpoint for the exact model", () => {
  assert.deepEqual(openRouterZdrEligibility(zdrOk), { zdrEndpoints: 1 })
  assert.deepEqual(openRouterZdrEligibility({ data: [{ model_id: MODEL, safety_retention: true }, { model_id: MODEL }] }), { zdrEndpoints: 0 })
  assert.deepEqual(openRouterZdrEligibility({ data: [{ model_id: "deepseek/deepseek-v4.1-flash", safety_retention: false }] }), { zdrEndpoints: 0 })
  assert.deepEqual(openRouterZdrEligibility({ data: [] }), { zdrEndpoints: 0 })
  assert.throws(() => openRouterZdrEligibility({ nope: true }), /malformed/)
  assert.throws(() => openRouterZdrEligibility(null), /malformed/)
  assert.throws(() => openRouterZdrEligibility({ data: [{ id: MODEL, endpoints: [{ safety_retention: false }] }] }), /malformed/)
})

test("key state requires an unexpired inference key with verified remaining budget", () => {
  assert.deepEqual(openRouterKeyState(keyOk, NOW), { limitRemainingUsd: 10, expiresAt: "2027-01-15T00:00:00.000Z" })
  assert.throws(() => openRouterKeyState({ data: { ...keyOk.data, expires_at: "2026-01-01T00:00:00.000Z" } }, NOW), /expired/)
  assert.throws(() => openRouterKeyState({ data: { ...keyOk.data, effective_budget: { remaining_usd: 0 } } }, NOW), /budget/)
  assert.throws(() => openRouterKeyState({ data: { ...keyOk.data, is_management_key: true } }, NOW), /management/)
  assert.throws(() => openRouterKeyState({ data: { ...keyOk.data, expires_at: undefined } }, NOW), /expired/)
})

test("preflight fails closed on missing key, missing ZDR inventory, and HTTP errors; successes cache for the TTL", async () => {
  clearOpenRouterPreflightCache()
  await assert.rejects(preflightOpenRouter({ key: "", now: NOW }), /vault OPENROUTER_API_KEY/)
  const counts = { zdr: 0, key: 0 }
  const noZdr = { data: [{ model_id: MODEL, safety_retention: true }] }
  await assert.rejects(
    preflightOpenRouter({ key: KEY, fetchFn: fetchReturning(noZdr, keyOk, counts), now: NOW }), /ZDR endpoint/)
  const failing: OpenRouterFetch = async () => ({ ok: false, status: 500, json: async () => ({}) })
  await assert.rejects(preflightOpenRouter({ key: KEY, fetchFn: failing, now: NOW }), /HTTP 500/)
  const result = await preflightOpenRouter({ key: KEY, fetchFn: fetchReturning(zdrOk, keyOk, counts), now: NOW })
  assert.equal(result.zdrEndpoints, 1)
  assert.equal(result.limitRemainingUsd, 10)
  const cachedCounts = { ...counts }
  await preflightOpenRouter({ key: KEY, fetchFn: fetchReturning(zdrOk, keyOk, counts), now: NOW + 60_000 })
  assert.deepEqual(counts, cachedCounts)
  await preflightOpenRouter({ key: KEY, fetchFn: fetchReturning(zdrOk, keyOk, counts), now: NOW + 5 * 60_000 + 1 })
  assert.ok(counts.zdr > cachedCounts.zdr)
  clearOpenRouterPreflightCache()
})

test("the default fetch sends the key to the key check and to nothing else", async t => {
  clearOpenRouterPreflightCache()
  t.after(clearOpenRouterPreflightCache)
  const sent: Array<[string, string | null]> = []
  t.mock.method(globalThis, "fetch", async (url: string, init?: RequestInit) => {
    sent.push([new URL(url).pathname, new Headers(init?.headers).get("authorization")])
    return Response.json(url.endsWith("/auth/key") ? keyOk : zdrOk)
  })
  await preflightOpenRouter({ key: KEY, now: NOW })
  assert.deepEqual(sent, [["/api/v1/endpoints/zdr", null], ["/api/v1/auth/key", "Bearer " + KEY]])
})

test("key resolution accepts only well-shaped OpenRouter keys already in the environment", () => {
  assert.equal(ensureOpenRouterApiKey({ OPENROUTER_API_KEY: KEY }), true)
  const savedPath = process.env.PATH
  process.env.PATH = "/nonexistent-no-vault-here"
  try {
    assert.equal(ensureOpenRouterApiKey({}), false)
    assert.equal(ensureOpenRouterApiKey({ OPENROUTER_API_KEY: "not-a-key" }), false)
  } finally {
    if (savedPath === undefined) delete process.env.PATH
    else process.env.PATH = savedPath
  }
  assert.match(OPENROUTER_MISSING_KEY, /vault set OPENROUTER_API_KEY/)
})
