##! Gate observations: how the provider rows of one required gate resolve it, and which expected jobs ran.

use clock
use evidence
use jv

## Every conclusion that finishes a gate.
export const TERMINAL = ["success", "skipped", "neutral", "failure", "cancelled", "timed_out", "canceled"]

## How a gate resolved, and the observation that settled it.
export type Resolution = {state: evidence.GateOutcome, via: evidence.Observation?}

## One kind of expected job: a name or glob and how many instances must succeed.
export type ExpectedJob = {pattern: Str, instances: Int}

type Bucket = {key: Str, items: List[evidence.Observation]}

proc text_of(value: Any) -> Str? {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => null
  }
}

## The seconds between two timestamps, or null when either is missing or unreadable.
export proc step_duration(started: Any, completed: Any) -> Float? {
  let first = text_of(started)
  let second = text_of(completed)
  if first == null or second == null { return null }
  match clock.seconds_between(first, second) {
    Ok(seconds) => seconds
    Err(_) => null
  }
}

## One provider observation of a gate.
export proc gate_observation(source: Str, app: Str?, identity: Int?, run_id: Str?, attempt: Int?, state: Str, conclusion: Any, started: Any, completed: Any) -> evidence.Observation {
  evidence.Observation(
    source: source,
    app: app,
    id: identity,
    run_id: run_id,
    attempt: attempt,
    state: state,
    conclusion: text_of(conclusion),
    started_at: text_of(started),
    completed_at: text_of(completed),
    duration_s: step_duration(started, completed),
  )
}

proc is_terminal(item: evidence.Observation) -> Bool {
  let conclusion = item.conclusion
  item.state == "completed" and conclusion != null and conclusion in TERMINAL
}

proc governing_observation(observations: List[evidence.Observation]) -> evidence.Observation? {
  if observations.len() == 1 { return observations[0] }
  var identified = true
  for item in observations {
    if item.id == null { identified = false }
  }
  var best = observations[0]
  if identified {
    for item in observations {
      if (item.id ?? 0) > (best.id ?? 0) { best = item }
    }
    return best
  }
  for item in observations {
    if !is_terminal(item) { return null }
  }
  for item in observations {
    let started = item.started_at ?? ""
    let best_started = best.started_at ?? ""
    if started > best_started or (started == best_started and (item.completed_at ?? "") > (best.completed_at ?? "")) {
      best = item
    }
  }
  best
}

proc bad_outcome(conclusion: Str) -> evidence.GateOutcome {
  match conclusion {
    "cancelled" => .GateCancelled
    "timed_out" => .GateTimedOut
    "canceled" => .GateCanceled
    else => .GateFailure
  }
}

## The state a gate resolves to from every observation of it.
export proc resolve_gate(observations: List[evidence.Observation]) -> Resolution {
  if observations.len() == 0 { return Resolution(state: .GateUnobserved, via: null) }
  var buckets: List[Bucket] = []
  for item in observations {
    let sequence = if item.source == "statuses" { "status" } else { "check" }
    let key = sequence + "\t" + evidence.py_text(item.app)
    var placed = false
    var next: List[Bucket] = []
    for bucket in buckets {
      if bucket.key == key {
        next = next.push(Bucket(key: key, items: bucket.items.push(item)))
        placed = true
      } else {
        next = next.push(bucket)
      }
    }
    if !placed { next = next.push(Bucket(key: key, items: [item])) }
    buckets = next
  }
  var latest: List[evidence.Observation] = []
  for bucket in buckets {
    let governing = governing_observation(bucket.items)
    if governing == null { return Resolution(state: .GateUnresolved, via: null) }
    latest = latest.push(governing)
  }
  for item in latest {
    let conclusion = item.conclusion
    if is_terminal(item) and conclusion != null and conclusion in evidence.TERMINAL_BAD {
      return Resolution(state: bad_outcome(conclusion), via: item)
    }
  }
  for item in latest {
    if !is_terminal(item) { return Resolution(state: .GateRunning, via: null) }
  }
  var via = latest[latest.len() - 1]
  var found = false
  for item in latest {
    let completed = item.completed_at
    if completed != null {
      if !found or completed > (via.completed_at ?? "") {
        via = item
        found = true
      }
    }
  }
  var all_skipped = true
  for item in latest {
    if item.conclusion != "skipped" { all_skipped = false }
  }
  if all_skipped { return Resolution(state: .GateSkipped, via: via) }
  Resolution(state: .GateSuccess, via: via)
}

proc regex_escape(char: Str) -> Str {
  if char in ["\\", ".", "^", "$", "*", "+", "?", "{", "}", "[", "]", "|", "(", ")", "-", "&", "~", "#", " "] { "\\" + char } else { char }
}

proc translate_glob(pattern: Str) -> Str {
  let chars = pattern.split("")
  var out = "(?s)^"
  var index = 0
  var after_star = false
  while index < chars.len() {
    let char = chars[index]
    index += 1
    if char == "*" {
      if !after_star { out += ".*" }
      after_star = true
      continue
    }
    after_star = false
    if char == "?" {
      out += "."
    } else if char == "[" {
      var close = index
      if close < chars.len() and chars[close] == "!" { close += 1 }
      if close < chars.len() and chars[close] == "]" { close += 1 }
      while close < chars.len() and chars[close] != "]" { close += 1 }
      if close >= chars.len() {
        out += "\\["
      } else {
        var stuff = chars[index..close].join("")
        index = close + 1
        stuff = stuff.replace("\\", with: "\\\\")
        for mark in ["&", "~", "|", "["] {
          stuff = stuff.replace(mark, with: "\\" + mark)
        }
        if stuff.starts_with("!") {
          stuff = "^" + stuff.byte_slice(1)
        } else if stuff.starts_with("^") {
          stuff = "\\" + stuff
        }
        out += "[" + stuff + "]"
      }
    } else {
      out += regex_escape(char)
    }
  }
  out + "$"
}

## Whether a name matches a shell glob, case-sensitively.
export proc glob_matches(name: Str, pattern: Str) -> Result[Bool, Error] {
  let compiled = regex.compile(translate_glob(pattern))?
  Ok(compiled.matches(name))
}

proc first_text(first: Str?, second: Str?) -> Str {
  if first != null and first != "" { return first }
  if second != null and second != "" { return second }
  "unknown"
}

## Why the designated jobs do not meet an expected job, or null when they do.
export proc coverage_gap(expected: ExpectedJob, designated: List[evidence.JobReceipt]) -> Result[Str?, Error] {
  var matching: List[evidence.JobReceipt] = []
  for receipt in designated {
    if glob_matches(receipt.name, expected.pattern)? { matching = matching.push(receipt) }
  }
  let ordered_matches = matching |> sort-by .name
  var unsuccessful: List[Str] = []
  for receipt in ordered_matches {
    if receipt.conclusion != "success" {
      unsuccessful = unsuccessful.push(receipt.name + " " + first_text(receipt.conclusion, receipt.status))
    }
  }
  if ordered_matches.len() == expected.instances and unsuccessful.len() == 0 { return Ok(null) }
  var gap = expected.pattern + ": " + f"{ordered_matches.len() - unsuccessful.len()}" + " of " + f"{expected.instances}" + " expected instances succeeded"
  if ordered_matches.len() != expected.instances { gap += " (" + f"{ordered_matches.len()}" + " matching jobs)" }
  if unsuccessful.len() > 0 { gap += " (" + unsuccessful.join(", ") + ")" }
  Ok(gap)
}

## A numbered shard and its runner labels in one workflow attempt.
export type Shard = {family: Str, ordinal: Int, count: Int, labels: List[Str], seconds: Float?}

## Accept explicit "Test shard native 2/3" families. Keep incomplete members
## so that a failed or duplicate row cannot disappear from the comparison.
export proc shard(name: Str, labels: Any, seconds: Float?) -> Shard? {
  let parts = rx"(?i)^((?:.* )?shard(?: .+)?) ([0-9]+)/([0-9]+)$".captures(name)
  return null unless parts.len() == 4
  let runners = labels.require(List[Str]) ?? []
  Shard(family: parts[1], ordinal: parts[2].parse_int() ?? 0, count: parts[3].parse_int() ?? 0, labels: runners |> sort(), seconds:)
}

## Execution spread for complete successful families on the same runner class.
export type Spread = {family: Str, labels: List[Str], jobs: Int, shortest_s: Float, longest_s: Float, spread_s: Float}

## Measure elapsed job durations. Setup and unavoidable serial work are included.
export pure shard_spreads(shards: List[Shard]) -> List[Spread] {
  var result: List[Spread] = []
  for group in shards |> group-by .family {
    let ordered = group.items |> sort-by .ordinal
    let labels = ordered[0].labels
    continue when ordered.len() < 2 or labels.is_empty() or "" in labels
    let times = collect {
      for i in range(ordered.len()) {
        let part = ordered[i]
        break when part.count != ordered.len() or part.ordinal != i + 1 or part.labels != labels
        guard let elapsed = part.seconds else { break }
        yield elapsed
      }
    }
    continue when times.len() != ordered.len()
    let sorted = times |> sort()
    result += [Spread(family: group.key, labels:, jobs: sorted.len(), shortest_s: sorted[0], longest_s: sorted[-1], spread_s: sorted[-1] - sorted[0])]
  }
  result |> sort-by(desc: true) .spread_s
}
