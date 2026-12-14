import test from "node:test"
import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { parseHarnessSwitches } from "../pi-subagent-bridge/src/harnesses.ts"
import { policyForHarnesses } from "../pi-subagent-bridge/src/policy.ts"
import { renderOutputs } from "./generate.ts"
import { html } from "./subagent-visualization.ts"
import { main, toggle, UsageError } from "./toggle-pi-code-mode.ts"

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..")
const CONFIG = "tools/pi/codemode-policy.json"
const current = readFileSync(join(ROOT, CONFIG), "utf8")

function git(root: string, ...args: string[]): string {
  return execFileSync("git", ["-C", root, ...args], {
    encoding: "utf8", stdio: ["ignore", "pipe", "pipe"], timeout: 10_000,
  }).trimEnd()
}

function fixture(configContent = current) {
  mkdirSync(join(ROOT, ".work/tmp"), { recursive: true })
  const root = mkdtempSync(join(ROOT, ".work/tmp/pi-code-mode-toggle-"))
  const config = readFileSync(join(ROOT, "harnesses.json"), "utf8")
  const policy = policyForHarnesses(parseHarnessSwitches(JSON.parse(config)))
  for (const output of renderOutputs(ROOT, policy)) {
    mkdirSync(dirname(join(root, output.path)), { recursive: true })
    writeFileSync(join(root, output.path), output.content)
  }
  mkdirSync(join(root, "docs"), { recursive: true })
  writeFileSync(join(root, "docs/subagents.html"), html(policy))
  writeFileSync(join(root, "harnesses.json"), config)
  mkdirSync(dirname(join(root, CONFIG)), { recursive: true })
  writeFileSync(join(root, CONFIG), configContent)
  writeFileSync(join(root, ".gitignore"), ".work/\n")
  writeFileSync(join(root, "owner-staged.txt"), "original\n")
  git(root, "init", "-q")
  git(root, "config", "user.name", "Toggle Test")
  git(root, "config", "user.email", "toggle-test@example.invalid")
  git(root, "add", ".")
  git(root, "-c", "core.hooksPath=/dev/null", "commit", "-qm", "fixture")
  const read = (path: string) => readFileSync(join(root, path), "utf8")
  return { root, read, close: () => rmSync(root, { recursive: true, force: true }) }
}

test("off changes only the Pi policy switch and on restores the index", () => {
  const f = fixture()
  try {
    const index = git(f.root, "write-tree")
    assert.deepEqual(toggle(f.root), { enabled: false, paths: [CONFIG] })
    assert.equal(f.read(CONFIG), current.replace('"enabled": true', '"enabled": false'))
    assert.equal(git(f.root, "diff", "--cached", "--name-only"), CONFIG)
    assert.deepEqual(toggle(f.root), { enabled: true, paths: [CONFIG] })
    assert.equal(f.read(CONFIG), current)
    assert.equal(git(f.root, "write-tree"), index)
  } finally { f.close() }
})

test("invalid switches are refused before writing", () => {
  for (const before of ['{}', '{"enabled":"true"}', '{"enabled":true,"enabled":false}']) {
    const f = fixture(before)
    try {
      const index = git(f.root, "write-tree")
      assert.throws(() => toggle(f.root), /must contain one enabled boolean/)
      assert.equal(f.read(CONFIG), before)
      assert.equal(git(f.root, "write-tree"), index)
    } finally { f.close() }
  }
})

test("unrelated staged work survives and unstaged policy edits are refused", () => {
  const f = fixture()
  try {
    writeFileSync(join(f.root, "owner-staged.txt"), "owner change\n")
    git(f.root, "add", "owner-staged.txt")
    toggle(f.root)
    assert.deepEqual(git(f.root, "diff", "--cached", "--name-only").split("\n").sort(), ["owner-staged.txt", CONFIG].sort())
    toggle(f.root)
    assert.equal(git(f.root, "diff", "--cached", "--name-only"), "owner-staged.txt")

    const dirty = current.replace('"enabled": true', '"enabled": false')
    writeFileSync(join(f.root, CONFIG), dirty)
    assert.throws(() => toggle(f.root), /Stage or stash/)
    assert.equal(f.read(CONFIG), dirty)
    assert.throws(() => main(["unexpected"], f.root), UsageError)
  } finally { f.close() }
})
