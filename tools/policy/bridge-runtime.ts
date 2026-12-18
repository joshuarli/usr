import { dirname, resolve } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"
import { setSwitch } from "./toggle.ts"

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..")

/** Select the existing opt-in FX route, without changing native harness or provider switches. */
export function selectRuntime(runtime: "fx" | "pi", root = ROOT): { enabled: boolean; paths: string[] } {
  return setSwitch(root, "fx-worker", runtime === "fx")
}

export function main(args: readonly string[], root = ROOT): number {
  const runtime = args[0]
  if (args.length !== 1 || (runtime !== "fx" && runtime !== "pi"))
    throw new Error("usage: bridge-runtime.ts fx|pi")
  const result = selectRuntime(runtime, root)
  process.stdout.write(`FX bridge routes ${result.enabled ? "opted in" : "disabled"}; staged ${result.paths.length} files.\n`)
  return 0
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try { process.exitCode = main(process.argv.slice(2)) }
  catch (error) {
    process.stderr.write(`policy toggle: ${error instanceof Error ? error.message : String(error)}\n`)
    process.exitCode = 1
  }
}
