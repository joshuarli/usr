# Live XSH sync lifecycle on Linux arm64 — 2026-12-16

## Scope and revision

- Repository: `joshuarli/usr`, branch `lane/usr183-linux-arm64-qualify` (USR-183 Linux arm64 slice).
- Base commit: `9bfd76ac0024f813f43dfd1d3d0d2326dfb698e2`.
- Tested revision: `45acff8209fd2dc45a79386864be75171d617f61` (`feat(sync): record declared tools and launcher smokes in the live runner`, `fix(sync): put the home bin directory on the live runner's smoke PATH` and the ported `tools/sync/xsh-live` on top of base).
- Runner: `tools/sync/xsh-live`, ported from `park/live-linux` (`73c25ee8`) with the retired `SYNC_EXECUTOR=python` uninstall invocation replaced by plain `sh sync uninstall` and the required FD-runtime environment removed; plain `sh sync` resolves the pinned runtime and buildlib locks. Every apply attempt is traced and logged, and `apply-attempts` reports the attempt count and first exit status.
- Guest: `alpine:edge` (`/etc/alpine-release` `3.25.0_alpha20261128`), kernel `7.3.7` aarch64, Docker engine executing `--platform linux/arm64` natively on the macOS arm64 host (ctrs engine).
- Token environment: neither `GH_TOKEN` nor `GITHUB_TOKEN` was present in the invoking environment. All public downloads ran unauthenticated; no GitHub API rate-limit, 403 or Forbidden response appeared in the step outputs. No token value was written to OUT, logs or this record.

## Container command

The repository was bundled read-only and OUT was mounted writable. `--privileged` is required by the runner's `/etc/resolv.conf` replacement: without it `umount /etc/resolv.conf` fails with `Operation not permitted`; the container is disposable.

```sh
git bundle create .work/tmp/usr183.bundle lane/usr183-linux-arm64-qualify
docker run --rm --privileged --platform linux/arm64 \
  -v "$PWD/tools/sync/xsh-live:/runner/xsh-live:ro" \
  -v "$PWD/.work/tmp/usr183.bundle:/repo.bundle:ro" \
  -v "$PWD/.work/tmp/out-arm64-3:/out" \
  -e XSH_LIVE_DISPOSABLE=yes \
  alpine:edge sh /runner/xsh-live /out /repo.bundle \
  45acff8209fd2dc45a79386864be75171d617f61 \
  > .work/tmp/arm64-run3.log 2>&1
printf '%s\n' "$?" > .work/tmp/arm64-run3.rc
```

Exit status: `0` (`.work/tmp/arm64-run3.rc`).

`DL_PROFILE` was unset in the container, so the full default desktop tool profile was selected. `revisions` in OUT recorded `usr 45acff8209fd2dc45a79386864be75171d617f61`.

## Runtime and buildlib

- Runtime triple: `aarch64-unknown-linux-musl`.
- Runtime lock row (`bootstrap/xsh-runtime.lock`): URL `https://github.com/laputa-systems/xsh/releases/download/release-a9b1734fa817c90c79a9cfc93c350408751c9e1e/xsh-release-a9b1734fa817c90c79a9cfc93c350408751c9e1e-aarch64-linux-musl`, size `26198192`, SHA-256 `9c78c658af7f64b10cbbb6e0c0f975bc47d44d7db6017fffb81a105eabf1e130`, source revision `a9b1734fa817c90c79a9cfc93c350408751c9e1e`.
- Guest acquisition check: the applied snapshot lists `~/.cache/usr-xsh/9c78c658af7f64b10cbbb6e0c0f975bc47d44d7db6017fffb81a105eabf1e130` at mode `700`, size `26198192`, with a content SHA-256 equal to the pinned digest, and its stamp file.
- Buildlib revision: laputa-buildlib `0.13.0` wheel `laputa_buildlib-0.13.0-py3-none-any.whl`, pinned in `bootstrap/xsh-library.lock` from `https://pypi.17166969.xyz/current/wheels/laputa_buildlib-0.13.0-py3-none-any.whl`, size `66838`, SHA-256 `5114239a80ddd3fced624d21704659d2b7bb6e4ca3079cc5601c4fce92fd1c60`. The XSH module library directory in the guest was `buildlib-4427ca9b098765dc7094acdf6c0ebd44aa967e9d962fb7651890fae79b29cc79`, equal to SHA-256 of `bootstrap/xsh-library.lock`; its eight modules matched the lock (`buildlib.xsh`, `check_config.xsh`, `check_graph.xsh`, `install.xsh`, `lifecycle.xsh`, `readiness.xsh`, `tool_cache.xsh`, `tool_install.xsh`). The lock records the wheel version and digest, not a buildlib git revision.

## Declared default tool set (`sh sync list`, rc 0)

42 tools:

```text
fd rg jaq usr-hook ast-grep bun codex claude devin opencode pi agy muse fastermod tm ish stuff e fz srv git python3 uv cf agent-browser rage vault ffmpeg nodejs pnpm syncthing shuck img gluon lz ctrs zig zzz cargo-mutants cargo-llvm-cov gh mold
```

## Lifecycle commands and exit codes

| Step | rc | Decisive output |
| --- | --- | --- |
| `list` | 0 | 42 declared tools above |
| `plan-1` | 0 | `counts: apply=49 check=1 conflict=0 current=1 login=0 warn=0` |
| `apply-1` (strace) | 0 | `applied=50 blocked=0 current=1 failed=0 login=0 tolerated=0`; `STEP apply-attempts attempts=1 first_rc=0` (no retry) |
| `plan-2` | 0 | `apply=0 check=44 conflict=0 current=8 login=6 warn=0` |
| `doctor --json` | 1 | `doctor: 1 issue(s)`; tasks: `apply=0 check=44 conflict=0 current=8 login=6 warn=0` |
| `doctor` (text) | 1 | `default tools: missing: gluon (~/.local/bin/gluon)` / `problem: 1 default tool launchers are missing` |
| `bridge --json` | 0 | `applied=1 blocked=0 current=8 failed=0 login=0 tolerated=0` |
| `plan-3` | 0 | same counts as `plan-2`; still zero `apply` tasks |
| `sh sync launchers` over declared tools | 0 | 42 tool lines, 44 launcher names; `gluon` is reported as launcher `gluon` |
| launcher `--version` smokes | n/a | 35/44 launchers rc 0; 9 nonzero (details below) |
| `uninstall` | 0 | rc 0; ownership record absent afterwards |
| Python-free bootstrap check | n/a | 167 executables traced; only Python-like executable is the managed `python3` tool payload; no `buildlib-run`; no `~/.cache/laputa-buildlib` |

### Doctor finding

`doctor` is not clean. The only issue is the missing default launcher `~/.local/bin/gluon`: `sh sync launchers` prints `gluon gluon`, while `tool:gluon` installed `meson`, `ninja` and `gluon-build` in `~/.local/bin` (all three present in the applied snapshot) and no `gluon` binary. The declared launcher inventory (`tools/sync/sync_inventory.xsh` `TOOL_EXECUTABLES`) has no `gluon` mapping, unlike the installer activation (`tools/sync/sync_locked.xsh` `GLUON_COMMANDS`). Every other doctor section passed: links match, recorded paths exist, proofs show `0 drifted, 0 unverified`, Claude/Codex/Pi/OpenCode/agent-mail configuration ok, capabilities ok, Unbound parses.

### Launcher smoke results

Smoke ran each declared launcher from its absolute path in `~/.local/bin` with `PATH="$HOME/.local/bin:$PATH"` and `timeout 15 --version` after `plan-3` and before `uninstall`. 35 returned rc 0 with version output:

```text
fd rg jaq usr-hook ast-grep bun codex claude devin opencode pi agy muse fastermod tm ish e fz srv
git python3 uv cf agent-browser rage nodejs(node,npm) pnpm syncthing shuck(shellcheck) lz(less) ctrs gh mold
```

(Exact passing rows: `fd 10.5.0`, `rg 15.2.0`, `jaq 3.2.0`, `usr-hook 0.1.0`, `ast-grep 0.51.3`, `bun 1.4.6`, `codex-cli 0.178.0`, `claude 2.1.350`, `devin 3000.17.20`, `opencode v2.5.1`, `pi 1.10.0`, `agy 1.5.32`, `muse 1.5.0`, `fastermod 0.0.1`, `tm 0.0.0`, `ish 0.0.0`, `e 0.1.13`, `fz 0.1.0`, `srv 0.5.1`, `git 2.56.0`, `python3 3.15.1`, `uv 0.13.16`, `cf 1.1.0`, `agent-browser 0.45.1`, `rage 0.12.1`, `node v26.13.1`, `npm 11.20.0`, `pnpm 12.29.0`, `syncthing v2.1.7-fork-ec65eef529fd`, `shellcheck` compatibility mode, `img 0.14.0`, `lz 0.1.3`, `ctrs 0.0.0 build 4a262b9`, `gh release-000c2fdf...`, `mold 3.0.0 967cac2`.) The smoke of `muse` also created `~/.local/bin/.muse-update-checked-at` after the applied snapshot.

Nonzero smoke rows:

| Tool / launcher | rc | Output |
| --- | --- | --- |
| `gluon` / `gluon` | 127 | `timeout: can't execute '/home/q/.local/bin/gluon': No such file or directory` — missing launcher finding |
| `stuff` / `stuff` | 2 | `stuff: usage: unknown command '--version'` — CLI syntax |
| `vault` / `vault` | 1 | `vault: expected '--' before command` — CLI syntax |
| `ffmpeg` / `ffmpeg` | 8 | `ffmpeg version 9.0.2 ...` (prints banner, rejects `--version` as an input/flag) — CLI syntax |
| `ffmpeg` / `ffprobe` | 1 | `ffprobe version 9.0.2 ...` — CLI syntax |
| `zig` / `zig` | 1 | `info: Usage: zig [command] [options]` — CLI uses `zig version` |
| `zzz` / `zzz` | 1 | `bad arg` — CLI syntax |
| `cargo-mutants` | 1 | `error: unexpected argument '--version' found` — CLI syntax |
| `cargo-llvm-cov` | 1 | `error: expected subcommand 'llvm-cov', found argument '--version'` — CLI syntax |

The failed rows are recorded as observed; `gluon` is the only launcher that is absent.

### Python-free observation

The bootstrap exec chain ran the pinned XSH runtime and buildlib modules with no `buildlib-run` and no `~/.cache/laputa-buildlib`. The runner's raw `python-free` summary says `no` because the full default profile installs the locked `python3` tool, whose own smoke test executes `.../buildlib/cache/cpython/440a1906b979.../bin/python3.15 -c "import sqlite3, ssl, subprocess; ..."`. That is the managed `tool:python3` installation check, not a sync bootstrap Python path.

## Snapshot summaries

Snapshots exclude the checkout `~/usr` and record entry kind, owner, mode, size and SHA-256 for the home; the ownership record; sorted `apk world` and installed packages; `/etc/unbound/unbound.conf`, `/etc/resolv.conf`, `/etc/runlevels/default/unbound`, `/etc/passwd`, `/etc/group`; and `rc-service unbound status`.

| State | Home entries | Ownership record | apk world | Unbound |
| --- | --- | --- | --- | --- |
| Before | 20 | absent | 34 | service does not exist, rc 1 |
| Applied | 44742 | 387 lines: 21 D, 59 E, 305 F, 1 K, 1 S | 37 (+`ca-certificates`, `unbound`, `unbound-openrc`) | started, rc 0 |
| Uninstalled | 5844 (1490 D, 4336 F, 18 L) | absent | 37 (unchanged from applied) | started, rc 0 |

Home shape diffs:

- Before -> applied: 19 entries unchanged, 1 baseline entry modified (`.rustup/settings.toml` 48 -> 116 bytes), 44723 new entries. `/etc/unbound/unbound.conf` hash `71c4a185...`, `/etc/resolv.conf` hash `7f8399ee...`, Unbound runlevel symlink present; `/etc/passwd` and `/etc/group` changed as accounts were added.
- Applied -> uninstalled: 38912 applied entries removed, 5830 entries unchanged, 14 new entries (launcher/cache/state side effects of probes and smoke).
- Before -> uninstalled: 19 baseline entries unchanged, 1 modified (`.rustup/settings.toml`), 5825 entries present that were absent before. All recorded F/D/K/S paths were removed; no recorded F, D, K or S path remains. Ten recorded E directories remain because they are nonempty: `.claude`, `.codex`, `.config`, `.config/opencode`, `.gemini`, `.gemini/config`, `.local/bin`, `.local/lib`, `.pi`, `.pi/agent`.

Post-uninstall residue beyond the checkout/foreign files (finding):

- Sync-created unrecorded artifacts still present: `~/.local/bin/muse-bin-1.5.0-R11039.1` (447008936 bytes), `~/.local/bin/.muse-release-info.json` (256 bytes), `~/.local/bin/.muse-version` (15 bytes), plus `~/.local/bin/.muse-update-checked-at` (11 bytes) created by the launcher smoke; empty parent directories `~/.local/share/buildlib`, `~/.local/share/buildlib/cache`, and its ten tool subdirectories (`ast-grep`, `bun`, `cpython`, `fd`, `git`, `gluon`, `jaq`, `mold`, `rg`, `usr-hook`); `~/.local/lib/kache`; `~/.local/state/sync/dl-owned.lock` (0 bytes); `~/.local/share/pi-runtime.install.lock` (0 bytes). None of these paths was recorded in the ownership record.
- Tool/runtime state also remains under the home: `~/.cache/kache` (45 entries), `~/.cache/usr-xsh` (12 entries: acquired runtime plus buildlib modules), `~/.cache/xsh/prepared` (7 entries), `~/.cache/opencode` (2), `~/.cache/claude` (2); `~/.rustup` grew from 2 baseline entries to 4997, `~/.npm` has 582 entries, `~/.gemini` has 116 entries, and `~/.local/share/opencode`, `~/.local/state/opencode`, `~/.config/opencode/service.json`, `~/.local/share/claude/versions`, `~/.local/state/claude/locks`, `~/.claude`, `~/.claude.json`, `~/.codex` tmp entries and `~/.pi` entries remain. These are not ownership-record leaves (tool/app runtime state created during installs and read-only probes), but they are post-uninstall residue in the home.
- Host state also remains after uninstall: the three apk-world packages, `/etc/unbound/unbound.conf`, `/etc/resolv.conf`, `/etc/runlevels/default/unbound`, passwd/group changes and the running Unbound service; `etc` and `unbound` snapshots are identical applied vs uninstalled.

## x86_64 ADX check

Pinned asset: `bootstrap/xsh-runtime.lock` `x86_64-unknown-linux-musl` URL `https://github.com/laputa-systems/xsh/releases/download/release-a9b1734fa817c90c79a9cfc93c350408751c9e1e/xsh-release-a9b1734fa817c90c79a9cfc93c350408751c9e1e-x86_64-linux-musl`, size `31692504`, SHA-256 `81363e00226064c606fdf2102ee7f04b588f59b70668a6192ea6594cb75cabd0`.

Downloaded on the host over HTTPS; `shasum -a 256` matched the locked digest. Executed read-only under `docker run --rm --platform linux/amd64` with `alpine:edge`:

```text
cpu flags contain adx: grep -qw adx rc=1 (absent; model "VirtualApple @ 2.50GHz")
/xsh --version: xsh 0.0.1 (a9b1734fa817c90c79a9cfc93c350408751c9e1e), rc=0
/xsh --startup: rc=0
/xsh --help: rc=0
/xsh /fetch.xsh (HTTPS GET https://example.com/): rc=1
  stderr: Graviola requires CPU feature adx
```

No SIGILL was observed. Startup and `--help` pass under the emulated x86_64 container, but the runtime refuses TLS with a clean exit 1 because the emulated CPU advertises no `adx`; the HTTP fetch check is therefore not a pass in this environment. This is an environment finding for the x86_64 lifecycle, which remains out of scope after this check. macOS and x86_64 QEMU lifecycle are out of scope.

## Verdicts

| Lifecycle step | Verdict |
| --- | --- |
| Ported runner, XSH-only, no runtime env requirement | Pass |
| `sh sync list` full default set | Pass (42 tools) |
| `plan-1` | Pass |
| `apply-1` full default set | Pass (first attempt rc 0; 50 applied, 1 current, 0 failed) |
| `plan-2` converged | Pass (0 apply) |
| `sh sync doctor` | **Fail** (rc 1: missing `~/.local/bin/gluon` launcher) |
| `sh sync bridge` | Pass (rc 0; 1 applied, 8 current) |
| `plan-3` stable | Pass (0 apply) |
| Declared launchers presence | **Fail** (`gluon` absent; 43 of 44 launcher names present) |
| Launcher `--version` smokes | Partial (35/44 rc 0; 8 CLI-syntax nonzero, 1 missing `gluon`) |
| `sh sync uninstall` | **Findings** (rc 0; all recorded F/D/K/S removed and ownership record absent, but sync-created unrecorded Muse payload, empty parent directories and lock files remain; tool/runtime state remains) |
| Python-free bootstrap | Pass for sync bootstrap; raw check reports `no` due managed `tool:python3` smoke only |
| x86_64 ADX HTTPS check | **Fail** (runtime refuses TLS: Graviola requires CPU feature adx; no SIGILL) |

Overall: the XSH full-default-set apply, bridge and uninstall completed on native Linux arm64, but the lifecycle qualification is not clean: guest `sh sync doctor` exits 1 on the `gluon` launcher inventory mismatch, post-uninstall residue includes sync-created unrecorded artifacts, and the x86_64 ADX HTTPS probe fails for missing ADX in the emulated container. None of these findings was papered over by weakening a check.
