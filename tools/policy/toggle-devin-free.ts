import { dirname, resolve } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"
import { toggleSwitch } from "./toggle.ts"

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..")

export function toggle(root = ROOT): { enabled: boolean; paths: string[] } {
  return toggleSwitch(root, "devin-free")
}

export function main(args: readonly string[], root = ROOT): number {
  if (args.length) throw new Error("usage: make toggle-devin-free")
  const result = toggle(root)
  const mode = result.enabled ? "free mode (SWE-2.1 Max only)" : "native Fusion"
  process.stdout.write(`Devin ${mode}; staged ${result.paths.length} files. pi-subagent-bridge stays banned for Devin.\n`)
  return 0
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try { process.exitCode = main(process.argv.slice(2)) }
  catch (error) {
    process.stderr.write(`policy toggle: ${error instanceof Error ? error.message : String(error)}\n`)
    process.exitCode = 1
  }
}
