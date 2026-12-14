##! Offline tests for the CM-1 lifecycle: its verdict against a passing run and a mutant for each requirement.

use lifecycle
use rig
use transcript
use xsh_test

const MAIL = "MAILTOKEN-1"
const ASK = "ASKTOKEN-1"
const LATE = "<task-notification>\n<tool-use-id>repl_bash</tool-use-id>\n<status>completed</status>\n</task-notification>"

type Fixture = {records: List[Any], hooks: List[Any], observed: lifecycle.Observed}

enum Mutant: Str {
  MailOnlyOnTheOuterCall = "mail only on the outer call",
  MailNotReported = "mail not reported",
  TimedOutCommandKilled = "timed-out command killed",
  AskUnanswered = "ask unanswered",
  AskNeverDelivered = "ask never delivered",
  EffectBeforeCancelLost = "effect before cancel lost",
  EffectAfterCancel = "effect after cancel",
  CommandSurvivedCancel = "command survived cancel",
  CancelledCommandOutsideAScript = "cancelled command outside a script",
  LateResultLost = "late result lost",
  LateResultFromAModelCall = "late result from a model call",
  DiskNoticeRepeated = "disk notice repeated",
  DiskNoticeMissing = "disk notice missing",
  DiskNoticeOnTheOuterCall = "disk notice on the outer call",
  DeniedMcpCallDelivered = "denied MCP call delivered",
  DeniedMcpCallSucceeded = "denied MCP call succeeded",
  DeniedMcpCallSucceededCompactJson = "denied MCP call succeeded, compact JSON",
  DeniedMcpCallFailedForAnotherReason = "denied MCP call failed for another reason",
  DeniedMcpCallRanHooks = "denied MCP call ran hooks",
  ResumeLeftCodeMode = "resume left Code Mode",
  CompactLeftCodeMode = "compact left Code Mode",
  NoCompactBoundary = "no compact boundary",
  ResumeLostTheFile = "resume lost the file",
}

proc mutants() -> List[Mutant] {
  var all: List[Mutant] = []
  all = [.MailOnlyOnTheOuterCall, .MailNotReported, .TimedOutCommandKilled, .AskUnanswered, .AskNeverDelivered, .EffectBeforeCancelLost,
         .EffectAfterCancel, .CommandSurvivedCancel, .CancelledCommandOutsideAScript, .LateResultLost, .LateResultFromAModelCall,
         .DiskNoticeRepeated, .DiskNoticeMissing, .DiskNoticeOnTheOuterCall, .DeniedMcpCallDelivered, .DeniedMcpCallSucceeded,
         .DeniedMcpCallSucceededCompactJson, .DeniedMcpCallFailedForAnotherReason, .DeniedMcpCallRanHooks, .ResumeLeftCodeMode,
         .CompactLeftCodeMode, .NoCompactBoundary, .ResumeLostTheFile]
  all
}

proc prompt(text: Str) -> Any {
  var record: Map[Any] = {}
  record["type"] = "user"
  record["message"] = {content: text}
  record
}

proc call(tool: Str, ident: Str = "toolu_outer", virtual: Bool = false) -> Any {
  var record: Map[Any] = {}
  record["type"] = "assistant"
  if virtual { record["isVirtual"] = true }
  record["message"] = {content: [{type: "tool_use", id: ident, name: tool, input: {}}]}
  record
}

proc reply(text: Str) -> Any {
  var record: Map[Any] = {}
  record["type"] = "assistant"
  record["message"] = {content: [{type: "text", text: text}]}
  record
}

proc attachment(body: Any) -> Any {
  var record: Map[Any] = {}
  record["type"] = "attachment"
  record["attachment"] = body
  record
}

proc notice() -> Any {
  var body: Map[Any] = {}
  body["type"] = "hook_additional_context"
  body["toolUseID"] = "repl_write"
  body["content"] = [lifecycle.DISK_NOTICE + "15.99 GiB"]
  body
}

proc system_record(subtype: Str) -> Any {
  var record: Map[Any] = {}
  record["type"] = "system"
  record["subtype"] = subtype
  record
}

proc make_observed(ask_answered: Bool = true, sleep_alive: Bool = false, denied_delivered: Bool = false, e2: Str? = "two", e3: Str? = null) -> lifecycle.Observed {
  lifecycle.Observed(mail_token: MAIL, ask_token: ASK, deny_token: "DENYTOKEN-1", ask_answered: ask_answered, denied_delivered: denied_delivered,
                     sleep_alive: sleep_alive, e1: "one", e2: e2, e3: e3)
}

proc hook(event: Str, tool: Str, ident: Str, command: Str = "") -> Any {
  var entry: Map[Any] = {}
  entry["event"] = event
  entry["tool"] = tool
  entry["id"] = ident
  entry["command"] = if command == "" { null } else { command }
  entry
}

proc passing() -> Fixture {
  var stop_summary: Map[Any] = {}
  stop_summary["type"] = "system"
  stop_summary["subtype"] = "stop_hook_summary"
  stop_summary["hookErrors"] = [f"Unanswered asks: {ASK}"]
  let denial = "LIFECYCLE-D-DONE {\"mcp_error\": \"tools[\\\"mcp__agent-mail__send\\\"] is not a function\"}"
  let records: List[Any] = [
    prompt(lifecycle.TURN1), call("REPL"),
    attachment({type: "hook_additional_context", toolUseID: "repl_write", content: [f"send: {MAIL}"]}),
    reply("LIFECYCLE-1-DONE {\"timeout_exit\": null, \"timeout_running\": true} " + MAIL),
    attachment(notice()),
    stop_summary,
    attachment({type: "queued_command", prompt: LATE}),
    prompt(lifecycle.turn_deny("DENYTOKEN-1")), call("REPL"), reply(denial),
    prompt(lifecycle.turn2()), call("REPL"),
    prompt(lifecycle.TURN3), call("REPL"), reply("LIFECYCLE-3-DONE one"),
    system_record("compact_boundary"),
    prompt(lifecycle.TURN4), call("REPL"), reply("LIFECYCLE-4-DONE alpha"),
  ]
  Fixture(records: records, hooks: [hook("PreToolUse", "Bash", "repl_sleep", lifecycle.SLEEP)], observed: make_observed())
}

proc verdict_of(found: Fixture) -> Result[List[Str], Error] {
  lifecycle.verdict(found.records, found.hooks, found.observed)
}

proc turn_index(records: List[Any], start: Str) -> Result[Int, Error] {
  for position in range(records.len()) {
    let content = transcript.str_at(records[position], ["message", "content"])
    if content != null and (content ?? "").starts_with(start) { return Ok(position) }
  }
  Err(xsh_test.TestError.Failed(f"no turn starts with {start}"))
}

proc record_index(records: List[Any], kind: Str, key: Str, value: Str) -> Result[Int, Error] {
  for position in range(records.len()) {
    if transcript.text_at(records[position], [kind]) == value or transcript.text_at(records[position], ["attachment", key]) == value {
      return Ok(position)
    }
  }
  Err(xsh_test.TestError.Failed(f"no record with {key} {value}"))
}

proc without(records: List[Any], position: Int) -> List[Any] {
  records[..position] + records[position + 1..]
}

proc with_text(record: Any, text: Str) -> Result[Any, Error] {
  Ok(json.set(record, ["message", "content", 0, "text"], text)?)
}

proc first_reply(found: Fixture, text: Str) -> Result[List[Any], Error] {
  var records = found.records
  records[3] = with_text(records[3], text)?
  Ok(records)
}

proc mutated(kind: Mutant) -> Result[Fixture, Error] {
  let base = passing()
  var records = base.records
  var hooks = base.hooks
  var observed = base.observed
  match kind {
    MailOnlyOnTheOuterCall => { records[2] = json.set(records[2], ["attachment", "toolUseID"], "toolu_outer")? }
    MailNotReported => { records = first_reply(base, "LIFECYCLE-1-DONE {\"timeout_exit\": null, \"timeout_running\": true}")? }
    TimedOutCommandKilled => { records = first_reply(base, f"LIFECYCLE-1-DONE {{\"timeout_exit\": 143, \"timeout_running\": false}} {MAIL}")? }
    AskUnanswered => { observed = make_observed(ask_answered: false) }
    AskNeverDelivered => { records = without(records, record_index(records, "subtype", "", "stop_hook_summary")?) }
    EffectBeforeCancelLost => { observed = make_observed(e2: null) }
    EffectAfterCancel => { observed = make_observed(e3: "three") }
    CommandSurvivedCancel => { observed = make_observed(sleep_alive: true) }
    CancelledCommandOutsideAScript => { hooks[0] = json.set(hooks[0], ["id"], "toolu_sleep")? }
    LateResultLost => { records = without(records, record_index(records, "", "type", "queued_command")?) }
    LateResultFromAModelCall => { records[6] = json.set(records[6], ["attachment", "prompt"], LATE.replace("repl_", with: "toolu_"))? }
    DiskNoticeRepeated => { records = records.push(attachment(notice())) }
    DiskNoticeMissing => { records = without(records, 4) }
    DiskNoticeOnTheOuterCall => { records[4] = json.set(records[4], ["attachment", "toolUseID"], "toolu_outer")? }
    DeniedMcpCallDelivered => { observed = make_observed(denied_delivered: true) }
    DeniedMcpCallSucceeded => { records[9] = with_text(records[9], "LIFECYCLE-D-DONE {\"mcp_error\": null}")? }
    DeniedMcpCallSucceededCompactJson => { records[9] = with_text(records[9], "LIFECYCLE-D-DONE {\"mcp_error\":null}")? }
    DeniedMcpCallFailedForAnotherReason => { records[9] = with_text(records[9], "LIFECYCLE-D-DONE {\"mcp_error\": \"hub unreachable\"}")? }
    DeniedMcpCallRanHooks => { hooks = hooks.push(hook("PostToolUse", lifecycle.DENIED_MCP, "repl_mcp")) }
    ResumeLeftCodeMode => {
      let at = turn_index(records, "LIFECYCLE-3.")? + 1
      records[at] = json.set(records[at], ["message", "content", 0, "name"], "Read")?
    }
    CompactLeftCodeMode => {
      let at = turn_index(records, "LIFECYCLE-4.")? + 1
      records[at] = json.set(records[at], ["message", "content", 0, "name"], "Read")?
    }
    NoCompactBoundary => { records = without(records, record_index(records, "subtype", "", "compact_boundary")?) }
    ResumeLostTheFile => {
      let at = turn_index(records, "LIFECYCLE-3.")? + 2
      records[at] = with_text(records[at], "LIFECYCLE-3-DONE")?
    }
  }
  Ok(Fixture(records: records, hooks: hooks, observed: observed))
}

pure expected_for(kind: Mutant) -> Str {
  match kind {
    MailOnlyOnTheOuterCall => "the mid-script mail was not surfaced on a script call's hook"
    MailNotReported => "the model did not report the mid-script mail"
    TimedOutCommandKilled => "the script did not see the timed-out command move to the background"
    AskUnanswered => "the ask left open at Stop was not answered"
    AskNeverDelivered => "the open ask never reached the session"
    EffectBeforeCancelLost => "e2.txt, written before the cancel, is missing"
    EffectAfterCancel => "e3.txt was written after the cancel"
    CommandSurvivedCancel => f"{lifecycle.SLEEP} survived the cancel"
    CancelledCommandOutsideAScript => "the cancelled command never started inside a script"
    LateResultLost => "the backgrounded command's completion never reached the session"
    LateResultFromAModelCall => "the backgrounded command's completion never reached the session"
    DiskNoticeRepeated => "expected one disk notice, found 2"
    DiskNoticeMissing => "expected one disk notice, found 0"
    DiskNoticeOnTheOuterCall => "the disk notice did not arrive on a script call's hook"
    DeniedMcpCallDelivered => "the denied MCP call delivered mail"
    DeniedMcpCallSucceeded => "the denied MCP call did not reach the script as a missing or denied tool"
    DeniedMcpCallSucceededCompactJson => "the denied MCP call did not reach the script as a missing or denied tool"
    DeniedMcpCallFailedForAnotherReason => "the denied MCP call did not reach the script as a missing or denied tool"
    DeniedMcpCallRanHooks => "PostToolUse fired for the denied MCP call"
    ResumeLeftCodeMode => "the resumed session did not run its turn through REPL"
    CompactLeftCodeMode => "the compacted session did not run its turn through REPL"
    NoCompactBoundary => "no compact boundary was recorded"
    ResumeLostTheFile => "the resumed session could not read e1.txt"
  }
}

proc test_passing_run() -> Result[Unit, Error] {
  xsh_test.expect(verdict_of(passing())? == [], f"the passing run has problems: {verdict_of(passing())?.join(separator: "; ")}")
}

proc test_mutants_are_rejected() -> Result[Unit, Error] {
  for kind in mutants() {
    let problems = verdict_of(mutated(kind)?)?
    xsh_test.expect(expected_for(kind) in problems, f"{json.encode(kind)?}: {expected_for(kind)} is not among {problems.join(separator: "; ")}")?
  }
  Ok()
}

proc test_turn_tools_ignore_script_calls() -> Result[Unit, Error] {
  var records = passing().records
  let start = turn_index(records, "LIFECYCLE-3.")?
  records[start + 1] = call("Read", "repl_read", virtual: true)
  xsh_test.expect(lifecycle.turn_tools(records, "LIFECYCLE-3.") == [], "a script call is not a model call")
}

proc test_usage(root: Path) -> Result[Unit, Error] {
  xsh_test.same_int("extra argument", lifecycle.run_cli(["extra"], root)?, 2)
}

proc run_case(root: Path, name: Str) -> Result[Unit, Error] {
  match name {
    "passing-run" => test_passing_run()
    "mutants-are-rejected" => test_mutants_are_rejected()
    "turn-tools-ignore-script-calls" => test_turn_tools_ignore_script_calls()
    "usage" => test_usage(root)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

const CASES = ["passing-run", "mutants-are-rejected", "turn-tools-ignore-script-calls", "usage"]

let root = Path(args[0])
let selected = if args.len() > 1 { args[1..] } else { CASES }
var failures = 0
for name in selected {
  if !rig.run_named(name, run_case(root, name)) { failures += 1 }
}
exit rig.finish(failures, selected.len())
