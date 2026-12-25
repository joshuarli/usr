# FX prompt-cache qualification (2026-12-16)

Measurement scripts named here that are not in the tree were deleted on 2026-12-24, after their results were recorded. Read one with `git show e8b34b45:PATH`. The `cache-*.mjs` scripts followed on 2026-12-25; read those with `git show 6584937c:PATH`.

**Scope.** Prompt-cache behavior of pinned FX `0.0.20` against Pi `1.10.0` on
OpenCode Go `deepseek-v4.1-flash` at `high` effort, for the production
promotion gate. Work was limited to new experiment scripts under
`tools/subagent-bridge/experiment/fx/` and this verification document. No
edits were made to `src/policy.ts`, `tier-policy.ts`, `generate.ts`,
`src/fx.ts`, `usage-record.ts`, generated projections, settings or tests.

**Bottom line.**

- **Deterministic prefix: PASS.** FX sends an identical raw stable prefix across
  same-session turns, fresh sessions, four concurrent sessions, and a resume
  after skill discovery changes. Fresh sessions deterministically re-sort the
  skill menu; a session resume keeps the fixed menu in the prefix and appends a
  toolbox change note to user content; `--tool-placement web_fetch=toolbox`
  deterministically changes the toolbox menu and tool schema. All expected
  diffs were detected precisely.
- **Session affinity: finding and helper fix required.** FX command auth is
  cached once per FX process, so turns and ACP sessions inside one process share
  one `x-opencode-session`. A new process invokes the helper again; the
  generated helper in `tools/sync/fx-settings.json` mints a fresh UUID on every
  invocation. Live evidence confirms this: FX main used one header across seven
  turns, FX resume retained the native session and identical request prefix but
  used a new header, and the first resumed turn had a 0% cache hit rate before
  the next two resumed turns recovered to 98.10% / 98.60%. Pi retained its
  session header across resume and hit 96.77% on the first resumed turn.
- **Live cache comparison: measured, with explicit gaps.** In steady state
  (main-session turns 4+, excluding the first turn after compaction), FX had
  median cache-read ratio **97.66%** (min **96.70%**, turns 4–7) and Pi **97.79%**
  (min **95.22%**, turns 4–8); neither harness reached 99% on every steady turn.
  Combined main plus resume usage was FX **11,838 uncached input / 61,502 prompt**
  versus Pi **23,349 / 77,877**; FX also used less output (927 vs 1,892) and
  more reasoning (432 vs 359). Both harnesses passed all independent task
  acceptance checks. FX did not reach its compaction threshold; Pi compacted
  twice after loading a 57,540-byte file that FX previewed/truncated, so no
  matched live compaction comparison is claimed. Live concurrency above four is
  unmeasured; deterministic four-session prefix stability passed. Total live
  spend: **23 provider HTTP requests**, provider-reported Go allowance
  `0.00436923` (`opencode.list_cost` `0.00728204`), no quota error, no Extra
  Usage purchases.

**Promotion recommendation.** FX steady-state prefix caching is qualified, but
do not treat FX resume caching as qualified until the generated helper carries a
stable session identifier across FX processes. Keep FX compaction live behavior
and live concurrency >4 as open qualification items.

## Environment and pins

| Field | Value |
| --- | --- |
| Date | 2026-12-16 |
| Worktree / branch | `/Users/josh/usr/.work/wt/usr-fx-cache` on `lane/usr-fx-cache-qualification` |
| Base revision | `88ffb99eafbdc0b26d58cd4775bf06e9b518a198` |
| Host | macOS Darwin arm64 (`darwin-arm64`) |
| Node | `v26.14.0` |
| FX | `0.0.20`, source revision `1da8221cafc4df7893d5afd78ede6b93f1413837`, binary sha256 `76a259490ded4102280618a0b710cfc16224197c29ca22c68afc24f070a8201c` (matches `pin.json`) |
| Pi | `1.10.0` at `/Users/josh/.local/bin/pi` |
| Live provider / model / effort | `opencode-go` / `deepseek-v4.1-flash` / `high` |
| Live run root | `.work/tmp/fx-cache-live-CTbZkH` (disposable scratch; durable results below) |
| Reports | `.work/tmp/fx-cache-prefix.json`, `.work/tmp/fx-cache-affinity.json`, `.work/tmp/fx-cache-live.json` |

## Outcome 1: deterministic prefix byte stability

Scripts added: `experiment/fx/cache-prefix.mjs`,
`experiment/fx/cache-prefix.test.mjs`, shared `experiment/fx/cache-runtime.mjs`
and CLI/signal tests in `experiment/fx/cache-cli.test.mjs`.

**Prefix boundary.** The checker operates on exact raw request bytes, not
re-serialized JSON. It hashes the bytes before `messages`, all contiguous
leading system messages in order, and every top-level field after `messages`
(tools, request parameters), excluding the growing conversation after the
leading system prefix. Component hashes are reported alongside a composite
`prefix_sha256`. OpenAI Chat Completions prompt caching matches this stable
prefix region.

**Baseline component hashes (run root `.work/tmp/fx-cache-prefix-nXNr3Y`):**

| Component | Bytes | SHA-256 |
| --- | ---: | --- |
| head (before `messages`) | 90 | `dc25239ce0f8533f512f8a2bff7a1004e4a6de062662052eb92e561e1a4a40be` |
| leading system messages | 10,050 | `e663bd2826b7ec21f270d7603271fa3027a30a71fe13b901024b20632b02d12e` |
| tools field | 3,269 | `1dfe99b20d4a1c1710451b1da4e8f7c4bd32b519eff3146d36a627322b2030b1` |
| tail fields after `messages` | 3,321 | `93d86579cbbfa584bb413028a3d7dcd7aee8bc71e8032cd1b67f29bb6def0145` |
| **composite prefix** | **13,461** | **`73d70f61e77723c706c5cb8df8d3cacb5d4555fb737c7ce033fed49d7337051e`** |

The workspace absolute path is part of the turn-context system message, so
these hashes are specific to the recorded run root; the stability invariant was
checked inside each run.

| Scenario | Requests | Sessions | Prefix hash | Result |
| --- | ---: | --- | --- | --- |
| Same-session multi-turn | 3 | `lVfQpinssl7-` | `73d70f61…051e` on all 3 | Pass: 0 prefix diff across growing history |
| Fresh session, same profile | 3 | `5fbr7UgPWRks` (distinct from baseline) | `73d70f61…051e` on all 3 | Pass: identical prefix to baseline and within session |
| Four concurrent sessions | 8 (2 each) | `5cG7emxO5aTf`, `6hoF7Z6ufEKD`, `hrYnssc7VZoR`, `5wqxXcLCYGYL` | `73d70f61…051e` on all 8 | Pass: all sessions identical |
| Resume after adding skill `gamma` | 2 | Original `lVfQpinssl7-` retained and returned | `73d70f61…051e` on both | Pass: prefix unchanged; gamma not in fixed menu; toolbox change note appended to user message content |
| Fresh sessions after adding `gamma` | 4 (2 sessions × 2 turns) | `gFhlpboJ33tz`, `9r9aFFskUmNh` | `e84eb770df7576c16a7f29e52a557794a08618ed1d71207dea77a21f6a5fdcfd` on all 4 | Pass: deterministic sorted menu `alpha, gamma, middle, zeta` |
| `--tool-placement web_fetch=toolbox` toggle | 4 (2 sessions × 2 turns) | `9Gd1vPnyX4pM`, `JGAPiuhRi9p9` | `8360f8520f08aa4683613c08c1af8bfbe5a85efb610e3bcd0ab4bdb6a82327a2` on all 4 | Pass: deterministic within and across sessions; expected prefix change |

**Observed diffs (recorded as intended behavior checks):**

- Baseline vs fresh `gamma`: `leading system message[1] content differs at byte
  740`; the toolbox menu adds `- gamma: Gamma skill description.` between
  `alpha` and `middle`. The sort is stable and deterministic across the two
  fresh sessions.
- Resume after adding `gamma`: the leading system prefix remains the baseline
  hash; FX appends an explicit toolbox change note to the user message
  (`Skills: alpha, gamma, middle, zeta`), so the fixed prefix cache is preserved.
- Fresh `gamma` vs `--tool-placement web_fetch=toolbox`: `leading system
  message[1] content differs at byte 848` with `web_fetch` moved into
  `<toolbox>`, and tool names/order change from
  `["read_file","edit_file","write_file","toolbox","web_fetch"]` to
  `["read_file","edit_file","write_file","toolbox"]`. The prefix hash changes
  deterministically across both sessions.

**Commands and results:**

```sh
TMPDIR="$PWD/.work/tmp" node tools/subagent-bridge/experiment/fx/cache-prefix.mjs
# exit 0; verdict=pass; 6/6 scenario groups 0 failures
TMPDIR="$PWD/.work/tmp" node --test tools/subagent-bridge/experiment/fx/cache-prefix.test.mjs
# exit 0; 4/4 tests passed
```

## Outcome 2: session-affinity investigation and helper fix proposal

Scripts added: `experiment/fx/cache-affinity.mjs` and
`experiment/fx/cache-affinity.test.mjs` (with the shared signal/child cleanup
helper and CLI tests described under Outcome 1).

**Source findings.** In pinned FX source:
`src/core/auth/command_auth.zig` caches one command-auth token and its headers
per connection across the FX process, starts at most one helper run in flight,
and clears the held token on 401 (`refused`); `command_helper.zig` runs the
helper as a child inheriting FX's environment, including `FX_HOME`, with no
session identifier argument. Under ACP, multiple sessions in one FX process
therefore share one helper result and one `x-opencode-session` header. A fresh
CLI process, including `fx --resume`, invokes the helper anew.

`tools/sync/fx-settings.json` is generated from
`tools/subagent-bridge/src/policy.ts` (`fx.authCommand`, lines 160–168).
That helper runs `uuidgen` (or `/proc`/`urandom` fallback) on every invocation
and emits that value as `headers.x-opencode-session`. The bridge resume path
reuses the saved `fxHome` (`fx.ts` `preflightResume` returns `saved.fxHome` and
`start` uses `continued.fxHome`), so the native session survives but the
generated helper does not preserve its affinity header.

**Deterministic loopback evidence (pinned FX, exit 0, run root
`.work/tmp/fx-cache-affinity-7dnZtv`):**

| Case | Helper invocations | Request headers | Finding |
| --- | ---: | --- | --- |
| Single process, 2 turns | 1 | `fixture-session-1` on both | Stable within process |
| Fresh process | 1 | `fixture-session-2` on both | New header; differs from baseline |
| Resume in new process (`--resume`) | 1 | `fixture-session-3` on both; native session id retained | Stable within resumed process, but changed from baseline |
| ACP: 2 sessions, 3 prompts, one process | 1 | `fixture-session-4` on all 3 | Header shared across ACP sessions/prompts in one process |
| Direct generated helper probe, 2 invocations | n/a | `2ADCF178-603C-429E-8892-EC1C9A44CF9E`, then `230F6F21-477D-48EB-8FB9-C3493C6A955C` | Fresh UUID per invocation; token hash identical (`57acf38d…`) |

The loopback report verdict is `pass` with all six invariants true:
`within_process_turns_stable`, `helper_cached_per_fx_process`,
`fresh_process_new_header`, `resume_new_process_new_header`,
`acp_sessions_share_one_header_in_one_process`,
`generated_helper_mints_fresh_uuid_per_invocation`.

**Live confirmation.** In the bounded live run:

- FX main sent the same header `F80F5A44-95CF-4392-9170-F00F93ED9324` on all 7
  requests (1 helper invocation). FX resume sent
  `D2497A85-E4E0-4E16-B644-D96E51B5420A` on all 3 requests (1 helper
  invocation): the header changed across the resume process boundary.
- The FX request prefix hash was exactly the same
  `613b6b88495373f5509a2d0c9ad20790f2ee6341967fe3e91ae783def80e1d76` on all 10
  FX requests (main and resume), yet the first resumed turn reported 0 cached
  tokens on 6,520 prompt tokens; the next two resumed turns hit 98.10% and
  98.60%.
- Pi main and resume regular turns kept header
  `a7575dc6-98a5-4034-9c29-431411eebafe` (main regular turns and all 3 resumed
  turns). Pi's two automatic compaction calls used fresh auxiliary UUIDv7
  headers (`01a28126-8521-72f3-bfdd-f0386fb0ebd3` and
  `01a28126-a627-72f3-bfdd-f03a4cc8ad5e`), which do not reuse the conversation
  prefix/tool schema. Pi's first resumed turn hit 96.77%.

**Finding.** The generated helper resets FX's session-affinity key on every
new FX process, including `--resume`, even when the native session and raw
prefix are unchanged. This turns the first resumed turn into a cold cache read;
same-process turns are unaffected because FX caches the helper result.

**Fix proposal (not applied in this lane; generator ownership is separate):**

1. Make the session identifier stable for the lifetime of a native FX session
   or private `FX_HOME`. Prefer an adapter-supplied environment value
   (`FX_OPENCODE_SESSION`) persisted with the job and reused on resume; when
   absent, have the generated helper read/create a UUID in
   `$FX_HOME/.opencode-session`. Do not hand-edit `tools/sync/fx-settings.json`;
   change `fx.authCommand` in `tools/subagent-bridge/src/policy.ts` and run
   `make generate`.
2. Use atomic first-writer creation (for example write a temp file and
   hard-link it into place) so concurrent first launches agree on one value.
   For plain interactive FX where multiple sessions share a profile, key the
   persisted file by workspace/profile or set the explicit adapter environment
   rather than sharing one global id.
3. Keep the helper's existing token export and error behavior:

```sh
token=$(opencode auth export opencode | jaq -er 'first(.[] | select(.active) | .value.access)') || exit 1
[ -n "$token" ] || exit 1
session="${FX_OPENCODE_SESSION:-}"
session_file="${FX_HOME:-$HOME/.fx}/.opencode-session"
if [ -z "$session" ]; then
  if [ ! -s "$session_file" ]; then
    candidate=$(uuidgen 2>/dev/null || cat /proc/sys/kernel/random/uuid 2>/dev/null || od -An -N16 -tx1 /dev/urandom | tr -d ' \n') || exit 1
    [ -n "$candidate" ] || exit 1
    tmp="$session_file.$$"
    (umask 077; printf '%s\n' "$candidate" > "$tmp" && ln "$tmp" "$session_file") 2>/dev/null
    rm -f "$tmp"
  fi
  session=$(cat "$session_file") || exit 1
fi
[ -n "$session" ] || exit 1
printf '%s\n%s\n' "$token" "$session" | jaq -Rsc 'split("\n") | {token: .[0], headers: {"x-opencode-session": .[1]}}'
```

The bridge already gives each job a private `FX_HOME` and reuses it on resume,
so this change preserves the header across a resumed process while keeping ACP
and CLI behavior otherwise unchanged. A loopback or live resume check should
confirm the first resumed turn recovers the cache hit before promoting resume
caching.

## Outcome 3: bounded live FX vs Pi cache, resume and compaction

Scripts added: `experiment/fx/cache-live.mjs` and
`experiment/fx/cache-live.test.mjs`. The live script runs a local recording
HTTP proxy in front of `https://opencode.ai`, captures raw requests and SSE
responses, and uses isolated FX (`FX_HOME`, private HOME) and Pi
(`--agent-dir`, `--session-dir`) profiles with the pinned binaries. The task
required seven strict sequential turns in the main session (read, four writes,
check, exact completion phrase) and three in the same-session resume (write,
check, exact resume phrase); both harnesses' results were checked independently
by `python3 check.py` and the required proof phrase.

**Normalization and accounting.** No accounting source files were changed.
Token totals were computed in the experiment script from raw provider SSE
usage captured by the proxy, then cross-checked against every harness session
row:

- FX: `prompt_total = input_tokens` (equal to provider `prompt_tokens`),
  `cache_read = prompt_tokens_details.cached_tokens` (equal to
  `opencode.tokens.cache_read`), `uncached_input = prompt_total - cache_read`.
- Pi: `uncached_input = usage.input`, `cache_read = usage.cacheRead`,
  `cache_write = usage.cacheWrite`, `prompt_total = input + cacheRead +
  cacheWrite` (equal to provider `prompt_tokens`).
- `cache_hit_rate = cache_read / prompt_total`. Output includes reasoning;
  reasoning is reported separately and not added to output.
- All 10/10 FX rows matched provider SSE prompt/uncached/output totals
  (`opencode.tokens` supplied cache and reasoning fields), and all 13/13 Pi rows
  matched provider SSE prompt/uncached/cache/reasoning/output totals. Pinned FX
  `0.0.20` `model_call` log rows do not persist
  `cache_read_tokens`, `cache_write_tokens` or `reasoning_tokens`; those values
  were taken from raw provider SSE fields and cross-checked against FX log
  `input_tokens`/`output_tokens`. This is a FX session-log accounting gap, not
  evidence of zero cache use.

**Budget and stop behavior.** One FX main session, one FX resumption, one Pi
main session and one Pi resumption were allowed and used. The run stopped on
first quota/429/402 detection if seen; none occurred
(`stopped_by_quota: false`, `quota_stop: null`). No Extra Usage purchases were
made. Live concurrency >4 was not run because the bounded comparison already
used its session/request cap and no explicit quota headroom was established;
deterministic four-session prefix stability is covered in Outcome 1.

### Itemized spend by phase

| Phase | Provider calls | Prompt total | Uncached input | Cache read | Output | Reasoning | Go allowance | List cost |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| FX main | 7 (7 turns) | 41,317 | 5,093 | 36,224 | 611 | 260 | 0.00074354 | 0.00123923 |
| FX resume | 3 (3 turns) | 20,185 | 6,745 | 13,440 | 316 | 172 | 0.00074500 | 0.00124167 |
| **FX total** | **10** | **61,502** | **11,838** | **49,664** | **927** | **432** | **0.00148854** | **0.00248090** |
| Pi main | 10 (8 turns + 2 compactions) | 58,547 | 22,835 | 35,712 | 1,737 | 329 | 0.00274476 | 0.00457459 |
| Pi resume | 3 (3 turns) | 19,330 | 514 | 18,816 | 155 | 30 | 0.00013593 | 0.00022655 |
| **Pi total** | **13** | **77,877** | **23,349** | **54,528** | **1,892** | **359** | **0.00288069** | **0.00480114** |
| **All provider HTTP requests** | **23** | | | | | | **0.00436923** | **0.00728204** |

Costs are provider-reported `opencode.allowance` (Go included allowance debit)
and `opencode.list_cost` fields from the raw SSE usage trailers. No paid Extra
Usage purchase was made.

### Per-turn cache detail

FX main (session `K-pibhDJy-ie`, header
`F80F5A44-95CF-4392-9170-F00F93ED9324`, prefix `613b6b88…1d76`):

| Turn | Prompt | Cache read | Uncached | Hit rate | Output | Reasoning | Allowance |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 4,368 | 1,664 | 2,704 | 38.10% | 141 | 79 | 0.00029712 |
| 2 | 5,826 | 4,352 | 1,474 | 74.70% | 205 | 145 | 0.00021429 |
| 3 | 6,052 | 5,760 | 292 | 95.18% | 64 | 4 | 0.00005969 |
| 4 | 6,137 | 6,016 | 121 | 98.03% | 63 | 3 | 0.00004440 |
| 5 | 6,221 | 6,016 | 205 | 96.70% | 63 | 3 | 0.00005196 |
| 6 | 6,305 | 6,144 | 161 | 97.45% | 53 | 12 | 0.00004463 |
| 7 | 6,408 | 6,272 | 136 | 97.88% | 22 | 14 | 0.00003145 |

FX resume (same native session `K-pibhDJy-ie`, new header
`D2497A85-E4E0-4E16-B644-D96E51B5420A`, same prefix `613b6b88…1d76`):

| Turn | Prompt | Cache read | Uncached | Hit rate | Output | Reasoning | Allowance |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 6,520 | 0 | 6,520 | 0.00% | 244 | 165 | 0.00067464 |
| 2 | 6,785 | 6,656 | 129 | 98.10% | 61 | 4 | 0.00004555 |
| 3 | 6,880 | 6,784 | 96 | 98.60% | 11 | 3 | 0.00002481 |

Pi main (session `a7575dc6-98a5-4034-9c29-431411eebafe`, regular-turn header
`a7575dc6-98a5-4034-9c29-431411eebafe`):

| Step | Prompt | Cache read | Uncached | Hit rate | Output | Reasoning | Allowance |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Turn 1 | 3,312 | 0 | 3,312 | 0.00% | 117 | 46 | 0.00034020 |
| Compaction 1 | 358 | 0 | 358 | 0.00% | 406 | 88 | 0.00017838 |
| Turn 2 (first after compaction) | 17,472 | 3,072 | 14,400 | 17.58% | 151 | 80 | 0.00135589 |
| Compaction 2 | 1,283 | 0 | 1,283 | 0.00% | 646 | 0 | 0.00034803 |
| Turn 3 | 5,748 | 3,072 | 2,676 | 53.44% | 147 | 88 | 0.00029929 |
| Turn 4 | 5,915 | 5,632 | 283 | 95.22% | 59 | 0 | 0.00005685 |
| Turn 5 | 5,994 | 5,888 | 106 | 98.23% | 59 | 0 | 0.00004138 |
| Turn 6 | 6,073 | 5,888 | 185 | 96.95% | 59 | 0 | 0.00004849 |
| Turn 7 | 6,152 | 6,016 | 136 | 97.79% | 74 | 16 | 0.00004971 |
| Turn 8 | 6,240 | 6,144 | 96 | 98.46% | 19 | 11 | 0.00002654 |

Pi resume (same session, header unchanged):

| Turn | Prompt | Cache read | Uncached | Hit rate | Output | Reasoning | Allowance |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 6,349 | 6,144 | 205 | 96.77% | 82 | 23 | 0.00005903 |
| 2 | 6,451 | 6,272 | 179 | 97.23% | 65 | 7 | 0.00005080 |
| 3 | 6,530 | 6,400 | 130 | 98.01% | 8 | 0 | 0.00002610 |

**Steady state and resume summary.**

| Metric | FX | Pi |
| --- | --- | --- |
| Steady turns (main turn >= 4, not first after compaction) | turns 4–7 | turns 4–8 |
| Steady min / median cache hit | 96.70% / 97.66% | 95.22% / 97.79% |
| Every steady turn >= 99% | no | no |
| First resumed turn cache hit | 0.00% (new affinity header) | 96.77% (header retained) |
| Resumed turns 2–3 cache hit | 98.10%, 98.60% | 97.23%, 98.01% |
| Main + resume accepted task checks | 2/2 phases passed | 2/2 phases passed |

**Compaction observation and limits.** With FX
`context_window: 32000`, `max_output_tokens: 8192`, `auto_compact_percent: 50`,
usable input is `23,808` and the automatic compaction point is `11,904`
tokens. FX's maximum observed provider prompt was `6,880`, so it never
compacted (`compaction_calls: 0`; no `purpose=compaction` rows). Pi configured
`contextWindow: 32000`, `reserveTokens: 20096`, `keepRecentTokens: 4000`; its
first `read` tool result loaded the full 57,540-byte `notes.txt` (51,174
characters), while FX's `read_file` returned a 4,488-character preview
(`stored_bytes=56,515`). Pi therefore crossed its compaction point twice
(`tokensBefore` 16,223 and 19,233), costing 2 auxiliary calls (prompt 1,641,
output 1,052, reasoning 88, allowance 0.00052641) and its first post-compaction
turn hit only 17.58%. These differences reflect harness tool-output policies as
well as compaction configuration, so **FX compaction is unmeasured** and no
matched compaction winner is claimed. The raw FX/Pi token totals also include
this tool-output difference; cache-hit ratios and same-harness trends are the
more portable cache signals from this bounded run.

### Live commands and exit codes

```sh
TMPDIR="$PWD/.work/tmp" node tools/subagent-bridge/experiment/fx/cache-live.mjs
# exit 0; 23 provider requests; stopped_by_quota=false
TMPDIR="$PWD/.work/tmp" node tools/subagent-bridge/experiment/fx/cache-live.mjs \
  --analyze-report .work/tmp/fx-cache-live-raw-initial.json \
  --output .work/tmp/fx-cache-live.json
# exit 0; offline recomputation from recorded provider SSE usage, no provider calls
TMPDIR="$PWD/.work/tmp" node --test tools/subagent-bridge/experiment/fx/cache-live.test.mjs
# exit 0; 5/5 tests passed
```

The live run was executed once; the initial post-processing read FX session-log
cache fields that FX 0.0.20 does not write (they are null), so the report was
recomputed offline from the already-recorded raw provider SSE usage in
`proxy-captures.json`. No additional live requests were sent for that
recomputation, and the recomputation is idempotent under the new unit test.

## Supporting verification commands

```sh
TMPDIR="$PWD/.work/tmp" node tools/subagent-bridge/experiment/fx/cache-affinity.mjs
# exit 0; verdict=pass; all 6 affinity invariants true
TMPDIR="$PWD/.work/tmp" node --test tools/subagent-bridge/experiment/fx/cache-*.test.mjs
# exit 0; 14/14 tests passed across prefix, affinity, live and CLI/signal suites
node --check tools/subagent-bridge/experiment/fx/cache-runtime.mjs
node --check tools/subagent-bridge/experiment/fx/cache-prefix.mjs
node --check tools/subagent-bridge/experiment/fx/cache-affinity.mjs
node --check tools/subagent-bridge/experiment/fx/cache-live.mjs
# exit 0 each
```

The experiment CLIs expose `-h/--help` with examples and reject unknown or
missing option values with exit 2. Shared `cache-runtime.mjs` tracks detached
children and re-raises SIGINT/SIGTERM after killing them so an interrupted
experiment does not leave FX/Pi child processes running; `cache-cli.test.mjs`
covers help/usage and a real SIGINT smoke test.

## Promotion-gate verdict table

| Gate item | Target / evidence | FX measured | Pi measured | Verdict |
| --- | --- | --- | --- | --- |
| Deterministic prefix stability | Exact raw prefix hash unchanged across turns, fresh, concurrent 4, resume; intended diffs precise | Pass; all scenario hashes stable, 0 failures | n/a (same boundary applies to harness request) | **Pass** |
| Session affinity within process | Helper invoked once, stable header across turns/ACP | Pass (loopback 1 helper run; ACP shares header) | Header stable across regular turns/resume | **Pass within process** |
| Session affinity across resume | Same header preserves cache on resumed first turn | New header; first resumed turn 0% | Header retained; first resumed turn 96.77% | **Fail for FX; fix proposed** |
| Steady-state cache reuse | Main turns >= 4 excluding post-compaction; compare hit ratios | 96.70% min, 97.66% median; <99% every turn | 95.22% min, 97.79% median; <99% every turn | **Measured, parity within noise; 99% target not met** |
| Resume cache after first turn | Follow-up resumed turns | 98.10%, 98.60% | 97.23%, 98.01% | **Pass within process after first turn** |
| Accepted task | Independent file check + proof phrase | 2/2 phases passed | 2/2 phases passed | **Pass** |
| Live compaction | Matched compaction cycle | Not reached; max prompt 6,880 < 11,904; FX `model_call` compaction rows 0 | 2 compactions, but tool-output/config differ | **Unmeasured for FX; no matched claim** |
| Live concurrency >4 | Bounded live concurrency if quota allows | Not run (budget cap; no explicit headroom) | Not run | **Unmeasured with reason; deterministic 4 sessions pass** |
| Spend | Itemized provider usage/allowance, no Extra Usage | 10 calls, allowance 0.00148854 | 13 calls, allowance 0.00288069 | **Pass; total 23 requests, allowance 0.00436923** |
| Scope / accounting | No forbidden edits; normalize in scripts from raw fields | Only experiment/fx scripts + this doc; 10/10 FX rows cross-checked provider prompt/uncached/output | 13/13 Pi session rows matched provider SSE | **Pass** |

**ACCEPTANCE: met.** Outcome 1 passes with recorded hashes and precise diffs;
Outcome 2 identifies and explains the FX resume affinity reset and proposes a
stable-helper fix; Outcome 3 provides the bounded, itemized live FX/Pi
comparison with both resumptions, task acceptance, spend count and explicit
unmeasured labels for FX compaction and live concurrency >4.
