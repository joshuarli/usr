import { assertBridgeEnabled, assertBridgeParent, bridgeDelegationEnabled, bridgePiProviderEnabled, type HarnessSwitches } from "./harnesses.ts"
import { execFileSync } from "node:child_process"
import { realpathSync } from "node:fs"
import { dirname, relative, resolve, sep } from "node:path"
import { deadlineTimeout } from "./steer-deadline.ts"
import { LANE_PUSH_PERMISSION } from "./policy-data.generated.ts"
import { isRecord } from "./scope.ts"
import { HostAdmissionError, HostBudgetBusyError } from "./admission.ts"

export type ModelRef = { id: string; providerID: string; variant?: string }
export type SessionArgs = { sessionID: string; cwd?: string }
export type PiModelEntry = { id: string; providerID: string; enabled?: boolean; status?: string; variants?: readonly { id: string }[] }
export type PiSessionInfo = { id: string; cwd: string; model: ModelRef; outcome?: string; error?: unknown; tokens?: unknown; cost?: unknown }
export type PiPort = {
  create(input: { cwd: string; label: string; readOnly: boolean; model: ModelRef }): Promise<{ id: string }>
  prompt(input: SessionArgs & { text: string }): Promise<void>
  steer(input: SessionArgs & { text: string }): Promise<Record<string, unknown>>
  get(input: SessionArgs): Promise<PiSessionInfo>
  /** Sessions with a live run; `orAdmitting` adds those whose launch began but was never recorded as finished. */
  active(input?: { cwd?: string; orAdmitting?: boolean }): Promise<readonly string[]>
  inbox(input: SessionArgs): Promise<number>
  messages(input: SessionArgs): Promise<{ text: string | null; error: unknown }>
  interrupt(input: SessionArgs): Promise<{ interrupted: boolean }>
  models(input: { cwd: string }): Promise<readonly PiModelEntry[]>
}

export class PreAdmissionError extends Error {}

const MAX_BRIEF = 32_000
function requiredText(value: unknown, label: string, max = MAX_BRIEF): string {
  if (typeof value !== "string" || !value.trim() || value.length > max) {
    throw new Error(`${label} must be nonempty and at most ${max} characters`)
  }
  return value
}
function git(cwd: string, ...args: string[]): string {
  return execFileSync("git", ["-C", cwd, ...args], {
    encoding: "utf8", timeout: deadlineTimeout(10_000), maxBuffer: 1_000_000, env: { ...process.env, GIT_OPTIONAL_LOCKS: "0" },
  }).trim()
}

/** Never create, reset, clean, merge, or delete a worktree here: the parent owns that lifecycle. */
export function checkedWorktree(directory: unknown, requireClean = false): string {
  const input = resolve(requiredText(directory, "cwd", 4096))
  let cwd: string, top: string
  try {
    cwd = realpathSync(input)
    top = realpathSync(git(cwd, "rev-parse", "--show-toplevel"))
  } catch { deadlineTimeout(10_000); throw new Error("not a Git worktree: " + input) }
  if (cwd !== top) throw new Error("cwd must be the worktree root, not a subdirectory")
  const commonDir = realpathSync(git(cwd, "rev-parse", "--path-format=absolute", "--git-common-dir"))
  const gitDir = realpathSync(git(cwd, "rev-parse", "--path-format=absolute", "--git-dir"))
  if (commonDir === gitDir) throw new Error("Refusing the primary worktree")
  const worktreesRoot = resolve(dirname(commonDir), ".work", "wt")
  const name = relative(worktreesRoot, cwd)
  if (!name || name === "." || name === ".." || name.startsWith(`..${sep}`) || name.includes(sep)) {
    throw new Error("Worker worktrees must be immediate children of <repo>/.work/wt/")
  }
  if (requireClean && git(cwd, "status", "--porcelain", "--untracked-files=all")) {
    throw new Error("New worker worktree must be clean; preserve or review existing changes first")
  }
  return cwd
}

export function checkedRepositoryPath(directory: unknown): string {
  const input = resolve(requiredText(directory, "cwd", 4096))
  let cwd: string
  try {
    cwd = realpathSync(input)
    git(cwd, "rev-parse", "--show-toplevel")
  } catch { throw new Error("not a Git worktree: " + input) }
  return cwd
}

function statusLines(cwd: string): string[] {
  const output = git(cwd, "status", "--short", "--untracked-files=all")
  return output ? output.split("\n").slice(0, 100) : []
}
function sameModel(actual: ModelRef, expected: ModelRef): boolean {
  return actual.id === expected.id && actual.providerID === expected.providerID &&
    (expected.variant === undefined || actual.variant === expected.variant)
}
function modelAvailable(models: readonly PiModelEntry[], model: ModelRef): boolean {
  return models.some((entry) =>
    entry.id === model.id && entry.providerID === model.providerID &&
    (model.variant === undefined || (entry.variants?.some((variant) => variant.id === model.variant) ?? false)) &&
    entry.enabled !== false && entry.status !== "deprecated")
}

export function makeWorkerBridge(api: PiPort, model: ModelRef, switches?: HarnessSwitches) {
  function assertEnabled() {
    assertBridgeEnabled(switches)
    if (!bridgePiProviderEnabled(model.providerID, switches)) throw new Error(`Pi provider ${model.providerID} is disabled in harnesses.json`)
  }
  async function ownedSession(sessionID: unknown, cwd: unknown): Promise<{ id: string; directory: string; info: PiSessionInfo }> {
    assertBridgeParent()
    const id = requiredText(sessionID, "session_id", 128)
    if (!/^ses_[a-zA-Z0-9_-]+$/.test(id)) throw new Error("Invalid Pi session ID")
    const directory = checkedWorktree(cwd)
    const info = await api.get({ sessionID: id, cwd: directory })
    if (info.cwd !== directory || !sameModel(info.model, model))
      throw new Error("Session ownership, worktree, or model mismatch; refusing to act")
    return { id, directory, info }
  }
  async function preflightResume(cwd: unknown, sessionID: unknown, feedback: unknown) {
    assertEnabled()
    const { id, directory } = await ownedSession(sessionID, cwd)
    const text = requiredText(feedback, "feedback")
    const [active, inbox] = await Promise.all([api.active({ cwd: directory }), api.inbox({ sessionID: id, cwd: directory })])
    if (active.includes(id) || inbox > 0) throw new Error("Worker is running or has queued input; do not enqueue competing feedback")
    return async () => {
      assertEnabled()
      await api.prompt({ sessionID: id, cwd: directory, text: `Parent feedback (same scope and write boundaries):\n${text}` })
      return { session_id: id, cwd: directory, status: "admitted" }
    }
  }
  return {
    preflightResume,
    async modelCheck(cwd: unknown) {
      if (!bridgeDelegationEnabled(switches) || !bridgePiProviderEnabled(model.providerID, switches)) return { model, available: false }
      const directory = checkedRepositoryPath(cwd)
      return { model, available: modelAvailable(await api.models({ cwd: directory }), model) }
    },
    async mayBeLive(cwd: string) { return api.active({ cwd, orAdmitting: true }) },
    async start(cwd: unknown, title: unknown, brief: unknown, readOnly = false) {
      assertEnabled()
      const directory = checkedWorktree(cwd, true)
      const name = requiredText(title, "title", 100)
      const text = requiredText(brief, "brief")
      try {
        if (!modelAvailable(await api.models({ cwd: directory }), model))
          throw new Error(`Pinned model ${model.providerID}/${model.id}${model.variant ? "#" + model.variant : ""} unavailable. No fallback.`)
      } catch (error) {
        throw new PreAdmissionError(String(error), { cause: error })
      }
      assertEnabled()
      const id = requiredText((await api.create({ cwd: directory, label: name, readOnly, model })).id, "Pi session ID", 128)
      const prompt = [
        "You are the normal implementation worker for usr/orchestrate, not the orchestrator.",
        "Work only inside this Git worktree and the assigned write boundary. Do not spawn subagents.",
        readOnly ? "Do not commit, merge, switch branches, push, add dependencies, clean worktrees, or edit outside the brief." :
          `You may commit your work on the current branch of this worktree (Conventional Commits, explaining why) and ${LANE_PUSH_PERMISSION}; do not amend or rewrite commits that existed at admission, merge, rebase, switch branches, add dependencies, clean worktrees, or edit outside the brief.`,
        "The brief's acceptance proof is the goal: keep working until it is met or a listed stop condition truly applies. Resolve ambiguity from the brief, code, or repository conventions; that ambiguity is not a stop condition. A needed commit, missing scratch directory, slow command, or recoverable tool error is not a blocker. Stopping early without a named stop condition from the brief counts as an incomplete run.",
        "When committing, add a Co-Authored-By trailer naming exactly the admitted provider/model id from this record: \"Co-Authored-By: " + model.providerID + "/" + model.id + "\". Never substitute a self-described model name.",
        "Report changed files, checks with results, and unverified work. The parent will review and integrate.",
        "When acceptance is not met, end with `STOPPED_ON: <the stop condition, quoted verbatim from the scope's stop_on>` followed by `ACCEPTANCE: not met`.",
        "", text,
      ].join("\n")
      try {
        assertEnabled()
        await api.prompt({ sessionID: id, cwd: directory, text: prompt })
      } catch (error) {
        if (error instanceof HostBudgetBusyError || error instanceof HostAdmissionError) throw error
        throw new Error(`Pi session ${id} created but prompt admission failed: ${String(error)}. Inspect before retrying.`)
      }
      return { session_id: id, cwd: directory, model, status: "admitted", note: "Prompt admitted; use worker_status for durable execution outcome." }
    },
    async status(cwd: unknown, sessionID: unknown) {
      const { id, directory, info } = await ownedSession(sessionID, cwd)
      const [active, inbox, messages] = await Promise.all([
        api.active({ cwd: directory }), api.inbox({ sessionID: id, cwd: directory }), api.messages({ sessionID: id, cwd: directory }),
      ])
      const running = active.includes(id)
      const pending = inbox
      const rawUsage = isRecord(info.tokens) ? info.tokens : null
      const rawCost = rawUsage?.cost
      const rawCostUsd = typeof rawCost === "number" ? rawCost : isRecord(rawCost) && typeof rawCost.total === "number" ? rawCost.total : null
      const providerReported = rawUsage?.totalFromProvider === true || (isRecord(rawCost) && rawCost.totalFromProvider === true)
      const reportedCost = typeof info.cost === "number" ? info.cost : providerReported ? rawCostUsd : null
      const estimatedCost = reportedCost === null && rawCostUsd !== null ? rawCostUsd : null
      return {
        session_id: id, cwd: directory, model, state: running ? "running" : pending ? "queued" : info.outcome ?? "idle_or_queued",
        pending_inputs: pending,
        cost_reported_usd: reportedCost, cost_estimated_usd: estimatedCost, tokens: info.tokens ?? null, error: info.error ?? messages.error,
        last_assistant_text: messages.text?.slice(-5000) || null, git_status: statusLines(directory),
        note: "Status is observational; verify the diff and acceptance checks before integration.",
      }
    },
    async resume(cwd: unknown, sessionID: unknown, feedback: unknown) {
      return (await preflightResume(cwd, sessionID, feedback))()
    },
    async steer(cwd: unknown, sessionID: unknown, note: unknown) {
      assertEnabled()
      const { id, directory } = await ownedSession(sessionID, cwd)
      const text = "PARENT STEERING (same scope and write boundaries):\n" + requiredText(note, "note")
      assertEnabled()
      const receipt = await api.steer({ sessionID: id, cwd: directory, text })
      return { session_id: id, cwd: directory, receipt }
    },
    async cancel(cwd: unknown, sessionID: unknown) {
      const { id, directory } = await ownedSession(sessionID, cwd)
      const reply = await api.interrupt({ sessionID: id, cwd: directory })
      return { session_id: id, interrupted: reply.interrupted, note: "Inspect status and worktree; do not delete it." }
    },
  }
}
