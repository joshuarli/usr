import { makeHybridBridge } from "../../src/hybrid.ts"
import { HARNESS_SWITCHES } from "../../src/harnesses.ts"
import { optionalPiAdapter } from "../../src/optional-pi.ts"
import type { FxAdapter, FxSelection } from "../../src/fx.ts"
import type { ExecutionPlan } from "../../src/session.ts"
import type { Tier } from "../../src/tier-policy.ts"

/** The fork admits only its approved connections; this loopback one is the only connection a fixture can serve. */
export const FIXTURE_PORT = 8000
export const FIXTURE_SELECTION: FxSelection = { model: "fixture-model", effort: "high", provider: "omlx", runtimeVersion: "0.0.20" }

export function qualificationBridge(fx: FxAdapter) {
  const resolvePolicy = (tier: Tier): ExecutionPlan => {
    if (tier !== "scout" && tier !== "worker") throw new Error("FX qualification supports only its fixture scout and worker")
    return { kind: "leaf", target: { executor: "fx", selection: FIXTURE_SELECTION } }
  }
  return makeHybridBridge(optionalPiAdapter(), undefined, resolvePolicy, fx, { ...HARNESS_SWITCHES, "fx-worker": true })
}
