##! Strict JSON input and ordered compact output shared by the decide modules.

use sync_json_text

## A rejected request, brief or dataset. The message is the stable reason code.
export error InvalidInput = Reason

## A provider answer that fails validation.
export error InvalidProvider = Response

## The deepest accepted nesting of objects and arrays.
export const MAX_JSON_DEPTH = 32

## The single-line maintainer footer, as the Python tool printed it.
export const FOOTER = """Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""

## An InvalidInput carrying one reason code.
export pure rejected(reason: Str) -> Error {
  InvalidInput.Reason(reason)
}

## A provider failure with no detail, so nothing private can leak.
export pure provider_rejected() -> Error {
  InvalidProvider.Response("invalid_provider_response")
}

## True when the decoded value is a string.
export pure is_str(value: Any) -> Bool {
  value.require(Str) is Ok(_)
}

## True when the decoded value is a boolean.
export pure is_bool(value: Any) -> Bool {
  value.require(Bool) is Ok(_)
}

## True when the decoded value is an integer (a decoded 1.0 is already an integer).
export pure is_int(value: Any) -> Bool {
  value.require(Int) is Ok(_)
}

## A finite JSON number; decoding already refused NaN and the infinities.
export pure is_number(value: Any) -> Bool {
  value.require(Int) is Ok(_) or value.require(Float) is Ok(_)
}

## True when the decoded value is an object.
export pure is_map(value: Any) -> Bool {
  value.require(Map[Any]) is Ok(_)
}

## True when the decoded value is an array.
export pure is_list(value: Any) -> Bool {
  value.require(List[Any]) is Ok(_)
}

## The object, or an empty one when the value is not an object.
export pure as_map(value: Any) -> Map[Any] {
  value.require(Map[Any]) ?? {}
}

## The array, or an empty one when the value is not an array.
export pure as_list(value: Any) -> List[Any] {
  value.require(List[Any]) ?? []
}

## The string, or an empty one when the value is not a string.
export pure as_str(value: Any) -> Str {
  value.require(Str) ?? ""
}

## A decoded number as a Float.
export pure as_float(value: Any) -> Float {
  match value.require(Int) {
    Ok(whole) => whole.float()
    Err(_) => value.require(Float) ?? 0.0
  }
}

## An object member, or null when it is absent.
export pure get(table: Map[Any], key: Str) -> Any {
  table.get(key) ?? null
}

## True when the map has exactly these keys.
export pure has_keys(table: Map[Any], keys: List[Str]) -> Bool {
  table.keys() == keys.to_set().to_list()
}

## True when every key of the map is in the list.
export pure only_keys(table: Map[Any], keys: List[Str]) -> Bool {
  [key for key in table.keys() if !(key in keys)].is_empty()
}

pure within_depth(value: Any, depth: Int) -> Bool {
  if depth > MAX_JSON_DEPTH { return false }
  match value.require(Map[Any]) {
    Ok(table) => return [child for child in table.values() if !within_depth(child, depth + 1)].is_empty()
    Err(_) => {}
  }
  match value.require(List[Any]) {
    Ok(items) => return [child for child in items if !within_depth(child, depth + 1)].is_empty()
    Err(_) => {}
  }
  true
}

## Reject a document nested deeper than MAX_JSON_DEPTH, counting the outermost container as depth one.
export proc check_depth(value: Any) -> Result[Unit, Error] {
  return Err(rejected("nesting_too_deep")) when !within_depth(value, 1)
  Ok()
}

## Decode UTF-8 JSON with Python's strictness: no NaN, no repeated key, no lone surrogate, no non-finite number.
export proc parse_json_bytes(data: Bytes) -> Result[Any, Error] {
  let text = match data.utf8() {
    Ok(decoded) => decoded
    Err(_) => { return Err(rejected("invalid_json")) }
  }
  match json.decode(text) {
    Ok(value) => Ok(value)
    Err(_) => Err(rejected("invalid_json"))
  }
}

pure hex4(code: Int) -> Str {
  const digits = "0123456789abcdef"
  var out = ""
  var rest = code
  for place in range(4) {
    let digit = rest % 16
    out = digits[digit..digit + 1] + out
    rest = rest / 16
  }
  out
}

## Quote text as Python's json.dumps does with ensure_ascii off.
export proc quote(text: Str) -> Result[Str, Error] {
  let plain = regex.compile("^[^\"\\\\\u{0}-\u{1f}]*$")?
  return Ok("\"" + text + "\"") when plain.matches(text)
  var out = "\""
  for char in text.split("") {
    out += match char {
      "\"" => "\\\""
      "\\" => "\\\\"
      "\n" => "\\n"
      "\r" => "\\r"
      "\t" => "\\t"
      "\u{8}" => "\\b"
      "\u{c}" => "\\f"
      else => {
        let raw = bytes.from_text(char)
        if raw.len() == 1 and (raw.byte_at(0) ?? 255) < 32 { "\\u" + hex4(raw.byte_at(0) ?? 0) } else { char }
      }
    }
  }
  Ok(out + "\"")
}

## Render tokens as compact JSON in document order, as json.dumps with separators (",", ":") does.
export proc compact_tokens(found: List[sync_json_text.Token]) -> Result[Str, Error] {
  var out = ""
  for item in found {
    if item.kind == "str" {
      out += quote(item.text)?
    } else {
      out += item.text
    }
  }
  Ok(out)
}

## Re-render JSON text compactly, keeping each object's key order. The caller has already decoded it strictly.
export proc compact(text: Str) -> Result[Str, Error] {
  compact_tokens(sync_json_text.tokens(text)?)
}

## One-line JSON, keys sorted.
export proc line(value: Any) -> Result[Str, Error] {
  json.encode(value)
}
