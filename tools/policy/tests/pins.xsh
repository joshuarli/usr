use policy_data as data
use policy_fixture as fixture
use xsh_test

type LadderCase = {tier: Str, go: data.Effort, codex: Str, codex_effort: data.Effort, paid: data.Effort}
type BadOrder = {name: Str, order: Any, message: Str}
type RouteCase = {name: Str, off: List[data.Switch], expected: Map[Str]}

let source = p".".resolve()?
const LOWER = ["scout", "mechanic", "worker"]
const GO_LADDER: Map[Str] = {scout: "codex opencode-go openrouter", mechanic: "codex opencode-go openrouter", worker: "codex opencode-go openrouter", expert: "opencode-go openrouter"}
const CASES = [
  "routes-follow-the-switches",
  "routes-follow-the-configured-order",
  "expert-bridge-routes-ignore-xfx-switches",
  "admitted-routes-carry-their-exact-pins",
  "a-disabled-bridge-has-no-routes-and-keeps-native-pins",
  "native-pins-are-exact",
  "god-is-native-and-never-a-bridge-tier",
  "banned-families-cover-every-effort-variant-only",
  "no-route-uses-a-banned-muse-or-antigravity-model",
  "pi-models-and-tools-stay-narrow",
  "fx-uses-the-go-connection-without-gateway-or-spark",
  "antigravity-models-match-their-roles",
  "xfx-subscription-stays-out-of-bridge-routes",
  "xfx-direct-route-and-profile",
]

pure ladder(lower: Str, expert: Str) -> Map[Str] {
  {scout: lower, mechanic: lower, worker: lower, expert: expert}
}

pure executor(route: data.Route) -> Str {
  match route {
    data.CodexRoute(_) => "codex", data.FxRoute(pin) => f"fx:{pin.provider}", data.PiRoute(pin) => f"{pin.providerID}"
  }
}

pure model_of(route: data.Route) -> Str {
  match route { data.CodexRoute(pin) => pin.model, data.FxRoute(pin) => pin.model, data.PiRoute(pin) => pin.id }
}

proc same_names(label: Str, got: List[Str], want: List[Str]) -> Result[Unit, Error] {
  xsh_test.same(label, got.join(" "), want.join(" "))
}

pure at(value: Any, path: List[Any]) -> Any {
  json.get(value, path, null)
}

proc same_json(label: Str, got: Any, want: Any) -> Result[Unit, Error] {
  xsh_test.expect(got == want, f"{label}: expected {json.encode(want)?}, got {json.encode(got)?}")
}

pure is_subscription_route(route: data.Route) -> Bool {
  match route {
    data.CodexRoute(_) => false
    data.PiRoute(_) => false
    data.FxRoute(_) => false
  }
}

pure members(names: List[Str]) -> Map[Bool] {
  {[name]: true for name in names}
}

proc exact(label: Str, policy: data.Policy, path: List[Any], expected: Str) -> Result[Unit, Error] {
  let got: Any = json.get(fixture.document(policy)?, path, null)
  let want: Any = json.decode(expected)?
  xsh_test.expect(got == want, f"{label}: {json.encode(got)?}")
}

proc shipped_policy() -> Result[data.Policy, Error] {
  let config = fp"{source}/harnesses.json".read_text()?
  Ok(data.policy_for(data.parse_switches(config)?, data.parse_route_order(config)?))
}

proc ordered(config: Any, order: Any) -> Result[List[data.RouteId], Error] {
  data.parse_route_order(json.encode(json.set(config, [data.ROUTE_ORDER], order)?)?)
}

proc routes_follow_the_order() -> Result[Unit, Error] {
  let config = json.decode(fp"{source}/harnesses.json".read_text()?)?
  let names = json.get(config, [data.ROUTE_ORDER], null).require(List[Str])?
  let switches = fixture.without([.XfxWorker, .FxWorker, .CodexBridgeWorker]).switches
  let moved = ordered(config, ["pi:vercel-ai-gateway", @[name for name in names if name not in ["pi:vercel-ai-gateway", "pi:openai", "pi:openrouter"]], "pi:openai", "pi:openrouter"])?
  for tier in data.TIERS {
    same_names(f"{tier} reordered", [executor(route) for route in data.policy_for(switches, moved).routes[tier]], ["vercel-ai-gateway", "opencode-go", "openai", "openrouter"])?
  }
  let bad: List[BadOrder] = [
    BadOrder(name: "a missing route", order: [name for name in names if name != "codex"], message: "must name codex once, not 0 times"),
    BadOrder(name: "a repeated route", order: ["codex", @names], message: "must name codex once, not 2 times"),
    BadOrder(name: "an unknown route", order: ["pi:zen", @names], message: "names an unknown route: pi:zen"),
    BadOrder(name: "OpenRouter before the end", order: ["pi:openrouter", @[name for name in names if name != "pi:openrouter"]], message: "must end with pi:openrouter"),
    BadOrder(name: "a string", order: "codex", message: "must be a list of route names"),
  ]
  for item in bad {
    match ordered(config, item.order) {
      Ok(_) => { return Err(xsh_test.TestError.Failed(f"{item.name} was accepted")) }
      Err(failure) => xsh_test.has(item.name, failure.message, item.message)?
    }
  }
  Ok()
}

proc routes_follow_switches() -> Result[Unit, Error] {
  let expert_all = "opencode-go vercel-ai-gateway openrouter"
  let all_ladder = "fx:opencode-go fx:gateway codex opencode-go vercel-ai-gateway openrouter"
  let cases: List[RouteCase] = [
    RouteCase(name: "everything on", off: [], expected: ladder(all_ladder, expert_all)),
    RouteCase(name: "no subscription", off: [.XfxSubscription], expected: ladder(all_ladder, expert_all)),
    RouteCase(name: "no Token Pass", off: [.VercelTokenPass], expected: ladder("fx:opencode-go codex opencode-go openrouter", "opencode-go openrouter")),
    RouteCase(name: "no OpenRouter", off: [.OpenRouter], expected: ladder("fx:opencode-go fx:gateway codex opencode-go vercel-ai-gateway", "opencode-go vercel-ai-gateway")),
    RouteCase(name: "no xfx-worker", off: [.XfxWorker], expected: ladder(all_ladder, expert_all)),
    RouteCase(name: "no xfx", off: [.Xfx], expected: ladder(all_ladder, expert_all)),
    RouteCase(name: "fx worker off", off: [.FxWorker], expected: ladder("codex opencode-go vercel-ai-gateway openrouter", expert_all)),
    RouteCase(name: "fx off", off: [.Fx], expected: ladder("codex opencode-go vercel-ai-gateway openrouter", expert_all)),
    RouteCase(name: "no OpenCodeGo", off: [.OpenCodeGo], expected: ladder("codex vercel-ai-gateway openrouter", "vercel-ai-gateway openrouter")),
    RouteCase(name: "no fx-worker", off: [.VercelTokenPass, .FxWorker], expected: GO_LADDER),
    RouteCase(name: "no FX runtime", off: [.VercelTokenPass, .Fx], expected: GO_LADDER),
    RouteCase(name: "no native OpenCode", off: [.VercelTokenPass, .FxWorker, .OpenCode], expected: GO_LADDER),
    RouteCase(name: "no OpenCode Go", off: [.VercelTokenPass, .OpenCodeGo], expected: ladder("codex openrouter", "openrouter")),
    RouteCase(name: "no OpenRouter", off: [.VercelTokenPass, .FxWorker, .OpenRouter], expected: ladder("codex opencode-go", "opencode-go")),
    RouteCase(name: "no Pi or Codex", off: [.VercelTokenPass, .FxWorker, .Pi, .Codex], expected: ladder("", "")),
    RouteCase(name: "no Codex", off: [.VercelTokenPass, .FxWorker, .Codex], expected: ladder("opencode-go openrouter", "opencode-go openrouter")),
    RouteCase(name: "no Codex bridge worker", off: [.VercelTokenPass, .FxWorker, .CodexBridgeWorker], expected: ladder("opencode-go openrouter", "opencode-go openrouter")),
    RouteCase(name: "Token Pass before OpenRouter", off: [.FxWorker, .CodexBridgeWorker], expected: ladder("opencode-go vercel-ai-gateway openrouter", "opencode-go vercel-ai-gateway openrouter")),
    RouteCase(name: "only Token Pass", off: [.OpenCodeGo, .OpenRouter, .CodexBridgeWorker], expected: ladder("vercel-ai-gateway", "vercel-ai-gateway")),
    RouteCase(name: "no bridge", off: [.SubagentBridge], expected: ladder("", "")),
  ]
  for item in cases {
    let policy = fixture.without([@item.off, .DirectApi])
    let opted = fixture.without(item.off)
    xsh_test.expect(members(policy.routes.keys()) == members(data.TIERS), f"{item.name}: the routed tiers changed")?
    for tier in data.TIERS {
      xsh_test.same(f"{item.name}, {tier}", [executor(route) for route in policy.routes[tier]].join(" "), item.expected[tier])?
      let expected = [name for name in item.expected[tier].split(" ") if name != ""]
      # The direct API route has its own switch and does not depend on the Pi harness switch.
      let direct = if data.SubagentBridge in item.off { expected } else { ["openai", @expected] }
      same_names(f"{item.name}, {tier} with direct API", [executor(route) for route in opted.routes[tier]], direct)?
    }
  }
}

proc expert_bridge_routes_ignore_xfx_switches() -> Result[Unit, Error] {
  let shipped = shipped_policy()?
  let committed = json.decode(fp"{source}/tools/policy/policy.generated.json".read_text()?)?
  xsh_test.expect(at(committed, ["harnesses", "pi-codex-api"]) == true, "the shipped direct API switch changed")?
  let pi_go = data.PiPin(providerID: .GoProvider, id: "deepseek-v4.1-flash", variant: .Max)
  let pi_gateway = data.PiPin(providerID: .GatewayProvider, id: data.CHECKPOINT, variant: .Max)
  let pi_openrouter = data.PiPin(providerID: .OpenRouterProvider, id: data.CHECKPOINT, variant: .Max)
  let pi_only = [data.PiRoute(pi_go), data.PiRoute(pi_gateway), data.PiRoute(pi_openrouter)]
  # The shipped candidate disables the bridge, so no root route is admitted; the switch is the only gate.
  xsh_test.expect(at(committed, ["harnesses", "subagent-bridge"]) == false and !data.on(shipped.switches, .SubagentBridge),
    "the shipped bridge switch changed")?
  for tier in data.TIERS {
    xsh_test.expect(shipped.routes[tier] == [], f"the shipped {tier} routes changed")?
    same_json(f"committed {tier} routes", at(committed, ["rootRoutes", tier]), [])?
  }
  let on = fixture.without([.DirectApi])
  xsh_test.expect(on.routes["expert"] == pi_only, "the bridge admits non-Pi expert routes")?
  let no_tp = fixture.without([.VercelTokenPass, .DirectApi])
  xsh_test.expect(no_tp.routes["expert"] == [data.PiRoute(pi_go), data.PiRoute(pi_openrouter)], "vercel-token-pass off did not remove the exact expert gateway routes")?
  let no_or = fixture.without([.OpenRouter, .DirectApi])
  xsh_test.expect(no_or.routes["expert"] == [data.PiRoute(pi_go), data.PiRoute(pi_gateway)], "openrouter off did not remove the exact expert OpenRouter routes")?
  let base_switches: List[data.Switch] = [.XfxWorker, .Xfx, .XfxSubscription, .OpenCodeGo]
  for id in base_switches {
    let off = fixture.without([id, .DirectApi])
    let want = if id == .OpenCodeGo { [data.PiRoute(pi_gateway), data.PiRoute(pi_openrouter)] } else { pi_only }
    xsh_test.expect(off.routes["expert"] == want, f"expert changed with {id} off")?
  }
  Ok()
}

proc routes_are_exact() -> Result[Unit, Error] {
  let policy = fixture.enabled()
  let ladders = [
    LadderCase(tier: "scout", go: .Low, codex: "gpt-6-luna", codex_effort: .Medium, paid: .Off),
    LadderCase(tier: "mechanic", go: .High, codex: "gpt-6-luna", codex_effort: .High, paid: .Low),
    LadderCase(tier: "worker", go: .High, codex: "gpt-6.1-terra", codex_effort: .High, paid: .High),
  ]
  for item in ladders {
    let expected = [
      data.PiRoute(data.PiPin(providerID: .DirectApiProvider, id: item.codex, variant: item.codex_effort)),
      data.FxRoute(data.FxPin(provider: .FxGo, model: "deepseek-v4.1-flash", effort: item.go, runtimeVersion: "0.0.21")),
      data.FxRoute(data.FxPin(provider: .FxGateway, model: "deepseek/deepseek-v4.1-flash-1214", effort: item.go, runtimeVersion: "0.0.21")),
      data.CodexRoute(data.ModelPin(model: item.codex, effort: item.codex_effort)),
      data.PiRoute(data.PiPin(providerID: .GoProvider, id: "deepseek-v4.1-flash", variant: item.go)),
      data.PiRoute(data.PiPin(providerID: .GatewayProvider, id: "deepseek/deepseek-v4.1-flash-1214", variant: item.paid)),
      data.PiRoute(data.PiPin(providerID: .OpenRouterProvider, id: "deepseek/deepseek-v4.1-flash-1214", variant: item.paid)),
    ]
    xsh_test.expect(policy.routes[item.tier] == expected, f"{item.tier} routes changed")?
  }
  exact("expert", policy, ["rootRoutes", "expert"], r"""
[{"executor":"pi","providerID":"openai","model":"gpt-6.3-astra","effort":"medium"},
 {"executor":"pi","providerID":"opencode-go","model":"deepseek-v4.1-flash","effort":"max"},
 {"executor":"pi","providerID":"vercel-ai-gateway","model":"deepseek/deepseek-v4.1-flash-1214","effort":"max"},
 {"executor":"pi","providerID":"openrouter","model":"deepseek/deepseek-v4.1-flash-1214","effort":"max"}]
""")?
  exact("FX tiers", policy, ["fxWorker", "tiers"], r"""
{"scout":{"provider":"opencode-go","model":"deepseek-v4.1-flash","effort":"low","runtimeVersion":"0.0.21"},
 "mechanic":{"provider":"opencode-go","model":"deepseek-v4.1-flash","effort":"high","runtimeVersion":"0.0.21"},
 "worker":{"provider":"opencode-go","model":"deepseek-v4.1-flash","effort":"high","runtimeVersion":"0.0.21"}}
""")?
  exact("FX gateway tiers", policy, ["fxWorker", "gatewayTiers"], r"""
{"scout":{"provider":"gateway","model":"deepseek/deepseek-v4.1-flash-1214","effort":"low","runtimeVersion":"0.0.21"},
 "mechanic":{"provider":"gateway","model":"deepseek/deepseek-v4.1-flash-1214","effort":"high","runtimeVersion":"0.0.21"},
 "worker":{"provider":"gateway","model":"deepseek/deepseek-v4.1-flash-1214","effort":"high","runtimeVersion":"0.0.21"}}
""")?
  xsh_test.expect(policy.pins.fxWorker.targets.keys() == ["darwin-arm64", "linux-arm64", "linux-x64"], "the FX targets changed")?
  exact("XFX worker tiers", policy, ["xfxWorker", "tiers"], r"""
{"scout":{"provider":"opencode-go","model":"deepseek-v4.1-flash","effort":"low","runtimeVersion":"0.0.21"},
 "mechanic":{"provider":"opencode-go","model":"deepseek-v4.1-flash","effort":"high","runtimeVersion":"0.0.21"},
 "worker":{"provider":"opencode-go","model":"deepseek-v4.1-flash","effort":"high","runtimeVersion":"0.0.21"},
 "expert":{"provider":"opencode-go","model":"deepseek-v4.1-flash","effort":"max","runtimeVersion":"0.0.21"}}
""")?
  exact("XFX gateway tiers", policy, ["xfxWorker", "gatewayTiers"], r"""
{"scout":{"provider":"gateway","model":"deepseek/deepseek-v4.1-flash-1214","effort":"low","runtimeVersion":"0.0.21"},
 "mechanic":{"provider":"gateway","model":"deepseek/deepseek-v4.1-flash-1214","effort":"high","runtimeVersion":"0.0.21"},
 "worker":{"provider":"gateway","model":"deepseek/deepseek-v4.1-flash-1214","effort":"max","runtimeVersion":"0.0.21"},
 "expert":{"provider":"gateway","model":"deepseek/deepseek-v4.1-flash-1214","effort":"max","runtimeVersion":"0.0.21"}}
""")?
  exact("XFX OpenRouter tiers", policy, ["xfxWorker", "openRouterTiers"], r"""
{"scout":{"provider":"openrouter","model":"deepseek/deepseek-v4.1-flash-1214","effort":"low","runtimeVersion":"0.0.21"},
 "mechanic":{"provider":"openrouter","model":"deepseek/deepseek-v4.1-flash-1214","effort":"high","runtimeVersion":"0.0.21"},
 "worker":{"provider":"openrouter","model":"deepseek/deepseek-v4.1-flash-1214","effort":"max","runtimeVersion":"0.0.21"},
 "expert":{"provider":"openrouter","model":"deepseek/deepseek-v4.1-flash-1214","effort":"max","runtimeVersion":"0.0.21"}}
""")?
  exact("XFX subscription pin", policy, ["xfxWorker", "subscription"], r"""
{"provider":"subscription","model":"gpt-5","effort":"high","runtimeVersion":"0.0.21",
 "budgets":{"maxAgentSteps":1000,"wallMs":14400000,"maxToolCalls":256,"maxOutputTokens":128000,"maxAttempts":2,"maxContinuations":2}}
""")?
  exact("XFX Stencil pin", policy, ["xfxWorker", "stencil"], r"""
{"provider":"stencil","model":"meta/muse-glimmer-1.5","effort":"low","runtimeVersion":"0.0.21"}
""")?
  exact("XFX connections", policy, ["xfx", "connections"], r"""
{"gateway":{"profileName":"gateway","protocol":"vercel-ai-gateway","baseUrl":"https://ai-gateway.vercel.sh/v1","keyPath":"/xfx/trusted/.token-pass-key"},
 "openRouter":{"profileName":"openrouter","protocol":"openai-chat-completions","baseUrl":"https://openrouter.ai/api/v1","keyPath":"/xfx/trusted/.openrouter-key"},
 "direct":{"profileName":"openai","protocol":"openai-responses","baseUrl":"https://api.openai.com/v1","keyPath":"/xfx/trusted/.openai-api-key"},
 "stencil":{"profileName":"stencil","protocol":"openai-chat-completions","baseUrl":"http://127.0.0.1:0/v1"},
 "subscription":{"profileName":"subscription","protocol":"openai-responses","baseUrl":"http://127.0.0.1:0/v1"}}
""")?
  xsh_test.same("XFX runtime", policy.pins.xfxWorker.runtimeVersion, data.XFX_WORKER_RUNTIME_VERSION)
  exact("XFX direct profile pins", policy, ["xfx", "direct"], r"""
{"profileName":"openai","protocol":"openai-responses","baseUrl":"https://api.openai.com/v1","keyPath":"/xfx/trusted/.openai-api-key",
 "model":"gpt-6.2-sol","effort":"medium",
 "models":[{"model":"gpt-6-luna","efforts":["low","medium","high"],"contextWindow":200000},
           {"model":"gpt-6.2-sol","efforts":["low","medium","high"],"contextWindow":258400},
           {"model":"gpt-6.3-astra","efforts":["medium"],"contextWindow":258400}],
 "roles":{"scout":{"provider":"openai","model":"gpt-6-luna","effort":"medium","runtimeVersion":"0.0.21"},
          "mechanic":{"provider":"openai","model":"gpt-6-luna","effort":"medium","runtimeVersion":"0.0.21"},
          "worker":{"provider":"openai","model":"gpt-6.2-sol","effort":"medium","runtimeVersion":"0.0.21"},
          "expert":{"provider":"openai","model":"gpt-6.2-sol","effort":"medium","runtimeVersion":"0.0.21"}}}
""")?
  exact("Pi direct route pins", policy, ["directApi"], r"""
{"scout":{"providerID":"openai","id":"gpt-6-luna","variant":"medium"},
 "mechanic":{"providerID":"openai","id":"gpt-6-luna","variant":"high"},
 "worker":{"providerID":"openai","id":"gpt-6.1-terra","variant":"high"},
 "expert":{"providerID":"openai","id":"gpt-6.3-astra","variant":"medium"}}
""")?
}

proc xfx_subscription_stays_out_of_bridge_routes() -> Result[Unit, Error] {
  let shipped = shipped_policy()?
  xsh_test.expect(!data.on(shipped.switches, .XfxSubscription) and data.on(shipped.switches, .XfxWorker) and data.on(shipped.switches, .Xfx), "the shipped XFX switches changed")?
  for tier in data.TIERS {
    if tier in LOWER {
      # The shipped candidate disables the bridge, so no root route is admitted until its switches enable one.
      xsh_test.same(f"shipped {tier}", [executor(route) for route in shipped.routes[tier]].join(" "), "")?
    }
  }
  let committed = json.decode(fp"{source}/tools/policy/policy.generated.json".read_text()?)?
  xsh_test.expect(at(committed, ["harnesses", "xfx-subscription"]) == false, "the shipped policy export enables the subscription switch")?
  for tier in data.TIERS {
    for item in at(committed, ["rootRoutes", tier]).require(List[Any])? {
      xsh_test.expect(at(item, ["provider"]) != "subscription", f"the shipped export has a {tier} subscription route")?
    }
  }
  let on = fixture.enabled()
  for tier in data.TIERS {
    let subscription = [route for route in on.routes[tier] if is_subscription_route(route)]
    xsh_test.same_int(f"{tier} subscription routes", subscription.len(), 0)?
  }
  let exported_on = fixture.document(on)?
  xsh_test.expect(at(exported_on, ["harnesses", "xfx-subscription"]) == true, "the export drops the enabled subscription switch")?
  let budgets = at(exported_on, ["xfxWorker", "subscription", "budgets"])
  same_json("budgets", budgets, {maxAgentSteps: 1000, wallMs: 14400000, maxToolCalls: 256, maxOutputTokens: 128000, maxAttempts: 2, maxContinuations: 2})?
  let exported_off = fixture.document(fixture.without([.XfxSubscription]))?
  xsh_test.expect(at(exported_off, ["harnesses", "xfx-subscription"]) == false, "the export keeps the disabled subscription switch")?
  for tier in data.TIERS {
    let subscription = [item for item in at(exported_off, ["rootRoutes", tier]).require(List[Any])? if at(item, ["provider"]) == "subscription"]
    xsh_test.expect(subscription == [], f"{tier} export still has a subscription route with the switch off")?
  }
  Ok()
}

proc xfx_direct() -> Result[Unit, Error] {
  let policy = fixture.enabled()
  let d = policy.pins.xfx.direct
  let config = json.decode(fp"{source}/harnesses.json".read_text()?)?.require(Map[Any])?
  let order = (config.get(data.ROUTE_ORDER) ?? null).require(List[Str])?
  var position = -1
  var at_index = 0
  for name in order {
    if name == "pi:openai" { position = at_index }
    at_index += 1
  }
  xsh_test.expect(position >= 0 and position + 1 < order.len(), "the shipped route order lost pi:openai")?
  xsh_test.same("the XFX direct route slot", order[position + 1], "xfx:openai")?
  let shipped = shipped_policy()?
  xsh_test.expect(data.xfx_direct_enabled(shipped.switches), "the shipped switches disable the XFX direct route")?
  xsh_test.expect(data.on(shipped.switches, .DirectApi) and data.on(shipped.switches, .Xfx), "the shipped direct route switches changed")?
  same_names("XFX direct models", [entry.model for entry in d.models], ["gpt-6-luna", "gpt-6.2-sol", "gpt-6.3-astra"])?
  same_names("XFX direct context windows", [f"{entry.contextWindow}" for entry in d.models], ["200000", "258400", "258400"])?
  for entry in d.models { xsh_test.expect(!data.banned(entry.model, policy.pins.bannedModels), f"XFX direct allows prohibited {entry.model}")? }
  same_names("Astra efforts", [f"{effort}" for effort in data.xfx_direct_efforts("gpt-6.3-astra")], ["medium"])?
  same_names("Luna efforts", [f"{effort}" for effort in data.xfx_direct_efforts("gpt-6-luna")], ["low", "medium", "high"])?
  same_names("Sol efforts", [f"{effort}" for effort in data.xfx_direct_efforts("gpt-6.2-sol")], ["low", "medium", "high"])?
  xsh_test.expect(data.xfx_direct_efforts("gpt-6.3-astra-high") == [] and data.xfx_direct_efforts("gpt-5") == [] and data.xfx_direct_efforts("gpt-6-astra") == [], "a model outside the allowlist has efforts")?
  for forbidden in ["gpt-6-astra", "gpt-6.1-astra", "gpt-6.2-astra", "claude-fable", "fable", "gemini-4-carbon"] {
    xsh_test.expect(data.banned(forbidden, policy.pins.bannedModels) and data.xfx_direct_efforts(forbidden) == [], f"prohibited {forbidden} is admitted")?
  }
  xsh_test.expect(d.model == "gpt-6.2-sol" and f"{d.effort}" == "medium", "the direct default model/effort changed")?
  xsh_test.expect(d.protocol == .XfxResponsesProtocol and d.baseUrl == "https://api.openai.com/v1" and d.keyPath == "/xfx/trusted/.openai-api-key", "the direct connection changed")?
  for role in data.TIERS {
    let pin = d.roles[role]
    xsh_test.expect(pin.provider == .XfxDirect and pin.effort in data.xfx_direct_efforts(pin.model), f"{role} direct role pin escaped the allowlist")?
  }
  xsh_test.expect(d.roles["scout"].model == "gpt-6-luna" and d.roles["mechanic"].model == "gpt-6-luna" and f"{d.roles["scout"].effort}" == "medium", "scout and mechanic use Luna at medium")?
  xsh_test.expect(d.roles["worker"].model == "gpt-6.2-sol" and d.roles["expert"].model == "gpt-6.2-sol" and f"{d.roles["worker"].effort}" == "medium", "worker and expert use Sol at medium")?
  let exported = fixture.document(policy)?
  same_json("direct profile in the export", at(exported, ["xfx", "profiles", "openai"]), {tools: data.XFX_INTERACTIVE_TOOLS, interactive: true, provider: "openai"})?
  same_json("direct key path in the export", at(exported, ["xfx", "connections", "direct", "keyPath"]), data.XFX_DIRECT_KEY_PATH)?
  for tier in data.TIERS {
    for route in policy.routes[tier] {
      let name = match route { data.CodexRoute(_) => "codex", data.FxRoute(pin) => f"fx:{pin.provider}", data.PiRoute(pin) => f"pi:{pin.providerID}" }
      xsh_test.expect(!name.starts_with("xfx:"), f"{tier} admits XFX bridge route {name}")?
    }
    same_json(f"{tier} direct role export", at(exported, ["xfx", "direct", "roles", tier, "provider"]), "openai")?
  }
  Ok()
}

proc bridge_off() -> Result[Unit, Error] {
  let policy = fixture.without([.SubagentBridge])
  for tier in data.TIERS { xsh_test.expect(policy.routes[tier] == [], f"{tier} has a route")? }
  xsh_test.expect(policy.pins == fixture.enabled().pins, "a switch changed the native pins")
}

proc native_pins() -> Result[Unit, Error] {
  let policy = fixture.enabled()
  exact("Claude", policy, ["claudeNative"], r"""
{"scout":{"model":"haiku","effort":"high"},"mechanic":{"model":"sonnet","effort":"low"},"worker":{"model":"sonnet","effort":"medium"},
 "expert":{"model":"opus","effort":"medium"},"god":{"model":"opus","effort":"xhigh"}}
""")?
  exact("Codex", policy, ["codexNative"], r"""
{"scout":{"model":"gpt-6-luna","effort":"medium"},"mechanic":{"model":"gpt-6-luna","effort":"high"},"worker":{"model":"gpt-6.1-terra","effort":"high"},
 "expert":{"model":"gpt-6.3-astra","effort":"medium"},"god":{"model":"gpt-6.3-astra","effort":"high"}}
""")?
  exact("native fallback", policy, ["nativeFallback"], r"""
{"tiers":["scout","mechanic","worker"],"claudeModels":{"scout":"haiku","mechanic":"sonnet","worker":"sonnet"},
 "codexModels":{"scout":"gpt-6-luna","mechanic":"gpt-6-luna","worker":"gpt-6.1-terra"},
 "codexEfforts":{"scout":"medium","mechanic":"high","worker":"high"}}
""")?
  exact("OpenCode", policy, ["opencode"], r"""
{"models":{"scout":"opencode/hy4-flash-free","mechanic":"opencode/hy4-flash-free","worker":"opencode-go/deepseek-v4.1-flash","expert":"opencode-go/deepseek-v4.1-flash"},
 "efforts":{"scout":"high","mechanic":"high","worker":"high","expert":"max"},
 "failover":{"scout":{"agent":"scout-paid","model":"opencode-go/hy4-flash"},"mechanic":{"agent":"mechanic-paid","model":"opencode-go/hy4-flash"}}}
""")?
  let failover = policy.pins.opencode.failover
  for tier in failover.keys() {
    xsh_test.expect(!data.banned(failover[tier].model, policy.pins.bannedModels), f"{tier} fails over to a banned model")?
    xsh_test.expect(failover[tier].model not in policy.pins.opencode.models.values(), f"{tier} fails over to its own pin")?
  }
}

proc god_stays_native() -> Result[Unit, Error] {
  same_names("tiers", data.TIERS, ["scout", "mechanic", "worker", "expert"])?
  for policy in [fixture.enabled(), fixture.without([.SubagentBridge])] {
    let god = policy.pins.codexNative["god"].model
    let tables: List[List[Str]] = [data.DIRECT_API_TIER_MODELS.keys(), policy.routes.keys(), policy.pins.opencode.models.keys(), policy.pins.nativePi.goModels.keys(),
      policy.pins.devinNative.keys(), policy.pins.copilotNative.keys(), policy.pins.antigravityDirect.tiers.keys()]
    for names in tables { xsh_test.expect("god" not in names, f"god is in {names.join(" ")}")? }
    for tier in data.TIERS {
      for route in policy.routes[tier] {
        let expert = data.PiRoute(data.PiPin(providerID: .DirectApiProvider, id: "gpt-6.3-astra", variant: .Medium))
        xsh_test.expect(model_of(route) != god or (tier == "expert" and route == expert), f"{tier} is routed to {god} outside the approved expert pin")?
      }
    }
  }
}

proc banned_families() -> Result[Unit, Error] {
  same_names("banned families", data.BANNED_MODELS, ["gemini-4-carbon", "gpt-6-astra", "gpt-6.1-astra", "gpt-6.2-astra", "claude-fable", "fable"])?
  for model in ["gemini-4-carbon", "gemini-4-carbon-low", "gemini-4-carbon-xhigh", "google/gemini-4-carbon-high", "gpt-6-astra",
                "gpt-6.1-astra-high", "openai/gpt-6.1-astra-xhigh", "gpt-6.2-astra", "gpt-6.2-astra-low", "openai/gpt-6.2-astra-xhigh",
                "claude-fable-5-2", "anthropic/claude-fable-5-1", "fable", "fable-5-2", "gpt-6.2-astra-preview"] {
    xsh_test.expect(data.banned(model, data.BANNED_MODELS), f"{model} is allowed")?
  }
  for model in ["gemini-4-carbonite", "claude-opus-5-5", "fableist", "openai/gpt-6.1-terra-high", "gpt-6.2-terra", "gpt-6.3-astra",
                "openai/gpt-6.3-astra-xhigh"] {
    xsh_test.expect(!data.banned(model, data.BANNED_MODELS), f"{model} is banned")?
  }
}

proc admitted_models() -> Result[Unit, Error] {
  let policy = fixture.enabled()
  for tier in data.TIERS {
    for route in policy.routes[tier] {
      let model = model_of(route)
      xsh_test.expect(!data.banned(model, policy.pins.bannedModels), f"{tier} is routed to banned {model}")?
      xsh_test.expect(!rx"muse-spark|^meta/muse-|^gemini-".matches(model), f"{tier} is routed to {model}")?
      xsh_test.expect(executor(route) not in ["muse-sdk", "devin"], f"{tier} is routed through {executor(route)}")?
    }
  }
}

proc pi_scope() -> Result[Unit, Error] {
  let pi = fixture.enabled().pins.nativePi
  same_names("Pi models", pi.modelAllowlist, ["opencode-go/deepseek-v4.1-flash", "openrouter/deepseek/deepseek-v4.1-flash-1214",
    "vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214"])?
  for tool in ["bash", "edit", "write"] { xsh_test.expect(tool not in pi.tools["scout"], f"the read-only scout has {tool}")? }
  for pin in pi.goModels.values() {
    xsh_test.expect(pin.providerID == .GoProvider and pin.id == "deepseek-v4.1-flash", f"{pin.providerID}/{pin.id}")?
  }
}

proc fx_connection() -> Result[Unit, Error] {
  let policy = fixture.enabled()
  let fx = policy.pins.fx
  let limits: List[Any] = [f"{fx.protocol}", fx.baseUrl, f"{fx.interactiveEffort}", fx.contextWindow, fx.maxOutputTokens, fx.supportsToolUse, fx.supportsVision]
  let expected: List[Any] = ["openai-chat-completions", "https://opencode.ai/inference/go/openai/v1", "high", 1000000, 384000, true, true]
  xsh_test.expect(limits == expected, json.encode(limits)?)?
  xsh_test.expect(fx.profileMcpServers == [], "FX profiles name MCP servers")?
  xsh_test.expect(!fx.openRouter.projected, "FX projects OpenRouter")?
  for word in ["provider connection", "zdr", "data_collection", "require_parameters", "allow_fallbacks", "max_price", "preflight"] {
    xsh_test.has("OpenRouter reason", fx.openRouter.reason, word)?
  }
  xsh_test.expect(fx.authCommand.len() == 3 and fx.authCommand[0..2] == ["/bin/sh", "-c"], "FX auth is not one shell command")?
  let auth = fx.authCommand[2]
  xsh_test.has("auth", auth, "opencode auth export opencode")?
  xsh_test.has("auth", auth, "x-opencode-session")?
  xsh_test.expect(!rx"Bearer|sk-[A-Za-z0-9]".matches(auth), "the auth command holds a credential")?
  let write = ["toolbox", "read_file", "shell", "edit_file", "write_file", "grep_files", "glob_files", "subagent"]
  same_names("scout tools", fx.profiles["scout"].tools, ["toolbox", "read_file", "grep_files", "glob_files", "subagent"])?
  for tier in ["mechanic", "worker", "expert"] { same_names(f"{tier} tools", fx.profiles[tier].tools, write)? }
  xsh_test.expect(members(data.FX_TOOL_NAMES) == members(write), "the profiles and FX tool names differ")?
  for pin in policy.pins.nativePi.goModels.values() { xsh_test.expect(f"{pin.variant}" in fx.reasoningEfforts, f"FX has no effort {pin.variant}")? }
  xsh_test.expect(!rx"(?i)gateway|spark".matches(json.encode(json.get(fixture.document(policy)?, ["fx"], null))?), "FX names a gateway or Spark")
}

proc antigravity() -> Result[Unit, Error] {
  let policy = fixture.enabled()
  let pins = policy.pins.antigravityDirect
  exact("main", policy, ["antigravityDirect", "main"], r"""{"model":"gemini-4-neon-medium","effort":"medium"}""")?
  exact("interactive", policy, ["antigravityDirect", "interactive"], r"""{"model":"gemini-helium-high","effort":"high"}""")?
  exact("god", policy, ["antigravityDirect", "god"], r"""{"model":"gemini-4-neon-high","effort":"high"}""")?
  exact("tiers", policy, ["antigravityDirect", "tiers"], r"""
{"scout":{"name":"usr-scout","model":"gemini-helium-medium","effort":"medium","selector":"flash"},
 "mechanic":{"name":"usr-mechanic","model":"gemini-helium-low","effort":"low","selector":"flash"},
 "worker":{"name":"usr-worker","model":"gemini-helium-high","effort":"high","selector":"flash"},
 "expert":{"name":"usr-expert","model":"gemini-helium-xhigh","effort":"xhigh","selector":"flash"}}
""")?
  let used = [pins.main.model, pins.interactive.model, pins.god.model, @[pin.model for pin in pins.tiers.values()]]
  xsh_test.expect(members(pins.models) == members(used), "the model list and the role pins differ")?
  xsh_test.expect(data.banned(pins.manualCarbon, policy.pins.bannedModels) and pins.manualCarbon not in pins.models, "manual Carbon is selectable")
}

proc dispatch(name: Str) -> Result[Unit, Error] {
  match name {
    "routes-follow-the-switches" => routes_follow_switches()
    "routes-follow-the-configured-order" => routes_follow_the_order()
    "expert-bridge-routes-ignore-xfx-switches" => expert_bridge_routes_ignore_xfx_switches()
    "admitted-routes-carry-their-exact-pins" => routes_are_exact()
    "a-disabled-bridge-has-no-routes-and-keeps-native-pins" => bridge_off()
    "native-pins-are-exact" => native_pins()
    "god-is-native-and-never-a-bridge-tier" => god_stays_native()
    "banned-families-cover-every-effort-variant-only" => banned_families()
    "no-route-uses-a-banned-muse-or-antigravity-model" => admitted_models()
    "pi-models-and-tools-stay-narrow" => pi_scope()
    "fx-uses-the-go-connection-without-gateway-or-spark" => fx_connection()
    "antigravity-models-match-their-roles" => antigravity()
    "xfx-subscription-stays-out-of-bridge-routes" => xfx_subscription_stays_out_of_bridge_routes()
    "xfx-direct-route-and-profile" => xfx_direct()
    else => Err(xsh_test.TestError.Failed("unknown case"))
  }
}

let wanted = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in wanted {
  if !xsh_test.report(name, dispatch(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{wanted.len()} cases passed"
