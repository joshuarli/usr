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
helper tests pass, but no full guest run of that code is recorded here yet;
the logs above are not qualification of the shared-module journey.

## Scope limits (standalone qualification)

- x86_64 on a KVM host: the TSC (`tsc=nowatchdog`) boot assertions run
  only when the guest CPU reports `constant_tsc` and `nonstop_tsc`; TCG
  guests do not, so the TSC and clocksource-refusal assertions are
  skipped (printed) on macOS. Run `VM_ARCH=x86_64` on a Linux KVM host
  to exercise them.
- Desktop `verify.sh` GPU checks (player shared libraries, VA-API
  H.264) need a real Intel GPU. The runs above used the earlier
  Intel-DRI-gated desktop verification and skipped all desktop
  `verify.sh` checks on HVF/TCG guests. The shared-module journey now
  runs `verify.sh` unconditionally and requires exit 0; the VA-API
  H.264 decode check is emitted by `checks()` only when a DRI device
  is present, so non-Intel guests verify everything software-side
  without failing that hardware check.
- macOS (Virtualization.framework) qualification uses Niceforge's
  `macvm` backend, not this QEMU journey; USR-183's desktop apply
  lifecycle remains hardware-blocked there.
- The live `https://17166969.xyz/setup.sh` endpoint is deployed from
  `host/setup.sh` via `host/setup-deploy` (Cloudflare `cf`). The v0
  Build Output layout in `setup-deploy` is rejected by current `cf`;
  the deploy used the same bundle recipe under `.cloudflare/output/v1/`.
  Deployed 2026-12-20 as Worker version 11 (`3e1497ca-9677-4e00-a13c-50305966b16e`,
  `cf workers get usr-setup` confirms `deployed_on` 2026-12-20T04:04:25Z).
  Byte-for-byte `curl` parity could not be confirmed at deploy time:
  the zone returned HTTP 429 (Cloudflare rate limit) on every fetch
  attempt for over five minutes after the successful deploy. Re-fetch
  later with `curl -s https://17166969.xyz/setup.sh | cmp - host/setup.sh`.
