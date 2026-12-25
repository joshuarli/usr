##! Reads how a Codex worker's run stands from its event log and exit record.

use json_record as records
use process_table
use worker_log

## What a finished or running worker process reported.
export type Outcome = {state: Str, text: Str?, error: Any, usage: Any}

const STOPPED_STATUSES = [129, 130, 137, 143]
const CRASHES = ["SIGABRT", "SIGBUS", "SIGFPE", "SIGILL", "SIGSEGV", "SIGSYS", "SIGTRAP", "SIGXCPU", "SIGXFSZ"]

# Only lines that can match are decoded, because a log holds a megabyte of other events.
pure event_named(line: Str, names: List[Str]) -> Map[Any]? {
  return null when !(names |> any { |name| name in line })
  let event = records.object(json.decode(line) ?? null)
  if event != null and (records.text(event, "type") ?? "") in names { event } else { null }
}

pure first_named(lines: List[Str], names: List[Str]) -> Map[Any]? {
  for line in lines {
    let event = event_named(line, names)
    return event when event != null
  }
  null
}

pure message_of(line: Str) -> Str? {
  let event = event_named(line, ["item.completed"]) ?? {}
  let item = records.object(records.field(event, "item")) ?? {}
  if records.field(item, "type") == "agent_message" { records.text(item, "text") } else { null }
}

# An exit without a terminal event is a failure only when Codex itself ended. A hangup, interrupt, kill or termination, which a shell
# reports as 128 and the signal's number, is an interruption.
proc silent_exit(ran: process_table.Run) -> Str? {
  let record = records.object(records.read(fp"{ran.output}.exit.json") ?? null) ?? {}
  return null when records.integer(record, "pid") != ran.pid
  let code = records.field(record, "code")
  let signal = records.field(record, "signal")
  if code is Int and (signal == null or signal is Str) {
    return f"Codex exited with status {code} without a terminal event" when code not in STOPPED_STATUSES
  }
  if code == null and signal is Str { return f"Codex exited on {signal} without a terminal event" when signal in CRASHES }
  null
}

## The Codex thread a run is on, which a later turn continues, or null while the run has not named one.
export proc thread(ran: process_table.Run) -> Str? {
  let started = first_named(worker_log.lines(fp"{ran.output}") ?? [], ["thread.started"]) ?? {}
  let id = records.text(started, "thread_id") ?? ""
  if id == "" { null } else { id }
}

## The outcome of a Codex run; a run without a trustworthy end is interrupted.
export proc outcome(ran: process_table.Run) -> Outcome {
  return Outcome(state: "running", text: null, error: null, usage: null) when process_table.alive(ran)
  let interrupted = Outcome(state: "interrupted", text: null, error: null, usage: null)
  let lines = worker_log.lines(fp"{ran.output}") ?? []
  let newest = [lines[lines.len() - 1 - index] for index in range(lines.len())]
  let end = first_named(newest, ["turn.completed", "turn.failed"])
  if end == null {
    let failure = silent_exit(ran)
    return if failure == null { interrupted } else { Outcome(state: "failed", text: null, error: failure, usage: null) }
  }
  let started = first_named(lines, ["thread.started"]) ?? {}
  return interrupted when (records.text(started, "thread_id") ?? "") == ""
  var text: Str? = null
  for line in newest {
    text = message_of(line)
    break when text != null
  }
  Outcome(state: if records.field(end, "type") == "turn.completed" { "succeeded" } else { "failed" }, text:,
          error: records.field(end, "error"), usage: records.field(end, "usage"))
}
