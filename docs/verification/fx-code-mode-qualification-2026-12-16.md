# FX 0.0.20 Code Mode qualification — 2026-12-16

## Verdict

**Qualified as-is for native composition on the measured deterministic oracles.** FX 0.0.20 performs toolbox progressive discovery, shell-composed MCP filtering with `fx mcp call`, XSH-backed repository CLI composition, nested permission refusal before server execution, read-only scout narrowing, SIGINT cancellation of nested shell process trees, and composed-call session resume. No bridge or middleware change is required for these paths; `tools/pi-subagent-bridge/src` was not edited.

The four-arm loopback benchmark passes every workload oracle for Pi conventional, Pi hybrid Code Mode, FX conventional and FX shell-composed. Scripted replay measures local execution only; live inference, live token counts, model quality and inference speed are **unmeasured** (0 live jobs run, all replay rows labeled replay).

## Environment and pins

| Item | Value |
| --- | --- |
| Date | 2026-12-16 |
| Worktree lane | `/Users/josh/usr/.work/wt/usr-fx-codemode`, branch `lane/usr-fx-codemode`, base `a58688b8` |
| Host | macOS arm64 (`darwin-arm64`), Node `v26.14.0`, 18 CPUs |
| Host loadavg around final bench | before `[6.6, 7.525, 7.187]`, after `[7.71, 7.711, 7.266]` |
| FX pin | `tools/pi-subagent-bridge/experiment/fx/pin.json`, version `0.0.20`, tag `v0.0.20`, source revision `1da8221cafc4df7893d5afd78ede6b93f1413837` |
| FX binary used | `.work/tmp/fx-spike/darwin-arm64/installed-home/.local/bin/fx` |
| FX binary SHA-256 | `76a259490ded4102280618a0b710cfc16224197c29ca22c68afc24f070a8201c` (matches pin) |
| Sync-installed FX | `$HOME/.local/bin/fx` was 0.0.17 / digest mismatch and was not used; probe fell back to the pinned spike path |
| FX setup command | `TMPDIR="$PWD/.work/tmp" node tools/pi-subagent-bridge/experiment/fx/spike.mjs --setup` (exit 0) |
| Pi runtime | Pi `1.10.0`, `~/.local/share/pi-runtime/current` with `@earendil-works/pi-codemode` |
| Other tools | `jaq` 3.2.0; `tools/code-mode/capture` via pinned XSH runtime cache `~/.cache/usr-xsh` |
| Providers | Loopback scripted providers on `127.0.0.1` only; FX fixture MCP stdio server; no live provider or model calls |

## Commands and exit codes

| Command | Exit | Result |
| --- | --- | --- |
| `sh tools/code-mode/probe check --fx` | 0 | `8/8` checks passed (run twice: 8/8 both) |
| `node tools/code-mode/bench/fx_bench.mjs "$PWD/.work/tmp/fx-spike/darwin-arm64/installed-home/.local/bin/fx" --pi-runtime ~/.local/share/pi-runtime/current` | 0 | Four-arm replay, default 8 reps, 160 trials, all oracles pass |
| `node tools/code-mode/bench/pi_bench.mjs ~/.local/share/pi-runtime/current` | 0 | Existing Pi replay re-run, 6 reps, 90 trials, all oracles pass |
| `sh tools/code-mode/tests/test.sh probe` | 0 | `8 cases passed` (existing 6 plus added FX flag/gate cases) |
| `TMPDIR="$PWD/.work/tmp" sh tools/code-mode/probe check --pi` | 0 | Existing Pi checks (`bench`, `codemode`, `mail`, `subagents`) pass |
| `TMPDIR="$PWD/.work/tmp" sh tools/code-mode/probe check --all` | 0 | `toggle` 10 cases, `claude` 8 cases, `tools` registration 71 + todo 3 cases pass |

Reproduce from the worktree after the pinned FX setup above. Full `make test` / `make lint` and live inference were not run; the qualification used the Code Mode probe, Code Mode probe tests, both replay benchmarks and the added deterministic checks.

## Probe `check --fx` per-check verdicts

`probe check --fx` verifies the binary digest and version against the pin, then runs `tools/code-mode/fx_checks.mjs` with a loopback provider and the fixture MCP server.

| Required oracle | Verdict | Measured evidence |
| --- | --- | --- |
| Toolbox progressive discovery | Pass | Initial model request offered `edit_file, read_file, shell, toolbox, web_fetch, write_file`; `mcpToolsInInitialDeclarations: []`; declaration bytes `5763`, system prompt bytes `9152`, `<toolbox>` menu `125` bytes listing fixture server; toolbox search result `308` bytes found `mcp_fixture_echo`; open result `851` bytes listed it; run result `121` bytes returned `toolbox-ok`; all three toolbox tool calls status `success`; final `DONE`. |
| Shell-composed MCP via `fx mcp call` + shell filtering | Pass | Server raw `data` result `7646` bytes → model tool-result message `196` bytes (`output_delta` `120` bytes), filtered output `{"total":50,"kept":8}`; `requests: 2` (one tool round trip + final); raw row payload absent from model-visible output; server log `data` call only. |
| XSH/CLI composition in one model round trip | Pass | Shell pipeline invoked XSH-backed `tools/code-mode/capture` with Node fixture payload piped to `jaq`; shell status `success`; `requests: 2`; tool-result bytes `114`; output and final answer `{"exit_code":0,"total":50,"kept":8}`. |
| Nested permissions: direct-denied | Pass | Permission rule `mcp_fixture_touch: deny`, shell and exact shell command allowed. Direct model call returned `tool_permission_denied`; shell `fx mcp call mcp_fixture_touch ...` returned shell status `error`, envelope `exit_code: 5`, message `fx mcp call: mcp_fixture_touch did not run. No MCP tool named mcp_fixture_touch is available to this agent.`; server `tools/call` count for `touch`: `0`; marker absent. |
| Nested permissions: toolbox-hidden | Pass | Same deny rule with `context_limits.mcp_selected_schema_bytes: 1` (schema budget forces toolbox-only hiding). Toolbox `run` returned `No tool named mcp_fixture_touch is in the toolbox. Use toolbox search to find it.`; shell `fx mcp call mcp_fixture_touch ...` also refused before execution with envelope `exit_code: 5`; server `tools/call` count for `touch`: `0`; marker absent. |
| Read-only scout profile gets no shell | Pass | Actual `dotfiles/base/.fx/agents/scout/profile.json` tools `["toolbox","read_file","grep_files","glob_files","subagent"]`, `mcp_servers: []`. Child model request offered only `read_file, toolbox`; `shell` not offered, no MCP tool offered. Child attempts `shell` and `toolbox run shell` both returned `Not executed`; child shell marker absent; server MCP calls `0`; parent received report and final output `PARENT_DONE SCOUT_OK`. Parent policy allowed shell/bash for the command, proving profile narrowing. |
| Cancellation during nested shell-composed long call | Pass | Shell pipeline `node slow_tree.mjs \| cat` spawned recorded tree root `68494`, child `68496`, grandchild `68497` (7-process PID-tree snapshot). SIGINT sent to FX PID only (not process group); FX exited `signal: SIGINT` (`code: null`) with `timedOut: false`; survivors `[]`; delayed `after-cancel` write absent after wait. |
| Session resume after composed call | Pass | First session `Cg_w84FnDypr` final `{"total":50,"kept":8}`. Resumed session kept `session_id` `Cg_w84FnDypr`, `requests: 2`, history contained prior prompt and prior composed result, provider server call order `data` then `echo`, final `resume-ok`, exit 0. |

Additional probe observations:

- FX `ask --json` combines stdout/stderr inside the shell tool's `output_delta`; the `fx mcp call` status line appeared before or after stdout across runs. Pipelines such as `jaq` filter stdout correctly, but models must not parse the whole `output_delta` as pure JSON.
- Under explicit command allow rules, FX rejected `find src -name '*.test.js' | sort` and `find src -name '*.js' | sort` as policy rejection while standalone `find src -name '*.test.js'` and other pipelines (`echo hi | sort`, `ls src | head -5`, `grep ... | sort`, `sh test.sh | cat`) were allowed. The FX benchmark used standalone `find src -name '*.test.js'` for its conventional arm to avoid that admission quirk.
- In headless `fx ask`, MCP tools are not advertised in initial tool declarations; allowed direct MCP calls returned the toolbox-open guidance, while toolbox `run` and shell `fx mcp call` worked. This qualifies progressive discovery and shell composition rather than direct MCP function declarations.

No bridge adapter defect was found for the tested oracles; no bridge source was changed.

## Four-arm replay benchmark

All four arms ran on the same `pi_workloads.mjs` snapshot, prompts and oracles via one interleaved schedule: 8 reps × 5 workloads × 4 arms = 160 trials, all valid (oracles check workspace tree, answer and minimum operations/error budget). `fx_bench.mjs` verified FX pin/version 0.0.20; `pi_bench.mjs` rerun verified Pi 1.10.0.

- **Replay, measured:** all numbers below are deterministic loopback replay measurements from the final run (`fx_bench.mjs`, exit 0).
- **Tokens, unmeasured:** scripted replay providers report no model token usage (`tokens: null` for every cell).
- **Live inference, unmeasured:** 0 of the permitted 4 tiny live jobs were run; no live and replay numbers are blended.
- **Recorded Pi baseline:** the 2026-12-05 README Pi replay medians match today's rerun on requests and tool-result bytes (explore 2813/107 bytes; edit-test 4/2 requests and 351/65 bytes; multi-edit 4/2 and 857/61 bytes; diagnose 3/2 and 2219/95 bytes; control 18/79 bytes). Wall times vary with local load.

### Per-workload medians (replay; tokens unmeasured)

| Workload | Arm | Requests | Tool-result bytes | Underlying ops | Wall ms | Setup ms | Local overhead ms | Tokens |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| explore | pi-conventional | 2 | 2813 | 2 | 28.507 | 16.568 | 44.049 | unmeasured |
| explore | pi-hybrid | 2 | 107 | 2 | 46.044 | 17.603 | 63.374 | unmeasured |
| explore | fx-conventional | 2 | 3001 | 2 | 226.032 | 22.098 | 226.032 | unmeasured |
| explore | fx-shell-composed | 2 | 222 | 1 | 217.626 | 22.904 | 217.626 | unmeasured |
| edit-test | pi-conventional | 4 | 351 | 3 | 63.206 | 17.295 | 80.110 | unmeasured |
| edit-test | pi-hybrid | 2 | 65 | 3 | 76.744 | 16.937 | 92.329 | unmeasured |
| edit-test | fx-conventional | 4 | 325 | 3 | 181.995 | 22.603 | 181.995 | unmeasured |
| edit-test | fx-shell-composed | 4 | 328 | 3 | 256.896 | 21.781 | 256.896 | unmeasured |
| multi-edit | pi-conventional | 4 | 857 | 10 | 49.187 | 16.053 | 64.755 | unmeasured |
| multi-edit | pi-hybrid | 2 | 61 | 10 | 62.977 | 16.821 | 79.481 | unmeasured |
| multi-edit | fx-conventional | 4 | 1158 | 18 | 279.584 | 22.733 | 279.584 | unmeasured |
| multi-edit | fx-shell-composed | 4 | 978 | 18 | 314.507 | 21.758 | 314.507 | unmeasured |
| diagnose | pi-conventional | 3 | 2219 | 2 | 48.120 | 16.299 | 63.922 | unmeasured |
| diagnose | pi-hybrid | 2 | 95 | 2 | 67.863 | 16.889 | 85.368 | unmeasured |
| diagnose | fx-conventional | 3 | 2407 | 2 | 196.431 | 23.606 | 196.431 | unmeasured |
| diagnose | fx-shell-composed | 3 | 351 | 2 | 193.151 | 22.093 | 193.151 | unmeasured |
| control | pi-conventional | 2 | 18 | 1 | 3.872 | 16.318 | 20.009 | unmeasured |
| control | pi-hybrid | 2 | 79 | 1 | 23.210 | 16.124 | 39.438 | unmeasured |
| control | fx-conventional | 2 | 61 | 1 | 27.091 | 23.440 | 27.091 | unmeasured |
| control | fx-shell-composed | 2 | 61 | 1 | 25.570 | 22.037 | 25.570 | unmeasured |

Metric definitions: Pi local overhead is `setupMs + wallMs` inside the existing Node process; FX local overhead is full FX process `wallMs` including startup/exit, with `setupMs` spawn-to-first-provider-request. Pi wall/setup and FX process wall are not directly comparable SDK overhead measurements.

### Arm declarations and interpretation

| Arm | First-request offered tools | First-request declaration bytes | Interpretation |
| --- | --- | ---: | --- |
| pi-conventional | `bash, edit, read, write` | 2841 | Direct Pi tools |
| pi-hybrid | `bash, codemode, edit, read, write` | 4589 | Pi hybrid Code Mode script |
| fx-conventional | `edit_file, read_file, shell, web_fetch, write_file` | 4348 | Direct FX file/shell tools |
| fx-shell-composed | `edit_file, read_file, shell, web_fetch, write_file` | 4348 | FX shell composition with MCP/XSH/jaq filtering |

- FX request counts match FX conventional structure on all five workloads (explore 2, edit-test 4, multi-edit 4, diagnose 3, control 2). Shell composition filters output bytes dramatically on filtered workloads: explore FX conventional 3001 → shell-composed 222 bytes (7.4%), diagnose 2407 → 351 (14.6%), multi-edit 1158 → 978 (84.5%). FX tool-result envelopes include execution `duration_ms`, so byte medians can vary by single-digit bytes between runs; Pi loopback bytes are stable. Pi hybrid still uses fewer requests on edit-test, multi-edit and diagnose because its script batches dependent calls into one outer tool call; native FX shell composition does not add a model-loop batching layer.
- FX `multi-edit` underlying operations are 18 versus Pi 10 because `edit_file` takes one `old_string`/`new_string` replacement, requiring two edits per handler (16 edit calls) vs Pi's multi-edit call; the tree oracle still passes.
- Control confirms overhead: FX returns 61 bytes for a small direct read vs Pi conventional 18; shell composition adds no benefit to a single tiny read.

## Recommendation

Qualify FX 0.0.20 native composition as-is for these usage patterns:

1. Toolbox progressive discovery of MCP tools when schemas should not occupy direct declarations.
2. Shell-composed MCP calls with `fx mcp call` and `jaq` (or equivalent shell filters) when MCP payloads would otherwise bloat the model context.
3. Shell pipelines invoking XSH-backed repository CLIs (`tools/code-mode/capture`) plus JSON filtering in one model round trip.
4. Policy-driven nested permission denial before MCP server execution, for both direct-denied and toolbox-hidden tools.
5. Read-only scout profiles that narrow tools and MCP servers and refuse shell even when the parent policy allows shell.
6. Cancellation semantics that kill nested shell process trees on SIGINT to the FX process, and session resume retaining identity and prior composed result history.

Non-blocking upstream/bridge opportunities (none required to qualify as-is):

- FX `ask` does not expose MCP tools as direct model declarations; direct MCP function-call usage is not qualified here, only toolbox and shell `fx mcp call` paths.
- Shell tool `output_delta` merges `fx mcp call` status/stderr with stdout; stream ordering varied and filtering requires parsing/redirecting stdout. If upstream wants cleaner composed semantics, separate streams or a no-status mode would help.
- Explicit command allow rules rejected `find ... -name '*.js' | sort` pipelines while standalone `find` and other pipelines passed; upstream should clarify or fix glob/pipeline admission.
- `edit_file` lacks a multi-replacement array, increasing model tool-call count on multi-edit tasks compared with Pi.
- Live model behavior, token efficiency and inference latency were not measured; deterministic loopback only. Re-run `fx_bench.mjs` with a separately authorized live profile if live token/latency evidence is needed (allowance remains unused).

## Per-outcome acceptance breakdown

- **Probe FX qualification:** met — `sh tools/code-mode/probe check --fx` exit 0, 8/8 checks passed with recorded JSON evidence for every required oracle.
- **Four-arm benchmark:** met — `fx_bench.mjs` exit 0 with 160 valid trials on identical workloads/oracles; all four arms measured on loopback replay; tokens and live inference explicitly marked unmeasured; existing `pi_bench.mjs` rerun exit 0 and recorded baselines matched on request/byte medians.
- **Existing probe checks:** met — extended `tests/test_probe.xsh` passes 8/8; `probe check --pi` exit 0; `probe check --all` exit 0.
- **Added tests:** met — probe flag exclusivity and missing/mismatched FX gate tests pass in `sh tools/code-mode/tests/test.sh probe`.
- **Scope and constraints:** met — changes only in `tools/code-mode/**` and this evidence doc; `tools/pi-subagent-bridge/src/**` untouched; no bridge or middleware added; loopback deterministic only; live jobs used 0 of 4 allowed.
- **Durable handoff:** met — this doc records environment, pins, commands, exit codes, per-check evidence, four-arm table, recommendation and reproduction steps.

ACCEPTANCE: met
