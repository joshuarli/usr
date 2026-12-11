# Checkout-local work pilot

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
`5cafd2c0ba162a51e526c248c71a4af969303784` from `bootstrap/xsh-runtime.lock`.
The v1 outputs matched the [original reader](https://github.com/joshuarli/usr/commit/0d97ca9eef521208d5e2a9eba1a75391faea5042).

Production adoption still requires a fresh owner-approved migration, explicit
evidence for historical acceptance, and a single-writer and rollback plan.
Cross-repository dispatch requires verified dependency revisions. Until those
gates clear, use these reports for inspection and keep the existing tracker
authoritative.

## File a title in scratch

`capture TITLE` is a Linux-only trial that requires an explicit
`WORK_SCRATCH_CATALOG` directory strictly below this checkout's
`.work/tmp/work-capture/`. Use its physical absolute path. The launcher
refuses symlinks and path aliases. Its `records/` child must contain a valid
`project.json` and may contain the existing reader's other records. Run
`sh dotfiles/scratch-check.sh` to prepare the checkout scratch area, then
create a real `.work/tmp/work-capture/` directory.

```sh
scratch=$(mktemp -d "$(pwd -P)/.work/tmp/work-capture/catalog.XXXXXX")
mkdir "$scratch/records"
cp tools/work/fixtures/project.json "$scratch/records/"
WORK_SCRATCH_CATALOG="$scratch" tools/work/work capture 'A title is enough'
tools/work/work snapshot-v2 "$scratch/records"
```

The command buffers the new record and releases the directory lock before
writing the receipt to stdout. It stores a project-local
random ID and leaves the ticket open and untriaged. A bounded Linux directory
lock on the existing scratch directory serializes local captures without a
lock file or ID counter. A non-replacing rename publishes the complete file,
and both the file and the destination directory are synchronized. Use a stable
local filesystem and a scratch catalog without other editors. The declared
snapshot revision identifies the scratch input baseline.

An interruption before publication leaves the catalog intact. A kill can leave
a private staging directory outside `records/` that is safe to discard with
the scratch catalog. If stdout fails after publication, capture exits nonzero
and tells you to inspect the snapshot before retrying. Equal titles are allowed
and each successful capture creates a distinct record. Compare ticket IDs with
a prior snapshot when one is available.

Live adoption still needs an approved cohort, authoritative repo identity and
fresh source manifest, an authorized single writer, and an exercised restore
to the verified legacy starting point. Scratch capture grants no approval to
close tickets or hand work to a worker.

## Checks

Run the CLI controls on Linux with the locked XSH runtime and `jq`. Use `xsht` from the same XSH release for source checks.

```sh
xsht check tools/work/work.xsh
xsht fmt --check tools/work/work.xsh
xsht lint --runless tools/work/work.xsh
timeout 20s sh tools/work/check.sh
timeout 20s sh tools/work/compact/check.sh
timeout 30s sh tools/work/capture-check.sh
```

The capture check also needs Linux `flock` and `strace`. It exercises scratch
path aliases, concurrent writers, blocked or failed stdout, process-kill
visibility before publication and on either side of directory sync, and
restoration from the untouched v1 fixture.
