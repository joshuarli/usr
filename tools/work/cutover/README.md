# Single-repository cutover dry run

`work cutover-dry-run MANIFEST SCAN LEGACY-FILE DIR` checks a proposed cutover
against a separately supplied legacy scan and the exact bytes of its source
and candidate catalog. A passing result is `dry-run-checked` with
`authority: none`. It contains a receipt and no dispatch packets. Refusals
exit nonzero and emit a diagnostic. The command reads the supplied files,
runs the existing local graph resolver, and writes its result to stdout. The
manifest is a one-time generated migration artifact. Routine tracking stays
in the flat queue and repository records.

The contract follows the [Stuff shadow and freshness decisions](https://github.com/laputa-systems/stuff/blob/9eb646f1e51e6c74f2ce1d40c83f57e975eeee34/docs/work-tracking.md).
The dry run reuses the reader's ticket scope, readiness, and evidence checks. The `work-snapshot/1` output is the same query interface.

| Input | What the dry run checks |
| --- | --- |
| Legacy source and scan | The manifest and independent scan agree on the owning repository, exact source revision, repository-relative path, and SHA-256. The command hashes the supplied legacy file and the scan bytes. |
| Candidate catalog | The repository and declared revision match the pin. Its SHA-256 is over the compact JSON map of relative filenames to raw file SHA-256 values, sorted by filename and encoded with no trailing newline. The manifest lives outside this directory and the revision it names. |
| Ticket cohort | The scan, manifest and actual catalog contain the same unique repository-scoped IDs. The legacy title and priority carry through. Old absences below `Next` supply no ticket record. |
| Readiness and intent | The manifest matches the native resolver's exact status and reason array, state and resolution. The manifest preserves known ownership intent and reports unknown ownership as pending. Different holders cannot overlap a reserved scope. One cohort review reference covers the manifest and its readiness, lifecycle and ownership deltas. |
| Accepted dispositions | The existing resolver accepts the ticket using its full set of named gates and receipts. Every cited receipt exactly matches the independently checked receipt supplied in the scan. This pilot uses content-addressed `sha256:` references, and rejects bare prose references and unused or duplicate checked receipts. |
| Handoff and rollback | The manifest names one proposed writer. Its rollback trigger is `post-cutover-verification-failed` and identifies the exact verified legacy starting point. |

The cohort review reference has an owning repo, exact revision and relative
file path. The receipt carries it for inspection. Generate the source and
catalog pins, record identities, readiness and receipt inputs from the
verified exports and existing readers. The owner reviews the meaningful
ownership decisions and the single-writer and rollback plan once. The caller must independently verify
that the Git revision identifies the legacy bytes, that the scan is complete
for the approved cohort, and that the review and evidence attestations come
from the responsible parties. The dry run compares the submitted proof and
plan mechanically. It acquires no ownership, lease, writer authority or
rollback capability. Use a previously fetched source revision and its file
or tree. The cutover manifest can be reviewed in a later commit.

## Cross-repository control

The fixture keeps A1's bytes fixed while B changes. B1 has a valid accepted
prerequisite. B2 changes its revision and invalidates that receipt. The normal
reader shows A1 ready with B1 and reports `dependency-unaccepted` when A1 is
resolved afresh with B2, even though the primary snapshot revision stays the
same. The control exercises both a direct edge and an edge reached through an
intermediate local ticket.

The cutover accepts exactly one typed catalog. It refuses every external or
unresolved prerequisite in that catalog before it can emit a passing receipt.
Supplying old A1/B1 readiness alongside B2 also refuses. Cross-repository
dispatch would require verified full dependency revision and snapshot-byte
provenance. The pilot keeps that separate from inspection with v1.

## Reproduce

From the repository root, point `WORK_XSH` at the verified Linux x86-64
executable in the [usr runtime lock](../../../bootstrap/xsh-runtime.lock).
The check builds the inert catalog in scratch, runs the existing `todo`
oracle on [the legacy fixture](legacy.md), checks the inert artifact digest,
and compares repeated results with the [expected receipt](expected.json).

```sh
export WORK_XSH=/absolute/path/to/verified/xsh
timeout 25s sh tools/work/check.sh
timeout 25s sh tools/work/cutover/check.sh
```

[XSH inventory](xsh-inventory.json) records the five prepared-program tickets
from a separate current-ref observation. It preserves Lane 89's reservation
note and marks durable ownership and historical acceptance proof as pending.
It is an inventory and has no manifest, proposed writer, or acceptance claims.

Before a real cutover, the owner must ratify the exact fresh-revision
manifest, including ownership reservations and the explicit evidence decisions,
then authorize one writer and a tested rollback boundary. The writer must
freshly verify the revisions and bytes in that boundary and preserve the
legacy starting point for rollback. Cross-repository closure remains outside
the first cutover.
