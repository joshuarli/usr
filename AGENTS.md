# Dotfiles (`~/usr`)

This repository is the source of truth for my home configuration and machine setup. Edit this tree, never `~`.

Use the [README](README.md) to install. Shared instructions, standards, and tools work without membership in a particular software portfolio. Repository-specific operating policy stays in the repository or the shared policy it explicitly adopts. Personal host configuration and pinned usr dependencies remain in this tree.

`sh sync plan` previews home sync. Do not run `sh sync`, `host/macos/*`, `host/setup-*`, or reset scripts unless asked; they can alter the host or remove agent state. Run `sh sync links` only with `TARGET` set to a scratch home under `.work/`, and `sync tools` only with `HOME`, `XDG_DATA_HOME`, `XDG_STATE_HOME` and `XDG_CONFIG_HOME` set inside a scratch directory under `.work/`. For checks, use the narrow commands in [development checks](docs/development.md). Fix a link-reconciliation bug with a failing numbered case in `tools/sync/test_links.xsh` first.

## Owned automation: XSH first

Use XSH for new or substantially reworked usr automation. Keep POSIX sh at the minimal
bootstrap boundary or where the consumer requires a shell entry point. XSH is the only sync
executor (owner decision 2026-12-12): there is no Python executor rollback, and sync tests move
from comparing with a Python run to XSH behaviour and recorded fixtures. Python is deprecated:
add no `.py` file (`tools/python-allowlist` enforces it). Existing Python stays on that
shrinking allowlist until ported; when you rework one, port it and remove the Python entry
point once no caller needs it. Add no TypeScript or JavaScript file either:
`tools/js-allowlist` lists the ones that remain and why. Neither sync nor its bootstrap runs Python.

CI dogfoods the fleet's tooling as well, although usr sits outside the fleet. Workflows install toolchains through the fleet's own paths: `rustup toolchain install` reading a committed `rust-toolchain.toml`, `laputa-systems/buildlib/setup`, and the pinned musl toolchain image. Never use a third-party setup action such as `dtolnay/rust-toolchain`; see [CI toolchains](docs/development.md#ci-toolchains).

Each path belongs to one sync layer (see [sync](docs/sync.md)). Do not `cat` or `rg` binaries in `~/.local/bin`; use `git ls-files dotfiles/*/.local/bin` to list repository scripts.

## Where things are

Use the [repository map](docs/development.md#where-things-are) to locate component guides.
See [roadmap](docs/roadmap.md) for campaigns and [work/tickets](work/tickets) for deferred work.

## Background work

Every 15 minutes, check in on your background shells and processes: still
running as expected, or stuck, spinning, or past its timeout with no output
progress? Kill your own strays promptly; a hung QEMU, test server, or build
watcher left overnight is a bug in your session, not someone else's problem
to discover. Never kill, `pkill`, or `killall` processes you did not start;
if someone else's work saturates the host, report the load and work around
it instead of touching it.

## Verification

Read the [verification guide](docs/development.md#verification) for the affected area.
Use `TMPDIR="$PWD/.work/tmp"`. Run `sh sync check --plan --base REV` to select checks.
Direct checks and VM journeys run separately. Fixtures cannot verify live services.
After workflow or action changes run `gh actions-lock` and commit the lock.
Check actual quota or workflow evidence before claiming CI is unavailable and run
equivalent local checks if hosted execution is unavailable.
