# Evaluate agent text

Use this procedure when a refresh retains or removes agent instructions, rules, or skills. The controller owns the experiment. Solvers receive only their task and assigned condition. Do not inject this procedure into solver context unless it is explicitly part of the text under test.

## Freeze the experiment

1. Save the pre-refresh text, per-file byte inventory, and claim ledger. Finish executable enforcement first and commit one common code baseline. Use the same implementation, tests, skill scripts, build inputs, dependencies, and tools in all conditions.
2. Select one or two representative unfinished real repository tasks. Include an ordinary change and, when possible, a task that stresses a claimed domain constraint. Define observable acceptance criteria, automated probes, stress cases, and anchored judge criteria. Do not score instruction obedience or verbosity.
3. Preregister the exact task prompts, rubric, score scale, task weights, hard correctness gates, comparison order, numeric prune threshold, and failure policy. Freeze the solver model/version/reasoning settings, harness version, tool access, resource limits, judge model/settings, and randomization seed. Use three replicates per task per condition: nine runs for one task, eighteen for two.
4. Store the plan, claim ledger, rubric, probes, text manifests, condition commits, and their hashes in retained evidence before any solver run. Freeze required/enforceable versus discretionary claim status too; do not invent exemptions after seeing results. Keep grading inputs and condition mappings outside solver snapshots. Keep raw transcripts and results outside the target's instruction routing. If any frozen input changes, start a new experiment; do not pool old scores.

Choose the decision rule now. This default can be replaced only before running:

- Score each task on a fixed 0–10 scale. Use the median of its three valid replicates, then the equally weighted mean of those task medians.
- A condition with any hard correctness-gate failure is ineligible for selection. Task failures still count in the declared score; they are not infrastructure exclusions.
- Start with no incumbent and consider eligible C, B, then A. The first eligible condition becomes the incumbent. A larger condition replaces it only if its aggregate improves by at least 2.0 points and no task median falls. If none is eligible, make no eval-based pruning decision.
- Preregister that C has the fewest text bytes, B is next, and A is largest. Report both available bytes and observed exposure. If two conditions are identical, record that fact; do not count them as independent evidence.
- Allow at most one replacement for a documented infrastructure-invalid slot, using the same settings and condition. Retain both attempts. Stop at the fixed matrix; do not rerun a poor valid result or extend sampling until a preferred set wins. Any missing valid slot makes the decision incomplete.

Treat this as a bounded pilot. Three replicates and one or two tasks do not establish universal model behavior or statistical significance.

## Construct text-only conditions

Build the following conditions on the common baseline:

| Condition | Agent text exposed |
| --- | --- |
| A | The saved full current instructions, skill catalogue, skill bodies, and extra docs available in the original setup. |
| B | An explicitly enumerated domain-only subset: repository-specific constraints and navigation, with generic process prose removed. |
| C | Minimal root instructions only; zero optional skill metadata, skill bodies, or extra agent docs available or injected. |

Define the exact file and prompt-field sets, root text, and generated projections for each condition. Keep executable skill helpers installed identically on all sides; ablating a skill's implementation would change the experiment. Human-facing docs and legally required text can remain as repository artifacts, but must be inaccessible as extra agent text in C. If a file is a runtime input, fixture, embedded resource, or executable example, hold its bytes fixed. Record any unavoidable shared text and narrow the hypothesis; do not claim strict C isolation when extra text remains exposed.

Check every condition against the baseline using the bundled [helper](../scripts/docs-refresh-audit.py):

```sh
python3 /path/to/docs-refresh/scripts/docs-refresh-audit.py compare \
  --root /path/to/repo --base BASE --candidate CONDITION \
  --allow AGENTS.md --allow .agents/skills/example/SKILL.md
```

Supply exact paths, not directory wildcards. The helper compares complete recursive Git trees and rejects differences outside the allowlist, executable or symlink entries, non-text blobs, and mode changes. Check A, B, and C, including additions and deletions. Inspect every allowlisted path for code consumers first: UTF-8 text is not necessarily non-executable. The helper establishes a file-level boundary, not semantic purity or runtime isolation. For inline configuration prompts, prove parsed non-text configuration is identical with a targeted check, or keep the file fixed and declare that limitation.

Capture the effective harness configuration, mounted tools, external/global instructions, environment inputs, and injected prompts too. Tree equality alone does not freeze these. Verify the executed snapshots match the checked commits, and record dirty/untracked files and generator output before each run.

## Isolate and audit exposure

Use a fresh session with no inherited conversation, coordinator analysis, memory, handoff, or previous answer for every replicate. Use independent clean exported snapshots with disposable seed commits, or equivalent enforced isolation. A normal worktree shares Git history and lets a solver recover removed text with `git show`; it is not sufficient by itself.

Disable home and parent instruction discovery, shared skill catalogues, retrieval, sibling-run access, and caches that carry semantic state. Keep the same permitted tools and network policy across conditions. Prevent access to original repositories, global copies, hidden probes, condition maps, and other transcripts. Do not let controller delegation wrappers silently reintroduce the removed text. Randomize or interleave the run order with the registered seed. Record provider, model, session, and working-directory identities.

Retain the effective input context and complete tool transcripts. Audit each document or skill as:

| Exposure | Evidence |
| --- | --- |
| Injected | Its body was automatically supplied before a file read. |
| Advertised | Its name or description appeared in a catalogue. |
| Opened or searched | Record the path and returned content or snippets. Search results count as exposure. |
| Present but unexposed | Available on disk, with neither injection nor a read observed. |
| Absent | Excluded from the condition. |
| Unknown | The harness cannot establish its exposure. |

Report never-opened files separately from never-exposed files. A skill body in the system prompt is exposed even without a tool read. Preserve original transcripts for the controller's leak audit; do not show them to the judge.

Flag original-history access, sibling files, excluded instructions, inherited context, and evaluator leakage. Contamination or unobservable exposure of the text under test invalidates the causal comparison. Record shared opaque provider context as a limitation. If the harness cannot establish isolation and exposure of the tested text, mark the eval blocked.

## Blind and grade

Assign opaque random sample IDs and seal the mapping to conditions. Prepare each patch relative to that run's starting snapshot. Give a fresh separate judge the neutral task, frozen rubric, anonymized implementation diff, and built artifacts only. Use a different judge model from the solver, and record both model identities. An identical-model reviewer in another thread is not the specified separate-model eval.

Strip branch names, commit SHAs, absolute worktree paths, condition labels, solver notes, and incidental build metadata. Exclude the starting instruction patch from the grading bundle. Preserve actual implementation changes and failing outputs; do not redact semantics to improve a score. If an identifier is semantically necessary, note the blinding limit.

Run the frozen probes against each submission in a separate clean grading environment. Detect protected-evaluator tampering and apply the preregistered hard gate. Lock all automated results and judge scores before revealing the condition map. Do not feed earlier grades or instruction-use records back to the judge.

Score an incorrect patch, missed requirement, or solver timeout under the fixed task budget as the rubric specifies. Provider outage, damaged fixtures, missing exposure evidence, baseline drift, or a leaked condition is infrastructure-invalid. Apply the registered replacement policy; never turn a missing run into a zero, a pass, or selective deletion evidence.

## Report and prune

Publish an auditable scorecard with:

- Every task/condition/replicate score, automated probe results, hard failures, task medians, aggregate, and spread.
- Invalid and replacement attempts, exposure/leak verdicts, solver and judge identities, and the locked plan hash.
- Available and exposed text bytes, never-opened and never-exposed paths, wall time and token/cost data when measured. Mark unavailable measurements as unknown.
- The exact prune-rule calculation, experimental winner, final retention status, removed paths or claims, and unresolved constraints.

Check whether the exact winning bundle satisfies the preregistered claim obligations before applying it. An A win cannot restore prose already required to be deleted after enforcement. A C win cannot delete an unresolved required constraint. If either conflict occurs, report the unchanged experimental winner and final retention as incomplete. Do not fall back to another condition, splice bundles, or call the maintained tree validated. Preregister a new comparison of the actual proposed final bundle and keep its scores separate.

When the winning bundle can be applied, delete its rejected agent-only text, update routing and generators, and rerun affected checks. Preserve independently needed human docs, legal text, and executable resources while removing their unnecessary agent injection. Make recurring failure modes executable on a new common baseline before another experiment.

Describe extra text as helpful or harmful for the tested bundle and tasks. Bundle-level A/B/C results cannot identify which individual paragraph caused a difference. A never-opened file alone is not proof that its contents are useless. Use a targeted ablation before attributing a result to one skill. Retained text earns provisional support for this workload and harness; future model or task changes may justify another eval.

Keep the scorecard as evidence, not another always-loaded instruction file. If the matrix, blinding, or exposure audit is incomplete, report that status and the specific missing capability. Do not invent scores or declare the remaining text validated.
