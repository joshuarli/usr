import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { join } from "node:path"
import { parseHarnessSwitches } from "../pi-subagent-bridge/src/harnesses.ts"
import { policyForHarnesses } from "../pi-subagent-bridge/src/policy.ts"
import { gateGenerate } from "./claim.ts"
import { renderOutputs, writeOutputs, type Output } from "./generate.ts"
import { html } from "./subagent-visualization.ts"

type ToggleSwitch = "pi-subagent-bridge" | "devin-free"
const CONFIG = "harnesses.json"
const VISUALIZATION = "docs/subagents.html"

function git(root: string, ...args: string[]): string {
  return execFileSync("git", ["--literal-pathspecs", "-C", root, ...args], {
    encoding: "utf8", timeout: 10_000, stdio: ["ignore", "pipe", "pipe"],
  })
}

function projections(root: string, policy: ReturnType<typeof policyForHarnesses>): Output[] {
  return [...renderOutputs(root, policy), {
    path: VISUALIZATION, content: html(policy),
    previous: readFileSync(join(root, VISUALIZATION), "utf8"),
  }]
}

/** Toggle only the authored boolean; preserve existing staged edits in its projections. */
export function toggleSwitch(root: string, id: ToggleSwitch): { enabled: boolean; paths: string[] } {
  const gate = gateGenerate(root)
  if (!gate.proceed) throw new Error(gate.message)
  for (const notice of gate.notices) process.stderr.write(`policy toggle: ${notice}\n`)

  const previous = readFileSync(join(root, CONFIG), "utf8")
  const switches = parseHarnessSwitches(JSON.parse(previous))
  const stale = projections(root, policyForHarnesses(switches)).filter(output => output.content !== output.previous)
  if (stale.length) throw new Error(`Stale policy outputs; run make generate, review and stage the outputs before toggling:\n${stale.map(output => output.path).join("\n")}`)

  const enabled = !switches[id]
  const pattern = new RegExp(`("${id}"\\s*:\\s*)(true|false)\\b`, "g")
  if ([...previous.matchAll(pattern)].length !== 1) throw new Error(`harnesses.json must contain one ${id} boolean`)
  const content = previous.replace(pattern, `$1${enabled}`)
  const outputs: Output[] = [{ path: CONFIG, previous, content },
    ...projections(root, policyForHarnesses({ ...switches, [id]: enabled }))]
  const paths = outputs.filter(output => output.content !== output.previous).map(output => output.path)

  // Existing staged work is already intentional. Refuse only unstaged edits
  // that adding a complete affected file would accidentally stage as well.
  git(root, "ls-files", "--error-unmatch", "--", ...paths)
  const dirty = git(root, "diff", "--name-only", "--", ...paths)
  if (dirty) throw new Error(`Stage or stash unstaged changes to these toggle paths first:\n${dirty.trimEnd()}`)

  writeOutputs(root, outputs)
  git(root, "add", "--", ...paths)
  return { enabled, paths }
}
