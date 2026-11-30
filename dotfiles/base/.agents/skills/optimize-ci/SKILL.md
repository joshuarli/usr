---
name: optimize-ci
description: "Apply when CI is slow, a pipeline takes too long, jobs queue or time out, or a change should cut continuous-integration wall time without dropping coverage. Skip local build or runtime performance (use make-it-fast), one-off benchmark reviews, and CI changes that are not about time."
---

# Optimize CI

Cut the time a change waits for a green pipeline. The wall clock is the slowest required job on the critical path; total job minutes are the budget. Improve the first without silently multiplying the second.

## Frame it

- **Pick the outcome and trigger.** Time-to-green for a PR, time-to-publish for a release, or runner minutes. Name the workflow, event, and required jobs.
- **Use the provider's own timings.** Prefer per-step `started_at`/`completed_at` over log wording. On GitHub: `gh run view <run> -R <owner>/<repo>` for jobs; `gh api repos/<owner>/<repo>/actions/jobs/<id> --jq '.steps[] | [.number,.name,.started_at,.completed_at,.conclusion] | @tsv'` for steps; `gh run list --commit <sha> --json ...` for a SHA's queue and status. Queue time is `createdAt` to `started_at`, not run time.
- **Build the critical path.** Slowest required job, its slowest step, and what that step serializes. Sum within a job; take the max across jobs. Speeding a non-critical job changes nothing.
- **Defer measurement rules.** Baseline, representative workload, and fair comparison come from [make-it-fast](../make-it-fast/SKILL.md); vet every number with [benchmark-checklist](../benchmark-checklist/SKILL.md).

## Find the removable work

- **Serial loops over independent passes.** Negative controls, matrix rows, per-toolchain or per-profile runs, per-OS smoke suites. Time each pass; a step named `make oracle controls` can hide seven passes, six of them sequential.
- **Cold setup repeated per job.** Image builds that never write their cache, dependency fetches, tool downloads, empty target directories. Check the cache direction: `cache-from` without `cache-to` never fills.
- **A mounted fresh workspace.** The job recompiles the world; cache the toolchain or target keyed by lockfile and toolchain file, or reuse the image.
- **Tests that wait.** Production timeouts, retries, sleeps. [test-audit](../test-audit/SKILL.md) owns the repair; never delete a test to win time.
- **Queueing and fan-out.** Shared concurrency groups, too many tiny jobs whose setup dominates, runner classes that queue.

## Change the shape, keep the contract

- **Parallelize before deleting coverage.** Bound to the runner's CPUs; pass the granted CPU set into containers on Linux (`--cpuset-cpus`).
- **Make shared setup concurrency-safe first.** A fetch helper that writes one `*.part` path races; prefetch once serially, then fan out. Same for shared caches, ports, and fixture paths.
- **Choose in-job parallelism or a matrix by setup cost.** In-job keeps one build and one runner; a matrix buys wall time with repeated setup and more runner minutes. Prefer in-job when setup is expensive, a matrix when isolation and per-control visibility matter.
- **Keep failure semantics.** A parallel wrapper must exit nonzero when any child fails; prove it with a stubbed failing child, not by inspection. Ensure a skipped or absent step cannot look green.
- **Preserve required checks and coverage.** Use [test-pyramid](../test-pyramid/SKILL.md) for tier boundaries and manual-only work; use [test-audit](../test-audit/SKILL.md) to judge whether a suite earns its cost. Dropping coverage or a required check is an owner decision, not an optimization.
- **Re-measure; the limiter moves.** After each change, re-rank the steps.

## Verify in the real pipeline

- Run the smallest real workflow path that exercises the change, then read the new step and job durations from the provider. A local microbenchmark cannot show queue behavior, cache reuse, or matrix wall time.
- Compare same trigger, same commit class, same runner class. Report queue, step, job, and wall time separately, plus runner minutes.
- Confirm a failing child fails the job and that the new path still runs every required check.

## GitHub specifics

- **Timing.** The jobs API is the source of per-step truth; `gh run view --job <id> --log` needs `-R <owner>/<repo>` outside the repo.
- **Dispatch gating.** A release workflow may require green CI for the exact SHA (a `require-green-ci.sh` step). Wait for every non-release run on that SHA to complete before dispatching; a merge after that check moves the SHA and aborts the dispatch.
- **Cache scopes.** Docker/buildx `cache-from` only reads. Add `cache-to: type=gha,mode=max,scope=<key>` with the same scope to populate it.
- **Concurrency.** Groups cancel superseded runs; check the key does not serialize unrelated jobs.
- **Which workflow runs.** A `pull_request` run uses the workflow from the PR branch (same-repo), so the new shape is exercised there; `push` on the default branch uses the merged version.
- **Disabled-on-PR suites.** A job turned off on PRs (`vars.X != 'off'`) but required at release time moves its failure to the release. Budget it deliberately; never call a release green on PR-only evidence.

**The test:** the slowest required job shrinks, every required check still runs and can fail the job, and the report shows step and job durations plus runner minutes before and after.

**Report:** trigger and jobs measured, critical path and limiter, the change, before/after queue/step/job/wall and runner minutes, failure-path proof, what stayed unmeasured, and any coverage or cost decision left to the owner.
