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

## Choose the target across the fleet

When the work covers several repositories, rank before choosing. From the stuff checkout:
1. Run `uv run repomod ci refresh` (the last 7 days).
2. Run `uv run repomod ci rank --limit 20`.
3. Work the slowest default-branch time-to-green first.
4. Take a repository's critical job and its slowest steps from `uv run repomod ci steps --repo OWNER/REPO`.
5. After a change lands and its runs accumulate, rerun `repomod ci rank` and commit the `uv run repomod ci snapshot` aggregate, so fleet progress shows in `git diff fleet/ci/v1/index.json`.

Leave a repository another session is already optimizing.

## Find the removable work

- **Serial loops over independent passes.** Negative controls, matrix rows, per-toolchain or per-profile runs, per-OS smoke suites. Time each pass; a step named `make oracle controls` can hide seven passes, six of them sequential.
- **Cold setup repeated per job.** Image builds that never write their cache, dependency fetches, tool downloads, empty target directories. Check the cache direction: `cache-from` without `cache-to` never fills.
- **A mounted fresh workspace.** The job recompiles the world; cache the toolchain or target keyed by lockfile and toolchain file, or reuse the image.
- **Tests that wait.** Production timeouts, retries, sleeps. [test-audit](../test-audit/SKILL.md) owns the repair; never delete a test to win time.
- **Queueing and fan-out.** Shared concurrency groups, too many tiny jobs whose setup dominates, runner classes that queue.

## Apply the fleet test standards

These cut time and flakiness together; apply them in the repository's own test commands, not only in CI:
- **Python:**
  - Run pytest through [pytest-parallel](https://github.com/joshuarli/pytest-parallel), the owned runner, and keep its [network guard](https://github.com/joshuarli/pytest-parallel#control-network-access) on.
  - Replace real network calls with recorded or hand-written response fixtures.
  - A test that truly needs the network carries `@pytest.mark.enable_network` and states why next to the marker; treat each one as debt.
  - The guard only intercepts Python's `socket` API, and serial runs (`--serial`, `-j 0`) are unguarded, so do not run the suite serially in CI to dodge it.
- **No network in test jobs:** where the runner allows it, run the test command in a container with `--network none` or an equivalent sandbox, after fetching dependencies in a separate step. A test that fails only without network is a fixture gap, not a reason to restore network.
- **Rust:**
  - Build through the `kache` rustc wrapper.
  - Persist its store keyed by `Cargo.lock` and `rust-toolchain.toml`, and check that the cache is written as well as read.
  - Run tests with the repository's existing parallel runner.
- **Owned tools stay owned:** never speed a job by replacing an owned tool, image or toolchain with an upstream build. If the owned producer is slow, record that in the producer and fix it there.

## Change the shape, keep the contract

- **Parallelize before deleting coverage.** Bound to the runner's CPUs; pass the granted CPU set into containers on Linux (`--cpuset-cpus`). Expect sublinear speedup on CPU-bound passes: four passes on a four-vCPU runner bought about 2.3x, not 4x. Use the measured ratio to decide whether more runners (a matrix) are worth the extra minutes.
- **Make shared setup concurrency-safe first.** A fetch helper that writes one `*.part` path races; prefetch once serially, then fan out. Same for shared caches, ports, and fixture paths.
- **Choose in-job parallelism or a matrix by setup cost.** In-job keeps one build and one runner; a matrix buys wall time with repeated setup and more runner minutes. Prefer in-job when setup is expensive, a matrix when isolation and per-control visibility matter. When one step dominates the job, shard that step into its own jobs so it runs beside the test and e2e work; the critical path becomes the longer of the two. Give a shared cache one writer and let the shards read it. Moving a step out can also lose the warm build it left for a later step, so compare the whole job.
- **Check what each shard rebuilds.** A shard that repeats the shared step it waited for (ctrs's `cross` case runs `cargo xtask linux` itself) gains nothing behind that step; start it at once instead. New cache keys start cold: each new job pays its full setup (a `cargo install`) on the first run, and a restored cache can hide a fresh-runner bug (a root-owned build directory), so measure a warm rerun and read the cold run's failures.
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
- **Prove the cache entry exists.** `gh api repos/OWNER/REPO/actions/caches --jq '.actions_caches[]|[.key,.size_in_bytes]'` must list the new key at a plausible size after the first green run; a restore step taking about a second means it restored nothing. Common silent failures:
  - **Save needs a green job.** `actions/cache` saves only when the job succeeds, so a cold run that fails, even in an unrelated final step, never fills the cache.
  - **Files written inside a container.** Files the container writes as another user, or with mode `0600`, make the post-job `tar` fail with "Permission denied", and nothing is saved. Hand the cache directories back with `sudo chown -R "$(id -u):$(id -g)"` after the container exits.
  - **The 10 GB repository quota.** Buildx `cache-to: type=gha,mode=max` stores every intermediate layer and can fill the quota, after which least-recently-used eviction removes the compile cache. Use `mode=min` when the image build is cheap. Check usage with `gh api repos/OWNER/REPO/actions/cache/usage`.
- **kache daemons are per user.** kache refuses to control a daemon owned by another OS user, so in a multi-user container each user stops its own daemon.
- **Cache scopes.** Docker/buildx `cache-from` only reads. Add `cache-to: type=gha,scope=<key>` with the same scope to populate it, using `mode=max` only when intermediate layers are expensive and the quota allows it.
- **Concurrency.** Groups cancel superseded runs; check the key does not serialize unrelated jobs.
- **Which workflow runs.** A `pull_request` run uses the workflow from the PR branch (same-repo), so the new shape is exercised there; `push` on the default branch uses the merged version.
- **Disabled-on-PR suites.** A job turned off on PRs (`vars.X != 'off'`) but required at release time moves its failure to the release. Budget it deliberately; never call a release green on PR-only evidence.

## Feed the skill

When a lane finds a cause or a fix that generalizes (a cache that never filled, a serial loop, a network-dependent test), add it to this skill in `~/usr` in the same change set. This skill improves as the fleet campaign learns.

**The test:** the slowest required job shrinks, every required check still runs and can fail the job, and the report shows step and job durations plus runner minutes before and after.

**Report:** trigger and jobs measured, critical path and limiter, the change, before/after queue/step/job/wall and runner minutes, failure-path proof, what stayed unmeasured, and any coverage or cost decision left to the owner.
