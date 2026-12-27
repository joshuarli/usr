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

| Topic | Doc |
| --- | --- |
| Home sync, layers, tools, doctor, uninstall | [docs/sync.md](docs/sync.md) |
| Development checks and conventions | [docs/development.md](docs/development.md) |
| Agent setup and harness configuration | [docs/agent-setup.md](docs/agent-setup.md) |
| Lean harness defaults and launch shims | [docs/harness-lean.md](docs/harness-lean.md) |
| Instruction profiles | [docs/model-profiles.md](docs/model-profiles.md) |
| Harness switches, model policy ownership and generation | [harnesses.json](harnesses.json), [tools/policy/README.md](tools/policy/README.md) |
| Markdown audit | [tools/mdtool/README.md](tools/mdtool/README.md) |
| macOS process sandbox | [docs/sbx-spec.md](docs/sbx-spec.md) |
| Disk pressure, cleanup and worktree CoW | [docs/agent-disk-pressure.md](docs/agent-disk-pressure.md), [docs/worktree-cow.md](docs/worktree-cow.md) |
| Host CPU budget for heavy jobs | [docs/cpu-slot.md](docs/cpu-slot.md) |
| Host memory and pids budgets for agent work | [docs/host-admission.md](docs/host-admission.md) |
| Host-wide runaway CPU watcher | [docs/cpu-watch.md](docs/cpu-watch.md) |
| Current and future work, campaigns, and the resume handoff | [docs/roadmap.md](docs/roadmap.md) |
| Runtime independence and FX evidence | [core verification](docs/verification/runtime-independence.md), [CLI spike](docs/verification/runtime-independence-fx.md), [parity audit](docs/verification/fx-subagent-parity-audit-2026-11-19.md) |
| Pi profile | [docs/pi.md](docs/pi.md) |
| Agent mail hub, hooks and MCP registration | [docs/mail.md](docs/mail.md) |
| macOS preference management | [docs/macos-preferences.md](docs/macos-preferences.md) |
| Linux CPU power policy | [docs/power-policy.md](docs/power-policy.md) |
| Tailnet hardening runbook | [tailscale/TAILSCALE.md](tailscale/TAILSCALE.md) |
| Alpine provisioner | [host/alpine/README.md](host/alpine/README.md) |
| Candidate experiments and retained evidence | [tools/experiment/README.md](tools/experiment/README.md) |
| Cross-harness session extraction and handoff | [tools/session/README.md](tools/session/README.md) |
| Unified Codex, agy and Claude Code lane launcher | [docs/agent-run.md](docs/agent-run.md) |
| Agents that work in isolated boxes environments | [docs/swarm.md](docs/swarm.md) |
| InstaBox cloud Linux sandbox setup and use | [tools/instabox/README.md](tools/instabox/README.md) |
| Skills guide | [SKILLS.md](SKILLS.md) |
| Coding standards and the completion gate | [docs/agent-setup.md](docs/agent-setup.md#coding-standards) |
| Deferred work | [TODO.md](TODO.md) |
| Backlog commands and record format | [tools/todo/README.md](tools/todo/README.md) |

## Background work

Every 15 minutes, check in on your background shells and processes: still
running as expected, or stuck, spinning, or past its timeout with no output
progress? Kill your own strays promptly; a hung QEMU, test server, or build
watcher left overnight is a bug in your session, not someone else's problem
to discover. Never kill, `pkill`, or `killall` processes you did not start;
if someone else's work saturates the host, report the load and work around
it instead of touching it.

## Verification

Private GitHub repos can run Actions on GitHub Free within the account’s included compute allowance. Check the actual workflow or quota before calling CI unavailable, and run the equivalent checks locally when hosted execution is unavailable.

Test tiers are local unit and CLI fixture tests, subprocess integration tests, and a separate Alpine VM journey.

Run with `TMPDIR="$PWD/.work/tmp"`; interpreter and Node requirements are in [development checks](docs/development.md).

Each bullet names its tier. *Suite* checks run in `make test` (`SUITE` in `tools/checks/check_registry.xsh`), and CI runs them on every pull request. *Changed-only* checks run only for changed files: CI runs `sh sync check --full` on pull requests against the merge base, and `.githooks/pre-push` runs `sh sync check --changed` before a push. *Direct* checks run in neither; run them yourself.
- `make test` and `make lint`: the Pi offline SDK check isolates coordinator role markers from the invoking worker.
- `sync` CLI, links and ownership formats (suite): `tools/sync/test_links.xsh`, `test_integration.xsh`, `test_xsh_ownership.xsh`, `test_xsh_uninstall.xsh`.
- Tool-call hook conformance and baseline: `sh tools/hook-fastpath/tests/test.sh` (changed-only); `sh tools/hook-fastpath/replay.sh check --reference` (offline) and `bench --reference` (timed, separate from tests).
- `sync` installers and archives: `tools/sync/test_xsh_tools_*.xsh` (suite, except `test_xsh_tools_archive.xsh`: direct); agent-mail MCP registration and Intercom retirement: `tools/sync/test_xsh_bridges.xsh` (direct).
- GitHub Actions dependency pins: run `gh actions-lock` after changing a workflow or its action dependencies, and commit `.github/workflows/actions.lock` with the changes. Run `gh actions-lock --verify-local --fail-on-warning` offline (suite) and `gh actions-lock --verify` with GitHub authentication (CI).
- `mdtool` CLI and Markdown formats: `tools/mdtool/tests/mdtool-test.sh` (suite); `decide` CLI and JSON: `tools/decide/tests/test.sh` (suite).
- Changed-only: about 90 registered checks, including `tools/todo/tests/parity.sh`, `dotfiles/dsh-launcher-test.sh`, the `dotfiles/*-test.py` and `*-test.sh` launcher tests, and the skills, standards and power-policy checks. `sh sync check --plan` lists the ones a change selects.
- Worker bridge commands, provider processes and session records: `dotfiles/bridge-*-test.xsh` and `*-worker-test.xsh` (changed-only); the Pi SDK boundary: `sh tools/pi/tests/test.sh bridge_worker` (changed-only), which needs Node and the installed Pi runtime.
- Session inspector readers and handoff: `tools/session/tests/test.sh` (suite).
- Grok Build headless runner, lab and qualification gates: `tools/grok-pilot/tests/test.sh` (suite); pinned installer journey: `tools/sync/test_xsh_tools_grok.xsh` (suite).
- Pi release and runtime formats: `tools/sync/test_pi_release_install.xsh`, `tools/pi/tests/test_offline.xsh`, `tools/pi/tests/test_runtime_profiles.xsh` (suite).
- Policy generation and projections: `tools/policy/tests/run.sh` with `generate`, `pins` or `toggle` (suite); skills metadata: `dotfiles/skills-tool-test.xsh` (changed-only).
- Alpine provisioner CLI and configuration: `sh host/alpine/provision.sh --test` (`host/alpine/provision-test.xsh`), `host/alpine/tuning-test.xsh` (changed-only); VM journey is separate.
- macOS setup sequence: `host/macos/sync-test.xsh` through `host/macos/test.sh` (suite); macOS utilities: `host/macos/macos-test.xsh`, `lean-test.xsh` through `host/macos/test.sh` (changed-only).
- `src/wol.xsh` CLI: `dotfiles/wol-test.xsh` (suite); `src/su-exec.c`: `dotfiles/su-exec-test.xsh` (suite, Linux).
- Network endpoints and live provider behavior: none; fixture checks do not establish live service behavior.
- Performance workloads: `make bench` times validated `sync links`, `sync plan`, `mdtool` and `todo` journeys on scratch fixtures under `.work/bench` (see [benchmarks](docs/development.md#benchmarks)).
- Further component commands, platform prerequisites and fixture limits: `docs/development.md`.
