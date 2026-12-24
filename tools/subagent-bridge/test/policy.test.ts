import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import {
  BANNED_MODELS, CODEX_TIER_MODELS, FX_GATEWAY_TIER_MODELS, FX_NATIVE, FX_TIER_MODELS, FX_WORKER_RUNTIME_VERSION, FX_WORKER_TARGETS,
  NATIVE_FALLBACK, ROOT_PLANS, fxConnection, isBannedModel, routesOf,
} from "../src/policy.ts"
import { HARNESS_SWITCHES } from "../src/harnesses.ts"
import { GO_TIER_MODELS, PI_MODEL_ALLOWLIST, TIER_TOOLS, isTier, BRIDGE_TIERS } from "../src/tier-policy.ts"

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
  assert.deepEqual(routesOf(ROOT_PLANS.expert, enabled), [
    { executor: "pi", providerID: "opencode-go", model: "deepseek-v4.1-flash", effort: "max" },
    { executor: "pi", providerID: "openrouter", model: "deepseek/deepseek-v4.1-flash-1214", effort: "max" },
  ])
  assert.deepEqual(routesOf(ROOT_PLANS.expert, { ...enabled, openrouter: false }), [
    { executor: "pi", providerID: "opencode-go", model: "deepseek-v4.1-flash", effort: "max" },
  ])
  assert.deepEqual(routesOf(ROOT_PLANS.expert, { ...enabled, "opencode-go": false, "vercel-token-pass": true }), [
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
})

test("disabled routes disappear without losing configured pins or changing unrelated providers", () => {
  const enabled = { ...HARNESS_SWITCHES, "vercel-token-pass": false, "subagent-bridge": true, "codex-bridge-worker": true, "fx-worker": false }
  for (const tier of ["scout", "mechanic", "worker"] as const) {
    const routes = routesOf(ROOT_PLANS[tier], enabled)
    assert.deepEqual(routes.map(route => route.executor), ["pi", "codex", "pi"])
    assert.deepEqual(routesOf(ROOT_PLANS[tier], { ...enabled, opencode: false }), routes)
    assert.deepEqual(routesOf(ROOT_PLANS[tier], { ...enabled, "opencode-go": false }).map(route => route.executor), ["codex", "pi"])
    assert.deepEqual(routesOf(ROOT_PLANS[tier], { ...enabled, openrouter: false }).map(route => route.executor), ["pi", "codex"])
    assert.deepEqual(routesOf(ROOT_PLANS[tier], { ...enabled, pi: false, codex: false }), [])
    assert.deepEqual(routesOf(ROOT_PLANS.expert, { ...enabled, pi: false, codex: false }), [])
  }
})

test("the disabled bridge admits no routes", () => {
  const switches = { ...HARNESS_SWITCHES, "subagent-bridge": false }
  for (const tier of BRIDGE_TIERS) assert.deepEqual(routesOf(ROOT_PLANS[tier], switches), [])
})

test("bridge fallback covers only the lower tiers and native expert lanes are separate", () => {
  assert.equal(GO_TIER_MODELS.expert.providerID, "opencode-go")
  assert.deepEqual(NATIVE_FALLBACK.tiers, ["scout", "mechanic", "worker"])
  assert.deepEqual(NATIVE_FALLBACK.claudeModels, { scout: "haiku", mechanic: "sonnet", worker: "sonnet" })
  assert.deepEqual(NATIVE_FALLBACK.codexModels, { scout: "gpt-6-luna", mechanic: "gpt-6-luna", worker: "gpt-6.1-terra" })
  assert.deepEqual(NATIVE_FALLBACK.codexEfforts, { scout: "medium", mechanic: "high", worker: "high" })
  assert.equal("claudeEffort" in NATIVE_FALLBACK, false)
})

test("the plans are the pins the bridge admits, and the exported routes derive from them", () => {
  assert.equal(ROOT_PLANS.worker.kind, "codex-last")
  assert.deepEqual(ROOT_PLANS.worker.codex, { model: "gpt-6.1-terra", effort: "high" })
  const generated = JSON.parse(readFileSync(new URL("../../policy/policy.generated.json", import.meta.url), "utf8"))
  for (const tier of BRIDGE_TIERS) assert.deepEqual(generated.rootRoutes[tier], routesOf(ROOT_PLANS[tier], generated.harnesses))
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

test("the Pi allowlist contains each native model once without widening read-only tools", () => {
  assert.deepEqual(PI_MODEL_ALLOWLIST, [
    "opencode-go/deepseek-v4.1-flash", "openrouter/deepseek/deepseek-v4.1-flash-1214", "vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214",
  ])
  assert.equal(new Set(PI_MODEL_ALLOWLIST).size, PI_MODEL_ALLOWLIST.length)
  for (const tool of ["bash", "edit", "write"]) assert.equal((TIER_TOOLS.scout as readonly string[]).includes(tool), false)
})

test("no Muse model is admitted by the bridge", () => {
  const switches = { ...HARNESS_SWITCHES, "vercel-token-pass": false, "subagent-bridge": true, "codex-bridge-worker": true }
  for (const tier of BRIDGE_TIERS)
    for (const route of routesOf(ROOT_PLANS[tier], switches)) {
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

test("Codex bridge worker switch is independent of native Codex and cannot enable Devin", () => {
  const base = { ...HARNESS_SWITCHES, codex: true, devin: true, "subagent-bridge": true, "codex-bridge-worker": false }
  for (const tier of BRIDGE_TIERS) {
    for (const route of routesOf(ROOT_PLANS[tier], base)) {
      assert.notEqual(route.executor, "codex")
      if (route.executor === "pi") assert.notEqual(route.providerID, "devin")
    }
    assert.ok(!routesOf(ROOT_PLANS[tier], { ...base, codex: false, "codex-bridge-worker": true }).some(route => route.executor === "codex"))
  }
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
