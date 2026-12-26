##! FX loopback harness for the deterministic code-mode checks: a private scratch FX_HOME, a scripted HTTP/SSE provider in this process, a stdio MCP fixture, process-group cleanup and the outcome record.

error HarnessError = Failed(message: Str)

type FxAsset = {asset: Str, sha256: Str, binary_sha256: Str, shell: Str}
type FxRelease = {version: Str, tag: Str, source_revision: Str, targets: Map[FxAsset]}

## Exit status of FX: an ordinary code or a signal name.
export type Exit = {code: Int?, signal: Str?}
## Verified pinned FX binary identity.
export type FxInfo = {binary: Str, sha256: Str, version: Str, tag: Str, source_revision: Str, target: Str}

## One scripted model tool call.
export type Call = {name: Str, args: Any}
## One scripted model reply: tool calls or final text.
export type Step = {calls: List[Call], text: Str}

## Provider request handed to a scripted step callback.
export type NextContext = {body: Map[Any], requests: List[Any], memory: Map[Any], lastCallIds: List[Str]?, turn: Int, isRetry: Bool,
  dir: Path, workspace: Path, root: Path, home: Path, profile: Path}
## Scripted provider callback; null holds the response for a later retry.
export type Next = proc(ctx: NextContext) -> Result[Step?, Error]
## Per-session scratch paths given to a setup callback.
export type SetupContext = {dir: Path, home: Path, profile: Path, workspace: Path, root: Path}
## Session setup callback.
export type Setup = proc(ctx: SetupContext) -> Result[Unit, Error]
## Live session state given to an on_spawn callback while FX runs.
export type OnSpawnContext = {pid: Int, childExited: Bool, workspace: Path, dir: Path, root: Path, home: Path, profile: Path, logPath: Path}
## Polled callback run beside FX; true once finished.
export type OnSpawn = proc(ctx: OnSpawnContext) -> Result[Bool, Error]
type ShellEnvironment = {path: Str, jaq: Path}

## Scratch root and launch facts shared across sessions.
export type Harness = {binary: Str, root: Path, shellPath: Str, cache: Str?, xshTriple: Str, fixtureArgs: List[Str]}

## One completed or timed-out FX session.
export type Outcome = {pid: Int, dir: Path, home: Path, profile: Path, workspace: Path, root: Path, logPath: Path,
  args: List[Str], exit: Exit?, stdout: Str, stderr: Str, result: Any, timedOut: Bool,
  requests: List[Any], providerErrors: List[Str], wallMs: Int, setupMs: Int?, mcpLog: List[Any]}

type Conn = {handle: TcpConnection, buffer: Bytes, hasRequest: Bool, body: Map[Any]}

const NS_PER_MS = 1000000
const MAX_REQUEST_BYTES = 4194304

proc fail(message: Str) -> Error {
  HarnessError.Failed(message)
}

## Builds one tool call record.
export proc call(name: Str, args: Any = null) -> Call {
  Call(name: name, args: args)
}

## Builds a reply that makes the listed tool calls.
export proc calls_step(calls: List[Call]) -> Step {
  Step(calls: calls, text: "")
}

## Builds a final text reply.
export proc text_step(text: Str) -> Step {
  Step(calls: [], text: text)
}

## Monotonic milliseconds.
export proc now_ms() -> Result[Int, Error] {
  Ok(time.monotonic()? / NS_PER_MS)
}

## The repository root above this module.
export proc repo_root() -> Result[Path, Error] {
  module_repo_root()
}

## Counts tool calls in an FX result envelope by the benchmark's tool names.
export type ToolSummary = {ops: Map[Any], errors: Int, calls: Int}

## Counts tool calls in an FX result envelope by the benchmark's tool names.
export proc tool_call_summary(result: Any) -> Result[ToolSummary, Error] {
  let map = as_map(result)
  let calls = as_list(get_any(map, "tool_calls"))
  var ops: Map[Any] = {}
  var errors = 0
  for call_value in calls {
    let call = as_map(call_value)
    if text_or(get_any(call, "status"), "") == "error" {
      errors += 1
    }
    let name = text_or(get_any(call, "name"), "")
    let key = if name == "read_file" { "read" } else if name == "edit_file" or name == "write_file" { "edit" } else if name == "shell" { "bash" } else { name }
    ops[key] = int_or(get_any(ops, key), 0) + 1
  }
  Ok(ToolSummary(ops: ops, errors: errors, calls: calls.len()))
}

## Captures INT, TERM and HUP so a session can clean up before dying by the signal.
export proc listen_signals() -> Result[Unit, Error] {
  unix.signal_setup(["INT", "TERM", "HUP"])?
  Ok(())
}

## Reads one key from a dynamic map, null when absent.
export proc get_any(table: Map[Any], key: Str) -> Any {
  match table.get(key) {
    Ok(value) => value
    Err(_) => null
  }
}

## Treats a dynamic value as an object, empty when it is not one.
export proc as_map(value: Any) -> Map[Any] {
  match value.require(Map[Any]) {
    Ok(table) => table
    Err(_) => {
      let empty: Map[Any] = {}
      empty
    }
  }
}

## Treats a dynamic value as a list, empty when it is not one.
export proc as_list(value: Any) -> List[Any] {
  match value.require(List[Any]) {
    Ok(items) => items
    Err(_) => {
      let empty: List[Any] = []
      empty
    }
  }
}

## Reads a dynamic value as text, with a fallback.
export proc text_or(value: Any, fallback: Str) -> Str {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => fallback
  }
}

## Reads a dynamic value as an Int, with a fallback.
export proc int_or(value: Any, fallback: Int) -> Int {
  match value.require(Int) {
    Ok(number) => number
    Err(_) => fallback
  }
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

## Kills a process group and waits until it is gone, bounded at one second.
export proc cleanup_group(pgid: Int) -> Unit {
  let _ = process.kill_group(pgid, "KILL")
  for _ in range(200) {
    match process.kill_group(pgid, "0") {
      Ok(_) => { let _ = time.sleep(5ms) }
      Err(_) => { break }
    }
  }
}

proc host_target() -> Result[Str, Error] {
  let kernel = (run.text uname -s).trim()
  let machine = (run.text uname -m).trim()
  match [kernel, machine] {
    ["Darwin", "arm64"] => Ok("darwin-arm64")
    ["Linux", "x86_64"] => Ok("linux-x64")
    ["Linux", "aarch64"] => Ok("linux-arm64")
    ["Linux", "arm64"] => Ok("linux-arm64")
    else => Ok(f"{kernel.lower()}-{machine.lower()}")
  }
}

proc xsh_triple() -> Result[Str, Error] {
  let kernel = (run.text uname -s).trim()
  let machine = (run.text uname -m).trim()
  match [kernel, machine] {
    ["Darwin", "arm64"] => Ok("aarch64-apple-darwin")
    ["Linux", "x86_64"] => Ok("x86_64-unknown-linux-musl")
    ["Linux", "aarch64"] => Ok("aarch64-unknown-linux-musl")
    ["Linux", "arm64"] => Ok("aarch64-unknown-linux-musl")
    else => Err(fail(f"unsupported XSH host: {kernel} {machine}"))
  }
}

proc module_repo_root() -> Result[Path, Error] {
  guard let file = module.path() else { return Err(fail("fx_harness.xsh has no module path")) }
  let bench = file.parent()
  let code_mode = bench.parent()
  let tools = code_mode.parent()
  Ok(tools.parent())
}

## Checks that binary matches the checked-in FX pin digest and reports its version.
export proc verify_fx_binary(binary: Str) -> Result[FxInfo, Error] {
  let root = module_repo_root()?
  let pin_path = fp"{root}/tools/subagent-bridge/experiment/fx/pin.json"
  let release = json.decode(pin_path.read_text()?)?.require(FxRelease)?
  let target = host_target()?
  let pin = match release.targets.get(target) {
    Ok(asset) => asset
    Err(_) => { return Err(fail("no pinned FX " + release.version + " artifact for " + target)) }
  }
  let location = path.absolute(Path(binary))?
  if !(location.exists() ?? false) {
    return Err(fail("FX binary is missing: " + location.display()))
  }
  let digest = hash.sha256(location)?.hex()
  if digest != pin.binary_sha256 {
    return Err(fail("FX binary " + location.display() + " does not match the checked-in release pin"))
  }
  let version_run = try run.capture --text --timeout=5s $binary --version
  let ran = match version_run {
    Ok(value) => value
    Err(failure) => { return Err(fail("FX binary " + location.display() + " did not report version " + release.version + ": " + failure.message)) }
  }
  let printed = if ran.stdout.trim() != "" { ran.stdout.trim() } else { ran.stderr.trim() }
  if !ran.status.ok or ran.stdout.trim() != release.version {
    return Err(fail("FX binary " + location.display() + " did not report version " + release.version + ": " + printed))
  }
  Ok(FxInfo(binary: location.display(), sha256: digest, version: release.version, tag: release.tag, source_revision: release.source_revision, target: target))
}

proc executable_on_path(entries: List[Str], name: Str) -> Result[Path, Error] {
  for entry in entries {
    let candidate = fp"{entry}/{name}"
    if fs.access(candidate, execute: true) ?? false {
      return Ok(candidate)
    }
  }
  Err(fail(name + " is not on PATH"))
}

proc shell_environment() -> Result[ShellEnvironment, Error] {
  var entries: List[Str] = []
  let raw_path = env.get("PATH") ?? ""
  for entry in raw_path.split(":") {
    if entry != "" {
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
  let jaq = executable_on_path(entries, "jaq")?
  var directories: List[Str] = [jaq.parent().display()]
  for entry in raw_path.split(":") {
    if entry != "" and !(entry in directories) {
      directories = directories.push(entry)
    }
  }
  let path_value = if directories.len() > 0 { directories.join(":") } else { "/usr/bin:/bin" }
  Ok({path: path_value, jaq: jaq})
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

## Creates a private scratch root and resolves the shell PATH, XSH runtime triple and fixture command.
export proc create_fx_harness(binary: Str, scratch_base: Path) -> Result[Harness, Error] {
  let shell = shell_environment()?
  let cache = xsh_cache()
  let triple = xsh_triple()?
  let repo_root = module_repo_root()?
  scratch_base.mkdir(parents: true)?
  let nonce = match random.secure_bytes(3) {
    Ok(data) => data.hex()
    Err(_) => f"{process.current_pid()?}"
  }
  let root = scratch_base / f"fx-code-mode-{nonce}"
  root.mkdir(parents: true)?
  let fixture_args = ["/bin/sh", f"{repo_root}/bootstrap/xsh-run", triple, f"{repo_root}/bootstrap/xsh-runtime.lock",
    f"{repo_root}/tools/code-mode/bench/fx_mcp_fixture.xsh"]
  Ok(Harness(binary: binary, root: root, shellPath: shell.path, cache: cache, xshTriple: triple, fixtureArgs: fixture_args))
}

## Removes the harness scratch tree.
export proc close_harness(harness: Harness) -> Result[Unit, Error] {
  harness.root.remove()?
  Ok(())
}

## Text of a chat message content field, joining text parts.
export proc message_text(message: Any) -> Str {
  let entry = as_map(message)
  let content = get_any(entry, "content")
  if content is Str {
    return text_or(content, "")
  }
  let parts = as_list(content)
  var texts: List[Str] = []
  for part in parts {
    texts = texts.push(text_or(get_any(as_map(part), "text"), ""))
  }
  texts.join("")
}

## All tool-role messages in a provider request body.
export proc tool_messages(body: Map[Any]) -> List[Any] {
  let messages = as_list(get_any(body, "messages"))
  var found: List[Any] = []
  for message in messages {
    if text_or(get_any(as_map(message), "role"), "") == "tool" {
      found = found.push(message)
    }
  }
  found
}

## Tool result texts for the last assistant call batch in a provider request body.
export proc tool_content_results(body: Map[Any], last_call_ids: List[Str]?) -> List[Str] {
  let all = as_list(get_any(body, "messages"))
  var last_call = -1
  var index = all.len()
  while index > 0 {
    index -= 1
    let message = as_map(all[index])
    let role = text_or(get_any(message, "role"), "")
    let calls = as_list(get_any(message, "tool_calls"))
    if role == "assistant" and calls.len() > 0 {
      last_call = index
      break
    }
  }
  if last_call >= 0 {
    var trailing: List[Any] = []
    for position in range(last_call + 1, all.len()) {
      let message = as_map(all[position])
      if text_or(get_any(message, "role"), "") == "tool" {
        trailing = trailing.push(message)
      }
    }
    if trailing.len() > 0 {
      var ids: List[Str] = []
      for call_value in as_list(get_any(as_map(all[last_call]), "tool_calls")) {
        ids = ids.push(text_or(get_any(as_map(call_value), "id"), ""))
      }
      var results: List[Str] = []
      for message_value in trailing {
        let message = as_map(message_value)
        let call_id = text_or(get_any(message, "tool_call_id"), "")
        var matched: Map[Any]? = null
        if call_id in ids {
          for candidate in trailing {
            if text_or(get_any(as_map(candidate), "tool_call_id"), "") == call_id {
              matched = as_map(candidate)
              break
            }
          }
        }
        results = results.push(message_text(matched ?? message))
      }
      return results
    }
  }
  guard let ids = last_call_ids else { return [] }
  let messages = tool_messages(body)
  var results: List[Str] = []
  for call_id in ids {
    var found = ""
    for message_value in messages {
      let message = as_map(message_value)
      if text_or(get_any(message, "tool_call_id"), "") == call_id {
        found = message_text(message)
        break
      }
    }
    results = results.push(found)
  }
  results
}

## Output delta of an FX shell tool result, or the raw content when it is not that envelope.
export proc shell_output(content: Str) -> Str {
  match json.decode(content) {
    Ok(value) => {
      let parsed = as_map(value)
      if ("output_delta" in parsed) or ("exit_code" in parsed) or ("state" in parsed) {
        let delta = get_any(parsed, "output_delta")
        if delta is Str {
          return text_or(delta, "")
        }
        let stdout = get_any(parsed, "stdout")
        if stdout is Str {
          return text_or(stdout, "")
        }
        return ""
      }
      content
    }
    Err(_) => content
  }
}

proc write_profiles(profile_root: Path, profiles: Map[Any]) -> Result[Unit, Error] {
  for {key, value} in profiles {
    let name = text_or(key, "")
    if name == "" {
      continue
    }
    let directory = fp"{profile_root}/agents/{name}"
    directory.mkdir(parents: true)?
    let profile = as_map(value)
    var json_profile: Map[Any] = {}
    var prompt: Str? = null
    for {key: field, value: field_value} in profile {
      let field_name = text_or(field, "")
      if field_name == "prompt" {
        if field_value is Str {
          prompt = text_or(field_value, "")
        }
      } else {
        json_profile[field_name] = field_value
      }
    }
    fp"{directory}/profile.json".write(json.encode(json_profile)?)?
    if let text = prompt {
      fp"{directory}/prompt.md".write(text)?
    }
  }
  Ok()
}

proc default_settings(port: Int, workspace: Path) -> Map[Any] {
  var permission: Map[Any] = {}
  permission["*"] = "deny"
  permission["read"] = "allow"
  permission["edit"] = "allow"
  permission["shell"] = "allow"
  permission["toolbox"] = "allow"
  permission["capability_search"] = "allow"
  permission["skill"] = "allow"
  permission["mcp_select_tool"] = "allow"
  permission["web_fetch"] = "deny"
  permission["subagent"] = "deny"

  var metadata_entry: Map[Any] = {}
  metadata_entry["context_window"] = 32768
  metadata_entry["max_output_tokens"] = 2048
  metadata_entry["supports_tool_use"] = true
  var effort: Map[Any] = {}
  effort["reasoning_effort"] = "high"
  var efforts: Map[Any] = {}
  efforts["high"] = effort
  metadata_entry["reasoning_efforts"] = efforts
  var model_metadata: Map[Any] = {}
  model_metadata["fixture-model"] = metadata_entry
  model_metadata["deepseek-v4.1-flash"] = metadata_entry

  var auth: Map[Any] = {}
  auth["type"] = "none"
  var provider: Map[Any] = {}
  provider["protocol"] = "openai-chat-completions"
  provider["base_url"] = f"http://127.0.0.1:{port}/v1"
  provider["auth"] = auth
  provider["model_metadata"] = model_metadata

  var providers: Map[Any] = {}
  providers["omlx"] = provider
  var models: Map[Any] = {}
  models["omlx"] = "fixture-model"
  var workspace_settings: Map[Any] = {}
  workspace_settings["enableAllProjectMcpServers"] = false
  var workspaces: Map[Any] = {}
  workspaces[workspace.display()] = workspace_settings

  var settings: Map[Any] = {}
  settings["auto_upgrade"] = false
  settings["cache_warming"] = false
  settings["session_titles"] = false
  settings["max_agent_steps"] = 30
  settings["context"] = false
  settings["provider"] = "omlx"
  settings["models"] = models
  settings["providers"] = providers
  settings["permission"] = permission
  settings["workspaces"] = workspaces
  settings
}

proc build_settings(port: Int, workspace: Path, extra: Map[Any]) -> Map[Any] {
  var settings = default_settings(port, workspace)
  for {key, value} in extra {
    settings[text_or(key, "")] = value
  }
  settings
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

proc stream_body(body: Map[Any], step: Step, ids: List[Str]) -> Result[Str, Error] {
  let model = get_any(body, "model")
  var text = ""
  if step.calls.len() > 0 {
    var tool_calls: List[Any] = []
    for index in range(step.calls.len()) {
      let call_value = step.calls[index]
      let arguments_text = if call_value.args is Map[Any] {
        json.encode(call_value.args)?
      } else if call_value.args == null {
        "{}"
      } else {
        json.encode(call_value.args)?
      }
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

proc make_context(body: Map[Any], requests: List[Any], memory: Map[Any], last_call_ids: List[Str]?, turn: Int, is_retry: Bool,
  dir: Path, home: Path, profile: Path, workspace: Path, root: Path) -> NextContext {
  NextContext(body: body, requests: requests, memory: memory, lastCallIds: last_call_ids, turn: turn, isRetry: is_retry,
    dir: dir, home: home, profile: profile, workspace: workspace, root: root)
}

## Runs one FX ask session against the loopback provider, ending and reaping its process group.
export proc run_session(
  harness: Harness,
  prompt: Str,
  next: Next,
  settings: Map[Any] = {},
  profiles: Map[Any] = {},
  setup: Setup? = null,
  on_spawn: OnSpawn? = null,
  timeout_ms: Int = 30000,
  reuse_dir: Path? = null,
  resume: Str? = null,
  extra_args: List[Str] = [],
  retain_group: Bool = false,
  use_mcp: Bool = true,
  memory: Map[Any] = {},
  mcp_env: Map[Str] = {},
  env_extra: Map[Str] = {},
  signal_label: Str = "fx-checks",
  extra_roots: List[Path] = [],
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
  let workspace = dir / "workspace"
  for directory in [home, profile, workspace] {
    directory.mkdir(parents: true)?
  }
  let log_path = dir / "mcp-log.jsonl"
  if let callback = setup {
    callback(SetupContext(dir: dir, home: home, profile: profile, workspace: workspace, root: dir))?
  }
  let final_settings = build_settings(port, workspace, settings)
  fp"{profile}/settings.json".write(json.encode(final_settings)?)?
  if use_mcp {
    var environment: Map[Any] = {}
    environment["FX_FIXTURE_MCP_LOG"] = log_path.display()
    environment["FX_FIXTURE_WORKSPACE"] = workspace.display()
    if let cache_path = harness.cache {
      environment["SYNC_XSH_CACHE"] = cache_path
    }
    for {key, value} in mcp_env {
      environment[key] = value
    }
    var fixture: Map[Any] = {}
    fixture["type"] = "local"
    fixture["command"] = harness.fixtureArgs
    fixture["enabled"] = true
    fixture["environment"] = environment
    var mcp_servers: Map[Any] = {}
    mcp_servers["fixture"] = fixture
    var mcp_config: Map[Any] = {}
    mcp_config["mcp"] = mcp_servers
    fp"{profile}/mcp.json".write(json.encode(mcp_config)?)?
  }
  write_profiles(profile, profiles)?

  # FX runs commands in a login shell: Alpine's /etc/profile replaces PATH, and usr's sh reports a missing config.sh.
  fp"{home}/.profile".write(f"export PATH='{harness.shellPath}'\n")?
  fp"{home}/.config/sh".mkdir(parents: true)?
  fp"{home}/.config/sh/config.sh".write("")?

  var environment: Map[Str] = {}
  environment["PATH"] = harness.shellPath
  environment["HOME"] = home.display()
  environment["FX_HOME"] = profile.display()
  environment["FX_AUTO_UPGRADE"] = "0"
  environment["FX_DISABLE_KEYCHAIN"] = "1"
  environment["FX_HERDR"] = "0"
  environment["FX_SOUND"] = "off"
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

  var session_args: List[Str] = ["ask", "--json", "--provider", "omlx", "--model", "fixture-model", "--effort", "high"]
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
    if !retain_group {
      cleanup_group(child.pid)
    }
  }

  var requests: List[Any] = []
  var provider_errors: List[Str] = []
  var conns: List[Conn] = []
  var last_call_ids: List[Str]? = null
  var turn = 0
  var started = now_ms()?
  var first_request_at: Int? = null
  var exit_status: Exit? = null
  var timed_out = false
  var on_spawn_done = on_spawn == null
  var on_spawn_deadline = started + 10000

  loop {
    let pending_signals = match unix.take_signals() {
      Ok(names) => names
      Err(_) => []
    }
    if pending_signals.len() > 0 {
      let _ = process.kill_group(child.pid, "KILL")
      let _ = process.wait_timeout([child], 15s)
      reaped = true
      cleanup_group(child.pid)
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

    let current = now_ms()?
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

    if !on_spawn_done {
      if let callback = on_spawn {
        let context = OnSpawnContext(pid: child.pid, childExited: exit_status != null, workspace: workspace, dir: dir,
          root: dir, home: home, profile: profile, logPath: log_path)
        match callback(context) {
          Ok(done) => { if done { on_spawn_done = true } }
          Err(failure) => {
            provider_errors = provider_errors.push(failure.message)
            on_spawn_done = true
          }
        }
      } else {
        on_spawn_done = true
      }
    }

    if exit_status == null {
      let finished = process.wait_timeout([child], 0ms)?
      if let done = finished {
        reaped = true
        exit_status = exit_of(done.status)?
        if !on_spawn_done {
          if let callback = on_spawn {
            let context = OnSpawnContext(pid: child.pid, childExited: true, workspace: workspace, dir: dir,
              root: dir, home: home, profile: profile, logPath: log_path)
            match callback(context) {
              Ok(done) => { if !done { provider_errors = provider_errors.push("FX exited before on_spawn finished") } }
              Err(failure) => { provider_errors = provider_errors.push(failure.message) }
            }
          }
          on_spawn_done = true
        }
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
        let context = make_context(conn.body, requests, memory, last_call_ids, turn, true, dir, home, profile, workspace, dir)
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
              let current_ms = now_ms()?
              if first_request_at == null {
                first_request_at = current_ms
              }
              let context = make_context(body, requests, memory, last_call_ids, turn, false, dir, home, profile, workspace, dir)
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

  let wall_ms = now_ms()? - started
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
          provider_errors = provider_errors.push("unparsable fx output: " + failure.message)
        }
      }
    }
  }
  let mcp_log = read_mcp_log(log_path)?
  Ok(Outcome(pid: child.pid, dir: dir, home: home, profile: profile, workspace: workspace, root: dir, logPath: log_path,
    args: session_args, exit: exit_status, stdout: stdout_text, stderr: stderr_text, result: result, timedOut: timed_out,
    requests: requests, providerErrors: provider_errors, wallMs: wall_ms, setupMs: setup_ms, mcpLog: mcp_log))
}
