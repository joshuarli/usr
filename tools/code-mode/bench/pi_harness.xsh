##! Pi replay harness over sdk_host: a private scratch root, one SDK host per trial, scripted model answers from workload plans, hook and request measurement, signal cleanup and trial records.

use pi_workloads
use sdk_host

error PiError = Failed(message: Str)

## A harness scratch root, its runtime directory, the repository root that holds sdk-host and the signal cleanup identity.
export type Harness = {root: Path, runtime: Path, repo: Path, label: Str, signalRoots: List[Path]}
## Provider request measurements for one trial.
export type Measure = {requests: Int, toolResultBytes: Int, replayedToolBytes: Int, requestBytes: Int, declBytes: Int, offered: List[Str]}
## One observed tool hook event.
export type HookEntry = {phase: Str, name: Str, parent: Str?, isError: Bool?}
## Counts of underlying tool operations, outer codemode calls and failed calls.
export type Operations = {ops: Map[Any], outer: Int, errors: Int, total: Int}
## One replay trial outcome.
export type Trial = {workload: Str, arm: Str, valid: Bool, reasons: List[Str], wallMs: Float, setupMs: Float,
  requests: Int, toolResultBytes: Int, replayedToolBytes: Int, requestBytes: Int, declBytes: Int, offered: List[Str],
  underlyingOps: Int, outerCalls: Int, opsByTool: Map[Any], errors: Int, answerText: Str}
## One host reply: its result and the milliseconds it took inside the host.
export type Reply = {result: Any, ms: Float}

type ProcRow = {pid: Int, parent: Int}
type PiPackage = {version: Str}

proc fail(message: Str) -> Error {
  PiError.Failed(message)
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

proc module_repo_root() -> Result[Path, Error] {
  guard let file = module.path() else { return Err(fail("pi_harness.xsh has no module path")) }
  let bench = file.parent()
  let code_mode = bench.parent()
  let tools = code_mode.parent()
  Ok(tools.parent())
}

proc nonce_text() -> Str {
  match random.secure_bytes(3) {
    Ok(data) => data.hex()
    Err(_) => match process.current_pid() {
      Ok(pid) => f"{pid}"
      Err(_) => "0"
    }
  }
}

## The full signal name for a canonical take_signals name such as INT.
export proc full_signal(name: Str) -> Str {
  if name.starts_with("SIG") {
    name
  } else {
    "SIG" + name
  }
}

## The signal name for a signal number, with SIG prefix.
export proc signal_name(number: Int) -> Str {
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

## Installs capture for INT, TERM and HUP, succeeding when capture is already installed.
export proc install_signals() -> Result[Unit, Error] {
  match unix.signal_setup(["INT", "TERM", "HUP"]) {
    Ok(_) => {}
    Err(_) => {
      match unix.take_signals() {
        Ok(_) => {}
        Err(failure) => { return Err(failure) }
      }
    }
  }
  Ok(())
}

## A copy of the harness whose signal cleanup uses label and removes roots instead.
export proc set_signal_cleanup(harness: Harness, label: Str, roots: List[Path]) -> Harness {
  Harness(root: harness.root, runtime: harness.runtime, repo: harness.repo, label: label, signalRoots: roots)
}

## Drains the pending captured signals; an empty list means none arrived.
export proc pending_signals() -> List[Str] {
  match unix.take_signals() {
    Ok(names) => names
    Err(_) => []
  }
}

proc descendants_of(root: Int) -> Result[List[Int], Error] {
  let listed = process.list()?
  var rows: List[ProcRow] = []
  for entry in listed {
    rows = rows.push(ProcRow(pid: entry.pid, parent: entry.parent_pid))
  }
  var found: List[Int] = []
  var frontier: List[Int] = [root]
  while frontier.len() > 0 {
    var next_frontier: List[Int] = []
    for row in rows {
      if (row.parent in frontier) and row.pid != root and !(row.pid in found) {
        found = found.push(row.pid)
        next_frontier = next_frontier.push(row.pid)
      }
    }
    frontier = next_frontier
  }
  Ok(found)
}

proc alive(pid: Int) -> Bool {
  match process.kill(pid, "0") {
    Ok(_) => true
    Err(_) => false
  }
}

## Stops every descendant, removes the scratch roots, writes the optional summary line and stderr notice, then re-raises the signal.
export proc signal_stop(signal: Str, label: Str, roots: List[Path], summary: Str? = null) -> Result[Unit, Error] {
  let root_pid = process.current_pid()?
  let discovered = descendants_of(root_pid)?
  var children: List[Int] = []
  for pid in discovered {
    if alive(pid) {
      children = children.push(pid)
    }
  }
  for pid in children {
    let _ = process.kill(pid, "TERM")
  }
  for _ in range(40) {
    var remaining = false
    for pid in children {
      if alive(pid) {
        remaining = true
      }
    }
    if !remaining {
      break
    }
    let _ = time.sleep(25ms)
  }
  var stubborn: List[Int] = []
  for pid in children {
    if alive(pid) {
      stubborn = stubborn.push(pid)
    }
  }
  for pid in stubborn {
    let _ = process.kill(pid, "KILL")
  }
  for root in roots {
    let _ = root.remove()
  }
  if let text = summary {
    let _ = io.write_stdout(text)
    let _ = io.flush_stdout()
  }
  let killed_note = if stubborn.len() > 0 { f" ({stubborn.len()} killed)" } else { "" }
  let notice = f"{label}: {full_signal(signal)}: stopped {children.len()} child process(es){killed_note} and removed scratch\n"
  let _ = io.write_stderr(notice)
  let _ = io.flush_stderr()
  let _ = io.flush_stdout()
  for name in ["SIGINT", "SIGTERM", "SIGHUP"] {
    let _ = process.set_signal_action(name, "default")
  }
  let _ = process.kill(root_pid, signal)
  exit 128
}

## Acts on a pending signal with the configured label and roots.
export proc check_signals(label: Str, roots: List[Path]) -> Result[Unit, Error] {
  let names = pending_signals()
  if names.len() > 0 {
    signal_stop(names[0], label, roots, null)?
  }
  Ok(())
}

## Why a runtime directory cannot hold Pi sessions, or null when it has the SDK.
export proc runtime_problem(runtime: Path) -> Result[Str?, Error] {
  let absolute = path.absolute(runtime)?
  let index = fp"{absolute}/node_modules/@earendil-works/pi-coding-agent/dist/index.js"
  if index.exists() ?? false {
    return Ok(null)
  }
  Ok("RUNTIME_DIRECTORY " + absolute.display() + " has no Pi SDK")
}

## The runtime package version.
export proc pi_version(runtime: Path) -> Result[Str, Error] {
  let absolute = path.absolute(runtime)?
  let package_path = absolute / "node_modules/@earendil-works/pi-coding-agent/package.json"
  let package = json.decode(package_path.read_text()?)?.require(PiPackage)?
  Ok(package.version)
}

## The Node executable version, as node reports it.
export proc node_version() -> Result[Str, Error] {
  let node = pi_workloads.node_executable()?
  let ran = run.text --timeout=10s $node --version
  Ok(ran.trim())
}

## The host platform and architecture in Node's platform-arch form.
export proc platform_name() -> Result[Str, Error] {
  let info = system.uname()?
  let kernel = info.sysname.lower()
  let arch = match info.machine {
    "arm64" => "arm64"
    "aarch64" => "arm64"
    "x86_64" => "x64"
    "amd64" => "x64"
    else => info.machine
  }
  Ok(kernel + "-" + arch)
}

proc loadavg_values(text: Str) -> List[Float] {
  var values: List[Float] = []
  let cleaned = text.replace("{", with: " ").replace("}", with: " ")
  for token in cleaned.split(" ") {
    let trimmed = token.trim()
    if trimmed != "" {
      match trimmed.parse_float() {
        Ok(value) => { values = values.push(value) }
        Err(_) => {}
      }
      if values.len() == 3 {
        break
      }
    }
  }
  while values.len() < 3 {
    values = values.push(0.0)
  }
  values
}

## Three host load averages, or zeros when the host does not report them.
export proc loadavg() -> Result[List[Float], Error] {
  let info = system.uname()?
  if info.sysname == "Darwin" {
    match try run.capture --text --timeout=5s sysctl -n vm.loadavg {
      Ok(ran) => if ran.status.ok { return Ok(loadavg_values(ran.stdout)) }
      Err(_) => {}
    }
  } else {
    let linux_load = p"/proc/loadavg"
    if linux_load.exists() ?? false {
      match linux_load.read_text() {
        Ok(text) => { return Ok(loadavg_values(text)) }
        Err(_) => {}
      }
    }
  }
  Ok([0.0, 0.0, 0.0])
}

## Writes one JSON value as a flushed line on stdout.
export proc emit_line(value: Any) -> Result[Unit, Error] {
  let text = json.encode(value)? + "\n"
  io.write_stdout(text)?
  io.flush_stdout()?
  Ok(())
}

## Creates a private scratch root for replay trials and, unless told otherwise, configures its signal cleanup.
export proc create_harness(runtime: Path, scratch_base: Path, manage_signals: Bool = true) -> Result[Harness, Error] {
  let missing = runtime_problem(runtime)?
  if missing != null {
    return Err(fail(missing ?? "RUNTIME_DIRECTORY has no Pi SDK"))
  }
  let absolute = path.absolute(runtime)?
  let repo = module_repo_root()?
  scratch_base.mkdir(parents: true)?
  let root = scratch_base / f"pi-bench-{nonce_text()}"
  root.mkdir(parents: true)?
  if manage_signals {
    match install_signals() {
      Ok(_) => {}
      Err(failure) => {
        let _ = root.remove()
        return Err(failure)
      }
    }
  }
  Ok(Harness(root: root, runtime: absolute, repo: repo, label: "pi-bench", signalRoots: [root]))
}

## Removes the harness scratch root.
export proc close_harness(harness: Harness) -> Result[Unit, Error] {
  harness.root.remove()?
  Ok(())
}

proc previous_results(body: Map[Any], last_calls: Int) -> List[Str] {
  if last_calls <= 0 {
    return []
  }
  let messages = as_list(get_any(body, "messages"))
  var tools: List[Str] = []
  for message in messages {
    let entry = as_map(message)
    if text_or(get_any(entry, "role"), "") == "tool" {
      tools = tools.push(message_text(message))
    }
  }
  let start = if tools.len() > last_calls { tools.len() - last_calls } else { 0 }
  tools[start..]
}

## Text of a chat message, joining text parts without a separator.
export proc message_text(message: Any) -> Str {
  let entry = as_map(message)
  let content = get_any(entry, "content")
  if content is Str {
    return text_or(content, "")
  }
  var parts: List[Str] = []
  for part in as_list(content) {
    parts = parts.push(text_or(get_any(as_map(part), "text"), ""))
  }
  parts.join("")
}

## All tool-role messages in a provider request body.
export proc tool_messages(body: Map[Any]) -> List[Any] {
  let messages = as_list(get_any(body, "messages"))
  var found: List[Any] = []
  for message in messages {
    let entry = as_map(message)
    if text_or(get_any(entry, "role"), "") == "tool" {
      found = found.push(message)
    }
  }
  found
}

proc body_bytes(value: Any) -> Int {
  match json.encode(value) {
    Ok(text) => text.byte_len()
    Err(_) => 0
  }
}

proc tool_message_bytes(body: Any) -> Int {
  var total = 0
  if body != null {
    for message in tool_messages(as_map(body)) {
      total += message_text(message).byte_len()
    }
  }
  total
}

## Measures requests, replayed and declaration bytes and offered tool names.
export proc measure_requests(requests: List[Any]) -> Result[Measure, Error] {
  var tool_result_bytes = 0
  var replayed_tool_bytes = 0
  var request_bytes = 0
  for body in requests {
    replayed_tool_bytes += tool_message_bytes(body)
    request_bytes += body_bytes(body)
  }
  if requests.len() > 0 {
    tool_result_bytes = tool_message_bytes(requests[requests.len() - 1])
  }
  var decl_bytes = 0
  var offered: List[Str] = []
  if requests.len() > 0 {
    let first = as_map(requests[0])
    let tools_value = get_any(first, "tools")
    if tools_value != null {
      decl_bytes = body_bytes(tools_value)
    } else {
      let empty: List[Any] = []
      decl_bytes = body_bytes(empty)
    }
    for tool_value in as_list(tools_value) {
      let tool = as_map(tool_value)
      let function_value = get_any(tool, "function")
      var name = text_or(get_any(tool, "name"), "")
      if function_value != null {
        match function_value.require(Map[Any]) {
          Ok(function_map) => { name = text_or(get_any(function_map, "name"), name) }
          Err(_) => {}
        }
      }
      offered = offered.push(name)
    }
    offered = offered |> sort()
  }
  Ok(Measure(requests: requests.len(), toolResultBytes: tool_result_bytes, replayedToolBytes: replayed_tool_bytes,
    requestBytes: request_bytes, declBytes: decl_bytes, offered: offered))
}

## Writes the deterministic fixture tree under dir.
export proc write_snapshot(dir: Path) -> Result[Unit, Error] {
  let files = pi_workloads.snapshot()?
  for {key: name, value: content} in files {
    let target = dir / name
    target.parent().mkdir(parents: true)?
    target.write(content)?
  }
  Ok(())
}

proc read_tree_into(dir: Path, prefix: Str, tree_in: Map[Str]) -> Result[Map[Str], Error] {
  var tree = tree_in
  let entries = fs.children(dir, ordered: true)?
  for entry in entries {
    let name = if prefix == "" { entry.name } else { prefix + "/" + entry.name }
    if entry.kind == "dir" {
      tree = read_tree_into(entry.path, name, tree)?
    } else {
      tree[name] = entry.path.read_text()?
    }
  }
  Ok(tree)
}

## Reads every file under dir into a relative-path to content map.
export proc read_tree(dir: Path, prefix: Str = "") -> Result[Map[Str], Error] {
  let initial: Map[Str] = {}
  read_tree_into(dir, prefix, initial)
}

## Turns host event lines into hook entries.
export proc hook_entries(events: List[Any]) -> List[HookEntry] {
  var hooks: List[HookEntry] = []
  for event_value in events {
    let event = as_map(event_value)
    let kind = text_or(get_any(event, "event"), "")
    if kind == "tool_call" or kind == "tool_result" {
      let name = text_or(get_any(event, "name"), "")
      var parent: Str? = null
      match get_any(event, "parent").require(Str) {
        Ok(value) => { parent = value }
        Err(_) => {}
      }
      if kind == "tool_call" {
        hooks = hooks.push(HookEntry(phase: "call", name: name, parent: parent, isError: null))
      } else {
        var is_error = false
        match get_any(event, "isError").require(Bool) {
          Ok(value) => { is_error = value }
          Err(_) => {}
        }
        hooks = hooks.push(HookEntry(phase: "result", name: name, parent: parent, isError: is_error))
      }
    }
  }
  hooks
}

## Counts underlying tool operations, outer codemode calls and errors from hook events.
export proc count_operations(hooks: List[HookEntry]) -> Result[Operations, Error] {
  var ops: Map[Any] = {}
  var outer = 0
  var errors = 0
  for hook in hooks {
    if hook.phase == "result" and hook.isError == true {
      errors += 1
    }
    if hook.phase != "call" {
      continue
    }
    if hook.name == "codemode" {
      outer += 1
    } else {
      let previous = match get_any(ops, hook.name).require(Int) {
        Ok(number) => number
        Err(_) => 0
      }
      ops[hook.name] = previous + 1
    }
  }
  var total = 0
  for {key: name, value: count} in ops {
    match count.require(Int) {
      Ok(number) => { total += number }
      Err(_) => {}
    }
  }
  Ok(Operations(ops: ops, outer: outer, errors: errors, total: total))
}

proc message_events(events: List[Any]) -> List[Any] {
  var messages: List[Any] = []
  for event_value in events {
    let event = as_map(event_value)
    if text_or(get_any(event, "event"), "") == "message" {
      let message = get_any(event, "message")
      if message != null {
        messages = messages.push(message)
      }
    }
  }
  messages
}

## Text of the last assistant message, joining its text parts with newlines.
export proc final_text(messages: List[Any]) -> Str {
  var found: Any = null
  for message in messages {
    let entry = as_map(message)
    if text_or(get_any(entry, "role"), "") == "assistant" {
      found = message
    }
  }
  if found == null {
    return ""
  }
  let entry = as_map(found)
  let content = get_any(entry, "content")
  if content is Str {
    return text_or(content, "")
  }
  var parts: List[Str] = []
  for part in as_list(content) {
    let part_map = as_map(part)
    if text_or(get_any(part_map, "type"), "") == "text" {
      parts = parts.push(text_or(get_any(part_map, "text"), ""))
    }
  }
  parts.join("\n")
}

## Byte length of all tool-result text in a session's messages.
export proc tool_result_bytes(messages: List[Any]) -> Int {
  var total = 0
  for message in messages {
    let entry = as_map(message)
    let role = text_or(get_any(entry, "role"), "")
    if role == "toolResult" or role == "tool" {
      total += message_text(message).byte_len()
    }
  }
  total
}

## Sends one host request and waits for the reply with the same id.
export proc rpc(host: sdk_host.Host, id: Int, op: Str, fields: Map[Any], seconds: Int = 120) -> Result[Reply, Error] {
  sdk_host.send(host, id, op, fields)?
  let expiry = time.monotonic()? + seconds * 1000000000
  while time.monotonic()? < expiry {
    for line in sdk_host.arrived(host)? {
      let entry = as_map(line)
      if "event" in entry {
        continue
      }
      match get_any(entry, "id").require(Int) {
        Ok(reply_id) => {
          if reply_id == id {
            let error_value = get_any(entry, "error")
            match error_value.require(Str) {
              Ok(message) => { return Err(fail(message)) }
              Err(_) => {}
            }
            return Ok(Reply(result: get_any(entry, "result"), ms: number_float(get_any(entry, "ms"))))
          }
        }
        Err(_) => {}
      }
    }
    let _ = time.sleep(2ms)?
  }
  Err(fail(f"the Pi SDK host did not answer {op} within {seconds} s"))
}

proc tools_for(arm: Str) -> List[Str] {
  if arm == "conventional" {
    pi_workloads.DIRECT_TOOLS
  } else {
    pi_workloads.DIRECT_TOOLS + ["codemode"]
  }
}

proc settings_for(arm: Str) -> Map[Any] {
  var settings: Map[Any] = {}
  var retry_settings: Map[Any] = {}
  retry_settings["enabled"] = false
  var compaction: Map[Any] = {}
  compaction["enabled"] = false
  settings["retry"] = retry_settings
  settings["compaction"] = compaction
  if arm != "conventional" {
    var codemode: Map[Any] = {}
    codemode["mode"] = if arm == "only" { "only" } else { "on" }
    settings["codemode"] = codemode
  }
  settings
}

proc builtins_for(arm: Str) -> List[Str] {
  if arm == "conventional" {
    []
  } else {
    ["codemode"]
  }
}

## Runs one replay trial: one host, open, scripted prompt, close, tree read and oracle evaluation.
export proc run_trial(harness: Harness, workload: pi_workloads.Workload, arm: Str, mutant: pi_workloads.Mutant? = null) -> Result[Trial, Error] {
  let dir = harness.root / f"trial-{nonce_text()}"
  let cwd = dir / "workspace"
  let agent_dir = dir / "agent"
  cwd.mkdir(parents: true)?
  agent_dir.mkdir(parents: true)?
  var host_option: sdk_host.Host? = null
  var cleaned = false
  defer {
    if !cleaned {
      if let running = host_option {
        let _ = sdk_host.stop(running)
      }
      let _ = dir.remove()
    }
  }
  write_snapshot(cwd)?
  var overlay: Map[Str] = {}
  overlay["HOME"] = harness.root.display()
  overlay["XDG_CONFIG_HOME"] = f"{harness.root}/config"
  overlay["XDG_DATA_HOME"] = f"{harness.root}/data"
  overlay["XDG_STATE_HOME"] = f"{harness.root}/state"
  overlay["PI_CODING_AGENT_DIR"] = agent_dir.display()
  overlay["PI_OFFLINE"] = "1"
  overlay["PI_SKIP_VERSION_CHECK"] = "1"
  let host = sdk_host.start(harness.repo, harness.runtime, dir, overlay)?
  host_option = host
  let models_text = sdk_host.models_json(host, "fixture", ["fixture-model"])?
  (agent_dir / "models.json").write(models_text)?

  var problems: List[Str] = []
  var setup_ms = 0.0
  var wall_ms = 0.0
  var requests: List[Any] = []
  var events: List[Any] = []
  var provider_errors: List[Str] = []
  var memory: Map[Any] = {}
  var step_index = 0
  var last_calls = 0
  var opened_ok = false

  var open_fields: Map[Any] = {}
  open_fields["cwd"] = cwd.display()
  open_fields["agentDir"] = agent_dir.display()
  open_fields["selected"] = ["fixture", "fixture-model"]
  open_fields["tools"] = tools_for(arm)
  open_fields["builtin"] = builtins_for(arm)
  open_fields["settings"] = settings_for(arm)
  let empty_block: List[Any] = []
  open_fields["block"] = empty_block
  match rpc(host, 1, "open", open_fields) {
    Ok(opened) => {
      setup_ms = opened.ms
      opened_ok = true
    }
    Err(failure) => { problems = problems.push("session: " + failure.message) }
  }

  if opened_ok {
    var prompt_fields: Map[Any] = {}
    prompt_fields["text"] = workload.prompt
    match sdk_host.send(host, 1, "prompt", prompt_fields) {
      Ok(_) => {
        var prompt_done = false
        let expiry = time.monotonic()? + 300 * 1000000000
        while !prompt_done {
          check_signals(harness.label, harness.signalRoots)?
          if time.monotonic()? >= expiry {
            problems = problems.push("session: the prompt did not finish within 300 s")
            break
          }
          if let request = sdk_host.asked(host)? {
            let body = request.body
            requests = requests.push(body)
            let previous = previous_results(as_map(body), last_calls)
            let length = pi_workloads.plan_length(workload.id, arm, mutant)?
            if step_index >= length {
              provider_errors = provider_errors.push("provider fixture received an unplanned request")
              sdk_host.refuse(request)?
            } else {
              let at = step_index
              step_index += 1
              match pi_workloads.next_step(workload.id, arm, at, previous, memory, mutant) {
                Ok(next) => {
                  memory = next.memory
                  guard let step = next.step else {
                    provider_errors = provider_errors.push("provider fixture received an unplanned request")
                    sdk_host.refuse(request)?
                    continue
                  }
                  last_calls = step.calls.len()
                  var sdk_calls: List[sdk_host.Call] = []
                  for call in step.calls {
                    sdk_calls = sdk_calls.push(sdk_host.Call(name: call.name, args: call.args))
                  }
                  let sdk_step = sdk_host.Step(calls: sdk_calls, text: step.text ?? "")
                  sdk_host.answer(request, sdk_step, requests.len())?
                }
                Err(failure) => {
                  provider_errors = provider_errors.push(failure.message)
                  sdk_host.refuse(request)?
                }
              }
            }
          }
          for line in sdk_host.arrived(host)? {
            let entry = as_map(line)
            if "event" in entry {
              events = events.push(entry)
            } else {
              match get_any(entry, "id").require(Int) {
                Ok(reply_id) => {
                  if reply_id == 1 {
                    prompt_done = true
                    match get_any(entry, "error").require(Str) {
                      Ok(message) => { problems = problems.push("session: " + message) }
                      Err(_) => {}
                    }
                    wall_ms = number_float(get_any(entry, "ms"))
                  }
                }
                Err(_) => {}
              }
            }
          }
        }
      }
      Err(failure) => { problems = problems.push("session: " + failure.message) }
    }
    match sdk_host.ask(host, "close") {
      Ok(_) => {}
      Err(failure) => { problems = problems.push("session: " + failure.message) }
    }
  }

  let stopped = sdk_host.stop(host)
  host_option = null
  match stopped {
    Ok(_) => {}
    Err(failure) => { problems = problems.push("session: " + failure.message) }
  }
  let tree = read_tree(cwd)?
  dir.remove()?
  cleaned = true

  if step_index < pi_workloads.plan_length(workload.id, arm, mutant)? {
    problems = problems.push("provider: the agent did not consume every planned response")
  }
  for message in provider_errors {
    problems = problems.push("provider: " + message)
  }
  let hooks = hook_entries(events)
  let operations = count_operations(hooks)?
  let messages = message_events(events)
  let answer_text = final_text(messages)
  let measure = measure_requests(requests)?
  let observed = pi_workloads.Observed(tree: tree, answerText: answer_text, ops: operations.ops, errors: operations.errors)
  var reasons = problems
  for reason in pi_workloads.evaluate(workload, observed)? {
    reasons = reasons.push(reason)
  }
  Ok(Trial(workload: workload.id, arm: arm, valid: reasons.len() == 0, reasons: reasons, wallMs: wall_ms, setupMs: setup_ms,
    requests: measure.requests, toolResultBytes: measure.toolResultBytes, replayedToolBytes: measure.replayedToolBytes,
    requestBytes: measure.requestBytes, declBytes: measure.declBytes, offered: measure.offered,
    underlyingOps: operations.total, outerCalls: operations.outer, opsByTool: operations.ops, errors: operations.errors,
    answerText: answer_text))
}
