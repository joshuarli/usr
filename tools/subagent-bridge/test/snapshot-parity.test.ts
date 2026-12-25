/** The server and the XSH commands read the same session files; until the server moves to XSH both must give the same answer. */
import test, { after } from "node:test"
import assert from "node:assert/strict"
import { execFileSync, spawn, spawnSync } from "node:child_process"
import { cpSync, existsSync, mkdirSync, readFileSync, renameSync, rmSync, symlinkSync, utimesSync, writeFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"
import { isDeepStrictEqual } from "node:util"
import { observeExecution, releaseOwnTerminalLease } from "../src/inspect.ts"
import { persist } from "../src/native-delegation.ts"
import { optionalPiAdapter } from "../src/optional-pi.ts"
import { piPort } from "../src/pi-port.ts"
import { processStartTime } from "../src/process-run.ts"
import { decodeSession } from "../src/session.ts"
import { claimWorktree, worktreeLeasePath } from "../src/worktree-lease.ts"
import { bridgeFixture } from "./bridge-fixture.ts"
import { ALL_HARNESSES, startCodex } from "./harness-fixtures.ts"
import { CODEX_PIN, PI_MODEL, Scratch, codexResultLines, git, inspectStored, realDeps, toolQueued, writeLog, type Repo } from "./worker-fixtures.ts"

type Json = Record<string, unknown>
const scratch = new Scratch()
const checkout = bridgeFixture(ALL_HARNESSES)
const launcher = "dotfiles/base/.local/bin/subagent-bridge"
for (const path of [launcher, "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock", "tools/policy/policy_data.xsh", "tools/policy/capabilities.xsh"])
  cpSync(fileURLToPath(new URL("../../../" + path, import.meta.url)), join(checkout.root, path))
/** Without nice and ionice the server's many Git reads start three times faster and name the same command as XSH. */
const bin = join(scratch.path, "bin")
mkdirSync(bin)
for (const name of ["git", "ps"]) symlinkSync(execFileSync("sh", ["-c", "command -v " + name], { encoding: "utf8" }).trim(), join(bin, name))
let descendant: number | undefined
after(async () => {
  if (descendant) process.kill(descendant)
  checkout.close()
  await scratch.close()
})

const FX_PIN = { model: "fx-model", effort: "high", provider: "opencode-go", runtimeVersion: "0.0.20" }
/** A Pi session costs the server many Git reads, so its records get fewer replacements. */
const FEW: unknown[] = [undefined, null, 7, "x"]
const JUNK: unknown[] = [undefined, null, 0, -1, "", " ", "x", [], {}]
let serial = 0
const uuid = () => "00000000-0000-4000-8000-" + (++serial).toString(16).padStart(12, "0")

/** Every copy of a record with one member removed or replaced by a value of another shape. */
function* damaged(value: unknown, junks: unknown[] = JUNK, path: (string | number)[] = []): Generator<{ label: string; apply: (copy: Json) => void }> {
  if (path.length) for (const junk of junks) yield { label: path.join(".") + "=" + JSON.stringify(junk), apply: copy => {
    let at: any = copy
    for (const key of path.slice(0, -1)) at = at[key]
    if (junk === undefined) delete at[path.at(-1)!]
    else at[path.at(-1)!] = structuredClone(junk)
  } }
  if (typeof value === "object" && value !== null) for (const key of Object.keys(value)) yield* damaged((value as Json)[key], junks, [...path, key])
}
function variants(record: Json, junks: unknown[] = JUNK): { label: string; record: Json }[] {
  return [{ label: "whole", record }, ...[...damaged(record, junks)].map(({ label, apply }) => {
    const copy = structuredClone(record)
    apply(copy)
    return { label, record: copy }
  })]
}

class Lanes {
  readonly labels = new Map<string, string>()
  readonly repo: Repo
  constructor() { this.repo = scratch.repo() }
  add(label: string, fields: Json | string): string {
    const id = "usrw_" + uuid()
    this.labels.set(id, label)
    writeFileSync(join(this.repo.directory, id + ".json"), typeof fields === "string" ? fields : JSON.stringify("id" in fields ? { ...fields, id: fields.id === "own" ? id : fields.id } : fields))
    return id
  }
  session(fields: Json = {}): Json {
    return {
      schema_version: 5, id: "own", cwd: this.repo.cwd, title: "Lane", task: "Do the task", tier: "worker",
      scope: { base_revision: this.repo.base, writable_paths: ["README"], acceptance_proof: "Run the check", attempt_limit: 2, stop_on: ["Scope change", "New dependency"] },
      plan: { kind: "codex-last", pi: [PI_MODEL], codex: CODEX_PIN, fx: FX_PIN, terminal: { providerID: "openrouter", id: "paid", variant: "low" } },
      attempts: 1, ...fields,
    }
  }
  run(pid: number, extra: Json = {}) {
    const output = join(this.repo.directory, uuid() + ".ndjson")
    return { pid, output, errors: output + ".stderr", started_at: "2026-11-09T00:00:00.000Z", ...extra }
  }
  codex(label: string, pid: number, lines: Parameters<typeof writeLog>[1] | null, fields: Json = {}, extra: Json = {}): void {
    const run = this.run(pid, extra)
    if (lines) writeLog(run.output, lines)
    this.add(label, this.session({ execution: { kind: "process", executor: "codex", selection: CODEX_PIN, run }, ...fields }))
  }
  fx(label: string, pid: number, transport: "cli" | "acp", change: { job?: (job: Json) => Json; receipt?: (receipt: Json) => unknown; native?: (native: Json) => Json; log?: Json; ledger?: unknown } = {}, fields: Json = {}): void {
    const run = this.run(pid), nonce = uuid(), fxHome = run.output + ".fx-home", native = "session_1"
    mkdirSync(join(fxHome, "sessions/v2", native), { recursive: true })
    writeFileSync(join(fxHome, "sessions/v2", native, "log.jsonl"), JSON.stringify({ v: 1, kind: "session_created", id: native, workspace: this.repo.cwd, role: "root", ...change.log }) + "\n{}\n")
    if (change.ledger !== undefined) writeFileSync(join(fxHome, "children-ledger.json"), JSON.stringify(change.ledger))
    const job: Json = { transport, nonce, cwd: this.repo.cwd, fxHome, selection: FX_PIN, output: run.output, errors: run.errors, wallMs: 1000, maxSteps: 9 }
    const receipt: Json = transport === "acp"
      ? { schema: 2, transport, nonce, supervisor_pid: pid, final_text: "proof\nACCEPTANCE: met", stderr: "", reason: "end_turn", termination: "verified", session_id: native,
          usage: { input_tokens: 5 }, inclusive_usage: { input_tokens: 9, output_tokens: 2 }, usage_source: "events", stop_reason: "odd" }
      : { schema: 1, nonce, supervisor_pid: pid, stderr: "", reason: "exit", signal: null, code: 0,
          stdout: JSON.stringify({ exit_code: 0, model: FX_PIN.model, session_id: native, final_output: "proof\nACCEPTANCE: met", usage: { input_tokens: 3, cost: 0.25 } }) }
    writeFileSync(run.output + ".job.json", JSON.stringify(change.job ? change.job(job) : job))
    if (transport === "acp") writeFileSync(run.output + ".native.json", JSON.stringify((change.native ?? (value => value))({ nonce, supervisor_pid: pid, session_id: native, child_pid: null })))
    writeFileSync(run.output, JSON.stringify(change.receipt ? change.receipt(receipt) : receipt))
    this.add(label, this.session({ execution: { kind: "process", executor: "fx", selection: FX_PIN, run }, ...fields }))
  }
  pi(label: string, pid: number, result: unknown, record: (record: Json) => unknown = value => value, fields: Json = {}): { output: string } {
    const id = "ses_" + (++serial).toString(16).padStart(32, "0"), output = join(this.repo.directory, id + ".result.json"), errors = join(this.repo.directory, id + ".stderr")
    const child = record({ id, title: "Pi", cwd: this.repo.cwd, model: PI_MODEL, readOnly: false, run: { pid, output, errors, started_at: "2026-11-09T00:00:00.000Z" } })
    writeFileSync(join(this.repo.directory, id + ".pi.json"), typeof child === "string" ? child : JSON.stringify(child))
    writeFileSync(errors, "first\nlast  \n")
    if (result !== undefined) writeFileSync(output, typeof result === "string" ? result : JSON.stringify(result))
    this.add(label, this.session({ execution: { kind: "pi", selection: PI_MODEL, session_id: id }, ...fields }))
    return { output }
  }
}

function comparable(snapshot: any): Json {
  const { observed_at: _at, ...rest } = structuredClone(snapshot)
  if (rest.usage !== "unknown") rest.usage.wall_ms = rest.usage.wall_ms === null ? null : "measured"
  if (rest.tool) rest.tool.running_ms = "measured"
  for (const key of ["error", "reason"]) if (typeof rest[key] === "string") rest[key] = rest[key].replace(/^(unreadable session record at \S+): [^]*$/, "$1")
  if (rest.execution_state === "unknown" && rest.tier !== "unknown") for (const key of ["error", "reason"]) rest[key] = typeof rest[key]
  return rest
}

async function assertSame(lanes: Lanes, env: Record<string, string> = {}): Promise<Json[]> {
  const listed: any[] = JSON.parse(execFileSync(join(checkout.root, launcher), ["campaign", "list", "--json", lanes.repo.root], {
    encoding: "utf8", maxBuffer: 1 << 28, env: { ...process.env, ...env },
  }))
  assert.deepEqual(listed.map(entry => entry.id), [...lanes.labels.keys()].sort())
  const deps = realDeps(optionalPiAdapter())
  const differences: unknown[] = []
  const path = process.env.PATH
  process.env.PATH = bin
  for (const entry of listed) {
    let served: unknown
    try { served = await inspectStored(lanes.repo.directory, entry.id, deps) } catch {
      assert.equal(entry.worktree_missing, true, lanes.labels.get(entry.id)!)
      continue
    }
    const expected = comparable(served), actual = comparable(entry)
    if (!isDeepStrictEqual(actual, expected)) {
      differences.push({ lane: lanes.labels.get(entry.id), ...Object.fromEntries(Object.keys({ ...expected, ...actual })
        .filter(key => !isDeepStrictEqual(actual[key], expected[key])).map(key => [key, { server: expected[key], xsh: actual[key] }])) })
    }
  }
  process.env.PATH = path
  assert.deepEqual(differences, [])
  return listed
}

test("both readers agree on every damaged member of a session record", async () => {
  const lanes = new Lanes(), gone = await scratch.gone()
  const run = lanes.run(gone)
  writeLog(run.output, codexResultLines("success", { finalText: "proof\nACCEPTANCE: met" }))
  const steer = { note: "focus", requested_at: "2026-01-01T00:00:00Z" }
  const full = lanes.session({
    execution: { kind: "process", executor: "codex", selection: CODEX_PIN, run: { ...run, proc_start: "1" } }, lane_branch: "lane", owner: { owner_id: uuid(), owner_generation: 2 },
    admitting_parent: "claude:one", fallback_reason: "Moved.", fallback_detail: "429", continuations: 1, steers: 2, cancel_requested: false,
    attempt_extensions: [{ added: 1, reason: "more", at: "now" }], last_steer: { ...steer, outcome: "completed", at: "later" },
    pending_steer: { ...steer, phase: "signaling", caller_pid: 4, previous_output: null, request_id: "r", planned_run: { output: "o", errors: "e", started_at: "s" } },
  })
  for (const { label, record } of variants(full)) lanes.add(label, record)
  const plans: Json[] = [
    { kind: "leaf", target: { executor: "codex", selection: CODEX_PIN } },
    { kind: "fx-fallback", fx: FX_PIN, fxGateway: { ...FX_PIN, provider: "gateway" }, codex: CODEX_PIN, pi: [PI_MODEL] },
    { kind: "codex-last", pi: [PI_MODEL], codex: CODEX_PIN, fxGateway: { ...FX_PIN, provider: "gateway" }, command: 1 },
  ]
  for (const plan of plans) for (const { label, record } of variants({ plan })) lanes.add(plan.kind + ": " + label, { ...full, ...record })
  for (const version of [1, 2, 3, 4, 5, 6]) for (const plan of plans) lanes.add("schema " + version, { ...full, schema_version: version, plan })
  for (const tier of ["scout", "mechanic", "worker", "expert", "god"]) for (const writable_paths of [[], ["README"], ["a", "a"], ["../a"], ["a/"], ["/a"], ["a*"], [".git/x"]])
    lanes.add(tier + " " + writable_paths, { ...full, tier, scope: { ...(full.scope as Json), writable_paths, network: true } })
  for (const model of ["fable", "openai/gpt-6-astra-high", "x".repeat(513)]) lanes.add(model, { ...full, execution: { ...(full.execution as Json), selection: { model, effort: "high" } } })
  for (const text of ["", "{", "null", "[]", "7", "{\"id\":1}"]) lanes.add("text " + text, text)
  await assertSame(lanes)
})

test("both readers agree on Codex runs", async () => {
  const lanes = new Lanes(), gone = await scratch.gone(), alive = scratch.alive(), start = processStartTime(alive)
  const parent = scratch.spawn("sh", ["-c", "sleep 600 & wait"]).pid!
  lanes.codex("a live run", alive, [toolQueued("Build")])
  lanes.codex("a live run with its identity", alive, [toolQueued("Build")], {}, { proc_start: start })
  lanes.codex("a reused PID", alive, [toolQueued("Build")], {}, { proc_start: "1" })
  lanes.codex("a live run with a child", parent, [toolQueued("Build")])
  lanes.codex("no log", gone, null)
  lanes.codex("cancelled", gone, [], { cancel_requested: true })
  const ends: [string, Json][] = [["success", { finalText: "proof\nACCEPTANCE: met", usage: { input_tokens: 4, cached_input_tokens: 1, output_tokens: 2 } }], ["success", {}],
    ["success", { finalText: "half\n`STOPPED_ON:` scope  change\n**ACCEPTANCE: not met**" }], ["success", { finalText: "STOPPED_ON: weather\nACCEPTANCE: not met" }],
    ["success", { finalText: "ACCEPTANCE: not met" }], ["success", { finalText: "é😀".repeat(4000) }], ["success", { sessionId: "" }],
    ["error", { error: { message: "429 Too Many Requests" } }], ["error", { error: "unknown model" }], ["error", { error: "boom" }], ["max_turns", {}]]
  for (const [subtype, extra] of ends) {
    lanes.codex(subtype + JSON.stringify(extra).slice(0, 60), gone, [toolQueued("Build"), codexResultLines(subtype, extra)])
    lanes.codex("cancelled " + subtype, gone, [codexResultLines(subtype, extra)], { cancel_requested: true, fallback_blocked: "Blocked." })
  }
  lanes.codex("hostile lines", gone, ["", "{", "null", "7", '"turn.completed"', "[]", { type: 1 }, { type: "event", event: 7 }, { type: "event", event: { type: "tool_queued" } },
    { type: "event", event: { type: "tool_queued", toolName: "x", input: { command: ["a", 1] } } }, codexResultLines("success", { finalText: "ok" }), "{\"type\":\"turn.comp"])
  const filler = { type: "item.completed", item: { type: "reasoning", text: "x".repeat(1000) } }
  lanes.codex("a log beyond the read limit", gone, [codexResultLines("success", { finalText: "old" }), ...Array(1500).fill(filler), codexResultLines("success", { finalText: "new" })])
  for (const exit of [{ code: 1, signal: null }, { code: 129, signal: null }, { code: 130, signal: null }, { code: 137, signal: null }, { code: 143, signal: null }, { code: 134, signal: null }, { code: null, signal: "SIGSEGV" }, { code: null, signal: "SIGTERM" }, { code: null, signal: null }, { code: 1.5, signal: null }, { code: 1, signal: null, pid: 1 }]) {
    const run = lanes.run(gone)
    writeLog(run.output, [{ type: "thread.started", thread_id: "t" }])
    writeFileSync(run.output + ".exit.json", JSON.stringify({ pid: gone, ...exit }))
    lanes.add("exit " + JSON.stringify(exit), lanes.session({ execution: { kind: "process", executor: "codex", selection: CODEX_PIN, run } }))
  }
  for (const executor of ["codex", "fx", "pi"]) for (const admitting of [true, false])
    lanes.add("transition to " + executor, lanes.session({ fallback_reason: "Moved.", execution: { kind: "transition", to: { executor, selection: executor === "fx" ? FX_PIN : executor === "pi" ? PI_MODEL : CODEX_PIN, admitting } } }))
  const ownerRecord = { owner_generation: 3, pid: alive, proc_start: start }
  for (const change of [{}, { pid: gone }, { proc_start: "1" }, { proc_start: null }, { pid: 0 }, { owner_generation: "3" }, { owner_id: "other" }, null]) {
    const owner_id = uuid()
    mkdirSync(join(lanes.repo.directory, "owner"), { recursive: true })
    if (change) writeFileSync(join(lanes.repo.directory, "owner", owner_id + ".json"), JSON.stringify({ owner_id, ...ownerRecord, ...change }))
    lanes.codex("owner " + JSON.stringify(change), gone, codexResultLines("success", {}), { owner: { owner_id, owner_generation: 3 } })
  }
  const listed: any[] = await assertSame(lanes)
  descendant = listed.find(entry => entry.tool)?.tool.pid
  assert.ok(descendant, "a live child is reported")
  assert.deepEqual([...new Set(listed.map(entry => entry.owner_active))].sort(), [false, true, "unknown"].sort())
  assert.ok(new Set(listed.map(entry => entry.execution_state)).size >= 8, "the runs cover most states")
  writeFileSync(join(lanes.repo.cwd, "README"), "changed\n")
  writeFileSync(join(lanes.repo.cwd, "stray"), "")
  await assertSame(lanes)
  git(lanes.repo.cwd, "add", ".")
  git(lanes.repo.cwd, "commit", "-qm", "change")
  const branch = git(lanes.repo.cwd, "branch", "--show-current")
  for (const lane_branch of [branch, "other", null]) lanes.codex("on " + lane_branch, gone, codexResultLines("success", { finalText: "ACCEPTANCE: met" }), { lane_branch })
  lanes.codex("scout", gone, codexResultLines("success", {}), { tier: "scout", scope: { ...(lanes.session().scope as Json), writable_paths: [] } })
  lanes.codex("no worktree", gone, codexResultLines("success", {}), { cwd: join(scratch.path, "absent") })
  await assertSame(lanes)
})

test("only what the worker itself runs counts as its tool, so a silent worker is stalled", async () => {
  const lanes = new Lanes(), started: number[] = [], path = process.env.PATH, workers = join(scratch.path, "workers")
  mkdirSync(workers)
  execFileSync("mkfifo", [join(workers, "never")])
  const starters: Record<string, (worker: string) => Json & { pid: number; output: string; errors: string }> = {
    codex: worker => {
      renameSync(worker, join(workers, "codex"))
      process.env.PATH = workers + ":" + path
      try {
        return startCodex({ directory: lanes.repo.cwd, logDirectory: lanes.repo.directory, prompt: "do work", selection: CODEX_PIN, access: { kind: "write" } })
      } finally { process.env.PATH = path }
    },
  }
  for (const supervisor of ["process-supervisor.ts", "fx-acp-supervisor.ts"]) starters[supervisor] = worker => {
    const run = lanes.run(0), job = run.output + ".job.json"
    writeFileSync(job, JSON.stringify({ nonce: uuid(), executable: worker, args: [], cwd: lanes.repo.cwd, env: process.env, wallMs: 600000, output: run.output, errors: run.errors,
      prompt: "do work", acp_log: run.output + ".acp.log", events: run.output + ".events", selection: FX_PIN, ungated_tools: [], maxSteps: 9 }))
    const child = spawn(process.execPath, [join(checkout.source, supervisor), job], { detached: true, stdio: "ignore" })
    return { ...run, pid: child.pid!, proc_start: processStartTime(child.pid!) }
  }
  const ran: { label: string; id: string; run: { output: string; errors: string }; tool: string | null }[] = []
  async function launch(name: string, label: string, body: string, tool: string | null): Promise<void> {
    const worker = join(workers, uuid()), ready = worker + ".ready"
    writeFileSync(worker, "#!/bin/sh\n" + body + ": > " + ready + "\nread -r line < " + join(workers, "never") + "\n", { mode: 0o755 })
    const run = starters[name]!(worker), codex = name === "codex"
    started.push(run.pid)
    ran.push({ label, run, tool, id: lanes.add(label, lanes.session({ execution: { kind: "process", executor: codex ? "codex" : "fx", selection: codex ? CODEX_PIN : FX_PIN, run } })) })
    for (let tries = 0; !existsSync(ready); tries++) {
      assert.ok(tries < 500, label + " did not start")
      await new Promise(resolve => setTimeout(resolve, 20))
    }
  }
  try {
    for (const name of Object.keys(starters)) {
      await launch(name, name + " without a child", "", null)
      await launch(name, name + " with a tool server", "sh -c 'sleep 61; :' /src/codex-scout.ts &\nsh -c 'sleep 61; :' /src/fx-children-mcp.ts x &\n", null)
      await launch(name, name + " with a tool", "sleep 60 &\n", "sleep 60")
    }
    const quiet = Math.floor(Date.now() / 1000) - 3 * 3600
    for (const { id, run } of ran) for (const file of [run.output, run.errors, join(lanes.repo.directory, id + ".json")]) if (existsSync(file)) utimesSync(file, quiet, quiet)
    const listed: any[] = await assertSame(lanes)
    for (const { id, label, tool } of ran) assert.equal(listed.find(entry => entry.id === id).tool?.command ?? null, tool, label)
    for (const { id, label } of ran.filter(({ label }) => label.endsWith("without a child"))) {
      const watched = spawnSync(join(checkout.root, launcher), ["watch", lanes.repo.root, id, "1"], { encoding: "utf8", timeout: 20000 })
      assert.match(watched.stdout, /^stalled: no executor output for 1[78]\d min/, label)
      assert.equal(watched.status, 2)
    }
  } finally {
    for (const pid of started) process.kill(-pid, "SIGKILL")
  }
})

test("a Pi title and result cut inside a character leave every Pi session readable", async () => {
  const lanes = new Lanes(), gone = await scratch.gone(), pi = piPort({ switches: ALL_HARNESSES })
  const result = { state: "succeeded" as const, error: null, sessionFile: "s", runId: "r", usage: null }
  lanes.pi("another session", gone, { ...result, text: "whole" })
  persist(lanes.pi("a cut result", gone, undefined).output, { ...result, text: "cut \ud83d" })
  const created = await pi.create({ cwd: lanes.repo.cwd, label: "cut \ud83d", readOnly: false, model: PI_MODEL })
  lanes.add("a cut title", lanes.session({ execution: { kind: "pi", selection: PI_MODEL, session_id: created.id } }))
  const listed: any[] = await assertSame(lanes)
  assert.deepEqual(listed.map(entry => entry.execution_state), ["succeeded", "succeeded", "blocked_admission"])
})

test("both readers agree on FX runs and their damaged records", async () => {
  const lanes = new Lanes(), gone = await scratch.gone(), absent = { cwd: join(scratch.path, "absent") }
  for (const transport of ["cli", "acp"] as const) {
    lanes.fx("alive", scratch.alive(), transport)
    let job: Json = {}, receipt: Json = {}, native: Json = {}
    lanes.fx("whole", gone, transport, { job: value => job = value, receipt: value => receipt = value, native: value => native = value })
    for (const { label, apply } of damaged(job)) lanes.fx("job " + label, gone, transport, { job: value => { apply(value = structuredClone(value)); return value } }, absent)
    for (const { label, apply } of damaged(receipt)) if (!/^(reason|signal|code|stop_reason)=[[{]/.test(label)) lanes.fx("receipt " + label, gone, transport, { receipt: value => { apply(value = structuredClone(value)); return value } }, absent)
    for (const { label, apply } of damaged(native)) lanes.fx("native " + label, gone, transport, { native: value => { apply(value = structuredClone(value)); return value } }, absent)
    for (const log of [{ v: 2 }, { id: "other" }, { workspace: "/" }, { role: "child" }]) lanes.fx("log " + JSON.stringify(log), gone, transport, { log })
    for (const reason of ["cancelled", "deadline", "exhausted", "step_limit", "permission", "policy", "pin_mismatch", "stream_error", "exit", "odd"])
      lanes.fx("reason " + reason, gone, transport, { receipt: value => ({ ...value, reason, stream_error: "429", policy_violation: "web_fetch" }) })
    for (const quota_resets_at of ["2026-12-30T21:55:50.000Z", "2026-12-30", "soon", 7, null])
      lanes.fx("exhausted until " + quota_resets_at, gone, transport, { receipt: value => ({ ...value, reason: "exhausted", quota_resets_at }) })
    lanes.fx("resumed", gone, transport, { job: value => ({ ...value, resume: "session_1" }) })
    lanes.fx("resumed another", gone, transport, { job: value => ({ ...value, resume: "session_2" }) })
  }
  for (const result of [{ tool_calls: [{ name: "web_fetch" }] }, { final_output: " " }, { exit_code: 1 }, { session_id: "x" }, { model: "x" }, { usage: 7 }])
    lanes.fx("result " + JSON.stringify(result), gone, "cli", { receipt: value => ({ ...value, stdout: JSON.stringify({ ...JSON.parse(value.stdout as string), ...result }) }) })
  await assertSame(lanes)
})

test("both readers agree on Pi sessions, their damaged records and their questions", async () => {
  const lanes = new Lanes(), gone = await scratch.gone(), alive = scratch.alive(), temp = join(scratch.path, "pi-temp")
  const success = { state: "succeeded", text: "proof\nACCEPTANCE: met", error: null, sessionFile: "/tmp/s", runId: "run-1",
    usage: { input: 4, output: 2, cacheRead: 9, cost: { total: 0.5 }, totalFromProvider: true } }
  let whole: Json = {}
  lanes.pi("whole", gone, success, value => whole = value)
  for (const { label, apply } of damaged(whole, FEW)) if (!label.startsWith("run.pid=") || label === "run.pid=undefined") lanes.pi("record " + label, gone, success, value => { apply(value = structuredClone(value)); return value })
  for (const { label, record } of variants(success, FEW)) lanes.pi("result " + label, gone, record)
  for (const text of [undefined, "", "{", "null"]) lanes.pi("result text " + text, gone, text)
  for (const state of ["failed", "cancelled", "timed_out"]) lanes.pi(state, gone, { ...success, state, error: "429 quota" }, undefined, { fallback_reason: "Moved." })
  for (const usage of [{ cost: 0.5 }, { cost: 1, totalFromProvider: true }, { cost: { total: 2, totalFromProvider: true } }, { tokens: { input: 1 } }]) lanes.pi("usage", gone, { ...success, usage })
  lanes.pi("admitting", gone, success, value => ({ ...value, admitting: true }))
  lanes.pi("a survivor of a cancellation", gone, success, value => ({ ...value, run: { ...(value.run as Json), tree: [null, 7, { pid: alive, proc_start: processStartTime(alive) }] } }))
  lanes.pi("a reused survivor", gone, success, value => ({ ...value, run: { ...(value.run as Json), tree: [{ pid: alive, proc_start: "1" }] } }))
  lanes.pi("primary worktree", gone, success, undefined, { cwd: lanes.repo.root })
  lanes.pi("absent worktree", gone, success, undefined, { cwd: join(scratch.path, "absent") })
  lanes.add("bad Pi ID", lanes.session({ execution: { kind: "pi", selection: PI_MODEL, session_id: "../x" } }))
  lanes.add("no Pi record", lanes.session({ execution: { kind: "pi", selection: PI_MODEL, session_id: "ses_" + "f".repeat(32) } }))
  const asking = lanes.pi("asking", alive, undefined)
  writeFileSync(asking.output.replace(".result.json", ".admission.json"), JSON.stringify({ runId: "run_q" }))
  const requests = join(temp, "supervisor-channels", "run_q-worker-0", "requests")
  mkdirSync(requests, { recursive: true })
  const request = { type: "subagent.supervisor.request", id: "q1", reason: "need_decision", message: "Which  order?\n", createdAt: 1_780_000_000_000.5, expiresAt: 4_000_000_000_000, expectsReply: true }
  for (const [index, { record }] of variants(request).entries()) writeFileSync(join(requests, index ? "q" + index + "x.json" : "q1.json"), JSON.stringify({ ...record, id: index && record.id === "q1" ? "q" + index + "x" : record.id }))
  mkdirSync(join(dirname(requests), "replies"))
  writeFileSync(join(dirname(requests), "replies", "q9x.json"), "{}")
  const previous = process.env.PI_SUBAGENTS_TEMP_ROOT
  process.env.PI_SUBAGENTS_TEMP_ROOT = temp
  try {
    const listed: any[] = await assertSame(lanes)
    assert.ok(listed.some(entry => entry.pending_questions.length > 3 && entry.attention === "needs_attention"))
    const hidden = new Lanes()
    hidden.pi("beside a damaged record", gone, success)
    hidden.codex("beside a damaged Pi record", gone, codexResultLines("success", {}))
    writeFileSync(join(hidden.repo.directory, "ses_" + "e".repeat(32) + ".pi.json"), "{")
    assert.deepEqual((await assertSame(hidden)).map(entry => entry.execution_state), ["unknown", "succeeded"])
  } finally {
    if (previous === undefined) delete process.env.PI_SUBAGENTS_TEMP_ROOT
    else process.env.PI_SUBAGENTS_TEMP_ROOT = previous
  }
})

test("XSH releases the leases the server writes, and only when the server would", async () => {
  const gone = await scratch.gone(), success = codexResultLines("success", { finalText: "ACCEPTANCE: met" })
  const released = async (label: string, wanted: boolean, prepare: (lanes: Lanes) => void, lease: (path: string, id: string) => void = () => {}) => {
    for (const command of ["inspect", "watch", "server"]) {
      const lanes = new Lanes(), { directory, cwd, root } = lanes.repo
      prepare(lanes)
      const id = [...lanes.labels.keys()][0]!, path = worktreeLeasePath(directory, cwd)
      claimWorktree(directory, cwd, id)
      lease(path, id)
      if (command === "server") {
        const session = decodeSession(JSON.parse(readFileSync(join(directory, id + ".json"), "utf8")), cwd, id)
        const { state } = await observeExecution(session, directory, realDeps(optionalPiAdapter()))
        try { releaseOwnTerminalLease(directory, session, state) } catch { /* a damaged lease stays */ }
      } else spawnSync(join(checkout.root, launcher), command === "watch" ? ["watch", "--state", root, id] : ["inspect", root, id])
      assert.equal(existsSync(path), !wanted, command + ": " + label)
      if (wanted) claimWorktree(directory, cwd, "usrw_" + uuid())
    }
  }
  await released("an ended run", true, lanes => lanes.codex("", gone, success))
  await released("a crashed run", true, lanes => lanes.codex("", gone, []))
  await released("a cancelled run", true, lanes => lanes.codex("", gone, [], { cancel_requested: true }))
  await released("a live run", false, lanes => lanes.codex("", scratch.alive(), success))
  await released("a Pi run that ended without a result", false, lanes => { lanes.pi("", gone, undefined) })
  await released("an interrupted transition", false, lanes => { lanes.add("", lanes.session({ execution: { kind: "transition", to: { executor: "codex", selection: CODEX_PIN } } })) })
  await released("an FX run without children", true, lanes => lanes.fx("", gone, "acp"))
  await released("an FX run with an unreadable ledger", false, lanes => lanes.fx("", gone, "acp", { ledger: { schema: 2, children: [] } }))
  await released("an FX run with an uncertain child", false, lanes => lanes.fx("", gone, "acp", { ledger: { schema: 1, children: [{ child_id: "c", spawn: "uncertain", selection: FX_PIN }] } }))
  const written = (change: Json) => (path: string, id: string) => writeFileSync(join(path, "owner.json"), JSON.stringify({ version: 1, cwd: dirname(dirname(dirname(path))) + "/.work/wt/a", session_id: id, ...change }))
  const ended = (lanes: Lanes) => lanes.codex("", gone, success)
  await released("a rewritten lease", true, ended, written({}))
  await released("another session's lease", false, ended, written({ session_id: "usrw_" + uuid() }))
  await released("a lease for another worktree", false, ended, written({ cwd: "/" }))
  await released("a lease of another version", false, ended, written({ version: 2 }))
  await released("a release that stopped halfway", false, ended, path => rmSync(join(path, "owner.json")))
  await released("a lease that is a link", false, ended, path => { renameSync(path, path + ".real"); symlinkSync(path + ".real", path) })
})
