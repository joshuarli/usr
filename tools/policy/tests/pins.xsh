use policy_data as data
use policy_fixture as fixture
use xsh_test

type LadderCase = {tier: Str, go: data.Effort, codex: Str, codex_effort: data.Effort, paid: data.Effort, xfxRoute: data.Effort}
type BadOrder = {name: Str, order: Any, message: Str}
type RouteCase = {name: Str, off: List[data.Switch], expected: Map[Str]}

let source = p".".resolve()?
const LOWER = ["scout", "mechanic", "worker"]
const GO_LADDER: Map[Str] = {scout: "codex opencode-go openrouter", mechanic: "codex opencode-go openrouter", worker: "codex opencode-go openrouter", expert: "opencode-go openrouter"}
const XFX_EXPERT_ALL = "xfx:opencode-go xfx:gateway opencode-go vercel-ai-gateway xfx:openrouter openrouter"
const XFX_EXPERT_NO_TOKEN_PASS = "xfx:opencode-go opencode-go xfx:openrouter openrouter"
const XFX_EXPERT_NO_OPENROUTER = "xfx:opencode-go xfx:gateway opencode-go vercel-ai-gateway"
const CASES = [
  "routes-follow-the-switches",
  "routes-follow-the-configured-order",
  "expert-xfx-routes-are-opt-in-and-gated",
  "admitted-routes-carry-their-exact-pins",
  "a-disabled-bridge-has-no-routes-and-keeps-native-pins",
  "native-pins-are-exact",
  "god-is-native-and-never-a-bridge-tier",
  "banned-families-cover-every-effort-variant-only",
  "no-route-uses-a-banned-muse-or-antigravity-model",
  "pi-models-and-tools-stay-narrow",
  "fx-uses-the-go-connection-without-gateway-or-spark",
  "antigravity-models-match-their-roles",
  "xfx-subscription-route-is-opt-in-and-bounded",
]

pure ladder(lower: Str, expert: Str) -> Map[Str] {
  {scout: lower, mechanic: lower, worker: lower, expert: expert}
}

pure executor(route: data.Route) -> Str {
  match route {
    data.CodexRoute(_) => "codex", data.FxRoute(pin) => f"fx:{pin.provider}", data.XfxRoute(pin) => f"xfx:{pin.provider}", data.PiRoute(pin) => f"{pin.providerID}"
  }
}

pure model_of(route: data.Route) -> Str {
  match route { data.CodexRoute(pin) => pin.model, data.FxRoute(pin) => pin.model, data.XfxRoute(pin) => pin.model, data.PiRoute(pin) => pin.id }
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
  if let .XfxRoute(pin) = route { pin.provider == .XfxSubscriptionProvider } else { false }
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
  let cases: List[RouteCase] = [
    RouteCase(name: "everything on", off: [], expected: ladder("xfx:opencode-go xfx:gateway xfx:subscription fx:opencode-go fx:gateway codex opencode-go vercel-ai-gateway xfx:openrouter openrouter", XFX_EXPERT_ALL)),
    RouteCase(name: "no subscription", off: [.XfxSubscription], expected: ladder("xfx:opencode-go xfx:gateway fx:opencode-go fx:gateway codex opencode-go vercel-ai-gateway xfx:openrouter openrouter", XFX_EXPERT_ALL)),
    RouteCase(name: "no Token Pass", off: [.VercelTokenPass], expected: ladder("xfx:opencode-go xfx:subscription fx:opencode-go codex opencode-go xfx:openrouter openrouter", XFX_EXPERT_NO_TOKEN_PASS)),
    RouteCase(name: "no OpenRouter", off: [.OpenRouter], expected: ladder("xfx:opencode-go xfx:gateway xfx:subscription fx:opencode-go fx:gateway codex opencode-go vercel-ai-gateway", XFX_EXPERT_NO_OPENROUTER)),
    RouteCase(name: "subscription without xfx-worker", off: [.XfxSubscription, .XfxWorker], expected: ladder("fx:opencode-go fx:gateway codex opencode-go vercel-ai-gateway openrouter", expert_all)),
    RouteCase(name: "subscription without xfx", off: [.XfxSubscription, .Xfx], expected: ladder("fx:opencode-go fx:gateway codex opencode-go vercel-ai-gateway openrouter", expert_all)),
    RouteCase(name: "subscription without OpenCodeGo", off: [.XfxSubscription, .OpenCodeGo], expected: ladder("codex vercel-ai-gateway openrouter", "vercel-ai-gateway openrouter")),
    RouteCase(name: "no xfx-worker", off: [.XfxWorker], expected: ladder("fx:opencode-go fx:gateway codex opencode-go vercel-ai-gateway openrouter", expert_all)),
    RouteCase(name: "no xfx", off: [.Xfx], expected: ladder("fx:opencode-go fx:gateway codex opencode-go vercel-ai-gateway openrouter", expert_all)),
    RouteCase(name: "fx worker off but xfx on", off: [.FxWorker], expected: ladder("xfx:opencode-go xfx:gateway xfx:subscription codex opencode-go vercel-ai-gateway xfx:openrouter openrouter", XFX_EXPERT_ALL)),
    RouteCase(name: "fx off but xfx on", off: [.Fx], expected: ladder("xfx:opencode-go xfx:gateway xfx:subscription codex opencode-go vercel-ai-gateway xfx:openrouter openrouter", XFX_EXPERT_ALL)),
    RouteCase(name: "no OpenCodeGo", off: [.OpenCodeGo], expected: ladder("codex vercel-ai-gateway openrouter", "vercel-ai-gateway openrouter")),
    RouteCase(name: "no Token Pass", off: [.VercelTokenPass, .XfxWorker], expected: ladder("fx:opencode-go codex opencode-go openrouter", "opencode-go openrouter")),
    RouteCase(name: "no fx-worker", off: [.VercelTokenPass, .FxWorker, .XfxWorker], expected: GO_LADDER),
    RouteCase(name: "no FX runtime", off: [.VercelTokenPass, .Fx, .XfxWorker], expected: GO_LADDER),
    RouteCase(name: "no native OpenCode", off: [.VercelTokenPass, .FxWorker, .OpenCode, .XfxWorker], expected: GO_LADDER),
    RouteCase(name: "no OpenCode Go", off: [.VercelTokenPass, .OpenCodeGo], expected: ladder("codex openrouter", "openrouter")),
    RouteCase(name: "no OpenRouter", off: [.VercelTokenPass, .FxWorker, .OpenRouter, .XfxWorker], expected: ladder("codex opencode-go", "opencode-go")),
    RouteCase(name: "no Pi or Codex", off: [.VercelTokenPass, .FxWorker, .Pi, .Codex, .XfxWorker], expected: ladder("", "")),
    RouteCase(name: "no Codex", off: [.VercelTokenPass, .FxWorker, .Codex, .XfxWorker], expected: ladder("opencode-go openrouter", "opencode-go openrouter")),
    RouteCase(name: "no Codex bridge worker", off: [.VercelTokenPass, .FxWorker, .CodexBridgeWorker, .XfxWorker], expected: ladder("opencode-go openrouter", "opencode-go openrouter")),
    RouteCase(name: "Token Pass before OpenRouter", off: [.FxWorker, .CodexBridgeWorker, .XfxWorker], expected: ladder("opencode-go vercel-ai-gateway openrouter", "opencode-go vercel-ai-gateway openrouter")),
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

proc expert_xfx_routes() -> Result[Unit, Error] {
  let shipped = shipped_policy()?
  let committed = json.decode(fp"{source}/tools/policy/policy.generated.json".read_text()?)?
  xsh_test.expect(at(committed, ["harnesses", "pi-codex-api"]) == true, "the shipped direct API switch changed")?
  let pi_go = data.PiPin(providerID: .GoProvider, id: "deepseek-v4.1-flash", variant: .Max)
  let pi_gateway = data.PiPin(providerID: .GatewayProvider, id: data.CHECKPOINT, variant: .Max)
  let pi_openrouter = data.PiPin(providerID: .OpenRouterProvider, id: data.CHECKPOINT, variant: .Max)
  let pi_direct = data.PiPin(providerID: .DirectApiProvider, id: "gpt-6.3-astra", variant: .Medium)
  let pi_only = [data.PiRoute(pi_go), data.PiRoute(pi_gateway), data.PiRoute(pi_openrouter)]
  # The shipped switches retire the Pi, Codex and FX routes and admit the XFX worker routes; the direct API route
  # (its own pi-codex-api switch) stays first.
  xsh_test.expect(shipped.routes["expert"] == [data.PiRoute(pi_direct),
    data.XfxRoute(data.XfxPin(provider: .XfxGo, model: "deepseek-v4.1-flash", effort: .Max, runtimeVersion: "0.0.21")),
    data.XfxRoute(data.XfxPin(provider: .XfxGateway, model: data.CHECKPOINT, effort: .Max, runtimeVersion: "0.0.21")),
    data.XfxRoute(data.XfxPin(provider: .XfxOpenRouter, model: data.CHECKPOINT, effort: .Max, runtimeVersion: "0.0.21"))],
    "the shipped expert routes changed")?
  same_json("committed expert routes", at(committed, ["rootRoutes", "expert"]), json.decode(r"""
[{"executor":"pi","providerID":"openai","model":"gpt-6.3-astra","effort":"medium"},
 {"executor":"xfx","provider":"opencode-go","model":"deepseek-v4.1-flash","effort":"max","runtimeVersion":"0.0.21"},
 {"executor":"xfx","provider":"gateway","model":"deepseek/deepseek-v4.1-flash-1214","effort":"max","runtimeVersion":"0.0.21"},
 {"executor":"xfx","provider":"openrouter","model":"deepseek/deepseek-v4.1-flash-1214","effort":"max","runtimeVersion":"0.0.21"}]
""")?)?
  let go = data.XfxPin(provider: .XfxGo, model: "deepseek-v4.1-flash", effort: .Max, runtimeVersion: "0.0.21")
  let gateway = data.XfxPin(provider: .XfxGateway, model: data.CHECKPOINT, effort: .Max, runtimeVersion: "0.0.21")
  let openrouter = data.XfxPin(provider: .XfxOpenRouter, model: data.CHECKPOINT, effort: .Max, runtimeVersion: "0.0.21")
  let on = fixture.without([.DirectApi])
  let expected = [data.XfxRoute(go), data.XfxRoute(gateway), data.PiRoute(pi_go), data.PiRoute(pi_gateway), data.XfxRoute(openrouter), data.PiRoute(pi_openrouter)]
  xsh_test.expect(on.routes["expert"] == expected, "the opt-in expert XFX routes changed")?
  for route in on.routes["expert"] {
    if let .XfxRoute(pin) = route {
      xsh_test.same("expert XFX effort", f"{pin.effort}", "max")?
      xsh_test.same("expert XFX runtime", pin.runtimeVersion, data.XFX_WORKER_RUNTIME_VERSION)?
    }
  }
  xsh_test.expect([route for route in on.routes["expert"] if is_subscription_route(route)] == [], "the expert tier admits the XFX subscription route")?
  let no_tp = fixture.without([.VercelTokenPass, .DirectApi])
  xsh_test.expect(no_tp.routes["expert"] == [data.XfxRoute(go), data.PiRoute(pi_go), data.XfxRoute(openrouter), data.PiRoute(pi_openrouter)], "vercel-token-pass off did not remove the exact expert gateway routes")?
  let no_or = fixture.without([.OpenRouter, .DirectApi])
  xsh_test.expect(no_or.routes["expert"] == [data.XfxRoute(go), data.XfxRoute(gateway), data.PiRoute(pi_go), data.PiRoute(pi_gateway)], "openrouter off did not remove the exact expert OpenRouter routes")?
  let base_switches: List[data.Switch] = [.XfxWorker, .Xfx, .OpenCodeGo]
  for id in base_switches {
    let off = fixture.without([id, .DirectApi])
    let want = if id == .OpenCodeGo { [data.PiRoute(pi_gateway), data.PiRoute(pi_openrouter)] } else { pi_only }
    xsh_test.expect(off.routes["expert"] == want, f"expert admits XFX with {id} off")?
  }
  Ok()
}

proc routes_are_exact() -> Result[Unit, Error] {
  let policy = fixture.enabled()
  let ladders = [
    LadderCase(tier: "scout", go: .Low, codex: "gpt-6-luna", codex_effort: .Medium, paid: .Off, xfxRoute: .Low),
    LadderCase(tier: "mechanic", go: .High, codex: "gpt-6-luna", codex_effort: .High, paid: .Low, xfxRoute: .High),
    LadderCase(tier: "worker", go: .High, codex: "gpt-6.1-terra", codex_effort: .High, paid: .High, xfxRoute: .Max),
  ]
  for item in ladders {
    let subscription = data.XfxPin(provider: .XfxSubscriptionProvider, model: data.XFX_SUBSCRIPTION_MODEL, effort: data.XFX_SUBSCRIPTION_EFFORT, runtimeVersion: "0.0.21")
    let expected = [
      data.PiRoute(data.PiPin(providerID: .DirectApiProvider, id: item.codex, variant: item.codex_effort)),
      data.XfxRoute(data.XfxPin(provider: .XfxGo, model: "deepseek-v4.1-flash", effort: item.go, runtimeVersion: "0.0.21")),
      data.XfxRoute(data.XfxPin(provider: .XfxGateway, model: data.CHECKPOINT, effort: item.xfxRoute, runtimeVersion: "0.0.21")),
      data.XfxRoute(subscription),
      data.FxRoute(data.FxPin(provider: .FxGo, model: "deepseek-v4.1-flash", effort: item.go, runtimeVersion: "0.0.21")),
      data.FxRoute(data.FxPin(provider: .FxGateway, model: "deepseek/deepseek-v4.1-flash-1214", effort: item.go, runtimeVersion: "0.0.21")),
      data.CodexRoute(data.ModelPin(model: item.codex, effort: item.codex_effort)),
      data.PiRoute(data.PiPin(providerID: .GoProvider, id: "deepseek-v4.1-flash", variant: item.go)),
      data.PiRoute(data.PiPin(providerID: .GatewayProvider, id: "deepseek/deepseek-v4.1-flash-1214", variant: item.paid)),
      data.XfxRoute(data.XfxPin(provider: .XfxOpenRouter, model: data.CHECKPOINT, effort: item.xfxRoute, runtimeVersion: "0.0.21")),
      data.PiRoute(data.PiPin(providerID: .OpenRouterProvider, id: "deepseek/deepseek-v4.1-flash-1214", variant: item.paid)),
    ]
    xsh_test.expect(policy.routes[item.tier] == expected, f"{item.tier} routes changed")?
  }
  exact("expert", policy, ["rootRoutes", "expert"], r"""
[{"executor":"pi","providerID":"openai","model":"gpt-6.3-astra","effort":"medium"},
 {"executor":"xfx","provider":"opencode-go","model":"deepseek-v4.1-flash","effort":"max","runtimeVersion":"0.0.21"},
 {"executor":"xfx","provider":"gateway","model":"deepseek/deepseek-v4.1-flash-1214","effort":"max","runtimeVersion":"0.0.21"},
 {"executor":"pi","providerID":"opencode-go","model":"deepseek-v4.1-flash","effort":"max"},
 {"executor":"pi","providerID":"vercel-ai-gateway","model":"deepseek/deepseek-v4.1-flash-1214","effort":"max"},
 {"executor":"xfx","provider":"openrouter","model":"deepseek/deepseek-v4.1-flash-1214","effort":"max","runtimeVersion":"0.0.21"},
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
 "stencil":{"profileName":"stencil","protocol":"openai-chat-completions","baseUrl":"http://127.0.0.1:0/v1"},
 "subscription":{"profileName":"subscription","protocol":"openai-responses","baseUrl":"http://127.0.0.1:0/v1"}}
""")?
  xsh_test.same("XFX runtime", policy.pins.xfxWorker.runtimeVersion, data.XFX_WORKER_RUNTIME_VERSION)
}

proc xfx_subscription_route() -> Result[Unit, Error] {
  let shipped = shipped_policy()?
  xsh_test.expect(!data.on(shipped.switches, .XfxSubscription) and data.on(shipped.switches, .XfxWorker) and data.on(shipped.switches, .Xfx), "the shipped XFX switches changed")?
  for tier in data.TIERS {
    for route in shipped.routes[tier] {
      if let .XfxRoute(pin) = route { xsh_test.expect(f"{pin.provider}" != "subscription", f"{tier} has an XFX subscription route in the shipped default")? }
    }
    if tier in LOWER {
      # Pi, Codex and FX ship off; the direct API route and the XFX worker routes are admitted.
      xsh_test.same(f"shipped {tier}", [executor(route) for route in shipped.routes[tier]].join(" "), "openai xfx:opencode-go xfx:gateway xfx:openrouter")?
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
  for tier in LOWER {
    let subscription = [route for route in on.routes[tier] if is_subscription_route(route)]
    xsh_test.same_int(f"{tier} subscription routes", subscription.len(), 1)?
    if let .XfxRoute(pin) = subscription[0] {
      xsh_test.same(f"{tier} subscription model", pin.model, data.XFX_SUBSCRIPTION_MODEL)?
      xsh_test.same(f"{tier} subscription effort", f"{pin.effort}", f"{data.XFX_SUBSCRIPTION_EFFORT}")?
      xsh_test.same(f"{tier} subscription runtime", pin.runtimeVersion, data.XFX_WORKER_RUNTIME_VERSION)?
    }
  }
  let off = fixture.without([.XfxSubscription])
  for tier in data.TIERS {
    for route in off.routes[tier] {
      if let .XfxRoute(pin) = route { xsh_test.expect(pin.provider != .XfxSubscriptionProvider, f"{tier} still admits the subscription provider")? }
    }
  }
  let exported_on = fixture.document(on)?
  xsh_test.expect(at(exported_on, ["harnesses", "xfx-subscription"]) == true, "the export drops the enabled subscription switch")?
  let budgets = at(exported_on, ["xfxWorker", "subscription", "budgets"])
  same_json("budgets", budgets, {maxAgentSteps: 1000, wallMs: 14400000, maxToolCalls: 256, maxOutputTokens: 128000, maxAttempts: 2, maxContinuations: 2})?
  let exported_off = fixture.document(off)?
  xsh_test.expect(at(exported_off, ["harnesses", "xfx-subscription"]) == false, "the export keeps the disabled subscription switch")?
  for tier in LOWER {
    let subscription = [item for item in at(exported_off, ["rootRoutes", tier]).require(List[Any])? if at(item, ["provider"]) == "subscription"]
    xsh_test.expect(subscription == [], f"{tier} export still has a subscription route with the switch off")?
  }
  let base_switches: List[data.Switch] = [.Xfx, .XfxWorker, .OpenCodeGo, .SubagentBridge]
  for id in base_switches {
    for tier in LOWER {
      for route in fixture.without([id]).routes[tier] {
        if let .XfxRoute(pin) = route { xsh_test.expect(pin.provider != .XfxSubscriptionProvider, f"{tier} admits subscription with {id} off")? }
      }
    }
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
    "expert-xfx-routes-are-opt-in-and-gated" => expert_xfx_routes()
    "admitted-routes-carry-their-exact-pins" => routes_are_exact()
    "a-disabled-bridge-has-no-routes-and-keeps-native-pins" => bridge_off()
    "native-pins-are-exact" => native_pins()
    "god-is-native-and-never-a-bridge-tier" => god_stays_native()
    "banned-families-cover-every-effort-variant-only" => banned_families()
    "no-route-uses-a-banned-muse-or-antigravity-model" => admitted_models()
    "pi-models-and-tools-stay-narrow" => pi_scope()
    "fx-uses-the-go-connection-without-gateway-or-spark" => fx_connection()
    "antigravity-models-match-their-roles" => antigravity()
    "xfx-subscription-route-is-opt-in-and-bounded" => xfx_subscription_route()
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
