##! The usr-native pi-goal mapping on XFX: the `agent-goal` stdio MCP tools, the goal Stop hook and the
##! pinned `xfx ask` recipe over a scripted loopback provider. XFX_REAL_ARTIFACT=ARCHIVE adds the persisted
##! `xfx ask --json` goal-continuation case against the pinned release.

use bridge_checkout
use xsh_test

type Upstream = {handle: ProcessHandle, port: Int, requests: Path}

const CASES = ["a-pi-goal-mapping-follows-the-recipe"]
const REAL_CASE = "a-real-xfx-goal-continuation"
const PROVIDER = "opencode-go"
const MODEL = "deepseek-v4.1-flash"
const RULE = r"""#!/bin/sh
case "$(cat)" in *rule-denied*) printf '%s' '{"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"fixture rule"}}' ;; esac
"""
const EXTRA_DROPS = ["VERCEL_TOKEN_PASS_API_KEY", "OPENCODE_API_KEY", "OPENROUTER_API_KEY", "USR_CONTRIBUTOR_MODE", "AI_GATEWAY_API_KEY", "OPENAI_API_KEY",
  "FX_OPENCODE_SESSION", "XFX_BROKER_KEY", "XFX_STATE_HOME"]
const GOAL_PROFILE = r"""use policy_data as data
use xfx_profiles
use json

proc main() -> Result[Int, Error] {
  let home = fp"{args[0]}"
  let port = args[1]
  let endpoint = f"http://127.0.0.1:{port}/v1"
  let original = json.decode(xfx_profiles.settings(data.pins(), "worker")?)?
  let settings = json.set(original, ["providers", "opencode-go", "base_url"], endpoint)?
  fp"{home}/settings.json".write(json.encode(settings, pretty: true)? + "\n", mode: 0o600)?
  fp"{home}/hooks.json".write(xfx_profiles.hooks_json()?, mode: 0o600)?
  fp"{home}/hooks-trust.json".write(xfx_profiles.hooks_trust(home)?, mode: 0o600)?
  fp"{home}/mcp.json".write(xfx_profiles.mcp_json()?, mode: 0o600)?
  Ok(0)
}

match main() {
  Ok(code) => exit code
  Err(failure) => { eprint f"{failure.message}"; exit 1 }
}
"""
const UPSTREAM = r"""error UpstreamError = Failed(message: Str)

proc fail(message: Str) -> Error {
  UpstreamError.Failed(message)
}

proc read_request(conn: TcpConnection) -> Result[Map[Any], Error] {
  var raw = b""
  var head_end = -1
  while head_end < 0 {
    let part = match conn.recv(65536, timeout: 10s) {
      Ok(data) => data
      Err(failure) => { return Err(fail(failure.message)) }
    }
    if part.is_empty() { return Err(fail("peer closed")) }
    raw = bytes.concat([raw, part])
    let hits = regex.find_bytes("\\r\\n\\r\\n", raw)?
    if !hits.is_empty() { head_end = hits[0].start }
  }
  let head = raw[..head_end].utf8()?
  let lines = head.split("\r\n")
  var method = ""
  var path = ""
  if lines.len() > 0 {
    let first = lines[0].split(" ")
    if first.len() > 0 { method = first[0] }
    if first.len() > 1 { path = first[1] }
  }
  var headers: List[Any] = []
  var length = 0
  for index in range(1, lines.len()) {
    let line = lines[index]
    guard let colon = line.find(":") else { continue }
    let name = line[..colon]
    let value = line[colon + 1..].trim()
    headers += [{name: name, value: value}]
    if name.lower() == "content-length" { length = value.parse_int() ?? 0 }
  }
  var body = raw[head_end + 4..]
  while body.len() < length {
    let part = match conn.recv(65536, timeout: 10s) {
      Ok(data) => data
      Err(failure) => { return Err(fail(failure.message)) }
    }
    if part.is_empty() { return Err(fail("peer closed in body")) }
    body = bytes.concat([body, part])
  }
  Ok({method: method, path: path, headers: headers, body: body.slice(0, length).decode_lossy()})
}

proc respond(conn: TcpConnection, status: Int, reason: Str, content_type: Str, body: Str) -> Result[Unit, Error] {
  let data = bytes.from_text(body)
  let head = f"HTTP/1.1 {status} {reason}\r\nContent-Type: {content_type}\r\nContent-Length: {data.len()}\r\nConnection: close\r\n\r\n"
  conn.send(bytes.concat([bytes.from_text(head), data]), timeout: 10s)?
  conn.close()?
  Ok()
}

proc goal_text(conn: TcpConnection, text: Str, inputs: Int, outputs: Int) -> Result[Unit, Error] {
  let chunk = json.encode({id: "goal", object: "chat.completion.chunk", created: 1, model: "deepseek-v4.1-flash",
                           choices: [{index: 0, delta: {role: "assistant", content: text}, finish_reason: "stop"}],
                           usage: {prompt_tokens: inputs, completion_tokens: outputs, total_tokens: inputs + outputs}})?
  respond(conn, 200, "OK", "text/event-stream", "data: " + chunk + "\n\ndata: [DONE]\n\n")
}

proc goal_tool(conn: TcpConnection, call_id: Str, name: Str, arguments: Str, inputs: Int, outputs: Int) -> Result[Unit, Error] {
  let chunk = json.encode({id: "goal", object: "chat.completion.chunk", created: 1, model: "deepseek-v4.1-flash",
                           choices: [{index: 0, delta: {role: "assistant", tool_calls: [{index: 0, id: call_id, type: "function", function: {name: name, arguments: arguments}}]},
                                       finish_reason: "tool_calls"}],
                           usage: {prompt_tokens: inputs, completion_tokens: outputs, total_tokens: inputs + outputs}})?
  respond(conn, 200, "OK", "text/event-stream", "data: " + chunk + "\n\ndata: [DONE]\n\n")
}

proc serve() -> Result[Unit, Error] {
  let mode = args[0]
  let port_file = fp"{args[1]}"
  let requests = fp"{args[2]}"
  var goal_count = 0
  let listener = net.listen("127.0.0.1", 0)?
  port_file.write(f"{listener.port}\n")?
  loop {
    let conn = listener.accept()?
    let request = match read_request(conn) {
      Ok(found) => found
      Err(_) => { let _ = conn.close(); continue }
    }
    let existing = requests.read_text() ?? ""
    requests.write(existing + json.encode(request)? + "\n")?
    if mode == "goal" {
      goal_count += 1
      let scenario = ((requests.parent() / "goal-scenario").read_text() ?? "").trim()
      var handled = false
      if scenario == "complete" {
        if goal_count == 1 { handled = true; goal_tool(conn, "call_create", "mcp_goal_create_goal", "{\"objective\":\"PROOF goal objective\",\"tokenBudget\":1000}", 10, 5)? }
        if goal_count == 2 { handled = true; goal_text(conn, "progress", 5, 2)? }
        if goal_count == 3 { handled = true; goal_tool(conn, "call_complete", "mcp_goal_update_goal", "{\"status\":\"complete\"}", 4, 1)? }
        if goal_count == 4 { handled = true; goal_text(conn, "done", 3, 1)? }
      }
      if scenario == "budget" {
        if goal_count == 1 { handled = true; goal_tool(conn, "call_budget", "mcp_goal_create_goal", "{\"objective\":\"PROOF budget goal\",\"tokenBudget\":10}", 8, 4)? }
        if goal_count == 2 { handled = true; goal_text(conn, "stopping", 4, 2)? }
      }
      if scenario == "twice" {
        if goal_count == 1 { handled = true; goal_tool(conn, "call_twice", "mcp_goal_create_goal", "{\"objective\":\"PROOF twice goal\",\"tokenBudget\":100}", 8, 2)? }
        if goal_count == 2 { handled = true; goal_text(conn, "first stop", 3, 2)? }
        if goal_count == 3 { handled = true; goal_text(conn, "second stop", 2, 2)? }
        if goal_count == 4 { handled = true; goal_tool(conn, "call_twice_complete", "mcp_goal_update_goal", "{\"status\":\"complete\"}", 1, 1)? }
        if goal_count == 5 { handled = true; goal_text(conn, "done", 1, 0)? }
      }
      if !handled { respond(conn, 404, "Not Found", "text/plain", "unexpected goal request\n")? }
    } else {
      respond(conn, 404, "Not Found", "text/plain", "unknown mode\n")?
    }
  }
  Ok()
}

match serve() {
  Ok(_) => {}
  Err(failure) => { eprint f"xfx-upstream: {failure.message}"; exit 1 }
}
"""

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

proc at(value: Any, place: List[Any]) -> Str {
  let found = json.get(value, place, null)
  if found is Str { found } else if found == null { "" } else { json.encode(found) ?? "" }
}

proc stop_upstream(upstream: Upstream) {
  let _ = upstream.handle.cancel(signal: "TERM", kill_after: 2s)
}

proc start_upstream(root: Path, mode: Str) -> Result[Upstream, Error] {
  let port_file = root / f"upstream-{mode}.port"
  let requests = root / f"upstream-{mode}.requests"
  let out = root / f"upstream-{mode}.out"
  let err = root / f"upstream-{mode}.err"
  let exe = applet.current_exe()?
  let argv = [exe.display(), f"{temp}/upstream.xsh", mode, port_file.display(), requests.display()]
  let handle = spawn process.command_argv(argv[0], argv, cwd: root, stdin: p"/dev/null", stdout: out, stderr: err)?
  for _ in range(500) {
    let content = port_file.read_text() ?? ""
    if content.trim() != "" {
      let port = content.trim().parse_int()?
      return Ok(Upstream(handle:, port:, requests:))
    }
    if let _ = process.wait_timeout([handle], 0ms)? {
      return Err(xsh_test.TestError.Failed(f"the upstream server exited: {err.read_text() ?? ""}"))
    }
    time.sleep(10ms)?
  }
  Err(xsh_test.TestError.Failed("the upstream server did not start"))
}

proc requests_of(upstream: Upstream) -> Result[List[Any], Error] {
  let text = upstream.requests.read_text() ?? ""
  if text.trim() == "" { return Ok([]) }
  Ok([json.decode(line)? for line in text.split("\n") if line.trim() != ""])
}

proc goal_cli(goal: Path, argv: List[Str], home: Path, input: Str = "") -> Result[xsh_test.Run, Error] {
  xsh_test.exec([goal.display(), @argv], source, overlay: {FX_HOME: home.display()}, input: input, limit: 120s)
}

proc goal_stop(total: Int, active: Bool) -> Str {
  let flag = if active { "true" } else { "false" }
  f"{{\"hook_event_name\":\"Stop\",\"stop_hook_active\":{flag},\"last_assistant_message\":\"done\",\"usage\":{{\"input_tokens\":{total},\"output_tokens\":0,\"total_tokens\":{total}}},\"cwd\":\"/tmp\",\"session_id\":\"s1\"}}"
}

proc goal_reply_id(responses: List[Any], wanted: Int) -> Any {
  for response in responses {
    if json.get(response, ["id"], null) == wanted { return response }
  }
  null
}

proc goal_tool_json(reply: Any) -> Result[Any, Error] {
  let text = json.get(reply, ["result", "content", 0, "text"], "").require(Str)?
  json.decode(text)
}

proc request_body(request: Any) -> Result[Any, Error] {
  json.decode(json.get(request, ["body"], "").require(Str)?)
}

proc body_text(request: Any) -> Result[Str, Error] {
  json.get(request, ["body"], "").require(Str)
}

proc occurrences(text: Str, needle: Str) -> Int {
  text.split(needle).len() - 1
}

proc pi_goal_mapping() -> Result[Unit, Error] {
  let root = temp / "goal-offline"
  root.mkdir(parents: true)?
  let goal = source / "dotfiles/base/.local/bin/agent-goal"
  let empty = root / "empty-home"
  let absent = goal_cli(goal, ["hook"], empty, goal_stop(30, false))?
  xsh_test.same_int(f"absent goal exit ({absent.err})", absent.code, 0)?
  xsh_test.same("absent goal output", absent.out, "")?
  xsh_test.expect(!((empty / "goal.json").exists() ?? false), "an absent goal created a record")?

  let home = root / "mcp-home"
  home.mkdir()?
  home.chmod(0o700)?
  let none: Map[Any] = {}
  let calls: List[Any] = [
    {jsonrpc: "2.0", id: 1, method: "initialize", params: {protocolVersion: "2025-11-25", capabilities: none, clientInfo: {name: "fixture", version: "1"}}},
    {jsonrpc: "2.0", method: "notifications/initialized"},
    {jsonrpc: "2.0", id: 2, method: "tools/list", params: none},
    {jsonrpc: "2.0", id: 3, method: "tools/call", params: {name: "get_goal", arguments: none}},
    {jsonrpc: "2.0", id: 4, method: "tools/call", params: {name: "create_goal", arguments: {objective: "  fixture goal  ", tokenBudget: 100}}},
    {jsonrpc: "2.0", id: 5, method: "tools/call", params: {name: "get_goal", arguments: none}},
    {jsonrpc: "2.0", id: 6, method: "tools/call", params: {name: "create_goal", arguments: {objective: ""}}},
    {jsonrpc: "2.0", id: 7, method: "tools/call", params: {name: "create_goal", arguments: {objective: "x", tokenBudget: 0}}},
    {jsonrpc: "2.0", id: 8, method: "tools/call", params: {name: "create_goal", arguments: {objective: "x", extra: 1}}},
    {jsonrpc: "2.0", id: 9, method: "tools/call", params: {name: "update_goal", arguments: {status: "paused"}}},
    {jsonrpc: "2.0", id: 10, method: "tools/call", params: {name: "update_goal", arguments: {status: "complete"}}},
    {jsonrpc: "2.0", id: 11, method: "tools/call", params: {name: "get_goal", arguments: none}},
    {jsonrpc: "2.0", id: 12, method: "tools/call", params: {name: "missing_tool", arguments: none}},
  ]
  let input = [json.encode(call)? for call in calls].join("\n") + "\n"
  let mcp = goal_cli(goal, ["mcp"], home, input)?
  xsh_test.same_int(f"goal mcp exit ({mcp.err})", mcp.code, 0)?
  let responses = [json.decode(line)? for line in mcp.out.split("\n") if line.trim() != ""]
  xsh_test.same_int("goal mcp responses", responses.len(), 12)?
  let init = goal_reply_id(responses, 1)
  xsh_test.same("goal protocol", at(init, ["result", "protocolVersion"]), "2025-11-25")?
  xsh_test.same("goal server", at(init, ["result", "serverInfo", "name"]), "agent-goal")?
  xsh_test.same("goal capabilities", json.encode(json.get(init, ["result", "capabilities"], null))?, "{\"tools\":{}}")?
  let list = goal_reply_id(responses, 2)
  let tools = json.get(list, ["result", "tools"], []).require(List[Any])?
  xsh_test.same_int("goal tool count", tools.len(), 3)?
  xsh_test.same("goal tool names", [at(tool, ["name"]) for tool in tools].join(" "), "create_goal get_goal update_goal")?
  let create_properties = json.get(tools[0], ["inputSchema", "properties"], none).require(Map[Any])?
  xsh_test.expect("objective" in create_properties and "tokenBudget" in create_properties, "create_goal schema properties")?
  xsh_test.same("goal create required", json.encode(json.get(tools[0], ["inputSchema", "required"], null))?, "[\"objective\"]")?
  xsh_test.same("goal update enum", json.encode(json.get(tools[2], ["inputSchema", "properties", "status", "enum"], null))?, "[\"complete\"]")?
  let before = goal_tool_json(goal_reply_id(responses, 3))?
  xsh_test.expect(json.get(before, ["goal"], "missing") == null, "get_goal before creation was not null")?
  let created = goal_tool_json(goal_reply_id(responses, 4))?
  xsh_test.same("goal objective", at(created, ["goal", "objective"]), "fixture goal")?
  xsh_test.same("goal status", at(created, ["goal", "status"]), "active")?
  xsh_test.same("goal budget", at(created, ["goal", "token_budget"]), "100")?
  xsh_test.same("goal remaining", at(created, ["remainingTokens"]), "100")?
  let record = json.read(home / "goal.json")?
  xsh_test.same("goal record objective", at(record, ["objective"]), "fixture goal")?
  xsh_test.same("goal record usage", at(record, ["tokens_used"]), "0")?
  xsh_test.same_int("goal record mode", fs.stat(home / "goal.json", follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  xsh_test.same_int("goal home mode", fs.stat(home, follow_symlinks: false)?.mode.bit_and(0o777), 0o700)?
  let fetched = goal_tool_json(goal_reply_id(responses, 5))?
  xsh_test.same("goal fetched status", at(fetched, ["goal", "status"]), "active")?
  let error_cases: List[Any] = [
    {id: 6, text: "objective is required."},
    {id: 7, text: "tokenBudget must be a positive number when provided."},
    {id: 8, text: "unknown argument: extra"},
    {id: 9, text: "update_goal only accepts status=complete."},
  ]
  for item in error_cases {
    let fields = item.require(Map[Any])?
    let wanted = (fields.get("id") ?? null).require(Int)?
    let reply = goal_reply_id(responses, wanted)
    let text = at(reply, ["result", "content", 0, "text"])
    xsh_test.has(f"goal tool error {wanted}", text, (fields.get("text") ?? null).require(Str)?)?
    xsh_test.expect(json.get(reply, ["result", "isError"], false) == true, f"goal tool error flag {wanted}")?
  }
  xsh_test.same("goal unknown tool", at(goal_reply_id(responses, 12), ["error", "code"]), "-32602")?
  let completed = goal_tool_json(goal_reply_id(responses, 10))?
  xsh_test.same("goal complete status", at(completed, ["goal", "status"]), "complete")?
  let after = goal_tool_json(goal_reply_id(responses, 11))?
  xsh_test.same("goal stored complete", at(after, ["goal", "status"]), "complete")?

  let hook_home = root / "hook-home"
  hook_home.mkdir()?
  hook_home.chmod(0o700)?
  let seed = json.encode({jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: "create_goal", arguments: {objective: "fixture objective", tokenBudget: 100}}})? + "\n"
  let seeded = goal_cli(goal, ["mcp"], hook_home, seed)?
  xsh_test.same_int(f"goal seed exit ({seeded.err})", seeded.code, 0)?
  let first = goal_cli(goal, ["hook"], hook_home, goal_stop(30, false))?
  xsh_test.same_int(f"goal first stop exit ({first.err})", first.code, 0)?
  let first_reply = json.decode(first.out.trim())?
  xsh_test.same("goal first decision", at(first_reply, ["decision"]), "block")?
  xsh_test.has("goal first reason", at(first_reply, ["reason"]), "Continue pursuing the goal: fixture objective.")?
  xsh_test.has("goal first tokens", at(first_reply, ["reason"]), "Tokens used: 30")?
  xsh_test.has("goal first remaining", at(first_reply, ["reason"]), "tokens remaining 70")?
  let first_record = json.read(hook_home / "goal.json")?
  xsh_test.same("goal first used", at(first_record, ["tokens_used"]), "30")?
  xsh_test.same("goal first accounted", at(first_record, ["accounted_total"]), "30")?
  let second = goal_cli(goal, ["hook"], hook_home, goal_stop(45, true))?
  xsh_test.same_int(f"goal second stop exit ({second.err})", second.code, 0)?
  xsh_test.has("goal second reason", at(json.decode(second.out.trim())?, ["reason"]), "Tokens used: 45")?
  let second_record = json.read(hook_home / "goal.json")?
  xsh_test.same("goal second used", at(second_record, ["tokens_used"]), "45")?
  xsh_test.same("goal second accounted", at(second_record, ["accounted_total"]), "45")?
  (hook_home / "goal.json").write(json.encode({objective: "fixture objective", status: "active", token_budget: 100, tokens_used: 10, accounted_total: 40}, pretty: true)? + "\n")?
  (hook_home / "goal.json").chmod(0o600)?
  let fresh = goal_cli(goal, ["hook"], hook_home, goal_stop(25, false))?
  xsh_test.has("goal fresh reason", at(json.decode(fresh.out.trim())?, ["reason"]), "Tokens used: 35")?
  let fresh_record = json.read(hook_home / "goal.json")?
  xsh_test.same("goal fresh used", at(fresh_record, ["tokens_used"]), "35")?
  xsh_test.same("goal fresh accounted", at(fresh_record, ["accounted_total"]), "25")?

  let budget_home = root / "budget-home"
  budget_home.mkdir()?
  budget_home.chmod(0o700)?
  let budget_seed = json.encode({jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: "create_goal", arguments: {objective: "budget objective", tokenBudget: 20}}})? + "\n"
  let budget_seeded = goal_cli(goal, ["mcp"], budget_home, budget_seed)?
  xsh_test.same_int(f"goal budget seed exit ({budget_seeded.err})", budget_seeded.code, 0)?
  let exhausted = goal_cli(goal, ["hook"], budget_home, goal_stop(25, false))?
  xsh_test.same_int(f"goal budget exit ({exhausted.err})", exhausted.code, 0)?
  xsh_test.same("goal budget output", exhausted.out, "")?
  let budget_record = json.read(budget_home / "goal.json")?
  xsh_test.same("goal budget status", at(budget_record, ["status"]), "budget_limited")?
  xsh_test.same("goal budget used", at(budget_record, ["tokens_used"]), "25")?
  xsh_test.same("goal budget accounted", at(budget_record, ["accounted_total"]), "25")?
  let after_limit = goal_cli(goal, ["hook"], budget_home, goal_stop(30, false))?
  xsh_test.same("goal limited output", after_limit.out, "")?
  xsh_test.same("goal limited used", at(json.read(budget_home / "goal.json")?, ["tokens_used"]), "25")?

  let owner_home = root / "owner-home"
  owner_home.mkdir()?
  owner_home.chmod(0o700)?
  let owner_seed = json.encode({jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: "create_goal", arguments: {objective: "owner objective", tokenBudget: 100}}})? + "\n"
  let owner_seeded = goal_cli(goal, ["mcp"], owner_home, owner_seed)?
  xsh_test.same_int(f"goal owner seed exit ({owner_seeded.err})", owner_seeded.code, 0)?
  let paused = goal_cli(goal, ["pause"], owner_home)?
  xsh_test.same_int(f"goal pause exit ({paused.err})", paused.code, 0)?
  xsh_test.same("goal paused status", at(json.decode(paused.out)?, ["status"]), "paused")?
  let paused_stop = goal_cli(goal, ["hook"], owner_home, goal_stop(10, false))?
  xsh_test.same("goal paused output", paused_stop.out, "")?
  xsh_test.same("goal paused used", at(json.read(owner_home / "goal.json")?, ["tokens_used"]), "0")?
  let resumed = goal_cli(goal, ["resume"], owner_home)?
  xsh_test.same_int(f"goal resume exit ({resumed.err})", resumed.code, 0)?
  xsh_test.same("goal resumed status", at(json.decode(resumed.out)?, ["status"]), "active")?
  let resumed_stop = goal_cli(goal, ["hook"], owner_home, goal_stop(10, false))?
  xsh_test.same("goal resumed decision", at(json.decode(resumed_stop.out.trim())?, ["decision"]), "block")?
  let status = goal_cli(goal, ["status"], owner_home)?
  xsh_test.same("goal status used", at(json.decode(status.out)?, ["tokens_used"]), "10")?
  let cleared = goal_cli(goal, ["clear"], owner_home)?
  xsh_test.same_int(f"goal clear exit ({cleared.err})", cleared.code, 0)?
  xsh_test.expect(!((owner_home / "goal.json").exists() ?? false), "clear kept the goal record")?
  let cleared_again = goal_cli(goal, ["clear"], owner_home)?
  xsh_test.same_int(f"goal clear repeat exit ({cleared_again.err})", cleared_again.code, 0)?

  let bad_home = root / "bad-home"
  bad_home.mkdir()?
  bad_home.chmod(0o700)?
  (bad_home / "goal.json").write("{\n")?
  (bad_home / "goal.json").chmod(0o600)?
  let corrupt = goal_cli(goal, ["hook"], bad_home, goal_stop(1, false))?
  xsh_test.same_int("goal corrupt exit", corrupt.code, 1)?
  xsh_test.same("goal corrupt output", corrupt.out, "")?
  xsh_test.has("goal corrupt error", corrupt.err, "goal record is not JSON")?
  (bad_home / "goal.json").write(json.encode({objective: "x", status: "active", token_budget: 0, tokens_used: 0, accounted_total: 0})?)?
  (bad_home / "goal.json").chmod(0o644)?
  let unsafe = goal_cli(goal, ["hook"], bad_home, goal_stop(1, false))?
  xsh_test.same_int("goal unsafe exit", unsafe.code, 1)?
  xsh_test.same("goal unsafe output", unsafe.out, "")?
  xsh_test.has("goal unsafe error", unsafe.err, "unsafe goal record")?
  Ok()
}

proc goal_profile(home: Path, port: Int, root: Path) -> Result[Unit, Error] {
  let helper = root / "goal-profile.xsh"
  helper.write(GOAL_PROFILE)?
  let ran = xsh_test.exec([applet.current_exe()?.display(), helper.display(), home.display(), f"{port}"], root,
                          overlay: {XSH_MODULE_PATH: f"{source}/tools/policy"}, limit: 120s)?
  xsh_test.same_int(f"goal profile: {ran.err}", ran.code, 0)?
  Ok()
}

proc profile_launchers(root: Path, mail_url: Str) -> Result[Unit, Error] {
  let cache = env.get("SYNC_XSH_CACHE") ?? f"{env.get("XDG_CACHE_HOME") ?? f"{env.get("HOME")?}/.cache"}/usr-xsh"
  let bin_dir = root / ".local/bin"
  let goal = source / "dotfiles/base/.local/bin/agent-goal"
  let mail = source / "dotfiles/base/.local/bin/agent-mail"
  xsh_test.write_exec(bin_dir / "agent-goal", "#!/bin/sh\nset -eu\nexport SYNC_XSH_CACHE='" + cache + "'\nexec '" + goal.display() + "' \"$@\"\n")?
  xsh_test.write_exec(bin_dir / "agent-mail", "#!/bin/sh\nset -eu\nexport SYNC_XSH_CACHE='" + cache + "'\nexport XDG_CONFIG_HOME='" + (root / ".config").display() + "'\nexport XDG_STATE_HOME='" + (root / ".local/state").display() + "'\nexport AGENT_MAIL_SESSION='fixture'\nexec '" + mail.display() + "' \"$@\"\n")?
  xsh_test.write_exec(bin_dir / "usr-hook", RULE)?
  let config = root / ".config/agent-mail"
  config.mkdir(parents: true)?
  config.chmod(0o700)
  (config / "host.json").write(json.encode({host: "host", token: "fixture-token", url: mail_url})? + "\n", mode: 0o600)?
  Ok(())
}

proc real_goal() -> Result[Unit, Error] {
  let given = env.get_or("XFX_REAL_ARTIFACT", "") ?? ""
  xsh_test.expect(given != "", "XFX_REAL_ARTIFACT is not set")?
  let artifact = fp"{given}".resolve()?
  let host = system.uname()?
  let machine = if host.machine in ["arm64", "aarch64"] { "arm64" } else { "x64" }
  let target = f"{host.sysname.lower()}-{machine}"
  let pin = json.read(source / "tools/sync/xfx.pin.json")?
  let digest = json.get(pin, ["assets", target, "sha256"], null).require(Str)?
  xsh_test.same("the artifact digest", hash.digest_file(artifact, "sha256")?.hex(), digest)?
  let payload = temp / "goal-payload"
  payload.mkdir(parents: true)?
  let extracted = xsh_test.exec(["tar", "-xJf", artifact.display(), "-C", payload.display()], temp, drop: bridge_checkout.MARKERS)?
  xsh_test.same_int(f"tar -xJf {artifact}: {extracted.err}", extracted.code, 0)?
  (payload / "xfx").chmod(0o755)?
  let xsh_cache = env.get("SYNC_XSH_CACHE") ?? f"{env.get("XDG_CACHE_HOME") ?? f"{env.get("HOME")?}/.cache"}/usr-xsh"
  for scenario in ["complete", "budget", "twice"] {
    let root = temp / f"goal-real-{scenario}"
    root.mkdir(parents: true)?
    (root / "work").mkdir()?
    (root / "tmp").mkdir()?
    (root / "goal-scenario").write(scenario)?
    let upstream = start_upstream(root, "goal")?
    defer { stop_upstream(upstream) }
    let home = root / "fx-home"
    home.mkdir()?
    home.chmod(0o700)?
    let home_root = root / "home"
    (home_root / ".local/bin").mkdir(parents: true)?
    profile_launchers(home_root, "http://127.0.0.1:1")?
    goal_profile(home, upstream.port, root)?
    let overlay: Map[Str] = {
      FX_HOME: home.display(), HOME: home_root.display(), TMPDIR: (root / "tmp").display(),
      PATH: f"{home_root}/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin", SYNC_XSH_CACHE: xsh_cache,
    }
    let dropped = [name for name in [@bridge_checkout.MARKERS, @EXTRA_DROPS]]
    let ran = xsh_test.exec([f"{payload}/xfx", "ask", "--provider", PROVIDER, "--model", MODEL, "--effort", "high", "--timeout", "300", "--json", "--", "pursue the fixture goal"],
                            root / "work", overlay: overlay, drop: dropped, limit: 320s)?
    xsh_test.same_int(f"goal {scenario} ask exit ({ran.err})", ran.code, 0)?
    let receipt = json.decode(ran.out.trim())?
    xsh_test.same(f"goal {scenario} receipt exit", at(receipt, ["exit_code"]), "0")?
    xsh_test.same_int(f"goal {scenario} session id", at(receipt, ["session_id"]).count_chars(), 32)?
    let requests = requests_of(upstream)?
    let expected_requests = if scenario == "budget" { 2 } else if scenario == "complete" { 4 } else { 5 }
    xsh_test.same_int(f"goal {scenario} requests", requests.len(), expected_requests)?
    let first_body = request_body(requests[0])?
    let offered = [at(tool, ["function", "name"]) for tool in json.get(first_body, ["tools"], []).require(List[Any])?]
    for name in ["mcp_goal_create_goal", "mcp_goal_get_goal", "mcp_goal_update_goal"] {
      xsh_test.expect(name in offered, f"goal {scenario}: {name} missing from tools {offered.join(" ")}")?
    }
    let record = json.read(home / "goal.json")?
    let bodies = [body_text(request)? for request in requests]
    if scenario == "complete" {
      xsh_test.same("goal complete output", at(receipt, ["output"]), "done")?
      xsh_test.has("goal complete first tool", bodies[0], "mcp_goal_create_goal")?
      xsh_test.has("goal complete tool result", bodies[1], "PROOF goal objective")?
      xsh_test.has("goal complete continuation", bodies[2], "[Stop hook: Continue pursuing the goal: PROOF goal objective.")?
      xsh_test.has("goal complete continuation tokens", bodies[2], "Tokens used: 22")?
      xsh_test.has("goal complete update", bodies[3], "mcp_goal_update_goal")?
      let final_body = request_body(requests[3])?
      var last_tool_text = ""
      for message in json.get(final_body, ["messages"], []).require(List[Any])? {
        if at(message, ["role"]) == "tool" { last_tool_text = at(message, ["content"]) }
      }
      let last_tool = json.decode(last_tool_text)?
      xsh_test.same("goal complete tool result", at(last_tool, ["goal", "status"]), "complete")?
      xsh_test.same("goal complete record status", at(record, ["status"]), "complete")?
      xsh_test.same("goal complete record objective", at(record, ["objective"]), "PROOF goal objective")?
      xsh_test.same("goal complete record budget", at(record, ["token_budget"]), "1000")?
      xsh_test.same("goal complete record used", at(record, ["tokens_used"]), "22")?
      xsh_test.same("goal complete record accounted", at(record, ["accounted_total"]), "22")?
    } else if scenario == "budget" {
      xsh_test.same("goal budget output", at(receipt, ["output"]), "stopping")?
      xsh_test.has("goal budget first tool", bodies[0], "mcp_goal_create_goal")?
      xsh_test.same_int("goal budget no continuation", occurrences(bodies.join("\n"), "[Stop hook:"), 0)?
      xsh_test.same("goal budget record status", at(record, ["status"]), "budget_limited")?
      xsh_test.same("goal budget record budget", at(record, ["token_budget"]), "10")?
      xsh_test.same("goal budget record used", at(record, ["tokens_used"]), "18")?
      xsh_test.same("goal budget record accounted", at(record, ["accounted_total"]), "18")?
    } else {
      xsh_test.same("goal twice output", at(receipt, ["output"]), "done")?
      xsh_test.same_int("goal twice first continuation count", occurrences(bodies[1], "[Stop hook:"), 0)?
      xsh_test.same_int("goal twice first stop", occurrences(bodies[2], "[Stop hook:"), 1)?
      xsh_test.has("goal twice first tokens", bodies[2], "Tokens used: 15")?
      xsh_test.same_int("goal twice second stop", occurrences(bodies[3], "[Stop hook:"), 2)?
      xsh_test.has("goal twice second tokens", bodies[3], "Tokens used: 19")?
      xsh_test.has("goal twice update", bodies[4], "mcp_goal_update_goal")?
      xsh_test.same("goal twice record status", at(record, ["status"]), "complete")?
      xsh_test.same("goal twice record objective", at(record, ["objective"]), "PROOF twice goal")?
      xsh_test.same("goal twice record used", at(record, ["tokens_used"]), "19")?
      xsh_test.same("goal twice record accounted", at(record, ["accounted_total"]), "19")?
    }
    xsh_test.same_int(f"goal {scenario} record mode", fs.stat(home / "goal.json", follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  }
  Ok()
}

let real_requested = (env.get_or("XFX_REAL_ARTIFACT", "") ?? "") != ""
let cases = if args.len() > 0 { args } else { if real_requested { CASES + [REAL_CASE] } else { CASES } }
(temp / "upstream.xsh").write(UPSTREAM)?
var failures = 0
for name in cases {
  if name == REAL_CASE {
    if !xsh_test.report(name, real_goal()) { failures += 1 }
  } else if name == "a-pi-goal-mapping-follows-the-recipe" {
    if !xsh_test.report(name, pi_goal_mapping()) { failures += 1 }
  } else {
    if !xsh_test.report(name, Err(xsh_test.TestError.Failed(f"unknown case: {name}"))) { failures += 1 }
  }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
