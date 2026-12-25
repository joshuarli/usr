import test from "node:test"
import assert from "node:assert/strict"
import { mkdtempSync, mkdirSync, readFileSync, rmSync, realpathSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { codexResult, codexSession } from "../src/codex.ts"
import { startCodex } from "./harness-fixtures.ts"
import type { LaunchRequest } from "../src/launch.ts"

const delay = () => new Promise((resolve) => setTimeout(resolve, 10))
const WRITE = { kind: "write" } as const
const luna = { model: "gpt-6-luna", effort: "high" } as const
const workerPin = { model: "gpt-6.1-terra", effort: "high" } as const
function request(root: string, overrides: Partial<LaunchRequest> = {}): LaunchRequest {
  return { directory: root, logDirectory: root, prompt: "do work", selection: workerPin, access: WRITE, ...overrides }
}

test("Codex captures the thread and completed turn and resumes with the same model", async () => {
  const root = mkdtempSync(join(tmpdir(), "codex-worker-")), bin = join(root, "bin")
  mkdirSync(bin)
  const oldPath = process.env.PATH, args = join(root, "args")
  try {
    writeFileSync(join(bin, "codex"), '#!/bin/sh\nprintf "%s\\n" "$@" >> ' + JSON.stringify(args) +
      '\nprintf \'{"type":"thread.started","thread_id":"thread-1"}\\n{"type":"item.completed","item":{"type":"agent_message","text":"proof"}}\\n{"type":"turn.completed","usage":{"input_tokens":3}}\\n\'\n', { mode: 0o755 })
    process.env.PATH = bin + ":" + oldPath
    const run = startCodex(request(root))
    let result = codexResult(run)
    for (let i = 0; i < 200 && result.state === "running"; i++) { await delay(); result = codexResult(run) }
    assert.equal(result.state, "succeeded")
    assert.equal(result.result?.finalText, "proof")
    assert.equal(codexSession(run), "thread-1")
    const next = startCodex(request(root, { prompt: "correction", resume: "thread-1" }))
    for (let i = 0; i < 200 && codexResult(next).state === "running"; i++) await delay()
    assert.match(readFileSync(args, "utf8"), /resume\nthread-1\ncorrection/)
    assert.doesNotMatch(readFileSync(args, "utf8"), /--ignore-user-config/)
    assert.match(readFileSync(args, "utf8"), /--enable\ngoals\n-c\nagents\.enabled=false\n--disable\nmulti_agent/)
    assert.match(readFileSync(args, "utf8"), /--sandbox\ndanger-full-access/)
    assert.doesNotMatch(readFileSync(args, "utf8"), /workspace-write|network_access/)
    const admittedPin = { model: "fixture-historical-codex", effort: "high" } as const
    const retained = startCodex(request(root, { prompt: "retain pin", resume: "thread-1", selection: admittedPin }))
    for (let i = 0; i < 200 && codexResult(retained).state === "running"; i++) await delay()
    assert.equal(codexResult(retained).state, "succeeded")
    assert.match(readFileSync(args, "utf8"), /model_reasoning_effort="high"[\s\S]*--model\nfixture-historical-codex\nresume\nthread-1\nretain pin/)
  } finally { process.env.PATH = oldPath; rmSync(root, { recursive: true, force: true }) }
})

test("Codex refuses a forbidden family and a read-only run is unsandboxed but has no execution tools", async () => {
  for (const model of ["gemini-4-carbon-xhigh", "google/gemini-4-carbon-high", "openai/gpt-6.1-astra-xhigh", "gpt-6.2-astra-high"]) {
    assert.throws(() => startCodex(request("/absent", { selection: { model, effort: "high" } })), /Prohibited Codex model/)
  }
  const root = mkdtempSync(join(tmpdir(), "codex-readonly-")), bin = join(root, "bin"), args = join(root, "args")
  mkdirSync(bin)
  const oldPath = process.env.PATH
  try {
    writeFileSync(join(bin, "codex"), '#!/bin/sh\nprintf "%s\\n" "$@" >> ' + JSON.stringify(args) + '\n', { mode: 0o755 })
    process.env.PATH = bin + ":" + oldPath
    const run = startCodex(request(root, { access: { kind: "read-only" } }))
    for (let i = 0; i < 200 && codexResult(run).state === "running"; i++) await delay()
    const recorded = readFileSync(args, "utf8")
    assert.match(recorded, /--sandbox\ndanger-full-access/)
    assert.match(recorded, /--ignore-user-config/)
    assert.doesNotMatch(recorded, /--enable\ngoals/)
    for (const feature of ["shell_tool", "unified_exec", "computer_use", "browser_use", "in_app_browser"])
      assert.match(recorded, new RegExp("--disable\n" + feature + "\n"), feature)
    assert.doesNotMatch(recorded, /--disable\ncode_mode_host\n/)
  } finally { process.env.PATH = oldPath; rmSync(root, { recursive: true, force: true }) }
})

test("a refusal streamed as error then turn.failed is a failed run carrying the refusal text", async () => {
  const root = mkdtempSync(join(tmpdir(), "codex-refusal-")), bin = join(root, "bin")
  mkdirSync(bin)
  const oldPath = process.env.PATH
  const refusal = "This content was flagged for possible cybersecurity risk. You're approved for Daybreak Blue, but this request needs additional verification"
  try {
    const events = [
      { type: "thread.started", thread_id: "thread-refused" },
      { type: "error", message: refusal },
      { type: "turn.failed", error: { message: refusal } },
    ]
    writeFileSync(join(bin, "codex"), "#!/bin/sh\ncat <<'EVENTS'\n" + events.map((event) => JSON.stringify(event)).join("\n") + "\nEVENTS\nexit 1\n", { mode: 0o755 })
    process.env.PATH = bin + ":" + oldPath
    const run = startCodex(request(root))
    let result = codexResult(run)
    for (let i = 0; i < 200 && result.state === "running"; i++) { await delay(); result = codexResult(run) }
    assert.equal(result.state, "failed")
    assert.equal(result.result?.subtype, "error")
    assert.equal(result.result?.sessionId, "thread-refused")
    assert.match(JSON.stringify(result.result?.error), /flagged for possible cybersecurity risk/)
  } finally { process.env.PATH = oldPath; rmSync(root, { recursive: true, force: true }) }
})

test("an unreceipted exit is interrupted, never a provider failure", () => {
  const root = mkdtempSync(join(tmpdir(), "codex-lost-"))
  try {
    const output = join(root, "out"), errors = join(root, "err")
    writeFileSync(output, '{"type":"thread.started","thread_id":"thread-1"}\n')
    writeFileSync(errors, "429 quota")
    assert.equal(codexResult({ pid: 2 ** 22 + 1, output, errors, started_at: "now" }).state, "interrupted")
  } finally { rmSync(root, { recursive: true, force: true }) }
})

test("a silent Codex exit fails with its recorded wait status instead of interrupting", async () => {
  const stream = (lines: object[]) => "#!/bin/sh\nprintf '%s\\n' " + lines.map((line) => "'" + JSON.stringify(line) + "'").join(" ") + "\n"
  const cases = [
    { script: stream([{ type: "thread.started", thread_id: "thread-silent" },
      { type: "item.completed", item: { type: "agent_message", text: "working" } }]) + "exit 0\n",
      pattern: /Codex exited with status 0 without a terminal event/, sessionId: "thread-silent" },
    ...[["kill -ABRT $$", 134], ["exit 1", 1], ["exit 255", 255]].map(([end, status]) => (
      { script: stream([{ type: "thread.started", thread_id: "thread-crash" }]) + end + "\n",
        pattern: new RegExp("Codex exited with status " + status + " without a terminal event"), sessionId: "thread-crash" })),
  ]
  for (const item of cases) {
    const root = mkdtempSync(join(tmpdir(), "codex-silent-")), bin = join(root, "bin")
    mkdirSync(bin)
    const oldPath = process.env.PATH
    try {
      writeFileSync(join(bin, "codex"), item.script, { mode: 0o755 })
      process.env.PATH = bin + ":" + oldPath
      const run = startCodex(request(root))
      let result = codexResult(run)
      for (let i = 0; i < 200 && result.state === "running"; i++) { await delay(); result = codexResult(run) }
      assert.equal(result.state, "failed")
      assert.equal(result.result?.sessionId, item.sessionId)
      assert.match(String(result.result?.error), item.pattern)
      assert.match(readFileSync(run.output + ".exit.json", "utf8"), new RegExp('"pid":' + run.pid))
    } finally { process.env.PATH = oldPath; rmSync(root, { recursive: true, force: true }) }
  }
})

test("a Codex ended by a hangup, interrupt, kill or termination is interrupted, whoever sent it", async () => {
  for (const end of ["kill -HUP $$", "kill -INT $$", "kill -KILL $$", "kill -TERM $$", "exit 137"]) {
    const root = mkdtempSync(join(tmpdir(), "codex-stopped-")), bin = join(root, "bin")
    mkdirSync(bin)
    const oldPath = process.env.PATH
    try {
      writeFileSync(join(bin, "codex"), "#!/bin/sh\nprintf '%s\\n' '" + JSON.stringify({ type: "thread.started", thread_id: "thread-stopped" }) + "'\n" + end + "\n", { mode: 0o755 })
      process.env.PATH = bin + ":" + oldPath
      const run = startCodex(request(root))
      let result = codexResult(run)
      for (let i = 0; i < 200 && result.state === "running"; i++) { await delay(); result = codexResult(run) }
      assert.equal(result.state, "interrupted", end)
      assert.equal(result.result, null)
      assert.match(readFileSync(run.output + ".exit.json", "utf8"), /"code":(129|130|137|143)/)
    } finally { process.env.PATH = oldPath; rmSync(root, { recursive: true, force: true }) }
  }
})

test("scout exposes only read-only file tools and bounds file reads", async () => {
  const { spawn } = await import("node:child_process")
  const root = mkdtempSync(join(tmpdir(), "codex-scout-"))
  writeFileSync(join(root, "fixture"), "first\nneedle\n")
  const child = spawn(process.execPath, ["--experimental-strip-types", "src/codex-scout.ts"], { cwd: process.cwd(), stdio: ["pipe", "pipe", "pipe"] })
  try {
    const requests = [
      { jsonrpc: "2.0", id: 1, method: "tools/list" },
      { jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "read_file", arguments: { path: join(root, "fixture") } } },
      { jsonrpc: "2.0", id: 3, method: "tools/call", params: { name: "search_files", arguments: { pattern: "needle", path: join(root, "fixture") } } },
      { jsonrpc: "2.0", id: 4, method: "tools/call", params: { name: "read_file", arguments: { path: root } } },
      { jsonrpc: "2.0", id: 5, method: "tools/call", params: { name: "shell", arguments: {} } },
    ]
    let output = ""
    child.stdout.setEncoding("utf8")
    child.stdout.on("data", (chunk: string) => { output += chunk })
    child.stdin.end(requests.map((request) => JSON.stringify(request)).join("\n") + "\n")
    await new Promise<void>((resolve, reject) => { child.on("error", reject); child.on("close", () => resolve()) })
    const responses = output.trim().split("\n").map((line) => JSON.parse(line))
    assert.deepEqual(responses[0].result.tools.map((tool: { name: string }) => tool.name), ["read_file", "search_files", "list_files"])
    assert.ok(responses[0].result.tools.every((tool: { annotations: { readOnlyHint: boolean } }) => tool.annotations.readOnlyHint))
    assert.match(responses[1].result.content[0].text, /first\nneedle/)
    assert.match(responses[2].result.content[0].text, /2:needle/)
    assert.equal(responses[3].result.isError, true)
    assert.equal(responses[4].result.isError, true)
  } finally { child.kill(); rmSync(root, { recursive: true, force: true }) }
})

test("cancel signals a CLI-started codex worker after identity check (USR-79)", async () => {
  const { cancelCodex } = await import("../src/codex.ts")
  const { processStartTime } = await import("../src/process-run.ts")
  const { spawn } = await import("node:child_process")
  const root = realpathSync(mkdtempSync(join(tmpdir(), "codex-cli-cancel-"))), bin = join(root, "bin"), ready = join(root, "ready")
  mkdirSync(bin)
  const oldPath = process.env.PATH
  let pid = 0
  try {
    writeFileSync(join(bin, "codex"), '#!/bin/sh\nsleep 30 &\nprintf "%s" "$!" > ' + JSON.stringify(ready) + '\nwait\n', { mode: 0o755 })
    process.env.PATH = bin + ":" + oldPath
    // A CLI-started worker: spawned outside this bridge's child registry, like `subagent-bridge start`.
    const child = spawn("codex", ["exec", "--json", "prompt"], { cwd: root, detached: true, stdio: "ignore" })
    pid = child.pid!
    const { existsSync } = await import("node:fs")
    for (let i = 0; i < 200 && !existsSync(ready); i++) await delay()
    assert.ok(existsSync(ready))
    const run = { pid, output: join(root, "out"), errors: join(root, "err"),
      started_at: new Date().toISOString(), proc_start: processStartTime(pid) }
    assert.equal(cancelCodex(run, root), true)
    let alive = true
    for (let i = 0; i < 300 && alive; i++) {
      await delay()
      try { process.kill(-pid, 0) } catch (error) {
        if ((error as NodeJS.ErrnoException).code === "ESRCH") alive = false; else throw error
      }
    }
    assert.equal(alive, false, "CLI-started codex process group survives cancellation")
  } finally {
    if (pid) { try { process.kill(-pid, "SIGKILL") } catch {} }
    process.env.PATH = oldPath
    rmSync(root, { recursive: true, force: true })
  }
})

test("cancelling an owned Codex run terminates its process group", async () => {
  const { cancelCodex } = await import("../src/codex.ts")
  const root = mkdtempSync(join(tmpdir(), "codex-cancel-")), bin = join(root, "bin"), ready = join(root, "ready")
  mkdirSync(bin)
  const oldPath = process.env.PATH
  try {
    writeFileSync(join(bin, "codex"), '#!/bin/sh\nsleep 30 &\nprintf "%s" "$!" > ' + JSON.stringify(ready) + '\nwait\n', { mode: 0o755 })
    process.env.PATH = bin + ":" + oldPath
    const run = startCodex(request(root, { selection: luna }))
    const { existsSync } = await import("node:fs")
    for (let i = 0; i < 200 && !existsSync(ready); i++) await delay()
    assert.ok(existsSync(ready))
    assert.equal(cancelCodex(run), true)
    let state = codexResult(run).state
    for (let i = 0; i < 200 && state === "running"; i++) { await delay(); state = codexResult(run).state }
    assert.equal(state, "interrupted")
  } finally { process.env.PATH = oldPath; rmSync(root, { recursive: true, force: true }) }
})
