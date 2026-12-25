import test from "node:test"
import assert from "node:assert/strict"
import { mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, unlinkSync, writeFileSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { POLICY, policyForHarnesses } from "../subagent-bridge/src/policy.ts"
import { GO_TIER_MODELS, FX_TIER_TOOLS } from "../subagent-bridge/src/tier-policy.ts"
import { HARNESS_IDS, SWITCH_IDS, type HarnessSwitches } from "../subagent-bridge/src/harnesses.ts"
import { main, renderOutputs, replaceBlocks, writeOutputs, CHILD_CEILING, LEAN_CONTRACTS, NATIVE_LANE_GUARD, NORMAL_CONTRACTS, TEMPLATE_PATHS, type Policy } from "./generate.ts"
import { SHARED_RULES } from "./contract-rules.ts"
import { HISTORICAL_SOURCES } from "./harness-context.ts"

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..")
const JSON_PATH = "tools/policy/policy.generated.json"
const PI_MODELS_PATH = "dotfiles/base/.pi/agent/models.json"
const PI_MODELS_TEMPLATE = "tools/policy/templates/pi-models.json"

const ALL_ENABLED = Object.fromEntries(SWITCH_IDS.map(id => [id, true])) as HarnessSwitches
const ENABLED_POLICY = policyForHarnesses(ALL_ENABLED)

function fixture(policy: Policy = POLICY) {
  const scratch = join(ROOT, ".work/tmp")
  mkdirSync(scratch, { recursive: true })
  const root = mkdtempSync(join(scratch, "policy-"))
  const initial = renderOutputs(ROOT, policy)
  for (const output of initial) {
    mkdirSync(dirname(join(root, output.path)), { recursive: true })
    writeFileSync(join(root, output.path), output.content)
  }
  return { root, paths: initial.map(output => output.path), close: () => rmSync(root, { recursive: true, force: true }) }
}

test("a root route pin change propagates to the README table and JSON export, leaving native policy untouched", () => {
  const f = fixture(ENABLED_POLICY)
  try {
    const policy: Policy = {
      ...ENABLED_POLICY,
      rootRoutes: { ...ENABLED_POLICY.rootRoutes, worker: [{ ...ENABLED_POLICY.rootRoutes.worker[0], model: "fixture-worker-model" }, ...ENABLED_POLICY.rootRoutes.worker.slice(1)] },
    }
    const outputs = renderOutputs(f.root, policy)
    const changed = outputs.filter(output => output.content !== output.previous)
    assert.deepEqual(changed.map(output => output.path), [JSON_PATH, "tools/subagent-bridge/README.md"])
    const table = changed.find(output => output.path === "tools/subagent-bridge/README.md")!
    assert.ok(table.content.includes("| worker | FX `opencode-go/fixture-worker-model` (`high`, runtime `0.0.21`) |"))
    const exported = JSON.parse(changed.find(output => output.path === JSON_PATH)!.content)
    assert.equal(exported.rootRoutes.worker[0].model, "fixture-worker-model")
    assert.deepEqual(exported.nativePi, ENABLED_POLICY.nativePi)
    assert.deepEqual(writeOutputs(f.root, outputs), changed.map(output => output.path))
    const mtimes = f.paths.map(path => statSync(join(f.root, path)).mtimeMs)
    assert.deepEqual(writeOutputs(f.root, renderOutputs(f.root, policy)), [])
    assert.deepEqual(f.paths.map(path => statSync(join(f.root, path)).mtimeMs), mtimes)
  } finally { f.close() }
})

test("writer lane publication renders in native and bridge worker contracts", () => {
  const f = fixture(ENABLED_POLICY)
  try {
    for (const bridge of [false, true]) {
      const policy = policyForHarnesses({ ...ALL_ENABLED, "subagent-bridge": bridge })
      const skill = renderOutputs(f.root, policy).find(output => output.path === "dotfiles/base/.agents/skills/orchestrate/SKILL.md")!.content
      const block = (name: string) => skill.split(`<!-- policy:begin ${name} -->`)[1]!.split(`<!-- policy:end ${name} -->`)[0]!
      for (const name of bridge ? ["native-scope", "bridge"] : ["native-scope"]) {
        assert.match(block(name), /must push the reviewed lane branch before terminal handoff/, name)
        assert.match(block(name), /force-push/, name)
        assert.doesNotMatch(block(name), /switch branches or push/, name)
      }
    }
  } finally { f.close() }
})

test("both bridge states allow higher effort only on a weaker child model", () => {
  const f = fixture(ENABLED_POLICY)
  try {
    for (const bridge of [false, true]) {
      const skill = renderOutputs(f.root, policyForHarnesses({ ...ALL_ENABLED, "subagent-bridge": bridge }))
        .find(output => output.path === "dotfiles/base/.agents/skills/orchestrate/SKILL.md")!.content
      const block = skill.split("<!-- policy:begin pin-check -->")[1]!.split("<!-- policy:end pin-check -->")[0]!
      assert.ok(block.includes(CHILD_CEILING), `bridge ${bridge}`)
      assert.match(block, /Never launch a stronger model/)
      assert.match(block, /A weaker model may use higher reasoning effort/)
      assert.match(block, /On the same model, cap reasoning effort at the parent's level/)
      assert.doesNotMatch(block, /no higher reasoning effort than this session/)
    }
  } finally { f.close() }
})

test("managed Pi interactive default matches the owner-selected OpenCode Go High profile", () => {
  const authored = JSON.parse(readFileSync(join(ROOT, TEMPLATE_PATHS[0]), "utf8"))
  const generated = JSON.parse(readFileSync(join(ROOT, "dotfiles/base/.pi/agent/settings.json"), "utf8"))
  for (const settings of [authored, generated]) {
    assert.equal(settings.defaultProvider, "opencode-go")
    assert.equal(settings.defaultModel, "deepseek-v4.1-flash")
    assert.equal(settings.defaultThinkingLevel, "high")
  }
})

test("Pi models overlay adds provider-verified muse-ember-1.1 and Token Pass 1214 without credentials or baseline overrides", () => {
  const f = fixture()
  try {
    const outputs = renderOutputs(f.root)
    const byPath = new Map(outputs.map(output => [output.path, output.content]))
    const text = byPath.get(PI_MODELS_PATH)!
    assert.equal(text, byPath.get(PI_MODELS_TEMPLATE))
    const config = JSON.parse(text)
    assert.deepEqual(Object.keys(config), ["$schema", "providers"])
    assert.equal(config.$schema, "https://pi.dev/schemas/models.schema.json")
    assert.deepEqual(Object.keys(config.providers), ["opencode-go", "vercel-ai-gateway"])
    const provider = config.providers["opencode-go"]
    assert.deepEqual(Object.keys(provider), ["models"])
    assert.deepEqual(provider.models, [{
      id: "muse-ember-1.1",
      name: "Muse Ember 1.1",
      api: "openai-responses",
      baseUrl: "https://opencode.ai/inference/go/openai/v1",
      reasoning: true,
      input: ["text", "image"],
      cost: { input: 0.07, output: 0.35, cacheRead: 0.002, cacheWrite: 0 },
      contextWindow: 1048576,
      maxTokens: 270000,
      thinkingLevelMap: { off: null, minimal: "minimal", low: "low", medium: "medium", high: "high", xhigh: "xhigh", max: "max" },
    }])
    const gateway = config.providers["vercel-ai-gateway"]
    assert.deepEqual(Object.keys(gateway), ["models"])
    assert.deepEqual(gateway.models, [{
      id: "deepseek/deepseek-v4.1-flash-1214",
      name: "DeepSeek V4.1 Flash 1214",
      api: "anthropic-messages",
      reasoning: true,
      input: ["text", "image"],
      cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
      contextWindow: 1048576,
      maxTokens: 262144,
      thinkingLevelMap: { off: "none", minimal: null, low: "low", medium: null, high: "high", xhigh: null, max: "max" },
      compat: { allowEmptySignature: true },
    }])
    assert.doesNotMatch(text, /apiKey|headers|sk-[A-Za-z0-9]|-free/)
    assert.deepEqual(writeOutputs(f.root, outputs), [])
  } finally { f.close() }
})

test("malformed Pi models overlays fail closed before writing projections", () => {
  const f = fixture()
  try {
    const templatePath = join(f.root, PI_MODELS_TEMPLATE)
    const modelsPath = join(f.root, PI_MODELS_PATH)
    type OverlayModel = { cost: Record<string, number>; thinkingLevelMap: Record<string, string | null>; [key: string]: unknown }
    type OverlayConfig = { providers: Record<string, { models: OverlayModel[]; [key: string]: unknown }> }
    const valid = JSON.parse(readFileSync(templatePath, "utf8")) as OverlayConfig
    const model = (config: OverlayConfig) => config.providers["opencode-go"].models[0]
    const provider = (config: OverlayConfig) => config.providers["opencode-go"]
    const gatewayModel = (config: OverlayConfig) => config.providers["vercel-ai-gateway"].models[0]
    const scenarios: [string, (config: OverlayConfig) => void][] = [
      ["provider credentials", config => { Reflect.set(provider(config), "apiKey", "fixture-only") }],
      ["provider base URL", config => { Reflect.set(provider(config), "baseUrl", "https://gateway.example/v1") }],
      ["model credentials", config => { Reflect.set(model(config), "apiKey", "sk-fixture") }],
      ["model headers", config => { Reflect.set(model(config), "headers", { Authorization: "Bearer fixture" }) }],
      ["unexpected provider", config => { config.providers.opencode = { models: [] } }],
      ["missing gateway provider", config => { Reflect.deleteProperty(config.providers, "vercel-ai-gateway") }],
      ["unexpected model", config => { Reflect.set(model(config), "id", "muse-ember-1.1-free") }],
      ["wrong API", config => { Reflect.set(model(config), "api", "openai-completions") }],
      ["wrong base URL", config => { Reflect.set(model(config), "baseUrl", "https://gateway.example/v1") }],
      ["zero cost", config => { model(config).cost = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 } }],
      ["invalid input", config => { Reflect.set(model(config), "input", ["text"]) }],
      ["invalid limits", config => { Reflect.set(model(config), "maxTokens", model(config).contextWindow) }],
      ["missing field", config => { Reflect.deleteProperty(model(config), "maxTokens") }],
      ["extra field", config => { Reflect.set(model(config), "compat", { sessionAffinityFormat: "openai-nosession" }) }],
      ["hidden supported effort", config => { model(config).thinkingLevelMap.max = null }],
      ["gateway base URL override", config => { Reflect.set(gatewayModel(config), "baseUrl", "https://gateway.example/v1") }],
      ["gateway wrong checkpoint", config => { Reflect.set(gatewayModel(config), "id", "deepseek/deepseek-v4.1-flash-1017") }],
      ["gateway wrong API", config => { Reflect.set(gatewayModel(config), "api", "openai-completions") }],
      ["gateway paid cost", config => { gatewayModel(config).cost = { input: 0.3, output: 1.2, cacheRead: 0.007, cacheWrite: 0 } }],
      ["gateway unsupported effort", config => { gatewayModel(config).thinkingLevelMap.medium = "medium" }],
      ["gateway missing compat", config => { Reflect.deleteProperty(gatewayModel(config), "compat") }],
    ]
    for (const [name, mutate] of scenarios) {
      const config = structuredClone(valid)
      mutate(config)
      writeFileSync(templatePath, JSON.stringify(config, null, 2) + "\n")
      const before = readFileSync(modelsPath, "utf8")
      assert.throws(() => renderOutputs(f.root), /Invalid Pi models overlay/, name)
      assert.equal(readFileSync(modelsPath, "utf8"), before, name)
    }
  } finally { f.close() }
})

test("FX interactive settings and native profiles derive from the shared Go pin policy", () => {
  const f = fixture()
  try {
    const outputs = renderOutputs(f.root)
    const byPath = new Map(outputs.map(output => [output.path, output.content]))
    const settingsPath = "tools/sync/fx-settings.json"
    const settingsText = byPath.get(settingsPath)!
    const settings = JSON.parse(settingsText)
    assert.equal(settings.provider, "opencode-go")
    assert.equal("credential_source" in settings, false)
    assert.deepEqual(settings.models, { "opencode-go": "deepseek-v4.1-flash" })
    assert.equal(settings.effort, "high")
    assert.equal(settings.permission_mode, "auto")
    assert.equal(settings.auto_upgrade, false)
    assert.equal(settings.session_titles, false)
    assert.equal(settings.context, true)
    assert.equal("review_model" in settings, false)
    assert.deepEqual(Object.keys(settings.providers), ["opencode-go"])
    const connection = settings.providers["opencode-go"]
    assert.equal(connection.protocol, "openai-chat-completions")
    assert.equal(connection.base_url, "https://opencode.ai/inference/go/openai/v1")
    assert.deepEqual(connection.auth, { type: "command", command: [...POLICY.fx.authCommand] })
    assert.deepEqual(connection.model_metadata["deepseek-v4.1-flash"], {
      context_window: 1000000,
      max_output_tokens: 384000,
      supports_tool_use: true,
      supports_vision: true,
      reasoning_efforts: {
        low: { thinking: { type: "enabled" }, reasoning_effort: "low" },
        high: { thinking: { type: "enabled" }, reasoning_effort: "high" },
        max: { thinking: { type: "enabled" }, reasoning_effort: "max" },
      },
    })
    assert.doesNotMatch(JSON.stringify(settings.providers), /gateway|spark|openrouter/i)
    assert.doesNotMatch(JSON.stringify(settings.models), /gateway|spark|openrouter/i)
    assert.doesNotMatch(settingsText, /sk-[A-Za-z0-9]/)
    assert.deepEqual(outputs.filter(output => output.path.startsWith("dotfiles/base/.fx/agents/")).map(output => output.path), [
      "dotfiles/base/.fx/agents/expert/profile.json",
      "dotfiles/base/.fx/agents/mechanic/profile.json",
      "dotfiles/base/.fx/agents/scout/profile.json",
      "dotfiles/base/.fx/agents/worker/profile.json",
    ])
    for (const tier of ["scout", "mechanic", "worker", "expert"] as const) {
      const profileText = byPath.get(`dotfiles/base/.fx/agents/${tier}/profile.json`)!
      const profile = JSON.parse(profileText)
      assert.equal(profile.description, POLICY.fx.profiles[tier].description)
      assert.equal(profile.model, GO_TIER_MODELS[tier].id)
      assert.equal(profile.effort, GO_TIER_MODELS[tier].variant)
      assert.deepEqual(profile.tools, FX_TIER_TOOLS[tier])
      assert.deepEqual(profile.mcp_servers, [])
      assert.ok(profile.tools.includes("toolbox"), tier)
      assert.equal(profile.tools.includes("shell"), tier !== "scout")
      assert.equal(profile.tools.includes("edit_file"), tier !== "scout")
      assert.equal(profile.tools.includes("write_file"), tier !== "scout")
      assert.doesNotMatch(profileText, /gateway|spark|openrouter/i)
    }
    assert.equal(POLICY.fx.openRouter.projected, false)
    assert.match(POLICY.fx.openRouter.reason, /provider connection/)
    for (const constraint of ["zdr", "data_collection", "require_parameters", "allow_fallbacks", "max_price"])
      assert.match(POLICY.fx.openRouter.reason, new RegExp(constraint))
    assert.match(POLICY.fx.openRouter.reason, /preflight/)
  } finally { f.close() }
})

test("the enabled FX worker route comes first, ahead of Codex and Pi, with its pinned runtime", () => {
  const f = fixture(ENABLED_POLICY)
  try {
    const outputs = renderOutputs(f.root, ENABLED_POLICY)
    const readme = outputs.find(output => output.path === "tools/subagent-bridge/README.md")!.content
    for (const tier of ["scout", "mechanic", "worker"] as const) {
      const routes = ENABLED_POLICY.rootRoutes[tier]
      assert.deepEqual(routes.map(route => route.executor), ["fx", "fx", "codex", "pi", "pi", "pi"])
      const fx = routes[0]!
      assert.deepEqual(fx, {
        executor: "fx", provider: "opencode-go", model: "deepseek-v4.1-flash",
        effort: { scout: "low", mechanic: "high", worker: "high" }[tier], runtimeVersion: "0.0.21",
      })
      assert.ok(readme.includes(`FX \`opencode-go/deepseek-v4.1-flash\` (\`${fx.effort}\`, runtime \`0.0.21\`)`), tier)
      assert.deepEqual(routes[1], {
        executor: "fx", provider: "gateway", model: "deepseek/deepseek-v4.1-flash-1214",
        effort: fx.effort, runtimeVersion: "0.0.21",
      })
      assert.ok(readme.includes(`FX \`gateway/deepseek/deepseek-v4.1-flash-1214\` (\`${fx.effort}\`, runtime \`0.0.21\`)`), tier)
    }
    assert.match(readme, /The FX worker runtime puts an FX route first on scout, mechanic and worker;/)
    assert.deepEqual(ENABLED_POLICY.rootRoutes.expert.map(route => route.executor), ["pi", "pi", "pi"])
    assert.deepEqual(ENABLED_POLICY.rootRoutes.expert.map(route => route.executor === "pi" ? route.providerID : null),
      ["opencode-go", "vercel-ai-gateway", "openrouter"])
    const json = JSON.parse(outputs.find(output => output.path === JSON_PATH)!.content)
    assert.deepEqual(json.rootRoutes.worker[0], ENABLED_POLICY.rootRoutes.worker[0])
    assert.deepEqual(json.fxWorker.targets, POLICY.fxWorker.targets)
    const disabledOutputs = renderOutputs(f.root, policyForHarnesses({ ...ALL_ENABLED, "fx-worker": false }))
    const disabledReadme = disabledOutputs.find(output => output.path === "tools/subagent-bridge/README.md")!.content
    assert.doesNotMatch(disabledReadme, /FX \`/)
    assert.doesNotMatch(disabledReadme, /FX worker runtime puts/)
  } finally { f.close() }
})

test("check mode detects stale generated content without repairing or rewriting any file", () => {
  const f = fixture()
  try {
    assert.equal(main(["--check"], f.root), 0)
    const path = join(f.root, "docs/pi.md")
    writeFileSync(path, readFileSync(path, "utf8").replace("gemini-4-carbon", "stale-policy-model"))
    const before = f.paths.map(path => readFileSync(join(f.root, path), "utf8"))
    const mtimes = f.paths.map(path => statSync(join(f.root, path)).mtimeMs)
    assert.equal(main(["--check"], f.root), 1)
    assert.deepEqual(f.paths.map(path => readFileSync(join(f.root, path), "utf8")), before)
    assert.deepEqual(f.paths.map(path => statSync(join(f.root, path)).mtimeMs), mtimes)
    assert.deepEqual(writeOutputs(f.root, renderOutputs(f.root)), ["docs/pi.md"])
    assert.equal(main(["--check"], f.root), 0)
  } finally { f.close() }
})

test("generation preserves authored prose, profile descriptions and unrelated JSON settings", () => {
  const f = fixture()
  try {
    const doc = join(f.root, "docs/pi.md")
    writeFileSync(doc, readFileSync(doc, "utf8") + "\nAuthored sentinel outside policy.\n")
    const profile = join(f.root, "dotfiles/base/.pi/agent/agents/scout.md")
    writeFileSync(profile, readFileSync(profile, "utf8").replace("description: Read-only inventory and evidence gathering.", "description: Authored sentinel."))
    const pi = join(f.root, "dotfiles/base/.pi/agent/settings.json")
    const source = join(f.root, TEMPLATE_PATHS[0])
    const authored = JSON.parse(readFileSync(source, "utf8"))
    authored.defaultModel = "owner-session-default"
    authored.subagents.agentOverrides.scout = { extra: "retained" }
    authored.subagents.modelScope.agents.scout = { extra: "retained" }
    writeFileSync(source, JSON.stringify(authored, null, 2) + "\n")
    const settings = JSON.parse(readFileSync(pi, "utf8"))
    settings.defaultModel = authored.defaultModel
    settings.subagents.agentOverrides.scout.extra = "retained"
    settings.subagents.modelScope.agents.scout.extra = "retained"
    const opencode = join(f.root, "dotfiles/base/.config/opencode/opencode.json")
    const native = JSON.parse(readFileSync(opencode, "utf8"))
    native.model = "owner-session-default"
    native.agents.scout.description = "Authored sentinel"
    native.agents.custom = { model: "owner-custom-agent" }
    writeFileSync(opencode, JSON.stringify(native, null, 2) + "\n")
    assert.deepEqual(writeOutputs(f.root, renderOutputs(f.root)), ["dotfiles/base/.pi/agent/settings.json"])
    assert.match(readFileSync(doc, "utf8"), /Authored sentinel outside policy/)
    assert.match(readFileSync(profile, "utf8"), /description: Authored sentinel/)
    assert.deepEqual(JSON.parse(readFileSync(pi, "utf8")), settings)
    assert.deepEqual(JSON.parse(readFileSync(opencode, "utf8")), native)
  } finally { f.close() }
})

test("OpenCode paid failover agents mirror primary tier settings and pins document the relaunch rule", () => {
  const f = fixture(ENABLED_POLICY)
  try {
    const output = (root: string, policy: Policy, path: string) =>
      renderOutputs(root, policy).find(candidate => candidate.path === path)!.content
    const openCode = JSON.parse(output(f.root, ENABLED_POLICY, "dotfiles/base/.config/opencode/opencode.json"))
    for (const [tier, pin] of Object.entries(ENABLED_POLICY.opencode.failover)) {
      const primary = openCode.agents[tier]
      const paid = openCode.agents[pin.agent]
      assert.equal(paid.model, `${pin.model}#${ENABLED_POLICY.opencode.efforts[tier as keyof typeof ENABLED_POLICY.opencode.efforts]}`)
      assert.equal(paid.mode, primary.mode)
      assert.deepEqual(paid.permissions, primary.permissions)
      assert.match(paid.description, new RegExp(`Paid fallback for the ${tier} tier`))
      assert.notEqual(paid.model, primary.model)
    }
    assert.equal(openCode.agents.worker.model, `${ENABLED_POLICY.opencode.models.worker}#${ENABLED_POLICY.opencode.efforts.worker}`)
    assert.equal(openCode.agents.expert.model, `${ENABLED_POLICY.opencode.models.expert}#${ENABLED_POLICY.opencode.efforts.expert}`)
    assert.equal("worker-paid" in openCode.agents, false)
    assert.equal("expert-paid" in openCode.agents, false)
    for (const bridge of [false, true]) {
      const policy = policyForHarnesses({ ...ALL_ENABLED, "subagent-bridge": bridge })
      const pins = output(f.root, policy, "dotfiles/base/.agents/skills/orchestrate/references/pins.md")
      assert.match(pins, /FreeUsageLimitError/)
      assert.match(pins, /Free usage limit reached/)
      assert.match(pins, /relaunch the same brief at the same tier and effort/)
      for (const [tier, pin] of Object.entries(policy.opencode.failover)) {
        const effort = policy.opencode.efforts[tier as keyof typeof policy.opencode.efforts]
        assert.ok(pins.includes(`\`${tier}\` uses \`${pin.agent}\` (\`${pin.model}\` at \`${effort}\`)`), `${bridge}: ${tier}`)
      }
      const instructions = output(f.root, policy, "dotfiles/base/.config/opencode/AGENTS.md")
      assert.match(instructions, /If a scout or mechanic free-pin launch fails before any work/)
    }
    const disabledPins = output(f.root, policyForHarnesses({ ...ALL_ENABLED, opencode: false }),
      "dotfiles/base/.agents/skills/orchestrate/references/pins.md")
    assert.doesNotMatch(disabledPins, /scout-paid|mechanic-paid|OpenCode exception/)
    const openCodePath = join(f.root, "dotfiles/base/.config/opencode/opencode.json")
    const native = JSON.parse(readFileSync(openCodePath, "utf8"))
    delete native.agents["scout-paid"]
    writeFileSync(openCodePath, JSON.stringify(native, null, 2) + "\n")
    const rebuilt = JSON.parse(output(f.root, ENABLED_POLICY, "dotfiles/base/.config/opencode/opencode.json"))
    assert.equal(rebuilt.agents["scout-paid"].model, "opencode-go/hy4-flash#high")
    assert.deepEqual(rebuilt.agents["scout-paid"].permissions, rebuilt.agents.scout.permissions)
  } finally { f.close() }
})

test("all markers validate before any output is written", () => {
  const f = fixture()
  try {
    const path = join(f.root, "docs/agent-setup.md")
    writeFileSync(path, readFileSync(path, "utf8").replace("policy:begin routing-summary", "policy:begin unknown"))
    const before = f.paths.map(path => readFileSync(join(f.root, path), "utf8"))
    assert.throws(() => writeOutputs(f.root, renderOutputs(f.root)), /Unknown generated policy block/)
    assert.deepEqual(f.paths.map(path => readFileSync(join(f.root, path), "utf8")), before)
  } finally { f.close() }
})

test("missing, duplicate, nested, malformed and unknown template blocks are rejected", () => {
  const valid = "before\n<!-- policy:begin rule -->\nold\n<!-- policy:end rule -->\nafter\n"
  assert.match(replaceBlocks(valid, { rule: "new" }), /before[\s\S]*new[\s\S]*after/)
  for (const invalid of [
    valid.replace("<!-- policy:end rule -->", ""), valid + valid,
    valid.replace("old", "<!-- policy:begin rule -->"), valid.replace("begin rule", "begin Rule"),
    valid.replaceAll("rule", "unknown"), valid.replace("begin rule", "end rule"),
  ]) assert.throws(() => replaceBlocks(invalid, { rule: "new" }), /generated policy|policy marker/)
})

test("generation refuses input changes after planning instead of overwriting concurrent edits", () => {
  const f = fixture()
  try {
    const outputs = renderOutputs(f.root)
    const path = join(f.root, "docs/pi.md")
    const edited = readFileSync(path, "utf8") + "\nConcurrent author edit.\n"
    writeFileSync(path, edited)
    assert.throws(() => writeOutputs(f.root, outputs), /input changed while rendering/)
    assert.equal(readFileSync(path, "utf8"), edited)
  } finally { f.close() }
})

test("a concurrent template edit rejects stale projections before writing any output", () => {
  const f = fixture(ENABLED_POLICY)
  try {
    const policy = structuredClone(ENABLED_POLICY)
    Reflect.set(policy.rootRoutes.worker[0], "model", "pending-route-update")
    const outputs = renderOutputs(f.root, policy)
    const source = join(f.root, TEMPLATE_PATHS[0])
    const authored = JSON.parse(readFileSync(source, "utf8"))
    authored.defaultModel = "concurrent-owner-choice"
    const edited = JSON.stringify(authored, null, 2) + "\n"
    writeFileSync(source, edited)
    const before = f.paths.map(path => readFileSync(join(f.root, path), "utf8"))
    assert.throws(() => writeOutputs(f.root, outputs), /input changed while rendering: tools\/policy\/templates\/pi-settings\.json/)
    assert.deepEqual(f.paths.map(path => readFileSync(join(f.root, path), "utf8")), before)
    assert.equal(readFileSync(source, "utf8"), edited)
  } finally { f.close() }
})

test("retired roles cannot silently survive in native profiles or harness configuration", () => {
  const f = fixture()
  try {
    const policy = structuredClone(POLICY)
    Reflect.set(policy, "tiers", policy.tiers.filter(tier => tier !== "mechanic"))
    for (const record of [policy.rootRoutes, policy.nativePi.goModels, policy.nativePi.tools,
      policy.nativePi.delegation, policy.nativePi.openRouterModels, policy.nativePi.openRouterAgentNames,
      policy.nativePi.openRouterDelegation, policy.nativePi.tokenPassModels, policy.nativePi.tokenPassAgentNames, policy.nativePi.tokenPassDelegation, policy.opencode.models, policy.opencode.efforts, policy.opencode.failover,
      policy.nativeFallback.claudeModels, policy.nativeFallback.codexModels, policy.nativeFallback.codexEfforts,
      policy.codexNative, policy.claudeNative, policy.fx.profiles])
      Reflect.deleteProperty(record, "mechanic")
    for (const record of [policy.nativePi.delegation, policy.nativePi.openRouterDelegation, policy.nativePi.tokenPassDelegation])
      for (const [tier, children] of Object.entries(record))
        Reflect.set(record, tier, (children as readonly string[]).filter(child => child !== "mechanic" && child !== "openrouter-mechanic" && child !== "token-pass-mechanic"))
    Reflect.set(policy.nativeFallback, "tiers", policy.nativeFallback.tiers.filter(tier => tier !== "mechanic"))
    const before = f.paths.map(path => readFileSync(join(f.root, path), "utf8"))
    assert.throws(() => renderOutputs(f.root, policy), /Retired native profile mechanic: explicitly remove/)
    assert.deepEqual(f.paths.map(path => readFileSync(join(f.root, path), "utf8")), before)
    unlinkSync(join(f.root, "dotfiles/base/.pi/agent/agents/mechanic.md"))
    unlinkSync(join(f.root, "dotfiles/base/.pi/agent/agents/openrouter-mechanic.md"))
    unlinkSync(join(f.root, "dotfiles/base/.pi/agent/agents/token-pass-mechanic.md"))
    const settingsPath = join(f.root, "dotfiles/base/.pi/agent/settings.json")
    const settings = JSON.parse(readFileSync(settingsPath, "utf8"))
    delete settings.subagents.agentOverrides.mechanic
    delete settings.subagents.modelScope.agents.mechanic
    delete settings.subagents.agentOverrides["openrouter-mechanic"]
    delete settings.subagents.agentOverrides["token-pass-mechanic"]
    delete settings.subagents.modelScope.agents["openrouter-mechanic"]
    delete settings.subagents.modelScope.agents["token-pass-mechanic"]
    writeFileSync(settingsPath, JSON.stringify(settings, null, 2) + "\n")
    assert.throws(() => renderOutputs(f.root, policy), /Retired OpenCode tier mechanic: explicitly remove/)
    const openCodePath = join(f.root, "dotfiles/base/.config/opencode/opencode.json")
    const openCode = JSON.parse(readFileSync(openCodePath, "utf8"))
    delete openCode.agents.mechanic
    writeFileSync(openCodePath, JSON.stringify(openCode, null, 2) + "\n")
    assert.throws(() => renderOutputs(f.root, policy), /Retired OpenCode failover agent mechanic-paid: explicitly remove/)
    delete openCode.agents["mechanic-paid"]
    writeFileSync(openCodePath, JSON.stringify(openCode, null, 2) + "\n")
    assert.throws(() => renderOutputs(f.root, policy), /Retired FX native profile mechanic: explicitly remove dotfiles\/base\/\.fx\/agents\/mechanic\/profile\.json/)
    unlinkSync(join(f.root, "dotfiles/base/.fx/agents/mechanic/profile.json"))
    const outputs = renderOutputs(f.root, policy)
    assert.ok(!outputs.some(output => output.path.endsWith("agents/mechanic.md")))
    assert.ok(!outputs.some(output => output.path.includes("/.fx/agents/mechanic/")))
    for (const output of outputs) {
      if (output.path === "dotfiles/base/.agents/skills/orchestrate/references/pins.md") {
        assert.ok(output.content.includes("| mechanic | `usr-mechanic` |"))
        continue
      }
      assert.ok(!output.content.includes("| mechanic |"), output.path)
    }
    writeOutputs(f.root, outputs)
    assert.deepEqual(writeOutputs(f.root, renderOutputs(f.root, policy)), [])
  } finally { f.close() }
})

test("malformed prior ownership snapshots fail before changing files", () => {
  const f = fixture()
  try {
    for (const invalid of ["{", JSON.stringify({ schema_version: 99 }),
      JSON.stringify({ ...POLICY, nativePi: { ...POLICY.nativePi, agentNames: { worker: "../foreign" } } })]) {
      writeFileSync(join(f.root, JSON_PATH), invalid)
      const before = f.paths.map(path => readFileSync(join(f.root, path), "utf8"))
      assert.throws(() => writeOutputs(f.root, renderOutputs(f.root)))
      assert.deepEqual(f.paths.map(path => readFileSync(join(f.root, path), "utf8")), before)
    }
  } finally { f.close() }
})

test("provider-qualified prohibited models fail before any projection is written", () => {
  const f = fixture(ENABLED_POLICY)
  try {
    const before = f.paths.map(path => readFileSync(join(f.root, path), "utf8"))
    for (const model of ["gemini-4-carbon-high", "google/gemini-4-carbon-high", "antigravity/gemini-4-carbon-xhigh", "claude-fable-5-2", "anthropic/claude-fable-5-2"]) {
      const policy: Policy = {
        ...ENABLED_POLICY,
        rootRoutes: { ...ENABLED_POLICY.rootRoutes, worker: [{ ...ENABLED_POLICY.rootRoutes.worker[0], model }, ...ENABLED_POLICY.rootRoutes.worker.slice(1)] },
      }
      assert.throws(() => writeOutputs(f.root, renderOutputs(f.root, policy)), /Prohibited model in active policy/)
      assert.deepEqual(f.paths.map(path => readFileSync(join(f.root, path), "utf8")), before)
    }
  } finally { f.close() }
})

test("prohibited native Claude aliases cannot be projected", () => {
  const f = fixture()
  try {
    for (const model of ["fable", "claude-fable-5-2"]) {
      const policy = structuredClone(POLICY)
      Reflect.set(policy.nativeFallback.claudeModels, "worker", model)
      assert.throws(() => renderOutputs(f.root, policy), /Prohibited model in active policy/)
    }
  } finally { f.close() }
})

test("Codex native pins render in both bridge states and disappear when Codex is disabled", () => {
  const f = fixture()
  try {
    for (const bridge of [false, true]) {
      const policy = policyForHarnesses({ ...ALL_ENABLED, "subagent-bridge": bridge })
      const outputs = renderOutputs(f.root, policy)
      const skill = outputs.find(output => output.path === "dotfiles/base/.agents/skills/orchestrate/SKILL.md")!.content
      const pins = outputs.find(output => output.path === "dotfiles/base/.agents/skills/orchestrate/references/pins.md")!.content
      const native = pins.split("**Codex native subagents:**")[1]!.split("<!-- policy:end native-parents -->")[0]!
      for (const [tier, pin] of Object.entries(policy.codexNative))
        assert.ok(native.includes(`${tier}: \`${pin.model}\` (\`${pin.effort}\`)`), `${bridge}: ${tier}`)
      assert.match(native, /Pass both on every spawn/)
      assert.equal(native.includes("`USR_DELEGATION=native`"), bridge)
      if (bridge) assert.match(native, /`expert` and `god` assignments always use these native lanes/)
      assert.match(skill, /`god` tier is native to Codex and Claude Code only and never a bridge tier/)
      const disabled = renderOutputs(f.root, policyForHarnesses({ ...policy.harnesses, codex: false }))
      const disabledPins = disabled.find(output => output.path === "dotfiles/base/.agents/skills/orchestrate/references/pins.md")!.content
      assert.doesNotMatch(disabledPins, /Codex native subagents|gpt-6\.2-(astra|sol)|gpt-6\.1-terra/)
    }
  } finally { f.close() }
})

test("Codex native and lower fallback pins cannot drift or silently omit a role", () => {
  const f = fixture()
  try {
    for (const mutation of [
      (policy: Policy) => Reflect.set(policy.nativeFallback.codexModels, "worker", "wrong-model"),
      (policy: Policy) => Reflect.set(policy.codexNative.worker, "effort", "low"),
    ]) {
      const policy = structuredClone(POLICY)
      mutation(policy)
      assert.throws(() => renderOutputs(f.root, policy), /Codex native and fallback pins disagree/)
    }
    for (const mutation of [
      (policy: Policy) => Reflect.deleteProperty(policy.codexNative, "god"),
      (policy: Policy) => Reflect.set(policy.codexNative, "unconfigured", { model: "fixture", effort: "high" }),
    ]) {
      const policy = structuredClone(POLICY)
      mutation(policy)
      assert.throws(() => renderOutputs(f.root, policy), /Codex native pins must cover/)
    }
  } finally { f.close() }
})

type Pin = { providerID: string; id: string; variant: string }
type MutablePolicy = {
  rootRoutes: Record<string, Array<{ executor: string; providerID?: string; provider?: string; model: string; effort: string; runtimeVersion?: string }>>
  nativePi: {
    goModels: Record<string, Pin>
    delegation: Record<string, string[]>; tools: Record<string, string[]>
    maxSubagentDepth: number; modelAllowlist: string[]
    openRouterModels: Record<string, Pin>
    tokenPassModels: Record<string, Pin>
    tokenPassDelegation: Record<string, string[]>
    openRouterDelegation: Record<string, string[]>
    openRouterRouting: { zdr: boolean; data_collection: string; require_parameters: boolean; allow_fallbacks: boolean; max_price: { prompt: string; completion: string } }
  }
  opencode: {
    models: Record<string, string>
    efforts: Record<string, string>
    failover: Record<string, { agent: string; model: string }>
  }
  commandNative: Record<string, { name: string; model: string; effort?: string }>
  devinNative: Record<string, { name: string; model: string; effort: string }>
  devinSession: { mode: string; model: string; subagentModel: string | null }
  copilotNative: Record<string, { name: string; model: string; effort: string }>
  codexNative: Record<string, { model: string; effort: string }>
  claudeNative: Record<string, { model: string; effort?: string }>
  nativeFallback: { tiers: string[]; claudeModels: Record<string, string>; codexModels: Record<string, string>; codexEfforts: Record<string, string> }
  antigravityDirect: { models: string[]; main: { model: string; effort: string }; interactive: { model: string; effort: string }; god: { model: string; effort: string }; tiers: Record<string, { name: string; model: string; effort: string; selector: string }>; manualCarbon: string }
  fx: {
    protocol: string
    baseUrl: string
    contextWindow: number
    maxOutputTokens: number
    supportsToolUse: boolean
    supportsVision: boolean
    interactiveEffort: string
    authCommand: string[]
    reasoningEfforts: Record<string, Record<string, unknown>>
    profileMcpServers: string[]
    profiles: Record<string, { description: string; tools: string[] }>
    openRouter: { projected: boolean; reason: string }
  }
  bannedModels: string[]
}
type Dimension = { name: string; mutate: (policy: MutablePolicy) => void; rejects?: RegExp }

const FIXTURE_MODEL = "fixture-model"
const otherEffort = (value: string) => (["low", "medium", "high", "xhigh", "max"] as const).find(effort => effort !== value)!
const dimensions: Dimension[] = [
  { name: "Devin session model", mutate: p => { p.devinSession.model = FIXTURE_MODEL }, rejects: /Devin session policy disagrees/ },
  { name: "Devin session mode", mutate: p => { p.devinSession.mode = "fusion" }, rejects: /Devin session policy disagrees/ },
  { name: "Devin subagent model", mutate: p => { p.devinSession.subagentModel = null }, rejects: /Devin session policy disagrees/ },
  ...(["scout", "mechanic", "worker"] as const).flatMap(tier => [
    { name: "bridge codex " + tier + " model", mutate: (p: MutablePolicy) => { p.rootRoutes[tier].find(route => route.executor === "codex")!.model = FIXTURE_MODEL } },
    { name: "bridge codex " + tier + " effort", mutate: (p: MutablePolicy) => {
      const route = p.rootRoutes[tier].find(candidate => candidate.executor === "codex")!
      route.effort = otherEffort(route.effort)
    } },
    { name: "bridge Pi OpenCode Go " + tier + " model", mutate: (p: MutablePolicy) => {
      p.rootRoutes[tier].find(route => route.executor === "pi" && route.providerID === "opencode-go")!.model = FIXTURE_MODEL
    } },
  ]),
  ...([
    ["OpenCode Go", "opencode-go"],
    ["Token Pass", "vercel-ai-gateway"],
    ["OpenRouter", "openrouter"],
  ] as const).flatMap(([label, provider]) => [
    { name: "expert " + label + " route model", mutate: (p: MutablePolicy) => {
      p.rootRoutes.expert.find(route => route.executor === "pi" && route.providerID === provider)!.model = FIXTURE_MODEL
    } },
    { name: "expert " + label + " route effort", mutate: (p: MutablePolicy) => {
      const route = p.rootRoutes.expert.find(candidate => candidate.executor === "pi" && candidate.providerID === provider)!
      route.effort = otherEffort(route.effort)
    } },
  ]),

  ...(["scout", "mechanic", "worker"] as const).flatMap(tier => [
    { name: "terminal " + tier + " model", mutate: (p: MutablePolicy) => { p.rootRoutes[tier].at(-1)!.model = FIXTURE_MODEL } },
    { name: "terminal " + tier + " effort", mutate: (p: MutablePolicy) => {
      const route = p.rootRoutes[tier].at(-1)!
      route.effort = otherEffort(route.effort)
    } },
  ]),

  ...(["scout", "mechanic", "worker", "expert", "god"] as const).flatMap(tier => [
    { name: "Codex native " + tier + " model", mutate: (p: MutablePolicy) => {
      p.codexNative[tier].model = FIXTURE_MODEL
      if (tier in p.nativeFallback.codexModels) p.nativeFallback.codexModels[tier] = FIXTURE_MODEL
    } },
    { name: "Codex native " + tier + " effort", mutate: (p: MutablePolicy) => {
      const effort = otherEffort(p.codexNative[tier].effort)
      p.codexNative[tier].effort = effort
      if (tier in p.nativeFallback.codexEfforts) p.nativeFallback.codexEfforts[tier] = effort
    } },
  ]),
  { name: "Codex native banned model", mutate: p => { p.codexNative.god.model = "gpt-6.1-astra-high" }, rejects: /Prohibited model in active policy/ },
  { name: "Codex native banned retired Astra 6.2", mutate: p => { p.codexNative.god.model = "gpt-6.2-astra-high" }, rejects: /Prohibited model in active policy/ },
  { name: "Codex native banned Astra 6", mutate: p => { p.codexNative.worker.model = "gpt-6-astra-high" }, rejects: /Prohibited model in active policy/ },

  ...(["scout", "mechanic", "worker", "expert"] as const).flatMap(tier => [
    { name: "Copilot " + tier + " model", mutate: (p: MutablePolicy) => { p.copilotNative[tier].model = FIXTURE_MODEL } },
    { name: "Copilot " + tier + " effort", mutate: (p: MutablePolicy) => { p.copilotNative[tier].effort = otherEffort(p.copilotNative[tier].effort) } },
  ]),
  { name: "Copilot banned model", mutate: p => { p.copilotNative.worker.model = "claude-fable-5-2" }, rejects: /Prohibited model in active policy/ },
  { name: "Copilot Auto model", mutate: p => { p.copilotNative.scout.model = "auto" }, rejects: /cannot use Auto/ },
  { name: "Copilot uppercase Auto model", mutate: p => { p.copilotNative.scout.model = "Auto" }, rejects: /cannot use Auto/ },
  { name: "Copilot case-insensitive banned model", mutate: p => { p.copilotNative.worker.model = "Anthropic/Claude-Fable-5-2" }, rejects: /Prohibited model in active policy/ },
  ...(["scout", "mechanic", "worker", "expert"] as const).flatMap(tier => [
    { name: "Devin native " + tier + " model", mutate: (p: MutablePolicy) => { p.devinNative[tier].model = FIXTURE_MODEL }, rejects: /does not pin the matching SWE-2\.1 variant/ },
    { name: "Devin native " + tier + " effort", mutate: (p: MutablePolicy) => { p.devinNative[tier].effort = otherEffort(p.devinNative[tier].effort) }, rejects: /does not pin the matching SWE-2\.1 variant/ },
  ]),
  { name: "Devin native mismatched pin", mutate: p => { p.devinNative.expert.model = "swe-2-1-high" }, rejects: /does not pin the matching SWE-2\.1 variant/ },
  ...(["scout", "mechanic", "worker", "expert"] as const).map(tier =>
    ({ name: "opencode " + tier + " model", mutate: (p: MutablePolicy) => { p.opencode.models[tier] = "opencode/fixture-free" } })),
  { name: "opencode scout effort", mutate: p => { p.opencode.efforts.scout = otherEffort(p.opencode.efforts.scout) } },
  { name: "opencode mechanic effort", mutate: p => { p.opencode.efforts.mechanic = otherEffort(p.opencode.efforts.mechanic) } },
  { name: "opencode worker effort", mutate: p => { p.opencode.efforts.worker = otherEffort(p.opencode.efforts.worker) } },
  { name: "opencode expert effort", mutate: p => { p.opencode.efforts.expert = otherEffort(p.opencode.efforts.expert) } },
  { name: "opencode scout failover agent", mutate: p => { p.opencode.failover.scout.agent = "scout-paid-alt" }, rejects: /Retired OpenCode failover agent scout-paid/ },
  { name: "opencode scout failover model", mutate: p => { p.opencode.failover.scout.model = "opencode-go/fixture-paid" } },
  { name: "opencode scout failover banned model", mutate: p => { p.opencode.failover.scout.model = "gemini-4-carbon-high" }, rejects: /Prohibited model in active policy/ },
  { name: "opencode scout failover tier collision", mutate: p => { p.opencode.failover.scout.agent = "scout" }, rejects: /collides with tier agent/ },
  { name: "opencode scout failover duplicate agent", mutate: p => { p.opencode.failover.mechanic.agent = p.opencode.failover.scout.agent }, rejects: /Duplicate OpenCode failover agent name/ },
  { name: "opencode mechanic failover model", mutate: p => { p.opencode.failover.mechanic.model = "opencode-go/fixture-paid" } },

  { name: "native fallback order", mutate: p => { p.nativeFallback.tiers = ["worker", "scout", "mechanic"] } },
  { name: "native fallback scout Claude model", mutate: p => { p.nativeFallback.claudeModels.scout = "opus" } },
  { name: "native fallback mechanic Claude model", mutate: p => { p.nativeFallback.claudeModels.mechanic = "haiku" } },
  { name: "native fallback worker Claude model", mutate: p => { p.nativeFallback.claudeModels.worker = "opus" } },
  ...(["scout", "mechanic", "worker"] as const).map(tier => ({ name: "Claude native " + tier + " effort", mutate: (p: MutablePolicy) => { p.claudeNative[tier].effort = otherEffort(p.claudeNative[tier].effort!) } })),
  { name: "Claude native mechanic without effort", mutate: p => { Reflect.deleteProperty(p.claudeNative.mechanic, "effort") }, rejects: /Claude native mechanic pin requires an effort/ },
  { name: "Claude native expert model", mutate: p => { p.claudeNative.expert.model = FIXTURE_MODEL } },
  { name: "Claude native expert effort", mutate: p => { p.claudeNative.expert.effort = "high" } },
  { name: "Claude native banned model", mutate: p => { p.claudeNative.expert.model = "claude-fable-5-2" }, rejects: /Prohibited model in active policy/ },
  { name: "Claude native expert without effort", mutate: p => { Reflect.deleteProperty(p.claudeNative.expert, "effort") }, rejects: /Claude native expert pin requires an effort/ },
  { name: "Claude native expert effort undefined", mutate: p => { p.claudeNative.expert.effort = undefined }, rejects: /Claude native expert pin requires an effort/ },
  { name: "Claude native missing expert", mutate: p => { Reflect.deleteProperty(p.claudeNative, "expert") }, rejects: /Claude native pins must cover/ },
  { name: "Claude native missing god", mutate: p => { Reflect.deleteProperty(p.claudeNative, "god") }, rejects: /Claude native pins must cover/ },
  { name: "Claude native god without effort", mutate: p => { Reflect.deleteProperty(p.claudeNative.god, "effort") }, rejects: /Claude native god pin requires an effort/ },
  { name: "Claude native god effort", mutate: p => { p.claudeNative.god.effort = "high" } },
  { name: "Claude native god model", mutate: p => { p.claudeNative.god.model = FIXTURE_MODEL } },
  ...(["scout", "mechanic", "worker"] as const).flatMap(tier => [
    { name: "native fallback Codex " + tier + " model drift", mutate: (p: MutablePolicy) => { p.nativeFallback.codexModels[tier] = FIXTURE_MODEL }, rejects: /Codex native and fallback pins disagree/ },
    { name: "native fallback Codex " + tier + " effort drift", mutate: (p: MutablePolicy) => { p.nativeFallback.codexEfforts[tier] = "low" }, rejects: /Codex native and fallback pins disagree/ },
  ]),

  { name: "antigravity direct first model", mutate: p => { p.antigravityDirect.models[0] = "fixture-direct-a" } },
  { name: "antigravity direct second model", mutate: p => { p.antigravityDirect.models[1] = "fixture-direct-b" } },
  { name: "antigravity direct list length", mutate: p => { p.antigravityDirect.models.push("fixture-direct-c") } },
  { name: "antigravity main model", mutate: p => { p.antigravityDirect.main.model = "fixture-main-model" } },
  { name: "antigravity god model", mutate: p => { p.antigravityDirect.god.model = "fixture-god-model" } },
  { name: "antigravity worker model", mutate: p => { p.antigravityDirect.tiers.worker.model = "fixture-worker-model" } },
  { name: "antigravity scout effort", mutate: p => { const scout = p.antigravityDirect.tiers.scout; scout.effort = scout.effort === "medium" ? "low" : "medium" } },
  { name: "antigravity native selector", mutate: p => { p.antigravityDirect.tiers.mechanic.selector = "pro" } },
  { name: "antigravity manual Carbon", mutate: p => { p.antigravityDirect.manualCarbon = "fixture-carbon-model" } },
  { name: "antigravity invalid selector", mutate: p => { p.antigravityDirect.tiers.worker.selector = "invalid" }, rejects: /Invalid Antigravity CLI model selector/ },

  { name: "banned family list", mutate: p => { p.bannedModels = ["gemini-4-carbon"] } },
  { name: "banned family covering the direct Antigravity model", mutate: p => { p.bannedModels.push("gemini-helium") }, rejects: /Prohibited model in active policy/ },
  { name: "banned family covering a Pi route", mutate: p => { p.bannedModels.push("deepseek-v4.1-flash") }, rejects: /Prohibited model in active policy/ },

  { name: "native scout model", mutate: p => { p.nativePi.goModels.scout.id = FIXTURE_MODEL } },
  { name: "native scout provider", mutate: p => { p.nativePi.goModels.scout.providerID = "fixture-provider" }, rejects: /FX profiles share one provider connection/ },
  { name: "native scout variant", mutate: p => { p.nativePi.goModels.scout.variant = "high" } },
  { name: "native mechanic model", mutate: p => { p.nativePi.goModels.mechanic.id = FIXTURE_MODEL } },
  { name: "native mechanic variant", mutate: p => { p.nativePi.goModels.mechanic.variant = "low" } },
  { name: "native worker model", mutate: p => { p.nativePi.goModels.worker.id = FIXTURE_MODEL } },
  { name: "native worker variant", mutate: p => { p.nativePi.goModels.worker.variant = "low" } },
  { name: "native expert model", mutate: p => { p.nativePi.goModels.expert.id = FIXTURE_MODEL } },
  { name: "native expert variant", mutate: p => { p.nativePi.goModels.expert.variant = "low" } },
  { name: "native banned model", mutate: p => { p.nativePi.goModels.worker.id = "gemini-4-carbon-high" }, rejects: /Prohibited model in active policy/ },
  { name: "scout delegation", mutate: p => { p.nativePi.delegation.scout.push("mechanic") } },
  { name: "mechanic delegation", mutate: p => { p.nativePi.delegation.mechanic = ["mechanic"] } },
  { name: "worker delegation", mutate: p => { p.nativePi.delegation.worker.pop() } },
  { name: "expert delegation", mutate: p => { p.nativePi.delegation.expert.shift() } },
  { name: "delegation to an unknown profile", mutate: p => { p.nativePi.delegation.scout.push("unknown-profile") }, rejects: /Unknown descendant in scout/ },

  { name: "scout tools", mutate: p => { p.nativePi.tools.scout.push("fixture-tool") } },
  { name: "mechanic tools", mutate: p => { p.nativePi.tools.mechanic.push("fixture-tool") } },
  { name: "worker tools", mutate: p => { p.nativePi.tools.worker.pop() } },
  { name: "expert tools", mutate: p => { p.nativePi.tools.expert.shift() } },

  { name: "native depth", mutate: p => { p.nativePi.maxSubagentDepth = 3 } },
  { name: "invalid native depth", mutate: p => { p.nativePi.maxSubagentDepth = 0 }, rejects: /Invalid native Pi depth/ },
  { name: "native model allowlist", mutate: p => { p.nativePi.modelAllowlist.push("opencode-go/fixture-model") } },
  { name: "openrouter scout model", mutate: p => { p.nativePi.openRouterModels.scout.id = FIXTURE_MODEL } },
  { name: "openrouter worker variant", mutate: p => { p.nativePi.openRouterModels.worker.variant = "low" } },
  { name: "openrouter delegation", mutate: p => { p.nativePi.openRouterDelegation.worker.pop() } },
  { name: "token pass scout model", mutate: p => { p.nativePi.tokenPassModels.scout.id = FIXTURE_MODEL } },
  { name: "token pass worker variant", mutate: p => { p.nativePi.tokenPassModels.worker.variant = "low" } },
  { name: "token pass delegation", mutate: p => { p.nativePi.tokenPassDelegation.worker.pop() } },
  { name: "openrouter routing weakened", mutate: p => { p.nativePi.openRouterRouting.zdr = false }, rejects: /OpenRouter routing/ },

  ...(["scout", "mechanic", "worker"] as const).flatMap(tier => [
    { name: "FX " + tier + " worker route model", mutate: (p: MutablePolicy) => {
      p.rootRoutes[tier].find(route => route.executor === "fx")!.model = FIXTURE_MODEL
    } },
    { name: "FX " + tier + " worker route effort", mutate: (p: MutablePolicy) => {
      const route = p.rootRoutes[tier].find(candidate => candidate.executor === "fx")!
      route.effort = otherEffort(route.effort)
    } },
    { name: "FX " + tier + " worker route provider", mutate: (p: MutablePolicy) => {
      p.rootRoutes[tier].find(route => route.executor === "fx")!.provider = "fixture-provider"
    } },
    { name: "FX " + tier + " worker route runtime", mutate: (p: MutablePolicy) => {
      p.rootRoutes[tier].find(route => route.executor === "fx")!.runtimeVersion = "9.9.9"
    } },
  ]),
  { name: "FX protocol", mutate: p => { p.fx.protocol = "invalid-protocol" }, rejects: /Invalid FX protocol/ },
  { name: "FX base URL", mutate: p => { p.fx.baseUrl = "https://fixture.example/v1" } },
  { name: "FX base URL gateway", mutate: p => { p.fx.baseUrl = "https://gateway.example/v1" }, rejects: /Invalid FX connection URL/ },
  { name: "FX context window", mutate: p => { p.fx.contextWindow = 2000000 } },
  { name: "FX max output tokens", mutate: p => { p.fx.maxOutputTokens = 128000 } },
  { name: "FX max output tokens beyond context", mutate: p => { p.fx.maxOutputTokens = p.fx.contextWindow }, rejects: /Invalid FX max output tokens/ },
  { name: "FX tool use capability", mutate: p => { p.fx.supportsToolUse = false } },
  { name: "FX vision capability", mutate: p => { p.fx.supportsVision = false } },
  { name: "FX interactive effort", mutate: p => { p.fx.interactiveEffort = "low" } },
  { name: "FX auth command", mutate: p => { p.fx.authCommand[2] += " " } },
  { name: "FX reasoning effort fields", mutate: p => { p.fx.reasoningEfforts.high.reasoning_effort = "fixture" } },
  { name: "FX reasoning effort malformed", mutate: p => { Reflect.set(p.fx.reasoningEfforts, "high", "fixture") }, rejects: /Invalid FX reasoning effort fields/ },
  { name: "FX profile MCP servers", mutate: p => { p.fx.profileMcpServers.push("fixture-server") } },
  { name: "FX scout profile description", mutate: p => { p.fx.profiles.scout.description = "Fixture scout." } },
  { name: "FX worker profile without toolbox", mutate: p => { p.fx.profiles.worker.tools = p.fx.profiles.worker.tools.filter(tool => tool !== "toolbox") }, rejects: /must allow toolbox for skills/ },
  { name: "FX scout profile write tool", mutate: p => { p.fx.profiles.scout.tools.push("shell") }, rejects: /FX scout profile must stay read-only/ },
  { name: "FX profile unknown tool", mutate: p => { p.fx.profiles.scout.tools.push("fixture-tool") }, rejects: /Unknown FX tool/ },
  { name: "FX profile missing", mutate: p => { Reflect.deleteProperty(p.fx.profiles, "worker") }, rejects: /Missing FX profile: worker/ },
  { name: "FX profile without configured tier", mutate: p => { p.fx.profiles.stray = { description: "Stray", tools: ["toolbox"] } }, rejects: /FX profile has no configured tier/ },
  { name: "FX OpenRouter projected", mutate: p => { p.fx.openRouter.projected = true }, rejects: /FX OpenRouter profiles must stay omitted/ },
  { name: "FX OpenRouter reason missing", mutate: p => { p.fx.openRouter.reason = "" }, rejects: /FX OpenRouter profiles must stay omitted/ },
  { name: "FX provider gateway", mutate: p => { for (const pin of Object.values(p.nativePi.goModels)) pin.providerID = "gateway" }, rejects: /FX provider must be a configured connection/ },
  { name: "FX model Muse Spark", mutate: p => { p.nativePi.goModels.worker.id = "meta/muse-spark-1.3-contributor" }, rejects: /Prohibited FX model/ },
]

test("every policy dimension reaches a rendered output or is rejected before generation", () => {
  assert.equal(new Set(dimensions.map(dimension => dimension.name)).size, dimensions.length)
  const f = fixture(ENABLED_POLICY)
  try {
    for (const dimension of dimensions) {
      const mutated: MutablePolicy = JSON.parse(JSON.stringify(ENABLED_POLICY))
      dimension.mutate(mutated)
      const policy: Policy = Object.assign({}, ENABLED_POLICY, mutated)
      if (dimension.rejects) {
        assert.throws(() => renderOutputs(f.root, policy), dimension.rejects, dimension.name)
        continue
      }
      const changed = renderOutputs(f.root, policy).filter(output => output.content !== output.previous).map(output => output.path)
      assert.ok(changed.some(path => path !== JSON_PATH), dimension.name + " changed only the JSON export: " + changed.join(", "))
    }
  } finally { f.close() }
})

const CONTEXT_PATHS = [
  "dotfiles/base/.agents/instructions/AGENTS.md",
  "dotfiles/base/.agents/instructions/lean.md",
  "dotfiles/base/.agents/skills/orchestrate/SKILL.md",
  "dotfiles/base/.agents/skills/resume-session/SKILL.md",
]
const HISTORY_PATH = "dotfiles/base/.agents/skills/resume-session/references/locate.md"
const HARNESS_TEXT = {
  claude: /Claude Code/,
  codex: /\bCodex\b/,
  pi: /\bPi\b/,
  opencode: /OpenCode(?! Go)/,
  "opencode-go": /OpenCode Go/,
  devin: /\bDevin\b/,
  antigravity: /Antigravity/,
  copilot: /Copilot/,
  fx: /\bfx\b/,
  grok: /Grok Build/,
  muse: /Muse Code/,
  deepseek: /DeepSeek (?:Harness|TUI)/,
  openrouter: /OpenRouter terminal route/,
} as const

function context(outputs: ReturnType<typeof renderOutputs>): string {
  return outputs.filter(output => CONTEXT_PATHS.includes(output.path)).map(output => output.content).join("\n")
}

function history(outputs: ReturnType<typeof renderOutputs>): string {
  return outputs.find(output => output.path === HISTORY_PATH)?.content ?? ""
}

test("each disabled harness disappears from shared instructions and restores without losing its source", () => {
  const f = fixture(ENABLED_POLICY)
  try {
    const baseline = context(renderOutputs(f.root, ENABLED_POLICY))
    // Grok Build is a dormant switch-only pilot: it has no shared-context routing role in either state.
    assert.doesNotMatch(baseline, HARNESS_TEXT.grok, "grok leaked into shared context")
    for (const id of HARNESS_IDS.filter(id => id !== "grok")) {
      assert.match(baseline, HARNESS_TEXT[id], `${id} has an enabled context projection`)
      const policy = policyForHarnesses({ ...ALL_ENABLED, [id]: false })
      const disabled = renderOutputs(f.root, policy)
      assert.doesNotMatch(context(disabled), HARNESS_TEXT[id], `${id} leaked into shared context`)
      writeOutputs(f.root, disabled)
      assert.deepEqual(writeOutputs(f.root, renderOutputs(f.root, policy)), [], `${id} disabled regeneration is idempotent`)
      const restored = renderOutputs(f.root, ENABLED_POLICY)
      assert.equal(context(restored), baseline, `${id} enable restores the original instructions`)
      writeOutputs(f.root, restored)
      assert.deepEqual(writeOutputs(f.root, renderOutputs(f.root, ENABLED_POLICY)), [])
    }
  } finally { f.close() }
})

test("disabled harnesses stay documented as read-only recovery sources", () => {
  const f = fixture(ENABLED_POLICY)
  try {
    const disabled = policyForHarnesses(Object.fromEntries(SWITCH_IDS.map(id => [id, false])) as HarnessSwitches)
    const rendered = renderOutputs(f.root, disabled)
    const reference = history(rendered)
    for (const id of HISTORICAL_SOURCES) assert.match(reference, HARNESS_TEXT[id], `${id} history disappeared`)
    const skill = rendered.find(output => output.path === "dotfiles/base/.agents/skills/resume-session/SKILL.md")!.content
    assert.match(skill, /No harness is enabled for native reopening\./)
    const enabled = history(renderOutputs(f.root, ENABLED_POLICY))
    for (const id of HISTORICAL_SOURCES) assert.match(enabled, HARNESS_TEXT[id], `${id} history is enabled`)
    assert.equal(reference, enabled, "read-only history does not depend on launch switches")
  } finally { f.close() }
})

test("all harnesses can be disabled without a missing-route crash or implicit fallback", () => {
  const f = fixture(ENABLED_POLICY)
  try {
    const policy = policyForHarnesses(Object.fromEntries(SWITCH_IDS.map(id => [id, false])) as HarnessSwitches)
    const outputs = renderOutputs(f.root, policy)
    const rendered = context(outputs)
    for (const id of HARNESS_IDS) assert.doesNotMatch(rendered, HARNESS_TEXT[id], id)
    assert.match(rendered, /Delegation is blocked: no harness lane is enabled/)
    const exported = JSON.parse(outputs.find(output => output.path === JSON_PATH)!.content)
    assert.ok(Object.values(exported.rootRoutes).every(routes => Array.isArray(routes) && routes.length === 0))
    const table = outputs.find(output => output.path === "tools/subagent-bridge/README.md")!.content
    assert.equal((table.match(/Blocked\. No enabled route\./g) ?? []).length, policy.tiers.length)
    writeOutputs(f.root, outputs)
    assert.deepEqual(writeOutputs(f.root, renderOutputs(f.root, policy)), [])
    assert.equal(context(renderOutputs(f.root, ENABLED_POLICY)), context(renderOutputs(ROOT, ENABLED_POLICY)))
  } finally { f.close() }
})

test("disabled Pi providers leave no missing-profile settings and preserve authored extras on reenable", () => {
  const f = fixture(ENABLED_POLICY)
  try {
    const source = join(f.root, TEMPLATE_PATHS[0])
    const authored = JSON.parse(readFileSync(source, "utf8"))
    authored.subagents.agentOverrides.scout = { extra: "keep-owner-override" }
    authored.subagents.modelScope.agents["openrouter-expert"] = { extra: "keep-owner-scope" }
    writeFileSync(source, JSON.stringify(authored, null, 2) + "\n")
    const baseline = renderOutputs(f.root, ENABLED_POLICY)
    const settingsPath = "dotfiles/base/.pi/agent/settings.json"
    const original = baseline.find(output => output.path === settingsPath)!.content
    for (const disabled of ["opencode-go", "openrouter", "pi"] as const) {
      const policy = policyForHarnesses({ ...ALL_ENABLED, [disabled]: false })
      const outputs = renderOutputs(f.root, policy)
      const settings = JSON.parse(outputs.find(output => output.path === settingsPath)!.content)
      const activeNames = Object.keys(settings.subagents.agentOverrides)
      assert.deepEqual([...activeNames].sort(), Object.keys(settings.subagents.modelScope.agents).sort())
      assert.ok(settings.subagents.modelScope.allow.every((pin: string) => disabled !== "pi" && !pin.startsWith(disabled + "/")))
      for (const [name, override] of Object.entries(settings.subagents.agentOverrides)) {
        assert.ok(disabled !== "pi" && !(override as { model: string }).model.startsWith(disabled + "/"), name)
        const profile = outputs.find(output => output.path === `dotfiles/base/.pi/agent/agents/${name}.md`)!.content
        const allowed = profile.split("allowedAgents:")[1].split("# policy:end")[0].trim()
        const children = allowed === "[]" ? [] : allowed.split("\n").map(line => line.trim().slice(2))
        assert.ok(children.every(child => activeNames.includes(child)), `${name} names an unavailable child`)
      }
      writeOutputs(f.root, outputs)
      assert.deepEqual(writeOutputs(f.root, renderOutputs(f.root, policy)), [])
      assert.equal(renderOutputs(f.root, ENABLED_POLICY).find(output => output.path === settingsPath)!.content, original)
      assert.deepEqual(JSON.parse(readFileSync(source, "utf8")), authored)
    }
  } finally { f.close() }
})

test("native-only writer profiles keep native scope guards in either bridge mode", () => {
  for (const bridge of [false, true]) {
    const policy = policyForHarnesses({ ...ALL_ENABLED, "subagent-bridge": bridge })
    const agents = renderOutputs(ROOT, policy).filter(output => /\/agents\/usr-[a-z0-9-]+(\.agent)?\.md$/.test(output.path) && !output.path.includes(".pi/"))
    assert.ok(agents.length >= 12)
    for (const agent of agents) {
      const scout = agent.path.includes("usr-scout")
      assert.equal(agent.content.includes(NATIVE_LANE_GUARD), !scout, agent.path)
      assert.equal(agent.content.includes("policy:begin lane-guard"), !scout, agent.path)
      assert.doesNotMatch(agent.content, /scope-check|missing lane registration/, agent.path)
    }
  }
})

test("native-only parents keep direct scope checks when bridge procedures are available", () => {
  for (const bridge of [false, true]) {
    const policy = policyForHarnesses({ ...ALL_ENABLED, "subagent-bridge": bridge })
    const rendered = renderOutputs(ROOT, policy)
    const skill = rendered.find(output => output.path === "dotfiles/base/.agents/skills/orchestrate/SKILL.md")!.content
    const pins = rendered.find(output => output.path === "dotfiles/base/.agents/skills/orchestrate/references/pins.md")!.content
    const block = (name: string, text = skill) => text.split(`<!-- policy:begin ${name} -->`)[1]!.split(`<!-- policy:end ${name} -->`)[0]!
    const devin = block("native-parents", pins).split("**Devin exception:**")[1]!.split("\n\n**")[0]!
    assert.match(devin, /parent supplies the native lane worktree, written scope, acceptance proof and independent review/)
    assert.doesNotMatch(devin, /scope-check/)
    const scope = block("native-scope")
    const native = scope.split("**Bridge-capable parents:**")[0]!
    for (const field of ["assigned worktree", "base revision", "writable paths", "acceptance proof", "stop conditions"])
      assert.ok(native.includes(field), field)
    assert.match(native, /git diff --check/)
    assert.match(native, /including committed changes/)
    assert.match(native, /untracked paths and the final branch/)
    assert.doesNotMatch(native, /`subagent-bridge/)
    if (bridge) {
      assert.match(native, /\*\*Native-only parents:\*\*/)
      assert.match(scope.split("**Bridge-capable parents:**")[1]!, /subagent-bridge scope-check CWD SCOPE_JSON_FILE BRANCH --register TITLE/)
      assert.match(scope.split("**Bridge-capable parents:**")[1]!, /subagent-bridge scope-check --lane ID/)
      assert.match(block("bridge"), /Bridge-path parents only/)
    } else {
      assert.doesNotMatch(scope, /`subagent-bridge/)
      assert.equal(block("bridge").trim(), "")
    }
  }
})

test("Devin free and Fusion modes stay native independently of the global bridge switch", () => {
  const f = fixture()
  try {
    for (const bridge of [false, true]) {
      for (const free of [false, true]) {
        const policy = policyForHarnesses({ ...ALL_ENABLED, "subagent-bridge": bridge, "devin-free": free })
        const outputs = renderOutputs(f.root, policy)
        const content = (path: string) => outputs.find(output => output.path === path)!.content
        const config = JSON.parse(content("dotfiles/base/.config/devin/config.json"))
        assert.equal(config.agent.model, free ? "swe-2-1-max" : "fusion")
        assert.equal(config.agent.subagent_model, free ? "swe-2-1-max" : undefined)
        assert.deepEqual(config.agent.pinned_models, free ? ["swe-2-1-max"] : [])
        assert.equal(config.subagents_enabled, true)
        assert.equal(config.read_config_from.agents_standard, true)
        for (const source of ["claude", "cloud", "codex", "opencode", "cursor", "windsurf", "copilot", "kiro", "zed"])
          assert.equal(config.read_config_from[source], false, source)
        assert.match(config.hooks.PreToolUse[0].hooks[0].command, /subagent-bridge-guard"/)

        const instructions = content("dotfiles/base/.config/devin/AGENTS.md")
        assert.match(instructions, /Do not load `orchestrate` or call `decide`/)
        assert.doesNotMatch(instructions, /Before delegation, read `orchestrate`|decide route --guide/)
        assert.match(instructions, /always banned in Devin, even when its global switch is enabled/)
        assert.match(instructions, free ? /only SWE-2\.1 Max/ : /Fusion owns coordination/)
        const skill = content("dotfiles/base/.agents/skills/orchestrate/SKILL.md")
        assert.match(skill, /If this session is Devin, stop here/)
        assert.match(skill, /Do not apply the rest of this skill/)
        for (const pin of Object.values(policy.devinNative)) {
          const profile = content(`dotfiles/base/.config/devin/agents/${pin.name}.md`)
          assert.match(profile, /model: swe-2-1-max/)
          assert.doesNotMatch(profile, /scope-check|missing lane registration/)
        }
      }
    }
  } finally { f.close() }
})

test("normal and lean contracts render the shared rules from one source and carry no direct-models block", () => {
  const outputs = renderOutputs(ROOT, ENABLED_POLICY)
  const content = (path: string) => outputs.find(output => output.path === path)!.content
  const paths = [...Object.values(NORMAL_CONTRACTS), ...Object.values(LEAN_CONTRACTS)].filter((path): path is string => path !== null)
  for (const path of paths) {
    const text = content(path)
    assert.equal(text.split(SHARED_RULES).length, 2, path)
    assert.doesNotMatch(text, /laputa-systems\/stuff|fleet\/policy\/|repomod tools substitute|Docker is ctrs/, path)
    assert.doesNotMatch(text, /policy:begin direct-models/, path)
  }
  const agy = content(NORMAL_CONTRACTS.antigravity!)
  assert.match(agy, /^# Working Contract — lean/)
  assert.match(agy, /Neon: turn the goal into executable acceptance evidence/)
  assert.match(agy, /Helium: complete the assigned scope/)
  assert.match(agy, /March 2026 knowledge cutoff/)
  assert.match(agy, /As a top-level session, own acceptance and integration/)
  assert.match(agy, /as a leaf, return the result, exact proof and remaining blocker without further delegation/)
  assert.match(agy, /Retry recoverable tool failures only with a bounded, in-scope approach/)
  assert.match(agy, /never substitute models or route around a provider refusal/)
  assert.match(agy, /decide route --guide/)
  assert.match(agy, /Antigravity main:/)
  assert.doesNotMatch(agy, /\x60subagent-bridge\x60 by default/)
  assert.ok(Buffer.byteLength(agy, "utf8") < Buffer.byteLength(content(NORMAL_CONTRACTS.codex!), "utf8"))
  assert.doesNotMatch(content(NORMAL_CONTRACTS.codex!), /Antigravity main:/)
})

test("coordinator headless lane routing follows antigravity and codex switches", () => {
  const f = fixture(ENABLED_POLICY)
  try {
    const readBlock = (outputs: ReturnType<typeof renderOutputs>, path: string) =>
      outputs.find(output => output.path === path)!.content
        .split("<!-- policy:begin coordinator-lanes -->")[1]!
        .split("<!-- policy:end coordinator-lanes -->")[0]!
    const skillPath = "dotfiles/base/.agents/skills/orchestrate/SKILL.md"
    const pinsPath = "dotfiles/base/.agents/skills/orchestrate/references/pins.md"

    const both = renderOutputs(f.root, ENABLED_POLICY)
    assert.match(readBlock(both, skillPath), /gemini-4-neon-medium/)
    assert.match(readBlock(both, skillPath), /Codex/)
    assert.match(readBlock(both, pinsPath), /codex exec/)

    const noCodex = renderOutputs(f.root, policyForHarnesses({ ...ALL_ENABLED, codex: false }))
    assert.match(readBlock(noCodex, skillPath), /gemini-4-neon-medium/)
    assert.doesNotMatch(readBlock(noCodex, skillPath), /\bCodex\b/)
    assert.doesNotMatch(readBlock(noCodex, pinsPath), /\bCodex\b|codex exec/)

    const noAgy = renderOutputs(f.root, policyForHarnesses({ ...ALL_ENABLED, antigravity: false }))
    assert.equal(readBlock(noAgy, skillPath).trim(), "")
    assert.equal(readBlock(noAgy, pinsPath).trim(), "")
  } finally { f.close() }
})
