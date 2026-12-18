import { readFileSync, realpathSync } from "node:fs"
import { dirname, join, relative, resolve, sep } from "node:path"
import { git } from "./git.ts"
import { isSessionId } from "./session.ts"
import { isRecord, requiredText } from "./scope.ts"

export type SessionLocation = {
  readonly stateDirectory: string
  readonly worktree: string
  readonly raw: unknown
  readonly worktreeExists: boolean
}

type RepositoryInfo = { top: string; commonDir: string; gitDir: string }

function repositoryInfo(directory: string): RepositoryInfo {
  const top = realpathSync(git(directory, "rev-parse", "--show-toplevel"))
  const commonDir = realpathSync(git(directory, "rev-parse", "--path-format=absolute", "--git-common-dir"))
  const gitDir = realpathSync(git(directory, "rev-parse", "--path-format=absolute", "--git-dir"))
  return { top, commonDir, gitDir }
}

export function resolveSessionLocation(cwd: unknown, id: unknown, options?: { mutating?: boolean }): SessionLocation {
  const mutating = options?.mutating === true
  const input = resolve(requiredText(cwd, "cwd", 4096))
  let inputPath: string, info: RepositoryInfo
  try {
    inputPath = realpathSync(input)
    info = repositoryInfo(inputPath)
  } catch { throw new Error("not a Git worktree: " + input) }
  const sessionId = requiredText(id, "session_id", 64)
  if (!isSessionId(sessionId)) throw new Error("Invalid worker ID")
  const stateDirectory = join(dirname(info.commonDir), ".work", "worker-bridge")
  const recordPath = join(stateDirectory, sessionId + ".json")
  let raw: unknown
  try {
    raw = JSON.parse(readFileSync(recordPath, "utf8"))
  } catch (error) {
    const missing = error instanceof Error && "code" in error && error.code === "ENOENT"
    if (missing) throw new Error("no session record at " + recordPath + "; the given path belongs to a different repository or the session ID is unknown")
    throw new Error("unreadable session record at " + recordPath + ": " + (error instanceof Error ? error.message : String(error)))
  }
  if (!isRecord(raw) || typeof raw.cwd !== "string") throw new Error("Invalid persisted worker session")
  let worktree = raw.cwd, worktreeExists = false, sessionInfo: RepositoryInfo | null = null
  try {
    const resolved = realpathSync(raw.cwd)
    const captured = repositoryInfo(resolved)
    worktree = resolved
    sessionInfo = captured
    worktreeExists = true
  } catch {}
  if (sessionInfo) {
    if (sessionInfo.commonDir !== info.commonDir)
      throw new Error("Session " + sessionId + " belongs to a different repository: " + raw.cwd)
    if (mutating) {
      if (sessionInfo.commonDir === sessionInfo.gitDir)
        throw new Error("Refusing the primary worktree: recorded worker cwd must be a linked worktree under <repo>/.work/wt/<name>")
      const worktreesRoot = resolve(dirname(sessionInfo.commonDir), ".work", "wt")
      const name = relative(worktreesRoot, sessionInfo.top)
      if (!name || name === "." || name === ".." || name.startsWith(`..${sep}`) || name.includes(sep))
        throw new Error("Worker worktrees must be immediate children of <repo>/.work/wt/")
      if (worktree !== sessionInfo.top)
        throw new Error("Persisted worker session cwd must be the worktree root, not a subdirectory")
      const ownWorktree = info.top === sessionInfo.top
      const primaryCheckout = info.commonDir === info.gitDir
      if (!ownWorktree && !primaryCheckout)
        throw new Error("Given worktree " + info.top + " is not the session's worktree " + sessionInfo.top)
    }
  } else if (mutating) {
    throw new Error("Persisted worker session worktree is unavailable: " + raw.cwd)
  }
  return { stateDirectory, worktree, raw, worktreeExists }
}
