#!/usr/bin/env -S node --experimental-strip-types
import { execFile } from "node:child_process"
import { readFileSync } from "node:fs"
import { enableCompileCache } from "node:module"
import { fileURLToPath } from "node:url"
import { promisify } from "node:util"
import { assertBridgeEnabled, assertBridgeParent, bridgeDelegationEnabled, parseHarnessSwitches, readHarnessSwitches, SWITCH_IDS } from "./harnesses.ts"

const FOOTER = `Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md`

const ENVIRONMENT = `Environment (unset by default):
  USR_NATIVE_PARENT  Any nonempty value forbids every bridge command. Managed
    native-only harness shims set this marker and preserve an inherited value.
  USR_DEVIN_NATIVE=1, nonempty DEVIN_SESSION_ID, or AI_AGENT=devin_<session>_agent
    with a nonempty session name impose the same complete ban.
  USR_DELEGATION=native  Disable bridge workers and provider probes, including
    status because it may advance fallback. MCP advertises no tools. Use native
    subagents; inspect, watch and cancel remain available for bridge recovery.
    With the global harnesses.json bridge switch enabled, scope and campaign
    bookkeeping and owner hello/jobs/status/command/interrupt remain available.
  Native parent restrictions take precedence over recovery and worker roles.`

type Help = { usage: string; description: string; details: string[]; example: string }
const help: Record<string, Help> = {
  policy: { usage: "policy", description: "Print the approved routing policy as JSON.", details: [], example: "policy" },
  mcp: { usage: "mcp [--repo DIR]...", description: "Serve the MCP bridge.", details: ["--repo DIR  Register an owner for DIR; may be repeated."], example: "mcp --repo /work/project" },
  "scope-check": { usage: "scope-check CWD SCOPE_JSON_FILE [BRANCH]", description: "Check a lane the bridge did not admit, such as a native expert subagent, against a scope: changed and out-of-scope paths since base_revision and whether HEAD stayed on the lane. Exits 1 when the lane is out of scope.", details: ["CWD  Lane worktree root (required).", "SCOPE_JSON_FILE  Scope JSON with base_revision and writable_paths (required).", "BRANCH  Lane branch HEAD must stay on (default: the current branch).", "--register TITLE  Record a native lane; scope-check --lane ID checks it from its repository."], example: "scope-check /work/project/.work/wt/lane scope.json lane/name" },
  "claude-agent-guard": { usage: "claude-agent-guard", description: "Claude Code PreToolUse hook for the Agent tool: read the event on stdin and deny a native sonnet lane while a bridge route is available. A check still running after 10 seconds denies too. A failed check exits 1, which Claude Code does not treat as a denial.", details: [], example: "claude-agent-guard < event.json" },
  inspect: { usage: "inspect PATH SESSION_ID", description: "Print a session snapshot as JSON.", details: ["PATH  Repository, primary checkout, or the session's own worktree path (required).", "SESSION_ID  Worker session ID (required)."], example: "inspect /work/project usrw_12345678-1234-1234-1234-123456789abc" },
  watch: { usage: "watch [--state] ROOT SESSION_ID [IDLE_MINUTES]", description: "Watch a session until it finishes or needs attention.", details: ["--state  Print state only; cannot be combined with IDLE_MINUTES.", "ROOT  Repository, primary checkout, or the session's own worktree path (required).", "SESSION_ID  Worker session ID (required).", "IDLE_MINUTES  Idle threshold in minutes (default: 45).", "Exit codes: 0 finished, 2 stalled, 3 exited without a terminal result, 4 uninspectable, 5 pending question (prints the question ID, reason, and reply command)."], example: "watch /work/project usrw_12345678-1234-1234-1234-123456789abc 45" },
  "campaign wait": { usage: "campaign wait [--timeout DURATION] [ROOT...]", description: "Wait for unacknowledged sessions needing attention.", details: ["--timeout DURATION  Timeout in seconds, or with s, m, or h suffix (default: no timeout).", "ROOT  Repository roots, repeated; defaults to WORKER_CAMPAIGN_ROOTS (colon-separated).", "--  End options."], example: "campaign wait --timeout 5m /work/project" },
  "campaign ack": { usage: "campaign ack ID...", description: "Acknowledge sessions in campaign state.", details: ["ID  Session ID (required, repeated).", "XDG_STATE_HOME  State directory; defaults to HOME/.local/state."], example: "campaign ack usrw_12345678-1234-1234-1234-123456789abc" },
  "campaign list": { usage: "campaign list [--json] [ROOT...]", description: "List campaign sessions.", details: ["--json  Print JSON snapshots.", "ROOT  Repository roots, repeated; defaults to WORKER_CAMPAIGN_ROOTS (colon-separated)."], example: "campaign list --json /work/project" },
}
const ownerCommon = ["--repo DIR  Repository path (required).", "--owner ID  Owner ID (required).", "--timeout MS  Positive timeout in milliseconds (default: 10000)."]
const ownerTarget = ["--job ID, --job-id ID  Job ID (required).", "--run ID, --run-id ID  Run ID (required).", "--generation N, --owner-generation N  Owner generation, positive integer (required)."]
const ownerCommand = "--command ID, --command-id ID  Command ID (required)."
for (const [name, description, extra, suffix] of [
  ["hello", "Read owner capabilities.", [], ""],
  ["jobs", "List owner jobs.", [], ""],
  ["status", "Read a job's status.", ownerTarget, " --job usrw_12345678-1234-1234-1234-123456789abc --run run_123456789abcdef0123456789abcdef0 --generation 1"],
  ["steer", "Steer a running job.", [...ownerTarget, ownerCommand, "--note TEXT or --note-file PATH  Steering note (one required)."], " --job usrw_12345678-1234-1234-1234-123456789abc --run run_123456789abcdef0123456789abcdef0 --generation 1 --command cmd1 --note 'Focus on tests'"],
  ["interrupt", "Interrupt a running job.", [...ownerTarget, ownerCommand], " --job usrw_12345678-1234-1234-1234-123456789abc --run run_123456789abcdef0123456789abcdef0 --generation 1 --command cmd1"],
  ["resume", "Resume a job with feedback.", [...ownerTarget, ownerCommand, "--feedback TEXT or --feedback-file PATH  Feedback (one required)."], " --job usrw_12345678-1234-1234-1234-123456789abc --run run_123456789abcdef0123456789abcdef0 --generation 1 --command cmd1 --feedback 'Fix the test'"],
  ["command", "Read a command receipt.", [ownerCommand], " --command cmd1"],
] as [string, string, string[], string][]) {
  help["owner " + name] = { usage: "owner " + name + " --repo DIR --owner ID [options]", description,
    details: [...ownerCommon, ...extra], example: "owner " + name + " --repo /work/project --owner 12345678-1234-1234-1234-123456789abc" + suffix }
}
const fieldHelp: Record<string, string> = {
  CWD: "For start: existing clean, separate worktree root; for session commands: repository primary checkout or the session's own worktree (required).", TITLE: "Short task title (required).",
  TIER: "Routing tier: scout, mechanic, worker or expert. Expert admits its pinned Pi Max routes in order and never substitutes another model (required).", SCOPE_JSON_FILE: "Path to scope JSON file (required).",
  BRIEF_FILE: "Path to task brief text file (required).", SESSION_ID: "Worker session ID (required).",
  FEEDBACK_FILE: "Path to feedback text file (required).", NOTE_FILE: "Path to steering note text file (required).",
  QUESTION_ID: "Pending question ID from worker_status.pending_questions (required).", REPLY_FILE: "Path to the explicit reply text file (required).",
}
const commandExamples: Record<string, string> = {
  "model-check": "model-check /work/project scout", start: "start /work/project task worker scope.json brief.txt",
  status: "status /work/project usrw_12345678-1234-1234-1234-123456789abc", resume: "resume /work/project usrw_12345678-1234-1234-1234-123456789abc feedback.txt",
  steer: "steer /work/project usrw_12345678-1234-1234-1234-123456789abc note.txt",
  reply: "reply /work/project usrw_12345678-1234-1234-1234-123456789abc 12345678-1234-1234-1234-123456789abc reply.txt",
  handoff: "handoff /work/project usrw_12345678-1234-1234-1234-123456789abc",
  cancel: "cancel /work/project usrw_12345678-1234-1234-1234-123456789abc",
}
async function printHelp(selected?: string): Promise<void> {
  const { COMMAND_NAMES, COMMANDS, usage } = await import("./commands.ts")
  const entries: Record<string, Help> = { ...help }
  for (const name of COMMAND_NAMES) {
    const command = COMMANDS[name], plain = usage(name).replace("usage: subagent-bridge ", "")
    const line = command.cli + "|" + command.tool + plain.slice(command.cli.length)
    entries[command.cli] = { usage: line, description: command.description,
      details: command.fields.map(field => ({ cwd: "CWD", title: "TITLE", tier: "TIER", scope: "SCOPE_JSON_FILE", brief: "BRIEF_FILE", session_id: "SESSION_ID", feedback: "FEEDBACK_FILE", note: "NOTE_FILE", question_id: "QUESTION_ID", message: "REPLY_FILE" })[field]).map(label => label + "  " + fieldHelp[label]).concat(name === "resume" ? ["--extend-attempts N --reason TEXT  Add one or two reviewed attempts, with a reason."] : []), example: commandExamples[command.cli] }
  }
  const keys = selected ? Object.keys(entries).filter(key => key === selected || key.startsWith(selected + " ")) : Object.keys(entries)
  const blocks = keys.map(key => {
    const item = entries[key]
    return `usage: subagent-bridge ${item.usage}\n${item.description}\n${item.details.length ? item.details.map(detail => "  " + detail).join("\n") : "  Options: none."}`
  })
  const examples = keys.map(key => "  subagent-bridge " + entries[key].example).join("\n")
  const heading = selected ? "Options:\n  -h, --help  Show this help.\n\n" : "usage: subagent-bridge COMMAND [ARGS...]\n\nDelegate and coordinate scoped worker sessions.\n\nOptions:\n  -h, --help  Show this reference.\n  --version   Print the name and version.\n\n"
  process.stdout.write(heading + blocks.join("\n\n") + (selected ? "" : "\n\n" + ENVIRONMENT) + "\n\nExamples:\n" + examples + "\n\n" +
    (selected ? "See subagent-bridge -h for the complete reference.\n" : FOOTER + "\n"))
}

async function main(args: string[]): Promise<void> {
  assertBridgeParent()
  enableCompileCache(fileURLToPath(new URL("../.cache", import.meta.url)))
  const [op, ...rest] = args
  if (!op) {
    process.stderr.write("usage: subagent-bridge COMMAND [ARGS...]\n")
    process.exitCode = 2
    return
  }
  if (op === "--bridge-schemas") {
    const { COMMAND_NAMES, COMMANDS, toolSchema } = await import("./commands.ts")
    process.stdout.write(JSON.stringify(bridgeDelegationEnabled() ? COMMAND_NAMES.map(name => ({ name: COMMANDS[name].tool, description: COMMANDS[name].description, inputSchema: toolSchema(name) })) : []) + "\n")
    return
  }
  if (op === "--bridge-read") {
    const { isRecord, jsonText } = await import("./scope.ts")
    const { jsonrpc, id, method, params } = JSON.parse(readFileSync(0, "utf8"))
    const given = params?.arguments
    process.stdout.write(jsonText({ jsonrpc, id: JSON.stringify(method === "notifications/cancelled" ? params?.requestId : id), method: String(method), params: {
      name: String(params?.name),
      arguments: isRecord(given) && "cwd" in given ? { cwd: typeof given.cwd === "string" ? given.cwd : null } : {},
    } }) + "\n")
    return
  }
  if (op === "--bridge-dispatch") {
    assertBridgeEnabled()
    const { COMMAND_NAMES, COMMANDS, decodeCommand } = await import("./commands.ts")
    // MCP servers started from earlier source pass only the parameters, and the oldest pass them as an argument.
    const message = JSON.parse(rest[0] ?? readFileSync(0, "utf8"))
    const request = message.jsonrpc === undefined ? message : message.params ?? {}
    const name = COMMAND_NAMES.find(candidate => COMMANDS[candidate].tool === request.name)
    if (!name) throw new Error("Unknown tool")
    const command = decodeCommand(name, request.arguments)
    const { connect, dispatch } = await import("./connect.ts")
    const { jsonText } = await import("./scope.ts")
    process.stdout.write(jsonText(await dispatch(await connect(), command)) + "\n")
    return
  }
  if (op === "--bridge-owner") {
    const { runProductionOwnerEffect } = await import("./owner-effect.ts")
    const { jsonText } = await import("./scope.ts")
    process.stdout.write(jsonText(await runProductionOwnerEffect(JSON.parse(readFileSync(0, "utf8")))) + "\n")
    return
  }
  if (args.length === 1 && (op === "--help" || op === "-h")) return printHelp()
  if (op && rest.length && (rest.at(-1) === "-h" || rest.at(-1) === "--help")) {
    let selected = [op, ...rest.slice(0, -1)].join(" ")
    if (!(selected in help) && !Object.hasOwn(commandExamples, selected)) {
      const { COMMAND_NAMES, COMMANDS } = await import("./commands.ts")
      const aliased = COMMAND_NAMES.find(candidate => COMMANDS[candidate].tool === selected)
      if (aliased) selected = COMMANDS[aliased].cli
    }
    if (selected in help || selected === "campaign" || selected === "owner" || Object.hasOwn(commandExamples, selected)) {
      return printHelp(selected)
    }
  }
  if (op === "policy") {
    if (rest.length) throw new Error("usage: subagent-bridge policy")
    const policy = JSON.parse(readFileSync(new URL("../../policy/policy.generated.json", import.meta.url), "utf8"))
    const projected = parseHarnessSwitches(policy.harnesses), current = readHarnessSwitches()
    if (SWITCH_IDS.some(id => projected[id] !== current[id]))
      throw new Error("policy.generated.json does not match harnesses.json; run make generate")
    process.stdout.write(JSON.stringify(policy) + "\n")
    return
  }
  if (op === "claude-agent-guard") {
    if (rest.length) throw new Error("usage: subagent-bridge claude-agent-guard")
    const { nativeSonnetDenial } = await import("./native-guard.ts")
    // A model check blocks this thread while it runs git and other programs, so the guard's deadline can only fire beside it.
    const reason = await nativeSonnetDenial(JSON.parse(readFileSync(0, "utf8")), async (cwd, tier, signal) =>
      JSON.parse((await promisify(execFile)(process.execPath, [...process.execArgv, fileURLToPath(import.meta.url), "model-check", cwd, tier],
        { signal, killSignal: "SIGKILL" })).stdout))
    if (reason) process.stdout.write(JSON.stringify({ hookSpecificOutput: {
      hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: reason } }) + "\n")
    return
  }
  // Explicit native sessions can still cancel existing work.
  if (!["cancel", "worker_cancel"].includes(op)) assertBridgeEnabled()
  const { COMMAND_NAMES, COMMANDS, cliArguments, decodeCommand } = await import("./commands.ts")
  const name = COMMAND_NAMES.find(candidate => COMMANDS[candidate].cli === op || COMMANDS[candidate].tool === op)
  if (!name) throw new Error("usage: subagent-bridge {policy|mcp|model-check|start|status|resume|cancel|steer|reply|handoff|scope-check|claude-agent-guard|inspect|watch|campaign|owner}")
  const command = decodeCommand(name, cliArguments(name, rest, path => readFileSync(path, "utf8")))
  const { connect, dispatch } = await import("./connect.ts")
  const result = await dispatch(await connect({ recovery: command.name === "cancel" }), command)
  process.stdout.write(JSON.stringify(result) + "\n")
}

void main(process.argv.slice(2)).catch((error) => {
  process.stderr.write("subagent-bridge: " + String(error) + "\n")
  process.exitCode = 1
})
