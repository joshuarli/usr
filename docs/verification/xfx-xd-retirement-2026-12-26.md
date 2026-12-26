# XFX + XD adoption: retirement qualification evidence (2026-12-26)

Per-item evidence table for the frozen [retirement corpus](../xfx-xd-retirement-corpus.json) and the A4 qualification runner in [tools/xfx-adoption/qualify.xsh](../../tools/xfx-adoption/qualify.xsh), for the [XFX + XD adoption and harness retirement campaign](../roadmap.md#campaign-xfx--xd-adoption-and-harness-retirement).

**Base and scope.** usr main `3d4f2563862aba7b61103bb7045fd2a17f3f9467` (2026-12-26), after merged campaign work PR #382 (A0 inventory), PR #383 (A2 D6 usr contract and offline fixture), and PR #384 (A3 X6 consumer contract and `tools/xfx-telemetry`). The A1 branches and the A3 usage-fields branch are not merged at this base and are not credited here. This table records usr evidence only: no live provider behavior, no subscription sign-in or inference, and no principal approval for any production default or runtime retirement is claimed.

**Statuses.** Consumer rows use `pass`, `fail`, `pending`, `blocked` or `owner-decision`. Gate rows use those plus `deferred` for G8. A `pass` row must carry an evidence reference and a `YYYY-MM-DD` date; gate G2 `pass` must also name a dated `live-check` record. Backticked `path:line` citations resolve against the repository and stay within file bounds. Gates G6 and G7 stay `owner-decision` until the principal records approval; the runner exits 3 for a pending principal decision and 0 only when every required item passes and all gates are satisfied.

**Current state (2026-12-26).** 104 of 105 required consumer rows are `pending`; PI-24 passes on the merged A0 inventory settlement. G1-G5 and G9 are `pending`, G6 and G7 are `owner-decision`, and G8 is `deferred`. The runner therefore prints `pending: 104 of 105 required items not pass` and exits nonzero. Merged contract, fixture and telemetry work is listed as partial evidence where it exists; nothing else here closes a corpus item.

**Check.** Run `TMPDIR="$PWD/.work/tmp" sh tools/xfx-adoption/tests/test.sh qualify` for the item lines and pending count, and `TMPDIR="$PWD/.work/tmp" sh tools/xfx-adoption/tests/test.sh qualify --status` for the status counts, group counts and gate table.

## Consumer items

| ID | Status | Evidence | Date | Notes |
| --- | --- | --- | --- | --- |
| FX-01 | pending | - | 2026-12-26 | Bridge admits FX on scout/mechanic/worker via `fx-fallback` plan and ACP; XFX worker fixtures plus one bounded live run are A2. |
| FX-02 | pending | - | 2026-12-26 | FX gateway route requires VercelTokenPass; dedicated Token Pass key is delivered via secret file; XFX must fail closed without mode-0600 key. |
| FX-03 | pending | - | 2026-12-26 | Supervisor contract covers initialize/session-new/resume, effective provider/model/effort check, permission, cancel/deadline/quota, process tree, receipts; fixture receipts show reason/termination/usage. |
| FX-04 | pending | - | 2026-12-26 | Quota failure stops the run and records resets_at; pre-edit fallback walks admitted ladder without model substitution. |
| FX-05 | pending | - | 2026-12-26 | Writer shell permission is ask and decided by shared shell rule; Git no-verify guard applies; scout gets shell deny/read-only; hook installed privately. |
| FX-06 | pending | - | 2026-12-26 | FX settings and agent profiles are generated from typed policy (DeepSeek OpenCode Go, per-tier effort, tool scopes, OpenRouter ZDR omitted); XFX generation is not present. |
| FX-07 | pending | - | 2026-12-26 | Interactive FX loads generated AGENTS projection, project instructions, skills dir, and native profiles; XFX live interactive qualification belongs to first-class install/observation. |
| FX-08 | pending | - | 2026-12-26 | FX resume token binds worktree/session/model/settings; disable path prunes owned links/registrations through sync ownership; kill -9 and disabled-switch tests are not in tree. |
| FX-09 | pending | - | 2026-12-26 | Existing FX reader reads v2 log with committed turns, blobs, extent; historical reader must stay after FX uninstall. |
| FX-10 | pending | - | 2026-12-26 | No XFX reader or session.observe/v1 consumer exists; `session-inspect` dispatch and README name the planned structured v1 reader. |
| FX-11 | pending | - | 2026-12-26 | Latest/exact matching, native reopen commands and redacted handoff exist for current harnesses; XFX locate/handoff fixtures are A1. |
| FX-12 | pending | - | 2026-12-26 | Current cleanup deletes expired `.fx/sessions` entries, does not follow symlinks, reports per-harness counts; A1 must reconcile XFX canonical state with historical FX preservation. |
| FX-13 | pending | - | 2026-12-26 | FX installs by pinned release/digest with ownership, links `.fx`, probes auth; XFX installer/pin/sync/doctor/uninstall/rollback are absent. |
| FX-14 | pending | - | 2026-12-26 | FX probe runs `fx status --json` and prints only non-missing auth text; skip absent binary is via launch helper; no FX-specific doctor section exists. |
| FX-15 | pending | - | 2026-12-26 | Bridge receipt counts inclusive/auxiliary FX tokens; usr usage reads quota/billing, and session cost is Claude-only, so XFX per-request/aborted accounting is not integrated yet. |
| FX-16 | pending | - | 2026-12-26 | FX Code Mode probe uses pinned binary, loopback provider, fixture MCP; covers toolbox discovery, composition, permissions, scout, cancellation, resume; XFX equivalent absent. |
| FX-17 | pending | - | 2026-12-26 | FX has shellrule hook and generated instructions but no agent-mail registration (gap); XFX must expose shared mail MCP, hooks and `.agents/instructions`. |
| FX-18 | pending | - | 2026-12-26 | Bridge classifies compaction/cache_warming/auxiliary `model_call` rows and adds auxiliary tokens to receipt totals; this is the workaround to retire when XFX reports inclusive natively. |
| FX-19 | pending | - | 2026-12-26 | FX history is readable today, but cleanup currently deletes expired `.fx/sessions`; migration and retention must preserve historical FX evidence. |
| FX-20 | pending | - | 2026-12-26 | FX lab/pin/fixtures and checks (`bridge-fx`, `bridge-fx-worker`, `code-mode-fx`) depend on installed FX release; port or remove and add XFX equivalents before retirement. |
| FX-21 | pending | - | 2026-12-26 | FX auth command emits `x-opencode-session` from `FX_OPENCODE_SESSION` or persisted `~/.fx/.opencode-session`; XFX must preserve stable per-session/provider affinity and override contract. |
| FX-22 | pending | - | 2026-12-26 | Documented `fx status --json`, `fx doctor`, `fx usage`; usr sync probes status, no FX doctor check; XFX read-only status/doctor equivalents are absent. |
| FX-23 | pending | - | 2026-12-26 | fx-worker on, codex-bridge-worker off, fx/opencode-go on; route order chooses fx-fallback or codex-last from switches; fallback exhaustion memory keyed per route. |
| PI-01 | pending | - | 2026-12-26 | Pi OpenCode Go worker is a `pi_host` + Node SDK host on DeepSeek pins low/high/high/max; XFX must complete same tiers, fixtures and one live run. |
| PI-02 | pending | - | 2026-12-26 | Token Pass uses Pi gateway provider with exact DeepSeek 1214 and dedicated key; gateway route requires VercelTokenPass switch. |
| PI-03 | pending | - | 2026-12-26 | Terminal OpenRouter route allows only DeepSeek 1214 with strict ZDR/no data collection/require parameters/no fallbacks/max price and key expiry/budget preflight. |
| PI-04 | pending | - | 2026-12-26 | Expert tier admits Pi OpenCode Go max, Token Pass max, OpenRouter max in order; native expert profiles stay separate. |
| PI-05 | pending | - | 2026-12-26 | Scoped Pi SDK host calls pi-subagents spawn/resume with pinned model/effort, allowedAgents, modelScope, depth 2, timeout 4h and child guard; XFX native child path absent. |
| PI-06 | pending | - | 2026-12-26 | Generated pins and routing text name Pi; claim detects PI_SESSION_ID; XFX naming and routing summaries are A1/A3 policy projections. |
| PI-07 | pending | - | 2026-12-26 | Pi interactive TUI covers skills, settings, compaction, session navigation and resume; XFX must match as a bounded live daily workflow before Pi retirement. |
| PI-08 | pending | - | 2026-12-26 | Pi hybrid Code Mode toggle and installed-runtime probe cover codemode/mail/subagents/bench; XFX Code Mode check/replay is absent. |
| PI-09 | pending | - | 2026-12-26 | Pi reader resolves `$PI_CODING_AGENT_SESSION_DIR`/`$PI_CODING_AGENT_DIR/sessions` and reads JSONL after uninstall. |
| PI-10 | pending | - | 2026-12-26 | Pi locate rules, native resume command and redacted handoff exist; keep documented and tested after Pi retirement. |
| PI-11 | pending | - | 2026-12-26 | Pi transcripts are readable for inspect/latest/handoff, but `scan` is claude/codex only and `cost` is claude only; historical Pi audit coverage needs an explicit reader path or documented limit. |
| PI-12 | pending | - | 2026-12-26 | Extensions cover agent mail, run-entry disk pressure, goal mode, Git no-verify, shell rule, provider switches; each must map to XFX config/hooks, usr-native code, or principal removal. |
| PI-13 | pending | - | 2026-12-26 | Pi direct API launchers (batch + interactive TUI) use verified Pi runtime, vault key and strict model catalog; replacement or principal retirement decision is required. |
| PI-14 | pending | - | 2026-12-26 | Pinned Pi runtime closure and Node tooling remain production requirements for Pi bridge/native paths; removal and allowlist/sync cleanup wait for A4 retirement gates. |
| PI-15 | pending | - | 2026-12-26 | Current cleanup covers `~/.pi/agent/sessions`; historical Pi store policy and principal approval boundaries belong to A1 retention design. |
| PI-16 | pending | - | 2026-12-26 | Pi install/pin/auth/extensions goals and probe are active; remove or make historical-only after Pi retirement and verify scratch-home sync/rollback. |
| PI-17 | pending | - | 2026-12-26 | Pi auth.json is seeded with a runtime command that exports the OpenCode token; FX auth command does the same; XFX must resolve credentials without duplicating secrets. |
| PI-18 | pending | - | 2026-12-26 | Pi settings template and generated `~/.pi/agent/settings.json` carry subagents, agentOverrides and modelScope; XFX settings/profiles generation must cover equivalents. |
| PI-19 | pending | - | 2026-12-26 | Pi MCP config `~/.pi/agent/mcp.json` is installed/checked by sync; bridge MCP registered for Claude/Pi, Codex config tracked; XFX MCP wiring absent. |
| PI-20 | pending | - | 2026-12-26 | OpenCode Go token is resolved at runtime by command auth and provider access; settings carry no secret; XFX must preserve runtime credential resolution. |
| PI-21 | pending | - | 2026-12-26 | Pi history stays readable; current cleanup deletes expired `.pi` sessions, so A1 must record the historical-store retention policy. |
| PI-22 | pending | - | 2026-12-26 | Pi bridge requires Node and the Pi SDK package (`@earendil-works/pi-coding-agent`); after retirement no bridge path may require either. |
| PI-23 | pending | - | 2026-12-26 | FX-first admission applies to new work while Pi keeps expert routes and lower-tier fallback; admitted sessions stay on recorded models; XFX expert routes must be opt-in. |
| PI-24 | pass | `docs/verification/xfx-xd-inventory-2026-12-26.md:229`, `docs/verification/fx-campaign-history-2026-12-16.md:11`, `docs/roadmap.md:632` | 2026-12-26 | Settled in merged A0 inventory (PR #382): USR-90 deferred by the recorded owner decision; USR-93 removed from Pi retirement blockers; no undecided addition blocks Pi retirement. |
| PI-25 | pending | `docs/verification/xfx-x6-subscription-usr-2026-12-26.md:376`, `tools/xfx-telemetry/tests/test.xsh:1` | 2026-12-26 | Telemetry unknown/known distinction is tested; policy and usage separation remains a follow-up. |
| CX-01 | pending | - | 2026-12-26 | Codex bridge worker is off by default (`codex-bridge-worker` false) but implemented as a leaf process route with Codex tier pins and signed-in account check; XFX must match or the switch is retired by principal decision. |
| CX-02 | pending | - | 2026-12-26 | Codex native CLI has tracked config/hooks/MCP, generated bridge block, instruction bootstrap and macOS generated node_repl; retained daily workflows must map to XFX or be explicitly removed. |
| CX-03 | pending | - | 2026-12-26 | Native Codex delegation pins scout/mechanic Luna, worker Terra, expert Astra medium, god Astra high; generated into orchestrate; XFX or native Claude equivalent needs pinned model/effort and fail-closed tiers. |
| CX-04 | pending | - | 2026-12-26 | Codex reader and scan support history under `$CODEX_HOME`; historical records stay after uninstall; cost is Claude-only, so Codex cost fixtures are absent. |
| CX-05 | pending | - | 2026-12-26 | `codex-api` is the Codex API-credit batch launcher with vault key, spawn guard, hook trust check and clean-tree requirement; replacement or principal retirement decision is required. |
| CX-06 | pending | - | 2026-12-26 | Codex worker writes ndjson/stderr/exit, records thread id, resumes and hands off; XFX worker state/handoff/continuation fixtures must match while old Codex records remain readable and cleanup-safe. |
| CX-07 | pending | - | 2026-12-26 | Codex pins and `CODEX_TIER_MODELS` are exported to policy/routing/usage; XFX replacement routes must be named in policy export while Codex pins remain until retirement. |
| CX-08 | pending | - | 2026-12-26 | Codex is installed/updated, auth-probed and doctor-checked in sync; after retirement no production path may install or require Codex, with scratch-home plans and revert rollback. |
| CX-09 | pending | - | 2026-12-26 | Codex MCP bridge and agent-mail entries are generated/checked in tracked config; hook trust hashes are verified by hook-fastpath; XFX MCP/hook conformance and owned-registration removal are A1. |
| CX-10 | pending | - | 2026-12-26 | Shared worker status/steer/reply/interrupt/resume/handoff commands cover Codex supervision through MCP/CLI; XFX supervision must preserve typed states and receipts. |
| CX-11 | pending | - | 2026-12-26 | Codex login status probe uses `codex login status`; bridge signed-in check strips API keys; XFX subscription auth probe must remain read-only, skip absent binaries and not expose account data. |
| CX-12 | pending | - | 2026-12-26 | Codex sessions and archived sessions are readable; cleanup currently removes expired Codex trees; retirement must preserve historical store and credentials and keep audit readable. |
| CX-13 | pending | - | 2026-12-26 | Codex hooks for instructions/disk/mail/shellrule/standards and hook trust hashes are tracked; Claude hooks are native; XFX must provide retained hook behavior or principal-approved removal. |
| CX-14 | pending | - | 2026-12-26 | No qwen4 helper exists in this tree; Codex CLI workflow support is via agent-run/codex-api/native CLI; qwen4 workflow must be verified externally and work without Codex binary. |
| CG-01 | pending | - | 2026-12-26 | No XFX X6 subscription provider, switch, pins, or generated config exist; usr policy remains authority over provider/model/effort/budgets and must admit route only opt-in. |
| CG-02 | pending | - | 2026-12-26 | Official Sign in with ChatGPT consent, entitlement discovery and bounded live check are not implemented/verified in tree; existing Codex read is legacy app-server. |
| CG-03 | pending | - | 2026-12-26 | Existing vault delivery patterns use private pipes; XFX X6 trusted credential lifecycle and keyless worker transport boundary must be added and documented, with tokens absent from env/files/transcripts/XD/telemetry. |
| CG-04 | pending | `docs/verification/xfx-x6-subscription-usr-2026-12-26.md:366`, `tools/xfx-telemetry/main.xsh:1` | 2026-12-26 | Per-session telemetry consumer landed in #384; usage/stats/audit-jstack ingestion remains a follow-up. |
| CG-05 | pending | `docs/verification/xfx-x6-subscription-usr-2026-12-26.md:367`, `tools/xfx-telemetry/main.xsh:1` | 2026-12-26 | Token-weighted and eligible-prefix metrics with epochs are tested; restart/XD-resume and cross-session audit fixtures are pending. |
| CG-06 | pending | - | 2026-12-26 | Matched Codex comparison is explicitly after full functional correctness and cache/performance work; existing benchmark evidence is Pi/FX local replay, not Codex subscription comparison. |
| CG-07 | pending | - | 2026-12-26 | Codex interactive/worker paths are agent-run (`codex exec`/`resume`) and bridge worker; XFX must match permission, budget, cancellation and truthful terminal state stopping on limits/revocation. |
| CG-08 | pending | - | 2026-12-26 | Usage reports Codex subscription quota windows and separate OpenRouter/Vercel/API reads; subscription plan-limit events distinct from API billing/quota are not yet modeled for XFX. |
| CG-09 | pending | - | 2026-12-26 | Session/worker records pin model/effort/executor but have no account/workspace identity or entitlement receipt fields; XFX X6 admission/resume receipts must pin model/effort/account and stop on unknown. |
| CG-10 | pending | - | 2026-12-26 | Existing negative control excludes API keys for Codex signed-in check; X6 negative controls for no legacy Codex token reuse, no private backend/browser automation/API-key fallback are not yet implemented. |
| CG-11 | pending | - | 2026-12-26 | No append-only prefix projection, cache epoch, or XD resume prefix audit exists; A2 durable resume plus A1 cache audit must prove unchanged prefix or record miss reason. |
| CG-12 | pending | `docs/verification/xfx-x6-subscription-usr-2026-12-26.md:374`, `tools/xfx-telemetry/README.md:1` | 2026-12-26 | Standalone report landed in #384; stats/audit-jstack ingestion remains a follow-up. |
| CG-13 | pending | - | 2026-12-26 | Claude Code stays native: settings hooks, native Code Mode env, session reader, native pins and agent-run claude lane; verify unchanged at each landing and through retirement. |
| OB-01 | pending | - | 2026-12-26 | Planned XFX emits typed versioned `session.observe/v1` from its durable store; schema doc, golden fixtures, and consumer fixtures do not exist yet. |
| OB-02 | pending | - | 2026-12-26 | Current readers synthesize normalized events per harness; v1 ordered messages/summaries/tool calls/results with role/kind/text/timestamp/tool/call_id/status/truncation is not defined. |
| OB-03 | pending | - | 2026-12-26 | FX reader records session id/workspace/parent/relation; latest resolution uses recorded workspace and root relation; v1 header contract and subagent exclusion fields are absent. |
| OB-04 | pending | `docs/verification/xfx-x6-subscription-usr-2026-12-26.md:378`, `tools/xfx-telemetry/fixtures/usage-requests.json:1` | 2026-12-26 | Consumer fixture and report landed in #384; XFX producer v1 golden records are not verified here. |
| OB-05 | pending | - | 2026-12-26 | Supervisor records permission decisions/denials; FX reader maps tool calls/results; v1 permission decision shape with allow/deny/ask resolution/stop/guard rejection is absent. |
| OB-06 | pending | - | 2026-12-26 | No skill invocation or Code Mode cell/nested-op/waits records exist in the normalized session or observation interface. |
| OB-07 | pending | - | 2026-12-26 | FX reader only exposes committed turns and excludes uncommitted trailing events; aborted/uncommitted work is counted in supervisor receipt but not in session/cost records. |
| OB-08 | pending | - | 2026-12-26 | Read-only XD task identity, waiting state, recovery attempts and uncertain effects observation are not implemented; XD canonical stores are named only in the campaign plan. |
| OB-09 | pending | - | 2026-12-26 | `session-inspect` currently dispatches legacy readers and supports scan cost only for claude/codex; direct v1 XFX/XD reader fixtures are absent. |
| OB-10 | pending | `dotfiles/base/.agents/skills/audit-jstack/references/sessions.md:23` | 2026-12-26 | Session reference documents planned XFX/XD stores and v1 fields; direct consumption fixture is pending. |
| OB-11 | pending | - | 2026-12-26 | Harness enum and readers are fixed-format; no v1 additive-version negotiation, unknown-major refusal, or field-removal fixture exists. |
| OB-12 | pending | - | 2026-12-26 | usr has no read-only WAL-safe XD store observer for task/effect/ledger state; the audit reference states never read SQLite directly and never write. |
| XD-01 | pending | - | 2026-12-26 | No opt-in XFX CLI/ACP entrypoint selects an XD driver; integrations and driver fixture are external to this tree. |
| XD-02 | pending | - | 2026-12-26 | Existing usr admission/leases/owner receipts are the mechanisms to reuse; no durable XD job selection exists in bridge code. |
| XD-03 | pending | - | 2026-12-26 | Current FX state is `$FX_HOME/sessions/v2`; planned XFX/XD XDG paths, 32-hex ids and env overrides are not implemented; historical FX path must remain distinct. |
| XD-04 | pending | - | 2026-12-26 | No XFX/XD backup/restore procedure or in-doubt effect classification exists; existing sync ownership/rollback handles installed artifacts, not durable task state. |
| XD-05 | pending | - | 2026-12-26 | Current cleanup removes expired FX/Pi/Codex trees; A1 must preserve historical selectors and refuse deleting active/unresolved durable sessions and referenced evidence. |
| XD-06 | pending | `docs/verification/xd-d6-usr-evidence-2026-12-26.md:1`, `tools/xfx-adoption-d6/README.md:1` | 2026-12-26 | Offline namespace fixture landed in #383; real Threadripper fleet pilot is not run. |
| XD-07 | pending | - | 2026-12-26 | Existing bridge shutdown/handoff/recovery covers process workers; XD kill/reboot/duplicate/stale/unknown recovery evidence is absent. |
| XD-08 | pending | - | 2026-12-26 | Current incumbent routes and defaults remain intact; D6/rollout must leave production coordinator, FX/Pi/Codex routes untouched and reversible. |
| XD-09 | pending | - | 2026-12-26 | D7 promotion proposal, independent review and principal decision are not in the tree; gates G4/G6/G7 apply. |
| XD-10 | pending | - | 2026-12-26 | usr pins one XSH release for all three targets; XFX/XD shared runtime pin and driver fixture are external/not yet verified. |
| XD-11 | pending | - | 2026-12-26 | No uncertain-effect records or operator resolve path exist; current usage routing/cost cannot account for Doubt/unknown effects. |
| XD-12 | pending | - | 2026-12-26 | Current architecture has one bridge/owner path per repo and no daemon; review must confirm new XD work adds no second coordinator, duplicated agent loop, or daemon. |
| SY-01 | pending | - | 2026-12-26 | Existing FX installer verifies target asset name/sha256 and installs managed binary; XFX pinned installer for macOS arm64/Linux arm64/x64 and rollback is absent. |
| SY-02 | pending | - | 2026-12-26 | `make generate`/`check-generated` own projections; XFX settings and native profiles have no typed policy source or generated output. |
| SY-03 | pending | - | 2026-12-26 | No `xfx` switch exists in harnesses.json or Switch enum; plan requires an `xfx` switch off by default with disabled projections dropping XFX and opt-in gated by principal. |
| SY-04 | pending | - | 2026-12-26 | Existing sync/doctor/auth/uninstall fixtures cover FX/Pi/Codex artifacts; XFX tasks and fixtures do not exist. |
| SY-05 | pending | - | 2026-12-26 | FX installer tests cover current/upgrade/refusal; scratch-home XFX install, offline repeat, rollback and uninstall evidence is not recorded. |
| SY-06 | pending | - | 2026-12-26 | FX/Codex installers and bridge Pi/Node dependencies exist; no buildlib-verified relocatable XFX closure or fixture with FX/Pi/Codex binaries denied exists. |

## Gates

| ID | Status | Evidence | Date | Notes |
| --- | --- | --- | --- | --- |
| G1 | pending | `tools/xfx-adoption/qualify.xsh:1` | 2026-12-26 | Qualification runner added in this PR; the corpus is not complete and the runner does not exit 0 yet. |
| G2 | pending | - | 2026-12-26 | No owner-approved bounded live check is recorded; a pass requires a dated live-check record. |
| G3 | pending | `tools/xfx-adoption-d6/README.md:1` | 2026-12-26 | Offline D6 fixture exists; interrupted/abandoned turn, coordinator/worker recovery and uncertain-effect evidence is not recorded. |
| G4 | pending | - | 2026-12-26 | Independent read-only review of each substantial landing and the D7 proposal is not recorded. |
| G5 | pending | - | 2026-12-26 | Reversible opt-in rollout evidence on a scratch home or selected host is not recorded. |
| G6 | owner-decision | `docs/roadmap.md:651` | 2026-12-26 | Principal production-default approval is not recorded; defaults stay unchanged. |
| G7 | owner-decision | `docs/roadmap.md:659` | 2026-12-26 | Principal retirement approval is not recorded; no runtime dependency or legacy launcher is removed. |
| G8 | deferred | `docs/roadmap.md:663` | 2026-12-26 | Performance stays deferred until functional correctness is complete; no performance gate is added. |
| G9 | pending | `docs/verification/xfx-x6-subscription-usr-2026-12-26.md:1`, `tools/xfx-telemetry/main.xsh:1` | 2026-12-26 | A3 X6 contract and telemetry consumer landed in #384; policy/usage/audit integration, negative controls and owner-consented live check remain pending. |
