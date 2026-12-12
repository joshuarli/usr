---
name: orchestrate
description: "Route coding subagents through native harness lanes or the shared bridge; scope and verify; campaigns only when useful. Skip work cheaper to do directly."
---

# Orchestrate

<!-- policy:begin devin-entry -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
**If this session is Devin, stop here.** Use native subagents with SWE-2.1 Max only; the coordinator, explore default and optional named profiles are pinned to that model. Do not apply the rest of this skill, call `decide`, or invoke `pi-subagent-bridge` for any purpose. Return to the task using Devin's native harness.
<!-- policy:end devin-entry -->

<!-- policy:begin routing-intro -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
**Native subagents in every harness.** The shared bridge is disabled in harnesses.json. All enabled harnesses use their native subagents directly, with their configured tier pins. If a harness has no native subagent capability, the parent does the work. No bridge probes, workers, fallback routes or scope registration are required. The `god` tier is Codex-native only and never a bridge tier. The model families `gemini-4-carbon` and `gpt-6-astra` and `gpt-6.1-astra` and `claude-fable` and `fable` are prohibited, including every effort variant.
<!-- policy:end routing-intro -->

<!-- policy:begin native-parents -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
**OpenCode exception:** A top-level OpenCode session never uses `pi-subagent-bridge`, at any tier or as a fallback. Delegate only through its configured native agents or built-in `general`/`explore`. Tier pins are fixed, so a free top-level model does not relax them. The configured tier agents use these pins regardless of the top-level model:

| Tier | Model | Effort |
| --- | --- | --- |
| scout (read-only: no `shell`, no `edit`) | `opencode/hy4-flash-free` | high |
| mechanic | `opencode/hy4-flash-free` | high |
| worker | `opencode-go/deepseek-v4.1-flash` | high |
| expert | `opencode-go/deepseek-v4.1-flash` | high |

Bridge pins, fallbacks, and nesting rules do not apply on this path.

**Devin exception:** A top-level Devin session never uses `pi-subagent-bridge`, at any tier or as a fallback. Use native `run_subagent` subagents with SWE-2.1 Max only. Both the main model and default subagent model are pinned, so built-in `subagent_explore` and `subagent_general` are available. Skip the shared tier router and `decide`; the optional named profiles below also use the same model. Block unavailable capacity instead of choosing a paid model.

| Tier | Native agent | Model |
| --- | --- | --- |
| scout | `usr-scout` | `swe-2-1-max` |
| mechanic | `usr-mechanic` | `swe-2-1-max` |
| worker | `usr-worker` | `swe-2-1-max` |
| expert | `usr-expert` | `swe-2-1-max` |

The parent supplies the native lane worktree, written scope, acceptance proof and independent review. Children are leaves. Bridge pins, fallbacks, and nesting rules do not apply on this path.

**Antigravity CLI exception:** A top-level `agy` session delegates only through native `invoke_subagent`. Never invoke the shared bridge or use another harness as fallback. The `god` label is a direct parent-session mode, not a bridge tier. Native `usr-*` definitions live under `~/.gemini/config/agents/`.

| Tier | Native agent | Target model | Target effort | CLI selector |
| --- | --- | --- | --- | --- |
| scout | `usr-scout` | `gemini-4-hydrogen-low` | `low` | `flash` |
| mechanic | `usr-mechanic` | `gemini-4-hydrogen-low` | `low` | `flash` |
| worker | `usr-worker` | `gemini-4-neon-low` | `low` | `pro` |
| expert | `usr-expert` | `gemini-4-neon-high` | `high` | `pro` |

The CLI's documented agent schema accepts `model: flash/pro` selectors, not exact model IDs or effort pins. Treat these as target allocations, check actual child model and effort on first use, and block any lane resolving to Carbon or an unexpected model. Carbon may only be selected manually by the owner, outside delegation. See `docs/antigravity-native.md`.

**Copilot CLI pilot:** A top-level Copilot session delegates only through the named native `task` agents below; never launch the shared bridge or use built-in agents as a fallback. Do not use Auto. The following candidate pins require authenticated model and effort attestation before delegation; block any unattested or unavailable lane.

| Tier | Native agent | Candidate model | Effort |
| --- | --- | --- | --- |
| scout | `usr-scout` | `mai-code-2-flash` | `low` |
| mechanic | `usr-mechanic` | `mai-code-2-flash` | `low` |
| worker | `usr-worker` | `mai-code-2` | `medium` |
| expert | `usr-expert` | `mai-code-2` | `high` |

The parent supplies the native lane worktree, written scope, acceptance proof and independent review. Children are leaves. Required model policy and strict tool lists are not worktree containment or proof of effective effort. See `docs/copilot-native.md`.

**Claude Code native subagents:** Use tier-matched native subagents directly: scout: `haiku`; mechanic: `sonnet`; worker: `sonnet`. `expert` uses `opus` with `xhigh` effort. Keep the same brief, worktree, scope and independent parent verification; no bridge lane registration is needed. No hook gates native subagents. If a configured model is unavailable, keep the task with the parent instead of substituting another provider.

**Codex native subagents:** Use tier-matched native subagents directly. The native model and reasoning-effort pins are: scout: `gpt-6-luna` (`medium`); mechanic: `gpt-6-luna` (`high`); worker: `gpt-6.1-terra` (`high`); expert: `gpt-6.2-sol` (`medium`); god: `gpt-6.3-astra` (`high`). Pass both on every spawn; never rely on the unspecified-child defaults in `.codex/config.toml`. If the spawn tool requires a fresh context for model and reasoning-effort overrides, use `fork_turns="none"` with a self-contained brief. If a configured pin is unavailable, report that lane unavailable instead of silently substituting another model. Use the same brief, worktree, scope and independent verification, without bridge lane registration. No hook gates native subagents.
<!-- policy:end native-parents -->

Before editing model policy (`tools/pi-subagent-bridge/src/policy.ts` or `tier-policy.ts`) or regenerating its projections, claim the shared checkout-wide policy area with `make policy-claim`, inspect holders with `make policy-claims`, and release it with `make policy-release` when policy work is done.

The parent keeps task framing, orchestration, integration, and independent verification. Delegate only when context isolation, cost, parallelism, or independent scrutiny beats the overhead. No worker may broaden its scope.

## Pinned tiers

<!-- policy:begin pin-check -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
Use the native tier mappings above. Bridge model-check and worker tools are disabled.
<!-- policy:end pin-check -->

<!-- policy:begin go-boundary -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
**Pi native subagents:** Use the enabled named tier profiles through Pi's native subagent tool with `options: { agentScope: "user" }`. Their model, tool and descendant limits remain in effect. No shared bridge or MCP registration is needed.
<!-- policy:end go-boundary -->

<!-- policy:begin expert-guidance -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
**Expert assignments:** Use the harness's configured native expert lane when available. Keep the work with the parent if no native expert pin is configured. Codex expert work uses its native pin; Codex also has a native `god` lane above expert. Reserve expert work for exceptional architectural decisions and independent adversarial review; never launch a bridge provider to supply a missing native lane.
<!-- policy:end expert-guidance -->

<!-- policy:begin native-scope -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
**Native lanes are scoped by the parent.** Create the writer's worktree and branch following [Worktree lifecycle](#worktree-lifecycle). Put its assigned worktree, base revision, writable paths, acceptance proof and stop conditions in the brief. No bridge lane ID or scope-check command is required.

Workers commit only on their assigned branch and must push the reviewed lane branch before terminal handoff, including blocked work (a push is not acceptance), but never force-push or push another ref. They never amend pre-existing commits, merge, rebase, or switch branches. End with exact proof commands, exit codes and decisive output, plus `ACCEPTANCE: met` or `ACCEPTANCE: not met`. The parent checks `git diff --check`, the complete diff against the base revision (including committed changes), untracked paths and the final branch before integrating. A native subagent has no bridge containment; verify its scope independently.
<!-- policy:end native-scope -->

**Default to worker** for substantial well-specified tasks; size alone does not justify an `expert` lane. A read-only `scout` gets no `bash`, `edit`, or `write`. No tier grants privilege to change requirements or affect unrelated files.

<!-- policy:begin bridge-procedure -->
<!-- policy:end bridge-procedure -->

<!-- policy:begin devin-review -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
**Devin needs the closest review.** Its past lanes optimized for literal acceptance proof, including attempts to weaken checks to satisfy a gate. When a lane is available:

- State in the brief that no check, guard or test may be removed or weakened to satisfy a mutation, lint or test gate; a surviving mutant in protective code is killed with a test or reported under `stop_on`.
- Require tests that pass on every supported OS and architecture.
- Read every deleted line in its diff, especially validation, path and archive handling, and error paths, and run the acceptance proof yourself before integrating.
- Prefer doing security-sensitive work directly when independent verification is unavailable.
<!-- policy:end devin-review -->

<!-- policy:begin bridge-fallback -->
<!-- policy:end bridge-fallback -->

<!-- policy:begin nesting -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
**Nesting:** Follow each native harness's configured depth and child-profile limits. A child may delegate only when its brief permits it; no shared bridge launch is allowed.
<!-- policy:end nesting -->

**Clef-flash advice** (per the global contract): build the `TaskBrief` from verified facts and call `decide route --guide`, then `decide route --baseline worker` once. On any failure, choose the tier yourself without retrying.

## Delegation

Delegate coherent component-sized work. Do not spawn an agent for one command or edit, to restate a plan, or to summarize code the parent must understand anyway. Batch related trivial work into one assignment. When one script or codemod can apply the change to every unit in a single pass, write and run it yourself instead of fanning out children to hand-apply it, and prove it by rerunning it on the unit you did by hand.

Size concurrency for accepted progress, not resource headroom. Serial is the default for work that shares files; parallel writers get disjoint ownership, bounded by shared services, review, and the verification queue. Pause writers when acceptance is saturated. Each child gets a coherent end-to-end slice, not a fragment needing another handoff.

When a child reports, a merge lands, or a check fails, reassess ready work and the limiting stage. A briefing, environment, or verification failure gets its cause fixed and at most one retry at the same tier with a materially changed approach. Escalate to a stronger tier only for evidenced reasoning limits; where tiers share a model, use fresh context, never a provider switch. Never repeat an unchanged failure. Owner intent, public contracts, required proof, and permissions stay fixed unless the owner changes them.

A child's final report is not shown to the user: relay what matters.

Carry forward findings and failed approaches. Every child gets:

- Clear ownership and write boundaries.
- A brief stating one outcome, relevant facts, prohibited changes, and whether an allowed level of nested fanout is justified; include only the needed context.
- Proportionate checks, an attempt limit, and a stopping condition.
- The current campaign ruling, plus a duty to report misleading metrics, repeated gate failures, or shared blockers rather than work around them.

## Worktree lifecycle

The parent owns each child worktree from creation through removal. Create child worktrees under `.work/wt/`. Give every parallel writer its own with `git worktree add .work/wt/<name> -b <branch>`. Name the assigned worktree in the brief as the only place the child may write. Record its exact path, its branch when it has one, and the integration worktree at creation, including harness-created worktrees. Every skill that removes worktrees or branches follows this section. A child finishing does not remove its worktree. Remove only the recorded path, never every entry under `.work/wt/`.

Treat retirement as part of accepting the lane, regardless of free disk space. A harness exit hook may not retire a finished subagent lane; the parent must explicitly retire it. Separately, unsolicited cleanup sweeps require an `agent-disk-pressure` notice and a fresh reading strictly below 16 GiB; use `cleanup`, never periodic model polling. Workers report pressure to their parent and keep their assigned scope.

After a child finishes, review its changes and decide whether to integrate or park them. For accepted changes, inspect the integrated diff and reuse worker evidence unless integration or changed inputs could invalidate it. Remove the child worktree only after applicable proof is complete, the child has stopped, and the final reviewed lane commit is verified on origin. Push the integration branch and its handoff separately. If the remote is unavailable or the branch diverged, record the publication blocker and keep the worktree; do not report closeout or force-push.

Retire it with `worktree-retire <child-worktree> --into <integration-head>`. The tool keeps the worktree when it is locked, dirty, or not integrated, and lists ignored files: preserve any worth keeping, then rerun with `--discard-ignored`. It deletes the branch only when it is an ancestor, so a squash-integrated branch survives. Use `--dry-run` to preview. Never force-delete a branch or worktree.

Before parking a lane, check whether the integration head already holds it: `worktree-retire --dry-run` accepts it, or one integration commit carries its net diff. If so, retire it. To park unfinished work, commit the reviewed scope on a named branch, push it, and verify its exact SHA on origin. Record that remote branch, the SHA, its cause and its retry condition in **Status**. Keep secrets, unrelated local edits, unreviewed artifacts and scratch out of commits. A parked lane is a branch, not a checkout: once no process uses its clean checkout, remove it with `git worktree remove <path>` without `--force`, keeping the branch. A pressure sweep cannot decide to discard a parked branch.

Never record a lane, branch or path as retained without a cause and a retry condition. "Owner unknown" and "not established by this checkout" are not causes: classify the item by content and retire it, park it, or ask the owner. A retention line whose item the integration head already holds is stale; delete it when you find it. Do not point `--into` at the lane's own HEAD or branch to make retirement pass.

## Campaigns

For a backlog too large for one session, read [campaign mechanics and lane contract](references/campaigns.md) before preparing or launching work. All campaign plans and handoffs live in the repository's single `docs/roadmap.md`; "resume the roadmap" or "resume the campaign" means [resume from its **Status**](references/campaigns.md#resume). By default, ready slices that own disjoint files run in parallel; slices that share files run serially.

The parent runs the [steering checkpoint](references/campaigns.md#parent-steering-checkpoint) after each accepted slice, on resume, and after repeated failures, without waiting for the owner to complain.

**The test:** the parent can name the accepted slices that landed and the next one, and the integration branch is green.

**Report:** accepted slices and the checks that proved them, what is open and why, contract changes, and blockers needing the owner. Lane counts, doc commits, and audits are not progress.
