##! JSON values that keep Python's number types and render as `json.dumps` does.
##!
##! `json.decode` reads `1.0` as an integer, so a document is read here from its tokens: an integer
##! literal is an `Int` and a literal with a fraction or an exponent is a `Float`.

use errors
use sync_json_text

## One JSON token.
export type Token = sync_json_text.Token

type Built = {value: Any, next: Int}

proc invalid(message: Str) -> Error {
  errors.CampaignError.Invalid(message)
}

proc number(raw: Str) -> Result[Any, Error] {
  if "." in raw or "e" in raw or "E" in raw {
    let found: Float = raw.parse_float()?
    return Ok(found)
  }
  match raw.parse_int() {
    Ok(whole) => Ok(whole)
    Err(_) => Err(invalid(f"integer out of range: {raw}"))
  }
}

proc build(found: List[Token], at: Int) -> Result[Built, Error] {
  let token = found[at]
  if token.kind == "{" {
    var table: Map[Any] = {}
    var index = at + 1
    while found[index].kind != "}" {
      let member: Built = build(found, index + 2)?
      table = table.set(found[index].text, member.value)
      index = member.next
      if found[index].kind == "," { index += 1 }
    }
    return Ok(Built(value: table, next: index + 1))
  }
  if token.kind == "[" {
    var items: List[Any] = []
    var index = at + 1
    while found[index].kind != "]" {
      let item: Built = build(found, index)?
      items = items.push(item.value)
      index = item.next
      if found[index].kind == "," { index += 1 }
    }
    return Ok(Built(value: items, next: index + 1))
  }
  if token.kind == "str" { return Ok(Built(value: token.text, next: at + 1)) }
  if token.kind == "num" { return Ok(Built(value: number(token.text)?, next: at + 1)) }
  if token.text == "true" { return Ok(Built(value: true, next: at + 1)) }
  if token.text == "false" { return Ok(Built(value: false, next: at + 1)) }
  if token.text == "null" { return Ok(Built(value: null, next: at + 1)) }
  let special: Float = token.text.parse_float()?
  Ok(Built(value: special, next: at + 1))
}

## Read a JSON document: the error carries Python's `json.loads` message.
export proc parse(text: Str) -> Result[Any, Error] {
  let found = match sync_json_text.tokens(text) {
    Ok(listed) => listed
    Err(failure) => {
      let detail = sync_json_text.python_error(text) ?? failure.message
      return Err(invalid(detail))
    }
  }
  let root: Built = build(found, 0)?
  Ok(root.value)
}

const LIT_COMMA = Token(kind: "lit", text: ",")
const LIT_COLON = Token(kind: "lit", text: ":")

## The `num` token text of a float: always shows a fraction so `render` reads it as a float.
export pure float_text(value: Float) -> Str {
  let shown = f"{value}"
  if "." in shown or "e" in shown { shown } else { shown + ".0" }
}

## The token of a float.
export pure float_token(value: Float) -> Token {
  if value != value { return Token(kind: "lit", text: "NaN") }
  let shown = f"{value}"
  if shown == "Infinity" or shown == "-Infinity" { return Token(kind: "lit", text: shown) }
  Token(kind: "num", text: float_text(value))
}

## The token of a string.
export pure str_token(text: Str) -> Token {
  Token(kind: "str", text: text)
}

## The token of an integer.
export pure int_token(value: Int) -> Token {
  Token(kind: "num", text: f"{value}")
}

## The token of a boolean.
export pure bool_token(value: Bool) -> Token {
  Token(kind: "lit", text: if value { "true" } else { "false" })
}

## The token of null.
export pure null_token() -> Token {
  Token(kind: "lit", text: "null")
}

const NULL_TOKENS = [Token(kind: "lit", text: "null")]

pure bool_of(value: Any) -> Bool? {
  match value.require(Bool) {
    Ok(flag) => flag
    Err(_) => null
  }
}

pure int_of(value: Any) -> Int? {
  match value.require(Int) {
    Ok(whole) => whole
    Err(_) => null
  }
}

pure float_of(value: Any) -> Float? {
  match value.require(Float) {
    Ok(real) => real
    Err(_) => null
  }
}

pure str_of(value: Any) -> Str? {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => null
  }
}

pure list_of(value: Any) -> List[Any]? {
  match value.require(List[Any]) {
    Ok(items) => items
    Err(_) => null
  }
}

pure table_of(value: Any) -> Map[Any]? {
  match value.require(Map[Any]) {
    Ok(table) => table
    Err(_) => null
  }
}

## The tokens of any decoded value; objects list their keys in sorted order.
export proc tokens_of(value: Any) -> Result[List[Token], Error] {
  if value == null { return Ok(NULL_TOKENS) }
  if let flag = bool_of(value) { return Ok([bool_token(flag)]) }
  if let whole = int_of(value) { return Ok([int_token(whole)]) }
  if let real = float_of(value) { return Ok([float_token(real)]) }
  if let text = str_of(value) { return Ok([str_token(text)]) }
  if let items = list_of(value) {
    var out = [Token(kind: "[", text: "[")]
    for item in items {
      if out.len() > 1 { out = out.push(Token(kind: ",", text: ",")) }
      out = out + tokens_of(item)?
    }
    return Ok(out.push(Token(kind: "]", text: "]")))
  }
  if let table = table_of(value) {
    var out = [Token(kind: "{", text: "{")]
    for {key, value: item} in table {
      if out.len() > 1 { out = out.push(Token(kind: ",", text: ",")) }
      out = out + [str_token(key), Token(kind: ":", text: ":")] + tokens_of(item)?
    }
    return Ok(out.push(Token(kind: "}", text: "}")))
  }
  Err(invalid("value is not JSON"))
}

## `json.dumps(value, indent=2, sort_keys=True)` without a trailing newline.
export proc dumps_indent(value: Any) -> Result[Str, Error] {
  sync_json_text.render(tokens_of(value)?, true)
}

## `json.dumps(value, sort_keys=True)` with Python's default `", "` and `": "` separators.
export proc dumps_default(value: Any) -> Result[Str, Error] {
  sync_json_text.render_flat(tokens_of(value)?, true)
}

## `json.dumps(value, sort_keys=True, separators=(",", ":"))`.
export proc dumps_compact(value: Any) -> Result[Str, Error] {
  let spaced = tokens_of(value)?
  let tight = [if item.kind == "," { LIT_COMMA } else if item.kind == ":" { LIT_COLON } else { item } for item in spaced]
  sync_json_text.render_flat(tight, true)
}

## `json.dumps(value, indent=2)` of tokens built in key order, without a trailing newline.
export proc render_indent(found: List[Token]) -> Result[Str, Error] {
  sync_json_text.render(found, true)
}

## `json.dumps(value)` of tokens built in key order, with Python's default separators.
export proc render_default(found: List[Token]) -> Result[Str, Error] {
  sync_json_text.render_flat(found, true)
}

## The lowercase hex SHA-256 of text.
export proc sha256_hex(text: Str) -> Str {
  hash.sha256(bytes.from_text(text)).hex()
}
