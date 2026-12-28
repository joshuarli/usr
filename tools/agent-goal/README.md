# agent-goal

`agent-goal` provides the behavior of Pi's `pi-goal` extension on XFX without a native goal tool: scoped MCP tools, a `Stop` hook that continues an active goal, and owner-side record commands. XFX's recipe is [hooks.md](https://github.com/laputa-systems/xfx/blob/28c69ec/docs/hooks.md) ("Goal mode without a native goal tool"). The launcher is [`dotfiles/base/.local/bin/agent-goal`](../../dotfiles/base/.local/bin/agent-goal); the tool is `tools/agent-goal/agent_goal.xsh`.

## Record

One goal record lives at `<FX_HOME>/goal.json` (mode `0600` under a mode `0700` home; `FX_HOME` defaults to `~/.fx`), so each scoped XFX worker's private `FX_HOME` holds its session's goal and an `xfx ask` profile home holds one goal:

```json
{
  "objective": "the concrete objective",
  "status": "active",
  "token_budget": 50000,
  "tokens_used": 1234,
  "accounted_total": 1234
}
```

`status` is `active`, `paused`, `complete` or `budget_limited`; `token_budget` is a positive integer or `null`. `accounted_total` is the last Stop `usage.total_tokens` the hook counted in the current turn, so the next Stop in the same turn adds only `usage.total_tokens - accounted_total`. A fresh turn starts from zero (`stop_hook_active` is false on its first Stop). The record is caller state: XFX does not write it into the session log or `xfx observe`.

## Commands

- `agent-goal mcp` serves the stdio JSON-RPC MCP tools `create_goal(objective, tokenBudget?)`, `get_goal()` and `update_goal(status: "complete")` with the `2025-11-25` protocol revision the pinned XFX XMCP client requires. Invalid tool arguments come back as `isError` tool results.
- `agent-goal hook` handles one `Stop` event on standard input. While the goal is `active` it accounts the turn's token delta; if the budget is not exhausted it writes the record and prints `{"decision":"block","reason":"Continue pursuing the goal: <objective>. ..."}` so XFX appends `[Stop hook: <reason>]` and asks the model again within `max_agent_steps`. When `tokens_used >= token_budget` it marks the goal `budget_limited` and exits 0 without output. A missing, paused, complete or budget-limited goal is silent, and input that is not a Stop event (or not JSON) is ignored with exit 0. A parsed Stop event for an active goal whose record is malformed or whose `usage.total_tokens` is missing prints a diagnostic on standard error and exits 1; XFX's default `on_failure: proceed` ends the turn.
- `agent-goal status | pause | resume | clear` are the owner-side commands replacing Pi's `/goal pause`, `/goal resume` and `/goal clear`; they read and edit the same record, and the next Stop event sees the change.

## XFX wiring

`tools/policy/xfx_profiles.xsh` renders the profile files a scoped XFX worker receives in its `FX_HOME`:

- `hooks.json` adds a `Stop` handler `h="$HOME/.local/bin/agent-goal"; [ -x "$h" ] && exec "$h" hook; exec true` after the mail `Stop` handler; `hooks-trust.json` approves the generated file (the golden digest in `tools/policy/tests/fixtures/xfx-hooks-trust.json` is recorded from the pinned XFX `composition.hooks.approve`).
- `mcp.json` exposes `agent-mail` and `goal` (`agent-goal mcp`) stdio servers; XFX exposes the goal tools to the model as `mcp_goal_create_goal`, `mcp_goal_get_goal` and `mcp_goal_update_goal`, and the agent-mail tools as `mcp_agent-mail_*`.
- The generated non-scout profiles allow the three goal and six agent-mail MCP tools in their permission map; scouts stay read-only and deny them.

`xfx ask`, `xfx tui` and `xfx acp` load profile `mcp.json` servers. XFX `28c69ec` (`e594696`) starts profile `mcp.json` and trusted project `.mcp.json` children in ACP `session/new`/`resume` alongside client-supplied `mcpServers` (the bridge sends `[]`), and a saved-session Stop-hook re-ask journals `effect_pending` before its next `turn_pending` so the continuation commits once. XMCP `release-49899bf…-modules` accepts a server announcing `2025-06-18` (agent-mail) while the `agent-goal` server announces `2025-11-25`.

## Checks

```sh
sh dotfiles/xsh-test.sh xfx-worker a-pi-goal-mapping-follows-the-recipe
XFX_REAL_ARTIFACT="$HOME/repos/xfx/out/xfx-darwin-arm64.tar.xz" sh dotfiles/xsh-test.sh xfx-worker a-real-xfx-goal-continuation a-real-xfx-acp-persisted-workflow
```

The offline case covers the MCP protocol and tool results, record modes and refusal of unsafe state, Stop accounting (fresh turns, `stop_hook_active` deltas, budget exhaustion, paused/complete/malformed records) and the owner commands. The `a-real-xfx-goal-continuation` real-artifact case runs pinned `xfx ask --json` (persisted) against a scripted loopback provider and the policy-rendered profile files (`hooks.json`, `hooks-trust.json`, `mcp.json` with `agent-mail` and `goal`, and `settings.json`), proving `create_goal` over MCP, the Stop hook's `[Stop hook: Continue pursuing the goal: ...]` continuation, cumulative usage accounting and both the complete and `budget_limited` endings. The `a-real-xfx-acp-persisted-workflow` real-artifact case runs a persisted ACP worker session through the bridge's `xfx acp` path with the same policy-rendered profile files and a scripted loopback provider: `session/new` sends `mcpServers: []` and the profile `agent-mail` and `goal` children start; `mcp_agent-mail_send` (agent-mail announcing `2025-06-18`) and `mcp_goal_*` results appear in the committed turn; the `agent-goal` Stop hook blocks once on cumulative usage (24 tokens), the journal records `turn_pending`, `effect_pending`, `turn_pending`, `turn_committed`, `goal.json` completes at 24/24, and a `session/resume` follow-up succeeds on the committed history.
