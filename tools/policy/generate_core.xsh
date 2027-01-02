##! Renders every projection of the policy and writes the ones that changed.

use capabilities as caps
use contract_rules
use harness_context
use pi_models as overlay
use policy_check as check
use policy_data as data
use policy_json
use policy_text as text
use sync_json_text as json_text
use xfx_profiles

## A projection that cannot be rendered or written safely.
export error GenerateError = Failed

## One generated file: its path below the root, its new content, and its content before, or null when it is new.
export type Output = {path: Str, content: Str, previous: Str?}
## One generated block of a file and the text that belongs between its markers.
export type Block = {id: Str, body: Str}
## How a file writes its block markers.
export enum Format { Markdown, Yaml }

type Marks = {open: Str, close: Str}
type Contract = {parent: data.Switch, path: Str}
type Edit = {path: List[Str], key: Str, value: Any}
type Staged = {path: Path, target: Path}

const JSON_PATH = "tools/policy/policy.generated.json"
const FX_SETTINGS_PATH = "tools/sync/fx-settings.json"
const FX_PROFILE = "dotfiles/base/.fx/agents"
const XFX_PROFILE = data.XFX_PROFILE_DIR
const PROFILE = "dotfiles/base/.pi/agent"
const OPENCODE_PATH = "dotfiles/base/.config/opencode/opencode.json"
const PI_SETTINGS_SOURCE = "tools/policy/templates/pi-settings.json"
const PI_MODELS_SOURCE = "tools/policy/templates/pi-models.json"
const NORMAL_SOURCE = "dotfiles/base/.agents/instructions/AGENTS.md"
const LEAN_SOURCE = "dotfiles/base/.agents/instructions/lean.md"
## Shared startup text loaded before the selected Codex or Claude contract.
export const BOOTSTRAP = "dotfiles/base/.agents/instructions/bootstrap.md"
## Exclusive byte limit for the combined bootstrap and lean contract.
export const LEAN_LIMIT = 9350
const SOURCE = "tools/policy/policy_data.xsh"
const RULES_SOURCE = "tools/policy/contract_rules.xsh"
const RULES_BLOCKS = ["shared-rules", "commit-rule"]
## Contract loaded by Claude subagents.
export const CHILD_CONTRACT = "dotfiles/base/.agents/instructions/child.claude.md"
const COMMIT_HOOK = "tools/owned-git-hook/hook.xsh"
const MARKDOWN = Marks(open: "<!-- policy:", close: " -->")
const YAML = Marks(open: "# policy:", close: "")

## The projected Working Contract of each harness that has one.
export const NORMAL_CONTRACTS: List[Contract] = [
  Contract(parent: .Claude, path: NORMAL_SOURCE),
  Contract(parent: .Claude, path: "dotfiles/base/.agents/instructions/normal.claude.md"),
  Contract(parent: .Pi, path: "dotfiles/base/.pi/agent/AGENTS.md"),
  Contract(parent: .OpenCode, path: "dotfiles/base/.config/opencode/AGENTS.md"),
  Contract(parent: .Devin, path: "dotfiles/base/.config/devin/AGENTS.md"),
  Contract(parent: .Antigravity, path: "dotfiles/base/.gemini/config/AGENTS.md"),
  Contract(parent: .Copilot, path: "dotfiles/base/.copilot/copilot-instructions.md"),
  Contract(parent: .Fx, path: "dotfiles/base/.fx/AGENTS.md"),
  Contract(parent: .Grok, path: "dotfiles/base/.grok/AGENTS.md"),
  Contract(parent: .Muse, path: "dotfiles/base/.config/muse/AGENTS.md"),
  Contract(parent: .DeepSeek, path: "dotfiles/base/.dsh/AGENTS.md"),
]
## The projected lean contract of each harness that has one.
export const LEAN_CONTRACTS: List[Contract] = [
  Contract(parent: .Claude, path: LEAN_SOURCE),
  Contract(parent: .Claude, path: "dotfiles/base/.agents/instructions/lean.claude.md"),
]
## The contract every River Pilot thread reads. River has no harness switch: its app is installed by hand on macOS.
export const RIVER_CONTRACT = "dotfiles/darwin/.config/river-pilot/AGENTS.md"
const FX_ORDER = [
  "protocol", "base_url", "auth", "type", "command", "model_metadata", "context_window", "max_output_tokens",
  "supports_tool_use", "supports_vision", "reasoning_efforts", "off", "low", "medium", "high", "xhigh", "max",
  "thinking", "reasoning_effort", "hooks",
]

pure failed(message: Str) -> Error {
  GenerateError.Failed(message)
}

pure marker_words(line: Str, marks: Marks) -> Result[List[Str], Error] {
  let inner = if line.starts_with(marks.open) and line.ends_with(marks.close) {
    line[marks.open.byte_len()..line.byte_len() - marks.close.byte_len()]
  } else { "" }
  let words = inner.split(" ")
  let valid = words.len() == 2 and words[0] in ["begin", "end"] and rx"^[a-z0-9-]+$".matches(words[-1])
  if valid { Ok(words) } else { Err(failed("Malformed generated policy marker")) }
}

pure notice(id: Str, format: Format) -> Str {
  let source = if id in RULES_BLOCKS { RULES_SOURCE } else { SOURCE }
  if format == Yaml { f"# Generated from {source}; run make generate." } else { f"<!-- Generated from {source}; run make generate. -->" }
}

## Replaces the text between each block's markers. Every block must appear once, and every marker must name a block.
export pure replace_blocks(source: Str, blocks: List[Block], format: Format) -> Result[Str, Error] {
  let marks = if format == Yaml { YAML } else { MARKDOWN }
  let bodies = {[block.id]: block.body for block in blocks}
  for block in blocks {
    return Err(failed("Generated content contains a marker")) when "policy:begin" in block.body or "policy:end" in block.body
  }
  var seen = []
  var active = ""
  var lines = []
  for line in source.split("\n") {
    if marks.open in line {
      let words = marker_words(line, marks)?
      let id = words[1]
      return Err(failed(f"Unknown generated policy block: {id}")) when id not in bodies
      if words[0] == "begin" {
        return Err(failed(f"Duplicate or nested generated policy block: {id}")) when active != "" or id in seen
        active = id
        seen += [id]
        lines += [line]
        let body = bodies[id].trim()
        if body != "" { lines += [notice(id, format), body] }
      } else {
        return Err(failed(f"Unmatched generated policy block: {id}")) when active != id
        active = ""
        lines += [line]
      }
    } else if active == "" {
      lines += [line]
    }
  }
  return Err(failed("Missing generated policy block marker")) when active != "" or seen.len() != blocks.len()
  Ok(lines.join("\n"))
}

proc absent(failure: Error) -> Bool {
  failure is NotFound
}

proc destination(root: Path, path: Str) -> Result[Path, Error] {
  let base = root.resolve()?
  let full = fp"{base}/{path}".normalize()
  var ancestor = full.dirname()
  while true {
    match ancestor.resolve() {
      Ok(parent) => {
        let inside = parent == base or f"{parent}".starts_with(f"{base}/")
        return Err(failed(f"Generated destination escapes repository: {path}")) when !inside
        break
      }
      Err(failure) => {
        return Err(failure) when !absent(failure) or ancestor == ancestor.dirname()
        ancestor = ancestor.dirname()
      }
    }
  }
  match fs.stat(full, follow_symlinks: false) {
    Ok(info) => { return Err(failed(f"Generated destination is a symlink: {path}")) when info.kind == "symlink" }
    Err(failure) => { return Err(failure) when !absent(failure) }
  }
  Ok(full)
}

proc read(root: Path, path: Str) -> Result[Str, Error] {
  destination(root, path)?.read_text()
}

proc read_if_present(root: Path, path: Str) -> Result[Str?, Error] {
  match read(root, path) {
    Ok(content) => Ok(content)
    Err(failure) => if absent(failure) { Ok(null) } else { Err(failure) }
  }
}

proc document(root: Path, path: Str, blocks: List[Block], format: Format) -> Result[Output, Error] {
  let previous = read(root, path)?
  Ok(Output(path:, content: replace_blocks(previous, blocks, format)?, previous:))
}

proc native_agent(root: Path, path: Str, tier: Str, fields: List[Str]) -> Result[Output, Error] {
  let previous = read(root, path)?
  let frontmatter = replace_blocks(previous, [Block(id: "native-agent", body: fields.join("\n"))], Yaml)?
  let content = if tier == "scout" { frontmatter } else {
    replace_blocks(frontmatter, [Block(id: "lane-guard", body: text.NATIVE_LANE_GUARD)], Markdown)?
  }
  Ok(Output(path:, content:, previous:))
}

pure object_at(found: List[json_text.Token], path: List[Str]) -> Result[Int, Error] {
  var at = 0
  for name in path {
    return Err(failed(f"Expected object: {path.join(".")}")) when found[at].kind != "{"
    guard let next = json_text.lookup(found, at, name) else { return Err(failed(f"Expected object: {path.join(".")}")) }
    at = next
  }
  return Err(failed(f"Expected object: {path.join(".")}")) when found[at].kind != "{"
  Ok(at)
}

proc put(found: List[json_text.Token], change: Edit) -> Result[List[json_text.Token], Error] {
  Ok(json_text.set_member(found, object_at(found, change.path)?, change.key, json_text.tokens(json.encode(change.value)?)?))
}

pure drop(found: List[json_text.Token], path: List[Str], key: Str) -> Result[List[json_text.Token], Error] {
  Ok(json_text.remove_member(found, object_at(found, path)?, key))
}

proc ensure_object(found: List[json_text.Token], path: List[Str], key: Str) -> Result[List[json_text.Token], Error] {
  if json_text.lookup(found, object_at(found, path)?, key) == null { put(found, Edit(path:, key:, value: {})) } else { Ok(found) }
}

proc devin_settings(source: Str, session: data.DevinSession) -> Result[Str, Error] {
  let pinned = if session.mode == .Free { [session.model] } else { [] }
  var found = put(json_text.tokens(source)?, Edit(path: ["agent"], key: "model", value: session.model))?
  found = put(found, Edit(path: ["agent"], key: "pinned_models", value: pinned))?
  found = if let child = session.subagentModel {
    put(found, Edit(path: ["agent"], key: "subagent_model", value: child))?
  } else { drop(found, ["agent"], "subagent_model")? }
  Ok(json_text.render(put(found, Edit(path: [], key: "subagents_enabled", value: true))?, false)? + "\n")
}

proc pi_settings(template: Str, policy: data.Policy, all: List[check.Profile], active: List[Str]) -> Result[Str, Error] {
  let overrides = ["subagents", "agentOverrides"]
  let scope = ["subagents", "modelScope"]
  let agents = [@scope, "agents"]
  let providers: List[data.PiProvider] = [.GoProvider, .OpenRouterProvider, .GatewayProvider]
  let prefixes = [f"{provider}/" for provider in providers if data.pi_provider_enabled(provider, policy.switches)]
  let allowed = [pin for pin in policy.pins.nativePi.modelAllowlist if [prefix for prefix in prefixes if pin.starts_with(prefix)] != []]
  var found = json_text.tokens(template)?
  for change in [
    Edit(path: scope, key: "enforce", value: true),
    Edit(path: scope, key: "strict", value: true),
    Edit(path: scope, key: "allow", value: allowed),
  ] { found = put(found, change)? }
  for profile in all {
    if profile.name not in active {
      found = drop(drop(found, overrides, profile.name)?, agents, profile.name)?
      continue
    }
    let pin = data.pi_model(profile.pin)
    let override = [@overrides, profile.name]
    found = ensure_object(ensure_object(found, overrides, profile.name)?, agents, profile.name)?
    found = put(found, Edit(path: override, key: "model", value: pin))?
    found = put(found, Edit(path: override, key: "thinking", value: profile.pin.variant))?
    found = put(found, Edit(path: [@agents, profile.name], key: "allow", value: [pin]))?
  }
  Ok(json_text.render(found, false)? + "\n")
}

proc opencode_settings(source: Str, pins: data.OpenCodePins) -> Result[Str, Error] {
  var found = json_text.tokens(source)?
  for tier in data.role_order(pins.efforts.keys()) {
    found = put(found, Edit(path: ["agents", tier], key: "model", value: f"{pins.models[tier]}#{pins.efforts[tier]}"))?
  }
  for tier in data.role_order(pins.failover.keys()) {
    let fallback = pins.failover[tier]
    let from = object_at(found, ["agents", tier])?
    let inherited = found[from..json_text.value_end(found, from)]
    found = json_text.set_member(found, object_at(found, ["agents"])?, fallback.agent, inherited)
    let agent = ["agents", fallback.agent]
    found = put(found, Edit(path: agent, key: "description", value: f"Paid fallback for the {tier} tier after the free model's usage limit; same brief, tier and effort"))?
    found = put(found, Edit(path: agent, key: "model", value: f"{fallback.model}#{pins.efforts[tier]}"))?
  }
  Ok(json_text.render(found, false)? + "\n")
}

pure fx_settings(pins: data.Pins) -> Result[Str, Error] {
  let fx = pins.fx
  let go = pins.nativePi.goModels
  let main = go["worker"]
  let used = [f"{fx.interactiveEffort}", @[f"{go[tier].variant}" for tier in go.keys()]]
  let connection = policy_json.fx_connection(fx, [go[tier].id for tier in go.keys()], used)?
  let provider = f"{main.providerID}"
  let models = [go[tier].id for tier in data.role_order(go.keys())] |> unique-by .
  let order = [provider, @FX_ORDER, @models]
  policy_json.object([
    policy_json.member("provider", main.providerID, order)?,
    policy_json.member("providers", {[provider]: connection}, order)?,
    policy_json.member("models", {[provider]: main.id}, order)?,
    policy_json.member("effort", fx.interactiveEffort, order)?,
    policy_json.member("permission_mode", "auto", order)?,
    policy_json.member("auto_upgrade", false, order)?,
    policy_json.member("session_titles", false, order)?,
    policy_json.member("context", true, order)?,
    policy_json.member("experimental", {hooks: true}, order)?,
  ])
}

pure fx_profile(pins: data.Pins, tier: Str) -> Result[Str, Error] {
  let pin = pins.nativePi.goModels[tier]
  let profile = pins.fx.profiles[tier]
  policy_json.object([
    policy_json.member("description", profile.description, [])?,
    policy_json.member("model", pin.id, [])?,
    policy_json.member("effort", pin.variant, [])?,
    policy_json.member("tools", profile.tools, [])?,
    policy_json.member("mcp_servers", pins.fx.profileMcpServers, [])?,
  ])
}

pure profile_frontmatter(policy: data.Policy, profile: check.Profile, active: List[Str]) -> Str {
  let pi = policy.pins.nativePi
  let children = [name for name in profile.allowed if name in active]
  [
    f"model: {data.pi_model(profile.pin)}", f"thinking: {profile.pin.variant}", "tools:", @[f"  - {tool}" for tool in pi.tools[profile.tier]],
    "allowNestedSubagents: true", f"maxSubagentDepth: {pi.maxSubagentDepth}", f"timeoutMs: {data.PI_RUN_DEADLINE_MS}",
    if children == [] { "allowedAgents: []" } else { "allowedAgents:" }, @[f"  - {name}" for name in children],
  ].join("\n")
}

proc skill_outputs(root: Path, policy: data.Policy) -> Result[List[Output], Error] {
  let codex_mcp = if data.on(policy.switches, .SubagentBridge) and data.on(policy.switches, .Codex) {
    "[mcp_servers.subagent-bridge]\ncommand = \"subagent-bridge\"\nargs = [\"mcp\"]"
  } else { "" }
  let every_capability = caps.capabilities()
  let summary = text.summary(policy)
  Ok([
    document(root, "dotfiles/base/.agents/skills/orchestrate/SKILL.md", [
      Block(id: "devin-entry", body: text.devin_entry(policy)),
      Block(id: "routing-intro", body: text.routing_intro(policy)),
      Block(id: "go-boundary", body: text.go_boundary(policy)),
      Block(id: "expert-guidance", body: text.expert_guidance(policy)),
      Block(id: "coordinator-lanes", body: text.coordinator_lanes_summary(policy)),
      Block(id: "devin-review", body: text.devin_review(policy)),
      Block(id: "nesting", body: text.nesting(policy)),
      Block(id: "pin-check", body: text.pin_check(policy)),
      Block(id: "native-scope", body: text.native_scope(policy)),
      Block(id: "bridge", body: text.bridge_section(policy)),
      Block(id: "xfx-dispatch", body: text.xfx_dispatch(policy)),
    ], Markdown)?,
    document(root, "dotfiles/base/.agents/skills/orchestrate/references/pins.md", [
      Block(id: "native-parents", body: text.native_parents_section(policy)),
      Block(id: "xfx-native", body: text.xfx_native_section(policy)),
      Block(id: "coordinator-lanes", body: text.coordinator_lanes_reference(policy)),
    ], Markdown)?,
    document(root, "dotfiles/base/.codex/config.toml", [Block(id: "bridge-mcp", body: codex_mcp)], Yaml)?,
    document(root, "tools/subagent-bridge/README.md", [
      Block(id: "routing-summary", body: summary + "\n\n" + text.routing_table(policy)),
      Block(id: "pi-nesting", body: text.pi_nesting(policy)),
    ], Markdown)?,
    document(root, "dotfiles/base/.agents/skills/resume-session/SKILL.md", [
      Block(id: "resume-commands", body: harness_context.resume_commands(policy.switches)),
    ], Markdown)?,
    document(root, "dotfiles/base/.agents/skills/resume-session/references/locate.md", [
      Block(id: "resume-locations", body: harness_context.resume_locations()),
      Block(id: "resume-details", body: harness_context.resume_details()),
    ], Markdown)?,
    document(root, "docs/pi.md", [Block(id: "routing-summary", body: summary)], Markdown)?,
    document(root, "docs/agent-setup.md", [
      Block(id: "routing-summary", body: summary),
      Block(id: "capability-definitions", body: caps.capability_definitions(every_capability)),
      Block(id: "capability-matrix", body: caps.capability_table(every_capability, policy.switches)),
      Block(id: "capability-evidence", body: caps.capability_evidence_table(every_capability)),
    ], Markdown)?,
  ])
}

proc contract_outputs(root: Path, policy: data.Policy) -> Result[List[Output], Error] {
  let shared = Block(id: "shared-rules", body: contract_rules.shared_rules())
  let direct = text.direct_models(policy)
  let normal = read(root, NORMAL_SOURCE)?
  let lean = read(root, LEAN_SOURCE)?
  let bootstrap_bytes = read(root, BOOTSTRAP)?.byte_len()
  let antigravity = collect {
    yield text.delegation(policy, false, .Antigravity)
    yield text.ROUTING_ADVICE
    yield text.ANTIGRAVITY_GUIDANCE when data.on(policy.switches, .Antigravity)
    yield "- " + direct when direct != ""
  }
  Ok(collect {
    yield document(root, CHILD_CONTRACT, [Block(id: "commit-rule", body: contract_rules.child_commit_rule())], Markdown)?
    yield document(root, COMMIT_HOOK, [Block(id: "commit-rule", body: contract_rules.hook_constants())], Yaml)?
    for contract in NORMAL_CONTRACTS {
      let content = if contract.parent == .Antigravity {
        replace_blocks(lean, [Block(id: "delegation", body: antigravity.join("\n")), shared], Markdown)?
      } else {
        let advice = if contract.parent == .Devin { "" } else { text.ROUTING_ADVICE }
        let parent: data.Switch = if contract.parent == .Fx and !data.on(policy.switches, .Fx) and data.on(policy.switches, .Xfx) { .Xfx } else { contract.parent }
        replace_blocks(normal, [Block(id: "delegation", body: text.delegation(policy, false, parent)), Block(id: "routing-advice", body: advice), shared], Markdown)?
      }
      yield Output(path: contract.path, content:, previous: read(root, contract.path)?)
    }
    let river = [Block(id: "delegation", body: text.river_guidance(policy)), shared]
    yield Output(path: RIVER_CONTRACT, content: replace_blocks(lean, river, Markdown)?, previous: read_if_present(root, RIVER_CONTRACT)?)
    for contract in LEAN_CONTRACTS {
      let blocks = [Block(id: "delegation", body: text.delegation(policy, true, contract.parent)), shared]
      let content = replace_blocks(lean, blocks, Markdown)?
      let size = bootstrap_bytes + content.byte_len()
      return Err(failed(f"{contract.path}: {size} bytes including bootstrap must be below {LEAN_LIMIT}")) when size >= LEAN_LIMIT
      yield Output(path: contract.path, content:, previous: read(root, contract.path)?)
    }
  })
}

proc agent_outputs(root: Path, policy: data.Policy, all: List[check.Profile], active: List[Str]) -> Result[List[Output], Error] {
  let pins = policy.pins
  Ok(collect {
    for tier in data.role_order(pins.antigravityDirect.tiers.keys()) {
      let pin = pins.antigravityDirect.tiers[tier]
      yield native_agent(root, f"dotfiles/base/.gemini/config/agents/{pin.name}.md", tier, [f"model: {pin.selector}", "subagent: true", "mainAgent: false"])?
    }
    for tier in data.role_order(pins.copilotNative.keys()) {
      let pin = pins.copilotNative[tier]
      yield native_agent(root, f"dotfiles/base/.copilot/agents/{pin.name}.agent.md", tier, [f"model: {pin.model}", f"reasoning-effort: {pin.effort}", "model-policy: required"])?
    }
    for tier in data.role_order(pins.devinNative.keys()) {
      let pin = pins.devinNative[tier]
      yield native_agent(root, f"dotfiles/base/.config/devin/agents/{pin.name}.md", tier, [f"model: {pin.model}"])?
    }
    for profile in all {
      yield document(root, f"{PROFILE}/agents/{profile.name}.md", [Block(id: "native-profile", body: profile_frontmatter(policy, profile, active))], Yaml)?
    }
  })
}

proc rewritten(root: Path, path: Str, content: Str) -> Result[Output, Error] {
  Ok(Output(path:, content:, previous: read_if_present(root, path)?))
}

proc settings_outputs(root: Path, policy: data.Policy, all: List[check.Profile], active: List[Str]) -> Result[List[Output], Error] {
  let pins = policy.pins
  let depth = Edit(path: [], key: "maxSubagentDepth", value: pins.nativePi.maxSubagentDepth)
  let devin = read(root, "dotfiles/base/.config/devin/config.json")?
  let subagent = read(root, f"{PROFILE}/extensions/subagent/config.json")?
  let opencode = read(root, OPENCODE_PATH)?
  let pi_template = read(root, PI_SETTINGS_SOURCE)?
  let models_template = read(root, PI_MODELS_SOURCE)?
  Ok([
    Output(path: PI_SETTINGS_SOURCE, content: pi_template, previous: pi_template),
    Output(path: PI_MODELS_SOURCE, content: models_template, previous: models_template),
    Output(path: "dotfiles/base/.config/devin/config.json", content: devin_settings(devin, policy.devinSession)?, previous: devin),
    Output(path: f"{PROFILE}/settings.json", content: pi_settings(pi_template, policy, all, active)?, previous: read(root, f"{PROFILE}/settings.json")?),
    rewritten(root, f"{PROFILE}/models.json", overlay.pi_models(models_template, pins)?)?,
    Output(path: f"{PROFILE}/extensions/subagent/config.json", content: json_text.render(put(json_text.tokens(subagent)?, depth)?, false)? + "\n", previous: subagent),
    Output(path: OPENCODE_PATH, content: opencode_settings(opencode, pins.opencode)?, previous: opencode),
    rewritten(root, FX_SETTINGS_PATH, fx_settings(pins)?)?,
    @[rewritten(root, f"{FX_PROFILE}/{tier}/profile.json", fx_profile(pins, tier)?)? for tier in pins.tiers],
    @[rewritten(root, f"{XFX_PROFILE}/{name}/settings.json", xfx_profiles.settings(pins, name)?)? for name in pins.xfx.profiles.keys()],
    rewritten(root, JSON_PATH, policy_json.policy_json(policy, caps.capabilities())?)?,
  ])
}

pure names_at(snapshot: Any, path: List[Str], label: Str) -> Result[Map[Any], Error] {
  var value = snapshot
  for name in path {
    value = if value is Map[Any] { value.get(name) ?? null } else { null }
  }
  if value is Map[Any] { Ok(value) } else { Err(failed(f"Expected object: {label}")) }
}

pure member_names(names: List[Str]) -> Result[List[Str], Error] {
  for name in names {
    return Err(failed("Invalid previous policy profile membership")) when !rx"^[a-z][a-z0-9-]*$".matches(name)
  }
  Ok(names)
}

pure previous_xfx_profiles(snapshot: Any) -> Result[List[Str], Error] {
  let value = json.get(snapshot, ["xfx", "profiles"], null)
  if value == null { return Ok([]) }
  guard let table = value.require(Map[Any]) else { return Err(failed("Expected object: previous XFX profiles")) }
  member_names(table.keys())
}

# The previous snapshot is the only record of what the generator used to own, so a renamed or removed profile is
# refused until its file and settings are gone rather than left behind as a live agent.
proc refuse_retired(root: Path, pins: data.Pins, all: List[check.Profile]) -> Result[Unit, Error] {
  guard let snapshot = read_if_present(root, JSON_PATH)? else { return Ok() }
  let previous = json.decode(snapshot)?.require(Map[Any])?
  return Err(failed("Unsupported previous policy snapshot schema")) when json.get(previous, ["schema_version"], 0) != 1
  let agents = [@names_at(previous, ["nativePi", "openRouterAgentNames"], "previous openRouterAgentNames")?.values(), @names_at(previous, ["nativePi", "tokenPassAgentNames"], "previous tokenPassAgentNames")?.values()]
  let profiles = member_names([@names_at(previous, ["nativePi", "goModels"], "previous goModels")?.keys(), @[name.require(Str)? for name in agents]])?
  let tiers = member_names(names_at(previous, ["opencode", "efforts"], "previous OpenCode efforts")?.keys())?
  let failover = member_names([json.get(pin, ["agent"], "").require(Str)? for pin in names_at(previous, ["opencode", "failover"], "previous OpenCode failover")?.values()])?
  let fx = member_names(names_at(previous, ["fx", "profiles"], "previous FX profiles")?.keys())?
  let xfx = previous_xfx_profiles(previous)?

  let current = [profile.name for profile in all]
  let settings = json.decode(read(root, f"{PROFILE}/settings.json")?)?
  let overrides = names_at(settings, ["subagents", "agentOverrides"], "Pi overrides")?
  let scopes = names_at(settings, ["subagents", "modelScope", "agents"], "Pi modelScope agents")?
  for name in profiles {
    continue when name in current
    let path = f"{PROFILE}/agents/{name}.md"
    if name in overrides or name in scopes or read_if_present(root, path)? != null {
      return Err(failed(f"Retired native profile {name}: explicitly remove {path} and its Pi agentOverrides/modelScope entries, then regenerate"))
    }
  }
  let managed = names_at(json.decode(read(root, OPENCODE_PATH)?)?, ["agents"], "OpenCode agents")?
  for name in tiers {
    return Err(failed(f"Retired OpenCode tier {name}: explicitly remove its managed agents entry, then regenerate")) when name not in pins.opencode.efforts and name in managed
  }
  let fallbacks = [pin.agent for pin in pins.opencode.failover.values()]
  for name in failover {
    return Err(failed(f"Retired OpenCode failover agent {name}: explicitly remove its managed agents entry, then regenerate")) when name not in fallbacks and name in managed
  }
  for name in fx {
    let path = f"{FX_PROFILE}/{name}/profile.json"
    if name not in pins.tiers and read_if_present(root, path)? != null {
      return Err(failed(f"Retired FX native profile {name}: explicitly remove {path}, then regenerate"))
    }
  }
  for name in xfx {
    let path = f"{XFX_PROFILE}/{name}/settings.json"
    if name not in pins.xfx.profiles.keys() and read_if_present(root, path)? != null {
      return Err(failed(f"Retired XFX native profile {name}: explicitly remove {path}, then regenerate"))
    }
  }
  Ok()
}

## Renders every projection of a policy below a checkout, sorted by path. Nothing is written.
export proc render_outputs(root: Path, policy: data.Policy) -> Result[List[Output], Error] {
  let all = check.check_policy(policy)?
  check.check_capabilities(caps.capabilities())
  refuse_retired(root, policy.pins, all)
  let active = [profile.name for profile in all if data.pi_provider_enabled(profile.pin.providerID, policy.switches)]
  let outputs = [
    @skill_outputs(root, policy)?, @contract_outputs(root, policy)?, @agent_outputs(root, policy, all, active)?,
    @settings_outputs(root, policy, all, active)?,
  ]
  var paths = []
  for output in outputs {
    return Err(failed(f"Duplicate generated destination: {output.path}")) when output.path in paths
    paths += [output.path]
  }
  Ok(outputs |> sort-by .path)
}

## The outputs whose content differs from what is on disk.
export pure changed(outputs: List[Output]) -> List[Output] {
  [output for output in outputs if output.content != output.previous]
}

proc stage(root: Path, output: Output) -> Result[Staged, Error] {
  let lexical = fp"{root}/{output.path}".normalize()
  return Err(failed(f"Generated destination escapes repository: {output.path}")) when !f"{lexical}".starts_with(f"{root.normalize()}/")
  lexical.dirname().mkdir(parents: true)?
  let target = destination(root, output.path)?
  let path = fp"{target}.policy-tmp"
  path.write_new(output.content)?
  Ok(Staged(path:, target:))
}

## Writes the changed outputs and returns their paths. A file that changed since it was rendered stops every write.
export proc write_outputs(root: Path, outputs: List[Output]) -> Result[List[Str], Error] {
  for output in outputs {
    return Err(failed(f"Generated input changed while rendering: {output.path}")) when read_if_present(root, output.path)? != output.previous
  }
  let pending = changed(outputs)
  var staged = []
  defer { for file in staged { let _ = file.path.unlink() } }
  for output in pending { staged += [stage(root, output)?] }
  for file in staged { file.path.rename(to: file.target, overwrite: true)? }
  Ok([output.path for output in pending])
}
