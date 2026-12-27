##! Where the tokens of Claude Code sessions went: one row per session and subagent, in units of one uncached input token.

use instant
use observe
use readers
use scan
use transcript
use tui
use view

## One report: a harness, a home directory, a half-open time window and the output form.
export type Request = {harness: transcript.Harness, home: Path, since: Str, end: Str?, as_json: Bool}

type Totals = {calls: Int, input: Int, write: Int, read: Int, output: Int, over_200k: Int, wait_only: Int, rewrites: Int, context: Int,
               units: Float, share: Float}
type Agent = {session: Str, agent: Str?, cwd: Str?, transcript: Str, totals: Totals}
type Model = {model: Str, totals: Totals, context_share: Float, output_share: Float, rewrite_share: Float, wait_only_share: Float, agents: List[Agent]}
type Report = {weights: Map[Float], models: List[Model]}

type UnknownCounts = {input_tokens: Int, output_tokens: Int, reasoning_tokens: Int, cache_read_tokens: Int, cache_write_tokens: Int}
type UsageTotals = {calls: Int, input_tokens: Int?, output_tokens: Int?, reasoning_tokens: Int?, cache_read_tokens: Int?,
                    cache_write_tokens: Int?, unknown: UnknownCounts}
type PurposeCost = {purpose: Str, totals: UsageTotals}
type SessionCost = {session: Str, workspace: Str?, totals: UsageTotals, purposes: List[PurposeCost]}
type ModelCost = {model: Str, totals: UsageTotals, purposes: List[PurposeCost], sessions: List[SessionCost]}
type XfxEffect = {session: Str, task: Str, key: Str, operation: Str, state: Str, note: Str?, resolution: Str?}
type XfxReport = {harness: Str, since: Str, until: Str?, models: List[ModelCost], duplicates_skipped: Int,
                  unknown_timestamp_calls: Int, session_timestamp_fallback_calls: Int, unresolved_effects: List[XfxEffect]}
type XfxCall = {request: Str, session: Str, workspace: Str?, model: Str, purpose: Str, input_tokens: Int?,
                output_tokens: Int?, reasoning_tokens: Int?, cache_read_tokens: Int?, cache_write_tokens: Int?}
type UsageCall = {request: Str, session: Str, workspace: Str?, model: Str, input_tokens: Int?, output_tokens: Int?,
                  reasoning_tokens: Int?, cache_read_tokens: Int?, cache_write_tokens: Int?}
type UsageSessionCost = {session: Str, workspace: Str?, totals: UsageTotals}
type UsageModelCost = {model: Str, totals: UsageTotals, sessions: List[UsageSessionCost]}
type UsageReport = {harness: Str, since: Str, until: Str?, models: List[UsageModelCost], duplicates_skipped: Int,
                    unknown_timestamp_calls: Int, missing_usage_calls: Int}

const XFX_PURPOSES = ["primary", "auxiliary", "compaction", "aborted", "interrupted"]

const CALL = r"""select(.type == "assistant" and (.message.usage | type) == "object" and .message.model != "<synthetic>")
| .message as $message | $message.usage as $usage
| {id: $message.id, at: .timestamp, session: .sessionId, agent: .agentId, cwd, model: $message.model, transcript: $file,
   input: ($usage.input_tokens // 0), write: ($usage.cache_creation_input_tokens // 0),
   write_1h: ($usage.cache_creation.ephemeral_1h_input_tokens // 0), read: ($usage.cache_read_input_tokens // 0),
   output: ($usage.output_tokens // 0),
   tools: [$message.content[]? | select(.type == "tool_use") | .name], text: any($message.content[]?; .type == "text")}"""

const PI_PROJECT = r"""fromjson?
| select(type == "object" and .type == "message" and (.message | type) == "object" and .message.role == "assistant")
| .message as $m
| (if ($m.usage | type) == "object" then $m.usage else {} end) as $u
| {record: (.id // null), response: ($m.responseId // null), at: (.timestamp // null), model: ($m.model // null),
   has_usage: (($m.usage | type) == "object"), input: ($u.input // null), output: ($u.output // null),
   reasoning: ($u.reasoning // null), cache_read: ($u.cacheRead // null), cache_write: ($u.cacheWrite // null)}"""

const CODEX_PROJECT = r"""fromjson?
| select(type == "object")
| if .type == "session_meta" and (.payload | type) == "object" then
    {kind: "meta", session: (.payload.id // .payload.session_id // null), workspace: (.payload.cwd // null)}
  elif .type == "turn_context" and (.payload | type) == "object" then
    {kind: "turn", model: (.payload.model // null)}
  elif .type == "event_msg" and (.payload | type) == "object" and .payload.type == "token_count" then
    .payload as $payload
    | (if ($payload.info | type) == "object" then $payload.info.last_token_usage else null end) as $usage
    | {kind: "count", ordinal: (.ordinal // null), at: (.timestamp // $payload.timestamp // null),
       has_usage: (($usage | type) == "object"), input: ($usage.input_tokens // null),
       output: ($usage.output_tokens // null), reasoning: ($usage.reasoning_output_tokens // null),
       cache_read: ($usage.cached_input_tokens // null), cache_write: ($usage.cache_write_input_tokens // null)}
  else empty end"""

const REPORT = r"""def most(f): map(f) | max;
def sum(f): map(f) | add // 0;
def part($whole): if $whole > 0 then . / $whole else 0 end;
{input: 1.0, write_5m: 1.25, write_1h: 2.0, read: 0.1, output: 5.0} as $weights
| def totals($whole):
    sum(.units) as $units
    | {calls: length, input: sum(.input), write: sum(.write), read: sum(.read), output: sum(.output),
       over_200k: (map(select(.context > 200000)) | length), wait_only: (map(select(.wait_only)) | length),
       rewrites: (map(select(.rewrite)) | length), context: (sum(.context) / length | floor),
       units: ($units * 1.0), share: ($units | part($whole) * 1.0)};
group_by(.id)
| map(.[0] + {input: most(.input), write: most(.write), write_1h: most(.write_1h), read: most(.read), output: most(.output),
              tools: (map(.tools) | add | unique), text: any(.[]; .text)}
      | .context = .input + .write + .read
      | .wait_only = ((.text | not) and .tools == ["Poll"])
      | .written = $weights.write_5m * (.write - .write_1h) + $weights.write_1h * .write_1h
      | .units = $weights.input * .input + .written + $weights.read * .read + $weights.output * .output)
| group_by([.session, .agent, .model])
| map(sort_by(.at) | [.[0] + {rewrite: false}] + (.[1:] | map(.rewrite = (.write > 40000))))
| add // []
| group_by(.model)
| map(sum(.units) as $whole
      | {model: .[0].model, totals: totals($whole),
         context_share: (sum(.units - $weights.output * .output) | part($whole) * 1.0),
         output_share: (sum($weights.output * .output) | part($whole) * 1.0),
         rewrite_share: (map(select(.rewrite)) | sum(.written) | part($whole) * 1.0),
         wait_only_share: (map(select(.wait_only)) | sum(.units) | part($whole) * 1.0),
         agents: (group_by([.session, .agent])
                  | map({session: .[0].session, agent: .[0].agent, cwd: .[0].cwd, transcript: .[0].transcript, totals: totals($whole)})
                  | sort_by(-.totals.units))})
| {weights: $weights, models: sort_by(-.totals.units)}"""

const HEADINGS = ["share", "calls", "context", "written", "read", "output", ">200k", "waits", "rewrites"]
const WIDTHS = [6, 7, 9, 9, 9, 9, 7, 7, 10]

proc percent(value: Float) -> Result[Str, Error] {
  Ok((value * 100.0).format_number("f", 0)? + "%")
}

proc tokens(count: Int) -> Result[Str, Error] {
  if count >= 1000000 { return Ok((count.float() / 1000000.0).format_number("f", 1)? + "M") }
  if count >= 1000 { return Ok((count.float() / 1000.0).format_number("f", 0)? + "k") }
  Ok(f"{count}")
}

proc columns(cells: List[Str], label: Str) -> Str {
  [tui.left_pad(cells[index], WIDTHS[index]) for index in range(0, cells.len())].join(separator: "") + "  " + label
}

proc row(totals: Totals, label: Str) -> Result[Str, Error] {
  Ok(columns([percent(totals.share)?, f"{totals.calls}", tokens(totals.context)?, tokens(totals.write)?, tokens(totals.read)?,
              tokens(totals.output)?, f"{totals.over_200k}", f"{totals.wait_only}", f"{totals.rewrites}"], label))
}

proc label_of(agent: Agent) -> Str {
  let session = agent.session.byte_slice(0, 8)
  guard let id = agent.agent else { return f"{session} {fp"{agent.cwd ?? "unknown"}".basename()}" }
  if let Ok(text) = fp"{agent.transcript}".with_ext("meta.json").read_text() {
    if let Ok(found) = json.decode(text) { return f"{session}   agent {view.text_member(found, "description") ?? id}" }
  }
  f"{session}   agent {id}"
}

proc rendered(report: Report) -> Result[Str, Error] {
  var lines: List[Str] = []
  for model in report.models {
    lines += [f"{model.model}: context {percent(model.context_share)?}, output {percent(model.output_share)?}, " +
              f"cache rewrites {percent(model.rewrite_share)?}, wait-only calls {percent(model.wait_only_share)?}",
              columns(HEADINGS, "session")]
    for agent in model.agents { lines += [row(agent.totals, label_of(agent))?] }
    lines += [row(model.totals, "total")?, ""]
  }
  if lines.is_empty() { return Ok("no model calls in this window\n") }
  Ok(lines.join(separator: "\n"))
}

proc sum_known(values: List[Int?]) -> Int? {
  var total = 0
  var known = 0
  for value in values {
    if let number = value { total += number; known += 1 }
  }
  if known == 0 { null } else { total }
}

proc missing(values: List[Int?]) -> Int {
  var count = 0
  for value in values { if value == null { count += 1 } }
  count
}

proc totals_of(calls: List[XfxCall]) -> UsageTotals {
  var inputs: List[Int?] = []
  var outputs: List[Int?] = []
  var reasonings: List[Int?] = []
  var reads: List[Int?] = []
  var writes: List[Int?] = []
  for call in calls {
    inputs = inputs + [call.input_tokens]
    outputs = outputs + [call.output_tokens]
    reasonings = reasonings + [call.reasoning_tokens]
    reads = reads + [call.cache_read_tokens]
    writes = writes + [call.cache_write_tokens]
  }
  UsageTotals(calls: calls.len(), input_tokens: sum_known(inputs), output_tokens: sum_known(outputs),
              reasoning_tokens: sum_known(reasonings), cache_read_tokens: sum_known(reads),
              cache_write_tokens: sum_known(writes),
              unknown: UnknownCounts(input_tokens: missing(inputs), output_tokens: missing(outputs),
                                     reasoning_tokens: missing(reasonings), cache_read_tokens: missing(reads),
                                     cache_write_tokens: missing(writes)))
}

proc purpose_costs(calls: List[XfxCall]) -> List[PurposeCost] {
  var rows: List[PurposeCost] = []
  for purpose in XFX_PURPOSES {
    let selected = [call for call in calls if call.purpose == purpose]
    rows = rows + [PurposeCost(purpose: purpose, totals: totals_of(selected))]
  }
  rows
}

proc unique_sorted(values: List[Str]) -> List[Str] {
  var out: List[Str] = []
  for value in values { if !(value in out) { out = out + [value] } }
  out |> sort()
}

proc token_text(value: Int?) -> Result[Str, Error] {
  if let count = value { return tokens(count) }
  Ok("unknown")
}

proc unknown_text(counts: UnknownCounts) -> Str {
  var parts: List[Str] = []
  for pair in [{name: "input_tokens", value: counts.input_tokens}, {name: "output_tokens", value: counts.output_tokens},
               {name: "reasoning_tokens", value: counts.reasoning_tokens}, {name: "cache_read_tokens", value: counts.cache_read_tokens},
               {name: "cache_write_tokens", value: counts.cache_write_tokens}] {
    if pair.value > 0 { parts = parts + [f"{pair.name}={pair.value}"] }
  }
  if parts.is_empty() { return "none" }
  parts.join(separator: ", ")
}

proc totals_line(totals: UsageTotals) -> Result[Str, Error] {
  Ok(f"calls {totals.calls}, input {token_text(totals.input_tokens)?}, output {token_text(totals.output_tokens)?}, " +
     f"reasoning {token_text(totals.reasoning_tokens)?}, cache-read {token_text(totals.cache_read_tokens)?}, " +
     f"cache-write {token_text(totals.cache_write_tokens)?}, unknown {unknown_text(totals.unknown)}")
}

proc rendered_xfx(report: XfxReport) -> Result[Str, Error] {
  if report.models.is_empty() and report.unresolved_effects.is_empty() { return Ok("no model requests in this window\n") }
  var lines: List[Str] = []
  for model in report.models {
    var counts: List[Str] = []
    for purpose in model.purposes { counts = counts + [f"{purpose.purpose} {purpose.totals.calls}"] }
    lines = lines + [f"{model.model}: calls {model.totals.calls} (" + counts.join(separator: ", ") + ")",
                     "  total: " + totals_line(model.totals)?]
    for purpose in model.purposes {
      if purpose.totals.calls > 0 {
        lines = lines + [f"  {purpose.purpose}: " + totals_line(purpose.totals)?]
      }
    }
    for session in model.sessions {
      let place = session.workspace ?? "unknown"
      lines = lines + [f"  session {session.session} {place}: " + totals_line(session.totals)?]
    }
    lines = lines + [""]
  }
  if report.duplicates_skipped > 0 {
    lines = lines + [f"{report.duplicates_skipped} duplicate model requests skipped by request id"]
  }
  if report.session_timestamp_fallback_calls > 0 {
    lines = lines + [f"{report.session_timestamp_fallback_calls} model requests used the session updated_at timestamp"]
  }
  if report.unknown_timestamp_calls > 0 {
    lines = lines + [f"{report.unknown_timestamp_calls} model requests have no recorded timestamp and are outside the window"]
  }
  if !report.unresolved_effects.is_empty() {
    lines = lines + [f"{report.unresolved_effects.len()} unresolved xd effects in doubt or unknown; resolve with xd.xsh resolve:"]
    for effect in report.unresolved_effects {
      let note = if let text = effect.note { f" ({text})" } else { "" }
      lines = lines + [f"  {effect.session} {effect.task} {effect.key} {effect.operation}: {effect.state}{note}"]
    }
  }
  Ok(lines.join(separator: "\n") + "\n")
}

proc xfx_report(request: Request) -> Result[Int, Error] {
  let since_ns = scan.instant_of(request.since, "--since")?
  let since = since_ns / 1000
  var until_value: Int? = null
  if let end = request.end { until_value = scan.instant_of(end, "--until")? / 1000 }
  let docs = observe.documents(request.home)?
  var calls: List[XfxCall] = []
  var seen: List[Str] = []
  var duplicates = 0
  var unknown_timestamps = 0
  var fallback_calls = 0
  var unresolved_effects: List[XfxEffect] = []
  for item in docs {
    for task in view.elements(view.member(item.document, "xd")) {
      let task_id = view.text_member(task, "task_id") ?? "unknown"
      for effect in view.elements(view.member(task, "effects")) {
        let state = view.text_member(effect, "state") ?? "unknown"
        if state == "doubt" or state == "unknown" {
          unresolved_effects = unresolved_effects + [XfxEffect(session: item.id, task: task_id,
                                                               key: view.text_member(effect, "key") ?? "unknown",
                                                               operation: view.text_member(effect, "operation") ?? "unknown",
                                                               state: state, note: view.text_member(effect, "note"),
                                                               resolution: view.text_member(effect, "resolution"))]
        }
      }
    }
    let session = view.fields(view.member(item.document, "session")) ?? {}
    let workspace_map = view.fields(view.member(session, "workspace"))
    let workspace = if let ws = workspace_map { view.string(ws.get("cwd") ?? null) } else { null }
    let session_stamp = observe.time_micros(session.get("updated_at") ?? null)?
    var position = 0
    for raw in view.elements(view.member(item.document, "usage")) {
      let recorded_stamp = observe.time_micros(view.member(raw, "timestamp"))?
      var at = 0
      if let value = recorded_stamp {
        at = value
      } else if let session_time = session_stamp {
        at = session_time
        fallback_calls += 1
      } else {
        unknown_timestamps += 1
        position += 1
        continue
      }
      if at < since {
        position += 1
        continue
      }
      if let limit = until_value {
        if at >= limit {
          position += 1
          continue
        }
      }
      let request_id = view.text_member(raw, "request_id")
      let key = if request_id != null and request_id != "" { request_id ?? "" } else { f"{item.id}:{position}" }
      position += 1
      if key in seen { duplicates += 1; continue }
      seen = seen + [key]
      calls = calls + [XfxCall(request: key, session: item.id, workspace: workspace,
                               model: view.text_member(raw, "model") ?? "unknown",
                               purpose: view.text_member(raw, "purpose") ?? "unknown",
                               input_tokens: view.integer(view.member(raw, "input_tokens")),
                               output_tokens: view.integer(view.member(raw, "output_tokens")),
                               reasoning_tokens: view.integer(view.member(raw, "reasoning_tokens")),
                               cache_read_tokens: view.integer(view.member(raw, "cache_read_tokens")),
                               cache_write_tokens: view.integer(view.member(raw, "cache_write_tokens")))]
    }
  }
  var models: List[ModelCost] = []
  for model in unique_sorted([call.model for call in calls]) {
    let model_calls = [call for call in calls if call.model == model]
    var sessions: List[SessionCost] = []
    for session in unique_sorted([call.session for call in model_calls]) {
      let session_calls = [call for call in model_calls if call.session == session]
      var place: Str? = null
      for call in session_calls { if place == null { place = call.workspace } }
      sessions = sessions + [SessionCost(session: session, workspace: place, totals: totals_of(session_calls),
                                        purposes: purpose_costs(session_calls))]
    }
    models = models + [ModelCost(model: model, totals: totals_of(model_calls), purposes: purpose_costs(model_calls),
                                 sessions: sessions)]
  }
  let report = XfxReport(harness: "xfx", since: request.since, until: request.end, models: models,
                         duplicates_skipped: duplicates, unknown_timestamp_calls: unknown_timestamps,
                         session_timestamp_fallback_calls: fallback_calls, unresolved_effects: unresolved_effects)
  if request.as_json {
    io.write_stdout(json.encode(report, pretty: true)? + "\n")?
  } else {
    io.write_stdout(rendered_xfx(report)?)?
  }
  Ok(docs.len())
}

proc usage_totals_of(calls: List[UsageCall]) -> UsageTotals {
  var inputs: List[Int?] = []
  var outputs: List[Int?] = []
  var reasonings: List[Int?] = []
  var reads: List[Int?] = []
  var writes: List[Int?] = []
  for call in calls {
    inputs = inputs + [call.input_tokens]
    outputs = outputs + [call.output_tokens]
    reasonings = reasonings + [call.reasoning_tokens]
    reads = reads + [call.cache_read_tokens]
    writes = writes + [call.cache_write_tokens]
  }
  UsageTotals(calls: calls.len(), input_tokens: sum_known(inputs), output_tokens: sum_known(outputs),
              reasoning_tokens: sum_known(reasonings), cache_read_tokens: sum_known(reads),
              cache_write_tokens: sum_known(writes),
              unknown: UnknownCounts(input_tokens: missing(inputs), output_tokens: missing(outputs),
                                     reasoning_tokens: missing(reasonings), cache_read_tokens: missing(reads),
                                     cache_write_tokens: missing(writes)))
}

proc rendered_usage(report: UsageReport, duplicate_subject: Str, missing_subject: Str) -> Result[Str, Error] {
  if report.models.is_empty() { return Ok("no model requests in this window\n") }
  var lines: List[Str] = []
  for model in report.models {
    lines = lines + [f"{model.model}: calls {model.totals.calls}", "  total: " + totals_line(model.totals)?]
    for session in model.sessions {
      let place = session.workspace ?? "unknown"
      lines = lines + [f"  session {session.session} {place}: " + totals_line(session.totals)?]
    }
    lines = lines + [""]
  }
  if report.duplicates_skipped > 0 {
    lines = lines + [f"{report.duplicates_skipped} duplicate {duplicate_subject} skipped"]
  }
  if report.unknown_timestamp_calls > 0 {
    lines = lines + [f"{report.unknown_timestamp_calls} model requests have no recorded timestamp and are outside the window"]
  }
  if report.missing_usage_calls > 0 {
    lines = lines + [f"{report.missing_usage_calls} {missing_subject} record no usage object; their token fields stay unknown"]
  }
  Ok(lines.join(separator: "\n") + "\n")
}

proc pi_report(request: Request) -> Result[Int, Error] {
  let since_ns = scan.instant_of(request.since, "--since")?
  let since = since_ns / 1000
  var until_value: Int? = null
  if let end = request.end { until_value = scan.instant_of(end, "--until")? / 1000 }
  let window = scan.Request(harness: transcript.Pi, home: request.home, since: request.since, end: request.end,
                            literals: [], filter: PI_PROJECT)
  let names = scan.transcripts(window)?
  var calls: List[UsageCall] = []
  var seen: List[Str] = []
  var duplicates = 0
  var unknown_timestamps = 0
  var missing_usage = 0
  for name in names {
    let header = readers.pi_header(Path(name))?
    let session = header.id ?? "unknown"
    let projected = run.text jaq -Rrc $PI_PROJECT -- $name
    var position = 0
    for line in projected.split("\n") {
      if line.trim() == "" { continue }
      let raw = json.decode(line)?
      var stamp: Int? = null
      if let text = view.text_member(raw, "at") {
        if text != "" { stamp = instant.parse_timestamp(text)? }
      }
      let response = view.text_member(raw, "response")
      let record = view.text_member(raw, "record")
      let key = if response != null and response != "" {
        response ?? ""
      } else if record != null and record != "" {
        record ?? ""
      } else {
        f"{session}:{position}"
      }
      position += 1
      if stamp == null {
        unknown_timestamps += 1
        continue
      }
      let at = stamp ?? 0
      if at < since { continue }
      if let limit = until_value { if at >= limit { continue } }
      if key in seen { duplicates += 1; continue }
      seen = seen + [key]
      if !view.is_true(view.member(raw, "has_usage")) { missing_usage += 1 }
      calls = calls + [UsageCall(request: key, session: session, workspace: header.workspace,
                              model: view.text_member(raw, "model") ?? "unknown",
                              input_tokens: view.integer(view.member(raw, "input")),
                              output_tokens: view.integer(view.member(raw, "output")),
                              reasoning_tokens: view.integer(view.member(raw, "reasoning")),
                              cache_read_tokens: view.integer(view.member(raw, "cache_read")),
                              cache_write_tokens: view.integer(view.member(raw, "cache_write")))]
    }
  }
  var models: List[UsageModelCost] = []
  for model in unique_sorted([call.model for call in calls]) {
    let model_calls = [call for call in calls if call.model == model]
    var sessions: List[UsageSessionCost] = []
    for session in unique_sorted([call.session for call in model_calls]) {
      let session_calls = [call for call in model_calls if call.session == session]
      var place: Str? = null
      for call in session_calls { if place == null { place = call.workspace } }
      sessions = sessions + [UsageSessionCost(session: session, workspace: place, totals: usage_totals_of(session_calls))]
    }
    models = models + [UsageModelCost(model: model, totals: usage_totals_of(model_calls), sessions: sessions)]
  }
  let report = UsageReport(harness: "pi", since: request.since, until: request.end, models: models,
                           duplicates_skipped: duplicates, unknown_timestamp_calls: unknown_timestamps,
                           missing_usage_calls: missing_usage)
  if request.as_json {
    io.write_stdout(json.encode(report, pretty: true)? + "\n")?
  } else {
    io.write_stdout(rendered_usage(report, "model requests skipped by request id", "pi assistant messages")?)?
  }
  Ok(names.len())
}

proc codex_transcripts(request: Request, since_ns: Int) -> Result[List[Str], Error] {
  let configured = env.get("CODEX_HOME") ?? ""
  let base = if configured == "" { fp"{request.home}/.codex" } else { Path(configured) }
  let sessions = fp"{base}/sessions"
  let archived = fp"{base}/archived_sessions"
  if !(sessions.is_dir() ?? false) and !(archived.is_dir() ?? false) {
    return Err(transcript.SessionError.Failed(f"no session store at {sessions.display()}"))
  }
  var names: List[Str] = []
  for root in [sessions, archived] {
    if !(root.is_dir() ?? false) { continue }
    let found = match root.glob("**/rollout-*.jsonl") {
      Ok(entries) => entries
      Err(failure) => { return Err(transcript.SessionError.Failed(f"cannot resolve session paths: {failure.message}")) }
    }
    for entry in found {
      match fs.stat(entry) {
        Ok(info) => if info.kind == "file" and info.mtime_ns >= since_ns { names = names + [entry.display()] }
        Err(_) => {}
      }
    }
  }
  Ok(names |> sort())
}

proc codex_report(request: Request) -> Result[Int, Error] {
  let since_ns = scan.instant_of(request.since, "--since")?
  let since = since_ns / 1000
  var until_value: Int? = null
  if let end = request.end { until_value = scan.instant_of(end, "--until")? / 1000 }
  let names = codex_transcripts(request, since_ns)?
  var calls: List[UsageCall] = []
  var seen: List[Str] = []
  var duplicates = 0
  var unknown_timestamps = 0
  var missing_usage = 0
  for name in names {
    let location = Path(name)
    let base_name = location.basename()
    var session = if base_name.ends_with(".jsonl") { base_name.byte_slice(0, base_name.byte_len() - 6) } else { base_name }
    var workspace: Str? = null
    var active_model = "unknown"
    let projected = run.text jaq -Rrc $CODEX_PROJECT -- $name
    var position = 0
    for line in projected.split("\n") {
      if line.trim() == "" { continue }
      let raw = json.decode(line)?
      let kind = view.text_member(raw, "kind") ?? ""
      if kind == "meta" {
        if let found = view.text_member(raw, "session") { if found != "" { session = found } }
        if let place = view.text_member(raw, "workspace") { workspace = place }
        continue
      }
      if kind == "turn" {
        if let found = view.text_member(raw, "model") { if found != "" { active_model = found } }
        continue
      }
      if kind != "count" { continue }
      position += 1
      let ordinal = view.integer(view.member(raw, "ordinal"))
      let key = if ordinal != null { f"{session}:{ordinal ?? 0}" } else { f"{session}:{position}" }
      var stamp: Int? = null
      if let text = view.text_member(raw, "at") {
        if text != "" { stamp = instant.parse_timestamp(text)? }
      }
      if stamp == null {
        unknown_timestamps += 1
        continue
      }
      let at = stamp ?? 0
      if at < since { continue }
      if let limit = until_value { if at >= limit { continue } }
      if key in seen { duplicates += 1; continue }
      seen = seen + [key]
      if !view.is_true(view.member(raw, "has_usage")) { missing_usage += 1 }
      calls = calls + [UsageCall(request: key, session: session, workspace: workspace, model: active_model,
                                 input_tokens: view.integer(view.member(raw, "input")),
                                 output_tokens: view.integer(view.member(raw, "output")),
                                 reasoning_tokens: view.integer(view.member(raw, "reasoning")),
                                 cache_read_tokens: view.integer(view.member(raw, "cache_read")),
                                 cache_write_tokens: view.integer(view.member(raw, "cache_write")))]
    }
  }
  var models: List[UsageModelCost] = []
  for model in unique_sorted([call.model for call in calls]) {
    let model_calls = [call for call in calls if call.model == model]
    var sessions: List[UsageSessionCost] = []
    for session in unique_sorted([call.session for call in model_calls]) {
      let session_calls = [call for call in model_calls if call.session == session]
      var place: Str? = null
      for call in session_calls { if place == null { place = call.workspace } }
      sessions = sessions + [UsageSessionCost(session: session, workspace: place, totals: usage_totals_of(session_calls))]
    }
    models = models + [UsageModelCost(model: model, totals: usage_totals_of(model_calls), sessions: sessions)]
  }
  let report = UsageReport(harness: "codex", since: request.since, until: request.end, models: models,
                           duplicates_skipped: duplicates, unknown_timestamp_calls: unknown_timestamps,
                           missing_usage_calls: missing_usage)
  if request.as_json {
    io.write_stdout(json.encode(report, pretty: true)? + "\n")?
  } else {
    io.write_stdout(rendered_usage(report, "token_count events", "codex token_count events")?)?
  }
  Ok(names.len())
}

## Print the report and return the number of transcripts or sessions read.
export proc report(request: Request) -> Result[Int, Error] {
  if request.harness == transcript.Xfx { return xfx_report(request) }
  if request.harness == transcript.Pi { return pi_report(request) }
  if request.harness == transcript.Codex { return codex_report(request) }
  let window = scan.Request(harness: transcript.Claude, home: request.home, since: request.since, end: request.end,
                            literals: ["\"usage\""], filter: CALL)
  let names = scan.transcripts(window)?
  var calls = ""
  for name in names { calls += scan.rows(window, name)? }
  let scratch = fs.tempdir()?
  let gathered = fp"{scratch.host_path()?}/calls.jsonl"
  gathered.write(calls)
  let summary = run.text jaq -cs $REPORT -- $gathered
  if request.as_json { io.write_stdout(summary)? } else { io.write_stdout(rendered(json.decode(summary)?.require(Report)?)?)? }
  Ok(names.len())
}
