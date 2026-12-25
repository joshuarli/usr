##! Gated live benchmark runner over sdk_host: refusals, credential copies, scrubbed tool environment, session cap, per-session JSON lines, oracle checks and a summary also written on a signal.

use pi_harness
use pi_stats
use pi_workloads
use sdk_host

error LiveError = Failed(message: Str)

## Parsed benchmark options used by live refusal and execution.
export type LiveOptions = {runtime: Path, model: Str?, maxSessions: Str?, agentDir: Str?, arms: Str?, thinking: Str?,
  sessionTimeoutMs: Str?, authorization: Str?, envAllow: Str?, reps: Int, only: List[Str]?}
## Token and cost totals for one live session.
export type Usage = {input: Int, output: Int, cacheRead: Int, cacheWrite: Int, totalTokens: Int, cost: Any}
## One live session's outcome record.
export type SessionRecord = {workload: Str, arm: Str, rep: Int, pass: Bool, reasons: List[Str], error: Str?, providerError: Str?,
  timedOut: Bool, fatal: Bool, toolTrace: List[Any]?, requests: Int, tokens: Usage, toolResultBytes: Int,
  underlyingOps: Int, outerCalls: Int, elapsedMs: Float?}
## A live session's completion or interruption by a signal.
export type SessionOutcome = {kind: Str, signal: Str?, record: SessionRecord?}
type IndexedSession = {index: Int, record: SessionRecord}
type LiveItem = {rep: Int, workload: pi_workloads.Workload, arm: Str}

const REQUIRED_REPS = 5
const KEEP_ENV = ["PATH", "LANG", "LC_ALL", "TZ", "TMPDIR", "TERM", "SHELL", "PI_OFFLINE"]
const NAME_PATTERN = rx"^[A-Za-z_][A-Za-z0-9_]*$"
const MODEL_PATTERN = rx"^[^/ \t\r\n]+/[^ \t\r\n]+$"
const POSITIVE_PATTERN = rx"^[1-9][0-9]*$"

proc fail(message: Str) -> Error {
  LiveError.Failed(message)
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

proc node_number(value: Float) -> Any {
  pi_workloads.number_any(value)
}

proc module_repo_root() -> Result[Path, Error] {
  guard let file = module.path() else { return Err(fail("pi_live.xsh has no module path")) }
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

proc positive(text: Str?) -> Bool {
  if text == null {
    return false
  }
  POSITIVE_PATTERN.matches(text ?? "")
}

proc arms_list(options: LiveOptions) -> List[Str] {
  if options.arms == null {
    pi_workloads.ARMS
  } else {
    (options.arms ?? "").split(",")
  }
}

## Why --live must refuse, or null when its gates are met.
export proc refusal(options: LiveOptions) -> Result[Str?, Error] {
  let model_text = options.model ?? ""
  if model_text == "" {
    return Ok("--model is required and has no default")
  }
  if !MODEL_PATTERN.matches(model_text) {
    return Ok("--model must be PROVIDER/MODEL")
  }
  if !positive(options.maxSessions) {
    return Ok("--max-sessions must be a positive integer; 0 or absent refuses")
  }
  if options.sessionTimeoutMs != null and !positive(options.sessionTimeoutMs) {
    return Ok("--session-timeout-ms must be a positive integer")
  }
  let arms = arms_list(options)
  var unknown: List[Str] = []
  for arm in arms {
    if !(arm in pi_workloads.ARMS) {
      unknown = unknown.push(arm)
    }
  }
  if unknown.len() > 0 {
    return Ok("unknown arm " + unknown.join(","))
  }
  var distinct: List[Str] = []
  for arm in arms {
    if !(arm in distinct) {
      distinct = distinct.push(arm)
    }
  }
  if distinct.len() != arms.len() {
    return Ok("--arms lists an arm twice")
  }
  if let allow = options.envAllow {
    for name in allow.split(",") {
      if !NAME_PATTERN.matches(name) {
        return Ok("--env-allow must list environment variable names")
      }
    }
  }
  if options.reps < 1 or arms.len() == 0 or options.reps % arms.len() != 0 {
    return Ok("--reps must be a positive multiple of the arm count " + f"{arms.len()}")
  }
  let source_option: Str? = if options.agentDir != null { options.agentDir } else { env.get("PI_CODING_AGENT_DIR") ?? null }
  let source_text = source_option ?? ""
  if source_text == "" {
    return Ok("--agent-dir (or PI_CODING_AGENT_DIR) must name a directory holding auth.json")
  }
  let absolute = path.absolute(Path(source_text))?
  if !((absolute / "auth.json").exists() ?? false) {
    return Ok("--agent-dir (or PI_CODING_AGENT_DIR) must name a directory holding auth.json")
  }
  let missing = pi_harness.runtime_problem(options.runtime)?
  if missing != null {
    return Ok(missing)
  }
  Ok(null)
}

## Resolves a command-valued API key from auth.json for provider, returning null when the entry is not a command key.
export proc command_api_key(auth_path: Path, provider: Str) -> Result[Str?, Error] {
  let auth = as_map(json.decode(auth_path.read_text()?)?)
  let entry_value = get_any(auth, provider)
  if entry_value == null {
    return Ok(null)
  }
  let entry = match entry_value.require(Map[Any]) {
    Ok(value) => value
    Err(_) => { return Ok(null) }
  }
  if text_or(get_any(entry, "type"), "") != "api_key" {
    return Ok(null)
  }
  let key_value = get_any(entry, "key")
  let key = match key_value.require(Str) {
    Ok(value) => value
    Err(_) => { return Ok(null) }
  }
  if !key.starts_with("!") {
    return Ok(null)
  }
  var extra: Map[Str] = {}
  if "env" in entry {
    match get_any(entry, "env").require(Map[Any]) {
      Ok(extra_value) => {
        for {key: name_value, value: env_value} in extra_value {
          let name = text_or(name_value, "")
          match env_value.require(Str) {
            Ok(text) => { extra[name] = text }
            Err(_) => { return Err(fail("the API key entry for provider " + provider + " has an env that is not an object of strings")) }
          }
        }
      }
      Err(_) => { return Err(fail("the API key entry for provider " + provider + " has an env that is not an object of strings")) }
    }
  }
  let script = "exec </dev/null\n" + key[1..]
  let captured = env (extra) {
    try run.capture --text --timeout=30s /bin/sh -c $script
  }?
  match captured {
    Ok(ran) => {
      if !ran.status.ok {
        if ran.status.exited() {
          return Err(fail("the API key command for provider " + provider + " failed with exit " + f"{ran.status.exit_code()?}"))
        }
        let code = if ran.status.signaled() { pi_harness.full_signal(pi_harness.signal_name(ran.status.signal_number()?)) } else { "error" }
        return Err(fail("the API key command for provider " + provider + " failed (" + code + ")"))
      }
      let result = ran.stdout.trim()
      if result == "" {
        return Err(fail("the API key command for provider " + provider + " printed nothing"))
      }
      Ok(result)
    }
    Err(failure) => { Err(fail("the API key command for provider " + provider + " failed: " + failure.message)) }
  }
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
  retry_settings["enabled"] = true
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

proc kept_names(options: LiveOptions) -> List[Str] {
  var names = KEEP_ENV
  if let allow = options.envAllow {
    for name in allow.split(",") {
      if !(name in names) {
        names = names.push(name)
      }
    }
  }
  names
}

proc clean_environment(options: LiveOptions, root: Path) -> Result[Map[Str], Error] {
  var environment: Map[Str] = {}
  for name in kept_names(options) {
    match env.get(name) {
      Ok(value) => { environment[name] = value }
      Err(_) => {}
    }
  }
  environment["HOME"] = f"{root}/home"
  environment["XDG_CONFIG_HOME"] = f"{root}/home/config"
  environment["XDG_DATA_HOME"] = f"{root}/home/data"
  environment["XDG_STATE_HOME"] = f"{root}/home/state"
  environment["PI_SKIP_VERSION_CHECK"] = "1"
  Ok(environment)
}

proc messages_from(events: List[Any]) -> List[Any] {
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

proc live_session(repo: Path, runtime: Path, root: Path, source: Path, runtime_key: Str?, workload: pi_workloads.Workload, arm: Str,
  rep: Int, options: LiveOptions, index: Int, clean_env: Map[Str]) -> Result[SessionOutcome, Error] {
  let dir = root / f"session-{nonce_text()}"
  let cwd = dir / "workspace"
  let agent_dir = dir / "agent"
  let credentials = root / f"credentials-{index}"
  cwd.mkdir(parents: true)?
  agent_dir.mkdir(parents: true)?
  credentials.mkdir(parents: true)?
  credentials.chmod(0o700)?
  for name in ["auth.json", "models.json"] {
    let candidate = source / name
    if candidate.exists() ?? false {
      let destination = credentials / name
      candidate.copy(to: destination)?
      destination.chmod(0o600)?
    }
  }
  pi_harness.write_snapshot(cwd)?
  var host_option: sdk_host.Host? = null
  var interrupted = false
  var cleaned = false
  defer {
    if !interrupted and !cleaned {
      if let running = host_option {
        let _ = sdk_host.stop(running)
      }
      let _ = dir.remove()
      let _ = credentials.remove()
    }
  }
  let host = sdk_host.start(repo, runtime, dir, clean_env, offline: false, clean: true)?
  host_option = host

  let model_text = options.model ?? ""
  let parts = model_text.split("/")
  let provider = parts[0]
  var model_id_parts: List[Str] = []
  for position in range(1, parts.len()) {
    model_id_parts = model_id_parts.push(parts[position])
  }
  let model_id = model_id_parts.join("/")

  var open_fields: Map[Any] = {}
  open_fields["cwd"] = cwd.display()
  open_fields["agentDir"] = agent_dir.display()
  open_fields["credentialDir"] = credentials.display()
  open_fields["selected"] = [provider, model_id]
  open_fields["tools"] = tools_for(arm)
  open_fields["builtin"] = builtins_for(arm)
  open_fields["settings"] = settings_for(arm)
  if runtime_key != null {
    open_fields["runtimeKey"] = runtime_key
  }
  if let level = options.thinking {
    if level != "" {
      open_fields["thinkingLevel"] = level
    }
  }
  var block_rules: List[Any] = []
  for needle in [credentials.display(), "auth.json", "models.json"] {
    var rule: Map[Any] = {}
    rule["contains"] = needle
    rule["reason"] = "that path is not available to a benchmark session"
    block_rules = block_rules.push(rule)
  }
  open_fields["block"] = block_rules

  var error_message: Str? = null
  var provider_error: Str? = null
  var timed_out = false
  var elapsed_ms: Float? = null
  var events: List[Any] = []
  var requests_count = 0
  var usage_input = 0
  var usage_output = 0
  var usage_cache_read = 0
  var usage_cache_write = 0
  var usage_total = 0
  var usage_cost = 0.0
  var answer_text = ""
  var tool_bytes = 0
  var opened_ok = false

  match pi_harness.rpc(host, 1, "open", open_fields) {
    Ok(_) => { opened_ok = true }
    Err(failure) => { error_message = failure.message }
  }

  if opened_ok {
    let timeout_ms = match (options.sessionTimeoutMs ?? "300000").parse_int() {
      Ok(value) => value
      Err(_) => 300000
    }
    var prompt_fields: Map[Any] = {}
    prompt_fields["text"] = workload.prompt
    match sdk_host.send(host, 1, "prompt", prompt_fields) {
      Ok(_) => {
        let prompt_start = time.monotonic()?
        var prompt_done = false
        var aborted = false
        while !prompt_done {
          let pending = pi_harness.pending_signals()
          if pending.len() > 0 {
            interrupted = true
            return Ok(SessionOutcome(kind: "interrupted", signal: pending[0], record: null))
          }
          let now = time.monotonic()?
          if !timed_out and now - prompt_start >= timeout_ms * 1000000 {
            timed_out = true
            var abort_fields: Map[Any] = {}
            let _ = sdk_host.send(host, 2, "abort", abort_fields)
            aborted = true
          }
          match sdk_host.arrived(host) {
            Ok(lines) => {
              for line in lines {
                let entry = as_map(line)
                if "event" in entry {
                  events = events.push(entry)
                } else {
                  match get_any(entry, "id").require(Int) {
                    Ok(reply_id) => {
                      if reply_id == 1 {
                        prompt_done = true
                        match get_any(entry, "error").require(Str) {
                          Ok(message) => { error_message = message }
                          Err(_) => {}
                        }
                        elapsed_ms = number_float(get_any(entry, "ms"))
                      }
                    }
                    Err(_) => {}
                  }
                }
              }
            }
            Err(failure) => {
              error_message = failure.message
              prompt_done = true
            }
          }
          if !prompt_done {
            let _ = time.sleep(2ms)
          }
        }
      }
      Err(failure) => { error_message = failure.message }
    }
    if opened_ok {
      match pi_harness.rpc(host, 3, "close", {}) {
        Ok(_) => {}
        Err(failure) => {
          if error_message == null {
            error_message = failure.message
          }
        }
      }
    }
  }

  match sdk_host.stop(host) {
    Ok(_) => {}
    Err(failure) => {
      host_option = null
      let _ = dir.remove()
      let _ = credentials.remove()
      cleaned = true
      return Err(failure)
    }
  }
  host_option = null
  let tree = pi_harness.read_tree(cwd)?
  dir.remove()?
  credentials.remove()?
  cleaned = true

  let messages = messages_from(events)
  for message_value in messages {
    let message = as_map(message_value)
    let role = text_or(get_any(message, "role"), "")
    if role == "assistant" {
      requests_count += 1
      if text_or(get_any(message, "stopReason"), "") == "error" {
        provider_error = text_or(get_any(message, "errorMessage"), "the provider returned an error")
      }
      let usage = as_map(get_any(message, "usage"))
      usage_input += int_value(get_any(usage, "input"), 0)
      usage_output += int_value(get_any(usage, "output"), 0)
      usage_cache_read += int_value(get_any(usage, "cacheRead"), 0)
      usage_cache_write += int_value(get_any(usage, "cacheWrite"), 0)
      usage_total += int_value(get_any(usage, "totalTokens"), 0)
      let cost = as_map(get_any(usage, "cost"))
      usage_cost += number_float(get_any(cost, "total"))
    }
  }
  answer_text = pi_harness.final_text(messages)
  tool_bytes = pi_harness.tool_result_bytes(messages)
  let hooks = pi_harness.hook_entries(events)
  let operations = pi_harness.count_operations(hooks)?
  let observed = pi_workloads.Observed(tree: tree, answerText: answer_text, ops: operations.ops, errors: operations.errors)
  let reasons = pi_workloads.evaluate(workload, observed, live: true)?
  let fatal = if timed_out { false } else { error_message != null or provider_error != null }
  let pass = !fatal and !timed_out and reasons.len() == 0
  var tool_trace: List[Any]? = null
  if !pass {
    var trace: List[Any] = []
    for hook in hooks {
      var entry: Map[Any] = {}
      entry["phase"] = hook.phase
      entry["name"] = hook.name
      entry["nested"] = hook.parent != null
      if let is_error = hook.isError {
        entry["isError"] = is_error
      }
      trace = trace.push(entry)
    }
    tool_trace = trace
  }
  let tokens = Usage(input: usage_input, output: usage_output, cacheRead: usage_cache_read, cacheWrite: usage_cache_write,
    totalTokens: usage_total, cost: node_number(usage_cost))
  let record = SessionRecord(workload: workload.id, arm: arm, rep: rep, pass: pass, reasons: reasons, error: error_message,
    providerError: provider_error, timedOut: timed_out, fatal: fatal, toolTrace: tool_trace, requests: requests_count, tokens: tokens,
    toolResultBytes: tool_bytes, underlyingOps: operations.total, outerCalls: operations.outer, elapsedMs: elapsed_ms)
  Ok(SessionOutcome(kind: "done", signal: null, record: record))
}

proc record_map(record: SessionRecord) -> Map[Any] {
  var entry: Map[Any] = {}
  entry["workload"] = record.workload
  entry["arm"] = record.arm
  entry["rep"] = record.rep
  entry["pass"] = record.pass
  entry["reasons"] = record.reasons
  entry["timedOut"] = record.timedOut
  entry["fatal"] = record.fatal
  entry["requests"] = record.requests
  var tokens: Map[Any] = {}
  tokens["input"] = record.tokens.input
  tokens["output"] = record.tokens.output
  tokens["cacheRead"] = record.tokens.cacheRead
  tokens["cacheWrite"] = record.tokens.cacheWrite
  tokens["totalTokens"] = record.tokens.totalTokens
  tokens["cost"] = record.tokens.cost
  entry["tokens"] = tokens
  entry["toolResultBytes"] = record.toolResultBytes
  entry["underlyingOps"] = record.underlyingOps
  entry["outerCalls"] = record.outerCalls
  if let value = record.error {
    entry["error"] = value
  }
  if let value = record.providerError {
    entry["providerError"] = value
  }
  if let value = record.toolTrace {
    entry["toolTrace"] = value
  }
  if let value = record.elapsedMs {
    entry["elapsedMs"] = node_number(value)
  }
  entry
}

proc spread_or_null(values: List[Float]) -> Any {
  if values.len() == 0 {
    return null
  }
  var spread: Map[Any] = {}
  spread["median"] = node_number(pi_stats.median_value(values))
  spread["min"] = node_number(pi_stats.minimum(values))
  spread["max"] = node_number(pi_stats.maximum(values))
  spread
}

proc summarize(sessions: List[SessionRecord], workloads: List[pi_workloads.Workload], arms: List[Str], base: Map[Any],
  interrupted: Str?, stopped_early: Map[Any]?) -> Result[Map[Any], Error] {
  var cells: Map[Any] = {}
  for workload in workloads {
    var arm_cells: Map[Any] = {}
    for arm in arms {
      var own: List[SessionRecord] = []
      var passing: List[SessionRecord] = []
      for session in sessions {
        if session.workload == workload.id and session.arm == arm {
          own = own.push(session)
          if session.pass {
            passing = passing.push(session)
          }
        }
      }
      var requests_values: List[Float] = []
      var token_values: List[Float] = []
      var byte_values: List[Float] = []
      var elapsed_values: List[Float] = []
      var cost_values: List[Float] = []
      for session in passing {
        requests_values = requests_values.push(session.requests.float())
        token_values = token_values.push(session.tokens.totalTokens.float())
        byte_values = byte_values.push(session.toolResultBytes.float())
        elapsed_values = elapsed_values.push(session.elapsedMs ?? 0.0)
        cost_values = cost_values.push(number_float(session.tokens.cost))
      }
      var failed_oracle = 0
      var timed_out = 0
      var errored = 0
      for session in own {
        if !session.pass and !session.timedOut and !session.fatal {
          failed_oracle += 1
        }
        if session.timedOut {
          timed_out += 1
        }
        if session.fatal {
          errored += 1
        }
      }
      var cost_per_success: Any = null
      if passing.len() > 0 {
        var cost_sum = 0.0
        for session in own {
          cost_sum += number_float(session.tokens.cost)
        }
        cost_per_success = node_number(cost_sum / passing.len().float())
      }
      var cell: Map[Any] = {}
      cell["sessions"] = own.len()
      cell["passed"] = passing.len()
      cell["failedOracle"] = failed_oracle
      cell["timedOut"] = timed_out
      cell["errored"] = errored
      cell["requests"] = spread_or_null(requests_values)
      cell["totalTokens"] = spread_or_null(token_values)
      cell["toolResultBytes"] = spread_or_null(byte_values)
      cell["elapsedMs"] = spread_or_null(elapsed_values)
      cell["cost"] = spread_or_null(cost_values)
      cell["costPerSuccess"] = cost_per_success
      arm_cells[arm] = cell
    }
    cells[workload.id] = arm_cells
  }
  var failed = 0
  for session in sessions {
    if !session.pass {
      failed += 1
    }
  }
  let sessions_planned = int_value(get_any(base, "sessionsPlanned"), 0)
  let reps = int_value(get_any(base, "reps"), 0)
  let complete = sessions.len() == sessions_planned and reps >= REQUIRED_REPS
  let verdict = if interrupted != null {
    "interrupted by " + (interrupted ?? "") + " after " + f"{sessions.len()}" + " sessions"
  } else if stopped_early != null {
    "stopped: " + text_or(get_any(stopped_early ?? {}, "reason"), "")
  } else if failed > 0 {
    "failed: " + f"{failed}" + " of " + f"{sessions.len()}" + " sessions failed the oracle, timed out or errored; metrics cover passing sessions only"
  } else if complete {
    "complete"
  } else {
    "partial, inconclusive: fewer than " + f"{REQUIRED_REPS}" + " paired repetitions of every cell ran, so no arm may be called faster or better"
  }
  var summary: Map[Any] = {}
  summary["event"] = "summary"
  summary["ok"] = interrupted == null and stopped_early == null and failed == 0
  summary["benchmark"] = "pi-code-mode-live"
  for {key: name, value: value} in base {
    summary[name] = value
  }
  if interrupted != null {
    summary["interrupted"] = interrupted ?? ""
  }
  if stopped_early != null {
    summary["stoppedEarly"] = stopped_early ?? {}
  }
  summary["sessionsRun"] = sessions.len()
  summary["sessionsFailed"] = failed
  summary["verdict"] = verdict
  summary["cells"] = cells
  Ok(summary)
}

proc schedule_items(reps: Int, workloads: List[pi_workloads.Workload], arms: List[Str]) -> Result[List[LiveItem], Error] {
  var items: List[LiveItem] = []
  for entry in pi_stats.schedule_for(reps, workloads, arms)? {
    for arm in entry.arms {
      items = items.push(LiveItem(rep: entry.rep, workload: entry.workload, arm: arm))
    }
  }
  Ok(items)
}

## Runs one gated live benchmark, emitting one JSON line per session and a final summary line, also on a signal.
export proc run_live(options: LiveOptions) -> Result[Map[Any], Error] {
  pi_harness.install_signals()?
  let repo = module_repo_root()?
  let cap = match (options.maxSessions ?? "0").parse_int() {
    Ok(value) => value
    Err(_) => 0
  }
  let reps = options.reps
  var workloads: List[pi_workloads.Workload] = []
  for item in pi_workloads.workloads() {
    if options.only == null or item.id in (options.only ?? []) {
      workloads = workloads.push(item)
    }
  }
  let arms = arms_list(options)
  let full = schedule_items(reps, workloads, arms)?
  let chosen = if cap < full.len() { full[..cap] } else { full }
  var base: Map[Any] = {}
  base["model"] = options.model ?? ""
  base["thinking"] = options.thinking
  base["authorization"] = options.authorization
  base["maxSessions"] = cap
  base["sessionsPlanned"] = full.len()
  base["reps"] = reps
  let temp_text = env.get("TMPDIR") ?? "/tmp"
  let temp_base = if temp_text == "" { p"/tmp" } else { path.absolute(Path(temp_text))? }
  temp_base.mkdir(parents: true)?
  let root = temp_base / f"pi-live-{nonce_text()}"
  root.mkdir(parents: true)?
  defer { let _ = root.remove() }
  (root / "home").mkdir(parents: true)?
  let clean_env = clean_environment(options, root)?
  let source_option: Str? = if options.agentDir != null { options.agentDir } else { env.get("PI_CODING_AGENT_DIR") ?? null }
  let source = path.absolute(Path(source_option ?? ""))?
  let provider = (options.model ?? "").split("/")[0]
  var sessions: List[SessionRecord] = []
  var stopped_early: Map[Any]? = null

  var index = 0
  while index < chosen.len() {
    let item = chosen[index]
    let pending = pi_harness.pending_signals()
    if pending.len() > 0 {
      let raw = pending[0]
      let shown = pi_harness.full_signal(raw)
      let summary = summarize(sessions, workloads, arms, base, shown, null)?
      let text = json.encode(summary)? + "\n"
      pi_harness.signal_stop(raw, "pi-live", [root], text)?
    }
    var runtime_key: Str? = null
    let key_result = command_api_key(source / "auth.json", provider)
    match key_result {
      Ok(value) => { runtime_key = value }
      Err(failure) => {
        var stopped: Map[Any] = {}
        stopped["reason"] = failure.message
        stopped["sessionIndex"] = index
        stopped_early = stopped
        break
      }
    }
    match live_session(repo, options.runtime, root, source, runtime_key, item.workload, item.arm, item.rep, options, index, clean_env) {
      Ok(outcome) => {
        if outcome.kind == "interrupted" {
          let raw = outcome.signal ?? "INT"
          let shown = pi_harness.full_signal(raw)
          let summary = summarize(sessions, workloads, arms, base, shown, null)?
          let text = json.encode(summary)? + "\n"
          pi_harness.signal_stop(raw, "pi-live", [root], text)?
        }
        guard let record = outcome.record else {
          return Err(fail("a live session produced no record"))
        }
        sessions = sessions.push(record)
        var line: Map[Any] = {}
        line["event"] = "session"
        line["index"] = index
        for {key: name, value: value} in record_map(record) {
          line[name] = value
        }
        pi_harness.emit_line(line)?
        if record.fatal {
          var stopped: Map[Any] = {}
          let detail = record.error ?? record.providerError ?? ""
          stopped["reason"] = "session " + f"{index}" + " failed with an authentication, model or provider error: " + detail
          stopped["sessionIndex"] = index
          stopped_early = stopped
          break
        }
      }
      Err(failure) => {
        var stopped: Map[Any] = {}
        stopped["reason"] = failure.message
        stopped["sessionIndex"] = index
        stopped_early = stopped
        break
      }
    }
    index += 1
  }
  root.remove()?
  let summary = summarize(sessions, workloads, arms, base, null, stopped_early)?
  pi_harness.emit_line(summary)?
  Ok(summary)
}
