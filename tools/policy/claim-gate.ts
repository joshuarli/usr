import { execFileSync } from "node:child_process"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"

export type Gate =
  | { readonly proceed: true; readonly notices: readonly string[] }
  | { readonly proceed: false; readonly message: string }

const LAUNCHER = join(dirname(fileURLToPath(import.meta.url)), "claim.sh")

function refused(message: string): Gate {
  return { proceed: false, message }
}

function firstLine(error: unknown): string {
  const message = error instanceof Error ? error.message : String(error)
  return message.split("\n")[0] ?? message
}

/** Ask the shared XSH claim tool whether write-mode generation may proceed. */
export function gateGenerate(root: string): Gate {
  let raw: string
  try {
    raw = execFileSync("sh", [LAUNCHER, "gate", resolve(root)], {
      encoding: "utf8", timeout: 120_000, stdio: ["ignore", "pipe", "pipe"],
    })
  } catch (error) {
    return refused(`policy claim gate could not start: ${firstLine(error)}`)
  }
  let reply: unknown
  try {
    reply = JSON.parse(raw)
  } catch (error) {
    return refused(`policy claim gate returned invalid output: ${firstLine(error)}`)
  }
  if (typeof reply !== "object" || reply === null || Array.isArray(reply)) {
    return refused("policy claim gate returned invalid output: not an object")
  }
  const value = reply as { proceed?: unknown; notices?: unknown; message?: unknown }
  if (value.proceed === true) {
    if (!Array.isArray(value.notices) || value.notices.some(notice => typeof notice !== "string")) {
      return refused("policy claim gate returned invalid output: notices must be strings")
    }
    return { proceed: true, notices: value.notices }
  }
  if (value.proceed === false && typeof value.message === "string") {
    return refused(value.message)
  }
  return refused("policy claim gate returned invalid output: malformed decision")
}
