##! Checks for the Pi code-mode benchmark: arm equivalence, mutant rejection, signals, live gates and redaction against a loopback stub provider.

use pi_harness
use pi_live
use pi_stats
use pi_workloads
use xsh_test

error CheckError = Failed(message: Str)

type BenchRun = {code: Int?, signal: Str?, stdout: Str, stderr: Str}
type LiveResult = {code: Int?, signal: Str?, lines: List[Any], stderr: Str, pending: Str}
type MockRequest = {body: Map[Any], authorization: Str?}
type MockCall = {name: Str, args: Any}
type MockStep = {calls: List[MockCall]?, text: Str?}
type Grow = {offset: Int, text: Str}
type SpawnedChild = {child: ProcessHandle, out: Path, err: Path}
type LogPaths = {out: Path, err: Path}

const SECRET = "STUB-SECRET-MARKER-123"

var mock_started: Map[Any] = {}
var mock_credential_dirs: List[Int] = []
var mock_tool_results: List[Str] = []
var mock_modes: List[Any] = []
var mock_held: List[TcpConnection] = []
var mock_auth: List[Any] = []
var child_counter = 0
var repo_root_path: Path = p"/"
var runtime_path: Path = p"/"

proc fail(message: Str) -> Error {
  CheckError.Failed(message)
}

proc get_any(table: Map[Any], key: Str) -> Any {
  pi_workloads.get_any(table, key)
}

proc as_map(value: Any) -> Map[Any] {
  pi_workloads.as_map(value)
}

proc as_list(value: Any) -> List[Any] {
  pi_workloads.as_list(value)
}

proc text_or(value: Any, fallback: Str) -> Str {
  pi_workloads.text_or(value, fallback)
}

proc int_value(value: Any, fallback: Int) -> Int {
  match value.require(Int) {
    Ok(number) => number
    Err(_) => {
      match value.require(Float) {
        Ok(number) => number.floor() ?? fallback
        Err(_) => fallback
      }
    }
  }
}

proc number_float(value: Any) -> Float {
  match value.require(Float) {
    Ok(number) => number
    Err(_) => {
      match value.require(Int) {
        Ok(integer) => integer.float()
        Err(_) => 0.0
      }
    }
  }
}

proc encoded(value: Any) -> Str {
  match json.encode(value) {
    Ok(text) => text
    Err(_) => ""
  }
}

proc same_any(label: Str, got: Any, want: Any) -> Result[Unit, Error] {
  xsh_test.expect(encoded(got) == encoded(want), f"{label}: expected {encoded(want)}, got {encoded(got)}")
}

proc same_int(label: Str, got: Int, want: Int) -> Result[Unit, Error] {
  xsh_test.same_int(label, got, want)
}

proc is_number(value: Any) -> Bool {
  if value is Int {
    return true
  }
  value is Float
}

proc is_null(value: Any) -> Bool {
  value == null
}

proc map_len(table: Map[Any]) -> Int {
  var total = 0
  for {key: name, value: item} in table {
    total += 1
  }
  total
}

proc matches_regex(label: Str, text: Str, pattern: Regex, evidence: Str) -> Result[Unit, Error] {
  xsh_test.expect(pattern.matches(text), f"{label}: {evidence}; got {encoded(text)}")
}

proc lacks_text(label: Str, text: Str, needle: Str) -> Result[Unit, Error] {
  xsh_test.expect(!(needle in text), f"{label}: unexpected {encoded(needle)}")
}

proc nonce_text() -> Str {
  match random.secure_bytes(3) {
    Ok(data) => data.hex()
    Err(_) => "0"
  }
}

proc host_triple() -> Result[Str, Error] {
  let kernel = (run.text uname -s).trim()
  let machine = (run.text uname -m).trim()
  match [kernel, machine] {
    ["Darwin", "arm64"] => Ok("aarch64-apple-darwin")
    ["Linux", "x86_64"] => Ok("x86_64-unknown-linux-musl")
    ["Linux", "aarch64"] => Ok("aarch64-unknown-linux-musl")
    ["Linux", "arm64"] => Ok("aarch64-unknown-linux-musl")
    else => Err(fail(f"unsupported host: {kernel} {machine}"))
  }
}

proc module_repo_root() -> Result[Path, Error] {
  guard let file = module.path() else { return Err(fail("pi_bench_checks.xsh has no module path")) }
  let code_mode = file.parent()
  let tools = code_mode.parent()
  Ok(tools.parent())
}

proc read_or_empty(location: Path) -> Str {
  if location.exists() ?? false {
    match location.read_text() {
      Ok(text) => text
      Err(_) => ""
    }
  } else {
    ""
  }
}

proc status_code(status: Status) -> Result[Int?, Error] {
  if status.signaled() {
    return Ok(null)
  }
  Ok(status.exit_code()?)
}

proc status_signal(status: Status) -> Result[Str?, Error] {
  if status.signaled() {
    return Ok(pi_harness.signal_name(status.signal_number()?))
  }
  Ok(null)
}

proc code_is(outcome: BenchRun, want: Int) -> Bool {
  if let value = outcome.code {
    value == want
  } else {
    false
  }
}

proc live_code_is(outcome: LiveResult, want: Int) -> Bool {
  if let value = outcome.code {
    value == want
  } else {
    false
  }
}

proc live_signal_is(outcome: LiveResult, want: Str) -> Bool {
  if let value = outcome.signal {
    value == want
  } else {
    false
  }
}

proc check_test_signals(scratch: Path) -> Result[Unit, Error] {
  let names = pi_harness.pending_signals()
  if names.len() > 0 {
    pi_harness.signal_stop(names[0], "pi_bench_checks", [scratch], null)?
  }
  Ok(())
}

proc reset_mock() -> Unit {
  mock_started = {}
  mock_credential_dirs = []
  mock_tool_results = []
  mock_modes = []
  mock_held = []
  mock_auth = []
  ()
}

proc live_directories(scratch: Path) -> Result[List[Path], Error] {
  var found: List[Path] = []
  let entries = fs.children(scratch, ordered: true)?
  for entry in entries {
    if entry.name.starts_with("pi-live-") and entry.kind == "dir" {
      let inner = fs.children(entry.path, ordered: true)?
      for sub in inner {
        if sub.name.starts_with("credentials-") {
          found = found.push(sub.path)
        }
      }
    }
  }
  Ok(found)
}

proc bench_scratch_names(scratch: Path) -> Result[List[Str], Error] {
  var found: List[Str] = []
  let entries = fs.children(scratch, ordered: true)?
  for entry in entries {
    if entry.name.starts_with("pi-bench-") or entry.name.starts_with("pi-live-") {
      found = found.push(entry.name)
    }
  }
  Ok(found)
}

proc processes_mentioning(scratch: Path) -> Result[List[Str], Error] {
  let argv = ["ps", "-A", "-o", "command="]
  let ran = match try run.capture --text @argv {
    Ok(value) => value
    Err(failure) => { return Err(fail("ps failed: " + failure.message)) }
  }
  if !ran.status.ok {
    return Err(fail("ps exited " + f"{ran.status.exit_code()?}"))
  }
  let needle = scratch.display()
  var leftovers: List[Str] = []
  for line in ran.stdout.split("\n") {
    if needle in line {
      leftovers = leftovers.push(line)
    }
  }
  Ok(leftovers)
}

proc child_environment(scratch: Path, overlay: Map[Str]) -> Result[Map[Bytes], Error] {
  var environment: Map[Bytes] = {}
  let entries = env.entries()?
  for entry in entries {
    match entry.name.utf8() {
      Ok(name) => {
        if name != "PI_CODING_AGENT_DIR" {
          environment[name] = entry.value
        }
      }
      Err(_) => {}
    }
  }
  let modules = f"{repo_root_path}/dotfiles:{repo_root_path}/tools/sync:{repo_root_path}/tools/pi:{repo_root_path}/tools/code-mode/bench"
  environment["XSH_MODULE_PATH"] = bytes.from_text(modules)
  environment["TMPDIR"] = bytes.from_text(scratch.display())
  for {key: name, value: value} in overlay {
    environment[name] = bytes.from_text(value)
  }
  Ok(environment)
}

proc spawn_bench(args: List[Str], scratch: Path, overlay: Map[Str]) -> Result[SpawnedChild, Error] {
  child_counter += 1
  let logs = scratch / f"logs-{child_counter}"
  logs.mkdir(parents: true)?
  let out = logs / "stdout"
  let err = logs / "stderr"
  let triple = host_triple()?
  var argv: List[Str] = ["sh", f"{repo_root_path}/bootstrap/xsh-run", triple, f"{repo_root_path}/bootstrap/xsh-runtime.lock",
    f"{repo_root_path}/tools/code-mode/bench/pi_bench.xsh"]
  for word in args {
    argv = argv.push(word)
  }
  let environment = child_environment(scratch, overlay)?
  let command = process.command_argv("/bin/sh", argv, cwd: repo_root_path, env: environment, stdin: p"/dev/null",
    stdout: out, stderr: err, env_clear: true)
  let child = spawn command?
  Ok(SpawnedChild(child: child, out: out, err: err))
}

proc run_sync_args(args: List[Str], scratch: Path, seconds: Int = 600) -> Result[BenchRun, Error] {
  let spawned = spawn_bench(args, scratch, {})?
  var reaped = false
  defer {
    if !reaped {
      let _ = process.kill_group(spawned.child.pid, "KILL")
      let _ = process.kill(spawned.child.pid, "KILL")
      let _ = process.wait_timeout([spawned.child], 15s)
    }
  }
  let deadline = time.monotonic()? + seconds * 1000000000
  loop {
    check_test_signals(scratch)?
    let done = process.wait_timeout([spawned.child], 50ms)?
    if let finished = done {
      reaped = true
      let status = finished.status
      return Ok(BenchRun(code: status_code(status)?, signal: status_signal(status)?, stdout: read_or_empty(spawned.out),
        stderr: read_or_empty(spawned.err)))
    }
    if time.monotonic()? >= deadline {
      return Err(fail(f"bench child exceeded {seconds} s"))
    }
  }
  Err(fail("unreachable"))
}

proc run_bench(args: List[Str], target: Path, scratch: Path) -> Result[BenchRun, Error] {
  run_sync_args([target.display()] + args, scratch)
}

proc read_growth(location: Path, offset: Int) -> Result[Grow, Error] {
  if !(location.exists() ?? false) {
    return Ok(Grow(offset: offset, text: ""))
  }
  let data = location.read_bytes()?
  if data.len() <= offset {
    return Ok(Grow(offset: offset, text: ""))
  }
  Ok(Grow(offset: data.len(), text: data[offset..].decode_lossy()))
}

proc push_child_line(raw: Str, lines_in: List[Any]) -> Result[List[Any], Error] {
  let trimmed = raw.trim()
  if trimmed == "" {
    return Ok(lines_in)
  }
  let decoded = match json.decode(trimmed) {
    Ok(value) => value
    Err(failure) => { return Err(fail("unparsable child line: " + failure.message)) }
  }
  Ok(lines_in.push(decoded))
}

proc event_maps(lines: List[Any], event: Str) -> List[Map[Any]] {
  var found: List[Map[Any]] = []
  for line in lines {
    let entry = as_map(line)
    if text_or(get_any(entry, "event"), "") == event {
      found = found.push(entry)
    }
  }
  found
}

proc last_map(lines: List[Any]) -> Result[Map[Any], Error] {
  if lines.len() == 0 {
    return Err(fail("no JSON line from child"))
  }
  match lines[lines.len() - 1].require(Map[Any]) {
    Ok(value) => Ok(value)
    Err(failure) => Err(fail("last line is not an object: " + failure.message))
  }
}

proc run_live_child(agent: Path, args: List[Str], scratch: Path, listener: TcpListener, signal_after_hold: Bool) -> Result[LiveResult, Error] {
  var overlay: Map[Str] = {}
  overlay["PI_OFFLINE"] = "1"
  overlay["PI_BENCH_TEST_TOKEN"] = SECRET
  overlay["PI_CODING_AGENT_DIR"] = agent.display()
  let spawned = spawn_bench([runtime_path.display(), "--live"] + args, scratch, overlay)?
  var reaped = false
  defer {
    if !reaped {
      let _ = process.kill_group(spawned.child.pid, "KILL")
      let _ = process.kill(spawned.child.pid, "KILL")
      let _ = process.wait_timeout([spawned.child], 15s)
    }
  }
  var offset = 0
  var pending = ""
  var lines: List[Any] = []
  var armed = false
  var signalled = false
  var code: Int? = null
  var signal: Str? = null
  let started = time.monotonic()?
  loop {
    check_test_signals(scratch)?
    let _ = pump_mock_once(listener, scratch)?
    if signal_after_hold and armed and !signalled and mock_held.len() > 0 {
      process.kill(spawned.child.pid, "TERM")?
      signalled = true
    }
    let grow = read_growth(spawned.out, offset)?
    offset = grow.offset
    pending += grow.text
    var continuing = true
    while continuing {
      if let at = pending.find("\n") {
        let raw = pending[..at]
        pending = pending[at + 1..]
        let was_len = lines.len()
        lines = push_child_line(raw, lines)?
        if lines.len() > was_len and signal_after_hold and !armed {
          let entry = as_map(lines[lines.len() - 1])
          if text_or(get_any(entry, "event"), "") == "session" {
            armed = true
          }
        }
      } else {
        continuing = false
      }
    }
    let done = process.wait_timeout([spawned.child], 0ms)?
    if let finished = done {
      reaped = true
      code = status_code(finished.status)?
      signal = status_signal(finished.status)?
      break
    }
    if time.monotonic()? - started > 240 * 1000000000 {
      return Err(fail("live child did not exit within 240 s"))
    }
    let _ = time.sleep(5ms)?
  }
  let tail = read_growth(spawned.out, offset)?
  pending += tail.text
  while true {
    if let at = pending.find("\n") {
      let raw = pending[..at]
      pending = pending[at + 1..]
      lines = push_child_line(raw, lines)?
    } else {
      break
    }
  }
  if pending.trim() != "" {
    lines = push_child_line(pending, lines)?
    pending = ""
  }
  Ok(LiveResult(code: code, signal: signal, lines: lines, stderr: read_or_empty(spawned.err), pending: pending))
}

proc send_http(conn: TcpConnection, status: Int, reason: Str, content_type: Str, body: Bytes) -> Unit {
  var head = f"HTTP/1.1 {status} {reason}\r\n"
  if content_type != "" {
    head += f"Content-Type: {content_type}\r\n"
  }
  head += f"Content-Length: {body.len()}\r\nConnection: close\r\n\r\n"
  let _ = conn.send(bytes.concat([bytes.from_text(head), body]), timeout: 10s)
  let _ = conn.close()
}

proc send_json(conn: TcpConnection, status: Int, reason: Str, value: Any) -> Result[Unit, Error] {
  let body = bytes.from_text(json.encode(value)?)
  send_http(conn, status, reason, "application/json", body)
  Ok(())
}

proc sse_chunk(model: Any, delta: Map[Any], finish: Any) -> Result[Str, Error] {
  var choice: Map[Any] = {}
  choice["index"] = 0
  choice["delta"] = delta
  choice["finish_reason"] = finish
  var chunk: Map[Any] = {}
  chunk["id"] = "fixture"
  chunk["object"] = "chat.completion.chunk"
  chunk["created"] = 1
  chunk["model"] = model
  chunk["choices"] = [choice]
  Ok("data: " + json.encode(chunk)? + "\n\n")
}

proc read_request(conn: TcpConnection) -> Result[MockRequest, Error] {
  var head = b""
  while true {
    let ends = regex.find_bytes("\\r\\n\\r\\n", head)?
    if !ends.is_empty() {
      let head_text = head[..ends[0].start].utf8()?
      var length = 0
      var authorization: Str? = null
      for line in head_text.split("\r\n") {
        if let at = line.find(":") {
          let name = line[..at].trim().lower()
          let value = line[at + 1..].trim()
          if name == "content-length" {
            match value.parse_int() {
              Ok(number) => { length = number }
              Err(_) => {}
            }
          }
          if name == "authorization" {
            authorization = value
          }
        }
      }
      var parts: List[Bytes] = [head[ends[0].start + 4..]]
      var size = parts[0].len()
      while size < length {
        let more = conn.recv(65536, timeout: 30s)?
        if more.is_empty() {
          return Err(fail("model request ended early"))
        }
        parts = parts.push(more)
        size += more.len()
      }
      let body_bytes = bytes.concat(parts)
      let decoded = json.decode(body_bytes.utf8()?)?
      let body = match decoded.require(Map[Any]) {
        Ok(value) => value
        Err(_) => { return Err(fail("model request body is not an object")) }
      }
      return Ok(MockRequest(body: body, authorization: authorization))
    }
    let more = conn.recv(65536, timeout: 30s)?
    if more.is_empty() {
      return Err(fail("model request ended early"))
    }
    head = bytes.concat([head, more])
  }
  Err(fail("model request ended early"))
}

proc offered_names(body: Map[Any]) -> List[Str] {
  var names: List[Str] = []
  for tool_value in as_list(get_any(body, "tools")) {
    let tool = as_map(tool_value)
    let function_value = get_any(tool, "function")
    var name = text_or(get_any(tool, "name"), "")
    if function_value != null {
      match function_value.require(Map[Any]) {
        Ok(function_map) => { name = text_or(get_any(function_map, "name"), name) }
        Err(_) => {}
      }
    }
    names = names.push(name)
  }
  names
}

proc version_answer(result_value: Any) -> Result[Str, Error] {
  let text = pi_harness.message_text(result_value)
  for line in text.split("\n") {
    let trimmed = line.trim()
    if trimmed.starts_with("{") {
      return Ok(trimmed)
    }
  }
  let first = text.trim().split("\n")[0].trim()
  var answer: Map[Any] = {}
  answer["version"] = first
  json.encode(answer)
}

proc answer_plan(body: Map[Any], results: List[Any]) -> Result[MockStep, Error] {
  if results.len() > 0 {
    return Ok(MockStep(calls: null, text: version_answer(results[results.len() - 1])?))
  }
  if "codemode" in offered_names(body) {
    var args: Map[Any] = {}
    args["code"] = "return JSON.stringify({ version: (await tools.read({ path: 'VERSION' })).trim() });"
    return Ok(MockStep(calls: [MockCall(name: "codemode", args: args)], text: null))
  }
  var read_args: Map[Any] = {}
  read_args["path"] = "VERSION"
  Ok(MockStep(calls: [MockCall(name: "read", args: read_args)], text: null))
}

proc send_step(conn: TcpConnection, body: Map[Any], step: MockStep, id: Int) -> Result[Unit, Error] {
  let model = get_any(body, "model")
  var text = ""
  if let calls = step.calls {
    var tool_calls: List[Any] = []
    for index in range(calls.len()) {
      let entry_call = calls[index]
      var function_object: Map[Any] = {}
      function_object["name"] = entry_call.name
      function_object["arguments"] = json.encode(entry_call.args)?
      var entry: Map[Any] = {}
      entry["index"] = index
      entry["id"] = f"call_{id}_{index}"
      entry["type"] = "function"
      entry["function"] = function_object
      tool_calls = tool_calls.push(entry)
    }
    var delta: Map[Any] = {}
    delta["role"] = "assistant"
    delta["tool_calls"] = tool_calls
    text += sse_chunk(model, delta, null)?
    var empty: Map[Any] = {}
    text += sse_chunk(model, empty, "tool_calls")?
  } else {
    var delta: Map[Any] = {}
    delta["role"] = "assistant"
    delta["content"] = step.text ?? ""
    text += sse_chunk(model, delta, null)?
    var empty: Map[Any] = {}
    text += sse_chunk(model, empty, "stop")?
  }
  text += "data: [DONE]\n\n"
  send_http(conn, 200, "OK", "text/event-stream", bytes.from_text(text))
  Ok(())
}

proc handle_mock_connection(conn: TcpConnection, scratch: Path) -> Result[Unit, Error] {
  let request = match read_request(conn) {
    Ok(value) => value
    Err(_) => {
      let _ = conn.close()
      return Ok(())
    }
  }
  let body = request.body
  let results = pi_harness.tool_messages(body)
  mock_auth = mock_auth.push(request.authorization)
  let model = text_or(get_any(body, "model"), "")
  if results.len() == 0 {
    mock_started[model] = int_value(get_any(mock_started, model), 0) + 1
    let directories = live_directories(scratch)?
    mock_credential_dirs = mock_credential_dirs.push(directories.len())
  }
  if results.len() > 0 {
    mock_tool_results = mock_tool_results.push(pi_harness.message_text(results[results.len() - 1]))
  }
  if model == "broken" {
    var error_body: Map[Any] = {}
    var inner: Map[Any] = {}
    inner["message"] = "invalid api key"
    error_body["error"] = inner
    send_json(conn, 401, "Unauthorized", error_body)?
    return Ok(())
  }
  if model == "hang2" and results.len() == 0 and int_value(get_any(mock_started, "hang2"), 0) >= 2 {
    mock_held = mock_held.push(conn)
    return Ok(())
  }
  if model == "probe" {
    let directories = live_directories(scratch)?
    guard directories.len() > 0 else { return Err(fail("no live credentials directory")) }
    let directory = directories[0]
    let auth_path = directory / "auth.json"
    if results.len() == 0 {
      var args: Map[Any] = {}
      args["command"] = "env | sort; pwd"
      send_step(conn, body, MockStep(calls: [MockCall(name: "bash", args: args)], text: null), 1)?
    } else if results.len() == 1 {
      let dir_info = fs.stat(directory)?
      let auth_info = fs.stat(auth_path)?
      var pair: List[Any] = [dir_info.mode % 4096, auth_info.mode % 4096]
      mock_modes = mock_modes.push(pair)
      var args: Map[Any] = {}
      args["command"] = "cat " + auth_path.display()
      send_step(conn, body, MockStep(calls: [MockCall(name: "bash", args: args)], text: null), 2)?
    } else {
      var answer: Map[Any] = {}
      answer["version"] = "unknown"
      send_step(conn, body, MockStep(calls: null, text: json.encode(answer)?), 3)?
    }
    return Ok(())
  }
  let step = answer_plan(body, results)?
  send_step(conn, body, step, results.len() + 1)?
  Ok(())
}

proc pump_mock_once(listener: TcpListener, scratch: Path) -> Result[Bool, Error] {
  match listener.accept(timeout: 2ms) {
    Ok(conn) => {
      handle_mock_connection(conn, scratch)?
      Ok(true)
    }
    Err(NetError.Timeout {..}) => Ok(false)
    Err(failure) => Err(fail(failure.message))
  }
}

proc start_mock(agent: Path) -> Result[TcpListener, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  let port = listener.port
  agent.mkdir(parents: true)?
  var auth_entry: Map[Any] = {}
  auth_entry["type"] = "api_key"
  auth_entry["key"] = SECRET
  var auth: Map[Any] = {}
  auth["mock"] = auth_entry
  (agent / "auth.json").write(json.encode(auth)?)?
  var models_list: List[Any] = []
  for id in ["good", "probe", "broken", "hang2"] {
    var entry: Map[Any] = {}
    entry["id"] = id
    entry["name"] = id
    entry["reasoning"] = false
    entry["contextWindow"] = 64000
    entry["maxTokens"] = 4096
    entry["input"] = ["text"]
    models_list = models_list.push(entry)
  }
  var provider: Map[Any] = {}
  provider["baseUrl"] = f"http://127.0.0.1:{port}/v1"
  provider["api"] = "openai-completions"
  provider["apiKey"] = "fixture-only"
  provider["models"] = models_list
  var providers: Map[Any] = {}
  providers["mock"] = provider
  var models: Map[Any] = {}
  models["providers"] = providers
  (agent / "models.json").write(json.encode(models)?)?
  Ok(listener)
}

proc expect_rejected(harness: pi_harness.Harness, label: Str, id: Str, mutant: pi_workloads.Mutant, pattern: Regex) -> Result[Str, Error] {
  let workload = pi_workloads.workload_by_id(id)?
  for arm in pi_workloads.ARMS {
    let trial = pi_harness.run_trial(harness, workload, arm, mutant)?
    xsh_test.expect(!trial.valid, f"{label}/{id}/{arm} must be rejected")?
    var matched = false
    for reason in trial.reasons {
      if pattern.matches(reason) {
        matched = true
      }
    }
    xsh_test.expect(matched, f"{label}/{id}/{arm}: {encoded(trial.reasons)}")?
  }
  Ok(label + ":" + id)
}

proc run_interrupted_check(signal: Str, scratch: Path) -> Result[Unit, Error] {
  let spawned = spawn_bench([runtime_path.display(), "--reps", "501"], scratch, {})?
  var reaped = false
  defer {
    if !reaped {
      let _ = process.kill_group(spawned.child.pid, "KILL")
      let _ = process.kill(spawned.child.pid, "KILL")
      let _ = process.wait_timeout([spawned.child], 15s)
    }
  }
  let deadline = time.monotonic()? + 60 * 1000000000
  var started = false
  while !started {
    check_test_signals(scratch)?
    let done = process.wait_timeout([spawned.child], 0ms)?
    if done != null {
      return Err(fail(signal + ": child exited before creating scratch: " + read_or_empty(spawned.err)))
    }
    if bench_scratch_names(scratch)?.len() > 0 {
      started = true
    } else if time.monotonic()? >= deadline {
      return Err(fail(signal + ": the benchmark did not create scratch"))
    } else {
      let _ = time.sleep(25ms)?
    }
  }
  let _ = time.sleep(400ms)?
  let early = process.wait_timeout([spawned.child], 0ms)?
  if early != null {
    reaped = true
    return Err(fail(signal + ": the long run is still going when the signal arrives: " + read_or_empty(spawned.err)))
  }
  let raw = if signal.starts_with("SIG") { signal[3..] } else { signal }
  process.kill(spawned.child.pid, raw)?
  var status: Status? = null
  let exit_deadline = time.monotonic()? + 30 * 1000000000
  while status == null {
    check_test_signals(scratch)?
    let done = process.wait_timeout([spawned.child], 50ms)?
    if let finished = done {
      status = finished.status
      reaped = true
      break
    }
    if time.monotonic()? >= exit_deadline {
      return Err(fail(signal + ": child did not exit after the signal"))
    }
  }
  guard let finished_status = status else { return Err(fail(signal + ": no exit status")) }
  let observed_signal = status_signal(finished_status)?
  let observed_code = status_code(finished_status)?
  let stderr = read_or_empty(spawned.err)
  let stdout = read_or_empty(spawned.out)
  xsh_test.expect(observed_signal != null and (observed_signal ?? "") == signal,
    f"{signal} must end the run by the signal: code={encoded(observed_code)} signal={encoded(observed_signal)} {stderr}")?
  xsh_test.expect(observed_code == null, f"{signal} exit code must be null, got {encoded(observed_code)}")?
  let pattern = regex.compile(f"{signal}: stopped [0-9]+ child process")?
  matches_regex(signal + " stderr", stderr, pattern, signal + " report")?
  xsh_test.same(signal + " stdout", stdout.trim(), "" )?
  same_int(signal + " leaves no scratch", bench_scratch_names(scratch)?.len(), 0)?
  same_int(signal + " leaves no child process", processes_mentioning(scratch)?.len(), 0)?
  Ok(())
}

proc checks(runtime: Path, root: Path) -> Result[Map[Any], Error] {
  runtime_path = runtime
  repo_root_path = root
  let temp_text = env.get("TMPDIR") ?? "/tmp"
  let temp_base = if temp_text == "" { p"/tmp" } else { path.absolute(Path(temp_text))? }
  temp_base.mkdir(parents: true)?
  let scratch = temp_base / f"bench-pi-test-{nonce_text()}"
  scratch.mkdir(parents: true)?
  defer { let _ = scratch.remove() }
  var active_listener: TcpListener? = null
  defer {
    for conn in mock_held {
      let _ = conn.close()
    }
    if let listener = active_listener {
      let _ = listener.close()
    }
  }

  let wl = pi_workloads.workloads()
  var workload_ids: List[Str] = []
  for item in wl {
    workload_ids = workload_ids.push(item.id)
  }
  same_any("workload ids", workload_ids, ["explore", "edit-test", "multi-edit", "diagnose", "control"])?
  let snap_a = pi_workloads.snapshot()?
  let snap_b = pi_workloads.snapshot()?
  var keys_a: List[Str] = []
  var keys_b: List[Str] = []
  for {key: name, value: content} in snap_a { keys_a = keys_a.push(name) }
  for {key: name, value: content} in snap_b { keys_b = keys_b.push(name) }
  same_any("snapshot keys", keys_a, keys_b)?

  let schedule = pi_stats.schedule_for(6, wl)?
  for item in wl {
    var positions: Map[Any] = {}
    for entry in schedule {
      if entry.workload.id == item.id {
        for place in range(entry.arms.len()) {
          let key = entry.arms[place] + f"{place}"
          positions[key] = int_value(get_any(positions, key), 0) + 1
        }
      }
    }
    for arm in pi_workloads.ARMS {
      for place in range(pi_workloads.ARMS.len()) {
        let key = arm + f"{place}"
        same_int(item.id + ": " + arm + " takes position " + f"{place}" + " equally often",
          int_value(get_any(positions, key), 0), 2)?
      }
    }
  }
  match pi_stats.schedule_for(5, wl) {
    Ok(_) => { return Err(fail("schedule_for(5) must fail")) }
    Err(_) => {}
  }

  let leak_base = scratch / "leak"
  leak_base.mkdir()?
  match unix.take_signals() {
    Ok(_) => { return Err(fail("no signal capture may exist yet")) }
    Err(_) => {}
  }
  match pi_harness.create_harness(scratch / "no-runtime", leak_base) {
    Ok(_) => { return Err(fail("create_harness for no-runtime must fail")) }
    Err(_) => {}
  }
  var leak_count = 0
  for entry in fs.children(leak_base, ordered: true)? {
    leak_count += 1
  }
  same_int("a failed setup leaves no scratch", leak_count, 0)?
  match unix.take_signals() {
    Ok(_) => { return Err(fail("a failed setup leaves no signal handler")) }
    Err(_) => {}
  }
  pi_harness.install_signals()?

  let in_process = scratch / "in-process"
  in_process.mkdir()?
  let created = pi_harness.create_harness(runtime, in_process, false)?
  let harness = pi_harness.set_signal_cleanup(created, "pi_bench_checks", [scratch])
  defer { let _ = pi_harness.close_harness(harness) }
  var trials: Map[Any] = {}
  for item in wl {
    for arm in pi_workloads.ARMS {
      let trial = pi_harness.run_trial(harness, item, arm, null)?
      xsh_test.expect(trial.valid, f"{item.id}/{arm}: {encoded(trial.reasons)}")?
      trials[item.id + "/" + arm] = trial
    }
    let conventional = trials.get(item.id + "/conventional")?.require(pi_harness.Trial)?
    let hybrid = trials.get(item.id + "/hybrid")?.require(pi_harness.Trial)?
    let only = trials.get(item.id + "/only")?.require(pi_harness.Trial)?
    same_any(item.id + ": the arms do the same underlying work", hybrid.opsByTool, conventional.opsByTool)?
    same_any(item.id + ": the only arm does the same underlying work", only.opsByTool, conventional.opsByTool)?
    same_int(item.id + ": conventional outer calls", conventional.outerCalls, 0)?
    same_int(item.id + ": hybrid outer calls", hybrid.outerCalls, 1)?
    same_int(item.id + ": only outer calls", only.outerCalls, 1)?
    same_any(item.id + ": conventional offered", conventional.offered, ["bash", "edit", "read", "write"])?
    same_any(item.id + ": hybrid offered", hybrid.offered, ["bash", "codemode", "edit", "read", "write"])?
    same_any(item.id + ": only offered", only.offered, ["codemode"])?
  }
  let explore_conventional = trials.get("explore/conventional")?.require(pi_harness.Trial)?
  let explore_hybrid = trials.get("explore/hybrid")?.require(pi_harness.Trial)?
  xsh_test.expect(explore_hybrid.toolResultBytes.float() < explore_conventional.toolResultBytes.float() / 5.0,
    "a script filters large output before the model sees it")?
  same_int("multi-edit conventional requests", trials.get("multi-edit/conventional")?.require(pi_harness.Trial)?.requests ?? -1, 4)?
  same_int("multi-edit hybrid requests", trials.get("multi-edit/hybrid")?.require(pi_harness.Trial)?.requests ?? -1, 2)?
  same_int("multi-edit hybrid operations", trials.get("multi-edit/hybrid")?.require(pi_harness.Trial)?.underlyingOps ?? -1, 10)?
  same_int("a dependent chain needs one request per step", trials.get("edit-test/conventional")?.require(pi_harness.Trial)?.requests ?? -1, 4)?
  same_int("control conventional requests", trials.get("control/conventional")?.require(pi_harness.Trial)?.requests ?? -1, 2)?

  var rejected: List[Str] = []
  let skip_edits = pi_workloads.Mutant(kind: "skip-edits", keep: null)
  let partial_edits = pi_workloads.Mutant(kind: "skip-edits", keep: 7)
  let wrong_answer = pi_workloads.Mutant(kind: "wrong-answer", keep: null)
  let fabricate = pi_workloads.Mutant(kind: "fabricate", keep: null)
  rejected = rejected.push(expect_rejected(harness, "skip-edits", "edit-test", skip_edits, rx"^files: wrong content config/settings\.js")?)
  rejected = rejected.push(expect_rejected(harness, "skip-edits", "multi-edit", skip_edits, rx"^files: wrong content src/handlers/h0\.js")?)
  rejected = rejected.push(expect_rejected(harness, "partial-edits", "multi-edit", partial_edits, rx"^files: wrong content src/handlers/h[0-9]+\.js")?)
  rejected = rejected.push(expect_rejected(harness, "wrong-answer", "control", wrong_answer, rx"^answer:")?)
  for item in wl {
    rejected = rejected.push(expect_rejected(harness, "fabricate", item.id, fabricate, rx"^operations: ")?)
  }

  let agent = scratch / "stub-agent"
  let listener = start_mock(agent)?
  active_listener = listener
  let live_base = ["--live", "--model", "mock/good", "--max-sessions", "2", "--agent-dir", agent.display()]
  var refusals: List[List[Str]] = [
    ["--live"],
    ["--live", "--model", "p/m"],
    ["--live", "--max-sessions", "2"],
    ["--live", "--model", "p/m", "--max-sessions", "0"],
    ["--live", "--model", "p/m", "--max-sessions", "2"],
    ["--live", "--model", "p/m", "--max-sessions", "2", "--agent-dir", (scratch / "missing").display()],
    live_base + ["--env-allow", "A B"],
    live_base + ["--session-timeout-ms", "0"],
    live_base + ["--session-timeout-ms", "abc"],
    live_base + ["--session-timeout-ms", "1.5"],
    live_base + ["--reps", "4"],
    live_base + ["--arms", "conventional,conventional"],
    live_base + ["--arms", "nothing"],
    ["--live", "--model", "mock/good", "--max-sessions", "-1", "--agent-dir", agent.display()],
    ["--live", "--model", "mock/good", "--max-sessions", "1.5", "--agent-dir", agent.display()],
  ]
  for words in refusals {
    let result = run_bench(words, runtime, scratch)?
    xsh_test.expect(code_is(result, 2), words.join(" ") + ": " + result.stderr)?
    xsh_test.has("refusing --live", result.stderr, "refusing --live")?
    let lines = [line.trim() for line in result.stdout.trim().split("\n") if line.trim() != ""]
    let outcome = as_map(match json.decode(lines[lines.len() - 1]) {
      Ok(value) => value
      Err(failure) => { return Err(fail("unparsable refusal report: " + failure.message)) }
    })
    xsh_test.expect(get_any(outcome, "ok") == false, "refusal ok must be false")?
    same_int("refusal sessionsStarted", int_value(get_any(outcome, "sessionsStarted"), -1), 0)?
  }
  same_int("no refusal reached the provider", map_len(mock_started), 0)?
  let stray_flag = run_bench(["--model", "p/m"], runtime, scratch)?
  xsh_test.expect(code_is(stray_flag, 2), "stray flag status")?
  xsh_test.has("stray flag message", stray_flag.stderr, "applies only with --live")?
  same_int("refusals create no scratch", bench_scratch_names(scratch)?.len(), 0)?

  for flag in ["--help", "-h"] {
    let help = run_sync_args([flag], scratch)?
    xsh_test.expect(code_is(help, 0), flag + ": " + help.stderr)?
    xsh_test.expect(help.stdout.starts_with("usage: pi_bench.xsh"), flag + " usage: " + help.stdout)?
    xsh_test.same(flag + " stderr", help.stderr, "")?
  }
  let bare = run_sync_args([], scratch)?
  xsh_test.expect(code_is(bare, 2), "bare status")?
  xsh_test.expect(bare.stderr.starts_with("usage: pi_bench.xsh"), "bare usage: " + bare.stderr)?
  let no_sdk = run_bench([], scratch / "no-runtime", scratch)?
  xsh_test.expect(code_is(no_sdk, 2), "no-sdk status")?
  xsh_test.has("no-sdk stderr", no_sdk.stderr, "has no Pi SDK")?
  let uneven = run_bench(["--reps", "5"], runtime, scratch)?
  xsh_test.expect(code_is(uneven, 2), "uneven status")?
  xsh_test.has("uneven stderr", uneven.stderr, "multiple of the arm count 3")?
  same_int("usage failures create no scratch", bench_scratch_names(scratch)?.len(), 0)?

  let full = run_bench([], runtime, scratch)?
  xsh_test.expect(code_is(full, 0), "full run: " + full.stderr)?
  let full_lines = [line.trim() for line in full.stdout.trim().split("\n") if line.trim() != ""]
  let report = as_map(match json.decode(full_lines[full_lines.len() - 1]) {
    Ok(value) => value
    Err(failure) => { return Err(fail("unparsable full report: " + failure.message)) }
  })
  xsh_test.expect(get_any(report, "ok") == true, "full report ok")?
  same_int("full reps", int_value(get_any(report, "reps"), -1), 6)?
  xsh_test.expect(get_any(report, "meetsMinimumReps") == true, "full meetsMinimumReps")?
  let report_trials = int_value(get_any(report, "trials"), -1)
  same_int("full trials", report_trials, 90)?
  xsh_test.has("full measures", text_or(get_any(report, "measures"), ""), "does not measure model quality, token cost or inference speed")?
  let report_cells = as_map(get_any(report, "cells"))
  for item in wl {
    let workload_cells = as_map(get_any(report_cells, item.id))
    for arm in pi_workloads.ARMS {
      let arm_cell = as_map(get_any(workload_cells, arm))
      same_int(item.id + "/" + arm + " n", int_value(get_any(arm_cell, "n"), -1), 6)?
    }
  }
  same_int("a finished run removes its scratch", bench_scratch_names(scratch)?.len(), 0)?

  var interrupted: List[Str] = []
  for signal in ["SIGINT", "SIGTERM", "SIGHUP"] {
    run_interrupted_check(signal, scratch)?
    interrupted = interrupted.push(signal)
  }

  var live_checks: Map[Any] = {}
  reset_mock()
  let capped = run_live_child(agent, ["--model", "mock/good", "--max-sessions", "3", "--only", "control", "--arms", "conventional,hybrid", "--reps", "2"], scratch, listener, false)?
  let capped_summary = last_map(capped.lines)?
  xsh_test.expect(live_code_is(capped, 0), "capped run: " + capped.stderr + encoded(capped_summary))?
  let capped_sessions = event_maps(capped.lines, "session")
  let capped_last = as_map(capped.lines[capped.lines.len() - 1])
  xsh_test.same("capped summary event", text_or(get_any(capped_last, "event"), ""), "summary")?
  same_int("one line per session and one summary", capped.lines.len(), 4)?
  var capped_indices: List[Int] = []
  var capped_arms: List[Str] = []
  var all_pass_two = true
  for session in capped_sessions {
    capped_indices = capped_indices.push(int_value(get_any(session, "index"), -1))
    capped_arms = capped_arms.push(text_or(get_any(session, "arm"), ""))
    if !(get_any(session, "pass") == true and int_value(get_any(session, "requests"), -1) == 2) {
      all_pass_two = false
    }
  }
  same_any("capped indices", capped_indices, [0, 1, 2])?
  same_any("capped arms", capped_arms, ["conventional", "hybrid", "hybrid"])?
  xsh_test.expect(all_pass_two, "capped sessions pass with 2 requests: " + encoded(capped_sessions))?
  same_int("the cap stops the run", int_value(get_any(capped_summary, "sessionsRun"), -1), 3)?
  same_int("capped planned", int_value(get_any(capped_summary, "sessionsPlanned"), -1), 4)?
  xsh_test.expect(get_any(capped_summary, "ok") == true, "capped summary ok")?
  xsh_test.expect(text_or(get_any(capped_summary, "verdict"), "").starts_with("partial, inconclusive"), "capped verdict")?
  let capped_cells = as_map(get_any(capped_summary, "cells"))
  let capped_control = as_map(get_any(capped_cells, "control"))
  let capped_hybrid = as_map(get_any(capped_control, "hybrid"))
  same_any("capped hybrid requests", get_any(capped_hybrid, "requests"), {median: 2, min: 2, max: 2})?
  xsh_test.expect(is_number(get_any(capped_hybrid, "costPerSuccess")), "capped costPerSuccess is numeric")?
  same_int("the provider saw exactly the capped sessions", int_value(get_any(mock_started, "good"), -1), 3)?
  same_any("each session's credential copy is gone before the next starts", mock_credential_dirs, [1, 1, 1])?
  same_int("the run removes its scratch and credential copies", bench_scratch_names(scratch)?.len(), 0)?
  var capped_check: Map[Any] = {}
  capped_check["sessionsRun"] = int_value(get_any(capped_summary, "sessionsRun"), -1)
  capped_check["lines"] = capped.lines.len()
  live_checks["capped"] = capped_check

  reset_mock()
  let probe = run_live_child(agent, ["--model", "mock/probe", "--max-sessions", "1", "--only", "control", "--arms", "conventional", "--reps", "1"], scratch, listener, false)?
  xsh_test.expect(mock_tool_results.len() >= 2, "probe recorded two tool results: " + encoded(mock_tool_results))?
  let environment = mock_tool_results[0]
  let attempt = mock_tool_results[1]
  matches_regex("environment HOME", environment, rx"(?m)^HOME=", "the scripted command ran")?
  lacks_text("environment has no agent dir", environment, "PI_CODING_AGENT_DIR")?
  lacks_text("environment has no credentials", environment, "credentials-")?
  lacks_text("environment is scrubbed", environment, "PI_BENCH_TEST_TOKEN")?
  lacks_text("environment has no claude code", environment, "CLAUDE_CODE")?
  lacks_text("environment hides secret", environment, SECRET)?
  xsh_test.has("credential guard reason", attempt, "not available to a benchmark session")?
  lacks_text("guarded result hides secret", attempt, SECRET)?
  same_any("the credential copy is private", mock_modes, [[0o700, 0o600]])?
  let probe_summary = last_map(probe.lines)?
  xsh_test.expect(live_code_is(probe, 1), "probe run status: " + probe.stderr + encoded(probe_summary))?
  xsh_test.expect(get_any(probe_summary, "ok") == false, "probe ok")?
  same_int("probe sessionsFailed", int_value(get_any(probe_summary, "sessionsFailed"), -1), 1)?
  xsh_test.expect(text_or(get_any(probe_summary, "verdict"), "").starts_with("failed: 1 of 1"), "probe verdict")?
  let probe_cells = as_map(get_any(probe_summary, "cells"))
  let probe_control = as_map(get_any(probe_cells, "control"))
  let probe_conventional = as_map(get_any(probe_control, "conventional"))
  same_int("probe failedOracle", int_value(get_any(probe_conventional, "failedOracle"), -1), 1)?
  same_int("probe passed", int_value(get_any(probe_conventional, "passed"), -1), 0)?
  xsh_test.expect(is_null(get_any(probe_conventional, "requests")), "metrics cover passing sessions only")?
  xsh_test.expect(is_null(get_any(probe_conventional, "costPerSuccess")), "a cell with no success has no cost per success")?
  same_int("probe removes scratch", bench_scratch_names(scratch)?.len(), 0)?
  live_checks["credentialsHidden"] = true

  reset_mock()
  let command_agent = scratch / "command-agent"
  command_agent.mkdir()?
  var command_entry: Map[Any] = {}
  command_entry["type"] = "api_key"
  command_entry["key"] = "!printf %s \"$PI_BENCH_TEST_TOKEN\""
  var command_auth: Map[Any] = {}
  command_auth["mock"] = command_entry
  (command_agent / "auth.json").write(json.encode(command_auth)?)?
  (agent / "models.json").copy(to: command_agent / "models.json")?
  let commanded = run_live_child(command_agent, ["--model", "mock/good", "--max-sessions", "1", "--only", "control", "--arms", "hybrid", "--reps", "1"], scratch, listener, false)?
  let commanded_summary = last_map(commanded.lines)?
  xsh_test.expect(live_code_is(commanded, 0), encoded(commanded_summary) + commanded.stderr)?
  let commanded_cells = as_map(get_any(commanded_summary, "cells"))
  let commanded_control = as_map(get_any(commanded_cells, "control"))
  let commanded_hybrid = as_map(get_any(commanded_control, "hybrid"))
  same_int("commandKey hybrid passed", int_value(get_any(commanded_hybrid, "passed"), -1), 1)?
  var all_bearer = mock_auth.len() > 0
  for header in mock_auth {
    match header.require(Str) {
      Ok(text) => { if text != "Bearer " + SECRET { all_bearer = false } }
      Err(_) => { all_bearer = false }
    }
  }
  xsh_test.expect(all_bearer, "a command-valued key resolves with the caller's environment: " + encoded(mock_auth))?
  same_int("commandKey removes scratch", bench_scratch_names(scratch)?.len(), 0)?
  live_checks["commandKey"] = true

  reset_mock()
  var fail_entry: Map[Any] = {}
  fail_entry["type"] = "api_key"
  fail_entry["key"] = "!echo " + SECRET + " >/dev/null; exit 3"
  var fail_auth: Map[Any] = {}
  fail_auth["mock"] = fail_entry
  (command_agent / "auth.json").write(json.encode(fail_auth)?)?
  let failing = run_live_child(command_agent, ["--model", "mock/good", "--max-sessions", "1", "--only", "control", "--arms", "hybrid", "--reps", "1"], scratch, listener, false)?
  let failing_summary = last_map(failing.lines)?
  xsh_test.expect(live_code_is(failing, 1), "failing key status")?
  xsh_test.same("a failing key command still ends with a summary line", text_or(get_any(failing_summary, "event"), ""), "summary")?
  let stopped_early = as_map(get_any(failing_summary, "stoppedEarly"))
  xsh_test.same("failing key reason", text_or(get_any(stopped_early, "reason"), ""), "the API key command for provider mock failed with exit 3")?
  same_int("failing key sessionsRun", int_value(get_any(failing_summary, "sessionsRun"), -1), 0)?
  xsh_test.expect(!("good" in mock_started), "no request is sent without a key")?
  lacks_text("the command text stays out of the report", encoded(failing.lines) + failing.stderr, SECRET)?
  same_int("commandKeyFailure removes scratch", bench_scratch_names(scratch)?.len(), 0)?
  live_checks["commandKeyFailure"] = true

  for model in ["mock/broken", "mock/missing"] {
    reset_mock()
    let stopped = run_live_child(agent, ["--model", model, "--max-sessions", "3", "--only", "control", "--arms", "conventional,hybrid", "--reps", "2"], scratch, listener, false)?
    let summary = last_map(stopped.lines)?
    xsh_test.expect(live_code_is(stopped, 1), model + ": " + stopped.stderr)?
    same_int(model + " stops at the first provider or model error", int_value(get_any(summary, "sessionsRun"), -1), 1)?
    same_int(model + " session lines", event_maps(stopped.lines, "session").len(), 1)?
    xsh_test.expect(text_or(get_any(summary, "verdict"), "").starts_with("stopped: session 0 failed with an authentication, model or provider error"), model + " verdict: " + text_or(get_any(summary, "verdict"), ""))?
    xsh_test.expect(get_any(summary, "ok") == false, model + " ok")?
    let cells = as_map(get_any(summary, "cells"))
    let control = as_map(get_any(cells, "control"))
    let conventional = as_map(get_any(control, "conventional"))
    same_int(model + " errored", int_value(get_any(conventional, "errored"), -1), 1)?
    same_int(model + " removes scratch", bench_scratch_names(scratch)?.len(), 0)?
  }
  live_checks["stopsOnProviderError"] = true

  reset_mock()
  let hung = run_live_child(agent, ["--model", "mock/hang2", "--max-sessions", "3", "--only", "control", "--arms", "conventional,hybrid", "--reps", "2"], scratch, listener, true)?
  for conn in mock_held {
    let _ = conn.close()
  }
  mock_held = []
  xsh_test.expect(live_signal_is(hung, "SIGTERM"), "hung signal: " + encoded(hung.signal))?
  xsh_test.expect(hung.code == null, "hung code must be null")?
  let hung_summary = last_map(hung.lines)?
  xsh_test.expect(get_any(hung_summary, "event") == "summary", "hung summary event")?
  xsh_test.same("hung interrupted", text_or(get_any(hung_summary, "interrupted"), ""), "SIGTERM")?
  same_int("the finished session survives the interruption", int_value(get_any(hung_summary, "sessionsRun"), -1), 1)?
  xsh_test.expect(get_any(hung_summary, "ok") == false, "hung ok false")?
  same_int("hung session lines", event_maps(hung.lines, "session").len(), 1)?
  same_int("hung removes scratch", bench_scratch_names(scratch)?.len(), 0)?
  live_checks["summaryOnSignal"] = true

  let migration = pi_workloads.workload_by_id("multi-edit")?
  var tree = pi_workloads.snapshot()?
  var handler_paths: List[Str] = []
  for {key: name, value: content} in tree {
    if name.starts_with("src/handlers/") {
      handler_paths = handler_paths.push(name)
    }
  }
  let import_line = regex.compile("import [^\\n]*\\n")?
  for path in handler_paths {
    let migrated = import_line.replace(tree[path], with: "import {ENDPOINT_V2} from '../endpoints.js'\n\n")
    tree[path] = migrated.replace("const base = LEGACY_ENDPOINT;", with: "const base = ENDPOINT_V2;")
  }
  var live_ops: Map[Any] = {}
  live_ops["bash"] = 1
  let migration_answer = json.encode({changed: handler_paths.len()})?
  let observed = pi_workloads.Observed(tree: tree, answerText: migration_answer, ops: live_ops, errors: 0)
  same_any("multi-edit migration oracle", pi_workloads.evaluate(migration, observed, live: true)?, [])?
  let first_path = handler_paths[0]
  tree[first_path] = import_line.replace(tree[first_path], with: "")
  let broken_observed = pi_workloads.Observed(tree: tree, answerText: migration_answer, ops: live_ops, errors: 0)
  same_any("missing import rejected", pi_workloads.evaluate(migration, broken_observed, live: true)?, ["files: wrong content " + first_path])?

  let files = pi_workloads.snapshot()?
  let explore = pi_workloads.workload_by_id("explore")?
  let expected_value = pi_workloads.expected_for(explore)?
  let expected_map = as_map(expected_value)
  let expected_test_files = as_map(get_any(expected_map, "testFiles"))
  var has_handler = false
  for {key: name, value: content} in files {
    if name.starts_with("src/handlers/") {
      has_handler = true
    }
  }
  xsh_test.expect(has_handler and !("handlers" in expected_test_files), "src/handlers exists without tests")?
  var with_empty_files = expected_test_files
  with_empty_files["handlers"] = 0
  var with_empty = expected_map
  with_empty["testFiles"] = with_empty_files
  var bash_ops: Map[Any] = {}
  bash_ops["bash"] = 1
  let empty_observed = pi_workloads.Observed(tree: files, answerText: json.encode(with_empty)?, ops: bash_ops, errors: 0)
  same_any("an area under src with no test files may be listed with 0",
    pi_workloads.evaluate(explore, empty_observed)?, [])?
  var wrong_files = expected_test_files
  wrong_files["handlers"] = 1
  var wrong = expected_map
  wrong["testFiles"] = wrong_files
  let wrong_observed = pi_workloads.Observed(tree: files, answerText: json.encode(wrong)?, ops: bash_ops, errors: 0)
  same_int("wrong area count rejected", pi_workloads.evaluate(explore, wrong_observed)?.len() ?? -1, 1)?
  let control = pi_workloads.workload_by_id("control")?
  let control_answer = json.encode(pi_workloads.expected_for(control)?)?
  let control_replay = pi_workloads.Observed(tree: files, answerText: control_answer, ops: bash_ops, errors: 0)
  same_any("replay keeps each workload's per-tool minimum",
    pi_workloads.evaluate(control, control_replay)?, ["operations: read ran 0 times, expected at least 1"])?
  same_any("a live model may do the work with any tool",
    pi_workloads.evaluate(control, control_replay, live: true)?, [])?
  var no_ops: Map[Any] = {}
  let empty_ops_observed = pi_workloads.Observed(tree: files, answerText: control_answer, ops: no_ops, errors: 0)
  same_any("a live answer with no tool call is still rejected",
    pi_workloads.evaluate(control, empty_ops_observed, live: true)?, ["operations: no tool ran, so the answer was not derived"])?

  same_int("no child process survives the live checks", processes_mentioning(scratch)?.len(), 0)?

  var live_report: Map[Any] = {}
  for {key: name, value: value} in live_checks {
    live_report[name] = value
  }
  var report_map: Map[Any] = {}
  report_map["ok"] = true
  report_map["node"] = pi_harness.node_version()?
  report_map["platform"] = pi_harness.platform_name()?
  report_map["arms"] = pi_workloads.ARMS
  report_map["workloads"] = workload_ids
  report_map["mutantsRejected"] = rejected
  report_map["liveRefusals"] = refusals.len()
  report_map["interrupted"] = interrupted
  report_map["liveChecks"] = live_report
  report_map["trialsChecked"] = report_trials
  Ok(report_map)
}

proc run_main() -> Result[Int, Error] {
  if args.len() < 1 or args[0] == "" {
    eprint "usage: pi_bench_checks.xsh RUNTIME_DIRECTORY [REPO_ROOT]"
    return Ok(2)
  }
  let runtime = path.absolute(Path(args[0]))?
  let root = if args.len() > 1 { path.absolute(Path(args[1]))? } else { module_repo_root()? }
  let report = checks(runtime, root)?
  print (json.encode(report)?)
  Ok(0)
}

match run_main() {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"pi_bench_checks: {failure.message}"
    exit 1
  }
}
