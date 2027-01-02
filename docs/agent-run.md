# agent-run

`agent-run` launches, resumes, inspects, waits on, and lists Codex, Antigravity (`agy`), and Claude Code lanes with one command. It reads tier pins and prohibited model families directly from [policy.generated.json](../tools/policy/policy.generated.json), which is generated from [tools/policy/policy_data.xsh](../tools/policy/policy_data.xsh).

## Commands

```sh
agent-run run <codex|agy|claude> (--tier scout|mechanic|worker|expert | --model ID [--effort E]) --cwd DIR --brief FILE [--out DIR] [--host HOST] [--profile AGY_AGENT] [--timeout DUR] [--slot-pool SPEC] [--auto-continue N] [--only-mcp FILE]
agent-run resume <run-dir> (--brief FILE | --continue) [--timeout DUR]
agent-run status <run-dir> [--json]
agent-run wait <run-dir> [--timeout S] [--auto-continue N] [--json]
agent-run list [dir...] [--active] [--json]
agent-run accept <run-dir> --pr OWNER/REPO#N [--ignore-check NAME]... [--allow-no-checks] [--json] [--dry-run]
```

- `--tier` resolves the harness's configured model and effort from `tools/policy/policy.generated.json`. `--tier` and `--model` are mutually exclusive. AGY delegated runs admit only the four Helium pins; Neon is reserved for direct coordinator/god sessions.
- Prohibited model families from the typed policy (`gemini-4-carbon`, `gpt-6-astra`, `gpt-6.1-astra`, `gpt-6.2-astra`, `gpt-6.1-terra`, `claude-fable`, `fable`, including effort variants) are refused with exit code 2.
- `--effort` is accepted with `codex --model` and passed as `-c model_reasoning_effort=E`, and with `claude --model` and passed as `--effort E`. For `agy`, effort is part of the model ID (for example `gemini-helium-xhigh`), so `--effort` is refused and never passed to `agy`.
- `--profile` passes `--agent AGY_AGENT` to `agy`. There is no default profile, and `--profile` is refused for `codex`.
- `--out DIR` chooses the run directory. One that already records a lane is refused with exit 3, unless that lane ended without a session, such as when its harness was not installed. When omitted, local runs write under `<cwd>/.work/tmp/agent-run/<timestamp>-<harness>-<pid>`.

## Harness behavior

| Aspect | Codex (`codex`) | Antigravity (`agy`) | Claude Code (`claude`) |
| --- | --- | --- | --- |
| Working directory | `codex exec -C DIR` (`cd DIR` on `resume`) | `cd DIR` | `cd DIR` |
| Brief input | stdin (`-`) | `-p "<text>"` | stdin, after a standing preamble |
| Output stream | `--json` JSONL plus `-o last.md` | `--output-format stream-json` (`init`, `step_update`, `result`) | `--output-format stream-json --verbose` (`system`/`init`, `assistant`, `result`) |
| Resume | `codex exec resume THREAD_ID -` | `agy --conversation ID` | `claude -p --resume SESSION_ID` |
| Permissions | Uses `$CODEX_HOME/config.toml` when top-level `approval_policy = "never"` and `sandbox_mode = "danger-full-access"`; otherwise passes `--dangerously-bypass-approvals-and-sandbox` | Always passes `--dangerously-skip-permissions` | `--permission-mode bypassPermissions`, or with `--only-mcp` no tools but those of its servers |
| Where it runs | locally, blocking, or over `--host` in tmux | locally, blocking, or over `--host` in tmux | always in tmux, on `--host` or on this machine; `run` returns at once |

## Resource warnings

Local Codex and agy launches and resumes report the running state, optional
timeout in seconds, and final completion or timeout to Stats. Unbounded runs
also report increases in the event file size every ten seconds. Timed launches
keep the runtime's timeout handling and report only the initial and final byte
counts. No event contents are sent. Quiet output and high CPU alone cannot
establish a stall. Older collectors still receive the original registration.
Remote Codex and agy lanes report the requested timeout as a deadline hint.
The remote script does not enforce it. Each tmux turn reports its initial
and final event byte counts. Claude reports completion before keeping the
pane open for background work.

Each lane registers with the [Stats](https://github.com/joshuarli/stats) collector of the host it runs on (`stats register`), so the memory that its processes use is attributed to the run. The launcher registers itself for a codex or agy lane on this machine; a lane in tmux registers its script and records that pid in `pid` beside its other files on the host. `agent-run wait` asks at most every 2 seconds for warnings that the waiting session was not told. For a lane on another host it runs `stats warnings` there over ssh and passes the answer to the local `usr-hook lane --from HOST`. When there is a warning, `wait` prints it on stderr and exits 5. The lane keeps running: act on the warning, then wait again. Each episode ends a wait once per session.

Nothing changes on a host without the collector. While ssh to a host fails, `wait` reports that failure and no warnings.

## Remote runs (`--host`)

With `--host HOST`, `agent-run run` copies the brief to `<cwd>/.work/tmp/agent-run/<run-name>` on the host, resolves absolute paths for `tmux` and the harness binary through `ssh ... sh -c`, and starts a detached `tmux` session named `agent-run-<run-name>`. Every ssh call is non-interactive (`BatchMode=yes`, `ConnectTimeout=10`) and bounded by a timeout. `agent-run status` and `agent-run wait` read the host's `events.jsonl`, `exit_code`, `tmux` liveness, and rollout/transcript evidence over `ssh` and refresh the local `run.json`. `localhost`, `127.0.0.1` and `::1` name this machine: the same scripts run through `sh -c` with no ssh. With a remote host `--cwd` must be an absolute path (a relative one would not name the same directory there), and a host that starts with `-` is refused (ssh also gets `--` before the host).

## Claude lanes

`agent-run run claude` replaces a hand-rolled `ssh`, worktree, `scp`, `tmux`, `claude -p` sequence. The worktree stays the caller's: `--cwd` names an existing directory on the host.

- **Model.** `--tier` reads the `claudeNative` section of the typed policy: scout `haiku` high, mechanic `sonnet` low, worker `sonnet` medium, expert `opus` medium. The intended alias resolutions are Haiku 5.5, Sonnet 5.6 and Opus 5.6; attest the actual model and effort on the host. The policy source is `CLAUDE_NATIVE` in [policy_data.xsh](../tools/policy/policy_data.xsh), derived from the native-fallback Claude models plus the expert pin, and the prose pins in the generated instructions read the same value. `fable` and `claude-fable*` are refused with exit 2.
- **Where it runs.** Every claude lane runs in tmux (session `agent-run-<run-name>`, `-t<N>` for turn N) so it survives the coordinator. Without `--host` it runs on this machine and the record names host `localhost`. The raw stream and the lane's files live on the host under `remote.run_dir` (`<cwd>/.work/tmp/agent-run/<run-name>/lane`). Each turn keeps its own state in `lane/turn-N/` (`events.jsonl`, `stderr.log`, `exit_code`, `bg`, `slot`, `launch-error`), and a later turn never deletes or rewrites an earlier turn's files, so a turn that is still running its shutdown (see the guard) is not disturbed by a resume. `status` reads only the current turn's directory. The local run directory holds `run.json`, the briefs, a digest of the current turn's stream in `events.jsonl` (the `init` and `result` events only), the last stderr lines in `stderr.log`, and `last.md` (the last successful result, rewritten when a turn settles). `run.json` is written before tmux starts, so a launcher that dies or fails after starting still leaves a record naming the lane; a failed start is recorded as `failed` (`the lane did not start`). `status`, `wait` and `list` read the host with one batched ssh call per lane.
- **Run record.** `ids.session_id` is the session from the current turn's `init` event (kept from earlier turns until then). `model_evidence.resolved` is the `model` of the current turn's `init` event (level `resolved`, source that turn's `events.jsonl`). The stream does not report effort, so `model_evidence.effort_status` is `unverified` (it is `resolved` only for a Codex rollout that names one, and `not-applicable` for agy). `completion.transport` holds the tmux state and the claude exit code; `completion.execution` holds the classification below.
- **Standing preamble.** Each turn's prompt starts with one line saying the run is headless and ends with the turn, so the lane must wait inline for background commands. Briefs no longer need to say it.
- **Classification.** From process state first: tmux alive (matched by exact session name) and no exit code is `running`; a non-zero exit, or an error `result`, is `failed`; exit 0 without a `result` event, or without a recorded exit code, is `unknown`; exit 0 with a success `result` is `succeeded`, unless the guard below applies. `agent-run run` and `wait` exit 0 for `succeeded` and `running`, 1 for `failed` and `unknown`, 3 for a refusal, and 4 for `ended-with-background-work`.
- **Only the caller's tools.** `--only-mcp FILE` takes a file that declares MCP servers (`{"mcpServers": {...}}`) and makes their tools the agent's only ones. Claude Code then gets `--restricted --tools '' --strict-mcp-config --mcp-config FILE --disable-slash-commands --permission-mode dontAsk --allowedTools mcp__SERVER`, so its own file, shell, web and agent tools are refused and the hooks in the user's and project's settings do not run. The file is copied to `mcp.json` in the run directory, readable by its owner only, and every later turn uses that copy. A turn whose `init` event lists another tool, or no tool of a declared server, is `failed`. Settings that an organization manages for the account still apply. Claude Code starts in `/var/empty`, or in a new empty directory `/tmp/agent-run.XXXXXX` where that does not exist or is not empty, which is named in `nowhere` in the run directory and is not removed. A later turn fails if a link or somebody else's directory has taken its place. So it tells its model nothing of `--cwd` or the repository around it; `--cwd` then only holds the run directory. It is refused with `--host` and for other harnesses (exit 2). [swarm](swarm.md) is built on it.
- **`--timeout` is refused for claude** (the lane is not a child of the launcher); bound the wait with `agent-run wait --timeout`.

### Capacity slots (`--slot-pool`)

`--slot-pool SPEC` makes the lane reserve one slot of a pool before it starts. `SPEC` is `build` (the default pool: `/tmp/stuff-build-slot-{N}.lock`, N = 1 to 8, the Threadripper build slots) or `TEMPLATE:LO-HI` with an absolute path containing `{N}` once. The lane script tries the slots in order and takes the first it can `flock -n`, so two lanes can never get the same slot. A full pool fails the launch (`failed`, `no free slot in pool`, exit 1); nothing queues. `flock` failing for another reason (an unopenable lock file) is not a busy slot: that slot is skipped and named in the launch error (`could not lock slot(s)`) if no slot could be locked. A resume that finds the pool full ran no turn: the lane stays resumable and the continue is not counted.

- **What is locked.** Not the build lock itself. Builds take `flock /tmp/stuff-build-slot-N.lock <command>` for their own duration, and a lane that held that lock would serialize against itself. agent-run holds the sibling `<build lock>.lane` file instead. The lane gets `AGENT_RUN_SLOT=N` and `AGENT_RUN_SLOT_LOCK=<build lock path>` in its environment and a preamble line telling it to run sustained builds as `flock "$AGENT_RUN_SLOT_LOCK" COMMAND`. `run.json` records `slot` (`pool`, `id`, `lock`).
- **Lifetime.** The reservation is held by `flock` around the turn's claude run (the inner script), so it ends when claude and anything that inherited the lock end, including after a crash. The tmux session that lingers for background work (see the guard) is outside the lock. It is therefore held for the turn, not for the lane: between turns the slot is free. `resume` reserves again, preferring the lane's earlier slot and taking another free one if background work from the earlier turn still holds it; the lane learns its slot from the preamble.
- **Needs `flock` on the host** (a Linux util-linux tool). It is used here, not a `mkdir` lock, because the kernel releases it when its holder dies and because it matches how the builds already lock the slot files. Without `--slot-pool` the lane needs no `flock`.

### End-of-turn guard

`claude -p` can exit when the turn ends even though shell work is still running. The lane script records process state when claude exits (waiting two seconds and scanning again if anything is left, so shutdown stragglers do not count): every non-zombie process in the lane's process groups (the tmux pane's group, plus the groups of earlier turns), excluding the lane scripts and their direct children, is listed in the turn's `bg` file.

**What a real claude does (observed 2026-12-14, claude-haiku-5-5, claude -p).** The process-group scan is a best effort and is not a reliable detector:

- In a localhost scout canary asking claude to run `sleep 120 &`, the Bash tool blocked the bare background sleep and ran `sleep 120` with `run_in_background`; the lane stayed `running` for the full 120 seconds and only then exited 0, with `bg` empty.
- A Bash command run with `run_in_background` is a task that `claude -p` itself waits for: the process stays alive after the turn's first `result` event, runs until the task finishes, and then reports a second `result`. While it waits the lane is `running` (with `terminal_event` already `result:success`); no guard status is needed because claude has not exited.
- A command that backgrounds a child itself (`nohup sh -c 'sleep 75' &`) leaves a live orphan after claude exits 0, but claude runs each Bash command in its own process group. The orphan was not in the lane's process group, the scan found nothing, and `status` reported `succeeded` with the child still running.

So **the waiting-phrase check is the primary signal** for a lane that ended while it still expects work, and the scan only adds the cases where a child stays in the lane's group (a script that backgrounds work from the lane's own shell, a fake or other harness). Do not read `succeeded` as "nothing is running": a brief should require the lane to finish its work inline (the preamble says so), and the coordinator should check the result.

- When claude exited 0 with a success result and the `bg` list is not empty, `status` reports `ended-with-background-work` with the processes named (and how many are still running now). When the list is empty but the last 300 characters of the final message contain one of a fixed list of waiting phrases (`waiting for`, `waiting on`, `still running`, `in the background`, `will check back`, `will report back`, `check back later`), it reports the same state and names the phrase. The phrase list is a fixed substring match, not a judgment, and can false-positive on a report that mentions waiting.
- The tmux session stays open (at most 3600 seconds, polling every two seconds) while lane processes run. Closing a pane sends SIGHUP to its process group, which would kill the work the guard reports; the exit code is already recorded, so `wait` returns without waiting for it. The next turn uses a new session (`-t<N>`) and its own `turn-N` directory, so resuming does not end the earlier turn's wait.
- `agent-run resume RUN --continue` resumes the session with a standard continue prompt (wait for outstanding work inline, read its result, finish, report). It counts in `turn_guard.continues`.
- `--auto-continue N` (1 to 10) on `run`, or on `wait`, lets `wait` do that up to N times and then return whatever state the lane is in; the ceiling is stored in `turn_guard.auto_continue_max`. Nothing continues a lane on its own: a lane that nobody waits on stays `ended-with-background-work` until someone resumes it. Two waiters cannot both continue the same turn.
- A killed tmux session can orphan the claude process. When the session is gone with no recorded exit code but lane processes are still running, `status` reports execution `unknown`, not resumable, and names those processes in the detail; stop them, then resume or start a fresh lane. With no such processes it reports `unknown` and says the lane ended without recording an exit code.

### Concurrent launchers

`run.json` is read, changed and written by `status`, `wait`, `resume` and `list`, so each takes the run directory's lock (an exclusive `flock(2)` on `<run-dir>/.run.lock`, waited for up to 300 seconds) around load, the host call and save. The kernel releases the lock when its holder exits or dies, so a crashed launcher leaves none behind. Taking it needs `perl` or `flock` on the launching host. `resume` holds it across starting the turn. If `resume` cannot start the turn it puts the settled record back.

### Flags a command ignores are refused

`resume` refuses a lane that is still running on this machine (exit 3). `resume --timeout` is refused for a claude lane and `wait --auto-continue` for a codex or agy lane (exit 3).

## Listing runs

`agent-run list [dir...] [--active] [--json]` projects the existing `run.json` records under each directory (a directory of run directories, or one run directory; default `.work/tmp/agent-run` under the current directory and `agent-run` under `$TMPDIR`). It keeps no index. A record still marked running is refreshed first: a local launcher through its PID, a lane host through its single batched call; a host that cannot be reached is tried once and its runs keep their stored state, marked `unreachable`. Each row (`--json` prints an array) has `run_dir`, `harness`, `tier`, `host`, `requested_model`, `observed_model`, `effort`, `transport`, `execution`, `exit_code`, `turns`, `slot`, `session`, `detail`, and `state_source` (`live`, `stored` or `unreachable`).

## Accepting a run (`agent-run accept`)

`agent-run accept RUN --pr OWNER/REPO#N [--ignore-check NAME]... [--allow-no-checks] [--json] [--dry-run]` performs the closeout a coordinator does by hand after a lane reports done. Every check runs before any mutation:

1. The run is terminal and succeeded: no live tmux session or lane process, exit code 0, and not `ended-with-background-work`.
2. The lane worktree (`cwd` in `run.json`) is clean: no modified, staged or untracked paths. Ignored files are reported, not blocking.
3. The PR head and base SHAs are validated as object IDs. The lane branch is checked out and its local HEAD equals the PR head SHA and origin's exact `refs/heads/<branch>` ref as reported by `git ls-remote`. The lane worktree's origin URL must name the PR's repository on `github.com` or on the configured forge host (`GH_HOST`, excluding `github.com`; the origin's host and port must match, and its repository path must equal the PR's repository), the PR must not be a cross-repository PR, and the head branch must not equal the PR base or the repository default branch. An origin on any other host is refused.
4. The PR base is fetched when its commit is not local yet, then `git diff --check` over `baseRefOid...headRefOid` must be clean.
5. The PR is open, not draft, and `MERGEABLE` (`UNKNOWN` is retryable with exit code 5). Every check on the head SHA must have concluded success, skipped or neutral. `--ignore-check NAME` ignores one check by exact, case-sensitive name (repeatable), for deferred jobs such as macOS builds. No checks reported is pending unless `--allow-no-checks` is given. Pending checks refuse with exit code 5 so a caller can wait. A rerun on a PR that has since merged at the checked head is not refused for state: it requires a valid merge commit and closes out from that merge without calling `gh pr merge` again.

When every hard check passes and only pending checks remain, `accept` arms
GitHub auto-merge at the checked head through the shared XSH GitHub client
(squash, else merge, else rebase, from the repository's allowed methods) and
exits 5 with the report's `armed` field set to `armed`, `already-armed` or
`refused`; a refusal names its reason (`auto_merge_disabled`, `conflicting`,
`mergeability_unknown`, `mutation_refused`, and so on) and nothing is retired.
Failed checks, a draft, a conflict, a changed head or a mismatched repository
refuse with exit 3 and never arm.

Before submitting an open PR, `accept` checks for scheduled auto-merge and
reads queue membership through the same authenticated `gh` account. An
existing queue entry or scheduled merge exits 5 without another submission.
Unavailable membership, a changed head or a changed PR state prevents
submission. A queue entry can stay pending while its group rebuilds.

If every check passes, `accept` runs `gh pr merge --repo OWNER/REPO --merge --match-head-commit <checked head SHA>` (never squash or rebase), so a head that moved after the checks is refused by `gh`. It then re-reads the PR even when the merge call failed or timed out: a `MERGED` PR continues to closeout only if its `headRefOid` still equals the checked head SHA; an `OPEN` PR (for example auto-merge or a merge queue left pending), confirmed by `autoMergeRequest` or queue membership at the checked head, exits 5 as retryable and nothing is retired. On a verified merge it records the merge commit, fetches `origin`, deletes the remote branch with a lease (`git push --force-with-lease=refs/heads/<branch>:<head_sha> origin --delete refs/heads/<branch>`) so a later push is not deleted, treats a remote ref already gone after a merge as already deleted, and retires the worktree with `worktree-retire <wt> --into <merge-sha> --discard-ignored`. If retirement is blocked by paths owned by another uid (container output), the paths and the exact remediation command from `worktree-retire` are reported and neither `sudo` nor `docker` is run. The outcome (`accept.merge_sha`, `accept.checks`, `accept.retire`, and `accept.claim`) is written to `run.json`; a check refusal or `--dry-run` mutates nothing. A failure after the merge still prints the human summary with the merge SHA.

For `--host` runs the worktree checks and retirement run on that host through the same bounded `ssh` helpers used by `status` and `wait`. If the run record has a `claim` object (`{"target": "...", "name": "..."}`), `accept` releases it with `fleet claim release TARGET --as NAME` when `fleet` is on `PATH`; otherwise it reports `claim not released` without failing.

`--dry-run` performs every check and prints the plan without mutating the PR, worktree or `run.json`. `--json` prints one result object, including `armed` (`armed`, `already-armed`, `refused` or `null`) when auto-merge was attempted. Exit codes: 0 accepted (or dry run passed), 2 usage, 3 refused by a check, 5 retryable (auto-merge armed at the checked head while pending checks finish, mergeable `UNKNOWN`, no checks, or an auto-merge/merge queue still pending), 1 a command or post-merge step failed.

## Run record (`run.json`)

Each run directory stores `run.json`, `brief.md`, `events.jsonl`, `stderr.log`, and `last.md` (when produced).

A local run writes `run.json` with transport and execution `running` before it starts the harness, and records the launcher's PID in `launcher.pid`. While the launcher lives, `status` and `wait` report progress from `events.jsonl` without rewriting `run.json`; the launcher writes the final record when the harness exits. When `launcher.pid` names no live process, `status` records the transport as `unknown`.

- `ids`: `thread_id` (Codex), `conversation_id` (agy), or `session_id` (Claude).
- `model_evidence`: `level` is always `"requested"` at minimum, and `"resolved"` when a model record is found (Claude: the `init` event) in `$CODEX_HOME/sessions/**/rollout-*-<thread>.jsonl` (Codex) or `$ANTIGRAVITY_HOME/brain/<id>/.system_generated/logs/transcript_full.jsonl` (agy). `agent-run` never reports `"verified"` or `"served"`.
- `completion.transport`: process state (`running`, `exited`, `timed-out`, `unknown`), `exit_code`, and `terminal_event`.
- `completion.execution`: `succeeded`, `failed`, `provider-refused`, `running`, `ended-with-background-work` (Claude only), or `unknown` (when no terminal event was observed).
- `slot` and `turn_guard`: null except for Claude lanes (`slot` only with `--slot-pool`).
- `only_mcp`: the path of the file given with `--only-mcp` as the run directory keeps it, or null.
- `model_evidence.effort_status` is `resolved`, `unverified` or `not-applicable`.
- `completion.accepted`: always `null`; acceptance belongs to the parent.

When Codex fails with OpenAI's cybersecurity content filter (`flagged for possible cybersecurity risk`), `completion.execution.status` is `"provider-refused"`, `resumable` is `false`, `agent-run` exits 3, and `agent-run resume` refuses the run. Preserve the work and report the provider refusal; do not reroute around it.

## Launcher and tests

`sh sync links` links [dotfiles/base/.local/bin/agent-run](../dotfiles/base/.local/bin/agent-run) into `~/.local/bin`. The implementation lives under `tools/agent-run/src/` in XSH and runs on the repository's pinned XSH runtime.

Run the fixture suite from the repository root:

```sh
TMPDIR="$PWD/.work/tmp" sh tools/agent-run/tests/test.sh
```

The suite also runs `tools/agent-run/tests/xfx_workflow.sh`: the offline qwen4-layout check, plus the pinned-archive `qwen4-operator-workflow-in-pinned-xfx` and `acp-context-composition-in-pinned-xfx` cases when `XFX_REAL_ARTIFACT` names the pinned XFX archive.
