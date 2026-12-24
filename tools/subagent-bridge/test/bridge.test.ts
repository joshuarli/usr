import { makeWorkerBridge, scratchTmpdir } from "./harness-fixtures.ts"
import test from "node:test"
import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { mkdtempSync, mkdirSync, rmSync, writeFileSync, realpathSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { checkedRepositoryPath, checkedWorktree, type PiPort } from "../src/bridge.ts"

const MODEL = { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "high" }

function git(cwd: string, ...args: string[]): string {
  return execFileSync("git", ["-C", cwd, ...args], { encoding: "utf8" }).trim()
}
function fixture() {
  const root = realpathSync(mkdtempSync(join(scratchTmpdir(), "usr-oc-")))
  git(root, "init", "-q")
  git(root, "config", "user.email", "test@example.com")
  git(root, "config", "user.name", "Test")
  writeFileSync(join(root, "README"), "hello\n")
  git(root, "add", "README")
  git(root, "commit", "-qm", "init")
  mkdirSync(join(root, ".work", "wt"), { recursive: true })
  const cwd = join(root, ".work", "wt", "worker-a")
  git(root, "worktree", "add", "-qb", "worker-a", cwd)
  return { root, cwd, close: () => rmSync(root, { recursive: true, force: true }) }
}

function fake(cwd: string) {
  const calls: Array<{ op: string; input: unknown }> = []
  const info = { id: "ses_fixture", model: MODEL, cwd, outcome: "succeeded", cost: 0.012, tokens: { input: 200, output: 50 } }
  let active = false
  let queued = 0
  const api: PiPort = {
    create: async (input) => { calls.push({ op: "create", input }); return { id: info.id } },
    prompt: async (input) => { calls.push({ op: "prompt", input }) },
    steer: async (input) => { calls.push({ op: "steer", input }); return { delivered: true, deliveryStatus: "delivered" } },
    get: async (input) => { calls.push({ op: "get", input }); return info },
    active: async () => active ? ["ses_fixture"] : [],
    inbox: async () => queued,
    messages: async () => ({ text: "Done; ran tests", error: null }),
    interrupt: async (input) => { calls.push({ op: "interrupt", input }); return { interrupted: active } },
    models: async () => [{ providerID: MODEL.providerID, id: MODEL.id, variants: [{ id: MODEL.variant }], enabled: true, status: "active" }],
  }
  return { api, calls, setActive: (value: boolean) => { active = value }, setQueued: (value: number) => { queued = value }, info }
}

test("native delegation suppresses model probes while preserving observation and cancellation", async () => {
  const f = fixture(), old = process.env.USR_DELEGATION, oldParent = process.env.USR_NATIVE_PARENT
  try {
    const mock = fake(f.cwd)
    let probes = 0
    const bridge = makeWorkerBridge({ ...mock.api, models: async input => { probes++; return mock.api.models(input) } }, MODEL)
    assert.equal((await bridge.modelCheck(f.cwd)).available, true)
    assert.equal(probes, 1)
    process.env.USR_DELEGATION = "native"
    assert.equal((await bridge.modelCheck(f.cwd)).available, false)
    assert.equal(probes, 1)
    assert.equal((await bridge.status(f.cwd, "ses_fixture")).state, "succeeded")
    assert.equal((await bridge.cancel(f.cwd, "ses_fixture")).interrupted, false)
    const calls = mock.calls.length
    process.env.USR_NATIVE_PARENT = "opencode"
    await assert.rejects(bridge.status(f.cwd, "ses_fixture"))
    await assert.rejects(bridge.cancel(f.cwd, "ses_fixture"))
    assert.equal(mock.calls.length, calls)
  } finally {
    if (old === undefined) delete process.env.USR_DELEGATION
    else process.env.USR_DELEGATION = old
    if (oldParent === undefined) delete process.env.USR_NATIVE_PARENT
    else process.env.USR_NATIVE_PARENT = oldParent
    f.close()
  }
})

test("requires a clean linked worktree in .work/wt, not primary repo", () => {
  const f = fixture()
  try {
    assert.equal(checkedWorktree(f.cwd, true), f.cwd)
    assert.throws(() => checkedWorktree(f.root), /primary worktree/)
    assert.equal(checkedWorktree(join(f.cwd, ".")), f.cwd) // normalized
    mkdirSync(join(f.cwd, "subdir"))
    assert.throws(() => checkedWorktree(join(f.cwd, "subdir")), /worktree root/)
    const outside = join(f.root, "other-worktree")
    git(f.root, "worktree", "add", "-qb", "other-worker", outside)
    assert.throws(() => checkedWorktree(outside), /immediate children/)
  } finally { f.close() }
})

test("model-check accepts any directory inside a repository, including the primary checkout and subdirectories", async () => {
  const f = fixture()
  try {
    const mock = fake(f.cwd)
    const bridge = makeWorkerBridge(mock.api, MODEL)
    mkdirSync(join(f.cwd, "subdir"))
    assert.equal(checkedRepositoryPath(f.root), f.root)
    assert.equal(checkedRepositoryPath(join(f.cwd, "subdir")), join(f.cwd, "subdir"))
    assert.deepEqual(await bridge.modelCheck(f.root), { model: MODEL, available: true })
    assert.deepEqual(await bridge.modelCheck(join(f.cwd, "subdir")), { model: MODEL, available: true })
    await assert.rejects(bridge.modelCheck(join(f.root, "missing-directory")), /not a Git worktree/)
  } finally { f.close() }
})

test("Pi cost provenance honors totalFromProvider when a usage record provides it", async () => {
  const f = fixture()
  try {
    const mock = fake(f.cwd)
    const info = mock.info as Record<string, unknown>
    delete info.cost
    info.tokens = { input: 10, output: 5, cacheRead: 0, cacheWrite: 0, cost: 0.2, totalFromProvider: true }
    const bridge = makeWorkerBridge(mock.api, MODEL)
    const reported = await bridge.status(f.cwd, "ses_fixture")
    assert.equal(reported.cost_reported_usd, 0.2)
    assert.equal(reported.cost_estimated_usd, null)
    info.tokens = { input: 10, output: 5, cacheRead: 0, cacheWrite: 0, cost: 0.2, totalFromProvider: false }
    const estimated = await bridge.status(f.cwd, "ses_fixture")
    assert.equal(estimated.cost_reported_usd, null)
    assert.equal(estimated.cost_estimated_usd, 0.2)
    info.tokens = { input: 10, output: 5, cost: { total: 0.3, totalFromProvider: true } }
    const nested = await bridge.status(f.cwd, "ses_fixture")
    assert.equal(nested.cost_reported_usd, 0.3)
    assert.equal(nested.cost_estimated_usd, null)
  } finally { f.close() }
})

test("worker session is admitted, observable, resumable, interruptible; model and directory pinned", async () => {
  const f = fixture()
  try {
    const mock = fake(f.cwd)
    const bridge = makeWorkerBridge(mock.api, MODEL)
    assert.deepEqual(await bridge.modelCheck(f.cwd), { model: MODEL, available: true })
    const started = await bridge.start(f.cwd, "demo", "Own README. Add a test. Run node --test. Stop at 1 attempt.")
    assert.equal(started.session_id, "ses_fixture")
    assert.match(JSON.stringify(mock.calls), /Do not spawn subagents/)
    const admission = mock.calls.find((c) => c.op === "prompt")?.input as { text?: string }
    assert.match(String(admission?.text), /must push the reviewed lane branch before terminal handoff/)
    assert.doesNotMatch(String(admission?.text), /switch branches, push/)
    assert.match(String(admission?.text), /Co-Authored-By: openrouter\/deepseek\/deepseek-v4\.1-flash-1214/)
    assert.doesNotMatch(String(admission?.text), /Co-Authored-By: DeepSeek/)
    assert.deepEqual((mock.calls.find((c) => c.op === "create")?.input as { model: unknown }).model, MODEL)
    const status = await bridge.status(f.cwd, "ses_fixture")
    assert.equal(status.state, "succeeded")
    assert.equal(status.last_assistant_text, "Done; ran tests")
    assert.equal(status.cost_reported_usd, 0.012)
    assert.deepEqual(status.git_status, [])
    mock.setActive(true)
    assert.equal((await bridge.status(f.cwd, "ses_fixture")).state, "running")
    await assert.rejects(bridge.resume(f.cwd, "ses_fixture", "fix test"), /running or has queued input/)
    mock.setActive(false)
    mock.setQueued(1)
    assert.equal((await bridge.status(f.cwd, "ses_fixture")).state, "queued")
    await assert.rejects(bridge.resume(f.cwd, "ses_fixture", "fix test"), /running or has queued input/)
    mock.setQueued(0)
    assert.equal((await bridge.resume(f.cwd, "ses_fixture", "fix test")).status, "admitted")
    const steered = await bridge.steer(f.cwd, "ses_fixture", "Prefer the pinned check")
    assert.equal(steered.receipt.delivered, true)
    const steerInput = mock.calls.find((c) => c.op === "steer")?.input as { text?: string }
    assert.match(String(steerInput?.text),
      /PARENT STEERING \(same scope and write boundaries\):\nPrefer the pinned check/)
    assert.equal((await bridge.cancel(f.cwd, "ses_fixture")).interrupted, false)
    assert.equal(mock.calls.filter((c) => c.op === "prompt").length, 2)
  } finally { f.close() }
})

test("new sessions reject dirty trees, model absence, cross-directory session reuse and unrelated sessions", async () => {
  const a = fixture(), b = fixture()
  try {
    const mock = fake(a.cwd)
    const bridge = makeWorkerBridge(mock.api, MODEL)
    writeFileSync(join(a.cwd, "new.txt"), "changes")
    await assert.rejects(bridge.start(a.cwd, "dirty", "work"), /clean/)
    rmSync(join(a.cwd, "new.txt"))
    const noModel = makeWorkerBridge({ ...mock.api, models: async () => [] }, MODEL)
    await assert.rejects(noModel.start(a.cwd, "missing", "work"), /unavailable/)
    await assert.rejects(bridge.resume(b.cwd, "ses_fixture", "wrong worktree"), /mismatch/)
    mock.info.cwd = b.cwd
    await assert.rejects(bridge.status(a.cwd, "ses_fixture"), /ownership, worktree, or model mismatch/)
    await assert.rejects(bridge.status(a.cwd, "wrong-session"), /Invalid Pi session ID/)
  } finally { a.close(); b.close() }
})

test("a prompt admission error includes the created session ID for recovery", async () => {
  const f = fixture()
  try {
    const mock = fake(f.cwd)
    const bridge = makeWorkerBridge({ ...mock.api, prompt: async () => { throw new Error("network dropped") } }, MODEL)
    await assert.rejects(bridge.start(f.cwd, "demo", "work"), /ses_fixture created but prompt admission failed/)
  } finally { f.close() }
})
