/** Explicit all-enabled configuration for lifecycle fixtures; production always reads harnesses.json. */
import { SWITCH_IDS, parseHarnessSwitches } from "../src/harnesses.ts"
import { makeHybridBridge as makeRuntimeBridge } from "../src/hybrid.ts"
import { startCodex as startRuntimeCodex } from "../src/codex.ts"
import { makeWorkerBridge as makeRuntimeWorker } from "../src/bridge.ts"
import { piAdapter as makeRuntimeAdapter } from "../src/pi-adapter.ts"
import type { LaunchRequest } from "../src/launch.ts"
import { tmpdir } from "node:os"
export type { Scope } from "../src/hybrid.ts"
export { hybridOwnerOps } from "../src/hybrid.ts"

export const ALL_HARNESSES = parseHarnessSwitches(Object.fromEntries(SWITCH_IDS.map(id => [id, id !== "vercel-token-pass"])))
/** OpenCode Go off: removes the Pi Go lane and FX (which requires the Go switch), leaving Codex then the terminal OpenRouter route. */
export const GO_OFF = parseHarnessSwitches({ ...ALL_HARNESSES, "opencode-go": false })
/** FX worker off with Go on: Pi Go, then Codex, then the terminal OpenRouter route. */
export const FX_OFF = parseHarnessSwitches({ ...ALL_HARNESSES, "fx-worker": false })
export const NO_HARNESSES = parseHarnessSwitches({ ...Object.fromEntries(SWITCH_IDS.map(id => [id, false])), "subagent-bridge": true })
process.env.OPENROUTER_API_KEY ??= "sk-or-v1-fixture-only-not-a-real-key"
export function scratchTmpdir(): string {
  return tmpdir().length <= 30 ? tmpdir() : "/tmp"
}
export function makeHybridBridge(...args: Parameters<typeof makeRuntimeBridge>) {
  return makeRuntimeBridge(args[0], args[1], args[2], args[3], args[4] ?? ALL_HARNESSES, args[5])
}
export function startCodex(request: LaunchRequest) {
  return startRuntimeCodex(request, ALL_HARNESSES)
}
export function makeWorkerBridge(...args: Parameters<typeof makeRuntimeWorker>) {
  return makeRuntimeWorker(args[0], args[1], args[2] ?? ALL_HARNESSES)
}
export function piAdapter(...args: Parameters<typeof makeRuntimeAdapter>) {
  return makeRuntimeAdapter(args[0], args[1] ?? ALL_HARNESSES)
}
