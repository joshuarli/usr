# Read-only work pilot

Use the already verified XSH executable from [the usr runtime lock](../../bootstrap/xsh-runtime.lock). Run these commands from the checkout root.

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

A directory contains one version-1 JSON object per file. `project.json` declares the repository, snapshot revision, and available capabilities. The pilot reads campaign, ticket, gate, and evidence records alongside the project file. File names carry no identity. The fixtures give the exact field shapes. Invalid records, duplicate identities, and cycles exit with status 1 and no JSON. A valid snapshot can contain blockers. The pilot reads up to 1,024 entries per project and 64 KiB per record.

Ticket IDs follow `todo` and scope paths are relative to the owning repository. A campaign's required ticket list makes a missing required record an invalid input. Its `gate_ids` name campaign-level checks. Each ticket separately names the gates required for its acceptance. A new open ticket can be ready before any of its gates have run. Pausing or retiring a campaign holds open work. A valid historical acceptance still satisfies dependencies.

A closed ticket may be cancelled or assert acceptance. To substantiate acceptance, every declared prerequisite must be accepted, and each required gate target must have exactly one passing cited receipt. The receipt must match the ticket and gate IDs, claimed source revision and locked input digest, exact set of scope paths, target, and declared tool identity. The claimed source revision can precede the catalog revision. The fixture declares the locked digest and the inert evidence reference. The reader compares those declarations without fetching artifacts or hashing a checkout.

## Propose acceptance

`tools/work/work propose-accept REQUEST DIR [DEP-DIR...]` reads a JSON request
outside the record directory. Use it with inert fixture evidence. The request
supplies the ticket `ref`, its exact `scope` path set, `expected_sha256` of the
entire current ticket file, and an `acceptance` object with
`source_revision`, `input_digest`, and `evidence_ids`. The proposed source is
explicit and may differ from the catalog revision. The current named gates
provide the required target and tool identities. At least one named gate is
required for this pilot.

For an open and ready ticket, the command reuses the reader's dependency,
campaign, and receipt checks. Every target of every ticket gate requires an
exact passing receipt. Outcome `proposed` returns the one replacement ticket
under `proposed` and its observed `prior` identity. That identity contains the
ticket reference, catalog revision, file name relative to `DIR`, and SHA-256
of the exact bytes parsed. The command emits the plan on stdout and changes
no files.

Repeating an unchanged request produces identical output. A request with a
stale fingerprint exits 1 even after a simulated application. With the
current fingerprint and the same independently validated acceptance, the
outcome is `already-accepted` and `proposed` is null. This recognizes valid
historical evidence even if its campaign later pauses. Refusals emit a
diagnostic on stderr and no plan.

The plan validates fixture declarations and carries no authority to apply a
transition. Before a real writer can use this design, the owner must ratify
a fresh-revision manifest with durable ownership, verified evidence provenance,
and a single-writer and rollback boundary. That writer must revalidate the
catalog and recheck the prior file identity and digest inside its protected
write boundary.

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

## Checks

Run the CLI controls on Linux with the locked XSH runtime and `jq`. Use `xsht` from the same XSH release for source checks.

```sh
xsht check tools/work/work.xsh
xsht fmt --check tools/work/work.xsh
xsht lint --runless tools/work/work.xsh
timeout 20s sh tools/work/check.sh
```
