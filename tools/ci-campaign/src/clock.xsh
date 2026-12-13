##! Timestamps: ISO 8601 parsing in microseconds since the epoch, and the current time as Python renders it.

use errors

const MICROS = 1000000
const DATE_EXTENDED = "^([0-9]{4})-([0-9]{2})-([0-9]{2})"
const DATE_BASIC = "^([0-9]{4})([0-9]{2})([0-9]{2})"
const TIME_EXTENDED = "^([0-9]{2})(?::([0-9]{2})(?::([0-9]{2})(?:[.,]([0-9]+))?)?)?"
const TIME_BASIC = "^([0-9]{2})(?:([0-9]{2})(?:([0-9]{2})(?:[.,]([0-9]+))?)?)?"
const HOUR_COLON = "^[0-9]{2}:"
const ZONE = "^([+-])([0-9]{2})(?::?([0-9]{2})(?::?([0-9]{2})(?:[.,]([0-9]{1,6}))?)?)?$"

proc invalid(message: Str) -> Error {
  errors.CampaignError.Invalid(message)
}

## Python's repr of a string: single-quoted unless it holds a single quote and no double quote.
export pure py_repr(text: Str) -> Str {
  let quote = if "'" in text and !("\"" in text) { "\"" } else { "'" }
  var out = quote
  for char in text.split("") {
    out += match char {
      "\\" => "\\\\"
      "\n" => "\\n"
      "\r" => "\\r"
      "\t" => "\\t"
      else => if char == quote { "\\" + char } else { char }
    }
  }
  out + quote
}

pure days_from_civil(year: Int, month: Int, day: Int) -> Int {
  let shifted = if month <= 2 { year - 1 } else { year }
  let era = shifted / 400
  let yoe = shifted - era * 400
  let shifted_month = if month > 2 { month - 3 } else { month + 9 }
  let doy = (153 * shifted_month + 2) / 5 + day - 1
  let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
  era * 146097 + doe - 719468
}

pure leap(year: Int) -> Bool {
  year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)
}

pure month_days(year: Int, month: Int) -> Int {
  if month == 2 { return if leap(year) { 29 } else { 28 } }
  if month in [4, 6, 9, 11] { 30 } else { 31 }
}

pure to_int(text: Str) -> Int {
  text.parse_int() ?? 0
}

pure micros_of(fraction: Str) -> Int {
  let padded = (fraction + "000000").byte_slice(0, 6)
  to_int(padded)
}

proc date_of(text: Str) -> Result[List[Str], Error] {
  let extended = regex.compile(DATE_EXTENDED)?.captures(text)
  if !extended.is_empty() { return Ok(extended) }
  Ok(regex.compile(DATE_BASIC)?.captures(text))
}

proc time_of(text: Str) -> Result[List[Str], Error] {
  if regex.compile(HOUR_COLON)?.matches(text) {
    return Ok(regex.compile(TIME_EXTENDED)?.captures(text))
  }
  Ok(regex.compile(TIME_BASIC)?.captures(text))
}

## Microseconds since the epoch of an ISO 8601 timestamp; a timestamp without an offset is UTC.
export proc parse_time(value: Str) -> Result[Int, Error] {
  let failure = invalid("invalid timestamp " + py_repr(value))
  var text = value.trim()
  if text.ends_with("Z") { text = text.byte_slice(0, text.byte_len() - 1) + "+00:00" }
  let date = date_of(text)?
  return Err(failure) when date.is_empty()
  let year = to_int(date[1])
  let month = to_int(date[2])
  let day = to_int(date[3])
  return Err(failure) when year < 1 or month < 1 or month > 12 or day < 1 or day > month_days(year, month)
  let used = date[0].byte_len()
  var hour = 0
  var minute = 0
  var second = 0
  var micro = 0
  var offset = 0
  if used < text.byte_len() {
    let rest = text.byte_slice(used + 1)
    let clock = time_of(rest)?
    return Err(failure) when clock.is_empty()
    hour = to_int(clock[1])
    minute = to_int(clock[2])
    second = to_int(clock[3])
    micro = micros_of(clock[4])
    let midnight = hour == 24 and minute == 0 and second == 0 and micro == 0
    return Err(failure) when (hour > 23 and !midnight) or minute > 59 or second > 59
    let zone = rest.byte_slice(clock[0].byte_len())
    if zone != "" {
      let parts = regex.compile(ZONE)?.captures(zone)
      return Err(failure) when parts.is_empty()
      let seconds = to_int(parts[2]) * 3600 + to_int(parts[3]) * 60 + to_int(parts[4])
      return Err(failure) when to_int(parts[2]) > 23 or to_int(parts[3]) > 59 or to_int(parts[4]) > 59
      let signed = seconds * MICROS + micros_of(parts[5])
      offset = if parts[1] == "-" { 0 - signed } else { signed }
    }
  }
  let local = ((days_from_civil(year, month, day) * 24 + hour) * 60 + minute) * 60 + second
  Ok(local * MICROS + micro - offset)
}

pure pad(number: Int, width: Int) -> Str {
  var digits = f"{number}"
  while digits.byte_len() < width { digits = "0" + digits }
  digits
}

## The wall clock in nanoseconds. The pinned runtime reports time.now() in milliseconds; a count below 1e14 can only be milliseconds.
export proc now_ns() -> Int {
  let reading = time.now()
  if reading < 100000000000000 { reading * 1000000 } else { reading }
}

## The current time as Python's `datetime.now(timezone.utc).isoformat(timespec=...)`: whole seconds or microseconds.
export proc utc_now(microseconds: Bool) -> Result[Str, Error] {
  let fields = time.to_calendar(now_ns(), true)?
  let stamp = f"{pad(fields.year, 4)}-{pad(fields.month, 2)}-{pad(fields.day, 2)}T{pad(fields.hour, 2)}:{pad(fields.minute, 2)}:{pad(fields.second, 2)}"
  if microseconds {
    return Ok(f"{stamp}.{pad(fields.nanosecond / 1000, 6)}+00:00")
  }
  Ok(stamp + "+00:00")
}

## Seconds between two timestamps as a float, like `timedelta.total_seconds()`.
export proc seconds_between(started: Str, completed: Str) -> Result[Float, Error] {
  let difference = parse_time(completed)? - parse_time(started)?
  Ok(difference.float() / 1000000.0)
}
