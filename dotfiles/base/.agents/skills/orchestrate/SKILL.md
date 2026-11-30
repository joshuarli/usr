---
name: orchestrate
description: "Route coding subagents through native harness lanes or the shared bridge; scope and verify; campaigns only when useful. Skip work cheaper to do directly."
---

# Orchestrate

<!-- policy:begin routing-intro -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
**All scout/mechanic/worker/expert coding subagents use `pi-subagent-bridge` by default**, except top-level OpenCode, Devin, Antigravity and Copilot CLI native parents described below. Bridge tiers: `scout`, `mechanic`, `worker`, `expert`. The `expert` tier admits only Pi `devin/swe-2.1` (`max`) and has no fallback; unavailable or exhausted capacity blocks the lane. Devin bridge lanes are currently blocked by free-tier throttling. Claude Code expert assignments use native subagents pinned to `opus` at `xhigh`. Top-level OpenCode, Devin, Antigravity and Copilot CLI parents keep their native expert agents. There is no `god` tier. The model families `gemini-3.8` and `gemini-4-argon` and `gemini-4-carbon` and `gpt-6-astra` and `gpt-6.1-astra` and `gpt-6.2-astra` and `claude-fable` and `fable` are prohibited, including every effort variant.
<!-- policy:end routing-intro -->

<!-- policy:begin native-parents -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
**OpenCode exception:** A top-level OpenCode session never uses `pi-subagent-bridge`, at any tier or as a fallback. Delegate only through its configured native agents or built-in `general`/`explore`. Tier pins are fixed, so a free top-level model does not relax them. The configured tier agents use these pins regardless of the top-level model:

| Tier | Model | Effort |
| --- | --- | --- |
| scout (read-only: no `shell`, no `edit`) | `opencode/beam-free` | high |
| mechanic | `opencode/beam-free` | high |
| worker | `opencode-go/deepseek-v4.1-flash` | high |
| expert | `opencode-go/deepseek-v4.1-flash` | high |

Bridge pins, fallbacks, and nesting rules do not apply on this path.

**Devin exception:** A top-level Devin session never uses `pi-subagent-bridge`, at any tier or as a fallback. Delegate only through native `run_subagent` subagents. Use the named agents below for tiered work, never the unpinned built-in `subagent_explore` or parent-inherited `subagent_general`.

| Tier | Native agent | Model |
| --- | --- | --- |
| scout | `usr-scout` | `swe-2-1-low` |
| mechanic | `usr-mechanic` | `swe-2-1-medium` |
| worker | `usr-worker` | `swe-2-1-high` |
| expert | `usr-expert` | `swe-2-1-max` |

The parent supplies the native lane worktree, scope registration, acceptance proof and independent review. Children are leaves. Bridge pins, fallbacks, and nesting rules do not apply on this path.

**Antigravity CLI exception:** A top-level `agy` session delegates only through native `invoke_subagent`. Never invoke the shared bridge or use another harness as fallback. The `god` label is a direct parent-session mode, not a bridge tier. Native `usr-*` definitions live under `~/.gemini/config/agents/`.

| Tier | Native agent | Target model | Target effort | CLI selector |
| --- | --- | --- | --- | --- |
| scout | `usr-scout` | `gemini-4-hydrogen-low` | `low` | `flash` |
| mechanic | `usr-mechanic` | `gemini-4-hydrogen-low` | `low` | `flash` |
| worker | `usr-worker` | `gemini-4-neon-low` | `low` | `pro` |
| expert | `usr-expert` | `gemini-4-neon-high` | `high` | `pro` |

The CLI's documented agent schema accepts `model: flash/pro` selectors, not exact model IDs or effort pins. Treat these as target allocations, check actual child model and effort on first use, and block any lane resolving to Gemini 3.8, Carbon, Argon or an unexpected model. Carbon may only be selected manually by the owner, outside delegation. See `docs/antigravity-native.md`.

**Copilot CLI pilot:** A top-level Copilot session delegates only through the named native `task` agents below; never launch the shared bridge or use built-in agents as a fallback. Do not use Auto. The following candidate pins require authenticated model and effort attestation before delegation; block any unattested or unavailable lane.

| Tier | Native agent | Candidate model | Effort |
| --- | --- | --- | --- |
| scout | `usr-scout` | `mai-code-2-flash` | `low` |
| mechanic | `usr-mechanic` | `mai-code-2-flash` | `low` |
| worker | `usr-worker` | `mai-code-2` | `medium` |
| expert | `usr-expert` | `mai-code-2` | `high` |

The parent supplies the native lane worktree, scope registration, acceptance proof and independent review. Children are leaves. Required model policy and strict tool lists are not worktree containment or proof of effective effort. See `docs/copilot-native.md`.

**Claude Code native subagents:** `expert` assignments use native subagents pinned to `opus` with `xhigh` effort; if that model is unavailable the expert lane is blocked, never substituted. When no approved bridge backend can run because it is unavailable or exhausted, scout/mechanic/worker use tier-matched native subagents with the same brief, worktree, scope, and independent verification: scout: `haiku`; mechanic: `sonnet`; worker: `sonnet`. A host or session whose environment sets `USR_DELEGATION=native`, such as a cloud environment without bridge providers, uses these native subagents directly and does not start the bridge. Preserve partial work before relaunch. Register native lanes with `scope-check --register` and record their final check with `scope-check --lane`. No hook gates native subagents. Return to the bridge when capacity recovers, unless `USR_DELEGATION=native` is set.

**Codex native subagents:** When no approved bridge backend can run because it is unavailable or exhausted, or when the session sets `USR_DELEGATION=native`, scout/mechanic/worker use tier-matched native subagents with an explicit model and reasoning effort: scout: `gpt-6-luna` (`medium`); mechanic: `gpt-6-luna` (`high`); worker: `gpt-6.1-terra` (`high`). Pass both on every spawn; never rely on the unspecified-child defaults in `.codex/config.toml`. The `expert` tier has no Codex native fallback; block it until the pinned bridge lane or a native expert lane is available. Use the same brief, worktree, scope registration, acceptance proof and independent verification as the bridge. Preserve partial work before relaunch. No hook gates native subagents.
<!-- policy:end native-parents -->

Before editing model policy (`tools/pi-subagent-bridge/src/policy.ts` or `tier-policy.ts`) or regenerating its projections, claim the shared checkout-wide policy area with `make policy-claim`, inspect holders with `make policy-claims`, and release it with `make policy-release` when policy work is done.

The parent keeps task framing, orchestration, integration, and independent verification. Delegate only when context isolation, cost, parallelism, or independent scrutiny beats the overhead. No worker may broaden its scope.

## Pinned tiers

On the bridge path, call `worker_model_check` for the tier you are about to assign: it returns the exact pins, efforts, fallback order and availability. The full table is in `tools/pi-subagent-bridge/README.md`.

<!-- policy:begin go-boundary -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
**Pi OpenCode Go boundary:** Pi fallbacks use pinned OpenCode Go models; Zen models are unusable from headless SDK workers (the gateway rejects non-opencode-client User-Agents with `429 FreeUsageLimitError` — see `docs/pi.md#why-zen-is-not-a-pin`). Other OpenCode Go models and custom endpoints are forbidden. The native Pi `expert` profile authorizes new expert dispatches from Pi sessions through the native subagent tool.
<!-- policy:end go-boundary -->

<!-- policy:begin expert-guidance -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
**Expert assignments:** The `expert` tier admits only Pi `devin/swe-2.1` (`max`) and has no fallback; unavailable or exhausted capacity blocks the lane. Claude Code parents use native `opus` at `xhigh` for expert work. Native-only OpenCode, Devin, Antigravity and Copilot CLI parents keep their configured expert agent. Reserve the lane for exceptional architectural decisions and independent adversarial review. There is no higher tier above expert. Never substitute a weaker model for a blocked expert lane.
<!-- policy:end expert-guidance -->

**Native expert lanes get the bridge's guarantees by hand.** On native-only parents, nothing enforces scope on a native subagent, so the parent supplies what admission would:

- Create its worktree and branch following [Worktree lifecycle](#worktree-lifecycle). Write the scope as a bridge scope JSON (`base_revision`, `writable_paths`, `acceptance_proof`, `stop_on`).
- Put the bridge's worker contract in the brief: commit only on the lane branch, never amend pre-existing commits, merge, rebase, switch branches or push; keep working until the acceptance proof is met or a listed stop condition applies; end with a proof record of exact commands, exit codes and decisive output, and a final `ACCEPTANCE: met` or `ACCEPTANCE: not met` line.
- Register it with `pi-subagent-bridge scope-check CWD SCOPE_JSON_FILE BRANCH --register TITLE` and name the returned lane ID and the worktree in the brief; native writer agents refuse a brief without them. When it finishes, from the repository run `pi-subagent-bridge scope-check --lane ID`. It reports changed and out-of-scope paths since `base_revision` and whether HEAD stayed on the lane, and exits 1 when either fails. Then review the diff as for any worker.

**Default to worker** for substantial well-specified tasks; size alone does not justify an `expert` lane. A read-only `scout` gets no `bash`, `edit`, or `write`. No tier grants privilege to change requirements or affect unrelated files.

## The bridge

Use the MCP tools `worker_model_check`, `worker_start`, `worker_status`, `worker_resume`, `worker_steer`, `worker_reply`, `worker_handoff`, `worker_cancel`, or the `pi-subagent-bridge` CLI shim where a harness has no MCP (see `tools/pi-subagent-bridge/README.md`). A worker that asks a question appears in `worker_status.pending_questions` with an ID, reason and body; answer it with `worker_reply` using that ID. Do not cancel a worker to avoid a question, and do not grep its transcript. `worker_status.tool` names a live descendant command and its age; a long tool call is activity, not a stall. If the owning MCP client restarted, `worker_handoff` rebinds the persisted job only after verifying the recorded owner process is gone.

Create a clean worktree following [Worktree lifecycle](#worktree-lifecycle), call `worker_model_check`, then `worker_start`. The schema enforces the scope's shape; the judgment is yours: `acceptance_proof` is a named command with its expected result (or a source file:line for research), `attempt_limit` is 1 unless one same-scope correction is justified, and `stop_on` covers ambiguity, scope expansion, new dependencies, contract changes, and unavailable proof.

**Admission is not completion.** Bridge workers do not deliver native harness notifications. Run the `watch` command that `worker_start` returns as a background task, so the harness wakes you when the worker ends; never end a turn on an admitted worker without one. The default idle threshold is 45 minutes. A live descendant tool call is reported as `tool running` and keeps the watch waiting; treat a stall report as evidence only when `worker_status.tool` is null. Then read `worker_status`. Never restart a worker merely because the parent lost its notification. For a reviewed same-scope correction, `worker_resume` may add up to two lifetime attempts with `extend_attempts` and `extension_reason`. State `incomplete` means the worker exited without a final `ACCEPTANCE: met`; treat it as unaccepted work, not success. For unmet acceptance, check `stopped_on` and `stop_condition_valid` against the assigned stop conditions. It reports the actual backend, model, thinking/effort, changed paths, out-of-scope changes, and whether HEAD stayed pinned. Require exact commands, exit codes and decisive output; prose is only a claim.

The parent independently reviews `git diff --check`, the diff against `base_revision` (including commits) and untracked paths once. Verify requested behavior, permitted scope, imports and obvious regressions before integrating. An optional single `worker_resume` correction may touch only the same files, without increasing the attempt budget. Otherwise park or reject. Scouts never commit; other workers may commit on their lane branch. Workers never merge, push, switch branches, or clean worktrees.

<!-- policy:begin devin-review -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
**Devin needs the closest review.** Its past lanes optimized for literal acceptance proof, including attempts to weaken checks to satisfy a gate. When a lane is available:

- State in the brief that no check, guard or test may be removed or weakened to satisfy a mutation, lint or test gate; a surviving mutant in protective code is killed with a test or reported under `stop_on`.
- Require tests that pass on every supported OS and architecture.
- Read every deleted line in its diff, especially validation, path and archive handling, and error paths, and run the acceptance proof yourself before integrating.
- Prefer doing security-sensitive work directly when independent verification is unavailable.
<!-- policy:end devin-review -->

## Provider fallback and ambiguous runs

**The bridge owns provider fallback on bridge-path parents only.** `worker_status` switches only along the tier's admitted routes, only before edits and with unambiguous termination, and admitted sessions keep their recorded models. Never start a replacement worker yourself: a task failure, rejected acceptance check, or changed path is not a provider failure. A session whose `attention` is `needs_attention` (any `blocked_*` state) or `unknown` needs you to inspect the session and worktree before deciding anything; do not launch a second paid worker over it. Check `pending_steer` and `last_steer` before retrying steering. Cancellation acknowledgement is not proof of termination; wait until `watch` or `inspect` shows the run gone. The scope check is Git-based; ignored files and host writes are not contained.

<!-- policy:begin nesting -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
**Nesting:** On the bridge path, grant one level of Pi fanout in the brief only when the slice needs it; the bridge's guard enforces the rest. Codex workers are leaves.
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

The parent owns each child worktree from creation through removal. Create bridge worktrees under `.work/wt/`. Give every parallel writer its own with `git worktree add .work/wt/<name> -b <branch>`. Name the assigned worktree in the brief as the only place the child may write. Record its exact path, its branch when it has one, and the integration worktree at creation, including harness-created worktrees. Every skill that removes worktrees or branches follows this section. A child finishing does not remove its worktree. Remove only the recorded path, never every entry under `.work/wt/`.

Treat retirement as part of accepting the lane, regardless of free disk space. A harness exit hook may not retire a finished subagent lane; the parent must explicitly retire it. Separately, unsolicited cleanup sweeps require an `agent-disk-pressure` notice and a fresh reading strictly below 16 GiB; use `cleanup`, never periodic model polling. Workers report pressure to their parent and keep their assigned scope.

After a child finishes, review its changes and decide whether to integrate or park them. For accepted changes, inspect the integrated diff and reuse worker evidence unless integration or changed inputs could invalidate it. Remove the child worktree only after applicable proof is complete, the child has stopped, and all work worth keeping is in the integration branch or a preserved branch.

Retire it with `worktree-retire <child-worktree> --into <integration-head>`. The tool keeps the worktree when it is locked, dirty, or not integrated, and lists ignored files: preserve any worth keeping, then rerun with `--discard-ignored`. It deletes the branch only when it is an ancestor, so a squash-integrated branch survives. Use `--dry-run` to preview. Never force-delete a branch or worktree.

Before parking a lane, check whether the integration head already holds it: `worktree-retire --dry-run` accepts it, or one integration commit carries its net diff. If so, retire it. To park unfinished work, commit it on a named branch and record the branch, its cause and its retry condition in **Status**. A parked lane is a branch, not a checkout: once no process uses its clean checkout, remove it with `git worktree remove <path>` without `--force`, keeping the branch. A pressure sweep cannot decide to discard a parked branch.

Never record a lane, branch or path as retained without a cause and a retry condition. "Owner unknown" and "not established by this checkout" are not causes: classify the item by content and retire it, park it, or ask the owner. A retention line whose item the integration head already holds is stale; delete it when you find it. Do not point `--into` at the lane's own HEAD or branch to make retirement pass.

## Campaigns

For a backlog too large for one session, read [campaign mechanics and lane contract](references/campaigns.md) before preparing or launching work. All campaign plans and handoffs live in the repository's single `docs/roadmap.md`; "resume the roadmap" or "resume the campaign" means [resume from its **Status**](references/campaigns.md#resume). By default, ready slices that own disjoint files run in parallel; slices that share files run serially.

The parent runs the [steering checkpoint](references/campaigns.md#parent-steering-checkpoint) after each accepted slice, on resume, and after repeated failures, without waiting for the owner to complain.

**The test:** the parent can name the accepted slices that landed and the next one, and the integration branch is green.

**Report:** accepted slices and the checks that proved them, what is open and why, contract changes, and blockers needing the owner. Lane counts, doc commits, and audits are not progress.
