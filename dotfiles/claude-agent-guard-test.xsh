##! Drives the standalone Claude Code hook guard end to end through its installed launcher.

use bridge_checkout
use bridge_lab
use xsh_test

const CASES = [
  "the-settings-hook-runs-the-standalone-adapter",
  "non-agent-and-unguarded-calls-pass",
  "a-guarded-sonnet-call-is-denied-while-a-route-is-available",
  "a-failed-route-check-fails-closed",
  "the-check-contract-reports-route-availability",
  "the-bridge-binary-is-never-invoked",
]

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

proc new_lab(name: Str) -> Result[bridge_lab.Lab, Error] {
  bridge_lab.create(source, temp, name)
}

proc event(model: Str, cwd: Path) -> Result[Str, Error] {
  json.encode({tool_name: "Agent", cwd: cwd.display(), tool_input: {model}})
}

proc passes(label: Str, ran: xsh_test.Run) -> Result[Unit, Error] {
  xsh_test.expect(ran.code == 0 and ran.out == "" and ran.err == "", f"{label}: exit {ran.code}: {ran.out}{ran.err}")
}

proc denied(ran: xsh_test.Run, reason: Str) -> Result[Unit, Error] {
  xsh_test.same_int(ran.err, ran.code, 0)?
  let answer = json.decode(ran.out)?
  xsh_test.same("the event", bridge_lab.at(answer, ["hookSpecificOutput", "hookEventName"]), "PreToolUse")?
  xsh_test.same("the decision", bridge_lab.at(answer, ["hookSpecificOutput", "permissionDecision"]), "deny")?
  for text in [reason, "USR_DELEGATION=native"] {
    xsh_test.has("the reason", bridge_lab.at(answer, ["hookSpecificOutput", "permissionDecisionReason"]), text)?
  }
}

proc settings_hook() -> Result[Unit, Error] {
  let settings = json.read(source / "dotfiles/base/.claude/settings.json")?
  var commands: List[Str] = []
  for group in json.get(settings, ["hooks", "PreToolUse"], null).require(List[Any])? {
    for hook in json.get(group, ["hooks"], null).require(List[Any])? {
      let command = bridge_lab.at(hook, ["command"])
      if "claude-agent-guard" in command {
        commands += [command]
        xsh_test.same("the hook timeout", bridge_lab.at(hook, ["timeout"]), "20")?
      }
    }
  }
  xsh_test.same("the guard hook", commands.join(separator: "|"), "\"$HOME/.local/bin/claude-agent-guard\"")?
  xsh_test.expect(!(source / "tools/subagent-bridge/src/native_guard.xsh").exists()?, "the bridge still owns native_guard.xsh")?
  Ok()
}

proc unguarded_calls_pass() -> Result[Unit, Error] {
  let lab = new_lab("unguarded")?
  for model in ["opus", "haiku"] {
    passes(model, bridge_lab.run_guard(lab, input: event(model, lab.work)?)?)?
  }
  let bash_event = json.encode({tool_name: "Bash", cwd: lab.work.display(), tool_input: {model: "sonnet"}})?
  passes("a Bash call", bridge_lab.run_guard(lab, input: bash_event)?)
  for text in ["null", "[]"] {
    passes(text, bridge_lab.run_guard(lab, input: text)?)?
  }
  let no_cwd = json.encode({tool_name: "Agent", tool_input: {model: "sonnet"}})?
  passes("no cwd", bridge_lab.run_guard(lab, input: no_cwd)?)
  let sonnet = event("sonnet", lab.work)?
  passes("native delegation", bridge_lab.run_guard(lab, changes: {USR_DELEGATION: "native"}, input: sonnet)?)
  bridge_checkout.set_bridge(lab.checkout, false)?
  passes("a bridge that is off", bridge_lab.run_guard(lab, input: sonnet)?)
  Ok()
}

proc guarded_call_is_denied() -> Result[Unit, Error] {
  let lab = new_lab("guarded")?
  denied(bridge_lab.run_guard(lab, input: event("sonnet", lab.work)?)?, "Start the lane with worker_start")?
  (lab.root / "login").write("Not logged in\n")?
  passes("no route", bridge_lab.run_guard(lab, input: event("sonnet", lab.work)?)?)
}

proc failed_check_fails_closed() -> Result[Unit, Error] {
  let lab = new_lab("failed")?
  let elsewhere = json.encode({tool_name: "Agent", cwd: "/", tool_input: {model: "sonnet"}})?
  let ran = bridge_lab.run_guard(lab, input: elsewhere)?
  xsh_test.expect(ran.code == 1 and ran.out == "", f"a check that failed: exit {ran.code}: {ran.out}")?
  xsh_test.has("the error", ran.err, "claude-agent-guard: Error: ")?
  let usage = bridge_lab.run_guard(lab, argv: ["unexpected"])?
  xsh_test.expect(usage.code == 1 and usage.out == "", f"usage: exit {usage.code}: {usage.out}")?
  xsh_test.has("the usage", usage.err, "usage: claude-agent-guard")?
  Ok()
}

proc check_contract() -> Result[Unit, Error] {
  let lab = new_lab("check")?
  let available = bridge_lab.run_guard(lab, argv: ["--check", lab.work.display()])?
  xsh_test.same_int(available.err, available.code, 0)?
  xsh_test.same("a route is available", available.out, "true\n")?
  xsh_test.same("quiet stderr", available.err, "")?
  (lab.root / "login").write("Not logged in\n")?
  let missing = bridge_lab.run_guard(lab, argv: ["--check", lab.work.display()])?
  xsh_test.same_int(missing.err, missing.code, 0)?
  xsh_test.same("no route", missing.out, "false\n")?
  let failed = bridge_lab.run_guard(lab, argv: ["--check", "/"])?
  xsh_test.expect(failed.code == 1 and failed.out == "", f"--check failure: exit {failed.code}: {failed.out}")?
  xsh_test.has("the error", failed.err, "claude-agent-guard: Error: ")?
  Ok()
}

proc bridge_binary_is_not_needed() -> Result[Unit, Error] {
  let lab = new_lab("no-bridge")?
  (lab.checkout / "dotfiles/base/.local/bin/subagent-bridge").remove()?
  let log = lab.root / "subagent-bridge-invoked"
  xsh_test.write_exec(lab.root / ".local/bin/subagent-bridge", f"#!/bin/sh\nprintf '%s\\n' \"$*\" >>'{log}'\nexit 97\n")?
  denied(bridge_lab.run_guard(lab, input: event("sonnet", lab.work)?)?, "Start the lane with worker_start")?
  passes("opus", bridge_lab.run_guard(lab, input: event("opus", lab.work)?)?)?
  xsh_test.expect(!log.exists()?, "the guard invoked subagent-bridge")?
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "the-settings-hook-runs-the-standalone-adapter" => settings_hook()
    "non-agent-and-unguarded-calls-pass" => unguarded_calls_pass()
    "a-guarded-sonnet-call-is-denied-while-a-route-is-available" => guarded_call_is_denied()
    "a-failed-route-check-fails-closed" => failed_check_fails_closed()
    "the-check-contract-reports-route-availability" => check_contract()
    "the-bridge-binary-is-never-invoked" => bridge_binary_is_not_needed()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
