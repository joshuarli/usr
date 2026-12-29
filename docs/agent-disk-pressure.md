# Disk pressure and worktree cleanup

Proactive cleanup starts only when the system disk has **strictly less than 16 GiB available space**. A deterministic event hook measures space; agents do not poll, enumerate worktrees, or run `du` to decide whether a sweep is needed. Routine retirement of a stopped, accepted lane remains part of completing that lane. An explicit cleanup request also remains actionable on a healthy disk.

## Detection and cost

[`agent-disk-pressure`](../dotfiles/base/.local/bin/agent-disk-pressure) is an XSH tool (`tools/agent-disk-pressure/`, behind a POSIX sh launcher) that reads the counters with `fs.statvfs`. The measured path is `/` on Linux and `/System/Volumes/Data`, the writable boot volume, on macOS. Available blocks are those usable by the ordinary user, not blocks reserved for root. The threshold is absolute, not a share of the disk: `available < 16 * 2**30` in integer bytes, compared before display rounding. Exactly 16 GiB is healthy. `status` reports `threshold_bytes` alongside the informational `free_percent`. Invalid or unavailable counters do not authorize cleanup.

The ordinary healthy path performs one filesystem-capacity query and checks for an existing notice marker. It starts no subprocess, traverses no directory, runs no Git command, and creates no state. Where the pinned `usr-hook` binary is installed it answers the healthy path natively; without it, or when the installed launcher or its XSH modules differ from the ones the binary embeds, the hook runs this tool through the pinned XSH runtime. Either way it consumes no model tool call or extra model turn. No daemon, timer, cron job, or systemd service is installed.

The earlier Python implementation measured a 29.4 ms median complete hook invocation on a Linux development host; the XSH tool has no recorded latency measurement, and the native binary, not this tool, is the latency-critical path. There are no package dependencies beyond the pinned XSH runtime.

On a low reading, a stable nonblocking `flock` and an atomically replaced timestamp admit one notice per user/host every 30 minutes across harnesses resolving the same state directory. The helper takes a fresh reading under the lock before emitting. Observed recovery to >=16 GiB clears the notice episode and rearms immediately. The lock inode stays in place. State is under `${XDG_STATE_HOME:-~/.local/state}/usr-disk-pressure/<host-hash>/`; different home or state roots have separate notice claims.

The shared timestamp deduplicates notices; it is not a lock around arbitrary manual cleanup commands. A failed/unwritable state claim produces no cleanup request. `notify` and `status` report failures on stderr with exit 2; hook failures leave the unrelated task running. Use those commands when diagnosing a missing notice. No transcript, tool arguments, credentials, or repository inventory is retained.

## Harness coverage

| Harness | Automatic boundary | Behavior |
| --- | --- | --- |
| Codex | `SessionStart`, `PostToolUse` for Bash and edits | Informational `additionalContext`; no `Stop` continuation or tool-result replacement |
| Claude Code | `SessionStart`, `PostToolUse`, `PostToolUseFailure` for Bash/Edit/Write | Same shared helper and cooldown |
| Pi | `before_agent_start` through the global extension | Adds one custom message only on pressure; never starts a new turn |
| Other harnesses, or disabled hooks | First necessary shell command and an out-of-space failure | Run `agent-disk-pressure notify` in the same tool invocation, preserving the existing command's exit status; no standalone polling loop |

For a simple existing command, the POSIX shell fallback preserves its output and exit status even if the notifier fails. Replace `work_command` with that already-needed command; retain the original error handling when adapting a longer script.

```sh
(work_status=0; work_command || work_status=$?; agent-disk-pressure notify || :; exit "$work_status")
```

Known `USR_SCOPED_WORKER=1` processes and hook events carrying a child `agent_id` do not claim notices. Not every harness reports native-child identity on every event. A worker that receives a notice must relay it to its coordinator without expanding scope. Only the coordinator performs cleanup.

These are event-driven checks, not continuous disk monitoring. Idle sessions and a long-running tool that has not returned generate no new check. Pi checks at run entry, not within a long autonomous run. Unsupported/disabled harness adapters use the explicit one-shot fallback; an ENOSPC failure is another reason to use that fallback. Do not claim automatic mid-run coverage where there is none.

Event contracts: [Codex hooks](https://learn.chatgpt.com/docs/hooks), [Claude hooks](https://code.claude.com/docs/en/hooks), and the pinned [Pi 1.5.0 extension API](https://github.com/earendil-works/pi/blob/v1.5.0/packages/coding-agent/docs/extensions.md).

## Cleanup protocol

For personal cache cleanup, run `sweep --dry-run` from any directory, then `sweep` to apply. XSH's `fs.discover` finds project caches and Git repositories under your home, including Cargo `target/` directories and agent worktrees under `.work/`; other hidden directories, `~/Library`, and other volumes are skipped. On macOS, `~/Desktop`, `~/Documents`, `~/Downloads`, `~/Movies`, `~/Music`, and `~/Pictures` are also skipped because opening those privacy-protected directories can block while the system waits for a consent decision. A project cache outside `.work/` is removed only when every entry in it is older than `--days`, so trees an active project keeps rebuilding stay. Caches under `.work/` are removed regardless of age because agent scratch is disposable; open files still protect a cache that is in use. The same scan finds bare repositories, and `git gc` runs once for each object store, including one shared by linked worktrees. Before `git gc`, `sweep` deletes merged local branches without fetching: the local default branch must equal its `origin` tracking ref, and the default branch, branches checked out in any worktree and branches `git branch -d` would refuse are kept. A repository with `gc.auto=0` in its own config is skipped for both. Repository roots and object stores must resolve inside your home. A nested repository whose files are tracked by an enclosing repository is skipped, since `git gc` would rewrite that enclosing checkout's tracked fixture data. `sweep DIR` limits the scan to DIR, which must resolve inside your home; the npm, uv and Go cache pruning is then skipped unless DIR is your home directory. `--jobs` sets project cleanup and Git parallelism, and `--days` sets the age threshold for project and Go build cache entries. Go entries also respect Go's minimum retention window of five days and one hour. Run `sweep --help` for the supported caches and defaults.

The [`cleanup` skill](../dotfiles/base/.agents/skills/cleanup/SKILL.md) owns the bounded pass. A notification requests an assessment; it grants no permission to remove somebody else's work.

1. Run `agent-disk-pressure status` immediately before a proactive batch. Exit 1 and `below_threshold: true` mean pressure. Exit 0 means stop; exit 2 means no trustworthy decision. Recheck after the batch and before another.
2. Limit candidates to recorded owned worktrees and positively identified stale scratch in the current campaign. Verify that reclaiming them can relieve the system volume. Do not turn pressure into a home-directory or repository-fleet sweep.
3. Establish completion and quiescence independently. A clean checkout may still have a running build or agent. Preserve active, leased, locked, dirty, parked and unknown-owner lanes.
4. From the surviving integration checkout, preview `worktree-retire <lane> --into <integration-head> --dry-run`, then retire only after reviewing its integration evidence and ignored files. A lane is integrated when its HEAD is an ancestor of the integration revision, when that revision carries its exact net changes, or when every lane commit has an equal patch there (`git cherry` reports only `-`) and no later commit touches the lane's paths; the last two keep the branch. The dry run reports an unintegrated lane before it lists ignored files. Before deregistering anything, `worktree-retire` refuses a lane holding paths the caller cannot delete (owned by another uid, such as root-owned container output, or directories lacking owner rwx), naming them and the `chmod -R u+rwX` or container `chown -R` that fixes them. A lane directory whose registration is already gone, left by an interrupted removal, is finished by rerunning the same command: it deletes the directory after the same ownership check and leaves its branch untouched. The dry run lists any linked submodule worktrees it would remove first; a dirty, locked, detached-without-surviving-ref, standalone, or nested submodule keeps the lane. A bridge lease held by a terminal session is settled through `subagent-bridge inspect` and released before removal, while a running session's lease still blocks. A strict native-only parent keeps a leased worktree without invoking the bridge; inspect and settle that lease from an authorized bridge-capable session before retrying. `USR_DELEGATION=native` alone still permits lease inspection. The lane's own `.work/` is disposable and needs no flag, unless `.work/wt` holds another worktree. Neither does an ignored directory with a valid `CACHEDIR.TAG`, such as cargo's `target/`. Use `--discard-ignored` only for individually reviewed disposable data. Never pass `--force` or recursively delete a worktree.
5. Stop once free space is >=16 GiB, the reading is unknown, or no safe candidates remain. Report a blocker once and continue the original task where feasible. Do not repeatedly rescan the same fruitless inventory.

## Offloading large artifacts to Drive

When local caches cannot cover the shortfall, large build artifacts (tarballs, toolchains, VM images) can be staged in Google Drive with the official [`gwscli`](https://developers.google.com/workspace/guides/workspace-cli) and deleted locally. Verified 2026-12-12 with `gwscli` 1.0.6: a 5 MiB binary uploaded with `create_file --filePath` and downloaded with `download_file_content -o` came back byte-identical (`cmp` clean).

One-time setup per machine (interactive; do not run headlessly):

```sh
curl -fsSLO https://dl.google.com/workspace-cli/install.sh
GWSCLI_INSTALL_DIR=~/.local/bin bash install.sh
gwscli auth setup --oauth_client_file=/path/to/client_secret.json
gwscli auth login drive
```

`auth setup` needs a Desktop-app OAuth client with the Drive MCP APIs enabled; the [personal-mode setup](https://console.cloud.google.com/auth/overview/personal?apis=ws,wsmcp,tasksmcp&clientType=desktop&isAgent=true) creates the project, client, and test-user entry in one pass. Upload and download:

```sh
gwscli drive create_file --title <name> --filePath <path> \
  --contentMimeType application/octet-stream --disableConversionToGoogleType
drive-artifacts stash --file-id <id> --title <name> --bytes <n> --local-path <path> --reason disk-pressure
drive-artifacts fetch --file-id <id> --to <path>
```

Limits: the `drive.file` grant covers only files the CLI created, plus read-only metadata elsewhere; `trash_file` requires a human approval answer, so run it in your own terminal. The [cleanup skill](../dotfiles/base/.agents/skills/cleanup/SKILL.md) reclaims registry entries during a sweep. Never stage secrets or credentials; they do not belong in Drive artifact storage.

Completed-lane retirement is separate: review, integrate, verify, stop the worker, retire its exact checkout. Claude's [WorktreeRemove contract](https://code.claude.com/docs/en/hooks#worktreeremove) explicitly leaves hook-created subagent worktrees behind when the subagent finishes; the coordinator cannot delegate this responsibility to that hook.

The Codex Stop hook runs `codex-campaign-closeout` to account for explicitly named lanes when ending a campaign. It must not infer ownership from every registered worktree or repeatedly manufacture cleanup turns. See [campaign closeout](../dotfiles/base/.agents/skills/orchestrate/references/codex-closeout.md).

## Installation and verification

After pulling `usr`, use the normal [sync workflow](sync.md). Preview with `sh sync plan`; apply with `sh sync` on the intended host. Review the new Codex hooks in `/hooks` and start a fresh session. Existing instruction-hook positions and trust records are preserved; new hook trust is not fabricated. Claude reads the new settings in a fresh session; Pi discovers its extension on startup or `/reload`.

Useful checks:

```sh
agent-disk-pressure status
agent-disk-pressure notify
sh dotfiles/xsh-test.sh disk-pressure
sh dotfiles/xsh-test.sh pi-extensions
```

The tests cover strict lower/equal/upper thresholds, user-available blocks, the macOS volume choice, fresh recovery, concurrent processes, shared cooldown, corrupt/future state, symlink and FIFO refusal, unknown/error behavior, child suppression, actual configured command execution, fallback exit-status preservation, and Pi's silent/low/error paths. Linux fixture proof does not establish live macOS hook behavior or end-to-end model compliance. No test runs cleanup against a real home or repository.

For copy-on-write worktree choices and a bounded evaluation plan, see [worktree CoW research](worktree-cow.md).
