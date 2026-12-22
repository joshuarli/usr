# Host resource admission

On a Linux host with the experimental cgroup tree (`/sys/fs/cgroup/experimental`,
created by the [`experimental-cgroup`](../host/alpine/README.md) service), bridge workers
and heavy builds start in their own budgeted leaf through the Niceforge launcher,
`doas smolrunners-launcher`. The launcher admits a leaf only while the committed
`memory.max` of every leaf in the tree fits the tree's cap (32G), so agent work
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
| Heavy builds, benchmarks and qualification runs | `agent-admit --class bench` or `--class qualification` | Chosen per run with `--memory-max` |

A bridge worker always gets its own leaf. Interactive sessions are
[not budgeted](#what-is-not-budgeted).

Run a heavy build or test suite in its own leaf:

```sh
agent-admit --class bench --name stuff-release --memory-max 12G -- cargo build --release
```

## When the budget is full

The launcher refuses a leaf that does not fit with exit 75. Nothing starts.

- `agent-admit` exits 75 with the launcher's message. Pass `--wait 10m` to
  queue for room instead of writing a retry loop; it exits 75 if none appears in
  time. Never rerun the command outside the budget.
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
- A Pi worker holds about 235M.
- One fat-LTO `-j8` build reached 8.3G resident, so builds of that size need their
  own `bench` leaf.

Workers get 4G because they run builds and tests but hold little themselves.
Commitment, not use, fills the tree. On Threadripper the `niceforge` class is 8G: the
persistent Niceforge CI instance runs there in a container started with
`--cgroup-parent=/experimental/niceforge` (one 4 GiB guest at a time, about 0.6G of
services, the rest page cache for the guest's disk). That leaves 24G for builds and
workers. `memory.high` 28G slows the tree and reclaims from it before the cap. The cap
was 24G until 2026-12-22, when one session, Niceforge and one 10G build filled it while
the tree used about 7G.

A background daemon started by a build keeps the build's leaf, and its commitment, alive
after the build ends. A `kache-engine` daemon held a 10G leaf this way for seven minutes on
2026-12-22. If a leaf outlives its command, read its `cgroup.procs`.

## What is not budgeted

- **Login shells, ish and the tmux server.** They are the owner's control plane and
  must keep working when the tree is full. An OOM kill in a shared leaf would end
  every session in it.
- **Agent sessions** (`claude`, `codex`, `pi` and other harnesses). They had 6G leaves
  until 2026-12-22, when out-of-memory kills ended at least four sessions in one day. Two
  were a Claude process holding 163M, killed because tests it had started filled the leaf.
  Clearing `memory.oom.group` does not fix this: in seven of seven trials with a 170M
  parent and 16 growing children in one leaf, the kernel still killed the parent, because
  each child is small when the limit is first reached. A session's own small commands
  therefore run unbudgeted, and it must start heavy ones through `agent-admit`.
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
