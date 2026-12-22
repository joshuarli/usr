import { piAdapter } from "./harness-fixtures.ts"
import test, { after } from "node:test"
import assert from "node:assert/strict"
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, symlinkSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import type { PiPort } from "../src/bridge.ts"
import { codexSession } from "../src/codex.ts"
import type { LaunchRequest } from "../src/launch.ts"
import { GO_OFF, makeHybridBridge } from "./harness-fixtures.ts"
import { inspectStored } from "../src/inspect.ts"
import { Scratch, realDeps, runFor, writeLog, writeSession, type Repo } from "./worker-fixtures.ts"
import {
  ADMITTING_PARENT_ENV, activatePi, activateProcess, admittingParentFrom, backendOf, decodeSession, encodeSession, processRun, targetOf,
  transition, type Session,
} from "../src/session.ts"

const cwd = "/tmp/usr-session-fixture"
const id = "usrw_01234567-89ab-cdef-0123-456789abcdef"
const run = { pid: 12345, output: "/tmp/worker.ndjson", errors: "/tmp/worker.stderr", started_at: "2026-11-14T03:13:57Z", proc_start: "fixture-start" }
const scope: Session["scope"] = { base_revision: "a".repeat(40), writable_paths: ["README"], acceptance_proof: "Check the output", attempt_limit: 2, stop_on: "Scope expansion" }
const CODEX = { model: "gpt-6.1-terra", effort: "high" } as const
const COMMAND = { model: "deepseek/deepseek-v4.1-flash", effort: "high" } as const
const DEVIN_WORKER = { providerID: "devin", id: "swe-2.1", variant: "high" } as const
const GO = { providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "high" } as const

const PLAN = { kind: "codex-last", pi: [DEVIN_WORKER, GO], codex: CODEX } as const
const FX_WORKER = { provider: "opencode-go", model: "deepseek-v4.1-flash", effort: "high", runtimeVersion: "0.0.21" } as const
const PLAN_WITH_FX = { ...PLAN, fx: FX_WORKER } as const

function baseSession(overrides: Partial<Session> = {}): Session {
  return {
    id, cwd, title: "Review a bounded slice", task: "Read the source and return evidence",
    tier: "worker", scope, attempts: 0,
    plan: PLAN, execution: { kind: "process", executor: "codex", selection: CODEX, run },
    ...overrides,
  }
}

function record(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  const wire: Record<string, unknown> = { ...encodeSession(baseSession()) }
  for (const [key, value] of Object.entries(overrides)) {
    if (value === undefined) delete wire[key]
    else wire[key] = value
  }
  return wire
}

function lower(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return record(overrides)
}

function decode(value: Record<string, unknown>) { return decodeSession(value, cwd, id) }
function roundTrip(value: Record<string, unknown>) { return decodeSession(JSON.parse(JSON.stringify(encodeSession(decode(value)))), cwd, id) }

test("current records round trip every execution shape; legacy and Command Code records are refused", () => {
  const cases: Array<[Session, string]> = [
    [baseSession(), "codex"],
    [baseSession({ execution: { kind: "pi", selection: DEVIN_WORKER, session_id: "ses_fixture" } }), "pi"],
    [baseSession({ execution: { kind: "transition", to: { executor: "pi", selection: GO } } }), "pi-transition"],
    [baseSession({ execution: { kind: "transition", to: { executor: "pi", selection: GO, admitting: true } } }), "pi-admitting"],
    [baseSession({ execution: { kind: "transition", to: { executor: "codex", selection: CODEX } } }), "codex-transition"],
  ]
  for (const [value, backend] of cases) {
    const parsed = roundTrip(record())
    assert.deepEqual(parsed.plan, PLAN)
    assert.equal(backendOf(parsed), "codex")
    assert.equal(encodeSession(parsed).schema_version, 5)
    const piped = decodeSession(JSON.parse(JSON.stringify(encodeSession(value))), cwd, id)
    assert.deepEqual(piped, value)
    assert.equal(backendOf(piped), backend)
  }
  for (const refused of [
    record({ schema_version: 1 }),
    record({ schema_version: undefined }),
    record({ plan: { ...PLAN, command: COMMAND } }),
    record({ execution: { kind: "process", executor: "command-code", selection: COMMAND, run } }),
  ]) assert.throws(() => decode(refused), /Unsupported worker session version|retired executor|Invalid persisted worker lifecycle|manual reconciliation/)
})

test("records admitted with the retired network scope flag still decode, and re-encode without it", () => {
  const parsed = decode({ ...record(), scope: { ...scope, network: true } })
  assert.deepEqual(parsed.scope, scope)
  assert.equal("network" in (encodeSession(parsed).scope as object), false)
})

test("a Pi record keeps its selected destination and transition shapes", () => {
  const parsed = roundTrip(record({ execution: { kind: "pi", selection: DEVIN_WORKER, session_id: "ses_fixture" } }))
  assert.deepEqual(parsed.plan, PLAN)
  assert.deepEqual(parsed.execution, { kind: "pi", selection: DEVIN_WORKER, session_id: "ses_fixture" })
  for (const [backend, to] of [
    ["pi-transition", { executor: "pi", selection: GO }],
    ["pi-admitting", { executor: "pi", selection: GO, admitting: true }],
  ] as const) {
    const interrupted = roundTrip(record({ execution: { kind: "transition", to } }))
    assert.deepEqual(interrupted.execution, { kind: "transition", to })
    assert.equal(backendOf(interrupted), backend)
  }
})

test("v5 records round trip every execution shape unchanged", () => {
  const sessions: Session[] = [
    baseSession(),
    baseSession({ execution: { kind: "pi", selection: GO, session_id: "ses_fixture" } }),
    baseSession({ execution: { kind: "transition", to: { executor: "pi", selection: GO } } }),
    baseSession({ execution: { kind: "transition", to: { executor: "codex", selection: CODEX } } }),
  ]
  for (const session of sessions) {
    const wire = JSON.parse(JSON.stringify(encodeSession(session)))
    assert.equal(wire.schema_version, 5)
    assert.deepEqual(decodeSession(wire, cwd, id), session)
  }
})

test("retired legacy plan kinds are refused for manual reconciliation", () => {
  for (const plan of [
    { kind: "fallback", codex: CODEX, command: COMMAND, pi: [GO] },
    { kind: "fallback-unresolved-pi", codex: CODEX, command: COMMAND },
    { kind: "command-first", command: COMMAND, pi: [GO] },
    { kind: "command-first-unresolved-pi", command: COMMAND },
    { kind: "pi-first", command: COMMAND },
  ]) assert.throws(() => decode(record({ plan })), /Invalid persisted worker plan/)
})

test("incomplete or prohibited records are refused for manual reconciliation", () => {
  const refused: Array<[Record<string, unknown>, RegExp]> = [
    [record({ execution: { kind: "process", executor: "codex", selection: CODEX } }), /Invalid persisted worker process/],
    [record({ execution: { kind: "process", executor: "codex", selection: { model: CODEX.model }, run } }), /Invalid persisted effort/],
    [record({ execution: { kind: "pi", selection: { providerID: "opencode-go", id: "deepseek-v4.1-flash" }, session_id: "ses_fixture" } }), /Missing admitted Pi effort; manual reconciliation required/],
    [record({ execution: { kind: "process", executor: "antigravity", selection: CODEX, run } }), /Invalid persisted worker lifecycle; manual reconciliation required/],
    [record({ plan: { ...PLAN, pi: [{ providerID: "opencode-go", id: "gemini-4-carbon-xhigh", variant: "high" }] } }), /Prohibited persisted model; manual reconciliation required/],
    [record({ plan: { ...PLAN, codex: { model: "openai/gpt-6.1-astra-xhigh", effort: "high" } } }), /Prohibited persisted model; manual reconciliation required/],
  ]
  for (const [malformed, message] of refused) assert.throws(() => decode(malformed), message)
})

test("unknown versions, removed tiers and malformed state fail at the boundary", () => {
  for (const malformed of [
    { schema_version: 6 }, { schema_version: "5" }, { tier: "god" },
    { id: "usrw_other" }, { cwd: "/tmp/another-worktree" }, { attempts: -1 }, { steers: 1.5 },
    { execution: { kind: "process", executor: "codex", selection: CODEX, run: { ...run, pid: 0 } } },
    { execution: { kind: "process", executor: "codex", selection: CODEX, run: { ...run, output: null } } },
    { plan: { kind: "other" } }, { cancel_requested: "yes" },
  ]) assert.throws(() => decode(record(malformed)))
  for (const plan of [{ ...PLAN, pi: [null] }, { ...PLAN, pi: [{ providerID: "opencode-go", id: "deepseek-v4.1-flash" }] }])
    assert.throws(() => decode(record({ plan })))
  assert.throws(() => decodeSession(null, cwd, id), /Invalid/)
})

test("a session recorded under a renamed checkout's old path decodes when that path resolves to the worktree", () => {
  const root = mkdtempSync(join(tmpdir(), "usr-session-rename-"))
  after(() => rmSync(root, { recursive: true, force: true }))
  const renamed = join(root, "tf")
  mkdirSync(renamed)
  symlinkSync("tf", join(root, "old"))
  const worktree = realpathSync(renamed)
  assert.equal(decodeSession(record({ cwd: join(root, "old") }), worktree, id).cwd, worktree)
  assert.throws(() => decodeSession(record({ cwd: join(root, "missing") }), worktree, id), /different worktree/)
  assert.throws(() => decodeSession(record({ tier: "god" }), cwd, id), /tier/)
})

test("an admitting parent identity round trips unchanged and stays absent on records that never declared one", () => {
  const parent = "claude:7f3c2a90-1b4d-4e8f-9a6b-0c1d2e3f4a5b"
  for (const value of [record(), JSON.parse(JSON.stringify(encodeSession(decode(record()))))]) {
    const declared = roundTrip({ ...value, admitting_parent: parent })
    assert.equal(declared.admitting_parent, parent)
    assert.equal(encodeSession(declared).admitting_parent, parent)
    assert.equal(encodeSession(declared).schema_version, encodeSession(decode(value)).schema_version)
    const legacy = roundTrip(value)
    assert.equal(Object.hasOwn(legacy, "admitting_parent"), false)
    assert.equal(Object.hasOwn(JSON.parse(JSON.stringify(encodeSession(legacy))), "admitting_parent"), false)
  }
})

test("a malformed admitting parent identity is refused in the record and at admission", () => {
  for (const malformed of [null, "", " parent", "parent ", "two\nlines", "tab\there", "x".repeat(257), "unknown", 7, { id: "p" }]) {
    assert.throws(() => decode(record({ admitting_parent: malformed })), /Invalid persisted admitting parent/)
    if (typeof malformed === "string") assert.throws(() => admittingParentFrom({ [ADMITTING_PARENT_ENV]: malformed }), new RegExp(ADMITTING_PARENT_ENV))
  }
  assert.equal(admittingParentFrom({}), undefined)
  assert.equal(admittingParentFrom({ [ADMITTING_PARENT_ENV]: "codex:run-42" }), "codex:run-42")
  assert.equal(admittingParentFrom({ [ADMITTING_PARENT_ENV]: "x".repeat(256) }), "x".repeat(256))
})

function current(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return JSON.parse(JSON.stringify({ ...encodeSession(decode(record())), ...overrides }))
}

test("v5 records are checked against their admitted plan", () => {
  const plan = { kind: "codex-last", codex: CODEX, pi: [DEVIN_WORKER, GO] }
  assert.equal(decode(current()).plan.kind, "codex-last")
  for (const pin of [{ model: "gpt-6.1-terra", effort: "xhigh" }, { model: "gpt-6.3-astra", effort: "high" }]) {
    const admitted = decode(current({ plan: { ...plan, codex: pin }, execution: { kind: "process", executor: "codex", selection: pin, run } })).plan
    assert.deepEqual(admitted, { ...plan, codex: pin })
  }
  for (const banned of ["openai/gpt-6.1-astra-xhigh", "gpt-6.2-astra"]) {
    assert.throws(
      () => decode(current({ plan: { ...plan, codex: { ...CODEX, model: banned } } })),
      /Prohibited persisted model; manual reconciliation required/,
    )
  }
  for (const malformed of [
    { plan: { kind: "codex-last", codex: CODEX, pi: [] } },
    { plan: { ...plan, pi: [{ providerID: "opencode-go", id: "deepseek-v4.1-flash" }] } },
    { plan: { kind: "other" } }, { plan: undefined }, { execution: undefined }, { execution: { kind: "other" } },
    { plan: { ...plan, command: COMMAND } },
    { plan: { kind: "exclusive", target: CODEX } },
    { execution: { kind: "pi", selection: { ...GO, id: "elsewhere" }, session_id: "ses_fixture" } },
    { execution: { kind: "process", executor: "codex", selection: { model: "other-model", effort: "high" }, run } },
    { execution: { kind: "process", executor: "pi", selection: COMMAND, run } },
    { execution: { kind: "process", executor: "command-code", selection: COMMAND, run } },
    { execution: { kind: "transition", to: { executor: "pi", selection: COMMAND } } },
  ]) assert.throws(() => decode(current(malformed)), /plan|lifecycle|Invalid|Missing|retired/)
})

test("codex-last records carry the optional FX worker route and reject mismatched persisted FX pins", () => {
  const fxSession = baseSession({
    plan: PLAN_WITH_FX as Session["plan"],
    execution: { kind: "process", executor: "fx", selection: FX_WORKER, run },
  })
  const wire = JSON.parse(JSON.stringify(encodeSession(fxSession)))
  assert.equal(wire.schema_version, 5)
  assert.deepEqual(decodeSession(wire, cwd, id), fxSession)
  const transitioned = roundTrip(record({
    plan: PLAN_WITH_FX,
    execution: { kind: "transition", to: { executor: "fx", selection: FX_WORKER } },
  }))
  assert.deepEqual(transitioned.plan, PLAN_WITH_FX)
  assert.equal(backendOf(transitioned), "fx-transition")
  assert.equal(encodeSession(transitioned).schema_version, 5)
  assert.equal(backendOf(decodeSession(JSON.parse(JSON.stringify(encodeSession(fxSession))), cwd, id)), "fx")
  const legacy = roundTrip(record())
  assert.equal(Object.hasOwn(JSON.parse(JSON.stringify(encodeSession(legacy))).plan, "fx"), false)

  for (const bad of [
    { ...FX_WORKER, model: "other-model" }, { ...FX_WORKER, effort: "low" }, { ...FX_WORKER, provider: "other-provider" },
  ]) {
    assert.throws(() => decode(record({
      plan: PLAN_WITH_FX,
      execution: { kind: "process", executor: "fx", selection: bad, run },
    })), /Execution leaves the admitted plan/)
  }
  assert.throws(() => decode(record({ plan: PLAN, execution: { kind: "process", executor: "fx", selection: FX_WORKER, run } })),
    /Execution leaves the admitted plan/)
  for (const [plan, message] of [
    [{ ...PLAN_WITH_FX, fx: { ...FX_WORKER, runtimeVersion: "unknown" } }, /Invalid persisted FX version/],
    [{ ...PLAN_WITH_FX, fx: { ...FX_WORKER, provider: "other-provider" } }, /Unsupported persisted FX worker provider/],
    [{ ...PLAN_WITH_FX, fx: { ...FX_WORKER, model: "gemini-4-carbon-high" } }, /Prohibited persisted model/],
    [{ ...PLAN_WITH_FX, fx: { ...FX_WORKER, effort: "" } }, /Invalid persisted effort/],
  ] as const) {
    assert.throws(() => decode(record({ plan, execution: { kind: "transition", to: { executor: "codex", selection: CODEX } } })), message)
  }
})

test("a record admitted under an earlier FX release stays readable and keeps its pin", () => {
  const plan = { ...PLAN_WITH_FX, fx: { ...FX_WORKER, runtimeVersion: "0.0.20" } }
  const pi = roundTrip(record({ plan, execution: { kind: "pi", selection: GO, session_id: "ses_fixture" } }))
  assert.deepEqual(pi.plan, plan)
  assert.equal(backendOf(pi), "pi")
  const fx = roundTrip(record({ plan, execution: { kind: "process", executor: "fx", selection: plan.fx, run } }))
  assert.equal(backendOf(fx), "fx")
  assert.deepEqual(targetOf(fx), { executor: "fx", selection: plan.fx })
  assert.throws(() => decode(record({ plan, execution: { kind: "process", executor: "fx", selection: FX_WORKER, run } })),
    /Execution leaves the admitted plan/)
})

test("lifecycle transitions cannot expose a previous receipt as an active run", () => {
  const parsed = decode(record())
  const target = { executor: "codex", selection: CODEX } as const
  transition(parsed, target)
  assert.deepEqual(parsed.execution, { kind: "transition", to: target })
  assert.equal(processRun(parsed), undefined)
  assert.equal(backendOf(parsed), "codex-transition")
  assert.equal(encodeSession(parsed).command_run, undefined)
  activateProcess(parsed, target, run)
  transition(parsed, target, true)
  assert.equal(backendOf(parsed), "codex-transition")
  assert.deepEqual(processRun(parsed), run)
  activatePi(parsed, GO, "ses_next")
  assert.deepEqual(parsed.execution, { kind: "pi", selection: GO, session_id: "ses_next" })
  assert.equal(processRun(parsed), undefined)
  const wire = encodeSession(parsed)
  assert.equal(wire.backend, "pi")
  assert.equal(wire.pi_id, "ses_next")
})

const scratch = new Scratch()
after(() => scratch.close())

function recordingApi(calls: string[]) {
  return new Proxy({}, { get: (_target, name) => () => { calls.push(String(name)); throw new Error("Pi must not be touched") } }) as PiPort
}

function realShape(repo: Repo, n: number, pid: number, lines: Array<Record<string, unknown>>) {
  const processRecord = runFor(repo, "real-" + n, pid)
  writeLog(processRecord.output, lines)
  return writeSession(repo, n, { command_run: processRecord })
}

const failed = { state: "failed", result: { subtype: "error" as const, sessionId: "thread", error: "429 quota" }, stderr: null }
const succeeded = { state: "succeeded", result: { subtype: "success" as const, sessionId: "thread", finalText: "proof\nACCEPTANCE: met" }, stderr: null }

test("a real in-flight codex record is observed, resumed and cancelled normally", async () => {
  const done = [{ type: "thread.started", thread_id: "thread" }, { type: "turn.completed" }]
  const repo = scratch.repo()
  const live = realShape(repo, 1, scratch.alive(), done)
  const decoded = decodeSession(JSON.parse(readFileSync(join(repo.directory, live + ".json"), "utf8")), repo.cwd, live)
  assert.equal(decoded.plan.kind, "codex-last")
  assert.equal(backendOf(decoded), "codex")
  assert.deepEqual(targetOf(decoded), { executor: "codex", selection: CODEX })
  assert.equal((await inspectStored(repo.directory, live, realDeps())).execution_state, "running")
  const ended = realShape(repo, 2, await scratch.gone(), done)
  const snapshot = await inspectStored(repo.directory, ended, realDeps())
  assert.equal(snapshot.execution_state, "succeeded")
  assert.equal(snapshot.backend, "codex")
  assert.deepEqual(snapshot.model, "gpt-6.1-terra")
  assert.equal(snapshot.reason, null)

  const starts: string[] = []
  const codex = { available: () => true, status: () => succeeded, cancel: () => true, session: codexSession,
    start: (request: LaunchRequest) => { starts.push(request.resume ?? ""); return { pid: 1, output: "fake", errors: "fake", started_at: "now" } } }
  const calls: string[] = []
  const bridge = makeHybridBridge(piAdapter(recordingApi(calls)), codex)
  assert.equal((await bridge.status(repo.cwd, ended)).state, "succeeded")
  assert.equal((await bridge.resume(repo.cwd, ended, "Same-scope correction")).backend, "codex")
  assert.deepEqual(starts, ["thread"])
  assert.equal((await bridge.cancel(repo.cwd, ended)).interrupted, true)
  assert.deepEqual(calls, [])
})

test("a Pi fallback from a quota-failed codex record is blocked without touching Pi", async () => {
  const repo = scratch.repo()
  const calls: string[] = []
  const codex = { available: () => false, start: () => { throw new Error("unexpected") }, status: () => failed, cancel: () => false, session: codexSession }
  const fromCodex = realShape(repo, 3, await scratch.gone(), [])
  const first = await makeHybridBridge(piAdapter(recordingApi(calls)), codex, undefined, undefined, GO_OFF).status(repo.cwd, fromCodex)
  assert.equal(first.state, "blocked_fallback")
  assert.match(String(first.fallback_notice ?? ""), /Fallback blocked/)
  assert.match(JSON.parse(readFileSync(join(repo.directory, fromCodex + ".json"), "utf8")).fallback_blocked, /Pinned Pi fallback models are unavailable/)
  assert.deepEqual(calls, [])
})
