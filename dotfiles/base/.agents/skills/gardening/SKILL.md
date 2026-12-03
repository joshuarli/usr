---
name: gardening
description: "Apply when asked to garden, sweep, pick low-hanging fruit, clear easy chores, or work through small maintenance items. Do safe mechanical work first, including straightforward P3/P4 tickets and simple P2s, plus proactive small simplifications. Skip campaign load-bearing work, paused or foreign lanes, difficult design decisions, destructive cleanup, and broad rewrites."
---

# Gardening

Gardening clears the brush around the real work so a paused or future campaign can proceed smoothly. It is not a campaign lane and never resumes one. It takes the small, boring, mostly mechanical work out of the way: green automated PRs, easy tickets, lint or policy chores, tiny simplifications, missing ignores, stale generated artifacts, small dead-code removals, and low-risk test or documentation repairs.

## Rules

- **Map the perimeter before touching anything.** Read the repository roadmap/status, backlog, ownership notes, open PRs, branches, worktrees, paused-campaign notices, and override files that apply. In the fleet, also read catalog exemptions and check for existing work. Identify what is load-bearing to active or paused campaigns and treat it as a fence, not as material to refactor.
- **Never disturb campaign load-bearing state.** Do not touch in-progress or parked campaign branches, recovery worktrees, pinned compatibility paths, migration scaffolding, experimental ownership boundaries, or files whose shape a campaign is about to replace. Do not “helpfully” rebase, reset, close, or merge them. Adjacent work is in scope only when it cannot invalidate the campaign's evidence or force a redesign.
- **Low-hanging fruit comes first.** Prefer work in this order: already-green mechanical PRs; deterministic lint/policy/tool-pin fixes; P4 then P3 tickets; straightforward P2 tickets with no design decision; then proactive small chores found in the repository. A P2 is eligible only when its fix is obvious from the ticket and existing tests or policy already encode the design.
- **Backlog health is fruit.** Where a repository has a `todo` backlog, run its validator before selecting tickets. Repair malformation only when the repair is mechanical and content-preserving: `todo fmt` for ordering, plain Markdown for decisions that are not tickets, and migration of unsupported legacy fields into valid problem or recommendation text without dropping evidence. Use the `todo` CLI for real additions or closures. Never use backlog repair to reinterpret, close, or redesign campaign work; if the right semantic disposition is uncertain, leave the ticket intact and report or file the question instead.
- **Slightly risky means reversible and narrow.** When the owner permits slightly risky work, include mechanical behavior-preserving refactors, small simplifications, dependency or runner updates with decisive CI, and deletion of demonstrated dead code. It does not mean difficult architecture, protocol or contract changes, force-pushes, destructive cleanup, releases, credential changes, production mutation, or weakening tests.
- **Reject false fruit.** Skip items with unresolved owner decisions, missing facts, tricky migration ordering, uncertain performance semantics, broad blast radius, or no narrow check. Do not manufacture churn, speculative abstractions, formatting sweeps, or cosmetic rewrites just to appear productive.
- **Work one logical change at a time.** Use the owning repository's workflow. A bug gets a failing test first. Keep compatibility and contract obligations. Close a completed ticket through the owning backlog procedure in the same commit. File newly discovered non-trivial work instead of expanding the current run.
- **Use existing owners and gates.** `todo` owns backlog records, `delete` owns complete removals, `dead-code-archaeology` owns compatibility questions, `cleanup` owns disk reclamation, `repomod` owns fleet publication flows, and the coding-standards gate owns final review. Do not restate or replace their procedures here.
- **Verify narrowly, then widen only for integration risk.** Run the smallest decisive check for each change, reuse still-valid evidence, and state pre-existing failures separately. Stop when only design-heavy, blocked, or campaign-adjacent work remains.

## Method

1. Build a small ordered queue from tickets, open mechanical PRs, policy findings, and direct inspection. Check backlog validity first and repair mechanical malformation before relying on the tickets. Record why each excluded item is unsafe or not fruit.
2. Take the first independent item, confirm no active or paused campaign depends on its current shape, implement it, and verify it.
3. Commit or use the repository's PR flow as instructed. Repeat in dependency order while the fruit remains cheap and unblocked.
4. Before finishing, run the applicable standards gate and confirm the working tree and background processes are clean.

**The test:** every completed item was small, independently justified, verified, and outside campaign load-bearing state; every skipped item names its fence or blocker; and the next campaign has less grunt work waiting, not a new conflict.

**Report:** the queue considered; items completed with commits/PRs and checks; proactive fixes found beyond tickets; skipped or blocked items with the exact fence, missing decision, or evidence needed; anything left unpublished; and confirmation that no paused or in-progress campaign state was touched.
