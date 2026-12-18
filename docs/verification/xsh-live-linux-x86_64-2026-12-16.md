# Live XSH sync lifecycle on Linux x86_64 — 2026-12-16

## Scope and revision

- Repository: `joshuarli/usr`, branch `lane/usr183-x86-qemu` (USR-183 Linux x86_64 slice).
- Base and tested revision: `e6d128bb3ae749f3fe2a66e8b7af876a2212dbaa` (`Merge lane/roadmap-fx-cleanup: move FX phase history to verification archive`), which already contains the USR-218 gluon launcher inventory fix.
- Runner: `tools/sync/xsh-live` used verbatim; it has no host-architecture assumptions. The guest's `uname -m` selected `x86_64-unknown-linux-musl` and the matching pinned runtime asset. No runner or sync change was needed. Runner SHA-256: `662f10039ef387cfe9cefdf8653e7a97978b12267fe82b750fdc632527aa4b33`, identical to the checked-in file.
- Token environment: neither `GH_TOKEN` nor `GITHUB_TOKEN` was set in the host or guest environment. All downloads ran unauthenticated; no token value was written to OUT, logs, or this record.

## Environment

### Host and emulator

- Host: `Darwin sentry 27.2.0 Darwin Kernel Version 27.2.0: Wed Oct 14 23:47:58 PDT 2026; root:xnu-13432.41.4~25/RELEASE_ARM64_T6050 arm64`, macOS `27.2.1` (`26B131`), Apple M5 Max (`Mac17,7`).
- `qemu-system-x86_64 --version`: `QEMU emulator version 11.1.4`.
- `qemu-system-x86_64 -accel help`:

```text
Accelerators supported in QEMU binary:
tcg
```

The host reports `kern.hv_support=1`, but QEMU on this arm64 host supports only TCG for an x86_64 guest; HVF cannot run a cross-architecture guest. The guest therefore ran under QEMU system TCG, not Docker amd64 CPU emulation, with `-cpu max,+invtsc`. TCG printed a warning that `invtsc` is not supported and did not advertise it; `adx` was advertised, as verified from within the guest before sync ran.

Exact QEMU invocation:

```sh
qemu-system-x86_64 -M q35 -accel tcg,thread=multi -cpu max,+invtsc -m 12288 -smp 4 \
  -drive if=pflash,format=raw,readonly=on,file=/opt/homebrew/share/qemu/edk2-x86_64-code.fd \
  -drive if=pflash,format=raw,file=/Users/josh/usr/.work/tmp/usr183-x86/run2/vars.fd \
  -drive file=/Users/josh/usr/.work/tmp/usr183-x86/alpine-virt-3.25.1-x86_64.iso,if=virtio,media=cdrom,readonly=on \
  -drive file=/Users/josh/usr/.work/tmp/usr183-x86/run2/disk.raw,format=raw,if=virtio,cache=unsafe \
  -drive file=fat:ro:/Users/josh/usr/.work/tmp/usr183-x86/share,format=raw,if=virtio,readonly=on \
  -drive file=/Users/josh/usr/.work/tmp/usr183-x86/run2/out.raw,format=raw,if=virtio,cache=unsafe \
  -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:18080-:8080 \
  -display none \
  -serial unix:/Users/josh/usr/.work/tmp/usr183-x86/run2/serial.sock,server=on,wait=off \
  -monitor unix:/Users/josh/usr/.work/tmp/usr183-x86/run2/monitor.sock,server=on,wait=off \
  -pidfile /Users/josh/usr/.work/tmp/usr183-x86/run2/qemu.pid -daemonize \
  -D /Users/josh/usr/.work/tmp/usr183-x86/run2/qemu.log
```

### Guest image and CPU flags

- Image: Alpine `alpine-virt-3.25.1-x86_64.iso` from `https://dl-cdn.alpinelinux.org/alpine/v3.25/releases/x86_64/alpine-virt-3.25.1-x86_64.iso`, SHA-256 `898a1dbca84095f8d154feb34c190d2e7d0c158057bf4013b41b666212d57352` (the same digest as the published `.iso.sha256`, checked with `shasum -a 256 -c` before boot).
- Guest kernel: `Linux localhost 7.3.9-0-virt #1-Alpine SMP PREEMPT_DYNAMIC 2026-12-15 07:12:22 x86_64 Linux`.
- Guest `/etc/alpine-release`: `3.25.1`. Before running the runner, `/etc/apk/repositories` was switched from the ISO's local `/media/vda/apks` to `https://dl-cdn.alpinelinux.org/alpine/edge/main` and `.../edge/community` so package installs matched the edge package set.
- Guest `/etc/os-release`: `ID=alpine`, `VERSION_ID=3.25.1`.
- Guest CPU model: `QEMU TCG CPU version 2.5+`.
- ADX proof, captured inside the guest before any sync command:

```sh
grep -m1 '^flags' /proc/cpuinfo
grep -c adx /proc/cpuinfo
grep -m1 '^flags' /proc/cpuinfo | tr ' ' '\n' | grep -x adx
```

```text
flags		: fpu de pse tsc msr pae mce cx8 apic sep mtrr pge mca cmov pat pse36 clflush acpi mmx fxsr sse sse2 ss ht syscall nx mmxext pdpe1gb rdtscp lm 3dnowext 3dnow nopl xtopology cpuid pni pclmulqdq monitor ssse3 fma cx16 sse4_1 sse4_2 x2apic movbe popcnt aes xsave avx f16c rdrand hypervisor lahf_lm cmp_legacy svm cr8_legacy abm sse4a 3dnowprefetch vmmcall fsgsbase bmi1 avx2 smep bmi2 erms mpx rdseed adx smap clflushopt clwb sha_ni xsaveopt xgetbv1 xsaveerptr wbnoinvd arat npt vgif umip pku vaes la57 rdpid fsrm
4
adx
```

`adx` was present on all 4 vCPUs. The XSH runtime and its HTTPS downloads ran in this guest without the arm64 container's `Graviola requires CPU feature adx` failure.

### Guest preparation

The live ISO boots into a RAM root and has no persistent disk or `/etc/network/interfaces`; the runner expects a disposable Alpine host where `/etc/resolv.conf` is a regular file, `apk` works, OpenRC can satisfy Unbound's networking dependency, and `q` can reopen `/dev/stdout`/`/dev/stderr` for captured step outputs. Preparation before the runner (as root, fresh guest):

```sh
printf 'auto lo\niface lo inet loopback\n\nauto eth0\niface eth0 inet dhcp\n' > /etc/network/interfaces
rc-service networking start
apk update && apk add -q e2fsprogs
modprobe ext4 && mkfs.ext4 -q -F /dev/vdb && mount /dev/vdb /home
mkdir -p /media/share /out
mount -t vfat -o ro /dev/vdc1 /media/share
mkfs.vfat /dev/vdd
mount -t vfat -o uid=1000,gid=1000,fmask=0000,dmask=0000 /dev/vdd /out
```

- `/dev/vdb` is a 16 GiB ext4 `/home` for tools and the checkout; `/dev/vdd` is a 2 GiB vfat `/out`.
- On ext4, runner outputs created by root shell redirection are mode `0644` root-owned, so `q` cannot reopen `/dev/stdout` or `/dev/stderr`; the vfat `/out` mount with `uid=1000,gid=1000,fmask=0000,dmask=0000` makes root-created files `q`-writable without changing `q`'s umask or any sync behavior. `chown q:q /out` returned 1 on vfat and was ignored by the runner; `chmod -R a+rX /out` succeeded.
- `/media/share/xsh-live` and `/media/share/usr.bundle` (`git bundle create ... lane/usr183-x86-qemu`, SHA-256 `4f384f8846ec337a50971a2f371b2b80ac53b9a9f09558e34819252c73fd6a38`) were read-only vfat inputs.
- The guest runner command was:

```sh
XSH_LIVE_DISPOSABLE=yes sh /media/share/xsh-live \
  /out /media/share/usr.bundle e6d128bb3ae749f3fe2a66e8b7af876a2212dbaa \
  > /root/xsh-live.log 2>&1 &
```

The runner's top-level stdout/STEP log stayed on the guest RAM root and was not copied into OUT; the serial console became unresponsive during the long applied snapshot, so the runner's top-level exit status was not separately captured. The per-step `.rc` files and all OUT artifacts below are the recorded evidence. OUT was copied while the guest was idle with `cp -c run2/out.raw run2/outcopy.raw` and mounted read-only with `hdiutil attach -imagekey diskimage-class=CRawDiskImage -readonly -nobrowse -mountpoint ... outcopy.raw`.

## Runtime and buildlib

- Runtime triple: `x86_64-unknown-linux-musl`.
- Runtime lock row (`bootstrap/xsh-runtime.lock`): URL `https://github.com/laputa-systems/xsh/releases/download/release-a9b1734fa817c90c79a9cfc93c350408751c9e1e/xsh-release-a9b1734fa817c90c79a9cfc93c350408751c9e1e-x86_64-linux-musl`, size `31692504`, SHA-256 `81363e00226064c606fdf2102ee7f04b588f59b70668a6192ea6594cb75cabd0`, source revision `a9b1734fa817c90c79a9cfc93c350408751c9e1e`.
- Guest acquisition: the applied snapshot lists `~/.cache/usr-xsh/81363e00226064c606fdf2102ee7f04b588f59b70668a6192ea6594cb75cabd0` at mode `700`, size `31692504`, with content SHA-256 equal to the pinned digest, plus its stamp file.
- Buildlib revision: laputa-buildlib `0.13.0` wheel pinned in `bootstrap/xsh-library.lock`, SHA-256 `5114239a80ddd3fced624d21704659d2b7bb6e4ca3079cc5601c4fce92fd1c60`. The XSH module directory in the guest was `buildlib-4427ca9b098765dc7094acdf6c0ebd44aa967e9d962fb7651890fae79b29cc79`, equal to SHA-256 of `bootstrap/xsh-library.lock`; its eight modules (`buildlib.xsh`, `check_config.xsh`, `check_graph.xsh`, `install.xsh`, `lifecycle.xsh`, `readiness.xsh`, `tool_cache.xsh`, `tool_install.xsh`) matched the lock. No `~/.cache/laputa-buildlib` directory appeared.

## Declared default tool set (`sh sync list`, rc 0)

43 tools; x86_64 musl adds `player` compared with the 42-tool arm64 list:

```text
fd rg jaq usr-hook ast-grep bun codex claude devin opencode pi agy muse fastermod tm ish stuff e fz srv git python3 uv cf agent-browser rage vault ffmpeg nodejs pnpm syncthing shuck img gluon lz ctrs zig zzz cargo-mutants cargo-llvm-cov gh mold player
```

## Lifecycle commands and exit codes

All steps ran as `q` in `/home/q/usr` through the runner's `env -i`/`su q` environment; `list`, `plan`, `doctor`, `bridge`, `launchers`, smokes, and `uninstall` are recorded as `list.rc`, `plan-1.rc`, etc. in OUT.

| Step | Command | rc | Decisive output |
| --- | --- | --- | --- |
| `list` | `sh sync list` | 0 | 43 declared tools above |
| `plan-1` | `sh sync plan --json` | 0 | `counts: apply=50 check=1 conflict=0 current=1 login=0 warn=0` (`52` tasks) |
| `apply-1` | traced `sh sync apply --json` | **1** | `applied=50 blocked=0 current=1 failed=1 login=0 tolerated=0`; only failed task `tool:player` |
| `apply-2` | traced `sh sync apply --json` | **1** | `applied=4 blocked=0 current=48 failed=1 login=6 tolerated=0`; `tool:player` still failed |
| `apply-3` | traced `sh sync apply --json` | **1** | `applied=4 blocked=0 current=48 failed=1 login=6 tolerated=0`; `tool:player` still failed |
| `plan-2` | `sh sync plan --json` | 0 | `apply=1 check=44 conflict=0 current=8 login=6 warn=0` |
| `doctor --json` | `sh sync doctor --json` | **1** | `doctor: 1 issue(s)`; counts `apply=1 check=44 conflict=0 current=8 login=6 warn=0` |
| `doctor` text | `sh sync doctor` | **1** | `apply tool:player missing player`; `default tools: missing: player (~/.local/bin/player)`; `problem: 1 default tool launchers are missing`; `doctor: 1 issue(s)` |
| `bridge --json` | `sh sync bridge --json` | 0 | `applied=1 blocked=0 current=8 failed=0 login=0 tolerated=0` |
| `plan-3` | `sh sync plan --json` | 0 | same counts as `plan-2`: `apply=1 check=44 conflict=0 current=8 login=6 warn=0` |
| `launchers` | `sh sync launchers $(cat list.out)` | 0 | 43 tool lines, 47 launcher names; `gluon meson ninja gluon-build`; `player player` |
| launcher smokes | `timeout 15 "$name" --version` | mixed | 47 rows: 38 rc 0, 9 nonzero (table below) |
| `uninstall` | `sh sync uninstall` | 0 | daemon stopped, bridges unregistered, kache removed; ownership record absent afterwards |
| Python-free scan | runner `apply.programs` / `apply.python` | n/a | 203 programs traced; only Python-like path is managed `tool:python3` payload `.../cpython/cd45df.../bin/python3.15`; no `buildlib-run`; no `~/.cache/laputa-buildlib` |

Runner apply retry loop stopped at attempt 3 with `apply-1.rc=1`, `apply-2.rc=1`, `apply-3.rc=1` (first rc 1). No attempt succeeded because the same `tool:player` failure repeated.

### Doctor finding

`sh sync doctor` exits 1 with one issue: `tool:player` is `apply` / `missing player` and `~/.local/bin/player` is missing. All other doctor sections passed: links match, recorded paths exist with `0 drifted, 0 unverified`, default tools has only player missing, Claude/Codex/Pi/OpenCode/agent-mail configuration ok, capabilities ok, Unbound parses.

The USR-218 gluon finding is fixed on this revision: `tool:gluon` reports `gluon f2d7afea4eb9 is current` in `plan`/`doctor` state `check`, `sh sync launchers` prints `gluon meson ninja gluon-build`, and all three gluon launchers smoke rc 0 (`meson 1.12.1`, `ninja 1.13.2`, `gluon-build 1.12.1`). The remaining rc 1 is not a gluon issue.

`doctor` also reports `login=6` account tasks (`auth:agy`, `auth:claude`, `auth:codex`, `auth:devin`, `auth:muse`, `auth:opencode` all `not signed in`; `auth:pi` `signed in`); those are expected unauthenticated login states, not additional doctor issues. The doctor process rc is 1 only for the single itemized player issue.

### `tool:player` failure

`apply-1.out` records the only failed task:

```text
RuntimeError: install player skipped: the release does not run: Error loading shared library librust_fontconfig.so.5.0.2: No such file or directory (needed by /home/q/.local/share/player/releases/.tmplXOqqZ/bin/player)
```

`player` is a default tool only on Linux `x86_64` musl (`tools/sync/sync_inventory.xsh` adds `player` when `platform == "linux"`, `arch == "x86_64"`, and `musl`), which is why the arm64 lifecycle did not exercise it. The player release archive `player-x86_64-linux-musl` staged a binary whose smoke failed because `librust_fontconfig.so.5.0.2` is not present in its library path/guest (the runner installs `host/alpine/packages.txt`, not `packages-desktop.txt`, which contains `fontconfig`; the release also did not supply the library). The task was skipped/failed and the launcher was not installed. No sync code was changed in this slice; this is a finding for the x86_64 release/install path.

### Launcher smoke results

47 launcher rows, 38 rc 0:

```text
fd(10.5.0) rg(15.2.0) jaq(3.2.0) usr-hook(0.1.0) ast-grep(0.51.3) bun(1.4.6)
codex-cli(0.178.0) claude(2.1.351) devin(3000.17.20) opencode(v2.5.1) pi(1.10.0)
agy(1.5.32) muse(Muse Code 1.5.0) fastermod(0.0.1) tm(0.0.0) ish(0.0.0) e(0.1.13)
fz(0.1.0) srv(0.5.1) git(2.56.0) python3(3.15.1) uv(0.13.16) cf(1.1.0)
agent-browser(0.45.1) rage(0.12.1) nodejs(node v26.14.0, npm 11.21.3) pnpm(12.29.0)
syncthing(v2.1.7-fork-ec65eef529fd) shuck(shellcheck compatibility) img(0.14.0)
gluon(meson 1.12.1, ninja 1.13.2, gluon-build 1.12.1) lz(0.1.3) ctrs(build 4a262b9)
gh(release-000c2fdf...) mold(3.0.0)
```

Nonzero smoke rows:

| Tool / launcher | rc | Output |
| --- | --- | --- |
| `stuff` / `stuff` | 2 | `stuff: usage: unknown command '--version'` — CLI syntax |
| `vault` / `vault` | 1 | `vault: expected '--' before command` — CLI syntax |
| `ffmpeg` / `ffmpeg` | 8 | `ffmpeg version 9.0.2 ...` (rejects `--version`) — CLI syntax |
| `ffmpeg` / `ffprobe` | 1 | `ffprobe version 9.0.2 ...` — CLI syntax |
| `zig` / `zig` | 1 | `info: Usage: zig [command] [options]` — CLI syntax |
| `zzz` / `zzz` | 1 | `bad arg` — CLI syntax |
| `cargo-mutants` / `cargo-mutants` | 1 | `error: unexpected argument '--version' found` — CLI syntax |
| `cargo-llvm-cov` / `cargo-llvm-cov` | 1 | `error: expected subcommand 'llvm-cov', found argument '--version'` — CLI syntax |
| `player` / `player` | 127 | `timeout: can't execute '/home/q/.local/bin/player': No such file or directory` — missing launcher from the failed install |

The smoke of `muse` created `~/.local/bin/.muse-update-checked-at` after the applied snapshot. The failed rows are recorded as observed; `player` is the only absent launcher (46 of 47 launcher names present).

## Snapshot summaries

Snapshots exclude the checkout `~/usr` and record entry kind, owner, mode, size and SHA-256 for the home; the ownership record; sorted `apk world` and installed packages; `/etc/unbound/unbound.conf`, `/etc/resolv.conf`, `/etc/runlevels/default/unbound`, `/etc/passwd`, `/etc/group`; and `rc-service unbound status`.

| State | Home entries | Ownership record | apk world | Unbound |
| --- | --- | --- | --- | --- |
| Before | 20 (4 D, 2 F, 14 L) | absent | 31 | service does not exist, rc 1 |
| Applied | 44958 (5354 D, 39267 F, 337 L) | 401 lines: 21 D, 68 E, 310 F, 1 K, 1 S | 34 (+`ca-certificates`, `unbound`, `unbound-openrc`) | started, rc 0 |
| Uninstalled | 6048 (1514 D, 4502 F, 32 L) | absent | 34 (unchanged from applied) | started, rc 0 |

Home shape diffs:

- Before -> applied: all 20 baseline entries remain (19 unchanged, `.rustup/settings.toml` 48 -> 115 bytes), 44938 new entries. `/etc/unbound/unbound.conf` SHA-256 `71c4a185...`, `/etc/resolv.conf` `7f8399ee...`, Unbound runlevel symlink present; `/etc/passwd` and `/etc/group` changed as accounts were added.
- Applied -> uninstalled: 38918 applied entries removed, 6040 entries unchanged, 8 new entries: two `~/.cache/kache/probes/*.json` files, five `~/.codex/tmp/arg0-linux/codex-arg0MQc9Jn/...` files, and `~/.local/bin/.muse-update-checked-at`. `/etc` and Unbound snapshots are identical applied vs uninstalled; `apk world` and `apk installed` are identical applied vs uninstalled.
- Before -> uninstalled: all 20 baseline entries remain (19 unchanged, `.rustup/settings.toml` modified), 6028 entries remain that were absent before. All recorded F/D/K/S paths were removed (`310 F, 21 D, 1 K, 1 S` remaining: 0). Of 68 recorded E directories, 13 remain because they are nonempty: `.claude`, `.codex`, `.config`, `.config/opencode`, `.gemini`, `.gemini/config`, `.local/bin`, `.local/lib`, `.local/share`, `.local/share/ffmpeg`, `.local/share/ffmpeg/releases`, `.pi`, `.pi/agent`. The last three differ from the arm64 record's ten because of the unrecorded ffmpeg residue below.

## Uninstall residue compared with the arm64 record

### USR-219 overlap (not fixed here)

The arm64 record's unrecorded sync-created residue is present again on x86_64 and is the subject of USR-219, in flight on another lane; this slice did not touch `sync_inventory`, `app_tools`, or uninstall files and does not claim any of it fixed:

- `~/.local/bin/muse-bin-1.5.0-R11039.1` (498849176 bytes on x86_64; arm64 was 447008936), `~/.local/bin/.muse-release-info.json` (256 bytes), `~/.local/bin/.muse-version` (15 bytes), plus `~/.local/bin/.muse-update-checked-at` (11 bytes) created by the launcher smoke.
- Empty parent directories `~/.local/share/buildlib`, `~/.local/share/buildlib/cache`, and its ten empty tool subdirectories (`ast-grep`, `bun`, `cpython`, `fd`, `git`, `gluon`, `jaq`, `mold`, `rg`, `usr-hook`): 12 entries total.
- `~/.local/lib/kache`; zero-byte `~/.local/state/sync/dl-owned.lock`; zero-byte `~/.local/share/pi-runtime.install.lock`. None of these paths was recorded in the ownership record.
- Tool/runtime state remains under the home: `~/.cache/kache` (42 entries), `~/.cache/usr-xsh` (12 entries: acquired runtime plus buildlib modules), `~/.cache/xsh/prepared` (7), `~/.cache/opencode` (2), `~/.cache/claude` (2); `~/.rustup` grew from 2 baseline entries to 4984, `~/.npm` has 587 entries, `~/.gemini` has 118 entries; `~/.local/share/opencode`, `~/.local/state/opencode`, `~/.config/opencode/service.json`, `~/.local/share/claude`, `~/.local/state/claude`, `~/.claude`, `~/.claude.json`, `~/.codex` tmp entries, and `~/.pi` entries remain.
- Host state remains after uninstall: the three added apk-world packages, `/etc/unbound/unbound.conf`, `/etc/resolv.conf`, `/etc/runlevels/default/unbound`, passwd/group changes, and the running Unbound service; `etc` and `unbound` snapshots are identical applied vs uninstalled.

### x86_64-specific uninstall residue: unrecorded second FFmpeg runtime

In addition to the USR-219 overlap, x86_64 retains an unrecorded FFmpeg runtime created during the failed `tool:player` install:

- `~/.local/share/ffmpeg/releases/release-941c35359d442b01d14ef386ce9b381ac234bd52-x86_64-unknown-linux-musl-runtime` plus its two parent directories `~/.local/share/ffmpeg` and `~/.local/share/ffmpeg/releases`: **213 snapshot entries** in the uninstalled home (22 D, 177 F, 14 L; 211 entries are under the `release-941c...` directory and 2 are the parents).
- The ownership record listed the `tool:ffmpeg` runtime `release-8a1c188ac09b1bdd662386321f25a9f6120229a9-x86_64-unknown-linux-musl-runtime` (214 applied entries, recorded as a directory `D` claim) and uninstall removed it completely (`release-8a1c` remaining: 0). It did not record any `release-941c` path (`grep 941c applied/ownership`: 0). The failed player install had downloaded the second runtime (`ensure_ffmpeg_runtime` for player) before the player smoke failed, and no ownership merge recorded it, so uninstall left all 211 entries plus the two nonempty parents.
- This residue is absent from the arm64 record because arm64 did not have the x86_64-only `player` default tool. It should be covered by USR-219's claim/residue handling or the player fix.

## Verdicts

| Lifecycle step / check | Verdict |
| --- | --- |
| Runner reused verbatim; no arch parameterization needed | Pass (`x86_64-unknown-linux-musl` runtime lock resolved in guest) |
| QEMU system TCG guest exposes `adx` on all vCPUs before sync | Pass (`-cpu max`, 4/4 CPUs; guest flags verified) |
| Runtime/buildlib acquisition and HTTPS downloads in guest | Pass (digests match locks; no Graviola ADX error) |
| `sh sync list` full default set | Pass (43 tools, including x86_64 `player`) |
| `plan-1` | Pass (52 tasks: apply=50, check=1, current=1) |
| `apply-1` full default set | **Fail** (rc 1: 50 applied, 1 current, 1 failed `tool:player`; attempts 2 and 3 also rc 1) |
| `plan-2` converged | **Fail** (1 `apply` task remains: `tool:player`) |
| `sh sync doctor` | **Fail** (rc 1: only issue is missing `~/.local/bin/player`; gluon now passes) |
| `sh sync bridge` | Pass (rc 0; applied=1, current=8) |
| `plan-3` stable | Pass for convergence of applied tasks (same counts as `plan-2`; player still `apply`) |
| Declared launchers presence | **Fail** (`player` absent; 46 of 47 launcher names present; gluon's 3 present) |
| Launcher `--version` smokes | Partial (38/47 rc 0; 8 CLI-syntax nonzero; 1 missing `player`) |
| `sh sync uninstall` | **Findings** (rc 0; all recorded F/D/K/S removed and ownership record absent, but USR-219 residue remains and x86_64 additionally leaves the 213-entry unrecorded `release-941c...` FFmpeg runtime) |
| Python-free bootstrap | Pass for sync bootstrap; raw check reports `no` only because managed `tool:python3` payload is the sole Python-like executable |
| Linux x86_64 lifecycle qualification | **Not qualified / Fail** (blocked by the x86_64-only `tool:player` missing `librust_fontconfig.so.5.0.2`, which causes apply/doctor rc 1, and by uninstall residue: USR-219 overlap plus the unrecorded player FFmpeg runtime) |

Overall: the QEMU-system x86_64 guest with `adx` satisfies the environment requirement that Docker amd64 emulation could not, and 42 of 43 default tools plus host provisioning, bridges, and uninstall completed. Qualification is not clean: `tool:player` fails to install its x86_64-musl release (`librust_fontconfig.so.5.0.2` missing), so `apply` is rc 1 on all three attempts and `doctor` is rc 1 with the `player` launcher missing; the USR-218 gluon fix is verified passing. Uninstall still leaves the arm64 USR-219 residue and, on x86_64 only, an unrecorded 213-entry FFmpeg runtime from the failed player attempt. No check was weakened and no sync code was changed.

## Requalification 2026-12-18

USR-223 and the USR-183 x86_64 slice: this run supersedes the failed x86_64 verdict above; the 2026-12-16 record remains as history.

- Repository revision: `joshuarli/usr` `11a2e9995b7ec552c907907c3c3338e2a8f4694c`, containing the player pin `v0.43.5` (`c9fbf5f7`) and self-contained installer (`a1e1c76d`). The pinned play release `v0.43.5` assets matched `SHA256SUMS`; the Linux tarball contains `bin/player` and `lib/librust_fontconfig.so.5.0.2`.
- Guest: same `alpine-virt-3.25.1-x86_64.iso`, QEMU 11.1.4 TCG with `-cpu max,+invtsc -m 12288 -smp 4`, read-only vfat share and output disk. The guest installed `host/alpine/packages-desktop.txt` in addition to the runner's `host/alpine/packages.txt` because the full default tool set includes `player`, and the host guide assigns that set and the required Fontconfig/HarfBuzz/FreeType/Wayland/Vulkan runtime packages to the desktop profile. `xsh-live` itself ran unchanged as root and `q` and recorded every step.
- Runner and all sync commands completed with `rc=0`: `xsh-live.rc=0`, `list`, `plan-1`, `apply-1`, `plan-2`, `doctor`, `doctor-text`, `bridge`, `plan-3`, `launchers`, and `uninstall` all 0. `apply-attempts attempts=1 first_rc=0`.
- Counts: `apply-1` `applied=52 blocked=0 current=1 failed=0 login=0 tolerated=0`; `plan-2` and `plan-3` `apply=0 check=46 conflict=0 current=9 login=6 warn=0`; `doctor --json` `rc=0` with the same counts (ordinary unauthenticated login states only); `bridge` `applied=1 blocked=0 current=8 failed=0 login=0 tolerated=0`.
- `tool:player` was `applied` and then `check` in plan/doctor, with launcher `~/.local/bin/player -> ~/.local/share/player/current/bin/player`; the release tree is `releases/v0.43.5-67dbe08d08e0` with `bin/player`, bundled `lib/` including `librust_fontconfig.so.5.0.2`, `licenses/`, and `README`. Player smoke returned `rc=0` with `player mpv-compatible 0.43.5`. No player `ffmpeg-build` pin or player-named ffmpeg runtime was created.
- Smoke summary over 48 launchers: 40 `rc=0`, 8 non-player CLI-syntax nonzero results (`stuff`, `vault`, `ffmpeg`, `ffprobe`, `zig`, `zzz`, `cargo-mutants`, `cargo-llvm-cov`); there were no player failures.
- `sh sync uninstall` returned `rc=0`. Applied home had 44,817 entries; uninstalled had 5,835; 38,990 applied-only entries were removed, 5,827 were unchanged, and 8 new entries were `~/.cache/kache/probes/*.json`, `~/.codex/tmp/arg0-linux/codex-arg0*` and `~/.local/bin/.muse-update-checked-at`. All 42 applied player paths were removed and 0 player paths remained (`~/.local/bin/player`, `~/.local/share/player`, and every release file); the ownership record is `absent`. Remaining non-player tool/config state matches the prior native-arm64 and x86_64 findings recorded above; no unrecorded failed-player FFmpeg runtime exists.
- Failed-install rollback: the new XSH cases cover failed vendored upgrades leaving the prior home unchanged and leaving no new release directory; the existing failed-upgrade fixture also verifies the prior FFmpeg runtime absence and pin restoration. The fresh successful apply installed no external player runtime, so there is no failed-install runtime residue to claim.
- Python-free scan: `xsh-live` reports raw `no` only for the managed `tool:python3` payload path (`buildlib/cache/cpython/.../bin/python3.15`); no `buildlib-run` or `.cache/laputa-buildlib` bootstrap occurred.

Verdict: the Linux x86-64 musl full default-set lifecycle is qualified on this revision — host provisioning plus `apply`, `doctor`, `bridge`, player smoke and `uninstall` pass on a fresh Alpine desktop guest. Qualification remains scoped to the guest's declared desktop runtime packages; macOS arm64 remains hardware-blocked (USR-183).
