import test from "node:test"
import assert from "node:assert/strict"
import {
  ANTIGRAVITY_DIRECT, BANNED_MODELS, CLAUDE_NATIVE, CODEX_NATIVE, CODEX_TIER_MODELS,
  FX_GATEWAY_TIER_MODELS, FX_NATIVE, FX_TIER_MODELS, FX_WORKER_RUNTIME_VERSION, FX_WORKER_TARGETS,
  NATIVE_FALLBACK, OPENCODE_NATIVE, POLICY, ROOT_PLANS, fxConnection, isBannedModel, routesOf, policyForHarnesses,
} from "../src/policy.ts"
import { HARNESS_SWITCHES } from "../src/harnesses.ts"
import { GO_TIER_MODELS, FX_TIER_TOOLS, FX_TOOL_NAMES, PI_MODEL_ALLOWLIST, TIER_TOOLS, isTier, BRIDGE_TIERS } from "../src/tier-policy.ts"

test("root admission keeps ordered lower-tier fallback and orders expert Go, Token Pass, then OpenRouter Max", () => {
  const enabled = { ...HARNESS_SWITCHES, "vercel-token-pass": false, "subagent-bridge": true, "codex-bridge-worker": true, "fx-worker": false }
  assert.deepEqual(routesOf(ROOT_PLANS.scout, enabled).map(route => route.executor), ["pi", "codex", "pi"])
  assert.deepEqual(routesOf(ROOT_PLANS.mechanic, enabled).map(route => route.executor), ["pi", "codex", "pi"])
  assert.deepEqual(routesOf(ROOT_PLANS.worker, enabled).map(route => route.executor), ["pi", "codex", "pi"])
  for (const tier of ["scout", "mechanic", "worker"] as const) {
    assert.deepEqual(ROOT_PLANS[tier].pi.map(pin => pin.providerID), ["opencode-go", "vercel-ai-gateway"])
    assert.deepEqual(ROOT_PLANS[tier].terminal, { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: { scout: "off", mechanic: "low", worker: "high" }[tier] })
    const routes = routesOf(ROOT_PLANS[tier], enabled)
    assert.deepEqual(routes.at(-1), { executor: "pi", providerID: "openrouter", model: "deepseek/deepseek-v4.1-flash-1214", effort: { scout: "off", mechanic: "low", worker: "high" }[tier] })
    assert.deepEqual(routesOf(ROOT_PLANS[tier], { ...enabled, openrouter: false }).map(route => route.executor), ["pi", "codex"])
  }
  assert.deepEqual(ROOT_PLANS.expert, {
    kind: "pi-only",
    pi: [
      { providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "max" },
      { providerID: "vercel-ai-gateway", id: "deepseek/deepseek-v4.1-flash-1214", variant: "max" },
    ],
    terminal: { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "max" },
  })
  assert.deepEqual(policyForHarnesses(enabled).rootRoutes.expert, [
    { executor: "pi", providerID: "opencode-go", model: "deepseek-v4.1-flash", effort: "max" },
    { executor: "pi", providerID: "openrouter", model: "deepseek/deepseek-v4.1-flash-1214", effort: "max" },
  ])
  assert.deepEqual(policyForHarnesses({ ...enabled, openrouter: false }).rootRoutes.expert, [
    { executor: "pi", providerID: "opencode-go", model: "deepseek-v4.1-flash", effort: "max" },
  ])
  assert.deepEqual(policyForHarnesses({ ...enabled, "opencode-go": false, "vercel-token-pass": true }).rootRoutes.expert, [
    { executor: "pi", providerID: "vercel-ai-gateway", model: "deepseek/deepseek-v4.1-flash-1214", effort: "max" },
    { executor: "pi", providerID: "openrouter", model: "deepseek/deepseek-v4.1-flash-1214", effort: "max" },
  ])
  assert.equal(isTier("god"), false)
  assert.deepEqual([...BRIDGE_TIERS], ["scout", "mechanic", "worker", "expert"])
  for (const tier of ["scout", "mechanic", "worker"] as const) {
    assert.deepEqual(ROOT_PLANS[tier].codex, CODEX_TIER_MODELS[tier])
  }
})

test("FX worker routes stay off unless both FX and fx-worker are enabled and are preferred when opted in", () => {
  const base = { ...HARNESS_SWITCHES, "vercel-token-pass": false, "subagent-bridge": true, "codex-bridge-worker": true, "fx-worker": false }
  const enabled = { ...base, "fx-worker": true }
  const expectedEffort = { scout: "low", mechanic: "high", worker: "high" } as const
  for (const tier of ["scout", "mechanic", "worker"] as const) {
    assert.deepEqual(routesOf(ROOT_PLANS[tier], base).map(route => route.executor), ["pi", "codex", "pi"])
    assert.deepEqual(routesOf(ROOT_PLANS[tier], { ...base, fx: false, "fx-worker": true }).map(route => route.executor), ["pi", "codex", "pi"])
    const routes = routesOf(ROOT_PLANS[tier], enabled)
    assert.deepEqual(routes.map(route => route.executor), ["fx", "codex", "pi", "pi"])
    assert.deepEqual(routes[0], {
      executor: "fx", provider: "opencode-go", model: "deepseek-v4.1-flash",
      effort: expectedEffort[tier], runtimeVersion: "0.0.21",
    })
    assert.deepEqual(routes[3], { executor: "pi", providerID: "openrouter", model: "deepseek/deepseek-v4.1-flash-1214", effort: { scout: "off", mechanic: "low", worker: "high" }[tier] })
    assert.deepEqual(policyForHarnesses(enabled).rootRoutes[tier], routes)
  }
  for (const switches of [base, enabled]) {
    assert.deepEqual(routesOf(ROOT_PLANS.expert, switches).map(route => route.executor), ["pi", "pi"])
    assert.deepEqual(routesOf(ROOT_PLANS.expert, switches).map(route => route.executor === "pi" ? route.providerID : null), ["opencode-go", "openrouter"])
    assert.ok(!routesOf(ROOT_PLANS.expert, switches).some(route => route.executor === "fx"))
  }
  assert.deepEqual(FX_TIER_MODELS, {
    scout: { provider: "opencode-go", model: "deepseek-v4.1-flash", effort: "low", runtimeVersion: "0.0.21" },
    mechanic: { provider: "opencode-go", model: "deepseek-v4.1-flash", effort: "high", runtimeVersion: "0.0.21" },
    worker: { provider: "opencode-go", model: "deepseek-v4.1-flash", effort: "high", runtimeVersion: "0.0.21" },
  })
  assert.equal(FX_WORKER_RUNTIME_VERSION, "0.0.21")
  assert.deepEqual(Object.keys(FX_WORKER_TARGETS), ["darwin-arm64", "linux-arm64", "linux-x64"])
  const connection = fxConnection("deepseek-v4.1-flash")
  assert.equal(connection.protocol, "openai-chat-completions")
  assert.equal(connection.base_url, FX_NATIVE.baseUrl)
  assert.deepEqual(connection.auth, { type: "command", command: [...FX_NATIVE.authCommand] })
  assert.deepEqual(Object.keys(connection.model_metadata["deepseek-v4.1-flash"].reasoning_efforts), ["low", "high", "max"])
})

test("FX gateway routes spend Token Pass after FX Go and require the Token Pass switch", () => {
  const on = { ...HARNESS_SWITCHES, "subagent-bridge": true, "codex-bridge-worker": true, "fx-worker": true, "vercel-token-pass": true }
  for (const tier of ["scout", "mechanic", "worker"] as const) {
    const routes = routesOf(ROOT_PLANS[tier], on)
    assert.deepEqual(routes.map(route => route.executor), ["fx", "fx", "codex", "pi", "pi", "pi"])
    assert.deepEqual(routes[1], {
      executor: "fx", provider: "gateway", model: "deepseek/deepseek-v4.1-flash-1214",
      effort: FX_TIER_MODELS[tier].effort, runtimeVersion: "0.0.21",
    })
    assert.deepEqual(routesOf(ROOT_PLANS[tier], { ...on, "vercel-token-pass": false }).map(route => route.executor), ["fx", "codex", "pi", "pi"])
    assert.deepEqual(routesOf(ROOT_PLANS[tier], { ...on, "fx-worker": false }).some(route => route.executor === "fx"), false)
  }
  assert.equal(routesOf(ROOT_PLANS.expert, on).some(route => route.executor === "fx"), false)
  assert.deepEqual(FX_GATEWAY_TIER_MODELS.worker, {
    provider: "gateway", model: "deepseek/deepseek-v4.1-flash-1214", effort: "high", runtimeVersion: "0.0.21",
  })
  assert.deepEqual(policyForHarnesses(on).fxWorker.gatewayTiers, FX_GATEWAY_TIER_MODELS)
})

test("disabled routes disappear without losing configured pins or changing unrelated providers", () => {
  const enabled = { ...HARNESS_SWITCHES, "vercel-token-pass": false, "subagent-bridge": true, "codex-bridge-worker": true, "fx-worker": false }
  const policy = policyForHarnesses(enabled)
  for (const tier of ["scout", "mechanic", "worker"] as const) {
    assert.deepEqual(policy.rootRoutes[tier].map(route => route.executor), ["pi", "codex", "pi"])
    const nativeOpenCodeOff = policyForHarnesses({ ...enabled, opencode: false })
    assert.deepEqual(nativeOpenCodeOff.rootRoutes[tier], policy.rootRoutes[tier])
    const goOff = policyForHarnesses({ ...enabled, "opencode-go": false })
    assert.deepEqual(goOff.rootRoutes[tier].map(route => route.executor), ["codex", "pi"])
    const openRouterOff = policyForHarnesses({ ...enabled, openrouter: false })
    assert.deepEqual(openRouterOff.rootRoutes[tier].map(route => route.executor), ["pi", "codex"])
    const noExecutors = policyForHarnesses({ ...enabled, pi: false, codex: false })
    assert.deepEqual(noExecutors.rootRoutes[tier], [])
    assert.deepEqual(noExecutors.rootRoutes.expert, [])
  }
})

test("the disabled bridge exports no routes while native tier pins remain available", () => {
  const switches = { ...HARNESS_SWITCHES, "subagent-bridge": false }
  const policy = policyForHarnesses(switches)
  for (const tier of BRIDGE_TIERS) {
    assert.deepEqual(routesOf(ROOT_PLANS[tier], switches), [])
    assert.deepEqual(policy.rootRoutes[tier], [])
  }
  assert.deepEqual(policy.opencode, OPENCODE_NATIVE)
  assert.deepEqual(policy.nativeFallback, NATIVE_FALLBACK)
  assert.deepEqual(policy.nativePi.goModels, GO_TIER_MODELS)
})

test("bridge fallback covers only the lower tiers and native expert lanes are separate", () => {
  assert.equal(GO_TIER_MODELS.expert.providerID, "opencode-go")
  assert.deepEqual(NATIVE_FALLBACK.tiers, ["scout", "mechanic", "worker"])
  assert.deepEqual(NATIVE_FALLBACK.claudeModels, { scout: "haiku", mechanic: "sonnet", worker: "sonnet" })
  assert.deepEqual(NATIVE_FALLBACK.codexModels, { scout: "gpt-6-luna", mechanic: "gpt-6-luna", worker: "gpt-6.1-terra" })
  assert.deepEqual(NATIVE_FALLBACK.codexEfforts, { scout: "medium", mechanic: "high", worker: "high" })
  assert.equal("claudeEffort" in NATIVE_FALLBACK, false)
  assert.deepEqual(CLAUDE_NATIVE, {
    scout: { model: "haiku", effort: "high" }, mechanic: { model: "sonnet", effort: "low" }, worker: { model: "sonnet", effort: "medium" },
    expert: { model: "opus", effort: "medium" },
    god: { model: "opus", effort: "xhigh" },
  })
  assert.deepEqual(OPENCODE_NATIVE.models, {
    scout: "opencode/hy4-flash-free", mechanic: "opencode/hy4-flash-free",
    worker: "opencode-go/deepseek-v4.1-flash", expert: "opencode-go/deepseek-v4.1-flash",
  })
  assert.deepEqual(OPENCODE_NATIVE.efforts, { scout: "high", mechanic: "high", worker: "high", expert: "max" })
  assert.deepEqual(OPENCODE_NATIVE.failover, {
    scout: { agent: "scout-paid", model: "opencode-go/hy4-flash" },
    mechanic: { agent: "mechanic-paid", model: "opencode-go/hy4-flash" },
  })
  assert.equal("worker" in OPENCODE_NATIVE.failover, false)
  assert.equal("expert" in OPENCODE_NATIVE.failover, false)
  for (const pin of Object.values(OPENCODE_NATIVE.failover)) {
    assert.equal(isBannedModel(pin.model), false)
    assert.notEqual(pin.model, OPENCODE_NATIVE.models.scout)
    assert.notEqual(pin.model, OPENCODE_NATIVE.models.mechanic)
  }
})

test("Codex native expert and god pins do not widen bridge admission or other harness tiers", () => {
  assert.deepEqual(CODEX_NATIVE, {
    scout: { model: "gpt-6-luna", effort: "medium" },
    mechanic: { model: "gpt-6-luna", effort: "high" },
    worker: { model: "gpt-6.1-terra", effort: "high" },
    expert: { model: "gpt-6.3-astra", effort: "medium" },
    god: { model: "gpt-6.3-astra", effort: "high" },
  })
  for (const bridge of [false, true]) {
    const policy = policyForHarnesses({ ...HARNESS_SWITCHES, "subagent-bridge": bridge })
    assert.deepEqual(policy.codexNative, CODEX_NATIVE)
    for (const mapping of [policy.rootRoutes, policy.opencode.models, policy.nativePi.goModels,
      policy.devinNative, policy.copilotNative, policy.antigravityDirect.tiers])
      assert.equal(Object.hasOwn(mapping, "god"), false)
    assert.deepEqual(policy.tiers, ["scout", "mechanic", "worker", "expert"])
    assert.ok(!Object.values(policy.rootRoutes).flat().some(route => route.model === CODEX_NATIVE.god.model))
  }
  for (const tier of NATIVE_FALLBACK.tiers) {
    assert.equal(CODEX_NATIVE[tier].model, NATIVE_FALLBACK.codexModels[tier])
    assert.equal(CODEX_NATIVE[tier].effort, NATIVE_FALLBACK.codexEfforts[tier])
  }
})

test("the plans are the pins the bridge admits, and the exported routes derive from them", () => {
  assert.equal(ROOT_PLANS.worker.kind, "codex-last")
  assert.deepEqual(ROOT_PLANS.worker.codex, { model: "gpt-6.1-terra", effort: "high" })
  for (const bridge of [true, false]) {
    const switches = { ...HARNESS_SWITCHES, "subagent-bridge": bridge }
    const policy = policyForHarnesses(switches)
    for (const tier of BRIDGE_TIERS) assert.deepEqual(policy.rootRoutes[tier], routesOf(ROOT_PLANS[tier], switches))
  }
})

test("prohibited model families include every effort variant but not unrelated names", () => {
  for (const model of [
    "gemini-4-carbon", "gemini-4-carbon-low", "gemini-4-carbon-xhigh", "google/gemini-4-carbon-high",
    "gpt-6-astra", "gpt-6.1-astra-high", "openai/gpt-6.1-astra-xhigh",
    "gpt-6.2-astra", "gpt-6.2-astra-low", "openai/gpt-6.2-astra-xhigh",
    "claude-fable-5-2", "anthropic/claude-fable-5-1", "fable", "fable-5-2",
  ]) {
    assert.equal(isBannedModel(model), true, model)
  }
  assert.equal(isBannedModel("gemini-4-carbonite"), false)
  assert.equal(isBannedModel("claude-opus-5-5"), false)
  assert.equal(isBannedModel("fableist"), false)
  assert.equal(isBannedModel("openai/gpt-6.1-terra-high"), false)
  assert.equal(isBannedModel("gpt-6.2-astra-preview"), true)
  assert.equal(isBannedModel("gpt-6.2-terra"), false)
  assert.equal(isBannedModel("gpt-6.3-astra"), false)
  assert.equal(isBannedModel("openai/gpt-6.3-astra-xhigh"), false)
  for (const tier of BRIDGE_TIERS) {
    for (const route of routesOf(ROOT_PLANS[tier], { ...HARNESS_SWITCHES, "vercel-token-pass": false, "subagent-bridge": true, "codex-bridge-worker": true }))
      assert.equal(isBannedModel(route.model), false, tier + " " + route.model)
  }
  assert.deepEqual(BANNED_MODELS, [
    "gemini-4-carbon", "gpt-6-astra", "gpt-6.1-astra", "gpt-6.2-astra", "claude-fable", "fable",
  ])
})

test("projection contains each native model once without widening read-only tools", () => {
  assert.deepEqual(PI_MODEL_ALLOWLIST, [
    "opencode-go/deepseek-v4.1-flash", "openrouter/deepseek/deepseek-v4.1-flash-1214", "vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214",
  ])
  assert.equal(new Set(PI_MODEL_ALLOWLIST).size, PI_MODEL_ALLOWLIST.length)
  for (const tool of ["bash", "edit", "write"]) assert.equal((TIER_TOOLS.scout as readonly string[]).includes(tool), false)
  assert.deepEqual(JSON.parse(JSON.stringify(POLICY)), POLICY)
  assert.deepEqual(Object.keys(POLICY.rootRoutes), POLICY.tiers)
})

test("no Muse model is admitted by the bridge", () => {
  const policy = policyForHarnesses({ ...HARNESS_SWITCHES, "vercel-token-pass": false, "subagent-bridge": true, "codex-bridge-worker": true })
  for (const tier of BRIDGE_TIERS)
    for (const route of policy.rootRoutes[tier]) {
      assert.notEqual("providerID" in route ? route.providerID : null, "muse-sdk")
      assert.ok(!route.model.includes("muse-spark"), tier + " " + route.model)
      assert.ok(!route.model.startsWith("meta/muse-"), tier + " " + route.model)
    }
  for (const model of PI_MODEL_ALLOWLIST) {
    assert.ok(!model.startsWith("muse-sdk/"))
    assert.ok(!model.includes("muse-spark"))
  }
  for (const pin of Object.values(GO_TIER_MODELS)) assert.ok(!pin.id.includes("muse-spark"))
})

test("FX native policy derives Go DeepSeek tiers and scoped tools without Gateway or Spark", () => {
  assert.equal(FX_NATIVE.protocol, "openai-chat-completions")
  assert.equal(FX_NATIVE.baseUrl, "https://opencode.ai/inference/go/openai/v1")
  assert.equal(FX_NATIVE.interactiveEffort, "high")
  assert.equal(FX_NATIVE.contextWindow, 1000000)
  assert.equal(FX_NATIVE.maxOutputTokens, 384000)
  assert.equal(FX_NATIVE.supportsToolUse, true)
  assert.equal(FX_NATIVE.supportsVision, true)
  assert.deepEqual(FX_NATIVE.profileMcpServers, [])
  assert.equal(FX_NATIVE.openRouter.projected, false)
  assert.match(FX_NATIVE.openRouter.reason, /provider connection/)
  assert.match(FX_NATIVE.openRouter.reason, /zdr/)
  assert.match(FX_NATIVE.openRouter.reason, /data_collection/)
  assert.match(FX_NATIVE.openRouter.reason, /require_parameters/)
  assert.match(FX_NATIVE.openRouter.reason, /allow_fallbacks/)
  assert.match(FX_NATIVE.openRouter.reason, /max_price/)
  assert.match(FX_NATIVE.openRouter.reason, /preflight/)
  assert.deepEqual(FX_NATIVE.authCommand, ["/bin/sh", "-c", FX_NATIVE.authCommand[2]])
  assert.match(FX_NATIVE.authCommand[2], /opencode auth export opencode/)
  assert.match(FX_NATIVE.authCommand[2], /x-opencode-session/)
  assert.doesNotMatch(FX_NATIVE.authCommand[2], /Bearer|sk-[A-Za-z0-9]/)
  assert.deepEqual(FX_NATIVE.profiles.scout.tools, FX_TIER_TOOLS.scout)
  assert.deepEqual(FX_TIER_TOOLS.scout, ["toolbox", "read_file", "grep_files", "glob_files", "subagent"])
  for (const tier of ["mechanic", "worker", "expert"] as const) {
    assert.deepEqual(FX_NATIVE.profiles[tier].tools, FX_TIER_TOOLS[tier])
    assert.deepEqual(FX_TIER_TOOLS[tier], ["toolbox", "read_file", "shell", "edit_file", "write_file", "grep_files", "glob_files", "subagent"])
  }
  assert.deepEqual(new Set(FX_TOOL_NAMES), new Set(["read_file", "glob_files", "grep_files", "edit_file", "write_file", "shell", "toolbox", "subagent"]))
  for (const tier of ["scout", "mechanic", "worker", "expert"] as const)
    for (const tool of ["shell", "edit_file", "write_file"])
      assert.equal((FX_TIER_TOOLS.scout as readonly string[]).includes(tool), false, tier + " " + tool)
  for (const pin of Object.values(GO_TIER_MODELS)) {
    assert.equal(pin.providerID, "opencode-go")
    assert.equal(pin.id, "deepseek-v4.1-flash")
    assert.ok(Object.hasOwn(FX_NATIVE.reasoningEfforts, pin.variant))
  }
  assert.ok(!/gateway|spark/i.test(JSON.stringify(FX_NATIVE)))
})

test("Antigravity uses native-only Neon and Helium tiers", () => {
  assert.deepEqual(ANTIGRAVITY_DIRECT.main, { model: "gemini-4-neon-medium", effort: "medium" })
  assert.deepEqual(ANTIGRAVITY_DIRECT.interactive, { model: "gemini-helium-high", effort: "high" })
  assert.deepEqual(ANTIGRAVITY_DIRECT.god, { model: "gemini-4-neon-high", effort: "high" })
  assert.deepEqual(ANTIGRAVITY_DIRECT.tiers, {
    scout: { name: "usr-scout", model: "gemini-helium-medium", effort: "medium", selector: "flash" },
    mechanic: { name: "usr-mechanic", model: "gemini-helium-low", effort: "low", selector: "flash" },
    worker: { name: "usr-worker", model: "gemini-helium-high", effort: "high", selector: "flash" },
    expert: { name: "usr-expert", model: "gemini-helium-xhigh", effort: "xhigh", selector: "flash" },
  })
  assert.deepEqual(new Set(ANTIGRAVITY_DIRECT.models), new Set([
    ANTIGRAVITY_DIRECT.main.model, ANTIGRAVITY_DIRECT.interactive.model, ANTIGRAVITY_DIRECT.god.model,
    ...Object.values(ANTIGRAVITY_DIRECT.tiers).map(pin => pin.model),
  ]))
  const policy = policyForHarnesses({ ...HARNESS_SWITCHES, "vercel-token-pass": false, "subagent-bridge": true, "codex-bridge-worker": true })
  assert.ok(Object.values(policy.rootRoutes).flat().every(route => !route.model.startsWith("gemini-4-neon-") && !route.model.startsWith("gemini-4-hydrogen-") && !route.model.startsWith("gemini-helium-")))
  assert.equal(isBannedModel(ANTIGRAVITY_DIRECT.manualCarbon), true)
  assert.ok(!(ANTIGRAVITY_DIRECT.models as readonly string[]).includes(ANTIGRAVITY_DIRECT.manualCarbon))
})

test("Codex bridge worker switch is independent of native Codex and cannot enable Devin", () => {
  const base = { ...HARNESS_SWITCHES, codex: true, devin: true, "subagent-bridge": true, "codex-bridge-worker": false }
  for (const tier of BRIDGE_TIERS) {
    for (const route of routesOf(ROOT_PLANS[tier], base)) {
      assert.notEqual(route.executor, "codex")
      if (route.executor === "pi") assert.notEqual(route.providerID, "devin")
    }
    assert.ok(!routesOf(ROOT_PLANS[tier], { ...base, codex: false, "codex-bridge-worker": true }).some(route => route.executor === "codex"))
  }
  assert.equal(policyForHarnesses(base).codexNative, CODEX_NATIVE)
  assert.ok(routesOf(ROOT_PLANS.worker, { ...base, "codex-bridge-worker": true }).some(route => route.executor === "codex"))
  assert.deepEqual(routesOf(ROOT_PLANS.worker, { ...base, "subagent-bridge": false, "codex-bridge-worker": true }), [])
})

test("Token Pass is included capacity before metered OpenRouter at every tier", () => {
  const switches = { ...HARNESS_SWITCHES, "subagent-bridge": true, "vercel-token-pass": true, "fx-worker": false, "codex-bridge-worker": false }
  for (const tier of BRIDGE_TIERS) {
    const routes = routesOf(ROOT_PLANS[tier], switches)
    assert.deepEqual(routes.map(route => route.executor === "pi" ? route.providerID : route.executor),
      ["opencode-go", "vercel-ai-gateway", "openrouter"])
    const gateway = routes.at(-2)
    assert.equal(gateway?.executor === "pi" ? gateway.providerID : null, "vercel-ai-gateway")
    const only = routesOf(ROOT_PLANS[tier], { ...switches, "opencode-go": false, openrouter: false })
    assert.deepEqual(only, [gateway])
  }
})
