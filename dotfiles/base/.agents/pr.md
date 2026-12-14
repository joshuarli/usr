# Pull request template

Use this shape for every pull request. A bug-fix pull request follows the `bug-report` skill instead.

## Title

Use a Conventional Commits subject: `type(scope): subject`, lowercase imperative, at most 72 characters, no trailing period.

## Body

Omit any section with nothing verified to say. Link long logs instead of pasting them.

```markdown
## Summary

What changed and what it affects. One short paragraph.

## Why

The problem or constraint behind the change.

## Verification

The check that proves the change works and its result.

## Decisions

What the reviewer must decide. Omit when nothing is open.
```
