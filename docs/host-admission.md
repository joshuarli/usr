# Host resource admission

On a Linux host with the experimental cgroup tree (`/sys/fs/cgroup/experimental`,
created by the [`experimental-cgroup`](../host/alpine/README.md) service), bridge workers
and heavy builds start in their own budgeted leaf through the Niceforge launcher,
`doas smolrunners-launcher`. The launcher admits a leaf only while the committed
`memory.max` of every leaf in the tree fits the tree's cap (32G), so agent work
cannot push the production services on the same host into reclaim or OOM. On hosts
without the tree that [declare no limits](#limits-a-host-declares), such as macOS and
Cloud, every command below starts directly.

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
agent-admit --class bench --name stuff-release --memory-max 4G -- cargo build --release
```

Start low and raise the size when a job is killed at its limit: a reservation counts in full against the
tree while the job runs, whether or not it is used.

## Limits a host declares

iac's `inventory/hosts.toml` can declare limits for a host. They reach usr in the rendered
`tools/sync/hosts.json`, where `agent-admit` finds the record whose name is the host's
own (`uname -n` up to the first dot).

| Field | Meaning | Declared by |
| --- | --- | --- |
| `memory_reserved` | Memory that leaves may not use, so that ssh and the tailnet stay reachable. The tree may hold at most `MemTotal` less this. | boxes: 448M |
| `cpu_lanes` | How many leaves the CPU sustains. Declared together with `memory_reserved`. | boxes: 1 |
| `disk_free_min` | Free space below which no work starts. | threadripper: 32G |

**Memory and lanes fail closed.** Such a host must have a tree whose `memory.max` is within
its limit. Without one, `agent-admit` exits 78 and starts nothing. It also exits 78 when it
cannot read the registry.

**Lanes are reserved as memory.** Each leaf gets at least the tree's `memory.max` divided by
`cpu_lanes`, so its `memory.max` can be larger than `--memory-max` asked for. The launcher then
refuses one leaf too many under its own lock, without a second count that could race. The lanes
are declared because a shared-core VM such as boxes cannot see its own throttling: it sustains
about 0.14 of a core after a burst.

**The disk floor is checked when work starts.** `agent-admit` compares it with the space the user can
use (the available column of `df`) on the filesystem of the working directory, with or without a
tree. Work that has started can still fill the disk. Threadripper admits new work
with at least 32 GiB available. This threshold governs admission only. A Niceforge
load gate previously failed with 1–3% of the 1.8 TB free and passed with 14%.
The 32 GiB setting falls within that failure range. Check available space and
expected growth separately before starting a disk-intensive workload.

**A reserve sizes the tree.** On a host that declares one, the provisioner writes it to
`/etc/conf.d/experimental-cgroup`, and the service sets the tree's `memory.max` to `MemTotal` less the
reserve at every start, because a kernel update can move `MemTotal`. `memory.high` is then `max`, so one
lane may fill the tree and is ended by its own limit, and `niceforge` gets 0, because the launcher
counts that class as committed.

boxes keeps 448M of about 963M. On 2026-12-23, after a reboot, three commands in a row filled its 515M tree
and were killed inside their leaf. `MemAvailable` never fell below 161M, and all 40 ssh logins made
meanwhile succeeded. The host therefore takes one small command at a time, never a bridge worker.

## The launcher

`tools/sync/launcher.pin.json` pins `smolrunners-launcher` by digest to a prerelease of the private
Niceforge repository, for x86_64 and aarch64. The provisioner installs it as `/usr/local/bin/smolrunners-launcher`,
owned by root, on every host that declares a reserve. It does not download it, because a control-plane
host holds no GitHub credential. `LAUNCHER_FILE` names a local copy instead:

- With a copy that is missing, not a regular file or not the pinned bytes, provisioning stops before
  its first change.
- Without `LAUNCHER_FILE`, a host that has no launcher goes without one: provisioning reports it as
  `skipped` and finishes. It passes when the pinned launcher is installed and stops when another build is. That includes a launcher installed by other means on a host without a reserve.

Deliver both the launcher and the `usr` commit from a host that can reach GitHub. Run this in a clean `usr`
checkout there, at the commit to install, with `host` set to the target's ssh name:

```sh
pin=tools/sync/launcher.pin.json
arch=$(ssh "$host" uname -m)
target=$(jaq -er --arg arch "$arch" '.targets[$arch]' "$pin") || exit 1
mkdir -p .work/tmp
gh release download "$(printf '%s' "$target" | jaq -r .tag)" --repo "$(jaq -r .repo "$pin")" \
  --pattern "$(printf '%s' "$target" | jaq -r .asset)" --output .work/tmp/launcher
printf '%s  %s\n' "$(printf '%s' "$target" | jaq -r .sha256)" .work/tmp/launcher | sha256sum -c
git bundle create .work/tmp/usr.bundle "$(ssh "$host" git -C usr rev-parse HEAD)..HEAD"
ssh "$host" 'mkdir -p delivery && cat >delivery/launcher' <.work/tmp/launcher
ssh "$host" 'cat >delivery/usr.bundle' <.work/tmp/usr.bundle
ssh "$host" "cd usr && git fetch ../delivery/usr.bundle HEAD && git checkout --detach $(git rev-parse HEAD)"
ssh "$host" 'doas env INSTALL_MODE=control-plane LAUNCHER_FILE=$HOME/delivery/launcher sh usr/host/alpine/install.sh'
```

When it asks for a reboot, reboot the host first with `doas /sbin/reboot`. Then check it with
`ssh "$host" 'doas sh usr/host/alpine/verify.sh control-plane'`.

A new launcher needs a new Niceforge release (its `docs/operations.md` has the build) and a new pin.

## When the budget is full

The launcher refuses a leaf that does not fit with exit 75. Nothing starts.

- `agent-admit` exits 75 with the launcher's message. Pass `--wait 10m` to
  queue for room instead of writing a retry loop; it exits 75 if none appears in
  time. Never rerun the command outside the budget.
- `agent-admit` removes the leaf when its job ends, so the reservation is free within
  about a second. A process that outlives the command keeps the leaf; if it ends more than 5 s later,
  the leaf stays committed until its name is used again or a later admission finds it empty and 60 s old.
- Below the disk floor it also exits 75, naming the floor and the free space, and `--wait` waits
  for space the same way.
- A size that is larger than the host's limit or the tree's cap exits 69 at once, even with
  `--wait`, because no other leaf's end makes room for it. For a bridge worker, the bridge says
  that this host can never hold one, so on boxes a 4G worker is refused for good.
- While the host is busy, `worker_start` and `worker_resume` ask again every 5 s for up to 45 s
  in the same session. After that the bridge returns a "host budget busy" error with the
  launcher's reason, such as a full budget or a disk below the floor, and releases its
  admission lease, so the session can be retried. It never falls back to an
  unbudgeted worker. Any other launcher failure is a "host admission" error.

## What each job used

`agent-admit` adds one line for each job to `~/.local/state/agent-admit/jobs.tsv`, also when the job was
refused. When the bridge asks a second time why a start was refused, that adds no line. The columns are the UTC
end time, class, leaf, requested bytes, granted bytes, seconds waited, seconds run, peak bytes, exit status, and
the bytes read from and written to disk; `agent-admit --help` defines them. The disk counts are the leaf's `io.stat`. They leave out what a container engine wrote for the job and
what the kernel wrote back after the job ended. The peak is the leaf's
`memory.peak`, which includes page cache, so it is an upper bound of what the job needed. The command line
is never written, because it can hold secrets. To list the jobs that waited longest:

```sh
sort -t "$(printf '\t')" -k6,6nr ~/.local/state/agent-admit/jobs.tsv | head
```

Compare requests with peaks before asking for more capacity. In the first 21 hours of records
(2026-12-24 to 12-25), the jobs of 20 seconds and more reserved 481 GB-hours and peaked at 359, so most
reservations fit. The waste was in 4 GB: 122 of its 224 jobs peaked below 1 GB, and 212 of the 274
refusals were requests for 4 GB. Reserve 1 or 2 GB for a command that does not compile or start a VM.
The jobs of 30 seconds and more that reserved 12 GB until 2026-12-25 used 15% of it on average (31 jobs), and none
passed 8.4 GB. The examples here and in `--help` asked for 12 GB; that size was copied from them.

## Send the job records to Stats

`agent-admit-stats` sends the lines of `jobs.tsv` that [Stats](https://github.com/joshuarli/stats) does not have
yet, and exits. `agent-admit` does not call it or wait for it. Without `~/.config/agent-admit/stats.json` it does
nothing, so a host reports only once it has that file.

An event is `job.agent`, `job.bench` or `job.qualification`, with its end time, its run time and
`waited_ms`, `requested_bytes`, `granted_bytes`, `peak_bytes`, `exit_code`, `read_bytes` and `written_bytes`. The leaf's name, the command and
paths never leave the host; the event ID is a SHA-256 made from the whole line.

| Status in the record | Outcome | Error code |
| --- | --- | --- |
| `refused` | `failed`, 0 ms | `admission.refused` |
| `137`, with a peak at the granted memory | `failed` | `exit.memory_limit` |
| Any other status, and `-`, a job without `--wait` | `ok` | |

A failure is therefore something that admission did to a job. How the command itself ended is only in `exit_code`,
which a job without `--wait` does not have: a failing test is not a fault of the host. Events of release `1`, sent until
2026-12-26, counted every status but `0` as a failure.

The record does not say why a job was killed. `exit.memory_limit` is therefore an inference: signal 9 at the limit is
the kernel's out-of-memory kill unless someone sent that signal by hand. A size that can never fit (exit 69) leaves
no line, so Stats does not see it.

**Set it up.** The configuration and the token file must be closed to other users. `host` is the ID under which Stats
has registered this machine, and the `finite` service `agent-admit` must list it:

```json
{"endpoint": "https://stats.17166969.xyz", "service": "agent-admit", "host": "h_...", "token_file": "/home/josh/.config/agent-admit/stats-token"}
```

Then add this line to the user's crontab. The file `stats-last` holds what the last run printed:

```text
*/5 * * * * /home/josh/.local/bin/agent-admit-stats >/home/josh/.local/state/agent-admit/stats-last 2>&1
```

**What it keeps.** `~/.local/state/agent-admit/stats-sent.json` says how many bytes of the record are settled, and
their SHA-256. By that digest the program recognizes the file after its rotation to `jobs.tsv.1`. The event ID
is made from the line, so a line that is sent twice counts once. To send the last 7 days again, delete the file.

- Two jobs can have the same line. The second and later copies in one file get their own IDs. Copies on both sides of
  a rotation count as one job.
- When Stats does not answer, limits the rate or refuses the token, the rest waits for the next run, and the exit status is 1.
- A line is dropped, and counted in the output, when it is older than 7 days, ends in the future, is not a whole record, or
  is refused by Stats on its own.
- After two rotations between two runs, the lines of the lost file are never sent. That takes about 13,000 jobs.

A run with nothing to send took 17 ms and 15 MB on Threadripper on 2026-12-24, and 62 ms with a full 1 MiB record.

**What limits our builds?** From a Stats checkout, with `statsctl` as its `AGENTS.md` describes:

```sh
statsctl observe application --service agent-admit --by outcome --window 24h
statsctl hosts --window 24h
```

The first shows how many jobs were refused or killed at their memory limit and how long all jobs ran, and
the second which resource limited each machine. `statsctl` does not add up
waiting times, list error codes or count commands that ended with an error. This read does, for at most 5,000 jobs:

```sh
now=$(date +%s)
curl -fsS "https://stats.17166969.xyz/api/observe/agent-admit/external?from=$((now - 86400))000&to=${now}000&limit=5000" |
  jaq -r '[.events[].event] | group_by(.operation)[] | "\(.[0].operation): \(length) jobs, waited \([.[].work.waited_ms] | add / 60000 | round) min, refused \([.[] | select(.error.code == "admission.refused")] | length), killed at the memory limit \([.[] | select(.error.code == "exit.memory_limit")] | length), command failed \([.[] | select(.outcome == "ok" and (.work.exit_code // 0) != 0)] | length)"'
```

Long waits and refusals mean that the committed budgets are full; many kills at the limit mean that requests are too small.

`tools/admission-stats/src/stats_producer.xsh` is a verbatim copy from Stats, pinned in `stats_producer.lock`. Never edit it: copy it again
as [its README](https://github.com/joshuarli/stats/blob/master/packages/xsh-producer/README.md#copy-it-into-a-consumer) says.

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

Workers get 4G because they run builds and tests but hold little themselves. Their peaks do not
support less. On 2026-12-23 three live bridge leaves had peaked at 823M, 1.94G and the full
4G; that one had reached its limit 22,588 times without an OOM kill, so part of its peak was
reclaimable page cache, and how much it needed is not known. On 2026-12-22 leaves had peaked at
312M to 1.3G, with 170M to 220M of anonymous memory in each worker.
Commitment, not use, fills the tree. On Threadripper the `niceforge` class is 8G: the
persistent Niceforge CI instance runs there in a container started with
`--cgroup-parent=/experimental/niceforge` (one 4 GiB guest at a time, about 0.6G of
services, the rest page cache for the guest's disk). That leaves 24G for builds and
workers. `memory.high` 28G slows the tree and reclaims from it before the cap. The cap
was 24G until 2026-12-22, when one session, Niceforge and one 10G build filled it while
the tree used about 7G.

A background daemon started by a build keeps the build's leaf, and its commitment, alive
until the daemon exits. From release `641def0c` (2026-12-31), a `kache-engine` daemon that
Kache started itself exits after five minutes without a connection. Daemons from older
releases never exit: on 2026-12-31 two of them held 6G. If a leaf outlives its command, read
its `cgroup.procs`.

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
