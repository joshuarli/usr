---
name: campaign-preflight
description: "Use for /campaign-preflight on a draft campaign in docs/roadmap.md: turn it into a final, sequenced plan an agent can execute unattended, with every major decision answered, early end-to-end parity and correctness-gated optimization, and a fast verification loop: ultrareview for a roadmap campaign."
disable-model-invocation: true
metadata:
  opencode/autoinvoke: "false"
---

# Campaign Preflight

The roadmap, `docs/roadmap.md`, is the only thing the executing agent has once the owner walks away. Preflight edits the draft campaign's section, and its **Sequence** items and **Status**, in place until that agent can run to the end without asking anything, then reports whether it is ready. It does not start the campaign. The method for each design area lives in the skill named for it. For campaign mechanics (workstreams, waves, lane contract, the single roadmap) the roadmap conforms to the campaign reference linked by `orchestrate` instead of restating it.

## The bar

- **Unattended.** No question is left for runtime. Every decision is made in the doc, or delegated with a bound and a tie-break, so the executor has judgment inside the bounds and nothing to wait for. It stops only when every local deliverable is met or every remaining item is parked behind a hard stop. Proof that needs hardware, hosts, or services the executor lacks goes on a **Needs environment** list and does not hold the campaign open.
- **Parity before optimization of the affected behavior, not a global barrier.** Deliver an end-to-end slice early. Start independent conformance, profiling, benchmarks and formal proof where useful as soon as inputs are stable. Optimize a measured bottleneck once its behavior is specified and covered by an executable equivalence check; it need not wait for unrelated feature parity. Defer broad optimization, size work and polish that would impede delivery. Product-performance budgets gate when the owner or the contract requires them. **Exception: reference-driven hillclimbs defer every performance gate and optimization task until the entire admitted functional surface reaches 100% native correctness, not just the affected behavior.** Apply `hillclimb-preflight` for that global gate; correctness and operational safety remain binding.
- **Autonomy with a floor.** The executor makes the judgment calls and records only those a later slice depends on. It also fixes anything egregiously slow or plainly broken that it meets, to thresholds the doc states in numbers. In a hillclimb, repair correctness and bounded execution failures only; park performance-only findings until the global correctness gate.
- **Checkable.** Every deliverable has a proof an agent can run, and "done" never waits on the owner.
- **Delivered in slices.** Each item is a slice with one local acceptance command that runs in minutes. Slices that own disjoint files run in parallel by default; slices that share files run serially. The doc invokes the [parent steering checkpoint](../orchestrate/references/campaigns.md#parent-steering-checkpoint) after each accepted slice.
- **Organized, not padded.** Length follows the work, per [the final doc shape](references/procedure.md#shape-of-the-final-doc). Depth is allowed where it removes a runtime decision or supplies proof. A doc that needs history to be read correctly is not ready.

## Rules

- **Edit the draft in place,** and nothing else. No second plan file and no preflight commentary in the roadmap. A draft that arrives as a separate file is merged into `docs/roadmap.md` and deleted.
- **The code is the truth.** Read it at the current commit. Verify every claim the draft makes about what exists and fix the ones that disagree.
- **The owner owns intent.** Preflight prescribes anything the code, the evidence, or sound practice settles. It asks the owner only for choices that change the product, the contract, or carry real risk, in one batch with a recommendation each, and records the answers as owner decisions with the date.
- **Pre-answer every place the global instructions say ask:** contract changes and anything destructive. For dependencies, name the performance gates they must stay within (for a hillclimb, these apply only after full correctness). The executor cannot ask, so the doc permits it, forbids it, or says exactly how to proceed.
- **Cut repetition, not requirements.** Put the executable core (charter, decisions, sequence, acceptance) first; rationale and research follow as reference. Map every deliverable, criterion, scenario, boundary, and constraint to work and proof, a recorded decision, a non-goal with reason, or an explicit supersession. Keep measurable qualifiers (one authorization per invocation must not become a generic authentication-context test). Delete history, superseded handoffs, checkpoints, and logs.
- **Follow the repo's instructions,** including its scratch-path and verification limits. Time the loop commands; report before running anything expensive.

Read the [procedure, sequencing rules, and final document shape](references/procedure.md) before editing the draft.

## Lenses

For each area the campaign touches, load the skill and ask what decisions it would make the executor stop on. Answer them in the doc now. The design areas are the rows of the `ultrareview` lens table (boundaries, types, config, effects, errors, concurrency, persisted state, untrusted input, tests, navigability), asked of the planned work instead of the existing repo. These rows are specific to a campaign:

| Area | Skill | Pre-answer |
| --- | --- | --- |
| Slices, ownership, steering | `orchestrate` | Slice order, owned files, which slices may run in parallel, and who may revise methods |
| Parity with a reference | `reference-parity` | The reference, and the behaviors and corpus that cover it |
| Failures | `root-cause` | The executor's rule for a failing item: cause before retry |
| Optimization | `make-it-fast`, `benchmark-checklist` | What is measured, how, against what baseline, and the targets |
| Cleanup | `dead-code-archaeology` | What is deleted at the end and how liveness is proven |
| Repeat failures | [`audit-jstack` failures](../audit-jstack/references/failures.md) | Guards for mistakes the campaign is likely to repeat |

**The test:** an agent with only the roadmap and the repo can land the first slice without asking anything, and can tell from **Status** alone what is accepted, what is red, and what is next.

**Report:** the verdict; the owner's answers and the decisions you prescribed, so the owner can overrule them; the loop timings; what you cut or moved to optimization; any material source requirement you superseded and why; what you could not verify; and the launch prompt, which is always "resume the roadmap".
