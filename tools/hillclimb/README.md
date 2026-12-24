# Hillclimb score comparison

Use the pinned usr runtime from the root of this checkout. The example uses the Darwin arm64 row of bootstrap/xsh-runtime.lock. Substitute the matching locked triple on Linux.

```sh
sh bootstrap/xsh-run aarch64-apple-darwin bootstrap/xsh-runtime.lock tools/hillclimb/test.xsh
sh bootstrap/xsh-run aarch64-apple-darwin bootstrap/xsh-runtime.lock tools/hillclimb/compare.xsh -- accepted.json "$base" candidate.json "$head" --qualify
```

A trusted coordinator supplies two exact Git revisions and two independently generated reports. The project adapter must run from an immutable checkout, verify artifact contents, detect fallback execution and compare the actual effects. Never accept a report from the candidate. This command compares evidence. It cannot establish that a process ran, grant a review or move a branch.

## Version 1

Each report has integer `version` 1, a 40-character Git `subject`, SHA-256 digests `evaluator` and `corpus`, and a nonempty `cases` array. Use lowercase hex. Each row has the following fields.

| Field | Contract |
| --- | --- |
| profile, id | Unique pair of portable names using letters, digits, dot, slash, underscore or hyphen |
| reference, expected | Fixed SHA-256 of canonical oracle evidence and expected status |
| artifact, observed | Corresponding candidate digest and status. Empty strings when unobserved |
| applicable | Boolean. False exactly for reviewed exclusions |
| outcome | native, unsupported, incorrect, blocked, delegated, untested, excluded or reference_failure |
| reason | Required for every result except native. Exclusion reasons are frozen |

For native results the adapter hashes the same canonical observable fields on both sides. Retain full raw artifacts separately. A new reference, applicability, case set, evaluator or corpus requires an independently reviewed baseline. Compare IDs within each profile even when two profiles share a case name.

The JSON delta lists gained and remaining IDs and counts required and native cases. A lost native case or invalid comparison fails before emitting a delta. Ordinary comparison permits unchanged coverage. Require a nonempty gained list for a score increase. With `--qualify`, incomplete coverage emits the delta and exits 1. Full campaign closure still requires target coverage, independent review and the owner checkpoint.

## Coordinator protocol v1

Run the same pinned launcher with `tools/hillclimb/runner.xsh -- STORE TRUST OPERATION`. The controller is a trusted Git repository pinned at initialization. The integration store is a **dedicated coordinator-only bare repository** created by `git clone --bare --ref-format=reftable SOURCE STORE` with a main branch and no checkout of main. The coordinator imports reviewed worker commits by object ID. Workers have neither write access to the store nor control over the trusted checkout, runtime, environment, hooks or adapters. Use the existing orchestration scope checks and worker worktree leases in the worker clone. Never expose the integration worktree or its Git metadata to an untrusted process. The verifier must isolate any execution of candidate code and authenticate the evidence outside that isolation. This tool is a coordinator, not a sandbox.

The controller root holds three tracked files. See [the disposable test controller](fixture/) for the wire format. Its synthetic approval file is exclusively for tests.

- `plan.json` contains integer version 1 and a units object keyed by lowercase module names. Each owns exclusive relative file or directory paths and profile-qualified case IDs, has a needs array of prerequisite units, and lists interfaces and stop conditions. All applicable cases must have exactly one owner. Directory ownership includes descendants. Path overlaps and cycles invalidate the plan.
- `verify.xsh TREE HEAD FOCUS` writes one complete score report to stdout within 300 seconds. Empty focus requests the full sweep. Replay additionally instruments exactly the named case, preserving the full report. Bind the corpus and evaluator digests to immutable inputs. Return nonzero on missing evidence. The controller copies its sources from the same commit on every invocation. The disposable detached candidate worktree must stay clean. Use cpu-slot for heavy Linux commands inside the adapter.
- `review.xsh STORE BASE HEAD CONTROLLER` independently verifies review against the exact revisions within 60 seconds, returning a JSON object with those three lowercase revision fields, boolean approved, nonempty reviewer and evidence strings. It must consult a trusted review system, reject self-review and verify actual provenance. An untrusted approval file or worker narrative is never sufficient. For qualification BASE equals HEAD. No general-purpose review authority is installed by usr.

| Operation | Behavior |
| --- | --- |
| init | Run the verifier at main, validate coverage and atomically create the initial report and state |
| status, blockers | Show revisions, claims, remaining cases and ready units, or count outstanding cases by reason |
| next, brief --unit U | Rank incorrect cases first, then downstream fan-out, remaining cases and lexical name. Show one ready brief |
| claim --unit U | Return the brief and lease nonce. Start the worker at its exact base in an independent leased worktree |
| recover --unit U --lease N | After the coordinator confirms a stale worker has stopped, release that exact claim. Reclaim explicitly on the current base |
| run, sweep, replay --focus PROFILE:ID | Evaluate main or --head SHA. Every run checks the full denominator and previous native IDs |
| accept, land | Supply --head SHA --unit U --lease N. Require a linear descendant, every commit in scope, full verification, an owned gain and independent approval. Accept is read-only with respect to main. Land recomputes and commits the transaction |
| qualify | Require the accepted head, no claims, zero remaining cases on the accepted report and a fresh sweep, plus exact-head independent review |

All landings sweep, including shared changes and every tenth landing. Scope review covers intermediate commits. A single Git ref transaction checks the prior state and main, stores the report and review under refs/hillclimb/{reports,reviews}/HEAD_SHA, advances main and consumes the lease. State is a versioned Git blob under refs/hillclimb/state. Require reftable so one table-list replacement publishes the whole transaction. Loose refs can become visible individually. On restart check status and the matching report and review refs before recovering a lease. Reconcile inconsistencies from backup. Power-loss durability depends on the filesystem and Git sync settings. A stale claim after a different landing needs explicit recovery and a fresh base. External writes to main invalidate the store until reconciled by its coordinator. Back up all refs, including refs/hillclimb. Publication to a separate upstream stays outside this transaction.

Run `sh dotfiles/xsh-test.sh hillclimb` to exercise the score controls and disposable Git lifecycle. Use the skill's attempt limits and owner gates. Never treat a successful comparison as approval to start a new milestone.
