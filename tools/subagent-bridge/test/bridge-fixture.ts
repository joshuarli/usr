import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs"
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

export const SHELL_GUARD_STUB = String.raw`##! Test-only stand-in for the shared shell and Git guard module.

const GIT_TOKEN = rx"""(?:^|[;&|(\n])[ \t]*git(?:[ \t]|$)|(?:^|[ \t])(?:sudo|env)[ \t]+git(?:[ \t]|$)"""
const NO_VERIFY = rx"""(?:^|[ \t])--no-verify(?:[ \t]|$)"""

## The reason a shell command is denied, or null to allow it.
export proc shell_rule(command: Str) -> Result[Str?, Error] {
  let home = env.get_or("HOME", "") ?? ""
  let hook = fp"{home}/.local/bin/usr-hook"
  let event = json.encode({tool_name: "bash", tool_input: {command: command}})?
  let plan = process.command_argv(hook.display(), [hook.display(), "shellrule"], stdin: bytes.from_text(event), timeout: 5s)
  match process.capture(plan, max_output: 100000) {
    Err(_) => Ok(null)
    Ok(ran) => {
      if !ran.status.exited() or ran.status.exit_code()? != 0 { return Ok(null) }
      let out = ran.stdout.decode_lossy().trim()
      if out == "" { return Ok(null) }
      let parsed = json.decode(out)?
      let record = parsed.require(Map[Any]) ?? { |_| return Ok(null) }
      let decision = guard_field(record, "hookSpecificOutput")
      if decision is Map[Any] {
        if (guard_text(decision, "permissionDecision") ?? "") == "deny" {
          return Ok(guard_text(decision, "permissionDecisionReason"))
        }
      }
      Ok(null)
    }
  }
}

proc guard_field(record: Map[Any], name: Str) -> Any {
  record.get(name) ?? null
}

proc guard_text(record: Map[Any], name: Str) -> Str? {
  let value = record.get(name) ?? null
  if value is Str { value } else { null }
}

## The reason a Git command is blocked, or null to allow it.
export proc git_rule(command: Str) -> Result[Str?, Error] {
  if !GIT_TOKEN.matches(command) { return Ok(null) }
  if NO_VERIFY.matches(command) {
    return Ok("Git hook bypass (--no-verify) is not allowed; fix the hook failure instead.")
  }
  Ok(null)
}
`

/** A real switch file for subprocess tests; never mutate the user's checkout. */
export function bridgeFixture(switches: HarnessSwitches = { ...HARNESS_SWITCHES, "subagent-bridge": true }) {
  const root = mkdtempSync(join(tmpdir(), "usr-bridge-checkout-"))
  const source = join(root, "tools/subagent-bridge/src")
  cpSync(new URL("../src", import.meta.url), source, { recursive: true })
  for (const guard of ["shell-rule.js", "git-execution-guard.js"]) {
    const path = "dotfiles/base/.pi/agent/extensions/" + guard
    cpSync(new URL("../../../" + path, import.meta.url), join(root, path), { recursive: true })
  }
  mkdirSync(join(root, "bootstrap"), { recursive: true })
  for (const path of ["bootstrap/xsh-run", "bootstrap/xsh-runtime.lock", "tools/policy/policy_data.xsh", "tools/policy/capabilities.xsh"]) {
    cpSync(new URL("../../../" + path, import.meta.url), join(root, path), { recursive: true })
  }
  writeSwitches(root, switches)
  if (!existsSync(join(source, "shell_guard.xsh"))) writeFileSync(join(root, "tools/policy/shell_guard.xsh"), SHELL_GUARD_STUB)
  return {
    root, source, config: join(root, "harnesses.json"), cli: join(source, "cli.ts"),
    close: () => rmSync(root, { recursive: true, force: true }),
  }
}
