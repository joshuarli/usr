# hook-fastpath

`replay.xsh` is the executable specification for per-tool-call hooks. It replays hook events against the reference (current) hooks in scratch homes under `.work/hook-fastpath/`.

```sh
sh tools/hook-fastpath/replay.sh check --reference   # offline conformance, about 6 s; exit 1 on any mismatch
sh tools/hook-fastpath/replay.sh check --slice disk  # the production command, with usr-hook installed and without
sh tools/hook-fastpath/replay.sh check --slice disk --disk-candidate /absolute/path/to/candidate
sh tools/hook-fastpath/replay.sh check --real-disk # production XSH and Rust on real counters in scratch homes
sh tools/hook-fastpath/replay.sh check --real-disk --disk-candidate /absolute/path/to/compiled-agent-disk-pressure
sh tools/hook-fastpath/replay.sh check --all         # every component slice
sh tools/hook-fastpath/replay.sh check --slice shell # shell shim conformance, about 13 s
sh tools/hook-fastpath/replay.sh bench --reference   # validated timings: JSON on stdout, table on stderr
sh tools/hook-fastpath/tests/test.sh                 # reference passes; broken hooks fail
```

## check

- **Inventory.** Reads every switch in `harnesses.json` and every hook registered in the Claude, Codex and Devin configs. An unknown harness, or a hook command not assigned to a component, fails the check. Session-lifecycle hooks (instructions, worktrees, Codex closeout) are listed as `session` and are not replayed.
- **Cases.** Each case runs the exact production command string through `/bin/sh -c` with a scratch `HOME`, using the links that `sync` installs. The oracle checks the exit status, the parsed output, stderr, the exact set of files the hook leaves under the scratch home's state, cache and config directories, and the content of those files. For mail cases it also counts hub requests. Disk cases use controlled `statvfs` counters: a prelude replaces `os.statvfs`, then runs the unmodified tool. Mail cases talk to the real `agent-mail hub` on loopback through a counting relay.
- **Scratch cache.** Every case runs with `XSH_PREPARED_CACHE` set outside the scratch home (default `.work/tmp/standards-xsh-prepared`), because the XSH runtime stores prepared programs under `XDG_CACHE_HOME` on Linux and the state-file assertion would count them. The native shell-rule tests skip when `cargo --version` fails.
- **Journey.** A Claude-shaped and a Codex-shaped lifecycle each run an ordinary Bash command, an edit and a failed command, then dispatch the hooks the checked-in matchers select. The dispatch is **emulated**: hooks run sequentially, whereas Claude runs matching hooks in parallel.

`--reference` runs the reference hook commands (`reference_command()`): the XSH disk, standards, guard and mail launchers. Components with no reference implementation (`shellrule`, `resource`) have native-only cases (`Case.native_only`): the cases fixture the expected decisions, so `--reference` does not run them, `--slice shellrule` runs them against the fixture build, and the `missing-binary` variant expects silence. `--slice COMPONENT` and `--all` first require every registration of that component to use `native_command()`, then judge each case three ways: `native` (fixture build of [usr-hook](../usr-hook/README.md) linked, zero reference starts (the standards, guard, mail and disk launchers call `uname`) unless the case sets `fallback`), `missing-binary` (the command's own fallback), once `corrupt-binary` (a loud failure: nonzero exit, a diagnostic, no output or state change), and once `stale-reference` for disk, guard and mail (the installed reference is a behaviorally identical edit, so the binary must run it: one reference start and the reference's result). The journey runs with the native binary linked.

Claude Code and Codex run `resource` on `SessionStart`, `UserPromptSubmit` and every tool result without a tool matcher, so a session that polls a background command is warned too. Like `shellrule`, it needs a pinned and installed release that has the subcommand: an older binary exits 2 on it, which blocks tool calls.

`--disk-candidate` adds an opt-in candidate arm to the disk slice. The executable receives
`hook` and `HOOK_FASTPATH_AVAILABLE` exactly as the controlled `disk-reference` fixture does;
it is not installed or used by live hooks. The same disk cases judge its output, exit, stderr
and scratch state alongside Rust `usr-hook` and its missing-binary path. A scratch wrapper
records each candidate start and the check rejects a case unless it started exactly once.
The replay tests also reject a silent candidate and a dispatch that bypasses it. This compares
each arm to the fixture oracle, not byte-for-byte output between independently timed runs.

On Linux x86_64, an experimental `native-lex` package of `disk_reference.xsh`, linked using
an isolated XSH source archive at `12a649a200e8a8cb77ec49bccc9052f8781e2fd0`, passed
50 disk runs (including the Rust and fallback arms). The compiler reported 5 of 27 functions compiled: dispatch, disk
reading, eligibility and notification remained interpreted. The copied compiler binary's
SHA-256 was `b6561f7fc26bbd3faad618540c28ce640acc9774dc13c93e0e7a56ae4957c01b`;
its build revision was not independently attested. The resulting candidate's SHA-256 was
`b02184a86a75663315127f777216b381c945d1d6a1ce722835a1b5a5930180fc`. This is a hybrid functional probe, not
evidence of fully native compilation, production-hook qualification or a speedup. Reproduce
with a compatible `native-lex` and an isolated checkout of its matching XSH source:

```sh
mkdir -p "$PACKAGE"
XSH_MODULE_PATH="$PWD/tools/agent-disk-pressure/src" "$NATIVE_LEX" package tools/hook-fastpath/disk_reference.xsh "$PACKAGE"
(cd "$XSH_SOURCE" && XSH_NATIVE_PROGRAM="$PACKAGE" cargo build --offline --profile verification --features native-lex --bin native-program)
sh tools/hook-fastpath/replay.sh check --slice disk --disk-candidate "$XSH_SOURCE/target/verification/native-program"
```

Set `PACKAGE`, `NATIVE_LEX`, and `XSH_SOURCE` to absolute paths. Use the matching XSH
toolchain and source; the compiler must report the compiled/interpreted split. Candidate
build provenance and a replay pass are separate requirements. No timing is collected here.

`check --real-disk` runs the checked-in production disk XSH entry and the Rust incumbent
through the exact installed hook command in separate scratch homes. It independently reads
the real system volume counters, checks `status`, output, exit status, notice state and
the second call's cooldown, and rejects a missing start or reference-launcher fallback.
It uses the current pinned XSH runtime and builds the production Rust binary unless
`--native-binary PATH` supplies one. With `--disk-candidate PATH` it also runs a third
arm. Compile the production `tools/agent-disk-pressure/src/agent-disk-pressure.xsh`
with its sibling module. The executable must implement both `status` and `hook`.
The check compares the total volume size, pressure decision, hook output and normalized
state. Free space can change between samples. The caller must verify both binaries'
provenance independently. This check does not measure latency. A changing disk near
the threshold can make the comparison fail. No disk space is consumed to induce pressure,
so only the host's current pressure state is exercised.

## Codex hook trust

Codex 0.173 runs a configured hook only if `hooks.state` holds a `trusted_hash` matching its definition: SHA-256 of the canonical JSON of `{event_name, matcher, hooks: [{async: false, ...hook}]}`. The live `~/.codex/config.toml` is a link to `dotfiles/base/.codex/config.toml`, so changing a hook command there silently disables that hook until it is re-trusted. `check` fails on any drift. After a cut-over, run:

```sh
sh tools/hook-fastpath/replay.sh codex-trust --write
```

Codex's own app-server `hooks/list` confirmed the computed hashes for every hook in the config.

## harness

`check --harness claude` runs the installed Claude Code CLI (`~/.local/bin/claude`) in a scratch `HOME` and `CLAUDE_CONFIG_DIR`. The config holds the production tool-call hooks from `dotfiles/base/.claude/settings.json`, with the session hooks dropped. `ANTHROPIC_BASE_URL` points Claude Code at a loopback fake Messages API, which answers with a Bash call, then a Write call, then text. No request leaves the machine, and no credentials or provider credits are used.

The check reads what Claude Code sends back to the model. Each hook's context must arrive exactly once, where the contract puts it:

- the SessionStart disk notice (controlled low counters);
- mail queued before the prompt (UserPromptSubmit);
- mail sent while the model is "thinking" (the Bash PostToolUse);
- the standards notice for the Write.

`check --harness codex` does the same with the installed Codex CLI (`codex exec`). It uses a loopback OpenAI Responses provider: `exec_command`, then the native `apply_patch` custom tool (the model slug `gpt-6.2-sol` enables it; nothing is sent upstream), then a message. Each production tool-call hook is trusted under the scratch config path, and the check asserts the SessionStart disk notice and the standards notice for the patch. Codex 0.173 fires no PostToolUse for an `apply_patch` heredoc run through `exec_command`, so standards never sees those edits; that gap is Codex's.

`--native` adds a run with usr-hook installed, which must start no `python3` at all. Claude Code still reads `CLAUDE.md` files from the scratch directory's parents, so the run is loopback-only rather than fully hermetic.

Mail cases run against a real loopback hub. A mailbox outlives its case, so cases with strict output use an identity of their own per variant. They cover an unset `AGENT_MAIL_SESSION` (the hook runs under fixture `claude` and `codex` ancestors and the oracle derives the identity from `ps`), a message that arrives between two calls, concurrent hooks on one session, hub 503 and hangup retries (a relay that misbehaves for its first connections), and the cases that must run the reference (`fallback`).

## bench

Each arm runs `--rounds` interleaved rounds of `--per-round` samples, so the defaults give 200 samples per arm. Arm order is shuffled with a fixed seed. Every reference sample is validated with the same oracle as `check`, so a hook that skips its work cannot be timed as a pass.

The `shellrule/allow` and `shellrule/deny` arms time the native hook through the production command, so `bench --reference` builds the release binary once for them.

Floor arms measure the spawn floor, the shell wrapper and Python startup. Import-only arms load each Python hook module without running it. The `apportionment` section reports median differences between arms.

CPU is process-tree user+system time. Process count is not measured. `perf-gate-ready` is recorded before and after the run; when the host is busy, timings are observations only. `regressions()` implements the campaign's regression rule for comparing a candidate arm against its baseline.

## shell

`shell.xsh` covers the shell and wrapper layer that a tool call passes through before the tool runs (TFP-5). `check --slice shell` (or `sh tools/hook-fastpath/shell.sh check`) links the tracked `sh`, `bash` and darwin `zsh` shims and `config.sh` into a scratch HOME, then runs each case through the shim and through a direct exec of the real shell the shim resolves to. It compares exit status (including death by signal), stdout and stderr bytes, cwd, the exported environment, PATH, stdin handling, signal handling and TTY presence. `bash-no-bash` emulates Alpine: no bash on PATH, so the shim must run `/bin/sh -c` with the login flags rewritten. Intentional differences are modeled, not ignored: `config.sh` exports, and under an agent marker the zsh shim's `emulate sh` wrapper for `-c` commands and `-o SH_WORD_SPLIT` otherwise.

`bench` times trivial external, builtin, `git status`, `rg`, `fd`, file write/read, failing and pipeline workloads direct against the shim, interleaved, validating every sample's status and stdout, then runs 1/4/16/64 parallel lanes. `overhead` is the shim median minus the direct median. `test_shell.xsh` checks that mutant shims (dropped argv element, flattened status, wrong cwd, dropped env, ignored SIGTERM) fail the check.
