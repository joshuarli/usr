import test, { after } from "node:test"
import assert from "node:assert/strict"
import { spawn, spawnSync, type ChildProcess } from "node:child_process"
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { once } from "node:events"
import { join } from "node:path"
import { fileURLToPath } from "node:url"
import { processActivity } from "../src/inspect.ts"
import { questionsForRun, questionsForSession, replyToQuestion, sessionRunId, supervisorTempRoot } from "../src/pi-supervisor.ts"
import { writeAdmission as recordAdmission } from "../src/pi-supervisor.ts"

const scratch = fileURLToPath(new URL("../../../.work/tmp/", import.meta.url))
const children: ChildProcess[] = []
const roots: string[] = []

function temp(prefix: string): string {
  mkdirSync(scratch, { recursive: true })
  const root = mkdtempSync(join(scratch, prefix))
  roots.push(root)
  return root
}

after(() => {
  for (const child of children) child.kill()
  for (const root of roots) rmSync(root, { recursive: true, force: true })
})

function sessionFixture() {
  const root = temp("pi-supervisor-")
  const state = join(root, "state")
  const runId = "run_0123456789abcdef"
  const sessionId = "ses_0123456789abcdef0123456789abcdef"
  const output = join(state, "worker.result.json")
  mkdirSync(state, { recursive: true })
  writeFileSync(join(state, sessionId + ".pi.json"), JSON.stringify({ run: { pid: 123, output, errors: output + ".stderr" } }))
  recordAdmission(output, runId, null)
  const channel = join(supervisorTempRoot({ PI_SUBAGENTS_TEMP_ROOT: root }), "supervisor-channels", runId + "-worker-0")
  mkdirSync(join(channel, "requests"), { recursive: true })
  mkdirSync(join(channel, "replies"), { recursive: true })
  return { root, state, runId, sessionId, channel }
}

function request(channel: string, id: string, overrides: Record<string, unknown> = {}) {
  writeFileSync(join(channel, "requests", id + ".json"), JSON.stringify({
    type: "subagent.supervisor.request", id, createdAt: Date.now(), expiresAt: Date.now() + 60_000,
    reason: "need_decision", message: "Choose the migration order.", expectsReply: true, ...overrides,
  }))
}

test("a Pi session exposes its pending supervisor question and accepts exactly one reply", () => {
  const f = sessionFixture()
  const questionId = "5f0d3b3e-5f9a-4d8d-8a3e-1f4a8b5c9d01"
  request(f.channel, questionId)
  const questions = questionsForSession(f.state, f.sessionId, f.root)
  assert.deepEqual(questions.map(question => [question.id, question.reason, question.body]),
    [[questionId, "need_decision", "Choose the migration order."]])
  assert.equal(sessionRunId(f.state, f.sessionId), f.runId)

  const receipt = replyToQuestion(f.state, f.sessionId, questionId, "Apply after the schema change.", f.root)
  assert.equal(receipt.question_id, questionId)
  const reply = JSON.parse(readFileSync(join(f.channel, "replies", questionId + ".json"), "utf8"))
  assert.equal(reply.type, "subagent.supervisor.reply")
  assert.equal(reply.requestId, questionId)
  assert.equal(reply.message, "Apply after the schema change.")
  assert.deepEqual(questionsForSession(f.state, f.sessionId, f.root), [])
  assert.throws(() => replyToQuestion(f.state, f.sessionId, questionId, "again", f.root), /No pending question/)
})

test("expired and non-blocking requests are not reported", () => {
  const f = sessionFixture()
  request(f.channel, "expired-question", { expiresAt: Date.now() - 1 })
  request(f.channel, "progress-question", { reason: "progress_update", expectsReply: false })
  assert.deepEqual(questionsForSession(f.state, f.sessionId, f.root), [])
})

test("an older run without admission identity reports no questions", () => {
  const f = sessionFixture()
  writeFileSync(join(f.state, f.sessionId + ".pi.json"), JSON.stringify({ run: { pid: 123, output: join(f.state, "missing.result.json") } }))
  assert.equal(sessionRunId(f.state, f.sessionId), null)
  assert.deepEqual(questionsForSession(f.state, f.sessionId, f.root), [])
  assert.deepEqual(questionsForRun(f.runId, f.root), [])
})

test("an exited descendant that nothing has reaped is not a running tool", async () => {
  const child = spawn("sh", ["-c", "sleep 0.2 & exec sleep 30"], { stdio: "ignore" })
  children.push(child)
  // macOS ps names every zombie <defunct>, so the parent's own exec into sleep shows that its child was already forked.
  const unreaped = () => {
    const rows = spawnSync("ps", ["-axo", "pid=,ppid=,stat=,comm="], { encoding: "utf8" }).stdout.split("\n").map(line => line.trim().split(/\s+/))
    const descendants = rows.filter(([, ppid]) => Number(ppid) === child.pid)
    return rows.some(([pid, , , command]) => Number(pid) === child.pid && command?.includes("sleep")) &&
      descendants.length > 0 && descendants.every(([, , state]) => state?.startsWith("Z"))
  }
  for (const deadline = Date.now() + 5000; !unreaped() && Date.now() < deadline;)
    await new Promise(resolve => setTimeout(resolve, 20))
  assert.ok(unreaped())
  assert.equal(processActivity(child.pid), null)
})

test("a tool is reported although listing the processes takes over a second", () => {
  const child = spawn("sh", ["-c", "sleep 30 & wait; :"], { stdio: "ignore" })
  children.push(child)
  const root = temp("slow-ps-"), path = process.env.PATH
  try {
    const ps = spawnSync("sh", ["-c", "command -v ps"], { encoding: "utf8" }).stdout.trim()
    writeFileSync(join(root, "ps"), "#!/bin/sh\nsleep 1.2\nexec " + ps + " \"$@\"\n", { mode: 0o755 })
    process.env.PATH = root + ":" + path
    assert.match(processActivity(child.pid)?.command ?? "", /sleep 30/)
  } finally { process.env.PATH = path }
})

test("a live descendant is reported as a running tool with its age", async () => {
  const child = spawn("sh", ["-c", "sleep 30 & wait; :"], { stdio: "ignore" })
  children.push(child)
  let activity = processActivity(child.pid)
  for (const deadline = Date.now() + 5000; !activity?.command.includes("sleep 30") && Date.now() < deadline; activity = processActivity(child.pid))
    await new Promise(resolve => setTimeout(resolve, 20))
  assert.ok(activity)
  assert.match(activity.command, /sleep 30/)
  assert.ok(activity.running_ms >= 0)
  child.kill()
  await once(child, "exit")
  assert.equal(processActivity(child.pid), null)
})
