##! One reader per harness: find the session by exact ID and normalize its events.

use transcript
use view

const FIRST_LINE_LIMIT = 65536

type Jsonl = {records: List[Map[Any]], extent: List[transcript.Member]}
type Part = {kind: Str, data: Any}
type Node = {parent: Int?, raw: Str}

proc failed(message: Str) -> Error {
  transcript.SessionError.Failed(message)
}

proc environment_path(name: Str, fallback: Path) -> Path {
  match env.get(name) {
    Ok(value) => if value == "" { p"." } else { Path(value) }
    Err(_) => fallback
  }
}

proc absolute(entry: Path) -> Result[Path, Error] {
  match path.absolute(entry) {
    Ok(found) => Ok(found)
    Err(error) => Err(failed(f"cannot resolve {entry.display()}: {error.message}"))
  }
}

proc kind_of(entry: Path) -> Str? {
  match fs.stat(entry, true) {
    Ok(entry) => entry.kind
    Err(_) => null
  }
}

proc is_file(entry: Path) -> Bool { kind_of(entry) == "file" }

proc is_directory(entry: Path) -> Bool { kind_of(entry) == "dir" }

proc matches(base: Path, pattern: Str) -> Result[List[Path], Error] {
  match base.glob(pattern) {
    Ok(found) => Ok(found)
    Err(error) => Err(failed(f"cannot resolve session paths: {error.message}"))
  }
}

proc stem(entry: Path) -> Str {
  let name = entry.basename()
  if name.ends_with(".jsonl") { name.byte_slice(0, name.byte_len() - 6) } else { name }
}

proc read_jsonl(entry: Path) -> Result[Jsonl, Error] {
  let raw = match entry.read_bytes() {
    Ok(data) => data
    Err(error) => { return Err(failed(f"cannot read {entry.display()}: {error.message}")) }
  }
  let lines = raw.lines()
  var last_content = -1
  for index in range(lines.len()) {
    if lines[index].trim().len() > 0 { last_content = index }
  }
  var records: List[Map[Any]] = []
  var malformed = 0
  var last_malformed = -1
  for index in range(lines.len()) {
    if lines[index].trim().len() == 0 { continue }
    let decoded = match lines[index].utf8() {
      Ok(text) => match json.decode(text) {
        Ok(value) => value
        Err(_) => null
      }
      Err(_) => null
    }
    if let found = view.fields(decoded) {
      records = records + [found]
    } else {
      malformed += 1
      last_malformed = index
    }
  }
  var extent = [transcript.text_extent("kind", "jsonl")?, transcript.number_extent("bytes", raw.len()),
                transcript.number_extent("lines", lines.len()), transcript.number_extent("records", records.len()),
                transcript.number_extent("malformed_lines", malformed)]
  if malformed > 0 { extent = extent + [transcript.flag_extent("trailing_incomplete", last_malformed == last_content)] }
  Ok(Jsonl(records: records, extent: extent))
}

proc first_record(entry: Path) -> Map[Any]? {
  let size = match fs.stat(entry, true) {
    Ok(found) => found.size
    Err(_) => { return null }
  }
  let head = match bytes.read_at(entry, 0, if size < FIRST_LINE_LIMIT { size } else { FIRST_LINE_LIMIT }) {
    Ok(data) => data
    Err(_) => { return null }
  }
  let line = if head.lines().is_empty() { head } else { head.lines()[0] }
  match line.utf8() {
    Ok(text) => match json.decode(text) {
      Ok(value) => view.fields(value)
      Err(_) => null
    }
    Err(_) => null
  }
}

proc read_json(entry: Path) -> Result[Any, Error] {
  let text = match entry.read_text() {
    Ok(found) => found
    Err(error) => { return Err(failed(f"cannot read {entry.display()}: {error.message}")) }
  }
  match json.decode(text) {
    Ok(value) => Ok(value)
    Err(error) => Err(failed(f"invalid JSON in {entry.display()}: {error.message}"))
  }
}

proc one(paths: List[Path], harness: Str, identifier: Str) -> Result[Path, Error] {
  var found: List[Str] = []
  for entry in paths {
    if !is_file(entry) { continue }
    let shown = absolute(entry)?.display()
    if !(shown in found) { found = found + [shown] }
  }
  let ordered = found |> sort()
  return Err(failed(f"no {harness} session {identifier} was found")) when ordered.is_empty()
  if ordered.len() > 1 {
    return Err(failed(f"{harness} session {identifier} matches {ordered.len()} files: " + ordered.join(separator: ", ")))
  }
  Ok(Path(ordered[0]))
}

proc claude_events(records: List[Map[Any]]) -> Result[List[transcript.Event], Error] {
  var events: List[transcript.Event] = []
  for record in records {
    let kind = view.string(record.get("type") ?? null)
    let timestamp = view.string(record.get("timestamp") ?? null)
    if kind == "summary" {
      events = events + [transcript.event("system", .Summary, view.string(record.get("summary") ?? null) ?? "", timestamp: timestamp)]
      continue
    }
    if kind == "system" {
      events = events + [transcript.event("system", .System, view.text_of(record.get("content") ?? null), timestamp: timestamp)]
      continue
    }
    if kind != "user" and kind != "assistant" { continue }
    let message = view.fields(record.get("message") ?? null)
    if message == null { continue }
    let role = view.text_member(message, "role") ?? kind ?? ""
    let script = view.is_true(record.get("isVirtual") ?? null)
    let content = view.member(message, "content")
    if let text = view.string(content) {
      events = events + [transcript.event(role, .Message, text, timestamp: timestamp)]
      continue
    }
    if !(content is List[Any]) { continue }
    for block in view.elements(content) {
      if view.fields(block) == null { continue }
      let block_type = view.text_member(block, "type") ?? ""
      if block_type in ["text", "input_text", "output_text"] {
        events = events + [transcript.event(role, .Message, view.text_of(block), timestamp: timestamp)]
      } else if block_type == "tool_use" {
        let name = view.text_member(block, "name") ?? "unknown"
        events = events + [transcript.event(role, .ToolCall, transcript.tool_value(view.member(block, "input"))?,
                                            timestamp: timestamp, tool: name, call_id: view.text_member(block, "id"), script: script)]
      } else if block_type == "tool_result" {
        let status = if view.truthy(view.member(block, "is_error")) { "error" } else { "reported" }
        events = events + [transcript.event("tool", .ToolResult, view.text_of(view.member(block, "content")), timestamp: timestamp,
                                            status: status, call_id: view.text_member(block, "tool_use_id"), script: script)]
      }
    }
  }
  Ok(events)
}

proc nonempty(value: Str?) -> Str? {
  if let text = value { if text != "" { text } else { null } } else { null }
}

proc either(first: Str?, second: Str?) -> Str? {
  if first != null { first } else { second }
}

proc parent_note(parent: Str?) -> List[Str] {
  if parent == null or parent == "" { ["parent session not recorded"] } else { [] }
}

proc relation_of(parent: Str?) -> transcript.Relation {
  if parent == null { .Root } else { .Child }
}

## Claude Code sessions are read from the project transcripts, including subagent files.
export proc claude(root: Path, identifier: Str) -> Result[transcript.Transcript, Error] {
  let project = fp"{environment_path("CLAUDE_CONFIG_DIR", fp"{root}/.claude")}/projects"
  let entry = one(matches(project, f"*/{identifier}.jsonl")? + matches(project, f"*/*/subagents/{identifier}.jsonl")?, "claude", identifier)?
  let read = read_jsonl(entry)?
  let actual = view.first_text(read.records, "sessionId")
  let is_child = entry.dirname().basename() == "subagents"
  let name = stem(entry)
  if is_child {
    return Err(failed(f"claude subagent {identifier} does not match {name}")) when name != identifier
    return Err(failed(f"claude subagent {entry.display()} has no parent sessionId")) when actual == null
  } else if actual != identifier {
    return Err(failed(f"claude transcript {entry.display()} records {actual ?? "None"}, not {identifier}"))
  }
  let workspace = view.first_text(read.records, "cwd")
  let relation: transcript.Relation = if is_child { .Subagent } else { .Root }
  let parent = if is_child { actual } else { null }
  let unknowns = if is_child { [] } else { ["parent session not recorded"] }
  let agent_id = if is_child { view.first_text(read.records, "agentId") } else { null }
  Ok(transcript.finish(.Claude, identifier, entry.display(), workspace, parent, relation, claude_events(read.records)?, read.extent, unknowns,
                       agent_id: agent_id))
}

proc session_meta(record: Map[Any]) -> Map[Any]? {
  if view.text_member(record, "type") != "session_meta" { return null }
  view.fields(record.get("payload") ?? null)
}

proc codex_matches(base: Path, identifier: Str, paths: List[Path]) -> List[Path] {
  var found: List[Path] = []
  for entry in paths {
    if let first = first_record(entry) {
      if let meta = session_meta(first) {
        if view.text_member(meta, "id") == identifier or view.text_member(meta, "session_id") == identifier {
          found = found + [entry]
        }
      }
    }
  }
  found
}

## Codex sessions are matched by their session_meta record.
export proc codex(root: Path, identifier: Str) -> Result[transcript.Transcript, Error] {
  let base = environment_path("CODEX_HOME", fp"{root}/.codex")
  var found = codex_matches(base, identifier, matches(base, f"sessions/**/*{identifier}*.jsonl")? +
                                              matches(base, f"archived_sessions/**/*{identifier}*.jsonl")?)
  if found.is_empty() {
    found = codex_matches(base, identifier, matches(base, "sessions/**/rollout-*.jsonl")? + matches(base, "archived_sessions/**/rollout-*.jsonl")?)
  }
  let entry = one(found, "codex", identifier)?
  let read = read_jsonl(entry)?
  var meta: Map[Any] = {}
  for record in read.records {
    if let found_meta = session_meta(record) {
      meta = found_meta
      break
    }
  }
  let workspace = view.string(meta.get("cwd") ?? null)
  let parent = view.string(meta.get("parent_thread_id") ?? null)
  var events: List[transcript.Event] = []
  for record in read.records {
    let record_type = view.text_member(record, "type")
    if record_type != "response_item" and record_type != "event_msg" { continue }
    let payload = view.fields(record.get("payload") ?? null)
    if payload == null { continue }
    let timestamp = view.text_member(payload, "timestamp")
    let kind = view.text_member(payload, "type") ?? ""
    if kind == "message" {
      events = events + [transcript.event(view.text_member(payload, "role") ?? "assistant", .Message,
                                          view.text_of(view.member(payload, "content")), timestamp: timestamp)]
    } else if kind in ["function_call", "custom_tool_call", "local_shell_call"] {
      let call_id = either(view.text_member(payload, "call_id"), view.text_member(payload, "id"))
      let raw = if "arguments" in payload { view.member(payload, "arguments") } else if "input" in payload {
        view.member(payload, "input")
      } else { view.member(payload, "action") }
      events = events + [transcript.event("assistant", .ToolCall, transcript.tool_value(raw)?, timestamp: timestamp,
                                          tool: view.text_member(payload, "name") ?? "unknown", call_id: call_id)]
    } else if kind in ["function_call_output", "custom_tool_call_output", "local_shell_call_output"] {
      let output = if "output" in payload { view.member(payload, "output") } else { view.member(payload, "content") }
      events = events + [transcript.event("tool", .ToolResult, view.text_of(output), timestamp: timestamp,
                                          call_id: view.text_member(payload, "call_id"), status: "reported")]
    } else if kind == "compacted" {
      events = events + [transcript.event("system", .Summary, view.text_of(view.member(payload, "message")), timestamp: timestamp)]
    }
  }
  Ok(transcript.finish(.Codex, identifier, entry.display(), workspace, parent, relation_of(parent), events, read.extent, parent_note(parent)))
}

proc pi_matches(paths: List[Path], identifier: Str) -> List[Path] {
  var found: List[Path] = []
  for entry in paths {
    let first = first_record(entry)
    let suffix = stem(entry).split("_")
    if (if let record = first { view.text_member(record, "id") == identifier } else { false }) or suffix[suffix.len() - 1] == identifier {
      found = found + [entry]
    }
  }
  found
}

## Pi sessions are matched by their session record or file suffix.
export proc pi(root: Path, identifier: Str) -> Result[transcript.Transcript, Error] {
  let configured = environment_path("PI_CODING_AGENT_DIR", fp"{root}/.pi/agent")
  let base = environment_path("PI_CODING_AGENT_SESSION_DIR", fp"{configured}/sessions")
  var found = pi_matches(matches(base, f"**/*{identifier}*.jsonl")?, identifier)
  if found.is_empty() { found = pi_matches(matches(base, "**/*.jsonl")?, identifier) }
  let entry = one(found, "pi", identifier)?
  let read = read_jsonl(entry)?
  var first: Map[Any] = {}
  for record in read.records {
    if view.text_member(record, "type") == "session" {
      first = record
      break
    }
  }
  let workspace = view.string(first.get("cwd") ?? null)
  let parent = view.string(first.get("parentSession") ?? null)
  var events: List[transcript.Event] = []
  for record in read.records {
    if view.text_member(record, "type") != "message" { continue }
    let message = view.fields(record.get("message") ?? null)
    if message == null { continue }
    let role = view.text_member(message, "role") ?? "assistant"
    let timestamp = view.string(record.get("timestamp") ?? null)
    let content = view.member(message, "content")
    if let text = view.string(content) {
      events = events + [transcript.event(role, .Message, text, timestamp: timestamp)]
      continue
    }
    for part in view.elements(content) {
      if view.fields(part) == null { continue }
      let kind = view.text_member(part, "type") ?? ""
      if kind in ["text", "input_text", "output_text"] {
        events = events + [transcript.event(role, .Message, view.text_of(part), timestamp: timestamp)]
      } else if kind == "toolCall" {
        events = events + [transcript.event(role, .ToolCall, transcript.tool_value(view.member(part, "arguments"))?, timestamp: timestamp,
                                            tool: view.text_member(part, "name") ?? "unknown", call_id: view.text_member(part, "id"))]
      } else if kind == "toolResult" {
        let status = if view.truthy(view.member(part, "isError")) { "error" } else { "reported" }
        events = events + [transcript.event("tool", .ToolResult, view.text_of(view.member(part, "content")), timestamp: timestamp,
                                            call_id: view.text_member(part, "toolCallId"), status: status)]
      }
    }
  }
  Ok(transcript.finish(.Pi, identifier, entry.display(), workspace, parent, relation_of(parent), events, read.extent, parent_note(parent)))
}

proc select(database: Path, sql: Str, parameter: Str) -> Result[List[Map[Any]], Error] {
  with db = sqlite.open(database, mode: .ReadOnly)? {
    let result = db.query(sql, [parameter])?
    var rows: List[Map[Any]] = []
    for row in result.rows {
      var cells: Map[Any] = {}
      for index in range(result.columns.len()) {
        let cell: Any = row[index]
        cells = cells.set(result.columns[index], cell)
      }
      rows = rows + [cells]
    }
    rows
  }?
}

proc query(database: Path, sql: Str, parameter: Str) -> Result[List[Map[Any]], Error] {
  match select(database, sql, parameter) {
    Ok(rows) => Ok(rows)
    Err(error) => Err(failed(f"cannot read session state: {error.message}"))
  }
}

proc opencode_parts(messages: List[Map[Any]], database: Path, identifier: Str) -> Result[Map[List[Part]], Error] {
  var grouped: Map[List[Part]] = {}
  let rows = query(database, "select message_id,type,data from session_part where message_id in (select id from session_message where session_id=?) order by message_id, ordinal", identifier)?
  for row in rows {
    let key = view.text_member(row, "message_id") ?? ""
    let raw = view.text_member(row, "data")
    if raw == null { continue }
    let decoded = match json.decode(raw ?? "") {
      Ok(value) => value
      Err(_) => { continue }
    }
    grouped = grouped.set(key, (grouped.get(key) ?? []) + [Part(kind: view.text_member(row, "type") ?? "", data: decoded)])
  }
  Ok(grouped)
}

## OpenCode sessions are read from its SQLite database.
export proc opencode(root: Path, identifier: Str) -> Result[transcript.Transcript, Error] {
  let data = environment_path("XDG_DATA_HOME", fp"{root}/.local/share")
  let database = fp"{data}/opencode/opencode.db"
  return Err(failed(f"opencode database is missing: {database.display()}")) when !is_file(database)
  let found = query(database, "select id,directory,parent_id,time_updated from session_v2 where id=?", identifier)?
  return Err(failed(f"no opencode session {identifier} was found")) when found.is_empty()
  let row = found[0]
  if view.text_member(row, "id") != identifier { return Err(failed(f"opencode session {identifier} does not match the database row")) }
  let workspace = view.text_member(row, "directory")
  let parent = view.text_member(row, "parent_id")
  let messages = query(database, "select id,type,seq,data from session_message where session_id=? order by seq", identifier)?
  let stored = opencode_parts(messages, database, identifier)?
  var events: List[transcript.Event] = []
  for message in messages {
    let message_id = view.text_member(message, "id") ?? ""
    let kind = view.text_member(message, "type") ?? ""
    let raw = view.text_member(message, "data")
    if raw == null { continue }
    let payload = match json.decode(raw ?? "") {
      Ok(value) => value
      Err(_) => { continue }
    }
    if view.fields(payload) == null { continue }
    let timestamp = view.text_member(view.member(payload, "time"), "created")
    if kind == "user" {
      let body = if view.truthy(view.member(payload, "text")) { view.member(payload, "text") } else { view.member(payload, "content") }
      events = events + [transcript.event("user", .Message, view.text_of(body), timestamp: timestamp)]
      continue
    }
    var parts = stored.get(message_id) ?? []
    if parts.is_empty() {
      for part in view.elements(view.member(payload, "content")) {
        if view.fields(part) != null { parts = parts + [Part(kind: view.text_member(part, "type") ?? "", data: part)] }
      }
    }
    for part in parts {
      if view.fields(part.data) == null { continue }
      if part.kind == "text" {
        events = events + [transcript.event("assistant", .Message, view.text_of(view.member(part.data, "text")), timestamp: timestamp)]
      } else if part.kind == "tool" {
        let state = view.member(part.data, "state")
        let call_id = view.text_member(part.data, "callID")
        let status = view.text_member(state, "status")
        events = events + [transcript.event("assistant", .ToolCall, transcript.tool_value(view.member(state, "input"))?, timestamp: timestamp,
                                            tool: view.text_member(part.data, "name") ?? "unknown", call_id: call_id, status: status)]
        let output = view.member(state, "output")
        if output != null {
          events = events + [transcript.event("tool", .ToolResult, view.text_of(output), timestamp: timestamp, call_id: call_id,
                                              status: status ?? "reported")]
        }
      }
    }
  }
  let extent = [transcript.text_extent("kind", "sqlite")?, transcript.number_extent("messages", messages.len())]
  Ok(transcript.finish(.Opencode, identifier, database.display(), workspace, parent, relation_of(parent), events, extent, parent_note(parent)))
}

proc devin_directory(root: Path) -> Path {
  match env.get("DEVIN_SESSIONS_DIR") {
    Ok(configured) => Path(configured)
    Err(_) => fp"{environment_path("XDG_DATA_HOME", fp"{root}/.local/share")}/devin/cli"
  }
}

proc devin_transcript(root: Path, identifier: Str) -> Path? {
  let directory = devin_directory(root)
  for candidate in [fp"{directory}/transcripts/{identifier}.json", fp"{directory}/{identifier}.json"] {
    if is_file(candidate) { return candidate }
  }
  null
}

proc first_truthy(values: List[Any]) -> Any {
  for value in values {
    if view.truthy(value) { return value }
  }
  null
}

proc devin_from_transcript(root: Path, identifier: Str, file: Path) -> Result[transcript.Transcript, Error] {
  let document = read_json(file)?
  if view.fields(document) == null or view.text_member(document, "session_id") != identifier {
    return Err(failed(f"devin transcript {file.display()} does not record session {identifier}"))
  }
  let step_value = view.member(document, "steps")
  if !(step_value is List[Any]) { return Err(failed(f"devin transcript {file.display()} has no steps")) }
  let steps = view.elements(step_value)
  var events: List[transcript.Event] = []
  var timestamps = false
  for step in steps {
    if view.fields(step) == null { continue }
    let source = view.text_member(step, "source") ?? "system"
    let timestamp = view.text_member(step, "timestamp")
    timestamps = timestamps or view.truthy(timestamp)
    let message = view.text_member(step, "message")
    if message != null and message != "" { events = events + [transcript.event(source, .Message, message ?? "", timestamp: timestamp)] }
    for call in view.elements(view.member(step, "tool_calls")) {
      if view.fields(call) == null { continue }
      let name = view.name_of(first_truthy([view.member(call, "function_name"), view.member(call, "name")])) ?? "unknown"
      let call_id = either(nonempty(view.text_member(call, "tool_call_id")), view.text_member(call, "id"))
      events = events + [transcript.event("assistant", .ToolCall, transcript.tool_value(view.member(call, "arguments"))?, timestamp: timestamp,
                                          tool: name, call_id: call_id)]
    }
    for result in view.elements(view.member(view.member(step, "observation"), "results")) {
      if view.fields(result) == null { continue }
      events = events + [transcript.event("tool", .ToolResult, view.text_of(view.member(result, "content")), timestamp: timestamp,
                                          call_id: view.text_member(result, "source_call_id"), status: "reported")]
    }
  }
  var workspace = first_truthy([view.member(document, "workspace"), view.member(document, "working_directory")])
  var parent = view.text_member(document, "parent_session_id")
  let database = fp"{devin_directory(root)}/sessions.db"
  var metadata_error = false
  if is_file(database) {
    match query(database, "select * from sessions where id=?", identifier) {
      Ok(rows) => {
        if !rows.is_empty() {
          let stored = rows[0]
          workspace = first_truthy([workspace, view.member(stored, "working_directory")])
          if parent == null or parent == "" {
            parent = view.string(first_truthy([view.member(stored, "parent_id"), view.member(stored, "parent_session_id")]))
          }
        }
      }
      Err(_) => { metadata_error = true }
    }
  }
  let size = fs.stat(file, true)?.size
  let extent = [transcript.text_extent("kind", "json")?, transcript.number_extent("bytes", size), transcript.number_extent("steps", steps.len())]
  let place = view.string(workspace)
  var unknowns: List[Str] = if place == null { ["workspace not recorded in the transcript"] } else { [] }
  if metadata_error { unknowns = unknowns + ["devin session metadata database could not be read"] }
  if !timestamps { unknowns = unknowns + ["timestamps not recorded"] }
  Ok(transcript.finish(.Devin, identifier, file.display(), place, parent, relation_of(parent), events, extent, unknowns + (if parent == null { ["parent session not recorded"] } else { [] })))
}

proc devin_database(database: Path, identifier: Str) -> Result[transcript.Transcript, Error] {
  let found = query(database, "select * from sessions where id=?", identifier)?
  return Err(failed(f"no devin session {identifier} was found")) when found.is_empty()
  let stored = found[0]
  let workspace = view.text_member(stored, "working_directory")
  let parent_value = first_truthy([view.member(stored, "parent_id"), view.member(stored, "parent_session_id")])
  let parent = view.string(parent_value)
  var nodes: Map[Node] = {}
  var order: List[Int] = []
  for row in query(database, "select node_id,parent_node_id,chat_message from message_nodes where session_id=? order by node_id", identifier)? {
    let node_id = view.integer(view.member(row, "node_id"))
    let raw = view.text_member(row, "chat_message")
    if node_id == null or raw == null { continue }
    nodes = nodes.set(f"{node_id ?? 0}", Node(parent: view.integer(view.member(row, "parent_node_id")), raw: raw ?? ""))
    order = order + [node_id ?? 0]
  }
  let head = view.integer(view.member(stored, "main_chain_id"))
  var chain: List[Str] = []
  if let start = head {
    var current: Int? = start
    var seen: List[Int] = []
    while current != null {
      let at = current ?? 0
      if !(f"{at}" in nodes) or at in seen { break }
      chain = chain + [nodes.get(f"{at}")?.raw]
      seen = seen + [at]
      current = nodes.get(f"{at}")?.parent
    }
    chain = [chain[chain.len() - 1 - index] for index in range(chain.len())]
  }
  var selected = chain
  if selected.is_empty() {
    var seen_messages: List[Str] = []
    for node_id in order {
      let raw = nodes.get(f"{node_id}")?.raw
      let payload = match json.decode(raw) {
        Ok(value) => value
        Err(_) => { continue }
      }
      if view.fields(payload) == null { continue }
      if let key = view.text_member(payload, "message_id") {
        if key in seen_messages { continue }
        seen_messages = seen_messages + [key]
      }
      selected = selected + [raw]
    }
  }
  var events: List[transcript.Event] = []
  for raw in selected {
    let payload = match json.decode(raw) {
      Ok(value) => value
      Err(_) => { continue }
    }
    if view.fields(payload) == null { continue }
    let timestamp = view.text_member(view.member(payload, "metadata"), "created_at")
    events = events + [transcript.event(view.text_member(payload, "role") ?? "assistant", .Message, view.text_of(view.member(payload, "content")),
                                        timestamp: timestamp)]
    for call in view.elements(view.member(payload, "tool_calls")) {
      if view.fields(call) == null { continue }
      events = events + [transcript.event("assistant", .ToolCall, transcript.tool_value(view.member(call, "arguments"))?, timestamp: timestamp,
                                          tool: view.text_member(call, "name") ?? "unknown")]
    }
  }
  var extent = [transcript.text_extent("kind", "sqlite")?, transcript.number_extent("messages", selected.len()),
                transcript.number_extent("nodes", nodes.len())]
  if let start = head { extent = extent + [transcript.number_extent("main_chain_id", start)] }
  let unknowns = if view.truthy(parent_value) { [] } else { ["parent session not recorded"] }
  Ok(transcript.finish(.Devin, identifier, database.display(), workspace, parent, relation_of(parent), events, extent, unknowns))
}

## Devin sessions are read from the transcript, or from the sessions database.
export proc devin(root: Path, identifier: Str) -> Result[transcript.Transcript, Error] {
  if let file = devin_transcript(root, identifier) { return devin_from_transcript(root, identifier, file) }
  let database = fp"{devin_directory(root)}/sessions.db"
  return Err(failed(f"no devin transcript or database for {identifier}")) when !is_file(database)
  devin_database(database, identifier)
}

## Antigravity sessions are read from the conversation directory.
export proc antigravity(root: Path, identifier: Str) -> Result[transcript.Transcript, Error] {
  let brain = fp"{environment_path("ANTIGRAVITY_HOME", fp"{root}/.gemini/antigravity-cli")}/brain"
  let directory = fp"{brain}/{identifier}"
  return Err(failed(f"no antigravity session {identifier} was found")) when !is_directory(directory)
  var file = fp"{directory}/.system_generated/logs/transcript_full.jsonl"
  if !is_file(file) { file = fp"{directory}/.system_generated/logs/transcript.jsonl" }
  return Err(failed(f"antigravity session {identifier} has no transcript")) when !is_file(file)
  let read = read_jsonl(file)?
  var events: List[transcript.Event] = []
  for record in read.records {
    let timestamp = view.text_member(record, "created_at")
    let kind = view.text_member(record, "type") ?? ""
    if kind == "USER_INPUT" {
      events = events + [transcript.event("user", .Message, view.text_of(view.member(record, "content")), timestamp: timestamp)]
    } else if kind == "PLANNER_RESPONSE" and view.text_member(record, "source") == "MODEL" {
      let content = view.text_of(view.member(record, "content"))
      if content != "" { events = events + [transcript.event("assistant", .Message, content, timestamp: timestamp)] }
      for call in view.elements(view.member(record, "tool_calls")) {
        if view.fields(call) == null { continue }
        let name = view.name_of(view.member(call, "name")) ?? "unknown"
        events = events + [transcript.event("assistant", .ToolCall, transcript.tool_value(view.member(call, "args"))?, timestamp: timestamp,
                                            tool: name.trim())]
      }
    } else if kind == "SYSTEM_MESSAGE" {
      events = events + [transcript.event("system", .System, view.text_of(view.member(record, "content")), timestamp: timestamp)]
    } else if kind == "TOOL_RESPONSE" {
      events = events + [transcript.event("tool", .ToolResult, view.text_of(view.member(record, "content")), timestamp: timestamp, status: "reported")]
    }
  }
  var parent: Str? = null
  for candidate in matches(brain, f"*/.system_generated/subagents/{identifier}.json")? {
    parent = candidate.dirname().dirname().dirname().basename()
    break
  }
  let relation: transcript.Relation = if parent == null { .Root } else { .Subagent }
  Ok(transcript.finish(.Antigravity, identifier, file.display(), null, parent, relation, events, read.extent,
                       ["workspace not recorded"] + (if parent == null { ["parent session not recorded"] } else { [] })))
}

## Read one session of the harness by its exact ID.
export proc read(harness: transcript.Harness, root: Path, identifier: Str) -> Result[transcript.Transcript, Error] {
  match harness {
    transcript.Claude => claude(root, identifier)
    transcript.Codex => codex(root, identifier)
    transcript.Pi => pi(root, identifier)
    transcript.Opencode => opencode(root, identifier)
    transcript.Devin => devin(root, identifier)
    transcript.Antigravity => antigravity(root, identifier)
  }
}
