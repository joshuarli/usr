import { cpSync, mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { HARNESS_SWITCHES, type HarnessSwitches } from "../src/harnesses.ts"

/** A real switch file for subprocess tests; never mutate the user's checkout. */
export function bridgeFixture(switches: HarnessSwitches = { ...HARNESS_SWITCHES, "subagent-bridge": true }) {
  const root = mkdtempSync(join(tmpdir(), "usr-bridge-checkout-"))
  const source = join(root, "tools/subagent-bridge/src")
  cpSync(new URL("../src", import.meta.url), source, { recursive: true })
  const rule = "dotfiles/base/.pi/agent/extensions/shell-rule.js"
  cpSync(new URL("../../../" + rule, import.meta.url), join(root, rule), { recursive: true })
  const config = join(root, "harnesses.json")
  writeFileSync(config, JSON.stringify(switches))
  return {
    root, source, config, cli: join(source, "cli.ts"), server: join(source, "server.ts"),
    close: () => rmSync(root, { recursive: true, force: true }),
  }
}
