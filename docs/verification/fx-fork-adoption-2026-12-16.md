# FX fork release adoption (2026-12-16)

Adopted the published fork release of FX from `laputa-systems/fx` for the usr installer pin, the
bridge qualification pin and the production FX worker target digests. The runtime version string
stays `0.0.20`; `fx-worker` remains default-off and no production routing switch or
`harnesses.json` default changed.

## Pin migration

Fork release: `laputa-systems/fx`, prerelease tag
`release-5c344d9a264d415147260e62868f3bed5cb5f0e3`, source revision
`5c344d9a264d415147260e62868f3bed5cb5f0e3` (manifest `source.repository` and
`source.revision` match).

Release assets downloaded with `gh release download` into `.work/tmp/fx-release` and verified
against the release's `SHA256SUMS` and each archive's manifest `binary_sha256`:

| Target | Triple | Asset | Archive sha256 | Binary sha256 |
| --- | --- | --- | --- | --- |
| `darwin-arm64` | `aarch64-apple-darwin` | `fx-0.0.20-aarch64-apple-darwin.tar.xz` | `44df672a8da4929b959f4e3fd71a8138373137e75b4595b75676cbfc2d41a054` | `088d22ce3fd2491be7087876bdfc80cc41654a188a6e38b1f5562ad873b12d90` |
| `linux-arm64` | `aarch64-unknown-linux-musl` | `fx-0.0.20-aarch64-unknown-linux-musl.tar.xz` | `f53aebcc58a99465edf0360e1a6d61e1f28fc9d2e1db1776629d9d97db7b09cd` | `8aead99da8f59fb36839771da7f70526b6fb95564f2c76e1afd916acbc865e64` |
| `linux-x64` | `x86_64-unknown-linux-musl` | `fx-0.0.20-x86_64-unknown-linux-musl.tar.xz` | `92a854f4f83cddaa97de02d38fcb4e82d35dc0c319db57324c26e90e0b276d38` | `329701abb6f82df8f4ceae04ec6f58a1903b045e19a76385c295e9938c80d30e` |

Verification commands:

```sh
gh release download release-5c344d9a264d415147260e62868f3bed5cb5f0e3 --repo laputa-systems/fx \
  --pattern 'SHA256SUMS' --pattern '*.manifest.json' --pattern '*.tar.xz'
shasum -a 256 *.tar.xz
tar -xf fx-0.0.20-<triple>.tar.xz && shasum -a 256 fx-0.0.20-<triple>/bin/fx
```

`SHA256SUMS` archive digests, local `shasum -a 256` archive digests, extracted binary digests
and manifest `binary_sha256` values all agree. The release publishes no
`x86_64-apple-darwin` asset, so that unused installer pin entry was removed; the installer
still refuses `darwin/x86_64`.

Old to new pin values:

| Field | Previous | New |
| --- | --- | --- |
| Repository | `vercel-labs/fx` | `laputa-systems/fx` |
| Tag | `v0.0.20` | `release-5c344d9a264d415147260e62868f3bed5cb5f0e3` |
| Source revision | `1da8221cafc4df7893d5afd78ede6b93f1413837` | `5c344d9a264d415147260e62868f3bed5cb5f0e3` |
| `darwin-arm64` asset / archive sha256 | `fx-macos-aarch64.tar.gz` / `b0a2a869349ddbbefd6d1002e2a80f14ee89ab9e9d4c310a400fbd6a23260b65` | `fx-0.0.20-aarch64-apple-darwin.tar.xz` / `44df672a8da4929b959f4e3fd71a8138373137e75b4595b75676cbfc2d41a054` |
| `darwin-arm64` binary sha256 | `76a259490ded4102280618a0b710cfc16224197c29ca22c68afc24f070a8201c` | `088d22ce3fd2491be7087876bdfc80cc41654a188a6e38b1f5562ad873b12d90` |
| `linux-arm64` asset / archive sha256 | `fx-linux-aarch64.tar.gz` / `cbe0e41a57e031d841f333a83ca18acc3dd0a33943ecbe91a428420a6adb72c8` | `fx-0.0.20-aarch64-unknown-linux-musl.tar.xz` / `f53aebcc58a99465edf0360e1a6d61e1f28fc9d2e1db1776629d9d97db7b09cd` |
| `linux-arm64` binary sha256 | `7fc84ae39b590d58d2a4d6f854aec90b6a048c164fc2ff0279d93a68d2d57c56` | `8aead99da8f59fb36839771da7f70526b6fb95564f2c76e1afd916acbc865e64` |
| `linux-x64` asset / archive sha256 | `fx-linux-x86_64.tar.gz` / `20bd61ac3d0558344d540f114d05088fc9f9f4cfeacfed394e785c9ac5af684a` | `fx-0.0.20-x86_64-unknown-linux-musl.tar.xz` / `92a854f4f83cddaa97de02d38fcb4e82d35dc0c319db57324c26e90e0b276d38` |
| `linux-x64` binary sha256 | `8856f021ef2800962296f8771951b0582644b57d58dc7d32d4df8d0d2c66572d` | `329701abb6f82df8f4ceae04ec6f58a1903b045e19a76385c295e9938c80d30e` |
| `x86_64-apple-darwin` asset / archive sha256 | `fx-macos-x86_64.tar.gz` / `d79075bcc168e15dcb79463dd4b067e1202809f927507f36f980a57962f76ec6` | removed (not published) |

Linux shells remain `/bin/bash` (`darwin-arm64` `/bin/sh`): the fork inherits the upstream
busybox ash snapshot defect on Alpine. `FX_WORKER_TARGETS`, `experiment/fx/pin.json` and
`tools/sync/build.pin.json` carry the digests above; `tools/policy/policy.generated.json` was
updated to the same target digests (the generator write gate was held by the main worktree's
policy claim; `node tools/policy/generate.ts --check` passes on the updated projection).

## Installer and spike adaptation

- `tools/sync/sync_app_tools.xsh`: fx assets are now `fx-0.0.20-<triple>.tar.xz` from
  `laputa-systems/fx`; release fallback uses the `release-` tag prefix; unpinned fallback reads
  `SHA256SUMS` because the fork release publishes no per-asset `.sha256`; the archive member is
  `<archive stem>/bin/fx` (with `LICENSE` and `THIRD_PARTY_NOTICES.md` alongside in the top
  directory). Checksum validation, refusal/unchecked behavior, settings merge, Darwin
  `codesign --verify --strict` before install, launcher path `~/.local/bin/fx`, and ownership
  records are unchanged.
- `tools/pi-subagent-bridge/experiment/fx/setup.xsh`: validates the fork tag/asset shape,
  fetches from `laputa-systems/fx`, serves `SHA256SUMS`, and extracts the `.tar.xz` member
  `<stem>/bin/fx`. Its buildlib library-lock parse now accepts the `archive` row used since
  `537473e8` (a pre-existing break unrelated to FX; the `wheel|archive` row is checked against
  the same SHA-256).
- `tools/sync/test_xsh_tools_harness_b.xsh`: fixtures build fork-layout `.tar.xz` archives and
  serve `SHA256SUMS`; FX fixture expectations were re-recorded. The upstream-shape supervisor
  accounting tests in `tools/pi-subagent-bridge/test/fx.test.ts` remain unchanged.

## Verification

All commands ran in worktree `/Users/josh/usr/.work/wt/usr-fx-adopt` (branch
`lane/usr-fx-adopt-fork`, base `54c81e1a`).

| Check | Result |
| --- | --- |
| `npm run typecheck` | exit 0 |
| `env -u USR_NATIVE_PARENT npm run test:fx` | exit 0, 51/51 tests passed (including concordance `FX qualification pin matches the installer build pin` and the upstream/fork supervisor usage tests) |
| `node tools/policy/generate.ts --check` | exit 0 |
| `node --experimental-strip-types --test tools/policy/generate.test.ts tools/policy/capabilities.test.ts tools/policy/toggle-pi-subagent-bridge.test.ts tools/policy/toggle-pi-code-mode.test.ts tools/policy/claim.test.ts` | exit 0, 61/61 tests passed |
| `TMPDIR=$PWD/.work/tmp sh tools/sync/fixtures/update test_xsh_tools_harness_b <5 FX cases>` | exit 0, rewrote five FX fixture files after passing replay |
| `TMPDIR=$PWD/.work/tmp sh tools/sync/run-xsh.sh test_xsh_tools_harness_b` | exit 0, 26 cases passed on darwin-arm64 (the Linux-only set-group-ID case is excluded on macOS and its fixture records only mode `0o2700`, unaffected) |
| `sh tools/xsh-fs-lint/check.sh` | exit 0 |
| `TMPDIR=$PWD/.work/tmp sh tools/pi-subagent-bridge/experiment/fx/run-xsh.sh node-mirror-test.xsh` | exit 0 |
| `env -u USR_NATIVE_PARENT TMPDIR=$PWD/.work/tmp node tools/pi-subagent-bridge/experiment/fx/spike.mjs --setup` | exit 0, installed `088d22ce...` with record `release-5c344...:44df672a...` |

Scratch-home install smoke (real pinned release from GitHub, disposable home under
`.work/tmp/fx-install-smoke/home`, never real `HOME`):

```sh
env -i PATH="$PATH" HOME="$scratch/home" TARGET="$scratch/home" TMPDIR="$scratch/tmp" \
  XDG_STATE_HOME="$scratch/home/.local/state" XDG_DATA_HOME="$scratch/home/.local/share" \
  XDG_CACHE_HOME="$scratch/home/.cache" SYNC_XSH_CACHE="$scratch/xsh-cache" \
  SYNC_VERBOSE=1 sh sync tools fx --json
```

- Exit 0; report `tool:fx` state `applied`; stderr
  `↓ Downloading fx release-5c344d9a264d415147260e62868f3bed5cb5f0e3 (aarch64-apple-darwin) ...`.
- Installed `$scratch/home/.local/bin/fx` mode `0711`, size 15,255,344 bytes, sha256
  `088d22ce3fd2491be7087876bdfc80cc41654a188a6e38b1f5562ad873b12d90` == pin; record
  `release-5c344d9a264d415147260e62868f3bed5cb5f0e3:44df672a8da4929b959f4e3fd71a8138373137e75b4595b75676cbfc2d41a054`.
- `fx --version` printed `0.0.20` (exit 0); `codesign --verify --strict --verbose=2` reported
  valid on disk and satisfies its Designated Requirement.
- `~/.fx/settings.json` mode `0600` merged the tracked `tools/sync/fx-settings.json` shape:
  provider `opencode-go`, model `deepseek-v4.1-flash`, effort `high`, permission mode `auto`,
  `auto_upgrade: false`, `session_titles: false`, and command auth under
  `providers.opencode-go`.

## Rollback

Previous pins are recorded in the old-to-new table above. One-line rollback:

```sh
git revert 3dd8dc034cfdb4340f6ddc31bebe8dc55838f3eb
```

That restores the upstream `vercel-labs/fx` `v0.0.20` installer pin (including
`fx-macos-aarch64.tar.gz`, `fx-linux-aarch64.tar.gz`, `fx-linux-x86_64.tar.gz` and the
unused `fx-macos-x86_64.tar.gz` entry), the upstream qualification pin
(`1da8221c...`, binary digests `76a25949...`, `7fc84ae3...`, `8856f021...`), the policy target
digests, the generated policy projection, and the FX fixtures. The `setup.xsh` library-lock
`wheel|archive` fix would be reverted with it; if only the FX pin needs rolling back while
keeping that fix, revert the pin files to the table values instead.
