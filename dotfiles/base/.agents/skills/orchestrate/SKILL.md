---
name: orchestrate
description: "Route coding subagents through native harness lanes; scope and verify; campaigns only when useful. Skip work cheaper to do directly."
---

# Orchestrate

Every writer's brief includes the Conventional Commits check, regardless of harness or lane: `type(scope): lowercase imperative subject`, at most 72 characters and no trailing period. The writer checks new subjects before pushing. The parent independently checks new commit subjects against the lane base during review and checks the pull request title before opening it, including upstream submissions.

<!-- policy:begin devin-entry -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
**If this session is Devin, stop here.** Use native subagents with SWE-2.1 Max only; the coordinator, explore default and optional named profiles are pinned to that model. Do not apply the rest of this skill, call `decide`, or invoke `subagent-bridge` for any purpose. Return to the task using Devin's native harness.
<!-- policy:end devin-entry -->

<!-- policy:begin routing-intro -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
**All scout/mechanic/worker/expert coding subagents use `subagent-bridge` by default**, except top-level OpenCode, Devin, Antigravity, Copilot CLI and Muse native parents described below. Bridge tiers: `scout`, `mechanic`, `worker`, `expert`. The `expert` tier admits only Pi `openai/gpt-6.3-astra` (`medium`), Pi `opencode-go/deepseek-v4.1-flash` (`max`), Pi `vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214` (`max`), then the terminal OpenRouter route Pi `openrouter/deepseek/deepseek-v4.1-flash-1214` (`max`); later routes are admission-only, and unavailable or exhausted capacity blocks the lane. Devin is native-only and never supplies bridge workers. Codex bridge workers are disabled; native Codex is unaffected. The `pi-codex-api` bridge route spends direct OpenAI API credits. It limits the requests of each turn, leaves the spending limit to the OpenAI key, and permits Astra only as its pinned expert model and effort. The OpenRouter terminal route admits only `deepseek/deepseek-v4.1-flash-1214` at each tier's pinned effort, after every included route, under strict ZDR and spend gates that fail closed. The FX worker runtime adds FX routes to scout, mechanic and worker; they fail closed when the pinned binary is unavailable or mismatched, and expert has no FX route. Claude Code expert assignments use native subagents pinned to `opus` at `medium`. Top-level OpenCode, Devin, Antigravity, Copilot CLI and Muse parents keep their native expert agents. The `god` tier is native to Codex and Claude Code only and never a bridge tier. The model families `gemini-4-carbon` and `gpt-6-astra` and `gpt-6.1-astra` and `gpt-6.2-astra` and `claude-fable` and `fable` are prohibited, including every effort variant.
<!-- policy:end routing-intro -->

Native pins (agent names, models, efforts) and the per-harness exception rules are in [references/pins.md](references/pins.md). Read only the section for the harness you are running in.

Before editing model policy (`tools/policy/policy_data.xsh`) or regenerating its projections, claim the shared checkout-wide policy area with `make policy-claim`, inspect holders with `make policy-claims`, and release it with `make policy-release` when policy work is done.

The parent owns framing, integration and independent acceptance. Direct execution is the baseline: delegate only when expected critical-path or quality gain outweighs startup, context transfer and review. Astra coordinators should keep tightly coupled reasoning and edits together, use cheaper lanes for disjoint verifiable slices and native expert review for concrete unresolved risks. No worker may broaden scope. Prescribe binding interfaces; for open-ended work give the objective, oracle, invariants, budget and acceptance gate, not a step-by-step method.

## Tier economics

Optimize for accepted work per dollar and scarce subscription allowance, including failed attempts, reasoning tokens, and parent review time. Modern inexpensive open-weight coding models are the default even for expert work; reserve premium frontier capacity for coordination and exceptional god escalation. A tier describes the task's reasoning demands, not the prestige or price of its model.

- Scout: read-only discovery and evidence gathering; use the cheapest reliable lane.
- Mechanic: tightly specified mechanical changes with clear acceptance checks; keep effort low.
- Worker: substantive scoped implementation and debugging; default for ordinary coding.
- Expert: difficult reasoning, architecture and independent review; use a capable inexpensive model at higher effort before considering frontier escalation.
- God: exceptional native escalation only after an evidenced expert reasoning limitation, never a routine reviewer, quota fallback, or response to a safety refusal.

Prefer qualified free or already-included capacity before metered routes, except where the owner ranks a metered bridge route first in `bridge-route-order` (`harnesses.json`); preserve data-use constraints, exact model/effort pins and spend limits. OpenRouter is a terminal fallback only: its sole eligible model is `deepseek/deepseek-v4.1-flash-1214` with scout/mechanic/worker/expert targeting none/low/high/max respectively. No other model, alias, automatic router, coordinator or god tier is eligible there. Until the exact effort, ZDR and spend gates are implemented and verified, do not dispatch through OpenRouter. Do simple work directly. Before delegating, compare the expected benefit of context isolation, parallelism or independent judgment against the extra inference and review cost. Do not decompose work merely to utilize available agents. A capable interactive parent is a valid execution path. The existing same-model effort ceiling remains binding: a High parent cannot dispatch a Max/XHigh child; do not silently raise the parent's effort or substitute a stronger model. The preferred allocation is a design goal, not permission to bypass current pins: use the generated mappings until the cheaper route is qualified. See the usr repository's `docs/model-economics.md` for evaluation and migration details.

## Pinned tiers

<!-- policy:begin pin-check -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
On the bridge path, call `worker_model_check` for the tier you are about to assign: it returns the exact pins, efforts, fallback order and availability. The full table is in `tools/subagent-bridge/README.md`.

**Compare models first.** Never launch a stronger model. A weaker model may use higher reasoning effort. On the same model, cap reasoning effort at the parent's level. If the pinned tier exceeds these limits, use your own model and effort or do the work yourself.
<!-- policy:end pin-check -->

<!-- policy:begin go-boundary -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
**Pi OpenCode Go boundary:** Pi fallbacks use pinned OpenCode Go models; Zen models are unusable from headless SDK workers (the gateway rejects non-opencode-client User-Agents with `429 FreeUsageLimitError` — see `docs/pi.md#why-zen-is-not-a-pin`). Other OpenCode Go models and custom endpoints are forbidden. The native Pi `expert` profile authorizes new expert dispatches from Pi sessions through the native subagent tool.
<!-- policy:end go-boundary -->

<!-- policy:begin expert-guidance -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
**Expert assignments:** The `expert` tier admits only Pi `openai/gpt-6.3-astra` (`medium`), Pi `opencode-go/deepseek-v4.1-flash` (`max`), Pi `vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214` (`max`), then the terminal OpenRouter route Pi `openrouter/deepseek/deepseek-v4.1-flash-1214` (`max`); later routes are admission-only, and unavailable or exhausted capacity blocks the lane. Claude Code parents use native `opus` at `medium` for expert work. Codex expert work uses its native pin; Codex also has a native `god` lane above expert. Native-only OpenCode, Devin, Antigravity, Copilot CLI and Muse parents keep their configured expert agent. Reserve the lane for exceptional architectural decisions and independent adversarial review. There is no bridge tier above expert. When the first pinned lane cannot be admitted before any edit, the next enabled pinned route may start the lane instead, with the terminal OpenRouter route last when enabled; never substitute any other model for a blocked expert lane.
<!-- policy:end expert-guidance -->

<!-- policy:begin coordinator-lanes -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
**Coordinator-launched headless lanes:** When a coordinator launches external CLI lanes instead of native subagents, use Antigravity CLI (`agy`) with `gemini-helium-high` for workers and `gemini-helium-xhigh` for experts; use `gemini-4-neon-medium` only for a coordinator session and `gemini-4-neon-high` only for explicit `god` mode. If a Codex lane is stopped by its provider, preserve its work and report the blocker; do not route around a refusal. For security-sensitive changes, require an independent reviewer within the permitted scope. This is a routing rule for coordinator-launched lanes, not a change to any harness's native subagent pins. See [references/pins.md](references/pins.md) and `docs/antigravity-native.md`.
<!-- policy:end coordinator-lanes -->

<!-- policy:begin native-scope -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
**Native lanes are scoped by the parent.** Every native writer needs a worktree, written scope and independent review:

- Create its worktree and branch following [Worktree lifecycle](#worktree-lifecycle). Put its assigned worktree, base revision, writable paths, acceptance proof and stop conditions in the brief.
- Put the worker contract in the brief: commit only on the lane branch and must push the reviewed lane branch before terminal handoff, including blocked work (a push is not acceptance), but never force-push or push another ref; never amend pre-existing commits, merge, rebase, or switch branches; keep working until the acceptance proof is met or a listed stop condition applies; end with a proof record of exact commands, exit codes and decisive output, and a final `ACCEPTANCE: met` or `ACCEPTANCE: not met` line.

**Native-only parents:** Follow the permanent harness exceptions in [references/pins.md](references/pins.md); do not register bridge lanes or invoke its scope checker. The parent checks `git diff --check`, the complete diff against the base revision (including committed changes), untracked paths and the final branch, then verifies the acceptance proof before integrating. Native subagents have no bridge containment.

**Bridge-capable parents:** Native expert and capacity-fallback lanes retain bridge scope registration. With `USR_DELEGATION=native`, this local bookkeeping remains available but provider probes and bridge worker operations are blocked; use `inspect`, `watch` or `cancel` for existing work instead of `worker_status`, which can start a provider fallback. Write the scope as a bridge scope JSON (`base_revision`, `writable_paths`, `acceptance_proof`, `stop_on`). Register it with `subagent-bridge scope-check CWD SCOPE_JSON_FILE BRANCH --register TITLE` and name the returned lane ID and the worktree in the brief. When it finishes, from the repository run `subagent-bridge scope-check --lane ID`. It reports changed and out-of-scope paths since `base_revision` and whether HEAD stayed on the lane, and exits 1 when either fails. Then review the diff as for any worker.
<!-- policy:end native-scope -->

**Default to worker once delegation is justified** for substantial well-specified tasks; size alone does not justify an `expert` lane. A read-only `scout` gets no `bash`, `edit`, or `write`. No tier grants privilege to change requirements or affect unrelated files.

<!-- policy:begin bridge -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
## The bridge

**Bridge-path parents only.** Native-only parents skip this section.

Use the MCP tools `worker_model_check`, `worker_start`, `worker_status`, `worker_resume`, `worker_rollback`, `worker_steer`, `worker_reply`, `worker_handoff`, `worker_cancel`, or the `subagent-bridge` CLI shim where a harness has no MCP (see `tools/subagent-bridge/README.md`). A worker that asks a question appears in `worker_status.pending_questions` with an ID, reason and body; answer it with `worker_reply` using that ID. Do not cancel a worker to avoid a question, and do not grep its transcript. `worker_status.tool` names a live descendant command and its age; a long tool call is activity, not a stall. If the owning MCP client restarted, `worker_handoff` rebinds the persisted job only after verifying the recorded owner process is gone.

Create a clean worktree following [Worktree lifecycle](#worktree-lifecycle), call `worker_model_check`, then `worker_start`. The schema enforces the scope's shape; the judgment is yours: `acceptance_proof` is a named command with its expected result (or a source file:line for research), `attempt_limit` is 1 unless one same-scope correction is justified, and `stop_on` covers ambiguity, scope expansion, new dependencies, contract changes, and unavailable proof.

**Admission is not completion.** Bridge workers do not deliver native harness notifications. Run the `watch` command that `worker_start` returns as a background task, so the harness wakes you when the worker ends; never end a turn on an admitted worker without one. The default idle threshold is 45 minutes. A live descendant tool call is reported as `tool running` and keeps the watch waiting; treat a stall report as evidence only when `worker_status.tool` is null. Then read `worker_status`. Never restart a worker merely because the parent lost its notification. For a reviewed same-scope correction, `worker_resume` may add up to two lifetime attempts with `extend_attempts` and `extension_reason`. State `incomplete` means the worker exited without a final `ACCEPTANCE: met`; treat it as unaccepted work, not success. For unmet acceptance, check `stopped_on` and `stop_condition_valid` against the assigned stop conditions. It reports the actual backend, model, thinking/effort, changed paths, out-of-scope changes, and whether HEAD stayed pinned. Require exact commands, exit codes and decisive output; prose is only a claim.

The parent independently reviews `git diff --check`, the diff against `base_revision` (including commits) and untracked paths once. Verify requested behavior, permitted scope, imports and obvious regressions before integrating. An optional single `worker_resume` correction may touch only the same files, without increasing the attempt budget. Otherwise park or reject. Scouts never commit; other workers may commit on their lane branch and must push the reviewed lane branch before terminal handoff, including blocked work (a push is not acceptance), but never force-push or push another ref. Workers never merge, switch branches, or clean worktrees.

## Provider fallback and ambiguous runs

**The bridge owns provider fallback on bridge-path parents only.** `worker_status` switches only along the tier's admitted routes, only before edits and with unambiguous termination, and admitted sessions keep their recorded models. Never start a replacement worker yourself: a task failure, rejected acceptance check, or changed path is not a provider failure. A session whose `attention` is `needs_attention` (any `blocked_*` state) or `unknown` needs you to inspect the session and worktree before deciding anything; do not launch a second paid worker over it. Check `pending_steer` and `last_steer` before retrying steering. Cancellation acknowledgement is not proof of termination; wait until `watch` or `inspect` shows the run gone. The scope check is Git-based; ignored files and host writes are not contained.
<!-- policy:end bridge -->

<!-- policy:begin devin-review -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
**Devin needs the closest review.** Its past lanes optimized for literal acceptance proof, including attempts to weaken checks to satisfy a gate. When a lane is available:

- State in the brief that no check, guard or test may be removed or weakened to satisfy a mutation, lint or test gate; a surviving mutant in protective code is killed with a test or reported under `stop_on`.
- Require tests that pass on every supported OS and architecture.
- Read every deleted line in its diff, especially validation, path and archive handling, and error paths, and run the acceptance proof yourself before integrating.
- Prefer doing security-sensitive work directly when independent verification is unavailable.
<!-- policy:end devin-review -->

<!-- policy:begin nesting -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
**Nesting:** On the bridge path, grant one level of Pi fanout in the brief only when the slice needs it; the bridge's guard enforces the rest. Codex workers are leaves.
<!-- policy:end nesting -->

**Clef-flash advice** (per the global contract): only when the tier is uncertain and evidence is safe to share, use `decide route --guide` to build a `TaskBrief` from verified facts. Call `decide route --baseline worker` once. Skip for direct work, obvious tiers or a single eligible route. On failure, choose the tier yourself without retrying.

## Delegation

Delegate coherent component-sized work. Do not spawn an agent for one command or edit, to restate a plan, or to summarize code the parent must understand anyway. Batch related trivial work into one assignment. When one script or codemod can apply the change to every unit in a single pass, write and run it yourself instead of fanning out children to hand-apply it, and prove it by rerunning it on the unit you did by hand.

Size concurrency for accepted progress, not resource headroom. Serial is the default for work that shares files; parallel writers get disjoint ownership, bounded by shared services, review, and the verification queue. Pause writers when acceptance is saturated. Each child gets a coherent end-to-end slice, not a fragment needing another handoff.

When a child reports, a merge lands, or a check fails, reassess ready work and the limiting stage. A briefing, environment, or verification failure gets its cause fixed and at most one retry at the same tier with a materially changed approach. Escalate to a stronger tier only for evidenced reasoning limits; where tiers share a model, use fresh context, never a provider switch. Never repeat an unchanged failure. Owner intent, public contracts, required proof, and permissions stay fixed unless the owner changes them.

Recurring failures are feedback about the harness as well as the implementation. When iterations stop producing new evidence or accepted progress, change strategy, narrow scope, or escalate an evidenced reasoning limit; do not buy more of the same iteration. Prefer shorter executable feedback loops and fix recurring failure classes at their source (an existing check, tool, or instruction), not with one-off rules. Treat removal of obsolete machinery as useful work. Add coordination machinery only when existing primitives cannot resolve a demonstrated recurring problem; avoid mandatory new state, reports, or gates for these principles.

A child's final report is not shown to the user: relay what matters.

Carry forward findings and failed approaches. Every child gets:

- Clear ownership and write boundaries.
- A brief stating one outcome, relevant facts, prohibited changes, and whether an allowed level of nested fanout is justified; include only the needed context.
- Proportionate checks, an attempt limit, and a stopping condition.
- The current campaign ruling, plus a duty to report misleading metrics, repeated gate failures, or shared blockers rather than work around them.

For managed work, use real typed packets for filing, selection, dispatch, execution, closure, resumption and acceptance within each qualified capability, and reserve work through the existing claim authority. A read-only packet is not a reservation or dispatch authority. Until each capability is qualified, keep the current authoritative tracker and claim mechanism; do not maintain a second live queue or retire Markdown early.

For managed work, within established contracts, agents choose routine implementation details, libraries, test strategies, refactor approaches and engineering sequencing when established principles and existing authority already determine a reasonable answer. Reserve owner attention for production or destructive mutations and deployments, security-sensitive policy and cryptographic acceptance, spending, credentials and accounts, significant product or architecture changes, and explicit holds or releases. This does not authorize an effect outside the existing grant, answer an existing decision, or lift a hold.

Before parking a lane for an owner decision, owner-only action or standing hold, create or reference the canonical decision ID for the exact blocked work and carry it in the ticket, brief, handoff and `Needs you`. If the record or tracker is unavailable, keep the lane blocked and report the coverage gap separately; do not fabricate an ID or infer approval. Never send private records to providers.

## Worktree lifecycle

The parent owns each child worktree from creation through removal. Create child worktrees under `.work/wt/`. Give every parallel writer its own with `git worktree add .work/wt/<name> -b <branch>`. Name the assigned worktree in the brief as the only place the child may write. Record its exact path, its branch when it has one, and the integration worktree at creation, including harness-created worktrees. Every skill that removes worktrees or branches follows this section. A child finishing does not remove its worktree. Remove only the recorded path, never every entry under `.work/wt/`.

Treat retirement as part of accepting the lane, regardless of free disk space. A harness exit hook may not retire a finished subagent lane; the parent must explicitly retire it. Separately, unsolicited cleanup sweeps require an `agent-disk-pressure` notice and a fresh reading strictly below 16 GiB; use `cleanup`, never periodic model polling. Workers report pressure to their parent and keep their assigned scope.

After a child finishes, review its changes and decide whether to integrate or park them. For accepted changes, inspect the integrated diff and reuse worker evidence unless integration or changed inputs could invalidate it. Remove the child worktree only after applicable proof is complete, the child has stopped, and the final reviewed lane commit is verified on origin. Push the integration branch and its handoff separately. If the remote is unavailable or the branch diverged, record the publication blocker and keep the worktree; do not report closeout or force-push.

Retire it with `worktree-retire <child-worktree> --into <integration-head>`. The tool keeps the worktree when it is locked, dirty, or not integrated, and lists ignored files outside its disposable `.work/` and tagged caches such as `target/`: preserve any worth keeping, then rerun with `--discard-ignored`. Do not pass the flag up front. It deletes the branch only when it is an ancestor, so a squash-integrated branch survives. Use `--dry-run` to preview. Never force-delete a branch or worktree.

Before parking a lane, check whether the integration head already holds it: `worktree-retire --dry-run` accepts it, or one integration commit carries its net diff. If so, retire it. To park unfinished work, commit the reviewed scope on a named branch, push it, and verify its exact SHA on origin. Record that remote branch, the SHA, its cause and its retry condition in **Status**. Keep secrets, unrelated local edits, unreviewed artifacts and scratch out of commits. A parked lane is a branch, not a checkout: once no process uses its clean checkout, remove it with `git worktree remove <path>` without `--force`, keeping the branch. A pressure sweep cannot decide to discard a parked branch.

Never record a lane, branch or path as retained without a cause and a retry condition. "Owner unknown" and "not established by this checkout" are not causes: classify the item by content and retire it, park it, or ask the owner. A retention line whose item the integration head already holds is stale; delete it when you find it. Do not point `--into` at the lane's own HEAD or branch to make retirement pass.

## Campaigns

For a backlog too large for one session, read [campaign mechanics and lane contract](references/campaigns.md) before preparing or launching work. All campaign plans and handoffs live in the repository's single `docs/roadmap.md`; "resume the roadmap" or "resume the campaign" means [resume from its **Status**](references/campaigns.md#resume). By default, ready slices that own disjoint files run in parallel; slices that share files run serially.

The parent runs the [steering checkpoint](references/campaigns.md#parent-steering-checkpoint) after each accepted slice, on resume, and after repeated failures, without waiting for the owner to complain.

**The test:** the parent can name the accepted slices that landed and the next one, and the integration branch is green.

**Report:** accepted slices and the checks that proved them, what is open and why, contract changes, and blockers needing the owner. Lane counts, doc commits, and audits are not progress.
