import { basename, join } from "node:path"
import { existsSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs"
import { randomUUID } from "node:crypto"
import { tierForModel, PI_RUN_DEADLINE_MS, OPENROUTER_AGENT_NAMES, OPENROUTER_PROVIDER_ID, TOKEN_PASS_AGENT_NAMES, TOKEN_PASS_PROVIDER_ID, type Tier } from "./tier-policy.ts"

export type Job = {
  cwd: string
  model: { providerID: string; id: string; variant?: string }
  readOnly: boolean
  prompt: string
  sessionDir: string
  priorSessionFile?: string
  priorRunId?: string
  resultPath: string
  controlPath?: string
  receiptPath?: string
}
export type Result = {
  state: "succeeded" | "failed" | "cancelled" | "timed_out" | "unknown_or_interrupted"
  error: string | null
  text: string | null
  sessionFile: string | null
  runId: string | null
  usage: unknown
}
export type Reply = { success: boolean; data?: unknown; error?: { message?: string } }
export type Rpc = (method: string, params: Record<string, unknown>) => Promise<Reply>

export const REQUEST = "subagents:rpc:v1:request"
export const REPLY = "subagents:rpc:v1:reply:"
export const COMPLETE = "subagent:async-complete"

export function record(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value) ? value as Record<string, unknown> : null
}
export function string(value: unknown): string | null {
  return typeof value === "string" && value.length > 0 ? value : null
}
export function role(job: Job): Tier {
  return tierForModel(job.model, job.readOnly)
}
/** Encodes a value for the bridge's XSH programs, whose JSON reader refuses a lone surrogate, such as a text cut in the middle of an emoji. */
function jsonText(value: unknown): string {
  return JSON.stringify(value, (_key, member: unknown) => typeof member === "string" ? member.toWellFormed() : member)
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
export function persist(path: string, result: Result): void {
  const temporary = path + "." + process.pid + ".tmp"
  writeFileSync(temporary, jsonText(result), { mode: 0o600, flag: "wx" })
  renameSync(temporary, path)
}
export function unwrap(reply: Reply): Record<string, unknown> {
  if (!reply.success) throw new Error("pi-subagents RPC rejected request: " + (reply.error?.message ?? "unknown error"))
  const data = record(reply.data)
  if (!data) throw new Error("pi-subagents RPC returned no data")
  return data
}
export async function steerNative(rpc: Rpc, id: string, message: string): Promise<Record<string, unknown> | null> {
  const reply = await rpc("steer", { id, message })
  if (!reply.success) throw new Error("pi-subagents RPC rejected steer: " + (reply.error?.message ?? "unknown error"))
  return record(reply.data)
}
export function runDetails(reply: Reply): { runId: string; asyncDir: string | null } {
  const data = unwrap(reply), details = record(data.details)
  const runId = string(details?.asyncId) ?? string(details?.runId)
  if (!runId || runId.length > 128 || !/^[a-zA-Z0-9._-]+$/.test(runId))
    throw new Error("pi-subagents RPC returned no trustworthy async run identity")
  return { runId, asyncDir: string(details?.asyncDir) }
}
export function runId(reply: Reply): string { return runDetails(reply).runId }
export function recordedUsage(...sources: unknown[]): unknown {
  const records = sources.map(record).filter((value): value is Record<string, unknown> => value !== null)
  for (const source of records) {
    const direct = record(source.usage)
    if (direct) return direct
  }
  for (const source of records) {
    const tokens = record(source.totalTokens), cost = record(source.totalCost)
    if (!tokens && !cost) continue
    const input = typeof tokens?.input === "number" ? tokens.input : typeof cost?.inputTokens === "number" ? cost.inputTokens : undefined
    const output = typeof tokens?.output === "number" ? tokens.output : typeof cost?.outputTokens === "number" ? cost.outputTokens : undefined
    const total = typeof tokens?.total === "number" ? tokens.total : undefined
    const usd = typeof cost?.costUsd === "number" ? cost.costUsd : undefined
    return {
      ...(input === undefined ? {} : { input }),
      ...(output === undefined ? {} : { output }),
      ...(total === undefined ? {} : { totalTokens: total }),
      ...(usd === undefined ? {} : { cost: usd }),
    }
  }
  return null
}
/** True when an error string reports the pi-subagents wall-clock deadline, not a provider or task failure. */
export function deadlineExpiredError(value: unknown): boolean {
  return typeof value === "string" && /timed out after \d+\s*ms/i.test(value)
}
function eventTimedOut(event: Record<string, unknown>, child: Record<string, unknown> | null): boolean {
  if (event.timedOut === true || child?.timedOut === true) return true
  const results = Array.isArray(event.results) ? event.results : []
  return results.some((entry) => record(entry)?.timedOut === true)
}
export function terminal(event: Record<string, unknown>, id: string, sessionFile: string): Result {
  const results = Array.isArray(event.results) ? event.results : []
  const child = results.length === 1 ? record(results[0]) : null
  const text = string(child?.output)
  const usage = recordedUsage(child, event)
  const cancelled = event.state === "stopped" || event.state === "paused" || child?.stopped === true
  if (cancelled)
    return { state: "cancelled", error: string(child?.error) ?? "Native subagent stopped", text, sessionFile, runId: id, usage }
  if (eventTimedOut(event, child) || deadlineExpiredError(child?.error) || deadlineExpiredError(event.error))
    return { state: "timed_out", error: string(child?.error) ?? string(event.error) ?? "Subagent timed out after the run deadline", text, sessionFile, runId: id, usage }
  if (event.success !== true || child?.success !== true)
    return { state: "failed", error: string(child?.error) ?? "Native subagent failed", text, sessionFile, runId: id, usage }
  if (!text)
    return { state: "failed", error: "Native subagent completed without a proof record", text, sessionFile, runId: id, usage }
  return { state: "succeeded", error: null, text, sessionFile, runId: id, usage }
}


function statusTimedOut(root: string): boolean {
  try {
    const status = record(JSON.parse(readFileSync(join(root, "status.json"), "utf8")))
    return status?.timedOut === true
  } catch { return false }
}

export function artifactResult(sessionDir: string, asyncDir: string | null, runId: string, sessionFile: string): Result | null {
  if (!runId || !/^[a-zA-Z0-9._-]+$/.test(runId)) return null
  const runnerTimedOut = asyncDir ? statusTimedOut(asyncDir) : false
  const roots = [asyncDir, join(sessionDir, "subagent-artifacts")].filter((v): v is string => !!v)
  for (const root of roots) {
    if (!existsSync(root)) continue
    let files: string[]
    try { files = readdirSync(root) } catch { continue }
    const metaName = files.find((f) => f.startsWith(runId + "_") && f.endsWith("_meta.json"))
      ?? (files.includes("meta.json") && basename(root) === runId ? "meta.json" : undefined)
    if (!metaName) continue
    try {
      const meta = JSON.parse(readFileSync(join(root, metaName), "utf8")) as Record<string, unknown>
      if (meta.runId !== runId) continue
      const outputName = metaName === "meta.json" ? "output.md" : metaName.replace(/_meta\.json$/, "_output.md")
      const output = outputName ? readFileSync(join(root, outputName), "utf8") : null
      const error = typeof meta.error === "string" && meta.error ? meta.error : null
      const text = typeof output === "string" && output.trim() ? output : null
      const usage = recordedUsage(meta)
      if (meta.exitCode === 0 || meta.success === true) {
        if (text) return { state: "succeeded", error: null, text, sessionFile, runId, usage }
        return { state: "failed", error: error ?? "Native subagent completed without a proof record", text, sessionFile, runId, usage }
      }
      const expired = runnerTimedOut || deadlineExpiredError(error)
      if (expired) {
        return { state: "timed_out", error: error ?? "Subagent timed out after the run deadline", text, sessionFile, runId, usage }
      }
      if (error || meta.exitCode !== undefined || meta.success === false) {
        return { state: "failed", error: error ?? text ?? "Native subagent failed", text, sessionFile, runId, usage }
      }
    } catch { /* keep polling */ }
  }
  return null
}


export function dispatchParams(job: Job): Record<string, unknown> {
  if (job.model.providerID === "devin") throw new Error("Devin is native-only")
  const deadline = { timeoutMs: PI_RUN_DEADLINE_MS }
  if (job.priorRunId) return { id: job.priorRunId, message: job.prompt, ...deadline }
  const tier = role(job)
  let agent: string = tier
  if (job.model.providerID === OPENROUTER_PROVIDER_ID) agent = OPENROUTER_AGENT_NAMES[tier]
  if (job.model.providerID === TOKEN_PASS_PROVIDER_ID) agent = TOKEN_PASS_AGENT_NAMES[tier]
  return {
    agent, task: job.prompt, async: true, cwd: job.cwd, worktree: false,
    model: job.model.providerID + "/" + job.model.id + ":" + job.model.variant,
    options: { agentScope: "user" },
    ...deadline,
  }
}

export type Admission = { runId: string; asyncDir: string | null; sessionFile: string }
const PARTIAL_NOTES_LIMIT = 6000

/**
 * The tail of a child transcript's assistant notes (text and thinking), so a
 * run that ends before its proof record still hands back what it found.
 */
export function partialFindings(transcript: string, limit = PARTIAL_NOTES_LIMIT): { turns: number; notes: string } | null {
  const notes: string[] = []
  let turns = 0
  for (const line of transcript.split("\n")) {
    let entry: Record<string, unknown> | null = null
    try { entry = record(JSON.parse(line)) } catch { continue }
    if (!entry || entry.recordType !== "message" || entry.role !== "assistant") continue
    const content = record(entry.message)?.content
    if (!Array.isArray(content) || content.length === 0) continue
    turns++
    const parts = content.map(part => record(part)).flatMap(part =>
      part?.type === "text" && typeof part.text === "string" ? [part.text]
        : part?.type === "thinking" && typeof part.thinking === "string" ? [part.thinking] : [])
      .map(part => part.trim()).filter(Boolean)
    if (parts.length) notes.push(parts.join("\n"))
  }
  if (!notes.length) return null
  const kept: string[] = []
  let size = 0
  for (const note of notes.reverse()) {
    if (size + note.length > limit) {
      if (!kept.length) kept.push("…" + note.slice(note.length - limit))
      break
    }
    kept.push(note); size += note.length + 1
  }
  return { turns, notes: kept.reverse().join("\n\n") }
}

export function withPartialFindings(sessionDir: string, result: Result): Result {
  if (result.state === "succeeded" || !result.runId || !/^[a-zA-Z0-9._-]+$/.test(result.runId)) return result
  const root = join(sessionDir, "subagent-artifacts")
  let name: string | undefined
  try { name = readdirSync(root).find(f => f.startsWith(result.runId + "_") && f.endsWith("_transcript.jsonl")) } catch { return result }
  if (!name) return result
  let found: ReturnType<typeof partialFindings> = null
  try { found = partialFindings(readFileSync(join(root, name), "utf8")) } catch { return result }
  if (!found) return result
  const digest = "Partial work before the run ended (" + found.turns + " assistant turns; transcript " + join(root, name) +
    "). Last notes, oldest first:\n\n" + found.notes
  return { ...result, text: (result.text ? result.text + "\n\n" : "") + digest }
}

export async function executeJob(job: Job, run: (
  job: Job, started: (admission: Admission) => void, dispatching: () => void,
) => Promise<Result>): Promise<boolean> {
  let admission: Admission | null = null
  let dispatched = false
  try {
    const result = await run(job, (value) => { admission = value }, () => { dispatched = true })
    persist(job.resultPath, withPartialFindings(job.sessionDir, result))
    return false
  } catch (error) {
    const owned = admission as Admission | null
    const recovered = owned && artifactResult(job.sessionDir, owned.asyncDir, owned.runId, owned.sessionFile)
    persist(job.resultPath, withPartialFindings(job.sessionDir, recovered ?? {
      state: dispatched ? "unknown_or_interrupted" : "failed", text: null,
      sessionFile: owned?.sessionFile ?? job.priorSessionFile ?? null,
      runId: owned?.runId ?? null,
      error: error instanceof Error ? error.message : String(error), usage: null,
    }))
    return true
  }
}
