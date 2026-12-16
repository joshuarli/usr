# FX live qualification and production budgets (2026-12-16)

**Verdict for live pilot USR-87: failed.** The Go probe succeeded and the first two FX ACP jobs
(scout and focused fix) completed with independently verified results. The third FX job (`multi`)
and its one allowed same-session continuation both failed at the provider stream boundary with FX
`ConflictingIdentity`, so a live multi-file FX worker is not established. The pilot consumed its
six-new-job bound (three FX + three provider-diagnostic Pi CLI jobs) plus the one allowed
continuation; no extra live calls were made.

**Verdict for production budgets USR-91: implemented and covered by offline tests.** Production
defaults now match Pi's four-hour worker deadline class with a finite step safety bound, and remain
admitted per-job values rather than pilot constants.

## Run identity

| Field | Value |
| --- | --- |
| Date | 2026-12-16 (America/Los_Angeles) |
| usr base revision | `df7471fb3d12a0661d09ea4c839652514ce4aeae` |
| Live run working tree | base plus the `live-pilot.mjs` harness repairs below; budget edits landed after the live run |
| Branch | `lane/usr-fx-live-qualification` |
| FX version / tag | `0.0.20` / `v0.0.20` |
| FX source revision | `1da8221cafc4df7893d5afd78ede6b93f1413837` (checked out under `.work/tmp/fx-src`, `git rev-parse HEAD` matches pin) |
| FX asset digest (`darwin-arm64`) | archive `fx-macos-aarch64.tar.gz` sha256 `b0a2a869349ddbbefd6d1002e2a80f14ee89ab9e9d4c310a400fbd6a23260b65`; binary sha256 `76a259490ded4102280618a0b710cfc16224197c29ca22c68afc24f070a8201c` (verified with `shasum -a 256` on the installed binary) |
| Runtime triple | host `darwin-arm64` (`aarch64-apple-darwin`); Node `v26.14.0`; npm `11.21.3`; FX shell `/bin/sh` |
| Live run root | `.work/tmp/fx-live/run-o4gJBh`; report `.work/tmp/fx-live.json` |

### Pre-live harness findings

Two attempts failed before any job was admitted (zero provider spend):

1. The worker shell exported `USR_NATIVE_PARENT=opencode`; the bridge correctly refused with
   `OpenCode sessions cannot use pi-subagent-bridge; use native subagents`. The spike was rerun
   with `env -u USR_NATIVE_PARENT`.
2. `experiment/fx/live-pilot.mjs` still passed the retired `makeHybridBridge` positional arguments
   and read the retired `fallback`/`command` root-plan shape, while `ROOT_PLANS` is now
   `codex-last`. Both calls were repaired in `live-pilot.mjs` to match `makeHybridBridge(api,
   codex, resolvePolicy, fx)` and `{ kind: 'fx-fallback', fx, codex, pi }`.

## OpenCode Go 1-token probe

Direct POST to `https://opencode.ai/inference/go/openai/v1/chat/completions` using the machine's
existing `opencode auth export` OAuth access token, model `deepseek-v4.1-flash`, `max_tokens: 1`,
fresh `x-opencode-session` UUID:

- Result: HTTP `200` in `1224 ms` (no 429, no `GoUsageLimitError`, no quota error).
- Usage: `prompt_tokens: 31`, `completion_tokens: 1` (`reasoning_tokens: 1`), `total_tokens: 32`,
  `cached_tokens: 0`, `billing_source: "go"`, `finish_reason: "length"`.

The profile's own preflight probe also reported `probe_result: "ok"` (no second manual probe was
needed beyond the profile's existing startup probe).

## Per-job live results

Selections/pins admitted for FX scout and worker: provider `opencode-go`, model
`deepseek-v4.1-flash`, effort `high`, runtime `0.0.20`. Every FX session log records
`prefs.provider.name=opencode-go`, `prefs.model=deepseek-v4.1-flash`,
`prefs.effort=high`; the ACP supervisor verifies `session/new` `configOptions` provider/model/effort
equal the admitted pins before prompting (any mismatch stops as `pin_mismatch`), and no
`pin_mismatch` occurred. Pi CLI diagnostic jobs ran `--model opencode-go/deepseek-v4.1-flash:high`.
All FX job records persisted `wallMs=900000`, `maxSteps=20` (bounded pilot overrides).

| Job | Backend / task | Result and independent verification | Wall | Tokens (reported) | Stop reason / compaction |
| --- | --- | --- | --- | --- | --- |
| 1 | FX `scout` | `succeeded`; `fx-scout` worktree clean (`git status --porcelain` empty); answer cites `python/ledger.py:7` debit branch adding instead of subtracting; parent `scoutFindingOk` check passed | `14741 ms` report elapsed (native usage `wall_ms: 14079`) | in `10647`, out `924`, reasoning `482`, cache read `6528`, cost unreported | `end_turn`; compaction none: 3 model steps, every `context_compaction` decision `no_op`, all `model_call` entries `purpose=turn` |
| 2 | FX `fix` | `succeeded`; `git diff` shows only `python/ledger.py` changing debit branch to `balance -= entry["amount"]`; reran `python3 -m unittest discover -s python -p 'test_*.py' -t python` in `fx-fix` -> exit 0, 3 tests OK; `python/test_ledger.py` unchanged (`git diff HEAD -- python/test_ledger.py` empty); parent check passed | `35268 ms` report elapsed (native usage `wall_ms: 34825`) | in `76378`, out `2720`, reasoning `969`, cache read `67712`, cost unreported | `end_turn`; compaction none: 13 model steps, every `context_compaction` decision `no_op`, all `model_call` entries `purpose=turn` |
| 3 | FX `multi` | `failed`; `fx-multi` worktree clean, no files edited, acceptance tests still at baseline and parent check failed. Receipt `reason=protocol`, `stop_reason=null`; stderr `ACP prompt failed: {"code":-32603,"message":"ConflictingIdentity"}`. FX log: step 1 `stream_error ... err=ConflictingIdentity ... recovery=stop retry=false`, partial assistant bytes 137. Not quota/auth | `2519 ms` report elapsed | not reported: receipt `usage: null`; 2 failed `model_call` rows (original + continuation in same session log) have null token counts | stop `protocol` / `stopReason=null`; FX stream reducer `ConflictingIdentity`; compaction none (step 1 `no_op`) |
| 3c | FX continuation (same session `x1rJcC5fXYIi`) | `attempted=true`, owner receipt `accepted`, `nativeSession=true`, `identity_retained=true`; `failed` again with same `ConflictingIdentity` at step 1; worktree still clean; parent check failed | not recorded by harness; ~1.5 s derived from owner admission `21:13:40.056Z` to last ACP log line `21:13:41.583Z` (event span 1236 ms) | not reported: receipt `usage: null`, failed `model_call` rows null | stop `protocol` / `stopReason=null`; `ConflictingIdentity`; compaction none (`no_op`) |
| D1 | Pi CLI diagnostic `scout` | `succeeded`, exit 0; `inc-scout` clean; parent check passed | `48100 ms` | not reported by this runner | exit 0; provider-diagnostic only, not a matched route comparison |
| D2 | Pi CLI diagnostic `fix` | `succeeded`, exit 0; `inc-fix` diff only `python/ledger.py`; reran Python suite exit 0; parent check passed | `9820 ms` | not reported by this runner | exit 0; provider-diagnostic only |
| D3 | Pi CLI diagnostic `multi` | process exited 0 and tests ran green (Node check passed, Python suite 3 tests OK), but parent rename check failed: `ts/ledger.mjs` renamed to `settledBalance`, not the required `settled_balance`; acceptance rejected | `35594 ms` | not reported by this runner | exit 0; provider-diagnostic only |

Provider failover: none (`provider_failover: []`); every FX job stayed on backend `fx`. Quota errors:
none. No `provider_block` was classified. `verdict: failed` follows from the failed `multi` task with
no quota/auth block, not from quota exhaustion.

The Pi CLI rows are explicitly marked `comparison_class: "provider-diagnostic"` by the runner
(`pi-cli exercises the provider route without bridge scope, lease or owner controls; it is
provider-diagnostic evidence, not a route-equivalent comparison`). They are not a matched Pi/FX
comparison and no Pi-vs-FX quality or performance claim is made here.

Cancellation was not exercised live: the pilot harness has no cancellation scenario, and adding a
job would exceed the bounded six-new-job plus one-continuation spend. Same-session resume was
exercised once through the mandatory continuation (accepted, exact native session retained,
resumed on the same session). Deterministic cancellation/resume behavior remains covered by
`npm run test:fx`.

## Compaction and auxiliary-call usage finding

No job triggered compaction or an auxiliary model call in the live run:

- Every FX ACP log line for `context_compaction` is `decision=no_op`; no compaction block or
  `/compact` turn appears.
- Every session-log `model_call` has `purpose=turn` (scout 3, fix 13, multi/continuation 2 failed
  attempts), with no `purpose=compaction`, `title`, `auxiliary`, or cache-warming calls.
  `settings.json` disables `cache_warming` and `session_titles`.
- Scout and fix reported ACP usage equals the exact per-step sum of session-log turn `model_call`
  `input_tokens`/`output_tokens`. Native receipts report
  `{inputTokens, outputTokens, cacheReadTokens, reasoningTokens}`; the bridge's normalized
  `usage` record dropped `cache_read_tokens` to `null` because `usage-record.ts` lacks the
  `cacheReadTokens` key (native value is preserved). No cost field was reported.

Compaction helper-call verdict: **not included in reported automatic-turn usage by the pinned
source, and not live-verified because no compaction ran.** In the pinned FX source
(`1da8221c...`), automatic compaction constructs `CompactorCaller` in
`src/core/agent/runtime/orchestrator.zig` without `usage_total`, so compaction requests are
recorded as `model_call` rows with `purpose=compaction` but are not added to `agent.turn_usage`
that ACP `session/prompt` returns. Manual `/compact` is different: `src/acp/prompt.zig` tracks
`compact_usage` and adds it to `usage_total` and reports it separately. A live compaction run is
still required to confirm behavioral accounting end to end; do not cite this pilot as compaction
usage proof.

## Production budget change (USR-91)

`tools/pi-subagent-bridge/src/fx.ts`:

| Setting | Before | After |
| --- | --- | --- |
| Wall default | `900000` ms (15 min) | `FX_DEFAULT_WALL_MS = PI_RUN_DEADLINE_MS = 14_400_000` ms (4 h) |
| Wall hard ceiling | `900000` ms | `FX_MAX_WALL_MS = PI_RUN_DEADLINE_MS = 14_400_000` ms |
| Step default | `FX_PILOT_MAX_STEPS = 20` | `FX_DEFAULT_MAX_STEPS = 1000` |
| Step hard ceiling | none separate | `FX_MAX_STEPS = 2000` |
| Adapter options | `wallMs?` | `wallMs?`, `maxSteps?` |
| Per-job override | none beyond `deadlineAt` | `FxLaunch.budget?: { wallMs?, maxSteps? }`, bounded by the ceilings, with `deadlineAt` still capping children |
| Admitted telemetry | `wallMs`/`maxSteps` persisted per job | effective `wallMs`/`maxSteps` persisted in `.job.json`, exposed through `run_deadline_ms`/`run_step_limit`, and applied to FX `settings.json`, `FX_MAX_AGENT_STEPS`, and CLI `--config max_agent_steps=` |

Rationale: Pi workers get a four-hour deadline and no model-step cap. FX needs an explicit
`max_agent_steps`, so 1000 steps approximates a four-hour worker at ~14 s per step while the
four-hour wall remains the primary bound; 2000 is a hard safety ceiling for fast-loop runs. Each
admission still records its effective values, so pilot runs can explicitly override them:
`live-pilot.mjs` now passes `wallMs: 900000, maxSteps: 20` to keep this bounded pilot at the
experiment bounds, and `bridge-pilot.mjs` asserts the production default step budget. Resume keeps
the saved `maxSteps` in the resume token and still refuses a changed saved configuration or a
conflicting step-budget override.

No changes were made to `policy.ts`, `tier-policy.ts`, generated projections, or `fx-settings.json`.

### Verification

- `env -u USR_NATIVE_PARENT TMPDIR="$PWD/.work/tmp" npm --prefix tools/pi-subagent-bridge run test:fx` -> exit 0, 42/42 tests passed.
- `TMPDIR="$PWD/.work/tmp" npm --prefix tools/pi-subagent-bridge run typecheck` -> exit 0.
- New/updated tests prove production defaults, adapter overrides, per-job `budget` and `deadlineAt`
  overrides, persisted settings/env/CLI values, resume preservation/refusal, and rejection above
  `FX_MAX_WALL_MS`/`FX_MAX_STEPS`.

## Remaining gaps

- **Live multi-file FX task is not proven.** FX `multi` and its continuation failed on FX stream
  `ConflictingIdentity` while parsing the OpenCode Go completion stream; the bounded pilot budget
  is exhausted, so retrying needs a fresh bounded authorization and (if it is an FX parser/provider
  compatibility issue) a root-cause fix.
- **Compaction and auxiliary usage accounting is not live-qualified.** No compaction or auxiliary
  call ran; source inspection indicates automatic compaction calls are excluded from automatic-turn
  reported usage. A dedicated compaction/usage run is still required, and the normalized
  `cacheReadTokens` mapping gap remains.
- **Cancellation live exercise not performed** (harness has no in-bound scenario); deterministic
  coverage exists in `test:fx`.
- **Matched Pi/FX comparison and concurrency/startup/RSS benchmark are later lanes** and are not
  claimed here; the Pi CLI rows above are provider-diagnostic only.
- **Long-run qualification under the production budget** (USR-91 recommendation) has not been run;
  the live pilot stayed at 900000 ms / 20 steps, and production activation is not claimed.
