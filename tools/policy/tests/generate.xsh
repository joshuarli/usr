use capabilities as caps
use contract_rules
use generate_core
use policy_cli
use policy_data as data
use policy_fixture as fixture
use policy_text
use xfx_profiles
use xsh_test

type Fixture = {root: Path, paths: List[Str]}
type Dimension = {name: Str, changes: List[List[Any]], rejects: Str?}
type HarnessText = {id: data.Switch, pattern: Regex}

const PI_SETTINGS = "dotfiles/base/.pi/agent/settings.json"
const PI_TEMPLATE = "tools/policy/templates/pi-settings.json"
const MODELS = "dotfiles/base/.pi/agent/models.json"
const MODELS_TEMPLATE = "tools/policy/templates/pi-models.json"
const OPENCODE = "dotfiles/base/.config/opencode/opencode.json"
const FX_SETTINGS = "tools/sync/fx-settings.json"
const XFX_GOLDEN = "tools/policy/tests/fixtures/xfx-settings-generate.json"
const XFX_HOOKS = "tools/policy/tests/fixtures/xfx-hooks-trust.json"
const XFX_GO_PROFILES = ["scout", "mechanic", "worker", "expert", "interactive"]
const XFX_ROUTE_PROFILES = ["gateway", "openrouter", "stencil", "subscription"]
const XFX_DIRECT_PROFILES = ["openai"]
const XFX_PROFILES = [@XFX_GO_PROFILES, @XFX_ROUTE_PROFILES, @XFX_DIRECT_PROFILES]
const XFX_HOOK_EVENTS = ["PreToolUse", "PostToolUse", "UserPromptSubmit", "SessionStart", "Stop"]
const XFX_HOOK_COUNTS: Map[Int] = {PreToolUse: 1, PostToolUse: 3, UserPromptSubmit: 1, SessionStart: 1, Stop: 2}
type XfxHookCase = {event: Str, index: Int, matcher: Str, argv: Str, timeout: Int, command: Str, payload: Str, output: Str}
const XFX_HOOK_CASES: List[XfxHookCase] = [
  XfxHookCase(event: "PreToolUse", index: 0, matcher: "shell", argv: "shellrule", timeout: 5,
    command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" shellrule; exec true",
    payload: "{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"shell\",\"tool_input\":{\"action\":\"run\",\"command\":\"git reset --hard HEAD\"},\"tool_use_id\":\"t1\",\"cwd\":\"/tmp\",\"session_id\":\"s1\"}",
    output: "\"permissionDecision\":\"deny\""),
  XfxHookCase(event: "PostToolUse", index: 0, matcher: "shell|edit_file|write_file", argv: "disk", timeout: 5,
    command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" disk; exec \"$HOME/.local/bin/agent-disk-pressure\" hook",
    payload: "{\"hook_event_name\":\"PostToolUse\",\"tool_name\":\"shell\",\"tool_input\":{\"action\":\"run\",\"command\":\"ls\"},\"tool_use_id\":\"t2\",\"tool_response\":{\"text\":\"ok\",\"success\":true},\"cwd\":\"/tmp\",\"session_id\":\"s1\"}",
    output: ""),
  XfxHookCase(event: "PostToolUse", index: 1, matcher: "edit_file|write_file", argv: "standards", timeout: 5,
    command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" standards; exec \"$HOME/.local/bin/standards\" hook",
    payload: "{\"hook_event_name\":\"PostToolUse\",\"tool_name\":\"edit_file\",\"tool_input\":{\"path\":\"a.txt\"},\"tool_use_id\":\"t3\",\"tool_response\":{\"text\":\"ok\",\"success\":true},\"cwd\":\"/tmp\",\"session_id\":\"s1\"}",
    output: "\"additionalContext\":\"standards fixture\""),
  XfxHookCase(event: "PostToolUse", index: 2, matcher: "", argv: "mail PostToolUse", timeout: 10,
    command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" mail PostToolUse; exec agent-mail hook PostToolUse",
    payload: "{\"hook_event_name\":\"PostToolUse\",\"tool_name\":\"read_file\",\"tool_input\":{\"path\":\"a.txt\"},\"tool_use_id\":\"t4\",\"tool_response\":{\"text\":\"ok\",\"success\":true},\"cwd\":\"/tmp\",\"session_id\":\"s1\"}",
    output: "\"hookEventName\":\"PostToolUse\",\"additionalContext\":\"mail fixture\""),
  XfxHookCase(event: "UserPromptSubmit", index: 0, matcher: "", argv: "mail UserPromptSubmit", timeout: 10,
    command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" mail UserPromptSubmit; exec agent-mail hook UserPromptSubmit",
    payload: "{\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"check mail\",\"cwd\":\"/tmp\",\"session_id\":\"s1\"}",
    output: "\"hookEventName\":\"UserPromptSubmit\",\"additionalContext\":\"mail fixture\""),
  XfxHookCase(event: "SessionStart", index: 0, matcher: "", argv: "disk", timeout: 5,
    command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" disk; exec \"$HOME/.local/bin/agent-disk-pressure\" hook",
    payload: "{\"hook_event_name\":\"SessionStart\",\"source\":\"startup\",\"cwd\":\"/tmp\",\"session_id\":\"s1\"}",
    output: ""),
  XfxHookCase(event: "Stop", index: 0, matcher: "", argv: "mail Stop", timeout: 10,
    command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" mail Stop; exec agent-mail hook Stop",
    payload: "{\"hook_event_name\":\"Stop\",\"stop_hook_active\":false,\"last_assistant_message\":\"done\",\"cwd\":\"/tmp\",\"session_id\":\"s1\"}",
    output: "\"hookEventName\":\"Stop\",\"additionalContext\":\"mail fixture\""),
  XfxHookCase(event: "Stop", index: 1, matcher: "", argv: "hook", timeout: 10,
    command: "h=\"$HOME/.local/bin/agent-goal\"; [ -x \"$h\" ] && exec \"$h\" hook; exec true",
    payload: "{\"hook_event_name\":\"Stop\",\"stop_hook_active\":false,\"last_assistant_message\":\"done\",\"usage\":{\"input_tokens\":1,\"output_tokens\":1,\"total_tokens\":2},\"cwd\":\"/tmp\",\"session_id\":\"s1\"}",
    output: "\"decision\":\"block\""),
]
const LOWER = ["scout", "mechanic", "worker"]
const HISTORY = "dotfiles/base/.agents/skills/resume-session/references/locate.md"
const CONTEXT = ["dotfiles/base/.agents/instructions/AGENTS.md", "dotfiles/base/.agents/instructions/lean.md",
  fixture.SKILL_PATH, "dotfiles/base/.agents/skills/resume-session/SKILL.md"]
const CASES = [
  "a-root-route-pin-reaches-the-readme-and-json-export-only",
  "writer-lane-publication-renders-in-native-and-bridge-contracts",
  "higher-effort-is-allowed-only-on-a-weaker-child-model",
  "the-pi-interactive-default-is-the-go-high-profile",
  "the-pi-models-overlay-is-pinned-and-holds-no-credentials",
  "malformed-pi-models-overlays-are-refused",
  "fx-settings-and-profiles-derive-from-the-go-pins",
  "the-fx-worker-route-comes-first-with-its-pinned-runtime",
  "xfx-worker-adds-no-bridge-routes",
  "xfx-settings-and-profiles-match-the-typed-policy",
  "check-mode-reports-stale-content-and-writes-nothing",
  "generation-preserves-authored-prose-and-settings",
  "opencode-failover-agents-mirror-their-tier",
  "markers-validate-before-any-output-is-written",
  "malformed-template-blocks-are-rejected",
  "input-changes-after-planning-stop-every-write",
  "a-concurrent-template-edit-stops-every-write",
  "retired-roles-must-be-removed-explicitly",
  "malformed-ownership-snapshots-are-refused",
  "provider-qualified-prohibited-models-are-refused",
  "prohibited-claude-aliases-are-refused",
  "codex-native-pins-render-in-both-bridge-states",
  "codex-native-and-fallback-pins-cannot-drift",
  "every-policy-dimension-reaches-an-output-or-is-refused",
  "a-disabled-harness-leaves-shared-instructions-and-returns",
  "disabled-harnesses-stay-documented-for-recovery",
  "every-harness-can-be-disabled",
  "disabled-pi-providers-leave-no-dangling-settings",
  "native-writer-profiles-keep-their-scope-guard",
  "native-parents-keep-direct-scope-checks",
  "devin-modes-stay-native",
  "contracts-render-the-shared-rules-from-one-source",
  "lean-budget-includes-bootstrap-before-writing",
  "coordinator-lanes-follow-the-antigravity-and-codex-switches",
  "generated-destinations-stay-inside-the-checkout",
  "every-capability-covers-every-harness-with-an-existing-check",
  "capability-tables-show-every-harness-and-check",
]

let source = p".".resolve()?

proc render(f: Fixture, policy: data.Policy) -> Result[List[generate_core.Output], Error] {
  generate_core.render_outputs(f.root, policy)
}

proc rendered(f: Fixture, policy: data.Policy, path: Str) -> Result[Str, Error] {
  fixture.content(render(f, policy)?, path)
}

proc write_all(f: Fixture, policy: data.Policy) -> Result[List[Str], Error] {
  generate_core.write_outputs(f.root, render(f, policy)?)
}

proc read(f: Fixture, path: Str) -> Result[Str, Error] {
  fp"{f.root}/{path}".read_text()
}

proc save(f: Fixture, path: Str, text: Str) -> Result[Unit, Error] {
  fp"{f.root}/{path}".write(text)?
  Ok()
}

proc save_json(f: Fixture, path: Str, value: Any) -> Result[Unit, Error] {
  save(f, path, json.encode(value, pretty: true)? + "\n")
}

proc replaced(f: Fixture, path: Str, old: Str, new: Str) -> Result[Unit, Error] {
  let text = read(f, path)?
  xsh_test.has(path, text, old)?
  save(f, path, text.replace(old, with: new))
}

proc stamps(f: Fixture) -> Result[List[Int], Error] {
  Ok([fs.stat(fp"{f.root}/{path}")?.mtime_ns for path in f.paths])
}

pure bridge_state(on: Bool) -> data.Policy {
  if on { fixture.enabled() } else { fixture.without([.SubagentBridge]) }
}

pure at(value: Any, path: List[Any]) -> Any {
  json.get(value, path, null)
}

proc same_json(label: Str, got: Any, want: Any) -> Result[Unit, Error] {
  xsh_test.expect(got == want, f"{label}: expected {json.encode(want)?}, got {json.encode(got)?}")
}

proc no_change(label: Str, f: Fixture, policy: data.Policy) -> Result[Unit, Error] {
  let paths = write_all(f, policy)?
  xsh_test.expect(paths == [], f"{label}: rewrote {paths.join(", ")}")
}

pure first_included_model(policy: data.Policy, tier: Str, model: Str) -> data.Policy {
  let index = if policy.routes[tier][0] == data.PiRoute(data.direct_api_pin(tier)) { 1 } else { 0 }
  let changed = match policy.routes[tier][index] {
    data.FxRoute(pin) => data.FxRoute({...pin, model: model})
    data.CodexRoute(pin) => data.CodexRoute({...pin, model: model})
    data.PiRoute(pin) => data.PiRoute({...pin, id: model})
  }
  {...policy, routes: {...policy.routes, [tier]: [@policy.routes[tier][..index], changed, @policy.routes[tier][index + 1..]]}}
}

proc root_route_pin(f: Fixture) -> Result[Unit, Error] {
  let policy = first_included_model(fixture.enabled(), "worker", "fixture-worker-model")
  let changed = generate_core.changed(render(f, policy)?)
  xsh_test.expect([output.path for output in changed] == [fixture.JSON_PATH, fixture.BRIDGE_README], "a route pin changed other outputs")?
  xsh_test.has("table", fixture.content(changed, fixture.BRIDGE_README)?, "| FX `opencode-go/fixture-worker-model` (`high`, runtime `0.0.21`);")?
  let exported = json.decode(fixture.content(changed, fixture.JSON_PATH)?)?
  same_json("route", at(exported, ["rootRoutes", "worker", 1, "model"]), "fixture-worker-model")?
  same_json("nativePi", at(exported, ["nativePi"]), at(fixture.document(fixture.enabled())?, ["nativePi"]))?
  xsh_test.expect(write_all(f, policy)? == [output.path for output in changed], "write reported other paths")?
  let before = stamps(f)?
  no_change("second write", f, policy)?
  xsh_test.expect(stamps(f)? == before, "an idempotent write touched a file")
}

proc writer_lane_publication(f: Fixture) -> Result[Unit, Error] {
  for bridge in [false, true] {
    let skill = rendered(f, bridge_state(bridge), fixture.SKILL_PATH)?
    for name in if bridge { ["native-scope", "bridge"] } else { ["native-scope"] } {
      let text = fixture.block(skill, name)?
      xsh_test.has(name, text, "must push the reviewed lane branch before terminal handoff")?
      xsh_test.has(name, text, "force-push")?
      xsh_test.lacks(name, text, "switch branches or push")?
    }
  }
}

proc child_effort(f: Fixture) -> Result[Unit, Error] {
  for bridge in [false, true] {
    let text = fixture.block(rendered(f, bridge_state(bridge), fixture.SKILL_PATH)?, "pin-check")?
    for part in [policy_text.CHILD_CEILING, "Never launch a stronger model", "A weaker model may use higher reasoning effort",
                 "On the same model, cap reasoning effort at the parent's level"] { xsh_test.has(f"bridge {bridge}", text, part)? }
    xsh_test.lacks(f"bridge {bridge}", text, "no higher reasoning effort than this session")?
  }
}

proc pi_interactive_default() -> Result[Unit, Error] {
  for path in [PI_TEMPLATE, PI_SETTINGS] {
    let settings = json.decode(fp"{source}/{path}".read_text()?)?
    same_json(path, at(settings, ["defaultProvider"]), "opencode-go")?
    same_json(path, at(settings, ["defaultModel"]), "deepseek-v4.1-flash")?
    same_json(path, at(settings, ["defaultThinkingLevel"]), "high")?
  }
}

proc pi_models_overlay(f: Fixture) -> Result[Unit, Error] {
  let outputs = render(f, fixture.enabled())?
  let text = fixture.content(outputs, MODELS)?
  xsh_test.same("overlay", text, fixture.content(outputs, MODELS_TEMPLATE)?)?
  same_json("overlay", json.decode(text)?, {
    "$schema": "https://pi.dev/schemas/models.schema.json",
    providers: {
      "opencode-go": {models: [{
        id: "muse-ember-1.1", name: "Muse Ember 1.1", api: "openai-responses", baseUrl: "https://opencode.ai/inference/go/openai/v1",
        reasoning: true, input: ["text", "image"], cost: {input: 0.07, output: 0.35, cacheRead: 0.002, cacheWrite: 0},
        contextWindow: 1048576, maxTokens: 270000,
        thinkingLevelMap: {off: null, minimal: "minimal", low: "low", medium: "medium", high: "high", xhigh: "xhigh", max: "max"},
      }]},
      "vercel-ai-gateway": {models: [{
        id: "deepseek/deepseek-v4.1-flash-1214", name: "DeepSeek V4.1 Flash 1214", api: "anthropic-messages",
        reasoning: true, input: ["text", "image"], cost: {input: 0, output: 0, cacheRead: 0, cacheWrite: 0},
        contextWindow: 1048576, maxTokens: 262144,
        thinkingLevelMap: {off: "none", minimal: null, low: "low", medium: null, high: "high", xhigh: null, max: "max"},
        compat: {allowEmptySignature: true},
      }]},
    },
  })?
  xsh_test.expect(!rx"apiKey|headers|sk-[A-Za-z0-9]|-free".matches(text), "the overlay names a credential or a free model")?
  no_change("overlay", f, fixture.enabled())
}

proc malformed_overlays(f: Fixture) -> Result[Unit, Error] {
  let valid = json.decode(read(f, MODELS_TEMPLATE)?)?
  let go: List[Any] = ["providers", "opencode-go"]
  let model: List[Any] = [@go, "models", 0]
  let gateway: List[Any] = ["providers", "vercel-ai-gateway", "models", 0]
  let free = {input: 0, output: 0, cacheRead: 0, cacheWrite: 0}
  let limit = at(valid, [@model, "contextWindow"])
  let scenarios: Map[Any] = {
    "provider credentials": json.set(valid, [@go, "apiKey"], "fixture-only")?,
    "provider base URL": json.set(valid, [@go, "baseUrl"], "https://gateway.example/v1")?,
    "model credentials": json.set(valid, [@model, "apiKey"], "sk-fixture")?,
    "model headers": json.set(valid, [@model, "headers"], {Authorization: "Bearer fixture"})?,
    "unexpected provider": json.set(valid, ["providers", "opencode"], {models: []})?,
    "missing gateway provider": json.remove(valid, ["providers", "vercel-ai-gateway"])?,
    "unexpected model": json.set(valid, [@model, "id"], "muse-ember-1.1-free")?,
    "wrong API": json.set(valid, [@model, "api"], "openai-completions")?,
    "wrong base URL": json.set(valid, [@model, "baseUrl"], "https://gateway.example/v1")?,
    "zero cost": json.set(valid, [@model, "cost"], free)?,
    "invalid input": json.set(valid, [@model, "input"], ["text"])?,
    "invalid limits": json.set(valid, [@model, "maxTokens"], limit)?,
    "missing field": json.remove(valid, [@model, "maxTokens"])?,
    "extra field": json.set(valid, [@model, "compat"], {sessionAffinityFormat: "openai-nosession"})?,
    "hidden supported effort": json.set(valid, [@model, "thinkingLevelMap", "max"], null)?,
    "gateway base URL override": json.set(valid, [@gateway, "baseUrl"], "https://gateway.example/v1")?,
    "gateway wrong checkpoint": json.set(valid, [@gateway, "id"], "deepseek/deepseek-v4.1-flash-1017")?,
    "gateway wrong API": json.set(valid, [@gateway, "api"], "openai-completions")?,
    "gateway paid cost": json.set(valid, [@gateway, "cost"], {input: 0.3, output: 1.2, cacheRead: 0.007, cacheWrite: 0})?,
    "gateway unsupported effort": json.set(valid, [@gateway, "thinkingLevelMap", "medium"], "medium")?,
    "gateway missing compat": json.remove(valid, [@gateway, "compat"])?,
  }
  let before = read(f, MODELS)?
  for name in scenarios.keys() {
    save_json(f, MODELS_TEMPLATE, scenarios[name])?
    fixture.refused(name, render(f, fixture.enabled()), "Invalid Pi models overlay")?
    xsh_test.same(name, read(f, MODELS)?, before)?
  }
}

proc fx_projection(f: Fixture) -> Result[Unit, Error] {
  let policy = fixture.enabled()
  let fx = policy.pins.fx
  let outputs = render(f, policy)?
  let text = fixture.content(outputs, FX_SETTINGS)?
  let settings = json.decode(text)?.require(Map[Any])?
  same_json("providers", json.decode(json.encode(settings["providers"])?)?, {"opencode-go": {
    protocol: "openai-chat-completions", base_url: "https://opencode.ai/inference/go/openai/v1",
    auth: {type: "command", command: fx.authCommand},
    model_metadata: {"deepseek-v4.1-flash": {
      context_window: 1000000, max_output_tokens: 384000, supports_tool_use: true, supports_vision: true,
      reasoning_efforts: {
        low: {thinking: {type: "enabled"}, reasoning_effort: "low"},
        high: {thinking: {type: "enabled"}, reasoning_effort: "high"},
        max: {thinking: {type: "enabled"}, reasoning_effort: "max"},
      },
    }},
  }})?
  let expected: Map[Any] = {provider: "opencode-go", models: {"opencode-go": "deepseek-v4.1-flash"}, effort: "high",
    permission_mode: "auto", auto_upgrade: false, session_titles: false, context: true}
  for name in expected.keys() { same_json(name, settings[name], expected[name])? }
  xsh_test.expect("credential_source" not in settings and "review_model" not in settings, "FX settings hold a credential source or review model")?
  for name in ["providers", "models"] {
    xsh_test.expect(!rx"(?i)gateway|spark|openrouter".matches(json.encode(settings[name])?), f"{name} names another provider")?
  }
  xsh_test.expect(!rx"sk-[A-Za-z0-9]".matches(text), "FX settings hold a key")?
  let profiles = [output.path for output in outputs if output.path.starts_with("dotfiles/base/.fx/agents/")]
  xsh_test.expect(profiles == [f"dotfiles/base/.fx/agents/{tier}/profile.json" for tier in ["expert", "mechanic", "scout", "worker"]], f"profiles: {profiles.join(", ")}")?
  for tier in data.TIERS {
    let body = fixture.content(outputs, f"dotfiles/base/.fx/agents/{tier}/profile.json")?
    let pin = policy.pins.nativePi.goModels[tier]
    same_json(tier, json.decode(body)?, {description: fx.profiles[tier].description, model: pin.id, effort: f"{pin.variant}",
      tools: fx.profiles[tier].tools, mcp_servers: []})?
    let tools = fx.profiles[tier].tools
    xsh_test.expect("toolbox" in tools, f"{tier} has no toolbox")?
    for tool in ["shell", "edit_file", "write_file"] { xsh_test.expect((tool in tools) == (tier != "scout"), f"{tier} {tool}")? }
    xsh_test.expect(!rx"(?i)gateway|spark|openrouter".matches(body), f"{tier} names another provider")?
  }
  xsh_test.expect(!fx.openRouter.projected, "OpenRouter is projected to FX")?
  for constraint in ["provider connection", "zdr", "data_collection", "require_parameters", "allow_fallbacks", "max_price", "preflight"] {
    xsh_test.has("OpenRouter reason", fx.openRouter.reason, constraint)?
  }
}

pure executor(route: data.Route) -> Str {
  match route {
    data.CodexRoute(_) => "codex", data.FxRoute(_) => "fx", data.PiRoute(pin) => f"{pin.providerID}"
  }
}

proc fx_worker_route(f: Fixture) -> Result[Unit, Error] {
  let policy = fixture.without([.XfxWorker])
  let outputs = render(f, policy)?
  let readme = fixture.content(outputs, fixture.BRIDGE_README)?
  let exported = json.decode(fixture.content(outputs, fixture.JSON_PATH)?)?
  let efforts: Map[Str] = {scout: "low", mechanic: "high", worker: "high"}
  for tier in LOWER {
    let order = [executor(route) for route in policy.routes[tier]]
    xsh_test.expect(order == ["openai", "fx", "fx", "codex", "opencode-go", "vercel-ai-gateway", "openrouter"], f"{tier}: {order.join(", ")}")?
    same_json(tier, at(exported, ["rootRoutes", tier, 1]), {executor: "fx", provider: "opencode-go", model: "deepseek-v4.1-flash", effort: efforts[tier], runtimeVersion: "0.0.21"})?
    xsh_test.has(tier, readme, f"FX `opencode-go/deepseek-v4.1-flash` (`{efforts[tier]}`, runtime `0.0.21`)")?
    same_json(tier, at(exported, ["rootRoutes", tier, 2]), {executor: "fx", provider: "gateway", model: "deepseek/deepseek-v4.1-flash-1214", effort: efforts[tier], runtimeVersion: "0.0.21"})?
    xsh_test.has(tier, readme, f"FX `gateway/deepseek/deepseek-v4.1-flash-1214` (`{efforts[tier]}`, runtime `0.0.21`)")?
  }
  xsh_test.has("readme", readme, "The FX worker runtime adds FX routes to scout, mechanic and worker;")?
  xsh_test.expect([executor(route) for route in policy.routes["expert"]] == ["openai", "opencode-go", "vercel-ai-gateway", "openrouter"], "expert routes")?
  xsh_test.expect(at(exported, ["fxWorker", "targets"]) != null, "the export has no FX targets")?
  let off = rendered(f, fixture.without([.FxWorker, .XfxWorker]), fixture.BRIDGE_README)?
  xsh_test.lacks("disabled", off, "FX `")?
  xsh_test.lacks("disabled", off, "FX worker runtime adds")
}

proc xfx_worker_adds_no_bridge_routes(f: Fixture) -> Result[Unit, Error] {
  let policy = fixture.enabled()
  let outputs = render(f, policy)?
  let readme = fixture.content(outputs, fixture.BRIDGE_README)?
  let exported = fixture.content(outputs, fixture.JSON_PATH)?
  let document = json.decode(exported)?
  let efforts: Map[Str] = {scout: "low", mechanic: "high", worker: "high"}
  for tier in LOWER {
    let order = [executor(route) for route in policy.routes[tier]]
    xsh_test.expect(order == ["openai", "fx", "fx", "codex", "opencode-go", "vercel-ai-gateway", "openrouter"], f"{tier}: {order.join(", ")}")?
    same_json(tier, at(document, ["rootRoutes", tier, 1]), {executor: "fx", provider: "opencode-go", model: "deepseek-v4.1-flash", effort: efforts[tier], runtimeVersion: "0.0.21"})?
    xsh_test.has(tier, readme, f"FX `opencode-go/deepseek-v4.1-flash` (`{efforts[tier]}`, runtime `0.0.21`)")?
  }
  xsh_test.has("readme", readme, "The FX worker runtime adds FX routes to scout, mechanic and worker;")?
  xsh_test.lacks("readme", readme, "| XFX `")?
  xsh_test.lacks("readme", readme, "The opt-in XFX worker runtime adds")?
  xsh_test.lacks("export", exported, "\"executor\": \"xfx\"")?
  same_json("runtime", at(document, ["xfxWorker", "runtimeVersion"]), data.XFX_WORKER_RUNTIME_VERSION)?
  xsh_test.expect([executor(route) for route in policy.routes["expert"]] == ["openai", "opencode-go", "vercel-ai-gateway", "openrouter"], "expert routes")?
  same_json("expert Pi OpenCode Go", at(document, ["rootRoutes", "expert", 1]), {executor: "pi", providerID: "opencode-go", model: "deepseek-v4.1-flash", effort: "max"})?
  let offs: List[List[data.Switch]] = [[.XfxWorker], [.Xfx]]
  for off in offs {
    let disabled = render(f, fixture.without(off))?
    xsh_test.lacks(f"disabled {off[0]}", fixture.content(disabled, fixture.BRIDGE_README)?, "| XFX `")?
    xsh_test.lacks(f"disabled {off[0]}", fixture.content(disabled, fixture.JSON_PATH)?, "\"executor\": \"xfx\"")?
  }
  Ok()
}

proc xfx_binary(raw: Str, root: Path) -> Result[Path, Error] {
  let given = fp"{raw}".resolve()?
  let stat = match fs.stat(given, follow_symlinks: true) {
    Ok(found) => found
    Err(_) => { return Err(xsh_test.TestError.Failed(f"XFX_ARTIFACT is missing: {given}")) }
  }
  if stat.kind == "dir" { return Ok(given / "xfx") }
  if given.display().ends_with(".tar.xz") {
    let out = root / "xfx-artifact"
    out.mkdir(parents: true)?
    let ran = xsh_test.exec(["tar", "-xJf", given.display(), "-C", out.display()], root)?
    xsh_test.same_int(f"tar -xJf {given}: {ran.err}", ran.code, 0)?
    return Ok(out / "xfx")
  }
  Ok(given)
}

proc xfx_generated(binary: Path, policy: Path, endpoint: Str, name: Str) -> Result[Any, Error] {
  let tier = if name == "interactive" { "worker" } else { name }
  var argv = [binary.display(), "settings", "generate", "--tier", tier, "--policy", policy.display(), "--endpoint", endpoint, "--json"]
  if name == "interactive" { argv = argv.push("--interactive") }
  let ran = xsh_test.exec(argv, policy.parent(), limit: 30s)?
  xsh_test.same_int(f"xfx settings generate {name}: {ran.err}", ran.code, 0)?
  json.decode(ran.out.trim())?
}

proc xfx_hooks(f: Fixture) -> Result[Unit, Error] {
  let hooks = json.decode(xfx_profiles.hooks_json()?)?
  let table = json.get(hooks, ["hooks"], {}).require(Map[Any])?
  xsh_test.same("XFX hook events", ([name for name in table.keys()] |> sort).join(","), ([@XFX_HOOK_EVENTS] |> sort).join(","))?
  let golden = json.decode(fp"{source}/{XFX_HOOKS}".read_text()?)?
  xsh_test.has("XFX hook golden source", at(golden, ["recorded_from"]).require(Str)?, "1ed6d7d")?
  let trust = json.decode(xfx_profiles.hooks_trust(f.root)?)?
  xsh_test.same_int("XFX hook trust version", at(trust, ["version"]).require(Int)?, 1)?
  xsh_test.same("XFX hook trust path", at(trust, ["approved", 0, "path"]).require(Str)?, f"{f.root}/hooks.json")?
  xsh_test.same("XFX hook trust digest", at(trust, ["approved", 0, "hooks_sha256"]).require(Str)?, at(golden, ["hooks_sha256"]).require(Str)?)?
  let bin = f.root / ".local/bin"
  bin.mkdir(parents: true)?
  let recorded = f.root / "hook-log.txt"
  let body = "#!/bin/sh\ninput=$(cat)\nprintf '%s|%s\\n' \"$*\" \"$input\" >> '" + recorded.display() + "'\n" +
    "case \"$1\" in\n" +
    "  shellrule) printf '{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"fixture\"}}\\n' ;;\n" +
    "  standards) printf '{\"hookSpecificOutput\":{\"hookEventName\":\"PostToolUse\",\"additionalContext\":\"standards fixture\"}}\\n' ;;\n" +
    "  mail) printf '{\"hookSpecificOutput\":{\"hookEventName\":\"%s\",\"additionalContext\":\"mail fixture\"}}\\n' \"$2\" ;;\n" +
    "esac\n"
  (bin / "usr-hook").write(body, mode: 0o755)?
  let goal_body = "#!/bin/sh\ninput=$(cat)\nprintf '%s|%s\\n' \"$*\" \"$input\" >> '" + recorded.display() + "'\nprintf '{\"decision\":\"block\",\"reason\":\"goal fixture\"}\\n'\n"
  (bin / "agent-goal").write(goal_body, mode: 0o755)?
  same_json("XFX mcp servers", json.decode(xfx_profiles.mcp_json()?)?, {mcp: {"agent-mail": {command: "agent-mail", args: ["mcp"]}, goal: {command: "agent-goal", args: ["mcp"]}}})?
  for expected in XFX_HOOK_CASES {
    let groups = json.get(hooks, ["hooks", expected.event], []).require(List[Any])?
    xsh_test.same_int(f"{expected.event} hook groups", groups.len(), XFX_HOOK_COUNTS.get(expected.event) ?? 0)?
    let group = groups[expected.index]
    xsh_test.same(f"{expected.event} hook matcher", at(group, ["matcher"]).require(Str)?, expected.matcher)?
    let handlers = at(group, ["hooks"]).require(List[Any])?
    xsh_test.same_int(f"{expected.event} hook handlers", handlers.len(), 1)?
    xsh_test.same("XFX hook handler type", at(handlers[0], ["type"]).require(Str)?, "command")?
    xsh_test.same_int(f"{expected.event} hook timeout", at(handlers[0], ["timeout"]).require(Int)?, expected.timeout)?
    let command = at(handlers[0], ["command"]).require(Str)?
    xsh_test.same(f"{expected.event} hook command", command, expected.command)?
    let ran = xsh_test.exec(["sh", "-c", command], f.root, overlay: {HOME: f.root.display()}, input: expected.payload)?
    xsh_test.same_int(f"{expected.event} hook exit: {ran.err}", ran.code, 0)?
    if !expected.output.is_empty() {
      xsh_test.has(f"{expected.event} hook output", ran.out, expected.output)?
    } else {
      xsh_test.same(f"{expected.event} hook output", ran.out, "")?
    }
  }
  let lines = [f"{expected.argv}|{expected.payload}" for expected in XFX_HOOK_CASES]
  xsh_test.same("XFX hook invocations", recorded.read_text()?, lines.join("\n") + "\n")?
  Ok()
}

pure xfx_writer_permission() -> Map[Str] {
  {"*": "deny", read: "allow", edit: "allow", bash: "ask", shell: "ask", terminal: "ask", subagent: "deny", toolbox: "deny", web_fetch: "deny", web_search: "deny"}
}

## XFX settings generate owns the tier permission map; usr adds the goal and agent-mail MCP tool allows on non-scout profiles.
pure xfx_mcp_extension(settings: Any, name: Str) -> Result[Any, Error] {
  if name == "scout" { return Ok(settings) }
  var updated = settings
  for tool in [@xfx_profiles.GOAL_MCP_TOOLS, @xfx_profiles.MAIL_MCP_TOOLS] {
    updated = json.set(updated, ["permission", tool], "allow")?
  }
  Ok(updated)
}

pure xfx_subagent_block(pin: data.XfxPin) -> Map[Any] {
  {model: pin.model, effort: f"{pin.effort}", max_steps: data.XFX_SUBAGENT_MAX_STEPS, timeout_seconds: data.XFX_SUBAGENT_TIMEOUT_SECONDS}
}

## The usr profile projection over `xfx settings generate`: MCP allows plus native subagent delegation on the native profiles.
proc xfx_profile_extension(pins: data.Pins, name: Str, settings: Any) -> Result[Any, Error] {
  let updated = xfx_mcp_extension(settings, name)?
  return Ok(updated) when !data.xfx_delegates(name)
  let pin = if name == "interactive" { pins.xfxWorker.tiers["worker"] } else { pins.xfxWorker.tiers[name] }
  var next = json.set(updated, ["permission", "subagent"], "allow")?
  next = json.set(next, ["subagent"], xfx_subagent_block(pin))?
  let tools = at(next, ["tools"]).require(List[Str])?
  json.set(next, ["tools"], [@tools, "subagent"])
}

proc xfx_run(binary: Path, home: Path, argv: List[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([binary.display(), @argv], home, overlay: {FX_HOME: home.display()}, limit: 30s)
}

proc xfx_status_json(binary: Path, home: Path) -> Result[Any, Error] {
  let ran = xfx_run(binary, home, ["status", "--json"])?
  xsh_test.same_int(f"xfx status {home.name()}: {ran.err}", ran.code, 0)?
  json.decode(ran.out.trim())?
}

proc xfx_doctor_run(binary: Path, home: Path) -> Result[xsh_test.Run, Error] {
  xfx_run(binary, home, ["doctor", "--json"])
}

proc private_fixture(path: Path, text: Str, mode: Int = 0o600) -> Result[Unit, Error] {
  path.write(text)?
  path.chmod(mode)?
  Ok()
}

proc xfx_file_route(binary: Path, root: Path, name: Str, text: Str, provider: Str, key_file: Str) -> Result[Unit, Error] {
  let home = root / f"xfx-route-{name}"
  home.mkdir(parents: true)?
  let key = home / key_file
  let decided = json.decode(text)?
  let next = json.set(decided, ["providers", provider, "auth", "path"], key.display())?
  private_fixture(key, "fixture-dedicated-key-0123456789\n")?
  (home / "settings.json").write(json.encode(next, pretty: true)? + "\n")?
  let status = xfx_status_json(binary, home)?
  xsh_test.same(f"{name} status auth", at(status, ["auth"]).require(Str)?, "file")?
  xsh_test.same(f"{name} status provider", at(status, ["provider"]).require(Str)?, provider)?
  xsh_test.expect(at(status, ["valid"]) == true and at(status, ["connection_ok"]) == true, f"{name} status: {json.encode(status)?}")?
  let doctor = xfx_doctor_run(binary, home)?
  xsh_test.same_int(f"{name} doctor: {doctor.err}", doctor.code, 0)?
  xsh_test.expect(at(json.decode(doctor.out.trim())?, ["ok"]) == true, f"{name} doctor json: {doctor.out}")?
  for argv in [["ask", "--provider", provider, "--model", "other/model", "--effort", "high", "--json", "--", "hi"],
               ["ask", "--provider", provider, "--model", data.CHECKPOINT, "--effort", "medium", "--json", "--", "hi"]] {
    let refused = xfx_run(binary, home, argv)?
    xsh_test.same_int(f"{name} refusal {argv[4]} {argv[6]}: {refused.err}", refused.code, 2)?
  }
  key.remove()?
  let missing = xfx_status_json(binary, home)?
  xsh_test.same(f"{name} missing auth", at(missing, ["auth"]).require(Str)?, "file")?
  xsh_test.expect(at(missing, ["valid"]) == false and at(missing, ["connection_ok"]) == false, f"{name} missing key: {json.encode(missing)?}")?
  let missing_doctor = xfx_doctor_run(binary, home)?
  xsh_test.expect(missing_doctor.code != 0 and at(json.decode(missing_doctor.out.trim())?, ["ok"]) == false, f"{name} missing doctor: {missing_doctor.out}")?
  private_fixture(key, "fixture-dedicated-key-0123456789\n", mode: 0o644)?
  let shared = xfx_status_json(binary, home)?
  xsh_test.expect(at(shared, ["valid"]) == false and at(shared, ["connection_ok"]) == false, f"{name} shared key: {json.encode(shared)?}")?
  let shared_doctor = xfx_doctor_run(binary, home)?
  xsh_test.expect(shared_doctor.code != 0 and at(json.decode(shared_doctor.out.trim())?, ["ok"]) == false, f"{name} shared doctor: {shared_doctor.out}")?
  Ok()
}

proc xfx_subscription_route(binary: Path, root: Path, text: Str) -> Result[Unit, Error] {
  let home = root / "xfx-route-subscription"
  home.mkdir(parents: true)?
  (home / "settings.json").write(text)?
  let placeholder = xfx_status_json(binary, home)?
  xsh_test.same("subscription placeholder auth", at(placeholder, ["auth"]).require(Str)?, "broker")?
  xsh_test.expect(at(placeholder, ["valid"]) == false and at(placeholder, ["connection_ok"]) == false, f"subscription placeholder: {json.encode(placeholder)?}")?
  let loopback = "http://127.0.0.1:4101/v1"
  let next = json.set(json.decode(text)?, ["providers", "subscription", "base_url"], loopback)?
  (home / "settings.json").write(json.encode(next, pretty: true)? + "\n")?
  let status = xfx_status_json(binary, home)?
  for field in [["auth", "broker"], ["provider", "subscription"], ["protocol", "openai-responses"], ["endpoint", loopback]] {
    xsh_test.same(f"subscription {field[0]}", at(status, [field[0]]).require(Str)?, field[1].require(Str)?)?
  }
  xsh_test.expect(at(status, ["valid"]) == true and at(status, ["connection_ok"]) == true, f"subscription status: {json.encode(status)?}")?
  let doctor = xfx_doctor_run(binary, home)?
  xsh_test.same_int(f"subscription doctor: {doctor.err}", doctor.code, 0)?
  xsh_test.expect(at(json.decode(doctor.out.trim())?, ["ok"]) == true, f"subscription doctor json: {doctor.out}")?
  let refused = xfx_run(binary, home, ["ask", "--provider", "subscription", "--model", "other-model", "--effort", "high", "--json", "--", "hi"])?
  xsh_test.same_int(f"subscription model refusal: {refused.err}", refused.code, 2)?
  Ok()
}

proc xfx_projection(f: Fixture) -> Result[Unit, Error] {
  xfx_hooks(f)?
  let policy = fixture.enabled()
  let outputs = render(f, policy)?
  let xfx = policy.pins.xfx
  let golden = json.decode(fp"{source}/{XFX_GOLDEN}".read_text()?)?
  let paths = [output.path for output in outputs if output.path.starts_with("dotfiles/base/.fx/profiles/")] |> sort()
  let expected_paths = [f"dotfiles/base/.fx/profiles/{name}/settings.json" for name in XFX_PROFILES] |> sort()
  xsh_test.expect(paths == expected_paths, f"XFX profile outputs: {paths.join(", ")}")?
  same_json("endpoint", at(golden, ["endpoint"]), xfx.endpoint)?
  for name in XFX_GO_PROFILES {
    let path = f"dotfiles/base/.fx/profiles/{name}/settings.json"
    let text = fixture.content(outputs, path)?
    let document = json.decode(text)?
    same_json(f"{name} golden", document, at(golden, ["profiles", name]))?
    same_json(f"{name} checked in", json.decode(fp"{source}/{path}".read_text()?)?, document)?
    let tier = if name == "interactive" { "worker" } else { name }
    let pin = policy.pins.xfxWorker.tiers[tier]
    let profile = xfx.profiles[name]
    let provider = f"{pin.provider}"
    let child = if data.xfx_delegates(name) { "allow" } else { "deny" }
    var expected: Map[Any] = {
      schema: "xfx.settings.generate/v1", provider: provider, models: {[provider]: pin.model},
      providers: {[provider]: {protocol: "openai-chat-completions", base_url: xfx.endpoint, auth: {type: "none"}}},
      effort: f"{pin.effort}", tools: profile.tools,
      permission: if profile.interactive {
        {"*": "deny", read: "allow", edit: "ask", bash: "ask", shell: "ask", terminal: "ask", subagent: child, toolbox: "allow", web_fetch: "deny", web_search: "deny"}
      } else if tier == "scout" {
        {"*": "deny", read: "allow", edit: "deny", bash: "deny", shell: "deny", terminal: "deny", subagent: child, toolbox: "deny", web_fetch: "deny", web_search: "deny"}
      } else {
        {"*": "deny", read: "allow", edit: "allow", bash: "ask", shell: "ask", terminal: "ask", subagent: child, toolbox: "deny", web_fetch: "deny", web_search: "deny"}
      },
      interactive: profile.interactive,
    }
    if data.xfx_delegates(name) { expected["subagent"] = xfx_subagent_block(pin) }
    xsh_test.same(f"{name} typed", json.encode(document)?, json.encode(xfx_mcp_extension(expected, name)?)?)?
    same_json(f"{name} subagent permission", at(document, ["permission", "subagent"]), child)?
    xsh_test.expect((at(document, ["subagent"]) != null) == data.xfx_delegates(name), f"{name} subagent block disagrees")?
    xsh_test.expect(("subagent" in profile.tools) == data.xfx_delegates(name), f"{name} subagent tool disagrees")?
    xsh_test.expect(!rx"(?i)openrouter|sk-[A-Za-z0-9]".matches(text), f"{name} names OpenRouter or a credential")?
  }
  for name in ["gateway", "openrouter"] {
    let path = f"dotfiles/base/.fx/profiles/{name}/settings.json"
    let text = fixture.content(outputs, path)?
    let document = json.decode(text)?
    same_json(f"{name} golden", document, at(golden, ["profiles", name]))?
    same_json(f"{name} checked in", json.decode(fp"{source}/{path}".read_text()?)?, document)?
    let profile = xfx.profiles[name]
    let gateway = name == "gateway"
    let pin = if gateway { policy.pins.xfxWorker.gatewayTiers["worker"] } else { policy.pins.xfxWorker.openRouterTiers["worker"] }
    let connection = if gateway { xfx.connections.gateway } else { xfx.connections.openRouter }
    let expected: Map[Any] = {
      schema: "xfx.settings.generate/v1", provider: name, models: {[name]: pin.model},
      providers: {[name]: {protocol: f"{connection.protocol}", base_url: connection.baseUrl, auth: {type: "file", path: connection.keyPath}}},
      effort: f"{pin.effort}", tools: profile.tools, permission: xfx_writer_permission(), interactive: profile.interactive,
    }
    xsh_test.same(f"{name} typed", json.encode(document)?, json.encode(xfx_mcp_extension(expected, name)?)?)?
    same_json(f"{name} subagent permission", at(document, ["permission", "subagent"]), "deny")?
    same_json(f"{name} subagent block", at(document, ["subagent"]), null)?
    xsh_test.same(f"{name} provider", f"{profile.provider}", name)?
    xsh_test.expect(connection.keyPath.starts_with("/") and ".." not in connection.keyPath and connection.keyPath.ends_with(if gateway { data.XFX_TOKEN_PASS_KEY_FILE } else { data.XFX_OPENROUTER_KEY_FILE }), f"{name} key path shape: {connection.keyPath}")?
    xsh_test.expect(!rx"(?i)sk-[A-Za-z0-9]|Bearer ".matches(text), f"{name} holds a credential")?
    xsh_test.expect(connection.baseUrl == (if gateway { "https://ai-gateway.vercel.sh/v1" } else { "https://openrouter.ai/api/v1" }), f"{name} endpoint: {connection.baseUrl}")?
  }
  let stencil_path = "dotfiles/base/.fx/profiles/stencil/settings.json"
  let stencil = json.decode(fixture.content(outputs, stencil_path)?)?
  same_json("stencil golden", stencil, at(golden, ["profiles", "stencil"]))?
  same_json("stencil checked in", json.decode(fp"{source}/{stencil_path}".read_text()?)?, stencil)?
  let pin = policy.pins.xfxWorker.stencil
  let expected_stencil: Map[Any] = {
    schema: "xfx.settings.generate/v1", provider: "stencil", models: {stencil: pin.model},
    providers: {stencil: {protocol: "openai-chat-completions", base_url: "http://127.0.0.1:0/v1", auth: {type: "broker"}}},
    effort: f"{pin.effort}", tools: xfx.profiles["stencil"].tools, permission: xfx_writer_permission(), interactive: false,
  }
  xsh_test.same("stencil typed", json.encode(stencil)?, json.encode(xfx_mcp_extension(expected_stencil, "stencil")?)?)?
  same_json("stencil subagent block", at(stencil, ["subagent"]), null)?
  same_json("stencil subagent permission", at(stencil, ["permission", "subagent"]), "deny")?
  let subscription_text = fixture.content(outputs, "dotfiles/base/.fx/profiles/subscription/settings.json")?
  let subscription = json.decode(subscription_text)?
  same_json("subscription golden", subscription, at(golden, ["profiles", "subscription"]))?
  same_json("subscription checked in", json.decode(fp"{source}/dotfiles/base/.fx/profiles/subscription/settings.json".read_text()?)?, subscription)?
  let sub = policy.pins.xfxWorker.subscription
  let expected_subscription: Map[Any] = {
    schema: "xfx.settings.generate/v1", provider: "subscription", models: {subscription: sub.model},
    providers: {subscription: {protocol: "openai-responses", base_url: "http://127.0.0.1:0/v1", auth: {type: "broker"}}},
    effort: f"{sub.effort}", tools: xfx.profiles["subscription"].tools, permission: xfx_writer_permission(),
    interactive: false, max_agent_steps: sub.budgets.maxAgentSteps,
  }
  xsh_test.same("subscription typed", json.encode(subscription)?, json.encode(xfx_mcp_extension(expected_subscription, "subscription")?)?)?
  same_json("subscription subagent block", at(subscription, ["subagent"]), null)?
  same_json("subscription subagent permission", at(subscription, ["permission", "subagent"]), "deny")?
  xsh_test.expect(sub.model == data.XFX_SUBSCRIPTION_MODEL and f"{sub.effort}" == f"{data.XFX_SUBSCRIPTION_EFFORT}", "subscription pin disagrees with the typed constants")?
  xsh_test.expect(!rx"(?i)sk-[A-Za-z0-9]|Bearer |access_token|refresh_token".matches(subscription_text), "subscription profile holds a credential")?
  let direct_text = fixture.content(outputs, "dotfiles/base/.fx/profiles/openai/settings.json")?
  let direct = json.decode(direct_text)?
  same_json("openai golden", direct, at(golden, ["profiles", "openai"]))?
  same_json("openai checked in", json.decode(fp"{source}/dotfiles/base/.fx/profiles/openai/settings.json".read_text()?)?, direct)?
  let direct_pins = xfx.direct
  same_json("openai protocol", at(direct, ["providers", "openai", "protocol"]), "openai-responses")?
  same_json("openai endpoint", at(direct, ["providers", "openai", "base_url"]), "https://api.openai.com/v1")?
  same_json("openai auth", at(direct, ["providers", "openai", "auth"]), {type: "file", path: data.XFX_DIRECT_KEY_PATH})?
  same_json("openai default model", at(direct, ["models", "openai"]), direct_pins.model)?
  same_json("openai effort", at(direct, ["effort"]), f"{direct_pins.effort}")?
  same_json("openai tools", at(direct, ["tools"]), xfx.profiles["openai"].tools)?
  xsh_test.expect(at(direct, ["interactive"]) == true, "the direct profile is interactive")?
  let metadata = at(direct, ["providers", "openai", "model_metadata"]).require(Map[Any])?
  same_json("openai allowlist", metadata.keys() |> sort-by ., [entry.model for entry in direct_pins.models] |> sort-by .)?
  for entry in direct_pins.models {
    let fields = metadata[entry.model].require(Map[Any])?
    same_json(f"openai {entry.model} context", at(fields, ["context_window"]), entry.contextWindow)?
    let efforts = at(fields, ["reasoning_efforts"]).require(Map[Any])?
    same_json(f"openai {entry.model} efforts", efforts.keys() |> sort-by ., [f"{effort}" for effort in entry.efforts] |> sort-by .)?
    for name in efforts.keys() { same_json(f"openai {entry.model} {name} effort", at(efforts, [name]), {})? }
  }
  xsh_test.expect(at(direct, ["providers", "openai", "model_metadata", "gpt-6.3-astra", "reasoning_efforts"]).require(Map[Any])?.keys() == ["medium"], "Astra must admit only medium")?
  same_json("openai subagent", at(direct, ["subagent"]), {model: direct_pins.model, effort: "medium", max_steps: data.XFX_SUBAGENT_MAX_STEPS, timeout_seconds: data.XFX_SUBAGENT_TIMEOUT_SECONDS, routes: [{provider: "openai", model: direct_pins.model, effort: "medium"}]})?
  same_json("openai subagent permission", at(direct, ["permission", "subagent"]), "allow")?
  xsh_test.expect(!rx"(?i)sk-[A-Za-z0-9]|Bearer ".matches(direct_text), "direct profile holds a credential")?
  for forbidden in ["gpt-6-astra", "gpt-6.1-astra", "gpt-6.2-astra", "claude-fable", "fable", "gemini-4-carbon"] {
    xsh_test.expect(forbidden not in metadata and forbidden not in direct_text, f"direct profile names prohibited {forbidden}")?
  }
  let exported = json.decode(fixture.content(outputs, fixture.JSON_PATH)?)?
  same_json("profile dir", at(exported, ["xfx", "profileDir"]), data.XFX_PROFILE_DIR)?
  same_json("OpenRouter projected", at(exported, ["xfx", "openRouter", "projected"]), true)?
  let reason = at(exported, ["xfx", "openRouter", "reason"]).require(Str)?
  for word in ["zdr", "data_collection", "require_parameters", "allow_fallbacks", "max_price"] { xsh_test.has("OpenRouter reason", reason, word)? }
  same_json("gateway key path", at(exported, ["xfx", "connections", "gateway", "keyPath"]), data.XFX_TOKEN_PASS_KEY_PATH)?
  same_json("openrouter key path", at(exported, ["xfx", "connections", "openRouter", "keyPath"]), data.XFX_OPENROUTER_KEY_PATH)?
  same_json("direct key path", at(exported, ["xfx", "connections", "direct", "keyPath"]), data.XFX_DIRECT_KEY_PATH)?
  same_json("direct profile provider", at(exported, ["xfx", "profiles", "openai", "provider"]), "openai")?
  for role in data.TIERS {
    same_json(f"direct {role} role provider", at(exported, ["xfx", "direct", "roles", role, "provider"]), "openai")?
    same_json(f"direct {role} role runtime", at(exported, ["xfx", "direct", "roles", role, "runtimeVersion"]), data.XFX_WORKER_RUNTIME_VERSION)?
  }
  same_json("direct default model", at(exported, ["xfx", "direct", "model"]), data.XFX_DIRECT_MODEL)?
  same_json("direct default effort", at(exported, ["xfx", "direct", "effort"]), f"{data.XFX_DIRECT_EFFORT}")?
  same_json("subscription budget", at(exported, ["xfxWorker", "subscription", "budgets"]), {
    maxAgentSteps: 1000, wallMs: 14400000, maxToolCalls: 256, maxOutputTokens: 128000, maxAttempts: 2, maxContinuations: 2,
  })?
  same_json("stencil profile provider", at(exported, ["xfx", "profiles", "stencil", "provider"]), "stencil")?
  same_json("subscription profile provider", at(exported, ["xfx", "profiles", "subscription", "provider"]), "subscription")?
  let artifact = env.get_or("XFX_ARTIFACT", "") ?? ""
  if artifact != "" {
    let binary = xfx_binary(artifact, f.root)?
    xsh_test.expect(fs.access(binary, execute: true) ?? false, f"XFX_ARTIFACT has no executable xfx: {binary}")?
    let policy_document = fp"{f.root}/{fixture.JSON_PATH}".resolve()?
    for name in XFX_GO_PROFILES {
      let text = fixture.content(outputs, f"dotfiles/base/.fx/profiles/{name}/settings.json")?
      let generated = xfx_generated(binary, policy_document, xfx.endpoint, name)?
      xsh_test.same(f"{name} xfx generate", json.encode(json.decode(text)?)?, json.encode(xfx_profile_extension(policy.pins, name, generated)?)?)?
    }
    xfx_file_route(binary, f.root, "gateway", fixture.content(outputs, "dotfiles/base/.fx/profiles/gateway/settings.json")?, "gateway", data.XFX_TOKEN_PASS_KEY_FILE)?
    xfx_file_route(binary, f.root, "openrouter", fixture.content(outputs, "dotfiles/base/.fx/profiles/openrouter/settings.json")?, "openrouter", data.XFX_OPENROUTER_KEY_FILE)?
    xfx_subscription_route(binary, f.root, subscription_text)?
  }
  Ok()
}

proc check_mode(f: Fixture) -> Result[Unit, Error] {
  xsh_test.same_int("current", policy_cli.run_cli(["generate", "--check"], f.root)?, 0)?
  replaced(f, "docs/pi.md", "gemini-4-carbon", "stale-policy-model")?
  let before = fixture.snapshot(f.root, f.paths)?
  let times = stamps(f)?
  xsh_test.same_int("stale", policy_cli.run_cli(["generate", "--check"], f.root)?, 1)?
  xsh_test.expect(fixture.snapshot(f.root, f.paths)? == before and stamps(f)? == times, "check mode wrote a file")?
  xsh_test.expect(write_all(f, fixture.enabled())? == ["docs/pi.md"], "write repaired other files")?
  xsh_test.same_int("repaired", policy_cli.run_cli(["generate", "--check"], f.root)?, 0)
}

proc authored_content(f: Fixture) -> Result[Unit, Error] {
  save(f, "docs/pi.md", read(f, "docs/pi.md")? + "\nAuthored sentinel outside policy.\n")?
  let scout = "dotfiles/base/.pi/agent/agents/scout.md"
  replaced(f, scout, "description: Read-only inventory and evidence gathering.", "description: Authored sentinel.")?
  var template = json.decode(read(f, PI_TEMPLATE)?)?
  template = json.set(template, ["defaultModel"], "owner-session-default")?
  template = json.set(template, ["subagents", "agentOverrides", "scout"], {extra: "retained"})?
  template = json.set(template, ["subagents", "modelScope", "agents", "scout"], {extra: "retained"})?
  save_json(f, PI_TEMPLATE, template)?
  var settings = json.decode(read(f, PI_SETTINGS)?)?
  settings = json.set(settings, ["defaultModel"], "owner-session-default")?
  settings = json.set(settings, ["subagents", "agentOverrides", "scout", "extra"], "retained")?
  settings = json.set(settings, ["subagents", "modelScope", "agents", "scout", "extra"], "retained")?
  let opencode = "{\n  \"model\": \"owner-session-default\",\n  \"agents\": {\n    \"custom\": {\n      \"model\": \"owner-custom-agent\"\n    }," +
    read(f, OPENCODE)?.split("\"agents\": {")[1]
  save(f, OPENCODE, opencode)?
  let paths = write_all(f, fixture.enabled())?
  xsh_test.expect(paths == [PI_SETTINGS], f"rewrote {paths.join(", ")}")?
  xsh_test.has("doc", read(f, "docs/pi.md")?, "Authored sentinel outside policy")?
  xsh_test.has("profile", read(f, scout)?, "description: Authored sentinel")?
  same_json("settings", json.decode(read(f, PI_SETTINGS)?)?, settings)?
  xsh_test.same("opencode", read(f, OPENCODE)?, opencode)
}

proc opencode_failover(f: Fixture) -> Result[Unit, Error] {
  let pins = fixture.enabled().pins.opencode
  let config = json.decode(rendered(f, fixture.enabled(), OPENCODE)?)?
  for tier in pins.failover.keys() {
    let pin = pins.failover[tier]
    let paid = at(config, ["agents", pin.agent])
    let primary = at(config, ["agents", tier])
    same_json(tier, at(paid, ["model"]), f"{pin.model}#{pins.efforts[tier]}")?
    for field in ["mode", "permissions"] { same_json(f"{tier} {field}", at(paid, [field]), at(primary, [field]))? }
    xsh_test.has(tier, at(paid, ["description"]).require(Str)?, f"Paid fallback for the {tier} tier")?
    xsh_test.expect(at(paid, ["model"]) != at(primary, ["model"]), f"{tier} falls back to itself")?
  }
  for tier in ["worker", "expert"] {
    same_json(tier, at(config, ["agents", tier, "model"]), f"{pins.models[tier]}#{pins.efforts[tier]}")?
    same_json(tier, at(config, ["agents", f"{tier}-paid"]), null)?
  }
  for bridge in [false, true] {
    let outputs = render(f, bridge_state(bridge))?
    let text = fixture.content(outputs, fixture.PINS_PATH)?
    for part in ["FreeUsageLimitError", "Free usage limit reached", "relaunch the same brief at the same tier and effort"] { xsh_test.has("pins", text, part)? }
    for tier in pins.failover.keys() {
      xsh_test.has("pins", text, f"`{tier}` uses `{pins.failover[tier].agent}` (`{pins.failover[tier].model}` at `{pins.efforts[tier]}`)")?
    }
    xsh_test.has("contract", fixture.content(outputs, "dotfiles/base/.config/opencode/AGENTS.md")?, "If a scout or mechanic free-pin launch fails before any work")?
  }
  let off = rendered(f, fixture.without([.OpenCode]), fixture.PINS_PATH)?
  for part in ["scout-paid", "mechanic-paid", "OpenCode exception"] { xsh_test.lacks("disabled", off, part)? }
  save_json(f, OPENCODE, json.remove(json.decode(read(f, OPENCODE)?)?, ["agents", "scout-paid"])?)?
  let rebuilt = json.decode(rendered(f, fixture.enabled(), OPENCODE)?)?
  same_json("rebuilt", at(rebuilt, ["agents", "scout-paid", "model"]), "opencode-go/hy4-flash#high")?
  same_json("rebuilt", at(rebuilt, ["agents", "scout-paid", "permissions"]), at(rebuilt, ["agents", "scout", "permissions"]))
}

proc markers_first(f: Fixture) -> Result[Unit, Error] {
  replaced(f, "docs/agent-setup.md", "policy:begin routing-summary", "policy:begin unknown")?
  let before = fixture.snapshot(f.root, f.paths)?
  fixture.refused("unknown block", render(f, first_included_model(fixture.enabled(), "worker", "pending")), "Unknown generated policy block")?
  xsh_test.expect(fixture.snapshot(f.root, f.paths)? == before, "a refused render wrote a file")
}

proc malformed_blocks() -> Result[Unit, Error] {
  let valid = "before\n<!-- policy:begin rule -->\nold\n<!-- policy:end rule -->\nafter\n"
  let blocks = [generate_core.Block(id: "rule", body: "new")]
  let text = generate_core.replace_blocks(valid, blocks, .Markdown)?
  xsh_test.expect(rx"(?s)before.*new.*after".matches(text) and "old" not in text, f"block was not replaced: {text}")?
  for invalid in [
    valid.replace("<!-- policy:end rule -->", with: ""), valid + valid, valid.replace("old", with: "<!-- policy:begin rule -->"),
    valid.replace("begin rule", with: "begin Rule"), valid.replace("rule", with: "unknown"), valid.replace("begin rule", with: "end rule"),
  ] {
    match generate_core.replace_blocks(invalid, blocks, .Markdown) {
      Ok(_) => { return Err(xsh_test.TestError.Failed(f"accepted {json.encode(invalid)?}")) }
      Err(failure) => xsh_test.expect(rx"generated policy|policy marker".matches(failure.message), failure.message)?
    }
  }
}

proc write_refused(label: Str, outcome: Result[List[Str], Error], needle: Str) -> Result[Unit, Error] {
  match outcome {
    Ok(paths) => xsh_test.expect(false, f"{label}: wrote {paths.join(", ")}")
    Err(failure) => xsh_test.has(label, failure.message, needle)
  }
}

proc concurrent_edit(f: Fixture) -> Result[Unit, Error] {
  let outputs = render(f, fixture.enabled())?
  let authored = read(f, "docs/pi.md")? + "\nConcurrent author edit.\n"
  save(f, "docs/pi.md", authored)?
  write_refused("edit", generate_core.write_outputs(f.root, outputs), "input changed while rendering")?
  xsh_test.same("edit", read(f, "docs/pi.md")?, authored)
}

proc concurrent_template_edit(f: Fixture) -> Result[Unit, Error] {
  let outputs = render(f, first_included_model(fixture.enabled(), "worker", "pending-route-update"))?
  replaced(f, PI_TEMPLATE, "\"defaultModel\": \"deepseek-v4.1-flash\"", "\"defaultModel\": \"concurrent-owner-choice\"")?
  let before = fixture.snapshot(f.root, f.paths)?
  write_refused("template", generate_core.write_outputs(f.root, outputs), f"input changed while rendering: {PI_TEMPLATE}")?
  xsh_test.expect(fixture.snapshot(f.root, f.paths)? == before, "a refused write changed a file")
}

proc mechanic_retired() -> Result[data.Policy, Error] {
  var doc = fixture.document(fixture.enabled())?
  let maps: List[List[Any]] = [["rootRoutes"], ["nativePi", "goModels"], ["nativePi", "tools"], ["nativePi", "delegation"], ["nativePi", "openRouterModels"],
    ["nativePi", "openRouterAgentNames"], ["nativePi", "openRouterDelegation"], ["nativePi", "tokenPassModels"], ["nativePi", "tokenPassAgentNames"],
    ["nativePi", "tokenPassDelegation"], ["opencode", "models"], ["opencode", "efforts"], ["opencode", "failover"], ["nativeFallback", "claudeModels"],
    ["nativeFallback", "codexModels"], ["nativeFallback", "codexEfforts"], ["codexNative"], ["claudeNative"], ["fx", "profiles"],
    ["xfxWorker", "tiers"], ["xfxWorker", "gatewayTiers"], ["xfxWorker", "openRouterTiers"], ["xfx", "profiles"]]
  for path in maps { doc = json.remove(doc, [@path, "mechanic"])? }
  doc = json.remove(doc, ["xfx", "direct", "roles", "mechanic"])?
  let tier_lists: List[List[Any]] = [["tiers"], ["nativeFallback", "tiers"]]
  for path in tier_lists {
    let kept = [tier for tier in at(doc, path).require(List[Str])? if tier != "mechanic"]
    doc = json.set(doc, path, kept)?
  }
  for name in ["delegation", "openRouterDelegation", "tokenPassDelegation"] {
    for tier in ["scout", "worker", "expert"] {
      let path: List[Any] = ["nativePi", name, tier]
      doc = json.set(doc, path, [child for child in at(doc, path).require(List[Str])? if !child.ends_with("mechanic")])?
    }
  }
  fixture.from_document(doc, fixture.all_switches(true))
}

proc retired_roles(f: Fixture) -> Result[Unit, Error] {
  let policy = mechanic_retired()?
  let before = fixture.snapshot(f.root, f.paths)?
  fixture.refused("profile", render(f, policy), "Retired native profile mechanic: explicitly remove")?
  xsh_test.expect(fixture.snapshot(f.root, f.paths)? == before, "a refused render wrote a file")?
  var settings = json.decode(read(f, PI_SETTINGS)?)?
  for name in ["mechanic", "openrouter-mechanic", "token-pass-mechanic"] {
    fp"{f.root}/dotfiles/base/.pi/agent/agents/{name}.md".unlink()?
    settings = json.remove(settings, ["subagents", "agentOverrides", name])?
    settings = json.remove(settings, ["subagents", "modelScope", "agents", name])?
  }
  save_json(f, PI_SETTINGS, settings)?
  fixture.refused("tier", render(f, policy), "Retired OpenCode tier mechanic: explicitly remove")?
  var opencode = json.remove(json.decode(read(f, OPENCODE)?)?, ["agents", "mechanic"])?
  save_json(f, OPENCODE, opencode)?
  fixture.refused("failover", render(f, policy), "Retired OpenCode failover agent mechanic-paid: explicitly remove")?
  opencode = json.remove(opencode, ["agents", "mechanic-paid"])?
  save_json(f, OPENCODE, opencode)?
  fixture.refused("fx", render(f, policy), "Retired FX native profile mechanic: explicitly remove dotfiles/base/.fx/agents/mechanic/profile.json")?
  fp"{f.root}/dotfiles/base/.fx/agents/mechanic/profile.json".unlink()?
  fixture.refused("xfx", render(f, policy), "Retired XFX native profile mechanic: explicitly remove dotfiles/base/.fx/profiles/mechanic/settings.json")?
  fp"{f.root}/dotfiles/base/.fx/profiles/mechanic/settings.json".unlink()?
  let outputs = render(f, policy)?
  for output in outputs {
    xsh_test.expect(!output.path.ends_with("agents/mechanic.md") and "/.fx/agents/mechanic/" not in output.path and "/.fx/profiles/mechanic/" not in output.path, f"still renders {output.path}")?
    if output.path == fixture.PINS_PATH {
      xsh_test.has("pins", output.content, "| mechanic | `usr-mechanic` |")?
    } else {
      xsh_test.lacks(output.path, output.content, "| mechanic |")?
    }
  }
  let _ = generate_core.write_outputs(f.root, outputs)?
  no_change("retired", f, policy)
}

proc malformed_snapshots(f: Fixture) -> Result[Unit, Error] {
  let foreign = json.set(fixture.document(fixture.enabled())?, ["nativePi", "openRouterAgentNames", "worker"], "../foreign")?
  for invalid in ["{", "{\"schema_version\":99}", json.encode(foreign)?] {
    save(f, fixture.JSON_PATH, invalid)?
    let before = fixture.snapshot(f.root, f.paths)?
    fixture.refused(preview(invalid), render(f, fixture.enabled()), "")?
    xsh_test.expect(fixture.snapshot(f.root, f.paths)? == before, "a refused render wrote a file")?
  }
}

pure preview(text: Str) -> Str {
  if text.byte_len() > 40 { text[0..40] } else { text }
}

proc prohibited_models(f: Fixture) -> Result[Unit, Error] {
  let on = fixture.enabled()
  fixture.refused("Astra outside direct API", render(f, first_included_model(fixture.enabled(), "expert", "gpt-6.3-astra")), "Unapproved Astra bridge route")?
  for tier in ["expert", "worker"] {
    let pin = data.PiPin(providerID: .DirectApiProvider, id: "gpt-6.3-astra", variant: if tier == "expert" { .High } else { .Medium })
    let invalid = {...on, routes: {...on.routes, [tier]: [data.PiRoute(pin)]}}
    fixture.refused("wrong Astra effort or tier", render(f, invalid), "Unapproved direct API route")?
  }
  for model in ["gemini-4-carbon-high", "google/gemini-4-carbon-high", "antigravity/gemini-4-carbon-xhigh", "claude-fable-5-2", "anthropic/claude-fable-5-2"] {
    fixture.refused(model, render(f, first_included_model(fixture.enabled(), "worker", model)), "Prohibited model in active policy")?
  }
}

proc prohibited_claude(f: Fixture) -> Result[Unit, Error] {
  for model in ["fable", "claude-fable-5-2"] {
    let doc = json.set(fixture.document(fixture.enabled())?, ["nativeFallback", "claudeModels", "worker"], model)?
    fixture.refused(model, render(f, fixture.from_document(doc, fixture.all_switches(true))?), "Prohibited model in active policy")?
  }
}

proc codex_native(f: Fixture) -> Result[Unit, Error] {
  for bridge in [false, true] {
    let policy = bridge_state(bridge)
    let outputs = render(f, policy)?
    let native = fixture.content(outputs, fixture.PINS_PATH)?.split("**Codex native subagents:**")[1].split("<!-- policy:end native-parents -->")[0]
    for tier in policy.pins.codexNative.keys() {
      let pin = policy.pins.codexNative[tier]
      xsh_test.has(f"{bridge}", native, f"{tier}: `{pin.model}` (`{pin.effort}`)")?
    }
    xsh_test.has(f"{bridge}", native, "Pass both on every spawn")?
    xsh_test.expect(("`USR_DELEGATION=native`" in native) == bridge, "delegation override")?
    if bridge { xsh_test.has("bridge", native, "`expert` and `god` assignments always use these native lanes")? }
    xsh_test.has("skill", fixture.content(outputs, fixture.SKILL_PATH)?, "`god` tier is native to Codex and Claude Code only and never a bridge tier")?
    let off = rendered(f, data.policy_for(data.with_switch(policy.switches, .Codex, false), data.ROUTE_IDS), fixture.PINS_PATH)?
    xsh_test.expect(!rx"Codex native subagents|gpt-6\.2-(astra|sol)|gpt-6\.1-terra".matches(off), "disabled Codex still has pins")?
  }
}

proc codex_drift(f: Fixture) -> Result[Unit, Error] {
  let doc = fixture.document(fixture.enabled())?
  let disagree = "Codex native and fallback pins disagree"
  let cover = "Codex native pins must cover"
  let on = fixture.all_switches(true)
  fixture.refused("model", render(f, fixture.from_document(json.set(doc, ["nativeFallback", "codexModels", "worker"], "wrong-model")?, on)?), disagree)?
  fixture.refused("effort", render(f, fixture.from_document(json.set(doc, ["codexNative", "worker", "effort"], "low")?, on)?), disagree)?
  fixture.refused("missing", render(f, fixture.from_document(json.remove(doc, ["codexNative", "god"])?, on)?), cover)?
  fixture.refused("extra", render(f, fixture.from_document(json.set(doc, ["codexNative", "unconfigured"], {model: "fixture", effort: "high"})?, on)?), cover)
}

proc segments(doc: Any, dotted: Str) -> Result[List[Any], Error] {
  var path: List[Any] = []
  for name in dotted.split(".") {
    let value = at(doc, path)
    if value is List[Any] {
      let index = match name.parse_int() {
        Ok(number) => number
        Err(_) => [i for i in range(value.len()) if name in [at(value[i], ["executor"]), at(value[i], ["providerID"])]][0]
      }
      path = [@path, index]
    } else { path = [@path, name] }
  }
  Ok(path)
}

proc edited(doc: Any, change: List[Any]) -> Result[Any, Error] {
  let path = segments(doc, change[1].require(Str)?)?
  let current = at(doc, path)
  match change[0].require(Str)? {
    "set" => json.set(doc, path, change[2])
    "remove" => json.remove(doc, path)
    "append" => json.set(doc, path, [@current.require(List[Any])?, change[2]])
    "without" => json.set(doc, path, [item for item in current.require(List[Any])? if item != change[2]])
    "other-effort" => json.set(doc, path, [effort for effort in ["low", "medium", "high", "xhigh", "max"] if effort != current][0])
    else => Err(xsh_test.TestError.Failed(f"unknown change {json.encode(change)?}"))
  }
}

proc mutated(f: Fixture, doc: Any, dimension: Dimension) -> Result[List[generate_core.Output], Error] {
  var changed = doc
  for change in dimension.changes { changed = edited(changed, change)? }
  render(f, fixture.from_document(changed, fixture.all_switches(true))?)
}

proc dimensions(f: Fixture) -> Result[Unit, Error] {
  let doc = fixture.document(fixture.enabled())?
  let table = fp"{source}/tools/policy/tests/dimensions.jsonl".read_text()?
  var names = []
  for line in table.trim().split("\n") {
    let dimension = json.decode(line)?.require(Dimension)?
    xsh_test.expect(dimension.name not in names, f"duplicate dimension {dimension.name}")?
    names += [dimension.name]
    if let needle = dimension.rejects {
      fixture.refused(dimension.name, mutated(f, doc, dimension), needle)?
    } else {
      let paths = [output.path for output in generate_core.changed(mutated(f, doc, dimension)?)]
      xsh_test.expect([path for path in paths if path != fixture.JSON_PATH] != [], f"{dimension.name} changed only the data export: {paths.join(", ")}")?
    }
  }
}

pure harness_text() -> List[HarnessText] {
  [
    HarnessText(id: .Claude, pattern: rx"Claude Code"), HarnessText(id: .Codex, pattern: rx"\bCodex\b"),
    HarnessText(id: .Pi, pattern: rx"\bPi\b"), HarnessText(id: .OpenCode, pattern: rx"OpenCode(?:[^ ]| [^G]| G[^o]|$)"),
    HarnessText(id: .OpenCodeGo, pattern: rx"OpenCode Go"), HarnessText(id: .Devin, pattern: rx"\bDevin\b"),
    HarnessText(id: .Antigravity, pattern: rx"Antigravity"), HarnessText(id: .Copilot, pattern: rx"Copilot"),
    HarnessText(id: .Fx, pattern: rx"\bfx\b"), HarnessText(id: .Grok, pattern: rx"Grok Build"), HarnessText(id: .Muse, pattern: rx"Muse Code"),
    HarnessText(id: .DeepSeek, pattern: rx"DeepSeek (?:Harness|TUI)"), HarnessText(id: .OpenRouter, pattern: rx"OpenRouter terminal route"),
    HarnessText(id: .Xfx, pattern: rx"XFX"),
  ]
}

pure context(outputs: List[generate_core.Output]) -> Str {
  [output.content for output in outputs if output.path in CONTEXT].join("\n")
}

proc disabled_harness(f: Fixture) -> Result[Unit, Error] {
  let baseline = context(render(f, fixture.enabled())?)
  let texts = harness_text()
  xsh_test.expect([text.id for text in texts] == data.HARNESSES, "a harness has no context pattern")?
  for text in texts {
    if text.id == .Grok {
      xsh_test.expect(!text.pattern.matches(baseline), "the dormant grok pilot leaked into shared context")?
      continue
    }
    xsh_test.expect(text.pattern.matches(baseline), f"{text.id} has no enabled context")?
    let policy = fixture.without([text.id])
    let disabled = render(f, policy)?
    # The direct OpenAI API-credit route is a Pi SDK worker admitted by its own pi-codex-api switch, so it stays in
    # the shared context when the native Pi harness switch is off.
    if text.id == .Pi and data.on(policy.switches, data.DirectApi) {
      let kept = context(disabled).replace("Pi `", with: "")
      xsh_test.expect(!text.pattern.matches(kept), "Pi leaked into shared context beyond the direct API route")?
    } else {
      xsh_test.expect(!text.pattern.matches(context(disabled)), f"{text.id} leaked into shared context")?
    }
    let _ = generate_core.write_outputs(f.root, disabled)?
    no_change(f"{text.id} disabled", f, policy)?
    let restored = render(f, fixture.enabled())?
    xsh_test.expect(context(restored) == baseline, f"{text.id} did not restore the instructions")?
    let _ = generate_core.write_outputs(f.root, restored)?
    no_change(f"{text.id} restored", f, fixture.enabled())?
  }
}

proc recovery_sources(f: Fixture) -> Result[Unit, Error] {
  let outputs = render(f, data.policy_for(fixture.all_switches(false), data.ROUTE_IDS))?
  let off = fixture.content(outputs, HISTORY)?
  let unrecorded: List[data.Switch] = [.Copilot, .Grok, .OpenCodeGo, .OpenRouter, .Xfx]
  for text in harness_text() {
    xsh_test.expect(text.id in unrecorded or text.pattern.matches(off), f"{text.id} history disappeared")?
  }
  xsh_test.has("skill", fixture.content(outputs, "dotfiles/base/.agents/skills/resume-session/SKILL.md")?, "No harness is enabled for native reopening.")?
  xsh_test.same("history", rendered(f, fixture.enabled(), HISTORY)?, off)
}

proc everything_disabled(f: Fixture) -> Result[Unit, Error] {
  let policy = data.policy_for(fixture.all_switches(false), data.ROUTE_IDS)
  let outputs = render(f, policy)?
  let text = context(outputs)
  for harness in harness_text() { xsh_test.expect(!harness.pattern.matches(text), f"{harness.id} is still described")? }
  xsh_test.has("context", text, "Delegation is blocked: no harness lane is enabled")?
  let exported = json.decode(fixture.content(outputs, fixture.JSON_PATH)?)?
  for tier in policy.pins.tiers { same_json(tier, at(exported, ["rootRoutes", tier]), [])? }
  let readme = fixture.content(outputs, fixture.BRIDGE_README)?
  xsh_test.has("readme", readme, "No bridge route is enabled; the shared bridge is disabled in harnesses.json and no XFX-native tier is enabled.")?
  xsh_test.lacks("readme", readme, "Blocked. No enabled route.")?
  xsh_test.lacks("readme", readme, "Fail closed")?
  let _ = generate_core.write_outputs(f.root, outputs)?
  no_change("disabled", f, policy)?
  xsh_test.same("restored", context(render(f, fixture.enabled())?), context(generate_core.render_outputs(source, fixture.enabled())?))
}

proc disabled_pi_providers(f: Fixture) -> Result[Unit, Error] {
  var authored = json.decode(read(f, PI_TEMPLATE)?)?
  authored = json.set(authored, ["subagents", "agentOverrides", "scout"], {extra: "keep-owner-override"})?
  authored = json.set(authored, ["subagents", "modelScope", "agents", "openrouter-expert"], {extra: "keep-owner-scope"})?
  save_json(f, PI_TEMPLATE, authored)?
  let original = rendered(f, fixture.enabled(), PI_SETTINGS)?
  let disabled: List[data.Switch] = [.OpenCodeGo, .OpenRouter, .Pi]
  for id in disabled {
    let policy = fixture.without([id])
    let outputs = render(f, policy)?
    let settings = json.decode(fixture.content(outputs, PI_SETTINGS)?)?
    let overrides = at(settings, ["subagents", "agentOverrides"]).require(Map[Any])?
    let scopes = at(settings, ["subagents", "modelScope", "agents"]).require(Map[Any])?
    xsh_test.expect((overrides.keys() |> sort-by .) == (scopes.keys() |> sort-by .), f"{id}: overrides and scopes differ")?
    let pins = at(settings, ["subagents", "modelScope", "allow"]).require(List[Str])?
    for pin in [@pins, @[at(override, ["model"]).require(Str)? for override in overrides.values()]] {
      xsh_test.expect(id != .Pi and !pin.starts_with(f"{id}/"), f"{id}: {pin} is still allowed")?
    }
    for name in overrides.keys() {
      let profile = fixture.content(outputs, f"dotfiles/base/.pi/agent/agents/{name}.md")?
      let allowed = profile.split("allowedAgents:")[1].split("# policy:end")[0].trim()
      for child in if allowed == "[]" { [] } else { allowed.split("\n") } {
        xsh_test.expect(child.trim()[2..] in overrides, f"{name} names an unavailable child: {child}")?
      }
    }
    let _ = generate_core.write_outputs(f.root, outputs)?
    no_change(f"{id}", f, policy)?
    xsh_test.same(f"{id} restored", rendered(f, fixture.enabled(), PI_SETTINGS)?, original)?
    same_json(f"{id} template", json.decode(read(f, PI_TEMPLATE)?)?, authored)?
  }
}

proc writer_guards() -> Result[Unit, Error] {
  for bridge in [false, true] {
    let agents = [output for output in generate_core.render_outputs(source, bridge_state(bridge))?
      if rx"/agents/usr-[a-z0-9-]+(\.agent)?\.md$".matches(output.path) and ".pi/" not in output.path]
    xsh_test.expect(agents.len() >= 12, f"{agents.len()} native agents")?
    for agent in agents {
      let writer = "usr-scout" not in agent.path
      xsh_test.expect((policy_text.NATIVE_LANE_GUARD in agent.content) == writer, f"{agent.path} guard text")?
      xsh_test.expect(("policy:begin lane-guard" in agent.content) == writer, f"{agent.path} guard block")?
      xsh_test.expect(!rx"scope-check|missing lane registration".matches(agent.content), f"{agent.path} names a bridge check")?
    }
  }
}

proc native_parent_scope() -> Result[Unit, Error] {
  for bridge in [false, true] {
    let outputs = generate_core.render_outputs(source, bridge_state(bridge))?
    let skill = fixture.content(outputs, fixture.SKILL_PATH)?
    let devin = fixture.block(fixture.content(outputs, fixture.PINS_PATH)?, "native-parents")?.split("**Devin exception:**")[1].split("\n\n**")[0]
    xsh_test.has("devin", devin, "parent supplies the native lane worktree, written scope, acceptance proof and independent review")?
    xsh_test.lacks("devin", devin, "scope-check")?
    let scope = fixture.block(skill, "native-scope")?
    let parts = scope.split("**Bridge-capable parents:**")
    for part in ["assigned worktree", "base revision", "writable paths", "acceptance proof", "stop conditions", "git diff --check",
                 "including committed changes", "untracked paths and the final branch"] { xsh_test.has("native", parts[0], part)? }
    xsh_test.lacks("native", parts[0], "`subagent-bridge")?
    let procedure = fixture.block(skill, "bridge")?
    if bridge {
      xsh_test.has("native", parts[0], "**Native-only parents:**")?
      xsh_test.has("bridge", parts[1], "subagent-bridge scope-check CWD SCOPE_JSON_FILE BRANCH --register TITLE")?
      xsh_test.has("bridge", parts[1], "subagent-bridge scope-check --lane ID")?
      xsh_test.has("bridge", procedure, "Bridge-path parents only")?
    } else {
      xsh_test.lacks("scope", scope, "`subagent-bridge")?
      xsh_test.same("bridge", procedure.trim(), "")?
    }
  }
}

proc devin_modes(f: Fixture) -> Result[Unit, Error] {
  let devin = "dotfiles/base/.config/devin"
  for bridge in [false, true] {
    for free in [false, true] {
      let policy = data.policy_for(data.with_switch(bridge_state(bridge).switches, .DevinFree, free), data.ROUTE_IDS)
      let outputs = render(f, policy)?
      let config = json.decode(fixture.content(outputs, f"{devin}/config.json")?)?
      same_json("model", at(config, ["agent", "model"]), if free { "swe-2-1-max" } else { "fusion" })?
      same_json("subagent model", at(config, ["agent", "subagent_model"]), if free { "swe-2-1-max" } else { null })?
      same_json("pinned", at(config, ["agent", "pinned_models"]), if free { ["swe-2-1-max"] } else { [] })?
      same_json("subagents", at(config, ["subagents_enabled"]), true)?
      same_json("standard", at(config, ["read_config_from", "agents_standard"]), true)?
      for name in ["claude", "cloud", "codex", "opencode", "cursor", "windsurf", "copilot", "kiro", "zed"] {
        same_json(name, at(config, ["read_config_from", name]), false)?
      }
      xsh_test.has("guard", at(config, ["hooks", "PreToolUse", 0, "hooks", 0, "command"]).require(Str)?, "/subagent-bridge-guard\"")?
      let contract = fixture.content(outputs, f"{devin}/AGENTS.md")?
      xsh_test.has("contract", contract, "Do not load `orchestrate` or call `decide`")?
      xsh_test.expect(!rx"Before delegation, read `orchestrate`|decide route --guide".matches(contract), "Devin is told to orchestrate")?
      xsh_test.has("contract", contract, "always banned in Devin, even when its global switch is enabled")?
      xsh_test.has("contract", contract, if free { "only SWE-2.1 Max" } else { "Fusion owns coordination" })?
      let skill = fixture.content(outputs, fixture.SKILL_PATH)?
      xsh_test.has("skill", skill, "If this session is Devin, stop here")?
      xsh_test.has("skill", skill, "Do not apply the rest of this skill")?
      for pin in policy.pins.devinNative.values() {
        let profile = fixture.content(outputs, f"{devin}/agents/{pin.name}.md")?
        xsh_test.has(pin.name, profile, "model: swe-2-1-max")?
        xsh_test.expect(!rx"scope-check|missing lane registration".matches(profile), f"{pin.name} names a bridge check")?
      }
    }
  }
}

proc lean_budget(f: Fixture) -> Result[Unit, Error] {
  let bootstrap = fp"{f.root}/{generate_core.BOOTSTRAP}"
  let original = bootstrap.read_text()?
  # On this branch Claude owns the shared lean source, so lean.md is rendered before lean.claude.md with the same content.
  let claude = "dotfiles/base/.agents/instructions/lean.md"
  let size = rendered(f, fixture.enabled(), claude)?.byte_len() + original.byte_len()
  let padding = "x".repeat(9349 - size)?
  bootstrap.write(original + padding)?
  let _ = render(f, fixture.enabled())?
  bootstrap.write(original + padding + "x")?
  fixture.refused("exact limit", render(f, fixture.enabled()), f"{claude}: 9350 bytes")?
  bootstrap.write(original + padding + "é")?
  fixture.refused("UTF-8", render(f, fixture.enabled()), f"{claude}: 9351 bytes")
}

proc shared_contracts() -> Result[Unit, Error] {
  let outputs = generate_core.render_outputs(source, fixture.enabled())?
  for contract in [@generate_core.NORMAL_CONTRACTS, @generate_core.LEAN_CONTRACTS] {
    let text = fixture.content(outputs, contract.path)?
    xsh_test.same_int(f"{contract.path} shared rules", text.split(contract_rules.shared_rules()).len() - 1, 1)?
    for rule in ["qualified typed packets", "existing claims", "dispatch from read-only packets", "owner and engineering authority", "Preserve holds and decisions", "canonical decision ID in its ticket and handoff", "`Needs you`", "never invent an ID", "Never send private records to providers"] {
      xsh_test.has(contract.path, text, rule)?
    }
    xsh_test.expect(!rx"laputa-systems/stuff|fleet/policy/|repomod tools substitute|Docker is ctrs|policy:begin direct-models".matches(text), f"{contract.path} holds project policy")?
  }
  for path in [fixture.SKILL_PATH, "dotfiles/base/.agents/skills/orchestrate/references/campaigns.md", "dotfiles/base/.agents/skills/todo/SKILL.md", "dotfiles/base/.agents/skills/accelerate/SKILL.md", "tools/todo/README.md"] {
    let text = fp"{source}/{path}".read_text()?
    for rule in ["real typed packets", "claim", "canonical decision ID", "exact blocked work"] { xsh_test.has(path, text, rule)? }
  }
  for copy in [
    {path: "dotfiles/base/.agents/instructions/child.claude.md", rule: contract_rules.child_commit_rule()},
    {path: "tools/owned-git-hook/hook.xsh", rule: contract_rules.hook_constants()},
  ] {
    xsh_test.same_int(f"{copy.path} commit rule", fixture.content(outputs, copy.path)?.split(copy.rule).len() - 1, 1)?
  }
  let normal = {[f"{contract.parent}"]: contract.path for contract in generate_core.NORMAL_CONTRACTS}
  let antigravity = fixture.content(outputs, normal["antigravity"])?
  xsh_test.expect(antigravity.starts_with("# Working Contract — lean"), "Antigravity does not get the lean contract")?
  for part in ["Neon: turn the goal into executable acceptance evidence", "Helium: complete the assigned scope", "March 2026 knowledge cutoff", "As a top-level session, own acceptance and integration", "as a leaf, return the result, exact proof and remaining blocker without further delegation", "Retry recoverable tool failures only with a bounded, in-scope approach", "never substitute models or route around a provider refusal", "absolute line numbers, not a start and a count", "decide route --guide", "Antigravity main:"] {
    xsh_test.has("antigravity", antigravity, part)?
  }
  xsh_test.lacks("antigravity", antigravity, "`subagent-bridge` by default")?
  let shared = fixture.content(outputs, "dotfiles/base/.agents/instructions/AGENTS.md")?
  xsh_test.expect(antigravity.byte_len() < shared.byte_len(), "Antigravity's contract is not the shorter one")?
  xsh_test.lacks("codex", shared, "Antigravity main:")?
  let river = fixture.content(outputs, generate_core.RIVER_CONTRACT)?
  xsh_test.same_int("river shared rules", river.split(contract_rules.shared_rules()).len() - 1, 1)?
  for part in ["Delegate only through River's `warp` tool", "Omit `model` and `effort` when spawning", ".work/wt/<name>", "never `grep -r`", "update `scratchpad`", "Never route to `gemini-4-carbon`"] {
    xsh_test.has("river", river, part)?
  }
  xsh_test.lacks("river", river, "Before delegation, read `orchestrate`")
}

proc coordinator_lanes(f: Fixture) -> Result[Unit, Error] {
  let both = render(f, fixture.enabled())?
  let summary = fixture.block(fixture.content(both, fixture.SKILL_PATH)?, "coordinator-lanes")?
  xsh_test.has("both", summary, "gemini-4-neon-medium")?
  xsh_test.has("both", summary, "Codex")?
  xsh_test.has("both", fixture.block(fixture.content(both, fixture.PINS_PATH)?, "coordinator-lanes")?, "codex exec")?
  let agy = render(f, fixture.without([.Codex]))?
  let only = fixture.block(fixture.content(agy, fixture.SKILL_PATH)?, "coordinator-lanes")?
  xsh_test.has("no codex", only, "gemini-4-neon-medium")?
  for text in [only, fixture.block(fixture.content(agy, fixture.PINS_PATH)?, "coordinator-lanes")?] {
    xsh_test.expect(!rx"\bCodex\b|codex exec".matches(text), "disabled Codex still has a coordinator lane")?
  }
  let none = render(f, fixture.without([.Antigravity]))?
  for path in [fixture.SKILL_PATH, fixture.PINS_PATH] {
    xsh_test.same(path, fixture.block(fixture.content(none, path)?, "coordinator-lanes")?.trim(), "")?
  }
}

proc destinations(f: Fixture) -> Result[Unit, Error] {
  let outside = fp"{f.root}-outside"
  outside.mkdir()?
  defer { let _ = outside.remove_dir() }
  let doc = fp"{f.root}/docs/pi.md"
  let text = doc.read_text()?
  doc.unlink()?
  let target = fp"{f.root}/elsewhere.md"
  target.write(text)?
  fs.symlink(target, doc)?
  fixture.refused("symlink", render(f, fixture.enabled()), "Generated destination is a symlink: docs/pi.md")?
  doc.unlink()?
  doc.write(text)?
  let escaping = generate_core.Output(path: f"../{outside.name()}/x.md", content: "x", previous: null)
  write_refused("escape", generate_core.write_outputs(f.root, [escaping]), "Generated destination escapes repository")
}

proc capability_coverage() -> Result[Unit, Error] {
  let all = caps.capabilities()
  xsh_test.same_int("unique ids", ([capability.id for capability in all] |> unique-by .).len(), all.len())?
  for capability in all {
    for id in data.HARNESSES {
      xsh_test.expect(f"{id}" in capability.status, f"{capability.id} says nothing about {id}")?
      if capability.status[f"{id}"] == .Verified {
        let path = capability.evidence.get(f"{id}") ?? ""
        xsh_test.expect(path != "" and fp"{source}/{path}".exists()?, f"{capability.id}/{id} is verified by missing check {json.encode(path)?}")?
      }
    }
  }
}

proc capability_tables() -> Result[Unit, Error] {
  let all = caps.capabilities()
  let table = caps.capability_table(all, fixture.all_switches(true))
  let evidence = caps.capability_evidence_table(all)
  for capability in all {
    xsh_test.has("table", table, f" {capability.label} |")?
    for path in capability.evidence.values() { xsh_test.has(capability.id, evidence, f"`{path}`")? }
  }
  for id in data.HARNESSES { xsh_test.has("table", table, f"| {caps.harness_label(id)} |")? }
}

proc dispatch(name: Str, f: Fixture) -> Result[Unit, Error] {
  match name {
    "a-root-route-pin-reaches-the-readme-and-json-export-only" => root_route_pin(f)
    "writer-lane-publication-renders-in-native-and-bridge-contracts" => writer_lane_publication(f)
    "higher-effort-is-allowed-only-on-a-weaker-child-model" => child_effort(f)
    "the-pi-interactive-default-is-the-go-high-profile" => pi_interactive_default()
    "the-pi-models-overlay-is-pinned-and-holds-no-credentials" => pi_models_overlay(f)
    "malformed-pi-models-overlays-are-refused" => malformed_overlays(f)
    "fx-settings-and-profiles-derive-from-the-go-pins" => fx_projection(f)
    "the-fx-worker-route-comes-first-with-its-pinned-runtime" => fx_worker_route(f)
    "xfx-worker-adds-no-bridge-routes" => xfx_worker_adds_no_bridge_routes(f)
    "xfx-settings-and-profiles-match-the-typed-policy" => xfx_projection(f)
    "check-mode-reports-stale-content-and-writes-nothing" => check_mode(f)
    "generation-preserves-authored-prose-and-settings" => authored_content(f)
    "opencode-failover-agents-mirror-their-tier" => opencode_failover(f)
    "markers-validate-before-any-output-is-written" => markers_first(f)
    "malformed-template-blocks-are-rejected" => malformed_blocks()
    "input-changes-after-planning-stop-every-write" => concurrent_edit(f)
    "a-concurrent-template-edit-stops-every-write" => concurrent_template_edit(f)
    "retired-roles-must-be-removed-explicitly" => retired_roles(f)
    "malformed-ownership-snapshots-are-refused" => malformed_snapshots(f)
    "provider-qualified-prohibited-models-are-refused" => prohibited_models(f)
    "prohibited-claude-aliases-are-refused" => prohibited_claude(f)
    "codex-native-pins-render-in-both-bridge-states" => codex_native(f)
    "codex-native-and-fallback-pins-cannot-drift" => codex_drift(f)
    "every-policy-dimension-reaches-an-output-or-is-refused" => dimensions(f)
    "a-disabled-harness-leaves-shared-instructions-and-returns" => disabled_harness(f)
    "disabled-harnesses-stay-documented-for-recovery" => recovery_sources(f)
    "every-harness-can-be-disabled" => everything_disabled(f)
    "disabled-pi-providers-leave-no-dangling-settings" => disabled_pi_providers(f)
    "native-writer-profiles-keep-their-scope-guard" => writer_guards()
    "native-parents-keep-direct-scope-checks" => native_parent_scope()
    "devin-modes-stay-native" => devin_modes(f)
    "contracts-render-the-shared-rules-from-one-source" => shared_contracts()
    "lean-budget-includes-bootstrap-before-writing" => lean_budget(f)
    "coordinator-lanes-follow-the-antigravity-and-codex-switches" => coordinator_lanes(f)
    "generated-destinations-stay-inside-the-checkout" => destinations(f)
    "every-capability-covers-every-harness-with-an-existing-check" => capability_coverage()
    "capability-tables-show-every-harness-and-check" => capability_tables()
    else => Err(xsh_test.TestError.Failed("unknown case"))
  }
}

proc in_fixture(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let root = fp"{scratch.host_path()?}/checkout"
  root.mkdir()?
  dispatch(name, Fixture(root:, paths: fixture.populate(source, root, fixture.enabled())?))
}

let wanted = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in wanted {
  if !xsh_test.report(name, in_fixture(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{wanted.len()} cases passed"
