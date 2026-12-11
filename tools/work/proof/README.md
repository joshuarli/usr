# Independent proof for compact fixture tickets

This read-only option covers `fixture/usr:WRK-1` on Linux x86-64. The fixture
uses the same `linux-fixture` check that generated the receipt in the original
[one-file close](../everyday/README.md).

```sh
export WORK_XSH=/absolute/path/to/verified/xsh
tools/work/work snapshot-v2 --source fixture/usr "$catalog_commit" \
    --fixture-proof "$approved_git_dir" "$approved_source_commit" "$catalog_dir"
```

The caller selects a trusted local Git object store and the exact commit
approved for the check. The proof path never takes a revision, filename,
command, or network address from a ticket. It verifies the committed open
fixture record and fixed input as regular Git blobs. It runs the registered
byte comparison in memory and generates the existing evidence record type.
Git runs offline with replacement objects, lazy fetch and optional locks
disabled. This mode relies on the trust of the caller, local object store and
host Git. The catalog revision remains the caller's verified export identity.

The embedded receipt must exactly equal the independently generated receipt.
The reader passes that generated evidence, the registered gate and the
verified scope into the existing readiness evaluator. The receipt declares
`linux-fixture` for the accepted fixture's projected gate list. The proof
stays in the ticket and the independent result exists in memory during the
query. Open compact tickets retain their existing metadata and readiness.
The v1 and v2 wire shapes are unchanged.

## Replay

Use the Linux x86-64 binary in the
[usr runtime lock](../../../bootstrap/xsh-runtime.lock), Git and `jq`.
The replay runs the original close in a disposable Git worktree, verifies
its single-file diff, and compares its [exact receipt](expected-close.json)
and the repeated [v2 output](expected-snapshot.json) byte for byte.

```sh
export WORK_XSH=/absolute/path/to/verified/xsh
sh tools/work/proof/check.sh
sh tools/work/proof/check.sh --trace
```

The second invocation uses Linux `strace` to check for filesystem writes,
network calls and unexpected executables in the query. The controls reject
the identical embedded receipt alongside pasted catalog evidence, a stale
source commit with the same tree, wrong scope, target, input, tool or outcome,
and an unknown artifact reference or missing Git blob. A verified gate
result leaves the dependency checks in effect. The cross-repository query
control holds A1 fixed and demonstrates that moving B1 to B2 invalidates
its previously ready dependent at the same primary snapshot revision.
The existing single-repo cutover guard still refuses external dependency
closure. The query grants no dispatch authority.

## Historical fixture query

```sh
tools/work/work historical-fixture "$approved_git_dir" \
    "$approved_source_commit" "$reviewed_close_commit" "$approved_catalog_commit"
```

For this disposable `fixture/usr` catalog, review supplies all three exact
Git commits independently of the ticket. The reader checks that the close
has the pinned source as its sole parent and changes only
`tickets/WRK-1.json`. It requires the catalog to descend from that close
without subsequent changes to the canonical ticket or locked input, even
if their bytes were restored later. It reads all ticket records from the
pinned catalog tree and checks the canonical blob and its receipt against
the reviewed close, parent input and registered fixture gate. It uses the
normal dependency resolver.

The fixture report shows historical acceptance, a compact snapshot, and
`fresh_evidence: "unavailable"` separately. In the replay, the fresh route
fails against an empty store while the reviewed ticket remains closed and
its existing dependent remains ready. The same-tree catalog without the
reviewed close, substituted exports, pasted receipts, absent pins and
explicit requalification requests all fail.

The report always carries `authority: "none"`. Git binds object content
and ancestry to the supplied pins. The fixture assumes the caller obtained
those pins from independent review and cannot authenticate who approved
them. Production admission, closure and dispatch require an authenticated
authority outside this proof. The existing snapshot schemas and commands
retain their original behavior.

## Future immutable CI input

A production adapter would need a trusted mapping from the registered
check to the responsible repo and workflow, including the workflow or tool
revision and target. It would need to verify the run identity, exact source
and locked input tree, scope, conclusion, and retained artifact bytes from
that boundary before constructing the existing evidence type. An artifact
locator or matching string inside the ticket supplies no such verification.
External dependencies still require independent, fresh verification of the
full dependency closure and authoritative snapshots before any dispatch.
