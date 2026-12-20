import { piProviderEnabled, type HarnessSwitches } from "./harnesses.ts"
import { readFileSync } from "node:fs"
import { join } from "node:path"
import { parseDocument } from "yaml"
import {
  DELEGATION, GO_TIER_MODELS, providerForPiAgent,
  OPENROUTER_AGENT_NAMES, OPENROUTER_DELEGATION, OPENROUTER_TIER_MODELS,
  TOKEN_PASS_TIER_MODELS, TOKEN_PASS_AGENT_NAMES, TOKEN_PASS_DELEGATION, TOKEN_PASS_PROVIDER_ID,
  MAX_SUBAGENT_DEPTH, PI_MODEL_ALLOWLIST, PI_RUN_DEADLINE_MS, TIER_TOOLS, TIERS, type Tier,
} from "./tier-policy.ts"

const TIER_GUARDS = {
  scout: new URL("./guards/scout.ts", import.meta.url),
  mechanic: new URL("./guards/mechanic.ts", import.meta.url),
  worker: new URL("./guards/worker.ts", import.meta.url),
  expert: new URL("./guards/expert.ts", import.meta.url),
} as const satisfies Record<Tier, URL>

const OPENROUTER_GUARDS = {
  scout: new URL("./guards/openrouter-scout.ts", import.meta.url),
  mechanic: new URL("./guards/openrouter-mechanic.ts", import.meta.url),
  worker: new URL("./guards/openrouter-worker.ts", import.meta.url),
  expert: new URL("./guards/openrouter-expert.ts", import.meta.url),
} as const satisfies Record<keyof typeof OPENROUTER_TIER_MODELS, URL>
const TOKEN_PASS_GUARDS = {
  scout: new URL("./guards/token-pass-scout.ts", import.meta.url),
  mechanic: new URL("./guards/token-pass-mechanic.ts", import.meta.url),
  worker: new URL("./guards/token-pass-worker.ts", import.meta.url),
  expert: new URL("./guards/token-pass-expert.ts", import.meta.url),
} as const satisfies Record<Tier, URL>
export function tierGuardPath(tier: Tier, model?: { providerID: string }): URL {
  if (model?.providerID === "devin") throw new Error("Devin is native-only")
  if (model?.providerID === "openrouter") return OPENROUTER_GUARDS[tier]
  if (model?.providerID === TOKEN_PASS_PROVIDER_ID) return TOKEN_PASS_GUARDS[tier]
  return TIER_GUARDS[tier]
}

function record(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value))
    throw new Error("Expected a policy object")
  return value as Record<string, unknown>
}

function exactList(value: unknown, expected: readonly string[], description: string): void {
  if (!Array.isArray(value) || value.length !== expected.length ||
      !value.every((item, index) => item === expected[index]))
    throw new Error(`Delegation policy drift in ${description}: expected exact typed allowlist`)
}

/**
 * A profile is a runtime contract consumed by pi-subagents, not a guideline.
 * Validate the parsed YAML against the code-owned tier graph before admitting
 * a new root worker. A locally edited/synced profile cannot widen authority.
 */
export function assertTierProfile(tier: Tier, markdown: string, family: "go" | "openrouter" | "token-pass" = "go", switches?: HarnessSwitches): void {
  const match = /^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)/.exec(markdown)
  if (!match) throw new Error(`Missing Pi agent frontmatter: ${tier}`)
  const parsed = parseDocument(match[1]!, { uniqueKeys: true })
  if (parsed.errors.length) throw new Error(`Invalid Pi agent YAML ${tier}: ${parsed.errors[0]?.message}`)
  const config = record(parsed.toJS())
  let pinned: { readonly providerID: string; readonly id: string; readonly variant: string }
  let name: string
  let children: readonly string[]
  if (family === "openrouter") {
    pinned = OPENROUTER_TIER_MODELS[tier]
    name = OPENROUTER_AGENT_NAMES[tier]
    children = OPENROUTER_DELEGATION[tier]
  } else if (family === "token-pass") {
    pinned = TOKEN_PASS_TIER_MODELS[tier]
    name = TOKEN_PASS_AGENT_NAMES[tier]
    children = TOKEN_PASS_DELEGATION[tier]
  } else {
    if (family !== "go") throw new Error("Unapproved special provider tier")
    pinned = GO_TIER_MODELS[tier]
    name = tier
    children = DELEGATION[tier]
  }
  if (!piProviderEnabled(pinned.providerID, switches)) throw new Error(`Pi provider ${pinned.providerID} is disabled in harnesses.json`)
  children = children.filter(name => piProviderEnabled(providerForPiAgent(name), switches))
  if (config.name !== name ||
      config.model !== pinned.providerID + "/" + pinned.id ||
      config.thinking !== pinned.variant ||
      config.maxSubagentDepth !== MAX_SUBAGENT_DEPTH ||
      config.allowNestedSubagents !== true ||
      config.timeoutMs !== PI_RUN_DEADLINE_MS)
    throw new Error(`Unapproved Pi tier profile for ${tier}`)
  exactList(config.tools, TIER_TOOLS[tier], `${tier}.tools`)
  exactList(config.allowedAgents, children, `${name}.allowedAgents`)
  // Arbitrary extension, runner, model-scope, or tool overrides are not part of
  // the bridge's delegation surface. Fail closed rather than ignore them.
  const allowedFields = new Set([
    "name", "description", "model", "thinking", "tools",
    "maxSubagentDepth", "allowNestedSubagents", "allowedAgents", "timeoutMs",
  ])
  if (Object.keys(config).some((field) => !allowedFields.has(field)))
    throw new Error(`Unapproved Pi agent profile setting for ${tier}`)
}

export function assertTierProfiles(agentDir: string, switches?: HarnessSwitches, requireTokenPass = false): void {
  const settings = record(JSON.parse(readFileSync(join(agentDir, "settings.json"), "utf8")))
  const sub = record(settings.subagents)
  const modelScope = record(sub.modelScope)
  const extensionConfig = record(JSON.parse(readFileSync(join(agentDir, "extensions", "subagent", "config.json"), "utf8")))
  if (extensionConfig.maxSubagentDepth !== MAX_SUBAGENT_DEPTH ||
      modelScope.enforce !== true || modelScope.strict !== true)
    throw new Error("Pi subagent depth/model scope must be enforced")
  const overrides = record(sub.agentOverrides)
  const agents = record(modelScope.agents)
  const openRouterSynced = (modelScope.allow as string[]).some(model => model.startsWith("openrouter/")) ||
    Object.values(OPENROUTER_AGENT_NAMES).some(name => name in overrides || name in agents)
  const tokenPassSynced = (modelScope.allow as string[]).some(model => model.startsWith(TOKEN_PASS_PROVIDER_ID + "/")) ||
    Object.values(TOKEN_PASS_AGENT_NAMES).some(name => name in overrides || name in agents)
  if (requireTokenPass && !tokenPassSynced) throw new Error("Token Pass profiles are not synced; run sh sync links")
  exactList(modelScope.allow, PI_MODEL_ALLOWLIST.filter(model => {
    const provider = model.split("/")[0]!
    return piProviderEnabled(provider, switches) && (provider !== "openrouter" || openRouterSynced) &&
      (provider !== TOKEN_PASS_PROVIDER_ID || tokenPassSynced)
  }), "global.modelScope.allow")
  for (const tier of TIERS) {
    if (!piProviderEnabled("opencode-go", switches)) continue
    assertTierProfile(tier, readFileSync(join(agentDir, "agents", tier + ".md"), "utf8"), "go", switches)
    const expected = GO_TIER_MODELS[tier]
    const override = record(overrides[tier])
    if (override.model !== expected.providerID + "/" + expected.id ||
        override.thinking !== expected.variant)
      throw new Error(`Unapproved Pi model override for ${tier}`)
    exactList(record(agents[tier]).allow, [expected.providerID + "/" + expected.id],
      `${tier}.modelScope.allow`)
  }
  // A host whose settings predate the OpenRouter profiles has no OpenRouter allow entry, so pi-subagents
  // already blocks every OpenRouter spawn there; skipping keeps synced-out hosts' other lanes working.
  for (const tier of TIERS) {
    if (!piProviderEnabled("openrouter", switches) || !openRouterSynced) continue
    const orName = OPENROUTER_AGENT_NAMES[tier]
    assertTierProfile(tier, readFileSync(join(agentDir, "agents", orName + ".md"), "utf8"), "openrouter", switches)
    const orPin = OPENROUTER_TIER_MODELS[tier]
    const orOverride = record(overrides[orName])
    if (orOverride.model !== orPin.providerID + "/" + orPin.id ||
        orOverride.thinking !== orPin.variant)
      throw new Error(`Unapproved OpenRouter model override for ${orName}`)
    exactList(record(agents[orName]).allow, [orPin.providerID + "/" + orPin.id],
      `${orName}.modelScope.allow`)
  }
  if (piProviderEnabled(TOKEN_PASS_PROVIDER_ID, switches) && tokenPassSynced) {
    for (const tier of TIERS) {
      const name = TOKEN_PASS_AGENT_NAMES[tier]
      assertTierProfile(tier, readFileSync(join(agentDir, "agents", name + ".md"), "utf8"), "token-pass", switches)
      const pin = TOKEN_PASS_TIER_MODELS[tier]
      const override = record(overrides[name])
      if (override.model !== pin.providerID + "/" + pin.id || override.thinking !== pin.variant)
        throw new Error(`Unapproved Token Pass model override for ${name}`)
      exactList(record(agents[name]).allow, [pin.providerID + "/" + pin.id], `${name}.modelScope.allow`)
    }
  }
  const allowedNames: readonly string[] = [
    ...(piProviderEnabled("opencode-go", switches) ? TIERS : []),
    ...(piProviderEnabled("openrouter", switches) && openRouterSynced ? Object.values(OPENROUTER_AGENT_NAMES) : []),
    ...(piProviderEnabled(TOKEN_PASS_PROVIDER_ID, switches) && tokenPassSynced ? Object.values(TOKEN_PASS_AGENT_NAMES) : []),
  ]
  if (Object.keys(overrides).some(name => !allowedNames.includes(name)) ||
      Object.keys(agents).some(name => !allowedNames.includes(name)))
    throw new Error("Unapproved additional Pi subagent tier override")
}
