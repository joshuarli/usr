/** Builds the production bridge and runs one decoded command on it. */
import { realpathSync } from "node:fs"
import { homedir } from "node:os"
import { join } from "node:path"
import { assertBridgeEnabled, assertBridgeParent } from "./harnesses.ts"
import { FX_TIER_MODELS, FX_WORKER_TARGETS, fxConnection } from "./policy.ts"
import type { FxOptions } from "./fx.ts"
import type { Scope } from "./scope.ts"
import type { BridgeTier } from "./tier-policy.ts"

/** A command whose arguments `commands.xsh` has checked. */
export type Command =
  | { readonly name: "model_check"; readonly cwd: string; readonly tier: BridgeTier }
  | { readonly name: "start"; readonly cwd: string; readonly title: string; readonly tier: BridgeTier; readonly scope: Scope; readonly brief: string }
  | { readonly name: "status"; readonly cwd: string; readonly session_id: string }
  | { readonly name: "resume"; readonly cwd: string; readonly session_id: string; readonly feedback: string; readonly extension?: { extend_attempts: number; extension_reason: string } }
  | { readonly name: "steer"; readonly cwd: string; readonly session_id: string; readonly note: string }
  | { readonly name: "reply"; readonly cwd: string; readonly session_id: string; readonly question_id: string; readonly message: string }
  | { readonly name: "handoff"; readonly cwd: string; readonly session_id: string }
  | { readonly name: "cancel"; readonly cwd: string; readonly session_id: string }
export type Bridge = ReturnType<typeof import("./hybrid.ts").makeHybridBridge>

export function productionFxOptions(env: NodeJS.ProcessEnv = process.env, platform = `${process.platform}-${process.arch}`): FxOptions | null {
  const key = platform === "darwin-arm64" || platform === "linux-arm64" || platform === "linux-x64" ? platform : null
  if (key === null) return null
  const target = FX_WORKER_TARGETS[key]
  const homeDirectory = homedir()
  let home: string
  try { home = realpathSync(homeDirectory) } catch { return null }
  const pathParts = (env.PATH ?? "").split(":").filter(Boolean)
  if (!pathParts.length || !pathParts.every(part => part.startsWith("/"))) return null
  const pathEnv = pathParts.join(":")
  return {
    transport: "acp",
    binary: join(homeDirectory, ".local/bin/fx"),
    binarySha256: target.binarySha256,
    home,
    provider: FX_TIER_MODELS.worker.provider,
    shell: target.shell,
    connection: fxConnection(FX_TIER_MODELS.worker.model),
    pathEnv,
  }
}

export async function connect(options?: { recovery?: boolean }): Promise<Bridge> {
  assertBridgeParent()
  if (!options?.recovery) assertBridgeEnabled()
  const paths = (process.env.PATH ?? "").split(":").filter(Boolean)
  for (const path of [join(homedir(), ".local/bin"), "/opt/homebrew/bin", "/opt/homebrew/opt/rustup/bin"]) {
    if (!paths.includes(path)) paths.push(path)
  }
  process.env.PATH = paths.join(":")
  const fxOptions = productionFxOptions()
  const [{ optionalPiAdapter }, { makeHybridBridge, hybridOwnerOps }, fxModule] = await Promise.all([
    import("./optional-pi.ts"), import("./hybrid.ts"), fxOptions === null ? Promise.resolve(null) : import("./fx.ts"),
  ])
  const fx = fxOptions !== null && fxModule !== null ? fxModule.makeFxAdapter(fxOptions) : undefined
  const bridge = makeHybridBridge(optionalPiAdapter(), undefined, undefined, fx)
  const ownerId = process.env.USR_BRIDGE_OWNER_ID?.trim()
  const generation = Number(process.env.USR_BRIDGE_OWNER_GENERATION)
  if (ownerId && Number.isSafeInteger(generation) && generation > 0) {
    hybridOwnerOps(bridge)?.setOwnerResolver(() => ({ owner_id: ownerId, owner_generation: generation }))
  }
  return bridge
}

export function dispatch(worker: Bridge, command: Command): Promise<unknown> {
  assertBridgeParent()
  if (command.name !== "cancel") assertBridgeEnabled()
  switch (command.name) {
    case "model_check": return worker.modelCheck(command.cwd, command.tier)
    case "start": return worker.start(command.cwd, command.title, command.tier, command.scope, command.brief)
    case "status": return worker.status(command.cwd, command.session_id)
    case "resume": return worker.resume(command.cwd, command.session_id, command.feedback, command.extension)
    case "steer": return worker.steer(command.cwd, command.session_id, command.note)
    case "reply": return worker.answer(command.cwd, command.session_id, command.question_id, command.message)
    case "handoff": return worker.handoff(command.cwd, command.session_id)
    case "cancel": return worker.cancel(command.cwd, command.session_id)
  }
}
