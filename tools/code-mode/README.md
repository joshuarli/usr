# Claude Code Mode

[Code Mode](https://code.claude.com/docs/en/code-mode) is Claude Code's experimental mode in which Claude writes JavaScript that calls its tools through one `REPL` tool. This directory holds the usr toggle for it and the qualification probe. The [campaign closeout](../../docs/roadmap.md#campaign-code-mode-qualification) records the Claude Opus pilot; the Pi hybrid profiles were retired at G7.

## Short queries across harnesses

When the harness merges stderr into stdout, run a short UTF-8 query through
`~/usr/tools/code-mode/capture gh pr view 195 --json number,state`. The launcher
uses the pinned XSH runtime. It passes arguments literally and runs the command
once in the current directory. Use the same permissions as for the direct call.

For noisy text, `capture --match 'FAIL' COMMAND ...` selects stdout lines
containing the literal text before applying the limit. Matches are joined
with newlines. No matches gives an empty string. The byte counts still cover
the original streams. The filter leaves stderr and the child status alone.

Parse the returned JSON record inside Code Mode. Check `exit_code` first, then
parse `stdout` only for a successful JSON command. Keep `stderr` for diagnostics.
Return just the decision and relevant evidence to the model. A child failure
preserves its exit status (128 plus the signal number for a signal). Without a
record, check the launcher diagnostic. Usage exits 2 and capture errors such as
a missing executable, invalid UTF-8 or a 30-second timeout exit 1.

Each stream over 4096 JSON-encoded bytes becomes `null`. The original sizes
remain in `stdout_bytes` and `stderr_bytes`. Empty streams are empty strings.
Capture buffers output before applying this limit. Select fields and limit rows
at the source. Narrow oversized reads and never blindly repeat a write.

## Toggle

```sh
make toggle-claude-code-mode                   # flip, then stage dotfiles/base/.claude/settings.json
sh tools/code-mode/toggle --status  # on or off
```

The toggle owns one value: `env.CLAUDE_CODE_EXPERIMENTAL_CODE_MODE` in the tracked Claude user settings. On adds `"1"` as the last line of the `env` block. Off removes that line, so the file returns to the same bytes it had before. The toggle stages only that file. It refuses unstaged edits to the file and leaves other staged work alone. It also refuses any value other than an absent value or `"1"`: an explicit `"0"` is an override the owner sets by hand, and upstream lets a `0` anywhere beat a `1`.

`~/.claude/settings.json` is a link into this checkout, so committing the toggle changes new sessions on every synced host. It does not convert sessions. A session started in Code Mode resumes only with the variable set, so after turning the toggle off, resume one with `CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1 claude --resume`. An ordinary session resumes ordinary even with the variable set. Upstream ignores the variable in project settings, so it is never set there.

## Launch paths

| Launcher | Route | Code Mode |
| --- | --- | --- |
| `claude` (harness shim) | interactive native CLI | supported; the shim passes the variable through unchanged (`tests/test_toggle.xsh`) |
| `claude-api` | print mode (`claude -p`) with an API key | unsupported: Code Mode is interactive-only |
| `claude-ds` | `ANTHROPIC_BASE_URL` gateways | unsupported: upstream refuses gateways and proxies |

On an unsupported path Claude Code prints why and runs with the ordinary tools; it never switches provider. The same rule means a loopback provider (the `tools/hook-fastpath` fixture) cannot admit Code Mode, so no offline fixture can stand in for the native `REPL` runtime.

## Probe

```sh
sh tools/code-mode/probe inventory                 # read-only facts as JSON
sh tools/code-mode/probe check --all               # toggle, admission, native and tools pilots
sh tools/code-mode/probe check --claude --native   # real interactive startup
```

`check --claude --native` starts the real CLI in a PTY with the variable set, in this checkout, and classifies the startup line: `on`, `restart`, `unavailable` with its reason, `needs-confirmation` or `declined`. It never sends a keystroke, so no prompt reaches the model and it never answers the first-use confirmation, which is an account-level choice. It ends the session with SIGTERM to its process group and keeps draining the terminal until the child exits. Exit status 3 means an owner or environment gate, which the JSON `gate` field names.

## Pi (retired)

Pi's `codemode` tool, its hybrid Code Mode policy toggle, the
Pi Code Mode harnesses (`pi_codemode.xsh`, `pi_mail.xsh`, `pi_subagents.xsh`,
`pi_bench_checks.xsh`), the `pi_bench.xsh` benchmark, `probe check --pi` and
the Pi CI workflows were removed with Pi at G7 (2026-12-28). XFX's native
`toolbox` profile policy replaces the Code Mode surface (see [XFX](#xfx));
[docs/pi.md](../../docs/pi.md) records the retirement.

## Live lifecycle journey (CM-1)

```sh
sh tools/code-mode/journey code       # Code Mode requested
sh tools/code-mode/journey ordinary   # the comparison arm, Code Mode off
```

Each run sends one prompt to the account's model through the harness shim, so it spends subscription usage; it is not part of `check --all`. The scratch workspace has a deny rule for `Read(./secret.txt)` and `Bash(cat:*)`, and logging `PreToolUse`/`PostToolUse` hooks, one of which blocks a `Write` to `blocked.txt` with exit 2. The run trusts that scratch folder only. The prompt reads two files concurrently, writes a third, tries both denied operations and the hook-blocked write, and asks a read-only Explore subagent to write a file. The verdict requires the joined file written once, both denials returning errors, no `PostToolUse` for a denied call, the secret absent from the transcript, no file from the blocked write or the subagent, and the expected hooks. In Code Mode it also requires a hook on every script call (`repl_` ID) and on the outer `REPL` call. `tests/test_journey.xsh` checks the verdict offline against mutants: a missing inner hook, a duplicated write, a swallowed denial, a broadened subagent, an ignored hook block, a script call recorded as a model call, and a missing outer hook.

```sh
sh tools/code-mode/lifecycle   # Code Mode only; about six minutes
```

`lifecycle` covers the session lifecycle in one Code Mode session. It runs a private agent-mail hub on loopback, with scratch `XDG_CONFIG_HOME` and `XDG_STATE_HOME`, so no live mailbox is touched. The workspace denies `mcp__agent-mail__send` and adds a `PostToolUse` disk hook. That hook is a `usr-hook` built with the `fixture` feature, which always reads a free-space counter just below the 16 GiB threshold. It keeps its own state directory, because the user's disk hook reads the real, healthy counter and would clear a shared claim. The session runs five turns:

1. One script writes `e1.txt`, runs a command past its timeout and waits 20 s. While it waits, the hub delivers a mail and an ask. The verdict requires the command to move to the background, the mail to surface on a script call's hook (`repl_` ID), and the ask to block `Stop` until the model answers it. The command's later completion must reach the session as a task notification naming the script call. The session must get exactly one disk notice, on a script call's hook.
2. A script calls the denied MCP tool. The call must fail inside the script, no mail may reach the hub, and no `PostToolUse` may fire for it. The deny rule removes the tool from the script's `tools` object, so the call fails as "not a function".
3. A script writes `e2.txt`, then blocks on `sleep 117`, and the run presses Escape. `e2.txt` must stay, and `e3.txt` must never appear, even after the sleep would have finished. The sleep process must be gone.
4. The session is closed and resumed with `--resume`. The resumed turn must run through `REPL` and read `e1.txt`.
5. After `/compact`, the transcript must record a compact boundary, and the next turn must run through `REPL`.

`tests/test_lifecycle.xsh` checks that verdict offline against a mutant for each requirement.

```sh
sh tools/code-mode/matrix   # Code Mode only; about 20 s
```

`matrix` sends one prompt that one script must carry out:
- **Paths computed at run time:** the script reads three files named only in `index.txt`, and writes their sum to `result.txt`.
- **Dependent steps:** it then runs `check.sh`, which checks that sum.
- **Concurrent same-file edits:** `Promise.all` makes five `edit` calls on separate lines of `slots.txt`.
- **Failing inner call:** it reads a missing file inside `try`/`catch`.

The verdict, judged from the hook log, requires:
- the turn ran as exactly one outer `REPL` call;
- every listed file was read;
- `index.txt` was read before the files it lists, every read finished before the write started, and the write finished before the check started;
- the sum is right;
- the five edits overlapped (every `PreToolUse` before the first `PostToolUse`), and all five landed;
- the failed read reached the script as an error, both in the transcript's own tool result and in the reply.

`tests/test_matrix.xsh` checks that verdict offline against a mutant for each requirement.

## Recorded results

2026-12-04, macOS arm64, Claude Code 2.1.337 (native build), Opus 5.5 at medium effort on a Claude Max subscription, telemetry disabled, bypass-permissions default: the CLI reached the first-use confirmation in 2.4 s. The model, account, version and settings meet the documented requirements. Admission waits on the owner answering that dialog once.

The agent-mail MCP pilot (`check --tools`) found that `tools/call` did not enforce the schema it advertised. An extra `identity` argument sent mail as another session on the host, and wrongly typed values reached the hub. The server now rejects anything outside the advertised names, required fields and JSON types with `-32602`. Results are still JSON text in one `text` content block, and errors still come back as JSON-RPC errors rather than `isError` results. Neither encoding changes until a native Code Mode session shows the value shape a script receives.

The `todo` CLI pilot (`tests/test_tools.xsh`) is the second candidate: it had the most calls of the five candidates in local Claude transcripts. It already composes. `add --json` returns the record whose `id` feeds `edit`, `show` and `close`, and invalid input exits 1 with a `todo:` message on stderr and no write. Two gaps remain. Errors are not machine-readable under `--json`, and "not found" and "invalid" share exit status 1. Neither changes without a measured Code Mode task that needs the distinction.

## XFX

XFX's native structured Code Mode is its `toolbox` tool: one `search`, `open` or
`run` action over configured MCP children and the built-in read, edit and shell
tools, enabled by listing `toolbox` in the profile tools and not denying its
permission rule. The fixture MCP server negotiates MCP revision `2025-03-26`
for FX and `2025-11-25` for XFX.

```sh
XFX_REAL_ARTIFACT=/path/to/xfx-darwin-arm64.tar.xz TMPDIR="$PWD/.work/tmp" sh tools/code-mode/tests/test.sh xfx
```

`code-mode-xfx` runs `tests/test_xfx.xsh`. It always runs the offline
fixture-protocol, artifact-verification, bench-option and toolbox-policy cases;
`XFX_REAL_ARTIFACT` verifies the archive against `tools/sync/xfx.pin.json`,
extracts it into scratch, and adds the deterministic checks (`xfx_checks.xsh`),
the four-arm replay (`bench/xfx_bench.xsh`) and the producer-side toolbox policy
toggle.

`toolbox` is XFX's only Code Mode switch: it follows the typed policy's
per-profile tool list (`tools/policy/policy_data.xsh`), which
`tools/policy/xfx_profiles.xsh` renders into
`dotfiles/base/.fx/profiles/<profile>/settings.json` and
`tools/policy/policy.generated.json`. The `interactive` profile lists `toolbox`
with `permission.toolbox: "allow"`; the mechanic, worker, expert, gateway,
openrouter and subscription profiles omit it and deny it, and `scout` lists only
`read_file` with both `toolbox` and `subagent` denied. `toolbox-policy-toggle`
renders every profile from typed policy and pins the checked-in settings and
generated tool lists; `xfx-toolbox-policy-toggle` runs on the pinned artifact to
show `xfx status --json` and a scripted loopback provider request offer
`toolbox` only when the settings list it, including an interactive copy with
`toolbox` removed and denied. There is no separate XFX Code Mode boolean
switch; Claude's `CLAUDE_CODE_EXPERIMENTAL_CODE_MODE` toggle remains the
separate harness toggle.

The checks cover the toolbox menu and
search/open/run, permission denial before MCP execution, the 24576-byte
toolbox bound, approved PreToolUse hooks seeing `tool_name: "toolbox"`,
shell-composed MCP filtering through `xfx mcp call` and `jaq`, capture CLI
composition, and a saved toolbox turn visible in `xfx observe --json` and
`session-inspect`. The pinned artifact records native toolbox executions as
model-origin `toolbox` tool calls and results and emits no script-origin
`code_mode` cells for them.

`xfx_bench.xsh` runs the four-arm replay (Pi conventional, Pi hybrid, XFX
conventional and XFX shell-composed) on the shared `pi_workloads.xsh`
workloads and oracles. Its provider calls are scripted loopback replays.
