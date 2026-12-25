/** The bridge's reading of the model policy: route order at admission, and what each executor needs from a pin. */
import { BANNED_MODELS, FX_GATEWAY_TIER_MODELS, FX_NATIVE, FX_TIER_MODELS, FX_WORKER_TARGETS, GO_TIER_MODELS } from "./policy-data.generated.ts"
import { HARNESS_SWITCHES, bridgeEnabled, bridgePiProviderEnabled, codexBridgeWorkerEnabled, fxWorkerEnabled, type HarnessSwitches } from "./harnesses.ts"
import type { Effort } from "./tier-policy.ts"

export {
  BANNED_MODELS, CODEX_TIER_MODELS, FX_GATEWAY_TIER_MODELS, FX_NATIVE, FX_TIER_MODELS, FX_WORKER_RUNTIME_VERSION, FX_WORKER_TARGETS,
  NATIVE_FALLBACK, ROOT_PLANS,
} from "./policy-data.generated.ts"
export type { Effort } from "./tier-policy.ts"
export type Executor = "codex" | "pi" | "fx"
export type CliExecutor = Exclude<Executor, "pi">
export type CliPin = { readonly model: string; readonly effort: Effort }
/** The shape of any persisted FX version, so a record admitted under an earlier release stays readable. */
export const FX_VERSION = /^\d{1,4}\.\d{1,4}\.\d{1,4}$/
export const FX_GATEWAY_PROVIDER = FX_GATEWAY_TIER_MODELS.scout.provider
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

/** Family prefixes are prohibited, including all effort-suffixed variants. */
export function isBannedModel(model: string, families: readonly string[] = BANNED_MODELS): boolean {
  const id = model.slice(model.lastIndexOf("/") + 1)
  return families.some(family => id === family || id.startsWith(family + "-"))
}
