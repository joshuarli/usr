import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { HARNESS_SWITCHES, type HarnessSwitches } from "../src/harnesses.ts"

/** Writes a checkout's switch file and the policy export that matches it. */
export function writeSwitches(root: string, switches: HarnessSwitches): void {
  writeFileSync(join(root, "harnesses.json"), JSON.stringify(switches))
  const policy = JSON.parse(readFileSync(new URL("../../policy/policy.generated.json", import.meta.url), "utf8"))
  mkdirSync(join(root, "tools/policy"), { recursive: true })
  writeFileSync(join(root, "tools/policy/policy.generated.json"), JSON.stringify({ ...policy, harnesses: switches }))
}

/** A real switch file for subprocess tests; never mutate the user's checkout. */
export function bridgeFixture(switches: HarnessSwitches = { ...HARNESS_SWITCHES, "subagent-bridge": true }) {
  const root = mkdtempSync(join(tmpdir(), "usr-bridge-checkout-"))
  const source = join(root, "tools/subagent-bridge/src")
  cpSync(new URL("../src", import.meta.url), source, { recursive: true })
  for (const path of [".pi/agent/extensions/shell-rule.js", ".pi/agent/extensions/git-execution-guard.js", ".fx/hooks.json"].map(name => "dotfiles/base/" + name)) {
    cpSync(new URL("../../../" + path, import.meta.url), join(root, path), { recursive: true })
  }
  writeSwitches(root, switches)
  return {
    root, source, config: join(root, "harnesses.json"), cli: join(source, "cli.ts"), server: join(source, "server.ts"),
    close: () => rmSync(root, { recursive: true, force: true }),
  }
}
