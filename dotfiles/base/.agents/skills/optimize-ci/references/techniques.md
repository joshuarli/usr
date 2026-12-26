# CI optimization techniques

## Find the removable work

- **Serial loops over independent passes.** Negative controls, matrix rows, per-toolchain or per-profile runs, per-OS smoke suites. Time each pass; a step named `make oracle controls` can hide seven passes, six of them sequential.
- **Cold setup repeated per job.** Image builds that never write their cache, dependency fetches, tool downloads, empty target directories. Check the cache direction: `cache-from` without `cache-to` never fills.
- **A mounted fresh workspace.** The job recompiles the world; cache the toolchain or target keyed by lockfile and toolchain file, or reuse the image.
- **Tests that wait.** Production timeouts, retries, sleeps. [test-audit](../../test-audit/SKILL.md) owns the repair; never delete a test to win time.
- **Runs the change cannot affect.** A docs, `TODO.md` or roadmap edit that runs the full build and test matrix spends a whole pipeline's runner minutes on nothing; one such kache PR cost about 130 runner-minutes. Filter jobs by changed paths, keeping the jobs that do read those files (doc lint, link checks). Treat the workflow files, the filter map and shared build inputs (lockfiles, toolchain pins, images) as touching everything. Prove the filter with changed-file scenarios: a docs-only change skips the build, a source change runs every job it used to, and an edit to the filter or workflow runs everything. On GitHub, keep required checks reporting: see [path filtering](github-actions.md).
- **Optional jobs before the verdict.** An experiment, trial or report that cannot fail the change must not hold the required check or take runners from it. Start it after the jobs the verdict needs, leave it out of the aggregator's `needs`, and let a merge reuse a run whose verdict passed while the optional jobs continue. In kache, two trial jobs held a run whose required checks had finished.
- **A scarce platform on every change.** When one platform's runners queue far longer than the rest, run its job on a PR only when the change touches that platform, and on every push to the default branch. Confirm from job timestamps that this platform decides the verdict; in usr, macOS did in five of eight runs. Coalesce the pushes, so only the newest waits.
- **Queueing and fan-out.** Shared concurrency groups, too many tiny jobs whose setup dominates, runner classes that queue.

## Apply the project's test standards

These cut time and flakiness together; apply them in the repository's own test commands, not only in CI:
- **Python:**
  - Run pytest through [pytest-parallel](https://github.com/joshuarli/pytest-parallel), the owned runner, and keep its [network guard](https://github.com/joshuarli/pytest-parallel#control-network-access) on.
  - Replace real network calls with recorded or hand-written response fixtures.
  - Mark tests that need network access with `@pytest.mark.enable_network` and document why.
  - The guard only intercepts Python's `socket` API, and serial runs (`--serial`, `-j 0`) are unguarded, so do not run the suite serially in CI to dodge it.
- **No unintended network in test jobs:** preserve the suite's declared service network and fixture isolation. Otherwise run tests in a network-disabled container or sandbox after fetching dependencies in a separate step. A failure without network indicates a fixture gap.
- **Rust:**
  - Build through the `kache` rustc wrapper.
  - Persist its store keyed by `Cargo.lock` and `rust-toolchain.toml`, and check that the cache is written as well as read.
  - Run tests with the repository's existing parallel runner.
- **Owned tools stay owned:** never speed a job by replacing an owned tool, image or toolchain with an upstream build. If the owned producer is slow, record that in the producer and fix it there.

## Change the shape, keep the contract

- **Parallelize before deleting coverage.** Bound to the runner's CPUs; pass the granted CPU set into containers on Linux (`--cpuset-cpus`). Expect sublinear speedup on CPU-bound passes: four passes on a four-vCPU runner bought about 2.3x, not 4x. Use the measured ratio to decide whether more runners (a matrix) are worth the extra minutes.
- **Make shared setup concurrency-safe first.** A fetch helper that writes one `*.part` path races; prefetch once serially, then fan out. Same for shared caches, ports, and fixture paths.
- **Choose in-job parallelism or a matrix by setup cost.** In-job keeps one build and one runner; a matrix buys wall time with repeated setup and more runner minutes. Prefer in-job when setup is expensive, a matrix when isolation and per-control visibility matter. When one step dominates the job, shard that step into its own jobs so it runs beside the test and e2e work; the critical path becomes the longer of the two. Give a shared cache one writer and let the shards read it. Moving a step out can also lose the warm build it left for a later step, so compare the whole job.
- **Check what each shard rebuilds.** A shard that repeats the shared step it waited for gains nothing behind that step; start it at once instead. New cache keys start cold: each new job pays its full setup on the first run, and a restored cache can hide a fresh-runner bug (for example, a root-owned build directory), so measure a warm rerun and read the cold run's failures. For sharding, compare executed test identities and duplication policy.
- **Shard judiciously; fix setup first.** A shard's time is roughly its serial setup plus its share of the tests plus imbalance, and every shard pays the setup again in runner minutes. Measure the serial setup from provider step times on a warm-cache run: checkout, tool install, cache restore, dependency fetch and any build before the first test. Bring it to about 90 seconds or less before adding shards; above that, cut it with caches, a prebuilt image or one build artifact the shards download. Stop adding shards when a shard's test share approaches its setup or the critical path moves elsewhere. Prefer in-job workers over job shards until the runner's CPUs are saturated.
- **Fail early.** Run first what is cheap and what recent runs show failing: parse, type and lint checks before builds, and the tests that failed last or cover the changed files first in a shard. Ordering changes only the time to the first failure; the same tests run.
- **Select tests only when it pays.** Before building affected-test selection, take the last few weeks of PRs and count how many it would narrow. When most of them touch the core library or compiler that every test uses, it saves little; in XSH that was 28 of 37 PRs, and one was narrow. When it does pay, run it in shadow beside the full suite first, seed breaks to prove that it selects the failing tests, and run everything when shared inputs change.
- **Balance shards by measured duration.** Partition by recorded per-file or per-test durations with largest-first bin packing, not by file count or name order, and fall back to counts only when no timings exist. Refresh the timings from recent runs. Split a file that alone exceeds a shard's share instead of letting it set the tail. Report the imbalance (slowest shard against the mean) with the result. Prove the partition: the union of executed test identities equals the unsharded set, a new test lands in exactly one shard, and a failure in any shard fails the run.
- **Python shards through pytest-parallel.** Use its workers in-job (`-j`), weight files with `pytest_parallel_file_weight` from recorded durations, keep co-located files together with `parallel_group`, and read the imbalance from `--parallel-plan=json`. Never add pytest-xdist; a sharding feature pytest-parallel lacks goes into pytest-parallel.
- **Keep failure semantics.** A parallel wrapper must exit nonzero when any child fails; prove it with a stubbed failing child, not by inspection. Ensure a skipped or absent step cannot look green.
- **Preserve required checks and coverage.** Use [test-pyramid](../../test-pyramid/SKILL.md) for tier boundaries and manual-only work; use [test-audit](../../test-audit/SKILL.md) to judge whether a suite earns its cost. Dropping coverage or a required check is an owner decision, not an optimization. For selection, prove coverage with an oracle over representative changed-file scenarios.
- **Re-measure; the limiter moves.** After each change, re-rank the steps.
