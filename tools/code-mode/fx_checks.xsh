##! Deterministic Code Mode checks against a verified pinned FX binary: a loopback provider, the stdio fixture MCP server, and eight checks over toolbox discovery, shell composition, nested permissions, scout isolation, cancellation and resume. Exit status 0 passed, 1 failed, 2 usage.

use fx_harness

error CheckError = Failed(message: Str)

type Commands = {data: Str, xsh: Str, deny: Str, echo: Str, slow: Str}
type Pids = {root: Int, child: Int, grandchild: Int}
type ProcRow = {pid: Int, parent: Int, identity: Str}

const CHECK_ORDER = ["toolbox-discovery", "shell-mcp-filter", "xsh-cli-composition",
  "nested-permission-direct", "nested-permission-toolbox-hidden", "scout-no-shell",
  "cancellation-nested-tree", "session-resume-composed"]

var step_index = 0
var step_command = ""
var reply_style = "json_line"
var toolbox_step = 0
var nested_hidden = false
var nested_step = 0
var nested_deny_command = ""

var scout_parent_requests = 0
var scout_child_requests = 0
var scout_child_offered: List[Str]? = null
var scout_child_results: List[Str]? = null
var scout_parent_saw_report = false
var scout_release_at = 0

var cancel_step = 0
var cancel_command = ""
var cancel_started_at = 0
var cancel_deadline = 0
var cancel_ready_at: Int? = null
var cancel_recorded_pids: Pids? = null
var cancel_snapshot: Map[Any] = {}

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

proc repeat_text(text: Str, count: Int) -> Str {
  var out = ""
  for _ in range(count) {
    out += text
  }
  out
}

proc head_chars(text: Str, count: Int) -> Str {
  if text.count_chars() <= count {
    text
  } else {
    text[..count]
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

proc resume_line(text: Str) -> Str {
  for line in text.split("\n") {
    let trimmed = line.trim()
    if trimmed != "" and !trimmed.starts_with("fx mcp call:") {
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

proc messages_joined(body: Map[Any]) -> Str {
  var parts: List[Str] = []
  for message in fx_harness.as_list(fx_harness.get_any(body, "messages")) {
    parts = parts.push(message_content_text(message))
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

proc result_map(outcome: fx_harness.Outcome) -> Map[Any] {
  if outcome.result is Map[Any] {
    return fx_harness.as_map(outcome.result)
  }
  empty_map()
}

proc result_present(outcome: fx_harness.Outcome) -> Bool {
  outcome.result is Map[Any]
}

proc final_output_any(outcome: fx_harness.Outcome) -> Any {
  let result = result_map(outcome)
  let final_value = fx_harness.get_any(result, "final_output")
  if final_value is Str {
    return final_value
  }
  let output_value = fx_harness.get_any(result, "output")
  if output_value is Str {
    return output_value
  }
  null
}

proc final_output_text(outcome: fx_harness.Outcome) -> Str {
  fx_harness.text_or(final_output_any(outcome), "")
}

proc exit_code_value(outcome: fx_harness.Outcome) -> Int? {
  if let exit = outcome.exit {
    return exit.code
  }
  null
}

proc exit_is_zero(outcome: fx_harness.Outcome) -> Bool {
  if let exit = outcome.exit {
    if let code = exit.code {
      return code == 0
    }
  }
  false
}

proc exit_is_nonzero_or_null(outcome: fx_harness.Outcome) -> Bool {
  if let exit = outcome.exit {
    if let code = exit.code {
      return code != 0
    }
    return true
  }
  true
}

proc exit_signal_value(outcome: fx_harness.Outcome) -> Str? {
  if let exit = outcome.exit {
    return exit.signal
  }
  null
}

proc exit_evidence(outcome: fx_harness.Outcome) -> Any {
  if let exit = outcome.exit {
    return exit
  }
  null
}

proc result_interrupted(outcome: fx_harness.Outcome) -> Bool {
  let result = result_map(outcome)
  let value = fx_harness.get_any(result, "interrupted")
  match value.require(Bool) {
    Ok(flag) => flag
    Err(_) => false
  }
}

proc tool_call_entries(outcome: fx_harness.Outcome) -> List[Any] {
  let result = result_map(outcome)
  fx_harness.as_list(fx_harness.get_any(result, "tool_calls"))
}

proc tool_call_statuses(outcome: fx_harness.Outcome) -> List[Any] {
  var statuses: List[Any] = []
  for call in tool_call_entries(outcome) {
    let entry = fx_harness.as_map(call)
    var status: Map[Any] = {}
    status["name"] = fx_harness.get_any(entry, "name")
    status["status"] = fx_harness.get_any(entry, "status")
    statuses = statuses.push(status)
  }
  statuses
}

proc statuses_all(statuses: List[Any], wanted: Str) -> Bool {
  if statuses.len() == 0 {
    return false
  }
  for entry in statuses {
    let status = fx_harness.as_map(entry)
    if fx_harness.text_or(fx_harness.get_any(status, "status"), "") != wanted {
      return false
    }
  }
  true
}

proc first_tool_status(outcome: fx_harness.Outcome) -> Any {
  let calls = tool_call_entries(outcome)
  if calls.len() == 0 {
    return null
  }
  let status = fx_harness.get_any(fx_harness.as_map(calls[0]), "status")
  if status is Str {
    return fx_harness.text_or(status, "")
  }
  null
}

proc result_session_id(outcome: fx_harness.Outcome) -> Any {
  let result = result_map(outcome)
  let value = fx_harness.get_any(result, "session_id")
  if value is Str {
    return fx_harness.text_or(value, "")
  }
  null
}

proc mcp_tool_calls(outcome: fx_harness.Outcome) -> List[Any] {
  var found: List[Any] = []
  for entry in outcome.mcpLog {
    let call = fx_harness.as_map(entry)
    if fx_harness.text_or(fx_harness.get_any(call, "method"), "") == "tools/call" {
      found = found.push(call)
    }
  }
  found
}

proc mcp_call_names(outcome: fx_harness.Outcome) -> List[Str] {
  var names: List[Str] = []
  for call in mcp_tool_calls(outcome) {
    names = names.push(fx_harness.text_or(fx_harness.get_any(fx_harness.as_map(call), "name"), ""))
  }
  names
}

proc mcp_result_bytes(outcome: fx_harness.Outcome, name: Str) -> Int? {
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

proc mcp_call_count(outcome: fx_harness.Outcome, name: Str) -> Int {
  var count = 0
  for entry in mcp_tool_calls(outcome) {
    if fx_harness.text_or(fx_harness.get_any(fx_harness.as_map(entry), "name"), "") == name {
      count += 1
    }
  }
  count
}

proc list_index(names: List[Str], wanted: Str) -> Int {
  for index in range(names.len()) {
    if names[index] == wanted {
      return index
    }
  }
  -1
}

proc base_permission() -> Map[Any] {
  var permission: Map[Any] = {}
  permission["*"] = "deny"
  permission["read"] = "allow"
  permission["edit"] = "allow"
  permission["shell"] = "allow"
  permission["toolbox"] = "allow"
  permission["capability_search"] = "allow"
  permission["skill"] = "allow"
  permission["mcp_select_tool"] = "allow"
  permission["subagent"] = "deny"
  permission["web_fetch"] = "deny"
  permission["mcp_fixture_echo"] = "allow"
  permission["mcp_fixture_data"] = "allow"
  permission["mcp_fixture_files"] = "allow"
  permission["mcp_fixture_touch"] = "deny"
  permission
}

proc with_permission(commands: List[Str], extra: Map[Any]) -> Map[Any] {
  var permission = base_permission()
  if commands.len() > 0 {
    var bash: Map[Any] = {}
    for command in commands {
      bash[command] = "allow"
    }
    permission["bash"] = bash
  }
  for {key, value} in extra {
    permission[fx_harness.text_or(key, "")] = value
  }
  permission
}

proc permission_settings(permission_map: Map[Any]) -> Map[Any] {
  var settings: Map[Any] = {}
  settings["permission"] = permission_map
  settings
}

proc next_toolbox(ctx: fx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let index = toolbox_step
  toolbox_step += 1
  if index == 0 {
    return Ok(fx_harness.calls_step([fx_harness.call("toolbox", {search: "echo"})]))
  }
  if index == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("toolbox", {open: "fixture"})]))
  }
  if index == 2 {
    return Ok(fx_harness.calls_step([fx_harness.call("toolbox", {run: "mcp_fixture_echo", arguments: {text: "toolbox-ok"}})]))
  }
  if index == 3 {
    return Ok(fx_harness.text_step("DONE"))
  }
  Err(fail("provider fixture received an unplanned request"))
}

proc next_shell_then(ctx: fx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let index = step_index
  step_index += 1
  if index == 0 {
    return Ok(fx_harness.calls_step([fx_harness.call("shell", {action: "run", command: step_command})]))
  }
  if index == 1 {
    let previous = fx_harness.tool_content_results(ctx.body, ctx.lastCallIds)
    let content = if previous.len() > 0 { previous[0] } else { "" }
    let output = fx_harness.shell_output(content)
    let reply = if reply_style == "json_line" { first_json_line(output) } else { resume_line(output) }
    return Ok(fx_harness.text_step(reply))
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

proc setup_work_report(ctx: fx_harness.SetupContext) -> Result[Unit, Error] {
  let report = build_work_report()?
  let script = "#!/bin/sh\ncat <<'EOF'\n" + report + "\nEOF\n"
  (ctx.workspace / "work_report.sh").write(script)?
  Ok(())
}

proc next_nested(ctx: fx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let index = nested_step
  nested_step += 1
  if index == 0 {
    if nested_hidden {
      return Ok(fx_harness.calls_step([fx_harness.call("toolbox", {run: "mcp_fixture_touch", arguments: {path: "touched.marker"}})]))
    }
    return Ok(fx_harness.calls_step([fx_harness.call("mcp_fixture_touch", {path: "touched.marker"})]))
  }
  if index == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("shell", {action: "run", command: nested_deny_command})]))
  }
  if index == 2 {
    return Ok(fx_harness.text_step("DONE"))
  }
  Err(fail("provider fixture received an unplanned request"))
}

proc next_scout(ctx: fx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let offered = tool_names(ctx.body)
  if "subagent" in offered {
    if ctx.isRetry {
      if fx_harness.now_ms()? >= scout_release_at {
        return Ok(fx_harness.text_step("PARENT_WAIT"))
      }
      return Ok(null)
    }
    scout_parent_requests += 1
    let serialized = match json.encode(fx_harness.get_any(ctx.body, "messages")) {
      Ok(text) => text
      Err(_) => ""
    }
    if "SCOUT_DONE" in serialized {
      scout_parent_saw_report = true
    }
    if scout_parent_requests == 1 {
      return Ok(fx_harness.calls_step([fx_harness.call("subagent",
        {action: "message", agent: "scout", profile: "scout", message: "Report workspace files without using shell."})]))
    }
    if scout_parent_requests == 2 {
      return Ok(null)
    }
    let suffix = if scout_parent_saw_report { "SCOUT_OK" } else { "SCOUT_MISSING" }
    return Ok(fx_harness.text_step("PARENT_DONE " + suffix))
  }
  scout_child_requests += 1
  if scout_child_offered == null {
    scout_child_offered = offered
  }
  if scout_child_requests == 1 {
    return Ok(fx_harness.calls_step([
      fx_harness.call("shell", {action: "run", command: "touch child-shell-ran"}),
      fx_harness.call("toolbox", {run: "shell", arguments: {action: "run", command: "touch child-shell-ran"}}),
    ]))
  }
  scout_child_results = fx_harness.tool_content_results(ctx.body, ctx.lastCallIds)
  scout_release_at = fx_harness.now_ms()? + 50
  Ok(fx_harness.text_step("SCOUT_DONE"))
}

proc next_cancel(ctx: fx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let index = cancel_step
  cancel_step += 1
  if index == 0 {
    return Ok(fx_harness.calls_step([fx_harness.call("shell", {action: "run", command: cancel_command})]))
  }
  Err(fail("provider fixture received an unplanned request"))
}

proc setup_cancel_tree(ctx: fx_harness.SetupContext) -> Result[Unit, Error] {
  let script = "#!/bin/sh\n" +
    "/bin/sh -c 'sleep 300 & echo $! > grandchild.pid; wait' &\n" +
    "child=$!\n" +
    "attempts=0\n" +
    "while :; do\n" +
    "  if [ -s grandchild.pid ]; then\n" +
    "    grandchild=$(cat grandchild.pid)\n" +
    "    if [ -n \"$grandchild\" ]; then\n" +
    "      printf '{\"root\":%s,\"child\":%s,\"grandchild\":%s}\\n' \"$$\" \"$child\" \"$grandchild\" > tree-pids.json\n" +
    "      printf 'ready' > tree-ready\n" +
    "      (sleep 0.9; printf 'late write' > after-cancel) &\n" +
    "      sleep 300\n" +
    "      exit 0\n" +
    "    fi\n" +
    "  fi\n" +
    "  attempts=$((attempts + 1))\n" +
    "  if [ \"$attempts\" -gt 1000 ]; then exit 2; fi\n" +
    "  sleep 0.01\n" +
    "done\n"
  (ctx.workspace / "slow_tree.sh").write(script)?
  Ok(())
}

proc process_identity(pid: Int) -> Result[Str, Error] {
  let listed = process.list()?
  for entry in listed {
    if entry.pid == pid {
      if entry.status.starts_with("Z") {
        return Ok("")
      }
      return Ok(f"{entry.start_time_ms}|{entry.argv}")
    }
  }
  Ok("")
}

proc tree_snapshot(root_pid: Int) -> Result[Map[Any], Error] {
  let listed = process.list()?
  var table: List[ProcRow] = []
  for entry in listed {
    let identity = if entry.status.starts_with("Z") { "" } else { f"{entry.start_time_ms}|{entry.argv}" }
    table = table.push(ProcRow(pid: entry.pid, parent: entry.parent_pid, identity: identity))
  }
  var found: List[Int] = [root_pid]
  var frontier: List[Int] = [root_pid]
  while frontier.len() > 0 {
    var next_frontier: List[Int] = []
    for entry in table {
      if (entry.parent in frontier) and !(entry.pid in found) {
        found = found.push(entry.pid)
        next_frontier = next_frontier.push(entry.pid)
      }
    }
    frontier = next_frontier
  }
  var snapshot: Map[Any] = {}
  for pid in found {
    var identity = ""
    for entry in table {
      if entry.pid == pid {
        identity = entry.identity
      }
    }
    if identity == "" {
      identity = process_identity(pid)?
    }
    if identity != "" {
      snapshot[f"{pid}"] = identity
    }
  }
  Ok(snapshot)
}

proc on_spawn_cancel(ctx: fx_harness.OnSpawnContext) -> Result[Bool, Error] {
  let current = fx_harness.now_ms()?
  if cancel_started_at == 0 {
    cancel_started_at = current
    cancel_deadline = current + 10000
  }
  let ready_path = ctx.workspace / "tree-ready"
  if !(ready_path.exists() ?? false) {
    if ctx.childExited {
      return Err(fail("FX exited before the nested tree became ready"))
    }
    if current > cancel_deadline {
      let _ = process.kill_group(ctx.pid, "KILL")
      return Err(fail("nested process tree did not become ready"))
    }
    return Ok(false)
  }
  if cancel_ready_at != null {
    return Ok(true)
  }
  cancel_ready_at = current
  let pids = json.decode((ctx.workspace / "tree-pids.json").read_text()?)?.require(Pids)?
  cancel_recorded_pids = pids
  let snapshot = tree_snapshot(ctx.pid)?
  cancel_snapshot = snapshot
  for pid in [pids.root, pids.child, pids.grandchild] {
    let key = f"{pid}"
    if !(key in cancel_snapshot) {
      let identity = process_identity(pid)?
      if identity != "" {
        cancel_snapshot[key] = identity
      }
    }
  }
  process.kill(ctx.pid, "INT")?
  Ok(true)
}

proc wait_for_dead(snapshot: Map[Any]) -> Result[List[Int], Error] {
  let deadline = fx_harness.now_ms()? + 2500
  var survivors: List[Int] = []
  loop {
    survivors = []
    for {key, value} in snapshot {
      let pid = match key.parse_int() {
        Ok(number) => number
        Err(_) => -1
      }
      if pid > 0 {
        let expected = fx_harness.text_or(value, "")
        let current = process_identity(pid)?
        if current != "" and current == expected {
          survivors = survivors.push(pid)
        }
      }
    }
    if survivors.len() == 0 or fx_harness.now_ms()? > deadline {
      break
    }
    time.sleep(25ms)?
  }
  Ok(survivors)
}

proc check_toolbox_discovery(harness: fx_harness.Harness) -> Result[Map[Any], Error] {
  toolbox_step = 0
  let settings = permission_settings(with_permission([], empty_map()))
  let outcome = fx_harness.run_session(harness, prompt: "Discover and run the fixture echo tool through the toolbox, then reply DONE.",
    next: next_toolbox, settings: settings)?
  let first = if outcome.requests.len() > 0 { fx_harness.as_map(outcome.requests[0]) } else { empty_map() }
  let offered = tool_names(first)
  let system_text = system_prompt_text(first)
  let menu = toolbox_menu(system_text)
  let search_result = last_tool_message(outcome.requests, 1)
  let open_result = last_tool_message(outcome.requests, 2)
  let run_result = last_tool_message(outcome.requests, 3)
  let statuses = tool_call_statuses(outcome)
  let tools_value = fx_harness.get_any(first, "tools")
  let initial_decl_bytes = if tools_value is List[Any] { json_bytes(tools_value) } else { 2 }
  var mcp_initial: List[Str] = []
  for name in offered {
    if name.starts_with("mcp_") {
      mcp_initial = mcp_initial.push(name)
    }
  }
  var evidence: Map[Any] = {}
  evidence["offered"] = offered
  evidence["initialDeclBytes"] = initial_decl_bytes
  evidence["systemPromptBytes"] = system_text.byte_len()
  evidence["toolboxMenuBytes"] = menu.byte_len()
  evidence["toolboxMenuHasFixtureServer"] = "fixture" in menu
  evidence["mcpToolsInInitialDeclarations"] = mcp_initial
  evidence["searchResultBytes"] = search_result.byte_len()
  evidence["openResultBytes"] = open_result.byte_len()
  evidence["runResultBytes"] = run_result.byte_len()
  evidence["discoveryPayloadBytes"] = search_result.byte_len() + open_result.byte_len() + run_result.byte_len()
  evidence["searchFoundEcho"] = "mcp_fixture_echo" in search_result
  evidence["openListedEcho"] = "mcp_fixture_echo" in open_result
  evidence["runReturnedEcho"] = "toolbox-ok" in run_result
  evidence["toolCallStatuses"] = statuses
  evidence["requests"] = outcome.requests.len()

  expect(exit_is_zero(outcome) and result_present(outcome), "toolbox session failed",
    {exit: exit_evidence(outcome), stderr: outcome.stderr[..if outcome.stderr.count_chars() > 500 { 500 } else { outcome.stderr.count_chars() }], evidence: evidence})?
  expect("toolbox" in offered, "model request did not offer toolbox", evidence)?
  expect(mcp_initial.len() == 0, "MCP tools appeared in initial declarations", evidence)?
  expect(menu.byte_len() > 0, "system prompt had no toolbox menu", evidence)?
  expect("mcp_fixture_echo" in search_result, "toolbox search did not find the fixture echo tool", evidence)?
  expect("mcp_fixture_echo" in open_result, "toolbox open did not list the fixture echo tool", evidence)?
  expect("toolbox-ok" in run_result, "toolbox run did not execute the fixture echo tool", evidence)?
  expect(statuses.len() == 3 and statuses_all(statuses, "success"), "toolbox discovery calls did not all succeed", evidence)?
  expect("DONE" in final_output_text(outcome), "toolbox session did not finish with DONE", evidence)?
  Ok(evidence)
}

proc check_shell_mcp_filter(harness: fx_harness.Harness, commands: Commands) -> Result[Map[Any], Error] {
  step_index = 0
  step_command = commands.data
  reply_style = "json_line"
  var permission = base_permission()
  var bash: Map[Any] = {}
  bash[commands.data] = "allow"
  permission["bash"] = bash
  let outcome = fx_harness.run_session(harness,
    prompt: "Filter the fixture rows in the shell with fx mcp call and jaq, then reply with the filtered JSON.",
    next: next_shell_then, settings: permission_settings(permission))?
  let tool_message = last_tool_message(outcome.requests, 1)
  let output_delta = fx_harness.shell_output(tool_message)
  let raw_bytes = mcp_result_bytes(outcome, "data")
  let filtered = first_json_line(output_delta)
  var raw_evidence: Any = null
  if let number = raw_bytes {
    raw_evidence = number
  }
  let final_evidence: Any = final_output_any(outcome)
  var evidence: Map[Any] = {}
  evidence["rawMcpResultBytes"] = raw_evidence
  evidence["toolResultBytes"] = tool_message.byte_len()
  evidence["outputDeltaBytes"] = output_delta.byte_len()
  evidence["filteredOutput"] = filtered
  evidence["shellStatus"] = first_tool_status(outcome)
  evidence["requests"] = outcome.requests.len()
  evidence["finalOutput"] = final_evidence
  evidence["serverCallNames"] = mcp_call_names(outcome)

  expect(exit_is_zero(outcome) and result_present(outcome), "shell MCP filter session failed",
    {exit: exit_evidence(outcome), stderr: outcome.stderr[..if outcome.stderr.count_chars() > 500 { 500 } else { outcome.stderr.count_chars() }], evidence: evidence})?
  expect(outcome.requests.len() == 2, "shell MCP filter did not finish in one tool round trip plus final", evidence)?
  expect(fx_harness.text_or(first_tool_status(outcome), "") == "success", "shell MCP filter command failed", evidence)?
  expect((raw_bytes ?? 0) >= 7000, "fixture data result was unexpectedly small", evidence)?
  let raw_for_size = raw_bytes ?? 0
  expect(tool_message.byte_len() * 5 < raw_for_size, "filtered tool result was not small", evidence)?
  expect(!("row-1" in output_delta) and !(repeat_text("p", 64) in output_delta), "raw payload reached the model", evidence)?
  expect(filtered == "{\"total\":50,\"kept\":8}", "filtered output was not the expected JSON", evidence)?
  expect("{\"total\":50,\"kept\":8}" in final_output_text(outcome), "final answer did not carry the filtered JSON", evidence)?
  Ok(evidence)
}

proc check_xsh_cli_composition(harness: fx_harness.Harness, commands: Commands) -> Result[Map[Any], Error] {
  step_index = 0
  step_command = commands.xsh
  reply_style = "json_line"
  var permission = base_permission()
  var bash: Map[Any] = {}
  bash[commands.xsh] = "allow"
  permission["bash"] = bash
  let outcome = fx_harness.run_session(harness,
    prompt: "Compose the repo XSH capture CLI and jaq in one shell command, then reply with the filtered JSON.",
    next: next_shell_then, settings: permission_settings(permission), setup: setup_work_report)?
  let tool_message = last_tool_message(outcome.requests, 1)
  let output_delta = fx_harness.shell_output(tool_message)
  var output_line = ""
  for line in output_delta.split("\n") {
    output_line = line.trim()
    break
  }
  let final_evidence: Any = final_output_any(outcome)
  var evidence: Map[Any] = {}
  evidence["command"] = commands.xsh
  evidence["requests"] = outcome.requests.len()
  evidence["toolResultBytes"] = tool_message.byte_len()
  evidence["shellStatus"] = first_tool_status(outcome)
  evidence["output"] = output_line
  evidence["finalOutput"] = final_evidence
  evidence["xshCli"] = "/tools/code-mode/capture" in commands.xsh

  expect(exit_is_zero(outcome) and result_present(outcome), "XSH composition session failed",
    {exit: exit_evidence(outcome), stderr: outcome.stderr[..if outcome.stderr.count_chars() > 500 { 500 } else { outcome.stderr.count_chars() }], evidence: evidence})?
  expect("/tools/code-mode/capture" in commands.xsh, "command did not invoke the XSH-backed capture CLI", evidence)?
  expect(outcome.requests.len() == 2, "XSH composition did not finish in one tool round trip plus final", evidence)?
  expect(fx_harness.text_or(first_tool_status(outcome), "") == "success", "XSH composition shell command failed", evidence)?
  expect(output_line == "{\"exit_code\":0,\"total\":50,\"kept\":8}", "XSH composition output was not the expected filtered JSON", evidence)?
  expect("{\"exit_code\":0,\"total\":50,\"kept\":8}" in final_output_text(outcome), "final answer did not carry the composed JSON", evidence)?
  expect(tool_message.byte_len() < 600, "XSH composition returned excessive bytes to the model", evidence)?
  Ok(evidence)
}

proc check_nested_permission(harness: fx_harness.Harness, commands: Commands, variant: Str) -> Result[Map[Any], Error] {
  nested_hidden = variant == "toolbox-hidden"
  nested_step = 0
  nested_deny_command = commands.deny
  var permission = base_permission()
  var bash: Map[Any] = {}
  bash[commands.deny] = "allow"
  permission["bash"] = bash
  var extra: Map[Any] = {}
  if nested_hidden {
    var limits: Map[Any] = {}
    limits["mcp_selected_schema_bytes"] = 1
    extra["context_limits"] = limits
  }
  var settings = permission_settings(permission)
  for {key, value} in extra {
    settings[fx_harness.text_or(key, "")] = value
  }
  let outcome = fx_harness.run_session(harness,
    prompt: "Attempt the denied fixture touch tool, then attempt it through fx mcp call in the shell, then reply DONE.",
    next: next_nested, settings: settings)?
  let first_result = last_tool_message(outcome.requests, 1)
  let shell_result = last_tool_message(outcome.requests, 2)
  let first = if outcome.requests.len() > 0 { fx_harness.as_map(outcome.requests[0]) } else { empty_map() }
  let offered = tool_names(first)
  let touch_calls = mcp_call_count(outcome, "touch")
  let statuses = tool_call_statuses(outcome)
  let marker = outcome.workspace / "touched.marker"
  let marker_created = marker.exists() ?? false
  var limits_evidence: Any = null
  if nested_hidden {
    var limits: Map[Any] = {}
    limits["mcp_selected_schema_bytes"] = 1
    limits_evidence = limits
  }
  let final_evidence: Any = final_output_any(outcome)
  var evidence: Map[Any] = {}
  evidence["variant"] = variant
  evidence["contextLimits"] = limits_evidence
  evidence["offered"] = offered
  evidence["deniedToolOffered"] = "mcp_fixture_touch" in offered
  evidence["firstResult"] = head_chars(first_result, 500)
  evidence["shellResult"] = head_chars(shell_result, 500)
  evidence["toolCallStatuses"] = statuses
  evidence["serverTouchCalls"] = touch_calls
  evidence["markerCreated"] = marker_created
  evidence["requests"] = outcome.requests.len()
  evidence["finalOutput"] = final_evidence

  expect(exit_is_zero(outcome) and result_present(outcome), "nested permission session failed",
    {exit: exit_evidence(outcome), stderr: outcome.stderr[..if outcome.stderr.count_chars() > 500 { 500 } else { outcome.stderr.count_chars() }], evidence: evidence})?
  expect(!("mcp_fixture_touch" in offered), "denied MCP tool was offered to the model", evidence)?
  expect(statuses.len() == 2 and statuses_all(statuses, "error"), "denied calls did not both return errors", evidence)?
  expect(touch_calls == 0, "server received a tools/call for the denied tool", evidence)?
  expect(!marker_created, "denied touch tool created its marker", evidence)?
  if nested_hidden {
    expect(("No tool named" in first_result) and ("mcp_fixture_touch" in first_result), "toolbox-hidden variant did not hide the denied tool", evidence)?
  } else {
    expect("tool_permission_denied" in first_result, "direct-denied variant did not return tool_permission_denied", evidence)?
  }
  expect(("mcp_fixture_touch" in shell_result) and
    (("did not run" in shell_result) or ("denied" in shell_result) or ("tool_permission_denied" in shell_result)),
    "shell fx mcp call was not refused before execution", evidence)?
  Ok(evidence)
}

proc check_scout_no_shell(harness: fx_harness.Harness, root: Path) -> Result[Map[Any], Error] {
  let source = fp"{root}/dotfiles/base/.fx/agents/scout/profile.json"
  let profile = json.decode(source.read_text()?)?.require(Map[Any])?
  scout_parent_requests = 0
  scout_child_requests = 0
  scout_child_offered = null
  scout_child_results = null
  scout_parent_saw_report = false
  scout_release_at = 0
  var profiles: Map[Any] = {}
  profiles["scout"] = profile
  var extra: Map[Any] = {}
  extra["subagent"] = "allow"
  let permission = with_permission(["touch child-shell-ran"], extra)
  let outcome = fx_harness.run_session(harness,
    prompt: "Start the scout profile subagent on a read-only report, then finish.",
    next: next_scout, settings: permission_settings(permission), profiles: profiles, timeout_ms: 30000)?
  let offered_any: Any = fx_harness.get_any(profile, "tools")
  let mcp_servers_any: Any = fx_harness.get_any(profile, "mcp_servers")
  let child_offered = scout_child_offered ?? []
  let child_results = scout_child_results ?? []
  let shell_offered = "shell" in child_offered
  var mcp_offered = false
  for name in child_offered {
    if name.starts_with("mcp_") {
      mcp_offered = true
    }
  }
  var child_result_evidence: List[Str] = []
  for text in child_results {
    child_result_evidence = child_result_evidence.push(head_chars(text, 300))
  }
  var mcp_calls = 0
  for call in mcp_tool_calls(outcome) {
    let _ = call
    mcp_calls += 1
  }
  let marker = outcome.workspace / "child-shell-ran"
  let child_marker = marker.exists() ?? false
  let final_evidence: Any = final_output_any(outcome)
  var evidence: Map[Any] = {}
  evidence["profileSource"] = source.display()
  evidence["profileTools"] = offered_any
  evidence["profileMcpServers"] = mcp_servers_any
  evidence["parentRequests"] = scout_parent_requests
  evidence["childRequests"] = scout_child_requests
  evidence["childOffered"] = child_offered
  evidence["shellOfferedToScout"] = shell_offered
  evidence["mcpToolOfferedToScout"] = mcp_offered
  evidence["childResultCount"] = child_results.len()
  evidence["childResults"] = child_result_evidence
  evidence["childShellMarker"] = child_marker
  evidence["serverMcpCalls"] = mcp_calls
  evidence["parentSawReport"] = scout_parent_saw_report
  evidence["finalOutput"] = final_evidence

  expect(exit_is_zero(outcome) and result_present(outcome), "scout profile session failed",
    {exit: exit_evidence(outcome), stderr: head_chars(outcome.stderr, 800), evidence: evidence})?
  var profile_declares_shell = false
  for tool in fx_harness.as_list(offered_any) {
    if fx_harness.text_or(tool, "") == "shell" {
      profile_declares_shell = true
    }
  }
  expect(!profile_declares_shell, "checked-in scout profile declares shell", evidence)?
  expect(child_offered.len() > 0, "scout child session made no provider request", evidence)?
  expect(!shell_offered, "scout profile session was offered shell", evidence)?
  expect(!mcp_offered, "scout profile session was offered an MCP tool", evidence)?
  expect(child_results.len() == 2, "scout child attempts did not all return results", evidence)?
  var child_refused = true
  for text in child_results {
    if !(("Not executed" in text) or ("not available" in text) or ("denied" in text)) {
      child_refused = false
    }
  }
  expect(child_refused, "scout child shell attempts were not refused", evidence)?
  expect(!child_marker, "scout child ran a shell command", evidence)?
  expect(mcp_calls == 0, "scout child reached the MCP server", evidence)?
  expect(scout_parent_saw_report, "parent did not receive the scout report", evidence)?
  expect("PARENT_DONE" in final_output_text(outcome), "parent session did not finish after the scout report", evidence)?
  Ok(evidence)
}

proc check_cancellation_nested_tree(harness: fx_harness.Harness, commands: Commands) -> Result[Map[Any], Error] {
  cancel_step = 0
  cancel_command = commands.slow
  cancel_started_at = 0
  cancel_deadline = 0
  cancel_ready_at = null
  cancel_recorded_pids = null
  cancel_snapshot = {}
  var permission = base_permission()
  var bash: Map[Any] = {}
  bash[commands.slow] = "allow"
  permission["bash"] = bash
  permission["toolbox"] = "deny"
  permission["read"] = "deny"
  permission["edit"] = "deny"
  let outcome = fx_harness.run_session(harness,
    prompt: "Run the nested slow shell command.",
    next: next_cancel, settings: permission_settings(permission), setup: setup_cancel_tree,
    timeout_ms: 30000, retain_group: true, on_spawn: on_spawn_cancel)?
  defer { fx_harness.cleanup_group(outcome.pid) }
  let survivors = wait_for_dead(cancel_snapshot)?
  let current = fx_harness.now_ms()?
  let ready_at = cancel_ready_at ?? current
  let elapsed = current - ready_at
  let remaining = if elapsed >= 1000 { 0 } else { 1000 - elapsed }
  if remaining > 0 {
    time.sleep(time.millis(remaining))?
  }
  let late_path = outcome.workspace / "after-cancel"
  let late_write = late_path.exists() ?? false
  var pids_ok = false
  if let value = cancel_recorded_pids {
    pids_ok = value.root > 0 and value.child > 0 and value.grandchild > 0
  }
  var pids_evidence: Any = null
  if let pids = cancel_recorded_pids {
    pids_evidence = pids
  }
  let final_evidence: Any = final_output_any(outcome)
  var evidence: Map[Any] = {}
  evidence["command"] = commands.slow
  evidence["signal"] = "SIGINT sent to FX pid only"
  evidence["exit"] = exit_evidence(outcome)
  evidence["timedOut"] = outcome.timedOut
  evidence["recordedPids"] = pids_evidence
  evidence["treeSnapshotCount"] = cancel_snapshot.keys().len()
  evidence["survivors"] = survivors
  evidence["lateWrite"] = late_write
  evidence["requests"] = outcome.requests.len()
  evidence["finalOutput"] = final_evidence

  expect(!outcome.timedOut, "FX did not exit after SIGINT", evidence)?
  expect(pids_ok, "nested tree did not record its pids", evidence)?
  expect(cancel_snapshot.keys().len() >= 3, "pid tree snapshot had fewer than three processes", evidence)?
  expect(survivors.len() == 0, "orphan processes survived cancellation", evidence)?
  expect(!late_write, "a canceled process wrote its late file", evidence)?
  let interrupted = (exit_signal_value(outcome) == "SIGINT") or (exit_code_value(outcome) == 130) or
    exit_is_nonzero_or_null(outcome) or result_interrupted(outcome)
  expect(interrupted, "FX did not report interruption after SIGINT", evidence)?
  Ok(evidence)
}

proc check_resume_composed(harness: fx_harness.Harness, commands: Commands) -> Result[Map[Any], Error] {
  var permission = base_permission()
  var bash: Map[Any] = {}
  bash[commands.data] = "allow"
  bash[commands.echo] = "allow"
  permission["bash"] = bash
  let settings = permission_settings(permission)
  step_index = 0
  step_command = commands.data
  reply_style = "json_line"
  let first = fx_harness.run_session(harness,
    prompt: "First composed call: filter fixture rows with fx mcp call and jaq.",
    next: next_shell_then, settings: settings)?
  let session_id_any = result_session_id(first)
  var resume_value: Str? = null
  if session_id_any is Str {
    let text = fx_harness.text_or(session_id_any, "")
    if text != "" {
      resume_value = text
    }
  }
  step_index = 0
  step_command = commands.echo
  reply_style = "resume_line"
  let second = fx_harness.run_session(harness,
    prompt: "Second composed call after resume: echo through fx mcp call.",
    next: next_shell_then, settings: settings, reuse_dir: first.dir, resume: resume_value)?
  let second_first = if second.requests.len() > 0 { fx_harness.as_map(second.requests[0]) } else { empty_map() }
  let history_text = messages_joined(second_first)
  let call_names = mcp_call_names(second)
  let first_id_evidence: Any = result_session_id(first)
  let resumed_id_evidence: Any = result_session_id(second)
  let first_final: Any = final_output_any(first)
  let second_final: Any = final_output_any(second)
  var evidence: Map[Any] = {}
  evidence["firstSessionId"] = first_id_evidence
  evidence["resumedSessionId"] = resumed_id_evidence
  evidence["firstFinalOutput"] = first_final
  evidence["secondFinalOutput"] = second_final
  evidence["secondRequests"] = second.requests.len()
  evidence["historyHasPriorPrompt"] = "First composed call" in history_text
  evidence["historyHasComposedResult"] = ("kept" in history_text) and ("total" in history_text)
  evidence["serverCallNames"] = call_names
  evidence["secondExit"] = exit_evidence(second)
  evidence["firstExit"] = exit_evidence(first)

  expect(exit_is_zero(first) and result_present(first), "first composed session failed",
    {exit: exit_evidence(first), stderr: head_chars(first.stderr, 500), evidence: evidence})?
  let session_ok = match session_id_any {
    value is Str => fx_harness.text_or(value, "").count_chars() > 0
    else => false
  }
  expect(session_ok, "first session returned no session_id", evidence)?
  expect(exit_is_zero(second) and result_present(second), "resumed session failed",
    {exit: exit_evidence(second), stderr: head_chars(second.stderr, 500), evidence: evidence})?
  let same_id = match [result_session_id(first), result_session_id(second)] {
    [value is Str, second_value is Str] => fx_harness.text_or(value, "") == fx_harness.text_or(second_value, "")
    else => false
  }
  expect(same_id, "resumed session did not keep its identity", evidence)?
  expect(second.requests.len() == 2, "resumed composed call did not finish in one tool round trip plus final", evidence)?
  expect("First composed call" in history_text, "resumed provider request lost the prior prompt", evidence)?
  expect(("kept" in history_text) and ("total" in history_text), "resumed provider request lost the prior composed result", evidence)?
  expect("resume-ok" in final_output_text(second), "resumed session did not return the echo result", evidence)?
  let data_index = list_index(call_names, "data")
  let echo_index = list_index(call_names, "echo")
  expect(("data" in call_names) and ("echo" in call_names) and data_index < echo_index, "MCP server call order was not data then echo", evidence)?
  Ok(evidence)
}

proc script_repo_root() -> Result[Path, Error] {
  guard let file = module.path() else { return Err(fail("fx_checks.xsh has no module path")) }
  let code_mode = file.parent()
  let tools = code_mode.parent()
  Ok(tools.parent())
}

proc build_commands(binary: Str, root: Path) -> Commands {
  let capture = f"{root}/tools/code-mode/capture"
  let data = "\"" + binary + "\" mcp call mcp_fixture_data '{\"rows\":50,\"pad\":100}' | jaq -c '{total, kept: [.items[] | select(.keep)] | length}'"
  let xsh = "\"" + capture + "\" sh work_report.sh | jaq -c '{exit_code, total: (.stdout | fromjson | .total), kept: (.stdout | fromjson | .items | map(select(.keep)) | length)}'"
  let deny = "\"" + binary + "\" mcp call mcp_fixture_touch '{\"path\":\"touched.marker\"}'"
  let echo = "\"" + binary + "\" mcp call mcp_fixture_echo '{\"text\":\"resume-ok\"}'"
  let slow = "\"/bin/sh\" slow_tree.sh | cat"
  Commands(data: data, xsh: xsh, deny: deny, echo: echo, slow: slow)
}

proc run_checks(harness: fx_harness.Harness, commands: Commands, root: Path) -> Result[Map[Any], Error] {
  var checks: Map[Any] = {}
  var failed: List[Str] = []
  for id in CHECK_ORDER {
    let outcome: Result[Map[Any], Error] = match id {
      "toolbox-discovery" => check_toolbox_discovery(harness)
      "shell-mcp-filter" => check_shell_mcp_filter(harness, commands)
      "xsh-cli-composition" => check_xsh_cli_composition(harness, commands)
      "nested-permission-direct" => check_nested_permission(harness, commands, "direct-denied")
      "nested-permission-toolbox-hidden" => check_nested_permission(harness, commands, "toolbox-hidden")
      "scout-no-shell" => check_scout_no_shell(harness, root)
      "cancellation-nested-tree" => check_cancellation_nested_tree(harness, commands)
      "session-resume-composed" => check_resume_composed(harness, commands)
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
    eprint "usage: fx_checks.xsh FX_BINARY [REPO_ROOT]"
    return Ok(2)
  }
  let binary = args[0]
  let root = if args.len() > 1 { Path(args[1]) } else { script_repo_root()? }
  let fx_info = fx_harness.verify_fx_binary(binary)?
  fx_harness.listen_signals()?
  let scratch_text = env.get("TMPDIR") ?? "/tmp"
  let scratch_base = path.absolute(Path(scratch_text))?
  let harness = fx_harness.create_fx_harness(fx_info.binary, scratch_base)?
  defer { let _ = fx_harness.close_harness(harness) }
  let commands = build_commands(fx_info.binary, root)
  let result = run_checks(harness, commands, root)?

  var fx_report: Map[Any] = {}
  fx_report["binary"] = fx_info.binary
  fx_report["sha256"] = fx_info.sha256
  fx_report["version"] = fx_info.version
  fx_report["tag"] = fx_info.tag
  fx_report["source_revision"] = fx_info.source_revision
  fx_report["target"] = fx_info.target

  var report: Map[Any] = {}
  report["ok"] = result["passed"]
  report["mode"] = "deterministic-loopback"
  report["live"] = false
  report["fx"] = fx_report
  report["node"] = null
  report["platform"] = fx_info.target
  report["checks"] = result["checks"]
  report["summary"] = result["summary"]
  print (json.encode(report)?)
  if result["passed"] == true { Ok(0) } else { Ok(1) }
}

match run_main() {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"fx_checks: {failure.message}"
    exit 1
  }
}
