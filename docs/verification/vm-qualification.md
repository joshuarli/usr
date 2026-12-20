# Alpine VM qualification — XFS provisioning journey

Qualifying revision: `39bfc2f6ba763e60220bfa75a0dad65bd6bb1af1`
(`fix(vm): retry tty1 login once if dwl does not start`), on `main`.

The journey (`sh host/alpine/tests/vm-run.sh`, XSH supervisor) installs
stock Alpine from the 3.24 virt ISO on a blank 32 GiB qcow2 through the
public `setup.sh` piped from the share drive (`INSTALL_DISK=/dev/vda`,
`SETUP_ALPINE_FILE` answers), reboots, provisions the server and desktop
through `setup.sh`/`install.sh`, reruns both idempotently, verifies, and
proves the graphical session (tty1 login, dwl, ghostty-custom, ish,
session recovery after killing dwl).

## Results

| Arch | Accelerator | Wall | Install | Provisioning | Graphical | Result |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| aarch64 | HVF (macOS arm64 host) | 161 s | 27 s | 107 s | 23 s | PASS |
| x86_64 | TCG (macOS arm64 host) | 921 s | 98 s | 776 s | 43 s | PASS |

Baseline (shell supervisor, before the XSH port): aarch64 235 s.

## Evidence

- [`vm-qualification-aarch64.log`](vm-qualification-aarch64.log) — full
  supervisor log of the passing aarch64 run.
- [`vm-qualification-x86_64.log`](vm-qualification-x86_64.log) — full
  supervisor log of the passing x86_64 run.
- Guest console logs, screenshots (`desktop.ppm`) and qcow2 images stay
  under `.work/vm-<arch>/` (git-ignored, host-local). The aarch64 disk
  image SHA-256 at qualification was
  `a16338b50efca66322bbff410d7262deb7bd0176ae95883c0ce2b1d48c966f11`.

## Scope limits (not qualified by these runs)

- x86_64 on a KVM host: the TSC (`tsc=nowatchdog`) boot assertions run
  only when the guest CPU reports `constant_tsc` and `nonstop_tsc`; TCG
  guests do not, so the TSC and clocksource-refusal assertions are
  skipped (printed) on macOS. Run `VM_ARCH=x86_64` on a Linux KVM host
  to exercise them.
- Desktop `verify.sh` GPU checks (player shared libraries, VA-API
  H.264) run only when `/sys/class/drm/card0` is an Intel device. On
  HVF/TCG guests there is no Intel DRI device, so the journey skips
  those checks and reports the skip.
- macOS (Virtualization.framework) qualification uses Niceforge's
  `macvm` backend, not this QEMU journey; USR-183's desktop apply
  lifecycle remains hardware-blocked there.
- The live `https://17166969.xyz/setup.sh` endpoint is deployed from
  `host/setup.sh` via `host/setup-deploy` (Cloudflare `cf`); parity is
  verified after deploy by comparing `curl` output to the local file.
