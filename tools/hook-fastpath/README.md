# hook-fastpath

`replay.py` is the executable specification for per-tool-call hooks. It replays hook events against the reference (current) hooks in scratch homes under `.work/hook-fastpath/`.

```sh
python3 -I tools/hook-fastpath/replay.py check --reference   # offline conformance, about 6 s; exit 1 on any mismatch
python3 -I tools/hook-fastpath/replay.py check --slice disk  # the production command, with usr-hook installed and without
python3 -I tools/hook-fastpath/replay.py check --all         # every component slice
python3 -I tools/hook-fastpath/replay.py check --slice shell # shell shim conformance, about 13 s
python3 -I tools/hook-fastpath/replay.py bench --reference   # validated timings: JSON on stdout, table on stderr
python3 -I tools/hook-fastpath/test_replay.py                # reference passes; broken hooks fail
```

## check

- **Inventory.** Reads every switch in `harnesses.json` and every hook registered in the Claude, Codex and Devin configs. An unknown harness, or a hook command not assigned to a component, fails the check. Session-lifecycle hooks (instructions, worktrees, Codex closeout) are listed as `session` and are not replayed.
- **Cases.** Each case runs the exact production command string through `/bin/sh -c` with a scratch `HOME`, using the links that `sync` installs. The oracle checks the exit status, the parsed output, stderr, the exact set of files the hook leaves under the scratch home's state, cache and config directories, and the content of those files. For mail cases it also counts hub requests. Disk cases use controlled `statvfs` counters: a prelude replaces `os.statvfs`, then runs the unmodified tool. Mail cases talk to the real `agent-mail hub` on loopback through a counting relay.
- **Journey.** A Claude-shaped and a Codex-shaped lifecycle each run an ordinary Bash command, an edit and a failed command, then dispatch the hooks the checked-in matchers select. The dispatch is **emulated**: hooks run sequentially, whereas Claude runs matching hooks in parallel.

`--reference` runs the original Python commands (`reference_command()`). `--slice COMPONENT` and `--all` first require every registration of that component to use `native_command()`, then judge each case three ways: `native` (fixture build of [usr-hook](../usr-hook/README.md) linked, zero `python3` starts unless the case sets `fallback`), `missing-binary` (the command's own Python fallback), and once `corrupt-binary` (fallback plus a diagnostic). The journey runs with the native binary linked.

## bench

Each arm runs `--rounds` interleaved rounds of `--per-round` samples, so the defaults give 200 samples per arm. Arm order is shuffled with a fixed seed. Every reference sample is validated with the same oracle as `check`, so a hook that skips its work cannot be timed as a pass.

Floor arms measure the spawn floor, the shell wrapper and Python startup. Import-only arms load each hook module without running it. The `apportionment` section reports median differences between arms.

CPU is process-tree user+system time. Process count is not measured. `perf-gate-ready` is recorded before and after the run; when the host is busy, timings are observations only. `regressions()` implements the campaign's regression rule for comparing a candidate arm against its baseline.

## shell

`shell.py` covers the shell and wrapper layer that a tool call passes through before the tool runs (TFP-5). `check --slice shell` (or `python3 -I tools/hook-fastpath/shell.py check`) links the tracked `sh`, `bash` and darwin `zsh` shims and `config.sh` into a scratch HOME, then runs each case through the shim and through a direct exec of the real shell the shim resolves to. It compares exit status (including death by signal), stdout and stderr bytes, cwd, the exported environment, PATH, stdin handling, signal handling and TTY presence. `bash-no-bash` emulates Alpine: no bash on PATH, so the shim must run `/bin/sh -c` with the login flags rewritten. Intentional differences are modeled, not ignored: `config.sh` exports and `-o SH_WORD_SPLIT` under an agent marker.

`bench` times trivial external, builtin, `git status`, `rg`, `fd`, file write/read, failing and pipeline workloads direct against the shim, interleaved, validating every sample's status and stdout, then runs 1/4/16/64 parallel lanes. `overhead` is the shim median minus the direct median. `test_shell.py` checks that mutant shims (dropped argv element, flattened status, wrong cwd, dropped env, ignored SIGTERM) fail the check.
