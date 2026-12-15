/** Operational model policy. Pure data: safe to import in runtime, tests and generators. */
import {
  DELEGATION, GO_TIER_MODELS, MAX_SUBAGENT_DEPTH,
  DEVIN_TIER_MODELS, DEVIN_AGENT_NAMES, DEVIN_DELEGATION,
  PI_MODEL_ALLOWLIST, TIER_TOOLS, BRIDGE_TIERS, type Effort, type Tier, type BridgeTier,
} from "./tier-policy.ts"
import { HARNESS_SWITCHES, bridgeEnabled, harnessEnabled, piProviderEnabled, type HarnessSwitches } from "./harnesses.ts"
import { CAPABILITIES } from "./capabilities.ts"

export type { Effort } from "./tier-policy.ts"
export type Executor = "codex" | "command-code" | "pi" | "fx"
export type CliExecutor = Exclude<Executor, "pi">
export type CliPin = { readonly model: string; readonly effort: Effort }
export type PiSelection = { readonly providerID: string; readonly id: string; readonly variant: Effort }
export type PiDestinations = readonly [PiSelection, ...PiSelection[]]
export type Route =
  | (CliPin & { readonly executor: Exclude<CliExecutor, "fx"> })
  | (CliPin & { readonly executor: "pi"; readonly providerID: string })

/** A named Command Code route admitted for per-lane selection. */
export type CommandRoute = CliPin & { readonly id: string }

/**
 * Command Code first, then the Pi ladder, then Codex as the final route.
 * `bridgeCommand` admits the Command Code route through the bridge switch even
 * while the top-level Command Code harness is disabled; `commandRoutes` lists
 * the named Command Code pins an explicit lane may select, with `command` as
 * the default. The plan's `command` pin is always admitted.
 */
export type RootPlan = {
  readonly kind: "codex-last"
  readonly command: CliPin
  readonly commandRoutes?: readonly CommandRoute[]
  readonly bridgeCommand?: true
  readonly pi: PiDestinations
  readonly codex: CliPin
}

/**
 * A pi-only plan admits exactly its ordered Pi destinations and nothing else:
 * no Command Code, Codex or FX route exists, so an unavailable provider blocks
 * admission and an execution-time provider failure never falls back.
 */
export type PiOnlyPlan = {
  readonly kind: "pi-only"
  readonly pi: PiDestinations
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

const codexModels = { small: "gpt-6-luna", coding: "gpt-6.2-sol" } as const
export const CODEX_TIER_MODELS = {
  scout: { model: codexModels.small, effort: "medium" },
  mechanic: { model: codexModels.small, effort: "high" },
  worker: { model: codexModels.coding, effort: "medium" },
} as const satisfies Record<LadderTier, CliPin>

export const CODEX_NATIVE = {
  ...CODEX_TIER_MODELS,
  expert: { model: "gpt-6.3-astra", effort: "medium" },
  god: { model: "gpt-6.3-astra", effort: "high" },
} as const satisfies Record<Tier | "god", CliPin>

/** Native Command Code parent agents; HY4 medium is an explicit comparison lane. */
export const COMMAND_NATIVE = {
  scout: { name: "usr-scout", model: "thinkingmachines/inkling-2-small:free" },
  mechanic: { name: "usr-mechanic", model: "tencent/hy4-flash", effort: "high" },
  worker: { name: "usr-worker", model: "deepseek/deepseek-v4.1-flash", effort: "high" },
  expert: { name: "usr-expert", model: "tencent/hy4", effort: "high" },
  pilot: { name: "usr-worker-hy4", model: "tencent/hy4", effort: "medium" },
} as const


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

export const COMMAND_MODEL = "deepseek/deepseek-v4.1-flash"
export const COMMAND_EMBER_MODEL = "meta/muse-ember"
/** Command Code 1.93.3 advertises Muse Ember with low/medium/high/xhigh/max reasoning efforts; max is the highest admitted. */
export const COMMAND_WORKER_EMBER = { model: COMMAND_EMBER_MODEL, effort: "max" } as const satisfies CliPin
export const COMMAND_TIER_MODELS = {
  scout: { model: COMMAND_EMBER_MODEL, effort: "medium" },
  mechanic: { model: COMMAND_EMBER_MODEL, effort: "xhigh" },
  worker: { model: COMMAND_MODEL, effort: "high" },
} as const satisfies Record<LadderTier, CliPin>

/**
 * Ordered admission plan per admitted bridge tier. The lower tiers climb the
 * codex-last ladder without Devin; expert is pi-only on the pinned Devin SWE-2.1
 * max lane, which DEVIN_BRIDGE_DISABLED keeps blocked.
 */
export const ROOT_PLANS = {
  scout: {
    kind: "codex-last", command: COMMAND_TIER_MODELS.scout,
    commandRoutes: [{ id: "ember", ...COMMAND_TIER_MODELS.scout }],
    pi: [GO_TIER_MODELS.scout], codex: CODEX_TIER_MODELS.scout,
  },
  mechanic: {
    kind: "codex-last", command: COMMAND_TIER_MODELS.mechanic,
    commandRoutes: [{ id: "ember", ...COMMAND_TIER_MODELS.mechanic }],
    pi: [GO_TIER_MODELS.mechanic], codex: CODEX_TIER_MODELS.mechanic,
  },
  worker: {
    kind: "codex-last", command: COMMAND_TIER_MODELS.worker, bridgeCommand: true,
    commandRoutes: [
      { id: "deepseek", ...COMMAND_TIER_MODELS.worker },
      { id: "ember", ...COMMAND_WORKER_EMBER },
    ],
    pi: [GO_TIER_MODELS.worker], codex: CODEX_TIER_MODELS.worker,
  },
  expert: { kind: "pi-only", pi: [DEVIN_TIER_MODELS.expert] },
} as const satisfies Record<BridgeTier, AdmissionPlan>

function piRoute(pin: PiSelection) {
  return { executor: "pi", providerID: pin.providerID, model: pin.id, effort: pin.variant } as const
}
/** Whether this plan's Command Code route is admitted by the current switches. */
export function commandRouteAdmitted(plan: AdmissionPlan | RootPlan, switches: HarnessSwitches = HARNESS_SWITCHES): boolean {
  if (!bridgeEnabled(switches) || plan.kind !== "codex-last") return false
  return plan.bridgeCommand === true || harnessEnabled("command-code", switches)
}
export function routesOf(plan: AdmissionPlan, switches: HarnessSwitches = HARNESS_SWITCHES): readonly Route[] {
  if (!bridgeEnabled(switches)) return []
  const commandEnabled = commandRouteAdmitted(plan, switches)
  const configured: Route[] = plan.kind === "pi-only" ? plan.pi.map(piRoute) : [
    ...(commandEnabled ? [{ executor: "command-code" as const, ...plan.command }] : []),
    ...plan.pi.map(piRoute),
    { executor: "codex", ...plan.codex },
  ]
  return configured.filter(route => route.executor === "pi"
    ? piProviderEnabled(route.providerID, switches)
    : route.executor === "command-code" ? commandEnabled : harnessEnabled(route.executor, switches))
}
export type SelectableRoute = Route & { readonly id: string; readonly default: boolean }
function sameRoute(a: Route, b: Route): boolean {
  return a.executor === b.executor && a.model === b.model && a.effort === b.effort &&
    (a.executor !== "pi" || (b.executor === "pi" && a.providerID === b.providerID))
}
/**
 * Ordered selectable route ids for a tier. The default route is the same first
 * enabled route as routesOf(); Command Code alternatives are ordered with the
 * plan's default pin first, then the other admitted named routes.
 */
export function selectableRoutes(plan: AdmissionPlan, switches: HarnessSwitches = HARNESS_SWITCHES): readonly SelectableRoute[] {
  if (!bridgeEnabled(switches)) return []
  const entries: { id: string; route: Route }[] = []
  if (plan.kind === "pi-only") {
    for (const pin of plan.pi) if (piProviderEnabled(pin.providerID, switches))
      entries.push({ id: "pi", route: piRoute(pin) })
  } else {
    const commandEnabled = commandRouteAdmitted(plan, switches)
    if (commandEnabled) {
      const choices = plan.commandRoutes ?? []
      const defaultChoice = choices.find(choice => choice.model === plan.command.model && choice.effort === plan.command.effort)
      entries.push({ id: defaultChoice?.id ?? "command-code", route: { executor: "command-code", ...plan.command } })
      for (const choice of choices) {
        if (defaultChoice ? choice.id === defaultChoice.id : choice.model === plan.command.model && choice.effort === plan.command.effort) continue
        entries.push({ id: choice.id, route: { executor: "command-code", model: choice.model, effort: choice.effort } })
      }
    }
    const enabledPi = plan.pi.filter(pin => piProviderEnabled(pin.providerID, switches))
    enabledPi.forEach((pin, index) => entries.push({
      id: index === 0 ? "pi" : `pi:${pin.providerID}/${pin.id}`,
      route: piRoute(pin),
    }))
    if (harnessEnabled("codex", switches)) entries.push({ id: "codex", route: { executor: "codex", ...plan.codex } })
  }
  const defaultRoute = routesOf(plan, switches)[0]
  return entries.map(({ id, route }) => ({ ...route, id, default: defaultRoute !== undefined && sameRoute(route, defaultRoute) }))
}

export const OPENCODE_NATIVE = {
  models: {
    scout: "opencode/hy4-flash-free",
    mechanic: "opencode/hy4-flash-free",
    worker: "opencode-go/deepseek-v4.1-flash",
    expert: "opencode-go/deepseek-v4.1-flash",
  },
  efforts: { scout: "high", mechanic: "high", worker: "high", expert: "high" },
} as const satisfies { models: Record<Tier, string>; efforts: Record<Tier, Effort> }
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
/** Claude Code native pins: the fallback tiers' models, plus expert pinned to Opus at xhigh. Tiers without an effort use the harness default. */
export const CLAUDE_NATIVE = {
  scout: { model: NATIVE_FALLBACK.claudeModels.scout },
  mechanic: { model: NATIVE_FALLBACK.claudeModels.mechanic },
  worker: { model: NATIVE_FALLBACK.claudeModels.worker },
  expert: { model: "opus", effort: "xhigh" },
} as const
/** Family prefixes are prohibited, including all effort-suffixed variants. */
export const BANNED_MODELS = [
  "gemini-4-carbon", "gpt-6-astra", "gpt-6.1-astra", "gpt-6.2-astra", "gpt-6.1-terra", "claude-fable", "fable",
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
    selectableRoutes: {
      scout: selectableRoutes(ROOT_PLANS.scout, harnesses),
      mechanic: selectableRoutes(ROOT_PLANS.mechanic, harnesses),
      worker: selectableRoutes(ROOT_PLANS.worker, harnesses),
      expert: selectableRoutes(ROOT_PLANS.expert, harnesses),
    },
    nativePi: {
      goModels: GO_TIER_MODELS,
      devinModels: DEVIN_TIER_MODELS,
      devinAgentNames: DEVIN_AGENT_NAMES,
      delegation: DELEGATION,
      devinDelegation: DEVIN_DELEGATION,
      tools: TIER_TOOLS,
      maxSubagentDepth: MAX_SUBAGENT_DEPTH,
      modelAllowlist: PI_MODEL_ALLOWLIST,
    },
    opencode: OPENCODE_NATIVE,
    commandNative: COMMAND_NATIVE,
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
