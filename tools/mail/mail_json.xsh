##! Python-compatible JSON encoding and decoding errors for agent mail.

## A JSON string encoded as Python json.dumps writes it with ensure_ascii.
export pure string(value: Str) -> Str {
  var out = "\""
  var index = 0
  let length = value.count_chars()
  while index < length {
    let ch = value[index..index + 1]
    let data = bytes.from_text(ch)
    let b0 = data.byte_at(0) ?? 0
    var code = 0
    if b0 < 128 {
      code = b0
    } else if b0 < 224 {
      let b1 = data.byte_at(1) ?? 0
      code = (b0 - 192) * 64 + (b1 - 128)
    } else if b0 < 240 {
      let b1 = data.byte_at(1) ?? 0
      let b2 = data.byte_at(2) ?? 0
      code = (b0 - 224) * 4096 + (b1 - 128) * 64 + (b2 - 128)
    } else {
      let b1 = data.byte_at(1) ?? 0
      let b2 = data.byte_at(2) ?? 0
      let b3 = data.byte_at(3) ?? 0
      code = (b0 - 240) * 262144 + (b1 - 128) * 4096 + (b2 - 128) * 64 + (b3 - 128)
    }
    if code == 34 {
      out += "\\\""
    } else if code == 92 {
      out += "\\\\"
    } else if code == 8 {
      out += "\\b"
    } else if code == 9 {
      out += "\\t"
    } else if code == 10 {
      out += "\\n"
    } else if code == 12 {
      out += "\\f"
    } else if code == 13 {
      out += "\\r"
    } else if code >= 32 and code <= 126 {
      out += ch
    } else if code < 65536 {
      out += "\\u" + hex4(code)
    } else {
      let rest = code - 65536
      out += "\\u" + hex4(55296 + rest / 1024)
      out += "\\u" + hex4(56320 + rest % 1024)
    }
    index += 1
  }
  out + "\""
}

pure hex4(value: Int) -> Str {
  let digits = "0123456789abcdef"
  var out = ""
  var n = value
  var count = 0
  while count < 4 {
    let d = n % 16
    out = digits[d..d + 1] + out
    n = n / 16
    count += 1
  }
  out
}

pure float_text(value: Float) -> Str {
  let encoded = json.encode(value) ?? "0.0"
  if let at = encoded.find("e") {
    let head = encoded[0..at]
    let tail = encoded[at + 1..]
    if tail.starts_with("-") or tail.starts_with("+") {
      let sign = tail[0..1]
      let digits = tail[1..]
      if digits.count_chars() == 1 {
        head + "e" + sign + "0" + digits
      } else {
        encoded
      }
    } else if tail.count_chars() == 1 {
      head + "e+0" + tail
    } else {
      encoded
    }
  } else {
    encoded
  }
}

pure indent_twice(depth: Int) -> Str {
  var out = ""
  var level = 0
  while level < depth * 2 {
    out += " "
    level += 1
  }
  out
}

type Format = {spaced: Bool, pretty: Bool}
type LineColumn = {line: Int, column: Int}

proc encode_value(value: Any, format: Format, depth: Int) -> Result[Str, Error] {
  if value == null {
    return Ok("null")
  }
  if value is Bool {
    return Ok(if value.require(Bool)? { "true" } else { "false" })
  }
  if value is Int {
    return Ok(f"{value.require(Int)?}")
  }
  if value is Float {
    return Ok(float_text(value.require(Float)?))
  }
  if value is Str {
    return Ok(string(value.require(Str)?))
  }
  if value is List[Any] {
    let items = value.require(List[Any])?
    if items.len() == 0 {
      return Ok("[]")
    }
    var parts: List[Str] = []
    for item in items {
      parts = parts.push(encode_value(item, format, depth + 1)?)
    }
    if format.pretty {
      let inner = indent_twice(depth + 1)
      let outer = indent_twice(depth)
      return Ok("[\n" + inner + parts.join(separator: ",\n" + inner) + "\n" + outer + "]")
    }
    let separator = if format.spaced { ", " } else { "," }
    return Ok("[" + parts.join(separator: separator) + "]")
  }
  if value is Map[Any] {
    let table = value.require(Map[Any])?
    let keys = table.keys()
    if keys.len() == 0 {
      return Ok("{}")
    }
    var parts: List[Str] = []
    for key in keys {
      let key_text = string(f"{key.require(Str)?}")
      let item = encode_value(table.get(key)?.require(Any)?, format, depth + 1)?
      let colon = if format.pretty or format.spaced { ": " } else { ":" }
      parts = parts.push(key_text + colon + item)
    }
    if format.pretty {
      let inner = indent_twice(depth + 1)
      let outer = indent_twice(depth)
      return Ok("{\n" + inner + parts.join(separator: ",\n" + inner) + "\n" + outer + "}")
    }
    let separator = if format.spaced { ", " } else { "," }
    return Ok("{" + parts.join(separator: separator) + "}")
  }
  Err(error.failure("unsupported JSON value"))
}

## Compact JSON with Python ensure_ascii escaping.
export proc compact(value: Any) -> Result[Str, Error] {
  encode_value(value, Format(spaced: false, pretty: false), 0)
}

## Python json.dumps default spacing with ensure_ascii escaping.
export proc spaced(value: Any) -> Result[Str, Error] {
  encode_value(value, Format(spaced: true, pretty: false), 0)
}

## Python json.dumps(indent=2) layout with ensure_ascii escaping.
export proc pretty(value: Any) -> Result[Str, Error] {
  encode_value(value, Format(spaced: true, pretty: true), 0)
}

pure line_column(text: Str, position: Int) -> LineColumn {
  var line = 1
  var column = 1
  var index = 0
  while index < position {
    let ch = text[index..index + 1]
    if ch == "\n" {
      line += 1
      column = 1
    } else {
      column += 1
    }
    index += 1
  }
  {line: line, column: column}
}

pure decode_error(text: Str, fallback: Str) -> Str {
  var start = 0
  let length = text.count_chars()
  while start < length and (text[start..start + 1] == " " or text[start..start + 1] == "\t" or text[start..start + 1] == "\n" or text[start..start + 1] == "\r") {
    start += 1
  }
  let where = line_column(text, start)
  let at = f"line {where.line} column {where.column} (char {start})"
  if start >= length {
    return "Expecting value: " + at
  }
  let first = text[start..start + 1]
  if first in ["{", "[", "\"", "-", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9"] {
    if first == "{" {
      var next = start + 1
      while next < length and (text[next..next + 1] == " " or text[next..next + 1] == "\t" or text[next..next + 1] == "\n" or text[next..next + 1] == "\r") {
        next += 1
      }
      if next < length and text[next..next + 1] != "}" and text[next..next + 1] != "\"" {
        let pos = line_column(text, next)
        return f"Expecting property name enclosed in double quotes: line {pos.line} column {pos.column} (char {next})"
      }
    }
    return fallback + " at " + at
  }
  if first == "t" or first == "f" or first == "n" {
    return "Expecting value: " + at
  }
  "Expecting value: " + at
}

## Decode one JSON document, wording malformed input as Python json.loads does for common failures.
export proc decode(text: Str) -> Result[Any, Error] {
  match json.decode(text) {
    Ok(value) => Ok(value)
    Err(failure) => {
      let rendered = f"{failure.message}"
      if rendered == "unexpected end of file" or rendered == "unexpected character" or rendered == "garbage after input" {
        Err(error.failure(decode_error(text, "Expecting value")))
      } else {
        Err(error.failure(rendered))
      }
    }
  }
}
