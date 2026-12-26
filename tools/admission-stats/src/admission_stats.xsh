##! Sends the job records of agent-admit to Stats as events, once each, and exits. Cron runs it; docs/host-admission.md
##! describes the setup. Without a configuration file it does nothing.
##!
##! jobs.tsv is the durable record, so nothing is queued here. An event says which class of job ended, how, when, after
##! how long, with how much memory and with how much disk traffic. It never holds the leaf's name, a command or a path.

use stats_producer

# The version of the translation from a line to an event. Stats keeps the first event it got for a line.
const RELEASE = "1"
const USAGE = """usage: agent-admit-stats

Sends the job records of agent-admit that Stats does not have yet, and exits.
It does nothing without ~/.config/agent-admit/stats.json. For the setup, see
docs/host-admission.md in https://github.com/joshuarli/usr.

Exit status: 0 when nothing is left to send, 1 when the rest waits for the next
run, 2 for a usage or setup error."""
const MAINTAINER = """
Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""
const ANSWER_LIMIT = 5s
# Stats refuses a longer duration.
const LONGEST_MS = 86400000
const CLASS = rx"^[a-z]{1,32}$"
const ENDED = rx"^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})Z$"

# How far the lines are settled: the first `bytes` bytes of a file whose digest is `sha256`. The digest finds that file
# again after agent-admit has renamed jobs.tsv to jobs.tsv.1. Without a mark, or if neither file begins with these bytes,
# every line is sent again, and Stats counts none of them twice.
type Mark = {bytes: Int, sha256: Str}

type Ending = {outcome: Str, code: Str?}

# One line of the record. `copy` numbers the lines with the same text in one file from 1, and `end` is where it ends.
type Line = {text: Str, copy: Int, file: Bytes, end: Int}

type Waiting = {events: List[stats_producer.Event], lines: Map[Line], dropped: Map[Int]}

proc content(file: Path) -> Result[Bytes, Error] {
  match file.read_bytes() {
    Ok(data) => Ok(data)
    Err(failure) => if failure is NotFound { Ok(b"") } else { Err(failure) }
  }
}

pure begins_with(file: Bytes, mark: Mark) -> Bool {
  mark.bytes <= file.len() and hash.sha256(file[..mark.bytes]).hex() == mark.sha256
}

# The lines of a file that end after `start`. A last line without its newline is still being written.
pure lines_after(file: Bytes, start: Int) -> Result[List[Line], Error] {
  var copies: Map[Int] = {}
  var end = 0
  let pieces = file.utf8()?.split("\n")
  Ok(collect {
    for text in pieces[..-1] {
      end += text.byte_len() + 1
      copies[text] = (copies.get(text) ?? 0) + 1
      yield Line(text:, copy: copies[text], file:, end:) when end > start
    }
  })
}

proc unsettled(state: Path, mark: Mark?) -> Result[List[Line], Error] {
  # The current file first: if it is renamed in between, it is read twice, and not missed.
  let current = content(state / "jobs.tsv")?
  let previous = content(state / "jobs.tsv.1")?
  return lines_after(current, mark.bytes) when mark != null and begins_with(current, mark)
  let settled = if mark != null and begins_with(previous, mark) { mark.bytes } else { 0 }
  Ok(lines_after(previous, settled)? + lines_after(current, 0)?)
}

# A record without --wait has no exit status, and agent-admit does not record why a job was killed: at the memory limit,
# signal 9 means the kernel's out-of-memory kill unless someone sent it by hand.
pure ending(status: Str, exit_code: Int, peak: Int?, granted: Int) -> Ending {
  return Ending(outcome: "ok", code: null) when status == "0"
  return Ending(outcome: "failed", code: "admission.refused") when status == "refused"
  return Ending(outcome: "lost", code: "exit.unrecorded") when status == "-"
  return Ending(outcome: "failed", code: "exit.memory_limit") when exit_code == 137 and peak != null and peak >= granted
  Ending(outcome: "failed", code: if exit_code > 128 { "exit.signal" } else { "exit.nonzero" })
}

# The operation of a line, or an error if the line is not a whole record of agent-admit.
proc operation(config: stats_producer.Config, line: Line) -> Result[stats_producer.Operation, Error] {
  let cells = line.text.split("\t")
  # Lines from before 2026-12-26 end after the exit status.
  fail "not a job" if cells.len() not in [9, 11] or !CLASS.matches(cells[1]) or !ENDED.matches(cells[0])
  let at = [part as Int for part in ENDED.captures(cells[0])[1..]]
  let ended_ms = time.from_calendar(at[0], at[1], at[2], hour: at[3], minute: at[4], second: at[5], utc: true)? / 1000000
  let granted = cells[4] as Int
  let ran_ms = cells[6] as Int * 1000
  let peak = if cells[7] == "-" { null } else { cells[7] as Int }
  let exited = cells[8] not in ["refused", "-"]
  let exit_code = if exited { cells[8] as Int } else { 0 }
  let ended = ending(cells[8], exit_code, peak, granted)
  var work: Map[Int] = {waited_ms: cells[5] as Int * 1000, requested_bytes: cells[3] as Int, granted_bytes: granted}
  if peak != null { work["peak_bytes"] = peak }
  if exited { work["exit_code"] = exit_code }
  if cells.len() == 11 and cells[9] != "-" {
    work["read_bytes"] = cells[9] as Int
    work["written_bytes"] = cells[10] as Int
  }
  # The clock went back, or the job ran for more than a day.
  let measured = ran_ms >= 0 and ran_ms <= LONGEST_MS
  if !measured { work["duration_unknown"] = 1 }
  let record = if line.copy == 1 { line.text } else { f"{line.text}\n{line.copy}" }
  Ok(stats_producer.Operation(
    id: stats_producer.event_id(config, record), ended_ms:, name: f"job.{cells[1]}", outcome: ended.outcome,
    duration_ms: if measured { ran_ms } else { 0 }, work:, release: RELEASE, error_code: ended.code,
  ))
}

proc prepare(config: stats_producer.Config, lines: List[Line]) -> Result[Waiting, Error] {
  let now = time.now()
  var events: List[stats_producer.Event] = []
  var by_id: Map[Line] = {}
  var dropped: Map[Int] = {}
  for line in lines {
    let event = if let Ok(described) = operation(config, line) {
      stats_producer.build(config, described, now)
    } else {
      Err(stats_producer.EventError.Refused(code: "unreadable", message: "not a job"))
    }
    match event {
      Ok(built) => {
        # Twins on both sides of a rotation have one id, and count as one job.
        if built.id not in by_id {
          events += [built]
          by_id[built.id] = line
        }
      }
      Err(stats_producer.EventError.Refused {code, ..}) => { dropped[code] = (dropped.get(code) ?? 0) + 1 }
      Err(failure) => { return Err(failure) }
    }
  }
  Ok(Waiting(events:, lines: by_id, dropped:))
}

proc settle(file: Path, line: Line) {
  let mark = Mark(bytes: line.end, sha256: hash.sha256(line.file[..line.end]).hex())
  file.write_atomic(json.encode(mark)? + "\n")
}

# agent-admit's directory below one of the user's base directories, as agent-admit itself finds it.
proc directory(variable: Str, usual: Str) -> Result[Path, Error] {
  let chosen = env.get(variable) ?? ""
  Ok(fp"{if chosen == "" { f"{e"HOME"?}/{usual}" } else { chosen }}/agent-admit")
}

# Send in order and move the mark after each settled batch. Two runs at once only send some lines twice.
proc main() -> Result[Int, Error] {
  let config = stats_producer.load(directory("XDG_CONFIG_HOME", ".config")? / "stats.json")?
  return Ok(0) when config == null
  let state = directory("XDG_STATE_HOME", ".local/state")?
  let marked = state / "stats-sent.json"
  let mark = if marked.exists() { json.read(marked)?.require(Mark)? } else { null }
  let lines = unsettled(state, mark)?
  let waiting = prepare(config, lines)?
  var dropped = waiting.dropped
  var stored = 0
  var known = 0
  var batches = stats_producer.batches(waiting.events)?
  let by_id = {event.id: event for event in waiting.events}
  var left = ""
  while !batches.is_empty() and left == "" {
    let batch = batches[0]
    batches = batches[1..]
    let final = waiting.lines[batch.ids[-1]]
    match stats_producer.send(config, batch, deadline: ANSWER_LIMIT) {
      stats_producer.Acknowledged(counts) => {
        stored += counts.accepted
        known += counts.duplicate
        settle(marked, final)
      }
      stats_producer.Conflict(refusal) | stats_producer.Refused(refusal) => {
        if refusal.code == "future_event" {
          # The receiver's clock is behind this one, and reaches the event later.
          left = refusal.code
        } else if refusal.id == null {
          # Stats does not say which event it refused, so halve the batch until it is alone.
          let middle = batch.ids.len() / 2
          for half in [batch.ids[middle..], batch.ids[..middle]] {
            batches = stats_producer.batches([by_id[id] for id in half])? + batches
          }
        } else {
          dropped[refusal.code] = (dropped.get(refusal.code) ?? 0) + 1
          settle(marked, final)
        }
      }
      stats_producer.RateLimited => { left = "rate_limited" }
      stats_producer.Misconfigured(code) | stats_producer.Uncertain(code) => { left = code }
    }
  }
  if left == "" and !lines.is_empty() { settle(marked, lines[-1]) }
  print f"{stored} stored, {known} already known"
  for {key, value} in dropped { print f"{value} dropped: {key}" }
  return Ok(0) when left == ""
  eprint f"agent-admit-stats: the rest waits for the next run: {left}"
  Ok(1)
}

if !args.is_empty() {
  if args in [["-h"], ["--help"]] {
    print $USAGE
    print $MAINTAINER
    exit 0
  }
  eprint $USAGE
  exit 2
}
match main() {
  Ok(code) => { exit code }
  Err(failure) => {
    eprint f"agent-admit-stats: {failure.message}"
    exit 2
  }
}
