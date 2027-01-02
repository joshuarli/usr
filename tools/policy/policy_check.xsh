##! The rules a policy must meet before anything is generated from it.

use capabilities as caps
use policy_data as data

## A policy that breaks one of the rules here.
export error PolicyError = Invalid

## One Pi tier profile: its agent name, its pin and the children it may start.
export type Profile = {name: Str, tier: Str, pin: data.PiPin, allowed: List[Str]}

const BLOCKED_PROVIDERS = ["gateway", "codex", "grok", "google"]
const MAX_AUTH_ARGUMENTS = 16
const MAX_AUTH_ARGUMENT = 1024
const FX_WRITE_TOOLS = ["shell", "edit_file", "write_file"]

pure need(holds: Bool, message: Str) -> Result[Unit, Error] {
  if holds { Ok() } else { Err(PolicyError.Invalid(message)) }
}

## Rejects a value that is not a plain identifier, so no pin can carry Markdown or YAML syntax into generated text.
export pure identifier(value: Str) -> Result[Unit, Error] {
  need(regex.compile("^[a-zA-Z0-9_./#:-]+$")?.matches(value), f"Invalid policy identifier: {value}")
}

pure agent_name(value: Str) -> Result[Bool, Error] {
  Ok(regex.compile("^[a-z][a-z0-9-]*$")?.matches(value))
}

pure mentions_gateway(value: Str) -> Bool {
  "gateway" in value.lower() or "spark" in value.lower()
}

pure repeated(values: List[Str]) -> Bool {
  set.from(values).len() != values.len()
}

pure model(value: Str, pins: data.Pins) -> Result[Unit, Error] {
  identifier(value)
  need(!data.banned(value, pins.bannedModels), f"Prohibited model in active policy: {value}")
}

pure known_tier(name: Str, tiers: List[Str]) -> Result[Unit, Error] {
  need(name in tiers, f"Unknown native policy tier: {name}")
}

pure named_profiles(tiers: List[Str], models: Map[data.PiPin], names: Map[Str], children: Map[List[Str]], label: Str) -> Result[List[Profile], Error] {
  Ok(collect {
    for tier in data.role_order(models.keys()) {
      known_tier(tier, tiers)
      need(tier in names and tier in children, f"Missing {label} profile mapping: {tier}")
      yield Profile(name: names[tier], tier:, pin: models[tier], allowed: children[tier])
    }
  })
}

## Every Pi tier profile, enabled or not.
export pure profiles(pins: data.Pins) -> Result[List[Profile], Error] {
  let pi = pins.nativePi
  let own = {[tier]: tier for tier in pi.goModels.keys()}
  Ok([
    @named_profiles(pins.tiers, pi.goModels, own, pi.delegation, "OpenCode Go")?,
    @named_profiles(pins.tiers, pi.openRouterModels, pi.openRouterAgentNames, pi.openRouterDelegation, "OpenRouter")?,
    @named_profiles(pins.tiers, pi.tokenPassModels, pi.tokenPassAgentNames, pi.tokenPassDelegation, "Token Pass")?,
  ])
}

pure check_fx(pins: data.Pins) -> Result[Unit, Error] {
  let fx = pins.fx
  need(regex.compile("^https://[^ \t\r\n]+$")?.matches(fx.baseUrl) and !mentions_gateway(fx.baseUrl), f"Invalid FX connection URL: {fx.baseUrl}")
  need(fx.contextWindow >= 1, "Invalid FX context window")
  need(fx.maxOutputTokens >= 1 and fx.maxOutputTokens < fx.contextWindow, "Invalid FX max output tokens")
  let oversized = [argument for argument in fx.authCommand if argument == "" or argument.count_chars() > MAX_AUTH_ARGUMENT]
  need(fx.authCommand != [] and fx.authCommand.len() <= MAX_AUTH_ARGUMENTS and oversized == [], "Invalid FX auth command")
  need(f"{fx.interactiveEffort}" in fx.reasoningEfforts, f"Missing FX reasoning effort: {fx.interactiveEffort}")
  need(!fx.openRouter.projected and fx.openRouter.reason.trim() != "", "FX OpenRouter profiles must stay omitted with a recorded reason")
  need(!repeated(fx.profileMcpServers) and "" not in fx.profileMcpServers, "Invalid FX profile MCP server list")
  need(!pins.nativePi.goModels.is_empty(), "FX requires model pins")
  let go = pins.nativePi.goModels
  let models = [go[tier] for tier in data.role_order(go.keys())]
  let provider = models[0].providerID
  need(f"{provider}" not in BLOCKED_PROVIDERS and !mentions_gateway(f"{provider}"), f"FX provider must be a configured connection: {provider}")
  for pin in models {
    need(pin.providerID == provider, f"FX profiles share one provider connection: {pin.providerID}")
    need(!mentions_gateway(pin.id) and !data.banned(pin.id, pins.bannedModels), f"Prohibited FX model: {pin.id}")
    need(f"{pin.variant}" in fx.reasoningEfforts, f"Missing FX reasoning effort: {pin.variant}")
  }
  for name in data.role_order(fx.profiles.keys()) { need(name in pins.tiers, f"FX profile has no configured tier: {name}") }
  for tier in pins.tiers {
    need(tier in go, f"Missing FX model pin: {tier}")
    need(tier in fx.profiles, f"Missing FX profile: {tier}")
    let profile = fx.profiles[tier]
    need(profile.description.trim() != "", f"Missing FX profile description: {tier}")
    need(profile.tools != [], f"Missing FX profile tools: {tier}")
    need(!repeated(profile.tools), f"Duplicate FX profile tool: {tier}")
    for tool in profile.tools { need(tool in data.FX_TOOL_NAMES, f"Unknown FX tool: {tool}") }
    need("toolbox" in profile.tools, f"FX profile must allow toolbox for skills: {tier}")
    let writes = [tool for tool in profile.tools if tool in FX_WRITE_TOOLS]
    need(tier != "scout" or writes == [], "FX scout profile must stay read-only")
  }
  Ok()
}

pure check_xfx_connection(conn: data.XfxFileConnection, protocol: data.XfxProtocol, baseUrl: Str, keyPath: Str, label: Str) -> Result[Unit, Error] {
  identifier(conn.profileName)
  need(conn.protocol == protocol, f"Invalid XFX {label} protocol: {conn.protocol}")
  need(conn.baseUrl == baseUrl, f"Invalid XFX {label} endpoint: {conn.baseUrl}")
  need(conn.keyPath == keyPath, f"Invalid XFX {label} key path: {conn.keyPath}")
  Ok()
}

pure check_xfx_pins(tiers: Map[data.XfxPin], provider: data.XfxProvider, label: Str, runtime: Str, pins: data.Pins) -> Result[Unit, Error] {
  need(tiers.keys() == pins.xfxWorker.tiers.keys(), f"XFX {label} tiers must cover the configured XFX tiers")
  let efforts: List[data.Effort] = [.Low, .High, .Max]
  for tier in data.role_order(tiers.keys()) {
    let pin = tiers[tier]
    need(pin.provider == provider, f"XFX {label} tier provider must be {provider}")
    need(pin.model == data.CHECKPOINT, f"XFX {label} model must be the single approved checkpoint {data.CHECKPOINT}")
    need(pin.effort in efforts, f"Unsupported XFX {label} effort for {tier}: {pin.effort}")
    need(pin.runtimeVersion == runtime, f"XFX {label} runtime must match the XFX worker runtime")
    model(pin.model, pins)
  }
  Ok()
}

pure check_xfx_direct(xfx: data.XfxPins, worker: data.XfxWorkerPins, pins: data.Pins) -> Result[Unit, Error] {
  let direct = xfx.direct
  need(direct.profileName == data.XFX_DIRECT_PROFILE, f"Invalid XFX direct profile: {direct.profileName}")
  need(direct.protocol == data.XFX_DIRECT_PROTOCOL, f"Invalid XFX direct protocol: {direct.protocol}")
  need(direct.baseUrl == data.XFX_DIRECT_URL, f"Invalid XFX direct endpoint: {direct.baseUrl}")
  need(direct.keyPath == data.XFX_DIRECT_KEY_PATH, f"Invalid XFX direct key path: {direct.keyPath}")
  need(direct.models.len() == 3, "XFX direct models must declare the three admitted lanes")
  var names: List[Str] = []
  for entry in direct.models {
    model(entry.model, pins)
    need(entry.model not in names, f"Duplicate XFX direct model: {entry.model}")
    names += [entry.model]
    need(entry.efforts != [] and set.from([f"{effort}" for effort in entry.efforts]).len() == entry.efforts.len(), f"Invalid XFX direct model efforts: {entry.model}")
    for effort in entry.efforts {
      need(f"{effort}" in ["low", "medium", "high"], f"Unsupported XFX direct effort: {effort}")
      need(entry.model != data.XFX_DIRECT_EXPERT_MODEL or effort == data.XFX_DIRECT_EXPERT_EFFORT, f"XFX direct expert model effort must be {data.XFX_DIRECT_EXPERT_EFFORT}")
    }
    need(entry.model == data.XFX_DIRECT_EXPERT_MODEL or "astra" not in entry.model.lower(), f"Unapproved XFX direct Astra route: {entry.model}")
  }
  for expected in ["gpt-6-luna", data.XFX_DIRECT_MODEL, data.XFX_DIRECT_EXPERT_MODEL] {
    need(expected in names, f"Missing XFX direct model: {expected}")
  }
  need(direct.model in names and direct.effort in data.xfx_direct_efforts(direct.model), f"XFX direct default model or effort is outside the allowlist: {direct.model}/{direct.effort}")
  for tier in worker.tiers.keys() { need(tier in direct.roles, f"Missing XFX direct role: {tier}") }
  for role in direct.roles.keys() {
    need(role in data.TIERS, f"Unknown XFX direct role: {role}")
    let pin = direct.roles[role]
    need(pin.provider == .XfxDirect, f"XFX direct role provider must be openai: {role}")
    need(pin.runtimeVersion == worker.runtimeVersion, f"XFX direct role runtime must match the XFX worker runtime: {role}")
    need(pin.model in names and pin.effort in data.xfx_direct_efforts(pin.model), f"XFX direct role pin is outside the allowlist: {role}")
  }
  if "scout" in direct.roles and "mechanic" in direct.roles {
    need(direct.roles["scout"].model == "gpt-6-luna" and direct.roles["mechanic"].model == "gpt-6-luna", "XFX direct scout and mechanic roles must use gpt-6-luna")
  }
  if "worker" in direct.roles and "expert" in direct.roles {
    need(direct.roles["worker"].model == data.XFX_DIRECT_MODEL and direct.roles["expert"].model == data.XFX_DIRECT_MODEL, "XFX direct worker and expert roles must use gpt-6.2-sol")
  }
  Ok()
}

pure check_xfx(pins: data.Pins) -> Result[Unit, Error] {
  let xfx = pins.xfx
  let worker = pins.xfxWorker
  need(regex.compile("^http://127\\.0\\.0\\.1:[1-9][0-9]{0,4}/v1$")?.matches(xfx.endpoint), f"Invalid XFX endpoint: {xfx.endpoint}")
  need(xfx.profileDir == data.XFX_PROFILE_DIR, f"Invalid XFX profile directory: {xfx.profileDir}")
  need(xfx.openRouter.projected and xfx.openRouter.reason.trim().byte_len() > 0, "XFX OpenRouter route must be projected with a recorded reason")
  check_xfx_connection(xfx.connections.gateway, data.XFX_GATEWAY_PROTOCOL, data.XFX_GATEWAY_URL, data.XFX_TOKEN_PASS_KEY_PATH, "gateway")?
  check_xfx_connection(xfx.connections.openRouter, data.XFX_OPENROUTER_PROTOCOL, data.XFX_OPENROUTER_URL, data.XFX_OPENROUTER_KEY_PATH, "openrouter")?
  check_xfx_connection(xfx.connections.direct, data.XFX_DIRECT_PROTOCOL, data.XFX_DIRECT_URL, data.XFX_DIRECT_KEY_PATH, "direct")?
  let broker = xfx.connections.subscription
  identifier(broker.profileName)
  need(broker.protocol == data.XFX_SUBSCRIPTION_PROTOCOL and broker.baseUrl == data.XFX_SUBSCRIPTION_URL, f"Invalid XFX subscription connection: {broker.baseUrl}")
  let stencil = xfx.connections.stencil
  identifier(stencil.profileName)
  need(stencil.protocol == data.XFX_STENCIL_PROTOCOL and stencil.baseUrl == data.XFX_STENCIL_URL, f"Invalid XFX stencil connection: {stencil.baseUrl}")
  check_xfx_direct(xfx, worker, pins)?
  let extra = [xfx.connections.gateway.profileName, xfx.connections.openRouter.profileName, xfx.connections.direct.profileName, broker.profileName, stencil.profileName]
  for name in extra {
    need(name in xfx.profiles and name not in pins.xfxWorker.tiers, f"Missing XFX profile: {name}")
  }
  need(!repeated(extra) and "interactive" not in extra, "XFX provider profiles must be distinct")
  let allowed = [@pins.xfxWorker.tiers.keys(), "interactive", @extra]
  for name in xfx.profiles.keys() { need(name in allowed, "XFX profiles must cover configured tiers, interactive and typed routes only") }
  for tier in pins.xfxWorker.tiers.keys() { need(tier in xfx.profiles, f"Missing XFX profile: {tier}") }
  need("interactive" in xfx.profiles, "Missing XFX profile: interactive")
  for name in xfx.profiles.keys() {
    let profile = xfx.profiles[name]
    need(profile.interactive == (name == "interactive" or name == xfx.direct.profileName), f"XFX interactive flag disagrees for profile: {name}")
    need(profile.tools != [] and !repeated(profile.tools), f"Invalid XFX profile tools: {name}")
    for tool in profile.tools { need(tool in data.XFX_TOOL_NAMES, f"Unknown XFX tool: {tool}") }
    need(("toolbox" in profile.tools) == profile.interactive, f"XFX profile toolbox scope disagrees for {name}")
    need(name != "scout" or [tool for tool in profile.tools if tool in FX_WRITE_TOOLS or tool == "toolbox"] == [], "XFX scout profile must stay read-only")
    need(name != "scout" or "subagent" not in profile.tools, "XFX scout profile must stay a leaf")
    need(!data.xfx_delegates(name) or "subagent" in profile.tools, f"XFX profile must allow subagent: {name}")
    need(data.xfx_delegates(name) or "subagent" not in profile.tools, f"XFX profile must deny subagent: {name}")
    let expected: data.XfxProvider = if name == xfx.connections.gateway.profileName { .XfxGateway } else if name == xfx.connections.openRouter.profileName { .XfxOpenRouter } else if name == xfx.connections.direct.profileName { .XfxDirect } else if name == broker.profileName { .XfxSubscriptionProvider } else if name == stencil.profileName { .XfxStencilProvider } else { .XfxGo }
    need(profile.provider == expected, f"XFX profile {name} provider disagrees with its connection")
    let tier = if name in pins.xfxWorker.tiers { name } else { "worker" }
    need(tier in pins.xfxWorker.tiers, f"Missing XFX pin: {tier}")
  }
  for tier in data.role_order(pins.xfxWorker.tiers.keys()) {
    let pin = pins.xfxWorker.tiers[tier]
    model(pin.model, pins)
    need(pin.provider == .XfxGo, f"Unsupported XFX provider: {pin.provider}")
    need(f"{pin.effort}" in ["low", "medium", "high", "xhigh", "max"], f"Unsupported XFX effort: {pin.effort}")
    identifier(pin.runtimeVersion)
  }
  check_xfx_pins(pins.xfxWorker.gatewayTiers, .XfxGateway, "gateway", worker.runtimeVersion, pins)?
  check_xfx_pins(pins.xfxWorker.openRouterTiers, .XfxOpenRouter, "openrouter", worker.runtimeVersion, pins)?
  let sub = worker.subscription
  need(sub.provider == .XfxSubscriptionProvider, "XFX subscription provider must be subscription")
  model(sub.model, pins)
  let subscription_efforts: List[data.Effort] = [.Low, .Medium, .High, .XHigh]
  need(sub.effort in subscription_efforts, f"Unsupported XFX subscription effort: {sub.effort}")
  need(sub.runtimeVersion == worker.runtimeVersion, "XFX subscription runtime must match the XFX worker runtime")
  let budgets = sub.budgets
  need(budgets.maxAgentSteps >= 1 and budgets.maxAgentSteps <= 2000, "Invalid XFX subscription maxAgentSteps budget")
  need(budgets.wallMs >= 1, "Invalid XFX subscription wallMs budget")
  need(budgets.maxToolCalls >= 1, "Invalid XFX subscription maxToolCalls budget")
  need(budgets.maxOutputTokens >= 1, "Invalid XFX subscription maxOutputTokens budget")
  need(budgets.maxAttempts >= 1 and budgets.maxAttempts <= 2, "Invalid XFX subscription maxAttempts budget")
  need(budgets.maxContinuations >= 1, "Invalid XFX subscription maxContinuations budget")
  let stencil_pin = worker.stencil
  need(stencil_pin.provider == .XfxStencilProvider, "XFX stencil provider must be stencil")
  need(stencil_pin.model == data.XFX_STENCIL_MODEL and stencil_pin.effort == data.XFX_STENCIL_EFFORT, "XFX stencil pin must be the free Glimmer route at low effort")
  need(stencil_pin.runtimeVersion == worker.runtimeVersion, "XFX stencil runtime must match the XFX worker runtime")
  Ok()
}

pure bridge_model(value: Str, pins: data.Pins) -> Result[Unit, Error] {
  model(value, pins)
  need("astra" not in value.lower(), f"Unapproved Astra bridge route: {value}")
}

pure check_routes(policy: data.Policy) -> Result[Unit, Error] {
  for tier in policy.pins.tiers {
    identifier(tier)
    for route in policy.routes[tier] {
      match route {
        data.CodexRoute(pin) => { bridge_model(pin.model, policy.pins) }
        data.PiRoute(pin) => {
          if pin.providerID == .DirectApiProvider {
            model(pin.id, policy.pins)
            need(data.pi_provider_enabled(pin.providerID, policy.switches) and pin == data.direct_api_pin(tier), f"Unapproved direct API route for {tier}")
          } else { bridge_model(pin.id, policy.pins) }
        }
        data.FxRoute(pin) => {
          bridge_model(pin.model, policy.pins)
          identifier(pin.runtimeVersion)
        }
      }
    }
  }
  Ok()
}

pure check_pi(pins: data.Pins) -> Result[List[Profile], Error] {
  let pi = pins.nativePi
  let all = profiles(pins)?
  for profile in all {
    identifier(profile.name)
    model(profile.pin.id, pins)
    need(profile.tier in pi.tools, f"Missing native constraints: {profile.name}")
    for value in [@profile.allowed, @pi.tools[profile.tier]] { identifier(value) }
  }
  let names = [profile.name for profile in all]
  for profile in all {
    let unknown = [name for name in profile.allowed if name not in names]
    need(unknown == [], f"Unknown descendant in {profile.name}")
  }
  let routing = pi.openRouterRouting
  let strict = routing.zdr and routing.data_collection == "deny" and routing.require_parameters and !routing.allow_fallbacks
  let capped = routing.max_price.prompt == "0.15" and routing.max_price.completion == "0.60"
  need(strict and capped, "OpenRouter routing must stay strict ZDR with data_collection deny, require_parameters, no fallbacks and the pinned price caps")
  Ok(all)
}

pure check_antigravity(pins: data.Pins) -> Result[Unit, Error] {
  let direct = pins.antigravityDirect
  for value in [@direct.models, direct.main.model, direct.interactive.model, direct.god.model] { model(value, pins) }
  let agents = [direct.tiers[tier] for tier in data.role_order(direct.tiers.keys())]
  need(!repeated([pin.name for pin in agents]), "Duplicate Antigravity native agent name")
  for pin in agents {
    identifier(pin.name)
    model(pin.model, pins)
  }
  identifier(direct.manualCarbon)
}

pure check_opencode(pins: data.Pins) -> Result[Unit, Error] {
  let native = pins.opencode
  for tier in data.role_order(native.models.keys()) { model(native.models[tier], pins) }
  let tiers = data.role_order(native.efforts.keys())
  for tier in tiers { known_tier(tier, pins.tiers) }
  var agents = []
  for tier in data.role_order(native.failover.keys()) {
    let pin = native.failover[tier]
    known_tier(tier, pins.tiers)
    need(tier in tiers, f"OpenCode failover has no configured tier: {tier}")
    need(agent_name(pin.agent)?, f"Invalid OpenCode failover agent name: {pin.agent}")
    need(pin.agent not in tiers, f"OpenCode failover agent collides with tier agent: {pin.agent}")
    need(pin.agent not in agents, f"Duplicate OpenCode failover agent name: {pin.agent}")
    agents += [pin.agent]
    model(pin.model, pins)
  }
  Ok()
}

pure check_devin(policy: data.Policy) -> Result[Unit, Error] {
  let table = policy.pins.devinNative
  for tier in data.role_order(table.keys()) {
    let pin = table[tier]
    need(pin.name == f"usr-{tier}", f"Invalid Devin native agent name: {pin.name}")
    model(pin.model, policy.pins)
    need(pin.model == f"swe-2-1-{pin.effort}", f"Devin native {tier} does not pin the matching SWE-2.1 variant")
    need(pin.model == data.DEVIN_FREE_MODEL, f"Devin native {tier} must use SWE-2.1 Max")
  }
  let session = policy.devinSession
  let agrees = if data.on(policy.switches, .DevinFree) {
    session.mode == .Free and session.model == data.DEVIN_FREE_MODEL and session.subagentModel == data.DEVIN_FREE_MODEL
  } else {
    session.mode == .Fusion and session.model == data.DEVIN_FUSION_MODEL and session.subagentModel == null
  }
  need(agrees, "Devin session policy disagrees with devin-free")
}

pure check_copilot(pins: data.Pins) -> Result[Unit, Error] {
  let table = pins.copilotNative
  for tier in data.role_order(table.keys()) {
    let pin = table[tier]
    need(pin.name == f"usr-{tier}", f"Invalid Copilot native agent name: {pin.name}")
    model(pin.model.lower(), pins)
    need(pin.model.lower() != "auto", "Copilot native agents cannot use Auto")
  }
  Ok()
}

pure check_native(pins: data.Pins) -> Result[Unit, Error] {
  let fallback = pins.nativeFallback
  for tier in data.role_order(fallback.claudeModels.keys()) { model(fallback.claudeModels[tier], pins) }
  let covered = [@fallback.tiers, "expert", "god"]
  let missing = [tier for tier in covered if tier not in pins.claudeNative]
  need(pins.claudeNative.len() == covered.len() and missing == [], "Claude native pins must cover the fallback tiers, expert and god")
  for tier in covered { model(pins.claudeNative[tier].model, pins) }
  let mapped = fallback.codexModels.len() == fallback.tiers.len() and fallback.codexEfforts.len() == fallback.tiers.len()
  need(mapped, "Codex native fallback must map every fallback tier")
  let unpinned = [tier for tier in covered if tier not in pins.codexNative]
  need(pins.codexNative.len() == covered.len() and unpinned == [], "Codex native pins must cover the fallback tiers, expert and god")
  for tier in covered { model(pins.codexNative[tier].model, pins) }
  for tier in fallback.tiers {
    let pin = pins.codexNative[tier]
    need(pin.model == fallback.codexModels[tier] and pin.effort == fallback.codexEfforts[tier], f"Codex native and fallback pins disagree for {tier}")
  }
  Ok()
}

## Checks a policy and returns its Pi tier profiles.
export pure check_policy(policy: data.Policy) -> Result[List[Profile], Error] {
  let pins = policy.pins
  need(!repeated(pins.tiers), "Duplicate policy tier")
  need(pins.nativePi.maxSubagentDepth >= 1, "Invalid native Pi depth")
  check_routes(policy)
  let all = check_pi(pins)?
  check_antigravity(pins)
  check_opencode(pins)
  check_devin(policy)
  check_copilot(pins)
  check_native(pins)
  check_fx(pins)
  check_xfx(pins)
  Ok(all)
}

## Checks that every capability has a status on every harness and a named check behind each verified one.
export pure check_capabilities(all: List[caps.Capability]) -> Result[Unit, Error] {
  var ids = []
  let harnesses = [f"{id}" for id in data.HARNESSES]
  for capability in all {
    need(capability.id not in ids, f"Duplicate capability: {capability.id}")
    ids += [capability.id]
    identifier(capability.label)
    need(capability.detail.trim() != "", f"Missing capability detail: {capability.id}")
    for id in harnesses {
      need(id in capability.status, f"Capability {capability.id} has no status for {id}")
      let named = (capability.evidence.get(id) ?? "") != ""
      need(capability.status[id] != .Verified or named, f"Capability {capability.id} is verified on {id} without a named check")
    }
    for id in capability.evidence.keys() { need(id in harnesses, f"Capability {capability.id} names an unknown harness: {id}") }
  }
  Ok()
}
