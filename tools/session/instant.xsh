##! Harness timestamp text decoded at the boundary into microseconds since the epoch.

use transcript

const MICROS = 1000000
const DATE_EXTENDED = "^([0-9]{4})-([0-9]{2})-([0-9]{2})"
const DATE_BASIC = "^([0-9]{4})([0-9]{2})([0-9]{2})"
const TIME_EXTENDED = "^([0-9]{2})(?::([0-9]{2})(?::([0-9]{2})(?:[.,]([0-9]+))?)?)?"
const TIME_BASIC = "^([0-9]{2})(?:([0-9]{2})(?:([0-9]{2})(?:[.,]([0-9]+))?)?)?"
const HOUR_COLON = "^[0-9]{2}:"
const ZONE = "^([+-])([0-9]{2})(?::?([0-9]{2})(?::?([0-9]{2})(?:[.,]([0-9]{1,6}))?)?)?$"

proc invalid(value: Str) -> Error {
  transcript.SessionError.Failed(f"invalid event timestamp: {value}")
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

proc date_of(text: Str) -> List[Str] {
  let extended = regex.compile(DATE_EXTENDED)?.captures(text)
  if !extended.is_empty() { return extended }
  regex.compile(DATE_BASIC)?.captures(text)
}

proc time_of(text: Str) -> List[Str] {
  if regex.compile(HOUR_COLON)?.matches(text) {
    return regex.compile(TIME_EXTENDED)?.captures(text)
  }
  regex.compile(TIME_BASIC)?.captures(text)
}

## Microseconds since the epoch for one ISO 8601 event timestamp.
export proc parse_timestamp(value: Str) -> Result[Int, Error] {
  var text = value.trim()
  if text.ends_with("Z") { text = text.byte_slice(0, text.byte_len() - 1) + "+00:00" }
  let date = date_of(text)
  if date.is_empty() { return Err(invalid(value)) }
  let year = to_int(date[1])
  let month = to_int(date[2])
  let day = to_int(date[3])
  if year < 1 or month < 1 or month > 12 or day < 1 or day > month_days(year, month) { return Err(invalid(value)) }
  var used = date[0].byte_len()
  var hour = 0
  var minute = 0
  var second = 0
  var micro = 0
  var offset = 0
  if used < text.byte_len() {
    if text.byte_slice(used, 1) == "T" or text.byte_slice(used, 1) == " " { used += 1 } else { return Err(invalid(value)) }
    let rest = text.byte_slice(used)
    let clock = time_of(rest)
    if clock.is_empty() { return Err(invalid(value)) }
    hour = to_int(clock[1])
    minute = to_int(clock[2])
    second = to_int(clock[3])
    micro = micros_of(clock[4])
    let midnight = hour == 24 and minute == 0 and second == 0 and micro == 0
    if (hour > 23 and !midnight) or minute > 59 or second > 59 { return Err(invalid(value)) }
    let zone = rest.byte_slice(clock[0].byte_len())
    if zone != "" {
      let parts = regex.compile(ZONE)?.captures(zone)
      if parts.is_empty() { return Err(invalid(value)) }
      let hours = to_int(parts[2])
      let minutes = to_int(parts[3])
      let seconds = to_int(parts[4])
      if hours > 23 or minutes > 59 or seconds > 59 { return Err(invalid(value)) }
      let amount = (hours * 3600 + minutes * 60 + seconds) * MICROS + micros_of(parts[5])
      offset = if parts[1] == "-" { 0 - amount } else { amount }
    }
  }
  let local = ((days_from_civil(year, month, day) * 24 + hour) * 60 + minute) * 60 + second
  Ok(local * MICROS + micro - offset)
}

## Milliseconds since the epoch as the same instant unit.
export pure millis_to_micros(value: Int) -> Int {
  value * 1000
}
