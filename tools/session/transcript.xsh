##! The normalized session record: events, extent, lineage and the JSON the inspector prints.

use view

## The record schema version.
export const SCHEMA = 1
## The most characters kept cursor one event text.
export const TEXT_LIMIT = 20000
## The most characters kept cursor one tool input.
export const TOOL_LIMIT = 4000

## An unreadable, mismatched or unsafe session. Invalid is a usage error; Failed is an operational one.
export error SessionError = Invalid(message: Str) | Failed(message: Str)

## What an event records.
export enum Kind: Str { Message = "message", ToolCall = "tool_call", ToolResult = "tool_result", Summary = "summary", System = "system", CompactionEntry = "compaction" }

## How a session relates to the one that started it.
export enum Relation: Str { Root = "root", Child = "child", Subagent = "subagent", Compacted = "compaction" }

## The harnesses a reader exists for.
export enum Harness: Str { Claude = "claude", Codex = "codex", Pi = "pi", Opencode = "opencode", Devin = "devin", Antigravity = "antigravity", Fx = "fx", Xfx = "xfx", Xd = "xd" }

## One JSON object member whose value is already encoded.
export type Member = {name: Str, encoded: Str}

## One conversation event; absent optional fields are not printed.
export type Event = {role: Str, kind: Kind, text: Str, truncated: Bool, timestamp: Str?, tool: Str?, call_id: Str?,
                     status: Str?, script: Bool, committed: Bool?}

## One normalized session.
export type Transcript = {harness: Harness, id: Str, workspace: Str?, transcript: Str, extent: List[Member], parent_id: Str?,
                      relation: Relation, agent_id: Str?, events: List[Event], unknowns: List[Str], store_root: Str?,
                      provenance: Str?, producer: Any?, resumed_from: Str?, worktree: Str?, created_at: Str?,
                      updated_at: Str?, usage: List[Any]?, tool_calls: List[Any]?, skills: List[Any]?,
                      lifecycle: List[Any]?, xd: List[Any]?, xd_error: Str?}

## Text capped at the limit, with a marker when it was cut.
export type Capped = {text: Str, truncated: Bool}

## Cap text at a character limit, appending a marker when it was cut.
export proc cap(value: Str, limit: Int) -> Capped {
  if value.count_chars() <= limit { return Capped(text: value, truncated: false) }
  Capped(text: value[0..limit] + "\n[truncated]", truncated: true)
}

pure kind_name(kind: Kind) -> Str {
  match kind {
    Message => "message"
    ToolCall => "tool_call"
    ToolResult => "tool_result"
    Summary => "summary"
    System => "system"
    CompactionEntry => "compaction"
  }
}

pure relation_name(relation: Relation) -> Str {
  match relation {
    Root => "root"
    Child => "child"
    Subagent => "subagent"
    Compacted => "compaction"
  }
}

## The name a harness is addressed by.
export pure harness_name(harness: Harness) -> Str {
  match harness {
    Claude => "claude"
    Codex => "codex"
    Pi => "pi"
    Opencode => "opencode"
    Devin => "devin"
    Antigravity => "antigravity"
    Fx => "fx"
    Xfx => "xfx"
    Xd => "xd"
  }
}

proc nonempty(value: Str?) -> Str? {
  if let text = value { if text != "" { text } else { null } } else { null }
}

## Build an event, capping its text at the text limit.
export proc event(role: Str, kind: Kind, text: Str, timestamp: Str? = null, tool: Str? = null, call_id: Str? = null,
                  status: Str? = null, script: Bool = false, truncated: Bool = false, committed: Bool? = null) -> Event {
  let capped = cap(text, TEXT_LIMIT)
  Event(role: role, kind: kind, text: capped.text, truncated: capped.truncated or truncated, timestamp: nonempty(timestamp),
        tool: nonempty(tool), call_id: nonempty(call_id), status: nonempty(status), script: script, committed: committed)
}

const NON_PRINTABLE = rx"[^\x00-\x7e]"
const NON_PRINTABLE_RUN = rx"[^\x00-\x7e]+"
const HEX = "0123456789abcdef"

pure code_point(character: Str) -> Int {
  let first = character.byte_at(0) ?? 0
  let second = character.byte_at(1) ?? 0
  let third = character.byte_at(2) ?? 0
  let fourth = character.byte_at(3) ?? 0
  if first < 128 { return first }
  if first < 224 { return first.bit_and(31) * 64 + second.bit_and(63) }
  if first < 240 { return first.bit_and(15) * 4096 + second.bit_and(63) * 64 + third.bit_and(63) }
  first.bit_and(7) * 262144 + second.bit_and(63) * 4096 + third.bit_and(63) * 64 + fourth.bit_and(63)
}

pure hex_unit(unit: Int) -> Str {
  let digits = [unit / 4096, unit / 256 % 16, unit / 16 % 16, unit % 16]
  "\\u" + [HEX[digit..digit + 1] for digit in digits].join(separator: "")
}

pure escape_span(span: Str) -> Str {
  var out = ""
  for character in span {
    let point = code_point(character)
    if point < 65536 {
      out = out + hex_unit(point)
    } else {
      let offset = point - 65536
      out = out + hex_unit(55296 + offset / 1024) + hex_unit(56320 + offset % 1024)
    }
  }
  out
}

## A JSON string literal as Python's json.dumps writes it: ASCII only, with every other character escaped.
export proc quote(value: Str) -> Result[Str, Error] {
  let encoded = json.encode(value)?
  if !NON_PRINTABLE.matches(encoded) { return Ok(encoded) }
  var out = ""
  var cursor = 0
  for found in NON_PRINTABLE_RUN.find(encoded) {
    out = out + encoded.byte_slice(cursor, found.start - cursor) + escape_span(found.text)
    cursor = found.end
  }
  Ok(out + encoded.byte_slice(cursor))
}

proc flat(value: Any, limit: Int) -> Result[Str, Error] {
  if value == null { return Ok("null") }
  if view.string(value) != null {
    let text = view.string(value) ?? ""
    return quote(if text.count_chars() > limit { text[0..limit] } else { text })
  }
  if value is Bool { return Ok(if view.is_true(value) { "true" } else { "false" }) }
  if value is Int or value is Float { return Ok(json.encode(value)?) }
  if value is List[Any] {
    var out = "["
    var separator = ""
    for item in view.elements(value) {
      if out.byte_len() > limit { break }
      out = out + separator + flat(item, limit - out.byte_len())?
      separator = ", "
    }
    return Ok(out + "]")
  }
  var out = "{"
  var separator = ""
  if let members = view.fields(value) {
    for {key: name, value: item} in members {
      if out.byte_len() > limit { break }
      out = out + separator + quote(name)? + ": " + flat(item, limit - out.byte_len())?
      separator = ", "
    }
  }
  Ok(out + "}")
}

## Tool input as Python's sorted, ASCII-escaped JSON, capped at the tool limit.
export proc tool_value(value: Any) -> Result[Str, Error] {
  var decoded = value
  if let text = view.string(value) {
    match json.decode(text) {
      Ok(parsed) => { decoded = parsed }
      Err(_) => { return Ok(cap(text, TOOL_LIMIT).text) }
    }
  }
  Ok(cap(flat(decoded, TOOL_LIMIT)?, TOOL_LIMIT).text)
}

## Finish a record: add the unknowns every reader shares and index the events.
export proc finish(harness: Harness, id: Str, transcript: Str, workspace: Str?, parent_id: Str?, relation: Relation,
                   events: List[Event], extent: List[Member], unknowns: List[Str], agent_id: Str? = null) -> Transcript {
  var found = unknowns
  if workspace == null { found = found + ["workspace not recorded"] }
  if events.is_empty() { found = found + ["no conversation events recognized"] }
  if [item for item in events if item.timestamp != null].is_empty() { found = found + ["timestamps not recorded"] }
  found = found + ["token and cost usage not extracted"]
  var unique: List[Str] = []
  for entry in found {
    if !(entry in unique) { unique = unique + [entry] }
  }
  Transcript(harness: harness, id: id, workspace: workspace, transcript: transcript, extent: extent, parent_id: parent_id,
         relation: relation, agent_id: agent_id, events: events, unknowns: unique, store_root: null, provenance: null,
         producer: null, resumed_from: null, worktree: null, created_at: null, updated_at: null, usage: null,
         tool_calls: null, skills: null, lifecycle: null, xd: null, xd_error: null)
}

## Finish an observation-backed record whose usage is explicit rather than unknown.
export proc observed(harness: Harness, id: Str, transcript: Str, workspace: Str?, parent_id: Str?, relation: Relation,
                     events: List[Event], extent: List[Member], unknowns: List[Str], store_root: Str?, provenance: Str?,
                     producer: Any?, resumed_from: Str?, worktree: Str?, created_at: Str?, updated_at: Str?,
                     usage: List[Any], tool_calls: List[Any], skills: List[Any], lifecycle: List[Any],
                     xd: List[Any], xd_error: Str?, usage_unknown: Str?) -> Transcript {
  var found = unknowns
  if workspace == null { found = found + ["workspace not recorded"] }
  if events.is_empty() { found = found + ["no conversation events recognized"] }
  if [item for item in events if item.timestamp != null].is_empty() { found = found + ["timestamps not recorded"] }
  if let note = usage_unknown { found = found + [note] }
  var unique: List[Str] = []
  for entry in found {
    if !(entry in unique) { unique = unique + [entry] }
  }
  Transcript(harness: harness, id: id, workspace: workspace, transcript: transcript, extent: extent, parent_id: parent_id,
         relation: relation, agent_id: null, events: events, unknowns: unique, store_root: store_root,
         provenance: provenance, producer: producer, resumed_from: resumed_from, worktree: worktree,
         created_at: created_at, updated_at: updated_at, usage: usage, tool_calls: tool_calls, skills: skills,
         lifecycle: lifecycle, xd: xd, xd_error: xd_error)
}

proc padding(width: Int) -> Str {
  [" " for index in range(width)].join(separator: "")
}

proc array(items: List[Str], indent: Int) -> Str {
  if items.is_empty() { return "[]" }
  let pad = padding(indent + 2)
  "[\n" + pad + items.join(separator: ",\n" + pad) + "\n" + padding(indent) + "]"
}

proc object(items: List[Member], indent: Int) -> Str {
  if items.is_empty() { return "{}" }
  let pad = padding(indent + 2)
  let rows = [f"\"{item.name}\": {item.encoded}" for item in items]
  "{\n" + pad + rows.join(separator: ",\n" + pad) + "\n" + padding(indent) + "}"
}

proc optional(value: Str?) -> Result[Str, Error] {
  if let text = value { quote(text) } else { Ok("null") }
}

## An extent member for a string value.
export proc text_extent(name: Str, value: Str) -> Result[Member, Error] {
  Ok(Member(name: name, encoded: quote(value)?))
}

## An extent member for an integer value.
export pure number_extent(name: Str, value: Int) -> Member {
  Member(name: name, encoded: f"{value}")
}

## An extent member for a Boolean value.
export pure flag_extent(name: Str, value: Bool) -> Member {
  Member(name: name, encoded: if value { "true" } else { "false" })
}

proc event_object(index: Int, item: Event, indent: Int) -> Result[Str, Error] {
  var members = [number_extent("index", index), text_extent("role", item.role)?, text_extent("kind", kind_name(item.kind))?]
  if item.text != "" { members = members + [text_extent("text", item.text)?] }
  if item.truncated { members = members + [flag_extent("truncated", true)] }
  for pair in [{name: "timestamp", value: item.timestamp}, {name: "tool", value: item.tool},
               {name: "call_id", value: item.call_id}, {name: "status", value: item.status}] {
    if let text = pair.value { members = members + [text_extent(pair.name, text)?] }
  }
  if item.script { members = members + [text_extent("origin", "script")?] }
  if let committed = item.committed { members = members + [flag_extent("committed", committed)] }
  Ok(object(members, indent))
}

## The record as the inspector prints it with --json: indent two, members in the order Python wrote them.
export proc render(item: Transcript) -> Result[Str, Error] {
  var session_members = [Member(name: "id", encoded: quote(item.id)?), Member(name: "workspace", encoded: optional(item.workspace)?),
                         Member(name: "transcript", encoded: quote(item.transcript)?),
                         Member(name: "extent", encoded: object(item.extent, 4))]
  if let place = item.worktree { session_members = session_members + [Member(name: "worktree", encoded: quote(place)?)] }
  if let root = item.store_root { session_members = session_members + [Member(name: "store_root", encoded: quote(root)?)] }
  if let provenance = item.provenance { session_members = session_members + [Member(name: "provenance", encoded: quote(provenance)?)] }
  if let producer = item.producer { session_members = session_members + [Member(name: "producer", encoded: json.encode(producer)?)] }
  if let created = item.created_at { session_members = session_members + [Member(name: "created_at", encoded: quote(created)?)] }
  if let updated = item.updated_at { session_members = session_members + [Member(name: "updated_at", encoded: quote(updated)?)] }
  let session = object(session_members, 2)
  var lineage_members = [Member(name: "parent_id", encoded: optional(item.parent_id)?),
                         Member(name: "relation", encoded: quote(relation_name(item.relation))?),
                         Member(name: "agent_id", encoded: optional(item.agent_id)?)]
  if let prior = item.resumed_from { lineage_members = lineage_members + [Member(name: "resumed_from", encoded: quote(prior)?)] }
  let lineage = object(lineage_members, 2)
  var rows: List[Str] = []
  for index in range(item.events.len()) {
    rows = rows + [event_object(index, item.events[index], 4)?]
  }
  let unknowns = array([quote(entry)? for entry in item.unknowns], 2)
  var top = [number_extent("schema", SCHEMA), Member(name: "harness", encoded: quote(harness_name(item.harness))?),
             Member(name: "session", encoded: session), Member(name: "lineage", encoded: lineage),
             Member(name: "events", encoded: array(rows, 2)), Member(name: "unknowns", encoded: unknowns)]
  if let usage = item.usage { top = top + [Member(name: "usage", encoded: json.encode(usage)?)] }
  if let calls = item.tool_calls { top = top + [Member(name: "tool_calls", encoded: json.encode(calls)?)] }
  if let skills = item.skills { top = top + [Member(name: "skills", encoded: json.encode(skills)?)] }
  if let lifecycle = item.lifecycle { top = top + [Member(name: "lifecycle", encoded: json.encode(lifecycle)?)] }
  if let xd = item.xd { top = top + [Member(name: "xd", encoded: json.encode(xd)?)] }
  if let error = item.xd_error { top = top + [Member(name: "xd_error", encoded: quote(error)?)] }
  Ok(object(top, 0))
}
