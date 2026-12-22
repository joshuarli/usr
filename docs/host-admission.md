# Host resource admission

On a Linux host with the experimental cgroup tree (`/sys/fs/cgroup/experimental`,
created by the [`experimental-cgroup`](../host/alpine/README.md) service), agent work
starts in its own budgeted leaf through the Niceforge launcher,
`doas smolrunners-launcher`. The launcher admits a leaf only while the committed
`memory.max` of every leaf in the tree fits the tree's cap (24G), so agent work
cannot push the production services on the same host into reclaim or OOM. On hosts
without the tree, such as macOS and Cloud, every command below starts directly,
as before.

`agent-admit` is the one entry point: it runs a command in
`experimental/CLASS/LEAF` with the requested budget, keeping the command's process
ID, terminal and environment. Every descendant stays in the leaf.
`agent-admit --help` documents its options.

## What is budgeted

| Work | Leaf | Budget |
| --- | --- | --- |
| Bridge workers: Codex, Pi SDK and FX supervisors | `agent/bridge-<backend>-<id>` | 4G memory, 4096 pids |
| New `claude`, `codex` and `pi` sessions started through the [launch shims](harness-lean.md#launch-shims), including `agent-run` lanes | `agent/<client>-<pid>` | 6G memory, 8192 pids |
| Heavy builds, benchmarks and qualification runs | `agent-admit --class bench` or `--class qualification` | Chosen per run with `--memory-max` |

Every launch through those shims is admitted, short ones such as
`codex login status` included, so outside a leaf even a probe needs room in the
tree. A session started inside a leaf, such as `codex` run by Claude's shell tool,
joins that leaf instead of taking another budget. A bridge worker always gets its own
leaf, even when the bridge runs in a session's leaf. `USR_SESSION_MEMORY_MAX` and
`USR_SESSION_PIDS_MAX` override the session budget for one launch.

Run a build that needs more than its session's headroom in its own leaf:

```sh
agent-admit --class bench --name stuff-release --memory-max 12G -- cargo build --release
```

## When the budget is full

The launcher refuses a leaf that does not fit with exit 75. Nothing starts.

- A shim or `agent-admit` exits 75 with the launcher's message. Wait for another
  leaf to finish and retry; never rerun the command outside the budget.
- The bridge returns a "host budget busy" error for that start and releases its
  admission lease, so the session can be retried. It never falls back to an
  unbudgeted worker. Any other launcher failure is a "host admission" error.

## Emergency opt-out

`USR_ADMISSION=off` starts the command directly, outside the budget, with a
warning on stderr. Use it only when admission itself is broken. The bridge reads
it from its own environment, so set it before the bridge server starts.

## Budgets and their evidence

The budgets come from runs in agent leaves on the Threadripper host, 2026-12-21:

- The Stuff workspace `cargo build --workspace --locked` with a fresh target and a
  warm kache peaked at 1.57G in a 12G leaf. In a 4G leaf, `cargo test --workspace
  --no-run` peaked at 974M anonymous memory; the leaf reclaimed page cache at its
  limit and nothing was OOM-killed.
- A quiet Claude Code session holds about 500M after a day. A session that builds
  in its own leaf does not: in `big-pile-of-zig` a session reached 5.8G anonymous
  in its 6G leaf and the group kill ended it, and in a second leaf three `zig`
  compiler processes reached 5.9G and took the session with them (2026-12-22). A Pi
  worker holds about 235M.
- One fat-LTO `-j8` build reached 8.3G resident, so builds of that size need their
  own `bench` leaf.

Workers get 4G because they run builds and tests but hold little themselves.
Sessions get 6G because `memory.oom.group` kills the whole leaf on OOM, which loses
the interactive session along with the build that caused it.

Commitment, not use, fills the tree: a 6G session reserves 6G whether it uses it or
not. On Threadripper the `niceforge` class is 8G: the persistent Niceforge CI
instance runs there in a container started with `--cgroup-parent=/experimental/niceforge`
(one 4 GiB guest at a time, about 0.6G of services, the rest page cache for the guest's
disk). With that and a 10G benchmark leaf committed, the 24G tree has room for one
session or one worker at once. Agent leaves were committed back to back for over 20
minutes on 2026-12-21, so the class was set while the tree was full: the leaves already
admitted kept their limits and new ones waited (exit 75) until the commitments fit.
Raising the cap is an owner decision.

## What is not budgeted

- **Login shells, ish and the tmux server.** They are the owner's control plane and
  must keep working when the tree is full. An OOM kill in a shared leaf would end
  every session in it.
- **Sessions that were already running** when admission was enabled. Moving a live
  session between cgroups requires signalling or migrating it, which the host rules
  forbid; such sessions are budgeted from their next start.
- **Clients started by absolute path** (`~/.local/bin/claude`) or from a GUI that does
  not inherit the shim PATH, and harnesses other than `claude`, `codex` and `pi`.
  They bypass the shims.
- **Directly launched guests.** `qemu-system` or `firecracker` started by hand
  bypasses the launcher; start a guest under `agent-admit` to budget it.
- **OpenRC services and cron jobs.** Production services have their own
  `memory.min` and `memory.low` protections outside the tree.

## How the environment crosses doas

doas resets the environment, so a command started under it would see root's `HOME`
and lose every variable the session set. `agent-admit` passes its environment to
the step inside the leaf through a private FIFO (mode 0600, in
`$XDG_RUNTIME_DIR/agent-admit` or `~/.cache/agent-admit`), so it is never written
to disk. That step restores the environment and execs the command as the calling
user. The writer exits as soon as the launcher refuses or the environment is read.
The bridge waits for a ready marker that the leaf writes just before the worker
starts, so an admission failure is reported synchronously instead of as a worker
that exited.
