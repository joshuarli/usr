##! Parse Codex JSONL and Antigravity stream-json event streams.

## Note recorded when Codex stops a turn due to the cybersecurity refusal filter.
export const PROVIDER_REFUSAL_NOTE = "Provider refused this turn (cybersecurity filter). This thread cannot be resumed; preserve the work and report the blocker; do not route around the refusal."

## Parsed event summary for one harness run.
export type ParsedEvents = {
  thread_id: Str?,
  conversation_id: Str?,
  terminal_event: Str?,
  execution_status: Str,
  detail: Str?,
  resumable: Bool,
  note: Str?,
  last_message: Str?,
}

## Read a non-empty string field, or null.
export proc opt_str(table: Map[Any], key: Str) -> Str? {
  match table.get(key) {
    Ok(value) => match value.require(Str) {
      Ok(text) => if text != "" { text } else { null }
      Err(_) => null
    }
    Err(_) => null
  }
}

## Read an object field, or null.
export proc opt_map(table: Map[Any], key: Str) -> Map[Any]? {
  match table.get(key) {
    Ok(value) => match value.require(Map[Any]) {
      Ok(found) => found
      Err(_) => null
    }
    Err(_) => null
  }
}

pure is_cybersecurity_refusal(message: Str) -> Bool {
  "flagged for possible cybersecurity risk" in message.lower()
}

proc parse_codex(text: Str, exit_code: Int?, transport_state: Str) -> ParsedEvents {
  var thread_id: Str? = null
  var terminal_event: Str? = null
  var terminal_error: Str? = null
  var late_error: Str? = null
  var refused_message: Str? = null
  var last_message: Str? = null
  var saw_turn_after_complete = false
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
    let kind = opt_str(decoded, "type") ?? ""
    if kind == "thread.started" {
      if let found = opt_str(decoded, "thread_id") { thread_id = found }
    } else if kind == "turn.started" {
      if terminal_event == "turn.completed" { saw_turn_after_complete = true }
    } else if kind == "item.completed" {
      if let item = opt_map(decoded, "item") {
        let item_type = opt_str(item, "type") ?? ""
        if item_type == "agent_message" {
          if let msg = opt_str(item, "text") { last_message = msg }
        }
      }
    } else if kind == "turn.completed" {
      terminal_event = "turn.completed"
      terminal_error = null
      late_error = null
      saw_turn_after_complete = false
    } else if kind == "turn.failed" {
      terminal_event = "turn.failed"
      saw_turn_after_complete = false
      var message: Str? = null
      if let err_obj = opt_map(decoded, "error") {
        message = opt_str(err_obj, "message")
      }
      if message == null { message = opt_str(decoded, "message") }
      terminal_error = message ?? "turn.failed"
      if let msg = message {
        if is_cybersecurity_refusal(msg) { refused_message = msg }
      }
    } else if kind == "error" {
      var message = opt_str(decoded, "message")
      if message == null {
        if let err_obj = opt_map(decoded, "error") { message = opt_str(err_obj, "message") }
      }
      if let msg = message {
        late_error = msg
        if is_cybersecurity_refusal(msg) { refused_message = msg }
      }
    }
  }
  if let refused = refused_message {
    return ParsedEvents(
      thread_id: thread_id,
      conversation_id: null,
      terminal_event: terminal_event ?? "turn.failed",
      execution_status: "provider-refused",
      detail: refused,
      resumable: false,
      note: PROVIDER_REFUSAL_NOTE,
      last_message: last_message,
    )
  }
  if transport_state == "running" {
    return ParsedEvents(
      thread_id: thread_id,
      conversation_id: null,
      terminal_event: terminal_event,
      execution_status: "running",
      detail: null,
      resumable: true,
      note: null,
      last_message: last_message,
    )
  }
  if transport_state == "timed-out" {
    return ParsedEvents(
      thread_id: thread_id,
      conversation_id: null,
      terminal_event: terminal_event,
      execution_status: "failed",
      detail: "process timed out",
      resumable: thread_id != null,
      note: null,
      last_message: last_message,
    )
  }
  if terminal_event == "turn.failed" {
    return ParsedEvents(
      thread_id: thread_id,
      conversation_id: null,
      terminal_event: "turn.failed",
      execution_status: "failed",
      detail: terminal_error,
      resumable: thread_id != null,
      note: null,
      last_message: last_message,
    )
  }
  if terminal_event == "turn.completed" {
    if late_error != null {
      return ParsedEvents(
        thread_id: thread_id,
        conversation_id: null,
        terminal_event: "turn.completed",
        execution_status: "failed",
        detail: late_error,
        resumable: thread_id != null,
        note: null,
        last_message: last_message,
      )
    }
    if saw_turn_after_complete {
      return ParsedEvents(
        thread_id: thread_id,
        conversation_id: null,
        terminal_event: "turn.completed",
        execution_status: "unknown",
        detail: "a subsequent turn started without a terminal event",
        resumable: thread_id != null,
        note: null,
        last_message: last_message,
      )
    }
    if let code = exit_code {
      if code != 0 {
        return ParsedEvents(
          thread_id: thread_id,
          conversation_id: null,
          terminal_event: "turn.completed",
          execution_status: "failed",
          detail: f"codex exited with status {code}",
          resumable: thread_id != null,
          note: null,
          last_message: last_message,
        )
      }
    }
    return ParsedEvents(
      thread_id: thread_id,
      conversation_id: null,
      terminal_event: "turn.completed",
      execution_status: "succeeded",
      detail: null,
      resumable: thread_id != null,
      note: null,
      last_message: last_message,
    )
  }
  if let code = exit_code {
    if code != 0 {
      return ParsedEvents(
        thread_id: thread_id,
        conversation_id: null,
        terminal_event: null,
        execution_status: "failed",
        detail: late_error ?? f"codex exited with status {code} without a terminal event",
        resumable: thread_id != null,
        note: null,
        last_message: last_message,
      )
    }
  }
  ParsedEvents(
    thread_id: thread_id,
    conversation_id: null,
    terminal_event: null,
    execution_status: "unknown",
    detail: "no terminal codex event observed",
    resumable: thread_id != null,
    note: null,
    last_message: last_message,
  )
}

proc parse_agy(text: Str, exit_code: Int?, transport_state: Str) -> ParsedEvents {
  var conversation_id: Str? = null
  var terminal_event: Str? = null
  var result_status: Str? = null
  var result_error: Str? = null
  var last_message: Str? = null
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
    let event_name = opt_str(decoded, "event") ?? opt_str(decoded, "type") ?? ""
    if let cid = opt_str(decoded, "conversation_id") { conversation_id = cid }
    if event_name == "init" {
      if let init_obj = opt_map(decoded, "init") {
        if let cid = opt_str(init_obj, "conversation_id") { conversation_id = cid }
      }
    } else if event_name == "step_update" {
      if let step = opt_map(decoded, "step_update") {
        if let cid = opt_str(step, "conversation_id") { conversation_id = cid }
      }
    } else if event_name == "result" {
      if let res = opt_map(decoded, "result") {
        if let cid = opt_str(res, "conversation_id") { conversation_id = cid }
        let status = opt_str(res, "status") ?? "UNKNOWN"
        result_status = status
        terminal_event = f"result:{status}"
        if let response = opt_str(res, "response") { last_message = response }
        let err_field = opt_str(res, "error")
        result_error = if err_field != null { err_field } else { opt_str(res, "message") }
      } else {
        let status = opt_str(decoded, "status") ?? "UNKNOWN"
        result_status = status
        terminal_event = f"result:{status}"
        if let response = opt_str(decoded, "response") { last_message = response }
        let err_field = opt_str(decoded, "error")
        result_error = if err_field != null { err_field } else { opt_str(decoded, "message") }
      }
    }
  }
  if transport_state == "running" {
    return ParsedEvents(
      thread_id: null,
      conversation_id: conversation_id,
      terminal_event: terminal_event,
      execution_status: "running",
      detail: null,
      resumable: true,
      note: null,
      last_message: last_message,
    )
  }
  if transport_state == "timed-out" {
    return ParsedEvents(
      thread_id: null,
      conversation_id: conversation_id,
      terminal_event: terminal_event,
      execution_status: "failed",
      detail: "process timed out",
      resumable: conversation_id != null,
      note: null,
      last_message: last_message,
    )
  }
  if let status = result_status {
    if status == "SUCCESS" {
      if let code = exit_code {
        if code != 0 {
          return ParsedEvents(
            thread_id: null,
            conversation_id: conversation_id,
            terminal_event: terminal_event,
            execution_status: "failed",
            detail: f"agy exited with status {code}",
            resumable: conversation_id != null,
            note: null,
            last_message: last_message,
          )
        }
      }
      return ParsedEvents(
        thread_id: null,
        conversation_id: conversation_id,
        terminal_event: terminal_event,
        execution_status: "succeeded",
        detail: null,
        resumable: conversation_id != null,
        note: null,
        last_message: last_message,
      )
    }
    return ParsedEvents(
      thread_id: null,
      conversation_id: conversation_id,
      terminal_event: terminal_event,
      execution_status: "failed",
      detail: result_error ?? f"agy result status: {status}",
      resumable: conversation_id != null,
      note: null,
      last_message: last_message,
    )
  }
  if let code = exit_code {
    if code != 0 {
      return ParsedEvents(
        thread_id: null,
        conversation_id: conversation_id,
        terminal_event: null,
        execution_status: "failed",
        detail: f"agy exited with status {code} without a result event",
        resumable: conversation_id != null,
        note: null,
        last_message: last_message,
      )
    }
  }
  ParsedEvents(
    thread_id: null,
    conversation_id: conversation_id,
    terminal_event: null,
    execution_status: "unknown",
    detail: "no terminal agy result event observed",
    resumable: conversation_id != null,
    note: null,
    last_message: last_message,
  )
}

## Parse a Codex or agy event stream and classify completion state.
export proc parse(harness: Str, text: Str, exit_code: Int?, transport_state: Str) -> ParsedEvents {
  if harness == "codex" {
    return parse_codex(text, exit_code, transport_state)
  }
  parse_agy(text, exit_code, transport_state)
}
