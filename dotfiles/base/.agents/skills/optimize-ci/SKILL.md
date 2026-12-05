---
name: optimize-ci
description: "Apply when CI is slow, a pipeline takes too long, jobs queue or time out, a change should cut continuous-integration wall time without dropping coverage, or parallel CI experiments need one coordinator and comparable evidence. Skip local build or runtime performance (use make-it-fast), one-off benchmark reviews, and CI changes that are not about time."
---

# Optimize CI

Cut the time a change waits for a green pipeline. The wall clock runs from the defined trigger to completion of the last required gate; total job minutes are the budget. Improve the first without silently multiplying the second. For parallel experiments, run a campaign: one coordinator, one record, comparable evidence; see [the campaign reference](references/campaign.md).

## Frame it

- **Pick the outcome and trigger.** Time-to-green for a PR, time-to-publish for a release, or runner minutes. Name the workflow, event, and required gates.
- **Use the provider's own timings.** Prefer per-step `started_at`/`completed_at` over log wording. On GitHub: `gh run view <run> -R <owner>/<repo>` for jobs; `gh api repos/<owner>/<repo>/actions/jobs/<id> --jq '.steps[] | [.number,.name,.started_at,.completed_at,.conclusion] | @tsv'` for steps; `gh run list --commit <sha> --json ...` for a SHA's queue and status. Queue time is `createdAt` to `started_at`, not run time.
- **Collect every gate the branch protection requires.** Actions jobs alone are not the pipeline. Pull Actions jobs, Check Runs, and legacy commit statuses together, and match each to its required context and reporting App. A required check reported by a separate App from another repository never appears in the first repository's Actions runs. See [the evidence reference](references/evidence.md).
- **Build the critical path.** Slowest required gate, its slowest step, and what that step serializes, from the dependency graph and timestamps. Use elapsed time from the trigger to the last required gate. Decompose it into prerequisite waiting, runner waiting, setup, execution, and downstream completion. Mark unavailable components as unknown. Account for overlaps and dependencies.
- **Defer measurement rules.** Baseline, representative workload, and fair comparison come from [make-it-fast](../make-it-fast/SKILL.md); vet every number with [benchmark-checklist](../benchmark-checklist/SKILL.md).

## Choose the target across the fleet

When the work covers several repositories, rank before choosing. From the stuff checkout:
1. Run `uv run repomod ci refresh` (the last 7 days).
2. Run `uv run repomod ci rank --limit 20`.
3. Work the slowest default-branch time-to-green first.
4. Take a repository's critical job and its slowest steps from `uv run repomod ci steps --repo OWNER/REPO`.
5. After a change lands and its runs accumulate, rerun `repomod ci rank` and commit the `uv run repomod ci snapshot` aggregate, so fleet progress shows in `git diff fleet/ci/v1/index.json`.

A refresh is expensive and slow when the API budget is shared:
- It costs thousands of requests and pauses at the collector's 1,500-request reserve until the hourly reset, so a full refresh can take hours. Rerunning the same command resumes finished repositories.
- A repository window that fails is fetched again from its start on each rerun. A GitHub 502 on `actions/runs/ID/attempts/N/jobs?per_page=100` can persist for that URL while `per_page=30` succeeds; run the collector from a scratch copy that retries with `per_page=30` (`CI_REPORT_REPO`) and fix the collector in its repository.
- Before reading a snapshot as a speed change, compare each repository's `queue_p90_seconds` with the baseline. Hosted-runner starvation (for example a large batch of fixer pull requests) raises time-to-green with no change to job time, and `repomod ci check` reports it as a regression.

Leave a repository another session is already optimizing unless the campaign coordinator assigned you disjoint paths.

## Remove work without dropping coverage

Use the [optimization techniques](references/techniques.md) to cut serial work, repeated setup, and redundant builds. Preserve owned tooling, required checks, and test coverage. For sharding or test selection, verify which tests ran and exercise the failure path.

## Verify in the real pipeline

- Run the smallest real workflow path that exercises the change, then read the new step and job durations from the provider. A local microbenchmark cannot show queue behavior, cache reuse, or matrix wall time. Use provider timestamps and explicit run identities to calculate latency.
- Name the scenario and compare only within it: same trigger, same commit class, same runner class, same selection policy. A short selected run is not comparable to a full run, and a PR run on one architecture is not comparable to a master run on another. Record which tests ran and why; freeze external selection inputs where practical, otherwise record their identities and decline to treat drifted runs as interchangeable. See [the evidence reference](references/evidence.md) and, for Sentry, [the Sentry CI reference](references/sentry-ci.md).
- Report queue, runner waiting, setup, execution, and downstream completion separately, plus runner minutes. Keep run attempts separate and preserve executed, skipped, failed, canceled, and retried work as first-class evidence.
- Confirm a failing child fails the job and that the new path still runs every required check, including checks reported outside Actions.

## GitHub Actions

Use the [GitHub Actions reference](references/github-actions.md) to verify caches, dispatch gates, and workflow triggers. Use `ci-campaign fetch` to read a run's receipts and `ci-campaign collect --receipts` to normalize them. The [campaign procedure](references/campaign.md) covers stale proposals, screening, confirmation, and resume.

## Feed the skill

When a lane finds a cause or a fix that generalizes (a cache that never filled, a serial loop, a network-dependent test), add it to this skill in `~/usr` in the same change set. This skill improves as the fleet campaign learns.

**The test:** the slowest required gate shrinks, every required check still runs and can fail the job, and the report shows queue, setup, execution, downstream, and wall time plus runner minutes before and after.

**Report:** trigger, scenario, and jobs measured; run, attempt, and artifact identities; critical path and limiter; the change; before/after queue/runner-wait/setup/execution/downstream/wall and runner minutes; failure-path proof; which external inputs were frozen or recorded; what stayed unmeasured or unknown; and any coverage or cost decision left to the owner.
