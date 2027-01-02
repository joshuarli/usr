##! Read session.observe/v1 records from the XFX producer and xd.xsh JSON lines, never raw XFX or xd stores.

use instant
use transcript
use view

const OBSERVE_SCHEMA = "session.observe/v1"
const OBSERVE_VERSION = 1
const SESSION_ID = rx"^[A-Za-z0-9][A-Za-z0-9._-]*$"
const ENTRY_KINDS = ["message", "tool_call", "tool_result", "summary", "system", "compaction"]
const ENTRY_ORIGINS = ["model", "script", "system"]
const PURPOSES = ["primary", "auxiliary", "compaction", "aborted", "interrupted"]
const USAGE_STATUSES = ["completed", "aborted", "interrupted", "failed"]
const DECISIONS = ["allow", "deny", "ask", "stop", "guard_reject"]
const RESOLUTIONS = ["allow", "deny", "timeout", "cancelled"]
const OUTCOMES = ["allowed", "denied", "pending", "timeout", "stopped"]
const LIFECYCLE_KINDS = ["retry", "abandoned_turn", "interrupted", "cancelled", "error", "stop"]
const EFFECT_STATES = ["pending", "applied", "rejected", "not_applied", "doubt", "unknown", "resolved"]

## The canonical state roots resolved from one home directory and environment overrides.
export type Roots = {xfx: Path, legacy: Path, xd: Path}

## A root session discovered from the canonical store or the FX-compatible legacy store.
export type Candidate = {id: Str, workspace: Str?, relation: transcript.Relation, stamp: Int?, mtime_ns: Int}

## One validated observation document.
export type Document = {id: Str, document: Map[Any]}

## One xd task element from `xd.xsh observe` with the store it came from.
export type XdTaskView = {store: Str, element: Map[Any], unknowns: List[Str]}

type Captured = {ok: Bool, out: Str, err: Str}

proc failed(message: Str) -> Error { transcript.SessionError.Failed(message) }

proc bad(where: Str, message: Str) -> Error { failed(f"invalid session.observe/v1 document: {where}: {message}") }

proc env_text(name: Str) -> Str? {
  match env.get(name) {
    Err(_) => null
    Ok(value) => if value == "" { null } else { value }
  }
}

## Resolve XFX, its FX-compatible legacy home and XD from the process environment and `root`.
export proc roots(root: Path) -> Roots {
  let xfx = if let given = env_text("XFX_STATE_HOME") { Path(given) } else { fp"{root}/.local/state/xfx" }
  let legacy = if let given = env_text("FX_HOME") { Path(given) } else { fp"{root}/.fx" }
  let xd = if let given = env_text("XD_STATE_HOME") {
    Path(given)
  } else if let xdg = env_text("XDG_STATE_HOME") {
    fp"{xdg}/xd"
  } else {
    fp"{root}/.local/state/xd"
  }
  Roots(xfx: xfx, legacy: legacy, xd: xd)
}

proc need(record: Map[Any], key: Str, where: Str) -> Result[Any, Error] {
  if key in record { return Ok(record.get(key) ?? null) }
  Err(bad(where, f"missing field {key}"))
}

proc need_keys(record: Map[Any], names: List[Str], where: Str) -> Result[Unit, Error] {
  for name in names {
    if !(name in record) { return Err(bad(where, f"missing field {name}")) }
  }
  Ok()
}

proc need_object(value: Any, where: Str) -> Result[Map[Any], Error] {
  if let found = view.fields(value) { return Ok(found) }
  Err(bad(where, "expected an object"))
}

proc need_list(value: Any, where: Str) -> Result[List[Any], Error] {
  if value is List[Any] { return Ok(view.elements(value)) }
  Err(bad(where, "expected an array"))
}

proc need_string(value: Any, where: Str) -> Result[Str, Error] {
  if let found = view.string(value) { return Ok(found) }
  Err(bad(where, "expected a string"))
}

proc optional_string(value: Any, where: Str) -> Result[Str?, Error] {
  if value == null { return Ok(null) }
  if let found = view.string(value) { return Ok(found) }
  Err(bad(where, "expected a string or null"))
}

proc need_int(value: Any, where: Str) -> Result[Int, Error] {
  if let found = view.integer(value) { return Ok(found) }
  Err(bad(where, "expected an integer"))
}

proc optional_int(value: Any, where: Str) -> Result[Int?, Error] {
  if value == null { return Ok(null) }
  if let found = view.integer(value) { return Ok(found) }
  Err(bad(where, "expected an integer or null"))
}

proc need_bool(value: Any, where: Str) -> Result[Bool, Error] {
  if value is Bool { return Ok(view.is_true(value)) }
  Err(bad(where, "expected a boolean"))
}

proc listed(value: Str, allowed: List[Str]) -> Bool { value in allowed }

proc check_string_list(value: Any, where: Str) -> Result[Unit, Error] {
  for item in need_list(value, where)? {
    let _ = need_string(item, where)?
  }
  Ok()
}

## A recorded timestamp as microseconds since the epoch: an integer below 100000000000 is epoch seconds (compatibility with XFX before 8356123, whose compact emitter wrote the folder mtime in seconds), a larger integer is epoch milliseconds (the legacy, per-request and current compact form), a string is ISO 8601, null stays null.
export proc time_micros(value: Any) -> Result[Int?, Error] {
  if value == null { return Ok(null) }
  if let ticks = view.integer(value) {
    let magnitude = if ticks < 0 { 0 - ticks } else { ticks }
    if magnitude < 100000000000 { return Ok(ticks * 1000000) }
    return Ok(instant.millis_to_micros(ticks))
  }
  if let text = view.string(value) {
    if text == "" { return Ok(null) }
    return Ok(instant.parse_timestamp(text)?)
  }
  Ok(null)
}

proc check_time(value: Any, where: Str) -> Result[Unit, Error] {
  if value == null { return Ok(()) }
  if value is Int or view.string(value) != null { return Ok(()) }
  Err(bad(where, "expected a timestamp string, epoch milliseconds, legacy epoch seconds, or null"))
}

proc time_text(value: Any) -> Result[Str?, Error] {
  if let micros = time_micros(value)? {
    return Ok(time.format(micros * 1000, "%Y-%m-%dT%H:%M:%SZ", true)?)
  }
  Ok(null)
}

proc validate_entries(items: List[Any]) -> Result[Unit, Error] {
  let keys = ["turn_id", "index", "role", "kind", "text", "text_digest", "truncated", "timestamp", "committed",
              "origin", "tool", "call_id", "status"]
  for position in range(items.len()) {
    let where = f"entries[{position}]"
    let entry = need_object(items[position], where)?
    for name in keys {
      if name == "index" { continue }
      if !(name in entry) { return Err(bad(where, f"missing field {name}")) }
    }
    let _ = optional_int(need(entry, "turn_id", where)?, f"{where}.turn_id")?
    if "index" in entry { let _ = need_int(need(entry, "index", where)?, f"{where}.index")? }
    let _ = optional_string(need(entry, "role", where)?, f"{where}.role")?
    let kind = need_string(need(entry, "kind", where)?, f"{where}.kind")?
    if !listed(kind, ENTRY_KINDS) { return Err(bad(where, f"unknown kind {kind}")) }
    let _ = optional_string(need(entry, "text", where)?, f"{where}.text")?
    let _ = optional_string(need(entry, "text_digest", where)?, f"{where}.text_digest")?
    let _ = need_bool(need(entry, "truncated", where)?, f"{where}.truncated")?
    check_time(need(entry, "timestamp", where)?, f"{where}.timestamp")?
    let _ = need_bool(need(entry, "committed", where)?, f"{where}.committed")?
    let origin = optional_string(need(entry, "origin", where)?, f"{where}.origin")?
    if let text = origin { if !listed(text, ENTRY_ORIGINS) { return Err(bad(where, f"unknown origin {text}")) } }
    let _ = optional_string(need(entry, "tool", where)?, f"{where}.tool")?
    let _ = optional_string(need(entry, "call_id", where)?, f"{where}.call_id")?
    let _ = optional_string(need(entry, "status", where)?, f"{where}.status")?
  }
  Ok(())
}

proc validate_usage(items: List[Any]) -> Result[Unit, Error] {
  let keys = ["request_id", "model", "effort", "purpose", "turn_id", "timestamp", "input_tokens", "output_tokens",
              "reasoning_tokens", "cache_read_tokens", "cache_write_tokens", "cache_epoch", "status", "unknown"]
  for position in range(items.len()) {
    let where = f"usage[{position}]"
    let record = need_object(items[position], where)?
    need_keys(record, keys, where)?
    let _ = optional_string(need(record, "request_id", where)?, f"{where}.request_id")?
    let _ = optional_string(need(record, "model", where)?, f"{where}.model")?
    let _ = optional_string(need(record, "effort", where)?, f"{where}.effort")?
    let purpose = need_string(need(record, "purpose", where)?, f"{where}.purpose")?
    if !listed(purpose, PURPOSES) { return Err(bad(where, f"unknown purpose {purpose}")) }
    let _ = optional_int(need(record, "turn_id", where)?, f"{where}.turn_id")?
    check_time(need(record, "timestamp", where)?, f"{where}.timestamp")?
    for field in ["input_tokens", "output_tokens", "reasoning_tokens", "cache_read_tokens", "cache_write_tokens"] {
      let _ = optional_int(need(record, field, where)?, f"{where}.{field}")?
    }
    let _ = optional_string(need(record, "cache_epoch", where)?, f"{where}.cache_epoch")?
    let status = need_string(need(record, "status", where)?, f"{where}.status")?
    if !listed(status, USAGE_STATUSES) { return Err(bad(where, f"unknown status {status}")) }
    check_string_list(need(record, "unknown", where)?, f"{where}.unknown")?
  }
  Ok(())
}

proc validate_permission(value: Any, where: Str) -> Result[Unit, Error] {
  let permission = need_object(value, where)?
  need_keys(permission, ["decision", "resolution", "outcome", "guard", "timeout"], where)?
  let decision = optional_string(need(permission, "decision", where)?, f"{where}.decision")?
  if let text = decision { if !listed(text, DECISIONS) { return Err(bad(where, f"unknown decision {text}")) } }
  let resolution = optional_string(need(permission, "resolution", where)?, f"{where}.resolution")?
  if let text = resolution { if !listed(text, RESOLUTIONS) { return Err(bad(where, f"unknown resolution {text}")) } }
  let outcome = optional_string(need(permission, "outcome", where)?, f"{where}.outcome")?
  if let text = outcome { if !listed(text, OUTCOMES) { return Err(bad(where, f"unknown outcome {text}")) } }
  let _ = optional_string(need(permission, "guard", where)?, f"{where}.guard")?
  let _ = need_bool(need(permission, "timeout", where)?, f"{where}.timeout")?
  Ok(())
}

proc validate_tool_calls(items: List[Any]) -> Result[Unit, Error] {
  let keys = ["call_id", "tool", "turn_id", "arguments_digest", "arguments_text", "result_digest", "result_text",
              "result_status", "duration_ms", "permission"]
  for position in range(items.len()) {
    let where = f"tool_calls[{position}]"
    let record = need_object(items[position], where)?
    need_keys(record, keys, where)?
    let _ = need_string(need(record, "call_id", where)?, f"{where}.call_id")?
    let _ = optional_string(need(record, "tool", where)?, f"{where}.tool")?
    let _ = optional_int(need(record, "turn_id", where)?, f"{where}.turn_id")?
    if "committed" in record { let _ = need_bool(need(record, "committed", where)?, f"{where}.committed")? }
    if "result_truncated" in record { let _ = need_bool(need(record, "result_truncated", where)?, f"{where}.result_truncated")? }
    for field in ["arguments_digest", "arguments_text", "result_digest", "result_text", "result_status"] {
      let _ = optional_string(need(record, field, where)?, f"{where}.{field}")?
    }
    let _ = optional_int(need(record, "duration_ms", where)?, f"{where}.duration_ms")?
    validate_permission(need(record, "permission", where)?, f"{where}.permission")?
  }
  Ok(())
}

proc validate_skills(items: List[Any]) -> Result[Unit, Error] {
  for position in range(items.len()) {
    let where = f"skills[{position}]"
    let record = need_object(items[position], where)?
    let kind = need_string(need(record, "kind", where)?, f"{where}.kind")?
    match kind {
      "skill" => {
        need_keys(record, ["skill_id", "action", "digest", "turn_id", "timestamp"], where)?
        let _ = need_string(need(record, "skill_id", where)?, f"{where}.skill_id")?
        let action = need_string(need(record, "action", where)?, f"{where}.action")?
        if action != "load" and action != "invoke" { return Err(bad(where, f"unknown skill action {action}")) }
        let _ = optional_string(need(record, "digest", where)?, f"{where}.digest")?
        let _ = optional_int(need(record, "turn_id", where)?, f"{where}.turn_id")?
        check_time(need(record, "timestamp", where)?, f"{where}.timestamp")?
      }
      "code_mode" => {
        need_keys(record, ["cell_id", "origin", "status", "waits", "turn_id", "timestamp"], where)?
        let _ = need_string(need(record, "cell_id", where)?, f"{where}.cell_id")?
        let _ = optional_string(need(record, "origin", where)?, f"{where}.origin")?
        let _ = optional_string(need(record, "status", where)?, f"{where}.status")?
        let _ = need_int(need(record, "waits", where)?, f"{where}.waits")?
        let _ = optional_int(need(record, "turn_id", where)?, f"{where}.turn_id")?
        check_time(need(record, "timestamp", where)?, f"{where}.timestamp")?
      }
      else => return Err(bad(where, f"unknown kind {kind}"))
    }
  }
  Ok(())
}

proc validate_lifecycle(items: List[Any]) -> Result[Unit, Error] {
  let keys = ["kind", "turn_id", "timestamp", "class", "detail"]
  for position in range(items.len()) {
    let where = f"lifecycle[{position}]"
    let record = need_object(items[position], where)?
    need_keys(record, keys, where)?
    let kind = need_string(need(record, "kind", where)?, f"{where}.kind")?
    if !listed(kind, LIFECYCLE_KINDS) { return Err(bad(where, f"unknown kind {kind}")) }
    let _ = optional_int(need(record, "turn_id", where)?, f"{where}.turn_id")?
    check_time(need(record, "timestamp", where)?, f"{where}.timestamp")?
    let _ = optional_string(need(record, "class", where)?, f"{where}.class")?
    let _ = optional_string(need(record, "detail", where)?, f"{where}.detail")?
  }
  Ok(())
}
## Validate one session.observe/v1 xd task element and its effect rows.
export proc validate_xd_element(record: Map[Any], where: Str) -> Result[Unit, Error] {
  let keys = ["task_id", "kind", "version", "phase", "verdict", "wake_reason", "waiting", "recovery", "effects",
              "revision", "checkpoint_digest"]
  need_keys(record, keys, where)?
  let _ = need_string(need(record, "task_id", where)?, f"{where}.task_id")?
  let _ = need_string(need(record, "kind", where)?, f"{where}.kind")?
  let _ = need_int(need(record, "version", where)?, f"{where}.version")?
  let _ = need_string(need(record, "phase", where)?, f"{where}.phase")?
  let _ = optional_string(need(record, "verdict", where)?, f"{where}.verdict")?
  let wake = need(record, "wake_reason", where)?
  if wake != null and view.string(wake) == null and view.fields(wake) == null {
    return Err(bad(where, "expected wake_reason to be an object, a string, or null"))
  }
  let waiting = need_object(need(record, "waiting", where)?, f"{where}.waiting")?
  need_keys(waiting, ["signals", "children", "deadline", "parked"], f"{where}.waiting")?
  check_string_list(need(waiting, "signals", f"{where}.waiting")?, f"{where}.waiting.signals")?
  check_string_list(need(waiting, "children", f"{where}.waiting")?, f"{where}.waiting.children")?
  let _ = optional_int(need(waiting, "deadline", f"{where}.waiting")?, f"{where}.waiting.deadline")?
  let _ = need_bool(need(waiting, "parked", f"{where}.waiting")?, f"{where}.waiting.parked")?
  let recovery = need_object(need(record, "recovery", where)?, f"{where}.recovery")?
  need_keys(recovery, ["attempts", "restarts", "generation", "fence"], f"{where}.recovery")?
  for field in ["attempts", "restarts", "generation", "fence"] {
    let _ = optional_int(need(recovery, field, f"{where}.recovery")?, f"{where}.recovery.{field}")?
  }
  for effect_value in need_list(need(record, "effects", where)?, f"{where}.effects")? {
    let effect = need_object(effect_value, f"{where}.effects")?
    need_keys(effect, ["key", "operation", "state", "note", "resolution"], f"{where}.effects")?
    let _ = need_string(need(effect, "key", f"{where}.effects")?, f"{where}.effects.key")?
    let _ = need_string(need(effect, "operation", f"{where}.effects")?, f"{where}.effects.operation")?
    let state = need_string(need(effect, "state", f"{where}.effects")?, f"{where}.effects.state")?
    if !listed(state, EFFECT_STATES) { return Err(bad(where, f"unknown effect state {state}")) }
    let _ = optional_string(need(effect, "note", f"{where}.effects")?, f"{where}.effects.note")?
    let _ = optional_string(need(effect, "resolution", f"{where}.effects")?, f"{where}.effects.resolution")?
  }
  let _ = optional_int(need(record, "revision", where)?, f"{where}.revision")?
  let _ = optional_string(need(record, "checkpoint_digest", where)?, f"{where}.checkpoint_digest")?
  Ok(())
}

proc validate_xd(items: List[Any]) -> Result[Unit, Error] {
  for position in range(items.len()) {
    let record = need_object(items[position], f"xd[{position}]")?
    validate_xd_element(record, f"xd[{position}]")?
  }
  Ok(())
}

proc validate_document(decoded: Any, identifier: Str) -> Result[Map[Any], Error] {
  let document = need_object(decoded, "document")?
  let schema = need_string(need(document, "schema", "document")?, "document.schema")?
  let version = need_int(need(document, "version", "document")?, "document.version")?
  if schema != OBSERVE_SCHEMA or version != OBSERVE_VERSION {
    return Err(failed(f"unsupported session observation schema '{schema}' version {version} for xfx session {identifier}: expected {OBSERVE_SCHEMA} version {OBSERVE_VERSION}"))
  }
  let _ = need_keys(document, ["session", "entries", "usage", "tool_calls", "skills", "lifecycle", "xd"], "document")?
  let session = need_object(need(document, "session", "document")?, "session")?
  need_keys(session, ["id", "store_root", "provenance", "workspace", "lineage", "producer", "created_at", "updated_at"], "session")?
  let id = need_string(need(session, "id", "session")?, "session.id")?
  if id != identifier { return Err(failed(f"xfx observation records {id}, not {identifier}")) }
  let _ = need_string(need(session, "store_root", "session")?, "session.store_root")?
  let _ = need_string(need(session, "provenance", "session")?, "session.provenance")?
  let workspace = need_object(need(session, "workspace", "session")?, "session.workspace")?
  need_keys(workspace, ["cwd", "worktree"], "session.workspace")?
  let _ = optional_string(need(workspace, "cwd", "session.workspace")?, "session.workspace.cwd")?
  let _ = optional_string(need(workspace, "worktree", "session.workspace")?, "session.workspace.worktree")?
  let lineage = need_object(need(session, "lineage", "session")?, "session.lineage")?
  need_keys(lineage, ["parent_id", "relation", "resumed_from"], "session.lineage")?
  let _ = optional_string(need(lineage, "parent_id", "session.lineage")?, "session.lineage.parent_id")?
  let relation = optional_string(need(lineage, "relation", "session.lineage")?, "session.lineage.relation")?
  if let text = relation {
    if text != "subagent" and text != "compaction" { return Err(bad("session.lineage", f"unknown relation {text}")) }
  }
  let _ = optional_string(need(lineage, "resumed_from", "session.lineage")?, "session.lineage.resumed_from")?
  let producer = need_object(need(session, "producer", "session")?, "session.producer")?
  need_keys(producer, ["harness", "version"], "session.producer")?
  let harness = need_string(need(producer, "harness", "session.producer")?, "session.producer.harness")?
  if harness != "xfx" and harness != "xd" { return Err(bad("session.producer", f"unknown harness {harness}")) }
  let _ = need_string(need(producer, "version", "session.producer")?, "session.producer.version")?
  check_time(need(session, "created_at", "session")?, "session.created_at")?
  check_time(need(session, "updated_at", "session")?, "session.updated_at")?
  if "xd_error" in document { let _ = optional_string(need(document, "xd_error", "document")?, "document.xd_error")? }
  validate_entries(need_list(need(document, "entries", "document")?, "entries")?)?
  validate_usage(need_list(need(document, "usage", "document")?, "usage")?)?
  validate_tool_calls(need_list(need(document, "tool_calls", "document")?, "tool_calls")?)?
  validate_skills(need_list(need(document, "skills", "document")?, "skills")?)?
  validate_lifecycle(need_list(need(document, "lifecycle", "document")?, "lifecycle")?)?
  validate_xd(need_list(need(document, "xd", "document")?, "xd")?)?
  Ok(document)
}
## Validate one session.observe/v1 JSON document for the requested session id.
export proc parse(text: Str, identifier: Str) -> Result[Map[Any], Error] {
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(error) => { return Err(failed(f"cannot decode xfx observation for {identifier}: {error.message}")) }
  }
  validate_document(decoded, identifier)
}

proc xd_directory() -> Str {
  if let given = env_text("XFX_XD_DIR") { return given }
  match process.which("xd.xsh") {
    Ok(found) => {
      let parent = found.parent()
      if parent.display() == "." { "" } else { parent.display() }
    }
    Err(_) => ""
  }
}

proc run_xfx(words: List[Str], places: Roots, root: Path) -> Result[Captured, Error] {
  if process.which("xfx") is Err(_) { return Err(failed("xfx executable not found on PATH")) }
  let xd_dir = xd_directory()
  var overlay: Map[Str] = {
    XFX_STATE_HOME: places.xfx.display(),
    FX_HOME: places.legacy.display(),
    XD_STATE_HOME: places.xd.display(),
    HOME: root.display(),
  }
  if xd_dir != "" { overlay["XFX_XD_DIR"] = xd_dir }
  let outcome = env (overlay) { try { run.capture --text xfx @words } }
  match outcome {
    Err(error) => Err(failed(f"cannot run xfx observe: {error.message}"))
    Ok(found) => Ok(Captured(ok: found.status.ok, out: found.stdout, err: found.stderr))
  }
}

proc run_xd(words: List[Str], places: Roots, root: Path) -> Result[Captured, Error] {
  if process.which("xd.xsh") is Err(_) { return Err(failed("xd.xsh executable not found on PATH")) }
  let outcome = env ({XD_STATE_HOME: places.xd.display(), HOME: root.display()}) { try { run.capture --text xd.xsh @words } }
  match outcome {
    Err(error) => Err(failed(f"cannot run xd.xsh: {error.message}"))
    Ok(found) => Ok(Captured(ok: found.status.ok, out: found.stdout, err: found.stderr))
  }
}

proc observation_for(root: Path, identifier: Str) -> Result[Map[Any], Error] {
  let places = roots(root)
  let words: List[Str] = ["observe", "--json", "--xd-store", f"{places.xd.display()}/interactive.sqlite", "--session", identifier]
  let captured = run_xfx(words, places, root)?
  if !captured.ok {
    let detail = captured.err.trim()
    return Err(failed(f"xfx observe failed for {identifier}: " + (if detail != "" { detail } else { "exit status nonzero" })))
  }
  parse(captured.out, identifier)
}

proc lineage_relation(parent: Str?, relation: Str?) -> transcript.Relation {
  if let text = relation {
    if text == "subagent" { return .Subagent }
    if text == "compaction" { return .Compacted }
  }
  if parent != null { return .Child }
  .Root
}

proc entry_kind(text: Str) -> transcript.Kind {
  match text {
    "message" => .Message
    "tool_call" => .ToolCall
    "tool_result" => .ToolResult
    "summary" => .Summary
    "system" => .System
    "compaction" => .CompactionEntry
    else => .System
  }
}

type BuiltEvents = {events: List[transcript.Event], digest_only: Int, missing_role: Int}

proc build_events(items: List[Any]) -> Result[BuiltEvents, Error] {
  var events: List[transcript.Event] = []
  var digest_only = 0
  var missing_role = 0
  for item in items {
    let candidate = view.fields(item) ?? {}
    let kind = entry_kind(view.text_member(candidate, "kind") ?? "system")
    let raw_role = view.text_member(candidate, "role")
    var role = "unknown"
    if let found = raw_role { role = found } else { missing_role += 1 }
    let raw_text = view.string(candidate.get("text") ?? null)
    let digest = view.string(candidate.get("text_digest") ?? null)
    if raw_text == null and digest != null { digest_only += 1 }
    let origin = view.text_member(candidate, "origin")
    var script = false
    if let found = origin { script = found == "script" }
    events = events + [transcript.event(role, kind, raw_text ?? "", timestamp: time_text(candidate.get("timestamp") ?? null)?,
                                        tool: view.text_member(candidate, "tool"), call_id: view.text_member(candidate, "call_id"),
                                        status: view.text_member(candidate, "status"), script: script,
                                        truncated: view.is_true(candidate.get("truncated") ?? null),
                                        committed: view.is_true(candidate.get("committed") ?? null))]
  }
  Ok(BuiltEvents(events: events, digest_only: digest_only, missing_role: missing_role))
}

proc usage_unknown_note(items: List[Any]) -> Str? {
  if items.is_empty() { return "model usage not recorded" }
  var flagged = 0
  var unlisted = 0
  for item in items {
    let unknown_raw = view.elements(view.member(item, "unknown"))
    let unknown = [view.string(entry) ?? "" for entry in unknown_raw]
    if !unknown.is_empty() { flagged += 1 }
    for field in ["input_tokens", "output_tokens", "reasoning_tokens", "cache_read_tokens", "cache_write_tokens"] {
      if view.member(item, field) == null and !(field in unknown) { unlisted += 1 }
    }
  }
  var notes: List[Str] = []
  if flagged > 0 { notes = notes + [f"{flagged} model requests carry unknown fields"] }
  if unlisted > 0 { notes = notes + [f"{unlisted} unknown token values are not listed in usage unknown arrays"] }
  if notes.is_empty() { return null }
  notes.join(separator: "; ")
}

## Read one XFX session by exact ID from its session.observe/v1 record.
export proc read(root: Path, identifier: Str) -> Result[transcript.Transcript, Error] {
  let doc = observation_for(root, identifier)?
  let session = view.fields(view.member(doc, "session")) ?? {}
  let entries = view.elements(view.member(doc, "entries"))
  let usage = view.elements(view.member(doc, "usage"))
  let calls = view.elements(view.member(doc, "tool_calls"))
  let skills = view.elements(view.member(doc, "skills"))
  let lifecycle = view.elements(view.member(doc, "lifecycle"))
  let xd = view.elements(view.member(doc, "xd"))
  let built = build_events(entries)?
  var unknowns: List[Str] = []
  if built.digest_only > 0 { unknowns = unknowns + [f"{built.digest_only} entries carry only a text digest"] }
  if built.missing_role > 0 { unknowns = unknowns + [f"{built.missing_role} entries lack a recorded role"] }
  let workspace_map = view.fields(view.member(session, "workspace"))
  let workspace = if let ws = workspace_map { view.string(ws.get("cwd") ?? null) } else { null }
  let worktree = if let ws = workspace_map { view.string(ws.get("worktree") ?? null) } else { null }
  let lineage = view.fields(view.member(session, "lineage"))
  let parent = if let lin = lineage { view.string(lin.get("parent_id") ?? null) } else { null }
  let relation_text = if let lin = lineage { view.string(lin.get("relation") ?? null) } else { null }
  let resumed = if let lin = lineage { view.string(lin.get("resumed_from") ?? null) } else { null }
  let store_root = view.text_member(session, "store_root")
  let provenance = view.text_member(session, "provenance")
  let producer_value = view.fields(view.member(session, "producer")) ?? {}
  let created = time_text(session.get("created_at") ?? null)?
  let updated = time_text(session.get("updated_at") ?? null)?
  let xd_error = view.string(doc.get("xd_error") ?? null)
  if let note = xd_error {
    let labelled = if note.starts_with("xd observation unavailable") { note } else { "xd observation unavailable: " + note }
    unknowns = unknowns + [labelled]
  }
  let extent = [transcript.text_extent("kind", "observe-v1")?, transcript.number_extent("entries", entries.len()),
                transcript.number_extent("usage", usage.len()), transcript.number_extent("tool_calls", calls.len()),
                transcript.number_extent("skills", skills.len()), transcript.number_extent("lifecycle", lifecycle.len()),
                transcript.number_extent("xd", xd.len()), transcript.number_extent("schema", OBSERVE_VERSION)]
  Ok(transcript.observed(.Xfx, identifier, store_root ?? identifier, workspace, parent,
                         lineage_relation(parent, relation_text), built.events, extent, unknowns, store_root, provenance,
                         producer_value, resumed, worktree, created, updated, usage, calls, skills, lifecycle, xd, xd_error,
                         usage_unknown_note(usage)))
}

type Discovered = {id: Str, path: Path}

proc discovered(root: Path) -> Result[List[Discovered], Error] {
  let places = roots(root)
  var found: List[Discovered] = []
  var seen: List[Str] = []
  var present = 0
  for base in [fp"{places.xfx}/sessions/v2", fp"{places.legacy}/sessions/v2"] {
    let listing = match fs.children(base) {
      Ok(rows) => [row for row in rows]
      Err(failure) => {
        if failure.errno == 2 or failure.errno == 20 { continue }
        return Err(failed(f"cannot read XFX session store {base}: {failure.message}"))
      }
    }
    present += 1
    for row in listing {
      if row.kind != "dir" { continue }
      let name = row.name
      if name == ".tmp" or name.starts_with(".") or ".." in name or !SESSION_ID.matches(name) { continue }
      if name in seen { continue }
      seen = seen + [name]
      found = found + [Discovered(id: name, path: row.path)]
    }
  }
  if present == 0 {
    return Err(failed(f"no XFX session store at {places.xfx}/sessions/v2 or {places.legacy}/sessions/v2"))
  }
  Ok(found |> sort-by .id)
}

proc mtime_of(location: Path) -> Int {
  match fs.stat(location, follow_symlinks: false) {
    Ok(info) => info.mtime_ns
    Err(_) => 0
  }
}

proc include_stamp(stamps: List[Int], value: Int?) -> List[Int] {
  if let found = value { stamps + [found] } else { stamps }
}

## The latest recorded timestamp in one observation document, or null when it records none.
export proc document_stamp(document: Map[Any]) -> Result[Int?, Error] {
  let session = view.fields(view.member(document, "session")) ?? {}
  var stamps: List[Int] = []
  stamps = include_stamp(stamps, time_micros(session.get("updated_at") ?? null)?)
  for entry in view.elements(view.member(document, "entries")) {
    stamps = include_stamp(stamps, time_micros(view.member(entry, "timestamp"))?)
  }
  for item in view.elements(view.member(document, "usage")) {
    stamps = include_stamp(stamps, time_micros(view.member(item, "timestamp"))?)
  }
  for item in view.elements(view.member(document, "skills")) {
    stamps = include_stamp(stamps, time_micros(view.member(item, "timestamp"))?)
  }
  for item in view.elements(view.member(document, "lifecycle")) {
    stamps = include_stamp(stamps, time_micros(view.member(item, "timestamp"))?)
  }
  if stamps.is_empty() { return Ok(null) }
  var newest = stamps[0]
  for value in stamps { if value > newest { newest = value } }
  Ok(newest)
}

## Resolve the candidate root sessions for latest and from the canonical and legacy stores.
export proc candidates(root: Path) -> Result[List[Candidate], Error] {
  let entries = discovered(root)?
  var rows: List[Candidate] = []
  for entry in entries {
    let document = observation_for(root, entry.id)?
    let session = view.fields(view.member(document, "session")) ?? {}
    let workspace_map = view.fields(view.member(session, "workspace"))
    let workspace = if let ws = workspace_map { view.string(ws.get("cwd") ?? null) } else { null }
    let lineage = view.fields(view.member(session, "lineage"))
    let parent = if let lin = lineage { view.string(lin.get("parent_id") ?? null) } else { null }
    let relation_text = if let lin = lineage { view.string(lin.get("relation") ?? null) } else { null }
    rows = rows + [Candidate(id: entry.id, workspace: workspace, relation: lineage_relation(parent, relation_text),
                             stamp: document_stamp(document)?, mtime_ns: mtime_of(entry.path))]
  }
  Ok(rows)
}

## Every validated observation document in the canonical and legacy stores, in session ID order.
export proc documents(root: Path) -> Result[List[Document], Error] {
  let entries = discovered(root)?
  var docs: List[Document] = []
  for entry in entries {
    let document = observation_for(root, entry.id)?
    docs = docs + [Document(id: entry.id, document: document)]
  }
  Ok(docs)
}

proc parse_xd_observe(text: Str, identifier: Str, store: Path) -> Result[XdTaskView, Error] {
  var matches: List[Map[Any]] = []
  for line in text.split("\n") {
    let trimmed = line.trim()
    if trimmed == "" { continue }
    let decoded = match json.decode(trimmed) {
      Ok(value) => value
      Err(error) => { return Err(failed(f"cannot decode xd.xsh observe output for {identifier}: {error.message}")) }
    }
    var element: Map[Any] = {}
    if let found = view.fields(decoded) { element = found } else {
      return Err(failed(f"invalid xd.xsh observe output for {identifier}: expected objects"))
    }
    if view.text_member(element, "task_id") == identifier { matches = matches + [element] }
  }
  if matches.is_empty() { return Err(failed(f"no xd task {identifier} was found")) }
  if matches.len() > 1 { return Err(failed(f"xd task {identifier} appears more than once")) }
  let element = matches[0]
  validate_xd_element(element, "xd task")?
  let unknowns = ["workspace not recorded by xd",
                  "xd observation reports no payload, input, checkpoint body or result content"]
  Ok(XdTaskView(store: store.display(), element: element, unknowns: unknowns))
}

## Read one xd task element through xd.xsh observe (JSON lines, read-only).
export proc xd_task(root: Path, identifier: Str) -> Result[XdTaskView, Error] {
  let places = roots(root)
  let store = fp"{places.xd}/interactive.sqlite"
  if !(store.is_file() ?? false) { return Err(failed(f"xd store is missing: {store.display()}")) }
  let words: List[Str] = ["observe", store.display(), "--jsonl"]
  let captured = run_xd(words, places, root)?
  if !captured.ok {
    let detail = captured.err.trim()
    return Err(failed(f"xd.xsh observe failed: " + (if detail != "" { detail } else { "exit status nonzero" })))
  }
  parse_xd_observe(captured.out, identifier, store)
}

## Print the xd task view as JSON.
export proc render_xd(task_view: XdTaskView) -> Result[Str, Error] {
  let document = {schema: 1, harness: "xd", store: task_view.store, task: task_view.element, unknowns: task_view.unknowns}
  Ok(json.encode(document, pretty: true)? + "\n")
}

## Print the xd task view as text.
export proc show_xd(task_view: XdTaskView) -> Result[Unit, Error] {
  let element = task_view.element
  let id = view.text_member(element, "task_id") ?? "unknown"
  let kind = view.text_member(element, "kind") ?? "unknown"
  let version = view.integer(element.get("version") ?? null) ?? 0
  let phase = view.text_member(element, "phase") ?? "unknown"
  let verdict = view.text_member(element, "verdict") ?? "unknown"
  var unknown_effects = 0
  for effect in view.elements(element.get("effects") ?? null) {
    if view.text_member(effect, "state") == "unknown" { unknown_effects += 1 }
  }
  let effects = view.elements(element.get("effects") ?? null)
  let lines = [f"harness: xd", f"task: {id}", f"store: {task_view.store}", f"kind: {kind} v{version}", f"phase: {phase}",
               f"verdict: {verdict}", f"effects: {effects.len()} ({unknown_effects} unknown)",
               "unknowns: " + (if task_view.unknowns.is_empty() { "none" } else { task_view.unknowns.join(separator: "; ") })]
  io.write_stdout(lines.join(separator: "\n") + "\n")
}

## The filesystem entry kinds the readers distinguish; other kinds become EntryOther.
export enum EntryKind: Str { EntryFile = "file", EntryDir = "dir", EntrySymlink = "symlink", EntryOther = "other" }

## Parse one fs.stat kind into the closed set the readers distinguish.
export pure parse_entry_kind(kind: Str) -> EntryKind {
  match kind.require(EntryKind) {
    Ok(found) => found,
    Err(_) => EntryOther,
  }
}

proc stat_kind(path: Path) -> Result[EntryKind?, Error] {
  match fs.stat(path) {
    Ok(info) => Ok(parse_entry_kind(info.kind)),
    Err(failure) => {
      if failure.errno == 2 or failure.errno == 20 { return Ok(null) }
      Err(failed(f"cannot inspect {path.display()}: {failure.message}"))
    },
  }
}

## Whether the canonical or legacy XFX store has a journal, segment or checkpoint for this session id.
export proc has_session(root: Path, identifier: Str) -> Result[Bool, Error] {
  let places = roots(root)
  for base in [places.xfx, places.legacy] {
    let directory = base / f"sessions/v2/{identifier}"
    if let kind = stat_kind(directory / "checkpoint.json")? { if kind == EntryFile { return Ok(true) } }
    if let kind = stat_kind(directory / "log.jsonl")? { if kind == EntryFile { return Ok(true) } }
    if let kind = stat_kind(directory / "segments")? { if kind == EntryDir { return Ok(true) } }
  }
  Ok(false)
}
