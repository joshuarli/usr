import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { mkdtempSync, mkdirSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import test from "node:test"
import { contributorAllowed, contributorModel } from "../src/worker-env.ts"

test("explicit privacy marker and environment deny contributor-backed routes", () => {
  const root = mkdtempSync(join(tmpdir(), "contributor-policy-"))
  const cwd = join(root, ".work/wt/worker")
  try {
    mkdirSync(cwd, { recursive: true })
    execFileSync("git", ["init", "-q", root])
    assert.equal(contributorAllowed(cwd, {}), true)
    assert.equal(contributorAllowed(cwd, { USR_CONTRIBUTOR_MODE: "deny" }), false)
    mkdirSync(join(root, ".agents"), { recursive: true })
    writeFileSync(join(root, ".agents/no-contributor"), "")
    assert.equal(contributorAllowed(cwd, {}), false)
    assert.equal(contributorModel("opencode-go", "muse-spark-1.3-contributor"), true)
    assert.equal(contributorModel("gateway", "meta/muse-spark-1.3-contributor"), true)
    assert.equal(contributorModel("opencode-go", "deepseek-v4.1-flash"), false)
  } finally { rmSync(root, { recursive: true, force: true }) }
})
