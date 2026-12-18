use xsh_test

type Call = {tool: Str, values: Map[Str]}

let source = p".".resolve()?
let hook = fp"{source}/dotfiles/base/.config/devin/hooks/subagent-bridge-guard"
let guard_path = "/usr/bin:/bin:/usr/sbin:/sbin"

proc invoke(call: Call) -> Result[Map[Str], Error] {
  let event = json.encode({tool_name: call.tool, tool_input: call.values})?
  let ran = xsh_test.exec([hook.display()], source, overlay: {PATH: guard_path}, input: event, limit: 5s)?
  xsh_test.same_int(f"{call.tool} exit", ran.code, 0)?
  xsh_test.same(f"{call.tool} stderr", ran.err, "")?
  if ran.out == "" { return Ok({}) }
  json.decode(ran.out)?.require(Map[Str])
}

proc blocked(call: Call) -> Result[Unit, Error] {
  let fields = invoke(call)?
  xsh_test.same(f"{call.tool} decision", fields.get("decision") ?? "", "block")
}

proc allowed(call: Call) -> Result[Unit, Error] {
  let fields = invoke(call)?
  xsh_test.expect(fields.len() == 0, f"{call.tool} {json.encode(call.values)?} was not allowed: {json.encode(fields)?}")
}

proc exec_call(command: Str) -> Call {
  Call(tool: "exec", values: {command: command})
}

proc bridge_attempts() -> Result[Unit, Error] {
  for command in [
    "subagent-bridge run --tier worker",
    "~/.local/bin/subagent-bridge run",
    "sh -lc 'subagent-bridge run'",
    "'/a path/not installed/subagent-bridge' run",
    "PATH=/somewhere subagent-bridge run",
    "command -- subagent-bridge run",
    "env -i PATH=/somewhere subagent-bridge run",
    "env -i sh -lc 'subagent-bridge run'",
    "sudo -u user -- subagent-bridge run",
    "bash -c 'echo ready; subagent-bridge run'",
    "echo `subagent-bridge --help`",
    "env -S 'subagent-bridge --help'",
    "env --split-string='subagent-bridge --help'",
    "env -S'subagent-bridge --help'",
    "true && subagent-bridge run",
    "echo ready\nsubagent-bridge run",
    "subagent-\"bridge\" status",
    "sh -c subagent-bridge",
    "sh -x -c 'subagent-bridge run'",
    "sh -ec 'subagent-bridge run'",
    "xargs -I {} subagent-bridge run",
    "sudo -u root -g wheel -- subagent-bridge run",
    "doas -u root subagent-bridge",
    "nice -n 5 subagent-bridge",
    "stdbuf -o L subagent-bridge",
    "builtin subagent-bridge",
    "eval subagent-bridge",
    "if subagent-bridge; then true; fi",
    "true || subagent-bridge run",
    "(subagent-bridge)",
    "env --split-string 'subagent-bridge --help'",
    "FOO=bar; subagent-bridge run",
    "command -v subagent-bridge",
    "PATH=/a env -i sh -lc 'x=1 subagent-bridge'",
    "echo start\nenv -S 'sh -c \"subagent-bridge\"'",
    "subagent-bridge run; 'unterminated",
  ] {
    blocked(exec_call(command))?
  }
  Ok()
}

proc process_input() -> Result[Unit, Error] {
  for field in ["text_input", "bytes_input"] {
    blocked(Call(tool: "write_to_process", values: xsh_test.single(field, "subagent-bridge run\n")))?
  }
  Ok()
}

proc mcp_calls() -> Result[Unit, Error] {
  for call in [
    Call(tool: "mcp__subagent-bridge__worker_run", values: {}),
    Call(tool: "mcp__subagent_bridge__worker_model_check", values: {}),
    Call(tool: "mcp_call_tool", values: {server_name: "subagent-bridge", tool_name: "worker_run"}),
    Call(tool: "mcp_call_tool", values: {name: "mcp__subagent-bridge__worker_run"}),
    Call(tool: "subagent-bridge", values: {}),
    Call(tool: "subagent-bridge\n", values: {}),
    Call(tool: "mcp_call_tool", values: {server: "subagent-bridge"}),
    Call(tool: "mcp_call_tool", values: {tool: "mcp__subagent_bridge__worker_run"}),
    Call(tool: "mcp_call_tool", values: {tool_name: "subagent-bridge"}),
  ] {
    blocked(call)?
  }
  Ok()
}

proc native_stays_available() -> Result[Unit, Error] {
  for call in [
    Call(tool: "run_subagent", values: {prompt: "Inspect subagent-bridge without running it"}),
    exec_call("rg subagent-bridge tools"),
    exec_call("grep -c 'subagent-bridge' README.md"),
    exec_call("cd tools/subagent-bridge && git diff"),
    exec_call("echo 'subagent-bridge; subagent-bridge'"),
    exec_call("echo '`subagent-bridge --help`'"),
    exec_call("env -S 'rg subagent-bridge tools'"),
    exec_call("sh -lc 'rg subagent-bridge tools'"),
    exec_call("FOO=subagent-bridge echo ok"),
    exec_call("echo subagent-bridge # comment"),
    exec_call("echo hi # comment\nsubagent-bridge run"),
    exec_call("sh -x script.sh subagent-bridge"),
    exec_call("sh -c 'echo subagent-bridge'"),
    exec_call("env -S 'echo subagent-bridge'"),
    exec_call("printf '%s\\n' subagent-bridge"),
    exec_call("echo 'unterminated"),
    exec_call("echo 'subagent-bridge"),
    exec_call("'unterminated; subagent-bridge run"),
    Call(tool: "mcp__agent_mail__send_message", values: {body: "subagent-bridge is banned"}),
    Call(tool: "mcp_call_tool", values: {server_name: "agent_mail", tool_name: "send_message"}),
    Call(tool: "subagent-bridge\n\n", values: {}),
  ] {
    allowed(call)?
  }
  Ok()
}

proc malformed_events_are_silent() -> Result[Unit, Error] {
  for payload in [
    "",
    "{",
    "null",
    "[]",
    "\"text\"",
    "{\"tool_name\":123,\"tool_input\":{\"command\":\"subagent-bridge run\"}}",
    "{\"tool_name\":\"exec\",\"tool_input\":\"subagent-bridge run\"}",
    "{\"tool_name\":\"exec\",\"tool_input\":{\"command\":\"'unterminated\",\"text_input\":\"subagent-bridge run\"}}",
  ] {
    let ran = xsh_test.exec([hook.display()], source, overlay: {PATH: guard_path}, input: payload, limit: 5s)?
    xsh_test.same_int(f"{payload} exit", ran.code, 0)?
    xsh_test.same(f"{payload} stderr", ran.err, "")?
    xsh_test.same(f"{payload} stdout", ran.out, "")?
  }
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "bridge-attempts-are-blocked-without-resolving-an-executable" => bridge_attempts()
    "process-input-is-guarded" => process_input()
    "direct-and-generic-mcp-bridge-calls-are-blocked" => mcp_calls()
    "native-delegation-and-repository-inspection-stay-available" => native_stays_available()
    "malformed-events-are-silent" => malformed_events_are_silent()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else { [
  "bridge-attempts-are-blocked-without-resolving-an-executable", "process-input-is-guarded",
  "direct-and-generic-mcp-bridge-calls-are-blocked", "native-delegation-and-repository-inspection-stay-available",
  "malformed-events-are-silent",
] }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
