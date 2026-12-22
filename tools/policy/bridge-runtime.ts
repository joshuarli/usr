import { readFileSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"
import { fxWorkerEnabled, parseHarnessSwitches } from "../subagent-bridge/src/harnesses.ts"
import { setSwitch } from "./toggle.ts"

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..")
const USAGE = `usage: bridge-runtime.ts fx|pi

  fx  opt new bridge admissions in to the FX route (fx-worker: true)
  pi  return new admissions to the Pi policy (fx-worker: false); admitted FX sessions continue

Both regenerate and stage the policy projections; repeating a selection changes nothing.
`

/** Prefer the FX route for new admissions, without changing native harness or provider switches. */
export function selectRuntime(runtime: "fx" | "pi", root = ROOT): { enabled: boolean; paths: string[] } {
  return setSwitch(root, "fx-worker", runtime === "fx")
}

export function main(args: readonly string[], root = ROOT): number {
  if (args.length === 0 || (args.length === 1 && (args[0] === "-h" || args[0] === "--help"))) {
    process.stdout.write(USAGE)
    return 0
  }
  const runtime = args[0]
  if (args.length !== 1 || (runtime !== "fx" && runtime !== "pi")) {
    process.stderr.write(USAGE)
    return 2
  }
  const result = selectRuntime(runtime, root)
  const switches = parseHarnessSwitches(JSON.parse(readFileSync(join(root, "harnesses.json"), "utf8")))
  const routes = fxWorkerEnabled(switches) ? "active" : result.enabled ? "inactive until fx and opencode-go are enabled" : "inactive"
  process.stdout.write(`fx-worker: ${result.enabled}; FX bridge routes ${routes}; staged ${result.paths.length} files.\n`)
  return 0
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try { process.exitCode = main(process.argv.slice(2)) }
  catch (error) {
    process.stderr.write(`policy toggle: ${error instanceof Error ? error.message : String(error)}\n`)
    process.exitCode = 1
  }
}
