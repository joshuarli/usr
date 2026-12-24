/** Operational model policy. Pure data: safe to import in runtime, tests and generators. */
import {
  DELEGATION, GO_TIER_MODELS, MAX_SUBAGENT_DEPTH,
  OPENROUTER_TIER_MODELS, OPENROUTER_AGENT_NAMES, OPENROUTER_DELEGATION, OPENROUTER_ROUTING, OPENROUTER_THINKING_LEVEL_MAP,
  TOKEN_PASS_TIER_MODELS, TOKEN_PASS_AGENT_NAMES, TOKEN_PASS_DELEGATION,
  PI_MODEL_ALLOWLIST, TIER_TOOLS, FX_TIER_TOOLS, BRIDGE_TIERS, type Effort, type Tier, type BridgeTier,
} from "./tier-policy.ts"
import { HARNESS_SWITCHES, bridgeEnabled, bridgePiProviderEnabled, codexBridgeWorkerEnabled, fxWorkerEnabled, type HarnessSwitches } from "./harnesses.ts"
import { CAPABILITIES } from "./capabilities.ts"

export type { Effort } from "./tier-policy.ts"
export type Executor = "codex" | "pi" | "fx"
export type CliExecutor = Exclude<Executor, "pi">
export type CliPin = { readonly model: string; readonly effort: Effort }
export const FX_WORKER_RUNTIME_VERSION = "0.0.21"
/** The shape of any persisted FX version, so a record admitted under an earlier release stays readable. */
export const FX_VERSION = /^\d{1,4}\.\d{1,4}\.\d{1,4}$/
export const FX_GATEWAY_PROVIDER = "gateway"
/** FX worker providers: the OpenCode Go custom connection, or FX's built-in Vercel AI Gateway provider. */
export type FxWorkerPin = CliPin & { readonly provider: "opencode-go" | typeof FX_GATEWAY_PROVIDER; /** The FX release this pin was admitted under; only FX_WORKER_RUNTIME_VERSION can start or resume. */ readonly runtimeVersion: string }
export type PiSelection = { readonly providerID: string; readonly id: string; readonly variant: Effort }
export type PiDestinations = readonly [PiSelection, ...PiSelection[]]
export type Route =
  | (CliPin & { readonly executor: Exclude<CliExecutor, "fx"> })
  | (FxWorkerPin & { readonly executor: "fx" })
  | (CliPin & { readonly executor: "pi"; readonly providerID: string })

export type RootPlan = {
  readonly kind: "codex-last"
  readonly pi: PiDestinations
  readonly codex: CliPin
  readonly fx?: FxWorkerPin
  /** FX on the Vercel Token Pass gateway, after the OpenCode Go FX route. */
  readonly fxGateway?: FxWorkerPin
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
  models: ["gemini-4-neon-high", "gemini-4-neon-medium", "gemini-helium-low", "gemini-helium-medium", "gemini-helium-high", "gemini-helium-xhigh"],
  main: { model: "gemini-4-neon-medium", effort: "medium" },
  interactive: { model: "gemini-helium-high", effort: "high" },
  god: { model: "gemini-4-neon-high", effort: "high" },
  tiers: {
    scout: { name: "usr-scout", model: "gemini-helium-medium", effort: "medium", selector: "flash" },
    mechanic: { name: "usr-mechanic", model: "gemini-helium-low", effort: "low", selector: "flash" },
    worker: { name: "usr-worker", model: "gemini-helium-high", effort: "high", selector: "flash" },
    expert: { name: "usr-expert", model: "gemini-helium-xhigh", effort: "xhigh", selector: "flash" },
  },
  manualCarbon: "gemini-4-carbon-high",
} as const

const codexModels = { small: "gpt-6-luna", coding: "gpt-6.1-terra" } as const
export const CODEX_TIER_MODELS = {
  scout: { model: codexModels.small, effort: "medium" },
  mechanic: { model: codexModels.small, effort: "high" },
  worker: { model: codexModels.coding, effort: "high" },
} as const satisfies Record<LadderTier, CliPin>

export const FX_TIER_MODELS = {
  scout: { provider: "opencode-go", model: GO_TIER_MODELS.scout.id, effort: GO_TIER_MODELS.scout.variant, runtimeVersion: FX_WORKER_RUNTIME_VERSION },
  mechanic: { provider: "opencode-go", model: GO_TIER_MODELS.mechanic.id, effort: GO_TIER_MODELS.mechanic.variant, runtimeVersion: FX_WORKER_RUNTIME_VERSION },
  worker: { provider: "opencode-go", model: GO_TIER_MODELS.worker.id, effort: GO_TIER_MODELS.worker.variant, runtimeVersion: FX_WORKER_RUNTIME_VERSION },
} as const satisfies Record<LadderTier, FxWorkerPin>
/** FX gateway pins spend the Vercel Token Pass subscription, never metered Gateway credits. */
export const FX_GATEWAY_TIER_MODELS = {
  scout: { provider: FX_GATEWAY_PROVIDER, model: TOKEN_PASS_TIER_MODELS.scout.id, effort: FX_TIER_MODELS.scout.effort, runtimeVersion: FX_WORKER_RUNTIME_VERSION },
  mechanic: { provider: FX_GATEWAY_PROVIDER, model: TOKEN_PASS_TIER_MODELS.mechanic.id, effort: FX_TIER_MODELS.mechanic.effort, runtimeVersion: FX_WORKER_RUNTIME_VERSION },
  worker: { provider: FX_GATEWAY_PROVIDER, model: TOKEN_PASS_TIER_MODELS.worker.id, effort: FX_TIER_MODELS.worker.effort, runtimeVersion: FX_WORKER_RUNTIME_VERSION },
} as const satisfies Record<LadderTier, FxWorkerPin>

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
 * codex-last ladder; expert admits OpenCode Go Max, then Token Pass Max, then
 * the ZDR OpenRouter Max route.
 */
export const ROOT_PLANS = {
  scout: {
    kind: "codex-last",
    pi: [GO_TIER_MODELS.scout, TOKEN_PASS_TIER_MODELS.scout], codex: CODEX_TIER_MODELS.scout, fx: FX_TIER_MODELS.scout, fxGateway: FX_GATEWAY_TIER_MODELS.scout,
    terminal: OPENROUTER_TIER_MODELS.scout,
  },
  mechanic: {
    kind: "codex-last",
    pi: [GO_TIER_MODELS.mechanic, TOKEN_PASS_TIER_MODELS.mechanic], codex: CODEX_TIER_MODELS.mechanic, fx: FX_TIER_MODELS.mechanic, fxGateway: FX_GATEWAY_TIER_MODELS.mechanic,
    terminal: OPENROUTER_TIER_MODELS.mechanic,
  },
  worker: {
    kind: "codex-last",
    pi: [GO_TIER_MODELS.worker, TOKEN_PASS_TIER_MODELS.worker], codex: CODEX_TIER_MODELS.worker, fx: FX_TIER_MODELS.worker, fxGateway: FX_GATEWAY_TIER_MODELS.worker,
    terminal: OPENROUTER_TIER_MODELS.worker,
  },
  expert: { kind: "pi-only", pi: [GO_TIER_MODELS.expert, TOKEN_PASS_TIER_MODELS.expert], terminal: OPENROUTER_TIER_MODELS.expert },
} as const satisfies Record<BridgeTier, AdmissionPlan>

function piRoute(pin: PiSelection) {
  return { executor: "pi", providerID: pin.providerID, model: pin.id, effort: pin.variant } as const
}
/** Snapshot the selected runtime order at admission using the existing FX-first plan. */
export function selectedPlan(plan: AdmissionPlan, switches: HarnessSwitches = HARNESS_SWITCHES) {
  if (plan.kind !== "codex-last" || !plan.fx || !fxWorkerEnabled(switches)) return plan
  const pi: PiDestinations = [plan.pi[0], ...plan.pi.slice(1), ...(plan.terminal ? [plan.terminal] : [])]
  return { kind: "fx-fallback" as const, fx: plan.fx, ...(plan.fxGateway ? { fxGateway: plan.fxGateway } : {}), codex: plan.codex, pi }
}

export function routesOf(plan: AdmissionPlan, switches: HarnessSwitches = HARNESS_SWITCHES): readonly Route[] {
  if (!bridgeEnabled(switches)) return []
  const selected = selectedPlan(plan, switches)
  if (selected.kind === "fx-fallback") return ([
    { executor: "fx", ...selected.fx },
    ...(selected.fxGateway ? [{ executor: "fx", ...selected.fxGateway } as Route] : []),
    { executor: "codex", ...selected.codex }, ...selected.pi.map(piRoute),
  ] satisfies Route[]).filter(route => route.executor === "pi" ? bridgePiProviderEnabled(route.providerID, switches)
    : route.executor === "fx" ? fxWorkerEnabled(switches) && (route.provider === FX_GATEWAY_PROVIDER ? switches["vercel-token-pass"] : true)
    : codexBridgeWorkerEnabled(switches))
  const configured: Route[] = plan.kind === "pi-only" ? plan.pi.map(piRoute) : [
    ...plan.pi.map(piRoute),
    { executor: "codex", ...plan.codex },
    ...(plan.fx ? [{ executor: "fx" as const, ...plan.fx }] : []),
  ]
  if (plan.terminal) configured.push(piRoute(plan.terminal))
  return configured.filter(route => route.executor === "pi"
    ? bridgePiProviderEnabled(route.providerID, switches)
    : route.executor === "fx" ? fxWorkerEnabled(switches) : codexBridgeWorkerEnabled(switches))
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
      "session=\"${FX_OPENCODE_SESSION:-}\"\n" +
      "if [ -z \"$session\" ]; then\n" +
      "session_file=\"${FX_HOME:-$HOME/.fx}/.opencode-session\"\n" +
      "session=$(cat \"$session_file\" 2>/dev/null) || session=\"\"\n" +
      "if [ -z \"$session\" ]; then\n" +
      "candidate=$(uuidgen 2>/dev/null || cat /proc/sys/kernel/random/uuid 2>/dev/null || od -An -N16 -tx1 /dev/urandom | tr -d ' \\n') || exit 1\n" +
      "[ -n \"$candidate\" ] || exit 1\n" +
      "tmp=\"$session_file.$$\"\n" +
      "(umask 077; printf '%s\\n' \"$candidate\" > \"$tmp\" && ln \"$tmp\" \"$session_file\") 2>/dev/null\n" +
      "rm -f \"$tmp\"\n" +
      "session=$(cat \"$session_file\" 2>/dev/null) || session=\"\"\n" +
      "[ -n \"$session\" ] || session=\"$candidate\"\n" +
      "fi\n" +
      "fi\n" +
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
export const FX_WORKER_TARGETS = {
  "darwin-arm64": {
    binarySha256: "dd461d7fc59a1bb9c5ce2be2c2da88ded36b106a4bdcb491d6a39305dfb67597",
    shell: "/bin/sh",
  },
  "linux-arm64": {
    binarySha256: "b4498250ac69aca70e6cecc450cb261e789aaaaf7903def1add8c3458dd2706e",
    shell: "/bin/bash",
  },
  "linux-x64": {
    binarySha256: "689b2a5a3158c272019575c345a5735f172e3e1e64352b5a851f5d6abed30845",
    shell: "/bin/bash",
  },
} as const
export type FxWorkerTarget = keyof typeof FX_WORKER_TARGETS

type FxConnectionProfile = {
  readonly protocol: "openai-chat-completions" | "openai-responses" | "anthropic-messages"
  readonly baseUrl: string
  readonly contextWindow: number
  readonly maxOutputTokens: number
  readonly supportsToolUse: boolean
  readonly supportsVision: boolean
  readonly interactiveEffort: Effort
  readonly authCommand: readonly string[]
  readonly reasoningEfforts: Readonly<Record<string, Record<string, unknown>>>
}
export function fxConnection(model: string = FX_TIER_MODELS.worker.model, fx: FxConnectionProfile = FX_NATIVE,
  models: readonly string[] = [model], tiers: readonly { readonly variant: Effort }[] = Object.values(GO_TIER_MODELS)) {
  const efforts = [...new Set([...tiers.map(pin => pin.variant), fx.interactiveEffort])]
  const reasoning_efforts = Object.fromEntries(efforts.map(effort => {
    const fields = fx.reasoningEfforts[effort]
    if (!fields) throw new Error(`Missing FX reasoning effort: ${effort}`)
    return [effort, fields]
  }))
  return {
    protocol: fx.protocol,
    base_url: fx.baseUrl,
    auth: { type: "command", command: [...fx.authCommand] },
    model_metadata: Object.fromEntries([...new Set(models)].map(id => [id, {
      context_window: fx.contextWindow,
      max_output_tokens: fx.maxOutputTokens,
      supports_tool_use: fx.supportsToolUse,
      supports_vision: fx.supportsVision,
      reasoning_efforts,
    }])),
  }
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
/** Claude Code native model aliases and explicit per-invocation efforts. */
export const CLAUDE_NATIVE = {
  scout: { model: NATIVE_FALLBACK.claudeModels.scout, effort: "high" },
  mechanic: { model: NATIVE_FALLBACK.claudeModels.mechanic, effort: "low" },
  worker: { model: NATIVE_FALLBACK.claudeModels.worker, effort: "medium" },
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
      delegation: DELEGATION,
      openRouterModels: OPENROUTER_TIER_MODELS,
      openRouterAgentNames: OPENROUTER_AGENT_NAMES,
      openRouterDelegation: OPENROUTER_DELEGATION,
      openRouterRouting: OPENROUTER_ROUTING,
      openRouterThinkingLevelMap: OPENROUTER_THINKING_LEVEL_MAP,
      tokenPassModels: TOKEN_PASS_TIER_MODELS,
      tokenPassAgentNames: TOKEN_PASS_AGENT_NAMES,
      tokenPassDelegation: TOKEN_PASS_DELEGATION,
      tools: TIER_TOOLS,
      maxSubagentDepth: MAX_SUBAGENT_DEPTH,
      modelAllowlist: PI_MODEL_ALLOWLIST,
    },
    opencode: OPENCODE_NATIVE,
    fx: FX_NATIVE,
    fxWorker: {
      runtimeVersion: FX_WORKER_RUNTIME_VERSION,
      targets: FX_WORKER_TARGETS,
      tiers: FX_TIER_MODELS,
      gatewayTiers: FX_GATEWAY_TIER_MODELS,
    },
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
