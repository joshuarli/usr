import test, { after, type TestContext } from "node:test"
import assert from "node:assert/strict"
import { createHash } from "node:crypto"
import { readFileSync, writeFileSync, mkdirSync, existsSync, rmSync, readdirSync, watch, statSync, appendFileSync } from "node:fs"
import { spawn, spawnSync } from "node:child_process"
import { join, dirname } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"
import { homedir } from "node:os"
import { Scratch, git, unusedApi } from "./worker-fixtures.ts"
import type { FxSelection } from "../src/fx.ts"
import { FX_TIER_MODELS, FX_WORKER_RUNTIME_VERSION, FX_WORKER_TARGETS, ROOT_PLANS } from "../src/policy.ts"
import { bridgeFixture } from "./bridge-fixture.ts"
import { classifyJobBlock, classifyProbeResponse, pilotVerdict, renameEvidenceOk, scoutFindingOk } from "../experiment/fx/pilot.ts"
import { ALL_HARNESSES, FX_OFF, makeHybridBridge } from "./harness-fixtures.ts"
import { piAdapter } from "./harness-fixtures.ts"
import { decodeSession, encodeSession, type ExecutionPlan, type FxFallbackPlan } from "../src/session.ts"
import type { CommandRun } from "../src/process-run.ts"
import { PI_RUN_DEADLINE_MS } from "../src/tier-policy.ts"
import { usageRecord } from "../src/usage-record.ts"
import { stateDir } from "../src/git.ts"
import { activeWorktreeOwner, ensureWorktree } from "../src/worktree-lease.ts"
import { ExhaustionStore } from "../src/exhaustion.ts"

process.env.USR_ADMISSION ??= "off"
const runtime = bridgeFixture(ALL_HARNESSES)
after(() => runtime.close())
const { makeFxAdapter, fxResult, fxBudget, cancelFxChildren, FX_DEFAULT_WALL_MS, FX_DEFAULT_MAX_STEPS, FX_MAX_WALL_MS, FX_MAX_STEPS }: typeof import("../src/fx.ts") = await import(pathToFileURL(join(runtime.source, "fx.ts")).href)

test("Scratch.close ends its children and removes the tree they are still writing into", async () => {
  const scratch = new Scratch()
  const writer = scratch.spawn("sh", ["-c", 'trap "" TERM; while :; do mkdir -p w/a; : > w/a/f$$; : > w/g; done'])
  try {
    const deadline = Date.now() + 5000
    while (!existsSync(join(scratch.path, "w", "a")) && Date.now() < deadline) await new Promise<void>(resolve => setTimeout(resolve, 5))
    assert.ok(existsSync(join(scratch.path, "w", "a")), "the writer never started")
    await scratch.close()
    assert.equal(existsSync(scratch.path), false)
    assert.ok(writer.exitCode !== null || writer.signalCode !== null, "close returned while its child was still running")
  } finally {
    writer.kill("SIGKILL")
  }
})

const selection: FxSelection = { model: "fixture-model", effort: "high", provider: "fixture", runtimeVersion: "0.0.21" }
function fixture(t: TestContext, behavior = "success", wallMs: number | null = 5000, maxSteps?: number,
  overrides?: { pin?: FxSelection; binarySha256?: string }) {
  const scratch = new Scratch()
  t.after(() => scratch.close())
  const pin = overrides?.pin ?? selection
  const repo = scratch.repo(), binary = join(scratch.path, "fake-fx")
  const source = `#!${process.execPath}
const fs=require('node:fs'),p=require('node:path');
if(process.argv.includes('--version')){console.log('0.0.21');process.exit(0)}
const args=process.argv.slice(2),id='native-fixture',dir=p.join(process.env.FX_HOME,'sessions/v2',id);
fs.mkdirSync(p.join(process.env.FX_HOME,'sessions/v2/.tmp'),{recursive:true});fs.writeFileSync(p.join(process.env.FX_HOME,'sessions/v2/index.jsonl'),'');fs.mkdirSync(dir,{recursive:true});fs.writeFileSync(p.join(dir,'log.jsonl'),JSON.stringify({v:1,kind:'session_created',id,workspace:process.cwd(),role:'root'})+'\\n');
const providerArg=args[args.indexOf('--provider')+1];
const mode=${JSON.stringify(behavior)}==='goquota'?(providerArg==='gateway'?'success':'exhaust'):${JSON.stringify(behavior)}==='hold-once'&&args.includes('--resume')?'success':${JSON.stringify(behavior)}==='hold-once'?'hold':${JSON.stringify(behavior)};
if(mode==='oversized')process.stdout.write('x'.repeat(1100000));
else if(mode==='malformed')process.stdout.write('{\"exit_code\":');
else if(!['hold','exhaust','quotafail','smallretry'].includes(mode))console.log(JSON.stringify({exit_code:0,model:args[args.indexOf('--model')+1]||${JSON.stringify(pin.model)},session_id:mode==='mismatch'?'foreign-session':id,final_output:mode==='empty'?'':'PROOF fixture\\nACCEPTANCE: met',usage:{input_tokens:1,output_tokens:1},tool_calls:mode==='webfetch'?[{name:'web_fetch',status:'success'}]:[]}));
if(['exhaust','quotafail','smallretry'].includes(mode))setTimeout(()=>{
  const rec=mode==='exhaust'?{v:1,seq:2,ts:Date.now(),kind:'item',turn:1,type:'model_call',data:{outcome:'failed',failure:'rate_limited',retry_after_s:999999}}
    :mode==='quotafail'?{v:1,seq:2,ts:Date.now(),kind:'item',turn:1,type:'model_call',data:{outcome:'failed',failure:'quota'}}
    :{v:1,seq:2,ts:Date.now(),kind:'item',turn:1,type:'model_call',data:{outcome:'failed',failure:'rate_limited',retry_after_s:3}};
  fs.appendFileSync(p.join(dir,'log.jsonl'),JSON.stringify(rec)+'\\n');
},300);
if(['hold','oversized','early-json','exhaust','quotafail','smallretry'].includes(mode))setInterval(()=>{},1000);
`
  writeFileSync(binary, source, { mode: 0o755 })
  const fx = makeFxAdapter({ transport: "cli", shell: "/bin/sh", binary,
    binarySha256: overrides?.binarySha256 ?? createHash("sha256").update(source).digest("hex"),
    home: scratch.path, provider: pin.provider, connection: {},
    ...(wallMs === null ? {} : { wallMs }), ...(maxSteps === undefined ? {} : { maxSteps }) })
  const request = { directory: repo.cwd, logDirectory: repo.directory, prompt: "fixture task", selection: pin, access: { kind: "write" as const } }
  mkdirSync(repo.directory, { recursive: true })
  return { repo, fx, request, binary, scratch, pin }
}
async function ended(run: CommandRun, expected: FxSelection = selection) {
  const deadline = Date.now() + 10000
  while (Date.now() < deadline) {
    const result = fxResult(run, expected)
    if (result.state !== "running" && result.state !== "unknown_or_interrupted") return result
    if (result.state === "unknown_or_interrupted" && readReceipt(run)) return result
    await new Promise<void>(resolve => setImmediate(resolve))
  }
  throw new Error("FX fixture did not settle")
}
function readReceipt(run: CommandRun) { try { return readFileSync(run.output, "utf8") } catch { return null } }

test("native delegation suppresses the FX version subprocess", t => {
  const scratch = new Scratch(), old = process.env.USR_DELEGATION
  t.after(() => scratch.close())
  try {
    const binary = join(scratch.path, "fake-fx"), marker = join(scratch.path, "version-probed")
    const source = `#!/bin/sh\nprintf probed > '${marker}'\nprintf '0.0.21\\n'\n`
    writeFileSync(binary, source, { mode: 0o755 })
    const fx = makeFxAdapter({ transport: "cli", shell: "/bin/sh", binary,
      binarySha256: createHash("sha256").update(source).digest("hex"), home: scratch.path,
      provider: "fixture", connection: {} }, ALL_HARNESSES)
    delete process.env.USR_DELEGATION
    process.env.USR_DELEGATION = "native"
    assert.equal(fx.available(selection), false)
    assert.equal(existsSync(marker), false)
    delete process.env.USR_DELEGATION
    assert.equal(fx.available(selection), true)
    assert.equal(readFileSync(marker, "utf8"), "probed")
    assert.equal(fx.available({ ...selection, runtimeVersion: "0.0.20" }), false, "a pin admitted under an earlier release cannot run")
  } finally {
    if (old === undefined) delete process.env.USR_DELEGATION
    else process.env.USR_DELEGATION = old
  }
})

test("FX supervision binds final JSON to actual exit and resumes only the recorded worktree and pins", async t => {
  const f = fixture(t), run = f.fx.start(f.request)
  const result = await ended(run)
  assert.equal(result.state, "succeeded")
  const resume = result.result!.sessionId!
  assert.match(resume, /^fx:0\.0\.21:/)
  assert.throws(() => f.fx.start({ ...f.request, directory: f.repo.root, resume }), /worktree\/pin mismatch/)
  assert.throws(() => f.fx.start({ ...f.request, selection: { ...selection, effort: "low" }, resume }), /pin mismatch/)
  const next = f.fx.start({ ...f.request, resume })
  assert.equal((await ended(next)).state, "succeeded")
  assert.equal(f.fx.session(next, selection), resume)
  assert.equal(fxResult(next, { ...selection, model: "foreign-model" }).state, "unknown_or_interrupted")
  const job = JSON.parse(readFileSync(next.output + ".job.json", "utf8"))
  writeFileSync(join(job.fxHome, "settings.json"), JSON.stringify({ permission: { "*": "allow" } }))
  assert.throws(() => f.fx.start({ ...f.request, resume }), /configuration changed/)

})

for (const behavior of ["hold", "oversized", "early-json"] as const) {
  test(`FX ${behavior} cannot turn an unfinished run into success`, async t => {
    const f = fixture(t, behavior, behavior === "oversized" ? 5000 : behavior === "early-json" ? 1000 : 200), run = f.fx.start(f.request)
    const result = await ended(run)
    assert.equal(result.state, behavior === "oversized" ? "failed" : "timed_out")
    const receipt = JSON.parse(readReceipt(run)!)
    assert.equal(receipt.reason, behavior === "oversized" ? "oversized" : "deadline")
    assert.ok(Buffer.byteLength(receipt.stdout) <= 1_048_576)
    if (behavior === "early-json") assert.equal(JSON.parse(receipt.stdout).exit_code, 0)
  })
}

test("a mismatched FX native session remains unknown and retains the shared worktree lease", async t => {
  const f = fixture(t, "mismatch"), policy: ExecutionPlan = { kind: "leaf", target: { executor: "fx", selection } }
  const bridge = makeHybridBridge(piAdapter(unusedApi()), undefined, () => policy, f.fx)
  const scope = { base_revision: f.repo.base, writable_paths: ["README"], acceptance_proof: "fixture proof", attempt_limit: 2, stop_on: "scope expansion" }
  const admitted = await bridge.start(f.repo.cwd, "fixture", "worker", scope, "task")
  const path = join(f.repo.directory, admitted.session_id + ".json")
  const session = decodeSession(JSON.parse(readFileSync(path, "utf8")), f.repo.cwd, admitted.session_id)
  assert.equal(session.execution.kind, "process")
  if (session.execution.kind !== "process") throw new Error("missing process")
  assert.equal((await ended(session.execution.run)).state, "unknown_or_interrupted")
  assert.equal((await bridge.status(f.repo.cwd, admitted.session_id)).state, "unknown_or_interrupted")
  await assert.rejects(() => bridge.start(f.repo.cwd, "duplicate", "worker", scope, "task"), /active worker/)
  const wire = encodeSession(session)
  assert.equal(wire.schema_version, 3)
  assert.throws(() => decodeSession({ ...wire, schema_version: 2 }, f.repo.cwd, admitted.session_id), /require session schema 3/)
  const bad = structuredClone(wire)
  if (bad.execution.kind !== "process" || bad.execution.executor !== "fx") throw new Error("missing FX")
  const invalid = { ...bad, execution: { ...bad.execution, selection: { ...bad.execution.selection, runtimeVersion: "unknown" } } }
  assert.throws(() => decodeSession(invalid, f.repo.cwd, admitted.session_id), /Invalid persisted FX version/)
  assert.equal(git(f.repo.cwd, "status", "--porcelain"), "")
})

test("FX cancellation rejects stale process identity and mismatched run ownership before signaling", async t => {
  const f = fixture(t, "hold"), run = f.fx.start(f.request)
  await ready(run.output + ".native.json")
  assert.equal(f.fx.cancel({ ...run, proc_start: "stale-process" }), false)
  assert.equal(f.fx.cancel({ ...run, output: run.output + ".foreign" }), false)
  assert.equal(f.fx.cancel(run), true)
  assert.equal((await ended(run)).state, "cancelled")
})

const recoveryScope = (f: ReturnType<typeof fixture>) => ({ base_revision: f.repo.base, writable_paths: ["README"], acceptance_proof: "fixture proof", attempt_limit: 2, stop_on: "scope expansion" })
async function settledStatus(bridge: ReturnType<typeof makeHybridBridge>, cwd: string, id: string) {
  const deadline = Date.now() + 10000
  while (Date.now() < deadline) {
    const status = await bridge.status(cwd, id)
    if (status.state !== "running") return status
    await new Promise<void>(resolve => setTimeout(resolve, 50))
  }
  throw new Error("FX worker did not settle")
}
function currentRun(f: ReturnType<typeof fixture>, id: string): CommandRun {
  const session = decodeSession(JSON.parse(readFileSync(join(f.repo.directory, id + ".json"), "utf8")), f.repo.cwd, id)
  if (session.execution.kind !== "process") throw new Error("missing process")
  return session.execution.run
}

test("an FX run stopped at its wall deadline reports timed_out with its budget and resumes the same native session", async t => {
  const f = fixture(t, "hold-once", 1000), policy: ExecutionPlan = { kind: "leaf", target: { executor: "fx", selection } }
  const bridge = makeHybridBridge(piAdapter(unusedApi()), undefined, () => policy, f.fx)
  const admitted = await bridge.start(f.repo.cwd, "fixture", "worker", recoveryScope(f), "task")
  assert.equal(admitted.run_deadline_ms, 1000)
  assert.equal(admitted.run_step_limit, FX_DEFAULT_MAX_STEPS)
  const stopped = await settledStatus(bridge, f.repo.cwd, admitted.session_id)
  assert.equal(stopped.state, "timed_out")
  assert.equal(stopped.run_deadline_ms, 1000)
  assert.equal(stopped.run_step_limit, FX_DEFAULT_MAX_STEPS)
  assert.equal((await bridge.resume(f.repo.cwd, admitted.session_id, "continue")).status, "admitted")
  const job = JSON.parse(readFileSync(currentRun(f, admitted.session_id).output + ".job.json", "utf8"))
  assert.deepEqual(job.args.slice(job.args.indexOf("--resume"), job.args.indexOf("--resume") + 2), ["--resume", "native-fixture"])
  assert.equal((await settledStatus(bridge, f.repo.cwd, admitted.session_id)).state, "succeeded")
})

test("FX production budgets default to the Pi worker deadline and honor admitted per-job overrides", async t => {
  assert.equal(FX_DEFAULT_WALL_MS, PI_RUN_DEADLINE_MS)
  assert.equal(FX_DEFAULT_WALL_MS, 14_400_000)
  assert.equal(FX_MAX_WALL_MS, PI_RUN_DEADLINE_MS)
  assert.ok(FX_DEFAULT_MAX_STEPS > 20)
  assert.ok(FX_MAX_STEPS >= FX_DEFAULT_MAX_STEPS)
  const defaults = fixture(t, "success", null), run = defaults.fx.start(defaults.request)
  assert.equal((await ended(run)).state, "succeeded")
  assert.deepEqual(fxBudget(run), { run_deadline_ms: FX_DEFAULT_WALL_MS, run_step_limit: FX_DEFAULT_MAX_STEPS })
  const job = JSON.parse(readFileSync(run.output + ".job.json", "utf8"))
  assert.equal(job.maxSteps, FX_DEFAULT_MAX_STEPS)
  assert.equal(job.env.FX_MAX_AGENT_STEPS, String(FX_DEFAULT_MAX_STEPS))
  assert.equal(job.args[job.args.indexOf("--config") + 1], "max_agent_steps=" + FX_DEFAULT_MAX_STEPS)
  assert.equal(JSON.parse(readFileSync(join(job.fxHome, "settings.json"), "utf8")).max_agent_steps, FX_DEFAULT_MAX_STEPS)
  const override = fixture(t, "success", 1234, 7), overRun = override.fx.start(override.request)
  assert.equal((await ended(overRun)).state, "succeeded")
  assert.deepEqual(fxBudget(overRun), { run_deadline_ms: 1234, run_step_limit: 7 })
  const overJob = JSON.parse(readFileSync(overRun.output + ".job.json", "utf8"))
  assert.equal(overJob.maxSteps, 7)
  assert.equal(overJob.env.FX_MAX_AGENT_STEPS, "7")
  assert.equal(overJob.args[overJob.args.indexOf("--config") + 1], "max_agent_steps=7")
  assert.equal(JSON.parse(readFileSync(join(overJob.fxHome, "settings.json"), "utf8")).max_agent_steps, 7)
  const perJob = fixture(t, "success", null)
  const first = await ended(perJob.fx.start({ ...perJob.request, deadlineAt: Date.now() + 60_000, budget: { wallMs: 4321, maxSteps: 11 } }))
  assert.equal(first.state, "succeeded")
  const resumed = perJob.fx.start({ ...perJob.request, resume: first.result!.sessionId! })
  assert.equal((await ended(resumed)).state, "succeeded")
  assert.deepEqual(fxBudget(resumed), { run_deadline_ms: FX_DEFAULT_WALL_MS, run_step_limit: 11 })
  const resumedJob = JSON.parse(readFileSync(resumed.output + ".job.json", "utf8"))
  assert.equal(resumedJob.maxSteps, 11)
  assert.equal(resumedJob.env.FX_MAX_AGENT_STEPS, "11")
  assert.equal(JSON.parse(readFileSync(join(resumedJob.fxHome, "settings.json"), "utf8")).max_agent_steps, 11)
  assert.throws(() => perJob.fx.start({ ...perJob.request, resume: first.result!.sessionId!, budget: { maxSteps: 12 } }), /configuration changed/)
  const sha = createHash("sha256").update(readFileSync(defaults.binary)).digest("hex")
  const base = { transport: "cli" as const, shell: "/bin/sh", binary: defaults.binary, binarySha256: sha, home: defaults.scratch.path, provider: "fixture", connection: {} }
  for (const invalid of [{ wallMs: FX_MAX_WALL_MS + 1 }, { maxSteps: FX_MAX_STEPS + 1 }, { wallMs: 0 }, { maxSteps: 0 }])
    assert.throws(() => makeFxAdapter({ ...base, ...invalid }), /Invalid FX (wall|step) budget/)
  assert.throws(() => defaults.fx.start({ ...defaults.request, budget: { wallMs: FX_MAX_WALL_MS + 1 } }), /Invalid FX wall budget/)
  assert.throws(() => defaults.fx.start({ ...defaults.request, budget: { maxSteps: FX_MAX_STEPS + 1 } }), /Invalid FX step budget/)
})

test("a verified FX cancellation resumes the same native session without replaying the attempt budget", async t => {
  const f = fixture(t, "hold-once"), policy: ExecutionPlan = { kind: "leaf", target: { executor: "fx", selection } }
  const bridge = makeHybridBridge(piAdapter(unusedApi()), undefined, () => policy, f.fx)
  const admitted = await bridge.start(f.repo.cwd, "fixture", "worker", recoveryScope(f), "task")
  await sessionBound(f, admitted.session_id)
  assert.equal((await bridge.cancel(f.repo.cwd, admitted.session_id)).interrupted, true)
  assert.equal((await settledStatus(bridge, f.repo.cwd, admitted.session_id)).state, "cancelled")
  assert.equal((await bridge.resume(f.repo.cwd, admitted.session_id, "continue")).status, "admitted")
  assert.equal((await settledStatus(bridge, f.repo.cwd, admitted.session_id)).state, "succeeded")
  await assert.rejects(() => bridge.resume(f.repo.cwd, admitted.session_id, "again"), /attempt limit/)
})

test("moving new admissions off FX still steers and resumes an admitted FX session", async t => {
  const f = fixture(t, "hold-once"), policy: ExecutionPlan = { kind: "leaf", target: { executor: "fx", selection } }
  const admitted = await makeHybridBridge(piAdapter(unusedApi()), undefined, () => policy, f.fx).start(f.repo.cwd, "fixture", "worker", recoveryScope(f), "task")
  await sessionBound(f, admitted.session_id)
  writeFileSync(runtime.config, JSON.stringify(FX_OFF))
  t.after(() => writeFileSync(runtime.config, JSON.stringify(ALL_HARNESSES)))
  const off = makeHybridBridge(piAdapter(unusedApi()), undefined, () => policy, f.fx, FX_OFF)
  assert.equal((await off.steer(f.repo.cwd, admitted.session_id, "same scope")).status, "steered")
  assert.equal((await settledStatus(off, f.repo.cwd, admitted.session_id)).state, "succeeded")
  assert.equal((await off.resume(f.repo.cwd, admitted.session_id, "same-scope correction")).status, "admitted")
  assert.equal((await settledStatus(off, f.repo.cwd, admitted.session_id)).state, "succeeded")
  const job = JSON.parse(readFileSync(currentRun(f, admitted.session_id).output + ".job.json", "utf8"))
  assert.deepEqual(job.args.slice(job.args.indexOf("--resume"), job.args.indexOf("--resume") + 2), ["--resume", "native-fixture"])
  const fresh = fixture(t)
  await assert.rejects(() => off.start(fresh.repo.cwd, "new work", "worker", recoveryScope(fresh), "task"), /No enabled routes for this tier/)
})

test("an FX run without a verified termination receipt cannot be resumed", async t => {
  const f = fixture(t, "mismatch"), policy: ExecutionPlan = { kind: "leaf", target: { executor: "fx", selection } }
  const bridge = makeHybridBridge(piAdapter(unusedApi()), undefined, () => policy, f.fx)
  const admitted = await bridge.start(f.repo.cwd, "fixture", "worker", recoveryScope(f), "task")
  await ended(currentRun(f, admitted.session_id))
  await assert.rejects(() => bridge.resume(f.repo.cwd, admitted.session_id, "continue"), /not known complete/)
})

async function sessionBound(f: ReturnType<typeof fixture>, id: string): Promise<void> {
  const run = currentRun(f, id)
  for (const deadline = Date.now() + 10000; !f.fx.session(run, selection); await new Promise(resolve => setTimeout(resolve, 25)))
    if (Date.now() > deadline) throw new Error("FX did not record its native session identity")
}

async function ready(path: string): Promise<void> {
  if (existsSync(path)) return
  await new Promise<void>((resolve, reject) => {
    const watcher = watch(dirname(path), () => { if (existsSync(path)) { clearTimeout(timer); watcher.close(); resolve() } })
    const timer = setTimeout(() => { watcher.close(); reject(new Error("supervisor did not publish process identity")) }, 5000)
    watcher.once("error", error => { clearTimeout(timer); watcher.close(); reject(error) })
    if (existsSync(path)) { clearTimeout(timer); watcher.close(); resolve() }
  })
}

test("missing optional FX composition refuses control before changing attempts or history", async t => {
  const f = fixture(t), policy: ExecutionPlan = { kind: "leaf", target: { executor: "fx", selection } }
  const bridge = makeHybridBridge(piAdapter(unusedApi()), undefined, () => policy, f.fx)
  const scope = { base_revision: f.repo.base, writable_paths: ["README"], acceptance_proof: "fixture proof", attempt_limit: 2, stop_on: "scope expansion" }
  const admitted = await bridge.start(f.repo.cwd, "fixture", "worker", scope, "task")
  const path = join(f.repo.directory, admitted.session_id + ".json")
  const session = decodeSession(JSON.parse(readFileSync(path, "utf8")), f.repo.cwd, admitted.session_id)
  if (session.execution.kind !== "process") throw new Error("missing process")
  assert.equal((await ended(session.execution.run)).state, "succeeded")
  await bridge.status(f.repo.cwd, admitted.session_id)
  const before = readFileSync(path, "utf8")
  const withoutFx = makeHybridBridge(piAdapter(unusedApi()), undefined, () => policy)
  await assert.rejects(() => withoutFx.resume(f.repo.cwd, admitted.session_id, "same scope"), /FX adapter unavailable/)
  assert.equal(readFileSync(path, "utf8"), before)
  await assert.rejects(() => withoutFx.cancel(f.repo.cwd, admitted.session_id), /FX adapter unavailable/)
  assert.equal(readFileSync(path, "utf8"), before)
})

for (const behavior of ["malformed", "empty"] as const) {
  test(`FX exit zero with ${behavior} final evidence remains unknown`, async t => {
    const f = fixture(t, behavior), run = f.fx.start(f.request)
    assert.equal((await ended(run)).state, "unknown_or_interrupted")
  })
}

function envProbeFixture(t: TestContext, configure?: (scratch: Scratch) => Partial<Parameters<typeof makeFxAdapter>[0]>) {
  const scratch = new Scratch()
  t.after(() => scratch.close())
  const repo = scratch.repo(), binary = join(scratch.path, "fake-fx")
  const source = `#!${process.execPath}
const fs=require('node:fs'),p=require('node:path');
if(process.argv.includes('--version')){console.log('0.0.21');process.exit(0)}
const id='native-fixture',dir=p.join(process.env.FX_HOME,'sessions/v2',id);
fs.mkdirSync(p.join(process.env.FX_HOME,'sessions/v2/.tmp'),{recursive:true});fs.writeFileSync(p.join(process.env.FX_HOME,'sessions/v2/index.jsonl'),'');fs.mkdirSync(dir,{recursive:true});fs.writeFileSync(p.join(dir,'log.jsonl'),JSON.stringify({v:1,kind:'session_created',id,workspace:process.cwd(),role:'root'})+'\\n');
fs.writeFileSync(p.join(process.env.FX_HOME,'probe.json'),JSON.stringify({path:process.env.PATH,secret:process.env.PILOT_TEST_SECRET??null,scoped:process.env.USR_SCOPED_WORKER??null}));
console.log(JSON.stringify({exit_code:0,model:'fixture-model',session_id:id,final_output:'PROOF fixture\\nACCEPTANCE: met',usage:{input_tokens:1,output_tokens:1}}));
`
  writeFileSync(binary, source, { mode: 0o755 })
  const fx = makeFxAdapter({ transport: "cli", shell: "/bin/sh", binary, binarySha256: createHash("sha256").update(source).digest("hex"), home: scratch.path, provider: "fixture", connection: {}, wallMs: 5000, ...configure?.(scratch) })
  const request = { directory: repo.cwd, logDirectory: repo.directory, prompt: "fixture task", selection, access: { kind: "write" as const } }
  mkdirSync(repo.directory, { recursive: true })
  return { scratch, repo, fx, request }
}

test("FX secret env files reach only the child environment and never the job record", async t => {
  let secret = ""
  const f = envProbeFixture(t, scratch => {
    secret = join(scratch.path, "token.txt")
    writeFileSync(secret, "s3cr3t-value\n", { mode: 0o600 })
    return { secretEnvFiles: { PILOT_TEST_SECRET: secret } }
  })
  const run = f.fx.start(f.request)
  const jobPath = run.output + ".job.json"
  const recorded = readFileSync(jobPath, "utf8")
  assert.ok(!recorded.includes("s3cr3t-value"), "job record must not serialize the secret")
  assert.ok(recorded.includes(secret))
  assert.equal((await ended(run)).state, "succeeded")
  const job = JSON.parse(recorded)
  const probe = JSON.parse(readFileSync(join(job.fxHome, "probe.json"), "utf8"))
  assert.equal(probe.secret, "s3cr3t-value")
})

test("FX secret env file failure produces a failed run, not a hung admission", async t => {
  const f = envProbeFixture(t, scratch => ({ secretEnvFiles: { PILOT_TEST_SECRET: join(scratch.path, "absent.txt") } }))
  const run = f.fx.start(f.request)
  const result = await ended(run)
  assert.equal(result.state, "failed")
  assert.match(String(result.stderr ?? "") + JSON.stringify(result.result ?? {}), /absent|ENOENT|spawn/i)
})

test("FX pathEnv provisions the child toolchain PATH", async t => {
  const f = envProbeFixture(t, () => ({ pathEnv: "/opt/toolchain/bin:/usr/bin:/bin" }))
  const run = f.fx.start(f.request)
  assert.equal((await ended(run)).state, "succeeded")
  const job = JSON.parse(readFileSync(run.output + ".job.json", "utf8"))
  const probe = JSON.parse(readFileSync(join(job.fxHome, "probe.json"), "utf8"))
  assert.equal(probe.path, "/opt/toolchain/bin:/usr/bin:/bin")
  assert.equal(probe.secret, null)
})

test("FX workers carry the scoped-worker marker so coordinator-only hooks stay suppressed", async t => {
  const f = envProbeFixture(t)
  const run = f.fx.start(f.request)
  assert.equal((await ended(run)).state, "succeeded")
  const job = JSON.parse(readFileSync(run.output + ".job.json", "utf8"))
  assert.equal(JSON.parse(readFileSync(join(job.fxHome, "probe.json"), "utf8")).scoped, "1")
})

test("FX reserved env names are refused for secrets and extra environment", t => {
  const scratch = new Scratch()
  t.after(() => scratch.close())
  const binary = join(scratch.path, "fake-fx")
  writeFileSync(binary, "#!/bin/true\n", { mode: 0o755 })
  const sha = createHash("sha256").update(readFileSync(binary)).digest("hex")
  const base = { transport: "cli" as const, shell: "/bin/sh", binary, binarySha256: sha, home: scratch.path, provider: "fixture", connection: {} }
  for (const name of ["FX_PROVIDER", "FX_PERMISSION_MODE", "LD_PRELOAD", "DYLD_INSERT_LIBRARIES", "GIT_DIR", "BASH_ENV", "PYTHONPATH", "NODE_OPTIONS", "HOME", "USR_SCOPED_WORKER", "lowercase"]) {
    assert.throws(() => makeFxAdapter({ ...base, secretEnvFiles: { [name]: "/tmp/x" } }), /Invalid FX secret env/, name)
    assert.throws(() => makeFxAdapter({ ...base, extraEnv: { [name]: "x" } }), /Invalid FX extra env/, name)
  }
  assert.doesNotThrow(() => makeFxAdapter({ ...base, secretEnvFiles: { PILOT_TOKEN: "/tmp/x" }, extraEnv: { CARGO_HOME: "/tmp/cargo" } }))
})

test("FX auth files seed a fresh profile home and survive resume", async t => {
  let credential = ""
  const f = envProbeFixture(t, scratch => {
    credential = join(scratch.path, "cred.json")
    writeFileSync(credential, JSON.stringify({ token: "auth-fixture" }), { mode: 0o600 })
    return { authFiles: [credential], connection: null }
  })
  const run = f.fx.start(f.request)
  const first = await ended(run)
  assert.equal(first.state, "succeeded")
  const job = JSON.parse(readFileSync(run.output + ".job.json", "utf8"))
  const seeded = join(job.fxHome, "cred.json")
  assert.equal(readFileSync(seeded, "utf8"), JSON.stringify({ token: "auth-fixture" }))
  assert.equal(statSync(seeded).mode & 0o777, 0o600)
  const settings = JSON.parse(readFileSync(join(job.fxHome, "settings.json"), "utf8"))
  assert.equal(settings.providers, undefined)
  assert.equal(settings.provider, "fixture")
  writeFileSync(seeded, JSON.stringify({ token: "refreshed" }))
  const next = f.fx.start({ ...f.request, resume: first.result!.sessionId! })
  assert.equal((await ended(next)).state, "succeeded")
  const nextJob = JSON.parse(readFileSync(next.output + ".job.json", "utf8"))
  assert.equal(nextJob.fxHome, job.fxHome)
  assert.equal(readFileSync(join(nextJob.fxHome, "cred.json"), "utf8"), JSON.stringify({ token: "refreshed" }))
})

test("FX qualification pin matches the installer build pin", () => {
  const release = JSON.parse(readFileSync(new URL("../experiment/fx/pin.json", import.meta.url), "utf8"))
  const build = JSON.parse(readFileSync(new URL("../../sync/build.pin.json", import.meta.url), "utf8")).tools.fx
  const targets = {
    "darwin-arm64": "aarch64-apple-darwin",
    "linux-arm64": "aarch64-unknown-linux-musl",
    "linux-x64": "x86_64-unknown-linux-musl",
  } as const
  assert.equal(build.repository, "laputa-systems/fx")
  assert.equal(release.tag, build.tag)
  assert.match(release.tag, /^release-[0-9a-f]{40}$/)
  assert.match(release.source_revision, /^[0-9a-f]{40}$/)
  assert.equal(release.tag, "release-" + release.source_revision)
  assert.deepEqual(Object.keys(release.targets).sort(), Object.keys(targets).sort())
  for (const [target, triple] of Object.entries(targets)) {
    const asset = build.assets[triple]
    assert.ok(asset, "build.pin.json lacks " + triple)
    assert.equal(release.targets[target].asset, asset.name, target)
    assert.equal(release.targets[target].asset, `fx-${release.version}-${triple}.tar.xz`, target)
    assert.equal(release.targets[target].sha256, asset.sha256, target)
    assert.match(release.targets[target].binary_sha256, /^[0-9a-f]{64}$/, target)
  }
  assert.equal(release.targets["darwin-arm64"].shell, "/bin/sh")
  assert.equal(release.targets["linux-arm64"].shell, "/bin/bash")
  assert.equal(release.targets["linux-x64"].shell, "/bin/bash")
  assert.equal(release.version, FX_WORKER_RUNTIME_VERSION)
  assert.deepEqual(FX_WORKER_TARGETS, Object.fromEntries(Object.entries(release.targets).map(([target, fields]) => {
    const entry = fields as { binary_sha256: string; shell: string }
    return [target, { binarySha256: entry.binary_sha256, shell: entry.shell }]
  })))
  assert.deepEqual(FX_TIER_MODELS.worker, {
    provider: "opencode-go", model: "deepseek-v4.1-flash", effort: "high", runtimeVersion: FX_WORKER_RUNTIME_VERSION,
  })
})

test("FX live pilot verdict distinguishes passed, blocked and failed", () => {
  const okTask = { state: "succeeded", checks: true }
  const contOk = { attempted: true, accepted: true, identity: true, checks: true, nativeSession: true }
  const tasks = ["scout", "fix", "multi"].map(key => ({ key, ...okTask }))
  assert.equal(pilotVerdict({ tasks, continuation: contOk }), "passed")
  assert.equal(pilotVerdict({ tasks: tasks.slice(0, 2), continuation: contOk }), "blocked")
  assert.equal(pilotVerdict({ tasks: [{ key: "scout", state: "succeeded", checks: false }, ...tasks.slice(1)], continuation: contOk }), "failed")
  assert.equal(pilotVerdict({ tasks: [{ key: "scout", state: "failed", block: "quota" }, ...tasks.slice(1)], continuation: { attempted: false, nativeSession: false } }), "blocked")
  assert.equal(pilotVerdict({ tasks: [{ key: "scout", state: "failed" }, ...tasks.slice(1)], continuation: contOk }), "failed")
  assert.equal(pilotVerdict({ tasks, continuation: { attempted: true, accepted: true, identity: false, checks: true, nativeSession: true } }), "failed")
  assert.equal(pilotVerdict({ tasks, continuation: { attempted: true, accepted: true, identity: true, checks: false, nativeSession: true } }), "failed")
  assert.equal(pilotVerdict({ tasks, continuation: { attempted: true, accepted: false, nativeSession: true } }), "failed")
  assert.equal(pilotVerdict({ tasks, continuation: { attempted: false, nativeSession: false, reason: "no-native-session" } }), "blocked")
  assert.equal(pilotVerdict({ tasks: tasks.map(t => ({ ...t, block: "quota" as const })), continuation: { attempted: false, nativeSession: false } }), "blocked")
  assert.equal(pilotVerdict({ tasks: tasks.map(t => ({ ...t, backend: "codex" })), continuation: contOk }), "blocked")
  assert.equal(pilotVerdict({ tasks: [{ key: "scout", state: "succeeded", checks: true, backend: "pi" }, ...tasks.slice(1)], continuation: contOk }), "blocked")
})

test("FX live pilot provider classification separates quota, auth and transient stalls", () => {
  assert.equal(classifyProbeResponse(429, '{"type":"GoUsageLimitError","message":"usage limit reached (monthly, resets in 14d)"}'), "quota")
  assert.equal(classifyProbeResponse(429, '{"error":"slow down"}'), "rate-limited")
  assert.equal(classifyProbeResponse(401, "unauthorized"), "auth")
  assert.equal(classifyProbeResponse(200, "{}"), "ok")
  assert.equal(classifyProbeResponse(500, "boom"), "unknown")
  const base = { state: "failed", lastText: "", elapsedMs: 900_000, wallMs: 900_000, stderrTail: "[notice] Rate limited · retrying" }
  assert.equal(classifyJobBlock({ ...base, probe: "quota" }), "quota")
  assert.equal(classifyJobBlock({ ...base, probe: null, stderrTail: "MissingCredentials: run fx login codex" }), "auth")
  assert.equal(classifyJobBlock({ ...base, probe: "rate-limited" }), "provider-stall")
  assert.equal(classifyJobBlock({ ...base, probe: null, elapsedMs: 30_000 }), null)
  assert.equal(classifyJobBlock({ ...base, state: "succeeded", probe: "quota" }), null)
})

test("FX live pilot task evidence rejects citation-shaped and rename-incomplete results", () => {
  assert.equal(scoutFindingOk("The bug is python/ledger.py line 7: the debit branch adds instead of subtracting."), true)
  assert.equal(scoutFindingOk("python/ledger.py:999 — the ledger is correct; there is no debit bug."), false)
  assert.equal(scoutFindingOk("ts/ledger.mjs line 5 has the debit bug"), false)
  assert.equal(scoutFindingOk("python/ledger.py line 7 looks wrong"), false)
  const good = {
    python: "def settled_balance(entries):\n    balance -= entry['amount']\n",
    ts: "export function settled_balance(entries) {\n  balance -= entry.amount\n}\n",
    rust: "pub fn settled_balance(entries: &[(bool, i64)]) -> i64 { 0 }\n",
    "python-report": "from ledger import summarize\n",
    "python-test": "from ledger import settled_balance, summarize\n",
    "ts-check": "import { settled_balance } from './ledger.mjs'\n",
  }
  assert.equal(renameEvidenceOk(good), null)
  assert.match(String(renameEvidenceOk({ ...good, ts: good.ts.replaceAll("settled_balance", "balanceAfter") })), /old name/)
  assert.match(String(renameEvidenceOk({ ...good, rust: good.rust.replace("settled_balance", "balance_after") })), /old name/)
  assert.match(String(renameEvidenceOk({ ...good, "python-test": "from ledger import balance_after\n" })), /old name/)
  assert.match(String(renameEvidenceOk({ ...good, "ts-check": "import { summarize } from './ledger.mjs'\n" })), /lacks settled_balance/)
})

test("FX provider exhaustion surfaces promptly as a quota-classified failure", async t => {
  for (const behavior of ["exhaust", "quotafail"] as const) {
    const f = fixture(t, behavior, 20000), run = f.fx.start(f.request)
    const result = await ended(run)
    assert.equal(result.state, "failed")
    assert.match(String(result.result!.error), /quota exhaustion/)
    const receipt = JSON.parse(readReceipt(run)!)
    assert.equal(receipt.reason, "exhausted")
    if (behavior === "quotafail") {
      assert.equal(receipt.quota_resets_at, null)
      assert.doesNotMatch(String(result.result!.error), /resets at/)
    } else {
      const wait = Date.parse(receipt.quota_resets_at) - Date.now()
      assert.ok(wait > 999_900_000 && wait <= 999_999_000, String(wait))
      assert.ok(String(result.result!.error).endsWith("resets at " + receipt.quota_resets_at))
    }
  }
})

test("a resumed FX session is not stopped for a quota failure of its earlier run", () => {
  const root = fileURLToPath(new URL("../../../", import.meta.url))
  const triple = process.platform === "darwin" && process.arch === "arm64" ? "aarch64-apple-darwin"
    : process.platform === "linux" && process.arch === "x64" ? "x86_64-unknown-linux-musl"
    : process.platform === "linux" && process.arch === "arm64" ? "aarch64-unknown-linux-musl" : ""
  assert.notEqual(triple, "", "unsupported test host for the XSH supervisor test")
  const cache = process.env.SYNC_XSH_CACHE ?? join(process.env.XDG_CACHE_HOME ?? join(homedir(), ".cache"), "usr-xsh")
  const result = spawnSync("sh", [join(root, "bootstrap/xsh-run"), triple, join(root, "bootstrap/xsh-runtime.lock"),
    join(root, "tools/subagent-bridge/test/fx_supervision_test.xsh")], {
    encoding: "utf8", timeout: 15000,
    env: { ...process.env, TMPDIR: process.env.TMPDIR ?? "/tmp",
      XSH_MODULE_PATH: join(root, "tools/subagent-bridge/src") + ":" + join(root, "tools/policy"), SYNC_XSH_CACHE: cache },
  })
  assert.equal(result.status, 0, result.stderr)
})

test("a provider retry hint inside the job bound does not count as exhaustion", async t => {
  const f = fixture(t, "smallretry", 6000), run = f.fx.start(f.request)
  const result = await ended(run)
  assert.equal(result.state, "timed_out")
  assert.equal(JSON.parse(readReceipt(run)!).reason, "deadline")
})

const FX_LADDER: FxFallbackPlan = {
  kind: "fx-fallback",
  fx: selection,
  codex: { model: "gpt-6.1-terra", effort: "high" },
  pi: [{ providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "high" }],
}

function commandLane(available = true) {
  const launches: unknown[] = []
  return {
    launches,
    runner: {
      available: () => available,
      start: (request: { selection: { model: string; effort: string } }) => {
        launches.push(request.selection)
        return { pid: 4242, output: "codex-out", errors: "codex-err", started_at: "2026-11-15T00:00:00Z" }
      },
      status: () => ({ state: "succeeded" as const, result: { subtype: "success" as const, sessionId: "codex-session", finalText: "PROOF\nACCEPTANCE: met" }, stderr: null }),
      cancel: () => true,
      session: () => "codex-session",
    },
  }
}

function codexLane(available = false) {
  const launches: unknown[] = []
  return {
    launches,
    runner: {
      available: () => available,
      start: (request: { selection: { model: string; effort: string } }) => {
        launches.push(request.selection)
        return { pid: 4343, output: "codex-out", errors: "codex-err", started_at: "2026-11-15T00:00:00Z" }
      },
      status: () => ({ state: "succeeded" as const, result: { subtype: "success" as const, sessionId: "codex-session", finalText: "PROOF\nACCEPTANCE: met" }, stderr: null }),
      cancel: () => true,
      session: () => "codex-session",
    },
  }
}

async function settle(bridge: ReturnType<typeof makeHybridBridge>, cwd: string, id: string, ms = 30000) {
  const deadline = Date.now() + ms
  for (;;) {
    const status = await bridge.status(cwd, id)
    if (status.state !== "running" && status.state !== "queued") return status
    if (Date.now() > deadline) throw new Error("session did not settle")
    await new Promise(resolve => setTimeout(resolve, 200))
  }
}

function ladderScope(f: ReturnType<typeof fixture>) {
  return { base_revision: f.repo.base, writable_paths: ["README"], acceptance_proof: "fixture proof", attempt_limit: 2, stop_on: "scope expansion" }
}

test("FX quota exhaustion advances exactly once to Codex on a clean worktree", async t => {
  const f = fixture(t, "exhaust", 20000)
  const cmd = commandLane()
  const bridge = makeHybridBridge(piAdapter(unusedApi()), cmd.runner, () => FX_LADDER, f.fx)
  const admitted = await bridge.start(f.repo.cwd, "fx-fallback", "worker", ladderScope(f), "task")
  const status = await settle(bridge, f.repo.cwd, admitted.session_id)
  assert.equal(status.backend, "codex")
  assert.equal(status.state, "succeeded")
  assert.match(status.fallback_reason ?? "", /FX provider\/model exhausted/)
  assert.equal(cmd.launches.length, 1)
  const session = decodeSession(JSON.parse(readFileSync(join(f.repo.directory, admitted.session_id + ".json"), "utf8")), f.repo.cwd, admitted.session_id)
  assert.equal(session.plan.kind, "fx-fallback")
  assert.equal(encodeSession(session).schema_version, 3)
  await bridge.status(f.repo.cwd, admitted.session_id)
  assert.equal(cmd.launches.length, 1)
})

test("FX exhaustion advances to Codex when it is approved", async t => {
  const f = fixture(t, "exhaust", 20000)
  const codex = codexLane(true)
  const bridge = makeHybridBridge(piAdapter(unusedApi()), codex.runner, () => FX_LADDER, f.fx)
  const admitted = await bridge.start(f.repo.cwd, "fx-fallback", "worker", ladderScope(f), "task")
  const status = await settle(bridge, f.repo.cwd, admitted.session_id)
  assert.equal(status.backend, "codex")
  assert.equal(status.state, "succeeded")
  assert.equal(codex.launches.length, 1)
})

test("FX exhaustion skips a Codex route already recorded as exhausted", async t => {
  const f = fixture(t, "exhaust", 20000)
  const codex = codexLane(true)
  await new ExhaustionStore(stateDir(f.repo.cwd)).record({ executor: "codex", model: FX_LADDER.codex.model }, "quota exhausted")
  const bridge = makeHybridBridge(piAdapter(unusedApi()), codex.runner, () => FX_LADDER, f.fx)
  const admitted = await bridge.start(f.repo.cwd, "fx-fallback", "worker", ladderScope(f), "task")
  const status = await settle(bridge, f.repo.cwd, admitted.session_id)
  assert.notEqual(status.backend, "codex")
  assert.match(status.state, /^blocked_/)
  assert.equal(codex.launches.length, 0)
})

test("FX exhaustion after edits blocks fallback instead of replaying partial work", async t => {
  const f = fixture(t, "exhaust", 20000)
  const codex = codexLane(true)
  const bridge = makeHybridBridge(piAdapter(unusedApi()), codex.runner, () => FX_LADDER, f.fx)
  const admitted = await bridge.start(f.repo.cwd, "fx-fallback", "worker", ladderScope(f), "task")
  writeFileSync(join(f.repo.cwd, "README"), "partial\n")
  const status = await settle(bridge, f.repo.cwd, admitted.session_id)
  assert.equal(status.state, "blocked_partial_work")
  assert.equal(codex.launches.length, 0)
})

test("FX exhaustion with every fallback lane unavailable ends blocked, never replayed", async t => {
  const f = fixture(t, "exhaust", 20000)
  const codex = codexLane(false)
  const bridge = makeHybridBridge(piAdapter(unusedApi()), codex.runner, () => FX_LADDER, f.fx)
  const admitted = await bridge.start(f.repo.cwd, "fx-fallback", "worker", ladderScope(f), "task")
  const status = await settle(bridge, f.repo.cwd, admitted.session_id)
  assert.match(status.state, /^blocked_/)
  assert.equal(codex.launches.length, 0)
})

test("an unavailable FX primary admits the next approved lane with a recorded reason", async t => {
  const f = fixture(t, "success")
  const cmd = commandLane()
  const foreign: FxSelection = { ...selection, provider: "other-provider" }
  const plan = { ...FX_LADDER, fx: foreign }
  const bridge = makeHybridBridge(piAdapter(unusedApi()), cmd.runner, () => plan, f.fx)
  const admitted = await bridge.start(f.repo.cwd, "fx-fallback", "worker", ladderScope(f), "task")
  assert.match(admitted.fallback_reason ?? "", /FX runtime\/provider unavailable/)
  const status = await settle(bridge, f.repo.cwd, admitted.session_id)
  assert.equal(status.backend, "codex")
  assert.equal(cmd.launches.length, 1)
})

const WORKER_PIN: FxSelection = { ...FX_TIER_MODELS.worker }

function terminalPi(launches: string[]) {
  const pin = { providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash-1214", variant: "high" }
  const port = {
    models: async () => [{ id: pin.id, providerID: pin.providerID, variants: ["off", "low", "high", "max"].map(id => ({ id })), enabled: true, status: "active" }],
    create: async (input: { model: { providerID: string; id: string } }) => {
      launches.push(input.model.providerID + "/" + input.model.id)
      return { id: "ses_terminal" }
    },
    prompt: async () => {},
    steer: async () => ({ delivered: true, deliveryStatus: "delivered" }),
    get: async ({ cwd }: { cwd?: string }) => ({ id: "ses_terminal", cwd: cwd ?? "", model: pin, outcome: "succeeded", error: null }),
    active: async () => [],
    inbox: async () => 0,
    messages: async () => ({ text: "PROOF fixture\nACCEPTANCE: met", error: null }),
    interrupt: async () => ({ interrupted: true }),
  }
  return piAdapter(port)
}

test("the production FX worker route is admitted after Codex is unavailable and before the terminal route", async t => {
  const f = fixture(t, "success", 5000, undefined, { pin: WORKER_PIN })
  const codex = codexLane(false)
  let gateCalls = 0
  const bridge = makeHybridBridge(piAdapter(unusedApi()), codex.runner, () => ROOT_PLANS.worker, f.fx, ALL_HARNESSES,
    { openRouter: async () => { gateCalls++; return "terminal route must not be reached" } })
  const admitted = await bridge.start(f.repo.cwd, "fx-route", "worker", ladderScope(f), "task")
  assert.equal(admitted.backend, "fx")
  assert.match(admitted.fallback_reason ?? "", /continued on FX/)
  const status = await settle(bridge, f.repo.cwd, admitted.session_id)
  assert.equal(status.backend, "fx")
  assert.equal(status.state, "succeeded")
  assert.equal(gateCalls, 0)
  assert.deepEqual(codex.launches, [])
})

test("a digest-mismatched FX worker binary is not admitted and does not substitute another model", async t => {
  const f = fixture(t, "success", 5000, undefined, { pin: WORKER_PIN, binarySha256: "0".repeat(64) })
  const codex = codexLane(false)
  let starts = 0
  const fx = { ...f.fx, start: (request: Parameters<typeof f.fx.start>[0]) => { starts++; return f.fx.start(request) } }
  const bridge = makeHybridBridge(piAdapter(unusedApi()), codex.runner, () => ROOT_PLANS.worker, fx, ALL_HARNESSES,
    { openRouter: async () => "test gate closed" })
  assert.equal(f.fx.available(WORKER_PIN), false)
  const check = await bridge.modelCheck(f.repo.cwd, "worker")
  assert.equal(check.fx?.available, false)
  await assert.rejects(bridge.start(f.repo.cwd, "fx-mismatch", "worker", ladderScope(f), "task"),
    /FX route is unavailable; terminal OpenRouter route also unavailable/)
  assert.equal(starts, 0)
  assert.deepEqual(codex.launches, [])
})

test("FX quota exhaustion in the production ladder records the route and advances to the terminal route once", async t => {
  const f = fixture(t, "exhaust", 20000, undefined, { pin: WORKER_PIN })
  const codex = codexLane(false)
  let starts = 0
  const fx = { ...f.fx, start: (request: Parameters<typeof f.fx.start>[0]) => { starts++; return f.fx.start(request) } }
  const launches: string[] = []
  let gateOpen = true
  const bridge = makeHybridBridge(terminalPi(launches), codex.runner, () => ROOT_PLANS.worker, fx, ALL_HARNESSES,
    { openRouter: async () => gateOpen ? null : "test gate closed" })
  const admitted = await bridge.start(f.repo.cwd, "fx-exhaust", "worker", ladderScope(f), "task")
  assert.equal(admitted.backend, "fx")
  const status = await settle(bridge, f.repo.cwd, admitted.session_id)
  assert.equal(status.backend, "pi")
  assert.equal(status.state, "succeeded")
  assert.match(status.fallback_reason ?? "", /FX provider\/model exhausted or unavailable; continued on the terminal OpenRouter route/)
  assert.deepEqual(launches, ["openrouter/deepseek/deepseek-v4.1-flash-1214"])
  assert.equal(starts, 1)
  const stored = JSON.parse(readFileSync(join(stateDir(f.repo.cwd), "exhaustion.json"), "utf8")) as { routes: Record<string, { reason: string; until: number }> }
  const spent = stored.routes["fx:opencode-go/deepseek-v4.1-flash"]
  assert.match(spent?.reason ?? "", /provider quota exhaustion/)
  assert.ok(spent!.until - Date.now() > 999_000_000, "the route is skipped until the reset FX reported")
  gateOpen = false
  const second = join(f.repo.root, ".work", "wt", "b")
  git(f.repo.root, "worktree", "add", "-qb", "lane-b", second)
  const base = git(second, "rev-parse", "HEAD")
  await assert.rejects(bridge.start(second, "fx-skip", "worker", { ...ladderScope(f), base_revision: base }, "task"),
    /FX route opencode-go\/deepseek-v4\.1-flash \(exhausted until .*terminal OpenRouter route also unavailable/)
  assert.equal(starts, 1)
  assert.equal(launches.length, 1)
})

test("FX OpenCode Go quota exhaustion continues on the FX Vercel Token Pass gateway", async t => {
  const f = fixture(t, "goquota", 20000, undefined, { pin: WORKER_PIN })
  const oldKey = process.env.VERCEL_TOKEN_PASS_API_KEY
  process.env.VERCEL_TOKEN_PASS_API_KEY = "fixture-token-pass-key"
  t.after(() => { if (oldKey === undefined) delete process.env.VERCEL_TOKEN_PASS_API_KEY; else process.env.VERCEL_TOKEN_PASS_API_KEY = oldKey })
  const switches = { ...ALL_HARNESSES, "vercel-token-pass": true }
  const bridge = makeHybridBridge(piAdapter(unusedApi()), codexLane(false).runner, undefined, f.fx, switches)
  const admitted = await bridge.start(f.repo.cwd, "fx-gateway", "worker", ladderScope(f), "task")
  assert.equal(admitted.backend, "fx")
  const status = await settle(bridge, f.repo.cwd, admitted.session_id)
  assert.equal(status.state, "succeeded")
  assert.match(status.fallback_reason ?? "", /continued on FX Vercel Token Pass/)
  const session = decodeSession(JSON.parse(readFileSync(join(f.repo.directory, admitted.session_id + ".json"), "utf8")), f.repo.cwd, admitted.session_id)
  if (session.plan.kind !== "fx-fallback") throw new Error("expected an fx-fallback plan")
  assert.equal(session.plan.fxGateway?.provider, "gateway")
  const jobs = readdirSync(f.repo.directory).filter(name => name.endsWith(".job.json"))
    .map(name => JSON.parse(readFileSync(join(f.repo.directory, name), "utf8")))
  assert.equal(jobs.length, 2)
  const gatewayJob = jobs.find(job => job.selection.provider === "gateway")
  assert.ok(gatewayJob, "expected an FX gateway launch")
  const settings = JSON.parse(readFileSync(join(gatewayJob.fxHome, "settings.json"), "utf8"))
  assert.equal(settings.provider, "gateway")
  assert.equal("providers" in settings, false)
  const keyFile = gatewayJob.env_files?.AI_GATEWAY_API_KEY as string | undefined
  assert.ok(keyFile)
  assert.equal(readFileSync(keyFile, "utf8"), "fixture-token-pass-key")
  assert.equal(statSync(keyFile).mode & 0o777, 0o600)
  const stored = JSON.parse(readFileSync(join(stateDir(f.repo.cwd), "exhaustion.json"), "utf8")) as { routes: Record<string, unknown> }
  assert.ok(stored.routes["fx:opencode-go/deepseek-v4.1-flash"])
  assert.equal(stored.routes["fx:gateway/deepseek/deepseek-v4.1-flash-1214"], undefined)
})

function acpFixture(t: TestContext, behavior: string, wallMs = 5000, delegation?: { maxChildren: number; maxConcurrent: number }) {
  const scratch = new Scratch()
  t.after(() => scratch.close())
  const repo = scratch.repo(), binary = join(scratch.path, "fake-fx-acp")
  const source = `#!${process.execPath}
const fs=require('node:fs'),p=require('node:path');
if(process.argv.includes('--version')){console.log('0.0.21');process.exit(0)}
const mode=${JSON.stringify(behavior)},home=process.env.FX_HOME,args=process.argv.slice(2);
if(args[0]==='hook'){if(mode==='untrusted-hook'||process.cwd().startsWith(fs.realpathSync(home)))process.exit(1);fs.writeFileSync(p.join(home,'hooks-trust.json'),JSON.stringify({args,cwd:process.cwd()}));process.exit(0)}
const model=args[args.indexOf('--model')+1],effort=args[args.indexOf('--effort')+1];
const send=m=>process.stdout.write(JSON.stringify({jsonrpc:'2.0',...m})+'\\n');
let buf='',sid=null;
process.stdin.on('data',d=>{buf+=d;let i;while((i=buf.indexOf('\\n'))>=0){const line=buf.slice(0,i);buf=buf.slice(i+1);if(line.trim())handle(JSON.parse(line))}});
process.stdin.on('end',()=>process.exit(0));
function open(id){sid=id;const dir=p.join(home,'sessions/v2',id);fs.mkdirSync(dir,{recursive:true});if(!fs.existsSync(p.join(dir,'log.jsonl')))fs.writeFileSync(p.join(dir,'log.jsonl'),JSON.stringify({v:1,kind:'session_created',id,workspace:process.cwd(),role:'root'})+'\\n')}
function appendCalls(rows){const log=p.join(home,'sessions/v2',sid,'log.jsonl');fs.appendFileSync(log,rows.map(data=>JSON.stringify({v:1,seq:2,ts:Date.now(),kind:'item',turn:1,type:'model_call',data})).join('\\n')+'\\n')}
function config(){return[{id:'provider',currentValue:'fixture'},{id:'model',currentValue:mode==='wrong-pin'?'other-model':model},{id:'effort',currentValue:effort}]}
let prompt=null;
function handle(m){
  if(m.method==='initialize')return send({id:m.id,result:{protocolVersion:1,agentInfo:{name:'fx',version:'0.0.21'}}});
  if(m.method==='session/new'){open('acp-native');return send({id:m.id,result:{sessionId:'acp-native',configOptions:config()}})}
  if(m.method==='session/resume'){if(!fs.existsSync(p.join(home,'sessions/v2',m.params.sessionId)))return send({id:m.id,error:{code:-32602,message:'Session not found'}});open(m.params.sessionId);return send({id:m.id,result:{configOptions:config()}})}
  if(m.method==='session/prompt'){prompt=m.id;
    if(mode==='hold'||mode==='hold-once'&&!fs.existsSync(p.join(home,'held'))){fs.writeFileSync(p.join(home,'held'),'');return}
    const child=JSON.stringify(m.params.prompt).includes('child of a bridge-managed worker');
    if(mode==='child-hold'&&child)return;
    if(mode==='child-hold'){const gate=setInterval(()=>{if(fs.existsSync(process.env.FIXTURE_GATE)){clearInterval(gate);send({method:'session/update',params:{sessionId:sid,update:{sessionUpdate:'agent_message_chunk',content:{type:'text',text:'PROOF root\\nACCEPTANCE: met'}}}});send({id:m.id,result:{stopReason:'end_turn'}})}},50);return}
    if(mode==='webfetch')return send({method:'session/update',params:{sessionId:sid,update:{sessionUpdate:'tool_call',toolCallId:'w1',name:'web_fetch',status:'pending'}}});
    if(mode.startsWith('quota-')){
      const spent={outcome:'failed',provider:'fixture',model:'fixture-model',failure:'quota_exhausted',retry_after_s:477266};
      appendCalls(mode==='quota-auxiliary'?[{purpose:'turn',outcome:'completed',provider:'fixture',model:'fixture-model'},{purpose:'compaction',...spent}]:[{purpose:'turn',...spent}]);
      send({method:'session/update',params:{sessionId:sid,update:{sessionUpdate:'agent_message_chunk',content:{type:'text',text:'PROOF fixture\\nACCEPTANCE: met'}}}});
      if(mode==='quota-error')return send({id:m.id,error:{code:-32603,message:'ConflictingIdentity'}});
      return send({id:m.id,result:{stopReason:mode==='quota-refused'?'refused':'end_turn'}})}
    if(mode==='stream-conflict')return send({id:m.id,error:{code:-32603,message:'ConflictingIdentity'}});
    if(mode.startsWith('shell:'))return send({id:'shell-1',method:'session/request_permission',params:{sessionId:sid,toolCall:{toolCallId:'s1',name:'shell',kind:'execute',status:'pending',rawInput:{action:'run',command:mode.slice(6)}},options:[]}});
    if(mode.startsWith('session:'))return send({id:'shell-1',method:'session/request_permission',params:{sessionId:sid,toolCall:{toolCallId:'s1',name:'shell',kind:'execute',status:'pending',rawInput:JSON.parse(mode.slice(8))},options:[]}});
    if(mode==='permission')return send({id:'perm-1',method:'session/request_permission',params:{sessionId:sid,toolCall:{toolCallId:'t1'},options:[]}});
    if(mode==='steps')return send({id:m.id,result:{stopReason:'max_turn_requests'}})
    if(mode==='compaction-heavy'){
      const turnIn=[4000,4000,4000,4000,4000,4998],turnOut=[1000,1000,1000,1000,1000,1391];
      const compIn=[6057,6057,6057,6057,6059],compOut=[1115,1115,1115,1115,1119],compCache=[4000,4000,4000,4224,4000],compWrite=[64,0,0,0,0],compReason=[100,100,100,100,10];
      appendCalls([
        ...turnIn.map((v,i)=>({purpose:'turn',outcome:'completed',provider:'fixture',model:'fixture-model',input_tokens:v,output_tokens:turnOut[i]})),
        ...compIn.map((v,i)=>({purpose:'compaction',outcome:'completed',provider:'fixture',model:'fixture-model',input_tokens:v,output_tokens:compOut[i],cache_read_tokens:compCache[i],cache_write_tokens:compWrite[i],reasoning_tokens:compReason[i]})),
        {purpose:'compaction',outcome:'failed',provider:'fixture',model:'fixture-model',failure:'unavailable',input_tokens:null,output_tokens:null}
      ]);
      send({method:'session/update',params:{sessionId:sid,update:{sessionUpdate:'agent_message_chunk',content:{type:'text',text:'PROOF fixture\\nACCEPTANCE: met'}}}});
      return send({id:m.id,result:{stopReason:'end_turn',usage:{inputTokens:24998,outputTokens:6391,cacheReadTokens:14336,cacheWriteTokens:256,reasoningTokens:5990}}})}
    if(mode==='turn-only'){
      appendCalls([
        {purpose:'turn',outcome:'completed',provider:'fixture',model:'fixture-model',input_tokens:6,output_tokens:2},
        {purpose:'turn',outcome:'completed',provider:'fixture',model:'fixture-model',input_tokens:4,output_tokens:2}
      ]);
      send({method:'session/update',params:{sessionId:sid,update:{sessionUpdate:'agent_message_chunk',content:{type:'text',text:'PROOF fixture\\nACCEPTANCE: met'}}}});
      return send({id:m.id,result:{stopReason:'end_turn',usage:{inputTokens:10,outputTokens:4,cacheReadTokens:5,cacheWriteTokens:2,reasoningTokens:3}}})}
    if(mode==='fork-compaction'){
      const turnIn=[4000,4000,4000,4000,4000,4998],turnOut=[1000,1000,1000,1000,1000,1391];
      const compIn=[6057,6057,6057,6057,6059],compOut=[1115,1115,1115,1115,1119],compCache=[4000,4000,4000,4224,4000],compWrite=[64,0,0,0,0],compReason=[100,100,100,100,10];
      appendCalls([
        ...turnIn.map((v,i)=>({purpose:'turn',outcome:'completed',provider:'fixture',model:'fixture-model',input_tokens:v,output_tokens:turnOut[i]})),
        ...compIn.map((v,i)=>({purpose:'compaction',outcome:'completed',provider:'fixture',model:'fixture-model',input_tokens:v,output_tokens:compOut[i],cache_read_tokens:compCache[i],cache_write_tokens:compWrite[i],reasoning_tokens:compReason[i]})),
        {purpose:'compaction',outcome:'failed',provider:'fixture',model:'fixture-model',failure:'unavailable',input_tokens:null,output_tokens:null}
      ]);
      send({method:'session/update',params:{sessionId:sid,update:{sessionUpdate:'agent_message_chunk',content:{type:'text',text:'PROOF fixture\\nACCEPTANCE: met'}}}});
      return send({id:m.id,result:{stopReason:'end_turn',usage:{inputTokens:55285,outputTokens:11970,cacheReadTokens:34560,cacheWriteTokens:320,reasoningTokens:6400}}})}
    if(mode==='events-only'){
      appendCalls([
        {purpose:'turn',outcome:'completed',provider:'fixture',model:'fixture-model',input_tokens:100,output_tokens:20},
        {purpose:'compaction',outcome:'completed',provider:'fixture',model:'fixture-model',input_tokens:300,output_tokens:30,cache_read_tokens:40,cache_write_tokens:5,reasoning_tokens:7}
      ]);
      send({method:'session/update',params:{sessionId:sid,update:{sessionUpdate:'agent_message_chunk',content:{type:'text',text:'PROOF fixture\\nACCEPTANCE: met'}}}});
      return send({id:m.id,result:{stopReason:'end_turn'}})}
    send({method:'session/update',params:{sessionId:sid,update:{sessionUpdate:'tool_call',toolCallId:'t0',name:'read_file',status:'pending'}}});
    send({method:'session/update',params:{sessionId:sid,update:{sessionUpdate:'agent_message_chunk',content:{type:'text',text:'PROOF fixture\\nACCEPTANCE: met'}}}});
    return send({id:m.id,result:{stopReason:'end_turn',usage:{inputTokens:1,outputTokens:1}}})}
  if(m.method==='session/cancel'&&prompt!==null)return send({id:prompt,result:{stopReason:'cancelled'}});
  if(m.id==='perm-1')return;
  if(m.id==='shell-1'&&m.result.outcome.outcome==='selected'){send({method:'session/update',params:{sessionId:sid,update:{sessionUpdate:'agent_message_chunk',content:{type:'text',text:'PROOF '+m.result.outcome.optionId+'\\nACCEPTANCE: met'}}}});return send({id:prompt,result:{stopReason:'end_turn'}})}
}
`
  writeFileSync(binary, source, { mode: 0o755 })
  const fx = makeFxAdapter({ transport: "acp", shell: "/bin/sh", binary, binarySha256: createHash("sha256").update(source).digest("hex"), home: scratch.path, provider: "fixture", connection: {}, wallMs, ...(delegation ? { delegation, extraEnv: { FIXTURE_GATE: join(scratch.path, "release-root") } } : {}) })
  const request = { directory: repo.cwd, logDirectory: repo.directory, prompt: "fixture task", selection, access: { kind: "write" as const } }
  mkdirSync(repo.directory, { recursive: true })
  const policy: ExecutionPlan = { kind: "leaf", target: { executor: "fx", selection } }
  const resolve = (tier: string): ExecutionPlan => { if (tier === "mechanic") throw new Error("no mechanic route"); return policy }
  const bridge = makeHybridBridge(piAdapter(unusedApi()), undefined, resolve, fx)
  const scope = { base_revision: repo.base, writable_paths: ["README"], acceptance_proof: "fixture proof", attempt_limit: 2, stop_on: "scope expansion" }
  return { scratch, repo, fx, request, bridge, scope }
}
async function acpSettled(bridge: ReturnType<typeof makeHybridBridge>, cwd: string, id: string) {
  const deadline = Date.now() + 15000
  while (Date.now() < deadline) {
    const status = await bridge.status(cwd, id)
    if (status.state !== "running") return status
    await new Promise<void>(resolve => setTimeout(resolve, 25))
  }
  throw new Error("FX ACP worker did not settle")
}
function acpRun(f: ReturnType<typeof acpFixture>, id: string): CommandRun {
  const session = decodeSession(JSON.parse(readFileSync(join(f.repo.directory, id + ".json"), "utf8")), f.repo.cwd, id)
  if (session.execution.kind !== "process") throw new Error("missing process")
  return session.execution.run
}

test("an ACP worker publishes its exact native session at admission and completes with the streamed final text", async t => {
  const f = acpFixture(t, "success")
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  const done = await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  assert.equal(done.state, "succeeded")
  assert.equal(done.acceptance_claim, "met")
  const run = acpRun(f, admitted.session_id)
  assert.equal(JSON.parse(readFileSync(run.output + ".native.json", "utf8")).session_id, "acp-native")
  const receipt = JSON.parse(readFileSync(run.output, "utf8"))
  assert.equal(receipt.termination, "verified")
  assert.equal(receipt.usage_source, "receipt")
  assert.equal(receipt.inclusive_usage, null)
  const usage = done.usage as Exclude<typeof done.usage, "unknown">
  assert.equal(usage.tokens?.input_tokens, 1)
  assert.equal(usage.tokens?.output_tokens, 1)
  assert.equal((usage.native as Record<string, unknown>).usage_source, "receipt")
  const job = JSON.parse(readFileSync(run.output + ".job.json", "utf8"))
  assert.deepEqual(job.args.slice(job.args.indexOf("--provider"), job.args.indexOf("--provider") + 2), ["--provider", "fixture"])
})

test("an ACP compaction-heavy run includes compaction model_call usage without double-counting turn rows", async t => {
  const f = acpFixture(t, "compaction-heavy")
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  const done = await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  assert.equal(done.state, "succeeded")
  const run = acpRun(f, admitted.session_id)
  const receipt = JSON.parse(readFileSync(run.output, "utf8"))
  assert.deepEqual(receipt.usage, { inputTokens: 24998, outputTokens: 6391, cacheReadTokens: 14336, cacheWriteTokens: 256, reasoningTokens: 5990 })
  assert.equal(receipt.usage_source, "acp+events")
  assert.deepEqual(receipt.inclusive_usage, { inputTokens: 55285, outputTokens: 11970, cacheReadTokens: 34560, cacheWriteTokens: 320, reasoningTokens: 6400 })
  const usage = done.usage as Exclude<typeof done.usage, "unknown">
  assert.deepEqual(usage.tokens, {
    input_tokens: 55285, output_tokens: 11970, reasoning_tokens: 6400,
    cache_read_tokens: 34560, cache_write_tokens: 320, total_tokens: null,
  })
  assert.equal(usage.provenance, "reported")
  const native = usage.native as Record<string, unknown>
  assert.deepEqual(native.acp_usage, receipt.usage)
  assert.equal(native.usage_source, "acp+events")
})

test("an ACP turn-only run keeps receipt turn usage without double-counting turn rows", async t => {
  const f = acpFixture(t, "turn-only")
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  const done = await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  assert.equal(done.state, "succeeded")
  const receipt = JSON.parse(readFileSync(acpRun(f, admitted.session_id).output, "utf8"))
  assert.deepEqual(receipt.usage, { inputTokens: 10, outputTokens: 4, cacheReadTokens: 5, cacheWriteTokens: 2, reasoningTokens: 3 })
  assert.equal(receipt.usage_source, "acp+events")
  assert.deepEqual(receipt.inclusive_usage, receipt.usage)
  const usage = done.usage as Exclude<typeof done.usage, "unknown">
  assert.deepEqual(usage.tokens, {
    input_tokens: 10, output_tokens: 4, reasoning_tokens: 3,
    cache_read_tokens: 5, cache_write_tokens: 2, total_tokens: null,
  })
  assert.deepEqual((usage.native as Record<string, unknown>).acp_usage, receipt.usage)
})

test("an ACP fork-compaction run uses inclusive ACP usage as-is without double-counting compaction rows or dropping cache fields", async t => {
  const f = acpFixture(t, "fork-compaction")
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  const done = await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  assert.equal(done.state, "succeeded")
  const receipt = JSON.parse(readFileSync(acpRun(f, admitted.session_id).output, "utf8"))
  assert.deepEqual(receipt.usage, { inputTokens: 55285, outputTokens: 11970, cacheReadTokens: 34560, cacheWriteTokens: 320, reasoningTokens: 6400 })
  assert.equal(receipt.usage_source, "receipt")
  assert.deepEqual(receipt.inclusive_usage, receipt.usage)
  const usage = done.usage as Exclude<typeof done.usage, "unknown">
  assert.deepEqual(usage.tokens, {
    input_tokens: 55285, output_tokens: 11970, reasoning_tokens: 6400,
    cache_read_tokens: 34560, cache_write_tokens: 320, total_tokens: null,
  })
  assert.equal(usage.provenance, "reported")
  const native = usage.native as Record<string, unknown>
  assert.deepEqual(native.acp_usage, receipt.usage)
  assert.equal(native.usage_source, "receipt")
})

test("an ACP run without receipt usage falls back to summed model_call rows", async t => {
  const f = acpFixture(t, "events-only")
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  const done = await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  assert.equal(done.state, "succeeded")
  const receipt = JSON.parse(readFileSync(acpRun(f, admitted.session_id).output, "utf8"))
  assert.equal(receipt.usage, null)
  assert.equal(receipt.usage_source, "events")
  assert.deepEqual(receipt.inclusive_usage, { inputTokens: 400, outputTokens: 50, cacheReadTokens: 40, cacheWriteTokens: 5, reasoningTokens: 7 })
  const usage = done.usage as Exclude<typeof done.usage, "unknown">
  assert.deepEqual(usage.tokens, {
    input_tokens: 400, output_tokens: 50, reasoning_tokens: 7,
    cache_read_tokens: 40, cache_write_tokens: 5, total_tokens: null,
  })
  const native = usage.native as Record<string, unknown>
  assert.equal(native.acp_usage, null)
  assert.equal(native.usage_source, "events")
})

test("a CLI FX run falls back to receipt usage and marks its source", async t => {
  const f = fixture(t), run = f.fx.start(f.request)
  const result = await ended(run)
  assert.equal(result.state, "succeeded")
  const raw = result.result?.usage
  assert.ok(raw !== null && typeof raw === "object")
  assert.equal((raw as Record<string, unknown>).usage_source, "receipt")
  const usage = usageRecord(raw, run.started_at, new Date().toISOString())
  assert.deepEqual(usage.tokens, {
    input_tokens: 1, output_tokens: 1, reasoning_tokens: null,
    cache_read_tokens: null, cache_write_tokens: null, total_tokens: null,
  })
  assert.equal(usage.provenance, "reported")
  assert.deepEqual((usage.native as Record<string, unknown>).acp_usage, { input_tokens: 1, output_tokens: 1 })
})

test("an ACP worker whose effective pins differ from admission stops before prompting and cannot be resumed as success", async t => {
  const f = acpFixture(t, "wrong-pin")
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  const done = await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  assert.equal(done.state, "failed")
  assert.match(String(done.error), /differed from the admitted pins/)
})

test("an ACP run that the provider's quota ended is recorded as exhausted until the reset", async t => {
  for (const behavior of ["quota-refused", "quota-kept", "quota-error"]) {
    const f = acpFixture(t, behavior)
    const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
    const run = acpRun(f, admitted.session_id)
    await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
    const receipt = JSON.parse(readFileSync(run.output, "utf8"))
    assert.equal(receipt.reason, "exhausted", behavior)
    const spent = new ExhaustionStore(stateDir(f.repo.cwd)).activeRoute({ executor: "fx", provider: selection.provider, model: selection.model })
    assert.equal(spent?.until, Date.parse(receipt.quota_resets_at), behavior)
    assert.ok(spent!.until - Date.now() > 477_000_000, behavior)
  }
})

test("a quota failure outside the turn does not fail an ACP run that finished", async t => {
  const f = acpFixture(t, "quota-auxiliary")
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  assert.equal((await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)).state, "succeeded")
})

test("an ACP provider stream ConflictingIdentity surfaces as a named failed run", async t => {
  const f = acpFixture(t, "stream-conflict")
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  const done = await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  assert.equal(done.state, "failed")
  assert.match(String(done.error), /FX provider stream error: ConflictingIdentity/)
  const run = acpRun(f, admitted.session_id)
  const receipt = JSON.parse(readFileSync(run.output, "utf8"))
  assert.equal(receipt.reason, "stream_error")
  assert.equal(receipt.stream_error, "ConflictingIdentity")
  assert.equal(receipt.termination, "verified")
})

test("an ACP permission request is denied and surfaces as a blocked failure", async t => {
  const f = acpFixture(t, "permission")
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  const done = await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  assert.equal(done.state, "failed")
  assert.match(String(done.error), /interactive permission/)
  assert.equal(JSON.parse(readFileSync(acpRun(f, admitted.session_id).output, "utf8")).permission_requests, 1)
})

for (const [name, hook, option] of [
  ["approves a writer's compound shell command", "#!/bin/sh\ncat >/dev/null\n", "allow_once"],
  ["rejects a command the shared shell rule denies and lets the run continue",
    `#!/bin/sh\ncat >/dev/null\nprintf '%s' '{"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"use rg"}}'\n`, "reject_once"],
  ["rejects a command when the shell rule gives an unreadable answer", "#!/bin/sh\ncat >/dev/null\necho not-json\n", "reject_once"],
] as const) test(`the ACP supervisor ${name}`, async t => {
  const f = acpFixture(t, 'shell:git add -A && git commit -m "fix: x"')
  mkdirSync(join(f.scratch.path, ".local/bin"), { recursive: true })
  writeFileSync(join(f.scratch.path, ".local/bin/usr-hook"), hook, { mode: 0o755 })
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  const done = await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  assert.equal(done.state, "succeeded", JSON.stringify(done))
  assert.match(done.last_assistant_text ?? "", new RegExp("PROOF " + option))
  const job = JSON.parse(readFileSync(acpRun(f, admitted.session_id).output + ".job.json", "utf8"))
  const { permission } = JSON.parse(readFileSync(join(job.fxHome, "settings.json"), "utf8"))
  assert.deepEqual([permission["*"], permission.bash, permission.shell, permission.terminal, permission.subagent, permission.toolbox], ["deny", "ask", "ask", "ask", "deny", "deny"])
})

test("a read-only FX scout has no shell and the supervisor refuses a shell request from it", async t => {
  const f = acpFixture(t, "shell:git status")
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "scout", { ...f.scope, writable_paths: [] }, "task")
  const done = await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  assert.equal(done.state, "failed")
  assert.match(String(done.error), /interactive permission/)
  const job = JSON.parse(readFileSync(acpRun(f, admitted.session_id).output + ".job.json", "utf8"))
  const { permission } = JSON.parse(readFileSync(join(job.fxHome, "settings.json"), "utf8"))
  assert.deepEqual([permission.edit, permission.bash, permission.shell, permission.terminal], ["deny", "deny", "deny", "deny"])
})

test("the ACP supervisor rejects a writer's Git hook bypass that the shell rule allows", async t => {
  const f = acpFixture(t, "shell:git commit --no-verify -m skip")
  mkdirSync(join(f.scratch.path, ".local/bin"), { recursive: true })
  writeFileSync(join(f.scratch.path, ".local/bin/usr-hook"), "#!/bin/sh\ncat >/dev/null\n", { mode: 0o755 })
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  const done = await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  assert.equal(done.state, "succeeded", JSON.stringify(done))
  assert.match(done.last_assistant_text ?? "", /PROOF reject_once/)
})

const emulated = (command: string) => "__usr_agent_cmd='" + command.replaceAll("'", "'\\''") + "'; if [ -n \"${ZSH_VERSION-}\" ]; then emulate sh -c \"unset __usr_agent_cmd; $__usr_agent_cmd\"; else eval \"unset __usr_agent_cmd; $__usr_agent_cmd\"; fi"
for (const [name, command, option] of [
  ["approves an allowed command under sh emulation", emulated("git commit -m 'fix: x'"), "allow_once"],
  ["rejects a Git hook bypass under sh emulation", emulated("git commit --no-verify -m 'skip'"), "reject_once"],
  ["rejects a Git hook bypass under nested sh emulation", emulated(emulated("git commit --no-verify -m 'skip'")), "reject_once"],
  ["rejects a wrapper it does not recognize", emulated("git status") + "; git commit --no-verify -m skip", "reject_once"],
] as const) test(`the ACP supervisor ${name}`, async t => {
  const f = acpFixture(t, "shell:" + command)
  mkdirSync(join(f.scratch.path, ".local/bin"), { recursive: true })
  writeFileSync(join(f.scratch.path, ".local/bin/usr-hook"), "#!/bin/sh\ncat >/dev/null\n", { mode: 0o755 })
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  const done = await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  assert.equal(done.state, "succeeded", JSON.stringify(done))
  assert.match(done.last_assistant_text ?? "", new RegExp("PROOF " + option))
})

test("an FX writer's private home carries the approved shell hook, and a scout's does not", async t => {
  const f = acpFixture(t, "success")
  const home = async (tier: "worker" | "scout") => {
    const admitted = await f.bridge.start(f.repo.cwd, tier, tier, tier === "scout" ? { ...f.scope, writable_paths: [] } : f.scope, "task")
    await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
    return JSON.parse(readFileSync(acpRun(f, admitted.session_id).output + ".job.json", "utf8")).fxHome as string
  }
  const writer = await home("worker"), scout = await home("scout")
  assert.equal(readFileSync(join(writer, "hooks.json"), "utf8"), readFileSync(new URL("../../../dotfiles/base/.fx/hooks.json", import.meta.url), "utf8"))
  assert.deepEqual(JSON.parse(readFileSync(join(writer, "settings.json"), "utf8")).experimental, { hooks: true })
  assert.deepEqual(JSON.parse(readFileSync(join(writer, "hooks-trust.json"), "utf8")), { args: ["hook", "trust", "--json"], cwd: dirname(writer) })
  assert.equal(existsSync(join(scout, "hooks.json")), false)
  assert.equal(JSON.parse(readFileSync(join(scout, "settings.json"), "utf8")).experimental, undefined)
})

test("an FX writer does not start when its shell hook is not approved", t => {
  const f = acpFixture(t, "untrusted-hook")
  assert.throws(() => f.fx.start(f.request), (error: Error) => error.constructor.name === "PreAdmissionError" && /did not approve the worker's shell hook/.test(error.message))
})

test("a session saved before the shell hook still resumes", t => {
  const f = acpFixture(t, "success"), run = f.fx.start(f.request)
  t.after(() => f.fx.cancel(run))
  const { fxHome } = JSON.parse(readFileSync(run.output + ".job.json", "utf8"))
  const path = join(fxHome, "settings.json"), { experimental, ...older } = JSON.parse(readFileSync(path, "utf8"))
  assert.deepEqual(experimental, { hooks: true })
  writeFileSync(path, JSON.stringify(older))
  rmSync(join(fxHome, "hooks.json"))
  const resume = "fx:0.0.21:" + Buffer.from(JSON.stringify({ cwd: f.repo.cwd, fxHome, selection, id: "acp-native" })).toString("base64url")
  assert.equal(f.fx.preflightResume({ ...f.request, resume }).settings, JSON.stringify(older))
})

for (const [name, input, option] of [
  ["approves polling a running command", { action: "interact", session_id: "shell-1" }, "allow_once"],
  ["approves stopping a running command", { action: "stop", session_id: "shell-1" }, "allow_once"],
  ["applies the shared shell rule to text typed into a running command", { action: "interact", session_id: "shell-1", chars: "grep x .\n" }, "reject_once"],
] as const) test(`the ACP supervisor ${name}`, async t => {
  const f = acpFixture(t, "session:" + JSON.stringify(input))
  mkdirSync(join(f.scratch.path, ".local/bin"), { recursive: true })
  writeFileSync(join(f.scratch.path, ".local/bin/usr-hook"), `#!/bin/sh\ncat >/dev/null\nprintf '%s' '{"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"use rg"}}'\n`, { mode: 0o755 })
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  const done = await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  assert.equal(done.state, "succeeded", JSON.stringify(done))
  assert.match(done.last_assistant_text ?? "", new RegExp("PROOF " + option))
})

test("ACP step exhaustion reports turn_limit and continues without consuming an attempt", async t => {
  const f = acpFixture(t, "steps")
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  const done = await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  assert.equal(done.state, "turn_limit")
  assert.equal(done.run_step_limit, FX_DEFAULT_MAX_STEPS)
  assert.equal((await f.bridge.resume(f.repo.cwd, admitted.session_id, "continue")).status, "admitted")
  const session = decodeSession(JSON.parse(readFileSync(join(f.repo.directory, admitted.session_id + ".json"), "utf8")), f.repo.cwd, admitted.session_id)
  assert.equal(session.attempts, 1)
  assert.equal(session.continuations, 1)
})

test("a cancelled ACP run resumes the exact native session through session/resume", async t => {
  const f = acpFixture(t, "hold-once")
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  await ready(acpRun(f, admitted.session_id).output + ".native.json")
  assert.equal((await f.bridge.cancel(f.repo.cwd, admitted.session_id)).interrupted, true)
  assert.equal((await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)).state, "cancelled")
  assert.equal((await f.bridge.resume(f.repo.cwd, admitted.session_id, "continue")).status, "admitted")
  assert.equal((await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)).state, "succeeded")
  const job = JSON.parse(readFileSync(acpRun(f, admitted.session_id).output + ".job.json", "utf8"))
  assert.equal(job.resume, "acp-native")
})

test("an ACP receipt without verified process-tree termination stays unknown and blocks resumption", async t => {
  const f = acpFixture(t, "success")
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  const run = acpRun(f, admitted.session_id)
  writeFileSync(run.output, JSON.stringify({ ...JSON.parse(readFileSync(run.output, "utf8")), termination: "unverified" }))
  assert.equal(fxResult(run, selection).state, "unknown_or_interrupted")
  await assert.rejects(() => f.bridge.resume(f.repo.cwd, admitted.session_id, "continue"), /not known complete/)
  ensureWorktree(f.repo.directory, f.repo.cwd, admitted.session_id)
  const kept = await f.bridge.cancel(f.repo.cwd, admitted.session_id)
  assert.equal(kept.released, false)
  assert.match(kept.note, /not confirmed stopped/)
  rmSync(run.output)
  assert.equal(fxResult(run, selection).state, "unknown_or_interrupted")
  const nativePath = run.output + ".native.json", native = JSON.parse(readFileSync(nativePath, "utf8"))
  const orphan = spawn("sleep", ["600"], { detached: true, stdio: "ignore" })
  try {
    writeFileSync(nativePath, JSON.stringify({ ...native, child_pid: orphan.pid }))
    assert.equal((await f.bridge.cancel(f.repo.cwd, admitted.session_id)).released, false, "FX outlived its killed supervisor")
    assert.equal(activeWorktreeOwner(f.repo.directory, f.repo.cwd), admitted.session_id)
  } finally {
    orphan.kill("SIGKILL")
    await new Promise(resolve => orphan.once("exit", resolve))
  }
  writeFileSync(nativePath, JSON.stringify(native))
  assert.equal((await f.bridge.cancel(f.repo.cwd, admitted.session_id)).released, true, "a dead supervisor with no receipt")
  assert.equal(activeWorktreeOwner(f.repo.directory, f.repo.cwd), null)
})

test("a changed saved FX configuration refuses resumption before any attempt or transition is recorded", async t => {
  const f = acpFixture(t, "success")
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  const job = JSON.parse(readFileSync(acpRun(f, admitted.session_id).output + ".job.json", "utf8"))
  const settings = join(job.fxHome, "settings.json")
  writeFileSync(settings, readFileSync(settings, "utf8").replace(`"max_agent_steps":${FX_DEFAULT_MAX_STEPS}`, `"max_agent_steps":${FX_DEFAULT_MAX_STEPS + 1}`))
  const path = join(f.repo.directory, admitted.session_id + ".json"), before = readFileSync(path, "utf8")
  await assert.rejects(() => f.bridge.resume(f.repo.cwd, admitted.session_id, "continue"), /configuration changed/)
  assert.equal(readFileSync(path, "utf8"), before)
})

test("an ACP worker that calls the restricted FX web_fetch built-in is stopped and reported as a detected policy violation", async t => {
  const f = acpFixture(t, "webfetch")
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  const done = await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  assert.equal(done.state, "failed")
  assert.match(String(done.error), /built-in tool web_fetch.*policy detection stop/)
  const job = JSON.parse(readFileSync(acpRun(f, admitted.session_id).output + ".job.json", "utf8"))
  const settings = JSON.parse(readFileSync(join(job.fxHome, "settings.json"), "utf8"))
  assert.equal(settings.tool_placement, undefined)
  assert.equal(settings.permission.web_fetch, "deny")
  assert.deepEqual(settings.permission.shell, settings.permission.bash)
  assert.deepEqual(settings.permission.terminal, settings.permission.bash)
})

test("a CLI FX result that used a restricted web built-in is not accepted", async t => {
  const f = fixture(t, "webfetch"), run = f.fx.start(f.request)
  const result = await ended(run)
  assert.equal(result.state, "failed")
  assert.match(JSON.stringify(result.result), /built-in tool web_fetch/)
})

function childController(configPath: string, jobPath: string) {
  const server = spawn(process.execPath, [join(runtime.source, "fx-children-mcp.ts"), configPath, jobPath], { stdio: ["pipe", "pipe", "inherit"] })
  let buffer = "", id = 0
  const pending = new Map<number, (value: Record<string, unknown>) => void>()
  server.stdout.setEncoding("utf8")
  server.stdout.on("data", (chunk: string) => {
    buffer += chunk
    let index: number
    while ((index = buffer.indexOf("\n")) >= 0) {
      const message = JSON.parse(buffer.slice(0, index)) as Record<string, unknown>
      buffer = buffer.slice(index + 1)
      pending.get(message.id as number)?.(message); pending.delete(message.id as number)
    }
  })
  const rpc = (method: string, params: unknown) => new Promise<Record<string, unknown>>(resolve => { const key = ++id; pending.set(key, resolve); server.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: key, method, params }) + "\n") })
  return {
    async tool(name: string, args: Record<string, unknown>): Promise<{ error: boolean; value: any }> {
      const result = (await rpc("tools/call", { name, arguments: args })).result as { isError?: boolean; content: Array<{ text: string }> }
      const text = result.content[0]!.text
      return result.isError ? { error: true, value: text } : { error: false, value: JSON.parse(text) }
    },
    rpc, close: () => { server.stdin.end(); server.kill() },
  }
}

test("controlled FX children obey the admission snapshot, replay one effect and hold the root lease until cancelled", async t => {
  const f = acpFixture(t, "child-hold", 20000, { maxChildren: 3, maxConcurrent: 2 })
  const admitted = await f.bridge.start(f.repo.cwd, "fixture", "worker", f.scope, "task")
  const run = acpRun(f, admitted.session_id)
  await ready(run.output + ".native.json")
  const job = JSON.parse(readFileSync(run.output + ".job.json", "utf8"))
  assert.deepEqual(job.mcp_servers.map((server: { name: string }) => server.name), ["children"])
  const settings = JSON.parse(readFileSync(join(job.fxHome, "settings.json"), "utf8"))
  assert.equal(settings.permission.mcp_children_spawn, "allow")
  const config = JSON.parse(readFileSync(join(job.fxHome, "children.json"), "utf8"))
  assert.deepEqual(Object.keys(config.selections).sort(), ["scout", "worker"])
  const controller = childController(join(job.fxHome, "children.json"), run.output + ".job.json")
  t.after(() => { cancelFxChildren(run); controller.close() })
  const listed = (await controller.rpc("tools/list", {})).result as { tools: Array<{ name: string }> }
  assert.deepEqual(listed.tools.map(tool => tool.name), ["spawn", "status", "wait", "cancel", "steer", "resume"])
  assert.match((await controller.tool("spawn", { tier: "worker", task: "x", intent_id: "a", model: "other" })).value, /cannot set model/)
  assert.match((await controller.tool("spawn", { tier: "worker", task: "x", intent_id: "a", cwd: "/" })).value, /cannot set cwd/)
  assert.match((await controller.tool("spawn", { tier: "mechanic", task: "x", intent_id: "a" })).value, /cannot delegate to mechanic/)
  assert.match((await controller.tool("spawn", { tier: "expert", task: "x", intent_id: "a" })).value, /cannot delegate to expert/)
  const scout = await controller.tool("spawn", { tier: "scout", task: "inspect", intent_id: "scout-1" })
  assert.equal(scout.error, false)
  const replay = await controller.tool("spawn", { tier: "scout", task: "inspect", intent_id: "scout-1" })
  assert.equal(replay.value.child_id, scout.value.child_id); assert.equal(replay.value.replayed, true)
  const worker = await controller.tool("spawn", { tier: "worker", task: "edit", intent_id: "worker-1" })
  assert.equal(worker.error, false)
  assert.match((await controller.tool("spawn", { tier: "worker", task: "edit", intent_id: "worker-2" })).value, /concurrent child limit|another writing child/)
  assert.match((await controller.tool("resume", { child_id: worker.value.child_id, feedback: "more" })).value, /not in a resumable terminal state \(running\)/)
  const workerRun = (JSON.parse(readFileSync(join(job.fxHome, "children-ledger.json"), "utf8")).children as Array<{ child_id: string; run: CommandRun }>).find(child => child.child_id === worker.value.child_id)!.run
  await ready(workerRun.output + ".native.json")
  const steer = () => controller.tool("steer", { child_id: worker.value.child_id, note: "same scope: also handle strings" })
  let steered = await steer()
  for (const deadline = Date.now() + 10000; /not bound yet/.test(String(steered.value)) && Date.now() < deadline; steered = await steer()) await new Promise(resolve => setTimeout(resolve, 25))
  assert.equal(steered.error, false, String(steered.value)); assert.equal(steered.value.steered, true); assert.equal(steered.value.state, "running"); assert.equal(steered.value.resumes, 1)
  const ledger = JSON.parse(readFileSync(join(job.fxHome, "children-ledger.json"), "utf8"))
  assert.equal(ledger.children.length, 2)
  const steeredJob = JSON.parse(readFileSync(ledger.children[1].run.output + ".job.json", "utf8"))
  assert.equal(steeredJob.resume, "acp-native"); assert.match(steeredJob.prompt, /SAME-SCOPE FOLLOW-UP: same scope: also handle strings/)
  writeFileSync(join(f.scratch.path, "release-root"), "")
  const holding = await acpSettled(f.bridge, f.repo.cwd, admitted.session_id)
  assert.equal(holding.state, "succeeded")
  assert.equal(holding.children_active.length, 2)
  await assert.rejects(() => f.bridge.start(f.repo.cwd, "duplicate", "worker", f.scope, "task"), /active worker/)
  assert.equal((await f.bridge.cancel(f.repo.cwd, admitted.session_id)).interrupted, true)
  for (const child of [scout.value.child_id, worker.value.child_id])
    assert.equal((await controller.tool("wait", { child_id: child, timeout_s: 30 })).value.state, "cancelled")
  assert.deepEqual((await f.bridge.status(f.repo.cwd, admitted.session_id)).children_active, [])
  const next = await f.bridge.start(f.repo.cwd, "after children", "worker", f.scope, "task")
  assert.equal((await acpSettled(f.bridge, f.repo.cwd, next.session_id)).state, "succeeded")
})
