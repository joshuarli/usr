import test from "node:test"
import assert from "node:assert/strict"
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { HostAdmissionError, HostBudgetBusyError, WORKER_BUDGET, workerCommand } from "../src/admission.ts"
import { codexResult } from "../src/codex.ts"
import { piPort } from "../src/pi-port.ts"
import { ALL_HARNESSES, startCodex } from "./harness-fixtures.ts"
import { PI_MODEL, Scratch } from "./worker-fixtures.ts"

const delay = () => new Promise((resolve) => setTimeout(resolve, 10))
const ADMISSION_ENV = ["USR_ADMISSION", "USR_ADMISSION_TREE", "USR_ADMISSION_LAUNCHER", "XDG_RUNTIME_DIR", "FAKE_LAUNCHER_STATUS", "PATH"] as const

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
  process.env.XDG_RUNTIME_DIR = join(root, "run")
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

function fakeCodex(h: Host): string {
  const marker = join(h.root, "codex.marker")
  writeFileSync(join(h.bin, "codex"), `#!/bin/sh
printf '%s %s\\n' "$$" "$USR_SCOPED_WORKER" >${JSON.stringify(marker)}
printf '{"type":"thread.started","thread_id":"thread-1"}\\n{"type":"item.completed","item":{"type":"agent_message","text":"done"}}\\n{"type":"turn.completed"}\\n'
`, { mode: 0o755 })
  return marker
}

function request(root: string) {
  return { directory: root, logDirectory: root, prompt: "work", selection: { model: "gpt-6.1-terra", effort: "high" }, access: { kind: "write" } } as const
}

test("a codex worker starts in its own budgeted leaf, keeping its process ID and environment", LEAF_START, async () => {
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
    assert.equal(readFileSync(marker, "utf8"), run.pid + " 1\n", "the worker kept the spawned PID and the worker environment")
    assert.deepEqual(readdirSync(join(h.root, "run", "agent-admit")), [], "the environment FIFO is gone")
    assert.deepEqual(readdirSync(h.root).filter(name => name.endsWith(".admitted")), [], "the ready marker is consumed")
  } finally { h.restore() }
})

test("a full budget refuses the worker before it starts", () => {
  const h = host(75)
  try {
    const marker = fakeCodex(h)
    assert.throws(() => startCodex(request(h.root)), HostBudgetBusyError)
    assert.equal(existsSync(marker), false, "no unbudgeted worker started")
  } finally { h.restore() }
})

test("another launcher failure is an admission error, not an unbudgeted start", () => {
  const h = host(2)
  try {
    const marker = fakeCodex(h)
    assert.throws(() => startCodex(request(h.root)), (error: unknown) => error instanceof HostAdmissionError && !(error instanceof HostBudgetBusyError))
    assert.equal(existsSync(marker), false)
  } finally { h.restore() }
})

test("the bridge's environment decides admission, even for a worker environment built from scratch", () => {
  const h = host()
  try {
    const worker = { HOME: join(h.root, "fx-home") }
    const admitted = workerCommand("fx", ["ask"], "leaf", h.root, worker)
    assert.equal(admitted.kind, "admitted")
    assert.deepEqual(admitted.env, { ...worker, USR_ADMISSION_TREE: h.tree, USR_ADMISSION_LAUNCHER: join(h.root, "launcher") })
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
