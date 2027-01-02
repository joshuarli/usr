# Development checks

## Run checks

Run the narrowest check that covers the change. The table lists the per-file runner for each area. Run checks with `TMPDIR="$PWD/.work/tmp"` and Python 3.11 or newer.

Local tests cover CLI and filesystem behavior with fixtures. Network services, provider accounts, privileged operations, and actual host mutations require separate verification. The Alpine VM journey exercises provisioning in a disposable VM.

`sh sync check --plan` lists the checks that cover your uncommitted changes (add `--base REV` to include commits since REV), why each was selected, which cannot run on this host, and which changed paths no check covers; `sh sync check --changed` runs them, as many at a time as half the host's CPUs, and reports each exit code in plan order. The table is generated from `tools/checks/check_registry.xsh`; run `sh sync check docs` after editing the registry (`sh sync check docs --check` verifies it).

`sh sync check` (and `make test`, which runs it) runs every check in `SUITE` in `tools/checks/check_registry.xsh` (driven by `tools/checks/check_driver.xsh` on the pinned XSH runtime) even after one fails, as many at a time as the host has CPUs (`SYNC_CHECK_JOBS=N` sets the limit, `1` runs them in sequence), prints a summary of each check's exit status and duration to stderr in the order they started, and exits nonzero when any check failed. Each check's output is printed under an `== ID` heading when that check finishes, so concurrent checks do not interleave. The costliest checks start first, by the seconds recorded in `COSTS` in the registry; record a new check that takes more than about 10 seconds there. `--shard K/N` runs one of N parts balanced by those costs, and the parts together run every check once. `--only ID[,ID...]` runs just those registered checks, in order, with the same output and exit status; it cannot run per-file checks and rejects `--plan`, `--changed`, `--full`, `--json`, `--shard` and `--base`. The XFX/XD qualification runner uses it (`tools/xfx-adoption/qualify.xsh --verify`) to re-run the checks named by pass rows. Checks run side by side, so they share the checkout and must not rely on being alone: give each its own scratch directory under `TMPDIR`.

`--changed --json` records a `tree_fingerprint` for each executed check. It covers HEAD, staged and unstaged tracked changes, and untracked non-ignored files; it excludes ignored files, dependencies, and the environment.

`.githooks/pre-push` runs `sh sync check --changed --base REMOTE_SHA --base MAIN_BASE` for each pushed ref, where `MAIN_BASE` is the ref's merge base with `origin/main`, and the push fails when it exits non-zero. Repeated bases select only the paths that differ from every base, so merging `main` into a branch does not rerun the checks for `main`'s own changes; `main` passed them when it was pushed. A check that passed on the same tree (HEAD, index, working-tree changes and untracked files) is not run again: `sh sync check --changed` records each pass under the repository's git directory and reports it as `exit 0 (passed on this tree before)`. GitHub closes the push's ssh connection when the hook runs for about ten minutes, so before a push whose checks take that long, run `sh sync check --changed` with the bases the hook will use; the hook then reuses those passes. A new branch uses only its merge base, a deletion is not checked, and a ref that is not the checked-out commit is refused because the checks read the working tree. The Ubuntu CI jobs each run one shard of `sh sync check --full --base HEAD^1`: the suite and the checks for the changed files, each once. `HEAD^1` is the base branch tip of the merge commit a pull request job checks out, so a change that touches only a changed-only check's inputs (`dotfiles/base/.local/bin/dsh` selects `dsh`) runs that check before merge. Pushes to `main` skip CI, so this is their only gate; `git push --no-verify` is the only way around it. Link it once per clone with `ln -s ../../.githooks/pre-push "$(git rev-parse --git-common-dir)/hooks/pre-push"`.

Git runs a second set of hooks in clones and worktrees with a remote under `joshuarli` or `laputa-systems`. `dotfiles/base/.config/git/config` includes `owned-hooks.gitconfig` for those remotes on any host, and each hook runs `dotfiles/base/.config/git/owned-hook`, which activates only when an owned-repository remote is on `github.com` or the configured forge host (`GH_HOST`, validated like `sync_fetch`, excluding `github.com`). They run beside a repository's own `.git/hooks`. No other clone runs them, so committing in a third-party checkout never executes its hook configuration.

`owned-hook` starts `tools/owned-git-hook/hook.xsh` on the pinned XSH runtime. A `laputa-systems` clone always gets the checks; a `joshuarli` clone gets them when it has an `owned-hooks.toml` at its root.

- `commit-msg` refuses a subject that breaks the Conventional Commits rule in the Working Contract. Merge, revert and fixup subjects pass.
- `pre-commit` checks the staged paths: JSON, TOML and YAML syntax with duplicate keys, private keys, added files over 2048 KB that Git LFS does not store, paths that differ only in case, and conflict markers while a merge or rebase is in progress. It reads the working tree and changes nothing, so a partly staged file is checked as it is on disk. Fixture, test, corpus and vendor directories are excluded.

When a repository needs a file the hook refuses, list it in `owned-hooks.toml`: `exclude = ["path/to/file.json", "directory/"]`. An entry is an exact path, or a directory when it ends in `/`. That is the only setting, and a malformed file refuses the commit.

The YAML check follows YAML 1.2: the closing bracket of a multi-line flow collection must be indented deeper than its parent key, and keys that mean the same value, such as `1` and `01`, are duplicates.

When the pinned runtime is not installed, the hook prints a notice and lets the commit through; it never downloads one. `sh sync` installs the runtime. Every other failure refuses the commit: a damaged runtime, a runtime that rejects the program, or an error inside the program. If the hook itself is broken, commit its repair with `--no-verify`. A Git release that does not read `hook.<name>` configuration runs neither hook, and `--no-verify` skips both.

The `python-allowlist` check (`tools/python-allowlist/check.xsh`, run through the pinned XSH runtime by `sh tools/python-allowlist/check.sh`) fails when a tracked or untracked, non-ignored `*.py` file, or text file whose first line is a Python shebang (`^#!.*python`), is missing from `tools/python-allowlist/allowlist.txt`, and when an allowlisted path no longer exists. A line that starts with `#` in the allowlist is a comment; each remaining entry says why it stays. Python is deprecated here: write new automation in XSH, and remove a path from the allowlist in the commit that deletes or ports it.

The `js-allowlist` check (`sh tools/js-allowlist/check.sh`) does the same for `*.ts`, `*.tsx`, `*.mts`, `*.cts`, `*.js`, `*.jsx`, `*.mjs` and `*.cjs` files against `tools/js-allowlist/allowlist.txt`. There, a `#` line is the reason for the paths below it, up to the next blank line, and a path without one fails.

The `xsh-fs-lint` check (`tools/xsh-fs-lint/check.xsh`, run by `sh tools/xsh-fs-lint/check.sh`) counts bare file predicates (`.is_dir(`, `.is_file(`, `.exists(`), `.chmod(` calls and direct HTTP calls (`net.request(`, `net.download(`, which belong in `sync_net.xsh`) in each `tools/sync/*.xsh` file except the `test_*_driver.xsh` drivers, and compares them with `tools/xsh-fs-lint/baseline.txt`, one `RULE PATH COUNT` line per rule and file. XSH's `Path.is_dir` does not follow a final symlink where Python's does (`a4da6251`), and a plain directory `chmod` clears an inherited set-group-ID bit (`884fc40e`, `e616736f`, `3454a818`), so predicates belong in `sync_locked.xsh` (`followed_dir`, `followed_file`, `lexists`) and directory modes in `sync_ownership.xsh` (`set_directory_mode`, `make_private`); those two modules are exempt for their rule. Every other file is ratcheted: the check fails when a count rises, when a count falls without the baseline following (the message gives the line to write), when a baselined file no longer exists, and when a baseline line names an exempt module or driver. The `chmod` rule cannot tell a directory from a file, so a file `chmod` such as an executable's `493` is baselined too; raise a count only for a call that cannot go through those helpers.

When changing workflow dependencies, run `gh actions-lock` with GitHub authentication and review the commits in `.github/workflows/actions.lock`. GitHub Actions runs the locked commits for onboarded workflows, including transitive actions. CI runs `gh actions-lock --verify` to check provenance. The local coverage check runs offline and reports a skip if `gh actions-lock` is unavailable. The `gh` installed by `sh sync tools gh` includes the command.

<!-- checks:begin -->
| Changed | Run |
| --- | --- |
| compact work intake | `TMPDIR="$PWD/.work/tmp" sh tools/work/test.sh` |
| `sync check` planner and check registry | `TMPDIR="$PWD/.work/tmp" sh tools/checks/tests/test.sh` |
| `dotfiles/base/.local/bin/sbx` or its policy spec | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh sbx` and on macOS `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh sbx --live` |
| `tools/decide` | `TMPDIR="$PWD/.work/tmp" sh tools/decide/tests/test.sh` |
| Pi Git tool-call guard | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh pi-extensions` (no Pi login or network) and `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh shell-guard` |
| Pi profile and extensions | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh pi-extensions` (no Pi login or network), `sh dotfiles/xsh-test.sh pi`, and `TMPDIR="$PWD/.work/tmp" sh tools/pi/tests/test.sh provider_switches` (uses the installed Pi runtime; no provider requests) |
| git hooks and worktree helpers | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh pi-extensions` (no Pi login or network), `sh dotfiles/reset-agents-test.sh`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh owned-git-hook`, `shellcheck -s sh dotfiles/base/.config/git/owned-hook`, `(cd dotfiles && sh worktree-remove-test.sh)`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh worktree-retire`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh worktree-prepare`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh disk-pressure`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/codex-campaign-closeout-test.sh`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh claude-osc7577`, and `shellcheck -s sh dotfiles/base/.local/bin/claude-osc7577` |
| Pi release pin, installer, launcher, or SDK closure | `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_pi_release_install`, `TMPDIR="$PWD/.work/tmp" sh tools/pi/tests/test.sh offline`, and `TMPDIR="$PWD/.work/tmp" sh tools/pi/tests/test.sh runtime_profiles` |
| Pi bridge installation or MCP registration | `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_pi_bridge_offline` (in a disposable checkout) |
| Agent mail hub, clients, and hooks | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh mail` |
| `tools/subagent-bridge` | `TMPDIR="$PWD/.work/tmp" sh tools/pi/tests/test.sh bridge_worker` (uses the installed Pi runtime; no provider requests), `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh bridge-native` (with every JavaScript command trapped), `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh pi-host`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh bridge-scope-check`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh provider-access`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh host-admission`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh codex-worker`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh fx-worker`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh xfx-worker`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh bridge-fx` (slow) (uses the installed FX release; no provider requests), `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh pi-worker`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh bridge-stores`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh fx-supervisors`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh bridge-cli`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh bridge-mcp`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh bridge-worker`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh bridge-routes`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh bridge-effects`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh bridge-records`, and `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh bridge-sessions` |
| Alpine provisioner (`host/alpine`) | `TMPDIR="$PWD/.work/tmp" sh host/alpine/tests/static.sh tuning`, `TMPDIR="$PWD/.work/tmp" sh host/alpine/provision.sh --test`, `TMPDIR="$PWD/.work/tmp" sh host/alpine/vm/module.sh run host/alpine/tests/vm-test.xsh`, `TMPDIR="$PWD/.work/tmp" sh host/alpine/upgrade.sh --test`, `sh host/alpine/xfs-root.sh --test`, `TMPDIR="$PWD/.work/tmp" sh host/alpine/continue.sh --test`, and `TMPDIR="$PWD/.work/tmp" sh host/setup-test.sh`; run `sh host/alpine/tests/vm.sh` for behavior changes |
| `cpu-guard` | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh cpu-guard` |
| `cpu-watch` | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh cpu-watch` |
| `cpu-slot` | on Linux `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh cpu-slot` |
| `macos-free-memory` | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh macos-free-memory` |
| `helium` and `agent-helium` launchers | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh agent-helium` |
| `sync` DAG/bootstrap | `sh -n sync` and `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_launcher` |
| XSH `sync` executor (`tools/sync/*.xsh`), its runtime pins or its test environment | `TMPDIR="$PWD/.work/tmp" sh bootstrap/xsh-run-test.sh`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_lock`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_tools_grok`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_progress`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_inventory_report`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_json_text`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_prepared`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_bridge_worker`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_capabilities`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_auth`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_pi_tasks`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_host`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_fleet`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_uninstall`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_recovery`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_rollback`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_tools_bundles`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_tools_harness_a`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_tools_harness_b`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_tools_node`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_tools_pi`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_tools_release`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_tools_xfx`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_ownership`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_concurrency`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_acquire`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_links`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_integration`, `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_bridges` (slow), `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_doctor` (slow), `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_tools_archive` (slow), and on macOS `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_stats_menu_bar`; a check is skipped when the pinned XSH runtime cannot be obtained, and `--changed` names a slow one instead of running it: run those before merging an executor change |
| Private tool installer | `TMPDIR="$PWD/.work/tmp" sh tools/sync/usr-hook-release.sh --test` |
| owned shell tool help | `sh dotfiles/owned-help-test.sh` and `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh owned-version` |
| `docker` (ctrs) launcher, ctrs install, or shell PATH | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh ctrs-docker` |
| `kache` setup | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh setup-kache` and `sh dotfiles/cargo-wrappers-test.sh` |
| GitHub Actions workflows and lockfile | `gh actions-lock --verify-local --fail-on-warning` |
| `workflow-lint` and GitHub Actions workflow and action metadata | `TMPDIR="$PWD/.work/tmp" sh tools/workflow-lint/check.sh parity` and `TMPDIR="$PWD/.work/tmp" sh tools/workflow-lint/check.sh default` |
| `yt-dlp` shim | `sh dotfiles/yt-dlp-shim-test.sh` and `shellcheck -s sh dotfiles/base/.local/bin/yt-dlp dotfiles/yt-dlp-shim-test.sh` |
| `grep` and `find` translation shims | `sh dotfiles/grep-find-shims-test.sh` and `shellcheck -s sh dotfiles/base/.local/bin/grep dotfiles/base/.local/bin/find dotfiles/grep-find-shims-test.sh` |
| `cleanup-sessions` | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh cleanup-sessions` |
| `session-supervisor` | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh session-supervisor` |
| `model-attest` | `sh dotfiles/xsh-test.sh model-attest` |
| `sweep` | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh sweep` |
| `export-cookies` | on macOS `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh export-cookies` |
| `pk` process picker | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh pk`, `sh -n dotfiles/base/.local/bin/pk`, `dash -n dotfiles/base/.local/bin/pk`, and `shellcheck -s sh dotfiles/base/.local/bin/pk` |
| `spkill` safe pkill | `sh dotfiles/xsh-test.sh spkill` |
| `xsht` pinned checker | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh xsht` |
| `agent-admit` host resource admission | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh agent-admit` |
| `agent-admit-stats` job reports to Stats (`tools/admission-stats`) | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh agent-admit-stats` |
| `xfx-stats` XFX telemetry reports to Stats (`tools/xfx-stats`) | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh xfx-stats` |
| DeepSeek launcher | `sh dotfiles/dsh-launcher-test.sh` and `shellcheck -s sh dotfiles/base/.local/bin/dsh dotfiles/dsh-launcher-test.sh` |
| Claude API launcher | `sh dotfiles/claude-api-test.sh` and `shellcheck -s sh dotfiles/base/.local/bin/claude-api dotfiles/claude-api-test.sh` |
| Claude gateway launcher (`claude-ds`) | `sh dotfiles/claude-gateways-test.sh` |
| Codex API launcher | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh codex-api` |
| Pi direct OpenAI API launcher | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh pi-codex-api` and `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh pi-codex-api-interactive` |
| CLI failure propagation | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh cli-status` and `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh daily-commands` |
| Lean harness launchers and shell PATH | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh harness-lean` and `shellcheck -s sh FILE` for each changed match |
| Devin native bridge guard | `sh dotfiles/xsh-test.sh devin-guard` |
| `ghostty-fda-check` | `sh dotfiles/ghostty-fda-test.sh` and `shellcheck -s sh dotfiles/base/.local/bin/ghostty-fda-check dotfiles/ghostty-fda-test.sh` |
| `drive-artifacts` Drive-staged artifact registry | `sh dotfiles/drive-artifacts-test.sh` and `shellcheck -s sh dotfiles/base/.local/bin/drive-artifacts dotfiles/drive-artifacts-test.sh` |
| a skill or agent definition | `sh tools/skills/skills.sh check`, `sh tools/skills/skills.sh check --root .agents/skills`, `sh dotfiles/xsh-test.sh skills-tool`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh skills-campaign content`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh skills-campaign fixtures`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh sentry-deploy-watch`, and `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh repo-commands`; `sh tools/skills/skills.sh generate` refreshes invocation adapters; use the focused check for other agent configuration |
| coding standards or the `standards` selector | `TMPDIR="$PWD/.work/tmp" dotfiles/base/.local/bin/standards check`, `TMPDIR="$PWD/.work/tmp" dotfiles/base/.local/bin/standards manifest --check`, `sh tools/standards/reference-corpus.sh check`, `TMPDIR="$PWD/.work/tmp" sh tools/standards/declared-test.sh`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh standards-native files`, and `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh standards-native rules` |
| model routes, native Pi policy, or generated policy blocks | `sh tools/policy/policy.sh generate --check`, `TMPDIR="$PWD/.work/tmp" sh tools/policy/tests/run.sh generate`, `TMPDIR="$PWD/.work/tmp" sh tools/policy/tests/run.sh pins`, `TMPDIR="$PWD/.work/tmp" sh tools/policy/tests/run.sh toggle`, and `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh policy-claim`; use `make generate` to refresh projections |
| `orchestrate` skill | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh orchestrate` |
| instruction profiles and their harness adapters | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh instructions` |
| the repository pre-push hook (`.githooks`) | `TMPDIR="$PWD/.work/tmp" sh .githooks/pre-push-test.sh` |
| a Python file, a Python-shebang script or the Python allowlist (`tools/python-allowlist`) | `sh tools/python-allowlist/check.sh` and `TMPDIR="$PWD/.work/tmp" sh tools/python-allowlist/check-test.sh` |
| a TypeScript or JavaScript file or its allowlist (`tools/js-allowlist`) | `sh tools/js-allowlist/check.sh` and `TMPDIR="$PWD/.work/tmp" sh tools/js-allowlist/check-test.sh` |
| an XSH file under `tools/sync` or the file-system lint baseline (`tools/xsh-fs-lint`) | `sh tools/xsh-fs-lint/check.sh` and `TMPDIR="$PWD/.work/tmp" sh tools/xsh-fs-lint/check-test.sh` |
| `sh` shim and shared shell environment | `sh dotfiles/sh-shim-test.sh` |
| zsh shim | `(cd dotfiles && sh zshenv-test.sh)` and `(cd dotfiles && sh zsh-shim-test.sh)` |
| a hook or `mdtool` | `dotfiles/base/.local/bin/mdtool selftest` and `sh tools/mdtool/tests/mdtool-test.sh` |
| `perf-gate-ready` | `sh dotfiles/perf-gate-ready-test.sh` and `dash dotfiles/perf-gate-ready-test.sh` |
| `gpu-gate-ready` | `sh dotfiles/gpu-gate-ready-test.sh` and `dash dotfiles/gpu-gate-ready-test.sh` |
| `src/wol.xsh` | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh wol` |
| `src/su-exec.c` | on Linux `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh su-exec`; x86-64 and ARM64 acquire the Buildlib-pinned Laputa SDK and compiler in `.work/tmp/su-exec-compiler`. Identity checks require root in a private mount namespace |
| `wifi` benchmark and SSID profiles (`wifi/`) | on macOS `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh wifi` |
| `host/update` and `make update` | `TMPDIR="$PWD/.work/tmp" sh host/update-test.sh` and `shellcheck -s sh host/update host/update-test.sh` |
| `host/setup-linux` | `sh host/setup-linux-test.sh` and `shellcheck -s sh host/setup-linux host/setup-linux-test.sh` |
| macOS sync side effects | `TMPDIR="$PWD/.work/tmp" sh host/macos/test.sh sync-test.xsh` |
| Linux `power-policy` or its test harness | `sh dotfiles/power-policy-test.sh`, `dash dotfiles/power-policy-test.sh`, `busybox ash dotfiles/power-policy-test.sh`, and `shellcheck -s sh dotfiles/linux/.local/bin/power-policy dotfiles/power-policy-test.sh` |
| a shell script | `shellcheck -S warning -e SC3013 -s sh FILE` for each changed match and `shellcheck -S warning -e SC3013 -s bash dotfiles/base/.agents/skills/instabox-move-repo/scripts/deps.sh` |
| a Python script | `uvx ruff@0.17.7 check FILE` for each changed match and `uvx ty@1.4.0 check FILE` for each changed match; both read `ruff.toml` and `ty.toml`; `bootstrap/python-lint.pin` pins their versions for these checks and `./lint` |
| Python type-checker configuration (`ty.toml`) | `uvx ty@1.4.0 check` |
| Markdown | `dotfiles/base/.local/bin/mdtool refs --untracked --quiet --ignore R001 --ignore R002 --ignore R003 --ignore R004 --ignore R005 --ignore R006` and `dotfiles/base/.local/bin/mdtool links --untracked FILE` for each changed match; see below for `mdtool refs`, `router`, and `check` |
| tool-call hooks or their replay oracle (`tools/hook-fastpath`) | `TMPDIR="$PWD/.work/tmp" sh tools/hook-fastpath/tests/test.sh`; run `sh tools/hook-fastpath/replay.sh bench --reference` for a timed run |
| instabox setup and repo-move skills | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh instabox-setup-skill` and `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh instabox-move-skill` |
| CI release helpers (`tools/sync/github-release.sh`) | `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_github_release` |
| `usr-hook` native hooks (`tools/usr-hook`) | `env CARGO_TARGET_DIR=.work/target-usr-hook-test cargo test --quiet --release --locked --manifest-path tools/usr-hook/Cargo.toml`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh notices`, `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh standards-native files`, and `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh standards-native rules` |
| `debloat-mac` macOS userspace atlas (`tools/debloat-mac`) | `env CARGO_TARGET_DIR=.work/target-debloat-mac-test cargo test --quiet --release --locked --manifest-path tools/debloat-mac/Cargo.toml` |
| Claude Code Mode toggle or qualification probe (`tools/code-mode`) | `TMPDIR="$PWD/.work/tmp" sh tools/code-mode/tests/test.sh toggle`, `TMPDIR="$PWD/.work/tmp" sh tools/code-mode/tests/test.sh admission`, `TMPDIR="$PWD/.work/tmp" sh tools/code-mode/tests/test.sh fx`, `TMPDIR="$PWD/.work/tmp" sh tools/code-mode/tests/test.sh xfx` (offline cases run always; XFX_REAL_ARTIFACT adds the pinned-artifact checks, four-arm replay and toolbox policy toggle), `TMPDIR="$PWD/.work/tmp" sh tools/code-mode/tests/test.sh probe`, `TMPDIR="$PWD/.work/tmp" sh tools/code-mode/tests/test.sh journey`, `TMPDIR="$PWD/.work/tmp" sh tools/code-mode/tests/test.sh lifecycle`, `TMPDIR="$PWD/.work/tmp" sh tools/code-mode/tests/test.sh matrix`, and `TMPDIR="$PWD/.work/tmp" sh tools/code-mode/tests/test.sh tools`; run `sh tools/code-mode/probe check --claude --native` for the real interactive startup; `sh tools/code-mode/ci-pi.sh host` (or `linux/arm64`, which needs docker) installs the pinned Pi runtime and runs `check --pi` as CI does |
| `todo` backlog tool (`tools/todo`) | `TMPDIR="$PWD/.work/tmp" sh tools/todo/tests/parity.sh` |
| `agent-run` lane launcher (`tools/agent-run`) | `TMPDIR="$PWD/.work/tmp" sh tools/agent-run/tests/test.sh` |
| `swarm` agents in boxes environments (`tools/swarm`) | `TMPDIR="$PWD/.work/tmp" sh tools/swarm/tests/test.sh`; `sh tools/swarm/tests/test.sh attacks HOST` needs a machine where boxes runs containers |
| `usage` quota reader (`tools/usage`) | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh usage` |
| instabox setup (`tools/instabox`) | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh instabox` |
| `close-stale-prs` | `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh close-stale-prs` |
| `make bench` workloads (`tools/bench`) | `TMPDIR="$PWD/.work/tmp" sh tools/bench/tests/test.sh`; run `make bench` for a timed run |
| `tools/experiment` candidate-versus-accepted runner | `TMPDIR="$PWD/.work/tmp" sh tools/experiment/tests/test.sh`; run `experiment run --hypothesis TEXT` |
| `ci-campaign` GitHub Actions evidence and experiment records | `TMPDIR="$PWD/.work/tmp" sh tools/ci-campaign/tests/test.sh` |
| `tools/session` session inspector | `TMPDIR="$PWD/.work/tmp" sh tools/session/tests/test.sh` |
| `xfx-adopt` legacy FX session adoption (`tools/xfx-adopt`) | `TMPDIR="$PWD/.work/tmp" sh tools/xfx-adopt/tests/test.sh` |
| XFX + XD adoption campaign corpus and inventory (`tools/xfx-adoption`) | `TMPDIR="$PWD/.work/tmp" sh tools/xfx-adoption/tests/test.sh inventory`, `TMPDIR="$PWD/.work/tmp" sh tools/xfx-adoption/tests/test.sh qualify --lint`, `TMPDIR="$PWD/.work/tmp" sh tools/xfx-adoption-d6/test.sh`, `TMPDIR="$PWD/.work/tmp" sh tools/xfx-adoption-xd/test.sh`, and `TMPDIR="$PWD/.work/tmp" sh tools/xfx-telemetry/tests/test.sh` |
| `tools/grok-pilot` Grok Build runner, lab and qualification gates | `TMPDIR="$PWD/.work/tmp" sh tools/grok-pilot/tests/test.sh` |
| macOS tools | `TMPDIR="$PWD/.work/tmp" sh host/macos/test.sh macos-test.xsh` and `TMPDIR="$PWD/.work/tmp" sh host/macos/test.sh lean-test.xsh` |
<!-- checks:end -->

The campaign closeout check runs `codex-campaign-closeout` against recorded parity cases. Pass a case name such as `retention-and-hook` to `sh dotfiles/codex-campaign-closeout-test.sh` to run it on its own.

`sh sync check` and `./lint` cover several repository areas. Use them for changes that cross areas; they do not replace checks omitted from `sync`.

The XSH suites use the pinned runtime and buildlib modules that `sh sync` runs. An XSH-hosted module (`sh tools/sync/run-xsh.sh MODULE [CLASS.TEST...]`) runs on the same pinned runtime and library, with the `SYNC_LINKS_XSH` overrides honored. To test another runtime, set both `SYNC_LINKS_XSH` to the absolute `xsh` executable and `SYNC_LINKS_XSH_BUILDLIB` to the buildlib XSH module directory. The pinned-runtime launcher test skips with these overrides. Run the bridges, doctor and archive modules directly before merging executor changes. The fast checks run under `sh sync check` and `sh sync check --changed`. The unregistered `sh tools/sync/run-xsh.sh test_xsh_tools_journey XSH INSTALL_XSH` check downloads real releases into a disposable home.

The recovery, concurrency and handover suites drive real `sh sync` processes on disposable homes. They kill runs at FIFO gates, check that competing runs wait for the writer lease, and check XSH recovery and compatibility with homes restored from the original fixtures. The gates are reached through fake commands or lines injected into scratch copies of the sources.

Under `tools/sync/fixtures/MODULE/`, each `CLASS.TEST.json` file holds ordered observations, such as normalized stdout, stderr, exit status and home listings. `xsh_prepared.check()` compares XSH observations with these references. Home listings include file modes, symlink destinations, content and ownership state. They replace the scratch root with `$ROOT` and represent verified manifest fingerprints as `current` or `stale` against the listed tree. The original Python observations remain the reference for compatibility cases.

When the journey differs between macOS arm64 and Linux x86_64, use a pair of files named `CLASS.TEST.darwin.json` and `CLASS.TEST.linux.json`. To split a shared recording, rename it for the host that produced it and run the updater on the other host. Replay requires both files and rejects a shared file alongside them. The updater replaces only the running platform's branch. `FixtureTreeTests.test_paired_recordings_report_the_same_task_states` fails when the two branches of a pair disagree on a task's reported state, so a behavior change recorded on one host stays red until the other host runs the updater. Tests that run on only one platform use the ordinary `CLASS.TEST.json` name and replay only there: after a behavior change, run the updater for them on that platform's host, because the other platform's CI never replays them.

The Linux bundle tests set the set-group-ID bit on the private scratch root before recreating the test home. Zig receipts hash the installed directory modes, including that inherited bit. This keeps the exact receipt checks independent of the caller's `TMPDIR` mode.

For an intended behavior change, update the affected fixture from XSH:

```sh
TMPDIR="$PWD/.work/tmp" sh tools/sync/fixtures/update test_xsh_uninstall XshUninstallTests.test_refuses_a_target_other_than_home
```

Omit the test names to update every case the module runs. The updater stages observations from XSH, keeps existing fixtures for skipped tests and preserves fixture-supplied inputs such as recovery seeds. It rejects observations containing the invoking user's absolute home or temporary directory outside the fixture root. It replays the staged cases with ordinary assertions enabled before replacing the fixtures. Review the fixture diff and include it in the behavior-change commit.

XSH tests use `xsh_prepared.environment()` to build the child environment without inheriting the user's settings. The test home, temporary and state directories and `SYNC_HOST_ROOT` point into scratch. An empty offline URL map refuses downloads the test did not serve. `xsh_prepared.verify()` checks the environment before each spawn. Homebrew probes see only the test's host root and fake commands on its search path.

An XSH sync test is `tools/sync/MODULE.xsh`, written against `tools/sync/xsh_prepared.xsh` (`use xsh_prepared as xp`), and runs with `sh tools/sync/run-xsh.sh MODULE [CLASS.TEST...]`; `tools/sync/test_xsh_capabilities.xsh` is the smallest example. The module lists its case names in two constants (`CASES`, and `REPLAY_CASES` for self-checks that run only when replaying), writes one `proc dispatch(c: xp.Case)` that `match`es each name literal to the proc that runs it, and ends with `exit xp.suite(MODULE, CASES, REPLAY_ONLY, dispatch, args)`. Case names keep the Python `CLASS.TEST` form, so the recordings under `fixtures/MODULE/` are the ones the Python module used. `xp.suite` gives each case a scratch directory with `c.root` as its test root, runs the selected cases and prints one `PASS` or `FAIL` line each. Inside a case, `xp.open_fixture(MODULE, c.name, c.root, ...)` opens the recording, `xp.check(fixture, observation)` compares the next observation (the root appears as `$ROOT`), `xp.given(fixture)` returns an input seeded by the recording, and `xp.finish(fixture)` fails if the recording holds observations the case never made. `xp.environment()` and `xp.verify()` build and check the hermetic environment, `xp.exec()` and `xp.run_script()` spawn a child with exactly that environment, `xp.tree()` lists a home and `xp.fingerprint()` computes a manifest fingerprint. The assertions are `xp.expect`, `xp.same`, `xp.same_int`, `xp.same_json`, `xp.has`, `xp.lacks` and `xp.refused`. `sh tools/sync/fixtures/update MODULE [CLASS.TEST...]` works for XSH modules as for Python ones, with platform pairs handled the same way. A module that exercises a sync module in process runs it under `env (xp.environment(...))` and must also overlay, with an empty value, every variable the module and its imports read that `environment()` does not set (`test_xsh_auth.xsh` adds `META_API_KEY`, `PI_CODING_AGENT_DIR` and `DL_PROFILE`), so a developer's settings cannot reach it; a module that must see a real process boundary uses `xp.run_script()`, which starts the child with `env -i`. `test_xsh_prepared.xsh` is the harness's own test.

`test_json_text.xsh` differs from the replay tests: its oracle is CPython's `json.dumps`, captured once in `tools/sync/fixtures/test_json_text/oracle.json` (the documents, their `indent=2` and flat texts in ASCII and UTF-8, the member edits and the invalid documents), and the module makes no observation, so `fixtures/update` refuses it and cannot overwrite the oracle with XSH output. Regenerate it only from a Python interpreter, and review the diff as a change of the oracle.

Keep these limits in mind. An `xsht` of another revision can accept forms the pinned runtime rejects, so run the module through `run-xsh.sh` before trusting a check. Do not hold procs in lists, records or maps (`compact.indexed-build` rejects them); dispatch through the single `match` as above. Do not call `.is_dir(`, `.is_file(`, `.exists(` or `.chmod(` in a `tools/sync/*.xsh` file: `tools/xsh-fs-lint` ratchets them, so use `xp.has_entry`, `xp.has_file`, `xp.has_dir` and `sync_ownership.set_directory_mode`. `Path.rglob` skips dot-named entries; list a home with `xp.tree()`.

The [Alpine VM journey](../host/alpine/tests/vm.sh) runs the XSH supervisor (`host/alpine/tests/vm.xsh`) on Buildlib's shared `vm.xsh` module pinned in `host/alpine/vm/module.lock`; `vm/guest.xsh` drives the guest over its console and `vm/vm_qemu.xsh` adds the guest argv, firmware and vars-store setup, QMP typing and checkpoints. It requires `qemu-system-<arch>`, `qemu-img`, `curl`, and UEFI firmware for the VM architecture, which defaults to the host's (`VM_ARCH=x86_64` or `aarch64`). It provisions the committed HEAD in a disposable VM and requires a clean checkout. Run `sh host/alpine/vm/module.sh run host/alpine/tests/vm-test.xsh` (or `sh vm/module.sh run tests/vm-test.xsh` from `host/alpine/`) for the offline unit tests of the pure parts and of the package server that [disk builds](../host/alpine/README.md#build-a-disk) use. [`docs/verification/vm-qualification.md`](verification/vm-qualification.md) retains evidence from the earlier standalone supervisor; the shared-module journey is covered by the offline unit tests and awaits its own full VM qualification run. The checkpoint store, its retention, the private and sealed exposures and the CI rule that the fresh install always runs are described in the [VM test](../host/alpine/README.md#vm-test) section; `.github/workflows/alpine-vm.yml` runs `vm.sh --fresh` on KVM when an input of the journey changes.

## Benchmarks

`make bench` runs `sh tools/bench/bench.sh`, an XSH program on the pinned runtime, which times shipped CLI journeys against scratch fixtures under `.work/bench` and removes them afterwards. It is not part of `make test`. Pass options through `BENCH_ARGS`, for example `make bench BENCH_ARGS=--json`; `--rounds N` sets the round count (default 5); `--only NAME,...` selects workloads and `--list` names them. `--work DIR` puts the scratch fixtures in `DIR` instead of `.work/bench`, so another checkout's harness can drive the benchmark without writing into this tree. The sync rows run `sh sync` on the XSH runtime and buildlib modules pinned by `bootstrap/xsh-runtime.lock` and `bootstrap/xsh-library.lock`, with no runtime flags: they share one runtime cache (`SYNC_XSH_CACHE`), cloned once from the user's `usr-xsh` cache and warmed by an untimed `sync list`, so a timed run downloads nothing unless the cache is empty and the pinned runtime must be fetched first. `--xsh /abs/xsh --xsh-buildlib /abs/buildlib/src/buildlib/xsh` runs the same rows on a candidate runtime instead. The rows are `sync list`, `sync links` on a fresh and on a converged home, `sync tools` for four locked tools from a seeded cache (all missing, and two current with two missing), and `sync plan`, all on the server profile with an empty offline URL map. Every row name ends in `.xsh`, the executor it runs; there is no Python executor row. `--xsh-prepared off|miss|hit` sets the XSH prepared-program cache for the sync rows: `off` prepares from source and stores nothing, `miss` (the default) gives every run an empty cache, and `hit` shares one cache that a warm-up run of each sync row fills before the timed rounds. Report each state separately.

[`experiment`](../tools/experiment/README.md) runs a project-defined candidate-versus-accepted experiment, retains the candidate patch and ref, and records a decision. Its suite is `sh tools/experiment/tests/test.sh`.

| Workload | Journey | A run counts only if |
| --- | --- | --- |
| `sync-list.xsh` | `sh sync list` for the server profile | it exits 0 and prints exactly the server profile's tools, as derived from `host/alpine/tools-server.txt`, the harness switches and the platform |
| `sync-links-fresh.xsh` | `sh sync links` into a fresh empty scratch `HOME` and `TARGET` | it exits 0, reports only the links task, applied, and leaves exactly the declared links (names, kinds and destinations from the layers, `.sym-dir` markers and harness switches), their ownership records and manifest fingerprints, and the unrelated sentinel file; the declared links are cross-checked against `sync plan` of an empty home when the fixture is built |
| `sync-links-converged.xsh` | `sh sync links` on an already linked scratch home | it exits 0, reports the links task current, and leaves every path, byte, mode, inode and mtime of the home unchanged |
| `sync-tools-warm.xsh`, `sync-tools-mixed.xsh` | `sh sync tools` for four locked tools from a seeded cache, with all missing and with two current and two missing | it exits 0, reports each tool task applied, and leaves exactly the seeded payloads, each launcher's exact link target, the per-tool receipts and ownership records with matching fingerprints, and the sentinel, with no staging leftovers |
| `sync-plan.xsh` | `sh sync plan --json` for the server profile on a linked scratch home | it exits 0 and reports exactly the server profile's task inventory, each task once and in an expected state, with the links task current, matching counts and no conflicts |
| `mdtool-check` | `mdtool check --json` over a Git copy of the tracked tree with one added note containing a broken link | it exits 1, reports `L001` for that link, and checked files |
| `todo-list`, `todo-check`, `todo-add` | `todo list --json`, `todo check --json`, and `todo add` on a 200-ticket backlog built from the ticket bodies in `tools/bench/fixtures/backlog.txt` | they return all 200 tickets, report no errors, and write the new ticket with `Next` advanced |

Each sync row is checked after the timed run, outside the timer, against an expectation built from the fixture and its declared inputs, never from another run's output. Hosts differ only where declared: `host:alpine` and `host:mac-packages` states. `tools/bench/tests/test.sh` fails if a row named for an executor does not launch that executor's runtime.

Fixture construction and per-round setup stay outside the timed region, and the fixture inputs are checked before timing starts. Each round runs every selected workload once, rotating the order between rounds. The report gives the median and range of wall time, median CPU time (user plus system of the whole process tree), and the largest peak RSS of any single process in the tree. Wall time is the monotonic time around the launched command; CPU time and peak RSS come from the system `time` program (`/usr/bin/time -l` on macOS, `-v` elsewhere), which reports CPU in 10 ms steps on macOS and adds a few milliseconds of wrapper start-up to every wall time. An invalid run stops the benchmark with exit 1 and prints no timings.

The numbers depend on host load and include each tool's interpreter startup; `sync plan` also runs the host's package probes. Check `perf-gate-ready` before a timed run: it samples load and CPU time (default maximum 2 busy cores over 1 second), and exits 2 for invalid settings. Treat busy-host results as observations, not baselines. Before a GPU timing on macOS, also check `gpu-gate-ready`: it samples other processes' GPU time, device utilization, memory pressure, swap and compressor activity over 1 second, names the GPU users, and exits 75 when any exceeds its limit.

## Agent setup changes

| Change | Default proof |
| --- | --- |
| Skill invocation or discovery metadata, global instruction adapters, checker behavior, or fixture behavior | Run the named `SkillCampaignTests` cases that cover the changed mechanism, plus relevant metadata and link checks. Do not run the full suite only because a campaign skill changed. |
| Wording with unchanged meaning | Inspect the diff and relevant references; stop when checked. |
| Rename, removal, or heading/anchor change | Check the changed files and inbound references, including `mdtool links` where links or anchors changed. |
| Local workflow composition | Read the directly composed procedures and applicable global rules; check the specific transitions and effects. A short composition instruction is a behavior change, not wording-only. |
| Invocation metadata, discovery adapter, checker, or fixture code | Run the corresponding named structural tests and relevant metadata or link checks. |
| Broad shared policy, authority, or consequential uncertain behavior | Get one focused independent consistency review and run the smallest behavioral scenario that can resolve the uncertainty. |

Do not run an entire campaign suite only because a campaign skill changed. Reuse successful evidence while its relevant inputs and assumptions remain valid. Do not stack reviews for the same uncertainty or create a process artifact just to report that checking is complete.

After changing Markdown, choose the `mdtool` check that matches the edit: use `links PATH...` for links, headings, or anchors; `refs PATH...` for command and path references; and `router PATH...` for changes to the documentation router. Use `check PATH...` when the change can affect several of those checks. Add `--untracked` for new files. `check` and `consumers` read all tracked text files; path filters limit reported findings, not the files read. Stop once the relevant checks pass and references are current.

## Conventions

Skill IDs and their directory names match `^[a-z0-9][a-z0-9-]*$`. The skills checker lists IDs in code-point order, independent of the host locale.

Model policy edits (`tools/policy/policy_data.xsh` and its projections) are serialized across every worktree of the checkout by a lightweight shared claim: run `make policy-claim` before editing, `make policy-claims` to inspect the holder, and `make policy-release` when done; `sh tools/policy/claim.sh break` removes a claim after coordinating with its owner. Write-mode `make generate` refuses to run over another live session's claim; see `tools/policy/README.md` for the claim design. `make check-generated` is read-only and never blocked.

Keep shell scripts compatible with macOS `/bin/sh` and dash. Python scripts use only the standard library. Add a failing numbered case to `tools/sync/test_links.xsh` before modifying link reconciliation; run the XSH link cases and scratch-home integration tests.

File deferred work in `work/tickets/` with the [intake command](../tools/work/README.md), and create an RFC under `docs/rfc/` when a design needs a decision.

`README.md` is a clean, up-to-date end-user guide: what the project is, how to get and use it, configuration and output users need, where to get help, and license. Keep developer setup, architecture, internals, and contributor workflow in `AGENTS.md` or `docs/`.

`sh tools/pi/tests/test.sh offline` reports each runtime case it skips as `SKIP` when Node is absent or below major 26. `test_pi_bridge_offline` runs `sh sync bridge` twice with a scratch home, a seeded Pi release cache, and a matching Node release from the pin in `tools/sync/sync_node.xsh`. It can create and remove an ignored bridge dependency link in the checkout and skips the journey if an installation already exists or the Node version differs from the pin, and prints `SKIPPED test_sync_bridge_offline: REASON` to stderr so `make test` shows the skip. Run it in a disposable checkout for end-to-end coverage.
`XshLinkTests.test_57_deleted_stage_with_journal_finishes_owned_destination` in `tools/sync/test_links.xsh` replays the interrupted link journal. `tools/sync/test_xsh_tools_pi.xsh` covers offline Pi installation and repeat, the retained vendored runtime, foreign launchers and prefixes, and refusal of an old Node runtime. `dotfiles/pi-test.xsh` checks the local profiles against the runtime pin and generated policy. Live provider checks require local account authentication and remain separate from fixture proof.

## CI toolchains

Workflows use the same tooling the fleet ships, so CI exercises it:

- Rust: commit a `rust-toolchain.toml` beside the crate and run `rustup toolchain install` from that directory. `rustup show` no longer installs a pinned toolchain. `tools/usr-hook/rust-toolchain.toml` pins the macOS release build. It stays out of the repository root because the musl toolchain image mounts the root and uses its own nightly.
- Linux release binaries: the pinned `ghcr.io/joshuarli/musl-toolchain` image and its `musl-cargo` and `verify-static-elf`.
- Other tools: `laputa-systems/buildlib/setup` with a tools lock.

Do not add third-party toolchain-setup actions such as `dtolnay/rust-toolchain`. If the fleet's path lacks something a workflow needs, file it against the owning tool, following `~/.agents/instructions/owned-tools.md`.

## Niceforge

`.niceforge/workflows/ci.yml` runs the Ubuntu `ci` job's fresh-home `sh sync`, `make lint` and a bridge worker on the installed Pi SDK, on a Niceforge runner, a linux/arm64 Debian VM, beside the unchanged GitHub workflows, with `checkpoints: job-end`. `.niceforge/toolchain` installs node from `tools/sync/tools.lock.json` through `tools/sync/sync_tool_install.xsh` and caches it as one archive keyed by that lock and the two locks in `bootstrap/` that pin XSH and its modules. The sealed checkout has no `.git`, so `.niceforge/git-index` commits the sealed files to a fresh repository, and `.niceforge/ci` runs each step as `node` with its home in `/home/node/ci-home`, outside `/workspace`, because a `cache-save` step lists every path under `/workspace` and fails once the synced home is in it.

`make test` is not ported. GitHub runs it on x86_64, and the parity fixtures under `tools/sync/fixtures/` record x86_64 release names and digests, so `xsh-tools-bundles`, `xsh-tools-pi` and `xsh-tools-node` fail on arm64; `ci-campaign` also needs `nc`. The macOS job needs macOS. Niceforge refuses to seal the `bin -> ../.local/bin` symlink because it leaves the tree, so a push of this tree dispatches nothing; the workflow is proved on a commit that drops it.

## Where things are

| Topic | Doc |
| --- | --- |
| Home sync, layers, tools, doctor, uninstall | [docs/sync.md](sync.md) |
| Development checks and conventions | [docs/development.md](development.md) |
| Agent setup and harness configuration | [docs/agent-setup.md](agent-setup.md) |
| Lean harness defaults and launch shims | [docs/harness-lean.md](harness-lean.md) |
| Instruction profiles | [docs/model-profiles.md](model-profiles.md) |
| Harness switches, model policy ownership and generation | [harnesses.json](../harnesses.json), [tools/policy/README.md](../tools/policy/README.md) |
| Markdown audit | [tools/mdtool/README.md](../tools/mdtool/README.md) |
| macOS process sandbox | [docs/sbx-spec.md](sbx-spec.md) |
| Disk pressure, cleanup and worktree CoW | [docs/agent-disk-pressure.md](agent-disk-pressure.md), [docs/worktree-cow.md](worktree-cow.md) |
| Host CPU budget for heavy jobs | [docs/cpu-slot.md](cpu-slot.md) |
| Host memory and pids budgets for agent work | [docs/host-admission.md](host-admission.md) |
| Host-wide runaway CPU watcher | [docs/cpu-watch.md](cpu-watch.md) |
| Current and future work, campaigns, and the resume handoff | [docs/roadmap.md](roadmap.md) |
| Runtime independence and FX evidence | [core verification](verification/runtime-independence.md), [CLI spike](verification/runtime-independence-fx.md), [parity audit](verification/fx-subagent-parity-audit-2026-11-19.md) |
| Pi profile | [docs/pi.md](pi.md) |
| Agent mail hub, hooks and MCP registration | [docs/mail.md](mail.md) |
| macOS preference management | [docs/macos-preferences.md](macos-preferences.md) |
| Linux CPU power policy | [docs/power-policy.md](power-policy.md) |
| Tailnet hardening runbook | [tailscale/TAILSCALE.md](../tailscale/TAILSCALE.md) |
| Alpine provisioner | [host/alpine/README.md](../host/alpine/README.md) |
| Candidate experiments and retained evidence | [tools/experiment/README.md](../tools/experiment/README.md) |
| Cross-harness session extraction and handoff | [tools/session/README.md](../tools/session/README.md) |
| Unified Codex, agy and Claude Code lane launcher | [docs/agent-run.md](agent-run.md) |
| Agents that work in isolated boxes environments | [docs/swarm.md](swarm.md) |
| InstaBox cloud Linux sandbox setup and use | [tools/instabox/README.md](../tools/instabox/README.md) |
| Skills guide | [SKILLS.md](../SKILLS.md) |
| Coding standards and the completion gate | [docs/agent-setup.md](agent-setup.md#coding-standards) |
| Deferred work | [work/tickets](../work/tickets), questions for the owner in [work/decisions](../work/decisions) |
| Backlog commands and record format | [tools/todo/README.md](../tools/todo/README.md) |

## Verification

Private GitHub repos can run Actions on GitHub Free within the account’s included compute allowance. Check the actual workflow or quota before calling CI unavailable, and run the equivalent checks locally when hosted execution is unavailable.

Test tiers are local unit and CLI fixture tests, subprocess integration tests, and a separate Alpine VM journey.

Run with `TMPDIR="$PWD/.work/tmp"`; interpreter and Node requirements are in [development checks](development.md).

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
- Performance workloads: `make bench` times validated `sync links`, `sync plan`, `mdtool` and `todo` journeys on scratch fixtures under `.work/bench` (see [benchmarks](#benchmarks)).
- Further component commands, platform prerequisites and fixture limits: `docs/development.md`.
