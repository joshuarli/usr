import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { join } from "node:path"
import { parseHarnessSwitches } from "../pi-subagent-bridge/src/harnesses.ts"
import { policyForHarnesses } from "../pi-subagent-bridge/src/policy.ts"
import { gateGenerate } from "./claim.ts"
import { renderOutputs, writeOutputs, type Output } from "./generate.ts"
import { html } from "./subagent-visualization.ts"

type ToggleSwitch = "pi-subagent-bridge" | "devin-free" | "codex-bridge-worker" | "fx-worker"
const CONFIG = "harnesses.json"
const VISUALIZATION = "docs/subagents.html"

function git(root: string, ...args: string[]): string {
  return execFileSync("git", ["--literal-pathspecs", "-C", root, ...args], {
    encoding: "utf8", timeout: 10_000, stdio: ["ignore", "pipe", "pipe"],
  })
}

function projections(root: string, policy: ReturnType<typeof policyForHarnesses>, sources?: ReadonlyMap<string, string>): Output[] {
  return [...renderOutputs(root, policy, sources), {
    path: VISUALIZATION, content: html(policy),
    previous: readFileSync(join(root, VISUALIZATION), "utf8"),
  }]
}

/** Refuse under a conflicting policy claim or stale projections; return the current harness switches. */
function currentSwitches(root: string): { config: string; switches: ReturnType<typeof parseHarnessSwitches> } {
  const gate = gateGenerate(root)
  if (!gate.proceed) throw new Error(gate.message)
  for (const notice of gate.notices) process.stderr.write(`policy toggle: ${notice}\n`)
  const config = readFileSync(join(root, CONFIG), "utf8")
  const switches = parseHarnessSwitches(JSON.parse(config))
  const stale = projections(root, policyForHarnesses(switches)).filter(output => output.content !== output.previous)
  if (stale.length) throw new Error(`Stale policy outputs; run make generate, review and stage the outputs before toggling:\n${stale.map(output => output.path).join("\n")}`)
  return { config, switches }
}

/** Write and stage the changed outputs; preserve existing staged edits in them. */
function stage(root: string, outputs: readonly Output[]): string[] {
  const paths = outputs.filter(output => output.content !== output.previous).map(output => output.path)
  // Existing staged work is already intentional. Refuse only unstaged edits
  // that adding a complete affected file would accidentally stage as well.
  git(root, "ls-files", "--error-unmatch", "--", ...paths)
  const dirty = git(root, "diff", "--name-only", "--", ...paths)
  if (dirty) throw new Error(`Stage or stash unstaged changes to these toggle paths first:\n${dirty.trimEnd()}`)
  writeOutputs(root, outputs)
  git(root, "add", "--", ...paths)
  return paths
}

/** Toggle only the authored boolean; preserve existing staged edits in its projections. */
export function toggleSwitch(root: string, id: ToggleSwitch): { enabled: boolean; paths: string[] } {
  return setSwitch(root, id)
}

/** Set an explicit value, or toggle when omitted. No writes or staging on an idempotent selection. */
export function setSwitch(root: string, id: ToggleSwitch, value?: boolean): { enabled: boolean; paths: string[] } {
  const { config: previous, switches } = currentSwitches(root)
  const enabled = value ?? !switches[id]
  if (enabled === switches[id]) return { enabled, paths: [] }
  const pattern = new RegExp(`("${id}"\\s*:\\s*)(true|false)\\b`, "g")
  if ([...previous.matchAll(pattern)].length !== 1) throw new Error(`harnesses.json must contain one ${id} boolean`)
  const content = previous.replace(pattern, `$1${enabled}`)
  const outputs: Output[] = [{ path: CONFIG, previous, content },
    ...projections(root, policyForHarnesses({ ...switches, [id]: enabled }))]
  return { enabled, paths: stage(root, outputs) }
}

export function togglePiCodeMode(root: string): { enabled: boolean; paths: string[] } {
  currentSwitches(root)
  const path = "tools/pi/codemode-policy.json"
  const previous = readFileSync(join(root, path), "utf8")
  const settings = JSON.parse(previous) as { enabled?: unknown }
  const pattern = /("enabled"\s*:\s*)(true|false)\b/g
  if (typeof settings?.enabled !== "boolean" || [...previous.matchAll(pattern)].length !== 1)
    throw new Error(`${path} must contain one enabled boolean`)
  const enabled = !settings.enabled
  const content = previous.replace(pattern, `$1${enabled}`)
  return { enabled, paths: stage(root, [{ path, previous, content }]) }
}
