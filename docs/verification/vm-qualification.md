# Alpine VM qualification — XFS provisioning journey

## Historical qualification (standalone supervisor)

These runs qualified the earlier standalone XSH supervisor (with its own
`vm_qmp.xsh` client and `nc` serial bridge), not Buildlib's shared `vm.xsh`
module or the `vm_qemu.xsh` helper in this branch. They do not qualify the
shared-module code.

Qualifying revision: `78a96513` (`fix(vm): run server verify.sh on x86_64
even without TSC flags`), on `main`. The committed logs below were
recorded at `fc4afe7f` (aarch64) and `d6e7a542` (x86_64); the only
changes since are the fail-closed `verify_desktop`, the DRI-gated
hardware checks, the desktop-install retry log preservation, and the
no-TSC server verify — all re-run on aarch64 at `fc4afe7f` and on
x86_64 at `d6e7a542`.

The journey at that revision (the former standalone supervisor's `vm-run.sh`
wrapper, since removed) installed stock Alpine from the 3.24 virt ISO on a blank 32 GiB
qcow2 through the public `setup.sh` piped from the share drive
(`INSTALL_DISK=/dev/vda`, `SETUP_ALPINE_FILE` answers), rebooted,
provisioned the server and desktop through `setup.sh`/`install.sh`, reran
both idempotently, verified, and proved the graphical session (tty1 login,
dwl, ghostty-custom, ish, session recovery after killing dwl).

## Results (standalone supervisor)

| Arch | Accelerator | Wall | Install | Provisioning | Graphical | Result |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| aarch64 | HVF (macOS arm64 host) | 177 s | 27 s | 114 s | 30 s | PASS |
| x86_64 | TCG (macOS arm64 host) | 996 s | 104 s | 820 s | 68 s | PASS |

Baseline (shell supervisor, before the XSH port): aarch64 235 s.

## Evidence (standalone supervisor)

- [`vm-qualification-aarch64.log`](vm-qualification-aarch64.log) — full
  supervisor log of the passing aarch64 run.
- [`vm-qualification-x86_64.log`](vm-qualification-x86_64.log) — full
  supervisor log of the passing x86_64 run.
- Guest console logs, screenshots (`desktop.ppm`) and qcow2 images stay
  under `.work/vm-<arch>/` (git-ignored, host-local). The aarch64 disk
  image SHA-256 at qualification was
  `a16338b50efca66322bbff410d7262deb7bd0176ae95883c0ce2b1d48c966f11`.

The shared-module journey (`sh host/alpine/tests/vm.sh` on the Buildlib
`vm.xsh` release pinned in `host/alpine/vm/module.lock`, with helpers
in `host/alpine/vm/vm_qemu.xsh`) replaces that supervisor. Its offline
helper tests pass, and native x86_64 KVM runs and an ARM64 HVF run are
recorded below (PR #247 discussion, 2026-12-20).

## Shared-module qualification (Buildlib `vm.xsh`)

| Arch | Accelerator | Host | Wall | Result | Evidence |
| --- | --- | --- | ---: | --- | --- |
| x86_64 | KVM | Threadripper (idle) | 290 s | PASS | PR #247 comment 7881266043 |
| x86_64 | KVM | Heavily loaded host | 1,318 s | PASS | PR #247 comment 7881266043 |

Both KVM runs exercised the PID ceiling (`kernel.pid_max = 4194304`),
the TSC (`tsc=nowatchdog`) and GRUB checks. The heavily loaded run took
4.5x longer, so wall times on shared hosts are not comparable to the idle
run. One qualification attempt on a shared host failed from unauthenticated
GitHub API rate limiting during `tools` installs (codex/opencode/agent-browser
latest-release discovery); codex, opencode, pnpm, agent-browser and
agent-desktop now discover releases from the Atom feed instead.

## Shared-module qualification (ARM64)

| Arch | Accelerator | Wall | Install | Provisioning | Graphical | Result |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| aarch64 | HVF (macOS arm64 host) | 186 s | 28 s | 123 s | 32 s | PASS |

Qualified at `b7cb2810` on the Buildlib `vm.xsh` module pinned in
`host/alpine/vm/module.lock`. The log is
[`vm-qualification-aarch64.log`](vm-qualification-aarch64.log). The run
exercised the public `setup.sh` live-ISO path, server and desktop
provisioning, idempotent reruns, fail-closed `verify.sh`, and the
graphical tty1 session.

## Scope limits (standalone qualification)

- x86_64 on a KVM host: the TSC (`tsc=nowatchdog`) boot assertions run
  only when the guest CPU reports `constant_tsc` and `nonstop_tsc`; TCG
  guests do not, so the TSC and clocksource-refusal assertions are
  skipped (printed) on macOS. Run `VM_ARCH=x86_64` on a Linux KVM host
  to exercise them.
- Desktop `verify.sh` GPU checks need a real Intel GPU. `checks()`
  tags the VA-API H.264 decode check with the `intel-dri` capability:
  it is always listed, and `verify_with` reports it as `skipped`
  (with the capability as the reason) when no Intel GPU is present.
  Player shared-library resolution and every other software check
  always run and must pass; `verify.sh` exit 0 is required.
- macOS (Virtualization.framework) qualification uses Niceforge's
  `macvm` backend, not this QEMU journey; USR-183's desktop apply
  lifecycle remains hardware-blocked there.
- `https://17166969.xyz/setup.sh` is a Cloudflare redirect to
  `host/setup.sh` on `main` (see the
  [Alpine README](../../host/alpine/README.md#2-provision)). On
  2026-12-22 the bytes fetched through it with `wget` in an Alpine 3.24
  container matched `main`. The VM journey pipes the script from the
  share drive, so it does not exercise the URL or an online install;
  the run below does.

## Online install on NVMe (2026-12-22)

One x86_64 KVM guest on Threadripper installed and provisioned from the
published URL with unrestricted networking and nothing staged except the
`setup-alpine` answers. The script had SHA-256 `c38a37dc…`. PASS in
about 7 minutes from the start of the install.

- **Install:** the Alpine 3.24.3 `virt` ISO, a blank 32 GiB disk on QEMU's
  `nvme` device and `INSTALL_DISK=/dev/nvme0n1`. The live system had no
  network until `setup-interfaces -a -r`.
- **Boot:** the UEFI variable store was replaced with a blank one after the
  install. The firmware found the disk, and `/` was XFS on
  `/dev/nvme0n1p3`.
- **Server, run as root from `/root`:** the checkout was in `/home/josh/usr`
  with no file owned by root, and there was no `/root/usr`. After a reboot,
  `verify.sh server` passed.
- **Desktop, run as `josh`:** after a reboot, `verify.sh` passed.
- **Reruns, as `josh`:** one after each mode added nothing and left
  `/etc/apk/world` unchanged.

To repeat it, drive `vm/guest.xsh` with `guest.NIC`, attach the disk with
`-device nvme` in `vm/vm_qemu.xsh`, and pipe the URL instead of
`/media/share/setup.sh`. It did not cover the `standard` ISO, the graphical
login, GitHub or Tailscale login, or physical firmware.
