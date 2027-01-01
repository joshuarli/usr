// Loaded into every Pi child of a bridge worker. pi_child_guard.xsh decides which subagents the child may use; without its answer, none.
import { spawnSync } from "node:child_process"
import { fileURLToPath } from "node:url"
import { registerSubagentCapabilityCeiling } from "pi-subagents/capability-ceiling"

// pi-subagents runs a worker in a detached Node process. sdk-worker.mjs preloads this module there, so that a direct API worker can reach the
// model only through the socket of the process that holds the key. Pi's bundle installs its own fetch when it loads, so an assignment must not win.
if (process.env.USR_BRIDGE_PI_SOCKET) {
  const { Agent, fetch: send } = await import("undici")
  const dispatcher = new Agent({ connect: { socketPath: process.env.USR_BRIDGE_PI_SOCKET }, headersTimeout: 0, bodyTimeout: 0 })
  delete process.env.USR_BRIDGE_PI_SOCKET
  delete process.env.NODE_OPTIONS
  const relayed = async (input, init) => {
    const request = new Request(input, init)
    if (request.url !== "https://api.openai.com/v1/responses" || request.method !== "POST")
      throw new Error("A direct API worker may only call the OpenAI Responses endpoint")
    return send("http://localhost/v1/responses", {
      method: "POST", headers: [...request.headers], body: await request.text(), dispatcher, redirect: "error", signal: request.signal,
    })
  }
  Object.defineProperty(globalThis, "fetch", { get: () => relayed, set() {}, configurable: false })
}

const launcher = fileURLToPath(new URL("../../../dotfiles/base/.local/bin/subagent-bridge", import.meta.url))

function ask(question) {
  const ran = spawnSync("/bin/sh", [launcher, "pi-child-guard"], { input: JSON.stringify(question), encoding: "utf8", timeout: 30_000 })
  try {
    if (ran.status === 0) return JSON.parse(ran.stdout)
  } catch {}
  return { reason: "The bridge's subagent guard gave no answer: " + (ran.error?.message ?? ran.stderr) }
}

export default function childGuard(pi) {
  let ceiling
  pi.on("session_start", (_event, context) => {
    ceiling?.dispose()
    ceiling = registerSubagentCapabilityCeiling({
      sessionId: context.sessionManager.getSessionId(), source: "usr-bridge", ceiling: { allowedAgents: ask({ event: "session" }).allowedAgents ?? [] },
    })
  })
  pi.on("session_shutdown", () => { ceiling?.dispose() })
  pi.on("tool_call", ({ toolName, input }) => {
    if (toolName !== "subagent" && toolName !== "subagent_launch") return undefined
    const { reason = "The bridge's subagent guard gave no verdict" } = ask({ event: "call", tool: toolName, input })
    return reason === null ? undefined : { block: true, reason }
  })
}
