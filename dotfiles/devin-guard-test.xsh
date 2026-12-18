use xsh_test

type Call = {tool: Str, values: Map[Str]}

let source = p".".resolve()?
let hook = fp"{source}/dotfiles/base/.config/devin/hooks/pi-bridge-guard"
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
    "pi-subagent-bridge run --tier worker",
    "subagent-bridge run --tier worker",
    "~/.local/bin/subagent-bridge run",
    "sh -lc 'subagent-bridge run'",
    "~/.local/bin/pi-subagent-bridge run",
    "'/a path/not installed/pi-subagent-bridge' run",
    "PATH=/somewhere pi-subagent-bridge run",
    "command -- pi-subagent-bridge run",
    "env -i PATH=/somewhere pi-subagent-bridge run",
    "env -i sh -lc 'pi-subagent-bridge run'",
    "sudo -u user -- pi-subagent-bridge run",
    "sh -lc 'pi-subagent-bridge run'",
    "bash -c 'echo ready; pi-subagent-bridge run'",
    "echo `pi-subagent-bridge --help`",
    "env -S 'pi-subagent-bridge --help'",
    "env --split-string='pi-subagent-bridge --help'",
    "env -S'pi-subagent-bridge --help'",
    "true && pi-subagent-bridge run",
    "echo ready\npi-subagent-bridge run",
    "pi-subagent-\"bridge\" status",
    "sh -c pi-subagent-bridge",
    "sh -x -c 'pi-subagent-bridge run'",
    "sh -ec 'pi-subagent-bridge run'",
    "xargs -I {} pi-subagent-bridge run",
    "sudo -u root -g wheel -- pi-subagent-bridge run",
    "doas -u root pi-subagent-bridge",
    "nice -n 5 pi-subagent-bridge",
    "stdbuf -o L pi-subagent-bridge",
    "builtin pi-subagent-bridge",
    "eval pi-subagent-bridge",
    "if pi-subagent-bridge; then true; fi",
    "true || pi-subagent-bridge run",
    "(pi-subagent-bridge)",
    "env --split-string 'pi-subagent-bridge --help'",
    "FOO=bar; pi-subagent-bridge run",
    "command -v pi-subagent-bridge",
    "PATH=/a env -i sh -lc 'x=1 pi-subagent-bridge'",
    "echo start\nenv -S 'sh -c \"pi-subagent-bridge\"'",
    "pi-subagent-bridge run; 'unterminated",
  ] {
    blocked(exec_call(command))?
  }
  Ok()
}

proc process_input() -> Result[Unit, Error] {
  for field in ["text_input", "bytes_input"] {
    blocked(Call(tool: "write_to_process", values: xsh_test.single(field, "pi-subagent-bridge run\n")))?
  }
  Ok()
}

proc mcp_calls() -> Result[Unit, Error] {
  for call in [
    Call(tool: "mcp__pi-subagent-bridge__worker_run", values: {}),
    Call(tool: "mcp__pi_subagent_bridge__worker_model_check", values: {}),
    Call(tool: "mcp_call_tool", values: {server_name: "pi-subagent-bridge", tool_name: "worker_run"}),
    Call(tool: "mcp_call_tool", values: {name: "mcp__pi-subagent-bridge__worker_run"}),
    Call(tool: "pi-subagent-bridge", values: {}),
    Call(tool: "pi-subagent-bridge\n", values: {}),
    Call(tool: "mcp_call_tool", values: {server: "pi-subagent-bridge"}),
    Call(tool: "mcp_call_tool", values: {tool: "mcp__pi_subagent_bridge__worker_run"}),
    Call(tool: "mcp_call_tool", values: {tool_name: "pi-subagent-bridge"}),
  ] {
    blocked(call)?
  }
  Ok()
}

proc native_stays_available() -> Result[Unit, Error] {
  for call in [
    Call(tool: "run_subagent", values: {prompt: "Inspect pi-subagent-bridge without running it"}),
    exec_call("rg pi-subagent-bridge tools"),
    exec_call("grep -c 'pi-subagent-bridge' README.md"),
    exec_call("cd tools/pi-subagent-bridge && git diff"),
    exec_call("echo 'pi-subagent-bridge; pi-subagent-bridge'"),
    exec_call("echo '`pi-subagent-bridge --help`'"),
    exec_call("env -S 'rg pi-subagent-bridge tools'"),
    exec_call("sh -lc 'rg pi-subagent-bridge tools'"),
    exec_call("FOO=pi-subagent-bridge echo ok"),
    exec_call("echo pi-subagent-bridge # comment"),
    exec_call("echo hi # comment\npi-subagent-bridge run"),
    exec_call("sh -x script.sh pi-subagent-bridge"),
    exec_call("sh -c 'echo pi-subagent-bridge'"),
    exec_call("env -S 'echo pi-subagent-bridge'"),
    exec_call("printf '%s\\n' pi-subagent-bridge"),
    exec_call("echo 'unterminated"),
    exec_call("echo 'pi-subagent-bridge"),
    exec_call("'unterminated; pi-subagent-bridge run"),
    Call(tool: "mcp__agent_mail__send_message", values: {body: "pi-subagent-bridge is banned"}),
    Call(tool: "mcp_call_tool", values: {server_name: "agent_mail", tool_name: "send_message"}),
    Call(tool: "pi-subagent-bridge\n\n", values: {}),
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
    "{\"tool_name\":123,\"tool_input\":{\"command\":\"pi-subagent-bridge run\"}}",
    "{\"tool_name\":\"exec\",\"tool_input\":\"pi-subagent-bridge run\"}",
    "{\"tool_name\":\"exec\",\"tool_input\":{\"command\":\"'unterminated\",\"text_input\":\"pi-subagent-bridge run\"}}",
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
