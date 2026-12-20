# MAC-7 qualification: environment record (2026-12-19)

Authorization: owner granted MAC-7. The sanctioned fleet VM stack was
checked before any build attempt: Buildlib `vm.xsh` (QEMU, Linux
guests only) and Niceforge `macvm` (Swift, `Virtualization.framework`,
macOS guests). QEMU cannot run macOS guests; macvm is the only
sanctioned macOS-guest path.

## macvm gates vs this host

| Gate | macvm requires | This host | Result |
|---|---|---|---|
| Restore image build | `26C62` | `26B131` (27.2.1) | **FAIL** |
| Disk free | ≥16 GiB | 7 GiB (97% full) | **FAIL** |
| Guest disk | 40–256 GiB sparse | — | **FAIL** (same volume) |
| Guest memory | 4–64 GiB | 8 GiB total | marginal |
| IPSW file | present | none cached | **FAIL** |
| Swift toolchain | swiftc 6.x | 6.4.2 present | pass |

`macvm` binary is not built (no `build/` output in
`smolrunners/native/macvm/`); the tests there do not start a VM.

## Decision

No VM was started. The qualification harness (`src/qualify.rs`) is
landed and test-proven: it judges evidence records strictly — build
identity, committed journal, SIP + authenticated root, reboot
persistence, functional retention, restore proof, and evidence level
(`fixture < host-pilot < vm-qualified`). The 2026-12-19
`com.apple.ap.adprivacyd` host pilot is recorded at `host-pilot` only;
it does **not** satisfy the VM gate, by design.

Retry condition: a host with build `26C62` restore image, ≥16 GiB free
(ideally ≥80 GiB), ≥16 GiB RAM, and a built/signed `macvm`. Then:
`macvm install IPSW DIR 4 12 64` → boot → apply one qualified feature
→ reboot → verify persistence + retention → restore → record at
`vm-qualified`.

## What was not done

- No QEMU macOS attempt (unsupported, unsanctioned).
- No IPSW download (no sanctioned source in the fleet; Apple
  Developer IPSW distribution is not a fleet path).
- No host mutation beyond the previously authorized pilot (restored).
