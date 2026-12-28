##! Summarize per-request usage, cache reuse and prefix telemetry from session.observe/v1 documents.

use tui

error TelemetryError = Invalid(message: Str)

const SCHEMA = "session.observe/v1"
const VERSION = 1
const REPORT_SCHEMA = "xfx.telemetry/v1"
const LINEAGE_SCHEMA = "xfx.telemetry/lineage/v1"
const PURPOSES = ["primary", "auxiliary", "compaction", "aborted", "interrupted"]
const STATUSES = ["completed", "aborted", "interrupted", "failed"]
const ELIGIBLE_PURPOSES = ["primary", "aborted", "interrupted"]
const USAGE = """usage: xfx-telemetry [--json] FILE
       xfx-telemetry [--json] --lineage FILE...
       xfx-telemetry --help

Summarize the per-request usage, cache reuse and prefix audit in one
session.observe/v1 document. FILE names the JSON document; - reads standard
input.

  --json      print the report as one JSON object
  --lineage   read FILE... as one resumed session lineage (schema xfx.telemetry/lineage/v1)
  -h, --help  print this help

Exit status: 0 success, 2 invalid input or usage."""

proc invalid(message: Str) -> Error { TelemetryError.Invalid(message) }

type Header = {schema: Str, version: Int}
type Workspace = {cwd: Str?, worktree: Str?}
type Lineage = {parent_id: Str?, relation: Str?, resumed_from: Str?}
type Producer = {harness: Str?, version: Str?}
type SessionIn = {id: Str, provenance: Str, workspace: Workspace?, lineage: Lineage?, producer: Producer?}
type Document = {schema: Str, version: Int, session: SessionIn, usage: List[Any], xd: List[Any]?}

type UsageRow = {
  request_id: Str?, timestamp: Any?,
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
  prefix_hash: Str?,
  status: Str,
  unknown: List[Str],
}

type RowReport = {
  request_id: Str?, timestamp: Any?,
  turn_id: Int?,
  model: Str?,
  model_observed: Str?,
  effort: Str?,
  effort_observed: Str?,
  purpose: Str,
  status: Str,
  cache_epoch: Str?,
  prefix_hash: Str?,
  input_tokens: Int?,
  prompt_tokens: Int?,
  output_tokens: Int?,
  reasoning_tokens: Int?,
  cache_read_tokens: Int?,
  cache_write_tokens: Int?,
  unknown: List[Str],
}

type PrefixTransition = {
  request_id: Str?,
  turn_id: Int?,
  purpose: Str,
  cache_epoch: Str?,
  prefix_hash: Str?,
  previous_prefix_hash: Str?,
  outcome: Str,
  miss_reason: Str?,
  proof: Str,
}

type PrefixMissCounts = {cold_start: Int, prefix_changed: Int, prefix_unknown: Int, resume_unlinked: Int}

type ResumeReport = {
  resumed_from: Str?,
  linked_session: Str?,
  linked: Bool,
  outcome: Str,
  miss_reason: Str?,
  prior_prefix_hash: Str?,
  first_prefix_hash: Str?,
}

type XdEffectCounts = {
  pending: Int,
  applied: Int,
  rejected: Int,
  not_applied: Int,
  doubt: Int,
  unknown: Int,
  resolved: Int,
  other: Int,
}

type XdRecoveryReport = {
  tasks: Int,
  restarts: Int,
  recovery_attempts: Int,
  effect_states: XdEffectCounts,
  unresolved_effects: Int,
}

type PrefixAudit = {
  basis: Str,
  eligible_purposes: List[Str],
  requests: Int,
  cold_requests: Int,
  reuse_requests: Int,
  boundary_requests: Int,
  unknown_requests: Int,
  unrecorded_epoch_requests: Int,
  miss_reasons: PrefixMissCounts,
  resume: ResumeReport,
  xd_recovery: XdRecoveryReport,
  transitions: List[PrefixTransition],
}

type XdEffectIn = {state: Str?}
type XdRecoveryIn = {attempts: Int?, restarts: Int?}
type XdTaskIn = {recovery: XdRecoveryIn?, effects: List[XdEffectIn]?}

type PriorSession = {id: Str, prefix_hash: Str?}

type LineageLink = {
  session_id: Str,
  resumed_from: Str?,
  prior_session_id: Str?,
  prior_prefix_hash: Str?,
  first_prefix_hash: Str?,
  outcome: Str,
  miss_reason: Str?,
}

type LineageChain = {sessions: List[Str]}
type LineageReport = {basis: Str, links: List[LineageLink], chains: List[LineageChain]}
type LineageFiling = {schema: Str, sessions: List[Report], prefix_lineage: LineageReport}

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
  prefix_audit: PrefixAudit,
}

type Options = {paths: List[Str], lineage: Bool, as_json: Bool, help: Bool}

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
  var paths: List[Str] = []
  var lineage = false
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
    if word == "--lineage" {
      lineage = true
      continue
    }
    if word.starts_with("-") and word != "-" {
      return Err(invalid(f"unrecognized option {word}\n{USAGE}"))
    }
    paths = paths + [word]
  }
  if help { return Ok(Options(paths: paths, lineage: lineage, as_json: as_json, help: true)) }
  if paths.is_empty() { return Err(invalid(f"missing FILE\n{USAGE}")) }
  if !lineage and paths.len() > 1 {
    return Err(invalid(f"expected one FILE, got {paths[1]}\n{USAGE}"))
  }
  var standard_inputs = 0
  for path in paths {
    if path == "-" { standard_inputs += 1 }
  }
  if standard_inputs > 1 { return Err(invalid(f"standard input may be read once\n{USAGE}")) }
  Ok(Options(paths: paths, lineage: lineage, as_json: as_json, help: false))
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

proc valid_prefix_hash(text: Str) -> Bool {
  regex.compile("^[0-9a-f]{64}$")?.matches(text)
}

proc validate_row(row: UsageRow, position: Int) -> Result[Unit, Error] {
  if !(row.purpose in PURPOSES) {
    return Err(invalid(f"usage row {position}: unsupported purpose {row.purpose}"))
  }
  if !(row.status in STATUSES) {
    return Err(invalid(f"usage row {position}: unsupported status {row.status}"))
  }
  if let hash = row.prefix_hash {
    if !valid_prefix_hash(hash) {
      return Err(invalid(f"usage row {position}: prefix_hash is not 64 lowercase hex digits"))
    }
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
            prefix_hash: row.prefix_hash, input_tokens: row.input_tokens, prompt_tokens: row.prompt_tokens, output_tokens: row.output_tokens,
            reasoning_tokens: row.reasoning_tokens, cache_read_tokens: row.cache_read_tokens, cache_write_tokens: row.cache_write_tokens,
            unknown: row.unknown, timestamp: row.timestamp)
}

proc build_report(raw: Any, prior: PriorSession?) -> Result[Report, Error] {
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
  let lineage = doc.session.lineage ?? Lineage(parent_id: null, relation: null, resumed_from: null)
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

  let resumed_from = lineage.resumed_from
  var first_prefix_hash: Str? = null
  var first_prefix_seen = false
  for row in kept {
    if first_prefix_seen { continue }
    if row.purpose in ELIGIBLE_PURPOSES {
      first_prefix_hash = row.prefix_hash
      first_prefix_seen = true
    }
  }
  var resume = ResumeReport(resumed_from: resumed_from, linked_session: null, linked: false, outcome: "not_resumed", miss_reason: null,
                            prior_prefix_hash: null, first_prefix_hash: first_prefix_hash)
  if let given = prior {
    resume = {...resume, linked_session: given.id, linked: true, prior_prefix_hash: given.prefix_hash}
    if let prior_hash = given.prefix_hash {
      if let first_hash = first_prefix_hash {
        if prior_hash == first_hash {
          resume = {...resume, outcome: "prefix_unchanged", miss_reason: null}
        } else {
          resume = {...resume, outcome: "prefix_changed", miss_reason: "prefix_changed"}
        }
      } else {
        resume = {...resume, outcome: "prefix_unknown", miss_reason: "prefix_unknown"}
      }
    } else {
      resume = {...resume, outcome: "prefix_unknown", miss_reason: "prefix_unknown"}
    }
  } else if resumed_from != null {
    resume = {...resume, outcome: "resume_unlinked", miss_reason: "resume_unlinked"}
  }

  var transitions: List[PrefixTransition] = []
  var cold_prefix = 0
  var reuse_prefix = 0
  var boundary_prefix = 0
  var unknown_prefix = 0
  var unrecorded_prefix_epochs = 0
  var cold_start_count = 0
  var prefix_changed_count = 0
  var prefix_unknown_count = 0
  var resume_unlinked_count = 0
  var previous_hash: Str? = null
  var first_transition = true
  for row in kept {
    if !(row.purpose in ELIGIBLE_PURPOSES) { continue }
    if row.cache_epoch == null { unrecorded_prefix_epochs += 1 }
    var outcome = "unknown"
    var reason: Str? = null
    var proof = "unknown"
    var prior_for_step: Str? = null
    if first_transition {
      first_transition = false
      if prior != null or resumed_from != null {
        if let given = prior {
          prior_for_step = given.prefix_hash
          if let prior_hash = given.prefix_hash {
            if let current = row.prefix_hash {
              if prior_hash == current {
                outcome = "reuse"
                proof = "proven_unchanged"
                reuse_prefix += 1
              } else {
                outcome = "miss"
                reason = "prefix_changed"
                proof = "prefix_changed"
                boundary_prefix += 1
                prefix_changed_count += 1
              }
            } else {
              reason = "prefix_unknown"
              proof = "unknown"
              prefix_unknown_count += 1
              unknown_prefix += 1
            }
          } else {
            reason = "prefix_unknown"
            proof = "unknown"
            prefix_unknown_count += 1
            unknown_prefix += 1
          }
        } else {
          reason = "resume_unlinked"
          proof = "unknown"
          resume_unlinked_count += 1
          unknown_prefix += 1
        }
      } else {
        outcome = "cold"
        reason = "cold_start"
        proof = if row.prefix_hash != null { "not_applicable" } else { "unknown" }
        cold_start_count += 1
        cold_prefix += 1
      }
    } else {
      prior_for_step = previous_hash
      if let previous = previous_hash {
        if let current = row.prefix_hash {
          if previous == current {
            outcome = "reuse"
            proof = "proven_unchanged"
            reuse_prefix += 1
          } else {
            outcome = "miss"
            reason = "prefix_changed"
            proof = "prefix_changed"
            boundary_prefix += 1
            prefix_changed_count += 1
          }
        } else {
          reason = "prefix_unknown"
          proof = "unknown"
          prefix_unknown_count += 1
          unknown_prefix += 1
        }
      } else {
        reason = "prefix_unknown"
        proof = "unknown"
        prefix_unknown_count += 1
        unknown_prefix += 1
      }
    }
    previous_hash = row.prefix_hash
    transitions = transitions + [PrefixTransition(request_id: row.request_id, turn_id: row.turn_id, purpose: row.purpose,
                                                   cache_epoch: row.cache_epoch, prefix_hash: row.prefix_hash,
                                                   previous_prefix_hash: prior_for_step, outcome: outcome, miss_reason: reason, proof: proof)]
  }

  var task_count = 0
  var restart_count = 0
  var attempt_count = 0
  var effect_pending = 0
  var effect_applied = 0
  var effect_rejected = 0
  var effect_not_applied = 0
  var effect_doubt = 0
  var effect_unknown = 0
  var effect_resolved = 0
  var effect_other = 0
  let xd_rows = doc.xd ?? []
  var xd_position = 0
  for element in xd_rows {
    xd_position += 1
    let task = match element.require(XdTaskIn) {
      Ok(found) => found
      Err(failure) => { return Err(invalid(f"xd row {xd_position} is not a valid v1 task record: {failure.message}")) }
    }
    task_count += 1
    if let recovery = task.recovery {
      if let count = recovery.attempts { attempt_count += count }
      if let count = recovery.restarts { restart_count += count }
    }
    if let effects = task.effects {
      for effect in effects {
        match effect.state ?? "" {
          "pending" => { effect_pending += 1 }
          "applied" => { effect_applied += 1 }
          "rejected" => { effect_rejected += 1 }
          "not_applied" => { effect_not_applied += 1 }
          "doubt" => { effect_doubt += 1 }
          "unknown" => { effect_unknown += 1 }
          "resolved" => { effect_resolved += 1 }
          else => { effect_other += 1 }
        }
      }
    }
  }
  let prefix_audit = PrefixAudit(
    basis: "consecutive eligible conversation requests: identical prefix_hash proves the reusable prefix unchanged; a changed prefix_hash is an epoch boundary (prefix_changed); a missing prefix_hash leaves prefix identity unknown",
    eligible_purposes: ELIGIBLE_PURPOSES,
    requests: transitions.len(),
    cold_requests: cold_prefix,
    reuse_requests: reuse_prefix,
    boundary_requests: boundary_prefix,
    unknown_requests: unknown_prefix,
    unrecorded_epoch_requests: unrecorded_prefix_epochs,
    miss_reasons: PrefixMissCounts(cold_start: cold_start_count, prefix_changed: prefix_changed_count,
                                   prefix_unknown: prefix_unknown_count, resume_unlinked: resume_unlinked_count),
    resume: resume,
    xd_recovery: XdRecoveryReport(tasks: task_count, restarts: restart_count, recovery_attempts: attempt_count,
                                  effect_states: XdEffectCounts(pending: effect_pending, applied: effect_applied, rejected: effect_rejected,
                                                                not_applied: effect_not_applied, doubt: effect_doubt, unknown: effect_unknown,
                                                                resolved: effect_resolved, other: effect_other),
                                  unresolved_effects: effect_doubt + effect_unknown),
    transitions: transitions,
  )

  let cwd: Str? = if let workspace = doc.session.workspace { workspace.cwd } else { null }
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
            cache_reuse: cache_reuse, eligible_prefix_reuse: eligible_prefix_reuse, prefix_audit: prefix_audit))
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
  let audit = report.prefix_audit
  let misses = audit.miss_reasons
  lines = lines + [f"prefix audit reuse={audit.reuse_requests} cold={audit.cold_requests} boundary={audit.boundary_requests} unknown={audit.unknown_requests} miss_reasons cold_start={misses.cold_start} prefix_changed={misses.prefix_changed} prefix_unknown={misses.prefix_unknown} resume_unlinked={misses.resume_unlinked}"]
  let resume = audit.resume
  if resume.resumed_from == null {
    lines = lines + ["prefix resume not resumed"]
  } else if resume.linked {
    let miss = if let reason = resume.miss_reason { f", miss reason {reason}" } else { "" }
    lines = lines + [f"prefix resume from {resume.resumed_from} linked {opt_text(resume.linked_session)}: {resume.outcome}{miss}"]
  } else {
    lines = lines + [f"prefix resume from {resume.resumed_from} unlinked (miss reason {opt_text(resume.miss_reason)})"]
  }
  let xd = audit.xd_recovery
  let effects = xd.effect_states
  lines = lines + [f"xd recovery tasks={xd.tasks} restarts={xd.restarts} attempts={xd.recovery_attempts} unresolved={xd.unresolved_effects} effects pending={effects.pending} applied={effects.applied} rejected={effects.rejected} not_applied={effects.not_applied} doubt={effects.doubt} unknown={effects.unknown} resolved={effects.resolved} other={effects.other}"]
  Ok(lines.join(separator: "\n"))
}

proc first_prefix_hash_of(report: Report) -> Str? {
  let transitions = report.prefix_audit.transitions
  if transitions.is_empty() { null } else { transitions[0].prefix_hash }
}

proc last_prefix_hash_of(report: Report) -> Str? {
  let transitions = report.prefix_audit.transitions
  if transitions.is_empty() { null } else { transitions[transitions.len() - 1].prefix_hash }
}

proc lineage_root(id: Str, predecessors: Map[Str], limit: Int) -> Str {
  var current = id
  for _ in range(0, limit) {
    match predecessors.get(current) {
      Ok(parent) => { current = parent }
      Err(_) => { return current }
    }
  }
  current
}

proc build_lineage(raws: List[Any]) -> Result[LineageFiling, Error] {
  var raw_by_id: Map[Any] = {}
  var initial: List[Report] = []
  for raw in raws {
    let report = build_report(raw, null)?
    if report.session.id in raw_by_id { return Err(invalid(f"duplicate session id {report.session.id} across lineage documents")) }
    raw_by_id[report.session.id] = raw
    initial = initial + [report]
  }
  var predecessors: Map[Str] = {}
  var successors: Map[List[Str]] = {}
  var roots: List[Str] = []
  for report in initial {
    let id = report.session.id
    var linked = false
    if let parent = report.session.resumed_from {
      if parent in raw_by_id {
        predecessors[id] = parent
        let existing = successors.get(parent) ?? []
        successors[parent] = existing + [id]
        linked = true
      }
    }
    if !linked { roots = roots + [id] }
  }
  var order: List[Str] = []
  var visited: Map[Bool] = {}
  var queue: List[Str] = roots
  while !queue.is_empty() {
    let current = queue[0]
    queue = queue[1..]
    if current in visited { continue }
    visited[current] = true
    order = order + [current]
    match successors.get(current) {
      Ok(children) => { queue = queue + children }
      Err(_) => {}
    }
  }
  if order.len() != initial.len() { return Err(invalid("lineage documents form a resumed_from cycle")) }
  var final_reports: List[Report] = []
  var final_by_id: Map[Report] = {}
  for id in order {
    var prior: PriorSession? = null
    match predecessors.get(id) {
      Ok(parent) => {
        match final_by_id.get(parent) {
          Ok(parent_report) => { prior = PriorSession(id: parent, prefix_hash: last_prefix_hash_of(parent_report)) }
          Err(_) => {}
        }
      }
      Err(_) => {}
    }
    let raw = raw_by_id.get(id) ?? null
    let report = build_report(raw, prior)?
    final_reports = final_reports + [report]
    final_by_id[id] = report
  }
  var links: List[LineageLink] = []
  for report in final_reports {
    if report.session.resumed_from == null { continue }
    let resume = report.prefix_audit.resume
    links = links + [LineageLink(session_id: report.session.id, resumed_from: resume.resumed_from,
                                 prior_session_id: resume.linked_session, prior_prefix_hash: resume.prior_prefix_hash,
                                 first_prefix_hash: first_prefix_hash_of(report), outcome: resume.outcome, miss_reason: resume.miss_reason)]
  }
  var chain_sessions: Map[List[Str]] = {}
  var chain_order: List[Str] = []
  for id in order {
    let root = lineage_root(id, predecessors, order.len())
    if !(root in chain_sessions) { chain_order = chain_order + [root] }
    let existing = chain_sessions.get(root) ?? []
    chain_sessions[root] = existing + [id]
  }
  var chains: List[LineageChain] = []
  for root in chain_order {
    chains = chains + [LineageChain(sessions: chain_sessions.get(root) ?? [])]
  }
  let lineage_report = LineageReport(
    basis: "sessions ordered by session.lineage.resumed_from; the last eligible prefix_hash of the prior session is compared with the first eligible prefix_hash of each resumed session",
    links: links,
    chains: chains,
  )
  Ok(LineageFiling(schema: LINEAGE_SCHEMA, sessions: final_reports, prefix_lineage: lineage_report))
}

proc render_lineage(filing: LineageFiling) -> Result[Str, Error] {
  var lines: List[Str] = []
  for report in filing.sessions {
    lines = lines + [render_text(report)?, ""]
  }
  let lineage = filing.prefix_lineage
  lines = lines + [f"prefix lineage sessions={filing.sessions.len()} links={lineage.links.len()}"]
  for link in lineage.links {
    let miss = if let reason = link.miss_reason { reason } else { "none" }
    lines = lines + [f"prefix link session={link.session_id} from={opt_text(link.resumed_from)} prior={opt_text(link.prior_session_id)} outcome={link.outcome} miss_reason={miss} prior_prefix_hash={opt_text(link.prior_prefix_hash)} first_prefix_hash={opt_text(link.first_prefix_hash)}"]
  }
  for chain in lineage.chains {
    lines = lines + ["prefix chain " + chain.sessions.join(separator: " -> ")]
  }
  Ok(lines.join(separator: "\n"))
}

proc run_command(words: List[Str]) -> Result[Int, Error] {
  let options = parse_options(words)?
  if options.help {
    io.write_stdout(USAGE + "\n")?
    return Ok(0)
  }
  var raws: List[Any] = []
  for path in options.paths {
    let text = read_input(path)?
    let raw = match json.decode(text) {
      Ok(value) => value
      Err(failure) => { return Err(invalid("invalid JSON: " + failure.message)) }
    }
    raws = raws + [raw]
  }
  if options.lineage {
    let filing = build_lineage(raws)?
    if options.as_json {
      io.write_stdout(json.encode(filing)? + "\n")?
    } else {
      io.write_stdout(render_lineage(filing)? + "\n")?
    }
    return Ok(0)
  }
  let report = build_report(raws[0], null)?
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
