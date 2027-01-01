##! Drives one FX ACP worker over newline JSON-RPC, accounting usage and verifying its termination.

use fx_supervision as fx
use exhaustion
use host_admission as admission
use json_record as records
use process_table
use process_tree
use shell_guard

const MAX_LINE = 8388608
const MAX_FINAL = 1048576
const MAX_EVENTS = 16777216
const MAX_STDERR = 65536
const MAX_SESSION_LOG_BYTES = 33554432
const CANCEL_WAIT_MS = 5000
const EXIT_WAIT_MS = 2000
const EXHAUSTION_INTERVAL_MS = 2000
const POLL_MS = 20
const WOULD_BLOCK = [11, 35]
const PROVIDER_STREAM_ERROR = "ConflictingIdentity"
const ENDED_ITSELF = ["end_turn", "refused", "stream_error", "protocol", "crash"]
const SESSION_ID = rx"^[a-zA-Z0-9_-]{1,128}$"

type Selection = {provider: Str, model: Str, effort: Str, runtime_version: Str}
type Job = {
  nonce: Str, executable: Str, args: List[Str], cwd: Str, env_base: Any, env_files: Any,
  wall_ms: Int, output: Str, errors: Str, prompt: Str, resume: Str?, acp_log: Str, events: Str,
  fx_home: Str?, selection: Selection, exhaustion: fx.ExhaustionWatch?, ungated_tools: List[Str],
  approve_shell: Bool, raw: Map[Any], raw_text: Str, executor: Str, proxy_pid: Int?, proxy_start: Str?, proxy_leaf: Str?,
  parent_pid_file: Str?, cleanup_files: List[Str],
}
type Watch = {fd: Int, events: List[Str]}
type Decision = {option_id: Str, reason: Str?}
type UsageTotals = {inputTokens: Int?, outputTokens: Int?, cacheReadTokens: Int?, cacheWriteTokens: Int?, reasoningTokens: Int?}
enum AdmissionFailure { GoEnded, GatewayEmpty, Unknown }
type ModelCall = {purpose: Str, tokens: UsageTotals, admission_failure: AdmissionFailure}
type Accounting = {inclusive: UsageTotals?, source: Str}

var job_nonce = ""
var job_executable = ""
var job_args: List[Str] = []
var job_cwd = ""
var job_env_base: Any = null
var job_env_files: Any = null
var job_wall_ms = 0
var job_output = ""
var job_errors = ""
var job_prompt = ""
var job_resume: Str? = null
var job_acp_log = ""
var job_events = ""
var job_fx_home: Str? = null
var job_executor = "fx"
var job_proxy_pid: Int? = null
var job_proxy_start: Str? = null
var job_proxy_leaf: Str? = null
var job_parent_pid_file: Str? = null
var job_cleanup_files: List[Str] = []
var job_provider = ""
var job_model = ""
var job_effort = ""
var job_runtime_version = ""
var job_exhaustion: fx.ExhaustionWatch? = null
var job_ungated: List[Str] = []
var job_approve_shell = false
var job_raw: Map[Any] = {}
var job_raw_text = ""
var supervisor_pid = 0
var reason: Str? = null
var stop_requested = false
var session_id: Str? = null
var stop_reason: Str? = null
var final_text = ""
var usage_value: Any = null
var usage_json = "null"
var stderr_text = ""
var event_bytes = 0
var permission_requests = 0
var finished = false
var policy_violation: Str? = null
var stream_error: Str? = null
var provider_stop: Str? = null
var provider_stop_kind: Str? = null
var quota_resets_at: Str? = null
var session_log_path: Str? = null
var session_log_baseline: Int? = null
var child_pid: Int? = null
var child_handle: ProcessHandle? = null
var child_exited = false
var child_closed = false
var stdout_eof = false
var stderr_eof = false
var stdout_buffer = ""
var reader_fd: Int? = null
var writer_fd: Int? = null
var stderr_fd: Int? = null
var to_child: Bytes = b""
var stdin_accepting = true
var stdin_closing = false
var error_file_handle: FsFile? = null
var error_offset = 0
var events_fd: Int? = null
var next_id = 0
var awaiting_id = 0
var prompt_id = 0
var prompt_call_sent = false
var prompt_processed = false
var have_response = false
var response_message: Map[Any] = {}
var response_raw = ""
var timers_active = false
var deadline_ns = 0
var next_quota_ns = 0
var prompt_offset = 0
var watcher: fx.Watcher? = null
var scratch_dir: Path? = null

proc parse_job(text: Str) -> Result[Job, Error] {
  let document = json.decode(text)?
  let job = document.require(Map[Any])?
  let args_raw = records.field(job, "args").require(List[Any])?
  var argv: List[Str] = []
  for item in args_raw { argv += [item.require(Str)?] }
  let selection_raw = records.field(job, "selection").require(Map[Any])?
  let selection = Selection(provider: records.text(selection_raw, "provider") ?? "",
                            model: records.text(selection_raw, "model") ?? "",
                            effort: records.text(selection_raw, "effort") ?? "",
                            runtime_version: records.text(selection_raw, "runtimeVersion") ?? "")
  var tools: List[Str] = []
  let tools_raw = records.field(job, "ungated_tools").require(List[Any])?
  for item in tools_raw { tools += [item.require(Str)?] }
  let approve_raw = records.field(job, "approve_shell")
  let approve = if approve_raw is Bool { approve_raw } else { false }
  var fx_home: Str? = null
  let raw_home = records.field(job, "fxHome")
  if raw_home is Str { fx_home = raw_home }
  let executor_text = records.text(job, "executor") ?? "fx"
  var proxy_pid: Int? = null
  var proxy_start: Str? = null
  var proxy_leaf: Str? = null
  if let proxy = records.object(records.field(job, "proxy")) {
    proxy_pid = records.integer(proxy, "pid")
    proxy_start = records.text(proxy, "proc_start")
    proxy_leaf = records.text(proxy, "leaf")
  }
  let parent_pid_file = records.text(job, "parent_pid_file")
  var cleanup_files: List[Str] = []
  let raw_cleanup = records.field(job, "cleanup_files")
  if raw_cleanup != null {
    let items = raw_cleanup.require(List[Any])?
    for item in items { cleanup_files += [item.require(Str)?] }
  }
  var exhaustion: fx.ExhaustionWatch? = null
  let raw_exhaustion = records.field(job, "exhaustion")
  if raw_exhaustion != null {
    let watch = raw_exhaustion.require(Map[Any])?
    exhaustion = fx.ExhaustionWatch(dir: records.field(watch, "dir").require(Str)?,
                                    retry_after_seconds: records.field(watch, "retry_after_seconds").require(Int)?)
  }
  Ok(Job(nonce: records.field(job, "nonce").require(Str)?,
         executable: records.field(job, "executable").require(Str)?, args: argv,
         cwd: records.field(job, "cwd").require(Str)?,
         env_base: records.field(job, "env"), env_files: records.field(job, "env_files"),
         wall_ms: records.field(job, "wallMs").require(Int)?,
         output: records.field(job, "output").require(Str)?,
         errors: records.field(job, "errors").require(Str)?,
         prompt: records.field(job, "prompt").require(Str)?, resume: records.text(job, "resume"),
         acp_log: records.field(job, "acp_log").require(Str)?,
         events: records.field(job, "events").require(Str)?,
         fx_home:, selection:, exhaustion:, ungated_tools: tools, approve_shell: approve,
         raw: job, raw_text: text, executor: executor_text, proxy_pid:, proxy_start:, proxy_leaf:, parent_pid_file:, cleanup_files:))
}

proc error_text(failure: Error) -> Str {
  "Error: " + failure.message
}

proc opt_int(value: Int?) -> Str {
  if value == null { "null" } else { f"{value ?? 0}" }
}

proc scalar_json(value: Any) -> Result[Str, Error] {
  if value == null { return Ok("null") }
  if value is Bool { return json.encode(value)? }
  if value is Int { return Ok(f"{value}") }
  if value is Float { return json.encode(value)? }
  if value is Str { return json.encode(value)? }
  json.encode(value)
}

proc truthy(value: Any) -> Bool {
  if value == null { return false }
  if value is Bool { return value }
  if value is Int { return value != 0 }
  if value is Float { return value != 0.0 }
  if value is Str { return value != "" }
  true
}

proc as_map(value: Any) -> Map[Any]? {
  if value is Map[Any] { value } else { null }
}

proc id_number(value: Any) -> Int? {
  if value is Int { return value }
  if value is Float {
    match value.floor() {
      Ok(whole) => if whole.float() == value { return whole }
      Err(_) => ()
    }
  }
  null
}

proc js_string(value: Any) -> Str {
  if value is Str { return value }
  if value is Int { return f"{value}" }
  if value is Bool { return if value { "true" } else { "false" } }
  if value == null { return "null" }
  match scalar_json(value) {
    Ok(text) => text
    Err(_) => ""
  }
}

proc stringify_field(raw: Str, message: Map[Any], field: Str) -> Result[Str, Error] {
  let value = records.field(message, field)
  if value != null {
    let path: List[Union[Str, Int]] = [field]
    ordered_json(raw, value, path)
  } else {
    let empty: List[Union[Str, Int]] = []
    ordered_json(raw, message, empty)
  }
}

proc ordered_json(text: Str, value: Any, path: List[Union[Str, Int]]) -> Result[Str, Error] {
  fx.ordered_json(text, value, path)
}

proc trigger_stop(why: Str) {
  if reason == null { reason = why }
  if !stop_requested { stop_requested = true }
}

proc log_size_of(path: Str) -> Int {
  match fs.stat(fp"{path}", follow_symlinks: true) {
    Ok(info) => info.size
    Err(_) => 0
  }
}

proc log_size() -> Int {
  log_size_of(job_acp_log)
}

proc log_since(offset: Int) -> Str {
  var length = log_size() - offset
  if length < 0 { length = 0 }
  if length > MAX_LINE { length = MAX_LINE }
  if length == 0 { return "" }
  match fx.read_range(fp"{job_acp_log}", offset, length) {
    Ok(data) => data.decode_lossy()
    Err(_) => ""
  }
}

proc accounting_note(message: Str) {
  stderr_text += f"accounting: {message}; "
}

proc usage_count(record: Map[Any], keys: List[Str]) -> Int? {
  for key in keys {
    let value = records.field(record, key)
    if value is Int and value >= 0 { return value }
    if value is Float and value >= 0.0 {
      match value.floor() {
        Ok(whole) => if whole.float() == value { return whole }
        Err(_) => ()
      }
    }
  }
  null
}

proc tokens_of(source: Any) -> UsageTotals? {
  if source is Map[Any] {
    let tokens = UsageTotals(
      inputTokens: usage_count(source, ["inputTokens", "input_tokens"]),
      outputTokens: usage_count(source, ["outputTokens", "output_tokens"]),
      cacheReadTokens: usage_count(source, ["cacheReadTokens", "cache_read_tokens"]),
      cacheWriteTokens: usage_count(source, ["cacheWriteTokens", "cache_write_tokens"]),
      reasoningTokens: usage_count(source, ["reasoningTokens", "reasoning_tokens"]),
    )
    if tokens.inputTokens != null or tokens.outputTokens != null or tokens.cacheReadTokens != null or
       tokens.cacheWriteTokens != null or tokens.reasoningTokens != null {
      return tokens
    }
  }
  null
}

proc pick_tokens(row: UsageTotals, field: Int) -> Int? {
  match field {
    0 => row.inputTokens
    1 => row.outputTokens
    2 => row.cacheReadTokens
    3 => row.cacheWriteTokens
    else => row.reasoningTokens
  }
}

proc make_tokens(inputTokens: Int?, outputTokens: Int?, cacheReadTokens: Int?, cacheWriteTokens: Int?, reasoningTokens: Int?) -> UsageTotals {
  UsageTotals(inputTokens:, outputTokens:, cacheReadTokens:, cacheWriteTokens:, reasoningTokens:)
}

proc sum_field(rows: List[UsageTotals], field: Int) -> Int? {
  var total: Int? = null
  for row in rows {
    let value = pick_tokens(row, field)
    if value != null {
      let add = value
      total = (total ?? 0) + add
    }
  }
  total
}

proc sum_tokens(rows: List[UsageTotals]) -> UsageTotals {
  make_tokens(sum_field(rows, 0), sum_field(rows, 1), sum_field(rows, 2), sum_field(rows, 3), sum_field(rows, 4))
}

proc same_input_output(left: UsageTotals, right: UsageTotals) -> Bool {
  left.inputTokens != null and right.inputTokens != null and left.outputTokens != null and right.outputTokens != null and
    left.inputTokens == right.inputTokens and left.outputTokens == right.outputTokens
}

proc add_auxiliary_field(base: Int?, total: Int?, extra: Int?) -> Int? {
  if extra == null { return base }
  if base == null { return extra }
  if base == total { return base }
  base + (extra ?? 0)
}

proc add_auxiliary(acp: UsageTotals, all: UsageTotals, auxiliary: UsageTotals) -> UsageTotals {
  make_tokens(
    add_auxiliary_field(acp.inputTokens, all.inputTokens, auxiliary.inputTokens),
    add_auxiliary_field(acp.outputTokens, all.outputTokens, auxiliary.outputTokens),
    add_auxiliary_field(acp.cacheReadTokens, all.cacheReadTokens, auxiliary.cacheReadTokens),
    add_auxiliary_field(acp.cacheWriteTokens, all.cacheWriteTokens, auxiliary.cacheWriteTokens),
    add_auxiliary_field(acp.reasoningTokens, all.reasoningTokens, auxiliary.reasoningTokens),
  )
}

proc model_call_purpose(line: Str, data: Map[Any]) -> Result[Str, Error] {
  if "purpose" not in data { return Ok("turn") }
  let value = records.field(data, "purpose")
  if value is Str and value == "turn" { return Ok("turn") }
  if value is Str and value in ["compaction", "cache_warming", "auxiliary"] { return Ok("auxiliary") }
  let path: List[Union[Str, Int]] = ["data", "purpose"]
  let encoded = ordered_json(line, value, path)?
  accounting_note(f"unknown model_call purpose {encoded} counted as auxiliary")
  Ok("auxiliary")
}

proc session_model_calls() -> Result[List[ModelCall]?, Error] {
  let path = session_log_path
  let baseline = session_log_baseline
  if path == null or baseline == null { return Ok(null) }
  let location = path ?? ""
  let start = baseline ?? 0
  let info = match fs.stat(fp"{location}", follow_symlinks: true) {
    Ok(found) => found
    Err(failure) => {
      accounting_note(f"session log unreadable ({failure.message})")
      return Ok(null)
    }
  }
  let length = info.size - start
  if length < 0 or length > MAX_SESSION_LOG_BYTES {
    accounting_note(f"session log delta {length} outside accounting bounds")
    return Ok(null)
  }
  if length == 0 { return Ok([]) }
  let bytes = match fx.read_range(fp"{location}", start, length) {
    Ok(data) => data
    Err(failure) => {
      accounting_note(f"session log read failed ({failure.message})")
      return Ok(null)
    }
  }
  let chunk = bytes.decode_lossy()
  var last = -1
  var from = 0
  loop {
    guard let at = chunk.find("\n", from) else { break }
    last = at
    from = at + 1
  }
  if last < 0 { return Ok([]) }
  let before = chunk.byte_slice(0, last)
  var calls: List[ModelCall] = []
  for line in before.split("\n") {
    if line.trim() == "" { continue }
    let value = match json.decode(line) {
      Ok(decoded) => decoded
      Err(failure) => {
        accounting_note(f"session log line unparseable ({failure.message})")
        return Ok(null)
      }
    }
    if value is Map[Any] and records.text(value, "type") == "model_call" {
      let data_value = records.field(value, "data")
      if data_value is Map[Any] {
        let tokens = tokens_of(data_value) ?? make_tokens(null, null, null, null, null)
        let purpose = model_call_purpose(line, data_value)?
        calls += [ModelCall(purpose:, tokens:, admission_failure: fx_admission_failure(data_value))]
      }
    }
  }
  Ok(calls)
}

proc has_any_tokens(tokens: UsageTotals) -> Bool {
  tokens.inputTokens != null or tokens.outputTokens != null or tokens.cacheReadTokens != null or
    tokens.cacheWriteTokens != null or tokens.reasoningTokens != null
}

proc inclusive_usage() -> Result[Accounting, Error] {
  let calls = session_model_calls()?
  if calls == null { return Ok(Accounting(inclusive: null, source: "receipt")) }
  let rows = calls ?? []
  if rows.is_empty() { return Ok(Accounting(inclusive: null, source: "receipt")) }
  let acp = tokens_of(usage_value)
  var auxiliary_rows: List[UsageTotals] = []
  var turn_rows: List[UsageTotals] = []
  var all_rows: List[UsageTotals] = []
  for row in rows {
    all_rows += [row.tokens]
    if row.purpose == "auxiliary" { auxiliary_rows += [row.tokens] }
    if row.purpose == "turn" { turn_rows += [row.tokens] }
  }
  let auxiliary = sum_tokens(auxiliary_rows)
  let all = sum_tokens(all_rows)
  if acp != null {
    let receipt_tokens = acp
    let turns = sum_tokens(turn_rows)
    if same_input_output(receipt_tokens, turns) {
      return Ok(Accounting(inclusive: add_auxiliary(receipt_tokens, all, auxiliary), source: "acp+events"))
    }
    if same_input_output(receipt_tokens, all) {
      return Ok(Accounting(inclusive: receipt_tokens, source: "receipt"))
    }
    return Ok(Accounting(inclusive: add_auxiliary(receipt_tokens, all, auxiliary), source: "acp+events"))
  }
  if has_any_tokens(all) { return Ok(Accounting(inclusive: all, source: "events")) }
  Ok(Accounting(inclusive: null, source: "receipt"))
}

proc tokens_json(tokens: UsageTotals?) -> Str {
  if tokens == null { return "null" }
  let value = tokens ?? make_tokens(null, null, null, null, null)
  "{\"inputTokens\":" + opt_int(value.inputTokens) + ",\"outputTokens\":" + opt_int(value.outputTokens) +
    ",\"cacheReadTokens\":" + opt_int(value.cacheReadTokens) + ",\"cacheWriteTokens\":" + opt_int(value.cacheWriteTokens) +
    ",\"reasoningTokens\":" + opt_int(value.reasoningTokens) + "}"
}

proc build_receipt(termination: Str) -> Result[Str, Error] {
  let accounting = inclusive_usage()?
  var parts: List[Str] = [
    "\"schema\":2",
    "\"transport\":\"acp\"",
    "\"nonce\":" + json.encode(job_nonce)?,
    "\"supervisor_pid\":" + f"{supervisor_pid}",
    "\"child_pid\":" + opt_int(child_pid),
    "\"session_id\":" + fx.quoted(session_id)?,
    "\"reason\":" + fx.quoted(reason)?,
    "\"stop_reason\":" + fx.quoted(stop_reason)?,
    "\"stream_error\":" + fx.quoted(stream_error)?,
    "\"quota_resets_at\":" + fx.quoted(quota_resets_at)?,
    "\"final_text\":" + json.encode(final_text)?,
    "\"usage\":" + usage_json,
    "\"inclusive_usage\":" + tokens_json(accounting.inclusive),
    "\"usage_source\":" + json.encode(accounting.source)?,
    "\"termination\":" + json.encode(termination)?,
    "\"permission_requests\":" + f"{permission_requests}",
    "\"policy_violation\":" + fx.quoted(policy_violation)?,
    "\"stderr\":" + json.encode(records.tail(stderr_text, 4096))?,
  ]
  if provider_stop != null {
    parts += ["\"provider_stop\":" + fx.quoted(provider_stop)?]
    parts += ["\"provider_stop_kind\":" + fx.quoted(provider_stop_kind)?]
  }
  let subscription_raw = records.field(job_raw, "subscription")
  if job_provider == "stencil" {
    let selection = {provider: job_provider, model: job_model, effort: job_effort}
    parts += ["\"selection\":" + json.encode(selection)?]
  }
  if subscription_raw != null { parts += ["\"subscription\":" + json.encode(subscription_raw)?] }
  let budgets_raw = records.field(job_raw, "budgets")
  if budgets_raw != null { parts += ["\"budgets\":" + json.encode(budgets_raw)?] }
  Ok("{" + parts.join(",") + "}")
}

proc encode_text(value: Str) -> Str {
  match json.encode(value) {
    Ok(text) => text
    Err(_) => "\"\""
  }
}

proc mcp_servers_json() -> Result[Str, Error] {
  let value = records.field(job_raw, "mcp_servers")
  if value == null { return Ok("[]") }
  let path: List[Union[Str, Int]] = ["mcp_servers"]
  ordered_json(job_raw_text, value, path)
}

const GO_ENDED = rx"^API access denied · HTTP 403 · permission_error: Your OpenCode Go subscription has ended\. Get it back at https://opencode\.ai/console/org_[A-Za-z0-9]+/go\?comeback=1\.$"

const GATEWAY_EMPTY = rx"^API request failed · HTTP 402 · insufficient_funds: AI Gateway requires a positive credit balance for all requests \(including BYOK requests\)\. Buy AI Gateway Credit at https://vercel\.com/[A-Za-z0-9_-]+/~/ai-gateway\?modal=top-up\.$"

proc fx_admission_failure(data: Map[Any]) -> AdmissionFailure {
  if records.text(data, "purpose") != "turn" or records.text(data, "provider") != job_provider or
     records.text(data, "outcome") != "failed" or records.field(data, "showed_text") != false or
     records.integer(data, "after_tool_step_count") != 0 {
    return .Unknown
  }
  let failure = records.text(data, "failure")
  if "outcome_kind=http_error" not in log_since(prompt_offset) { return .Unknown }
  if job_provider == "opencode-go" and failure == "forbidden" and GO_ENDED.matches(final_text) { return .GoEnded }
  if job_provider == "gateway" and failure == "provider_error" and GATEWAY_EMPTY.matches(final_text) { return .GatewayEmpty }
  .Unknown
}

proc billing_stop() -> Result[Bool, Error] {
  if job_resume != null or permission_requests != 0 { return Ok(false) }
  let calls = session_model_calls()? ?? []
  if calls.len() != 1 { return Ok(false) }
  match calls[0].admission_failure {
    GoEnded => {
      provider_stop = "opencode-go subscription unavailable"
      provider_stop_kind = "subscription_unavailable"
    }
    GatewayEmpty => {
      provider_stop = "HTTP 402 insufficient credits"
      provider_stop_kind = "insufficient_credits"
    }
    Unknown => { return Ok(false) }
  }
  final_text = ""
  Ok(true)
}

proc provider_stop_message(text: Str) -> Bool {
  match regex.compile("^(subscription route rejected \\([0-9]{3}\\)(: [A-Za-z0-9_.-]{1,64})?|provider response failed: [A-Za-z0-9_.-]{1,64}|provider stream error: [A-Za-z0-9_.-]{1,64})$") {
    Ok(compiled) => compiled.matches(text)
    Err(_) => false
  }
}

proc provider_stop_kind_of(message: Str) -> Str {
  var code = ""
  var status = 0
  if "subscription route rejected (" in message {
    let rest = message["subscription route rejected (".count_chars()..]
    if let close = rest.find(")") {
      status = rest[..close].trim().parse_int() ?? 0
      let tail = rest[close + 1..]
      if tail.starts_with(": ") { code = tail[2..].trim() }
    }
  } else if "provider response failed: " in message {
    code = message["provider response failed: ".count_chars()..].trim()
  } else if "provider stream error: " in message {
    code = message["provider stream error: ".count_chars()..].trim()
  }
  if code == "subscription_sharing_usage_limit_exceeded" { return "plan_limit" }
  if code == "subscription_sharing_user_not_eligible" { return "ineligible" }
  if code == "subscription_sharing_usage_unavailable" { return "usage_unavailable" }
  if code == "subscription_sharing_user_unavailable" { return "user_unavailable" }
  if code == "subscription_sharing_unsupported_capability" { return "unsupported_capability" }
  if code == "subscription_sharing_route_not_supported" { return "route_not_supported" }
  if code == "subscription_sharing_invalid_user" { return "invalid_credential" }
  if code == "chatpass_v2_scope_not_authorized" or code == "chatpass_v2_invalid_authorization_context" { return "scope_denied" }
  if code == "model_not_entitled" { return "model_not_entitled" }
  if code == "unauthorized" { return "invalid_credential" }
  if status == 401 { return "invalid_credential" }
  if status == 429 { return "plan_limit" }
  if code != "" {
    if "provider response failed: " in message or "provider stream error: " in message { return "provider_failure" }
    return "rejected"
  }
  "rejected"
}

proc named_provider_stream_error(value: Any) -> Str? {
  let map = as_map(value)
  if map == null { return null }
  let record = map
  if records.integer(record, "code") == -32603 and records.text(record, "message") == PROVIDER_STREAM_ERROR {
    PROVIDER_STREAM_ERROR
  } else {
    null
  }
}

proc open_events() -> Result[Int, Error] {
  let path = fp"{job_events}"
  let kind = path.kind()?
  if kind == null {
    path.write("", mode: 0o600)?
  }
  unix.open_fd(path, write: true, flags: ["append"])
}

proc record_line(body: Str) {
  let line = body + "\n"
  let units = records.units(line)
  if event_bytes + units > MAX_EVENTS { return }
  if events_fd == null {
    match open_events() {
      Ok(fd) => { events_fd = fd }
      Err(_) => {
        trigger_stop("supervision")
        return
      }
    }
  }
  let fd = events_fd
  if fd != null {
    event_bytes += units
    match fx.write_all(fd ?? -1, bytes.from_text(line)) {
      Ok(_) => ()
      Err(_) => trigger_stop("supervision")
    }
  }
}

proc record_update(raw: Str, update: Any) -> Result[Unit, Error] {
  let path: List[Union[Str, Int]] = ["params", "update"]
  let encoded = ordered_json(raw, update, path)?
  record_line("{\"at\":" + f"{time.now()}" + ",\"update\":" + encoded + "}")
  Ok()
}

proc record_permission_decided(raw: Str, decision: Decision, params: Any) -> Result[Unit, Error] {
  let decision_json = if decision.option_id == "allow_once" {
    "{\"optionId\":\"allow_once\"}"
  } else {
    "{\"optionId\":\"reject_once\",\"reason\":" + encode_text(decision.reason ?? "") + "}"
  }
  let path: List[Union[Str, Int]] = ["params"]
  let encoded = ordered_json(raw, params, path)?
  record_line("{\"at\":" + f"{time.now()}" + ",\"update\":{\"sessionUpdate\":\"permission_request_decided\",\"decision\":" + decision_json + ",\"params\":" + encoded + "}}")
  Ok()
}

proc record_permission_denied(raw: Str, params: Any) -> Result[Unit, Error] {
  let path: List[Union[Str, Int]] = ["params"]
  let encoded = ordered_json(raw, params, path)?
  record_line("{\"at\":" + f"{time.now()}" + ",\"update\":{\"sessionUpdate\":\"permission_request_denied\",\"params\":" + encoded + "}}")
  Ok()
}

proc flush_stdin() {
  let fd_option = writer_fd
  if fd_option != null {
    let fd = fd_option
    while !to_child.is_empty() {
      match unix.write_fd(fd, to_child) {
        Ok(count) => {
          if count == 0 { break }
          to_child = to_child.slice(count)
        }
        Err(failure) => {
          if (failure.errno ?? 0) in WOULD_BLOCK { break }
          stdin_accepting = false
          to_child = b""
          break
        }
      }
    }
    if to_child.is_empty() and stdin_closing {
      fx.close_fd(fd)
      writer_fd = null
    }
  }
}

proc send_line(body: Str) {
  if stdin_accepting {
    to_child = bytes.concat([to_child, bytes.from_text(body + "\n")])
    flush_stdin()
  }
}

proc send_call(id: Int, method: Str, params_json: Str) {
  send_line("{\"jsonrpc\":\"2.0\",\"id\":" + f"{id}" + ",\"method\":" + encode_text(method) + ",\"params\":" + params_json + "}")
}

proc send_cancel(sid: Str) {
  send_line("{\"jsonrpc\":\"2.0\",\"method\":\"session/cancel\",\"params\":{\"sessionId\":" + encode_text(sid) + "}}")
}

proc send_selected(id_value: Any, option_id: Str) {
  send_line("{\"jsonrpc\":\"2.0\",\"id\":" + (scalar_json(id_value) ?? "null") +
    ",\"result\":{\"outcome\":{\"outcome\":\"selected\",\"optionId\":" + encode_text(option_id) + "}}}")
}

proc send_cancelled(id_value: Any) {
  send_line("{\"jsonrpc\":\"2.0\",\"id\":" + (scalar_json(id_value) ?? "null") +
    ",\"result\":{\"outcome\":{\"outcome\":\"cancelled\"}}}")
}

proc send_method_error(id_value: Any, method: Str) {
  send_line("{\"jsonrpc\":\"2.0\",\"id\":" + (scalar_json(id_value) ?? "null") +
    ",\"error\":{\"code\":-32601,\"message\":" + encode_text("Client method not provided: " + method) + "}}")
}

proc request_close_stdin() {
  stdin_accepting = false
  stdin_closing = true
  flush_stdin()
}

# The reason to reject a command, or null to allow it.
proc guarded(text: Str) -> Result[Str?, Error] {
  let command = shell_guard.agent_command(text)?
  let git_reason = shell_guard.git_rule(command)?
  let shell_reason = shell_guard.shell_rule(command)?
  Ok(if shell_reason == null { git_reason } else { shell_reason })
}

proc shell_decision(params: Any) -> Decision? {
  if !job_approve_shell { return null }
  let params_map = as_map(params)
  if params_map == null { return null }
  let tool_call = as_map(records.field(params_map, "toolCall"))
  if tool_call == null { return null }
  let call = tool_call
  if records.text(call, "name") != "shell" { return null }
  let raw_input = as_map(records.field(call, "rawInput"))
  if raw_input == null { return null }
  let input = raw_input
  let action = records.text(input, "action") ?? ""
  if action == "stop" or (action == "interact" and records.field(input, "chars") == null) {
    return Decision(option_id: "allow_once", reason: null)
  }
  var text_opt: Str? = null
  if action == "run" { text_opt = records.text(input, "command") } else if action == "interact" { text_opt = records.text(input, "chars") }
  if text_opt == null { return null }
  let reason = guarded(text_opt ?? "") ?? { |failure| "shell guard failed: " + failure.message }
  Decision(option_id: if reason == null { "allow_once" } else { "reject_once" }, reason:)
}

proc handle(raw_line: Str, message: Map[Any]) -> Result[Unit, Error] {
  let id_here = "id" in message
  let id_value = records.field(message, "id")
  let method_opt = records.text(message, "method")
  if method_opt == null {
    if id_here {
      let number_opt = id_number(id_value)
      if number_opt != null {
        let number = number_opt
        if awaiting_id != 0 and number == awaiting_id {
          response_message = message
          response_raw = raw_line
          have_response = true
          let was_prompt = prompt_call_sent and number == prompt_id
          awaiting_id = 0
          if was_prompt { finished = true }
        }
      }
    }
    return Ok()
  }
  let method = method_opt ?? ""
  if id_here {
    if method == "session/request_permission" {
      permission_requests += 1
      let params = records.field(message, "params")
      let decision = shell_decision(params)
      if decision != null {
        let chosen = decision
        record_permission_decided(raw_line, chosen, params)?
        send_selected(id_value, chosen.option_id)
      } else {
        record_permission_denied(raw_line, params)?
        send_cancelled(id_value)
        trigger_stop("permission")
      }
    } else {
      send_method_error(id_value, method)
    }
    return Ok()
  }
  if method != "session/update" { return Ok() }
  let params = records.field(message, "params")
  let params_map = as_map(params)
  var update: Any = null
  if params_map != null {
    let container = params_map
    update = records.field(container, "update")
  }
  if !truthy(update) { return Ok() }
  record_update(raw_line, update)?
  if update is Map[Any] {
    let kind = records.text(update, "sessionUpdate") ?? ""
    if kind == "tool_call" {
      final_text = ""
      let call_name = records.text(update, "name")
      if call_name != null {
        let name = call_name
        if name in job_ungated {
          policy_violation = name
          trigger_stop("policy")
        }
      }
    } else if kind == "agent_message_chunk" {
      let content = as_map(records.field(update, "content"))
      if content != null {
        let chunk = content
        if records.text(chunk, "type") == "text" {
          let text_value = records.text(chunk, "text")
          if text_value != null {
            let part = text_value
            if records.units(final_text) + records.units(part) <= MAX_FINAL { final_text += part }
          }
        }
      }
    }
  }
  Ok()
}

proc process_stdout_chunk(data: Bytes) -> Result[Unit, Error] {
  stdout_buffer += data.decode_lossy()
  if records.units(stdout_buffer) > MAX_LINE and "\n" not in stdout_buffer {
    trigger_stop("protocol")
    return Ok()
  }
  loop {
    guard let index = stdout_buffer.find("\n") else { break }
    let line = stdout_buffer.byte_slice(0, index)
    stdout_buffer = stdout_buffer.byte_slice(index + 1)
    if line.trim() == "" { continue }
    match json.decode(line) {
      Err(_) => {
        trigger_stop("protocol")
        break
      }
      Ok(value) => {
        let message = records.object(value) ?? {}
        handle(line, message)?
      }
    }
  }
  Ok()
}

proc service(timeout_ms: Int) -> Result[Unit, Error] {
  let now = time.monotonic()?
  if timers_active {
    if reason == null and now >= deadline_ns { trigger_stop("deadline") }
    if watcher != null and now >= next_quota_ns {
      next_quota_ns = now + EXHAUSTION_INTERVAL_MS * 1000000
      let watched = watcher
      let scanned = fx.exhaustion_hit(watched)?
      watcher = scanned.watcher
      if scanned.spent != null and reason == null {
        let spent = scanned.spent
        quota_resets_at = spent.resets_at
        trigger_stop("exhausted")
      }
    }
  }
  let signals = unix.take_signals()?
  if !signals.is_empty() { trigger_stop("cancelled") }
  flush_stdin()
  var watches: List[Watch] = []
  if !stdout_eof and reader_fd != null { watches += [Watch(fd: reader_fd ?? -1, events: ["readable"])] }
  if !stderr_eof and stderr_fd != null { watches += [Watch(fd: stderr_fd ?? -1, events: ["readable"])] }
  if !to_child.is_empty() and writer_fd != null { watches += [Watch(fd: writer_fd ?? -1, events: ["writable"])] }
  let ready = if watches.is_empty() {
    let _ = time.sleep(time.millis(timeout_ms))
    let empty: List[Watch] = []
    empty
  } else {
    unix.poll_fds(watches, timeout: time.millis(timeout_ms))?
  }
  let arrived = unix.take_signals()?
  if !arrived.is_empty() { trigger_stop("cancelled") }
  for entry in ready {
    if !stdout_eof and reader_fd != null and entry.fd == (reader_fd ?? -1) {
      let chunk = fx.read_chunk(reader_fd ?? -1)
      if chunk != null {
        let data = chunk ?? b""
        if data.is_empty() { stdout_eof = true } else { process_stdout_chunk(data)? }
      }
    }
    if !stderr_eof and stderr_fd != null and entry.fd == (stderr_fd ?? -1) {
      let chunk = fx.read_chunk(stderr_fd ?? -1)
      if chunk != null {
        let data = chunk ?? b""
        if data.is_empty() {
          stderr_eof = true
        } else {
          let text = data.decode_lossy()
          if records.units(stderr_text) < MAX_STDERR { stderr_text += text }
          if error_file_handle != null {
            let file = error_file_handle
            match file.write_at(offset: error_offset, data: data) {
              Ok(_) => error_offset += data.len()
              Err(_) => trigger_stop("supervision")
            }
          }
        }
      }
    }
    if !to_child.is_empty() and writer_fd != null and entry.fd == (writer_fd ?? -1) { flush_stdin() }
  }
  if !child_exited and child_handle != null {
    let handle_value = child_handle
    if let completed = process.wait_timeout([handle_value], 0ms)? {
      child_exited = true
      child_handle = null
    }
  }
  let late_signals = unix.take_signals()?
  if !late_signals.is_empty() { trigger_stop("cancelled") }
  if child_exited and stdout_eof and stderr_eof and !child_closed {
    child_closed = true
    if !finished { trigger_stop("crash") }
  }
  Ok()
}

proc rpc(method: Str, params_json: Str, is_prompt: Bool) -> Result[Map[Any]?, Error] {
  next_id += 1
  let id = next_id
  awaiting_id = id
  have_response = false
  response_message = {}
  response_raw = ""
  if is_prompt {
    prompt_call_sent = true
    prompt_id = id
  }
  send_call(id, method, params_json)
  while !have_response and !stop_requested {
    service(POLL_MS)?
  }
  if have_response { return Ok(response_message) }
  Ok(null)
}

proc converse() -> Result[Unit, Error] {
  let init_params = "{\"protocolVersion\":1,\"clientCapabilities\":{\"fs\":{\"readTextFile\":false,\"writeTextFile\":false},\"terminal\":false}}"
  let init_opt = rpc("initialize", init_params, false)?
  if stop_requested { return Ok() }
  guard let init = init_opt else { return Ok() }
  let init_raw = response_raw
  let init_result = as_map(records.field(init, "result")) ?? {}
  let info = as_map(records.field(init_result, "agentInfo"))
  var version: Str? = null
  if info != null {
    let agent = info
    version = records.text(agent, "version")
  }
  if (version ?? "") != job_runtime_version {
    let whole: List[Union[Str, Int]] = []
    let encoded = ordered_json(init_raw, init, whole)?
    stderr_text += "unexpected ACP agent: " + records.head(encoded, 500)
    trigger_stop("protocol")
    return Ok()
  }
  let resume_use = job_resume != null and (job_resume ?? "") != ""
  let mcp_json = mcp_servers_json()?
  let open_params = if resume_use {
    "{\"sessionId\":" + encode_text(job_resume ?? "") + ",\"cwd\":" + encode_text(job_cwd) + ",\"mcpServers\":" + mcp_json + "}"
  } else {
    "{\"cwd\":" + encode_text(job_cwd) + ",\"mcpServers\":" + mcp_json + "}"
  }
  let open_method = if resume_use { "session/resume" } else { "session/new" }
  let opened_opt = rpc(open_method, open_params, false)?
  if stop_requested { return Ok() }
  guard let opened = opened_opt else { return Ok() }
  let opened_raw = response_raw
  let result_opt = as_map(records.field(opened, "result"))
  if result_opt == null {
    let encoded = stringify_field(opened_raw, opened, "error")?
    stderr_text += "ACP session admission failed: " + records.head(encoded, 500)
    trigger_stop("protocol")
    return Ok()
  }
  let result = result_opt ?? {}
  var id_opt: Str? = job_resume
  if id_opt == null { id_opt = records.text(result, "sessionId") }
  if id_opt == null or !SESSION_ID.matches(id_opt ?? "") {
    stderr_text += "ACP session identity missing"
    trigger_stop("protocol")
    return Ok()
  }
  let id = id_opt ?? ""
  session_id = id
  let native_text = "{\"nonce\":" + encode_text(job_nonce) + ",\"supervisor_pid\":" + f"{supervisor_pid}" +
    ",\"child_pid\":" + opt_int(child_pid) + ",\"session_id\":" + encode_text(id) + "}"
  match (fp"{job_output}.native.json").write(native_text, mode: 0o600) {
    Ok(_) => ()
    Err(failure) => {
      stderr_text += error_text(failure)
      trigger_stop("supervision")
      return Ok()
    }
  }
  let options_raw = records.field(result, "configOptions")
  var options: List[Any] = []
  if options_raw != null {
    match options_raw.require(List[Any]) {
      Ok(list) => options = list
      Err(failure) => {
        stderr_text += error_text(failure)
        trigger_stop("supervision")
        return Ok()
      }
    }
  }
  for key in ["provider", "model", "effort"] {
    var found = false
    var found_index = -1
    var found_value: Any = null
    var value_present = false
    var index = 0
    for option in options {
      let option_map = as_map(option)
      if option_map != null {
        let om = option_map
        if js_string(records.field(om, "id")) == key {
          found = true
          found_index = index
          value_present = "currentValue" in om
          found_value = records.field(om, "currentValue")
        }
      }
      index += 1
    }
    let admitted = if key == "provider" { job_provider } else if key == "model" { job_model } else { job_effort }
    var matches = false
    if found and value_present and found_value is Str {
      let text = found_value
      if text == admitted { matches = true }
    }
    if !matches {
      var effective_text = "undefined"
      if found and value_present {
        let path: List[Union[Str, Int]] = ["result", "configOptions", found_index, "currentValue"]
        effective_text = ordered_json(opened_raw, found_value, path)?
      }
      stderr_text += f"ACP effective {key} {effective_text} differs from admitted {encode_text(admitted)}"
      trigger_stop("pin_mismatch")
      return Ok()
    }
  }
  var fx_home: Str? = job_fx_home
  if fx_home == null {
    let env_map = as_map(job_env_base)
    if env_map != null {
      let home_value = records.field(env_map, "FX_HOME")
      if home_value is Str { fx_home = home_value }
    }
  }
  if fx_home != null and (fx_home ?? "") != "" {
    let home = fx_home ?? ""
    session_log_path = f"{home}/sessions/v2/{id}/log.jsonl"
    session_log_baseline = log_size_of(session_log_path ?? "")
  } else {
    session_log_path = null
    session_log_baseline = null
  }
  let offset = log_size()
  let prompt_params = "{\"sessionId\":" + encode_text(id) + ",\"prompt\":[{\"type\":\"text\",\"text\":" + encode_text(job_prompt) + "}]}"
  let response_opt = rpc("session/prompt", prompt_params, true)?
  if response_opt == null { return Ok() }
  prompt_offset = offset
  apply_prompt_response()?
  Ok()
}

proc apply_prompt_response() -> Result[Unit, Error] {
  finished = true
  prompt_processed = true
  let response = response_message
  let response_raw_prompt = response_raw
  let outcome = as_map(records.field(response, "result")) ?? {}
  let reason_text = records.text(outcome, "stopReason")
  if reason_text == null {
    let encoded = stringify_field(response_raw_prompt, response, "error")?
    stderr_text += "ACP prompt failed: " + records.head(encoded, 500)
    let error_value = records.field(response, "error")
    let error_message = records.text(as_map(error_value) ?? {}, "message") ?? ""
    if exhaustion.go_entitlement_error(job_provider, error_message) {
      provider_stop = "opencode-go subscription unavailable"
      provider_stop_kind = "subscription_unavailable"
      trigger_stop("provider_stop")
    } else if named_provider_stream_error(error_value) != null {
      stream_error = PROVIDER_STREAM_ERROR
      trigger_stop("stream_error")
    } else {
      trigger_stop("protocol")
    }
    return Ok()
  }
  stop_reason = reason_text
  usage_value = records.field(outcome, "usage")
  if usage_value != null {
    let path: List[Union[Str, Int]] = ["result", "usage"]
    usage_json = ordered_json(response_raw_prompt, usage_value, path)?
  } else {
    usage_json = "null"
  }
  let stop_text = stop_reason ?? ""
  let typed_stop = records.text(outcome, "errorCode") ?? ""
  let detail = records.text(outcome, "errorMessage") ?? ""
  if stop_text == "refusal" and typed_stop == "" and detail == "" and billing_stop()? {
    trigger_stop("provider_stop")
    return Ok()
  }
  if stop_text in ["refusal", "refused"] and (exhaustion.go_entitlement_error(job_provider, typed_stop) or exhaustion.go_entitlement_error(job_provider, detail)) {
    provider_stop = "opencode-go subscription unavailable"
    provider_stop_kind = "subscription_unavailable"
    trigger_stop("provider_stop")
    return Ok()
  }
  if stop_text == "refusal" {
    if typed_stop != "" and provider_stop_message(typed_stop) {
      provider_stop = typed_stop
      provider_stop_kind = provider_stop_kind_of(typed_stop)
      trigger_stop("provider_stop")
    } else {
      trigger_stop("refusal")
    }
    return Ok()
  }
  if stop_text == "max_turn_requests" or (stop_text == "refused" and "outcome_kind=step_limit" in log_since(prompt_offset)) {
    trigger_stop("step_limit")
    return Ok()
  }
  let mapped = match stop_text {
    "end_turn" => "end_turn"
    "refused" => "refused"
    "max_tokens" => "max_tokens"
    "cancelled" => "cancelled"
    else => "protocol"
  }
  trigger_stop(mapped)
  Ok()
}

proc wait_prompt_until(until_ns: Int) -> Result[Bool, Error] {
  while !have_response and !child_closed and (time.monotonic() ?? until_ns) < until_ns {
    service(POLL_MS)?
  }
  Ok(have_response)
}

proc wait_exit_until(until_ns: Int) -> Result[Bool, Error] {
  while !child_closed and (time.monotonic() ?? until_ns) < until_ns {
    service(POLL_MS)?
  }
  Ok(child_closed)
}

proc cleanup_broker_key() {
  if let files = as_map(job_env_files) {
    let raw = records.field(files, "XFX_BROKER_KEY")
    if raw is Str {
      let path = raw.require(Str) ?? ""
      if path != "" { let _ = fp"{path}".remove() }
      if path != "" { let _ = fp"{path}".parent().remove() }
    }
  }
}

proc cleanup_key_files() {
  for path in job_cleanup_files {
    if path != "" {
      let _ = fp"{path}".remove()
      let _ = fp"{path}".parent().remove()
    }
  }
}

proc stop_proxy() {
  if job_proxy_pid != null {
    let proxy = process_table.Run(pid: job_proxy_pid ?? 0, output: "", errors: "", started_at: "", proc_start: job_proxy_start)
    if process_table.alive(proxy) {
      let _ = process.kill(proxy.pid, "TERM")
      let deadline = time.now() + 1000
      while process_table.alive(proxy) and time.now() < deadline { let _ = time.sleep(20ms) }
      if process_table.alive(proxy) { let _ = process.kill(proxy.pid, "KILL") }
    }
  }
  if let leaf = job_proxy_leaf {
    let _ = admission.release_leaf(leaf)
  }
  cleanup_broker_key()
  cleanup_key_files()
}

proc shutdown() -> Result[Unit, Error] {
  timers_active = false
  let tree = if child_pid != null { process_tree.find(child_pid ?? 0, process_table.start_time(child_pid ?? 0), []) } else { null }
  # Without a tree, a child that is still there could not be identified, and an empty process table means that the host does not say.
  let nothing_ran = child_pid == null or (!process_table.exists(child_pid ?? 0) and process_table.rows() != [])
  if prompt_call_sent and !finished and session_id != null {
    send_cancel(session_id ?? "")
    if !have_response {
      let prompt_deadline_ns = (time.monotonic() ?? 0) + CANCEL_WAIT_MS * 1000000
      let _ = wait_prompt_until(prompt_deadline_ns)?
    }
    if have_response {
      finished = true
      if !prompt_processed { apply_prompt_response()? }
    }
  }
  request_close_stdin()
  if !wait_exit_until((time.monotonic() ?? 0) + EXIT_WAIT_MS * 1000000)? and child_pid != null {
    let pid = child_pid ?? 0
    let _ = process.kill_group(pid, "TERM")
    if !wait_exit_until((time.monotonic() ?? 0) + EXIT_WAIT_MS * 1000000)? {
      let _ = process.kill_group(pid, "KILL")
      let _ = wait_exit_until((time.monotonic() ?? 0) + EXIT_WAIT_MS * 1000000)?
    }
  }
  let tree_gone = if tree != null { process_tree.end(tree).gone } else { nothing_ran }
  stop_proxy()
  if error_file_handle != null {
    let file = error_file_handle
    let _ = file.close()
    error_file_handle = null
  }
  if reason != null and watcher != null {
    let current_reason = reason ?? ""
    if current_reason in ENDED_ITSELF {
      let watched = watcher
      let ended = fx.exhaustion_ended(watched)?
      watcher = ended.watcher
      if ended.spent != null {
        let spent = ended.spent
        reason = "exhausted"
        quota_resets_at = spent.resets_at
      }
    }
  }
  var group_still = false
  if child_pid != null { group_still = fx.group_alive(child_pid ?? 0) }
  let termination = if child_exited and tree_gone and !group_still { "verified" } else { "unverified" }
  let text = build_receipt(termination)?
  fx.write_receipt(job_output, text)?;
  Ok()
}

proc main() -> Result[Int, Error] {
  if args.is_empty() { fail "missing FX supervisor job file" }
  let parsed = parse_job(fp"{args[0]}".read_text()?)?
  job_nonce = parsed.nonce
  job_executable = parsed.executable
  job_args = parsed.args
  job_cwd = parsed.cwd
  job_env_base = parsed.env_base
  job_env_files = parsed.env_files
  job_wall_ms = parsed.wall_ms
  job_output = parsed.output
  job_errors = parsed.errors
  job_prompt = parsed.prompt
  job_resume = parsed.resume
  job_acp_log = parsed.acp_log
  job_events = parsed.events
  job_fx_home = parsed.fx_home
  job_executor = parsed.executor
  job_proxy_pid = parsed.proxy_pid
  job_proxy_start = parsed.proxy_start
  job_proxy_leaf = parsed.proxy_leaf
  job_parent_pid_file = parsed.parent_pid_file
  job_cleanup_files = parsed.cleanup_files
  job_provider = parsed.selection.provider
  job_model = parsed.selection.model
  job_effort = parsed.selection.effort
  job_runtime_version = parsed.selection.runtime_version
  job_exhaustion = parsed.exhaustion
  job_ungated = parsed.ungated_tools
  job_approve_shell = parsed.approve_shell
  job_raw = parsed.raw
  job_raw_text = parsed.raw_text
  let source = module.path() ?? p"fx_acp_supervisor.xsh"
  let root = fx.source_root(source)
  supervisor_pid = process.current_pid()?
  if let parent_file = job_parent_pid_file {
    let _ = fx.write_receipt(parent_file, f"{supervisor_pid}\n")
  }
  match fx.assert_enabled(root, job_executor) {
    Ok(_) => ()
    Err(failure) => {
      stop_proxy()
      reason = "spawn"
      stderr_text = error_text(failure)
      let text = build_receipt("verified")?
      fx.write_receipt(job_output, text)?
      return Ok(1)
    }
  }
  let errors_path = fp"{job_errors}"
  let error_file = match fs.open_file(errors_path, writable: true, create: true, exclusive: true) {
    Ok(file) => file
    Err(failure) => {
      stop_proxy()
      reason = "spawn"
      stderr_text = error_text(failure)
      let text = build_receipt("verified")?
      fx.write_receipt(job_output, text)?
      return Ok(1)
    }
  }
  error_file_handle = error_file
  let _ = errors_path.chmod(0o600)
  let child_env = match fx.secret_environment(job_env_base, job_env_files) {
    Ok(environment) => environment
    Err(failure) => {
      stop_proxy()
      let _ = error_file.close()
      error_file_handle = null
      reason = "spawn"
      stderr_text = error_text(failure)
      let text = build_receipt("verified")?
      fx.write_receipt(job_output, text)?
      return Ok(1)
    }
  }
  # The worker shares this uid and runs shell tools without a filesystem sandbox, so the per-launch broker key is unlinked as soon as the child environment has it.
  cleanup_broker_key()
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let directory = scratch.host_path()?
  scratch_dir = directory
  let input_fifo = fx.open_fifo(directory, "in")?
  let output_fifo = fx.open_fifo(directory, "out")?
  let error_fifo = fx.open_fifo(directory, "err")?
  reader_fd = output_fifo.reader
  stderr_fd = error_fifo.reader
  writer_fd = input_fifo.holder
  defer { if reader_fd != null { fx.close_fd(reader_fd ?? -1) } }
  defer { if stderr_fd != null { fx.close_fd(stderr_fd ?? -1) } }
  defer { if writer_fd != null { fx.close_fd(writer_fd ?? -1) } }
  let child_argv: List[Str] = [job_executable, @job_args]
  let plan = process.command_argv(job_executable, child_argv, cwd: fp"{job_cwd}", env: child_env, env_clear: true,
                                 stdin: input_fifo.location, stdout: output_fifo.location, stderr: error_fifo.location)
  let spawn_result = spawn plan
  fx.close_fd(input_fifo.reader)
  fx.close_fd(output_fifo.holder)
  fx.close_fd(error_fifo.holder)
  match spawn_result {
    Err(failure) => {
      stdin_accepting = false
      stdout_eof = true
      stderr_eof = true
      child_exited = true
      child_closed = true
      reason = "spawn"
      stderr_text += fx.spawn_error_message(job_executable, failure)
      shutdown()?
      Ok(0)
    }
    Ok(child) => {
      child_handle = child
      child_pid = child.pid
      let started_ns = time.monotonic()?
      deadline_ns = started_ns + job_wall_ms * 1000000
      next_quota_ns = started_ns + EXHAUSTION_INTERVAL_MS * 1000000
      timers_active = true
      if let watch = job_exhaustion {
        watcher = fx.exhaustion_watcher(watch)?
      }
      match unix.signal_setup(["INT", "TERM", "HUP", "QUIT"]) {
        Ok(_) => ()
        Err(failure) => { fail failure.message }
      }
      match converse() {
        Ok(_) => ()
        Err(failure) => {
          stderr_text += error_text(failure)
          trigger_stop("supervision")
        }
      }
      shutdown()?
      Ok(0)
    }
  }
}

if args.len() > 0 and args[0] == "--orphan" {
  exit fx.run_orphan(args[1..])
}
match main() {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"fx_acp_supervisor: {failure.message}"
    exit 1
  }
}
