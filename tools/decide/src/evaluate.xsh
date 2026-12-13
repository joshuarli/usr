##! Offline and budgeted live evaluation of routing predictions against labeled cases.

use provider
use request
use sync_json_text
use wire

## Every tier a labeled case may name, lowest first.
export const EVAL_TIERS = ["scout", "mechanic", "worker", "expert", "god"]

## The tiers a live evaluation may ask the model to choose among.
export const LIVE_EVAL_TIERS = ["mechanic", "worker", "expert"]

const SPLITS = ["development", "held-out"]
const COLUMNS = ["scout", "mechanic", "worker", "expert", "god", "abstain", "unavailable"]

## One prediction. confidence, input_tokens and elapsed_ms are unknown when absent.
export type Prediction = {status: Str, tier: Str, confidence: Float?, input_tokens: Int?, elapsed_ms: Float?, model: Str?}

## One validated case, its request and its labels.
export type Case = {case_id: Str, source_group: Str, split: Str, request: request.Request, expected_tier: Str?, acceptable: List[Str], existing_choice: Str?, prediction: Prediction}

pure rank(tier: Str) -> Int {
  var found = 0
  for index in range(EVAL_TIERS.len()) {
    if EVAL_TIERS[index] == tier { found = index }
  }
  found
}

proc reject(reason: Str) -> Error {
  wire.rejected(reason)
}

proc eval_tier(value: Any, reason: Str) -> Result[Str, Error] {
  return Err(reject(reason)) when !wire.is_str(value) or !(wire.as_str(value) in EVAL_TIERS)
  Ok(wire.as_str(value))
}

proc none_prediction(status: Str) -> Prediction {
  Prediction(status: status, tier: "", confidence: null, input_tokens: null, elapsed_ms: null, model: null)
}

proc bad_prediction() -> Error {
  reject("invalid_evaluation_prediction")
}

proc recorded_prediction(value: Any, candidates: List[Str]) -> Result[Prediction, Error] {
  return Err(bad_prediction()) when !wire.is_map(value)
  let fields = wire.as_map(value)
  return Err(bad_prediction()) when !("status" in fields) or !wire.is_str(wire.get(fields, "status"))
  let status = wire.as_str(wire.get(fields, "status"))
  if status == "abstain" or status == "unavailable" {
    return Err(bad_prediction()) when !wire.has_keys(fields, ["status"])
    return Ok(none_prediction(status))
  }
  return Err(bad_prediction()) when status != "ok" or !wire.only_keys(fields, ["status", "tier", "confidence", "input_tokens", "elapsed_ms", "model"])
  let tier = eval_tier(wire.get(fields, "tier"), "invalid_evaluation_prediction")?
  return Err(bad_prediction()) when !(tier in candidates)
  let confidence = wire.get(fields, "confidence")
  return Err(bad_prediction()) when confidence != null and !request.probability(confidence)
  let tokens = wire.get(fields, "input_tokens")
  return Err(bad_prediction()) when tokens != null and (!wire.is_int(tokens) or (tokens.require(Int) ?? -1) < 0)
  let elapsed = wire.get(fields, "elapsed_ms")
  return Err(bad_prediction()) when elapsed != null and (!wire.is_number(elapsed) or wire.as_float(elapsed) < 0.0)
  let model = wire.get(fields, "model")
  return Err(bad_prediction()) when model != null and (!wire.is_str(model) or !(wire.as_str(model) in [request.MODEL, request.MODEL_ID]))
  Ok(Prediction(
    status: "ok",
    tier: tier,
    confidence: if confidence == null { null } else { wire.as_float(confidence) },
    input_tokens: if tokens == null { null } else { tokens.require(Int) ?? 0 },
    elapsed_ms: if elapsed == null { null } else { wire.as_float(elapsed) },
    model: if model == null { null } else { wire.as_str(model) },
  ))
}

proc member_wire(found: List[sync_json_text.Token], key: Str) -> Result[Str, Error] {
  match sync_json_text.lookup(found, 0, key) {
    null => Err(reject("invalid_evaluation_case"))
    else => {
      let at = sync_json_text.lookup(found, 0, key) ?? 0
      wire.compact_tokens(found[at..sync_json_text.value_end(found, at)])
    }
  }
}

pure labeled(value: Any) -> Bool {
  wire.is_str(value) and wire.as_str(value).trim() != "" and wire.as_str(value).trim() == wire.as_str(value)
}

proc acceptable_tiers(fields: Map[Any]) -> Result[List[Str], Error] {
  let bad = reject("invalid_evaluation_case")
  if "expected_tier" in fields {
    return Ok([eval_tier(wire.get(fields, "expected_tier"), "invalid_evaluation_case")?])
  }
  let listed = wire.get(fields, "acceptable_tiers")
  return Err(bad) when !wire.is_list(listed) or wire.as_list(listed).is_empty()
  var tiers: List[Str] = []
  for item in wire.as_list(listed) { tiers = tiers.push(eval_tier(item, "invalid_evaluation_case")?) }
  return Err(bad) when tiers.to_set().len() != tiers.len()
  Ok(tiers)
}

proc parse_case(line: Str, value: Any, live: Bool) -> Result[Case, Error] {
  let bad = reject("invalid_evaluation_case")
  return Err(bad) when !wire.is_map(value)
  let fields = wire.as_map(value)
  let required = ["case_id", "source_group", "state", "question"]
  let optional = ["split", "existing_choice", "expected_tier", "acceptable_tiers", "prediction"]
  return Err(bad) when ![name for name in required if !(name in fields)].is_empty()
  return Err(bad) when !wire.only_keys(fields, required + optional)
  return Err(bad) when !labeled(wire.get(fields, "case_id")) or !labeled(wire.get(fields, "source_group"))
  let split = if "split" in fields { wire.get(fields, "split") } else { "unassigned" }
  return Err(bad) when !wire.is_str(split) or !(wire.as_str(split) in SPLITS + ["unassigned"])
  let question = wire.get(fields, "question")
  return Err(bad) when !wire.is_map(question) or wire.get(wire.as_map(question), "type") != "choice"
  let criteria = wire.get(wire.as_map(question), "criteria")
  let candidates = if wire.is_map(criteria) { wire.as_map(criteria).keys() } else { [] }
  return Err(bad) when candidates.len() < 2 or ![tier for tier in candidates if !(tier in EVAL_TIERS)].is_empty()
  return Err(reject("invalid_live_evaluation_case")) when live and ![tier for tier in candidates if !(tier in LIVE_EVAL_TIERS)].is_empty()
  return Err(bad) when ("expected_tier" in fields) == ("acceptable_tiers" in fields)
  let acceptable = acceptable_tiers(fields)?
  return Err(bad) when ![tier for tier in acceptable if !(tier in candidates)].is_empty()
  let expected: Str? = if "expected_tier" in fields { acceptable[0] } else { null }
  let existing_value = wire.get(fields, "existing_choice")
  var existing: Str? = null
  if existing_value != null {
    let tier = eval_tier(existing_value, "invalid_evaluation_case")?
    return Err(bad) when !(tier in candidates)
    existing = tier
  }
  let found = sync_json_text.tokens(line)?
  let made = request.build_request(member_wire(found, "state")?, "{\"tier\":" + member_wire(found, "question")? + "}")?
  let _ = request.request_body(made, request.MODEL)?
  var prediction = none_prediction("pending")
  if live {
    return Err(bad_prediction()) when "prediction" in fields
  } else {
    return Err(reject("recorded_prediction_required")) when !("prediction" in fields)
    prediction = recorded_prediction(wire.get(fields, "prediction"), candidates)?
  }
  Ok(Case(
    case_id: wire.as_str(wire.get(fields, "case_id")),
    source_group: wire.as_str(wire.get(fields, "source_group")),
    split: wire.as_str(split),
    request: made,
    expected_tier: expected,
    acceptable: acceptable,
    existing_choice: existing,
    prediction: prediction,
  ))
}

proc check_options(live: Bool, max_calls: Int?) -> Result[Unit, Error] {
  if live {
    let budget = max_calls ?? 0
    return Err(reject("invalid_eval_options")) when budget < 1 or budget > 50
  } else {
    return Err(reject("invalid_eval_options")) when max_calls != null
  }
  Ok()
}

proc dataset_lines(data: Bytes) -> List[Bytes] {
  var found: List[Bytes] = []
  for raw in data.lines() {
    match raw.utf8() {
      Err(_) => { found = found.push(raw) }
      Ok(text) => {
        for part in text.split("\r") { found = found.push(bytes.from_text(part)) }
      }
    }
  }
  found
}

## Validate a JSONL dataset of labeled cases: live ones carry no prediction and fit the call budget; offline ones carry a recorded prediction.
export proc load_eval_cases(data: Bytes, live: Bool, max_calls: Int?) -> Result[List[Case], Error] {
  check_options(live, max_calls)?
  var cases: List[Case] = []
  var ids: List[Str] = []
  var splits: Map[Str] = {}
  for raw in dataset_lines(data) {
    let line = raw.utf8() ?? ""
    if raw.utf8() is Ok(_) and line.trim() == "" { continue }
    return Err(reject("evaluation_case_too_large")) when raw.len() > request.MAX_REQUEST_BYTES
    let value = wire.parse_json_bytes(raw)?
    let made = parse_case(line, value, live)?
    return Err(reject("duplicate_case_id")) when made.case_id in ids
    if made.source_group in splits and (splits.get(made.source_group) ?? "") != made.split { return Err(reject("source_group_split_leakage")) }
    ids = ids.push(made.case_id)
    splits = splits.set(made.source_group, made.split)
    cases = cases.push(made)
    if live and cases.len() > (max_calls ?? 0) { return Err(reject("live_case_limit_exceeded")) }
  }
  return Err(reject("empty_evaluation_dataset")) when cases.is_empty()
  Ok(cases)
}

proc agreement(correct: Int, total: Int) -> Result[Map[Any], Error] {
  let found: Map[Any] = {}
  let rate: Any = if total == 0 { "unknown" } else { provider.round_to(correct.float() / total.float(), 3)? }
  Ok(found.set("correct", correct).set("cases", total).set("rate", rate))
}

pure acceptable(item: Case, tier: Str) -> Bool {
  tier in item.acceptable
}

pure lowest(item: Case) -> Int {
  var best = 99
  for tier in item.acceptable {
    if rank(tier) < best { best = rank(tier) }
  }
  best
}

pure highest(item: Case) -> Int {
  var best = 0
  for tier in item.acceptable {
    if rank(tier) > best { best = rank(tier) }
  }
  best
}

pure has_choice(item: Case) -> Bool {
  item.existing_choice != null
}

pure choice_of(item: Case) -> Str {
  item.existing_choice ?? ""
}

proc compare_routing(cases: List[Case]) -> Result[Map[Any], Error] {
  let with_choice = [item for item in cases if has_choice(item)]
  let available = [item for item in with_choice if item.prediction.status == "ok"]
  let existing_all = [item for item in with_choice if acceptable(item, choice_of(item))].len()
  let hypothetical = [item for item in with_choice if acceptable(item, if item.prediction.status == "ok" { item.prediction.tier } else { choice_of(item) })].len()
  let existing_matched = [item for item in available if acceptable(item, choice_of(item))].len()
  let clef_matched = [item for item in available if acceptable(item, item.prediction.tier)].len()
  let down = [item for item in available if rank(item.prediction.tier) < lowest(item)].len()
  let improves = [item for item in available if acceptable(item, item.prediction.tier) and !acceptable(item, choice_of(item))].len()
  let worse = [item for item in available if !acceptable(item, item.prediction.tier) and acceptable(item, choice_of(item))].len()
  let both_wrong = [item for item in available if !acceptable(item, item.prediction.tier) and !acceptable(item, choice_of(item))].len()
  let unavailable_with = [item for item in with_choice if item.prediction.status == "unavailable"].len()
  let unavailable_without = [item for item in cases if !has_choice(item) and item.prediction.status == "unavailable"].len()
  let matched = available.len()
  let delta_rate: Any = if matched == 0 { "unknown" } else { provider.round_to((clef_matched - existing_matched).float() / matched.float(), 3)? }
  let empty: Map[Any] = {}
  let delta = empty.set("correct", clef_matched - existing_matched).set("cases", matched).set("rate", delta_rate)
  let standalone = empty.set("acceptable_tier_agreement", agreement(clef_matched, matched)?).set("successful_cases", matched).set("unavailable_cases", unavailable_with).set("wrong_down_tier_recommendations", down)
  let matched_report = empty.set("cases", matched).set("existing_policy_acceptable_agreement", agreement(existing_matched, matched)?).set("clef_acceptable_tier_agreement", agreement(clef_matched, matched)?).set("correctness_delta", delta).set("clef_improves_existing_policy", improves).set("clef_makes_correct_existing_policy_worse", worse).set("both_wrong", both_wrong).set("wrong_down_tier_recommendations", down)
  let hypothetical_report = empty.set("acceptable_tier_agreement", agreement(hypothetical, with_choice.len())?).set("cases", with_choice.len()).set("fallback_cases_to_existing_choice", with_choice.len() - matched)
  let unavailable = empty.set("with_existing_choice", unavailable_with).set("without_existing_choice", unavailable_without)
  Ok(empty.set("cases_with_existing_choice", with_choice.len()).set("cases_without_existing_choice", cases.len() - with_choice.len()).set("unavailable_clef_decisions", unavailable).set("existing_policy_acceptable_agreement", agreement(existing_all, with_choice.len())?).set("standalone_clef", standalone).set("matched_successful_comparison", matched_report).set("hypothetical_unconditional_adoption", hypothetical_report))
}

type Row = {order: Str, labels: List[Str], counts: Map[Int]}

proc label_tiers(item: Case) -> List[Str] {
  match item.expected_tier {
    null => [tier for tier in EVAL_TIERS if tier in item.acceptable]
    else => [item.expected_tier ?? ""]
  }
}

proc confidence_group(confidence: Float?) -> Str {
  if confidence == null { return "unknown" }
  let value = confidence ?? 0.0
  if value <= 0.5 { return "low" }
  if value <= 0.75 { return "medium" }
  "high"
}

proc median_and_p95(values: List[Float]) -> Result[List[Any], Error] {
  var ordered: List[Float] = []
  for value in values {
    var position = ordered.len()
    for index in range(ordered.len()) {
      if position == ordered.len() and value < ordered[index] { position = index }
    }
    ordered = ordered[..position] + [value] + ordered[position..]
  }
  let middle = ordered.len() / 2
  let median: Float = if ordered.len() % 2 == 1 { ordered[middle] } else { (ordered[middle - 1] + ordered[middle]) / 2.0 }
  let position = (0.95 * ordered.len().float()).ceil()? - 1
  Ok([median, ordered[position]])
}

## Summarize cases that carry predictions into the report the evaluation prints.
export proc summarize_eval_cases(cases: List[Case], request_count: Int) -> Result[Map[Any], Error] {
  let successful = [item for item in cases if item.prediction.status == "ok"]
  let exact_cases = [item for item in cases if item.expected_tier != null]
  let exact_correct = [item for item in exact_cases if item.prediction.status == "ok" and item.prediction.tier == (item.expected_tier ?? "")].len()
  let acceptable_correct = [item for item in cases if item.prediction.status == "ok" and acceptable(item, item.prediction.tier)].len()
  var rows: Map[Row] = {}
  var wrong_down = 0
  var escalations = 0
  var groups: Map[Map[Int]] = {low: {correct: 0, incorrect: 0}, medium: {correct: 0, incorrect: 0}, high: {correct: 0, incorrect: 0}, unknown: {correct: 0, incorrect: 0}}
  var token_values: List[Int] = []
  var latency_values: List[Float] = []
  var models: List[Str] = []
  var unknown_models = 0
  var existing_total = 0
  var lower = 0
  var same = 0
  var higher = 0
  var predicted_total = 0
  for item in cases {
    let prediction = item.prediction
    if prediction.model == null { unknown_models += 1 } else { models = models + [prediction.model ?? ""] }
    let labels = label_tiers(item)
    let key = [f"{rank(tier)}" for tier in labels].join(separator: "")
    var counts: Map[Int] = {}
    for column in COLUMNS { counts = counts.set(column, 0) }
    let row = rows.get(key) ?? Row(order: key, labels: labels, counts: counts)
    let label = if prediction.status == "ok" { prediction.tier } else { prediction.status }
    rows = rows.set(key, Row(order: key, labels: labels, counts: row.counts.set(label, (row.counts.get(label) ?? 0) + 1)))
    if prediction.status == "ok" {
      if rank(prediction.tier) < lowest(item) { wrong_down += 1 }
      if rank(prediction.tier) > highest(item) { escalations += 1 }
      let bucket = confidence_group(prediction.confidence)
      let verdict = if acceptable(item, prediction.tier) { "correct" } else { "incorrect" }
      let current = groups.get(bucket) ?? {}
      groups = groups.set(bucket, current.set(verdict, (current.get(verdict) ?? 0) + 1))
      if prediction.input_tokens != null { token_values = token_values + [prediction.input_tokens ?? 0] }
      if prediction.elapsed_ms != null { latency_values = latency_values + [prediction.elapsed_ms ?? 0.0] }
      if has_choice(item) {
        existing_total += 1
        predicted_total += 1
        let difference = rank(prediction.tier) - rank(choice_of(item))
        if difference < 0 { lower += 1 } else if difference > 0 { higher += 1 } else { same += 1 }
      }
    } else if has_choice(item) {
      existing_total += 1
    }
  }
  var matrix: List[Any] = []
  let ordered_rows = [row for row in rows.values()] |> sort-by .order
  for row in ordered_rows {
    let entry: Map[Any] = {}
    matrix = matrix + [entry.set("expected", row.labels).set("predicted", row.counts)]
  }
  var median: Any = "unknown"
  var p95: Any = "unknown"
  if successful.len() >= 20 and latency_values.len() == successful.len() {
    let found = median_and_p95(latency_values)?
    median = found[0]
    p95 = found[1]
  }
  var token_total = 0
  for tokens in token_values { token_total += tokens }
  let all_tokens_known = token_values.len() == cases.len()
  let empty: Map[Any] = {}
  let latency = empty.set("successful_cases", successful.len()).set("timed_successful_cases", latency_values.len()).set("median_ms", median).set("p95_ms", p95)
  let total: Any = if all_tokens_known { token_total } else { "unknown" }
  let input_tokens = empty.set("total", total).set("known_total", token_total).set("known_cases", token_values.len()).set("unknown_cases", cases.len() - token_values.len())
  let comparison = empty.set("cases", existing_total).set("predicted_cases", predicted_total).set("lower", lower).set("same", same).set("higher", higher)
  Ok(empty.set("cases", cases.len()).set("successful_cases", successful.len()).set("exact_agreement", agreement(exact_correct, exact_cases.len())?).set("acceptable_agreement", agreement(acceptable_correct, cases.len())?).set("confusion_matrix", matrix).set("wrong_down_tier_choices", wrong_down).set("unnecessary_escalations", escalations).set("abstentions", [item for item in cases if item.prediction.status == "abstain"].len()).set("unavailable", [item for item in cases if item.prediction.status == "unavailable"].len()).set("confidence_by_correctness", groups).set("latency", latency).set("input_tokens", input_tokens).set("cost", "unknown").set("models", models.to_set().to_list()).set("unknown_model_cases", unknown_models).set("request_count", request_count).set("existing_choice_comparison", comparison).set("policy_comparison", compare_routing(cases)?))
}

proc with_prediction(item: Case, prediction: Prediction) -> Case {
  Case(case_id: item.case_id, source_group: item.source_group, split: item.split, request: item.request, expected_tier: item.expected_tier, acceptable: item.acceptable, existing_choice: item.existing_choice, prediction: prediction)
}

proc transport_was_used(outcome: Map[Any]) -> Bool {
  let status = wire.get(outcome, "status")
  return true when status == "ok"
  status == "unavailable" and !(wire.get(outcome, "reason") in ["missing_configuration", "invalid_configuration"])
}

proc live_prediction(outcome: Map[Any]) -> Result[Prediction, Error] {
  let status = wire.get(outcome, "status")
  return Ok(none_prediction("unavailable")) when status == "unavailable"
  return Err(reject("invalid_live_evaluation_request")) when status != "ok"
  let result = wire.as_map(wire.get(outcome, "result"))
  let answer = wire.as_map(wire.get(wire.as_map(wire.get(result, "answers")), "tier"))
  Ok(Prediction(
    status: "ok",
    tier: wire.as_str(wire.get(answer, "choice")),
    confidence: wire.as_float(wire.get(answer, "confidence")),
    input_tokens: wire.get(wire.as_map(wire.get(result, "usage")), "input_tokens").require(Int) ?? 0,
    elapsed_ms: wire.as_float(wire.get(outcome, "elapsed_ms")),
    model: wire.as_str(wire.get(result, "model")),
  ))
}

## Evaluate a dataset: recorded predictions offline, or one budgeted model request per case with --live.
export proc evaluate_jsonl(data: Bytes, live: Bool, max_calls: Int?, model: Str, variables: Map[Str], transport: provider.Transport) -> Result[Map[Any], Error] {
  let cases = load_eval_cases(data, live, max_calls)?
  let _ = request.parse_model(model)?
  var evaluated: List[Case] = []
  var request_count = 0
  var by_split: Map[Int] = {}
  for item in cases {
    if !live {
      evaluated = evaluated + [item]
      continue
    }
    let outcome = provider.run_decision(item.request, model, variables, transport)?
    evaluated = evaluated + [with_prediction(item, live_prediction(outcome)?)]
    if transport_was_used(outcome) {
      request_count += 1
      by_split = by_split.set(item.split, (by_split.get(item.split) ?? 0) + 1)
    }
  }
  let report = summarize_eval_cases(evaluated, request_count)?
  let splits = [item.split for item in evaluated].to_set().to_list()
  var sections: Map[Any] = {}
  for split in splits {
    sections = sections.set(split, summarize_eval_cases([item for item in evaluated if item.split == split], by_split.get(split) ?? 0)?)
  }
  Ok(report.set("mode", if live { "live" } else { "offline" }).set("by_split", sections))
}
