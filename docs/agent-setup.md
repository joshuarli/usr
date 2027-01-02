# Agent setup

Use [`sbx`](sbx-spec.md) when running coding agents in a native macOS Seatbelt process sandbox; Linux sandboxing is out of scope. It exposes the current directory read/write and makes the tracked global skills/instructions available read-only without importing host agent authentication state. This is weaker than a VM; review the security specification and run its platform integration checks before using it for sensitive projects.

## Advisory decision routing

`orchestrate` consults the local `decide route` CLI only when the delegation tier is genuinely uncertain and verified evidence is safe to share. Skip advice for direct work, an obvious tier or a single eligible route. **Reuse your existing `cf auth login` session:** create a structured, validated JSON `TaskBrief` using `decide route --guide`, then pipe it into `decide route --baseline worker`. With no explicit REST credentials, it runs `cf ai run @cf/cloudflare/clef-flash --body @/dev/stdin`. cf resolves the OAuth profile and account, and refreshes tokens without exposing them to `decide`. Check sign-in with `cf auth whoami`. `decide doctor` checks local config and CLI presence, not live OAuth validity.

Explicit `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` still take priority for the direct REST client. This does not create credentials or change Cloudflare settings. Use a recent cf CLI with the `ai run` command. Live `decide eval --live` still uses direct REST credentials.

Do not send repository source, credentials, full transcripts, sensitive internal logs, or customer data. The route command accepts only a bounded, evidence-bearing JSON brief on stdin; plain-text task titles are rejected, and missing evidence causes a local abstention. It never prints the brief. Missing cf/login credentials, quota, provider errors, or an explicit `DECIDE_ROUTING=off` cause the existing deterministic router to remain in control; they do not block coding work. The CLI's tier advice never grants extra tools or model/provider changes. See [decide CLI](../tools/decide/README.md) and [orchestrate](../dotfiles/base/.agents/skills/orchestrate/SKILL.md) for limitations, confidence heuristics, and evaluation.

## Instructions and skills

Copilot CLI is an unqualified native-only pilot. See [Copilot setup and qualification](copilot-native.md) before installing or using the MAI lanes.

Proactive cleanup uses [disk-pressure events](agent-disk-pressure.md) and runs only below 16 GiB available system space. Codex/Claude hooks and the Pi run-entry extension stay silent on healthy disks. Other harnesses use the shared one-shot fallback in their working contract; there is no model polling loop.

[`dotfiles/base/.agents/instructions/AGENTS.md`](../dotfiles/base/.agents/instructions/AGENTS.md) remains the normal shared contract. Each other harness reads a generated regular-file projection of it that carries only that harness's delegation rules (see [instruction profiles](model-profiles.md)). Claude's `CLAUDE.md` and Codex's higher-precedence `AGENTS.override.md` instead load a small bootstrap; startup hooks select the normal or the lean contract by the model predicate in [`main.xsh`](../tools/agent-instructions/main.xsh) (`select_profile`). The contracts are alternatives, not layers. See [instruction profiles](model-profiles.md) for activation, fallback, and fresh-session boundaries.

| Harness | Global instructions | Shared skills |
| --- | --- | --- |
| Codex | `~/.codex/AGENTS.override.md` (profile bootstrap) | `~/.agents/skills/` |
| Claude Code | `~/.claude/CLAUDE.md` | `~/.claude/skills/` |
| Muse Code | `~/.config/muse/AGENTS.md` | `~/.agents/skills/` |
| OpenCode | `~/.config/opencode/AGENTS.md` | `~/.agents/skills/` |
| Devin | `~/.config/devin/AGENTS.md` | `~/.agents/skills/` |
| Antigravity CLI | `~/.gemini/config/AGENTS.md` | `~/.agents/skills/` (CLI 1.5.16+) |
| DeepSeek Harness | `${DSH_HOME:-~/.dsh}/AGENTS.md` | `${DSH_AGENTS_HOME:-~/.agents}/skills/` |
| Pi | `~/.pi/agent/AGENTS.md` | `~/.agents/skills/` |
| Copilot CLI (pilot) | `~/.copilot/copilot-instructions.md` | `~/.agents/skills/` |
| Vercel fx | `~/.fx/AGENTS.md` | `~/.fx/skills/`, `~/.agents/skills/` |
| Grok Build ([pilot](../tools/grok-pilot/README.md), off) | `~/.grok/AGENTS.md` | `~/.agents/skills/` |
| River Pilot (macOS) | `~/.config/river-pilot/AGENTS.md` | `~/.agents/skills/` |

River uses the first entry in DeepSeek's `contextWindows` as the default for threads without an override. Keep 1M first and 200K selectable. Long coding turns lose tool results at compaction, so River workers filter command output and checkpoint decisions and verified progress in the scratchpad. After a restart, check `daemon status` and confirm fresh `usage` events show a 1,000,000 window and 780,000 trigger. Compare uncached input and repeated reads per verified change before judging the larger window.

**River Pilot:** River runs DeepSeek-V4.1-Flash at `max` for threads and reviewers. Its generated contract is the lean one with River's own delegation, worktree and search rules. Sync links that contract and the settings files River reads but the owner does not edit in the app: `connections.toml` (sentry's tailnet address only), `updates.toml`, `worktree-cleanup.toml` and `review-effort.toml`, all under `dotfiles/darwin/.config/river-pilot/`. River rewrites `config.toml` and its installer writes the LaunchAgent, so `sync doctor` checks them instead and prints the command that restores a drifted key. The LaunchAgent must set `SHELL=/bin/zsh`, because the daemon runs commands through `$SHELL` and `ish` refuses to run scripts. Its `PATH` must also include `~/.local/bin`: `search` starts `rg` from the daemon's own `PATH`, and setting `SHELL` alone does not make it findable. Threads persist: `cleanup-sessions` does not touch River.

**Native delegation:** when the root `harnesses.json` switch `subagent-bridge` is false, enabled harnesses use their native subagents directly and no bridge MCP registration is generated; XFX sessions delegate through the native `subagent` tool with worktree admission (`subagent start` with `writable_paths`, `acceptance_proof` and `stop_on`), `wait`/`answer`/`steer`/`cancel`/`resume` and durable XFX/XD records. `make toggle-subagent-bridge` flips that one switch, regenerates instructions and MCP configuration, and stages the changes. When the bridge is enabled globally, `USR_DELEGATION=native` still selects native delegation for a host or session; it cannot reenable a globally disabled bridge. Claude and Codex retain their explicit native tier mappings. Native writers receive worktree, base revision, writable paths and acceptance proof in their brief, with no bridge registration prerequisite while disabled. The read-only records adapter stays an explicit checkout command, `sh tools/session/records-mcp.sh` (`worker_list`, `worker_status`, `worker_receipts`), and is not registered as a harness MCP server.

**Routing coverage:** instruction profiles and enabled harnesses share [orchestrate](../dotfiles/base/.agents/skills/orchestrate/SKILL.md), except Devin, which uses its native orchestration in both free and Fusion modes. The skill exits early in Devin; its generated routes and native-parent rules govern the other harnesses. This is instruction policy, not an interception hook. `decide` is advisory only and is not part of Devin delegation.

<!-- policy:begin routing-summary -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
The shared bridge is disabled in harnesses.json; enabled harnesses use their native subagents directly, without bridge probes, worker routes or lane registration. XFX sessions delegate through the native `subagent` tool with worktree admission (`subagent start`), wait for completion or a `question` and reply with `subagent answer`, and `steer`, `cancel`, `resume`, `status` or `list` stored children; children are leaves, XFX owns pre-edit provider fallback, and durable records are read with `xfx observe --json`, `session-inspect inspect xfx <ID>` and the read-only `sh tools/session/records-mcp.sh` adapter. XFX tier profiles pin `opencode-go/deepseek-v4.1-flash`: scout `low`, mechanic `high`, worker `high`, expert `max`. The direct OpenAI API-credit route stays enabled behind `pi-codex-api` and `xfx`: `xfx-codex-api` and `xfx-codex-api-interactive` run it natively on XFX's generated `openai` profile, with the vault key in a 0600 file and the strict `gpt-6-luna` and `gpt-6.2-sol` model allowlist plus expert-only `gpt-6.3-astra` at medium. If a harness has no native subagent capability, the parent does the work. The `god` tier is native to Claude Code only and never a bridge tier. The model families `gemini-4-carbon` and `gpt-6-astra` and `gpt-6.1-astra` and `gpt-6.2-astra` and `claude-fable` and `fable` are prohibited, including every effort variant.
<!-- policy:end routing-summary -->

## Harness lifecycle capabilities

An enabled switch means configuration and routing participation, not that every lifecycle operation was exercised on that harness. The inventory below records what was demonstrated, what is only documented, what is configured without evidence, and what has no path. It is generated from [`capabilities.xsh`](../tools/policy/capabilities.xsh); `sh sync doctor` reports enabled harnesses whose cells are still `unverified`. `verified` always names the automated check that exercises the operation, and never follows from a file being present.

<!-- policy:begin capability-definitions -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
- **Contract:** Loads a generated instruction projection at session start.
- **Bridge:** Delegates through the shared MCP bridge instead of a native-only path.
- **Native:** Has a pinned native child path with model and effort mapping.
- **Lane:** Registers a durable lane and records its final acceptance check.
- **Supervision:** Reads shared status, a pending worker question and live tool activity.
- **Control:** Steers, interrupts or resumes a child through shared commands.
- **Handoff:** Rebinds a persisted job after the owning client restarts.
- **History:** Reads a retired transcript for cross-harness recovery.
- **Mail:** Receives mail at a turn boundary automatically, or has a documented polling step.
<!-- policy:end capability-definitions -->

<!-- policy:begin capability-matrix -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
| Harness | Switch | Contract | Bridge | Native | Lane | Supervision | Control | Handoff | History | Mail |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Claude Code | on | verified | verified | manual | manual | verified | verified | verified | verified | verified |
| Codex | off | verified | verified | manual | manual | verified | verified | verified | verified | manual |
| Pi | off | manual | unsupported | unsupported | manual | unsupported | unsupported | unsupported | verified | manual |
| OpenCode | on | manual | unsupported | manual | manual | unsupported | unsupported | unsupported | verified | manual |
| OpenCode Go | on | unsupported | unsupported | unsupported | unsupported | unsupported | unsupported | unsupported | unsupported | unsupported |
| Devin | on | manual | unsupported | manual | manual | unsupported | unsupported | unsupported | verified | manual |
| Antigravity | on | manual | unsupported | manual | manual | unsupported | unsupported | unsupported | verified | manual |
| Copilot CLI | on | manual | unsupported | manual | manual | unsupported | unsupported | unsupported | unsupported | manual |
| FX | off | manual | unsupported | unsupported | unsupported | unsupported | unsupported | unsupported | manual | manual |
| Grok Build | on | manual | unsupported | unsupported | unsupported | unsupported | unsupported | unsupported | unsupported | unsupported |
| Muse | on | manual | unsupported | unsupported | unsupported | unsupported | unsupported | unsupported | manual | manual |
| DeepSeek Harness | off | manual | unsupported | unverified | unsupported | unsupported | unsupported | unsupported | manual | manual |
| OpenRouter | on | manual | unsupported | unsupported | unsupported | unsupported | unsupported | unsupported | manual | manual |
| XFX | on | unsupported | unsupported | unsupported | unsupported | unsupported | unsupported | unsupported | unsupported | unsupported |
<!-- policy:end capability-matrix -->

<!-- policy:begin capability-evidence -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
| Harness | Capability | Named check |
| --- | --- | --- |
| Claude Code | Contract | `dotfiles/instructions-test.xsh` |
| Codex | Contract | `dotfiles/instructions-test.xsh` |
| Claude Code | Bridge | `dotfiles/bridge-mcp-test.xsh` |
| Codex | Bridge | `dotfiles/bridge-mcp-test.xsh` |
| Claude Code | Supervision | `dotfiles/bridge-sessions-test.xsh` |
| Codex | Supervision | `dotfiles/bridge-sessions-test.xsh` |
| Claude Code | Control | `dotfiles/bridge-worker-test.xsh` |
| Codex | Control | `dotfiles/bridge-worker-test.xsh` |
| Claude Code | Handoff | `dotfiles/bridge-worker-test.xsh` |
| Codex | Handoff | `dotfiles/bridge-worker-test.xsh` |
| Claude Code | History | `tools/session/tests/test.sh` |
| Codex | History | `tools/session/tests/test.sh` |
| Pi | History | `tools/session/tests/test.sh` |
| OpenCode | History | `tools/session/tests/test.sh` |
| Devin | History | `tools/session/tests/test.sh` |
| Antigravity | History | `tools/session/tests/test.sh` |
| Claude Code | Mail | `dotfiles/mail-test.xsh` |
<!-- policy:end capability-evidence -->

### OpenCode native delegation qualification

OpenCode native delegation is a manual live check, not an automated conformance
test. Run it after an OpenCode upgrade or a change to the native agent pins:

1. Create a scratch checkout containing a `README.md` and a second small text file.
2. Run `opencode run --standalone --format json "Use the scout subagent to read README.md and <file>, then report exactly what the scout returned."`
3. Confirm the JSON records a `subagent` tool call and names the child session ID.
4. Query that child session in the local OpenCode database and confirm `parent_id` is the named session, `agent` is `scout`, and `model` is the configured pin (`opencode/hy4-flash-free` with `high` effort). Confirm the generated paid failover agents `scout-paid` and `mechanic-paid` are configured at `opencode-go/hy4-flash` with `high` effort.
5. Run `session-inspect inspect opencode <child-ID> --json` and confirm the lineage and ordered read events.

The 2026-11-30 run used the then-configured Beam Free scout, returned both
fixture files, and recorded the expected parent and model. It does not qualify
the HY4 Flash Free replacement selected on 2026-12-02. A pass is manual evidence;
it does not upgrade the cell to `verified` without an automated check.

### Other native delegation qualifications

These paths are `manual`, not `verified`: follow the named procedure before
relying on them, and record the observed child model and effort.

- **Devin:** the 2026-11-30 live run used `swe-2-1-low` (free) and the native
  `run_subagent` profile `usr-scout`. The main chain recorded SWE-2.1 Low, the
  child read both fixture files, and no edits were made. Re-run the same
  bounded prompt after a Devin upgrade or a change to the `usr-*` profiles.
- **Antigravity:** the 2026-11-30 live attempt used `gemini-4-hydrogen-low` but
  the account returned HTTP 429 individual quota exhausted. Follow the resolved
  model and effort attestation in [`antigravity-native.md`](antigravity-native.md)
  after quota returns; do not treat the configuration as evidence.
- **Copilot CLI:** the binary is not installed on this host, so no live run was
  possible. Follow the install, authentication, model attestation and bounded
  native-dispatch steps in [`copilot-native.md`](copilot-native.md). Named-session
  history recovery is `unsupported` until a reader exists.

After updating `usr`, review `sh sync plan`, then use `sh sync` and `sh sync doctor` to apply and inspect home configuration.

Install Node.js 26.14.0 and its distribution-bundled npm (without an npm registry query) with `sh sync tools nodejs` on macOS arm64 or Linux x86_64 and arm64. No-argument `sync tools` also installs Node.js on those platforms, preferring the sync-managed runtime over any `node` earlier on `PATH` when it exists. Harness installation follows the root [`harnesses.json`](../harnesses.json) switches. Sync the tracked configuration with `sh sync`.

Antigravity CLI uses [Neon/Helium native tiers](antigravity-native.md) exclusively: its documented `flash`/`pro` custom-agent selectors do not enforce exact model or effort pins.

fx is installed by default (or alone via `sh sync tools fx`) from the pinned, checksum-verified native Vercel Labs release for macOS or Linux on arm64/x86_64. The tracked `~/.fx/AGENTS.md` is fx's projection of the canonical instructions, and `dotfiles/base/.fx/agents/{scout,mechanic,worker,expert}/profile.json` are generated native profiles from the shared typed policy. fx reads settings only from a regular file, never through a symlink, so `sh sync tools fx` merges `tools/sync/fx-settings.json` into `~/.fx/settings.json` (mode 0600, keeping keys fx saved itself and dropping only the exact retired Gateway and Contributor defaults); settings never carry credentials or tokens. The generated settings select OpenCode Go's `deepseek-v4.1-flash` (DeepSeek V4.1 Flash 1214) through a custom `openai-chat-completions` connection at `https://opencode.ai/inference/go/openai/v1`. Its command auth helper resolves the active OpenCode Go access token at runtime and emits a stable `x-opencode-session` routing header per `FX_HOME` (persisted in `~/.fx/.opencode-session`, or `FX_OPENCODE_SESSION` when set), matching the Pi `opencode-go` provider's per-session affinity; authenticate with `opencode auth login`. Interactive sessions default to `high` effort. Native FX profiles pin the same model with scout `low`, mechanic `high`, worker `high` and expert `max`; scout is read-only, writers have edit/write/shell tools, all profiles allow `toolbox` for shared skills, and they grant no MCP servers. OpenRouter ZDR profiles are omitted: FX settings can carry all five OpenRouter request constraints (`zdr`, `data_collection`, `require_parameters`, `allow_fallbacks`, `max_price`) in a custom connection request fragment, but profiles cannot select a provider connection and FX has no fail-closed ZDR endpoint or key-budget admission preflight, so profiles cannot bind to OpenRouter alongside the OpenCode Go main provider. With the shared bridge disabled, the parent handles work directly and may delegate through the native FX profiles (one level below main); when the bridge is enabled, delegated work follows the generated routing policy. No secrets, sessions, or auth tokens are checked into Git. Use `fx`, `fx ask --json "task"`, `/skills`, and `$orchestrate`.

fx uses `auto` permissions; the custom connection has no separate Gateway reviewer pin, so permission reviews use the selected `deepseek-v4.1-flash` model. It loads project instructions, disables generated titles and binary auto-upgrades, and keeps OpenCode Go as the default (the optional native AI Gateway connection uses `AI_GATEWAY_API_KEY`; see [Token Pass](token-pass.md)); `docs/mail.md` covers its lack of `agent-mail` registration. This is not a sandbox: verify fx's state/auth access before placing it in `sbx`. `~/.fx/sessions/` and credentials remain local. `/resume-session fx <ID>` does an exact, read-only file handoff where possible, while `fx resume <ID>` resumes the original conversation. Use `fx status --json`, `fx doctor`, and `fx usage` for diagnosis and bills.

**XFX and XD adoption (2026-12-26):** the [XFX + XD adoption campaign](roadmap.md#campaign-xfx--xd-adoption-and-harness-retirement) targets retiring FX, Pi and Codex as runtime dependencies while keeping Claude Code native. The pinned XFX installer supports [interactive Stencil Glimmer](sync.md#stencil-glimmer-in-xfx), managed uninstall and rollback. It also provides a read-only presence and version probe in `sh sync plan` and `sh sync doctor`, a read-only auth probe (`xfx status --json`, plus the selected broker’s `xfx subscription status --json` or `xfx stencil status --json`, printing only safe state and no account or credential data), the switch's generated capability row and resume command (`xfx ask --resume <ID> -- <PROMPT>`), and the off-by-default `xfx-worker` switch, which gates the opt-in durable XD lane (`subagent-bridge xd-run`/`xd-drive` with `xfx` and `opencode-go`). The bridge admits no XFX worker route: XFX sessions delegate through the native `subagent` tool, and the generated native profiles pin each tier's child turns (`subagent` block, 100 steps, 3600-second timeout; `interactive` uses the `worker` pin), while `scout` stays a read-only leaf. Generated XFX profiles live at `dotfiles/base/.fx/profiles/{scout,mechanic,worker,expert,interactive,gateway,openrouter,subscription,stencil,openai}/settings.json` from the typed `xfx` policy; the `openai` profile is the direct OpenAI API-credit route described under [`xfx-codex-api`](#xfx-codex-api-xfx-native-direct-api-credit-runs); the dedicated-key `gateway`, `openrouter` ZDR, `subscription` and `stencil` pins remain policy data for native XFX profiles and `usage routing`, with `gateway` and `openrouter` naming absolute placeholder key paths (`XFX_TOKEN_PASS_KEY_PATH`, `XFX_OPENROUTER_KEY_PATH`) and never key material (XFX fails closed when the key file is missing, shared or badly shaped, and OpenRouter requests carry strict producer-side ZDR and spend gates). The subscription pin records one exact model (`XFX_SUBSCRIPTION_MODEL`, `gpt-5` provisionally until the parked G2 entitlement discovery names the account's model) at `high` effort and policy-owned local budgets (1000 agent steps, a four-hour wall bound, and 256 tool-call, 128000 output-token, 2-attempt and 2-continuation bounds kept as policy data); its generated profile uses broker auth with the `http://127.0.0.1:0/v1` loopback placeholder, and trusted credentials stay in XFX's own `$XFX_STATE_HOME/subscription/credentials.json`, never in generated config. Subscription plan limits and quota events stay separate from API billing and unknown usage stays unknown. The durable XD lane drives the XFX xd driver through `xd_owner.xsh` and `xfx_provider_proxy.xsh` on the opencode-go route and records a Report per call. `agent-goal` (`tools/agent-goal/`) provides the pi-goal `create_goal`/`get_goal`/`update_goal` MCP tools, the Stop-hook continuation accounting and owner `status`/`pause`/`resume`/`clear` commands; the generated non-scout profiles allow the three `mcp_goal_*` tools and six `mcp_agent-mail_*` tools, and with `xfx` enabled `sh sync` registers agent-mail in `~/.fx/profiles/interactive/mcp.json`. On main all three switches remain off by default and nothing changes the FX default, the Pi fallback, Codex installs or their pins until the principal approves; the retirement branch ships the candidate configuration with `xfx` and `xfx-worker` on, `fx`, `fx-worker`, `pi` and `codex` off and the direct OpenAI API-credit route kept (`pi-codex-api`), and waits for the principal's G6/G7 approval before merge. The frozen acceptance corpus is [xfx-xd-retirement-corpus.json](xfx-xd-retirement-corpus.json); XD integration and the live subscription sign-in, entitlement discovery and bounded live checks remain open.

When enabled, the [Pi SDK + pi-subagents bridge](../tools/subagent-bridge/README.md) owns approved routes, durable worker state and typed native Pi nesting. Parents retain worktree scope, independent proof, diff review and integration. The CLI executors are leaves. Muse Contributor routes allow Meta to use prompts, code and outputs for training. [Pi setup](pi.md) covers pinned release installation and authentication; [agent mail](mail.md) covers cross-session and cross-host coordination.

`cleanup-sessions [--before TIME | AGE]` removes session transcripts and per-session state last modified before a cutoff (AGE ago, a UTC TIME, or by default the end of the last completed `/audit-jstack` window recorded in `~/.local/state/audit-jstack/last-audit`, else 7 days ago) from Claude, Pi, Muse, Antigravity, FX and OpenCode (whole sessions from `opencode.db`, with their messages), plus expired canonical 32-hex XFX sessions under `$XFX_STATE_HOME/sessions/v2` (default `~/.local/state/xfx`), which are retained while a writer lock is active, an in-flight effect record exists, an XD task or unresolved effect references them, or an XD store cannot be verified. It never follows symlinks, leaves settings, credentials, memory and indexes alone, and does not cover Devin, the Copilot pilot or Codex: `~/.codex` history, archived sessions and credentials are preserved read-only and never deleted. Preview with `--dry-run`; `--json` reports per-harness counts and unsupported harnesses.

For cross-harness continuation, `/resume-session <agent> <session-id|latest>` recovers a named local transcript, or the most recently active session for that agent whose recorded workspace is the current directory, and continues work in the **current** agent; it does not reopen the old agent's native process. For Claude, Codex, Pi, OpenCode, Devin, Antigravity, FX, and XFX (through XFX's `session.observe/v1` producer records; `inspect xd` reads one XD task through `xd.xsh observe`), `session-inspect inspect <agent> <ID> --json` verifies the exact ID and returns ordered events, workspace, lineage, read extent, and explicit unknowns; `inspect <agent> latest` resolves the most recently active root session recording the current directory for the readers that know their workspace (not Antigravity), and `session-inspect handoff` renders the private Markdown draft from that record. Other harnesses, including independently enrolled OMP (best-effort, read-only journal recovery), still use the documented transcript paths manually. See [the session inspector](../tools/session/README.md). It reads supported harnesses' local transcripts directly; DeepSeek TUI and Devin use their local files when readable. For Devin, `/resume-session devin <ID>` reads `~/.local/share/devin/cli/transcripts/<ID>.json` read-only, while `devin --resume <ID>` reopens the original conversation natively. Copilot named-session recovery, reset and quota reporting remain [pilot qualification work](copilot-native.md). In Pi, invoke it as `/skill:resume-session <agent> <session-id|latest>`; in Codex, use `$resume-session <agent> <session-id|latest>`.

### Native macOS desktop use

The shared [agent-desktop skill](../dotfiles/base/.agents/skills/agent-desktop/SKILL.md)
provides native desktop automation through an ordinary CLI from any harness.
It loads the installed binary's own desktop and macOS guides, so command
instructions follow the installed version. Use it for native apps, windows,
menus, and OS dialogs; continue using agent-browser for browser pages and
Electron web content through CDP.

`agent-desktop` is in the Apple Silicon macOS 27+ default tool set. To install
or update it alone, run `sh sync tools agent-desktop`, then `agent-desktop status`.
If Accessibility is missing, run `agent-desktop permissions --guide` and
grant the launching app access in System Settings; screenshots also need
Screen Recording. The installer reminds you after an install, and
`sh sync doctor` lists a non-fatal `desktop:permissions` warning until both
grants exist. The installer does not grant permissions or interact with
the desktop. See [sync details](sync.md#agent-desktop) for bundle ownership
and platform support.

### Browser-native WebMCP

The [webmcp skill](../dotfiles/base/.agents/skills/webmcp/SKILL.md)
covers sites that expose structured in-page tools through the experimental
browser API. In a bctl-managed session, use `bctl webmcp list/call` without
adding an MCP server or JS package. bctl remains opt-in through
`sh sync tools bctl`; its browser images are not yet WebMCP-qualified.
Fall back to the existing [agent-browser skill](../dotfiles/base/.agents/skills/agent-browser/SKILL.md)
and CDP/DOM actions when a page lacks the API. See
[bctl's implementation notes](https://github.com/joshuarli/bctl/blob/main/docs/webmcp.md).
The tracked skills live in `dotfiles/base/.agents/skills/`. Directory links and allowlists keep harness state outside the repository. Removed native profiles are not installed. For a custom `DSH_HOME`, install the DeepSeek adapter at `${DSH_HOME}/AGENTS.md`; `DSH_AGENTS_HOME` controls shared skill discovery.

[`SKILLS.md`](../SKILLS.md) explains skill selection and the `/do` and `/yea` workflows. To invoke `/do` directly, use `$do <task>` in Codex or fx, `/do <task>` in Claude Code, Muse Code, or OpenCode. Codex also provides `/skills`. Antigravity uses `/<skill-name>`. DeepSeek Harness loads matching skills through its skill tool. In interactive Muse Code, invoke an explicit skill with a leading `/<skill-name>` (for example `/standardize`, not `/skill <name>`); `/skills` lists skills and `/skills reload` refreshes after changes. A mid-sentence mention does not inject the body. Muse Code API, `muse serve` raw text, and headless (`muse exec`) sessions have no slash injection: when the user explicitly names an explicit-only skill and the skill tool rejects it as disabled, read the skill body directly (`~/.agents/skills/<name>/SKILL.md`, project skills under `.agents/skills/`) and work under it within existing scope and authority.

Codex native memories are enabled for advisory cross-session hints. Native extraction uses Luna, consolidation uses Sol, and background work waits at least 12 hours after activity with at least 50% rate-limit headroom.

Antigravity CLI reads skill descriptions and may activate eligible skills automatically, and its skill frontmatter allows only `name` and `description`. Keep explicit-only workflows out of its automatic selection; the user requests one in plain language or with `/<skill-name>`.

Harnesses use native skill metadata and discovery paths. The checker at [`skills.xsh`](../tools/skills/skills.xsh) validates tracked skill metadata. See [the skills guide](../SKILLS.md) for invocation rules.

### Coding standards

The [standards gate](../dotfiles/base/.agents/instructions/coding-standards.md) is the single owner of how standards are selected and applied; [docs/standards.md](standards.md) covers what a standard is and how to add one.

### Shell tool shims

`~/.local/bin/grep` gives the system grep's own answer and exit code, faster for `-r`: `rg` lists the files that contain text every match must contain, and the system grep searches those files and prints. It does this for directories only, for patterns with at least two plain characters in a row in each alternative, and without groups, intervals, backreferences, `-v`, `-c`, `-L`, `-P`, `-f`, `-R` or `--include`; every other call runs the system grep unchanged. A recursive search can print files in another order, so sort the output when order matters. `~/.local/bin/find` runs the system find for every call. It used to hand common forms to `fd`, which was slower than GNU find and left out folders it couldn't read without saying so. Both wrappers pass over scripts of the same name on `PATH`, so another copy or version of a wrapper is never taken for the system tool. The contract still prefers `rg`, `fd` and `jaq`; the wrappers keep habitual `grep` and `find` calls working without a denied tool call.

## Harness configuration

The [lean harness defaults](harness-lean.md) use small launch shims alongside native settings to disable unwanted daemon and startup work. OpenCode and Codex retain native browsing; Claude keeps native Chrome off and uses agent-browser. Web search, coding tools, MCP, subagents and session hooks remain available. The shims live separately from native launchers.

Codex's default model and effort are in its tracked [`config.toml`](../dotfiles/base/.codex/config.toml). Its native child model and effort pins, including expert and god, follow the generated policy in `orchestrate`; the bridge's admitted tiers remain separate. The native worker ceiling is 32 concurrent spawned threads, excluding the parent; multi-agent V2 derives 33 total resident-thread slots from `[agents]` without a separate override. For an exceptional swarm, start a fresh session with `codex -c agents.max_concurrent_threads_per_session=64` (65 total V2 slots). These are configured ceilings, not verified provider capacity or fleet-wide admission limits. `agents.max_depth` is a V1 setting and does not impose V2 nesting limits. The orchestration contract requires CLI workers to remain leaves.

`model_auto_compact_token_limit = 400000` binds only models whose context window exceeds it. In Codex sessions from 2026-12-15 to 2026-12-18 on sentry, threadripper and m1-max, `gpt-6.3-astra` reported a 258,400-token window and all 28 of its context drops came at 237K–245K input tokens, so the window, not this limit, sets Astra's compaction point; `gpt-6.1-terra` (475,000 window) compacted at about 400K, as configured. Input caching was 97–99% for every model, so a lower limit would mostly trade cached reads for more compactions. To re-measure, read `model_context_window` and successive `last_token_usage.input_tokens` from the `token_count` events in `~/.codex/sessions`; a drop of more than half from above 100K marks a compaction.

The tracked configs are under [`dotfiles/base`](../dotfiles/base/). Review changes after a harness writes its own config. `BASH_MAX_TIMEOUT_MS` in Claude's `settings.json` lets an agent ask for a command timeout of up to two hours; a command that names none keeps Claude Code's default. `CLAUDE_CODE_AUTO_COMPACT_WINDOW` makes Claude compact at 300,000 tokens. Without it, Opus 5.6 sessions compacted at about 366,000, and 55% of 13,254 calls between 2026-12-25 and 2026-12-27 carried more than 200,000. A replay of those calls, with compactions, re-reading and one-hour cache writes at twice the input price, put the saving at 4% to 7%; it cannot show what a summary loses. Compare `session-inspect cost claude` after a week. Claude may rewrite `settings.json`, Codex may append trusted projects to `config.toml`. Antigravity CLI owns `~/.gemini/antigravity-cli/settings.json` outright, rewriting model selection and `trustedWorkspaces` on launch, so that file is untracked and left in place. Direct Antigravity model selection follows the approved policy in `orchestrate` and requires a successful `agy models` check. OpenCode restores its `cli.json` when missing, so install its tracked symlink while the client is stopped.

The configured harnesses allow unrestricted actions. Claude disables sandboxing and uses `bypassPermissions`; Codex sets `approval_policy = "never"` and `sandbox_mode = "danger-full-access"`; Muse uses `:unrestricted`; OpenCode has an allow-all permissions rule. fx uses `auto` permissions with its selected `deepseek-v4.1-flash` connection for permission reviews instead of a Gateway reviewer. See the tracked configs for hook and notification details.

`reset-agents` clears Claude, Codex, Muse, and OpenCode state under `$HOME`; pass one harness name to reset only that harness. It keeps dotfiles-managed files and `.credentials.json`, `auth.json`, and `mcp_credentials.json`. It rejects paths outside the resolved home and paths with symlinked components. Run it only when you intend to reset state. See its [implementation](../dotfiles/base/.local/bin/reset-agents) for supported paths.

### Terminal program status and resume

Programs report activity to supporting terminals with OSC 7501 Program Status and offer authenticated resume commands with OSC 7577 Program Resume. Pi's wrapper and the Pi API launchers set `PI_PROGRAM_STATUS=1` so status reports do not depend on the terminal answering Pi's capability query. `ish` reports `idle` at its prompt and `working` while a command runs; Claude Code reports its own status after the terminal replies to its query.

A terminal that supports resume supplies `OSC7577_TOKEN` to the program it starts. The token is 22 to 64 URL-safe characters; programs use it to sign a report naming their PID, start time, working directory and argv, and must remove it before starting children. The Claude Code hook `claude-osc7577` runs on `SessionStart` and `SessionEnd`, finds Claude's TTY through its ancestor process, and writes reports directly to that TTY rather than standard output. It reports `claude --resume <session-id>` in the hook's `cwd` and clears the record on `clear`, `resume`, `logout` or `prompt_input_exit`. Missing tokens or TTYs are silent; an unencodable start report clears the record instead of publishing unsafe bytes.

Pi's native terminal UI consumes the token itself. The `pi-codex-api-interactive` launcher strips it from Pi's environment and publishes its own report for `pi-codex-api-interactive --continue` with the launcher PID, clearing it on an ordinary exit while retaining it after a signal death. Print, list, version and `--no-session` modes report nothing. `pi-codex-api` print mode also strips the token and never reports.

### Codex API batch runs

`codex-api` is the API-billed counterpart to `claude-api`: compose one job in
`$EDITOR`, or supply a prompt, then stream progress and keep a private JSONL log.
It runs on the pinned XSH runtime and requires Codex 0.173.0+, `git`, and `vault` on `PATH`. Store the key once:

```sh
vault set CODEX_API_KEY
codex-api 'Review and fix the failing tests'
codex-api --model gpt-6.2-sol --effort high 'Simplify the parser'
codex-api
```

The API organization must be eligible for Codex API-key usage. OpenAI's
[ChatGPT subscription API-credit benefit](https://developers.openai.com/api/docs/guides/chatgpt-api-credits)
explicitly excludes Codex. An enrolled organization can be rejected with
`codex_byok_restricted_by_api_credit_promo`; adding a different project key in
that organization does not change its enrollment. Use regular ChatGPT sign-in
for subscription-funded Codex, or an eligible organization with separate API
billing for this launcher. To spend the grant on coding work, use
[`pi-codex-api`](#pi-codex-api-direct-api-credit-runs) below. The launcher explains this rejection once and retains
the complete error events in its raw log.

Canceling the benefit is a billing decision, not a launcher repair: according to
the [benefit rules](https://help.openai.com/en/articles/20001626-api-credits-benefit-for-eligible-chatgpt-subscriptions),
unlinking immediately revokes unused promotional credits and prevents relinking
until the funded period ends. The launcher does not change benefit enrollment.

It defaults to `gpt-6.2-sol` at `medium` effort and standard service tier, and
rejects the repository's banned model families before accessing vault. Use
Codex's `$skill-name` syntax in single-quoted prompts. The current Git worktree
must be clean, including untracked files. Like `claude-api`, the job runs with
approvals and sandboxing bypassed. It retains the normal Codex configuration,
instructions, native subagents, and session locations, including a custom
`CODEX_HOME`.

Native workers also default to `gpt-6.2-sol` at `medium` effort. An invocation-only
`PreToolUse` hook rejects every Astra worker model, the repository's banned model
families, and custom agent roles. Other workers can use an explicit non-Astra
model and effort with `agent_type` omitted or set to `default`. The launcher
supplies a private, model-free default role so an existing role file cannot
silently select Astra. Those settings and the hook carry into native children.
An explicit top-level `--model` still follows the repository's normal model bans;
the additional Astra restriction applies to delegation.

Before retrieving the vault key, the launcher uses Codex's local `hooks/list`
interface to check that this exact hook is active and trusted. Only this
invocation's hook definition is trusted; existing hooks keep their own trust
settings. Codex 0.173.0 introduced `onFailure = "block"`, which also blocks the
spawn if the hook fails. Older clients or failed activation checks stop before
the API job starts. This guards native spawning; arbitrary commands, external
agents, or other trusted hooks that rewrite calls are outside that boundary.
It is not an account-level model or spending limit.

The launcher passes the vault key through Codex's documented `CODEX_API_KEY`
override for this invocation. The launcher privately captures `vault get` while
preserving the caller's terminal for an uncached vault unlock, then passes the
key in Codex's environment; Codex's tools and hooks may inherit it. It pins the
built-in OpenAI provider and inference URL `https://api.openai.com/v1`, ignores
inherited API keys, inference URL overrides and workload identity selectors,
and selects ephemeral credential storage. It does not run login/logout or
replace saved ChatGPT credentials. Admin-enforced authentication requirements
still apply.

Progress and the final Git status/diff summary go to stdout; diagnostics and the
raw-log path go to stderr. Logs live in `.work/logs/` (directory 0700, files 0600),
and `.work/` is added to Git's local exclude file. A nonzero Codex exit, malformed
stream, unfinished final turn, or failed Git summary produces failure. A Git
summary failure preserves an already nonzero Codex exit status. Ctrl-C/TERM stops the
owned child process group and keeps the partial log and any edits; a rerun starts
a new job, so inspect the worktree first.

Codex reports cumulative token snapshots, not billed dollars. The launcher shows
the last reported snapshot, including cache-write and reasoning counts when
available; it does not sum snapshots or double-count their components. It does
not estimate the invoice or impose a dollar cap. `--budget` is rejected. Use API
billing for actual charges, including tools, subagents, and background work.

Authentication, configuration, and event contracts were checked against the
official [non-interactive mode](https://developers.openai.com/codex/noninteractive/),
[authentication](https://developers.openai.com/codex/auth/), and
[configuration reference](https://developers.openai.com/codex/config-reference/)
documentation on December 4, 2026. The spawn guard follows the official
[hook contract](https://learn.chatgpt.com/docs/hooks),
[0.173.0 release](https://github.com/openai/codex/releases/tag/rust-v0.173.0), and
[child configuration implementation](https://github.com/openai/codex/blob/rust-v0.173.0/codex-rs/core/src/agent/child_config.rs).
Local fixtures use a dummy vault and Codex. An additional check with the official
0.173.0 binary and a local dummy Responses server verified API-key precedence,
unchanged saved authentication, native Astra denial, and hook failure blocking.
Neither check proves API key validity, model access, or live billing.

### pi-codex-api: direct API-credit runs

For Pi's full terminal UI and resumable sessions, use
[`pi-codex-api-interactive`](pi.md#interactive-api-credit-sessions). It defaults to
Sol/medium, offers an OpenAI-only model picker without Astra, and uses guarded
native Pi lanes: Luna/medium scout and mechanic and Sol/medium worker and
expert, with no god tier or automatic escalation. The batch helper
below remains useful for one-shot jobs with one chosen model and effort.

`pi-codex-api` runs a Pi SDK coding job on OpenAI's ordinary Responses API. It
uses the same `CODEX_API_KEY` vault entry as `codex-api`, but this API route is
covered by the [ChatGPT subscription API-credit benefit](https://developers.openai.com/api/docs/guides/chatgpt-api-credits).
The key must belong to the organization linked to the benefit. A ChatGPT login,
including Devin's [ChatGPT connection](https://docs.devin.ai/admin/billing/chatgpt),
uses the subscription's Codex allowance rather than the API grant.

```sh
vault set CODEX_API_KEY
pi-codex-api 'Review and fix the failing tests'
pi-codex-api --model gpt-6-luna 'Rename the helper and update its callers'
pi-codex-api --effort high 'Simplify the parser'
pi-codex-api
```

The bare invocation opens `$EDITOR`; an argument supplies the prompt directly.
The Git worktree must be clean. The launcher runs on the pinned XSH runtime with the cached sync library, so `sha256sum`
must be on `PATH` and the first run acquires the library. It requires Node, Git,
vault, and the verified Pi 1.10.0 runtime installed by `sh sync tools pi`. It checks
the installed generation's complete inventory against its release receipt and
performs an offline SDK/policy preflight before unlocking vault. It never
installs packages or accepts a mutable runtime selector.

The parent and native workers use `openai/gpt-6.2-sol` at `medium` effort unless
`--model` and `--effort` say otherwise. Both flags apply to the workers too, so a
job on a cheap model never calls a more expensive one. The model must be a direct OpenAI
GPT reasoning model in the pinned runtime's catalog, which
`pi-codex-api-interactive --list-models` prints without opening vault, and it must
support the effort. The preflight refuses anything else before it unlocks vault.
Use `--` before literal dash-prefixed prompt words, such as
`pi-codex-api -- 'Explain --help'`.
Delegation uses one native `pi-codex-api-worker` role, runs in the foreground,
and cannot spawn grandchildren. Required child extensions, a strict model
scope, a capability ceiling, and request checks enforce the same provider,
model, effort, and `https://api.openai.com/v1/responses` endpoint. Astra, custom
roles, model overrides, remote runners, and background workflows are rejected
before child requests.

Every invocation gets private settings and session storage. Saved Pi credentials,
custom provider catalogs, project settings, user extensions, and MCP servers
cannot choose a different billing route. The launcher strips inherited OpenAI,
Codex, Pi and Node preload variables, then passes the vault key through an
anonymous pipe that the SDK reads and closes before loading tools. The SDK uses
a nonsecret placeholder for credential discovery and adds the real key only to
validated OpenAI requests. Tool environments contain no vault key. It requires
an API key with the `sk-` prefix so a ChatGPT OAuth token cannot silently select
the subscription route. Project instructions and
standard skills remain available. Temporary session state is removed at exit;
normal Pi and Codex login files remain unchanged.

The job has ordinary shell access without an OS sandbox. The native delegation
rules do not prevent arbitrary shell commands from starting unrelated clients,
and they are not an account-level model or spending limit. The key remains in
the launcher and SDK processes' memory; this is not isolation from arbitrary
code running as the same user. Use API project permissions and budgets for
account controls.

Progress and the required final Git summary appear on stdout. The private JSONL
log under `.work/logs/` retains SDK events and stderr records with the exact
API key redacted. The footer reports token categories and Pi's model-cost
estimate, including reported native worker usage. It is not a billing receipt;
there is no `--budget` cap. Paid API funds may be used after the grant is exhausted.
A nonzero SDK status, error event, missing final completion, malformed stream,
or failed Git summary fails the command. Interrupts stop the owned process group,
preserve the log and edits, remove private session state, and retain signal death.

Offline verification covers the vault/editor terminal boundary, credential and
prompt isolation, private file permissions, failure propagation and real signals.
The actual Pi SDK fixture supplies synthetic Responses SSE for a parent/native
worker/parent sequence and checks forbidden delegation before any worker
request. It does not verify the API key, account entitlement, or real credit use.

### xfx-codex-api: XFX-native direct API-credit runs

The XFX-native counterpart of the retained direct API-credit route is
`xfx-codex-api` for one-shot jobs and `xfx-codex-api-interactive` for the XFX
terminal UI. Both run the pinned XFX against OpenAI's ordinary Responses API
using the same `CODEX_API_KEY` vault entry and are gated by the retained
`pi-codex-api` switch plus the `xfx` harness switch in
[`harnesses.json`](../harnesses.json); the Pi launchers above stay available
until the XFX route is qualified and the owner approves the replacement.

```sh
vault set CODEX_API_KEY
xfx-codex-api 'Review and fix the failing tests'
xfx-codex-api --model gpt-6-luna --effort low --role mechanic 'Rename the helper'
xfx-codex-api-interactive
xfx-codex-api-interactive --continue
xfx-codex-api-interactive --list-models
```

The generated `openai` profile at
`dotfiles/base/.fx/profiles/openai/settings.json` declares the provider
connection `openai` with protocol `openai-responses` at
`https://api.openai.com/v1`, a placeholder credential path
(`/xfx/trusted/.openai-api-key`; never key material), the model allowlist
gpt-6-luna (context 200000, low/medium/high), gpt-6.2-sol (258400,
low/medium/high) and expert-only gpt-6.3-astra (258400, medium) with empty
`reasoning_efforts` entries, and the native subagent route pinned to the direct
provider. The launcher defaults to `gpt-6.2-sol` at `medium` on the `worker`
role; `scout` is read-only Luna, `mechanic` is coding Luna, `worker` and
`expert` are Sol, and only `expert` may select Astra at medium. The prohibited
model families are refused before vault opens, the interactive model picker
omits Astra, and XFX refuses any undeclared model or `max` effort at its own
boundary. There is no god tier and no automatic escalation.

The batch launcher requires a clean Git worktree, validates the pinned XFX
(`USR_XFX_EXEC` overrides the binary for fixtures), reads `CODEX_API_KEY` from
vault in the foreground, and writes the key only to a mode-0600 absolute
regular file inside a private mode-0700 per-job XFX home with the private
`settings.json`; the key is never placed in the child environment, logs or
output, every captured stream is redacted, and the private home is removed at
exit. Inherited OpenAI, Codex, Pi, Azure, Anthropic, FX and XFX variables, Node
preload paths and the terminal resume token are stripped. Batches run
`xfx ask --json --no-save` bounded by XFX's 300-second ask timeout and 200 model
steps (`XFX_DIRECT_MAX_AGENT_STEPS`), report receipt tokens (no dollar estimate)
and the final Git summary, and keep a mode-0600 redacted JSONL log under
`.work/logs/`. The interactive launcher keeps resumable sessions under
`$XDG_STATE_HOME/xfx-codex-api` (default `~/.local/state/xfx-codex-api`), writes
per-launch settings and a temporary key file, and removes both at exit.
`--list-models`, `--help` and `--version` never unlock vault.

`USR_XFX_DIRECT_BASE_URL` accepts only the pinned endpoint or a loopback
`http://127.0.0.1:<port>/v1` scripted-gateway replay URL, so qualification can
drive the real launcher and XFX over a loopback Responses gateway. The
request-shape fixture the XFX producer binds to is
[`tools/xfx-adoption-direct-api/fixtures/request-shape.json`](../tools/xfx-adoption-direct-api/fixtures/request-shape.json);
the `xfx-adoption-direct-api` check validates the generated profile, fixture
and gateway offline, then runs the real-XFX cases when an XFX archive that
ships XFX-8 is available (the pinned archive or `XFX_REAL_ARTIFACT`).

XFX-8 is merged on XFX main (`3c1e9060`, docs `21abae9`) but no release is
tagged yet, and the pinned 0.0.21 archive predates it, so the real-XFX cases
skip on the pinned pin and the PI-13 / PI-14 ledger rows stay pending. The
qualification passes all six cases (including the four real-XFX ones) with
`XFX_REAL_ARTIFACT` naming the candidate darwin-arm64 archive built from that
tree; two XFX gaps surfaced there: `xfx status --json`/`doctor` reject a
profile containing the native `subagent` tool as an unknown tool, and the CLI
reports an HTTP 401/403/429 as `turn failed (provider exchange failed)` without
a typed stop code until its `provider_stop` pattern includes
`provider request rejected (401|403|429)`. Known producer limits recorded in
the fixture and ledger: XFX sends no `max_output_tokens` and no `service_tier`;
there is no 200-request cap in the producer; 429 retries with a `try again in`
hint are bounded to 3 (4 requests), fewer than the Pi transport's 12; the key
file must be absolute mode-0600 regular (no pipe or fd); the decoder requires
`response.model` to equal the requested model, so dated snapshot ids fail
closed; and `xfx settings generate` does not emit a direct profile (usr writes
it from typed policy). `tools/subagent-bridge/src/fx_acp_supervisor.xsh` also
accepts `provider request rejected (401|403|429)` as a typed provider stop.
Offline launcher tests live in `dotfiles/xfx-codex-api-test.xsh` and
`dotfiles/xfx-codex-api-interactive-test.xsh`.

### Devin free and Fusion modes

`make toggle-devin-free` flips `devin-free` in [`harnesses.json`](../harnesses.json), regenerates the configuration and instructions, and stages its changes. It follows the same preservation and policy-claim checks as the bridge toggle; it does not commit, sync a home, or start a session. Free mode is the committed default. After pulling, use the normal sync workflow and start a fresh Devin session.

| Switch | Coordinator | Native delegation |
| --- | --- | --- |
| `devin-free: true` | `swe-2-1-max` | Configures the explore default and all managed `usr-*` profiles for SWE-2.1 Max. The general profile inherits the parent. Repository policy forbids paid fallback. |
| `devin-free: false` | Native `fusion` family selector | Fusion owns its lead/sidekick pairing and coordination; the free-mode subagent override is removed. Native subagents remain enabled. |

Both modes bypass `orchestrate` and `decide` routing. `subagent-bridge` is always banned for Devin, regardless of the global bridge switch. The native `subagent-bridge-guard` hook rejects bridge MCP calls and direct or wrapped bridge commands. The bridge refuses Devin at CLI and MCP entry, including help and recovery commands, using the launcher's `USR_DEVIN_NATIVE=1`, Devin's `AI_AGENT`, or the compatibility marker `DEVIN_SESSION_ID`. The launcher marker covers Devin preserving another harness's inherited `AI_AGENT`. Managed Devin writer profiles never request bridge lane registration. Devin reads shared AGENTS/skills with other harness imports disabled. Its user config and hook are dotfiles-managed links, and existing bypass permissions remain selected.

The managed launcher exports the selected `DEVIN_MODEL`. Free mode clears inherited refusal fallbacks and rejects conflicting model, fallback, config and cloud overrides before starting Devin. These local policy checks are not a provider billing control: an absolute native-launcher path, interactive model changes or custom project profiles can bypass local defaults. Keep free sessions on the pinned model; use the toggle for Fusion. There is no date-based expiry gate.

Upstream contracts were rechecked against the [current stable CLI documentation](https://docs.devin.ai/cli/changelog/stable) on December 3, 2026 (3000.16.16):

- The [command reference](https://docs.devin.ai/cli/reference/commands) maps `DEVIN_MODEL` to `--model` and documents family selection for ACP. [Fusion](https://docs.devin.ai/cli/fusion) is a family of native lead/sidekick pairings; selecting `fusion` leaves the pairing to Devin. It requires an eligible paid plan. Check account availability with `devin models list --format json` or `/fusion`; no pairing ID is fabricated here.
- [`agent.subagent_model`](https://docs.devin.ai/cli/subagents#which-model-does-a-subagent-use) applies to new sessions. If the organization disallows the configured model, Devin ignores that setting and uses the team default. Free mode therefore requires SWE-2.1 Max to be allowed. Custom agent or subagent-skill `model:` fields override the default; organization-level disabling of subagents still wins. [`pinned_models`](https://docs.devin.ai/cli/models#pinned-models) controls picker shortcuts, not an allowlist.
- The [hook reference](https://docs.devin.ai/cli/extensibility/hooks/lifecycle-hooks#using-the-matcher) documents `exec`, `write_to_process`, `mcp_call_tool`, and `mcp__<server>__<tool>` names; [blocking JSON](https://docs.devin.ai/cli/extensibility/hooks/overview#output-format) is supported. The hook is a command guard, not a complete shell parser or sandbox. The [stable changelog](https://docs.devin.ai/cli/changelog/stable) documents `AI_AGENT=devin_<version>_agent` only when another agent has not set it; `DEVIN_SESSION_ID` remains a compatibility check, not a documented guarantee.
- [`read_config_from.cloud: false`](https://docs.devin.ai/cli/reference/configuration/read-config-from#devin-cloud) disables account MCP imports and personal cloud plugins, but organization-required plugins still load. It does not disable cloud sessions; the free-mode launcher checks those separately.

Local fixtures verify this repository's behavior, not authenticated model eligibility, effective child models, or Fusion inference. The no-expiry free-mode requirement is repository policy, not a price guarantee inferred from the configuration schema.

## Model policy, privacy and attestation

Fable (`fable*` and `claude-fable*`) is prohibited, including qualified IDs; the shared typed bridge policy and `claude-api` wrapper reject it. Historical Fable price estimates remain in the wrapper for correct audit of old logs; they do not authorize launching the model. Native Claude CLI model selection cannot be globally intercepted by this repository, so use the model policy contract and verify actual sessions. The native model/effort attestation checker is `model-attest < receipt.json`; it validates supplied evidence fields but does not independently observe a provider. See [model economics](model-economics.md).

For repositories that cannot share code/prompts under Contributor training terms, track an empty `.agents/no-contributor` marker in the **primary repository** or set `USR_CONTRIBUTOR_MODE=deny` on the host. The bridge skips Contributor Pi fallbacks, the Pi SDK refuses direct Contributor workers, and the legacy FX bridge worker refuses any Contributor model. Native FX settings and profiles select the non-Contributor OpenCode Go DeepSeek 1214 route. The marker does not disable native OpenCode, native FX main sessions, or other independent harnesses; route those through non-Contributor models manually if they select one, or do not use them on sensitive work. Inspect the effective runtime model before sharing data.
