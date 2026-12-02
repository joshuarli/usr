# Sentry CI reference

Sentry's PR CI and master CI are materially different workloads. Name the
scenario before measuring; a commit SHA does not freeze the workload.

## Scenarios

Name one of these for every experiment; compare only within a scenario:

- A small backend change (selected backend tests).
- A small frontend change (selected frontend tests).
- A shared dependency or configuration change (forces full suites).
- A full backend or acceptance run.
- A master or merge-group-equivalent workload.

Current shape (verify against the tree before relying on it):

| Dimension | PR behavior | Full-run behavior |
| --- | --- | --- |
| Runner architecture | Main PR jobs run on Arm | Master and merge-group jobs use x64 |
| Backend tests | Same-repo PRs can select tests from coverage data | Full runs default to 30 shards with four xdist workers each |
| Acceptance tests | PRs select tests | Full runs use seven shards with three workers each |
| CI/config changes | Many workflow, dependency, setup, and harness edits force full suites | The optimization PR itself may exercise far more than a product PR |

## External inputs

These change without either experiment branch changing:

- Backend selection downloads the latest combined coverage database.
- Acceptance restores the newest coverage cache.
- Each Jest shard discovers the latest successful master balancing run at
  execution time.

Record the selected-test digest, shard assignments, coverage and balancer
artifact identities, runner class, and toolchain and service versions for
every measured run. Freeze them where practical; otherwise record the
difference and decline to treat the runs as interchangeable.

## Required gates

Sentry's default ruleset requires `Backend`, `Frontend`, `Acceptance`,
`pre-commit lint`, and `getsentry / backend`, the last reported by a
separate GitHub App from the `getsentry/getsentry` repository. The public
dispatcher passes the synthetic merge SHA to test separately from the PR
head SHA on which to report results.

Collect Actions jobs, Check Runs, and legacy Statuses matched to required
context and App identity. The downstream check appears in Check Runs but
never in Sentry's own Actions runs. Where downstream internals are
inaccessible, observe the external gate's result and timestamps and mark
the internal timing unknown rather than declaring the pipeline
understood.

Note the trigger asymmetry: Sentry's main workflows accept feature-branch
bases, while CodeQL restricts PRs to `master`. A plain chain of PR
branches and a registered native stack can therefore trigger different
checks.

## Isolation

Backend and acceptance suites explicitly prepare and use services. Keep
the repository's intentional service network; the optimization must not
remove it. The bootstrap path uses shared Docker names, `localhost:8123`,
Redis database allocations, and a common state directory, so two
experiments on one Docker host interfere despite separate worktrees.
Reserve a separate service environment per service-backed experiment or
serialize those measurements, and record the reservation.

Draft PRs still run eligible CI and downstream dispatch, and the
dispatcher trusts the Junior bot. Opening drafts is therefore a
resource-consuming action: keep a small set of useful drafts and raise CI
concurrency only after the first pilot establishes usage and queue
effects.
