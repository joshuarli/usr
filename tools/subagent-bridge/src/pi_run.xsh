##! Reads how a Pi worker's run stands, and the questions it is waiting on, from the records its host process keeps.

use json_record as records
use lane_git
use process_table
use process_tree
use session_record

error PiError = Invalid

## A question a Pi worker asked its parent and nobody has answered.
export type Question = {id: Str, reason: Str, body: Str, created_at: Str?, expires_at: Str?}
## The process fields of a Pi record that are usable on their own.
export type Host = {pid: Int?, output: Str?, errors: Str?, started_at: Str?}
## What a Pi record says about its session.
export type PiState = {state: Str, safe_fallback: Bool, text: Str?, error: Any, usage: Map[Any]}

## A Pi record that belongs to a worktree.
export type Owned = {lane: lane_git.Lane, record: Map[Any]}

## The state of a Pi record's session, and the result of a run that has ended.
export type Standing = {state: Str, result: Map[Any]?}
## What became of a steer to a running legacy Pi worker.
export type Receipt = {request_id: Str, accepted: Bool, answer: Map[Any]}

type Asked = {channel: Path, question: Question}

# The run a host admitted. The directory is empty when the record lacks one.
type Admitted = {id: Str, directory: Str}

const PI_ID = rx"^ses_[a-zA-Z0-9_-]+$"
const RECORD_ID = rx"^ses_[a-f0-9]{32}$"
const RECORD_NAME = rx"^ses_[a-f0-9]{32}\.pi\.json$"
const SEGMENT = rx"^[A-Za-z0-9._-]+$"
const UNSAFE = rx"[^A-Za-z0-9._-]+"
const OUTER_DASHES = rx"^-+|-+$"
const TEXT_LIMIT = 5000
const MESSAGE_LIMIT = 65536
const REASONS = ["need_decision", "interview_request", "progress_update"]

pure refuse(condition: Bool, message: Str) -> Result[Unit, Error] {
  if condition { Err(PiError.Invalid(message)) } else { Ok() }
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
  refuse(state not in ["succeeded", "failed", "cancelled", "timed_out", "unknown_or_interrupted"], "Invalid Pi result state")?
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

## Reads the record of a Pi session, refusing one that belongs to another worktree or model.
export proc owned(cwd: Str, id: Str, target: session_record.Target) -> Result[Owned, Error] {
  refuse(records.units(id) > 128, "session_id must be nonempty and at most 128 characters")?
  refuse(!PI_ID.matches(id), "Invalid Pi session ID")?
  let lane = lane_git.worker_lane(cwd)?
  refuse(!RECORD_ID.matches(id), "Invalid Pi session ID")?
  let record = records.read(lane.state_directory / f"{id}.pi.json")?.require(Map[Any])?
  refuse(records.field(record, "id") != id or records.field(record, "cwd") != lane.worktree, "Pi worker session/worktree mismatch")?
  let model = records.field(record, "model").require(Map[Any])?
  let same = records.field(model, "id") == target.model and records.field(model, "providerID") == target.provider and records.field(model, "variant") == target.effort
  if session_record.direct(target) {
    refuse(records.field(model, "credentialClass") != session_record.DIRECT_CREDENTIAL, "Direct API credential class mismatch")?
    let scout = session_record.pi_model(target) == session_record.direct_api_model("scout")
    refuse(records.field(record, "readOnly") != scout, "Direct API scope mismatch")?
  }
  refuse(!same, "Session ownership, worktree, or model mismatch; refusing to act")?
  Ok(Owned(lane:, record:))
}

## The state of a Pi record's session, with the result of a run that has ended.
export proc standing(record: Map[Any]) -> Standing {
  return Standing(state: "blocked_transition", result: null) when records.field(record, "admitting") == true
  return Standing(state: "blocked_admission", result: null) when records.field(record, "run") == null
  let ran = records.object(record["run"]) ?? {}
  return Standing(state: "running", result: null) when alive(ran)
  let result = result_of(ran) ?? { |_| return Standing(state: "unknown_or_interrupted", result: null) }
  Standing(state: records.text(result, "state") ?? "", result:)
}

## How a Pi session stands, refusing a record that belongs to another worktree or model.
export proc status(cwd: Str, id: Str, target: session_record.Target, damaged: Str?) -> Result[PiState, Error] {
  let found = owned(cwd, id, target)?
  refuse(damaged != null, damaged ?? "")?
  let stands = standing(found.record)
  guard let result = stands.result else { return Ok(PiState(state: stands.state, safe_fallback: false, text: null, error: null, usage: costs_of(null))) }
  let text = records.field(result, "text").require(Str?)?
  let safe_fallback = records.field(result, "dispatched") == false or records.field(result, "firstRequestRejected") == true
  Ok(PiState(state: stands.state, safe_fallback:, text: if (text ?? "") == "" { null } else { records.tail(text ?? "", TEXT_LIMIT) },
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

# pi-subagents keeps the channels beside the runs. Without a recorded run directory this must follow its rules for finding them.
proc channels(directory: Str) -> Result[Path, Error] {
  let runs = fp"{directory}".parent()
  return Ok(runs.parent() / "supervisor-channels") when directory.starts_with("/") and runs.basename() == "async-subagent-runs"
  let configured = (env.get_or("PI_SUBAGENTS_TEMP_ROOT", "")?).trim()
  let root = if configured != "" {
    path.absolute(fp"{configured}")?.normalize()
  } else {
    let base = (env.get_or("TMPDIR", "")?).trim()
    fp"{if base == "" { "/tmp" } else { base }}" / f"pi-subagents-uid-{unix.id()?.uid}"
  }
  Ok(root / "supervisor-channels")
}

proc admitted_run(host: Host) -> Admitted? {
  let output = host.output ?? ""
  return null when output == ""
  let admission = if output.ends_with(".result.json") { f"{output[..-12]}.admission.json" } else { output }
  for name in [admission, output] {
    let record = records.object(records.read(fp"{name}") ?? null) ?? {}
    let id = records.text(record, "runId") ?? ""
    return Admitted(id:, directory: records.text(record, "asyncDir") ?? "") when SEGMENT.matches(id)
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

proc unanswered(host: Host, now: Int) -> Result[List[Asked], Error] {
  let ran = admitted_run(host)
  return Ok([]) when ran == null
  let prefix = f"{safe_name(ran.id)}-"
  var found: List[Asked] = []
  for channel in fs.children(channels(ran.directory)?) ?? { |_| return Ok([]) } {
    continue when channel.kind != "dir" or !channel.name.starts_with(prefix)
    for entry in fs.children(channel.path / "requests") ?? { |_| continue } {
      continue when !entry.name.ends_with(".json")
      let asked = question(channel.path, entry.name[..-5], now)?
      if asked != null { found += [Asked(channel: channel.path, question: asked)] }
    }
  }
  Ok(found)
}

## The unanswered questions of a Pi session, oldest first.
export proc questions(host: Host, now: Int) -> Result[List[Question], Error] {
  let found = [asked.question for asked in unanswered(host, now)?]
  Ok(found |> sort-by { |asked| f"{asked.created_at ?? ""} {asked.id}" })
}

## Answers a question of a Pi session and returns when it did.
export proc answer(host: Host, id: Str, message: Str, now: Int) -> Result[Str, Error] {
  refuse(message.trim() == "" or message.byte_len() > MESSAGE_LIMIT, "Reply must be non-empty and at most 64 KiB")?
  let answered_at = records.iso(now)?
  for asked in unanswered(host, now)? {
    continue when asked.question.id != id
    lane_git.make_private(asked.channel, p"replies")?
    with replies = fs.open_root(asked.channel / "replies")? {
      replies.write_atomic(fp"{id}.json".require()?, json.encode({type: "subagent.supervisor.reply", requestId: id, message, repliedAt: answered_at})?, mode: 0o600)?
    }
    return Ok(answered_at)
  }
  Err(PiError.Invalid(f"No pending question for this session: {id}"))
}

## Refuses any new Pi worker: the Pi runtime and its SDK host are retired, so only workers started before retirement remain controllable.
export pure retired() -> Error {
  PiError.Invalid("Pi workers are retired")
}

proc save_record(directory: Path, record: Map[Any]) -> Result[Unit, Error] {
  let id = records.text(record, "id") ?? ""
  with root = fs.open_root(directory)? {
    root.write_atomic(fp"{id}.pi.json".require()?, json.encode(record)? + "\n", mode: 0o600)
  }
}

pure receipt_in(written: Str, request_id: Str) -> Map[Any]? {
  for line in written.split("\n") {
    let entry = records.object(json.decode(line) ?? null) ?? {}
    return entry when records.field(entry, "id") == request_id
  }
  null
}

## Whether a legacy Pi session's worker took a steer that did not answer in time: true or false once it has said so, or null.
export proc steer_receipt(directory: Path, id: Str, request_id: Str) -> Bool? {
  let record = records.object(records.read(directory / f"{id}.pi.json") ?? null) ?? {}
  let receipts = records.text(records.object(records.field(record, "run")) ?? {}, "receipts") ?? ""
  return null when receipts == ""
  let found = receipt_in(records.read_file(fp"{receipts}") ?? "", request_id)
  if found == null { null } else { records.field(found, "ok") == true }
}

## Passes a note to a running legacy Pi session's worker and waits a moment, at most until the epoch time DEADLINE_MS, for its answer.
export proc steer(cwd: Str, id: Str, target: session_record.Target, note: Str, deadline_ms: Int) -> Result[Receipt, Error] {
  let found = owned(cwd, id, target)?
  let ran = records.object(records.field(found.record, "run")) ?? {}
  let control = records.text(ran, "control") ?? ""
  let receipts = records.text(ran, "receipts") ?? ""
  if control == "" or receipts == "" { return Err(PiError.Invalid("Pi worker has no steering channel")) }
  if standing(found.record).state != "running" { return Err(PiError.Invalid("Pi worker is not running; use worker_resume for a finished session")) }
  let request_id = records.uuid()?
  records.append(fp"{control}", {id: request_id, message: f"PARENT STEERING (same scope and write boundaries):\n{note}"})?
  let own = time.now() + 5000
  let deadline = if deadline_ms < own { deadline_ms } else { own }
  while time.now() < deadline {
    let answer = receipt_in(records.read_file(fp"{receipts}") ?? "", request_id)
    if answer != null {
      if records.field(answer, "ok") != true {
        return Err(PiError.Invalid(f"pi-subagents RPC rejected steer: {records.text(answer, "error") ?? "unknown error"}"))
      }
      return Ok(Receipt(request_id:, accepted: true, answer: records.object(records.field(answer, "data")) ?? {}))
    }
    time.sleep(100ms)?
  }
  Ok(Receipt(request_id:, accepted: false, answer: {delivery_status: "pending"}))
}

pure with_survivors(record: Map[Any], tree: process_tree.Tree?) -> Map[Any] {
  let ran = records.object(records.field(record, "run")) ?? {}
  let root = records.integer(ran, "pid") ?? 0
  let others = if tree == null { [] } else { [member for {value: member} in tree.members if member.pid != root] }
  var saved = record
  saved["run"] = if others == [] { ran.remove("tree") } else { ran.set("tree", others) }
  saved
}

pure members_of(ran: Map[Any]) -> List[process_tree.Member] {
  var found: List[process_tree.Member] = []
  for value in records.field(ran, "tree").require(List[Any]) ?? [] {
    let entry = records.object(value) ?? {}
    let pid = records.integer(entry, "pid") ?? 0
    let proc_start = records.text(entry, "proc_start") ?? ""
    if pid > 0 and proc_start != "" { found += [process_tree.Member(pid:, proc_start:, ppid: records.integer(entry, "ppid"), pgid: records.integer(entry, "pgid"))] }
  }
  found
}

## Ends a legacy Pi session's worker and every process it started; false unless all of them are known to have ended. Those that remain stay recorded, so that the session counts as running while one of them can still edit the worktree.
export proc cancel(cwd: Str, id: Str, target: session_record.Target) -> Result[Bool, Error] {
  let found = owned(cwd, id, target)?
  let directory = found.lane.state_directory
  guard let ran = records.object(records.field(found.record, "run")) else { return Ok(false) }
  let tree = process_tree.find(records.integer(ran, "pid") ?? 0, records.text(ran, "proc_start"), members_of(ran))
  return Ok(false) when tree == null
  let noted = save_record(directory, with_survivors(found.record, tree))
  let ended = process_tree.end(tree)
  let updated = save_record(directory, with_survivors(found.record, if ended.gone { null } else { ended.tree }))
  if !ended.gone and noted is Err(_) { updated? }
  Ok(ended.gone)
}

## Whether a legacy Pi worker in a worktree runs, or may run because its start was cut off before it was recorded.
export proc may_be_live(directory: Path, worktree: Str) -> Result[Bool, Error] {
  for entry in fs.children(directory)? {
    continue when !RECORD_NAME.matches(entry.name)
    let record = records.read(entry.path)?.require(Map[Any])?
    continue when records.field(record, "cwd") != worktree
    return Ok(true) when standing(record).state in ["running", "blocked_transition"]
  }
  Ok(false)
}
