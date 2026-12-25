import test from "node:test"
import assert from "node:assert/strict"
import { cpSync, existsSync, mkdtempSync, mkdirSync, writeFileSync, rmSync, realpathSync, readFileSync, symlinkSync, readdirSync, renameSync } from "node:fs"
import { execFileSync, spawn } from "node:child_process"
import { homedir, tmpdir } from "node:os"
import { join } from "node:path"
import { fileURLToPath } from "node:url"
import { HARNESS_SWITCHES } from "../src/harnesses.ts"
import { ADMITTING_PARENT_ENV } from "../src/session.ts"
import { writeSwitches } from "./bridge-fixture.ts"

test("public Codex lifecycle works with a physically Pi-free bridge", async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "no-pi-")))
  const git = (...args: string[]) => execFileSync("git", ["-C", root, ...args], { encoding: "utf8" }).trim()
  try {
    const source = join(root, "tools", "subagent-bridge", "src"), bin = join(root, "bin"), home = join(root, "home")
    cpSync(new URL("../src", import.meta.url), source, { recursive: true })
    writeSwitches(root, { ...HARNESS_SWITCHES, "subagent-bridge": true, "codex-bridge-worker": true })
    mkdirSync(bin); mkdirSync(home)
    symlinkSync(process.execPath, join(bin, "node"))
    cpSync(new URL("../../sync", import.meta.url), join(root, "tools/sync"), { recursive: true })
    cpSync(new URL("../package.json", import.meta.url), join(root, "tools/subagent-bridge/package.json"))
    for (const path of ["bootstrap/xsh-run", "bootstrap/xsh-runtime.lock", "tools/policy/policy_data.xsh", "tools/policy/capabilities.xsh", "dotfiles/base/.local/bin/subagent-bridge"]) {
      cpSync(new URL("../../../" + path, import.meta.url), join(root, path))
    }
    writeFileSync(join(home, ".claude.json"), JSON.stringify({ mcpServers: { foreign: { command: "preserve" } } }))
    const prepared = join(root, "xsh-prepared")
    mkdirSync(prepared, { mode: 0o700 })
    const cache = process.env.SYNC_XSH_CACHE ?? join(process.env.XDG_CACHE_HOME ?? join(homedir(), ".cache"), "usr-xsh")
    const installerEnv = { PATH: bin + ":" + process.env.PATH, HOME: home, TMPDIR: root, SYNC_XSH_CACHE: cache, XSH_PREPARED_CACHE: prepared, BRIDGE_ROOT: root }
    const worker = fileURLToPath(new URL("../../sync/run-xsh.sh", import.meta.url))
    for (const action of ["install", "install", "check"]) {
      execFileSync("sh", [worker, "bridge_worker", "claude", action, "--core"], { env: installerEnv })
    }
    assert.equal(JSON.parse(readFileSync(join(home, ".claude.json"), "utf8")).mcpServers.foreign.command, "preserve")
    const piHome = join(root, "pi-home"), piConfig = join(piHome, ".pi/agent/mcp.json"), sentinel = join(piHome, ".pi/agent/sentinel.json")
    mkdirSync(join(piHome, ".pi/agent"), { recursive: true })
    writeFileSync(piConfig, JSON.stringify({ mcpServers: { foreign: { command: "preserve" } } }))
    writeFileSync(sentinel, "preserve sentinel")
    for (const action of ["install", "install", "check"]) {
      execFileSync("sh", [worker, "bridge_worker", "pi", action, "--core"], { env: { ...installerEnv, HOME: piHome } })
    }
    assert.equal(JSON.parse(readFileSync(piConfig, "utf8")).mcpServers.foreign.command, "preserve")
    assert.equal(readFileSync(sentinel, "utf8"), "preserve sentinel")

    const hook = join(root, "trap.mjs")
    writeFileSync(hook, `
import { registerHooks, syncBuiltinESMExports } from 'node:module';
import fs from 'node:fs';
import cp from 'node:child_process';
import http from 'node:http';
import https from 'node:https';
const noNetwork = () => { throw new Error('TRAPPED network access'); };
globalThis.fetch = noNetwork;
http.request = http.get = https.request = https.get = noNetwork;
registerHooks({ resolve(specifier, context, next) {
  if (/pi-port|pi-coding-agent|pi-subagents|pi-muse|yaml/.test(specifier)) throw new Error('TRAPPED Pi access: '+specifier);
  return next(specifier, context);
} });
for (const name of ['readFileSync', 'openSync', 'readdirSync']) {
  const original = fs[name];
  fs[name] = (path, ...args) => {
    if (typeof path !== 'number' && /[\\/]\\.pi[\\/]|credentials|auth\\.json/.test(String(path))) throw new Error('TRAPPED credential access: '+path);
    return original(path, ...args);
  };
}
for (const name of ['spawn', 'spawnSync', 'execFile', 'execFileSync']) {
  const original = cp[name];
  cp[name] = (command, ...args) => {
    if (/(^|\\/)(pi|npm|npx)$/.test(String(command))) throw new Error('TRAPPED runtime spawn: '+command);
    return original(command, ...args);
  };
}
syncBuiltinESMExports();
`)

    writeFileSync(join(bin, "codex"), `#!/bin/sh
if [ "$1" = login ]; then echo 'Logged in using ChatGPT'; exit 0; fi
printf '%s\\n' "$@" >> '${root}/args'
printf '%s\\n' '{"type":"thread.started","thread_id":"fixture-thread"}'
if [ -e '${root}/crash' ]; then sleep 1; exit 7; fi
if [ -e '${root}/hold' ]; then echo "$$" > '${root}/held'; sleep 30; fi
printf '%s\\n' '{"type":"item.completed","item":{"type":"agent_message","text":"fixture proof\\nACCEPTANCE: met"}}' '{"type":"turn.completed"}'
`, { mode: 0o755 })
    git("init", "-q"); git("config", "user.name", "Fixture"); git("config", "user.email", "fixture@example.com")
    writeFileSync(join(root, "README"), "fixture\n"); git("add", "README"); git("commit", "-qm", "fixture")
    writeFileSync(join(root, ".git/info/exclude"), "/.work/\n/tools/\n/bootstrap/\n/dotfiles/\n/xsh-prepared/\n/bin/\n/home/\n/trap.mjs\n/args\n/held\n/crash\n/scope.json\n/brief\n")
    const cwd = join(root, ".work/wt/lane")
    mkdirSync(join(root, ".work/wt"), { recursive: true }); git("worktree", "add", "-qb", "lane", cwd)
    const scope = join(root, "scope.json"), brief = join(root, "brief")
    writeFileSync(scope, JSON.stringify({ base_revision: git("rev-parse", "HEAD"), writable_paths: ["README"], acceptance_proof: "fixture proof", attempt_limit: 2, stop_on: "scope expansion" }))
    writeFileSync(brief, "Perform fixture task")
    const launcher = join(root, "dotfiles/base/.local/bin/subagent-bridge")
    const launcherEnv = { PATH: bin + ":/usr/bin:/bin", HOME: home, TMPDIR: root, USR_ADMISSION: "off", [ADMITTING_PARENT_ENV]: "fixture-parent", NODE_OPTIONS: "--import " + hook, SYNC_XSH_CACHE: cache, XSH_PREPARED_CACHE: prepared }
    const owner = (...args: string[]) => JSON.parse(execFileSync(launcher, ["owner", ...args], { encoding: "utf8", timeout: 15000, env: launcherEnv }))
    const cli = (...args: string[]) => JSON.parse(execFileSync(process.execPath, ["--import", hook, join(source, "cli.ts"), ...args], {
      encoding: "utf8", timeout: 15000, env: { PATH: bin + ":/usr/bin:/bin", HOME: home, TMPDIR: root, USR_ADMISSION: "off" },
    }))
    assert.ok(cli("policy").tiers)
    const started = cli("start", cwd, "fixture", "worker", scope, brief)
    assert.equal(started.backend, "codex")
    const wait = async (id = started.session_id) => {
      for (let i = 0; i < 60; i++) {
        const status = cli("status", cwd, id)
        if (status.state !== "running") return status
        await new Promise(resolve => setTimeout(resolve, 50))
      }
      throw new Error("fixture worker did not terminate")
    }
    assert.equal((await wait()).state, "succeeded")
    const launched = readFileSync(join(root, "args"), "utf8")
    assert.match(launched, /--enable\ngoals\n/)
    assert.doesNotMatch(launched, /--ignore-user-config/)
    assert.match(launched, /call create_goal with the required acceptance proof as its objective/)
    cli("resume", cwd, started.session_id, brief)
    assert.equal((await wait()).state, "succeeded")
    assert.match(readFileSync(join(root, "args"), "utf8"), /resume\nfixture-thread/)
    assert.throws(() => cli("steer", cwd, started.session_id, brief), /finished|inactive|running/)
    cli("cancel", cwd, started.session_id)
    const state = join(root, ".work/worker-bridge")
    assert.equal(existsSync(join(state, "owner")), false, "a start without a server opens no owner endpoint")
    assert.equal("owner" in JSON.parse(readFileSync(join(state, started.session_id + ".json"), "utf8")), false)
    writeFileSync(join(root, "crash"), "")
    const crashLane = join(root, ".work/wt/crash")
    git("worktree", "add", "-qb", "crash", crashLane)
    const crashed = cli("start", crashLane, "crash", "worker", scope, brief)
    assert.match(JSON.stringify(await wait(crashed.session_id)), /Codex exited with status 7/)
    rmSync(join(root, "crash"))
    const child = spawn(launcher, ["mcp", "--repo", root], { env: launcherEnv, stdio: ["pipe", "pipe", "pipe"] })
    let output = "", errors = ""
    child.stdout.on("data", chunk => { output += chunk })
    child.stderr.on("data", chunk => { errors += chunk })
    try {
      child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "worker_model_check", arguments: { cwd, tier: "worker" } } }) + "\n")
      for (let i = 0; i < 600 && !output.includes("\n"); i++) await new Promise(resolve => setTimeout(resolve, 50))
      assert.ok(output.includes("\n"), errors)
      const response = JSON.parse(output.trim().split("\n")[0])
      assert.equal(response.result.isError, undefined, JSON.stringify(response))
      assert.doesNotMatch(output + errors, /TRAPPED/)
      writeFileSync(join(root, "hold"), "hold")
      child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "worker_start", arguments: { cwd, title: "owned fixture", tier: "worker", scope: JSON.parse(readFileSync(scope, "utf8")), brief: "Perform fixture task" } } }) + "\n")
      for (let i = 0; i < 600 && output.trim().split("\n").length < 2; i++) await new Promise(resolve => setTimeout(resolve, 50))
      const admitted = JSON.parse(output.trim().split("\n")[1])
      assert.equal(admitted.result.isError, undefined, JSON.stringify(admitted))
      const job = JSON.parse(admitted.result.content[0].text)
      const ownerDir = join(root, ".work/worker-bridge/owner")
      const ownerFile = readdirSync(ownerDir).find(name => name.endsWith(".json") && name !== "generation.json")!
      const ownerArgs = ["--repo", root, "--owner", JSON.parse(readFileSync(join(ownerDir, ownerFile), "utf8")).owner_id]
      assert.equal(owner("hello", ...ownerArgs).owner_protocol, 1)
      const jobs = owner("jobs", ...ownerArgs)
      assert.equal(jobs.length, 1)
      assert.equal(jobs[0].job_id, job.session_id)
      const target = ["--job", jobs[0].job_id, "--run", jobs[0].run_id, "--generation", String(jobs[0].owner_generation)]
      assert.equal(owner("status", ...ownerArgs, ...target).job_id, job.session_id)
      await new Promise(resolve => setTimeout(resolve, 100))
      rmSync(join(root, "hold"))
      const steerArgs = ["steer", ...ownerArgs, ...target, "--command", "fixture-steer", "--note", "same scope correction"]
      assert.equal(owner(...steerArgs).receipt, "accepted")
      const argsAfterSteer = readFileSync(join(root, "args"), "utf8")
      assert.equal(owner(...steerArgs).receipt, "accepted")
      assert.equal(readFileSync(join(root, "args"), "utf8"), argsAfterSteer)
      assert.equal((await wait(job.session_id)).state, "succeeded")

      mkdirSync(join(home, ".local/bin"), { recursive: true })
      renameSync(join(bin, "codex"), join(home, ".local/bin/codex"))
      const fallbackPath = cli("start", cwd, "home executable", "worker", scope, brief)
      assert.equal(fallbackPath.backend, "codex")
      assert.equal((await wait(fallbackPath.session_id)).state, "succeeded")
      writeFileSync(join(root, "hold"), "hold")
      child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: 3, method: "tools/call", params: { name: "worker_start", arguments: { cwd, title: "cancel fixture", tier: "worker", scope: JSON.parse(readFileSync(scope, "utf8")), brief: "Perform fixture task" } } }) + "\n")
      for (let i = 0; i < 600 && output.trim().split("\n").length < 3; i++) await new Promise(resolve => setTimeout(resolve, 50))
      const cancelResponse = JSON.parse(output.trim().split("\n")[2])
      assert.equal(cancelResponse.result.isError, undefined)
      const cancelled = JSON.parse(cancelResponse.result.content[0].text)
      await new Promise(resolve => setTimeout(resolve, 100))
      assert.equal(cli("cancel", cwd, cancelled.session_id).interrupted, true)
      assert.notEqual((await wait(cancelled.session_id)).state, "running")
      const cancelJob = owner("jobs", ...ownerArgs).find((entry: { job_id: string }) => entry.job_id === cancelled.session_id)
      const cancelTarget = ["--job", cancelJob.job_id, "--run", cancelJob.run_id, "--generation", String(cancelJob.owner_generation)]
      assert.deepEqual(owner("interrupt", ...ownerArgs, ...cancelTarget, "--command", "fixture-interrupt"),
        { receipt: "rejected", reason: "not-running" })
      const call = async (id: number, name: string, given: object) => {
        child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method: "tools/call", params: { name, arguments: given } }) + "\n")
        for (let i = 0; i < 600; i++) {
          const reply = output.split("\n").slice(0, -1).map(line => JSON.parse(line)).find(message => message.id === id)
          if (reply) { assert.equal(reply.result.isError, undefined, JSON.stringify(reply)); return JSON.parse(reply.result.content[0].text) }
          await new Promise(resolve => setTimeout(resolve, 50))
        }
        throw new Error("no reply from " + name)
      }
      const gone = async (pid: number) => {
        for (let i = 0; i < 200; i++) {
          try { process.kill(pid, 0) } catch { return true }
          await new Promise(resolve => setTimeout(resolve, 10))
        }
        return false
      }
      const start = { cwd, tier: "worker", scope: JSON.parse(readFileSync(scope, "utf8")), brief: "Perform fixture task" }
      const targetOf = (id: string) => {
        const found = owner("jobs", ...ownerArgs).find((entry: { job_id: string }) => entry.job_id === id)
        return { run_id: found.run_id as string, flags: ["--job", id, "--run", found.run_id, "--generation", String(found.owner_generation)] }
      }

      rmSync(join(root, "held"), { force: true })
      const live = await call(4, "worker_start", { ...start, title: "interrupted by its owner" })
      for (let i = 0; i < 200 && !existsSync(join(root, "held")); i++) await new Promise(resolve => setTimeout(resolve, 50))
      const worker = Number(readFileSync(join(root, "held"), "utf8"))
      process.kill(worker, 0)
      const interrupted = targetOf(live.session_id)
      const interrupt = ["interrupt", ...ownerArgs, ...interrupted.flags, "--command", "live-interrupt"]
      assert.deepEqual(owner(...interrupt), { receipt: "accepted", command_id: "live-interrupt" })
      assert.ok(await gone(worker), "the interrupted worker is still there")
      assert.deepEqual(owner(...interrupt), { receipt: "accepted", command_id: "live-interrupt" })
      assert.notEqual((await wait(live.session_id)).state, "running")
      rmSync(join(root, "hold"))

      const done = await call(5, "worker_start", { ...start, title: "resumed by its owner, cut \ud83d" })
      assert.equal((await wait(done.session_id)).state, "succeeded")
      const finished = targetOf(done.session_id)
      const files = () => readdirSync(state, { recursive: true, withFileTypes: true }).filter(entry => entry.isFile())
        .map(entry => join(entry.parentPath, entry.name) + "\n" + readFileSync(join(entry.parentPath, entry.name), "utf8")).sort()
      const before = files()
      const seen = owner("status", ...ownerArgs, ...finished.flags)
      assert.deepEqual(files(), before, "looking at a finished run changes nothing")
      assert.deepEqual([seen.job_id, seen.run_id, seen.admitting_parent, seen.owner_id, seen.owner_generation, seen.owner_active],
        [done.session_id, finished.run_id, "fixture-parent", ownerArgs[3], 1, true])
      assert.equal(owner("resume", ...ownerArgs, ...finished.flags, "--command", "resume", "--feedback", "once more").receipt, "accepted")
      assert.notEqual(targetOf(done.session_id).run_id, finished.run_id)
      assert.deepEqual(owner("status", ...ownerArgs, ...finished.flags), { receipt: "rejected", reason: "stale-target" })
      assert.equal((await wait(done.session_id)).state, "succeeded")

      writeFileSync(join(root, "crash"), "")
      const servedLane = join(root, ".work/wt/served-crash")
      git("worktree", "add", "-qb", "served-crash", servedLane)
      const failed = await call(6, "worker_start", { ...start, cwd: servedLane, title: "crashed" })
      assert.match(JSON.stringify(await wait(failed.session_id)), /Codex exited with status 7/)
    } finally {
      child.stdin.end()
      await new Promise<void>((resolve, reject) => {
        const timer = setTimeout(() => { child.kill(); reject(new Error("MCP shutdown timeout")) }, 5000)
        child.once("close", () => { clearTimeout(timer); resolve() })
      })
    }
  } finally { rmSync(root, { recursive: true, force: true }) }
})
