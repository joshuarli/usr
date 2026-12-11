# XSH preparation shadow

The frozen legacy backlog had 76 open tickets at `Next: 346`. The existing
`todo ready` selected all five tickets below. Their TODO records declared no
blockers. The proposed-edge control produced five `dependency-missing` reasons
and zero Stuff packets. The corrected mapping preserved the open tickets and
removed only those speculative edges. All five became ready with empty reason
lists, and Stuff returned their five query packets. The migration gate remains
at `hold-cutover`.

The [reviewed decision](https://github.com/laputa-systems/stuff/blob/a768ade8666fd62e9aa447cfe378f0de7cdf4b2e/docs/work-tracking.md#first-handoff-proof)
keeps the following relationships in the review map.

| Live ticket | Related reference | What the frozen sources establish |
| --- | --- | --- |
| XSH-233 | XSH-229 | The D5 load-time error contract remains a hard behavior requirement, including catching build errors at the load site with identical diagnostics. The cache lineage supplies no ticket prerequisite. |
| XSH-305 | XSH-308 | Lane 87 precedes Lane 89's unit-image approach. This is method-specific order. The source supplies no hard prerequisite for every remedy to the ticket. |
| XSH-310 | XSH-229 | Refused-hit profiling and warm entry parse are follow-ups to the cache work. The source supplies no hard prerequisite. |
| XSH-311 | XSH-246 | The ordered receipt defect was found in the transition journey. The source supplies no hard prerequisite. |
| XSH-319 | XSH-308 | The binding overhead was measured on lane 87's work. The source supplies no hard prerequisite. |

Every packet is a query result. It grants no permission to dispatch, claim,
or edit a ticket. Lane 89's unit-image reservation still applies to the
XSH-305 path. The overlapping XSH-319 binding path requires coordination.
The reservation stays in the review map and applies without a published branch.

XSH-229, XSH-246, and XSH-308 are absent from the frozen TODO. Their referenced
commits establish implementation provenance. The replay records no acceptance
or passing evidence for them. XSH-229's shipping matrix still requires
separate native Linux musl and macOS arm64 results. In the counter-gap control,
the temporary legacy TODO declares XSH-229 as a dependency of XSH-233.
The legacy reader infers closure below `Next`, and the proposed shadow reports
`dependency-missing` for the same reference.

## Before a real cutover

Represent ownership durably in the owning repository, including Lane 89's
reservation and the exact overlapping scope. That representation carries
ownership information and supplies no lease. Map historical acceptance
explicitly to verified evidence with the source revision, inputs, scope,
and target. Leave unresolved history unresolved.

The next cutover prerequisite is owner approval of a migration manifest at a
fresh, exact XSH revision. It must contain the reviewed ticket mapping, the
durable reservation and acceptance evidence decisions, and name the single
writer and rollback boundary for that revision. Until then, the live backlog
and existing writers retain authority.

## Replay

The [source pins](sources.json) identify the original XSH, Stuff and usr
inputs and the separate design decision. The [case map](case.json) retains
the scopes, original edges, related references, ownership and gate criteria.
The [original receipt](expected.json) and
[corrected receipt](expected-corrected.json) record both arms.

Use Linux x86-64 with Git, `jq`, Python 3 for the existing legacy oracle, and a
verified executable from the pinned usr runtime lock. Have the commits in
`sources.json` available in the local usr and Stuff repositories. The driver
checks source blob identities and the runtime's size and SHA-256. It runs
the unmodified readers without executing gates or installing an entry point.

```sh
scratch=$(mktemp -d)
git -C "$XSH_REPO" show f4656e8e74c97c3d517bb743f34314e5a8d1ee91:TODO.md > "$scratch/TODO.md"
export WORK_XSH=/absolute/path/to/verified/xsh
status=0
sh tools/work/shadow/replay.sh "$scratch/TODO.md" "$STUFF_REPO" "$scratch/replay" || status=$?
test "$status" -eq 1
cmp tools/work/shadow/expected.json "$scratch/replay/proposed/reconciliation.json"
cmp tools/work/shadow/expected-corrected.json "$scratch/replay/corrected/reconciliation.json"
```

Exit 1 means both arms matched their expected receipts and the cutover
requirements remain open. Setup or replay failures exit 2. `USR_REPO` may
point to the local repository containing the reader commit. The stale-manifest
control checks that Stuff emits no packets for a mismatched revision in either
arm, including the corrected arm's five otherwise-ready rows.
