# Stabilize procedure

Stabilize-mode rules beyond the skill body.

## Queue priority

Prioritize data loss, authorization, wrong results, ownership/lifecycle failures, valid-program rejection, and gates that can report false success. Repair a broken oracle before relying on it; then address reproducibility, build configuration drift, misleading qualification, and small duplication that has caused defects, following dependencies. Include concrete defects found in roadmap/status or source even without a ticket. Ticket unrelated findings for later.

## Repairs

- **Qualification gaps and contracts.** Reduce a bug to a failing behavioral regression, fix its owner, and retain relevant invalid-input controls. Preserve ordering, cleanup, cancellation, resource bounds, authentication, and diagnostics where affected. For a qualification gap, demonstrate that the check detects the claimed failure: a broken reference, zero completed comparisons, an omitted persistence step, or an unobserved execution route must not qualify. Do not weaken checks, change fixtures to avoid the defect, or replace missing evidence with a green summary. When code and docs disagree, establish the intended contract from accepted decisions and callers; park only the decision that evidence and the user's authority cannot settle. Use failed prototypes as diagnostic evidence, not accepted patches.
- **Verify the actual product.** Match checks to the supported execution routes and environments: Linux results cannot close a macOS-only failure, and a mocked or process-kill test cannot establish a stronger hardware or durability claim. Record the precise missing qualification and continue independent repairs.
- **Preserve a trustworthy baseline.** Where source freshness or a before/after claim matters, use existing build and benchmark records to bind revisions, binaries, configuration, fixtures, and cache state to the intended products. Check the artifact actually executed; an admissible old seed is not proof of a new candidate. Refresh only affected measurements under the repository's readiness rules, preserve original oracles and anchors, and report any correctness-driven performance cost. Keep runtime-only and combined consumer/runtime changes distinguishable. Add no second evidence framework and do not optimize while establishing the checkpoint.

## Method

Build a finite, dependency-ordered queue; for each item identify its current witness or missing proof, owner, smallest decisive check, and the work it blocks, with exclusions and conditional prerequisites. Put durable open work in the existing backlog and resume plan, with no new tracking system. Take the first unblocked repair, reproduce or qualify its gap, implement it, and run its owning gate; if the proposed fix breaks a supported caller, repair the diagnosis before changing the contract. Continue independent work when one item is blocked. After integration, rerun only checks whose evidence could have been invalidated. At the checkpoint give every selected item a disposition: fixed and verified; already fixed with evidence; implemented awaiting qualification; blocked with an unblock condition; or deliberately deferred. Update the existing roadmap/status with the repair checkpoint, remaining blockers, and next campaign entry point, and keep that campaign paused unless the user also requested its resumption.
