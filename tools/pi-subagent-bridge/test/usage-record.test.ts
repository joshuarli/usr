import test from "node:test"
import assert from "node:assert/strict"
import { usageRecord } from "../src/usage-record.ts"

const START = "2026-01-01T00:00:00.000Z"
const END = "2026-01-01T00:00:01.250Z"

test("normalizes reported Pi tokens and cost while preserving the native value", () => {
  const native = { cost_reported_usd: 0.25, tokens: { input: 3, output: 4, cacheRead: 5 } }
  const usage = usageRecord(native, START, END)
  assert.equal(usage.wall_ms, 1250)
  assert.deepEqual(usage.tokens, {
    input_tokens: 3, output_tokens: 4, reasoning_tokens: null,
    cache_read_tokens: 5, cache_write_tokens: null, total_tokens: null,
  })
  assert.deepEqual(usage.cost, { usd: 0.25, kind: "reported" })
  assert.equal(usage.provenance, "reported")
  assert.equal(usage.native, native)
})

test("normalizes Command Code and Codex token aliases in either envelope", () => {
  const command = usageRecord({ usage: { input_tokens: 10, output_tokens: 2,
    cache_read_input_tokens: 7, total_cost_usd: 0.1 } }, START, END)
  assert.equal(command.tokens?.input_tokens, 10)
  assert.equal(command.tokens?.output_tokens, 2)
  assert.equal(command.tokens?.cache_read_tokens, 7)
  assert.deepEqual(command.cost, { usd: 0.1, kind: "reported" })
  const codex = usageRecord({ input_tokens: 5, cached_input_tokens: 2,
    reasoning_output_tokens: 1, total_tokens: 8 }, START, END)
  assert.equal(codex.tokens?.reasoning_tokens, 1)
  assert.equal(codex.tokens?.total_tokens, 8)
  assert.equal(codex.cost, null)
  assert.equal(codex.provenance, "reported")
})

test("keeps missing, negative, non-finite and malformed values unknown", () => {
  const usage = usageRecord({ input_tokens: -1, output_tokens: "4", cache_read: Number.NaN }, null, END)
  assert.equal(usage.wall_ms, null)
  assert.equal(usage.tokens, null)
  assert.equal(usage.cost, null)
  assert.equal(usage.provenance, "unknown")
  assert.equal(usage.native !== null, true)
  const empty = usageRecord(null, START, END)
  assert.deepEqual(empty, { wall_ms: 1250, tokens: null, cost: null, provenance: "unknown", native: null })
})

test("distinguishes estimated and mixed cost evidence", () => {
  const estimated = usageRecord({ cost_estimated_usd: 0.2 }, START, END)
  assert.deepEqual(estimated.cost, { usd: 0.2, kind: "estimated" })
  assert.equal(estimated.provenance, "estimated")
  const mixed = usageRecord({ tokens: { input: 1 }, cost_estimated_usd: 0.2 }, START, END)
  assert.equal(mixed.provenance, "mixed")
  const preference = usageRecord({ cost_reported_usd: 0.3, cost_estimated_usd: 0.2 }, START, END)
  assert.deepEqual(preference.cost, { usd: 0.3, kind: "reported" })
})

test("normalizes FX ACP and CLI cache and reasoning keys", () => {
  const acp = usageRecord({ inputTokens: 24998, outputTokens: 6391, cacheReadTokens: 14336,
    cacheWriteTokens: 256, reasoningTokens: 5990 }, START, END)
  assert.deepEqual(acp.tokens, {
    input_tokens: 24998, output_tokens: 6391, reasoning_tokens: 5990,
    cache_read_tokens: 14336, cache_write_tokens: 256, total_tokens: null,
  })
  const cli = usageRecord({ input_tokens: 10, output_tokens: 4, cache_read_tokens: 7,
    cache_write_tokens: 2 }, START, END)
  assert.equal(cli.tokens?.cache_read_tokens, 7)
  assert.equal(cli.tokens?.cache_write_tokens, 2)
})
