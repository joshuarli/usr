import test from "node:test"
import assert from "node:assert/strict"
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import {
  ACCOUNT_EXHAUSTION_MS, DEFAULT_EXHAUSTION_MS, MAX_EXHAUSTION_MS, TRANSIENT_EXHAUSTION_MS, ExhaustionStore, accountKey,
  authoritativeUntil, freePoolKey, limitSource, rateLimitResetUntil, resetDurationMs, retryAfterMs, routeKey,
} from "../src/exhaustion.ts"

const NOW = Date.parse("2026-11-24T00:00:00.000Z")
const DAY = 86_400_000

test("a stated provider reset becomes an absolute deadline, and no reset gets a bounded backoff", async () => {
  assert.equal(resetDurationMs("opencode API error (429): GoUsageLimitError - monthly, resets in 5d"), 5 * DAY)
  assert.equal(resetDurationMs("quota exhausted, resets in about 6 days"), 6 * DAY)
  assert.equal(resetDurationMs("429 GoUsageLimitError - monthly, resets in 14d 3h"), 14 * DAY + 3 * 3_600_000)
  assert.equal(resetDurationMs("rate limited; retry_after_s: 45"), 45_000)
  assert.equal(resetDurationMs("insufficient credits"), null)

  const dir = mkdtempSync(join(tmpdir(), "exhaustion-"))
  try {
    const go = { executor: "pi" as const, providerID: "opencode-go", id: "deepseek-v4.1-flash" }
    const command = { executor: "codex" as const, model: "deepseek/deepseek-v4.1-flash" }
    const now = () => NOW
    const store = new ExhaustionStore(dir, now)
    // A hintless rate-limit or quota error keeps the bounded per-model backoff;
    // credit and billing errors are account-wide for 24 hours instead (tested below).
    await store.record(command, "429 quota exhausted")
    await store.record(go, "429 GoUsageLimitError - monthly, resets in 5d")

    assert.equal(store.active(routeKey(command))?.until, NOW + DEFAULT_EXHAUSTION_MS)
    assert.equal(store.active(routeKey(go))?.until, NOW + 5 * DAY)
    assert.equal(store.activeRoutes().length, 2)

    const later = new ExhaustionStore(dir, () => NOW + DEFAULT_EXHAUSTION_MS + 1)
    assert.equal(later.active(routeKey(command)), null)
    assert.ok(later.active(routeKey(go)))
    const afterReset = new ExhaustionStore(dir, () => NOW + 5 * DAY + 1)
    assert.equal(afterReset.activeRoutes().length, 0)
  } finally { rmSync(dir, { recursive: true, force: true }) }
})

test("repeated status observations cannot extend a provider's stated reset", async () => {
  const dir = mkdtempSync(join(tmpdir(), "exhaustion-repeat-"))
  try {
    const store = new ExhaustionStore(dir, () => NOW)
    const route = { executor: "pi" as const, providerID: "opencode-go", id: "deepseek-v4.1-flash" }
    await store.record(route, "429 resets in 5d")
    await store.record(route, "429 resets in 10d")
    assert.equal(store.active(routeKey(route))?.until, NOW + 5 * DAY)
  } finally { rmSync(dir, { recursive: true, force: true }) }
})

test("a reset stated as a time is kept exactly, however late the failure is observed", async () => {
  const route = { executor: "fx" as const, provider: "gateway", model: "deepseek/deepseek-v4.1-flash" }
  const error = "provider quota exhaustion: FX reported a quota failure; resets at " + new Date(NOW + 5 * DAY).toISOString()
  for (const [observed, active] of [[NOW, true], [NOW + 4 * DAY, true], [NOW + 5 * DAY, false], [NOW + 6 * DAY, false]] as const) {
    const dir = mkdtempSync(join(tmpdir(), "exhaustion-at-"))
    try {
      const store = new ExhaustionStore(dir, () => observed)
      assert.equal((await store.record(route, error)).until, NOW + 5 * DAY)
      assert.equal(store.activeRoute(route) !== null, active)
    } finally { rmSync(dir, { recursive: true, force: true }) }
  }
  assert.equal(authoritativeUntil("quota; resets at 2099-01-01T00:00:00.000Z", NOW), NOW + MAX_EXHAUSTION_MS)
  assert.equal(authoritativeUntil("quota; resets at 2026-99-99T00:00:00.000Z", NOW), null)
})

test("a stale lock left by a dead process does not wedge the store", async () => {
  const dir = mkdtempSync(join(tmpdir(), "exhaustion-lock-"))
  try {
    const lock = join(dir, "exhaustion.lock")
    mkdirSync(lock)
    writeFileSync(join(lock, "pid"), "2147483647")
    const store = new ExhaustionStore(dir)
    await store.record({ executor: "codex", model: "gpt-6.2-sol" }, "429 quota, resets in 1h")
    assert.ok(store.active(routeKey({ executor: "codex", model: "gpt-6.2-sol" })))
  } finally { rmSync(dir, { recursive: true, force: true }) }
})

test("credit and billing errors without a reset hint are recorded for 24 hours, not the 1-hour default", async () => {
  const dir = mkdtempSync(join(tmpdir(), "exhaustion-credit-"))
  try {
    const store = new ExhaustionStore(dir, () => NOW)
    const cases = [
      {
        route: { executor: "codex" as const, model: "meta/muse-ember" },
        message: "Error: Insufficient credits for Codex.\nBuy extra usage (pay-as-you-go at API cost, zero markup) or upgrade: https://example.invalid/billing",
      },
      { route: { executor: "codex" as const, model: "gpt-6.2-sol" }, message: "credits exhausted" },
      {
        route: { executor: "pi" as const, providerID: "opencode-go", id: "deepseek-v4.1-flash" },
        message: "account billing limit reached; add a payment method",
      },
    ]
    for (const { route, message } of cases) {
      const entry = await store.record(route, message)
      assert.equal(entry.until, NOW + ACCOUNT_EXHAUSTION_MS)
      assert.notEqual(entry.until, NOW + DEFAULT_EXHAUSTION_MS)
      assert.equal(store.activeRoute(route)?.until, NOW + ACCOUNT_EXHAUSTION_MS)
      assert.equal(store.active(routeKey(route)), null)
    }
    assert.equal(resetDurationMs("Error: Insufficient credits for Codex. Buy extra usage"), null)
  } finally { rmSync(dir, { recursive: true, force: true }) }
})

test("credit exhaustion on one Codex model exhausts every Codex model through the admission lookup", async () => {
  const dir = mkdtempSync(join(tmpdir(), "exhaustion-account-"))
  try {
    const store = new ExhaustionStore(dir, () => NOW)
    const sol = { executor: "codex" as const, model: "gpt-6.2-sol" }
    const luna = { executor: "codex" as const, model: "gpt-6-luna" }
    await store.record(sol, "Error: Insufficient credits. Buy extra usage")

    assert.equal(store.activeRoute(sol)?.until, NOW + ACCOUNT_EXHAUSTION_MS)
    assert.equal(store.activeRoute(luna)?.until, NOW + ACCOUNT_EXHAUSTION_MS)
    assert.equal(store.activeRoute({ executor: "pi" as const, providerID: "opencode-go", id: "deepseek-v4.1-flash" }), null)
    // The per-model key alone does not report the account exhaustion; the dual-key lookup does.
    assert.equal(store.active(routeKey(luna)), null)
    assert.ok(store.active(accountKey(sol)))

    const pi = { executor: "pi" as const, providerID: "opencode-go", id: "deepseek-v4.1-flash" }
    await store.record(pi, "credits exhausted")
    assert.equal(store.activeRoute({ executor: "pi" as const, providerID: "opencode-go", id: "deepseek-v4-flash" })?.until, NOW + ACCOUNT_EXHAUSTION_MS)
    assert.equal(store.activeRoute({ executor: "pi" as const, providerID: "devin", id: "swe-2.1" }), null)

    const beforeExpiry = new ExhaustionStore(dir, () => NOW + ACCOUNT_EXHAUSTION_MS - 1)
    assert.ok(beforeExpiry.activeRoute(luna))
    const afterExpiry = new ExhaustionStore(dir, () => NOW + ACCOUNT_EXHAUSTION_MS + 1)
    assert.equal(afterExpiry.activeRoute(luna), null)
  } finally { rmSync(dir, { recursive: true, force: true }) }
})

test("a rate-limit 429 with a reset hint keeps the hinted duration and stays per model", async () => {
  const dir = mkdtempSync(join(tmpdir(), "exhaustion-ratelimit-"))
  try {
    const store = new ExhaustionStore(dir, () => NOW)
    const ember = { executor: "codex" as const, model: "meta/muse-ember" }
    const deepseek = { executor: "codex" as const, model: "deepseek/deepseek-v4.1-flash" }
    await store.record(ember, "429 rate limited; retry_after_s: 45")
    assert.equal(store.activeRoute(ember)?.until, NOW + 45_000)
    assert.equal(store.activeRoute(deepseek), null)
    assert.equal(store.active(accountKey(ember)), null)

    const go = { executor: "pi" as const, providerID: "opencode-go", id: "deepseek-v4.1-flash" }
    await store.record(go, "429 GoUsageLimitError - monthly, resets in 5d")
    assert.equal(store.activeRoute(go)?.until, NOW + 5 * DAY)
    assert.equal(store.activeRoute({ executor: "pi" as const, providerID: "opencode-go", id: "muse-spark-1.3-contributor" }), null)
    // A hintless rate limit keeps the 1-hour default and stays per model.
    const codex = { executor: "codex" as const, model: "gpt-6.2-sol" }
    await store.record(codex, "429 too many requests")
    assert.equal(store.activeRoute(codex)?.until, NOW + DEFAULT_EXHAUSTION_MS)
    assert.equal(store.activeRoute({ executor: "codex" as const, model: "gpt-6-luna" }), null)
  } finally { rmSync(dir, { recursive: true, force: true }) }
})

test("structured OpenRouter limit sources classify into free-pool, route, transient and account pools", async () => {
  const dir = mkdtempSync(join(tmpdir(), "exhaustion-or-"))
  try {
    const or = { executor: "pi" as const, providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214" }
    const orOther = { executor: "pi" as const, providerID: "openrouter", id: "some/other-model" }
    const go = { executor: "pi" as const, providerID: "opencode-go", id: "deepseek-v4.1-flash" }
    const store = new ExhaustionStore(dir, () => NOW)
    const daily = JSON.stringify({ error: { message: "free daily limit", metadata: { limit_source: "openrouter_free_tier_daily" } } })
    assert.equal(limitSource(daily), "openrouter_free_tier_daily")
    await store.record(or, daily)
    assert.equal(store.active(freePoolKey(or)!)?.until, NOW + DAY)
    assert.ok(store.activeRoute(or))
    assert.ok(store.activeRoute(orOther))
    assert.equal(store.activeRoute(go), null)
    assert.equal(store.active(accountKey(or)), null)

    const dir2 = mkdtempSync(join(tmpdir(), "exhaustion-or2-"))
    try {
      const store2 = new ExhaustionStore(dir2, () => NOW)
      await store2.record(or, "HTTP 429\nRetry-After: 120\n" + JSON.stringify({ metadata: { limit_source: "openrouter_free_tier_per_minute" } }))
      assert.equal(store2.active(freePoolKey(or)!)?.until, NOW + 120_000)
      const upstream = JSON.stringify({ metadata: { limit_source: "upstream_provider_shared_pool" } })
      await store2.record(orOther, upstream)
      assert.equal(store2.active(routeKey(orOther))?.until, NOW + DEFAULT_EXHAUSTION_MS)
      const inflight = JSON.stringify({ error: { message: "insufficient credits right now", metadata: { limit_source: "openrouter_in_flight_budget" } } })
      const orThird = { executor: "pi" as const, providerID: "openrouter", id: "third/model" }
      await store2.record(orThird, inflight)
      assert.equal(store2.active(routeKey(orThird))?.until, NOW + TRANSIENT_EXHAUSTION_MS)
      assert.equal(store2.active(accountKey(orThird)), null)
      const keyLimit = JSON.stringify({ metadata: { limit_source: "openrouter_key_limit" } })
      const orFourth = { executor: "pi" as const, providerID: "openrouter", id: "fourth/model" }
      await store2.record(orFourth, keyLimit)
      assert.equal(store2.active(accountKey(orFourth))?.until, NOW + ACCOUNT_EXHAUSTION_MS)
    } finally { rmSync(dir2, { recursive: true, force: true }) }
  } finally { rmSync(dir, { recursive: true, force: true }) }
})

test("Retry-After HTTP dates and X-RateLimit-Reset epochs become absolute deadlines", async () => {
  const date = new Date(NOW + 90_000).toUTCString()
  assert.equal(retryAfterMs(`Retry-After: ${date}`, NOW), 90_000)
  assert.equal(retryAfterMs("Retry-After: 30", NOW), 30_000)
  assert.equal(rateLimitResetUntil(`x-ratelimit-reset: ${NOW + 42_000}`), NOW + 42_000)
  const dir = mkdtempSync(join(tmpdir(), "exhaustion-or3-"))
  try {
    const store = new ExhaustionStore(dir, () => NOW)
    const route = { executor: "pi" as const, providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214" }
    await store.record(route, `429\nRetry-After: ${date}`)
    assert.equal(store.active(routeKey(route))?.until, NOW + 90_000)
  } finally { rmSync(dir, { recursive: true, force: true }) }
})

test("half-open probe leases admit one prober, expire safely, and release for the next", async () => {
  const dir = mkdtempSync(join(tmpdir(), "exhaustion-probe-"))
  try {
    let now = NOW
    const store = new ExhaustionStore(dir, () => now)
    const route = { executor: "pi" as const, providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214" }
    await store.record(route, "429 resets in 1h")
    assert.equal(store.expiredEntry(route), null)
    now = NOW + 3_600_000 + 1
    assert.ok(store.expiredEntry(route))
    assert.equal(await store.acquireProbe(accountKey(route)), true)
    assert.equal(await store.acquireProbe(accountKey(route)), false)
    await store.releaseProbe(accountKey(route))
    assert.equal(await store.acquireProbe(accountKey(route)), true)
    now += 120_001
    assert.equal(await store.acquireProbe(accountKey(route)), true)
  } finally { rmSync(dir, { recursive: true, force: true }) }
})

test("a lock whose holder has not published a pid yet is waited on, then reclaimed after the grace window", async () => {
  const dir = mkdtempSync(join(tmpdir(), "exhaustion-pubrace-"))
  try {
    const lock = join(dir, "exhaustion.lock")
    mkdirSync(lock)
    const store = new ExhaustionStore(dir)
    const started = Date.now()
    await store.record({ executor: "codex", model: "gpt-6.2-sol" }, "429 quota, resets in 1h")
    assert.ok(Date.now() - started >= 200)
    assert.ok(store.active(routeKey({ executor: "codex", model: "gpt-6.2-sol" })))
  } finally { rmSync(dir, { recursive: true, force: true }) }
})

test("concurrent records from many processes' worth of callers keep one consistent store", async () => {
  const dir = mkdtempSync(join(tmpdir(), "exhaustion-conc-"))
  try {
    const store = new ExhaustionStore(dir, () => NOW)
    await Promise.all(Array.from({ length: 12 }, (_, index) =>
      store.record({ executor: "codex", model: "model-" + index }, "429 resets in 1h")))
    assert.equal(store.activeRoutes().length, 12)
  } finally { rmSync(dir, { recursive: true, force: true }) }
})

test("a malformed or unknown-version exhaustion store fails loudly", () => {
  const dir = mkdtempSync(join(tmpdir(), "exhaustion-bad-"))
  try {
    const store = new ExhaustionStore(dir)
    writeFileSync(join(dir, "exhaustion.json"), JSON.stringify({ schema_version: 2, routes: {} }))
    assert.throws(() => store.active(routeKey({ executor: "codex", model: "gpt-6.2-sol" })), /Invalid provider exhaustion store/)
    writeFileSync(join(dir, "exhaustion.json"), "{not json")
    assert.throws(() => store.active(routeKey({ executor: "codex", model: "gpt-6.2-sol" })))
  } finally { rmSync(dir, { recursive: true, force: true }) }
})
