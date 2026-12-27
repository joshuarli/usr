---
name: bug-report
description: "Apply when writing a bug report, an issue, an `Upstream draft:` issue in a laputa-systems fork, or a bug-fix pull request description, for any repository. Produces a short, exact report with a pinned reproduction that fails on the base and passes on the fix. Skip internal TODO tickets (use todo) and chat summaries."
---

# Bug Report

A report is short, exact and reproducible. Every sentence is a verified fact. One defect per report.

**The reproduction is minimal.** It shows the crux of the defect and nothing else: the fewest files, lines, dependencies, build steps and inputs that still fail on the base and pass on the fix. Cut every step, flag, file and line whose removal keeps that result; if the defect needs one call, the program makes one call. A reader should see the defect at a glance.

**The reproduction is self-contained.** A stranger on a clean machine with only Docker (or QEMU) and network access must get the same result by pasting it. It must not depend on anything local to us: no checkouts, worktrees, `.work/` or `.out/` paths, locally built binaries or images, caches, registries or mirrors only we can reach, environment variables, credentials, dotfiles, or files the report does not inline or fetch by pinned URL and checksum. If it needs a file, inline it (heredoc) or fetch it by full commit or checksum.

**Upstream PR bodies are link-free.** Inline the full minimal Dockerfile,
script, fixture, and commands the reviewer must copy. Paste the decisive
error and success output; don't delegate it to a log, artifact, gist, or
recipe link. Use plain repository names, full commits, and `path:line`
references instead of hyperlinks. Network fetches inside the inline recipe
are allowed only for inputs pinned by full commit, digest, or checksum;
never fetch the reproducer itself. Keep optional evidence links outside the
proposed PR body in the fork's tracking note. Before filing, check that the
body remains runnable and understandable after removing every hyperlink.

## Shape

- **Title**: a Conventional Commits subject for both issues and pull requests, even where the project's own titles use another style: `type(scope): subject`, lowercase imperative or defect statement, at most 72 characters, no trailing period. An issue uses `fix(scope): <defect>` (`fix(vz): warm forks of running linux guests cannot reach their network`); a fix pull request uses `fix(scope): <change>` (`fix(vz): give each linux guest its own vmnet network`). Take the scope from the affected component.
- **Body**, in this order. Omit a section that has nothing verified to say.
  1. **Summary**: one paragraph naming the defect and its consequence, pinned to `OWNER/REPO@<40-hex commit>`, with `path:line` references at that commit (plain text in upstream PRs). Name a release only alongside its commit.
  2. **Environment**: one line, listing only what bears on the defect, with exact versions: OS release and architecture, `uname -sr`, the relevant toolchain (`rustc 1.99.1 (<hash>)`, `clang 23.1.3`), and the CPU model or flags or the QEMU version, machine and `-cpu` when the defect depends on them.
  3. **Reproduction**: the commands, then the smallest self-contained, pinned environment that exercises the defect.
     - Default to a Dockerfile. Pin the base image by digest and fetch sources by full commit (`ADD https://codeload.github.com/OWNER/REPO/tar.gz/<sha>`).
     - When the defect depends on the CPU, kernel or devices, use QEMU (for example TCG with `-cpu Haswell,-bmi2`), with any guest image pinned by checksum. A Dockerfile that builds the QEMU run is fine.
     - The final step asserts the defect, so it fails on the base commit and passes on the fix.
     - Paste the decisive output lines verbatim.
  4. **Fix** (pull requests only): what changed and why, in at most three sentences, naming `laputa-systems/REPO@<40-hex commit>` when it is a fork candidate.
  5. **Tested**: that the shown reproduction ran unchanged against both commits, plus the project's own checks that passed. Add a benchmark table only when the change can affect performance, with method, sample count and spread.
  6. End with the verification evidence. Bisect only when the owner asks.

## Wording

- No hedges or unexercised scope: no "some", "may", "probably", "older versions", or CPU, OS or configuration classes the reproduction did not run.
- A claim the reproduction cannot show needs a `path:line` at the pinned commit, or it is cut.
- No "What/Why/How" headings, background essays, thanks, or restating the title.

## Before filing

1. Confirm it still fails on the tip of the upstream default branch: run the reproduction against that commit, and pin the report to it (cite the release commit too when the consumer pins a release).
2. Search the upstream tracker (open and closed issues and pull requests) for duplicates. A duplicate does not stop the report when ours adds a better reproduction or a fix; identify it in the summary (for an upstream PR, put `OWNER/REPO#N` in backticks so it stays plain text).
3. Minimize: remove each step, line and dependency in turn and keep only those whose removal changes the result.
4. Run the reproduction exactly as pasted, against the base and the fix, from an empty directory with `docker build --no-cache` (or a fresh QEMU scratch directory) and no local build context beyond the pasted files. Confirm the quoted output matches.
5. Check that every commit is 40 hex characters and every image is pinned by digest.
6. Post only where you are allowed to. Repositories outside `joshuarli` and `laputa-systems` need Joshua's explicit consent per post; otherwise file it as an `Upstream draft:` issue in the `laputa-systems` fork (see `~/.agents/instructions/owned-tools.md`).
7. Check the proposed title and each new commit subject against the [Conventional Commits rule](../../pr.md#title). Do not copy a different upstream title style.
8. Open a verified pull request ready for review unless the owner requests draft status. Use GitHub's draft status for authorized work in progress. After opening, report any maintainer approval GitHub requires for contributor workflows.

## After opening a pull request

Watch it for about an hour after opening it, and again after each push, so automated reviewers (Bugbot, Copilot, CodeRabbit, CI) can post. Poll its reviews, review comments, issue comments and checks every few minutes with `pr-watch OWNER/REPO#N --since <last-seen timestamp>`, which prints only what is new as JSON, rather than sleeping through the hour.

For each comment, verify the claim against the code before acting:

- **A real defect:** fix it on the same branch with a regression test, rerun the reproduction and the affected checks, and push a new Conventional Commits commit (no force-push unless the project asks). Reply to the comment with the commit and what the test shows, then resolve its thread.
- **A false or out-of-scope finding:** reply once with the `path:line` evidence or the reason, and leave the thread for the maintainers.
- **A change to the report's claims:** update the pull request body so it still matches the code.

A push restarts the hour.

**Report:** the report's URL or the draft text, the review comments received and how each was handled, the reproduction runs (base failing, fix passing) with their decisive lines, and anything cut for lack of evidence.
