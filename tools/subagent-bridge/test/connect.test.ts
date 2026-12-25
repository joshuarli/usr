import test from "node:test"
import assert from "node:assert/strict"
import { spawnSync } from "node:child_process"
import { copyFileSync, mkdirSync, mkdtempSync, realpathSync, rmSync, unlinkSync, writeFileSync } from "node:fs"
import { homedir, tmpdir } from "node:os"
import { join } from "node:path"
import { fileURLToPath } from "node:url"
import { BRIDGE_TIERS } from "../src/tier-policy.ts"
import { SCOPE_SCHEMA } from "../src/scope.ts"
import { HARNESS_SWITCHES } from "../src/harnesses.ts"
import { FX_TIER_MODELS, FX_WORKER_TARGETS } from "../src/policy.ts"
import { productionFxOptions } from "../src/connect.ts"
import { bridgeFixture } from "./bridge-fixture.ts"

test("tool discovery shares policy schemas and malformed calls are refused before providers load", () => {
  const root = mkdtempSync(join(tmpdir(), "usr-mcp-policy-"))
  try {
    const source = join(root, "tools/subagent-bridge/src")
    mkdirSync(source, { recursive: true })
    writeFileSync(join(root, "harnesses.json"), JSON.stringify({ ...HARNESS_SWITCHES, "subagent-bridge": true }))
    for (const file of ["cli.ts", "connect.ts", "commands.ts", "policy.ts", "tier-policy.ts", "scope.ts", "harnesses.ts", "policy-data.generated.ts", "usage-record.ts"]) {
      copyFileSync(fileURLToPath(new URL("../src/" + file, import.meta.url)), join(source, file))
    }
    const run = (operation: string, input?: string) => spawnSync(process.execPath, ["--experimental-strip-types", join(source, "cli.ts"), operation], {
      cwd: root, env: { ...process.env, PATH: "" }, input, encoding: "utf8", timeout: 10000,
    })
    const discovery = run("--bridge-schemas")
    assert.equal(discovery.status, 0, discovery.stderr)
    const tools: { name: string; description: string; inputSchema: { properties: Record<string, { enum?: unknown }>; required: unknown } }[] = JSON.parse(discovery.stdout)
    assert.deepEqual(tools.map(tool => tool.name), ["worker_model_check", "worker_start", "worker_status", "worker_resume", "worker_steer",
      "worker_reply", "worker_handoff", "worker_cancel"])
    assert.ok(tools.every(tool => tool.description.length > 0))
    const named = (name: string) => tools.find(tool => tool.name === name)!.inputSchema
    assert.deepEqual(named("worker_steer").required, ["session_id", "note"])
    assert.deepEqual(named("worker_start").properties.tier.enum, BRIDGE_TIERS)
    assert.deepEqual(named("worker_start").properties.scope, SCOPE_SCHEMA)
    const scope = { base_revision: "a".repeat(40), writable_paths: ["src/"],
      acceptance_proof: "Run a focused check", attempt_limit: 1, stop_on: "Scope expansion", extra: true }
    for (const [name, args, message] of [
      ["worker_start", { cwd: "/no-worktree", title: "test", tier: "worker", scope, brief: "Work" }, /Unknown scope field: extra/],
      ["worker_model_check", { cwd: "/no-worktree", tier: "god" }, /Unknown bridge tier/],
      ["worker_model_check", { cwd: "/no-worktree", tier: "worker", extra: true }, /Unknown tool argument: extra/],
    ] as const) {
      const result = run("--bridge-dispatch", JSON.stringify({ name, arguments: args }))
      assert.equal(result.status, 1)
      assert.match(result.stderr, message)
      assert.equal(result.stdout, "")
    }
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test("production FX adapter options bind the synced binary, target digest, shell and tier pin", () => {
  for (const [platform, target] of Object.entries(FX_WORKER_TARGETS)) {
    const options = productionFxOptions({ PATH: "/usr/bin:/bin" }, platform)
    assert.ok(options, platform)
    assert.equal(options.transport, "acp")
    assert.equal(options.binary, join(homedir(), ".local/bin/fx"))
    assert.equal(options.binarySha256, target.binarySha256)
    assert.equal(options.home, realpathSync(homedir()))
    assert.equal(options.provider, FX_TIER_MODELS.worker.provider)
    assert.equal(options.shell, target.shell)
    assert.equal(options.pathEnv, "/usr/bin:/bin")
    const connection = options.connection as {
      base_url: string
      model_metadata: Record<string, { context_window: number; reasoning_efforts: Record<string, unknown> }>
    }
    assert.equal(connection.base_url, "https://opencode.ai/inference/go/openai/v1")
    const metadata = connection.model_metadata["deepseek-v4.1-flash"]!
    assert.equal(metadata.context_window, 1000000)
    assert.deepEqual(Object.keys(metadata.reasoning_efforts), ["low", "high", "max"])
  }
  assert.equal(productionFxOptions({ PATH: "/usr/bin:/bin" }, "win32-x64"), null)
  assert.equal(productionFxOptions({ PATH: "" }, "darwin-arm64"), null)
})

test("production FX wiring fails closed when the synced binary is missing or digest-mismatched", () => {
  const fixture = bridgeFixture({ ...HARNESS_SWITCHES, "subagent-bridge": true, fx: true, "fx-worker": true })
  const home = mkdtempSync(join(tmpdir(), "usr-server-fx-home-"))
  try {
    const bin = join(home, ".local/bin")
    mkdirSync(bin, { recursive: true })
    const binary = join(bin, "fx")
    writeFileSync(binary, "#!/bin/sh\nprintf '0.0.21\\n'\n", { mode: 0o755 })
    const env: NodeJS.ProcessEnv = { ...process.env, HOME: home, PATH: `${bin}:/usr/bin:/bin`, USR_OPENCODE_WORKER_TEST: "" }
    delete env.USR_NATIVE_PARENT
    delete env.OPENCODE_SESSION_ID
    delete env.USR_DELEGATION
    const cwd = fileURLToPath(new URL("../../..", import.meta.url))
    const check = () => {
      const input = JSON.stringify({ name: "worker_model_check", arguments: { cwd, tier: "worker" } })
      const result = spawnSync(process.execPath, ["--experimental-strip-types", fixture.cli, "--bridge-dispatch"], { cwd: fixture.root, env, input, encoding: "utf8", timeout: 20000 })
      assert.equal(result.status, 0, result.stderr)
      return JSON.parse(result.stdout)
    }
    const mismatched = check()
    assert.equal(mismatched.fx.backend, "fx")
    assert.equal(mismatched.fx.provider, "opencode-go")
    assert.equal(mismatched.fx.model, "deepseek-v4.1-flash")
    assert.equal(mismatched.fx.runtimeVersion, "0.0.21")
    assert.equal(mismatched.fx.available, false)
    unlinkSync(binary)
    assert.equal(check().fx.available, false)
  } finally {
    fixture.close()
    rmSync(home, { recursive: true, force: true })
  }
})
