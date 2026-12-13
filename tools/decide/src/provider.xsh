##! Calls to Cloudflare Workers AI, through explicit REST credentials or the authenticated cf CLI, with every failure mapped to a stable reason.

use request
use wire

## The bound on one REST request.
export const REQUEST_TIMEOUT = 10s

## The bound on one cf CLI request.
export const CF_TIMEOUT = 15s

## A provider answer that uses this many tokens or more leaves no usable context.
export const CONTEXT_WINDOW_TOKENS = 24576

const ACCOUNT_ID = rx"^[A-Fa-f0-9]{32}$"

## One HTTP header.
export type Header = {name: Str, value: Str}

## The status and the body, which stays empty for a redirect.
export type HttpResponse = {status: Int, body: Bytes}

## Where a decision goes. mode is "live" for the network or cf, "fixed" for an offline stand-in that answers every call with response, and "unreachable" for one that fails every call with the reason in failure.
export type Transport = {mode: Str, response: HttpResponse, failure: Str}

## The real network and cf.
export pure live() -> Transport {
  Transport(mode: "live", response: HttpResponse(status: 0, body: b""), failure: "")
}

## An offline stand-in answering every call with one response.
export pure fixed(status: Int, body: Bytes) -> Transport {
  Transport(mode: "fixed", response: HttpResponse(status: status, body: body), failure: "")
}

## An offline stand-in failing every call with one stable reason.
export pure unreachable(reason: Str) -> Transport {
  Transport(mode: "unreachable", response: HttpResponse(status: 0, body: b""), failure: reason)
}

type Exchange = {failure: Str, response: HttpResponse}

## Round to a number of decimal places, as Python's round does for the values reported here.
export proc round_to(value: Float, places: Int) -> Result[Float, Error] {
  var scale = 1.0
  for place in range(places) { scale = scale * 10.0 }
  Ok(((value * scale).round()?).float() / scale)
}

## Milliseconds between two monotonic readings in nanoseconds, to three places.
export proc elapsed_ms(start: Int, end: Int) -> Result[Float, Error] {
  round_to((end - start).float() / 1000000.0, 3)
}

## An outcome with a status and one reason.
export proc outcome(status: Str, reason: Str) -> Map[Any] {
  let found: Map[Any] = {}
  found.set("status", status).set("reason", reason)
}

## The Workers AI REST address of a model for an account.
export pure endpoint(account_id: Str, model: Str) -> Str {
  f"https://api.cloudflare.com/client/v4/accounts/{account_id}/ai/run/{request.MODEL_ID}"
}

## Whether REST credentials are present and well formed. Secret values are never part of the answer.
export proc config_status(variables: Map[Str]) -> Map[Any] {
  var missing: List[Str] = []
  for name in ["CLOUDFLARE_ACCOUNT_ID", "CLOUDFLARE_API_TOKEN"] {
    if (variables.get(name) ?? "").trim() == "" { missing = missing.push(name) }
  }
  if !missing.is_empty() {
    return outcome("unavailable", "missing_configuration").set("missing", missing)
  }
  let token = variables.get("CLOUDFLARE_API_TOKEN") ?? ""
  let bad_token = "\r" in token or "\n" in token or "\u{0}" in token
  if !ACCOUNT_ID.matches((variables.get("CLOUDFLARE_ACCOUNT_ID") ?? "").trim()) or bad_token {
    return outcome("unavailable", "invalid_configuration")
  }
  outcome("ok", "configured").remove("reason").set("configured", true)
}

pure numeric_codes(body: Bytes) -> List[Int] {
  return [] when body.len() > request.MAX_RESPONSE_BYTES
  let text = body.utf8() ?? ""
  let envelope = json.decode(text) ?? null
  let listed = wire.as_list(wire.get(wire.as_map(envelope), "errors"))
  var codes: List[Int] = []
  for item in listed {
    let code = wire.get(wire.as_map(item), "code")
    if wire.is_int(code) { codes = codes.push(code.require(Int) ?? 0) }
  }
  codes
}

## The stable reason for a non-success HTTP answer.
export pure provider_error_reason(response: HttpResponse) -> Str {
  let codes = numeric_codes(response.body)
  if 3036 in codes { return "quota_exhausted" }
  if 3040 in codes { return "capacity" }
  if 5035 in codes { return "paid_plan_required" }
  if response.status == 401 or response.status == 403 { return "authentication" }
  if response.status == 408 or 3007 in codes or 3008 in codes { return "timeout" }
  if response.status == 429 { return "rate_limited" }
  "provider_failure"
}

## The stable reason for a failed network request, with no detail of the failure.
export pure net_reason(failure: Error) -> Str {
  if failure is NetError.Dns { return "dns_error" }
  if failure is NetError.Timeout or failure is NetError.ConnectTimeout { return "timeout" }
  if failure is NetError.Tls or failure is NetError.Certificate or failure is NetError.TrustStore { return "tls_error" }
  if failure is NetError.Other and failure.message.starts_with("response body exceeds") { return "invalid_provider_response" }
  "network_error"
}

## POST one request without following redirects or forwarding credentials; a redirect answer carries no body.
export proc post(url: Str, headers: List[Header], body: Bytes, timeout: Duration) -> Result[HttpResponse, Error] {
  let sent = net.request({url: url, method: "POST", headers: headers, body: body, timeout: timeout, redirects: 0, redirect_limit: "return", max_body_bytes: request.MAX_RESPONSE_BYTES + 1})?
  let redirect = sent.status >= 300 and sent.status < 400
  Ok(HttpResponse(status: sent.status, body: if redirect { b"" } else { sent.body }))
}

proc exchange(transport: Transport, url: Str, headers: List[Header], body: Bytes) -> Exchange {
  let none = HttpResponse(status: 0, body: b"")
  return Exchange(failure: "", response: transport.response) when transport.mode == "fixed"
  return Exchange(failure: transport.failure, response: none) when transport.mode == "unreachable"
  match post(url, headers, body, REQUEST_TIMEOUT) {
    Ok(response) => Exchange(failure: "", response: response)
    Err(failure) => Exchange(failure: net_reason(failure), response: none)
  }
}

proc invalid_outcome(failure: Error) -> Map[Any] {
  outcome("invalid", if failure is wire.InvalidInput.Reason { failure.message } else { "invalid_input" })
}

proc used_tokens(result: Any) -> Int {
  let usage = wire.as_map(wire.get(wire.as_map(result), "usage"))
  (wire.get(usage, "input_tokens").require(Int) ?? 0) + (wire.get(usage, "output_tokens").require(Int) ?? 0)
}

proc accepted(req: request.Request, model: Str, result: Any, elapsed: Float) -> Map[Any] {
  match request.validate_result(request.questions_of(req), model, result) {
    Err(_) => return outcome("unavailable", "invalid_provider_response")
    Ok(_) => {}
  }
  if used_tokens(result) >= CONTEXT_WINDOW_TOKENS { return outcome("unavailable", "context_limit") }
  outcome("ok", "").remove("reason").set("result", result).set("elapsed_ms", elapsed)
}

proc settle(req: request.Request, model: Str, response: HttpResponse, elapsed: Float) -> Map[Any] {
  if response.body.len() > request.MAX_RESPONSE_BYTES { return outcome("unavailable", "invalid_provider_response") }
  if response.status != 200 { return outcome("unavailable", provider_error_reason(response)) }
  let envelope = match wire.parse_json_bytes(response.body) {
    Ok(decoded) => decoded
    Err(_) => { return outcome("unavailable", "invalid_provider_response") }
  }
  let fields = wire.as_map(envelope)
  let shaped = wire.has_keys(fields, ["success", "errors", "messages", "result"]) and wire.is_bool(wire.get(fields, "success")) and wire.is_list(wire.get(fields, "errors")) and wire.is_list(wire.get(fields, "messages"))
  if !shaped { return outcome("unavailable", "invalid_provider_response") }
  if wire.get(fields, "success") != true or !wire.as_list(wire.get(fields, "errors")).is_empty() {
    return outcome("unavailable", provider_error_reason(response))
  }
  accepted(req, model, wire.get(fields, "result"), elapsed)
}

## Ask one question set over REST, failing open: every problem is a status and a reason, never a detail.
export proc run_decision(req: request.Request, model: Str, variables: Map[Str], transport: Transport) -> Result[Map[Any], Error] {
  let body = match request.validate_request(req.value) {
    Err(failure) => { return Ok(invalid_outcome(failure)) }
    Ok(_) => match request.request_body(req, model) {
      Err(failure) => { return Ok(invalid_outcome(failure)) }
      Ok(encoded) => encoded
    }
  }
  let configuration = config_status(variables)
  if wire.get(configuration, "status") != "ok" { return Ok(configuration) }
  let headers = [
    Header(name: "Authorization", value: "Bearer " + (variables.get("CLOUDFLARE_API_TOKEN") ?? "")),
    Header(name: "Content-Type", value: "application/json"),
  ]
  let url = endpoint((variables.get("CLOUDFLARE_ACCOUNT_ID") ?? "").trim(), model)
  let start = time.monotonic()?
  let answer = exchange(transport, url, headers, body)
  let elapsed = elapsed_ms(start, time.monotonic()?)?
  return Ok(outcome("unavailable", answer.failure)) when answer.failure != ""
  Ok(settle(req, model, answer.response, elapsed))
}

## Ask through the authenticated cf CLI, keeping the request off argv and the file system.
export proc run_cf_decision(req: request.Request, model: Str, executable: Str?, timeout: Duration) -> Result[Map[Any], Error] {
  let body = match request.validate_request(req.value) {
    Err(failure) => { return Ok(invalid_outcome(failure)) }
    Ok(_) => match request.request_body(req, model) {
      Err(failure) => { return Ok(invalid_outcome(failure)) }
      Ok(encoded) => encoded
    }
  }
  let found = match executable {
    null => match process.which("cf") {
      Ok(located) => located.display()
      Err(_) => { return Ok(outcome("unavailable", "missing_configuration")) }
    }
    else => executable ?? ""
  }
  let start = time.monotonic()?
  let ran = try run.capture --bytes --timeout=timeout $found ai run $request.MODEL_ID --body "@/dev/stdin" < body
  let elapsed = elapsed_ms(start, time.monotonic()?)?
  let process_result = match ran {
    Ok(captured) => captured
    Err(failure) => {
      return Ok(outcome("unavailable", if failure is ProcessError.Timeout { "timeout" } else { "cf_cli_unavailable" }))
    }
  }
  if !process_result.status.exited_with(0) { return Ok(outcome("unavailable", "cf_cli_failure")) }
  if process_result.stdout.len() > request.MAX_RESPONSE_BYTES { return Ok(outcome("unavailable", "invalid_provider_response")) }
  let result = match wire.parse_json_bytes(process_result.stdout) {
    Ok(decoded) => decoded
    Err(_) => { return Ok(outcome("unavailable", "invalid_provider_response")) }
  }
  Ok(accepted(req, model, result, elapsed))
}

## Explicit REST credentials take precedence over cf; only a missing configuration on the live path falls back to cf.
export proc run_decision_auto(req: request.Request, model: Str, variables: Map[Str], transport: Transport, executable: Str?) -> Result[Map[Any], Error] {
  let status = config_status(variables)
  if wire.get(status, "status") == "ok" or wire.get(status, "reason") != "missing_configuration" or transport.mode != "live" {
    return run_decision(req, model, variables, transport)
  }
  run_cf_decision(req, model, executable, CF_TIMEOUT)
}

## Report local readiness without a request or any secret.
export proc doctor(variables: Map[Str]) -> Map[Any] {
  let status = config_status(variables)
  if wire.get(status, "reason") == "missing_configuration" and process.which("cf") is Ok(_) {
    return outcome("ok", "").remove("reason").set("mode", "cf_cli").set("authenticated", "unverified")
  }
  status
}
