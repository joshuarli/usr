import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { join } from "node:path"
import { parseHarnessSwitches } from "../pi-subagent-bridge/src/harnesses.ts"
import { policyForHarnesses } from "../pi-subagent-bridge/src/policy.ts"
import { gateGenerate } from "./claim.ts"
import { renderOutputs, TEMPLATE_PATHS, writeOutputs, type Output } from "./generate.ts"
import { html } from "./subagent-visualization.ts"

type ToggleSwitch = "pi-subagent-bridge" | "devin-free"
const CONFIG = "harnesses.json"
const VISUALIZATION = "docs/subagents.html"
const [PI_SETTINGS_TEMPLATE] = TEMPLATE_PATHS
const CODE_MODE = { defaultTools: ["+codemode"], codemode: { mode: "on" } } as const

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
  const { config: previous, switches } = currentSwitches(root)
  const enabled = !switches[id]
  const pattern = new RegExp(`("${id}"\\s*:\\s*)(true|false)\\b`, "g")
  if ([...previous.matchAll(pattern)].length !== 1) throw new Error(`harnesses.json must contain one ${id} boolean`)
  const content = previous.replace(pattern, `$1${enabled}`)
  const outputs: Output[] = [{ path: CONFIG, previous, content },
    ...projections(root, policyForHarnesses({ ...switches, [id]: enabled }))]
  return { enabled, paths: stage(root, outputs) }
}

/** Whether the Pi settings template turns hybrid Code Mode on; any other shape of its keys is the owner's. */
export function piCodeModeEnabled(template: string): boolean {
  const settings = JSON.parse(template) as Record<string, unknown>
  const present = Object.keys(CODE_MODE).filter(key => key in settings)
  if (present.length === 0) return false
  if (present.length === Object.keys(CODE_MODE).length &&
      Object.entries(CODE_MODE).every(([key, value]) => JSON.stringify(settings[key]) === JSON.stringify(value))) return true
  throw new Error(`${PI_SETTINGS_TEMPLATE} sets ${present.join(" and ")} other than ${JSON.stringify(CODE_MODE)}; edit it by hand`)
}

/** Add or remove hybrid Code Mode in the Pi settings template, regenerate its projection, and stage both. */
export function togglePiCodeMode(root: string): { enabled: boolean; paths: string[] } {
  const { switches } = currentSwitches(root)
  const previous = readFileSync(join(root, PI_SETTINGS_TEMPLATE), "utf8")
  const enabled = !piCodeModeEnabled(previous)
  const settings = JSON.parse(previous) as Record<string, unknown>
  if (JSON.stringify(settings, null, 2) + "\n" !== previous) {
    throw new Error(`${PI_SETTINGS_TEMPLATE} is not two-space JSON with a final newline; the toggle would reformat it`)
  }
  if (enabled) Object.assign(settings, structuredClone(CODE_MODE))
  else for (const key of Object.keys(CODE_MODE)) delete settings[key]
  const content = JSON.stringify(settings, null, 2) + "\n"
  const rendered = projections(root, policyForHarnesses(switches), new Map([[PI_SETTINGS_TEMPLATE, content]]))
  const outputs: Output[] = [{ path: PI_SETTINGS_TEMPLATE, previous, content },
    ...rendered.filter(output => output.path !== PI_SETTINGS_TEMPLATE)]
  return { enabled, paths: stage(root, outputs) }
}
