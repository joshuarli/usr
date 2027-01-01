##! The Pi agents of each tier, and whether the profiles and settings of this host still are the approved ones.

use json_record as records
use policy_data as data

## A profile or setting differs from the approved policy, so no worker may start on it.
export error ProfileError = Refused

const FRONTMATTER = rx"^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)"
const FIELDS = ["name", "description", "model", "thinking", "tools", "maxSubagentDepth", "allowNestedSubagents", "allowedAgents", "timeoutMs"]
const PROVIDERS: List[data.PiProvider] = [.GoProvider, .OpenRouterProvider, .GatewayProvider]

pure refuse(condition: Bool, message: Str) -> Result[Unit, Error] {
  if condition { Err(ProfileError.Refused(message)) } else { Ok() }
}

pure prefix(provider: data.PiProvider) -> Str {
  match provider {
    data.GoProvider => ""
    data.OpenRouterProvider => "openrouter-"
    data.GatewayProvider => "token-pass-"
    data.DirectApiProvider => "pi-codex-api-"
  }
}

## The provider with this ID, or null.
export pure provider_of(id: Str) -> data.PiProvider? {
  for provider in [@PROVIDERS, data.DirectApiProvider] { return provider when f"{provider}" == id }
  null
}

## The provider that a Pi agent runs on.
export pure provider_of_agent(name: Str) -> data.PiProvider {
  for provider in [data.OpenRouterProvider, data.GatewayProvider, data.DirectApiProvider] {
    return provider when name.starts_with(prefix(provider))
  }
  .GoProvider
}

## The Pi agent of a tier on a provider.
export pure agent_name(provider: data.PiProvider, tier: Str) -> Str {
  prefix(provider) + tier
}

## The tier that a Pi agent has, or null when it is none of the bridge's.
export pure tier_of_agent(name: Str) -> Str? {
  let tier = name[prefix(provider_of_agent(name)).byte_len()..]
  if tier in data.TIERS { tier } else { null }
}

## The tier of a worker, or null when no tier has this pin and scope. Where tiers share a pin, it is the strongest.
export pure tier_of(provider: data.PiProvider, model: Str, effort: Str, read_only: Bool) -> Str? {
  let pins = pins_of(provider)
  let matching = [tier for tier in data.TIERS if pins[tier].id == model and f"{pins[tier].variant}" == effort and read_only == (tier == "scout")]
  if matching == [] { null } else { matching[-1] }
}

## The pinned models of a provider by tier.
export pure pins_of(provider: data.PiProvider) -> Map[data.PiPin] {
  match provider {
    data.GoProvider => data.GO_TIER_MODELS
    data.OpenRouterProvider => data.OPENROUTER_TIER_MODELS
    data.GatewayProvider => data.TOKEN_PASS_TIER_MODELS
    data.DirectApiProvider => {tier: data.direct_api_pin(tier) for tier in data.TIERS}
  }
}

## The agents that a tier's worker may start.
export pure children_of(provider: data.PiProvider, tier: Str) -> List[Str] {
  let native = data.pins().nativePi
  match provider {
    data.GoProvider => native.delegation[tier]
    data.OpenRouterProvider => native.openRouterDelegation[tier]
    data.GatewayProvider => native.tokenPassDelegation[tier]
    data.DirectApiProvider => []
  }
}

## The agents among CHILDREN whose providers are on.
export pure enabled_children(children: List[Str], switches: List[data.SwitchState]) -> List[Str] {
  [name for name in children if data.pi_provider_enabled(provider_of_agent(name), switches)]
}

pure strings(value: Any) -> List[Str]? {
  value.require(List[Str]) ?? null
}

pure exactly(value: Any, expected: List[Str], what: Str) -> Result[Unit, Error] {
  refuse(strings(value) != expected, f"Delegation policy drift in {what}: expected exact typed allowlist")
}

## Refuses an agent file whose settings are not those of the approved tier. Settings outside the delegation surface are refused too.
export pure check_agent(provider: data.PiProvider, tier: Str, markdown: Str, switches: List[data.SwitchState]) -> Result[Unit, Error] {
  let name = agent_name(provider, tier)
  let found = FRONTMATTER.captures(markdown)
  refuse(found.len() < 2, f"Missing Pi agent frontmatter: {name}")?
  let config = records.object(yaml.decode(found[1]) ?? { |failure| return Err(ProfileError.Refused(f"Invalid Pi agent YAML {name}: {failure.message}")) }) ?? {}
  let pin = pins_of(provider)[tier]
  refuse(!data.pi_provider_enabled(provider, switches), f"Pi provider {provider} is disabled in harnesses.json")?
  let approved = records.field(config, "name") == name and records.field(config, "model") == data.pi_model(pin) and records.field(config, "thinking") == f"{pin.variant}" and
                 records.field(config, "maxSubagentDepth") == data.MAX_SUBAGENT_DEPTH and records.field(config, "allowNestedSubagents") == true and
                 records.field(config, "timeoutMs") == data.PI_RUN_DEADLINE_MS
  refuse(!approved, f"Unapproved Pi tier profile for {name}")?
  exactly(records.field(config, "tools"), data.pins().nativePi.tools[tier], f"{name}.tools")?
  exactly(records.field(config, "allowedAgents"), enabled_children(children_of(provider, tier), switches), f"{name}.allowedAgents")?
  refuse(config.keys() |> any { |key| key not in FIELDS }, f"Unapproved Pi agent profile setting for {name}")
}

## The directory in which Pi keeps its settings, agents and credentials.
export proc agent_directory() -> Path {
  let home = env.get_or("HOME", "/") ?? "/"
  let set = env.get_or("PI_CODING_AGENT_DIR", "") ?? ""
  if set == "" { fp"{home}/.pi/agent" } else if set == "~" { fp"{home}" } else if set.starts_with("~/") { fp"{home}" / set[2..] } else { fp"{set}" }
}

proc settings_in(file: Path) -> Result[Map[Any], Error] {
  match records.read(file) {
    Ok(value) => Ok(records.object(value) ?? {})
    Err(failure) => Err(ProfileError.Refused(f"Pi settings cannot be read: {failure.message}"))
  }
}

pure member(value: Map[Any], name: Str) -> Map[Any] {
  records.object(records.field(value, name)) ?? {}
}

## Refuses to start on agents, model scopes or overrides of a Pi directory that differ from the approved ones. A host whose settings predate the
## OpenRouter or Token Pass agents has none of their models in scope, so its other tiers stay usable unless NEEDED names that provider.
export proc check(directory: Path, switches: List[data.SwitchState], needed: data.PiProvider) -> Result[Unit, Error] {
  refuse(needed == .DirectApiProvider, "Direct API jobs require a private Pi profile")?
  let subagents = member(settings_in(directory / "settings.json")?, "subagents")
  let scope = member(subagents, "modelScope")
  let depth = records.field(settings_in(directory / "extensions/subagent/config.json")?, "maxSubagentDepth")
  let enforced = depth == data.MAX_SUBAGENT_DEPTH and records.field(scope, "enforce") == true and records.field(scope, "strict") == true
  refuse(!enforced, "Pi subagent depth/model scope must be enforced")?
  let overrides = member(subagents, "agentOverrides")
  let scoped = member(scope, "agents")
  let allowed = strings(records.field(scope, "allow")) ?? []
  var known: List[Str] = []
  var models: List[Str] = []
  for provider in PROVIDERS {
    let names = [agent_name(provider, tier) for tier in data.TIERS]
    let synced = provider == .GoProvider or (allowed |> any { |model| model.starts_with(f"{provider}/") }) or (names |> any { |name| name in overrides or name in scoped })
    refuse(provider == needed and !synced, f"Pi agents of {provider} are not synced; run sh sync links")?
    continue when !synced or !data.pi_provider_enabled(provider, switches)
    known += names
    models += [data.pi_model(pins_of(provider)["scout"])]
    for tier in data.TIERS {
      let name = agent_name(provider, tier)
      let pin = pins_of(provider)[tier]
      check_agent(provider, tier, records.read_file(directory / "agents" / f"{name}.md")?, switches)?
      let override = member(overrides, name)
      let same = records.field(override, "model") == data.pi_model(pin) and records.field(override, "thinking") == f"{pin.variant}"
      refuse(!same, f"Unapproved Pi model override for {name}")?
      exactly(records.field(member(scoped, name), "allow"), [data.pi_model(pin)], f"{name}.modelScope.allow")?
    }
  }
  exactly(records.field(scope, "allow"), models, "global.modelScope.allow")?
  refuse([@overrides.keys(), @scoped.keys()] |> any { |name| name not in known }, "Unapproved additional Pi subagent tier override")
}

## Creates an exclusive leaf profile for one admitted direct API run. The parent must be a trusted private directory.
export proc write_direct_api(directory: Path, tier: Str, switches: List[data.SwitchState]) -> Result[Unit, Error] {
  refuse(!data.on(switches, .SubagentBridge) or !data.pi_provider_enabled(.DirectApiProvider, switches), "Direct API bridge disabled")?
  refuse(tier not in data.TIERS, "Unapproved direct API tier")?
  let pin = data.direct_api_pin(tier)
  let name = agent_name(.DirectApiProvider, tier)
  let model = data.pi_model(pin)
  let tools = [tool for tool in data.pins().nativePi.tools[tier] if tool not in ["subagent", "subagent_supervisor"]]
  let description = if tier == "scout" { "Gather evidence. Do not edit." } else { "Complete the assigned work within the authorized scope." }
  let profile = yaml.encode({
    name, description, model, thinking: f"{pin.variant}", tools, allowNestedSubagents: false,
    maxSubagentDepth: 1, timeoutMs: data.PI_RUN_DEADLINE_MS,
  })?
  let settings = json.encode({
    defaultProvider: pin.providerID, defaultModel: pin.id, defaultThinkingLevel: pin.variant, cacheWarming: "off", packages: [],
    compaction: {reserveTokens: data.DIRECT_API_COMPACTION_RESERVE},
    subagents: {
      disableBuiltins: true, defaultProvider: pin.providerID, defaultModel: pin.id, defaultThinking: pin.variant, maxThinking: pin.variant,
      defaultExtensions: [], agentExcludeDirs: ["~/.agents"], agentOverrides: {[name]: {model, thinking: pin.variant}},
      modelScope: {enforce: true, strict: true, allow: [model], agents: {[name]: {allow: [model]}}},
    },
  })?
  let config = json.encode({maxSubagentDepth: 1, enableSlashCommands: false, scheduledRuns: {enabled: false}})?
  let leaf = directory.basename()
  with root = fs.open_root(directory.parent())? { root.mkdir(fp"{leaf}".require()?, mode: 0o700) }?
  (directory / "agents").mkdir(parents: false)?
  (directory / "extensions/subagent").mkdir()?
  (directory / "settings.json").write(settings, mode: 0o600)?
  (directory / "extensions/subagent/config.json").write(config, mode: 0o600)?
  # pi-subagents reads a bare key as an empty list; it takes `[]` and `null` as agent names.
  (directory / "agents" / f"{name}.md").write(f"---\n{profile.trim()}\nallowedAgents:\n---\n\n{description} Do not delegate.\n", mode: 0o600)
}
