import type { HarnessSwitches } from "./harnesses.ts"
import { makeWorkerBridge, type ModelRef, type PiPort } from "./bridge.ts"

export type PiAdapter = (selection: ModelRef) => ReturnType<typeof makeWorkerBridge>

export function piAdapter(wire: PiPort, switches?: HarnessSwitches): PiAdapter {
  return selection => makeWorkerBridge(wire, selection, switches)
}
