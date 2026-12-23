#!/usr/bin/env -S node --experimental-strip-types
import { realpathSync } from "node:fs"
import { homedir } from "node:os"
import { join } from "node:path"
import { createInterface } from "node:readline"
import { execFile } from "node:child_process"
import { promisify } from "node:util"
import { fileURLToPath } from "node:url"
import { COMMANDS, COMMAND_NAMES, decodeCommand, toolSchema, type Command } from "./commands.ts"
import { isRecord } from "./scope.ts"
import { snapshotSource, sourceChanged, type SourceSnapshot } from "./source-manifest.ts"
import { assertBridgeEnabled, assertBridgeParent, bridgeDelegationEnabled, SwitchSetError } from "./harnesses.ts"
import { FX_TIER_MODELS, FX_WORKER_TARGETS, fxConnection } from "./policy.ts"
import type { FxOptions } from "./fx.ts"

const VERSION = "0.3.0"
const PROTOCOL = "2025-06-18"
const MAX_LINE = 100_000

const tools = COMMAND_NAMES.map(name => ({ name: COMMANDS[name].tool, description: COMMANDS[name].description, inputSchema: toolSchema(name) }))
const execFileAsync = promisify(execFile)
const cliPath = fileURLToPath(new URL("./cli.ts", import.meta.url))
/** What the CLI reported, without the command line that execFile's own message repeats. */
function freshFailure(error: unknown): Error {
  const { stderr, code, signal } = isRecord(error) ? error : {}
  const text = typeof stderr === "string" ? stderr.trim() : ""
  const reported = text.split(/^subagent-bridge: /m)
  const message = (reported.length > 1 && reported.at(-1)) || text.slice(-2000)
  return new Error(message.replace(/^Error: /, "") || `the current subagent-bridge source ended with ${signal ?? code ?? "an unknown status"} and no message`, { cause: error })
}
async function fresh(args: string[], input = "", env?: NodeJS.ProcessEnv): Promise<unknown> {
  const running = execFileAsync(process.execPath, ["--experimental-strip-types", cliPath, ...args], {
    maxBuffer: 2_000_000, ...(env ? { env: { ...process.env, ...env } } : {}),
  })
  running.child.stdin?.on("error", () => { /* the CLI can exit before reading; its status and stderr say why */ })
  running.child.stdin?.end(input)
  const { stdout } = await running.catch((error: unknown) => { throw freshFailure(error) })
  return JSON.parse(stdout)
}

export type Bridge = ReturnType<typeof import("./hybrid.ts").makeHybridBridge>
type Message = { jsonrpc: "2.0"; id?: string | number | null; method?: string; params?: unknown }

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

export type ServeOptions = {
  ownerRepos?: string[]
  ownerId?: string
}

export function serve(load: () => Promise<Bridge> = connect, options?: ServeOptions): void {
  assertBridgeParent()
  const verifySource = load === connect
  const sourceAtStart: SourceSnapshot | undefined = verifySource ? snapshotSource() : undefined
  const manageOwner = load === connect || (options?.ownerRepos !== undefined && options.ownerRepos.length > 0)
  let ownerManagerPromise: Promise<{
    ensureRepo(dir: string): Promise<{ identity(): { owner_id: string; owner_generation: number } }>
    close(): Promise<void>
  }> | undefined
  let cached: Promise<Bridge> | undefined
  let closing = false
  const pending = new Set<Promise<void>>()
  const bridge = () => cached ??= (async () => {
    const loaded = await load()
    if (manageOwner && !closing) {
      ownerManagerPromise ??= import("./owner.ts").then(({ OwnerManager }) =>
        new OwnerManager(loaded, options?.ownerId ? { ownerId: options.ownerId } : undefined),
      )
      await ownerManagerPromise
    }
    return loaded
  })().catch((error: unknown) => {
    cached = undefined
    throw error
  })
  const eagerOwner = bridgeDelegationEnabled() && options?.ownerRepos?.length
    ? (async () => {
      await bridge()
      const manager = ownerManagerPromise ? await ownerManagerPromise : undefined
      if (manager) {
        for (const repo of options.ownerRepos!) {
          await manager.ensureRepo(repo)
        }
      }
    })().catch((error: unknown) => console.error("subagent-bridge:", error))
    : undefined
  const write = (message: unknown) => process.stdout.write(JSON.stringify(message) + "\n")
  const rpcError = (id: string | number | null, code: number, message: string) =>
    write({ jsonrpc: "2.0", id, error: { code, message } })

  async function handle(message: Message): Promise<void> {
    const { id, method } = message
    if (method === "notifications/initialized" || method === "notifications/cancelled") return
    if (id === undefined) return
    if (method === "initialize") {
      write({ jsonrpc: "2.0", id, result: {
        protocolVersion: PROTOCOL, capabilities: { tools: { listChanged: false } },
        serverInfo: { name: "subagent-bridge", version: VERSION },
      } })
      return
    }
    if (method === "ping") { write({ jsonrpc: "2.0", id, result: {} }); return }
    if (method === "tools/list") { write({ jsonrpc: "2.0", id, result: { tools: bridgeDelegationEnabled() ? tools : [] } }); return }
    if (method !== "tools/call") { rpcError(id, -32601, `Method not found: ${method}`); return }
    try {
      const params = isRecord(message.params) ? message.params : {}
      const name = COMMAND_NAMES.find(name => COMMANDS[name].tool === params.name)
      if (!name) {
        rpcError(id, -32602, "Unknown tool")
        return
      }
      const stale = sourceAtStart !== undefined && sourceChanged(sourceAtStart) !== null
      try { assertBridgeEnabled() } catch (error) {
        if (!stale || !(error instanceof SwitchSetError)) throw error
      }
      if (stale) {
        const current = await fresh(["--bridge-schemas"]) as { name: string; inputSchema: unknown }[]
        const before = new Map(tools.map(tool => [tool.name, JSON.stringify(tool.inputSchema)]))
        const after = new Map(current.map(tool => [tool.name, JSON.stringify(tool.inputSchema)]))
        const changed = [...new Set([...before.keys(), ...after.keys()])].filter(key => before.get(key) !== after.get(key))
        if (changed.length) throw new Error("subagent-bridge source changed under this running MCP server (" + changed.join(", ") + "); restart the harness's MCP registration or use the subagent-bridge CLI, then retry.")
        if (eagerOwner) await eagerOwner
        const freshCwd = isRecord(params.arguments) ? params.arguments.cwd : undefined
        let ownerEnv: NodeJS.ProcessEnv | undefined
        if (ownerManagerPromise && typeof freshCwd === "string" && freshCwd.trim()) {
          const manager = await ownerManagerPromise
          const identity = await Promise.resolve().then(() => manager.ensureRepo(freshCwd))
            .then(endpoint => endpoint.identity()).catch(() => null)
          if (identity) ownerEnv = {
            USR_BRIDGE_OWNER_ID: identity.owner_id, USR_BRIDGE_OWNER_GENERATION: String(identity.owner_generation),
          }
        }
        const result = await fresh(["--bridge-dispatch"], JSON.stringify(params), ownerEnv)
        write({ jsonrpc: "2.0", id, result: { content: [{ type: "text", text: JSON.stringify(result) }] } })
        return
      }
      if (eagerOwner) await eagerOwner
      const command = decodeCommand(name, params.arguments)
      const activeBridge = await bridge()
      if (ownerManagerPromise) {
        const manager = await ownerManagerPromise
        if (typeof command.cwd === "string" && command.cwd.trim()) {
          await manager.ensureRepo(command.cwd).catch(() => undefined)
        }
      }
      const result = await dispatch(activeBridge, command)
      write({ jsonrpc: "2.0", id, result: { content: [{ type: "text", text: JSON.stringify(result) }] } })
    } catch (error) {
      // Tool failures are returned to the orchestrator as recoverable tool results, not stdout logs.
      write({ jsonrpc: "2.0", id, result: { content: [{ type: "text", text: String(error) }], isError: true } })
    }
  }

  const lines = createInterface({ input: process.stdin, crlfDelay: Infinity })
  let shutdownStarted = false
  let signalStop = false
  const shutdown = async () => {
    if (shutdownStarted) return
    shutdownStarted = true
    closing = true
    process.off("SIGINT", onSignal)
    process.off("SIGTERM", onSignal)
    if (eagerOwner) await eagerOwner
    await Promise.allSettled([...pending])
    if (ownerManagerPromise) {
      const manager = await ownerManagerPromise.catch(() => undefined)
      await manager?.close()
    }
    if (signalStop) process.exit(0)
  }
  const onSignal = () => {
    signalStop = true
    lines.close()
    void shutdown()
  }
  process.on("SIGINT", onSignal)
  process.on("SIGTERM", onSignal)
  lines.on("close", () => { void shutdown() })
  lines.on("line", (line) => {
    if (Buffer.byteLength(line) > MAX_LINE) { console.error("subagent-bridge: oversized MCP request"); return }
    try {
      const data: unknown = JSON.parse(line)
      if (!isRecord(data) || data.jsonrpc !== "2.0") return
      const task = handle(data as Message)
        .catch((error) => console.error("subagent-bridge:", error))
        .finally(() => pending.delete(task))
      pending.add(task)
    } catch { console.error("subagent-bridge: invalid MCP JSON") }
  })
}

if (process.argv[1] && /(?:^|\/)server\.ts$/.test(process.argv[1]) && !process.env.USR_OPENCODE_WORKER_TEST) {
  try { serve() }
  catch (error) {
    process.stderr.write("subagent-bridge: " + String(error) + "\n")
    process.exitCode = 1
  }
}
