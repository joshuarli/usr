# Native pins

Read only the section for the harness you are running in.

<!-- policy:begin native-parents -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
**OpenCode exception:** A top-level OpenCode session never uses `subagent-bridge`, at any tier or as a fallback. Delegate only through its configured native agents or built-in `general`/`explore`. Tier pins are fixed, so a free top-level model does not relax them. The configured tier agents use these pins regardless of the top-level model:

| Tier | Model | Effort |
| --- | --- | --- |
| scout (read-only: no `shell`, no `edit`) | `opencode/hy4-flash-free` | high |
| mechanic | `opencode/hy4-flash-free` | high |
| worker | `opencode-go/deepseek-v4.1-flash` | high |
| expert | `opencode-go/deepseek-v4.1-flash` | max |

Scout and mechanic prefer their free pins. If a free-tier launch fails before any work with `FreeUsageLimitError` (`Free usage limit reached`), relaunch the same brief at the same tier and effort on the generated paid same-model agent instead of improvising another model or harness: `scout` uses `scout-paid` (`opencode-go/hy4-flash` at `high`); `mechanic` uses `mechanic-paid` (`opencode-go/hy4-flash` at `high`). Never use a paid fallback agent proactively or switch tiers, models, or harnesses; preserve any partial work before relaunching.

Bridge pins, fallbacks, and nesting rules do not apply on this path.

**Devin exception:** A top-level Devin session never uses `subagent-bridge`, at any tier or as a fallback. Use native `run_subagent` subagents with SWE-2.1 Max only. Both the main model and default subagent model are pinned, so built-in `subagent_explore` and `subagent_general` are available. Skip the shared tier router and `decide`; the optional named profiles below also use the same model. Block unavailable capacity instead of choosing a paid model.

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
| scout | `usr-scout` | `gemini-helium-medium` | `medium` | `flash` |
| mechanic | `usr-mechanic` | `gemini-helium-low` | `low` | `flash` |
| worker | `usr-worker` | `gemini-helium-high` | `high` | `flash` |
| expert | `usr-expert` | `gemini-helium-xhigh` | `xhigh` | `flash` |

The CLI's documented agent schema accepts `model: flash/pro` selectors, not exact model IDs or effort pins. Treat these as target allocations, check actual child model and effort on first use, and block any lane resolving to Carbon or an unexpected model. Carbon may only be selected manually by the owner, outside delegation. See `docs/antigravity-native.md`.

**Copilot CLI pilot:** A top-level Copilot session delegates only through the named native `task` agents below; never launch the shared bridge or use built-in agents as a fallback. Do not use Auto. The following candidate pins require authenticated model and effort attestation before delegation; block any unattested or unavailable lane.

| Tier | Native agent | Candidate model | Effort |
| --- | --- | --- | --- |
| scout | `usr-scout` | `mai-code-2-flash` | `low` |
| mechanic | `usr-mechanic` | `mai-code-2-flash` | `low` |
| worker | `usr-worker` | `mai-code-2` | `medium` |
| expert | `usr-expert` | `mai-code-2` | `high` |

The parent supplies the native lane worktree, written scope, acceptance proof and independent review. Children are leaves. Required model policy and strict tool lists are not worktree containment or proof of effective effort. See `docs/copilot-native.md`.

**Muse Code exception:** Use native `subagent_spawn` with the named agent definitions in `~/.config/muse/agents/` (`usr-scout`, `usr-mechanic`, `usr-worker`, `usr-expert`). Their frontmatter owns the Ember model and effort pins. Do not override them or use anonymous/workflow children for tiered assignments. Check the account offers Ember and verify effective child model and effort; reject mismatches, including inherited fallback. No bridge or `decide` call. Give each writer an isolated worktree and explicit scope; independently verify the result. Children are leaves. Keep the task with the parent if the tier is unavailable or the orchestration skill's model and effort rules forbid it. Muse uses Meta's account data terms rather than OpenRouter ZDR; Contributor mode allows Meta to use prompts, code and outputs for training.

**Claude Code native subagents:** Use tier-matched native subagents directly: scout: `haiku` (`high`); mechanic: `sonnet` (`low`); worker: `sonnet` (`medium`). `expert` uses `opus` with `medium` effort. `god` uses `opus` with `xhigh` effort only for an explicit, evidenced reasoning escalation after expert; observe the parent model and effort ceiling. Never use god for capacity fallback. Pass the listed model and effort explicitly on each non-fork `Agent` invocation and verify both in `/tasks`. Do not silently substitute or override the parent-effort ceiling. Keep the same brief, worktree, scope and independent parent verification; no bridge lane registration is needed. No hook gates native subagents. If a configured model is unavailable, keep the task with the parent instead of substituting another provider.
<!-- policy:end native-parents -->

<!-- policy:begin xfx-native -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
**XFX native subagents:** An XFX session delegates through the native `subagent` tool; the shared bridge is disabled. XFX removes `subagent` and `toolbox` from child tools, denies both inside a child, and gives the child a `question` tool, so children are leaves. Each native tier profile's `subagent` block pins its child turns to the profile's own model and effort; the `interactive` profile uses the `worker` pin:

| Tier | XFX profile | Model | Effort |
| --- | --- | --- | --- |
| scout | `scout` | `opencode-go/deepseek-v4.1-flash` | low |
| mechanic | `mechanic` | `opencode-go/deepseek-v4.1-flash` | high |
| worker | `worker` | `opencode-go/deepseek-v4.1-flash` | high |
| expert | `expert` | `opencode-go/deepseek-v4.1-flash` | max |

Start a scoped writer with `subagent start` and `admission` (`writable_paths`, optional `base_revision`, `branch`, `worktree`, `attempt_limit`, `acceptance_proof`, `stop_on`); XFX creates the linked worktree and branch, confines edits and the shell working directory to it, refuses out-of-scope writes with `tool_scope_error`, and stops on reverted out-of-scope shell changes (`stopped_on`). `subagent wait` returns on completion or a `question`; answer with `subagent answer`, queue notes with `subagent steer`, stop with `subagent cancel`, continue with `subagent resume`, and inspect with `subagent status` or `subagent list`. A child with `ask` permissions cannot run them, so check the profile's allow rules. A new parent session in the same workspace can `status`, `answer`, `wait`, `steer`, `resume` or `cancel` a stored child, recorded in `owner` and `owner_history`. XFX owns pre-edit provider fallback through `subagent.routes`, `<workspace>/.work/xfx/exhaustion.json` and the child's `route`, `routes_tried` and `fallback_detail` fields. Durable records live at `$FX_HOME/sessions/v2/<id>/child.json`, link `xd.lease` and `xd.worker` records when `XFX_XD_STORE` is set, and are read with `xfx observe --json`, `session-inspect inspect xfx <ID>`, `usage xfx` and the read-only `sh tools/session/records-mcp.sh` adapter (`worker_list`, `worker_status`, `worker_receipts`). No harness MCP registration is installed while the bridge is off. Claude Code stays native with its mappings above. No bridge lane registration applies.
<!-- policy:end xfx-native -->

<!-- policy:begin coordinator-lanes -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
**Coordinator-launched headless lanes:** Owner direction (2026-12-19) for external CLI lanes launched by a coordinator; native subagent pins above remain unchanged.

- **Routing:** Use `gemini-helium-high` for workers and `gemini-helium-xhigh` for experts. Reserve `gemini-4-neon-medium` for coordinator sessions and `gemini-4-neon-high` for explicit `god` mode.
- **Antigravity headless recipe (`agy`):** `agy` has no `-C` flag, so `cd` into the worktree first (`AGENTS.md` in the working directory is honored): `agy -p "<brief>" --model gemini-helium-high --output-format stream-json --print-timeout <dur>`. Resume with `--conversation <id>` from the `init` event. Effort is encoded in the model ID (a conflicting `--effort` fails closed). Record lanes as `requested <model>` (`init` only echoes the requested model).

Full spike evidence, observed timings, event schema and gaps are in `docs/antigravity-native.md`.
<!-- policy:end coordinator-lanes -->
