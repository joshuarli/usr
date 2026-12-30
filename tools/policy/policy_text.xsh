##! The prose and tables that the policy projects into instructions, skills and docs.

use capabilities as caps
use orchestration
use policy_data as data

## The harnesses that never use the bridge, in the order prose names them.
export const NATIVE_PARENTS: List[data.Switch] = [.OpenCode, .Devin, .Antigravity, .Copilot, .Muse]

## How a child's model and effort relate to its parent's.
export const CHILD_CEILING = "**Compare models first.** Never launch a stronger model. A weaker model may use higher reasoning effort. On the same model, cap reasoning effort at the parent's level. If the pinned tier exceeds these limits, use your own model and effort or do the work yourself."
## The first check a native writer makes before it edits.
export const NATIVE_LANE_GUARD = "Before your first edit, confirm the brief names your assigned worktree, base revision, writable paths and acceptance proof. If any is missing, change nothing and reply `missing native scope` and `ACCEPTANCE: not met`. Stay within that worktree and scope; the parent verifies the resulting diff and proof."
## When a parent asks for routing advice.
export const ROUTING_ADVICE = "- With already-verified, safe-to-share task evidence and meaningful tier uncertainty, use `decide route --guide` and one evidence-backed `decide route` advisory call before launch. Skip for direct work, trivial delegation, missing evidence, unsafe disclosure, high-risk work, or only one eligible tier. Clef-flash cannot override the deterministic tier, pinned model/provider, owner scope, permissions, or harness-specific restrictions; unavailable advice never blocks execution."
## What Antigravity's two models are for and where they fail.
export const ANTIGRAVITY_GUIDANCE = "- Neon: turn the goal into executable acceptance evidence; settle consequential uncertainties with source, tests or a bounded experiment. As parent, split independent work into narrow Helium briefs; own integration and independently verify the full diff and decisive checks.\n- Helium: complete the assigned scope with the fewest useful tool calls; batch independent reads and checks, avoid repeated scans or speculative refactors, and escalate unresolved uncertainty with concrete evidence. As a top-level session, own acceptance and integration if delegating; as a leaf, return the result, exact proof and remaining blocker without further delegation.\n- Neon and Helium have a March 2026 knowledge cutoff and can hallucinate. Verify current APIs, versions and model identities against primary sources or the installed binary. Retry recoverable tool failures only with a bounded, in-scope approach. On unresolved model timeouts or quota exhaustion, preserve work and report the blocker; never substitute models or route around a provider refusal.\n- `read_file` takes `StartLine` and `EndLine` as absolute line numbers, not a start and a count: `EndLine` is never below `StartLine`."

const MUSE = "**Muse Code exception:** Use native `subagent_spawn` with the named agent definitions in `~/.config/muse/agents/` (`usr-scout`, `usr-mechanic`, `usr-worker`, `usr-expert`). Their frontmatter owns the Ember model and effort pins. Do not override them or use anonymous/workflow children for tiered assignments. Check the account offers Ember and verify effective child model and effort; reject mismatches, including inherited fallback. No bridge or `decide` call. Give each writer an isolated worktree and explicit scope; independently verify the result. Children are leaves. Keep the task with the parent if the tier is unavailable or the orchestration skill's model and effort rules forbid it. Muse uses Meta's account data terms rather than OpenRouter ZDR; Contributor mode allows Meta to use prompts, code and outputs for training."

const CODEX_LANES = [
  "- **Codex headless recipe (`codex exec`):** `codex exec -C <dir> -m <model> -c model_reasoning_effort=<e> --json -o <last.md> - < brief`; resume with `codex exec resume <thread_id>`; verify the served model from `~/.codex/sessions/**/rollout-*-<thread_id>.jsonl`.",
  "- **Codex provider refusal:** A lane stopped by the provider (`turn.failed`) is blocked. Preserve its work and report the blocker; do not route around a refusal.",
  "- **Independent review:** For security-sensitive changes, require independent review within the permitted scope.",
]

pure codes(values: List[Str], separator: Str) -> Str {
  [f"`{value}`" for value in values].join(separator)
}

pure conjunction(values: List[Str]) -> Str {
  return values.join("") when values.len() < 2
  values[0..values.len() - 1].join(", ") + " and " + values[-1]
}

pure enabled(policy: data.Policy, id: data.Switch) -> Bool {
  data.on(policy.switches, id)
}

pure bridge_on(policy: data.Policy) -> Bool {
  enabled(policy, .SubagentBridge)
}

pure bridge_routed(policy: data.Policy) -> Bool {
  bridge_on(policy) and [tier for tier in policy.pins.tiers if policy.routes[tier] != []] != []
}

pure route_label(route: data.Route) -> Str {
  match route {
    data.CodexRoute(pin) => f"Codex `{pin.model}` (`{pin.effort}`)"
    data.PiRoute(pin) => f"Pi `{data.pi_model(pin)}` (`{pin.variant}`)"
    data.FxRoute(pin) => f"FX `{pin.provider}/{pin.model}` (`{pin.effort}`, runtime `{pin.runtimeVersion}`)"
    data.XfxRoute(pin) => f"XFX `{pin.provider}/{pin.model}` (`{pin.effort}`, runtime `{pin.runtimeVersion}`)"
  }
}

pure through_openrouter(route: data.Route) -> Bool {
  if let .PiRoute(pin) = route { pin.providerID == .OpenRouterProvider } else { false }
}

pure through_fx(route: data.Route) -> Bool {
  match route {
    data.FxRoute(_) => true
    else => false
  }
}

pure through_xfx(route: data.Route) -> Bool {
  match route {
    data.XfxRoute(_) => true
    else => false
  }
}

pure through_xfx_provider(route: data.Route, provider: data.XfxProvider) -> Bool {
  if let .XfxRoute(pin) = route { pin.provider == provider } else { false }
}

## How a River Pilot thread delegates, makes worktrees and reads code.
export pure river_guidance(policy: data.Policy) -> Str {
  [
    f"- Delegate only through River's `warp` tool; `orchestrate`, `decide` and `subagent-bridge` do not apply here. Omit `model` and `effort` when spawning so a child keeps this thread's model and effort; pass others only when Joshua names them. Never route to {codes(policy.pins.bannedModels, " or ")}. The spawning thread scopes, verifies, reviews and integrates.",
    "- Before editing a shared checkout, call `create_worktree` with `destination` set to the absolute path of `.work/wt/<name>` in that repository. That folder is Joshua's standing choice for every thread.",
    "- Search with `search` or `rg`, never `grep -r`. Read only the relevant ranges. Filter large command results locally to counts, failures and short excerpts. Preserve exit status.",
    "- For long tasks, update `scratchpad` at milestones with the current diff, key APIs and paths, verified results, blockers and next concrete action. After compaction, check what changed and resume there. Reopen only missing or stale details.",
    "- If investigation repeats without a new finding, try a focused test or a different approach. When checking workers, compare their diffs and test results with the last checkpoint. Redirect a stalled worker to one verifiable step or resolve its blocker.",
  ].join("\n")
}

## The table of each tier's first route and its fallbacks.
export pure routing_table(policy: data.Policy) -> Str {
  let rows = collect {
    for tier in policy.pins.tiers {
      let labels = [route_label(route) for route in policy.routes[tier]]
      let primary = if labels == [] { "**Blocked. No enabled route.**" } else { labels[0] }
      let fallback = if labels.len() < 2 { "**None. Fail closed.**" } else { labels[1..labels.len()].join("; ") }
      yield f"| {tier} | {primary} | {fallback} |"
    }
  }
  ["| Tier | Primary | Fallback (in order) |", "| --- | --- | --- |", @rows].join("\n")
}

pure native_parents(policy: data.Policy) -> List[Str] {
  [caps.harness_label(id) for id in NATIVE_PARENTS if enabled(policy, id)]
}

pure claude_expert(pins: data.Pins) -> Str {
  let pin = pins.claudeNative["expert"]
  f"`{pin.model}` at `{pin.effort}`"
}

pure expert_summary(policy: data.Policy) -> Str {
  let routes = policy.routes["expert"]
  return "The `expert` bridge tier has no enabled route and is blocked. " when routes == []
  var labels = [route_label(route) for route in routes]
  if through_openrouter(routes[-1]) { labels = [@labels[0..labels.len() - 1], f"the terminal OpenRouter route {labels[-1]}"] }
  let list = if labels.len() == 1 { labels[0] } else { labels[0..labels.len() - 1].join(", ") + ", then " + labels[-1] }
  let later = if routes.len() > 1 { "later routes are admission-only, and " } else { "" }
  f"The `expert` tier admits only {list}; {later}unavailable or exhausted capacity blocks the lane. "
}

pure god_scope(policy: data.Policy) -> Str {
  let parents = [@["Codex" for _ in [0] if enabled(policy, .Codex)], @["Claude Code" for _ in [0] if enabled(policy, .Claude)]]
  return "There is no enabled `god` subagent tier. " when parents == []
  f"The `god` tier is native to {conjunction(parents)} only and never a bridge tier. "
}

## Who delegates to whom, in one paragraph.
export pure summary(policy: data.Policy) -> Str {
  let pins = policy.pins
  let banned = f"The model families {codes(pins.bannedModels, " and ")} are prohibited, including every effort variant."
  return "The shared bridge is disabled in harnesses.json. All enabled harnesses use their native subagents directly, with their configured tier pins. If a harness has no native subagent capability, the parent does the work. No bridge probes, workers, fallback routes or scope registration are required. " + god_scope(policy) + banned when !bridge_on(policy)
  let parents = native_parents(policy)
  let scouts = policy.routes["scout"]
  var text = f"Bridge tiers: {codes(policy.pins.tiers, ", ")}. " + expert_summary(policy)
  if enabled(policy, .Devin) { text += "Devin is native-only and never supplies bridge workers. " }
  if enabled(policy, .Codex) and !enabled(policy, .CodexBridgeWorker) { text += "Codex bridge workers are disabled; native Codex is unaffected. " }
  if data.pi_provider_enabled(.DirectApiProvider, policy.switches) {
    text += "The `pi-codex-api` bridge route uses direct OpenAI API credits after every included route and before terminal OpenRouter. It limits the requests of each turn, leaves the spending limit to the OpenAI key, and permits Astra only as its pinned expert model and effort. "
  }
  if [route for route in scouts if through_openrouter(route)] != [] {
    text += "The OpenRouter terminal route admits only `deepseek/deepseek-v4.1-flash-1214` at each tier's pinned effort, after every included route, under strict ZDR and spend gates that fail closed. "
  }
  if [route for route in scouts if through_xfx(route)] != [] {
    let expert_routes = if data.pi_provider_enabled(.DirectApiProvider, policy.switches) { " and both OpenRouter routes follow the direct API route when enabled" } else if enabled(policy, .Pi) { " and keeps its Pi routes after the XFX OpenCode Go, gateway and OpenRouter routes" } else { "" }
    text += "The opt-in XFX worker runtime puts XFX OpenCode Go first on scout, mechanic, worker and expert, ahead of the existing ladder; expert has no XFX subscription route" + expert_routes + ". "
    if [route for route in scouts if through_xfx_provider(route, .XfxGateway)] != [] {
      text += "The XFX gateway and OpenRouter ZDR routes use dedicated key files and require the vercel-token-pass and openrouter switches; the opt-in xfx-subscription route uses the loopback broker and requires the xfx-subscription switch with its single pinned model, effort and local budgets. "
    }
  } else if [route for route in scouts if through_fx(route)] != [] {
    text += "The FX worker runtime puts an FX route first on scout, mechanic and worker; it fails closed when its pinned binary is unavailable or mismatched, and expert has no FX route. "
  }
  if enabled(policy, .Claude) { text += f"Claude Code expert assignments use native subagents pinned to {claude_expert(pins)}. " }
  if parents != [] { text += f"Top-level {conjunction(parents)} parents keep their native expert agents. " }
  if !bridge_routed(policy) { text += "No bridge routes are enabled. " }
  text + god_scope(policy) + banned
}

pure opencode(pins: data.Pins) -> Str {
  let efforts = pins.opencode.efforts
  let tiers = data.role_order(efforts.keys())
  let failover = pins.opencode.failover
  let agents = collect {
    for tier in data.role_order(failover.keys()) {
      let pin = failover[tier]
      yield f"`{tier}` uses `{pin.agent}` (`{pin.model}` at `{efforts[tier]}`)"
    }
  }
  let rule = if agents == [] { "" } else {
    "Scout and mechanic prefer their free pins. If a free-tier launch fails before any work with `FreeUsageLimitError` (`Free usage limit reached`), relaunch the same brief at the same tier and effort on the generated paid same-model agent instead of improvising another model or harness: "
      + agents.join("; ")
      + ". Never use a paid fallback agent proactively or switch tiers, models, or harnesses; preserve any partial work before relaunching.\n\n"
  }
  let rows = [f"| {tier}{if tier == "scout" { " (read-only: no `shell`, no `edit`)" } else { "" }} | `{pins.opencode.models[tier]}` | {efforts[tier]} |" for tier in tiers]
  "**OpenCode exception:** A top-level OpenCode session never uses `subagent-bridge`, at any tier or as a fallback. "
    + "Delegate only through its configured native agents or built-in `general`/`explore`. Tier pins are fixed, so a free top-level model does not relax them. "
    + "The configured tier agents use these pins regardless of the top-level model:\n\n"
    + ["| Tier | Model | Effort |", "| --- | --- | --- |", @rows].join("\n") + "\n\n" + rule
    + "Bridge pins, fallbacks, and nesting rules do not apply on this path."
}

pure devin(policy: data.Policy) -> Str {
  if policy.devinSession.mode == .Fusion {
    return "**Devin exception:** Fusion owns its native lead/sidekick coordination and model selection. "
      + "Use Devin's built-in native subagents when useful. Skip this skill's tier ladder, `decide` routing, named `usr-*` assignments and bridge procedures. "
      + "Never invoke `subagent-bridge`, including probes, scope registration or fallback. The parent still reviews changes and verifies the result."
  }
  let table = policy.pins.devinNative
  let rows = [f"| {tier} | `{table[tier].name}` | `{table[tier].model}` |" for tier in data.role_order(table.keys())]
  "**Devin exception:** A top-level Devin session never uses `subagent-bridge`, at any tier or as a fallback. "
    + "Use native `run_subagent` subagents with SWE-2.1 Max only. Both the main model and default subagent model are pinned, so built-in `subagent_explore` and `subagent_general` are available. "
    + "Skip the shared tier router and `decide`; the optional named profiles below also use the same model. Block unavailable capacity instead of choosing a paid model.\n\n"
    + ["| Tier | Native agent | Model |", "| --- | --- | --- |", @rows].join("\n")
    + "\n\nThe parent supplies the native lane worktree, written scope, acceptance proof and independent review. Children are leaves. "
    + "Bridge pins, fallbacks, and nesting rules do not apply on this path."
}

## What tells a Devin session to leave the orchestration skill.
export pure devin_entry(policy: data.Policy) -> Str {
  return "" when !enabled(policy, .Devin)
  let mode = if policy.devinSession.mode == .Fusion {
    "Fusion owns its native lead/sidekick coordination; use the built-in native subagents without an extra tier ladder. "
  } else {
    "Use native subagents with SWE-2.1 Max only; the coordinator, explore default and optional named profiles are pinned to that model. "
  }
  "**If this session is Devin, stop here.** " + mode
    + "Do not apply the rest of this skill, call `decide`, or invoke `subagent-bridge` for any purpose. Return to the task using Devin's native harness."
}

pure copilot(table: Map[data.AgentPin]) -> Str {
  let rows = collect {
    for tier in data.role_order(table.keys()) {
      let pin = table[tier]
      yield f"| {tier} | `{pin.name}` | `{pin.model}` | `{pin.effort}` |"
    }
  }
  "**Copilot CLI pilot:** A top-level Copilot session delegates only through the named native `task` agents below; never launch the shared bridge or use built-in agents as a fallback. Do not use Auto. The following candidate pins require authenticated model and effort attestation before delegation; block any unattested or unavailable lane.\n\n"
    + ["| Tier | Native agent | Candidate model | Effort |", "| --- | --- | --- | --- |", @rows].join("\n")
    + "\n\nThe parent supplies the native lane worktree, written scope, acceptance proof and independent review. Children are leaves. Required model policy and strict tool lists are not worktree containment or proof of effective effort. See `docs/copilot-native.md`."
}

pure antigravity(table: Map[data.AntigravityAgent]) -> Str {
  let rows = collect {
    for tier in data.role_order(table.keys()) {
      let pin = table[tier]
      yield f"| {tier} | `{pin.name}` | `{pin.model}` | `{pin.effort}` | `{pin.selector}` |"
    }
  }
  "**Antigravity CLI exception:** A top-level `agy` session delegates only through native `invoke_subagent`. Never invoke the shared bridge or use another harness as fallback. The `god` label is a direct parent-session mode, not a bridge tier. Native `usr-*` definitions live under `~/.gemini/config/agents/`.\n\n"
    + ["| Tier | Native agent | Target model | Target effort | CLI selector |", "| --- | --- | --- | --- | --- |", @rows].join("\n")
    + "\n\nThe CLI's documented agent schema accepts `model: flash/pro` selectors, not exact model IDs or effort pins. Treat these as target allocations, check actual child model and effort on first use, and block any lane resolving to Carbon or an unexpected model. Carbon may only be selected manually by the owner, outside delegation. See `docs/antigravity-native.md`."
}

pure native_fallback(policy: data.Policy) -> Str {
  return "" when !enabled(policy, .Claude)
  let pins = policy.pins
  let tiers = pins.nativeFallback.tiers.join("/")
  let mappings = [f"{tier}: `{pins.nativeFallback.claudeModels[tier]}` (`{pins.claudeNative[tier].effort}`)" for tier in pins.nativeFallback.tiers].join("; ")
  let pass = " Pass the listed model and effort explicitly on each non-fork `Agent` invocation and verify both in `/tasks`. Do not silently substitute or override the parent-effort ceiling."
  let god = f" `god` uses `{pins.claudeNative["god"].model}` with `{pins.claudeNative["god"].effort}` effort only for an explicit, evidenced reasoning escalation after expert; observe the parent model and effort ceiling. Never use god for capacity fallback."
  return f"**Claude Code native subagents:** Use tier-matched native subagents directly: {mappings}. `expert` uses `{pins.claudeNative["expert"].model}` with `{pins.claudeNative["expert"].effort}` effort.{god}{pass} Keep the same brief, worktree, scope and independent parent verification; no bridge lane registration is needed. No hook gates native subagents. If a configured model is unavailable, keep the task with the parent instead of substituting another provider." when !bridge_on(policy)
  f"**Claude Code native subagents:** `expert` assignments use native subagents pinned to `{pins.claudeNative["expert"].model}` with `{pins.claudeNative["expert"].effort}` effort; if that model is unavailable the expert lane is blocked, never substituted.{god}{pass} "
    + f"When no approved bridge backend can run because it is unavailable or exhausted, {tiers} use tier-matched native subagents with the same brief, worktree, scope, and independent verification: {mappings}. "
    + "A host or session whose environment sets `USR_DELEGATION=native`, such as a cloud environment without bridge providers, uses these native subagents directly; the runtime blocks bridge workers and provider probes while retaining local scope registration. "
    + "Preserve partial work before relaunch. Register native lanes with `scope-check --register` and record their final check with `scope-check --lane`. A hook denies a native `sonnet` subagent while a bridge route is available; it does not gate other native subagents. Return to the bridge when capacity recovers, unless `USR_DELEGATION=native` is set."
}

pure codex_native(policy: data.Policy) -> Str {
  return "" when !enabled(policy, .Codex)
  let table = policy.pins.codexNative
  let tiers = policy.pins.nativeFallback.tiers.join("/")
  let mappings = [f"{tier}: `{table[tier].model}` (`{table[tier].effort}`)" for tier in data.role_order(table.keys())].join("; ")
  let pins = f"The native model and reasoning-effort pins are: {mappings}. "
    + "Use scouts for read-only checks, mechanics for localized edits and workers for component implementation. Judge worker results by the acceptance checks, review findings and corrections needed. Escalate implementation only when a concrete reasoning gap remains after correcting the brief or environment. "
    + "Pass both on every spawn; never rely on the unspecified-child defaults in `.codex/config.toml`. If the spawn tool requires a fresh context for model and reasoning-effort overrides, use `fork_turns=\"none\"` with a self-contained brief. If a configured pin is unavailable, report that lane unavailable instead of silently substituting another model. "
    + "If a provider refuses a lane, preserve its work and report the blocker; do not route around a refusal. "
  if !bridge_on(policy) {
    return "**Codex native subagents:** Use tier-matched native subagents directly. " + pins
      + "Use the same brief, worktree, scope and independent verification, without bridge lane registration. No hook gates native subagents."
  }
  "**Codex native subagents:** "
    + f"`expert` and `god` assignments always use these native lanes. {tiers} use them only when no approved bridge backend can run because it is unavailable or exhausted, or when the session sets `USR_DELEGATION=native`. "
    + pins
    + "Use the same brief, worktree, scope registration, acceptance proof and independent verification as the bridge. Preserve partial work before relaunch. No hook gates native subagents."
}

pure native_description(policy: data.Policy, id: data.Switch) -> Str {
  return "" when !enabled(policy, id)
  match id {
    data.OpenCode => opencode(policy.pins)
    data.Devin => devin(policy)
    data.Antigravity => antigravity(policy.pins.antigravityDirect.tiers)
    data.Copilot => copilot(policy.pins.copilotNative)
    data.Muse => MUSE
    else => ""
  }
}

## How each enabled harness delegates natively.
export pure native_parents_section(policy: data.Policy) -> Str {
  let parts = [@[native_description(policy, id) for id in NATIVE_PARENTS], native_fallback(policy), codex_native(policy)]
  [part for part in parts if part != ""].join("\n\n")
}

pure native_rule(id: data.Switch) -> Str {
  match id {
    data.OpenCode => "A top-level OpenCode session delegates only through OpenCode native subagents with fixed tier pins. If a scout or mechanic free-pin launch fails before any work with a free usage limit, relaunch the same brief at the same tier and effort on the generated paid same-model fallback agent in `orchestrate`; never improvise another model or harness."
    data.Devin => "A top-level Devin session delegates only through Devin native subagents."
    data.Antigravity => "A top-level Antigravity CLI session delegates only through native `usr-*` subagents. Carbon is never a fallback; a manual Carbon session requires the owner's explicit request."
    data.Copilot => "A top-level Copilot CLI session is a native-only pilot: use the named `usr-*` agents after live model/effort attestation; block otherwise, never use Auto or the bridge."
    data.Muse => "A top-level Muse session delegates only through native named `usr-*` agents; use the configured Ember effort for each tier. Verify effective model and effort; if unavailable, stop rather than substitute or use the bridge."
    else => ""
  }
}

pure devin_delegation(policy: data.Policy) -> Str {
  let pins = policy.pins
  let mode = if policy.devinSession.mode == .Fusion {
    "Fusion owns coordination, lead/sidekick selection and delegation. Keep its built-in native workflow; do not impose the usr tier ladder or named usr agents. "
  } else {
    "Free mode permits only SWE-2.1 Max for the coordinator and every native subagent. Use the built-in native profiles or the pinned usr profiles; if the model is unavailable, stop rather than substitute another model. "
  }
  "- A top-level Devin session uses native subagents directly, without bridge probes, fallback or lane registration. " + mode
    + "Do not load `orchestrate` or call `decide` for delegation. `subagent-bridge` is always banned in Devin, even when its global switch is enabled. "
    + "Review changes and verify the result. " + f"Never route to {codes(pins.bannedModels, " or ")}."
}

pure direct_rules(parent: data.Switch) -> List[Str] {
  let how = if parent == .Claude {
    "Use the Claude Code native tier mappings in `orchestrate`."
  } else if parent == .Codex {
    "Codex native subagents use the explicit per-tier model and reasoning-effort mappings in `orchestrate`; never rely on the unspecified-child defaults."
  } else if parent in NATIVE_PARENTS {
    native_rule(parent)
  } else if parent == .Pi {
    "Use Pi's native subagent tool and enabled named tier profiles."
  } else {
    "Use available native subagent tools; if this harness has none, keep the work in the parent."
  }
  [
    "The shared bridge is disabled in harnesses.json; use this harness's native subagents directly, without bridge probes, fallback or lane registration.",
    how,
    "The parent supplies scope, worktree isolation, acceptance proof and independent review.",
  ]
}

pure bridge_rules(policy: data.Policy, lean: Bool, parent: data.Switch) -> List[Str] {
  let pins = policy.pins
  let shared = "All scout/mechanic/worker/expert coding subagents use `subagent-bridge` by default."
  if parent == .Codex {
    return [
      "Codex scout/mechanic/worker coding subagents use `subagent-bridge` by default.",
      "Codex native subagents always handle expert and god assignments; lower tiers use native subagents after bridge exhaustion or when `USR_DELEGATION=native` is set. Use the explicit per-tier model and reasoning-effort mappings in `orchestrate`; never rely on the unspecified-child defaults.",
    ]
  }
  if parent == .Claude {
    return [shared, f"Claude Code expert work uses native {claude_expert(pins)}; explicit god escalation uses the native mapping in `orchestrate` subject to its escalation and parent-effort rules. Only {pins.nativeFallback.tiers.join("/")} may use tier-matched native subagents after bridge quota/backend exhaustion or when the environment sets `USR_DELEGATION=native`, with the same scope, worktree and independent parent review."]
  }
  if lean { [shared] } else { [shared, expert_summary(policy).trim()] }
}

pure lane_rules(policy: data.Policy, lean: Bool, parent: data.Switch) -> List[Str] {
  guard enabled(policy, parent) else {
    let any = [id for id in data.HARNESSES if enabled(policy, id)] != []
    return [if any { "Delegation is blocked: this harness is disabled in harnesses.json." } else { "Delegation is blocked: no harness lane is enabled." }]
  }
  return direct_rules(parent) when !bridge_on(policy)
  return [native_rule(parent)] when parent in NATIVE_PARENTS
  return bridge_rules(policy, lean, parent) when bridge_routed(policy)
  [if parent == .Claude {
    "Bridge delegation is blocked; use only the Claude Code native lanes."
  } else if parent == .Codex {
    "Bridge delegation is blocked; Codex native subagents use the explicit tier mappings in `orchestrate`; never rely on the unspecified-child defaults."
  } else {
    "Delegation is blocked: no harness lane is enabled."
  }]
}

## The delegation rule of one harness's Working Contract.
export pure delegation(policy: data.Policy, lean: Bool, parent: data.Switch) -> Str {
  return devin_delegation(policy) when parent == .Devin and enabled(policy, parent)
  let pins = policy.pins
  let god = if parent == .Codex and enabled(policy, parent) {
    "The `god` tier is available only through Codex native subagents."
  } else if parent == .Claude and enabled(policy, parent) {
    "The `god` tier is available only through Claude Code native subagents, never the bridge."
  } else {
    "No `god` subagent tier exists in this harness."
  }
  let close = if lean {
    "With verified, safely shareable evidence and meaningful tier uncertainty, consult `decide`; unavailable advice does not block."
  } else {
    "The parent scopes, verifies, reviews and integrates."
  }
  ["- Before delegation, read `orchestrate`, not earlier.", @lane_rules(policy, lean, parent), god, f"Never route to {codes(pins.bannedModels, " or ")}.", close].join(" ")
}

## The opening rule of the orchestration skill.
export pure routing_intro(policy: data.Policy) -> Str {
  return "**Native subagents in every harness.** " + summary(policy) when !bridge_on(policy)
  let parents = native_parents(policy)
  let routing = if !bridge_routed(policy) {
    "**Bridge delegation is blocked; no route is enabled.** "
  } else if parents == [] {
    "**All scout/mechanic/worker/expert coding subagents use `subagent-bridge` by default**" + ". "
  } else {
    "**All scout/mechanic/worker/expert coding subagents use `subagent-bridge` by default**" + f", except top-level {conjunction(parents)} native parents described below. "
  }
  routing + summary(policy)
}

## Which OpenCode Go models a Pi worker may use.
export pure go_boundary(policy: data.Policy) -> Str {
  return "" when !enabled(policy, .Pi)
  if !bridge_on(policy) {
    return "**Pi native subagents:** Use the enabled named tier profiles through Pi's native subagent tool with `options: { agentScope: \"user\" }`. Their model, tool and descendant limits remain in effect. No shared bridge or MCP registration is needed."
  }
  return "" when !enabled(policy, .OpenCodeGo)
  "**Pi OpenCode Go boundary:** Pi fallbacks use pinned OpenCode Go models; Zen models are unusable from headless SDK workers (the gateway rejects non-opencode-client User-Agents with `429 FreeUsageLimitError` — see `docs/pi.md#why-zen-is-not-a-pin`). Other OpenCode Go models and custom endpoints are forbidden. The native Pi `expert` profile authorizes new expert dispatches from Pi sessions through the native subagent tool."
}

## Where expert work goes.
export pure expert_guidance(policy: data.Policy) -> Str {
  let codex = if enabled(policy, .Codex) { "Codex expert work uses its native pin; Codex also has a native `god` lane above expert. " } else { "" }
  if !bridge_on(policy) {
    return "**Expert assignments:** Use the harness's configured native expert lane when available. Keep the work with the parent if no native expert pin is configured. "
      + codex + "Reserve expert work for exceptional architectural decisions and independent adversarial review; never launch a bridge provider to supply a missing native lane."
  }
  let pins = policy.pins
  let parents = native_parents(policy)
  var text = "**Expert assignments:** " + expert_summary(policy)
  if enabled(policy, .Claude) { text += f"Claude Code parents use native {claude_expert(pins)} for expert work. " }
  text += codex
  if parents != [] { text += f"Native-only {conjunction(parents)} parents keep their configured expert agent. " }
  text += "Reserve the lane for exceptional architectural decisions and independent adversarial review. There is no bridge tier above expert. "
  let blocked = if policy.routes["expert"].len() > 1 {
    "When the first pinned lane cannot be admitted before any edit, the next enabled pinned route may start the lane instead, with the terminal OpenRouter route last when enabled; never substitute any other model for a blocked expert lane."
  } else {
    "Never substitute a weaker model for a blocked expert lane."
  }
  text + blocked
}

## Which models a coordinator gives to external command-line lanes.
export pure coordinator_lanes_summary(policy: data.Policy) -> Str {
  return "" when !enabled(policy, .Antigravity)
  let codex = if enabled(policy, .Codex) {
    " If a Codex lane is stopped by its provider, preserve its work and report the blocker; do not route around a refusal. For security-sensitive changes, require an independent reviewer within the permitted scope."
  } else { "" }
  "**Coordinator-launched headless lanes:** When a coordinator launches external CLI lanes instead of native subagents, use Antigravity CLI (`agy`) with `gemini-helium-high` for workers and `gemini-helium-xhigh` for experts; use `gemini-4-neon-medium` only for a coordinator session and `gemini-4-neon-high` only for explicit `god` mode."
    + codex
    + " This is a routing rule for coordinator-launched lanes, not a change to any harness's native subagent pins. See [references/pins.md](references/pins.md) and `docs/antigravity-native.md`."
}

## How a coordinator starts and checks external command-line lanes.
export pure coordinator_lanes_reference(policy: data.Policy) -> Str {
  return "" when !enabled(policy, .Antigravity)
  let codex = if enabled(policy, .Codex) { CODEX_LANES } else { [] }
  [
    "**Coordinator-launched headless lanes:** Owner direction (2026-12-19) for external CLI lanes launched by a coordinator; native subagent pins above remain unchanged.",
    "",
    "- **Routing:** Use `gemini-helium-high` for workers and `gemini-helium-xhigh` for experts. Reserve `gemini-4-neon-medium` for coordinator sessions and `gemini-4-neon-high` for explicit `god` mode.",
    "- **Antigravity headless recipe (`agy`):** `agy` has no `-C` flag, so `cd` into the worktree first (`AGENTS.md` in the working directory is honored): `agy -p \"<brief>\" --model gemini-helium-high --output-format stream-json --print-timeout <dur>`. Resume with `--conversation <id>` from the `init` event. Effort is encoded in the model ID (a conflicting `--effort` fails closed). Record lanes as `requested <model>` (`init` only echoes the requested model).",
    @codex,
    "",
    "Full spike evidence, observed timings, event schema and gaps are in `docs/antigravity-native.md`.",
  ].join("\n")
}

## How deep delegation may go.
export pure nesting(policy: data.Policy) -> Str {
  guard bridge_on(policy) else {
    return "**Nesting:** Follow each native harness's configured depth and child-profile limits. A child may delegate only when its brief permits it; no shared bridge launch is allowed."
  }
  let parts = collect {
    if enabled(policy, .Pi) {
      yield "On the bridge path, grant one level of Pi fanout in the brief only when the slice needs it; the bridge's guard enforces the rest."
    }
    if enabled(policy, .Codex) { yield "Codex workers are leaves." }
  }
  if parts == [] { "" } else { "**Nesting:** " + parts.join(" ") }
}

## What a parent checks in a Devin lane's work.
export pure devin_review(policy: data.Policy) -> Str {
  return "" when !enabled(policy, .Devin)
  "**Devin needs the closest review.** Its past lanes optimized for literal acceptance proof, including attempts to weaken checks to satisfy a gate. When a lane is available:\n\n"
    + "- State in the brief that no check, guard or test may be removed or weakened to satisfy a mutation, lint or test gate; a surviving mutant in protective code is killed with a test or reported under `stop_on`.\n"
    + "- Require tests that pass on every supported OS and architecture.\n"
    + "- Read every deleted line in its diff, especially validation, path and archive handling, and error paths, and run the acceptance proof yourself before integrating.\n"
    + "- Prefer doing security-sensitive work directly when independent verification is unavailable."
}

## Which models an Antigravity session may run directly.
export pure direct_models(policy: data.Policy) -> Str {
  return "" when !enabled(policy, .Antigravity)
  let a = policy.pins.antigravityDirect
  let agents = [f"{tier} `{a.tiers[tier].name}` targets `{a.tiers[tier].model}` (`{a.tiers[tier].effort}`)" for tier in data.role_order(a.tiers.keys())].join("; ")
  f"Antigravity main: `{a.main.model}` (`{a.main.effort}`) for coordination; default interactive: `{a.interactive.model}` (`{a.interactive.effort}`); direct god mode: `{a.god.model}` (`{a.god.effort}`). Native `usr-*` subagents only: {agents}. "
    + "Never use `subagent-bridge` from agy. Custom-agent `model: flash/pro` is only a tier selector, not an enforced exact model or effort pin. "
    + f"Allowed direct models: {codes(a.models, ", ")}. "
    + f"Verify `agy models` and actual child runtime models before using lanes; fail closed for Carbon or mismatched tiers. Carbon (`{a.manualCarbon}`) is manual owner-only, never an automatic fallback. Do not purchase API credits."
}

## How the skill tells a parent to check pins.
export pure pin_check(policy: data.Policy) -> Str {
  let check = if bridge_on(policy) { orchestration.pin_check() } else {
    "Use the native tier mappings in [references/pins.md](references/pins.md). Bridge model-check and worker tools are disabled."
  }
  check + "\n\n" + CHILD_CEILING
}

## How the skill tells a parent to scope native lanes.
export pure native_scope(policy: data.Policy) -> Str {
  return orchestration.native_scope() when bridge_on(policy)
  "**Native lanes are scoped by the parent.** Create the writer's worktree and branch following [Worktree lifecycle](#worktree-lifecycle). Put its assigned worktree, base revision, writable paths, acceptance proof and stop conditions in the brief. No bridge lane ID or scope-check command is required.\n\n"
    + f"Workers commit only on their assigned branch and {orchestration.LANE_PUSH_PERMISSION}. They never amend pre-existing commits, merge, rebase, or switch branches. End with exact proof commands, exit codes and decisive output, plus `ACCEPTANCE: met` or `ACCEPTANCE: not met`. The parent checks `git diff --check`, the complete diff against the base revision (including committed changes), untracked paths and the final branch before integrating. A native subagent has no bridge containment; verify its scope independently."
}

## How the skill tells a parent to use the bridge.
export pure bridge_section(policy: data.Policy) -> Str {
  return "" when !bridge_on(policy)
  orchestration.bridge_procedure() + "\n\n" + orchestration.bridge_fallback()
}

## The table of which children a Pi tier may start.
export pure pi_nesting(policy: data.Policy) -> Str {
  return "" when !data.pi_provider_enabled(.GoProvider, policy.switches)
  let pi = policy.pins.nativePi
  let rows = [f"| {tier}{if tier == "expert" { " (native Pi)" } else { "" }} | {pi.delegation[tier].join(", ")} |" for tier in data.role_order(pi.goModels.keys())]
  ["| Pi parent | Allowed nested child |", "| --- | --- |", @rows].join("\n")
}
