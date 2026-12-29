# home

Post-install provisioner for a stock Alpine Linux edge install with
`linux-stable`. It installs a headless server base and, layered on top, a
Wayland desktop with LLVM/clang 23 or newer. It is not an
installer, image, or distribution.
It lives at `host/alpine/` in the [usr](https://github.com/joshuarli/usr) checkout; clone that one repository to get it.
The x86_64 targets are a Dell XPS 13 9343 and a ThinkPad X200. The latter
uses the [portable desktop](#a-cpu-older-than-x86-64-v3). Aarch64 is supported for VM testing.

## 1. Install Alpine

Alpine publishes no edge ISO. Boot the official Alpine 3.24 `standard` ISO.
`setup.sh` detects the live ISO (tmpfs root) and installs edge with the
`linux-stable` kernel on an XFS root with reflinks. Before the first change it
asks once for the disk and confirmation, `USER_NAME` (default `josh`; passed to
`setup-alpine` as `USEROPTS` when no answer file is given), `INSTALL_MODE`
(`server` or `desktop`, with `control-plane` only when set) and the optional
steps below. An answer already set is not asked; without a terminal the
defaults hold and nothing blocks. The live system starts without networking, so
bring it up before fetching the script (`-a` picks DHCP on the wired interface;
leave it out to choose, for example for Wi-Fi):

```sh
setup-interfaces -a -r
wget -O - https://17166969.xyz/setup.sh | INSTALL_DISK=/dev/nvme0n1 sh
```

`INSTALL_DISK` may be omitted on a terminal, which prompts for the disk. After
`setup-alpine` finishes, `setup.sh` mounts the new root with its `/boot` and
EFI partitions, clones the `usr` checkout into the user's home at the recorded
revision (`USR_URL` overrides the clone source for tests), writes the
continuation state and service into the new system, unmounts and restarts.
The installed system then runs the service on the console, which carries on
through provisioning by itself: one `setup.sh` invocation installs and
provisions the machine. A failure while placing the checkout leaves a bootable
installed system and says how to continue by hand.

If the installed system reports HTTP 403 for Codex release metadata and
GitHub's anonymous API quota is exhausted, wait for the quota to reset.
When setup says it will retry at the next start, reboot the installed disk.
Do not repeat the disk installation. A fresh install needs release metadata
to verify the download. Later offline sync keeps a working, recognized Codex.

The same install by hand:

```sh
edge=https://dl-cdn.alpinelinux.org/alpine/edge
ROOTFS=xfs MKFS_OPTS_ROOT="-m reflink=1" \
  APKREPOSOPTS="$edge/main $edge/community" DISKOPTS="-m sys -k stable" setup-alpine
```

The root filesystem must be XFS with reflinks. Git worktrees share
unchanged files with copy-on-write clones, and ext4 cannot share file
extents. Preflight requires an `xfs` root and probes the home directory's
filesystem with `FICLONE`, refusing before any package or repository change
when either fails. `setup.sh` can [convert a fresh ext4 install](#convert-a-fresh-ext4-install);
any other install has to be reinstalled.

Choose:

- a disk for the `sys` install (diskless and data modes are rejected),
- networking, which this project never touches,
- an admin user with a password (`setup-user -a`), which configures password-required doas for `wheel`. Provisioning grants passwordless doas only to the configured user.
- no getty on `tty0` in `/etc/inittab` for a desktop install (installs booted
  with a VT `console=`, such as the virt ISO, add one, and it splits tty1
  keystrokes with the login).

If Alpine is already installed from a stable release, `setup.sh` converts it
to edge, upgrades the packages, replaces `linux-lts` with `linux-stable`, then
restarts and carries on by itself; it no longer stops for a second command.
`/etc/apk/repositories` changes last, so the next run repeats an upgrade that
stopped halfway. It also repeats one that an earlier version left with the edge
repositories: a host still on a patch release such as 3.24.2, or one with
`linux-lts` that was never provisioned.
When running `install.sh` by hand, make the same change first: replace both
repository lines in `/etc/apk/repositories` with `edge/main` and
`edge/community`, run `doas apk update` and `doas apk upgrade --available`,
and use `linux-stable` instead of `linux-lts` (`doas apk add linux-stable &&
doas apk del linux-lts`). Reboot with `doas reboot` before running
`install.sh`. The switch to edge is one-way, and packages follow the rolling
branch.

### Convert a fresh ext4 install

For a machine that came with Alpine on ext4, such as a cloud image that
`setup-alpine` made. Prefer the live ISO where you can boot one, and use this
only while the machine holds nothing you cannot lose. Name the root device to
allow it; on a terminal, `setup.sh` asks for the name instead:

```sh
wget -O - https://17166969.xyz/setup.sh | INSTALL_MODE=control-plane CONVERT_ROOT=/dev/vda3 sh
```

That one run prepares the conversion, restarts into the recovery environment
that converts the root, restarts again into the XFS system, and continues
provisioning by itself. The conversion restart needs no network and shows its
progress on the console. A failed conversion puts the ext4 root and boot files
back, reports the reason on the next start and removes the continuation
service; fix the cause and run `setup.sh` again by hand.

It accepts the layout that `setup-alpine` makes on one disk, on x86_64 and
aarch64: an ext4 root, one active swap partition, and an EFI system partition
at `/boot/efi` or, with a BIOS, an ext4 `/boot`. Anything else is refused before
the first change: LVM, encryption, RAID, other mounted partitions, root mount
options that are not the installer's, a swap partition too small for the copy, or a
root partition too small for XFS. The partitions and their UUIDs stay the same.

How it survives an interruption:

1. `xfs-root.sh stage` turns the swap partition into a recovery filesystem with a
   boot environment on it, keeps the boot files there, records the continuation
   state and service on the root, and as its last step makes the machine start
   that environment, then restarts.
2. The environment copies the root to the recovery filesystem with owners, modes,
   hard links, ACLs, extended attributes and capabilities, compares the copy with
   the root, and records the copy's SHA-256. Only then does it format the root as XFS,
   restore the files, compare them again, and rebuild the initramfs and boot menu.
3. Its last step puts back boot files that start the new root. Until then every start of
   the machine comes back to the environment, which starts over from the root if it is
   still whole and from the copy if it is not.

If a step fails, the environment puts the ext4 root and the boot files back and
starts the old system; the continuation service reports the reason and removes
itself. Its boot menu has the same as a second entry on UEFI machines, for three
seconds. If neither filesystem can be put in place, it keeps the copy and opens
a shell on the console, so have console access before converting a remote
machine. The copy is on the same disk: it protects against a power cut or a
failed step, not against a disk that dies.

The recovery copy stays until the continuation or a `setup.sh` run finds the
system running from XFS, and the machine has no swap until then.

A recovery filesystem on another disk than the root is never touched: setup
stops and asks for that disk to be detached, because it can hold the only copy of
another machine whose conversion did not finish.

`sh tests/xfs-root-vm.sh` converts real installs in QEMU: with the power cut in each
phase, with a step that fails, and then provisions the result. It needs the network
and a clean checkout. `VM_ARCH=x86_64` and `VM_FIRMWARE=bios` select the other
machines. `sh tests/continue-vm.sh` qualifies the single-invocation flow from the
ISO and from a stable ext4 install, with kexec denied and permitted, a power cut
and a skipped step. Those journeys qualify aarch64 UEFI under QEMU HVF natively and
x86_64 UEFI or BIOS by `VM_ARCH` and `VM_FIRMWARE`; physical hardware has not been
qualified.

## 2. Provision

```sh
wget -O - https://17166969.xyz/setup.sh | sh
```

`setup.sh` detects Alpine and refuses anywhere else; on a live ISO it installs
instead of provisioning (above). On an installed system it asks once for
`USER_NAME`, `INSTALL_MODE` and the optional steps before changing anything,
requires an XFS root, or prepares the conversion you asked for. On a stable
release it upgrades the system to edge and replaces `linux-lts` with
`linux-stable` where needed. Boot preparation checks the staged edge
repositories before applying the boot options. Setup then switches the
repositories, records the boundary and restarts. Provisioning continues
without another command. It installs `git`
if missing, clones this repository over HTTPS to `~/usr` (or updates and reuses
that checkout), and runs `install.sh` as root through `doas` or `sudo`. Run as
root, it uses `~/usr` in the home of `USER_NAME` (default `josh`), which must
already exist, and runs git as that user.

The automatic restarts (after a live ISO install, an ext4 to XFS conversion, a
stable to edge upgrade, and provisioning that changed the kernel options) record `/var/lib/usr-setup/state.json`
in a root-owned 0700 directory. It holds the user, mode, skipped steps, checkout
path, revision, phase and start count, never a credential: when `TS_AUTHKEY` or
`GH_TOKEN` was given, the run says once that it cannot survive the restart and
that the device login appears on the console instead. The one-shot OpenRC
service `/etc/init.d/usr-setup`, enabled in `default` after `net` and `sshd`,
runs `continue.sh resume` in the foreground on `/dev/console` with a controlling
terminal before the login prompts start. Resume increments the start count,
checks the checkout is at the recorded revision without pulling, runs
`setup.sh` as root with the recorded answers and the continuing marker, and
removes the state, services and any temporary kexec-tools package on success.
A failed start is left for the next boot, at most three starts per phase, after
which the service is disabled and the state is kept with instructions to
continue by hand; the same boundary twice in a row is an error, not a loop.
A BIOS that tries the installer USB stick before the disk starts the installer
again after the first restart: put the disk first, or pull the stick out once
the console says `machine is ready to restart`. UEFI is not affected, because
the installer puts its own boot entry first.

A restart tries kexec first only when `kernel.kexec_load_disabled` is 0, the
kernel supports kexec and `SETUP_KEXEC` is not `no`; kexec-tools is installed
under the virtual package `.usr-setup`, which finish removes. The target is the
default entry of the installed boot menu, with its kernel, every initrd
including microcode images concatenated in order, and its exact options, never
`/proc/cmdline`. After a successful `kexec -l`, a temporary service in the
shutdown runlevel, ordered after every other service, runs `kexec -e` only
while its `/run` marker exists; if it returns, the ordinary reboot continues.
Alpine's stock kernel disables kexec by default (`kexec_load_disabled=1`);
starting a kernel with the boot option `kexec_load_disabled=0` permits it for
that boot. Provisioning never changes a sysctl, a persistent kernel option or a
bootloader configuration, and a machine that never ran this is unchanged. For
the conversion the target is the recovery environment that `xfs-stage` builds,
loaded before the recovery filesystem is unmounted.

The short URL is a Cloudflare redirect rule on the `17166969.xyz` zone: a 302
from `/setup.sh` to
`https://raw.githubusercontent.com/joshuarli/usr/main/host/setup.sh`. A push to
`main` therefore publishes the script, after GitHub's cache of a few minutes. It
runs no Worker, so the account's daily Worker request limit does not affect it.

`install.sh` first asks for the install type:

- `server` installs the headless base: `packages.txt` (and
  `packages-x86_64.txt` on x86_64) with the clang toolchain, Docker, Tailscale,
  the dotfile links, and the minimal server tool profile in
  `tools-server.txt`. It installs no Wayland, graphics, or seatd packages.
- `desktop` adds `packages-desktop.txt`, udev, seatd and a tty1 session to
  the server base. Portable x86_64 uses Tinyland, foot and Alpine Chromium.
  Modern x86_64 uses Tinyland with foot as the default session, plus
  ghostty-custom and Helium; dwl stays installed for explicit recovery
  (`HOME_DESKTOP=dwl`). The CPU also determines
  which desktop tools `sync tools` installs.
- `control-plane` is for a small host that only coordinates others:
  `packages-control-plane.txt` (OpenSSH, tmux, Tailscale, Git, curl and chrony),
  the dotfile links and the same performance settings. It has nothing to compile
  with or run containers with, and no tools. The prompt does not offer it; set
  `INSTALL_MODE=control-plane`. The user may do without a password here, but must
  have `*` and not `!` in its place, because `sshd` refuses even the keys of a
  locked account. When `tools/sync/hosts.json` declares `memory_reserved` for the host, it also gets the
  budget tree below and, once `LAUNCHER_FILE` has named its file, the pinned launcher
  ([delivery](../../docs/host-admission.md#the-launcher)).

Each mode offers optional steps as `NAME: what it does [Y/n]`, default yes:
`tailscale` (service and registration), `github` (the `~/.ssh/github` key,
`gh` login and key upload), `containers` (the ctrs engine, service, group and
`docker` launcher) and `tools` (the sync tool set). Only steps the mode has are
asked: `control-plane` asks only `tailscale`. Set `SETUP_SKIP="tailscale
github"` to answer without asking, or `SETUP_SKIP=""` to decline nothing; an
unknown name is refused before any change; without a terminal the recorded
answer or yes holds. The provisioner records the answer in `/etc/home/skip`
next to `install-mode`; a rerun uses it as the default, `install.sh` by hand
asks or takes `SETUP_SKIP` the same way, and `verify.sh` and `plan` honour it:
a skipped step has no tasks, no check and no complaint, the final report names
the skipped steps and how to add them later, and skipping removes nothing
already installed. Skipping `containers` removes only the ctrs task; `github`
removes only `github-key` and the `setup.sh` key upload; `tailscale` removes
only the task and its checks while `kernel-modules` still loads `tun`;
`tools` removes `tools` and the desktop `bridge` task, while `login-hook` still
installs from `dotfiles` and the tool-derived checks disappear.

The server profile installs `fd`, `rg`, `jaq`, `fastermod`, `tm`, `ish`,
`stuff`, `e`, `fz`, `fx`, `fs`, `srv`, `git`, `python3`, `uv`, `gh`, `zzz`,
`shuck`, and `vault`. The heavy
agent, media, sync, and build extras (`codex`, `claude`, `opencode`, `pi`,
`agent-browser`, `cf`, `ffmpeg`, `nodejs`, `pnpm`, `syncthing`, `player`, `mold`)
are opt-in on a server with `sh sync tools TOOL...`. The full set is installed by default
in desktop mode. Neither profile installs `agy`, because Google publishes no musl build. `sync tools`, `sync`, and `doctor` follow the profile recorded in
`/etc/home/install-mode`.

Answer the prompt, or skip it with `INSTALL_MODE=server` or
`INSTALL_MODE=desktop`, for example:

```sh
wget -O - https://17166969.xyz/setup.sh | INSTALL_MODE=server sh
```

For an unattended server install, answer the optional steps with `SETUP_SKIP`
and pass a Tailscale auth key and a GitHub token with the `admin:public_key`
scope. A root run passes `GH_TOKEN` to the setup user's GitHub steps on stdin,
not in argv or the environment of `su`. A credential cannot survive the
automatic restarts; the console requests the device login after them:

```sh
wget -O - https://17166969.xyz/setup.sh | \
  INSTALL_MODE=server \
  USER_NAME=josh \
  SETUP_SKIP="" \
  TS_AUTHKEY=tskey-auth-... \
  GH_TOKEN=github_pat_... \
  sh
```

Without the bootstrap, do it by hand instead. If the system needed edge
conversion, reboot before running these commands:

```sh
doas apk add git && git clone https://github.com/joshuarli/usr
doas env INSTALL_MODE=server SETUP_SKIP="" sh usr/host/alpine/install.sh
doas env INSTALL_MODE=desktop SETUP_SKIP="" sh usr/host/alpine/install.sh
```

The bootstrap and a direct `install.sh` invocation both default to `josh` when
`USER_NAME` is unset or empty; use `doas env USER_NAME=other sh usr/host/alpine/install.sh` to override it.

`install.sh` installs `curl` if it is missing and hands off to `provision.xsh`
through `provision.sh` and `bootstrap/xsh-run`, which fetches the pinned XSH
runtime. The provisioner builds a task graph for the chosen mode and runs it
with the dependency executor in `dag.xsh` (the ordering, concurrency limits
and resource locks `buildlib.dag` gave it). Each task probes
its current state, applies only when the probe shows a change, and then checks
its postcondition. All probes run before the first change; any conflict stops
the run with an explanation and nothing changed. A failed task blocks the tasks
that depend on it. Preview a rerun without changing anything with
`doas sh usr/host/alpine/provision.sh plan server`
(or `desktop`, or `control-plane`).

The server install:

- installs the packages in `packages.txt` (and `packages-x86_64.txt` on x86_64),
  including `make`, `rustup`, `dash`, `shellcheck`, and `file`,
- installs the pinned ctrs engine and client, its OpenRC service and the root
  `docker` launcher as described below,
- initializes rustup for the user from the `rustup` package, before any tool
  install, so `sh sync` can install kache,
- makes `clang` and `clang++` link with lld, compiler-rt and LLVM libunwind by
  default through `/etc/clang<major>/clang.cfg` and `clang++.cfg`, so no gcc or
  binutils is needed (there is no `cc`; use `CC=clang`),
- links `/usr/local/libexec/mold/ld`, where the linked Cargo configuration looks for mold,
  and `/usr/local/bin/mold`, which XSH's and Laputa's container builds mount, to the
  user's `~/.local/bin/mold`, so builds use the release `sync` selected; a host
  without mold links with lld,
- applies the [performance settings](#performance): the root discard kernel option,
  the TSC option and CPU microcode on x86_64, a boot-time CPU policy, and kernel network and
  memory settings,
- links the enclosing checkout's dotfiles and installs the server tool profile
  as the user. It does not run the rest of `sync tools` or `host/setup-linux`; install
  other tools later with `sh sync tools TOOL`, and makes interactive logins start ish.

The server base grants the configured user passwordless root access through
`doas` and runs ctrs as the container engine (below), adding the user to the
`ctrs` group. Both the doas rule and the ctrs group grant full root access to
the host. Log out and back in to use `docker` without `doas` or `sudo`. A root-owned shim at
`/usr/local/bin/sudo` runs commands through `doas`, so habituated `sudo ...`
commands work even though the `sudo` package is not installed.

The same base installs ctrs, the Docker engine and client that replaces Docker
Engine on Linux too. It reads the release pinned in
`tools/sync/ctrs.pin.json` for the host's musl target, checks the release
`SHA256SUMS` and each pinned digest, and installs `ctrs` and `ctrs-init` into
`/usr/local/libexec/ctrs` (root-owned, mode 0755). It creates the `ctrs` group
and adds the configured user, writes the OpenRC service `/etc/init.d/ctrs` from
`services/ctrs` (a copy of joshuarli/ctrs `examples/openrc/ctrs` that records
its upstream revision), enables it in `default`, and starts it, so the engine
keeps its data in `/var/lib/ctrs/engine` and serves
`/run/ctrs/docker.sock`. `/usr/local/bin/docker` is the repository's `docker`
launcher installed root-owned: it runs `/usr/local/libexec/ctrs/ctrs client`
against that socket unless `DOCKER_HOST`, `DOCKER_CONTEXT`, or an explicit
`-H`/`--host`/`-c`/`--context` selects another engine, so OpenRC scripts and
the user reach the ctrs engine with no environment set. Its verify step runs
`docker info` as the user and requires the ctrs engine's data root. Docker
Engine stays installed and enabled until its services move; ctrs is the
`docker` on a provisioned host, not Docker Engine.

The same base installs the OpenRC service `experimental-cgroup` (`services/experimental-cgroup`,
configured by `/etc/conf.d/experimental-cgroup`, which names the configured user), enabled in
`default` before `smolrunners`. It creates `/sys/fs/cgroup/experimental` with `memory.max` 32G,
`memory.high` 28G, `memory.swap.max` 0, `cpu.weight` 50 and `pids.max` 32768, and the children
`niceforge` (root-owned; its `memory.max` is `experimental_niceforge_memory_max`, 16G by default, the
Niceforge budget of the host: the smolrunners ledger total or a persistent CI instance. A host sets its own
with one `experimental_niceforge_memory_max="SIZE"` line in the conf.d file, which provisioning keeps; on a host
that declares `memory_reserved`, the tree's own limits
[follow the reserve](../../docs/host-admission.md#limits-a-host-declares)) and `bench`, `agent`
and `qualification` (delegated to the user). Starting it also remounts `/sys/fs/cgroup` with
`memory_recursiveprot` (keeping `nsdelegate`), without which a parent's `memory.low` protects
nothing below it, and fails when the remount fails. The options belong to the whole host: any later
`mount -t cgroup2` from the host's cgroup namespace that does not name them clears both, even in a private
mount namespace. Provisioning therefore checks the live mount: `verify` fails without `memory_recursiveprot`,
and `apply` restarts the service, which restores that option; `nsdelegate` returns at the next boot or with
`mount -o remount,nsdelegate,memory_recursiveprot /sys/fs/cgroup`. Experimental workloads join it through
`doas smolrunners-launcher --cgroup /sys/fs/cgroup/experimental/<class>/<leaf>`, or through
`agent-admit`, which also keeps their environment ([host admission](../../docs/host-admission.md)). Every
write is idempotent and stopping the service leaves the tree and its tasks. The `ctrs` service
sets `memory.low` 4G and `cpu.weight` 1000 on its service cgroup and, once the engine has created them
(it waits up to 30 s), on its container cgroups. The engine keeps its default OOM score, so ad-hoc
containers stay killable; earlyoom is the process-level backstop: on threadripper it kills the largest process first
(`--sort-by-rss`) and ignores the VM guests and the engine (`--ignore '^(qemu-system-|ctrs)'`). Both flags
are needed together, because sorting by size makes earlyoom disregard `--avoid`. It replaced `/etc/local.d/qualification-cgroup.start`, which was removed from the
host on 2026-12-21; qualification runs use `experimental/qualification` leaves.

Provisioning creates an unencrypted Ed25519 GitHub key at `~/.ssh/github` when
that path is unused. It prints the public key for you to add to GitHub and never
prints or uploads the private key. The preflight check compares the key type and
encoded key material and ignores the comment, so an existing valid pair passes
regardless of either comment.
The `setup.sh` bootstrap logs in with `gh` when needed and uploads the public
key as an authentication key, unless the `github` step is skipped or the mode is
`control-plane`. Set `GH_TOKEN` to a token with the `admin:public_key` scope to
skip the device login; with `GH_TOKEN` set, a rejected token or a skipped upload
fails the run instead of printing the login command. Provisioning needs no GitHub
account: everything it downloads is public, and the linked Git configuration reads
github.com over HTTPS and only pushes over SSH. A device login that is declined or
not finished is reported with the command that finishes it, and setup goes on. GitHub CLI stores its token in `~/.config/gh/hosts.yml`
with mode `0600`; without a credential store, the token is plain text. A setup
run without a terminal prints the login command instead.

The server base also installs Tailscale unless the `tailscale` step is skipped.
It loads `tun` through Alpine's `modules` OpenRC service at boot, enables and
starts the `tailscale` service, and enables Tailscale SSH on a logged-in node.
Without `TS_AUTHKEY`, an incomplete device login is reported, bounded in time,
and does not fail or repeat provisioning. For an unattended install, create a
reusable auth key in the Tailscale admin console and pass it during
provisioning:

```sh
wget -O - https://17166969.xyz/setup.sh | TS_AUTHKEY=tskey-auth-... sh
```

The provisioner removes `TS_AUTHKEY` from the environment of every child
process, including the setup user's `sync` runs, and hands the key to
`tailscale up` through a private temporary file rather than argv.

Without `TS_AUTHKEY`, an install with a terminal requests device authorization:
it prints the device authorization URL to open and waits up to two minutes for
you to finish.
A run with output redirected leaves Tailscale logged out and prints
`doas tailscale up --ssh` instead. The node name comes from the machine
hostname. Tailscale SSH also needs an `ssh` rule for the node in the tailnet
policy, which the provisioner does not change. Once logged in, tailscaled
manages `/etc/resolv.conf` through the `resolvconf` dependency, so MagicDNS
names resolve on the machine.

The desktop layer runs its own preflight checks before the first change, then:

- installs the packages in `packages-desktop.txt` (including the Vulkan, font,
  and ALSA runtime that Player needs) and keeps `foot` on portable systems,
- switches the device manager to udev with `setup-devd udev`, removes mdev
  from the runlevels and stops it, and drops mdev's `dev` provide through
  `/etc/rc.conf.d/10-home-udev.conf` so OpenRC cannot fall back to mdev while
  `busybox-mdev-openrc` remains installed by `alpine-base`; the `udev` task's
  probe and verify require udev, udev-trigger and udev-settle to be enabled and
  running, the udev daemon to be alive, and mdev neither enabled nor running,
- mounts USB and other removable filesystems automatically with no udisks2, D-Bus or polkit:
  `/etc/udev/rules.d/99-automount-usb.rules` runs
  `/usr/local/libexec/automount-usb`, installed rendered for the configured
  user, on plug and removal. It runs on the verified pinned XSH installed beside
  `automount.xsh`; filesystems land at `/media/<label>` read-write
  (read-only for iso9660/udf, vfat owned by the user) and unmount on removal;
  while `tool disk` holds a marker in `/run/tool-disk-automount-inhibit/`, the
  helper skips only the matching disk by attachment sequence (or device name
  on kernels without `DISKSEQ`) and prunes markers whose process is gone,
- builds the pinned dwl 0.9 with clang and lld using `config/dwl.h`, then removes
  the build-only headers; dwl is retained only for explicit recovery,
- on x86_64, installs the pinned Tinyland bundle as the default session;
  portable x86_64 also installs Alpine's foot and Chromium packages,
- on modern CPUs, downloads the newest `release-*` ghostty-custom Wayland binary for the
  machine architecture with `build/ghostty.sh`, verifies its SHA256SUMS and
  installs it to `/usr/local/bin/ghostty-custom` with its terminfo compiled by
  `tic -x` from `+show-terminfo` (the November 29 release still needs the local SSH shim),
- on modern x86_64, downloads the newest `helium-*` prerelease with
  `build/helium.sh`, verifies its SHA-256 and acceptance sidecar, and installs
  it under `/usr/local/lib/helium` with `/usr/local/bin/helium`; the same step
  installs the Intel i965 VA-API driver for hardware H.264 and VP8 decode on
  Broadwell-class graphics, while VP9 and HEVC stay on software,
- installs `home-session` and the `home-runtime` service; the profile hook from
  the server base starts the desktop on tty1,
- adds the user to the `seat` group and starts `seatd` and `home-runtime`,
- makes closing the lid [suspend to memory](#lid) on a machine that has one.

Log out, then log in on tty1. On x86_64, Tinyland starts with a foot terminal running
ish; `HOME_DESKTOP=dwl` starts the recovery dwl session with ghostty-custom instead. Interactive logins for the provisioned user also hand off to ish after
profile startup. The account shell stays `/bin/ash`: ish is purely interactive,
so it cannot handle OpenSSH's `-c` remote commands or read the profile that
starts the desktop.

| Keys | Action |
| --- | --- |
| Super+Return, Ctrl+Return | terminal |
| Shift+Return | launcher |
| Super+k | close window |
| Super+m | fullscreen |
| Super+f | toggle floating |
| Super+e | toggle previous layout |
| Super+j | focus next window |
| Super+h, Super+l | shrink, grow the master area |
| Super+i, Super+d | add, remove a master window |
| Super+Left, Super+Right | view the previous, next tag |
| Super+Shift+Left, Super+Shift+Right | move the window to the previous, next tag |
| Super+Tab | view the previous tag |
| Super+0, Super+Shift+0 | view all tags, move the window to all tags |
| Super+1..5, Super+Shift+1..5 | view tag, move window to tag |
| XF86AudioMute | toggle mute |
| XF86AudioLowerVolume, XF86AudioRaiseVolume | volume down, up |
| Super+Escape | quit to the console |

### A CPU older than x86-64-v3

`bootstrap/xsh-run` finds such a CPU by its features; there is nothing to set. The
server and desktop installs then leave out ctrs, most sync tools, their mold link,
ghostty-custom, helium and the agent bridge, and `plan`, `apply` and `verify` list each as
`skipped` with the reason. Sync still installs the plain x86-64 `zzz` release and, on the
desktop, `codex`; on a server run `sh sync tools codex`. Lid close works even when the
`tools` step is skipped, because the lid step installs `zzz` itself. `packages-portable.txt` adds Alpine's builds of the shell tools
that sync would install, without `jaq`, which only edge testing has. Logins start the portable ish build instead of bash, with bash and then ash
as the fallback when ish is missing, and `$EDITOR` is vi. On the desktop, foot takes ghostty-custom's
place and name. Run `browser` from the terminal or Shift+Enter launcher.
On older x86_64 CPUs this starts Alpine's Chromium on Wayland. APK maintains
the browser and its library dependencies. Modern x86_64 desktops use Helium.

On the X200 choose `desktop` in setup and log in on tty1. Tinyland starts
with its bar and a foot terminal. Super+B opens Chromium. Super+Shift+E opens
Files (`view`). Enter on a PNG or JPEG opens `see`, and m shows removable
drives in `/media`. Shift+Enter opens the application launcher. Use Ctrl+C
and Ctrl+V in the browser and Ctrl+Shift+C and Ctrl+Shift+V in foot.
The five tag shortcuts above apply to Tinyland too. The session has no
password verifier for screen locking. Suspending does not secure the session.
Press Super+Escape and then type `exit` at the console to log out.

Files refreshes on directory and mount changes. Select a regular file,
press **n**, type a new name and press Enter to rename. Press **c** to copy
or **x** to cut, then **v** in the destination folder. Moves stay on one
filesystem. A copy requires support for unnamed temporary files, which some
USB filesystems lack. Existing files are never overwritten. **u** undoes
the last action. It moves a copy aside as `.view-undo-INODE` so the data
remains recoverable. The picker stays read-only.

The portable bundle includes the versioned picker interface. Alpine's
stock Chromium does not include the Laputa browser adapter. The installer
does not install Play or enable automatic video previews.

The `tinyland` task downloads the baseline musl release pinned in
`prov_tinyland.xsh` and checks its SHA-256 before unpacking it. It activates
the complete generation under `/usr/local/lib/home-tinyland` by replacing
the `current` file. Running sessions keep their original binaries. Log out
and back in to pick up an update. Alpine seatd brokers device access.

## Performance

Each setting below is applied by its own task and checked by `verify.sh`.
Settings that live in the boot configuration take effect at the next reboot;
`install.sh` says when one is pending, and `verify.sh` fails until then.

- **TSC clocksource** (x86_64 CPUs with `constant_tsc` and `nonstop_tsc`).
  Under heavy load the kernel's clocksource watchdog can wrongly decide the
  TSC is unstable and switch to HPET until reboot. Every clock read then
  becomes a system call: on one Ryzen host a read went from about 50 ns to
  7.4 µs, and a Tokio service spent six cores in `clock_gettime`. Provisioning
  adds `tsc=nowatchdog` to `GRUB_CMDLINE_LINUX_DEFAULT` in `/etc/default/grub`
  or `default_kernel_opts` in `/etc/update-extlinux.conf`, keeps every other
  option, and regenerates the boot menu. Existing `tsc=nowatchdog` or
  `tsc=reliable` is kept. It refuses `notsc`, a non-TSC `clocksource=`, or
  another `tsc=` value. On bare metal `verify.sh` requires the `tsc`
  clocksource; in a VM it accepts the hypervisor clock.
- **Root discard** (a root disk that takes discards: SSDs and most virtual
  disks). Without it an SSD is never told which blocks are free, and treats a
  disk that has been written once as full. On one host with 83% of its QLC SSD
  in use, 1 GiB was written at full speed before the rate fell to about
  150 MB/s; after a trim, on a quieter host, it was about
  4 GiB and 370 MB/s. Under heavy writes the
  free space is reused within hours, so a daily `fstrim` is too rare.
  Provisioning adds `rootflags=ro,discard` in the same place as the TSC option.
  `ro` is what Alpine's initramfs uses by default; the root is made writable
  later. It must be a boot option: XFS accepts `mount -o remount,discard`,
  returns success and does nothing, so an `/etc/fstab` entry has no effect.
  Existing `rootflags=` that name `discard` are kept, and others are refused.
  A disk behind encryption that does not pass discards on is left alone.
- **CPU microcode** (x86_64). `amd-ucode` and `intel-ucode` are both installed;
  the kernel loads the one for its CPU. The GRUB menu is regenerated when it
  does not load every installed microcode image.
- **CPU frequency policy.** A root-owned copy of
  [`power-policy`](../../docs/power-policy.md) at `/usr/local/sbin/power-policy`
  runs at boot from `/etc/local.d/home-power-policy.start` through the OpenRC
  `local` service. Servers use `performance`: the `performance` governor, or
  the performance EPP hint, with boost enabled. Desktops use `auto`, which
  keeps adaptive scaling on battery. Hosts without cpufreq, such as most VMs,
  skip it.
- **Kernel settings** in `/etc/sysctl.d/90-home.conf`, loaded by the `sysctl`
  boot service:
  - `kernel.pid_max = 4194304`, the kernel's maximum. The default is 32,768 up to
    32 CPUs. XFS may keep 1,024 `xfs-conv` kernel threads per CPU and mount, so
    writing many small files to the required XFS root can use every PID on a
    32-CPU host.
  - `net.ipv4.tcp_congestion_control = bbr` with `net.core.default_qdisc = fq`
    for throughput over lossy or long paths. `tcp_bbr` is listed in
    `/etc/modules`.
  - `net.core.rmem_max` and `wmem_max` at 7.5 MB, the UDP buffer size
    cloudflared's QUIC transport and Tailscale ask for.
  - `vm.swappiness = 10`, so the kernel reclaims page cache before swapping
    out application memory.

Not changed: CPU vulnerability mitigations (`mitigations=off` trades security
for speed), transparent huge pages (the kernel default stays), filesystem mount
options such as `noatime`, the NVMe I/O scheduler (already `none`), and the
Docker daemon.

## 3. Verify

```sh
doas sh usr/host/alpine/verify.sh server
doas sh usr/host/alpine/verify.sh
```

The first command forces the server checks. The second checks the profile
recorded in `/etc/home/install-mode`; a desktop install includes every server
check. Pass `desktop` to force the desktop checks.

## VM test

`sh tests/vm.sh` boots a disposable QEMU guest, installs Alpine edge on
`linux-stable`, provisions the server and desktop layers, and proves the
graphical session. It needs `qemu-system-<arch>`, `qemu-img`, `curl` and UEFI
firmware for the host architecture (aarch64 uses `edk2-arm-vars.fd`). It uses
Buildlib's shared `vm.xsh` module from the release pinned in
`vm/module.lock`. `sh vm/module.sh run tests/vm-test.xsh` runs the
helper tests without a guest.

The journey publishes immutable checkpoints at the `installed`, `server` and
`desktop` stages under `.work/tmp/vm-checkpoints` (override with
`VM_CHECKPOINT_STORE`). Each checkpoint directory is named by its input digest
and holds a qcow2 image and its manifest. The digest covers the stage, arch,
exposure, answers, provisioning inputs, package lists, usr commit, QEMU and
firmware identity, and the digest of the resolution the guest consumes
(`resolved`, below).

**Offline inputs.** Before any guest runs, `vm/resolve.xsh` turns everything the
guest would fetch into exact artifacts, each a URL, a SHA-256 and a size:

- Alpine packages: the host fetches the edge `main` and `community` indexes,
  and `apk` (the host's, or `apk.static` from the fetched index) solves, against
  exactly those indexes, every package the installer, the journey, the package
  lists and the build scripts (`build/*.sh --packages`) install.
- sync: an Alpine root of the guest's architecture is built from those packages
  in an unprivileged user namespace, and `sync links`, `sync tools` and
  `sync bridge` run in it for the server and desktop profiles with
  `SYNC_XSH_RECORD_URLS` set. That records every answer sync's fetcher gets:
  bodies, release feeds, "latest" answers, ETags and refusals. A sync command
  that fails there is reported as a warning and the rest still run: the guest
  meets the same refusal, and an answer nothing recorded fails there naming its
  URL.
- Build scripts: the URLs `build/*.sh --urls` print for the release each would
  install.
- Pins: the XSH runtime and library the bootstrap locks pin, and the ctrs
  release, each checked against its pinned digest.

The bodies go to a content-addressed store (`.work/tmp/vm-resolved`, or
`VM_RESOLVED_STORE`) below `blobs/`, and the manifest to
`manifests/ARCH-DIGEST.json`. The guest gets a read-only ext4 disk labelled
`staged` at `/media/staged`. It holds the packages as the guest's only Alpine
repository, the other bodies by digest, and `urls.json`, the offline map that
`SYNC_XSH_OFFLINE_URLS` gives sync and the build scripts. The guest's network
card answers DHCP and reaches nothing (QEMU `restrict=on`), so an input left
unstaged fails: sync and the build scripts refuse a URL the map lacks and name
it, and anything else cannot resolve a host name.

Three kinds of client fetch outside sync's fetcher, and each gets the recorded
answers another way:

- Installers that call `curl`, such as Muse's, get `vm/offline-curl.sh` in
  its place. It records during resolution and answers from the offline map in
  the guest.
- npm runs offline against the cache the record pass filled, staged as one
  archive.
- Claude Code's installer has the binary it downloads fetch its release again
  over its own HTTPS client. The guest serves those recorded bodies at
  `downloads.claude.ai` with `openssl s_server`, under a certificate it makes
  for the stage and trusts only through `NODE_EXTRA_CA_CERTS`. It removes the
  server, the certificate and the host name before the checkpoint is captured.
  The binary always fetches the zstd-compressed release, and the installer
  does too when `zstd` is installed, so the record root and the guest both
  have it.

A run consumes the newest resolution of the same basis: the resolver, the
record script, the guest and ctrs modules, the package lists, the build scripts
and the sync tool. `--fresh` and CI resolve anew, and `sh tests/vm.sh resolve`
resolves without a guest. Only a Linux host of the guest's architecture can
resolve, because sync runs for that architecture. Another host, such as macOS
with HVF, consumes a store copied from one. A passing run and `prune` keep the
newest N resolutions of each architecture and remove the bodies no kept
manifest lists.

Publishing stages the whole directory and renames it into place; image and
manifest are never written in place. Two processes that publish the same key
leave one checkpoint, and the loser adopts it. A checkpoint whose image SHA-256
does not match its manifest is refused, never booted. A later run takes a shared
lock on the checkpoint directory, boots a per-run qcow2 overlay over the
read-only image with its own copy of the UEFI variables, and keeps the lock until
it ends, also if it dies. The identity (machine-id, SSH host keys, seedrng state)
is removed before capture so every boot generates fresh values.

By default `sh tests/vm.sh` reuses the newest checkpoint matching the current
inputs. `--from installed`, `--from server` or `--from desktop` resumes from
that stage, skipping earlier phases; `--fresh` ignores checkpoints and starts
from the ISO. Changed inputs miss the cache and build a new checkpoint. CI runs
the x86_64 journey under KVM. GitHub's `ubuntu-24.04-arm` runners have no
`/dev/kvm`, so aarch64 is qualified on an Apple silicon Mac under HVF, from a
store resolved in a Linux arm64 container (`--security-opt seccomp=unconfined
--security-opt systempaths=unconfined`, as a user other than root, for
`unshare` and `apk --usermode`).

**Retention.** A passing run prunes the store; `sh tests/vm.sh prune [--keep N]`
does it on demand. It keeps the newest N (default 2, or `VM_CHECKPOINT_KEEP`) of
each stage and architecture, and what the kept ones were built on (their `base`).
Removal needs an exclusive lock on the checkpoint directory, which a running
journey's shared lock refuses, so a checkpoint in use stays. A removal renames the
directory out of the store before deleting it, so a reader sees a whole checkpoint
or none. Staging and trash directories of dead processes are cleared; a directory
that does not read as a checkpoint is left alone, such as one from before the
manifest recorded its exposure (delete `.work/tmp/vm-checkpoints` once).

**Private and sealed.** Every checkpoint says in its manifest, and in its key,
whether it is `private` or `sealed`. The journey's checkpoints are private: they
keep the test passwords, are readable only by their owner, and never leave the
host. `sh tests/vm.sh export KEY DIRECTORY` copies a checkpoint out, whole or not
at all, and refuses a private one before it reads anything. Only a sealed
checkpoint exports, and it must record the digest of the residue contract it
passed (the `seal` input, `vm/sealed.xsh`). The sealed images are the disks that
`disk.sh build` writes after its raw-disk examination; its `manifest.json` says
`"exposure": "sealed"` and carries `seal_sha256`.

**CI.** `.github/workflows/alpine-vm.yml` runs `sh host/alpine/tests/vm.sh --fresh`
on KVM for a pull request that changes any input of the journey, and weekly for
upstream package changes. When `CI` is set the journey is always fresh and
refuses `--from`; the helper tests fail if the workflow stops watching a journey
input, stops passing `--fresh`, or caches a checkpoint. It also runs
`tests/continue-vm.sh` and `tests/xfs-root-vm.sh`, each with UEFI and with a BIOS.

### Free OpenCode models on a portable desktop

The shared OpenCode configuration defaults to OpenCode Go. For a free session,
check `opencode models --standalone` and [Zen's current free models](https://opencode.ai/docs/zen/#free-models).
Use a clean account without provider credentials and select the free model explicitly.
While Big Pickle is listed as free, try this in an empty directory.

```sh
printf '%s\n' paper-kite-6049 >sample.txt
opencode run --standalone --model opencode/big-pickle --title 'Read fixture' \
  'Use the read tool exactly once on sample.txt and reply with the text it contains. Do not use other tools.'
```

Stop if the free offer is unavailable. Avoid paid agents and private files.
Free providers may retain prompts and tool results for training. To check logins,
run `opencode auth list --standalone`. Portable sync skips this command because
it writes to the OpenCode database.

### An emulated ThinkPad X200

`sh tests/vm-x200.sh --desktop --live` boots the Alpine installer with a
blank SATA disk and runs the published setup script. It supplies the guest's
disk, user and answer file, confirms the erase prompt inside the VM and
boots the installed disk without the CD to exercise continuation.

`sh tests/vm-x200.sh` proves that the public setup command works on a processor older
than x86-64-v3. It is opt-in: run it by hand after a change to setup, the provisioner, sync
or the XSH pin that such a machine could notice. No hook, default check or CI job runs it.

It emulates a Core 2 Duo with 2 CPUs, 4 GiB, a BIOS and a SATA disk, without KVM, installs
the stable Alpine release on ext4 as `setup-alpine` does by default, and logs in on the
console. There it runs the command from [Provision](#2-provision) once and answers as a person
would: the user name, `server`, the optional steps, the disk to convert and the `doas` password.
It has no Tailscale or GitHub account, so it lets the first wait run out and declines the second.
Setup restarts and carries on by itself until it says that provisioning is complete. The journey
runs setup again with the messages in a file, which must end well and change nothing. Then it
uses the shell, the tools, SSH in both directions, a clone and the commit hook, runs
`verify.sh`, `sh sync` twice and `sh sync doctor`, and starts once more without a network to
sync there. An instruction that
the processor lacks fails the run, and so does a file of a tool that such a machine leaves out.

`--desktop` answers `desktop` instead, logs in at the screen and types a command in the terminal
of the graphical session, checks Chromium's renderer confinement, pastes text into
a local page and copies the edited value into another terminal. It opens Files,
renames a PNG, checks both filenames on disk before and after undo, and opens
the restored image in see. It also starts the installed Codex and OpenCode.
The screen is a virtio one without 3D.
The test replaces an old OpenCode installation record through sync. After the home
snapshot checks it stages a digest-checked fixture from opencode-build and installs
OpenSSL in the guest if needed. On the offline boot, OpenCode's embedded runtime
runs the fixture against a loopback HTTPS provider. It checks model discovery,
shell output, reads, edits, session resume and keyboard input in tmux.

By default everything comes from what is published. `--revision HEAD` tests the committed
checkout instead. `--keep` keeps the disk of each stage in `.work/x200`, and
`--from STAGE` and `--until STAGE` run part of the journey on them. The result line names the log.
On threadripper a run took 27 minutes, and the kept disks take 6 GiB.

It cannot show the laptop's firmware, Wi-Fi, graphics driver, suspend, heat or real speed.

## Build a disk

`disk.sh` builds a bootable disk of a `control-plane` or a `server` host for another
machine, in QEMU on a host of the same architecture:

```sh
sh host/alpine/disk.sh lock --lock ~/alpine/packages.lock --store ~/alpine/store
sh host/alpine/disk.sh build --lock ~/alpine/packages.lock --store ~/alpine/store --out ~/alpine/disk
```

Both need a clean checkout, so keep these files outside it.

With `--mode server` the disk is one to build on. It leaves out a key for GitHub, `ctrs`
and sync's tools except `mold`, `jaq`, `rg` and `fd`. Where a launcher is pinned for the
architecture, the store must hold it before either command, as its release is private:

```sh
arch=$(uname -m)
digest=$(jaq -er --arg arch "$arch" '.targets[$arch].sha256' tools/sync/launcher.pin.json) || exit 1
printf '%s  %s\n' "$digest" /usr/local/bin/smolrunners-launcher | sha256sum -c &&
  install -m 600 /usr/local/bin/smolrunners-launcher ~/alpine/store/"$digest"
```

- `lock` installs from Alpine's mirror as it is now, keeps every file it used in
  the store under its SHA-256, writes their paths and digests to the lock and
  prints what changed. It keeps no disk. Run it again to update.
- `build` first downloads what the lock lists and the store does not hold, and fails
  if the mirror has it no more or has something else. Then it installs from the store
  alone, and fails if the guest asks for something the lock does not list. Keep the
  store: Alpine's edge mirror deletes old versions. The same lock gives
  the same packages, not the same bytes.

The guest's disk, logs and sockets are in a new directory below `.work` in the checkout,
or below `--work DIRECTORY`. QEMU allows about 100 bytes for the path of a socket, so a
checkout that is deep in the file system needs `--work` with a short one. After a failure
the directory stays.

In both, the guest can reach one address, at which QEMU answers with
`vm/serve.xsh`. The host downloads for it, and seeds the pinned XSH runtime and
library, which would otherwise come from GitHub. While `lock` downloads a file the
guest gets what has arrived, because `apk` gives up when nothing comes for a minute, and
a download that breaks off is continued. The disk gets the committed `HEAD` of this checkout.

Before a disk is written, it is started on firmware that has never seen it, and
`verify.sh` must pass there for the mode. `--finish SCRIPT` then runs a script
as root in the guest, for what only one kind of machine needs. Give it to both
commands, since what it installs belongs in the lock.

`build` then shuts the disk down for the last time and seals it. Another system, the
installer image, mounts the disk without starting anything from it and removes what must
differ between machines or stay secret: SSH host keys, the machine ID, the random seed,
Tailscale's and other enrollment state, DHCP leases, the clock's drift, logs, shell
histories, passwords, the package cache, temporary files and the variables that QEMU's
firmware keeps on the boot partition. `STATE` in `vm/sealed.xsh` is the whole list. A
symbolic link in the place of a listed path fails the build, and so does a group password.
The user's password is `*`, so a disk without a key in `authorized_keys` lets nobody in.

A deleted file stays readable in a raw disk, so the filesystems' free space is discarded.
Swap, the space around the partitions and the few free blocks that XFS sets aside, which a
discard does not reach, are zeroed.

The build fails unless the sealed disk passes an examination from outside: none of these
files is listed, and the bytes of the whole disk hold no private key, OpenSSH or PEM, in a
file or in free space. Each build also plants random texts as a host key, a log line, a
random seed and a password before the last shutdown. The examination must find them, and
the real host keys, before the disk is sealed, and nowhere afterwards. It cannot recognize
another kind of secret in free space; the planted texts show that the space was cleared.
Names of deleted files can stay in XFS metadata: directory blocks, freed inodes and the journal.
The sealed disk must then still start to a login prompt.

A finishing script that installs a private key fails the build. What it leaves in a place
on the list is removed.

`build` writes `disk.qcow2` and, last, `manifest.json` with the `usr` commit and
the SHA-256 of the lock, the finishing script and the disk, and records the mode and that the disk
is sealed, with the digest of the residue contract that examined it.

## 4. Recover

Quitting or crashing the compositor returns tty1 to a shell. Inspect
`/run/user/$(id -u)/tinyland.log` or `dwl.log` there. Run
`HOME_DESKTOP=dwl home-session` for the recovery desktop. tty2 to tty6 are ordinary
logins (Ctrl+Alt+F2). The desktop starts only for an interactive tty1 login of
a `seat` member, so `doas delgroup "$USER" seat` disables it.

## 5. Reapply

Pull or edit the `usr` checkout and run `doas env INSTALL_MODE=desktop sh usr/host/alpine/install.sh`
again, or answer `desktop` at the prompt. Use `INSTALL_MODE=server` to reapply
only the headless base.
Tasks whose probes show no change are skipped, so unchanged files are left
alone, dwl is rebuilt only when `build/dwl.sh` or
`config/dwl.h` changes, ghostty-custom and helium are updated only when a newer
matching prerelease appears, and each tool in the installed profile is
installed only if missing (update it with `usr`'s own `sync tools`). `sh sync tools TOOL` adds
an opt-in tool. A managed path holding something home did not install stops the
run; move it aside or merge it, then rerun.

home recognizes files it installed by comparing them with every committed
version of their source, so it needs a full clone; a shallow clone is refused.
Packages follow the edge repositories, so reruns can upgrade them.
Ghostty-custom tracks the newest `release-*` prerelease, so reruns can upgrade
it when a new Linux build is published. Helium is x86_64-only and also tracks
the newest `helium-*` prerelease; it is not installed by a server-only
provision.

## 6. Upgrade

`make update` autodetects the host and runs its upgrader; on Alpine it
runs the same `upgrade.sh plan` below, escalating through `doas`
(then `sudo`) automatically. `UPDATE_ARGS=apply` upgrades:
`make update UPDATE_ARGS=apply`.

`doas sh usr/host/alpine/upgrade.sh plan` refreshes the edge index and
lists every installed package behind its repository version, changing
nothing. `doas sh usr/host/alpine/upgrade.sh apply` then runs
`apk upgrade` with `--cache-predownload`, so every package is
downloaded before any file changes and a failed download leaves the
system untouched. `--available` is not used: it resets every versioned
world constraint and may downgrade. Packages pinned exactly in
`/etc/apk/world` (for example `nodejs-current=26.13.1-r0`) are held
with `--ignore` and reported, not silently moved. The upgrade is
refused unless the host is Alpine with only `edge/main` and
`edge/community` enabled (the same preflight the provisioner uses),
and no `--force-*` flag is used, so broken worlds refuse instead of
being silently rewritten. When `linux-stable` is among the upgraded
packages the run reports that the running kernel is stale and the
host must be rebooted.

## Lid

On a desktop install whose firmware reports a lid, closing it runs
[`zzz`](https://github.com/laputa-systems/zzz), which suspends to memory. It never
hibernates. BusyBox `acpid` runs `/etc/acpi/LID/00000080` as root, and that runs
`/usr/local/sbin/zzz`, a root-owned copy of the `zzz` that sync installs; provisioning
again refreshes the copy. A lid that is open again by then does nothing. Servers ignore
the lid.

`acpid` also gives the power button Alpine's default action, a clean poweroff.
Executables in `/etc/zzz.d/suspend` and `/etc/zzz.d/resume` run before and after a
suspend. Nothing locks the screen.

`tests/lid-vm.sh` closes and opens an emulated ACPI lid on a machine that really
suspends (S3).

## Not managed

Disks, partitions, filesystems (apart from [converting a fresh ext4 root](#convert-a-fresh-ext4-install)), encryption, bootloader (apart from the TSC
and root discard kernel options and regenerating its menu), kernel, initramfs, EFI,
Secure Boot, networking, DNS, passwords, root account, SSH server configuration,
authorized keys and SSH keys other than the generated GitHub key, audio routing
and mixer state, and power management (apart from the boot CPU policy and the
lid). `setup.sh`
switches a stable install to edge and replaces `linux-lts` with `linux-stable`;
the provisioner itself does not manage repositories or the kernel. The desktop
layer installs `alsa-utils` and a `volume` helper for the media keys, but it
does not choose cards or persist mixer state. The desktop layer refuses to run
while `linux-lts` is installed, while a server install accepts it. Docker
daemon configuration and `/etc/conf.d/ctrs` are not managed. Tailscale
authentication, tailnet policy and ACLs, exit nodes, and subnet routes are not
managed; the provisioner installs the package, loads `tun`, runs the service,
and enables Tailscale SSH as described above.

## Hardware checklist (XPS 13 9343)

The VM test does not cover these. Check them after provisioning the laptop.

- [ ] Wi-Fi comes up after reboot on edge with `linux-stable` and udev. Edge
      broke XPS Wi-Fi once before, and a past mdev-to-eudev switch lost the
      interface until `iwlwifi` was listed in `/etc/modules`.
- [ ] `intel-ucode` is applied at boot (`dmesg | grep microcode`).
- [ ] i915 drives the panel and the selected desktop starts on tty1.
- [ ] Keyboard, including Super bindings, and touchpad tap and two-finger scroll.
- [ ] On the X200, launch Files, open a photo and browse a page in Chromium.
- [ ] On modern x86_64, `vainfo` reports `VAProfileH264` and Helium uses `VaapiVideoDecoder` for
      H.264 or VP8; VP9 and HEVC stay on software.
- [ ] Ctrl+Alt+F2 reaches a login and Ctrl+Alt+F1 returns to the desktop.
- [ ] Paste terminal text in the browser with Ctrl+V. Copy changed text with Ctrl+C and paste into foot with Ctrl+Shift+V.
- [ ] Closing the lid suspends, and opening it resumes with Wi-Fi, the panel and
      sound working. The power use while suspended is that of S3 when
      `/sys/power/mem_sleep` shows `[deep]`.
- [ ] Brightness (not managed; note what is missing).
