import test from 'node:test'
import assert from 'node:assert/strict'
import { analyzeUsage, normalizeFxRows, normalizePiRows, recomputeLiveReport } from './cache-live.mjs'

function usage({ prompt, cached, output, reasoning, allowance, list }) {
  return {
    prompt_tokens: prompt,
    cached_tokens: cached,
    completion_tokens: output,
    reasoning_tokens: reasoning,
    raw: {
      prompt_tokens: prompt,
      completion_tokens: output,
      prompt_tokens_details: { cached_tokens: cached },
      completion_tokens_details: { reasoning_tokens: reasoning },
      opencode: {
        billing_source: 'go',
        allowance,
        list_cost: list,
        tokens: {
          input: prompt - cached,
          output,
          reasoning,
          cache_read: cached,
          cache_write_5m: 0,
          cache_write_1h: 0,
        },
      },
    },
  }
}

test('FX normalization overlays provider cache fields and cross-checks FX log totals', () => {
  const rows = normalizeFxRows([
    { seq: 1, purpose: 'turn', input_tokens: 1000, output_tokens: 20, cache_read_tokens: null, cache_write_tokens: null, reasoning_tokens: null },
    { seq: 2, purpose: 'turn', input_tokens: 1100, output_tokens: 10, cache_read_tokens: null, cache_write_tokens: null, reasoning_tokens: null },
  ], [
    usage({ prompt: 1000, cached: 400, output: 20, reasoning: 5, allowance: 0.001, list: 0.002 }),
    usage({ prompt: 1100, cached: 1000, output: 10, reasoning: 2, allowance: 0.0005, list: 0.001 }),
  ])
  assert.deepEqual(rows.map(row => row.prompt_total), [1000, 1100])
  assert.deepEqual(rows.map(row => row.cache_read_tokens), [400, 1000])
  assert.deepEqual(rows.map(row => row.uncached_input), [600, 100])
  assert.deepEqual(rows.map(row => row.cache_hit_rate), [0.4, 0.909091])
  assert.deepEqual(rows.map(row => row.session_log_cache_read_tokens), [null, null])
  assert.deepEqual(rows.map(row => row.provider_matches_session_log), [true, true])
  const analysis = analyzeUsage(rows, 'fx-main')
  assert.equal(analysis.totals.uncached_input, 700)
  assert.equal(analysis.totals.cache_read, 1400)
  assert.equal(analysis.totals.allowance_cost, 0.0015)
  assert.equal(analysis.totals.provider_matched_calls, 2)
})

test('FX normalization flags any provider and FX session log mismatch', () => {
  const [row] = normalizeFxRows([
    { seq: 1, purpose: 'turn', input_tokens: 1000, output_tokens: 20 },
  ], [
    usage({ prompt: 999, cached: 400, output: 20, reasoning: 5, allowance: 0.001, list: 0.002 }),
  ])
  assert.equal(row.provider_matches_session_log, false)
})

test('Pi normalization preserves uncached input and matches provider prompt totals', () => {
  const rows = normalizePiRows([
    { kind: 'turn', input_tokens: 200, output_tokens: 30, cache_read_tokens: 800, cache_write_tokens: 0, reasoning_tokens: 10 },
    { kind: 'compaction', input_tokens: 50, output_tokens: 40, cache_read_tokens: 0, cache_write_tokens: 0, reasoning_tokens: 0 },
  ], [
    usage({ prompt: 1000, cached: 800, output: 30, reasoning: 10, allowance: 0.002, list: 0.004 }),
    usage({ prompt: 50, cached: 0, output: 40, reasoning: 0, allowance: 0.001, list: 0.002 }),
  ])
  assert.deepEqual(rows.map(row => row.prompt_total), [1000, 50])
  assert.deepEqual(rows.map(row => row.uncached_input), [200, 50])
  assert.deepEqual(rows.map(row => row.cache_hit_rate), [0.8, 0])
  assert.deepEqual(rows.map(row => row.provider_matches_session_log), [true, true])
  const analysis = analyzeUsage(rows, 'pi-main')
  assert.equal(analysis.totals.turn_calls, 1)
  assert.equal(analysis.totals.compaction_calls, 1)
  assert.equal(analysis.totals.allowance_cost, 0.003)
})

test('steady-state min and median aggregate every qualifying turn', () => {
  const rows = [0, 0, 0, 0.98, 0.96].map((rate, index) => ({
    purpose: 'turn',
    prompt_total: 1000,
    cache_read_tokens: rate * 1000,
    uncached_input: 1000 - rate * 1000,
    output_tokens: 1,
    reasoning_tokens: 0,
    cache_write_tokens: 0,
    cache_hit_rate: rate,
    allowance_cost: 0,
    list_cost: 0,
    provider_present: true,
    provider_matches_session_log: true,
  }))
  const analysis = analyzeUsage(rows, 'fixture')
  assert.equal(analysis.steady_turns.length, 2)
  assert.equal(analysis.steady_min_hit_rate, 0.96)
  assert.equal(analysis.steady_median_hit_rate, 0.97)
  assert.equal(analysis.steady_all_at_least_99pct, false)
})

test('live report recomputation is idempotent and reuses raw provider SSE usage', () => {
  const fxMainRows = [
    { seq: 1, purpose: 'turn', input_tokens: 1000, output_tokens: 20, cache_read_tokens: null, cache_write_tokens: null, reasoning_tokens: null },
    { seq: 2, purpose: 'turn', input_tokens: 1100, output_tokens: 10, cache_read_tokens: null, cache_write_tokens: null, reasoning_tokens: null },
    { seq: 3, purpose: 'turn', input_tokens: 1200, output_tokens: 10, cache_read_tokens: null, cache_write_tokens: null, reasoning_tokens: null },
    { seq: 4, purpose: 'turn', input_tokens: 1300, output_tokens: 10, cache_read_tokens: null, cache_write_tokens: null, reasoning_tokens: null },
  ]
  const fxMainUsages = [
    usage({ prompt: 1000, cached: 0, output: 20, reasoning: 5, allowance: 0.001, list: 0.002 }),
    usage({ prompt: 1100, cached: 800, output: 10, reasoning: 2, allowance: 0.0005, list: 0.001 }),
    usage({ prompt: 1200, cached: 1100, output: 10, reasoning: 2, allowance: 0.0004, list: 0.0009 }),
    usage({ prompt: 1300, cached: 1200, output: 10, reasoning: 2, allowance: 0.0003, list: 0.0008 }),
  ]
  const piMainRows = [
    { kind: 'turn', input_tokens: 100, output_tokens: 10, cache_read_tokens: 0, cache_write_tokens: 0, reasoning_tokens: 0 },
    { kind: 'compaction', input_tokens: 50, output_tokens: 20, cache_read_tokens: 0, cache_write_tokens: 0, reasoning_tokens: 0 },
    { kind: 'turn', input_tokens: 200, output_tokens: 10, cache_read_tokens: 0, cache_write_tokens: 0, reasoning_tokens: 0 },
  ]
  const piMainUsages = [
    usage({ prompt: 100, cached: 0, output: 10, reasoning: 0, allowance: 0.0002, list: 0.0004 }),
    usage({ prompt: 50, cached: 0, output: 20, reasoning: 0, allowance: 0.0001, list: 0.0002 }),
    usage({ prompt: 200, cached: 0, output: 10, reasoning: 0, allowance: 0.0002, list: 0.0004 }),
  ]
  const report = {
    run_root: '/tmp/fixture',
    stopped_by_quota: false,
    quota_stop: null,
    phases: {
      'fx-main': {
        exit_code: 0,
        acceptance_passed: true,
        session_id: 'fx-session',
        helper_invocations: 1,
        proxy: { headers: ['fx-header'], distinct_headers: ['fx-header'], prefix_hashes: ['p1'], prefix_stable: true, usage_from_sse: fxMainUsages },
        raw_model_calls: fxMainRows,
      },
      'fx-resume': { skipped: true, reason: 'fixture' },
      'pi-main': {
        exit_code: 0,
        acceptance_passed: true,
        session_id: 'pi-session',
        proxy: { headers: ['pi-header', 'pi-compact', 'pi-header'], distinct_headers: ['pi-header', 'pi-compact'], prefix_hashes: ['p1', 'p2', 'p1'], prefix_stable: false, usage_from_sse: piMainUsages },
        raw_usage_rows: piMainRows,
      },
      'pi-resume': { skipped: true, reason: 'fixture' },
    },
    proxy_records: new Array(7).fill({}),
  }
  const first = recomputeLiveReport(report)
  const snapshot = JSON.stringify({
    comparison: first.comparison,
    spend: first.spend,
    notes: first.analysis_notes,
    rows: first.phases['fx-main'].raw_model_calls,
  })
  const second = recomputeLiveReport(first)
  assert.equal(JSON.stringify({
    comparison: second.comparison,
    spend: second.spend,
    notes: second.analysis_notes,
    rows: second.phases['fx-main'].raw_model_calls,
  }), snapshot)
  assert.equal(second.comparison.steady_state.fx.all_at_least_99pct, false)
  assert.equal(second.comparison.steady_state.fx.turns.length, 1)
  assert.equal(second.comparison.steady_state.fx.turns[0].cache_hit_rate, 0.923077)
  assert.equal(second.comparison.steady_state.fx.min, 0.923077)
  assert.equal(second.comparison.compaction.fx_reached, false)
  assert.equal(second.comparison.compaction.pi_reached, true)
  assert.equal(second.spend.allowance_cost, 0.0027)
  assert.equal(second.analysis_notes.provider_crosscheck.fx_unmatched.length, 0)
  assert.equal(second.analysis_notes.provider_crosscheck.pi_unmatched.length, 0)
})
