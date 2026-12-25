import { join } from "node:path"
import { stateDir } from "../../src/git.ts"
import { hybridOwnerOps, makeHybridBridge } from "../../src/hybrid.ts"
import { HARNESS_SWITCHES } from "../../src/harnesses.ts"
import { optionalPiAdapter } from "../../src/optional-pi.ts"
import type { FxAdapter, FxSelection } from "../../src/fx.ts"
import { runOwnerEffect, type OwnerEffect, type OwnerReceipt } from "../../src/owner-effect.ts"
import type { ExecutionPlan } from "../../src/session.ts"
import type { Tier } from "../../src/tier-policy.ts"

/** The fork admits only its approved connections; `omlx`, on any loopback port, is the only one a fixture can serve. */
export const FIXTURE_SELECTION: FxSelection = { model: "fixture-model", effort: "high", provider: "omlx", runtimeVersion: "0.0.21" }

export function qualificationBridge(fx: FxAdapter) {
  const resolvePolicy = (tier: Tier): ExecutionPlan => {
    if (tier !== "scout" && tier !== "worker") throw new Error("FX qualification supports only its fixture scout and worker")
    return { kind: "leaf", target: { executor: "fx", selection: FIXTURE_SELECTION } }
  }
  return makeHybridBridge(optionalPiAdapter(), undefined, resolvePolicy, fx, { ...HARNESS_SWITCHES, "fx-worker": true })
}

/** Runs one owner command in this process; a pilot sends each command once, so it needs no endpoint. */
export function ownerCommand(bridge: object, command: Pick<OwnerEffect, "method" | "cwd" | "job_id"> & { command_id: string; text?: string }): Promise<OwnerReceipt> {
  const ops = hybridOwnerOps(bridge)
  if (!ops) throw new Error("Bridge instance is not registered for owner control")
  const { command_id, text = null, ...target } = command
  return runOwnerEffect(ops, { ...target, text, journal: join(stateDir(command.cwd), "pilot-commands.jsonl"), admitted: { command_id } })
}
