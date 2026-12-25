import { makeHybridBridge as makeRuntimeBridge } from "../src/hybrid.ts"
import { ALL_HARNESSES, FX_OFF, GO_OFF, NO_HARNESSES, scratchTmpdir } from "./harness-fixtures.ts"
import { piAdapter } from "./harness-fixtures.ts"
import test from "node:test"
import assert from "node:assert/strict"
import { execFileSync, spawn, spawnSync } from "node:child_process"
import { appendFileSync, chmodSync, copyFileSync, existsSync, mkdtempSync, mkdirSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync, realpathSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { fileURLToPath } from "node:url"
import { hybridOwnerOps, makeHybridBridge, type Scope } from "./harness-fixtures.ts"
import { HostBudgetBusyError } from "../src/admission.ts"
import { stateDir, readStateDir } from "../src/git.ts"
import { inspectStored } from "./worker-fixtures.ts"
import { STEER_LIMIT, TURN_LIMIT_CONTINUATIONS, type ExecutionPlan } from "../src/session.ts"
import { startCodex, codexAvailable, codexResult, cancelCodex, codexSession } from "../src/codex.ts"
import type { LaunchRequest } from "../src/launch.ts"
import { ROOT_PLANS, type CliPin, type RootPlan } from "../src/policy.ts"
import { FX_CAPABILITIES, type FxAdapter } from "../src/fx.ts"
import { PI_RUN_DEADLINE_MS } from "../src/tier-policy.ts"
import type { PiPort } from "../src/bridge.ts"
import { activeWorktreeOwner, claimWorktree } from "../src/worktree-lease.ts"
import { ExhaustionStore } from "../src/exhaustion.ts"
import { supervisorTempRoot, writeAdmission } from "../src/pi-supervisor.ts"
import { processStartTime, type CommandRun } from "../src/process-run.ts"

const git = (cwd: string, ...args: string[]) =>
  execFileSync("git", ["-C", cwd, ...args], { encoding: "utf8" }).trim()
const shellQuote = (value: string) => "'" + value.replaceAll("'", "'\\''") + "'"

function fixture() {
  const root = realpathSync(mkdtempSync(join(scratchTmpdir(), "usr-hybrid-")))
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
  let openRouter = false, tokenPass = false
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
      ...(openRouter ? [{ id: "deepseek/deepseek-v4.1-flash-1214", providerID: "openrouter" }] : []),
      ...(tokenPass ? [{ id: "deepseek/deepseek-v4.1-flash-1214", providerID: "vercel-ai-gateway" }] : []),
    ].map(({ id, providerID }) => ({
      id, providerID,
      variants: (providerID === "openrouter" || providerID === "vercel-ai-gateway" ? ["off", "low", "high", "max"] : variants).map((variant) => ({ id: variant })),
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
        sessionId: "codex-session", error: commandFailure, finalText: commandFinalText ?? "failed" }, stderr: null } :
      commandDone ?
      { state: "succeeded", result: { subtype: "success" as const,
        sessionId: "codex-session", finalText: "proof\nACCEPTANCE: met" }, stderr: null } :
      { state: "running", result: null, stderr: null },
    cancel: () => true,
    session: () => "codex-session",
  }
  return {
    api, command, calls,
    failPi: (error: string) => { piState = "failed"; piError = { code: 429, message: error } },
    setPiState: (state: string) => { piState = state },
    setPiText: (text: string) => { piText = text },
    omitGo: () => { variants = [] },
    steerUnacknowledged: (requestId: string) => { steerData = { request_id: requestId, accepted: false, delivery_status: "pending" } },
    withDevin: () => { devin = true },
    withOpenRouter: () => { openRouter = true },
    withTokenPass: () => { tokenPass = true },
    noCommand: () => { commandAvailable = false },
    failCommand: (error: string, finalText?: string) => {
      commandFailure = error; commandFinalText = finalText ?? null
    },
    done: () => { commandDone = true },
  }
}
const noCodex = { available: () => false, start: startCodex, status: codexResult, cancel: cancelCodex, session: codexSession }
const gateOpen = { openRouter: async (): Promise<string | null> => null }
const gateClosed = { openRouter: async (): Promise<string | null> => "test gate closed" }
const commandCalls = (calls: unknown[]) =>
  calls.filter((value): value is ReturnType<typeof recorded> => !!value && typeof value === "object" && "command" in value)
const piCreates = (calls: unknown[]) =>
  calls.filter((value) => !!value && typeof value === "object" && "label" in value)

const admissionPlans: ExecutionPlan[] = [
  { kind: "leaf", target: { executor: "codex", selection: ROOT_PLANS.worker.codex } },
  ROOT_PLANS.worker,
  { ...ROOT_PLANS.worker, kind: "fx-fallback", fx: { provider: "fixture", model: "fixture", effort: "high", runtimeVersion: "0.0.21" } },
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
          assert.equal(saved.attempts, plan.kind === "codex-last" ? 1 : 0)
          assert.equal(activeWorktreeOwner(directory, f.cwd), sessionId)
          if (outcome === "launch failure") throw failure
        }
        const bridge = makeHybridBridge(piAdapter({ ...m.api, create: async input => { onLaunch(); return m.api.create(input) } }),
          { ...m.command, start: request => { onLaunch(); return m.command.start(request) } }, () => plan)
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
        const retained = outcome === "success" || outcome === "launch failure"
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
      const errors = join(f.root, "codex-" + control.starts + ".stderr")
      writeFileSync(errors, "session: codex-session\n")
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

test("model check reports Codex primary with its tier pins when OpenCode Go is off", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF)
    const expected = [
      ["scout", "gpt-6-luna", "medium"],
      ["mechanic", "gpt-6-luna", "high"],
      ["worker", "gpt-6.1-terra", "high"],
    ] as const
    for (const [tier, model, effort] of expected) {
      const status = await bridge.modelCheck(f.cwd, tier)
      assert.equal(status.primary.backend, "codex")
      assert.equal(status.primary.available, true)
      assert.equal(status.codex?.model, model)
      assert.equal(status.codex?.effort, effort)
      assert.equal(status.codex?.available, true)
      assert.equal("command_code" in status, false)
    }
  } finally { f.close() }
})

test("writer prompts permit publishing only the assigned lane branch", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const leaf: ExecutionPlan = { kind: "leaf", target: { executor: "codex", selection: ROOT_PLANS.worker.codex } }
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, () => leaf)
    await bridge.start(f.cwd, "publish-contract", "worker", f.scope, "Edit README")
    const launches = commandCalls(m.calls)
    assert.equal(launches.length, 1)
    assert.match(launches[0].prompt, /must push the reviewed lane branch before terminal handoff/)
    assert.doesNotMatch(launches[0].prompt, /switch branches, push/)
  } finally { f.close() }
})

test("expert prefers OpenCode Go Max and never admits Devin", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, undefined, gateClosed)
    m.withDevin()
    const check = await bridge.modelCheck(f.cwd, "expert")
    assert.deepEqual(check.primary.model, { providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "max" })
    assert.equal(check.primary.available, true)
    assert.deepEqual(check.fallback?.model, { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "max" })
    assert.equal(check.fallback?.available, false)
    assert.match(JSON.stringify(check.fallback), /ZDR\/budget preflight/)
    assert.deepEqual(check.terminal?.model, { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "max" })
    assert.equal(check.codex, null)
    const started = await bridge.start(f.cwd, "escalate", "expert", f.scope, "Work")
    assert.equal(started.backend, "pi")
    assert.deepEqual((await bridge.status(f.cwd, started.session_id)).model,
      { providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "max" })
    assert.equal(piCreates(m.calls).length, 1)
  } finally { f.close() }
})

test("expert blocks without launching when OpenCode Go and the terminal OpenRouter gate are unavailable", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.withOpenRouter()
    m.omitGo()
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, undefined, gateClosed)
    const check = await bridge.modelCheck(f.cwd, "expert")
    assert.deepEqual(check.primary.model, { providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "max" })
    assert.equal(check.primary.available, false)
    assert.deepEqual(check.fallback?.model, { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "max" })
    assert.equal(check.fallback?.available, false)
    await assert.rejects(bridge.start(f.cwd, "escalate", "expert", f.scope, "Work"), /Expert admission blocked/)
    assert.equal(m.calls.length, 0)
  } finally { f.close() }
})

test("Codex availability requires the executable behind a PATH shim", async () => {
  const f = fixture(), previous = { HOME: process.env.HOME, PATH: process.env.PATH, XDG_CACHE_HOME: process.env.XDG_CACHE_HOME, SYNC_XSH_CACHE: process.env.SYNC_XSH_CACHE }
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), undefined)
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
    writeFileSync(join(bin, "agent-admit"), '#!/bin/sh\nwhile [ "$1" != -- ]; do shift; done\nshift\nexec "$@"\n', { mode: 0o755 })
    process.env.SYNC_XSH_CACHE = process.env.SYNC_XSH_CACHE ?? join(previous.XDG_CACHE_HOME ?? join(previous.HOME ?? "", ".cache"), "usr-xsh")
    process.env.HOME = f.root
    process.env.PATH = shims + ":" + previous.PATH
    assert.equal((await bridge.modelCheck(f.cwd, "scout")).codex?.available, false)

    writeFileSync(join(bin, "codex"), '#!/bin/sh\nprintf "Logged in using ChatGPT\\n"\n', { mode: 0o755 })
    assert.equal((await bridge.modelCheck(f.cwd, "scout")).codex?.available, true)
  } finally {
    for (const [key, value] of Object.entries(previous)) {
      if (value === undefined) delete process.env[key]
      else process.env[key] = value
    }
    f.close()
  }
})

test("a restarted codex retains its admitted pair after a policy change", async () => {
    const f = fixture()
    try {
      const oldPin: CliPin = { model: "fixture-before", effort: "high" }
      const newPin: CliPin = { model: "fixture-after", effort: "medium" }
      const plan: RootPlan = ROOT_PLANS.worker
      const withPin = (pin: CliPin): RootPlan => ({ ...plan, codex: pin })
      const m = fake(f.cwd)
      const before = makeHybridBridge(piAdapter(m.api), m.command, () => withPin(oldPin), undefined, GO_OFF)
      const task = await before.start(f.cwd, "snapshot", "worker", f.scope, "Verify the pin")
      assert.equal(task.backend, "codex")
      m.done()
      const after = makeHybridBridge(piAdapter(m.api), m.command, () => withPin(newPin), undefined, GO_OFF)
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

test("a quota-blocked session stays blocked after restart under a changed policy", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const before = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF)
    const task = await before.start(f.cwd, "snapshot", "scout", { ...f.scope, writable_paths: [] }, "Inspect README")
    m.failCommand("quota exhausted")
    const changedPlan: RootPlan = ROOT_PLANS.scout
    const after = makeHybridBridge(piAdapter(m.api), m.command,
      () => ({ ...changedPlan, pi: [{ providerID: "opencode-go", id: "unavailable-new-model", variant: "high" }] }), undefined, GO_OFF, gateClosed)
    const status = await after.status(f.cwd, task.session_id)
    assert.equal(status.backend, "codex")
    assert.equal(status.state, "blocked_fallback")
    assert.equal(piCreates(m.calls).length, 0)
    assert.equal(commandCalls(m.calls).length, 1)
  } finally { f.close() }
})

test("Codex dispatches stay unbounded by any run deadline", async () => {
  const g = fixture()
  try {
    const m = fake(g.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
    const started = await bridge.start(g.cwd, "codex-unbounded", "worker", g.scope, "Edit README")
    assert.equal(started.backend, "codex")
    assert.equal(started.run_deadline_ms, null)
    const status = await bridge.status(g.cwd, started.session_id)
    assert.equal(status.run_deadline_ms, null)
  } finally { g.close() }
})

test("scout and mechanic use the pinned Codex models even when Go has no models", async () => {
  for (const [tier, effort] of [["scout", "medium"], ["mechanic", "high"]] as const) {
    const f = fixture()
    try {
      const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, FX_OFF)
      m.omitGo()
      const scope = tier === "scout" ? { ...f.scope, writable_paths: [] } : f.scope
      const started = await bridge.start(f.cwd, tier, tier, scope, "Provide evidence")
      assert.equal(started.backend, "codex")
      assert.match(started.fallback_reason ?? "", /continued on Codex/)
      assert.equal(commandCalls(m.calls).length, 1)
      assert.equal(piCreates(m.calls).length, 0)
      assert.match(JSON.stringify(commandCalls(m.calls)[0]), /"model":"gpt-6-luna"/)
      assert.match(JSON.stringify(commandCalls(m.calls)[0]), new RegExp('"effort":"' + effort + '"'))
      m.done()
      const result = await bridge.status(f.cwd, started.session_id)
      assert.equal(result.model, "gpt-6-luna")
      assert.equal(result.effort, effort)
    } finally { f.close() }
  }
})

test("missing Codex with OpenCode Go disabled fails admission", async () => {
  for (const tier of ["scout", "mechanic"] as const) {
    const f = fixture()
    try {
      const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF)
      m.noCommand()
      const scope = tier === "scout" ? { ...f.scope, writable_paths: [] } : f.scope
      await assert.rejects(bridge.start(f.cwd, tier, tier, scope, "Find proof"), /unavailable/)
      assert.equal(commandCalls(m.calls).length, 0)
      assert.equal(piCreates(m.calls).length, 0)
    } finally { f.close() }
  }
})

test("a quota failure on a clean worktree blocks when no other route is enabled", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF)
    const started = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    m.failCommand("quota exceeded, allowance exhausted")
    const result = await bridge.status(f.cwd, started.session_id)
    assert.equal(result.backend, "codex")
    assert.equal(result.state, "blocked_fallback")
    assert.match(result.fallback_notice ?? "", /Fallback blocked.*unavailable/)
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})

test("a known-exhausted Codex route fails the next admission without launching", async () => {
  const f = fixture()
  const second = join(f.root, ".work", "wt", "b")
  git(f.root, "worktree", "add", "-qb", "lane-b", second)
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF, gateClosed)
    const first = await bridge.start(f.cwd, "edit", "worker", f.scope, "Do scoped work")
    assert.equal(first.backend, "codex")

    m.failCommand("Insufficient credits")
    const fallen = await bridge.status(f.cwd, first.session_id)
    assert.equal(fallen.backend, "codex")
    assert.equal(fallen.state, "blocked_fallback")

    await assert.rejects(bridge.start(second, "next", "worker", f.scope, "Do scoped work"), /exhausted/)
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})

test("a credit failure is recorded account-wide and skips every Codex model at the next admission", async () => {
  const f = fixture()
  const second = join(f.root, ".work", "wt", "b")
  git(f.root, "worktree", "add", "-qb", "lane-b", second)
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF, gateClosed)
    const first = await bridge.start(f.cwd, "edit", "worker", f.scope, "Do scoped work")
    assert.equal(first.backend, "codex")

    m.failCommand("Error: Insufficient credits for Codex.\nBuy extra usage (pay-as-you-go at API cost, zero markup) or upgrade: https://example.invalid/billing")
    const fallen = await bridge.status(f.cwd, first.session_id)
    assert.equal(fallen.backend, "codex")
    assert.equal(fallen.state, "blocked_fallback")

    // The credit failure is recorded once, account-wide, with its reason: the per-model key is never written.
    const stored: unknown = JSON.parse(readFileSync(join(stateDir(f.cwd), "exhaustion.json"), "utf8")) as unknown
    const routes = (stored as { routes: Record<string, { reason: string; until: number }> }).routes
    assert.match(routes["codex:*"]?.reason ?? "", /Insufficient credits/)
    assert.ok(routes["codex:*"].until > Date.now() + 23 * 3_600_000)
    assert.equal(routes["codex:gpt-6.1-terra"], undefined)

    await assert.rejects(bridge.start(second, "next", "mechanic", f.scope, "Do scoped work"), /exhausted/)
    assert.equal(commandCalls(m.calls).length, 1)
  } finally { f.close() }
})

test("the terminal OpenRouter route admits only after every included route is unavailable", async () => {
  const f = fixture()
  try {
    let gateCalls = 0
    const m = fake(f.cwd)
    m.withOpenRouter()
    m.noCommand()
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF,
      { openRouter: async () => { gateCalls++; return null } })
    const started = await bridge.start(f.cwd, "terminal", "worker", f.scope, "Do scoped work")
    assert.equal(started.backend, "pi")
    const terminalStatus = await bridge.status(f.cwd, started.session_id)
    assert.deepEqual(terminalStatus.model, { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "high" })
    assert.match(started.fallback_reason ?? "", /terminal OpenRouter route/)
    assert.equal(gateCalls, 1)
    assert.equal(piCreates(m.calls).length, 1)
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { f.close() }
})

test("no paid request is attempted while an included route can serve", async () => {
  const f = fixture()
  try {
    let gateCalls = 0
    const m = fake(f.cwd)
    m.withOpenRouter()
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, undefined,
      { openRouter: async () => { gateCalls++; return null } })
    const started = await bridge.start(f.cwd, "included-first", "worker", f.scope, "Do scoped work")
    assert.equal(started.backend, "codex")
    assert.equal(gateCalls, 0)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})

test("a closed OpenRouter gate blocks the terminal route without launching Pi", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.withOpenRouter()
    m.noCommand()
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF, gateClosed)
    await assert.rejects(bridge.start(f.cwd, "gated", "worker", f.scope, "Do scoped work"),
      /terminal OpenRouter route also unavailable.*test gate closed/)
    assert.equal(piCreates(m.calls).length, 0)
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { f.close() }
})

test("expert admits the terminal OpenRouter Max route only when OpenCode Go is unavailable", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.withOpenRouter()
    m.omitGo()
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, undefined, gateOpen)
    const started = await bridge.start(f.cwd, "expert-terminal", "expert", f.scope, "Hard work")
    assert.equal(started.backend, "pi")
    assert.deepEqual((await bridge.status(f.cwd, started.session_id)).model,
      { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "max" })
    assert.equal(piCreates(m.calls).length, 1)
  } finally { f.close() }
})

test("expert tries Token Pass Max after OpenCode Go and before the terminal OpenRouter route", async () => {
  const f = fixture()
  try {
    let gateCalls = 0
    const m = fake(f.cwd)
    m.withTokenPass()
    m.withOpenRouter()
    m.omitGo()
    const switches = { ...ALL_HARNESSES, "vercel-token-pass": true }
    const bridge = makeRuntimeBridge(piAdapter(m.api, switches), m.command, undefined, undefined, switches,
      { openRouter: async () => { gateCalls++; return null } })
    const check = await bridge.modelCheck(f.cwd, "expert")
    assert.deepEqual(check.primary.model, { providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "max" })
    assert.equal(check.primary.available, false)
    assert.deepEqual(check.fallback?.model, { providerID: "vercel-ai-gateway", id: "deepseek/deepseek-v4.1-flash-1214", variant: "max" })
    assert.equal(check.fallback?.available, true)
    assert.deepEqual(check.terminal?.model, { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "max" })
    const started = await bridge.start(f.cwd, "expert-token-pass", "expert", f.scope, "Hard work")
    assert.equal(started.backend, "pi")
    assert.deepEqual((await bridge.status(f.cwd, started.session_id)).model,
      { providerID: "vercel-ai-gateway", id: "deepseek/deepseek-v4.1-flash-1214", variant: "max" })
    assert.equal(gateCalls, 0)
    assert.equal(piCreates(m.calls).length, 1)
  } finally { f.close() }
})

test("a pre-edit Codex failure continues on the terminal route without edits", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.withOpenRouter()
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF, gateOpen)
    const started = await bridge.start(f.cwd, "mid-run-terminal", "worker", f.scope, "Do scoped work")
    assert.equal(started.backend, "codex")
    m.failCommand("quota exhausted")
    const status = await bridge.status(f.cwd, started.session_id)
    assert.equal(status.backend, "pi")
    assert.equal(typeof status.model === "object" ? status.model.providerID : null, "openrouter")
    assert.equal(piCreates(m.calls).length, 1)
  } finally { f.close() }
})

test("an explicit model-not-found error blocks without another enabled route", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF, gateClosed)
    const task = await bridge.start(f.cwd, "read", "scout", { ...f.scope, writable_paths: [] }, "Locate evidence")
    m.failCommand("model not found")
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.backend, "codex")
    assert.equal(status.state, "blocked_fallback")
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})

test("quota in task prose is not a provider error and never causes fallback", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF)
    const task = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    m.failCommand("ordinary task failure", "The project's quota assertion failed")
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.backend, "codex")
    assert.equal(status.state, "failed")
    assert.match(status.fallback_reason ?? "", /continued on Codex/)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})

test("Command quota after edits cannot replay partial work on Go", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
    const task = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    writeFileSync(join(f.cwd, "README"), "partial\n")
    m.failCommand("rate limit exceeded")
    const result = await bridge.status(f.cwd, task.session_id)
    assert.equal(result.backend, "codex")
    assert.equal(result.state, "blocked_partial_work")
    assert.match(result.fallback_notice ?? "", /decide manually/)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})

test("an untracked file beside a credit failure blocks fallback as partial work", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
    const task = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    writeFileSync(join(f.cwd, "stray.txt"), "learned\n")
    m.failCommand("Error: Insufficient credits for Codex.")
    const result = await bridge.status(f.cwd, task.session_id)
    assert.equal(result.backend, "codex")
    assert.equal(result.state, "blocked_partial_work")
    assert.deepEqual(result.changed_paths, ["stray.txt"])
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})

test("an admission that no route accepts leaves the worktree startable", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.omitGo()
    const blocked = makeHybridBridge(piAdapter(m.api), noCodex, undefined, undefined, undefined, gateClosed)
    await assert.rejects(blocked.start(f.cwd, "one", "worker", f.scope, "Edit README"), /unavailable/)
    assert.equal(piCreates(m.calls).length, 0)
    assert.equal(activeWorktreeOwner(stateDir(f.cwd), f.cwd), null)
    const started = await makeHybridBridge(piAdapter(m.api), m.command).start(f.cwd, "two", "worker", f.scope, "Edit README")
    assert.equal(activeWorktreeOwner(stateDir(f.cwd), f.cwd), started.session_id)
  } finally { f.close() }
})

test("cancel releases a blocked_admission lease unless a Pi run is live in the worktree", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    let live: string[] = []
    const api = { ...m.api, active: async () => live, prompt: async () => { throw new Error("worker did not launch") } }
    const bridge = makeHybridBridge(piAdapter(api), noCodex)
    await assert.rejects(bridge.start(f.cwd, "one", "worker", f.scope, "Edit README"), /worktree lease retained/)
    const id = activeWorktreeOwner(stateDir(f.cwd), f.cwd)!
    assert.equal((await bridge.status(f.cwd, id)).state, "blocked_admission")
    live = ["ses_fixture"]
    await assert.rejects(bridge.cancel(f.cwd, id), /Pi run is live/)
    assert.equal(activeWorktreeOwner(stateDir(f.cwd), f.cwd), id)
    live = []
    const cancelled = await bridge.cancel(f.cwd, id)
    assert.deepEqual([cancelled.released, cancelled.interrupted], [true, false])
    assert.equal(activeWorktreeOwner(stateDir(f.cwd), f.cwd), null)
  } finally { f.close() }
})

test("model check reports an exhausted route as unavailable with its reset time", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), noCodex, undefined, undefined, undefined, gateClosed)
    const go = { executor: "pi", providerID: "opencode-go", id: "deepseek-v4.1-flash" } as const
    const before = await bridge.modelCheck(f.cwd, "worker") as { pi_fallback: { available: boolean } }
    assert.equal(before.pi_fallback.available, true)
    await new ExhaustionStore(stateDir(f.cwd)).record(go, "429 usage limit; try again in 2 hours")
    const after = await bridge.modelCheck(f.cwd, "worker") as { pi_fallback: { available: boolean; issue: string } }
    assert.equal(after.pi_fallback.available, false)
    assert.match(after.pi_fallback.issue, /exhausted until .*usage limit/)
  } finally { f.close() }
})

test("cancel releases a blocked_partial_work lease after the parent preserves the work", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF, gateClosed)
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
    await assert.rejects(bridge.start(f.cwd, "next", "worker", f.scope, "Edit README"), /exhausted/)
  } finally { f.close() }
})

test("unavailable Go fallback blocks and stays blocked without polling retries", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
    m.omitGo()
    const task = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    m.failCommand("quota exhausted")
    const first = await bridge.status(f.cwd, task.session_id)
    assert.equal(first.state, "blocked_fallback")
    assert.match(first.fallback_notice ?? "", /Fallback blocked.*unavailable/)
    const second = await bridge.status(f.cwd, task.session_id)
    assert.equal(second.state, "blocked_fallback")
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(piCreates(m.calls).length, 0)
    await assert.rejects(bridge.start(f.cwd, "other", "worker", f.scope, "Edit README"), /active worker/)
  } finally { f.close() }
})

test("a quota failure on the final route never restarts the worker", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF)
    const task = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    m.failCommand("quota exceeded")
    const result = await bridge.status(f.cwd, task.session_id)
    assert.equal(result.backend, "codex")
    assert.equal(result.state, "blocked_fallback")
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})

test("uncertain Command termination must not start another provider", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const command = { ...m.command,
      status: () => ({ state: "unknown_or_interrupted", result: null, stderr: "quota exhausted" }) }
    const bridge = makeHybridBridge(piAdapter(m.api), command)
    const task = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
    const result = await bridge.status(f.cwd, task.session_id)
    assert.equal(result.backend, "codex")
    assert.equal(result.state, "unknown_or_interrupted")
    assert.equal(piCreates(m.calls).length, 0)
    await assert.rejects(bridge.start(f.cwd, "other", "worker", f.scope, "Edit README"), /active worker/)
  } finally { f.close() }
})

test("two overlapping status requests cannot duplicate a blocked fallback", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF)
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
    assert.equal(piCreates(m.calls).length, 0)
    assert.equal(commandCalls(m.calls).length, 1)
  } finally { f.close() }
})

test("a Codex writer still blocks out-of-scope edits", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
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
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
    await assert.rejects(bridge.start(f.cwd, "x", "worker",
      { ...f.scope, writable_paths: ["../secret"] }, "x"), /Invalid writable path/)
    await assert.rejects(bridge.start(f.cwd, "x", "scout", f.scope, "x"), /scouts are read-only/)
    await assert.rejects(bridge.start(f.cwd, "x", "titan", f.scope, "x"), /Unknown bridge tier/)
    writeFileSync(join(f.cwd, "untracked"), "bad")
    await assert.rejects(bridge.start(f.cwd, "x", "worker", f.scope, "x"), /clean/)
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { f.close() }
})

test("Codex correction resumes the same pinned session, with a bounded attempt count", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
    const task = await bridge.start(f.cwd, "mechanical", "mechanic", f.scope, "Edit README")
    m.done()
    await bridge.resume(f.cwd, task.session_id, "Recheck the change")
    const calls = commandCalls(m.calls)
    assert.equal(calls.length, 2)
    assert.ok(calls.every((x) => JSON.stringify(x).includes('"model":"gpt-6-luna"')))
    assert.ok(calls.every((x) => JSON.stringify(x).includes('"effort":"high"')))
    assert.match(JSON.stringify(calls[1]), /"resume":"codex-session"/)
    await assert.rejects(bridge.resume(f.cwd, task.session_id, "third attempt"), /attempt limit/)
  } finally { f.close() }
})

test("parent can extend a session's attempt limit by at most two", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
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

test("a first launch the host refuses frees the worktree for the next start", async () => {
  for (const first of ["fx", "codex"] as const) {
    const f = fixture()
    try {
      const m = fake(f.cwd)
      let busy = true
      const start = <T,>(launch: () => T): T => { if (busy) throw new HostBudgetBusyError("host budget busy"); return launch() }
      const command = { ...m.command, start: (request: Parameters<typeof m.command.start>[0]) => start(() => m.command.start(request)) }
      const fx = { preflightResume: () => {}, available: () => true, start: () => start(() => ({ log: "", pid: 0 })) } as unknown as FxAdapter
      const plan: ExecutionPlan = { ...ROOT_PLANS.worker, kind: "fx-fallback", fx: { provider: "fixture", model: "fixture", effort: "high", runtimeVersion: "0.0.21" } }
      const bridge = makeHybridBridge(piAdapter(m.api), command, () => plan, first === "fx" ? fx : undefined, undefined, { budgetWait: { windowMs: 0, retryMs: 0 } })
      for (let i = 0; i < 2; i++)
        await assert.rejects(bridge.start(f.cwd, "refused", "worker", f.scope, "Edit README"), HostBudgetBusyError)
      assert.equal(activeWorktreeOwner(stateDir(f.cwd), f.cwd), null)
      if (first === "fx") continue
      busy = false
      const started = await bridge.start(f.cwd, "admitted", "worker", f.scope, "Edit README")
      assert.equal(activeWorktreeOwner(stateDir(f.cwd), f.cwd), started.session_id)
    } finally { f.close() }
  }
})

test("a resume the host refuses costs no attempt and can be retried", async () => {
  for (const executor of ["codex", "pi"] as const) {
    const f = fixture()
    try {
      const m = fake(f.cwd)
      let busy = false
      const refuse = () => { if (busy) throw new HostBudgetBusyError("host budget busy") }
      const bridge = makeHybridBridge(
        piAdapter({ ...m.api, prompt: async input => { refuse(); return m.api.prompt(input) } }),
        { ...m.command, start: request => { refuse(); return m.command.start(request) } },
        executor === "pi" ? undefined : () => ({ kind: "leaf", target: { executor: "codex", selection: ROOT_PLANS.worker.codex } }),
        undefined, undefined, { budgetWait: { windowMs: 0, retryMs: 0 } })
      if (executor === "pi") m.noCommand()
      const task = await bridge.start(f.cwd, "fix", "worker", { ...f.scope, attempt_limit: 1 }, "Edit README")
      m.done()
      const before = await bridge.status(f.cwd, task.session_id)
      assert.equal(before.backend, executor)
      const lease = activeWorktreeOwner(stateDir(f.cwd), f.cwd)
      const extension = { extend_attempts: 2, extension_reason: "Reviewed correction" }
      busy = true
      for (let i = 0; i < 3; i++)
        await assert.rejects(bridge.resume(f.cwd, task.session_id, "fix", extension), HostBudgetBusyError)
      assert.equal(activeWorktreeOwner(stateDir(f.cwd), f.cwd), lease)
      const refused = await bridge.status(f.cwd, task.session_id)
      assert.equal(refused.state, before.state)
      assert.equal(refused.attempt_extensions, 0)
      busy = false
      await bridge.resume(f.cwd, task.session_id, "fix", extension)
      assert.equal((await bridge.status(f.cwd, task.session_id)).attempt_extensions, 2)
    } finally { f.close() }
  }
})

test("a fallback the host refuses keeps the ended run and starts at a later status", async () => {
  for (const first of ["codex", "pi"] as const) {
    const f = fixture()
    try {
      const m = fake(f.cwd)
      let busy = false
      const refuse = () => { if (busy) throw new HostBudgetBusyError("host budget busy") }
      const bridge = makeHybridBridge(
        piAdapter({ ...m.api, prompt: async input => { refuse(); return m.api.prompt(input) } }),
        { ...m.command, start: request => { refuse(); return m.command.start(request) } },
        () => first === "pi" ? ROOT_PLANS.worker : { ...ROOT_PLANS.worker, kind: "fx-fallback", fx: { provider: "fixture", model: "fixture", effort: "high", runtimeVersion: "0.0.21" } })
      const task = await bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README")
      assert.equal(task.backend, first)
      if (first === "pi") m.failPi("quota exhausted")
      else m.failCommand("quota exhausted")
      busy = true
      for (let i = 0; i < 2; i++) {
        const waiting = await bridge.status(f.cwd, task.session_id)
        assert.deepEqual([waiting.state, waiting.attention, waiting.backend], ["queued", "active", first])
        assert.match(waiting.fallback_notice ?? "", /worker_status.*host budget busy/)
        assert.equal(activeWorktreeOwner(stateDir(f.cwd), f.cwd), task.session_id)
      }
      busy = false
      const next = await bridge.status(f.cwd, task.session_id)
      assert.equal(next.backend, first === "pi" ? "codex" : "pi")
      assert.equal(activeWorktreeOwner(stateDir(f.cwd), f.cwd), task.session_id)
    } finally { f.close() }
  }
})

test("a start and a resume wait for room on a busy host within one session and one attempt", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    let refusals = 2, asked = 0
    const command = { ...m.command, start: (request: Parameters<typeof m.command.start>[0]) => {
      asked++
      if (refusals-- > 0) throw new HostBudgetBusyError("host budget busy")
      return m.command.start(request)
    } }
    const bridge = makeHybridBridge(piAdapter(m.api), command,
      () => ({ kind: "leaf", target: { executor: "codex", selection: ROOT_PLANS.worker.codex } }),
      undefined, undefined, { budgetWait: { windowMs: 5_000, retryMs: 1 } })
    const task = await bridge.start(f.cwd, "waits", "worker", f.scope, "Edit README")
    assert.equal(asked, 3)
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(activeWorktreeOwner(stateDir(f.cwd), f.cwd), task.session_id)
    m.done()
    refusals = 2
    await bridge.resume(f.cwd, task.session_id, "fix")
    assert.equal(asked, 6)
    assert.equal(commandCalls(m.calls).length, 2)
    await assert.rejects(bridge.resume(f.cwd, task.session_id, "again"), /attempt limit/)
  } finally { f.close() }
})

test("Command turn cap continuation does not consume the normal retry budget", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const command = { ...m.command, status: () =>
      ({ state: "turn_limit", result: { subtype: "max_turns" as const,
        sessionId: "codex-session", finalText: "partial" }, stderr: null }) }
    const bridge = makeHybridBridge(piAdapter(m.api), command)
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

test("worker_steer interrupts a running Codex run, proves termination, and resumes its session without an attempt", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const { command } = steerable(f, m)
    const bridge = makeHybridBridge(piAdapter(m.api), command)
    const task = await bridge.start(f.cwd, "one", "worker", { ...f.scope, attempt_limit: 1 }, "Edit README")
    const steered = await bridge.steer(f.cwd, task.session_id, "Also check the edge case")
    assert.equal(steered.status, "steered")
    assert.equal(steered.interrupted, true)
    assert.equal(steered.steers, 1)
    assert.equal(steered.steer_limit, STEER_LIMIT)
    const calls = commandCalls(m.calls)
    assert.equal(calls.length, 2)
    assert.match(JSON.stringify(calls[1]), /"resume":"codex-session"/)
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
    const bridge = makeHybridBridge(piAdapter(m.api), command)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    const file = join(f.root, ".work", "worker-bridge", task.session_id + ".json")
    const record = JSON.parse(readFileSync(file, "utf8"))
    record.pending_steer = { note: "focus", requested_at: "2026-01-01T00:00:00Z", phase: "signaling", caller_pid: process.pid, previous_output: record.execution.run.output }
    writeFileSync(file, JSON.stringify(record))
    const snapshot = await inspectStored(join(f.root, ".work", "worker-bridge"), task.session_id, { api: piAdapter(m.api), codex: command })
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
      const bridge = makeHybridBridge(piAdapter(m.api), command)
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
    const bridge = makeHybridBridge(piAdapter(m.api), command)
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
        session: () => "codex-session",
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
      await makeHybridBridge(piAdapter({}), command).steer(process.argv[1], process.argv[2], "focus");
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
    const bridge = makeHybridBridge(piAdapter(m.api), command)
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
      const c = { available: () => true, session: () => "codex-session", status: () => ({state:"running", result:null, stderr:null}), cancel: () => true, start: () => { throw Error("unexpected launch") } };
      try { await makeHybridBridge(piAdapter({}), c).steer(process.argv[1], process.argv[2], "focus") }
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
    const bridge = makeHybridBridge(piAdapter(m.api), command)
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

test("worker_steer refuses a finished Codex session and points to worker_resume", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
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
    const bridge = makeHybridBridge(piAdapter(m.api), command)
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

test("worker_steer never restarts an interrupted Codex run that has not terminated", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const { command, control } = steerable(f, m)
    control.alwaysRunning = true
    const bridge = makeHybridBridge(piAdapter(m.api), command)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    await assert.rejects(bridge.steer(f.cwd, task.session_id, "note"), /did not terminate/)
    assert.equal(commandCalls(m.calls).length, 1)
  } finally { f.close() }
})

test("worker_handoff rebinds a job only after its recorded owner process is gone", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const bridge = makeHybridBridge(piAdapter(m.api), m.command)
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

test("a gone Codex PID is terminal interrupted, releases its lease, and admits a new worker", async () => {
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
      status: (run: CommandRun) => codexResult(run),
      cancel: () => false,
      session: () => "codex-session",
    }
    const bridge = makeHybridBridge(piAdapter(fake(f.cwd).api), command)
    const first = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    const status = await bridge.status(f.cwd, first.session_id)
    assert.equal(status.state, "interrupted")
    assert.match(String(status.error), /process is gone|PID identity changed/)
    const second = await bridge.start(f.cwd, "two", "worker", f.scope, "Edit README")
    assert.notEqual(second.session_id, first.session_id)
    assert.equal(starts, 2)
  } finally { f.close() }
})

test("a live Codex PID with a different start time is interrupted and releases its lease", async () => {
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
      status: (run: CommandRun) => codexResult(run),
      cancel: () => false,
      session: () => "codex-session",
    }
    const bridge = makeHybridBridge(piAdapter(fake(f.cwd).api), command)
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

test("a live Codex PID with the recorded start time stays running and keeps the lease", async () => {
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
      status: (run: CommandRun) => codexResult(run),
      cancel: () => false,
      session: () => "codex-session",
    }
    const bridge = makeHybridBridge(piAdapter(fake(f.cwd).api), command)
    const first = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    assert.equal((await bridge.status(f.cwd, first.session_id)).state, "running")
    await assert.rejects(bridge.start(f.cwd, "two", "worker", f.scope, "Edit README"), /active worker/)
  } finally {
    child.kill("SIGKILL")
    if (child.exitCode === null) await new Promise((resolve) => child.on("exit", resolve))
    f.close()
  }
})

test("interrupted Codex launch preserves a blocked transition and lease", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const command = { ...m.command, start: () => { throw new Error("cannot spawn codex") } }
    const bridge = makeHybridBridge(piAdapter(m.api), command)
    await assert.rejects(bridge.start(f.cwd, "fix", "worker", f.scope, "Edit README"), /cannot spawn/)
    const files = readdirSync(join(f.root, ".work", "worker-bridge"))
      .filter((name) => /^usrw_.*\.json$/.test(name))
    assert.equal(files.length, 1)
    const id = files[0].replace(/\.json$/, "")
    const status = await bridge.status(f.cwd, id)
    assert.equal(status.backend, "codex-transition")
    assert.equal(status.state, "blocked_transition")
    assert.equal(piCreates(m.calls).length, 0)
    await assert.rejects(bridge.resume(f.cwd, id, "retry"), /transition interrupted/)
  } finally { f.close() }
})

test("overlapping starts lease the worktree before admitting the first Command run", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
    const first = bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    await assert.rejects(bridge.start(f.cwd, "two", "worker", f.scope, "Edit README"), /active worker/)
    const started = await first
    assert.equal(started.backend, "codex")
    assert.equal(commandCalls(m.calls).length, 1)
  } finally { f.close() }
})

test("independent linked worktrees can admit separate Command runs", async () => {
  const f = fixture()
  try {
    const secondCwd = join(f.root, ".work", "wt", "b")
    git(f.root, "worktree", "add", "-qb", "lane-b", secondCwd)
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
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
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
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
    const first = await makeHybridBridge(piAdapter(m.api), m.command)
      .start(f.cwd, "one", "worker", f.scope, "Edit README")
    const restarted = makeHybridBridge(piAdapter(m.api), m.command)
    await assert.rejects(restarted.start(f.cwd, "two", "worker", f.scope, "Edit README"), /active worker/)
    m.done()
    assert.equal((await restarted.status(f.cwd, first.session_id)).state, "succeeded")
    const next = await restarted.start(f.cwd, "two", "worker", f.scope, "Edit README")
    assert.notEqual(next.session_id, first.session_id)
  } finally { f.close() }
})

test("USR-105: worker_cancel signals a codex group whose leader exited with a success receipt", async () => {
    const f = fixture(), bin = join(f.root, ".work", "leftover-bin"), oldPath = process.env.PATH, pidFile = join(f.root, "leftover.pid"), leaderFile = join(f.root, "leader.pid")
    let leftover = 0
    try {
      mkdirSync(bin, { recursive: true })
      const receipt = ['{"type":"thread.started","thread_id":"t1"}', '{"type":"item.completed","item":{"type":"agent_message","text":"PROOF\\nACCEPTANCE: met"}}', '{"type":"turn.completed"}']
      writeFileSync(join(bin, "codex"),
        "#!/bin/sh\nprintf %s \"$$\" > " + JSON.stringify(leaderFile) + "\nsleep 30 &\nprintf %s \"$!\" > " + JSON.stringify(pidFile) + "\ncat <<'EVENTS'\n" + receipt.join("\n") + "\nEVENTS\nexit 0\n", { mode: 0o755 })
      process.env.PATH = bin + ":" + oldPath
      const m = fake(f.cwd)
      const bridge = makeHybridBridge(piAdapter(m.api), { ...noCodex, available: () => true })
      const started = await bridge.start(f.cwd, "leftover", "worker", f.scope, "Do scoped work")
      assert.equal(started.backend, "codex")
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
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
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
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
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
      const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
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
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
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
    const bridge = makeHybridBridge(piAdapter(m.api), command)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    lock = join(f.root, ".work", "worker-bridge", task.session_id + ".json.lock")
    assert.equal((await bridge.cancel(f.cwd, task.session_id)).interrupted, true)
    assert.equal(readFileSync(lock, "utf8"), held)
  } finally { await holder.stop(); f.close() }
})

test("cancel acknowledgement cannot release a lease until a terminal backend result", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
    const first = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    assert.equal((await bridge.cancel(f.cwd, first.session_id)).interrupted, true)
    await assert.rejects(bridge.start(f.cwd, "two", "worker", f.scope, "Edit README"), /active worker/)
    m.failCommand("ordinary failure")
    assert.equal((await bridge.status(f.cwd, first.session_id)).state, "cancelled")
    const second = await bridge.start(f.cwd, "two", "worker", f.scope, "Edit README")
    assert.notEqual(second.session_id, first.session_id)
  } finally { f.close() }
})

test("scout model check reports the Codex primary with no Pi fallback lane when OpenCode Go is off", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF)
    const check = await bridge.modelCheck(f.cwd, "scout")
    assert.equal(check.primary.backend, "codex")
    assert.equal(check.pi_fallback, null)
    const start = await bridge.start(f.cwd, "Contributor scout", "scout", { ...f.scope, writable_paths: [] }, "Inspect README")
    assert.equal(start.backend, "codex")
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(piCreates(m.calls).length, 0)
    const worker = await bridge.modelCheck(f.cwd, "worker")
    assert.equal(worker.primary.backend, "codex")
  } finally {
    f.close()
  }
})

test("mechanic starts on Codex while it is available", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
    const start = await bridge.start(f.cwd, "Contributor mechanic", "mechanic", f.scope, "Update README")
    assert.equal(start.backend, "codex")
  } finally {
    f.close()
  }
})

function recordingCodex(m: ReturnType<typeof fake>, failed: () => boolean = () => false) {
  return { ...noCodex, available: () => true,
    start: (request: LaunchRequest) => { m.calls.push({ codex: request }); return { pid: 123, output: "fake", errors: "fake", started_at: "now" } },
    status: () => failed() ? { state: "failed", result: { subtype: "error" as const, error: "429 quota" }, stderr: null } : { state: "running", result: null, stderr: null } }
}
const codexCalls = (calls: unknown[]) => calls.filter((value) => !!value && typeof value === "object" && "codex" in value)

test("Pi Go is first for standard tiers, then Codex, and Codex is never admitted while Go can serve", async () => {
  for (const tier of ["scout", "mechanic", "worker"] as const) {
    const f = fixture()
    try {
      const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, FX_OFF)
      const check = await bridge.modelCheck(f.cwd, tier)
      assert.equal(check.primary.backend, "pi")
      assert.match(JSON.stringify(check.primary.model), /"providerID":"opencode-go"/)
      assert.equal(check.primary.available, true)
      assert.equal(check.fallback?.backend, "codex")
      assert.equal(check.codex?.available, true)
      assert.equal(check.fx, null)
      assert.equal(check.terminal?.backend, "pi")
      assert.match(JSON.stringify(check.terminal?.model), /"providerID":"openrouter"/)
      assert.equal(check.terminal?.available, false)
      const scope = tier === "scout" ? { ...f.scope, writable_paths: [] } : f.scope
      const started = await bridge.start(f.cwd, tier, tier, scope, "Do scoped work")
      assert.equal(started.backend, "pi")
      assert.equal(piCreates(m.calls).length, 1)
      assert.equal(commandCalls(m.calls).length, 0)
      assert.equal(codexCalls(m.calls).length, 0)
    } finally { f.close() }
  }
})

test("the FX worker route is opt-in ahead of Codex, Pi Go and the terminal route and expert has no FX lane", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.withOpenRouter()
    let probes = 0
    const stub: FxAdapter = {
      capabilities: FX_CAPABILITIES,
      available: selection => {
        probes++
        return selection.provider === "opencode-go" && selection.runtimeVersion === "0.0.21"
      },
      preflightResume: () => { throw new Error("FX preflight is not expected in model checks") },
      start: () => { throw new Error("FX start is not expected in model checks") },
      status: () => ({ state: "failed", result: null, stderr: null }),
      session: () => null,
      cancel: () => false,
    }
    for (const tier of ["scout", "mechanic", "worker"] as const) {
      const offBridge = makeRuntimeBridge(piAdapter(m.api), m.command, undefined, stub, { ...ALL_HARNESSES, "fx-worker": false }, gateOpen)
      const off = await offBridge.modelCheck(f.cwd, tier)
      assert.equal(off.fx, null)
      assert.equal(off.primary.backend, "pi")
      assert.match(JSON.stringify(off.primary.model), /"providerID":"opencode-go"/)
      assert.equal(off.fallback?.backend, "codex")
      assert.equal(off.terminal?.backend, "pi")
      assert.match(JSON.stringify(off.terminal?.model), /"providerID":"openrouter"/)
      const before = probes
      const fxOff = makeRuntimeBridge(piAdapter(m.api), m.command, undefined, stub, { ...ALL_HARNESSES, fx: false, "fx-worker": true }, gateOpen)
      assert.equal((await fxOff.modelCheck(f.cwd, tier)).fx, null)
      const goOff = makeRuntimeBridge(piAdapter(m.api), m.command, undefined, stub, { ...ALL_HARNESSES, "opencode-go": false, "fx-worker": true }, gateOpen)
      const goOffCheck = await goOff.modelCheck(f.cwd, tier)
      assert.equal(goOffCheck.fx, null)
      assert.equal(goOffCheck.primary.backend, "codex")
      assert.equal(probes, before)
      const on = await makeRuntimeBridge(piAdapter(m.api), m.command, undefined, stub, { ...ALL_HARNESSES, "fx-worker": true }, gateOpen).modelCheck(f.cwd, tier)
      assert.deepEqual(on.primary, { backend: "fx", ...ROOT_PLANS[tier].fx, available: true })
      assert.deepEqual(on.fx, on.primary)
      assert.equal(on.fallback?.backend, "codex")
      assert.equal(on.pi_fallback?.backend, "pi")
      assert.match(JSON.stringify(on.pi_fallback?.model), /"providerID":"opencode-go"/)
      assert.equal(on.terminal?.backend, "pi")
      assert.match(JSON.stringify(on.terminal?.model), /"providerID":"openrouter"/)
      assert.notEqual(JSON.stringify(on.pi_fallback?.model), JSON.stringify(on.terminal?.model))
    }
    const expert = await makeRuntimeBridge(piAdapter(m.api), m.command, undefined, stub, { ...ALL_HARNESSES, "fx-worker": true }, gateOpen).modelCheck(f.cwd, "expert")
    assert.equal("fx" in expert, false)
    assert.equal(expert.codex, null)
    assert.deepEqual(expert.primary.model, { providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "max" })
    assert.equal(expert.fallback?.backend, "pi")
    assert.deepEqual(expert.fallback?.model, { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "max" })
    assert.equal(expert.terminal?.backend, "pi")
    assert.deepEqual(expert.terminal?.model, { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "max" })
  } finally { f.close() }
})

test("with Go enabled and the Codex bridge worker disabled, admission starts on Pi Go and reaches OpenRouter only after Go is unavailable", async () => {
  const switches = { ...ALL_HARNESSES, "fx-worker": false, "codex-bridge-worker": false }
  const denied = () => { throw new Error("disabled Codex was called") }
  const guarded = (m: ReturnType<typeof fake>) => ({ ...m.command, available: denied, start: denied })
  const served = fixture()
  try {
    let gateCalls = 0
    const m = fake(served.cwd)
    m.withOpenRouter()
    const bridge = makeRuntimeBridge(piAdapter(m.api), guarded(m), undefined, undefined, switches,
      { openRouter: async () => { gateCalls++; return null } })
    const check = await bridge.modelCheck(served.cwd, "worker")
    assert.equal(check.codex, null)
    assert.equal(check.primary.backend, "pi")
    assert.match(JSON.stringify(check.primary.model), /"providerID":"opencode-go"/)
    assert.equal(check.fallback?.backend, "pi")
    assert.match(JSON.stringify(check.fallback?.model), /"providerID":"openrouter"/)
    const started = await bridge.start(served.cwd, "go-first", "worker", served.scope, "Do scoped work")
    assert.equal(started.backend, "pi")
    assert.match(JSON.stringify((await bridge.status(served.cwd, started.session_id)).model), /"providerID":"opencode-go"/)
    assert.equal(gateCalls, 0)
    assert.equal(piCreates(m.calls).length, 1)
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { served.close() }

  const terminal = fixture()
  try {
    let gateCalls = 0
    const m = fake(terminal.cwd)
    m.withOpenRouter()
    m.omitGo()
    const bridge = makeRuntimeBridge(piAdapter(m.api), guarded(m), undefined, undefined, switches,
      { openRouter: async () => { gateCalls++; return null } })
    const started = await bridge.start(terminal.cwd, "terminal-after-go", "worker", terminal.scope, "Do scoped work")
    assert.equal(started.backend, "pi")
    assert.deepEqual((await bridge.status(terminal.cwd, started.session_id)).model,
      { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "high" })
    assert.match(started.fallback_reason ?? "", /terminal OpenRouter route/)
    assert.equal(gateCalls, 1)
    assert.equal(piCreates(m.calls).length, 1)
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { terminal.close() }

  const closed = fixture()
  try {
    const m = fake(closed.cwd)
    m.withOpenRouter()
    m.omitGo()
    const bridge = makeRuntimeBridge(piAdapter(m.api), guarded(m), undefined, undefined, switches, gateClosed)
    await assert.rejects(bridge.start(closed.cwd, "terminal-closed", "worker", closed.scope, "Do scoped work"),
      /terminal OpenRouter route also unavailable.*test gate closed/)
    assert.equal(piCreates(m.calls).length, 0)
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { closed.close() }
})

test("with the FX worker enabled, model check lists FX then Codex then Pi Go and admission starts on FX, continuing on Codex, Pi Go and OpenRouter in order", async () => {
  const switches = { ...ALL_HARNESSES, "fx-worker": true }
  function fxStub(up: { fx: boolean }, calls: unknown[]): FxAdapter {
    return {
      capabilities: FX_CAPABILITIES,
      available: selection => up.fx && selection.provider === "opencode-go" && selection.runtimeVersion === "0.0.21",
      preflightResume: () => { throw new Error("FX preflight is not expected") },
      start: (request): CommandRun => { calls.push({ fx: request }); return { pid: 124, output: "fake", errors: "fake", started_at: "now" } },
      status: () => ({ state: "running", result: null, stderr: null }),
      session: () => null,
      cancel: () => true,
    }
  }
  const fxCalls = (calls: unknown[]) => calls.filter((value) => !!value && typeof value === "object" && "fx" in value)

  const listed = fixture()
  try {
    const m = fake(listed.cwd)
    m.withOpenRouter()
    const check = await makeRuntimeBridge(piAdapter(m.api), m.command, undefined, fxStub({ fx: true }, m.calls), switches, gateOpen)
      .modelCheck(listed.cwd, "worker")
    assert.deepEqual(check.primary, { backend: "fx", ...ROOT_PLANS.worker.fx, available: true })
    assert.equal(check.fallback?.backend, "codex")
    assert.equal(check.fallback?.available, true)
    assert.equal(check.pi_fallback?.backend, "pi")
    assert.match(JSON.stringify(check.pi_fallback?.model), /"providerID":"opencode-go"/)
  } finally { listed.close() }

  const onFx = fixture()
  try {
    const m = fake(onFx.cwd)
    m.withOpenRouter()
    const bridge = makeRuntimeBridge(piAdapter(m.api), m.command, undefined, fxStub({ fx: true }, m.calls), switches, gateOpen)
    const started = await bridge.start(onFx.cwd, "fx-first", "worker", onFx.scope, "Do scoped work")
    assert.equal(started.backend, "fx")
    assert.equal(fxCalls(m.calls).length, 1)
    assert.equal(commandCalls(m.calls).length, 0)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { onFx.close() }

  const onCodex = fixture()
  try {
    const m = fake(onCodex.cwd)
    m.withOpenRouter()
    const bridge = makeRuntimeBridge(piAdapter(m.api), m.command, undefined, fxStub({ fx: false }, m.calls), switches, gateOpen)
    const started = await bridge.start(onCodex.cwd, "fx-down", "worker", onCodex.scope, "Do scoped work")
    assert.equal(started.backend, "codex")
    assert.match(started.fallback_reason ?? "", /Pinned FX runtime\/provider unavailable/)
    assert.equal(fxCalls(m.calls).length, 0)
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { onCodex.close() }

  const onGo = fixture()
  try {
    const m = fake(onGo.cwd)
    m.withOpenRouter()
    m.noCommand()
    let gateCalls = 0
    const bridge = makeRuntimeBridge(piAdapter(m.api), m.command, undefined, fxStub({ fx: false }, m.calls), switches,
      { openRouter: async () => { gateCalls++; return null } })
    const started = await bridge.start(onGo.cwd, "fx-codex-down", "worker", onGo.scope, "Do scoped work")
    assert.equal(started.backend, "pi")
    assert.match(JSON.stringify((await bridge.status(onGo.cwd, started.session_id)).model), /"providerID":"opencode-go"/)
    assert.equal(gateCalls, 0)
    assert.equal(fxCalls(m.calls).length, 0)
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { onGo.close() }

  const onOpenRouter = fixture()
  try {
    const m = fake(onOpenRouter.cwd)
    m.withOpenRouter()
    m.noCommand()
    m.omitGo()
    const bridge = makeRuntimeBridge(piAdapter(m.api), m.command, undefined, fxStub({ fx: false }, m.calls), switches, gateOpen)
    const started = await bridge.start(onOpenRouter.cwd, "all-down", "worker", onOpenRouter.scope, "Do scoped work")
    assert.equal(started.backend, "pi")
    assert.deepEqual((await bridge.status(onOpenRouter.cwd, started.session_id)).model,
      { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "high" })
    assert.equal(fxCalls(m.calls).length, 0)
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { onOpenRouter.close() }
})

const fxDown: FxAdapter = {
  capabilities: FX_CAPABILITIES,
  available: () => false,
  preflightResume: () => { throw new Error("FX preflight is not expected") },
  start: () => { throw new Error("FX launch is not expected") },
  status: () => ({ state: "running", result: null, stderr: null }),
  session: () => null,
  cancel: () => true,
}

test("with the FX worker enabled, a pre-edit Pi Go failure continues on OpenRouter and blocks once edits exist", async () => {
  const switches = { ...ALL_HARNESSES, "fx-worker": true }
  for (const edited of [false, true]) {
    const f = fixture()
    try {
      const m = fake(f.cwd)
      m.withOpenRouter(); m.noCommand()
      const bridge = makeRuntimeBridge(piAdapter(m.api), m.command, undefined, fxDown, switches, gateOpen)
      const started = await bridge.start(f.cwd, "go-fails", "worker", f.scope, "Do scoped work")
      assert.equal(started.backend, "pi")
      assert.match(JSON.stringify((await bridge.status(f.cwd, started.session_id)).model), /"providerID":"opencode-go"/)
      if (edited) writeFileSync(join(f.cwd, "README"), "partial")
      m.failPi("quota exhausted")
      const status = await bridge.status(f.cwd, started.session_id)
      if (edited) {
        assert.equal(status.state, "blocked_partial_work")
        assert.equal(piCreates(m.calls).length, 1)
      } else {
        assert.equal(status.backend, "pi")
        assert.deepEqual(status.model, { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "high" })
        assert.match(status.fallback_reason ?? "", /next approved Pi route/)
        assert.equal(piCreates(m.calls).length, 2)
      }
      assert.equal(commandCalls(m.calls).length, 0)
    } finally { f.close() }
  }
})

test("admission reaches Codex while the Pi providers are unavailable to the bridge", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF)
    const started = await bridge.start(f.cwd, "read", "scout", { ...f.scope, writable_paths: [] }, "Provide evidence")
    assert.equal(started.backend, "codex")
    assert.match(started.fallback_reason ?? "", /continued on Codex/)
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})

test("a pre-edit Codex failure blocks when the Pi fallback is disabled for the bridge", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, GO_OFF)
    const started = await bridge.start(f.cwd, "edit", "worker", f.scope, "Do scoped work")
    m.failCommand("quota exhausted")
    const status = await bridge.status(f.cwd, started.session_id)
    assert.equal(status.backend, "codex")
    assert.equal(status.state, "blocked_fallback")
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})

const CODEX_CYBER_REFUSAL = "This content was flagged for possible cybersecurity risk. You're approved for Daybreak Blue, but this request needs additional verification: use a compatible FIDO2 hardware security key"

test("a real Codex refusal stream fails the run and blocks before edits when no fallback route is enabled", async () => {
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
    const plan: ExecutionPlan = { ...ROOT_PLANS.worker, kind: "fx-fallback", fx: { provider: "fixture", model: "fixture", effort: "high", runtimeVersion: "0.0.21" } }
    const bridge = makeHybridBridge(piAdapter(m.api), codex, () => plan, undefined, GO_OFF)
    const started = await bridge.start(f.cwd, "repair", "worker", f.scope, "Do scoped work")
    assert.equal(started.backend, "codex")
    let status = await bridge.status(f.cwd, started.session_id)
    for (let i = 0; i < 300 && status.backend === "codex" && status.state === "running"; i++) {
      await new Promise((resolve) => setTimeout(resolve, 20))
      status = await bridge.status(f.cwd, started.session_id)
    }
    assert.equal(status.backend, "codex")
    assert.equal(status.state, "blocked_fallback")
    assert.match(status.fallback_notice ?? "", /Fallback blocked/)
    assert.equal(commandCalls(m.calls).length, 0)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { process.env.PATH = oldPath; f.close() }
})

test("a silent Codex exit before edits continues on the terminal route with its recorded status", async () => {
  const f = fixture(), bin = join(f.root, ".work", "codex-bin"), oldPath = process.env.PATH
  try {
    mkdirSync(bin, { recursive: true })
    const events = [
      { type: "thread.started", thread_id: "thread-silent" },
      { type: "item.completed", item: { type: "agent_message", text: "partial reasoning" } },
    ]
    writeFileSync(join(bin, "codex"), "#!/bin/sh\nprintf '%s\\n' " + events.map((event) => shellQuote(JSON.stringify(event))).join(" ") + "\nexit 0\n", { mode: 0o755 })
    process.env.PATH = bin + ":" + oldPath
    const m = fake(f.cwd); m.withOpenRouter()
    const codex = { ...noCodex, available: () => true }
    const bridge = makeHybridBridge(piAdapter(m.api), codex, undefined, undefined, GO_OFF, gateOpen)
    const started = await bridge.start(f.cwd, "silent-exit", "worker", f.scope, "Do scoped work")
    assert.equal(started.backend, "codex")
    let status = await bridge.status(f.cwd, started.session_id)
    for (let i = 0; i < 300 && status.backend === "codex" && status.state === "running"; i++) {
      await new Promise((resolve) => setTimeout(resolve, 20))
      status = await bridge.status(f.cwd, started.session_id)
    }
    assert.equal(status.backend, "pi")
    assert.equal(typeof status.model === "object" ? status.model.providerID : null, "openrouter")
    assert.match(status.fallback_detail ?? "", /Codex exited with status 0 without a terminal event/)
    assert.equal(piCreates(m.calls).length, 1)
  } finally { process.env.PATH = oldPath; f.close() }
})

test("a Codex that something killed is interrupted and no other route starts", async () => {
  const f = fixture(), bin = join(f.root, ".work", "codex-bin"), oldPath = process.env.PATH
  try {
    mkdirSync(bin, { recursive: true })
    writeFileSync(join(bin, "codex"), '#!/bin/sh\nprintf \'{"type":"thread.started","thread_id":"thread-killed"}\\n\'\nkill -KILL $$\n', { mode: 0o755 })
    process.env.PATH = bin + ":" + oldPath
    const m = fake(f.cwd); m.withOpenRouter()
    const codex = { ...noCodex, available: () => true }
    const bridge = makeHybridBridge(piAdapter(m.api), codex, undefined, undefined, GO_OFF, gateOpen)
    const started = await bridge.start(f.cwd, "killed", "worker", f.scope, "Do scoped work")
    let status = await bridge.status(f.cwd, started.session_id)
    for (let i = 0; i < 300 && status.state === "running"; i++) {
      await new Promise((resolve) => setTimeout(resolve, 20))
      status = await bridge.status(f.cwd, started.session_id)
    }
    assert.equal(status.backend, "codex")
    assert.equal(status.state, "interrupted")
    assert.equal((await bridge.status(f.cwd, started.session_id)).backend, "codex")
    assert.equal(piCreates(m.calls).length, 0)
  } finally { process.env.PATH = oldPath; f.close() }
})

test("a silent Codex exit after edits blocks partial work without fallback", async () => {
  const f = fixture(), bin = join(f.root, ".work", "codex-bin"), oldPath = process.env.PATH
  try {
    mkdirSync(bin, { recursive: true })
    writeFileSync(join(bin, "codex"), '#!/bin/sh\nprintf \'{"type":"thread.started","thread_id":"thread-silent"}\\n\'\nprintf partial\\n > README\nexit 0\n', { mode: 0o755 })
    process.env.PATH = bin + ":" + oldPath
    const m = fake(f.cwd); m.withOpenRouter()
    const codex = { ...noCodex, available: () => true }
    const bridge = makeHybridBridge(piAdapter(m.api), codex, undefined, undefined, undefined, gateOpen)
    const started = await bridge.start(f.cwd, "silent-exit-edited", "worker", f.scope, "Do scoped work")
    let status = await bridge.status(f.cwd, started.session_id)
    for (let i = 0; i < 300 && status.state === "running"; i++) {
      await new Promise((resolve) => setTimeout(resolve, 20))
      status = await bridge.status(f.cwd, started.session_id)
    }
    assert.equal(status.backend, "codex")
    assert.equal(status.state, "blocked_partial_work")
    assert.match(String(status.error), /Codex exited with status 0 without a terminal event/)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { process.env.PATH = oldPath; f.close() }
})

test("a Codex provider failure on the final route blocks before edits and preserves partial work after edits", async () => {
  for (const error of ["429 quota", CODEX_CYBER_REFUSAL]) {
    for (const edited of [false, true]) {
      const f = fixture()
      try {
        const m = fake(f.cwd)
        m.noCommand(); m.omitGo()
        const codex = { ...noCodex, available: () => true,
          start: () => ({ pid: 123, output: "fake", errors: "fake", started_at: "now" }),
          status: () => ({ state: "failed", result: { subtype: "error" as const, error }, stderr: null }) }
        const bridge = makeHybridBridge(piAdapter(m.api), codex)
        const started = await bridge.start(f.cwd, "repair", "worker", f.scope, "Do scoped work")
        assert.equal(started.backend, "codex")
        if (edited) writeFileSync(join(f.cwd, "README"), "partial")
        const status = await bridge.status(f.cwd, started.session_id)
        assert.equal(status.backend, "codex")
        assert.equal(status.state, edited ? "blocked_partial_work" : "blocked_fallback")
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
    const bridge = makeHybridBridge(piAdapter(m.api), codex)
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
    const bridge = makeHybridBridge(piAdapter(m.api), codex)
    const started = await bridge.start(f.cwd, "edit", "worker", f.scope, "Do scoped work")
    await bridge.status(f.cwd, started.session_id)
    await bridge.resume(f.cwd, started.session_id, "Correct the same file")
    assert.equal(starts.length, 2)
    assert.equal(starts[1].resume, "codex-thread")
    assert.deepEqual(starts[1].selection, { model: "gpt-6.1-terra", effort: "high" })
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
    const bridge = makeHybridBridge(piAdapter(m.api), codex)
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
      const bridge = makeHybridBridge(piAdapter(m.api), codex)
      const started = await bridge.start(f.cwd, "edit", "worker", f.scope, "Do scoped work")
      assert.match(started.watch, /^subagent-bridge watch ".+" usrw_/)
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
      const bridge = makeHybridBridge(piAdapter(m.api), codex)
      const started = await bridge.start(f.cwd, "edit", "worker", f.scope, "Do scoped work")
      const status = await bridge.status(f.cwd, started.session_id)
      assert.equal(status.stopped_on, stopped)
      assert.equal(status.stop_condition_valid, valid)
      if (!valid) assert.equal(status.reason, "stopped without a listed stop condition")
      assert.equal(status.state, "incomplete")
    } finally { f.close() }
  }
})

test("a worker that ends with an invalid stop is continued once with the fixed note", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), launches: LaunchRequest[] = []
    const codex = { ...noCodex, available: () => true,
      start: (request: LaunchRequest) => { launches.push(request); return { pid: 123, output: "fake", errors: "fake", started_at: "now" } },
      status: () => ({ state: "succeeded", result: { subtype: "success" as const, sessionId: "codex-turn",
        finalText: launches.length === 1 ? "STOPPED_ON: insufficient time\nACCEPTANCE: not met" : "proof\nACCEPTANCE: met" }, stderr: null }) }
    const bridge = makeHybridBridge(piAdapter(m.api), codex)
    const task = await bridge.start(f.cwd, "fix", "worker", { ...f.scope, attempt_limit: 1 }, "Edit README")
    assert.equal(launches.length, 1)
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(launches.length, 2)
    assert.equal(status.state, "succeeded")
    assert.equal(status.acceptance_claim, "met")
    assert.equal(status.last_assistant_text, "proof\nACCEPTANCE: met")
    assert.equal(status.continuations, 1)
    assert.equal(launches[1].resume, "codex-turn")
    assert.match(launches[1].prompt, /No listed stop condition applies; continue until the acceptance proof holds or a listed stop condition is established/)
    const saved = JSON.parse(readFileSync(join(f.root, ".work", "worker-bridge", task.session_id + ".json"), "utf8")) as { attempts: number; continuations?: number }
    assert.equal(saved.attempts, 1)
    assert.equal(saved.continuations, 1)
    assert.equal((await bridge.status(f.cwd, task.session_id)).continuations, 1)
    assert.equal(launches.length, 2)
  } finally { f.close() }
})

test("invalid-stop continuations stop at the continuation limit", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), launches: LaunchRequest[] = []
    const codex = { ...noCodex, available: () => true,
      start: (request: LaunchRequest) => { launches.push(request); return { pid: 123, output: "fake", errors: "fake", started_at: "now" } },
      status: () => ({ state: "succeeded", result: { subtype: "success" as const, sessionId: "codex-turn",
        finalText: "STOPPED_ON: insufficient time\nACCEPTANCE: not met" }, stderr: null }) }
    const bridge = makeHybridBridge(piAdapter(m.api), codex)
    const task = await bridge.start(f.cwd, "fix", "worker", { ...f.scope, attempt_limit: 1 }, "Edit README")
    assert.equal((await bridge.status(f.cwd, task.session_id)).continuations, 1)
    assert.equal((await bridge.status(f.cwd, task.session_id)).continuations, 2)
    const exhausted = await bridge.status(f.cwd, task.session_id)
    assert.equal(exhausted.continuations, 2)
    assert.equal(exhausted.state, "incomplete")
    assert.equal(exhausted.reason, "stopped without a listed stop condition")
    assert.equal(launches.length, 3)
  } finally { f.close() }
})

test("a Pi worker that ends with an invalid stop is continued in the same session", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.withOpenRouter(); m.noCommand()
    m.setPiText("STOPPED_ON: insufficient time\nACCEPTANCE: not met")
    const bridge = makeHybridBridge(piAdapter(m.api), m.command, undefined, undefined, undefined, gateOpen)
    const task = await bridge.start(f.cwd, "terminal", "worker", { ...f.scope, attempt_limit: 1 }, "Do scoped work")
    assert.equal(task.backend, "pi")
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.continuations, 1)
    assert.equal(status.state, "incomplete")
    const prompts = m.calls.filter((call): call is { sessionID: string; cwd: string; text: string } =>
      !!call && typeof call === "object" && "text" in call)
    assert.equal(prompts.length, 2)
    assert.equal(prompts[1].sessionID, "ses_fixture")
    assert.match(prompts[1].text, /No listed stop condition applies; continue until the acceptance proof holds or a listed stop condition is established/)
  } finally { f.close() }
})

test("a valid listed stop, met acceptance, or edited worktree is not auto-continued", async () => {
  for (const [finalText, edited, expectedState] of [
    ["STOPPED_ON: Unexpected dependencies or contract changes\nACCEPTANCE: not met", false, "incomplete"],
    ["proof\nACCEPTANCE: met", false, "succeeded"],
    ["STOPPED_ON: insufficient time\nACCEPTANCE: not met", true, "incomplete"],
  ] as const) {
    const f = fixture()
    try {
      const m = fake(f.cwd), launches: LaunchRequest[] = []
      const codex = { ...noCodex, available: () => true,
        start: (request: LaunchRequest) => { launches.push(request); return { pid: 123, output: "fake", errors: "fake", started_at: "now" } },
        status: () => ({ state: "succeeded", result: { subtype: "success" as const, sessionId: "codex-turn", finalText }, stderr: null }) }
      const bridge = makeHybridBridge(piAdapter(m.api), codex)
      const task = await bridge.start(f.cwd, "fix", "worker", { ...f.scope, attempt_limit: 1 }, "Edit README")
      if (edited) writeFileSync(join(f.cwd, "README"), "partial\n")
      const status = await bridge.status(f.cwd, task.session_id)
      assert.equal(status.state, expectedState, finalText)
      assert.equal(status.continuations, 0, finalText)
      assert.equal(launches.length, 1, finalText)
    } finally { f.close() }
  }
})

test("a run without a final ACCEPTANCE line reports incomplete_reason and resumes as a free continuation", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), starts: LaunchRequest[] = []
    const codex = { ...noCodex, available: () => true,
      start: (request: LaunchRequest) => { starts.push(request); return { pid: 123, output: "fake", errors: "fake", started_at: "now" } },
      status: () => ({ state: "succeeded", result: { subtype: "success" as const, sessionId: "codex-thread", finalText: "Now running the test suite (this takes a while)." }, stderr: null }) }
    const bridge = makeHybridBridge(piAdapter(m.api), codex)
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
    assert.equal(starts.length, 3)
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
        ({ state: "succeeded", result: { subtype: "success" as const, sessionId: "codex-session", finalText }, stderr: null }) }
      const bridge = makeHybridBridge(piAdapter(m.api), command)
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
      ? { state: "turn_limit", result: { subtype: "max_turns" as const, sessionId: "codex-session", finalText: "partial" }, stderr: null }
      : { state: "succeeded", result: { subtype: "success" as const, sessionId: "codex-session", finalText: "Now running the test suite (this takes a while)." }, stderr: null } }
    const bridge = makeHybridBridge(piAdapter(m.api), command)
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
      ({ state: "succeeded", result: { subtype: "success" as const, sessionId: "codex-session", finalText: "Now running the test suite (this takes a while)." }, stderr: null }) }
    const bridge = makeHybridBridge(piAdapter(m.api), command)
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
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const bridge = makeHybridBridge(piAdapter(m.api), m.command)
    await bridge.start(f.cwd, "edit", "worker", f.scope, "Edit README")
    assert.match(commandCalls(m.calls)[0].prompt, /Co-Authored-By: openai\/gpt-6\.1-terra/)
  } finally { f.close() }
})

test("model-check accepts the primary checkout and subdirectories inside a repository", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    mkdirSync(join(f.cwd, "subdir"))
    const bridge = makeHybridBridge(piAdapter(m.api), m.command)
    for (const directory of [f.root, join(f.cwd, "subdir")]) {
      const check = await bridge.modelCheck(directory, "worker")
      assert.equal(check.codex?.available, true, directory)
      assert.equal("opencode_go" in check, false, directory)
    }
  } finally { f.close() }
})

test("read-only commands resolve from any worktree, mutating commands keep the stricter check", async () => {
  const f = fixture(), other = fixture()
  try {
    const m = fake(f.cwd), { command } = steerable(f, m)
    const bridge = makeHybridBridge(piAdapter(m.api), command)
    const task = await bridge.start(f.cwd, "one", "worker", f.scope, "Edit README")
    assert.equal((await bridge.status(f.root, task.session_id)).state, "running")
    assert.equal((await bridge.steer(f.root, task.session_id, "from primary")).status, "steered")
    const otherLane = join(f.root, ".work", "wt", "b")
    git(f.root, "worktree", "add", "-qb", "lane-b", otherLane)
    assert.equal((await bridge.status(otherLane, task.session_id)).state, "running")
    await assert.rejects(bridge.steer(otherLane, task.session_id, "nope"), /not the session's worktree/)
    await assert.rejects(bridge.resume(otherLane, task.session_id, "nope"), /not the session's worktree/)
    await assert.rejects(bridge.resume(f.root, task.session_id, "finish"), /not known complete/)
    await assert.rejects(bridge.status(other.root, task.session_id), /no session record|different repository/)
  } finally { f.close(); other.close() }
})

test("status from the primary checkout still reports final state after the lane worktree is removed", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const bridge = makeHybridBridge(piAdapter(m.api), m.command)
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
    const bridge = makeHybridBridge(piAdapter(m.api), m.command)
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
    const bridge = makeHybridBridge(piAdapter(m.api), m.command)
    await assert.rejects(bridge.start(f.cwd, "edit", "worker", { ...f.scope, network: true }, "Edit"), /Unknown scope field: network/)
  } finally { f.close() }
})

test("USR-77: a finished session's lease is released when a new worker starts without a status refresh", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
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
        const bridge = makeHybridBridge(piAdapter(m.api), runner, 
          () => ({ kind: "leaf", target: { executor: "codex", selection: { model: "fixture", effort: "high" } } }))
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
        const bridge = makeHybridBridge(piAdapter(m.api), runner, 
          () => ({ kind: "leaf", target: { executor: "codex", selection: { model: "fixture", effort: "high" } } }))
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
    const m = fake(f.cwd), bridge = makeHybridBridge(piAdapter(m.api), m.command)
    const task = await bridge.start(f.cwd, "lane", "worker", f.scope, "work")
    git(f.cwd, "commit", "--allow-empty", "-qm", "advance")
    m.failCommand("quota exhausted")
    const status = await bridge.status(f.cwd, task.session_id)
    assert.equal(status.state, "blocked_partial_work")
    assert.equal(status.head_on_lane, true)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})


test("a disabled Codex is neither probed nor launched and admission fails without another route", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    const denied = () => { throw new Error("Disabled Codex was called") }
    const bridge = makeRuntimeBridge(piAdapter(m.api), { ...m.command, available: denied, start: denied },
      undefined, undefined, { ...GO_OFF, codex: false }, gateClosed)
    const check = await bridge.modelCheck(f.cwd, "worker")
    assert.equal(check.primary.available, false)
    await assert.rejects(bridge.start(f.cwd, "enabled route", "worker", f.scope, "Provide proof"), /terminal OpenRouter route also unavailable/)
    assert.equal(commandCalls(m.calls).length, 0)
    assert.equal(piCreates(m.calls).length, 0)
  } finally { f.close() }
})

for (const disabled of ["pi", "opencode-go"] as const) {
  test(`disabled ${disabled} never opens the Pi adapter; Codex remains available`, async () => {
    const f = fixture()
    try {
      const m = fake(f.cwd)
      const denied = () => { throw new Error("Disabled adapter was called") }
      const switches = { ...ALL_HARNESSES, "fx-worker": false, [disabled]: false }
      const bridge = makeRuntimeBridge(denied, m.command, undefined, undefined, switches)
      const check = await bridge.modelCheck(f.cwd, "worker")
      assert.equal(check.pi_fallback, null)
      assert.equal(check.primary.backend, "codex")
      assert.equal((await bridge.start(f.cwd, "enabled route", "worker", f.scope, "Provide proof")).backend, "codex")
      assert.equal(commandCalls(m.calls).length, 1)
    } finally { f.close() }
  })
}

test("disabling an admitted executor refuses resume and steer before effects but preserves observation and cancellation", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), switches = { ...ALL_HARNESSES }
    let cancels = 0
    const command = { ...m.command, cancel: () => { cancels++; return true } }
    const bridge = makeRuntimeBridge(piAdapter(m.api), command, undefined, undefined, switches)
    const started = await bridge.start(f.cwd, "old session", "worker", f.scope, "Provide proof")
    switches.codex = false
    const file = join(stateDir(f.cwd), started.session_id + ".json")
    const before = readFileSync(file, "utf8")
    await assert.rejects(bridge.steer(f.cwd, started.session_id, "Continue"), /disabled in harnesses.json/)
    m.done()
    await assert.rejects(bridge.resume(f.cwd, started.session_id, "Continue"), /disabled in harnesses.json/)
    assert.equal(cancels, 0)
    assert.equal(commandCalls(m.calls).length, 1)
    assert.equal(readFileSync(file, "utf8"), before)
    assert.equal((await bridge.status(f.cwd, started.session_id)).backend, "codex")
    assert.equal((await bridge.cancel(f.cwd, started.session_id)).interrupted, true)
    assert.equal(cancels, 1)
  } finally { f.close() }
})

test("all disabled routes fail before a provider probe or session lease is created", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), denied = () => { throw new Error("Disabled adapter was called") }
    const bridge = makeRuntimeBridge(denied, { ...m.command, available: denied, start: denied },
      undefined, undefined, NO_HARNESSES)
    assert.equal((await bridge.modelCheck(f.cwd, "worker")).primary.available, false)
    await assert.rejects(bridge.start(f.cwd, "disabled", "worker", f.scope, "Provide proof"), /No enabled routes/)
    assert.equal(existsSync(readStateDir(f.cwd)), false)
  } finally { f.close() }
})

test("global bridge disable blocks every launch and probe with native harnesses still enabled", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), denied = () => { throw new Error("Disabled adapter was called") }
    const switches = { ...ALL_HARNESSES, "subagent-bridge": false }
    const bridge = makeRuntimeBridge(denied, { ...m.command, available: denied, start: denied },
      undefined, undefined, switches)
    await assert.rejects(bridge.modelCheck(f.cwd, "worker"), /subagent-bridge is disabled/)
    await assert.rejects(bridge.start(f.cwd, "disabled", "worker", f.scope, "Provide proof"), /subagent-bridge is disabled/)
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
    const bridge = makeRuntimeBridge(piAdapter(m.api), command, undefined, undefined, switches)
    const started = await bridge.start(f.cwd, "old session", "worker", f.scope, "Provide proof")
    switches["subagent-bridge"] = false
    m.failCommand("provider quota exceeded")
    const file = join(stateDir(f.cwd), started.session_id + ".json")
    const before = readFileSync(file, "utf8")
    await assert.rejects(bridge.status(f.cwd, started.session_id), /subagent-bridge is disabled/)
    await assert.rejects(bridge.resume(f.cwd, started.session_id, "Continue"), /subagent-bridge is disabled/)
    await assert.rejects(bridge.steer(f.cwd, started.session_id, "Continue"), /subagent-bridge is disabled/)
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
    const bridge = makeRuntimeBridge(piAdapter(m.api), command, undefined, undefined, ALL_HARNESSES)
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

test("disabled Codex is neither probed nor used and admission fails", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd), denied = () => { throw new Error("Disabled Codex was called") }
    const switches = { ...GO_OFF, codex: false }
    const bridge = makeRuntimeBridge(piAdapter(m.api), { ...m.command, available: denied, start: denied },
      undefined, undefined, switches, gateClosed)
    assert.equal((await bridge.modelCheck(f.cwd, "worker")).codex, null)
    await assert.rejects(bridge.start(f.cwd, "enabled Pi", "worker", f.scope, "Provide proof"), /terminal OpenRouter route also unavailable/)
    assert.equal(piCreates(m.calls).length, 0)
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { f.close() }
})

test("Codex worker disabled skips its probe and launch and uses the existing terminal route", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.withOpenRouter()
    const command = { ...m.command, available: () => { throw new Error("disabled Codex probe") }, start: () => { throw new Error("disabled Codex launch") } }
    const bridge = makeRuntimeBridge(piAdapter(m.api), command, undefined, undefined,
      { ...ALL_HARNESSES, "codex-bridge-worker": false, "opencode-go": false }, gateOpen)
    const check = await bridge.modelCheck(f.cwd, "worker")
    assert.equal(check.codex, null)
    assert.equal((await bridge.start(f.cwd, "worker-off", "worker", f.scope, "Work")).backend, "pi")
    assert.equal(commandCalls(m.calls).length, 0)
  } finally { f.close() }
})

test("Go quota failure advances to Token Pass only before edits", async () => {
  for (const edited of [false, true]) {
    const f = fixture()
    try {
      const m = fake(f.cwd)
      m.withTokenPass()
      const switches = { ...ALL_HARNESSES, "fx-worker": false, "codex-bridge-worker": false, "vercel-token-pass": true, openrouter: false }
      const bridge = makeRuntimeBridge(piAdapter(m.api, switches), m.command, undefined, undefined, switches)
      const task = await bridge.start(f.cwd, "quota fixture", "worker", f.scope, "Provide proof")
      assert.equal(piCreates(m.calls).length, 1)
      if (edited) writeFileSync(join(f.cwd, "README"), "partial\n")
      m.failPi("429 quota exhausted")
      const status = await bridge.status(f.cwd, task.session_id)
      assert.equal(typeof status.model === "object" ? status.model.providerID : null, edited ? "opencode-go" : "vercel-ai-gateway")
      assert.equal(piCreates(m.calls).length, edited ? 1 : 2)
      if (edited) assert.equal(status.state, "blocked_partial_work")
    } finally { f.close() }
  }
})

test("Token Pass admits fresh expert work with both other providers disabled", async () => {
  const f = fixture()
  try {
    const m = fake(f.cwd)
    m.withTokenPass()
    const switches = { ...ALL_HARNESSES, "vercel-token-pass": true, "opencode-go": false, openrouter: false }
    const bridge = makeRuntimeBridge(piAdapter(m.api, switches), m.command, undefined, undefined, switches)
    const task = await bridge.start(f.cwd, "expert", "expert", f.scope, "Provide proof")
    const status = await bridge.status(f.cwd, task.session_id)
    assert.deepEqual(status.model, { providerID: "vercel-ai-gateway", id: "deepseek/deepseek-v4.1-flash-1214", variant: "max" })
  } finally { f.close() }
})
