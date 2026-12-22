import test from "node:test"
import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs"
import { hostname } from "node:os"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { parseHarnessSwitches } from "../subagent-bridge/src/harnesses.ts"
import { policyForHarnesses } from "../subagent-bridge/src/policy.ts"
import { renderOutputs } from "./generate.ts"
import { main as bridgeMain, toggle as bridgeToggle } from "./toggle-subagent-bridge.ts"
import { main as devinMain, toggle as devinToggle } from "./toggle-devin-free.ts"
import { main as codexMain, toggle as codexToggle } from "./toggle-codex-bridge-worker.ts"
import { main as runtimeMain, selectRuntime } from "./bridge-runtime.ts"

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..")
const CONFIG = "harnesses.json"

function git(root: string, ...args: string[]): string {
  return execFileSync("git", ["-C", root, ...args], {
    encoding: "utf8", stdio: ["ignore", "pipe", "pipe"], timeout: 10_000,
  }).trimEnd()
}

function createFixture(id: "subagent-bridge" | "devin-free" | "codex-bridge-worker" | "fx-worker", initial: boolean) {
  mkdirSync(join(ROOT, ".work/tmp"), { recursive: true })
  const root = mkdtempSync(join(ROOT, ".work/tmp/policy-toggle-"))
  const switches = parseHarnessSwitches({ ...JSON.parse(readFileSync(join(ROOT, CONFIG), "utf8")), [id]: initial })
  const policy = policyForHarnesses(switches)
  const outputs = renderOutputs(ROOT, policy)
  for (const output of outputs) {
    mkdirSync(dirname(join(root, output.path)), { recursive: true })
    writeFileSync(join(root, output.path), output.content)
  }
  // Deliberately unusual whitespace proves the toggle does not reformat JSON.
  writeFileSync(join(root, CONFIG), JSON.stringify(switches, null, 4) + "\n")
  writeFileSync(join(root, ".gitignore"), ".work/\n")
  writeFileSync(join(root, "owner-staged.txt"), "original staged file\n")
  writeFileSync(join(root, "owner-unstaged.txt"), "original unstaged file\n")
  git(root, "init", "-q")
  git(root, "config", "user.name", "Toggle Test")
  git(root, "config", "user.email", "toggle-test@example.invalid")
  git(root, "add", ".")
  git(root, "-c", "core.hooksPath=/dev/null", "commit", "-qm", "fixture")
  const paths = [...outputs.map(output => output.path), CONFIG]
  return { root, paths, close: () => rmSync(root, { recursive: true, force: true }) }
}

function snapshot(root: string, paths: string[]): string[] {
  return paths.map(path => readFileSync(join(root, path), "utf8"))
}

for (const { id, initial, toggle, main, authoredPath } of [
  { id: "subagent-bridge", initial: false, toggle: bridgeToggle, main: bridgeMain, authoredPath: "tools/subagent-bridge/README.md" },
  { id: "devin-free", initial: true, toggle: devinToggle, main: devinMain, authoredPath: "dotfiles/base/.agents/skills/orchestrate/SKILL.md" },
  { id: "codex-bridge-worker", initial: true, toggle: codexToggle, main: codexMain, authoredPath: "tools/subagent-bridge/README.md" },
] as const) {
const fixture = () => createFixture(id, initial)

test(`${id}: two toggles restore files and the index byte-for-byte without an intermediate commit`, () => {
  const f = fixture()
  try {
    const before = snapshot(f.root, f.paths)
    const index = git(f.root, "write-tree")
    const originalConfig = readFileSync(join(f.root, CONFIG), "utf8")
    const on = toggle(f.root)
    assert.equal(on.enabled, !initial)
    assert.equal(readFileSync(join(f.root, CONFIG), "utf8"), originalConfig.replace(`"${id}": ${initial}`, `"${id}": ${!initial}`))
    assert.ok(on.paths.includes(CONFIG))
    assert.ok(on.paths.includes("dotfiles/base/.agents/skills/orchestrate/SKILL.md"))
    assert.deepEqual(git(f.root, "diff", "--cached", "--name-only").split("\n").sort(), [...on.paths].sort())
    assert.equal(git(f.root, "diff", "--name-only"), "")
    const off = toggle(f.root)
    assert.equal(off.enabled, initial)
    assert.deepEqual(snapshot(f.root, f.paths), before)
    assert.equal(git(f.root, "write-tree"), index)
    assert.equal(git(f.root, "diff", "--cached", "--name-only"), "")
    assert.equal(git(f.root, "diff", "--name-only"), "")
  } finally { f.close() }
})

test(`${id}: unrelated staged, unstaged and untracked work is preserved`, () => {
  const f = fixture()
  try {
    writeFileSync(join(f.root, "owner-staged.txt"), "owner staged change\n")
    git(f.root, "add", "owner-staged.txt")
    writeFileSync(join(f.root, "owner-unstaged.txt"), "owner unstaged change\n")
    writeFileSync(join(f.root, "owner-untracked.txt"), "owner untracked file\n")
    const staged = git(f.root, "diff", "--cached", "--", "owner-staged.txt")
    const index = git(f.root, "write-tree")
    const changed = toggle(f.root).paths
    assert.deepEqual(git(f.root, "diff", "--cached", "--name-only").split("\n").sort(), [...changed, "owner-staged.txt"].sort())
    assert.equal(git(f.root, "diff", "--cached", "--", "owner-staged.txt"), staged)
    assert.equal(git(f.root, "diff", "--name-only"), "owner-unstaged.txt")
    assert.equal(git(f.root, "ls-files", "--others", "--exclude-standard"), "owner-untracked.txt")
    assert.equal(toggle(f.root).enabled, initial)
    assert.equal(git(f.root, "write-tree"), index)
    assert.equal(git(f.root, "diff", "--name-only"), "owner-unstaged.txt")
  } finally { f.close() }
})

test(`${id}: unstaged or untracked affected files are refused before changing files or the index`, () => {
  for (const untracked of [false, true]) {
    const f = fixture()
    try {
      const path = authoredPath
      writeFileSync(join(f.root, path), readFileSync(join(f.root, path), "utf8") + "\nOwner-authored note.\n")
      if (untracked) git(f.root, "rm", "--cached", path)
      const before = snapshot(f.root, f.paths)
      const index = git(f.root, "write-tree")
      assert.throws(() => toggle(f.root), untracked ? /did not match any file/ : /Stage or stash unstaged changes/)
      assert.deepEqual(snapshot(f.root, f.paths), before)
      assert.equal(git(f.root, "write-tree"), index)
    } finally { f.close() }
  }
})

test(`${id}: staged authored edits in affected projections survive both directions`, () => {
  const f = fixture()
  try {
    const path = authoredPath
    const authored = readFileSync(join(f.root, path), "utf8") + "\nOwner-authored staged note.\n"
    writeFileSync(join(f.root, path), authored)
    git(f.root, "add", path)
    const index = git(f.root, "write-tree")
    assert.equal(toggle(f.root).enabled, !initial)
    assert.match(git(f.root, "show", `:${path}`), /Owner-authored staged note/)
    assert.equal(toggle(f.root).enabled, initial)
    assert.equal(readFileSync(join(f.root, path), "utf8"), authored)
    assert.equal(git(f.root, "write-tree"), index)
  } finally { f.close() }
})

test(`${id}: stale projections and a conflicting policy claim refuse the toggle without writes`, () => {
  const f = fixture()
  try {
    const projection = join(f.root, "tools/policy/policy.generated.json")
    const current = readFileSync(projection, "utf8")
    writeFileSync(projection, current + "\n")
    const before = snapshot(f.root, f.paths)
    const index = git(f.root, "write-tree")
    assert.throws(() => toggle(f.root), /Stale policy outputs/)
    assert.deepEqual(snapshot(f.root, f.paths), before)
    assert.equal(git(f.root, "write-tree"), index)
    writeFileSync(projection, current)

    const other = join(f.root, ".work/other")
    git(f.root, "worktree", "add", "--detach", other)
    const now = Date.now()
    const claimDir = join(f.root, ".work/policy-claim")
    mkdirSync(claimDir, { recursive: true })
    writeFileSync(join(claimDir, "claim.json"), JSON.stringify({
      schema_version: 1, area: "policy", owner: "session:toggle-other", branch: null,
      worktree: realpathSync(other), pid: process.pid, host: hostname(),
      started: new Date(now).toISOString(), started_epoch_ms: now,
    }, null, 2) + "\n")
    assert.throws(() => toggle(f.root), /claim/)
    assert.equal(readFileSync(join(f.root, CONFIG), "utf8"), before[f.paths.indexOf(CONFIG)])
    assert.equal(git(f.root, "write-tree"), index)
    assert.throws(() => main(["unexpected"], f.root), /usage:/)
  } finally { f.close() }
})
}

test("runtime selection is explicit, idempotent, and changes only the FX opt-in switch", () => {
  const f = createFixture("fx-worker", false)
  try {
    const config = readFileSync(join(f.root, CONFIG), "utf8")
    const before = snapshot(f.root, f.paths)
    const index = git(f.root, "write-tree")
    assert.deepEqual(selectRuntime("pi", f.root), { enabled: false, paths: [] })
    assert.equal(git(f.root, "write-tree"), index)
    assert.equal(runtimeMain(["unknown"], f.root), 2)
    assert.equal(runtimeMain(["fx", "pi"], f.root), 2)
    const selected = selectRuntime("fx", f.root)
    assert.equal(selected.enabled, true)
    assert.ok(selected.paths.includes(CONFIG))
    assert.equal(readFileSync(join(f.root, CONFIG), "utf8"), config.replace('"fx-worker": false', '"fx-worker": true'))
    const selectedIndex = git(f.root, "write-tree")
    assert.deepEqual(selectRuntime("fx", f.root), { enabled: true, paths: [] })
    assert.equal(git(f.root, "write-tree"), selectedIndex)
    assert.equal(selectRuntime("pi", f.root).enabled, false)
    assert.deepEqual(snapshot(f.root, f.paths), before)
    assert.equal(git(f.root, "write-tree"), index)
  } finally { f.close() }
})
