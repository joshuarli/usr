import { spawn } from "node:child_process"
import { readdirSync } from "node:fs"
import { join } from "node:path"
import { fileURLToPath } from "node:url"

const root = fileURLToPath(new URL("..", import.meta.url))

function alive(pid) {
  try { process.kill(pid, 0); return true } catch { return false }
}

function groupAlive(pgid) {
  try { process.kill(-pgid, 0); return true } catch { return false }
}

const canarySource = `import { spawn } from "node:child_process"
const child = spawn("/bin/sleep", ["86400"], { stdio: "ignore" })
process.stdout.write(JSON.stringify({ pid: process.pid, child: child.pid }) + "\\n")
setInterval(() => {}, 1000)
`
const canary = spawn(process.execPath, ["--input-type=module", "-e", canarySource], {
  detached: true, stdio: ["ignore", "pipe", "ignore"],
})
let exit = null
canary.on("exit", (code, signal) => { exit = { code, signal } })
canary.stdout.setEncoding("utf8")

function canaryReady() {
  return new Promise((resolve, reject) => {
    let data = ""
    const timer = setTimeout(() => reject(new Error("isolation canary did not start")), 5000)
    canary.stdout.on("data", (chunk) => {
      data += chunk
      const newline = data.indexOf("\n")
      if (newline < 0) return
      clearTimeout(timer)
      resolve(JSON.parse(data.slice(0, newline)))
    })
    canary.once("error", (error) => { clearTimeout(timer); reject(error) })
  })
}

async function stopCanary(pid) {
  try { process.kill(-pid, "SIGKILL") } catch {}
  if (exit !== null) return
  await new Promise((resolve) => {
    canary.once("exit", resolve)
    setTimeout(resolve, 1000)
  })
}

let canaryPid = canary.pid ?? null
let testChild = null
let failure = null
for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"]) {
  process.once(signal, () => {
    if (testChild !== null && testChild.exitCode === null && testChild.signalCode === null) testChild.kill(signal)
    if (canaryPid !== null) try { process.kill(-canaryPid, "SIGKILL") } catch {}
    process.removeAllListeners(signal)
    process.kill(process.pid, signal)
  })
}
try {
  const ready = await canaryReady()
  canaryPid = ready.pid
  if (canaryPid !== canary.pid || !groupAlive(canaryPid) || !alive(canaryPid) || !alive(ready.child)) {
    throw new Error(`isolation canary is not a live detached process group: ${JSON.stringify(ready)}`)
  }
  const files = readdirSync(join(root, "test")).filter((name) => name.endsWith(".test.ts")).sort()
  testChild = spawn(process.execPath, ["--import", "./.dev/lib/node_modules/tsx/dist/loader.mjs", "--test", "--test-timeout=180000", ...files.map((name) => join("test", name))], {
    cwd: root, env: { ...process.env, TSX_TSCONFIG_PATH: "tsconfig.tsx.json", USR_ADMISSION: "off" }, stdio: "inherit",
  })
  const status = await new Promise((resolve, reject) => {
    testChild.once("error", reject)
    testChild.once("close", (code, signal) => resolve(code ?? (signal === null ? 1 : 1)))
  })
  if (exit !== null || !alive(canaryPid) || !alive(ready.child) || !groupAlive(canaryPid)) {
    failure = `unrelated detached process group pid=${canaryPid} pgid=${canaryPid} died during npm test: canary=${JSON.stringify(exit)}`
  }
  if (status !== 0) process.exitCode = status
} catch (error) {
  failure = error instanceof Error ? error.message : String(error)
  process.exitCode = 1
} finally {
  if (canaryPid !== null) await stopCanary(canaryPid)
}
if (failure !== null) {
  process.stderr.write("suite isolation check failed: " + failure + "\n")
  process.exitCode = 1
}
