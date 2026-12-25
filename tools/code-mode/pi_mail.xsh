##! Offline Pi Code Mode mail qualification: pi_mail.xsh RUNTIME ROOT. Agent-mail MCP tools compose inside scripts against a scratch loopback hub.

use sdk_host
use xsh_test

error Halt = Interrupted(signal: Str)

const PRELUDE = "const val = r => JSON.parse(r.content[0].text);\nconst report = value => text('RESULT ' + JSON.stringify(value));\n"
const HOST = "pcmhost"
const SELF = "pcmhost/pisession"
const OTHER = "pcmhost/other"
const SECOND = 1000000000
const MAIL_TOOLS = ["mcp__agent_mail__ask", "mcp__agent_mail__list", "mcp__agent_mail__pending", "mcp__agent_mail__reply", "mcp__agent_mail__send", "mcp__agent_mail__whoami"]

type Reply = {id: Int?, result: Any?, ms: Float?, error: Str?, event: Str?}
type Hook = {phase: Str, name: Str, parent: Str?, isError: Bool}
type Seen = {offered: List[Str], result: Str, reported: Any, exposures: Map[Any], hooks: List[Hook], catalog: Any, toolMessages: Int}
type Turn = {result: Any, events: List[Any], requests: List[Any]}
type Case = {code: Str, call: Str, inspectCatalog: Bool, mcp: Map[Any], tools: List[Str], omitTools: Bool}

proc fail(message: Str) -> Error {
  xsh_test.TestError.Failed(message)
}

proc get_any(table: Map[Any], key: Str) -> Any {
  match table.get(key) {
    Ok(value) => value
    Err(_) => null
  }
}

proc as_map(value: Any) -> Map[Any] {
  match value.require(Map[Any]) {
    Ok(table) => table
    Err(_) => {
      let empty: Map[Any] = {}
      empty
    }
  }
}

proc as_list(value: Any) -> List[Any] {
  match value.require(List[Any]) {
    Ok(items) => items
    Err(_) => {
      let empty: List[Any] = []
      empty
    }
  }
}

proc text_or(value: Any, fallback: Str) -> Str {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => fallback
  }
}

proc int_or(value: Any, fallback: Int) -> Int {
  match value.require(Int) {
    Ok(number) => number
    Err(_) => fallback
  }
}

proc bool_or(value: Any, fallback: Bool) -> Bool {
  match value.require(Bool) {
    Ok(flag) => flag
    Err(_) => fallback
  }
}

proc same_json(label: Str, got: Any, want: Any) -> Result[Unit, Error] {
  xsh_test.same(label, json.encode(got)?, json.encode(want)?)
}

proc head_chars(text: Str, count: Int) -> Str {
  if text.count_chars() <= count { text } else { text[..count] }
}

proc bytes_overlay(overlay: Map[Str]) -> Map[Bytes] {
  {key: bytes.from_text(value) for {key, value} in overlay}
}

proc platform_label() -> Str {
  let kernel = match run.text uname -s {
    Ok(value) => value.trim()
    Err(_) => "unknown"
  }
  let machine = match run.text uname -m {
    Ok(value) => value.trim()
    Err(_) => "unknown"
  }
  let system = if kernel == "Darwin" { "darwin" } else if kernel == "Linux" { "linux" } else { kernel.lower() }
  let arch = match machine {
    "arm64" => "arm64"
    "aarch64" => "arm64"
    "x86_64" => "x64"
    else => machine
  }
  f"{system}-{arch}"
}

proc die_by(name: Str) -> Result[Unit, Error] {
  let _ = io.flush_stdout()
  let _ = io.flush_stderr()
  process.set_signal_action(name, "default")?
  process.kill(process.current_pid()?, name)?
  Ok(())
}

proc hook_parent(value: Any) -> Str? {
  if value is Str {
    let text = text_or(value, "")
    if text == "" { return null }
    return text
  }
  null
}

proc hooks_of(events: List[Any]) -> List[Hook] {
  var hooks: List[Hook] = []
  for event in events {
    let line = as_map(event)
    let kind = text_or(get_any(line, "event"), "")
    if kind == "tool_call" {
      hooks = hooks.push(Hook(phase: "call", name: text_or(get_any(line, "name"), ""), parent: hook_parent(get_any(line, "parent")), isError: false))
    } else if kind == "tool_result" {
      hooks = hooks.push(Hook(phase: "result", name: text_or(get_any(line, "name"), ""), parent: hook_parent(get_any(line, "parent")), isError: bool_or(get_any(line, "isError"), false)))
    }
  }
  hooks
}

proc message_text(message: Map[Any]) -> Str {
  let content = get_any(message, "content")
  if content is Str {
    return text_or(content, "")
  }
  var joined = ""
  for part in as_list(content) {
    joined += text_or(get_any(as_map(part), "text"), "")
  }
  joined
}

proc tool_names(body: Any) -> List[Str] {
  let table = as_map(body)
  var names: List[Str] = []
  for tool in as_list(get_any(table, "tools")) {
    let entry = as_map(tool)
    let function = get_any(entry, "function")
    let name = if function is Map[Any] {
      text_or(get_any(as_map(function), "name"), "")
    } else {
      text_or(get_any(entry, "name"), "")
    }
    names = names.push(name)
  }
  names |> sort()
}

proc tool_message(body: Any, call_id: Str) -> Str {
  let table = as_map(body)
  var texts: List[Str] = []
  for message in as_list(get_any(table, "messages")) {
    let entry = as_map(message)
    if text_or(get_any(entry, "role"), "") == "tool" and text_or(get_any(entry, "tool_call_id"), "") == call_id {
      texts = texts.push(message_text(entry))
    }
  }
  texts.join(separator: "\n")
}

proc tool_message_count(body: Any) -> Int {
  let table = as_map(body)
  var count = 0
  for message in as_list(get_any(table, "messages")) {
    if text_or(get_any(as_map(message), "role"), "") == "tool" { count += 1 }
  }
  count
}

proc report_of(result: Str) -> Result[Any, Error] {
  var found: Any = null
  for line in result.lines() {
    if line.starts_with("RESULT ") {
      found = json.decode(line[7..])?
      break
    }
  }
  Ok(found)
}

proc await_turn(host: sdk_host.Host, op: Str, fields: Map[Any], plan: List[sdk_host.Step], seconds: Int = 120) -> Result[Turn, Error] {
  sdk_host.send(host, 1, op, fields)?
  let expires = time.monotonic()? + seconds * SECOND
  var events: List[Any] = []
  var requests: List[Any] = []
  while time.monotonic()? < expires {
    let pending = unix.take_signals() ?? []
    if pending.len() > 0 { return Err(Halt.Interrupted(pending[0])) }
    if let request = sdk_host.asked(host)? {
      requests = requests.push(request.body)
      if requests.len() > plan.len() {
        sdk_host.refuse(request)?
      } else {
        sdk_host.answer(request, plan[requests.len() - 1], requests.len())?
      }
    }
    for line in sdk_host.arrived(host)? {
      let reply = line.require(Reply)?
      if reply.event != null {
        events = events.push(line)
        continue
      }
      if let refusal = reply.error { return Err(xsh_test.TestError.Failed(refusal)) }
      if requests.len() != plan.len() {
        return Err(fail(f"the model was asked {requests.len()} times, the plan has {plan.len()} answers"))
      }
      return Ok(Turn(result: reply.result, events: events, requests: requests))
    }
  }
  Err(fail(f"the Pi SDK host did not answer {op} within {seconds} s"))
}

proc fresh_case(mcp: Map[Any], code: Str = "", call: Str = "", inspect_catalog: Bool = false, tools: List[Str] = ["bash", "codemode"], omit_tools: Bool = false) -> Case {
  Case(code: code, call: call, inspectCatalog: inspect_catalog, mcp: mcp, tools: tools, omitTools: omit_tools)
}

proc run_case(host: sdk_host.Host, dir: Path, spec: Case) -> Result[Seen, Error] {
  let agent_dir = dir / "agent"
  let cwd = dir / "workspace"
  (agent_dir / "mcp.json").write(json.encode(spec.mcp)?)?
  var plan: List[sdk_host.Step] = []
  if spec.call != "" {
    plan = plan.push(sdk_host.Step(calls: [sdk_host.Call(name: spec.call, args: {})], text: ""))
  } else {
    plan = plan.push(sdk_host.Step(calls: [sdk_host.Call(name: "codemode", args: {code: spec.code})], text: ""))
  }
  if spec.inspectCatalog {
    plan = plan.push(sdk_host.Step(calls: [sdk_host.Call(name: "codemode", args: {code: PRELUDE + "report(ALL_TOOLS.map(tool => tool.name).sort());"})], text: ""))
  }
  plan = plan.push(sdk_host.Step(calls: [], text: "done"))
  var fields: Map[Any] = {cwd: cwd.display(), agentDir: agent_dir.display(), selected: ["fixture", "fixture-model"],
    settings: {retry: {enabled: false}, compaction: {enabled: false}, codemode: {mode: "on"}}, builtin: ["codemode", "mcp"]}
  if !spec.omitTools {
    fields["tools"] = spec.tools
  }
  let _ = await_turn(host, "open", fields, [])?
  defer { let _ = await_turn(host, "close", {}, []) }
  let turn = await_turn(host, "prompt", {text: "Run the fixture script."}, plan)?
  let listed = await_turn(host, "tools", {}, [])?
  var exposures: Map[Any] = {}
  for tool in as_list(listed.result) {
    let entry = as_map(tool)
    let name = text_or(get_any(entry, "name"), "")
    if name.starts_with("mcp__") {
      exposures[name] = get_any(entry, "exposure")
    }
  }
  let result = tool_message(turn.requests[1], "call_1")
  xsh_test.expect(!result.starts_with("Script failed"), result)?
  let reported = report_of(result)?
  var catalog: Any = null
  if spec.inspectCatalog {
    let catalog_result = tool_message(turn.requests[2], "call_2")
    let report = report_of(catalog_result)?
    xsh_test.expect(report != null, "the catalog script must report its tool inventory: " + catalog_result)?
    catalog = report
  }
  Ok(Seen(offered: tool_names(turn.requests[0]), result: result, reported: reported, exposures: exposures, hooks: hooks_of(turn.events),
    catalog: catalog, toolMessages: tool_message_count(turn.requests[1])))
}

proc field(value: Any, key: Str) -> Any {
  get_any(as_map(value), key)
}

proc field_text(value: Any, key: Str) -> Str {
  text_or(field(value, key), "")
}

proc field_int(value: Any, key: Str) -> Int {
  int_or(field(value, key), 0)
}

proc field_list(value: Any, key: Str) -> List[Any] {
  as_list(field(value, key))
}

proc text_list(value: Any) -> List[Str] {
  [text_or(item, "") for item in as_list(value)]
}

proc mail_server(exposure: Str, tool_exposure: Map[Any]? = null) -> Map[Any] {
  var server: Map[Any] = {command: "agent-mail", args: ["mcp"], exposure: exposure}
  if let extra = tool_exposure { server["toolExposure"] = extra }
  server
}

proc mcp_config(server: Map[Any]) -> Map[Any] {
  var servers: Map[Any] = {}
  servers["agent-mail"] = server
  {mcpServers: servers}
}

proc mail_env(base: Map[Str], who: Str) -> Map[Str] {
  var result: Map[Str] = {}
  for {key, value} in base {
    result[key] = value
  }
  result["AGENT_MAIL_SESSION"] = who
  result
}

proc mail_value(bin: Path, source: Path, base: Map[Str], who: Str, argv: List[Str]) -> Result[Any, Error] {
  let ran = xsh_test.exec([(bin / "agent-mail").display()] + argv + ["--json"], source, overlay: mail_env(base, who), limit: 30s)?
  if ran.code != 0 {
    return Err(fail("agent-mail " + argv.join(separator: " ") + ": " + ran.err))
  }
  json.decode(ran.out)
}

proc free_port() -> Result[Int, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  let port = listener.port
  listener.close()?
  Ok(port)
}

proc stop_hub(hub: ProcessHandle) {
  let already = match process.wait_timeout([hub], 0ms) {
    Ok(value) => value
    Err(_) => null
  }
  if already == null {
    let _ = process.kill(hub.pid, "TERM")
    let done = match process.wait_timeout([hub], 5s) {
      Ok(value) => value
      Err(_) => null
    }
    if done == null {
      let _ = process.kill(hub.pid, "KILL")
      let _ = match process.wait_timeout([hub], 5s) {
        Ok(value) => value
        Err(_) => null
      }
    }
  }
  let _ = process.kill_group(hub.pid, "KILL")
}

proc stop_host(host: sdk_host.Host) {
  let _ = sdk_host.stop(host)
  let _ = process.kill_group(host.child.pid, "TERM")
  let _ = time.sleep(50ms)
  let _ = process.kill_group(host.child.pid, "KILL")
}

proc remove_keys(table: Map[Any], names: List[Str]) -> Map[Any] {
  var kept: Map[Any] = {}
  for {key, value} in table {
    if key not in names { kept[key] = value }
  }
  kept
}

proc qualify(runtime: Path, source: Path) -> Result[Any, Error] {
  unix.signal_setup(["INT", "TERM", "HUP"])?
  let scratch = fs.tempdir()?
  let dir = scratch.host_path()?
  var host_opt: sdk_host.Host? = null
  var hub_opt: ProcessHandle? = null
  defer {
    if let hub = hub_opt { stop_hub(hub) }
    if let host = host_opt { stop_host(host) }
    let _ = scratch.close()
  }
  let agent_dir = dir / "agent"
  let cwd = dir / "workspace"
  let config = dir / "config"
  let bin = source / "dotfiles/base/.local/bin"
  agent_dir.mkdir(parents: true)?
  cwd.mkdir()?
  (config / "agent-mail").mkdir(parents: true)?
  (config / "agent-mail").chmod(0o700)?
  (config / "sh").mkdir(parents: true)?
  (config / "sh/config.sh").write("")?
  let inherited_path = env.get_or("PATH", "/usr/bin:/bin")?
  var base_env: Map[Str] = {}
  base_env["HOME"] = dir.display()
  base_env["XDG_CONFIG_HOME"] = config.display()
  base_env["XDG_DATA_HOME"] = f"{dir}/data"
  base_env["XDG_STATE_HOME"] = f"{dir}/state"
  base_env["PI_CODING_AGENT_DIR"] = agent_dir.display()
  base_env["PI_OFFLINE"] = "1"
  base_env["PI_SKIP_VERSION_CHECK"] = "1"
  base_env["PATH"] = bin.display() + ":" + inherited_path
  base_env["AGENT_MAIL_SESSION"] = "pisession"
  base_env["REPOMOD_ROOT"] = cwd.display()
  let warmed = xsh_test.exec([(bin / "todo").display(), "version"], source, overlay: base_env, limit: 300s)?
  if warmed.code != 0 {
    return Err(fail("todo version: " + warmed.err))
  }
  let port = free_port()?
  let enrolled = xsh_test.exec([(bin / "agent-mail").display(), "enroll", "--host", HOST, "--state", f"{dir}/hub", "--url", f"http://127.0.0.1:{port}"], source,
    overlay: mail_env(base_env, "other"), limit: 30s)?
  if enrolled.code != 0 { return Err(fail(enrolled.err)) }
  let host_word = enrolled.out.trim().fields()
  if host_word.len() == 0 { return Err(fail("agent-mail enroll printed no host file")) }
  let host_file = config / "agent-mail/host.json"
  Path(host_word[host_word.len() - 1]).copy(to: host_file, overwrite: true)?
  host_file.chmod(0o600)?
  let hub = spawn process.command_argv((bin / "agent-mail").display(), [(bin / "agent-mail").display(), "hub", "--listen", f"127.0.0.1:{port}", "--state", f"{dir}/hub"],
    cwd: source, env: bytes_overlay(mail_env(base_env, "other")), stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null")?
  hub_opt = hub
  var ready = false
  var attempt = 0
  var last_error = ""
  while attempt < 100 {
    let up = xsh_test.exec([(bin / "agent-mail").display(), "whoami", "--json"], source, overlay: mail_env(base_env, "other"), limit: 30s)?
    if up.code == 0 {
      ready = true
      break
    }
    last_error = up.err
    let exited = match process.wait_timeout([hub], 0ms) {
      Ok(value) => value
      Err(_) => null
    }
    if exited != null { return Err(fail("the scratch agent-mail hub did not start: " + last_error)) }
    attempt += 1
    time.sleep(100ms)?
  }
  if !ready { return Err(fail("the scratch agent-mail hub did not start: " + last_error)) }
  let host = sdk_host.start(source, runtime, dir, base_env)?
  host_opt = host
  (agent_dir / "models.json").write(sdk_host.models_json(host, "fixture", ["fixture-model"])?)?
  var results: Map[Any] = {}
  let default_mcp = mcp_config(mail_server("codemode", null))
  let token = match random.secure_bytes(4) {
    Ok(data) => "TOKEN-" + data.hex()
    Err(_) => f"TOKEN-{process.current_pid()?}"
  }
  let composed = run_case(host, dir, fresh_case(default_mcp, inspect_catalog: true, code: PRELUDE + [
    "const me = val(await tools.mcp__agent_mail__whoami({}));",
    "const first = val(await tools.mcp__agent_mail__send({ to: " + json.encode(OTHER)? + ", text: 'note ' + " + json.encode(token)? + " + ' from ' + me.identity }));",
    "const second = val(await tools.mcp__agent_mail__send({ to: " + json.encode(OTHER)? + ", text: 'follow-up to ' + first.id }));",
    "const ask = val(await tools.mcp__agent_mail__ask({ to: " + json.encode(OTHER)? + ", text: 'question ' + " + json.encode(token)? + " }));",
    "const seen = val(await tools.mcp__agent_mail__list({}));",
    "report({ me, first: first.id, second: second.id, ask: ask.id, seen: seen.map(entry => entry.identity) });"].join(separator: "\n")))?
  xsh_test.same_int("nested results must not reach the model as separate tool messages", composed.toolMessages, 1)?
  let value = composed.reported
  xsh_test.same("whoami identity", field_text(field(value, "me"), "identity"), SELF)?
  let expected_catalog = (["bash"] + MAIL_TOOLS) |> sort()
  same_json("the catalog script reports the exact tool inventory", composed.catalog, expected_catalog)?
  xsh_test.expect(SELF in text_list(field(value, "seen")), "the script's mail list includes its own identity")?
  let first_id = field_text(value, "first")
  let second_id = field_text(value, "second")
  let ask_id = field_text(value, "ask")
  let inbox = as_list(mail_value(bin, source, base_env, "other", ["pending"])?)
  same_json("pending ids", [field_text(message, "id") for message in inbox], [first_id, second_id, ask_id])?
  same_json("pending types", [field_text(message, "type") for message in inbox], ["send", "send", "ask"])?
  for message in inbox {
    xsh_test.expect(field_text(message, "from") == SELF and field_text(message, "to") == OTHER, "mail fields")?
  }
  xsh_test.same("first message text", field_text(inbox[0], "text"), "note " + token + " from " + SELF)?
  xsh_test.same("the first send's id must reach the second message", field_text(inbox[1], "text"), "follow-up to " + first_id)?
  let nested = [hook for hook in composed.hooks if hook.phase == "call" and hook.name != "codemode"]
  same_json("nested hook names", [hook.name for hook in nested], ["mcp__agent_mail__whoami", "mcp__agent_mail__send", "mcp__agent_mail__send", "mcp__agent_mail__ask", "mcp__agent_mail__list"])?
  for hook in nested {
    xsh_test.expect(hook.parent == "call_1", "nested tool_call hooks carry the call they belong to")?
  }
  var expected_exposures: Map[Any] = {}
  for name in MAIL_TOOLS { expected_exposures[name] = "deferred" }
  same_json("default MCP exposure", composed.exposures, expected_exposures)?
  same_json("default MCP exposure must not declare agent-mail tools to the model", composed.offered, ["bash", "codemode"])?
  results["exposure"] = {mcpConfig: "codemode (default)", getAllTools: get_any(composed.exposures, "mcp__agent_mail__send"), declared: composed.offered}
  let answered = mail_value(bin, source, base_env, "other", ["reply", ask_id, "answer " + token])?
  let reply = run_case(host, dir, fresh_case(default_mcp, code: PRELUDE + [
    "const before = val(await tools.mcp__agent_mail__pending({}));",
    "const acked = val(await tools.mcp__agent_mail__pending({ ack: true }));",
    "const after = val(await tools.mcp__agent_mail__pending({}));",
    "report({ before: before.map(m => m.id), acked: acked.map(m => ({ id: m.id, type: m.type, from: m.from, text: m.text })), after: after.length });"].join(separator: "\n")))?
  let reply_value = reply.reported
  let acked = field_list(reply_value, "acked")
  same_json("acked ids", [field_text(message, "id") for message in acked], [field_text(answered, "id")])?
  xsh_test.same("acked text", field_text(acked[0], "text"), "answer " + token)?
  xsh_test.same("acked from", field_text(acked[0], "from"), OTHER)?
  same_json("pending before ack", text_list(field(reply_value, "before")), [field_text(answered, "id")])?
  xsh_test.same_int("pending after ack", field_int(reply_value, "after"), 0)?
  same_json("own pending mailbox", as_list(mail_value(bin, source, base_env, "pisession", ["pending"])?), [])?
  results["mail"] = {composed: ["whoami", "send", "send(id)", "ask", "list"], answered: "reply read and acked through pending"}
  let baseline = as_list(mail_value(bin, source, base_env, "other", ["pending"])?)
  let invalid = run_case(host, dir, fresh_case(default_mcp, code: PRELUDE + [
    "const attempts = {",
    "  extraField: () => tools.mcp__agent_mail__send({ to: " + json.encode(OTHER)? + ", text: 'x', identity: 'pcmhost/evil' }),",
    "  missingText: () => tools.mcp__agent_mail__send({ to: " + json.encode(OTHER)? + " }),",
    "  objectText: () => tools.mcp__agent_mail__send({ to: " + json.encode(OTHER)? + ", text: { a: 1 } }),",
    "  arrayTo: () => tools.mcp__agent_mail__send({ to: [" + json.encode(OTHER)? + "], text: 'x' }),",
    "  stringAck: () => tools.mcp__agent_mail__pending({ ack: 'yes' }),",
    "  badIdentity: () => tools.mcp__agent_mail__send({ to: 'not-an-identity', text: 'x' }),",
    "  extraOnReply: () => tools.mcp__agent_mail__reply({ id: 'nope', text: 'x', from: 'pcmhost/evil' }) };",
    "const outcome = {};",
    "for (const [name, call] of Object.entries(attempts)) {",
    r"""  try { await call(); outcome[name] = 'resolved'; } catch (error) { outcome[name] = 'rejected: ' + error.message.split('\n').slice(0, 2).join(' | '); }""",
    "}",
    "report(outcome);"].join(separator: "\n")))?
  let outcome_map = as_map(invalid.reported)
  var rejected_count = 0
  for {key, value} in outcome_map {
    rejected_count += 1
    let text = text_or(value, "")
    xsh_test.expect(text.starts_with("rejected: "), key + " must reject: " + text)?
  }
  xsh_test.has("extraField rejects the unknown identity field", text_or(get_any(outcome_map, "extraField"), ""), "identity: unknown field")?
  xsh_test.has("missingText rejects the missing text field", text_or(get_any(outcome_map, "missingText"), ""), "text: missing")?
  xsh_test.has("objectText rejects a non-string text field", text_or(get_any(outcome_map, "objectText"), ""), "text: expected string")?
  xsh_test.has("stringAck rejects a non-boolean ack field", text_or(get_any(outcome_map, "stringAck"), ""), "ack: expected boolean")?
  xsh_test.has("badIdentity reaches the hub identity check", text_or(get_any(outcome_map, "badIdentity"), ""), "identity must be HOST/SESSION")?
  same_json("an invalid call must not deliver mail", as_list(mail_value(bin, source, base_env, "other", ["pending"])?), baseline)?
  same_json("invalid calls do not touch the sender mailbox", as_list(mail_value(bin, source, base_env, "pisession", ["pending"])?), [])?
  let reached = [hook for hook in invalid.hooks if hook.phase == "result" and hook.name.starts_with("mcp__")]
  var reached_names: List[Str] = []
  for hook in reached {
    let flag = if hook.isError { "true" } else { "false" }
    reached_names = reached_names.push(hook.name + ":" + flag)
  }
  same_json("only the server-side rejection reaches the MCP server", reached_names, ["mcp__agent_mail__send:true"])?
  results["invalid"] = {rejected: rejected_count, validatedBy: "pi schema before the server, except the hub's identity check", numberCoercedToString: "5"}
  let coerced = run_case(host, dir, fresh_case(default_mcp, code: PRELUDE + "report(val(await tools.mcp__agent_mail__send({ to: " + json.encode(OTHER)? + ", text: 5 })));"))?
  let coerced_id = field_text(coerced.reported, "id")
  let other_pending = as_list(mail_value(bin, source, base_env, "other", ["pending"])?)
  let coerced_mail = [message for message in other_pending if field_text(message, "id") == coerced_id]
  let coerced_texts = [field_text(message, "text") for message in coerced_mail]
  xsh_test.same("upstream behavior changed: Pi no longer coerces a number to the declared string type; revisit the PCM-2 invalid-call expectations", json.encode(coerced_texts)?, json.encode(["5"])?)?
  results["invalid"] = {rejected: rejected_count, validatedBy: "pi schema before the server, except the hub's identity check", numberCoercedToString: coerced_texts[0]}
  let todo_file = cwd / "TODO.md"
  todo_file.write("Prefix: TST\nNext: 1\n")?
  var ticket: Map[Any] = {}
  ticket["priority"] = "P3"
  ticket["title"] = "Probe"
  ticket["area"] = "x"
  ticket["where"] = "a.py"
  ticket["problem"] = "p"
  ticket["recommendation"] = "r"
  ticket["acceptance"] = "c"
  ticket["fix_with"] = "f"
  ticket["effort"] = "S"
  let ticket_json = json.encode(ticket)?
  let composed_todo = run_case(host, dir, fresh_case(default_mcp, code: PRELUDE + [
    r"""const quote = s => "'" + s.replace(/'/g, "'\\''") + "'";""",
    "const todo = async (args, input) => { const r = await tools.bash({ command: (input === undefined ? '' : 'printf %s ' + quote(JSON.stringify(input)) + ' | ') + 'todo ' + args }); return { exit: r.exit_code, body: r.exit_code === 0 ? JSON.parse(r.output) : r.output }; };",
    "const added = await todo('add --json -', " + ticket_json + ");",
    "const shown = await todo('show ' + added.body.id + ' --json');",
    "const edited = await todo('edit ' + added.body.id + ' --json -', { effort: 'L' });",
    "const listed = await todo('list --json');",
    "report({ added, shown, edited, listed });"].join(separator: "\n")))?
  let todo_value = composed_todo.reported
  let added = field(todo_value, "added")
  let shown = field(todo_value, "shown")
  let edited = field(todo_value, "edited")
  let listed = field(todo_value, "listed")
  xsh_test.same_int("todo add exit", field_int(added, "exit"), 0)?
  xsh_test.same("todo added id", field_text(field(added, "body"), "id"), "TST-1")?
  xsh_test.same("todo shown id", field_text(field(shown, "body"), "id"), field_text(field(added, "body"), "id"))?
  same_json("todo shown ticket", remove_keys(as_map(field(shown, "body")), ["repository_root", "id"]), ticket)?
  xsh_test.same("todo edited effort", field_text(field(edited, "body"), "effort"), "L")?
  let listed_tickets = field_list(field(listed, "body"), "tickets")
  same_json("todo listed ids", [field_text(record, "id") for record in listed_tickets], ["TST-1"])?
  xsh_test.has("todo next counter", todo_file.read_text()?, "Next: 2")?
  let before_todo = todo_file.read_bytes()?
  let invalid_todo = run_case(host, dir, fresh_case(default_mcp, code: PRELUDE + [
    r"""const quote = s => "'" + s.replace(/'/g, "'\\''") + "'";""",
    "const todo = async (args, input) => { const r = await tools.bash({ command: (input === undefined ? '' : 'printf %s ' + quote(JSON.stringify(input)) + ' | ') + 'todo ' + args }); return { exit: r.exit_code, output: r.output }; };",
    "report({ badPriority: await todo('add --json -', { ...(" + ticket_json + "), priority: 'P9' }),",
    "  partial: await todo('add --json -', { priority: 'P2' }),",
    "  unknownField: await todo('add --json -', { ...(" + ticket_json + "), extra: 'x' }),",
    "  missingShow: await todo('show TST-99 --json'),",
    "  missingEdit: await todo('edit TST-99 --json -', { effort: 'L' }) });"].join(separator: "\n")))?
  let invalid_outcomes = as_map(invalid_todo.reported)
  var invalid_cases = 0
  for {key, value} in invalid_outcomes {
    invalid_cases += 1
    xsh_test.expect(field_int(value, "exit") != 0, key + " must fail: " + json.encode(value)?)?
    xsh_test.expect(field_text(value, "output").starts_with("todo: "), key)?
  }
  let after_todo = todo_file.read_bytes()?
  xsh_test.expect(before_todo == after_todo, "an invalid call must not write the backlog")?
  results["todo"] = {composed: ["add", "show(id)", "edit(id)", "list"], invalidCases: invalid_cases}
  let direct_mail = run_case(host, dir, fresh_case(mcp_config(mail_server("direct", null)), call: "mcp__agent_mail__whoami", omit_tools: true))?
  xsh_test.expect("codemode" not in direct_mail.offered, "direct MCP exposure does not declare codemode")?
  for name in MAIL_TOOLS {
    xsh_test.expect(name in direct_mail.offered, "direct MCP exposure declares " + name)?
  }
  xsh_test.same("direct MCP tool result identity", field_text(json.decode(direct_mail.result)?, "identity"), SELF)?
  var tool_exposure: Map[Any] = {}
  tool_exposure["whoami"] = "direct"
  let direct_mcp = mcp_config(mail_server("codemode", tool_exposure))
  let whoami_code = PRELUDE + "report({ ...val(await tools.mcp__agent_mail__whoami({})), names: ALL_TOOLS.map(tool => tool.name).sort() });"
  let allowlisted = run_case(host, dir, fresh_case(direct_mcp, code: PRELUDE + [
    "try { await tools.mcp__agent_mail__whoami({}); report('ran'); } catch (error) { report(error.message.split(' does not exist')[0]); }"].join(separator: "\n")))?
  same_json("a tools allowlist that omits the direct MCP tool keeps it undeclared", allowlisted.offered, ["bash", "codemode"])?
  xsh_test.same("...and unreachable from scripts", text_or(allowlisted.reported, ""), "tools.mcp__agent_mail__whoami")?
  let direct = run_case(host, dir, fresh_case(direct_mcp, code: whoami_code, tools: ["bash", "codemode", "mcp__agent_mail__whoami"]))?
  same_json("a direct MCP tool allowlist declares the tool", direct.offered, ["bash", "codemode", "mcp__agent_mail__whoami"])?
  xsh_test.same("direct allowlist identity", field_text(direct.reported, "identity"), SELF)?
  same_json("direct allowlist exposure", get_any(direct.exposures, "mcp__agent_mail__whoami"), "direct")?
  same_json("an mcp__ allowlist entry narrows scripts to the named MCP tools", field_list(direct.reported, "names"), ["bash", "mcp__agent_mail__whoami"])?
  let baseline_hidden = as_list(mail_value(bin, source, base_env, "other", ["pending"])?)
  var hidden_exposure: Map[Any] = {}
  hidden_exposure["send"] = "hidden"
  hidden_exposure["ask"] = "hidden"
  let hidden = run_case(host, dir, fresh_case(mcp_config(mail_server("codemode", hidden_exposure)), inspect_catalog: true, code: PRELUDE + [
    "await api('agent-mail');",
    "const outcome = {};",
    "for (const name of ['send', 'ask']) {",
    "  try { await tools['mcp__agent_mail__' + name]({ to: " + json.encode(OTHER)? + ", text: 'x' }); outcome[name] = 'ran'; } catch (error) { outcome[name] = 'unreachable'; }",
    "}",
    "report(outcome);"].join(separator: "\n")))?
  var hidden_expected: Map[Any] = {send: "unreachable", ask: "unreachable"}
  same_json("hidden MCP tools are unreachable from scripts", hidden.reported, hidden_expected)?
  let hidden_catalog = text_list(hidden.catalog)
  xsh_test.expect("mcp__agent_mail__send" not in hidden_catalog, "hidden send is absent from the catalog")?
  xsh_test.expect("mcp__agent_mail__pending" in hidden_catalog, "hidden ask keeps pending in the catalog")?
  same_json("hidden MCP calls must not deliver mail", as_list(mail_value(bin, source, base_env, "other", ["pending"])?), baseline_hidden)?
  results["loadout"] = {direct: direct.offered, hidden: hidden_catalog.len()}
  Ok(results)
}

let runtime = Path(args[0]).resolve()?
let source = if args.len() > 1 { Path(args[1]).resolve()? } else { p".".resolve()? }
let node_version = match run.text node --version {
  Ok(value) => value.trim()
  Err(_) => "unknown"
}
match qualify(runtime, source) {
  Ok(results) => {
    print (json.encode({ok: true, node: node_version, platform: platform_label(), results: results})?)
    exit 0
  }
  Err(Halt.Interrupted { signal }) => {
    let name = if signal.starts_with("SIG") { signal } else { "SIG" + signal }
    eprint f"test_pi_mail: {name}: stopped child processes and removed scratch"
    let _ = die_by(signal)
    exit 128
  }
  Err(failure) => {
    eprint f"test_pi_mail: {failure.message}"
    exit 1
  }
}


