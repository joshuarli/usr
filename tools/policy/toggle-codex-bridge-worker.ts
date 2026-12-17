import { dirname, resolve } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"
import { toggleSwitch } from "./toggle.ts"

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..")

export function toggle(root = ROOT): { enabled: boolean; paths: string[] } {
  return toggleSwitch(root, "codex-bridge-worker")
}

export function main(args: readonly string[], root = ROOT): number {
  if (args.length) throw new Error("usage: make toggle-codex-bridge-worker")
  const result = toggle(root)
  process.stdout.write(`codex-bridge-worker ${result.enabled ? "enabled" : "disabled"}; staged ${result.paths.length} files.\n`)
  return 0
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try { process.exitCode = main(process.argv.slice(2)) }
  catch (error) {
    process.stderr.write(`policy toggle: ${error instanceof Error ? error.message : String(error)}\n`)
    process.exitCode = 1
  }
}
