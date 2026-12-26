# FX live qualification and production budgets (2026-12-16)

Measurement scripts named here that are not in the tree were deleted on 2026-12-24, after their results were recorded. Read one with `git show e8b34b45:PATH`.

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

`tools/subagent-bridge/src/fx.ts`:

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

- `env -u USR_NATIVE_PARENT TMPDIR="$PWD/.work/tmp" npm --prefix tools/subagent-bridge run test:fx` -> exit 0, 42/42 tests passed.
- `TMPDIR="$PWD/.work/tmp" npm --prefix tools/subagent-bridge run typecheck` -> exit 0.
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

## Addendum: ConflictingIdentity root cause and bounded follow-up (2026-12-16)

This addendum records the follow-up on the `multi` failure and compaction accounting. FX remains
`0.0.20` (`1da8221c...`, binary sha256 `76a25949...`). No policy, tier-policy, generated projection or
`fx-settings.json` files were changed.

### Hypothesis table

| Hypothesis | Verdict | Evidence |
| --- | --- | --- |
| Delegation child pins | Ruled out | Live jobs used `makeFxAdapter` without `delegation`; no `children.json`, no child MCP server, and `settings.permission.subagent=deny`. The failure occurred at step 1 before any tool call. |
| MCP children server identity | Ruled out | `mcp_servers` is empty without a child config, and `ConflictingIdentity` is not emitted anywhere in the bridge or MCP host; pinned FX emits it only from gateway stream reducers. |
| Workspace/settings identity | Ruled out | Scout, fix and multi used the same adapter settings and `workspaces` map; scout and fix succeeded and `session/new` configOptions matched admitted pins (no `pin_mismatch`). |
| Provider/model configOptions vs `--provider`/`--model` args | Ruled out | Supervisor verifies `provider`, `model`, `effort` configOptions before prompting; original jobs matched and the deterministic wrong-pin fixture reports `pin_mismatch`, not `ConflictingIdentity`. |
| Resume token identity | Ruled out | The original `multi` turn failed without a resume token; the accepted continuation retained the exact native session and failed at the same step-1 SSE reducer error; deterministic `session/resume` tests pass. |
| Upstream FX 0.0.20 provider SSE identity conflict | Confirmed | `src/gateway/chat_completions_protocol.zig`: `accept_identity` (response id/model, lines 862-869), `accept_tool_id` (line 878), duplicate tool index in one delta (line 903), and decreasing/conflicting usage (line 971) return `error.ConflictingIdentity`. Pinned binary repro below reproduces the exact ACP `{"code":-32603,"message":"ConflictingIdentity"}`. Original logs show `stream_error err=ConflictingIdentity`, `saw_content=true`, `saw_tool_start=false`, `partial_assistant_bytes=137` (turn) and `213` (continuation); the original SSE chunks were not captured, so the specific field among id/model/usage is unrecoverable. Live retry SSE captures were clean (one id/model per response, unique tool-call indices, one monotonic usage trailer per response). |

### Deterministic reproduction against pinned FX 0.0.20

Added `tools/subagent-bridge/experiment/fx/stream-conflict-repro.mjs` (loopback fixture provider,
no live calls). Command:

```sh
node tools/subagent-bridge/experiment/fx/stream-conflict-repro.mjs /Users/josh/usr/.work/tmp/fx20/fx
```

Exit `0`; the pinned binary (`76a25949...`) reported `ConflictingIdentity` for each conflict case
(`exit_code: 1`, `partial: true` for content-phase conflicts):

- `changed-response-model` (chunk 2 changes `model`): CLI `error=ConflictingIdentity`; ACP
  `session/prompt` error `{"code":-32603,"message":"ConflictingIdentity"}`, `stopReason=null`.
- `changed-response-id` (chunk 2 changes `id`): CLI `error=ConflictingIdentity`, partial text.
- `changed-tool-call-id`, `duplicate-tool-call-index`, `decreased-usage-count`: CLI
  `error=ConflictingIdentity`.
- `clean-stream` control: exit `0`, final output present.

### Safe bridge classification (contract change)

`src/fx-acp-supervisor.ts` now records `stream_error` and classifies an ACP `-32603` prompt error
whose message is `ConflictingIdentity` as receipt reason `stream_error` (receipt schema 2 gains
`stream_error: string | null`). `src/fx.ts` returns the named failed state
`FX provider stream error: ConflictingIdentity` instead of generic `protocol: ... (stop reason null)`.
The run terminates as a verified failed receipt; it does not hang or become `unknown_or_interrupted`.

Regression test: `an ACP provider stream ConflictingIdentity surfaces as a named failed run`
(`tools/subagent-bridge/test/fx.test.ts`). Before the change the targeted command exited `1` with
actual error `protocol: FX ACP run ended without completing (stop reason null)`; after the change it
exits `0` and asserts `state=failed`, error contains `FX provider stream error: ConflictingIdentity`,
receipt `reason=stream_error`, `stream_error=ConflictingIdentity`, and `termination=verified`.

### Bounded live follow-up

Added `tools/subagent-bridge/experiment/fx/live-followup.mjs` (single-job modes with a recording
HTTP forwarder for the multi retry; exported helper functions from `live-pilot.mjs`). Two live FX
jobs were used, both on the included OpenCode Go allowance; no Extra Usage purchases and no Pi CLI
diagnostic jobs. A continuation was not needed and was not run.

1. **Multi retry** — command:

   ```sh
   env -u USR_NATIVE_PARENT TMPDIR="$PWD/.work/tmp" node \
     tools/subagent-bridge/experiment/fx/live-followup.mjs \
     /Users/josh/usr/.work/tmp/fx20/fx multi
   ```

   Exit `0` for the harness; report `.work/tmp/fx-followup-multi-Hq5CV6/report.json`. The FX run made
   4 provider requests (`200`, recorded at `.work/tmp/fx-followup-multi-Hq5CV6/proxy-captures.json`),
   ended with receipt `reason=end_turn`, `stop_reason=end_turn`, `termination=verified`, session
   `sLs4siHa0817`, and native usage `inputTokens=25193, outputTokens=2981, cacheReadTokens=18944,
   reasoningTokens=684` (`wall_ms=26475`; normalized `cache_read_tokens` remains `null` per the
   existing usage-record mapping gap). No `ConflictingIdentity` occurred. Bridge state was `incomplete`
   with `acceptance_claim=not_met` because the model's edits failed the task checks (it renamed TS to
   camelCase `settledBalance` instead of `settled_balance`, and the fixture's Python debit bug was
   still present); this is a task-quality result, not a provider-stream failure.

2. **Automatic compaction and usage accounting** — command:

   ```sh
   env -u USR_NATIVE_PARENT TMPDIR="$PWD/.work/tmp" node \
     tools/subagent-bridge/experiment/fx/live-followup.mjs \
     /Users/josh/usr/.work/tmp/fx20/fx compaction
   ```

   Exit `0` for the harness; report `.work/tmp/fx-followup-compaction-r2wblX/report.json`. One FX ACP
   session (`Zw6uOGPtwbw4`) ran with provider/model/effort `opencode-go` / `deepseek-v4.1-flash` /
   `high`, `auto_compact_percent=10`, metadata `context_window=20000`, `max_output_tokens=4096`.
   Automatic compaction committed 5 times (`origin=automatic`); the turn stopped with
   `stopReason=max_tokens` after 11 model calls (6 `purpose=turn`, 5 `purpose=compaction`).
   ACP-reported usage was `inputTokens=24998, outputTokens=6391, cacheReadTokens=14336,
   reasoningTokens=5990`. Per-step session-log `model_call` rows reconcile exactly:
   `purpose=turn` six calls sum `input_tokens=24998`, `output_tokens=6391` (matches ACP usage);
   `purpose=compaction` five calls sum `input_tokens=30287`, `output_tokens=5579` (excluded);
   all calls sum `input_tokens=55285`, `output_tokens=11970`. Compaction trace lines report
   `cache_read_tokens` sum `20224` > ACP `cacheReadTokens=14336`, so cache-read compaction usage is
   also excluded. Verdict: **automatic compaction usage is not included in ACP `session/prompt`
   reported automatic-turn usage**, confirming the pinned-source finding; manual `/compact` is
   separate and its usage is added to `usage_total` in `src/acp/prompt.zig` (not exercised live).

### Verification

- `env -u USR_NATIVE_PARENT TMPDIR="$PWD/.work/tmp" node --test --test-name-pattern='ConflictingIdentity' tools/subagent-bridge/test/fx.test.ts` -> before fix exit `1`, after fix exit `0`.
- `env -u USR_NATIVE_PARENT TMPDIR="$PWD/.work/tmp" npm --prefix tools/subagent-bridge run test:fx` -> exit `0`, 43/43 tests passed.
- `TMPDIR="$PWD/.work/tmp" npm --prefix tools/subagent-bridge run typecheck` -> exit `0`.
- Live budget used: 2 of 3 allowed FX jobs (multi retry, compaction); continuation not run.

### Acceptance

- ConflictingIdentity root-caused: **Y** — upstream FX 0.0.20 `chat_completions_protocol` reducer rejects conflicting provider SSE identity; bridge classification now names it `stream_error` / `FX provider stream error: ConflictingIdentity`. The original failed stream's specific conflicting field was not captured and cannot be reconstructed.
- Compaction verdict obtained: **Y** — 5 live automatic compactions ran; ACP-reported usage matches turn-only rows and excludes compaction helper usage.

### Inclusive accounting and upstream compaction defect (2026-12-16)

**Upstream defect (documented only; no upstream issue filed).** FX `0.0.20`
(`1da8221cafc4df7893d5afd78ede6b93f1413837`) omits automatic-compaction inference
usage from the ACP `session/prompt` result. In
`src/core/agent/runtime/orchestrator.zig`, automatic compaction constructs
`CompactorCaller` without `usage_total`, so `src/core/agent/runtime/text_completion.zig`
records each compaction request as a session-log `model_call` row with
`purpose=compaction`, and the row's `input_tokens`/`output_tokens` are excluded from
`agent.turn_usage`. `src/acp/prompt.zig` reports `agent.turn_usage` from
`session/prompt`; manual `/compact` is a separate path that tracks `compact_usage`
and adds it to `usage_total`.

**Reproduction pointers.** `tools/subagent-bridge/experiment/fx/live-followup.mjs`
mode `compaction` (pinned FX binary `/Users/josh/usr/.work/tmp/fx20/fx`; report
`.work/tmp/fx-followup-compaction-r2wblX/report.json`; session `Zw6uOGPtwbw4`,
`auto_compact_percent=10`, `context_window=20000`, `max_output_tokens=4096`).
ACP reported `inputTokens=24998`, `outputTokens=6391`, `cacheReadTokens=14336`,
`reasoningTokens=5990` for 6 `purpose=turn` rows; 5 `purpose=compaction` rows held
`input_tokens=30287`, `output_tokens=5579`, giving inclusive totals
`input_tokens=55285`, `output_tokens=11970` (54.8% of input omitted from ACP usage).
Compaction trace lines also report cache-read tokens beyond the ACP
`cacheReadTokens=14336`.

**Bridge-side accounting fix.** `src/fx-acp-supervisor.ts` records the FX session
`log.jsonl` byte offset before prompting and, when writing the schema-2 receipt,
sums the appended `model_call` rows. It carries additive receipt fields
`inclusive_usage` (ACP turn usage plus every non-`turn` row, never double-counting
`turn` rows) and `usage_source` (`acp+events` or `events` when event rows are
available; `receipt` fallback otherwise). `src/fx.ts` passes the inclusive usage
to normalization while keeping the raw ACP value visible under
`native.acp_usage` and marking `native.usage_source`; the CLI transport has no
event stream and falls back to the receipt `usage` marked `usage_source=receipt`.
`src/usage-record.ts` now maps FX's `cacheReadTokens` and `cacheWriteTokens` keys
alongside the snake-case CLI and event keys.

**Verification.** New tests use the recorded compaction-heavy input/output totals
with cache counts on the fixture rows (compaction rows add
`cache_read_tokens=20224`, giving inclusive `cache_read_tokens=34560`,
`cache_write_tokens=320`, `reasoning_tokens=6400`), a turn-only fixture (no
double-counting), and a CLI receipt-fallback fixture. Before the fix the new
compaction/usage tests failed (ACP usage reported `24998/6391` and normalized
`cache_read_tokens=null`; `usage_source` absent); after:
`env -u USR_NATIVE_PARENT TMPDIR="$PWD/.work/tmp" npm --prefix
tools/subagent-bridge run test:fx` -> exit `0`, 46/46 tests passed;
`TMPDIR="$PWD/.work/tmp" npm --prefix tools/subagent-bridge run typecheck` ->
exit `0`.

## Addendum: fork accounting landed; supervisor discriminates (2026-12-16)

FX fork F2 (`laputa-systems/fx @52cc33ae9`) now reports inclusive usage natively:
its ACP `session/prompt` usage includes compaction and auxiliary `model_call`
rows with provider attribution, and the fork's live proof records ACP usage
equal to the session-log row totals (`114595` input / `12668` output including
9 compactions). usr still pins upstream FX `0.0.20`
(`tools/sync/build.pin.json`, `experiment/fx/pin.json`) until the F4 adoption,
so the supervisor must account correctly for both binaries.

**Discriminator.** `src/fx-acp-supervisor.ts` sums the appended session-log
`model_call` rows two ways: all rows and `purpose=turn` rows only. Equality
against ACP usage is exact-integer on available `inputTokens` and
`outputTokens` (both must be present on both sides):

1. ACP equals turn-only rows -> upstream shape; add auxiliary (compaction and
   other non-turn) rows as before, `usage_source: "acp+events"`.
2. Else ACP equals all rows -> fork shape; use ACP usage as-is,
   `usage_source: "receipt"`, so compaction/auxiliary rows are not counted
   twice.
3. ACP missing with rows present -> sum all rows, `usage_source: "events"`
   (unchanged).
4. No usable rows or values -> receipt fallback (unchanged). Any ambiguous or
   mismatched shape falls back to the current `acp+events` summation, never
   silently undercounting, with its source recorded.

`UsageTotals` `TOKEN_KEYS` cover snake_case and camelCase cache read/write and
reasoning fields on both turn and compaction rows; `src/usage-record.ts`
already maps FX's `cacheReadTokens`/`cacheWriteTokens` aliases, so whichever
source wins preserves those fields in normalized `UsageRecord.tokens`. No FX
pin or policy projection changed.

**Regression evidence.** `test/fx.test.ts` gains a fork-shaped compaction
fixture (same turn + compaction rows, ACP usage already inclusive), an
events-only fixture, and keeps the upstream compaction-heavy, turn-only and
CLI receipt-fallback tests. On the fork fixture the previous `acp+events`
logic double-counted auxiliary rows, summing to inclusive
`inputTokens=85572, outputTokens=17549, cacheReadTokens=54784,
cacheWriteTokens=384, reasoningTokens=6810`; the discriminating supervisor
reports ACP usage exactly: `inputTokens=55285, outputTokens=11970,
cacheReadTokens=34560, cacheWriteTokens=320, reasoningTokens=6400` with
`usage_source=receipt` and all five normalized token fields populated. Running
the new fork test against the old supervisor exits `1` at
`usage_source` (`acp+events` vs `receipt`); against the new supervisor:
`env -u USR_NATIVE_PARENT TMPDIR="$PWD/.work/tmp" npm --prefix
tools/subagent-bridge run test:fx` -> exit `0`, 51/51 tests passed;
`TMPDIR="$PWD/.work/tmp" npm --prefix tools/subagent-bridge run typecheck`
-> exit `0`; `env -u USR_NATIVE_PARENT TMPDIR="$PWD/.work/tmp" node --test
tools/subagent-bridge/test/usage-record.test.ts` -> exit `0`, 5/5 passed.

## Addendum: repeated multi-file pass (2026-12-17)

This pass closes USR-220's remaining acceptance: five bounded multi-file jobs
and one same-session continuation on the fork release binary carried into usr
by `release-5c344d9a264d415147260e62868f3bed5cb5f0e3`. Binary
`/Users/josh/.local/bin/fx` sha256
`088d22ce3fd2491be7087876bdfc80cc41654a188a6e38b1f5562ad873b12d90`; working
tree base `53bef089` (`backlog-2026-12-17`) plus the `--direct` runner change
below. Provider/model/effort stayed `opencode-go` / `deepseek-v4.1-flash` /
`high`; the job budget stayed bounded at 900000 ms wall and 20 model steps.
`harnesses.json` temporarily set `fx-worker: true` for the experimental
direct bridge and was restored to the committed `false` after the run.

Command per job (first job added `--continuation`; later jobs ran without it):

```sh
TMPDIR="$PWD/.work/tmp" node tools/subagent-bridge/experiment/fx/live-followup.mjs \
  /Users/josh/.local/bin/fx multi --direct
```

`live-followup.mjs` gained `--direct` because the fork fleet profile admits
only the exact approved OpenCode Go base URL and rejects the recording loopback
proxy with `FleetEndpointNotApproved`; direct runs use
`https://opencode.ai/inference/go/openai/v1` and therefore do not record SSE
bodies. No `stream_error` occurred in this pass, so no recurrence capture was
triggered; capturing a recurrence through a proxy remains unavailable under the
current fleet profile.

| Job | State | ACCEPTANCE line | Parent checks | Wall ms | Input/output tokens | Failure |
| --- | --- | --- | --- | ---: | --- | --- |
| 1 | succeeded | met | pass | 120016 | 137685 / 6760 | none |
| 2 | succeeded | met | fail | 127497 | 140775 / 7927 | ts lacks `settled_balance` |
| 3 | incomplete | not_met | fail | 75795 | 46792 / 6372 | ts lacks `settled_balance` |
| 4 | incomplete | not_met | fail | 69886 | 23181 / 7149 | ts lacks `settled_balance` |
| 5 | incomplete | not_met | fail | 54523 | 60210 / 5336 | Python `test_balance` failed |

Protocol-clean rate: **5/5** (no ACP protocol failure, no `stream_error`, no
`ConflictingIdentity`). Parent acceptance rate: **1/5**. Every job modified the
five fixture files; no job failed at the provider stream boundary.

Same-session continuation (job 1): attempted, accepted, native session identity
retained, resumed state `succeeded`, parent checks passed, `identity_retained:
true`. It consumed the planned single continuation; no extra live jobs or
continuations were run.

Conclusion: provider-stream protocol reliability is established on the pinned
fork binary (5/5 protocol-clean), while multi-file task acceptance remains low
(1/5 parent-accepted; the common failure is a wrong TS rename plus one Python
assertion failure). FX production promotion is not approved by this evidence.

## Addendum: matched FX and Pi pass at the production step budget (2026-12-18)

The 2026-12-17 pass capped FX at 20 model steps, while production FX jobs get
`FX_DEFAULT_MAX_STEPS` (1000). This pass reruns the same multi-file task with
the production budget and runs Pi on the same task, route and pin, so the two
runtimes can be compared. FX used the same pinned fork binary as the 2026-12-17
pass. Both runtimes used `opencode-go` / `deepseek-v4.1-flash` / `high` with a
900000 ms wall budget.

`live-followup.mjs` gained two options. `--production-budget` sets FX
`max_steps` to `FX_DEFAULT_MAX_STEPS`, and the report records the budget. The
`multi-pi` mode runs the same task through `makeHybridBridge` restricted to the
Pi worker pin and the same parent checks.

```sh
TMPDIR="$PWD/.work/tmp" node tools/subagent-bridge/experiment/fx/live-followup.mjs \
  /Users/josh/.local/bin/fx multi --direct --production-budget   # FX; job 1 adds --continuation
TMPDIR="$PWD/.work/tmp" node tools/subagent-bridge/experiment/fx/live-followup.mjs \
  /Users/josh/.local/bin/fx multi-pi                              # Pi
```

| Runtime | Job | State | Parent checks | Wall ms | Input / output tokens | Failure |
| --- | --- | --- | --- | ---: | --- | --- |
| FX | 1 | succeeded | pass | 187658 | 357504 / 15092 | none; continuation accepted, identity retained |
| FX | 2 | succeeded | pass | 216126 | 241352 / 14048 | none |
| FX | 3 | incomplete | fail | 30104 | 37337 / 3521 | shell denied; no check ran; ts lacks `settled_balance` |
| FX | 4 | incomplete | fail | 36663 | 47475 / 4544 | shell denied; no check ran; Python `test_balance` |
| FX | 5 | interrupted by the operator | n/a | n/a | n/a | not counted |
| Pi | 1–5 | succeeded | fail | 74270–89648 | 11329–13753 uncached + 69376–94592 cache read / 4788–5665 | ts lacks `settled_balance` (all five) |

FX token counts are inclusive of cache reads. Pi reports uncached input and
cache reads separately.

Findings:

- **Pi fails the exact-name oracle as well.** All five Pi jobs passed the
  Python, Node and Cargo checks, claimed `ACCEPTANCE: met`, and renamed the TS
  export to camelCase `settledBalance`. `renameEvidenceOk` requires the literal
  `settled_balance`. FX jobs 3 and 4 made the same camelCase choice. The
  2026-12-17 TS failures therefore come from following the instruction
  literally, shared by both runtimes on this pin, and not from an FX defect.
  Parent acceptance on this task: FX 2/4 counted, Pi 0/5.
- **FX writers get a narrower shell than Pi writers.** Pi writer tiers get
  unrestricted `bash` (`WRITER_TOOLS` in `tier-policy.ts`). FX writers get only
  `FX_WORKER_ALLOWED_COMMANDS`: `python3`, `node`, `cargo` and read-only
  `git`. FX jobs 3 and 4 stopped with `STOPPED_ON: unavailable proof` after
  shell invocations outside that list were denied, and ran no check. Every FX
  job reported `git add` and `git commit` as `policy_denied`, so no FX writer
  can meet the lane contract's commit-and-push handoff. A matched comparison
  needs the same tool permissions on both runtimes, so this asymmetry must be
  resolved first.
- **Receipts for the denied jobs were not kept.** Which commands were denied in
  jobs 3 and 4 can only be read from the final answers (for example
  `python -m unittest` rather than `python3`). The runner never deleted the
  records. It wrote them under the `.work/tmp` of the worktree it ran in, and
  they are absent from the primary checkout, so they most likely went when that
  worktree was retired.

Conclusion: at the production budget, FX completed the task whenever its shell
permitted the checks, at roughly 2.5 times Pi's wall time and tokens. Both
runtimes miss the literal cross-language spelling. FX promotion stays an owner
decision. It waits on FX/Pi permission parity and the matched trials in the
roadmap.

## Addendum: writer permission parity (2026-12-18)

This change removes the permission difference found above. It was checked offline
on macOS ARM64 with the pinned binary and a loopback provider. No live job ran,
so the acceptance rates above are unchanged and still reflect the narrower FX
shell.

The pinned binary was given the same 15 shell commands under each candidate
setting:

| Writer shell setting | Compound, piped, redirected or double-quoted commands | `git add` / push | `--no-verify` deny rule |
| --- | --- | --- | --- |
| previous allowlist | denied | denied | n/a |
| `allow` | denied, including `git commit -m "..."` | allowed | n/a |
| `allow` plus a deny rule | denied | allowed | honored |
| `full-access` plus a deny rule | allowed | allowed | ignored |

No static setting gives Pi's permissions and keeps deny rules. FX writers now use
`ask`, and the ACP supervisor answers each shell request with the `shell-rule.js`
guard Pi bridge children load. Scouts keep `deny`.

FX checks `interact` and `stop` on a running command under a separate `terminal`
permission. With only `shell` and `bash` set, the catch-all `deny` refused both, so
a writer could not follow a command that outlived its first wait. `terminal` now
has the same setting as `shell`, and the shell rule also checks typed input.

`npm run spike:fx -- --local-acp` now includes a writer that runs its check and
commits in one compound command, pushes the lane to a bare remote, and has one
command rejected by the shell rule without ending the run. Another writer polls a
long command to completion, types into a second one and stops it. The hostile read-only
scout still gets no edit, shell, subagent or toolbox access.

The live runners now write their records to the primary checkout's `.work/tmp`,
and `report.json` lists every failed or denied FX tool call with its input.

Bridge writers on both runtimes also run under `git-execution-guard.js`, which
rejects `--no-verify` and keeps Git from opening an editor. FX gets the editor
settings through its environment. The ACP pilot covers both.
