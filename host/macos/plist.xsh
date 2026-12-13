##! XML property list codec compatible with the plistlib subset macos uses: dict, array, string, integer, real, boolean, date and data values, binary input, and XML output with sorted keys.

## A property list value; integers, reals, booleans, dates and data stay distinct types.
export enum Value {
  Dict(Map[Value]),
  Array(List[Value]),
  Text(Str),
  Integer(Int),
  Real(Float),
  Flag(Bool),
  Date(Str),
  Blob(Bytes),
}

## A property list that cannot be decoded or encoded.
export error PlistError = Invalid(message: Str)

enum Tag { TPlist, TDict, TArray, TKey, TString, TInteger, TReal, TTrue, TFalse, TData, TDate, TOther(Str) }

enum Token { Open(Tag), Empty(Tag), Close(Tag), Chars(Str), Eof }

type Step = {token: Token, next: Int}

type Parsed = {value: Value, next: Int}

type Leaf = {text: Str, next: Int}

const HEADER = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n"
const CONTROL = rx"[\x00-\x08\x0b\x0c\x0e-\x1f]"
const DATE_PREFIX = rx"^([0-9]{4})(?:-([0-9]{2})(?:-([0-9]{2})(?:T([0-9]{2})(?::([0-9]{2})(?::([0-9]{2}))?)?)?)?)?Z"

pure tag_of(name: Str) -> Tag {
  match name {
    "plist" => TPlist
    "dict" => TDict
    "array" => TArray
    "key" => TKey
    "string" => TString
    "integer" => TInteger
    "real" => TReal
    "true" => TTrue
    "false" => TFalse
    "data" => TData
    "date" => TDate
    else => TOther(name)
  }
}

pure tag_name(tag: Tag) -> Str {
  match tag {
    TPlist => "plist"
    TDict => "dict"
    TArray => "array"
    TKey => "key"
    TString => "string"
    TInteger => "integer"
    TReal => "real"
    TTrue => "true"
    TFalse => "false"
    TData => "data"
    TDate => "date"
    TOther(name) => name
  }
}

pure normalize_newlines(text: Str) -> Str {
  if !("\r" in text) { return text }
  text.replace("\r\n", with: "\n").replace("\r", with: "\n")
}

pure hex_digit(byte: Int) -> Int {
  if byte >= 48 and byte <= 57 { return byte - 48 }
  if byte >= 97 and byte <= 102 { return byte - 87 }
  if byte >= 65 and byte <= 70 { return byte - 55 }
  -1
}

pure utf8_of(code: Int) -> Result[Str, Error] {
  if code <= 0 or code > 1114111 or (code >= 55296 and code <= 57343) {
    return Err(PlistError.Invalid(f"invalid character reference {code}"))
  }
  let ints = if code < 128 {
    [code]
  } else if code < 2048 {
    [192 + code / 64, 128 + code % 64]
  } else if code < 65536 {
    [224 + code / 4096, 128 + code / 64 % 64, 128 + code % 64]
  } else {
    [240 + code / 262144, 128 + code / 4096 % 64, 128 + code / 64 % 64, 128 + code % 64]
  }
  bytes.from_ints(ints)?.utf8()
}

proc reference_text(body: Str) -> Result[Str, Error] {
  match body {
    "amp" => return Ok("&")
    "lt" => return Ok("<")
    "gt" => return Ok(">")
    "quot" => return Ok("\"")
    "apos" => return Ok("'")
    else => {}
  }
  if !body.starts_with("#") or body.byte_len() < 2 {
    fail f"undefined entity &{body};"
  }
  let hex = body.starts_with("#x")
  var code = 0
  let digits = if hex { body.byte_slice(2) } else { body.byte_slice(1) }
  if digits.is_empty() { fail f"invalid character reference &{body};" }
  for i in range(digits.byte_len()) {
    let digit = hex_digit(digits.byte_at(i) ?? 0)
    if digit < 0 or (!hex and digit > 9) { fail f"invalid character reference &{body};" }
    code = code * (if hex { 16 } else { 10 }) + digit
    if code > 1114111 { fail f"invalid character reference &{body};" }
  }
  utf8_of(code)
}

proc decode_text(raw: Str) -> Result[Str, Error] {
  if !("&" in raw) { return Ok(normalize_newlines(raw)) }
  var parts: List[Str] = []
  var at = 0
  while true {
    let amp = raw.find("&", at)
    if amp == null {
      parts += [raw.byte_slice(at)]
      break
    }
    let start = amp ?? 0
    let semi = raw.find(";", start)
    if semi == null { fail "unterminated entity reference" }
    let end = semi ?? 0
    parts += [raw.byte_slice(at, start - at), reference_text(raw.byte_slice(start + 1, end - start - 1))?]
    at = end + 1
  }
  Ok(normalize_newlines(parts.join("")))
}

pure at_text(s: Str, pos: Int, literal: Str) -> Bool {
  for i in range(literal.byte_len()) {
    if s.byte_at(pos + i) != literal.byte_at(i) { return false }
  }
  true
}

proc skip_doctype(s: Str, pos: Int) -> Result[Int, Error] {
  var depth = 0
  var i = pos + 2
  while true {
    let byte = s.byte_at(i) ?? -1
    if byte < 0 { fail "unterminated document type declaration" }
    if byte == 91 { depth += 1 }
    if byte == 93 { depth -= 1 }
    if byte == 62 and depth <= 0 { break }
    i += 1
  }
  let declaration = s.byte_slice(pos, i - pos)
  if "<!ENTITY" in declaration { fail "XML entity declarations are not supported in plist files" }
  Ok(i + 1)
}

proc tag_end(s: Str, pos: Int) -> Result[Int, Error] {
  var search = pos
  while true {
    let found = s.find(">", search)
    if found == null { fail "unterminated tag" }
    let end = found ?? 0
    let chunk = s.byte_slice(pos, end - pos)
    if chunk.split("\"").len() % 2 == 1 and chunk.split("'").len() % 2 == 1 { return Ok(end) }
    search = end + 1
  }
  Ok(0)
}

proc scan(s: Str, from: Int) -> Result[Step, Error] {
  var pos = from
  while true {
    let byte = s.byte_at(pos) ?? -1
    if byte < 0 { return Ok(Step(token: Eof, next: pos)) }
    if byte != 60 {
      let stop = s.find("<", pos) ?? s.byte_len()
      return Ok(Step(token: Chars(decode_text(s.byte_slice(pos, stop - pos))?), next: stop))
    }
    let kind = s.byte_at(pos + 1) ?? -1
    if kind == 33 and at_text(s, pos, "<!--") {
      let end = s.find("-->", pos + 4)
      if end == null { fail "unterminated comment" }
      pos = (end ?? 0) + 3
      continue
    }
    if kind == 33 and at_text(s, pos, "<![CDATA[") {
      let end = s.find("]]>", pos + 9)
      if end == null { fail "unterminated CDATA section" }
      let stop = end ?? 0
      return Ok(Step(token: Chars(normalize_newlines(s.byte_slice(pos + 9, stop - pos - 9))), next: stop + 3))
    }
    if kind == 33 {
      pos = skip_doctype(s, pos)?
      continue
    }
    if kind == 63 {
      let end = s.find("?>", pos + 2)
      if end == null { fail "unterminated processing instruction" }
      pos = (end ?? 0) + 2
      continue
    }
    let end = tag_end(s, pos)?
    if kind == 47 {
      let name = s.byte_slice(pos + 2, end - pos - 2).trim()
      return Ok(Step(token: Close(tag_of(name)), next: end + 1))
    }
    let self_closing = (s.byte_at(end - 1) ?? 0) == 47
    let inner = s.byte_slice(pos + 1, end - pos - 1 - (if self_closing { 1 } else { 0 }))
    let name = inner.fields().get(0) ?? ""
    if name.is_empty() { fail "not well-formed (invalid token)" }
    let tag = tag_of(name)
    return Ok(Step(token: if self_closing { Empty(tag) } else { Open(tag) }, next: end + 1))
  }
  Ok(Step(token: Eof, next: pos))
}

proc significant(s: Str, from: Int) -> Result[Step, Error] {
  var pos = from
  while true {
    let step = scan(s, pos)?
    match step.token {
      Chars(_) => pos = step.next
      else => return Ok(step)
    }
  }
  scan(s, pos)
}

proc leaf_text(s: Str, from: Int, tag: Tag) -> Result[Leaf, Error] {
  var pos = from
  var parts: List[Str] = []
  while true {
    let step = scan(s, pos)?
    pos = step.next
    match step.token {
      Chars(text) => parts += [text]
      Close(closing) => {
        if closing != tag { fail f"mismatched tag </{tag_name(closing)}>" }
        return Ok(Leaf(text: parts.join(""), next: pos))
      }
      Eof => { fail "unclosed token" }
      else => { fail f"unexpected element inside <{tag_name(tag)}>" }
    }
  }
  Ok(Leaf(text: "", next: pos))
}

pure ymd_valid(year: Int, month: Int, day: Int) -> Bool {
  if year < 1 or month < 1 or month > 12 or day < 1 { return false }
  let leap = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)
  let limit = match month {
    2 => if leap { 29 } else { 28 }
    4 => 30
    6 => 30
    9 => 30
    11 => 30
    else => 31
  }
  day <= limit
}

proc parse_date(text: Str) -> Result[Value, Error] {
  let groups = DATE_PREFIX.captures(text)
  if groups.len() < 7 { fail f"invalid date {text}" }
  if groups[3] == "" { fail f"invalid date {text}" }
  let year = decimal_value(groups[1])?
  let month = decimal_value(groups[2])?
  let day = decimal_value(groups[3])?
  let hour = if groups[4] == "" { 0 } else { decimal_value(groups[4])? }
  let minute = if groups[5] == "" { 0 } else { decimal_value(groups[5])? }
  let second = if groups[6] == "" { 0 } else { decimal_value(groups[6])? }
  if !ymd_valid(year, month, day) or hour > 23 or minute > 59 or second > 59 { fail f"invalid date {text}" }
  Ok(Date(f"{groups[1]}-{groups[2]}-{groups[3]}T{two(hour)}:{two(minute)}:{two(second)}Z"))
}

proc decimal_value(text: Str) -> Result[Int, Error] {
  let negative = text.starts_with("-")
  let digits = if negative or text.starts_with("+") { text.byte_slice(1) } else { text }
  if digits.is_empty() { fail f"invalid literal for int(): {text}" }
  var total = 0
  for i in range(digits.byte_len()) {
    let digit = (digits.byte_at(i) ?? 0) - 48
    if digit < 0 or digit > 9 { fail f"invalid literal for int(): {text}" }
    if total < (-9223372036854775807 - 1 + digit) / 10 { fail f"integer out of range: {text}" }
    total = total * 10 - digit
  }
  if !negative and total == -9223372036854775807 - 1 { fail f"integer out of range: {text}" }
  Ok(if negative { total } else { -total })
}

pure repeat_text(text: Str, count: Int) -> Str {
  [text for _ in range(count)].join("")
}

pure two(n: Int) -> Str {
  if n < 10 { f"0{n}" } else { f"{n}" }
}

proc parse_integer(text: Str) -> Result[Value, Error] {
  let raw = text.trim()
  if raw.starts_with("0x") or raw.starts_with("0X") {
    var total = 0
    let digits = raw.byte_slice(2)
    if digits.is_empty() { fail f"invalid literal for int(): {raw}" }
    for i in range(digits.byte_len()) {
      let digit = hex_digit(digits.byte_at(i) ?? 0)
      if digit < 0 { fail f"invalid literal for int(): {raw}" }
      if total > 576460752303423487 { fail f"integer out of range: {raw}" }
      total = total * 16 + digit
    }
    return Ok(Integer(total))
  }
  Ok(Integer(decimal_value(raw)?))
}

proc parse_data(text: Str) -> Result[Value, Error] {
  let compact = text.replace(" ", with: "").replace("\t", with: "").replace("\n", with: "").replace("\r", with: "")
  match compact.base64_decode() {
    Ok(data) => Ok(Blob(data))
    Err(_) => Err(PlistError.Invalid("invalid base64 data"))
  }
}

proc parse_real(text: Str) -> Result[Value, Error] {
  match text.trim().parse_float() {
    Ok(number) => Ok(Real(number))
    Err(_) => Err(PlistError.Invalid(f"could not convert string to float: {text.trim()}"))
  }
}

proc parse_leaf(s: Str, tag: Tag, empty: Bool, from: Int) -> Result[Parsed, Error] {
  let leaf = if empty { Leaf(text: "", next: from) } else { leaf_text(s, from, tag)? }
  let value = match tag {
    TString => Text(leaf.text)
    TInteger => parse_integer(leaf.text)?
    TReal => parse_real(leaf.text)?
    TDate => parse_date(leaf.text)?
    TData => parse_data(leaf.text)?
    TTrue => Flag(true)
    TFalse => Flag(false)
    else => { fail "unexpected element" }
  }
  Ok(Parsed(value: value, next: leaf.next))
}

proc parse_child(s: Str, from: Int, missing: Str) -> Result[Parsed, Error] {
  let opening = significant(s, from)?
  match opening.token {
    Open(inner) => parse_value(s, inner, false, opening.next)
    Empty(inner) => parse_value(s, inner, true, opening.next)
    else => { fail missing }
  }
}

proc parse_container(s: Str, tag: Tag, empty: Bool, from: Int) -> Result[Parsed, Error] {
  var pos = from
  var entries: Map[Value] = {}
  var items: List[Value] = []
  let is_dict = tag == TDict
  var closed = empty
  while !closed {
    let step = significant(s, pos)?
    pos = step.next
    match step.token {
      Close(closing) => {
        if closing != tag { fail f"mismatched tag </{tag_name(closing)}>" }
        closed = true
      }
      Open(inner) => {
        if inner == TKey {
          if !is_dict { fail "unexpected key" }
          let key = leaf_text(s, pos, TKey)?
          let child = parse_child(s, key.next, f"missing value for key '{key.text}'")?
          entries = entries.set(key.text, child.value)
          pos = child.next
        } else {
          if is_dict { fail "unexpected element" }
          let child = parse_value(s, inner, false, pos)?
          items += [child.value]
          pos = child.next
        }
      }
      Empty(inner) => {
        if inner == TKey {
          if !is_dict { fail "unexpected key" }
          let child = parse_child(s, pos, "missing value for key ''")?
          entries = entries.set("", child.value)
          pos = child.next
        } else {
          if is_dict { fail "unexpected element" }
          let child = parse_value(s, inner, true, pos)?
          items += [child.value]
          pos = child.next
        }
      }
      Eof => { fail "unclosed token" }
      else => { fail "unexpected content" }
    }
  }
  Ok(Parsed(value: if is_dict { Dict(entries) } else { Array(items) }, next: pos))
}

proc parse_value(s: Str, tag: Tag, empty: Bool, from: Int) -> Result[Parsed, Error] {
  match tag {
    TDict => parse_container(s, tag, empty, from)
    TArray => parse_container(s, tag, empty, from)
    TOther(name) => Err(PlistError.Invalid(f"unsupported element <{name}>"))
    TPlist => Err(PlistError.Invalid("unexpected <plist> element"))
    TKey => Err(PlistError.Invalid("unexpected key"))
    else => parse_leaf(s, tag, empty, from)
  }
}

proc parse_plist_body(text: Str, from: Int) -> Result[Value, Error] {
  let parsed = parse_child(text, from, "property list has no root object")?
  let closing = significant(text, parsed.next)?
  match closing.token {
    Close(tag) => {
      if tag != TPlist { fail f"mismatched tag </{tag_name(tag)}>" }
    }
    else => { fail "expected </plist> after the root object" }
  }
  Ok(parsed.value)
}

proc parse_document(text: Str) -> Result[Value, Error] {
  let first = significant(text, 0)?
  match first.token {
    Open(tag) => {
      if tag == TPlist { return parse_plist_body(text, first.next) }
      Ok(parse_value(text, tag, false, first.next)?.value)
    }
    Empty(tag) => Ok(parse_value(text, tag, true, first.next)?.value)
    else => { fail "property list has no root object" }
  }
}

type BinaryLayout = {offset_size: Int, ref_size: Int, count: Int, top: Int, table: Int}

type Sized = {size: Int, start: Int}

const EPOCH_2001_DAYS = 11323

proc be_at(data: Bytes, offset: Int, width: Int) -> Result[Int, Error] {
  if width < 1 or width > 8 or offset < 0 or offset + width > data.len() { fail "invalid binary property list" }
  bytes.unpack_be(data, width, offset)
}

pure civil_date(days: Int) -> Str {
  let z = days + 719468
  let era = if z >= 0 { z / 146097 } else { (z - 146096) / 146097 }
  let doe = z - era * 146097
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp = (5 * doy + 2) / 153
  let day = doy - (153 * mp + 2) / 5 + 1
  let month = if mp < 10 { mp + 3 } else { mp - 9 }
  let year = yoe + era * 400 + (if month <= 2 { 1 } else { 0 })
  let digits = f"{year}"
  let padded = if digits.byte_len() < 4 { repeat_text("0", 4 - digits.byte_len()) + digits } else { digits }
  f"{padded}-{two(month)}-{two(day)}"
}

proc binary_date(seconds: Float) -> Result[Value, Error] {
  let whole = seconds.floor() ?? 0
  if whole < -63113904000 or whole > 252423993599 { fail "invalid binary property list date" }
  let days = if whole >= 0 { whole / 86400 } else { (whole - 86399) / 86400 }
  let rest = whole - days * 86400
  let clock = f"{two(rest / 3600)}:{two(rest / 60 % 60)}:{two(rest % 60)}"
  Ok(Date(f"{civil_date(days + EPOCH_2001_DAYS)}T{clock}Z"))
}

proc utf16_text(data: Bytes, start: Int, units: Int) -> Result[Str, Error] {
  var out: List[Int] = []
  var at = 0
  while at < units {
    let unit = be_at(data, start + at * 2, 2)?
    at += 1
    if unit >= 55296 and unit <= 56319 {
      if at >= units { fail "invalid binary property list string" }
      let low = be_at(data, start + at * 2, 2)?
      if low < 56320 or low > 57343 { fail "invalid binary property list string" }
      at += 1
      let code = 65536 + (unit - 55296) * 1024 + (low - 56320)
      out += [240 + code / 262144, 128 + code / 4096 % 64, 128 + code / 64 % 64, 128 + code % 64]
    } else if unit >= 56320 and unit <= 57343 {
      fail "invalid binary property list string"
    } else if unit < 128 {
      out += [unit]
    } else if unit < 2048 {
      out += [192 + unit / 64, 128 + unit % 64]
    } else {
      out += [224 + unit / 4096, 128 + unit / 64 % 64, 128 + unit % 64]
    }
  }
  bytes.from_ints(out)?.utf8()
}

pure width_of(exponent: Int) -> Int {
  match exponent {
    0 => 1
    1 => 2
    2 => 4
    3 => 8
    else => 16
  }
}

proc binary_size(data: Bytes, low: Int, at: Int) -> Result[Sized, Error] {
  if low != 15 { return Ok(Sized(size: low, start: at)) }
  let huge = data.len()
  if at >= data.len() { fail "invalid binary property list" }
  let marker = data.byte_at(at) ?? 0
  if marker / 16 != 1 { fail "invalid binary property list" }
  let width = width_of(marker % 16)
  if width > 8 { fail "invalid binary property list" }
  let size = be_at(data, at + 1, width)?
  if size < 0 or size > huge { fail "invalid binary property list" }
  Ok(Sized(size: size, start: at + 1 + width))
}

proc binary_ref(data: Bytes, layout: BinaryLayout, at: Int) -> Result[Int, Error] {
  let index = be_at(data, at, layout.ref_size)?
  if index >= layout.count { fail "invalid binary property list" }
  Ok(index)
}

proc binary_object(data: Bytes, layout: BinaryLayout, index: Int, trail: List[Int]) -> Result[Value, Error] {
  if index in trail { fail "invalid binary property list: recursive structure" }
  let offset = be_at(data, layout.table + index * layout.offset_size, layout.offset_size)?
  if offset < 8 or offset >= data.len() { fail "invalid binary property list" }
  let marker = data.byte_at(offset) ?? 0
  let high = marker / 16
  let low = marker % 16
  match high {
    0 => {
      if low == 8 { return Ok(Flag(false)) }
      if low == 9 { return Ok(Flag(true)) }
      fail "unsupported binary property list object"
    }
    1 => {
      if low > 3 { fail "unsupported binary property list integer" }
      Ok(Integer(be_at(data, offset + 1, width_of(low))?))
    }
    2 => {
      if low == 2 { return Ok(Real(bytes.unpack_float(data, offset + 1, "binary32", "big")?)) }
      if low == 3 { return Ok(Real(bytes.unpack_float(data, offset + 1, "binary64", "big")?)) }
      fail "unsupported binary property list real"
    }
    3 => {
      if low != 3 { fail "unsupported binary property list date" }
      binary_date(bytes.unpack_float(data, offset + 1, "binary64", "big")?)
    }
    4 => {
      let sized = binary_size(data, low, offset + 1)?
      if sized.start + sized.size > data.len() { fail "invalid binary property list" }
      Ok(Blob(data.slice(sized.start, sized.size)))
    }
    5 => {
      let sized = binary_size(data, low, offset + 1)?
      if sized.start + sized.size > data.len() { fail "invalid binary property list" }
      let raw = data.slice(sized.start, sized.size)
      for position in range(raw.len()) {
        if (raw.byte_at(position) ?? 0) > 127 { fail "invalid binary property list string" }
      }
      match raw.utf8() {
        Ok(text) => Ok(Text(text))
        Err(_) => fail "invalid binary property list string"
      }
    }
    6 => {
      let sized = binary_size(data, low, offset + 1)?
      if sized.start + sized.size * 2 > data.len() { fail "invalid binary property list" }
      Ok(Text(utf16_text(data, sized.start, sized.size)?))
    }
    10 => {
      let sized = binary_size(data, low, offset + 1)?
      let inner = trail + [index]
      var items: List[Value] = []
      for slot in range(sized.size) {
        let child = binary_ref(data, layout, sized.start + slot * layout.ref_size)?
        items += [binary_object(data, layout, child, inner)?]
      }
      Ok(Array(items))
    }
    13 => {
      let sized = binary_size(data, low, offset + 1)?
      let inner = trail + [index]
      var entries: Map[Value] = {}
      for slot in range(sized.size) {
        let key_index = binary_ref(data, layout, sized.start + slot * layout.ref_size)?
        let value_index = binary_ref(data, layout, sized.start + (sized.size + slot) * layout.ref_size)?
        let key = binary_object(data, layout, key_index, inner)?
        match key {
          Text(name) => { entries = entries.set(name, binary_object(data, layout, value_index, inner)?) }
          else => { fail "invalid binary property list: dictionary key is not a string" }
        }
      }
      Ok(Dict(entries))
    }
    else => { fail "unsupported binary property list object" }
  }
}

proc binary_loads(data: Bytes) -> Result[Value, Error] {
  if data.len() < 41 { fail "invalid binary property list" }
  let trailer = data.len() - 32
  let layout = BinaryLayout(
    offset_size: be_at(data, trailer + 6, 1)?,
    ref_size: be_at(data, trailer + 7, 1)?,
    count: be_at(data, trailer + 8, 8)?,
    top: be_at(data, trailer + 16, 8)?,
    table: be_at(data, trailer + 24, 8)?
  )
  if layout.offset_size < 1 or layout.ref_size < 1 or layout.count < 1 or layout.top >= layout.count { fail "invalid binary property list" }
  if layout.offset_size > 8 or layout.ref_size > 8 or layout.count > data.len() or layout.table > trailer { fail "invalid binary property list" }
  if layout.table < 8 or layout.table + layout.count * layout.offset_size > trailer { fail "invalid binary property list" }
  binary_object(data, layout, layout.top, [])
}

## Decode an XML or binary property list.
export proc loads(data: Bytes) -> Result[Value, Error] {
  let body = if data.starts_with(bytes.from_text("\u{FEFF}")) { data.slice(3) } else { data }
  if data.starts_with(bytes.from_text("bplist00")) {
    return binary_loads(data)
  }
  if !(body.starts_with(bytes.from_text("<?xml")) or body.starts_with(bytes.from_text("<plist"))) {
    fail "Invalid file"
  }
  match body.utf8() {
    Ok(text) => parse_document(text)
    Err(_) => Err(PlistError.Invalid("not well-formed (invalid token)"))
  }
}

pure real_text(number: Float) -> Str {
  if number != number { return "nan" }
  let shown = f"{number}"
  if "inf" in shown { return if number < 0.0 { "-inf" } else { "inf" } }
  let negative = shown.starts_with("-")
  let sign = if negative { "-" } else { "" }
  let unsigned = if negative { shown.byte_slice(1) } else { shown }
  let halves = unsigned.split(".")
  let whole = halves[0]
  let fraction = if halves.len() > 1 { halves[1] } else { "" }
  let all = whole + fraction
  var lead = 0
  while lead < all.byte_len() and all.byte_at(lead) == 48 { lead += 1 }
  var tail = all.byte_len()
  while tail > lead and all.byte_at(tail - 1) == 48 { tail -= 1 }
  if tail == lead { return f"{sign}0.0" }
  let digits = all.byte_slice(lead, tail - lead)
  let exponent = whole.byte_len() - 1 - lead
  if exponent >= -4 and exponent < 16 {
    if exponent >= 0 {
      let padded = if digits.byte_len() < exponent + 1 { digits + repeat_text("0", exponent + 1 - digits.byte_len()) } else { digits }
      let rest = padded.byte_slice(exponent + 1)
      return f"{sign}{padded.byte_slice(0, exponent + 1)}.{if rest.is_empty() { "0" } else { rest }}"
    }
    return f"{sign}0.{repeat_text("0", -exponent - 1)}{digits}"
  }
  let mantissa = if digits.byte_len() == 1 { digits } else { digits.byte_slice(0, 1) + "." + digits.byte_slice(1) }
  let magnitude = if exponent < 0 { -exponent } else { exponent }
  f"{sign}{mantissa}e{if exponent < 0 { "-" } else { "+" }}{two(magnitude)}"
}

proc escape(text: Str) -> Result[Str, Error] {
  if CONTROL.matches(text) {
    fail "strings can't contains control characters; use bytes instead"
  }
  Ok(text.replace("\r\n", with: "\n").replace("\r", with: "\n").replace("&", with: "&amp;").replace("<", with: "&lt;").replace(">", with: "&gt;"))
}

proc element(name: Str, text: Str, pad: Str) -> Result[Str, Error] {
  Ok(f"{pad}<{name}>{escape(text)?}</{name}>")
}

proc emit(value: Value, level: Int) -> Result[List[Str], Error] {
  let pad = repeat_text("\t", level)
  var out: List[Str] = []
  match value {
    Dict(entries) => {
      if entries.is_empty() {
        out += [f"{pad}<dict/>"]
      } else {
        out += [f"{pad}<dict>"]
        for {key, value: child} in entries {
          out += [element("key", key, f"{pad}\t")?]
          let nested: List[Str] = emit(child, level + 1)?
          out += nested
        }
        out += [f"{pad}</dict>"]
      }
    }
    Array(items) => {
      if items.is_empty() {
        out += [f"{pad}<array/>"]
      } else {
        out += [f"{pad}<array>"]
        for item in items {
          let nested: List[Str] = emit(item, level + 1)?
          out += nested
        }
        out += [f"{pad}</array>"]
      }
    }
    Text(text) => out += [element("string", text, pad)?]
    Integer(number) => out += [f"{pad}<integer>{number}</integer>"]
    Real(number) => out += [f"{pad}<real>{real_text(number)}</real>"]
    Flag(flag) => out += [if flag { f"{pad}<true/>" } else { f"{pad}<false/>" }]
    Date(text) => out += [f"{pad}<date>{text}</date>"]
    Blob(data) => {
      out += [f"{pad}<data>"]
      let width = if 76 - 8 * level < 16 { 16 } else { 76 - 8 * level }
      for chunk in data.chunks(width / 4 * 3) { out += [f"{pad}{chunk.base64()}"] }
      out += [f"{pad}</data>"]
    }
  }
  Ok(out)
}

## Encode a property list as XML with sorted dictionary keys, as plistlib does.
export proc dumps(value: Value) -> Result[Bytes, Error] {
  let lines = emit(value, 0)?
  Ok(bytes.from_text(HEADER + lines.join("\n") + "\n</plist>\n"))
}
