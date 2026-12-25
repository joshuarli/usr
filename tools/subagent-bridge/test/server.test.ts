import test, { after } from "node:test"
import assert from "node:assert/strict"
import { spawn, spawnSync } from "node:child_process"
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, rmSync, unlinkSync, writeFileSync } from "node:fs"
import { homedir, tmpdir } from "node:os"
import { join } from "node:path"
import { fileURLToPath } from "node:url"
import { BRIDGE_TIERS } from "../src/tier-policy.ts"
import { SCOPE_SCHEMA } from "../src/scope.ts"
import { HARNESS_SWITCHES } from "../src/harnesses.ts"
import { FX_TIER_MODELS, FX_WORKER_TARGETS } from "../src/policy.ts"
import { productionFxOptions } from "../src/server.ts"
import { bridgeFixture } from "./bridge-fixture.ts"

const runtime = bridgeFixture()
after(() => runtime.close())
const server = runtime.server

test("disabled registrations expose no worker tools and never load providers or owners", () => {
  const disabled = bridgeFixture({ ...HARNESS_SWITCHES, "subagent-bridge": false })
  try {
    rmSync(join(disabled.source, "hybrid.ts"))
    rmSync(join(disabled.source, "owner.ts"))
    const requests = [
      { jsonrpc: "2.0", id: 1, method: "initialize" },
      { jsonrpc: "2.0", id: 2, method: "tools/list" },
      { jsonrpc: "2.0", id: 3, method: "tools/call", params: { name: "worker_start", arguments: {} } },
    ]
    const child = spawnSync(process.execPath, [disabled.cli, "mcp", "--repo", "/missing"], {
      encoding: "utf8", timeout: 2000, input: requests.map(request => JSON.stringify(request)).join("\n") + "\n",
    })
    assert.equal(child.status, 0, child.stderr)
    assert.equal(child.stderr, "")
    const replies = child.stdout.trim().split("\n").map(line => JSON.parse(line))
    assert.deepEqual(replies.find(reply => reply.id === 2).result.tools, [])
    const blocked = replies.find(reply => reply.id === 3).result
    assert.equal(blocked.isError, true)
    assert.match(blocked.content[0].text, /subagent-bridge is disabled.*native subagents/)
  } finally { disabled.close() }
})

test("native-session MCP registrations stay inert without loading providers or owners", () => {
  const fixture = bridgeFixture()
  try {
    rmSync(join(fixture.source, "hybrid.ts"))
    rmSync(join(fixture.source, "owner.ts"))
    const requests = [
      { jsonrpc: "2.0", id: 1, method: "initialize" },
      { jsonrpc: "2.0", id: 2, method: "tools/list" },
      { jsonrpc: "2.0", id: 3, method: "tools/call", params: { name: "worker_start", arguments: {} } },
      { jsonrpc: "2.0", id: 4, method: "tools/call", params: { name: "worker_status", arguments: {} } },
    ]
    const child = spawnSync(process.execPath, [fixture.cli, "mcp", "--repo", "/missing"], {
      env: { ...process.env, USR_DELEGATION: "native" }, encoding: "utf8", timeout: 2000,
      input: requests.map(request => JSON.stringify(request)).join("\n") + "\n",
    })
    assert.equal(child.status, 0, child.stderr)
    assert.equal(child.stderr, "")
    const replies = child.stdout.trim().split("\n").map(line => JSON.parse(line))
    assert.deepEqual(replies.find(reply => reply.id === 2).result.tools, [])
    for (const id of [3, 4]) {
      const blocked = replies.find(reply => reply.id === id).result
      assert.equal(blocked.isError, true)
      assert.match(blocked.content[0].text, /USR_DELEGATION=native/)
    }
  } finally { fixture.close() }
})

test("a cached MCP bridge immediately stops advertising and dispatching when switched off", async () => {
  const fixture = bridgeFixture()
  const entry = join(fixture.source, "live-test.ts")
  writeFileSync(entry, `import { serve } from "./server.ts"\nlet calls = 0\nserve(async () => ({ modelCheck: async () => ({ calls: ++calls }) }))\n`)
  const child = spawn(process.execPath, [entry], { stdio: ["pipe", "pipe", "pipe"] })
  const closed = new Promise<void>(resolve => child.once("close", () => resolve()))
  let output = "", errors = ""
  child.stdout.setEncoding("utf8")
  child.stdout.on("data", chunk => { output += chunk })
  child.stderr.on("data", chunk => { errors += chunk })
  const request = async (id: number, method: string, params?: object) => {
    child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n")
    for (let i = 0; i < 200; i++) {
      const reply = output.split("\n").filter(Boolean).map(line => JSON.parse(line)).find(item => item.id === id)
      if (reply) return reply
      await new Promise(resolve => setTimeout(resolve, 10))
    }
    throw new Error("no MCP reply: " + output + errors)
  }
  const params = { name: "worker_model_check", arguments: { cwd: "/fixture", tier: "worker" } }
  try {
    assert.equal(JSON.parse((await request(1, "tools/call", params)).result.content[0].text).calls, 1)
    writeFileSync(fixture.config, JSON.stringify({ ...HARNESS_SWITCHES, "subagent-bridge": false }))
    assert.deepEqual((await request(2, "tools/list")).result.tools, [])
    const blocked = (await request(3, "tools/call", params)).result
    assert.equal(blocked.isError, true)
    assert.match(blocked.content[0].text, /subagent-bridge is disabled/)
    writeFileSync(fixture.config, JSON.stringify({ ...HARNESS_SWITCHES, "subagent-bridge": true }))
    assert.equal(JSON.parse((await request(4, "tools/call", params)).result.content[0].text).calls, 2)
  } finally {
    child.stdin.end()
    child.kill()
    await closed
    fixture.close()
  }
})

test("stdio MCP handshake, tool discovery and malformed tool rejection need no OpenCode installation", async () => {
  const child = spawn(process.execPath, ["--experimental-strip-types", server], { stdio: ["pipe", "pipe", "pipe"] })
  const requests = [
    { jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "test", version: "1" } } },
    { jsonrpc: "2.0", method: "notifications/initialized" },
    { jsonrpc: "2.0", id: 2, method: "tools/list" },
    { jsonrpc: "2.0", id: 3, method: "tools/call", params: { name: "arbitrary_shell", arguments: {} } },
  ]
  let output = ""
  child.stdout.on("data", (chunk: Buffer) => { output += chunk.toString() })
  const closed = new Promise<number | null>((resolve, reject) => {
    child.on("error", reject)
    child.on("close", resolve)
  })
  child.stdin.end(requests.map((request) => JSON.stringify(request)).join("\n") + "\n")
  let timer: NodeJS.Timeout | undefined
  const timedOut = new Promise<null>(resolve => { timer = setTimeout(() => { child.kill(); resolve(null) }, 10000) })
  const code = await Promise.race([closed, timedOut])
  if (timer !== undefined) clearTimeout(timer)
  assert.equal(code, 0)
  const replies = output.trim().split("\n").map((line: string) => JSON.parse(line))
  assert.equal(replies.length, 3)
  assert.equal(replies.find((r) => r.id === 1)?.result?.protocolVersion, "2025-06-18")
  assert.deepEqual(replies.find((r) => r.id === 2)?.result?.tools?.map((t: { name: string }) => t.name), [
    "worker_model_check", "worker_start", "worker_status", "worker_resume", "worker_steer",
    "worker_reply", "worker_handoff", "worker_cancel",
  ])
  const steer = replies.find((r) => r.id === 2)?.result?.tools
    ?.find((t: { name: string }) => t.name === "worker_steer")
  assert.equal(steer?.inputSchema?.type, "object")
  assert.deepEqual(steer?.inputSchema?.required, ["session_id", "note"])
  assert.equal(replies.find((r) => r.id === 3)?.error?.code, -32602)
})

test("an MCP server reloads source changes and refuses changed tool schemas", async () => {
  const root = mkdtempSync(join(tmpdir(), "usr-mcp-stale-"))
  const source = join(root, "tools/subagent-bridge/src")
  mkdirSync(source, { recursive: true })
  writeFileSync(join(root, "harnesses.json"), JSON.stringify({ ...HARNESS_SWITCHES, "subagent-bridge": true }))
  for (const file of readdirSync(fileURLToPath(new URL("../src", import.meta.url)))) {
    if (file.endsWith(".ts")) copyFileSync(fileURLToPath(new URL("../src/" + file, import.meta.url)), join(source, file))
  }
  const child = spawn(process.execPath, ["--experimental-strip-types", join(source, "server.ts")], {
    cwd: root, stdio: ["pipe", "pipe", "pipe"], env: { ...process.env, PATH: "", USR_OPENCODE_WORKER_TEST: "" },
  })
  let output = ""
  child.stdout.setEncoding("utf8")
  child.stdout.on("data", (chunk: string) => { output += chunk })
  const writeRequest = (request: object) => child.stdin.write(JSON.stringify(request) + "\n")
  const waitFor = async (id: number) => {
    for (let i = 0; i < 500; i++) {
      const reply = output.trim().split("\n").map(line => { try { return JSON.parse(line) } catch { return null } })
        .find(parsed => parsed?.id === id)
      if (reply) return reply
      await new Promise(resolve => setTimeout(resolve, 20))
    }
    throw new Error("no reply for request " + id + "; got:\n" + output)
  }
  try {
    writeRequest({ jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "test", version: "1" } } })
    writeRequest({ jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "worker_model_check", arguments: { cwd: "/no-worktree", tier: "worker" } } })
    const first = await waitFor(2)
    assert.equal(first.result?.isError, true)
    assert.doesNotMatch(first.result?.content?.[0]?.text ?? "", /restart/)
    const bridge = join(source, "hybrid.ts")
    writeFileSync(bridge, readFileSync(bridge, "utf8").replace('async modelCheck(cwd: unknown, tierInput: unknown) {', 'async modelCheck(cwd: unknown, tierInput: unknown) { if (cwd === "/fresh") return { fresh: true }'))
    writeRequest({ jsonrpc: "2.0", id: 3, method: "tools/call", params: { name: "worker_model_check", arguments: { cwd: "/fresh", tier: "worker" } } })
    const second = await waitFor(3)
    assert.notEqual(second.result?.isError, true, second.result?.content?.[0]?.text)
    assert.doesNotMatch(second.result?.content?.[0]?.text ?? "", /restart/)
    assert.deepEqual(JSON.parse(second.result?.content?.[0]?.text), { fresh: true })
    assert.doesNotMatch(second.result?.content?.[0]?.text ?? "", /SyntaxError/)
    const brief = "private brief ".repeat(300)
    writeRequest({ jsonrpc: "2.0", id: 6, method: "tools/call", params: { name: "worker_start", arguments: {
      cwd: "/no-worktree", title: "refused", tier: "worker", scope: { base_revision: "0".repeat(40), writable_paths: ["README"], acceptance_proof: "true exits 0", attempt_limit: 1, stop_on: "ambiguity" }, brief } } })
    const failed = await waitFor(6)
    const failure: string = failed.result?.content?.[0]?.text ?? ""
    assert.equal(failed.result?.isError, true)
    assert.match(failure, /no-worktree|worktree/)
    assert.doesNotMatch(failure, /private brief|Command failed|bridge-dispatch/)
    assert.ok(failure.length < 500, failure)
    const harnesses = join(source, "policy-data.generated.ts")
    writeFileSync(harnesses, readFileSync(harnesses, "utf8").replace('  "vercel-token-pass"\n] as const', '  "vercel-token-pass",\n  "added-later"\n] as const'))
    writeFileSync(join(root, "harnesses.json"), JSON.stringify({ ...HARNESS_SWITCHES, "subagent-bridge": true, "added-later": true }))
    writeRequest({ jsonrpc: "2.0", id: 5, method: "tools/call", params: { name: "worker_model_check", arguments: { cwd: "/fresh", tier: "worker" } } })
    const switched = await waitFor(5)
    assert.notEqual(switched.result?.isError, true, switched.result?.content?.[0]?.text)
    assert.deepEqual(JSON.parse(switched.result?.content?.[0]?.text), { fresh: true })
    const commands = join(source, "commands.ts")
    writeFileSync(commands, readFileSync(commands, "utf8").replace('textField("TITLE", "title", 100', 'textField("TITLE", "title", 99'))
    writeRequest({ jsonrpc: "2.0", id: 4, method: "tools/call", params: { name: "worker_model_check", arguments: { cwd: "/no-worktree", tier: "worker" } } })
    const third = await waitFor(4)
    assert.equal(third.result?.isError, true)
    assert.match(third.result?.content?.[0]?.text ?? "", /source changed under this running MCP server.*worker_start/)
  } finally {
    child.stdin.end()
    await new Promise<void>(resolve => { child.on("close", () => resolve()); child.kill() })
    rmSync(root, { recursive: true, force: true })
  }
})

test("MCP discovery shares policy schemas and rejects malformed scopes before loading providers", () => {
  const root = mkdtempSync(join(tmpdir(), "usr-mcp-policy-"))
  try {
    const source = join(root, "tools/subagent-bridge/src")
    mkdirSync(source, { recursive: true })
  writeFileSync(join(root, "harnesses.json"), JSON.stringify({ ...HARNESS_SWITCHES, "subagent-bridge": true }))
    for (const file of ["server.ts", "commands.ts", "policy.ts", "tier-policy.ts", "scope.ts", "source-manifest.ts", "harnesses.ts", "policy-data.generated.ts", "usage-record.ts"]) {
      copyFileSync(fileURLToPath(new URL("../src/" + file, import.meta.url)), join(source, file))
    }
    const scope = { base_revision: "a".repeat(40), writable_paths: ["src/"],
      acceptance_proof: "Run a focused check", attempt_limit: 1, stop_on: "Scope expansion", extra: true }
    const requests = [
      { jsonrpc: "2.0", id: 1, method: "tools/list" },
      { jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "worker_start",
        arguments: { cwd: "/no-worktree", title: "test", tier: "worker", scope, brief: "Work" } } },
      { jsonrpc: "2.0", id: 3, method: "tools/call", params: { name: "worker_model_check",
        arguments: { cwd: "/no-worktree", tier: "god" } } },
      { jsonrpc: "2.0", id: 4, method: "tools/call", params: { name: "worker_model_check",
        arguments: { cwd: "/no-worktree", tier: "worker", extra: true } } },
    ]
    const child = spawnSync(process.execPath, ["--experimental-strip-types", join(source, "server.ts")], {
      cwd: root, env: { ...process.env, PATH: "", USR_OPENCODE_WORKER_TEST: "" },
      input: requests.map(request => JSON.stringify(request)).join("\n") + "\n",
      encoding: "utf8", timeout: 10000,
    })
    assert.equal(child.status, 0, child.stderr)
    const replies = child.stdout.trim().split("\n").map(line => JSON.parse(line))
    const start = replies.find(reply => reply.id === 1)?.result?.tools.find((tool: { name: string }) => tool.name === "worker_start")
    assert.deepEqual(start.inputSchema.properties.tier.enum, BRIDGE_TIERS)
    assert.deepEqual(start.inputSchema.properties.scope, SCOPE_SCHEMA)
    for (const [id, message] of [[2, /Unknown scope field: extra/], [3, /Unknown bridge tier/], [4, /Unknown tool argument: extra/]] as const) {
      const result = replies.find(reply => reply.id === id)?.result
      assert.equal(result?.isError, true)
      assert.match(result.content[0].text, message)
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

test("server FX wiring fails closed when the synced binary is missing or digest-mismatched", async () => {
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
    const child = spawn(process.execPath, ["--experimental-strip-types", fixture.server], { cwd: fixture.root, env, stdio: ["pipe", "pipe", "pipe"] })
    let output = "", errors = ""
    child.stdout.setEncoding("utf8")
    child.stdout.on("data", chunk => { output += chunk })
    child.stderr.setEncoding("utf8")
    child.stderr.on("data", chunk => { errors += chunk })
    const call = async (id: number, method: string, params?: object) => {
      child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n")
      for (let i = 0; i < 500; i++) {
        const reply = output.split("\n").filter(Boolean).map(line => { try { return JSON.parse(line) } catch { return null } }).find(item => item?.id === id)
        if (reply) return reply
        await new Promise(resolve => setTimeout(resolve, 20))
      }
      throw new Error("no MCP reply: " + output + errors)
    }
    try {
      const cwd = fileURLToPath(new URL("../../..", import.meta.url))
      await call(1, "initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "test", version: "1" } })
      const mismatched = JSON.parse((await call(2, "tools/call", { name: "worker_model_check", arguments: { cwd, tier: "worker" } })).result.content[0].text)
      assert.equal(mismatched.fx.backend, "fx")
      assert.equal(mismatched.fx.provider, "opencode-go")
      assert.equal(mismatched.fx.model, "deepseek-v4.1-flash")
      assert.equal(mismatched.fx.runtimeVersion, "0.0.21")
      assert.equal(mismatched.fx.available, false)
      unlinkSync(binary)
      const missing = JSON.parse((await call(3, "tools/call", { name: "worker_model_check", arguments: { cwd, tier: "worker" } })).result.content[0].text)
      assert.equal(missing.fx.available, false)
    } finally {
      child.stdin.end()
      await new Promise<void>(resolve => { child.on("close", () => resolve()); child.kill() })
    }
  } finally {
    fixture.close()
    rmSync(home, { recursive: true, force: true })
  }
})
