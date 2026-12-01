import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"
import { parseHarnessSwitches } from "../pi-subagent-bridge/src/harnesses.ts"
import { policyForHarnesses } from "../pi-subagent-bridge/src/policy.ts"
import { gateGenerate } from "./claim.ts"
import { renderOutputs, writeOutputs, type Output } from "./generate.ts"
import { html } from "./subagent-visualization.ts"

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..")
const SWITCH = "pi-subagent-bridge"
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
export function toggle(root = ROOT): { enabled: boolean; paths: string[] } {
  const gate = gateGenerate(root)
  if (!gate.proceed) throw new Error(gate.message)
  for (const notice of gate.notices) process.stderr.write(`policy toggle: ${notice}\n`)

  const previous = readFileSync(join(root, CONFIG), "utf8")
  const switches = parseHarnessSwitches(JSON.parse(previous))
  const stale = projections(root, policyForHarnesses(switches)).filter(output => output.content !== output.previous)
  if (stale.length) throw new Error(`Stale policy outputs; run make generate, review and stage the outputs before toggling:\n${stale.map(output => output.path).join("\n")}`)

  const enabled = !switches[SWITCH]
  const matches = [...previous.matchAll(/("pi-subagent-bridge"\s*:\s*)(true|false)\b/g)]
  if (matches.length !== 1) throw new Error("harnesses.json must contain one pi-subagent-bridge boolean")
  const content = previous.replace(/("pi-subagent-bridge"\s*:\s*)(true|false)\b/, `$1${enabled}`)
  const outputs: Output[] = [{ path: CONFIG, previous, content },
    ...projections(root, policyForHarnesses({ ...switches, [SWITCH]: enabled }))]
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

export function main(args: readonly string[], root = ROOT): number {
  if (args.length) throw new Error("usage: make toggle-pi-subagent-bridge")
  const result = toggle(root)
  process.stdout.write(`pi-subagent-bridge ${result.enabled ? "enabled" : "disabled"}; staged ${result.paths.length} files.\n`)
  return 0
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try { process.exitCode = main(process.argv.slice(2)) }
  catch (error) {
    process.stderr.write(`policy toggle: ${error instanceof Error ? error.message : String(error)}\n`)
    process.exitCode = 1
  }
}
