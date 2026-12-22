import { piAdapter } from "./harness-fixtures.ts"
import test, { after } from "node:test"
import assert from "node:assert/strict"
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { makeWorkerBridge } from "./harness-fixtures.ts"
import { processStartTime } from "../src/process-run.ts"
import { makeHybridBridge } from "./harness-fixtures.ts"
import { fallbackNotice, inspectSession, inspectStored, type Snapshot } from "../src/inspect.ts"
import { ROOT_PLANS, type PiSelection } from "../src/policy.ts"
import type { Session } from "../src/session.ts"
import { usageRecord } from "../src/usage-record.ts"
import { optionalPiAdapter } from "../src/optional-pi.ts"
import { activeWorktreeOwner, claimWorktree, ensureWorktree } from "../src/worktree-lease.ts"
import {
  CODEX_PIN, PI_MODEL, PI_ID, Scratch, git, codexLane, codexResultLines, migrate, piSession, piSuccess, realDeps, runFor, sessionId, toolQueued,
  treeOf, unusedApi, writeLog, writePiChild, writeSession, type Repo,
} from "./worker-fixtures.ts"

const scratch = new Scratch()
after(() => scratch.close())

const receipt = codexResultLines("success", { finalText: "proof\nACCEPTANCE: met" })

async function inspectReadOnly(repo: Repo, id: string): Promise<Snapshot> {
  ensureWorktree(repo.directory, repo.cwd, id)
  const before = treeOf(repo.directory)
  const signals: unknown[] = []
  const kill = process.kill
  process.kill = ((pid: number, signal?: string | number) => {
    signals.push(signal ?? "SIGTERM")
    return kill.call(process, pid, signal)
  }) as typeof process.kill
  const snapshots: Snapshot[] = []
  try {
    for (let attempt = 0; attempt < 3; attempt++) snapshots.push(await inspectStored(repo.directory, id, realDeps(optionalPiAdapter())))
  } finally {
    process.kill = kill
  }
  assert.deepEqual(treeOf(repo.directory), before, "the state directory is byte-identical")
  assert.equal(activeWorktreeOwner(repo.directory, repo.cwd), id, "the lease is unchanged")
  assert.deepEqual(signals.filter((signal) => signal !== 0), [], "no process is signalled")
  assert.deepEqual(snapshots.map((snapshot) => snapshot.execution_state), Array(3).fill(snapshots[0]!.execution_state))
  return snapshots[0]!
}

test("a live Codex process with a terminal receipt is running", async () => {
  const repo = scratch.repo(), pid = scratch.alive()
  const run = runFor(repo, "lane-1", pid, { proc_start: processStartTime(pid) })
  writeLog(run.output, [toolQueued("Build"), receipt])
  const id = writeSession(repo, 1, { command_run: run })
  const snapshot = await inspectReadOnly(repo, id)
  assert.equal(snapshot.execution_state, "running")
  assert.equal(snapshot.last_assistant_text, null)
  assert.equal(snapshot.last_event, "shell_command: Build")
  assert.equal(snapshot.pid, pid)
})

test("inspection can omit live worktree scans and reads them after completion", async () => {
  const repo = scratch.repo(), pid = scratch.alive()
  const id = codexLane(repo, 91, pid, [receipt])
  const live = await inspectStored(repo.directory, id, realDeps(), { omitRunningWorktree: true })
  assert.equal(live.changed_paths, "unknown")
  assert.equal(live.head_on_lane, "unknown")
  await scratch.stop(pid)
  const done = await inspectStored(repo.directory, id, realDeps(), { omitRunningWorktree: true })
  assert.deepEqual(done.changed_paths, [])
})

test("a live Pi host with a terminal receipt is running", async () => {
  const repo = scratch.repo(), pid = scratch.alive()
  writePiChild(repo, pid, piSuccess())
  const id = piSession(repo, 2)
  const snapshot = await inspectReadOnly(repo, id)
  assert.equal(snapshot.execution_state, "running")
  assert.equal(snapshot.pid, pid)
  assert.equal(snapshot.last_event, "pi host log")
})

test("a reused PID with a different start identity is interrupted", async () => {
  const repo = scratch.repo(), pid = scratch.alive()
  const run = { pid, output: join(repo.directory, "reused.ndjson"), errors: join(repo.directory, "reused.stderr"),
    started_at: "2026-11-09T00:00:00.000Z", proc_start: "Thu Jan  1 00:00:00 1970" }
  writeLog(run.output, [toolQueued("Build")])
  const id = writeSession(repo, 3, { command_run: run })
  const snapshot = await inspectReadOnly(repo, id)
  assert.equal(snapshot.execution_state, "interrupted")
  assert.match(String(snapshot.error), /PID identity changed/)
})

test("a missing receipt after the executor exits is interrupted", async () => {
  const repo = scratch.repo()
  const id = codexLane(repo, 4, await scratch.gone(), [toolQueued("Build")])
  assert.equal((await inspectReadOnly(repo, id)).execution_state, "interrupted")
})

test("an interrupted Pi admission is blocked, never running or succeeded", async () => {
  for (const admitting of [false, true]) {
    const repo = scratch.repo()
    const id = writeSession(repo, 5, { execution: { kind: "transition", to: { executor: "pi", selection: PI_MODEL, ...(admitting ? { admitting: true } : {}) } } })
    const snapshot = await inspectReadOnly(repo, id)
    assert.equal(snapshot.execution_state, "blocked_admission", String(admitting))
    assert.match(String(snapshot.error), /Pi admission interrupted or uncertain/)
  }
})

test("a dead Pi host without a result is not succeeded", async () => {
  const repo = scratch.repo()
  writePiChild(repo, await scratch.gone())
  const id = piSession(repo, 6)
  const snapshot = await inspectReadOnly(repo, id)
  assert.equal(snapshot.execution_state, "unknown_or_interrupted")
  assert.notEqual(snapshot.execution_state, "succeeded")
  assert.equal(snapshot.acceptance_claim, "missing")
})

test("worker_cancel releases the lease of a run that ended without a receipt only when nothing can still edit", async () => {
  const repo = scratch.repo(), pid = scratch.alive(), id = piSession(repo, 32)
  const bridge = makeHybridBridge(optionalPiAdapter())
  ensureWorktree(repo.directory, repo.cwd, id)
  writePiChild(repo, pid)
  assert.equal((await bridge.status(repo.cwd, id)).state, "running")
  assert.notEqual((await bridge.cancel(repo.cwd, id)).released, true)
  assert.equal(activeWorktreeOwner(repo.directory, repo.cwd), id, "a live run keeps the lease")
  await scratch.stop(pid)
  assert.equal((await bridge.status(repo.cwd, id)).state, "unknown_or_interrupted")
  assert.equal(activeWorktreeOwner(repo.directory, repo.cwd), id, "observation alone keeps the lease")
  writeFileSync(join(repo.cwd, "stray.txt"), "partial")
  const dirty = await bridge.cancel(repo.cwd, id)
  assert.deepEqual([dirty.interrupted, dirty.released], [false, false])
  assert.match(dirty.note, /uncommitted changes/)
  assert.equal(activeWorktreeOwner(repo.directory, repo.cwd), id)
  git(repo.cwd, "add", "stray.txt")
  git(repo.cwd, "commit", "-qm", "test: keep the work")
  const released = await bridge.cancel(repo.cwd, id)
  assert.deepEqual([released.interrupted, released.released], [false, true])
  assert.equal(activeWorktreeOwner(repo.directory, repo.cwd), null)
})

test("a live Pi host whose start time cannot be read keeps its lease", { skip: process.platform === "linux" && "start times come from /proc, which cannot be hidden here" }, async () => {
  const repo = scratch.repo(), pid = scratch.alive(), id = piSession(repo, 33)
  const bridge = makeHybridBridge(optionalPiAdapter())
  ensureWorktree(repo.directory, repo.cwd, id)
  writePiChild(repo, pid)
  const record = join(repo.directory, PI_ID + ".pi.json"), child = JSON.parse(readFileSync(record, "utf8"))
  writeFileSync(record, JSON.stringify({ ...child, run: { ...child.run, proc_start: processStartTime(pid) } }))
  const bin = join(repo.directory, "slow-ps"), path = process.env.PATH
  mkdirSync(bin)
  writeFileSync(join(bin, "ps"), "#!/bin/sh\nexit 1\n", { mode: 0o755 })
  process.env.PATH = bin + ":" + path
  try {
    assert.equal(processStartTime(pid), null)
    assert.equal((await bridge.status(repo.cwd, id)).state, "running")
    assert.notEqual((await bridge.cancel(repo.cwd, id)).released, true)
    assert.equal(activeWorktreeOwner(repo.directory, repo.cwd), id)
  } finally { process.env.PATH = path }
})

test("a dead Pi host reports its receipt once it has exited", async () => {
  const repo = scratch.repo(), pid = scratch.alive()
  writePiChild(repo, pid, piSuccess())
  const id = piSession(repo, 7)
  assert.equal((await inspectReadOnly(repo, id)).execution_state, "running")
  await scratch.stop(pid)
  const snapshot = await inspectReadOnly(repo, id)
  assert.equal(snapshot.execution_state, "succeeded")
  assert.equal(snapshot.acceptance_claim, "met")
})

test("inspection reports why a run without an acceptance line is incomplete", async () => {
  const repo = scratch.repo()
  const id = codexLane(repo, 31, await scratch.gone(), [codexResultLines("success", { finalText: "Now running the test suite (this takes a while)." })])
  const snapshot = await inspectStored(repo.directory, id, realDeps())
  assert.equal(snapshot.acceptance_claim, "missing")
  assert.match(snapshot.incomplete_reason ?? "", /^turn ended without an acceptance line; last assistant text: Now running the test suite/)
})

test("Pi run usage is populated from pi-subagents records with estimated cost provenance", async () => {
  const repo = scratch.repo(), pid = await scratch.gone()
  const raw = { input: 216204, output: 100210, cacheRead: 6041728, cacheWrite: 0, cost: 0.110681784, turns: 46 }
  writePiChild(repo, pid, { ...piSuccess("proof\nACCEPTANCE: met"), usage: raw })
  const id = piSession(repo, 30)
  const snapshot = await inspectStored(repo.directory, id, realDeps(optionalPiAdapter()))
  assert.equal(snapshot.execution_state, "succeeded")
  assert.notEqual(snapshot.usage, "unknown")
  const usage = snapshot.usage as Exclude<typeof snapshot.usage, "unknown">
  assert.equal(usage.tokens?.input_tokens, 216204)
  assert.equal(usage.tokens?.output_tokens, 100210)
  assert.equal(usage.tokens?.cache_read_tokens, 6041728)
  assert.equal(usage.tokens?.cache_write_tokens, 0)
  assert.equal(usage.tokens?.total_tokens, null)
  assert.deepEqual(usage.cost, { usd: 0.110681784, kind: "estimated" })
  assert.equal(usage.provenance, "mixed")
})

test("a Pi host that is alive is running whatever its receipt says, and its receipt counts after exit", async () => {
  const repo = scratch.repo(), pid = scratch.alive()
  const bridge = optionalPiAdapter()(PI_MODEL)
  writePiChild(repo, pid, piSuccess())
  assert.equal((await bridge.status(repo.cwd, PI_ID)).state, "running")
  writePiChild(repo, pid, { state: "failed", text: null, error: "boom", usage: null, sessionFile: null, runId: null })
  assert.equal((await bridge.status(repo.cwd, PI_ID)).state, "running")
  await scratch.stop(pid)
  const failed = await bridge.status(repo.cwd, PI_ID)
  assert.equal(failed.state, "failed")
  assert.equal(failed.error, "boom")
  writePiChild(repo, pid, piSuccess())
  assert.equal((await bridge.status(repo.cwd, PI_ID)).state, "succeeded")
  writePiChild(repo, pid)
  assert.equal((await bridge.status(repo.cwd, PI_ID)).state, "unknown_or_interrupted")
})

test("inspecting a repository without a state directory creates nothing", async () => {
  const repo = scratch.repo()
  const missing = join(repo.root, ".work", "no-such-state")
  const snapshot = await inspectStored(missing, "usrw_01234567-89ab-cdef-0123-456789abcdef", realDeps())
  assert.equal(snapshot.execution_state, "unknown")
  assert.match(String(snapshot.reason), /no session record at/)
  assert.equal(existsSync(missing), false)
})

test("worker_status advances and releases a terminal lease, which inspection alone never does", async () => {
  const repo = scratch.repo()
  const id = codexLane(repo, 8, await scratch.gone(), [toolQueued("Build")])
  claimWorktree(repo.directory, repo.cwd, id)
  const snapshot = await inspectStored(repo.directory, id, realDeps())
  assert.equal(snapshot.execution_state, "interrupted")
  assert.equal(activeWorktreeOwner(repo.directory, repo.cwd), id)
  const response = await makeHybridBridge(piAdapter(unusedApi())).status(repo.cwd, id)
  assert.equal(response.state, "interrupted")
  assert.equal(activeWorktreeOwner(repo.directory, repo.cwd), null)
})

test("a record saved in the current format inspects identically after a migrate rewrite", async () => {
  const strip = ({ observed_at: _at, id: _id, last_activity: _activity, usage, ...rest }: Snapshot) => ({
    ...rest, usage: usage === "unknown" ? usage : { ...usage, wall_ms: null },
  })
  const repo = scratch.repo(), pid = scratch.alive()
  const lanes: Array<[string, () => string]> = [
    ["codex", () => codexLane(repo, 42, pid, [receipt])],
    ["pi", () => piSession(repo, 43)],
    ["pi-transition", () => writeSession(repo, 44, { execution: { kind: "transition", to: { executor: "pi", selection: PI_MODEL } } })],
    ["codex-transition", () => writeSession(repo, 45, { execution: { kind: "transition", to: { executor: "codex", selection: CODEX_PIN } } })],
  ]
  let n = 50
  for (const [name, write] of lanes) {
    const before = write()
    const fields = JSON.parse(readFileSync(join(repo.directory, before + ".json"), "utf8")) as Record<string, unknown>
    const after = writeSession(repo, n++, fields)
    const path = join(repo.directory, after + ".json")
    assert.equal(JSON.parse(readFileSync(path, "utf8")).schema_version, 5, name)
    migrate(repo, after)
    const old = await inspectStored(repo.directory, before, realDeps(optionalPiAdapter()))
    const current = await inspectStored(repo.directory, after, realDeps(optionalPiAdapter()))
    assert.deepEqual(strip(current), strip(old), name)
  }
})

test("inspection reports lane commits and retains legacy strictness", async () => {
  const repo = scratch.repo()
  const lane = git(repo.cwd, "branch", "--show-current")
  const id = codexLane(repo, 40, await scratch.gone(), [receipt], { lane_branch: lane })
  const legacy = codexLane(repo, 41, await scratch.gone(), [receipt])
  writeFileSync(join(repo.cwd, "README"), "changed\n")
  git(repo.cwd, "add", "README")
  git(repo.cwd, "commit", "-qm", "change")
  const current = await inspectStored(repo.directory, id, realDeps())
  assert.equal(current.head_unchanged, false)
  assert.equal(current.head_on_lane, true)
  assert.equal(current.commits_since_base, 1)
  assert.deepEqual(current.changed_paths, ["README"])
  assert.equal((await inspectStored(repo.directory, legacy, realDeps())).head_on_lane, false)
})

test("snapshots expose a recorded admitting parent unchanged and report it unknown otherwise", async () => {
  const repo = scratch.repo()
  const parent = "claude:7f3c2a90-1b4d-4e8f-9a6b-0c1d2e3f4a5b"
  const declared = codexLane(repo, 60, await scratch.gone(), [receipt], { admitting_parent: parent })
  const legacy = codexLane(repo, 61, await scratch.gone(), [receipt])
  const unreadable = sessionId(62)
  writeFileSync(join(repo.directory, unreadable + ".json"), "{")
  assert.equal((await inspectStored(repo.directory, declared, realDeps())).admitting_parent, parent)
  assert.equal((await inspectStored(repo.directory, legacy, realDeps())).admitting_parent, "unknown")
  assert.equal((await inspectStored(repo.directory, unreadable, realDeps())).admitting_parent, "unknown")
})

test("a Pi fallback notice names the provider the task continued on", async () => {
  const providers: readonly [PiSelection, string, string][] = [
    [{ providerID: "devin", id: "swe-2.1", variant: "high" }, "Devin", "OpenCode Go"],
    [{ providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "high" }, "OpenCode Go", "Devin"],
  ]
  for (const [selection, named, other] of providers) {
    const session: Session = {
      id: sessionId(70), cwd: "/absent", title: "fallback", tier: "worker", task: "Edit",
      scope: { base_revision: "0".repeat(40), writable_paths: ["README"], acceptance_proof: "proof", attempt_limit: 2, stop_on: "stop" },
      plan: ROOT_PLANS.worker, execution: { kind: "pi", selection, session_id: "ses_fixture" }, attempts: 1,
      fallback_reason: "Earlier enabled routes unavailable; continued on an approved Pi provider.",
    }
    const continued = fallbackNotice(session)
    assert.match(continued, new RegExp("continues on " + named + " via the Pi SDK"))
    assert.doesNotMatch(continued, new RegExp(other))
    const observation = { state: "failed", final_text: null, error: "429", usage: usageRecord(null, null, new Date().toISOString()),
      pid: null, last_activity_ms: null, last_event: "", tool: null, pending_questions: [], session_id: null }
    const ended = await inspectSession(session, "/absent", realDeps(), { observation })
    assert.match(ended.notice ?? "", new RegExp("admitted to the pinned " + named + " fallback"))
    assert.doesNotMatch(ended.notice ?? "", new RegExp(other))
  }
})
