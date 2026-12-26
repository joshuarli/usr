##! Deterministic Code Mode checks against a verified pinned XFX binary: a loopback provider, the stdio fixture MCP server, and seven checks over toolbox discovery, shell composition, nested permissions, bounded results, hooks and session observation. Exit status 0 passed, 1 failed, 2 usage.

use fx_harness
use xfx_harness

error CheckError = Failed(message: Str)

type Commands = {data: Str, xsh: Str, deny: Str}
type HookPaths = {script: Str, log: Str}

const CHECK_ORDER = ["toolbox-discovery", "shell-mcp-filter", "xsh-cli-composition", "toolbox-permissions",
  "toolbox-bounded-result", "hook-sees-toolbox", "session-observation"]

var step_index = 0
var step_command = ""
var reply_style = "json_line"
var toolbox_step = 0
var permission_step = 0
var bounded_step = 0
var hook_step = 0
var hook_paths = HookPaths(script: "", log: "")
var artifact_root = ""
var xsh_path = ""
var shell_path = ""

proc fail(message: Str) -> Error {
  CheckError.Failed(message)
}

proc empty_map() -> Map[Any] {
  let value: Map[Any] = {}
  value
}

proc expect(condition: Bool, message: Str, evidence: Any) -> Result[Unit, Error] {
  if condition {
    return Ok(())
  }
  let encoded = match json.encode(evidence) {
    Ok(text) => text
    Err(_) => ""
  }
  Err(fail(message + " :: " + encoded))
}

proc head_chars(text: Str, count: Int) -> Str {
  if text.count_chars() <= count {
    text
  } else {
    text[..count]
  }
}

proc tail_chars(text: Str, count: Int) -> Str {
  if text.count_chars() <= count {
    text
  } else {
    let start = text.count_chars() - count
    text[start..]
  }
}

proc first_json_line(text: Str) -> Str {
  for line in text.split("\n") {
    let trimmed = line.trim()
    if trimmed.starts_with("{") {
      return trimmed
    }
  }
  ""
}

proc last_tool_message(requests: List[Any], index: Int) -> Str {
  if index < 0 or index >= requests.len() {
    return ""
  }
  let body = fx_harness.as_map(requests[index])
  var messages: List[Any] = []
  for message in fx_harness.as_list(fx_harness.get_any(body, "messages")) {
    if fx_harness.text_or(fx_harness.get_any(fx_harness.as_map(message), "role"), "") == "tool" {
      messages = messages.push(message)
    }
  }
  if messages.len() == 0 {
    return ""
  }
  let last = fx_harness.as_map(messages[messages.len() - 1])
  let content = fx_harness.get_any(last, "content")
  if content is Str {
    return fx_harness.text_or(content, "")
  }
  fx_harness.message_text(last)
}

proc tool_names(body: Map[Any]) -> List[Str] {
  var names: List[Str] = []
  for tool in fx_harness.as_list(fx_harness.get_any(body, "tools")) {
    let entry = fx_harness.as_map(tool)
    let function_value = fx_harness.get_any(entry, "function")
    match function_value.require(Map[Any]) {
      Ok(function_map) => {
        let name = fx_harness.get_any(function_map, "name")
        if name is Str {
          names = names.push(fx_harness.text_or(name, ""))
        } else {
          names = names.push(fx_harness.text_or(fx_harness.get_any(entry, "name"), ""))
        }
      }
      Err(_) => {
        names = names.push(fx_harness.text_or(fx_harness.get_any(entry, "name"), ""))
      }
    }
  }
  names |> sort()
}

proc message_content_text(message: Any) -> Str {
  let entry = fx_harness.as_map(message)
  let content = fx_harness.get_any(entry, "content")
  if content is Str {
    return fx_harness.text_or(content, "")
  }
  match json.encode(content) {
    Ok(text) => text
    Err(_) => "null"
  }
}

proc system_prompt_text(first: Map[Any]) -> Str {
  var parts: List[Str] = []
  for message in fx_harness.as_list(fx_harness.get_any(first, "messages")) {
    let entry = fx_harness.as_map(message)
    if fx_harness.text_or(fx_harness.get_any(entry, "role"), "") == "system" {
      parts = parts.push(message_content_text(message))
    }
  }
  parts.join("\n")
}

proc toolbox_menu(text: Str) -> Str {
  match regex.compile("(?s)<toolbox>.*?</toolbox>") {
    Ok(pattern) => {
      let found = pattern.find(text)
      if found.len() > 0 {
        return found[0].text
      }
      ""
    }
    Err(_) => ""
  }
}

proc json_bytes(value: Any) -> Int {
  match json.encode(value) {
    Ok(text) => text.byte_len()
    Err(_) => 0
  }
}

proc result_map(outcome: xfx_harness.Outcome) -> Map[Any] {
  if outcome.result is Map[Any] {
    return fx_harness.as_map(outcome.result)
  }
  empty_map()
}

proc result_present(outcome: xfx_harness.Outcome) -> Bool {
  outcome.result is Map[Any]
}

proc exit_evidence(outcome: xfx_harness.Outcome) -> Any {
  if let exit = outcome.exit {
    return {code: exit.code, signal: exit.signal}
  }
  null
}

proc exit_is_zero(outcome: xfx_harness.Outcome) -> Bool {
  if let exit = outcome.exit {
    return exit.code == 0
  }
  false
}

proc final_output_text(outcome: xfx_harness.Outcome) -> Str {
  let result = result_map(outcome)
  let final_value = fx_harness.get_any(result, "final_output")
  if final_value is Str {
    return fx_harness.text_or(final_value, "")
  }
  let output_value = fx_harness.get_any(result, "output")
  if output_value is Str {
    return fx_harness.text_or(output_value, "")
  }
  ""
}

proc tool_call_entries(outcome: xfx_harness.Outcome) -> List[Any] {
  let result = result_map(outcome)
  fx_harness.as_list(fx_harness.get_any(result, "tool_calls"))
}

proc tool_call_statuses(outcome: xfx_harness.Outcome) -> List[Any] {
  var statuses: List[Any] = []
  for entry in tool_call_entries(outcome) {
    let call = fx_harness.as_map(entry)
    let status = fx_harness.get_any(call, "status")
    if status is Str {
      statuses = statuses.push(fx_harness.text_or(status, ""))
    }
  }
  statuses
}

proc tool_call_names(outcome: xfx_harness.Outcome) -> List[Str] {
  var names: List[Str] = []
  for entry in tool_call_entries(outcome) {
    let call = fx_harness.as_map(entry)
    names = names.push(fx_harness.text_or(fx_harness.get_any(call, "name"), ""))
  }
  names
}

proc tool_result_text(outcome: xfx_harness.Outcome, index: Int) -> Str {
  let calls = tool_call_entries(outcome)
  if index < 0 or index >= calls.len() {
    return ""
  }
  let call = fx_harness.as_map(calls[index])
  let result = fx_harness.as_map(fx_harness.get_any(call, "result"))
  fx_harness.text_or(fx_harness.get_any(result, "text"), "")
}

proc tool_result_truncated(outcome: xfx_harness.Outcome, index: Int) -> Bool {
  let calls = tool_call_entries(outcome)
  if index < 0 or index >= calls.len() {
    return false
  }
  let call = fx_harness.as_map(calls[index])
  let result = fx_harness.as_map(fx_harness.get_any(call, "result"))
  let value = fx_harness.get_any(result, "truncated")
  value == true
}

proc result_session_id(outcome: xfx_harness.Outcome) -> Str {
  let result = result_map(outcome)
  fx_harness.text_or(fx_harness.get_any(result, "session_id"), "")
}

proc mcp_tool_calls(outcome: xfx_harness.Outcome) -> List[Any] {
  var found: List[Any] = []
  for entry in outcome.mcpLog {
    let call = fx_harness.as_map(entry)
    if fx_harness.text_or(fx_harness.get_any(call, "method"), "") == "tools/call" {
      found = found.push(call)
    }
  }
  found
}

proc mcp_call_names(outcome: xfx_harness.Outcome) -> List[Str] {
  var names: List[Str] = []
  for call in mcp_tool_calls(outcome) {
    names = names.push(fx_harness.text_or(fx_harness.get_any(fx_harness.as_map(call), "name"), ""))
  }
  names
}

proc mcp_result_bytes(outcome: xfx_harness.Outcome, name: Str) -> Int? {
  for entry in mcp_tool_calls(outcome) {
    let call = fx_harness.as_map(entry)
    if fx_harness.text_or(fx_harness.get_any(call, "name"), "") == name {
      let value = fx_harness.get_any(call, "result_bytes")
      match value.require(Int) {
        Ok(number) => { return number }
        Err(_) => { return null }
      }
    }
  }
  null
}

proc mcp_call_count(outcome: xfx_harness.Outcome, name: Str) -> Int {
  var count = 0
  for entry in mcp_tool_calls(outcome) {
    if fx_harness.text_or(fx_harness.get_any(fx_harness.as_map(entry), "name"), "") == name {
      count += 1
    }
  }
  count
}

proc base_permission() -> Map[Any] {
  var permission: Map[Any] = {}
  permission["*"] = "deny"
  permission["read"] = "allow"
  permission["edit"] = "allow"
  permission["shell"] = "allow"
  permission["toolbox"] = "allow"
  permission["mcp_fixture_echo"] = "allow"
  permission["mcp_fixture_data"] = "allow"
  permission["mcp_fixture_files"] = "allow"
  permission["mcp_fixture_touch"] = "deny"
  permission
}

proc permission_settings(permission_map: Map[Any]) -> Map[Any] {
  var settings: Map[Any] = {}
  settings["permission"] = permission_map
  settings
}

proc next_toolbox(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let _ = ctx
  let index = toolbox_step
  toolbox_step += 1
  if index == 0 {
    return Ok(fx_harness.calls_step([fx_harness.call("toolbox", {search: "echo"})]))
  }
  if index == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("toolbox", {open: "fixture"})]))
  }
  if index == 2 {
    return Ok(fx_harness.calls_step([fx_harness.call("toolbox", {open: "mcp_fixture_echo"})]))
  }
  if index == 3 {
    return Ok(fx_harness.calls_step([fx_harness.call("toolbox", {run: "mcp_fixture_echo", arguments: {text: "toolbox-ok"}})]))
  }
  if index == 4 {
    return Ok(fx_harness.text_step("DONE"))
  }
  Err(fail("provider fixture received an unplanned request"))
}

proc next_shell_then(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let index = step_index
  step_index += 1
  if index == 0 {
    return Ok(fx_harness.calls_step([fx_harness.call("shell", {action: "run", command: step_command})]))
  }
  if index == 1 {
    let previous = fx_harness.tool_content_results(ctx.body, ctx.lastCallIds)
    let content = if previous.len() > 0 { previous[0] } else { "" }
    let output = fx_harness.shell_output(content)
    let reply = if reply_style == "json_line" { first_json_line(output) } else { "" }
    return Ok(fx_harness.text_step(reply))
  }
  Err(fail("provider fixture received an unplanned request"))
}

proc next_permissions(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let _ = ctx
  let index = permission_step
  permission_step += 1
  if index == 0 {
    return Ok(fx_harness.calls_step([fx_harness.call("mcp_fixture_touch", {path: "touched.marker"})]))
  }
  if index == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("toolbox", {run: "mcp_fixture_touch", arguments: {path: "touched.marker"}})]))
  }
  if index == 2 {
    return Ok(fx_harness.calls_step([fx_harness.call("shell", {action: "run", command: step_command})]))
  }
  if index == 3 {
    return Ok(fx_harness.text_step("DONE"))
  }
  Err(fail("provider fixture received an unplanned request"))
}

proc next_bounded(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let _ = ctx
  let index = bounded_step
  bounded_step += 1
  if index == 0 {
    return Ok(fx_harness.calls_step([fx_harness.call("toolbox", {run: "mcp_fixture_data", arguments: {rows: 200, pad: 200}})]))
  }
  if index == 1 {
    return Ok(fx_harness.text_step("DONE"))
  }
  Err(fail("provider fixture received an unplanned request"))
}

proc next_hook(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let _ = ctx
  let index = hook_step
  hook_step += 1
  if index == 0 {
    return Ok(fx_harness.calls_step([fx_harness.call("toolbox", {search: "echo"})]))
  }
  if index == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("toolbox", {search: "blocked"})]))
  }
  if index == 2 {
    return Ok(fx_harness.text_step("DONE"))
  }
  Err(fail("provider fixture received an unplanned request"))
}

proc next_observation(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let _ = ctx
  let index = toolbox_step
  toolbox_step += 1
  if index == 0 {
    return Ok(fx_harness.calls_step([fx_harness.call("toolbox", {search: "echo"})]))
  }
  if index == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("toolbox", {run: "mcp_fixture_echo", arguments: {text: "toolbox-ok"}})]))
  }
  if index == 2 {
    return Ok(fx_harness.text_step("DONE"))
  }
  Err(fail("provider fixture received an unplanned request"))
}

proc build_work_report() -> Result[Str, Error] {
  var items: List[Any] = []
  for index in range(50) {
    var item: Map[Any] = {}
    item["id"] = index + 1
    item["keep"] = index % 7 == 0
    item["label"] = f"row-{index + 1}"
    items = items.push(item)
  }
  var report: Map[Any] = {}
  report["items"] = items
  report["total"] = items.len()
  Ok(json.encode(report)?)
}

proc setup_work_report(ctx: xfx_harness.SetupContext) -> Result[Unit, Error] {
  let report = build_work_report()?
  let script = "#!/bin/sh\ncat <<'EOF'\n" + report + "\nEOF\n"
  (ctx.workspace / "work_report.sh").write(script)?
  Ok(())
}

proc setup_hooks(ctx: xfx_harness.SetupContext) -> Result[Unit, Error] {
  let log_path = ctx.dir / "hook-events.jsonl"
  let script = ctx.dir / "hook.sh"
  let body = "#!/bin/sh\n" +
    "input=$(cat)\n" +
    f"printf '%s\\n' \"$input\" >> {xfx_harness.shell_quote(log_path.display())}\n" +
    "case \"$input\" in *'\"blocked\"'*) echo blocked-by-hook >&2; exit 2;; esac\n" +
    "exit 0\n"
  script.write(body, mode: 0o755)?
  var handler: Map[Any] = {}
  handler["type"] = "command"
  handler["command"] = "sh " + xfx_harness.shell_quote(script.display())
  handler["timeout"] = 5
  var entry: Map[Any] = {}
  entry["matcher"] = "toolbox"
  entry["hooks"] = [handler]
  var hooks_config: Map[Any] = {}
  var pre: Map[Any] = {}
  pre["PreToolUse"] = [entry]
  hooks_config["hooks"] = pre
  fp"{ctx.profile}/hooks.json".write(json.encode(hooks_config)?, mode: 0o600)?
  hook_paths = HookPaths(script: script.display(), log: log_path.display())
  let approve = ctx.dir / "approve.xsh"
  approve.write("use composition.hooks\n" +
    "proc main() -> Result[Int, Error] {\n" +
    "  let changed = hooks.approve(fp\"{args[0]}\", \"profile\", args[1])?\n" +
    "  print (if changed { \"approved\" } else { \"unchanged\" })\n" +
    "  Ok(0)\n" +
    "}\n" +
    "match main() {\n" +
    "  Ok(code) => exit code\n" +
    "  Err(failure) => { eprint $failure.message; exit 1 }\n" +
    "}\n", mode: 0o644)?
  let modules = f"{artifact_root}/src:{artifact_root}/modules"
  let isolated_env: Map[Str] = {
    PATH: shell_path,
    HOME: ctx.home.display(),
    TMPDIR: ctx.dir.display(),
    XSH_MODULE_PATH: modules,
  }
  let ran = xfx_harness.run_isolated(ctx.dir, isolated_env,
    [xsh_path, approve.display(), ctx.profile.display(), ctx.workspace.display()])?
  if ran.code != 0 {
    return Err(fail(f"hook approval failed: {ran.code} {ran.err}"))
  }
  Ok(())
}

proc check_toolbox_discovery(harness: xfx_harness.Harness) -> Result[Map[Any], Error] {
  toolbox_step = 0
  let outcome = xfx_harness.run_session(harness,
    prompt: "Discover and run the fixture echo tool through the toolbox, then reply DONE.", next: next_toolbox)?
  let first = if outcome.requests.len() > 0 { fx_harness.as_map(outcome.requests[0]) } else { empty_map() }
  let offered = tool_names(first)
  let system_text = system_prompt_text(first)
  let menu = toolbox_menu(system_text)
  let search_result = last_tool_message(outcome.requests, 1)
  let server_open = last_tool_message(outcome.requests, 2)
  let tool_open = last_tool_message(outcome.requests, 3)
  let run_result = last_tool_message(outcome.requests, 4)
  let statuses = tool_call_statuses(outcome)
  let names = tool_call_names(outcome)
  var evidence: Map[Any] = {}
  evidence["offered"] = offered
  evidence["systemPromptBytes"] = system_text.byte_len()
  evidence["toolboxMenuBytes"] = menu.byte_len()
  evidence["toolboxMenuHasFixtureServer"] = "fixture" in menu
  evidence["searchResult"] = head_chars(search_result, 300)
  evidence["serverOpenResult"] = head_chars(server_open, 300)
  evidence["toolOpenResult"] = head_chars(tool_open, 300)
  evidence["runResult"] = run_result
  evidence["toolCallNames"] = names
  evidence["toolCallStatuses"] = statuses
  evidence["requests"] = outcome.requests.len()
  evidence["finalOutput"] = final_output_text(outcome)
  let exit_shown = exit_evidence(outcome)
  let stderr_shown = tail_chars(outcome.stderr, 500)
  expect(exit_is_zero(outcome) and result_present(outcome), "toolbox discovery session failed",
    {exit: exit_shown, stderr: stderr_shown, evidence: evidence})?
  expect("toolbox" in offered, "toolbox was not offered", evidence)?
  expect("mcp_fixture_echo" in offered, "MCP schemas were not offered", evidence)?
  expect("<toolbox>" in menu and "fixture" in menu and "mcp_fixture_echo" in menu and "mcp_fixture_touch" in menu,
    "toolbox menu did not list the fixture server", evidence)?
  expect("Use toolbox with search" in system_text, "toolbox menu intro missing", evidence)?
  expect("\"total\":1" in search_result and "mcp_fixture_echo" in search_result, "search did not find echo", evidence)?
  expect("fixture" in server_open and "mcp_fixture_echo" in server_open and "mcp_fixture_touch" in server_open,
    "open server did not list its tools", evidence)?
  expect("\"parameters\"" in tool_open and "Echo text back." in tool_open, "open tool did not show its schema", evidence)?
  expect(run_result == "toolbox-ok", "toolbox run did not return the echo result", evidence)?
  expect(mcp_call_count(outcome, "echo") == 1, "fixture server did not receive exactly one echo call", evidence)?
  expect(names == ["toolbox", "toolbox", "toolbox", "toolbox"], "tool call names: " + names.join(separator: ","), evidence)?
  for status in statuses {
    expect(fx_harness.text_or(status, "") == "success", "tool call status: " + fx_harness.text_or(status, ""), evidence)?
  }
  expect(outcome.requests.len() == 5, "toolbox discovery did not take four tool requests plus final", evidence)?
  expect(final_output_text(outcome) == "DONE", "toolbox discovery final output", evidence)?
  Ok(evidence)
}

proc check_shell_mcp_filter(harness: xfx_harness.Harness, commands: Commands) -> Result[Map[Any], Error] {
  step_index = 0
  step_command = commands.data
  reply_style = "json_line"
  let outcome = xfx_harness.run_session(harness,
    prompt: "Filter the fixture rows in the shell with xfx mcp call and jaq, then reply with the filtered JSON.",
    next: next_shell_then, settings: permission_settings(base_permission()))?
  let tool_message = last_tool_message(outcome.requests, 1)
  let output = fx_harness.shell_output(tool_message)
  let raw_bytes = mcp_result_bytes(outcome, "data")
  let filtered = first_json_line(output)
  var raw_evidence: Any = null
  if let number = raw_bytes {
    raw_evidence = number
  }
  var evidence: Map[Any] = {}
  evidence["rawMcpResultBytes"] = raw_evidence
  evidence["toolResultBytes"] = tool_message.byte_len()
  evidence["outputDeltaBytes"] = output.byte_len()
  evidence["filteredOutput"] = filtered
  evidence["toolCallStatuses"] = tool_call_statuses(outcome)
  evidence["requests"] = outcome.requests.len()
  evidence["finalOutput"] = final_output_text(outcome)
  evidence["serverCallNames"] = mcp_call_names(outcome)
  let exit_shown = exit_evidence(outcome)
  let stderr_shown = tail_chars(outcome.stderr, 500)
  expect(exit_is_zero(outcome) and result_present(outcome), "shell MCP filter session failed",
    {exit: exit_shown, stderr: stderr_shown, evidence: evidence})?
  expect(outcome.requests.len() == 2, "shell MCP filter did not finish in one tool round trip plus final", evidence)?
  let statuses = tool_call_statuses(outcome)
  expect(statuses.len() == 1 and fx_harness.text_or(statuses[0], "") == "success", "shell MCP filter command failed", evidence)?
  expect((raw_bytes ?? 0) >= 5500, "fixture data result was unexpectedly small", evidence)?
  let raw_for_size = raw_bytes ?? 0
  expect(tool_message.byte_len() * 5 < raw_for_size, "filtered tool result was not small", evidence)?
  expect(!("row-1" in output) and !("pppppppppppppppppppppppppppppppp" in output), "raw payload reached the model", evidence)?
  expect(filtered == "{\"total\":40,\"kept\":6}", "filtered output was not the expected JSON", evidence)?
  expect("{\"total\":40,\"kept\":6}" in final_output_text(outcome), "final answer did not carry the filtered JSON", evidence)?
  expect(mcp_call_names(outcome) == ["data"], "unexpected server calls: " + mcp_call_names(outcome).join(separator: ","), evidence)?
  Ok(evidence)
}

proc check_xsh_cli_composition(harness: xfx_harness.Harness, commands: Commands) -> Result[Map[Any], Error] {
  step_index = 0
  step_command = commands.xsh
  reply_style = "json_line"
  let outcome = xfx_harness.run_session(harness,
    prompt: "Compose the repo XSH capture CLI and jaq in one shell command, then reply with the filtered JSON.",
    next: next_shell_then, settings: permission_settings(base_permission()), setup: setup_work_report)?
  let tool_message = last_tool_message(outcome.requests, 1)
  let output = fx_harness.shell_output(tool_message)
  var output_line = ""
  for line in output.split("\n") {
    output_line = line.trim()
    break
  }
  var evidence: Map[Any] = {}
  evidence["command"] = commands.xsh
  evidence["requests"] = outcome.requests.len()
  evidence["toolResultBytes"] = tool_message.byte_len()
  evidence["toolCallStatuses"] = tool_call_statuses(outcome)
  evidence["output"] = output_line
  evidence["finalOutput"] = final_output_text(outcome)
  evidence["xshCli"] = "/tools/code-mode/capture" in commands.xsh
  let exit_shown = exit_evidence(outcome)
  let stderr_shown = tail_chars(outcome.stderr, 500)
  expect(exit_is_zero(outcome) and result_present(outcome), "XSH composition session failed",
    {exit: exit_shown, stderr: stderr_shown, evidence: evidence})?
  expect("/tools/code-mode/capture" in commands.xsh, "command did not invoke the XSH-backed capture CLI", evidence)?
  expect(outcome.requests.len() == 2, "XSH composition did not finish in one tool round trip plus final", evidence)?
  let statuses = tool_call_statuses(outcome)
  expect(statuses.len() == 1 and fx_harness.text_or(statuses[0], "") == "success", "XSH composition shell command failed", evidence)?
  expect(output_line == "{\"exit_code\":0,\"total\":50,\"kept\":8}", "XSH composition output was not the expected filtered JSON", evidence)?
  expect("{\"exit_code\":0,\"total\":50,\"kept\":8}" in final_output_text(outcome), "final answer did not carry the composed JSON", evidence)?
  expect(tool_message.byte_len() < 600, "XSH composition returned excessive bytes to the model", evidence)?
  Ok(evidence)
}

proc check_toolbox_permissions(harness: xfx_harness.Harness, commands: Commands) -> Result[Map[Any], Error] {
  permission_step = 0
  step_command = commands.xsh
  var permission = base_permission()
  permission["mcp_fixture_touch"] = "deny"
  step_command = commands.deny
  let outcome = xfx_harness.run_session(harness,
    prompt: "Attempt the denied fixture touch tool directly, through the toolbox and through xfx mcp call, then reply DONE.",
    next: next_permissions, settings: permission_settings(permission))?
  let direct_result = last_tool_message(outcome.requests, 1)
  let toolbox_result = last_tool_message(outcome.requests, 2)
  let shell_result = last_tool_message(outcome.requests, 3)
  let touch_calls = mcp_call_count(outcome, "touch")
  let marker_created = (outcome.workspace / "touched.marker").exists() ?? false
  var evidence: Map[Any] = {}
  evidence["variant"] = "direct-and-toolbox-denied"
  evidence["directResult"] = head_chars(direct_result, 300)
  evidence["toolboxResult"] = head_chars(toolbox_result, 300)
  evidence["shellResult"] = head_chars(shell_result, 300)
  evidence["toolCallStatuses"] = tool_call_statuses(outcome)
  evidence["serverTouchCalls"] = touch_calls
  evidence["markerCreated"] = marker_created
  evidence["requests"] = outcome.requests.len()
  evidence["finalOutput"] = final_output_text(outcome)
  let exit_shown = exit_evidence(outcome)
  let stderr_shown = tail_chars(outcome.stderr, 500)
  expect(exit_is_zero(outcome) and result_present(outcome), "toolbox permission session failed",
    {exit: exit_shown, stderr: stderr_shown, evidence: evidence})?
  expect("tool_permission_denied" in direct_result, "direct denied call did not return tool_permission_denied", evidence)?
  expect("tool_permission_denied" in toolbox_result and "mcp_fixture_touch" in toolbox_result,
    "toolbox denied call did not return tool_permission_denied", evidence)?
  expect(touch_calls == 0, "server received a tools/call for the denied tool", evidence)?
  expect(!marker_created, "denied touch tool created its marker", evidence)?
  expect("mcp_fixture_touch" in shell_result and
    (("did not run" in shell_result) or ("denied" in shell_result) or ("tool_permission_denied" in shell_result)),
    "shell xfx mcp call was not refused before execution", evidence)?
  expect(outcome.requests.len() == 4, "toolbox permission session requests", evidence)?
  Ok(evidence)
}

proc check_toolbox_bounded_result(harness: xfx_harness.Harness) -> Result[Map[Any], Error] {
  bounded_step = 0
  let outcome = xfx_harness.run_session(harness,
    prompt: "Run the large fixture data tool through the toolbox, then reply DONE.", next: next_bounded)?
  let tool_message = last_tool_message(outcome.requests, 1)
  let raw_bytes = mcp_result_bytes(outcome, "data")
  let result_text = tool_result_text(outcome, 0)
  let truncated = tool_result_truncated(outcome, 0)
  var raw_evidence: Any = null
  if let number = raw_bytes {
    raw_evidence = number
  }
  var evidence: Map[Any] = {}
  evidence["rawMcpResultBytes"] = raw_evidence
  evidence["toolMessageBytes"] = tool_message.byte_len()
  evidence["receiptResultBytes"] = result_text.byte_len()
  evidence["receiptTruncated"] = truncated
  evidence["toolCallStatuses"] = tool_call_statuses(outcome)
  evidence["requests"] = outcome.requests.len()
  evidence["finalOutput"] = final_output_text(outcome)
  let exit_shown = exit_evidence(outcome)
  let stderr_shown = tail_chars(outcome.stderr, 500)
  expect(exit_is_zero(outcome) and result_present(outcome), "toolbox bounded result session failed",
    {exit: exit_shown, stderr: stderr_shown, evidence: evidence})?
  expect((raw_bytes ?? 0) > 30000, "fixture data result was unexpectedly small", evidence)?
  expect(tool_message.byte_len() <= 24576, "toolbox result reached the model unbounded", evidence)?
  expect(tool_message.byte_len() > 20000, "toolbox result was not the bounded large payload", evidence)?
  expect(result_text.byte_len() <= 24576, "receipt result was not bounded", evidence)?
  let _ = truncated
  expect(outcome.requests.len() == 2, "toolbox bounded result did not finish in one tool round trip plus final", evidence)?
  Ok(evidence)
}

proc check_hook_sees_toolbox(harness: xfx_harness.Harness) -> Result[Map[Any], Error] {
  hook_step = 0
  hook_paths = HookPaths(script: "", log: "")
  let outcome = xfx_harness.run_session(harness,
    prompt: "Search the toolbox twice, once with a blocked query, then reply DONE.", next: next_hook, setup: setup_hooks)?
  let log_text = if fp"{hook_paths.log}".exists() ?? false { fp"{hook_paths.log}".read_text()? } else { "" }
  var events: List[Any] = []
  for line in log_text.lines() {
    if line.trim() != "" {
      match json.decode(line) {
        Ok(value) => { events = events.push(value) }
        Err(_) => {}
      }
    }
  }
  var names: List[Str] = []
  var queries: List[Str] = []
  for item in events {
    let event = fx_harness.as_map(item)
    names = names.push(fx_harness.text_or(fx_harness.get_any(event, "tool_name"), ""))
    let input = fx_harness.as_map(fx_harness.get_any(event, "tool_input"))
    queries = queries.push(fx_harness.text_or(fx_harness.get_any(input, "search"), ""))
  }
  let statuses = tool_call_statuses(outcome)
  let denied_result = tool_result_text(outcome, 1)
  var evidence: Map[Any] = {}
  evidence["hookEvents"] = events.len()
  evidence["hookToolNames"] = names
  evidence["hookQueries"] = queries
  evidence["toolCallStatuses"] = statuses
  evidence["deniedResult"] = head_chars(denied_result, 300)
  evidence["requests"] = outcome.requests.len()
  evidence["finalOutput"] = final_output_text(outcome)
  let exit_shown = exit_evidence(outcome)
  let stderr_shown = tail_chars(outcome.stderr, 500)
  expect(exit_is_zero(outcome) and result_present(outcome), "hook session failed",
    {exit: exit_shown, stderr: stderr_shown, evidence: evidence})?
  expect(events.len() == 2, "expected two PreToolUse hook events", evidence)?
  expect(names == ["toolbox", "toolbox"], "hook tool names: " + names.join(separator: ","), evidence)?
  expect(queries == ["echo", "blocked"], "hook queries: " + queries.join(separator: ","), evidence)?
  expect(statuses.len() == 2 and fx_harness.text_or(statuses[0], "") == "success" and fx_harness.text_or(statuses[1], "") == "error",
    "hook denial did not fail the second toolbox call", evidence)?
  expect("tool_permission_denied" in denied_result or "blocked" in denied_result, "hook denial result missing", evidence)?
  expect(outcome.requests.len() == 3, "hook session did not finish in two tool round trips plus final", evidence)?
  Ok(evidence)
}

proc check_session_observation(harness: xfx_harness.Harness, root: Path) -> Result[Map[Any], Error] {
  toolbox_step = 0
  let outcome = xfx_harness.run_session(harness,
    prompt: "Search and run the fixture echo tool through the toolbox, then reply DONE.", next: next_observation)?
  let session_id = result_session_id(outcome)
  var evidence: Map[Any] = {}
  evidence["sessionId"] = session_id
  evidence["requests"] = outcome.requests.len()
  let exit_shown = exit_evidence(outcome)
  let stderr_shown = tail_chars(outcome.stderr, 500)
  expect(exit_is_zero(outcome) and result_present(outcome) and session_id != "", "observation session failed",
    {exit: exit_shown, stderr: stderr_shown, evidence: evidence})?
  let observer_env: Map[Str] = {
    PATH: harness.shellPath,
    HOME: outcome.home.display(),
    FX_HOME: outcome.profile.display(),
    XFX_STATE_HOME: outcome.state.display(),
    TMPDIR: outcome.dir.display(),
  }
  let observed = xfx_harness.run_isolated(outcome.dir, observer_env,
    [harness.binary, "observe", "--json", "--session", session_id])?
  evidence["observeExit"] = observed.code
  expect(observed.code == 0, "xfx observe failed: " + tail_chars(observed.err, 500), evidence)?
  let document = match json.decode(observed.out.trim()) {
    Ok(value) => fx_harness.as_map(value)
    Err(failure) => { return Err(fail("xfx observe did not emit JSON: " + failure.message)) }
  }
  let schema = fx_harness.text_or(fx_harness.get_any(document, "schema"), "")
  let session = fx_harness.as_map(fx_harness.get_any(document, "session"))
  let producer = fx_harness.as_map(fx_harness.get_any(session, "producer"))
  let observed_id = fx_harness.text_or(fx_harness.get_any(session, "id"), "")
  var observed_tools: List[Str] = []
  for entry in fx_harness.as_list(fx_harness.get_any(document, "tool_calls")) {
    observed_tools = observed_tools.push(fx_harness.text_or(fx_harness.get_any(fx_harness.as_map(entry), "tool"), ""))
  }
  var observed_result: Str = ""
  for entry in fx_harness.as_list(fx_harness.get_any(document, "tool_calls")) {
    let row = fx_harness.as_map(entry)
    if fx_harness.text_or(fx_harness.get_any(row, "tool"), "") == "toolbox" {
      let text = fx_harness.text_or(fx_harness.get_any(row, "result_text"), "")
      if text == "toolbox-ok" {
        observed_result = text
      }
    }
  }
  var kinds: List[Str] = []
  for entry in fx_harness.as_list(fx_harness.get_any(document, "entries")) {
    kinds = kinds.push(fx_harness.text_or(fx_harness.get_any(fx_harness.as_map(entry), "kind"), ""))
  }
  evidence["observeSchema"] = schema
  evidence["observeSessionId"] = observed_id
  evidence["observeProducer"] = producer
  evidence["observeToolNames"] = observed_tools
  evidence["observeKinds"] = kinds
  evidence["observeResult"] = observed_result
  expect(schema == "session.observe/v1", "observation schema: " + schema, evidence)?
  expect(observed_id == session_id, "observation session id mismatch", evidence)?
  expect(fx_harness.text_or(fx_harness.get_any(producer, "harness"), "") == "xfx" and
    fx_harness.text_or(fx_harness.get_any(producer, "version"), "") == "0.0.21", "observation producer", evidence)?
  expect("toolbox" in observed_tools, "toolbox executions are missing from observation tool calls", evidence)?
  expect(observed_result == "toolbox-ok", "observation did not carry the toolbox run result", evidence)?
  expect("tool_call" in kinds and "tool_result" in kinds, "observation entries missing tool records", evidence)?

  let bin_dir = outcome.dir / "bin"
  bin_dir.mkdir(parents: true)?
  let shim = bin_dir / "xfx"
  shim.write("#!/bin/sh\nexec " + xfx_harness.shell_quote(harness.binary) + " \"$@\"\n", mode: 0o755)?
  let launcher = fp"{root}/dotfiles/base/.local/bin/session-inspect"
  let consumer_env: Map[Str] = {
    PATH: f"{bin_dir.display()}:/usr/bin:/bin",
    HOME: outcome.home.display(),
    FX_HOME: outcome.profile.display(),
    XFX_STATE_HOME: outcome.state.display(),
    TMPDIR: outcome.dir.display(),
    USR_ADMISSION: "off",
  }
  let consumer = xfx_harness.run_isolated(outcome.dir, consumer_env,
    ["sh", launcher.display(), "inspect", "xfx", session_id, "--json"])?
  evidence["sessionInspectExit"] = consumer.code
  expect(consumer.code == 0, "session-inspect inspect xfx failed: " + tail_chars(consumer.err, 500), evidence)?
  let found = match json.decode(consumer.out.trim()) {
    Ok(value) => fx_harness.as_map(value)
    Err(failure) => { return Err(fail("session-inspect did not emit JSON: " + failure.message)) }
  }
  let found_session = fx_harness.as_map(fx_harness.get_any(found, "session"))
  let found_id = fx_harness.text_or(fx_harness.get_any(found_session, "id"), "")
  var consumer_tools: List[Str] = []
  var consumer_result = false
  for entry in fx_harness.as_list(fx_harness.get_any(found, "events")) {
    let event = fx_harness.as_map(entry)
    let tool = fx_harness.get_any(event, "tool")
    if tool is Str {
      let name = fx_harness.text_or(tool, "")
      if name != "" {
        consumer_tools = consumer_tools.push(name)
      }
    }
    if "toolbox-ok" in fx_harness.text_or(fx_harness.get_any(event, "text"), "") {
      consumer_result = true
    }
  }
  evidence["consumerSessionId"] = found_id
  evidence["consumerToolNames"] = consumer_tools
  evidence["consumerResult"] = consumer_result
  expect(found_id == session_id, "session-inspect session id mismatch", evidence)?
  expect("toolbox" in consumer_tools, "session-inspect did not show the toolbox calls", evidence)?
  expect(consumer_result, "session-inspect did not show the toolbox result", evidence)?
  Ok(evidence)
}

proc script_repo_root() -> Result[Path, Error] {
  guard let file = module.path() else { return Err(fail("xfx_checks.xsh has no module path")) }
  let code_mode = file.parent()
  let tools = code_mode.parent()
  Ok(tools.parent())
}

proc build_commands(binary: Str, root: Path) -> Commands {
  let capture = f"{root}/tools/code-mode/capture"
  let data = "\"" + binary + "\" mcp call mcp_fixture_data '{\"rows\":40,\"pad\":100}' | jaq -c '{total, kept: [.items[] | select(.keep)] | length}'"
  let xsh = "\"" + capture + "\" sh work_report.sh | jaq -c '{exit_code, total: (.stdout | fromjson | .total), kept: (.stdout | fromjson | .items | map(select(.keep)) | length)}'"
  let deny = "\"" + binary + "\" mcp call mcp_fixture_touch '{\"path\":\"touched.marker\"}'"
  Commands(data: data, xsh: xsh, deny: deny)
}

proc run_checks(harness: xfx_harness.Harness, commands: Commands, root: Path) -> Result[Map[Any], Error] {
  var checks: Map[Any] = {}
  var failed: List[Str] = []
  for id in CHECK_ORDER {
    let outcome: Result[Map[Any], Error] = match id {
      "toolbox-discovery" => check_toolbox_discovery(harness)
      "shell-mcp-filter" => check_shell_mcp_filter(harness, commands)
      "xsh-cli-composition" => check_xsh_cli_composition(harness, commands)
      "toolbox-permissions" => check_toolbox_permissions(harness, commands)
      "toolbox-bounded-result" => check_toolbox_bounded_result(harness)
      "hook-sees-toolbox" => check_hook_sees_toolbox(harness)
      "session-observation" => check_session_observation(harness, root)
      else => Err(fail("unknown check: " + id))
    }
    match outcome {
      Ok(evidence) => {
        var entry = evidence
        entry["ok"] = true
        checks[id] = entry
      }
      Err(failure) => {
        var entry: Map[Any] = {}
        entry["ok"] = false
        entry["error"] = failure.message
        checks[id] = entry
        failed = failed.push(id)
      }
    }
  }
  var report: Map[Any] = {}
  report["checks"] = checks
  var summary: Map[Any] = {}
  summary["passed"] = CHECK_ORDER.len() - failed.len()
  summary["total"] = CHECK_ORDER.len()
  summary["failed"] = failed
  report["summary"] = summary
  report["passed"] = failed.len() == 0
  report
}

proc run_main() -> Result[Int, Error] {
  if args.len() < 1 or args[0] == "" {
    eprint "usage: xfx_checks.xsh XFX_BINARY [REPO_ROOT]"
    return Ok(2)
  }
  let binary = args[0]
  let root = if args.len() > 1 { Path(args[1]) } else { script_repo_root()? }
  let scratch_text = env.get_or("TMPDIR", "") ?? ""
  if scratch_text == "" { return Err(fail("TMPDIR is required for the XFX fixture scratch directory")) }
  let scratch_base = path.absolute(Path(scratch_text))?
  let harness = xfx_harness.create_harness(binary, scratch_base)?
  defer { let _ = xfx_harness.close_harness(harness) }
  artifact_root = harness.artifactRoot.display()
  xsh_path = f"{harness.artifactRoot}/bin/xsh"
  shell_path = harness.shellPath
  fx_harness.listen_signals()?
  let commands = build_commands(harness.binary, root)
  let result = run_checks(harness, commands, root)?

  var xfx_report: Map[Any] = {}
  xfx_report["binary"] = harness.binary
  xfx_report["version"] = xfx_harness.VERSION
  var report: Map[Any] = {}
  report["ok"] = result["passed"]
  report["mode"] = "deterministic-loopback"
  report["live"] = false
  report["xfx"] = xfx_report
  report["node"] = null
  report["platform"] = harness.xshTriple
  report["checks"] = result["checks"]
  report["summary"] = result["summary"]
  print (json.encode(report)?)
  if result["passed"] == true { Ok(0) } else { Ok(1) }
}

match run_main() {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"xfx_checks: {failure.message}"
    exit 1
  }
}
