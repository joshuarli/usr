# Verify GitHub Actions changes

- **Timing.** The jobs API is the source of per-step truth; `gh run view --job <id> --log` needs `-R <owner>/<repo>` outside the repo.
- **Dispatch gating.** A release workflow may require green CI for the exact SHA (a `require-green-ci.sh` step). Wait for every non-release run on that SHA to complete before dispatching; a merge after that check moves the SHA and aborts the dispatch.
- **Prove the cache entry exists.** `gh api repos/OWNER/REPO/actions/caches --jq '.actions_caches[]|[.key,.size_in_bytes]'` must list the new key at a plausible size after the first green run; a restore step taking about a second means it restored nothing. Common silent failures:
  - **Save needs a green job.** `actions/cache` saves only when the job succeeds, so a cold run that fails, even in an unrelated final step, never fills the cache.
  - **Files written inside a container.** Files the container writes as another user, or with mode `0600`, make the post-job `tar` fail with "Permission denied", and nothing is saved. Hand the cache directories back with `sudo chown -R "$(id -u):$(id -g)"` after the container exits.
  - **The cache capacity limit.** Buildx `cache-to: type=gha,mode=max` stores every intermediate layer and can fill the repository's cache capacity, after which least-recently-used eviction removes the compile cache. Read the repository's actual cache policy and current usage with `gh api repos/OWNER/REPO/actions/cache/usage`; never hardcode the default limit. Use `mode=min` when the image build is cheap.
- **Cache scopes.** Docker/buildx `cache-from` only reads. Add `cache-to: type=gha,scope=<key>` with the same scope to populate it, using `mode=max` only when intermediate layers are expensive and the capacity allows it.
- **Concurrency.** Groups cancel superseded runs; check the key does not serialize unrelated jobs.
- **Which workflow runs.** A `pull_request` run uses the workflow from the PR branch (same-repo), so the new shape is exercised there; `push` on the default branch uses the merged version.
- **Disabled-on-PR suites.** A job turned off on PRs (`vars.X != 'off'`) but required at release time moves its failure to the release. Budget it deliberately; never call a release green on PR-only evidence.
For concurrent experiments, follow the [campaign procedure](campaign.md).
