# XSH preparation shadow

The frozen legacy backlog had 76 open tickets at `Next: 346`. The existing
`todo ready` selected all five tickets below and their TODO records declared no
blockers. Applying the proposed edges in the shadow produced five
`dependency-missing` reasons. Stuff preserved those rows and emitted zero
worker packets. The replay passed and the migration gate requires review.

| Live ticket | Shadow edge | What the frozen sources establish |
| --- | --- | --- |
| XSH-233 | XSH-229 | The roadmap links the prepared cache and the D5 load-time error contract. D5 constrains implementation behavior. The source supplies no ticket prerequisite. |
| XSH-305 | XSH-308 | The roadmap orders lane 87 before lane 89's unit images. That sequence applies to the unit-image approach. The source supplies no hard prerequisite for the ticket as a whole. |
| XSH-310 | XSH-229 | Refused-hit profiling and warm entry parse are follow-ups to the cache work. The source supplies no hard prerequisite. |
| XSH-311 | XSH-246 | The ordered receipt defect was found in the transition journey. The source supplies no hard prerequisite. |
| XSH-319 | XSH-308 | The binding overhead was measured on lane 87's work. The source supplies no hard prerequisite. |

These edges are review proposals. They carry no owner decision and apply only to
this replay. Lane 89's unit-image ownership is reserved on the XSH-305 path.
The XSH-319 binding path overlaps that work and requires coordination.
A missing remote branch supplies no ownership clearance.

All three historical IDs are absent from the frozen TODO. The provenance links
identify landed implementation work. That history supplies neither a typed
acceptance nor a shipping qualification. In particular, XSH-229's shipping
matrix still requires separate native Linux musl and macOS arm64 results.
The counter-gap control demonstrates the difference explicitly: the legacy
reader infers closure below `Next`, and the candidate reports the missing
dependency. Keep the actual backlog and assignment decisions with their owners.
Review each edge and resolve or omit it using explicit evidence.

The [source pins](sources.json) identify the exact XSH, Stuff and usr commits
and input blobs. The [case map](case.json) contains the five scopes, proposed
edges and gate criteria. The [expected reconciliation](expected.json) records
observed legacy results separately from candidate status and projection.
Gate names are descriptive review data. The replay runs the readers without
executing gates or installing an entry point.

## Replay

Use Linux x86-64 with Git, `jq`, Python 3 for the existing legacy oracle, and a
verified executable from the pinned usr runtime lock. Have the commits in
`sources.json` available in the local usr and Stuff repositories. The replay
exports the needed source files at those pins and checks the executable's
size and SHA-256. Supply the XSH TODO exported at the pinned XSH commit.

```sh
scratch=$(mktemp -d)
git -C "$XSH_REPO" show f4656e8e74c97c3d517bb743f34314e5a8d1ee91:TODO.md > "$scratch/TODO.md"
export WORK_XSH=/absolute/path/to/verified/xsh
status=0
sh tools/work/shadow/replay.sh "$scratch/TODO.md" "$STUFF_REPO" "$scratch/replay" || status=$?
test "$status" -eq 1
cmp tools/work/shadow/expected.json "$scratch/replay/reconciliation.json"
```

Exit 1 means the replay matched the expected reconciliation and the migration
still requires review. Setup or replay failures exit 2. `USR_REPO` may point to a
local repository containing the reader commit if it is unavailable in this
checkout. The stale-manifest control verifies that the unchanged Stuff
projector emits no packets when the declared revision differs.
