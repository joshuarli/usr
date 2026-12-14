import test, { after, before } from "node:test"
import assert from "node:assert/strict"
import { spawnSync } from "node:child_process"
import { mkdirSync, rmSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { activeWorktreeOwner, claimWorktree } from "../src/worktree-lease.ts"
import { bridgeFixture } from "./bridge-fixture.ts"
import { ALL_HARNESSES } from "./harness-fixtures.ts"
import { writeAdmission } from "../src/pi-supervisor.ts"
import { Scratch, commandLane, commandResultLine, git, piSession, piSuccess, toolQueued, writePiChild, type Repo } from "./worker-fixtures.ts"

const enabled = bridgeFixture(ALL_HARNESSES)
const disabled = bridgeFixture({ ...ALL_HARNESSES, "pi-subagent-bridge": false })
const scratch = new Scratch()
let repo: Repo, finished: string, crashed: string, running: string
before(async () => {
  repo = scratch.repo()
  const gone = await scratch.gone(), alive = scratch.alive()
  finished = commandLane(repo, 1, gone, [commandResultLine("success", { finalText: "report written" })], { title: "Done lane" })
  crashed = commandLane(repo, 2, gone, [toolQueued("Download kernel")], { title: "Crashed lane" })
  running = commandLane(repo, 3, alive, [toolQueued("Waiting")], { title: "Running lane" })
})
after(async () => { await scratch.close(); enabled.close(); disabled.close() })

function run(...args: string[]) {
  return runWith(enabled.cli, ...args)
}

function runWith(cli: string, ...args: string[]) {
  return spawnSync(process.execPath, ["--experimental-strip-types", cli, ...args], {
    encoding: "utf8", timeout: 30000, cwd: scratch.path,
    env: { ...process.env, XDG_STATE_HOME: join(scratch.path, "state"), WORKER_CAMPAIGN_ROOTS: "" },
  })
}

test("inspect prints one JSON snapshot for a repository root or a worktree", () => {
  for (const path of [repo.root, repo.cwd]) {
    const result = run("inspect", path, finished)
    assert.equal(result.status, 0, result.stderr)
    const snapshot = JSON.parse(result.stdout)
    assert.equal(snapshot.id, finished)
    assert.equal(snapshot.execution_state, "succeeded")
    assert.equal(snapshot.last_assistant_text, "report written")
  }
})

test("inspect refuses a session that has no record", () => {
  const result = run("inspect", repo.root, "usrw_01234567-89ab-cdef-0123-4567890000ff")
  assert.equal(result.status, 1)
  assert.match(result.stderr, /no session record at/)
})

test("watch keeps its exit-code contract", () => {
  const done = run("watch", repo.root, finished)
  assert.equal(done.status, 0)
  assert.equal(done.stdout, "finished: succeeded\nreport written\n")
  const gone = run("watch", repo.root, crashed)
  assert.equal(gone.status, 3)
  assert.match(gone.stdout, /^exited without terminal result \(pid \d+\); last event: shell_command: Download kernel\n$/)
  const stalled = run("watch", repo.root, running, "0")
  assert.equal(stalled.status, 2)
  assert.match(stalled.stdout, /^stalled: no executor output for 0 min; last event: shell_command: Waiting\n$/)
  const unknown = run("watch", repo.root, "usrw_01234567-89ab-cdef-0123-4567890000ff")
  assert.equal(unknown.status, 4)
  assert.match(unknown.stdout, /no session record at/)
})

test("watch gives a pending question exit 5 and prints the question and reply command", () => {
  const qrepo = scratch.repo("question-watch"), pid = scratch.alive()
  writePiChild(qrepo, pid, piSuccess())
  const id = piSession(qrepo, 30)
  const temp = join(scratch.path, "cli-question-temp")
  const questionId = "5f0d3b3e-5f9a-4d8d-8a3e-1f4a8b5c9d01"
  writeAdmission(join(qrepo.directory, "pi.result.json"), "run_cli_question", null)
  const channel = join(temp, "supervisor-channels", "run_cli_question-worker-0")
  mkdirSync(join(channel, "requests"), { recursive: true })
  writeFileSync(join(channel, "requests", questionId + ".json"), JSON.stringify({
    type: "subagent.supervisor.request", id: questionId, createdAt: Date.now(), expiresAt: Date.now() + 60_000,
    reason: "need_decision", message: "Choose the migration order.", expectsReply: true,
  }))
  const result = spawnSync(process.execPath, ["--experimental-strip-types", enabled.cli, "watch", qrepo.root, id], {
    encoding: "utf8", timeout: 30000, cwd: scratch.path,
    env: { ...process.env, XDG_STATE_HOME: join(scratch.path, "state"), WORKER_CAMPAIGN_ROOTS: "", PI_SUBAGENTS_TEMP_ROOT: temp },
  })
  assert.equal(result.status, 5, result.stderr)
  assert.match(result.stdout, new RegExp(questionId))
  assert.match(result.stdout, /need_decision/)
  assert.match(result.stdout, /Choose the migration order\./)
  assert.ok(result.stdout.includes("pi-subagent-bridge reply " + JSON.stringify(qrepo.cwd) + " " + id + " " + questionId), result.stdout)
})

test("inspect works from another lane worktree and refuses another repository", () => {
  const otherLane = join(repo.root, ".work", "wt", "other")
  git(repo.root, "worktree", "add", "-qb", "lane-other", otherLane)
  const otherRepo = scratch.repo("other-repo")
  const inspected = run("inspect", otherLane, finished)
  assert.equal(inspected.status, 0, inspected.stderr)
  assert.equal(JSON.parse(inspected.stdout).id, finished)
  const different = run("inspect", otherRepo.root, finished)
  assert.equal(different.status, 1)
  assert.match(different.stderr, /no session record|different repository/)
})

test("inspect and watch from the primary checkout still report final state after the lane worktree is removed", async () => {
  const removedRepo = scratch.repo("removed-worktree")
  const id = commandLane(removedRepo, 40, await scratch.gone(),
    [commandResultLine("success", { finalText: "complete\nACCEPTANCE: met" })])
  rmSync(removedRepo.cwd, { recursive: true, force: true })
  const inspected = run("inspect", removedRepo.root, id)
  assert.equal(inspected.status, 0, inspected.stderr)
  const snapshot = JSON.parse(inspected.stdout)
  assert.equal(snapshot.id, id)
  assert.equal(snapshot.execution_state, "succeeded")
  assert.equal(snapshot.acceptance_claim, "met")
  const watched = run("watch", removedRepo.root, id)
  assert.equal(watched.status, 0, watched.stderr)
  assert.match(watched.stdout, /^finished: succeeded\ncomplete\nACCEPTANCE: met\n$/)
})

test("watch works from another lane worktree in the same repository", () => {
  const otherLane = join(repo.root, ".work", "wt", "watch-other")
  git(repo.root, "worktree", "add", "-qb", "lane-watch-other", otherLane)
  const watched = run("watch", otherLane, finished)
  assert.equal(watched.status, 0, watched.stderr)
  assert.match(watched.stdout, /^finished: succeeded\nreport written\n$/)
})

test("watch --state prints one state word", () => {
  assert.equal(run("watch", "--state", repo.root, running).stdout, "running\n")
  assert.equal(run("watch", "--state", repo.root, crashed).stdout, "interrupted\n")
})

test("watch rejects malformed arguments", () => {
  const result = run("watch", repo.root, finished, "soon")
  assert.equal(result.status, 2)
  assert.match(result.stderr, /^usage: pi-subagent-bridge watch/)
})

test("inspect and watch settle a terminal lease but keep a running one", async () => {
  const gone = await scratch.gone(), alive = scratch.alive()
  const doneRepo = scratch.repo("settle-inspect-done")
  const done = commandLane(doneRepo, 20, gone, [commandResultLine("success", { finalText: "settled" })])
  claimWorktree(doneRepo.directory, doneRepo.cwd, done)
  assert.equal(activeWorktreeOwner(doneRepo.directory, doneRepo.cwd), done)
  const inspected = run("inspect", doneRepo.root, done)
  assert.equal(inspected.status, 0, inspected.stderr)
  assert.equal(JSON.parse(inspected.stdout).execution_state, "succeeded")
  assert.equal(activeWorktreeOwner(doneRepo.directory, doneRepo.cwd), null)
  const liveRepo = scratch.repo("settle-inspect-live")
  const live = commandLane(liveRepo, 21, alive, [toolQueued("Waiting")])
  claimWorktree(liveRepo.directory, liveRepo.cwd, live)
  const liveInspected = run("inspect", liveRepo.root, live)
  assert.equal(liveInspected.status, 0, liveInspected.stderr)
  assert.equal(JSON.parse(liveInspected.stdout).execution_state, "running")
  assert.equal(activeWorktreeOwner(liveRepo.directory, liveRepo.cwd), live)
  const watchRepo = scratch.repo("settle-watch-done")
  const watched = commandLane(watchRepo, 22, gone, [commandResultLine("success", { finalText: "watched" })])
  claimWorktree(watchRepo.directory, watchRepo.cwd, watched)
  const watchResult = run("watch", watchRepo.root, watched)
  assert.equal(watchResult.status, 0, watchResult.stderr)
  assert.equal(activeWorktreeOwner(watchRepo.directory, watchRepo.cwd), null)
  const shared = scratch.repo("settle-other")
  const holder = commandLane(shared, 23, gone, [commandResultLine("success", { finalText: "holder" })])
  const other = commandLane(shared, 24, gone, [commandResultLine("success", { finalText: "other" })])
  claimWorktree(shared.directory, shared.cwd, holder)
  const otherInspected = run("inspect", shared.root, other)
  assert.equal(otherInspected.status, 0, otherInspected.stderr)
  assert.equal(activeWorktreeOwner(shared.directory, shared.cwd), holder)
  const holderInspected = run("inspect", shared.root, holder)
  assert.equal(holderInspected.status, 0, holderInspected.stderr)
  assert.equal(activeWorktreeOwner(shared.directory, shared.cwd), null)
})

test("campaign is refused while the bridge switch is off but inspect and watch still read records", () => {
  const refused = runWith(disabled.cli, "campaign", "list", repo.root)
  assert.equal(refused.status, 1)
  assert.match(refused.stderr, /pi-subagent-bridge is disabled in harnesses\.json/)
  assert.equal(refused.stdout, "")
  const inspected = runWith(disabled.cli, "inspect", repo.root, finished)
  assert.equal(inspected.status, 0, inspected.stderr)
  assert.equal(JSON.parse(inspected.stdout).execution_state, "succeeded")
  assert.equal(runWith(disabled.cli, "watch", "--state", repo.root, running).stdout, "running\n")
})

test("campaign lists, reports, acknowledges and times out", () => {
  const listed = run("campaign", "list", repo.root)
  assert.equal(listed.status, 0, listed.stderr)
  assert.match(listed.stdout, new RegExp(`^${finished} succeeded \\d+s ${repo.cwd}$`, "m"))
  const waited = run("campaign", "wait", repo.root)
  assert.equal(waited.status, 0)
  assert.ok(waited.stdout.includes(`${finished} succeeded ${repo.cwd} Done lane\n`), waited.stdout)
  assert.equal(run("campaign", "ack", finished, crashed).status, 0)
  const ticked = run("campaign", "wait", "--timeout", "1s", repo.root)
  assert.equal(ticked.status, 2)
  assert.equal(ticked.stdout, "tick: 1 running\n")
  const json = JSON.parse(run("campaign", "list", "--json", repo.root).stdout)
  assert.deepEqual(json.map((entry: { id: string }) => entry.id), [finished, crashed, running])
})
