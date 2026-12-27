##! Parse Claude Code stream-json events and classify the end of a lane's turn.

use events
use record

## Execution status for a turn that ended while background work was outstanding.
export const BACKGROUND_STATUS = "ended-with-background-work"

## Phrases that mark a final message as waiting on outstanding work. A fixed list of substrings, not a judgment.
export const WAITING_PHRASES = [
  "waiting for",
  "waiting on",
  "still running",
  "in the background",
  "will check back",
  "will report back",
  "check back later",
]

# How much of the end of the final message the waiting phrases are searched in.
const TAIL_CHARS = 300

## What one turn's stream says: its session, model and tools, and its last result event.
export type StreamView = {
  session_id: Str?,
  model: Str?,
  tools: List[Str],
  saw_result: Bool,
  result_error: Bool,
  result_subtype: Str?,
  result_text: Str?,
  turn_open: Bool,
}

## Background processes found in the lane's process group when the turn ended.
export type Background = {
  count: Int,
  detail: Str?,
}

## No background processes.
export const NO_BACKGROUND = Background(count: 0, detail: null)

proc opt_bool(table: Map[Any], key: Str) -> Bool {
  match table.get(key) {
    Ok(value) => match value.require(Bool) {
      Ok(flag) => flag
      Err(_) => false
    }
    Err(_) => false
  }
}

## Read the init and result events of one turn's stream-json log.
export proc parse(text: Str) -> StreamView {
  var session_id: Str? = null
  var model: Str? = null
  var tools: List[Str] = []
  var saw_result = false
  var result_error = false
  var result_subtype: Str? = null
  var result_text: Str? = null
  var turn_open = false
  for line in text.lines() {
    let trimmed = line.trim()
    if trimmed == "" or !trimmed.starts_with("{") { continue }
    let decoded = match json.decode(trimmed) {
      Ok(value) => match value.require(Map[Any]) {
        Ok(table) => table
        Err(_) => { continue }
      }
      Err(_) => { continue }
    }
    let kind = events.opt_str(decoded, "type") ?? ""
    let subtype = events.opt_str(decoded, "subtype") ?? ""
    if kind == "system" and subtype == "init" {
      if let found = events.opt_str(decoded, "session_id") { session_id = found }
      if let found = events.opt_str(decoded, "model") { model = found }
      if let Ok(listed) = (decoded.get("tools") ?? null).require(List[Str]) { tools += listed }
      turn_open = true
    } else if kind == "result" {
      if let found = events.opt_str(decoded, "session_id") { session_id = found }
      saw_result = true
      result_error = opt_bool(decoded, "is_error") or (subtype != "" and subtype != "success")
      result_subtype = if subtype != "" { subtype } else { null }
      result_text = events.opt_str(decoded, "result")
      turn_open = false
    }
  }
  StreamView(
    session_id: session_id,
    model: model,
    tools: tools,
    saw_result: saw_result,
    result_error: result_error,
    result_subtype: result_subtype,
    result_text: result_text,
    turn_open: turn_open,
  )
}

## What is wrong with the tools of a turn that may use only those of the named MCP servers, or null.
export pure tools_problem(view: StreamView, servers: List[Str]) -> Str? {
  if view.session_id == null { return null }
  let allowed = [f"mcp__{server}__" for server in servers]
  let others = [tool for tool in view.tools if !(allowed |> any { |prefix| tool.starts_with(prefix) })]
  if !others.is_empty() { return f"the agent had tools besides those of --only-mcp: {others.join(", ")}" }
  for prefix in allowed {
    if !(view.tools |> any { |tool| tool.starts_with(prefix) }) { return f"the agent got no {prefix} tools, so that MCP server did not start" }
  }
  null
}

## The first waiting phrase in the tail of message, or null.
export proc waiting_phrase(message: Str) -> Str? {
  let lower = message.lower()
  let size = lower.count_chars()
  let tail = if size > TAIL_CHARS { lower[size - TAIL_CHARS..size] } else { lower }
  for phrase in WAITING_PHRASES {
    if phrase in tail { return phrase }
  }
  null
}

## Classify a turn from process state first: transport, exit code, the result event, then background work.
## has_session says the lane has a session id (from any turn), which is what makes it resumable.
export proc classify(view: StreamView, exit_code: Int?, transport_state: Str, background: Background, has_session: Bool) -> record.Execution {
  let resumable = has_session
  if transport_state == "running" {
    return record.Execution(status: "running", detail: null, resumable: true, note: null)
  }
  if let code = exit_code {
    if code != 0 {
      let reason = if view.result_error { view.result_text } else { null }
      return record.Execution(status: "failed", detail: reason ?? f"claude exited with status {code}", resumable: resumable, note: null)
    }
  } else {
    return record.Execution(status: "unknown", detail: "the lane ended without recording an exit code", resumable: resumable, note: null)
  }
  if !view.saw_result {
    return record.Execution(status: "unknown", detail: "claude exited 0 without a result event", resumable: resumable, note: null)
  }
  if view.result_error {
    let reason = view.result_text ?? view.result_subtype ?? "claude reported an error result"
    return record.Execution(status: "failed", detail: reason, resumable: resumable, note: null)
  }
  if background.count > 0 {
    let listing = background.detail ?? ""
    return record.Execution(
      status: BACKGROUND_STATUS,
      detail: f"{background.count} process(es) still running in the lane's process group when the turn ended: {listing}",
      resumable: resumable,
      note: "Continue the lane with: agent-run resume RUN_DIR --continue",
    )
  }
  if let message = view.result_text {
    if let phrase = waiting_phrase(message) {
      return record.Execution(
        status: BACKGROUND_STATUS,
        detail: f"the final message says the lane is waiting (matched: {phrase})",
        resumable: resumable,
        note: "Continue the lane with: agent-run resume RUN_DIR --continue",
      )
    }
  }
  record.Execution(status: "succeeded", detail: null, resumable: resumable, note: null)
}
