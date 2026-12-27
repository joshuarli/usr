---
name: hillclimb-preflight
description: "Use for /hillclimb-preflight on an open-ended campaign that agents iterate toward a reference (a port, a rewrite, a parity or conformance target): judge whether weaker agents can run it indefinitely without drifting, gaming or stalling, then fix the plan and tooling until they can."
disable-model-invocation: true
metadata:
  opencode/autoinvoke: "false"
---

# Hillclimb Preflight

A hillclimb is a campaign with no fixed end in sight: agents repeat one loop (pick the next gap, close it, prove it, commit) against a reference until the reference is matched. `campaign-preflight` makes a bounded plan executable. This skill checks the loop itself. An agent with less judgment than the one that wrote the plan has to be able to run it for weeks. The bar is that the loop stays honest when the agent is not.

## Verdict first

Read the campaign doc, its ticket queue, the progress tooling and the reference at its pinned revision. Then answer the owner's question before changing anything: can this run indefinitely, and if not, what breaks first. Measure the distance: the size of the reference against what exists, and how far the progress metric has moved. A plan that is sound for its next milestone but has no shape after it fails the bar.

## The bar

Each of these must hold. Fix the ones that don't, in the plan, the tooling or the tickets.

- **Correctness first, globally.** Freeze the complete admitted functional surface and define a separate full-campaign native correctness gate: 100% of required cases in every applicable profile, no incorrect results, unsupported required behavior, hidden delegation, unresolved correctness debt, or unverified required checks. Individual milestones, modules and fast paths do not unlock optimization. Until this gate closes with independent evidence, defer all product performance gates and optimization work (speed, throughput, latency, memory, binary size, build-time tuning and performance-only refactors) to a subsequent phase. No performance threshold may block a correctness landing or determine its score, donor, or architecture. Reference baselines or incidental timings are informational only, not gates; bounded termination, cancellation, resource safety and evaluator capacity remain correctness/operational requirements, not optimization loopholes. If a case cannot complete within a practical verification bound, fix only what is required to prove its behavior. This hillclimb-specific rule overrides general campaign-preflight and reference-parity allowances for early optimization.
- **An oracle the agent cannot steer.** The reference is pinned, runs unchanged, and the comparison has negative controls that fail on a wrong result, a missing case and a hang. Inputs are never edited to pass. Exclusions are listed with reasons; none is silent.
- **Fixed targets, frozen before the work.** Every milestone has a named closing set (test ids, files, programs) committed before work on it starts. The agent never grades itself against a set it chose while doing the work. Wording like "the newly supported cases" or "the selected tests" with no list is a defect.
- **Progress that is recorded and ratcheted.** A committed baseline file and one command that recomputes it. The command fails when something that worked stops working. Have both a lagging metric (passes) and a leading one (distance per unit: missing features per file, failing checks per module), because integration-heavy suites keep passes near zero for a long time. The baseline is updated only by the command, in the same commit as the change that moved it, and any loss is explained in the commit body.
- **The reference's own limits have a rule.** When the reference refuses, crashes on or contradicts its own docs for an input, the plan says what to do (match it, or stop for an owner decision) before an agent meets the case.
- **Owner checkpoints at milestone boundaries.** The executor drafts the next milestone's tickets and closing set and then stops for approval. It never files and works its own next goals in one run. Inside a milestone it has full authority.
- **Independent review at each gate.** A fresh-context reviewer, ideally a stronger model, checks the core representations and the diff since the last gate against the reference before the gate closes. A defect it finds becomes a ticket ahead of new work.
- **Stuck detection.** A ticket has a bound: a number of sessions or attempts without the leading metric moving. Past the bound, the agent parks it with what it learned and moves on. A loop with no stuck rule spins forever on the hardest ticket.
- **Mechanical next step.** One command or one documented rule names the next ticket. Tie-breaks are written down. Every stop condition is listed with what unblocks it.
- **Guards for repeated mistakes.** A defect class seen twice becomes a lint, test or ratchet rule, not a reminder in prose.
- **One executable experiment contract.** After the full correctness gate closes, when the loop optimizes a measurable outcome, the workload, corpus, oracle, metric, constraints and acceptance rule live in a committed definition. [`experiment`](../../../../../tools/experiment/README.md) snapshots each candidate and remeasures the accepted implementation alongside it, so a changed evaluator or fixture invalidates the comparison instead of manufacturing a win. The loop keeps rejected candidates reachable for later reconsideration.

## Dry run

After the fixes, commit them locally and give a read-only scout-tier agent, routed by `orchestrate`, a clean worktree at that commit and only the campaign's launch phrase. It must name the current milestone and next ticket, the full correctness gate that unlocks optimization, the exact commands it would run before committing, when it would park and when it would stop, and every instruction it found ambiguous, contradictory or missing. It must also name every way it could make the numbers move without real progress. Its author cannot see the gaps this exposes. Fix each finding or record why it stands, then push.

## Rules

- **The code is the truth.** Run the progress tooling at the current commit; do not trust numbers in prose. Record the baseline the fix produces.
- **The owner owns intent.** Choosing a closing set, the reference-limit policy and the checkpoint cadence change what the campaign promises. Draft each from evidence, with a recommendation. Commit it as a proposal the executor treats as binding until the owner overrules it, and list it in the report so the owner can do that.
- **Edit in place.** Change the existing campaign doc, ticket queue and tooling. Do not write a second plan or put preflight commentary in the doc.
- **Follow the repo's instructions,** including its verification limits and commit rules.

**The test:** an agent that has only the repository, given "continue the campaign", either makes measurable progress or stops at a named checkpoint. It can never report progress the ratchet does not show.

**Report:** the verdict and what breaks first; the distance measured; each fix with its proof; the proposals the owner should confirm or overrule; and what is still unverified.
