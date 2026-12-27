# Choose among repositories

Use the project’s reporting tool or the CI provider’s run, job and step times.
Compare the same trigger and runner class. Rank time-to-green on required
checks, runner minutes and affected work; separate queueing from execution.
Pick the slowest material step on the critical path and repeat matched runs.
Record the evidence where the project tracks CI.

Read a saved dataset instead of querying each run's jobs: agents on one
account share an hourly API limit, and a day of one organization's runs can
use it up. In the laputa fleet, `fleet/repomod ci refresh` collects the
dataset and `fleet/repomod ci rank` reads it. The columns `pr-p50` and
`pr-p90` are push to verdict, `fail-p50` is push to first failure, and
`queue90` is runner waiting.

When `queue90` is a large part of the wait, the jobs that fill the shared
runner pool set everyone's latency. Hosted runners are limited per account, so
rank repositories by runner minutes within the account and cut the largest
first. Sharding a job there lengthens every other repository's queue.

In the laputa fleet, the target is a bottleneck job (the critical-path job of a default-branch commit) of about 8 minutes or less at p90, with each shard's warm serial setup at about 90 seconds or less before sharding. Stuff's roadmap tracks it under the CI optimization campaign.
