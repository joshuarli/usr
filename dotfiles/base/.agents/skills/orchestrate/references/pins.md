# Native pins

Read only the section for the harness you are running in.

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
| expert | `usr-expert` | `gemini-4-neon-medium` | `medium` | `pro` |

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

**Codex native subagents:** Use tier-matched native subagents directly. The native model and reasoning-effort pins are: scout: `gpt-6-luna` (`medium`); mechanic: `gpt-6-luna` (`high`); worker: `gpt-6.2-sol` (`medium`); expert: `gpt-6.3-astra` (`medium`); god: `gpt-6.3-astra` (`high`). Pass both on every spawn; never rely on the unspecified-child defaults in `.codex/config.toml`. If the spawn tool requires a fresh context for model and reasoning-effort overrides, use `fork_turns="none"` with a self-contained brief. If a configured pin is unavailable, report that lane unavailable instead of silently substituting another model. If OpenAI's cybersecurity content filter stops a lane (`flagged for possible cybersecurity risk`), rerun it from its preserved work in a fresh session on `gpt-6.3-astra` at the same effort; this is the one sanctioned substitution. Use the same brief, worktree, scope and independent verification, without bridge lane registration. No hook gates native subagents.
<!-- policy:end native-parents -->
