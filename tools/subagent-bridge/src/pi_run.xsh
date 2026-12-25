##! Reads how a Pi worker's run stands, and the questions it is waiting on, from the records its host process keeps.

use json_record as records
use lane_git
use process_table
use session_record

error PiError = Invalid

## A question a Pi worker asked its parent and nobody has answered.
export type Question = {id: Str, reason: Str, body: Str, created_at: Str?, expires_at: Str?}
## The process fields of a Pi record that are usable on their own.
export type Host = {pid: Int?, output: Str?, errors: Str?, started_at: Str?}
## What a Pi record says about its session.
export type PiState = {state: Str, text: Str?, error: Any, usage: Map[Any]}

type Lane = {worktree: Str, state_directory: Path}

const PI_ID = rx"^ses_[a-zA-Z0-9_-]+$"
const RECORD_ID = rx"^ses_[a-f0-9]{32}$"
const RECORD_NAME = rx"^ses_[a-f0-9]{32}\.pi\.json$"
const SEGMENT = rx"^[A-Za-z0-9._-]+$"
const UNSAFE = rx"[^A-Za-z0-9._-]+"
const OUTER_DASHES = rx"^-+|-+$"
const TEXT_LIMIT = 5000
const REASONS = ["need_decision", "interview_request", "progress_update"]

pure refuse(condition: Bool, message: Str) -> Result[Unit, Error] {
  if condition { Err(PiError.Invalid(message)) } else { Ok() }
}

# A Pi worker runs only in a linked worktree directly under <repo>/.work/wt.
proc lane_of(cwd: Str) -> Result[Lane, Error] {
  refuse(cwd.trim() == "" or records.units(cwd) > 4096, "cwd must be nonempty and at most 4096 characters")?
  let input = path.absolute(fp"{cwd}")?.normalize()
  let missing = PiError.Invalid(f"not a Git worktree: {input}")
  let real = input.resolve() ?? { |_| return Err(missing) }
  let answers = lane_git.read(real, ["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir", "--git-dir"]) ?? { |_| return Err(missing) }
  let places = [fp"{line}".resolve()? for line in answers.split("\n")]
  refuse(places.len() != 3, missing.message)?
  let common = places[1]
  refuse(real != places[0], "cwd must be the worktree root, not a subdirectory")?
  refuse(common == places[2], "Refusing the primary worktree")?
  refuse(real.parent() != common.parent() / ".work" / "wt", "Worker worktrees must be immediate children of <repo>/.work/wt/")?
  Ok(Lane(worktree: real.display(), state_directory: common.parent() / ".work" / "worker-bridge"))
}

## The first damaged Pi record of a state directory. A Pi session's liveness is settled against all of them, so one hides the state of every other.
export proc damage(state_directory: Path) -> Str? {
  for entry in fs.children(state_directory) ?? { |_| return null } {
    continue when !RECORD_NAME.matches(entry.name)
    match records.read(entry.path) {
      Ok(null) => { return f"{entry.name} holds no Pi record" }
      Ok(_) => ()
      Err(failure) => { return failure.message }
    }
  }
  null
}

proc survivor(value: Any) -> Bool {
  let process = records.object(value) ?? {}
  let pid = records.integer(process, "pid") ?? 0
  let started = records.text(process, "proc_start") ?? ""
  pid > 0 and started != "" and process_table.may_match(pid, started) and process_table.exists(pid)
}

# Cancellation records the processes that outlived it, and any of them can still edit the worktree.
proc alive(ran: Map[Any]) -> Bool {
  let pid = records.field(ran, "pid").require(Int) ?? { |_| return false }
  let started = records.text(ran, "proc_start") ?? ""
  return true when pid <= 0
  return true when (started == "" or process_table.may_match(pid, started)) and process_table.exists(pid)
  for value in records.field(ran, "tree").require(List[Any]) ?? [] { return true when survivor(value) }
  false
}

proc result_of(ran: Map[Any]) -> Result[Map[Any], Error] {
  let result = records.read(fp"{records.text(ran, "output") ?? ""}")?.require(Map[Any])?
  let state = records.text(result, "state") ?? ""
  refuse(state not in ["succeeded", "failed", "cancelled", "timed_out"], "Invalid Pi result state")?
  let named = (records.text(result, "runId") ?? "").trim() != "" and (records.text(result, "sessionFile") ?? "").trim() != ""
  refuse(state == "succeeded" and !named, "Pi success has no owned native identity")?
  Ok(result)
}

pure costs_of(tokens: Any) -> Map[Any] {
  let usage = records.object(tokens) ?? {}
  let cost = records.field(usage, "cost")
  let detail = records.object(cost) ?? {}
  let amount = if cost is Map[Any] { records.field(detail, "total") } else { cost }
  let usd: Any = if amount is Int or amount is Float { amount } else { null }
  let reported = records.field(usage, "totalFromProvider") == true or records.field(detail, "totalFromProvider") == true
  {tokens: tokens, cost_reported_usd: if reported { usd } else { null }, cost_estimated_usd: if reported { null } else { usd }}
}

pure without_result(state: Str) -> PiState {
  PiState(state:, text: null, error: null, usage: costs_of(null))
}

## The state of a Pi session, refusing a record that belongs to another worktree or model.
export proc status(cwd: Str, id: Str, target: session_record.Target, damaged: Str?) -> Result[PiState, Error] {
  refuse(records.units(id) > 128, "session_id must be nonempty and at most 128 characters")?
  refuse(!PI_ID.matches(id), "Invalid Pi session ID")?
  let lane = lane_of(cwd)?
  refuse(!RECORD_ID.matches(id), "Invalid Pi session ID")?
  let record = records.read(lane.state_directory / f"{id}.pi.json")?.require(Map[Any])?
  refuse(records.field(record, "id") != id or records.field(record, "cwd") != lane.worktree, "Pi worker session/worktree mismatch")?
  let model = records.field(record, "model").require(Map[Any])?
  let same = records.field(model, "id") == target.model and records.field(model, "providerID") == target.provider and records.field(model, "variant") == target.effort
  refuse(!same, "Session ownership, worktree, or model mismatch; refusing to act")?
  refuse(damaged != null, damaged ?? "")?
  return Ok(without_result("blocked_transition")) when records.field(record, "admitting") == true
  return Ok(without_result("blocked_admission")) when records.field(record, "run") == null
  let ran = records.object(record["run"]) ?? {}
  return Ok(without_result("running")) when alive(ran)
  let result = result_of(ran) ?? { |_| return Ok(without_result("unknown_or_interrupted")) }
  let text = records.field(result, "text").require(Str?)?
  Ok(PiState(state: records.text(result, "state") ?? "", text: if (text ?? "") == "" { null } else { records.tail(text ?? "", TEXT_LIMIT) },
             error: records.field(result, "error"), usage: costs_of(records.field(result, "usage"))))
}

## The process fields of a Pi record, or null when it has none.
export proc host(state_directory: Path, id: Str) -> Host? {
  let record = records.object(records.read(state_directory / f"{id}.pi.json") ?? null) ?? {}
  let ran = records.object(records.field(record, "run"))
  return null when ran == null
  Host(pid: records.integer(ran, "pid"), output: records.text(ran, "output"), errors: records.text(ran, "errors"), started_at: records.text(ran, "started_at"))
}

pure safe_name(name: Str) -> Str {
  let cleaned = OUTER_DASHES.replace(UNSAFE.replace(name.trim(), with: "-"), with: "")
  if cleaned == "" { "unknown" } else { cleaned }
}

# pi-subagents resolves the same directory, so this must follow its rules.
proc channels() -> Result[Path, Error] {
  let configured = (env.get_or("PI_SUBAGENTS_TEMP_ROOT", "")?).trim()
  let root = if configured != "" {
    path.absolute(fp"{configured}")?.normalize()
  } else {
    let base = (env.get_or("TMPDIR", "")?).trim()
    fp"{if base == "" { "/tmp" } else { base }}" / f"pi-subagents-uid-{unix.id()?.uid}"
  }
  Ok(root / "supervisor-channels")
}

proc run_id(host: Host) -> Str? {
  let output = host.output ?? ""
  return null when output == ""
  let admission = if output.ends_with(".result.json") { f"{output[..-12]}.admission.json" } else { output }
  for name in [admission, output] {
    let record = records.object(records.read(fp"{name}") ?? null) ?? {}
    let id = records.text(record, "runId") ?? ""
    return id when SEGMENT.matches(id)
  }
  null
}

pure milliseconds(value: Any) -> Int? {
  let fraction = value.require(Float) ?? { |_| return value.require(Int) ?? null }
  fraction.floor() ?? null
}

proc question(channel: Path, id: Str, now: Int) -> Result[Question?, Error] {
  return Ok(null) when !SEGMENT.matches(id) or (channel / "replies" / f"{id}.json").exists()?
  let request = records.object(records.read(channel / "requests" / f"{id}.json") ?? null) ?? {}
  let reason = records.text(request, "reason") ?? ""
  let expires = milliseconds(records.field(request, "expiresAt"))
  let created = milliseconds(records.field(request, "createdAt"))
  let asked = records.field(request, "type") == "subagent.supervisor.request" and records.field(request, "id") == id and reason in REASONS and
              records.field(request, "expectsReply") != false
  let body = records.text(request, "message")
  return Ok(null) when !asked or body == null or (expires != null and expires <= now)
  Ok(Question(id:, reason:, body:, created_at: if created == null { null } else { records.iso(created)? },
              expires_at: if expires == null { null } else { records.iso(expires)? }))
}

## The unanswered questions of a Pi session, oldest first.
export proc questions(host: Host, now: Int) -> Result[List[Question], Error] {
  let id = run_id(host)
  return Ok([]) when id == null
  let prefix = f"{safe_name(id)}-"
  var found: List[Question] = []
  for channel in fs.children(channels()?) ?? { |_| return Ok([]) } {
    continue when channel.kind != "dir" or !channel.name.starts_with(prefix)
    for entry in fs.children(channel.path / "requests") ?? { |_| continue } {
      continue when !entry.name.ends_with(".json")
      let asked = question(channel.path, entry.name[..-5], now)?
      if asked != null { found += [asked] }
    }
  }
  Ok(found |> sort-by { |asked| f"{asked.created_at ?? ""} {asked.id}" })
}
