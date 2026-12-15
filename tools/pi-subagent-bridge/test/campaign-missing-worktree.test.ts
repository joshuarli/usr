import test, { after, before } from "node:test"
import assert from "node:assert/strict"
import { readFileSync, rmSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { campaign } from "../src/campaign.ts"
import { decodeSession, encodeSession } from "../src/session.ts"
import {
  Scratch, collect, commandLane, commandResultLine, git, realDeps,
} from "./worker-fixtures.ts"

const OWNER_ID = "12345678-1234-1234-1234-1234567890ab"

const scratch = new Scratch()
let env: NodeJS.ProcessEnv
before(() => {
  env = { XDG_STATE_HOME: join(scratch.path, "home", "state"), HOME: join(scratch.path, "home") }
})
after(() => scratch.close())

async function run(args: string[], cwd: string) {
  const out = collect(), err = collect()
  const status = await campaign(args, {
    deps: realDeps(), env, cwd, stdout: out.write, stderr: err.write, pollMs: 10,
  })
  return { status, out: out.text(), err: err.text() }
}

function lineFor(output: string, id: string): string | undefined {
  return output.split("\n").find((line) => line.startsWith(id + " "))
}

/** One recorded session keeps an owner (so inspection resolves its worktree state) while a
 *  healthy sibling lives on a second worktree; removing the stale worktree must not break
 *  campaign list or wait for either session. */
test("campaign list and wait report a session whose worktree was removed", async () => {
  const repo = scratch.repo("repo-missing-wt")
  const gone = await scratch.gone()
  const survivor = join(repo.root, ".work", "wt", "b")
  git(repo.root, "worktree", "add", "-qb", "lane-repo-missing-wt-b", survivor)
  const healthy = commandLane(repo, 1, gone, [commandResultLine("success", { finalText: "done\nACCEPTANCE: met" })],
    { title: "Healthy lane", cwd: survivor })
  {
    const path = join(repo.directory, healthy + ".json")
    writeFileSync(path, JSON.stringify(encodeSession(decodeSession(JSON.parse(readFileSync(path, "utf8")), survivor, healthy))))
  }
  const stale = commandLane(repo, 2, gone, [commandResultLine("success", { finalText: "stale proof\nACCEPTANCE: met" })],
    { title: "Stale lane", owner: { owner_id: OWNER_ID, owner_generation: 1 } })
  const staleId = (() => {
    const path = join(repo.directory, stale + ".json")
    const session = decodeSession(JSON.parse(readFileSync(path, "utf8")), repo.cwd, stale)
    writeFileSync(path, JSON.stringify(encodeSession(session)))
    return stale
  })()
  rmSync(repo.cwd, { recursive: true, force: true })

  const listed = await run(["list", repo.root], scratch.path)
  assert.equal(listed.status, 0, listed.err)
  const staleLine = lineFor(listed.out, staleId)
  assert.ok(staleLine, "the stale session is still listed: " + listed.out)
  assert.ok(staleLine.includes(" unknown "), "the stale session reports unknown state: " + staleLine)
  assert.ok(staleLine.endsWith(" worktree-missing"), "the stale session is marked worktree-missing: " + staleLine)
  const healthyLine = lineFor(listed.out, healthy)
  assert.ok(healthyLine, "the healthy session is still listed: " + listed.out)
  assert.ok(!healthyLine.includes("worktree-missing"), "the healthy session is not marked: " + healthyLine)

  const waiting = await run(["wait", repo.root], scratch.path)
  assert.equal(waiting.status, 0, waiting.err)
  const staleWait = lineFor(waiting.out, staleId)
  assert.ok(staleWait, "wait reports the stale session: " + waiting.out)
  assert.ok(staleWait.endsWith(" worktree-missing"), "wait marks the stale session: " + staleWait)
  assert.ok(lineFor(waiting.out, healthy), "wait still reports the healthy session: " + waiting.out)

  const asJson = await run(["list", "--json", repo.root], scratch.path)
  assert.equal(asJson.status, 0, asJson.err)
  const snapshots = JSON.parse(asJson.out) as Array<Record<string, unknown>>
  const staleSnapshot = snapshots.find((entry) => entry.id === staleId)
  assert.ok(staleSnapshot, "the stale session is present in JSON output")
  assert.equal(staleSnapshot.worktree_missing, true)
  assert.equal(staleSnapshot.execution_state, "unknown")
  assert.equal(staleSnapshot.worktree, repo.cwd)
  const healthySnapshot = snapshots.find((entry) => entry.id === healthy)
  assert.ok(healthySnapshot, "the healthy session is present in JSON output")
  assert.ok(!("worktree_missing" in healthySnapshot), "only the stale session carries the marker")
})
