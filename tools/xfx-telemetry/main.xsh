##! Summarize per-request usage and cache telemetry from one session.observe/v1 document.

use tui

error TelemetryError = Invalid(message: Str)

const SCHEMA = "session.observe/v1"
const VERSION = 1
const REPORT_SCHEMA = "xfx.telemetry/v1"
const PURPOSES = ["primary", "auxiliary", "compaction", "aborted", "interrupted"]
const STATUSES = ["completed", "aborted", "interrupted", "failed"]
const ELIGIBLE_PURPOSES = ["primary", "aborted", "interrupted"]
const USAGE = """usage: xfx-telemetry [--json] FILE
       xfx-telemetry --help

Summarize the per-request usage and cache telemetry in one session.observe/v1
document. FILE names the JSON document; - reads standard input.

  --json      print the report as one JSON object
  -h, --help  print this help

Exit status: 0 success, 2 invalid input or usage."""

proc invalid(message: Str) -> Error { TelemetryError.Invalid(message) }

type Header = {schema: Str, version: Int}
type Workspace = {cwd: Str?, worktree: Str?}
type Lineage = {parent_id: Str?, relation: Str?, resumed_from: Str?}
type Producer = {harness: Str?, version: Str?}
type SessionIn = {id: Str, provenance: Str, workspace: Workspace?, lineage: Lineage?, producer: Producer?}
type Document = {schema: Str, version: Int, session: SessionIn, usage: List[Any]}

type UsageRow = {
  request_id: Str?,
  model: Str?,
  model_observed: Str?,
  effort: Str?,
  effort_observed: Str?,
  purpose: Str,
  turn_id: Int?,
  input_tokens: Int?,
  prompt_tokens: Int?,
  output_tokens: Int?,
  reasoning_tokens: Int?,
  cache_read_tokens: Int?,
  cache_write_tokens: Int?,
  cache_epoch: Str?,
  status: Str,
  unknown: List[Str],
}

type RowReport = {
  request_id: Str?,
  turn_id: Int?,
  model: Str?,
  model_observed: Str?,
  effort: Str?,
  effort_observed: Str?,
  purpose: Str,
  status: Str,
  cache_epoch: Str?,
  input_tokens: Int?,
  prompt_tokens: Int?,
  output_tokens: Int?,
  reasoning_tokens: Int?,
  cache_read_tokens: Int?,
  cache_write_tokens: Int?,
  unknown: List[Str],
}

type Count = {known: Int, unknown: Int, total: Int}
type TokenTotal = {known_sum: Int?, unknown_rows: Int}
type Counts = {requests: Int, input_tokens: Count, output_tokens: Count, reasoning_tokens: Count, cache_read_tokens: Count, cache_write_tokens: Count}
type Bucket = {requests: Int, input_tokens: TokenTotal, output_tokens: TokenTotal, reasoning_tokens: TokenTotal, cache_read_tokens: TokenTotal, cache_write_tokens: TokenTotal}
type PurposeBuckets = {primary: Bucket, auxiliary: Bucket, compaction: Bucket, aborted: Bucket, interrupted: Bucket}
type StatusCounts = {completed: Int, aborted: Int, interrupted: Int, failed: Int}
type DuplicatesReport = {rows_collapsed: Int, request_ids: List[Str]}
type SessionReport = {id: Str, provenance: Str, cwd: Str?, parent_id: Str?, relation: Str?, resumed_from: Str?}
type RatioReport = {basis: Str, cache_read_tokens: Int?, input_tokens: Int?, ratio: Float?, requests: Int, excluded_unknown_requests: Int}
type EpochReport = {
  epoch: Str,
  eligible_requests: Int,
  cold_requests: Int,
  warm_requests: Int,
  warm_known_requests: Int,
  warm_unknown_requests: Int,
  cache_read_tokens: Int?,
  input_tokens: Int?,
  ratio: Float?,
}
type EligibleReport = {
  basis: Str,
  eligible_purposes: List[Str],
  cache_read_tokens: Int?,
  input_tokens: Int?,
  ratio: Float?,
  warm_requests: Int,
  warm_known_requests: Int,
  warm_unknown_requests: Int,
  cold_requests: Int,
  epochs: List[EpochReport],
  epoch_boundaries: Int,
  unrecorded_epoch_requests: Int,
}
type Report = {
  schema: Str,
  session: SessionReport,
  requests: List[RowReport],
  duplicates: DuplicatesReport,
  statuses: StatusCounts,
  without_request_id: Int,
  totals: Bucket,
  by_purpose: PurposeBuckets,
  cache_reuse: RatioReport,
  eligible_prefix_reuse: EligibleReport,
}

type Options = {path: Str?, as_json: Bool, help: Bool}

type EpochAcc = {
  epoch: Str,
  eligible_requests: Int,
  cold_requests: Int,
  warm_requests: Int,
  warm_known_requests: Int,
  warm_unknown_requests: Int,
  cache_read_tokens: Int,
  input_tokens: Int,
}

proc parse_options(words: List[Str]) -> Result[Options, Error] {
  var path: Str? = null
  var as_json = false
  var help = false
  for word in words {
    if word == "-h" or word == "--help" {
      help = true
      continue
    }
    if word == "--json" {
      as_json = true
      continue
    }
    if word.starts_with("-") and word != "-" {
      return Err(invalid(f"unrecognized option {word}\n{USAGE}"))
    }
    if path != null {
      return Err(invalid(f"expected one FILE, got {word}\n{USAGE}"))
    }
    path = word
  }
  if help { return Ok(Options(path: path, as_json: as_json, help: true)) }
  if path == null { return Err(invalid(f"missing FILE\n{USAGE}")) }
  Ok(Options(path: path, as_json: as_json, help: false))
}

proc read_input(path: Str) -> Result[Str, Error] {
  if path == "-" {
    return match io.stdin_text() {
      Ok(text) => Ok(text)
      Err(failure) => Err(invalid("cannot read standard input: " + failure.message))
    }
  }
  return match Path(path).read_text() {
    Ok(text) => Ok(text)
    Err(failure) => Err(invalid(f"cannot read {path}: {failure.message}"))
  }
}

proc check_count(value: Int?, field: Str, position: Int) -> Result[Unit, Error] {
  guard let count = value else { return Ok(()) }
  if count < 0 { return Err(invalid(f"usage row {position}: {field} is negative")) }
  Ok(())
}

proc validate_row(row: UsageRow, position: Int) -> Result[Unit, Error] {
  if !(row.purpose in PURPOSES) {
    return Err(invalid(f"usage row {position}: unsupported purpose {row.purpose}"))
  }
  if !(row.status in STATUSES) {
    return Err(invalid(f"usage row {position}: unsupported status {row.status}"))
  }
  check_count(row.input_tokens, "input_tokens", position)?
  check_count(row.prompt_tokens, "prompt_tokens", position)?
  if let prompt = row.prompt_tokens {
    if let input = row.input_tokens {
      if let read = row.cache_read_tokens {
        if input + read != prompt {
          return Err(invalid(f"usage row {position}: prompt_tokens {prompt} != input_tokens {input} + cache_read_tokens {read}"))
        }
      }
    }
  }
  check_count(row.output_tokens, "output_tokens", position)?
  check_count(row.reasoning_tokens, "reasoning_tokens", position)?
  check_count(row.cache_read_tokens, "cache_read_tokens", position)?
  check_count(row.cache_write_tokens, "cache_write_tokens", position)?
  Ok(())
}

proc empty_count() -> Count { Count(known: 0, unknown: 0, total: 0) }

proc add_count(value: Int?, acc: Count) -> Count {
  if let number = value {
    return Count(known: acc.known + 1, unknown: acc.unknown, total: acc.total + number)
  }
  Count(known: acc.known, unknown: acc.unknown + 1, total: acc.total)
}

proc finish_count(acc: Count) -> TokenTotal {
  TokenTotal(known_sum: if acc.known == 0 { null } else { acc.total }, unknown_rows: acc.unknown)
}

proc empty_counts() -> Counts {
  Counts(requests: 0, input_tokens: empty_count(), output_tokens: empty_count(), reasoning_tokens: empty_count(),
         cache_read_tokens: empty_count(), cache_write_tokens: empty_count())
}

proc add_row(acc: Counts, row: UsageRow) -> Counts {
  Counts(requests: acc.requests + 1,
         input_tokens: add_count(row.input_tokens, acc.input_tokens),
         output_tokens: add_count(row.output_tokens, acc.output_tokens),
         reasoning_tokens: add_count(row.reasoning_tokens, acc.reasoning_tokens),
         cache_read_tokens: add_count(row.cache_read_tokens, acc.cache_read_tokens),
         cache_write_tokens: add_count(row.cache_write_tokens, acc.cache_write_tokens))
}

proc finish_counts(acc: Counts) -> Bucket {
  Bucket(requests: acc.requests, input_tokens: finish_count(acc.input_tokens), output_tokens: finish_count(acc.output_tokens),
         reasoning_tokens: finish_count(acc.reasoning_tokens), cache_read_tokens: finish_count(acc.cache_read_tokens),
         cache_write_tokens: finish_count(acc.cache_write_tokens))
}

proc ratio_of(cache_read: Int, input: Int, requests: Int) -> Float? {
  let denominator = cache_read + input
  if requests == 0 or denominator <= 0 { return null }
  cache_read.float() / denominator.float()
}

proc row_report(row: UsageRow) -> RowReport {
  RowReport(request_id: row.request_id, turn_id: row.turn_id, model: row.model, model_observed: row.model_observed, effort: row.effort,
            effort_observed: row.effort_observed, purpose: row.purpose, status: row.status, cache_epoch: row.cache_epoch,
            input_tokens: row.input_tokens, prompt_tokens: row.prompt_tokens, output_tokens: row.output_tokens,
            reasoning_tokens: row.reasoning_tokens, cache_read_tokens: row.cache_read_tokens, cache_write_tokens: row.cache_write_tokens,
            unknown: row.unknown)
}

proc build_report(raw: Any) -> Result[Report, Error] {
  let header = match raw.require(Header) {
    Ok(found) => found
    Err(failure) => { return Err(invalid("not a session.observe/v1 document: " + failure.message)) }
  }
  if header.schema != SCHEMA {
    return Err(invalid(f"unsupported schema {header.schema}: expected {SCHEMA}"))
  }
  if header.version != VERSION {
    return Err(invalid(f"unsupported session.observe major version {header.version}: expected {VERSION}"))
  }
  let doc = match raw.require(Document) {
    Ok(found) => found
    Err(failure) => { return Err(invalid("invalid session.observe/v1 document: " + failure.message)) }
  }
  var kept: List[UsageRow] = []
  var seen: Map[Str] = {}
  var duplicate_ids: List[Str] = []
  var duplicates_collapsed = 0
  var position = 0
  for element in doc.usage {
    position += 1
    let canonical = match json.encode(element) {
      Ok(text) => text
      Err(failure) => { return Err(invalid(f"usage row {position}: cannot encode: {failure.message}")) }
    }
    let row = match element.require(UsageRow) {
      Ok(found) => found
      Err(failure) => { return Err(invalid(f"usage row {position} is not a valid v1 usage record: {failure.message}")) }
    }
    validate_row(row, position)?
    guard let id = row.request_id else {
      kept = kept + [row]
      continue
    }
    if id.is_empty() { return Err(invalid(f"usage row {position}: request_id is empty")) }
    match seen.get(id) {
      Ok(previous) => {
        if previous != canonical { return Err(invalid(f"conflicting duplicate request_id {id} in usage rows")) }
        duplicates_collapsed += 1
        if !(id in duplicate_ids) { duplicate_ids = duplicate_ids + [id] }
      }
      Err(_) => {
        seen[id] = canonical
        kept = kept + [row]
      }
    }
  }

  var overall = empty_counts()
  var by_purpose: Map[Counts] = {}
  for purpose in PURPOSES { by_purpose[purpose] = empty_counts() }
  var completed = 0
  var aborted = 0
  var interrupted = 0
  var failed = 0
  var without_request_id = 0
  var reuse_read = 0
  var reuse_input = 0
  var reuse_requests = 0
  var reuse_excluded = 0
  for row in kept {
    overall = add_row(overall, row)
    let current = by_purpose.get(row.purpose) ?? empty_counts()
    by_purpose[row.purpose] = add_row(current, row)
    match row.status {
      "completed" => { completed += 1 }
      "aborted" => { aborted += 1 }
      "interrupted" => { interrupted += 1 }
      "failed" => { failed += 1 }
      else => {}
    }
    if row.request_id == null { without_request_id += 1 }
    if let read = row.cache_read_tokens {
      if let input = row.input_tokens {
        reuse_requests += 1
        reuse_read += read
        reuse_input += input
      } else { reuse_excluded += 1 }
    } else { reuse_excluded += 1 }
  }

  var epochs: Map[EpochAcc] = {}
  var epoch_order: List[Str] = []
  var epoch_boundaries = 0
  var last_epoch: Str? = null
  var unrecorded = 0
  var cold = 0
  var warm = 0
  var warm_known = 0
  var warm_unknown = 0
  var warm_read = 0
  var warm_input = 0
  for row in kept {
    if !(row.purpose in ELIGIBLE_PURPOSES) { continue }
    guard let epoch = row.cache_epoch else {
      unrecorded += 1
      continue
    }
    if let previous = last_epoch {
      if previous != epoch {
        epoch_boundaries += 1
        last_epoch = epoch
      }
    } else { last_epoch = epoch }
    if !(epoch in epoch_order) {
      epoch_order = epoch_order + [epoch]
      epochs[epoch] = EpochAcc(epoch: epoch, eligible_requests: 0, cold_requests: 0, warm_requests: 0, warm_known_requests: 0,
                               warm_unknown_requests: 0, cache_read_tokens: 0, input_tokens: 0)
    }
    let acc = epochs.get(epoch) ?? EpochAcc(epoch: epoch, eligible_requests: 0, cold_requests: 0, warm_requests: 0, warm_known_requests: 0,
                                            warm_unknown_requests: 0, cache_read_tokens: 0, input_tokens: 0)
    var next = {...acc, eligible_requests: acc.eligible_requests + 1}
    if acc.eligible_requests == 0 {
      cold += 1
      next = {...next, cold_requests: next.cold_requests + 1}
    } else {
      warm += 1
      next = {...next, warm_requests: next.warm_requests + 1}
      if let read = row.cache_read_tokens {
        if let input = row.input_tokens {
          warm_known += 1
          warm_read += read
          warm_input += input
          next = {...next, warm_known_requests: next.warm_known_requests + 1, cache_read_tokens: next.cache_read_tokens + read,
                  input_tokens: next.input_tokens + input}
        } else {
          warm_unknown += 1
          next = {...next, warm_unknown_requests: next.warm_unknown_requests + 1}
        }
      } else {
        warm_unknown += 1
        next = {...next, warm_unknown_requests: next.warm_unknown_requests + 1}
      }
    }
    epochs[epoch] = next
  }

  var epoch_reports: List[EpochReport] = []
  for epoch in epoch_order {
    let acc = epochs.get(epoch) ?? EpochAcc(epoch: epoch, eligible_requests: 0, cold_requests: 0, warm_requests: 0, warm_known_requests: 0,
                                            warm_unknown_requests: 0, cache_read_tokens: 0, input_tokens: 0)
    let known = acc.warm_known_requests > 0
    let read_total: Int? = if known { acc.cache_read_tokens } else { null }
    let input_total: Int? = if known { acc.input_tokens } else { null }
    let denominator = acc.cache_read_tokens + acc.input_tokens
    let ratio: Float? = if known and denominator > 0 { acc.cache_read_tokens.float() / denominator.float() } else { null }
    epoch_reports = epoch_reports + [EpochReport(epoch: epoch, eligible_requests: acc.eligible_requests, cold_requests: acc.cold_requests,
                                                 warm_requests: acc.warm_requests, warm_known_requests: acc.warm_known_requests,
                                                 warm_unknown_requests: acc.warm_unknown_requests, cache_read_tokens: read_total,
                                                 input_tokens: input_total, ratio: ratio)]
  }

  let reuse_known = reuse_requests > 0
  let reuse_read_total: Int? = if reuse_known { reuse_read } else { null }
  let reuse_input_total: Int? = if reuse_known { reuse_input } else { null }
  let cache_reuse = RatioReport(
    basis: "cache_read_tokens / (input_tokens + cache_read_tokens)",
    cache_read_tokens: reuse_read_total,
    input_tokens: reuse_input_total,
    ratio: ratio_of(reuse_read, reuse_input, reuse_requests),
    requests: reuse_requests,
    excluded_unknown_requests: reuse_excluded,
  )

  let eligible_known = warm_known > 0
  let eligible_read_total: Int? = if eligible_known { warm_read } else { null }
  let eligible_input_total: Int? = if eligible_known { warm_input } else { null }
  let eligible_prefix_reuse = EligibleReport(
    basis: "warm same-epoch conversation requests: cache_read_tokens / (input_tokens + cache_read_tokens)",
    eligible_purposes: ELIGIBLE_PURPOSES,
    cache_read_tokens: eligible_read_total,
    input_tokens: eligible_input_total,
    ratio: ratio_of(warm_read, warm_input, warm_known),
    warm_requests: warm,
    warm_known_requests: warm_known,
    warm_unknown_requests: warm_unknown,
    cold_requests: cold,
    epochs: epoch_reports,
    epoch_boundaries: epoch_boundaries,
    unrecorded_epoch_requests: unrecorded,
  )

  let cwd: Str? = if let workspace = doc.session.workspace { workspace.cwd } else { null }
  let lineage = doc.session.lineage ?? Lineage(parent_id: null, relation: null, resumed_from: null)
  let session = SessionReport(id: doc.session.id, provenance: doc.session.provenance, cwd: cwd,
                              parent_id: lineage.parent_id, relation: lineage.relation, resumed_from: lineage.resumed_from)
  let duplicates = DuplicatesReport(rows_collapsed: duplicates_collapsed, request_ids: duplicate_ids |> sort())
  let statuses = StatusCounts(completed: completed, aborted: aborted, interrupted: interrupted, failed: failed)
  let purposes = PurposeBuckets(
    primary: finish_counts(by_purpose.get("primary") ?? empty_counts()),
    auxiliary: finish_counts(by_purpose.get("auxiliary") ?? empty_counts()),
    compaction: finish_counts(by_purpose.get("compaction") ?? empty_counts()),
    aborted: finish_counts(by_purpose.get("aborted") ?? empty_counts()),
    interrupted: finish_counts(by_purpose.get("interrupted") ?? empty_counts()),
  )
  Ok(Report(schema: REPORT_SCHEMA, session: session, requests: [row_report(row) for row in kept], duplicates: duplicates,
            statuses: statuses, without_request_id: without_request_id, totals: finish_counts(overall), by_purpose: purposes,
            cache_reuse: cache_reuse, eligible_prefix_reuse: eligible_prefix_reuse))
}

proc opt_text(value: Str?) -> Str {
  if let text = value { text } else { "?" }
}

proc opt_int(value: Int?) -> Str {
  if let number = value { f"{number}" } else { "?" }
}

proc percent(ratio: Float?) -> Result[Str, Error] {
  guard let value = ratio else { return Ok("unknown") }
  Ok((value * 100.0).format_number("f", 1)? + "%")
}

proc token_cell(total: TokenTotal) -> Str {
  if let sum = total.known_sum {
    if total.unknown_rows == 0 { return f"{sum}" }
    return f"{sum} ({total.unknown_rows} unknown)"
  }
  if total.unknown_rows == 0 { return "-" }
  f"unknown ({total.unknown_rows})"
}

proc count_text(count: Int, singular: Str, plural: Str) -> Str {
  if count == 1 { f"{count} {singular}" } else { f"{count} {plural}" }
}

proc render_cells(cells: List[Str], widths: List[Int]) -> Str {
  [tui.cell_left_pad(cells[index], widths[index]) for index in range(0, cells.len())].join(separator: " ").trim_end()
}

proc table(headers: List[Str], rows: List[List[Str]]) -> Str {
  var widths: List[Int] = []
  for index in range(0, headers.len()) {
    var width = tui.cell_width(headers[index])
    for cells in rows {
      let measured = tui.cell_width(cells[index])
      if measured > width { width = measured }
    }
    widths = widths + [width]
  }
  var lines: List[Str] = [render_cells(headers, widths)]
  for cells in rows { lines = lines + [render_cells(cells, widths)] }
  lines.join(separator: "\n")
}

proc bucket_for(report: Report, purpose: Str) -> Bucket {
  match purpose {
    "primary" => report.by_purpose.primary
    "auxiliary" => report.by_purpose.auxiliary
    "compaction" => report.by_purpose.compaction
    "aborted" => report.by_purpose.aborted
    else => report.by_purpose.interrupted
  }
}

proc render_text(report: Report) -> Result[Str, Error] {
  var lines: List[Str] = []
  let cwd = if let directory = report.session.cwd { f" cwd {directory}" } else { "" }
  lines = lines + [f"session {report.session.id} ({report.session.provenance}){cwd}"]
  if report.session.parent_id != null or report.session.relation != null or report.session.resumed_from != null {
    lines = lines + [f"lineage parent={opt_text(report.session.parent_id)} relation={opt_text(report.session.relation)} resumed_from={opt_text(report.session.resumed_from)}"]
  }
  let request_headers = ["request", "turn", "purpose", "status", "epoch", "model/effort", "observed", "input", "cache_read", "cache_write", "prompt", "output", "reasoning"]
  let request_rows = [[opt_text(row.request_id), opt_int(row.turn_id), row.purpose, row.status, opt_text(row.cache_epoch),
                       f"{opt_text(row.model)}/{opt_text(row.effort)}", f"{opt_text(row.model_observed)}/{opt_text(row.effort_observed)}",
                       opt_int(row.input_tokens), opt_int(row.cache_read_tokens), opt_int(row.cache_write_tokens), opt_int(row.prompt_tokens),
                       opt_int(row.output_tokens), opt_int(row.reasoning_tokens)] for row in report.requests]
  lines = lines + ["", table(request_headers, request_rows), "? means unknown (null); it is never zero", ""]
  let purpose_headers = ["purpose", "requests", "input_tokens", "cache_read_tokens", "cache_write_tokens", "output_tokens", "reasoning_tokens"]
  var purpose_rows: List[List[Str]] = []
  for name in PURPOSES {
    let bucket = bucket_for(report, name)
    purpose_rows = purpose_rows + [[name, f"{bucket.requests}", token_cell(bucket.input_tokens), token_cell(bucket.cache_read_tokens),
                                    token_cell(bucket.cache_write_tokens), token_cell(bucket.output_tokens), token_cell(bucket.reasoning_tokens)]]
  }
  purpose_rows = purpose_rows + [["total", f"{report.totals.requests}", token_cell(report.totals.input_tokens), token_cell(report.totals.cache_read_tokens),
                                   token_cell(report.totals.cache_write_tokens), token_cell(report.totals.output_tokens), token_cell(report.totals.reasoning_tokens)]]
  lines = lines + [table(purpose_headers, purpose_rows), ""]
  lines = lines + [f"statuses completed={report.statuses.completed} aborted={report.statuses.aborted} interrupted={report.statuses.interrupted} failed={report.statuses.failed}"]
  let duplicates = if report.duplicates.rows_collapsed == 0 { "no duplicate rows" } else if report.duplicates.request_ids.is_empty() {
    f"{report.duplicates.rows_collapsed} identical row(s) collapsed"
  } else {
    f"{report.duplicates.rows_collapsed} identical row(s) collapsed (request_id {report.duplicates.request_ids.join(separator: ", ")})"
  }
  lines = lines + [f"duplicates {duplicates}; {report.without_request_id} without request_id"]
  let reuse = report.cache_reuse
  if let read = reuse.cache_read_tokens {
    if let input = reuse.input_tokens {
      lines = lines + [f"cache reuse {read} / {input + read} = {percent(reuse.ratio)?} over {count_text(reuse.requests, "request", "requests")} ({reuse.excluded_unknown_requests} excluded: unknown tokens)"]
    }
  } else {
    lines = lines + [f"cache reuse unknown ({reuse.excluded_unknown_requests} excluded: unknown tokens)"]
  }
  let eligible = report.eligible_prefix_reuse
  if let read = eligible.cache_read_tokens {
    if let input = eligible.input_tokens {
      lines = lines + [f"eligible prefix reuse {read} / {input + read} = {percent(eligible.ratio)?} over {eligible.warm_known_requests} of {count_text(eligible.warm_requests, "warm request", "warm requests")} ({eligible.warm_unknown_requests} unknown; {eligible.cold_requests} cold; {count_text(eligible.epochs.len(), "epoch", "epochs")}, {count_text(eligible.epoch_boundaries, "boundary", "boundaries")}; {eligible.unrecorded_epoch_requests} without cache_epoch)"]
    }
  } else {
    lines = lines + [f"eligible prefix reuse unknown ({eligible.warm_requests} warm, {eligible.warm_unknown_requests} unknown; {eligible.cold_requests} cold; {count_text(eligible.epochs.len(), "epoch", "epochs")}, {count_text(eligible.epoch_boundaries, "boundary", "boundaries")}; {eligible.unrecorded_epoch_requests} without cache_epoch)"]
  }
  var epoch_parts: List[Str] = []
  for epoch in eligible.epochs {
    let unknown = if epoch.warm_unknown_requests > 0 { f", {epoch.warm_unknown_requests} unknown" } else { "" }
    if let read = epoch.cache_read_tokens {
      if let input = epoch.input_tokens {
        epoch_parts = epoch_parts + [f"{epoch.epoch} {read} / {input + read} = {percent(epoch.ratio)?} ({epoch.cold_requests} cold, {epoch.warm_requests} warm{unknown})"]
      }
    } else {
      epoch_parts = epoch_parts + [f"{epoch.epoch} unknown ({epoch.cold_requests} cold, {epoch.warm_requests} warm{unknown})"]
    }
  }
  lines = lines + ["epochs " + (if epoch_parts.is_empty() { "none recorded" } else { epoch_parts.join(separator: "; ") })]
  Ok(lines.join(separator: "\n"))
}

proc run_command(words: List[Str]) -> Result[Int, Error] {
  let options = parse_options(words)?
  if options.help {
    io.write_stdout(USAGE + "\n")?
    return Ok(0)
  }
  let text = read_input(options.path ?? "-")?
  let raw = match json.decode(text) {
    Ok(value) => value
    Err(failure) => { return Err(invalid("invalid JSON: " + failure.message)) }
  }
  let report = build_report(raw)?
  if options.as_json {
    io.write_stdout(json.encode(report)? + "\n")?
  } else {
    io.write_stdout(render_text(report)? + "\n")?
  }
  Ok(0)
}

match run_command(args) {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"xfx-telemetry: {failure.message}"
    exit 2
  }
}
