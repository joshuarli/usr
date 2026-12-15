import { makeHybridBridge as makeRuntimeBridge } from "../src/hybrid.ts"
import { ALL_HARNESSES, NO_HARNESSES, startCommand } from "./harness-fixtures.ts"
import { piAdapter } from "./harness-fixtures.ts"
import test from "node:test"
import assert from "node:assert/strict"
import { execFileSync, spawn, spawnSync } from "node:child_process"
import { appendFileSync, chmodSync, copyFileSync, existsSync, mkdtempSync, mkdirSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync, realpathSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { fileURLToPath } from "node:url"
import { hybridOwnerOps, makeHybridBridge, type Scope } from "./harness-fixtures.ts"
import { stateDir, readStateDir } from "../src/git.ts"
import { inspectStored } from "../src/inspect.ts"
import { STEER_LIMIT, TURN_LIMIT_CONTINUATIONS, type ExecutionPlan } from "../src/session.ts"
import { startCodex, codexAvailable, codexResult, cancelCodex, codexSession } from "../src/codex.ts"
import type { LaunchRequest } from "../src/launch.ts"
import { ROOT_PLANS, type CliPin, type RootPlan } from "../src/policy.ts"
import { PI_RUN_DEADLINE_MS } from "../src/tier-policy.ts"
import type { PiPort } from "../src/bridge.ts"
import { activeWorktreeOwner, claimWorktree } from "../src/worktree-lease.ts"
import { supervisorTempRoot, writeAdmission } from "../src/pi-supervisor.ts"
import { cancelCommand, commandResult, processStartTime, type CommandRun } from "../src/command.ts"

const git = (cwd: string, ...args: string[]) =>
  execFileSync("git", ["-C", cwd, ...args], { encoding: "utf8" }).trim()

function fixture() {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "usr-hybrid-")))
  git(root, "init", "-q")
  git(root, "config", "user.email", "test@example.com")
  git(root, "config", "user.name", "Test")
  writeFileSync(join(root, "README"), "original\n")
  git(root, "add", "README")
  git(root, "commit", "-qm", "init")
  appendFileSync(join(root, ".git", "info", "exclude"), "\n/.work/\n")
  mkdirSync(join(root, ".work", "wt"), { recursive: true })
  const cwd = join(root, ".work", "wt", "a")
  git(root, "worktree", "add", "-qb", "lane-a", cwd)
  const scope: Scope = {
    base_revision: git(cwd, "rev-parse", "HEAD"), writable_paths: ["README"],
    acceptance_proof: "Run a focused verifier; report command, exit and output",
    attempt_limit: 2, stop_on: "Unexpected dependencies or contract changes",
  }
  return { root, cwd, scope, close: () => rmSync(root, { recursive: true, force: true }) }
}

function recorded(request: LaunchRequest) {
  return { command: true, dir: request.directory, prompt: request.prompt, effort: request.selection.effort,
    readOnly: request.access.kind === "read-only", resume: request.resume, model: request.selection.model }
}

function fake(cwd: string) {
  const calls: unknown[] = []
  let piState = "succeeded", piError: unknown = null
  let variants = ["low", "medium", "high", "xhigh", "max"]
  let devin = false
  let commandAvailable = true, commandDone = false, commandFailure: string | null = null
  let commandFinalText: string | null = null
  let piText = "PROOF: test exit 0\nACCEPTANCE: met"
  let steerData: Record<string, unknown> = { delivered: true, deliveryStatus: "delivered" }
  let model = { providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "high" }
  const api: PiPort = {
    create: async (input) => {
      model = { variant: "high", ...input.model }
      calls.push(input)
      return { id: "ses_fixture" }
    },
    prompt: async (input) => { calls.push(input) },
    steer: async (input) => {
      calls.push({ op: "steer", input })
      return steerData
    },
    get: async () => ({ id: "ses_fixture", model, cwd, outcome: piState, error: piError }),
    active: async () => [],
    inbox: async () => 0,
    messages: async () => ({ text: piText, error: null }),
    interrupt: async () => ({ interrupted: true }),
    models: async () => [
      { id: "muse-spark-1.3-contributor", providerID: "opencode-go" },
      { id: "deepseek-v4.1-flash", providerID: "opencode-go" },
      ...(devin ? [{ id: "swe-2.1", providerID: "devin" }] : []),
    ].map(({ id, providerID }) => ({
      id, providerID, variants: variants.map((variant) => ({ id: variant })),
      enabled: true, status: "active",
    })),
  }
  const command = {
    available: () => commandAvailable,
    start: (request: LaunchRequest): CommandRun => {
      calls.push(recorded(request))
      return { pid: 123, output: "fake", errors: "fake", started_at: "2026-11-09" }
    },
    status: () => commandFailure ?
      { state: "failed", result: { subtype: "error" as const,
        sessionId: "cmd-session", error: commandFailure, finalText: commandFinalText ?? "failed" }, stderr: null } :
      commandDone ?
      { state: "succeeded", result: { subtype: "success" as const,
        sessionId: "cmd-session", finalText: "proof\nACCEPTANCE: met" }, stderr: null } :
      { state: "running", result: null, stderr: null },
    cancel: () => true,
  }
  return {
    api, command, calls,
    failPi: (error: string) => { piState = "failed"; piError = { code: 429, message: error } },
    setPiState: (state: string) => { piState = state },
    setPiText: (text: string) => { piText = text },
    omitGo: () => { variants = [] },
    steerUnacknowledged: (requestId: string) => { steerData = { request_id: requestId, accepted: false, delivery_status: "pending" } },
    withDevin: () => { devin = true },
    noCommand: () => { commandAvailable = false },
    failCommand: (error: string, finalText?: string) => {
      commandFailure = error; commandFinalText = finalText ?? null
    },
    done: () => { commandDone = true },
  }
}
const noCodex = { available: () => false, start: startCodex, status: codexResult, cancel: cancelCodex, session: codexSession }
const commandCalls = (calls: unknown[]) =>
  calls.filter((value): value is ReturnType<typeof recorded> => !!value && typeof value === "object" && "command" in value)
const piCreates = (calls: unknown[]) =>
  calls.filter((value) => !!value && typeof value === "object" && "label" in value)

const admissionPlans: ExecutionPlan[] = [
  { kind: "leaf", target: { executor: "command-code", selection: ROOT_PLANS.worker.command } },
  { kind: "pi-only", pi: [ROOT_PLANS.worker.pi[0]] },
  ROOT_PLANS.worker,
  { ...ROOT_PLANS.worker, kind: "fx-fallback", fx: { provider: "fixture", model: "fixture", effort: "high", runtimeVersion: "0.0.17" } },
]
for (const plan of admissionPlans) {
  for (const outcome of ["owner failure", "save failure", "launch failure", "success"] as const) {
    test(`admission ownership transaction: ${plan.kind}, ${outcome}`, async () => {
      const f = fixture()
      try {
        const m = fake(f.cwd), directory = stateDir(f.cwd)
        const owner = { owner_id: "6ac845d5-1aef-4aa1-8e41-308bc07ca98a", owner_generation: 2 }
        const failure = new Error(outcome)
        let sessionId = "", ownerCalls = 0, launches = 0
        const onLaunch = () => {
          launches++
          const saved = JSON.parse(readFileSync(join(directory, sessionId + ".json"), "utf8"))
          assert.deepEqual(saved.owner, owner)
          assert.equal(saved.plan.kind, plan.kind)
          assert.equal(saved.execution.kind, "transition")
          assert.equal(saved.attempts, 0)
          assert.equal(activeWorktreeOwner(directory, f.cwd), sessionId)
          if (outcome === "launch failure") throw failure
        }
        const bridge = makeHybridBridge(piAdapter({ ...m.api, create: async input => { onLaunch(); return m.api.create(input) } }),
          { ...m.command, start: request => { onLaunch(); return m.command.start(request) } }, noCodex, () => plan)
        hybridOwnerOps(bridge)!.setOwnerResolver(state => {
          ownerCalls++
          assert.equal(state, directory)
          sessionId = activeWorktreeOwner(directory, f.cwd)!
          assert.ok(sessionId)
          assert.equal(existsSync(join(directory, sessionId + ".json")), false)
          if (outcome === "owner failure") throw failure
          if (outcome === "save failure") mkdirSync(join(directory, sessionId + ".json"))
          return owner
        })
        const started = bridge.start(f.cwd, "admission", "worker", f.scope, "Edit README")
        if (outcome === "success") assert.equal((await started).session_id, sessionId)
        else if (outcome === "save failure") await assert.rejects(started, { code: "EISDIR" })
        else await assert.rejects(started, error => error === failure)
        assert.equal(ownerCalls, 1)
        assert.equal(launches, outcome === "success" || outcome === "launch failure" ? 1 : 0)
        const retained = outcome === "success" || (outcome === "launch failure" && plan.kind !== "pi-only")
        assert.equal(activeWorktreeOwner(directory, f.cwd), retained ? sessionId : null)
        assert.equal(readdirSync(directory).some(name => name.endsWith(".tmp")), false)
      } finally { f.close() }
    })
  }
}

function steerable(f: ReturnType<typeof fixture>, m: ReturnType<typeof fake>) {
  const control = { cancelled: false, starts: 0, alwaysRunning: false }
  const command = {
    ...m.command,
    start: (request: LaunchRequest): CommandRun => {
      control.starts++
      const errors = join(f.root, "cmd-" + control.starts + ".stderr")
      writeFileSync(errors, "session: cmd-session\n")
      m.calls.push(recorded(request))
      control.cancelled = false
      return { pid: 9000 + control.starts, output: "fake", errors, started_at: "2026-11-09", proc_start: "1" }
    },
    status: () => control.cancelled && !control.alwaysRunning
      ? { state: "interrupted" as const, result: null, stderr: null }
      : { state: "running" as const, result: null, stderr: null },
    cancel: () => { control.cancelled = true; return true },
  }
  return { command, control }
}

test("model check reports Command Code primary, its pins, and Codex as the final lane", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const expected = [
      ["scout", "meta/muse-ember", "medium"],
      ["mechanic", "meta/muse-ember", "xhigh"],
      ["worker", "deepseek/deepseek-v4.1-flash", "high"],
    ] as const
    for (const [tier, model, effort] of expected) {
      const status = await bridge.modelCheck(f.cwd, tier)
      assert.equal(status.primary.backend, "command-code")
      assert.equal(status.primary.available, true)
      assert.equal(status.codex?.available, false)
      assert.ok(status.command_code)
      assert.equal(status.command_code.model, model)
      assert.equal(status.command_code.effort, effort)
      assert.equal(status.command_code.available, true)
    }
  } finally { f.close() }
})

test("writer prompts permit publishing only the assigned lane branch", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const leaf: ExecutionPlan = { kind: "leaf", target: { executor: "command-code", selection: ROOT_PLANS.worker.command } }
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex, () => leaf)
    await bridge.start(f.cwd, "publish-contract", "worker", f.scope, "Edit README")
    const launches = commandCalls(m.calls)
    assert.equal(launches.length, 1)
    assert.match(launches[0].prompt, /must push the reviewed lane branch before terminal handoff/)
    assert.doesNotMatch(launches[0].prompt, /switch branches, push/)
  } finally { f.close() }
})

test("expert stays on its Devin SWE-2.1 max route and is blocked while Devin bridge lanes are disabled", async () => {
  const devinMax = { providerID: "devin", id: "swe-2.1", variant: "max" }
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    m.withDevin()
    const check = await bridge.modelCheck(f.cwd, "expert")
    assert.deepEqual(check.primary.model, devinMax)
    assert.equal(check.primary.available, false)
    assert.match(JSON.stringify(check.primary), /Devin free-tier bridge lanes are disabled/)
    assert.equal(check.fallback, null)
    assert.equal(check.command_code, null)
    assert.equal(check.codex, null)
    await assert.rejects(bridge.start(f.cwd, "escalate", "expert", f.scope, "Work"), /blocked.*Devin free-tier bridge lanes are disabled/s)
    assert.equal(m.calls.length, 0)
  } finally { f.close() }
})

test("Command Code availability requires the executable behind a PATH shim", async () => {
  const f = fixture(), previous = { HOME: process.env.HOME, PATH: process.env.PATH, XDG_CACHE_HOME: process.env.XDG_CACHE_HOME, SYNC_XSH_CACHE: process.env.SYNC_XSH_CACHE }
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), undefined, noCodex)
    const shims = fileURLToPath(new URL("../../../dotfiles/base/.local/lib/harness-shims", import.meta.url))
    const bin = join(f.root, ".local/bin"), checkout = join(f.root, "usr")
    const checker = join(checkout, "dotfiles/base/.local/bin/harness-enabled")
    mkdirSync(bin, { recursive: true })
    mkdirSync(join(checkout, "dotfiles/base/.local/bin"), { recursive: true })
    mkdirSync(join(checkout, "tools/sync"), { recursive: true })
    mkdirSync(join(checkout, "bootstrap"), { recursive: true })
    writeFileSync(join(checkout, "harnesses.json"), JSON.stringify(ALL_HARNESSES))
    copyFileSync(new URL("../../../dotfiles/base/.local/bin/harness-enabled", import.meta.url), checker)
    for (const name of ["harness_enabled.xsh", "harnesses.xsh"]) {
      copyFileSync(new URL(`../../sync/${name}`, import.meta.url), join(checkout, "tools/sync", name))
    }
    for (const name of ["xsh-run", "xsh-runtime.lock"]) {
      copyFileSync(new URL(`../../../bootstrap/${name}`, import.meta.url), join(checkout, "bootstrap", name))
    }
    symlinkSync(checker, join(bin, "harness-enabled"))
    process.env.SYNC_XSH_CACHE = process.env.SYNC_XSH_CACHE ?? join(previous.XDG_CACHE_HOME ?? join(previous.HOME ?? "", ".cache"), "usr-xsh")
    process.env.HOME = f.root
    process.env.PATH = shims + ":" + previous.PATH
    assert.equal((await bridge.modelCheck(f.cwd, "scout")).command_code?.available, false)

    writeFileSync(join(bin, "cmd"), '#!/bin/sh\n[ "$#" -eq 1 ] && [ "$1" = --version ]\n', { mode: 0o755 })
    assert.equal((await bridge.modelCheck(f.cwd, "scout")).command_code?.available, true)
  } finally {
    for (const [key, value] of Object.entries(previous)) {
      if (value === undefined) delete process.env[key]
      else process.env[key] = value
    }
    f.close()
  }
})


for (const executor of ["codex", "command-code"] as const) {
  test(`a restarted ${executor} retains its admitted pair after a policy change`, async () => {
    const f = fixture()
    try {
      const oldPin: CliPin = { model: "fixture-before", effort: "high" }
      const newPin: CliPin = { model: "fixture-after", effort: "medium" }
      const plan: RootPlan = ROOT_PLANS.worker
      const withPin = (pin: CliPin): RootPlan => ({ ...plan, [executor === "codex" ? "codex" : "command"]: pin })
      const m = fake(f.cwd)
      const codex = executor === "codex" ? { ...m.command, available: () => true, session: () => "cmd-session" } : noCodex
      if (executor === "codex") { m.noCommand(); m.omitGo() }
      const before = makeHybridBridge(piAdapter(m.api), m.command, codex, () => withPin(oldPin))
      const task = await before.start(f.cwd, "snapshot", "worker", f.scope, "Verify the pin")
      assert.equal(task.backend, executor)
      m.done()
      const after = makeHybridBridge(piAdapter(m.api), m.command, codex, () => withPin(newPin))
      assert.equal((await after.status(f.cwd, task.session_id)).model, "fixture-before")
      await after.resume(f.cwd, task.session_id, "Recheck the same work")
      const launches = commandCalls(m.calls)
      assert.equal(launches.length, 2)
      for (const launch of launches) {
        assert.match(JSON.stringify(launch), /"model":"fixture-before"/)
        assert.match(JSON.stringify(launch), /"effort":"high"/)
      }
    } finally { f.close() }
  })
}

test("pending Pi fallback uses its admitted plan after restart, not the new policy", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const before = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await before.start(f.cwd, "snapshot", "scout", { ...f.scope, writable_paths: [] }, "Inspect README")
    m.failCommand("quota exhausted")
    const changedPlan: RootPlan = ROOT_PLANS.scout
    const after = makeHybridBridge(piAdapter(m.api), m.command, noCodex, 
      () => ({ ...changedPlan, pi: [{ providerID: "opencode-go", id: "unavailable-new-model", variant: "high" }] }))
    const status = await after.status(f.cwd, task.session_id)
    assert.equal(status.backend, "pi")
    assert.deepEqual(status.model, { providerID: "opencode-go", id: "muse-spark-1.3-contributor", variant: "medium" })
    assert.equal(piCreates(m.calls).length, 1)
  } finally { f.close() }
})

test("Pi dispatches surface the tier run deadline; Codex and Command Code stay unbounded", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    m.noCommand()
    const started = await bridge.start(f.cwd, "pi-deadline", "worker", f.scope, "Edit README")
    assert.equal(started.backend, "pi")
    assert.equal(started.run_deadline_ms, PI_RUN_DEADLINE_MS)
    const status = await bridge.status(f.cwd, started.session_id)
    assert.equal(status.run_deadline_ms, PI_RUN_DEADLINE_MS)
  } finally { f.close() }
  const g = fixture()
  try {
    const m = fake(g.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const started = await bridge.start(g.cwd, "cmd-unbounded", "worker", g.scope, "Edit README")
    assert.equal(started.backend, "command-code")
    assert.equal(started.run_deadline_ms, null)
    const status = await bridge.status(g.cwd, started.session_id)
    assert.equal(status.run_deadline_ms, null)
  } finally { g.close() }
})

test("a deadline-expired Pi run reports timed_out and releases the worktree lease", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    m.noCommand()
    const started = await bridge.start(f.cwd, "deadline-hit", "worker", f.scope, "Edit README")
    assert.equal(started.backend, "pi")
    m.setPiState("timed_out")
    const status = await bridge.status(f.cwd, started.session_id)
    assert.equal(status.state, "timed_out")
    assert.equal(status.run_deadline_ms, PI_RUN_DEADLINE_MS)
    const next = await bridge.start(f.cwd, "after-timeout", "worker", f.scope, "Edit README")
    assert.equal(next.status, "admitted")
  } finally { f.close() }
})

test("Command Code scout and mechanic use Ember medium and xhigh, even when Go has no models", async () => {
  for (const [tier, effort] of [["scout", "medium"], ["mechanic", "xhigh"]] as const) {
    const f = fixture()
    try {
      const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
      m.omitGo()
      const scope = tier === "scout" ? { ...f.scope, writable_paths: [] } : f.scope
      const started = await bridge.start(f.cwd, tier, tier, scope, "Provide evidence")
      assert.equal(started.backend, "command-code")
      assert.equal(started.fallback_reason, null)
      assert.equal(commandCalls(m.calls).length, 1)
      assert.equal(piCreates(m.calls).length, 0)
      assert.match(JSON.stringify(commandCalls(m.calls)[0]), /"model":"meta\/muse-ember"/)
      assert.match(JSON.stringify(commandCalls(m.calls)[0]), new RegExp('"effort":"' + effort + '"'))
      m.done()
      const result = await bridge.status(f.cwd, started.session_id)
      assert.equal(result.model, "meta/muse-ember")
      assert.equal(result.effort, effort)
    } finally { f.close() }
  }
})

test("model-check lists selectable routes per tier and keeps scout/mechanic off disabled Command Code", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const switches = { ...ALL_HARNESSES, "command-code": false }
    const bridge = makeRuntimeBridge(piAdapter(m.api), m.command, noCodex, undefined, undefined, switches)
    const expected = {
      scout: [["pi", true], ["codex", false]],
      mechanic: [["pi", true], ["codex", false]],
      worker: [["pi", true], ["codex", false], ["ember", false]],
      expert: [["pi", true]],
    } as const
    for (const [tier, routes] of Object.entries(expected)) {
      const check = await bridge.modelCheck(f.cwd, tier)
      assert.deepEqual(check.selectable.map((route: { id: string; default: boolean }) => [route.id, route.default]), routes, tier)
    }
    const worker = await bridge.modelCheck(f.cwd, "worker")
    assert.equal(worker.primary.backend, "pi")
    assert.equal(worker.command_code, null)
    const ember = worker.selectable.find((route: { id: string }) => route.id === "ember") as { model?: string; effort?: string; optIn?: boolean; default?: boolean; available?: boolean; issue?: string } | undefined
    assert.equal(ember?.model, "meta/muse-ember")
    assert.equal(ember?.effort, "max")
    assert.equal(ember?.optIn, true)
    assert.equal(ember?.default, false)
    assert.equal(ember?.available, true)
    assert.equal(ember?.issue, undefined)
  } finally { f.close() }
})

test("model-check reports opt-in Ember availability from the CLI probe and exhaustion records", async () => {
  const unavailable = fixture()
  try {
    const m = fake(unavailable.cwd)
    m.noCommand()
    const switches = { ...ALL_HARNESSES, "command-code": false }
    const bridge = makeRuntimeBridge(piAdapter(m.api), m.command, noCodex, undefined, undefined, switches)
    const ember = (await bridge.modelCheck(unavailable.cwd, "worker")).selectable.find((route: { id: string }) => route.id === "ember") as { available?: boolean; issue?: string } | undefined
    assert.equal(ember?.available, false)
    assert.match(ember?.issue ?? "", /Command Code CLI is unavailable/)
  } finally { unavailable.close() }
  const exhausted = fixture()
  try {
    const m = fake(exhausted.cwd)
    const switches = { ...ALL_HARNESSES, "command-code": false }
    const bridge = makeRuntimeBridge(piAdapter(m.api), m.command, noCodex, undefined, undefined, switches)
    mkdirSync(stateDir(exhausted.cwd), { recursive: true })
    writeFileSync(join(stateDir(exhausted.cwd), "exhaustion.json"), JSON.stringify({
      schema_version: 1,
      routes: { "command-code:*": { until: Date.now() + 3_600_000, reason: "Error: Insufficient credits", recorded_at: new Date().toISOString() } },
    }))
    const ember = (await bridge.modelCheck(exhausted.cwd, "worker")).selectable.find((route: { id: string }) => route.id === "ember") as { available?: boolean; issue?: string } | undefined
    assert.equal(ember?.available, false)
    assert.match(ember?.issue ?? "", /Exhausted.*Insufficient credits/)
  } finally { exhausted.close() }
})

test("worker route selection admits Ember at max while top-level Command Code stays disabled", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const switches = { ...ALL_HARNESSES, "command-code": false }
    const bridge = makeRuntimeBridge(piAdapter(m.api), m.command, noCodex, undefined, undefined, switches)
    const started = await bridge.start(f.cwd, "ember lane", "worker", f.scope, "Edit README", "ember")
    assert.equal(started.backend, "command-code")
    assert.equal(started.route_id, "ember")
    assert.equal(started.selected_route_id, "ember")
    const launches = commandCalls(m.calls)
    assert.equal(launches.length, 1)
    assert.equal(launches[0].model, "meta/muse-ember")
    assert.equal(launches[0].effort, "max")
    m.done()
    const status = await bridge.status(f.cwd, started.session_id)
    assert.equal(status.model, "meta/muse-ember")
    assert.equal(status.effort, "max")
    assert.equal(status.route_id, "ember")
    const saved = JSON.parse(readFileSync(join(stateDir(f.cwd), started.session_id + ".json"), "utf8"))
    assert.equal(saved.route_id, "ember")
    assert.deepEqual(saved.plan.command, { model: "meta/muse-ember", effort: "max" })
    assert.equal(saved.plan.bridgeCommand, true)
    await bridge.resume(f.cwd, started.session_id, "Refine the same proof")
    const resumed = commandCalls(m.calls)
    assert.equal(resumed.length, 2)
    assert.equal(resumed[1].model, "meta/muse-ember")
    assert.equal(resumed[1].effort, "max")
  } finally { f.close() }
})

test("an explicit Ember selection that is unavailable or exhausted fails admission and unknown routes are rejected", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.noCommand()
    const switches = { ...ALL_HARNESSES, "command-code": false }
    const bridge = makeRuntimeBridge(piAdapter(m.api), m.command, recordingCodex(m), undefined, undefined, switches)
    await assert.rejects(bridge.start(f.cwd, "ember lane", "worker", f.scope, "Edit README", "ember"),
      /Selected route ember \(meta\/muse-ember \(max\)\) is unavailable: Command Code CLI is unavailable; admission failed without fallback\./)
    assert.equal(commandCalls(m.calls).length, 0)
    assert.equal(piCreates(m.calls).length, 0)
    assert.equal(codexCalls(m.calls).length, 0)
    mkdirSync(stateDir(f.cwd), { recursive: true })
    writeFileSync(join(stateDir(f.cwd), "exhaustion.json"), JSON.stringify({
      schema_version: 1,
      routes: { "command-code:*": { until: Date.now() + 3_600_000, reason: "Error: Insufficient credits", recorded_at: new Date().toISOString() } },
    }))
    await assert.rejects(bridge.start(f.cwd, "ember lane", "worker", f.scope, "Edit README", "ember"),
      /Selected route ember \(meta\/muse-ember \(max\)\) is exhausted: .*Insufficient credits.*; admission failed without fallback\./)
    assert.equal(commandCalls(m.calls).length, 0)
    assert.equal(piCreates(m.calls).length, 0)
    await assert.rejects(bridge.start(f.cwd, "bad route", "worker", f.scope, "Edit README", "gpt-6.3-astra"),
      /not admitted for this tier plan; selectable routes: pi, codex, ember/)
    await assert.rejects(bridge.start(f.cwd, "bad route", "worker", f.scope, "Edit README", "deepseek"),
      /not admitted for this tier plan; selectable routes: pi, codex, ember/)
    await assert.rejects(bridge.start(f.cwd, "bad route", "scout", { ...f.scope, writable_paths: [] }, "Inspect", "ember"),
      /not admitted for this tier plan; selectable routes: pi, codex/)
  } finally { f.close() }
})

test("explicit Pi route selection settles finished leases and checks exhaustion records", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const switches = { ...ALL_HARNESSES, "command-code": false }
    const bridge = makeRuntimeBridge(piAdapter(m.api), m.command, recordingCodex(m), undefined, undefined, switches)
    const first = await bridge.start(f.cwd, "first", "worker", f.scope, "Edit README")
    assert.equal(first.backend, "pi")
    const second = await bridge.start(f.cwd, "second", "worker", f.scope, "Edit README", "pi")
    assert.equal(second.backend, "pi")
    assert.equal(second.route_id, "pi")
    assert.equal(second.selected_route_id, "pi")
    assert.equal(piCreates(m.calls).length, 2)
  } finally { f.close() }
  const exhausted = fixture()
  try {
    const m = fake(exhausted.cwd)
    const switches = { ...ALL_HARNESSES, "command-code": false }
    const bridge = makeRuntimeBridge(piAdapter(m.api), m.command, recordingCodex(m), undefined, undefined, switches)
    mkdirSync(stateDir(exhausted.cwd), { recursive: true })
    writeFileSync(join(stateDir(exhausted.cwd), "exhaustion.json"), JSON.stringify({
      schema_version: 1,
      routes: { "pi:opencode-go/deepseek-v4.1-flash": { until: Date.now() + 3_600_000, reason: "quota exceeded", recorded_at: new Date().toISOString() } },
    }))
    await assert.rejects(bridge.start(exhausted.cwd, "pi exhausted", "worker", exhausted.scope, "Edit README", "pi"),
      /Selected route pi \(opencode-go\/deepseek-v4\.1-flash \(high\)\) is exhausted: .*quota exceeded.*; admission failed without fallback\./)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { exhausted.close() }
})

test("an explicit Ember failure before edits continues on Pi and emits a distinct replacement notice", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const switches = { ...ALL_HARNESSES, "command-code": false }
    const bridge = makeRuntimeBridge(piAdapter(m.api), m.command, noCodex, undefined, undefined, switches)
    const started = await bridge.start(f.cwd, "ember lane", "worker", f.scope, "Edit README", "ember")
    assert.equal(started.backend, "command-code")
    m.failCommand("Error: Insufficient credits for Command Code.\nBuy extra usage (pay-as-you-go at API cost, zero markup) or upgrade: https://commandcode.ai/billing")
    const status = await bridge.status(f.cwd, started.session_id)
    assert.equal(status.backend, "pi")
    assert.equal(status.route_id, "pi")
    assert.equal(status.selected_route_id, "ember")
    assert.match(status.fallback_reason ?? "", /Primary Command Code provider\/model unavailable; continued on an approved Pi provider before edits/)
    assert.match(status.fallback_notice ?? "", /ember/)
    assert.match(status.fallback_notice ?? "", /replaced/i)
    assert.match(status.fallback_notice ?? "", /credit\/billing/)
    assert.doesNotMatch(status.fallback_notice ?? "", /needs no parent action/)
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(piCreates(m.calls).length, 1)
  } finally { f.close() }
})

test("missing Command Code starts exactly the pinned Contributor fallback", async () => {
  for (const [tier, variant] of [["scout", "medium"], ["mechanic", "high"]] as const) {
    const f = fixture()
    try {
      const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
      m.noCommand()
      const scope = tier === "scout" ? { ...f.scope, writable_paths: [] } : f.scope
      const started = await bridge.start(f.cwd, tier, tier, scope, "Find proof")
      assert.equal(started.backend === "pi", true)
      assert.match(started.fallback_notice ?? "", /needs no parent action/)
      const result = await bridge.status(f.cwd, started.session_id)
      assert.equal(commandCalls(m.calls).length, 0)
      assert.equal(piCreates(m.calls).length, 1)
      assert.deepEqual(result.model, { providerID: "opencode-go", id: "muse-spark-1.3-contributor", variant })
    } finally { f.close() }
  }
})

test("Command quota failure on a clean worktree switches once to OpenCode Go", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const started = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    m.failCommand("quota exceeded, allowance exhausted")
    const result = await bridge.status(f.cwd, started.session_id)
    assert.equal(result.backend, "pi")
    assert.equal(result.state, "succeeded")
    assert.equal(result.error, null)
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(piCreates(m.calls).length, 1)
  } finally { f.close() }
})

test("known-exhausted Command Code and OpenCode Go are skipped at the next admission", async () => {
  const f = fixture()
  const second = join(f.root, ".work", "wt", "b")
  git(f.root, "worktree", "add", "-qb", "lane-b", second)
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, recordingCodex(m))
    const first = await bridge.start(f.cwd, "edit", "worker", f.scope, "Do scoped work")
    assert.equal(first.backend, "command-code")

    m.failCommand("Insufficient credits")
    assert.equal((await bridge.status(f.cwd, first.session_id)).backend, "pi")

    m.failPi("opencode API error (429): GoUsageLimitError - monthly, resets in 5d")
    assert.equal((await bridge.status(f.cwd, first.session_id)).backend, "codex")

    const next = await bridge.start(second, "next", "worker", f.scope, "Do scoped work")
    assert.equal(next.backend, "codex")
    assert.match(next.fallback_notice ?? "", /skipped at admission/)
    assert.match(next.fallback_notice ?? "", /opencode-go/)
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(piCreates(m.calls).length, 1)
    assert.equal(codexCalls(m.calls).length, 2)
  } finally { f.close() }
})

test("a credit failure on one Command Code model skips every Command Code model at the next admission", async () => {
  const f = fixture()
  const second = join(f.root, ".work", "wt", "b")
  git(f.root, "worktree", "add", "-qb", "lane-b", second)
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const first = await bridge.start(f.cwd, "edit", "worker", f.scope, "Do scoped work")
    assert.equal(first.backend, "command-code")

    m.failCommand("Error: Insufficient credits for Command Code.\nBuy extra usage (pay-as-you-go at API cost, zero markup) or upgrade: https://commandcode.ai/billing")
    const fallen = await bridge.status(f.cwd, first.session_id)
    assert.equal(fallen.backend, "pi")

    // The credit failure is recorded once, account-wide, with its reason: the per-model key is never written.
    const stored: unknown = JSON.parse(readFileSync(join(stateDir(f.cwd), "exhaustion.json"), "utf8")) as unknown
    const routes = (stored as { routes: Record<string, { reason: string; until: number }> }).routes
    assert.match(routes["command-code:*"]?.reason ?? "", /Insufficient credits/)
    assert.ok(routes["command-code:*"].until > Date.now() + 23 * 3_600_000)
    assert.equal(routes["command-code:deepseek/deepseek-v4.1-flash"], undefined)

    // A mechanic admission pins a different Command Code model (meta/muse-ember) and must still skip it.
    const next = await bridge.start(second, "next", "mechanic", f.scope, "Do scoped work")
    assert.equal(next.backend, "pi")
    assert.match(next.fallback_notice ?? "", /skipped at admission/)
    assert.match(next.fallback_notice ?? "", /command-code/)
    assert.match(next.fallback_notice ?? "", /Insufficient credits/)
    assert.equal(commandCalls(m.calls).length, 1)
  } finally { f.close() }
})

test("explicit model-not-found error allows a single Go fallback", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "read", "scout", { ...f.scope, writable_paths: [] }, "Locate evidence")
    m.failCommand("model not found")
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.backend, "pi")
  } finally { f.close() }
})

test("quota in task prose is not a provider error and never causes fallback", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    m.failCommand("ordinary task failure", "The project's quota assertion failed")
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.backend, "command-code")
    assert.equal(status.state, "failed")
    assert.equal(status.fallback_reason, null)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})

test("Command quota after edits cannot replay partial work on Go", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    writeFileSync(join(f.cwd, "README"), "partial\n")
    m.failCommand("rate limit exceeded")
    const result = await bridge.status(f.cwd, task.session_id)
    assert.equal(result.backend, "command-code")
    assert.equal(result.state, "blocked_partial_work")
    assert.match(result.fallback_notice ?? "", /decide manually/)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})

test("Command Code's own state directory is bookkeeping: a credit failure that leaves only it still falls back and clears it", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    mkdirSync(join(f.cwd, ".commandcode", "taste"), { recursive: true })
    writeFileSync(join(f.cwd, ".commandcode", "taste", "taste.md"), "learned\n")
    m.failCommand("Error: Insufficient credits for Command Code.\nBuy extra usage (pay-as-you-go at API cost, zero markup) or upgrade: https://commandcode.ai/billing")
    const result = await bridge.status(f.cwd, task.session_id)
    assert.equal(result.backend, "pi")
    assert.notEqual(result.state, "blocked_partial_work")
    assert.match(result.fallback_notice ?? "", /needs no parent action/)
    assert.deepEqual(result.changed_paths, [])
    assert.equal(existsSync(join(f.cwd, ".commandcode")), false)
    assert.equal(piCreates(m.calls).length, 1)
  } finally { f.close() }
})

test("Command Code's state directory does not hide a real edit: tracked work beside it still blocks fallback", async () => {
  const f = fixture()
  try {
    mkdirSync(join(f.cwd, ".commandcode"))
    writeFileSync(join(f.cwd, ".commandcode", "settings.json"), "{}\n")
    git(f.cwd, "add", ".commandcode/settings.json")
    git(f.cwd, "commit", "-qm", "track command code settings")
    const scope = { ...f.scope, base_revision: git(f.cwd, "rev-parse", "HEAD") }
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "fix", "worker", scope, "Edit README")
    mkdirSync(join(f.cwd, ".commandcode", "taste"), { recursive: true })
    writeFileSync(join(f.cwd, ".commandcode", "taste", "taste.md"), "learned\n")
    writeFileSync(join(f.cwd, ".commandcode", "settings.json"), '{"edited":true}\n')
    m.failCommand("rate limit exceeded")
    const result = await bridge.status(f.cwd, task.session_id)
    assert.equal(result.backend, "command-code")
    assert.equal(result.state, "blocked_partial_work")
    assert.deepEqual(result.changed_paths, [".commandcode/settings.json"])
    assert.equal(existsSync(join(f.cwd, ".commandcode", "settings.json")), true)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})

test("cancel releases a blocked_partial_work lease after the parent preserves the work", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    writeFileSync(join(f.cwd, "README"), "partial\n")
    m.failCommand("rate limit exceeded")
    const blocked = await bridge.status(f.cwd, task.session_id)
    assert.equal(blocked.state, "blocked_partial_work")
    const leaseDir = stateDir(f.cwd)
    assert.equal(activeWorktreeOwner(leaseDir, f.cwd), task.session_id)
    const cancel = await bridge.cancel(f.cwd, task.session_id)
    assert.equal(cancel.released, true)
    assert.equal(cancel.interrupted, false)
    assert.equal(activeWorktreeOwner(leaseDir, f.cwd), null)
    assert.equal((await bridge.status(f.cwd, task.session_id)).state, "cancelled")
    git(f.cwd, "checkout", "--", "README")
    const again = await bridge.start(f.cwd, "next", "worker", f.scope, "Edit README")
    assert.ok(again.session_id)
  } finally { f.close() }
})

test("unavailable Go fallback blocks and stays blocked without polling retries", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    m.omitGo()
    const task = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    m.failCommand("quota exhausted")
    const first = await bridge.status(f.cwd, task.session_id)
    assert.equal(first.state, "blocked_fallback")
    assert.match(first.fallback_notice ?? "", /Pi fallback blocked/)
    const second = await bridge.status(f.cwd, task.session_id)
    assert.equal(second.state, "blocked_fallback")
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(piCreates(m.calls).length, 0)
    await assert.rejects(bridge.start(f.cwd, "other", "worker", f.scope, "Edit README"), /active worker/)
  } finally { f.close() }
})

test("a failing Go fallback never restarts Command Code", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    m.noCommand()
    const task = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    m.failPi("quota exceeded")
    const result = await bridge.status(f.cwd, task.session_id)
    assert.equal(result.backend, "pi")
    assert.equal(result.state, "failed")
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { f.close() }
})

test("Go fallback failure on a provider usage limit reports a terminal, action-required notice", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    m.noCommand()
    const task = await bridge.start(f.cwd, "read", "scout", { ...f.scope, writable_paths: [] }, "Provide evidence")
    assert.equal(task.backend, "pi")
    m.failPi("opencode API error (429): FreeUsageLimitError - Free usage limit reached")
    const result = await bridge.status(f.cwd, task.session_id)
    assert.equal(result.backend, "pi")
    assert.equal(result.state, "failed")
    assert.match(result.fallback_notice ?? "", /every pinned lane is exhausted/)
    assert.equal(/task continues on/i.test(result.fallback_notice ?? ""), false)
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { f.close() }
})

test("uncertain Command termination must not start another provider", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const command = { ...m.command,
      status: () => ({ state: "unknown_or_interrupted", result: null, stderr: "quota exhausted" }) }
    const bridge = makeHybridBridge(piAdapter(m.api), command, noCodex)
    const task = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    const result = await bridge.status(f.cwd, task.session_id)
    assert.equal(result.backend, "command-code")
    assert.equal(result.state, "unknown_or_interrupted")
    assert.equal(piCreates(m.calls).length, 0)
    await assert.rejects(bridge.start(f.cwd, "other", "worker", f.scope, "Edit README"), /active worker/)
  } finally { f.close() }
})

test("two overlapping status requests cannot duplicate a Go fallback", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    m.failCommand("quota exhausted")
    const results = await Promise.allSettled([
      bridge.status(f.cwd, task.session_id),
      bridge.status(f.cwd, task.session_id),
    ])
    assert.equal(results.filter((x) => x.status === "fulfilled").length, 1)
    const rejected = results.find((x) => x.status === "rejected")
    assert.ok(rejected && rejected.status === "rejected")
    assert.match(String(rejected.reason), /transition in progress/)
    assert.equal(piCreates(m.calls).length, 1)
    assert.equal(commandCalls(m.calls).length, 1)
  } finally { f.close() }
})

test("fallback Pi writer still blocks out-of-scope edits", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    m.noCommand()
    const task = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    writeFileSync(join(f.cwd, "README"), "changed\n")
    writeFileSync(join(f.cwd, "unrelated"), "bad\n")
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.acceptance_blocked, true)
    assert.deepEqual(status.out_of_scope_paths, ["unrelated"])
    await assert.rejects(bridge.resume(f.cwd, task.session_id, "fix tests"),
      /out-of-scope: unrelated/)
  } finally { f.close() }
})

test("invalid scopes, unapproved tiers and dirty worktrees fail before any execution", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    await assert.rejects(bridge.start(f.cwd, "x", "worker",
      { ...f.scope, writable_paths: ["../secret"] }, "x"), /Invalid writable path/)
    await assert.rejects(bridge.start(f.cwd, "x", "scout", f.scope, "x"), /scouts are read-only/)
    await assert.rejects(bridge.start(f.cwd, "x", "titan", f.scope, "x"), /Unknown bridge tier/)
    writeFileSync(join(f.cwd, "untracked"), "bad")
    await assert.rejects(bridge.start(f.cwd, "x", "worker", f.scope, "x"), /clean/)
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { f.close() }
})

test("Command correction resumes the same pinned Ember session, with a bounded attempt count", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "mechanical", "mechanic", f.scope, "Edit README")
    m.done()
    await bridge.resume(f.cwd, task.session_id, "Recheck the change")
    const calls = commandCalls(m.calls)
    assert.equal(calls.length, 2)
    assert.ok(calls.every((x) => JSON.stringify(x).includes('"model":"meta/muse-ember"')))
    assert.ok(calls.every((x) => JSON.stringify(x).includes('"effort":"xhigh"')))
    assert.match(JSON.stringify(calls[1]), /"resume":"cmd-session"/)
    await assert.rejects(bridge.resume(f.cwd, task.session_id, "third attempt"), /attempt limit/)
  } finally { f.close() }
})

test("parent can extend a session's attempt limit by at most two", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "fix", "worker", { ...f.scope, attempt_limit: 1 }, "Edit README")
    m.done()
    await assert.rejects(bridge.resume(f.cwd, task.session_id, "fix"), /attempt limit/)
    await bridge.resume(f.cwd, task.session_id, "fix", { extend_attempts: 2, extension_reason: "Reviewed correction" })
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.attempt_extensions, 2)
    m.done()
    await assert.rejects(bridge.resume(f.cwd, task.session_id, "fix", { extend_attempts: 1, extension_reason: "again" }), /extension limit/)
  } finally { f.close() }
})

test("Command turn cap continuation does not consume the normal retry budget", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const command = { ...m.command, status: () =>
      ({ state: "turn_limit", result: { subtype: "max_turns" as const,
        sessionId: "cmd-session", finalText: "partial" }, stderr: null }) }
    const bridge = makeHybridBridge(piAdapter(m.api), command, noCodex)
    const task = await bridge.start(f.cwd, "fix", "worker", { ...f.scope, attempt_limit: 1 }, "Edit README")
    const initial = await bridge.status(f.cwd, task.session_id)
    assert.equal(initial.continuations, 0)
    assert.equal(initial.continuation_limit, TURN_LIMIT_CONTINUATIONS)
    await bridge.resume(f.cwd, task.session_id, "continue")
    await bridge.resume(f.cwd, task.session_id, "continue")
    const continued = commandCalls(m.calls).filter((c) => JSON.stringify(c).includes("CONTINUE THE SAME TASK"))
    assert.equal(continued.length, 2)
    await assert.rejects(bridge.resume(f.cwd, task.session_id, "continue"), /continuation limit/)
    const final = await bridge.status(f.cwd, task.session_id)
    assert.equal(final.continuations, 2)
    assert.equal(final.continuation_limit, TURN_LIMIT_CONTINUATIONS)
  } finally { f.close() }
})

test("worker_steer interrupts a running Command Code run, proves termination, and resumes its session without an attempt", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const { command } = steerable(f, m)
    const bridge = makeHybridBridge(piAdapter(m.api), command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", { ...f.scope, attempt_limit: 1 }, "Edit README")
    const steered = await bridge.steer(f.cwd, task.session_id, "Also check the edge case")
    assert.equal(steered.status, "steered")
    assert.equal(steered.interrupted, true)
    assert.equal(steered.steers, 1)
    assert.equal(steered.steer_limit, STEER_LIMIT)
    const calls = commandCalls(m.calls)
    assert.equal(calls.length, 2)
    assert.match(JSON.stringify(calls[1]), /"resume":"cmd-session"/)
    assert.match(JSON.stringify(calls[1]),
      /PARENT STEERING \(same scope and write boundaries\): Also check the edge case/)
    assert.match(JSON.stringify(calls[1]), /You execute a single scoped task/)
    const saved = JSON.parse(readFileSync(
      join(f.root, ".work", "worker-bridge", task.session_id + ".json"), "utf8")) as { attempts: number; steers?: number }
    assert.equal(saved.attempts, 1)
    assert.equal(saved.steers, 1)
    await bridge.steer(f.cwd, task.session_id, "Second bounded steer")
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.steers, 2)
    assert.equal(status.steer_limit, STEER_LIMIT)
    await assert.rejects(bridge.steer(f.cwd, task.session_id, "Third steer"), /Steer limit/)
    assert.equal(commandCalls(m.calls).length, 3)
  } finally { f.close() }
})

test("pending steer is visible, refuses another, and reconciles an abandoned caller", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), { command } = steerable(f, m)
    const bridge = makeHybridBridge(piAdapter(m.api), command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    const file = join(f.root, ".work", "worker-bridge", task.session_id + ".json")
    const record = JSON.parse(readFileSync(file, "utf8"))
    record.pending_steer = { note: "focus", requested_at: "2026-01-01T00:00:00Z", phase: "signaling", caller_pid: process.pid, previous_output: record.execution.run.output }
    writeFileSync(file, JSON.stringify(record))
    const snapshot = await inspectStored(join(f.root, ".work", "worker-bridge"), task.session_id, { api: piAdapter(m.api), command, codex: noCodex })
    assert.equal(snapshot.pending_steer?.note, "focus")
    assert.equal((await bridge.status(f.cwd, task.session_id)).pending_steer?.note, "focus")
    await assert.rejects(bridge.steer(f.cwd, task.session_id, "again"), /steer.*pending/i)
    record.pending_steer.caller_pid = 99999999
    writeFileSync(file, JSON.stringify(record))
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.pending_steer, null)
    assert.equal(status.last_steer?.outcome, "failed")
    record.pending_steer.phase = "relaunching"
    record.execution.run.output = "relaunched"
    writeFileSync(file, JSON.stringify(record))
    const completed = await bridge.status(f.cwd, task.session_id)
    assert.equal(completed.last_steer?.outcome, "completed")
  } finally { f.close() }
})

test("steer recovery adopts planned replacement events and preserves the original when no launch occurred", async () => {
  for (const launched of [true, false]) {
    const f = fixture()
    try {
      const m = fake(f.cwd), { command } = steerable(f, m)
      const bridge = makeHybridBridge(piAdapter(m.api), command, noCodex)
      const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
      const directory = join(f.root, ".work", "worker-bridge"), file = join(directory, task.session_id + ".json")
      const record = JSON.parse(readFileSync(file, "utf8")), original = record.execution.run
      const planned = { output: join(directory, "planned.ndjson"), errors: join(directory, "planned.stderr"), started_at: new Date().toISOString() }
      record.pending_steer = { note: "focus", requested_at: new Date().toISOString(), phase: "relaunching", caller_pid: 99999999, previous_output: original.output, planned_run: planned }
      writeFileSync(file, JSON.stringify(record))
      if (launched) {
        writeFileSync(planned.output + ".pid", String(process.pid))
        writeFileSync(planned.output, '{"type":"event"}\n')
      }
      const result = await bridge.status(f.cwd, task.session_id)
      assert.equal(result.last_steer?.outcome, launched ? "completed" : "failed")
      const saved = JSON.parse(readFileSync(file, "utf8"))
      assert.equal(saved.execution.run.output, launched ? planned.output : original.output)
    } finally { f.close() }
  }
})

test("steer recovers when its caller exits immediately after spawning the replacement", async () => {
  const f = fixture()
  let replacement: number | undefined
  try {
    const m = fake(f.cwd), { command } = steerable(f, m)
    const bridge = makeHybridBridge(piAdapter(m.api), command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    const hybrid = new URL("./harness-fixtures.ts", import.meta.url).href
    const adapter = new URL("../src/pi-adapter.ts", import.meta.url).href
    const replacementCode = 'const fs=require("fs");fs.writeFileSync(process.argv[1],JSON.stringify({type:"event"})+"\\n");setInterval(()=>{},1000)'
    const script = `
      import { spawn } from "node:child_process";
      import { writeFileSync } from "node:fs";
      import { makeHybridBridge } from ${JSON.stringify(hybrid)};
      import { piAdapter } from ${JSON.stringify(adapter)};
      let stopped = false;
      const command = {
        available: () => true,
        status: () => ({ state: stopped ? "interrupted" : "running", result: null, stderr: null }),
        cancel: () => { stopped = true; return true },
        start: ({ planned_run }) => {
          const code = ${JSON.stringify(replacementCode)};
          const wrapper = '/bin/sleep 3; printf "%s\\n" "$$" > "$1"; shift; exec "$@"';
          const child = spawn('/bin/sh', ['-c', wrapper, 'bridge-launch', planned_run.output + '.pid', process.execPath, '-e', code, planned_run.output], { detached: true, stdio: 'ignore' });
          child.unref();
          writeFileSync(process.argv[3], String(child.pid));
          process.exit(87);
        },
      };
      const codex = { ...command, available: () => false, session: () => null };
      await makeHybridBridge(piAdapter({}), command, codex).steer(process.argv[1], process.argv[2], "focus");
    `
    const pidFile = join(f.root, ".work", "replacement-pid")
    const caller = spawnSync(process.execPath, ["--experimental-strip-types", "--input-type=module", "-e", script, f.cwd, task.session_id, pidFile], { encoding: "utf8", timeout: 10000 })
    assert.equal(caller.status, 87, caller.stderr)
    replacement = Number(readFileSync(pidFile, "utf8"))
    const file = join(f.root, ".work", "worker-bridge", task.session_id + ".json")
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.last_steer?.outcome, "completed")
    assert.equal(JSON.parse(readFileSync(file, "utf8")).execution.run.pid, replacement)
  } finally {
    if (replacement) { try { process.kill(-replacement, "SIGTERM") } catch {} }
    f.close()
  }
})

test("a slow git phase cannot hold steer beyond its overall deadline", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), { command } = steerable(f, m)
    const bridge = makeHybridBridge(piAdapter(m.api), command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    const gitPath = execFileSync("sh", ["-c", "command -v git"], { encoding: "utf8" }).trim()
    const bin = join(f.root, ".work", "slow-bin")
    mkdirSync(bin)
    const fakeGit = join(bin, "git")
    writeFileSync(fakeGit, '#!/bin/sh\n/bin/sleep 1\nexec ' + JSON.stringify(gitPath) + ' "$@"\n')
    chmodSync(fakeGit, 0o755)
    const hybrid = new URL("./harness-fixtures.ts", import.meta.url).href
    const adapter = new URL("../src/pi-adapter.ts", import.meta.url).href
    const script = `import { makeHybridBridge } from ${JSON.stringify(hybrid)};
      import { piAdapter } from ${JSON.stringify(adapter)};
      const c = { available: () => true, status: () => ({state:"running", result:null, stderr:null}), cancel: () => true, start: () => { throw Error("unexpected launch") } };
      const x = { ...c, available: () => false, session: () => null };
      try { await makeHybridBridge(piAdapter({}), c, x).steer(process.argv[1], process.argv[2], "focus") }
      catch (error) { process.stderr.write(String(error)); }
    `
    const start = Date.now()
    const child = spawnSync(process.execPath, ["--experimental-strip-types", "--input-type=module", "-e", script, f.cwd, task.session_id], {
      encoding: "utf8", timeout: 15000, env: { ...process.env, PATH: bin + ":" + process.env.PATH },
    })
    assert.equal(child.status, 0, child.stderr || String(child.error))
    assert.match(child.stderr, /deadline|timed out|ETIMEDOUT|SIGTERM/i)
    assert.ok(Date.now() - start < 15000)
  } finally { f.close() }
})

test("steer persists each phase under its session lock before the next effect", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), { command: original } = steerable(f, m), phases: { name: string; at: number }[] = []
    let file = ""
    const command = { ...original,
      status: () => { phases.push({ name: "probe", at: Date.now() }); return original.status() },
      cancel: () => {
        phases.push({ name: "interrupt", at: Date.now() })
        assert.ok(existsSync(file + ".lock"))
        assert.equal(JSON.parse(readFileSync(file, "utf8")).pending_steer.phase, "signaling")
        return original.cancel()
      },
      start: (request: LaunchRequest) => {
        if (request.planned_run) {
          phases.push({ name: "launch", at: Date.now() })
          const pending = JSON.parse(readFileSync(file, "utf8")).pending_steer
          assert.equal(pending.phase, "relaunching")
          assert.deepEqual(pending.planned_run, request.planned_run)
        }
        return original.start(request)
      },
    }
    const bridge = makeHybridBridge(piAdapter(m.api), command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    file = join(f.root, ".work", "worker-bridge", task.session_id + ".json")
    const started = Date.now()
    assert.equal((await bridge.steer(f.cwd, task.session_id, "focus")).status, "steered")
    phases.push({ name: "saved", at: Date.now() })
    assert.deepEqual(phases.map(p => p.name), ["probe", "interrupt", "probe", "launch", "saved"])
    assert.ok(phases.every((phase, index) => phase.at >= (index ? phases[index - 1].at : started)))
    assert.ok(phases.at(-1)!.at - started < 15000)
    assert.equal(JSON.parse(readFileSync(file, "utf8")).last_steer.outcome, "completed")
  } finally { f.close() }
})

test("worker_steer refuses a finished Command Code session and points to worker_resume", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    m.done()
    await assert.rejects(bridge.steer(f.cwd, task.session_id, "late steering"), /use worker_resume/)
    assert.equal(commandCalls(m.calls).length, 1)
  } finally { f.close() }
})

test("worker_steer refuses changed HEAD and out-of-scope work exactly like resume", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const { command } = steerable(f, m)
    const bridge = makeHybridBridge(piAdapter(m.api), command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    writeFileSync(join(f.cwd, "unrelated"), "bad\n")
    await assert.rejects(bridge.steer(f.cwd, task.session_id, "note"), /out-of-scope/)
    rmSync(join(f.cwd, "unrelated"))
    git(f.cwd, "commit", "--allow-empty", "-qm", "moved")
    git(f.cwd, "switch", "-qc", "other")
    await assert.rejects(bridge.steer(f.cwd, task.session_id, "note"),
      /current branch differs from admitted branch lane-a/)
    assert.equal(commandCalls(m.calls).length, 1)
  } finally { f.close() }
})

test("worker_steer never restarts an interrupted Command Code run that has not terminated", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const { command, control } = steerable(f, m)
    control.alwaysRunning = true
    const bridge = makeHybridBridge(piAdapter(m.api), command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    await assert.rejects(bridge.steer(f.cwd, task.session_id, "note"), /did not terminate/)
    assert.equal(commandCalls(m.calls).length, 1)
  } finally { f.close() }
})

test("worker_steer on the Pi backend forwards the note through the native steer path", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.noCommand()
    m.setPiState("running")
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    assert.equal(task.backend, "pi")
    const steered = await bridge.steer(f.cwd, task.session_id, "Use the new helper")
    assert.equal(steered.status, "steered")
    assert.equal(steered.interrupted, false)
    const call = m.calls.find((value) =>
      !!value && typeof value === "object" && "op" in value && (value as { op?: string }).op === "steer")
    assert.ok(call)
    assert.match(JSON.stringify(call),
      /PARENT STEERING \(same scope and write boundaries\):\\nUse the new helper/)
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.steers, 1)
    assert.equal(status.steer_limit, STEER_LIMIT)
  } finally { f.close() }
})

async function unacknowledgedPiSteer(f: ReturnType<typeof fixture>, m: ReturnType<typeof fake>, receipts?: string) {
  m.noCommand()
  m.setPiState("running")
  m.steerUnacknowledged("steer-1")
  const bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
  const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
  assert.equal(task.backend, "pi")
  if (receipts) writeFileSync(join(stateDir(f.cwd), "ses_fixture.pi.json"), JSON.stringify({ run: { pid: 2 ** 22 + 17, output: receipts + ".result", errors: receipts + ".stderr", receipts } }))
  const steered = await bridge.steer(f.cwd, task.session_id, "Use the new helper")
  assert.equal(steered.status, "pending")
  assert.equal((await bridge.status(f.cwd, task.session_id)).pending_steer?.note, "Use the new helper")
  return { bridge, task }
}

test("an unacknowledged Pi steer is settled as failed once the Pi run is terminal and releases the lease", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), { bridge, task } = await unacknowledgedPiSteer(f, m)
    assert.equal(activeWorktreeOwner(stateDir(f.cwd), f.cwd), task.session_id)
    m.setPiState("succeeded")
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.state, "succeeded")
    assert.equal(status.pending_steer, null)
    assert.equal(status.last_steer?.outcome, "failed")
    assert.equal(status.steers, 0)
    assert.equal(activeWorktreeOwner(stateDir(f.cwd), f.cwd), null)
    await assert.rejects(bridge.steer(f.cwd, task.session_id, "again"), /use worker_resume/)
  } finally { f.close() }
})

test("an unacknowledged Pi steer completes when its receipt lands and fails when the receipt rejects it", async () => {
  for (const [receipt, outcome, steers] of [
    [{ id: "steer-1", ok: true, data: { delivered: true } }, "completed", 1],
    [{ id: "steer-1", ok: false, error: "no active run" }, "failed", 0],
  ] as const) {
    const f = fixture()
    try {
      const m = fake(f.cwd), receipts = join(f.root, ".work", "steer-receipts.ndjson")
      writeFileSync(receipts, JSON.stringify({ id: "other", ok: false }) + "\n")
      const { bridge, task } = await unacknowledgedPiSteer(f, m, receipts)
      appendFileSync(receipts, JSON.stringify(receipt) + "\n")
      const status = await bridge.status(f.cwd, task.session_id)
      assert.equal(status.pending_steer, null)
      assert.equal(status.last_steer?.outcome, outcome)
      assert.equal(status.steers, steers)
      assert.equal(activeWorktreeOwner(stateDir(f.cwd), f.cwd), task.session_id)
    } finally { f.close() }
  }
})

test("a Pi steer still awaiting its receipt stays pending while the run is live", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), receipts = join(f.root, ".work", "steer-receipts.ndjson")
    writeFileSync(receipts, "")
    const { bridge, task } = await unacknowledgedPiSteer(f, m, receipts)
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.pending_steer?.note, "Use the new helper")
    assert.equal(status.last_steer, null)
    await assert.rejects(bridge.steer(f.cwd, task.session_id, "again"), /steer.*pending/i)
  } finally { f.close() }
})

test("status exposes a Pi supervisor question and the shared reply operation unblocks it", async () => {
  const f = fixture(), previousRoot = process.env.PI_SUBAGENTS_TEMP_ROOT
  try {
    const m = fake(f.cwd)
    m.noCommand()
    m.setPiState("running")
    process.env.PI_SUBAGENTS_TEMP_ROOT = join(f.root, "pi-temp")
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    assert.equal(task.backend, "pi")
    const directory = readStateDir(f.cwd)
    const output = join(directory, "question.result.json")
    writeFileSync(join(directory, "ses_fixture.pi.json"), JSON.stringify({ run: { pid: 2 ** 22 + 17, output, errors: output + ".stderr" } }))
    writeAdmission(output, "run_question", null)
    const questionId = "5f0d3b3e-5f9a-4d8d-8a3e-1f4a8b5c9d01"
    const channel = join(supervisorTempRoot(), "supervisor-channels", "run_question-worker-0")
    mkdirSync(join(channel, "requests"), { recursive: true })
    mkdirSync(join(channel, "replies"), { recursive: true })
    writeFileSync(join(channel, "requests", questionId + ".json"), JSON.stringify({
      type: "subagent.supervisor.request", id: questionId, createdAt: Date.now(), expiresAt: Date.now() + 60_000,
      reason: "need_decision", message: "Choose the migration order.", expectsReply: true,
    }))

    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.attention, "needs_attention")
    assert.deepEqual(status.pending_questions.map(question => [question.id, question.reason, question.body]),
      [[questionId, "need_decision", "Choose the migration order."]])
    assert.match(status.reason ?? "", /Worker question/)
    await assert.rejects(bridge.steer(f.cwd, task.session_id, "keep going"), /worker_reply/)
    const answered = await bridge.answer(f.cwd, task.session_id, questionId, "Apply after the schema change.")
    assert.equal(answered.status, "answered")
    const after = await bridge.status(f.cwd, task.session_id)
    assert.deepEqual(after.pending_questions, [])
    assert.equal(after.attention, "active")
  } finally {
    if (previousRoot === undefined) delete process.env.PI_SUBAGENTS_TEMP_ROOT
    else process.env.PI_SUBAGENTS_TEMP_ROOT = previousRoot
    f.close()
  }
})

test("worker_handoff rebinds a job only after its recorded owner process is gone", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.noCommand()
    m.setPiState("running")
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const ops = hybridOwnerOps(bridge)
    assert.ok(ops)
    const first = { owner_id: "11111111-1111-4111-8111-111111111111", owner_generation: 1 }
    const second = { owner_id: "22222222-2222-4222-8222-222222222222", owner_generation: 2 }
    ops.setOwnerResolver(() => first)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    const directory = readStateDir(f.cwd), ownerDir = join(directory, "owner")
    mkdirSync(ownerDir, { recursive: true })
    const record = join(ownerDir, first.owner_id + ".json")
    writeFileSync(record, JSON.stringify({ owner_id: first.owner_id, owner_generation: 1, pid: process.pid }))
    ops.setOwnerResolver(() => second)
    await assert.rejects(bridge.handoff(f.cwd, task.session_id), /still running/)
    rmSync(record)
    const handed = await bridge.handoff(f.cwd, task.session_id)
    assert.equal(handed.changed, true)
    assert.deepEqual(handed.owner, second)
    assert.deepEqual(handed.previous_owner, first)
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.owner_id, second.owner_id)
    assert.equal(status.owner_generation, 2)
    const again = await bridge.handoff(f.cwd, task.session_id)
    assert.equal(again.changed, false)
  } finally { f.close() }
})

test("a pending Pi delivery remains visible instead of counting as completed", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.noCommand()
    m.setPiState("running")
    m.api.steer = async () => ({ accepted: false, delivery_status: "pending" })
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    const receipt = await bridge.steer(f.cwd, task.session_id, "focus")
    assert.equal(receipt.status, "pending")
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.pending_steer?.note, "focus")
    assert.equal(status.steers, 0)
  } finally { f.close() }
})

test("a gone Command Code PID is terminal interrupted, releases its lease, and admits a new worker", async () => {
  const f = fixture()
  try {
    const logs = join(f.root, "logs")
    mkdirSync(logs)
    let starts = 0
    const command = {
      available: () => true,
      start: (): CommandRun => {
        starts++
        const output = join(logs, "out" + starts + ".ndjson"), errors = join(logs, "err" + starts + ".stderr")
        writeFileSync(output, ""); writeFileSync(errors, "")
        return { pid: 2 ** 22 + 11, output, errors, started_at: "2026-11-09", proc_start: "1" }
      },
      status: (run: CommandRun) => commandResult(run),
      cancel: () => false,
    }
    const bridge = makeHybridBridge(piAdapter(fake(f.cwd).api), command, noCodex)
    const first = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    const status = await bridge.status(f.cwd, first.session_id)
    assert.equal(status.state, "interrupted")
    assert.match(String(status.error), /process is gone|PID identity changed/)
    const second = await bridge.start(f.cwd, "two", "worker", f.scope, "Edit README")
    assert.notEqual(second.session_id, first.session_id)
    assert.equal(starts, 2)
  } finally { f.close() }
})

test("a live Command Code PID with a different start time is interrupted and releases its lease", async () => {
  const f = fixture()
  const child = spawn("sleep", ["30"], { stdio: "ignore" })
  try {
    const logs = join(f.root, "logs")
    mkdirSync(logs)
    let starts = 0
    const command = {
      available: () => true,
      start: (): CommandRun => {
        starts++
        const output = join(logs, "out" + starts + ".ndjson"), errors = join(logs, "err" + starts + ".stderr")
        writeFileSync(output, ""); writeFileSync(errors, "")
        return { pid: child.pid!, output, errors, started_at: "2026-11-09", proc_start: "0" }
      },
      status: (run: CommandRun) => commandResult(run),
      cancel: () => false,
    }
    const bridge = makeHybridBridge(piAdapter(fake(f.cwd).api), command, noCodex)
    const first = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    assert.equal((await bridge.status(f.cwd, first.session_id)).state, "interrupted")
    const second = await bridge.start(f.cwd, "two", "worker", f.scope, "Edit README")
    assert.notEqual(first.session_id, second.session_id)
  } finally {
    child.kill("SIGKILL")
    if (child.exitCode === null) await new Promise((resolve) => child.on("exit", resolve))
    f.close()
  }
})

test("a live Command Code PID with the recorded start time stays running and keeps the lease", async () => {
  const f = fixture()
  const child = spawn("sleep", ["30"], { stdio: "ignore" })
  try {
    const recorded = processStartTime(child.pid!)
    assert.ok(recorded)
    const logs = join(f.root, "logs")
    mkdirSync(logs)
    let starts = 0
    const command = {
      available: () => true,
      start: (): CommandRun => {
        starts++
        const output = join(logs, "out" + starts + ".ndjson"), errors = join(logs, "err" + starts + ".stderr")
        writeFileSync(output, ""); writeFileSync(errors, "")
        return { pid: child.pid!, output, errors, started_at: "2026-11-09", proc_start: recorded }
      },
      status: (run: CommandRun) => commandResult(run),
      cancel: () => false,
    }
    const bridge = makeHybridBridge(piAdapter(fake(f.cwd).api), command, noCodex)
    const first = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    assert.equal((await bridge.status(f.cwd, first.session_id)).state, "running")
    await assert.rejects(bridge.start(f.cwd, "two", "worker", f.scope, "Edit README"), /active worker/)
  } finally {
    child.kill("SIGKILL")
    if (child.exitCode === null) await new Promise((resolve) => child.on("exit", resolve))
    f.close()
  }
})

test("interrupted Command launch preserves a blocked transition and lease", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const command = { ...m.command, start: () => { throw new Error("cannot spawn cmd") } }
    const bridge = makeHybridBridge(piAdapter(m.api), command, noCodex)
    await assert.rejects(bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README"), /cannot spawn/)
    const files = readdirSync(join(f.root, ".work", "worker-bridge"))
      .filter((name) => /^usrw_.*\.json$/.test(name))
    assert.equal(files.length, 1)
    const id = files[0].replace(/\.json$/, "")
    const status = await bridge.status(f.cwd, id)
    assert.equal(status.backend, "command-transition")
    assert.equal(status.state, "blocked_transition")
    assert.equal(piCreates(m.calls).length, 0)
    await assert.rejects(bridge.resume(f.cwd, id, "retry"), /transition interrupted/)
  } finally { f.close() }
})

test("uncertain Pi fallback admission retains lease, never restarts Command", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.noCommand()
    const api: PiPort = { ...m.api, prompt: async () => { throw new Error("quota exhausted") } }
    const bridge = makeHybridBridge(piAdapter(api), m.command, noCodex)
    await assert.rejects(bridge.start(f.cwd, "uncertain", "worker", f.scope, "Edit README"),
      /lease retained for session/)
    const ids = readdirSync(join(f.root, ".work", "worker-bridge"))
      .filter((name) => /^usrw_.*\.json$/.test(name))
    assert.equal(ids.length, 1)
    const id = ids[0].replace(/\.json$/, "")
    const restarted = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const status = await restarted.status(f.cwd, id)
    assert.equal(status.backend, "pi-transition")
    assert.equal(status.state, "blocked_admission")
    assert.equal(commandCalls(m.calls).length, 0)
    await assert.rejects(restarted.start(f.cwd, "another", "worker", f.scope, "Edit README"), /active worker/)
  } finally { f.close() }
})

test("overlapping starts lease the worktree before admitting the first Command run", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const first = bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    await assert.rejects(bridge.start(f.cwd, "two", "worker", f.scope, "Edit README"), /active worker/)
    const started = await first
    assert.equal(started.backend, "command-code")
    assert.equal(commandCalls(m.calls).length, 1)
  } finally { f.close() }
})

test("independent linked worktrees can admit separate Command runs", async () => {
  const f = fixture()
  try {
    const secondCwd = join(f.root, ".work", "wt", "b")
    git(f.root, "worktree", "add", "-qb", "lane-b", secondCwd)
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const secondScope = { ...f.scope, base_revision: git(secondCwd, "rev-parse", "HEAD") }
    const [a, b] = await Promise.all([
      bridge.start(f.cwd, "one", "worker", f.scope, "Edit README"),
      bridge.start(secondCwd, "two", "worker", secondScope, "Edit README"),
    ])
    assert.notEqual(a.session_id, b.session_id)
    assert.equal(commandCalls(m.calls).length, 2)
  } finally { f.close() }
})

test("terminal Command runs release worktrees, but old sessions cannot race new owners", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const first = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    await assert.rejects(bridge.start(f.cwd, "two", "worker", f.scope, "Edit README"), /active worker/)
    m.done()
    assert.equal((await bridge.status(f.cwd, first.session_id)).state, "succeeded")
    const second = await bridge.start(f.cwd, "two", "worker", f.scope, "Edit README")
    assert.notEqual(first.session_id, second.session_id)
    await assert.rejects(bridge.resume(f.cwd, first.session_id, "retry"), /active for worker/)
  } finally { f.close() }
})

test("restart preserves an active Command admission until terminal status", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const first = await makeHybridBridge(piAdapter(m.api), m.command, noCodex)
      .start(f.cwd, "one", "worker", f.scope, "Edit README")
    const restarted = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    await assert.rejects(restarted.start(f.cwd, "two", "worker", f.scope, "Edit README"), /active worker/)
    m.done()
    assert.equal((await restarted.status(f.cwd, first.session_id)).state, "succeeded")
    const next = await restarted.start(f.cwd, "two", "worker", f.scope, "Edit README")
    assert.notEqual(next.session_id, first.session_id)
  } finally { f.close() }
})

for (const executor of ["codex", "command-code"] as const) {
  test(`USR-105: worker_cancel signals a ${executor} group whose leader exited with a success receipt`, async () => {
    const f = fixture(), bin = join(f.root, ".work", "leftover-bin"), oldPath = process.env.PATH, pidFile = join(f.root, "leftover.pid"), leaderFile = join(f.root, "leader.pid")
    let leftover = 0
    try {
      mkdirSync(bin, { recursive: true })
      const receipt = executor === "codex"
        ? ['{"type":"thread.started","thread_id":"t1"}', '{"type":"item.completed","item":{"type":"agent_message","text":"PROOF\\nACCEPTANCE: met"}}', '{"type":"turn.completed"}']
        : ['{"type":"result","subtype":"success","sessionId":"s1","finalText":"PROOF\\nACCEPTANCE: met"}']
      writeFileSync(join(bin, executor === "codex" ? "codex" : "cmd"),
        "#!/bin/sh\nprintf %s \"$$\" > " + JSON.stringify(leaderFile) + "\nsleep 30 &\nprintf %s \"$!\" > " + JSON.stringify(pidFile) + "\ncat <<'EVENTS'\n" + receipt.join("\n") + "\nEVENTS\nexit 0\n", { mode: 0o755 })
      process.env.PATH = bin + ":" + oldPath
      const m = fake(f.cwd)
      let bridge: ReturnType<typeof makeHybridBridge>
      if (executor === "codex") {
        m.noCommand(); m.omitGo()
        bridge = makeHybridBridge(piAdapter(m.api), m.command, { ...noCodex, available: () => true })
      } else {
        bridge = makeHybridBridge(piAdapter(m.api), { available: () => true, start: startCommand, status: commandResult, cancel: cancelCommand }, noCodex)
      }
      const started = await bridge.start(f.cwd, "leftover", "worker", f.scope, "Do scoped work")
      assert.equal(started.backend, executor)
      for (let i = 0; i < 200 && !existsSync(pidFile); i++) await new Promise((resolve) => setTimeout(resolve, 20))
      leftover = Number(readFileSync(pidFile, "utf8"))
      const leader = Number(readFileSync(leaderFile, "utf8"))
      const alive = () => { try { process.kill(leader, 0); return true } catch { return false } }
      for (let i = 0; i < 200 && alive(); i++) await new Promise((resolve) => setTimeout(resolve, 20))
      assert.equal(alive(), false)
      assert.equal((await bridge.status(f.cwd, started.session_id)).state, "running")
      assert.equal((await bridge.cancel(f.cwd, started.session_id)).interrupted, true)
      let status = await bridge.status(f.cwd, started.session_id)
      for (let i = 0; i < 200 && status.state === "running"; i++) {
        await new Promise((resolve) => setTimeout(resolve, 20))
        status = await bridge.status(f.cwd, started.session_id)
      }
      assert.notEqual(status.state, "running")
      assert.throws(() => process.kill(leftover, 0), { code: "ESRCH" })
    } finally {
      if (leftover) { try { process.kill(leftover, "SIGKILL") } catch {} }
      process.env.PATH = oldPath
      f.close()
    }
  })
}

function lockHolder(pid: number, start: string | null, token: string) {
  return JSON.stringify({ pid, proc_start: start, token })
}
async function sleeper() {
  const child = spawn("sleep", ["30"], { stdio: "ignore" })
  await new Promise((resolve) => child.once("spawn", resolve))
  const exited = new Promise((resolve) => child.once("exit", resolve))
  return { child, pid: child.pid!, start: processStartTime(child.pid!), stop: async () => { child.kill("SIGKILL"); await exited } }
}

test("USR-107: a live lock holder is not displaced even when a pending steer's caller is dead", async () => {
  const f = fixture(), holder = await sleeper()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    const file = join(f.root, ".work", "worker-bridge", task.session_id + ".json")
    const record = JSON.parse(readFileSync(file, "utf8"))
    record.pending_steer = { note: "focus", requested_at: "2026-01-01T00:00:00Z", phase: "signaling", caller_pid: 99999999, previous_output: record.execution.run.output }
    writeFileSync(file, JSON.stringify(record))
    const held = lockHolder(holder.pid, holder.start, "live-holder")
    writeFileSync(file + ".lock", held)
    await assert.rejects(bridge.cancel(f.cwd, task.session_id), /steer is already pending/)
    await assert.rejects(bridge.resume(f.cwd, task.session_id, "again"), /steer is already pending/)
    assert.equal(readFileSync(file + ".lock", "utf8"), held)
  } finally { await holder.stop(); f.close() }
})

test("USR-107: a live holder without a pending steer refuses and leaves its lock", async () => {
  const f = fixture(), holder = await sleeper()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    const lock = join(f.root, ".work", "worker-bridge", task.session_id + ".json.lock")
    const held = lockHolder(holder.pid, holder.start, "live-holder")
    writeFileSync(lock, held)
    await assert.rejects(bridge.cancel(f.cwd, task.session_id), /transition in progress/)
    assert.equal(readFileSync(lock, "utf8"), held)
  } finally { await holder.stop(); f.close() }
})

test("USR-107: a lock whose recorded holder is dead or has a different start time is recovered", async () => {
  for (const kind of ["exited", "reused pid"] as const) {
    const f = fixture(), holder = await sleeper()
    try {
      const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
      const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
      const lock = join(f.root, ".work", "worker-bridge", task.session_id + ".json.lock")
      writeFileSync(lock, lockHolder(holder.pid, kind === "exited" ? holder.start : "0", "dead-holder"))
      if (kind === "exited") await holder.stop()
      assert.equal((await bridge.cancel(f.cwd, task.session_id)).interrupted, true, kind)
      assert.equal(existsSync(lock), false, kind)
    } finally { await holder.stop(); f.close() }
  }
})

test("USR-107: a lock with no recorded holder is refused, not stolen", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    const lock = join(f.root, ".work", "worker-bridge", task.session_id + ".json.lock")
    mkdirSync(lock)
    await assert.rejects(bridge.cancel(f.cwd, task.session_id), /no recorded holder/)
    assert.equal(existsSync(lock), true)
  } finally { f.close() }
})

test("USR-107: finishing never removes a lock another holder has since taken", async () => {
  const f = fixture(), holder = await sleeper()
  try {
    const m = fake(f.cwd)
    let lock = ""
    const held = lockHolder(holder.pid, holder.start, "second-holder")
    const command = { ...m.command, cancel: () => { writeFileSync(lock, held); return true } }
    const bridge = makeHybridBridge(piAdapter(m.api), command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    lock = join(f.root, ".work", "worker-bridge", task.session_id + ".json.lock")
    assert.equal((await bridge.cancel(f.cwd, task.session_id)).interrupted, true)
    assert.equal(readFileSync(lock, "utf8"), held)
  } finally { await holder.stop(); f.close() }
})

test("cancel acknowledgement cannot release a lease until a terminal backend result", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const first = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    assert.equal((await bridge.cancel(f.cwd, first.session_id)).interrupted, true)
    await assert.rejects(bridge.start(f.cwd, "two", "worker", f.scope, "Edit README"), /active worker/)
    m.failCommand("ordinary failure")
    assert.equal((await bridge.status(f.cwd, first.session_id)).state, "cancelled")
    const second = await bridge.start(f.cwd, "two", "worker", f.scope, "Edit README")
    assert.notEqual(second.session_id, first.session_id)
  } finally { f.close() }
})

for (const rejected of ["running", "queued"] as const) {
  test(`rejected Pi resume with ${rejected} child preserves execution and permits cancellation`, async () => {
    const f = fixture()
    try {
      const m = fake(f.cwd)
      m.noCommand()
      let active = rejected === "running", queued = rejected === "queued", interrupts = 0
      const api: PiPort = { ...m.api,
        active: async () => active ? ["ses_fixture"] : [],
        inbox: async () => queued ? 1 : 0,
        interrupt: async () => { interrupts++; return { interrupted: true } },
      }
      const bridge = makeHybridBridge(piAdapter(api), m.command, noCodex)
      const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
      const path = join(f.root, ".work", "worker-bridge", task.session_id + ".json")
      const before = JSON.parse(readFileSync(path, "utf8"))
      await assert.rejects(bridge.resume(f.cwd, task.session_id, "correct"), /running or has queued input/)
      const after = JSON.parse(readFileSync(path, "utf8"))
      assert.deepEqual(after.execution, before.execution)
      assert.equal(after.attempts, before.attempts)
      assert.equal(after.attempts, 1)
      assert.equal((await bridge.cancel(f.cwd, task.session_id)).interrupted, true)
      assert.equal(interrupts, 1)
      active = false
      queued = false
      assert.equal((await bridge.status(f.cwd, task.session_id)).state, "succeeded")
      assert.equal(activeWorktreeOwner(stateDir(f.cwd), f.cwd), null)
    } finally { f.close() }
  })
}

test("interrupted Pi resume remains blocked without exposing an old success", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.noCommand()
    let prompts = 0
    const api: PiPort = { ...m.api, prompt: async (input) => {
      prompts++
      if (prompts === 2) throw new Error("resume admission interrupted")
      return m.api.prompt(input)
    } }
    const bridge = makeHybridBridge(piAdapter(api), m.command, noCodex)
    const first = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    assert.equal((await bridge.status(f.cwd, first.session_id)).state, "succeeded")
    await assert.rejects(bridge.resume(f.cwd, first.session_id, "correct"), /resume admission interrupted/)
    const restarted = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const result = await restarted.status(f.cwd, first.session_id)
    assert.equal(result.backend, "pi-transition")
    assert.equal(result.state, "blocked_admission")
    await assert.rejects(restarted.start(f.cwd, "two", "worker", f.scope, "Edit README"), /active worker/)
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { f.close() }
})

test("scout uses Command when Codex is unavailable and retains the Contributor fallback", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const check = await bridge.modelCheck(f.cwd, "scout")
    assert.equal(check.primary.backend, "command-code")
    assert.ok(check.pi_fallback)
    assert.deepEqual(check.pi_fallback.model, { providerID: "opencode-go", id: "muse-spark-1.3-contributor", variant: "medium" })
    const start = await bridge.start(f.cwd, "Contributor scout", "scout", { ...f.scope, writable_paths: [] }, "Inspect README")
    assert.equal(start.backend, "command-code")
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(piCreates(m.calls).length, 0)
    const worker = await bridge.modelCheck(f.cwd, "worker")
    assert.equal(worker.primary.backend, "command-code")
  } finally {
    f.close()
  }
})

test("mechanic uses Command when Codex is unavailable and retains Contributor fallback", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const start = await bridge.start(f.cwd, "Contributor mechanic", "mechanic", f.scope, "Update README")
    // With cmd primary, Go is fallback
    assert.equal(start.backend, "command-code")
  } finally {
    f.close()
  }
})

for (const edge of ["create", "prompt"] as const) {
  for (const route of ["initial", "status"] as const) {
    test(`USR-41: uncertain first Pi ${edge} on ${route} retains lease and never admits twice`, async () => {
      const f = fixture()
      try {
        const m = fake(f.cwd)
        let creates = 0, prompts = 0
        const create = m.api.create
        m.api.create = async (input) => {
          creates++
          if (edge === "create") throw new Error("create response lost")
          return create(input)
        }
        m.api.prompt = async () => { prompts++; throw new Error("prompt response lost") }
        const bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
        let id: string
        if (route === "initial") {
          m.noCommand()
          await assert.rejects(bridge.start(f.cwd, "uncertain", "worker", f.scope, "Edit README"), /lost|admission/)
          const state = join(f.root, ".work", "worker-bridge")
          id = readdirSync(state).find((x) => /^usrw_.*\.json$/.test(x))!.slice(0, -5)
        } else {
          id = (await bridge.start(f.cwd, "uncertain", "worker", f.scope, "Edit README")).session_id
          m.failCommand("provider unavailable")
        }
        assert.equal((await bridge.status(f.cwd, id)).state, "blocked_admission")
        assert.equal((await bridge.status(f.cwd, id)).state, "blocked_admission")
        assert.equal(creates, 1)
        assert.equal(prompts, edge === "prompt" ? 1 : 0)
        await assert.rejects(bridge.start(f.cwd, "duplicate", "worker", f.scope, "Edit README"), /active worker/)
      } finally { f.close() }
    })
  }
}

for (const tier of ["scout", "mechanic", "worker"] as const) {
  for (const route of ["initial", "status"] as const) {
    test(`USR-45: ${tier} ${route} persists the exact Go pin`, async () => {
      const { GO_TIER_MODELS } = await import("../src/tier-policy.ts")
      const f = fixture()
      try {
        const m = fake(f.cwd)
        const models = m.api.models
        m.api.models = async (input) => {
          return (await models(input)).filter((model) => model.providerID === "opencode-go")
        }
        const bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
        const scope = tier === "scout" ? { ...f.scope, writable_paths: [] } : f.scope
        if (route === "initial") m.noCommand()
        const started = await bridge.start(f.cwd, "go", tier, scope, "Provide proof")
        if (route === "status") m.failCommand("provider unavailable")
        const status = await bridge.status(f.cwd, started.session_id)
        assert.equal(status.backend, "pi")
        assert.deepEqual(status.model, GO_TIER_MODELS[tier])
        assert.equal(piCreates(m.calls).length, 1)
        const stored = JSON.parse(readFileSync(join(f.root, ".work", "worker-bridge", started.session_id + ".json"), "utf8"))
        assert.deepEqual(stored.execution.selection, GO_TIER_MODELS[tier])
        assert.deepEqual(stored.plan.pi, ROOT_PLANS[tier].pi)
        assert.deepEqual((await makeHybridBridge(piAdapter(m.api), m.command, noCodex).status(f.cwd, started.session_id)).model, GO_TIER_MODELS[tier])
      } finally { f.close() }
    })
  }
}

for (const route of ["initial", "status"] as const) {
  test(`USR-41/45: ${route} first Pi loss before create stays on the approved pin`, async () => {
    const f = fixture()
    try {
      const m = fake(f.cwd)
      const models = m.api.models
      let queries = 0
      m.api.models = async (input) => {
        queries++
        const catalog = await models(input)
        return queries === 1 ? catalog : catalog.filter((model) => model.providerID === "opencode-go")
      }
      const bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
      if (route === "initial") m.noCommand()
      const started = await bridge.start(f.cwd, "race", "worker", f.scope, "Provide proof")
      if (route === "status") m.failCommand("provider unavailable")
      const status = await bridge.status(f.cwd, started.session_id)
      assert.equal(status.backend, "pi")
      assert.deepEqual(status.model, { providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "high" })
      assert.equal(piCreates(m.calls).length, 1)
    } finally { f.close() }
  })
}


function recordingCodex(m: ReturnType<typeof fake>, failed: () => boolean = () => false) {
  return { ...noCodex, available: () => true,
    start: (request: LaunchRequest) => { m.calls.push({ codex: request }); return { pid: 123, output: "fake", errors: "fake", started_at: "now" } },
    status: () => failed() ? { state: "failed", result: { subtype: "error" as const, error: "429 quota" }, stderr: null } : { state: "running", result: null, stderr: null } }
}
const codexCalls = (calls: unknown[]) => calls.filter((value) => !!value && typeof value === "object" && "codex" in value)

test("Command Code is first for standard tiers and Codex is never admitted while it is available", async () => {
  for (const tier of ["scout", "mechanic", "worker"] as const) {
    const f = fixture()
    try {
      const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, recordingCodex(m))
      const check = await bridge.modelCheck(f.cwd, tier)
      assert.equal(check.primary.backend, "command-code")
      assert.equal(check.fallback?.backend, "pi")
      const scope = tier === "scout" ? { ...f.scope, writable_paths: [] } : f.scope
      const started = await bridge.start(f.cwd, tier, tier, scope, "Do scoped work")
      assert.equal(started.backend, "command-code")
      assert.equal(commandCalls(m.calls).length, 1)
      assert.equal(codexCalls(m.calls).length, 0)
    } finally { f.close() }
  }
})

test("a pre-edit Pi provider failure continues on Codex as the final route", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, recordingCodex(m))
    m.noCommand()
    const started = await bridge.start(f.cwd, "edit", "worker", f.scope, "Do scoped work")
    assert.equal(started.backend, "pi")
    m.failPi("quota exceeded")
    const status = await bridge.status(f.cwd, started.session_id)
    assert.equal(status.backend, "codex")
    assert.match(status.fallback_reason ?? "", /continued on Codex/)
    assert.match(status.fallback_detail ?? "", /quota exceeded/)
    assert.equal(codexCalls(m.calls).length, 1)
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { f.close() }
})

test("a Pi provider failure after edits never replays the task on Codex", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, recordingCodex(m))
    m.noCommand()
    const started = await bridge.start(f.cwd, "edit", "worker", f.scope, "Do scoped work")
    writeFileSync(join(f.cwd, "README"), "partial")
    m.failPi("quota exceeded")
    assert.equal((await bridge.status(f.cwd, started.session_id)).state, "blocked_partial_work")
    assert.equal(codexCalls(m.calls).length, 0)
  } finally { f.close() }
})

test("admission reaches Codex only when Command Code and every Pi provider are unavailable", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, recordingCodex(m))
    m.noCommand()
    m.omitGo()
    const started = await bridge.start(f.cwd, "read", "scout", { ...f.scope, writable_paths: [] }, "Provide evidence")
    assert.equal(started.backend, "codex")
    assert.match(started.fallback_reason ?? "", /continued on Codex/)
    assert.equal(codexCalls(m.calls).length, 1)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})

test("a pre-edit Command Code failure continues on Pi before Codex", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, recordingCodex(m))
    const started = await bridge.start(f.cwd, "edit", "worker", f.scope, "Do scoped work")
    m.failCommand("quota exhausted")
    const status = await bridge.status(f.cwd, started.session_id)
    assert.equal(status.backend, "pi")
    assert.equal(codexCalls(m.calls).length, 0)
  } finally { f.close() }
})

const CODEX_CYBER_REFUSAL = "This content was flagged for possible cybersecurity risk. You're approved for Daybreak Blue, but this request needs additional verification: use a compatible FIDO2 hardware security key"

test("a real Codex refusal stream fails the run and falls back to Command Code before edits", async () => {
  const f = fixture(), bin = join(f.root, ".work", "codex-bin"), oldPath = process.env.PATH
  try {
    mkdirSync(bin, { recursive: true })
    const events = [
      { type: "thread.started", thread_id: "thread-refused" },
      { type: "error", message: CODEX_CYBER_REFUSAL },
      { type: "turn.failed", error: { message: CODEX_CYBER_REFUSAL } },
    ]
    writeFileSync(join(bin, "codex"), "#!/bin/sh\ncat <<'EVENTS'\n" + events.map((event) => JSON.stringify(event)).join("\n") + "\nEVENTS\nexit 1\n", { mode: 0o755 })
    process.env.PATH = bin + ":" + oldPath
    const m = fake(f.cwd)
    const codex = { ...noCodex, available: () => true }
    const plan: ExecutionPlan = { ...ROOT_PLANS.worker, kind: "fx-fallback", fx: { provider: "fixture", model: "fixture", effort: "high", runtimeVersion: "0.0.17" } }
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, codex, () => plan)
    const started = await bridge.start(f.cwd, "repair", "worker", f.scope, "Do scoped work")
    assert.equal(started.backend, "codex")
    let status = await bridge.status(f.cwd, started.session_id)
    for (let i = 0; i < 300 && status.backend === "codex" && status.state === "running"; i++) {
      await new Promise((resolve) => setTimeout(resolve, 20))
      status = await bridge.status(f.cwd, started.session_id)
    }
    assert.equal(status.backend, "command-code")
    assert.match(status.fallback_reason ?? "", /continued on Command Code/)
    assert.match(status.fallback_detail ?? "", /flagged for possible cybersecurity risk/)
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { process.env.PATH = oldPath; f.close() }
})

test("a Codex provider failure on the final route is terminal before and after edits", async () => {
  for (const error of ["429 quota", CODEX_CYBER_REFUSAL]) {
    for (const edited of [false, true]) {
      const f = fixture()
      try {
        const m = fake(f.cwd)
        m.noCommand(); m.omitGo()
        const codex = { ...noCodex, available: () => true,
          start: () => ({ pid: 123, output: "fake", errors: "fake", started_at: "now" }),
          status: () => ({ state: "failed", result: { subtype: "error" as const, error }, stderr: null }) }
        const bridge = makeHybridBridge(piAdapter(m.api), m.command, codex)
        const started = await bridge.start(f.cwd, "repair", "worker", f.scope, "Do scoped work")
        assert.equal(started.backend, "codex")
        if (edited) writeFileSync(join(f.cwd, "README"), "partial")
        const status = await bridge.status(f.cwd, started.session_id)
        assert.equal(status.backend, "codex")
        assert.equal(status.state, "failed")
        assert.equal(commandCalls(m.calls).length, 0)
        assert.equal(piCreates(m.calls).length, 0)
      } finally { f.close() }
    }
  }
})

test("an interrupted Codex run never triggers fallback", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.noCommand(); m.omitGo()
    const codex = { ...noCodex, available: () => true,
      start: () => ({ pid: 123, output: "fake", errors: "fake", started_at: "now" }),
      status: () => ({ state: "interrupted", result: null, stderr: "429 quota" }) }
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, codex)
    const started = await bridge.start(f.cwd, "edit", "worker", f.scope, "Do scoped work")
    assert.equal((await bridge.status(f.cwd, started.session_id)).state, "interrupted")
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { f.close() }
})

test("Codex correction resumes the same thread and pinned model", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), starts: LaunchRequest[] = []
    m.noCommand(); m.omitGo()
    const codex = { ...noCodex, available: () => true,
      start: (request: LaunchRequest) => { starts.push(request); return { pid: 123, output: "fake", errors: "fake", started_at: "now" } },
      status: () => ({ state: "succeeded", result: { subtype: "success" as const, sessionId: "codex-thread", finalText: "proof" }, stderr: null }) }
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, codex)
    const started = await bridge.start(f.cwd, "edit", "worker", f.scope, "Do scoped work")
    await bridge.status(f.cwd, started.session_id)
    await bridge.resume(f.cwd, started.session_id, "Correct the same file")
    assert.equal(starts.length, 2)
    assert.equal(starts[1].resume, "codex-thread")
    assert.deepEqual(starts[1].selection, { model: "gpt-6.2-sol", effort: "medium" })
  } finally { f.close() }
})

test("an acknowledged Codex cancellation does not fall back on a quota-shaped failure", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.noCommand(); m.omitGo()
    let cancelled = false
    const codex = { ...noCodex, available: () => true,
      start: () => ({ pid: 123, output: "fake", errors: "fake", started_at: "now" }),
      cancel: () => { cancelled = true; return true },
      status: () => cancelled ? { state: "failed", result: { subtype: "error" as const, error: "429 quota" }, stderr: null } : { state: "running", result: null, stderr: null } }
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, codex)
    const started = await bridge.start(f.cwd, "edit", "worker", f.scope, "Do scoped work")
    assert.equal((await bridge.cancel(f.cwd, started.session_id)).interrupted, true)
    assert.equal((await bridge.status(f.cwd, started.session_id)).state, "cancelled")
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { f.close() }
})

test("a run without a final ACCEPTANCE: met line is incomplete", async () => {
  for (const [finalText, state, claim] of [
    ["proof\nACCEPTANCE: met", "succeeded", "met"],
    ["proof\n**ACCEPTANCE: not met**", "incomplete", "not_met"],
    ["partial, no blocker", "incomplete", "missing"],
  ] as const) {
    const f = fixture()
    try {
      const m = fake(f.cwd), starts: LaunchRequest[] = []
      m.noCommand(); m.omitGo()
      const codex = { ...noCodex, available: () => true,
        start: (request: LaunchRequest) => { starts.push(request); return { pid: 123, output: "fake", errors: "fake", started_at: "now" } },
        status: () => ({ state: "succeeded", result: { subtype: "success" as const, sessionId: "t", finalText }, stderr: null }) }
      const bridge = makeHybridBridge(piAdapter(m.api), m.command, codex)
      const started = await bridge.start(f.cwd, "edit", "worker", f.scope, "Do scoped work")
      assert.match(started.watch, /^pi-subagent-bridge watch ".+" usrw_/)
      assert.deepEqual(starts[0].access, { kind: "write" })
      const status = await bridge.status(f.cwd, started.session_id)
      assert.equal(status.state, state)
      assert.equal(status.acceptance_claim, claim)
      assert.equal(status.acceptance_blocked, claim !== "met")
    } finally { f.close() }
  }
})

test("an unmet acceptance names a listed stop condition", async () => {
  for (const [finalText, stopped, valid] of [
    ["STOPPED_ON: unexpected dependencies\nACCEPTANCE: not met", "unexpected dependencies", true],
    ["STOPPED_ON: insufficient time\nACCEPTANCE: not met", "insufficient time", false],
    ["ACCEPTANCE: not met", null, false],
  ] as const) {
    const f = fixture()
    try {
      const m = fake(f.cwd)
      m.noCommand(); m.omitGo()
      const codex = { ...noCodex, available: () => true,
        start: () => ({ pid: 123, output: "fake", errors: "fake", started_at: "now" }),
        status: () => ({ state: "succeeded", result: { subtype: "success" as const, sessionId: "t", finalText }, stderr: null }) }
      const bridge = makeHybridBridge(piAdapter(m.api), m.command, codex)
      const started = await bridge.start(f.cwd, "edit", "worker", f.scope, "Do scoped work")
      const status = await bridge.status(f.cwd, started.session_id)
      assert.equal(status.stopped_on, stopped)
      assert.equal(status.stop_condition_valid, valid)
      if (!valid) assert.equal(status.reason, "stopped without a listed stop condition")
      assert.equal(status.state, "incomplete")
    } finally { f.close() }
  }
})

test("a run without a final ACCEPTANCE line reports incomplete_reason and resumes as a free continuation", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.noCommand()
    m.setPiText("Now running the test suite (this takes a while).")
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "fix", "worker", { ...f.scope, attempt_limit: 1 }, "Edit README")
    const initial = await bridge.status(f.cwd, task.session_id)
    assert.equal(initial.state, "incomplete")
    assert.match(initial.incomplete_reason ?? "", /^turn ended without an acceptance line; last assistant text: Now running the test suite/)
    await bridge.resume(f.root, task.session_id, "continue")
    const savedPath = join(f.root, ".work", "worker-bridge", task.session_id + ".json")
    const afterOne = JSON.parse(readFileSync(savedPath, "utf8")) as { attempts: number; continuations?: number }
    assert.equal(afterOne.attempts, 1)
    assert.equal(afterOne.continuations, 1)
    await bridge.resume(f.cwd, task.session_id, "continue")
    const afterTwo = JSON.parse(readFileSync(savedPath, "utf8")) as { attempts: number; continuations?: number }
    assert.equal(afterTwo.attempts, 1)
    assert.equal(afterTwo.continuations, 2)
    await assert.rejects(bridge.resume(f.cwd, task.session_id, "continue"), /attempt limit/)
    assert.equal((await bridge.status(f.root, task.session_id)).continuations, 2)
  } finally { f.close() }
})

test("a Command turn without an acceptance line continues for free, while STOPPED_ON and not-met claims consume attempts", async () => {
  for (const [finalText, continued] of [
    ["Now running the test suite (this takes a while).", true],
    ["STOPPED_ON: stop\nstill working", false],
    ["ACCEPTANCE: not met", false],
  ] as const) {
    const f = fixture()
    try {
      const m = fake(f.cwd)
      const command = { ...m.command, status: () =>
        ({ state: "succeeded", result: { subtype: "success" as const, sessionId: "cmd-session", finalText }, stderr: null }) }
      const bridge = makeHybridBridge(piAdapter(m.api), command, noCodex)
      const task = await bridge.start(f.cwd, "fix", "worker", { ...f.scope, attempt_limit: 1 }, "Edit README")
      const initial = await bridge.status(f.cwd, task.session_id)
      if (continued) {
        assert.equal(initial.state, "incomplete")
        assert.match(initial.incomplete_reason ?? "", /^turn ended without an acceptance line; last assistant text: Now running/)
        await bridge.resume(f.cwd, task.session_id, "continue")
        await bridge.resume(f.cwd, task.session_id, "continue")
        const saved = JSON.parse(readFileSync(join(f.root, ".work", "worker-bridge", task.session_id + ".json"), "utf8")) as { attempts: number; continuations?: number }
        assert.equal(saved.attempts, 1)
        assert.equal(saved.continuations, 2)
        await assert.rejects(bridge.resume(f.cwd, task.session_id, "continue"), /attempt limit/)
      } else {
        await assert.rejects(bridge.resume(f.cwd, task.session_id, "continue"), /attempt limit/)
      }
    } finally { f.close() }
  }
})

test("an incomplete turn is free only while continuations remain, then consumes an attempt", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    let mode: "turn_limit" | "incomplete" = "turn_limit"
    const command = { ...m.command, status: () => mode === "turn_limit"
      ? { state: "turn_limit", result: { subtype: "max_turns" as const, sessionId: "cmd-session", finalText: "partial" }, stderr: null }
      : { state: "succeeded", result: { subtype: "success" as const, sessionId: "cmd-session", finalText: "Now running the test suite (this takes a while)." }, stderr: null } }
    const bridge = makeHybridBridge(piAdapter(m.api), command, noCodex)
    const task = await bridge.start(f.cwd, "fix", "worker", { ...f.scope, attempt_limit: 2 }, "Edit README")
    await bridge.resume(f.cwd, task.session_id, "continue")
    await bridge.resume(f.cwd, task.session_id, "continue")
    const path = join(f.root, ".work", "worker-bridge", task.session_id + ".json")
    const before = JSON.parse(readFileSync(path, "utf8")) as { attempts: number; continuations?: number }
    assert.equal(before.attempts, 1)
    assert.equal(before.continuations, 2)
    mode = "incomplete"
    await bridge.resume(f.cwd, task.session_id, "continue")
    const after = JSON.parse(readFileSync(path, "utf8")) as { attempts: number; continuations?: number }
    assert.equal(after.attempts, 2)
    assert.equal(after.continuations, 2)
    await assert.rejects(bridge.resume(f.cwd, task.session_id, "continue"), /attempt limit/)
  } finally { f.close() }
})

test("a free continuation does not record a requested attempt extension and reports it unused", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const command = { ...m.command, status: () =>
      ({ state: "succeeded", result: { subtype: "success" as const, sessionId: "cmd-session", finalText: "Now running the test suite (this takes a while)." }, stderr: null }) }
    const bridge = makeHybridBridge(piAdapter(m.api), command, noCodex)
    const task = await bridge.start(f.cwd, "fix", "worker", { ...f.scope, attempt_limit: 1 }, "Edit README")
    const resumed = await bridge.resume(f.cwd, task.session_id, "continue",
      { extend_attempts: 2, extension_reason: "Would otherwise add attempts" })
    assert.equal(resumed.extension_used, false)
    assert.match(resumed.extension_note ?? "", /not used/i)
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.attempt_extensions, 0)
    const saved = JSON.parse(readFileSync(join(f.root, ".work", "worker-bridge", task.session_id + ".json"), "utf8")) as
      { attempts: number; continuations?: number; attempt_extensions?: unknown }
    assert.equal(saved.attempts, 1)
    assert.equal(saved.continuations, 1)
    assert.equal(saved.attempt_extensions, undefined)
  } finally { f.close() }
})

test("worker prompts name the admitted provider/model id for Co-Authored-By attribution", async () => {
  for (const backend of ["command-code", "codex"] as const) {
    const f = fixture()
    try {
      const m = fake(f.cwd)
      let starts: LaunchRequest[] = []
      let codex = noCodex
      if (backend === "codex") {
        m.noCommand(); m.omitGo()
        codex = { ...noCodex, available: () => true,
          start: (request: LaunchRequest) => { starts.push(request); return { pid: 123, output: "fake", errors: "fake", started_at: "now" } } }
      }
      const bridge = makeHybridBridge(piAdapter(m.api), m.command, codex)
      await bridge.start(f.cwd, "edit", "worker", f.scope, "Edit README")
      const prompt = backend === "codex" ? starts[0].prompt : commandCalls(m.calls)[0].prompt
      assert.match(prompt, new RegExp("Co-Authored-By: " + (backend === "codex" ? "openai/gpt-6\\.2-sol" : "deepseek/deepseek-v4\\.1-flash")))
    } finally { f.close() }
  }
})

test("model-check accepts the primary checkout and subdirectories inside a repository", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    mkdirSync(join(f.cwd, "subdir"))
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    for (const directory of [f.root, join(f.cwd, "subdir")]) {
      const check = await bridge.modelCheck(directory, "worker")
      assert.equal(check.opencode_go?.available, true, directory)
    }
  } finally { f.close() }
})

test("read-only commands resolve from any worktree, mutating commands keep the stricter check", async () => {
  const f = fixture(), other = fixture()
  try {
    const m = fake(f.cwd)
    m.noCommand(); m.setPiState("running")
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    assert.equal((await bridge.status(f.root, task.session_id)).state, "running")
    assert.equal((await bridge.steer(f.root, task.session_id, "from primary")).status, "steered")
    m.setPiState("succeeded")
    await bridge.resume(f.root, task.session_id, "finish")
    const otherLane = join(f.root, ".work", "wt", "b")
    git(f.root, "worktree", "add", "-qb", "lane-b", otherLane)
    assert.equal((await bridge.status(otherLane, task.session_id)).state, "succeeded")
    await assert.rejects(bridge.steer(otherLane, task.session_id, "nope"), /not the session's worktree/)
    await assert.rejects(bridge.resume(otherLane, task.session_id, "nope"), /not the session's worktree/)
    await assert.rejects(bridge.status(other.root, task.session_id), /no session record|different repository/)
  } finally { f.close(); other.close() }
})

test("status from the primary checkout still reports final state after the lane worktree is removed", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    m.done()
    rmSync(f.cwd, { recursive: true, force: true })
    const status = await bridge.status(f.root, task.session_id)
    assert.equal(status.state, "succeeded")
    assert.equal(status.changed_paths, "unknown")
  } finally { f.close() }
})

test("mutating commands refuse a recorded cwd in the primary checkout", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.noCommand(); m.setPiState("running")
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    const path = join(f.root, ".work", "worker-bridge", task.session_id + ".json")
    const record = JSON.parse(readFileSync(path, "utf8")) as Record<string, unknown>
    record.cwd = f.root
    writeFileSync(path, JSON.stringify(record))
    await assert.rejects(bridge.resume(f.root, task.session_id, "fix"), /Refusing the primary worktree/)
    await assert.rejects(bridge.steer(f.root, task.session_id, "fix"), /Refusing the primary worktree/)
    await assert.rejects(bridge.answer(f.root, task.session_id, "q", "a"), /Refusing the primary worktree/)
    await assert.rejects(bridge.cancel(f.root, task.session_id), /Refusing the primary worktree/)
  } finally { f.close() }
})

test("the retired network scope flag is rejected for new work", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, { ...noCodex, available: () => true })
    await assert.rejects(bridge.start(f.cwd, "edit", "worker", { ...f.scope, network: true }, "Edit"), /Unknown scope field: network/)
  } finally { f.close() }
})

test("an order-less legacy Pi record still falls back to Command Code on a provider usage limit before edits", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const state = join(f.root, ".work", "worker-bridge")
    mkdirSync(state, { recursive: true })
    const id = "usrw_01234567-89ab-cdef-0123-456789abcdef"
    writeFileSync(join(state, id + ".json"), JSON.stringify({
      id, cwd: f.cwd, tier: "worker", title: "Legacy Pi lane", task: "Edit README", scope: f.scope, backend: "pi", attempts: 1,
      pi_id: "ses_fixture", primary_model: { providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "high" },
      command_model: "deepseek/deepseek-v4.1-flash", command_effort: "high", remaining_pi: [],
    }))
    claimWorktree(state, f.cwd, id)
    m.failPi("429 quota exhausted")
    const status = await makeHybridBridge(piAdapter(m.api), m.command, noCodex).status(f.cwd, id)
    assert.equal(status.backend, "command-code")
    assert.equal(status.state, "running")
    assert.match(status.fallback_reason ?? "", /Primary Pi runner unavailable/)
    assert.equal(commandCalls(m.calls).length, 1)
  } finally { f.close() }
})

test("USR-77: a finished session's lease is released when a new worker starts without a status refresh", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    await bridge.start(f.cwd, "first", "worker", f.scope, "Edit README")
    await assert.rejects(bridge.start(f.cwd, "busy", "worker", f.scope, "Edit README"), /active worker/)
    m.done()
    const next = await bridge.start(f.cwd, "second", "worker", f.scope, "Edit README")
    assert.equal(next.status, "admitted")
  } finally { f.close() }
})


test("admitted writers can commit in scope and resume or steer", async () => {
  for (const tier of ["worker", "mechanic"] as const) {
    for (const action of ["resume", "steer"] as const) {
      const f = fixture()
      try {
        const m = fake(f.cwd), { command } = steerable(f, m)
        const runner = action === "resume" ? m.command : command
        const bridge = makeHybridBridge(piAdapter(m.api), runner, noCodex, 
          () => ({ kind: "leaf", target: { executor: "command-code", selection: { model: "fixture", effort: "high" } } }))
        const task = await bridge.start(f.cwd, "lane", tier, f.scope, "Edit README")
        writeFileSync(join(f.cwd, "README"), "committed\n")
        git(f.cwd, "add", "README")
        git(f.cwd, "commit", "-qm", "fix: explain change")
        appendFileSync(join(f.cwd, "README"), "uncommitted\n")
        if (action === "resume") {
          m.done()
          const status = await bridge.status(f.cwd, task.session_id)
          assert.equal(status.acceptance_blocked, false, tier)
          assert.equal(status.head_unchanged, false)
          assert.equal(status.head_on_lane, true)
          assert.equal(status.commits_since_base, 1)
          assert.deepEqual(status.changed_paths, ["README"])
          await bridge.resume(f.cwd, task.session_id, "continue")
        } else {
          await bridge.steer(f.cwd, task.session_id, "continue")
        }
      } finally { f.close() }
    }
  }
})

test("lane drift and committed out-of-scope work block status, resume and steer", async () => {
  for (const scenario of ["merge", "branch", "nonancestor", "rewrite", "outside", "scout", "legacy"] as const) {
    for (const action of ["resume", "steer"] as const) {
      const f = fixture()
      try {
        const m = fake(f.cwd), { command } = steerable(f, m)
        const runner = action === "resume" ? m.command : command
        const bridge = makeHybridBridge(piAdapter(m.api), runner, noCodex, 
          () => ({ kind: "leaf", target: { executor: "command-code", selection: { model: "fixture", effort: "high" } } }))
        const tier = scenario === "scout" ? "scout" : "worker"
        const scope = tier === "scout" ? { ...f.scope, writable_paths: [] } : f.scope
        const task = await bridge.start(f.cwd, "lane", tier, scope, "work")
        if (scenario === "legacy") {
          const path = join(f.root, ".work", "worker-bridge", task.session_id + ".json")
          const record = JSON.parse(readFileSync(path, "utf8"))
          delete record.lane_branch
          writeFileSync(path, JSON.stringify(record))
        }
        if (scenario === "merge") {
          git(f.cwd, "switch", "-qc", "side")
          git(f.cwd, "commit", "--allow-empty", "-qm", "side")
          git(f.cwd, "switch", "-q", "lane-a")
          git(f.cwd, "commit", "--allow-empty", "-qm", "main")
          git(f.cwd, "merge", "--no-ff", "-qm", "merge", "side")
        } else if (scenario === "nonancestor") {
          git(f.cwd, "checkout", "--orphan", "other-root")
          git(f.cwd, "commit", "--allow-empty", "-qm", "root")
          git(f.cwd, "branch", "-f", "lane-a", "HEAD")
          git(f.cwd, "switch", "-q", "lane-a")
        } else if (scenario === "rewrite") {
          git(f.cwd, "commit", "--amend", "--allow-empty", "-qm", "rewritten")
        } else if (scenario === "outside") {
          writeFileSync(join(f.cwd, "unrelated"), "bad\n")
          git(f.cwd, "add", "unrelated")
          git(f.cwd, "commit", "-qm", "outside")
        } else {
          git(f.cwd, "commit", "--allow-empty", "-qm", "advance")
          if (scenario === "branch") git(f.cwd, "switch", "-qc", "other")
        }
        const expected = { merge: /merge commit since base/, branch: /current branch differs from admitted branch lane-a/,
          nonancestor: /base revision is not an ancestor/, rewrite: /base revision is not an ancestor/,
          outside: /out-of-scope: unrelated/, scout: /scout HEAD changed from base/, legacy: /no admitted branch/ }[scenario]
        if (action === "resume") m.done()
        const status = await bridge.status(f.cwd, task.session_id)
        assert.equal(status.acceptance_blocked, true, scenario)
        if (scenario !== "outside") assert.equal(status.head_on_lane, false, scenario)
        await assert.rejects(bridge[action](f.cwd, task.session_id, "continue"), expected)
      } finally { f.close() }
    }
  }
})

test("provider fallback remains blocked after an in-scope commit", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, noCodex)
    const task = await bridge.start(f.cwd, "lane", "worker", f.scope, "work")
    git(f.cwd, "commit", "--allow-empty", "-qm", "advance")
    m.failCommand("quota exhausted")
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.state, "blocked_partial_work")
    assert.equal(status.head_on_lane, true)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})


test("an enabled bridge never probes or launches disabled Command Code and selects Pi", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const denied = () => { throw new Error("Disabled Command Code was called") }
    const command = { ...m.command, available: denied, start: denied }
    const bridge = makeRuntimeBridge(piAdapter(m.api), command, recordingCodex(m), undefined, undefined, { ...ALL_HARNESSES, "command-code": false })
    const check = await bridge.modelCheck(f.cwd, "worker")
    assert.equal(check.command_code, null)
    assert.equal(check.primary.backend, "pi")
    const started = await bridge.start(f.cwd, "enabled route", "worker", f.scope, "Provide proof")
    assert.equal(started.backend, "pi")
    assert.doesNotMatch(started.fallback_reason ?? "", /Command Code/i)
    assert.equal(commandCalls(m.calls).length, 0)
    assert.equal(piCreates(m.calls).length, 1)
    m.failPi("provider quota exceeded")
    const status = await bridge.status(f.cwd, started.session_id)
    assert.equal(status.backend, "codex")
    assert.equal(codexCalls(m.calls).length, 1)
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { f.close() }
})

test("an enabled bridge never probes or launches disabled Command Code for scout or mechanic", async () => {
  for (const tier of ["scout", "mechanic"] as const) {
    const f = fixture()
    try {
      const m = fake(f.cwd)
      const denied = () => { throw new Error("Disabled Command Code was called") }
      const command = { ...m.command, available: denied, start: denied }
      const bridge = makeRuntimeBridge(piAdapter(m.api), command, recordingCodex(m), undefined, undefined, { ...ALL_HARNESSES, "command-code": false })
      const check = await bridge.modelCheck(f.cwd, tier)
      assert.equal(check.command_code, null)
      assert.equal(check.primary.backend, "pi")
      const scope = tier === "scout" ? { ...f.scope, writable_paths: [] } : f.scope
      const started = await bridge.start(f.cwd, "enabled route", tier, scope, "Provide proof")
      assert.equal(started.backend, "pi")
      assert.doesNotMatch(started.fallback_reason ?? "", /Command Code/i)
      assert.equal(commandCalls(m.calls).length, 0)
      assert.equal(piCreates(m.calls).length, 1)
      m.failPi("provider quota exceeded")
      const status = await bridge.status(f.cwd, started.session_id)
      assert.equal(status.backend, "codex")
      assert.equal(codexCalls(m.calls).length, 1)
      assert.equal(commandCalls(m.calls).length, 0)
    } finally { f.close() }
  }
})

for (const disabled of ["pi", "opencode-go"] as const) {
  test(`disabled ${disabled} never opens the Pi adapter; Codex remains available`, async () => {
    const f = fixture()
    try {
      const m = fake(f.cwd)
      const denied = () => { throw new Error("Disabled adapter was called") }
      const switches = { ...ALL_HARNESSES, "command-code": false, [disabled]: false }
      const bridge = makeRuntimeBridge(denied, { ...m.command, available: denied, start: denied }, recordingCodex(m), undefined, undefined, switches)
      const check = await bridge.modelCheck(f.cwd, "worker")
      assert.equal(check.pi_fallback, null)
      assert.equal(check.primary.backend, "codex")
      assert.equal((await bridge.start(f.cwd, "enabled route", "worker", f.scope, "Provide proof")).backend, "codex")
      assert.equal(codexCalls(m.calls).length, 1)
    } finally { f.close() }
  })
}

test("disabling an admitted executor refuses resume and steer before effects but preserves observation and cancellation", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), switches = { ...ALL_HARNESSES }
    let cancels = 0
    const command = { ...m.command, cancel: () => { cancels++; return true } }
    const bridge = makeRuntimeBridge(piAdapter(m.api), command, noCodex, undefined, undefined, switches)
    const started = await bridge.start(f.cwd, "old session", "worker", f.scope, "Provide proof")
    switches["command-code"] = false
    const file = join(stateDir(f.cwd), started.session_id + ".json")
    const before = readFileSync(file, "utf8")
    await assert.rejects(bridge.steer(f.cwd, started.session_id, "Continue"), /disabled in harnesses.json/)
    m.done()
    await assert.rejects(bridge.resume(f.cwd, started.session_id, "Continue"), /disabled in harnesses.json/)
    assert.equal(cancels, 0)
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(readFileSync(file, "utf8"), before)
    assert.equal((await bridge.status(f.cwd, started.session_id)).backend, "command-code")
    assert.equal((await bridge.cancel(f.cwd, started.session_id)).interrupted, true)
    assert.equal(cancels, 1)
  } finally { f.close() }
})

test("all disabled routes fail before a provider probe or session lease is created", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), denied = () => { throw new Error("Disabled adapter was called") }
    const bridge = makeRuntimeBridge(denied, { ...m.command, available: denied, start: denied },
      { ...noCodex, available: denied, start: denied }, undefined, undefined, NO_HARNESSES)
    assert.equal((await bridge.modelCheck(f.cwd, "worker")).primary.available, false)
    await assert.rejects(bridge.start(f.cwd, "disabled", "worker", f.scope, "Provide proof"), /No enabled routes/)
    assert.equal(existsSync(readStateDir(f.cwd)), false)
  } finally { f.close() }
})

test("global bridge disable blocks every launch and probe with native harnesses still enabled", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), denied = () => { throw new Error("Disabled adapter was called") }
    const switches = { ...ALL_HARNESSES, "pi-subagent-bridge": false }
    const bridge = makeRuntimeBridge(denied, { ...m.command, available: denied, start: denied },
      { ...noCodex, available: denied, start: denied }, undefined, undefined, switches)
    await assert.rejects(bridge.modelCheck(f.cwd, "worker"), /pi-subagent-bridge is disabled/)
    await assert.rejects(bridge.start(f.cwd, "disabled", "worker", f.scope, "Provide proof"), /pi-subagent-bridge is disabled/)
    assert.equal(existsSync(readStateDir(f.cwd)), false)
  } finally { f.close() }
})

test("native delegation suppresses the Codex availability subprocess", () => {
  const f = fixture(), path = process.env.PATH, old = process.env.USR_DELEGATION
  try {
    const marker = join(f.root, "probed"), bin = join(f.root, "codex")
    writeFileSync(bin, `#!/bin/sh\nprintf probed > '${marker}'\nprintf 'Logged in using ChatGPT\\n'\n`, { mode: 0o755 })
    process.env.PATH = f.root
    delete process.env.USR_DELEGATION
    assert.equal(codexAvailable(ALL_HARNESSES), true)
    assert.equal(readFileSync(marker, "utf8"), "probed")
    rmSync(marker)
    process.env.USR_DELEGATION = "native"
    assert.equal(codexAvailable(ALL_HARNESSES), false)
    assert.equal(existsSync(marker), false)
  } finally {
    if (path === undefined) delete process.env.PATH
    else process.env.PATH = path
    if (old === undefined) delete process.env.USR_DELEGATION
    else process.env.USR_DELEGATION = old
    f.close()
  }
})

test("a running bridge cannot fallback, resume or steer after global disable; cancellation remains available", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), switches = { ...ALL_HARNESSES }
    let cancels = 0
    const command = { ...m.command, cancel: () => { cancels++; return true } }
    const bridge = makeRuntimeBridge(piAdapter(m.api), command, noCodex, undefined, undefined, switches)
    const started = await bridge.start(f.cwd, "old session", "worker", f.scope, "Provide proof")
    switches["pi-subagent-bridge"] = false
    m.failCommand("provider quota exceeded")
    const file = join(stateDir(f.cwd), started.session_id + ".json")
    const before = readFileSync(file, "utf8")
    await assert.rejects(bridge.status(f.cwd, started.session_id), /pi-subagent-bridge is disabled/)
    await assert.rejects(bridge.resume(f.cwd, started.session_id, "Continue"), /pi-subagent-bridge is disabled/)
    await assert.rejects(bridge.steer(f.cwd, started.session_id, "Continue"), /pi-subagent-bridge is disabled/)
    assert.equal(readFileSync(file, "utf8"), before)
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal((await bridge.cancel(f.cwd, started.session_id)).interrupted, true)
    assert.equal(cancels, 1)
  } finally { f.close() }
})

test("native delegation prevents status fallback and all probes while permitting cancellation", async () => {
  const f = fixture(), old = process.env.USR_DELEGATION, oldParent = process.env.USR_NATIVE_PARENT
  try {
    delete process.env.USR_DELEGATION
    delete process.env.USR_NATIVE_PARENT
    const m = fake(f.cwd)
    let probes = 0, cancels = 0
    const command = { ...m.command, available: () => { probes++; return true }, cancel: () => { cancels++; return true } }
    const bridge = makeRuntimeBridge(piAdapter(m.api), command, noCodex, undefined, undefined, ALL_HARNESSES)
    const started = await bridge.start(f.cwd, "old session", "worker", f.scope, "Provide proof")
    m.failCommand("provider quota exceeded")
    const file = join(stateDir(f.cwd), started.session_id + ".json")
    const before = readFileSync(file, "utf8"), priorProbes = probes
    process.env.USR_DELEGATION = "native"
    await assert.rejects(bridge.modelCheck(f.cwd, "worker"))
    await assert.rejects(bridge.status(f.cwd, started.session_id))
    await assert.rejects(bridge.resume(f.cwd, started.session_id, "Continue"))
    await assert.rejects(bridge.steer(f.cwd, started.session_id, "Continue"))
    assert.equal(probes, priorProbes)
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(readFileSync(file, "utf8"), before)
    assert.equal((await bridge.cancel(f.cwd, started.session_id)).interrupted, true)
    assert.equal(cancels, 1)
    process.env.USR_NATIVE_PARENT = "opencode"
    await assert.rejects(bridge.cancel(f.cwd, started.session_id))
    assert.equal(cancels, 1)
  } finally {
    if (old === undefined) delete process.env.USR_DELEGATION
    else process.env.USR_DELEGATION = old
    if (oldParent === undefined) delete process.env.USR_NATIVE_PARENT
    else process.env.USR_NATIVE_PARENT = oldParent
    f.close()
  }
})

test("disabled Codex is neither probed nor used when an enabled Pi route fails", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), denied = () => { throw new Error("Disabled Codex was called") }
    const switches = { ...ALL_HARNESSES, "command-code": false, codex: false }
    const bridge = makeRuntimeBridge(piAdapter(m.api), m.command,
      { ...noCodex, available: denied, start: denied }, undefined, undefined, switches)
    assert.equal((await bridge.modelCheck(f.cwd, "worker")).codex, null)
    const started = await bridge.start(f.cwd, "enabled Pi", "worker", f.scope, "Provide proof")
    m.failPi("provider quota exceeded")
    const status = await bridge.status(f.cwd, started.session_id)
    assert.equal(status.backend, "pi")
    assert.equal(codexCalls(m.calls).length, 0)
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { f.close() }
})


test("legacy Pi failure cannot revive disabled Command Code and releases its terminal lease", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), state = stateDir(f.cwd)
    const id = "usrw_01234567-89ab-cdef-0123-456789abcdef"
    writeFileSync(join(state, id + ".json"), JSON.stringify({
      id, cwd: f.cwd, tier: "worker", title: "Legacy Pi lane", task: "Edit README", scope: f.scope, backend: "pi", attempts: 1,
      pi_id: "ses_fixture", primary_model: { providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "high" },
      command_model: "deepseek/deepseek-v4.1-flash", command_effort: "high", remaining_pi: [],
    }))
    claimWorktree(state, f.cwd, id)
    m.failPi("429 quota exhausted")
    const denied = () => { throw new Error("Disabled Command Code was called") }
    const bridge = makeRuntimeBridge(piAdapter(m.api), { ...m.command, available: denied, start: denied }, noCodex, undefined, undefined, { ...ALL_HARNESSES, "command-code": false })
    const status = await bridge.status(f.cwd, id)
    assert.equal(status.backend, "pi")
    assert.equal(status.state, "failed")
    assert.equal(commandCalls(m.calls).length, 0)
    assert.equal(activeWorktreeOwner(state, f.cwd), null)
  } finally { f.close() }
})
