##! Reads how an FX worker's run stands from its admission record, termination receipt and native session.

use codex_run
use json_record as records
use process_table
use session_record

error FxError = Invalid

type Job = {nonce: Str, cwd: Str, fx_home: Str, target: session_record.Target, resume: Str?, acp: Bool, executor: session_record.Executor}
type Child = {spawn: Str, run: Any, selection: Any}

const RECORD_LIMIT = 16777216
const LOG_HEAD = 8192
const FX_VERSION = rx"^\d{1,4}\.\d{1,4}\.\d{1,4}$"
const NATIVE_ID = rx"^[a-zA-Z0-9_-]{1,128}$"
const UNGATED_TOOLS = ["web_fetch", "web_search"]
const TERMINAL = ["succeeded", "failed", "turn_limit", "cancelled", "timed_out"]
const RESET_TIME = rx"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$"
const EXHAUSTED = "provider quota exhaustion: FX reported a quota failure or a retry delay beyond this job's bound; terminated early"

pure label(job: Job) -> Str {
  if job.executor == .Xfx { "XFX" } else { "FX" }
}

pure require(condition: Bool, message: Str) -> Result[Unit, Error] {
  if condition { Ok() } else { Err(FxError.Invalid(message)) }
}

proc read(location: Path) -> Result[Map[Any], Error] {
  require(fs.stat(location, follow_symlinks: true)?.size <= RECORD_LIMIT, "Oversized FX record")?
  records.read(location)?.require(Map[Any])
}

proc job_of(ran: process_table.Run) -> Result[Job, Error] {
  let record = read(fp"{ran.output}.job.json")?
  let selection = records.object(records.field(record, "selection")) ?? {}
  let cwd = records.text(record, "cwd") ?? ""
  let fx_home = records.text(record, "fxHome") ?? ""
  let model = records.text(selection, "model") ?? ""
  let provider = records.text(selection, "provider") ?? ""
  let runtime = records.text(selection, "runtimeVersion") ?? ""
  let effort = records.text(selection, "effort") ?? ""
  require(cwd.starts_with("/") and fx_home.starts_with("/") and model != "" and provider != "" and FX_VERSION.matches(runtime) and
          effort in ["low", "medium", "high", "xhigh", "max"], "Invalid FX identity/pin record")?
  require(records.text(record, "output") == ran.output and records.text(record, "errors") == ran.errors, "Invalid FX admission record")?
  let executor = if records.text(record, "executor") == "xfx" { session_record.Xfx } else { session_record.Fx }
  Ok(Job(nonce: records.field(record, "nonce").require(Str)?, cwd:, fx_home:, resume: records.text(record, "resume"),
         target: session_record.Target(executor:, provider:, model:, effort:, runtime:), acp: records.field(record, "transport") == "acp", executor:))
}

# The saved FX session exists, is a root session and was created for this job's worktree.
proc bound(job: Job, id: Str) -> Bool {
  return false when !NATIVE_ID.matches(id)
  let head = fp"{job.fx_home}/sessions/v2/{id}/log.jsonl".read_prefix(LOG_HEAD) ?? { |_| return false }
  let first = records.object(json.decode(head.decode_lossy().split("\n")[0]) ?? null) ?? {}
  records.field(first, "v") == 1 and records.field(first, "kind") == "session_created" and records.field(first, "id") == id and
  records.field(first, "workspace") == job.cwd and records.field(first, "role") == "root"
}

proc cli_session(job: Job) -> Str? {
  let listed = fs.children(fp"{job.fx_home}/sessions/v2") ?? { |_| return null }
  let names = [entry.name for entry in listed if entry.kind == "dir" and entry.name != ".tmp"]
  if names.len() == 1 and bound(job, names[0]) and (job.resume ?? names[0]) == names[0] { names[0] } else { null }
}

# The ACP supervisor publishes the session it opened; only that exact identity is ever used.
proc acp_session(ran: process_table.Run, job: Job) -> Str? {
  let record = read(fp"{ran.output}.native.json") ?? { |_| return null }
  let id = records.text(record, "session_id") ?? ""
  let own = records.field(record, "nonce") == job.nonce and records.field(record, "supervisor_pid") == ran.pid and (job.resume ?? id) == id
  if own and bound(job, id) { id } else { null }
}

pure usage_of(raw: Any, inclusive: Any, source: Any) -> Any {
  var usage = if inclusive is Map[Any] { inclusive } else if raw is Map[Any] { raw } else { return raw }
  let named = source.require(Str) ?? ""
  usage["acp_usage"] = raw
  usage["usage_source"] = if named == "" { "receipt" } else { named }
  usage
}

pure shown(record: Map[Any], name: Str) -> Result[Str, Error] {
  return Ok("undefined") when name not in record
  let value = record[name]
  if value is Str { Ok(value) } else { json.encode(value) }
}

pure exhausted(receipt: Map[Any]) -> Str {
  let at = records.text(receipt, "quota_resets_at") ?? ""
  if RESET_TIME.matches(at) { f"{EXHAUSTED}; resets at {at}" } else { EXHAUSTED }
}

pure ended(state: Str, error: Any = null, text: Str = "", usage: Any = null) -> codex_run.Outcome {
  codex_run.Outcome(state:, text:, error:, usage:)
}

proc cli_outcome(ran: process_table.Run, job: Job, receipt: Map[Any]) -> Result[codex_run.Outcome, Error] {
  require(records.field(receipt, "schema") == 1 and records.field(receipt, "nonce") == job.nonce and records.field(receipt, "supervisor_pid") == ran.pid and
          records.field(receipt, "stderr") is Str, f"Invalid {label(job)} termination receipt")?
  let stdout = records.field(receipt, "stdout").require(Str)?
  let reason = records.field(receipt, "reason")
  return Ok(ended("cancelled")) when reason == "cancelled"
  return Ok(ended("timed_out")) when reason == "deadline"
  return Ok(ended("failed", error: exhausted(receipt))) when reason == "exhausted"
  if reason != "exit" or "signal" not in receipt or receipt["signal"] != null or records.field(receipt, "code") != 0 {
    return Ok(ended("failed", error: f"{shown(receipt, "reason")?}: {label(job)} exited {shown(receipt, "code")?} with signal {shown(receipt, "signal")?}"))
  }
  let result = json.decode(stdout)?.require(Map[Any])?
  for value in records.field(result, "tool_calls").require(List[Any]) ?? [] {
    let tool = records.text(records.object(value) ?? {}, "name") ?? ""
    return Ok(ended("failed", error: f"{label(job)} used the built-in tool {tool}; the run is not accepted")) when tool in UNGATED_TOOLS
  }
  let id = cli_session(job)
  let text = records.text(result, "final_output") ?? ""
  require(records.field(result, "exit_code") == 0 and records.field(result, "model") == job.target.model and id != null and
          records.field(result, "session_id") == id and text.trim() != "", f"{label(job)} result/native session mismatch or missing final response")?
  Ok(ended("succeeded", text:, usage: usage_of(records.field(result, "usage"), null, "receipt")))
}

proc acp_outcome(ran: process_table.Run, job: Job, receipt: Map[Any]) -> Result[codex_run.Outcome, Error] {
  let inclusive = records.field(receipt, "inclusive_usage")
  let source = records.field(receipt, "usage_source")
  let reason = records.text(receipt, "reason")
  let text = records.field(receipt, "final_text").require(Str)?
  require(records.field(receipt, "schema") == 2 and records.field(receipt, "transport") == "acp" and records.field(receipt, "nonce") == job.nonce and
          records.field(receipt, "supervisor_pid") == ran.pid and records.field(receipt, "stderr") is Str and reason != null and
          (inclusive == null or inclusive is Map[Any]) and ("usage_source" not in receipt or source in ["acp+events", "events", "receipt"]),
          f"Invalid {label(job)} ACP termination receipt")?
  require(records.field(receipt, "termination") == "verified", f"{label(job)} process tree termination unverified")?
  let id = acp_session(ran, job)
  let named = receipt.get("session_id")?
  require(named == null or (named is Str and (id == null or named == id)), f"{label(job)} ACP receipt names a different native session")?
  let usage = usage_of(records.field(receipt, "usage"), inclusive, source)
  let failure = match reason ?? "" {
    "end_turn" => {
      require(id != null, f"{label(job)} ACP completed without a bound native session")?
      return Ok(ended("succeeded", text:, usage:))
    }
    "step_limit" => { return Ok(ended("turn_limit", text:, usage:)) }
    "cancelled" => { return Ok(ended("cancelled", text:, usage:)) }
    "deadline" => { return Ok(ended("timed_out", text:, usage:)) }
    "exhausted" => exhausted(receipt)
    "permission" => f"{label(job)} requested interactive permission; the request was denied and the run stopped as blocked"
    "policy" => f"{label(job)} attempted the built-in tool {shown(receipt, "policy_violation")?}; the run was stopped by the policy detection stop"
    "pin_mismatch" => f"{label(job)} effective provider/model/effort differed from the admitted pins; stopped before prompting"
    "stream_error" => {
      let error = records.text(receipt, "stream_error") ?? ""
      require(error != "", "Invalid FX ACP termination receipt")?
      f"{label(job)} provider stream error: {error}"
    }
    "provider_stop" => {
      let stop = records.text(receipt, "provider_stop") ?? ""
      require(stop != "", f"Invalid {label(job)} ACP termination receipt")?
      if stop == "opencode-go subscription unavailable" { stop } else { f"{label(job)} {stop}" }
    }
    else => f"{reason ?? ""}: {label(job)} ACP run ended without completing (stop reason {shown(receipt, "stop_reason")?})"
  }
  Ok(ended("failed", error: failure, text:, usage:))
}

proc finished(ran: process_table.Run, target: session_record.Target) -> Result[codex_run.Outcome, Error] {
  let job = job_of(ran)?
  let receipt = read(fp"{ran.output}")?
  require(job.target == target, f"{label(job)} admitted pin mismatch")?
  if job.acp { acp_outcome(ran, job, receipt) } else { cli_outcome(ran, job, receipt) }
}

## The outcome of an FX run; a run whose records do not prove its end is unknown or interrupted.
export proc outcome(ran: process_table.Run, target: session_record.Target) -> codex_run.Outcome {
  return codex_run.Outcome(state: "running", text: null, error: null, usage: null) when process_table.alive(ran)
  finished(ran, target) ?? codex_run.Outcome(state: "unknown_or_interrupted", text: null, error: null, usage: null)
}

# Base64 for URLs, without padding.
pure url_base64(text: Str) -> Str {
  bytes.from_text(text).base64().replace("+", with: "-").replace("/", with: "_").replace("=", with: "")
}

## The token that continues the native session of a run admitted with TARGET, or null while no session is bound to the run.
export proc continuation(ran: process_table.Run, target: session_record.Target) -> Result[Str?, Error] {
  let job = job_of(ran)?
  require(job.target == target, f"{label(job)} admitted pin mismatch")?
  guard let id = (if job.acp { acp_session(ran, job) } else { cli_session(job) }) else { return Ok(null) }
  var token: Map[Any] = {
    cwd: job.cwd, fxHome: job.fx_home, id,
    selection: {provider: target.provider, model: target.model, effort: target.effort, runtimeVersion: target.runtime},
  }
  let job_record = read(fp"{ran.output}.job.json")?
  if let steps = records.integer(job_record, "maxSteps") { token["maxSteps"] = steps }
  let subscription_pin = records.field(job_record, "subscription")
  if subscription_pin != null { token["subscription"] = subscription_pin }
  Ok(f"{job.executor}:{target.runtime ?? ""}:{url_base64(json.encode(token)?)}")
}

proc child_ended(child: Child) -> Bool {
  return false when child.spawn != "started"
  let ran = session_record.run_of(child.run) ?? { |_| return false }
  let target = session_record.fx_target(child.selection) ?? { |_| return false }
  outcome(ran, target).state in TERMINAL
}

## The wall time and model steps an FX run was admitted with; null for a limit its record does not name.
export type Budget = {wall_ms: Int?, steps: Int?}

## The limits of an FX run.
export proc budget(ran: process_table.Run) -> Budget {
  let job = read(fp"{ran.output}.job.json") ?? {}
  Budget(wall_ms: records.integer(job, "wallMs"), steps: records.integer(job, "maxSteps"))
}

## Whether nothing of an FX run is left: its processes are gone, its record proves that, and so are its children.
export proc gone(ran: process_table.Run) -> Bool {
  return false when process_table.alive(ran) or (process_table.rows() |> any { |row| ran.output in row.command })
  let output = fp"{ran.output}"
  if output.exists() ?? true {
    let receipt = read(output) ?? { |_| return false }
    return false when records.integer(receipt, "schema") == 2 and records.field(receipt, "termination") != "verified"
  }
  quiescent(ran)
}

## Whether every child that the root owning a run ever spawned has a verified end; until then its worktree stays leased.
export proc quiescent(ran: process_table.Run) -> Bool {
  let job = job_of(ran) ?? { |_| return true }
  let ledger = match records.read(fp"{job.fx_home}/children-ledger.json") {
    Ok(value) => records.object(value) ?? {}
    Err(records.FileError.Missing {..}) => { return true }
    Err(_) => { return false }
  }
  let children = records.field(ledger, "children").require(List[Child]) ?? { |_| return false }
  records.field(ledger, "schema") == 1 and !(children |> any { |child| !child_ended(child) })
}
