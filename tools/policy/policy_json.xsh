##! Prints the policy as JSON and as the data module the TypeScript bridge imports, both in reading order.

use capabilities as caps
use orchestration
use policy_data as data

## A field that no key order names, so it has no agreed place in the output.
export error KeyOrderError = Unordered

## One member of an object, in the order the object prints it.
export type Member = {name: Str, value: Any, order: List[Str]}

# json.encode sorts keys; every reader and diff of these files expects the order below.
const KEY_ORDER = [
  "claude", "codex", "pi", "name", "mode", "binarySha256", "shell", "darwin-arm64", "linux-arm64", "linux-x64",
  "projected", "reason", "description", "type", "thinking", "reasoning_effort", "protocol", "baseUrl",
  "contextWindow", "maxOutputTokens", "supportsToolUse", "supportsVision", "interactiveEffort", "authCommand",
  "reasoningEfforts", "profileMcpServers", "profiles", "openRouter", "agent", "models", "main", "interactive",
  "efforts", "failover", "off", "minimal", "low", "medium", "high", "xhigh", "max", "prompt", "completion", "zdr",
  "data_collection", "require_parameters", "allow_fallbacks", "max_price", "goModels", "delegation",
  "openRouterModels", "openRouterAgentNames", "openRouterDelegation", "openRouterRouting",
  "openRouterThinkingLevelMap", "tokenPassModels", "tokenPassAgentNames", "tokenPassDelegation", "tools",
  "maxSubagentDepth", "modelAllowlist", "executor", "providerID", "id", "label", "detail", "status", "evidence",
  "variant", "provider", "model", "subagentModel", "effort", "selector", "runtimeVersion", "targets", "scout",
  "mechanic", "worker", "expert", "god", "tiers", "gatewayTiers", "manualCarbon", "claudeModels", "codexModels", "codexEfforts",
  "opencode", "opencode-go", "devin", "antigravity", "copilot", "fx", "grok", "muse", "deepseek", "openrouter",
]
const PLAN_ORDER = ["kind", "pi", "codex", "fx", "fxGateway", "terminal", "provider", "model", "effort", "runtimeVersion", "providerID", "id", "variant"]

## Prints a value as JSON indented by two spaces, with every object's keys in the given order.
export pure ordered(value: Any, order: List[Str], indent: Str) -> Result[Str, Error] {
  let inner = indent + "  "
  if value is Map[Any] {
    return Ok("{}") when value.is_empty()
    let names = [name for name in order if name in value]
    for name in value.keys() {
      return Err(KeyOrderError.Unordered(f"No output order for policy field: {name}")) when name not in names
    }
    let lines = [f"{inner}{json.encode(name)?}: {ordered(value[name], order, inner)?}" for name in names]
    return Ok("{\n" + lines.join(",\n") + "\n" + indent + "}")
  }
  if value is List[Any] {
    return Ok("[]") when value.is_empty()
    let lines = [inner + ordered(item, order, inner)? for item in value]
    return Ok("[\n" + lines.join(",\n") + "\n" + indent + "]")
  }
  json.encode(value)
}

## Prints an object with its members in the order given.
export pure object(members: List[Member]) -> Result[Str, Error] {
  let lines = [f"  {json.encode(entry.name)?}: {ordered(entry.value, entry.order, "  ")?}" for entry in members]
  Ok("{\n" + lines.join(",\n") + "\n}\n")
}

pure plain(value: Any) -> Result[Any, Error] {
  json.decode(json.encode(value)?)
}

pure route_fields(route: data.Route) -> Result[Any, Error] {
  match route {
    data.CodexRoute(pin) => plain({executor: "codex", model: pin.model, effort: pin.effort})
    data.PiRoute(pin) => plain({executor: "pi", providerID: pin.providerID, model: pin.id, effort: pin.variant})
    data.FxRoute(pin) => plain({executor: "fx", provider: pin.provider, model: pin.model, effort: pin.effort, runtimeVersion: pin.runtimeVersion})
  }
}

pure plan_fields(plan: data.AdmissionPlan) -> Result[Any, Error] {
  match plan {
    data.CodexLast(ladder) => plain({kind: "codex-last", pi: ladder.pi, codex: ladder.codex, fx: ladder.fx, fxGateway: ladder.fxGateway, terminal: ladder.terminal})
    data.PiOnly(only) => plain({kind: "pi-only", pi: only.pi, terminal: only.terminal})
  }
}

## The request fields of each FX effort, without the reasoning effort that a disabled one lacks.
export pure effort_fields(efforts: Map[data.FxEffort]) -> Result[Any, Error] {
  var fields: Map[Any] = {}
  for name in efforts.keys() {
    let entry = plain(efforts[name])?
    fields = fields.set(name, if json.get(entry, ["reasoning_effort"], null) == null { json.remove(entry, ["reasoning_effort"])? } else { entry })
  }
  Ok(fields)
}

## FX's connection to OpenCode Go, which offers these models at these efforts.
export pure fx_connection(fx: data.FxPins, models: List[Str], used: List[Str]) -> Result[Map[Any], Error] {
  let efforts = effort_fields(fx.reasoningEfforts)?.require(Map[Any])?
  let metadata = {
    context_window: fx.contextWindow, max_output_tokens: fx.maxOutputTokens,
    supports_tool_use: fx.supportsToolUse, supports_vision: fx.supportsVision,
    reasoning_efforts: {[effort]: efforts[effort] for effort in efforts.keys() if effort in used},
  }
  Ok({
    protocol: fx.protocol, base_url: fx.baseUrl, auth: {type: "command", command: fx.authCommand},
    model_metadata: {[model]: metadata for model in models},
  })
}

pure fx_fields(fx: data.FxPins) -> Result[Any, Error] {
  json.set(plain(fx)?, ["reasoningEfforts"], effort_fields(fx.reasoningEfforts)?)
}

## A member whose nested objects print their keys in the given order.
export pure member(name: Str, value: Any, order: List[Str]) -> Result[Member, Error] {
  Ok(Member(name:, value: plain(value)?, order:))
}

pure constant(name: Str, value: Any) -> Result[Member, Error] {
  member(name, value, KEY_ORDER)
}

## Prints the constants that the TypeScript bridge imports, as literal types.
export pure bridge_module(pins: data.Pins) -> Result[Str, Error] {
  let pi = pins.nativePi
  let plans = {[tier]: plan_fields(data.plan_of(tier))? for tier in pins.tiers}
  let constants = [
    constant("HARNESS_IDS", data.HARNESSES)?,
    constant("SWITCH_IDS", data.SWITCHES)?,
    constant("HARNESS_LABELS", {[f"{id}"]: caps.harness_label(id) for id in data.HARNESSES})?,
    constant("TIERS", pins.tiers)?,
    constant("MAX_SUBAGENT_DEPTH", pi.maxSubagentDepth)?,
    constant("PI_RUN_DEADLINE_MS", data.PI_RUN_DEADLINE_MS)?,
    constant("DELEGATION", pi.delegation)?,
    constant("PI_MODEL_ALLOWLIST", pi.modelAllowlist)?,
    constant("GO_TIER_MODELS", pi.goModels)?,
    constant("OPENROUTER_TIER_MODELS", pi.openRouterModels)?,
    constant("OPENROUTER_AGENT_NAMES", pi.openRouterAgentNames)?,
    constant("OPENROUTER_DELEGATION", pi.openRouterDelegation)?,
    constant("OPENROUTER_ROUTING", pi.openRouterRouting)?,
    constant("OPENROUTER_THINKING_LEVEL_MAP", pi.openRouterThinkingLevelMap)?,
    constant("TOKEN_PASS_TIER_MODELS", pi.tokenPassModels)?,
    constant("TOKEN_PASS_AGENT_NAMES", pi.tokenPassAgentNames)?,
    constant("TOKEN_PASS_DELEGATION", pi.tokenPassDelegation)?,
    constant("TIER_TOOLS", pi.tools)?,
    constant("CODEX_TIER_MODELS", data.CODEX_TIER_MODELS)?,
    constant("FX_TIER_MODELS", pins.fxWorker.tiers)?,
    constant("FX_GATEWAY_TIER_MODELS", pins.fxWorker.gatewayTiers)?,
    constant("FX_WORKER_RUNTIME_VERSION", pins.fxWorker.runtimeVersion)?,
    constant("FX_WORKER_TARGETS", pins.fxWorker.targets)?,
    constant("FX_NATIVE", fx_fields(pins.fx)?)?,
    member("ROOT_PLANS", plans, [@data.ROLES, @PLAN_ORDER])?,
    constant("NATIVE_FALLBACK", pins.nativeFallback)?,
    constant("BANNED_MODELS", pins.bannedModels)?,
    constant("LANE_PUSH_PERMISSION", orchestration.LANE_PUSH_PERMISSION)?,
  ]
  let exports = [f"export const {entry.name} = {ordered(entry.value, entry.order, "")?} as const" for entry in constants]
  Ok("// Generated from tools/policy; run make generate.\n" + exports.join("\n") + "\n")
}

## Prints policy.generated.json.
export pure policy_json(policy: data.Policy, all: List[caps.Capability]) -> Result[Str, Error] {
  let pins = policy.pins
  let routes = {[tier]: [route_fields(route)? for route in policy.routes[tier]] for tier in policy.routes.keys()}
  let switches = {[f"{state.id}"]: state.on for state in policy.switches}
  object([
    constant("schema_version", 1)?,
    member("harnesses", switches, [f"{state.id}" for state in policy.switches])?,
    constant("tiers", pins.tiers)?,
    constant("rootRoutes", routes)?,
    constant("nativePi", pins.nativePi)?,
    constant("opencode", pins.opencode)?,
    constant("fx", fx_fields(pins.fx)?)?,
    constant("fxWorker", pins.fxWorker)?,
    constant("devinSession", policy.devinSession)?,
    constant("devinNative", pins.devinNative)?,
    constant("copilotNative", pins.copilotNative)?,
    constant("codexNative", pins.codexNative)?,
    constant("nativeFallback", pins.nativeFallback)?,
    constant("claudeNative", pins.claudeNative)?,
    constant("antigravityDirect", pins.antigravityDirect)?,
    constant("bannedModels", pins.bannedModels)?,
    constant("capabilities", all)?,
  ])
}
