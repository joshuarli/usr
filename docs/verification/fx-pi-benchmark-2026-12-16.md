# FX vs Pi matched harness benchmark (2026-12-16)

Measurement scripts named here that are not in the tree were deleted on 2026-12-24, after their results were recorded. Read one with `git show e8b34b45:PATH`.

**Scope.** Harness-overhead, token-efficiency, tool/session-growth and recovery comparison of pinned FX
`0.0.20` against pinned Pi `1.10.0` using identical OpenCode Go `deepseek-v4.1-flash` inference at
`high` effort for live tasks, and deterministic loopback fixtures for local measurements. Measurements
in this file are labelled **measured** (run in this lane), **recorded** (existing evidence cited
without re-spending live quota), or **unmeasured**. No production routing, policy or source files were
changed; benchmark scripts were added under `tools/subagent-bridge/experiment/fx/` only.

**Bottom line.** FX wins harness overhead decisively: **7.7–15.4× faster time-to-first-event** and
**~33× lower aggregate RSS** at 1–16 workers, with a ~51× smaller steady physical footprint
(`phys_footprint`), and completes cancel cleanup faster. Token efficiency and task completion are
**not** a clear win for FX: across three matched task shapes, the recorded FX usage used **8.6% more
prompt tokens** (`112,218` vs `103,348`) but **14.2% fewer uncached input tokens** (`19,034` vs
`22,196`) and a higher cache-read ratio (`83.0%` vs `78.5%`); output/reasoning was close
(`6,625/2,135` vs `6,460/1,944`), and both harnesses passed **2/3** parent acceptance checks (both
failed the multi-file rename because TS used `settledBalance` instead of `settled_balance`). FX also
has a provider-exhaustion classification risk in the local fixture: direct FX treats a 429
`GoUsageLimitError` body as `rate_limited` with `retry_after_s=60` and retries, while Pi surfaces
the error immediately (but exits 0 in JSON mode with `stopReason: "error"`). **Recommendation:** keep
Pi as the default production worker for now on completion/provider-error grounds, and qualify FX as
the preferred runtime for high-concurrency or memory-constrained worker pools after provider
exhaustion classification and multi-file acceptance quality are resolved; do not choose FX on token
efficiency alone from this evidence.

## Environment and pins

| Field | Value |
| --- | --- |
| Date | 2026-12-16 (America/Los_Angeles) |
| Host OS / kernel | macOS 27.2.1 (build 26B131), Darwin 27.2.0 arm64 (`aarch64-apple-darwin`) |
| Host CPU / memory | Apple M5 Max, 18 logical CPUs, 48 GiB RAM (`51539607552` bytes) |
| usr base revision | `b4756d6f2e41cfd417be57bb1e307f9ba5ddd459` |
| Worktree / branch | `/Users/josh/usr/.work/wt/usr-fx-bench` on `lane/usr-fx-benchmark` |
| Node / npm | `v26.14.0` / `11.21.3` |
| FX version / pin | `0.0.20`, tag `v0.0.20`, source revision `1da8221cafc4df7893d5afd78ede6b93f1413837` |
| FX binary | `.work/tmp/fx-spike/darwin-arm64/installed-home/.local/bin/fx`, `7,988,976` bytes, sha256 `76a259490ded4102280618a0b710cfc16224197c29ca22c68afc24f070a8201c` (matches `pin.json`) |
| Pi version / pin | `1.10.0`, runtime pin `tools/pi/runtime.pin.json` profile `headless-usr`, builder revision `2a98530672f62dce22fba093691b20906749c395`, archive sha256 `1b7f252307c88468488cff7a4e3addaf769cbda25d6b1ef2ad6ed9cd2e320ba0` |
| Pi executable | `/Users/josh/.local/bin/pi` (wrapper around bundled runtime; explicit `pi-subagents` and `pi-devin-local` extensions remain loaded) |
| Live provider / model / effort | OpenCode Go `https://opencode.ai/inference/go/openai/v1`, `deepseek-v4.1-flash`, `high` |
| Perf gate | Startup run: `perf-gate-ready` before `0`, after `75` (host became busy during/after the run); workload run: after `0` |

## Methodology

### Files added (benchmark scripts only)

- `tools/subagent-bridge/experiment/fx/bench-lib.mjs` — loopback OpenAI Chat Completions fixture
  server (SSE with usage), private FX (`FX_HOME`) and Pi (`--agent-dir`) fixture setup, process-tree
  `ps`/`footprint` sampling and `runWorker` timing/line capture.
- `tools/subagent-bridge/experiment/fx/bench-startup.mjs` — cold startup latency and aggregate
  RSS at concurrency 1/4/8/16.
- `tools/subagent-bridge/experiment/fx/bench-workload.mjs` — identical repeated 3-tool scripted
  workload for tool duration, event bytes and persisted session bytes.
- `tools/subagent-bridge/experiment/fx/bench-recovery.mjs` — deterministic cancellation,
  SIGKILL/process-death and 429 provider-exhaustion scenarios.
- `tools/subagent-bridge/experiment/fx/live-pi-tokens.mjs` — bounded new live Pi jobs with JSON
  event usage accounting on the same pilot task shapes.

### Deterministic loopback fixture (metrics 1 and 3)

Both harnesses used a loopback-only OpenAI Chat Completions SSE server with a fixture model
(`fixture-model`, effort `high`) returning scripted text or tool calls plus synthetic usage.

- FX command shape: `fx ask --stream-events --provider fixture --model fixture-model --effort high
  --config max_agent_steps=20 -- <prompt>` with a private `FX_HOME` settings file pointing at the
  loopback `base_url`, `auth: none`, private `HOME` and `PATH=/usr/bin:/bin`.
- Pi command shape: `/Users/josh/.local/bin/pi --print --mode json --provider fixture --model
  fixture-model --thinking high --agent-dir <private> --session-dir <private> --no-extensions
  --no-skills --no-prompt-templates --no-mcp --no-context-files --approve -- <prompt>` with a private
  `models.json` defining the loopback `openai-completions` provider and minimal settings
  (`cacheWarming: off`, `retry.enabled: false`, compaction enabled). The wrapper's explicit
  `pi-subagents`/`pi-devin-local` extensions still load; that is the installed Pi harness.
- No live inference or account call occurs in metrics 1, 3 or 4. FX uses the direct CLI binary (not
  the shared bridge admission path) and Pi uses the CLI harness (not the SDK bridge worker path);
  this measures the harness processes themselves.

### Metric 1 measurement details and limits

- **Timing (3 interleaved rounds per harness/concurrency, 1/4/8/16 workers):** each worker is a
  fresh process with its own private profile/agent dir and private git-independent working
  directory. `time-to-first-event` is spawn-to-first-stdout-byte; `time-to-first-provider-request`
  is spawn-to-loopback request receipt; `total` is spawn-to-exit including the immediate fixture
  response. No `ps` sampling runs during timing batches. Per-worker samples are pooled per
  concurrency (`workers` = 3 rounds × concurrency).
- **RSS (3 rounds per harness/concurrency):** the fixture holds each provider response until all
  workers have reached the provider request plus 250 ms settle. A 20 ms sampler runs macOS
  `ps -axo pid=,ppid=,rss=` over each root's process tree and sums `rss` across all concurrent
  workers; `sampled_peak_aggregate_ps_mib` is the maximum simultaneous sum. Once settled,
  `/usr/bin/footprint -p <pid>` is sampled for every tree process and `phys_footprint` /
  `phys_footprint_peak` are summed. Then responses are released and clean exit is asserted.
- **Limits:** `ps` sampling can miss sub-20 ms peaks; `footprint_peak` is a per-process lifetime peak
  and its sum is an upper bound rather than a simultaneous aggregate; filesystem caches are warm
  while processes are cold (private config); the loopback server shares the driver's Node event
  loop; the host load gate was busy after the startup run, so absolute timings are load-sensitive
  while interleaved ratios and RSS are load-independent. The Pi wrapper loads explicit extensions;
  Node baseline memory dominates Pi RSS.

### Metric 2 measurement details and normalization

- **Recorded FX evidence:** `docs/verification/fx-live-qualification-2026-12-16.md` — pilot jobs 1
  (`scout`), 2 (`fix`), 3 (`multi` failed `ConflictingIdentity`, usage null), 3c continuation (same
  failure, usage null), addendum `multi` retry (`sLs4siHa0817`) and compaction job (`Zw6uOGPtwbw4`).
  No FX live calls were re-run.
- **New live jobs (3 of 4 allowed):** Pi CLI `pi -p --mode json --model
  opencode-go/deepseek-v4.1-flash:high --thinking high` on the same `TASKS`/`provisionRepo`
  fixture worktrees from `experiment/fx/live-pilot.mjs`, with an isolated private Pi agent dir
  (copied `auth.json` and `models-store.json`, minimal settings with `cacheWarming: off`), ambient
  skills/templates/context/MCP suppressed, `--no-session`, `PI_OFFLINE=1`, `CARGO_NET_OFFLINE=true`.
  Token fields come from each `message_end` assistant `usage`; task verification uses the existing
  `TASKS[].verify` parent checks unchanged. Jobs ran sequentially; the loop stops on first quota
  error. No quota error occurred. New jobs used 3 of the 4 permitted jobs; no Extra Usage purchases.
- **Token normalization:** FX `inputTokens` includes cached prompt tokens (`cacheReadTokens` is a
  subset), so FX `uncached_input = inputTokens − cacheReadTokens` and `prompt_total = inputTokens`.
  Pi reports `usage.input` as uncached input and `usage.cacheRead` separately
  (`totalTokens = input + output + cacheRead + cacheWrite` observed), so Pi
  `uncached_input = input`, `prompt_total = input + cacheRead + cacheWrite`. `cache_read_ratio =
  cache_read / prompt_total`. Output and reasoning are reported separately; reasoning is not added
  to output in aggregates (Pi documents reasoning is included in output; FX receipts report both
  fields and are shown separately here).
- **Limits:** one live sample per harness/task (FX `multi` uses the recorded retry; original FX
  `multi` had no usage), recorded FX jobs and new Pi jobs ran at different times; FX recorded used
  ACP bridge supervisor with private home, Pi new jobs used CLI with isolated agent dir and wrapper
  extensions; provider cost fields were present in Pi events but not used as an efficiency metric.

### Metric 3 measurement details

`bench-workload.mjs` scripts identical cycles of `read file → write fixed file → python3 check.py`
(FX tools `read_file`/`write_file`/`shell`; Pi tools `read`/`write`/`bash`) followed by a final text
turn. `cycles=0` is 1 turn, `cycles=1` is 4 turns, `cycles=2` is 7 turns; 3 interleaved rounds per
harness. Event bytes are stdout JSONL bytes (`--stream-events` for FX, `--mode json` for Pi);
incremental per-turn bytes are `(bytes seven-turn − bytes one-turn) / 6`. Persisted session bytes
are FX `sessions/v2/<id>/*` files vs Pi session `*.jsonl`. FX internal tool durations are session
log `tool_running → tool_call` timestamp deltas (1 ms resolution) plus result
`command_result.duration_ms` for shell; Pi internal durations are `tool_execution_end.durationMs`.
Event-span is stdout line arrival delta and is coarse where pipe chunks coalesce. Direct Python
baseline ran `/usr/bin/python3 check.py` 12 times in the same fixture.

### Metric 4 measurement details

All scenarios are deterministic local loopback scenarios; no live call was made. Signals were sent
to the process group (`SIGTERM` for cancellation; root process only for `SIGKILL` process-death
scenarios) with 20 ms polling barriers. "Graceful exit" allows 2 seconds after `SIGTERM` before
`SIGKILL` escalation. Provider exhaustion uses HTTP 429 with body
`{"type":"GoUsageLimitError","message":"usage limit reached (monthly, resets in 14d)"}` and header
`retry-after: 60`; direct FX is allowed a 6 s observation budget and Pi a 15 s budget.

## 1. Cold startup latency and aggregate RSS

**Command (measured, exit 0):**

```sh
cd /Users/josh/usr/.work/wt/usr-fx-bench
TMPDIR="$PWD/.work/tmp" node tools/subagent-bridge/experiment/fx/bench-startup.mjs \
  --rounds 3 --concurrency 1,4,8,16
```

Report: `.work/tmp/fx-bench/fx-bench-startup.json`. All workers exited cleanly (`all_ok: true`,
`all_workers_exited_clean: true`). `perf-gate-ready`: before `0`, after `75` (host busy during/after
the startup run; times below are interleaved across harnesses).

### Startup latency (measured, ms; median of 3×concurrency workers, range across workers)

| Workers | Harness | First stdout event | First provider request | Total to exit |
| ---: | --- | --- | --- | --- |
| 1 | FX | 49.33 (46.05–80.49) | 52.97 (50.25–85.05) | 54.14 (52.14–88.62) |
| 1 | Pi | 760.05 (639.72–766.80) | 796.66 (679.10–802.63) | 1232.96 (1081.47–1238.24) |
| 4 | FX | 62.35 (56.85–72.62) | 65.98 (61.47–75.77) | 67.50 (62.94–76.89) |
| 4 | Pi | 764.14 (732.79–857.92) | 803.96 (769.94–900.37) | 1562.23 (1522.49–1651.66) |
| 8 | FX | 110.24 (93.52–144.62) | 114.19 (98.41–148.86) | 115.68 (100.46–150.33) |
| 8 | Pi | 1050.70 (975.83–1122.56) | 1099.16 (1020.22–1176.88) | 2280.15 (2208.37–2495.93) |
| 16 | FX | 203.81 (153.08–227.26) | 209.21 (159.84–231.34) | 211.16 (162.48–233.00) |
| 16 | Pi | 1568.81 (1370.05–1841.80) | 1636.85 (1419.96–1901.60) | 4185.69 (3911.95–4341.74) |

Pi/FX ratio of medians: first event **15.4×, 12.3×, 9.5×, 7.7×** at 1/4/8/16; provider request
**15.0×, 12.2×, 9.6×, 7.8×**; total to exit **22.8×, 23.1×, 19.7×, 19.8×**.

### Aggregate RSS at concurrency (measured, MiB; median over 3 rounds)

| Workers | FX ps peak (range) | Pi ps peak (range) | FX footprint current | Pi footprint current | FX footprint peak sum | Pi footprint peak sum |
| ---: | --- | --- | ---: | ---: | ---: | ---: |
| 1 | 7.03 (7.02–7.11) | 228.69 (225.38–245.31) | 3.53 | 181.00 | 3.53 | 181.00 |
| 4 | 28.33 (28.25–28.36) | 935.94 (910.48–940.92) | 14.39 | 747.00 | 14.39 | 748.00 |
| 8 | 56.75 (56.75–56.89) | 1854.36 (1823.91–1874.28) | 28.91 | 1475.00 | 28.94 | 1476.00 |
| 16 | 113.81 (113.75–113.94) | 3755.81 (3723.34–3765.69) | 58.03 | 2970.00 | 58.12 | 2971.00 |

Ratios of aggregate ps peak: FX is **32.5×, 33.0×, 32.7×, 33.0×** smaller than Pi. Per-worker
median ps peak is roughly **7.0–7.1 MiB (FX)** versus **229–235 MiB (Pi)**; `phys_footprint` is
**3.53–3.63 MiB (FX)** versus **181–187 MiB (Pi)** per worker. `footprint` (~steady physical
footprint) is intentionally smaller than `ps` RSS; both are reported. Method limits above apply;
the aggregate scaling is near-linear for both harnesses through 16 workers.

## 2. Token efficiency and per-task success

**New live command (measured, exit 0, 3 jobs, no quota error):**

```sh
cd /Users/josh/usr/.work/wt/usr-fx-bench
env -u USR_NATIVE_PARENT TMPDIR="$PWD/.work/tmp" node \
  tools/subagent-bridge/experiment/fx/live-pi-tokens.mjs --tasks scout,fix,multi
```

Report: `.work/tmp/fx-bench/fx-bench-live-pi.json` (raw per-job stdout/stderr under the run root
named in that report). Preflight model line: `opencode-go deepseek-v4.1-flash 1M 384K yes yes`.
`jobs_run: 3`, `stopped_by_quota: false`.

### Per-task live results and token accounting

FX rows are **recorded** from `fx-live-qualification-2026-12-16.md`; Pi rows are **measured** new
jobs. `prompt total` is normalized FX `inputTokens` / Pi `input+cacheRead`; `uncached` is FX
`input−cacheRead` / Pi `input`. All figures are tokens; wall is ms.

| Task | Harness / source | Parent check | Wall ms | Model turns/messages | Prompt total | Uncached input | Cache read | Cache ratio | Output | Reasoning |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| scout | FX recorded (job 1) | pass | 14,741 | 3 steps | 10,647 | 4,119 | 6,528 | 61.31% | 924 | 482 |
| scout | Pi measured (new job 1) | pass | 50,060.3 | 9 messages | 59,726 | 10,958 | 48,768 | 81.65% | 4,142 | 1,506 |
| fix | FX recorded (job 2) | pass | 35,268 | 13 steps | 76,378 | 8,666 | 67,712 | 88.65% | 2,720 | 969 |
| fix | Pi measured (new job 2) | pass | 11,201.2 | 5 messages | 20,107 | 4,491 | 15,616 | 77.66% | 464 | 42 |
| multi | FX recorded retry (addendum) | fail (TS `settledBalance`) | 26,475 | 4 requests | 25,193 | 6,249 | 18,944 | 75.20% | 2,981 | 684 |
| multi | Pi measured (new job 3) | fail (TS `settledBalance`) | 23,846.7 | 5 messages | 23,515 | 6,747 | 16,768 | 71.31% | 1,854 | 396 |
| **Total** | **FX (3 rows)** | **2/3** | — | 20 steps | **112,218** | **19,034** | **93,184** | **83.04%** | **6,625** | **2,135** |
| **Total** | **Pi (3 new rows)** | **2/3** | — | 19 messages | **103,348** | **22,196** | **81,152** | **78.52%** | **6,460** | **1,944** |

FX original `multi` and its continuation failed at the provider stream with
`ConflictingIdentity` and reported `usage: null` (no tokens); the FX total above uses the follow-up
retry row. FX scout/fix usage matches native per-step sums per recorded qualification; Pi totals
are sums over all assistant `message_end` usage records (e.g. scout 9 records, fix 5, multi 5).
Pi scout made 38 tool calls, fix 5, multi 9; worktrees behaved as verified above (scout clean, fix
changed only `python/ledger.py` with tests green, multi all three language checks green but TS
renamed to `settledBalance` instead of `settled_balance`). FX recorded multi retry made 4 provider
requests and the same TS naming failure; its parent check failed.

**Comparison:** FX total prompt tokens are **+8.6%** (`112,218` vs `103,348`) while uncached input is
**−14.2%** (`19,034` vs `22,196`) because FX cache-read ratio is higher (`83.04%` vs `78.52%`,
cache read `+14.8%`). FX output is `+2.6%` and reported reasoning `+9.8%`. Per task the variance is
large (scout FX far cheaper due 3 vs 9 model messages; fix FX much more expensive due 13 vs 5
messages), so this 3-task sample shows no decisive token-efficiency winner; FX's advantage is in
uncached input/cache reuse, not total prompt volume.

### New live spend itemization (included Go allowance only; no Extra Usage)

| New job | Harness | Task | Prompt total | Uncached input | Cache read | Cache write | Output | Reasoning (reported) |
| ---: | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Pi CLI | scout | 59,726 | 10,958 | 48,768 | 0 | 4,142 | 1,506 |
| 2 | Pi CLI | fix | 20,107 | 4,491 | 15,616 | 0 | 464 | 42 |
| 3 | Pi CLI | multi | 23,515 | 6,747 | 16,768 | 0 | 1,854 | 396 |
| **Total** | | **3 jobs** | **103,348** | **22,196** | **81,152** | **0** | **6,460** | **1,944** |

Job count 3 of 4 allowed; total billable-style token fields `103,348` prompt + `6,460` output =
`109,808`; no quota error; one allowance job was deliberately left unused. FX live spend for the
recorded rows was prior-session evidence, not spent by this lane.

## 3. Tool-execution overhead and session growth

**Command (measured, exit 0):**

```sh
cd /Users/josh/usr/.work/wt/usr-fx-bench
TMPDIR="$PWD/.work/tmp" node tools/subagent-bridge/experiment/fx/bench-workload.mjs \
  --rounds 3 --cycles 0,1,2
```

Report: `.work/tmp/fx-bench/fx-bench-workload.json` (9 samples per harness, all `requests` matched
expected turns and all fixes verified; `gate_after: 0`).

| Metric (4-turn workload unless noted) | FX | Pi |
| --- | ---: | ---: |
| Total wall, median | 310.82 ms | 1,140.78 ms |
| Per-turn wall, median | 77.70 ms | 285.20 ms |
| Event lines, median | 8 | 50 |
| Stdout event bytes, median | 1,878 | 51,442 |
| Incremental event bytes/turn | 350.3 | 4,490.7 |
| Session bytes, median | 13,762 | 15,661 |
| Incremental session bytes/turn | 2,937.3 | 936.3 |
| Internal read tool, median | 2 ms | 1 ms |
| Internal write tool, median | 3 ms | 1 ms |
| Internal shell/check tool, median | 191 ms | 25 ms |
| Shell event-span, median | 254.53 ms | 25.38 ms |
| Shell overhead vs direct Python (27.23 ms baseline) | +163.77 ms | −2.23 ms |

Direct baseline `/usr/bin/python3 check.py`: median `27.23` ms, min `26.65`, max `34.97` over 12
samples. FX's shell tool carries roughly **+164 ms** fixed overhead over direct Python execution in
this fixture (FX internal shell durations cluster around ~191 ms; earlier probes showed ~199–
222 ms); Pi's `bash` tool matches direct execution (~25 ms). Read/write tools are ~1–3 ms in both.
FX stdout events are far more compact (~350 bytes/turn incremental vs Pi ~4.5 KB/turn because Pi
emits full message/tool events and repeated system/tool payloads); FX persists much more session
log per turn (~2.9 KB/turn vs Pi ~0.94 KB/turn, including FX recovery records, checksums and file
review entries), though Pi's 4-turn session includes a ~11.5 KB one-time system prompt. Limits:
fake provider latency is zero; timestamps are ms resolution; event-span echoes pipe chunking.

## 4. Recovery

**Command (measured, exit 0):**

```sh
cd /Users/josh/usr/.work/wt/usr-fx-bench
TMPDIR="$PWD/.work/tmp" node tools/subagent-bridge/experiment/fx/bench-recovery.mjs
```

Report: `.work/tmp/fx-bench/fx-bench-recovery.json`.

| Scenario | FX | Pi |
| --- | --- | --- |
| Cancel mid-tool (`SIGTERM` to group) | graceful within 2 s: **yes**, exit in **42.26 ms**, exit signal `SIGTERM`, tool alive after exit: **no**, partial write preserved: **yes**, late write: **no**, final result emitted: **no**, provider requests: 1 | graceful within 2 s: **yes**, exit in **406.79 ms**, exit code `143`, tool alive after exit: **no**, partial write preserved: **yes**, late write: **no**, final result emitted: **no**, provider requests: 1 |
| Process death during tool (`SIGKILL` root only) | tool alive after root kill: **no** (cleaned), extra provider turns: 0 | tool alive after root kill: **yes** (orphan tool survived; caller must clean process group/tree), extra provider turns: 0 |
| Process death mid-response + resume | killed `SIGKILL`; session persisted: **yes**; resume exit 0; proof emitted: **yes**; tool history present: **yes**; resumed messages 12; file content marker absent from resumed request | killed `SIGKILL`; session persisted: **yes**; resume exit 0; proof emitted: **yes**; tool history present: **yes**; resumed messages 5; file content marker present |
| Provider exhaustion (HTTP 429 `GoUsageLimitError`) | did **not** exit within 6 s budget; timed out (killed); provider requests 1; stderr `[notice] Rate limited · retrying in 30s (try 2)`; session log `failure: rate_limited`, `retry_after_s: 60`, no `failure: quota` | exited within budget in **1,099.16 ms**; process exit code **0**; provider requests 1; assistant `stopReason: error`, `errorMessage: 429: {"type":"GoUsageLimitError",...}`; quota text classified **yes** |

Recovery notes:

- Cancellation timing: FX exits promptly (~42 ms) and Pi handles termination cleanly in ~407 ms
  with exit code 143; both kill the blocking tool and preserve already-written files without
  accepting a false final result. This validates direct process behavior; existing deterministic
  `test:fx` and `spike:fx --local-protocol` cover the broader bridge/owner cancellation contract
  (recorded).
- Process-death during tool: Pi's direct CLI leaves its tool child alive when only the worker root
  is SIGKILLed, whereas FX's tool child was gone; the shared bridge's process-tree cancellation is
  separately tested and recorded. Both harnesses resume the exact saved session after a SIGKILL
  with prior tool history present; FX's resumed request has 12 messages including extra context
  records, Pi's has 5.
- Provider exhaustion: the direct FX CLI treats this fixture's 429 JSON as a retryable
  `rate_limited` failure (`retry_after_s: 60`) and backs off rather than failing fast; Pi surfaces
  the Go usage-limit error immediately in the assistant message but **exits 0** in JSON mode, so a
  caller must inspect `stopReason`/`errorMessage`. Recorded evidence for the shared usr bridge shows
  FX exhaustion detection via session-log `failure: quota` or a retry delay beyond the job bound and
  failover classification (`docs/verification/runtime-independence-fx.md`); this local fixture did
  not produce `failure: quota` from the body, so FX's provider-specific classification of raw
  `GoUsageLimitError` JSON remains a risk to verify against live provider error shapes. No source
  was changed here.

## 5. Long-task and compaction quality

**Recorded FX evidence** (`fx-live-qualification-2026-12-16.md` addendum compaction job,
`Zw6uOGPtwbw4`, measured live in the prior lane): one FX ACP session with
`auto_compact_percent=10`, `context_window=20000`, `max_output_tokens=4096`; automatic compaction
committed 5 times (`origin=automatic`), 11 model calls total (6 `purpose=turn`, 5
`purpose=compaction`), and the turn stopped with `stopReason=max_tokens`. ACP-reported turn usage was
`inputTokens=24998, outputTokens=6391, cacheReadTokens=14336, reasoningTokens=5990`, matching the 6
turn `model_call` rows exactly; the 5 compaction rows summed `input_tokens=30287,
output_tokens=5579` and were **excluded** from ACP automatic-turn usage (compaction trace
cache-read sum `20224` > ACP `14336`, also excluded). Source inspection in the recorded evidence
confirms automatic compaction constructs `CompactorCaller` without `usage_total`; manual `/compact`
is separate and was not exercised live. Task quality/completion for the compaction fixture is
**not established** — the turn hit `max_tokens` after 5 compactions, so this is not evidence that
FX compacts to a successful long-task answer.

**Pi compaction:** **unmeasured.** No Pi compaction run exists in recorded evidence, and no new
live job was spent on it (the 4-job budget was used for the matched token-efficiency jobs). Pi
binary/CLI docs indicate automatic compaction and cache-warming controls exist, but no measured
Pi-vs-FX long-task/compaction quality comparison is claimed.

## Unmeasured items and explicit limits

- Matched live inference under production bridge/owner route for Pi (new Pi rows are CLI provider
  jobs on isolated agent dir; recorded FX rows use the ACP bridge lane at a different time).
- Compaction quality/completion on both harnesses (FX recorded run ended `max_tokens`; Pi
  unmeasured); manual `/compact` usage.
- Cancellation/process-death/resume through the shared usr bridge for Pi vs FX under live load
  (existing recorded deterministic tests cover bridge controls; local scenarios here are direct
  process scenarios).
- FX ACP/bridge admission overhead under the current pin at 1/4/8/16 workers and Pi SDK worker
  path; metric 1 measures direct CLI harness processes. Older recorded FX-only adapter-vs-bridge
  spike timing (0.0.17) is not reused as a current FX-vs-Pi measurement.
- Dollar cost (FX reported none live; Pi event cost used only for provider-reported usage, not
  compared), live latency/throughput at concurrency, Linux, and full production-budget long runs.
- Host CPU load during startup (`perf-gate-ready` after exit 75); RSS is load-independent, absolute
  latency numbers are busy-host caveats and ratios are interleaved.

## Proof record

All commands run from `/Users/josh/usr/.work/wt/usr-fx-bench` unless noted. Raw report files are in
`.work/tmp/fx-bench/` (scratch, disposable); the values below are extracted from those reports and
the commands are reproducible without live spend except the explicitly labelled live run.

| # | Command | Exit | Key raw result |
| ---: | --- | ---: | --- |
| 1 | `shasum -a 256 .work/tmp/fx-spike/darwin-arm64/installed-home/.local/bin/fx && .work/tmp/fx-spike/darwin-arm64/installed-home/.local/bin/fx --version` | 0 | `76a259490ded4102280618a0b710cfc16224197c29ca22c68afc24f070a8201c`, `0.0.20` |
| 2 | `cd tools/subagent-bridge && env -u USR_NATIVE_PARENT TMPDIR="$PWD/../../.work/tmp" node experiment/fx/spike.mjs --local-protocol` | 0 | `{"status":"passed", ...}` protocol reports sampled peaks 6,944–8,688 KiB; interrupt-before/during/after-write exits `SIGTERM` with no final result |
| 3 | `cd tools/subagent-bridge && env -u USR_NATIVE_PARENT TMPDIR="$PWD/../../.work/tmp" node experiment/fx/spike.mjs --local` and `--local-acp` | **1** (both) | Existing baseline fixture drift: `--local` failed `bridge-pilot.mjs:169` (`['completed','completed','completed']` vs expected first `'failed'`, failed-tool recovery fixture); `--local-acp` failed `bridge-pilot.mjs:176` (`'succeeded'` vs `'turn_limit'`; fixture expects 20-step limit while current production FX default is 1000 steps). No tracked source was changed; benchmark scripts use the independent loopback fixture and passed. |
| 4 | `TMPDIR="$PWD/.work/tmp" node tools/subagent-bridge/experiment/fx/bench-startup.mjs --rounds 3 --concurrency 1,4,8,16` | 0 | `.work/tmp/fx-bench/fx-bench-startup.json`: tables above; `gate_before: 0`, `gate_after: 75`, all workers ok |
| 5 | `TMPDIR="$PWD/.work/tmp" node tools/subagent-bridge/experiment/fx/bench-workload.mjs --rounds 3 --cycles 0,1,2` | 0 | `.work/tmp/fx-bench/fx-bench-workload.json`: table above; `direct_python_check.median_ms: 27.23`, `gate_after: 0`, all 18 runs verified |
| 6 | `TMPDIR="$PWD/.work/tmp" node tools/subagent-bridge/experiment/fx/bench-recovery.mjs` | 0 | `.work/tmp/fx-bench/fx-bench-recovery.json`: all 8 scenarios `ok: true`; table above |
| 7 | `env -u USR_NATIVE_PARENT TMPDIR="$PWD/.work/tmp" node tools/subagent-bridge/experiment/fx/live-pi-tokens.mjs --tasks scout,fix,multi` | 0 | `.work/tmp/fx-bench/fx-bench-live-pi.json`: `jobs_run: 3`, `stopped_by_quota: false`, `total_tokens` = uncached `22196`, cache read `81152`, prompt total `103348`, output `6460`, reasoning `1944`; per-job table above |
| 8 | `for f in bench-lib.mjs bench-startup.mjs bench-workload.mjs bench-recovery.mjs live-pi-tokens.mjs; do node --check tools/subagent-bridge/experiment/fx/$f; done` | 0 | all syntax checks passed |

Raw report stdout excerpts (exact values from the report files; full per-worker/per-round arrays
remain in `.work/tmp/fx-bench/*.json`):

```json
{
  "startup_summary_hint": {
    "fx_rss_peak_mib_by_concurrency": {"1": 7.03, "4": 28.33, "8": 56.75, "16": 113.81},
    "pi_rss_peak_mib_by_concurrency": {"1": 228.69, "4": 935.94, "8": 1854.36, "16": 3755.81},
    "fx_first_event_ms_by_concurrency": {"1": 49.33, "4": 62.35, "8": 110.24, "16": 203.81},
    "pi_first_event_ms_by_concurrency": {"1": 760.05, "4": 764.14, "8": 1050.7, "16": 1568.81}
  },
  "workload_summary": {
    "fx": {"total_ms_median": 310.82, "per_turn_ms_median": 77.7, "stdout_bytes_median": 1878, "session_bytes_median": 13762, "incremental_event_bytes_per_turn": 350.3, "incremental_session_bytes_per_turn": 2937.3, "shell_internal_ms": 191, "shell_overhead_vs_direct_ms": 163.77},
    "pi": {"total_ms_median": 1140.78, "per_turn_ms_median": 285.2, "stdout_bytes_median": 51442, "session_bytes_median": 15661, "incremental_event_bytes_per_turn": 4490.7, "incremental_session_bytes_per_turn": 936.3, "shell_internal_ms": 25, "shell_overhead_vs_direct_ms": -2.23}
  },
  "recovery_summary": {
    "cancel_mid_tool": {"fx_exit_ms": 42.26, "pi_exit_ms": 406.79, "fx_tool_cleaned": true, "pi_tool_cleaned": true, "both_partial_preserved": true, "both_late_write_absent": true},
    "process_death_during_tool": {"fx_tool_alive_after_root_kill": false, "pi_tool_alive_after_root_kill": true},
    "process_death_resume": {"fx_resume_exit": 0, "pi_resume_exit": 0, "both_tool_history_present": true},
    "provider_exhaustion": {"fx_timed_out_6000ms": true, "pi_elapsed_ms": 1099.16, "pi_exit_code": 0, "pi_stop_reason": "error", "pi_error": "429: {\"type\":\"GoUsageLimitError\",\"message\":\"usage limit reached (monthly, resets in 14d)\"}"}
  },
  "live_pi_tokens": {
    "scout": {"uncached_input": 10958, "cache_read": 48768, "prompt_total": 59726, "output": 4142, "reasoning": 1506, "parent_checks_passed": true},
    "fix": {"uncached_input": 4491, "cache_read": 15616, "prompt_total": 20107, "output": 464, "reasoning": 42, "parent_checks_passed": true},
    "multi": {"uncached_input": 6747, "cache_read": 16768, "prompt_total": 23515, "output": 1854, "reasoning": 396, "parent_checks_passed": false, "check_error": "ts lacks settled_balance"}
  }
}
```

## Bottom-line recommendation

- **Where FX wins:** cold start and per-worker footprint (huge, consistent across 1–16 workers),
  compact JSON event stream, faster cancellation response, tool cleanup on root SIGKILL, and lower
  uncached input/cache reuse on the recorded live rows. Binary size (7.99 MB) is also much smaller
  than Node + Pi runtime footprint, but that is secondary to the runtime RSS advantage.
- **Where FX loses / risks:** shell tool fixed overhead (~+164 ms per command in the fixture),
  provider-exhaustion body classification in the local 429 fixture (rate-limited retry/no quota log
  vs Pi immediate error), higher total prompt tokens on this sample, higher session-log bytes per
  turn, and multi-file task acceptance remains unproven (both harnesses failed the same rename
  check; FX also had the recorded `ConflictingIdentity` stream failure before retry). Pi leaves
  orphan tool children on root SIGKILL and exits 0 in JSON mode on assistant provider errors, both
  requiring caller handling.
- **Decision (token efficiency and completion weighted above binary size):** do not switch
  production routing to FX on this evidence. Completion is tied at 2/3 with identical multi-file
  naming failure, and token efficiency is essentially tied with FX lower uncached input but higher
  total prompt volume; the strongest FX case is harness overhead. Keep Pi as the default worker;
  qualify FX for high-concurrency/low-memory worker pools after verifying live provider-exhaustion
  classification and improving/qualifying multi-file acceptance and compaction parity.

## Acceptance

- Benchmark scripts added under `tools/subagent-bridge/experiment/fx/`: **yes**.
- Deterministic harness commands with exit codes: startup `0`, workload `0`, recovery `0`,
  `node --check` `0`, `spike --local-protocol` `0`; baseline `spike --local`/`--local-acp` `1`
  (pre-existing fixture drift recorded above, not changed).
- Evidence file: this file, committed on `lane/usr-fx-benchmark`.
- Live spend: **3 jobs** (Pi scout/fix/multi), `103,348` prompt tokens (`22,196` uncached +
  `81,152` cache read) + `6,460` output tokens; no Extra Usage, no quota error; 1 of 4 allowed live
  jobs unused.
- Unmeasured items listed explicitly above; no estimates are presented as measurements.
