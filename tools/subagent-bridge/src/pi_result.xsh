##! Turns what pi-subagents reports about one run into the result that a session record keeps.

use json_record as records

## How a run ended.
export enum Ending: Str { Succeeded = "succeeded", Failed = "failed", Cancelled = "cancelled", TimedOut = "timed_out", Unknown = "unknown_or_interrupted" }

## What a run left, as its result file holds it. SESSION_FILE and RUN_ID name the native session a correction continues.
export type Outcome = {state: Ending, error: Str?, text: Str?, usage: Any}
type Notes = {turns: Int, text: Str}

const RUN_ID = rx"^[a-zA-Z0-9._-]{1,128}$"
const TIMED_OUT = rx"(?i)timed out after [0-9]+\s*ms"
const DEADLINE = "Subagent timed out after the run deadline"
const NO_PROOF = "Native subagent completed without a proof record"
const NOTES_LIMIT = 6000

## Whether an ID can name files.
export pure safe_id(id: Str) -> Bool {
  RUN_ID.matches(id)
}

pure text_of(record: Map[Any]?, name: Str) -> Str? {
  return null when record == null
  let value = records.text(record, name) ?? ""
  if value == "" { null } else { value }
}

pure first_text(values: List[Str?]) -> Str? {
  for value in values { return value when value != null }
  null
}

pure expired(message: Str?) -> Bool {
  message != null and TIMED_OUT.matches(message)
}

pure timed_out(record: Map[Any]?) -> Bool {
  record != null and records.field(record, "timedOut") == true
}

pure number(places: List[Any]) -> Any {
  for value in places { return value when value is Int or value is Float }
  null
}

## The usage that the first of these records reports, in the shape pi-subagents gives it or built from its totals.
export pure usage_of(sources: List[Map[Any]?]) -> Any {
  for source in sources {
    if source != null and records.object(records.field(source, "usage")) != null { return source["usage"] }
  }
  for source in sources {
    continue when source == null
    continue when records.object(records.field(source, "totalTokens")) == null and records.object(records.field(source, "totalCost")) == null
    let tokens = records.object(records.field(source, "totalTokens")) ?? {}
    let cost = records.object(records.field(source, "totalCost")) ?? {}
    let usage: Map[Any] = {
      input: number([records.field(tokens, "input"), records.field(cost, "inputTokens")]),
      output: number([records.field(tokens, "output"), records.field(cost, "outputTokens")]),
      totalTokens: number([records.field(tokens, "total")]), cost: number([records.field(cost, "costUsd")]),
    }
    return {key: value for {key, value} in usage if value != null}
  }
  null
}

pure only(value: Any) -> Map[Any]? {
  let listed = value.require(List[Any]) ?? []
  if listed.len() == 1 { records.object(listed[0]) } else { null }
}

pure proven(text: Str?, usage: Any) -> Outcome {
  if text == null { Outcome(state: .Failed, error: NO_PROOF, text:, usage:) } else { Outcome(state: .Succeeded, error: null, text:, usage:) }
}

## The outcome that a completion event reports. A run succeeds only with one successful child that says something.
export pure of_event(event: Map[Any]) -> Outcome {
  let child = only(records.field(event, "results"))
  let text = text_of(child, "output")
  let error = text_of(child, "error")
  let usage = usage_of([child, event])
  if (records.text(event, "state") ?? "") in ["stopped", "paused"] or (child != null and records.field(child, "stopped") == true) {
    return Outcome(state: .Cancelled, error: error ?? "Native subagent stopped", text:, usage:)
  }
  let late = timed_out(event) or (records.field(event, "results").require(List[Any]) ?? [] |> any { |each| timed_out(records.object(each)) })
  let own = text_of(event, "error")
  if late or expired(error) or expired(own) { return Outcome(state: .TimedOut, error: first_text([error, own, DEADLINE]), text:, usage:) }
  if records.field(event, "success") != true or child == null or records.field(child, "success") != true {
    return Outcome(state: .Failed, error: error ?? "Native subagent failed", text:, usage:)
  }
  proven(text, usage)
}

## The outcome that an answer to a status request reports, or null while the run goes on.
export pure of_status(data: Map[Any]) -> Outcome? {
  let details = records.object(records.field(data, "details")) ?? {}
  let child = only(if records.field(details, "results") is List[Any] { records.field(details, "results") } else { records.field(data, "results") })
  let places = [child, details, data]
  let state = first_text([text_of(details, "state"), text_of(data, "state"), text_of(child, "state")]) ?? ""
  let text = first_text([text_of(child, "output"), text_of(details, "output"), text_of(data, "text")])
  let error = first_text([text_of(child, "error"), text_of(details, "error"), text_of(data, "error")])
  let usage = usage_of(places)
  if state in ["stopped", "cancelled", "canceled"] { return Outcome(state: .Cancelled, error: error ?? "Native subagent stopped", text:, usage:) }
  if places |> any { |place| timed_out(place) or expired(text_of(place, "error")) } { return Outcome(state: .TimedOut, error: error ?? DEADLINE, text:, usage:) }
  let unsuccessful = records.field(details, "success") == false or (child != null and records.field(child, "success") == false)
  if state in ["failed", "error"] or (state in ["succeeded", "completed"] and unsuccessful) {
    return Outcome(state: .Failed, error: error ?? "Native subagent failed", text:, usage:)
  }
  if state in ["succeeded", "completed"] or records.field(details, "success") == true { proven(text, usage) } else { null }
}

proc artifact(root: Path, run_id: Str, runner_late: Bool) -> Outcome? {
  let names = [entry.name for entry in fs.children(root) ?? { |_| return null }]
  let named = [name for name in names if name.starts_with(run_id + "_") and name.ends_with("_meta.json")]
  let meta_name = if named != [] { named[0] } else if "meta.json" in names and root.basename() == run_id { "meta.json" } else { return null }
  let meta = records.object(records.read(root / meta_name) ?? null) ?? {}
  return null when records.field(meta, "runId") != run_id
  let output = records.read_file(root / (if meta_name == "meta.json" { "output.md" } else { f"{meta_name[..-10]}_output.md" })) ?? { |_| return null }
  let text = if output.trim() == "" { null } else { output }
  let error = text_of(meta, "error")
  let usage = usage_of([meta])
  let status = records.field(meta, "exitCode")
  let success = records.field(meta, "success")
  if status == 0 or success == true {
    return if text == null { Outcome(state: .Failed, error: error ?? NO_PROOF, text:, usage:) } else { Outcome(state: .Succeeded, error: null, text:, usage:) }
  }
  if runner_late or expired(error) { return Outcome(state: .TimedOut, error: error ?? DEADLINE, text:, usage:) }
  if error != null or status != null or success == false { Outcome(state: .Failed, error: first_text([error, text, "Native subagent failed"]), text:, usage:) } else { null }
}

## The outcome in the files that a run leaves when it ends, or null before.
export proc of_artifacts(session_directory: Path, async_directory: Str?, run_id: Str) -> Outcome? {
  return null when !safe_id(run_id)
  let late = async_directory != null and timed_out(records.object(records.read(fp"{async_directory ?? ""}/status.json") ?? null))
  if async_directory != null {
    if let found = artifact(fp"{async_directory}", run_id, late) { return found }
  }
  artifact(session_directory / "subagent-artifacts", run_id, late)
}

pure said(part: Any) -> Str {
  let entry = records.object(part) ?? {}
  let kind = records.text(entry, "type") ?? ""
  if kind in ["text", "thinking"] { (records.text(entry, kind) ?? "").trim() } else { "" }
}

# The last things the assistant wrote or thought.
pure notes(transcript: Str) -> Notes? {
  var written: List[Str] = []
  var turns = 0
  for line in transcript.split("\n") {
    let entry = records.object(json.decode(line) ?? null) ?? {}
    continue when records.field(entry, "recordType") != "message" or records.field(entry, "role") != "assistant"
    let content = records.field(records.object(records.field(entry, "message")) ?? {}, "content").require(List[Any]) ?? []
    continue when content == []
    turns += 1
    let parts = [said(part) for part in content if said(part) != ""]
    if parts != [] { written += [parts.join("\n")] }
  }
  return null when written == []
  var kept: List[Str] = []
  var size = 0
  for offset in range(written.len()) {
    let note = written[written.len() - 1 - offset]
    if size + records.units(note) > NOTES_LIMIT {
      if kept == [] { kept = ["…" + records.tail(note, NOTES_LIMIT)] }
      break
    }
    kept = [note, @kept]
    size += records.units(note) + 1
  }
  Notes(turns:, text: kept.join("\n\n"))
}

## Adds to an outcome without success what the worker had found, so that its work is not lost.
export proc with_notes(session_directory: Path, run_id: Str, outcome: Outcome) -> Outcome {
  return outcome when outcome.state == .Succeeded or !safe_id(run_id)
  let artifacts = session_directory / "subagent-artifacts"
  for entry in fs.children(artifacts) ?? { |_| return outcome } {
    continue when !entry.name.starts_with(run_id + "_") or !entry.name.ends_with("_transcript.jsonl")
    guard let found = notes(records.read_file(entry.path) ?? "") else { return outcome }
    let digest = f"Partial work before the run ended ({found.turns} assistant turns; transcript {entry.path}). Last notes, oldest first:\n\n{found.text}"
    return {...outcome, text: if outcome.text == null { digest } else { f"{outcome.text ?? ""}\n\n{digest}" }}
  }
  outcome
}
