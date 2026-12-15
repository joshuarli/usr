import test from "node:test"
import assert from "node:assert/strict"
import {
  ANTIGRAVITY_DIRECT, BANNED_MODELS, CLAUDE_NATIVE, CODEX_NATIVE, CODEX_TIER_MODELS, COMMAND_EMBER_MODEL,
  COMMAND_TIER_MODELS, COMMAND_WORKER_EMBER, NATIVE_FALLBACK, OPENCODE_NATIVE, POLICY,
  ROOT_PLANS, commandRouteAdmitted, isBannedModel, routesOf, policyForHarnesses, selectableRoutes,
} from "../src/policy.ts"
import { HARNESS_SWITCHES } from "../src/harnesses.ts"
import { GO_TIER_MODELS, PI_MODEL_ALLOWLIST, TIER_TOOLS, isTier, BRIDGE_TIERS } from "../src/tier-policy.ts"

test("root admission keeps ordered lower-tier fallback and gives expert only the Devin max route", () => {
  const enabled = { ...HARNESS_SWITCHES, "pi-subagent-bridge": true, "command-code": true }
  assert.deepEqual(routesOf(ROOT_PLANS.scout, enabled).map(route => route.executor), ["command-code", "pi", "codex"])
  assert.deepEqual(routesOf(ROOT_PLANS.mechanic, enabled).map(route => route.executor), ["command-code", "pi", "codex"])
  assert.deepEqual(routesOf(ROOT_PLANS.worker, enabled).map(route => route.executor), ["command-code", "pi", "codex"])
  for (const tier of ["scout", "mechanic", "worker"] as const)
    assert.deepEqual(ROOT_PLANS[tier].pi.map(pin => pin.providerID), ["opencode-go"])
  assert.deepEqual(ROOT_PLANS.expert, { kind: "pi-only", pi: [{ providerID: "devin", id: "swe-2.1", variant: "max" }] })
  assert.deepEqual(policyForHarnesses(enabled).rootRoutes.expert, [{ executor: "pi", providerID: "devin", model: "swe-2.1", effort: "max" }])
  assert.equal(isTier("god"), false)
  assert.deepEqual([...BRIDGE_TIERS], ["scout", "mechanic", "worker", "expert"])
  for (const tier of ["scout", "mechanic", "worker"] as const) {
    assert.deepEqual(ROOT_PLANS[tier].codex, CODEX_TIER_MODELS[tier])
    assert.deepEqual(ROOT_PLANS[tier].command, COMMAND_TIER_MODELS[tier])
  }
})

test("disabled routes disappear without losing configured pins or changing unrelated providers", () => {
  const enabled = { ...HARNESS_SWITCHES, "pi-subagent-bridge": true, "command-code": false }
  const policy = policyForHarnesses(enabled)
  for (const tier of ["scout", "mechanic", "worker"] as const) {
    assert.equal(commandRouteAdmitted(ROOT_PLANS[tier], enabled), false)
    assert.deepEqual(policy.rootRoutes[tier].map(route => route.executor), ["pi", "codex"])
    assert.deepEqual(policy.selectableRoutes[tier].map(route => route.id),
      tier === "worker" ? ["pi", "codex", "ember"] : ["pi", "codex"])
    const restored = policyForHarnesses({ ...enabled, "command-code": true })
    assert.deepEqual(restored.rootRoutes[tier][0], { executor: "command-code", ...COMMAND_TIER_MODELS[tier] })
    assert.deepEqual(restored.selectableRoutes[tier].map(route => route.id),
      tier === "worker" ? ["deepseek", "pi", "codex", "ember"] : ["command-code", "pi", "codex"])
    const nativeOpenCodeOff = policyForHarnesses({ ...enabled, opencode: false })
    assert.deepEqual(nativeOpenCodeOff.rootRoutes[tier], policy.rootRoutes[tier])
    const goOff = policyForHarnesses({ ...enabled, "opencode-go": false })
    assert.deepEqual(goOff.rootRoutes[tier].map(route => route.executor), ["codex"])
    const noExecutors = policyForHarnesses({ ...enabled, pi: false, codex: false })
    assert.deepEqual(noExecutors.rootRoutes[tier], [])
    assert.deepEqual(noExecutors.rootRoutes.expert, [])
  }
  assert.deepEqual(policy.selectableRoutes.worker.map(route => [route.id, route.executor, route.model, route.effort, route.default, route.optIn]), [
    ["pi", "pi", "deepseek-v4.1-flash", "high", true, undefined],
    ["codex", "codex", "gpt-6.2-sol", "medium", false, undefined],
    ["ember", "command-code", COMMAND_EMBER_MODEL, "max", false, true],
  ])
  const noExecutors = policyForHarnesses({ ...enabled, pi: false, codex: false })
  assert.deepEqual(noExecutors.rootRoutes.worker, [])
  assert.deepEqual(noExecutors.selectableRoutes.worker.map(route => [route.id, route.optIn]), [["ember", true]])
})

test("Command Code stays disabled as a top-level harness and the worker default routes stay unchanged", () => {
  assert.equal(HARNESS_SWITCHES["command-code"], false)
  const policy = policyForHarnesses(HARNESS_SWITCHES)
  assert.deepEqual(policy.rootRoutes.worker.map(route => route.executor), ["pi", "codex"])
  assert.deepEqual(policy.rootRoutes.worker[0], { executor: "pi", providerID: "opencode-go", model: "deepseek-v4.1-flash", effort: "high" })
  assert.deepEqual(policy.rootRoutes.scout.map(route => route.executor), ["pi", "codex"])
  assert.deepEqual(policy.rootRoutes.mechanic.map(route => route.executor), ["pi", "codex"])
  assert.deepEqual(policy.selectableRoutes.worker.find(route => route.id === "ember"), {
    executor: "command-code", model: COMMAND_EMBER_MODEL, effort: "max", id: "ember", default: false, optIn: true,
  })
})

test("the disabled bridge exports no routes while native tier pins remain available", () => {
  const switches = { ...HARNESS_SWITCHES, "pi-subagent-bridge": false }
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
  assert.deepEqual(NATIVE_FALLBACK.codexModels, { scout: "gpt-6-luna", mechanic: "gpt-6-luna", worker: "gpt-6.2-sol" })
  assert.deepEqual(NATIVE_FALLBACK.codexEfforts, { scout: "medium", mechanic: "high", worker: "medium" })
  assert.equal("claudeEffort" in NATIVE_FALLBACK, false)
  assert.deepEqual(CLAUDE_NATIVE, {
    scout: { model: "haiku" }, mechanic: { model: "sonnet" }, worker: { model: "sonnet" },
    expert: { model: "opus", effort: "xhigh" },
  })
  assert.deepEqual(OPENCODE_NATIVE.models, {
    scout: "opencode/hy4-flash-free", mechanic: "opencode/hy4-flash-free",
    worker: "opencode-go/deepseek-v4.1-flash", expert: "opencode-go/deepseek-v4.1-flash",
  })
  assert.deepEqual(OPENCODE_NATIVE.efforts, { scout: "high", mechanic: "high", worker: "high", expert: "high" })
})

test("Codex native expert and god pins do not widen bridge admission or other harness tiers", () => {
  assert.deepEqual(CODEX_NATIVE, {
    scout: { model: "gpt-6-luna", effort: "medium" },
    mechanic: { model: "gpt-6-luna", effort: "high" },
    worker: { model: "gpt-6.2-sol", effort: "medium" },
    expert: { model: "gpt-6.3-astra", effort: "medium" },
    god: { model: "gpt-6.3-astra", effort: "high" },
  })
  for (const bridge of [false, true]) {
    const policy = policyForHarnesses({ ...HARNESS_SWITCHES, "pi-subagent-bridge": bridge })
    assert.deepEqual(policy.codexNative, CODEX_NATIVE)
    for (const mapping of [policy.rootRoutes, policy.opencode.models, policy.nativePi.goModels,
      policy.commandNative, policy.devinNative, policy.copilotNative, policy.antigravityDirect.tiers])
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
  assert.deepEqual(ROOT_PLANS.worker.codex, { model: "gpt-6.2-sol", effort: "medium" })
  assert.deepEqual(ROOT_PLANS.worker.command, { model: "deepseek/deepseek-v4.1-flash", effort: "high" })
  assert.equal(ROOT_PLANS.worker.commandId, "deepseek")
  assert.equal("bridgeCommand" in ROOT_PLANS.worker, false)
  assert.deepEqual(COMMAND_WORKER_EMBER, { model: "meta/muse-ember", effort: "max" })
  assert.deepEqual(ROOT_PLANS.worker.optInRoutes, [
    { id: "ember", model: "meta/muse-ember", effort: "max" },
  ])
  for (const bridge of [true, false]) {
    const switches = { ...HARNESS_SWITCHES, "pi-subagent-bridge": bridge }
    const policy = policyForHarnesses(switches)
    for (const tier of BRIDGE_TIERS) {
      assert.deepEqual(policy.rootRoutes[tier], routesOf(ROOT_PLANS[tier], switches))
      assert.deepEqual(policy.selectableRoutes[tier], selectableRoutes(ROOT_PLANS[tier], switches))
    }
  }
})

test("prohibited model families include every effort variant but not unrelated names", () => {
  for (const model of [
    "gemini-4-carbon", "gemini-4-carbon-low", "gemini-4-carbon-xhigh", "google/gemini-4-carbon-high",
    "gpt-6-astra", "gpt-6.1-astra-high", "openai/gpt-6.1-astra-xhigh",
    "gpt-6.2-astra", "gpt-6.2-astra-low", "openai/gpt-6.2-astra-xhigh",
    "gpt-6.1-terra", "gpt-6.1-terra-high", "openai/gpt-6.1-terra-xhigh",
    "claude-fable-5-2", "anthropic/claude-fable-5-1", "fable", "fable-5-2",
  ]) {
    assert.equal(isBannedModel(model), true, model)
  }
  assert.equal(isBannedModel("gemini-4-carbonite"), false)
  assert.equal(isBannedModel("claude-opus-5-5"), false)
  assert.equal(isBannedModel("fableist"), false)
  assert.equal(isBannedModel("openai/gpt-6.2-sol-xhigh"), false)
  assert.equal(isBannedModel("gpt-6.2-astra-preview"), true)
  assert.equal(isBannedModel("gpt-6.2-terra"), false)
  assert.equal(isBannedModel("gpt-6.3-astra"), false)
  assert.equal(isBannedModel("openai/gpt-6.3-astra-xhigh"), false)
  for (const tier of BRIDGE_TIERS) {
    for (const route of routesOf(ROOT_PLANS[tier], { ...HARNESS_SWITCHES, "pi-subagent-bridge": true }))
      assert.equal(isBannedModel(route.model), false, tier + " " + route.model)
    for (const route of selectableRoutes(ROOT_PLANS[tier], { ...HARNESS_SWITCHES, "pi-subagent-bridge": true }))
      assert.equal(isBannedModel(route.model), false, tier + " " + route.model)
  }
  assert.deepEqual(BANNED_MODELS, [
    "gemini-4-carbon", "gpt-6-astra", "gpt-6.1-astra", "gpt-6.2-astra", "gpt-6.1-terra", "claude-fable", "fable",
  ])
})

test("projection contains each native model once without widening read-only tools", () => {
  assert.deepEqual(PI_MODEL_ALLOWLIST, [
    "opencode-go/deepseek-v4.1-flash", "opencode-go/muse-spark-1.3-contributor", "devin/swe-2.1",
  ])
  assert.equal(new Set(PI_MODEL_ALLOWLIST).size, PI_MODEL_ALLOWLIST.length)
  for (const tool of ["bash", "edit", "write"]) assert.equal((TIER_TOOLS.scout as readonly string[]).includes(tool), false)
  assert.deepEqual(JSON.parse(JSON.stringify(POLICY)), POLICY)
  assert.deepEqual(Object.keys(POLICY.rootRoutes), POLICY.tiers)
})

test("only the Contributor Spark model is admitted from the Muse family", () => {
  const policy = policyForHarnesses({ ...HARNESS_SWITCHES, "pi-subagent-bridge": true })
  for (const tier of BRIDGE_TIERS)
    for (const route of [...policy.rootRoutes[tier], ...policy.selectableRoutes[tier]]) {
      assert.notEqual("providerID" in route ? route.providerID : null, "muse-sdk")
      assert.notEqual(route.model, "muse-spark-1.3")
    }
  assert.ok(PI_MODEL_ALLOWLIST.includes("opencode-go/muse-spark-1.3-contributor"))
  for (const model of PI_MODEL_ALLOWLIST) {
    assert.ok(!model.startsWith("muse-sdk/"))
    assert.ok(!model.endsWith("/muse-spark-1.3"))
  }
})

test("Antigravity uses native-only Neon and Hydrogen tiers", () => {
  assert.deepEqual(ANTIGRAVITY_DIRECT.main, { model: "gemini-4-neon-high", effort: "high" })
  assert.deepEqual(ANTIGRAVITY_DIRECT.god, { model: "gemini-4-neon-high", effort: "high" })
  assert.deepEqual(ANTIGRAVITY_DIRECT.tiers, {
    scout: { name: "usr-scout", model: "gemini-4-hydrogen-low", effort: "low", selector: "flash" },
    mechanic: { name: "usr-mechanic", model: "gemini-4-hydrogen-low", effort: "low", selector: "flash" },
    worker: { name: "usr-worker", model: "gemini-4-neon-low", effort: "low", selector: "pro" },
    expert: { name: "usr-expert", model: "gemini-4-neon-medium", effort: "medium", selector: "pro" },
  })
  assert.deepEqual(new Set(ANTIGRAVITY_DIRECT.models), new Set([
    ANTIGRAVITY_DIRECT.main.model, ANTIGRAVITY_DIRECT.god.model,
    ...Object.values(ANTIGRAVITY_DIRECT.tiers).map(pin => pin.model),
  ]))
  const policy = policyForHarnesses({ ...HARNESS_SWITCHES, "pi-subagent-bridge": true })
  assert.ok(Object.values(policy.rootRoutes).flat().every(route => !route.model.startsWith("gemini-4-neon-") && !route.model.startsWith("gemini-4-hydrogen-")))
  assert.equal(isBannedModel(ANTIGRAVITY_DIRECT.manualCarbon), true)
  assert.ok(!(ANTIGRAVITY_DIRECT.models as readonly string[]).includes(ANTIGRAVITY_DIRECT.manualCarbon))
})
