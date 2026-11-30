import { existsSync, mkdirSync, readFileSync, readdirSync, renameSync, rmSync, writeFileSync, type Dirent } from "node:fs"
import { randomUUID } from "node:crypto"
import { join, resolve } from "node:path"
import { isRecord } from "./scope.ts"

export type PendingQuestion = {
  id: string
  reason: string
  body: string
  created_at: string | null
  expires_at: string | null
}

type ChannelQuestion = PendingQuestion & { readonly channel: string }
type RequestRecord = {
  id: string
  reason: string
  message: string
  createdAt: number | null
  expiresAt: number | null
  channel: string
}

const ASK_REASONS = new Set(["need_decision", "interview_request", "progress_update"])
const SAFE_SEGMENT = /^[A-Za-z0-9._-]+$/
const MESSAGE_LIMIT = 64 * 1024
const REQUEST = "subagent.supervisor.request"
const REPLY = "subagent.supervisor.reply"

function sanitize(value: string): string {
  return value.trim().replace(/[^A-Za-z0-9._-]+/g, "-").replace(/^-+|-+$/g, "") || "unknown"
}

/** Mirrors pi-subagents' resolved temp scope so a bridge process reads the same channel tree. */
export function supervisorTempRoot(env: Readonly<Record<string, string | undefined>> = process.env): string {
  const configured = env.PI_SUBAGENTS_TEMP_ROOT?.trim()
  if (configured) return resolve(configured)
  const uid = process.getuid?.()
  if (typeof uid === "number") return join(env.TMPDIR?.trim() || "/tmp", "pi-subagents-uid-" + uid)
  for (const key of ["USERNAME", "USER", "LOGNAME"]) {
    const value = env[key]
    if (value) return join(env.TMPDIR?.trim() || "/tmp", "pi-subagents-user-" + sanitize(value))
  }
  if (env.HOME) return join(env.TMPDIR?.trim() || "/tmp", "pi-subagents-home-" + sanitize(env.HOME))
  return join(env.TMPDIR?.trim() || "/tmp", "pi-subagents-shared")
}

function channelsRoot(root: string): string {
  return join(root, "supervisor-channels")
}

function requestFile(channel: string, id: string): string {
  return join(channel, "requests", id + ".json")
}

function replyFile(channel: string, id: string): string {
  return join(channel, "replies", id + ".json")
}

function readRequest(channel: string, id: string, now: number): RequestRecord | null {
  if (!SAFE_SEGMENT.test(id) || existsSync(replyFile(channel, id))) return null
  let value: unknown
  try { value = JSON.parse(readFileSync(requestFile(channel, id), "utf8")) } catch { return null }
  if (!isRecord(value) || value.type !== REQUEST || value.id !== id || !ASK_REASONS.has(String(value.reason))) return null
  if (value.expectsReply === false) return null
  if (typeof value.message !== "string") return null
  const createdAt = typeof value.createdAt === "number" && Number.isFinite(value.createdAt) ? value.createdAt : null
  const expiresAt = typeof value.expiresAt === "number" && Number.isFinite(value.expiresAt) ? value.expiresAt : null
  if (expiresAt !== null && expiresAt <= now) return null
  return { id, reason: String(value.reason), message: value.message, createdAt, expiresAt, channel }
}

function questionsInChannel(channel: string, now: number): RequestRecord[] {
  let names: string[]
  try { names = readdirSync(join(channel, "requests")) } catch { return [] }
  const found: RequestRecord[] = []
  for (const name of names) {
    if (!name.endsWith(".json")) continue
    const request = readRequest(channel, name.slice(0, -5), now)
    if (request) found.push(request)
  }
  return found
}

export function questionsForRun(runId: string, root = supervisorTempRoot(), now = Date.now()): ChannelQuestion[] {
  if (!SAFE_SEGMENT.test(runId)) return []
  const prefix = sanitize(runId) + "-"
  let entries: Dirent[]
  try { entries = readdirSync(channelsRoot(root), { withFileTypes: true }) } catch { return [] }
  const found: ChannelQuestion[] = []
  for (const entry of entries) {
    if (!entry.isDirectory() || !entry.name.startsWith(prefix)) continue
    for (const request of questionsInChannel(join(channelsRoot(root), entry.name), now)) {
      found.push({
        id: request.id, reason: request.reason, body: request.message,
        created_at: request.createdAt === null ? null : new Date(request.createdAt).toISOString(),
        expires_at: request.expiresAt === null ? null : new Date(request.expiresAt).toISOString(),
        channel: request.channel,
      })
    }
  }
  return found.sort((left, right) => (left.created_at ?? "").localeCompare(right.created_at ?? "") || left.id.localeCompare(right.id))
}

function readRunId(stateDirectory: string, sessionId: string): string | null {
  let run: unknown
  try { run = JSON.parse(readFileSync(join(stateDirectory, sessionId + ".pi.json"), "utf8")) } catch { return null }
  if (!isRecord(run) || !isRecord(run.run) || typeof run.run.output !== "string") return null
  const output = run.run.output
  const admission = output.replace(/\.result\.json$/, ".admission.json")
  try {
    const value: unknown = JSON.parse(readFileSync(admission, "utf8"))
    if (isRecord(value) && typeof value.runId === "string" && SAFE_SEGMENT.test(value.runId)) return value.runId
  } catch { /* Older runs recorded the identity only in a terminal result. */ }
  try {
    const value: unknown = JSON.parse(readFileSync(output, "utf8"))
    if (isRecord(value) && typeof value.runId === "string" && SAFE_SEGMENT.test(value.runId)) return value.runId
  } catch { /* A running or interrupted run may have no result yet. */ }
  return null
}

export function sessionRunId(stateDirectory: string, sessionId: string): string | null {
  return readRunId(stateDirectory, sessionId)
}

export function questionsForSession(stateDirectory: string, sessionId: string, root = supervisorTempRoot()): PendingQuestion[] {
  const runId = readRunId(stateDirectory, sessionId)
  if (!runId) return []
  return questionsForRun(runId, root).map(({ channel: _channel, ...question }) => question)
}

export function replyToQuestion(
  stateDirectory: string, sessionId: string, questionId: string, message: string,
  root = supervisorTempRoot(), now = Date.now(),
): { question_id: string; replied_at: string } {
  if (!SAFE_SEGMENT.test(questionId)) throw new Error("Invalid question ID")
  if (!message.trim() || Buffer.byteLength(message, "utf8") > MESSAGE_LIMIT) throw new Error("Reply must be non-empty and at most 64 KiB")
  const runId = readRunId(stateDirectory, sessionId)
  if (!runId) throw new Error("No native Pi run identity is recorded for this session")
  const question = questionsForRun(runId, root, now).find(candidate => candidate.id === questionId)
  if (!question) throw new Error("No pending question " + questionId + " for this session")
  mkdirSync(join(question.channel, "replies"), { recursive: true, mode: 0o700 })
  const path = replyFile(question.channel, questionId), temporary = path + "." + randomUUID() + ".tmp"
  try {
    writeFileSync(temporary, JSON.stringify({ type: REPLY, requestId: questionId, message, repliedAt: new Date(now).toISOString() }), { mode: 0o600, flag: "wx" })
    renameSync(temporary, path)
  } finally {
    rmSync(temporary, { force: true })
  }
  return { question_id: questionId, replied_at: new Date(now).toISOString() }
}

export function questionNotice(questions: readonly PendingQuestion[]): string | null {
  const first = questions[0]
  if (!first) return null
  const body = first.body.trim().replace(/\s+/g, " ").slice(0, 400)
  return "Worker question " + first.id + " (" + first.reason + "): " + body
}

export function writeAdmission(output: string, runId: string, asyncDir: string | null): void {
  const path = output.replace(/\.result\.json$/, ".admission.json")
  if (path === output || existsSync(path)) return
  const temporary = path + "." + randomUUID() + ".tmp"
  try {
    writeFileSync(temporary, JSON.stringify({ runId, asyncDir, admitted_at: new Date().toISOString() }), { mode: 0o600, flag: "wx" })
    renameSync(temporary, path)
  } finally {
    rmSync(temporary, { force: true })
  }
}
