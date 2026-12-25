import { assertBridgeEnabled, assertFxRuntimeEnabled } from "./harnesses.ts"
import { spawn } from "node:child_process"
import { readFileSync, writeFileSync, openSync, closeSync } from "node:fs"
import { exhaustionWatcher, secretEnvironment, writeReceipt, type ExhaustionWatch } from "./fx-supervision.ts"

const job = JSON.parse(readFileSync(process.argv[2]!, "utf8")) as {
  nonce: string; executable: string; args: string[]; cwd: string; env: NodeJS.ProcessEnv; env_files?: Record<string, string>; wallMs: number; output: string; errors: string
  exhaustion?: ExhaustionWatch
}
const MAX_BYTES = 1_048_576
let reason: "exit" | "cancelled" | "deadline" | "oversized" | "spawn" | "supervision" | "exhausted" = "exit"
let stdout = "", stderr = "", quotaResetsAt: string | null = null
try { assertBridgeEnabled(); assertFxRuntimeEnabled() } catch (error) {
  writeReceipt(job.output, { schema: 1, nonce: job.nonce, supervisor_pid: process.pid, child_pid: null,
    code: null, signal: null, reason: "spawn", stdout: "", stderr: String(error).slice(0, 4096) })
  process.exit(1)
}
const errorFd = openSync(job.errors, "wx", 0o600)
let childEnv: NodeJS.ProcessEnv
try { childEnv = secretEnvironment(job.env, job.env_files) } catch (error) {
  closeSync(errorFd)
  writeReceipt(job.output, { schema: 1, nonce: job.nonce, supervisor_pid: process.pid, child_pid: null, code: null, signal: null, reason: "spawn", stdout: "", stderr: String(error).slice(0, 4096) })
  process.exit(1)
}
const child = (() => {
  try { return spawn(job.executable, job.args, { cwd: job.cwd, env: childEnv, stdio: ["ignore", "pipe", "pipe"] }) }
  catch (error) { closeSync(errorFd); throw error }
})()
let escalation: NodeJS.Timeout | undefined
function stop(why: typeof reason) {
  if (reason !== "exit") return
  reason = why
  child.kill("SIGTERM")
  escalation = setTimeout(() => process.kill(-process.pid, "SIGKILL"), 2000)
}
for (const signal of ["SIGTERM", "SIGINT", "SIGHUP", "SIGQUIT"] as const) process.on(signal, () => stop("cancelled"))
const deadline = setTimeout(() => stop("deadline"), job.wallMs)
const quotaWatch = job.exhaustion ? exhaustionWatcher(job.exhaustion) : null
const exhaustionTimer = quotaWatch ? setInterval(() => {
  const spent = quotaWatch.hit()
  if (!spent || reason !== "exit") return
  quotaResetsAt = spent.resets_at
  stop("exhausted")
}, 2000) : undefined
child.stdout.setEncoding("utf8")
child.stderr.setEncoding("utf8")
child.stdout.on("data", (chunk: string) => {
  if (Buffer.byteLength(stdout) + Buffer.byteLength(chunk) > MAX_BYTES) stop("oversized")
  else stdout += chunk
})
child.stderr.on("data", (chunk: string) => {
  if (Buffer.byteLength(stderr) + Buffer.byteLength(chunk) > MAX_BYTES) stop("oversized")
  else {
    stderr += chunk
    try { writeFileSync(errorFd, chunk) } catch { stop("supervision") }
  }
})
child.once("error", (error: Error) => { reason = "spawn"; stderr = error.message.slice(0, 4096) })
child.once("close", (code, signal) => {
  clearTimeout(deadline); if (escalation) clearTimeout(escalation); if (exhaustionTimer) clearInterval(exhaustionTimer)
  const spent = reason === "exit" ? quotaWatch?.ended() : null
  if (spent) { reason = "exhausted"; quotaResetsAt = spent.resets_at }
  try { closeSync(errorFd) } catch { reason = "supervision" }
  writeReceipt(job.output, { schema: 1, nonce: job.nonce, supervisor_pid: process.pid, child_pid: child.pid ?? null, code, signal, reason, quota_resets_at: quotaResetsAt, stdout, stderr })
})
if (child.pid) {
  try { writeFileSync(job.output + ".native.json", JSON.stringify({ nonce: job.nonce, supervisor_pid: process.pid, child_pid: child.pid }), { mode: 0o600 }) }
  catch { stop("supervision") }
}
