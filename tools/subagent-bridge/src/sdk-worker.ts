import { assertBridgeEnabled, bridgeEnabled, bridgePiProviderEnabled } from "./harnesses.ts"
import { randomUUID } from "node:crypto"
import { appendFileSync, mkdirSync, readFileSync } from "node:fs"
import { join } from "node:path"
import { fileURLToPath } from "node:url"
import { createRequire } from "node:module"
import { REQUEST, REPLY, COMPLETE, record, string, role, steerNative, unwrap, runDetails, terminal, deadlineExpiredError, dispatchParams, type Job, type Reply, type Result, type Rpc, artifactResult, executeJob, recordedUsage, type Admission } from "./native-delegation.ts"
import { writeAdmission } from "./pi-supervisor.ts"
import { ensureOpenCodeApiKey } from "./opencode-auth.ts"
import { PI_RUN_DEADLINE_MS, OPENROUTER_PROVIDER_ID, TOKEN_PASS_PROVIDER_ID, thinkingLevelForVariant } from "./tier-policy.ts"
import { ensureOpenRouterApiKey, preflightOpenRouter, writeOpenRouterModelsPath, OPENROUTER_MISSING_KEY } from "./openrouter.ts"
import { ensureTokenPassApiKey, tokenPassAuthMatches, TOKEN_PASS_MISSING_KEY } from "./token-pass.ts"
import { GIT_GUARD_PATH, SHELL_RULE_PATH, contributorAllowed, contributorModel } from "./worker-env.ts"

import { assertTierProfiles, tierGuardPath } from "./tier-profile.ts"
import {
  createAgentSession, DefaultResourceLoader, getAgentDir, ModelRuntime,
  SessionManager, SettingsManager, type ExtensionAPI,
} from "@earendil-works/pi-coding-agent"

const require = createRequire(import.meta.url)
const subagentsExtensionPath = require.resolve("pi-subagents")
const requiredExtensionsExtensionPath = fileURLToPath(new URL("./extensions/register-required-child-extensions.ts", import.meta.url))
const POLL_MS = 1500
const TIMEOUT_MS = PI_RUN_DEADLINE_MS + 5 * 60 * 1000

function ids(event: Record<string, unknown>): string[] {
  const details = record(event.details)
  return [event.runId, event.id, event.asyncId, details?.runId, details?.id, details?.asyncId]
    .filter((v): v is string => typeof v === "string" && v.length > 0)
}


export async function statusResult(rpc: Rpc, runId: string, sessionFile: string): Promise<Result | null> {
  for (const params of [{ id: runId }, { runId }]) {
    try {
      const reply = await rpc("status", params)
      if (!reply.success) continue
      const data = record(reply.data)
      if (!data) continue
      const details = record(data.details) ?? {}
      const results = Array.isArray(details.results) ? details.results : (Array.isArray(data.results) ? data.results : [])
      const child = results.length === 1 ? record(results[0]) : null
      const usage = recordedUsage(child, details, data)
      const state = string(details.state) ?? string(data.state) ?? string(child?.state)
      const terminalState = ["succeeded", "failed", "cancelled", "canceled", "stopped", "completed", "error"].includes(state ?? "")
      const text = string(child?.output) ?? string(details.output) ?? string(data.text) ?? (typeof data.text === "string" ? data.text : null)
      const error = string(child?.error) ?? string(details.error) ?? string(data.error)
      if (state === "stopped" || state === "cancelled" || state === "canceled")
        return { state: "cancelled", error: error ?? "Native subagent stopped", text, sessionFile, runId, usage }
      if (child?.timedOut === true || details.timedOut === true || data.timedOut === true ||
          deadlineExpiredError(child?.error) || deadlineExpiredError(details.error) || deadlineExpiredError(data.error) ||
          deadlineExpiredError(error))
        return { state: "timed_out", error: error ?? "Subagent timed out after the run deadline", text, sessionFile, runId, usage }
      if (state === "failed" || state === "error" || (terminalState && (details.success === false || child?.success === false)))
        return { state: "failed", error: error ?? "Native subagent failed", text, sessionFile, runId, usage }
      if (state === "succeeded" || state === "completed" || details.success === true)
        return text ? { state: "succeeded", error: null, text, sessionFile, runId, usage }
          : { state: "failed", error: "Native subagent completed without a proof record", text, sessionFile, runId, usage }
    } catch { /* try next shape */ }
  }
  return null
}

export function finalizeCompletion(
  event: Record<string, unknown>, id: string, sessionFile: string, job: Pick<Job, "sessionDir">, asyncDir: string | null,
): Result {
  const synthesized = event.__bridge_result as Result | undefined
  if (synthesized && typeof synthesized === "object" && "state" in synthesized) return synthesized
  const result = terminal(event, id, sessionFile)
  const artifact = artifactResult(job.sessionDir, asyncDir, id, sessionFile)
  return artifact?.usage != null ? { ...result, usage: artifact.usage } : result
}

function drainSteering(controlPath: string, receiptPath: string, offset: number, runId: string, rpc: Rpc): number {
  if (!bridgeEnabled()) return offset
  let buffer: Buffer
  try { buffer = readFileSync(controlPath) } catch { return offset }
  if (buffer.length <= offset) return offset
  const chunk = buffer.subarray(offset)
  const end = chunk.lastIndexOf(0x0a)
  if (end < 0) return offset
  for (const line of chunk.subarray(0, end).toString("utf8").split("\n")) {
    if (!line.trim()) continue
    let request: Record<string, unknown> | null = null
    try { request = record(JSON.parse(line)) } catch { continue }
    if (!request || typeof request.id !== "string" || typeof request.message !== "string") continue
    const requestId = request.id, message = request.message
    void steerNative(rpc, runId, message).then(
      (data) => {
        try { appendFileSync(receiptPath, JSON.stringify({ id: requestId, ok: true, data }) + "\n") }
        catch {}
      },
      (error) => {
        try { appendFileSync(receiptPath, JSON.stringify({ id: requestId, ok: false, error: String(error) }) + "\n") }
        catch {}
      })
  }
  return offset + end + 1
}

async function run(job: Job, started: (admission: Admission) => void, dispatching: () => void): Promise<Result> {
  assertBridgeEnabled()
  if (!bridgePiProviderEnabled(job.model.providerID)) throw new Error(`Pi provider ${job.model.providerID} is disabled in harnesses.json`)
  process.env.USR_SCOPED_WORKER = "1"
  // Children inherit a no-package-network environment even when the worktree
  // contains an npm/git Pi package declaration.
  process.env.PI_OFFLINE = "1"
  process.env.PI_SKIP_VERSION_CHECK = "1"
  const tier = role(job)
  if (contributorModel(job.model.providerID, job.model.id) && !contributorAllowed(job.cwd))
    throw new Error("Contributor-model data-use policy forbids this worker; choose a non-contributor route")
  const openrouter = job.model.providerID === OPENROUTER_PROVIDER_ID
  const tokenPass = job.model.providerID === TOKEN_PASS_PROVIDER_ID
  const tokenPassKey = tokenPass ? ensureTokenPassApiKey() : null
  if (tokenPass && !tokenPassKey) throw new Error(TOKEN_PASS_MISSING_KEY)
  if (openrouter) {
    if (!ensureOpenRouterApiKey()) throw new Error(OPENROUTER_MISSING_KEY)
    await preflightOpenRouter({ key: process.env.OPENROUTER_API_KEY ?? "" })
  } else if (!tokenPass) ensureOpenCodeApiKey()
  const runtime = openrouter
    ? await ModelRuntime.create({
      modelsPath: writeOpenRouterModelsPath(
        (() => { mkdirSync(job.sessionDir, { recursive: true, mode: 0o700 }); return job.sessionDir })(),
        join(getAgentDir(), "models.json")),
    })
    : await ModelRuntime.create()
  // Extension providers register when the SDK host binds its extensions; it never calls the model itself.
  const model = runtime.getModel(job.model.providerID, job.model.id)
  if (!model || !runtime.hasConfiguredAuth(job.model.providerID))
    throw new Error("Pinned Pi provider/model unavailable or credentials not configured")
  if (tokenPass && (!tokenPassKey || !await tokenPassAuthMatches(runtime, model, tokenPassKey)))
    throw new Error("Token Pass credential or native Gateway endpoint mismatch; admission refused")
  const manager = job.priorSessionFile
    ? SessionManager.open(job.priorSessionFile, job.sessionDir, job.cwd)
    : SessionManager.create(job.cwd, job.sessionDir)
  const agentDir = getAgentDir()
  if (!job.priorRunId || tokenPass) assertTierProfiles(agentDir, undefined, tokenPass)
  const sessionId = manager.getSessionId()
  process.env.USR_REQUIRED_CHILD_EXTENSIONS_JSON = JSON.stringify({
    sessionId,
    extensions: [
      { id: "usr-nested-tier-guard-v1", path: fileURLToPath(tierGuardPath(tier, job.model)) },
      { id: "usr-shell-rule-v1", path: SHELL_RULE_PATH },
      { id: "usr-git-execution-guard-v1", path: GIT_GUARD_PATH },
    ],
  })
  const settings = SettingsManager.inMemory({ retry: { enabled: false }, compaction: { enabled: false } })
  const completions = new Map<string, Record<string, unknown>>()
  const waiters = new Map<string, (event: Record<string, unknown>) => void>()
  const api: { send?: Rpc } = {}
  const rpcExtension = (pi: ExtensionAPI): void => {
    api.send = (method, params) => new Promise<Reply>((resolve) => {
      const requestId = randomUUID()
      const unsubscribe = pi.events.on(REPLY + requestId, (value: unknown) => {
        unsubscribe()
        const data = record(value)
        if (data && typeof data.success === "boolean")
          resolve({ success: data.success, data: data.data, error: record(data.error) ? { message: string(record(data.error)?.message) ?? undefined } : undefined })
        else resolve({ success: false, error: { message: "Malformed pi-subagents RPC response" } })
      })
      pi.events.emit(REQUEST, { version: 1, requestId, method, params })
    })
    pi.events.on(COMPLETE, (value: unknown) => {
      const event = record(value)
      if (!event) return
      for (const id of ids(event)) {
        completions.set(id, event)
        const resolve = waiters.get(id)
        if (resolve) { waiters.delete(id); resolve(event) }
      }
    })
  }
  const loader = new DefaultResourceLoader({
    cwd: job.cwd, agentDir, settingsManager: settings,
    noExtensions: true, noSkills: true, noPromptTemplates: true, noThemes: true, noContextFiles: true,
    additionalExtensionPaths: [subagentsExtensionPath, requiredExtensionsExtensionPath],
    extensionFactories: [rpcExtension],
  })
  await loader.reload()
  const errors = loader.getExtensions().errors
  if (errors.length > 0) throw new Error("Pi extension initialization failed: " + errors.map((e) => e.error).join("; "))
  const { session } = await createAgentSession({
    cwd: job.cwd, agentDir, modelRuntime: runtime, ...(model ? { model } : {}),
    thinkingLevel: thinkingLevelForVariant(job.model.variant ?? ""),
    sessionManager: manager, settingsManager: settings, resourceLoader: loader, noTools: "builtin",
  })
  try {
    await session.bindExtensions({})
    if (session.model?.provider !== job.model.providerID || session.model.id !== job.model.id ||
               session.thinkingLevel !== thinkingLevelForVariant(job.model.variant ?? "")) {
      throw new Error("Pi SDK changed or clamped the pinned model/effort")
    }
    const rpc = api.send
    if (!rpc) throw new Error("Pi extension RPC is unavailable")
    const ping = unwrap(await rpc("ping", {}))
    if (ping.version !== 1) throw new Error("Unsupported pi-subagents RPC version")
    const sessionFile = session.sessionFile
    if (!sessionFile) throw new Error("Pi host session is not durable")
    const params = dispatchParams(job)
    assertBridgeEnabled()
    if (!bridgePiProviderEnabled(job.model.providerID)) throw new Error("Pi provider is disabled in harnesses.json")
    dispatching()
    const reply = await rpc(job.priorRunId ? "resume" : "spawn", params)
    const { runId: id, asyncDir } = runDetails(reply)
    started({ runId: id, asyncDir, sessionFile })
    writeAdmission(job.resultPath, id, asyncDir)
    const controlPath = job.controlPath, receiptPath = job.receiptPath
    let steerTimer: NodeJS.Timeout | undefined
    const stopSteering = () => {
      if (steerTimer) clearInterval(steerTimer)
      steerTimer = undefined
    }
    if (controlPath && receiptPath) {
      let steerOffset = 0
      steerTimer = setInterval(() => {
        try { steerOffset = drainSteering(controlPath, receiptPath, steerOffset, id, rpc) }
        catch {}
      }, 300)
      steerTimer.unref?.()
    }
    if (completions.has(id)) {
      stopSteering()
      return finalizeCompletion(completions.get(id)!, id, sessionFile, job, asyncDir)
    }
    const event = await new Promise<Record<string, unknown>>((resolve, reject) => {
      let settled = false
      const keepalive = setInterval(() => {}, 60_000)
      const finish = (fn: (v: any) => void, v: unknown) => {
        if (settled) return
        settled = true
        clearInterval(keepalive)
        clearInterval(poll)
        clearTimeout(timer)
        stopSteering()
        waiters.delete(id)
        fn(v)
      }
      waiters.set(id, (e) => finish(resolve, e))
      const poll = setInterval(async () => {
        if (settled) return
        try {
          if (completions.has(id)) return finish(resolve, completions.get(id)!)
          const found = artifactResult(job.sessionDir, asyncDir, id, sessionFile) ?? await statusResult(rpc, id, sessionFile)
          if (found) return finish(resolve, { __bridge_result: found })
        } catch { /* keep waiting */ }
      }, POLL_MS)
      poll.unref?.()
      const timer = setTimeout(() => {
        const found = artifactResult(job.sessionDir, asyncDir, id, sessionFile)
        if (found) return finish(resolve, { __bridge_result: found })
        finish(reject, new Error("Timed out waiting for native subagent completion"))
      }, TIMEOUT_MS)
      timer.unref?.()
      // keepalive is intentionally ref'd: prevents silent drain-exit while a dispatched subagent is in flight.
    })
    return finalizeCompletion(event, id, sessionFile, job, asyncDir)
  } finally {
    session.dispose()
  }
}

/** Whether Pi's catalog has each model with usable credentials. It spends no tokens. */
async function available(models: readonly { providerID: string; id: string }[]): Promise<boolean[]> {
  const runtime = await ModelRuntime.create()
  return Promise.all(models.map(async ({ providerID, id }) => {
    const model = runtime.getModel(providerID, id)
    if (!model || !runtime.hasConfiguredAuth(providerID)) return false
    if (providerID !== TOKEN_PASS_PROVIDER_ID) return true
    try { assertTierProfiles(getAgentDir(), undefined, true) } catch { return false }
    const key = ensureTokenPassApiKey()
    return key !== null && await tokenPassAuthMatches(runtime, model, key)
  }))
}

async function main(): Promise<void> {
  if (process.argv[2] === "--available" && process.argv.length === 4) {
    process.stdout.write(JSON.stringify(await available(JSON.parse(process.argv[3]!))) + "\n")
    return
  }
  if (process.argv.length !== 3) throw new Error("usage: sdk-worker.ts JOB_JSON")
  const job = JSON.parse(readFileSync(process.argv[2], "utf8")) as Job
  if (!job || typeof job.cwd !== "string" || typeof job.prompt !== "string" ||
      typeof job.resultPath !== "string" || typeof job.sessionDir !== "string")
    throw new Error("Malformed Pi delegation job")
  const failed = await executeJob(job, run)
  if (failed) process.exitCode = 1
}

if (process.argv[1] && /(?:^|\/)sdk-worker\.ts$/.test(process.argv[1])) {
  void main().then(() => { process.exit(process.exitCode ?? 0) }, (error) => {
    process.stderr.write("subagent-bridge: " + String(error) + "\n")
    process.exit(1)
  })
}
