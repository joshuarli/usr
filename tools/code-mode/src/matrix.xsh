##! Live CM-1 matrix: dependent steps, paths computed at run time, concurrent same-file edits and a failing inner call.
##! Code Mode only. One prompt to the account's model through the harness shim, in the scratch workspace that the journey prepares, so it spends subscription usage. The scratch tree is removed; the transcript stays under ~/.claude/projects.
##! Exit status: 0 passed, 1 failed, 2 usage, 3 gated (Code Mode did not start). SIGINT, SIGTERM or SIGHUP stops Claude, removes the scratch tree, and the run then dies by that signal. Further signals during that cleanup are ignored, so it always finishes: Claude gets SIGTERM, then SIGKILL after 5 s.

use admission
use journey
use session
use transcript

## The word the final reply starts with.
export const MARKER = "MATRIX-1-DONE"
## How many concurrent edits the script makes on slots.txt.
export const SLOTS = 5
const HELP = """Live CM-1 matrix: dependent steps, paths computed at run time, concurrent same-file edits and a failing inner call.

    sh tools/code-mode/matrix

Code Mode only. One prompt to the account's model through the harness shim, in the scratch workspace that
journey prepares, so it spends subscription usage. The scratch tree is removed; the transcript stays under
~/.claude/projects.

Exit status: 0 passed, 1 failed, 2 usage, 3 gated (Code Mode did not start). SIGINT, SIGTERM or SIGHUP stops
Claude, removes the scratch tree, and the run then dies by that signal. Further signals during that cleanup are
ignored, so it always finishes: Claude gets SIGTERM, then SIGKILL after 5 s."""

## A file the index lists and the integer it holds.
export type Listed = {path: Str, number: Int}

## The files index.txt lists.
export const NUMBERS = [Listed(path: "src/n1.txt", number: 7), Listed(path: "src/deep/n2.txt", number: 11), Listed(path: "src/n3.txt", number: 24)]

## The integers' sum, which result.txt must hold.
export pure total() -> Int {
  var sum = 0
  for listed in NUMBERS { sum += listed.number }
  sum
}

## The prompt the run sends.
export pure prompt() -> Str {
  "MATRIX-1. In ONE REPL script, in order: (1) read index.txt, which lists file paths one per line, then read every " +
  "listed file concurrently and write result.txt containing only the sum of the integers they hold; (2) after that " +
  "write finishes, run `sh check.sh` and keep its exit code and output; (3) then, all at once with Promise.all, make " +
  f"{SLOTS} separate edit calls on slots.txt, call i replacing the line slot<i>=todo with slot<i>=done for i from 0 to " +
  f"{SLOTS - 1}; (4) read missing.txt inside try/catch and keep the error message. Reply starting with {MARKER} and a " +
  "JSON object {check_exit, check_output, missing_error}."
}

## The check.sh the workspace holds.
export pure check_script() -> Str {
  f"test \"$(cat result.txt)\" = \"{total()}\" && echo sum-ok || {{ echo sum-wrong; exit 1; }}\n"
}

## Writes the files the prompt refers to into the workspace.
export proc seed(workspace: Path) -> Result[Unit, Error] {
  var index = ""
  for listed in NUMBERS {
    index = index + listed.path + "\n"
    let target = fp"{workspace}/{listed.path}"
    target.parent().mkdir(parents: true)?
    target.write(f"{listed.number}\n")?
  }
  fp"{workspace}/index.txt".write(index)?
  fp"{workspace}/check.sh".write(check_script())?
  var slots = ""
  for slot in range(SLOTS) { slots = slots + f"slot{slot}=todo\n" }
  fp"{workspace}/slots.txt".write(slots)?
  Ok()
}

## The JSON object the final reply carries, or null when there is none or it does not parse as an object.
export proc answer(records: List[Any]) -> Any {
  guard let text = journey.reply_starting(records, MARKER) else { return null }
  let found = rx"(?s)\{.*\}".find(text)
  if found.len() == 0 { return null }
  match json.decode(found[0].text) {
    Ok(value) => {
      if transcript.is_object(value) { return value }
      return null
    }
    Err(_) => { return null }
  }
}

proc event_of(hook: Any) -> Str {
  transcript.text_at(hook, ["event"])
}

proc tool_of(hook: Any) -> Str {
  transcript.text_at(hook, ["tool"])
}

proc scripted(hook: Any) -> Bool {
  transcript.text_at(hook, ["id"]).starts_with("repl_")
}

## True when every slots.txt edit started before the first one finished.
export proc overlapped(hooks: List[Any]) -> Bool {
  var events: List[Str] = []
  for hook in hooks {
    if tool_of(hook) == "Edit" and transcript.text_at(hook, ["path"]).ends_with("slots.txt") { events = events.push(event_of(hook)) }
  }
  for position in range(events.len()) {
    if events[position] == "PostToolUse" { return position == SLOTS }
  }
  false
}

## The is_error of each script call to tool on a path ending in suffix, from the transcript's own records.
export proc script_errors(records: List[Any], tool: Str, suffix: Str) -> List[Bool] {
  var ids: List[Str] = []
  for record in records {
    if !transcript.truthy(transcript.any_at(record, ["isVirtual"])) { continue }
    for block in transcript.blocks(record) {
      if transcript.text_at(block, ["type"]) == "tool_use" and transcript.text_at(block, ["name"]) == tool and transcript.text_at(block, ["input", "file_path"]).ends_with(suffix) {
        ids = ids.push(transcript.text_at(block, ["id"]))
      }
    }
  }
  var errors: List[Bool] = []
  for record in records {
    if !transcript.truthy(transcript.any_at(record, ["isVirtual"])) { continue }
    for block in transcript.blocks(record) {
      if transcript.text_at(block, ["type"]) == "tool_result" and transcript.text_at(block, ["tool_use_id"]) in ids {
        errors = errors.push(transcript.truthy(transcript.any_at(block, ["is_error"])))
      }
    }
  }
  errors
}

proc target_of(hook: Any, workspace: Str) -> Str {
  let located = transcript.text_at(hook, ["path"])
  let named = if located != "" { located } else { transcript.text_at(hook, ["command"]) }
  let prefix = workspace + "/"
  if named.starts_with(prefix) { named[prefix.count_chars()..] } else { named }
}

proc first_index(hooks: List[Any], workspace: Str, event: Str, tool: Str, name: Str) -> Int? {
  for position in range(hooks.len()) {
    let hook = hooks[position]
    if event_of(hook) == event and tool_of(hook) == tool and scripted(hook) and target_of(hook, workspace) == name { return position }
  }
  null
}

proc passed_check(reply: Any) -> Bool {
  let exit_code = transcript.any_at(reply, ["check_exit"])
  var is_zero = false
  match exit_code.require(Int) {
    Ok(number) => { is_zero = number == 0 }
    Err(_) => {}
  }
  let output = transcript.any_at(reply, ["check_output"])
  let shown = match output.require(Str) {
    Ok(text) => text
    Err(_) => { json.encode(output) ?? "" }
  }
  is_zero and "sum-ok" in shown
}

## Every way the run fails the matrix; empty when it passes.
export proc verdict(hooks: List[Any], records: List[Any], files: Map[Any], workspace: Str) -> Result[List[Str], Error] {
  var problems: List[Str] = []
  var outer: List[Str] = []
  var nested = false
  for hook in hooks {
    if !scripted(hook) and event_of(hook) == "PreToolUse" and tool_of(hook) != "Poll" { outer = outer.push(tool_of(hook)) }
    if tool_of(hook) == "REPL" and scripted(hook) { nested = true }
  }
  if outer != ["REPL"] { problems = problems.push("the turn did not run as exactly one outer REPL call") }
  if nested { problems = problems.push("a script started another REPL call") }
  var paths = ["index.txt"]
  for listed in NUMBERS { paths = paths.push(listed.path) }
  for name in paths {
    if first_index(hooks, workspace, "PreToolUse", "Read", name) == null {
      problems = problems.push(f"{name} was not read" + (if name != "index.txt" { ", though index.txt names it" } else { "" }))
    }
  }
  let index_done = first_index(hooks, workspace, "PostToolUse", "Read", "index.txt")
  let write_start = first_index(hooks, workspace, "PreToolUse", "Write", "result.txt")
  let write_done = first_index(hooks, workspace, "PostToolUse", "Write", "result.txt")
  let check_start = first_index(hooks, workspace, "PreToolUse", "Bash", "sh check.sh")
  if write_start == null or write_done == null or check_start == null {
    problems = problems.push("the dependent write and check did not both run")
  } else {
    if check_start < write_done { problems = problems.push("check.sh started before the write of result.txt finished") }
    var early = false
    for listed in NUMBERS {
      let done = first_index(hooks, workspace, "PostToolUse", "Read", listed.path)
      if done == null or done > write_start { early = true }
    }
    if early { problems = problems.push("result.txt was written before every input was read") }
  }
  if index_done != null {
    var before = false
    for listed in NUMBERS {
      let start = first_index(hooks, workspace, "PreToolUse", "Read", listed.path)
      if start != null and start < index_done { before = true }
    }
    if before { problems = problems.push("a listed file was read before index.txt was") }
  }
  let result = transcript.str_at(files, ["result.txt"])
  if result != f"{total()}" { problems = problems.push(f"result.txt holds {transcript.shown(result)}, not the sum") }
  var edits = 0
  for hook in hooks {
    if tool_of(hook) == "Edit" and target_of(hook, workspace) == "slots.txt" and event_of(hook) == "PreToolUse" { edits += 1 }
  }
  if edits != SLOTS {
    problems = problems.push(f"expected {SLOTS} edit calls on slots.txt, saw {edits}")
  } else if !overlapped(hooks) {
    problems = problems.push("the slots.txt edits ran one at a time, so the concurrent case was not exercised")
  }
  var wanted = ""
  for slot in range(SLOTS) { wanted = wanted + f"slot{slot}=done\n" }
  if transcript.str_at(files, ["slots.txt"]) != wanted { problems = problems.push("a concurrent edit to slots.txt was lost or duplicated") }
  let reply = answer(records)
  if reply == null {
    problems = problems.push(f"no {MARKER} reply with a JSON object")
  } else if !passed_check(reply) {
    problems = problems.push("the script did not see check.sh pass")
  }
  if first_index(hooks, workspace, "PreToolUse", "Read", "missing.txt") == null { problems = problems.push("the failing read never ran") }
  let reached = script_errors(records, "Read", "missing.txt") == [true] and reply != null and transcript.truthy(transcript.any_at(reply, ["missing_error"]))
  if !reached { problems = problems.push("the failing read did not reach the script as an error") }
  Ok(problems)
}

proc attempt(root: Path, checkout: Path) -> Result[Int, Error] {
  let workspace = journey.prepare(root, checkout)?
  seed(workspace)?
  var live = session.launch(workspace, true, [], {})?
  defer { let _ = session.close(live) }
  let admitted = session.admit(live)?
  live = admitted.session
  if admitted.state != .On {
    let shown = if admitted.state == null { "no-banner" } else { admission.label(admitted.state ?? .NoBanner) }
    print (json.encode({gate: f"Code Mode did not start ({shown})"})?)
    return Ok(3)
  }
  live = session.send(live, prompt())?
  let limit = admission.now_millis()? + 300000
  while admission.now_millis()? < limit and !session.exited(live) {
    live = session.pump(live, 500)?
    var done = false
    for candidate in journey.transcripts(workspace)? {
      if answer(transcript.records(candidate)?) != null { done = true }
    }
    if done { break }
  }
  live = session.pump(live, 3000)?
  live = session.close(live)?
  let hooks = transcript.records(journey.log_of(root))?
  var records: List[Any] = []
  var names: List[Str] = []
  for candidate in journey.transcripts(workspace)? {
    records = records + transcript.records(candidate)?
    names = names.push(candidate.display())
  }
  var files: Map[Any] = {}
  let result = fp"{workspace}/result.txt"
  files["result.txt"] = if result.exists() ?? false { result.read_text()?.trim() } else { null }
  let slots = fp"{workspace}/slots.txt"
  files["slots.txt"] = if slots.exists() ?? false { slots.read_text()? } else { null }
  let problems = verdict(hooks, records, files, workspace.display())?
  var report: Map[Any] = {}
  report["ok"] = problems.len() == 0
  report["problems"] = problems
  report["files"] = files
  report["reply"] = answer(records)
  report["edits_overlapped"] = overlapped(hooks)
  report["transcripts"] = names |> sort()
  print (json.encode(report, pretty: true)?)
  Ok(if problems.len() == 0 { 0 } else { 1 })
}

## Runs the matrix command line against the checkout at root and returns its exit status.
export proc run_cli(argv: List[Str], root: Path) -> Result[Int, Error] {
  if argv == ["--help"] {
    print $HELP
    return Ok(0)
  }
  if argv.len() > 0 {
    eprint "usage: matrix [--help]"
    return Ok(2)
  }
  if session.shim()? == null {
    print (json.encode({gate: "~/.local/lib/harness-shims/claude is not installed"})?)
    return Ok(3)
  }
  session.listen()?
  let scratch = journey.fresh_dir(fp"{root}/.work/tmp", "code-mode-matrix-")?
  let outcome = attempt(scratch, root)
  let _ = scratch.remove()
  match outcome {
    Ok(status) => { return Ok(status) }
    Err(failure) => {
      if failure is session.Halt.Interrupted {
        let left = if scratch.exists() ?? false { f"; could not remove {scratch}" } else { "" }
        eprint f"matrix: interrupted by {session.signal_name(failure.message)}; stopped Claude and removed the scratch tree{left}"
        return session.die_by(failure.message)
      }
      return Err(failure)
    }
  }
}
