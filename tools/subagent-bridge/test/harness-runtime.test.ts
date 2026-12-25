import test from "node:test"
import assert from "node:assert/strict"
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs"
import { spawnSync } from "node:child_process"
import { join } from "node:path"
import { homedir, tmpdir } from "node:os"
import { SHELL_GUARD_STUB } from "./bridge-fixture.ts"
import { codexAvailable, startCodex } from "../src/codex.ts"
import { makeFxAdapter } from "../src/fx.ts"
import { optionalPiPort, diagnoseGoModel, piInstalled } from "../src/optional-pi.ts"
import { piPort } from "../src/pi-port.ts"
import { makeWorkerBridge, type PiPort } from "../src/bridge.ts"
import type { LaunchRequest } from "../src/launch.ts"
import { ALL_HARNESSES, NO_HARNESSES } from "./harness-fixtures.ts"
import type { HarnessSwitches } from "../src/harnesses.ts"

const model = { providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "high" }
const request: LaunchRequest = { directory: "/absent", logDirectory: "/absent", prompt: "fixture",
  selection: { model: "fixture", effort: "high" }, access: { kind: "write" } }

test("disabled direct process launchers fail before opening output or probing executables", () => {
  assert.equal(codexAvailable(NO_HARNESSES), false)
  assert.throws(() => startCodex(request, NO_HARNESSES), /Codex is disabled in harnesses.json/)
  const root = mkdtempSync(join(tmpdir(), "disabled-fx-"))
  try {
    const fx = makeFxAdapter({ home: root, binary: "/absent/fx", binarySha256: "0".repeat(64),
      provider: "fixture", shell: "/bin/sh", transport: "cli" }, NO_HARNESSES)
    const selection = { model: "fixture", effort: "high", provider: "fixture", runtimeVersion: "0.0.21" } as const
    assert.equal(fx.available(selection), false)
    assert.throws(() => fx.start({ ...request, selection }), /FX is disabled in harnesses.json/)
    assert.throws(() => fx.preflightResume({ ...request, selection, resume: "invalid" }), /FX is disabled in harnesses.json/)
    assert.deepEqual(readdirSync(root), [])
  } finally { rmSync(root, { recursive: true, force: true }) }
})

test("the FX adapter stays off without the FX runtime switches", () => {
  const root = mkdtempSync(join(tmpdir(), "disabled-fx-worker-"))
  try {
    for (const [switches, message] of [
      [{ ...ALL_HARNESSES, "opencode-go": false }, /OpenCode Go is disabled in harnesses.json/],
      [{ ...ALL_HARNESSES, fx: false, "fx-worker": true }, /FX is disabled in harnesses.json/],
    ] as const) {
      const fx = makeFxAdapter({ home: root, binary: "/absent/fx", binarySha256: "0".repeat(64),
        provider: "fixture", shell: "/bin/sh", transport: "cli" }, switches)
      const selection = { model: "fixture", effort: "high", provider: "fixture", runtimeVersion: "0.0.21" } as const
      assert.equal(fx.available(selection), false)
      assert.throws(() => fx.start({ ...request, selection }), message)
      assert.throws(() => fx.preflightResume({ ...request, selection, resume: "invalid" }), message)
      assert.deepEqual(readdirSync(root), [])
    }
  } finally { rmSync(root, { recursive: true, force: true }) }
})

test("disabled Pi and providers do not load the SDK, resolve extensions, or inspect credentials", async () => {
  assert.equal(piInstalled(NO_HARNESSES), false)
  assert.match(await diagnoseGoModel(model, NO_HARNESSES) ?? "", /disabled in harnesses.json/)
  for (const port of [optionalPiPort(NO_HARNESSES), piPort({ switches: NO_HARNESSES })]) {
    assert.deepEqual(await port.models({ cwd: "/absent" }), [])
    await assert.rejects(port.create({ cwd: "/absent", label: "fixture", readOnly: false, model }), /disabled in harnesses.json/)
  }
})

test("direct scoped Pi admission and correction reject disabled providers before touching the port", async () => {
  const denied = async () => { throw new Error("Disabled Pi port was called") }
  const port: PiPort = { models: denied, create: denied, prompt: denied, steer: denied,
    get: denied, active: denied, inbox: denied, messages: denied, interrupt: denied }
  const bridge = makeWorkerBridge(port, model, NO_HARNESSES)
  assert.deepEqual(await bridge.modelCheck("/absent"), { model, available: false })
  await assert.rejects(bridge.start("/absent", "fixture", "fixture"), /disabled in harnesses.json/)
  await assert.rejects(bridge.preflightResume("/absent", "ses_fixture", "fixture"), /disabled in harnesses.json/)
  await assert.rejects(bridge.steer("/absent", "ses_fixture", "fixture"), /disabled in harnesses.json/)
})

test("global bridge switch blocks direct adapters while native harnesses and providers remain enabled", async () => {
  const switches = { ...ALL_HARNESSES, "subagent-bridge": false }
  assert.equal(codexAvailable(switches), false)
  assert.throws(() => startCodex(request, switches), /subagent-bridge is disabled/)
  const denied = async () => { throw new Error("Disabled Pi port was called") }
  const port: PiPort = { models: denied, create: denied, prompt: denied, steer: denied,
    get: denied, active: denied, inbox: denied, messages: denied, interrupt: denied }
  const bridge = makeWorkerBridge(port, model, switches)
  assert.deepEqual(await bridge.modelCheck("/absent"), { model, available: false })
  await assert.rejects(bridge.start("/absent", "fixture", "fixture"), /subagent-bridge is disabled/)
  await assert.rejects(bridge.preflightResume("/absent", "ses_fixture", "fixture"), /subagent-bridge is disabled/)
  for (const adapter of [optionalPiPort(switches), piPort({ switches })])
    await assert.rejects(adapter.create({ cwd: "/absent", label: "fixture", readOnly: false, model }), /subagent-bridge is disabled/)
  const root = mkdtempSync(join(tmpdir(), "disabled-bridge-fx-"))
  try {
    const fx = makeFxAdapter({ home: root, binary: "/absent/fx", binarySha256: "0".repeat(64),
      provider: "fixture", shell: "/bin/sh", transport: "cli" }, switches)
    const selection = { model: "fixture", effort: "high", provider: "fixture", runtimeVersion: "0.0.21" } as const
    assert.equal(fx.available(selection), false)
    assert.throws(() => fx.start({ ...request, selection }), /subagent-bridge is disabled/)
    assert.throws(() => fx.preflightResume({ ...request, selection, resume: "invalid" }), /subagent-bridge is disabled/)
    assert.deepEqual(readdirSync(root), [])
  } finally { rmSync(root, { recursive: true, force: true }) }
})


function xshTarget(): string {
  if (process.platform === "darwin" && process.arch === "arm64") return "aarch64-apple-darwin"
  if (process.platform === "linux" && process.arch === "x64") return "x86_64-unknown-linux-musl"
  if (process.platform === "linux" && process.arch === "arm64") return "aarch64-unknown-linux-musl"
  throw new Error("unsupported test host")
}
const xshCache = process.env.SYNC_XSH_CACHE ?? join(process.env.XDG_CACHE_HOME ?? join(homedir(), ".cache"), "usr-xsh")
function disabledFxCheckout(switches: HarnessSwitches = NO_HARNESSES) {
  const root = mkdtempSync(join(tmpdir(), "disabled-fx-runtime-"))
  const close = () => rmSync(root, { recursive: true, force: true })
  try {
    const source = join(root, "tools/subagent-bridge/src")
    cpSync(new URL("../src", import.meta.url), source, { recursive: true })
    mkdirSync(join(root, "bootstrap"), { recursive: true })
    for (const path of ["bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"]) {
      cpSync(new URL("../../../" + path, import.meta.url), join(root, path), { recursive: true })
    }
    mkdirSync(join(root, "tools/policy"), { recursive: true })
    for (const path of ["tools/policy/policy_data.xsh", "tools/policy/capabilities.xsh"]) {
      cpSync(new URL("../../../" + path, import.meta.url), join(root, path), { recursive: true })
    }
    writeFileSync(join(root, "tools/policy/shell_guard.xsh"), SHELL_GUARD_STUB)
    writeFileSync(join(root, "harnesses.json"), JSON.stringify(switches))
    return {
      root, source, close,
      supervisor(file: string, args: string[]) {
        return spawnSync("sh", [join(root, "bootstrap/xsh-run"), xshTarget(), join(root, "bootstrap/xsh-runtime.lock"), join(source, file), ...args], {
          encoding: "utf8", timeout: 10000,
          env: { ...process.env, XSH_MODULE_PATH: join(root, "tools/policy"), SYNC_XSH_CACHE: xshCache },
        })
      },
    }
  } catch (error) {
    close()
    throw error
  }
}

for (const { label, switches, message } of [
  { label: "FX", switches: NO_HARNESSES, message: /FX is disabled in harnesses.json/ },
  { label: "OpenCode Go", switches: { ...ALL_HARNESSES, "opencode-go": false }, message: /OpenCode Go is disabled in harnesses.json/ },
  { label: "bridge", switches: { ...ALL_HARNESSES, "subagent-bridge": false }, message: /subagent-bridge is disabled/ },
]) {
  for (const file of ["process_supervisor.xsh", "fx_acp_supervisor.xsh"]) {
    test(`disabled ${label} ${file} records terminal rejection without reading secrets or spawning`, () => {
      const f = disabledFxCheckout(switches)
      try {
        const marker = join(f.root, "spawned"), output = join(f.root, "result.json"), errors = join(f.root, "stderr")
        const job = join(f.root, "job.json")
        writeFileSync(job, JSON.stringify({ nonce: "disabled-fixture", executable: process.execPath,
          args: ["-e", `require('node:fs').writeFileSync(${JSON.stringify(marker)}, 'spawned')`],
          cwd: f.root, env: {}, env_files: { FIXTURE_SECRET: "/absent/secret" }, wallMs: 1000,
          output, errors, prompt: "fixture", acp_log: join(f.root, "acp.log"), events: join(f.root, "events"),
          selection: { provider: "fixture", model: "fixture", effort: "high" }, ungated_tools: [],
        }))
        const result = f.supervisor(file, [job])
        assert.equal(result.status, 1, result.stderr)
        const receipt = JSON.parse(readFileSync(output, "utf8"))
        assert.equal(receipt.reason, "spawn")
        assert.equal(receipt.child_pid, null)
        assert.match(receipt.stderr, message)
        if (file === "fx_acp_supervisor.xsh") assert.equal(receipt.termination, "verified")
        assert.equal(existsSync(marker), false)
        assert.equal(existsSync(errors), false)
      } finally { f.close() }
    })
  }

  test(`disabled ${label} orphan launch exits before starting a detached process`, () => {
    const f = disabledFxCheckout(switches)
    try {
      const marker = join(f.root, "spawned")
      const result = f.supervisor("fx_acp_supervisor.xsh", ["--orphan", process.execPath,
        "-e", `require('node:fs').writeFileSync(${JSON.stringify(marker)}, 'spawned')`])
      assert.equal(result.status, 1)
      assert.match(result.stderr, message)
      assert.equal(existsSync(marker), false)
    } finally { f.close() }
  })

  test(`disabled ${label} child control rejects spawn, resume and steer before reading or changing its ledger`, () => {
    const f = disabledFxCheckout(switches)
    try {
      const home = join(f.root, "home"), config = join(home, "children.json"), job = join(f.root, "job.json")
      mkdirSync(home)
      writeFileSync(config, JSON.stringify({ schema: 1, adapter: { home, binary: "/absent/fx", binarySha256: "0".repeat(64),
        provider: "fixture", shell: "/bin/sh", transport: "cli" }, selections: {},
        limits: { maxChildren: 1, maxConcurrent: 1 }, cwd: f.root, logDirectory: home }))
      writeFileSync(job, JSON.stringify({ deadlineAt: Date.now() + 1000 }))
      const ledger = join(home, "children-ledger.json")
      writeFileSync(ledger, "deliberately unreadable ledger")
      const calls = [
        { name: "spawn", arguments: { tier: "worker", task: "fixture", intent_id: "fixture" } },
        { name: "resume", arguments: { child_id: "old", feedback: "fixture" } },
        { name: "steer", arguments: { child_id: "old", note: "fixture" } },
        { name: "status", arguments: { child_id: "old" } },
        { name: "cancel", arguments: { child_id: "old" } },
      ]
      const input = calls.map((params, id) => JSON.stringify({ jsonrpc: "2.0", id, method: "tools/call", params })).join("\n") + "\n"
      const result = spawnSync(process.execPath, [join(f.source, "fx-children-mcp.ts"), config, job], { input, encoding: "utf8", timeout: 5000 })
      assert.equal(result.status, 0, result.stderr)
      const replies = result.stdout.trim().split("\n").map(line => JSON.parse(line))
      assert.equal(replies.length, calls.length)
      for (const reply of replies) {
        assert.equal(reply.result.isError, true)
        if (reply.id < 3) assert.match(reply.result.content[0].text, message)
        else assert.doesNotMatch(reply.result.content[0].text, /disabled/)
      }
      assert.equal(readFileSync(ledger, "utf8"), "deliberately unreadable ledger")
    } finally { f.close() }
  })
}

test("Codex worker off rejects new and resumed launch before touching outputs", () => {
  const switches = { ...ALL_HARNESSES, "codex-bridge-worker": false }
  assert.equal(codexAvailable(switches), false)
  assert.throws(() => startCodex(request, switches), /Codex bridge worker is disabled/)
  assert.throws(() => startCodex({ ...request, resume: "fixture" }, switches), /Codex bridge worker is disabled/)
})
