# Claude Code Mode

[Code Mode](https://code.claude.com/docs/en/code-mode) is Claude Code's experimental mode in which Claude writes JavaScript that calls its tools through one `REPL` tool. This directory holds the usr toggle for it and the qualification probe. The [campaign closeout](../../docs/roadmap.md#campaign-code-mode-qualification) records the Claude Opus pilot and the qualified Pi hybrid profiles.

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
sh tools/code-mode/probe check --all               # toggle, startup classifier, agent-mail and todo pilots
sh tools/code-mode/probe check --claude --native   # real interactive startup
```

`check --claude --native` starts the real CLI in a PTY with the variable set, in this checkout, and classifies the startup line: `on`, `restart`, `unavailable` with its reason, `needs-confirmation` or `declined`. It never sends a keystroke, so no prompt reaches the model and it never answers the first-use confirmation, which is an account-level choice. It ends the session with SIGTERM to its process group and keeps draining the terminal until the child exits. Exit status 3 means an owner or environment gate, which the JSON `gate` field names.

## Pi

Pi 1.10.0 has its own `codemode` tool: model-written JavaScript runs in a QuickJS WASM worker and calls other tools through Pi's tool pipeline, so validation and `tool_call`/`tool_result` hooks apply to nested calls too. Explicit `--tools +codemode`, profile policy, or a Code Mode-exposed MCP server can activate it. `codemode.mode` is `on` (ordinary tools stay declared) or `only` (the model is offered just `codemode`). `make toggle-pi-code-mode` turns hybrid mode on or off for interactive API sessions through the [profile policy](../policy/README.md); when on, every model in that profile gets it.

```sh
sh tools/code-mode/probe check --pi   # installed runtime; USR_PI_RUNTIME_DIR selects another
```

CI runs `check --pi` as a regression gate on the pinned runtime ([workflow](../../.github/workflows/pi-code-mode.yml)): macOS arm64 on the host, and Linux x64 and arm64 musl in a digest-pinned Alpine container (GitHub's JavaScript actions need glibc, so checkout stays on the host). `sh tools/code-mode/ci-pi.sh host` or `ci-pi.sh linux/arm64` runs the same steps locally: Node from `tools.lock.json`, the runtime through `ci_pi_install`, both digest-verified. The Alpine image needs `bash`, `git`, GNU `grep` (the benchmark workloads use `--include`), `procps-ng` and `python3` besides the installers' own tools. The x64 container needs a CPU with the pinned builds' x86-64-v3 floor; QEMU on Apple silicon dies with an illegal instruction, so run it on a native x64 host.

`check --pi` runs the qualification tests below in turn. Each drives SDK sessions against a loopback provider that scripts the model's calls:

- `pi_codemode.xsh` checks a hybrid script's batched reads and command, hook blocking inside a script, a read-only loadout's reach, and `only` mode's declarations. A script can call the active direct tools and every tool exposed as `codemode` or `deferred`. MCP servers default to `codemode`, so a loadout's MCP servers are reachable from its scripts.
- `pi_mail.xsh` (PCM-2) registers agent-mail with Code Mode and direct exposure against a scratch loopback hub.
  - One script composes `whoami`, `send`, `ask` and `list`, and feeds returned ids into later calls.
  - Pi 1.10 connects Code Mode MCP servers in the background. Calls by name and `await api("agent-mail")` wait for the namespace. `ALL_TOOLS` reflects the tools available at the start of the script, so the probe checks the exact inventory in a second script after the first has used the namespace.
  - Seven schema-invalid calls are rejected inside the script, and no mail moves.
  - The `todo` CLI composes through `bash` with `--json`, and its invalid inputs leave `TODO.md` unchanged.
  - The script fixture advertises only `bash` and `codemode`. The managed mail server uses direct exposure in conventional Pi. The fixture exercises both modes and per-tool exposure overrides.
  - Scripts get MCP results as `{content: [{type: "text", text: JSON}]}` with no `structuredContent`.
  - A failed nested `bash` resolves to `{output, exit_code}` instead of throwing.
  - Pi coerces wrongly typed scalars (`text: 5` is sent as `"5"`) rather than rejecting them.
- `pi_subagents.xsh` (PCM-3) runs the real `pi-subagents` extension and agent profiles with the toggle's settings.
  - The shipped OpenCode Go lanes use direct tools. An explicit fixture opt-in checks that lane scripts reach exactly the declared direct tools and that scouts cannot reach `bash`, `edit` or `write`.
  - Model pins, capability ceilings and the depth limit hold.
  - In the parent, scripts cannot spawn a child: `subagent` is model-only, and `subagent_launch` only records an approval and starts nothing. `bg_wait` only waits on existing work.
  - Script model admission: the pinned pi-build runtime lets a `codemode` script run only classifier and image models listed in `codemode.admittedModels` of the global agent settings, and usr lists none. In every lane, `models.classify` is refused before any request, and no classifier request reaches the fixture provider. `modelScope` governs only subagent chat models, so this setting is the control for script inference.
  - `pi-codex-api-interactive` offers hybrid tools to every parent model and to its mechanic, worker and expert roles; the read-only scout keeps direct read tools. The fixture checks the toggle-off parent and child tool lists and confirms ambient MCP stays isolated. Parent scripts get no `models` global. Child scripts reach their declared tools and their `classify` calls are refused because the profile admits no script model.

- `pi_bench_checks.xsh` (PCM-4) checks the benchmark below.
  - Every workload passes its oracle in each arm, and the arms do the same underlying operations.
  - Scripted models that skip, cut short or fabricate work are rejected.
  - The live runner refuses without its gates, and signals clean up.
  - A stub-provider live run respects the session cap, streams one result line per session, hides the credentials from tools and stops at the first provider error.

### Pi arms benchmark (PCM-4)

On the pinned XSH runtime (use the host triple from `bootstrap/xsh-runtime.lock`; macOS arm64 is shown):

```sh
XSH_MODULE_PATH=dotfiles:tools/sync:tools/pi:tools/code-mode/bench:tools/code-mode/src \
  sh bootstrap/xsh-run aarch64-apple-darwin bootstrap/xsh-runtime.lock tools/code-mode/bench/pi_bench.xsh ~/.local/share/pi-runtime/current
XSH_MODULE_PATH=dotfiles:tools/sync:tools/pi:tools/code-mode/bench:tools/code-mode/src \
  sh bootstrap/xsh-run aarch64-apple-darwin bootstrap/xsh-runtime.lock tools/code-mode/bench/pi_bench.xsh RUNTIME --live --model PROVIDER/MODEL --max-sessions N --agent-dir DIR
```

The replay arm compares conventional, hybrid and `only` on five workloads: explore, edit-test, multi-edit, diagnose and a one-tool control.
- A loopback provider plays each arm's authored call plan.
- An oracle checks every trial's files, answer and operation counts.
- Arm order is counterbalanced, with 6 reps by default.
- It measures model requests, tool-result bytes returned to the model, underlying operations and local wall time, not model quality, tokens or inference speed.

On 2026-12-05, compared with conventional, the hybrid and `only` arms:
- **Requests:** halved them on the chained workloads (edit-test 4 to 2, multi-edit 4 to 2).
- **Tool-result bytes:** returned 4% to 19% of the bytes on the filtering workloads (explore 2813 to 107).
- **Wall time:** added about 15 ms of script-worker time per session.
- **Control:** were worse on the one-tool control (79 against 18 bytes).

The live runner records a per-session JSON line and a summary.
- **Gates:** it needs `--live`, a model, a positive session cap, and an agent directory holding `auth.json`.
- **Credentials:** the model's tools get a scrubbed environment, and the credentials copy sits outside the workspace with mode 0600. A guard blocks tool calls that name the copy, but this is not a filesystem sandbox.
- **Stopping:** the runner stops at the first authentication, model or provider error.
- **Metrics:** latency and token summaries cover passing sessions. Cost per success charges every attempt to the successes. In hybrid, count records with `outerCalls > 0` to measure voluntary adoption.
- **Failures:** each failed session records oracle reasons and a tool trace with names, nesting and error flags. Tool arguments and results are excluded from the trace.
- **Multi-edit:** the handlers start with a valid legacy import alias. The oracle requires a direct import of the replacement and an updated reference in each handler, allows import formatting changes and rejects unrelated edits.

### FX native composition

FX 0.0.21 is pinned in [`tools/subagent-bridge/experiment/fx/pin.json`](../subagent-bridge/experiment/fx/pin.json). `check --fx` uses a verified binary only:

- `$HOME/.local/bin/fx` when its SHA-256 matches the pin (the sync-installed path);
- otherwise `.work/tmp/fx-spike/<target>/installed-home/.local/bin/fx`, installed by `TMPDIR="$PWD/.work/tmp" sh tools/subagent-bridge/experiment/fx/run-xsh.sh setup.xsh TARGET`.

`USR_FX_BINARY` selects one path, which must still match the pinned digest and version. The check is separate like `--pi` and is not in `--all`; a missing or mismatched binary exits 3 with a `gate` naming the setup command.

```sh
sh tools/code-mode/probe check --fx
```

The check runs `tools/code-mode/fx_checks.xsh` on the pinned XSH runtime and uses a loopback provider and a stdio fixture MCP server only; neither the checks nor the fixture need Node. It verifies toolbox progressive discovery (initial declarations and the model-visible toolbox menu), shell-composed MCP filtering through `fx mcp call` and `jaq`, a shell pipeline invoking the XSH-backed `tools/code-mode/capture` CLI, nested permission refusals for direct-denied and toolbox-hidden MCP tools (before any server `tools/call`), a scout profile with no shell or MCP access, SIGINT cancellation of a nested shell process tree with a PID-tree oracle, and session resume after a composed call retaining identity and history. See the [2026-12-16 qualification](../../docs/verification/fx-code-mode-qualification-2026-12-16.md) for measured evidence.

```sh
XSH_MODULE_PATH=dotfiles:tools/sync:tools/pi:tools/code-mode/bench:tools/code-mode/src \
  sh bootstrap/xsh-run aarch64-apple-darwin bootstrap/xsh-runtime.lock tools/code-mode/bench/fx_bench.xsh FX_BINARY [--pi-runtime RUNTIME] [--reps N] [--only ID,...] [--raw]
```

`fx_bench.xsh` runs the four-arm replay benchmark on the same `pi_workloads.xsh` workloads and oracles: Pi conventional, Pi hybrid Code Mode, FX conventional, and FX shell-composed (MCP and XSH CLI/jaq filtering). It verifies the FX pin and version, defaults `--pi-runtime` to `USR_PI_RUNTIME_DIR` or `~/.local/share/pi-runtime/current`, and defaults `--reps` to 8 (a multiple of the four arms). All arms use scripted loopback providers; the report measures requests, tool-result bytes, underlying operations, wall time, setup time and local overhead. Scripted replay reports no model token usage, and live inference is never mixed into replay rows.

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
switch; Claude's `CLAUDE_CODE_EXPERIMENTAL_CODE_MODE` toggle and Pi's
`tools/pi/codemode-policy.json` toggle remain separate harness toggles.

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
workloads and oracles, in the same shape as `fx_bench.xsh`. Its provider calls
are scripted loopback replays.
