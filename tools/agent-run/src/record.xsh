##! Read, write, and format run.json records for agent-run.

use evidence
use sync_json_text

## Record decode and validation errors.
export error RecordError = Invalid | Failed

## Requested model and optional reasoning effort.
export type Requested = {model: Str, effort: Str?}

## Remote host run directory and tmux session metadata.
export type RemoteInfo = {run_dir: Str, tmux_session: Str}

## Harness-specific thread, conversation, or session identifiers.
export type Ids = {thread_id: Str?, conversation_id: Str?, session_id: Str?}

## A capacity slot request: the pool spec, and once reserved the slot id and the build lock the lane takes for its own work.
export type Slot = {pool: Str, id: Str?, lock: Str?}

## A fleet claim held for a run, released during accept when fleet is on PATH.
export type Claim = {target: Str, name: Str}

## One pull request check observed during accept.
export type AcceptCheck = {name: Str, status: Str, conclusion: Str?, ignored: Bool}

## The worktree retirement result recorded by accept.
export type AcceptRetire = {status: Str, detail: Str?}

## The closeout outcome recorded in run.json after a successful merge.
export type AcceptRecord = {
  pr: Str,
  merge_sha: Str,
  url: Str?,
  checks: List[AcceptCheck],
  retire: AcceptRetire,
  claim: Str?,
}

## End-of-turn guard settings: the auto-continue ceiling and how many continue turns have run.
export type TurnGuard = {auto_continue_max: Int, continues: Int}

## Process transport state, exit code, and terminal event.
export type Transport = {state: Str, exit_code: Int?, terminal_event: Str?}

## Execution classification, resumability, and optional note.
export type Execution = {status: Str, detail: Str?, resumable: Bool, note: Str?}

## Layered completion state: transport, execution, and parent-owned accepted (always null).
export type Completion = {transport: Transport, execution: Execution, accepted: Bool?}

## Paths to run artifacts inside the run directory.
export type Artifacts = {brief: Str, events: Str, stderr: Str, last_message: Str}

## Durable run.json record persisted in the run directory.
export type RunRecord = {
  schema_version: Int,
  harness: Str,
  tier: Str?,
  requested: Requested,
  profile: Str?,
  cwd: Str,
  host: Str?,
  remote: RemoteInfo?,
  ids: Ids,
  model_evidence: evidence.ModelEvidence,
  completion: Completion,
  artifacts: Artifacts,
  turns: Int,
  slot: Slot?,
  turn_guard: TurnGuard?,
  only_mcp: Str?,
  claim: Claim?,
  accept: AcceptRecord?,
}

## State of a lane's effort evidence: "resolved" when observed, "unverified" when only requested or never reported, "not-applicable" for agy.
export pure effort_status(harness: Str, resolved_effort: Str?) -> Str {
  if harness == "agy" { return "not-applicable" }
  if resolved_effort != null { "resolved" } else { "unverified" }
}

proc json_str(value: Str?) -> Result[Str, Error] {
  if let text = value { json.encode(text) } else { Ok("null") }
}

proc json_int(value: Int?) -> Str {
  if let number = value { f"{number}" } else { "null" }
}

proc json_bool(value: Bool) -> Str {
  if value { "true" } else { "false" }
}

proc encode_claim(value: Claim?) -> Result[Str, Error] {
  if let held = value {
    return Ok("{\"target\":" + json.encode(held.target)? + ",\"name\":" + json.encode(held.name)? + "}")
  }
  Ok("null")
}

proc encode_accept(value: AcceptRecord?) -> Result[Str, Error] {
  if let done = value {
    let checks = json.encode(done.checks)?
    return Ok("{\"pr\":" + json.encode(done.pr)? +
      ",\"merge_sha\":" + json.encode(done.merge_sha)? +
      ",\"url\":" + json_str(done.url)? +
      ",\"checks\":" + checks +
      ",\"retire\":{\"status\":" + json.encode(done.retire.status)? +
      ",\"detail\":" + json_str(done.retire.detail)? + "}" +
      ",\"claim\":" + json_str(done.claim)? + "}")
  }
  Ok("null")
}

## Encode a RunRecord as formatted JSON in stable key order.
export proc encode_json(rec: RunRecord) -> Result[Str, Error] {
  let remote_json = if let info = rec.remote {
    "{\"run_dir\":" + json.encode(info.run_dir)? + ",\"tmux_session\":" + json.encode(info.tmux_session)? + "}"
  } else {
    "null"
  }
  let slot_json = if let held = rec.slot {
    "{\"pool\":" + json.encode(held.pool)? + ",\"id\":" + json_str(held.id)? + ",\"lock\":" + json_str(held.lock)? + "}"
  } else {
    "null"
  }
  let guard_json = if let setting = rec.turn_guard {
    "{\"auto_continue_max\":" + f"{setting.auto_continue_max}" + ",\"continues\":" + f"{setting.continues}" + "}"
  } else {
    "null"
  }
  let raw = "{" +
    "\"schema_version\":" + f"{rec.schema_version}" +
    ",\"harness\":" + json.encode(rec.harness)? +
    ",\"tier\":" + json_str(rec.tier)? +
    ",\"requested\":{\"model\":" + json.encode(rec.requested.model)? + ",\"effort\":" + json_str(rec.requested.effort)? + "}" +
    ",\"profile\":" + json_str(rec.profile)? +
    ",\"cwd\":" + json.encode(rec.cwd)? +
    ",\"host\":" + json_str(rec.host)? +
    ",\"remote\":" + remote_json +
    ",\"ids\":{\"thread_id\":" + json_str(rec.ids.thread_id)? + ",\"conversation_id\":" + json_str(rec.ids.conversation_id)? + ",\"session_id\":" + json_str(rec.ids.session_id)? + "}" +
    ",\"model_evidence\":{\"level\":" + json.encode(rec.model_evidence.level)? +
      ",\"requested\":" + json.encode(rec.model_evidence.requested)? +
      ",\"resolved\":" + json_str(rec.model_evidence.resolved)? +
      ",\"resolved_effort\":" + json_str(rec.model_evidence.resolved_effort)? +
      ",\"source\":" + json_str(rec.model_evidence.source)? +
      ",\"effort_status\":" + json.encode(effort_status(rec.harness, rec.model_evidence.resolved_effort))? + "}" +
    ",\"completion\":{\"transport\":{\"state\":" + json.encode(rec.completion.transport.state)? +
      ",\"exit_code\":" + json_int(rec.completion.transport.exit_code) +
      ",\"terminal_event\":" + json_str(rec.completion.transport.terminal_event)? + "}" +
      ",\"execution\":{\"status\":" + json.encode(rec.completion.execution.status)? +
      ",\"detail\":" + json_str(rec.completion.execution.detail)? +
      ",\"resumable\":" + json_bool(rec.completion.execution.resumable) +
      ",\"note\":" + json_str(rec.completion.execution.note)? + "}" +
      ",\"accepted\":null}" +
    ",\"artifacts\":{\"brief\":" + json.encode(rec.artifacts.brief)? +
      ",\"events\":" + json.encode(rec.artifacts.events)? +
      ",\"stderr\":" + json.encode(rec.artifacts.stderr)? +
      ",\"last_message\":" + json.encode(rec.artifacts.last_message)? + "}" +
    ",\"turns\":" + f"{rec.turns}" +
    ",\"slot\":" + slot_json +
    ",\"turn_guard\":" + guard_json +
    ",\"only_mcp\":" + json_str(rec.only_mcp)? +
    ",\"claim\":" + encode_claim(rec.claim)? +
    ",\"accept\":" + encode_accept(rec.accept)? +
    "}"
  let tokens = sync_json_text.tokens(raw)?
  Ok(sync_json_text.render(tokens, false)? + "\n")
}

## Atomically write run.json inside run_dir.
export proc save(run_dir: Path, rec: RunRecord) -> Result[Unit, Error] {
  let text = encode_json(rec)?
  let root = fs.open_root(run_dir)?
  match root.write_atomic(Path("run.json").require(RelPath)?, text, mode: 420) {
    Ok(_) => Ok()
    Err(failure) => Err(RecordError.Failed(f"cannot write {run_dir}/run.json: {failure.message}"))
  }
}

proc req_map(table: Map[Any], key: Str) -> Result[Map[Any], Error] {
  match table.get(key) {
    Ok(value) => match value.require(Map[Any]) {
      Ok(found) => Ok(found)
      Err(_) => Err(RecordError.Invalid(f"run.json: {key} must be an object"))
    }
    Err(_) => Err(RecordError.Invalid(f"run.json: missing key {key}"))
  }
}

proc opt_map(table: Map[Any], key: Str) -> Result[Map[Any]?, Error] {
  match table.get(key) {
    Ok(value) => {
      if value == null { return Ok(null) }
      match value.require(Map[Any]) {
        Ok(found) => Ok(found)
        Err(_) => Err(RecordError.Invalid(f"run.json: {key} must be an object or null"))
      }
    }
    Err(_) => Ok(null)
  }
}

proc req_str(table: Map[Any], key: Str) -> Result[Str, Error] {
  match table.get(key) {
    Ok(value) => match value.require(Str) {
      Ok(found) => Ok(found)
      Err(_) => Err(RecordError.Invalid(f"run.json: {key} must be a string"))
    }
    Err(_) => Err(RecordError.Invalid(f"run.json: missing key {key}"))
  }
}

proc opt_str(table: Map[Any], key: Str) -> Result[Str?, Error] {
  match table.get(key) {
    Ok(value) => {
      if value == null { return Ok(null) }
      match value.require(Str) {
        Ok(found) => Ok(found)
        Err(_) => Err(RecordError.Invalid(f"run.json: {key} must be a string or null"))
      }
    }
    Err(_) => Ok(null)
  }
}

proc req_int(table: Map[Any], key: Str) -> Result[Int, Error] {
  match table.get(key) {
    Ok(value) => match value.require(Int) {
      Ok(found) => Ok(found)
      Err(_) => Err(RecordError.Invalid(f"run.json: {key} must be an integer"))
    }
    Err(_) => Err(RecordError.Invalid(f"run.json: missing key {key}"))
  }
}

proc opt_int(table: Map[Any], key: Str) -> Result[Int?, Error] {
  match table.get(key) {
    Ok(value) => {
      if value == null { return Ok(null) }
      match value.require(Int) {
        Ok(found) => Ok(found)
        Err(_) => Err(RecordError.Invalid(f"run.json: {key} must be an integer or null"))
      }
    }
    Err(_) => Ok(null)
  }
}

proc req_bool(table: Map[Any], key: Str) -> Result[Bool, Error] {
  match table.get(key) {
    Ok(value) => match value.require(Bool) {
      Ok(found) => Ok(found)
      Err(_) => Err(RecordError.Invalid(f"run.json: {key} must be a boolean"))
    }
    Err(_) => Err(RecordError.Invalid(f"run.json: missing key {key}"))
  }
}

proc load_checks(value: Any) -> Result[List[AcceptCheck], Error] {
  let items = match value.require(List[Any]) {
    Ok(found) => found
    Err(_) => { return Err(RecordError.Invalid("run.json: accept.checks must be a list")) }
  }
  var out: List[AcceptCheck] = []
  for item in items {
    let table = match item.require(Map[Any]) {
      Ok(found) => found
      Err(_) => { return Err(RecordError.Invalid("run.json: accept.checks entries must be objects")) }
    }
    out = out.push(AcceptCheck(
      name: req_str(table, "name")?,
      status: req_str(table, "status")?,
      conclusion: opt_str(table, "conclusion")?,
      ignored: req_bool(table, "ignored")?,
    ))
  }
  Ok(out)
}

## Read and validate run.json from run_dir.
export proc load(run_dir: Path) -> Result[RunRecord, Error] {
  let location = fp"{run_dir}/run.json"
  let text = match location.read_text() {
    Ok(content) => content
    Err(failure) => { return Err(RecordError.Invalid(f"cannot read {location.display()}: {failure.message}")) }
  }
  let decoded = match json.decode(text) {
    Ok(value) => match value.require(Map[Any]) {
      Ok(table) => table
      Err(_) => { return Err(RecordError.Invalid(f"{location.display()} must be a JSON object")) }
    }
    Err(failure) => { return Err(RecordError.Invalid(f"invalid JSON in {location.display()}: {failure.message}")) }
  }
  let requested = req_map(decoded, "requested")?
  let ids = req_map(decoded, "ids")?
  let ev = req_map(decoded, "model_evidence")?
  let completion = req_map(decoded, "completion")?
  let transport = req_map(completion, "transport")?
  let execution = req_map(completion, "execution")?
  let artifacts = req_map(decoded, "artifacts")?
  let remote_raw = opt_map(decoded, "remote")?
  let remote = if let info = remote_raw {
    RemoteInfo(run_dir: req_str(info, "run_dir")?, tmux_session: req_str(info, "tmux_session")?)
  } else {
    null
  }
  let slot_raw = opt_map(decoded, "slot")?
  let slot = if let held = slot_raw {
    Slot(pool: req_str(held, "pool")?, id: opt_str(held, "id")?, lock: opt_str(held, "lock")?)
  } else {
    null
  }
  let guard_raw = opt_map(decoded, "turn_guard")?
  let turn_guard = if let setting = guard_raw {
    TurnGuard(auto_continue_max: req_int(setting, "auto_continue_max")?, continues: req_int(setting, "continues")?)
  } else {
    null
  }
  let claim_raw = opt_map(decoded, "claim")?
  let claim = if let held = claim_raw {
    Claim(target: req_str(held, "target")?, name: req_str(held, "name")?)
  } else {
    null
  }
  let accept_raw = opt_map(decoded, "accept")?
  let accept_rec = if let done = accept_raw {
    let retire_raw = req_map(done, "retire")?
    let checks_raw = match done.get("checks") {
      Ok(value) => value
      Err(_) => { return Err(RecordError.Invalid("run.json: accept.checks must be a list")) }
    }
    AcceptRecord(
      pr: req_str(done, "pr")?,
      merge_sha: req_str(done, "merge_sha")?,
      url: opt_str(done, "url")?,
      checks: load_checks(checks_raw)?,
      retire: AcceptRetire(status: req_str(retire_raw, "status")?, detail: opt_str(retire_raw, "detail")?),
      claim: opt_str(done, "claim")?,
    )
  } else {
    null
  }
  Ok(RunRecord(
    schema_version: req_int(decoded, "schema_version")?,
    harness: req_str(decoded, "harness")?,
    tier: opt_str(decoded, "tier")?,
    requested: Requested(model: req_str(requested, "model")?, effort: opt_str(requested, "effort")?),
    profile: opt_str(decoded, "profile")?,
    cwd: req_str(decoded, "cwd")?,
    host: opt_str(decoded, "host")?,
    remote: remote,
    ids: Ids(thread_id: opt_str(ids, "thread_id")?, conversation_id: opt_str(ids, "conversation_id")?, session_id: opt_str(ids, "session_id")?),
    model_evidence: evidence.ModelEvidence(
      level: req_str(ev, "level")?,
      requested: req_str(ev, "requested")?,
      resolved: opt_str(ev, "resolved")?,
      resolved_effort: opt_str(ev, "resolved_effort")?,
      source: opt_str(ev, "source")?,
    ),
    completion: Completion(
      transport: Transport(
        state: req_str(transport, "state")?,
        exit_code: opt_int(transport, "exit_code")?,
        terminal_event: opt_str(transport, "terminal_event")?,
      ),
      execution: Execution(
        status: req_str(execution, "status")?,
        detail: opt_str(execution, "detail")?,
        resumable: req_bool(execution, "resumable")?,
        note: opt_str(execution, "note")?,
      ),
      accepted: null,
    ),
    artifacts: Artifacts(
      brief: req_str(artifacts, "brief")?,
      events: req_str(artifacts, "events")?,
      stderr: req_str(artifacts, "stderr")?,
      last_message: req_str(artifacts, "last_message")?,
    ),
    turns: req_int(decoded, "turns")?,
    slot: slot,
    turn_guard: turn_guard,
    only_mcp: opt_str(decoded, "only_mcp")?,
    claim: claim,
    accept: accept_rec,
  ))
}

## Format a concise human-readable summary of a RunRecord.
export proc format_human(run_dir: Path, rec: RunRecord) -> Str {
  var lines: List[Str] = []
  lines = lines.push(f"run_dir: {run_dir.display()}")
  let tier_text = rec.tier ?? "none"
  lines = lines.push(f"harness: {rec.harness} (tier: {tier_text})")
  let req_effort = if let value = rec.requested.effort { f" (effort: {value})" } else { "" }
  lines = lines.push(f"requested: {rec.requested.model}{req_effort}")
  if let prof = rec.profile { lines = lines.push(f"profile: {prof}") }
  lines = lines.push(f"cwd: {rec.cwd}")
  if let h = rec.host { lines = lines.push(f"host: {h}") }
  if let r = rec.remote { lines = lines.push(f"remote: {r.run_dir} (tmux: {r.tmux_session})") }
  if let tid = rec.ids.thread_id { lines = lines.push(f"thread_id: {tid}") }
  if let cid = rec.ids.conversation_id { lines = lines.push(f"conversation_id: {cid}") }
  if let sid = rec.ids.session_id { lines = lines.push(f"session_id: {sid}") }
  let resolved_text = if let value = rec.model_evidence.resolved { f" -> {value}" } else { "" }
  lines = lines.push(f"model_evidence: {rec.model_evidence.level}{resolved_text}")
  lines = lines.push(f"effort: {effort_status(rec.harness, rec.model_evidence.resolved_effort)}")
  if let held = rec.slot {
    let slot_id = held.id ?? "pending"
    let slot_lock = if let lock = held.lock { f", lock: {lock}" } else { "" }
    lines = lines.push(f"slot: {slot_id} (pool: {held.pool}{slot_lock})")
  }
  if let setting = rec.turn_guard { lines = lines.push(f"turn_guard: auto_continue_max={setting.auto_continue_max}, continues={setting.continues}") }
  if let config = rec.only_mcp { lines = lines.push(f"only_mcp: {config}") }
  let exit_text = if let code = rec.completion.transport.exit_code { f", exit={code}" } else { "" }
  let term_text = if let ev = rec.completion.transport.terminal_event { f", event={ev}" } else { "" }
  lines = lines.push(f"transport: {rec.completion.transport.state}{exit_text}{term_text}")
  lines = lines.push(f"execution: {rec.completion.execution.status} (resumable={rec.completion.execution.resumable})")
  if let detail = rec.completion.execution.detail { lines = lines.push(f"detail: {detail}") }
  if let note = rec.completion.execution.note { lines = lines.push(f"note: {note}") }
  lines = lines.push("accepted: null")
  lines.join(separator: "\n") + "\n"
}
