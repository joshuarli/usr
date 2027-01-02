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
**XFX-native delegation and native harness subagents.** The shared bridge is disabled in harnesses.json; enabled harnesses use their native subagents directly, without bridge probes, worker routes or lane registration. XFX sessions delegate through the native `subagent` tool with worktree admission (`subagent start`), wait for completion or a `question` and reply with `subagent answer`, and `steer`, `cancel`, `resume`, `status` or `list` stored children; children are leaves, XFX owns pre-edit provider fallback, and durable records are read with `xfx observe --json`, `session-inspect inspect xfx <ID>` and the read-only `sh tools/session/records-mcp.sh` adapter. XFX tier profiles pin `opencode-go/deepseek-v4.1-flash`: scout `low`, mechanic `high`, worker `high`, expert `max`. The direct OpenAI API-credit route stays enabled behind `pi-codex-api` and `xfx`: `xfx-codex-api` and `xfx-codex-api-interactive` run it natively on XFX's generated `openai` profile, with the vault key in a 0600 file and the strict `gpt-6-luna` and `gpt-6.2-sol` model allowlist plus expert-only `gpt-6.3-astra` at medium. If a harness has no native subagent capability, the parent does the work. The `god` tier is native to Claude Code only and never a bridge tier. The model families `gemini-4-carbon` and `gpt-6-astra` and `gpt-6.1-astra` and `gpt-6.2-astra` and `claude-fable` and `fable` are prohibited, including every effort variant.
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
Use the native tier mappings in [references/pins.md](references/pins.md). XFX sessions start children with the `subagent` tool at the profile's pinned child model and effort; other enabled harnesses use their own mappings there. Bridge model-check and worker tools are disabled.

**Compare models first.** Never launch a stronger model. A weaker model may use higher reasoning effort. On the same model, cap reasoning effort at the parent's level. If the pinned tier exceeds these limits, use your own model and effort or do the work yourself.
<!-- policy:end pin-check -->

<!-- policy:begin go-boundary -->
<!-- policy:end go-boundary -->

<!-- policy:begin expert-guidance -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
**Expert assignments:** Use the harness's configured native expert lane when available. XFX sessions use the `expert` profile pinned to `opencode-go/deepseek-v4.1-flash` at `max`. Keep the work with the parent if no native expert pin is configured. Reserve expert work for exceptional architectural decisions and independent adversarial review; never launch a bridge provider to supply a missing native lane.
<!-- policy:end expert-guidance -->

<!-- policy:begin coordinator-lanes -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
**Coordinator-launched headless lanes:** When a coordinator launches external CLI lanes instead of native subagents, use Antigravity CLI (`agy`) with `gemini-helium-high` for workers and `gemini-helium-xhigh` for experts; use `gemini-4-neon-medium` only for a coordinator session and `gemini-4-neon-high` only for explicit `god` mode. This is a routing rule for coordinator-launched lanes, not a change to any harness's native subagent pins. See [references/pins.md](references/pins.md) and `docs/antigravity-native.md`.
<!-- policy:end coordinator-lanes -->

<!-- policy:begin native-scope -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
**Native lanes are scoped by the parent.** Create the writer's worktree and branch following [Worktree lifecycle](#worktree-lifecycle). Put its assigned worktree, base revision, writable paths, acceptance proof and stop conditions in the brief. For an XFX child, pass `admission` to `subagent start` with `writable_paths` (relative files or directory prefixes ending `/`, at most 20; `[]` for a read-only child) and optional `base_revision`, `branch`, `worktree`, `attempt_limit`, `acceptance_proof` and `stop_on`. XFX creates the linked worktree and branch (defaults `.work/wt/child-<first 12 hex>` and `child/<first 12 hex>`), confines edits and the shell working directory to it, refuses out-of-scope writes with `tool_scope_error`, and reverts out-of-scope shell changes to stop the child (`stopped_on`). No bridge lane ID or scope-check command is required.

Workers commit only on their assigned branch and must push the reviewed lane branch before terminal handoff, including blocked work (a push is not acceptance), but never force-push or push another ref. They never amend pre-existing commits, merge, rebase, or switch branches. End with exact proof commands, exit codes and decisive output, plus `ACCEPTANCE: met` or `ACCEPTANCE: not met`. The parent checks `git diff --check`, the complete diff against the base revision (including committed changes), untracked paths and the final branch before integrating. XFX children are confined to their admitted worktree by tool scope and post-step checks; other native subagents have no bridge containment, so verify their scope independently.
<!-- policy:end native-scope -->

**Default to worker once delegation is justified** for substantial well-specified tasks; size alone does not justify an `expert` lane. A read-only `scout` gets no `bash`, `edit`, or `write`. No tier grants privilege to change requirements or affect unrelated files.

<!-- policy:begin bridge -->
<!-- policy:end bridge -->

<!-- policy:begin xfx-dispatch -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
## XFX native delegation

Delegate only when the expected critical-path or quality gain outweighs startup, context transfer and review. Pick the assignment's tier profile before starting the session: `scout` for read-only evidence, `mechanic` for specified mechanical edits, `worker` for scoped implementation and `expert` for difficult reasoning or independent review. XFX sessions delegate through the native `subagent` tool; the shared bridge is disabled and children are leaves.

- **Tier pins:** each native profile's `subagent` block pins its child turns to the profile's own model and effort; the `interactive` profile uses the `worker` pin. The native tier profiles pin `scout`: `opencode-go/deepseek-v4.1-flash` at `low`; `mechanic`: `opencode-go/deepseek-v4.1-flash` at `high`; `worker`: `opencode-go/deepseek-v4.1-flash` at `high`; `expert`: `opencode-go/deepseek-v4.1-flash` at `max`. The read-only `scout` profile has no `subagent` tool. Never raise a child above the parent's model or effort ceiling.

- **Start a scoped child:** call `subagent start` with `prompt` and `admission` (`action: "start"`). `admission` requires `writable_paths` (at most 20 unique relative files or directory prefixes ending `/`; `[]` for a read-only child; no leading `/`, no `.`, `..`, `.git` or `.work` segments and no wildcards) and accepts `base_revision` (40-hex commit; default parent HEAD), `branch` (default `child/<first 12 hex>`), `worktree` (absolute; default `<repo>/.work/wt/child-<first 12 hex>`), `attempt_limit` (1 or 2; default 1), `acceptance_proof` and `stop_on` (1-2000 characters). XFX creates the linked worktree at that revision and branch, refuses a held worktree, confines `write_file`/`edit_file` and the shell working directory to it, refuses out-of-scope writes with `tool_scope_error` (`out_of_scope`), and reverts out-of-scope shell changes and stops the child as `stopped_on`. `admission` is accepted only by `start` for a new child and cannot change later. `spawn` runs a one-shot child synchronously without admission; `resume` continues a stored child synchronously.

- **Wait, steer, answer and cancel:** `subagent wait` (default 30 seconds; `timeout_seconds` 0-600) returns on completion or a pending question. A pending question appears as `status: "question"` with `question: {id, text, asked_at, answered_at}`; reply with `subagent answer` (`session`, `question`, `text`). `subagent steer` queues a note delivered at the child's next request and is refused while a question is pending (`answer it first`), so answer first and never cancel a child to avoid a question. `subagent cancel` stops a running child; `subagent resume` continues a stored child; `subagent status` with `session` shows one child and without `session` lists the workspace's children; `subagent list` lists them too. A child inherits the parent's permission map with `subagent`, `toolbox` and `ask_user_question` removed: `allow` rules stay allowed, `ask` rules are denied inside a child, and the child-only `question` tool asks the parent.

- **Owner handoff:** the child record persists at `$FX_HOME/sessions/v2/<id>/child.json` with its journal. A new parent session in the same workspace can `subagent status`, `answer`, `wait`, `steer`, `resume` or `cancel` a stored child, and `owner`/`owner_history` record the handoff. With `XFX_XD_STORE` set, scoped children are admitted and supervised through the XD store's `xd.lease` and `xd.worker` records.

- **Route fallback:** `subagent.routes` in the profile settings lists ordered pinned routes `{provider, model, effort}` (at most 8). A recognized provider refusal (401/403/429, usage/quota/rate-limit or unavailable text) records a cooldown keyed `provider/model` in `<workspace>/.work/xfx/exhaustion.json`; XFX switches to the next eligible route only before any tool effect commits in the attempt and records `route`, `route_status`, `routes_tried` and `fallback_detail` on the child. Never start a replacement child for a task failure, rejected acceptance check or changed path.

- **Receipts and records:** `xfx observe --json --session <id>` emits the validated `session.observe/v1` document (entries, per-request usage rows, tool calls, lineage and linked XD records); `session-inspect inspect xfx <ID> --json` reads it, and `usage xfx` or `session-inspect cost xfx` aggregate tokens with unknown fields left unknown. The read-only MCP adapter `sh tools/session/records-mcp.sh` answers `worker_list`, `worker_status` and `worker_receipts` from the XFX child records, `xfx observe --json` and the XD store when `XFX_XD_STORE` (else `$XD_STATE_HOME/fleet.sqlite`) and `XD_SRC` (or `xd.xsh` on `PATH`) are available; `subagent-bridge inspect`, `watch` and `campaign` also report these durable sessions read-only. No harness MCP registration is installed while the bridge is off; start the adapter from a checkout when you need it.
<!-- policy:end xfx-dispatch -->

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
**Nesting:** Follow each native harness's configured depth and child-profile limits. A child may delegate only when its brief permits it; no shared bridge launch is allowed. XFX children are leaves: XFX removes `subagent` and `toolbox` from their tools, denies `subagent` and `toolbox`, and gives them a `question` tool for the parent.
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
