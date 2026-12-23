# CI campaign records and evidence

`ci-campaign` collects GitHub Actions receipts and compares CI experiments.
It is XSH on the pinned runtime in `bootstrap/xsh-runtime.lock`; the
launcher `dotfiles/base/.local/bin/ci-campaign` acquires the runtime through
`bootstrap/xsh-run` and needs no Python.

`fetch` reads github.com unless `GITHUB_API_URL` or `GH_HOST` names another host.
It refuses to run when the two disagree. It uses `gh` when available, or built-in HTTP
when `gh` is missing or cannot address the URL, such as a plain-HTTP loopback
server. HTTP follows `gh`'s token rule: `GH_TOKEN` or `GITHUB_TOKEN` for github.com,
and `GH_ENTERPRISE_TOKEN` or `GITHUB_ENTERPRISE_TOKEN` for any other host. Tokens go
only over https or to loopback. An `/api/v3` base sends GraphQL to `/api/graphql`.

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

Use `--attempt N` for an earlier attempt present in that receipt. The JSON
keeps abnormal and untimed jobs, lists selected jobs' steps, and counts
omitted timed successes. Job creation-to-start time can include dependency
waiting. A queued job has no completed creation-to-start interval, even if the
provider supplies a placeholder start timestamp. Its `waiting_as_of_receipt_s`
is observed from job creation to the saved receipt time; `running_as_of_receipt_s`
is the elapsed observed time for an in-progress job. Missing or inconsistent
timestamps leave these fields null. These are provider job observations, not a
required-gate or critical-path verdict.

The campaign coordinator is the sole writer of each record. Files are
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
  runtime. `tests/fake_gh.sh` and `tests/fake_github_server.sh` are the
  offline GitHub fakes; the server needs `nc`.

## Source

The CLI, tests, and fixtures were imported from
[`joshuarli/jstack` at `60416a4`](https://github.com/joshuarli/jstack/tree/60416a4613668d256b22e9a0b411f43836dd61b2)
and ported from Python to XSH. Keep its record and receipt formats
compatible when updating the import. The usr port allows an explicit gate
policy when the branch has no required GitHub checks.

`src/ghapi.xsh` derives from
[`laputa-systems/stuff` at `04729a0`](https://github.com/laputa-systems/stuff/blob/04729a082b2c07e6b4679c93cb970290665e52e6/repomod/ghapi.py).
Copyright 2026 Joshua Li. See the [Apache 2.0 license](LICENSE-ghapi).
