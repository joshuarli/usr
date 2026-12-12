---
name: baskingspot-resync
description: "Use for /baskingspot-resync: resync big-pile-of-zig with Baskingspot upstream by comparing pinned imports with current default branches, adopting relevant new repositories, and refreshing upstream draft pull requests when requested. Skip donor snapshots from other owners and routine dependency bumps unrelated to Baskingspot."
disable-model-invocation: true
metadata:
  opencode/autoinvoke: "false"
---

# Resync Baskingspot imports

1. In `~/repos/big-pile-of-zig`, read `AGENTS.md` and the upstream tracking and brand exclusions in `docs/provenance.md`. Use `provenance.json` for source commits and destinations. Keep the comparison evidence in `.work/tmp/` and apply changes in an isolated worktree.
2. List every page of the live inventory with `gh api --paginate 'orgs/baskingspot/repos?per_page=100&type=all'`. Match repositories to the manifest by upstream identity. Record each default branch and its exact head. Compare tracked commits with those heads and account for selective backports already recorded in the manifest. If the base is missing or the histories have diverged, inspect them before applying anything.
3. Review changed commits and files for behavior, bug fixes, dependency changes, and useful test coverage. Apply coherent changes to the current local tree. Preserve local build wiring, compiler selection, intentional divergences, and brand exclusions. Skip unrelated deployment, CI, and branding changes. Group upstream changes that require each other.
4. For an untracked repository, check its license, Zig baseline, dependency graph, overlap with existing modules, and a concrete consumer or capability. Adopt relevant code under `libs/`, `tools/`, or `support/` as appropriate. Retain licenses and notices, wire local dependencies and build checks, and record the source revision and import boundaries. Preserve explicit exclusions such as `bs`. Record why each unadopted repository was deferred or excluded.
5. Name upstream commits in the landing commits. Update `provenance.json` and `docs/provenance.md` together. Advance a tracked base only through the range reviewed and accounted for. For a selective backport, record the exact upstream commit and keep the base until the rest of the range is accounted for. Run affected checks and tests through `./zig`. Include the relevant export or compatibility gate when package wiring changes.

## Refresh upstream drafts when requested

Start from the upstream-draft section of `docs/roadmap.md`, `upstream-draft` issues, and candidate branches or draft PRs in the verified owned forks. Check fork ancestry by full repository name. Review integrated local changes within imported paths for focused upstream candidates.

Compare each candidate with the current upstream tip and upstream issues and PRs. If upstream has fixed it, record the resolution. Otherwise refresh the focused branch in its owned fork, verify its regression on the current base and candidate, and use the `bug-report` skill for a defect report. Keep build adaptations and monorepo-only changes out of the submission.

Apply the third-party posting rules in `~/.agents/instructions/owned-tools.md`. When the owner authorizes submission, open each verified pull request ready for review unless the owner requests draft status. Record its URL beside its source branch or stock item. If a candidate is held, record the exact approval, evidence, or access still needed.

**Report:** Landed imports and their checks, reasons for deferrals, and the URLs or disposition of reviewed drafts.
