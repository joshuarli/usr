import { execFileSync } from "node:child_process"
import { existsSync } from "node:fs"
import { basename, dirname, join } from "node:path"
import { fileURLToPath } from "node:url"
import { ADMITTING_PARENT_ENV } from "./session.ts"

/** The shell guards every bridge writer runs under, on Pi and on FX. */
export const SHELL_RULE_PATH = fileURLToPath(new URL("../../../dotfiles/base/.pi/agent/extensions/shell-rule.js", import.meta.url))
export const GIT_GUARD_PATH = fileURLToPath(new URL("../../../dotfiles/base/.pi/agent/extensions/git-execution-guard.js", import.meta.url))

/** The user hook file FX workers run: it rewrites each shell command to run under sh emulation. */
export const FX_HOOKS_PATH = fileURLToPath(new URL("../../../dotfiles/base/.fx/hooks.json", import.meta.url))

/** Coordinator authority never enters scoped worker processes. */
export function workerEnvironment(source: NodeJS.ProcessEnv = process.env): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = { ...source, USR_SCOPED_WORKER: "1" }
  delete env[ADMITTING_PARENT_ENV]
  return env
}

/** Contributor models may permit training on code and prompts. A repo marker or
 * explicit deny environment blocks all known contributor-backed Pi/FX lanes.
 * The marker is at the primary repository root, not the worker worktree.
 */
export function contributorAllowed(workerDirectory: string, env: NodeJS.ProcessEnv = process.env): boolean {
  if (env.USR_CONTRIBUTOR_MODE === "deny") return false
  try {
    // Git's common dir points to the primary repository even from linked worktrees.
    const common = execFileSync("git", ["-C", workerDirectory, "rev-parse",
      "--path-format=absolute", "--git-common-dir"], {
      encoding: "utf8", timeout: 2000, stdio: ["ignore", "pipe", "ignore"],
    }).trim()
    if (basename(common) !== ".git") return false
    return !existsSync(join(dirname(common), ".agents/no-contributor"))
  } catch {
    // Unknown repository provenance cannot authorize uploading private code.
    return false
  }
}

export function contributorModel(provider: string, model: string): boolean {
  return model.toLowerCase().includes("contributor")
}
