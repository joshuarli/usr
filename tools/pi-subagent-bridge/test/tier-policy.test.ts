import test from "node:test"
import assert from "node:assert/strict"
import { mkdtempSync, mkdirSync, rmSync, writeFileSync, existsSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"
import { ALL_HARNESSES, NO_HARNESSES } from "./harness-fixtures.ts"
import { policyForHarnesses } from "../src/policy.ts"
import { renderOutputs } from "../../policy/generate.ts"
import {
  assertDelegation, canDelegate, DELEGATION, GO_TIER_MODELS,
  DEVIN_TIER_MODELS, DEVIN_AGENT_NAMES, DEVIN_DELEGATION,
  OPENROUTER_TIER_MODELS, OPENROUTER_AGENT_NAMES, OPENROUTER_DELEGATION,
  MAX_SUBAGENT_DEPTH, PI_MODEL_ALLOWLIST, PI_RUN_DEADLINE_MS,
  TIER_TOOLS, TIERS, tierForModel, type ChildOf, type Tier,
} from "../src/tier-policy.ts"
import { nestedCallRefusal, registerTierGuard } from "./tier-fixtures.ts"
import { resolveCurrentSubagentCapabilityCeiling } from "pi-subagents/capability-ceiling"
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent"
import { assertTierProfile, assertTierProfiles, tierGuardPath } from "../src/tier-profile.ts"

test("bridge-managed nested Pi children cannot launch or continue after global disable", () => {
  const disabled = { ...ALL_HARNESSES, "pi-subagent-bridge": false }
  for (const input of [
    { agent: "scout", task: "Read files", options: { agentScope: "user" } },
    { action: "resume", id: "old" }, { action: "steer", id: "old" },
  ]) assert.match(nestedCallRefusal("worker", "subagent", input, "go", disabled) ?? "", /pi-subagent-bridge is disabled/)
  for (const action of ["status", "interrupt", "stop"])
    assert.equal(nestedCallRefusal("worker", "subagent", { action, id: "old" }, "go", disabled), undefined)
})

// The types must reject an expert/grandchild escalation even when the caller is
// generically parameterized. @ts-expect-error checks are compile-time gates.
function typechecked<P extends Tier>(_parent: P, _child: NoInfer<ChildOf<P>>): void {}
if (false) {
  typechecked("worker", "scout")
  typechecked("worker", "worker")
  // @ts-expect-error experts exceed the worker tier
  typechecked("worker", "expert")
  // @ts-expect-error only scout may descend from scout
  typechecked("scout", "mechanic")
  // @ts-expect-error god is not a Tier at all
  typechecked("expert", "god")
}

function profile(tier: Tier, family: "go" | "devin" | "openrouter" = "go"): string {
  const devin = family === "devin"
  const devinTier = tier as keyof typeof DEVIN_TIER_MODELS
  const pin = devin ? DEVIN_TIER_MODELS[devinTier] : family === "openrouter" ? OPENROUTER_TIER_MODELS[tier] : GO_TIER_MODELS[tier]
  const name = devin ? DEVIN_AGENT_NAMES[devinTier] : family === "openrouter" ? OPENROUTER_AGENT_NAMES[tier] : tier
  const children = devin ? DEVIN_DELEGATION[devinTier] : family === "openrouter" ? OPENROUTER_DELEGATION[tier] : DELEGATION[tier]
  return [
    "---", "name: " + name, "description: Fixed profile",
    "model: " + pin.providerID + "/" + pin.id,
    "thinking: " + pin.variant,
    "tools:", ...TIER_TOOLS[tier].map(tool => "  - " + tool),
    "allowNestedSubagents: true",
    "maxSubagentDepth: " + MAX_SUBAGENT_DEPTH,
    "timeoutMs: " + PI_RUN_DEADLINE_MS,
    "allowedAgents:", ...(children as readonly string[]).map((child) => "  - " + child),
    "---", "Profile body.",
  ].join("\n") + "\n"
}
function profileSettings(): object {
  return { subagents: {
    agentOverrides: Object.fromEntries([
      ...TIERS.map((tier) => [tier, { model: GO_TIER_MODELS[tier].providerID + "/" + GO_TIER_MODELS[tier].id,
        thinking: GO_TIER_MODELS[tier].variant }]),
      ...Object.entries(DEVIN_TIER_MODELS).map(([tier, pin]) => [
        DEVIN_AGENT_NAMES[tier as keyof typeof DEVIN_AGENT_NAMES],
        { model: pin.providerID + "/" + pin.id, thinking: pin.variant }]),
      ...Object.entries(OPENROUTER_TIER_MODELS).map(([tier, pin]) => [
        OPENROUTER_AGENT_NAMES[tier as keyof typeof OPENROUTER_AGENT_NAMES],
        { model: pin.providerID + "/" + pin.id, thinking: pin.variant }]),
    ]),
    modelScope: { enforce: true, strict: true,
      allow: [...PI_MODEL_ALLOWLIST],
      agents: Object.fromEntries([
        ...TIERS.map((tier) => [tier, { allow: [GO_TIER_MODELS[tier].providerID + "/" + GO_TIER_MODELS[tier].id] }]),
        ...Object.entries(DEVIN_TIER_MODELS).map(([tier, pin]) => [
          DEVIN_AGENT_NAMES[tier as keyof typeof DEVIN_AGENT_NAMES],
          { allow: [pin.providerID + "/" + pin.id] }]),
        ...Object.entries(OPENROUTER_TIER_MODELS).map(([tier, pin]) => [
          OPENROUTER_AGENT_NAMES[tier as keyof typeof OPENROUTER_AGENT_NAMES],
          { allow: [pin.providerID + "/" + pin.id] }]),
      ]),
    },
  } }
}

test("typed lattice is reflexive/monotone and excludes escalation or god", () => {
  assert.equal(MAX_SUBAGENT_DEPTH, 2)
  const expected = [1, 2, 3, 4]
  for (const [i, parent] of TIERS.entries()) {
    assert.equal(DELEGATION[parent].length, expected[i])
    for (const child of TIERS) assert.equal(canDelegate(parent, child), TIERS.indexOf(child) <= i)
    assert.throws(() => assertDelegation(parent, "god"), /cannot delegate/)
  }
  assert.equal(canDelegate("worker", "mechanic"), true)
  assert.equal(canDelegate("worker", "expert"), false)
})

test("pinned model / effective effort is a typed role identity, not a string lookup", () => {
  for (const tier of TIERS) {
    const model = GO_TIER_MODELS[tier]
    assert.equal(tierForModel(model, tier === "scout"), tier === "mechanic" ? "worker" : tier)
    assert.throws(() => tierForModel({ ...model, variant: "xhigh" }, tier === "scout"), /Unapproved/)
  }
  assert.throws(() => tierForModel({ providerID: "muse-sdk", id: "muse-spark-1.3", variant: "max" }, false), /Unapproved/)
})

test("code-owned tool boundary rejects model overrides, scripts, tier escalation, worktree escape", () => {
  assert.equal(nestedCallRefusal("worker", "subagent", { agent: "scout", task: "Read relevant files", options: { agentScope: "user" } }), undefined)
  assert.equal(nestedCallRefusal("mechanic", "subagent", { agent: "mechanic", task: "Make scoped change", options: { agentScope: "user" } }), undefined)
  assert.equal(nestedCallRefusal("expert", "subagent", { agent: "expert", task: "Investigate", options: { agentScope: "user" } }), undefined)
  for (const input of [
    { agent: "expert", task: "escalate", options: { agentScope: "user" } },
    { agent: "worker", task: "missing scope" },
    { agent: "worker", task: "project shadow", options: { agentScope: "project" } },
    { agent: "worker", task: "mixed options", options: { agentScope: "user", model: "opencode-go/deepseek-v4.1-flash:max" } },
    { agent: "god", task: "escalate" },
    { agent: "worker", task: "bypass", options: { agentScope: "user" }, model: "opencode-go/deepseek-v4.1-flash:max" },
    { agent: "worker", task: "bypass", cwd: "/tmp/outside" },
    { agent: "worker", task: "bypass", worktree: true },
    { agent: "worker", task: "bypass", options: { model: "expert" } },
    { agent: "worker", task: "bypass", tools: ["bash"] },
    { agent: "worker", task: "bypass", workflow: "./script.js" },
    { agent: "worker", task: "bypass", count: 4 },
    { agent: "worker", task: "" },
  ]) assert.ok(nestedCallRefusal("worker", "subagent", input), JSON.stringify(input))
  assert.ok(nestedCallRefusal("worker", "subagent_launch", { agent: "worker" }))
  assert.ok(nestedCallRefusal("scout", "subagent", { agent: "mechanic", task: "edit", options: { agentScope: "user" } }))
  assert.equal(nestedCallRefusal("worker", "subagent", { action: "status", id: "a" }), undefined)
  assert.ok(nestedCallRefusal("worker", "subagent", { action: "create" }))
  assert.equal(nestedCallRefusal("worker", "read", { path: "README" }), undefined)
})

test("real YAML profiles are validated as runtime policy; drift fails before spawning", () => {
  for (const tier of TIERS) {
    const family = "go" as const
    assertTierProfile(tier, profile(tier, family), family)
    assert.ok(tierGuardPath(tier).pathname.endsWith("/" + tier + ".ts"))
    assert.throws(() => assertTierProfile(tier,
      profile(tier, family).replace("maxSubagentDepth: 2", "maxSubagentDepth: 3"), family), /Unapproved/)
    assert.throws(() => assertTierProfile(tier,
      profile(tier, family).replace("allowedAgents:", "allowedAgents:\n  - god"), family), /allowlist/)
    assert.throws(() => assertTierProfile(tier,
      profile(tier, family).replace("tools:", "tools:\n  - unrestricted_shell"), family), /allowlist/)
    assert.throws(() => assertTierProfile(tier,
      profile(tier, family).replace("model: " + GO_TIER_MODELS[tier].providerID, "model: openrouter"), family), /Unapproved/)
    assert.throws(() => assertTierProfile(tier,
      profile(tier, family).replace("timeoutMs: " + PI_RUN_DEADLINE_MS, "timeoutMs: 1800000"), family), /Unapproved/)
    assert.throws(() => assertTierProfile(tier,
      profile(tier, family).replace("timeoutMs: " + PI_RUN_DEADLINE_MS + "\n", ""), family), /Unapproved/)
  }
  for (const tier of Object.keys(DEVIN_TIER_MODELS) as (keyof typeof DEVIN_TIER_MODELS)[]) {
    assertTierProfile(tier, profile(tier, "devin"), "devin")
    assert.ok(existsSync(tierGuardPath(tier, { providerID: "devin" })))
    assert.throws(() => assertTierProfile(tier,
      profile(tier, "devin").replace("thinking: " + DEVIN_TIER_MODELS[tier].variant, "thinking: xhigh"), "devin"), /Unapproved/)
  }
  assert.deepEqual(Object.keys(DEVIN_TIER_MODELS), ["scout", "mechanic", "worker", "expert"])
  assert.throws(() => assertTierProfile("expert", profile("expert"), "devin"), /Unapproved/)
})

test("profile checks enforce one exact pinned scope and one max depth", () => {
  const home = mkdtempSync(join(tmpdir(), "usr-tier-policy-"))
  const agentDir = join(home, "agents")
  mkdirSync(agentDir)
  try {
    for (const tier of TIERS) writeFileSync(join(agentDir, tier + ".md"), profile(tier))
    for (const tier of Object.keys(DEVIN_TIER_MODELS) as (keyof typeof DEVIN_TIER_MODELS)[])
      writeFileSync(join(agentDir, DEVIN_AGENT_NAMES[tier] + ".md"), profile(tier, "devin"))
    for (const tier of TIERS)
      writeFileSync(join(agentDir, OPENROUTER_AGENT_NAMES[tier] + ".md"), profile(tier, "openrouter"))
    const settings = profileSettings()
    writeFileSync(join(home, "settings.json"), JSON.stringify(settings))
    mkdirSync(join(home, "extensions", "subagent"), { recursive: true })
    writeFileSync(join(home, "extensions", "subagent", "config.json"), JSON.stringify({ maxSubagentDepth: 2 }))
    assert.doesNotThrow(() => assertTierProfiles(home))
    const extra = structuredClone(settings) as { subagents: { modelScope: { allow: string[] } } }
    extra.subagents.modelScope.allow.push("openrouter/foo")
    writeFileSync(join(home, "settings.json"), JSON.stringify(extra))
    assert.throws(() => assertTierProfiles(home), /allowlist/)
    writeFileSync(join(home, "settings.json"), JSON.stringify(settings))
    writeFileSync(join(home, "extensions", "subagent", "config.json"), JSON.stringify({ maxSubagentDepth: 3 }))
    assert.throws(() => assertTierProfiles(home), /depth\/model/)
  } finally {
    rmSync(home, { recursive: true, force: true })
  }
})

test("a host not yet synced with OpenRouter profiles keeps its other lanes; a partial sync fails closed", () => {
  const home = mkdtempSync(join(tmpdir(), "usr-tier-policy-unsynced-"))
  const agentDir = join(home, "agents")
  mkdirSync(agentDir)
  try {
    for (const tier of TIERS) writeFileSync(join(agentDir, tier + ".md"), profile(tier))
    for (const tier of Object.keys(DEVIN_TIER_MODELS) as (keyof typeof DEVIN_TIER_MODELS)[])
      writeFileSync(join(agentDir, DEVIN_AGENT_NAMES[tier] + ".md"), profile(tier, "devin"))
    mkdirSync(join(home, "extensions", "subagent"), { recursive: true })
    writeFileSync(join(home, "extensions", "subagent", "config.json"), JSON.stringify({ maxSubagentDepth: 2 }))
    const unsynced = profileSettings() as { subagents: { agentOverrides: Record<string, unknown>; modelScope: { allow: string[]; agents: Record<string, unknown> } } }
    unsynced.subagents.modelScope.allow = unsynced.subagents.modelScope.allow.filter(model => !model.startsWith("openrouter/"))
    for (const name of Object.values(OPENROUTER_AGENT_NAMES)) {
      delete unsynced.subagents.agentOverrides[name]
      delete unsynced.subagents.modelScope.agents[name]
    }
    writeFileSync(join(home, "settings.json"), JSON.stringify(unsynced))
    assert.doesNotThrow(() => assertTierProfiles(home))
    const partial = structuredClone(unsynced) as typeof unsynced
    partial.subagents.modelScope.allow.push("openrouter/deepseek/deepseek-v4.1-flash-1214")
    writeFileSync(join(home, "settings.json"), JSON.stringify(partial))
    assert.throws(() => assertTierProfiles(home), /ENOENT|Unapproved/)
  } finally {
    rmSync(home, { recursive: true, force: true })
  }
})

test("installed child guard registers a real monotonic capability ceiling", () => {
  const callbacks = new Map<string, (...args: unknown[]) => unknown>()
  const fakePi = { on(event: string, handler: (...args: unknown[]) => unknown) {
    callbacks.set(event, handler)
  } } as unknown as ExtensionAPI
  registerTierGuard("worker")(fakePi)
  const sessionId = "usr-capability-test"
  const started = callbacks.get("session_start")
  const launch = callbacks.get("tool_call")
  const shutdown = callbacks.get("session_shutdown")
  assert.ok(started && launch && shutdown)
  started({}, { sessionManager: { getSessionId: () => sessionId } })
  try {
    assert.deepEqual(resolveCurrentSubagentCapabilityCeiling(sessionId)?.allowedAgents,
      ["mechanic", "scout", "worker"])
    const refused = launch({ toolName: "subagent",
      input: { agent: "expert", task: "Escalate", options: { agentScope: "user" } } })
    assert.deepEqual(refused, { block: true, reason: "Tier worker cannot delegate to expert" })
    assert.equal(launch({ toolName: "subagent",
      input: { agent: "mechanic", task: "Scoped change", options: { agentScope: "user" } } }), undefined)
  } finally {
    shutdown({})
  }
  assert.equal(resolveCurrentSubagentCapabilityCeiling(sessionId), undefined)
})

test("Devin pins SWE-2.1 thinking by tier; escapes fail closed", () => {
  for (const tier of Object.keys(DEVIN_TIER_MODELS) as (keyof typeof DEVIN_TIER_MODELS)[]) {
    const pin = DEVIN_TIER_MODELS[tier]
    assert.equal(tierForModel(pin, tier === "scout"), tier)
    assert.throws(() => tierForModel(pin, tier !== "scout"), /Unapproved/)
    const pinned = Object.values(DEVIN_TIER_MODELS).map(other => other.variant as string)
    for (const variant of ["off", "minimal", "low", "medium", "high", "xhigh", "max"].filter(v => v !== pin.variant)) {
      const readOnly = tier === "scout"
      const owner = (Object.keys(DEVIN_TIER_MODELS) as (keyof typeof DEVIN_TIER_MODELS)[])
        .find(other => DEVIN_TIER_MODELS[other].variant === variant && (other === "scout") === readOnly)
      if (!pinned.includes(variant) || !owner)
        assert.throws(() => tierForModel({ ...pin, variant }, readOnly), /Unapproved/)
      else
        assert.equal(tierForModel({ ...pin, variant }, readOnly), owner)
    }
    assert.equal(nestedCallRefusal(tier, "subagent", {
      agent: DEVIN_AGENT_NAMES[tier], task: "Implement", options: { agentScope: "user" },
    }, "devin"), undefined)
  }
  assert.ok(nestedCallRefusal("worker", "subagent", {
    agent: "worker", task: "Escalate", options: { agentScope: "user" },
  }, "devin"))
  assert.ok(nestedCallRefusal("worker", "subagent", {
    agent: "expert", task: "Escalate", options: { agentScope: "user" },
  }, "devin"))
  assert.ok(nestedCallRefusal("scout", "subagent", {
    agent: "mechanic", task: "Escalate", options: { agentScope: "user" },
  }, "devin"))
  assert.ok(nestedCallRefusal("expert", "subagent", {
    agent: "devin-worker", task: "Escalate", options: { agentScope: "user" },
  }, "devin"))
})


test("OpenRouter pins the exact 1214 model at none/low/high/max semantics; every other variant or id fails closed", () => {
  assert.deepEqual(OPENROUTER_TIER_MODELS, {
    scout: { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "off" },
    mechanic: { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "low" },
    worker: { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "high" },
    expert: { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "max" },
  })
  for (const tier of TIERS) {
    const pin = OPENROUTER_TIER_MODELS[tier]
    assert.equal(tierForModel(pin, tier === "scout"), tier)
    assert.throws(() => tierForModel(pin, tier !== "scout"), /Unapproved/)
    assert.ok(existsSync(tierGuardPath(tier, { providerID: "openrouter" })))
    assertTierProfile(tier, profile(tier, "openrouter"), "openrouter")
    for (const variant of ["none", "minimal", "medium", "xhigh"])
      assert.throws(() => tierForModel({ ...pin, variant }, tier === "scout"), /Unapproved/, `${tier} ${variant}`)
    for (const id of ["deepseek/deepseek-v4.1-flash", "deepseek/deepseek-v4.1-flash-1214:free", "deepseek/deepseek-v4.1-flash-latest", "openai/gpt-6.1-terra"])
      assert.throws(() => tierForModel({ ...pin, id }, tier === "scout"), /Unapproved/, `${tier} ${id}`)
  }
  assert.equal(nestedCallRefusal("worker", "subagent", {
    agent: "openrouter-worker", task: "Implement", options: { agentScope: "user" },
  }, "openrouter"), undefined)
  assert.equal(nestedCallRefusal("expert", "subagent", {
    agent: "openrouter-expert", task: "Review", options: { agentScope: "user" },
  }, "openrouter"), undefined)
  assert.ok(nestedCallRefusal("worker", "subagent", {
    agent: "openrouter-expert", task: "Escalate", options: { agentScope: "user" },
  }, "openrouter"))
  assert.ok(nestedCallRefusal("scout", "subagent", {
    agent: "openrouter-mechanic", task: "Escalate", options: { agentScope: "user" },
  }, "openrouter"))
  assert.ok(nestedCallRefusal("worker", "subagent", {
    agent: "openrouter-worker", task: "Escalate from free", options: { agentScope: "user" },
  }, "go"))
  assert.match(nestedCallRefusal("worker", "subagent", {
    agent: "openrouter-worker", task: "Implement", options: { agentScope: "user" },
  }, "openrouter", { ...ALL_HARNESSES, openrouter: false }) ?? "", /disabled/)
})

test("generated Pi settings and profile validation agree for independently disabled providers", () => {
  const repository = fileURLToPath(new URL("../../..", import.meta.url))
  const prefix = "dotfiles/base/.pi/agent/"
  const scenarios = [
    { name: "both", switches: ALL_HARNESSES, names: [...TIERS, ...Object.values(DEVIN_AGENT_NAMES), ...Object.values(OPENROUTER_AGENT_NAMES)] },
    { name: "Go only", switches: { ...ALL_HARNESSES, devin: false }, names: [...TIERS, ...Object.values(OPENROUTER_AGENT_NAMES)] },
    { name: "Devin only", switches: { ...ALL_HARNESSES, "opencode-go": false }, names: [...Object.values(DEVIN_AGENT_NAMES), ...Object.values(OPENROUTER_AGENT_NAMES)] },
    { name: "OpenRouter only", switches: { ...ALL_HARNESSES, devin: false, "opencode-go": false }, names: [...Object.values(OPENROUTER_AGENT_NAMES)] },
    { name: "none", switches: NO_HARNESSES, names: [] },
  ]
  for (const scenario of scenarios) {
    const home = mkdtempSync(join(tmpdir(), "usr-enabled-profiles-"))
    try {
      const outputs = renderOutputs(repository, policyForHarnesses(scenario.switches))
      for (const output of outputs) {
        if (!output.path.startsWith(prefix)) continue
        const local = output.path.slice(prefix.length)
        const agent = /^agents\/(.+)\.md$/.exec(local)
        if (agent && !scenario.names.some(name => name === agent[1])) continue
        const path = join(home, local)
        mkdirSync(dirname(path), { recursive: true })
        writeFileSync(path, output.content)
      }
      assert.doesNotThrow(() => assertTierProfiles(home, scenario.switches), scenario.name)
      if (scenario.name === "Go only") {
        const settings = profileSettings()
        writeFileSync(join(home, "settings.json"), JSON.stringify(settings))
        assert.throws(() => assertTierProfiles(home, scenario.switches), /allowlist/)
      }
    } finally { rmSync(home, { recursive: true, force: true }) }
  }
})

test("nested disabled providers reject new work while allowing observation and cancellation", () => {
  const task = { agent: "devin-worker", task: "Implement", options: { agentScope: "user" } }
  assert.match(nestedCallRefusal("worker", "subagent", task, "devin", { ...ALL_HARNESSES, devin: false }) ?? "", /disabled/)
  const goTask = { ...task, agent: "scout" }
  assert.match(nestedCallRefusal("worker", "subagent", goTask, "devin", { ...ALL_HARNESSES, "opencode-go": false }) ?? "", /disabled/)
  for (const action of ["resume", "steer"])
    assert.match(nestedCallRefusal("worker", "subagent", { action, id: "old" }, "go", NO_HARNESSES) ?? "", /disabled/)
  for (const action of ["status", "interrupt"])
    assert.equal(nestedCallRefusal("worker", "subagent", { action, id: "old" }, "go", NO_HARNESSES), undefined)
})
