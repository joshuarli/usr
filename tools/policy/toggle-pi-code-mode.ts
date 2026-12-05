import { dirname, resolve } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"
import { togglePiCodeMode } from "./toggle.ts"

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..")
const USAGE = "usage: make toggle-pi-code-mode (node tools/policy/toggle-pi-code-mode.ts [-h])\n"

export class UsageError extends Error {}

export function toggle(root = ROOT): { enabled: boolean; paths: string[] } {
  return togglePiCodeMode(root)
}

export function main(args: readonly string[], root = ROOT): number {
  if (args.length === 1 && (args[0] === "-h" || args[0] === "--help")) {
    process.stdout.write(`${USAGE}Turn Pi's hybrid Code Mode on or off for new sessions; regenerate and stage the Pi settings.\n`)
    return 0
  }
  if (args.length) throw new UsageError(USAGE.trimEnd())
  const result = toggle(root)
  const state = result.enabled
    ? "on in hybrid mode: new Pi sessions add the codemode tool and keep their direct tools"
    : "off: new Pi sessions start without the codemode tool"
  process.stdout.write(`Pi Code Mode ${state}; staged ${result.paths.length} files.\n`)
  return 0
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try { process.exitCode = main(process.argv.slice(2)) }
  catch (error) {
    process.stderr.write(`policy toggle: ${error instanceof Error ? error.message : String(error)}\n`)
    process.exitCode = error instanceof UsageError ? 2 : 1
  }
}
