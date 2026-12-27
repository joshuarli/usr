---
name: simplify
description: "Use for /simplify, before a session's first code commit, or for consequential design choices or demonstrated avoidable complexity in the current change. Skip when already loaded this session (reuse the checklist), and for docs-only or test-only commits and unrelated cleanup."
metadata:
  opencode/slash: "true"
---

# Simplify

Leave less for a maintainer to understand or keep consistent, with supported behavior and performance unchanged. A justified no-op is a success.

**Requested simplification or consequential design:** follow the [full workflow](references/workflow.md) instead of this checklist.

## Before a commit

Load this once per session. For later commits, apply the checklist from memory. Read only your own diff and fix what you find in place: no separate audit, delegation, or report.

- **Unused:** remove fields, parameters, branches, helpers and dependencies that nothing in the change needs.
- **Duplicated:** merge facts, defaults or logic the change now states twice; reuse an existing helper.
- **Speculative:** drop options, wrappers, fallbacks and extension points without a current consumer.
- **Superseded:** delete the path this change replaced, with its tests and docs.
- **Indirect:** inline a layer or state that only forwards or mirrors another.

Keep requested behavior, validation, error handling, trust-boundary checks and regression tests. Removing supported behavior needs authorization: report it, don't do it. Leave code outside the change alone. Rerun the narrowest check covering any edit.

**The test:** each remaining piece of the diff has a present need you can name.

**Report:** nothing extra; mention a simplification only if it changed the result.
