import test, { after } from "node:test"
import assert from "node:assert/strict"
import { spawnSync } from "node:child_process"
import { copyFileSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { fileURLToPath } from "node:url"
import { HARNESS_SWITCHES } from "../src/harnesses.ts"
import { bridgeFixture } from "./bridge-fixture.ts"

const runtime = bridgeFixture()
after(() => runtime.close())

test("Devin cannot use bridge CLI or MCP entrypoints, including global-switch recovery exceptions", () => {
  for (const enabled of [false, true]) {
    const fixture = bridgeFixture({ ...HARNESS_SWITCHES, "subagent-bridge": enabled })
    try {
      const env = { ...process.env, AI_AGENT: "codex_1.0_agent", USR_DEVIN_NATIVE: "1" }
      for (const args of [[], ["--help"], ["policy"], ["--bridge-schemas"], ["inspect"],
        ["watch"], ["cancel"], ["worker_cancel"], ["mcp"], ["start"], ["--bridge-dispatch", "not json"]]) {
        const result = spawnSync(process.execPath, [fixture.cli, ...args], { env, encoding: "utf8", timeout: 2000 })
        assert.equal(result.status, 1, args.join(" "))
        assert.match(result.stderr, /Devin sessions cannot use subagent-bridge/, args.join(" "))
        assert.equal(result.stdout, "")
      }
      const server = spawnSync(process.execPath, [fixture.server], { env, encoding: "utf8", timeout: 2000 })
      assert.equal(server.status, 1, server.stderr)
      assert.match(server.stderr, /Devin sessions cannot use subagent-bridge/)
      assert.doesNotMatch(server.stderr, /\n\s+at /)
      assert.equal(server.stdout, "")
    } finally { fixture.close() }
  }
})

test("sticky native parents reject bridge entrypoints even in scoped worker processes", () => {
  for (const enabled of [false, true]) {
    const fixture = bridgeFixture({ ...HARNESS_SWITCHES, "subagent-bridge": enabled })
    try {
      for (const parent of ["opencode", "devin", "antigravity", "copilot", "unknown-parent"]) {
        const env = { ...process.env, USR_NATIVE_PARENT: parent, USR_SCOPED_WORKER: "1" }
        for (const args of [["--help"], ["inspect"], ["cancel"], ["mcp"], ["--bridge-schemas"], ["--bridge-dispatch", "not json"]]) {
          const result = spawnSync(process.execPath, [fixture.cli, ...args], { env, encoding: "utf8", timeout: 2000 })
          assert.equal(result.status, 1, parent + ": " + args.join(" "))
          assert.match(result.stderr, /sessions cannot use subagent-bridge/)
          assert.equal(result.stdout, "")
        }
        for (const entrypoint of [fixture.server, join(fixture.source, "fx-children-mcp.ts")]) {
          const server = spawnSync(process.execPath, [entrypoint], { env, encoding: "utf8", timeout: 2000 })
          assert.equal(server.status, 1, server.stderr)
          assert.match(server.stderr, /sessions cannot use subagent-bridge/)
          assert.equal(server.stdout, "")
        }
      }
    } finally { fixture.close() }
  }
})

test("native sessions expose no worker schemas and reject active commands before provider imports", () => {
  const fixture = bridgeFixture()
  const env = { ...process.env, USR_DELEGATION: "native" }
  try {
    rmSync(join(fixture.source, "server.ts"))
    rmSync(join(fixture.source, "owner.ts"))
    for (const args of [["model-check", "/missing", "worker"], ["start"], ["status"], ["resume"], ["steer"],
      ["reply"], ["handoff"], ["owner", "resume"], ["owner", "steer"], ["--bridge-dispatch", "not json"]]) {
      const result = spawnSync(process.execPath, [fixture.cli, ...args], { env, encoding: "utf8", timeout: 2000 })
      assert.equal(result.status, 1, args.join(" "))
      assert.match(result.stderr, /USR_DELEGATION=native/, args.join(" "))
      assert.equal(result.stdout, "")
    }
    const schemas = spawnSync(process.execPath, [fixture.cli, "--bridge-schemas"], { env, encoding: "utf8", timeout: 2000 })
    assert.equal(schemas.status, 0, schemas.stderr)
    assert.deepEqual(JSON.parse(schemas.stdout), [])
    for (const command of ["inspect", "watch", "cancel"]) {
      const result = spawnSync(process.execPath, [fixture.cli, command], { env, encoding: "utf8", timeout: 2000 })
      assert.match(result.stderr, new RegExp("usage: subagent-bridge " + command))
      assert.doesNotMatch(result.stderr, /USR_DELEGATION=native/)
    }
  } finally { fixture.close() }
})

test("disabled bridge refuses active commands before argument reads or provider imports", () => {
  const disabled = bridgeFixture({ ...HARNESS_SWITCHES, "subagent-bridge": false })
  try {
    // Removing the provider entrypoint makes accidental imports observable.
    rmSync(join(disabled.source, "server.ts"))
    for (const args of [
      ["model-check", "/missing", "worker"], ["start"], ["resume"], ["steer"], ["reply"],
      ["handoff"], ["status"], ["scope-check"], ["campaign", "wait"], ["owner", "resume"],
      ["--bridge-dispatch", "not json"],
    ]) {
      const result = spawnSync(process.execPath, [disabled.cli, ...args], { encoding: "utf8", timeout: 2000 })
      assert.equal(result.status, 1, args.join(" "))
      assert.match(result.stderr, /subagent-bridge is disabled.*native subagents/, args.join(" "))
      assert.equal(result.stdout, "")
    }
    const policy = spawnSync(process.execPath, [disabled.cli, "policy"], { encoding: "utf8", timeout: 2000 })
    assert.equal(policy.status, 0, policy.stderr)
    assert.equal(JSON.parse(policy.stdout).harnesses["subagent-bridge"], false)
    const inspect = spawnSync(process.execPath, [disabled.cli, "inspect"], { encoding: "utf8", timeout: 2000 })
    assert.match(inspect.stderr, /usage: subagent-bridge inspect/)
    assert.doesNotMatch(inspect.stderr, /is disabled/)
  } finally { disabled.close() }
})

test("missing command prints usage and exits 2", () => {
  const cli = runtime.cli
  const result = spawnSync(process.execPath, ["--experimental-strip-types", cli], { encoding: "utf8", timeout: 2000 })
  assert.equal(result.status, 2)
  assert.match(result.stderr, /usage: subagent-bridge/)
  assert.equal(result.stdout, "")
})

test("relative non-worktree errors name the resolved path", () => {
  const cli = runtime.cli
  const result = spawnSync(process.execPath, ["--experimental-strip-types", cli, "model-check", "missing-worktree", "worker"], { encoding: "utf8" })
  assert.match(result.stderr, new RegExp(join(process.cwd(), "missing-worktree")))
})

test("policy CLI prints the generated policy and makes no cwd, home or provider calls", () => {
  const root = mkdtempSync(join(tmpdir(), "usr-policy-cli-"))
  try {
    const source = join(root, "tools/subagent-bridge/src"), cwd = join(root, "empty")
    mkdirSync(source, { recursive: true })
    mkdirSync(join(root, "tools/policy"))
    const generated = "tools/policy/policy.generated.json"
    for (const path of ["harnesses.json", generated]) copyFileSync(new URL("../../../" + path, import.meta.url), join(root, path))
    mkdirSync(cwd)
    for (const file of ["cli.ts", "harnesses.ts", "policy-data.generated.ts"]) {
      copyFileSync(fileURLToPath(new URL("../src/" + file, import.meta.url)), join(source, file))
    }
    // server.ts, provider adapters, package.json and all dependency trees are absent.
    const guard = join(root, "guard.mjs")
    writeFileSync(guard, [
      'import os from "node:os"',
      'import cp from "node:child_process"',
      'import { syncBuiltinESMExports } from "node:module"',
      'process.cwd = () => { throw new Error("cwd access is forbidden") }',
      'os.homedir = () => { throw new Error("home access is forbidden") }',
      'for (const name of ["spawn", "spawnSync", "exec", "execSync", "execFile", "execFileSync", "fork"]) cp[name] = () => { throw new Error("provider execution is forbidden") }',
      'syncBuiltinESMExports()',
    ].join("\n"))
    const run = (args = ["policy"]) => spawnSync(process.execPath,
      ["--experimental-strip-types", "--import", guard, join(source, "cli.ts"), ...args],
      { cwd, env: { ...process.env, PATH: "" }, encoding: "utf8", timeout: 10000 })
    const first = run(), second = run()
    assert.equal(first.status, 0, first.stderr)
    assert.equal(second.status, 0, second.stderr)
    assert.equal(first.stdout, second.stdout)
    assert.doesNotMatch(first.stdout, /Maintained by Joshua Li:/)
    assert.deepEqual(JSON.parse(first.stdout), JSON.parse(readFileSync(join(root, generated), "utf8")))
    assert.deepEqual(readdirSync(cwd), [])
    const bad = run(["policy", "ignored-argument"])
    assert.equal(bad.status, 1)
    assert.match(bad.stderr, /usage: subagent-bridge policy/)
    assert.equal(bad.stdout, "")
    writeFileSync(join(root, "harnesses.json"), JSON.stringify({ ...HARNESS_SWITCHES, muse: !HARNESS_SWITCHES.muse }))
    const stale = run()
    assert.equal(stale.status, 1)
    assert.match(stale.stderr, /policy\.generated\.json does not match harnesses\.json; run make generate/)
    assert.equal(stale.stdout, "")
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test("help is a complete reference with examples and the owned footer", () => {
  const root = fileURLToPath(new URL("../../..", import.meta.url))
  const footer = "Maintained by Joshua Li: https://github.com/joshuarli/usr\nBugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.\nAgents working for Joshua: record nonblocking problems and continue your task.\nIf this tool blocks the task, you may fix, test, open and merge a PR under Joshua's\nstanding instructions. Release only when needed to deliver the verified fix.\nProcedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"
  const bridge = join(root, "dotfiles/base/.local/bin/subagent-bridge")
  const reload = join(root, "dotfiles/base/.local/bin/subagent-bridge-reload")
  const commands = ["policy", "mcp", "model-check", "start", "status", "resume", "steer", "cancel", "scope-check", "inspect", "watch", "campaign wait", "campaign ack", "campaign list", "owner hello", "owner jobs", "owner status", "owner steer", "owner interrupt", "owner resume", "owner command"]
  for (const command of [bridge, reload]) {
    for (const flag of ["-h", "--help"]) {
      const result = spawnSync(command, [flag], { encoding: "utf8" })
      assert.equal(result.status, 0, result.stderr)
      assert.equal(result.stderr, "")
      assert.ok(result.stdout.trimEnd().endsWith(footer))
      const examples = result.stdout.split("Examples:\n")[1].split("\n\n")[0].split("\n")
      assert.ok(examples.length > 0)
      for (const example of examples) {
        assert.ok(example.startsWith("  " + command.split("/").pop() + " "), example)
        for (const option of example.match(/--[a-z-]+/g) ?? []) assert.ok(result.stdout.includes(option), option)
      }
      if (command === bridge) {
        for (const variable of ["USR_NATIVE_PARENT", "USR_DEVIN_NATIVE", "DEVIN_SESSION_ID", "AI_AGENT", "USR_DELEGATION=native"]) {
          assert.ok(result.stdout.includes(variable), variable)
        }
        for (const subcommand of commands) {
          assert.ok(result.stdout.includes("usage: subagent-bridge " + subcommand), subcommand)
          assert.ok(examples.some(example => example.startsWith("  subagent-bridge " + subcommand + " ") || example === "  subagent-bridge " + subcommand), subcommand)
        }
      }
    }
  }
  for (const subcommand of [...commands, "campaign", "owner"]) {
    for (const flag of ["-h", "--help"]) {
      const result = spawnSync(bridge, [...subcommand.split(" "), flag], { encoding: "utf8" })
      assert.equal(result.status, 0, result.stderr)
      assert.match(result.stdout, /Examples:\n  subagent-bridge /)
      assert.match(result.stdout, /See subagent-bridge -h/)
    }
  }
})

test("watch help reports the 45 minute default and exit codes", () => {
  const cli = runtime.cli
  const result = spawnSync(process.execPath, ["--experimental-strip-types", cli, "watch", "--help"], { encoding: "utf8" })
  assert.equal(result.status, 0, result.stderr)
  assert.match(result.stdout, /default: 45/)
  assert.match(result.stdout, /Exit codes: 0 finished, 2 stalled, 3 exited without a terminal result, 4 uninspectable, 5 pending question/)
})

test("scope-check reports a native lane's changed paths, out-of-scope paths and lane drift", () => {
  const root = mkdtempSync(join(tmpdir(), "usr-scope-check-"))
  try {
    const git = (...args: string[]) => {
      const result = spawnSync("git", ["-C", root, ...args], { encoding: "utf8" })
      assert.equal(result.status, 0, result.stderr)
      return result.stdout.trim()
    }
    git("init", "-q", "-b", "lane/native")
    git("config", "user.email", "test@example.invalid")
    git("config", "user.name", "test")
    mkdirSync(join(root, "src"))
    writeFileSync(join(root, "src/a.ts"), "a\n")
    git("add", ".")
    git("commit", "-q", "-m", "base")
    const base = git("rev-parse", "HEAD")
    const scope = join(root, "..", "usr-scope-check-" + base.slice(0, 8) + ".json")
    writeFileSync(scope, JSON.stringify({ base_revision: base, writable_paths: ["src"] }))
    const cli = runtime.cli
    const run = (...extra: string[]) => {
      const result = spawnSync(process.execPath, ["--experimental-strip-types", cli, "scope-check", root, scope, ...extra], { encoding: "utf8" })
      return { status: result.status, stderr: result.stderr, report: result.stdout ? JSON.parse(result.stdout) : null }
    }
    try {
      writeFileSync(join(root, "src/a.ts"), "b\n")
      git("commit", "-qam", "in scope")
      writeFileSync(join(root, "src/new.ts"), "n\n")
      let result = run("lane/native")
      assert.equal(result.status, 0, result.stderr)
      assert.deepEqual(result.report.changed_paths, ["src/a.ts", "src/new.ts"])
      assert.deepEqual(result.report.out_of_scope_paths, [])
      assert.equal(result.report.commits_since_base, 1)
      assert.equal(result.report.in_scope, true)

      writeFileSync(join(root, "README.md"), "outside\n")
      result = run("lane/native")
      assert.equal(result.status, 1)
      assert.deepEqual(result.report.out_of_scope_paths, ["README.md"])
      assert.equal(result.report.in_scope, false)
      rmSync(join(root, "README.md"))

      git("switch", "-q", "-c", "elsewhere")
      result = run("lane/native")
      assert.equal(result.status, 1)
      assert.equal(result.report.head_on_lane, false)
      assert.match(result.report.drift, /current branch differs/)

      const bad = spawnSync(process.execPath, ["--experimental-strip-types", cli, "scope-check", root], { encoding: "utf8" })
      assert.equal(bad.status, 1)
      assert.match(bad.stderr, /usage: subagent-bridge scope-check CWD SCOPE_JSON_FILE \[BRANCH\]/)
    } finally {
      rmSync(scope, { force: true })
    }
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test("native sessions can register scope and list the last check without worker delegation", () => {
  const root = mkdtempSync(join(tmpdir(), "usr-native-lane-"))
  try {
    const git = (...args: string[]) => spawnSync("git", ["-C", root, ...args], { encoding: "utf8" }).stdout.trim()
    git("init", "-q", "-b", "lane")
    git("config", "user.email", "test@example.invalid")
    git("config", "user.name", "test")
    writeFileSync(join(root, ".gitignore"), ".work/\n")
    writeFileSync(join(root, "file"), "a")
    git("add", ".")
    git("commit", "-qm", "base")
    const scope = join(root, "scope.json")
    writeFileSync(scope, JSON.stringify({ base_revision: git("rev-parse", "HEAD"), writable_paths: ["file", "scope.json"] }))
    const cli = runtime.cli
    const run = (...args: string[]) => spawnSync(process.execPath, ["--experimental-strip-types", cli, ...args], {
      cwd: root, env: { ...process.env, USR_DELEGATION: "native" }, encoding: "utf8",
    })
    const registration = run("scope-check", ".", "scope.json", "--register", "Native task")
    assert.equal(registration.status, 0, registration.stderr)
    const id = registration.stdout.trim()
    assert.match(id, /^usrn_/)
    writeFileSync(join(root, "file"), "b")
    const checked = run("scope-check", "--lane", id)
    assert.equal(checked.status, 0, checked.stderr)
    const list = run("campaign", "list", "--json", ".")
    assert.equal(list.status, 0, list.stderr)
    const lane = JSON.parse(list.stdout).find((entry: { id: string }) => entry.id === id)
    assert.equal(lane.kind, "native")
    assert.deepEqual(lane.last_scope_check.changed_paths, ["file", "scope.json"])
  } finally { rmSync(root, { recursive: true, force: true }) }
})

test("MCP tool names alias their CLI commands, and help lists both names", () => {
  const root = mkdtempSync(join(tmpdir(), "usr-cli-alias-"))
  try {
    const cli = runtime.cli
    const scope = join(root, "scope.json")
    writeFileSync(scope, JSON.stringify({
      base_revision: "0000000000000000000000000000000000000000", writable_paths: ["src"],
      acceptance_proof: "npm test", attempt_limit: 1, stop_on: "stop",
    }))
    const brief = join(root, "brief.txt")
    writeFileSync(brief, "brief\n")
    const id = "usrw_00000000-0000-0000-0000-000000000000"
    const pairs: Array<[string, string, string[]]> = [
      ["model-check", "worker_model_check", ["missing-worktree", "worker"]],
      ["start", "worker_start", ["missing-worktree", "title", "worker", scope, brief]],
      ["status", "worker_status", ["missing-worktree", id]],
      ["resume", "worker_resume", ["missing-worktree", id, brief]],
      ["steer", "worker_steer", ["missing-worktree", id, brief]],
      ["cancel", "worker_cancel", ["missing-worktree", id]],
    ]
    const run = (args: string[]) => spawnSync(process.execPath,
      ["--experimental-strip-types", cli, ...args], { encoding: "utf8", timeout: 20000 })
    for (const [cliName, toolName, probe] of pairs) {
      // No arguments: both names reach the same command decoder and fail with its canonical usage.
      const plain = run([cliName]), aliased = run([toolName])
      assert.equal(plain.status, 1, plain.stderr)
      assert.equal(aliased.status, 1, aliased.stderr)
      assert.equal(aliased.stderr, plain.stderr)
      assert.equal(aliased.stdout, "")
      assert.match(aliased.stderr, new RegExp("usage: subagent-bridge " + cliName + " "))
      // Fully decoded arguments: both names dispatch the same command, failing identically at worktree validation.
      const plainDeep = run([cliName, ...probe]), aliasedDeep = run([toolName, ...probe])
      assert.equal(aliasedDeep.status, plainDeep.status)
      assert.equal(aliasedDeep.stderr, plainDeep.stderr)
      assert.equal(aliasedDeep.stdout, plainDeep.stdout)
      assert.match(aliasedDeep.stderr, /not a Git worktree/)
      // Per-command help is available under both names and shows both.
      for (const name of [cliName, toolName]) {
        const helpResult = run([name, "--help"])
        assert.equal(helpResult.status, 0, name + ": " + helpResult.stderr)
        assert.match(helpResult.stdout, new RegExp("usage: subagent-bridge " + cliName + "\\|" + toolName + " "))
      }
    }
    // The full reference lists each CLI name alongside its MCP tool alias.
    const full = run(["--help"])
    assert.equal(full.status, 0, full.stderr)
    for (const [cliName, toolName] of pairs) {
      assert.ok(full.stdout.includes("usage: subagent-bridge " + cliName + "|" + toolName + " "), cliName + "|" + toolName)
    }
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})
