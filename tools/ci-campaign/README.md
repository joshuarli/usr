# CI campaign records and evidence

`ci-campaign` collects GitHub Actions receipts and compares CI experiments.
It is XSH on the pinned runtime in `bootstrap/xsh-runtime.lock`; the
launcher `dotfiles/base/.local/bin/ci-campaign` acquires the runtime through
`bootstrap/xsh-run` and needs no Python.

`fetch` reads github.com unless `GITHUB_API_URL` or `GH_HOST` names another host.
It refuses to run when the two disagree. Unset one to resolve the conflict.
A matching token selects built-in HTTP
even if `gh` is installed. Without one, it uses `gh` for stored account access
when installed and able to address the host, otherwise anonymous HTTP.
HTTP checks `GH_TOKEN` then `GITHUB_TOKEN` for github.com,
and `GH_ENTERPRISE_TOKEN` then `GITHUB_ENTERPRISE_TOKEN` for any other host. Tokens go
only over https or to loopback. An `/api/v3` base sends GraphQL to `/api/graphql`.

The XSH `stdlib.github` client selects host credentials and handles direct
HTTP requests and REST pagination. It rejects redirects. Use the final API
URL. Only GET requests can retry, up to three attempts. Both transports
send each GraphQL POST once and report an interrupted response as a failure.

Run `ci-campaign --help` after syncing the launcher into your home. From
this checkout, run `dotfiles/base/.local/bin/ci-campaign --help`.
The command reference includes an example for each subcommand.

- [Collect and compare evidence](../../dotfiles/base/.agents/skills/optimize-ci/references/evidence.md).
- [Register, screen, confirm, and resume experiments](../../dotfiles/base/.agents/skills/optimize-ci/references/campaign.md).

For a quick run diagnosis, fetch a receipt and inspect it without a campaign or gate policy:

```sh
ci-campaign fetch --repo OWNER/REPO --run-id 123 --out receipts.json
ci-campaign inspect --receipts receipts.json --limit 10
```

For a `merge_group` run, pass the verified target branch to `fetch` with
`--branch`. The temporary head ref does not establish which rules apply.
`inspect` reports the combined SHA and sums completed, timed, non-skipped
jobs once per selected attempt before applying the display limit. Count
this cost once per run and attempt, even if several PRs share it. A group
check provides no evidence of individual PR integration or publication.

For every event, `attempt_cost` totals completed jobs with valid execution
intervals before `--limit`, excluding skipped and proven unassigned jobs.
`failed_job_seconds` counts failures and timeouts (`failure`, `timed_out`).
`cancelled_job_seconds` counts both `cancelled` and `canceled`. A completed
job with any other or missing conclusion contributes only to the total.
An unfamiliar status leaves completion and waiting unknown. A missing or null
status invalidates the receipt. Job output preserves the provider's raw
status and conclusion.

A cancelled job with runner ID zero, an empty or null runner name, no steps and a start
identical to creation contributes only to `unassigned_cancellations`. Its
`job_created_to_cancelled_s` measures waiting when both timestamps are valid.
Missing runner evidence leaves the provider interval unattributed to a cause.

`shard_spreads` compares jobs named like `Test shard native 2/3` in one
attempt. Each family needs every ordinal exactly once, matching nonempty
runner labels and a successful timing for every member. The longest minus
shortest duration includes setup. Inspect the slowest steps before moving
work between shards.

`repeated_steps` ranks step names by total observed seconds across successful
jobs with the same runner labels in the selected attempt, before `--limit`.
Each group lists the contributing job IDs. A job contributes only a unique
occurrence of that name with a successful, positive interval inside the job.
At least two jobs must qualify. Use the IDs to compare commands and inputs.
Identically named shards can do different work, so the total is not a savings
estimate.

Use `--attempt N` for an earlier attempt present in that receipt. The JSON
keeps abnormal and untimed jobs, lists selected jobs' steps, and counts
omitted timed successes. Job creation-to-start time can include dependency
waiting. A queued job has no completed creation-to-start interval, even if the
provider supplies a placeholder start timestamp. Its `waiting_as_of_receipt_s`
is observed from job creation to the saved receipt time; `running_as_of_receipt_s`
is the elapsed observed time for an in-progress job. Missing or inconsistent
timestamps leave these fields null. These are provider job observations, not a
required-gate or critical-path verdict.

For cache transfer diagnostics, save raw job logs separately and supply their
job IDs (the IDs must belong to the selected receipt attempt):

```sh
gh api repos/OWNER/REPO/actions/jobs/456/logs > producer.log
ci-campaign inspect --receipts receipts.json --job-log 456=producer.log --handoff 456:789
```

Both flags are repeatable, independent of the displayed-job limit. The compact
`cache_logs` field reports the hit kind, observed key, exact archive bytes,
hit-to-complete-download (`download_s`), complete-download-to-restore-success
(`extract_s`, not isolated decompressor CPU time), and hit-to-success
(`restore_s`). These timings exclude work before the hit and after success.
Incomplete or contradictory sequences have null metrics; no observed hits is
not proof of a cache miss. Only the matching log events and receipt metadata
are reported, never the raw log. The caller is responsible for supplying the
right saved log for each job ID.

`handoffs` reports an explicitly chosen producer's completion to a consumer's
observed start (`end_to_start_s`), null for missing, skipped, queued, or
overlapping observations. It does not infer a dependency or distinguish
scheduler waiting from other dependencies.

The campaign coordinator is the sole writer of each record. Its commands
may run at the same time: each waits for the one before it. Files are
replaced atomically. Use `status` for JSON and `context` for the resume
brief. An exit status of 0 means the command completed. Read the verdict
before advancing a campaign. Exit status 1 reports a negative verdict
or an operational failure. Exit status 2 reports invalid input. An
interrupt ends the process by the signal after printing a notice.

## Layout

- `src/ci_campaign.xsh` is the entry point; `src/cmdline.xsh` reads the
  command line and prints help, `src/commands.xsh` holds the campaign
  commands, `src/collect.xsh` the `collect` and `fetch` commands, and
  `src/ghapi.xsh` the GitHub client.
- `src/pyjson.xsh` and `src/ordered.xsh` read and write the JSON of
  records and receipts in the form Python's `json` module produced, which
  keeps existing records readable. Record schema 2, evidence schema 3 and
  receipts schema 1 are unchanged.
- `tests/test.sh` runs the groups `tests/*.xsh` in parallel on the pinned
  runtime. `tests/fake_gh.sh` and `tests/fake_github_server.xsh` are the
  offline GitHub fakes.

## Source

The CLI, tests, and fixtures were imported from
[`joshuarli/jstack` at `60416a4`](https://github.com/joshuarli/jstack/tree/60416a4613668d256b22e9a0b411f43836dd61b2)
and ported from Python to XSH. Keep its record and receipt formats
compatible when updating the import. The usr port allows an explicit gate
policy when the branch has no required GitHub checks.

`src/ghapi.xsh` derives from
[`laputa-systems/stuff` at `04729a0`](https://github.com/laputa-systems/stuff/blob/04729a082b2c07e6b4679c93cb970290665e52e6/repomod/ghapi.py).
Copyright 2026 Joshua Li. See the [Apache 2.0 license](LICENSE-ghapi).
