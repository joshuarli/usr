##! Drives the read-only XFX/XD records MCP adapter over stdio with a real MCP client against a
##! scratch FX_HOME and a real XD store with xd.lease and xd.worker records and real worker exits.

use view
use witness_inputs
use xsh_test

error WitnessError = Failed(message: Str)

type Client = {child: ProcessHandle, input: Int, home: Path, out: Path, err: Path}

const CHILD_ONE = "11111111111111111111111111111111"
const CHILD_TWO = "22222222222222222222222222222222"
const PARENT_ONE = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const OWNER_ONE = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const BASE = "0123456789abcdef0123456789abcdef01234567"
const DROP_ENV = ["XFX_XD_STORE", "XFX_XD_DIR", "XDG_STATE_HOME", "USR_DELEGATION", "USR_BRIDGE_OWNER_ID",
                  "USR_BRIDGE_OWNER_GENERATION", "USR_NATIVE_PARENT", "XSH_MODULE_PATH", "XSH_PREPARED_CACHE"]
const ROW_FIELDS = ["request_id", "purpose", "status", "model", "effort", "input_tokens", "output_tokens",
                    "reasoning_tokens", "cache_read_tokens", "cache_write_tokens", "unknown"]
const TOKEN_FIELDS = ["input_tokens", "output_tokens", "reasoning_tokens", "cache_read_tokens", "cache_write_tokens"]

proc failed(message: Str) -> Error {
  WitnessError.Failed(message)
}

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(failed(detail)) when !condition
  Ok(())
}

proc same(label: Str, got: Str, want: Str) -> Result[Unit, Error] {
  expect(got == want, f"{label}: expected {json.encode(want)?}, got {json.encode(got)?}")
}

proc same_int(label: Str, got: Int, want: Int) -> Result[Unit, Error] {
  expect(got == want, f"{label}: expected {want}, got {got}")
}

proc env_text(name: Str) -> Str? {
  match env.get(name) {
    Ok(value) => if value.trim() == "" { null } else { value }
    Err(_) => null
  }
}

proc text_at(value: Any, path: List[Any]) -> Str? {
  view.string(json.get(value, path, null))
}

proc int_at(value: Any, path: List[Any]) -> Int? {
  view.integer(json.get(value, path, null))
}

proc list_at(value: Any, path: List[Any]) -> List[Any] {
  view.elements(json.get(value, path, null))
}

proc encoded(overlay: Map[Str]) -> Map[Bytes] {
  {key: bytes.from_text(value) for {key, value} in overlay}
}

let discovery = witness_inputs.discover()?
if !discovery.ready {
  io.write_stderr(f"skip xfx-adoption-witness-mcp: {discovery.reason}\n")?
  exit 0
}
let source = fp"{args[0]}".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?
let xd_src = fp"{discovery.inputs.xd_src}".resolve()?
let home = temp / "home"
let workspace = temp / "workspace"
let other = temp / "other-workspace"
let fx_home = temp / "fx-home"
let xfx_state = temp / "xfx-state"
let xd_state = temp / "xd-state"
let store = xd_state / "fleet.sqlite"
let wt1 = workspace / ".work/wt/lane-one"
let wt2 = workspace / ".work/wt/lane-two"
let adapter = ["/bin/sh", (source / "tools/session/records-mcp.sh").display()]
let helper = source / "tools/xfx-adoption-witness-mcp/make_store.xsh"
let harnesses_path = workspace / "harnesses.json"

proc xfx_executable(temp_root: Path) -> Result[Str, Error] {
  if let given = env_text("XFX_EXEC") { return Ok(given) }
  if let artifact = env_text("XFX_REAL_ARTIFACT") {
    let destination = temp_root / "xfx-art"
    destination.mkdir(parents: true)?
    let ran = run.capture --text tar -xJf $artifact -C $destination.display()
    if !ran.status.ok { return Err(failed(f"cannot extract XFX_REAL_ARTIFACT {artifact}: {ran.stderr.trim()}")) }
    let executable = destination / "xfx"
    if !(executable.is_file() ?? false) { return Err(failed(f"XFX_REAL_ARTIFACT has no xfx: {artifact}")) }
    return Ok(executable.display())
  }
  match process.which("xfx") {
    Ok(found) => Ok(found.display()),
    Err(_) => Err(failed("no XFX executable: set XFX_EXEC, XFX_REAL_ARTIFACT, or put xfx on PATH")),
  }
}

let xfx_exec = xfx_executable(temp)?

let adapter_env: Map[Str] = {
  HOME: home.display(),
  FX_HOME: fx_home.display(),
  XFX_STATE_HOME: xfx_state.display(),
  XD_STATE_HOME: xd_state.display(),
  XD_SRC: xd_src.display(),
  XFX_EXEC: xfx_exec,
  USR_ADMISSION: "off",
}

proc expected_row(request: Str?, purpose: Str, status: Str, model: Str, effort: Str, inputs: Int?, outputs: Int?,
                  reasoning: Int?, read: Int?, write: Int?) -> Map[Any] {
  var unknown: List[Any] = []
  if request == null { unknown += ["request_id"] }
  if inputs == null { unknown += ["input_tokens"] }
  if outputs == null { unknown += ["output_tokens"] }
  if reasoning == null { unknown += ["reasoning_tokens"] }
  if read == null { unknown += ["cache_read_tokens"] }
  if write == null { unknown += ["cache_write_tokens"] }
  {
    request_id: request,
    purpose: purpose,
    status: status,
    model: model,
    effort: effort,
    input_tokens: inputs,
    output_tokens: outputs,
    reasoning_tokens: reasoning,
    cache_read_tokens: read,
    cache_write_tokens: write,
    unknown: unknown,
  }
}

let rows_one: List[Any] = [
  expected_row("req-c1-primary", "primary", "completed", "deepseek-v4.1-flash", "high", 120, 30, 5, 40, 0),
  expected_row("req-c1-compaction", "compaction", "completed", "deepseek-v4.1-flash", "high", 80, 20, null, 10, 0),
  expected_row("req-c1-aborted", "aborted", "aborted", "deepseek-v4.1-flash", "high", 15, null, null, null, null),
]

let rows_two: List[Any] = [
  expected_row(null, "primary", "completed", "deepseek-v4.1-flash", "max", 50, 10, null, null, null),
  expected_row("req-c2-interrupted", "interrupted", "interrupted", "deepseek-v4.1-flash", "max", 7, 3, 1, 2, 0),
]

proc journal_row(row: Any, turn: Int, stamp: Int) -> Result[Map[Any], Error] {
  let fields = view.fields(row)
  guard let given = fields else { return Err(failed("expected row is not an object")) }
  let read = view.integer(view.member(given, "cache_read_tokens"))
  Ok({
    request_id: view.member(given, "request_id"),
    model: view.text_member(given, "model"),
    effort: view.text_member(given, "effort"),
    purpose: view.text_member(given, "purpose"),
    turn_id: turn,
    timestamp: stamp,
    input_tokens: view.member(given, "input_tokens"),
    output_tokens: view.member(given, "output_tokens"),
    reasoning_tokens: view.member(given, "reasoning_tokens"),
    cache_read_tokens: view.member(given, "cache_read_tokens"),
    cache_write_tokens: view.member(given, "cache_write_tokens"),
    cache_epoch: if read != null { "e1-fixture" } else { null },
    status: view.text_member(given, "status"),
    unknown: view.elements(view.member(given, "unknown")),
  })
}

proc write_session(target: Path, id: Str, where: Path, effort: Str, rows: List[Any]) -> Result[Unit, Error] {
  let directory = target / f"sessions/v2/{id}"
  directory.mkdir(parents: true)?
  var lines: List[Str] = []
  lines += [json.encode({kind: "session_created", id: id, workspace: where.display(), provider: "opencode-go",
    model: "deepseek-v4.1-flash", effort: effort, ts: 1767225600000})?]
  var journal: List[Any] = []
  var stamp = 1767225650000
  for row in rows {
    journal += [journal_row(row, 1, stamp)?]
    stamp += 1000
  }
  lines += [json.encode({kind: "turn_committed", turn: 1, ts: 1767225660000,
    messages: [{role: "user", content: "child task"}, {role: "assistant", content: "done"}], usage: journal})?]
  (directory / "log.jsonl").write(lines.join(separator: "\n") + "\n", mode: 0o600)?
  Ok(())
}

proc write_child(target: Path, id: Str, record: Map[Any]) -> Result[Unit, Error] {
  let directory = target / f"sessions/v2/{id}"
  directory.mkdir(parents: true)?
  (directory / "child.json").write(json.encode(record)? + "\n", mode: 0o600)?
  Ok(())
}

var client_serial = 0

proc start_client(directory: Path, overlay: Map[Str], drop: List[Str]) -> Result[Client, Error] {
  client_serial += 1
  let client_home = temp / f"client-{client_serial}"
  client_home.mkdir(parents: true)?
  let pipe = client_home / "in"
  fs.mkfifo(pipe, 0o600)?
  let reader = unix.open_fd(pipe, nonblock: true)?
  defer { unix.close_fd(reader)? }
  let input = unix.open_fd(pipe, write: true)?
  let out = client_home / "out"
  let err = client_home / "err"
  var unset: List[Str] = []
  for name in drop {
    if !(name in overlay) { unset += ["-u", name] }
  }
  let words = ["/usr/bin/env"] + unset + adapter
  let child = match spawn process.command_argv(words[0], words, cwd: directory, env: encoded(overlay), stdin: pipe,
                                               stdout: out, stderr: err) {
    Ok(found) => found,
    Err(error) => {
      let _ = unix.close_fd(input)
      return Err(failed(error.message))
    },
  }
  Ok(Client(child: child, input: input, home: client_home, out: out, err: err))
}

proc send(client: Client, message: Map[Any]) -> Result[Unit, Error] {
  unix.write_all_fd(client.input, bytes.from_text(json.encode(message)? + "\n"))?
  Ok(())
}

proc answer(client: Client, id: Int) -> Result[Map[Any], Error] {
  for _ in range(1000) {
    if client.out.exists() ?? false {
      let text = client.out.read_text() ?? ""
      for line in text.split("\n") {
        if line == "" { continue }
        let decoded = match json.decode(line) {
          Ok(value) => value,
          Err(_) => null,
        }
        if decoded != null {
          if let fields = view.fields(decoded) {
            if let got = view.integer(fields.get("id") ?? null) {
              if got == id { return Ok(fields) }
            }
          }
        }
      }
    }
    time.sleep(20ms)?
  }
  let detail = if client.err.exists() ?? false { client.err.read_text() ?? "" } else { "" }
  Err(failed(f"no reply to {id}: {detail}"))
}

proc request(client: Client, id: Int, method: Str, params: Any) -> Result[Map[Any], Error] {
  send(client, {jsonrpc: "2.0", id: id, method: method, params: params})?
  answer(client, id)
}

proc call(client: Client, id: Int, name: Str, arguments: Any) -> Result[Map[Any], Error] {
  request(client, id, "tools/call", {name: name, arguments: arguments})
}

proc tool_text(message: Map[Any]) -> Result[Str, Error] {
  let result = view.fields(message.get("result") ?? null) ?? {}
  let content = view.elements(result.get("content") ?? null)
  if content.is_empty() { return Err(failed(f"tool result has no content: {json.encode(message)?}")) }
  guard let text = view.text_member(content[0], "text") else {
    return Err(failed(f"tool result has no text: {json.encode(message)?}"))
  }
  Ok(text)
}

proc tool_error(message: Map[Any]) -> Bool {
  let result = view.fields(message.get("result") ?? null) ?? {}
  view.is_true(result.get("isError") ?? null)
}

proc works(label: Str, message: Map[Any]) -> Result[Any, Error] {
  if tool_error(message) {
    let text = tool_text(message) ?? { |_| "" }
    return Err(failed(f"{label}: {text}"))
  }
  let text = tool_text(message)?
  match json.decode(text) {
    Ok(value) => Ok(value),
    Err(error) => Err(failed(f"{label}: result is not JSON: {error.message}: {text}")),
  }
}

proc fails(label: Str, message: Map[Any], needle: Str) -> Result[Unit, Error] {
  if !tool_error(message) { return Err(failed(f"{label}: expected an MCP error, got {json.encode(message)?}")) }
  let text = tool_text(message)?
  expect(needle in text, f"{label}: expected {json.encode(needle)?} in {json.encode(text)?}")
}

proc leave(client: Client) -> Result[Unit, Error] {
  unix.close_fd(client.input)?
  let stderr = if client.err.exists() ?? false { client.err.read_text() ?? "" } else { "" }
  xsh_test.same_int(f"client exit ({stderr.trim()})", xsh_test.reaped([client.child], 20s)?.exit_code()?, 0)
}

proc known_sum(rows: List[Any], field: Str) -> Int? {
  var total = 0
  var known = 0
  for row in rows {
    if let number = view.integer(view.member(row, field)) { total += number; known += 1 }
  }
  if known == 0 { null } else { total }
}

proc missing_count(rows: List[Any], field: Str) -> Int {
  var count = 0
  for row in rows {
    if view.integer(view.member(row, field)) == null { count += 1 }
  }
  count
}

proc verify_totals(label: Str, rows: List[Any], totals: Any) -> Result[Unit, Error] {
  same_int(f"{label}: calls", int_at(totals, ["calls"]) ?? -1, rows.len())?
  for field in TOKEN_FIELDS {
    let expected = known_sum(rows, field)
    if expected == null {
      expect(json.get(totals, [field], null) == null, f"{label}: {field} should be null")?
    } else {
      same_int(f"{label}: {field}", int_at(totals, [field]) ?? -1, expected ?? 0)?
    }
    same_int(f"{label}: unknown {field}", int_at(totals, ["unknown", field]) ?? -1, missing_count(rows, field))?
  }
  Ok(())
}

proc same_row(label: Str, got: Any, want: Map[Any]) -> Result[Unit, Error] {
  for field in ROW_FIELDS {
    same(f"{label}.{field}", json.encode(view.member(got, field))?, json.encode(view.member(want, field))?)
  }
  Ok(())
}

proc has_effect(effects: List[Any], operation: Str, state: Str) -> Bool {
  for effect in effects {
    if text_at(effect, ["operation"]) == operation and text_at(effect, ["state"]) == state { return true }
  }
  false
}

proc valid_child_record(where: Path) -> Map[Any] {
  {
    v: 1, parent: PARENT_ONE, owner: OWNER_ONE, workspace: where.display(), state: "completed",
    owner_history: [], question: null, steers: [], steer_count: 0, route: null, route_status: "selected",
    worktree: null, branch: null, lease: null, lease_epoch: null, worker: null,
  }
}

proc build_fixture() -> Result[Map[Any], Error] {
  for directory in [home, workspace, other, fx_home / "sessions/v2", xfx_state, xd_state, wt1, wt2] {
    directory.mkdir(parents: true)?
  }
  harnesses_path.write("{\"subagent-bridge\": false, \"xfx\": true, \"xfx-worker\": true}\n", mode: 0o600)?
  let xsh = applet.current_exe()?
  let ran = xsh_test.exec([xsh.display(), helper.display(), store.display(), wt1.display(), CHILD_ONE,
                            wt2.display(), CHILD_TWO], temp,
                           overlay: {HOME: home.display(), XSH_MODULE_PATH: xd_src.display(), XSH_PREPARED_CACHE: "off"},
                           drop: ["XFX_XD_STORE", "XD_STATE_HOME", "XDG_STATE_HOME", "XD_SRC"], limit: 120s)?
  if ran.code != 0 { return Err(failed(f"make_store.xsh failed ({ran.code}): {ran.out}{ran.err}")) }
  let summary = match json.decode(ran.out) {
    Ok(value) => view.fields(value) ?? {},
    Err(error) => { return Err(failed(f"invalid make_store output: {error.message}: {ran.out}")) }
  }
  let lease1 = text_at(summary, ["lease1"]) ?? ""
  let lease2 = text_at(summary, ["lease2"]) ?? ""
  if lease1.byte_len() != 50 or lease2.byte_len() != 50 {
    return Err(failed(f"unexpected fixture leases: {lease1} {lease2}"))
  }
  let child1: Map[Any] = {
    v: 1, parent: PARENT_ONE, owner: OWNER_ONE, owner_history: [{session: PARENT_ONE, at: 1767225500000}],
    workspace: workspace.display(), prompt: "child one", created_at: 1767225600000, updated_at: 1767225660000,
    model: "deepseek-v4.1-flash", effort: "high", state: "completed", mode: "background", attempts: 1,
    run: null, last_run: {pid: 12345, start: "fixture", start_ms: 1767225600000},
    result: {text: "done", truncated: false, steps: 2, inputs: 200, outputs: 50}, error: null,
    question: null, answer: null, steers: [], delivered: [], steer_count: 0, cancel_requested: false,
    worktree: wt1.display(), branch: "child/111111111111", base_revision: BASE, writable_paths: ["src"],
    attempt_limit: 1, acceptance_proof: "fixture", stop_on: "none", lease: null, lease_epoch: 1,
    worker: f"{lease1}/w1", route: {provider: "opencode-go", model: "deepseek-v4.1-flash", effort: "high"},
    route_status: "selected", routes_tried: ["opencode-go/deepseek-v4.1-flash@high"], fallback_detail: null,
  }
  let child2: Map[Any] = {
    v: 1, parent: PARENT_ONE, owner: PARENT_ONE, owner_history: [],
    workspace: workspace.display(), prompt: "child two", created_at: 1767225600000, updated_at: 1767225700000,
    model: "deepseek-v4.1-flash", effort: "max", state: "question", mode: "background", attempts: 2,
    run: null, last_run: {pid: 23456, start: "fixture", start_ms: 1767225600000},
    result: null, error: null,
    question: {id: "q1234abcd", text: "Proceed with lane two?", asked_at: 1767225700000, answered_at: null},
    answer: null, steers: [{id: "s1", text: "note one", at: 1767225680000}, {id: "s2", text: "note two", at: 1767225690000}],
    delivered: [], steer_count: 2, cancel_requested: false,
    worktree: wt2.display(), branch: "child/222222222222", base_revision: BASE, writable_paths: ["src"],
    attempt_limit: 2, acceptance_proof: "fixture", stop_on: "none", lease: lease2, lease_epoch: 2,
    worker: f"{lease2}/w1", route: {provider: "opencode-go", model: "deepseek-v4.1-flash", effort: "max"},
    route_status: "selected", routes_tried: ["opencode-go/deepseek-v4.1-flash@max"], fallback_detail: null,
  }
  write_child(fx_home, CHILD_ONE, child1)?
  write_child(fx_home, CHILD_TWO, child2)?
  write_session(fx_home, CHILD_ONE, workspace, "high", rows_one)?
  write_session(fx_home, CHILD_TWO, workspace, "max", rows_two)?
  Ok({lease1: lease1, lease2: lease2})
}

let fixture = build_fixture()?
let lease1 = text_at(fixture, ["lease1"]) ?? ""
let lease2 = text_at(fixture, ["lease2"]) ?? ""

proc case_handshake() -> Result[Unit, Error] {
  let client = start_client(workspace, adapter_env, DROP_ENV)?
  defer { let _ = client.child.cancel(signal: "KILL", kill_after: 1s) }
  let init = request(client, 1, "initialize", {protocolVersion: "2025-06-18", capabilities: {}, clientInfo: {name: "witness-test", version: "1"}})?
  same("protocol version", text_at(init, ["result", "protocolVersion"]) ?? "", "2025-06-18")?
  same("server name", text_at(init, ["result", "serverInfo", "name"]) ?? "", "usr-session-records")?
  expect(json.get(init, ["result", "capabilities", "tools", "listChanged"], null) == false, "tools.listChanged is false")?
  send(client, {jsonrpc: "2.0", method: "notifications/initialized"})?
  let ping = request(client, 2, "ping", {})?
  expect(json.get(ping, ["result"], null) != null, "ping result")?
  let lines = [line for line in (client.out.read_text() ?? "").split("\n") if line != ""]
  same_int("responses before tools/list", lines.len(), 2)?
  let listed = request(client, 3, "tools/list", {})?
  let tools = list_at(listed, ["result", "tools"])
  same_int("tool count", tools.len(), 3)?
  let names = [text_at(tool, ["name"]) ?? "" for tool in tools]
  same("tool names", json.encode(names)?, json.encode(["worker_list", "worker_status", "worker_receipts"])?)?
  let list_schema = json.get(tools[0], ["inputSchema"], null)
  expect(json.get(list_schema, ["properties", "cwd", "type"], null) == "string", "worker_list cwd schema")?
  same_int("worker_list required", list_at(list_schema, ["required"]).len(), 0)?
  expect(json.get(list_schema, ["additionalProperties"], null) == false, "worker_list additionalProperties")?
  for index in [1, 2] {
    let schema = json.get(tools[index], ["inputSchema"], null)
    expect(json.get(schema, ["properties", "cwd", "type"], null) == "string", f"tool {index} cwd schema")?
    expect(json.get(schema, ["properties", "session_id", "type"], null) == "string", f"tool {index} session_id schema")?
    let required = [view.string(item) ?? "" for item in list_at(schema, ["required"])]
    same(f"tool {index} required", json.encode(required)?, json.encode(["session_id"])?)?
    expect(json.get(schema, ["additionalProperties"], null) == false, f"tool {index} additionalProperties")?
  }
  let unknown_method = request(client, 4, "unknown/method", {})?
  same_int("unknown method code", int_at(unknown_method, ["error", "code"]) ?? 0, -32601)?
  let unknown_tool = call(client, 5, "worker_nope", {})?
  same_int("unknown tool code", int_at(unknown_tool, ["error", "code"]) ?? 0, -32602)?
  fails("unknown argument", call(client, 6, "worker_list", {bogus: 1})?, "invalid argument: unknown argument bogus")?
  fails("missing session", call(client, 7, "worker_status", {cwd: workspace.display()})?, "invalid session_id: missing required argument")?
  leave(client)
}

proc case_records() -> Result[Unit, Error] {
  let client = start_client(workspace, adapter_env, DROP_ENV)?
  defer { let _ = client.child.cancel(signal: "KILL", kill_after: 1s) }
  let list_result = works("worker_list", call(client, 10, "worker_list", {cwd: workspace.display()})?)?
  same("list workspace", text_at(list_result, ["workspace"]) ?? "", workspace.display())?
  let workers = list_at(list_result, ["workers"])
  same_int("worker count", workers.len(), 2)?
  let w1 = workers[0]
  let w2 = workers[1]
  same("w1 session", text_at(w1, ["session"]) ?? "", CHILD_ONE)?
  same("w1 state", text_at(w1, ["state"]) ?? "", "completed")?
  same("w1 owner", text_at(w1, ["owner"]) ?? "", OWNER_ONE)?
  same("w1 parent", text_at(w1, ["parent"]) ?? "", PARENT_ONE)?
  same_int("w1 history", list_at(w1, ["owner_history"]).len(), 1)?
  same("w1 history session", text_at(w1, ["owner_history", 0, "session"]) ?? "", PARENT_ONE)?
  same("w1 worktree", text_at(w1, ["worktree"]) ?? "", wt1.display())?
  same("w1 branch", text_at(w1, ["branch"]) ?? "", "child/111111111111")?
  expect(json.get(w1, ["lease"], null) == null, "w1 lease released")?
  same_int("w1 lease epoch", int_at(w1, ["lease_epoch"]) ?? -1, 1)?
  same("w1 worker", text_at(w1, ["worker"]) ?? "", f"{lease1}/w1")?
  same("w1 route model", text_at(w1, ["route", "model"]) ?? "", "deepseek-v4.1-flash")?
  same("w1 route effort", text_at(w1, ["route", "effort"]) ?? "", "high")?
  same("w1 worker phase", text_at(w1, ["worker_phase"]) ?? "", "exited")?
  same("w1 worker verdict", text_at(w1, ["worker_verdict"]) ?? "", "completed")?
  verify_totals("list w1", [view.fields(row) ?? {} for row in rows_one], json.get(w1, ["totals"], null))?
  same("w2 session", text_at(w2, ["session"]) ?? "", CHILD_TWO)?
  same("w2 state", text_at(w2, ["state"]) ?? "", "question")?
  same("w2 owner", text_at(w2, ["owner"]) ?? "", PARENT_ONE)?
  same("w2 parent", text_at(w2, ["parent"]) ?? "", PARENT_ONE)?
  same_int("w2 history", list_at(w2, ["owner_history"]).len(), 0)?
  same("w2 lease", text_at(w2, ["lease"]) ?? "", lease2)?
  same_int("w2 lease epoch", int_at(w2, ["lease_epoch"]) ?? -1, 2)?
  same("w2 worker", text_at(w2, ["worker"]) ?? "", f"{lease2}/w1")?
  same("w2 route effort", text_at(w2, ["route", "effort"]) ?? "", "max")?
  same("w2 worker phase", text_at(w2, ["worker_phase"]) ?? "", "exited")?
  same("w2 worker verdict", text_at(w2, ["worker_verdict"]) ?? "", "completed")?
  verify_totals("list w2", [view.fields(row) ?? {} for row in rows_two], json.get(w2, ["totals"], null))?
  let other_list = works("worker_list other", call(client, 11, "worker_list", {cwd: other.display()})?)?
  same_int("other worker count", list_at(other_list, ["workers"]).len(), 0)?

  let status1 = works("status one", call(client, 12, "worker_status", {cwd: workspace.display(), session_id: CHILD_ONE})?)?
  same("s1 state", text_at(status1, ["state"]) ?? "", "completed")?
  same("s1 owner", text_at(status1, ["owner"]) ?? "", OWNER_ONE)?
  same("s1 parent", text_at(status1, ["parent"]) ?? "", PARENT_ONE)?
  same("s1 lineage parent", text_at(status1, ["lineage", "parent"]) ?? "", PARENT_ONE)?
  same("s1 lineage relation", text_at(status1, ["lineage", "relation"]) ?? "", "subagent")?
  expect(json.get(status1, ["pending_question"], null) == null, "s1 no pending question")?
  same_int("s1 steers", int_at(status1, ["steers"]) ?? -1, 0)?
  same("s1 route effort", text_at(status1, ["route", "effort"]) ?? "", "high")?
  same("s1 lease field", "null", json.encode(json.get(status1, ["lease"], null))?)?
  same("s1 lease state", text_at(status1, ["lease_record", "state"]) ?? "", "free")?
  same_int("s1 lease epoch", int_at(status1, ["lease_record", "epoch"]) ?? -1, 1)?
  expect((int_at(status1, ["lease_record", "awaiting"]) ?? 0) > 0, "s1 lease awaiting")?
  expect(json.get(status1, ["lease_record", "holder"], null) == null, "s1 lease holder cleared")?
  same("s1 worker", text_at(status1, ["worker"]) ?? "", f"{lease1}/w1")?
  same("s1 worker record task", text_at(status1, ["worker_record", "task_id"]) ?? "", f"{lease1}/w1")?
  same("s1 worker record phase", text_at(status1, ["worker_record", "phase"]) ?? "", "exited")?
  same("s1 worker record verdict", text_at(status1, ["worker_record", "verdict"]) ?? "", "completed")?
  same_int("s1 worker record exit", int_at(status1, ["worker_record", "exit"]) ?? -1, 0)?
  expect((int_at(status1, ["worker_record", "pid"]) ?? 0) > 0, "s1 worker record pid")?
  expect(has_effect(list_at(status1, ["worker_record", "effects"]), "worker.launch", "applied"), "s1 launch effect")?
  expect(has_effect(list_at(status1, ["worker_record", "effects"]), "worker.poll", "applied"), "s1 poll effect")?

  let status2 = works("status two", call(client, 13, "worker_status", {cwd: workspace.display(), session_id: CHILD_TWO})?)?
  same("s2 state", text_at(status2, ["state"]) ?? "", "question")?
  same("s2 owner", text_at(status2, ["owner"]) ?? "", PARENT_ONE)?
  same("s2 parent", text_at(status2, ["parent"]) ?? "", PARENT_ONE)?
  same("s2 lineage parent", text_at(status2, ["lineage", "parent"]) ?? "", PARENT_ONE)?
  same("s2 lineage relation", text_at(status2, ["lineage", "relation"]) ?? "", "subagent")?
  same("s2 question id", text_at(status2, ["pending_question", "id"]) ?? "", "q1234abcd")?
  same("s2 question text", text_at(status2, ["pending_question", "text"]) ?? "", "Proceed with lane two?")?
  same_int("s2 steers", int_at(status2, ["steers"]) ?? -1, 2)?
  same_int("s2 pending steers", int_at(status2, ["pending_steers"]) ?? -1, 2)?
  same("s2 route effort", text_at(status2, ["route", "effort"]) ?? "", "max")?
  same("s2 lease", text_at(status2, ["lease"]) ?? "", lease2)?
  same("s2 lease state", text_at(status2, ["lease_record", "state"]) ?? "", "held")?
  same_int("s2 lease epoch", int_at(status2, ["lease_record", "epoch"]) ?? -1, 2)?
  expect((int_at(status2, ["lease_record", "awaiting"]) ?? 0) > 0, "s2 lease awaiting")?
  same("s2 lease holder", text_at(status2, ["lease_record", "holder"]) ?? "", CHILD_TWO)?
  same("s2 worker record phase", text_at(status2, ["worker_record", "phase"]) ?? "", "exited")?
  same("s2 worker record verdict", text_at(status2, ["worker_record", "verdict"]) ?? "", "completed")?
  same_int("s2 worker record exit", int_at(status2, ["worker_record", "exit"]) ?? -1, 7)?
  expect((int_at(status2, ["worker_record", "pid"]) ?? 0) > 0, "s2 worker record pid")?
  expect(has_effect(list_at(status2, ["worker_record", "effects"]), "worker.launch", "applied"), "s2 launch effect")?
  expect(has_effect(list_at(status2, ["worker_record", "effects"]), "worker.poll", "applied"), "s2 poll effect")?

  let receipts1 = works("receipts one", call(client, 14, "worker_receipts", {cwd: workspace.display(), session_id: CHILD_ONE})?)?
  let got1 = list_at(receipts1, ["rows"])
  same_int("r1 row count", got1.len(), rows_one.len())?
  for index in range(rows_one.len()) {
    same_row(f"r1 row {index}", got1[index], view.fields(rows_one[index]) ?? {})?
  }
  verify_totals("receipts one", got1, json.get(receipts1, ["totals"], null))?
  same_int("r1 input tokens", int_at(receipts1, ["totals", "input_tokens"]) ?? -1, 215)?
  same_int("r1 output tokens", int_at(receipts1, ["totals", "output_tokens"]) ?? -1, 50)?
  same_int("r1 reasoning tokens", int_at(receipts1, ["totals", "reasoning_tokens"]) ?? -1, 5)?
  same_int("r1 cache read", int_at(receipts1, ["totals", "cache_read_tokens"]) ?? -1, 50)?
  same_int("r1 cache write", int_at(receipts1, ["totals", "cache_write_tokens"]) ?? -1, 0)?
  same_int("r1 unknown output", int_at(receipts1, ["totals", "unknown", "output_tokens"]) ?? -1, 1)?
  same("r1 xd store", text_at(receipts1, ["xd", "store"]) ?? "", store.display())?
  same("r1 xd verdict", text_at(receipts1, ["xd", "worker", "verdict"]) ?? "", "completed")?
  same_int("r1 xd exit", int_at(receipts1, ["xd", "worker", "exit"]) ?? -1, 0)?
  expect(has_effect(list_at(receipts1, ["xd", "worker", "effects"]), "worker.launch", "applied"), "r1 xd effects")?
  same("r1 xd lease state", text_at(receipts1, ["xd", "lease", "state"]) ?? "", "free")?
  same_int("r1 xd lease epoch", int_at(receipts1, ["xd", "lease", "epoch"]) ?? -1, 1)?

  let receipts2 = works("receipts two", call(client, 15, "worker_receipts", {cwd: workspace.display(), session_id: CHILD_TWO})?)?
  let got2 = list_at(receipts2, ["rows"])
  same_int("r2 row count", got2.len(), rows_two.len())?
  for index in range(rows_two.len()) {
    same_row(f"r2 row {index}", got2[index], view.fields(rows_two[index]) ?? {})?
  }
  verify_totals("receipts two", got2, json.get(receipts2, ["totals"], null))?
  same_int("r2 input tokens", int_at(receipts2, ["totals", "input_tokens"]) ?? -1, 57)?
  same_int("r2 output tokens", int_at(receipts2, ["totals", "output_tokens"]) ?? -1, 13)?
  same_int("r2 reasoning tokens", int_at(receipts2, ["totals", "reasoning_tokens"]) ?? -1, 1)?
  same_int("r2 cache read", int_at(receipts2, ["totals", "cache_read_tokens"]) ?? -1, 2)?
  same_int("r2 unknown reasoning", int_at(receipts2, ["totals", "unknown", "reasoning_tokens"]) ?? -1, 1)?
  same("r2 xd verdict", text_at(receipts2, ["xd", "worker", "verdict"]) ?? "", "completed")?
  same_int("r2 xd exit", int_at(receipts2, ["xd", "worker", "exit"]) ?? -1, 7)?
  expect(has_effect(list_at(receipts2, ["xd", "worker", "effects"]), "worker.poll", "applied"), "r2 xd poll effect")?
  same("r2 xd lease state", text_at(receipts2, ["xd", "lease", "state"]) ?? "", "held")?
  same_int("r2 xd lease epoch", int_at(receipts2, ["xd", "lease", "epoch"]) ?? -1, 2)?
  same("r2 xd lease holder", text_at(receipts2, ["xd", "lease", "holder"]) ?? "", CHILD_TWO)?
  leave(client)?

  # XFX_XD_STORE wins over XD_STATE_HOME and names the same store.
  var override_env = adapter_env.set("XD_STATE_HOME", (temp / "empty-xd-state").display())
  override_env["XFX_XD_STORE"] = store.display()
  let override_client = start_client(workspace, override_env, DROP_ENV)?
  defer { let _ = override_client.child.cancel(signal: "KILL", kill_after: 1s) }
  let override_receipts = works("override receipts", call(override_client, 16, "worker_receipts", {cwd: workspace.display(), session_id: CHILD_ONE})?)?
  same_int("override rows", list_at(override_receipts, ["rows"]).len(), 3)?
  leave(override_client)
}

proc fake_xd(root: Path, observe_lines: List[Str], show_text: Str) -> Result[Unit, Error] {
  root.mkdir(parents: true)?
  var script = "if args[0] == \"observe\" {\n"
  for line in observe_lines { script += f"  print {json.encode(line)?}\n" }
  script += "} else {\n"
  script += f"  print {json.encode(show_text)?}\n"
  script += "}\n"
  (root / "xd.xsh").write(script, mode: 0o600)?
  Ok(())
}

proc case_errors() -> Result[Unit, Error] {
  let client = start_client(workspace, adapter_env, DROP_ENV)?
  defer { let _ = client.child.cancel(signal: "KILL", kill_after: 1s) }
  fails("unknown id", call(client, 20, "worker_status", {cwd: workspace.display(), session_id: "ffffffffffffffffffffffffffffffff"})?, "unknown child session")?
  fails("invalid id", call(client, 21, "worker_status", {cwd: workspace.display(), session_id: "../escape"})?, "invalid session_id")?
  fails("wrong workspace", call(client, 22, "worker_status", {cwd: other.display(), session_id: CHILD_ONE})?, "not in workspace")?
  leave(client)?

  var missing_xd = adapter_env.set("XD_STATE_HOME", (temp / "empty-xd").display())
  missing_xd["XFX_XD_STORE"] = ""
  let no_xd = start_client(workspace, missing_xd, DROP_ENV)?
  defer { let _ = no_xd.child.cancel(signal: "KILL", kill_after: 1s) }
  fails("missing xd store", call(no_xd, 30, "worker_receipts", {cwd: workspace.display(), session_id: CHILD_ONE})?, "XD store is missing")?
  leave(no_xd)?

  let missing_fx = adapter_env.set("FX_HOME", (temp / "empty-fx").display())
  let no_fx = start_client(workspace, missing_fx, DROP_ENV)?
  defer { let _ = no_fx.child.cancel(signal: "KILL", kill_after: 1s) }
  fails("missing fx store", call(no_fx, 31, "worker_list", {cwd: workspace.display()})?, "FX_HOME session store is missing")?
  leave(no_fx)?

  let bad_xd_src = adapter_env.set("XD_SRC", (temp / "empty-xd-src").display())
  let no_xd_src = start_client(workspace, bad_xd_src, DROP_ENV)?
  defer { let _ = no_xd_src.child.cancel(signal: "KILL", kill_after: 1s) }
  fails("missing xd.xsh", call(no_xd_src, 32, "worker_status", {cwd: workspace.display(), session_id: CHILD_ONE})?, "XD_SRC xd.xsh is missing")?
  leave(no_xd_src)?

  let bad_xfx = adapter_env.set("XFX_EXEC", (temp / "no-such-xfx").display())
  let no_xfx = start_client(workspace, bad_xfx, DROP_ENV)?
  defer { let _ = no_xfx.child.cancel(signal: "KILL", kill_after: 1s) }
  fails("missing xfx", call(no_xfx, 33, "worker_receipts", {cwd: workspace.display(), session_id: CHILD_ONE})?, "xfx executable is missing")?
  leave(no_xfx)?

  var bad_store = adapter_env.set("XD_STATE_HOME", (temp / "empty-xd").display())
  bad_store["XFX_XD_STORE"] = (temp / "missing-store.sqlite").display()
  let no_store = start_client(workspace, bad_store, DROP_ENV)?
  defer { let _ = no_store.child.cancel(signal: "KILL", kill_after: 1s) }
  fails("missing overridden store", call(no_store, 34, "worker_list", {cwd: workspace.display()})?, "XD store is missing")?
  leave(no_store)?

  let foreign_fx = temp / "foreign-fx"
  let foreign_dir = foreign_fx / f"sessions/v2/{CHILD_ONE}"
  foreign_dir.mkdir(parents: true)?
  (foreign_dir / "child.json").write(json.encode({v: 2, parent: PARENT_ONE})? + "\n", mode: 0o600)?
  let foreign = start_client(workspace, adapter_env.set("FX_HOME", foreign_fx.display()), DROP_ENV)?
  defer { let _ = foreign.child.cancel(signal: "KILL", kill_after: 1s) }
  fails("foreign child version", call(foreign, 35, "worker_list", {cwd: workspace.display()})?, "foreign child record version 2")?
  leave(foreign)?

  let incomplete_fx = temp / "incomplete-fx"
  let incomplete_dir = incomplete_fx / f"sessions/v2/{CHILD_ONE}"
  incomplete_dir.mkdir(parents: true)?
  let incomplete = valid_child_record(workspace)
  (incomplete_dir / "child.json").write(json.encode(incomplete.remove("owner"))? + "\n", mode: 0o600)?
  let no_owner = start_client(workspace, adapter_env.set("FX_HOME", incomplete_fx.display()), DROP_ENV)?
  defer { let _ = no_owner.child.cancel(signal: "KILL", kill_after: 1s) }
  fails("missing child field", call(no_owner, 36, "worker_status", {cwd: workspace.display(), session_id: CHILD_ONE})?, "missing field owner")?
  leave(no_owner)?

  let nosession_fx = temp / "nosession-fx"
  let nosession_id = "33333333333333333333333333333333"
  let nosession_dir = nosession_fx / f"sessions/v2/{nosession_id}"
  nosession_dir.mkdir(parents: true)?
  (nosession_dir / "child.json").write(json.encode(valid_child_record(workspace))? + "\n", mode: 0o600)?
  var nosession_env = adapter_env.set("FX_HOME", nosession_fx.display())
  nosession_env["XFX_STATE_HOME"] = (temp / "empty-xfx-state").display()
  let nosession = start_client(workspace, nosession_env, DROP_ENV)?
  defer { let _ = nosession.child.cancel(signal: "KILL", kill_after: 1s) }
  let nosession_list = works("no-session list", call(nosession, 37, "worker_list", {cwd: workspace.display()})?)?
  let nosession_workers = list_at(nosession_list, ["workers"])
  same_int("no-session workers", nosession_workers.len(), 1)?
  expect(json.get(nosession_workers[0], ["totals"], null) == null, "no-session totals must be null")?
  fails("no-session receipts", call(nosession, 38, "worker_receipts", {cwd: workspace.display(), session_id: nosession_id})?, "xfx observe failed")?
  leave(nosession)?

  let bad_xd = temp / "bad-xd"
  bad_xd.mkdir(parents: true)?
  (bad_xd / "xd.xsh").write("print \"not json\"\n", mode: 0o600)?
  let bad_xd_client = start_client(workspace, adapter_env.set("XD_SRC", bad_xd.display()), DROP_ENV)?
  defer { let _ = bad_xd_client.child.cancel(signal: "KILL", kill_after: 1s) }
  fails("malformed xd observe", call(bad_xd_client, 39, "worker_list", {cwd: workspace.display()})?, "XD observe output")?
  leave(bad_xd_client)?

  let wrong_kind_xd = temp / "wrong-kind-xd"
  wrong_kind_xd.mkdir(parents: true)?
  let fake_element = r"""{"task_id":"REPLACE","kind":"xd.lease","version":1,"phase":"done","verdict":"completed","wake_reason":null,"waiting":{"signals":[],"children":[],"deadline":null,"parked":false},"recovery":{"attempts":1,"restarts":0,"generation":1,"fence":1},"effects":[],"revision":1,"checkpoint_digest":null}""".replace("REPLACE", with: f"{lease1}/w1")
  (wrong_kind_xd / "xd.xsh").write("print r\"\"\"" + fake_element + "\"\"\"\n", mode: 0o600)?
  let wrong_kind = start_client(workspace, adapter_env.set("XD_SRC", wrong_kind_xd.display()), DROP_ENV)?
  defer { let _ = wrong_kind.child.cancel(signal: "KILL", kill_after: 1s) }
  fails("wrong xd kind", call(wrong_kind, 48, "worker_list", {cwd: workspace.display()})?, "expected kind xd.worker")?
  leave(wrong_kind)?

  let foreign_state_xd = temp / "foreign-state-xd"
  foreign_state_xd.mkdir(parents: true)?
  let worker_task = f"{lease1}/w1"
  let foreign_element: Map[Any] = {task_id: worker_task, kind: "xd.worker", version: 1, phase: "sleeping", verdict: null,
    wake_reason: null, waiting: {signals: ["cmd-1"], children: [], deadline: null, parked: true},
    recovery: {attempts: 0, restarts: 0, generation: 1, fence: 1}, effects: [], revision: 1, checkpoint_digest: null}
  let foreign_show: Map[Any] = {task: {id: worker_task, kind: "xd.worker", version: 1, phase: "sleeping", verdict: null,
    checkpoint: json.encode({v: 2})?, value: null}, effects: []}
  let element_literal = json.encode(json.encode(foreign_element)?)?
  let show_literal = json.encode(json.encode(foreign_show)?)?
  let foreign_lines = f"if args[0] == \"observe\" {{ print {element_literal} }} else {{ print {show_literal} }}\n"
  (foreign_state_xd / "xd.xsh").write(foreign_lines, mode: 0o600)?
  let foreign_state = start_client(workspace, adapter_env.set("XD_SRC", foreign_state_xd.display()), DROP_ENV)?
  defer { let _ = foreign_state.child.cancel(signal: "KILL", kill_after: 1s) }
  fails("foreign xd state version", call(foreign_state, 49, "worker_status", {cwd: workspace.display(), session_id: CHILD_ONE})?, "field checkpoint has foreign version 2")?
  leave(foreign_state)?

  let non_object_xd = temp / "non-object-xd"
  fake_xd(non_object_xd, ["[1, 2]"], "\"oops\"")?
  let non_object = start_client(workspace, adapter_env.set("XD_SRC", non_object_xd.display()), DROP_ENV)?
  defer { let _ = non_object.child.cancel(signal: "KILL", kill_after: 1s) }
  fails("non-object xd observe line", call(non_object, 50, "worker_list", {cwd: workspace.display()})?, "line 1: expected an object")?
  leave(non_object)?

  let blank_id_xd = temp / "blank-id-xd"
  fake_xd(blank_id_xd, [json.encode({task_id: ""})?], "{}")?
  let blank_id = start_client(workspace, adapter_env.set("XD_SRC", blank_id_xd.display()), DROP_ENV)?
  defer { let _ = blank_id.child.cancel(signal: "KILL", kill_after: 1s) }
  fails("empty xd task id", call(blank_id, 51, "worker_status", {cwd: workspace.display(), session_id: CHILD_ONE})?, "empty task_id")?
  leave(blank_id)?

  let both_xd = temp / "both-state-xd"
  let both_task = f"{lease1}/w1"
  let both_element: Map[Any] = {task_id: both_task, kind: "xd.worker", version: 1, phase: "done", verdict: "completed",
    wake_reason: null, waiting: {signals: [], children: [], deadline: null, parked: false},
    recovery: {attempts: 1, restarts: 0, generation: 1, fence: 1}, effects: [], revision: 2, checkpoint_digest: null}
  let both_show: Map[Any] = {task: {id: both_task, kind: "xd.worker", version: 1, phase: "done", verdict: "completed",
    checkpoint: json.encode({v: 1, phase: "running", pid: 1, start: 1, log: "l", exit: "e", poll_ms: 1000, since: 1, log_bytes: 0, rss_bytes: null, cpu_ms: null, note: null})?,
    value: json.encode({v: 1, phase: "exited", pid: 1, start: 1, exit: 0, log_bytes: 0, rss_bytes: null, cpu_ms: null})?}, effects: []}
  fake_xd(both_xd, [json.encode(both_element)?], json.encode(both_show)?)?
  let both_state = start_client(workspace, adapter_env.set("XD_SRC", both_xd.display()), DROP_ENV)?
  defer { let _ = both_state.child.cancel(signal: "KILL", kill_after: 1s) }
  fails("both checkpoint and outcome", call(both_state, 52, "worker_status", {cwd: workspace.display(), session_id: CHILD_ONE})?, "both a checkpoint and an outcome")?
  leave(both_state)?

  let duplicate_xd = temp / "duplicate-xd"
  fake_xd(duplicate_xd, [json.encode(both_element)?, json.encode(both_element)?], json.encode(both_show)?)?
  let duplicate = start_client(workspace, adapter_env.set("XD_SRC", duplicate_xd.display()), DROP_ENV)?
  defer { let _ = duplicate.child.cancel(signal: "KILL", kill_after: 1s) }
  fails("duplicate xd task", call(duplicate, 53, "worker_status", {cwd: workspace.display(), session_id: CHILD_ONE})?, "duplicate task")?
  leave(duplicate)
}

proc case_bridge_free() -> Result[Unit, Error] {
  expect(harnesses_path.is_file() ?? false, "scratch harnesses.json is missing")?
  let harnesses = match json.decode(harnesses_path.read_text()?) {
    Ok(value) => value,
    Err(error) => { return Err(failed(f"scratch harnesses.json is not JSON: {error.message}")) },
  }
  expect(json.get(harnesses, ["subagent-bridge"], null) == false, "scratch harnesses.json does not disable subagent-bridge")?
  expect(!((workspace / ".work/worker-bridge").exists() ?? false), "scratch workspace has bridge state")?
  let env = adapter_env.set("USR_DELEGATION", "native")
  let client = start_client(workspace, env, DROP_ENV)?
  defer { let _ = client.child.cancel(signal: "KILL", kill_after: 1s) }
  let init = request(client, 40, "initialize", {protocolVersion: "2025-06-18", capabilities: {}})?
  same("bridge-free protocol", text_at(init, ["result", "protocolVersion"]) ?? "", "2025-06-18")?
  same_int("bridge-free tools", list_at(request(client, 41, "tools/list", {})?, ["result", "tools"]).len(), 3)?
  let listed = works("bridge-free list", call(client, 42, "worker_list", {cwd: workspace.display()})?)?
  same_int("bridge-free workers", list_at(listed, ["workers"]).len(), 2)?
  let status = works("bridge-free status", call(client, 43, "worker_status", {cwd: workspace.display(), session_id: CHILD_ONE})?)?
  same("bridge-free status state", text_at(status, ["state"]) ?? "", "completed")?
  let receipts = works("bridge-free receipts", call(client, 44, "worker_receipts", {cwd: workspace.display(), session_id: CHILD_ONE})?)?
  same_int("bridge-free rows", list_at(receipts, ["rows"]).len(), 3)?
  leave(client)?
  expect(!((workspace / ".work/worker-bridge").exists() ?? false), "adapter created .work/worker-bridge")?
  Ok(())
}

var failures = 0
if !xsh_test.report("mcp-handshake-and-tools", case_handshake()) { failures += 1 }
if !xsh_test.report("worker-list-status-and-receipts-from-xfx-xd-records", case_records()) { failures += 1 }
if !xsh_test.report("missing-sources-and-unknown-sessions-are-errors", case_errors()) { failures += 1 }
if !xsh_test.report("bridge-free-witness-answers-without-bridge-state", case_bridge_free()) { failures += 1 }
exit 1 when failures > 0
print "4 cases passed"
