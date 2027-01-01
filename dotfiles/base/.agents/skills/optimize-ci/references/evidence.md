# CI evidence collection

`ci-campaign fetch` reads one GitHub workflow run's receipts,
`collect` turns them into one normalized evidence file per run, and
`compare` judges two evidence files comparable or not before any timing
delta is trusted.

## Fetching receipts

```sh
ci-campaign fetch --repo OWNER/REPO --run-id RUN --out receipts.json
ci-campaign inspect --receipts receipts.json --limit 10
ci-campaign collect --receipts receipts.json --repo OWNER/REPO \
  --run-id RUN --head SHA --scenario NAME --out evidence.json
```

Count `attempt_cost` once per run and attempt, including shared merge groups.
Compare `shard_spreads` with `repeated_steps` to separate setup costs from
uneven test work. Follow the job IDs to confirm matching inputs and outputs
before proposing reuse. Deduct the cost of transfer and verification.

`fetch` makes read-only API calls through `gh api` when `gh` is on `PATH`,
and otherwise over HTTP with `GH_TOKEN` or `GITHUB_TOKEN`. It reads
github.com unless `GITHUB_API_URL` or `GH_HOST` names another host, which
takes `GH_ENTERPRISE_TOKEN` or `GITHUB_ENTERPRISE_TOKEN` instead.
The bundle keeps GitHub's raw responses and records which transport read
them:

- The workflow run, and every job of every attempt (`filter=all`), paged
  until the count matches `total_count`.
- The head commit's status check rollup, paged by cursor: check runs from
  every App, plus legacy statuses.
- The required checks of `--branch`, by default the repository's default
  branch rather than the PR base, because a stacked PR's base often has no
  rules. Rulesets and classic branch protection are both read. Both
  endpoints work with read access.

Any API error fails the fetch and writes nothing. `collect --receipts`
validates every response against the same schemas `fetch` used, so an
edited bundle is refused with the field it broke. With receipts, use GitHub's configured required checks. If GitHub
returns no required checks for the branch, pass `--required gates.json`
with the campaign's explicit context and App pairs. For example, to measure
every job in the usr CI workflow:

```json
[
  {"context": "Ubuntu 1", "app": "github-actions"},
  {"context": "Ubuntu 2", "app": "github-actions"},
  {"context": "Ubuntu 3", "app": "github-actions"},
  {"context": "Ubuntu 4", "app": "github-actions"},
  {"context": "macOS", "app": "github-actions"}
]
```

Pin the same gate policy across the comparison. Use `--expected-work`
separately to verify that each job named in the workload contract ran. `--trigger` defaults to the run's start time. A required
check whose App never reported on the head stays unobserved under the
label `app-id:N`. A run whose branch requires no checks is refused,
because a run with no gates cannot be complete.

The dump flags (`--jobs`, `--checks`, `--statuses`, `--required`) remain
for offline fixtures and other providers.

## Inputs

For each measured run, capture:

- Trigger identity: workflow, event, and the timestamp the run was created.
- Revision identities: head SHA, base SHA, and the tested merge revision
  where the provider synthesizes one.
- Scenario: the named workload (small change, full suite, master-equivalent;
  see the repository's CI reference, e.g. `references/sentry-ci.md`).
  A commit SHA alone does not freeze the workload.
- All result pages: every page of jobs, every attempt, every check run, and
  every legacy status. Each dump's `total_count` declares its expected size; pass an
  explicit expected total when the API omits it. A short collection is
  incomplete, never a zero-duration success.
- Required contexts: the branch protection's required list, each with the
  expected reporting App where more than one App can report the name.
- Environment identities: runner class and architecture, cache regime and
  key, coverage or balancer artifact identity, selected-test digest, shard
  assignments, and relevant toolchain and service versions.

Freeze external selection inputs where practical. Otherwise record the
artifact identities above and treat runs with different identities as
incomparable.

## Required gates

A gate is required only by (context, App). Collect three sources and match
all of them:

- Actions jobs, with per-step `started_at` and `completed_at`.
- Check Runs, including runs reported by Apps outside the repository's own
  Actions (for example a downstream repository's App reporting on the PR).
- Legacy commit statuses, where the provider still serves them. A status
  only satisfies an App-constrained gate when its reporting identity is
  established (for example the `github-actions[bot]` creator for a
  GitHub Actions gate); an unrelated bot's status with the same words
  leaves the required gate unobserved.

An external required check appears in Check Runs but never in the
repository's Actions runs. A collector that reads only Actions runs
declares the pipeline green while a required gate is missing, failing, or
still running.

## Resolution and identity

Observation identity comes from the provider receipts, not from caller
labels. Every jobs row must carry its job `id`, `run_id`, `run_attempt`,
`head_sha`, and `run_url`; the collector derives the repository from
`run_url` and treats `--repo`, `--run-id`, `--run-attempt`, and `--head`
as selectors that must match those receipts. The designated execution is
the latest attempt of the selected run. Its identity (repository, run,
attempt, head, job IDs, and first job creation time) is recorded under
`provider`, and the retained job summaries keep the same fields, so
`check_evidence` re-derives the identity and rejects a file whose labels
disagree with its receipts. Relabeling one raw dump cannot produce a
second sample: the collector refuses the mismatched selector, and the
campaign record refuses a second run label for the same
repository/run/attempt. A genuine rerun is a new attempt and a new
observation. `--trigger` must not be later than the designated run's
first job.

Completeness is judged per provider collection, and a collection is one
endpoint and query. `--jobs` takes pages of the all-attempt listing
(`runs/N/jobs?filter=all`), whose `total_count` counts every attempt of
the run. `--attempt-jobs` takes pages of one attempt's listing
(`runs/N/attempts/M/jobs`), whose total counts that attempt only, so each
attempt is its own collection. Each page belongs to one run, an attempt
page holds one attempt, and one run cannot mix the two listing kinds. The
pages of a collection must agree on `total_count`, and the collection is
complete only when its rows equal that total: rows from another attempt
never fill a missing job. Check runs and statuses are one collection each
for the head. A jobs or check-runs dump without `total_count` (or
`--total-jobs`/`--total-checks`) is incomplete; the
statuses endpoint returns no total, so a statuses list counts as complete
unless `--total-statuses` says otherwise. Duplicate pages and rows from a different
revision are rejected, not deduplicated away: a repeated page never
completes a collection, and rows from another run never fill a missing
page.

Each required gate resolves the governing observation first, then judges
its conclusion. Actions jobs and GitHub Actions check runs share one ID
sequence; a job and the check run with the same ID are one observation,
while a retry keeps its own ID and stays a separate attempt. Within one
sequence and App, the highest ID governs, so a newer queued check with no
start time still supersedes an older success. When the receipts lack the
IDs needed to order a non-terminal observation, the gate is `unresolved`,
never green. Gates sharing a context but constrained to different Apps
stay distinct.

Four facts stay separate in the evidence record:

- All required results are known (`results_known`).
- All required results are acceptable (`acceptable`).
- Every required completion time is known (`completions_known`).
- The intended work actually ran (`work_executed`).

One `complete_run` boolean cannot carry all four; the record keeps each,
and a comparison requires all four.

`work_executed` is bound to an expected-work contract passed with
`--expected-work`: a JSON object whose `jobs` list says what must succeed
in the designated attempt. Each entry is one of:

- An exact job name, which must appear and succeed.
- A job family, `{"match": "backend test (*)", "instances": 3}`. Exactly
  that many jobs must match, and every one must succeed. A bare glob is
  refused, because "a matching job succeeded" does not establish that
  the matrix ran: one skipped, failed, or missing shard makes
  `work_executed` false.
- A list of alternatives built from the two forms above, which covers
  legitimately conditional or mutually exclusive jobs. The entry holds
  when any one alternative holds.

`work.missing` names each unmet entry with its succeeded count and the
instances that did not succeed. A successful aggregate gate does not
establish execution.
Without a contract it is `null` (unknown), and unknown work is not
comparable. The contract's digest must match across all compared samples.

## Normalization

For each required gate, record:

- State and conclusion per attempt: success, failure, skipped, canceled,
  neutral, timed out, or still running.
- Timing per attempt from provider timestamps: queue, runner waiting,
  setup, execution, and downstream completion.
- Retries as separate attempts. A retried gate that finally passes keeps
  every attempt in the record; the wall time uses the attempt the campaign
  designated before the run.

Skipped work is first-class evidence. A successful aggregate check can
legitimately mean a suite was correctly skipped; that is different from a
faster execution of the suite, and the record distinguishes them. The
constituent job and check-run listings preserve which work ran, so an
aggregate success cannot erase skipped tests.

Anything unobserved stays unknown. A missing page, a superseded attempt,
or an unobserved downstream gate never becomes a zero-duration success,
and a run with an unobserved required gate is not comparable to a fully
observed one. Legacy status timestamps count with their own semantics: a
required check that finishes after every Actions job still sets the wall.

## Wall time

The wall time is the elapsed time from the defined trigger to completion
of the last required gate. Explain it with the dependency graph and
timestamps: which gate was last, what it waited for, and where the time
went. Overlapping steps are never summed; dependent jobs are never reduced
to a bare max. Full-pipeline latency needs a known completion time for
every required final gate; otherwise latency stays unknown.

## Comparison and admission

Two evidence files are comparable only when each carries complete
required provenance (scenario, contract digest, runner class, head, and
receipt-derived provider identity), has every collection complete, no
unobserved or failed gates, and proven executed work; and when together
they share the scenario, contract, runner, repository, expected-work
digest, and required-gate policy, are distinct provider executions, and
differ only in declared treatments. The required-gate policy is the set
of (context, App) pairs the gates were resolved against, so it sets the
finish line that `wall_s` measures. A candidate that drops a slow required
gate is not comparable even when both carry the same contract digest
string. Evidence with no required gates is never complete. Missing provenance is incompatible, not merely unrecorded.
`compare` and `decide` call the same two predicates (per-sample
eligibility and cross-sample comparability), so the advisory command
cannot bless what the decision command rejects.

Declare a treatment explicitly when the experiment changes it: shard
layout, selection, coverage, balancer, cache, or any other workload
descriptor may differ across sides only when the attempt names it with
`--treatment` (or `compare --allow-differing`). `wall_s` is a
provider-derived metric and cannot be overridden by caller metrics; every
metric must be a finite number, and wall time must be a nonnegative
duration.

A declared treatment carries its correctness check. When `shards`
differs, every sample must record its executed test identities
(`--executed-tests`, a JSON list of test IDs) and the digests must match:
re-sharding may move tests but not drop them. When `selection` differs,
every candidate sample must record a passing correctness oracle
(`--correctness`, `{"oracle": NAME, "passed": true}`) naming the
independent check and the changed-file scenarios it covered. The tool
records and enforces the oracle's verdict; it does not run the oracle.

## Screening and confirmation intervals

For repeated timing samples within one scenario, the record keeps per-side
medians and a bootstrap improvement interval over alternating samples.
Screening may use a small default sample count to find candidates. The
decision rule for accepting a candidate requires the improvement
interval's lower bound to exceed the practical improvement threshold; an
interval that merely excludes zero but sits inside the threshold is
`inconclusive`, not a win. Confirmation uses a fresh, predetermined sample
plan recorded before it runs; see the campaign reference.
