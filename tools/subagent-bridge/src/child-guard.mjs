// Loaded into every Pi child of a bridge worker. pi_child_guard.xsh decides which subagents the child may use; without its answer, none.
import { spawnSync } from "node:child_process"
import { fileURLToPath } from "node:url"
import { registerSubagentCapabilityCeiling } from "pi-subagents/capability-ceiling"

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
