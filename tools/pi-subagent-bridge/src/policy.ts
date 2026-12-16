/** Operational model policy. Pure data: safe to import in runtime, tests and generators. */
import {
  DELEGATION, GO_TIER_MODELS, MAX_SUBAGENT_DEPTH,
  DEVIN_TIER_MODELS, DEVIN_AGENT_NAMES, DEVIN_DELEGATION,
  OPENROUTER_TIER_MODELS, OPENROUTER_AGENT_NAMES, OPENROUTER_DELEGATION, OPENROUTER_ROUTING, OPENROUTER_THINKING_LEVEL_MAP,
  PI_MODEL_ALLOWLIST, TIER_TOOLS, FX_TIER_TOOLS, BRIDGE_TIERS, type Effort, type Tier, type BridgeTier,
} from "./tier-policy.ts"
import { HARNESS_SWITCHES, bridgeEnabled, bridgePiProviderEnabled, harnessEnabled, type HarnessSwitches } from "./harnesses.ts"
import { CAPABILITIES } from "./capabilities.ts"

export type { Effort } from "./tier-policy.ts"
export type Executor = "codex" | "pi" | "fx"
export type CliExecutor = Exclude<Executor, "pi">
export type CliPin = { readonly model: string; readonly effort: Effort }
export type PiSelection = { readonly providerID: string; readonly id: string; readonly variant: Effort }
export type PiDestinations = readonly [PiSelection, ...PiSelection[]]
export type Route =
  | (CliPin & { readonly executor: Exclude<CliExecutor, "fx"> })
  | (CliPin & { readonly executor: "pi"; readonly providerID: string })

export type RootPlan = {
  readonly kind: "codex-last"
  readonly pi: PiDestinations
  readonly codex: CliPin
  /** Terminal paid route, attempted only after every included route is unavailable and before any edit. */
  readonly terminal?: PiSelection
}

/**
 * A pi-only plan admits exactly its ordered Pi destinations and nothing else:
 * no Codex or FX route exists, so an unavailable provider blocks
 * admission and an execution-time provider failure never falls back.
 */
export type PiOnlyPlan = {
  readonly kind: "pi-only"
  readonly pi: PiDestinations
  /** Terminal paid route, attempted only when no pinned Pi destination can be admitted. */
  readonly terminal?: PiSelection
}
export type AdmissionPlan = RootPlan | PiOnlyPlan
/** Tiers whose root plan is the codex-last CLI/Pi ladder. Expert is pi-only and has no ladder. */
export type LadderTier = Exclude<BridgeTier, "expert">

/** Antigravity CLI native target allocation. The custom-agent schema only admits flash/pro tier hints. */
export const ANTIGRAVITY_DIRECT = {
  models: ["gemini-4-neon-high", "gemini-4-neon-medium", "gemini-4-neon-low", "gemini-4-hydrogen-low"],
  main: { model: "gemini-4-neon-high", effort: "high" },
  god: { model: "gemini-4-neon-high", effort: "high" },
  tiers: {
    scout: { name: "usr-scout", model: "gemini-4-hydrogen-low", effort: "low", selector: "flash" },
    mechanic: { name: "usr-mechanic", model: "gemini-4-hydrogen-low", effort: "low", selector: "flash" },
    worker: { name: "usr-worker", model: "gemini-4-neon-low", effort: "low", selector: "pro" },
    expert: { name: "usr-expert", model: "gemini-4-neon-medium", effort: "medium", selector: "pro" },
  },
  manualCarbon: "gemini-4-carbon-high",
} as const

const codexModels = { small: "gpt-6-luna", coding: "gpt-6.1-terra" } as const
export const CODEX_TIER_MODELS = {
  scout: { model: codexModels.small, effort: "medium" },
  mechanic: { model: codexModels.small, effort: "high" },
  worker: { model: codexModels.coding, effort: "high" },
} as const satisfies Record<LadderTier, CliPin>

export const CODEX_NATIVE = {
  ...CODEX_TIER_MODELS,
  expert: { model: "gpt-6.3-astra", effort: "medium" },
  god: { model: "gpt-6.3-astra", effort: "high" },
} as const satisfies Record<Tier | "god", CliPin>

export const DEVIN_FREE_MODEL = "swe-2-1-max"
/** Native CLI family selector; Devin resolves its recommended lead/sidekick pairing. */
export const DEVIN_FUSION_MODEL = "fusion"
export const DEVIN_NATIVE = {
  scout: { name: "usr-scout", model: DEVIN_FREE_MODEL, effort: "max" },
  mechanic: { name: "usr-mechanic", model: DEVIN_FREE_MODEL, effort: "max" },
  worker: { name: "usr-worker", model: DEVIN_FREE_MODEL, effort: "max" },
  expert: { name: "usr-expert", model: DEVIN_FREE_MODEL, effort: "max" },
} as const satisfies Record<Tier, CliPin & { name: string }>

export const COPILOT_NATIVE = {
  scout: { name: "usr-scout", model: "mai-code-2-flash", effort: "low" },
  mechanic: { name: "usr-mechanic", model: "mai-code-2-flash", effort: "low" },
  worker: { name: "usr-worker", model: "mai-code-2", effort: "medium" },
  expert: { name: "usr-expert", model: "mai-code-2", effort: "high" },
} as const satisfies Record<Tier, CliPin & { name: string }>

/**
 * Ordered admission plan per admitted bridge tier. The lower tiers climb the
 * codex-last ladder without Devin; expert is pi-only on the pinned Devin SWE-2.1
 * max lane, which DEVIN_BRIDGE_DISABLED keeps blocked.
 */
export const ROOT_PLANS = {
  scout: {
    kind: "codex-last",
    pi: [GO_TIER_MODELS.scout], codex: CODEX_TIER_MODELS.scout,
    terminal: OPENROUTER_TIER_MODELS.scout,
  },
  mechanic: {
    kind: "codex-last",
    pi: [GO_TIER_MODELS.mechanic], codex: CODEX_TIER_MODELS.mechanic,
    terminal: OPENROUTER_TIER_MODELS.mechanic,
  },
  worker: {
    kind: "codex-last",
    pi: [GO_TIER_MODELS.worker], codex: CODEX_TIER_MODELS.worker,
    terminal: OPENROUTER_TIER_MODELS.worker,
  },
  expert: { kind: "pi-only", pi: [DEVIN_TIER_MODELS.expert], terminal: OPENROUTER_TIER_MODELS.expert },
} as const satisfies Record<BridgeTier, AdmissionPlan>

function piRoute(pin: PiSelection) {
  return { executor: "pi", providerID: pin.providerID, model: pin.id, effort: pin.variant } as const
}
export function routesOf(plan: AdmissionPlan, switches: HarnessSwitches = HARNESS_SWITCHES): readonly Route[] {
  if (!bridgeEnabled(switches)) return []
  const configured: Route[] = plan.kind === "pi-only" ? plan.pi.map(piRoute) : [
    ...plan.pi.map(piRoute),
    { executor: "codex", ...plan.codex },
  ]
  if (plan.terminal) configured.push(piRoute(plan.terminal))
  return configured.filter(route => route.executor === "pi"
    ? bridgePiProviderEnabled(route.providerID, switches)
    : harnessEnabled(route.executor, switches))
}

export const OPENCODE_NATIVE = {
  models: {
    scout: "opencode/hy4-flash-free",
    mechanic: "opencode/hy4-flash-free",
    worker: "opencode-go/deepseek-v4.1-flash",
    expert: "opencode-go/deepseek-v4.1-flash",
  },
  efforts: { scout: "high", mechanic: "high", worker: "high", expert: "max" },
  failover: {
    scout: { agent: "scout-paid", model: "opencode-go/hy4-flash" },
    mechanic: { agent: "mechanic-paid", model: "opencode-go/hy4-flash" },
  },
} as const satisfies {
  models: Record<Tier, string>
  efforts: Record<Tier, Effort>
  failover: Partial<Record<Tier, { readonly agent: string; readonly model: string }>>
}
export const FX_REASONING_EFFORTS = {
  off: { thinking: { type: "disabled" } },
  low: { thinking: { type: "enabled" }, reasoning_effort: "low" },
  medium: { thinking: { type: "enabled" }, reasoning_effort: "medium" },
  high: { thinking: { type: "enabled" }, reasoning_effort: "high" },
  xhigh: { thinking: { type: "enabled" }, reasoning_effort: "xhigh" },
  max: { thinking: { type: "enabled" }, reasoning_effort: "max" },
} as const satisfies Record<Effort, Record<string, unknown>>
export const FX_NATIVE = {
  protocol: "openai-chat-completions",
  baseUrl: "https://opencode.ai/inference/go/openai/v1",
  contextWindow: 1000000,
  maxOutputTokens: 384000,
  supportsToolUse: true,
  supportsVision: true,
  interactiveEffort: "high",
  authCommand: [
    "/bin/sh",
    "-c",
    "token=$(opencode auth export opencode | jaq -er 'first(.[] | select(.active) | .value.access)') || exit 1\n" +
      "[ -n \"$token\" ] || exit 1\n" +
      "session=$(uuidgen 2>/dev/null || cat /proc/sys/kernel/random/uuid 2>/dev/null || od -An -N16 -tx1 /dev/urandom | tr -d ' \\n') || exit 1\n" +
      "[ -n \"$session\" ] || exit 1\n" +
      "printf '%s\\n%s\\n' \"$token\" \"$session\" | jaq -Rsc 'split(\"\\n\") | {token: .[0], headers: {\"x-opencode-session\": .[1]}}'",
  ] as readonly string[],
  reasoningEfforts: FX_REASONING_EFFORTS,
  profileMcpServers: [] as readonly string[],
  profiles: {
    scout: { description: "Read-only inventory and evidence gathering.", tools: FX_TIER_TOOLS.scout },
    mechanic: { description: "Mechanical implementation with specified acceptance.", tools: FX_TIER_TOOLS.mechanic },
    worker: { description: "Scoped coding and debugging with proof.", tools: FX_TIER_TOOLS.worker },
    expert: { description: "Difficult scoped debugging and architectural investigation.", tools: FX_TIER_TOOLS.expert },
  },
  openRouter: {
    projected: false,
    reason: "FX profiles cannot select a provider connection: their model and effort use the session provider, so OpenRouter profiles cannot coexist with the OpenCode Go main provider. All five OpenRouter constraints (zdr, data_collection, require_parameters, allow_fallbacks, max_price) are expressible in a custom connection's request fragment, but that fragment applies only to the configured connection and does not bind a profile to OpenRouter. FX also has no fail-closed ZDR endpoint or key-budget admission preflight.",
  },
} as const satisfies {
  protocol: "openai-chat-completions" | "openai-responses" | "anthropic-messages"
  baseUrl: string
  contextWindow: number
  maxOutputTokens: number
  supportsToolUse: boolean
  supportsVision: boolean
  interactiveEffort: Effort
  authCommand: readonly string[]
  reasoningEfforts: Record<Effort, Record<string, unknown>>
  profileMcpServers: readonly string[]
  profiles: Record<Tier, { readonly description: string; readonly tools: readonly string[] }>
  openRouter: { readonly projected: false; readonly reason: string }
}
export const NATIVE_FALLBACK = {
  tiers: ["scout", "mechanic", "worker"],
  claudeModels: { scout: "haiku", mechanic: "sonnet", worker: "sonnet" },
  codexModels: {
    scout: CODEX_TIER_MODELS.scout.model,
    mechanic: CODEX_TIER_MODELS.mechanic.model,
    worker: CODEX_TIER_MODELS.worker.model,
  },
  codexEfforts: {
    scout: CODEX_TIER_MODELS.scout.effort,
    mechanic: CODEX_TIER_MODELS.mechanic.effort,
    worker: CODEX_TIER_MODELS.worker.effort,
  },
} as const
/** Claude Code native pins: fallback tiers, Opus medium expert and explicit Opus xhigh god. Tiers without an effort use the harness default. */
export const CLAUDE_NATIVE = {
  scout: { model: NATIVE_FALLBACK.claudeModels.scout },
  mechanic: { model: NATIVE_FALLBACK.claudeModels.mechanic },
  worker: { model: NATIVE_FALLBACK.claudeModels.worker },
  expert: { model: "opus", effort: "medium" },
  god: { model: "opus", effort: "xhigh" },
} as const
/** Family prefixes are prohibited, including all effort-suffixed variants. */
export const BANNED_MODELS = [
  "gemini-4-carbon", "gpt-6-astra", "gpt-6.1-astra", "gpt-6.2-astra", "claude-fable", "fable",
] as const
export function isBannedModel(model: string, families: readonly string[] = BANNED_MODELS): boolean {
  const id = model.slice(model.lastIndexOf("/") + 1)
  return families.some(family => id === family || id.startsWith(family + "-"))
}

/** Build-time JSON projection for Python/harness consumers; never read generated data here. */
export function policyForHarnesses(harnesses: HarnessSwitches) {
  return {
    schema_version: 1,
    harnesses,
    tiers: BRIDGE_TIERS,
    rootRoutes: {
      scout: routesOf(ROOT_PLANS.scout, harnesses),
      mechanic: routesOf(ROOT_PLANS.mechanic, harnesses),
      worker: routesOf(ROOT_PLANS.worker, harnesses),
      expert: routesOf(ROOT_PLANS.expert, harnesses),
    },
    nativePi: {
      goModels: GO_TIER_MODELS,
      devinModels: DEVIN_TIER_MODELS,
      devinAgentNames: DEVIN_AGENT_NAMES,
      delegation: DELEGATION,
      devinDelegation: DEVIN_DELEGATION,
      openRouterModels: OPENROUTER_TIER_MODELS,
      openRouterAgentNames: OPENROUTER_AGENT_NAMES,
      openRouterDelegation: OPENROUTER_DELEGATION,
      openRouterRouting: OPENROUTER_ROUTING,
      openRouterThinkingLevelMap: OPENROUTER_THINKING_LEVEL_MAP,
      tools: TIER_TOOLS,
      maxSubagentDepth: MAX_SUBAGENT_DEPTH,
      modelAllowlist: PI_MODEL_ALLOWLIST,
    },
    opencode: OPENCODE_NATIVE,
    fx: FX_NATIVE,
    devinSession: harnesses["devin-free"]
      ? { mode: "free", model: DEVIN_FREE_MODEL, subagentModel: DEVIN_FREE_MODEL } as const
      : { mode: "fusion", model: DEVIN_FUSION_MODEL, subagentModel: null } as const,
    devinNative: DEVIN_NATIVE,
    copilotNative: COPILOT_NATIVE,
    codexNative: CODEX_NATIVE,
    nativeFallback: NATIVE_FALLBACK,
    claudeNative: CLAUDE_NATIVE,
    antigravityDirect: ANTIGRAVITY_DIRECT,
    bannedModels: BANNED_MODELS,
    capabilities: CAPABILITIES,
  } as const
}

export const POLICY = policyForHarnesses(HARNESS_SWITCHES)
