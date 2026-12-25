import test from "node:test"
import assert from "node:assert/strict"
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs"
import { hostname, tmpdir } from "node:os"
import { join } from "node:path"
import { BUSY_EXIT, HostAdmissionError, HostBudgetBusyError, launchWhenAdmitted, refusalReason, waitingForBudget, WORKER_BUDGET, workerCommand } from "../src/admission.ts"
import { cancelCodex, codexResult, codexSession } from "../src/codex.ts"
import { piPort } from "../src/pi-port.ts"
import { ROOT_PLANS } from "../src/policy.ts"
import { ALL_HARNESSES, makeHybridBridge, piAdapter, startCodex } from "./harness-fixtures.ts"
import { PI_MODEL, Scratch } from "./worker-fixtures.ts"

const delay = () => new Promise((resolve) => setTimeout(resolve, 10))
const ADMISSION_ENV = ["USR_ADMISSION", "USR_ADMISSION_TREE", "USR_ADMISSION_LAUNCHER", "USR_ADMISSION_REGISTRY", "XDG_RUNTIME_DIR", "XDG_STATE_HOME", "FAKE_LAUNCHER_STATUS", "PATH"] as const

/** A stand-in for doas smolrunners-launcher: records its arguments, then refuses or execs the command after --. */
const FAKE_LAUNCHER = `#!/bin/sh
printf '%s\\n' "$@" >>"$FAKE_LAUNCHER_LOG"
if [ -n "\${FAKE_LAUNCHER_STATUS:-}" ]; then
  echo "launcher: fake refusal" >&2
  exit "$FAKE_LAUNCHER_STATUS"
fi
while [ "$#" -gt 0 ] && [ "$1" != -- ]; do shift; done
shift
exec "$@"
`

/** awaitAdmission reads the child's state from /proc, and the budget tree exists only on Linux. */
const LEAF_START = { skip: process.platform === "linux" ? false : "starting in a leaf needs /proc" }

type Host = { root: string; tree: string; log: string; bin: string; restore(): void }

function declare(root: string, limits: object): string {
  const path = join(root, "hosts.json")
  writeFileSync(path, JSON.stringify({ hosts: [{ name: hostname().split(".")[0], reconcile: [], ...limits }], kind: "usr-hosts", schema: 1 }))
  return path
}

function host(status?: number): Host {
  const root = mkdtempSync(join(tmpdir(), "admission-")), tree = join(root, "experimental"), bin = join(root, "bin"), log = join(root, "launcher.log")
  mkdirSync(join(tree, "agent"), { recursive: true })
  mkdirSync(bin)
  mkdirSync(join(root, "run"))
  writeFileSync(join(root, "launcher"), FAKE_LAUNCHER, { mode: 0o755 })
  const saved = Object.fromEntries(ADMISSION_ENV.map(key => [key, process.env[key]]))
  delete process.env.USR_ADMISSION
  process.env.USR_ADMISSION_TREE = tree
  process.env.USR_ADMISSION_LAUNCHER = join(root, "launcher")
  process.env.USR_ADMISSION_REGISTRY = declare(root, { memory_reserved: null, cpu_lanes: null })
  process.env.XDG_RUNTIME_DIR = join(root, "run")
  process.env.XDG_STATE_HOME = "/dev/null"
  process.env.FAKE_LAUNCHER_LOG = log
  if (status === undefined) delete process.env.FAKE_LAUNCHER_STATUS
  else process.env.FAKE_LAUNCHER_STATUS = String(status)
  process.env.PATH = bin + ":" + saved.PATH
  return {
    root, tree, log, bin,
    restore() {
      for (const key of ADMISSION_ENV) {
        const value = saved[key]
        if (value === undefined) delete process.env[key]
        else process.env[key] = value
      }
      delete process.env.FAKE_LAUNCHER_LOG
      rmSync(root, { recursive: true, force: true })
    },
  }
}

/** A df that reports this many free KiB. */
function fakeDf(h: Host, free: number): void {
  writeFileSync(join(h.bin, "df"), `#!/bin/sh\nprintf 'Filesystem 1024-blocks Used Available Capacity Mounted on\\n/dev/x 9 9 ${free} 99%% /\\n'\n`, { mode: 0o755 })
}

function fakeCodex(h: Host): string {
  const marker = join(h.root, "codex.marker")
  writeFileSync(join(h.bin, "codex"), `#!/bin/sh
printf '%s %s\\n' "$PPID" "$USR_SCOPED_WORKER" >${JSON.stringify(marker)}
printf '{"type":"thread.started","thread_id":"thread-1"}\\n{"type":"item.completed","item":{"type":"agent_message","text":"done"}}\\n{"type":"turn.completed"}\\n'
`, { mode: 0o755 })
  return marker
}

function request(root: string) {
  return { directory: root, logDirectory: root, prompt: "work", selection: { model: "gpt-6.1-terra", effort: "high" }, access: { kind: "write" } } as const
}

test("a codex worker starts in its own budgeted leaf, under the process that records its exit", LEAF_START, async () => {
  const h = host()
  try {
    const marker = fakeCodex(h)
    const run = startCodex(request(h.root))
    let state = codexResult(run).state
    for (let i = 0; i < 300 && state === "running"; i++) { await delay(); state = codexResult(run).state }
    assert.equal(state, "succeeded")
    const launched = readFileSync(h.log, "utf8").split("\n")
    const cgroup = launched[launched.indexOf("--cgroup") + 1] ?? ""
    assert.ok(cgroup.startsWith(join(h.tree, "agent", "bridge-codex-")), cgroup)
    assert.equal(launched[launched.indexOf("--memory-max") + 1], WORKER_BUDGET.memoryMax)
    assert.equal(launched[launched.indexOf("--pids-max") + 1], String(WORKER_BUDGET.pidsMax))
    assert.equal(readFileSync(marker, "utf8"), run.pid + " 1\n", "Codex is the child of the spawned PID, which records its exit, and has the worker environment")
    assert.deepEqual(readdirSync(join(h.root, "run", "agent-admit")), [], "the environment FIFO is gone")
    assert.deepEqual(readdirSync(h.root).filter(name => name.endsWith(".admitted")), [], "the ready marker is consumed")
  } finally { h.restore() }
})

test("a full budget refuses the worker before it starts", () => {
  const h = host(75)
  try {
    const marker = fakeCodex(h)
    assert.throws(() => startCodex(request(h.root)), (error: unknown) => error instanceof HostBudgetBusyError && /launcher: fake refusal/.test(error.message))
    assert.equal(existsSync(marker), false, "no unbudgeted worker started")
  } finally { h.restore() }
})

test("only a busy host is asked again, and only inside a waiting operation", async () => {
  const launches = (failure: Error, refusals: number) => {
    const seen = { asked: 0 }
    return { seen, launch: () => { if (++seen.asked <= refusals) throw failure; return "started" } }
  }
  const busy = new HostBudgetBusyError("busy")
  const outside = launches(busy, 1)
  await assert.rejects(launchWhenAdmitted(outside.launch), busy)
  assert.equal(outside.seen.asked, 1)
  const wait = { windowMs: 5_000, retryMs: 1 }
  const inside = launches(busy, 2)
  assert.equal(await waitingForBudget(wait, () => launchWhenAdmitted(inside.launch)), "started")
  assert.equal(inside.seen.asked, 3)
  const final = new HostAdmissionError("never fits"), refused = launches(final, 1)
  await assert.rejects(waitingForBudget(wait, () => launchWhenAdmitted(refused.launch)), final)
  assert.equal(refused.seen.asked, 1)
  const full = launches(busy, Infinity)
  await assert.rejects(waitingForBudget({ windowMs: 200, retryMs: 150 }, () => launchWhenAdmitted(full.launch)), busy)
  assert.equal(full.seen.asked, 2)
})

test("a refusal's reason is the last line of what the launcher wrote", () => {
  assert.equal(refusalReason("note\nagent-admit: the filesystem of /w has 9M free, below this host's floor of 1G; codex did not start\n"),
    "the filesystem of /w has 9M free, below this host's floor of 1G")
  assert.equal(refusalReason(""), "")
})

test("another launcher failure is an admission error, not an unbudgeted start", () => {
  const h = host(2)
  try {
    const marker = fakeCodex(h)
    assert.throws(() => startCodex(request(h.root)), (error: unknown) => error instanceof HostAdmissionError && !(error instanceof HostBudgetBusyError))
    assert.equal(existsSync(marker), false)
  } finally { h.restore() }
})

/** The refusal of a worker on this host, checked to be final: not a busy budget, and nothing ran. */
function finalRefusal(h: Host): string {
  const marker = fakeCodex(h)
  let message = ""
  assert.throws(() => startCodex(request(h.root)), (error: unknown) => {
    message = error instanceof Error ? error.message : ""
    return error instanceof HostAdmissionError && !(error instanceof HostBudgetBusyError)
  })
  assert.equal(existsSync(marker), false, "no unbudgeted worker started")
  assert.equal(existsSync(h.log), false, "the launcher was not asked")
  return message
}

test("a disk below the host's floor refuses a worker as busy, with or without a tree", LEAF_START, () => {
  const h = host()
  try {
    const marker = fakeCodex(h)
    declare(h.root, { memory_reserved: null, cpu_lanes: null, disk_free_min: "1G" })
    fakeDf(h, 1024 * 1024 - 1)
    const busy = (error: unknown) => error instanceof HostBudgetBusyError && /free, below this host's floor/.test(error.message)
    assert.throws(() => startCodex(request(h.root)), busy)
    process.env.USR_ADMISSION_TREE = join(h.root, "absent")
    assert.throws(() => startCodex(request(h.root)), busy)
    assert.equal(existsSync(marker), false, "no worker started")
    assert.equal(existsSync(h.log), false, "the launcher was not asked")
  } finally { h.restore() }
})

test("a host whose limit is below a worker's budget says so instead of asking to retry", LEAF_START, () => {
  const h = host()
  try {
    writeFileSync(join(h.tree, "memory.max"), "67108864\n")
    const message = finalRefusal(h)
    assert.match(message, /can never hold a bridge worker.*4G.*another host instead of retrying/)
    assert.doesNotMatch(message, /retry when/i)
  } finally { h.restore() }
})

test("a host that declares limits it does not enforce starts no worker", LEAF_START, () => {
  const h = host()
  try {
    process.env.USR_ADMISSION_TREE = join(h.root, "absent")
    declare(h.root, { memory_reserved: "1K", cpu_lanes: null })
    assert.match(finalRefusal(h), /limits are not enforced/)
    writeFileSync(join(h.root, "hosts.json"), "{")
    assert.match(finalRefusal(h), /not readable/)
  } finally { h.restore() }
})

test("the bridge's environment decides admission, even for a worker environment built from scratch", () => {
  const h = host()
  try {
    const worker = { HOME: join(h.root, "fx-home") }
    const admitted = workerCommand("fx", ["ask"], "leaf", h.root, worker)
    assert.equal(admitted.kind, "admitted")
    assert.deepEqual(admitted.env, { ...worker, USR_ADMISSION_TREE: h.tree, USR_ADMISSION_LAUNCHER: join(h.root, "launcher"), USR_ADMISSION_REGISTRY: join(h.root, "hosts.json") })
    process.env.USR_ADMISSION = "off"
    assert.deepEqual(workerCommand("fx", ["ask"], "leaf", h.root, worker), { kind: "direct", executable: "fx", args: ["ask"], env: worker })
    delete process.env.USR_ADMISSION
    process.env.USR_ADMISSION_TREE = join(h.root, "absent")
    assert.deepEqual(workerCommand("fx", ["ask"], "leaf", h.root, worker), { kind: "direct", executable: "fx", args: ["ask"], env: worker })
  } finally { h.restore() }
})

function piWorker(root: string): string {
  const worker = join(root, "pi-worker.mjs")
  writeFileSync(worker, `import { readFileSync, writeFileSync } from "node:fs"
const job = JSON.parse(readFileSync(process.argv[2], "utf8"))
writeFileSync(job.resultPath + ".fixture", JSON.stringify({ pid: process.pid, scoped: process.env.USR_SCOPED_WORKER }))
`)
  return worker
}

test("a Pi worker is admitted into its leaf, and a busy budget leaves its session ready to retry", LEAF_START, async () => {
  const scratch = new Scratch()
  const h = host()
  try {
    const repo = scratch.repo(), port = piPort({ workerPath: piWorker(h.root), switches: ALL_HARNESSES })
    const created = await port.create({ cwd: repo.cwd, label: "admitted", readOnly: false, model: PI_MODEL })
    await port.prompt({ sessionID: created.id, cwd: repo.cwd, text: "run" })
    const saved = JSON.parse(readFileSync(join(repo.directory, created.id + ".pi.json"), "utf8"))
    const fixture = saved.run.output + ".fixture"
    for (let i = 0; i < 300 && !existsSync(fixture); i++) await delay()
    assert.deepEqual(JSON.parse(readFileSync(fixture, "utf8")), { pid: saved.run.pid, scoped: "1" })
    assert.match(readFileSync(h.log, "utf8"), new RegExp("--cgroup\\n" + join(h.tree, "agent", "bridge-pi-")))
    process.env.FAKE_LAUNCHER_STATUS = "75"
    const refused = await port.create({ cwd: repo.cwd, label: "refused", readOnly: false, model: PI_MODEL })
    await assert.rejects(port.prompt({ sessionID: refused.id, cwd: repo.cwd, text: "run" }), HostBudgetBusyError)
    assert.equal((await port.active({ cwd: repo.cwd, orAdmitting: true })).includes(refused.id), false, "a refused launch is not possibly live")
  } finally { h.restore(); await scratch.close() }
})

test("a fallback gives back the ended worker's leaf before it asks for its own", LEAF_START, async () => {
  const scratch = new Scratch()
  const h = host()
  try {
    writeFileSync(join(h.root, "launcher"), `#!/bin/sh
for leaf in ${JSON.stringify(join(h.tree, "agent"))}/*/; do
  if [ -d "$leaf" ]; then echo "launcher: no room" >&2; exit ${BUSY_EXIT}; fi
done
mkdir "$2"
while [ "$1" != -- ]; do shift; done
shift
exec "$@"
`, { mode: 0o755 })
    writeFileSync(join(h.bin, "codex"), `#!/bin/sh
printf '{"type":"thread.started","thread_id":"thread-1"}\\n{"type":"turn.failed","error":{"message":"quota exhausted"}}\\n'
exit 1
`, { mode: 0o755 })
    const repo = scratch.repo(), port = piPort({ workerPath: piWorker(h.root), switches: ALL_HARNESSES })
    const models = async () => [{ id: PI_MODEL.id, providerID: PI_MODEL.providerID, variants: [{ id: "high" }], enabled: true, status: "active" }]
    const codex = { available: () => true, start: startCodex, status: codexResult, cancel: cancelCodex, session: codexSession }
    const bridge = makeHybridBridge(piAdapter({ ...port, models }), codex,
      () => ({ ...ROOT_PLANS.worker, kind: "fx-fallback", pi: [PI_MODEL], fx: { provider: "fixture", model: "fixture", effort: "high", runtimeVersion: "0.0.21" } }))
    const task = await bridge.start(repo.cwd, "falls back", "worker",
      { base_revision: repo.base, writable_paths: ["README"], acceptance_proof: "fixture", attempt_limit: 1, stop_on: "never" }, "Edit README")
    assert.equal(task.backend, "codex")
    let status = await bridge.status(repo.cwd, task.session_id)
    for (let i = 0; i < 300 && status.backend === "codex" && status.state === "running"; i++) { await delay(); status = await bridge.status(repo.cwd, task.session_id) }
    assert.equal(status.backend, "pi", status.fallback_notice ?? status.state)
    assert.equal(readdirSync(join(h.tree, "agent")).filter(name => name.startsWith("bridge-codex-")).length, 0)
  } finally { h.restore(); await scratch.close() }
})

test("a refused Pi resume keeps the finished run's result", LEAF_START, async () => {
  const scratch = new Scratch()
  const h = host()
  try {
    const workerPath = join(h.root, "finishing-worker.mjs")
    writeFileSync(workerPath, `import { readFileSync, writeFileSync } from "node:fs"
const job = JSON.parse(readFileSync(process.argv[2], "utf8"))
writeFileSync(job.resultPath, JSON.stringify({ state: "succeeded", runId: "run", sessionFile: job.sessionDir + "/session.jsonl" }))
`)
    const repo = scratch.repo(), port = piPort({ workerPath, switches: ALL_HARNESSES })
    const session = await port.create({ cwd: repo.cwd, label: "resumed", readOnly: false, model: PI_MODEL })
    const run = () => port.prompt({ sessionID: session.id, cwd: repo.cwd, text: "run" })
    const outcome = async () => (await port.get({ sessionID: session.id, cwd: repo.cwd })).outcome
    const finished = async () => { for (let i = 0; i < 300 && await outcome() !== "succeeded"; i++) await delay() }
    await run()
    await finished()
    process.env.FAKE_LAUNCHER_STATUS = "75"
    await assert.rejects(run(), HostBudgetBusyError)
    assert.equal(await outcome(), "succeeded")
    delete process.env.FAKE_LAUNCHER_STATUS
    await run()
    await finished()
    assert.equal(await outcome(), "succeeded")
  } finally { h.restore(); await scratch.close() }
})
