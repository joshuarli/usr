##! Internal worker process that performs one locked hub write.

use mail_lib
use mail_store
use mail_json

proc emit_response(response: Map[Any]) {
  match mail_json.compact(response) {
    Ok(text) => print $text
    Err(_) => print r"""{"ok":false,"error_kind":"hostio","error_message":"encode failed","result":null,"roster":{},"roster_saved":false}"""
  }
}

proc failure_response(kind: Str, message: Str) -> Map[Any] {
  var response: Map[Any] = {}
  response["ok"] = false
  response["result"] = null
  response["error_kind"] = kind
  response["error_message"] = message
  response["roster"] = {}
  response["roster_saved"] = false
  response
}

proc worker_main() -> Int {
  let input = match io.stdin_bytes() {
    Ok(data) => data
    Err(failure) => {
      emit_response(failure_response("hostio", f"{failure.message}"))
      return 0
    }
  }
  let text = match input.utf8() {
    Ok(value) => value
    Err(_) => {
      emit_response(failure_response("invalid", "invalid request"))
      return 0
    }
  }
  let parsed = match mail_lib.decode_json_text(text) {
    Ok(value) => value
    Err(failure) => {
      emit_response(failure_response("invalid", f"{failure.message}"))
      return 0
    }
  }
  let request = match mail_lib.as_map(parsed) {
    Ok(map) => map
    Err(failure) => {
      emit_response(failure_response("invalid", f"{failure.message}"))
      return 0
    }
  }
  let root_text = match mail_lib.string_field(request, "root") {
    Ok(value) => value
    Err(failure) => {
      emit_response(failure_response("invalid", f"{failure.message}"))
      return 0
    }
  }
  let host = match mail_lib.string_field(request, "host") {
    Ok(value) => value
    Err(failure) => {
      emit_response(failure_response("invalid", f"{failure.message}"))
      return 0
    }
  }
  let data_value = match mail_lib.required_field(request, "data") {
    Ok(value) => value
    Err(failure) => {
      emit_response(failure_response("invalid", f"{failure.message}"))
      return 0
    }
  }
  let data = match mail_lib.as_map(data_value) {
    Ok(map) => map
    Err(failure) => {
      emit_response(failure_response("invalid", f"{failure.message}"))
      return 0
    }
  }
  let roster_raw = mail_lib.field_or(request, "roster", null)
  let roster = match mail_store.roster_from_json_value(roster_raw) {
    Ok(value) => value
    Err(failure) => {
      emit_response(failure_response("invalid", f"{failure.message}"))
      return 0
    }
  }
  let due_value = mail_lib.field_or(request, "roster_due", false)
  let roster_due = if due_value is Bool {
    match due_value.require(Bool) {
      Ok(flag) => flag
      Err(_) => false
    }
  } else {
    false
  }
  let delay_value = mail_lib.field_or(request, "delay_ms", 0)
  let delay_ms = match mail_lib.as_int(delay_value, "delay_ms") {
    Ok(value) => value
    Err(_) => 0
  }
  match mail_store.store_write_outcome(Path(root_text), host, data, roster, roster_due, delay_ms) {
    Ok(outcome) => {
      var response: Map[Any] = {}
      response["ok"] = outcome.ok
      response["result"] = outcome.result
      response["error_kind"] = outcome.error_kind
      response["error_message"] = outcome.error_message
      response["roster"] = mail_store.roster_to_value(outcome.roster)
      response["roster_saved"] = outcome.roster_saved
      emit_response(response)
      0
    }
    Err(failure) => {
      emit_response(failure_response("hostio", f"{failure.message}"))
      0
    }
  }
}

exit worker_main()
