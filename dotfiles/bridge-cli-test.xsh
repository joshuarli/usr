##! The arguments of the worker commands, as the command line and the MCP tools take them, up to the command that the worker lifecycle gets.
##!
##! The copied checkout prints that command instead of running it.

use bridge_checkout
use xsh_test

type Refusal = {tool: Str, given: Any, message: Str}
type Shown = {name: Str, inputSchema: Map[Any]}
type Bound = {tool: Str, field: Str, limit: Int}

const CASES = [
  "every-command-reaches-the-lifecycle-once", "tool-calls-may-leave-out-the-directory", "a-scope-may-arrive-as-text", "malformed-arguments-are-refused",
  "extensions-need-a-count-and-a-reason", "text-limits-agree-with-the-schemas", "written-texts-have-no-limit", "descriptions-list-the-routes-in-order", "files-that-cannot-be-read-are-named",
  "policy-is-printed-while-it-matches-the-switches",
]
const SESSION = "usrw_01234567-89ab-cdef-0123-456789abcdef"
const BASE = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?
let checkout = fp"{temp}/checkout"

pure scope() -> Map[Any] {
  {base_revision: BASE, writable_paths: ["src/"], acceptance_proof: "Run a check", attempt_limit: 1, stop_on: "Scope change"}
}

pure sample() -> Map[Any] {
  {cwd: "/w", title: "t", tier: "worker", scope: scope(), brief: "Do the work", session_id: SESSION, feedback: "Fix it", note: "Look here", question_id: "q", message: "answer"}
}

proc bridge(argv: List[Str], input: Str = "") -> Result[xsh_test.Run, Error] {
  xsh_test.exec([bridge_checkout.launcher(checkout), @argv], temp, input:, drop: bridge_checkout.MARKERS)
}

proc call(tool: Str, given: Any) -> Result[xsh_test.Run, Error] {
  bridge(["--bridge-dispatch"], input: json.encode({jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: tool, arguments: given}})?)
}

proc reached(label: Str, ran: xsh_test.Run) -> Result[Map[Any], Error] {
  xsh_test.same_int(f"{label}: {ran.err}", ran.code, 0)?
  json.decode(ran.out)?.require(Map[Any])
}

proc refused(label: Str, ran: xsh_test.Run, message: Str) -> Result[Unit, Error] {
  xsh_test.same_int(label, ran.code, 1)?
  xsh_test.same(label, ran.out, "")?
  xsh_test.has(label, ran.err, message)
}

proc tools() -> Result[List[Shown], Error] {
  json.decode(bridge(["--bridge-schemas"])?.out)?.require(List[Shown])
}

proc required(tool: Shown) -> Result[List[Str], Error] {
  tool.inputSchema["required"].require(List[Str])
}

proc fields_of(tool: Shown) -> Result[Map[Any], Error] {
  tool.inputSchema["properties"].require(Map[Any])
}

proc with_member(given: Map[Any], name: Str, value: Any) -> Map[Any] {
  var changed = given
  changed[name] = value
  changed
}

proc given_for(tool: Shown) -> Result[Map[Any], Error] {
  Ok({field: sample()[field] for field in required(tool)?})
}

proc same_json(label: Str, actual: Any, expected: Any) -> Result[Unit, Error] {
  xsh_test.same(label, json.encode(actual)?, json.encode(expected)?)
}

proc every_command_reaches_the_lifecycle_once() -> Result[Unit, Error] {
  for name in ["scope", "brief", "feedback", "note", "message"] {
    let content = sample()[name]
    fp"{temp}/{name}".write(if content is Str { content } else { json.encode(content)? })?
  }
  let lines: Map[List[Str]] = {
    model_check: ["cwd", "tier"], start: ["cwd", "title", "tier", "scope", "brief"], status: ["cwd", "session_id"], resume: ["cwd", "session_id", "feedback"],
    rollback: ["cwd", "session_id", "feedback"], steer: ["cwd", "session_id", "note"], reply: ["cwd", "session_id", "question_id", "message"], handoff: ["cwd", "session_id"], cancel: ["cwd", "session_id"],
  }
  for {key: name, value: fields} in lines {
    var expected: Map[Any] = {field: sample()[field] for field in fields}
    let given = expected
    expected["name"] = name
    let words = [if fp"{temp}/{field}".exists()? { f"{temp}/{field}" } else { sample()[field].require(Str)? } for field in fields]
    same_json(name, reached(name, call(f"worker_{name}", given)?)?, expected)?
    for word in [name.replace("_", with: "-"), f"worker_{name}"] { same_json(word, reached(word, bridge([word, @words])?)?, expected)? }
  }
}

proc tool_calls_may_leave_out_the_directory() -> Result[Unit, Error] {
  for tool in tools()? {
    let given = given_for(tool)?
    xsh_test.expect(("cwd" in given) == (tool.name == "worker_start"), f"{tool.name} asks for the wrong fields")?
    let expected = if tool.name == "worker_start" { "/w" } else { temp.display() }
    same_json(tool.name, reached(tool.name, call(tool.name, given)?)?["cwd"], expected)?
  }
}

proc a_scope_may_arrive_as_text() -> Result[Unit, Error] {
  let given = {cwd: "/w", title: "t", tier: "worker", scope: json.encode(scope())?, brief: "b"}
  same_json("scope", reached("scope", call("worker_start", given)?)?["scope"], scope())?
  for text in ["[]", "null", "\"x\"", "{not json"] { refused(text, call("worker_start", {...given, scope: text})?, "scope must be an object")? }
  let extra = json.encode(with_member(scope(), "extra", 1))?
  refused("extra", call("worker_start", {...given, scope: extra})?, "Unknown scope field: extra")
}

proc malformed_arguments_are_refused() -> Result[Unit, Error] {
  let start: Map[Any] = {cwd: "/w", title: "t", tier: "scout", scope: with_member(scope(), "writable_paths", []), brief: "b"}
  let status: Map[Any] = {cwd: "/w", session_id: SESSION}
  let cases = [
    Refusal(tool: "worker_start", given: null, message: "must be an object"), Refusal(tool: "worker_start", given: [], message: "must be an object"),
    Refusal(tool: "worker_start", given: start.remove("scope"), message: "Missing tool argument: scope"),
    Refusal(tool: "worker_start", given: start.remove("cwd"), message: "Missing tool argument: cwd"),
    Refusal(tool: "worker_start", given: with_member(start, "extra", 1), message: "Unknown tool argument: extra"),
    Refusal(tool: "worker_start", given: with_member(start, "cwd", " "), message: "Invalid cwd"),
    Refusal(tool: "worker_start", given: with_member(start, "tier", "god"), message: "Unknown bridge tier"),
    Refusal(tool: "worker_start", given: with_member(start, "tier", "worker"), message: "writers need"),
    Refusal(tool: "worker_start", given: with_member(start, "scope", scope()), message: "scouts are read-only"),
    Refusal(tool: "worker_start", given: with_member(start, "scope", with_member(scope(), "network", true)), message: "Unknown scope field: network"),
    Refusal(tool: "worker_status", given: with_member(status, "session_id", 7), message: "Invalid session_id"),
    Refusal(tool: "worker_rollback", given: status, message: "Missing tool argument: feedback"),
    Refusal(tool: "worker_steer", given: with_member(status, "note", ""), message: "Invalid note"),
    Refusal(tool: "worker_cancel", given: with_member(status, "note", "n"), message: "Unknown tool argument: note"),
    Refusal(tool: "worker_none", given: status, message: "Unknown tool"),
  ]
  for refusal in cases { refused(f"{refusal.tool}: {refusal.message}", call(refusal.tool, refusal.given)?, refusal.message)? }
}

proc extensions_need_a_count_and_a_reason() -> Result[Unit, Error] {
  let feedback = fp"{temp}/feedback"
  feedback.write("Fix it")?
  let words = ["resume", "/w", SESSION, feedback.display()]
  let extended = reached("extended", bridge([@words, "--extend-attempts", "2", "--reason", "Reviewed"])?)?
  same_json("extended", extended, {name: "resume", cwd: "/w", session_id: SESSION, feedback: "Fix it", extension: {extend_attempts: 2, extension_reason: "Reviewed"}})?
  refused("count", bridge([@words, "--extend-attempts", "3", "--reason", "why"])?, "extend_attempts must be 1 or 2")?
  refused("order", bridge([@words, "--reason", "why"])?, "usage: subagent-bridge resume CWD SESSION_ID FEEDBACK_FILE [--extend-attempts N --reason TEXT]")?
  let given: Map[Any] = {session_id: SESSION, feedback: "f"}
  refused("no count", call("worker_resume", with_member(given, "extension_reason", "why"))?, "extend_attempts must be 1 or 2")?
  refused("no reason", call("worker_resume", with_member(given, "extend_attempts", 1))?, "Invalid extension_reason")
}

proc text_limits_agree_with_the_schemas() -> Result[Unit, Error] {
  let shown = tools()?
  for bound in [
    Bound(tool: "worker_start", field: "cwd", limit: 32000), Bound(tool: "worker_start", field: "title", limit: 100),
    Bound(tool: "worker_status", field: "session_id", limit: 64), Bound(tool: "worker_reply", field: "question_id", limit: 128),
    Bound(tool: "worker_reply", field: "message", limit: 65536),
  ] {
    guard let tool = [entry for entry in shown if entry.name == bound.tool] |> first() else { return Err(xsh_test.TestError.Failed(bound.tool)) }
    let label = f"{bound.tool} {bound.field}"
    let schema = fields_of(tool)?[bound.field].require(Map[Any])?
    same_json(label, [schema["minLength"], schema["maxLength"]], [1, bound.limit])?
    let given = given_for(tool)?
    let _ = reached(label, call(bound.tool, with_member(given, bound.field, "x".repeat(bound.limit)?))?)?
    for text in ["", "x".repeat(bound.limit + 1)?] { refused(label, call(bound.tool, with_member(given, bound.field, text))?, f"Invalid {bound.field}")? }
  }
}

proc written_texts_have_no_limit() -> Result[Unit, Error] {
  let shown = tools()?
  let texts: Map[Str] = {worker_start: "brief", worker_resume: "feedback", worker_steer: "note"}
  for {key: name, value: field} in texts {
    guard let tool = [entry for entry in shown if entry.name == name] |> first() else { return Err(xsh_test.TestError.Failed(name)) }
    xsh_test.expect("maxLength" not in fields_of(tool)?[field].require(Map[Any])?, f"{name} limits {field}")?
    let _ = reached(name, call(name, with_member(given_for(tool)?, field, "x".repeat(200000)?))?)?
    refused(name, call(name, with_member(given_for(tool)?, field, " "))?, f"Invalid {field}")?
  }
}

proc descriptions_list_the_routes_in_order() -> Result[Unit, Error] {
  let config = fp"{checkout}/harnesses.json"
  let kept = config.read_text()?
  defer { config.write(kept)? }
  var switches = json.decode(kept)?.require(Map[Any])?
  for name in switches.keys() { if name != "bridge-route-order" { switches[name] = true } }
  switches["vercel-token-pass"] = false
  switches["xfx-worker"] = false
  config.write(json.encode(switches)?)?
  xsh_test.has("every route", bridge(["--bridge-schemas"])?.out, "(scout: pi then fx then codex then pi then pi; mechanic: pi then fx then codex then pi then pi; worker: pi then fx then codex then pi then pi; expert: pi then pi then pi)")?
  switches["xfx-worker"] = true
  config.write(json.encode(switches)?)?
  xsh_test.has("opt-in XFX", bridge(["--bridge-schemas"])?.out, "(scout: pi then xfx then xfx then fx then codex then pi then xfx then pi; mechanic: pi then xfx then xfx then fx then codex then pi then xfx then pi; worker: pi then xfx then xfx then fx then codex then pi then xfx then pi; expert: pi then xfx then pi then xfx then pi)")?
  switches["xfx-worker"] = false
  switches["opencode-go"] = false
  config.write(json.encode(switches)?)?
  for argv in [["--bridge-schemas"], ["start", "--help"]] {
    xsh_test.has("without OpenCode Go", bridge(argv)?.out, "(scout: pi then codex then pi; mechanic: pi then codex then pi; worker: pi then codex then pi; expert: pi then pi)")?
  }
}

proc files_that_cannot_be_read_are_named() -> Result[Unit, Error] {
  refused("words", bridge(["model-check", "/w"])?, "subagent-bridge: Error: usage: subagent-bridge model-check CWD TIER\n")?
  refused("empty word", bridge(["model-check", "", "scout"])?, "usage: subagent-bridge model-check CWD TIER")?
  refused("missing", bridge(["start", "/w", "t", "worker", "missing.json", "brief"])?, "start: SCOPE_JSON_FILE must be a path to a readable file; got missing.json\n")?
  let pasted = "please do the whole thing.\nsecond line of feedback\n".repeat(30)?
  let ran = bridge(["resume", "/w", SESSION, pasted])?
  refused("pasted text", ran, "resume: FEEDBACK_FILE must be a path to a readable file; got \"please do the whole thing.")?
  xsh_test.expect(ran.err.count_chars() < 250, "the pasted text is repeated in full")
}

proc policy_is_printed_while_it_matches_the_switches() -> Result[Unit, Error] {
  let config = fp"{checkout}/harnesses.json"
  let kept = config.read_text()?
  defer { config.write(kept)? }
  config.write((source / "harnesses.json").read_text()?)?
  let committed = json.decode((source / "tools/policy/policy.generated.json").read_text()?)?
  same_json("policy", reached("policy", bridge(["policy"])?)?, committed)?
  let fx = json.get(json.decode(kept)?, ["fx"])?.require(Bool)?
  config.write(json.encode(json.set(json.read(config)?, ["fx"], !fx)?)?)?
  refused("stale", bridge(["policy"])?, "policy.generated.json does not match harnesses.json; run make generate")?
  let committed_config = json.decode((source / "harnesses.json").read_text()?)?
  let order = json.get(committed_config, ["bridge-route-order"])?.require(List[Str])?
  config.write(json.encode(json.set(committed_config, ["bridge-route-order"], [order[1], order[0]] + order[2..])?)?)?
  refused("a swapped order", bridge(["policy"])?, "policy.generated.json does not match harnesses.json; run make generate")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "every-command-reaches-the-lifecycle-once" => every_command_reaches_the_lifecycle_once()
    "tool-calls-may-leave-out-the-directory" => tool_calls_may_leave_out_the_directory()
    "a-scope-may-arrive-as-text" => a_scope_may_arrive_as_text()
    "malformed-arguments-are-refused" => malformed_arguments_are_refused()
    "extensions-need-a-count-and-a-reason" => extensions_need_a_count_and_a_reason()
    "text-limits-agree-with-the-schemas" => text_limits_agree_with_the_schemas()
    "written-texts-have-no-limit" => written_texts_have_no_limit()
    "descriptions-list-the-routes-in-order" => descriptions_list_the_routes_in_order()
    "files-that-cannot-be-read-are-named" => files_that_cannot_be_read_are_named()
    "policy-is-printed-while-it-matches-the-switches" => policy_is_printed_while_it_matches_the_switches()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

bridge_checkout.install(source, checkout)?
fp"{checkout}/tools/subagent-bridge/src/worker_command.xsh".write("##! Shows the command.\n\n## Returns it.\nexport proc perform(command: Map[Any]) -> Result[Map[Any], Error] { Ok(command) }\n")?
let cases = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
