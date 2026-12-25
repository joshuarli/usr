import type { PiAdapter } from "../src/pi-adapter.ts"
import { piAdapter, scratchTmpdir } from "./harness-fixtures.ts"
import { execFileSync, spawn, type ChildProcess } from "node:child_process"
import { once } from "node:events"
import { appendFileSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from "node:fs"
import { rm } from "node:fs/promises"
import { tmpdir } from "node:os"
import { join } from "node:path"
import type { PiPort } from "../src/bridge.ts"
import { codexResult } from "../src/codex.ts"
import { inspectSession, observeExecution, toSnapshot, type InspectionDeps, type Observation, type Snapshot } from "../src/inspect.ts"
import { isRecord } from "../src/scope.ts"
import { STEER_LIMIT, TURN_LIMIT_CONTINUATIONS, decodeSession, encodeSession, type Session } from "../src/session.ts"
import { usageRecord } from "../src/usage-record.ts"
import type { PiSelection } from "../src/policy.ts"

export const PI_MODEL: PiSelection = { providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "high" }
export const PI_ID = "ses_0123456789abcdef0123456789abcdef"

export function git(cwd: string, ...args: string[]): string {
  return execFileSync("git", ["-C", cwd, ...args], { encoding: "utf8" }).trim()
}

export type Repo = { root: string; cwd: string; directory: string; base: string }

export class Scratch {
  readonly path = realpathSync(mkdtempSync(join(scratchTmpdir(), "usr-inspect-")))
  private children: ChildProcess[] = []
  private repos = 0

  repo(name = "repo-" + ++this.repos): Repo {
    const root = join(this.path, name)
    mkdirSync(root)
    git(root, "init", "-q")
    git(root, "config", "user.email", "test@example.com")
    git(root, "config", "user.name", "Test")
    writeFileSync(join(root, "README"), "original\n")
    git(root, "add", "README")
    git(root, "commit", "-qm", "init")
    appendFileSync(join(root, ".git", "info", "exclude"), "\n/.work/\n")
    mkdirSync(join(root, ".work", "wt"), { recursive: true })
    const cwd = join(root, ".work", "wt", "a")
    git(root, "worktree", "add", "-qb", "lane-" + name, cwd)
    const directory = join(root, ".work", "worker-bridge")
    mkdirSync(directory, { recursive: true })
    return { root, cwd, directory, base: git(cwd, "rev-parse", "HEAD") }
  }

  alive(): number {
    const child = spawn("sleep", ["600"], { stdio: "ignore" })
    this.children.push(child)
    return child.pid!
  }

  spawn(command: string, args: string[]): ChildProcess {
    const child = spawn(command, args, { cwd: this.path, stdio: "ignore" })
    this.children.push(child)
    return child
  }

  async gone(): Promise<number> {
    const child = spawn("sh", ["-c", "exit 0"], { stdio: "ignore" })
    await once(child, "exit")
    return child.pid!
  }

  async stop(pid: number): Promise<void> {
    const child = this.children.find((candidate) => candidate.pid === pid)!
    child.kill()
    await once(child, "exit")
  }

  async close(): Promise<void> {
    await Promise.all(this.children.map(async child => {
      if (child.exitCode !== null || child.signalCode !== null) return
      child.kill("SIGKILL")
      await once(child, "exit")
    }))
    await rm(this.path, { recursive: true, force: true, maxRetries: 50, retryDelay: 100 })
  }
}

export function sessionId(n: number): string {
  return "usrw_01234567-89ab-cdef-0123-4567890000" + String(n).padStart(2, "0")
}

export function runFor(repo: Repo, name: string, pid: number, extra: Record<string, unknown> = {}) {
  return {
    pid, output: join(repo.directory, name + ".ndjson"), errors: join(repo.directory, name + ".stderr"),
    started_at: "2026-11-09T00:00:00.000Z", ...extra,
  }
}

export const CODEX_PIN = { model: "gpt-6.1-terra", effort: "high" } as const

const SESSION_FIELDS = ["cwd", "title", "task", "tier", "scope", "attempts", "lane_branch", "admitting_parent",
  "continuations", "steers", "cancel_requested", "fallback_reason", "fallback_detail", "fallback_blocked",
  "attempt_extensions", "pending_steer", "last_steer", "owner"] as const

export function writeSession(repo: Repo, n: number, fields: Record<string, unknown> = {}): string {
  const id = sessionId(n)
  const run = fields.command_run ?? runFor(repo, "lane-" + n, 1)
  const session: Session = {
    id, cwd: repo.cwd, title: "Lane " + n, task: "Do the task", tier: "worker",
    scope: { base_revision: repo.base, writable_paths: ["README"], acceptance_proof: "Run the check", attempt_limit: 2, stop_on: "Scope change" },
    plan: { kind: "codex-last", pi: [PI_MODEL], codex: CODEX_PIN },
    execution: { kind: "process", executor: "codex", selection: CODEX_PIN, run: run as never },
    attempts: 1,
  }
  if (fields.plan !== undefined) session.plan = fields.plan as Session["plan"]
  if (fields.execution !== undefined) session.execution = fields.execution as Session["execution"]
  for (const key of SESSION_FIELDS) if (fields[key] !== undefined) (session as unknown as Record<string, unknown>)[key] = fields[key]
  const encoded: Record<string, unknown> = { ...encodeSession(session) }
  if (fields.schema_version !== undefined) encoded.schema_version = fields.schema_version
  writeFileSync(join(repo.directory, id + ".json"), JSON.stringify(encoded))
  return id
}

export function migrate(repo: Repo, id: string): string {
  const path = join(repo.directory, id + ".json")
  const session = decodeSession(JSON.parse(readFileSync(path, "utf8")), repo.cwd, id)
  writeFileSync(path, JSON.stringify(encodeSession(session)))
  return id
}

export function writeLog(path: string, lines: Array<string | Record<string, unknown> | Array<string | Record<string, unknown>>>): void {
  const flat = lines.flatMap((line) => Array.isArray(line) ? line : [line])
  writeFileSync(path, flat.map((line) => (typeof line === "string" ? line : JSON.stringify(line)) + "\n").join(""))
}

export function codexLane(repo: Repo, n: number, pid: number, lines: Array<string | Record<string, unknown> | Array<string | Record<string, unknown>>>,
  fields: Record<string, unknown> = {}): string {
  const run = runFor(repo, "lane-" + n, pid)
  writeLog(run.output, lines)
  return writeSession(repo, n, { command_run: run, ...fields })
}

export const toolQueued = (description: string) =>
  ({ type: "event", event: { type: "tool_queued", toolName: "shell_command", input: { description } } })
export const codexResultLines = (subtype: string, extra: Record<string, unknown> = {}) => [
  { type: "thread.started", thread_id: (extra.sessionId as string | undefined) ?? "codex-session-1" },
  ...(extra.finalText === undefined ? [] : [{ type: "item.completed", item: { type: "agent_message", text: extra.finalText as string } }]),
  subtype === "success"
    ? { type: "turn.completed", usage: extra.usage }
    : { type: "turn.failed", error: subtype === "max_turns" ? "turn limit reached" : extra.error, usage: extra.usage },
]

export function writePiChild(repo: Repo, pid: number, result?: Record<string, unknown>): { output: string; errors: string } {
  const output = join(repo.directory, "pi.result.json"), errors = join(repo.directory, "pi.stderr")
  const child = {
    id: PI_ID, title: "usr-worker: Pi lane", cwd: repo.cwd, model: PI_MODEL,
    metadata: { usr_worker_v1: { directory: repo.cwd, model: PI_MODEL } }, readOnly: false,
    run: { pid, output, errors },
  }
  writeFileSync(join(repo.directory, PI_ID + ".pi.json"), JSON.stringify(child))
  writeFileSync(errors, "pi host log\n")
  if (result) writeFileSync(output, JSON.stringify(result))
  else rmSync(output, { force: true })
  return { output, errors }
}

export function piSession(repo: Repo, n: number, fields: Record<string, unknown> = {}): string {
  return writeSession(repo, n, {
    execution: { kind: "pi", selection: PI_MODEL, session_id: PI_ID }, ...fields,
  })
}

export const piSuccess = (text = "SDK proof\nACCEPTANCE: met") =>
  ({ state: "succeeded", text, error: null, usage: null, sessionFile: "/tmp/pi-session.jsonl", runId: "run-1" })

export function unusedApi(): PiPort {
  return new Proxy({}, { get() { throw new Error("the Pi API is not used here") } }) as PiPort
}

export function realDeps(api: PiAdapter = piAdapter(unusedApi())): InspectionDeps {
  return { api, codex: { status: codexResult } }
}

function describe(error: unknown): string {
  return error instanceof Error ? error.message : String(error)
}

function unreadableSnapshot(id: string, raw: unknown, reason: string): Snapshot {
  const record = isRecord(raw) ? raw : {}
  const text = (value: unknown) => typeof value === "string" && value ? value : "unknown"
  return {
    observed_at: new Date().toISOString(), id, admitting_parent: "unknown", title: text(record.title), tier: "unknown", worktree: text(record.cwd),
    base_revision: "unknown", head: "unknown", backend: text(record.backend), model: "unknown", effort: "unknown",
    execution_state: "unknown", attention: "unknown", last_assistant_text: "unknown", error: reason, usage: "unknown", pid: "unknown",
    last_activity: "unknown", last_event: "unknown", tool: null, pending_questions: [], changed_paths: "unknown", out_of_scope_paths: "unknown",
    head_unchanged: "unknown", head_on_lane: "unknown", commits_since_base: "unknown", acceptance_claim: "unknown", stopped_on: "unknown", stop_condition_valid: "unknown", incomplete_reason: null, continuations: "unknown",
    continuation_limit: TURN_LIMIT_CONTINUATIONS, attempt_extensions: "unknown", steers: "unknown", steer_limit: STEER_LIMIT, pending_steer: null, last_steer: null,
    fallback_reason: "unknown", fallback_notice: "unknown", fallback_detail: "unknown", reason,
    owner_id: null, owner_generation: null, owner_active: "unknown",
  }
}

/** The server's readers applied to one stored session, for comparison with the XSH commands. */
export async function inspectStored(directory: string, id: string, deps: InspectionDeps): Promise<Snapshot> {
  const path = join(directory, id + ".json")
  let raw: unknown
  try {
    raw = JSON.parse(readFileSync(path, "utf8"))
  } catch (error) {
    const missing = error instanceof Error && "code" in error && error.code === "ENOENT"
    return unreadableSnapshot(id, undefined, missing ? "no session record at " + path : "unreadable session record at " + path + ": " + describe(error))
  }
  let session: Session
  try {
    if (!isRecord(raw) || typeof raw.cwd !== "string") throw new Error("Invalid persisted worker session")
    session = decodeSession(raw, raw.cwd, id)
  } catch (error) {
    return unreadableSnapshot(id, raw, describe(error))
  }
  let observation: Observation
  try {
    observation = await observeExecution(session, directory, deps)
  } catch (error) {
    observation = { state: "unknown", final_text: null, error: describe(error), usage: usageRecord(null, null, new Date().toISOString()), pid: null,
      last_activity_ms: statSync(path).mtimeMs, last_event: "", tool: null, pending_questions: [], session_id: null }
  }
  return toSnapshot(await inspectSession(session, directory, deps, { observation }))
}

export function collect() {
  const chunks: string[] = []
  return { write: (text: string) => { chunks.push(text) }, text: () => chunks.join("") }
}

export type TreeEntry = { path: string; kind: "file" | "directory"; mtimeMs: number; content?: string }
export function treeOf(directory: string, prefix = ""): TreeEntry[] {
  const entries: TreeEntry[] = []
  for (const name of readdirSync(directory).sort()) {
    const path = join(directory, name), info = statSync(path)
    if (info.isDirectory()) {
      entries.push({ path: prefix + name, kind: "directory", mtimeMs: info.mtimeMs })
      entries.push(...treeOf(path, prefix + name + "/"))
    } else {
      entries.push({ path: prefix + name, kind: "file", mtimeMs: info.mtimeMs, content: readFileSync(path, "utf8") })
    }
  }
  return entries
}
