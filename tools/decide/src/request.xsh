##! Validation of decide requests and of provider results.

use wire

## The only model decide can call.
export const MODEL = "clef-flash"

## The Workers AI identifier of the model.
export const MODEL_ID = "@cf/cloudflare/clef-flash"

## The request budget of one decision, in bytes.
export const MAX_REQUEST_BYTES = 12288

## The largest provider answer read, in bytes.
export const MAX_RESPONSE_BYTES = 65536

const QUESTION_TYPES = ["noul", "choice", "score"]

## Accept the one callable model name.
export proc parse_model(name: Str) -> Result[Str, Error] {
  return Err(wire.rejected("invalid_model")) when name != MODEL
  Ok(name)
}

pure is_description(value: Any, allow_null: Bool) -> Bool {
  wire.is_str(value) or wire.is_map(value) or wire.is_list(value) or (allow_null and value == null)
}

pure all_descriptions(values: List[Any], allow_null: Bool) -> Bool {
  [value for value in values if !is_description(value, allow_null)].is_empty()
}

pure valid_instructions(value: Any) -> Bool {
  if wire.is_str(value) { return wire.as_str(value).trim() != "" }
  wire.is_map(value) or wire.is_list(value)
}

pure valid_noul_criteria(fields: Map[Any]) -> Bool {
  return true when !("criteria" in fields)
  let criteria = wire.get(fields, "criteria")
  return false when !wire.is_map(criteria)
  let table = wire.as_map(criteria)
  wire.only_keys(table, ["true", "false"]) and all_descriptions(table.values(), true)
}

pure valid_choice_criteria(criteria: Any) -> Bool {
  return false when !wire.is_map(criteria)
  let table = wire.as_map(criteria)
  let size = table.len()
  return false when size < 2 or size > 255
  return false when ![option for option in table.keys() if option == ""].is_empty()
  all_descriptions(table.values(), true)
}

pure valid_score_criteria(criteria: Any) -> Bool {
  return false when !wire.is_list(criteria)
  let items = wire.as_list(criteria)
  items.len() >= 2 and items.len() <= 10 and all_descriptions(items, false)
}

pure valid_question(question: Any, id_pattern: Regex) -> Bool {
  return false when !wire.is_map(question)
  let fields = wire.as_map(question)
  let kind = wire.get(fields, "type")
  return false when !wire.is_str(kind) or !(wire.as_str(kind) in QUESTION_TYPES)
  return false when !wire.only_keys(fields, ["type", "instructions", "criteria"]) or !("instructions" in fields)
  return false when !valid_instructions(wire.get(fields, "instructions"))
  match wire.as_str(kind) {
    "noul" => valid_noul_criteria(fields)
    "choice" => valid_choice_criteria(wire.get(fields, "criteria"))
    else => valid_score_criteria(wire.get(fields, "criteria"))
  }
}

pure valid_shape(request: Any, id_pattern: Regex) -> Bool {
  return false when !wire.is_map(request)
  let fields = wire.as_map(request)
  return false when !wire.has_keys(fields, ["state", "questions"])
  let state = wire.get(fields, "state")
  return false when !(wire.is_str(state) or wire.is_map(state) or wire.is_list(state))
  let questions = wire.get(fields, "questions")
  return false when !wire.is_map(questions)
  let table = wire.as_map(questions)
  return false when table.len() < 1 or table.len() > 64
  for id in table.keys() {
    return false when !id_pattern.matches(id)
    return false when !valid_question(wire.get(table, id), id_pattern)
  }
  true
}

## Check a decoded request: depth first, then its closed shape of state and typed questions.
export proc validate_request(request: Any) -> Result[Unit, Error] {
  wire.check_depth(request)?
  let id_pattern = regex.compile("^[A-Za-z0-9_.-]{1,100}$")?
  return Err(wire.rejected("invalid_input")) when !valid_shape(request, id_pattern)
  Ok()
}

pure numeric_probability(value: Any) -> Bool {
  wire.is_number(value) and wire.as_float(value) >= 0.0 and wire.as_float(value) <= 1.0
}

pure sum_floats(values: List[Any]) -> Float {
  var total = 0.0
  for value in values { total += wire.as_float(value) }
  total
}

pure valid_probabilities(probabilities: Any, expected: List[Str]) -> Bool {
  return false when !wire.is_map(probabilities)
  let table = wire.as_map(probabilities)
  return false when table.keys() != expected.to_set().to_list()
  return false when ![value for value in table.values() if !numeric_probability(value)].is_empty()
  (sum_floats(table.values()) - 1.0).abs() <= 0.01
}

pure largest(values: List[Any]) -> Float {
  var best = 0.0
  for value in values {
    if wire.as_float(value) > best { best = wire.as_float(value) }
  }
  best
}

pure valid_noul_answer(answer: Map[Any]) -> Bool {
  wire.has_keys(answer, ["type", "noul"]) and numeric_probability(wire.get(answer, "noul"))
}

pure valid_choice_answer(answer: Map[Any], criteria: Any) -> Bool {
  return false when !wire.has_keys(answer, ["type", "choice", "probabilities", "confidence"])
  let options = wire.as_map(criteria).keys()
  let probabilities = wire.get(answer, "probabilities")
  return false when !valid_probabilities(probabilities, options)
  let choice = wire.get(answer, "choice")
  return false when !wire.is_str(choice) or !(wire.as_str(choice) in options)
  let table = wire.as_map(probabilities)
  return false when wire.as_float(wire.get(table, wire.as_str(choice))) != largest(table.values())
  numeric_probability(wire.get(answer, "confidence"))
}

pure indexes(count: Int) -> List[Str] {
  [f"{index}" for index in range(count)]
}

pure weighted_score(table: Map[Any]) -> Float {
  var total = 0.0
  for index in table.keys() {
    total += (index.parse_int() ?? 0).float() * wire.as_float(wire.get(table, index))
  }
  total
}

pure valid_score_answer(answer: Map[Any], criteria: Any) -> Bool {
  return false when !wire.has_keys(answer, ["type", "score", "legend", "probabilities", "confidence"])
  let count = wire.as_list(criteria).len()
  let ids = indexes(count)
  let probabilities = wire.get(answer, "probabilities")
  return false when !valid_probabilities(probabilities, ids)
  let legend = wire.get(answer, "legend")
  return false when !wire.is_map(legend) or !wire.has_keys(wire.as_map(legend), ids)
  let score = wire.get(answer, "score")
  return false when !wire.is_number(score) or wire.as_float(score) < 0.0 or wire.as_float(score) > (count - 1).float()
  return false when (wire.as_float(score) - weighted_score(wire.as_map(probabilities))).abs() > 0.01
  numeric_probability(wire.get(answer, "confidence"))
}

pure valid_answer(question: Map[Any], answer: Any) -> Bool {
  return false when !wire.is_map(answer)
  let fields = wire.as_map(answer)
  let kind = wire.get(question, "type")
  return false when wire.get(fields, "type") != kind
  match wire.as_str(kind) {
    "noul" => valid_noul_answer(fields)
    "choice" => valid_choice_answer(fields, wire.get(question, "criteria"))
    else => valid_score_answer(fields, wire.get(question, "criteria"))
  }
}

pure valid_usage(usage: Any) -> Bool {
  return false when !wire.is_map(usage)
  let table = wire.as_map(usage)
  return false when !wire.has_keys(table, ["input_tokens", "output_tokens"])
  for name in ["input_tokens", "output_tokens"] {
    let value = wire.get(table, name)
    return false when !wire.is_int(value) or (value.require(Int) ?? -1) < 0
  }
  true
}

## Check the provider's unwrapped result against the request's questions.
export proc validate_result(questions: Map[Any], model: Str, result: Any) -> Result[Unit, Error] {
  let reject = wire.provider_rejected()
  return Err(reject) when !wire.is_map(result)
  let fields = wire.as_map(result)
  return Err(reject) when !wire.has_keys(fields, ["model", "answers", "usage"])
  let name = wire.get(fields, "model")
  return Err(reject) when !wire.is_str(name) or !(wire.as_str(name) in [model, MODEL_ID])
  let answers = wire.get(fields, "answers")
  return Err(reject) when !wire.is_map(answers) or !wire.has_keys(wire.as_map(answers), questions.keys())
  for id in questions.keys() {
    let question = wire.as_map(wire.get(questions, id))
    return Err(reject) when !valid_answer(question, wire.get(wire.as_map(answers), id))
  }
  return Err(reject) when !valid_usage(wire.get(fields, "usage"))
  Ok()
}

## Whether a decoded number is a finite probability, for callers that read recorded predictions.
export pure probability(value: Any) -> Bool {
  numeric_probability(value)
}

## A validated request: its decoded value and its compact text in the caller's key order.
export type Request = {value: Any, wire: Str}

## Decode request bytes strictly, bound them by MAX_REQUEST_BYTES and validate their shape.
export proc parse_request_bytes(data: Bytes) -> Result[Request, Error] {
  return Err(wire.rejected("request_too_large")) when data.len() > MAX_REQUEST_BYTES
  let value = wire.parse_json_bytes(data)?
  validate_request(value)?
  Ok(Request(value: value, wire: wire.compact(data.utf8()?)?))
}

## Build a request from its two parts, each already compact JSON, and validate it.
export proc build_request(state_wire: Str, questions_wire: Str) -> Result[Request, Error] {
  let text = "{\"state\":" + state_wire + ",\"questions\":" + questions_wire + "}"
  let value = json.decode(text) ?? { |_| return Err(wire.rejected("invalid_input")) }
  validate_request(value)?
  Ok(Request(value: value, wire: text))
}

## The questions of a request.
export pure questions_of(request: Request) -> Map[Any] {
  wire.as_map(wire.get(wire.as_map(request.value), "questions"))
}

## The JSON sent to the provider: the model first, then the request in its own key order.
export proc request_body(request: Request, model: Str) -> Result[Bytes, Error] {
  let name = parse_model(model)?
  let body = bytes.from_text("{\"model\":" + wire.quote(name)? + "," + request.wire[1..])
  return Err(wire.rejected("request_too_large")) when body.len() > MAX_REQUEST_BYTES
  Ok(body)
}
