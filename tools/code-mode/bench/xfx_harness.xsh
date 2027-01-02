##! XFX loopback harness for the deterministic Code Mode checks and replay: a verified pinned archive, a private scratch FX_HOME, a scripted HTTP/SSE provider in this process, a stdio MCP fixture, process-group cleanup and the outcome record.

use fx_harness

error XfxHarnessError = Failed(message: Str)

type XfxAsset = {name: Str, sha256: Str, size: Int}
type XfxPin = {tag: Str, assets: Map[XfxAsset]}

## Verified pinned XFX artifact extracted into scratch.
export type Artifact = {archive: Str, root: Path, binary: Str, version: Str, target: Str, sha256: Str, tag: Str}
## Exit status of XFX: an ordinary code or a signal name.
export type Exit = {code: Int?, signal: Str?}
## Shared scratch root and launch facts across sessions.
export type Harness = {binary: Str, artifactRoot: Path, root: Path, shellPath: Str, cache: Str?, xshTriple: Str, repo: Path}

## Provider request handed to a scripted step callback.
export type NextContext = {body: Map[Any], requests: List[Any], memory: Map[Any], lastCallIds: List[Str]?, turn: Int, isRetry: Bool,
  dir: Path, home: Path, profile: Path, state: Path, workspace: Path, root: Path}
## Scripted provider callback; null holds the response for a later retry.
export type Next = proc(ctx: NextContext) -> Result[fx_harness.Step?, Error]
## Per-session scratch paths given to a setup callback.
export type SetupContext = {dir: Path, home: Path, profile: Path, state: Path, workspace: Path, root: Path}
## Session setup callback.
export type Setup = proc(ctx: SetupContext) -> Result[Unit, Error]
## Builds a complete settings.json from the listener port and workspace.
export type SettingsBuilder = proc(port: Int, workspace: Path) -> Result[Map[Any], Error]

## One completed or timed-out XFX session.
export type Outcome = {pid: Int, dir: Path, home: Path, profile: Path, state: Path, workspace: Path, root: Path, logPath: Path,
  args: List[Str], exit: Exit?, stdout: Str, stderr: Str, result: Any, timedOut: Bool,
  requests: List[Any], providerErrors: List[Str], wallMs: Int, setupMs: Int?, mcpLog: List[Any]}

## Captured output of one isolated command.
export type Run = {code: Int, out: Str, err: Str}

type Conn = {handle: TcpConnection, buffer: Bytes, hasRequest: Bool, body: Map[Any]}

const NS_PER_MS = 1000000
const MAX_REQUEST_BYTES = 4194304
## Pinned XFX version.
export const VERSION = "0.0.21"

proc fail(message: Str) -> Error {
  XfxHarnessError.Failed(message)
}

proc host_target() -> Result[Str, Error] {
  let kernel = (run.text uname -s).trim()
  let machine = (run.text uname -m).trim()
  match [kernel, machine] {
    ["Darwin", "arm64"] => Ok("darwin-arm64")
    ["Linux", "x86_64"] => Ok("linux-x64")
    ["Linux", "aarch64"] => Ok("linux-arm64")
    ["Linux", "arm64"] => Ok("linux-arm64")
    else => Err(fail(f"unsupported XFX host: {kernel} {machine}"))
  }
}

proc host_triple() -> Result[Str, Error] {
  match host_target()? {
    "darwin-arm64" => Ok("aarch64-apple-darwin")
    "linux-x64" => Ok("x86_64-unknown-linux-musl")
    "linux-arm64" => Ok("aarch64-unknown-linux-musl")
    else => Err(fail("no XSH runtime triple for this host"))
  }
}

## Quotes one shell word safely.
export proc shell_quote(value: Str) -> Str {
  "'" + value.replace("'", with: r"""'\''""") + "'"
}

proc shell_environment() -> Result[Str, Error] {
  var entries: List[Str] = []
  let raw = env.get("PATH") ?? ""
  for entry in raw.split(":") {
    if entry != "" and !(entry in entries) {
      entries = entries.push(entry)
    }
  }
  let home = env.get("HOME") ?? ""
  if home != "" {
    let local = f"{home}/.local/bin"
    if !(local in entries) {
      entries = entries.push(local)
    }
  }
  var jaq_dir = ""
  for entry in entries {
    if fs.access(fp"{entry}/jaq", execute: true) ?? false {
      jaq_dir = entry
      break
    }
  }
  if jaq_dir == "" {
    return Err(fail("jaq is not on PATH"))
  }
  var ordered: List[Str] = [jaq_dir]
  for entry in entries {
    if !(entry in ordered) {
      ordered = ordered.push(entry)
    }
  }
  Ok(ordered.join(":"))
}

proc xsh_cache() -> Str? {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" {
    return given
  }
  let home = env.get("HOME") ?? ""
  let base = env.get("XDG_CACHE_HOME") ?? f"{home}/.cache"
  let candidate = fp"{base}/usr-xsh"
  if candidate.exists() ?? false {
    return candidate.display()
  }
  null
}

## Verifies the pinned archive digest and extracts it into destination, then checks the launcher.
export proc extract_artifact(archive_in: Str, destination: Path) -> Result[Artifact, Error] {
  let repo = fx_harness.repo_root()?
  let pin_path = fp"{repo}/tools/sync/xfx.pin.json"
  let target = host_target()?
  let decoded = json.decode(pin_path.read_text()?)?.require(Map[Any])?
  let tag = fx_harness.text_or(fx_harness.get_any(decoded, "tag"), "")
  let assets = fx_harness.as_map(fx_harness.get_any(decoded, "assets"))
  let raw_asset = fx_harness.as_map(fx_harness.get_any(assets, target))
  if raw_asset.keys().len() == 0 {
    return Err(fail(f"no pinned XFX asset for {target}"))
  }
  let expected_sha = fx_harness.text_or(fx_harness.get_any(raw_asset, "sha256"), "")
  let expected_size = fx_harness.int_or(fx_harness.get_any(raw_asset, "size"), 0)
  let location = path.absolute(Path(archive_in))?
  if !(location.exists() ?? false) {
    return Err(fail(f"XFX archive is missing: {location.display()}"))
  }
  let info = fs.stat(location)?
  if info.kind != "file" or info.size != expected_size {
    return Err(fail(f"XFX archive {location.display()} size {info.size} does not match pin {expected_size}"))
  }
  let digest = hash.digest_file(location, "sha256")?.hex()?
  if digest != expected_sha {
    return Err(fail(f"XFX archive {location.display()} sha256 {digest} does not match pinned {expected_sha}"))
  }
  destination.mkdir(parents: true)?
  let archive_arg = location.display()
  let destination_arg = destination.display()
  let extracted = try run.capture --text --timeout=120s tar -xJf $archive_arg -C $destination_arg
  let ran = match extracted {
    Ok(value) => value
    Err(failure) => { return Err(fail("tar -xJf failed: " + failure.message)) }
  }
  if !ran.status.ok {
    return Err(fail(f"tar -xJf failed: {ran.stderr.trim()}"))
  }
  let binary = destination / "xfx"
  for required in ["xfx", "bin/xsh", "src", "modules", "xsht-config.ini"] {
    let location_path = destination / required
    if !(location_path.exists() ?? false) {
      return Err(fail(f"XFX archive is missing {required}"))
    }
  }
  let binary_arg = binary.display()
  let version_run = try run.capture --text --timeout=10s $binary_arg --version
  let versioned = match version_run {
    Ok(value) => value
    Err(failure) => { return Err(fail("XFX launcher did not report its version: " + failure.message)) }
  }
  if !versioned.status.ok or versioned.stdout.trim() != VERSION {
    return Err(fail(f"XFX launcher reported {versioned.stdout.trim()}, expected {VERSION}"))
  }
  Ok(Artifact(archive: location.display(), root: destination, binary: binary.display(), version: VERSION, target: target,
    sha256: digest, tag: tag))
}

## Creates a private scratch root for one checks or replay run.
export proc create_harness(binary: Str, scratch_base: Path) -> Result[Harness, Error] {
  let location = path.absolute(Path(binary))?
  if !(location.exists() ?? false) {
    return Err(fail("XFX binary is missing: " + location.display()))
  }
  let binary_arg = location.display()
  let version_run = try run.capture --text --timeout=10s $binary_arg --version
  let versioned = match version_run {
    Ok(value) => value
    Err(failure) => { return Err(fail("XFX binary did not report its version: " + failure.message)) }
  }
  if !versioned.status.ok or versioned.stdout.trim() != VERSION {
    return Err(fail(f"XFX binary reported {versioned.stdout.trim()}, expected {VERSION}"))
  }
  let artifact_root = location.parent()
  for required in ["bin/xsh", "src", "modules", "xsht-config.ini"] {
    if !((artifact_root / required).exists() ?? false) {
      return Err(fail(f"XFX artifact is missing {required} beside {location.display()}"))
    }
  }
  let shell = shell_environment()?
  let triple = host_triple()?
  let repo = fx_harness.repo_root()?
  scratch_base.mkdir(parents: true)?
  let nonce = match random.secure_bytes(3) {
    Ok(data) => data.hex()
    Err(_) => f"{process.current_pid()?}"
  }
  let root = scratch_base / f"xfx-code-mode-{nonce}"
  root.mkdir(parents: true)?
  Ok(Harness(binary: location.display(), artifactRoot: artifact_root, root: root, shellPath: shell, cache: xsh_cache(),
    xshTriple: triple, repo: repo))
}

## Removes the harness scratch tree.
export proc close_harness(harness: Harness) -> Result[Unit, Error] {
  let _ = harness.root.remove()
  Ok(())
}

proc signal_name(number: Int) -> Str {
  for entry in process.signals() {
    if entry.number == number {
      if entry.name.starts_with("SIG") {
        return entry.name
      }
      return "SIG" + entry.name
    }
  }
  f"SIG{number}"
}

proc exit_of(status: Status) -> Result[Exit, Error] {
  if status.signaled() {
    let number = status.signal_number()?
    Ok(Exit(code: null, signal: signal_name(number)))
  } else {
    Ok(Exit(code: status.exit_code()?, signal: null))
  }
}

proc header_end(buffer: Bytes) -> Int? {
  if let at = buffer.find(bytes.from_text("\r\n\r\n")) {
    return at + 4
  }
  null
}

proc complete_request_body(buffer: Bytes) -> Result[Bytes?, Error] {
  if buffer.len() > MAX_REQUEST_BYTES {
    return Err(fail("provider request too large"))
  }
  guard let end = header_end(buffer) else { return Ok(null) }
  let head_text = match buffer.slice(0, end).utf8() {
    Ok(text) => text
    Err(_) => { return Err(fail("invalid provider request headers")) }
  }
  let lines = head_text.split("\r\n")
  var length = 0
  for index in range(1, lines.len()) {
    let line = lines[index]
    if let at = line.find(":") {
      let name = line[0..at].trim().lower()
      let value = line[at + 1..].trim()
      if name == "content-length" {
        length = match value.parse_int() {
          Ok(number) => number
          Err(_) => 0
        }
      }
    }
  }
  if length < 0 {
    return Err(fail("invalid provider request length"))
  }
  if buffer.len() < end + length {
    return Ok(null)
  }
  Ok(buffer.slice(end, end + length))
}

proc sse_chunk(model: Any, delta: Map[Any], finish_reason: Any) -> Result[Str, Error] {
  var choice: Map[Any] = {}
  choice["index"] = 0
  choice["delta"] = delta
  choice["finish_reason"] = finish_reason
  var chunk: Map[Any] = {}
  chunk["id"] = "fixture"
  chunk["object"] = "chat.completion.chunk"
  chunk["created"] = 1
  chunk["model"] = model
  chunk["choices"] = [choice]
  Ok("data: " + json.encode(chunk)? + "\n\n")
}

proc usage_chunk(model: Any) -> Result[Str, Error] {
  var chunk: Map[Any] = {}
  chunk["id"] = "fixture"
  chunk["object"] = "chat.completion.chunk"
  chunk["created"] = 1
  chunk["model"] = model
  var empty: List[Any] = []
  chunk["choices"] = empty
  chunk["usage"] = {prompt_tokens: 1, completion_tokens: 1, total_tokens: 2}
  Ok("data: " + json.encode(chunk)? + "\n\n")
}

proc stream_body(body: Map[Any], step: fx_harness.Step, ids: List[Str]) -> Result[Str, Error] {
  let model = fx_harness.get_any(body, "model")
  var text = ""
  if let message = step.failure {
    var problem: Map[Any] = {}
    problem["type"] = "GoUsageLimitError"
    problem["message"] = message
    var root: Map[Any] = {}
    root["error"] = problem
    return Ok("data: " + json.encode(root)? + "\n\ndata: [DONE]\n\n")
  }
  if step.calls.len() > 0 {
    var tool_calls: List[Any] = []
    for index in range(step.calls.len()) {
      let call_value = step.calls[index]
      let arguments_text = if call_value.args == null { "{}" } else { json.encode(call_value.args)? }
      var function_object: Map[Any] = {}
      function_object["name"] = call_value.name
      function_object["arguments"] = arguments_text
      var entry: Map[Any] = {}
      entry["index"] = index
      entry["id"] = ids[index]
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
    delta["content"] = step.text
    text += sse_chunk(model, delta, null)?
    var empty: Map[Any] = {}
    text += sse_chunk(model, empty, "stop")?
  }
  text += usage_chunk(model)?
  Ok(text + "data: [DONE]\n\n")
}

proc send_http(handle: TcpConnection, status: Int, reason: Str, content_type: Str, body: Bytes) -> Unit {
  var head = f"HTTP/1.1 {status} {reason}\r\n"
  if content_type != "" {
    head += f"Content-Type: {content_type}\r\n"
  }
  head += f"Content-Length: {body.len()}\r\nConnection: close\r\n\r\n"
  let _ = handle.send(bytes.concat([bytes.from_text(head), body]), timeout: 10s)
  let _ = handle.close()
}

proc read_mcp_log(path: Path) -> Result[List[Any], Error] {
  if !(path.exists() ?? false) {
    return Ok([])
  }
  var entries: List[Any] = []
  for line in path.lines()? {
    if line.trim() != "" {
      entries = entries.push(json.decode(line)?)
    }
  }
  Ok(entries)
}

proc default_settings(port: Int, workspace: Path) -> Map[Any] {
  let _ = workspace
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
  var auth: Map[Any] = {type: "none"}
  var provider: Map[Any] = {}
  provider["protocol"] = "openai-chat-completions"
  provider["base_url"] = f"http://127.0.0.1:{port}/v1"
  provider["auth"] = auth
  var providers: Map[Any] = {}
  providers["omlx"] = provider
  var models: Map[Any] = {}
  models["omlx"] = "fixture-model"
  var tools: List[Any] = ["read_file", "write_file", "edit_file", "shell", "toolbox"]
  var settings: Map[Any] = {}
  settings["provider"] = "omlx"
  settings["models"] = models
  settings["providers"] = providers
  settings["tools"] = tools
  settings["permission"] = permission
  settings["effort"] = "high"
  settings["auto_upgrade"] = false
  settings["cache_warming"] = false
  settings["session_titles"] = false
  settings["max_agent_steps"] = 30
  settings["context"] = false
  settings
}

proc build_settings(port: Int, workspace: Path, extra: Map[Any]) -> Map[Any] {
  var settings = default_settings(port, workspace)
  for {key, value} in extra {
    settings[fx_harness.text_or(key, "")] = value
  }
  settings
}

proc make_context(body: Map[Any], requests: List[Any], memory: Map[Any], last_call_ids: List[Str]?, turn: Int, is_retry: Bool,
  dir: Path, home: Path, profile: Path, state: Path, workspace: Path, root: Path) -> NextContext {
  NextContext(body: body, requests: requests, memory: memory, lastCallIds: last_call_ids, turn: turn, isRetry: is_retry,
    dir: dir, home: home, profile: profile, state: state, workspace: workspace, root: root)
}

## Runs one XFX ask session against the loopback provider, ending and reaping its process group.
export proc run_session(
  harness: Harness,
  prompt: Str,
  next: Next,
  settings: Map[Any] = {},
  setup: Setup? = null,
  timeout_ms: Int = 30000,
  reuse_dir: Path? = null,
  resume: Str? = null,
  extra_args: List[Str] = [],
  use_mcp: Bool = true,
  memory: Map[Any] = {},
  env_extra: Map[Str] = {},
  signal_label: Str = "xfx-checks",
  extra_roots: List[Path] = [],
  ask_args: List[Str]? = null,
  settings_builder: SettingsBuilder? = null,
) -> Result[Outcome, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  defer { let _ = listener.close() }
  let port = listener.port

  var dir = harness.root
  if let given = reuse_dir {
    dir = given
  } else {
    let nonce = match random.secure_bytes(3) {
      Ok(data) => data.hex()
      Err(_) => f"{process.current_pid()?}"
    }
    dir = harness.root / f"session-{nonce}"
  }
  let home = dir / "home"
  let profile = dir / "profile"
  let state = dir / "state"
  let workspace = dir / "workspace"
  for directory in [home, profile, state, workspace] {
    directory.mkdir(parents: true)?
  }
  let log_path = dir / "mcp-log.jsonl"
  if let callback = setup {
    callback(SetupContext(dir: dir, home: home, profile: profile, state: state, workspace: workspace, root: dir))?
  }
  var final_settings = build_settings(port, workspace, settings)
  if let builder = settings_builder {
    final_settings = builder(port, workspace)?
  }
  fp"{profile}/settings.json".write(json.encode(final_settings)?)?
  if use_mcp {
    let wrapper = dir / "mcp-fixture.sh"
    let wrapper_text = "#!/bin/sh\n" +
      f"export FX_FIXTURE_MCP_LOG={shell_quote(log_path.display())}\n" +
      f"export FX_FIXTURE_WORKSPACE={shell_quote(workspace.display())}\n" +
      "exec /bin/sh " + shell_quote(f"{harness.repo}/bootstrap/xsh-run") + " " + shell_quote(harness.xshTriple) + " " +
      shell_quote(f"{harness.repo}/bootstrap/xsh-runtime.lock") + " " +
      shell_quote(f"{harness.repo}/tools/code-mode/bench/fx_mcp_fixture.xsh") + "\n"
    wrapper.write(wrapper_text, mode: 0o755)?
    var fixture: Map[Any] = {}
    fixture["command"] = wrapper.display()
    var mcp_servers: Map[Any] = {}
    mcp_servers["fixture"] = fixture
    var mcp_config: Map[Any] = {}
    mcp_config["mcp"] = mcp_servers
    fp"{profile}/mcp.json".write(json.encode(mcp_config)?)?
  }

  var environment: Map[Str] = {}
  environment["PATH"] = harness.shellPath
  environment["HOME"] = home.display()
  environment["FX_HOME"] = profile.display()
  environment["XFX_STATE_HOME"] = state.display()
  environment["SHELL"] = "/bin/sh"
  environment["TMPDIR"] = dir.display()
  if let cache = harness.cache {
    environment["SYNC_XSH_CACHE"] = cache
  }
  for {key, value} in env_extra {
    environment[key] = value
  }
  var env_bytes: Map[Bytes] = {}
  for {key, value} in environment {
    env_bytes[key] = bytes.from_text(value)
  }

  let base_args: List[Str] = if let explicit = ask_args {
    explicit
  } else {
    ["ask", "--json", "--provider", "omlx", "--model", "fixture-model", "--effort", "high", "--timeout", "60"]
  }
  var session_args = base_args
  if let session_id = resume {
    if session_id != "" {
      session_args = session_args + ["--resume", session_id]
    }
  }
  session_args = session_args + extra_args + ["--", prompt]

  let stdout_path = dir / "stdout"
  let stderr_path = dir / "stderr"
  var argv = [harness.binary] + session_args
  let command = process.command_argv(harness.binary, argv, cwd: workspace, env: env_bytes, env_clear: true,
    stdin: p"/dev/null", stdout: stdout_path, stderr: stderr_path)
  let child = spawn command?
  var reaped = false
  defer {
    if !reaped {
      let _ = process.kill_group(child.pid, "KILL")
      let _ = process.wait_timeout([child], 15s)
    }
    fx_harness.cleanup_group(child.pid)
  }

  var requests: List[Any] = []
  var provider_errors: List[Str] = []
  var conns: List[Conn] = []
  var last_call_ids: List[Str]? = null
  var turn = 0
  var started = fx_harness.now_ms()?
  var first_request_at: Int? = null
  var exit_status: Exit? = null
  var timed_out = false

  loop {
    let pending_signals = match unix.take_signals() {
      Ok(names) => names
      Err(_) => []
    }
    if pending_signals.len() > 0 {
      let _ = process.kill_group(child.pid, "KILL")
      let _ = process.wait_timeout([child], 15s)
      reaped = true
      fx_harness.cleanup_group(child.pid)
      let _ = harness.root.remove()
      for root in extra_roots {
        let _ = root.remove()
      }
      let signal_name_value = pending_signals[0]
      let shown = if signal_name_value.starts_with("SIG") { signal_name_value } else { "SIG" + signal_name_value }
      let _ = io.write_stderr(f"{signal_label}: {shown}: stopped 1 child process(es) and removed scratch\n")
      let _ = io.flush_stdout()
      let _ = io.flush_stderr()
      let _ = process.set_signal_action(signal_name_value, "default")
      let _ = process.kill(process.current_pid()?, signal_name_value)
      exit 128
    }

    let current = fx_harness.now_ms()?
    if exit_status == null and current - started >= timeout_ms {
      timed_out = true
      let _ = process.kill_group(child.pid, "KILL")
      let finished = process.wait_timeout([child], 15s)?
      reaped = true
      if let done = finished {
        exit_status = exit_of(done.status)?
      } else {
        exit_status = Exit(code: null, signal: "SIGKILL")
      }
    }

    if exit_status == null {
      let finished = process.wait_timeout([child], 0ms)?
      if let done = finished {
        reaped = true
        exit_status = exit_of(done.status)?
      }
    }

    if exit_status != null {
      break
    }

    match listener.accept(timeout: 1ms) {
      Ok(handle) => {
        conns = conns.push(Conn(handle: handle, buffer: bytes.from_text(""), hasRequest: false, body: {}))
      }
      Err(failure) => {
        if !(failure is NetError.Timeout) {
          return Err(fail(failure.message))
        }
      }
    }

    var next_conns: List[Conn] = []
    for conn in conns {
      if conn.hasRequest {
        let context = make_context(conn.body, requests, memory, last_call_ids, turn, true, dir, home, profile, state, workspace, dir)
        match next(context) {
          Ok(step_option) => {
            guard let step = step_option else {
              next_conns = next_conns.push(conn)
              continue
            }
            turn += 1
            let ids = [f"call_{turn}_{index}" for index in range(step.calls.len())]
            if step.calls.len() > 0 {
              last_call_ids = ids
            } else {
              last_call_ids = null
            }
            let streamed = stream_body(conn.body, step, ids)?
            send_http(conn.handle, 200, "OK", "text/event-stream", bytes.from_text(streamed))
          }
          Err(failure) => {
            provider_errors = provider_errors.push(failure.message)
            send_http(conn.handle, 500, "Internal Server Error", "", bytes.from_text(""))
          }
        }
        continue
      }
      match conn.handle.recv(65536, timeout: 0ms) {
        Ok(chunk) => {
          if chunk.len() == 0 {
            let _ = conn.handle.close()
            continue
          }
          let buffer = bytes.concat([conn.buffer, chunk])
          match complete_request_body(buffer) {
            Ok(body_option) => {
              guard let body_bytes = body_option else {
                next_conns = next_conns.push(Conn(handle: conn.handle, buffer: buffer, hasRequest: false, body: {}))
                continue
              }
              let body_text = match body_bytes.utf8() {
                Ok(text) => text
                Err(_) => {
                  provider_errors = provider_errors.push("provider request is not UTF-8")
                  send_http(conn.handle, 500, "Internal Server Error", "", bytes.from_text(""))
                  continue
                }
              }
              let decoded = match json.decode(body_text) {
                Ok(value) => value
                Err(failure) => {
                  provider_errors = provider_errors.push("provider request is not JSON: " + failure.message)
                  send_http(conn.handle, 500, "Internal Server Error", "", bytes.from_text(""))
                  continue
                }
              }
              let body = match decoded.require(Map[Any]) {
                Ok(table) => table
                Err(_) => {
                  provider_errors = provider_errors.push("provider request body must be an object")
                  send_http(conn.handle, 500, "Internal Server Error", "", bytes.from_text(""))
                  continue
                }
              }
              requests = requests.push(body)
              let current_ms = fx_harness.now_ms()?
              if first_request_at == null {
                first_request_at = current_ms
              }
              let context = make_context(body, requests, memory, last_call_ids, turn, false, dir, home, profile, state, workspace, dir)
              match next(context) {
                Ok(step_option) => {
                  guard let step = step_option else {
                    next_conns = next_conns.push(Conn(handle: conn.handle, buffer: buffer, hasRequest: true, body: body))
                    continue
                  }
                  turn += 1
                  let ids = [f"call_{turn}_{index}" for index in range(step.calls.len())]
                  if step.calls.len() > 0 {
                    last_call_ids = ids
                  } else {
                    last_call_ids = null
                  }
                  let streamed = stream_body(body, step, ids)?
                  send_http(conn.handle, 200, "OK", "text/event-stream", bytes.from_text(streamed))
                }
                Err(failure) => {
                  provider_errors = provider_errors.push(failure.message)
                  send_http(conn.handle, 500, "Internal Server Error", "", bytes.from_text(""))
                }
              }
            }
            Err(failure) => {
              provider_errors = provider_errors.push(failure.message)
              send_http(conn.handle, 500, "Internal Server Error", "", bytes.from_text(""))
            }
          }
        }
        Err(failure) => {
          if failure is NetError.Timeout {
            next_conns = next_conns.push(conn)
          } else {
            let _ = conn.handle.close()
          }
        }
      }
    }
    conns = next_conns
  }

  for conn in conns {
    let _ = conn.handle.close()
  }

  let wall_ms = fx_harness.now_ms()? - started
  let setup_ms: Int? = if first_request_at == null { null } else { first_request_at - started }
  let stdout_text = match stdout_path.read_bytes() {
    Ok(data) => data.decode_lossy()
    Err(_) => ""
  }
  let stderr_text = match stderr_path.read_bytes() {
    Ok(data) => data.decode_lossy()
    Err(_) => ""
  }
  var result: Any = null
  var lines: List[Str] = []
  for line in stdout_text.trim().lines() {
    if line != "" {
      lines = lines.push(line)
    }
  }
  if lines.len() > 0 {
    let last = lines[lines.len() - 1]
    match json.decode(last) {
      Ok(value) => { result = value }
      Err(failure) => {
        if !timed_out {
          provider_errors = provider_errors.push("unparsable xfx output: " + failure.message)
        }
      }
    }
  }
  let mcp_log = read_mcp_log(log_path)?
  Ok(Outcome(pid: child.pid, dir: dir, home: home, profile: profile, state: state, workspace: workspace, root: dir,
    logPath: log_path, args: session_args, exit: exit_status, stdout: stdout_text, stderr: stderr_text, result: result,
    timedOut: timed_out, requests: requests, providerErrors: provider_errors, wallMs: wall_ms, setupMs: setup_ms, mcpLog: mcp_log))
}

## Runs one command isolated from the host environment through an env -i wrapper script.
export proc run_isolated(dir: Path, env_words: Map[Str], argv: List[Str]) -> Result[Run, Error] {
  let wrapper = dir / "isolated-env.sh"
  var parts: List[Str] = ["exec", "env", "-i"]
  for {key, value} in env_words {
    parts = parts.push(f"{key}={shell_quote(value)}")
  }
  parts = parts.push("\"$@\"")
  wrapper.write("#!/bin/sh\n" + parts.join(" ") + "\n", mode: 0o755)?
  let wrapper_arg = wrapper.display()
  let captured = try run.capture --text --timeout=60s $wrapper_arg @argv
  let ran = match captured {
    Ok(value) => value
    Err(failure) => { return Err(fail(failure.message)) }
  }
  if ran.status.signaled() {
    return Err(fail("isolated command was signaled"))
  }
  Ok(Run(code: ran.status.exit_code()?, out: ran.stdout, err: ran.stderr))
}
