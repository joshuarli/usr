/** Runs one steer, interrupt or resume that the owner endpoint accepted, and journals it just before its effect. */
import { appendFileSync, readFileSync } from "node:fs"
import { join } from "node:path"
import { connect } from "./connect.ts"
import { stateDir } from "./git.ts"
import { OwnerPrecheckError, hybridOwnerOps, type HybridOwnerOps } from "./hybrid.ts"
import { inspectSession } from "./inspect.ts"
import { isRecord } from "./scope.ts"
import { decodeSession } from "./session.ts"

type OwnerMethod = "steer" | "interrupt" | "resume"
export type OwnerReceipt =
  | { readonly receipt: "rejected"; readonly reason: string }
  | { readonly receipt: "accepted" | "pending" | "uncertain"; readonly command_id: string }
/** The input owner_endpoint.xsh writes: the session to act on, and the journal entry that admits the command. */
export type OwnerEffect = {
  readonly method: OwnerMethod
  readonly cwd: string
  readonly job_id: string
  readonly text: string | null
  readonly journal: string
  readonly admitted: { readonly command_id: string } & Readonly<Record<string, unknown>>
}

function refusalReason(error: unknown, method: OwnerMethod): string {
  if (error instanceof OwnerPrecheckError) return error.reason
  const message = error instanceof Error ? error.message : String(error)
  if (message.includes("is not running") || message.includes("not known complete")) {
    return method === "steer" || method === "interrupt" ? "not-running" : "already-running"
  }
  if (message.includes("still running")) return "already-running"
  if (message.includes("Steer limit reached")) return "steer-limit"
  if (message.includes("Turn-limit continuation limit reached")) return "continuation-limit"
  if (message.includes("Task attempt limit reached")) return "attempt-limit"
  if (message.includes("changed HEAD or out-of-scope")) return "scope-violation"
  if (message.includes("transition interrupted")) return "interrupted-transition"
  if (message.includes("session identity is not recorded") || message.includes("No resumable worker session") ||
    message.includes("No native subagent run identity")) {
    return "no-session-identity"
  }
  if (message.includes("not owned by this bridge process")) return "not-owned-process"
  if (message.includes("Worktree already has an active worker")) return "worktree-busy"
  if (message.includes("transition in progress")) return "lock-conflict"
  if (message.includes("not known terminal")) return "already-running"
  return method === "interrupt" ? "failed: " + message.slice(0, 240) : "rejected"
}

function isRunning(state: string): boolean {
  return state === "running" || state === "queued"
}

async function runningState(ops: HybridOwnerOps, effect: OwnerEffect): Promise<string> {
  const directory = stateDir(effect.cwd)
  const session = decodeSession(JSON.parse(readFileSync(join(directory, effect.job_id + ".json"), "utf8")), effect.cwd, effect.job_id)
  return (await inspectSession(session, directory, ops.inspection)).state
}

async function steer(ops: HybridOwnerOps, effect: OwnerEffect, admit: () => void): Promise<"accepted" | "pending" | "uncertain"> {
  const result = await ops.steerForOwner(effect.cwd, effect.job_id, effect.text, admit)
  if (!isRecord(result)) return "accepted"
  if (result.status === "steering" || result.status === "pending") return "pending"
  const outer = isRecord(result.receipt) ? result.receipt : null
  const delivery = outer && isRecord(outer.receipt) ? outer.receipt : outer
  if (delivery?.accepted !== false) return "accepted"
  return delivery.delivery_status === "pending" ? "pending" : "uncertain"
}

export async function runOwnerEffect(ops: HybridOwnerOps, effect: OwnerEffect): Promise<OwnerReceipt> {
  const { command_id } = effect.admitted
  let admitted = false
  const admit = () => {
    appendFileSync(effect.journal, JSON.stringify({ ...effect.admitted, recorded_at: new Date().toISOString() }) + "\n", { mode: 0o600 })
    admitted = true
  }
  try {
    const state = await runningState(ops, effect)
    if (effect.method === "resume") {
      if (isRunning(state)) throw new Error(`Worker session is still running (state ${state}); steer or interrupt before resuming`)
      await ops.resumeForOwner(effect.cwd, effect.job_id, effect.text, admit)
      return { receipt: "accepted", command_id }
    }
    if (!isRunning(state)) throw new OwnerPrecheckError("not-running", `Worker run is not running (state ${state})`)
    if (effect.method === "steer") return { receipt: await steer(ops, effect, admit), command_id }
    if ((await ops.cancelForOwner(effect.cwd, effect.job_id, admit)).interrupted) return { receipt: "accepted", command_id }
    return isRunning(await runningState(ops, effect)) ? { receipt: "uncertain", command_id } : { receipt: "rejected", reason: "not-running" }
  } catch (error) {
    return admitted ? { receipt: "uncertain", command_id } : { receipt: "rejected", reason: refusalReason(error, effect.method) }
  }
}

export async function runProductionOwnerEffect(effect: OwnerEffect): Promise<OwnerReceipt> {
  const ops = hybridOwnerOps(await connect({ recovery: effect.method === "interrupt" }))
  if (!ops) throw new Error("Bridge instance is not registered for owner control")
  return runOwnerEffect(ops, effect)
}
