# Work records and ticket intake

Use the already verified XSH executable from [the usr runtime lock](../../bootstrap/xsh-runtime.lock). Run these commands from the checkout root. The launcher is checkout-local.

```sh
export WORK_XSH=/absolute/path/to/verified/xsh
tools/work/work validate tools/work/fixtures
tools/work/work snapshot tools/work/fixtures
tools/work/work ready tools/work/fixtures
tools/work/work show WRK-7 tools/work/fixtures
```

`validate` checks the records and graph and emits no output on success. `snapshot` returns the complete fleet envelope for the primary project. `ready` returns a local projection with `repo`, `revision`, and ready `tickets`. `show` returns a worker packet with one ticket, its direct prerequisites and computed acceptance, campaign and gate definitions, required capabilities, and cited evidence. An absent prerequisite has a null row. Additional directories passed after the primary directory supply dependency projects. The reader uses their declared repository keys, with the same case-insensitive lookup as `todo`. It reports an unavailable repository separately from a missing ticket in a supplied repository.

The launcher reads only the supplied local directories with the XSH prepared cache disabled. Use fixture directories or stable exports as input. A snapshot revision is the input catalog's declared Git revision.

## Records

A directory contains one JSON object per file. The default query format reads version-1 records. `project.json` declares the repository, snapshot revision, and available capabilities. The pilot reads campaign, ticket, gate, and evidence records alongside the project file. File names carry no identity. The fixtures give the exact field shapes. Invalid records, duplicate identities, and cycles exit with status 1 and no JSON. A valid snapshot can contain blockers. The pilot reads up to 1,024 entries per project and 64 KiB per record.

Ticket IDs follow `todo` and scope paths are relative to the owning repository. A campaign's required ticket list makes a missing required record an invalid input. Its `gate_ids` name campaign-level checks. Each ticket separately names the gates required for its acceptance. A new open ticket can be ready before any of its gates have run. Pausing or retiring a campaign holds open work. A valid historical acceptance still satisfies dependencies.

A closed ticket may be cancelled or assert acceptance. To substantiate acceptance, every declared prerequisite must be accepted, and each required gate target must have exactly one passing cited receipt. The receipt must match the ticket and gate IDs, claimed source revision and locked input digest, exact set of scope paths, target, and declared tool identity. The claimed source revision can precede the catalog revision. The fixture declares the locked digest and the inert evidence reference. The reader compares those declarations without fetching artifacts or hashing a checkout.

## Snapshot

The `work-snapshot/1` envelope and row fields follow the [frozen Stuff pilot contract](https://github.com/laputa-systems/stuff/blob/6fbd4f8868835a4cdd9a41f3ad9986a158aaf90b/docs/work-tracking.md#pilot-contract-local-reader-and-fleet-consumer). Ticket IDs are sorted lexically. Readiness has a `status` and a `reasons` array. Each reason has a `code` and a ticket `ref`. Dependency reasons name the prerequisite. Other reasons name the row's ticket.

| Condition | Reason codes |
| --- | --- |
| Prerequisite | `dependency-missing`, `dependency-unavailable`, `dependency-unaccepted` |
| Campaign | `campaign-missing`, `campaign-scope`, `campaign-paused`, `campaign-retired` |
| Gate or execution capability | `gate-missing`, `gate-scope`, `capability-unavailable` |
| Acceptance evidence | `evidence-missing`, `evidence-stale`, `evidence-ambiguous`, `evidence-not-passing` |
| Already closed | `ticket-closed` |

Cycles invalidate the input with a `dependency-cycle` diagnostic. For the eight inert tickets, `WRK-1` and `WRK-7` are ready. `WRK-7` depends on the accepted `WRK-6`, whose source revision differs from the catalog revision. `WRK-2`, `WRK-3`, `WRK-5`, and `WRK-8` each have a different blocker, and `WRK-4` is held by its paused campaign.

## Compact queries

Version-2 tickets can carry `problem`, `recommendation` and a `done_when` list. Each note is one line of at most 2,000 bytes, and `show` includes the ones a ticket has. Snapshots omit them.

A ticket that waits for hardware or an outside party names it in `capabilities`, such as `macos-host`, and stays blocked until an edit removes it. Owner approvals belong in `decision_ids` instead.

An ordinary ticket closes as `done`. Its `completion` names the commit that did the work and says what was checked:

```sh
$WORK_XSH tools/work/intake.xsh -- git close "$PWD" OWNER/REPO "$(git rev-parse HEAD)" WRK-1 FINGERPRINT \
  '{"revision":"FULL-COMMIT-ID","verified":"make test passes"}'
```

Intake checks the commit; the reader sees only the record, so a consumer that accepts hand-edited records must check the commit itself. The ticket must be ready, and the commit must be in the checkout's history and change a path in the ticket's scope. A done ticket satisfies its dependents. It has no gates or owner decisions, because those need their own proof; intake refuses to remove either from a ticket. If a dependent needs stronger proof, put a gate on the ticket instead. `resume` reopens a done or cancelled ticket.

Use [the compact replay](compact/README.md) for version-2 tickets. A title-only
ticket appears as `not-eligible` with its own ref and the `untriaged` reason.
A scoped standalone ticket can be ready with null campaign and priority. The
reader shares the same resolver for both versions.

The Stuff consumer merged at
[`f10066d6`](https://github.com/laputa-systems/stuff/commit/f10066d635c4b90bf4fc66e77383280524b0b005).
Its [native Linux ARM64 lint run](https://github.com/laputa-systems/stuff/actions/runs/48869541760/job/150282033339)
built XSH/XSHT `30a551d1192466e874a650caff8c5e89e2f07189` and checked the two raw v2 exports from usr
[`861ae6b7`](https://github.com/joshuarli/usr/commit/861ae6b7ecca226b0763070b88682b7322a8670d).
The usr launcher was checked locally on Linux x86-64 with XSH/XSHT
`a9b1734fa817c90c79a9cfc93c350408751c9e1e` from `bootstrap/xsh-runtime.lock`
(pinned in `16a21aef`).
The v1 outputs matched the [original reader](https://github.com/joshuarli/usr/commit/0d97ca9eef521208d5e2a9eba1a75391faea5042).

Production adoption still requires a fresh owner-approved migration, explicit
evidence for historical acceptance, and a single-writer and rollback plan.
Cross-repository dispatch requires verified dependency revisions. Until those
gates clear, use these reports for inspection and keep the existing tracker
authoritative.

## Owner decision inspection

`tools/work/work decisions DIR --source OWNER/REPO REVISION [--authority FILE]`
reads one version-1 record per JSON file. [The inert fixture](decisions/fixture.json)
defines the fields. Decision IDs have the form `WRK-1/name`; blocked references
identify exact tickets and may point to another repository. Several decisions
may block the same ticket. Source revisions are 40 lowercase hexadecimal
characters. Evidence status is `ready`, `pending`, `stale`, or `unavailable`.
A missing prerequisite, cycle, malformed record, duplicate ID, or invalid answer
history invalidates the export. Prerequisites remain unresolved in this reader.

The `work-decisions/1` output sorts rows by ID. Each row contains the record,
`status`, and a SHA-256 `fingerprint` over the compact, sorted-key JSON encoding
of the proposal fields excluding `answers` and `fulfillment`. Status is
`standing-hold`, `waiting-on-evidence`, `owner-action`, `answerable-now`, or
`resolved`. These are inspection results: the supplied source revision and
evidence statuses are declarations, not authenticated or freshness-checked
facts. The caller must independently bind them to trusted input. Empty or
inaccessible directories fail.

`tools/work/work decision answer DIR ID OPTION --source OWNER/REPO REVISION`
prints a `work-answer-proposal/1` with the source revision, option, proposal
fingerprint and `authority: "none"`. It writes nothing and does not answer a
decision, release a blocker, or execute an action. `fulfillment` is separate and
untouched by answers.

### Authenticated owner answers

Without `--authority`, any non-empty `answers` invalidates the decision
directory, as does a plain-string or otherwise malformed answer entry. Legacy
plain-string answers are never silently dropped: a record carrying one stays
invalid until the owner re-records its answers as signed entries.

`--authority FILE` names a strict JSON authority record kept beside the reader
pin:

```json
{"version":1,"schema":"work-authority/1","key":"p256","public_key":"<130 lowercase hex>","fingerprint":"<64 lowercase hex>","provenance":"<owner direction>"}
```

`public_key` is the 65-byte X9.62 uncompressed P-256 point (`04` plus 128 hex
digits). `fingerprint` is the SHA-256 hex of the compact, sorted-key JSON of
`{version, schema, key, public_key, provenance}`. Unknown fields, schemas, key
types, or a fingerprint mismatch invalidate the whole command. The fingerprint
detects edits to the other record fields; it is not a signature over the record.

Each entry in `answers` has this strict shape:

```json
{"option":"small","text":"approved","at":"2027-01-01T00:00:00Z","revision":"<40 lowercase hex>","fingerprint":"<64 lowercase hex>","previous":"","signature":"<lowercase hex DER>"}
```

`at` is an RFC 3339 timestamp. `revision` is the source revision the owner
reviewed and is part of the signed payload; it need not equal the `--source`
revision supplied when reading, because the answer is signed before the commit
that contains it. Content staleness is detected by `fingerprint`, not by the
revision field. The signature is an ASN.1 DER ECDSA P-256 signature over the
SHA-256 of the canonical payload, hex encoded; verification accepts any valid
DER signature and requires no canonical low-S form. The canonical payload joins
these lines verbatim with `\n`:

```
work-answer/1
<repo>
<decision id>
<revision>
<fingerprint>
<option>
<text>
<at>
<previous>
```

Fields are substituted literally: the first answer's empty `previous` leaves the
payload ending with the newline after `<at>`. Each later answer sets `previous`
to the SHA-256 hex of the compact, sorted-key JSON encoding of the previous
answer entry exactly as printed by the answer writer
(`{"at":...,"fingerprint":...,"option":...,"previous":...,"revision":...,"signature":...,"text":...}`).
Every answer in the record must chain from the first and verify under the
authority key with an option in the record's options; any malformed, unsigned,
badly signed, out-of-chain, or unknown-option entry invalidates the directory.

A decision has status `resolved` only when its last answer is valid and binds
the current proposal `fingerprint`. A validly signed stale answer whose
`fingerprint` differs from the current proposal fingerprint (the record was
edited after the answer) does not resolve: the decision falls back to its
normal computed status, such as `answerable-now`, so the owner is re-asked and
the ticket stays blocked. The older answers remain in the row's `answers`.

To sign an answer, run:

```sh
tools/work/work answer sign DIR ID OPTION --source OWNER/REPO REVISION \
  --text TEXT --at RFC3339 --key FILE [--previous HEX] [--authority FILE]
```

The command validates that the decision is answerable and the option exists,
reads a 32-byte P-256 secret scalar as one 64-digit lowercase hex line from
`FILE` (never store it in the repository or CI), signs the canonical payload,
and prints the answer entry JSON for the owner to paste into the record's
`answers` array and commit. It writes nothing. Re-answering a record that already
contains answers needs `--authority FILE` so the existing chain validates.
`--previous` carries the previous entry digest. `--authority FILE` may also be
supplied to `decisions` and `decision answer`.

The owner generates a key pair outside the repository; for example, derive the
public point and authority fingerprint from a 32-byte secret with the verified
XSH runtime:

```sh
cat >owner-key.xsh <<'EOF'
let secret = random.secure_bytes(32)?
print f"secret={secret.hex()}"
let public = crypto.p256_public(secret)?.hex()
let fields: Map[Str, Any] = {version: 1, schema: "work-authority/1", key: "p256",
  public_key: public, provenance: "<owner direction>"}
print f"public_key={public}"
print f"fingerprint={hash.sha256(bytes.from_text(json.encode(fields)?)).hex()}"
EOF
"$WORK_XSH" owner-key.xsh
```

Compact tickets may declare `decision_ids`. Each declared ID blocks the ticket
even when no decision directory is supplied. With `snapshot-v2 --source REPO
REVISION DIR --decisions DECISION-DIR [--authority FILE]`, the
`work-snapshot/3` projection expands each gate to a reason with `decision_id`
and the proposal `fingerprint`. The codes distinguish `owner-decision`,
`owner-action`, `owner-evidence`, and `owner-hold`, plus a missing decision or a
decision whose blocked references do not include the ticket. A decision with
status `resolved` produces no gate reason, so a ticket whose only blocker was
that decision becomes `ready`; any other blocker or dependency still blocks.
Ordinary reasons have null decision fields. Ungated v1 and v2 snapshots keep
their existing bytes.

When tracked work gains or changes an owner decision, owner-only action, or
standing hold, reference its canonical blocker record from the affected work.
If the record or tracker is unavailable, preserve and report the blocker.

## Checks

Run the CLI controls on Linux with the locked XSH runtime and `jq`. Use `xsht` from the same XSH release for source checks.

```sh
xsht check tools/work/work.xsh
xsht check tools/work/decisions_test.xsh
xsht lint --runless tools/work/work.xsh
timeout 20s sh tools/work/check.sh
timeout 20s sh tools/work/compact/check.sh
```

## Ticket intake

For a Git checkout, use `git` mode with its absolute physical root, GitHub
repository identity and exact HEAD. The checkout's `work/tickets` and
`work/decisions` inputs must be clean. Commit each change before the next
operation. For example:

```sh
"$WORK_XSH" tools/work/intake.xsh -- git capture /path/to/checkout OWNER/REPO HEAD PREFIX - '{"title":"Investigate"}'
"$WORK_XSH" tools/work/intake.xsh -- git triage /path/to/checkout OWNER/REPO HEAD ID FINGERPRINT '{"scope":["src/file"],"priority":"P1"}'
"$WORK_XSH" tools/work/intake.xsh -- git cancel /path/to/checkout OWNER/REPO HEAD ID FINGERPRINT '{}'
"$WORK_XSH" tools/work/intake.xsh -- git resume /path/to/checkout OWNER/REPO HEAD ID FINGERPRINT '{}'
```

Substitute the full commit ID for `HEAD`. Git mode checks the root, GitHub
origin, revision and clean inputs under the writer lock and again before
publication. It rejects symlinked roots and work directories. `triage` and
`edit` accept `title`, `scope`, `priority`, `campaign`, `gate_ids`,
`depends_on`, and `decision_ids`; references to campaigns, gates and
dependencies require nonempty scope. The reader rejects malformed records,
missing or unavailable references and decisions that do not block the ticket.
Capture creates compact v2 tickets. Git mode also maintains full v1 campaign
tickets in place. It preserves the registered record shape through edits,
cancellation and resumption. Only compact tickets support `decision_ids`.
Intake cannot edit accepted work or write acceptance claims.
Existing decision IDs cannot be removed by intake. Cross-repository dependencies
are unavailable to this single-checkout interface and are rejected.

Capture creates missing work directories and refuses ignored ticket paths.
Git mode uses a per-worktree lock in the Git directory. Use only Git mode
for a live catalog. The lock coordinates writers on this host. External Git commands,
editors or path replacement can race these checks; use a single writer and a
trusted checkout. This operation does not commit, verify acceptance, answer an
owner decision, claim work or grant dispatch. An outdated fingerprint, HEAD or
dirty work input exits 3; other failures exit 1.

The standalone fixture interface remains available:

`intake.xsh` writes compact open and cancelled tickets. It does not accept work,
answer owner decisions, claim work, or grant dispatch. Set `WORK_XSH` to the
verified absolute runtime path and `TMPDIR` to a disposable directory. Invoke:

```sh
"$WORK_XSH" tools/work/intake.xsh -- capture DIR OWNER/REPO REVISION PREFIX - '{"title":"Investigate"}'
"$WORK_XSH" tools/work/intake.xsh -- edit DIR OWNER/REPO REVISION ID FINGERPRINT '{"scope":["src/file"]}'
"$WORK_XSH" tools/work/intake.xsh -- cancel DIR OWNER/REPO REVISION ID FINGERPRINT '{}'
"$WORK_XSH" tools/work/intake.xsh -- resume DIR OWNER/REPO REVISION ID FINGERPRINT '{}'
```

Capture allocates a random stable ID from the supplied prefix. A caller may
instead supply an exact unused ID. Each success prints the ID and SHA-256 of
the new record; pass that fingerprint to the next operation. Standalone edit accepts only
`title` and `scope`; all other fields, including owner gates, are preserved.
An outdated fingerprint exits 3; other failures exit 1.
The complete staged catalog must pass the canonical reader before publication.
Source identity and revision are caller-supplied and are not authenticated by
this command. It never executes ticket metadata.

Writers using this command serialize on a lock beside the canonical directory.
The fingerprint is rechecked under that lock. External editors that ignore the
lock can race the final replacement; this is not a filesystem compare-and-swap
or a multi-machine claim. Capture uses no-replace publication; a crash can leave
a temporary directory and an error after publication can leave the edit applied.
Re-read the catalog before retrying. Git mode uses the same publication and recovery behavior.
Do not cut over a live catalog until the single-writer, recovery and acceptance gates are qualified.

Run the native tests with `sh sync check --only work-intake` from the repository
root. The runner acquires the pinned XSH and XSHT before discovering the suite.
