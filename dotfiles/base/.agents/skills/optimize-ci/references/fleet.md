# Choose among repositories

Use the project’s reporting tool or the CI provider’s run, job and step times.
Compare the same trigger and runner class. Rank time-to-green on required
checks, runner minutes and affected work; separate queueing from execution.
Pick the slowest material step on the critical path and repeat matched runs.
Record the evidence where the project tracks CI.

In the laputa fleet, the target is a bottleneck job (the critical-path job of a default-branch commit) of about 8 minutes or less at p90, with each shard's warm serial setup at about 90 seconds or less before sharding. Stuff's roadmap tracks it under the CI optimization campaign.
