---
name: hillclimb
description: "Use for /hillclimb to execute a qualified reference-driven port, rewrite or parity campaign: select the next gap mechanically, implement, prove and land it against a frozen oracle until the entire admitted functional surface is correct, then optimize."
disable-model-invocation: true
metadata:
  opencode/autoinvoke: "false"
---

# Hillclimb

Execute a reference-driven campaign, not an arbitrary optimization search. This is the provisional execution protocol extracted from xgit's worker/coordinator method. Repository-local executable adapters are authoritative until shared tooling is qualified through xgit and XFX; do not assume a generic hillclimb CLI exists. `hillclimb-preflight` certifies the loop; `reference-parity` defines equivalence; `orchestrate` owns delegation and scope; `experiment` evaluates post-correctness optimization. Reuse them rather than creating a new harness.

## Absolute phase boundary

**Complete first, optimize later.** Before the entire admitted functional surface reaches 100% independently verified native correctness, no performance gate, performance-only work, profiling/tuning campaign, or optimization lane is allowed. This includes runtime, startup, throughput, latency, memory, binary size, build time and other efficiency targets. A passing subsystem or milestone is not permission to optimize it. Do not choose a donor or architecture by performance before full correctness; favor the simplest correct implementation. Reference baseline or incidental timings may be recorded without gating, ranking or rejecting a correctness change. Termination, bounded resources, cancellation, durability, security and the ability to run a trustworthy evaluator remain correctness/operational requirements. Repair only the defect preventing a correct outcome or runnable proof; park broader tuning. This rule takes precedence over general campaign skills allowing early optimization.

Full correctness means all required cases in every frozen applicable profile pass through the implementation itself; zero required unsupported cases, incorrect results, hidden fallback, unresolved correctness debt or missing required evidence. Document and approve true out-of-scope cases separately; exclusions cannot manufacture completion. Native qualification and independent review close this gate. Then freeze that correctness baseline and open a separate optimization phase with its own workloads, measurements and thresholds; never trade correctness for speed. No owner milestone approval is implied by this skill.

## Coordinator

1. Read the current roadmap Status, repository instructions, exact oracle pin, admitted case ledger, existing claims and last accepted revision. If the loop is unqualified or lacks mechanical proof, use the documented `hillclimb-preflight` procedure within the requested scope; establish the missing minimum before dispatch. Do not create a second roadmap.
2. Use the repository's next/status operation or its documented deterministic equivalent. Prioritize regressions, false successes and shared blockers, then ready units that unlock the most required cases. Schedule disjoint units only; dependencies must be met. Reserve verification capacity and obey usr host/agent admission limits.
3. Claim one unit per worker in an isolated worktree with exclusive file/module ownership, pinned base and machine-generated brief. Brief specifies oracle, exact case IDs, owned paths, required shared interfaces, acceptance command, stop conditions and allowed effects. Reuse existing worktree leases and orchestrate. No worker edits the evaluator, baseline, corpus, pins or another worker's files.
4. Review the actual diff independently: implementation rather than fixture recognition, real state effects, explicit unsupported behavior, no silent fallbacks, correct shared-module ownership and preserved tests. Ask for missing interfaces instead of allowing a private substitute. Confirm provenance for ports.
5. Integrate in an isolated worktree, run the unit and affected-caller gates, independently recompute the ratchet, verify exact candidate identity and compare case IDs against the frozen baseline. Update main only if the integrated result meets its acceptance and expected head still matches. On failure leave main and baseline intact. Retain the branch and evidence; retire only accepted claims. Full sweep after shared changes and periodically (default ten landings), native no-fallback qualification at milestones. Respect owner checkpoint rules from preflight.

## Worker loop

1. Read the brief, nearest donor code and pinned reference tests. The reference defines behavior, not the donor's incidental design.
2. Replay the lowest causal failing case; compare reference and candidate outputs, errors and effects. Aggregate repeated failure signatures before writing independent patches.
3. Implement the smallest general behavior that closes the gap, using shared interfaces; unsupported required behavior remains a visible failure. Run focused cases and retained regressions.
4. Commit each verified improvement within scope. Do not change the denominator, normalize away differences, weaken tests or disguise delegated behavior as native. Stop after two attempts without measurable progress for coordinator diagnosis; split, repair interface, or escalate under orchestrate. Park after a third nonprogress attempt with reproducer and explicit unblock condition.
5. Return exact revision, commands and exit statuses, case-level before/after, remaining debt and acceptance verdict. A narrative is not acceptance.

## Durable score

For trusted adapters that emit version 1 reports, [compare.xsh](../../../../../tools/hillclimb/README.md) checks exact identities and prior passes. The coordinator verifies the source of both reports and runs the project evaluator independently. Never use a worker-supplied report to authorize landing.

A pinned, protected corpus and evaluator produce stable case identities per profile. Separate native pass, unsupported, incorrect, blocked, delegated, untested, excluded and reference failure. Track leading metrics for diagnosis, never instead of native passing cases. Require no loss of previously accepted native case IDs; compare identities, not totals. Denominator or oracle changes are reviewed new epochs, not progress. A missing case, modified evaluator, wrong output, hidden fallback and hung subject must be rejected by controls. Store evidence and claims durably in Git and the existing repository conventions; do not invent progress when no executable gate is available.

## Stop and report

Continue through ready units inside the approved milestone. Stop at owner checkpoints, the completed correctness gate, a hard authority boundary, or when all remaining units are blocked. At full correctness, report qualification and the proposed separate optimization phase before beginning it unless already explicitly authorized. Report the exact accepted revision, profile counts and denominator, incorrect/unsupported/blocked cases, independent checks, parked performance work, next unit, and any unverified evidence. The provisional skill is not a claim that shared executable infrastructure has been implemented.
