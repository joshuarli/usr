##! Reads JSON records that another process wrote and that may be damaged, with the limits the bridge's TypeScript server applies.

## A file that is absent, or that cannot be read; the message is the one the server gives.
export error FileError = Missing | Unreadable

const STAMP = rx"^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.(\d{1,9}))?(?:Z|\+00:00)$"
const ALREADY_EXISTS = 17
const ASTRAL = rx"[\x{10000}-\x{10FFFF}]"

## Reads a text file; bytes that are not UTF-8 become replacement characters.
export proc read_file(location: Path) -> Result[Str, Error] {
  match location.read_bytes() {
    Ok(content) => Ok(content.decode_lossy())
    Err(failure) => Err(match failure.errno ?? 0 {
      2 => FileError.Missing(f"ENOENT: no such file or directory, open '{location}'")
      13 => FileError.Unreadable(f"EACCES: permission denied, open '{location}'")
      20 => FileError.Unreadable(f"ENOTDIR: not a directory, open '{location}'")
      21 => FileError.Unreadable("EISDIR: illegal operation on a directory, read")
      else => FileError.Unreadable(failure.message)
    })
  }
}

## Reads one JSON document.
export proc read(location: Path) -> Result[Any, Error] {
  json.decode(read_file(location)?)
}

## Makes sure that a private file is there. Of processes that create it together one does, and none touches what another has written.
export proc ensure(location: Path) -> Result[Unit, Error] {
  return Ok() when location.exists()?
  let staged = fp"{location}.{uuid()?}.tmp"
  staged.write("", mode: 0o600)?
  defer { let _ = staged.remove() }
  match staged.hardlink(at: location) {
    Ok(_) => Ok()
    Err(failure) => if failure.errno == ALREADY_EXISTS { Ok() } else { Err(failure) }
  }
}

## Adds a value as one line to a private file, creating it when it is missing. Readers never see part of a line.
export proc append(location: Path, value: Any) -> Result[Unit, Error] {
  let line = bytes.from_text(json.encode(value)? + "\n")
  ensure(location)?
  let descriptor = unix.open_fd(location, write: true, flags: ["append"])?
  defer { let _ = unix.close_fd(descriptor) }
  return Err(FileError.Unreadable(f"{location} took only part of a line")) when unix.write_fd(descriptor, line)? != line.len()
  Ok()
}

## The value as a JSON object, or null when it is anything else.
export pure object(value: Any) -> Map[Any]? {
  value.require(Map[Any]) ?? null
}

## A member of an object, or null when it is absent.
export pure field(record: Map[Any], name: Str) -> Any {
  record.get(name) ?? null
}

## A member of an object when it is text, or null.
export pure text(record: Map[Any], name: Str) -> Str? {
  field(record, name).require(Str) ?? null
}

## A member of an object when it is an integer, or null.
export pure integer(record: Map[Any], name: Str) -> Int? {
  field(record, name).require(Int) ?? null
}

## The length in UTF-16 units, which is how the server counts characters.
export pure units(value: Str) -> Int {
  ASTRAL.replace(value, with: "xx").count_chars()
}

## The start of a text, at most limit UTF-16 units long and never ending inside a character.
export pure head(value: Str, limit: Int) -> Str {
  let cut = value[..limit]
  var excess = units(cut) - limit
  return cut when excess <= 0
  var kept = cut.count_chars()
  while excess > 0 {
    kept -= 1
    excess -= units(cut[kept..kept + 1])
  }
  cut[..kept]
}

## The end of a text, at most limit UTF-16 units long and never starting inside a character.
export pure tail(value: Str, limit: Int) -> Str {
  let cut = value[-limit..]
  var excess = units(cut) - limit
  return cut when excess <= 0
  var dropped = 0
  while excess > 0 {
    excess -= units(cut[dropped..dropped + 1])
    dropped += 1
  }
  cut[dropped..]
}

## An epoch time in milliseconds as the bridge's records write it.
export proc iso(epoch_ms: Int) -> Result[Str, Error] {
  time.format_ms(epoch_ms, "%Y-%m-%dT%H:%M:%S.%3NZ", utc: true)
}

## The epoch time in milliseconds of a UTC timestamp, or null when the text is anything else.
export proc epoch_ms(stamp: Str) -> Int? {
  return null when !STAMP.matches(stamp)
  let part = STAMP.captures(stamp)
  let whole = time.from_calendar(part[1].parse_int() ?? 0, part[2].parse_int() ?? 0, part[3].parse_int() ?? 0, hour: part[4].parse_int() ?? 0,
                                 minute: part[5].parse_int() ?? 0, second: part[6].parse_int() ?? 0, utc: true) ?? { |_| return null }
  whole / 1000000 + ((part[7] + "000")[..3].parse_int() ?? 0)
}

## A random identifier in the form of a version 4 UUID, as records and owners use it.
export proc uuid() -> Result[Str, Error] {
  let raw = random.secure_bytes(16)?
  let octets = [raw.byte_at(index) ?? 0 for index in range(16)]
  let versioned = [if index == 6 { octets[index].bit_and(15).bit_or(64) } else if index == 8 { octets[index].bit_and(63).bit_or(128) } else { octets[index] }
                   for index in range(16)]
  let hex = bytes.from_ints(versioned)?.hex()
  Ok(f"{hex[0..8]}-{hex[8..12]}-{hex[12..16]}-{hex[16..20]}-{hex[20..32]}")
}
