# CI optimization techniques

## Find the removable work

- **Serial loops over independent passes.** Negative controls, matrix rows, per-toolchain or per-profile runs, per-OS smoke suites. Time each pass; a step named `make oracle controls` can hide seven passes, six of them sequential.
- **Cold setup repeated per job.** Image builds that never write their cache, dependency fetches, tool downloads, empty target directories. Check the cache direction: `cache-from` without `cache-to` never fills.
- **A mounted fresh workspace.** The job recompiles the world; cache the toolchain or target keyed by lockfile and toolchain file, or reuse the image.
- **Tests that wait.** Production timeouts, retries, sleeps. [test-audit](../../test-audit/SKILL.md) owns the repair; never delete a test to win time.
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
- **Keep failure semantics.** A parallel wrapper must exit nonzero when any child fails; prove it with a stubbed failing child, not by inspection. Ensure a skipped or absent step cannot look green.
- **Preserve required checks and coverage.** Use [test-pyramid](../../test-pyramid/SKILL.md) for tier boundaries and manual-only work; use [test-audit](../../test-audit/SKILL.md) to judge whether a suite earns its cost. Dropping coverage or a required check is an owner decision, not an optimization. For selection, prove coverage with an oracle over representative changed-file scenarios.
- **Re-measure; the limiter moves.** After each change, re-rank the steps.
