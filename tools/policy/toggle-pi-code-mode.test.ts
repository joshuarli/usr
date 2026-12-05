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
const TEMPLATE = "tools/policy/templates/pi-settings.json"
const SETTINGS = "dotfiles/base/.pi/agent/settings.json"
const CODE_MODE = { defaultTools: ["+codemode"], codemode: { mode: "on" } }

function git(root: string, ...args: string[]): string {
  return execFileSync("git", ["-C", root, ...args], {
    encoding: "utf8", stdio: ["ignore", "pipe", "pipe"], timeout: 10_000,
  }).trimEnd()
}

function fixture(template?: string) {
  mkdirSync(join(ROOT, ".work/tmp"), { recursive: true })
  const root = mkdtempSync(join(ROOT, ".work/tmp/pi-code-mode-toggle-"))
  const config = readFileSync(join(ROOT, "harnesses.json"), "utf8")
  const policy = policyForHarnesses(parseHarnessSwitches(JSON.parse(config)))
  const sources = new Map(template === undefined ? [] : [[TEMPLATE, template]])
  for (const output of renderOutputs(ROOT, policy, sources)) {
    mkdirSync(dirname(join(root, output.path)), { recursive: true })
    writeFileSync(join(root, output.path), output.content)
  }
  mkdirSync(join(root, "docs"), { recursive: true })
  writeFileSync(join(root, "docs/subagents.html"), html(policy))
  writeFileSync(join(root, "harnesses.json"), config)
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

const current = JSON.parse(readFileSync(join(ROOT, TEMPLATE), "utf8")) as Record<string, unknown>
const off = { ...current }
delete off.defaultTools
delete off.codemode
const OFF = JSON.stringify(off, null, 2) + "\n"

test("on adds hybrid Code Mode to the template and its projection; off restores files and index", () => {
  const f = fixture(OFF)
  try {
    const before = [f.read(TEMPLATE), f.read(SETTINGS)]
    const index = git(f.root, "write-tree")
    const on = toggle(f.root)
    assert.equal(on.enabled, true)
    assert.deepEqual([...on.paths].sort(), [SETTINGS, TEMPLATE])
    assert.deepEqual(git(f.root, "diff", "--cached", "--name-only").split("\n").sort(), [SETTINGS, TEMPLATE])
    before.forEach((previous, index) => {
      const path = [TEMPLATE, SETTINGS][index]
      assert.equal(f.read(path), JSON.stringify({ ...JSON.parse(previous), ...CODE_MODE }, null, 2) + "\n", path)
    })
    const settled = toggle(f.root)
    assert.equal(settled.enabled, false)
    assert.deepEqual([f.read(TEMPLATE), f.read(SETTINGS)], before)
    assert.equal(git(f.root, "write-tree"), index)
  } finally { f.close() }
})

test("owner-shaped Code Mode settings are refused without writes", () => {
  for (const shape of [{ codemode: { mode: "only" } }, { defaultTools: ["read", "codemode"] },
    { defaultTools: ["+codemode"] }, { defaultTools: ["+codemode"], codemode: { mode: "on", inlineBudget: 4000 } }]) {
    const f = fixture(JSON.stringify({ ...off, ...shape }, null, 2) + "\n")
    try {
      const before = f.read(TEMPLATE)
      const index = git(f.root, "write-tree")
      assert.throws(() => toggle(f.root), /edit it by hand/, JSON.stringify(shape))
      assert.equal(f.read(TEMPLATE), before)
      assert.equal(git(f.root, "write-tree"), index)
    } finally { f.close() }
  }
})

test("unrelated staged work survives; unstaged template edits and reformatted templates are refused", () => {
  const f = fixture(OFF)
  try {
    writeFileSync(join(f.root, "owner-staged.txt"), "owner change\n")
    git(f.root, "add", "owner-staged.txt")
    toggle(f.root)
    assert.deepEqual(git(f.root, "diff", "--cached", "--name-only").split("\n").sort(), ["owner-staged.txt", SETTINGS, TEMPLATE].sort())
    toggle(f.root)
    assert.equal(git(f.root, "diff", "--cached", "--name-only"), "owner-staged.txt")

    const dirty = OFF.replace('"theme": "dark"', '"theme": "light"')
    writeFileSync(join(f.root, TEMPLATE), dirty)
    assert.throws(() => toggle(f.root), /Stale policy outputs|Stage or stash/)
    assert.equal(f.read(TEMPLATE), dirty)
  } finally { f.close() }

  const compact = JSON.stringify(off) + "\n"
  const g = fixture(compact)
  try {
    assert.throws(() => toggle(g.root), /would reformat/)
    assert.equal(g.read(TEMPLATE), compact)
    assert.throws(() => main(["unexpected"], g.root), UsageError)
    const cli = (args: string[]) => { try { execFileSync("node", [join(ROOT, "tools/policy/toggle-pi-code-mode.ts"), ...args], { stdio: "pipe" }); return 0 } catch (error) { return (error as { status: number }).status } }
    assert.equal(cli(["--bogus"]), 2)
    assert.equal(cli(["-h"]), 0)
  } finally { g.close() }
})
