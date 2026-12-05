##! Edit JSON documents in key order and render them as Python's `json.dumps(indent=2)` does, which XSH's sorted maps cannot.

## One lexical JSON token: punctuation, a decoded string (`str`), raw number text (`num`), or `true`, `false`, `null` and Python's `NaN`, `Infinity` and `-Infinity` (`lit`).
export type Token = {kind: Str, text: Str}

## One object member: its key, the index of its key token, and its value's token range.
export type Member = {key: Str, at: Int, value: Int, end: Int}

## A JSON document that cannot be tokenized.
export error JsonTextError = Invalid

const PUNCTUATION = ["{", "}", "[", "]", ":", ","]
const HEX = "0123456789abcdef"

const LITERALS = ["true", "false", "null", "NaN", "Infinity", "-Infinity"]

proc invalid(detail: Str) -> Error {
  JsonTextError.Invalid(f"invalid JSON: {detail}")
}

proc validate(found: List[Token]) -> Result[Bool, Error] {
  let number = regex.compile("^-?(0|[1-9][0-9]*)([.][0-9]+)?([eE][-+]?[0-9]+)?$")?
  var stack: List[Str] = []
  var keys: List[Set[Str]] = []
  var duplicated = false
  var expect = "value"
  for token in found {
    let kind = token.kind
    if expect == "done" {
      return Err(invalid("trailing data"))
    } else if expect == "colon" {
      return Err(invalid("expected ':'")) when kind != ":"
      expect = "value"
    } else if expect == "key" or expect == "key_or_end" {
      if kind == "}" and expect == "key_or_end" {
        stack = stack[0..stack.len() - 1]
        keys = keys[0..keys.len() - 1]
        expect = if stack.len() == 0 { "done" } else { "comma_or_end" }
      } else {
        return Err(invalid("expected an object key")) when kind != "str"
        let seen = keys[keys.len() - 1]
        if token.text in seen { duplicated = true }
        keys = keys[0..keys.len() - 1].push(seen.add(token.text))
        expect = "colon"
      }
    } else if expect == "comma_or_end" {
      let open = stack[stack.len() - 1]
      if kind == "," {
        expect = if open == "{" { "key" } else { "value" }
      } else if (kind == "}" and open == "{") or (kind == "]" and open == "[") {
        stack = stack[0..stack.len() - 1]
        if open == "{" { keys = keys[0..keys.len() - 1] }
        expect = if stack.len() == 0 { "done" } else { "comma_or_end" }
      } else {
        return Err(invalid("expected ',' or a closing bracket"))
      }
    } else {
      if kind == "]" and expect == "value_or_end" {
        stack = stack[0..stack.len() - 1]
        expect = if stack.len() == 0 { "done" } else { "comma_or_end" }
      } else if kind == "{" {
        stack = stack.push("{")
        keys = keys.push(set.empty())
        expect = "key_or_end"
      } else if kind == "[" {
        stack = stack.push("[")
        expect = "value_or_end"
      } else if kind == "str" or (kind == "lit" and token.text in LITERALS) or (kind == "num" and number.matches(token.text)) {
        expect = if stack.len() == 0 { "done" } else { "comma_or_end" }
      } else {
        return Err(invalid(f"unexpected token {token.text}"))
      }
    }
  }
  return Err(invalid("unexpected end of document")) when expect != "done"
  Ok(duplicated)
}

proc collapsed(found: List[Token], start: Int) -> List[Token] {
  let kind = found[start].kind
  if kind == "[" {
    var out = [found[start]]
    var index = start + 1
    while found[index].kind != "]" {
      if out.len() > 1 { out = out.push(Token(kind: ",", text: ",")) }
      let end = value_end(found, index)
      out = out + collapsed(found, index)
      index = if found[end].kind == "," { end + 1 } else { end }
    }
    return out.push(found[index])
  }
  return [found[start]] when kind != "{"
  var order: List[Str] = []
  var values: Map[List[Token]] = {}
  for member in members(found, start) {
    if member.key not in values { order = order.push(member.key) }
    values = values.set(member.key, collapsed(found, member.value))
  }
  var out = [found[start]]
  for key in order {
    if out.len() > 1 { out = out.push(Token(kind: ",", text: ",")) }
    out = out + [Token(kind: "str", text: key), Token(kind: ":", text: ":")] + (values.get(key) ?? [])
  }
  out.push(Token(kind: "}", text: "}"))
}

proc token(raw: Str, plain: Regex) -> Result[Token, Error] {
  return Ok(Token(kind: raw, text: raw)) when raw in PUNCTUATION
  return Ok(Token(kind: "str", text: raw[1..raw.count_chars() - 1])) when plain.matches(raw)
  if raw.starts_with("\"") {
    let decoded = match json.decode(raw) {
      Ok(found) => found
      Err(failure) => { return Err(invalid(failure.message)) }
    }
    return Ok(Token(kind: "str", text: decoded.require(Str)?))
  }
  Ok(Token(kind: if raw in LITERALS { "lit" } else { "num" }, text: raw))
}

## Tokenize and validate a JSON document as Python's parser reads it: integers of any size, and a repeated key keeps its first position and last value.
export proc tokens(text: Str) -> Result[List[Token], Error] {
  let lexeme = regex.compile("\"(?:[^\"\\\\]|\\\\.)*\"|[{}\\[\\]:,]|[^ \t\n\r{}\\[\\]:,\"]+")?
  let rest = lexeme.replace(text, with: "")
  return Err(invalid("unexpected character")) when !regex.compile("^[ \t\n\r]*$")?.matches(rest)
  let plain = regex.compile("^\"[^\"\\\\\u{0}-\u{1f}]*\"$")?
  let found = [token(item.text, plain)? for item in lexeme.find(text)]
  return Ok(collapsed(found, 0)) when validate(found)?
  Ok(found)
}

## The index just past the value that starts at `start`.
export pure value_end(found: List[Token], start: Int) -> Int {
  let kind = found[start].kind
  return start + 1 when kind != "{" and kind != "["
  var depth = 0
  var index = start
  while true {
    let current = found[index].kind
    if current == "{" or current == "[" { depth += 1 }
    if current == "}" or current == "]" { depth -= 1 }
    index += 1
    if depth == 0 { return index }
  }
  index
}

## The members of the object that starts at `start`, in document order.
export pure members(found: List[Token], start: Int) -> List[Member] {
  var listed: List[Member] = []
  var index = start + 1
  while found[index].kind != "}" {
    let value = index + 2
    let end = value_end(found, value)
    listed = listed.push(Member(key: found[index].text, at: index, value: value, end: end))
    index = if found[end].kind == "," { end + 1 } else { end }
  }
  listed
}

pure find_member(found: List[Token], start: Int, key: Str) -> Member? {
  var index = start + 1
  while found[index].kind != "}" {
    let value = index + 2
    let end = value_end(found, value)
    return Member(key: key, at: index, value: value, end: end) when found[index].text == key
    index = if found[end].kind == "," { end + 1 } else { end }
  }
  null
}

## The value index of a member of the object at `start`, or null.
export pure lookup(found: List[Token], start: Int, key: Str) -> Int? {
  if let member = find_member(found, start, key) { member.value } else { null }
}

pure splice(found: List[Token], from: Int, to: Int, inserted: List[Token]) -> List[Token] {
  found[0..from] + inserted + found[to..found.len()]
}

## Remove the member named `key` from the object at `start`, if present.
export pure remove_member(found: List[Token], start: Int, key: Str) -> List[Token] {
  let target = if let member = find_member(found, start, key) { member } else { return found }
  return splice(found, target.at, target.end + 1, []) when found[target.end].kind == ","
  return splice(found, target.at - 1, target.end, []) when found[target.at - 1].kind == ","
  splice(found, target.at, target.end, [])
}

## Set `key` in the object at `start`: replace its value where it is, or append it, as a Python dict assignment does.
export pure set_member(found: List[Token], start: Int, key: Str, value: List[Token]) -> List[Token] {
  if let target = find_member(found, start, key) {
    return splice(found, target.value, target.end, value)
  }
  let entry = [Token(kind: "str", text: key), Token(kind: ":", text: ":")] + value
  let close = value_end(found, start) - 1
  splice(found, close, close, if found[start + 1].kind == "}" { entry } else { [Token(kind: ",", text: ",")] + entry })
}

## Tokens for a JSON string.
export pure string(text: Str) -> List[Token] {
  [Token(kind: "str", text: text)]
}

pure repeat(text: Str, count: Int) -> Str {
  var out = ""
  var left = count
  while left > 0 {
    out += text
    left -= 1
  }
  out
}

pure hex4(code: Int) -> Str {
  var digits = ""
  var rest = code
  var count = 0
  while count < 4 {
    let digit = rest % 16
    digits = HEX[digit..digit + 1] + digits
    rest = rest / 16
    count += 1
  }
  digits
}

proc code_point(char: Str) -> Int {
  let raw = bytes.from_text(char)
  let first = raw.byte_at(0) ?? 0
  return first when raw.len() == 1
  let lead = if raw.len() == 2 { first.bit_and(31) } else if raw.len() == 3 { first.bit_and(15) } else { first.bit_and(7) }
  var code = lead
  var index = 1
  while index < raw.len() {
    code = code * 64 + (raw.byte_at(index) ?? 0).bit_and(63)
    index += 1
  }
  code
}

proc quoted(text: Str, ascii: Bool, plain: Regex) -> Str {
  return "\"" + text + "\"" when plain.matches(text)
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
        let code = code_point(char)
        if code < 32 {
          "\\u" + hex4(code)
        } else if ascii and code > 126 {
          if code > 65535 {
            let offset = code - 65536
            "\\u" + hex4(55296 + offset / 1024) + "\\u" + hex4(56320 + offset % 1024)
          } else {
            "\\u" + hex4(code)
          }
        } else {
          char
        }
      }
    }
  }
  out + "\""
}

proc python_float(raw: Str) -> Result[Str, Error] {
  let shown = f"{raw.parse_float()?}"
  let negative = shown.starts_with("-")
  let body = if negative { shown[1..shown.count_chars()] } else { shown }
  let sign = if negative { "-" } else { "" }
  return Ok(sign + "Infinity") when body == "Infinity"
  let parts = body.split(".")
  let whole = parts[0]
  let fraction = if parts.len() > 1 { parts[1] } else { "" }
  var digits = whole + fraction
  var exponent = whole.count_chars() - 1
  while digits.starts_with("0") and digits.count_chars() > 1 {
    digits = digits[1..digits.count_chars()]
    exponent -= 1
  }
  while digits.ends_with("0") and digits.count_chars() > 1 {
    digits = digits[0..digits.count_chars() - 1]
  }
  return Ok(sign + "0.0") when digits == "0"
  if exponent >= -4 and exponent < 16 {
    let length = digits.count_chars()
    if exponent >= 0 {
      let integral = if length > exponent + 1 { digits[0..exponent + 1] } else { digits + repeat("0", exponent + 1 - length) }
      let rest = if length > exponent + 1 { digits[exponent + 1..length] } else { "0" }
      return Ok(f"{sign}{integral}.{rest}")
    }
    return Ok(sign + "0." + repeat("0", 0 - exponent - 1) + digits)
  }
  let mantissa = if digits.count_chars() > 1 { digits[0..1] + "." + digits[1..digits.count_chars()] } else { digits }
  let magnitude = if exponent < 0 { 0 - exponent } else { exponent }
  let padded = if magnitude < 10 { f"0{magnitude}" } else { f"{magnitude}" }
  Ok(f"{sign}{mantissa}e{if exponent < 0 { "-" } else { "+" }}{padded}")
}

proc scalar(token: Token, ascii: Bool, plain: Regex) -> Result[Str, Error] {
  return Ok(quoted(token.text, ascii, plain)) when token.kind == "str"
  return Ok(token.text) when token.kind == "lit"
  return Ok(python_float(token.text)?) when "." in token.text or "e" in token.text or "E" in token.text
  Ok(if token.text == "-0" { "0" } else { token.text })
}

## Render tokens as Python's `json.dumps(value, indent=2, ensure_ascii=ascii)` text, without a trailing newline.
export proc render(found: List[Token], ascii: Bool) -> Result[Str, Error] {
  let plain = regex.compile(if ascii { "^[ !#-\\[\\]-~]*$" } else { "^[^\"\\\\\u{0}-\u{1f}]*$" })?
  var out = ""
  var indent = ""
  var index = 0
  let total = found.len()
  while index < total {
    let item = found[index]
    if item.kind == "{" or item.kind == "[" {
      let close = if item.kind == "{" { "}" } else { "]" }
      if index + 1 < total and found[index + 1].kind == close {
        out += item.kind + close
        index += 2
        continue
      }
      indent += "  "
      out += item.kind + "\n" + indent
    } else if item.kind == "}" or item.kind == "]" {
      indent = indent[0..indent.count_chars() - 2]
      out += "\n" + indent + item.kind
    } else if item.kind == "," {
      out += ",\n" + indent
    } else if item.kind == ":" {
      out += ": "
    } else {
      out += scalar(item, ascii, plain)?
    }
    index += 1
  }
  Ok(out)
}

pure is_digit(char: Str) -> Bool {
  char in ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"]
}

pure hex_value(char: Str) -> Int {
  let digits = "0123456789abcdef".split("")
  var found = -1
  var index = 0
  for digit in digits {
    if digit == char.lower() { found = index }
    index += 1
  }
  found
}

proc is_control(char: Str) -> Bool {
  (bytes.from_text(char).byte_at(0) ?? 255) < 32
}

proc json_failure(chars: List[Str], message: Str, at: Int) -> Error {
  var line = 1
  var last = -1
  var index = 0
  while index < at {
    if chars[index] == "\n" {
      line += 1
      last = index
    }
    index += 1
  }
  let column = if line > 1 { at - last } else { at + 1 }
  JsonTextError.Invalid(f"{message}: line {line} column {column} (char {at})")
}

pure skip_space(chars: List[Str], start: Int) -> Int {
  var index = start
  while index < chars.len() and chars[index] in [" ", "\t", "\n", "\r"] { index += 1 }
  index
}

pure word_at(chars: List[Str], at: Int, word: Str) -> Bool {
  let letters = word.split("")
  return false when at + letters.len() > chars.len()
  chars[at..at + letters.len()] == letters
}

proc scan_number(chars: List[Str], start: Int) -> Result[Int, Error] {
  let size = chars.len()
  var index = start
  if chars[index] == "-" {
    index += 1
    return Err(json_failure(chars, "Expecting value", start)) when index >= size
  }
  if is_digit(chars[index]) and chars[index] != "0" {
    index += 1
    while index < size and is_digit(chars[index]) { index += 1 }
  } else if chars[index] == "0" {
    index += 1
  } else {
    return Err(json_failure(chars, "Expecting value", start))
  }
  if index + 1 < size and chars[index] == "." and is_digit(chars[index + 1]) {
    index += 2
    while index < size and is_digit(chars[index]) { index += 1 }
  }
  if index + 1 < size and chars[index] in ["e", "E"] {
    let mark = index
    index += 1
    if index + 1 < size and chars[index] in ["-", "+"] { index += 1 }
    while index < size and is_digit(chars[index]) { index += 1 }
    if !is_digit(chars[index - 1]) { index = mark }
  }
  Ok(index)
}

proc scan_string(chars: List[Str], start: Int) -> Result[Int, Error] {
  let size = chars.len()
  let begin = start - 1
  var index = start
  while true {
    var closed = false
    while index < size {
      let char = chars[index]
      if char == "\"" or char == "\\" {
        closed = true
        break
      }
      return Err(json_failure(chars, "Invalid control character at", index)) when is_control(char)
      index += 1
    }
    return Err(json_failure(chars, "Unterminated string starting at", begin)) when !closed
    let next = index + 1
    return Ok(next) when chars[index] == "\""
    return Err(json_failure(chars, "Unterminated string starting at", begin)) when next == size
    if chars[next] != "u" {
      return Err(json_failure(chars, "Invalid \\escape", next - 1)) when chars[next] not in ["\"", "\\", "/", "b", "f", "n", "r", "t"]
      index = next + 1
      continue
    }
    let digits = next + 1
    return Err(json_failure(chars, "Invalid \\uXXXX escape", next)) when digits + 4 >= size
    var code = 0
    for offset in range(4) {
      let value = hex_value(chars[digits + offset])
      return Err(json_failure(chars, "Invalid \\uXXXX escape", next)) when value < 0
      code = code * 16 + value
    }
    index = digits + 4
    if code >= 55296 and code < 56320 and index + 6 < size and chars[index] == "\\" and chars[index + 1] == "u" {
      for offset in range(4) {
        return Err(json_failure(chars, "Invalid \\uXXXX escape", index + 1)) when hex_value(chars[index + 2 + offset]) < 0
      }
      index += 6
    }
  }
  Ok(index)
}

proc scan_object(chars: List[Str], start: Int) -> Result[Int, Error] {
  let size = chars.len()
  var index = skip_space(chars, start)
  if index >= size or chars[index] != "}" {
    while true {
      return Err(json_failure(chars, "Expecting property name enclosed in double quotes", index)) when index >= size or chars[index] != "\""
      index = skip_space(chars, scan_string(chars, index + 1)?)
      return Err(json_failure(chars, "Expecting ':' delimiter", index)) when index >= size or chars[index] != ":"
      index = skip_space(chars, index + 1)
      index = skip_space(chars, scan_value(chars, index)?)
      break when index < size and chars[index] == "}"
      return Err(json_failure(chars, "Expecting ',' delimiter", index)) when index >= size or chars[index] != ","
      let comma = index
      index = skip_space(chars, index + 1)
      return Err(json_failure(chars, "Illegal trailing comma before end of object", comma)) when index < size and chars[index] == "}"
    }
  }
  Ok(index + 1)
}

proc scan_array(chars: List[Str], start: Int) -> Result[Int, Error] {
  let size = chars.len()
  var index = skip_space(chars, start)
  if index >= size or chars[index] != "]" {
    while true {
      index = skip_space(chars, scan_value(chars, index)?)
      break when index < size and chars[index] == "]"
      return Err(json_failure(chars, "Expecting ',' delimiter", index)) when index >= size or chars[index] != ","
      let comma = index
      index = skip_space(chars, index + 1)
      return Err(json_failure(chars, "Illegal trailing comma before end of array", comma)) when index < size and chars[index] == "]"
    }
  }
  Ok(index + 1)
}

proc scan_value(chars: List[Str], at: Int) -> Result[Int, Error] {
  return Err(json_failure(chars, "Expecting value", at)) when at >= chars.len()
  let char = chars[at]
  return scan_string(chars, at + 1) when char == "\""
  return scan_object(chars, at + 1) when char == "{"
  return scan_array(chars, at + 1) when char == "["
  for word in ["null", "true", "false", "NaN", "Infinity", "-Infinity"] {
    return Ok(at + word.count_chars()) when word_at(chars, at, word)
  }
  scan_number(chars, at)
}

## The message Python's `json.loads` raises for a document, or null when Python accepts it.
export proc python_error(text: Str) -> Str? {
  return "Unexpected UTF-8 BOM (decode using utf-8-sig): line 1 column 1 (char 0)" when text.starts_with("\u{feff}")
  let chars = text.split("")
  match scan_value(chars, skip_space(chars, 0)) {
    Err(failure) => failure.message
    Ok(end) => {
      let after = skip_space(chars, end)
      if after == chars.len() { null } else { json_failure(chars, "Extra data", after).message }
    }
  }
}

## Render tokens as Python's `json.dumps(value)` text, with its default `", "` and `": "` separators and no indentation.
export proc render_flat(found: List[Token], ascii: Bool) -> Result[Str, Error] {
  let plain = regex.compile(if ascii { "^[ !#-\\[\\]-~]*$" } else { "^[^\"\\\\\u{0}-\u{1f}]*$" })?
  var out = ""
  for item in found {
    if item.kind == "," {
      out += ", "
    } else if item.kind == ":" {
      out += ": "
    } else if item.kind in PUNCTUATION {
      out += item.kind
    } else {
      out += scalar(item, ascii, plain)?
    }
  }
  Ok(out)
}
