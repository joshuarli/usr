##! Offline tests for the CM-1 matrix: its verdict against a passing run and a mutant for each requirement, the seed it writes, and its signal handling against a fake shim.

use journey
use matrix
use rig
use transcript
use xsh_test

const TERM_NUMBER = 15
const WS = "/w"

type Fixture = {hooks: List[Any], records: List[Any], files: Map[Any]}

enum Mutant: Str {
  DynamicPathSkipped = "dynamic path skipped",
  CheckAlongsideWrite = "check alongside write",
  WriteBeforeReadsFinished = "write before reads finished",
  ListedFileReadBeforeTheIndex = "listed file read before the index",
  IndexNeverRead = "index never read",
  TwoOuterScripts = "two outer scripts",
  NoOuterScript = "no outer script",
  DependentStepsMissing = "dependent steps missing",
  ResultMissing = "result missing",
  EditsOneAtATime = "edits one at a time",
  FailingReadNeverRan = "failing read never ran",
  FailureOnlyClaimed = "failure only claimed",
  CheckExitNotAnInteger = "check exit not an integer",
  NoReply = "no reply",
  WrongSum = "wrong sum",
  LostConcurrentEdit = "lost concurrent edit",
  EditsMergedIntoOne = "edits merged into one",
  SwallowedFailure = "swallowed failure",
  CheckFailed = "check failed",
  CallOutsideAScript = "call outside a script",
}

proc mutants() -> List[Mutant] {
  var all: List[Mutant] = []
  all = [.DynamicPathSkipped, .CheckAlongsideWrite, .WriteBeforeReadsFinished, .ListedFileReadBeforeTheIndex, .IndexNeverRead, .TwoOuterScripts,
         .NoOuterScript, .DependentStepsMissing, .ResultMissing, .EditsOneAtATime, .FailingReadNeverRan, .FailureOnlyClaimed,
         .CheckExitNotAnInteger, .NoReply, .WrongSum, .LostConcurrentEdit, .EditsMergedIntoOne, .SwallowedFailure, .CheckFailed, .CallOutsideAScript]
  all
}

proc hook(event: Str, tool: Str, name: Str = "", command: Str = "", ident: Str = "repl_x") -> Any {
  var entry: Map[Any] = {}
  entry["event"] = event
  entry["tool"] = tool
  entry["id"] = ident
  entry["path"] = if name == "" { null } else { f"{WS}/{name}" }
  entry["command"] = if command == "" { null } else { command }
  entry
}

proc both(tool: Str, name: Str = "", command: Str = "") -> List[Any] {
  [hook("PreToolUse", tool, name, command), hook("PostToolUse", tool, name, command)]
}

proc reply_record(text: Str) -> Any {
  var record: Map[Any] = {}
  record["type"] = "assistant"
  record["message"] = {content: [{type: "text", text: text}]}
  record
}

const PASSING_REPLY = "{\"check_exit\": 0, \"check_output\": \"sum-ok\", \"missing_error\": \"File does not exist\"}"

proc passing() -> Fixture {
  var hooks: List[Any] = [hook("PreToolUse", "REPL", ident: "toolu_outer")] + both("Read", "index.txt")
  for listed in matrix.NUMBERS { hooks = hooks.push(hook("PreToolUse", "Read", listed.path)) }
  for listed in matrix.NUMBERS { hooks = hooks.push(hook("PostToolUse", "Read", listed.path)) }
  hooks = hooks + both("Write", "result.txt") + both("Bash", command: "sh check.sh")
  for _ in range(matrix.SLOTS) { hooks = hooks.push(hook("PreToolUse", "Edit", "slots.txt")) }
  for _ in range(matrix.SLOTS) { hooks = hooks.push(hook("PostToolUse", "Edit", "slots.txt")) }
  hooks = hooks + [hook("PreToolUse", "Read", "missing.txt"), hook("PostToolUse", "REPL", ident: "toolu_outer")]
  var attempt: Map[Any] = {}
  attempt["type"] = "assistant"
  attempt["isVirtual"] = true
  attempt["message"] = {content: [{type: "tool_use", id: "repl_missing", name: "Read", input: {file_path: f"{WS}/missing.txt"}}]}
  var failure: Map[Any] = {}
  failure["type"] = "user"
  failure["isVirtual"] = true
  failure["message"] = {content: [{type: "tool_result", tool_use_id: "repl_missing", is_error: true, content: "File does not exist"}]}
  var slots = ""
  for slot in range(matrix.SLOTS) { slots = slots + f"slot{slot}=done\n" }
  var files: Map[Any] = {}
  files["result.txt"] = f"{matrix.total()}"
  files["slots.txt"] = slots
  Fixture(hooks: hooks, records: [attempt, failure, reply_record(matrix.MARKER + " " + PASSING_REPLY)], files: files)
}

proc verdict_of(found: Fixture) -> Result[List[Str], Error] {
  matrix.verdict(found.hooks, found.records, found.files, WS)
}

proc matching(hook: Any, event: Str, tool: Str, key: Str) -> Bool {
  let described = transcript.text_at(hook, ["path"]) + transcript.text_at(hook, ["command"])
  transcript.text_at(hook, ["event"]) == event and transcript.text_at(hook, ["tool"]) == tool and key in described
}

proc index_of(hooks: List[Any], event: Str, tool: Str, key: Str) -> Result[Int, Error] {
  for position in range(hooks.len()) {
    if matching(hooks[position], event, tool, key) { return Ok(position) }
  }
  Err(xsh_test.TestError.Failed(f"no {event} {tool} hook on {key}"))
}

proc without(hooks: List[Any], position: Int) -> List[Any] {
  hooks[..position] + hooks[position + 1..]
}

proc inserted(hooks: List[Any], position: Int, entry: Any) -> List[Any] {
  hooks[..position] + [entry] + hooks[position..]
}

proc reply_with(found: Fixture, text: Str) -> Fixture {
  var records = found.records
  records[records.len() - 1] = reply_record(matrix.MARKER + " " + text)
  Fixture(hooks: found.hooks, records: records, files: found.files)
}

proc mutated(kind: Mutant) -> Result[Fixture, Error] {
  let base = passing()
  var hooks = base.hooks
  var records = base.records
  var files = base.files
  match kind {
    DynamicPathSkipped => { hooks = without(hooks, index_of(hooks, "PreToolUse", "Read", "n2.txt")?) }
    CheckAlongsideWrite => {
      hooks = without(hooks, index_of(hooks, "PostToolUse", "Write", "result.txt")?)
      hooks = inserted(hooks, index_of(hooks, "PreToolUse", "Bash", "check.sh")? + 1, hook("PostToolUse", "Write", "result.txt"))
    }
    WriteBeforeReadsFinished => {
      hooks = without(hooks, index_of(hooks, "PostToolUse", "Read", "n3.txt")?)
      hooks = inserted(hooks, index_of(hooks, "PreToolUse", "Write", "result.txt")? + 1, hook("PostToolUse", "Read", "src/n3.txt"))
    }
    ListedFileReadBeforeTheIndex => {
      let position = index_of(hooks, "PreToolUse", "Read", "n1.txt")?
      let moved = hooks[position]
      hooks = inserted(without(hooks, position), 1, moved)
    }
    IndexNeverRead => {
      var kept: List[Any] = []
      for entry in hooks { if !transcript.text_at(entry, ["path"]).ends_with("index.txt") { kept = kept.push(entry) } }
      hooks = kept
    }
    TwoOuterScripts => { hooks = hooks.push(hook("PreToolUse", "REPL", ident: "toolu_2")) }
    NoOuterScript => {
      var kept: List[Any] = []
      for entry in hooks { if transcript.text_at(entry, ["tool"]) != "REPL" { kept = kept.push(entry) } }
      hooks = kept
    }
    DependentStepsMissing => { hooks = without(hooks, index_of(hooks, "PreToolUse", "Bash", "check.sh")?) }
    ResultMissing => { files["result.txt"] = null }
    EditsOneAtATime => {
      var kept: List[Any] = []
      for entry in hooks { if transcript.text_at(entry, ["tool"]) != "Edit" { kept = kept.push(entry) } }
      for _ in range(matrix.SLOTS) { kept = kept + both("Edit", "slots.txt") }
      hooks = kept
    }
    FailingReadNeverRan => { hooks = without(hooks, index_of(hooks, "PreToolUse", "Read", "missing.txt")?) }
    FailureOnlyClaimed => { records[1] = json.set(records[1], ["message", "content", 0, "is_error"], false)? }
    CheckExitNotAnInteger => { return Ok(reply_with(base, "{\"check_exit\": false, \"check_output\": \"sum-ok\", \"missing_error\": \"x\"}")) }
    NoReply => { records = records[..records.len() - 1] }
    WrongSum => { files["result.txt"] = "41" }
    LostConcurrentEdit => { files["slots.txt"] = (transcript.str_at(files, ["slots.txt"]) ?? "").replace("slot3=done", with: "slot3=todo") }
    EditsMergedIntoOne => {
      var kept: List[Any] = []
      var seen = false
      for entry in hooks {
        if transcript.text_at(entry, ["tool"]) == "Edit" and transcript.text_at(entry, ["event"]) == "PreToolUse" {
          if !seen { kept = kept.push(entry) }
          seen = true
        } else {
          kept = kept.push(entry)
        }
      }
      hooks = kept
    }
    SwallowedFailure => { return Ok(reply_with(base, "{\"check_exit\": 0, \"check_output\": \"sum-ok\", \"missing_error\": null}")) }
    CheckFailed => { return Ok(reply_with(base, "{\"check_exit\": 1, \"check_output\": \"sum-wrong\", \"missing_error\": \"x\"}")) }
    CallOutsideAScript => { hooks = hooks.push(hook("PreToolUse", "Read", "a.txt", ident: "toolu_r")) }
  }
  Ok(Fixture(hooks: hooks, records: records, files: files))
}

pure expected_for(kind: Mutant) -> Str {
  match kind {
    DynamicPathSkipped => "src/deep/n2.txt was not read, though index.txt names it"
    CheckAlongsideWrite => "check.sh started before the write of result.txt finished"
    WriteBeforeReadsFinished => "result.txt was written before every input was read"
    ListedFileReadBeforeTheIndex => "a listed file was read before index.txt was"
    IndexNeverRead => "index.txt was not read"
    TwoOuterScripts => "the turn did not run as exactly one outer REPL call"
    NoOuterScript => "the turn did not run as exactly one outer REPL call"
    DependentStepsMissing => "the dependent write and check did not both run"
    ResultMissing => "result.txt holds None, not the sum"
    EditsOneAtATime => "the slots.txt edits ran one at a time, so the concurrent case was not exercised"
    FailingReadNeverRan => "the failing read never ran"
    FailureOnlyClaimed => "the failing read did not reach the script as an error"
    CheckExitNotAnInteger => "the script did not see check.sh pass"
    NoReply => "no MATRIX-1-DONE reply with a JSON object"
    WrongSum => "result.txt holds '41', not the sum"
    LostConcurrentEdit => "a concurrent edit to slots.txt was lost or duplicated"
    EditsMergedIntoOne => "expected 5 edit calls on slots.txt, saw 1"
    SwallowedFailure => "the failing read did not reach the script as an error"
    CheckFailed => "the script did not see check.sh pass"
    CallOutsideAScript => "the turn did not run as exactly one outer REPL call"
  }
}

proc test_passing_run() -> Result[Unit, Error] {
  xsh_test.expect(verdict_of(passing())? == [], "the passing run has no problems")?
  xsh_test.expect(matrix.overlapped(passing().hooks), "the passing run overlaps its edits")
}

proc test_mutants_are_rejected() -> Result[Unit, Error] {
  for kind in mutants() {
    let problems = verdict_of(mutated(kind)?)?
    xsh_test.expect(expected_for(kind) in problems, f"{json.encode(kind)?}: {expected_for(kind)} is not among {problems.join(separator: "; ")}")?
  }
  Ok()
}

proc test_sigterm_stops_claude_removes_scratch_and_dies_by_the_signal(root: Path, base: Path) -> Result[Unit, Error] {
  let home = fp"{base}/home"
  let shims = fp"{home}/.local/lib/harness-shims"
  shims.mkdir(parents: true)?
  let pidfile = fp"{home}/child.pid"
  xsh_test.write_exec(fp"{shims}/claude", f"#!/bin/sh\necho $$ > {pidfile}\nexec sleep 300\n")?
  let scratch = fp"{root}/.work/tmp"
  scratch.mkdir(parents: true)?
  let before = scratch.glob("code-mode-matrix-*")?
  let errors = fp"{base}/stderr"
  var overlay: Map[Str] = {}
  overlay["HOME"] = home.display()
  overlay["SYNC_XSH_CACHE"] = env.get("SYNC_XSH_CACHE") ?? f"{env.get("HOME")?}/.cache/usr-xsh"
  let launched = spawn process.command_argv("sh", ["sh", f"{root}/tools/code-mode/matrix"], cwd: root,
    env: {key: bytes.from_text(value) for {key, value} in overlay}, stdin: p"/dev/null", stdout: p"/dev/null", stderr: errors)?
  for _ in range(1200) {
    if pidfile.exists() ?? false { break }
    time.sleep(50ms)?
  }
  xsh_test.expect(pidfile.exists() ?? false, f"the fake shim never started: {errors.read_text() ?? ""}")?
  let child = pidfile.read_text()?.parse_uint()?
  xsh_test.send_signal(launched.pid, "TERM")?
  let status = xsh_test.reaped([launched], 60s)?
  xsh_test.killed_by("matrix", status, TERM_NUMBER)?
  xsh_test.has("stderr", errors.read_text()?, "interrupted by SIGTERM")?
  xsh_test.expect(scratch.glob("code-mode-matrix-*")? == before, "the scratch tree was not removed")?
  var alive = true
  match process.kill(child, "0") {
    Ok(_) => { alive = true }
    Err(_) => { alive = false }
  }
  xsh_test.expect(!alive, "the fake Claude is still running")
}

proc test_usage(root: Path) -> Result[Unit, Error] {
  xsh_test.same_int("extra argument", matrix.run_cli(["extra"], root)?, 2)
}

proc test_serialized_edits_are_not_overlapped() -> Result[Unit, Error] {
  var hooks: List[Any] = []
  for _ in range(matrix.SLOTS) { hooks = hooks + both("Edit", "slots.txt") }
  xsh_test.expect(!matrix.overlapped(hooks), "edits that never overlap are not concurrent")
}

proc test_seed_and_check_agree(base: Path) -> Result[Unit, Error] {
  matrix.seed(base)?
  fp"{base}/result.txt".write(f"{matrix.total()}")?
  let agreed = xsh_test.exec(["sh", "check.sh"], base)?
  xsh_test.same("check output", agreed.out, "sum-ok\n")?
  fp"{base}/result.txt".write("0")?
  let refused = xsh_test.exec(["sh", "check.sh"], base)?
  xsh_test.same_int("check exit", refused.code, 1)
}

proc run_case(root: Path, name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let base = scratch.host_path()?
  match name {
    "passing-run" => test_passing_run()
    "mutants-are-rejected" => test_mutants_are_rejected()
    "sigterm-stops-claude-removes-scratch-and-dies-by-the-signal" => test_sigterm_stops_claude_removes_scratch_and_dies_by_the_signal(root, base)
    "usage" => test_usage(root)
    "serialized-edits-are-not-overlapped" => test_serialized_edits_are_not_overlapped()
    "seed-and-check-agree" => test_seed_and_check_agree(base)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

const CASES = ["passing-run", "mutants-are-rejected", "sigterm-stops-claude-removes-scratch-and-dies-by-the-signal", "usage",
  "serialized-edits-are-not-overlapped", "seed-and-check-agree"]

let root = Path(args[0])
let selected = if args.len() > 1 { args[1..] } else { CASES }
var failures = 0
for name in selected {
  if !rig.run_named(name, run_case(root, name)) { failures += 1 }
}
exit rig.finish(failures, selected.len())
