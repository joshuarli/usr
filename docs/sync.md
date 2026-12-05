# Home-directory sync

`sh sync` selects `dotfiles/base` and the matching OS layer, discovers both with `tools/sync/links.py`, and reconciles the combined desired symlinks under `$HOME`. Each relative destination has one owner; duplicate and overlapping claims are rejected before any mutation.

Run `sh sync plan` to preview the dependency graph, link repairs, and local installation state. Resolve each `CONFLICT` before syncing. `sh sync links` applies only the layer links, without tool installs or host setup, and `sh sync tools ish` installs or updates the named tool only. `sh sync` orders links, host prerequisites, tools, and Claude/Pi MCP registration by explicit dependencies. A failed task blocks downstream tasks without undoing independent completed work. `TARGET` changes the symlink destination; `apply`, `tools`, `bridge`, and `uninstall` refuse a target different from `HOME`.

`sh sync tools img` installs the newest `release-<sha>` prerelease of `img` from the public `joshuarli/img` repository, verifying the ZIP against `SHA256SUMS` before replacing the binary. Supported assets are macOS ARM64 and static Linux x86-64/ARM64. Download or checksum failures preserve the installed binary. `img` joins the default tool set on those hosts; each release includes a corresponding-source archive.

`sh sync doctor` inspects task postconditions and retains the platform-specific environment diagnostics without changing managed files or host settings. It reuses `sync plan` to report missing, conflicting, or obsolete layer links, checks ownership records and default `sync tools` launchers (`sh sync list`), verifies shared agent entry points, and checks Homebrew bundle state on macOS or the installed Unbound configuration on Alpine. It may create temporary scratch files, which it removes. It performs no installation, package upgrade or sudo operation; on machines where `agy` is installed it makes one read-only `agy models` request to determine Antigravity login state, and every other login probe is local; a nonzero exit means at least one problem was detected. It also projects the generated [harness lifecycle capability inventory](agent-setup.md#harness-lifecycle-capabilities) and prints a non-fatal `warn:` row for each enabled harness whose native delegation or history recovery is configured without a named check; those warnings never change the exit status. Use `sh sync plan` to see exact link repairs before applying anything.

`sh sync plan`, `doctor`, `links`, `tools` and `apply` print one row per task that needs attention (`apply`, `conflict`, `failed`, `blocked`, plus `tolerated`, `login` and `warn` when they occur), with link changes indented under `links`, and end with a one-line summary such as `✓ 7 applied · 39 up to date` or `✗ 1 conflict · 2 to apply · 39 up to date`. Successful `applied`, `current` and `check` tasks are left out by default; add `--show-all` to list every task, or `--json` for one machine-readable object (`schema: 1`, `command`, `host`, `tasks[]` with `name`/`state`/`detail`, `counts`). The installer prints no per-tool install lines by default; set `SYNC_VERBOSE=1` to show them. Color is used only on a terminal and honours `NO_COLOR`.

`plan`, `doctor` and `apply` also probe every sync-installable harness that is present under `~/.local/bin` — `codex`, `claude`, `devin`, `opencode`, `pi`, `cmd`, plus the optional `muse`, `agy` and `fx` — and print one `auth:<harness>` row per harness that is not signed in, for example `auth:devin  not signed in — devin auth login`. The probes run in parallel, are read-only, never print account data or credential material, skip absent binaries, and never change the exit status. Detection is local where the harness provides a local status signal (credential files for Devin, Command Code, Pi and Muse, `codex login status`, `claude auth status`, `opencode auth list`, `fx status --json`); `agy` uses its own read-only `agy models` check because Antigravity exposes no offline probe. DeepSeek Harness is disabled, so its launcher is not probed. Native Pi and the optional shared bridge use the same runtime. The `pi-auth` task keeps its credential seeded from the OpenCode login on hosts that have applied sync (the key resolves at runtime), so Pi stays quiet there; `sh sync plan` flags it otherwise. Signed-in harnesses stay quiet. `counts` in `--json` gains a `login` key, and `sync hosts` shows the rows without treating hosts as unhealthy.

## Every host

`sh sync hosts [pull|plan|doctor|apply] [HOST...] [--all] [--show-all]` runs on the machines in the `hosts` map of [`tailscale/policy.json`](../tailscale/policy.json), in parallel. `HOST...` selects machines; omitting it, or passing `--all`, selects every policy host. `--show-all` lists up-to-date tasks in the results. `sh sync apply --all`, `sh sync plan --all` and `sh sync doctor --all` are shorthand for the corresponding `hosts` command; a fleet run has no `--json` output. Add a machine there with its MagicDNS name and tailnet IP. The machine whose IP is local runs in the invoking checkout; the others use SSH and their own `~/usr`. The output lists each host, revision, checkout state and sync summary, followed by tasks needing attention. `*` marks this machine. Each host prints one progress line to stderr as it finishes, so a slow host is visible before the table prints; the table itself still waits for every host. A host whose sync step fails is reported without discarding the other hosts' rows, and network stalls are bounded by a 30-second HTTP timeout instead of hanging the run.

`pull` fetches and fast-forwards `main`. An ahead, diverged or non-`main` checkout is reported without switching branches or rewriting history. `plan` (the default) and `doctor` fetch, then inspect the current checkout. `apply` attempts the pull and skips sync whenever the checkout cannot be verified as updated — a failed fetch, an empty or failed repository check, a diverged or non-`main` checkout, or `pull=blocked` — and fails that host before any sync runs.

Fleet preserves a host doctor's exit status: a nonzero exit fails that host even when its JSON parses, and doctor treats a required probe still in `apply` state as unhealthy. The legacy doctor's diagnostics are printed on stderr for `--json` consumers, so fleet can show the reason instead of certifying the host.

Sync keeps one ownership record, `${XDG_STATE_HOME:-$HOME/.local/state}/sync/dl-owned`, beside its proofs (`dl-owned.verified.json`), its pending link journal (`dl-owned.pending-links`) and its writer lease (`dl-owned.lock`); `DL_OWNED_FILE` names another file. `links`, `tools`, `apply`, `bridge`, `uninstall` and `doctor` all read and write that record, in both executors. `sh sync links` into an alternate `TARGET` keeps that target's records in `$TARGET/.local/state/sync/dl-owned` instead, so it never writes the home's state, and `sh sync doctor` with that `TARGET` checks them. `sh sync uninstall` removes what the home's record proves sync installed, and aborts before removal when an existing recorded path fails its ownership proof or lies outside `HOME` and `/Applications`, which includes tool state under an `XDG_STATE_HOME` outside `HOME`. The private installer is `tools/sync/installer.py`; call it through `sh sync` or `sh sync tools NAME`.

Earlier syncs kept the record for links and uninstall in `$HOME/.local/state/sync` whatever `XDG_STATE_HOME` said. The first `apply`, `tools`, `bridge`, `links` or `uninstall` run whose record lies in another directory folds that record into it, holding both records' writer leases. Directories are compared by device and inode, so a firmlink, a case variant or a bind mount of `$HOME/.local/state` is the same directory and nothing is folded. The fold merges the record lines byte for byte, the proofs and the pending links, then removes the old files; like every proof write, it keeps a manifest's `schema` and `entries` and drops any other top-level key. A path claimed as two kinds keeps both lines, as one record both writers shared would. It refuses, changing neither record, when the two prove one path differently or hold different pending links for one destination, when either side is a symlink or the wrong kind of file, or when it cannot read a state directory; reconcile them by hand, or run with `DL_OWNED_FILE` set to one of them. Each step writes the merged file before it removes the old one, so the next run finishes a fold that was interrupted. When no record exists after that, the run adopts a pre-sync `make/dl-owned` from the same state directory. `sh sync plan` and `sh sync doctor` never migrate: they report a record still to fold or adopt as an `ownership` task to apply, which fails `doctor`, and a disagreement as an `ownership` conflict, which fails both.

`cf` is installed by default from the latest npm package under the managed Node.js runtime. A failed npm upgrade of an installed npm-managed tool (`cf`, `cmd`) keeps the installed version and only warns, retrying on the next run; a first-time install still fails the task. `pnpm` is installed from the newest standalone release binary for macOS arm64 and Linux arm64/x86_64 (musl); GitHub's SHA-256 verifies the archive, the staged binary's `--version` is checked before switching, and no npm or Node.js runtime is needed. Its versioned tree lives under `${XDG_DATA_HOME:-$HOME/.local/share}/pnpm-native/releases/` with `bin/pnpm` linked from `~/.local/bin`; the legacy npm prefix at `pnpm-npm` is removed only after a verified switch. `agent-browser` is installed by default at v0.43.0 or newer from `vercel-labs/agent-browser` for macOS arm64/x86_64 and Linux x86_64/arm64 (musl builds), without a Node.js runtime. `sh sync tools agent-browser` installs the latest release: GitHub's SHA-256 verifies its native binary, and npm's SHA-512 integrity verifies the matching **skill-data only** (no npm install, scripts, or JS runtime). The versioned bundle lives under `${XDG_DATA_HOME:-$HOME/.local/share}/agent-browser-native/releases/`, with `current/bin/agent-browser` linked from `~/.local/bin`; `skills get core`, `skills get webmcp-gen`, and `skills get modern-web-guidance` are smoke-tested before switching. The previous binary and its state survive a failed upgrade. Sync removes the legacy npm tree at `${XDG_DATA_HOME:-$HOME/.local/share}/agent-browser` only after a verified switch. The system Chrome/Chromium can be used; `agent-browser install` is optional for managed Chrome for Testing. `stuff` is installed by default from its latest GitHub pre-release; `sh sync tools stuff` updates or reinstalls it.

`sh sync tools uv` installs the latest `uv` and `uvx` from `astral-sh/uv` for macOS arm64 and Linux arm64/x86_64 musl, verifies the release `.sha256`, and installs both into `~/.local/bin`. `uv` is in the default target set and the Alpine server profile; the user-local binary takes precedence over a package-manager `uv` in the login PATH.

`sh sync tools vault` installs the newest `release-*` prerelease of `laputa-systems/vault` as `~/.local/bin/vault` for macOS arm64/x86_64 and Linux arm64/x86_64 musl. `vault` is in the default target set on those platforms and in the Alpine server profile; `dsh`, the Claude API launchers, and the tailnet Makefile use it to read secrets.

`sh sync tools devin` installs the Devin CLI from the vendor manifest at `static.devin.ai/cli/current/manifest.json` for macOS arm64 (macOS 27 or later) and Linux arm64/x86_64, verifies the tarball against the manifest `sha256`, and keeps versioned trees under `${XDG_DATA_HOME:-$HOME/.local/share}/devin/cli/_versions/` with `current` and `~/.local/bin/devin` symlinked through it — the same layout as the official installer, which sync adopts rather than duplicates. macOS x86_64 is not a supported platform. `devin` is in the default target set; `devin auth login` remains a separate interactive step, and sync never runs the installer's `devin setup` wizard.

The base layer also links a `yt-dlp` shim. It downloads the upstream nightly on first use and checks for a newer nightly at most once a day; `vdl`, `mdl`, and `mpdl` run through it. Remove `${XDG_DATA_HOME:-$HOME/.local/share}/yt-dlp` and `${XDG_STATE_HOME:-$HOME/.local/state}/yt-dlp` to reclaim the download and its state.

Some configured commands require separately installed tools:

| Command or configuration | Prerequisite |
| --- | --- |
| [`stream`](../dotfiles/base/.local/bin/stream) | MPV, selected by `MPV`, `/Applications/mpv.app/Contents/MacOS/mpv`, or `mpv` on `PATH`. `fz` is optional; a numbered menu is available without it. |
| `du` and `pp` aliases in ish and xshi | `duf` and `procs`, respectively; sync does not install them. |
| [imv configuration](../dotfiles/linux/.config/imv/config) | A separately installed `imv`; it is absent from the Alpine desktop package list. |
| xshi's `wol` alias | A separately installed `~/.local/bin/wol`. [`src/wol.py`](../src/wol.py) is available to run directly, but sync does not create that launcher. |

macOS memory inspection treats Watchman as optional. Linux sandbox prerequisites remain in the [sbx reference](sbx-spec.md#linux-backend-out-of-scope).

`sh sync` also runs host setup: macOS installs Homebrew packages, while Alpine Linux installs the sync prerequisites and configures Unbound and DNS. These steps can use `sudo`. Other Linux distributions skip Unbound setup. Touch ID, pointing `/bin/sh` at dash (`setup-macos posix-sh`, which `sync doctor` checks), macOS DNS, and Tailscale SSH setup are manual; the packages step installs Homebrew's `tailscale`, the only macOS variant that serves Tailscale SSH. See [`setup-macos`](../host/macos/setup-macos) and [macOS preferences](macos-preferences.md).

On macOS, `sh sync tools ghostty` or `sh sync tools ghostty-custom` installs the latest `release-*` prerelease from `joshuarli/ghostty`. It verifies `SHA256SUMS`, installs `Ghostty Custom.app` with a `~/.local/bin/ghostty-custom` symlink, and records the release asset identity. Set `GHOSTTY_APPLICATIONS_DIR="$HOME/Applications"` if `/Applications` is not writable. On macOS `mactop` and `view` also install `/Applications/mactop.app` and `/Applications/View.app` (and `mactop` a `~/Library/LaunchAgents/com.mactop.plist` agent loaded with `launchctl`); `SYNC_APPLICATIONS_DIR` redirects those two apps the way `GHOSTTY_APPLICATIONS_DIR` redirects Ghostty Custom, which the offline tests rely on. It will not overwrite an existing unmanaged app or launcher; `sh sync uninstall` removes a sync-managed installation. `mactop.app`, `View.app` and `com.mactop.plist` follow the same rule: before downloading anything, sync refuses `mactop` or `view` with `existing <path> is not managed by sync` and changes nothing when the app or the plist is a symlink, is not a directory or file, or is not sync's. It is sync's when the ownership record lists it (`D` for the app, `F` for the plist) and, if the verified manifest has a fingerprint for it, the contents still match; a path-only record from before the manifest qualifies, so an app a previous sync installed still upgrades. An app or plist that someone edited since is therefore refused too; delete it to let sync reinstall. There is no override: remove an unrelated `mactop.app` or `View.app` first. Each app is staged beside the target, signed and de-quarantined, then swapped in, with the previous bundle moved aside; sync checks both slots again just before it moves the old bundle aside, so an app or plist that appeared while `codesign` ran is refused and the stage is the only thing removed (the check runs immediately before the swap and does not close the race against a concurrent writer, because neither runtime has an atomic exchange); the plist is written to an exclusively created temporary file in `~/Library/LaunchAgents` (the kernel applies the umask), fsynced and renamed over the target, and the previous plist is kept as a hard link until the agent loads. A failed `codesign` removes the stage and keeps the previous app. A failed `launchctl bootstrap` or `kickstart` after the swap restores the previous `mactop.app` and plist (or removes the new ones when nothing was installed before), runs `launchctl bootout gui/<uid>/com.mactop`, and reloads the previous plist, so the next sync retries from the earlier state; the binary in `~/.local/bin` stays updated. The original error stays the failure. When it is a failed command and the rollback itself fails (the reload bootstrap, removing the new bundle, putting the previous bundle or plist back), the rollback message is appended as `; rollback failed: <detail>`; for any other error each rollback failure is printed as a `Warning: rollback failed: <detail>` line instead. A failure to put the previous bundle back names the hidden `.mactop-previous.*` or `.view-previous.*` path where it is parked, and a bundle that appeared at the destination is never replaced by that restore. The plist counts as replaced as soon as the rename succeeds, so a failed directory fsync restores the previous plist. A later sync reinstalls an app whose binary differs from `~/.local/bin/<tool>`, so a failed upgrade is retried even though the binary is current, and an installed app is recorded as changed so its claims are merged.

**Ghostty shader reload:** After `git pull`, run `sh sync links` to link any new shader file. Ghostty only rebuilds a shader on config reload when the configured shader path changes; editing GLSL at the same path alone may leave an existing terminal using cached code. Open a new Ghostty window or fully quit and relaunch for source-only changes.

`sh sync tools fx` is an optional native install; the default `sh sync` run does not install fx. The `~/.fx/AGENTS.md` and `~/.fx/settings.json` files are dotfiles-managed links; fx credentials, sessions, and all other mutable state stay local. fx auto-updates are disabled in the tracked profile.

The `host/macos/` directory is not part of the layer sync.

`sh sync tools player` installs the latest tagged Player release from `joshuarli/play` and the exact FFmpeg runtime that release declares. It verifies the release `SHA256SUMS`, reads the declaration (`FFmpeg runtime: <ffmpeg>+release-<commit>` in the Linux tarball's `README`, `PlayerFFmpegRuntime` in the macOS app's `Info.plist`; the older `<ffmpeg>+<YYYYMMDD>` form is still accepted because the published Player v0.43.2 declares it, and installs the matching dated runtime archive), and installs that runtime release through the ffmpeg runtime pin `~/.local/share/ffmpeg/pins/player` without moving the CLI's `current`. The runtime release is the `release-<commit>` prerelease of `laputa-systems/ffmpeg-build` and its archive `ffmpeg-runtime-<ffmpeg>-<triple>.tar.xz` must be for the declared `<ffmpeg>` version. On x86-64 Linux each release is a directory `~/.local/share/player/releases/<tag>-<digest>/` with `bin/player` and a `lib` symlink to the pinned runtime's `lib/` (Player's RUNPATH is `$ORIGIN/../lib`); `~/.local/share/player/current` selects it and `~/.local/bin/player` links through `current/bin/player` (set `PLAYER_HOME` to move the player directory). On macOS it installs `~/Applications/Player.app` (set `PLAYER_APPLICATIONS_DIR` to change the app location) and a `~/.local/bin/player` link; the installer adds the pinned runtime's `lib/` as an absolute `LC_RPATH` to the staged app with `install_name_tool -add_rpath`, signs it ad hoc again, and runs `player --version` before the app replaces the old one, which keeps `~/Applications` free of a sibling `lib` link. The player runs before it is switched in, so a runtime that cannot load keeps the previous player. The old runtime is released only after the new player is selected. Linux still needs Player's own system libraries (Vulkan, Wayland, ALSA, fontconfig, harfbuzz, freetype) and, with a runtime older than ffmpeg-build#88, the system `libva`. It refuses an unmanaged existing app or launcher; remove a manually installed copy first. The macOS app is ad-hoc signed and not notarized, so the installer clears the quarantine attribute. `player` is in the default target set on x86-64 Linux and optional on macOS.

`sh sync tools ffmpeg` installs the shared FFmpeg runtime (`ffmpeg`, `ffprobe`, the seven libav shared libraries, and on Linux the bundled libva pair) from the newest `release-<commit>` prerelease of `laputa-systems/ffmpeg-build` that lists `ffmpeg-runtime-<ffmpeg>-<triple>.tar.xz` (discovered through `releases.atom`; dated `YYYYMMDD` releases are ignored) for `aarch64-apple-darwin`, `x86_64-unknown-linux-musl`, or `aarch64-unknown-linux-musl`. It verifies the release `ffmpeg-runtime-<ffmpeg>-<triple>.manifest.json` and the archive against `SHA256SUMS`, accepts only regular files, directories, and the sibling-name library symlinks directly in `lib/` (absolute, nested, `..`, dangling, cyclic, or non-`lib/` links are refused), and checks `share/ffmpeg-build/manifest.json` (`profile`, `target`, `sources.ffmpeg.version`, `producer.commit` equal to the release commit, and `release.archive`) and every `libraries` entry: the library's SONAME or install name, its `sha256`, and its two version links. On macOS it also runs `codesign --verify --strict` on every program and library. It then runs `ffmpeg -version` and `ffprobe -version` from the staged tree. Linux runtimes from ffmpeg-build#88 on also bundle `libva` and `libva-drm`, each a single `lib/<soname>` file with no links, and the manifest must list both or neither. Older Linux runtimes, which a Player release can still pin, need the system `libva` and `libva-drm` (Alpine: `apk add libva`); a runtime that cannot load them fails with that instruction. The tree is installed whole and never modified afterwards under `~/.local/share/ffmpeg/releases/release-<commit>-<triple>-runtime/` (`bin/`, `lib/`, `include/`, `share/`); `~/.local/share/ffmpeg/current` selects the CLI version and `~/.local/bin/ffmpeg` and `~/.local/bin/ffprobe` link through `current`. A corrupted installed tree is replaced from the archive. A failed download, checksum, extraction, validation, signature check, smoke test, or switch keeps the previous installation, and an unmanaged launcher is refused. A tool that links the libraries pins an exact release with `Installer.ensure_ffmpeg_runtime(tool, tag)`: it installs that release if absent without moving `current` (and without network when it is already valid), returns its directory, and records `~/.local/share/ffmpeg/pins/<tool>`. Each sync keeps `current` and every pinned release and removes the rest, including pre-runtime static releases and abandoned staging directories. `tool:player` runs after `tool:ffmpeg`. `ffmpeg` is in the default target set on those three platforms, and `doctor` and the Alpine verifier check both launchers.

`sh sync tools cargo-mutants` installs the newest `release-<sha>` prerelease from the `laputa-systems/cargo-mutants` fork for Linux x86_64/aarch64 (static musl) and macOS aarch64, verifies the archive against the release `SHA256SUMS`, and installs `cargo-mutants` in `~/.local/bin` without needing Cargo at install time. `sh sync tools cargo-llvm-cov` installs the pinned `v0.9.2` release tarball from `taiki-e/cargo-llvm-cov` for Linux x86_64/aarch64 (musl) and macOS aarch64, verifies the archive against a pinned SHA-256, and extracts `cargo-llvm-cov` into `~/.local/bin` without needing Cargo at install time. Both are default tools on macOS and hosts with `~/.cargo/bin/rustup`, subject to the server profile; running either tool still needs a Rust toolchain, and cargo-llvm-cov needs the rustup `llvm-tools` component.

`sh sync tools zzz` installs the `zzz` CLI from the newest `release-*` release of `laputa-systems/zzz` (discovered through `releases.atom`) as a raw static binary for Linux `x86_64` and `aarch64` musl static; the release publishes no `SHA256SUMS`. `zzz` is in the default target set on Linux and skipped on other platforms. `encode` needs macOS and exits early elsewhere.

`sh sync tools shuck` installs the newest `release-*` prerelease of `joshuarli/shck` (discovered through `releases.atom`) for `aarch64-apple-darwin`, `x86_64-unknown-linux-musl-static`, or `aarch64-unknown-linux-musl-static`, and installs the binary as `~/.local/bin/shellcheck`; shuck runs its ShellCheck compatibility mode under that name. `shuck` is in the default target set on those three platforms and the Alpine server profile.

`sh sync tools lz` installs the newest `release-<sha>` prerelease of `joshuarli/lz` (discovered through `releases.atom`) for `aarch64-apple-darwin`, `x86_64-unknown-linux-musl-static`, or `aarch64-unknown-linux-musl-static`, and installs the binary as `~/.local/bin/less`; lz runs its pager under that name. The macOS build is ad-hoc signed and the Linux build is static-musl. It verifies the archive against `SHA256SUMS` before installing, and `LESS-LICENSE` stays in the release zip. `lz` is in the default target set on those three platforms; the Alpine server profile is unchanged. `~/.local/bin/less` shadows the system pager where it precedes `/usr/bin` in `PATH`.

`sh sync tools bctl` installs the newest `release-*` of `joshuarli/bctl` for `aarch64-apple-darwin` or `x86_64-unknown-linux-musl`. It verifies the archive against `SHA256SUMS-<triple>`, extracts it under `~/.local/share/bctl/releases/<tag>-<triple>/`, and runs the staged `bctl image pull` and `bctl doctor`. Only when both pass does it switch `~/.local/share/bctl/current` and link `~/.local/bin/bctl`, so a failing release leaves the previous one selected. Older releases are pruned. `bctl` is not in the default target set.

`sh sync tools ctrs` installs the Docker engine and native Docker-compatible client from the pinned prerelease recorded in [`tools/sync/ctrs.pin.json`](../tools/sync/ctrs.pin.json): `release-<commit>` of `joshuarli/ctrs`, with one zip per target (`aarch64-apple-darwin`, `x86_64-unknown-linux-musl`, `aarch64-unknown-linux-musl`) and, on Linux, the matching `ctrs-init` agent zip. Every asset is checked against the digest the pin records and against the release `SHA256SUMS` before anything is replaced; macOS installs also verify the release binary's signature and its `com.apple.security.virtualization` entitlement rather than re-signing it. `ctrs` lands in `~/.local/bin` with a relative `ctrs-client -> ctrs` link, because `ctrs client` passes that name to Compose and buildx, and Linux also gets `ctrs-init` beside it. macOS additionally unpacks `ctrs-guest-aarch64.tar.gz` into `${CTRS_GUEST_DIR:-$HOME/.local/share/ctrs/guest}` (`Image`, `initramfs.cpio`, and the sparse 1 TiB `data.img` template) with the system `tar`, which restores the template's holes; that template is recorded for uninstall by mode and size instead of content, since hashing it would read a terabyte. A failing download, digest, signature, or extraction leaves the installed engine unchanged, and a second `sh sync tools ctrs` run is a no-op that makes no request. `USR_CTRS_RELEASE_PIN` installs from another pin by absolute path. `ctrs` is in the default target set on those three platforms, and `sh sync uninstall` removes the binaries, the link, and the guest assets it installed. The same pin and the same validation rules (`tools/sync/ctrs_release.py`) serve the [Alpine provisioner](../host/alpine/README.md), which installs that release root-owned into `/usr/local/libexec/ctrs` and runs it as the `ctrs` OpenRC service, so a Linux host has one pinned engine rather than two install paths.

The base layer links a `docker` launcher into `~/.local/bin` that runs `ctrs client`, so `docker` is ctrs, a custom Docker implementation, on a synced Mac and on Linux: the endpoints are `unix://$HOME/.local/share/ctrs/run/docker.sock` for the per-user macOS engine and `unix:///run/ctrs/docker.sock` for the root engine the [Alpine provisioner](../host/alpine/README.md) starts. It runs `$CTRS_BIN` when set, else `/usr/local/libexec/ctrs/ctrs` when the provisioner installed that engine, else `ctrs` from `PATH`, and sets `DOCKER_HOST` to the platform's socket only when neither `DOCKER_HOST` nor `DOCKER_CONTEXT` nor an explicit `-H`/`--host`/`--context` selects another engine. It never edits `~/.docker/config.json` or contexts, and it appends an owned-tool footer naming `joshuarli/ctrs` to `docker --help`. Both the ish and sh shell configurations put `~/.local/bin` ahead of `~/.local/share/sentry-devenv/bin`, so that launcher wins over any Docker CLI on `PATH`. A provisioned Linux host also has a root-owned `/usr/local/bin/docker` from the same launcher source, so OpenRC scripts and the user reach the ctrs engine with no environment set.

`sh sync tools fd`, `rg`, `jaq`, `ast-grep`, `bun`, `gluon`, `git`, `mold`, and `python3` install the owned tools that [`tools/sync/tools.lock.json`](../tools/sync/tools.lock.json) pins through `buildlib.tools` (`python -m buildlib tools install`). The lock records the producer repository, release tag, product, version, and one size- and SHA-256-pinned asset per target triple for `aarch64-apple-darwin`, `x86_64-unknown-linux-musl`, and `aarch64-unknown-linux-musl`; it is regenerated with `sh bootstrap/buildlib-run -- -P -m buildlib tools lock TOOL --tag TAG --lock tools/sync/tools.lock.json` against the releases `stuff`'s `tools-lock` policy approves. The installer uses `buildlib.tools` from the runner's pinned wheel and installs each tool into `${XDG_DATA_HOME:-$HOME/.local/share}/buildlib/cache/<tool>/<sha256>/` with no further network access on a cache hit. Launchers keep their existing conventions: single commands link straight into the cached payload, while `gluon` and `git` keep `current` symlinks under their homes pointing at the payload, and `mold` keeps its `ld.mold` alias. State records under `~/.local/state/dl` hold the locked asset digest, and an unmanaged launcher is refused. `ast-grep` is the owned fork that repomod's dependency inventory uses to parse shell commands; it is in the default target set on the platforms the fork publishes. `bun` is the Bun runtime built from locked upstream source by `laputa-systems/bun-build`; `~/.local/bin/bun` links to `bin/bun` in its cached payload, and it is in the default target set on the same three platforms.

`sh sync tools usr-hook` installs the native fast path for the per-tool-call hooks ([`tools/usr-hook`](../tools/usr-hook/README.md)) from the prerelease pinned in `tools/sync/usr-hook.pin.json`: `usr-hook-release-<commit>` of `joshuarli/usr`, with one `usr-hook-<triple>.tar.xz` per target (`aarch64-apple-darwin`, `x86_64-unknown-linux-musl`, `aarch64-unknown-linux-musl`) and a `SHA256SUMS`. The assets use the layout of buildlib's `bare` tools, such as `fd`: the archive holds one file, `usr-hook-<triple>`, which the installer renames to `usr-hook` in `${XDG_DATA_HOME:-$HOME/.local/share}/buildlib/cache/usr-hook/<sha256>/`; `~/.local/bin/usr-hook` links to it and `~/.local/state/dl/usr-hook` records the digest. The pin has its own file because the runner's pinned `buildlib` wheel validates `tools.lock.json` against a fixed tool table and rejects a `usr-hook` entry. The download is size- and SHA-256-checked, the member list must be exactly the one binary, and the extracted binary must print `usr-hook <version>` for `--version` before the launcher moves. A failed download, digest, archive or smoke test keeps the installed binary (and fails when none is installed), and a second run with an unchanged pin makes no request. With no pin file, sync skips `usr-hook` with a stated message and the hooks run the Python references; if a pinned install already exists, removing the pin removes its launcher, state and payload on the next `apply`. `sync plan` and `sync doctor` report a missing binary as fine, and report an installed binary that cannot run `--version` as a failure, because the hook command `exec`s it without a fallback. Uninstall removes the launcher, state and payload after verifying their recorded fingerprints. `USR_HOOK_PIN` selects another pin by path, for tests.

To cut a release and bump the pin:

1. Land the native and reference hook changes on `main` and let CI pass; the release workflow refuses a commit without green CI.
2. Dispatch `.github/workflows/usr-hook-release.yml` on that commit (`gh workflow run usr-hook-release.yml --ref main`). It tests the crate, builds `usr-hook` for the three targets (static musl in the pinned toolchain image, verified fully static), and publishes the prerelease `usr-hook-release-<sha>` with the archives and `SHA256SUMS`.
3. Run `python3 -I tools/sync/usr_hook_release.py pin usr-hook-release-<sha>`. It reads the release's `SHA256SUMS` and asset sizes and rewrites the pin file.
4. Commit the pin file alone. `python3 -I tools/sync/test_usr_hook_release.py` fails when the tag's commit has a different `tools/usr-hook/` or a different reference hook source (`agent-disk-pressure`, `pi-bridge-guard.py`, `mail.py`, `standards.py`, `standards`, `agent-mail`) than the working tree, so a native or reference change cannot ship without a new release and a pin bump. The check skips with a stated reason when no release is pinned or the tag's commit is not in local history.
5. `sh sync tools usr-hook` installs the pinned release. Verify it with `sh sync doctor`.

Rollback is a revert of the pin commit. Reverting to an earlier pin reinstalls that release on the next `apply` (its payload is reused when still cached); reverting to no pin file removes the managed launcher and its active payload, so the hooks fall back to the Python references. Other cache entries are preserved. Sync reports a launcher outside its managed cache rather than running, replacing or removing it. Deleting `~/.local/bin/usr-hook` has the same effect until the next `apply`.

`sh sync tools gluon` installs the `meson`, `ninja`, and `gluon-build` binaries pinned in `tools.lock.json` for `aarch64-apple-darwin`, `x86_64-unknown-linux-musl`, or `aarch64-unknown-linux-musl`. `~/.local/share/gluon/current` (set `GLUON_HOME` to move it) selects the cached payload and `~/.local/bin/meson`, `~/.local/bin/ninja`, and `~/.local/bin/gluon-build` link through `current`.

`sh sync tools git` installs the Git commands pinned in `tools.lock.json` for `aarch64-apple-darwin`, `x86_64-unknown-linux-musl`, or `aarch64-unknown-linux-musl` from `laputa-systems/git-build`. `${XDG_DATA_HOME:-$HOME/.local/share}/git/current` (set `GIT_HOME` to move it) selects the cached payload and the Git commands link through `current`, with the usual `share/git-core/templates` exclude file still provisioned.

The Claude Code `worktree-create` hook uses the managed Git when installed.
It enables verified CoW by default on APFS and reflink-enabled XFS and
honors an explicit `worktree.cow` setting, including `false`. The hook uses
Git from `PATH` when the managed installation is absent or the repository
has a promisor remote that can require a network fetch.

A source worktree opts in to ignored-state seeding by tracking a
`.worktreeinclude` at its root. The file uses gitignore syntax and is an
allowlist: only paths that both it and Git's ignore rules select are
considered, so tracked files are never candidates. After `git worktree add`
(and therefore after Git's `post-checkout` hook), `worktree-create` runs
`worktree-prepare` from the invoking worktree and prints the path only after
preparation finishes. `worktree-prepare` seeds an existing linked worktree
manually; `--source` selects another registered worktree of the same
repository. It excludes other registered worktrees, never replaces an
existing destination, and does not write through a symlinked parent. Each file
is cloned with APFS `clonefile` or Linux `FICLONE` and published with a
no-replace rename after the clone is stable. When the file system cannot
clone, the path is skipped unless `.worktreeinclude` contains
`# worktree-copy-fallback: always` or `--copy-fallback always` is given.
Cloned and copied totals, failed paths, and skip counts by reason are
reported on stderr, with the first three skipped paths shown per reason; a
clean worktree left by an interrupted creation is resumed. The hook does not
run dependency or build setup; callers do that after the path is returned.
`worktree-retire` remains the only lifecycle owner.

`sh sync tools zig` installs the `laputa-systems/zig-build` release pinned in `tools/sync/tools.lock.json` for `aarch64-apple-darwin`, `x86_64-unknown-linux-musl`, or `aarch64-unknown-linux-musl`. The release's `SHA256SUMS` must list the pinned archive name and digest. buildlib streams the archive and publishes it only when its locked size and digest match. It verifies the release manifest and archive against that file, checks the bundled identity and compiler digest, and runs the staged compiler's version, help, and compile/run checks before selecting it. The complete tree lives at `${XDG_DATA_HOME:-$HOME/.local/share}/zig/releases/<tag>-<triple>/`; `zig/current` selects it and `~/.local/bin/zig` links through `current`, keeping the compiler and its library together. Release provenance is recorded under `${XDG_STATE_HOME:-$HOME/.local/state}/dl/zig`; verified cached releases can be selected again, and a failed validation preserves the previous selection. The installer refuses unmanaged launchers. `zig` joins the default tool set on the three supported targets; a server profile includes it only when its tool list names it. Plan and doctor inspect it when its state record exists. Uninstall verifies the recorded installation fingerprints before removal.

`sh sync tools ssh` and `sh sync tools oxish` install `ssh-<version>-<triple>.tar.xz` (the six OpenSSH commands at the archive root) and `oxish-<version>-<triple>.tar.xz` (`bin/oxish-server` and `bin/oxish-session`) from the newest `release-<sha>` prerelease of `laputa-systems/ssh-build`, with the shared build-repository release discovery, manifest and `SHA256SUMS` checks. The trees live under `${XDG_DATA_HOME:-$HOME/.local/share}/ssh/releases/<tag>-<triple>/` and `.../oxish/releases/<tag>-<triple>/` (set `SSH_HOME` or `OXISH_HOME` to move them).

Sync prunes a recorded link whose old layer source is gone, including a link that mirrored a layer symlink to a home path the layers still provide; `sh sync plan` lists these as `PRUNE`. Foreign links, still-present source links, and unrecorded links are preserved, except two legacy adapters with exact old targets: `~/.claude/AGENTS.md -> ../.codex/AGENTS.md`, which made Claude load the shared contract twice, is pruned, and `~/.claude/CLAUDE.md -> ../.codex/AGENTS.md` is retargeted to the declared bootstrap. To retire a managed link, remove its tracked declaration and run `sh sync links`. Test with an isolated `TARGET` scratch home; the old standalone `sym` command has been retired.

`~/.claude/skills -> ../.agents/skills` is declared in `tools/sync/links.py` instead of as a layer file, because Claude Code would otherwise discover the tracked link while working inside this repository and list every skill twice. A layer file at that path is an error.

## agent-desktop

`agent-desktop` is installed by default on Apple Silicon Macs running
macOS 27 or later. Run `sh sync tools agent-desktop` to install or update
it alone from the latest stable
[upstream release](https://github.com/vercel-labs/agent-desktop/releases)
(v1.3.1 or newer).
This integration is macOS-only and does not add a tool to Linux hosts.

Sync verifies the native archive against GitHub's SHA-256 digest and stages
the CLI with its matching `agent-desktop-macos-helper` under
`${XDG_DATA_HOME:-$HOME/.local/share}/agent-desktop-native/releases/`.
Both remain real executables in the same `bin/` directory, with their
upstream signatures intact. A single `current` symlink selects the pair;
`~/.local/bin/agent-desktop` points through it. The helper must not be
replaced with a symlink. Sync checks the version and embedded desktop/macOS
guides before activating the bundle; failed validation preserves the
previous selection. Managed paths participate in normal sync ownership
and uninstall. Plan and doctor also check the helper's file identity,
ownership, and file/directory permissions.

The binary embeds its own instructions: `agent-desktop skills get desktop`
and `agent-desktop skills get platform` return JSON with Markdown at
`data.content`. The [shared skill](../dotfiles/base/.agents/skills/agent-desktop/SKILL.md)
loads those guides from any coding harness. There is no Node.js runtime,
Homebrew package, MCP registration, or background service to configure.

After installing, run `agent-desktop status`. If Accessibility is missing,
run `agent-desktop permissions --guide`, grant the launching terminal or
agent app access in System Settings, then run `agent-desktop permissions`
again to confirm. Screenshots also require Screen Recording. The installer
prints a reminder after an install, and `sh sync doctor` lists a non-fatal
`desktop:permissions` warning while either grant is outstanding.
Installation does not prompt for permissions or perform GUI actions; those
checks need a logged-in macOS desktop. See the
[upstream macOS guide](https://agent-browser.dev/desktop/platforms/macos).

## Cross-harness Pi SDK subagent bridge

`sh sync bridge` reconciles bridge registrations and the independently enabled Pi authentication and agent-mail tasks selected by `harnesses.json`. When `pi-subagent-bridge` is enabled, it selects the managed Node.js/Pi runtime dependencies required by the active bridge lanes. When disabled, removing owned bridge registrations depends only on the layer links; independently enabled Pi authentication can still select the Pi runtime. The command does **not** install Command Code, Claude Code, OpenCode, Homebrew packages, or any other npm-managed harness as a prerequisite. Node.js itself is downloaded from the checksum-pinned static artifact mirror when absent; its **bundled** npm is not upgraded or queried against the npm registry.

`sh sync tools pi` installs the runtime selected by [`tools/pi/runtime.pin.json`](../tools/pi/runtime.pin.json). The [Pi runtime guide](pi.md#pinned-npm-free-pi-runtime) owns the artifact verification, cache, profiles and rollback contract. **Ordinary Pi setup and startup make no npm, npx, package-registry, `pi install`, or `pi update` request.** The Pi settings have `packages: []`; any nonempty package declaration is a hard error. Updating the closure belongs to the explicit `/pi-update` workflow.

The `pi-extensions` sync task now validates that offline-only policy without mutation. The `pi-subagent-bridge` dependency directory links to the very same installed runtime, instead of running npm to install a second SDK. When `harnesses.json` enables `pi-subagent-bridge`, `sh sync` registers it with Claude and Pi; Codex reads its generated MCP entry. When disabled, sync removes owned Claude/Pi/OpenCode registrations without installing bridge dependencies, and generation omits the Codex entry. Native Pi and its subagents remain enabled independently. The `pi-auth` task runs alongside them on non-server profiles (and via `sh sync bridge`): it seeds `~/.pi/agent/auth.json` with the `opencode-go` provider whose key is the runtime command `!opencode auth export opencode | jaq -r '.[] | select(.active) | .value.access'`, so Pi resolves a fresh OpenCode Go access token itself and sync never stores one. Existing entries — including a user-customised `opencode-go` — and other providers are preserved; an unreadable or non-object `auth.json` is a conflict and is never rewritten. OpenCode never registers the bridge: `sh sync` and `sh sync uninstall` remove an owned OpenCode registration instead, and `sync doctor` verifies it is absent (see the `orchestrate` skill). Foreign MCP servers, credentials and sessions are preserved. The `mail-mcp` task registers the `agent-mail` stdio MCP server with Claude (`~/.claude.json`) and Pi (`~/.pi/agent/mcp.json`); Codex and OpenCode read their tracked `agent-mail` entries. It also retires the Intercom installation earlier syncs left behind — the companion launchers in `~/.local/bin`, `~/.local/share/agent-intercom`, the `claude-intercom` entry, `~/.pi/agent/intercom`, and an owned OpenCode `plugins` registration — preserving files it does not recognize. See the [agent mail reference](mail.md#harness-registration).

Headless server profiles skip normal MCP registration but can invoke `sh sync bridge` explicitly. Command Code's `cmd login` remains a separate interactive authentication step.

**Boundary:** other sync-managed tools such as Command Code, Cloudflare utilities and npm itself may still use npm and the network. The no-npm contract applies to Pi CLI/SDK/bridge only, not the entire tool graph.

The former top-level tool installer has moved to `tools/sync/installer.py` and is private. Use `sh sync` for the full setup, `sh sync tools NAME` for an individual tool, and `sh sync list` to see default tools. Historical installation records under `~/.local/state/dl` are retained to recognize existing installs, not as a separate command.

## Python DAG executor

The public `sync` is a POSIX shell launcher. It runs the executor in `tools/sync/main.py` through `bootstrap/buildlib-run`, an unmodified copy of [buildlib's bootstrap](https://github.com/laputa-systems/buildlib/blob/v0.13.0/docs/bootstrap.md) at `v0.13.0`. The script needs only `sh`, `curl`, `tar`, `xz`, and `sha256sum` or `shasum`. It downloads the CPython 3.15 build and the buildlib wheel pinned in `bootstrap/python.lock`, verifies their size and SHA-256, caches them under `${BUILDLIB_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/laputa-buildlib}`, and runs the executor with the wheel on `PYTHONPATH`. The executor imports `buildlib.dag` and `buildlib.tools` from that wheel, so `python.lock` is the only buildlib pin sync uses. The first command on a host with an empty cache, including `plan`, `doctor`, and `links`, needs network access; later commands run offline. Sync runs on the hosts python-build supports: Apple silicon macOS 27 or newer, and x86-64 or ARM64 Linux with musl 1.2.5 or newer at `/lib/ld-musl-<arch>.so.1` (Ubuntu 26.04: `apt-get install musl`). Other hosts stop with an install hint; there is no fallback interpreter. The runner's Python is separate from the `python3` tool that sync installs into `~/.local/bin`. To adopt a buildlib release, copy its `bootstrap/` directory over this one and run the sync checks.

Sync itself needs the musl loader on Linux, so every Linux host it runs on can start the locked python-build CPython and the musl-linked `ffmpeg` and `player` builds. A `python3` installed by the retired `uv python` fallback under `${XDG_DATA_HOME:-$HOME/.local/share}/uv-python` stays claimed for uninstall; the next `sync tools python3` replaces its launchers with the locked CPython.

[`tools/sync/installer.py`](../tools/sync/installer.py) installs `python3` from the `cpython` entry of `tools/sync/tools.lock.json` — the `release-*` prerelease of `laputa-systems/python-build` that `stuff`'s tools-lock policy approves — for `aarch64-apple-darwin`, `x86_64-unknown-linux-musl`, or `aarch64-unknown-linux-musl`, through `buildlib.tools` into `${XDG_DATA_HOME:-$HOME/.local/share}/buildlib/cache/cpython/<sha256>/`. `buildlib` verifies the pinned size and SHA-256 before extraction and rejects unsafe archive members; the installer then runs the same sqlite3/ssl/subprocess smoke test on the cached interpreter before switching `~/.local/bin/python3` and `python3.15` to it. A failed download, verification, or smoke test preserves the previous installation.

Each task declares prerequisites, an observation of current state, an apply operation, a postcondition, and resource ownership. The scheduler topologically orders tasks, detects cycles and missing dependencies, runs disjoint tasks when safe, and prevents downstream tasks from executing after a failed dependency. `sync plan` and `sync doctor` run the task probes without mutating the managed home. Tool tasks retain update-check semantics: a present launcher is not treated as proof that a newer upstream version doesn't exist, so the underlying installer reconciles it on apply. `CHECK` in a plan means an update check will be performed, not that one is known to be necessary. Tools pinned in `tools/sync/tools.lock.json` and installed through buildlib (`fd`, `rg`, `ast-grep`, `bun`, `jaq`, `mold`, `python3`, `git`, `gluon`) are observed against the lock instead, without network access, and `usr-hook` the same way against `tools/sync/usr-hook.pin.json`, which also runs the installed binary. One is current only when the locked release is in buildlib's cache, every launcher selects it, and its state record names it. A tool whose launchers still run another installation is reported as keeping it until the locked release installs, which is also what `apply` does when that install fails; a tool with a missing launcher is reported as missing. Either way `plan` lists it to apply and `doctor` fails.

The private `tools/sync/installer.py` remains a **leaf adapter** for platform-specific downloads, checksum checks, and legacy ownership records. Python invokes it with one tool per task and runs disjoint tasks in parallel up to `SYNC_JOBS` (default: the number of CPUs), starting tasks on the critical path (Node.js, `jaq`, `uv`) first so their dependents are not starved. Each tool owns a disjoint install prefix, launcher, and state file, and the DAG declares every shared prerequisite: Node.js before the npm tools, `pnpm` before `dsh`, and links before tools. `pnpm` is a standalone release binary with no Node.js prerequisite, so it no longer declares one; `dsh` is currently disabled and skips installation rather than invoking npm. Tool output from parallel installs may interleave. The `sync uninstall` compatibility adapter reads existing ownership records, unregisters managed bridge entries from Claude, Pi, and OpenCode, and removes the `agent-mail` registration together with the retired Intercom launchers, shims and install trees.

Examples: `sh sync tools cmd` resolves Node.js first; `sh sync tools python3` installs the newest verified python-build release directly; `sh sync bridge` selects Node.js, Pi, and bridge registration, without installing Command Code or OpenCode. Set `SYNC_JOBS` to bound concurrency (default: the number of CPUs). A stale `nodejs/current` symlink whose target resolves inside its install directory but is relative or points at an unmanaged release is warned about and replaced with a managed install; a `current` link pointing outside still fails. A previous managed Node release remains selected until its replacement validates. Failed downloads or validation preserve node/npm/npx and allow retry.

The macOS fresh-home CI job resolves the public pnpm release in a dedicated GitHub Actions step. `USR_PNPM_RELEASE_METADATA` supplies the release tag and asset digests to sync so it can verify the standalone archive without an unauthenticated API lookup. The GitHub token lives in the metadata step.

### Experimental XSH executor

The opt-in runs these commands without Python: `sh sync list`,
`sh sync launchers`, `sh sync links`, `sh sync layers`, `sh sync tools`,
`sh sync plan`, `sh sync doctor`, `sh sync apply`, `sh sync bridge`,
`sh sync uninstall` and `sh sync hosts`, which `sh sync plan|doctor|apply --all`
selects.
`tools/sync/sync.xsh` owns that command table. `check`, `check docs` and
`check-parallel` are developer test runners: they stay outside the XSH parity
gate, and the XSH executor refuses them with exit 2 and no Python fallback, as
it does any command it lacks. `hosts` and `--all` come from
`sync_fleet.xsh`, which reads the policy `hosts` map in key order (comment
lines and trailing commas allowed, repeated keys keep the first position and
the last address), detects this machine from `tailscale ip`, and visits every
host in parallel: the local host with `sh -c SCRIPT` in the checkout, the others
with `ssh -o BatchMode=yes -o ConnectTimeout=8 NAME PREAMBLE+SCRIPT`, using
Python's repository and pull scripts, per-step limits (120 s for the
repository step; 300 s for `plan` and `doctor`, 1800 s for `apply`), error
classes (timed out, unreachable, repository update failed, no output) and
apply gating. It reads the key=value lines and the last schema-1 JSON line,
and prints Python's table through `sync_report.xsh`. `--all` maps and refuses
exactly as `main.py`'s `all_machines()` does. Not reproduced: Python's
traceback for a policy whose top level is not an object (the XSH executor
reports a missing hosts map) and any spawn failure other than a missing `ssh`.
The `done in Ns` lines on stderr come in completion order, but print once every
host has finished. `plan`, `doctor`, `apply` and
`bridge` declare the same home graph and select the same goals as Python
(`sync_home.xsh`). `apply` and `bridge` exit 2 for a tool the executor cannot
install; the check runs before any task. Pi auth and
Pi extensions come from `sync_pi_tasks.xsh`, host packages and kache from
`sync_host.xsh`, the Claude, Pi, OpenCode and agent-mail registrations from
`sync_bridges.xsh` (`claude-mcp` and `pi-mcp` probe and apply through the
ports of `claude-worker.py` and `pi-worker.py`), and the login and agent-desktop permission lines from
`sync_auth.xsh`. `uninstall` (`sync_uninstall.xsh`) applies Python's
path, kache and fingerprint refusals to every record before removing the four
bridge registrations, then removes the verified directories, files and kache
and the empty recorded directories, with Python's messages. `doctor` runs `sync_doctor.xsh`, which prints
`dotfiles/doctor`'s lines in process, without Python. It spawns
`sh sync plan`, `list` and `launchers` as the script does, and the host's
`brew` and `readlink`. A bridge helper that Python would let crash is
reported with only the traceback's last line. `tools` selects the same inventory
and prerequisite closure as Python (`sync_inventory.xsh`) and reconciles it
with buildlib's graph library under `SYNC_JOBS` and `SYNC_TOLERATE`. It
installs the locked tools `ast-grep`, `bun`, `fd`, `git`, `gluon`, `jaq`,
`mold`, `python3` and `rg` (`sync_locked.xsh`), and installs, keeps or
retires the pinned `usr-hook` release with the same staging checks
(`sync_usr_hook.xsh`). It also installs the single-binary release tools
(`fastermod`, `tm`, `ish`, `stuff`, `e`, `fz`, `srv`, `rage`, `vault`,
`syncthing`, `shuck`, `gh`, `img`, `lz`, `cargo-mutants`, `cargo-llvm-cov`
and `zzz`) from their GitHub feeds and SHA256SUMS (`sync_release_tools.xsh`);
`mactop` and `view` install there too; on macOS they also stage, sign
(`codesign`), de-quarantine (`xattr`) and replace the app under
`SYNC_APPLICATIONS_DIR` (default `/Applications`), and `mactop` writes and
loads its LaunchAgent with `launchctl`, all with Python's bytes, output and
ownership claims, and both refuse an unmanaged app or plist, clean their stage
and roll back a failed `launchctl` step as described above. `zig`, `node-build` and `uv` install from their
verified release manifests and checksums (`sync_bundles.xsh`). `nodejs`, `pnpm`, `cmd`, `cf`,
`agent-browser` and `dsh` install through the npm-tool path (`sync_node.xsh`);
requests to `api.github.com` carry `GITHUB_TOKEN` or `GH_TOKEN` as Python's do.
`ssh`, `oxish`, `bctl`, `ctrs`, `ffmpeg` and `player`
install through `sync_archive_tools.xsh`, which ports Python's archive-bundle
path: staged extraction, the `current` and `releases` layout checks, state
records and the same `gh`, `codesign`, `xattr`, `install_name_tool` and
`ldd` commands. `ffmpeg` verifies the runtime's libraries (ELF soname or
Mach-O install name), manifest and programs before selecting it. `player`
pins its declared runtime and restores the pin when the install fails. Two
Python paths are not reproduced exactly: a malformed `Info.plist` makes the
XSH executor skip `player` with "Info.plist is unreadable" where Python fails
with an expat error, and `archive.list` aborts the process on a corrupt
Player tarball whose checksum still matches (XSH-226). `claude` runs the
mirror's pinned install script, `codex` and `opencode` install their pinned
mirror archives, and `devin` installs the release its manifest names, each
with Python's legacy-launcher, ownership and refusal rules
(`sync_harness_tools.xsh`). `antigravity` (`agy`), `muse`, `fx`,
`agent-desktop` and `ghostty-custom` (`ghostty`) install from
`sync_app_tools.xsh`: the first two run the pinned mirror installers with
`bash`, `fx` also merges `fx-settings.json` into `~/.fx/settings.json`, and
`agent-desktop` needs macOS 27 or newer on arm64 (read with `sw_vers`).
`ghostty-custom` installs into `GHOSTTY_APPLICATIONS_DIR` or, as Python does,
`/Applications`; every test redirects it. `pi` installs, keeps or refuses the pinned Pi
release (`sync_pi.xsh`): it checks the pin, the provenance and `SHA256SUMS`,
extracts only a layout-checked closure, and writes the receipt, the launcher
and the generation selection with Python's bytes. Python's `EOFError` on a
release whose compressed stream ends inside the archive is reproduced; one
that loses only the stream footer after a complete archive installs under
Python and is refused by the XSH executor. If the selected graph holds
any other task, including a prerequisite or bare `tools` on a platform whose
defaults include unported tools, it exits 2 before changing anything.
Installer progress under `SYNC_VERBOSE` needs an XSH runtime at `e1b2e08b6`
or later; earlier runtimes drop `print` from graph tasks. `links` keeps the
Python executor's discovery, plan, report, ownership and pending-link journal
formats, so either executor can repeat, recover or roll back the other's
work. It applies through a descriptor rooted at the physical home: each
mutation uses the resolved, symlink-free parent path, and a component swapped
for a symlink after planning makes the operation fail. A new link is staged
and then moved into place with a no-replace rename, so an existing entry is
never overwritten.
#### Selecting the pinned XSH executor

`SYNC_EXECUTOR=xsh sh sync COMMAND` runs the XSH executor from two checked-in
locks, with no Python, buildlib checkout or path variables. `SYNC_EXECUTOR=python`
runs the Python executor, as does leaving it unset or empty. Any other value
exits 2 before anything runs, and so does a set, nonempty `SYNC_EXECUTOR`
(`python` included) together with `SYNC_XSH_LOCK`, `SYNC_XSH_BUILDLIB`,
`SYNC_FD_XSH` or `SYNC_FD_XSH_ENTRY`. An empty `SYNC_EXECUTOR` counts as unset,
so the opt-in variables below still apply. A failure on the XSH path never falls
back to Python.

- `bootstrap/xsh-runtime.lock` pins one raw `xsh` executable per target:
  `TARGET HTTPS_URL BYTE_COUNT SHA256 SOURCE_REVISION`.
- `bootstrap/xsh-library.lock` pins buildlib's XSH modules: one
  `wheel HTTPS_URL BYTE_COUNT SHA256` row for the laputa-buildlib wheel, which
  ships them under `buildlib/xsh/` from 0.12.0, and one `module NAME SHA256`
  row per module.

The library lock pins laputa-buildlib 0.13.0. The runtime lock is empty until an
XSH release with raw assets qualifies, so the selector fails closed with
`xsh-run: no runtime pinned for TARGET in .../bootstrap/xsh-runtime.lock`
(exit 1).

`bootstrap/xsh-library-run` reads the library lock and looks for the directory
`buildlib-LOCK_SHA256`, keyed by the SHA-256 of the whole library lock file, in the
runtime cache (`SYNC_XSH_CACHE`, default `${XDG_CACHE_HOME:-~/.cache}/usr-xsh`).
Any change to the lock, including dropping or reordering a `module` row for the
same wheel, therefore selects a new directory and acquires it once. The previous
directory stays until you remove it; nothing reads it, and deleting the whole
cache directory is always safe. A warm launch accepts the directory only when it
is a real directory whose entries, dotfiles included, are exactly the locked
modules, each a regular file whose SHA-256 matches the lock. The cache, the
library directory and each module must be owned by the current user and not
group- or world-writable. The launcher then runs `xsh-run` in the same shell with
`XSH_MODULE_PATH` on that directory and makes no network request. A symlinked
cache or library directory, a missing, extra, linked or modified file, or an
entry another user could write is refused with the path; the launcher never
repairs a cache entry. Checksums use `sha256sum`, as `xsh-run` does.

On a miss the launcher creates the cache with mode 0700 if needed, creates a
private staging directory in it and runs `xsh-run` on
`tools/sync/sync_library.xsh`, which imports nothing from buildlib and re-checks
its arguments with the same rules as the lock parser. It fetches the wheel with
`sync_fetch.download_https`, or copies `SYNC_XSH_LIBRARY_ASSET` (an absolute path
to the wheel), and checks the byte count and SHA-256. The fetch uses the locked
byte count as the body limit, fails on a non-2xx status, follows at most three
redirects and only to HTTPS locations, and fails a request that runs longer than
120 seconds (as `xsh-run`'s `curl --max-time 120` does) or whose body stalls for
30 seconds. It then extracts only the locked members with XSH's zip support, which
refuses `..` and absolute member names, links, special files and duplicate names
anywhere in the archive. It sets the directory to 0700 and every module to 0600
whatever modes the wheel records, checks the extracted set and digests, and
publishes the directory with a no-replace rename, so a module that differs from
its lock row is refused before anything is published. When two launches race,
the first rename wins and both verify the winner.

The acquisition runs as a background child of the launcher. HUP, INT, QUIT or
TERM, whether sent to the launcher alone or to its process group, makes the
launcher send TERM to the child and wait for it, remove the staging directory,
print whether a library was published, and die by the same signal. busybox `sh`
cannot re-raise QUIT, so there the launcher exits 131. A cold runtime fetch in
`xsh-run` runs `curl` the same way and dies by the signal too. SIGKILL leaves a
`.buildlib.*` or `.xsh-run.*` staging directory that no launch reads; delete it at
will. The runtime follows the same rules through `xsh-run`, which also requires
its cache directory and cached runtime to be owned by the current user and not
group- or world-writable, and `SYNC_XSH_ASSET` preseeds it, so a cold launch with
both preseeds set makes no network request.

Nothing defends against the same user, who can also rewrite the launcher. The
pins are as trustworthy as the release that filled them.

Fill both locks from published releases, then run the tests below:

```sh
python3 tools/sync/xsh_lock.py runtime release-<40-hex XSH revision>
python3 tools/sync/xsh_lock.py library <laputa-buildlib version>
```

Both refuse a download or redirect that leaves HTTPS and replace the lock only
whole. `runtime` downloads every target's `xsh-TAG-SUFFIX` asset and requires it to
match the release's `.sha256` sidecar. `library` downloads the wheel from the
stuff PyPI registry, checks every `buildlib/xsh` module except `*_test.xsh`
against the wheel's `RECORD`, and fails unless the wheel holds every buildlib
module `tools/sync/*.xsh` imports. `tools/sync/test_xsh_lock.py` covers both
offline. `tools/sync/test_xsh_acquire.py` runs the selector through
`sh sync list` on disposable homes with `SYNC_LINKS_XSH` and
`SYNC_LINKS_XSH_BUILDLIB` set. It covers cold and warm launches, wrong size and
digest, a truncated or oversized wheel, a module row the wheel does not match,
malformed locks (refused alike by the launcher and the acquisition entry),
symlinked, corrupted and other-user-writable entries, published modes, a lock
change, escaping members, interruption of the library and runtime fetches by
signals sent to the launcher alone or its group, concurrent first launches,
selector conflicts and unsupported hosts. With `openssl`
available it also serves the wheel from an HTTPS loopback server whose test CA
`SSL_CERT_FILE` names, to cover redirects, a refused downgrade to HTTP, error
statuses, an oversized body and a stalled body through XSH's `net.download`. It also checks that no Python runs: on Linux with `strace`
it traces every `execve`, and elsewhere recording shims sit on `PATH`.

#### Opt-in variables and differential tests

Set `SYNC_XSH_LOCK` to an absolute runtime lock path in the format above and
`SYNC_XSH_BUILDLIB` to an absolute buildlib XSH module directory
(`src/buildlib/xsh` in a buildlib checkout from 0.12.0, `xsh` before it). Set
`SYNC_XSH_ASSET` to preseed the raw executable.

The launcher verifies the pinned length and SHA-256 before caching a runtime,
and gives a fresh runtime a modification time of 2000-01-01. Later launches
reuse an owner-only verification stamp when the runtime's listed identity is
unchanged and `find -newer` reports the stamp strictly newer than the runtime.
BusyBox `find -newer` compares whole seconds, so a write in the stamp's own
second counts as not older and forces a full verification. A runtime written
after the stamp, including one written in the same second, is therefore
rehashed. A runtime whose time was not backdated, such as one rehashed after a
change, may be rehashed once more before its stamp is strictly newer. This
detects filesystem writes that change the listed identity or the modification
time, but not silent storage corruption or a rewrite that restores the listed
identity and a modification time older than the stamp. Because `ls -l` lists
only the day for a date that old, a fresh runtime's listed identity survives a
same-size rewrite that restores any time on 2000-01-01.
Deleting the stamp forces a full verification. The stamp does not defend
against the same user, who can also replace the launcher.

The direct-runtime opt-in still accepts an absolute `SYNC_FD_XSH` binary and
`SYNC_FD_XSH_ENTRY` pointing at buildlib's `install.xsh`. Do not combine the
opt-ins. Unset both pairs to use or roll back to Python.

Compare both paths on a disposable home with:

```sh
python3.15 tools/sync/test_xsh_tools_journey.py /absolute/xsh /absolute/buildlib/src/buildlib/xsh/install.xsh
SYNC_LINKS_XSH=/absolute/xsh SYNC_LINKS_XSH_BUILDLIB=/absolute/buildlib/src/buildlib/xsh python3 -I tools/sync/test_links.py
SYNC_LINKS_XSH=/absolute/xsh SYNC_LINKS_XSH_BUILDLIB=/absolute/buildlib/src/buildlib/xsh \
  sh bootstrap/buildlib-run -- -P -s tools/sync/test_integration.py
```

The tools verifier uses a cached Python and wheel only for the oracle and
rollback. It checks the pinned runtime, live tool releases, report, executable
content, ownership fingerprints, repeat, and rollback. With the two variables
set, `test_links.py` also runs every applicable link case through
`test_links_driver.xsh`; interrupted states come from Python's apply, so XSH
recovers Python's journal. `test_integration.py` compares `links` and `layers`
reports, home links and ownership records with Python through the public
launcher, and checks rollback in both directions. It compares `plan`,
`doctor` and `bridge` reports and home contents with Python on the server
profile, and `plan` on the desktop profile with every switch on;
`test_xsh_tools_pi.py` compares `bridge` on that profile, which installs Node.js
and Pi from offline fixtures. It also runs `tools` for
the locked layouts offline, from a synthetic lock and a preseeded buildlib
cache, and compares reports, launchers, state records, ownership records and
manifests with Python, including legacy git cleanup, a missing-asset failure
with and without tolerance, and refusal of disabled and unported tools. Without the variables these
classes are skipped.

Download tests set `SYNC_XSH_OFFLINE_URLS` to a JSON map from URL to
`{"path": FILE}`, `{"status": CODE}` or `{"location": URL}`. XSH installers
fetch through `sync_fetch.xsh`, which then serves only that map and refuses
every other URL; the oracle gets the same behavior from
`tools/sync/offline/sitecustomize.py` on `PYTHONPATH`, which replaces
`urllib.request.urlopen`. Neither executor reaches the network in these tests.

`SYNC_HOST_ROOT` is a test seam, not a deployment setting: leave it unset on a
real host. When it is set, both executors and `dotfiles/doctor` read these host
files beneath it instead of `/`:

- `/etc/os-release`, which decides whether a Linux host gets the `host:alpine`
  task and doctor's Alpine DNS check; doctor sources it as shell in a subshell.
- `/etc/alpine-release`, whose presence selects musl release assets without
  asking `ldd`.
- `/etc/unbound/unbound.conf`, and `unbound-checkconf` in `/usr/sbin`, `/sbin`
  and `/usr/local/sbin`. The executors try `PATH` first; doctor puts the
  prefixed `sbin` and `bin` directories ahead of `PATH`, so one `sync doctor`
  run can consult two different validators.
- `/etc/home/install-mode`, the profile when `DL_PROFILE` is unset.

Nothing else moves. `host/setup-linux`, which `host:alpine` runs to apply,
still reads and writes the real `/etc`, so a set root would let the status
probe and doctor judge a fixture while setup changes the real host. A relative
value is refused before anything reads it: the launcher and `dotfiles/doctor`
exit 2, and both executors fail when entered without the launcher. The
variable grants nothing that control of the same user's environment does not
already grant. `sync` and doctor run as the invoking user, and the provisioner
and `host/setup-linux` neither run them as root nor read the variable. Whoever
sets it chooses the content of those files and the validator that runs, as the
same user's `PATH` already lets them choose `uname`, `ldd` and
`unbound-checkconf`. The test fixtures point it at an empty scratch
directory, so a fixture home on an Alpine machine sees neither the real Alpine
release nor its Unbound configuration; a test that needs an Alpine host writes
those files there.

A release asset's identity is the ETag of a ranged `GET` (`Range: bytes=0-0`).
Both executors read at most 64 KiB of that response, so a server that ignores
`Range` and answers 200 with the whole asset costs one header read, not a
download. Python stops reading and keeps the headers. XSH's `net.request`
fails a response whose body exceeds its limit and returns no headers, so
`sync_fetch.probe` repeats that request as `HEAD` (with the same `Range`
header and no body) and reads the ETag from it. Fixtures serve a `path` larger
than the limit as such a server; `sitecustomize.py` reads fixture bodies from
their files on demand.

#### Qualification journey

`tools/sync/xsh-qualify` qualifies the XSH executor on one host against the
live network, with no Python in its XSH phases. It takes the runtime from the
same variables as `sh sync` (the `SYNC_FD_XSH` pair, or `SYNC_XSH_LOCK` and
`SYNC_XSH_BUILDLIB` with an optional `SYNC_XSH_ASSET`), clones the repository
at a revision into each disposable home under a scratch directory, and runs
every sync command with `env -i`, so no inherited `XDG_*` variable can point a
run at the invoking user's home. It prints one PASS, LIMIT or FAIL line per phase:
identity, Python-free exec chain, cold HTTPS, warm offline, corrupted tool
payloads, corrupted runtime pins (through a lock it writes for the runtime under
test, with an unreachable URL), SIGKILL during install, concurrent runs, and
rollback through Python in both directions. The exit status is the number of
FAIL phases. A failing phase whose runs logged a name-resolution error names
those runs as an infrastructure failure, so a resolver outage is told apart from
a sync defect, and the phase still fails.

LIMIT marks a known limit both executors share. It is used only when the journey
reproduced the same outcome with the Python executor in the same run and the
line names the ticket. Any other failure, and any difference between the
executors, is FAIL. Two phases can report LIMIT:

- Corrupted payloads (5a): every corruption case must leave the same outcome
  under Python on a separate home (USR-175, BLIB-12).
- Interruption (6): a Python `tools` run, killed the same way, must leak staging
  of every kind XSH leaked, with kinds compared by location (the launcher
  directory, a buildlib tool cache, the ctrs data directory), and otherwise
  converge to the uninterrupted install (USR-176, BLIB-13). The
  homes are compared without staging entries, so a difference outside staging
  stays FAIL.

The runtime-pin phase checks `xsh-run`'s verification stamp. It rewrites a
stamped runtime in place once its modification time has passed the stamp's. It
also truncates or grows the runtime with its modification time restored,
replaces it with a symlink. It also removes the stamp, garbles it, or gives it
the runtime's modification time, before flipping a byte with the time
restored. Each of these runs must be refused, and
the last three must go through full verification. An intact runtime without a
stamp must run and be restamped. A same-size rewrite with the inode and
modification time restored under a valid stamp is printed as an observation,
not judged, because the stamp does not detect it by design.

Run it with `TMPDIR` under `.work/tmp`. `SYNC_FD_XSH_ENTRY` names `install.xsh`
in buildlib's `xsh` module directory, which is `src/buildlib/xsh` since buildlib
0.12.0 and `xsh` before it:

```sh
SYNC_FD_XSH=/absolute/xsh SYNC_FD_XSH_ENTRY=/absolute/buildlib/src/buildlib/xsh/install.xsh \
  XSH_QUALIFY_XSH_REVISION=<40-hex xsh revision> \
  sh tools/sync/xsh-qualify "$PWD/.work/tmp/qualify" [REPOSITORY [REVISION]]
```

Once `bootstrap/xsh-runtime.lock` pins a published runtime, the same journey
qualifies the public-asset path. Leave `SYNC_XSH_ASSET` unset, so the cold phase
fetches the locked URL, and the runtime-pin phase reuses the fetched bytes:

```sh
SYNC_XSH_LOCK="$PWD/bootstrap/xsh-runtime.lock" SYNC_XSH_BUILDLIB=/absolute/buildlib/src/buildlib/xsh \
  sh tools/sync/xsh-qualify "$PWD/.work/tmp/qualify"
```

- **macOS:** every run is under `sandbox-exec`: writes outside the scratch
  directory, `/dev` and `/private/var/folders`, and exec of `launchctl`, `ssh`
  and `tailscale`, are denied; XSH runs also deny exec of any path containing
  `python`, and offline runs deny the network. macOS offers no unprivileged
  syscall tracer and does not log these denials, so the exec chain is the list
  of PATH-resolved programs (recording shims on `PATH`) plus the guarantee that
  any Python exec fails the run. An exec by absolute path whose failure the
  caller tolerates is not observed.
- **Linux:** needs `strace` (the exec chain lists every `execve`) and
  `unshare --map-current-user --net` (offline runs). For Linux arm64 on a macOS
  host, run Alpine as an unprivileged user with the checkout's `.git` and
  buildlib mounted read-only:

  ```sh
  docker run --rm --platform linux/arm64 --cap-add SYS_PTRACE --security-opt seccomp=unconfined \
    -v "$HOME/usr/.git:/src/usr.git:ro" -v /absolute/buildlib:/buildlib:ro -v /absolute/xsh-dir:/xsh:ro \
    -v "$PWD/tools/sync/xsh-qualify:/journey/xsh-qualify:ro" alpine:edge sh -c '
      apk add -q strace util-linux-misc git curl && adduser -D q &&
      su q -c "mkdir -p ~/.work/tmp && TMPDIR=~/.work/tmp SYNC_FD_XSH=/xsh/xsh SYNC_FD_XSH_ENTRY=/buildlib/src/buildlib/xsh/install.xsh \
        sh /journey/xsh-qualify /home/q/.work/tmp/qualify /src/usr.git REVISION"'
  ```

The journey compares homes by entry, mode, normalized link target and content
digest. Its normalizations: the home path is replaced by `~`; ownership record
lines are sorted (tasks finish in any order); the verified manifest is compared
as sorted entries, with the fingerprint of a symlink whose target lies in the
home marked home-dependent; directory modification times are ignored (each
`tools` run creates and removes its claims lease); `plan` and `doctor` output is
compared as sorted lines without elapsed-time suffixes, because Python's
buffered report and the doctor script interleave differently when redirected.
The XSH prepared-program cache and the runtime cache live in the scratch
directory, outside the homes.

### Safe uninstall provenance

The leaf installer declares changed objects before sync fingerprints them. `sync uninstall` preflights recorded files and directories against those fingerprints before removing registrations. Unknown legacy path-only records and modified recorded objects cause refusal. Reinstalling or upgrading through sync can establish fresh provenance.

The retired Intercom trees under `~/.local/share/agent-intercom` keep no ownership records. Migration and uninstall therefore remove a tree only when it carries a matching `.usr-companion.json` receipt or a `@dataforxyz/<name>` `package.json`; anything else stays in place and is reported, so a foreign directory is never deleted.

### MCP host-independent registration

`sync` does not register the bridge with OpenCode. Instead it removes an owned `pi-subagent-bridge` entry from the OpenCode configuration via `tools/sync/opencode-worker.py` (run by both `sh sync` and `sh sync uninstall`) and drops the ownership record; when the removal deletes an entry and sync runs inside an OpenCode session, the service restart is skipped because it would kill that session, and it prints the manual command instead. When the bridge switch is enabled, the generated `[mcp_servers.pi-subagent-bridge]` Codex entry invokes the `pi-subagent-bridge` CLI shim by name, so it contains no home or checkout paths and stays identical on every host; checkout moves and other-OS prefixes leave it unchanged. A stale or foreign registration with the same name is never adopted; entries sync does not own are preserved. Unrelated similarly shaped entries are not touched. The `agent-mail` registrations follow the same rule: the tracked Codex and OpenCode entries name the `agent-mail` shim without a home path, the Claude and Pi entries are written per home, and an `agent-mail` entry in another form is refused rather than overwritten.

## Link reconciliation implementation

The Python link manager comprises `links.py` (Git-aware discovery with `.sym-dir` directory ownership), `link_plan.py` (typed desired/observed state and an immutable global plan), and `link_apply.py` (no-overwrite filesystem operations and ownership recording). A single plan compares **all** sync layers at once, eliminating the old shell `SYM_PLANNED_PRUNES` handoff. The `links` DAG task re-plans and verifies convergence after applying changes.

Before mutation, the planner checks duplicate or overlapping destinations, foreign content, symlink-parent escapes, and ownership-based pruning. The applier checks live snapshots again, operates with directory file descriptors under the physical target root, and uses exclusive symlink creation. New links are fingerprinted into the ownership manifest; preexisting correct foreign links are never claimed. Recovery is per action, using the journal and destination identity described below; there is no transactional rollback of an entire home. Test with `python3 -I tools/sync/test_links.py` and `python3 -I tools/sync/test_integration.py` in scratch homes only.

### Interrupted link installation recovery

New link and replacement writes stage a uniquely identified symlink in the destination directory, persist a small inode-identified journal in the sync state directory, and create the destination via an exclusive hard link. Ownership records and their fingerprints are durably written before the staged inode and journal are retired. If interrupted after destination creation but before recording ownership, `sync plan` reports `RECOVER`, and `sync links` recovers only the same staged inode; a foreign replacement is never adopted. A crash before journaling leaves only an inert `.sync-link-<hex>` stage symlink, which the next `sync links` that writes into that directory removes; it cannot create an untracked destination. A journal entry killed before it was renamed into place is a hidden temporary file that recovery ignores and the next writer removes. Inspect journal or filesystem conflicts rather than deleting arbitrary pending files.

If interruption removes the stage but leaves its journal, recovery accepts only the destination with the exact recorded device, inode and link text. A foreign replacement with identical text is refused. Inspect any identity conflict instead of deleting unknown pending state.

### Ownership writer serialization

Every public `sync links`, `sync tools NAME`, and `sync uninstall` writer acquires a blocking POSIX advisory `flock` on the stable `dl-owned.lock` file before reading ownership records. A sync run holds the lease for its whole lifetime, so a second sync process still waits for the first to finish; threads inside one run share the single flock, so parallel tool tasks do not block each other. Leaf installers no longer append to the shared records file while running: each returns its ownership claims in memory, and Python merges those claims (and any superseded-record removals, such as a previous Node.js release) under the lease before fingerprinting them. The lease is deliberately never unlinked: deleting it while another process holds an open descriptor could split the lock into independent inodes. Plans and doctor remain read-only. Invoke the installer through the public `sync` entrypoint; bypassing it bypasses its ownership lease.

Both executors take the same lease, so any mix of Python and XSH runs serializes: a second run blocks until the first exits and then sees its result, and a holder killed with SIGKILL releases the lease with its process. A killed run's child processes keep running in their own process groups. The run that next takes the lease first removes what a killed writer left beside the ownership records: their temporaries (Python's `.dl-owned-*`, `.sync-owned-*` and `.sync-ownership-*`; XSH's `.<record>.<random>.tmp` and `.<record>.tmp.<pid>.<nanos>`), a dead XSH run's `dl-owned.<pid>.claims` lease, and unpublished link-journal entries. Launchers, `current` links and single-binary release tools are staged beside the path they replace as `.<name>.<random>` (eight characters from Python, six and `.tmp` from XSH), and the next install of that path removes stale stages of the same name; `ffmpeg` prunes abandoned `.ffmpeg.*` release stages. Other staging directories are not swept yet (USR-176). Two gaps remain. What a killed or failed install created stays unrecorded, so uninstall leaves it in place (USR-178): the directories it made, and a finished activation killed before its claims were published, which every later run sees as current and cannot tell from an install sync did not make. Scratch files in `TMPDIR` are left for the system to remove. `test_xsh_recovery.py`, `test_xsh_concurrency.py` and `test_xsh_rollback.py` check this contract with real processes, as described in [development.md](development.md).

### Kache ownership

A freshly installed kache binary under `CARGO_HOME/bin/kache` is now recorded as a managed `K` object with a content fingerprint. A pre-existing foreign kache is left in place and never adopted or uninstalled. The installer and ownership claim run under the shared sync writer lease; uninstall validates the live kache fingerprint before invoking the dedicated `setup-kache uninstall --purge` cleanup. An old path-only kache record remains untrusted until sync actually performs a verified install. The kache task is current only when `CARGO_HOME/bin/.kache-release` names a `release-<sha>` and lists sha256 digests that match the installed `kache` and `kache-engine`; otherwise sync reruns `setup-kache` for a kache it installed. A kache sync did not install is reported as unmanaged and left alone.
