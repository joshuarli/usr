# Pull request template

Use this shape for every pull request. A bug-fix pull request follows the `bug-report` skill instead.

## Title

Use a Conventional Commits subject: `type(scope): subject`. Take the scope from the affected component. Use a lowercase imperative, at most 72 characters for the full line, and no trailing period. The same format applies to every new commit and PR, including upstream submissions, even when the target uses a different style.

Check every new commit subject against the branch base before pushing, then check the PR title before opening it. Fix unpushed subjects in place and edit open PR titles when needed. Do not rewrite published commits just to fix formatting.

## Waiting for checks

When asked to monitor a PR, run `pr-watch OWNER/REPO#N --wait` once and keep its handle while doing independent work. Add `--required` for required checks only. Keep separate handles for different PRs. Use the returned head, verdict and failure links to decide what needs inspection. A timeout or missing checks leaves the result unresolved. Check the head again before acting on a verdict.

## Body

Omit any section with nothing verified to say. For upstream PRs, use a link-free, self-contained body: inline the minimal reproduction, exact commands, and decisive output. Use the `bug-report` skill's upstream rule; keep supplementary links in the fork's tracking note. For other PRs, link long logs rather than pasting them.

```markdown
## Summary

What changed and what it affects. One short paragraph.

## Why

The problem or constraint behind the change, and what happened before it.

## Verification

The check that proves the change works and its result.

## Read

The files or symbols that hold the real change. Omit for a small diff.

## Decisions

What the reviewer must decide. Omit when nothing is open.
```
