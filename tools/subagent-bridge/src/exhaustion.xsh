##! Remembers which routes their provider has cut off, and until when. The bridge's earlier releases share the store, but not its lock.

use json_record as records
use session_lock
use session_record

## The store is damaged or stays locked; the message says what to do.
export error StoreError = Invalid | Locked

## A route that is cut off until an epoch time in milliseconds.
export type Entry = {until: Int, reason: Str, recorded_at: Str}

type Probe = {until: Int, holder: Str, acquired_at: Str}
type Store = {routes: Map[Entry], probes: Map[Probe]}

type Verdict = {key: Str, until: Int}

const SECOND = 1000
const HOUR = 3600000
const DAY = 86400000
const LONGEST = 2592000000
const TRANSIENT = 60000
const PROBE_LEASE = 120000
const LOCK_WAIT = 2000
const REASON_LIMIT = 500
const UNITS: Map[Int] = {d: 86400000, h: 3600000, m: 60000, s: 1000}
const PHRASE = rx"(?i)(?:resets?|try again|retry[\s_-]?after)\s*(?:in|after|:)?\s*(?:about\s+)?((?:\d+\s*(?:days?|hours?|minutes?|mins?|seconds?|secs?|d|h|m|s)\s*){1,6})"
const PART = rx"(?i)(\d+)\s*(days?|hours?|minutes?|mins?|seconds?|secs?|d|h|m|s)\b"
const RETRY_FIELD = rx"(?i)retry[\s_-]?after[\s_-]?s?\s*[:=]\s*(\d+)(?:\s*(days?|hours?|minutes?|mins?|seconds?|secs?|d|h|m|s))?"
const RETRY_HEADER = rx"(?i)retry-after\s*:\s*([^\n\r]+)"
const RESET_HEADER = rx"(?i)x-ratelimit-reset\s*:\s*(\d{10,16})"
const RESET_TIME = rx"(?i)\bresets at (\d{4}-\d{2}-\d{2}T[\d:.]+Z)"
const QUOTED_SOURCE = rx"\x22limit_source\x22\s*:\s*\x22([^\x22]+)\x22"
const PLAIN_SOURCE = rx"(?i)\blimit_source\s*[:=]\s*([a-z0-9_]+)"
const CREDIT = rx"(?i)\b(?:insufficient credits|credits? exhausted|buy extra usage|billing)\b"
# OpenCode Console's entitlement-specific response, not a generic 403 or refusal.
const GO_REQUIRED = rx"(?i)\ban active opencode go subscription is required\b"
const GO_STANDING = rx"(?i)\x22reason\x22\s*:\s*\x22(subscription_lapsed|subscription_ended|subscription_paused)\x22"
const GO_POOL = "opencode-go:entitlement"

## Recognizes OpenCode Go entitlement failures without treating generic refusals as exhaustion.
export pure go_entitlement_error(provider: Str?, error: Str) -> Bool {
  provider == "opencode-go" and (error == "provider.go-access" or error == "opencode-go subscription unavailable" or
    GO_REQUIRED.matches(error) or GO_STANDING.matches(error))
}

const DIGITS = rx"^\d+$"
const HTTP_DATE = rx"^[A-Za-z]{3}, (\d{2}) ([A-Za-z]{3}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT$"
const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

pure family(target: session_record.Target) -> Str {
  if target.executor == .Codex { "codex:" } else { f"{target.executor}:{target.provider ?? ""}/" }
}

pure route_key(target: session_record.Target) -> Str {
  family(target) + target.model
}

# Credit belongs to the account, so its end cuts off every model of the provider.
pure account_key(target: session_record.Target) -> Str {
  family(target) + "*"
}

pure free_pool(target: session_record.Target) -> Str? {
  if target.executor == .Pi and target.provider == "openrouter" { "pi:openrouter/free-pool" } else { null }
}

pure keys_of(target: session_record.Target) -> List[Str] {
  let pool = free_pool(target)
  [route_key(target), @(if pool == null { [] } else { [pool] }), account_key(target), @(if target.provider == "opencode-go" { [GO_POOL] } else { [] })]
}

pure field_of(pattern: Regex, text: Str, index: Int = 1) -> Str? {
  if pattern.matches(text) { pattern.captures(text)[index] } else { null }
}

pure limit_source(error: Str) -> Str? {
  let found = field_of(QUOTED_SOURCE, error) ?? field_of(PLAIN_SOURCE, error) ?? ""
  if found == "" { null } else { found.lower() }
}

pure bounded(delay: Int) -> Int {
  if delay < SECOND { SECOND } else if delay > LONGEST { LONGEST } else { delay }
}

pure whole(digits: Str) -> Int {
  digits.parse_int() ?? LONGEST
}

pure span(amount: Str, unit: Str) -> Int {
  let count = whole(amount)
  let size = UNITS[unit[..1].lower()]
  if count > LONGEST / size { LONGEST } else { count * size }
}

proc http_date(text: Str) -> Int? {
  return null when !HTTP_DATE.matches(text)
  let part = HTTP_DATE.captures(text)
  let month = [index + 1 for index in range(12) if MONTHS[index] == part[2]]
  return null when month == []
  records.epoch_ms(f"{part[3]}-{if month[0] < 10 { "0" } else { "" }}{month[0]}-{part[1]}T{part[4]}:{part[5]}:{part[6]}Z")
}

proc retry_after(error: Str, now: Int) -> Int? {
  let value = (field_of(RETRY_HEADER, error) ?? "").trim()
  return bounded(span(value, "s")) when DIGITS.matches(value)
  let date = http_date(value)
  if date == null or date <= now { null } else { bounded(date - now) }
}

## A delay the provider states in words, in milliseconds, or null.
export pure reset_delay(error: Str) -> Int? {
  let field = if RETRY_FIELD.matches(error) { RETRY_FIELD.captures(error) } else { [] }
  let stated = if field == [] { 0 } else { span(field[1] ?? "0", if (field[2] ?? "") == "" { "s" } else { field[2] ?? "s" }) }
  return bounded(stated) when stated > 0
  let phrase = field_of(PHRASE, error) ?? ""
  let parts = [PART.captures(found.text) for found in PART.find(phrase)]
  return null when parts == []
  var total = 0
  for part in parts { total += span(part[1] ?? "0", part[2] ?? "s") }
  bounded(total)
}

# The latest time any hint in the error names. Absolute times cannot drift when the failure is seen late.
proc stated_until(error: Str, now: Int) -> Int? {
  var latest: Int? = null
  let asked = retry_after(error, now)
  let header = whole(field_of(RESET_HEADER, error) ?? "0")
  let reset = if header < 100000000000 { header * SECOND } else { header }
  let named = field_of(RESET_TIME, error)
  let time_named = if named == null { null } else { records.epoch_ms(named) }
  let phrase = reset_delay(error)
  for candidate in [
    if asked == null { null } else { now + asked },
    if reset > 0 and reset <= now + LONGEST { reset } else { null },
    if time_named == null { null } else if time_named > now + LONGEST { now + LONGEST } else { time_named },
    if phrase == null { null } else { now + phrase },
  ] {
    if candidate != null and (latest == null or candidate > latest) { latest = candidate }
  }
  latest
}

proc locked(directory: Path) -> Result[session_lock.Held, Error] {
  let deadline = time.now() + LOCK_WAIT
  loop {
    match session_lock.acquire(directory / "exhaustion.json.lock") {
      Ok(held) => { return Ok(held) }
      Err(session_lock.LockError.Busy {..}) => ()
      Err(failure) => { return Err(failure) }
    }
    return Err(StoreError.Locked("Provider exhaustion store is locked; inspect and retry safely")) when time.now() >= deadline
    time.sleep(10ms)?
  }
}

pure file_of(directory: Path) -> Path {
  directory / "exhaustion.json"
}

proc read(directory: Path) -> Result[Store, Error] {
  let file = file_of(directory)
  let refusal = StoreError.Invalid(f"Invalid provider exhaustion store {file}; remove it to reset")
  let value = match records.read(file) {
    Ok(found) => records.object(found) ?? {}
    Err(records.FileError.Missing {..}) => { return Ok(Store(routes: {}, probes: {})) }
    Err(_) => { return Err(refusal) }
  }
  return Err(refusal) when records.integer(value, "schema_version") != 1 or "routes" not in value
  let routes = value["routes"].require(Map[Entry]) ?? { |_| return Err(refusal) }
  let probes = (if "probes" in value { value["probes"] } else { {} }).require(Map[Probe]) ?? { |_| return Err(refusal) }
  Ok(Store(routes:, probes:))
}

proc write(directory: Path, store: Store) -> Result[Unit, Error] {
  with root = fs.open_root(directory)? {
    root.write_atomic(p"exhaustion.json".require()?, json.encode({schema_version: 1, routes: store.routes, probes: store.probes})?, mode: 0o600)
  }
}

## The entry that cuts a target off at NOW, or null.
export proc active(directory: Path, target: session_record.Target, now: Int) -> Result[Entry?, Error] {
  let routes = read(directory)?.routes
  for key in keys_of(target) {
    return Ok(routes[key]) when key in routes and routes[key].until > now
  }
  Ok(null)
}

## Whether a target was cut off and its time has passed, so that one worker may probe it.
export proc expired(directory: Path, target: session_record.Target, now: Int) -> Result[Bool, Error] {
  let routes = read(directory)?.routes
  Ok(keys_of(target) |> any { |key| key in routes and routes[key].until <= now })
}

## Takes the one probe of a target's account; false when another worker holds it. A probe expires, so a dead holder blocks nobody for long.
export proc acquire_probe(directory: Path, target: session_record.Target, now: Int) -> Result[Bool, Error] {
  let held = locked(directory)?
  defer { let _ = session_lock.release(held) }
  let store = read(directory)?
  let key = account_key(target)
  return Ok(false) when key in store.probes and store.probes[key].until > now
  var probes = store.probes
  probes[key] = Probe(until: now + PROBE_LEASE, holder: f"{process.current_pid()?}:{records.uuid()?}", acquired_at: records.iso(now)?)
  write(directory, {...store, probes: probes})?
  Ok(true)
}

## Gives the probe of a target's account back.
export proc release_probe(directory: Path, target: session_record.Target) -> Result[Unit, Error] {
  let held = locked(directory)?
  defer { let _ = session_lock.release(held) }
  let store = read(directory)?
  return Ok() when account_key(target) not in store.probes
  write(directory, {...store, probes: store.probes.remove(account_key(target))})
}

pure next_midnight(now: Int) -> Int {
  (now / DAY + 1) * DAY
}

proc judged(target: session_record.Target, error: Str, now: Int) -> Verdict {
  let source = limit_source(error) ?? ""
  let stated = stated_until(error, now)
  let pool = free_pool(target) ?? route_key(target)
  if go_entitlement_error(target.provider, error) {
    {key: GO_POOL, until: stated ?? now + DAY}
  } else if source == "openrouter_free_tier_daily" {
    let midnight = next_midnight(now)
    {key: pool, until: if stated != null and stated > midnight { stated } else { midnight }}
  } else if source == "openrouter_free_tier_per_minute" {
    {key: pool, until: stated ?? now + TRANSIENT}
  } else if source == "openrouter_in_flight_budget" {
    {key: route_key(target), until: stated ?? now + TRANSIENT}
  } else if source in ["openrouter_key_limit", "openrouter_credits"] or (source == "" and CREDIT.matches(error)) {
    {key: account_key(target), until: stated ?? now + DAY}
  } else {
    {key: route_key(target), until: stated ?? now + HOUR}
  }
}

## Records that a target's provider cut it off. An entry that still holds stays, so that looking at a failure again never extends it.
export proc record(directory: Path, target: session_record.Target, error: Str, now: Int) -> Result[Entry, Error] {
  let held = locked(directory)?
  defer { let _ = session_lock.release(held) }
  let store = read(directory)?
  let found = judged(target, error, now)
  return Ok(store.routes[found.key]) when found.key in store.routes and store.routes[found.key].until > now
  let entry = Entry(until: found.until, reason: records.head(error, REASON_LIMIT), recorded_at: records.iso(now)?)
  var routes = store.routes
  routes[found.key] = entry
  write(directory, {...store, routes: routes})?
  Ok(entry)
}
