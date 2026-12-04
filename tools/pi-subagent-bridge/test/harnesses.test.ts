import test from "node:test"
import assert from "node:assert/strict"
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { HARNESS_SWITCHES, assertBridgeEnabled, bridgeEnabled, assertHarnessEnabled, parseHarnessSwitches, piProviderEnabled } from "../src/harnesses.ts"
import { snapshotSource, sourceChanged } from "../src/source-manifest.ts"

test("invalid switches fail closed instead of treating typos or strings as enabled", () => {
  for (const value of [null, [], true, { ...HARNESS_SWITCHES, cmd: true },
    { ...HARNESS_SWITCHES, "command-code": "false" }, { pi: true }])
    assert.throws(() => parseHarnessSwitches(value), /harnesses.json/)
  assert.throws(() => assertHarnessEnabled("command-code"), /Command Code is disabled in harnesses.json/)
  assert.doesNotThrow(() => assertHarnessEnabled("command-code", { ...HARNESS_SWITCHES, "command-code": true }))
})

test("Pi providers require the harness and their own switch, independently of native OpenCode", () => {
  assert.equal(piProviderEnabled("opencode-go", { ...HARNESS_SWITCHES, opencode: false }), true)
  assert.equal(piProviderEnabled("opencode-go", { ...HARNESS_SWITCHES, pi: false }), false)
  assert.equal(piProviderEnabled("opencode-go", { ...HARNESS_SWITCHES, "opencode-go": false }), false)
  assert.equal(piProviderEnabled("devin", { ...HARNESS_SWITCHES, devin: false }), false)
  assert.equal(piProviderEnabled("unknown", HARNESS_SWITCHES), false)
})

test("the bridge switch is independent of native harnesses and Pi providers", () => {
  const off = { ...HARNESS_SWITCHES, "pi-subagent-bridge": false }
  assert.equal(bridgeEnabled(off), false)
  assert.throws(() => assertBridgeEnabled(off), /use the current harness's native subagents/)
  assert.equal(piProviderEnabled("opencode-go", off), true)
  assert.doesNotThrow(() => assertHarnessEnabled("pi", off))
  assert.doesNotThrow(() => assertHarnessEnabled("codex", off))
  assert.doesNotThrow(() => assertBridgeEnabled({ ...off, "pi-subagent-bridge": true }))
})

test("Devin parents cannot enter the bridge in either mode or global switch state", () => {
  const keys = ["AI_AGENT", "DEVIN_SESSION_ID", "USR_DEVIN_NATIVE"] as const
  const previous = keys.map(key => [key, process.env[key]] as const)
  const parents: { marker: Record<string, string>; banned: boolean }[] = [
    { marker: { AI_AGENT: "devin_0.0.428_agent" }, banned: true },
    { marker: { DEVIN_SESSION_ID: "native-devin-session" }, banned: true },
    { marker: { AI_AGENT: "codex_1.0_agent", USR_DEVIN_NATIVE: "1" }, banned: true },
    { marker: {}, banned: false },
    { marker: { AI_AGENT: "codex_1.0_agent" }, banned: false },
  ]
  try {
    for (const { marker, banned } of parents) {
      for (const key of keys) delete process.env[key]
      Object.assign(process.env, marker)
      for (const bridge of [false, true]) for (const free of [false, true]) {
        const switches = { ...HARNESS_SWITCHES, "pi-subagent-bridge": bridge, "devin-free": free }
        assert.equal(bridgeEnabled(switches), bridge, "policy projections must remain independent of the parent environment")
        if (banned) assert.throws(() => assertBridgeEnabled(switches), /Devin sessions cannot use pi-subagent-bridge/)
        else if (bridge) assert.doesNotThrow(() => assertBridgeEnabled(switches))
        else assert.throws(() => assertBridgeEnabled(switches), /is disabled in harnesses.json/)
      }
    }
  } finally {
    for (const [key, value] of previous) {
      if (value === undefined) delete process.env[key]
      else process.env[key] = value
    }
  }
})

test("sticky native parent markers cannot enter the bridge, including scoped workers", () => {
  const previous = process.env.USR_NATIVE_PARENT
  const scoped = process.env.USR_SCOPED_WORKER
  try {
    for (const parent of ["opencode", "devin", "command-code", "antigravity", "copilot", "unknown-parent"])
      for (const worker of [undefined, "1"]) {
        process.env.USR_NATIVE_PARENT = parent
        if (worker === undefined) delete process.env.USR_SCOPED_WORKER
        else process.env.USR_SCOPED_WORKER = worker
        for (const bridge of [false, true]) {
          const switches = { ...HARNESS_SWITCHES, "pi-subagent-bridge": bridge }
          assert.equal(bridgeEnabled(switches), bridge, "projections ignore the parent marker")
          assert.throws(() => assertBridgeEnabled(switches), /sessions cannot use pi-subagent-bridge/, parent)
        }
      }
  } finally {
    if (previous === undefined) delete process.env.USR_NATIVE_PARENT
    else process.env.USR_NATIVE_PARENT = previous
    if (scoped === undefined) delete process.env.USR_SCOPED_WORKER
    else process.env.USR_SCOPED_WORKER = scoped
  }
})

test("explicit native delegation blocks bridge execution without changing policy projections", () => {
  const previous = process.env.USR_DELEGATION
  try {
    process.env.USR_DELEGATION = "native"
    const switches = { ...HARNESS_SWITCHES, "pi-subagent-bridge": true }
    assert.equal(bridgeEnabled(switches), true)
    assert.throws(() => assertBridgeEnabled(switches), /USR_DELEGATION=native/)
    assert.equal(piProviderEnabled("opencode-go", switches), true)
  } finally {
    if (previous === undefined) delete process.env.USR_DELEGATION
    else process.env.USR_DELEGATION = previous
  }
})

test("long-running server source snapshots detect a root switch change", () => {
  const root = mkdtempSync(join(tmpdir(), "usr-harness-source-"))
  const src = join(root, "tools/pi-subagent-bridge/src")
  try {
    mkdirSync(src, { recursive: true })
    const config = join(root, "harnesses.json")
    writeFileSync(config, JSON.stringify(HARNESS_SWITCHES))
    const before = snapshotSource(src)
    assert.equal(sourceChanged(before, src), null)
    writeFileSync(config, JSON.stringify({ ...HARNESS_SWITCHES, "command-code": true }))
    assert.equal(sourceChanged(before, src), "../../../harnesses.json")
  } finally { rmSync(root, { recursive: true, force: true }) }
})
