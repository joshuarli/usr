# usr-hook rollout evidence — 2026-12-16

Host: `Darwin arm64` (`sentry`), macOS `27.2.1`. Recorded 2026-12-16 20:46 PST at
base revision `9e3a8043543a71d3d92e3feb3d31cd324b689a11` on `lane/usr-reconcile-dec16`.
No `sh sync` or host mutation ran in this audit.

This record separates three claims that are easy to conflate: the release is published,
the pinned release is installed on this host, and the release test and drift check qualify
the release pin. Only the first two states and the narrow third state below are established.

## PUBLISHED — yes

- Repository: `joshuarli/usr`. Release tag:
  `usr-hook-release-b7d45436297b8e91115628ef29d42f96de222bfe` (prerelease).
- GitHub release published 2026-12-17T03:49:54Z UTC (2026-12-16 19:49 PST) from commit
  `b7d45436297b8e91115628ef29d42f96de222bfe`.
- Workflow run [49969542425](https://github.com/joshuarli/usr/actions/runs/49969542425):
  conclusion `success`. Jobs: `Require green CI`, `Build (aarch64-unknown-linux-musl)`,
  `Build (aarch64-apple-darwin)`, `Build (x86_64-unknown-linux-musl)` and
  `Create pre-release` all completed `success`.
- Assets from the release's `SHA256SUMS` (the `SHA256SUMS` asset itself is 320 bytes,
  GitHub API digest `sha256:a423d2c9dc3c3047a8c5431e7b995e3c79b66337a680a440114db08bf38f9e84`):

| Asset | Bytes | SHA-256 |
| --- | ---: | --- |
| `usr-hook-aarch64-apple-darwin.tar.xz` | 364860 | `9959a3ddb53fbec1b5ddf05f26857a8512f9b3df9128ccc639b353031fc94303` |
| `usr-hook-aarch64-unknown-linux-musl.tar.xz` | 343696 | `4ad21734fa21f3af09421a48ddef1316b85013569ba50f717207f28d31cd11f8` |
| `usr-hook-x86_64-unknown-linux-musl.tar.xz` | 393988 | `f8933beedd5b41b3578cf3d7959bfab4e65ceab7eb18c692eeb202ef0f584eaa` |

- Independent download of `usr-hook-aarch64-apple-darwin.tar.xz` to `.work/tmp` gave
  364860 bytes and SHA-256 `9959a3ddb53fbec1b5ddf05f26857a8512f9b3df9128ccc639b353031fc94303`,
  matching `SHA256SUMS` and the pin. The two Linux assets were not independently downloaded
  in this audit; their sizes and digests match both the release API metadata and the pin.
- The pin landed in commit `9e3a8043543a71d3d92e3feb3d31cd324b689a11` (2026-12-16 19:56:48
  -0800, `docs(sync): pin usr-hook release b7d45436 and fix net.request method`).
  `tools/sync/usr-hook.pin.json` records schema 1, repository `joshuarli/usr`, that tag,
  and the same names, sizes and SHA-256 digests for all three targets.

## INSTALLED — not the pinned release on this host

The host currently has the previous release installed, not `b7d45436`:

- `~/.local/bin/usr-hook` is a symlink to
  `~/.local/share/buildlib/cache/usr-hook/c409e64c7ad676c30efa4ce243e3e78fb3453cc96447dac2e1a294b3915a548d/usr-hook`.
- `~/.local/state/dl/usr-hook` contains
  `c409e64c7ad676c30efa4ce243e3e78fb3453cc96447dac2e1a294b3915a548d`.
- `c409e64c...` is the `aarch64-apple-darwin` asset digest of the previous release
  `usr-hook-release-8db30b5695a7476c5ce2a3925bbcadadd8158b08` (size 363792), whereas the
  current pin expects `9959a3ddb53fbec1b5ddf05f26857a8512f9b3df9128ccc639b353031fc94303`
  (size 364860).
- Installed payload: `usr-hook` 983792 bytes, SHA-256
  `0c7239cee72b63353a576c54406bc8003e3d09549a14ad14c5417c7585b1b935`, mode `755`,
  mtime 2026-12-12 16:58:48 PST; `THIRD-PARTY-NOTICES.txt` 29232 bytes, same mtime.
  `usr-hook --version` prints `usr-hook 0.1.0` (same version string as the pinned release,
  so version alone does not distinguish the generations). The state record and symlink also
  carry the 2026-12-12 16:58 timestamps.

So the host is installed with the older `8db30b56` release and has not applied the pinned
`b7d45436` release. No `sh sync` was run during this audit.

## QUALIFIED — release pin tests and drift pass; host install and runtime behavior unproven

At the pinned revision with these documentation/TODO edits only:

```sh
TMPDIR="$PWD/.work/tmp" sh tools/sync/usr-hook-release.sh --test
# exit 0; 13 cases passed
```

All 13 cases passed: `well-formed-pin-has-no-problem`, `each-malformed-pin-is-named`,
`read-pin-distinguishes-absent-from-unreadable`, `build-pin-pins-every-target-from-the-release-sums`,
`build-pin-rejects-incomplete-or-malformed-releases`, `an-unchanged-tree-has-no-drift`,
`unrelated-changes-do-not-drift`, `each-release-input-drifts-when-it-changes`,
`uncommitted-and-new-files-drift`, `a-commit-outside-local-history-is-unknown`,
`the-pinned-release-commit-has-the-same-hook-sources-as-the-working-tree`,
`release-inputs-exist` and `the-workflow-builds-and-publishes-every-pinned-target`.

Drift check:

```sh
sh tools/sync/usr-hook-release.sh drift
# exit 0; no output
```

An empty result means every path in `tools/sync/usr-hook-release-inputs.txt` matches commit
`b7d45436`; it ignores unrelated docs/TODO changes and inspects the working tree, not the
installed binary.

What the 13 cases establish:

- Pin validation accepts the committed pin shape and rejects named schema, key, tag,
  repository, target, asset-name, size, digest and asset-field defects, and distinguishes
  an absent pin from an unreadable or invalid one.
- `build_pin` on `SHA256SUMS` plus asset sizes renders exactly the committed pin and rejects
  missing assets, missing sizes, malformed/duplicate lines and bad tags.
- Drift detection on Git fixtures detects unchanged and unrelated-only trees as clean,
  flags changed and reverted release inputs and uncommitted/new input files, treats an
  unknown commit as unknown and rejects a non-release tag.
- The committed pin's release commit (`b7d45436`) has the same hook source inputs as the
  working tree, and every declared release input exists.
- The release workflow text contains all three target triples and the dispatch, tag,
  `SHA256SUMS`, `--prerelease`, asset naming, `--bin usr-hook` and `--locked` strings.

What it does not establish:

- It does not download or inspect release assets, verify their bytes, or parse their
  archives; the independent macOS asset digest check above was a separate manual check.
- It does not verify the workflow run, GitHub release or asset metadata; the run and asset
  checks above came from the GitHub API.
- It does not prove the installed host binary matches the pin (the opposite is recorded
  above), run `usr-hook --version`, or exercise hook behavior or fallback behavior.
- It does not run `sh sync tools usr-hook`, install/upgrade/retire/uninstall, or a
  scratch-home end-to-end install.
- The workflow check is textual presence, not execution. `pin` against live GitHub was not
  rerun here; the pin was already landed at `9e3a8043` and matches the checked assets.

## What remains to claim "installed"

The owner must run `sh sync` (or `sh sync tools usr-hook`) on this host to install the
pinned `b7d45436` release. After that, the installed launcher, state record and payload
digest should match the pinned `aarch64-apple-darwin` asset `9959a3dd...`, ideally with a
scratch-home `sh sync tools usr-hook` qualification first. Until then, only the release is
published and pinned; the host remains on the older `8db30b56` binary.
