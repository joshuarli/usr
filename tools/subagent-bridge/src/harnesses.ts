/** Checkout-wide switches for harnesses, providers and bridge delegation. No provider probes. */
import { readFileSync } from "node:fs"

export const HARNESS_IDS = [
  "claude", "codex", "pi", "opencode", "opencode-go",
  "devin", "antigravity", "copilot", "fx", "grok", "muse", "deepseek", "openrouter",
] as const
export type HarnessId = (typeof HARNESS_IDS)[number]
export const SWITCH_IDS = [...HARNESS_IDS, "subagent-bridge", "devin-free", "fx-worker", "codex-bridge-worker", "vercel-token-pass"] as const
export type SwitchId = (typeof SWITCH_IDS)[number]
export type HarnessSwitches = Readonly<Record<SwitchId, boolean>>

export const HARNESS_LABELS: Readonly<Record<HarnessId, string>> = {
  claude: "Claude Code", codex: "Codex", pi: "Pi",
  opencode: "OpenCode", "opencode-go": "OpenCode Go", devin: "Devin",
  antigravity: "Antigravity", copilot: "Copilot CLI", fx: "FX", grok: "Grok Build", muse: "Muse", deepseek: "DeepSeek Harness",
  openrouter: "OpenRouter",
}
export const HARNESS_CONFIG = new URL("../../../harnesses.json", import.meta.url)

/** The file and this process's source name different switches, so one of them is stale. */
export class SwitchSetError extends Error {}

export function parseHarnessSwitches(value: unknown): HarnessSwitches {
  if (typeof value !== "object" || value === null || Array.isArray(value))
    throw new Error("harnesses.json must contain an object of boolean switches")
  const entries = Object.entries(value)
  for (const [id, enabled] of entries) {
    if (!SWITCH_IDS.some(known => known === id)) throw new SwitchSetError(`Unknown switch in harnesses.json: ${id}`)
    if (typeof enabled !== "boolean") throw new Error(`harnesses.json: ${id} must be a boolean`)
  }
  for (const id of SWITCH_IDS)
    if (!Object.hasOwn(value, id)) throw new SwitchSetError(`Missing switch in harnesses.json: ${id}`)
  return Object.freeze(Object.fromEntries(entries)) as HarnessSwitches
}

export function readHarnessSwitches(): HarnessSwitches {
  return parseHarnessSwitches(JSON.parse(readFileSync(HARNESS_CONFIG, "utf8")))
}

/** Snapshot for deterministic projections. Operation guards read the current switches instead. */
export const HARNESS_SWITCHES: HarnessSwitches = readHarnessSwitches()

export function harnessEnabled(id: HarnessId, switches: HarnessSwitches = readHarnessSwitches()): boolean {
  return switches[id]
}

export function codexBridgeWorkerEnabled(switches: HarnessSwitches = readHarnessSwitches()): boolean {
  return switches.codex && switches["codex-bridge-worker"]
}

export function assertCodexBridgeWorkerEnabled(switches?: HarnessSwitches): void {
  assertHarnessEnabled("codex", switches)
  if (!codexBridgeWorkerEnabled(switches)) throw new Error("Codex bridge worker is disabled in harnesses.json")
}

/** Continuation permission: the FX runtime may run, so admitted FX sessions may resume and steer. */
export function fxRuntimeEnabled(switches: HarnessSwitches = readHarnessSwitches()): boolean {
  return switches.fx && switches["opencode-go"]
}

/** Admission preference: new bridge work may be routed to FX. */
export function fxWorkerEnabled(switches: HarnessSwitches = readHarnessSwitches()): boolean {
  return fxRuntimeEnabled(switches) && switches["fx-worker"]
}

export const BRIDGE_DISABLED = "subagent-bridge is disabled in harnesses.json; use the current harness's native subagents"
export const BRIDGE_NATIVE_SESSION = "USR_DELEGATION=native disables bridge delegation and provider probes; use native subagents"

/** Read at the point of use so a running server cannot retain stale permission. */
export function bridgeEnabled(switches: HarnessSwitches = readHarnessSwitches()): boolean {
  return switches["subagent-bridge"]
}

function nativeParent(): string | undefined {
  if (process.env.USR_DEVIN_NATIVE === "1" || process.env.DEVIN_SESSION_ID || /^devin_.+_agent$/.test(process.env.AI_AGENT ?? ""))
    return "Devin"
  const marker = process.env.USR_NATIVE_PARENT
  if (!marker) return undefined
  const id = HARNESS_IDS.find(id => id === marker)
  return id ? HARNESS_LABELS[id] : "Native-only"
}

/** A strict native parent has no worker-role, global-switch or recovery exception. */
export function assertBridgeParent(): void {
  const parent = nativeParent()
  if (parent) throw new Error(parent === "Devin"
    ? "Devin sessions cannot use subagent-bridge; use Devin native subagents in both free and Fusion modes"
    : `${parent} sessions cannot use subagent-bridge; use native subagents`)
}

/** Local bookkeeping may remain available when the session selects native delegation. */
export function assertBridgeConfigured(switches?: HarnessSwitches): void {
  assertBridgeParent()
  if (!bridgeEnabled(switches)) throw new Error(BRIDGE_DISABLED)
}

/** Runtime availability only; deterministic policy projections use bridgeEnabled. */
export function bridgeDelegationEnabled(switches: HarnessSwitches = readHarnessSwitches()): boolean {
  return bridgeEnabled(switches) && nativeParent() === undefined && process.env.USR_DELEGATION !== "native"
}

export function assertBridgeEnabled(switches?: HarnessSwitches): void {
  assertBridgeConfigured(switches)
  if (process.env.USR_DELEGATION === "native") throw new Error(BRIDGE_NATIVE_SESSION)
}

/** Owner reads and interruption cannot launch a provider; all other methods require delegation. */
export function assertBridgeOwnerAccess(method: unknown): void {
  assertBridgeParent()
  if (process.env.USR_DELEGATION === "native" &&
      !["hello", "jobs", "status", "command", "interrupt"].some(allowed => allowed === method))
    throw new Error(BRIDGE_NATIVE_SESSION)
}

/** Pi is a harness; its subscription backends can be disabled independently. */
export function piProviderEnabled(providerID: string, switches: HarnessSwitches = readHarnessSwitches()): boolean {
  if (!switches.pi) return false
  if (providerID === "opencode-go") return switches["opencode-go"]
  // Devin belongs exclusively to its native harness.
  if (providerID === "devin") return false
  if (providerID === "openrouter") return switches.openrouter
  if (providerID === "vercel-ai-gateway") return switches["vercel-token-pass"]
  return false
}

export function bridgePiProviderEnabled(providerID: string, switches: HarnessSwitches = readHarnessSwitches()): boolean {
  return piProviderEnabled(providerID, switches)
}

export function assertHarnessEnabled(id: HarnessId, switches?: HarnessSwitches): void {
  if (!harnessEnabled(id, switches)) throw new Error(`${HARNESS_LABELS[id]} is disabled in harnesses.json`)
}

export function assertFxRuntimeEnabled(switches?: HarnessSwitches): void {
  assertHarnessEnabled("fx", switches)
  assertHarnessEnabled("opencode-go", switches)
}

export function assertFxWorkerEnabled(switches?: HarnessSwitches): void {
  assertFxRuntimeEnabled(switches)
  if (!fxWorkerEnabled(switches)) throw new Error("FX worker admission is disabled in harnesses.json")
}
