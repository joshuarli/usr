##! Typed reads of decoded JSON, failure values and the canonical JSON that experiment digests cover.

## An operational failure the command reports as "experiment: MESSAGE" with exit status 2.
export error ExperimentError = Failed(message: Str)

const NON_PRINTABLE = rx"[^\x00-\x7e]"
const NON_PRINTABLE_RUN = rx"[^\x00-\x7e]+"
const HEX = "0123456789abcdef"

## An operational failure with this message.
export proc failure(message: Str) -> Error {
  ExperimentError.Failed(message)
}

## Fail with message unless condition holds.
export proc ensure(condition: Bool, message: Str) -> Result[Unit, Error] {
  return Err(failure(message)) when !condition
  Ok()
}

## The text of a decoded string, or null for any other value.
export proc string(value: Any) -> Str? {
  if value is Str {
    match value.require(Str) {
      Ok(text) => text
      Err(_) => null
    }
  } else { null }
}

## The members of a decoded object, or null for any other value.
export proc fields(value: Any) -> Map[Any]? {
  if value is Map[Any] {
    match value.require(Map[Any]) {
      Ok(found) => found
      Err(_) => null
    }
  } else { null }
}

## The elements of a decoded array, or no elements for any other value.
export proc elements(value: Any) -> List[Any] {
  if value is List[Any] {
    match value.require(List[Any]) {
      Ok(found) => found
      Err(_) => []
    }
  } else { [] }
}

## An integer value, or null for any other value.
export proc integer(value: Any) -> Int? {
  if value is Int {
    match value.require(Int) {
      Ok(number) => number
      Err(_) => null
    }
  } else { null }
}

## A finite number as a Float, or null for any other value, including a Boolean.
export proc number(value: Any) -> Float? {
  if value is Bool { return null }
  if value is Int {
    return match value.require(Int) {
      Ok(found) => found.float()
      Err(_) => null
    }
  }
  if value is Float {
    return match value.require(Float) {
      Ok(found) => if found == found and found - found == 0.0 { found } else { null }
      Err(_) => null
    }
  }
  null
}

## The member of a decoded object, or null when the value is not an object or lacks the key.
export proc member(value: Any, key: Str) -> Any {
  if let record = fields(value) { record.get(key) ?? null } else { null }
}

## The string member of a decoded object, or null.
export proc text_member(value: Any, key: Str) -> Str? {
  string(member(value, key))
}

## Whether the decoded object has the key, even with a null value.
export proc has(value: Any, key: Str) -> Bool {
  if let record = fields(value) { key in record } else { false }
}

## Whether a decoded value is a list whose every element is a non-empty string.
export proc words(value: Any) -> Bool {
  if !(value is List[Any]) { return false }
  for item in elements(value) {
    let text = string(item)
    if text == null or text == "" { return false }
  }
  true
}

## Whether a decoded value is a list of strings, possibly empty.
export proc strings(value: Any) -> Bool {
  if !(value is List[Any]) { return false }
  for item in elements(value) {
    if string(item) == null { return false }
  }
  true
}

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

## JSON text with every non-ASCII character escaped, as Python's json.dumps writes it.
export proc ascii(encoded: Str) -> Str {
  if !NON_PRINTABLE.matches(encoded) { return encoded }
  var out = ""
  var cursor = 0
  for found in NON_PRINTABLE_RUN.find(encoded) {
    out = out + encoded.byte_slice(cursor, found.start - cursor) + escape_span(found.text)
    cursor = found.end
  }
  out + encoded.byte_slice(cursor)
}

## Sorted-key, compact, ASCII JSON: the form every digest is computed over.
export proc canonical(value: Any) -> Result[Str, Error] {
  Ok(ascii(json.encode(value)?))
}

## The SHA-256 hex digest of the canonical JSON of value.
export proc digest(value: Any) -> Result[Str, Error] {
  Ok(text_digest(canonical(value)?))
}

## The SHA-256 hex digest of the UTF-8 bytes of text.
export proc text_digest(text: Str) -> Str {
  bytes.from_text(text).sha256().hex()
}

## A short unique hex token for run identifiers and scratch names.
export proc token(length: Int) -> Str {
  let identity = f"{process.current_pid() ?? 0}-{time.now()}-{time.monotonic() ?? 0}"
  text_digest(identity)[0..length]
}

## Create a directory and its parents, then restrict the directory itself to its owner.
export proc private_dir(directory: Path) -> Result[Unit, Error] {
  directory.mkdir(true)?
  directory.chmod(448)?
  Ok()
}

## Publish data at a path atomically, readable only by its owner, after syncing the file and its directory.
export proc write_private(target: Path, data: Bytes) -> Result[Unit, Error] {
  let parent = target.parent()
  parent.mkdir(true)?
  let staged = fs.temp_sibling(target)?
  staged.write(data, mode: 384)?
  fs.fsync(staged)?
  staged.rename(to: target, overwrite: true)?
  fs.fsync(parent)?
  Ok()
}

## Publish indented JSON, as write_private does.
export proc write_json(target: Path, document: Any) -> Result[Unit, Error] {
  write_private(target, bytes.from_text(ascii(json.encode(document, pretty: true)?) + "\n"))
}

## A path made absolute with its symlinks resolved as far as it exists; a missing tail is kept as written.
export proc resolved(target: Path) -> Result[Path, Error] {
  let absolute = path.absolute(target)?
  if fs.stat(absolute, follow_symlinks: false) is Ok(_) { return Ok(absolute.resolve()?) }
  let parent = absolute.parent()
  if parent.display() == absolute.display() { return Ok(absolute) }
  Ok(fp"{resolved(parent)?.display()}/{absolute.basename()}")
}

## Create or replace a file with text through a sibling file renamed into place.
export proc write_text_plain(target: Path, text: Str) -> Result[Unit, Error] {
  let staged = fs.temp_sibling(target)?
  staged.write(text)?
  staged.rename(to: target, overwrite: true)?
  Ok()
}

## The current UTC time as YYYY-MM-DDTHH:MM:SSZ.
export proc now() -> Str {
  match time.format(time.now() * 1000000, "%Y-%m-%dT%H:%M:%SZ", utc: true) {
    Ok(text) => text
    Err(_) => ""
  }
}

## A hex digit string as an integer, or 0 for a character that is not one.
export pure hex_value(text: Str) -> Int {
  var total = 0
  for index in range(0, text.byte_len()) {
    let digit = HEX.find(text.lower()[index..index + 1]) ?? 0
    total = total * 16 + digit
  }
  total
}
