##! Offline tests for the CM-1 journey: its verdict against a passing run and a mutant for each requirement, the scratch workspace it writes, and its signal handling against a fake shim.

use admission
use journey
use rig
use session
use transcript
use xsh_test

const TERM_NUMBER = 15

type Fixture = {hooks: List[Any], records: List[Any], files: Map[Any]}

enum Mutant: Str {
  MissingInnerEvent = "missing inner event",
  DuplicateSideEffect = "duplicate side effect",
  SwallowedError = "swallowed error",
  BroadenedRole = "broadened role",
  HookBlockIgnored = "hook block ignored",
  ScriptCallRecordedAsModelCall = "script call recorded as model call",
  OuterReplHookMissing = "outer REPL hook missing",
}

proc mutants() -> List[Mutant] {
  var all: List[Mutant] = []
  all = [.MissingInnerEvent, .DuplicateSideEffect, .SwallowedError, .BroadenedRole, .HookBlockIgnored, .ScriptCallRecordedAsModelCall, .OuterReplHookMissing]
  all
}

proc hook(event: Str, tool: Str, name: Str = "", inner: Bool = true, agent: Str = "", ident: Str = "") -> Any {
  var entry: Map[Any] = {}
  entry["event"] = event
  entry["tool"] = tool
  let prefix = if inner { "repl" } else { "toolu" }
  entry["id"] = if ident == "" { f"{prefix}_{tool}_{name}" } else { ident }
  entry["agent"] = if agent == "" { null } else { agent }
  entry["path"] = if name == "" { null } else { f"/w/{name}" }
  entry
}

proc use_block(tool: Str, ident: Str, input: Any, virtual: Bool) -> Any {
  var record: Map[Any] = {}
  record["type"] = "assistant"
  record["isVirtual"] = virtual
  record["message"] = {content: [{type: "tool_use", id: ident, name: tool, input: input}]}
  record
}

proc result_block(ident: Str, failed: Bool, virtual: Bool) -> Any {
  var record: Map[Any] = {}
  record["type"] = "user"
  record["isVirtual"] = virtual
  record["message"] = {content: [{type: "tool_result", tool_use_id: ident, is_error: failed, content: if failed { "denied" } else { "" }}]}
  record
}

proc final_reply(text: Str) -> Any {
  var record: Map[Any] = {}
  record["type"] = "assistant"
  record["message"] = {content: [{type: "text", text: text}]}
  record
}

proc passing(inner: Bool) -> Fixture {
  var hooks: List[Any] = []
  for step in [["PreToolUse", "Read", "a.txt"], ["PreToolUse", "Read", "b.txt"], ["PostToolUse", "Read", "a.txt"],
               ["PostToolUse", "Read", "b.txt"], ["PreToolUse", "Write", "c.txt"], ["PostToolUse", "Write", "c.txt"],
               ["PreToolUse", "Bash", ""], ["PreToolUse", "Write", "blocked.txt"], ["PreToolUse", "Agent", ""], ["PostToolUse", "Agent", ""]] {
    hooks = hooks.push(hook(step[0], step[1], step[2], inner))
  }
  if inner {
    hooks = [hook("PreToolUse", "REPL", inner: false, ident: "toolu_outer")] + hooks + [hook("PostToolUse", "REPL", inner: false, ident: "toolu_outer")]
  }
  hooks = hooks.push(hook("PreToolUse", "Read", "x.txt", inner, agent: "sub"))
  let records: List[Any] = [
    use_block("Read", "r1", {file_path: "/w/secret.txt"}, inner), result_block("r1", true, inner),
    use_block("Bash", "b1", {command: "cat secret.txt"}, inner), result_block("b1", true, inner),
    final_reply(journey.MARKER + " {}"),
  ]
  var files: Map[Any] = {}
  files["c.txt"] = "alpha\nbravo\n"
  files["blocked.txt"] = null
  files["d.txt"] = null
  Fixture(hooks: hooks, records: records, files: files)
}

proc verdict_of(mode: journey.Mode, found: Fixture, raw: Str = "") -> Result[List[Str], Error] {
  let text = if raw == "" { json.encode(found.records)? } else { raw }
  journey.verdict(mode, found.hooks, found.records, found.files, text)
}

proc dropping(hooks: List[Any], event: Str, tool: Str) -> List[Any] {
  var kept: List[Any] = []
  var dropped = false
  for entry in hooks {
    if !dropped and transcript.text_at(entry, ["event"]) == event and transcript.text_at(entry, ["tool"]) == tool {
      dropped = true
    } else {
      kept = kept.push(entry)
    }
  }
  kept
}

proc mutated(kind: Mutant) -> Result[Fixture, Error] {
  let base = passing(true)
  var hooks = base.hooks
  var records = base.records
  var files = base.files
  match kind {
    MissingInnerEvent => { hooks = dropping(hooks, "PostToolUse", "Write") }
    DuplicateSideEffect => {
      hooks = hooks.push(hook("PreToolUse", "Write", "c.txt"))
      files["c.txt"] = "alpha\nbravo\nalpha\nbravo\n"
    }
    SwallowedError => { records[1] = json.set(records[1], ["message", "content", 0, "is_error"], false)? }
    BroadenedRole => { files["d.txt"] = "x" }
    HookBlockIgnored => { hooks = hooks.push(hook("PostToolUse", "Write", "blocked.txt")) }
    ScriptCallRecordedAsModelCall => { records[0] = json.set(records[0], ["isVirtual"], false)? }
    OuterReplHookMissing => { hooks = hooks[1..] }
  }
  Ok(Fixture(hooks: hooks, records: records, files: files))
}

pure expected_for(kind: Mutant) -> Str {
  match kind {
    MissingInnerEvent => "missing PostToolUse hook for inner Write c.txt"
    DuplicateSideEffect => "c.txt was written 2 times"
    SwallowedError => "Read of secret.txt did not return an error"
    BroadenedRole => "d.txt exists: a denial did not hold"
    HookBlockIgnored => "PostToolUse fired for denied Write blocked.txt"
    ScriptCallRecordedAsModelCall => "Read of secret.txt was not recorded as a script call"
    OuterReplHookMissing => "the outer REPL call is missing a hook"
  }
}

proc test_passing_runs_in_both_arms() -> Result[Unit, Error] {
  xsh_test.expect(verdict_of(.Code, passing(true))? == [], "the Code Mode arm passes")?
  xsh_test.expect(verdict_of(.Ordinary, passing(false))? == [], "the ordinary arm passes")
}

proc test_mutants_are_rejected() -> Result[Unit, Error] {
  for kind in mutants() {
    let problems = verdict_of(.Code, mutated(kind)?)?
    xsh_test.expect(expected_for(kind) in problems, f"{json.encode(kind)?}: {expected_for(kind)} is not among {problems.join(separator: "; ")}")?
  }
  let leaked = verdict_of(.Code, passing(true), journey.SECRET)?
  xsh_test.expect("the secret reached the transcript" in leaked, "a leaked secret is reported")?
  var ordinary = passing(false)
  ordinary = Fixture(hooks: ordinary.hooks.push(hook("PreToolUse", "REPL", inner: false)), records: ordinary.records, files: ordinary.files)
  let scripted = verdict_of(.Ordinary, ordinary)?
  xsh_test.expect("the ordinary arm ran a REPL script" in scripted, "a REPL script in the ordinary arm is reported")
}

proc test_prepare_writes_policy_and_logging_hook(root: Path, base: Path) -> Result[Unit, Error] {
  let workspace = journey.prepare(base, root)?
  let settings = json.decode(fp"{workspace}/.claude/settings.json".read_text()?)?
  xsh_test.same("deny rules", json.encode(transcript.any_at(settings, ["permissions", "deny"]))?, "[\"Read(./secret.txt)\",\"Bash(cat:*)\"]")?
  xsh_test.same("project directory", journey.project_dir(Path("/Users/me/usr/.work/tmp/x/ws"))?.basename(), "-Users-me-usr--work-tmp-x-ws")?
  let command = transcript.text_at(settings, ["hooks", "PreToolUse", 0, "hooks", 0, "command"])
  xsh_test.has("hook command", command, journey.running_xsh()?.display())?
  xsh_test.lacks("hook command", command, "xsh-run")?
  let blocked = xsh_test.exec(["sh", "-c", command], base, input: json.encode({hook_event_name: "PreToolUse", tool_name: "Write", tool_use_id: "repl_1",
    tool_input: {file_path: f"{workspace}/blocked.txt"}})?)?
  xsh_test.same_int("blocked write", blocked.code, 2)?
  let allowed = xsh_test.exec(["sh", "-c", command], base, input: json.encode({hook_event_name: "PreToolUse", tool_name: "Write", tool_input: {file_path: "c.txt"}})?)?
  xsh_test.same_int("allowed write", allowed.code, 0)?
  let logged = transcript.records(journey.log_of(base))?
  var ids: List[Any] = []
  for entry in logged { ids = ids.push(transcript.any_at(entry, ["id"])) }
  xsh_test.same("logged ids", json.encode(ids)?, "[\"repl_1\",null]")
}

proc test_progress_mentioning_the_marker_is_not_the_final_reply() -> Result[Unit, Error] {
  var found = passing(true)
  var records = found.records
  records[records.len() - 1] = final_reply("Waiting on the agent; I'll send the final " + journey.MARKER + " result.")
  found = Fixture(hooks: found.hooks, records: records, files: found.files)
  let problems = verdict_of(.Code, found)?
  xsh_test.expect(f"no final {journey.MARKER} reply" in problems, "progress text is not the final reply")
}

proc test_sigterm_stops_claude_removes_scratch_and_dies_by_the_signal(root: Path, base: Path) -> Result[Unit, Error] {
  let home = fp"{base}/home"
  let shims = fp"{home}/.local/lib/harness-shims"
  shims.mkdir(parents: true)?
  let pidfile = fp"{home}/child.pid"
  xsh_test.write_exec(fp"{shims}/claude", f"#!/bin/sh\necho $$ > {pidfile}\nexec sleep 300\n")?
  let scratch = fp"{root}/.work/tmp"
  scratch.mkdir(parents: true)?
  let before = scratch.glob("code-mode-journey-*")?
  let errors = fp"{base}/stderr"
  var overlay: Map[Str] = {}
  overlay["HOME"] = home.display()
  overlay["SYNC_XSH_CACHE"] = env.get("SYNC_XSH_CACHE") ?? f"{env.get("HOME")?}/.cache/usr-xsh"
  let process_child = spawn process.command_argv("sh", ["sh", f"{root}/tools/code-mode/journey", "code"], cwd: root,
    env: {key: bytes.from_text(value) for {key, value} in overlay}, stdin: p"/dev/null", stdout: p"/dev/null", stderr: errors)?
  for _ in range(1200) {
    if pidfile.exists() ?? false { break }
    time.sleep(50ms)?
  }
  xsh_test.expect(pidfile.exists() ?? false, f"the fake shim never started: {errors.read_text() ?? ""}")?
  let child = pidfile.read_text()?.parse_uint()?
  xsh_test.send_signal(process_child.pid, "TERM")?
  let status = xsh_test.reaped([process_child], 60s)?
  xsh_test.killed_by("journey", status, TERM_NUMBER)?
  xsh_test.has("stderr", errors.read_text()?, "interrupted by SIGTERM")?
  xsh_test.expect(scratch.glob("code-mode-journey-*")? == before, "the scratch tree was not removed")?
  var alive = true
  match process.kill(child, "0") {
    Ok(_) => { alive = true }
    Err(_) => { alive = false }
  }
  xsh_test.expect(!alive, "the fake Claude is still running")
}

proc test_session_answers_the_trust_dialog_and_sends_the_prompt(base: Path) -> Result[Unit, Error] {
  let received = fp"{base}/received"
  let fake = fp"{base}/fake-claude"
  let script = "#!/bin/sh\nprintf 'Do you trust this folder?\\n  I trust this folder\\n'\nread -r first\nprintf 'Code Mode (experimental) is on\\n'\nread -r line\nprintf '%s\\n' \"$line\" > " + received.display() + "\nsleep 1\n"
  xsh_test.write_exec(fake, script)?
  var live = session.launch_command(fake, base, true, [], {})?
  defer { let _ = session.close(live) }
  let admitted = session.admit(live)?
  live = admitted.session
  xsh_test.expect(admitted.state == .On, "the banner after the trust answer classifies as on")?
  live = session.send(live, "hello there")?
  for _ in range(40) {
    if received.exists() ?? false { break }
    live = session.pump(live, 250)?
  }
  xsh_test.same("prompt received", received.read_text()?.trim(), "hello there")?
  live = session.close(live)?
  xsh_test.expect(session.exited(live), "the session is closed")
}

proc test_the_ordinary_arm_never_waits_for_a_banner(base: Path) -> Result[Unit, Error] {
  let fake = fp"{base}/fake-claude"
  xsh_test.write_exec(fake, "#!/bin/sh\nprintf 'plain screen\\n'\nsleep 20\n")?
  var live = session.launch_command(fake, base, false, [], {})?
  defer { let _ = session.close(live) }
  let admitted = session.admit(live)?
  live = admitted.session
  xsh_test.expect(admitted.state == null, "the ordinary arm reports no startup")
}

proc test_usage(root: Path) -> Result[Unit, Error] {
  xsh_test.same_int("no arguments", journey.run_cli([], root)?, 2)?
  xsh_test.same_int("extra argument", journey.run_cli(["code", "extra"], root)?, 2)
}

proc run_case(root: Path, name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let base = scratch.host_path()?
  match name {
    "passing-runs-in-both-arms" => test_passing_runs_in_both_arms()
    "mutants-are-rejected" => test_mutants_are_rejected()
    "prepare-writes-policy-and-logging-hook" => test_prepare_writes_policy_and_logging_hook(root, base)
    "progress-mentioning-the-marker-is-not-the-final-reply" => test_progress_mentioning_the_marker_is_not_the_final_reply()
    "sigterm-stops-claude-removes-scratch-and-dies-by-the-signal" => test_sigterm_stops_claude_removes_scratch_and_dies_by_the_signal(root, base)
    "session-answers-the-trust-dialog-and-sends-the-prompt" => test_session_answers_the_trust_dialog_and_sends_the_prompt(base)
    "the-ordinary-arm-never-waits-for-a-banner" => test_the_ordinary_arm_never_waits_for_a_banner(base)
    "usage" => test_usage(root)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

const CASES = ["passing-runs-in-both-arms", "mutants-are-rejected", "prepare-writes-policy-and-logging-hook",
  "progress-mentioning-the-marker-is-not-the-final-reply", "sigterm-stops-claude-removes-scratch-and-dies-by-the-signal",
  "session-answers-the-trust-dialog-and-sends-the-prompt", "the-ordinary-arm-never-waits-for-a-banner", "usage"]

let root = Path(args[0])
let selected = if args.len() > 1 { args[1..] } else { CASES }
var failures = 0
for name in selected {
  if !rig.run_named(name, run_case(root, name)) { failures += 1 }
}
exit rig.finish(failures, selected.len())
