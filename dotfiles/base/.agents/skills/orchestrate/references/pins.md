# Native pins

Read only the section for the harness you are running in.

<!-- policy:begin native-parents -->
<!-- Generated from tools/subagent-bridge/src/policy.ts; run make generate. -->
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

**Claude Code native subagents:** `expert` assignments use native subagents pinned to `opus` with `medium` effort; if that model is unavailable the expert lane is blocked, never substituted. `god` uses `opus` with `xhigh` effort only for an explicit, evidenced reasoning escalation after expert; observe the parent model and effort ceiling. Never use god for capacity fallback. Pass the listed model and effort explicitly on each non-fork `Agent` invocation and verify both in `/tasks`. Do not silently substitute or override the parent-effort ceiling. When no approved bridge backend can run because it is unavailable or exhausted, scout/mechanic/worker use tier-matched native subagents with the same brief, worktree, scope, and independent verification: scout: `haiku` (`high`); mechanic: `sonnet` (`low`); worker: `sonnet` (`medium`). A host or session whose environment sets `USR_DELEGATION=native`, such as a cloud environment without bridge providers, uses these native subagents directly; the runtime blocks bridge workers and provider probes while retaining local scope registration. Preserve partial work before relaunch. Register native lanes with `scope-check --register` and record their final check with `scope-check --lane`. A hook denies a native `sonnet` subagent while a bridge route is available; it does not gate other native subagents. Return to the bridge when capacity recovers, unless `USR_DELEGATION=native` is set.

**Codex native subagents:** `expert` and `god` assignments always use these native lanes. scout/mechanic/worker use them only when no approved bridge backend can run because it is unavailable or exhausted, or when the session sets `USR_DELEGATION=native`. The native model and reasoning-effort pins are: scout: `gpt-6-luna` (`medium`); mechanic: `gpt-6-luna` (`high`); worker: `gpt-6.1-terra` (`high`); expert: `gpt-6.3-astra` (`medium`); god: `gpt-6.3-astra` (`high`). Use scouts for read-only checks, mechanics for localized edits and workers for component implementation. Judge worker results by the acceptance checks, review findings and corrections needed. Escalate implementation only when a concrete reasoning gap remains after correcting the brief or environment. Pass both on every spawn; never rely on the unspecified-child defaults in `.codex/config.toml`. If the spawn tool requires a fresh context for model and reasoning-effort overrides, use `fork_turns="none"` with a self-contained brief. If a configured pin is unavailable, report that lane unavailable instead of silently substituting another model. If a provider refuses a lane, preserve its work and report the blocker; do not route around a refusal. Use the same brief, worktree, scope registration, acceptance proof and independent verification as the bridge. Preserve partial work before relaunch. No hook gates native subagents.
<!-- policy:end native-parents -->

<!-- policy:begin coordinator-lanes -->
<!-- Generated from tools/subagent-bridge/src/policy.ts; run make generate. -->
**Coordinator-launched headless lanes:** Owner direction (2026-12-19) for external CLI lanes launched by a coordinator; native subagent pins above remain unchanged.

- **Routing:** Use `gemini-helium-high` for workers and `gemini-helium-xhigh` for experts. Reserve `gemini-4-neon-medium` for coordinator sessions and `gemini-4-neon-high` for explicit `god` mode.
- **Antigravity headless recipe (`agy`):** `agy` has no `-C` flag, so `cd` into the worktree first (`AGENTS.md` in the working directory is honored): `agy -p "<brief>" --model gemini-helium-high --output-format stream-json --print-timeout <dur>`. Resume with `--conversation <id>` from the `init` event. Effort is encoded in the model ID (a conflicting `--effort` fails closed). Record lanes as `requested <model>` (`init` only echoes the requested model).
- **Codex headless recipe (`codex exec`):** `codex exec -C <dir> -m <model> -c model_reasoning_effort=<e> --json -o <last.md> - < brief`; resume with `codex exec resume <thread_id>`; verify the served model from `~/.codex/sessions/**/rollout-*-<thread_id>.jsonl`.
- **Codex provider refusal:** A lane stopped by the provider (`turn.failed`) is blocked. Preserve its work and report the blocker; do not route around a refusal.
- **Independent review:** For security-sensitive changes, require independent review within the permitted scope.

Full spike evidence, observed timings, event schema and gaps are in `docs/antigravity-native.md`.
<!-- policy:end coordinator-lanes -->
