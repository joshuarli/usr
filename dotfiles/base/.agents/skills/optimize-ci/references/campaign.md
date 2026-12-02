# Campaign mode

A campaign has one coordinator. Its workers may investigate or implement
separate hypotheses concurrently. Every experiment has its own baseline,
candidate, evidence, resource budget, and owner. Publishing and combining
results are separate decisions.

Without this, parallel work produces plausible improvements against a moving
baseline, and nobody can say which change caused the reported gain.

## Ownership

The coordinator is the single writer of the campaign record. Workers return
validated result manifests and patches, or immutable branch commits. The
parent never assumes files are shared: a child hands back an artifact
identity or a branch and commit, and the coordinator loads it explicitly.

Each experiment records at least:

- Hypothesis and expected mechanism: which work disappears or overlaps.
- Baseline, candidate, and parent SHAs: exactly what is being compared.
- Scenario and evaluation-contract digest: what the comparison means. The
  first recorded run pins the experiment's required-gate policy
  (`gate_policy`, the (context, App) pairs it must finish). `record-run`
  and `decide` refuse evidence whose policy differs, so changing the
  finish line requires a new experiment and contract.
- Owned paths and shared resources: what the worker may touch and reserve.
- Dependencies and competing alternatives: prerequisites versus mutually
  exclusive ideas.
- Run IDs, attempts, jobs, artifacts, and conclusions: reproducible evidence.
- Branch, PR, direct base, and native stack metadata: the tested composition.
- Budget and disposition: how much may still be spent, and whether the
  experiment continues, waits for confirmation, is selected, or is rejected.

Use `ci-campaign` for the record. It is a bookkeeping, collection,
and report helper.
The selected instruction contract governs delegation and publication. The
CLI only reads provider data and writes explicitly requested local files.

## Concurrency

Separate agent concurrency from CI concurrency. Starting limits for an
initial campaign:

- Independent investigation: up to four workers.
- Implementation: two separately owned changes at a time.
- Expensive full-pipeline experiments: one active comparison batch.
- Published experiments: a small set of useful draft PRs, never one per
  speculative variant.

Raise CI concurrency only after the first pilot establishes resource usage
and queue effects. Draft PRs still run eligible CI and downstream dispatch,
so opening one is a resource-consuming action, not bookkeeping.

One branch has one writer. Never push to an experiment branch while its
measurement is in flight: providers cancel superseded runs by branch, so
one more fix destroys the comparison it was meant to finish. A frozen
branch keeps accepting evidence about its recorded revision, but its
recorded head and base are immutable; moving them while an attempt that
references the branch is still open is refused, and every past
composition stays in the branch history. `set-branch` changes only the
fields it is given: freezing, unfreezing, or updating one PR field keeps
the rest of the PR and stack metadata, and `--clear-pull-request` is the
only way to drop it.

Separate checkout isolation from service isolation. A worktree isolates
source edits; it does not isolate a service benchmark. Two experiments on
one host can interfere through shared container names, ports, database
allocations, or state directories. For service-backed suites, reserve a
separate service environment or serialize measurements on the shared host,
and record the reservation in the manifest.

## Stale proposals

Each independent experiment family has its own accepted state. Every
proposal names the immutable revision it was developed against. When the
base has moved, the coordinator rejects the proposal: rebase the work and
propose the new candidate revision, or evaluate the stale line with
`--as-branch` as an independent family. There is no in-place rebase: a
stale candidate stays ineligible until a genuinely rebased or composed
candidate arrives with its own identity. `propose --repo` verifies the
claimed base-to-candidate lineage with read-only Git inspection and binds
the result (`verified`; `rejected` when the candidate does not descend
from the base; `unverified` without `--repo` or when Git cannot resolve a
revision) to
that exact base and candidate in the attempt.

Attempt states and the commands each admits:

| State | `record-run` | `decide` screening | `register-confirmation` | `decide` confirmation |
| --- | --- | --- | --- | --- |
| `proposed`, `measured` | yes | yes | no | no |
| `selected` | no | stored result only | yes, with verified lineage | no |
| `confirming` | yes (confirmation phase) | no | no | yes |
| `accepted`, `not-selected` | no | stored result only | no | stored result only |
| `rejected-stale`, `invalid` | no | no | no | no |

`rejected-stale` and `invalid` are terminal: evidence, decisions, and
confirmation are refused, and a rebuilt candidate needs a new attempt.
Only a verified lineage can enter confirmation, so an unverified attempt
can screen but never move the accepted revision.

Combining accepted changes means composing them into one candidate
revision, verifying it contains each source's accepted revision
(`combine --repo`), and measuring that composition: propose the composed
revision on the target experiment and confirm it.
`resolve-combination --verdict selected --attempt N` requires attempt N
to be the accepted confirmation of exactly that base and composed
revision, every source's containment to be verified, and every other
source's accepted revision to be unchanged; only then does it clear
`needs_remeasure`. No accepted change disappears silently: a superseded
or rejected proposal stays in the record with its reason.

## Screening versus confirmation

Default-sized samples discover candidates. Choosing among many hypotheses
on noisy evidence selects the luckiest result, not the best change.
Screening selects a candidate; it never advances the accepted revision.
Confirmation is a separate, preregistered plan: `register-confirmation`
records the policy, the per-side sample count (`--samples`, at least
three for wall time), and the timestamp first. Each run gets its phase
when it is first recorded, and a refresh keeps it, so re-attaching a
screening receipt never turns it into confirmation evidence. A
confirmation run must be a provider execution created after
registration and not already recorded in the attempt. A partial jobs
listing only gives a provisional creation time, so this freshness rule is
checked when a run is first recorded, again on every refresh, and again
at the decision. A refresh that reveals an execution from before
registration keeps the receipt for audit, but the run becomes
`ineligible`: it is settled, does not count toward the registered
samples, and the decision refuses it.
`decide --plan confirmation` uses exactly the first registered number of
confirmation runs per side, waits (`pending`) until they exist and have
finished, and finalizes: anything but `better` is `not-selected`, so
adding samples until a win appears is not possible. Only confirmation
can move the accepted revision.

The decision rule requires the improvement interval's lower bound to
exceed the practical improvement threshold, not merely to exclude zero.
`ci-campaign decide` applies this rule; see the evidence reference
for the interval definition.

Finalized decisions are immutable and idempotent: repeating a decision
with identical evidence returns the stored result. Changed evidence or
policy after finalization requires a new attempt; the old verdict is
never rewritten in place.

## Independent PRs by default, stacks for genuine dependencies

Independent changes get independent PRs. Stack only a change that requires
its parent: the child names the parent as a prerequisite, and the record
tracks the direct parent, the stack trunk, stack membership, and the
tested merge revision.

For a stacked child, report both the incremental effect against its parent
and the cumulative effect against the original baseline. After combining
independent winners, remeasure the whole result: once the critical path
moves, the original percentages stop adding up.

Restack, base update, or retargeting marks affected evidence stale until
the coordinator reconciles it. Native stack registration is best-effort:
PR creation can succeed while stack registration fails, and a plain chain
of PR branches can trigger different checks than a registered stack. The
campaign records the actual returned stack metadata, never the intent.

## Draft lifecycle

- Keep experimental PRs draft until selected and evidence-qualified.
- One writer per branch; reconcile any automated fix with the recorded
  candidate SHA before trusting the measurement.
- Check base freshness explicitly before measuring.
- Retain rejected results with a concise reason.
- Close or supersede losing experimental PRs when appropriate.

Passing CI and winning an experiment are separate milestones.

## Budgets

The record accounts run spending per experiment when a run handle is
first recorded, pending or not; it does not reserve CI capacity. `status` flags an experiment that spent past its budget instead
of refusing further writes, so overspend stays visible. Reserving
capacity happens outside the tool, before the coordinator dispatches: the
record is the receipt, not the reservation.

## Handoff and durable storage

Store the record and the evidence needed to reproduce decisions in a
durable project path such as `artifacts/ci-campaign/<campaign>.json`
in the primary checkout, or in the repository's designated durable artifact
store. Follow the target repository's publication rules for raw receipts.
Keep required records out of disposable worktrees and `.work/`. Workers
return manifest and commit identities. The coordinator loads them
explicitly. `status` and `context` print the continuation details.

## Resume

Record a run as soon as it is dispatched: `record-run` accepts evidence
whose gates are still running and stores it as `pending`, with its
provider repository, run, and attempt. Refresh it under the same run
label as it progresses; the observation, side, and phase cannot change,
and once it is `complete` (and eligible) or `failed` its evidence is
fixed. Pending runs never enter a statistical decision: `decide` reports
`pending` until they settle, and a failed run makes the decision invalid.

On resume, the coordinator reconciles known remote runs, branches, and
PRs before dispatching anything. `context` lists every open attempt's run
handles with their phase, state, and provider identity, so it refreshes
in-flight runs instead of dispatching duplicates. Canceling a local process is not canceling
a remote workflow. `ci-campaign status` prints the continuation
brief: accepted revisions, open attempts, pending work, and the next
command.
