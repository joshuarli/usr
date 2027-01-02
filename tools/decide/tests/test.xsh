##! Behavior tests for decide: request and result validation, provider failures, routing, evaluation and the command line. Run through tools/decide/tests/test.sh.

use arguments
use evaluate
use provider
use request
use route
use wire

error TestError = Failed

type Cli = {code: Int, stdout: Str, stderr: Str}

const SAMPLE_REQUEST = """{"state":{"ticket":"checkout errors"},"questions":{"urgent":{"type":"noul","instructions":"Is this urgent?","criteria":{"true":"Blocks checkout","false":"Minor issue"}},"team":{"type":"choice","instructions":"Which team should respond?","criteria":{"billing":"Payments","technical":null}},"severity":{"type":"score","instructions":{"question":"Rate the impact"},"criteria":["Minor","Major"]}}}"""
const URGENT = """"urgent":{"type":"noul","noul":0.8}"""
const TEAM = """"team":{"type":"choice","choice":"billing","probabilities":{"billing":0.7,"technical":0.3},"confidence":0.7}"""
const SEVERITY = """"severity":{"type":"score","score":0.3,"legend":{"0":"Minor","1":"Major"},"probabilities":{"0":0.7,"1":0.3},"confidence":0.7}"""
const USAGE = """{"input_tokens":32,"output_tokens":12}"""
const BRIEF_FIELDS = ["objective", "mode", "scope", "evidence", "unknowns", "method", "acceptance", "constraints", "risk"]
const EVAL_TIERS = ["scout", "mechanic", "worker", "expert", "god"]

proc fail(message: Str) -> Result[Unit, Error] {
  Err(TestError.Failed(message))
}

proc expect(label: Str, ok: Bool) -> Result[Unit, Error] {
  if !ok { return fail(f"{label}: assertion failed") }
  Ok()
}

proc expect_str(label: Str, got: Str, want: Str) -> Result[Unit, Error] {
  if got != want { return fail(f"{label}: expected {want}, got {got}") }
  Ok()
}

proc expect_int(label: Str, got: Int, want: Int) -> Result[Unit, Error] {
  if got != want { return fail(f"{label}: expected {want}, got {got}") }
  Ok()
}

proc expect_float(label: Str, got: Float, want: Float) -> Result[Unit, Error] {
  if (got - want).abs() > 0.0000001 { return fail(f"{label}: expected a number near {want}, got {got}") }
  Ok()
}

proc expect_json(label: Str, got: Any, want: Str) -> Result[Unit, Error] {
  let expected = json.decode(want)?
  let a = json.encode(json.decode(json.encode(got)?)?)?
  let b = json.encode(expected)?
  if a != b { return fail(f"{label}: expected {b}, got {a}") }
  Ok()
}

proc rejects(label: Str, outcome: Result[Unit, Error], reason: Str) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => fail(f"{label}: expected rejection {reason}")
    Err(failure) => if reason == "" or failure.message == reason { Ok() } else { fail(f"{label}: expected {reason}, got {failure.message}") }
  }
}

proc as_request(text: Str) -> Result[request.Request, Error] {
  request.parse_request_bytes(bytes.from_text(text))
}

proc validated(text: Str) -> Result[Unit, Error] {
  let decoded = json.decode(text)?
  request.validate_request(decoded)
}

proc result_text(answers: List[Str], model: Str, usage: Str) -> Str {
  "{\"model\":\"" + model + "\",\"answers\":{" + answers.join(",") + "},\"usage\":" + usage + "}"
}

proc sample_result() -> Str {
  result_text([URGENT, TEAM, SEVERITY], "clef-flash", USAGE)
}

proc envelope(result: Str) -> Str {
  "{\"success\":true,\"errors\":[],\"messages\":[],\"result\":" + result + "}"
}

proc failure_envelope(errors: Str) -> Str {
  "{\"success\":false,\"errors\":" + errors + ",\"messages\":[],\"result\":{}}"
}

proc result_valid(text: Str) -> Result[Unit, Error] {
  let made = as_request(SAMPLE_REQUEST)?
  request.validate_result(request_questions(made), "clef-flash", json.decode(text)?)
}

proc request_questions(made: request.Request) -> Map[Any] {
  request.questions_of(made)
}

proc decide_with(text: Str, model: Str, variables: Map[Str], transport: provider.Transport) -> Result[Map[Any], Error] {
  provider.run_decision(as_request(text)?, model, variables, transport)
}

proc field(outcome: Map[Any], name: Str) -> Any {
  wire.get(outcome, name)
}

proc str_field(outcome: Map[Any], name: Str) -> Str {
  wire.as_str(wire.get(outcome, name))
}

proc ok_transport(result: Str) -> provider.Transport {
  provider.fixed(200, bytes.from_text(envelope(result)))
}

proc never() -> provider.Transport {
  provider.unreachable("network_used")
}

proc env_with(extra: Map[Str]) -> Map[Str] {
  var table: Map[Str] = {}
  for {key, value} in extra { table = table.set(key, value) }
  table
}

proc secret_env() -> Map[Str] {
  env_with({CLOUDFLARE_ACCOUNT_ID: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", CLOUDFLARE_API_TOKEN: "test-secret-value"})
}

proc test_valid_request_supports_every_documented_question_type() -> Result[Unit, Error] {
  validated(SAMPLE_REQUEST)?
  let parsed = as_request(SAMPLE_REQUEST)?
  expect_json("the request keeps its decoded value", parsed.value, SAMPLE_REQUEST)
}

proc test_request_rejects_unknown_fields_media_invalid_ids_and_models() -> Result[Unit, Error] {
  let extra = SAMPLE_REQUEST.replace("\"state\":", with: "\"images\":[],\"state\":")
  let bad_id = SAMPLE_REQUEST.replace("\"urgent\":{", with: "\"bad/id\":{")
  let bad_question = SAMPLE_REQUEST.replace("\"type\":\"noul\",", with: "\"type\":\"noul\",\"extra\":true,")
  let bad_choice = SAMPLE_REQUEST.replace("\"criteria\":{\"billing\":\"Payments\",\"technical\":null}", with: "\"criteria\":{\"only\":\"One\"}")
  let bad_score = SAMPLE_REQUEST.replace("\"criteria\":[\"Minor\",\"Major\"]", with: "\"criteria\":[\"Only one\"]")
  var index = 0
  for candidate in [extra, bad_id, bad_question, bad_choice, bad_score] {
    rejects(f"invalid request case {index}", validated(candidate), "invalid_input")?
    index += 1
  }
  match request.parse_model("@cf/cloudflare/clef-flash") {
    Ok(_) => fail("a model id is not a model name")
    Err(failure) => expect_str("a model id is rejected as invalid_model", failure.message, "invalid_model")
  }
}

proc parse_rejects(label: Str, data: Bytes, reason: Str) -> Result[Unit, Error] {
  match request.parse_request_bytes(data) {
    Ok(_) => fail(f"{label}: expected rejection {reason}")
    Err(failure) => if reason == "" or failure.message == reason { Ok() } else { fail(f"{label}: expected {reason}, got {failure.message}") }
  }
}

proc nested(depth: Int) -> Str {
  var text = "null"
  for level in range(depth) { text = "{\"value\":" + text + "}" }
  text
}

proc test_input_rejects_nonfinite_values_duplicate_keys_and_excess_nesting() -> Result[Unit, Error] {
  parse_rejects("NaN", b"{\"state\":NaN,\"questions\":{}}", "invalid_json")?
  parse_rejects("duplicate keys", b"{\"state\":\"a\",\"state\":\"b\",\"questions\":{}}", "invalid_json")?
  let deep = "{\"state\":" + nested(34) + ",\"questions\":{\"q\":{\"type\":\"noul\",\"instructions\":\"q\"}}}"
  rejects("excess nesting", validated(deep), "nesting_too_deep")?
  let spaces = bytes.from_text(repeat(" ", request.MAX_REQUEST_BYTES + 1))
  parse_rejects("oversize", spaces, "request_too_large")
}

proc test_input_accepts_unicode_scalars_and_rejects_unpaired_surrogates() -> Result[Unit, Error] {
  let accepted = bytes.concat([b"{\"state\":\"caf", bytes.from_text("é"), b" \\ud83d\\ude00\",\"questions\":{\"q\":{\"type\":\"noul\",\"instructions\":\"Is this true?\"}}}"])
  let parsed = request.parse_request_bytes(accepted)?
  expect_str("the state is decoded", wire.as_str(wire.get(wire.as_map(parsed.value), "state")), "café 😀")?
  let body = request.request_body(parsed, "clef-flash")?.utf8()?
  expect("the scalars reach the provider unescaped", "café 😀" in body)?
  let outcome = provider.run_decision(parsed, "clef-flash", secret_env(), ok_transport("{\"model\":\"clef-flash\",\"answers\":{\"q\":{\"type\":\"noul\",\"noul\":0.8}},\"usage\":" + USAGE + "}"))?
  expect_str("a decision on unicode input succeeds", str_field(outcome, "status"), "ok")?
  for escaped in ["\\ud800", "\\udfff"] {
    let data = bytes.from_text("{\"state\":\"" + escaped + "\",\"questions\":{\"q\":{\"type\":\"noul\",\"instructions\":\"Is this true?\"}}}")
    parse_rejects(f"escaped surrogate {escaped}", data, "invalid_json")?
  }
  let malformed = bytes.concat([b"{\"state\":\"safe\",\"questions\":{\"q\":{\"type\":\"noul\",\"instructions\":\"", b"\xff", b"\"}}}"])
  parse_rejects("malformed UTF-8", malformed, "invalid_json")
}

proc eval_case(case_id: Str, source: Str, expected: Str?, acceptable: Str?, prediction: Str?, split: Str, existing: Str?, tiers: List[Str]) -> Str {
  let criteria = [f"\"{tier}\":\"{tier}\"" for tier in tiers].join(",")
  var text = f"{{\"case_id\":\"{case_id}\",\"source_group\":\"{source}\",\"split\":\"{split}\",\"state\":{{\"synthetic\":\"{case_id}\"}},\"question\":{{\"type\":\"choice\",\"instructions\":\"Choose the appropriate orchestration tier.\",\"criteria\":{{{criteria}}}}}"
  if expected != null { text += f",\"expected_tier\":\"{expected ?? ""}\"" }
  if acceptable != null { text += f",\"acceptable_tiers\":{acceptable ?? ""}" }
  if existing != null { text += f",\"existing_choice\":\"{existing ?? ""}\"" }
  if prediction != null { text += f",\"prediction\":{prediction ?? ""}" }
  text + "}"
}

proc standard_case(case_id: Str, source: Str, prediction: Str?) -> Str {
  eval_case(case_id, source, "worker", null, prediction, "development", "mechanic", EVAL_TIERS)
}

proc recorded(status: Str, tier: Str?, confidence: Str?, extra: List[Str]) -> Str {
  var parts = [f"\"status\":\"{status}\""]
  if tier != null { parts = parts + [f"\"tier\":\"{tier ?? ""}\""] }
  if confidence != null { parts = parts + [f"\"confidence\":{confidence ?? ""}"] }
  "{" + (parts + extra).join(",") + "}"
}

proc jsonl(cases: List[Str]) -> Bytes {
  bytes.from_text(cases.join("\n") + "\n")
}

proc offline(cases: List[Str]) -> Result[Map[Any], Error] {
  evaluate.evaluate_jsonl(jsonl(cases), false, null, "clef-flash", {}, never())
}

proc load_rejects(label: Str, data: Bytes, reason: Str) -> Result[Unit, Error] {
  match evaluate.load_eval_cases(data, false, null) {
    Ok(_) => fail(f"{label}: expected rejection")
    Err(failure) => if reason == "" or failure.message == reason { Ok() } else { fail(f"{label}: expected {reason}, got {failure.message}") }
  }
}

proc test_jsonl_evaluation_rejects_surrogates_and_malformed_utf8() -> Result[Unit, Error] {
  let surrogate = standard_case("unicode", "synthetic-unicode", recorded("ok", "worker", null, [])).replace("{\"synthetic\":\"unicode\"}", with: "\"\\ud800\"")
  load_rejects("a lone surrogate", jsonl([surrogate]), "invalid_json")?
  let case = standard_case("unicode", "synthetic-unicode", recorded("ok", "worker", null, [])).replace("{\"synthetic\":\"unicode\"}", with: "\"sensitive-state\"")
  let split = case.split("\"sensitive-state\"")
  load_rejects("malformed UTF-8", bytes.concat([bytes.from_text(split[0] + "\""), b"\xff", bytes.from_text("\"" + split[1] + "\n")]), "invalid_json")
}

proc run_cli(root: Path, words: List[Str], input: Bytes, variables: Map[Str]) -> Result[Cli, Error] {
  let exe = applet.current_exe()?
  let script = fp"{root}/tools/decide/src/decide.xsh"
  let captured = env (variables) {
    run.capture --bytes --timeout=60s $exe $script $root @words < input
  }?
  Ok(Cli(code: captured.status.exit_code() ?? -1, stdout: captured.stdout.utf8()?, stderr: captured.stderr.utf8()?))
}

proc bare_env() -> Map[Str] {
  env_with({PATH: "", CLOUDFLARE_ACCOUNT_ID: "", CLOUDFLARE_API_TOKEN: "", DECIDE_ROUTING: ""})
}

proc one_line(label: Str, text: Str) -> Result[Unit, Error] {
  expect_int(f"{label} prints one line", text.lines().len(), 1)
}

proc test_cli_malformed_unicode_has_one_safe_invalid_result(root: Path) -> Result[Unit, Error] {
  let head = b"{\"state\":\"private "
  let tail = b"\",\"questions\":{\"q\":{\"type\":\"noul\",\"instructions\":\"Is this true?\"}}}"
  var inputs: List[Bytes] = []
  inputs = inputs + [bytes.concat([head, b"\\ud800", tail])]
  inputs = inputs + [bytes.concat([head, b"\\udfff", tail])]
  inputs = inputs + [bytes.concat([head, b"\xff", tail])]
  for data in inputs {
    let found = run_cli(root, [], data, bare_env())?
    expect_int("an invalid unicode request exits 2", found.code, 2)?
    one_line("an invalid unicode request", found.stdout)?
    expect_str("the status is invalid", wire.as_str(wire.get(wire.as_map(json.decode(found.stdout)?), "status")), "invalid")?
    expect("nothing private leaks", !("private" in found.stdout + found.stderr))?
    expect_str("stderr stays empty", found.stderr, "")?
  }
  Ok()
}

proc test_input_rejects_unhashable_question_types_and_null_criteria() -> Result[Unit, Error] {
  parse_rejects("an array question type", b"{\"state\":\"safe\",\"questions\":{\"q\":{\"type\":[],\"instructions\":\"q\"}}}", "invalid_input")?
  rejects("null noul criteria", validated("{\"state\":\"safe\",\"questions\":{\"q\":{\"type\":\"noul\",\"instructions\":\"q\",\"criteria\":null}}}"), "invalid_input")
}

proc test_valid_provider_result_preserves_all_question_types_and_usage() -> Result[Unit, Error] {
  result_valid(sample_result())
}

proc test_provider_result_rejects_missing_extra_wrong_id_type_model_and_probabilities() -> Result[Unit, Error] {
  result_valid(sample_result())?
  let wrong_type = result_text([URGENT, TEAM.replace("\"type\":\"choice\"", with: "\"type\":\"noul\""), SEVERITY], "clef-flash", USAGE)
  let bad_choice = result_text([URGENT, TEAM.replace("\"choice\":\"billing\"", with: "\"choice\":\"unknown\""), SEVERITY], "clef-flash", USAGE)
  let bad_distribution = result_text([URGENT, TEAM.replace("\"billing\":0.7", with: "\"billing\":0.4").replace("\"technical\":0.3", with: "\"technical\":0.4"), SEVERITY], "clef-flash", USAGE)
  let bad_score = result_text([URGENT, TEAM, SEVERITY.replace("\"score\":0.3", with: "\"score\":2")], "clef-flash", USAGE)
  let cases = [
    result_text([URGENT, SEVERITY], "clef-flash", USAGE),
    result_text([URGENT, TEAM, SEVERITY, "\"unexpected\":{\"type\":\"noul\",\"noul\":0.4}"], "clef-flash", USAGE),
    result_text(["\"other\":{\"type\":\"noul\",\"noul\":0.8}", TEAM, SEVERITY], "clef-flash", USAGE),
    wrong_type,
    result_text([URGENT, TEAM, SEVERITY], "clef", USAGE),
    bad_choice,
    bad_distribution,
    bad_score,
    result_text([URGENT, TEAM, SEVERITY], "clef-flash", "{\"input_tokens\":-1,\"output_tokens\":12}"),
  ]
  var index = 0
  for candidate in cases {
    rejects(f"invalid result case {index}", result_valid(candidate), "invalid_provider_response")?
    index += 1
  }
  rejects("a non-finite probability", result_valid(result_text(["\"urgent\":{\"type\":\"noul\",\"noul\":NaN}", TEAM, SEVERITY], "clef-flash", USAGE)), "")
}

proc test_provider_result_rejects_wrong_choice_type_and_unbounded_numbers() -> Result[Unit, Error] {
  let wrong_choice = result_text([URGENT, TEAM.replace("\"choice\":\"billing\"", with: "\"choice\":[\"billing\"]"), SEVERITY], "clef-flash", USAGE)
  rejects("a list as the choice", result_valid(wrong_choice), "invalid_provider_response")?
  let huge = "1" + repeat("0", 4000)
  let overflow = result_text([URGENT, TEAM, SEVERITY.replace("\"score\":0.3", with: "\"score\":" + huge)], "clef-flash", USAGE)
  let outcome = decide_with(SAMPLE_REQUEST, "clef-flash", secret_env(), ok_transport(overflow))?
  expect_str("an unbounded score is refused", str_field(outcome, "reason"), "invalid_provider_response")
}

proc test_provider_response_with_unpaired_surrogate_is_unavailable() -> Result[Unit, Error] {
  let tainted = result_text([URGENT, TEAM, SEVERITY.replace("\"0\":\"Minor\"", with: "\"0\":\"\\ud800\"")], "clef-flash", USAGE)
  let outcome = decide_with(SAMPLE_REQUEST, "clef-flash", secret_env(), ok_transport(tainted))?
  expect_json("the outcome is unavailable", outcome, "{\"status\":\"unavailable\",\"reason\":\"invalid_provider_response\"}")?
  let shown = wire.line(outcome)?
  expect("no escaped surrogate is echoed", !("ud800" in shown))?
  one_line("the outcome", shown + "\n")?
  expect_json("the line round-trips", json.decode(shown)?, shown)
}

proc repeat(text: Str, count: Int) -> Str {
  var out = ""
  for step in range(count) { out += text }
  out
}

proc free_port() -> Int {
  let clock = time.monotonic() ?? 0
  40000 + clock / 1000 % 20000
}

proc serve_once(port: Int, reply: Str, record: Path) -> Result[Int, Error] {
  let script = f"{{ printf '{reply}'; sleep 5; }} | {{ nc -l 127.0.0.1 {port} || nc -l -p {port} -s 127.0.0.1; }} > '{record}' 2>/dev/null"
  let _ = process.spawn(process.command_argv("sh", ["sh", "-c", script]))?
  Ok(port)
}

# Reply only after the whole request head is on disk: the test reads the record as soon as the
# client has the answer, so recording and replying must be ordered, not racing through a pipe.
proc serve_http(port: Int, reply: Str, record: Path) -> Result[Int, Error] {
  let script = f"fifo='{record}.fifo'; mkfifo \"$fifo\"; exec 3<>\"$fifo\"; cr=$(printf '\\r'); {{ {{ nc -l 127.0.0.1 {port} <&3 || nc -l -p {port} -s 127.0.0.1 <&3; }} | {{ {{ while IFS= read -r line; do printf '%s\\n' \"$line\"; if [ -z \"$line\" ] || [ \"$line\" = \"$cr\" ]; then break; fi; done; }} > '{record}'; printf '{reply}' >&3; cat > /dev/null; }}; }} 2>/dev/null; rm -f \"$fifo\""
  let _ = process.spawn(process.command_argv("sh", ["sh", "-c", script]))?
  Ok(port)
}

proc stop(port: Int) -> Result[Unit, Error] {
  let _ = try run.capture --text pkill -f f"nc -l .*{port}"
  Ok()
}

proc ready(port: Int) -> Result[Bool, Error] {
  let _ = try run.capture --text sleep 0.5
  Ok(true)
}

proc test_http_redirect_does_not_forward_authorization_or_read_the_body(scratch: Path) -> Result[Unit, Error] {
  let destination_port = free_port()
  let origin_port = destination_port + 1
  let destination_record = fp"{scratch}/destination.txt"
  let origin_record = fp"{scratch}/origin.txt"
  let destination = serve_http(destination_port, "HTTP/1.1 200 OK\\r\\nContent-Length: 0\\r\\nConnection: close\\r\\n\\r\\n", destination_record)?
  let redirect = f"HTTP/1.1 302 Found\\r\\nLocation: http://127.0.0.1:{destination_port}/collect\\r\\nContent-Length: 12\\r\\nConnection: close\\r\\n\\r\\nprivate body"
  let origin = serve_http(origin_port, redirect, origin_record)?
  defer {
    let _ = stop(destination)
    let _ = stop(origin)
  }
  expect("the destination listener started", ready(destination_port)?)?
  expect("the origin listener started", ready(origin_port)?)?
  let headers = [provider.Header(name: "Authorization", value: "Bearer test-secret-value"), provider.Header(name: "Content-Type", value: "application/json")]
  let response = provider.post(f"http://127.0.0.1:{origin_port}/run", headers, b"{}", 5s)?
  expect_int("the redirect is not followed", response.status, 302)?
  expect_int("a redirect answer carries no body", response.body.len(), 0)?
  let sent = origin_record.read_text()?
  expect("the origin received the authorization once", sent.count_lines() > 0 and "Bearer test-secret-value" in sent)?
  expect("the destination received no request", !destination_record.exists()? or destination_record.read_text()? == "")?
  let shown = wire.line(decide_with(SAMPLE_REQUEST, "clef-flash", secret_env(), provider.fixed(302, b"private"))?)?
  expect_json("a redirect is a provider failure", json.decode(shown)?, "{\"status\":\"unavailable\",\"reason\":\"provider_failure\"}")?
  expect("no secret reaches the output", !("test-secret-value" in shown))
}

proc test_client_serializes_selected_model_and_uses_one_bounded_request() -> Result[Unit, Error] {
  let made = as_request(SAMPLE_REQUEST)?
  let body = request.request_body(made, "clef-flash")?.utf8()?
  expect("the model leads the body", body.starts_with("{\"model\":\"clef-flash\",\"state\":"))?
  let sent = json.decode(body)?
  expect_str("the body names the selected model", wire.as_str(wire.get(wire.as_map(sent), "model")), "clef-flash")?
  expect_json("the request follows the model", wire.get(wire.as_map(sent), "questions"), "{\"urgent\":{\"type\":\"noul\",\"instructions\":\"Is this urgent?\",\"criteria\":{\"true\":\"Blocks checkout\",\"false\":\"Minor issue\"}},\"team\":{\"type\":\"choice\",\"instructions\":\"Which team should respond?\",\"criteria\":{\"billing\":\"Payments\",\"technical\":null}},\"severity\":{\"type\":\"score\",\"instructions\":{\"question\":\"Rate the impact\"},\"criteria\":[\"Minor\",\"Major\"]}}")?
  expect_str("the endpoint names the account and model", provider.endpoint(repeat("a", 32), "clef-flash"), "https://api.cloudflare.com/client/v4/accounts/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/ai/run/@cf/cloudflare/clef-flash")?
  expect_float("elapsed milliseconds come from the clock readings", provider.elapsed_ms(10000000000, 10025000000)?, 25.0)?
  expect("the request is bounded to ten seconds", provider.REQUEST_TIMEOUT == 10s)?
  let outcome = decide_with(SAMPLE_REQUEST, "clef-flash", secret_env(), ok_transport(sample_result()))?
  expect_str("the decision succeeds", str_field(outcome, "status"), "ok")
}

proc test_invalid_input_never_calls_transport() -> Result[Unit, Error] {
  let outcome = decide_with("{\"state\":\"safe\",\"questions\":{\"q\":{\"type\":\"noul\",\"instructions\":\"q\"}}}", "clef-flash", secret_env(), never())?
  expect_str("a valid request reaches the unreachable transport", str_field(outcome, "reason"), "network_used")?
  match as_request("{\"state\":\"safe\",\"questions\":{}}") {
    Ok(_) => fail("a request with no questions is rejected")
    Err(failure) => expect_str("it never reaches the transport", failure.message, "invalid_input")
  }
}

proc test_missing_credentials_are_unavailable_without_transport() -> Result[Unit, Error] {
  let outcome = decide_with(SAMPLE_REQUEST, "clef-flash", {}, never())?
  expect_str("the status", str_field(outcome, "status"), "unavailable")?
  expect_str("the reason", str_field(outcome, "reason"), "missing_configuration")?
  expect_json("the missing names", wire.get(outcome, "missing"), "[\"CLOUDFLARE_ACCOUNT_ID\",\"CLOUDFLARE_API_TOKEN\"]")
}

proc test_transport_failures_map_to_stable_reasons_without_details() -> Result[Unit, Error] {
  for reason in ["timeout", "dns_error", "tls_error", "network_error"] {
    let outcome = decide_with(SAMPLE_REQUEST, "clef-flash", secret_env(), provider.unreachable(reason))?
    expect_str("status for " + reason, str_field(outcome, "status"), "unavailable")?
    expect_str("reason for " + reason, str_field(outcome, "reason"), reason)?
    expect("details never reach the outcome", !("private" in wire.line(outcome)?))?
  }
  let refused = provider.post("http://127.0.0.1:1/run", [], b"{}", 3s)
  match refused {
    Ok(_) => return fail("a closed port answers")
    Err(failure) => expect_str("a refused connection is a network error", provider.net_reason(failure), "network_error")?
  }
  match provider.post("http://nonexistent.invalid/run", [], b"{}", 3s) {
    Ok(_) => fail("an unresolvable host answers")
    Err(failure) => expect_str("an unresolvable host is a DNS error", provider.net_reason(failure), "dns_error")
  }
}

# A refused connection (network_error) means the one-shot listener is not bound yet, which under
# load can outlast any fixed wait; retry only those. A client that maps its own deadline expiry to
# network_error keeps returning it after the server accepts, exhausts the attempts, and fails below.
proc post_when_bound(url: Str, timeout: Duration) -> Result[Str, Error] {
  var reason = "network_error"
  for _ in range(25) {
    reason = match provider.post(url, [], b"{}", timeout) {
      Ok(_) => "answered"
      Err(failure) => provider.net_reason(failure)
    }
    if reason != "network_error" { return Ok(reason) }
    let _ = try run.capture --text sleep 0.1
  }
  Ok(reason)
}

proc test_stalled_server_is_a_timeout_and_garbage_over_tls_is_a_tls_error(scratch: Path) -> Result[Unit, Error] {
  let port = free_port() + 2
  let record = fp"{scratch}/stalled.txt"
  let silent = serve_once(port, "", record)?
  defer {
    let _ = stop(silent)
  }
  expect("the stalled listener started", ready(port)?)?
  expect_str("a silent server is a timeout", post_when_bound(f"http://127.0.0.1:{port}/run", 400ms)?, "timeout")?
  let tls_port = port + 1
  let garbage = serve_once(tls_port, "HTTP/1.1 200 OK\\r\\n\\r\\nnot tls", fp"{scratch}/tls.txt")?
  defer {
    let _ = stop(garbage)
  }
  expect("the garbage listener started", ready(tls_port)?)?
  expect_str("garbage over TLS is a tls_error", post_when_bound(f"https://127.0.0.1:{tls_port}/run", 2s)?, "tls_error")
}

proc test_http_and_cloudflare_errors_map_auth_quota_capacity_and_provider_failure() -> Result[Unit, Error] {
  let cases = [
    {status: 401, body: "not-json", reason: "authentication"},
    {status: 403, body: "not-json", reason: "authentication"},
    {status: 429, body: failure_envelope("[{\"code\":3036,\"message\":\"secret\"}]"), reason: "quota_exhausted"},
    {status: 429, body: failure_envelope("[{\"code\":3040}]"), reason: "capacity"},
    {status: 429, body: "not-json", reason: "rate_limited"},
    {status: 503, body: "private response body", reason: "provider_failure"},
    {status: 200, body: failure_envelope("[{\"code\":9999,\"message\":\"private\"}]"), reason: "provider_failure"},
  ]
  for case in cases {
    let outcome = decide_with(SAMPLE_REQUEST, "clef-flash", secret_env(), provider.fixed(case.status, bytes.from_text(case.body)))?
    let step = f"HTTP {case.status} maps to {case.reason}"
    expect_str(step, str_field(outcome, "status"), "unavailable")?
    expect_str(step, str_field(outcome, "reason"), case.reason)?
    expect(step + " without private text", !("private" in wire.line(outcome)?) and !("secret" in wire.line(outcome)?))?
  }
  Ok()
}

proc test_malformed_or_truncated_provider_response_is_unavailable() -> Result[Unit, Error] {
  let bodies = ["not-json", "{\"success\":true,\"errors\":[],\"messages\":[]}", repeat(" ", request.MAX_RESPONSE_BYTES + 1)]
  for body in bodies {
    let outcome = decide_with(SAMPLE_REQUEST, "clef-flash", secret_env(), provider.fixed(200, bytes.from_text(body)))?
    expect_str(f"a body of {body.byte_len()} bytes is unavailable", str_field(outcome, "status"), "unavailable")?
    expect_str(f"a body of {body.byte_len()} bytes is invalid", str_field(outcome, "reason"), "invalid_provider_response")?
  }
  Ok()
}

proc test_context_limit_makes_advice_unavailable() -> Result[Unit, Error] {
  let full = result_text([URGENT, TEAM, SEVERITY], "clef-flash", "{\"input_tokens\":24576,\"output_tokens\":12}")
  let outcome = decide_with(SAMPLE_REQUEST, "clef-flash", secret_env(), ok_transport(full))?
  expect_str("the status", str_field(outcome, "status"), "unavailable")?
  expect_str("the reason", str_field(outcome, "reason"), "context_limit")
}

proc test_doctor_is_local_only_and_does_not_print_secret_values(root: Path) -> Result[Unit, Error] {
  let configured = run_cli(root, ["doctor"], b"", env_with({CLOUDFLARE_ACCOUNT_ID: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", CLOUDFLARE_API_TOKEN: "test-secret-value"}))?
  expect_int("a configured doctor exits 0", configured.code, 0)?
  one_line("doctor", configured.stdout)?
  expect("doctor never prints the token", !("test-secret-value" in configured.stdout + configured.stderr))?
  expect_str("doctor reports ok", wire.as_str(wire.get(wire.as_map(json.decode(configured.stdout)?), "status")), "ok")?
  let missing = run_cli(root, ["doctor"], b"", bare_env())?
  expect("an unconfigured doctor exits nonzero", missing.code != 0)?
  expect_str("it names the missing configuration", wire.as_str(wire.get(wire.as_map(json.decode(missing.stdout)?), "reason")), "missing_configuration")
}

proc test_cli_emits_one_json_result_with_fail_open_and_invalid_exit_codes(root: Path) -> Result[Unit, Error] {
  let valid = run_cli(root, [], bytes.from_text(SAMPLE_REQUEST), bare_env())?
  expect_int("fail-open exits 0", valid.code, 0)?
  one_line("a valid request", valid.stdout)?
  expect_str("the reason", wire.as_str(wire.get(wire.as_map(json.decode(valid.stdout)?), "reason")), "missing_configuration")?
  expect_str("stderr stays empty", valid.stderr, "")?
  let invalid = run_cli(root, [], b"{\"state\":\"safe\",\"questions\":{\"q\":{\"type\":[],\"instructions\":\"q\"}}}", bare_env())?
  expect_int("an invalid request exits 2", invalid.code, 2)?
  one_line("an invalid request", invalid.stdout)?
  expect_str("the status", wire.as_str(wire.get(wire.as_map(json.decode(invalid.stdout)?), "status")), "invalid")?
  expect_str("stderr stays empty", invalid.stderr, "")
}

proc dig(value: Any, names: List[Str]) -> Any {
  var current = value
  for name in names { current = wire.get(wire.as_map(current), name) }
  current
}

proc test_offline_evaluation_reports_agreement_errors_confidence_and_unknown_usage() -> Result[Unit, Error] {
  let model = ["\"model\":\"clef-flash\""]
  let cases = [
    standard_case("exact", "synthetic-source-a", recorded("ok", "worker", "0.9", ["\"input_tokens\":20", "\"elapsed_ms\":15.0"] + model)),
    eval_case("acceptable", "synthetic-source-a", null, "[\"expert\",\"worker\"]", recorded("ok", "expert", "0.7", model), "development", "worker", EVAL_TIERS),
    eval_case("down-tier", "synthetic-source-b", "expert", null, recorded("ok", "mechanic", "0.3", ["\"input_tokens\":8"] + model), "development", "expert", EVAL_TIERS),
    eval_case("escalation", "synthetic-source-c", "mechanic", null, recorded("ok", "god", "0.8", ["\"input_tokens\":4"] + model), "development", "mechanic", EVAL_TIERS),
    eval_case("both-wrong", "synthetic-source-f", "expert", null, recorded("ok", "mechanic", "0.4", model), "development", "worker", EVAL_TIERS),
    eval_case("abstain", "synthetic-source-d", "worker", null, recorded("abstain", null, null, []), "development", null, EVAL_TIERS),
    eval_case("unavailable", "synthetic-source-e", "worker", null, recorded("unavailable", null, null, []), "held-out", "worker", EVAL_TIERS),
  ]
  let report = offline(cases)?
  expect_str("the mode", str_field(report, "mode"), "offline")?
  expect_int("no request is made", dig(report, ["request_count"]).require(Int)?, 0)?
  expect_int("the case count", dig(report, ["cases"]).require(Int)?, 7)?
  expect_json("exact agreement", dig(report, ["exact_agreement"]), "{\"correct\":1,\"cases\":6,\"rate\":0.167}")?
  expect_json("acceptable agreement", dig(report, ["acceptable_agreement"]), "{\"correct\":2,\"cases\":7,\"rate\":0.286}")?
  expect_int("wrong down-tier choices", dig(report, ["wrong_down_tier_choices"]).require(Int)?, 2)?
  expect_int("unnecessary escalations", dig(report, ["unnecessary_escalations"]).require(Int)?, 1)?
  expect_int("abstentions", dig(report, ["abstentions"]).require(Int)?, 1)?
  expect_int("unavailable", dig(report, ["unavailable"]).require(Int)?, 1)?
  expect_json("high confidence", dig(report, ["confidence_by_correctness", "high"]), "{\"correct\":1,\"incorrect\":1}")?
  expect_int("known input tokens", dig(report, ["input_tokens", "known_total"]).require(Int)?, 32)?
  expect_str("total input tokens", dig(report, ["input_tokens", "total"]).require(Str)?, "unknown")?
  expect_str("cost", dig(report, ["cost"]).require(Str)?, "unknown")?
  expect_json("models", dig(report, ["models"]), "[\"clef-flash\"]")?
  expect_str("median latency", dig(report, ["latency", "median_ms"]).require(Str)?, "unknown")?
  expect_int("higher than the existing choice", dig(report, ["existing_choice_comparison", "higher"]).require(Int)?, 3)?
  expect_int("cases with an existing choice", dig(report, ["policy_comparison", "cases_with_existing_choice"]).require(Int)?, 6)?
  expect_int("cases without one", dig(report, ["policy_comparison", "cases_without_existing_choice"]).require(Int)?, 1)?
  expect_json("existing policy agreement", dig(report, ["policy_comparison", "existing_policy_acceptable_agreement"]), "{\"correct\":4,\"cases\":6,\"rate\":0.667}")?
  expect_json("standalone agreement", dig(report, ["policy_comparison", "standalone_clef", "acceptable_tier_agreement"]), "{\"correct\":2,\"cases\":5,\"rate\":0.4}")?
  expect_int("standalone unavailable", dig(report, ["policy_comparison", "standalone_clef", "unavailable_cases"]).require(Int)?, 1)?
  expect_json("unavailable decisions", dig(report, ["policy_comparison", "unavailable_clef_decisions"]), "{\"with_existing_choice\":1,\"without_existing_choice\":0}")?
  let matched = ["policy_comparison", "matched_successful_comparison"]
  expect_json("matched existing agreement", dig(report, matched + ["existing_policy_acceptable_agreement"]), "{\"correct\":3,\"cases\":5,\"rate\":0.6}")?
  expect_json("matched clef agreement", dig(report, matched + ["clef_acceptable_tier_agreement"]), "{\"correct\":2,\"cases\":5,\"rate\":0.4}")?
  expect_json("correctness delta", dig(report, matched + ["correctness_delta"]), "{\"correct\":-1,\"cases\":5,\"rate\":-0.2}")?
  expect_int("clef improves the policy", dig(report, matched + ["clef_improves_existing_policy"]).require(Int)?, 1)?
  expect_int("clef worsens a correct policy", dig(report, matched + ["clef_makes_correct_existing_policy_worse"]).require(Int)?, 2)?
  expect_int("both wrong", dig(report, matched + ["both_wrong"]).require(Int)?, 1)?
  expect_int("matched wrong down-tier", dig(report, matched + ["wrong_down_tier_recommendations"]).require(Int)?, 2)?
  let adoption = ["policy_comparison", "hypothetical_unconditional_adoption"]
  expect_json("hypothetical agreement", dig(report, adoption + ["acceptable_tier_agreement"]), "{\"correct\":3,\"cases\":6,\"rate\":0.5}")?
  expect_int("fallback cases", dig(report, adoption + ["fallback_cases_to_existing_choice"]).require(Int)?, 1)?
  expect_int("held-out unavailable", dig(report, ["by_split", "held-out", "unavailable"]).require(Int)?, 1)?
  expect_json("held-out adoption", dig(report, ["by_split", "held-out", "policy_comparison", "hypothetical_unconditional_adoption", "acceptable_tier_agreement"]), "{\"correct\":1,\"cases\":1,\"rate\":1.0}")?
  expect("no case content is reported", !("synthetic" in wire.line(report)?))?
  var total = 0
  var worker_row = false
  for row in wire.as_list(dig(report, ["confusion_matrix"])) {
    let counts = wire.as_map(wire.get(wire.as_map(row), "predicted"))
    for count in counts.values() { total += count.require(Int)? }
    if wire.get(wire.as_map(row), "expected") == ["worker"] {
      worker_row = true
      expect_int("worker predicted worker", wire.get(counts, "worker").require(Int)?, 1)?
      expect_int("worker predicted abstain", wire.get(counts, "abstain").require(Int)?, 1)?
      expect_int("worker predicted unavailable", wire.get(counts, "unavailable").require(Int)?, 1)?
    }
  }
  expect("the worker row exists", worker_row)?
  expect_int("the matrix counts every case", total, 7)
}

proc test_evaluation_rejects_duplicate_ids_source_leakage_and_bad_labels() -> Result[Unit, Error] {
  let first = standard_case("same-source-dev", "shared", recorded("ok", "worker", "0.8", []))
  let second = eval_case("same-source-held-out", "shared", "worker", null, recorded("ok", "worker", "0.8", []), "held-out", "mechanic", EVAL_TIERS)
  load_rejects("a duplicate id", jsonl([first, first]), "duplicate_case_id")?
  load_rejects("a source group across splits", jsonl([first, second]), "source_group_split_leakage")?
  let bad_label = eval_case("bad-label", "bad-source", "unlisted", null, recorded("ok", "worker", "0.8", []), "development", "mechanic", EVAL_TIERS)
  load_rejects("an unlisted label", jsonl([bad_label]), "invalid_evaluation_case")
}

proc live_case(case_id: Str, source: Str, tiers: List[Str]) -> Str {
  eval_case(case_id, source, "worker", null, null, "development", "mechanic", tiers)
}

proc live_run(cases: List[Str], live: Bool, max_calls: Int?, transport: provider.Transport) -> Result[Map[Any], Error] {
  evaluate.evaluate_jsonl(jsonl(cases), live, max_calls, "clef-flash", secret_env(), transport)
}

proc eval_rejects(label: Str, outcome: Result[Map[Any], Error], reason: Str) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => fail(f"{label}: expected rejection {reason}")
    Err(failure) => expect_str(label, failure.message, reason)
  }
}

proc test_live_evaluation_requires_an_explicit_bounded_dataset_and_uses_client() -> Result[Unit, Error] {
  let one = [live_case("live-1", "synthetic-live-1", evaluate.LIVE_EVAL_TIERS)]
  eval_rejects("an unlabeled offline run needs predictions", live_run(one, false, null, never()), "recorded_prediction_required")?
  eval_rejects("live needs a budget", live_run(one, true, null, never()), "invalid_eval_options")?
  eval_rejects("the budget is at most 50", live_run(one, true, 51, never()), "invalid_eval_options")?
  eval_rejects("the budget bounds the dataset", live_run([live_case("live-1", "synthetic-live-1", evaluate.LIVE_EVAL_TIERS), live_case("live-1", "synthetic-live-1", evaluate.LIVE_EVAL_TIERS)], true, 1, never()), "duplicate_case_id")?
  eval_rejects("two cases exceed a budget of one", live_run([live_case("live-1", "synthetic-live-1", evaluate.LIVE_EVAL_TIERS), live_case("live-2", "synthetic-live-2", evaluate.LIVE_EVAL_TIERS)], true, 1, never()), "live_case_limit_exceeded")?
  let answer = "{\"model\":\"clef-flash\",\"answers\":{\"tier\":{\"type\":\"choice\",\"choice\":\"worker\",\"probabilities\":{\"mechanic\":0.2,\"worker\":0.6,\"expert\":0.2},\"confidence\":0.6}},\"usage\":{\"input_tokens\":10,\"output_tokens\":2}}"
  let report = live_run(one, true, 1, ok_transport(answer))?
  expect_int("one request is counted", dig(report, ["request_count"]).require(Int)?, 1)?
  expect_int("the answer is acceptable", dig(report, ["acceptable_agreement", "correct"]).require(Int)?, 1)?
  expect_int("the input tokens are reported", dig(report, ["input_tokens", "total"]).require(Int)?, 10)?
  expect_str("the mode", str_field(report, "mode"), "live")
}

proc test_live_evaluation_rejects_ineligible_tier_options() -> Result[Unit, Error] {
  for forbidden in ["scout", "god"] {
    let case = eval_case(f"live-{forbidden}", f"synthetic-live-{forbidden}", "worker", null, null, "development", "worker", ["worker", "expert", forbidden])
    match evaluate.load_eval_cases(jsonl([case]), true, 1) {
      Ok(_) => return fail(f"ineligible tier {forbidden} was accepted for live routing")
      Err(failure) => expect_str(f"ineligible tier {forbidden}", failure.message, "invalid_live_evaluation_case")?
    }
  }
  let loaded = evaluate.load_eval_cases(jsonl([live_case("live-eligible", "synthetic-live-eligible", evaluate.LIVE_EVAL_TIERS)]), true, 1)?
  expect_json("the eligible tiers load", wire.as_map(wire.get(wire.as_map(loaded[0].request.value), "questions")).keys(), "[\"tier\"]")?
  expect_json("the criteria are the live tiers", wire.get(wire.as_map(wire.get(wire.as_map(wire.get(wire.as_map(loaded[0].request.value), "questions")), "tier")), "criteria"), "{\"mechanic\":\"mechanic\",\"worker\":\"worker\",\"expert\":\"expert\"}")
}

proc test_latency_uses_median_and_nearest_rank_p95_only_after_twenty_successes() -> Result[Unit, Error] {
  var cases: List[Str] = []
  for index in range(20) {
    cases = cases + [standard_case(f"latency-{index}", f"synthetic-latency-{index}", recorded("ok", "worker", "0.8", [f"\"elapsed_ms\":{index + 1}.0", "\"model\":\"clef-flash\""]))]
  }
  let report = offline(cases)?
  expect_float("the median", dig(report, ["latency", "median_ms"]).require(Float)?, 10.5)?
  expect_float("the nearest-rank p95", wire.as_float(dig(report, ["latency", "p95_ms"])), 19.0)?
  let short = offline(cases[..19])?
  expect_str("a short median is unknown", dig(short, ["latency", "median_ms"]).require(Str)?, "unknown")?
  expect_str("a short p95 is unknown", dig(short, ["latency", "p95_ms"]).require(Str)?, "unknown")
}

proc test_clef_flash_is_the_only_callable_model() -> Result[Unit, Error] {
  match request.parse_model("clef") {
    Ok(_) => return fail("clef is not a callable model")
    Err(failure) => expect_str("clef is rejected", failure.message, "invalid_model")?
  }
  let outcome = decide_with(SAMPLE_REQUEST, "clef", secret_env(), never())?
  expect_json("a wrong model is invalid", outcome, "{\"status\":\"invalid\",\"reason\":\"invalid_model\"}")
}

proc brief_default(name: Str) -> Str {
  match name {
    "objective" => "\"Repair a synthetic flaky runner test without weakening its assertions.\""
    "mode" => "\"write\""
    "scope" => "[\"runner integration tests\",\"runner lifecycle\"]"
    "evidence" => "[{\"observation\":\"The synthetic test times out on a runner join intermittently.\",\"source\":\"synthetic-fixture:test_runner_join\"}]"
    "unknowns" => "[\"Whether the timeout is a race or environment instability.\"]"
    "method" => "\"partial\""
    "acceptance" => "[\"Reproduce the failure and pass the exact regression after the fix.\"]"
    "constraints" => "[\"Do not silence failures or increase the test timeout.\"]"
    else => "\"moderate\""
  }
}

proc brief_text(changes: Map[Str]) -> Str {
  var parts: List[Str] = []
  for name in BRIEF_FIELDS {
    let value = changes.get(name) ?? brief_default(name)
    parts = parts + [f"\"{name}\":{value}"]
  }
  for {key, value} in changes {
    if !(key in BRIEF_FIELDS) { parts = parts + [f"\"{key}\":{value}"] }
  }
  "{" + parts.join(",") + "}"
}

proc route_text(text: Str, baseline: Str?, tiers: List[Str]?, variables: Map[Str], transport: provider.Transport) -> Result[Map[Any], Error] {
  match route.parse_brief(bytes.from_text(text)) {
    Err(failure) => Ok(provider.outcome("invalid", failure.message))
    Ok(brief) => route.route_task(brief, baseline, tiers, variables, transport, null)
  }
}

proc tier_reply(choice: Str, probabilities: Str, tokens: Int) -> provider.Transport {
  let answer = f"{{\"model\":\"clef-flash\",\"answers\":{{\"tier\":{{\"type\":\"choice\",\"choice\":\"{choice}\",\"confidence\":0.9,\"probabilities\":{probabilities}}}}},\"usage\":{{\"input_tokens\":{tokens},\"output_tokens\":0}}}}"
  ok_transport(answer)
}

proc test_route_guide_is_offline_self_describing_and_its_example_validates(root: Path) -> Result[Unit, Error] {
  let guide = wire.as_map(route.route_guide())
  expect_str("the command", wire.as_str(wire.get(guide, "command")), "decide route")?
  expect_str("the model", wire.as_str(dig(guide, ["routing", "model"])), "clef-flash")?
  let input = wire.as_map(wire.get(guide, "input"))
  let required = wire.get(input, "required_fields")
  expect_json("every required field is described", wire.as_map(wire.get(input, "fields")).keys(), json.encode(required.require(List[Str])? |> sort())?)?
  expect_json("every required field has a schema", wire.as_map(dig(input, ["json_schema", "properties"])).keys(), json.encode(required.require(List[Str])? |> sort())?)?
  expect("the schema is closed", dig(input, ["json_schema", "additionalProperties"]) == false)?
  expect_json("the modes", dig(input, ["json_schema", "properties", "mode", "enum"]), "[\"read_only\",\"write\"]")?
  let example = wire.get(input, "example")
  let parsed = route.parse_brief(bytes.from_text(json.encode(example)?))?
  route.validate_route_brief(parsed)?
  expect_int("the byte limit", wire.get(input, "max_bytes").require(Int)?, route.MAX_ROUTE_BYTES)?
  let found = run_cli(root, ["route", "--guide"], b"", bare_env())?
  expect_int("the guide exits 0", found.code, 0)?
  expect_json("the command prints the guide", json.decode(found.stdout)?, json.encode(guide)?)?
  expect_str("stderr stays empty", found.stderr, "")
}

proc test_route_structured_brief_is_forwarded_to_flash_not_task_title() -> Result[Unit, Error] {
  let brief = route.parse_brief(bytes.from_text(brief_text({})))?
  let sent = route.build_route_request(brief, ["mechanic", "worker", "expert"])?
  let order = [sent.wire.find("\"" + tier + "\":") ?? -1 for tier in ["mechanic", "worker", "expert", "abstain"]]
  expect("the options keep the tier order", order[0] > 0 and order[0] < order[1] and order[1] < order[2] and order[2] < order[3])?
  expect_json("the brief is the whole state", dig(sent.value, ["state"]), brief_text({}))?
  expect("the instructions forbid inference", "Do not infer missing" in sent.wire)?
  expect_json("the questions name one tier choice", dig(sent.value, ["questions", "tier", "criteria"]).require(Map[Any])?.keys(), "[\"abstain\",\"expert\",\"mechanic\",\"worker\"]")?
  expect_str("the endpoint ends with the model", provider.endpoint("a", "clef-flash"), "https://api.cloudflare.com/client/v4/accounts/a/ai/run/@cf/cloudflare/clef-flash")?
  let reply = tier_reply("mechanic", "{\"mechanic\":0.90,\"worker\":0.07,\"expert\":0.02,\"abstain\":0.01}", 57)
  let outcome = route_text(brief_text({}), null, null, secret_env(), reply)?
  expect_str("the status", str_field(outcome, "status"), "ok")?
  expect_str("the baseline", str_field(outcome, "baseline_tier"), "worker")?
  expect_str("the selection", str_field(outcome, "selected_tier"), "mechanic")?
  expect_str("the recommendation", str_field(outcome, "recommended_tier"), "mechanic")?
  expect_str("the reason", str_field(outcome, "reason"), "clef_advice")?
  expect("the brief is never echoed", !("runner join" in wire.line(outcome)?))
}

proc test_route_uncertainty_abstention_and_hard_policy_preserve_baseline() -> Result[Unit, Error] {
  let cases = [
    {baseline: "worker", tiers: ["mechanic", "worker", "expert"], distribution: "{\"mechanic\":0.42,\"worker\":0.36,\"expert\":0.20,\"abstain\":0.02}", recommended: "mechanic", reason: "uncertain"},
    {baseline: "expert", tiers: ["mechanic", "worker", "expert"], distribution: "{\"mechanic\":0.91,\"worker\":0.06,\"expert\":0.02,\"abstain\":0.01}", recommended: "mechanic", reason: "preserve_expert"},
    {baseline: "worker", tiers: ["scout", "mechanic", "worker", "expert"], distribution: "{\"scout\":0.90,\"mechanic\":0.05,\"worker\":0.03,\"expert\":0.01,\"abstain\":0.01}", recommended: "scout", reason: "unsafe_downgrade"},
    {baseline: "worker", tiers: ["mechanic", "worker", "expert"], distribution: "{\"mechanic\":0.02,\"worker\":0.02,\"expert\":0.02,\"abstain\":0.94}", recommended: "abstain", reason: "model_abstained"},
  ]
  for case in cases {
    let mode = if "scout" in case.tiers { "\"read_only\"" } else { "\"write\"" }
    let probabilities = json.decode(case.distribution)?
    let confidence = wire.as_float(wire.get(wire.as_map(probabilities), case.recommended))
    let answer = f"{{\"model\":\"clef-flash\",\"answers\":{{\"tier\":{{\"type\":\"choice\",\"choice\":\"{case.recommended}\",\"probabilities\":{case.distribution},\"confidence\":{confidence}}}}},\"usage\":{{\"input_tokens\":10,\"output_tokens\":0}}}}"
    let outcome = route_text(brief_text({mode: mode}), case.baseline, case.tiers, secret_env(), ok_transport(answer))?
    expect_str("status for " + case.reason, str_field(outcome, "status"), "ok")?
    expect_str("selection for " + case.reason, str_field(outcome, "selected_tier"), case.baseline)?
    expect_str("reason for " + case.reason, str_field(outcome, "reason"), case.reason)?
  }
  Ok()
}

proc test_route_insufficient_evidence_high_risk_and_opt_out_never_infer() -> Result[Unit, Error] {
  let cases = [
    {field: "scope", value: "[]", reason: "insufficient_context"},
    {field: "evidence", value: "[]", reason: "insufficient_context"},
    {field: "acceptance", value: "[]", reason: "insufficient_context"},
    {field: "risk", value: "\"high\"", reason: "high_risk"},
  ]
  for case in cases {
    let outcome = route_text(brief_text(env_with({}).set(case.field, case.value)), null, null, secret_env(), never())?
    expect_str("skipped for " + case.reason, str_field(outcome, "status"), "skipped")?
    expect_str("the baseline stays", str_field(outcome, "selected_tier"), "worker")?
    expect_str("the reason", str_field(outcome, "reason"), case.reason)?
  }
  let disabled = route_text(brief_text({}), null, null, env_with({CLOUDFLARE_ACCOUNT_ID: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", CLOUDFLARE_API_TOKEN: "test-secret-value", DECIDE_ROUTING: "off"}), never())?
  expect_str("opt-out skips", str_field(disabled, "status"), "skipped")?
  expect_str("opt-out reason", str_field(disabled, "reason"), "disabled")?
  let single = route_text(brief_text({}), null, ["worker"], secret_env(), never())?
  expect_str("one tier needs no advice", str_field(single, "reason"), "single_eligible_tier")
}

proc test_route_mode_controls_scout_eligibility_and_baseline() -> Result[Unit, Error] {
  let bad = [
    route_text(brief_text({}), null, ["scout", "worker"], secret_env(), never())?,
    route_text(brief_text({}), "scout", null, secret_env(), never())?,
    route_text(brief_text({}), null, ["worker", "worker"], secret_env(), never())?,
    route_text(brief_text({}), null, ["worker", "god"], secret_env(), never())?,
  ]
  for outcome in bad { expect_str("the tiers are rejected", str_field(outcome, "reason"), "invalid_routing_tiers")? }
  let read_only = route_text(brief_text({mode: "\"read_only\"", evidence: "[]"}), null, null, secret_env(), never())?
  expect_str("read-only needs evidence", str_field(read_only, "status"), "skipped")?
  expect_str("read-only starts at scout", str_field(read_only, "baseline_tier"), "scout")?
  expect_str("read-only stays at scout", str_field(read_only, "selected_tier"), "scout")
}

proc test_route_rejects_arbitrary_text_unknown_fields_and_oversize() -> Result[Unit, Error] {
  let inputs = [
    "",
    "Fix the flaky Niceforge tests",
    brief_text({objective: "\"\""}),
    brief_text({method: "\"unlisted\""}),
    brief_text({risk: "true"}),
    brief_text({unexpected: "\"secret\""}),
    brief_text({evidence: "[{\"observation\":\"unverified\"}]"}),
    brief_text({unknowns: "[\"\\ud800\"]"}),
    brief_text({scope: "[\"runner\\nsecret note\"]"}),
    brief_text({evidence: "[{\"observation\":\"valid observation\",\"source\":\"line\\n2\"}]"}),
    brief_text({objective: "\"" + repeat("x", route.MAX_ROUTE_BYTES + 1) + "\""}),
  ]
  for text in inputs {
    let outcome = route_text(text, null, null, secret_env(), never())?
    expect_str("an invalid brief is invalid", str_field(outcome, "status"), "invalid")?
    expect("nothing secret is echoed", !("secret" in wire.line(outcome)?))?
  }
  Ok()
}

proc test_route_fail_open_and_cli_rejects_plaintext_without_leakage(root: Path) -> Result[Unit, Error] {
  let missing = route_text(brief_text({}), null, null, {}, never())?
  expect_str("missing credentials are unavailable", str_field(missing, "status"), "unavailable")?
  expect_str("the baseline stays", str_field(missing, "selected_tier"), "worker")?
  let failed = route_text(brief_text({}), null, null, secret_env(), provider.fixed(503, b"private log"))?
  expect_str("a provider failure is reported", str_field(failed, "reason"), "provider_failure")?
  expect_str("the baseline stays on failure", str_field(failed, "selected_tier"), "worker")?
  expect("no provider text leaks", !("private" in wire.line(failed)?))?
  let found = run_cli(root, ["route"], bytes.from_text(brief_text({})), bare_env())?
  expect_int("a valid brief exits 0", found.code, 0)?
  expect_str("the reason", wire.as_str(wire.get(wire.as_map(json.decode(found.stdout)?), "reason")), "missing_configuration")?
  expect_str("the baseline", wire.as_str(wire.get(wire.as_map(json.decode(found.stdout)?), "selected_tier")), "worker")?
  expect("the brief is not echoed", !("runner" in found.stdout + found.stderr))?
  let plain = run_cli(root, ["route"], b"Fix the flaky Niceforge tests", bare_env())?
  expect_int("plaintext exits 2", plain.code, 2)?
  expect_str("plaintext is rejected", wire.as_str(wire.get(wire.as_map(json.decode(plain.stdout)?), "reason")), "invalid_route_brief")?
  expect_str("stderr stays empty", plain.stderr, "")
}

proc fake_cf(scratch: Path, name: Str, body: Str) -> Result[Path, Error] {
  let script = fp"{scratch}/{name}"
  script.write("#!/bin/sh\n" + body + "\n")?
  script.chmod(493)?
  Ok(script)
}

proc cf_vars(scratch: Path, reply: Str) -> Map[Str] {
  env_with({CF_ARGV: f"{scratch}/cf.argv", CF_STDIN: f"{scratch}/cf.stdin", CF_REPLY: f"{scratch}/cf.reply", CF_MARK: f"{scratch}/cf.marker"})
}

proc cf_decision(script: Path, text: Str, variables: Map[Str], timeout: Duration) -> Result[Map[Any], Error] {
  let made = as_request(text)?
  let executable = script.display()
  env (variables) {
    provider.run_cf_decision(made, "clef-flash", executable, timeout)?
  }?
}

const RECORDER = "printf '%s\\n' \"$@\" > \"$CF_ARGV\"\ncat > \"$CF_STDIN\"\ncat \"$CF_REPLY\""

proc test_cf_cli_uses_authenticated_profile_with_payload_on_stdin(scratch: Path) -> Result[Unit, Error] {
  let script = fake_cf(scratch, "cf-recorder", RECORDER)?
  fp"{scratch}/cf.reply".write(sample_result())?
  let outcome = cf_decision(script, SAMPLE_REQUEST, cf_vars(scratch, ""), provider.CF_TIMEOUT)?
  expect_str("the cf path succeeds", str_field(outcome, "status"), "ok")?
  expect_json("the arguments carry no request data", fp"{scratch}/cf.argv".read_lines()? |> collect(), "[\"ai\",\"run\",\"@cf/cloudflare/clef-flash\",\"--body\",\"@/dev/stdin\"]")?
  let sent = json.decode(fp"{scratch}/cf.stdin".read_text()?)?
  let want = json.decode("{\"model\":\"clef-flash\"," + SAMPLE_REQUEST[1..])?
  expect_json("the payload arrives on stdin", sent, json.encode(want)?)?
  expect("the request stays off the arguments", !("checkout errors" in fp"{scratch}/cf.argv".read_text()?))?
  expect("no credential reaches the arguments", !("CLOUDFLARE_API_TOKEN" in fp"{scratch}/cf.argv".read_text()?))?
  expect("the cf request is bounded to fifteen seconds", provider.CF_TIMEOUT == 15s)
}

proc test_cf_cli_unavailable_errors_and_invalid_output_never_leak(scratch: Path) -> Result[Unit, Error] {
  let failing = fake_cf(scratch, "cf-failing", "cat > /dev/null\nprintf 'private credential error'\nexit 1")?
  let garbage = fake_cf(scratch, "cf-garbage", "cat > /dev/null\nprintf 'bad-json'")?
  let oversize = fake_cf(scratch, "cf-oversize", f"cat > /dev/null\nprintf '{repeat("x", request.MAX_RESPONSE_BYTES + 1)}'")?
  let cases = [{script: failing, reason: "cf_cli_failure"}, {script: garbage, reason: "invalid_provider_response"}, {script: oversize, reason: "invalid_provider_response"}]
  for case in cases {
    let outcome = cf_decision(case.script, SAMPLE_REQUEST, cf_vars(scratch, ""), provider.CF_TIMEOUT)?
    expect_json("the outcome for " + case.reason, outcome, f"{{\"status\":\"unavailable\",\"reason\":\"{case.reason}\"}}")?
    expect("nothing private leaks", !("private" in wire.line(outcome)?))?
  }
  let slow = fake_cf(scratch, "cf-slow", "sleep 5")?
  let stalled = cf_decision(slow, SAMPLE_REQUEST, cf_vars(scratch, ""), 300ms)?
  expect_str("a stalled cf times out", str_field(stalled, "reason"), "timeout")?
  let made = as_request(SAMPLE_REQUEST)?
  let lookup = env ({PATH: ""}) {
    provider.run_cf_decision(made, "clef-flash", null, provider.CF_TIMEOUT)?
  }?
  expect_str("a missing cf is a missing configuration", str_field(lookup, "reason"), "missing_configuration")
}

proc test_cf_cli_does_not_process_invalid_requests(scratch: Path) -> Result[Unit, Error] {
  let marker = fake_cf(scratch, "cf-marker", "touch \"$CF_MARK\"")?
  let invalid = request.Request(value: json.decode("{\"state\":\"private\",\"questions\":{}}")?, wire: "{\"state\":\"private\",\"questions\":{}}")
  let executable = marker.display()
  let outcome = env (cf_vars(scratch, "")) {
    provider.run_cf_decision(invalid, "clef-flash", executable, provider.CF_TIMEOUT)?
  }?
  expect_str("an invalid request is invalid", str_field(outcome, "status"), "invalid")?
  expect("cf was never invoked", !fp"{scratch}/cf.marker".exists()?)
}

proc test_cf_cli_routes_without_env_and_preserves_advisory_gates(scratch: Path) -> Result[Unit, Error] {
  let reply = "{\"model\":\"clef-flash\",\"answers\":{\"tier\":{\"type\":\"choice\",\"choice\":\"mechanic\",\"confidence\":0.90,\"probabilities\":{\"mechanic\":0.90,\"worker\":0.07,\"expert\":0.02,\"abstain\":0.01}}},\"usage\":{\"input_tokens\":18,\"output_tokens\":0}}"
  let _ = fake_cf(scratch, "cf", "cat > /dev/null\ncat \"$CF_REPLY\"")?
  fp"{scratch}/cf.reply".write(reply)?
  let variables = cf_vars(scratch, "")
  let brief = route.parse_brief(bytes.from_text(brief_text({})))?
  let outcome = env (variables) {
    env ({PATH: f"{scratch}:/usr/bin:/bin"}) {
      route.route_task(brief, null, null, {}, provider.live(), null)?
    }?
  }?
  expect_str("the cf advice is applied", str_field(outcome, "selected_tier"), "mechanic")?
  expect_str("the reason", str_field(outcome, "reason"), "clef_advice")
}

proc test_doctor_identifies_cli_without_claiming_verified_oauth(scratch: Path) -> Result[Unit, Error] {
  let _ = fake_cf(scratch, "cf", "exit 0")?
  let status = env ({PATH: f"{scratch}"}) {
    provider.doctor({})
  }?
  expect_json("doctor reports the cf CLI", status, "{\"status\":\"ok\",\"mode\":\"cf_cli\",\"authenticated\":\"unverified\"}")
}

proc read_text(root: Path, relative: Str) -> Result[Str, Error] {
  fp"{root}/{relative}".read_text()
}

proc test_orchestrate_skill_uses_the_structured_route_tool_contract(root: Path) -> Result[Unit, Error] {
  let skill = read_text(root, "dotfiles/base/.agents/skills/orchestrate/SKILL.md")?
  expect("the skill points at the guide", "decide route --guide" in skill)?
  expect("the skill names the baseline option", "decide route --baseline worker" in skill)?
  expect("the skill builds a brief from verified facts", "`TaskBrief` from verified facts" in skill)?
  expect("the skill never retries", "without retrying" in skill)?
  expect("the old plaintext summary is gone", !("Sanitized task summary" in skill))
}

proc same_file(root: Path, left: Str, right: Str) -> Result[Bool, Error] {
  Ok(fp"{root}/{left}".resolve()? == fp"{root}/{right}".resolve()?)
}

proc test_all_coding_harnesses_share_one_routing_policy(root: Path) -> Result[Unit, Error] {
  let aliases = ["dotfiles/base/.copilot/copilot-instructions.md", "dotfiles/base/.config/devin/AGENTS.md", "dotfiles/base/.config/muse/AGENTS.md", "dotfiles/base/.config/opencode/AGENTS.md", "dotfiles/base/.dsh/AGENTS.md", "dotfiles/base/.fx/AGENTS.md", "dotfiles/base/.gemini/config/AGENTS.md", "dotfiles/base/.grok/AGENTS.md", "dotfiles/base/.pi/agent/AGENTS.md"]
  for alias in aliases {
    let projection = read_text(root, alias)?
    if alias == "dotfiles/base/.config/devin/AGENTS.md" {
      expect(alias + " skips orchestrate in Devin", "Do not load `orchestrate` or call `decide` for delegation" in projection)?
      expect(alias + " keeps no orchestrate prelude", !("Before delegation, read `orchestrate`" in projection))?
    } else {
      expect(alias + " reads orchestrate before delegation", "Before delegation, read `orchestrate`" in projection)?
      expect(alias + " names the guide", "decide route --guide" in projection)?
    }
  }
  for linked in ["dotfiles/base/.claude/CLAUDE.md", "dotfiles/base/.codex/AGENTS.override.md"] {
    expect(linked + " is the bootstrap", same_file(root, linked, "dotfiles/base/.agents/instructions/bootstrap.md")?)?
  }
  for name in ["lean.md", "lean.claude.md"] {
    let lean = read_text(root, "dotfiles/base/.agents/instructions/" + name)?
    expect(name + " reads orchestrate", "Before delegation, read `orchestrate`" in lean)?
    # With the bridge disabled or every bridge route switch off, the policy says so instead of naming subagent-bridge.
    expect(name + " names the bridge", "subagent-bridge" in lean or "Bridge delegation is blocked" in lean
      or "The shared bridge is disabled in harnesses.json" in lean)?
    expect(name + " consults decide", "consult `decide`" in lean)?
  }
  let instructions = read_text(root, "dotfiles/base/.agents/instructions/AGENTS.md")?
  expect("the canonical instructions name the guide", "decide route --guide" in instructions)?
  expect("the canonical instructions pin the model", "pinned model/provider" in instructions)?
  expect("orchestrate exists", fp"{root}/dotfiles/base/.agents/skills/orchestrate/SKILL.md".is_file()?)?
  expect("the skill directory marker exists", fp"{root}/dotfiles/base/.agents/skills/.sym-dir".is_file()?)?
  expect("legacy CLI skills do not shadow workspace skills", !(fp"{root}/dotfiles/base/.gemini/antigravity-cli/skills".is_symlink() ?? false))?
  let settings = json.decode(read_text(root, "dotfiles/base/.pi/agent/settings.json")?)?
  expect("pi loads the shared skills", "~/.agents/skills" in wire.as_list(wire.get(wire.as_map(settings), "skills")).require(List[Str])?)?
  let delegate = read_text(root, "dotfiles/base/.agents/skills/do/SKILL.md")?
  expect("do applies the common tier", "apply `orchestrate`'s common tier" in delegate)?
  expect("do names the route command", "decide route" in delegate)?
  expect("the launcher exists", fp"{root}/dotfiles/base/.local/bin/decide".is_file()?)
}

proc terminal_output(root: Path, words: List[Str]) -> Result[Str, Error] {
  let exe = applet.current_exe()?
  let script = fp"{root}/tools/decide/src/decide.xsh"
  let terminal = unix.open_pty()?
  let plan = process.command_argv(exe.display(), [exe.display(), script.display(), root.display()] + words, env: {PATH: "", CLOUDFLARE_ACCOUNT_ID: "", CLOUDFLARE_API_TOKEN: ""})
  let child = unix.spawn_with_tty(plan, terminal.name)?
  unix.close_fd(terminal.replica)?
  var collected = b""
  for attempt in range(200) {
    match unix.read_fd(terminal.master, 4096) {
      Ok(chunk) => {
        if chunk.is_empty() { break }
        collected = bytes.concat([collected, chunk])
      }
      Err(_) => { break }
    }
  }
  unix.close_fd(terminal.master)?
  Ok(collected.utf8()?.replace("\r\n", with: "\n"))
}

proc version_line(root: Path) -> Result[Str, Error] {
  let source = read_text(root, "tools/decide/src/decide.xsh")?
  let captured = regex.compile("const VERSION = \"([^\"]+)\"")?.captures(source)
  Ok(f"decide {captured[1]} (source tree)\n")
}

proc test_version_flag_and_subcommand_share_one_response(root: Path) -> Result[Unit, Error] {
  let line = version_line(root)?
  expect("the footer opens with the maintainer", wire.FOOTER.starts_with("Maintained by Joshua Li: https://github.com/joshuarli/usr\n"))?
  for words in [["--version"], ["version"]] {
    let piped = run_cli(root, words, b"", bare_env())?
    expect_int("a piped version exits 0", piped.code, 0)?
    expect_str("a piped version is one line", piped.stdout, line)?
    expect_str("a piped version leaves stderr empty", piped.stderr, "")?
    let terminal = terminal_output(root, words)?
    expect_str("a terminal adds the footer once", terminal, line + "\n" + wire.FOOTER + "\n")?
    expect_int("the footer appears once", terminal.split("Maintained by Joshua Li").len() - 1, 1)?
  }
  Ok()
}

proc test_version_is_a_documented_command(root: Path) -> Result[Unit, Error] {
  let help = run_cli(root, ["--help"], b"", bare_env())?
  expect("version is a command", "decide version" in help.stdout)?
  expect("--version is an option", "--version" in help.stdout)?
  let extra = run_cli(root, ["version", "extra"], b"", bare_env())?
  expect_int("version takes no argument", extra.code, 2)
}

proc test_primary_help_footer(root: Path) -> Result[Unit, Error] {
  let help = run_cli(root, ["--help"], b"", bare_env())?
  expect_int("help exits 0", help.code, 0)?
  expect("help has examples", "\nExamples:\n" in help.stdout)?
  let sections = help.stdout.split("\nExamples:\n")
  let lines = sections[1].lines()
  expect("an example starts with decide", ![line for line in lines if line.starts_with("  decide ")].is_empty())?
  for line in lines {
    if !line.starts_with("  decide ") { continue }
    for word in line.split(" ") {
      if word.starts_with("--") { expect(f"{word} is documented", word.split("=")[0] in sections[0])? }
    }
  }
  expect("help ends with the footer", help.stdout.trim().ends_with(wire.FOOTER))
}

proc test_bare_terminal_invocation_prints_the_reference(root: Path) -> Result[Unit, Error] {
  let bare = terminal_output(root, [])?
  let flag = run_cli(root, ["--help"], b"", bare_env())?
  expect_str("a bare terminal prints the reference", bare, flag.stdout)
}

proc test_command_help_points_to_reference(root: Path) -> Result[Unit, Error] {
  for name in ["doctor", "route", "eval"] {
    let help = run_cli(root, [name, "-h"], b"", bare_env())?
    expect_int(f"{name} -h exits 0", help.code, 0)?
    expect(f"{name} -h points at the reference", "decide -h" in help.stdout)?
  }
  Ok()
}

proc test_documented_examples_parse(root: Path) -> Result[Unit, Error] {
  let text = arguments.help_text("", root).split("\nExamples:\n")[1]
  for line in text.lines() {
    if !line.starts_with("  decide ") { continue }
    var words: List[Str] = []
    for word in line.fields()[1..] {
      if word == "#" or word == "<" { break }
      words = words + [word]
    }
    let found = arguments.parse(words)
    expect_str(f"the example {line.trim()} parses", found.error, "")?
  }
  let help = arguments.help_text("", root)
  expect("help lists the commands", "\nCommands:\n" in help)?
  expect("help lists the examples", "\nExamples:\n" in help)
}

type Outcome = {name: Str, message: Str}

proc named(name: Str, outcome: Result[Unit, Error]) -> Outcome {
  match outcome {
    Ok(_) => Outcome(name: name, message: "")
    Err(failure) => Outcome(name: name, message: failure.message)
  }
}

proc run_all(root: Path, scratch: Path) -> List[Outcome] {
  [
    named("valid request", test_valid_request_supports_every_documented_question_type()),
    named("request rejections", test_request_rejects_unknown_fields_media_invalid_ids_and_models()),
    named("nonfinite, duplicate and nesting", test_input_rejects_nonfinite_values_duplicate_keys_and_excess_nesting()),
    named("unicode scalars and surrogates", test_input_accepts_unicode_scalars_and_rejects_unpaired_surrogates()),
    named("jsonl surrogates and utf8", test_jsonl_evaluation_rejects_surrogates_and_malformed_utf8()),
    named("cli malformed unicode", test_cli_malformed_unicode_has_one_safe_invalid_result(root)),
    named("unhashable types and null criteria", test_input_rejects_unhashable_question_types_and_null_criteria()),
    named("valid provider result", test_valid_provider_result_preserves_all_question_types_and_usage()),
    named("invalid provider results", test_provider_result_rejects_missing_extra_wrong_id_type_model_and_probabilities()),
    named("wrong choice and unbounded numbers", test_provider_result_rejects_wrong_choice_type_and_unbounded_numbers()),
    named("provider surrogate", test_provider_response_with_unpaired_surrogate_is_unavailable()),
    named("redirects", test_http_redirect_does_not_forward_authorization_or_read_the_body(scratch)),
    named("serialization and bounded request", test_client_serializes_selected_model_and_uses_one_bounded_request()),
    named("invalid input never calls transport", test_invalid_input_never_calls_transport()),
    named("missing credentials", test_missing_credentials_are_unavailable_without_transport()),
    named("transport failures", test_transport_failures_map_to_stable_reasons_without_details()),
    named("stalled server", test_stalled_server_is_a_timeout_and_garbage_over_tls_is_a_tls_error(scratch)),
    named("http and cloudflare errors", test_http_and_cloudflare_errors_map_auth_quota_capacity_and_provider_failure()),
    named("malformed provider response", test_malformed_or_truncated_provider_response_is_unavailable()),
    named("context limit", test_context_limit_makes_advice_unavailable()),
    named("doctor", test_doctor_is_local_only_and_does_not_print_secret_values(root)),
    named("cli exit codes", test_cli_emits_one_json_result_with_fail_open_and_invalid_exit_codes(root)),
    named("offline evaluation", test_offline_evaluation_reports_agreement_errors_confidence_and_unknown_usage()),
    named("evaluation rejections", test_evaluation_rejects_duplicate_ids_source_leakage_and_bad_labels()),
    named("live evaluation", test_live_evaluation_requires_an_explicit_bounded_dataset_and_uses_client()),
    named("live tier eligibility", test_live_evaluation_rejects_ineligible_tier_options()),
    named("latency", test_latency_uses_median_and_nearest_rank_p95_only_after_twenty_successes()),
    named("only model", test_clef_flash_is_the_only_callable_model()),
    named("route guide", test_route_guide_is_offline_self_describing_and_its_example_validates(root)),
    named("route forwarded brief", test_route_structured_brief_is_forwarded_to_flash_not_task_title()),
    named("route baseline preserved", test_route_uncertainty_abstention_and_hard_policy_preserve_baseline()),
    named("route never infers", test_route_insufficient_evidence_high_risk_and_opt_out_never_infer()),
    named("route mode and tiers", test_route_mode_controls_scout_eligibility_and_baseline()),
    named("route rejects text", test_route_rejects_arbitrary_text_unknown_fields_and_oversize()),
    named("route fail open", test_route_fail_open_and_cli_rejects_plaintext_without_leakage(root)),
    named("cf payload", test_cf_cli_uses_authenticated_profile_with_payload_on_stdin(scratch)),
    named("cf errors", test_cf_cli_unavailable_errors_and_invalid_output_never_leak(scratch)),
    named("cf invalid requests", test_cf_cli_does_not_process_invalid_requests(scratch)),
    named("cf routing", test_cf_cli_routes_without_env_and_preserves_advisory_gates(scratch)),
    named("doctor cf", test_doctor_identifies_cli_without_claiming_verified_oauth(scratch)),
    named("orchestrate contract", test_orchestrate_skill_uses_the_structured_route_tool_contract(root)),
    named("harness policy", test_all_coding_harnesses_share_one_routing_policy(root)),
    named("help footer", test_primary_help_footer(root)),
    named("version", test_version_flag_and_subcommand_share_one_response(root)),
    named("version documented", test_version_is_a_documented_command(root)),
    named("bare terminal", test_bare_terminal_invocation_prints_the_reference(root)),
    named("command help", test_command_help_points_to_reference(root)),
    named("documented examples", test_documented_examples_parse(root)),
  ]
}

let root = Path(args[0])
let scratch = Path(args[1])
let outcomes = run_all(root, scratch)
let failed = [item for item in outcomes if item.message != ""]
for item in outcomes {
  print f"{if item.message == "" { "ok  " } else { "FAIL" }} {item.name}{if item.message == "" { "" } else { ": " + item.message }}"
}
print f"{outcomes.len() - failed.len()} passed, {failed.len()} failed"
exit 1 unless failed.is_empty()
