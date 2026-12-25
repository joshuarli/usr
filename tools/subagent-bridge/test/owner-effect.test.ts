import { piAdapter } from "./harness-fixtures.ts"
import test from "node:test"
import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join } from "node:path"
import type { PiPort } from "../src/bridge.ts"
import type { CommandRun } from "../src/process-run.ts"
import { readStateDir, stateDir } from "../src/git.ts"
import { hybridOwnerOps, makeHybridBridge } from "./harness-fixtures.ts"
import { runOwnerEffect, type OwnerEffect } from "../src/owner-effect.ts"
import { ROOT_PLANS } from "../src/policy.ts"
import { ADMITTING_PARENT_ENV } from "../src/session.ts"
import { worktreeLeasePath } from "../src/worktree-lease.ts"

let repoCounter = 0

function scopeFor(repo: string) {
  return {
    base_revision: execFileSync("git", ["-C", repo, "rev-parse", "HEAD"], { encoding: "utf8" }).trim(),
    writable_paths: ["tracked.txt"],
    acceptance_proof: "node -e 0",
    attempt_limit: 2,
    stop_on: "done",
  }
}

function makeRepo(parent: string): string {
  repoCounter++
  const mainDir = mkdtempSync(join(parent, `main-${repoCounter}-`))
  execFileSync("git", ["init", "-q", "-b", "main", mainDir])
  execFileSync("git", ["-C", mainDir, "config", "user.email", "test@example.com"])
  execFileSync("git", ["-C", mainDir, "config", "user.name", "Test"])
  writeFileSync(join(mainDir, ".gitignore"), ".work/\n")
  writeFileSync(join(mainDir, "tracked.txt"), "base\n")
  execFileSync("git", ["-C", mainDir, "add", ".gitignore", "tracked.txt"])
  execFileSync("git", ["-C", mainDir, "commit", "-q", "-m", "init"])
  const wtDir = join(mainDir, ".work", "wt", `lane-${repoCounter}`)
  mkdirSync(dirname(wtDir), { recursive: true })
  execFileSync("git", ["-C", mainDir, "worktree", "add", "-q", "-b", `wt-${repoCounter}`, wtDir])
  return realpathSync(wtDir)
}

function makeScratch(t: test.TestContext): string {
  const scratch = mkdtempSync(join(realpathSync(tmpdir()), "usr-owner-test-"))
  t.after(() => rmSync(scratch, { recursive: true, force: true }))
  return scratch
}

type FakeCmdBehavior = {
  state: "running" | "succeeded" | "failed" | "cancelled" | "interrupted" | "turn_limit"
  error?: string
  sessionId?: string
  cancelReturns?: boolean
  statusThrows?: string
  onCancel?: () => void
  onStart?: () => void
}

function makeFakeCommand(initial?: Partial<FakeCmdBehavior>) {
  const behavior: FakeCmdBehavior = {
    state: "running",
    sessionId: "codex_ses_1",
    cancelReturns: true,
    ...initial,
  }
  let starts = 0
  let cancels = 0
  let runSeq = 0
  const runner: NonNullable<Parameters<typeof makeHybridBridge>[1]> = {
    available: () => true,
    start: (input) => {
      starts++
      runSeq++
      behavior.onStart?.()
      mkdirSync(input.logDirectory, { recursive: true })
      const output = join(input.logDirectory, `codex-out-${runSeq}.jsonl`)
      const errors = join(input.logDirectory, `codex-err-${runSeq}.log`)
      const sid = behavior.sessionId ?? `codex_ses_${runSeq}`
      writeFileSync(
        output,
        JSON.stringify({ type: "thread.started", thread_id: sid }) + "\n",
      )
      writeFileSync(errors, "")
      return {
        pid: 40000 + runSeq,
        output,
        errors,
        started_at: `2026-11-15T00:00:0${runSeq}Z`,
      }
    },
    status: (_run: CommandRun) => {
      if (behavior.statusThrows) throw new Error(behavior.statusThrows)
      if (behavior.state === "running") {
        return { state: "running" as const, result: null, stderr: null }
      }
      if (behavior.state === "succeeded") {
        return {
          state: "succeeded" as const,
          stderr: null,
          result: {
            subtype: "success",
            finalText: "done\nACCEPTANCE: met",
            sessionId: behavior.sessionId,
            error: undefined,
            usage: null,
          },
        }
      }
      if (behavior.state === "failed") {
        const err = behavior.error ?? "failed"
        return {
          state: "failed" as const,
          stderr: err,
          result: {
            subtype: "error" as const,
            finalText: "",
            sessionId: behavior.sessionId,
            error: err,
            usage: null,
          },
        }
      }
      if (behavior.state === "turn_limit") {
        return {
          state: "turn_limit" as const,
          stderr: "Turn limit reached",
          result: {
            subtype: "max_turns" as const,
            finalText: "partial",
            sessionId: behavior.sessionId,
            error: "Turn limit reached",
            usage: null,
          },
        }
      }
      return {
        state: behavior.state,
        stderr: behavior.error ?? null,
        result: behavior.sessionId
          ? { subtype: "error" as const, finalText: "", sessionId: behavior.sessionId, error: behavior.error, usage: null }
          : null,
      }
    },
    cancel: () => {
      cancels++
      behavior.onCancel?.()
      if (behavior.cancelReturns !== false && behavior.state === "running") {
        behavior.state = "cancelled"
      }
      return behavior.cancelReturns !== false
    },
    session: (_run: CommandRun) => behavior.sessionId ?? `codex_ses_${runSeq}`,
  }
  return {
    behavior,
    runner,
    counts: () => ({ starts, cancels }),
  }
}

function makeFakePiPort(initialState: "running" | "completed" = "running") {
  let outcome: "running" | "completed" | "cancelled" | "failed" = initialState
  let sessionCounter = 0
  let steerCalls = 0
  let cancelCalls = 0
  let resumeCalls = 0
  let steerReceipt: Record<string, unknown> = { accepted: true, delivery_status: "delivered" }
  const sessions = new Map<string, { id: string; cwd: string; model: { id: string; providerID: string; variant?: string } }>()

  const workerPlan = ROOT_PLANS.worker
  if (workerPlan.kind !== "codex-last") throw new Error("Expected codex-last plan for worker")

  const port: PiPort = {
    async models() {
      return workerPlan.pi.map((m) => ({
        id: m.id,
        providerID: m.providerID,
        variants: m.variant ? [{ id: m.variant }] : undefined,
        enabled: true,
      }))
    },
    async create(input) {
      sessionCounter++
      const id = "ses_" + String(sessionCounter).padStart(32, "0")
      sessions.set(id, { id, model: input.model, cwd: input.cwd })
      return { id }
    },
    async prompt() {
      if (outcome !== "running") resumeCalls++
      outcome = "running"
    },
    async get({ sessionID }) {
      const stored = sessions.get(sessionID)
      return {
        id: sessionID,
        model: stored?.model ?? workerPlan.pi[0],
        cwd: stored?.cwd ?? "",
        outcome,
        error: null,
        tokens: null,
      }
    },
    async active() {
      return outcome === "running" ? [...sessions.keys()] : []
    },
    async inbox() { return 0 },
    async messages() {
      return { text: outcome === "completed" ? "done\nACCEPTANCE: met" : null, error: null }
    },
    async interrupt() {
      cancelCalls++
      const wasRunning = outcome === "running"
      if (wasRunning) outcome = "cancelled"
      return { interrupted: wasRunning }
    },
    async steer() {
      steerCalls++
      return { request_id: "req-" + steerCalls, ...steerReceipt }
    },
  }

  return {
    port,
    setOutcome(next: "running" | "completed" | "cancelled" | "failed") { outcome = next },
    setSteerReceipt(next: Record<string, unknown>) { steerReceipt = next },
    counts: () => ({ steerCalls, cancelCalls, resumeCalls }),
  }
}

/** Runs one owner command on the only session of a lane and returns its receipt with the lines it journaled. */
async function command(bridge: ReturnType<typeof makeHybridBridge>, cwd: string, job_id: string, method: OwnerEffect["method"], command_id: string, text: string | null = null) {
  const ops = hybridOwnerOps(bridge)
  assert.ok(ops)
  const journal = join(stateDir(cwd), command_id + ".jsonl")
  const receipt = await runOwnerEffect(ops, { method, cwd, job_id, text, journal, admitted: { command_id, phase: "admitted" } })
  return { receipt, journaled: existsSync(journal) ? readFileSync(journal, "utf8").trim().split("\n").map(line => JSON.parse(line)) : [] }
}

test("an accepted steer is journaled once, before it stops the worker", async (t) => {
  const repo = makeRepo(makeScratch(t))
  const journal = join(stateDir(repo), "steer.jsonl")
  let journaledBeforeCancel = false
  const cmd = makeFakeCommand({
    onStart: () => { cmd.behavior.state = "running" },
    onCancel: () => { journaledBeforeCancel = existsSync(journal) },
  })
  const bridge = makeHybridBridge(piAdapter(makeFakePiPort().port), cmd.runner)
  const started = await bridge.start(repo, "job", "worker", scopeFor(repo), "task")
  const steered = await command(bridge, repo, started.session_id, "steer", "steer", "steer proc")
  assert.deepEqual(steered.receipt, { receipt: "accepted", command_id: "steer" })
  assert.equal(journaledBeforeCancel, true)
  assert.equal(steered.journaled.length, 1)
  const { recorded_at, ...admitted } = steered.journaled[0]
  assert.deepEqual(admitted, { command_id: "steer", phase: "admitted" })
  assert.equal(new Date(recorded_at).toISOString(), recorded_at)
  assert.deepEqual(cmd.counts(), { starts: 2, cancels: 1 })
})

test("a start records the declared admitting parent and refuses a malformed one before taking a lease", async (t) => {
  const scratch = makeScratch(t)
  const declaredRepo = makeRepo(scratch), undeclaredRepo = makeRepo(scratch), malformedRepo = makeRepo(scratch)
  const cmd = makeFakeCommand()
  const bridge = makeHybridBridge(piAdapter(makeFakePiPort().port), cmd.runner)
  const previous = process.env[ADMITTING_PARENT_ENV]
  t.after(() => { if (previous === undefined) delete process.env[ADMITTING_PARENT_ENV]; else process.env[ADMITTING_PARENT_ENV] = previous })
  const parent = "claude:7f3c2a90-1b4d-4e8f-9a6b-0c1d2e3f4a5b"

  process.env[ADMITTING_PARENT_ENV] = parent
  const declared = await bridge.start(declaredRepo, "job-parent", "worker", scopeFor(declaredRepo), "task parent")
  delete process.env[ADMITTING_PARENT_ENV]
  const undeclared = await bridge.start(undeclaredRepo, "job-orphan", "worker", scopeFor(undeclaredRepo), "task orphan")
  process.env[ADMITTING_PARENT_ENV] = "two\nlines"
  await assert.rejects(bridge.start(malformedRepo, "job-bad", "worker", scopeFor(malformedRepo), "task bad"), new RegExp(ADMITTING_PARENT_ENV))
  assert.equal(cmd.counts().starts, 2)
  assert.equal(existsSync(worktreeLeasePath(stateDir(malformedRepo), malformedRepo)), false)

  const rawRecord = (repo: string, id: string) => JSON.parse(readFileSync(join(readStateDir(repo), `${id}.json`), "utf8"))
  assert.equal(rawRecord(declaredRepo, declared.session_id).admitting_parent, parent)
  assert.equal(Object.hasOwn(rawRecord(undeclaredRepo, undeclared.session_id), "admitting_parent"), false)
})

test("a refused owner command gives its reason and journals nothing", async (t) => {
  const repo = makeRepo(makeScratch(t))
  const cmd = makeFakeCommand()
  const bridge = makeHybridBridge(piAdapter(makeFakePiPort().port), cmd.runner)
  const { session_id } = await bridge.start(repo, "job", "worker", scopeFor(repo), "task")
  const refused = async (method: OwnerEffect["method"], id: string, reason: string) => {
    assert.deepEqual(await command(bridge, repo, session_id, method, id, "text"), { receipt: { receipt: "rejected", reason }, journaled: [] })
  }

  await refused("resume", "res-while-running", "already-running")
  cmd.behavior.state = "succeeded"
  await refused("steer", "steer-finished", "not-running")
  await refused("interrupt", "int-finished", "not-running")
  cmd.behavior.onStart = () => { cmd.behavior.state = "running" }
  const resumed = await command(bridge, repo, session_id, "resume", "res-finished", "apply fix")
  assert.deepEqual(resumed.receipt, { receipt: "accepted", command_id: "res-finished" })
  assert.equal(resumed.journaled.length, 1)
  cmd.behavior.state = "succeeded"
  await refused("resume", "res-limit", "attempt-limit")
  assert.deepEqual(cmd.counts(), { starts: 2, cancels: 0 })
})

test("interrupting blocked partial work is not-running and keeps the lease and session files", async (t) => {
  const repo = makeRepo(makeScratch(t))
  const cmd = makeFakeCommand()
  const bridge = makeHybridBridge(piAdapter(makeFakePiPort().port), cmd.runner)
  const { session_id } = await bridge.start(repo, "job", "worker", scopeFor(repo), "task")
  writeFileSync(join(repo, "tracked.txt"), "partial edit\n")
  cmd.behavior.state = "failed"
  cmd.behavior.error = "Rate limit exhausted (429)"
  const files = [join(worktreeLeasePath(readStateDir(repo), repo), "owner.json"), join(readStateDir(repo), `${session_id}.json`)]
  const before = files.map(file => readFileSync(file, "utf8"))

  const interrupted = await command(bridge, repo, session_id, "interrupt", "int-blocked")
  assert.deepEqual(interrupted, { receipt: { receipt: "rejected", reason: "not-running" }, journaled: [] })
  assert.deepEqual(files.map(file => readFileSync(file, "utf8")), before)
  assert.equal(cmd.counts().cancels, 0)
})

test("a failure after admission is uncertain, and an interrupt reports an unexpected failure before it", async (t) => {
  const repo = makeRepo(makeScratch(t))
  const cmd = makeFakeCommand({ onCancel: () => { throw new Error("cancel backend exploded") } })
  const bridge = makeHybridBridge(piAdapter(makeFakePiPort().port), cmd.runner)
  const { session_id } = await bridge.start(repo, "job", "worker", scopeFor(repo), "task")

  const lost = await command(bridge, repo, session_id, "interrupt", "int-lost")
  assert.deepEqual(lost.receipt, { receipt: "uncertain", command_id: "int-lost" })
  assert.equal(lost.journaled.length, 1)
  cmd.behavior.statusThrows = "status backend exploded"
  const { receipt, journaled } = await command(bridge, repo, session_id, "interrupt", "int-unexpected")
  assert.equal(receipt.receipt, "rejected")
  assert.match(receipt.receipt === "rejected" ? receipt.reason : "", /^failed: status backend exploded/)
  assert.deepEqual(journaled, [])
  assert.equal(cmd.counts().cancels, 1)
})
