use policy_data as data
use policy_fixture as fixture
use xsh_test

type LadderCase = {tier: Str, go: data.Effort, codex: Str, codex_effort: data.Effort, paid: data.Effort}
type RouteCase = {name: Str, off: List[data.Switch], expected: Map[Str]}

const LOWER = ["scout", "mechanic", "worker"]
const GO_LADDER: Map[Str] = {scout: "opencode-go codex openrouter", mechanic: "opencode-go codex openrouter", worker: "opencode-go codex openrouter", expert: "opencode-go openrouter"}
const CASES = [
  "routes-follow-the-switches",
  "admitted-routes-carry-their-exact-pins",
  "a-disabled-bridge-has-no-routes-and-keeps-native-pins",
  "native-pins-are-exact",
  "god-is-native-and-never-a-bridge-tier",
  "banned-families-cover-every-effort-variant-only",
  "no-route-uses-a-banned-muse-or-antigravity-model",
  "pi-models-and-tools-stay-narrow",
  "fx-uses-the-go-connection-without-gateway-or-spark",
  "antigravity-models-match-their-roles",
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

pure members(names: List[Str]) -> Map[Bool] {
  {[name]: true for name in names}
}

proc exact(label: Str, policy: data.Policy, path: List[Any], expected: Str) -> Result[Unit, Error] {
  let got: Any = json.get(fixture.document(policy)?, path, null)
  let want: Any = json.decode(expected)?
  xsh_test.expect(got == want, f"{label}: {json.encode(got)?}")
}

proc routes_follow_switches() -> Result[Unit, Error] {
  let cases: List[RouteCase] = [
    RouteCase(name: "everything on", off: [], expected: ladder("xfx:opencode-go fx:opencode-go fx:gateway codex opencode-go vercel-ai-gateway openrouter", "opencode-go vercel-ai-gateway openrouter")),
    RouteCase(name: "no xfx-worker", off: [.XfxWorker], expected: ladder("fx:opencode-go fx:gateway codex opencode-go vercel-ai-gateway openrouter", "opencode-go vercel-ai-gateway openrouter")),
    RouteCase(name: "no xfx", off: [.Xfx], expected: ladder("fx:opencode-go fx:gateway codex opencode-go vercel-ai-gateway openrouter", "opencode-go vercel-ai-gateway openrouter")),
    RouteCase(name: "fx worker off but xfx on", off: [.VercelTokenPass, .FxWorker], expected: ladder("xfx:opencode-go codex opencode-go openrouter", "opencode-go openrouter")),
    
    RouteCase(name: "fx off xfx on without token pass", off: [.VercelTokenPass, .Fx], expected: ladder("xfx:opencode-go codex opencode-go openrouter", "opencode-go openrouter")),
    RouteCase(name: "xfx on without OpenCode Go", off: [.OpenCodeGo], expected: ladder("vercel-ai-gateway codex openrouter", "vercel-ai-gateway openrouter")),
    RouteCase(name: "xfx on without bridge", off: [.SubagentBridge], expected: ladder("", "")),
    RouteCase(name: "no OpenCodeGo", off: [.OpenCodeGo], expected: ladder("vercel-ai-gateway codex openrouter", "vercel-ai-gateway openrouter")),
    RouteCase(name: "no Token Pass", off: [.VercelTokenPass, .XfxWorker], expected: ladder("fx:opencode-go codex opencode-go openrouter", "opencode-go openrouter")),
    RouteCase(name: "no fx-worker", off: [.VercelTokenPass, .FxWorker, .XfxWorker], expected: GO_LADDER),
    RouteCase(name: "no FX runtime", off: [.VercelTokenPass, .Fx, .XfxWorker], expected: GO_LADDER),
    RouteCase(name: "no native OpenCode", off: [.VercelTokenPass, .FxWorker, .OpenCode, .XfxWorker], expected: GO_LADDER),
    RouteCase(name: "no OpenCode Go", off: [.VercelTokenPass, .OpenCodeGo], expected: ladder("codex openrouter", "openrouter")),
    RouteCase(name: "no OpenRouter", off: [.VercelTokenPass, .FxWorker, .OpenRouter, .XfxWorker], expected: ladder("opencode-go codex", "opencode-go")),
    RouteCase(name: "no Pi or Codex", off: [.VercelTokenPass, .FxWorker, .Pi, .Codex, .XfxWorker], expected: ladder("", "")),
    RouteCase(name: "no Codex", off: [.VercelTokenPass, .FxWorker, .Codex, .XfxWorker], expected: ladder("opencode-go openrouter", "opencode-go openrouter")),
    RouteCase(name: "no Codex bridge worker", off: [.VercelTokenPass, .FxWorker, .CodexBridgeWorker, .XfxWorker], expected: ladder("opencode-go openrouter", "opencode-go openrouter")),
    RouteCase(name: "Token Pass before OpenRouter", off: [.FxWorker, .CodexBridgeWorker, .XfxWorker], expected: ladder("opencode-go vercel-ai-gateway openrouter", "opencode-go vercel-ai-gateway openrouter")),
    RouteCase(name: "only Token Pass", off: [.OpenCodeGo, .OpenRouter, .CodexBridgeWorker], expected: ladder("vercel-ai-gateway", "vercel-ai-gateway")),
    RouteCase(name: "no bridge", off: [.SubagentBridge], expected: ladder("", "")),
  ]
  for item in cases {
    let policy = fixture.without(item.off)
    xsh_test.expect(members(policy.routes.keys()) == members(data.TIERS), f"{item.name}: the routed tiers changed")?
    for tier in data.TIERS {
      xsh_test.same(f"{item.name}, {tier}", [executor(route) for route in policy.routes[tier]].join(" "), item.expected[tier])?
    }
  }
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
      data.XfxRoute(data.XfxPin(provider: .XfxGo, model: "deepseek-v4.1-flash", effort: item.go, runtimeVersion: "0.0.21")),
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
[{"executor":"pi","providerID":"opencode-go","model":"deepseek-v4.1-flash","effort":"max"},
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
 "worker":{"provider":"opencode-go","model":"deepseek-v4.1-flash","effort":"high","runtimeVersion":"0.0.21"}}
""")?
  xsh_test.same("XFX runtime", policy.pins.xfxWorker.runtimeVersion, data.XFX_WORKER_RUNTIME_VERSION)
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
    let tables: List[List[Str]] = [policy.routes.keys(), policy.pins.opencode.models.keys(), policy.pins.nativePi.goModels.keys(),
      policy.pins.devinNative.keys(), policy.pins.copilotNative.keys(), policy.pins.antigravityDirect.tiers.keys()]
    for names in tables { xsh_test.expect("god" not in names, f"god is in {names.join(" ")}")? }
    for tier in data.TIERS {
      for route in policy.routes[tier] { xsh_test.expect(model_of(route) != god, f"{tier} is routed to {god}")? }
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
    "admitted-routes-carry-their-exact-pins" => routes_are_exact()
    "a-disabled-bridge-has-no-routes-and-keeps-native-pins" => bridge_off()
    "native-pins-are-exact" => native_pins()
    "god-is-native-and-never-a-bridge-tier" => god_stays_native()
    "banned-families-cover-every-effort-variant-only" => banned_families()
    "no-route-uses-a-banned-muse-or-antigravity-model" => admitted_models()
    "pi-models-and-tools-stay-narrow" => pi_scope()
    "fx-uses-the-go-connection-without-gateway-or-spark" => fx_connection()
    "antigravity-models-match-their-roles" => antigravity()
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
