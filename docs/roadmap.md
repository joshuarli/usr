# Roadmap

This is the single plan for this repository: all current and future work, and the handoff for resuming it. Campaigns are sections below, and their items interleave in **Sequence**. "Resume the roadmap" means continue from **Status**.

## Status

- **Pi API credits (2026-12-04):** `pi-codex-api` is implemented and reviewed with
  Sol 6.2 / medium for the parent and native worker, private credential-pipe
  delivery, and offline fixtures against Pi 1.8.0. The `usr` pin now names
  `pi-build` `release-headless-usr-8db13c1f71cb383aa61d5aa41543225e098913b7`
  (Pi 1.8.0; provenance `26bedec1…`; all `SHA256SUMS` entries matched on
  independent download). Activation on a host is `sh sync tools pi`. Rollback is
  a revert of the pin commit. The shared bridge stays disabled.
- **State:** active: **Tool Call Fast Path** (below). Landed on main through `737d2909`: TFP-0 through TFP-6. That covers `usr-hook` with native disk, standards (verified manifest `tools/standards/hook-manifest.json`), guard (exact shlex port) and mail, every hook registered in the exec form `native_command()`, the shell-shim check and bench with one fork removed from the bash and zsh shims, pinned release acquisition through sync, the `bench --compare --gate` harness against the hookc fork `laputa-systems/hookc` (`~/repos/laputa-systems/hookc`, built with `make`), real-harness checks, and Codex hook trust. Lane branches are merged and retired.
  - **Integration evidence (busy host):** `check --all` 236 runs, 0 failures; `check --reference` 116 runs, 0 failures; `check --harness claude --native` 0 python starts natively and 8 with the binary missing.
  - **Informal timings (busy host, medians, native vs Python):** disk 5.0 vs 40.3 ms, guard 5 vs 22 ms, standards 9.3 vs 60.1 ms, mail (enrolled, empty) 19.1 vs 122.6 ms.
  - **Shell shims:** add about 9 to 10 ms per call, nearly all shebang hop plus `/bin/sh` start. Removing that needs a native shim or a harness shell change and is not in scope; record it as a TFP-7 hypothesis, not a defect.
  - **Gaps to record at closeout:**
    - Devin has no custom provider, so the guard is protocol-unverified there.
    - Codex shell-intercepted `apply_patch` fires no PostToolUse; this is Codex's own behavior.
    - Linux unset-session mail lookup falls back to Python and is unverified.
    - Alpine timing is unavailable; the check there is functional only.
    - Claude reads parent `CLAUDE.md` files, so its harness run is loopback-only, not hermetic.
  - **Pre-existing `ty` error:** `tools/sync/test_installer.py:190` (`BytesIO.headers`) predates the campaign base `49a0e37a`.
  - **Owner decision parked, not needed for closeout:** zero-request mail delivery from the MCP poller's inbox would change the "synchronous, nothing cached" contract.
- **Pi build:** released and cut over; remaining proof is parked (see its State). Headless follow-ups live in `pi-build` as PIB-1..5.
- **Runtime-independent bridge and FX:** shelved by owner decision 2026-11-19 (Pi stays). Remaining work is USR-87..93.
- **Buildlib-powered sync:** slices 1–5 landed (slice 5 completion recorded below); no remaining usr slice queued.
- **Next slice (unattended resume of Tool Call Fast Path):** run with `TMPDIR=$PWD/.work/tmp`, campaign base `49a0e37a`. Repository-only throughout: no real-home sync and no provider spend.
  1. **Waived (owner, 2026-12-04):** the owner is out of Codex quota, so Codex work is waived until they say it is restored. Skip `check --harness codex --native` and any other Codex runs. Closeout records it as unverified: it was interrupted at handoff, while Claude passed. Codex config and trust hashes still get checked offline through `check --all` and `codex-trust`.
  2. Register `cargo test --release --locked --manifest-path tools/usr-hook/Cargo.toml` (with `CARGO_TARGET_DIR` under `.work/`) and `tools/standards/test_native.py` as checks in `tools/sync/checks.py`, covering `tools/usr-hook/`. Add a `/target/` ignore so lane build output cannot be committed again.
  3. Run `sh sync check --changed --base 49a0e37a`; everything must be green except the pre-existing `test_installer.py` `ty` error. Then push main.
  4. Release:
     - Run `gh workflow run usr-hook-release.yml --ref main` and wait for it.
     - Verify the three `usr-hook-<triple>.tar.xz` archives against `SHA256SUMS`.
     - Run `python3 -I tools/sync/usr_hook_release.py pin usr-hook-release-<sha>`, commit `tools/sync/usr-hook.pin.json`, and push.
     - Prove the install with `HOME=$PWD/.work/home sh sync tools usr-hook` followed by `usr-hook --version`.
  5. TFP-7: `python3 -I tools/hook-fastpath/replay.py bench --compare --gate --hookc ~/repos/laputa-systems/hookc/hookc --rounds 5 --per-round 200` at lanes 1/4/16/64.
     - Run it only when `perf-gate-ready` passes. Exit 2 means a busy host: retry later, and do not record the numbers as gate evidence.
     - On exit 1, make one attributable change per candidate and re-run `check --all`.
  6. TFP-8 closeout:
     - Run `check --all`, `make check-generated`, `make lint` and `make test`, then `standards select --base 49a0e37a` with its gate.
     - Rewrite this campaign's State with the evidence, the rollout command (`sh sync tools usr-hook`), the rollback (revert the pin commit, then `sh sync`), and the gaps above. Mark the campaign done.

## Charter

Each campaign follows the charter in `campaign-preflight`'s final shape. A campaign's own authority section states its departures and wins where it is narrower.

## Sequence

1. **TFP-0 (M)** — baseline and conformance foundation; parent owns `tools/hook-fastpath/`, benchmark/check registration and evidence; no product changes. Acceptance: `python3 -I tools/hook-fastpath/replay.py check --reference && python3 -I tools/hook-fastpath/replay.py bench --reference`.
2. **TFP-1 (M)** — native dispatcher and one real disk-pressure pilot; after TFP-0, same parent owns `tools/hook-fastpath/` and disk-pressure callers/tests. Acceptance: `python3 -I tools/hook-fastpath/replay.py check --slice disk`.
3. **TFP-2 (M)** — standards selection fast path, after TFP-1; owns standards implementation/tests and its hook module. Acceptance: `python3 -I tools/hook-fastpath/replay.py check --slice standards`.
4. **TFP-3 (M)** — Devin guard and harness conformance, after TFP-1; owns guard implementation/tests and its hook module. Acceptance: `python3 -I tools/hook-fastpath/replay.py check --slice guard`.
5. **TFP-4 (L)** — mail hot path, after TFP-1; owns `tools/mail/`, mail launcher/registration/tests and its hook module. Acceptance: `python3 -I tools/hook-fastpath/replay.py check --slice mail`.
6. **TFP-5 (M)** — shell and actual local tool-call journeys, after TFP-0; owns shell/harness shims and their tests only. Acceptance: `python3 -I tools/hook-fastpath/replay.py check --slice shell`.
7. **TFP-6 (M)** — integration, compatibility and lifecycle hardening, after TFP-2..5; parent owns generated/native harness config, sync/install/rollback, adapter composition and shared test runner. Acceptance: `python3 -I tools/hook-fastpath/replay.py check --all`, affected registry checks and `make check-generated`.
8. **TFP-7 (M)** — performance hillclimb and hookc shootout, after TFP-6; parent owns measurement and integration; one attributable optimization per candidate. Acceptance: `python3 -I tools/hook-fastpath/replay.py bench --compare --gate`.
9. **TFP-8 (S)** — closeout, after TFP-7 or its documented environment stops; review, narrowly scoped cutover and evidence. Acceptance: `python3 -I tools/hook-fastpath/replay.py check --all`, `make check-generated`, `make lint`, `make test` and `sh sync check --changed` in the documented environment.

TFP-0/1 are serial foundation slices. TFP-2/3/4 can proceed in parallel only in disjoint component modules after the parent freezes the adapter/fixture interface; TFP-5 can run alongside them (after TFP-0). No lane edits shared dispatch, generated settings, sync registration, roadmap or another lane's files; the parent serializes those edits and integrates tests, then runs the parent steering checkpoint after every accepted slice. TFP-6..8 are serial. `replay.py check --reference` and `bench --reference` exist (see [its README](../tools/hook-fastpath/README.md)); the `--slice`, `--all`, `--harness`, `--native` and `--compare --gate` modes are later deliverables.

## Campaign: Tool Call Fast Path

### State and goal

**Active (2026-12-04), first in Sequence.** Make usr an unusually low-overhead local execution environment for heterogeneous coding agents: optimize actual tool invocation latency and useful tool throughput, not just a synthetic hook no-op. Preserve native harness functionality, existing policy, observable semantics, shell compatibility, and independently selectable harnesses. The current slow path is the executable specification; do not re-enable the Pi bridge or disabled harnesses to obtain a result.

**Owner decision (2026-12-04):** make this immediate usr work, using [hookc](https://github.com/abhaymettu/hookc) as a reference and shootout competitor, not as a dependency. Raw local tool speed and broad compatibility take precedence over output compression or another orchestration framework.

### Decisions

- **Prescribed — architecture:** retain native in-process hooks where they already exist (Pi's Git guard, for example). Prefer the harness's own matcher/filter and lifecycle protocol; consolidate subprocess-only hooks into a small native multicall executable provisionally named `usr-hook`. Decode once, dispatch to typed component handlers, preserve original hooks on unsupported/ambiguous input. No forced common transport, no global tool proxy, no new MCP middleware in the default call path. Separate the stable internal event representation from per-harness adapters and response encoding: not all tool names, input fields, lifecycle boundaries, error/deny signals or updated-output capabilities are equivalent. Unsupported is explicit, not a silent successful no-op. Fuse hooks only when actual harness ordering, composition and side effects are proven equivalent; never hide another hook's denial, context or exit status.
- **Prescribed — implementation:** Rust is the first native candidate (macOS arm64, Linux x86_64 and arm64 musl, owned toolchains and locked dependencies); keep POSIX sh launchers and Python stdlib reference/test tooling. Use existing mature JSON decoding and bounded typed inputs; no bespoke JSON/TOML parser or generalized regex DSL. A checked-in manifest or generated projection may describe dispatch only if derived from the actual canonical policy and predicates, not a second manually maintained allowlist. Use current `harnesses.json`, policy generation and sync ownership instead of introducing a second registry. Minimize linked dependencies, no runtime package installation, no autoupdates. If a narrower component-local implementation wins at equal parity and complexity, keep it rather than forcing the multicall design. Prefer stateless native processes to another daemon; only an isolated persistent-client experiment is permitted when measured startup/I/O warrants it.
- **Prescribed — policy:** don't interpret a missing string as proof an enforcement hook is irrelevant. A dispatch skip is legal only if the original hook would return success with no output **and no externally observable effect**, including updates to state. Parse ambiguity, unsupported schemas, version drift, oversized/malformed inputs and failed optimization must preserve the reference behavior; the original's advisory/error policy still owns the decision. No widening permission modes, tool grants, descendant authority, or shell sandbox claims. Preserve direct argv, stdin, stdout/stderr, cwd, environment, exit/signal, timeout/cancel behavior and file descriptors required by the contract. For execution-affecting hooks, fallback must occur before side effects; never retry an ambiguous side-effecting operation. Do not normalize bytes across fallback.
- **Prescribed — performance:** time actual production flags and installed launch paths, not Python startup in isolation. Primary outcome is local request-to-result elapsed time and completed tool calls/s; secondary costs are total process-tree CPU, spawns, allocations/RSS, disk/network requests and tail latency. The baseline and candidate perform the same useful work with the same outputs and side effects. Report model/remote tool time separately; never turn a local hook improvement into an inference-speed claim. Test both matching and non-matching inputs, failures, large payloads and sustained mixed traffic. No raw logging of tool input, prompts, credentials, home paths or mailbox content.
- **Prescribed — mail:** eliminate interpreter/connection overhead and unnecessary synchronous network traffic, not delivery guarantees. Preserve identities, authentication, separate delivered and hook cursors, ordering, acknowledgement, notification and unanswered-ask Stop checks. Existing `agent-mail mcp` already has a poller and Claude channel notification path; explore reuse before adding a service. A bounded local notification/inbox experiment may remove repeated network round trips, but must retain a correct synchronous fallback when freshness/ownership is unknown. A cached empty mailbox is not evidence of a fresh empty mailbox. Do not switch the default to delayed polling, drop a wakeup, acknowledge before delivery, or weaken Stop to hit a metric. If removing the synchronous round trip requires a changed delivery contract, keep that candidate opt-in in a scratch fixture and park default adoption pending explicit owner approval; complete the rest of the campaign. Fold applicable USR-169 conformance into this work, close the ticket through the todo CLI only if its full independent acceptance holds.
- **Prescribed — standards and disk:** preserve actual standards selection and per-session/agent notice suppression; compile or cache derived metadata only with complete invalidation and a correctness oracle. Never replace completion gate checks with advisory hooks. Disk pressure retains the fresh writable-volume `statvfs` check, 16 GiB threshold, 30-minute per-host notice claim, scoped-worker suppression, locking/ownership and recovery semantics; no cleanup performed by the hook and no stale healthy cache.
- **Delegated:** choose exact native modules, cache representation, and whether to retain the shell launchers after measurement. Use the smallest reversible candidate, and require a positive, reproducible payoff before increasing complexity. XSH may be an isolated competing implementation after TFP-0 if it already supplies the needed runtime surface (same fixtures and parity); no new XSH feature campaign or dependency on the unfinished buildlib port. Do not force a port for its own sake.
- **Prescribed — non-goals:** no tool-output summarization/filtering, prompt-cache rewriting/auditing, token-count optimization, model/provider changes, instruction redesign, new browser or MCP replacement, unrelated buildlib work or harness upgrades. hookc's compactor and prefix estimator are interesting separate experiments, not raw-tool-latency work. Do not suppress output, diagnostics, stderr, required approvals or failures to make a benchmark faster.

### Baseline and preflight evidence

Source inventory at usr `8b0694f8d7b3c3db676fdd87bb9e47c02da0390c` (2026-12-04). Generated-model-policy CI passed ([run](https://github.com/joshuarli/usr/actions/runs/47408187029)); full Pi offline CI was still running at inspection. No clean whole-suite or native-host performance baseline established here. TFP-0 freezes the exact execution baseline, records existing reds and measures the loop before product edits.

| Boundary | Evidence and reuse/change |
| --- | --- |
| Claude | `dotfiles/base/.claude/settings.json`: PostToolUse disk pressure for Bash/Edit/Write, standards for write/edit tools, mail for every tool; mail also on UserPromptSubmit/Stop; disk pressure also SessionStart/PostToolUseFailure. Retain worktree and instruction hooks. |
| Codex | `dotfiles/base/.codex/config.toml:290-336`: disk and standards PostToolUse including apply_patch, instructions on SessionStart/SubagentStart, campaign closeout on Stop. Keep native hook trust/config semantics. |
| Devin | `dotfiles/base/.config/devin/config.json` and `hooks/pi-bridge-guard.py`: PreToolUse covers exec, write_to_process, mcp_call_tool and mcp names. Multiple command and MCP name fields, nested shell wrappers and shell lexical handling. It is a policy guard, not a shell sandbox. |
| Pi | `dotfiles/base/.pi/agent/extensions/git-execution-guard.js` runs in process; `disk-pressure.js` runs an advisory start check with a 2 s bound. Keep provider switches and native delegation. |
| Disk | `dotfiles/base/.local/bin/agent-disk-pressure:50-188`: direct statvfs and host-local notice state; Python interpreter launch on healthy and delegated no-op paths. |
| Standards | `tools/standards/standards.py:640-688`: reads actual edited files, loads standards and selects fresh matches; parsing/regex/file costs and repeated interpreter startup. |
| Mail | `dotfiles/base/.local/bin/agent-mail`: symlink resolution, shell commands, then Python. `tools/mail/mail.py:430-478`: every enrolled PostToolUse hook takes a local lock and calls the hub synchronously; reads can retry once with 30 s request timeout. The unconfigured path exits before client creation; measure separately. |
| Shell/launch | `dotfiles/base/.local/bin/bash`, `sh`, `.config/sh/config.sh`, `dotfiles/base/.local/lib/harness-shims/`: PATH traversal, environment source, exec and login/argument adaptations. Measure actual call sites (some harnesses may select an absolute shell and bypass these). Harness launch overhead is not per-tool overhead unless traced. |
| Existing foundation | `harnesses.json`, `tools/policy/`, `tools/sync/checks.py`, `tools/bench/`, `tools/experiment/`, `docs/development.md`, `docs/harness-lean.md`, `docs/mail.md`, `docs/agent-disk-pressure.md`; reuse check selection, scratch homes, benchmark/experiment conventions and native hook configuration. |

**Foundation probe (executed):** copied the actual Devin guard, verified its git blob SHA-1 `3c7c2607f6c5cbde3fe797203277f2c6adf61f9b`, and replayed seven stdin JSON cases with Python 3.13.5 in an isolated Linux x86_64 sandbox. All seven expected exit/stdout decisions passed: ordinary command, direct bridge invocation, wrapped shell invocation, harmless argument mention, MCP server spelling, shell-quoted concatenation and write_to_process text input. Specifically `pi-subagent-"bridge" status` is blocked by the existing guard while its raw command lacks the literal complete executable name. A simple substring gate would skip it. This proves the proposed gate must respect the reference's lexical and field semantics; it does not prove any future adapter safe. Preliminary process timings (5 measured alternating rounds per arm, one warmup, checked exit/output; wall ms, median and range): empty Python 694.7 (681.6–727.6), ordinary guard 682.9 (637.9–684.3), blocked guard 701.8 (639.9–788.2). This sandbox's process timings are not representative of the fleet (larger attempts timed out); no speedup or target judgment is inferred. GitHub access is via connector; local clone/whole-repo suites were unavailable. Run TFP-0 on real hosts before choosing a candidate or asserting a latency baseline.

**TFP-0 result (2026-12-04, macOS arm64, Python 3.15, busy host: `perf-gate-ready` 75 before the run).** `check --reference` covers 51 cases: 13 disk, 10 standards, 9 mail and 19 guard. It also runs an emulated Claude and Codex lifecycle (Bash, edit, failed command), and all of it passes in about 6 s. The reference hooks agree with every independently stated expectation, including the guard's quoted-concatenation block. `test_replay.py` (sync check `hook-fastpath`) shows that five gate mutants fail their checks: a wrong decision, a dropped notice claim, a no-op in place of work (rejected by both check and bench), a 250 ms delay (caught by `regressions()`) and an unaccounted hook command. Inventory: Claude, Codex and Devin/devin-free register subprocess hooks. Pi has two in-process extensions. OpenCode, OpenCode Go, Antigravity, Copilot, FX and Muse register none. Command Code, DeepSeek and the Pi bridge are disabled.

Busy-host baseline: 200 samples per arm, interleaved, from the uncommitted tree on `1ebdebf9`. Use it for ranking only, not as a gate.

| Arm | p50 ms | p95 ms | p99 ms | CPU p50 ms |
| --- | --- | --- | --- | --- |
| exec `true` / `sh -c true` | 4.8 / 8.7 | 9.0 / 18.3 | 9.8 / 23.0 | 1.5 / 3.3 |
| `python3 -I -S -c pass` | 16.3 | 28.3 | 31.6 | 8.8 |
| disk healthy (production) | 58.1 | 93.4 | 99.2 | 39.6 |
| standards no-match / announced repeat / first match | 72.1 / 74.6 / 69.3 | 82.1 / 129.3 / 82.1 | 88.2 / 144.6 / 90.3 | 51.6 / 53.5 / 52.1 |
| mail unconfigured / enrolled empty (1 hub request per call) | 98.9 / 118.0 | 116.0 / 129.0 | 119.4 / 137.1 | 70.7 / 81.7 |
| guard allow / block | 31.6 / 33.7 | 38.0 / 87.6 | 58.7 / 110.6 | 20.0 / 19.8 |

On this mix, Claude's ordinary Bash call pays disk plus mail, about 176 ms of hook wall time. An Edit pays disk, standards and mail, about 250 ms. Ranked bottlenecks, as median differences between arms:

1. Module import: mail 62 ms, standards 45 ms, disk 32 ms, against 11 ms of interpreter startup.
2. Mail session lookup: production never sets `AGENT_MAIL_SESSION`, so every mail hook runs `ps` and walks its ancestors, which took 34 ms in isolation. This is not counted in the rows above, which set the session.
3. The mail sh launcher: 24 ms.
4. The enrolled mail body (config, lock and a synchronous hub round trip): 19 ms.
5. Standards per-call rule parsing and selection: 11–14 ms.
6. The disk body: about 10 ms.

Known reds and gaps:

- An unreachable hub makes the mail hook exit 1 after a retried read. This is pinned as the reference behavior.
- Process count is not measured.
- The hub's CPU is excluded from the CPU column.
- The hookc row is unavailable: building third-party source requires a `laputa-systems` fork first.
- No Alpine/musl host was run.
- Native harness protocol is unverified; dispatch is emulated.
- No quiet-host timings exist yet. The perf gate is deferred.

**External comparator:** hookc `07c7fc3f5470f5fb64ce4912ba4d57f8f92da812` (MIT; [source](https://github.com/abhaymettu/hookc/tree/07c7fc3f5470f5fb64ce4912ba4d57f8f92da812), [Linux results](https://github.com/abhaymettu/hookc/blob/07c7fc3f5470f5fb64ce4912ba4d57f8f92da812/benchmarks/results-linux.md), [macOS results](https://github.com/abhaymettu/hookc/blob/07c7fc3f5470f5fb64ce4912ba4d57f8f92da812/benchmarks/results-macos.md)). Published no-match p50 ms: Linux Python 30.51, Node 45.45, bash+jq 6.65, hookc 1.008; macOS Python 18.5, Node 44.9, bash+jq 4.5, hookc 1.8. Its runner warms five times, then times 200 spawns per arm; its independent differential oracle, malformed input fallback and mutation testing are useful models. It gates one Claude event and selected string fields; matching calls still start the original interpreter. Upstream reported results, not measurements on usr hardware. Compare a matching, nonmatching and unsupported mix with equal semantics, not just its favorable synthetic row.

### Acceptance and implementation slices

Every `replay.py check` is offline, deterministic and fails on mismatches, missing mandatory cases or unaccounted skips. The runner and named modes are new in TFP-0; each later slice adds its cases to that interface, not another evaluator. Store sanitized fixture manifests and compact machine-readable results under the component's test/evidence paths; raw captures, large traces and benchmark scratch under ignored `.work/hook-fastpath/`. Pin source revisions, workload weights, input bytes, commands/flags, compiler/interpreter versions, architecture/libc, machine/load, fixture checksums and baseline identities in the results. Separate parity from performance: no optimization can buy a waived correctness test.

**TFP-0 — baseline, contracts and one executable journey.** Reuse the existing benchmark runner style; do not build a general framework. First inventory every enabled harness's supported lifecycle/API at the installed version using config and real protocol fixtures (including disabled harness exclusions); record native matchers, input/output shape, semantics, actual shell selection, lifecycle frequency and subprocess/network fan-out. Collect scrubbed real event shapes or versioned official/local fixtures when capture is unavailable. Sanitize secrets before persistence and retain semantic edge cases. Establish original-command oracle with independently checked expected behavior, including state/files and sequence, not just stdout. Run one scratch-home Claude/Codex-style local lifecycle with an ordinary Bash, edit and failed command, capturing the complete hook chain, command result and side effects; use the actual harness in a local scripted-provider fixture where possible, and label any emulation as such. Measure on macOS arm64 and available native Alpine/musl, with direct shell/exec and empty-hook baselines, stock installed shims, current hooks (enrolled/unconfigured mail with loopback fake hub) and pinned hookc where compatible. One row per meaningful event/class; include CPU, process count and wall p50/p95/p99. Instrument separate profile runs to apportion process startup, JSON, file parsing, locks, shell work, transport and harness overhead. Validate the gate with intentionally wrong result, missing side effect, no-op timed in place of real work and intentional delay; each must fail the appropriate check. Exit: reference fixtures all valid, baseline table with known reds, loop timings and first ranked bottlenecks; `check --reference` and `bench --reference` run from scratch and produce reproducible structured output. Register the new behavioral tests in sync checks (not timing in noisy CI). If a required host is absent, retain that row as unavailable; don't block offline functional work.

**TFP-1 — native dispatcher and disk pilot.** Implement the smallest release-mode native executable/interface sufficient for the disk pilot; initially explicit harness/event arguments, not dynamic plugin loading. The reference oracle and native adapter must agree on no output/notice, suppression, boundaries, state recovery, concurrent single-claim behavior, malformed input and real status command. Run the existing `python3 -I dotfiles/disk-pressure-test.py` and `node dotfiles/pi-disk-pressure-test.mjs` plus the shared disk replay. Test equivalent emitted hook JSON and state with real scratch files and controlled statvfs counters, including healthy no-state-creation, insufficient space, recovery, locks and symlinks. Verify the actual production-style hook command against the native binary in a disposable home with a forced missing/corrupt binary fallback, one real local tool lifecycle and no Python spawn on a healthy native path. Freeze adapter and module ownership after the pilot; the parent alone integrates shared files. Acceptance is parity and completed work, not speed yet.

**TFP-2 — standards.** Compare the reference's selected standards and first notification, repeated edits, concurrent sessions, nested agent identity, absolute/relative/multiple paths, apply_patch variants, changed file contents, cache invalidation on rules/generation/upgrade and malformed events. Compile trigger metadata off the hot path if warranted; retain canonical standards as source of truth and do not parse Markdown on every no-op. Keep `standards select/explain/check/gate` behavior and CLI; avoid a wholesale port when a safe prefilter or reusable selector wins. Existing `python3 -I tools/standards/test_standards.py` plus differential replay must pass; no false-negative notice or stale metadata, no weakened gate.

**TFP-3 — Devin guard.** Port or conservatively short-circuit the actual guard, not hookc's example predicate. Replay command, text_input, bytes_input, tool_name and MCP identity variants; direct/wrapped commands, quotes, escaping, assignments, options, separators, nested shells, Unicode and malformed JSON. Include harmless bridge mentions and all previously allowed cases. A fallback for cases beyond native proof runs the original byte-for-byte; tests include an intentionally unsound raw-substring gate and fail it. Differential output, deny/allow and exit behavior must match the existing reference; do not claim it is a sandbox or silently fix unrelated guard semantics. Report any genuine pre-existing guard gaps separately and fix in a separately justified change/test, not as a hidden optimization.

**TFP-4 — mail.** Measure unconfigured/enrolled/no-mail/mail-ready/ask/Stop, same-host and loopback delayed/unreachable server, repeated and concurrent calls. Profile startup, client auth and identity lookup, lock hold time, server request count, TCP reuse and polling. Try cheapest no-config fast path first, then reuse existing MCP poll/notification path or bounded local IPC/cache where the protocol permits; preserve existing hub/CLI/MCP wire and persistent state formats or provide a versioned migration and rollback proof. Check multiple hosts/sessions, stale/in-flight/duplicate/out-of-order delivery, crashes between fetch/output/cursor update, independent pending --ack, retries and cancellation, unanswered-ask Stop behavior and process restart. Include a test that a message arriving at a tool boundary is not silently missed; retain synchronous fallback if correctness is not established. Require `python3 -m unittest discover -s tools/mail`, `python3 -I tools/sync/test_mail_mcp.py` and mail replay. No live tailnet/hub enrollment, credential reads or real mailbox mutations. Network must be fixture-local. A background path is scoped, bounded, cancellable, and only considered with measured benefit; no new default service just to improve a row.

**TFP-5 — actual local execution.** Trace harness shell selection and wrappers before changes. Bench trivial external command, shell builtin, short git/rg/fd search, small file read/write/patch, failure and pipeline, direct argv vs shell, repeat commands and 1/4/16/64 lanes. Separate tool work from process overhead, track shell invocations/exec and environment initialization. If a hot shim is demonstrated, remove redundant lookup/spawn/config work without changing login flags, quoting/argv, cwd, exported variables, signal/exit/TTY, PATH or Alpine no-bash fallback. Preserve POSIX sh and native harness launch behavior; don't substitute tools by matching arbitrary command strings. If no measurable shim overhead, leave it alone and retain the evidence. Run `python3 -I dotfiles/harness-lean-test.py` plus applicable shell shim tests and shellcheck on modified sh files. No shell semantic regressions.

**TFP-6 — integration and hardening.** Keep actual supported native boundaries. Claude and Codex are first-class external-hook adapters; Devin is a first-class policy guard; Pi keeps its in-process path unless a profile proves it needs change. Check enabled OpenCode, Antigravity, Copilot, FX, Muse and any configured native harness at the pinned installed version, with support classified as native fast path, existing fallback, not applicable, or unverified (reason and reproduction). Never claim support solely from registration or similar tool names. Disabled Command Code, DeepSeek and Pi bridge remain disabled; toggles must not create new callers. Pin adapters to verified protocol contracts, preserve hook order/output composition, explicit unsupported fallback, native permissions, child ceilings and provider config. Test unknown/duplicate fields, invalid UTF-8/JSON, large and deeply nested payloads, timeouts, cancel, interrupted writes, missing binary and version mismatch, no orphan process/file descriptor, bounded memory/queues and no leaks; use independent generated adversarial fixtures and targeted mutants that break fallbacks, suppress notices, change exit/status, drop messages or bypass guard. Every named mutant must be rejected by tests. Verify fresh install, upgrade, unchanged resync, failure/retry, uninstall ownership and rollback in scratch homes via existing sync mechanisms; add native binary build and verified acquisition through owned tooling, not an ad-hoc updater. Do not require Rust, Python or network beyond existing fallback needs at routine native runtime. Run the affected check registry, `make check-generated` and whole `make test` at integration milestone; record prior unrelated failures rather than masking them.

**TFP-7 — hillclimb and shootout.** Measure reference vs candidate vs comparable hookc gate vs direct native no-hook baseline on identical workloads; include tuned Python with existing flags, appropriate POSIX shell/jaq arm where semantically equivalent and in-process native harness arm. No comparison where hookc cannot perform the same work; label such rows not applicable. Measure cold process and warm filesystem/cache separately, realistic event distributions from TFP-0 plus individually reported match/no-match/fallback/error and large-payload classes. Use fixed seeds, randomized or alternated arms, 5+ independent paired rounds of >=200 completed invocations per low-latency arm, enough completed samples for tail quantiles (report sample count and uncertainty; at least 1,000 for p99), p50/p95/p99, median CPU, throughput, spawns, memory and I/O. 1/4/16/64 lanes each run a bounded mixed workload with successful completions counted; separate startup from steady state and ensure the load generator is not the bottleneck. Use `perf-gate-ready`, own CPU-slot limits and interleaved ratios; busy-host observations never clear absolute latency gates. Profile outside timed runs. Reject disabled work, status/error fast failures, shifted unmeasured work and favorable fixture selection. Use existing `experiment` where applicable; one attributable change per candidate, retain only reproducible wins outside measurement noise. Stop at targets or measured diminishing returns (three distinct failed hypotheses against the same bottleneck, with cause/next condition); no permanent daemon unless the local subprocess floor is a material demonstrated limiter.

**TFP-8 — closeout.** Apply `ultrareview`, fix campaign-caused P1/P2 findings, repeat parity and full local tests, check-generated, lint and affected checks; keep pre-existing reds explicitly tracked. Review any new dependencies, notices, executable provenance, configuration and rollback. Audit all callers and only delete superseded hot-path wrappers when every retained caller has accepted coverage and an equivalent fallback exists; keep needed reference oracle code as test-only or preserved production fallback. Record native-host results and limitations, exact accepted revision and rollout/rollback commands in the campaign State and relevant component docs; retire only campaign-owned reviewed worktrees. Cutover is repository-only, with real-home activation left to the owner. No victory claim for unsupported, skipped or synthetic-only environments.

### Targets and hard gates

Targets are provisional engineering budgets on quiet native hosts, **not achieved measurements**. Freeze measured workload weights and scope in TFP-0 before optimization; don't move thresholds to make a candidate pass. Gate relative improvement per host against its own baseline, never across machines. Report direct process-spawn floor if an absolute target cannot physically be met. Maintain per-case parity and no regression even when the weighted mix improves.

| Measure (production-shaped offline replay) | Acceptance |
| --- | --- |
| Functional differential | 100% of required observable cases, status/result/state and policy invariants; zero lost/duplicated side effects or unclassified skips. Native vs fallback and original both checked. |
| In-process eligible no-op | p50 <= 100 us additional handler time; do not convert an existing in-process no-op to a subprocess. |
| Native subprocess eligible no-op | p50 <= 2 ms, p99 <= 5 ms, measured end-to-end including spawn and harness command wrapper; if the direct spawn floor exceeds budget, report both raw and incremental values, retain parity and relative gate rather than claiming the absolute target. |
| Healthy disk check | p50 <= 2 ms including spawn, no interpreter, no external command or lock/state creation on healthy/no-prior-notice path. |
| Ordinary mail no-op (healthy, enrolled steady state) | target zero synchronous hub requests per tool call; zero network when unconfigured. Measure normal and degraded paths separately; exact Stop and freshness/cursor/delivery correctness mandatory. If exact contract prevents target, explicitly park that target and retain verified safe path; no weakened delivery. |
| Aggregate hook overhead | target >= 90% reduction in median local hook overhead on frozen ordinary event mix; report both absolute times and whole call latency, not 90% of total model turn. Require >= 80% reduction in total process-tree CPU for native no-op-heavy workload or demonstrate the different limiting resource. |
| Mixed useful tool calls | target >= 2x throughput for hook-dominated replay at 4/16 lanes if baseline apportionment permits; report Amdahl bound and each lane's p50/p95/p99 and completions. No throughput claim on heavy commands where tool execution dominates. |
| Regression guard | matched/unsupported/fallback work and normal tools: no reproducible >5% or >1 ms (whichever larger) p50/p95 regression, no >10% p99 regression beyond noise; no new unbounded queues/threads/processes or network on non-mail paths. Any exception is a rejected candidate, not an averaged-away loss. |
| Hookc comparable gate | meet or beat its p50/p95 in equivalent no-match workload within measured noise, and disclose matching/fallback tax. Failure to beat a simpler equivalent comparator requires a concrete explanation or keeping the simpler implementation. |

The first slice sets baseline measurement loop times; target narrow conformance command < 60 s on an unloaded developer host, narrow affected checks in minutes, full suite only at milestones. Bench is separate from normal unit CI. If no safe candidate meets an aspirational speed threshold, retain independently verified improvements, mark target unmet with concrete bottleneck and stop; never report a skipped gate as passing. A genuine correctness or policy failure stops integration. Use `root-cause` before retry; after three failed focused attempts, park that item with branch, cause, reproduction and retry condition. Parent runs steering checkpoint after each accepted slice. Fix obvious campaign-caused policy/data-loss defects immediately; fix unrelated hot-path defects only if reproduced and blocking acceptance, in separate commits; defer others through todo.

### Needs environment

- **Native timings and artifact execution:** macOS arm64 (the actual M1 Max), Alpine/musl x86_64 and arm64 where available. Run `perf-gate-ready` then `python3 -I tools/hook-fastpath/replay.py bench --compare --gate` on each native host; emulation and generic Linux sandbox are functional observations only. Missing native timing is a parked platform claim, not a passing performance gate.
- **Actual harness protocol:** run `python3 -I tools/hook-fastpath/replay.py check --harness NAME --native` against the installed version in isolated config with deterministic local provider/transport where available. For harnesses that cannot use local fixtures, mark native runtime integration unverified; no provider credits, logins or deployment authorized here. Capture version and exact command; unsupported schemas must continue the legacy path.
- **Mail remote transport:** local loopback latency/loss and two isolated fixture clients are mandatory; actual tailnet hub latency and live notification behavior need separately authorized environment. Run the same mail replay against an explicitly disposable hub; do not touch enrolled live identities.

### Execution authority and non-goals

The owner's request authorizes committing this plan and setting immediate priority, not running real-home sync, host setup/reset, deploying services, changing live accounts/credentials, modifying third-party repositories or activating native hooks on actual machines. When an executor resumes this roadmap, implement and test in repo-owned scratch homes/worktrees only under the normal repo authority; use pinned owned dependency acquisition for explicit builds and fixture-local services. Parent integrates disjoint lanes and records bounded results; no force push, provider spending, shared bridge activation, or destructive cleanup. Keep legacy execution selectable through a tested repository/config revert or documented explicit fallback; rollback does not delete user state, mailbox data or harness registrations. Do not make default behavior weaker to hit speed targets. Actual host activation and any delivery/permission contract changes are outside this grant. Broad compatibility means supported behavior and explicit fallback, not every harness receives the same optimization.

## Campaign: Buildlib-powered sync

### State

- **Goal:** make `sync` a buildlib application. buildlib owns execution and artifact machinery (DAG, locks, verified acquisition, archives, binary inspection); usr keeps workstation declarations, home activation, ownership, migrations, uninstall, host setup, and harness configuration.
- **Owner decision (2026-12-04):** the bootstrap requires only POSIX `sh` plus the download tools buildlib's bootstrap names. It fetches the pinned python-build CPython 3.15 and the buildlib wheel; there is no host-Python path and no vendored bootstrap subset of buildlib.
- **Slice 1 (bootstrap):** `sync` and the Alpine provisioner run through a verbatim copy of buildlib `v0.7.0` `bootstrap/`. Deleted: `tools/sync/bootstrap.sh`, the vendored `dag.py`, the installer's wheel fetcher, and the host interpreter probe. `bootstrap/python.lock` is the only buildlib pin. Contract change: the first command on a host with an empty runner cache needs the network, including `plan`, `doctor`, and `links`.
- **Slice 2 (musl only):** sync's runner is musl-linked, so the `uv python` fallback, the musl loader probe, and the musl-less default-tool filter were deleted. Existing `uv-python` installs stay claimed for uninstall and migration. The Alpine provisioner and `host/setup.sh` now treat a host as edge by its repositories, because edge reports `VERSION_ID=3.25.0` right after a stable release; the VM journey passes with that fix.
- **Slice 3 (verified acquisition):** the release download shared by `zig` and `node-build` uses `buildlib.locks.fetch_input`: streamed, size and digest verified, atomically published. Zig now also enforces the locked archive size. No buildlib change was needed; `fetch_input` ships in `v0.7.0`. Measurement (2026-12-03, busy host, 5 interleaved pairs, real GitHub download into a fresh home): cold zig install peak RSS fell from 176 to 88 MB, because the 51 MB archive is no longer buffered whole; CPU time was unchanged at about 19 s (extraction and the compile smoke dominate); warm installs were unchanged at 65 MB and 4.9 s CPU; wall time stayed within network noise.
- **Slice 4 (observation):** `Installer.observe_locked` returns one `LockedObservation` per buildlib-locked tool: target, locked record, the cached program directory from `buildlib.tools.cached` (no network), and a state of `current`, `usable` (another installation still runs; kept until the locked one installs), or `missing`, with the repair. The install paths' current check, the keep-and-retry fallback, and the plan/doctor probe in `main.installed` all read it; a `LockedActivation` table is the one place that names each tool's launchers, state record, and `current` home. Plan previously judged these tools by an executable launcher alone, so a lock bump stayed "installed" until apply; it now reports the tool to apply and doctor fails. On this Mac every locked tool observed current, and `sync plan` CPU time was unchanged within noise (5 interleaved pairs). Zig keeps its own release-tree activation and is not in the table.
- **Slice 5 (done, 2026-12-04):** `ffmpeg_runtime.library_identity` reads SONAMEs with `buildlib.elf.soname` (buildlib `v0.8.0`) and install names with `buildlib.macho.dylib_id`. Every archive extraction in sync (the installer's tar and zip paths, the FFmpeg runtime, and Pi releases) goes through `buildlib.archive.extract` (buildlib PR 75, `v0.10.0`), and usr runs on the `v0.10.0` bootstrap. The FFmpeg runtime layout (top directory, duplicates, size cap, sibling-only `lib/` links, no hardlinks) and the Pi layout (`node_modules/` only, no duplicates or hardlinks, single-hop links to files) stay in usr as `accept` rules that see every member before anything is written. buildlib also refuses any member written below an earlier symlink member, a rule all three usr extractors already applied. Because sync installs Pi on the buildlib runner, `test_release_install.py` and `test_offline.py` now run there too; `pi_release` imports `buildlib.archive` inside `install`, because the Pi and Claude workers import it on the host `python3`. The agent-browser skill reader and the ctrs guest unpack (system `tar`, for its sparse 1 TiB member) are filtered reads, not extractors, and are unchanged.
- **Coordination:** another lane runs buildlib's offline mise performance campaign. Slices 3 to 5 add buildlib APIs; land each as a small buildlib PR with a demonstrated caller, and use usr's `make bench` journeys (under that campaign's controlled environment) as the consumer workload.

### Remaining sequence and acceptance

- **Follow-up:** a second `elf.soname()` caller, ffmpeg-build's `readelf` parsing, belongs to that repository.
- **Not planned:** shared activation or recovery machinery. Revisit only after slices 3 to 5 expose a concrete common contract.


## Campaign: Pi build

### State

- **Goal:** move Pi producer inputs and archives to `pi-build`, preserve full runtime behavior through pinned releases, then deliver explicit `headless-usr` selection.
- **Accepted:** `usr` `cc4963d` (USR-39), `2639eef` (USR-41), `8101cc4` (USR-45), `366fca1` (USR-42/46), `ed3efa0` (supported developer test loader), `f8f99c3` (USR-40/44), `f90d6be` (proven pre-admission model-loss race), `292eaa4` (staged consumer), `f1fd64c` (extracted SDK/broker protocol probes), `1e8b38f` (probe intercom shutdown), `a70a142` (full-profile cutover: sync consumes the pin; vendored tree and old workflows retired), `a227122`/`91bf143`/`50891ba` (cold-cache, macOS path and pinned-Node CI fixes). `pi-build` `9dd4c4c` (preserved sources and old archives), `46885cc` (locked darwin builder), `32694f0`..`db041e6` (pinned toolchain, native Linux locks, CI build/musl/release workflow, provenance merge).
- **Re-released:** the pin now names `pi-build` `release-a17c28f2ebaaac32e8cd1dfb66baa4c1d725a800` (shared build-repository format, `.tar.xz` archives, version 1.5.0). The text below records the earlier `full-1.5.0-1` release.
- **Released:** `pi-build` `full-1.5.0-1` (immutable) at builder `db041e61c504dce53483db1aca69cda53a313312`; provenance `a05f7c03…`. All three archives were repeat-built byte-identically on native runners, Linux archives loaded under Alpine musl Node, the local darwin rebuild matched CI bytes, and independently downloaded assets matched the candidate.
- **Next:** headless work is filed as `pi-build` TODO PIB-1..5 (profile plumbing first). An upgrade simulation from `c05fb47` migrated launcher, bridge and intercom loader, kept the old runtime working when the download was blocked, and passed the bridge suite (76) on the migrated closure. The campaign worktrees are retired.
- **CI:** `Verify Pi offline setup and bridge` passes every Pi suite on both Linux runners; the job still fails in `sh sync check` on the pre-existing `tools/decide` orchestrate-contract test. On macOS, the whole-sync test segfaults (-11) in sync bootstrap after re-signing `jaq`, as it did before the cutover; the same test passes on a local macOS ARM64 host.
- **Parked proof:** live-account entitlement, Linux runs of the `usr` SDK/intercom protocol probes (only the builder loader check ran under glibc and musl), headless acceptance. Headless now reaches the provider and fails correctly: a scoped scout SDK child launches and receives the upstream `429 FreeUsageLimitError`. Free Zen is gated to genuine opencode clients by User-Agent, so the pins moved to `opencode-go/muse-spark-1.3-contributor` (scout/mechanic); a full acceptance proof remains unverified. Performance timing gate deferred while host swap exceeds the gate. No target or release is counted as passed from a skip.

### Authority and execution

The owner's execution grant authorizes implementation, dependency acquisition for explicit maintainer builds, related CI, direct default-branch commits/pushes and verified versioned Pi releases. It supersedes this document's former review-only boundary. The existing empty `/Users/josh/d/pi-build` checkout had no origin. Authenticated access confirmed `joshuarli/pi-build`; its configured SSH origin now hosts `main`.

Use disposable homes and checkouts under each repository's ignored `.work/`. Preserve real credentials, active runtimes, unrelated work and Git history. The owner requires native lanes at expert tier or below because bridge provider quota is exhausted. No bridge delegation or god lane is authorized for this campaign. The coordinator integrates, commits, pushes and owns worktree disposal. Allowance writes remain serial. USR-32/38/43/47/48 are not prerequisites and remain open.

### Decisions

- `pi-build` owns upstream identities, snapshots, local patches, production/build locks, tool pins, packaging, licenses, provenance and archives. `usr` retains first-party bridge code, harness configuration, consumer pins, installation and registration.
- `headless-usr` is the committed default as of 2026-11-13 (owner-granted). `full` remains available by pin selection and preserves bare interactive `pi`. One closure is installed either way.
- Preserve current versions and provider behavior during the ownership move. Optimize only after accepted full parity, one measured dependency group per slice.
- Maintainer dependency installation is permitted. Routine Pi setup/runtime may fetch pinned release assets only, with a digest-addressed cache and no fetch for an unchanged valid installation. No npm/npx, registry resolution, `pi install/update` or automatic catalog/package updates. Provider requests remain permitted.
- Node is a separate prerequisite: supported pin 26.14.0, effective minimum 26.12.0. Muse still requires a separately installed executable and login. Use isolated Node for campaign checks.
- Preserve exact tier/model/effort pins, typed descendant ceilings, depth 2, Command Code leaves, owned worktrees, durable leases, result identity and same-scope continuation. Legacy admitted sessions retain their pins.

### Artifact contract

The agreed consumer pin has `schema: 1`, `release_url`, `builder_revision`, `profile`, `version`, `provenance_sha256` and `targets`. Each target binds `archive`, `sha256` and `bytes`. Archives are `pi-<profile>-<version>-<rust triple>.tar.xz` (earlier `full-1.5.0-1` used `<target>-<profile>.tar.gz`) with a single `node_modules/` closure. Targets are keyed `darwin-arm64`, `linux-x64` and `linux-arm64` and map to `aarch64-apple-darwin`, `x86_64-unknown-linux-musl` and `aarch64-unknown-linux-musl`, including advertised Linux musl behavior.

Release assets include `SHA256SUMS` and `provenance.json`. The latter repeats schema, builder revision and target records containing target/profile/archive/hash/size. Its exact bytes must match the committed provenance digest. Downloaded checksums must agree with the pin. Tags locate assets; they never replace committed digest authority. Never resolve latest.

The staged consumer is `tools/sync/pi_release.py`; its acceptance command is `TMPDIR="$PWD/.work/tmp" python3 -I tools/pi/test_release_install.py`. Routine sync uses it with `tools/pi/runtime.pin.json`. It retains verified generations and switches one selection symlink that the launcher and bridge both follow. The previous vendored prefix at `share/pi` is preserved for explicit removal, not adopted. Rollback is a revert of the pin commit; the earlier generation or its immutable release remains available.

### Current baseline

Rechecked source inventories: subagents `52e68e9ef0e563d5c97b28519f9999f1b5fbbbea`, intercom Pi `62ba6985fe77d0f966563d5efd74c47d1c475b83`, intercom core `8316cbab548f422ad11c78ed887fabeef94817c1`, Muse adapter `b83e605e5675429e9d4aaccf13bd73e76575c22c`. Pi is 1.5.0. No opportunistic upgrade is included.

Remeasured current archives by compressed file length and the sum of tar regular-member sizes:

| Target | Compressed bytes | Logical regular-file bytes |
| --- | ---: | ---: |
| darwin-arm64 | 36,958,539 | 155,659,928 |
| linux-x64 | 37,255,814 | 155,887,824 |
| linux-arm64 | 36,887,599 | 155,228,388 |

Total compressed baseline: 111,101,952 bytes. Symlink targets are not counted twice. No accepted headless delta exists.

### Remaining sequence and acceptance

1. **A3 prerequisite acceptance:** USR-40 must preserve previous-version node/npm/npx through failed upgrade and retry. USR-44 must recover a deleted stage with retained journal using exact inode/text ownership, and reject foreign replacements. Use installer, numbered links, main and scratch-home integration suites. Fresh source-preservation review is required for link recovery.
2. **P0-1 builder:** implement `make build`, `verify`, `repro` and `sizes` for all targets/profiles. Lock production and build inputs, preserve source/patch provenance and notices, distinguish source compilation from verified precompiled packages, normalize tar order/ownership/timestamps/compression. Two clean builds of identical inputs must hash identically. Repackaging an imported archive is a separate, narrower result.
3. **P0-2 consumer:** prove pinned acquisition, cache reuse, no-fetch unchanged install, missing/truncated/interrupted assets, wrong hash/size, unsafe paths/chained links, foreign and legacy prefix preservation, concurrent installers, switch failure/retry, upgrade and rollback with local HTTP fixtures. Bind both launcher and bridge to one closure. Preserve credentials and unrelated registrations.
4. **P1-1 exact candidate:** run the behavior matrix below against extracted candidate bytes, then repeat applicable proof against independently downloaded release bytes. Missing platforms or credentials remain unverified.
5. **P1-2 publication/cutover:** publish only the accepted full target set as an immutable versioned release. Commit `tools/pi/runtime.pin.json` and installer wiring together after independent download checks. Preserve a known previous pin and retrievable verified artifact for rollback. Only then remove old snapshots/archives and their live callers.
6. **P2 lifecycle:** repeat release-install, offline Pi, disposable-checkout bridge sync, Pi extensions and affected Claude/Pi/OpenCode registration suites. Prove install, unchanged resync, upgrade, failure, retry and rollback.
7. **P3 headless:** measure retained/reachable groups before editing; declare minimum byte saving and retained behaviors before each removal. Repeat loader/worker/Muse/intercom/platform/repeat-build proof per candidate. If no safe candidate meets its threshold, retain full and report optimization blocked.
8. **P4 closeout:** review changed scope, repair campaign-caused P1/P2 defects, reconcile tickets/docs, dispose only reviewed campaign-owned worktrees and report accepted commits, pins, releases, measured sizes and parked proof.

### Behavior matrix

| Boundary | Required proof |
| --- | --- |
| CLI/loader | Real CLI startup, install/update refusal, SDK module evaluation, resource reload and extension binding, including Muse |
| SDK/detached worker | Deterministic local provider/protocol fixtures covering approved routes/pre-admission fallback, exact ownership, spawn, cancellation with termination, resume, steer, restart recovery, duplicate-admission prevention and nesting ceilings |
| Muse | Registration and real host protocol against fixture; explicit missing executable/auth failures; account entitlement remains separate live proof |
| Network | Poison npm/npx and block package registries while permitting required local fixture/provider traffic |
| Platforms | Actual execution for all three targets and required libc variants; Ubuntu alone does not establish musl |
| Reproducibility | Two clean builds per target/profile/input set, identical SHA-256; state whether source build or repack |

### Cutover callers

Update or retire `tools/pi` tests, `tools/sync/checks.py`, old `vendor.py`/`build-runtime.sh`, Pi build/verify/Alpine workflows, sync/worker registration, the actual `/pi-update` SKILL.md and its SKILLS.md description, and current operator docs in the same cutover. `/pi-update` must build/verify/publish in the builder and bump the consumer only after compatibility proof. Routine sync consumes the existing pin.

Retain meaningful offline/runtime fixtures. Run `test_sync_bridge_offline.py` only in a disposable checkout. Audit all tracked references to retired paths; historical ticket/plan evidence is not a live caller. `git ls-files vendor/pi` must become empty only after durable provenance preservation and accepted replacement delivery. Never rewrite history to remove old blobs.

Extracted-runtime local proof commands use `node --import RUNTIME/node_modules/tsx/dist/loader.mjs` with `tools/pi/test_sdk_protocol.mjs RUNTIME` and `tools/pi/verify-extensions.mjs RUNTIME`. The separate `test_runtime_protocol.mjs RUNTIME [MUSE_EXECUTABLE]` probes the installed Muse host before any model turn. It does not establish account entitlement or close USR-50.

## Campaign: Runtime-independent worker bridge and FX

### State

**Owner decision, November 19, 2026: Pi stays.** FX is kept off the active path: production `ROOT_PLANS` route only to Codex, Command Code and Pi, which `test/policy.test.ts` pins, and `server.ts` builds the bridge without an FX adapter. The FX adapter, ACP supervisor, children controller and experiments stay in the tree, so the work can resume as FX develops. Remaining work is tracked in `TODO.md` as USR-87 through USR-93. The owner does not use FX's paid inference or FX as a top-level harness.

**Decision, November 19, 2026:** qualify FX's pinned native ACP interface inside the existing bridge as the next step toward replacing Pi headless workers. The current FX experiment does **not** satisfy worker parity. Keep Pi available until each required route and lifecycle contract has a qualified replacement.

- **Completed foundation:** runtime independence, optional Pi loading, core-only installation, shared state/owner/lease machinery, and the isolated `fx ask --json` experiment. Preserve the [runtime-independence evidence](verification/runtime-independence.md) and [original CLI spike evidence](verification/runtime-independence-fx.md); do not restart those campaigns.
- **Historical qualification:** native macOS ARM64 deterministic tools, successful continuation, owner controls, isolation probes and quota failover through the approved ladder. A Codex fallback success is not FX inference. No successful live FX task is established by the recorded evidence.
- **Phase 0 recovery and telemetry, November 19, 2026:** a receipt-verified deadline, cancellation, nonzero exit or quota stop now keeps the validated native session token. These outcomes report `timed_out`, `cancelled` or `failed` and resume through `worker_resume`. Missing or invalid receipts, mismatched native sessions, and changed pins or worktrees still block resumption. Each new FX admission persists `wallMs` and `maxSteps`. Admission and status report them as `run_deadline_ms` and `run_step_limit`. Records written before that report `null`. Evidence: `npm run test:fx` on Node 26.13.1 with deterministic fake FX executables.
- **Phase 0 step budgets:** over ACP, step exhaustion is distinguished. FX ends the prompt with `stopReason: "refused"` and logs `outcome_kind=step_limit`. The bridge reports this as `turn_limit` and continues without consuming an attempt. The CLI transport still cannot distinguish it: an empty `final_output` stays `unknown_or_interrupted`. The 15-minute/20-step pilot bounds and the 15-minute `wallMs` cap remain until a production budget is approved.
- **Phase 1 ACP leaf worker, November 19, 2026:** accepted with deterministic proof. `makeFxAdapter({ transport: "acp" })` runs `fx acp` under a detached supervisor (`src/fx-acp-supervisor.ts`):
  - It persists the native session ID at admission and verifies effective pins from `configOptions`.
  - Unexpected permission requests are denied, and the run is reported as blocked.
  - Stops send `session/cancel`, and termination is verified against a snapshot of FX's descendant tree. FX runs shell tools in their own process groups, so a group check alone is insufficient.
  - Resumption validates token, worktree, pins and saved configuration before attempt accounting or transition, through `preflightResume`. FX itself resumes a session for any `cwd`, so the bridge-side workspace binding is required.
- **ACP session-creation blocker resolved:** FX 0.0.17 returns `-32603 Failed to create session` whenever `fx acp --provider <name>` is given. This includes configured custom providers, which `--help` documents as accepted. Built-in providers without credentials fail differently, with `-32600`. Selecting the provider through private `settings.json` works. Reproduction: `fx acp --provider <configured>` followed by `initialize` and `session/new {cwd, mcpServers: []}`.
- **Phase 1 evidence:** `npm run spike:fx -- --local-acp` passes with the pinned 0.0.17 binary (`binary_sha256` in `experiment/fx/pin.json`) on macOS ARM64 and Node 26.13.1 against a loopback provider. It covers:
  - scout evidence, edit and parent check, owner correction with idempotent replay, and steering through interrupt-resume
  - interrupt after edit, deadline then resume, and cancellation during a writing tool (tool killed, no late write) then resume
  - failed-tool recovery, step limit then continuation, changed-configuration refusal, and a hostile read-only scout. The scout ran with committed `.fx.json` (full-access, `max_agent_steps: 0`) and `.mcp.json`: all five escape tools failed, and the ambient MCP server never started.
  - `npm run test:fx` adds binary-free ACP regressions for pin mismatch, permission denial, unverified termination and the preflight ordering.
- **Phase 1 limits:**
  - Steering remains interrupt-resume. The negotiated `_meta.fx.steer` live steering is not used, so delivery states are the bridge's existing pending/completed/failed.
  - A process that detaches and reparents after the descendant snapshot is not detected. This is lifecycle control, not an OS sandbox.
  - ACP is not wired into production routing.
- **FX 0.0.17 egress defect:** the built-in `web_fetch` cannot be prevented, so the bridge only detects it.
  - **Not prevented by permissions or mode:** it fetches public URLs under `"*": "deny"`, in both `auto` and `ask` modes, and without a client permission request. `web_fetch` rules match only exact canonical domains, so no rule denies every domain.
  - **Not prevented by hiding:** `tool_placement` removes it from the offered tools, yet a direct call still runs, and so does a call through the denied `toolbox`. FX refuses an ungranted MCP tool the same way, but not this built-in.
  - **Mitigation:** both web built-ins are hidden through `tool_placement`. The ACP supervisor stops a run on any `web_fetch`/`web_search` call, and the CLI transport rejects a result that used one. The fetch may already have happened.
  - **Consequence:** read-only FX tiers have a detected public-URL egress channel, not a prevented one. Reproduction: settings `{"permission": {"*": "deny"}}`, then a provider response calling `web_fetch` with `{"url": "https://example.com/"}`.
- **Phase 3 grant shape (probed):** client-supplied ACP MCP servers expose tools as `mcp_<server>_<tool>`. A per-tool `permission` allow offers and runs only that tool. An ungranted tool from the same server is refused before it reaches the server.
- **Phase 2 parked, November 19, 2026:** the one-time account recheck sent a single 1-token `deepseek-v4.1-flash` request to OpenCode Go. It returned HTTP 429 `GoUsageLimitError`: the monthly limit was reached, resetting in about 10 days. Only paid Extra Usage would continue, and binding decision 9 forbids buying access. No pilot jobs were admitted, so no fallback quota was spent. The live pilot now runs over ACP (`LIVE_TRANSPORT` in `experiment/fx/live-pilot.mjs`). Retry `npm run spike:fx -- --live opencode-go` after the reset. The Codex profile still lacks an FX-owned login. Its handoff is `FX_HOME=<usr>/.work/tmp/fx-live/fx-profile <usr>/.work/tmp/fx-spike/installed-home/.local/bin/fx login codex`, and it can prove lifecycle but not this gate.
- **Phase 4 controlled children, November 19, 2026:** accepted with deterministic proof. `makeFxAdapter({ delegation: { maxChildren, maxConcurrent } })` gives each ACP root a per-root controller (`src/fx-children-mcp.ts`). It is a client-supplied MCP server with only `spawn`, `status`, `wait`, `cancel`, `steer` and `resume`, granted per tool as `mcp_children_*`.
  - **Authority:** child pins are snapshotted at root admission from the bridge's own policy for `DELEGATION[tier]`, into `children.json` beside the root's FX home. They are never rewritten, so resumptions keep them. Any other argument (model, cwd, tools and so on) is refused before launch, as are unknown or stronger tiers and tiers without an FX route.
  - **Nesting:** children get no controller, so delegation stops at one generation.
  - **Ledger:** `children-ledger.json` records intents before launch. A replayed `intent_id` has one effect, and an uncertain spawn is recorded, never retried.
  - **Limits:** total and concurrent child counts are bounded, with at most one writing child at a time. A child's wall time is capped at its root's deadline.
  - **Process ownership:** child supervisors launch orphaned, through `src/fx-orphan-launcher.ts`, so the root's termination sweep cannot kill them. They are signaled only by verified process identity.
  - **Lease:** the root's worktree lease is held until every child has a verified terminal state, even after the root succeeds. Cancelling the root cancels its children. Status reports `children_active`.
  - **Steering:** steering a child requires a bound native session.
- **Phase 4 evidence:** `npm run spike:fx -- --local-acp` includes a real-binary root worker that spawns a scout child, then a writing worker child, and waits for each. An authority override is refused there. The root reruns the check, and the combined diff is in scope with both child receipts verified. `npm run test:fx` drives the real controller against a fake ACP runtime. It covers argument and tier refusals, intent replay, writer exclusion, the lease held after root success, steer/resume, and root cancellation reaching every child.
- **Phase 4 limits:** children share the root's worktree, and coordination is limited to one writer at a time. There is no OS containment. A root crash before its controller records an intent leaves nothing to reconcile; a crash after it leaves an `uncertain` entry, which keeps the lease until manual reconciliation.
- **Phase 5 platforms, November 19, 2026:** `npm run spike:fx -- --local-acp` passes against the pinned FX 0.0.17 binary with a loopback provider on three platforms. The run includes the children scenario.
  - **macOS ARM64:** native.
  - **Linux ARM64 musl:** native. Alpine 3.22 in an OrbStack container on Apple Silicon, run with `experiment/fx/linux.sh arm64`.
  - **Linux x86-64 musl:** emulated by the container runtime, run with `experiment/fx/linux.sh amd64`. That proves musl compatibility, not native x86-64 execution.
  - **Pins:** `experiment/fx/pin.json` is now per target, with archive and binary digests for the statically linked Linux assets. Node.js 26.13.1 comes from the checksum-pinned mirror artifact named in `tools/sync/installer.py`. Alpine also needs `libgcc`, `libstdc++`, `libatomic` (x86-64) and `bash`.
- **FX 0.0.17 shell defect on Alpine:** with busybox `ash` as `SHELL`, FX's shell tool fails every command with `shell snapshot unavailable (the login shell exited before reporting its state)`. With `bash` the same pilot passes. The qualified shell is pinned per target, and `makeFxAdapter` now requires an absolute `shell`.
- **Phase 5 long sessions (probed):** with a 4,500-token context window, FX compacted repeatedly and the prompt still reached `end_turn`. Compaction notes are written by extra calls to the admitted model and provider, so there is no route escape. Whether those calls are included in reported usage is unverified.
- **Phase 5 routes, parked:**
  - **Contributor Spark** (scout/medium, mechanic/high) is served by OpenCode Go. It waits for the same quota reset as Phase 2.
  - **Muse** speaks MSP and also serves ACP (`muse acp`). Its route is therefore not an FX provider configuration. Replacing it would mean either extracting the subscription transport or adding a Muse-native ACP executor, which reuses the ACP supervisor but needs a separate design decision plus an authenticated subscription and live quota.
  - **Devin SWE-2.1** has CLI authentication and a Free catalog on the Max plan, but its `low`/`medium`/`high` lanes still need a qualified executor.
  - Pi stays the executor for these routes.
- **Phase 3 research tools, parked:** this is an addition, not Pi parity: scoped Pi workers have no research tools today. It needs `pi-web-access` 0.48.0 in a pinned closure, through a pi-build release, plus separate search-provider credentials. The npm tarball's `gitHead` is `896d75bec55e316726db287a870eb166c4e3f40c`, not the `438e58be…` recorded above, so re-verify the source revision when packaging. The grant shape is already proven (see Phase 3 grant shape).
- **Phase 6, not started:** matched measurement needs live inference on the intended routes, blocked as in Phase 2. Promotion and retirement are owner decisions. The current verdict stays limited-go: FX over ACP is qualified deterministically for leaf workers and one-generation children on three platforms. It has no live-inference proof and no Spark, Muse or Devin replacement.
- **Next:** after the Go quota reset, run `npm run spike:fx -- --live opencode-go` for Phase 2, then the Spark cells. Decide whether to pursue Muse and Devin native ACP executors, or to keep Pi for those routes.
- **Current boundary:** FX remains experimental. Production routes, public names, ordinary schema-2 writes, experimental schema-3 readers/writes, installer defaults and provider entitlements are unchanged.

This is the authoritative remaining execution plan. The dated audit holds the comparison, pinned references and diagnostic evidence; earlier verification documents hold historical results.

### Charter and working rules

The owner requested an audit and replacement plan, then explicitly authorized integrating and committing that documentation directly to `usr`. This revision records that plan; runtime implementation and production promotion remain future work under their respective launch scope. The earlier CLI-only spike boundary is superseded for planning by the ACP sequence below.

Use the existing [campaign mechanics](../dotfiles/base/.agents/skills/orchestrate/references/campaigns.md) and [worktree lifecycle](../dotfiles/base/.agents/skills/orchestrate/SKILL.md#worktree-lifecycle). One writer owns shared bridge, policy, state and installer changes. Do not delegate through a modified admission/control path until qualified; use a known-good generation or bootstrap directly. Scratch homes, sessions and fixture repositories live under `.work/`, never the real home.

After each accepted slice, record the product improvement, evidence, remaining blocker and smallest useful next slice. At most two materially different repair attempts precede parking an unchanged failure with its cause and retry condition. An environment blocker parks only its dependent proof; an observed foundational defect blocks dependent implementation. Reuse evidence while its inputs remain valid. Keep Git as the change log and update Status instead of appending checkpoint narratives.

### Binding decisions

1. **Keep the shared bridge.** Retain admission, immutable route snapshots, leases, attempts, scope checks, acceptance-claim parsing, observation, owner journals and failover. The parent independently executes or verifies acceptance proof. Adapters own native execution, decoding, session identity and control; the bridge must not become a model loop.
2. **Preserve current policy.** Resolve `ROOT_PLANS` at admission and retain exact routes/pins in saved state. Only scout, mechanic and worker enter the bridge. Experts are native; top-level Antigravity, Command Code, OpenCode and Devin use native children. Claude Code, Codex and Pi parents use the bridge for lower tiers. Earlier campaign instructions about exclusive bridge experts and an Antigravity bridge adapter are obsolete. The [generated architecture](subagents.html) and typed policy are authoritative.
3. **Preserve external compatibility.** Keep `pi-subagent-bridge`, its MCP registration, `worker_*`, `.work/worker-bridge/`, owner v1, job IDs and receipts. An eventual `fx-subagent-bridge` alias/rename is a separate migration, not a second service or state store.
4. **Extend a small typed boundary.** Separate runtime, provider, model/effort, session and run. Add only the asynchronous admission, events and controls ACP needs. Use explicit wiring and discriminated capabilities, not a universal SDK wrapper or plugin framework. Unsupported operations fail before effects.
5. **Separate outcome and continuation identity.** Preserve a validated session after verified timeout/cancellation/failure without claiming success. Unknown termination, changed pins/worktrees or corrupt state block continuation and replay. Legacy readers do not invent missing budgets/identity or convert Pi sessions into FX sessions.
6. **Use native ACP first.** Keep the CLI pilot as a comparison fixture while qualifying ACP's native coding tools. Unrestricted FX fanout stays denied. Controlled children require the parent-bound controller and group-lifetime gates in Phase 4.
7. **Keep selection experimental.** Use explicit typed policy injection and private fixture state. Installing FX cannot reroute production; do not expose runtime/model overrides on public `worker_start`. Promotion is a distinct evidence-backed decision.
8. **Keep Pi and companions intact.** Core execution, inspection and installation must work without Pi imports, binaries or credentials. Optional Pi routes and historical readers remain supported. Cross-host coordination is [agent mail](mail.md); the bridge worker environment excludes admitting-parent authority. Worker retirement and whole-distribution removal are separate milestones.
9. **Preserve account semantics.** No paid-provider substitution, premium-tier change, credential scraping or client impersonation. Matching endpoints/model labels do not prove entitlement. Missing credentials/quota are blocked proof, not permission to buy Gateway access.
10. **Pin executable inputs.** Continue with FX 0.0.17 and verified artifact digests unless a recorded defect requires one explicit replacement release and requalification. Never follow `latest` or development HEAD. Disable upgrades only in private experiment configuration. Optional research MCP uses a pinned closure, with no runtime npm/npx resolution.

A demonstrated ACP limitation permits one bounded investigation of pinned libfx with an executable reproduction. The SDK supplies durable engines and controls, but its native backend requires host-provided coding tools; host callbacks do not automatically equip descendants, and published Linux native addons require glibc. Native-musl CLI proof is not SDK/WASM proof. Do not add Vercel infrastructure, a general coding-tool rewrite, a persistent daemon or two production transports without an accepted concrete need.

### Baseline and ownership

The audit inspected `usr` at `5657b60dc57c2d0e8acd1a50ff99fe8c1d55faaf`. Documentation integration refreshed to `41c91c0fff525226407c7f809015f6a29fc0154f`; intervening commits changed only skill/test guidance, leaving the audited bridge inputs unchanged. Refresh relevant inputs at the next launch.

| Input | Audited version / conclusion |
| --- | --- |
| Selected pi-build | `d2f544fdd3ecc54c3809b02cd4f2fd998a2576d7`, headless-usr |
| Latest pi-build inspected | `235d3be03fc03dec6f217a3d9a2ff71a6f200c98`; unchanged upstream snapshots/headless transformation, mainly packaging/release/test changes |
| Pi and extensions | Pi 1.5.0; pi-subagents 0.87.0; Muse 0.1.0; Devin 0.4.2 |
| FX release | 0.0.17, source `d1d4a883382daf8f2e7447dc361978312cf403d2`; newer development code is not released behavior |
| Proposed research dependency | pi-web-access 0.48.0, source `438e58be6307efb7cd539af3806757abe303aa0c`; standalone MCP needs no Pi runtime |

No release-pin update follows merely from a newer pi-build commit. The [audit baseline](verification/fx-subagent-parity-audit-2026-11-19.md#2-audited-baselines) gives pinned references and the full capability comparison.

| Owned surface | Responsibility |
| --- | --- |
| [FX adapter](../tools/pi-subagent-bridge/src/fx.ts), [process supervisor](../tools/pi-subagent-bridge/src/process-supervisor.ts) | Recover native identity independently of final JSON; support bidirectional ACP under owned-process supervision |
| [Lifecycle](../tools/pi-subagent-bridge/src/hybrid.ts), [session state](../tools/pi-subagent-bridge/src/session.ts), [owner controls](../tools/pi-subagent-bridge/src/owner.ts) | Async admission, actual budgets, correlated receipts and restart reconciliation |
| [Tier policy](../tools/pi-subagent-bridge/src/tier-policy.ts), [route policy](../tools/pi-subagent-bridge/src/policy.ts), [lease](../tools/pi-subagent-bridge/src/worktree-lease.ts) | Exact authority, controlled descendants, group quiescence before lease release |
| [Pi port](../tools/pi-subagent-bridge/src/pi-port.ts), [native delegation](../tools/pi-subagent-bridge/src/native-delegation.ts), [nested guard](../tools/pi-subagent-bridge/src/nested-guard.ts) | Behavioral oracles for continuation, controls and consumed nesting semantics |
| [FX runner](../tools/pi-subagent-bridge/experiment/fx/spike.mjs), [live pilot](../tools/pi-subagent-bridge/experiment/fx/live-pilot.mjs), [scripts](../tools/pi-subagent-bridge/package.json) | Real-binary fixtures, exact live-route comparisons and bounded measurement |
| [Installation](sync.md), [Pi integration](pi.md), [Agent mail](mail.md) | Core-only install, pinned optional closures and the mailbox transport |

Fresh audit tests: 24 FX fixtures passed and both recovery gaps reproduced, using Node 24.22.3 below the declared Node 26 minimum. These are diagnostics, not supported-toolchain acceptance. The no-Pi fixture stopped at owner-socket `listen EPERM`. A checksum-verified Linux x86-64 FX binary initialized ACP and rejected unsupported effort, then returned `-32603 Failed to create session`; the cause is unresolved. Neither result establishes ACP lifecycle or native-Alpine qualification.

### Remaining sequence

Phase 0 precedes Phase 1. Phases 2–4 need the accepted ACP lifecycle, but unavailable live access in Phase 2 need not block deterministic research/child work. Independent platform/provider investigation may proceed without concurrent writers on shared files. A route cannot be promoted before its required gates pass.

The scripts `test:core`, `test:no-pi`, `test:runtime-contract`, `test:fx`, `spike:fx` and `bench:runtime` already exist. Extend them rather than reimplementing completed scaffolding. Run package commands from `tools/pi-subagent-bridge`. ACP/child files and modes below are proposed; document their runnable commands with their implementation.

#### Phase 0 — Repair recovery and budgets

**Prerequisite:** supported Node/development tooling; owner-RPC cases additionally require Unix sockets. Unavailable sockets park that proof, not the direct lifecycle/supervisor repairs. **Owns:** FX/lifecycle/session fixtures and associated fixes.

Reproduce deadline and cancellation through the real shared lifecycle and supervisor with deterministic executables. Each leaves valid native identity, yet current resume refuses it. Preserve a validated continuation token independently of successful output after verified termination. Cover nonzero failure, corrupt/missing identity, changed scope/pins and unknown termination; retain attempts, steer budgets and no-replay behavior.

Persist/report effective wall and step limits at admission and observation. Distinguish timeout, step exhaustion/incomplete, cancellation, quota, task failure and unknown termination. Keep 15-minute/20-step pilot defaults separate from the admitted production budget. Missing legacy fields stay unknown.

**Exit evidence:** regressions fail before the fix and pass afterward on supported Node; `npm run test:fx` and targeted session cases pass; production policy output is unchanged. Run affected owner cases where sockets are available and record unavailable proof separately. Land fixes and regressions together. Reverify affected independence contracts rather than restarting completed work.

#### Phase 1 — One ACP worker through recovery

**Prerequisite:** Phase 0; resolve or reproduce the released-binary session-creation failure on a supported host. **Owns:** proposed ACP adapter, runtime-control boundary, process supervisor and experiment fixtures.

Run one FX process per worker over stdio ACP. The synchronous FX start interface and final-JSON supervisor cannot support this unchanged. Add async session admission, correlated events, prompt/cancel/load/resume and negotiated steering while retaining shared state, leases and owner receipts. Persist native identity as soon as admission is proven; never use newest-session or `last` discovery.

Use private HOME/configuration, fixed cwd and explicit MCP/tool grants. Validate saved provider/model/effort and controls on every continuation; saved settings can differ from launch overrides. Where possible, advertise only the admitted effort in route-specific metadata, and test retry request bodies. Hooks are observation, not enforcement. Disable helper model work or account for its route and usage.

Client-supplied MCP does not by itself exclude approved project MCP merging. Prove that ambient/project settings cannot widen access; stdio server commands use absolute managed paths. Do not enable full-access to suppress permission prompts: allow required operations explicitly and surface unexpected permission/input requests as blocked.

Preserve pending/delivered/dropped steering states; protocol acceptance is not model absorption. Replay cannot duplicate delivery. Verify cancellation and owned tool-process termination before continuation or lease release.

**Exit evidence:** a real pinned binary with a deterministic local provider completes edits, exact-session correction, cancel/resume, timeout/resume, failed-tool recovery and steering during a tool. Hostile read-only calls, changed pins, ambiguous termination and replay have discriminating outcomes. Extend `test:fx`, the FX runtime-contract selection and local spike runner. An unresolved session-creation error prevents accepting this slice.

#### Phase 2 — First live Pi-dependent replacement

**Prerequisite:** Phase 1 and authorized OpenCode Go access. **Owns:** live profile and paired evidence.

Start with `opencode-go/deepseek-v4.1-flash` at high effort. Compare Pi and FX through the same bridge, exact route, instructions and tool permissions: investigation, one-file repair, multi-file change and mandatory correction. Cap the batch at six new admissions and two corrections, with explicit wall/step bounds. Exercise pre-edit quota and post-edit failure separately.

Earlier Go runs proved auth, the session header and quota handling, not inference. The reported reset in roughly 14 days was historical; recheck account access once on the execution host. Park unavailable proof without repeated paid retries. The Codex profile may prove other lifecycle behavior but cannot discharge this Pi-dependent gate.

**Exit evidence:** actual FX inference and same-session correction produce useful work with independent parent checks. Exact model/provider/effort is supported by transport fixtures and available runtime evidence. Separate requested and completing backends; Codex fallback proves orchestration continuity only. Partial edits or uncertain termination never authorize another-model replay.

#### Phase 3 — Independent research tools

**Prerequisite:** Phase 1 for worker integration; packaging inspection can begin earlier. **Owns:** optional pinned MCP closure, explicit tool policy and evidence persistence.

Configured scoped Pi workers lack pi-web-access, so this is an explicit addition. Package standalone `pi-web-access-mcp` 0.48.0 through the existing managed dependency mechanism. Grant only `web_search`, `fetch_content`, `get_search_content` and `source_check` to approved roles; no Pi SDK, ambient extensions or runtime package download.

Use worker-private configuration/cache and separate search credentials. Standalone mode lacks Pi-login authentication and several Pi UI/generated-content features; recent-result memory disappears at process exit. Persist URLs, passages, retrieval times, errors and citations, or report expired handles explicitly. Coding subscriptions do not automatically entitle search; FX's Gateway/Exa built-in search does not establish search on custom subscription lanes.

**Exit evidence:** offline tests prove dependency isolation, grants, bounded output, cancellation and restart behavior. An authorized live search/fetch/citation task with usable resumed evidence establishes provider usefulness. Missing access is explicit and cannot silently select another billable model or expose another session's mailbox.

#### Phase 4 — Controlled child workers

**Prerequisite:** Phase 1 and root recovery/owner controls. **Owns:** minimal child controller, per-parent MCP, durable group accounting and lease changes.

Replace only the consumed pi-subagents contract: async spawn/status/wait/result, errors/usage, steer/cancel/resume and one nested generation. UI, missions, schedules, memory and generic workflows are outside this use case.

Derive parent identity, cwd, scope, provider policy and depth from trusted admission state. Do not expose unrestricted public `worker_start` to the model. Children use the immutable parent policy and equal-or-weaker typed lattice, including provider exceptions. Reject stronger tiers, alternate providers/models, new workspaces, broader tools/extensions and grandchildren before launch. Bound concurrency, inherited remaining time and work.

Keep children under the root lease with deliberate write coordination. Current release observes root termination; extend it to require every descendant capable of writing to be stopped. Persist child/run IDs and deduplicated spawn/control intents. Unknown spawn cannot authorize duplication. Root cancellation propagates to children and owned tools with verified termination; retained sessions support deliberate correction.

**Exit evidence:** a useful parent/child task passes independent combined-diff checks. Authority overrides fail before launch. Root completion/crash/cancel cannot release a writing group; restart/replay have one effect; no descendant escapes scope/accounting. These are authority and lifecycle controls, not an OS sandbox.

#### Phase 5 — Remaining routes, platforms and long sessions

**Prerequisite:** accepted lifecycle plus each route's required capabilities. **Owns:** transport tests, platform pins/install and context-pressure qualification.

Qualify Contributor Spark scout/medium and mechanic/high separately from DeepSeek. Muse requires authenticated SDK/`muse serve` subscription transport, parked tool calls, context/prefix handling, fork/continuation and cancellation. Devin SWE-2.1 requires CLI auth/catalog, three-variant effort mapping, reasoning replay and tool-result/error semantics. Native CLI/ACP custom protocols and headers do not automatically replace either adapter. Extract necessary transport behavior or qualify a native executor; retain Pi until an equivalent passes or the owner explicitly retires that route.

Qualify macOS ARM64, Linux x86-64 musl and Linux ARM64 musl with verified artifacts. Version output/ACP handshake on this audit host does not prove a native Alpine lifecycle. Test long context/compaction, restoration, auth refresh, research restart and descendant cleanup.

**Exit evidence:** every retained Pi-dependent route has a useful equivalent at its exact effort; each claimed platform passes lifecycle/install gates. A clean installation runs the required matrix with Pi imports/spawns/credentials trapped. Skipped core cases are not no-Pi proof. External consumers require their own available authorized environments.

#### Phase 6 — Measure, decide and retire dependencies

**Prerequisite:** required route/capability/platform cells for the intended rollout. **Owns:** matched measurement, promotion proposal, rollback and eventual packaging changes.

Measure accepted tasks through the same bridge with matched model/effort/tools and interleaved runs. Record cold/warm overhead, accepted-task time, full process-tree peak memory, installed bytes, usage, failure rates and recovery. Include Node, tools and research/child sidecars. Unknown usage stays unknown. A native binary size versus a compressed Pi archive proves no resource advantage.

Recommend one-route-at-a-time promotion with rollback to the retained adapter. Remove Pi execution dependencies only when required lanes are replaced or explicitly retired. Migrate any remaining distribution consumers separately before uninstalling the distribution. Historical Pi sessions remain inspectable under their original identity.

**Exit evidence:** the intended no-Pi setup is useful, recoverable and compatible with real consumers; measured benefit justifies maintenance. Promotion/removal follow an accepted decision, not a handshake or executable rename.

### Acceptance matrix

Extend existing behavior tests. Separate source support, fake-process proof, real-binary deterministic proof and live intended-provider proof.

| Contract | Required evidence |
| --- | --- |
| Admission/completion | Admitted is not complete; early output cannot hide a live process. Malformed, oversized, truncated or mismatched output never becomes success. |
| Ownership/replay | Reject stale generations/targets. Command IDs have one effect. Crash between intent and receipt stays uncertain; never cancel a reused PID. |
| Leases/descendants | Concurrent roots admit at most one writer per worktree. Unknown/writing descendants retain protection after root completion. Cancellation acknowledgement is insufficient. |
| Scope/acceptance | Preserve clean linked-worktree/base-HEAD checks; detect tracked, untracked, deleted, out-of-scope and HEAD-changing effects. Parent proof is independent; Git checks are not containment. |
| State/budgets | Legacy sessions stay readable; new records persist exact pins and effective bounds. Missing data stays unknown. No silent route/runtime conversion. |
| Continuation/steering | Exact session/worktree/pins, no overlapping turns or scope expansion, preserved attempt/steer accounting and truthful delivery states. |
| Failover | Only approved pre-edit provider-unavailability with verified termination advances along the admitted snapshot; task failure, partial writes and uncertainty do not. |
| Observation | Inspection/watch/campaign and owner reads do not start providers or mutate leases. Missing adapters do not break other history; retain explicit status advancement. |
| Independence | Core installation/public dispatch/non-Pi lifecycle use no Pi. Optional Pi qualification remains usable. Optional MCP closures are pinned without runtime dependency resolution. |
| FX isolation | Verify effective model/provider/effort, retries, saved settings and MCP/tool grants. No ambient widening, coordinator credentials or unrestricted fanout. |
| Read-only work | Attempt alternate writes/shell escapes in disposable fixtures. Distinguish prevention from detection; admit a tier only when required controls hold. |
| Interruption | Stop before response, during a write and after a write before persistence. Preserve identity and partial effects without duplicate work. |
| Consumers/platforms | Preserve CLI/MCP/owner v1 receipts and foreign registrations. Agentctl, agent mail and each native platform have distinct evidence. |

### Blocked proof and retry conditions

| Gate | Current evidence / retry condition |
| --- | --- |
| Supported contracts | Audit used Node 24; rerun affected fixtures on Node 26 with development tools. Reproduce the no-Pi owner case where Unix sockets are permitted. |
| ACP execution | Resolved on macOS ARM64: `-32603` comes from the `--provider` override; select the provider through private settings. Linux ACP still needs native execution proof. |
| Live account/model | Rechecked November 19, 2026: Go returned 429 `GoUsageLimitError` (monthly, about 10 days to reset); no FX-owned Codex login. Retry after the reset; use the printed login handoff, never unrelated client credentials. |
| Native platforms | ACP pilot passes natively on macOS ARM64 and Linux ARM64 musl (container), and on Linux x86-64 musl under emulation; native x86-64 hardware and a full Alpine install via the provisioner remain unproven. |
| External consumers | Agentctl peers were not exercised in this audit. Preserve local receipt/environment-scrubbing fixtures; integration needs the relevant checkout/authorized host. Agent mail is now the supported cross-host transport. |
| Provider retirement | Go Spark, Muse and Devin equivalents remain unqualified. DeepSeek/Codex success cannot clear them. |

Update a gate with exact revision, command, result and remaining limit. Do not repeat unchanged failures or broaden unrelated suites. Follow [development checks](development.md) and the affected contract tests.

### Verdict and stop conditions

**Current verdict: limited-go for the next bounded experiment; no Pi replacement claim.** Runtime independence and historical CLI qualification retain value. ACP is the recommended next transport, with a real session-creation blocker still to resolve.

A **go** recommendation requires lifecycle, isolation, exact-route task quality and platform evidence for its scope. A **limited-go** names excluded routes/capabilities/platforms. A **no-go** records the concrete defect or unacceptable implementation cost and preserves the neutral core and reproduction. Stop expanding the project merely to make FX win.

Provider economics, native harness policy, agent mail enrollment and real-home configuration remain outside this documentation change. Whole-distribution removal, broad renaming and deployment are distinct migrations. Use the [dated audit](verification/fx-subagent-parity-audit-2026-11-19.md), [bridge contract](../tools/pi-subagent-bridge/README.md) and pinned source when upstream behavior is uncertain.

## Later

- **Transfer the web-UI design method** (USR-73): on separate requests, apply `refactor-web-ui` to stats (with `refactor-dashboard-ui` owning metrics and trends; keep useful analytical charts), stuff (dependency visualization, catalog and forge workflows; keep canvas rendering and its performance invariants), and discover (search and research results, evidence and provenance hierarchy, mobile reading; invent no data relationships to fill a screen). After a second product, decide per rule whether it belongs in the shared skill, the Laputa component library, or a product test, and delete agentctl-specific rules. The agentctl redesign evidence is in agentctl `docs/ui/redesign.md`.
