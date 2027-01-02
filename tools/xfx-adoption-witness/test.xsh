##! Bridge-free end-to-end execution witness for the usr XFX/XD retirement (BR-06 XD half, BR-09,
##! BR-10): extracts the packaged XFX archive into a fresh scratch install and drives real scoped
##! children through the packaged `xfx` with `XFX_XD_STORE` set, the subagent bridge unavailable
##! and a loopback provider only, kills the parent while both children are live, has a second
##! parent session take ownership back through `subagent status/answer/steer/wait/cancel`, and
##! reads the durable receipts through the external MCP adapter (`sh tools/session/records-mcp.sh`)
##! with no bridge execution engine. The archive ships its own `xd/` module, so no XD checkout is
##! needed. Prints one PASS line per case and exits non-zero on failure. The archive is the
##! pinned XFX release asset for this host from tools/sync/xfx.pin.json, verified against the
##! pin's size and sha256 and kept under TMPDIR; it must ship `integrations/xd` and `xd/xd.xsh`.

use bytes
use fs
use hash
use json
use net
use process
use time
use view
use witness_inputs
use xsh_test

error WitnessError = Failed(message: Str)

type Ran = {ok: Bool, code: Int, out: Str, err: Str}

type Places = {
  run: Path,
  install: Path,
  home: Path,
  tmp: Path,
  fx: Path,
  xfx_state: Path,
  xd_state: Path,
  store: Path,
  repo: Path,
  driver: Path,
  xd_src: Path,
  git_base: Str,
}

type Side = {job: Str, bodies: List[Str]}

type Client = {child: ProcessHandle, input: Int, home: Path, out: Path, err: Path}

const CHILD_ONE_PROMPT = "child one task"
const CHILD_TWO_PROMPT = "child two task"
const PARENT_A_PROMPT = "start two scoped children"
const PARENT_B_PROMPT = "recover the children"
const QUESTION_TEXT = "is src/a the right scope?"
const ANSWER_TEXT = "yes src/a is your scope"
const STEER_NOTE = "finish lane one"
const CHILD_ONE_RESULT = "child one done"
const PARENT_B_RESULT = "recovered"
const STEERED_CONTENT = "written by child one\n"
const TERMINAL = ["completed", "failed", "cancelled", "refused", "step_limit", "token_limit", "stopped_on"]
const ROW_FIELDS = ["request_id", "purpose", "status", "model", "effort", "input_tokens", "output_tokens",
                    "reasoning_tokens", "cache_read_tokens", "cache_write_tokens", "unknown"]
const TOKEN_FIELDS = ["input_tokens", "output_tokens", "reasoning_tokens", "cache_read_tokens", "cache_write_tokens"]
const DROP_ENV = ["XFX_XD_STORE", "XFX_XD_DIR", "XDG_STATE_HOME", "USR_DELEGATION", "USR_BRIDGE_OWNER_ID",
                  "USR_BRIDGE_OWNER_GENERATION", "USR_NATIVE_PARENT", "XSH_MODULE_PATH", "XSH_PREPARED_CACHE"]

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

proc empty_map() -> Map[Any] {
  var fields: Map[Any] = {}
  fields
}

proc parsed(text: Str) -> Result[Map[Any], Error] {
  let decoded = json.decode(text)?
  match decoded.require(Map[Any]) {
    Ok(fields) => Ok(fields),
    Err(_) => Err(failed(f"expected a JSON object, got {json.encode(text)?}")),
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

# --- environment and command helpers ---------------------------------------------------------------

proc env_xfx(places: Places) -> Map[Bytes] {
  {
    HOME: bytes.from_text(places.home.display()),
    PATH: bytes.from_text("/usr/bin:/bin"),
    TMPDIR: bytes.from_text(places.tmp.display()),
    XDG_CACHE_HOME: bytes.from_text((places.home / ".cache").display()),
    XDG_STATE_HOME: bytes.from_text((places.home / ".local/state").display()),
    FX_HOME: bytes.from_text(places.fx.display()),
    XFX_STATE_HOME: bytes.from_text(places.xfx_state.display()),
    XD_STATE_HOME: bytes.from_text(places.xd_state.display()),
    XFX_XD_STORE: bytes.from_text(places.store.display()),
  }
}

proc env_install(places: Places) -> Map[Bytes] {
  {
    HOME: bytes.from_text(places.home.display()),
    PATH: bytes.from_text("/usr/bin:/bin"),
    TMPDIR: bytes.from_text(places.tmp.display()),
    XDG_CACHE_HOME: bytes.from_text((places.home / ".cache").display()),
    XDG_STATE_HOME: bytes.from_text((places.home / ".local/state").display()),
  }
}

proc run_cli(argv: List[Str], cwd: Path, env_map: Map[Bytes], limit: Duration = 120s) -> Result[Ran, Error] {
  let plan = process.command_argv(argv[0], argv, cwd:, stdin: p"/dev/null", env: env_map, env_clear: true, timeout: limit)?
  let captured = match process.capture(plan, max_output: 4194304) {
    Ok(found) => found,
    Err(cause) => { return Err(failed(f"{argv[0]} could not run ({cause.message})")) },
  }
  let code = if captured.status.signaled() { 0 - (captured.status.signal_number() ?? 0) } else { captured.status.exit_code() ?? 1 }
  Ok(Ran(ok: captured.status.ok, code:, out: captured.stdout.utf8() ?? "", err: captured.stderr.utf8() ?? ""))
}

proc spawn_command(argv: List[Str], cwd: Path, env_map: Map[Bytes], out: Path, err: Path) -> Result[ProcessHandle, Error] {
  let spawned = spawn process.command_argv(argv[0], argv, cwd:, stdin: p"/dev/null", env: env_map, env_clear: true, stdout: out, stderr: err)
  match spawned {
    Ok(found) => Ok(found),
    Err(cause) => Err(failed(f"{argv[0]} could not start: {cause.message}")),
  }
}

proc xd_run(places: Places, words: List[Str]) -> Result[Ran, Error] {
  let argv = [f"{places.install}/bin/xsh", f"{places.install}/xd/xd.xsh", @words]
  run_cli(argv, places.home, env_install(places))
}

proc xd_ok(places: Places, words: List[Str]) -> Result[Str, Error] {
  let ran = xd_run(places, words)?
  if !ran.ok { return Err(failed(f"xd.xsh {words[0]} failed ({ran.code}): {ran.err.trim()}")) }
  Ok(ran.out.trim())
}

proc xd_task(places: Places, task: Str) -> Result[Map[Any], Error] {
  let out = xd_ok(places, ["show", places.store.display(), task])?
  let doc = parsed(out)?
  guard let row = view.fields(doc.get("task") ?? null) else {
    return Err(failed(f"xd.xsh show {task} returned no task row: {out}"))
  }
  Ok(row)
}

proc optional_state(row: Map[Any], key: Str) -> Result[Map[Any]?, Error] {
  let raw = row.get(key) ?? null
  if raw == null { return Ok(null) }
  guard let text = view.string(raw) else { return Err(failed(f"field {key} is not text: {json.encode(row)?}")) }
  Ok(parsed(text)?)
}

proc observe_session(places: Places, id: Str) -> Result[Map[Any], Error] {
  let argv = [f"{places.install}/xfx", "observe", "--json", "--session", id]
  let ran = run_cli(argv, places.repo, env_xfx(places))?
  if !ran.ok { return Err(failed(f"xfx observe --session {id} failed ({ran.code}): {ran.err.trim()}")) }
  parsed(ran.out.trim())
}

proc ask_argv(places: Places, prompt: Str, timeout: Str) -> List[Str] {
  [f"{places.install}/xfx", "ask", "--provider", "omlx", "--model", "local-model", "--json", "--no-save",
   "--timeout", timeout, "--", prompt]
}

# --- file and record helpers -----------------------------------------------------------------------

proc read_vars(driver: Path) -> Result[Map[Any], Error] {
  let path = driver / "vars.json"
  if !(path.exists() ?? false) { return Ok(empty_map()) }
  let text = path.read_text()?
  parsed(text)
}

proc var_text(vars: Map[Any], key: Str) -> Str {
  view.text_member(vars, key) ?? ""
}

proc var_int(vars: Map[Any], key: Str) -> Int {
  view.integer(vars.get(key) ?? null) ?? 0
}

proc set_var(driver: Path, key: Str, value: Any) -> Result[Unit, Error] {
  var vars = read_vars(driver)?
  vars[key] = value
  (driver / "vars.json").write_atomic(json.encode(vars)?)?
  Ok(())
}

proc wait_file(path: Path, ms: Int) -> Result[Unit, Error] {
  let deadline = (time.monotonic() ?? 0) + ms * 1000000
  loop {
    return Ok(()) when path.exists() ?? false
    fail f"{path.display()} did not appear within {ms} ms" if (time.monotonic() ?? 0) >= deadline
    time.sleep(25ms)
  }
}

proc child_record(fx: Path, id: Str) -> Result[Map[Any], Error] {
  let path = fx / f"sessions/v2/{id}/child.json"
  if !(path.is_file() ?? false) { return Err(failed(f"no child record at {path.display()}")) }
  parsed(path.read_text()?)
}

proc wait_child_state(fx: Path, id: Str, states: List[Str], ms: Int) -> Result[Map[Any], Error] {
  let deadline = (time.monotonic() ?? 0) + ms * 1000000
  loop {
    let record = child_record(fx, id)?
    let state = view.text_member(record, "state") ?? ""
    return Ok(record) when state in states
    fail f"child {id} stayed {state}: {json.encode(record)?}" if (time.monotonic() ?? 0) >= deadline
    time.sleep(25ms)
  }
}

proc wait_child_terminal(fx: Path, id: Str, ms: Int) -> Result[Map[Any], Error> {
  wait_child_state(fx, id, TERMINAL, ms)
}

proc child_for_prompt(fx: Path, prompt: Str) -> Result[Str, Error] {
  let base = fx / "sessions/v2"
  if !(base.is_dir() ?? false) { return Err(failed(f"no child session store at {base.display()}")) }
  var found: List[Str] = []
  for entry in fs.children(base)? {
    if entry.kind != "dir" { continue }
    let path = base / f"{entry.name}/child.json"
    if !(path.is_file() ?? false) { continue }
    let record = parsed(path.read_text()?)?
    if view.text_member(record, "prompt") == prompt { found += [entry.name] }
  }
  if found.len() != 1 {
    return Err(failed(f"expected one child for prompt {json.encode(prompt)?}, found {found.len()}"))
  }
  Ok(found[0])
}

proc admission_lease(worktree: Str) -> Result[Str, Error] {
  Ok(f"w_{hash.sha256(bytes.from_text(worktree)).hex()[..48]}")
}

proc alive(pid: Int, start_ms: Int) -> Result[Bool, Error] {
  for row in process.list()? {
    if row.pid == pid {
      if row.status.starts_with("Z") or row.status.starts_with("X") { return Ok(false) }
      return Ok(row.start_time_ms == start_ms)
    }
  }
  Ok(false)
}

proc process_status(pid: Int) -> Result[Str, Error] {
  for row in process.list()? {
    if row.pid == pid { return Ok(row.status) }
  }
  Ok("")
}

proc wait_process_status(pid: Int, want: Str, ms: Int) -> Result[Str, Error] {
  let deadline = (time.monotonic() ?? 0) + ms * 1000000
  loop {
    let status = process_status(pid)?
    return Ok(status) when status.starts_with(want)
    fail f"process {pid} status stayed {json.encode(status)?}, not {json.encode(want)?}" if (time.monotonic() ?? 0) >= deadline
    time.sleep(25ms)
  }
}

proc find_named(root: Path, name: Str, depth: Int) -> Result[Bool, Error] {
  if depth == 0 { return Ok(false) }
  if !(root.is_dir() ?? false) { return Ok(false) }
  for entry in fs.children(root)? {
    if entry.name == name { return Ok(true) }
    if entry.kind == "dir" {
      if find_named(root / entry.name, name, depth - 1)? { return Ok(true) }
    }
  }
  Ok(false)
}

# --- provider request helpers ----------------------------------------------------------------------

proc model_of(body: Str) -> Result[Str, Error] {
  let fields = parsed(body)?
  guard let model = view.text_member(fields, "model") else { return Err(failed("the provider request has no model")) }
  Ok(model)
}

proc first_message_text(body: Str) -> Result[Str, Error] {
  let fields = parsed(body)?
  let rows = view.elements(fields.get("messages") ?? null)
  if rows.is_empty() { return Err(failed("the provider request has no messages")) }
  if view.text_member(rows[0], "role") != "system" { return Err(failed("the first provider message is not the system message")) }
  guard let content = view.text_member(rows[0], "content") else { return Err(failed("the system message has no text")) }
  Ok(content)
}

proc last_message_text(body: Str) -> Result[Str, Error] {
  let fields = parsed(body)?
  let rows = view.elements(fields.get("messages") ?? null)
  if rows.is_empty() { return Err(failed("the provider request has no messages")) }
  guard let content = view.text_member(rows[-1], "content") else { return Err(failed("the last provider message has no text")) }
  Ok(content)
}

proc last_tool_json(body: Str) -> Result[Map[Any], Error] {
  let fields = parsed(body)?
  let rows = view.elements(fields.get("messages") ?? null)
  if rows.is_empty() { return Err(failed("the provider request has no messages")) }
  let role = view.text_member(rows[-1], "role") ?? ""
  if role != "tool" { return Err(failed(f"the last provider message is {role}, not a tool result")) }
  guard let content = view.text_member(rows[-1], "content") else { return Err(failed("the tool result has no text")) }
  parsed(content)
}

# --- loopback provider and its scripted responses --------------------------------------------------

proc read_request(peer: TcpConnection) -> Result[Str, Error] {
  var raw = b""
  while net.parse_request_head(raw)? == null {
    let part = peer.recv(8192)?
    assert !part.is_empty()
    raw = bytes.concat([raw, part])
  }
  guard let head = net.parse_request_head(raw)? else { fail "missing request" }
  let sizes = [h.value as Int for h in head.headers if h.name.lower() == "content-length"]
  var body = raw[head.consumed..]
  while body.len() < sizes[0] {
    let part = peer.recv(8192)?
    assert !part.is_empty()
    body = bytes.concat([body, part])
  }
  body.utf8()
}

proc sse(rows: List[Any]) -> Result[Str, Error] {
  let parts = [f"data: {json.encode(row)?}" for row in rows]
  Ok(parts.join("\n\n") + "\n\ndata: [DONE]\n\n")
}

proc text_sse(text: Str, model: Str) -> Result[Str, Error] {
  sse([
    {id: "chat-local", model: model, choices: [{index: 0, delta: {role: "assistant", content: text}, finish_reason: null}]},
    {id: "chat-local", model: model, choices: [{index: 0, delta: {}, finish_reason: "stop"}]},
    {id: "chat-local", model: model, choices: [], usage: {prompt_tokens: 9, completion_tokens: 3, total_tokens: 12}},
  ])
}

proc tool_sse(id: Str, name: Str, arguments: Str, model: Str) -> Result[Str, Error] {
  let entry = {index: 0, id: id, type: "function", function: {name: name, arguments: arguments}}
  sse([
    {id: id, model: model, choices: [{index: 0, delta: {tool_calls: [entry]}, finish_reason: null}]},
    {id: id, model: model, choices: [{index: 0, delta: {}, finish_reason: "tool_calls"}]},
    {id: id, model: model, choices: [], usage: {prompt_tokens: 8, completion_tokens: 2, total_tokens: 10}},
  ])
}

proc answer(peer: TcpConnection, response: Str) {
  let _ = peer.send(b"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n")
  let _ = peer.send(bytes.from_text(response))
  let _ = peer.close()
}

proc build_parents() -> Result[List[Str], Error] {
  let admission_one: Map[Any] = {writable_paths: ["src/a/"], attempt_limit: 1, acceptance_proof: "src/a/out.txt written", stop_on: "scope violation"}
  let admission_two: Map[Any] = {writable_paths: ["src/b/"], attempt_limit: 1}
  Ok([
    tool_sse("call-p-0", "subagent", json.encode({action: "start", prompt: CHILD_ONE_PROMPT, admission: admission_one})?, "local-model")?,
    tool_sse("call-p-1", "subagent", json.encode({action: "start", prompt: CHILD_TWO_PROMPT, admission: admission_two})?, "local-model")?,
    "hold",
    tool_sse("call-p-3", "subagent", json.encode({action: "status", session: "@CHILD1@"})?, "local-model")?,
    tool_sse("call-p-4", "subagent", json.encode({action: "status", session: "@CHILD2@"})?, "local-model")?,
    tool_sse("call-p-5", "subagent", json.encode({action: "answer", session: "@CHILD1@", question: "@QID1@", text: ANSWER_TEXT})?, "local-model")?,
    tool_sse("call-p-6", "subagent", json.encode({action: "steer", session: "@CHILD1@", text: STEER_NOTE})?, "local-model")?,
    tool_sse("call-p-7", "subagent", json.encode({action: "wait", session: "@CHILD1@", timeout_seconds: 180})?, "local-model")?,
    tool_sse("call-p-8", "subagent", json.encode({action: "cancel", session: "@CHILD2@"})?, "local-model")?,
    text_sse(PARENT_B_RESULT, "local-model")?,
  ])
}

proc steer_queued(fx: Path, id: Str) -> Bool {
  let path = fx / f"sessions/v2/{id}/child.json"
  let text = match path.read_text() {
    Ok(found) => found,
    Err(_) => { return false },
  }
  let decoded = match json.decode(text) {
    Ok(value) => value,
    Err(_) => { return false },
  }
  if let fields = view.fields(decoded) {
    let queued = view.integer(fields.get("steer_count") ?? null) ?? 0
    return queued >= 1
  }
  false
}

# Serve the scripted loopback provider until the driver writes `<driver>/done`: parent requests consume
# `build_parents()` in order with `@NAME@` placeholders substituted from `<driver>/vars.json`, and
# the "hold" plan leaves the connection unanswered. Child one's requests are answered with a question
# tool call, then a held second request released once parent B's steer note is queued (answered with a
# write_file call), then the final text; child two's first request is held until the witness ends.
proc serve(listener: TcpListener, places: Places) -> Result[List[Str], Error] {
  let parents = build_parents()?
  let requests = places.driver / "requests"
  let done = places.driver / "done"
  let deadline = (time.monotonic() ?? 0) + 360000000000
  var parent_index = 0
  var child1_index = 0
  var child2_index = 0
  var child1_hold: TcpConnection? = null
  var held: List[TcpConnection] = []
  loop {
    break when done.exists() ?? false
    fail "witness provider timed out" if (time.monotonic() ?? 0) >= deadline
    if let peer = child1_hold {
      let vars = read_vars(places.driver)?
      let child1 = var_text(vars, "CHILD1")
      if !child1.is_empty() and steer_queued(places.fx, child1) {
        let _ = (places.driver / "c1-1.released").write_atomic("1")
        answer(peer, tool_sse("call-c1-1", "write_file", json.encode({path: "src/a/out.txt", content: STEERED_CONTENT})?, "child-model")?)
        child1_hold = null
      }
    }
    match listener.accept(timeout: 100ms) {
      Err(problem) => {
        continue when problem is Timeout
        return Err(failed(f"provider accept failed: {problem.message}"))
      }
      Ok(peer) => {
        let body = read_request(peer)?
        let model = model_of(body)?
        if model == "child-model" {
          if CHILD_ONE_PROMPT in body {
            let index = child1_index
            child1_index += 1
            (requests / f"c1-{index}.json").write(body)?
            if index == 0 {
              answer(peer, tool_sse("call-c1-0", "question", json.encode({text: QUESTION_TEXT})?, "child-model")?)
              let _ = (places.driver / "c1-0.seen").write_atomic("1")
            } else if index == 1 {
              let _ = (places.driver / "c1-1.seen").write_atomic("1")
              child1_hold = peer
            } else if index == 2 {
              answer(peer, text_sse(CHILD_ONE_RESULT, "child-model")?)
              let _ = (places.driver / "c1-2.seen").write_atomic("1")
            } else {
              fail f"unexpected child one provider request {index}"
            }
          } else if CHILD_TWO_PROMPT in body {
            let index = child2_index
            child2_index += 1
            fail f"unexpected child two provider request {index}" unless index == 0
            (requests / f"c2-{index}.json").write(body)?
            let _ = (places.driver / "c2-0.seen").write_atomic("1")
            held += [peer]
          } else {
            fail "unexpected child provider request for another prompt"
          }
        } else if model == "local-model" {
          let index = parent_index
          parent_index += 1
          (requests / f"p-{index}.json").write(body)?
          fail f"unexpected parent provider request {index}" unless index < parents.len()
          let plan = parents[index]
          if plan == "hold" {
            let _ = (places.driver / f"p-{index}.seen").write_atomic("1")
            held += [peer]
          } else {
            var response = plan
            let vars = read_vars(places.driver)?
            for {key, value} in vars {
              if let text = view.string(value) { response = response.replace(f"@{key}@", with: text) }
            }
            answer(peer, response)
          }
        } else {
          fail f"unexpected provider model {model}"
        }
      }
    }
  }
  for peer in held { let _ = peer.close() }
  Ok([f"{parent_index}", f"{child1_index}", f"{child2_index}"])
}

# --- MCP client over stdio -------------------------------------------------------------------------

proc start_client(places: Places, overlay: Map[Str], drop: List[Str]) -> Result[Client, Error] {
  let client_home = places.driver / "mcp-client"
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
  let adapter = ["/bin/sh", (places.run / "tools/session/records-mcp.sh").display()]
  let words = ["/usr/bin/env"] + unset + adapter
  let child = match spawn process.command_argv(words[0], words, cwd: places.repo, env: encoded(overlay), stdin: pipe,
                                               stdout: out, stderr: err) {
    Ok(found) => found,
    Err(error) => {
      let _ = unix.close_fd(input)
      return Err(failed(error.message))
    },
  }
  Ok(Client(child:, input:, home: client_home, out:, err:))
}

proc send(client: Client, message: Map[Any]) -> Result[Unit, Error] {
  unix.write_all_fd(client.input, bytes.from_text(json.encode(message)? + "\n"))?
  Ok(())
}

proc answer_of(client: Client, id: Int) -> Result[Map[Any], Error] {
  for _ in range(1500) {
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
  answer_of(client, id)
}

proc call(client: Client, id: Int, name: Str, arguments: Any) -> Result[Map[Any], Error] {
  request(client, id, "tools/call", {name: name, arguments: arguments})
}

proc tool_text(message: Map[Any]) -> Result[Str, Error] {
  let result = view.fields(message.get("result") ?? null) ?? empty_map()
  let content = view.elements(result.get("content") ?? null)
  if content.is_empty() { return Err(failed(f"tool result has no content: {json.encode(message)?}")) }
  guard let text = view.text_member(content[0], "text") else {
    return Err(failed(f"tool result has no text: {json.encode(message)?}"))
  }
  Ok(text)
}

proc works(label: Str, message: Map[Any]) -> Result[Any, Error] {
  let result = view.fields(message.get("result") ?? null) ?? empty_map()
  if view.is_true(result.get("isError") ?? null) {
    let text = tool_text(message) ?? { |_| "" }
    return Err(failed(f"{label}: {text}"))
  }
  let text = tool_text(message)?
  match json.decode(text) {
    Ok(value) => Ok(value),
    Err(error) => Err(failed(f"{label}: result is not JSON: {error.message}: {text}")),
  }
}

proc leave(client: Client) -> Result[Unit, Error] {
  unix.close_fd(client.input)?
  let stderr = if client.err.exists() ?? false { client.err.read_text() ?? "" } else { "" }
  let status = xsh_test.reaped([client.child], 20s)?
  xsh_test.same_int(f"client exit ({stderr.trim()})", status.exit_code() ?? -1, 0)?
  Ok(())
}

proc row_for(rows: List[Any], id: Str) -> Result[Any, Error] {
  for row in rows {
    if view.text_member(row, "session") == id { return Ok(row) }
  }
  Err(failed(f"worker list has no row for {id}: {json.encode(rows)?}"))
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

proc same_row(label: Str, got: Any, want: Any) -> Result[Unit, Error] {
  for field in ROW_FIELDS {
    same(f"{label}.{field}", json.encode(view.member(got, field)) ?? "", json.encode(view.member(want, field)) ?? "")?
  }
  Ok(())
}

# --- shared assertions -----------------------------------------------------------------------------

proc check_admitted_child(label: Str, id: Str, record: Map[Any], places: Places, writable: Str) -> Result[Map[Any], Error] {
  let short = id[..12]
  let state = view.text_member(record, "state") ?? ""
  expect(state == "running" or state == "question", f"{label}: state {state}, expected running or question: {json.encode(record)?}")?
  expect(view.integer(record.get("attempts") ?? null) == 1, f"{label}: attempts is not 1: {json.encode(record)?}")?
  let worktree = view.text_member(record, "worktree") ?? ""
  expect(worktree.ends_with(f"/.work/wt/child-{short}"), f"{label}: worktree {json.encode(worktree)?}")?
  let branch = view.text_member(record, "branch") ?? ""
  same(f"{label} branch", branch, f"child/{short}")?
  let lease = admission_lease(worktree)?
  same(f"{label} lease", view.text_member(record, "lease") ?? "", lease)?
  same_int(f"{label} lease_epoch", view.integer(record.get("lease_epoch") ?? null) ?? -1, 1)?
  same(f"{label} worker", view.text_member(record, "worker") ?? "", f"{lease}/w-1")?
  same(f"{label} base_revision", view.text_member(record, "base_revision") ?? "", places.git_base)?
  let writable_paths = [view.string(item) ?? "" for item in view.elements(record.get("writable_paths") ?? null)]
  same(f"{label} writable_paths", writable_paths.join(","), writable)?
  same(f"{label} workspace", view.text_member(record, "workspace") ?? "", places.repo.display())?
  Ok({id: id, worktree: worktree, branch: branch, lease: lease, worker: f"{lease}/w-1"})
}

proc check_lease_held(places: Places, label: Str, lease: Str, holder: Str, epoch: Int) -> Result[Map[Any], Error] {
  let row = xd_task(places, lease)?
  same(f"{label} kind", view.text_member(row, "kind") ?? "", "xd.lease")?
  expect(view.text_member(row, "phase") != "done", f"{label}: the lease record ended: {json.encode(row)?}")?
  guard let state = optional_state(row, "checkpoint")? else { return Err(failed(f"{label}: the lease has no checkpoint: {json.encode(row)?}")) }
  same(f"{label} state", view.text_member(state, "state") ?? "", "held")?
  same(f"{label} holder", view.text_member(state, "holder") ?? "", holder)?
  same_int(f"{label} epoch", view.integer(state.get("epoch") ?? null) ?? -1, epoch)?
  Ok(state)
}

proc check_lease_free(places: Places, label: Str, lease: Str, epoch: Int) -> Result[Map[Any], Error] {
  let row = xd_task(places, lease)?
  same(f"{label} kind", view.text_member(row, "kind") ?? "", "xd.lease")?
  guard let state = optional_state(row, "checkpoint")? else { return Err(failed(f"{label}: the lease has no checkpoint: {json.encode(row)?}")) }
  same(f"{label} state", view.text_member(state, "state") ?? "", "free")?
  expect(view.text_member(state, "holder") == null, f"{label}: holder is not clear: {json.encode(state)?}")?
  same_int(f"{label} epoch", view.integer(state.get("epoch") ?? null) ?? -1, epoch)?
  Ok(state)
}

proc check_worker_running(places: Places, label: Str, worker: Str) -> Result[Map[Any], Error] {
  let row = xd_task(places, worker)?
  same(f"{label} kind", view.text_member(row, "kind") ?? "", "xd.worker")?
  expect(view.text_member(row, "phase") != "done", f"{label}: the worker already ended: {json.encode(row)?}")?
  guard let state = optional_state(row, "checkpoint")? else { return Err(failed(f"{label}: the worker has no checkpoint: {json.encode(row)?}")) }
  same(f"{label} phase", view.text_member(state, "phase") ?? "", "running")?
  expect((view.integer(state.get("pid") ?? null) ?? 0) > 0, f"{label}: worker has no pid: {json.encode(state)?}")?
  expect(view.integer(state.get("start") ?? null) != null, f"{label}: worker has no start identity: {json.encode(state)?}")?
  Ok(state)
}

proc check_worker_exited(places: Places, label: Str, worker: Str, want_exit: Int) -> Result[Unit, Error] {
  let row = xd_task(places, worker)?
  same(f"{label} task phase", view.text_member(row, "phase") ?? "", "done")?
  same(f"{label} verdict", view.text_member(row, "verdict") ?? "", "completed")?
  guard let outcome = optional_state(row, "value")? else { return Err(failed(f"{label}: the worker has no outcome: {json.encode(row)?}")) }
  same(f"{label} outcome phase", view.text_member(outcome, "phase") ?? "", "exited")?
  same_int(f"{label} exit", view.integer(outcome.get("exit") ?? null) ?? -1, want_exit)?
  Ok(())
}

proc check_worker_cancelled(places: Places, label: Str, worker: Str) -> Result[Unit, Error] {
  let row = xd_task(places, worker)?
  same(f"{label} task phase", view.text_member(row, "phase") ?? "", "done")?
  same(f"{label} verdict", view.text_member(row, "verdict") ?? "", "cancelled")?
  guard let outcome = optional_state(row, "value")? else { return Err(failed(f"{label}: the worker has no outcome: {json.encode(row)?}")) }
  let phase = view.text_member(outcome, "phase") ?? ""
  expect(phase == "stopped" or phase == "exited", f"{label}: outcome phase {phase}: {json.encode(outcome)?}")?
  expect(view.is_true(outcome.get("stopped") ?? null) or view.is_true(outcome.get("gone") ?? null),
    f"{label}: the cancelled worker was neither stopped nor gone: {json.encode(outcome)?}")?
  Ok(())
}

# --- cases ------------------------------------------------------------------------------------------

proc case_admitted(places: Places) -> Result[Unit, Error] {
  let child1 = child_for_prompt(places.fx, CHILD_ONE_PROMPT)?
  let child2 = child_for_prompt(places.fx, CHILD_TWO_PROMPT)?
  expect(child1 != child2, "the two children share a session id")?
  let record1 = child_record(places.fx, child1)?
  let record2 = child_record(places.fx, child2)?
  let parent_a = view.text_member(record1, "parent") ?? ""
  expect(rx"^[0-9a-f]{32}$".matches(parent_a), f"parent A session id {json.encode(parent_a)?}")?
  same("child two parent", view.text_member(record2, "parent") ?? "", parent_a)?
  same("child one owner", view.text_member(record1, "owner") ?? "", parent_a)?
  same("child two owner", view.text_member(record2, "owner") ?? "", parent_a)?
  let admitted1 = check_admitted_child("child one", child1, record1, places, "src/a/")?
  let admitted2 = check_admitted_child("child two", child2, record2, places, "src/b/")?
  # the XD store holds both leases and both running workers
  let state1 = check_lease_held(places, "lease one admitted", var_text(admitted1, "lease"), child1, 1)?
  same("lease one target", view.text_member(state1, "target") ?? "", places.repo.display())?
  same("lease one base", view.text_member(state1, "base") ?? "", places.git_base)?
  same("lease one branch", view.text_member(state1, "branch") ?? "", var_text(admitted1, "branch"))?
  same("lease one writable", [view.string(item) ?? "" for item in view.elements(state1.get("writable") ?? null)].join(","), "src/a/")?
  let state2 = check_lease_held(places, "lease two admitted", var_text(admitted2, "lease"), child2, 1)?
  same("lease two target", view.text_member(state2, "target") ?? "", places.repo.display())?
  same("lease two branch", view.text_member(state2, "branch") ?? "", var_text(admitted2, "branch"))?
  same("lease two writable", [view.string(item) ?? "" for item in view.elements(state2.get("writable") ?? null)].join(","), "src/b/")?
  let worker_state1 = check_worker_running(places, "worker one admitted", var_text(admitted1, "worker"))?
  let worker_state2 = check_worker_running(places, "worker two admitted", var_text(admitted2, "worker"))?
  # xd list --all and observe see the two leases and the two workers
  let listed = xd_ok(places, ["list", places.store.display(), "--all"])?
  var leases = 0
  var workers = 0
  for line in listed.lines() {
    if line.trim().is_empty() { continue }
    let row = parsed(line)?
    let kind = view.text_member(row, "kind") ?? ""
    if kind == "xd.lease" { leases += 1 }
    if kind == "xd.worker" { workers += 1 }
  }
  same_int("xd list leases", leases, 2)?
  same_int("xd list workers", workers, 2)?
  let observed = xd_ok(places, ["observe", places.store.display(), "--jsonl"])?
  var observed_leases = 0
  var observed_workers = 0
  for line in observed.lines() {
    if line.trim().is_empty() { continue }
    let element = parsed(line)?
    let kind = view.text_member(element, "kind") ?? ""
    if kind == "xd.lease" { observed_leases += 1 }
    if kind == "xd.worker" { observed_workers += 1 }
  }
  same_int("xd observe leases", observed_leases, 2)?
  same_int("xd observe workers", observed_workers, 2)?
  # hand the discovered identities to the later phases
  set_var(places.driver, "CHILD1", child1)?
  set_var(places.driver, "CHILD2", child2)?
  set_var(places.driver, "PARENT_A", parent_a)?
  set_var(places.driver, "TREE1", var_text(admitted1, "worktree"))?
  set_var(places.driver, "TREE2", var_text(admitted2, "worktree"))?
  set_var(places.driver, "BRANCH1", var_text(admitted1, "branch"))?
  set_var(places.driver, "LEASE1", var_text(admitted1, "lease"))?
  set_var(places.driver, "LEASE2", var_text(admitted2, "lease"))?
  set_var(places.driver, "WORKER1", var_text(admitted1, "worker"))?
  set_var(places.driver, "WORKER2", var_text(admitted2, "worker"))?
  set_var(places.driver, "PID1", view.integer(worker_state1.get("pid") ?? null) ?? 0)?
  set_var(places.driver, "START1", view.integer(worker_state1.get("start") ?? null) ?? 0)?
  set_var(places.driver, "PID2", view.integer(worker_state2.get("pid") ?? null) ?? 0)?
  set_var(places.driver, "START2", view.integer(worker_state2.get("start") ?? null) ?? 0)?
  Ok(())
}

proc case_children_waiting(places: Places) -> Result[Unit, Error] {
  let vars = read_vars(places.driver)?
  let child1 = var_text(vars, "CHILD1")
  let child2 = var_text(vars, "CHILD2")
  # child one calls the question tool and blocks in state question
  let record1 = wait_child_state(places.fx, child1, ["question"], 40000)?
  guard let pending = view.fields(record1.get("question") ?? null) else {
    return Err(failed(f"child one has no pending question: {json.encode(record1)?}"))
  }
  let qid = view.text_member(pending, "id") ?? ""
  expect(rx"^[0-9a-f]{1,64}$".matches(qid), f"child one question id {json.encode(qid)?}")?
  same("child one question text", view.text_member(pending, "text") ?? "", QUESTION_TEXT)?
  expect(view.integer(pending.get("asked_at") ?? null) != null, "child one question has no asked_at")?
  expect((pending.get("answered_at") ?? null) == null, "child one question is already answered")?
  # child two is held on its first provider request and stays running
  wait_file(places.driver / "c2-0.seen", 40000)?
  let record2 = child_record(places.fx, child2)?
  same("child two state", view.text_member(record2, "state") ?? "", "running")?
  # the child request carried the question tool and the worktree admission block
  let request1 = (places.driver / "requests/c1-0.json").read_text()?
  same("child one request model", model_of(request1)?, "child-model")?
  same("child one request prompt", last_message_text(request1)?, CHILD_ONE_PROMPT)?
  let system1 = first_message_text(request1)?
  expect(system1.find("[Worktree admission]") != null, "child one request lacks the admission block")?
  expect(system1.find("src/a/") != null, "child one request lacks its writable scope")?
  expect(request1.find("\"name\":\"question\"") != null, "child one request lacks the question tool schema")?
  let request2 = (places.driver / "requests/c2-0.json").read_text()?
  same("child two request model", model_of(request2)?, "child-model")?
  same("child two request prompt", last_message_text(request2)?, CHILD_TWO_PROMPT)?
  let system2 = first_message_text(request2)?
  expect(system2.find("[Worktree admission]") != null, "child two request lacks the admission block")?
  expect(system2.find("src/b/") != null, "child two request lacks its writable scope")?
  # both detached workers are alive while the parent blocks on its held request
  expect(alive(var_int(vars, "PID1"), var_int(vars, "START1"))?, "child one worker is not alive")?
  expect(alive(var_int(vars, "PID2"), var_int(vars, "START2"))?, "child two worker is not alive")?
  let _ = check_lease_held(places, "lease one waiting", var_text(vars, "LEASE1"), child1, 1)?
  let _ = check_lease_held(places, "lease two waiting", var_text(vars, "LEASE2"), child2, 1)?
  set_var(places.driver, "QID1", qid)?
  Ok(())
}

proc case_parent_killed(places: Places, parent_a: ProcessHandle) -> Result[Unit, Error] {
  let vars = read_vars(places.driver)?
  let child1 = var_text(vars, "CHILD1")
  let child2 = var_text(vars, "CHILD2")
  # SIGKILL the parent while both children are live
  xsh_test.send_signal(parent_a.pid, "KILL")?
  let finished = process.wait_timeout([parent_a], 15s)?
  guard let reaped = finished else { return Err(failed("parent A did not exit after SIGKILL")) }
  expect(reaped.status.signaled(), f"parent A ended without a signal: exit {reaped.status.exit_code() ?? -1}")?
  same_int("parent A killed by SIGKILL", reaped.status.signal_number() ?? 0, 9)?
  # the detached xd.worker processes keep running and the children stay live
  expect(alive(var_int(vars, "PID1"), var_int(vars, "START1"))?, "child one worker exited when the parent was killed")?
  expect(alive(var_int(vars, "PID2"), var_int(vars, "START2"))?, "child two worker exited when the parent was killed")?
  let record1 = child_record(places.fx, child1)?
  same("child one state after parent kill", view.text_member(record1, "state") ?? "", "question")?
  let record2 = child_record(places.fx, child2)?
  same("child two state after parent kill", view.text_member(record2, "state") ?? "", "running")?
  let _ = check_lease_held(places, "lease one after parent kill", var_text(vars, "LEASE1"), child1, 1)?
  let _ = check_lease_held(places, "lease two after parent kill", var_text(vars, "LEASE2"), child2, 1)?
  let _ = check_worker_running(places, "worker one after parent kill", var_text(vars, "WORKER1"))?
  let _ = check_worker_running(places, "worker two after parent kill", var_text(vars, "WORKER2"))?
  # Suspend child two's runner so it cannot observe a cancel marker while still holding its lease
  # and worker record; parent B's cancel then takes the adapter's compensating stop by identity.
  guard let runner2 = view.fields(record2.get("run") ?? null) else {
    return Err(failed(f"child two has no recorded runner identity: {json.encode(record2)?}"))
  }
  let runner_pid = view.integer(runner2.get("pid") ?? null) ?? 0
  let runner_start = view.integer(runner2.get("start_ms") ?? null) ?? 0
  expect(runner_pid > 0 and runner_start > 0, f"child two runner identity: {json.encode(runner2)?}")?
  xsh_test.send_signal(runner_pid, "STOP")?
  let _ = wait_process_status(runner_pid, "T", 10000)?
  set_var(places.driver, "RUNNER2", runner_pid)?
  Ok(())
}

proc case_parent_b_recovers(places: Places) -> Result[Unit, Error] {
  let vars = read_vars(places.driver)?
  let child1 = var_text(vars, "CHILD1")
  let child2 = var_text(vars, "CHILD2")
  let parent_a = var_text(vars, "PARENT_A")
  let qid = var_text(vars, "QID1")
  let worker1 = var_text(vars, "WORKER1")
  let out = places.driver / "parent-b.out"
  let err = places.driver / "parent-b.err"
  let parent_b = spawn_command(ask_argv(places, PARENT_B_PROMPT, "240"), places.repo, env_xfx(places), out, err)?
  defer { let _ = parent_b.cancel(signal: "KILL", kill_after: 500ms) }
  let finished = process.wait_timeout([parent_b], 240s)?
  let stderr_text = if err.exists() ?? false { (err.read_text() ?? "").trim() } else { "" }
  guard let reaped = finished else { return Err(failed(f"parent B did not finish: {stderr_text}")) }
  same_int(f"parent B exit ({stderr_text})", reaped.status.exit_code() ?? -1, 0)?
  let stdout_text = if out.exists() ?? false { out.read_text() ?? "" } else { "" }
  let lines = [line for line in stdout_text.trim().lines() if !line.is_empty()]
  if lines.is_empty() { return Err(failed(f"parent B printed no receipt; stderr: {stderr_text}")) }
  let receipt = parsed(lines[-1])?
  same_int("parent B receipt exit_code", view.integer(receipt.get("exit_code") ?? null) ?? -1, 0)?
  same("parent B receipt final_output", view.text_member(receipt, "final_output") ?? "", PARENT_B_RESULT)?
  let parent_b_id = view.text_member(receipt, "session_id") ?? ""
  expect(rx"^[0-9a-f]{32}$".matches(parent_b_id), f"parent B session id {json.encode(parent_b_id)?}")?
  expect(parent_b_id != parent_a, "parent B reused the killed parent's session id")?
  set_var(places.driver, "PARENT_B", parent_b_id)?
  for index in range(3, 10) {
    if !((places.driver / f"requests/p-{index}.json").is_file() ?? false) {
      return Err(failed(f"parent B request p-{index} was not recorded"))
    }
  }
  # status sees both children with the killed parent as their owner
  let status1 = last_tool_json((places.driver / "requests/p-4.json").read_text()?)?
  same("B status child one session", view.text_member(status1, "session") ?? "", child1)?
  same("B status child one status", view.text_member(status1, "status") ?? "", "question")?
  same("B status child one owner", view.text_member(status1, "owner") ?? "", parent_a)?
  same("B status child one question", text_at(status1, ["question", "id"]) ?? "", qid)?
  let status2 = last_tool_json((places.driver / "requests/p-5.json").read_text()?)?
  same("B status child two session", view.text_member(status2, "session") ?? "", child2)?
  same("B status child two status", view.text_member(status2, "status") ?? "", "running")?
  same("B status child two owner", view.text_member(status2, "owner") ?? "", parent_a)?
  # answer hands ownership to parent B and records the old owner in owner_history
  let answered = last_tool_json((places.driver / "requests/p-6.json").read_text()?)?
  same("B answer session", view.text_member(answered, "session") ?? "", child1)?
  same("B answer answered", view.text_member(answered, "answered") ?? "", qid)?
  same("B answer status", view.text_member(answered, "status") ?? "", "running")?
  same("B answer owner", view.text_member(answered, "owner") ?? "", parent_b_id)?
  expect(int_at(answered, ["question", "answered_at"]) != null, "B answer recorded answered_at")?
  # the durable child record already carries the ownership handoff
  let handed = child_record(places.fx, child1)?
  same("child one owner after answer", view.text_member(handed, "owner") ?? "", parent_b_id)?
  let handed_history = view.elements(handed.get("owner_history") ?? null)
  same_int("child one owner_history after answer", handed_history.len(), 1)?
  same("child one owner_history session after answer", view.text_member(handed_history[0], "session") ?? "", parent_a)?
  expect(view.integer(view.member(handed_history[0], "at")) != null, "child one owner_history entry has no timestamp")?
  # steer queues the note for child one
  let steered = last_tool_json((places.driver / "requests/p-7.json").read_text()?)?
  same("B steer session", view.text_member(steered, "session") ?? "", child1)?
  expect(view.is_true(steered.get("steered") ?? null), f"B steer steered flag: {json.encode(steered)?}")?
  same_int("B steer pending_steers", view.integer(steered.get("pending_steers") ?? null) ?? -1, 1)?
  # wait sees child one complete under the steered turn
  let waited = last_tool_json((places.driver / "requests/p-8.json").read_text()?)?
  same("B wait session", view.text_member(waited, "session") ?? "", child1)?
  same("B wait status", view.text_member(waited, "status") ?? "", "completed")?
  same("B wait text", view.text_member(waited, "text") ?? "", CHILD_ONE_RESULT)?
  same("B wait worker", view.text_member(waited, "worker") ?? "", worker1)?
  same("B wait owner", view.text_member(waited, "owner") ?? "", parent_b_id)?
  expect(view.is_true(waited.get("timed_out") ?? null) == false, f"B wait timed out: {json.encode(waited)?}")?
  # cancel stops child two and returns its cancelled record
  let cancelled = last_tool_json((places.driver / "requests/p-9.json").read_text()?)?
  same("B cancel session", view.text_member(cancelled, "session") ?? "", child2)?
  same("B cancel status", view.text_member(cancelled, "status") ?? "", "cancelled")?
  expect(view.is_true(cancelled.get("cancelled") ?? null), f"B cancel cancelled flag: {json.encode(cancelled)?}")?
  # the steering note reached child one's next provider request
  let c1_2 = (places.driver / "requests/c1-2.json").read_text()?
  expect(c1_2.find(f"Steering note from parent: {STEER_NOTE}") != null, "child one's third provider request lacks the steering note")?
  Ok(())
}

proc case_child_one_completed(places: Places) -> Result[Unit, Error] {
  let vars = read_vars(places.driver)?
  let child1 = var_text(vars, "CHILD1")
  let parent_a = var_text(vars, "PARENT_A")
  let parent_b = var_text(vars, "PARENT_B")
  let qid = var_text(vars, "QID1")
  let worktree1 = var_text(vars, "TREE1")
  let branch1 = var_text(vars, "BRANCH1")
  let lease1 = var_text(vars, "LEASE1")
  let worker1 = var_text(vars, "WORKER1")
  let record = wait_child_terminal(places.fx, child1, 30000)?
  same("child one state", view.text_member(record, "state") ?? "", "completed")?
  guard let result = view.fields(record.get("result") ?? null) else {
    return Err(failed(f"child one has no result: {json.encode(record)?}"))
  }
  same("child one result text", view.text_member(result, "text") ?? "", CHILD_ONE_RESULT)?
  same("child one owner", view.text_member(record, "owner") ?? "", parent_b)?
  same("child one parent", view.text_member(record, "parent") ?? "", parent_a)?
  let history = view.elements(record.get("owner_history") ?? null)
  same_int("child one owner_history", history.len(), 1)?
  same("child one owner_history session", view.text_member(history[0], "session") ?? "", parent_a)?
  expect(view.integer(view.member(history[0], "at")) != null, "child one owner_history entry has no timestamp")?
  guard let question = view.fields(record.get("question") ?? null) else {
    return Err(failed(f"child one has no question record: {json.encode(record)?}"))
  }
  same("child one question id", view.text_member(question, "id") ?? "", qid)?
  expect(view.integer(question.get("answered_at") ?? null) != null, "child one question is not marked answered")?
  same_int("child one steers", view.elements(record.get("steers") ?? null).len(), 0)?
  same_int("child one steer_count", view.integer(record.get("steer_count") ?? null) ?? -1, 1)?
  same_int("child one delivered", view.elements(record.get("delivered") ?? null).len(), 1)?
  expect(view.text_member(record, "lease") == null, "child one lease field is not cleared on completion")?
  same_int("child one lease_epoch", view.integer(record.get("lease_epoch") ?? null) ?? -1, 1)?
  same("child one worker", view.text_member(record, "worker") ?? "", worker1)?
  same("child one worktree", view.text_member(record, "worktree") ?? "", worktree1)?
  same("child one branch", view.text_member(record, "branch") ?? "", branch1)?
  # the answer reached child one's second provider request and the steered write its third
  let c1_1 = (places.driver / "requests/c1-1.json").read_text()?
  expect(c1_1.find(ANSWER_TEXT) != null, "child one's second provider request lacks the answer")?
  let c1_2 = (places.driver / "requests/c1-2.json").read_text()?
  expect(c1_2.find(STEERED_CONTENT.trim()) != null, "child one's third provider request lacks the write_file result")?
  let steered_file = fp"{worktree1}/src/a/out.txt"
  expect(steered_file.is_file() ?? false, f"the steered write is missing at {steered_file}")?
  same("steered file content", steered_file.read_text()?, STEERED_CONTENT)?
  # the XD worker settled completed and the lease was released when the parent waited
  let _ = check_lease_free(places, "lease one released", lease1, 1)?
  check_worker_exited(places, "worker one", worker1, 0)?
  # the XFX observation carries the child's entries and usage rows
  let observed = observe_session(places, child1)?
  same("child one observation id", text_at(observed, ["session", "id"]) ?? "", child1)?
  expect(view.elements(observed.get("usage") ?? null).len() >= 1, f"child one observation has no usage rows: {json.encode(observed)?}")?
  Ok(())
}

proc case_child_two_cancelled(places: Places) -> Result[Unit, Error] {
  let vars = read_vars(places.driver)?
  let child2 = var_text(vars, "CHILD2")
  let parent_a = var_text(vars, "PARENT_A")
  let parent_b = var_text(vars, "PARENT_B")
  let lease2 = var_text(vars, "LEASE2")
  let worker2 = var_text(vars, "WORKER2")
  let record = wait_child_terminal(places.fx, child2, 30000)?
  same("child two state", view.text_member(record, "state") ?? "", "cancelled")?
  expect(view.is_true(record.get("cancel_requested") ?? null), f"child two cancel_requested: {json.encode(record)?}")?
  same("child two owner", view.text_member(record, "owner") ?? "", parent_b)?
  same("child two parent", view.text_member(record, "parent") ?? "", parent_a)?
  let history = view.elements(record.get("owner_history") ?? null)
  same_int("child two owner_history", history.len(), 1)?
  same("child two owner_history session", view.text_member(history[0], "session") ?? "", parent_a)?
  expect(view.text_member(record, "lease") == null, "child two lease field is not cleared")?
  expect((record.get("result") ?? null) == null, f"child two has a result: {json.encode(record)?}")?
  let _ = check_lease_free(places, "lease two released", lease2, 1)?
  check_worker_cancelled(places, "worker two", worker2)?
  Ok(())
}

proc case_mcp(places: Places) -> Result[Unit, Error] {
  let vars = read_vars(places.driver)?
  let child1 = var_text(vars, "CHILD1")
  let child2 = var_text(vars, "CHILD2")
  let parent_a = var_text(vars, "PARENT_A")
  let parent_b = var_text(vars, "PARENT_B")
  let worktree1 = var_text(vars, "TREE1")
  let worktree2 = var_text(vars, "TREE2")
  let branch1 = var_text(vars, "BRANCH1")
  let lease1 = var_text(vars, "LEASE1")
  let lease2 = var_text(vars, "LEASE2")
  let worker1 = var_text(vars, "WORKER1")
  let worker2 = var_text(vars, "WORKER2")
  let observed1 = observe_session(places, child1)?
  let usage1 = view.elements(observed1.get("usage") ?? null)
  let observed2 = observe_session(places, child2)?
  let usage2 = view.elements(observed2.get("usage") ?? null)
  let overlay: Map[Str] = {
    HOME: places.home.display(),
    FX_HOME: places.fx.display(),
    XFX_STATE_HOME: places.xfx_state.display(),
    XD_STATE_HOME: places.xd_state.display(),
    XFX_XD_STORE: places.store.display(),
    XD_SRC: places.xd_src.display(),
    XFX_EXEC: f"{places.install}/xfx",
    USR_ADMISSION: "off",
  }
  let client = start_client(places, overlay, DROP_ENV)?
  defer { let _ = client.child.cancel(signal: "KILL", kill_after: 1s) }
  let init = request(client, 1, "initialize", {protocolVersion: "2025-06-18", capabilities: {}, clientInfo: {name: "xfx-adoption-witness", version: "1"}})?
  same("MCP protocol version", text_at(init, ["result", "protocolVersion"]) ?? "", "2025-06-18")?
  send(client, {jsonrpc: "2.0", method: "notifications/initialized"})?
  let listed = request(client, 2, "tools/list", {})?
  let tools = [text_at(tool, ["name"]) ?? "" for tool in list_at(listed, ["result", "tools"])] |> sort
  same("MCP tools", tools.join(","), "worker_list,worker_receipts,worker_status")?

  # worker_list returns the two workers of this workspace
  let list_result = works("worker_list", call(client, 3, "worker_list", {cwd: places.repo.display()})?)?
  same("worker_list workspace", text_at(list_result, ["workspace"]) ?? "", places.repo.display())?
  let workers = list_at(list_result, ["workers"])
  same_int("worker_list count", workers.len(), 2)?
  let row1 = row_for(workers, child1)?
  same("worker_list child one state", text_at(row1, ["state"]) ?? "", "completed")?
  same("worker_list child one owner", text_at(row1, ["owner"]) ?? "", parent_b)?
  same("worker_list child one parent", text_at(row1, ["parent"]) ?? "", parent_a)?
  same_int("worker_list child one owner_history", list_at(row1, ["owner_history"]).len(), 1)?
  same("worker_list child one owner_history session", text_at(list_at(row1, ["owner_history"])[0], ["session"]) ?? "", parent_a)?
  same("worker_list child one worktree", text_at(row1, ["worktree"]) ?? "", worktree1)?
  same("worker_list child one branch", text_at(row1, ["branch"]) ?? "", branch1)?
  same("worker_list child one worker", text_at(row1, ["worker"]) ?? "", worker1)?
  same_int("worker_list child one lease_epoch", int_at(row1, ["lease_epoch"]) ?? -1, 1)?
  same("worker_list child one worker_phase", text_at(row1, ["worker_phase"]) ?? "", "exited")?
  same("worker_list child one worker_verdict", text_at(row1, ["worker_verdict"]) ?? "", "completed")?
  same_int("worker_list child one totals calls", int_at(row1, ["totals", "calls"]) ?? -1, usage1.len())?
  verify_totals("worker_list child one totals", usage1, view.member(row1, "totals"))?
  let row2 = row_for(workers, child2)?
  same("worker_list child two state", text_at(row2, ["state"]) ?? "", "cancelled")?
  same("worker_list child two owner", text_at(row2, ["owner"]) ?? "", parent_b)?
  same("worker_list child two parent", text_at(row2, ["parent"]) ?? "", parent_a)?
  same_int("worker_list child two owner_history", list_at(row2, ["owner_history"]).len(), 1)?
  same("worker_list child two owner_history session", text_at(list_at(row2, ["owner_history"])[0], ["session"]) ?? "", parent_a)?
  same("worker_list child two worktree", text_at(row2, ["worktree"]) ?? "", worktree2)?
  same("worker_list child two worker", text_at(row2, ["worker"]) ?? "", worker2)?
  same("worker_list child two worker_verdict", text_at(row2, ["worker_verdict"]) ?? "", "cancelled")?
  let totals2 = view.member(row2, "totals")
  if totals2 == null {
    same_int("worker_list child two usage rows without totals", usage2.len(), 0)?
  } else {
    verify_totals("worker_list child two totals", usage2, totals2)?
  }

  # worker_status on child one: completed under parent B with the handoff history
  let status1 = works("worker_status child one", call(client, 4, "worker_status", {cwd: places.repo.display(), session_id: child1})?)?
  same("status1 state", text_at(status1, ["state"]) ?? "", "completed")?
  same("status1 owner", text_at(status1, ["owner"]) ?? "", parent_b)?
  same("status1 parent", text_at(status1, ["parent"]) ?? "", parent_a)?
  same_int("status1 owner_history", list_at(status1, ["owner_history"]).len(), 1)?
  same("status1 owner_history session", text_at(list_at(status1, ["owner_history"])[0], ["session"]) ?? "", parent_a)?
  expect(view.integer(view.member(list_at(status1, ["owner_history"])[0], "at")) != null, "status1 owner_history entry has no timestamp")?
  same("status1 lineage parent", text_at(status1, ["lineage", "parent"]) ?? "", parent_a)?
  same("status1 lineage relation", text_at(status1, ["lineage", "relation"]) ?? "", "subagent")?
  expect(json.get(status1, ["pending_question"], null) == null, f"status1 pending_question is not null after the answer: {json.encode(status1)?}")?
  same_int("status1 steers", int_at(status1, ["steers"]) ?? -1, 1)?
  same_int("status1 pending_steers", int_at(status1, ["pending_steers"]) ?? -1, 0)?
  same("status1 route provider", text_at(status1, ["route", "provider"]) ?? "", "omlx")?
  same("status1 route model", text_at(status1, ["route", "model"]) ?? "", "child-model")?
  same("status1 route effort", text_at(status1, ["route", "effort"]) ?? "", "high")?
  same("status1 route_status", text_at(status1, ["route_status"]) ?? "", "selected")?
  same("status1 worktree", text_at(status1, ["worktree"]) ?? "", worktree1)?
  same("status1 branch", text_at(status1, ["branch"]) ?? "", branch1)?
  same("status1 lease task", text_at(status1, ["lease_record", "task_id"]) ?? "", lease1)?
  same("status1 lease kind", text_at(status1, ["lease_record", "kind"]) ?? "", "xd.lease")?
  same("status1 lease state", text_at(status1, ["lease_record", "state"]) ?? "", "free")?
  same_int("status1 lease epoch", int_at(status1, ["lease_record", "epoch"]) ?? -1, 1)?
  expect(json.get(status1, ["lease_record", "holder"], null) == null, f"status1 lease holder is not null: {json.encode(status1)?}")?
  same("status1 worker task", text_at(status1, ["worker_record", "task_id"]) ?? "", worker1)?
  same("status1 worker kind", text_at(status1, ["worker_record", "kind"]) ?? "", "xd.worker")?
  same("status1 worker phase", text_at(status1, ["worker_record", "phase"]) ?? "", "exited")?
  same("status1 worker task_phase", text_at(status1, ["worker_record", "task_phase"]) ?? "", "done")?
  same("status1 worker verdict", text_at(status1, ["worker_record", "verdict"]) ?? "", "completed")?
  same_int("status1 worker exit", int_at(status1, ["worker_record", "exit"]) ?? -1, 0)?
  expect((int_at(status1, ["worker_record", "pid"]) ?? 0) > 0, f"status1 worker pid: {json.encode(status1)?}")?

  # worker_status on child two: cancelled with its xd.worker stopped and its lease released
  let status2 = works("worker_status child two", call(client, 5, "worker_status", {cwd: places.repo.display(), session_id: child2})?)?
  same("status2 state", text_at(status2, ["state"]) ?? "", "cancelled")?
  same("status2 owner", text_at(status2, ["owner"]) ?? "", parent_b)?
  same("status2 parent", text_at(status2, ["parent"]) ?? "", parent_a)?
  same_int("status2 owner_history", list_at(status2, ["owner_history"]).len(), 1)?
  same("status2 owner_history session", text_at(list_at(status2, ["owner_history"])[0], ["session"]) ?? "", parent_a)?
  same("status2 lineage parent", text_at(status2, ["lineage", "parent"]) ?? "", parent_a)?
  same("status2 lease task", text_at(status2, ["lease_record", "task_id"]) ?? "", lease2)?
  same("status2 lease state", text_at(status2, ["lease_record", "state"]) ?? "", "free")?
  same_int("status2 lease epoch", int_at(status2, ["lease_record", "epoch"]) ?? -1, 1)?
  same("status2 worker task", text_at(status2, ["worker_record", "task_id"]) ?? "", worker2)?
  same("status2 worker task_phase", text_at(status2, ["worker_record", "task_phase"]) ?? "", "done")?
  same("status2 worker verdict", text_at(status2, ["worker_record", "verdict"]) ?? "", "cancelled")?
  same("status2 worker phase", text_at(status2, ["worker_record", "phase"]) ?? "", "stopped")?

  # worker_receipts on child one: usage rows equal the XFX observation and totals equal their sums
  let receipts1 = works("worker_receipts child one", call(client, 6, "worker_receipts", {cwd: places.repo.display(), session_id: child1})?)?
  same("receipts1 workspace", text_at(receipts1, ["workspace"]) ?? "", places.repo.display())?
  let rows1 = list_at(receipts1, ["rows"])
  same_int("receipts1 rows equal observation rows", rows1.len(), usage1.len())?
  expect(rows1.len() >= 1, "receipts1 has no usage rows")?
  for index in range(rows1.len()) {
    same_row(f"receipts1 row {index}", rows1[index], usage1[index])?
  }
  verify_totals("receipts1 totals", rows1, view.member(receipts1, "totals"))?
  verify_totals("receipts1 totals from observation", usage1, view.member(receipts1, "totals"))?
  same("receipts1 xd store", text_at(receipts1, ["xd", "store"]) ?? "", places.store.display())?
  same("receipts1 xd lease task", text_at(receipts1, ["xd", "lease", "task_id"]) ?? "", lease1)?
  same("receipts1 xd lease state", text_at(receipts1, ["xd", "lease", "state"]) ?? "", "free")?
  same_int("receipts1 xd lease epoch", int_at(receipts1, ["xd", "lease", "epoch"]) ?? -1, 1)?
  same("receipts1 xd worker task", text_at(receipts1, ["xd", "worker", "task_id"]) ?? "", worker1)?
  same("receipts1 xd worker verdict", text_at(receipts1, ["xd", "worker", "verdict"]) ?? "", "completed")?
  same("receipts1 xd worker phase", text_at(receipts1, ["xd", "worker", "phase"]) ?? "", "exited")?
  same_int("receipts1 xd worker exit", int_at(receipts1, ["xd", "worker", "exit"]) ?? -1, 0)?

  # worker_receipts on child two: cancelled worker and released lease
  let receipts2 = works("worker_receipts child two", call(client, 7, "worker_receipts", {cwd: places.repo.display(), session_id: child2})?)?
  let rows2 = list_at(receipts2, ["rows"])
  same_int("receipts2 rows equal observation rows", rows2.len(), usage2.len())?
  verify_totals("receipts2 totals", rows2, view.member(receipts2, "totals"))?
  same("receipts2 xd lease state", text_at(receipts2, ["xd", "lease", "state"]) ?? "", "free")?
  same("receipts2 xd worker task", text_at(receipts2, ["xd", "worker", "task_id"]) ?? "", worker2)?
  same("receipts2 xd worker verdict", text_at(receipts2, ["xd", "worker", "verdict"]) ?? "", "cancelled")?
  leave(client)?
  Ok(())
}

proc case_xd_final(places: Places) -> Result[Unit, Error] {
  let vars = read_vars(places.driver)?
  let lease1 = var_text(vars, "LEASE1")
  let lease2 = var_text(vars, "LEASE2")
  let worker1 = var_text(vars, "WORKER1")
  let worker2 = var_text(vars, "WORKER2")
  let check = xd_run(places, ["check", places.store.display()])?
  if !check.ok { return Err(failed(f"xd.xsh check failed ({check.code}): {check.err.trim()}")) }
  same("xd store integrity", view.text_member(parsed(check.out.trim())?, "integrity") ?? "", "ok")?
  let listed = xd_ok(places, ["list", places.store.display(), "--all"])?
  var leases = 0
  var workers = 0
  for line in listed.lines() {
    if line.trim().is_empty() { continue }
    let row = parsed(line)?
    let kind = view.text_member(row, "kind") ?? ""
    if kind == "xd.lease" { leases += 1 }
    if kind == "xd.worker" { workers += 1 }
  }
  same_int("xd final leases", leases, 2)?
  same_int("xd final workers", workers, 2)?
  let unresolved = xd_ok(places, ["unresolved", places.store.display()])?
  same("xd unresolved effects", unresolved.trim(), "")?
  let _ = check_lease_free(places, "lease one final", lease1, 1)?
  let _ = check_lease_free(places, "lease two final", lease2, 1)?
  check_worker_exited(places, "worker one final", worker1, 0)?
  check_worker_cancelled(places, "worker two final", worker2)?
  let observed = xd_ok(places, ["observe", places.store.display(), "--jsonl"])?
  var elements = 0
  for line in observed.lines() {
    if line.trim().is_empty() { continue }
    let element = parsed(line)?
    if view.text_member(element, "kind") == "xd.lease" or view.text_member(element, "kind") == "xd.worker" { elements += 1 }
  }
  same_int("xd final observed elements", elements, 4)?
  Ok(())
}

proc case_no_bridge(places: Places) -> Result[Unit, Error] {
  # the workspace switch disables subagent-bridge
  let harnesses = parsed((places.repo / "harnesses.json").read_text()?)?
  same("harnesses.json subagent-bridge", json.encode(harnesses.get("subagent-bridge") ?? null)?, "false")?
  # no bridge state exists anywhere in the workspace or the scratch home
  expect(!find_named(places.repo, "worker-bridge", 4)?, "the run created a worker-bridge directory in the workspace")?
  expect(!((places.repo / ".work/worker-bridge").exists() ?? false), "the run created .work/worker-bridge")?
  expect(!find_named(places.home, "worker-bridge", 4)?, "the run created a worker-bridge directory in HOME")?
  # subagent-bridge is not on the PATH the packaged xfx and its children ran with
  let probe = run_cli(["/bin/sh", "-c", "command -v subagent-bridge"], places.repo, env_xfx(places))?
  expect(!probe.ok and probe.out.trim() == "", f"subagent-bridge is on the witness PATH: {probe.out.trim()}")?
  # the children are XFX's own durable child records
  let base = places.fx / "sessions/v2"
  var count = 0
  for entry in fs.children(base)? {
    if entry.kind != "dir" { continue }
    if (base / f"{entry.name}/child.json").is_file() ?? false { count += 1 }
  }
  same_int("XFX child records", count, 2)?
  Ok(())
}

# --- orchestration ---------------------------------------------------------------------------------

proc kill_recorded(pid: Int, start: Int) {
  if pid <= 0 { return }
  let running = match alive(pid, start) {
    Ok(found) => found,
    Err(_) => false,
  }
  if running {
    let _ = process.kill_group(pid, signal: "KILL")
    let _ = process.kill(pid, signal: "KILL")
  }
}

proc cleanup_workers(places: Places) -> Result[Unit, Error] {
  let vars = match read_vars(places.driver) {
    Ok(found) => found,
    Err(_) => empty_map(),
  }
  kill_recorded(var_int(vars, "PID1"), var_int(vars, "START1"))
  kill_recorded(var_int(vars, "PID2"), var_int(vars, "START2"))
  # also stop any child runner that was spawned before its worker identity was recorded
  let base = places.fx / "sessions/v2"
  if base.is_dir() ?? false {
    for entry in fs.children(base)? {
      if entry.kind != "dir" { continue }
      let path = base / f"{entry.name}/child.json"
      if !(path.is_file() ?? false) { continue }
      let record = match parsed((path.read_text() ?? "")) {
        Ok(fields) => fields,
        Err(_) => { continue },
      }
      if let current = view.fields(record.get("run") ?? null) {
        kill_recorded(view.integer(current.get("pid") ?? null) ?? 0, view.integer(current.get("start_ms") ?? null) ?? 0)
      }
    }
  }
  Ok(())
}

proc drive(places: Places) -> Result[List[Str], Error> {
  defer {
    let _ = cleanup_workers(places)
    let _ = (places.driver / "done").write_atomic("1")
  }
  var cases = 0
  let parent_a = spawn_command(ask_argv(places, PARENT_A_PROMPT, "90"), places.repo, env_xfx(places),
                               places.driver / "parent-a.out", places.driver / "parent-a.err")?
  defer { let _ = parent_a.cancel(signal: "KILL", kill_after: 500ms) }
  wait_file(places.driver / "p-2.seen", 120000)?
  cases += 1
  if !xsh_test.report("two-scoped-children-admitted-as-xd-leases-and-workers", case_admitted(places)) { return Ok(["1", f"{cases}"]) }
  cases += 1
  if !xsh_test.report("child-one-blocks-on-question-and-child-two-holds", case_children_waiting(places)) { return Ok(["1", f"{cases}"]) }
  cases += 1
  if !xsh_test.report("sigkill-parent-leaves-detached-workers-running", case_parent_killed(places, parent_a)) { return Ok(["1", f"{cases}"]) }
  cases += 1
  if !xsh_test.report("second-parent-recovers-ownership-steers-and-cancels", case_parent_b_recovers(places)) { return Ok(["1", f"{cases}"]) }
  cases += 1
  if !xsh_test.report("steered-child-completes-with-answer-and-note-delivered", case_child_one_completed(places)) { return Ok(["1", f"{cases}"]) }
  cases += 1
  if !xsh_test.report("cancelled-child-releases-its-lease-and-worker", case_child_two_cancelled(places)) { return Ok(["1", f"{cases}"]) }
  cases += 1
  if !xsh_test.report("records-mcp-answers-from-xfx-and-xd-durable-records", case_mcp(places)) { return Ok(["1", f"{cases}"]) }
  cases += 1
  if !xsh_test.report("xd-store-ends-with-free-leases-and-worker-verdicts", case_xd_final(places)) { return Ok(["1", f"{cases}"]) }
  cases += 1
  if !xsh_test.report("no-bridge-state-or-subagent-bridge-on-path", case_no_bridge(places)) { return Ok(["1", f"{cases}"]) }
  Ok(["0", f"{cases}"])
}

# --- setup and entry --------------------------------------------------------------------------------

proc extract(archive: Str, install: Path) -> Result[Unit, Error] {
  install.mkdir(parents: true)?
  let plan = process.command_argv("/usr/bin/tar", ["/usr/bin/tar", "-xf", archive, "-C", install.display()], stdin: p"/dev/null", timeout: 180s)?
  let captured = match process.capture(plan, max_output: 1048576) {
    Ok(found) => found,
    Err(cause) => { return Err(failed(f"tar could not run: {cause.message}")) },
  }
  if !captured.status.ok {
    return Err(failed(f"cannot extract {archive}: {(captured.stderr.utf8() ?? "").trim()}"))
  }
  for required in ["xfx", "bin/xsh", "xsht-config.ini", "xd/xd.xsh", "xd/xd/delegate.xsh",
                   "integrations/xd/src/xd_delegate_cmd.xsh", "integrations/xd/src/xd_delegate.xsh",
                   "src/entry_subagent.xsh"] {
    if !((install / required).exists() ?? false) { return Err(failed(f"the archive lacks {required}")) }
  }
  Ok(())
}

proc git_run(dir: Path, args: List[Str]) -> Result[Str, Error] {
  let plan = process.command_argv("/usr/bin/git", ["git", "-C", dir.display(), "-c", "user.email=test@example.invalid", "-c", "user.name=Test", @args], stdin: p"/dev/null")?
  let captured = process.capture(plan, max_output: 1048576)?
  let out = captured.stdout.utf8() ?? ""
  if !captured.status.ok {
    return Err(failed(f"git {args.join(" ")} failed: {(captured.stderr.utf8() ?? "").trim()}"))
  }
  Ok(out.trim())
}

proc make_repo(repo: Path) -> Result[Str, Error] {
  repo.mkdir(parents: true)?
  (repo / "src/a").mkdir(parents: true)?
  (repo / "src/b").mkdir(parents: true)?
  (repo / "src/a/README.md").write("lane a\n", mode: 0o600)?
  (repo / "src/b/README.md").write("lane b\n", mode: 0o600)?
  (repo / "harnesses.json").write("{\"subagent-bridge\": false, \"xfx\": true, \"xfx-worker\": true}\n", mode: 0o600)?
  let _ = git_run(repo, ["init", "-q", "-b", "main"])?
  let _ = git_run(repo, ["add", "."])?
  let _ = git_run(repo, ["commit", "-q", "-m", "init"])?
  git_run(repo, ["rev-parse", "HEAD"])
}

proc write_settings(fx: Path, port: Int) -> Result[Unit, Error] {
  let metadata = {context_window: 131072, max_output_tokens: 8192, reasoning_efforts: {low: {reasoning_effort: "low"}, high: {reasoning_effort: "high"}}}
  let provider = {protocol: "openai-chat-completions", base_url: f"http://127.0.0.1:{port}/v1", auth: {type: "none"}, model_metadata: {"local-model": metadata, "child-model": metadata}}
  let settings: Map[Any] = {
    provider: "omlx",
    auto_upgrade: false,
    models: {omlx: "local-model"},
    providers: {omlx: provider},
    permission: {"*": "deny", read: "allow", edit: "allow", shell: "allow", subagent: "allow"},
    tools: ["read_file", "write_file", "edit_file", "shell", "subagent"],
    subagent: {model: "child-model", effort: "high", max_steps: 8, timeout_seconds: 300},
  }
  (fx / "settings.json").write(json.encode(settings)?, mode: 0o600)?
  Ok(())
}

let source = fp"{args[0]}".resolve()?
let discovery = witness_inputs.discover(source)?
if !discovery.ready {
  io.write_stderr(f"skip xfx-adoption-witness: {discovery.reason}\n")?
  exit 0
}
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?
let install = temp / "install"
let home = temp / "home"
let tmp = temp / "tmp"
let fx = temp / "fx-home"
let xfx_state = temp / "xfx-state"
let xd_state = temp / "xd-state"
let store = xd_state / "fleet.sqlite"
let repo = temp / "work"
let driver = temp / "driver"
for directory in [home, tmp, fx, xfx_state, xd_state, driver, driver / "requests"] {
  directory.mkdir(parents: true)?
}
extract(discovery.inputs.archive, install)?
let git_base = make_repo(repo)?
let places = Places(run: source, install:, home:, tmp:, fx:, xfx_state:, xd_state:, store:, repo:, driver:,
                    xd_src: install / "xd", git_base:)
let listener = net.listen("127.0.0.1", 0)?
write_settings(fx, listener.port)?

let sides: List[Side] = ["drive", "listen"] |> par-map(jobs: 2) { |job|
  if job == "listen" {
    let served = serve(listener, places)?
    Side(job: "listen", bodies: served)
  } else {
    let outcome = drive(places)?
    Side(job: "drive", bodies: outcome)
  }
} |> collect()
let driver_side = if sides[0].job == "drive" { sides[0] } else { sides[1] }
let failure_count = match (driver_side.bodies[0]).parse_int() {
  Ok(found) => found,
  Err(_) => 1,
}
let case_count = match (driver_side.bodies[1]).parse_int() {
  Ok(found) => found,
  Err(_) => 0,
}
if failure_count > 0 { exit 1 }
print f"{case_count} cases passed"
