# CI campaign records and evidence

`ci-campaign` collects GitHub Actions receipts and compares CI experiments.
It uses Python 3.11 or newer and the standard library. `fetch` uses `gh`
when available. The built-in HTTP transport uses `GH_TOKEN` or
`GITHUB_TOKEN` when set.

Run `ci-campaign --help` after syncing the launcher into your home. From
this checkout, run `dotfiles/base/.local/bin/ci-campaign --help`.
The command reference includes an example for each subcommand.

- [Collect and compare evidence](../../dotfiles/base/.agents/skills/optimize-ci/references/evidence.md).
- [Register, screen, confirm, and resume experiments](../../dotfiles/base/.agents/skills/optimize-ci/references/campaign.md).

The campaign coordinator is the sole writer of each record. Files are
replaced atomically. Use `status` for JSON and `context` for the resume
brief. An exit status of 0 means the command completed. Read the verdict
before advancing a campaign. Exit status 1 reports a negative verdict
or an operational failure. Exit status 2 reports invalid input.

## Source

The CLI, tests, and fixtures were imported from
[`joshuarli/jstack` at `60416a4`](https://github.com/joshuarli/jstack/tree/60416a4613668d256b22e9a0b411f43836dd61b2).
Keep its record and receipt formats compatible when updating the import.
The usr port adds Python 3.11 support and allows an explicit gate policy
when the branch has no required GitHub checks.

`ghapi.py` comes from
[`laputa-systems/stuff` at `04729a0`](https://github.com/laputa-systems/stuff/blob/04729a082b2c07e6b4679c93cb970290665e52e6/repomod/ghapi.py).
Copyright 2026 Joshua Li. The local copy uses Python 3.11 typing syntax.
See the [Apache 2.0 license](LICENSE-ghapi).
