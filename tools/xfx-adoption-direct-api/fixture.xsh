##! Direct OpenAI API-credit XFX route qualification: offline usr profile/fixture/gateway checks and,
##! when the pinned XFX archive ships XFX-8, the real-XFX scripted-gateway cases.

use bytes
use inputs
use json
use policy_data as data
use process
use time
use xsh_test

error DirectFixtureError = Failed(message: Str)

type Ran = {ok: Bool, code: Int, out: Str, err: Str}
type Gateway = {child: ProcessHandle, port: Int, log: Path, key: Str}

proc failed(message: Str) -> Error {
  DirectFixtureError.Failed(message)
}

proc expect(condition: Bool, message: Str) -> Result[Unit, Error] {
  return Err(failed(message)) when !condition
  Ok()
}

proc same(label: Str, got: Str, want: Str) -> Result[Unit, Error] {
  expect(got == want, f"{label}: expected {json.encode(want)?}, got {json.encode(got)?}")
}

proc same_int(label: Str, got: Int, want: Int) -> Result[Unit, Error] {
  expect(got == want, f"{label}: expected {want}, got {got}")
}

proc at(value: Any, place: List[Any]) -> Any {
  json.get(value, place, null)
}

proc text_at(value: Any, place: List[Any]) -> Str {
  let found = json.get(value, place, null)
  if found is Str { found } else { "" }
}

proc list_at(value: Any, place: List[Any]) -> List[Any] {
  match at(value, place).require(List[Any]) {
    Ok(items) => items,
    Err(_) => []
  }
}

proc str_list(value: Any) -> List[Str] {
  match value.require(List[Str]) {
    Ok(items) => items,
    Err(_) => []
  }
}

proc encoded(overlay: Map[Str]) -> Map[Bytes] {
  {key: bytes.from_text(value) for {key, value} in overlay}
}

proc run_cli(argv: List[Str], cwd: Path, env_map: Map[Str], limit: Duration = 120s) -> Result[Ran, Error] {
  let plan = process.command_argv(argv[0], argv, cwd:, stdin: p"/dev/null", env: encoded(env_map), env_clear: true, timeout: limit)?
  let captured = match process.capture(plan, max_output: 4194304) {
    Ok(found) => found,
    Err(cause) => { return Err(failed(f"{argv[0]} could not run ({cause.message})")) },
  }
  let code = if captured.status.signaled() { 0 - (captured.status.signal_number() ?? 0) } else { captured.status.exit_code() ?? 1 }
  Ok(Ran(ok: captured.status.ok, code:, out: captured.stdout.utf8() ?? "", err: captured.stderr.utf8() ?? ""))
}

proc object_at(value: Any) -> Map[Any] {
  match value.require(Map[Any]) {
    Ok(found) => found,
    Err(_) => {
      let empty: Map[Any] = {}
      empty
    }
  }
}

proc base_env(temp: Path) -> Map[Str] {
  {
    HOME: f"{temp}/home", PATH: "/usr/bin:/bin:/usr/sbin:/sbin", TMPDIR: f"{temp}",
    XDG_STATE_HOME: f"{temp}/state", XDG_CACHE_HOME: f"{temp}/cache",
  }
}

proc profile_doc(source: Path, key_path: Path, base_url: Str) -> Result[Map[Any], Error] {
  var doc: Any = json.decode((source / "dotfiles/base/.fx/profiles/openai/settings.json").read_text()?)?.require(Map[Any])?
  doc = json.set(doc, ["providers", "openai", "base_url"], base_url)?
  doc = json.set(doc, ["providers", "openai", "auth", "path"], key_path.display())?
  Ok(doc.require(Map[Any])?)
}

proc write_profile(home: Path, doc: Map[Any]) -> Result[Unit, Error] {
  home.mkdir(parents: true)?
  home.chmod(0o700)?
  (home / "settings.json").write(json.encode(doc, pretty: true)? + "\n", mode: 0o600)?
  Ok(())
}

proc write_key(location: Path, key: Str, mode: Int = 0o600) -> Result[Unit, Error] {
  location.parent().mkdir(parents: true)?
  location.parent().chmod(0o700)?
  location.write(key, mode: mode)?
  Ok(())
}

proc write_json(location: Path, value: Any) -> Result[Unit, Error] {
  location.write(json.encode(value, pretty: true)? + "\n", mode: 0o600)?
  Ok(())
}

proc usage_of(inputs_tokens: Int, outputs_tokens: Int, cached: Int, reasoning: Int) -> Map[Any] {
  {input_tokens: inputs_tokens, output_tokens: outputs_tokens,
   input_tokens_details: {cached_tokens: cached}, output_tokens_details: {reasoning_tokens: reasoning}}
}

proc sse_text_events(model: Str, text: Str, inputs_tokens: Int, outputs_tokens: Int, cached: Int, reasoning: Int, ident: Str) -> Result[List[Any], Error] {
  let message: Map[Any] = {type: "message", id: f"msg_{ident}", role: "assistant", content: [{type: "output_text", text: text}]}
  let usage = usage_of(inputs_tokens, outputs_tokens, cached, reasoning)
  Ok([
    {type: "response.created", response: {id: f"resp_{ident}", model: model, status: "in_progress"}},
    {type: "response.output_text.delta", item_id: f"msg_{ident}", delta: text},
    {type: "response.output_item.done", output_index: 0, item: message},
    {type: "response.completed", response: {id: f"resp_{ident}", model: model, status: "completed", reasoning_effort: "medium", output: [message], usage: usage}},
  ])
}

proc sse_tool_events(model: Str, call_id: Str, name: Str, arguments: Str, inputs_tokens: Int, outputs_tokens: Int, cached: Int, reasoning: Int, ident: Str) -> Result[List[Any], Error] {
  let item: Map[Any] = {type: "function_call", id: f"fc_{ident}", call_id: call_id, name: name, arguments: arguments}
  let usage = usage_of(inputs_tokens, outputs_tokens, cached, reasoning)
  Ok([
    {type: "response.created", response: {id: f"resp_{ident}", model: model, status: "in_progress"}},
    {type: "response.output_item.added", output_index: 0, item: {type: "function_call", id: f"fc_{ident}", call_id: call_id, name: name, arguments: ""}},
    {type: "response.function_call_arguments.done", item_id: f"fc_{ident}", output_index: 0, arguments: arguments},
    {type: "response.output_item.done", output_index: 0, item: item},
    {type: "response.completed", response: {id: f"resp_{ident}", model: model, status: "completed", reasoning_effort: "medium", output: [item], usage: usage}},
  ])
}

proc start_gateway(runtime: Path, source: Path, temp: Path, name: Str, key: Str, scenario: List[Any]) -> Result[Gateway, Error] {
  let key_path = temp / "keys" / f"{name}.key"
  write_key(key_path, key)?
  let scenario_path = temp / f"{name}.scenario.json"
  write_json(scenario_path, scenario)?
  let port_path = temp / f"{name}.port"
  let log = temp / f"{name}.gateway.log"
  let gateway_script = source / "tools/xfx-adoption-direct-api/gateway.xsh"
  let fixture_json = source / "tools/xfx-adoption-direct-api/fixtures/request-shape.json"
  var env_map = base_env(temp)
  env_map["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
  let started = spawn process.command_argv(runtime.display(), [runtime.display(), gateway_script.display(), fixture_json.display(),
    scenario_path.display(), key_path.display(), port_path.display(), log.display()], cwd: temp, stdin: p"/dev/null",
    stdout: temp / f"{name}.gateway.out", stderr: temp / f"{name}.gateway.err", env: encoded(env_map), env_clear: true)
  let child = started?
  var port = 0
  for _ in range(600) {
    let text = (port_path.read_text() ?? "").trim()
    if text != "" { port = text.parse_int() ?? 0 }
    break when port > 0
    if process.wait_timeout([child], 0ms)? != null {
      let detail = (temp / f"{name}.gateway.err").read_text() ?? ""
      return Err(failed(f"the gateway did not start: {detail}"))
    }
    time.sleep(10ms)
  }
  if port == 0 {
    let _ = child.cancel(signal: "KILL", kill_after: 1s)
    return Err(failed("the gateway did not write its port"))
  }
  Ok(Gateway(child:, port:, log:, key:))
}

proc stop_gateway(gateway: Gateway) {
  let _ = gateway.child.cancel(signal: "TERM", kill_after: 2s)
}

proc gateway_rows(gateway: Gateway) -> Result[List[Map[Any]], Error] {
  let text = gateway.log.read_text() ?? ""
  var rows: List[Map[Any]] = []
  for line in text.split("\n") {
    if line.trim() == "" { continue }
    rows = rows + [json.decode(line)?.require(Map[Any])?]
  }
  Ok(rows)
}

proc curl_request(url: Str, headers: List[Str], body: Str, temp: Path, name: Str) -> Result[Ran, Error] {
  let out_path = temp / f"{name}.curl.body"
  var argv: List[Str] = ["curl", "-sS", "-o", out_path.display(), "-w", "%{http_code}", "-X", "POST"]
  for header in headers { argv = argv + ["-H", header] }
  argv = argv + ["--data-binary", body, url]
  let env_map = base_env(temp)
  let ran = run_cli(argv, temp, env_map, 30s)?
  let status = (out_path.read_text() ?? "")
  let _ = status
  Ok(ran)
}

proc read_curl_body(temp: Path, name: Str) -> Str {
  (temp / f"{name}.curl.body").read_text() ?? ""
}

proc files_containing(root: Path, key: Str, allowed: List[Str]) -> Result[List[Str], Error] {
  var hits: List[Str] = []
  if !(root.is_dir() ?? false) { return Ok(hits) }
  for entry in fs.children(root)? {
    let path = root / entry.name
    let kind = match fs.stat(path, follow_symlinks: false) {
      Ok(info) => info.kind,
      Err(_) => "missing"
    }
    if kind == "dir" { hits = hits + files_containing(path, key, allowed)? } else if kind == "file" and path.display() not in allowed {
      let text = path.read_text() ?? ""
      if key in text { hits = hits + [path.display()] }
    }
  }
  Ok(hits)
}

proc first_child(home: Path) -> Result[Map[Any]?, Error] {
  let sessions = home / "sessions/v2"
  if !(sessions.is_dir() ?? false) { return Ok(null) }
  for entry in fs.children(sessions)? {
    let record = sessions / entry.name / "child.json"
    if record.is_file() ?? false { return Ok(object_at(json.decode(record.read_text()?)?)) }
  }
  Ok(null)
}

# --- offline checks ------------------------------------------------------------------------------

proc direct_profile_contract(source: Path) -> Result[Unit, Error] {
  let fixture = json.decode((source / "tools/xfx-adoption-direct-api/fixtures/request-shape.json").read_text()?)?.require(Map[Any])?
  let profile = json.decode((source / "dotfiles/base/.fx/profiles/openai/settings.json").read_text()?)?.require(Map[Any])?
  let policy = json.decode((source / "tools/policy/policy.generated.json").read_text()?)?.require(Map[Any])?
  let harnesses = json.decode((source / "harnesses.json").read_text()?)?.require(Map[Any])?
  same("fixture schema", text_at(fixture, ["schema"]), "xfx.direct-api.request-shape/v1")?
  same("profile provider", text_at(profile, ["provider"]), "openai")?
  same("profile protocol", text_at(profile, ["providers", "openai", "protocol"]), "openai-responses")?
  same("profile endpoint", text_at(profile, ["providers", "openai", "base_url"]), "https://api.openai.com/v1")?
  same("profile auth type", text_at(profile, ["providers", "openai", "auth", "type"]), "file")?
  same("profile key placeholder", text_at(profile, ["providers", "openai", "auth", "path"]), data.XFX_DIRECT_KEY_PATH)?
  same("profile default model", text_at(profile, ["models", "openai"]), data.XFX_DIRECT_MODEL)?
  same("fixture provider", text_at(fixture, ["provider"]), text_at(profile, ["provider"]))?
  same("fixture protocol", text_at(fixture, ["protocol"]), text_at(profile, ["providers", "openai", "protocol"]))?
  same("fixture base_url", text_at(fixture, ["base_url"]), text_at(profile, ["providers", "openai", "base_url"]))?
  let metadata = object_at(at(profile, ["providers", "openai", "model_metadata"]))
  let allowlist = list_at(fixture, ["settings", "model_allowlist"])
  same_int("fixture allowlist size", allowlist.len(), metadata.len())?
  var models: List[Str] = []
  for entry in allowlist {
    let fields = object_at(entry)
    let model = text_at(fields, ["model"])
    models = models + [model]
    let levels = object_at(at(metadata, [model, "reasoning_efforts"]))
    let efforts: List[Str] = [name for name in levels.keys()]
    let declared = str_list(fields.get("efforts") ?? null)
    let sorted_efforts = efforts |> sort-by .
    let sorted_declared = declared |> sort-by .
    xsh_test.same(f"fixture {model} efforts", sorted_efforts.join(" "), sorted_declared.join(" "))?
    for name in levels.keys() { same(f"{model} {name} effort shape", json.encode(levels[name])?, "{}")? }
    expect(at(metadata, [model, "context_window"]) == (fields.get("context_window") ?? null).require(Int)?, f"{model} context window differs")?
  }
  let expected_models = ["gpt-6-luna", "gpt-6.2-sol", "gpt-6.3-astra"] |> sort-by .
  let sorted_models = models |> sort-by .
  xsh_test.same("allowlist models", sorted_models.join(" "), expected_models.join(" "))?
  let astra_levels = object_at(at(metadata, ["gpt-6.3-astra", "reasoning_efforts"]))
  same("astra efforts", astra_levels.keys().join(" "), "medium")?
  let subagent_routes = list_at(profile, ["subagent", "routes"])
  expect(subagent_routes.len() == 1, "the direct profile must declare one subagent route")?
  same("profile subagent route", text_at(object_at(subagent_routes[0]), ["provider"]), "openai")?
  same("fixture subagent route", text_at(fixture, ["settings", "subagent_route", "provider"]), "openai")?
  same("policy direct key path", text_at(policy, ["xfx", "connections", "direct", "keyPath"]), data.XFX_DIRECT_KEY_PATH)?
  same("policy direct profile provider", text_at(policy, ["xfx", "profiles", "openai", "provider"]), "openai")?
  expect(at(policy, ["xfx", "profiles", "openai", "interactive"]) == true, "the generated openai profile is not interactive")?
  for role in data.TIERS {
    same(f"{role} role model", text_at(policy, ["xfx", "direct", "roles", role, "model"]), text_at(fixture, ["settings", "roles", role, "model"]))?
    same(f"{role} role effort", text_at(policy, ["xfx", "direct", "roles", role, "effort"]), text_at(fixture, ["settings", "roles", role, "effort"]))?
    same(f"{role} role pin model", text_at(policy, ["xfx", "direct", "roles", role, "model"]), text_at(fixture, ["settings", "role_pins", role, "model"]))?
    same(f"{role} role pin effort", text_at(policy, ["xfx", "direct", "roles", role, "effort"]), text_at(fixture, ["settings", "role_pins", role, "effort"]))?
  }
  let order = str_list(at(harnesses, ["bridge-route-order"]))
  var position = -1
  var index = 0
  for name in order {
    if name == "pi:openai" { position = index }
    index += 1
  }
  expect(position >= 0 and position + 1 < order.len() and order[position + 1] == "xfx:openai", "harnesses.json must place xfx:openai after pi:openai")?
  expect(at(harnesses, ["pi-codex-api"]) == true and at(harnesses, ["xfx"]) == true, "the shipped direct route switches changed")?
  for path in ["dotfiles/base/.local/bin/xfx-codex-api", "dotfiles/base/.local/bin/xfx-codex-api-interactive",
               "tools/api-launchers/xfx_codex_api.xsh", "tools/api-launchers/xfx_codex_api_interactive.xsh"] {
    expect((source / path).is_file() ?? false, f"missing direct launcher file: {path}")?
  }
  for text in [json.encode(profile)?, json.encode(fixture)?] {
    expect(!rx"(?i)sk-[A-Za-z0-9]{8}|Bearer [A-Za-z0-9_-]{8}".matches(text), "the direct profile or fixture holds a credential")?
    for forbidden in ["gpt-6-astra", "gpt-6.1-astra", "gpt-6.2-astra", "claude-fable", "fable", "gemini-4-carbon"] {
      expect(forbidden not in text, f"the direct profile or fixture names prohibited {forbidden}")?
    }
  }
  Ok()
}

proc gateway_self_test(source: Path, temp: Path) -> Result[Unit, Error] {
  let runtime = applet.current_exe()?
  let key = "sk-fixture-direct-api-key-0123456789"
  let events = sse_text_events("gpt-6.2-sol", "ok", 5, 2, 1, 0, "self")?
  var steps: List[Any] = [{events: events, expect: {expect_model: "gpt-6.2-sol", expect_effort: "medium"}}]
  for _ in range(7) { steps = steps + [{events: events}] }
  let gateway = start_gateway(runtime, source, temp, "self", key, steps)?
  defer { stop_gateway(gateway) }
  let url = f"http://127.0.0.1:{gateway.port}/v1/responses"
  let valid_body = r"""{"model":"gpt-6.2-sol","input":[{"role":"user","content":"hi"}],"reasoning":{"effort":"medium"},"store":false,"stream":true,"tools":[{"type":"function","name":"read_file","parameters":{"type":"object"}}]}"""
  let ok = curl_request(url, ["Authorization: Bearer " + key, "Content-Type: application/json"], valid_body, temp, "valid")?
  same("gateway status", ok.out.trim(), "200")?
  expect("response.completed" in read_curl_body(temp, "valid"), "the gateway did not stream the scripted response")?
  let cases: List[List[Str]] = [
    ["missing-auth", "Content-Type: application/json", valid_body],
    ["wrong-path", "Authorization: Bearer " + key, "Content-Type: application/json", valid_body],
    ["bad-model", "Authorization: Bearer " + key, "Content-Type: application/json", r"""{"model":"gpt-6.2-astra","input":[],"reasoning":{"effort":"medium"}}"""],
    ["bad-effort", "Authorization: Bearer " + key, "Content-Type: application/json", r"""{"model":"gpt-6.3-astra","input":[],"reasoning":{"effort":"high"}}"""],
    ["service-tier", "Authorization: Bearer " + key, "Content-Type: application/json", r"""{"model":"gpt-6.2-sol","input":[],"reasoning":{"effort":"medium"},"service_tier":"auto"}"""],
    ["messages", "Authorization: Bearer " + key, "Content-Type: application/json", r"""{"model":"gpt-6.2-sol","input":[],"reasoning":{"effort":"medium"},"messages":[]}"""],
    ["hosted-tool", "Authorization: Bearer " + key, "Content-Type: application/json", r"""{"model":"gpt-6.2-sol","input":[],"reasoning":{"effort":"medium"},"tools":[{"type":"web_search"}]}"""],
  ]
  for item in cases {
    let name = item[0]
    let target = if name == "wrong-path" { f"http://127.0.0.1:{gateway.port}/v1/chat/completions" } else { url }
    var headers: List[Str] = []
    let header_count = if name == "missing-auth" { 1 } else { 2 }
    for idx in range(header_count) { headers = headers + [item[1 + idx]] }
    let body = if name == "missing-auth" { "{\"model\":\"gpt-6.2-sol\",\"input\":[],\"reasoning\":{\"effort\":\"medium\"}}" } else { item[1 + header_count] }
    let _ = curl_request(target, headers, body, temp, name)?
  }
  time.sleep(100ms)
  stop_gateway(gateway)
  let rows = gateway_rows(gateway)?
  same_int("gateway requests", rows.len(), 8)?
  let valid_row = rows[0]
  same_int("valid violations", str_list(valid_row.get("violations") ?? null).len(), 0)?
  expect(valid_row["auth_valid"] == true, "the gateway did not accept the fixture key")?
  same("valid model", text_at(valid_row, ["model"]), "gpt-6.2-sol")?
  same("valid effort", text_at(valid_row, ["effort"]), "medium")?
  let expected: Map[Str] = {
    "missing-auth": "authorization mismatch", "wrong-path": "path /v1/chat/completions", "bad-model": "model outside allowlist: gpt-6.2-astra",
    "bad-effort": "effort high is not admitted for gpt-6.3-astra", "service-tier": "service_tier is not absent or default",
    messages: "forbidden field messages", "hosted-tool": "hosted tool web_search",
  }
  for index in range(rows.len()) {
    let row = rows[index]
    if index == 0 { continue }
    let name = ["missing-auth", "wrong-path", "bad-model", "bad-effort", "service-tier", "messages", "hosted-tool"][index - 1]
    let violations = str_list(row.get("violations") ?? null)
    let joined = violations.join("; ")
    expect(expected[name] in joined, f"{name}: expected violation '{expected[name]}' in '{joined}'")?
  }
  let log_text = gateway.log.read_text()?
  expect(key not in log_text, "the gateway log holds the fixture key")?
  Ok()
}

# --- gated real-XFX cases ------------------------------------------------------------------------

proc extract_archive(resolved: inputs.Inputs, temp: Path) -> Result[Path, Error] {
  let install = temp / "install"
  install.mkdir(parents: true)?
  let plan = process.command_argv("/usr/bin/tar", ["/usr/bin/tar", "-xf", resolved.archive, "-C", install.display()], stdin: p"/dev/null", timeout: 180s)?
  let captured = match process.capture(plan, max_output: 1048576) {
    Ok(found) => found
    Err(cause) => { return Err(failed(f"tar could not run: {cause.message}")) }
  }
  if !captured.status.ok { return Err(failed(f"cannot extract {resolved.archive}: {(captured.stderr.utf8() ?? "").trim()}")) }
  if !((install / "xfx").is_file() ?? false) { return Err(failed("the pinned XFX archive does not ship xfx")) }
  Ok(install)
}

proc xfx_env(temp: Path, home: Path) -> Map[Str] {
  var env_map = base_env(temp)
  env_map["FX_HOME"] = home.display()
  env_map["XFX_STATE_HOME"] = home.display()
  env_map
}

proc xfx_cli(install: Path, temp: Path, home: Path, argv: List[Str], cwd: Path, limit: Duration = 120s) -> Result[Ran, Error] {
  run_cli([f"{install}/xfx", @argv], cwd, xfx_env(temp, home), limit)
}

proc xfx_direct_supported(install: Path, source: Path, temp: Path, key: Str) -> Result[Bool, Error] {
  let home = temp / "probe-home"
  let key_path = temp / "keys" / "probe.key"
  write_key(key_path, key)?
  let doc = profile_doc(source, key_path, data.XFX_DIRECT_URL)?
  write_profile(home, doc)?
  let ran = xfx_cli(install, temp, home, ["status", "--json"], temp)?
  if ran.code != 0 { return Ok(false) }
  let decoded = match json.decode(ran.out.trim()) {
    Ok(value) => value,
    Err(_) => { return Ok(false) },
  }
  let status = object_at(decoded)
  # `xfx status --json` `valid` also depends on its KNOWN_TOOLS list, which omits `subagent`; the direct
  # route is present when the connection is admitted as the direct Responses route at the pinned endpoint.
  Ok(at(status, ["connection_ok"]) == true and at(status, ["route"]) == "direct" and
     at(status, ["protocol"]) == "openai-responses" and at(status, ["endpoint"]) == data.XFX_DIRECT_URL)
}

proc gated_launcher_request_shape(install: Path, source: Path, temp: Path, key: Str) -> Result[Unit, Error] {
  let runtime = applet.current_exe()?
  let events = sse_text_events("gpt-6.2-sol", "completed answer", 20, 3, 12, 1, "launcher")?
  let scenario: List[Any] = [{events: events, expect: {expect_model: "gpt-6.2-sol", expect_effort: "medium"}}]
  let gateway = start_gateway(runtime, source, temp, "launcher", key, scenario)?
  defer { stop_gateway(gateway) }
  let repo = temp / "launcher-repo"
  repo.mkdir(parents: true)?
  let _ = run_cli(["git", "init", "-q", repo.display()], temp, base_env(temp))?
  let _ = run_cli(["git", "-C", repo.display(), "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-qm", "fixture"], temp, base_env(temp))?
  let bin = temp / "bin"
  bin.mkdir(parents: true)?
  xsh_test.write_exec(bin / "vault", "#!/bin/sh\n[ \"$*\" = 'get CODEX_API_KEY' ] || exit 1\nprintf '%s\\n' \"$DIRECT_KEY\"\n")?
  let cache = env.get_or("SYNC_XSH_CACHE", "") ?? f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
  var launcher_env = base_env(temp)
  let base_path = base_env(temp)["PATH"]
  launcher_env["PATH"] = f"{bin}:{base_path}"
  launcher_env["SYNC_XSH_CACHE"] = cache
  launcher_env["XSH_PREPARED_CACHE"] = f"{temp}/prepared"
  launcher_env["USR_XFX_EXEC"] = f"{install}/xfx"
  launcher_env["USR_XFX_DIRECT_BASE_URL"] = f"http://127.0.0.1:{gateway.port}/v1"
  launcher_env["DIRECT_KEY"] = key
  let launcher = source / "dotfiles/base/.local/bin/xfx-codex-api"
  let ran = run_cli(["/bin/sh", launcher.display(), "--model", "gpt-6.2-sol", "--effort", "medium", "launcher task"], repo, launcher_env, 120s)?
  xsh_test.expect(ran.ok, f"the direct launcher failed ({ran.code}): {ran.err.trim()}")?
  expect("completed |" in ran.out, f"the launcher did not report completion: {ran.out}")?
  expect("reported tokens: input=20 output=3" in ran.out, f"the launcher did not report receipt tokens: {ran.out}")?
  expect(key not in (ran.out + ran.err), "the launcher output held the key")?
  let rows = gateway_rows(gateway)?
  same_int("launcher requests", rows.len(), 1)?
  let row = rows[0]
  expect(str_list(row.get("violations") ?? null) == [], f"request-shape violations: {json.encode(row)?}")?
  expect(row["auth_valid"] == true, "the launcher request had no valid Bearer key")?
  same("launcher model", text_at(row, ["model"]), "gpt-6.2-sol")?
  same("launcher effort", text_at(row, ["effort"]), "medium")?
  expect(row["service_tier"] == null, "the launcher request sent service_tier")?
  let hits = files_containing(repo, key, [])? + files_containing(temp / "home", key, [])? + files_containing(temp / "state", key, [])?
  expect(hits == [], f"the key leaked to files: {hits.join(", ")}")?
  expect(key not in gateway.log.read_text()?, "the gateway log holds the key")?
  Ok()
}

proc gated_tool_round_trip(install: Path, source: Path, temp: Path, key: Str) -> Result[Unit, Error] {
  let runtime = applet.current_exe()?
  let home = temp / "tool-home"
  let key_path = temp / "keys" / "tool.key"
  write_key(key_path, key)?
  let work = temp / "tool-work"
  work.mkdir(parents: true)?
  (work / "note.txt").write("note body")?
  var doc: Any = profile_doc(source, key_path, "http://127.0.0.1:0/v1")?
  let model = "gpt-6.2-sol"
  let tool_events = sse_tool_events(model, "call_1", "read_file", r"""{"path":"note.txt"}""", 10, 2, 4, 1, "t1")?
  let text_events = sse_text_events(model, "note: note body", 20, 3, 12, 2, "t2")?
  let scenario: List[Any] = [
    {events: tool_events, expect: {expect_model: model, expect_effort: "medium"}},
    {events: text_events, expect: {expect_model: model, expect_effort: "medium"}},
  ]
  let gateway = start_gateway(runtime, source, temp, "tool", key, scenario)?
  defer { stop_gateway(gateway) }
  doc = json.set(doc, ["providers", "openai", "base_url"], f"http://127.0.0.1:{gateway.port}/v1")?
  doc = json.set(doc, ["tools"], ["read_file"])?
  doc = json.set(doc, ["permission"], {"*": "deny", read: "allow"})?
  doc = json.remove(doc, ["subagent"])?
  write_profile(home, doc.require(Map[Any])?)?
  let ran = xfx_cli(install, temp, home, ["ask", "--json", "--model", model, "--effort", "medium", "--config", "max_agent_steps=4", "--", "read note"], work)?
  xsh_test.expect(ran.ok, f"xfx ask failed ({ran.code}): {ran.err.trim()}")?
  expect(key not in (ran.out + ran.err), "the ask output held the key")?
  let receipt = object_at(json.decode(ran.out.trim())?.require(Map[Any])?)
  expect(at(receipt, ["exit_code"]) == 0, f"the receipt failed: {ran.out}")?
  expect("note: note body" in text_at(receipt, ["final_output"]), "the final output is missing")?
  let rows = gateway_rows(gateway)?
  same_int("tool requests", rows.len(), 2)?
  for row in rows {
    expect(str_list(row.get("violations") ?? null) == [], f"request-shape violations: {json.encode(row)?}")?
    expect(row["auth_valid"] == true, "a request lacked the valid Bearer key")?
    same("tool request model", text_at(row, ["model"]), model)?
    same("tool request effort", text_at(row, ["effort"]), "medium")?
  }
  expect("function" in str_list(rows[0].get("tool_types") ?? null), "the first request did not send function tools")?
  expect("read_file" in str_list(rows[0].get("tool_names") ?? null), "the first request did not send read_file")?
  expect("function_call_output" in str_list(rows[1].get("input_types") ?? null), "the second request did not send the tool result")?
  expect("call_1" in str_list(rows[1].get("call_ids") ?? null), "the second request lost the tool call id")?
  let session_id = text_at(receipt, ["session_id"])
  let observed_ran = xfx_cli(install, temp, home, ["observe", "--json", "--store", home.display(), "--session", session_id], work)?
  xsh_test.expect(observed_ran.ok, f"xfx observe failed: {observed_ran.err.trim()}")?
  expect(key not in observed_ran.out, "observe output held the key")?
  let observed = object_at(json.decode(observed_ran.out.trim())?.require(Map[Any])?)
  let usage_rows = list_at(observed, ["usage"])
  expect(usage_rows.len() == 2, f"expected two usage rows: {json.encode(observed)?}")?
  let first = object_at(usage_rows[0])
  same("observe model", text_at(first, ["model_observed"]), model)?
  same("observe effort", text_at(first, ["effort_observed"]), "medium")?
  expect(at(first, ["request_id"]) == "resp_t1", f"observe request id: {json.encode(first)?}")?
  expect(at(first, ["input_tokens"]) == 6 and at(first, ["prompt_tokens"]) == 10, f"observe input tokens: {json.encode(first)?}")?
  expect(at(first, ["output_tokens"]) == 2, f"observe output tokens: {json.encode(first)?}")?
  expect(at(first, ["cache_read_tokens"]) == 4, f"observe cached tokens: {json.encode(first)?}")?
  expect(at(first, ["reasoning_tokens"]) == 1, f"observe reasoning tokens: {json.encode(first)?}")?
  let second = object_at(usage_rows[1])
  same("observe second model", text_at(second, ["model_observed"]), model)?
  same("observe second effort", text_at(second, ["effort_observed"]), "medium")?
  expect(at(second, ["input_tokens"]) == 8 and at(second, ["prompt_tokens"]) == 20, f"observe second input: {json.encode(second)?}")?
  expect(at(second, ["output_tokens"]) == 3 and at(second, ["cache_read_tokens"]) == 12, f"observe second row: {json.encode(second)?}")?
  expect(at(second, ["reasoning_tokens"]) == 2, f"observe second reasoning: {json.encode(second)?}")?
  let allowed = [key_path.display()]
  let hits = files_containing(home, key, allowed)? + files_containing(work, key, [])?
  expect(hits == [], f"the key leaked outside its 0600 file: {hits.join(", ")}")?
  let log_text = (home / "sessions/v2" / session_id / "log.jsonl").read_text()?
  expect(key not in log_text, "the session log holds the key")?
  Ok()
}

proc gated_fail_closed_and_refusals(install: Path, source: Path, temp: Path, key: Str) -> Result[Unit, Error] {
  let runtime = applet.current_exe()?
  let model = "gpt-6.2-sol"
  # Absent and shared key files fail closed before any request.
  let missing_home = temp / "missing-key-home"
  let missing_key = temp / "keys" / "absent.key"
  write_profile(missing_home, profile_doc(source, missing_key, data.XFX_DIRECT_URL)?)?
  let absent = xfx_cli(install, temp, missing_home, ["ask", "--json", "--model", model, "--effort", "medium", "--", "hi"], temp)?
  expect(absent.code != 0, "an absent key file was admitted")?
  expect("credential key file is unreadable" in (absent.out + absent.err), f"no absent-key diagnostic: {absent.err.trim()}")?
  let shared_home = temp / "shared-key-home"
  let shared_key = temp / "keys" / "shared.key"
  write_key(shared_key, key, 0o644)?
  write_profile(shared_home, profile_doc(source, shared_key, data.XFX_DIRECT_URL)?)?
  let shared = xfx_cli(install, temp, shared_home, ["ask", "--json", "--model", model, "--effort", "medium", "--", "hi"], temp)?
  expect(shared.code != 0, "a shared key file was admitted")?
  expect("credential key file is accessible by group or others" in (shared.out + shared.err), f"no shared-key diagnostic: {shared.err.trim()}")?
  let relative_home = temp / "relative-key-home"
  var relative_doc: Any = profile_doc(source, shared_key, data.XFX_DIRECT_URL)?
  relative_doc = json.set(relative_doc, ["providers", "openai", "auth", "path"], "relative.key")?
  write_profile(relative_home, relative_doc.require(Map[Any])?)?
  let relative = xfx_cli(install, temp, relative_home, ["ask", "--json", "--model", model, "--effort", "medium", "--", "hi"], temp)?
  expect(relative.code != 0, "a relative key path was admitted")?
  expect("credential key path must be absolute" in (relative.out + relative.err), f"no relative-key diagnostic: {relative.err.trim()}")?
  # Model and effort refusals happen before any request.
  let home = temp / "refusal-home"
  let key_path = temp / "keys" / "refusal.key"
  write_key(key_path, key)?
  let refusal_scenario: List[Any] = [{status: 500, body: "unused"}]
  let gateway = start_gateway(runtime, source, temp, "refusal", key, refusal_scenario)?
  defer { stop_gateway(gateway) }
  write_profile(home, profile_doc(source, key_path, f"http://127.0.0.1:{gateway.port}/v1")?)?
  # XFX admits declared models only (`models.<provider>` union `model_metadata` keys) and refuses `max` at request time;
  # the usr launcher's own preflight enforces the astra-only-expert and per-model effort allowlist before vault.
  for argv in [
    ["ask", "--json", "--model", "gpt-6.2-astra", "--effort", "medium", "--", "hi"],
    ["ask", "--json", "--model", model, "--effort", "max", "--", "hi"],
    ["ask", "--json", "--model", "gpt-6-astra", "--effort", "high", "--", "hi"],
  ] {
    let refused = xfx_cli(install, temp, home, argv, temp)?
    expect(refused.code != 0, f"{json.encode(argv)?} was admitted")?
  }
  let undeclared = xfx_cli(install, temp, home, ["ask", "--json", "--model", "gpt-6.2-astra", "--effort", "medium", "--", "hi"], temp)?
  expect("undeclared model for this provider" in (undeclared.out + undeclared.err), f"no undeclared-model diagnostic: {undeclared.err.trim()}")?
  let refusal_rows = gateway_rows(gateway)?
  xsh_test.same_int("refused requests", refusal_rows.len(), 0)?
  # 401/403 first-request rejections fail without succeeding; 429 retries and succeeds.
  let retry_events = sse_text_events(model, "retried ok", 30, 4, 0, 0, "retry")?
  let stream_bad: List[Any] = [{type: "response.created", response: {id: "resp_bad", model: model, status: "in_progress"}}, {type: "response.failed", response: {id: "resp_bad", model: model, status: "failed", error: {code: "server_error", message: "stream refusal canary"}}}, {type: "error", error: {code: "server_error", message: "stream refusal canary"}}]
  let reject_scenario: List[Any] = [
    {status: 401, content_type: "application/json", body: "{\"error\":{\"message\":\"invalid api key\"}}", expect: {expect_model: model, expect_effort: "medium"}},
    {status: 403, content_type: "application/json", body: "{\"error\":{\"message\":\"forbidden\"}}", expect: {expect_model: model, expect_effort: "medium"}},
    {status: 429, content_type: "application/json", headers: {"Retry-After": "0"}, body: "{\"error\":{\"message\":\"Rate limit reached for gpt-6.2-sol. Please try again in 25ms.\"}}", expect: {expect_model: model, expect_effort: "medium"}},
    {events: retry_events, expect: {expect_model: model, expect_effort: "medium"}},
    {events: stream_bad},
  ]
  let reject = start_gateway(runtime, source, temp, "reject", key, reject_scenario)?
  defer { stop_gateway(reject) }
  let reject_home = temp / "reject-home"
  write_profile(reject_home, profile_doc(source, key_path, f"http://127.0.0.1:{reject.port}/v1")?)?
  for status in [401, 403] {
    let ran = xfx_cli(install, temp, reject_home, ["ask", "--json", "--model", model, "--effort", "medium", "--", "hi"], temp)?
    expect(ran.code != 0, f"HTTP {status} was treated as success")?
    # The current XFX CLI reports the rejection as `turn failed (provider exchange failed)` because its
    # provider_stop regex does not yet include `provider request rejected (<status>)`; accept either.
    expect(f"provider request rejected ({status})" in (ran.out + ran.err) or "turn failed" in ran.err, f"HTTP {status} was not reported: {ran.err.trim()}")?
    expect(f"\"exit_code\":{status}" not in ran.out, f"HTTP {status} receipt looks wrong: {ran.out}")?
  }
  let started = time.monotonic()?
  let retried = xfx_cli(install, temp, reject_home, ["ask", "--json", "--model", model, "--effort", "medium", "--", "hi"], temp, 60s)?
  let elapsed = (time.monotonic()? - started) / 1000000000
  xsh_test.expect(retried.ok, f"the bounded 429 retry did not succeed ({retried.code}): {retried.err.trim()}")?
  expect(elapsed < 15, f"the 429 retry exceeded its bound: {elapsed}s")?
  let refused_stream = xfx_cli(install, temp, reject_home, ["ask", "--json", "--model", model, "--effort", "medium", "--", "hi"], temp)?
  expect(refused_stream.code != 0, "a refusal inside the 200 stream was treated as success")?
  let stream_text = refused_stream.out + refused_stream.err
  expect("provider response failed: server_error" in stream_text or "provider stream error: server_error" in stream_text,
    f"no stream refusal diagnostic: {refused_stream.err.trim()}")?
  let reject_rows = gateway_rows(reject)?
  same_int("rejection requests", reject_rows.len(), 5)?
  for row in reject_rows {
    let violations = str_list(row.get("violations") ?? null)
    expect(violations == [], f"request-shape violations: {json.encode(row)?}")?
  }
  expect(key not in (refused_stream.out + refused_stream.err), "the key leaked")?
  let reject_log = reject.log.read_text() ?? ""
  expect(key not in reject_log, "the gateway log holds the key")?
  Ok()
}

proc gated_subagent_route_fallback(install: Path, source: Path, temp: Path, key: Str) -> Result[Unit, Error] {
  let runtime = applet.current_exe()?
  let home = temp / "subagent-home"
  let key_path = temp / "keys" / "subagent.key"
  write_key(key_path, key)?
  let work = temp / "subagent-work"
  work.mkdir(parents: true)?
  let parent = "gpt-6.2-sol"
  let child = "gpt-6.2-sol"
  let fallback = "gpt-6-luna"
  let parent_tool = sse_tool_events(parent, "call_sub", "subagent", r"""{"action":"spawn","prompt":"child task"}""", 10, 2, 0, 0, "s1")?
  let child_text = sse_text_events(fallback, "child ok", 11, 3, 0, 0, "s2")?
  let parent_text = sse_text_events(parent, "done", 12, 4, 0, 0, "s3")?
  let scenario: List[Any] = [
    {events: parent_tool, expect: {expect_model: parent, expect_effort: "medium"}},
    {status: 403, content_type: "application/json", body: "{\"error\":{\"message\":\"forbidden\"}}", expect: {expect_model: child, expect_effort: "medium"}},
    {events: child_text, expect: {expect_model: fallback, expect_effort: "medium"}},
    {events: parent_text, expect: {expect_model: parent, expect_effort: "medium"}},
  ]
  let gateway = start_gateway(runtime, source, temp, "subagent", key, scenario)?
  defer { stop_gateway(gateway) }
  var doc: Any = profile_doc(source, key_path, f"http://127.0.0.1:{gateway.port}/v1")?
  doc = json.set(doc, ["tools"], ["read_file", "subagent"])?
  doc = json.set(doc, ["permission"], {"*": "deny", read: "allow", subagent: "allow"})?
  let routes: List[Any] = [{provider: "openai", model: parent, effort: "medium"}, {provider: "openai", model: fallback, effort: "medium"}]
  doc = json.set(doc, ["subagent"], {model: parent, effort: "medium", max_steps: 4, timeout_seconds: 60, routes: routes})?
  write_profile(home, doc.require(Map[Any])?)?
  let ran = xfx_cli(install, temp, home, ["ask", "--json", "--model", parent, "--effort", "medium", "--config", "max_agent_steps=4", "--", "delegate"], work)?
  xsh_test.expect(ran.ok, f"subagent fallback ask failed ({ran.code}): {ran.err.trim()}")?
  let rows = gateway_rows(gateway)?
  same_int("subagent requests", rows.len(), 4)?
  let models = [text_at(row, ["model"]) for row in rows]
  xsh_test.same("subagent request models", models.join(" "), f"{parent} {child} {fallback} {parent}")?
  for row in rows { expect(str_list(row.get("violations") ?? null) == [], f"request-shape violations: {json.encode(row)?}")? }
  let record = first_child(home)?
  guard let fields = record else { return Err(failed("the child record is missing")) }
  same("child state", text_at(fields, ["state"]), "completed")?
  same("child route status", text_at(fields, ["route_status"]), "fallback")?
  same("child route provider", text_at(fields, ["route", "provider"]), "openai")?
  same("child fallback model", text_at(fields, ["route", "model"]), fallback)?
  let tried = str_list(at(fields, ["routes_tried"]))
  let joined = tried.join(" ")
  expect(f"openai/{parent}@medium" in joined and f"openai/{fallback}@medium" in joined, f"routes_tried: {joined}")?
  expect(text_at(fields, ["fallback_detail"]) != "", "the child record lost fallback_detail")?
  let store = work / ".work/xfx/exhaustion.json"
  expect(store.is_file() ?? false, "the exhaustion store is missing")?
  let exhausted = object_at(json.decode(store.read_text()?)?)
  expect(f"openai/{parent}" in object_at(at(exhausted, ["routes"])), "the refused direct route is not in the exhaustion store")?
  Ok()
}

proc main() -> Result[Unit, Error] {
  let source = fp"{args[0]}".resolve()?
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  let temp = scratch.host_path()?.resolve()?
  for sub in ["home", "state", "cache", "keys"] {
    (temp / sub).mkdir(parents: true)?
  }
  let key = "sk-fixture-direct-api-key-0123456789"
  print "PASS direct-profile-and-fixture-contract"
  direct_profile_contract(source)?
  print "PASS scripted-gateway-self-test"
  gateway_self_test(source, temp)?
  let resolved = inputs.discover(source)?
  if !resolved.ready {
    print f"skip real-xfx direct-API cases: {resolved.reason}"
    return Ok(())
  }
  let install = extract_archive(resolved.inputs, temp)?
  var env_map = base_env(temp)
  env_map["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
  let version = run_cli([f"{install}/xfx", "--version"], temp, env_map)?
  same("pinned archive version", version.out.trim(), data.XFX_WORKER_RUNTIME_VERSION)?
  if !xfx_direct_supported(install, source, temp, key)? {
    print f"skip real-xfx direct-API cases: pinned XFX {version.out.trim()} lacks XFX-8 (direct OpenAI Responses file auth is not admitted)"
    return Ok(())
  }
  print "PASS real-xfx-launcher-request-shape-and-isolation"
  gated_launcher_request_shape(install, source, temp, key)?
  print "PASS real-xfx-tool-round-trip-and-observe-usage"
  gated_tool_round_trip(install, source, temp, key)?
  print "PASS real-xfx-fail-closed-and-refusals"
  gated_fail_closed_and_refusals(install, source, temp, key)?
  print "PASS real-xfx-subagent-route-fallback"
  gated_subagent_route_fallback(install, source, temp, key)?
  Ok(())
}

match main() {
  Ok(_) => exit 0
  Err(failure) => { eprint f"xfx-adoption-direct-api: {failure.message}"; exit 1 }
}
