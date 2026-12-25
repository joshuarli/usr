#!/usr/bin/env -S node --experimental-strip-types
import { execFile, spawnSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { enableCompileCache } from "node:module"
import { fileURLToPath } from "node:url"
import { promisify } from "node:util"
import type { Command } from "./connect.ts"
import { assertBridgeParent, parseHarnessSwitches, readHarnessSwitches, SWITCH_IDS } from "./harnesses.ts"

/** Deeper than any tool argument and within what XSH's JSON reader takes. */
const DEPTH_LIMIT = 100
/** The value with every part that XSH's JSON reader refuses replaced: null for a number or a depth, U+FFFD for half a character. */
function readable(value: unknown, depth = 0): unknown {
  if (typeof value === "string") return value.toWellFormed()
  if (typeof value === "number") return Number.isInteger(value) && !Number.isSafeInteger(value) || !Number.isFinite(value) ? null : value
  if (typeof value !== "object" || value === null) return value
  if (depth === DEPTH_LIMIT) return null
  return Array.isArray(value) ? value.map(item => readable(item, depth + 1))
    : Object.fromEntries(Object.entries(value).map(([key, item]) => [key.toWellFormed(), readable(item, depth + 1)]))
}

async function main(args: string[]): Promise<void> {
  assertBridgeParent()
  enableCompileCache(fileURLToPath(new URL("../.cache", import.meta.url)))
  const [op, ...rest] = args
  // MCP servers started before the command line moved to XSH call the worker tools here.
  if (op === "--bridge-schemas" || op === "--bridge-dispatch") {
    const launcher = fileURLToPath(new URL("../../../dotfiles/base/.local/bin/subagent-bridge", import.meta.url))
    const ran = spawnSync(launcher, [op], { input: op === "--bridge-dispatch" ? rest[0] ?? readFileSync(0) : "", stdio: ["pipe", "inherit", "inherit"] })
    if (ran.error) throw ran.error
    process.exitCode = ran.status ?? 1
    return
  }
  if (op === "--bridge-read") {
    const { jsonrpc, id, method, params } = JSON.parse(readFileSync(0, "utf8"))
    process.stdout.write(JSON.stringify(readable({ jsonrpc, id: JSON.stringify(method === "notifications/cancelled" ? params?.requestId : id), method, params })) + "\n")
    return
  }
  if (op === "--bridge-run") {
    const command: Command = JSON.parse(readFileSync(0, "utf8"))
    const { connect, dispatch } = await import("./connect.ts")
    const { jsonText } = await import("./scope.ts")
    process.stdout.write(jsonText(await dispatch(await connect({ recovery: command.name === "cancel" }), command)) + "\n")
    return
  }
  if (op === "--bridge-owner") {
    const { runProductionOwnerEffect } = await import("./owner-effect.ts")
    const { jsonText } = await import("./scope.ts")
    process.stdout.write(jsonText(await runProductionOwnerEffect(JSON.parse(readFileSync(0, "utf8")))) + "\n")
    return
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
{
      const check = promisify(execFile)(process.execPath, [...process.execArgv, fileURLToPath(import.meta.url), "--bridge-run"], { signal, killSignal: "SIGKILL" })
      check.child.stdin!.end(JSON.stringify({ name: "model_check", cwd, tier } satisfies Command))
      return JSON.parse((await check).stdout)
    })
    if (reason) process.stdout.write(JSON.stringify({ hookSpecificOutput: {
      hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: reason } }) + "\n")
    return
  }
  throw new Error("Unknown operation: " + op)
}

void main(process.argv.slice(2)).catch((error) => {
  process.stderr.write("subagent-bridge: " + String(error) + "\n")
  process.exitCode = 1
})
