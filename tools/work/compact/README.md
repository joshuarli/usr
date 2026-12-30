# Compact ticket query pilot

`tools/work/work snapshot-v2 [--source REPO REVISION] DIR [DEP-DIR...]`
emits the [frozen v2 snapshot](https://github.com/laputa-systems/stuff/blob/360d10bc581816a10a77e86434c192713cbcb0bf/docs/work-tracking.md#compact-snapshot-contract-for-the-next-read-only-pilot).
It resolves legacy and compact tickets in the same graph. `snapshot` still
emits v1 for legacy inputs and refuses compact records. A caller using
`--source` supplies the primary repo and revision of an already verified export.
The reader checks their syntax and agreement with any existing project record.
The snapshot does not authenticate a checkout or establish dependency freshness
or dispatch authority.

The [standalone records](standalone) preserve the bytes from the disposable
one-file proof. The fixture Git commit is
[reconstructed by the check](check.sh) and [pinned here](source-revision.txt).
Its [raw v2 snapshot](standalone-v2.json) shows both a title-only capture in
triage and a standalone scoped ticket in Ready. Both have null campaign and
priority. Empty gate lists carry no verification claim. Ownership is absent.
The separate [named-campaign snapshot](named-shadow-v2.json) comes from the
[corrected XSH preparation shadow](https://github.com/joshuarli/usr/blob/250509a03c952c6541e16e5031810f09ae3b7ec8/tools/work/shadow/README.md).
Its five named rows retain the legacy priorities, readiness and reasons.

Compact open, cancelled and done records can be queried. Compact accepted records
remain outside this pilot because their embedded receipts lack an independent
locked claim. Legacy accepted records retain the existing checks.

For a compact catalog, pass the same explicit `--source REPO REVISION` to
`ready` or `show ID` before the directory. Their output shapes match the
existing read API. The source pin must agree with any project record.
Without that option, `ready` and `show` retain their v1 behavior.

```sh
revision=$(cat tools/work/compact/source-revision.txt)
tools/work/work ready --source fixture/usr "$revision" tools/work/compact/standalone
tools/work/work show WRK-1 --source fixture/usr "$revision" tools/work/compact/standalone
```

## Replay

Use Git, `jq` and the verified Linux x86-64 binary in
[`bootstrap/xsh-runtime.lock`](../../../bootstrap/xsh-runtime.lock).
The standalone run needs no network.

```sh
export WORK_XSH=/absolute/path/to/verified/xsh
sh tools/work/compact/check.sh
```

For the independent named-campaign replay, follow the pinned shadow instructions
above and pass its corrected records directory to the same check.

```sh
sh tools/work/compact/check.sh "$shadow_output/corrected/records"
```

The checks compare two standalone runs against the raw snapshot, confirm
mixed-format edges in both directions and refuse lossy v1 conversion. They
also refuse a mismatched source pin, a missing project identity, duplicate
ticket identities and JSON keys, unknown fields and versions, a traversal
scope, stored null campaign fields, embedded acceptance without an independent
claim, and a mixed-format dependency cycle. The optional run compares the named
shadow against its raw snapshot and compares v1 and v2 after removing only the
schema label.
