##! The commands of a session's owner, and the hook that keeps native Claude Code subagents for when no route is left.

use bridge_checkout
use bridge_lab
use xsh_test

type Owned = {receipt: Str, journal: List[Str]}

const CASES = [
  "an-owner-command-is-journaled-once-before-its-effect",
  "a-refused-owner-command-says-why-and-journals-nothing",
  "partial-work-is-not-interrupted",
  "a-failure-after-the-journal-is-uncertain",
  "native-sonnet-is-denied-while-every-guarded-tier-has-a-route",
  "a-route-check-that-hangs-denies-in-time",
  "everything-else-passes-the-guard",
]

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

proc new_lab(name: Str) -> Result[bridge_lab.Lab, Error] {
  bridge_lab.create(source, temp, name)
}

# Runs one owner command that journals to JOURNAL.
proc effect(lab: bridge_lab.Lab, id: Str, method: Str, name: Str, journal: Path, text: Str?) -> Result[xsh_test.Run, Error] {
  let request = json.encode({method, cwd: lab.repository.display(), job_id: id, text, journal: journal.display(), admitted: {command_id: name, phase: "admitted"}})?
  var overlay = bridge_lab.environment(lab)?
  overlay["XSH_MODULE_PATH"] = f"{lab.checkout}/tools/subagent-bridge/src:{lab.checkout}/tools/policy"
  xsh_test.exec([applet.current_exe()?.display(), f"{lab.checkout}/tools/subagent-bridge/src/owner_effect.xsh"], lab.repository, overlay:, drop: bridge_lab.hidden(), input: request)
}

# Runs one owner command and returns its receipt with the lines it journaled.
proc command(lab: bridge_lab.Lab, id: Str, method: Str, name: Str, text: Str? = null) -> Result[Owned, Error] {
  let journal = lab.root / f"{name}.jsonl"
  let ran = effect(lab, id, method, name, journal, text)?
  xsh_test.same_int(f"{name}: {ran.err}", ran.code, 0)?
  Ok(Owned(receipt: ran.out.trim(), journal: if journal.exists()? { journal.read_text()?.lines() } else { [] }))
}

proc declined(lab: bridge_lab.Lab, id: Str, method: Str, name: Str, reason: Str) -> Result[Unit, Error] {
  let found = command(lab, id, method, name, text: "x")?
  let receipt = json.decode(found.receipt)?
  xsh_test.expect(bridge_lab.at(receipt, ["receipt"]) == "rejected" and bridge_lab.at(receipt, ["reason"]).starts_with(reason), f"{name}: {found.receipt}")?
  xsh_test.same_int(f"the journal of {name}", found.journal.len(), 0)
}

proc accepted(found: Owned, name: Str) -> Result[Unit, Error] {
  xsh_test.same(name, found.receipt, json.encode({command_id: name, receipt: "accepted"})?)?
  xsh_test.same_int(f"the journal of {name}", found.journal.len(), 1)?
  let entry = json.decode(found.journal[0])?
  xsh_test.expect(bridge_lab.at(entry, ["command_id"]) == name and bridge_lab.at(entry, ["phase"]) == "admitted" and bridge_lab.at(entry, ["recorded_at"]) != "", found.journal[0])
}

proc journaled() -> Result[Unit, Error] {
  let lab = new_lab("journaled")?
  bridge_lab.step(lab, "codex", f"trap '[ ! -f \"$here/steer.jsonl\" ] || : >\"$here/journaled-first\"; exit 1' INT TERM\nwhile :; do sleep 0.05; done", turn: 1)?
  let id = bridge_lab.start(lab, scope: {attempt_limit: 2})?
  let _ = bridge_lab.written(lab, "codex.1.args")?
  accepted(command(lab, id, "steer", "steer", text: "look here")?, "steer")?
  xsh_test.expect((lab.root / "journaled-first").exists()?, "the worker ended before the journal held the command")?
  xsh_test.has("the steered turn", bridge_lab.written(lab, "codex.2.args")?, "look here")?
  let _ = bridge_lab.ended(lab, id)?
  accepted(command(lab, id, "resume", "resume", text: "fix it")?, "resume")?
  let _ = bridge_lab.ended(lab, id)?
  bridge_lab.step(lab, "codex", "hold")?
  let held = bridge_lab.start(lab)?
  let pid = bridge_lab.written(lab, "codex.4.pid")?.trim()
  accepted(command(lab, held, "interrupt", "interrupt")?, "interrupt")?
  let _ = bridge_lab.ended(lab, held)?
  xsh_test.expect(!bridge_lab.alive(pid)?, "an interrupted worker runs")
}

proc refused() -> Result[Unit, Error] {
  let lab = new_lab("refused")?
  bridge_lab.step(lab, "codex", "hold", turn: 1)?
  let id = bridge_lab.start(lab)?
  let _ = bridge_lab.written(lab, "codex.1.args")?
  declined(lab, id, "resume", "resume-running", "already-running")?
  let _ = bridge_lab.ask(lab, bridge_lab.about(lab, "steer", id, text: "go on")?)?
  let _ = bridge_lab.ended(lab, id)?
  declined(lab, id, "steer", "steer-ended", "not-running")?
  declined(lab, id, "interrupt", "interrupt-ended", "not-running")?
  declined(lab, id, "resume", "resume-limit", "attempt-limit")?
  bridge_checkout.set_bridge(lab.checkout, false)?
  let journal = lab.root / "off.jsonl"
  let ran = effect(lab, id, "resume", "off", journal, "x")?
  xsh_test.expect(ran.code == 1 and !journal.exists()?, f"a bridge that is off ran an owner command: {ran.out}{ran.err}")
}

proc partial() -> Result[Unit, Error] {
  let lab = new_lab("partial")?
  bridge_lab.step(lab, "codex", f"mkdir -p src && echo x >src/half\nfail '{bridge_lab.QUOTA}'")?
  let id = bridge_lab.start(lab)?
  bridge_lab.shows("the block", bridge_lab.ended(lab, id)?, {state: "blocked_partial_work"})?
  let before = (lab.state / f"{id}.json").read_text()?
  declined(lab, id, "interrupt", "interrupt-partial", "not-running")?
  xsh_test.same("the record", (lab.state / f"{id}.json").read_text()?, before)?
  xsh_test.expect(bridge_lab.leased(lab)?, "partial work lost its lease")
}

proc uncertain() -> Result[Unit, Error] {
  let lab = new_lab("uncertain")?
  bridge_lab.step(lab, "codex", "hold", turn: 1)?
  let id = bridge_lab.start(lab)?
  let pid = bridge_lab.written(lab, "codex.1.pid")?.trim()
  let journal = lab.root / "lost.jsonl"
  journal.mkdir()?
  let unwritten = effect(lab, id, "interrupt", "lost", journal, null)?
  xsh_test.same("a journal nobody can read", unwritten.out.trim(), r"""{"command_id":"lost","receipt":"uncertain"}""")?
  xsh_test.expect(bridge_lab.alive(pid)?, "a command without a journal entry had its effect")?
  let _ = bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", id)?)?
  let _ = bridge_lab.ended(lab, id)?
  declined(lab, "usrw_00000000-0000-4000-8000-000000000000", "interrupt", "interrupt-unknown", "failed: ")
}

proc hooked(lab: bridge_lab.Lab, event: Str, changes: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  bridge_lab.run_bridge(lab, ["claude-agent-guard"], changes:, input: event)
}

proc agent(lab: bridge_lab.Lab, model: Str) -> Result[Str, Error] {
  json.encode({tool_name: "Agent", cwd: lab.work.display(), tool_input: {model}})
}

proc passes(label: Str, ran: xsh_test.Run) -> Result[Unit, Error] {
  xsh_test.expect(ran.code == 0 and ran.out == "", f"{label}: exit {ran.code}: {ran.out}{ran.err}")
}

proc denied(ran: xsh_test.Run, reason: Str) -> Result[Unit, Error] {
  xsh_test.same_int(ran.err, ran.code, 0)?
  let answer = json.decode(ran.out)?
  xsh_test.same("the event", bridge_lab.at(answer, ["hookSpecificOutput", "hookEventName"]), "PreToolUse")?
  xsh_test.same("the decision", bridge_lab.at(answer, ["hookSpecificOutput", "permissionDecision"]), "deny")?
  for text in [reason, "USR_DELEGATION=native"] { xsh_test.has("the reason", bridge_lab.at(answer, ["hookSpecificOutput", "permissionDecisionReason"]), text)? }
}

proc guarded() -> Result[Unit, Error] {
  let lab = new_lab("guarded")?
  denied(hooked(lab, agent(lab, "sonnet")?)?, "Start the lane with worker_start")?
  (lab.root / "login").write("Not logged in\n")?
  passes("no route", hooked(lab, agent(lab, "sonnet")?)?)
}

proc hanging() -> Result[Unit, Error] {
  let lab = new_lab("hanging")?
  let settings = json.read(source / "dotfiles/base/.claude/settings.json")?
  var limits: List[Int] = []
  for group in json.get(settings, ["hooks", "PreToolUse"], null).require(List[Any])? {
    for hook in json.get(group, ["hooks"], null).require(List[Any])? {
      if bridge_lab.at(hook, ["command"]).ends_with("claude-agent-guard") { limits += [bridge_lab.at(hook, ["timeout"]).parse_int()?] }
    }
  }
  xsh_test.same_int("the hooks that run the guard", limits.len(), 1)?
  xsh_test.write_exec(lab.root / ".local/bin/git", "#!/bin/sh\nexec sleep 30\n")?
  let began = time.now()
  denied(hooked(lab, agent(lab, "sonnet")?)?, "did not finish")?
  let took = time.now() - began
  xsh_test.expect(took < limits[0] * 1000, f"the guard took {took} ms of {limits[0]} s")
}

proc unguarded() -> Result[Unit, Error] {
  let lab = new_lab("unguarded")?
  for model in ["opus", "haiku"] { passes(model, hooked(lab, agent(lab, model)?)?)? }
  for event in ["null", "[]", r"""{"tool_name":"Agent","cwd":1,"tool_input":{"model":"sonnet"}}""", r"""{"tool_name":"Bash","cwd":"/","tool_input":{"model":"sonnet"}}"""] {
    passes(event, hooked(lab, event)?)?
  }
  passes("native delegation", hooked(lab, agent(lab, "sonnet")?, changes: {USR_DELEGATION: "native"})?)?
  xsh_test.expect(!(lab.root / "logins").exists()?, "a passed call asked for routes")?
  let elsewhere = hooked(lab, r"""{"tool_name":"Agent","cwd":"/","tool_input":{"model":"sonnet"}}""")?
  xsh_test.expect(elsewhere.code == 1 and elsewhere.out == "", f"a check that failed: exit {elsewhere.code}: {elsewhere.out}")?
  bridge_checkout.set_bridge(lab.checkout, false)?
  passes("a bridge that is off", hooked(lab, agent(lab, "sonnet")?)?)
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "an-owner-command-is-journaled-once-before-its-effect" => journaled()
    "a-refused-owner-command-says-why-and-journals-nothing" => refused()
    "partial-work-is-not-interrupted" => partial()
    "a-failure-after-the-journal-is-uncertain" => uncertain()
    "native-sonnet-is-denied-while-every-guarded-tier-has-a-route" => guarded()
    "a-route-check-that-hangs-denies-in-time" => hanging()
    "everything-else-passes-the-guard" => unguarded()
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
