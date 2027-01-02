# smolrunners macOS worker: install runbook (second worker)

How a second macOS smolrunners worker would be installed beside `m1-max` (for
example on sentry, M5 Max 48 GB, macOS 27.3.1 26C91). Written from the
`iac` render notes (`iac/render/smolrunners/README.md`,
`iac/inventory/workloads/smolrunners.toml`) and the coordinator's live state
while diagnosing USR-320. No second worker is installed: the principal
decided 2027-01-02 to stay on `m1-max` only and fixed the queue delay instead
(USR-320, USR-335).

The smolrunners `--mac-worker` host agent and the golden macOS guest image are
not part of the public `joshuarli/smolrunners` docs (the public tree carries
the Linux x86_64 KVM pilot); the macOS pieces come from the locked Niceforge
dist build and the `iac` smolrunners workload.

## What the installer needs

1. **Root and a worker LaunchAgent.** The worker is a per-user agent
   (`LimitLoadToSessionType Aqua`, `KeepAlive`) loaded in a GUI login session:
   `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.smolrunners.worker.plist`.
   On sentry `josh` has no passwordless sudo and no worker is installed, so
   provisioning needs the principal (or a worker user with an Aqua session).
2. **Binaries** from the locked Niceforge smolrunners dist build (macOS
   arm64), matching the revision and digests `m1-max` runs:
   - `~/.../.local/libexec/smolrunners/worker` (or `/Users/smolrunners/.local/libexec/smolrunners/worker`)
   - `macvm` in the same directory (`SMOLRUNNERS_MACVM`)
   - `make-job-media.sh` in the same directory (`SMOLRUNNERS_MAKE_JOB_MEDIA`)
   Verify each sha256 after install.
3. **Golden image**: the macOS guest image directory, on `m1-max`
   `/Users/josh/.local/state/smolrunners-image/golden-libs-26C62` (several
   GB; copy from `m1-max` or the iac-pinned artifact).
4. **Worker config** `~/.config/smolrunners/worker.toml` (0600), rendered from
   the controller's `pilot.toml`:
   `{listen = "<worker tailnet ip:port>", tls_dir = "~/.config/smolrunners/worker-tls", host, profile}`.
   The `[host]` and `[profile]` blocks must match `m1-max`'s
   (`smol-macos-arm64-xcode27`: 4 vCPU, 12 GiB guest, 8 GiB storage, 1 GiB
   overlay, `vmm_overhead` 512 MiB / 250 milli-vCPU), with `host.key` the
   new machine's name (for example `sentry`).
5. **TLS**: the controller↔worker trust root. The controller side
   (`/etc/smolrunners/tls` on threadripper) expects the worker server identity
   `m1-max` and the controller client CN `operator:controller`. A second
   worker needs its own server name/certificate under the same CA (or a
   second trust root for the new worker); the root CA private key lives on
   the controller host.
6. **Controller entry**: `pilot.toml` `[mac_worker]` today is one table
   (`address = "100.67.125.73:18789"`, `server_name = "m1-max"`,
   `tls_dir = "/etc/smolrunners/tls"`). Confirm in the Niceforge build
   whether `[mac_worker]` can be repeated or takes a list; if not, the
   controller needs a small change to address two workers. `max_concurrency`
   is one guest per host.
7. **Verification**: `/readyz` on the controller and `/operationalz`
   `vm_execution.verified: true` with `error: null`; then one
   `smol-macos-arm64-xcode27` job completed on the new worker.

## Related

USR-320 (runner recovery) and USR-335 (idle-warm reservation delays queued
jobs).
