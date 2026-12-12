# Choose the target across the fleet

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
