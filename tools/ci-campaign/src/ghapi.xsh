##! GitHub REST and GraphQL access: a gh or HTTP transport, retries, pagination, and schema-checked replies.

use errors
use jv
use ordered
use pyjson

## The public GitHub API.
export const API_URL = "https://api.github.com"
## The GitHub app ID of Actions.
export const GITHUB_ACTIONS_APP_ID = 15368
## The app ID GitHub uses for a check any app may satisfy.
export const ANY_APP_ID = -1

const PUBLIC_HOST = "github.com"
const ENTERPRISE_REST = "/api/v3"
const API_VERSION = "2022-11-28"
const TIMEOUT_SECONDS = 30
const ATTEMPTS = 3
const MAX_RETRY_DELAY_SECONDS = 60.0
const MAX_REST_PAGES = 100
const MAX_GRAPHQL_PAGES = 20
const GH_AUTH_REQUIRED_EXIT = 4
const RETRYABLE_STATUSES = [429, 500, 502, 503, 504]
const LINK_NEXT = "<([^>]+)>\\s*;\\s*rel=\"next\""
const SAFE_QUOTE = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-~"
const HEX_DIGITS = "0123456789ABCDEF"

## A failure talking to GitHub: the API refused, or the transport failed (transiently or not).
export error GhError = Api | Transient | Permanent

## How requests reach GitHub.
export enum TransportKind: Str {
  GhCli = "gh",
  Http = "http",
}

## A way to send requests to GitHub.
export type Transport = {kind: TransportKind, executable: Str, host: Str, token: Str?, api_url: Str}
## A GitHub reply.
export type Response = {status: Int, headers: Map[Str], body: Str}
## A GitHub client.
export type Client = {transport: Transport, attempts: Int}
## The data and errors of a GraphQL reply.
export type GraphQlResult = {data: Map[Any], errors: List[Str]}
## A check a branch requires.
export type RequiredCheck = {context: Str, app_id: Int?, source: Str}

type UrlParts = {scheme: Str, netloc: Str, hostname: Str, route: Str, query: Str}

## Text with credentials in URLs hidden.
export proc redact(value: Str) -> Str {
  match regex.compile("(https?://)[^/@\\s]+@") {
    Ok(pattern) => pattern.replace(value, with: "$1[redacted]@")
    Err(_) => value
  }
}

proc api_error(message: Str) -> Error {
  GhError.Api(redact(message))
}

proc transport_error(message: Str, transient: Bool) -> Error {
  if transient { GhError.Transient(redact(message)) } else { GhError.Permanent(redact(message)) }
}

## The name a transport records in a receipts bundle.
export pure transport_name(transport: Transport) -> Str {
  match transport.kind {
    GhCli => "gh"
    Http => "http"
  }
}

proc is_digits(text: Str) -> Bool {
  match regex.compile("^[0-9]+$") {
    Ok(pattern) => pattern.matches(text)
    Err(_) => false
  }
}

proc first_of(text: Str, marks: List[Str]) -> Int {
  var best = text.byte_len()
  for mark in marks {
    let at = text.find(mark)
    if at != null and at < best { best = at }
  }
  best
}

proc split_url(url: Str) -> UrlParts {
  var rest = url
  var scheme = ""
  let marker = rest.find("://")
  if marker != null {
    scheme = rest.byte_slice(0, marker).lower()
    rest = rest.byte_slice(marker + 3)
  }
  let fragment = rest.find("#")
  if fragment != null { rest = rest.byte_slice(0, fragment) }
  let authority_end = first_of(rest, ["/", "?"])
  let netloc = rest.byte_slice(0, authority_end)
  let remainder = rest.byte_slice(authority_end)
  let query_at = remainder.find("?")
  var route = remainder
  var query = ""
  if query_at != null {
    route = remainder.byte_slice(0, query_at)
    query = remainder.byte_slice(query_at + 1)
  }
  var host = netloc
  let at_sign = netloc.split("@")
  if at_sign.len() > 1 { host = at_sign[at_sign.len() - 1] }
  var hostname = host
  if host.starts_with("[") {
    let close = host.find("]")
    if close != null { hostname = host.byte_slice(1, close - 1) }
  } else {
    let colon = host.find(":")
    if colon != null { hostname = host.byte_slice(0, colon) }
  }
  UrlParts(scheme: scheme, netloc: netloc, hostname: hostname.lower(), route: route, query: query)
}

proc carries_credentials(url: Str) -> Bool {
  let parts = split_url(url)
  parts.scheme == "https" or (parts.scheme == "http" and parts.hostname in ["127.0.0.1", "::1", "localhost"])
}

## The URL-quoted form of a route segment.
export pure quote(text: Str) -> Str {
  var out = ""
  for position in range(text.byte_len()) {
    let code = text.byte_at(position) ?? 0
    let char = text.byte_slice(position, 1)
    if code < 128 and char in SAFE_QUOTE {
      out += char
    } else {
      out += "%" + HEX_DIGITS.byte_slice(code / 16, 1) + HEX_DIGITS.byte_slice(code % 16, 1)
    }
  }
  out
}

proc trim_slashes(url: Str) -> Str {
  var trimmed = url
  while trimmed.ends_with("/") { trimmed = trimmed.byte_slice(0, trimmed.byte_len() - 1) }
  trimmed
}

pure rest_base(gh_host: Str) -> Str {
  if gh_host == PUBLIC_HOST { API_URL } else { "https://" + gh_host + ENTERPRISE_REST }
}

proc configured_api() -> Result[Str, Error] {
  let api_url = trim_slashes(env.get("GITHUB_API_URL") ?? "")
  let gh_host = (env.get("GH_HOST") ?? "").lower()
  if gh_host == "" { return Ok(if api_url == "" { API_URL } else { api_url }) }
  let named = rest_base(gh_host)
  if api_url != "" and api_url != named {
    return Err(api_error(f"GITHUB_API_URL is {api_url} but GH_HOST selects {named}; unset one"))
  }
  Ok(named)
}

proc host_token(api_url: Str) -> Str? {
  let names = if api_url == API_URL { ["GH_TOKEN", "GITHUB_TOKEN"] } else { ["GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN"] }
  for name in names {
    let token = env.get(name) ?? ""
    if token != "" { return token }
  }
  null
}

## The transport the environment selects: gh when it is installed and can address the API host,
## else HTTP. As in gh, GH_TOKEN and GITHUB_TOKEN belong to github.com; any other host takes
## GH_ENTERPRISE_TOKEN or GITHUB_ENTERPRISE_TOKEN.
export proc default_transport() -> Result[Transport, Error] {
  let api_url = configured_api()?
  let host = if api_url == API_URL { PUBLIC_HOST } else { split_url(api_url).netloc }
  if api_url == rest_base(host) {
    if let Ok(found) = process.which("gh") {
      return Ok(Transport(kind: .GhCli, executable: found.display(), host: host, token: null, api_url: api_url))
    }
  }
  let token = host_token(api_url)
  if token != null and !carries_credentials(api_url) {
    return Err(api_error("refusing to send a GitHub token to " + api_url + "; the API URL must use https"))
  }
  Ok(Transport(kind: .Http, executable: "", host: host, token: token, api_url: api_url))
}

## A client with the default retry budget.
export pure client_for(transport: Transport) -> Client {
  Client(transport: transport, attempts: ATTEMPTS)
}

## A client for the transport the environment selects.
export proc default_client() -> Result[Client, Error] {
  Ok(client_for(default_transport()?))
}

## Whether the reply is a 2xx.
export pure response_ok(response: Response) -> Bool {
  response.status >= 200 and response.status < 300
}

## The reply body as JSON, or null when it is empty.
export proc response_json(response: Response) -> Result[Any, Error] {
  if response.body.trim() == "" { return Ok(null) }
  match pyjson.parse(response.body) {
    Ok(value) => Ok(value)
    Err(_) => Err(api_error("GitHub returned malformed JSON"))
  }
}

proc response_message(response: Response) -> Str {
  match pyjson.parse(response.body) {
    Ok(value) => match jv.as_object(value, "reply") {
      Ok(table) => jv.opt_str_field(table, "message") ?? ""
      Err(_) => ""
    }
    Err(_) => {
      let text = response.body.trim()
      if text.count_chars() > 200 { text[0..200] } else { text }
    }
  }
}

proc status_error(method: Str, route: Str, response: Response) -> Error {
  api_error(f"GitHub {method} {route}: HTTP {response.status}: {response_message(response)}")
}

proc parse_http_response(output: Str) -> Result[Response, Error] {
  var position = 0
  var status = -1
  var headers: Map[Str] = {}
  while true {
    let found = output.find("\n", position)
    if found == null { return Err(api_error("gh returned a truncated HTTP response")) }
    var line = output.byte_slice(position, found - position)
    if line.ends_with("\r") { line = line.byte_slice(0, line.byte_len() - 1) }
    position = found + 1
    if status < 0 {
      let parts = line.split(" ", 2)
      if parts.len() < 2 or !parts[0].starts_with("HTTP/") or !is_digits(parts[1]) {
        return Err(api_error("gh returned an invalid HTTP status line"))
      }
      status = parts[1].parse_int() ?? 0
      continue
    }
    if line == "" { break }
    let colon = line.find(":")
    if colon != null {
      let key = line.byte_slice(0, colon).trim().lower()
      let value = line.byte_slice(colon + 1).trim()
      if key in headers { headers = headers.set(key, (headers.get(key) ?? "") + ", " + value) } else { headers = headers.set(key, value) }
    }
  }
  Ok(Response(status: status, headers: headers, body: output.byte_slice(position)))
}

proc send_gh(transport: Transport, method: Str, route: Str, body: Str?) -> Result[Response, Error] {
  var argv = [transport.executable, "api", "--hostname", transport.host, "--include", "--method", method, route]
  if body != null { argv = argv + ["--input", "-"] }
  let scratch = match fs.tempdir() {
    Ok(root) => root
    Err(failure) => { return Err(transport_error(f"gh api {route} failed: {failure.message}", false)) }
  }
  let directory = scratch.host_path()?
  let input = fp"{directory}/stdin"
  let stdout = fp"{directory}/stdout"
  let stderr = fp"{directory}/stderr"
  input.write(body ?? "")?
  let result = process.run(process.command_argv(argv[0], argv, stdin: input, stdout: stdout, stderr: stderr, timeout: 30s))
  match result {
    Ok(status) => {
      let output = stdout.read_text()?
      if output.starts_with("HTTP/") { return parse_http_response(output) }
      var detail = stderr.read_text()?.trim()
      let code = status.exit_code()?
      if detail == "" { detail = f"gh exited {code}" }
      Err(transport_error(f"gh api {route}: {detail}", code != GH_AUTH_REQUIRED_EXIT))
    }
    Err(ProcessError.Timeout {..}) => Err(transport_error(f"gh api {route} timed out", true))
    Err(failure) => Err(transport_error(f"gh api {route} failed: {failure.message}", false))
  }
}

# GitHub Enterprise serves GraphQL at /api/graphql, beside its /api/v3 REST base.
pure graphql_url(api_url: Str) -> Str {
  if api_url.ends_with(ENTERPRISE_REST) {
    api_url.byte_slice(0, api_url.byte_len() - ENTERPRISE_REST.byte_len()) + "/api/graphql"
  } else {
    api_url + "/graphql"
  }
}

proc send_http(transport: Transport, method: Str, route: Str, body: Str?) -> Result[Response, Error] {
  var headers = [
    {name: "Accept", value: "application/vnd.github+json"},
    {name: "User-Agent", value: "repomod-ghapi"},
    {name: "X-GitHub-Api-Version", value: API_VERSION},
  ]
  let token = transport.token
  if token != null { headers = headers.push({name: "Authorization", value: "Bearer " + token}) }
  var trimmed = route
  while trimmed.starts_with("/") { trimmed = trimmed.byte_slice(1) }
  let url = if trimmed == "graphql" { graphql_url(transport.api_url) } else { transport.api_url + "/" + trimmed }
  let reply = if body != null {
    let sent = headers.push({name: "Content-Type", value: "application/json"})
    net.request({method: method, url: url, headers: sent, body: bytes.from_text(body), timeout: 30s, fail_status: false, redirects: 10})
  } else {
    net.request({method: method, url: url, headers: headers, timeout: 30s, fail_status: false, redirects: 10})
  }
  match reply {
    Ok(found) => {
      var table: Map[Str] = {}
      for header in found.headers {
        let key = header.name.lower()
        if key in table { table = table.set(key, (table.get(key) ?? "") + ", " + header.value) } else { table = table.set(key, header.value) }
      }
      match found.body.utf8() {
        Ok(text) => Ok(Response(status: found.status, headers: table, body: text))
        Err(_) => Err(transport_error(f"GitHub {method} {route}: the reply is not UTF-8", false))
      }
    }
    Err(NetError.Certificate {..}) => Err(transport_error(f"GitHub {method} {route}: certificate verification failed", false))
    Err(failure) => Err(transport_error(f"GitHub {method} {route}: {failure.message}", true))
  }
}

proc send(transport: Transport, method: Str, route: Str, body: Str?) -> Result[Response, Error] {
  match transport.kind {
    GhCli => send_gh(transport, method, route, body)
    Http => send_http(transport, method, route, body)
  }
}

proc retry_delay(response: Response, attempt: Int) -> Float? {
  let secondary = response.status == 403 and ("retry-after" in response.headers or (response.headers.get("x-ratelimit-remaining") ?? "") == "0")
  if !(response.status in RETRYABLE_STATUSES) and !secondary { return null }
  let retry_after = response.headers.get("retry-after") ?? ""
  var delay = 0.25
  for step in range(attempt) { delay = delay * 2.0 }
  if is_digits(retry_after) { delay = retry_after.parse_float() ?? delay }
  if delay <= MAX_RETRY_DELAY_SECONDS { delay } else { null }
}

proc pause(seconds: Float) -> Result[Unit, Error] {
  let millis = (seconds * 1000.0).round()?
  time.sleep(time.millis(millis))
}

## Send a request, retrying transient failures; the final reply is returned whatever its status.
export proc request(client: Client, method: Str, route: Str, body: Str?) -> Result[Response, Error] {
  for attempt in range(client.attempts) {
    let final = attempt == client.attempts - 1
    match send(client.transport, method, route, body) {
      Ok(response) => {
        let delay = retry_delay(response, attempt)
        if delay == null or final { return Ok(response) }
        pause(delay)?
      }
      Err(GhError.Transient {..}) => {
        if final { return send(client.transport, method, route, body) }
        var wait_for = 0.25
        for step in range(attempt) { wait_for = wait_for * 2.0 }
        pause(wait_for)?
      }
      Err(failure) => { return Err(failure) }
    }
  }
  Err(api_error(f"GitHub {method} {route} made no attempt"))
}

## Send a request and fail unless the reply is a 2xx.
export proc call(client: Client, method: Str, route: Str, body: Str?) -> Result[Response, Error] {
  let response = request(client, method, route, body)?
  if !response_ok(response) { return Err(status_error(method, route, response)) }
  Ok(response)
}

## The JSON a GET returns.
export proc get(client: Client, route: Str) -> Result[Any, Error] {
  response_json(call(client, "GET", route, null)?)
}

proc next_path(link: Str, api_url: Str) -> Result[Str?, Error] {
  let pattern = regex.compile(LINK_NEXT)?
  let found = pattern.captures(link)
  if found.len() < 2 { return Ok(null) }
  let target = split_url(found[1])
  let base = split_url(api_url)
  var prefix = base.route
  while prefix.ends_with("/") { prefix = prefix.byte_slice(0, prefix.byte_len() - 1) }
  prefix = prefix + "/"
  if target.scheme != base.scheme or target.netloc != base.netloc or !target.route.starts_with(prefix) {
    return Err(api_error("GitHub returned a pagination link outside the API host"))
  }
  let rest = target.route.byte_slice(prefix.byte_len())
  if target.query != "" { Ok(rest + "?" + target.query) } else { Ok(rest) }
}

## Every page of a GET listing, following next links within the API host.
export proc pages(client: Client, route: Str) -> Result[List[Response], Error] {
  let separator = if "?" in route { "&" } else { "?" }
  var current: Str? = if "per_page=" in route { route } else { route + separator + "per_page=100" }
  var responses: List[Response] = []
  while current != null {
    if responses.len() == MAX_REST_PAGES {
      return Err(api_error(f"GitHub {route}: pagination exceeded {MAX_REST_PAGES} pages"))
    }
    let response = call(client, "GET", current, null)?
    responses = responses.push(response)
    current = next_path(response.headers.get("link") ?? "", client.transport.api_url)?
  }
  Ok(responses)
}

## Run a GraphQL query; the variables are an ordered JSON object.
export proc graphql(client: Client, query: Str, variables: List[pyjson.Token]) -> Result[GraphQlResult, Error] {
  let document = ordered.object([ordered.member("query", ordered.text(query)), ordered.member("variables", variables)])
  let response = call(client, "POST", "graphql", pyjson.render_default(document)?)?
  let value = parse(response_json(response)?, "GraphQLResponse", "GraphQL response")?
  let table = jv.as_object(value, "GraphQL response")?
  let data = jv.member(table, "data")
  let raw_errors = jv.member(table, "errors")
  var messages: List[Str] = []
  if raw_errors != null {
    for item in jv.as_list(raw_errors, "errors")? {
      messages = messages.push(jv.opt_str_field(jv.as_object(item, "error")?, "message") ?? "")
    }
  }
  if data == null {
    let detail = if messages.len() > 0 { messages.join("; ") } else { "GraphQL returned no data" }
    return Err(api_error("GitHub GraphQL: " + detail))
  }
  Ok(GraphQlResult(data: jv.as_object(data, "data")?, errors: messages))
}

const SCHEMAS = [
  "RepositoryOwner; login=str",
  "Repository; id=int; name=str; full_name=str; owner=RepositoryOwner; private=bool; visibility?=str; default_branch=str; archived=bool; fork=bool; html_url=str; allow_auto_merge?=bool",
  "PullRequestBranch; ref=str; sha=str",
  "WorkflowRunPullRequest; number=int; base=PullRequestBranch; head=PullRequestBranch",
  "WorkflowRun; id=int; name=str|null; workflow_id=int; path=str; run_number=int; run_attempt=int; event=str; status=str|null; conclusion=str|null; head_sha=str; head_branch=str|null; created_at=str; updated_at=str; run_started_at=str|null; html_url=str; url=str; pull_requests=[WorkflowRunPullRequest]",
  "WorkflowStep; name=str; number=int; status=str; conclusion=str|null; started_at?=str|null; completed_at?=str|null",
  "WorkflowJob; id=int; run_id=int; run_attempt=int; run_url=str; head_sha=str; name=str; status=str; conclusion=str|null; created_at=str; started_at=str|null; completed_at=str|null; workflow_name?=str|null; labels=[str]; runner_name=str|null; html_url=str|null; steps?=[WorkflowStep]",
  "WorkflowJobs; total_count=int; jobs=[WorkflowJob]",
  "RequiredStatusCheck; context=str; app_id=int|null",
  "ProtectionStatusChecks; enforcement_level?=str; contexts=[str]; checks=[RequiredStatusCheck]",
  "BranchProtectionSummary; enabled=bool; required_status_checks?=ProtectionStatusChecks",
  "Branch; name=str; protected=bool; protection?=BranchProtectionSummary",
  "RulesetStatusCheck; context=str; integration_id?=int|null",
  "RequiredStatusChecksParameters; required_status_checks=[RulesetStatusCheck]; strict_required_status_checks_policy=bool",
  "RequiredStatusChecksRule; type='required_status_checks'; parameters=RequiredStatusChecksParameters; ruleset_id?=int; ruleset_source_type?=str; ruleset_source?=str",
  "BranchRule; type=str; ruleset_id?=int",
  "PageInfo; hasNextPage=bool; endCursor=str|null",
  "RollupApp; databaseId=int|null; slug=str; name=str",
  "RollupWorkflow; name=str",
  "RollupWorkflowRun; databaseId=int|null; runNumber=int; runAttempt=int|null; workflow=RollupWorkflow",
  "RollupCheckSuite; databaseId=int|null; app=RollupApp|null; workflowRun=RollupWorkflowRun|null",
  "RollupCheckRun; __typename='CheckRun'; databaseId=int|null; name=str; status=str; conclusion=str|null; startedAt=str|null; completedAt=str|null; detailsUrl=str|null; checkSuite=RollupCheckSuite|null",
  "RollupActor; __typename=str; login=str",
  "RollupStatusContext; __typename='StatusContext'; context=str; state=str; targetUrl=str|null; createdAt=str; updatedAt=str|null; creator=RollupActor|null",
  "RollupContexts; totalCount=int; pageInfo=PageInfo; nodes=[RollupCheckRun|RollupStatusContext]",
  "StatusCheckRollup; total_count=int; complete=bool; nodes=[RollupCheckRun|RollupStatusContext]",
  "GraphQLError; message=str; path?=[object]|null; type?=str|null",
  "GraphQLResponse; data?={object}|null; errors?=[GraphQLError]|null",
]

type Field = {key: Str, required: Bool, spec: Str}

proc schema_fields(name: Str) -> Result[List[Field], Error] {
  for line in SCHEMAS {
    let parts = line.split("; ")
    if parts[0] != name { continue }
    var fields: List[Field] = []
    for position in range(parts.len() - 1) {
      let item = parts[position + 1]
      let equals = item.find("=")
      if equals == null { return Err(api_error("schema for " + name + " is malformed")) }
      var key = item.byte_slice(0, equals)
      var required = true
      if key.ends_with("?") {
        key = key.byte_slice(0, key.byte_len() - 1)
        required = false
      }
      fields = fields.push(Field(key: key, required: required, spec: item.byte_slice(equals + 1)))
    }
    return Ok(fields)
  }
  Err(api_error("schema " + name + " is not defined"))
}

proc invalid_reply(where: Str, expected: Str) -> Error {
  api_error(f"GitHub returned an invalid {where}: expected {expected}")
}

proc split_union(spec: Str) -> List[Str] {
  var arms: List[Str] = []
  var depth = 0
  var start = 0
  for position in range(spec.byte_len()) {
    let char = spec.byte_slice(position, 1)
    if char == "[" or char == "{" { depth += 1 }
    if char == "]" or char == "}" { depth -= 1 }
    if char == "|" and depth == 0 {
      arms = arms.push(spec.byte_slice(start, position - start))
      start = position + 1
    }
  }
  arms.push(spec.byte_slice(start))
}

proc describe_arm(arm: Str) -> Str {
  if arm == "null" { return "null" }
  if arm.starts_with("[") { return "list" }
  if arm.starts_with("{") { return "dict" }
  arm
}

proc check_arm(value: Any, arm: Str, where: Str) -> Result[Unit, Error] {
  if arm == "object" { return Ok() }
  if arm == "null" {
    if value != null { return Err(invalid_reply(where, "null")) }
    return Ok()
  }
  if arm == "bool" {
    match value.require(Bool) {
      Ok(_) => { return Ok() }
      Err(_) => { return Err(invalid_reply(where, "a boolean")) }
    }
  }
  if arm == "int" {
    match value.require(Int) {
      Ok(_) => { return Ok() }
      Err(_) => { return Err(invalid_reply(where, "an integer")) }
    }
  }
  if arm == "str" {
    match value.require(Str) {
      Ok(_) => { return Ok() }
      Err(_) => { return Err(invalid_reply(where, "a string")) }
    }
  }
  if arm.starts_with("'") {
    let wanted = arm.byte_slice(1, arm.byte_len() - 2)
    match value.require(Str) {
      Ok(text) => {
        if text == wanted { return Ok() }
        return Err(invalid_reply(where, arm))
      }
      Err(_) => { return Err(invalid_reply(where, arm)) }
    }
  }
  if arm.starts_with("[") {
    let inner = arm.byte_slice(1, arm.byte_len() - 2)
    match value.require(List[Any]) {
      Ok(items) => {
        for position in range(items.len()) {
          check_spec(items[position], inner, f"{where}[{position}]")?
        }
        return Ok()
      }
      Err(_) => { return Err(invalid_reply(where, "a list")) }
    }
  }
  if arm.starts_with("{") {
    let inner = arm.byte_slice(1, arm.byte_len() - 2)
    match value.require(Map[Any]) {
      Ok(table) => {
        for key in table.keys() {
          check_spec(jv.member(table, key), inner, f"{where}.{key}")?
        }
        return Ok()
      }
      Err(_) => { return Err(invalid_reply(where, "an object")) }
    }
  }
  match value.require(Map[Any]) {
    Ok(table) => {
      for field in schema_fields(arm)? {
        if field.key in table {
          check_spec(jv.member(table, field.key), field.spec, f"{where}.{field.key}")?
        } else if field.required {
          return Err(invalid_reply(f"{where}.{field.key}", "a value"))
        }
      }
      Ok()
    }
    Err(_) => Err(invalid_reply(where, "an object"))
  }
}

proc check_spec(value: Any, spec: Str, where: Str) -> Result[Unit, Error] {
  let arms = split_union(spec)
  if arms.len() == 1 { return check_arm(value, arms[0], where) }
  for arm in arms {
    match check_arm(value, arm, where) {
      Ok(_) => { return Ok() }
      Err(_) => {}
    }
  }
  Err(invalid_reply(where, [describe_arm(arm) for arm in arms].join(" | ")))
}

## The value when it satisfies the named schema.
export proc parse(value: Any, schema: Str, where: Str) -> Result[Any, Error] {
  check_arm(value, schema, where)?
  Ok(value)
}

## The values of a list when each satisfies the named schema.
export proc parse_list(value: Any, schema: Str, where: Str) -> Result[List[Any], Error] {
  match value.require(List[Any]) {
    Ok(items) => {
      for position in range(items.len()) {
        check_arm(items[position], schema, f"{where}[{position}]")?
      }
      Ok(items)
    }
    Err(_) => Err(api_error(f"GitHub returned an invalid {where}: expected a list"))
  }
}

const ROLLUP_CONTEXT_FIELDS = "totalCount pageInfo { hasNextPage endCursor } nodes { __typename ... on CheckRun { databaseId name status conclusion startedAt completedAt detailsUrl checkSuite { databaseId app { databaseId slug name } workflowRun { databaseId runNumber runAttempt workflow { name } } } } ... on StatusContext { context state targetUrl createdAt updatedAt creator { __typename login } } }"
const ROLLUP_QUERY = "query($owner: String!, $name: String!, $oid: GitObjectID!, $after: String) { repository(owner: $owner, name: $name) { object(oid: $oid) { ... on Commit { statusCheckRollup { contexts(first: 100, after: $after) { " + ROLLUP_CONTEXT_FIELDS + " } } } } } }"

proc repo_path(repository: Str) -> Result[Str, Error] {
  let parts = repository.split("/", 1)
  if parts.len() < 2 or parts[0] == "" or parts[1] == "" or "/" in parts[1] {
    return Err(api_error(f"repository {py_repr(repository)} is not owner/name"))
  }
  Ok("repos/" + quote(parts[0]) + "/" + quote(parts[1]))
}

proc py_repr(text: Str) -> Str {
  let quote_mark = if "'" in text and !("\"" in text) { "\"" } else { "'" }
  quote_mark + text + quote_mark
}

## The repository's metadata.
export proc repository(client: Client, name: Str) -> Result[Map[Any], Error] {
  let value = parse(get(client, repo_path(name)?)?, "Repository", "repository")?
  jv.as_object(value, "repository")
}

## One workflow run.
export proc workflow_run(client: Client, name: Str, run_id: Int) -> Result[Map[Any], Error] {
  let value = parse(get(client, f"{repo_path(name)?}/actions/runs/{run_id}")?, "WorkflowRun", "workflow run")?
  jv.as_object(value, "workflow run")
}

## Every job of a workflow run across attempts.
export proc workflow_jobs(client: Client, name: Str, run_id: Int) -> Result[Map[Any], Error] {
  var jobs: List[Any] = []
  var totals: List[Int] = []
  var ids: List[Int] = []
  for page in pages(client, f"{repo_path(name)?}/actions/runs/{run_id}/jobs?filter=all")? {
    let value = parse(response_json(page)?, "WorkflowJobs", "workflow jobs page")?
    let table = jv.as_object(value, "workflow jobs page")?
    let total = jv.strict_int(jv.member(table, "total_count")) ?? 0
    if !(total in totals) { totals = totals.push(total) }
    for job in jv.as_list(jv.member(table, "jobs"), "jobs")? {
      jobs = jobs.push(job)
      ids = ids.push(jv.strict_int(jv.member(jv.as_object(job, "job")?, "id")) ?? 0)
    }
  }
  if totals.len() != 1 {
    var ascending: List[Int] = []
    for total in totals {
      var placed = false
      var next: List[Int] = []
      for existing in ascending {
        if !placed and total < existing {
          next = next.push(total)
          placed = true
        }
        next = next.push(existing)
      }
      if !placed { next = next.push(total) }
      ascending = next
    }
    let listed = [f"{total}" for total in ascending].join(", ")
    return Err(api_error(f"workflow run {run_id} jobs pages disagree on total_count: [{listed}]"))
  }
  let total = totals[0]
  var distinct: List[Int] = []
  for id in ids {
    if !(id in distinct) { distinct = distinct.push(id) }
  }
  if jobs.len() != total or distinct.len() != jobs.len() {
    return Err(api_error(f"workflow run {run_id} returned {jobs.len()} jobs for total_count {total}"))
  }
  Ok({total_count: total, jobs: jobs})
}

proc path_of(value: Any, keys: List[Str]) -> Any {
  var current = value
  for key in keys {
    match current.require(Map[Any]) {
      Ok(table) => { current = jv.member(table, key) }
      Err(_) => { return null }
    }
  }
  current
}

## The status check rollup of a commit, paging through every context.
export proc status_check_rollup(client: Client, name: Str, sha: Str) -> Result[Map[Any], Error] {
  let halves = name.split("/", 1)
  let owner = halves[0]
  let repository_name = if halves.len() > 1 { halves[1] } else { "" }
  var nodes: List[Any] = []
  var after: Str? = null
  var total = 0
  for step in range(MAX_GRAPHQL_PAGES) {
    let variables = ordered.object([
      ordered.member("owner", ordered.text(owner)),
      ordered.member("name", ordered.text(repository_name)),
      ordered.member("oid", ordered.text(sha)),
      ordered.member("after", ordered.maybe_text(after)),
    ])
    let result = graphql(client, ROLLUP_QUERY, variables)?
    if result.errors.len() > 0 { return Err(api_error("GitHub GraphQL: " + result.errors.join("; "))) }
    let found = path_of(result.data, ["repository", "object"])
    match found.require(Map[Any]) {
      Ok(commit) => {
        let rollup = jv.member(commit, "statusCheckRollup")
        if rollup == null { return Ok({total_count: 0, complete: true, nodes: []}) }
        let page = parse(path_of(rollup, ["contexts"]), "RollupContexts", "status check rollup")?
        let table = jv.as_object(page, "status check rollup")?
        total = jv.strict_int(jv.member(table, "totalCount")) ?? 0
        nodes = nodes + jv.as_list(jv.member(table, "nodes"), "nodes")?
        let info = jv.as_object(jv.member(table, "pageInfo"), "pageInfo")?
        let more = (jv.member(info, "hasNextPage")).require(Bool) ?? false
        if !more { return Ok({total_count: total, complete: nodes.len() == total, nodes: nodes}) }
        after = jv.opt_str_field(info, "endCursor")
        if after == null or after == "" {
          return Err(api_error("GitHub returned an invalid status check pagination cursor"))
        }
      }
      Err(_) => { return Err(api_error(f"GitHub did not return commit {sha} in {name}")) }
    }
  }
  Ok({total_count: total, complete: false, nodes: nodes})
}

## One branch with its protection summary.
export proc branch(client: Client, name: Str, branch_name: Str) -> Result[Map[Any], Error] {
  let value = parse(get(client, f"{repo_path(name)?}/branches/{quote(branch_name)}")?, "Branch", "branch")?
  jv.as_object(value, "branch")
}

## The rules that apply to a branch.
export proc branch_rules(client: Client, name: Str, branch_name: Str) -> Result[List[Any], Error] {
  var rules: List[Any] = []
  for page in pages(client, f"{repo_path(name)?}/rules/branches/{quote(branch_name)}")? {
    rules = rules + parse_list(response_json(page)?, "BranchRule", "branch rules")?
  }
  Ok(rules)
}

## The checks a branch requires, from its rulesets and its protection, each once.
export proc required_checks(rules: List[Any], protection: Map[Any]) -> Result[List[RequiredCheck], Error] {
  var found: List[RequiredCheck] = []
  for index in range(rules.len()) {
    let rule = jv.as_object(rules[index], "branch rule")?
    if jv.opt_str_field(rule, "type") == "required_status_checks" {
      let _ = parse(rules[index], "RequiredStatusChecksRule", f"branch rules[{index}]")?
      let parameters = jv.as_object(jv.member(rule, "parameters"), "parameters")?
      for check in jv.as_list(jv.member(parameters, "required_status_checks"), "checks")? {
        let entry = jv.as_object(check, "check")?
        found = found.push(RequiredCheck(context: jv.opt_str_field(entry, "context") ?? "", app_id: jv.strict_int(jv.member(entry, "integration_id")), source: "ruleset"))
      }
    }
  }
  let summary = jv.member(protection, "protection")
  if summary != null {
    let summary_table = jv.as_object(summary, "protection")?
    let status_checks = jv.member(summary_table, "required_status_checks")
    let enabled = (jv.member(summary_table, "enabled")).require(Bool) ?? false
    if enabled and status_checks != null {
      let checks_table = jv.as_object(status_checks, "required status checks")?
      if jv.opt_str_field(checks_table, "enforcement_level") != "off" {
        var listed: List[Str] = []
        for check in jv.as_list(jv.member(checks_table, "checks"), "checks")? {
          let entry = jv.as_object(check, "check")?
          let context = jv.opt_str_field(entry, "context") ?? ""
          listed = listed.push(context)
          found = found.push(RequiredCheck(context: context, app_id: jv.strict_int(jv.member(entry, "app_id")), source: "protection"))
        }
        for context in jv.as_str_list(jv.member(checks_table, "contexts"), "contexts")? {
          if !(context in listed) { found = found.push(RequiredCheck(context: context, app_id: null, source: "protection")) }
        }
      }
    }
  }
  var unique: List[RequiredCheck] = []
  for item in found {
    let app: Int? = if item.app_id == ANY_APP_ID { null } else { item.app_id }
    var seen = false
    for kept in unique {
      if kept.context == item.context and kept.app_id == app { seen = true }
    }
    if !seen { unique = unique.push(RequiredCheck(context: item.context, app_id: app, source: item.source)) }
  }
  Ok(unique)
}
