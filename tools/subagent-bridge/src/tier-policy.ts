/**
 * Typed tier lattice for nested Pi delegation, over the pins generated from tools/policy.
 * No God tier exists in this bridge. A child can have only one more generation.
 */
import {
  DELEGATION, GO_TIER_MODELS, OPENROUTER_TIER_MODELS, PI_RUN_DEADLINE_MS as RUN_DEADLINE_MS, TIERS, TOKEN_PASS_TIER_MODELS,
} from "./policy-data.generated.ts"

export {
  DELEGATION, GO_TIER_MODELS, MAX_SUBAGENT_DEPTH, OPENROUTER_AGENT_NAMES, OPENROUTER_DELEGATION, OPENROUTER_ROUTING,
  OPENROUTER_THINKING_LEVEL_MAP, OPENROUTER_TIER_MODELS, PI_MODEL_ALLOWLIST, TIER_TOOLS, TIERS, TIERS as BRIDGE_TIERS,
  TOKEN_PASS_AGENT_NAMES, TOKEN_PASS_DELEGATION, TOKEN_PASS_TIER_MODELS,
} from "./policy-data.generated.ts"
export type Tier = (typeof TIERS)[number]
/** The bridge admits only these tiers. Expert is Pi-only at the pinned Max effort. */
export type BridgeTier = Tier
export type Effort = "off" | "low" | "medium" | "high" | "xhigh" | "max"

/** Pi thinking level for a pinned variant. Unknown variants throw instead of silently clamping to a default. */
export function thinkingLevelForVariant(variant: string): Effort {
  switch (variant) {
    case "off": case "low": case "medium": case "high": case "xhigh": case "max":
      return variant
    default: throw new Error(`Unapproved Pi thinking level: ${variant}`)
  }
}

// pi-subagents silently defaults an unset run to 30 minutes; the deadline is explicit instead.
export const PI_RUN_DEADLINE_MS: number = RUN_DEADLINE_MS

export type ChildOf<P extends Tier> = (typeof DELEGATION)[P][number]
export type AllowedChild = { readonly [P in Tier]: ChildOf<P> }

export const OPENROUTER_PROVIDER_ID = OPENROUTER_TIER_MODELS.scout.providerID
export const OPENROUTER_MODEL_ID = OPENROUTER_TIER_MODELS.scout.id
export const TOKEN_PASS_PROVIDER_ID = TOKEN_PASS_TIER_MODELS.scout.providerID

export type OpenRouterTier = keyof typeof OPENROUTER_TIER_MODELS
/** The Pi provider a named tier agent belongs to. */
export function providerForPiAgent(name: string): string {
  if (name.startsWith("devin-")) return "devin"
  if (name.startsWith("openrouter-")) return "openrouter"
  if (name.startsWith("token-pass-")) return TOKEN_PASS_PROVIDER_ID
  return "opencode-go"
}

export function isTier(value: unknown): value is Tier {
  return typeof value === "string" && TIERS.some((tier) => tier === value)
}
export function isBridgeTier(value: unknown): value is BridgeTier {
  return typeof value === "string" && TIERS.some((tier) => tier === value)
}

export function canDelegate<P extends Tier>(parent: P, child: Tier): child is ChildOf<P> {
  return DELEGATION[parent].some((tier: Tier) => tier === child)
}

export function assertDelegation<P extends Tier>(parent: P, child: unknown): asserts child is ChildOf<P> {
  if (!isTier(child) || !canDelegate(parent, child))
    throw new Error(`Tier ${parent} cannot delegate to ${String(child)}`)
}

/** Exact pins admitted for nested spawns, per tier. */
export type GoModelRef = { providerID: string; id: string; variant?: string }
export function tierForModel(model: GoModelRef, readOnly: boolean): Tier {
  const tokenPassTier = TIERS.find(candidate => {
    const expected = TOKEN_PASS_TIER_MODELS[candidate]
    return model.providerID === expected.providerID && model.id === expected.id &&
      model.variant === expected.variant && readOnly === (candidate === "scout")
  })
  if (tokenPassTier) return tokenPassTier
  const openRouterTier = (Object.keys(OPENROUTER_TIER_MODELS) as OpenRouterTier[]).find((candidate) => {
    const expected = OPENROUTER_TIER_MODELS[candidate]
    return model.providerID === expected.providerID &&
      model.id === expected.id && model.variant === expected.variant &&
      readOnly === (candidate === "scout")
  })
  if (openRouterTier) return openRouterTier
  const tier = [...TIERS].reverse().find((candidate) => {
    const expected = GO_TIER_MODELS[candidate]
    return expected.providerID === model.providerID &&
      expected.id === model.id && expected.variant === model.variant
  })
  if (tier && readOnly === (tier === "scout")) return tier
  throw new Error("Unapproved Pi tier, model/effort or tool scope")
}
