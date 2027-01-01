##! Starts, resumes and stops the bridge's opt-in XFX workers, which run the pinned `xfx acp` artifact under `fx_acp_supervisor.xsh` through a trusted-side loopback provider proxy.
##! Also covers the usr-native pi-goal mapping: the `agent-goal` stdio MCP tools, the goal Stop hook and
##! the pinned `xfx ask` recipe over a scripted loopback provider.
##!
##! XFX_REAL_ARTIFACT=ARCHIVE.xz adds the cases that run the real pinned artifact: `xfx acp` killed mid-turn
##! with `xfx observe --json`, the FX rollback, the `xfx ask` goal continuation recipe, and a persisted ACP
##! worker session with the profile hooks and MCP children.

use bridge_checkout
use bridge_lab
use xsh_test

type Upstream = {handle: ProcessHandle, port: Int, requests: Path}
type Lab = {root: Path, checkout: Path, work: Path, logs: Path, upstream: Upstream, payload: Path, digest: Str}

const CASES = [
  "a-writer-runs-pinned-and-resumes", "a-scout-gets-no-shell", "switched-off-starts-nothing", "only-the-pinned-runtime-is-available",
  "a-scoped-profile-exposes-hooks-mcp-and-instructions", "a-pi-goal-mapping-follows-the-recipe",
  "a-changed-continuation-is-refused", "a-cancelled-run-resumes", "hard-kill-resume-contract", "proxy-refuses-non-stream",
  "a-writer-runs-through-the-bridge", "a-scout-completes-through-the-bridge", "a-mechanic-completes-through-the-bridge",
  "provider-session-affinity", "an-effective-identity-mismatch-stops-the-turn", "a-deadline-stops-the-turn",
  "a-quota-stop-stops-the-turn", "a-descendant-is-confirmed-and-ended", "unverified-and-unknown-receipts-are-unknown",
  "rollback-keeps-admitted-sessions-continuable", "a-settled-xfx-session-rolls-back-to-fx",
  "rollback-is-refused-without-an-incumbent-or-attempt",
  "subscription-keyless-broker-and-receipts", "subscription-admission-refusals", "subscription-typed-provider-stops",
  "subscription-cancellation", "subscription-bridge-route-and-resume",
  "stencil-keyless-broker-and-receipts",
  "gateway-route-materializes-key-and-runs", "openrouter-route-materializes-key-and-runs", "xfx-route-switches-and-order",
  "a-quota-stop-falls-back-to-the-next-route", "go-expiry-falls-through", "xfx-fallback-exhaustion", "an-admitted-plan-survives-switch-changes",
  "expert-admits-xfx-routes-in-order", "an-expert-completes-on-xfx", "an-expert-falls-back-from-xfx-to-pi", "an-expert-stays-pi-only-with-xfx-switches-off",
  "an-xfx-writer-runs-allowed-and-rejected-guards", "an-xfx-scout-permission-request-is-denied",
  "an-xfx-session-hands-off-across-client-restarts", "an-xfx-worker-reports-live-state-and-steers",
  "an-xfx-cancelled-worker-releases-and-resumes", "xfx-usage-receipt-equals-primary-rows", "a-rebooted-host-reclaims-the-dead-worker-without-losing-a-commit", "an-owner-wakeup-reattaches-to-the-running-claim-and-lease",
]
const REAL_CASE = "a-real-artifact-runs-and-recovers"
const REAL_ROLLBACK_CASE = "a-real-xfx-session-rolls-back-to-fx"
const REAL_GOAL_CASE = "a-real-xfx-goal-continuation"
const REAL_ACP_CASE = "a-real-xfx-acp-persisted-workflow"
const TOKEN = "opencode-go-token-canary-7f3a"
const MODEL = "deepseek-v4.1-flash"
const PROVIDER = "opencode-go"
const GATEWAY_PROVIDER = "gateway"
const OPENROUTER_PROVIDER = "openrouter"
const CHECKPOINT = "deepseek/deepseek-v4.1-flash-1214"
const GATEWAY_KEY = "token-pass-canary-5d2a7e91"
const OPENROUTER_KEY = "sk-or-v1-openrouter-canary-9b7c"
const RUNTIME = "0.0.21"
const TEXT = "PROOF fixture\nACCEPTANCE: met"
const OWNER = "11111111-1111-4111-8111-111111111111"
const NEXT_OWNER = "22222222-2222-4222-8222-222222222222"
const RULE = r"""#!/bin/sh
case "$(cat)" in *rule-denied*) printf '%s' '{"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"fixture rule"}}' ;; esac
"""
const BASE_URL = "baseUrl: \"https://opencode.ai/inference/go/openai/v1\""
const SUB_PROVIDER = "subscription"
const SUB_MODEL = "gpt-5"
const SUB_EFFORT = "high"
const STENCIL_PROVIDER = "stencil"
const STENCIL_MODEL = "meta/muse-glimmer-1.5"
const STENCIL_EFFORT = "low"
const SUB_EMAIL = "private-email@example.invalid"
const SUB_LEGACY = "codex-legacy-token-canary-91c2"
const SUB_BROKER_MODES = ["plan-limit", "not-entitled", "unauthorized"]
const PROBE = r"""use fx_run
use host_admission as admission
use process_table
use session_record
use worker_routes
use worker_start
use xfx_worker

type Given = {directory: Str, logs: Str, tier: Str, provider: Str, model: Str, effort: Str, runtime: Str, read_only: Bool, resume: Str?, output: Str?}

let given = json.decode(args[1])?.require(Given)?
let target = session_record.Target(executor: .Xfx, provider: given.provider, model: given.model, effort: given.effort, runtime: given.runtime)
let planned = if let output = given.output { admission.Planned(output:, errors: f"{output}.err", started_at: "2026-01-02T03:04:05.000Z") } else { null }
let request = xfx_worker.Request(directory: fp"{given.directory}", logs: fp"{given.logs}", prompt: "do work", target:, tier: given.tier, read_only: given.read_only, resume: given.resume, planned:)
let ran: process_table.Run? = if args.len() > 2 { json.decode(args[2])?.require(process_table.Run)? } else { null }
match args[0] {
  "start" => match xfx_worker.start(request) {
    Ok(run_) => print (json.encode(run_)?)
    Err(failure) => print (json.encode({refused: failure.message})?)
  }
  "preflight" => match xfx_worker.preflight_resume(request) {
    Ok(_) => print "ok"
    Err(failure) => print (failure.message)
  }
  "available" => print (xfx_worker.available(target))
  "outcome" => print (json.encode(fx_run.outcome(ran.require()?, target))?)
  "token" => print (fx_run.continuation(ran.require()?, target)? ?? "")
  "cancel" => print (xfx_worker.cancel(ran.require()?, fp"{given.directory}"))
  "routes" => {
    let switches = worker_routes.switches()?
    let targets = worker_start.routes_of(given.tier, switches, worker_routes.order()?)?
    print (json.encode([{executor: f"{target.executor}", provider: target.provider ?? "", model: target.model, effort: target.effort} for target in targets])?)
  }
  "plan" => print (json.encode(worker_routes.plan(given.tier, worker_routes.switches()?)?)?)
  else => exit 2
}
"""
const SERVER = r"""error UpstreamError = Failed(message: Str)

proc fail(message: Str) -> Error {
  UpstreamError.Failed(message)
}

proc read_request(conn: TcpConnection) -> Result[Map[Any], Error] {
  var raw = b""
  var head_end = -1
  while head_end < 0 {
    let part = match conn.recv(65536, timeout: 10s) {
      Ok(data) => data
      Err(failure) => { return Err(fail(failure.message)) }
    }
    if part.is_empty() { return Err(fail("peer closed")) }
    raw = bytes.concat([raw, part])
    let hits = regex.find_bytes("\\r\\n\\r\\n", raw)?
    if !hits.is_empty() { head_end = hits[0].start }
  }
  let head = raw[..head_end].utf8()?
  let lines = head.split("\r\n")
  var method = ""
  var path = ""
  if lines.len() > 0 {
    let first = lines[0].split(" ")
    if first.len() > 0 { method = first[0] }
    if first.len() > 1 { path = first[1] }
  }
  var headers: List[Any] = []
  var length = 0
  for index in range(1, lines.len()) {
    let line = lines[index]
    guard let colon = line.find(":") else { continue }
    let name = line[..colon]
    let value = line[colon + 1..].trim()
    headers += [{name: name, value: value}]
    if name.lower() == "content-length" { length = value.parse_int() ?? 0 }
  }
  var body = raw[head_end + 4..]
  while body.len() < length {
    let part = match conn.recv(65536, timeout: 10s) {
      Ok(data) => data
      Err(failure) => { return Err(fail(failure.message)) }
    }
    if part.is_empty() { return Err(fail("peer closed in body")) }
    body = bytes.concat([body, part])
  }
  Ok({method: method, path: path, headers: headers, body: body.slice(0, length).decode_lossy()})
}

proc respond(conn: TcpConnection, status: Int, reason: Str, content_type: Str, body: Str) -> Result[Unit, Error] {
  let data = bytes.from_text(body)
  let head = f"HTTP/1.1 {status} {reason}\r\nContent-Type: {content_type}\r\nContent-Length: {data.len()}\r\nConnection: close\r\n\r\n"
  conn.send(bytes.concat([bytes.from_text(head), data]), timeout: 10s)?
  conn.close()?
  Ok()
}

proc goal_text(conn: TcpConnection, text: Str, inputs: Int, outputs: Int) -> Result[Unit, Error] {
  let chunk = json.encode({id: "goal", object: "chat.completion.chunk", created: 1, model: "deepseek-v4.1-flash",
                           choices: [{index: 0, delta: {role: "assistant", content: text}, finish_reason: "stop"}],
                           usage: {prompt_tokens: inputs, completion_tokens: outputs, total_tokens: inputs + outputs}})?
  respond(conn, 200, "OK", "text/event-stream", "data: " + chunk + "\n\ndata: [DONE]\n\n")
}

proc goal_tool(conn: TcpConnection, call_id: Str, name: Str, arguments: Str, inputs: Int, outputs: Int) -> Result[Unit, Error] {
  let chunk = json.encode({id: "goal", object: "chat.completion.chunk", created: 1, model: "deepseek-v4.1-flash",
                           choices: [{index: 0, delta: {role: "assistant", tool_calls: [{index: 0, id: call_id, type: "function", function: {name: name, arguments: arguments}}]},
                                       finish_reason: "tool_calls"}],
                           usage: {prompt_tokens: inputs, completion_tokens: outputs, total_tokens: inputs + outputs}})?
  respond(conn, 200, "OK", "text/event-stream", "data: " + chunk + "\n\ndata: [DONE]\n\n")
}

proc serve() -> Result[Unit, Error] {
  let mode = args[0]
  let port_file = fp"{args[1]}"
  let requests = fp"{args[2]}"
  var goal_count = 0
  var acp_count = 0
  let listener = net.listen("127.0.0.1", 0)?
  port_file.write(f"{listener.port}\n")?
  loop {
    let conn = listener.accept()?
    let request = match read_request(conn) {
      Ok(found) => found
      Err(_) => { let _ = conn.close(); continue }
    }
    let existing = requests.read_text() ?? ""
    requests.write(existing + json.encode(request)? + "\n")?
    if mode == "acp-goal" {
      acp_count += 1
      var handled = false
      if acp_count == 1 { handled = true; goal_tool(conn, "call_goal", "mcp_goal_create_goal", "{\"objective\":\"PROOF acp goal\",\"tokenBudget\":100}", 8, 2)? }
      if acp_count == 2 { handled = true; goal_text(conn, "first answer", 10, 4)? }
      if acp_count == 3 { handled = true; goal_tool(conn, "call_mail", "mcp_agent-mail_send", "{\"to\":\"host/recipient\",\"text\":\"acp hello\"}", 12, 4)? }
      if acp_count == 4 { handled = true; goal_tool(conn, "call_update", "mcp_goal_update_goal", "{\"status\":\"complete\"}", 6, 2)? }
      if acp_count == 5 { handled = true; goal_text(conn, "acp goal done\nACCEPTANCE: met", 4, 1)? }
      if acp_count == 6 { handled = true; goal_text(conn, "resumed answer\nACCEPTANCE: met", 5, 2)? }
      if !handled { respond(conn, 404, "Not Found", "text/plain", "unexpected acp request\n")? }
    } else if mode == "mail-hub" {
      respond(conn, 200, "OK", "application/json", "{\"result\":{\"id\":\"mail-1\",\"from\":\"host/worker\",\"to\":\"host/recipient\",\"type\":\"send\",\"text\":\"MAIL:acp hello\"}}")?
    } else if mode == "goal" {
      goal_count += 1
      let scenario = ((requests.parent() / "goal-scenario").read_text() ?? "").trim()
      var handled = false
      if scenario == "complete" {
        if goal_count == 1 { handled = true; goal_tool(conn, "call_create", "mcp_goal_create_goal", "{\"objective\":\"PROOF goal objective\",\"tokenBudget\":1000}", 10, 5)? }
        if goal_count == 2 { handled = true; goal_text(conn, "progress", 5, 2)? }
        if goal_count == 3 { handled = true; goal_tool(conn, "call_complete", "mcp_goal_update_goal", "{\"status\":\"complete\"}", 4, 1)? }
        if goal_count == 4 { handled = true; goal_text(conn, "done", 3, 1)? }
      }
      if scenario == "budget" {
        if goal_count == 1 { handled = true; goal_tool(conn, "call_budget", "mcp_goal_create_goal", "{\"objective\":\"PROOF budget goal\",\"tokenBudget\":10}", 8, 4)? }
        if goal_count == 2 { handled = true; goal_text(conn, "stopping", 4, 2)? }
      }
      if scenario == "twice" {
        if goal_count == 1 { handled = true; goal_tool(conn, "call_twice", "mcp_goal_create_goal", "{\"objective\":\"PROOF twice goal\",\"tokenBudget\":100}", 8, 2)? }
        if goal_count == 2 { handled = true; goal_text(conn, "first stop", 3, 2)? }
        if goal_count == 3 { handled = true; goal_text(conn, "second stop", 2, 2)? }
        if goal_count == 4 { handled = true; goal_tool(conn, "call_twice_complete", "mcp_goal_update_goal", "{\"status\":\"complete\"}", 1, 1)? }
        if goal_count == 5 { handled = true; goal_text(conn, "done", 1, 0)? }
      }
      if !handled { respond(conn, 404, "Not Found", "text/plain", "unexpected goal request\n")? }
    } else if mode == "sse" {
      let chunk = json.encode({id: "fixture", object: "chat.completion.chunk", created: 1, model: "deepseek-v4.1-flash",
                               choices: [{index: 0, delta: {role: "assistant", content: "PROOF fixture\nACCEPTANCE: met"}, finish_reason: "stop"}],
                               usage: {prompt_tokens: 10, completion_tokens: 5, total_tokens: 15}})?
      respond(conn, 200, "OK", "text/event-stream", "data: " + chunk + "\n\ndata: [DONE]\n\n")?
    } else if mode == "json" {
      respond(conn, 200, "OK", "application/json", "{\"error\":\"not a stream\"}")?
    } else if mode == "error" {
      respond(conn, 503, "Service Unavailable", "text/plain", "upstream down\n")?
    } else if mode == "hold" {
      let chunk = json.encode({id: "fixture", object: "chat.completion.chunk", created: 1, model: "deepseek-v4.1-flash",
                               choices: [{index: 0, delta: {role: "assistant", content: "partial"}, finish_reason: null}]})?
      conn.send(bytes.from_text("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n"), timeout: 10s)?
      conn.send(bytes.from_text("data: " + chunk + "\n\n"), timeout: 10s)?
      var open = true
      for _ in range(36000) {
        if !open { break }
        let _ = time.sleep(100ms)
        match conn.send(bytes.from_text(": keepalive\n\n"), timeout: 1s) {
          Ok(_) => ()
          Err(_) => open = false
        }
      }
    } else {
      respond(conn, 404, "Not Found", "text/plain", "unknown mode\n")?
    }
  }
  Ok()
}

match serve() {
  Ok(_) => {}
  Err(failure) => { eprint f"xfx-upstream: {failure.message}"; exit 1 }
}
"""
const OPENCODE = r"""#!/bin/sh
case "$*" in
  "auth export opencode") printf '%s' '{"opencode":{"active":true,"value":{"access":"opencode-go-token-canary-7f3a"}}}' ;;
  "auth export") printf '%s' '[{"active":true,"integrationID":"opencode","value":{"type":"oauth","access":"opencode-go-token-canary-7f3a"}}]' ;;
  *) exit 1 ;;
esac
"""
const EXTRA_DROPS = ["VERCEL_TOKEN_PASS_API_KEY", "OPENCODE_API_KEY", "OPENROUTER_API_KEY", "USR_CONTRIBUTOR_MODE", "AI_GATEWAY_API_KEY", "OPENAI_API_KEY",
  "FX_OPENCODE_SESSION", "XFX_BROKER_KEY", "XFX_STATE_HOME"]
const GOAL_PROFILE = r"""use policy_data as data
use xfx_profiles
use json

proc main() -> Result[Int, Error] {
  let home = fp"{args[0]}"
  let port = args[1]
  let endpoint = f"http://127.0.0.1:{port}/v1"
  let original = json.decode(xfx_profiles.settings(data.pins(), "worker")?)?
  let settings = json.set(original, ["providers", "opencode-go", "base_url"], endpoint)?
  fp"{home}/settings.json".write(json.encode(settings, pretty: true)? + "\n", mode: 0o600)?
  fp"{home}/hooks.json".write(xfx_profiles.hooks_json()?, mode: 0o600)?
  fp"{home}/hooks-trust.json".write(xfx_profiles.hooks_trust(home)?, mode: 0o600)?
  fp"{home}/mcp.json".write(xfx_profiles.mcp_json()?, mode: 0o600)?
  Ok(0)
}

match main() {
  Ok(code) => exit code
  Err(failure) => { eprint f"{failure.message}"; exit 1 }
}
"""


let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?
let triple = match system.uname()? {
  host => if host.sysname == "Darwin" { "aarch64-apple-darwin" } else { if host.machine in ["arm64", "aarch64"] { "aarch64-unknown-linux-musl" } else { "x86_64-unknown-linux-musl" } }
}

# The text of a value inside decoded JSON; the JSON of anything but text, and nothing when it is missing.
proc at(value: Any, place: List[Any]) -> Str {
  let found = json.get(value, place, null)
  if found is Str { found } else if found == null { "" } else { json.encode(found) ?? "" }
}

proc payload_text() -> Str {
  let runtime = applet.current_exe()?.display()
  f"""#!/bin/sh
printf '%s\\n' "$*" >> "$HOME/xfx-calls"
case "$1" in
  --version) printf '0.0.21\\n'; exit 0 ;;
  subscription) shift; exec '{runtime}' '{source}/tools/subagent-bridge/test/xfx-subscription-fixture.xsh' "$@" ;;
  stencil) shift; exec '{runtime}' '{source}/tools/subagent-bridge/test/xfx-stencil-fixture.xsh' "$@" ;;
esac
mode=$(cat "$HOME/mode" 2>/dev/null || printf 'end-turn')
exec '{runtime}' '{source}/tools/subagent-bridge/test/xfx-acp-fixture.xsh' "$mode" "$FX_HOME" -- "$@"
"""
}

proc payload_digest() -> Str {
  bytes.from_text(payload_text()).sha256().hex()
}

proc stop_upstream(upstream: Upstream) {
  let _ = upstream.handle.cancel(signal: "TERM", kill_after: 2s)
}

proc kill_left_children(root: Path) {
  let entries = match fs.walk(root, gitignore: false, hidden: true) {
    Ok(found) => found
    Err(_) => { return }
  }
  for entry in entries {
    if entry.path.basename() != "child" { continue }
    let pid = (entry.path.read_text() ?? "").trim().parse_int() ?? 0
    if pid > 0 {
      let _ = process.kill(pid, signal: "KILL")
    }
  }
}

proc start_upstream(root: Path, mode: Str) -> Result[Upstream, Error] {
  let port_file = root / f"upstream-{mode}.port"
  let requests = root / f"upstream-{mode}.requests"
  let out = root / f"upstream-{mode}.out"
  let err = root / f"upstream-{mode}.err"
  let exe = applet.current_exe()?
  let argv = [exe.display(), f"{temp}/upstream.xsh", mode, port_file.display(), requests.display()]
  let handle = spawn process.command_argv(argv[0], argv, cwd: root, stdin: p"/dev/null", stdout: out, stderr: err)?
  for _ in range(500) {
    let content = port_file.read_text() ?? ""
    if content.trim() != "" {
      let port = content.trim().parse_int()?
      return Ok(Upstream(handle:, port:, requests:))
    }
    if let _ = process.wait_timeout([handle], 0ms)? {
      return Err(xsh_test.TestError.Failed(f"the upstream server exited: {err.read_text() ?? ""}"))
    }
    time.sleep(10ms)?
  }
  Err(xsh_test.TestError.Failed("the upstream server did not start"))
}

proc switched(lab: Lab, name: Str, value: Bool) -> Result[Unit, Error] {
  let location = lab.checkout / "harnesses.json"
  location.write(json.encode(json.set(json.read(location)?, [name], value)?)?)?
  Ok()
}

proc rewrite_base_url(checkout: Path, port: Int) -> Result[Unit, Error] {
  let policy = checkout / "tools/policy/policy_data.xsh"
  let text = policy.read_text()?
  let wanted = f"baseUrl: \"http://127.0.0.1:{port}/v1\""
  let updated = if BASE_URL in text { text.replace(BASE_URL, with: wanted) } else {
    regex.compile("baseUrl: \"http://127\\.0\\.0\\.1:[0-9]+/v1\"")?.replace(text, with: wanted)
  }
  xsh_test.expect(wanted in updated, f"{policy} did not take the loopback base URL")?
  policy.write(updated)?
  Ok()
}

proc install_pin(checkout: Path, digest: Str) -> Result[Unit, Error] {
  let pin = json.read(source / "tools/sync/xfx.pin.json")?
  let assets = json.get(pin, ["assets"], null).require(Map[Any])?
  var updated: Map[Any] = {}
  for {key: target, value: asset} in assets {
    var fields = asset.require(Map[Any])?
    fields["sha256"] = digest
    updated[target] = fields
  }
  let directory = checkout / "tools/sync"
  directory.mkdir(parents: true)?
  (directory / "xfx.pin.json").write(json.encode(json.set(pin, ["assets"], updated)?)?)?
  Ok()
}

proc write_payload(root: Path, digest: Str) -> Result[Path, Error] {
  let payload = root / f".local/share/buildlib/cache/xfx/{digest}"
  (payload / "bin").mkdir(parents: true)?
  (payload / "src").mkdir(parents: true)?
  xsh_test.write_exec(payload / "xfx", payload_text())?
  (payload / "bin/xsh").write("#!/bin/sh\n# fixture placeholder\n", mode: 0o644)?
  (payload / "xsht-config.ini").write("module_path = src\n  modules\n", mode: 0o644)?
  (payload / "src/main.xsh").write("# fixture placeholder\n", mode: 0o644)?
  Ok(payload)
}

proc write_launcher(root: Path, payload: Path) -> Result[Unit, Error] {
  xsh_test.write_exec(root / ".local/bin/xfx", f"#!/bin/sh\nexec '{payload}/xfx' \"$@\"\n")?
  Ok()
}

proc new_lab(name: Str, mode: Str = "sse") -> Result[Lab, Error] {
  let root = temp / name
  let checkout = root / "checkout"
  let work = root / "work"
  let logs = root / "logs"
  for directory in [checkout, work, logs, root / ".local/bin", root / ".local/share/buildlib"] { directory.mkdir(parents: true)? }
  let upstream = start_upstream(root, mode)?
  errdefer { stop_upstream(upstream) }
  let digest = payload_digest()
  let payload = write_payload(root, digest)?
  let lab = Lab(root:, checkout:, work:, logs:, upstream:, payload:, digest:)
  write_launcher(root, payload)?
  xsh_test.write_exec(root / ".local/bin/opencode", OPENCODE)?
  xsh_test.write_exec(root / ".local/bin/usr-hook", RULE)?
  xsh_test.write_exec(root / ".local/bin/vault", "#!/bin/sh\nexit 1\n")?
  (root / "xfx-upstream.port").write(f"{upstream.port}\n")?
  bridge_checkout.install(source, checkout)?
  for id in ["xfx", "xfx-worker", "opencode-go"] { switched(lab, id, true)? }
  rewrite_base_url(checkout, upstream.port)?
  install_pin(checkout, digest)?
  (root / "mode").write("end-turn")?
  Ok(lab)
}

proc probe(lab: Lab, operation: Str, given: Map[Any] = {}, ran: Str? = null, changes: Map[Str] = {}, timeout: Duration = 60s) -> Result[Str, Error] {
  var request: Map[Any] = {
    directory: lab.work.display(), logs: lab.logs.display(), tier: "worker", provider: PROVIDER, model: MODEL, effort: "high", runtime: RUNTIME,
    read_only: false, resume: null, output: null,
  }
  for {key, value} in given { request[key] = value }
  var overlay: Map[Str] = {
    HOME: lab.root.display(), USR_ADMISSION: "off", XDG_DATA_HOME: f"{lab.root}/.local/share",
    PATH: f"{lab.root}/.local/bin:{env.get("PATH")?}",
    XSH_MODULE_PATH: f"{lab.checkout}/tools/subagent-bridge/src:{lab.checkout}/tools/policy",
    SYNC_XSH_CACHE: env.get("SYNC_XSH_CACHE") ?? f"{env.get("XDG_CACHE_HOME") ?? f"{env.get("HOME")?}/.cache"}/usr-xsh",
  }
  for {key, value} in changes { overlay[key] = value }
  let words = [applet.current_exe()?.display(), f"{temp}/probe.xsh", operation, json.encode(request)?]
  let dropped = [name for name in [@bridge_checkout.MARKERS, @EXTRA_DROPS] if name not in changes]
  let done = xsh_test.exec(if ran == null { words } else { [@words, ran] }, lab.work, overlay:, drop: dropped, limit: timeout)?
  xsh_test.same_int(f"{operation}: {done.err}", done.code, 0)?
  Ok(done.out.trim())
}

proc ended(lab: Lab, ran: Str, given: Map[Any] = {}) -> Result[Any, Error] {
  var outcome: Any = null
  for _ in range(400) {
    outcome = json.decode(probe(lab, "outcome", given:, ran:)?)?
    return Ok(outcome) when at(outcome, ["state"]) != "running"
    time.sleep(20ms)?
  }
  let output = at(json.decode(ran)?, ["output"])
  let detail = f"state={at(outcome, ["state"])} logs={files(lab.logs)?} err={(fp"{output}.stderr".read_text() ?? "")} proxy={(fp"{output}.proxy.err".read_text() ?? "")}"
  Err(xsh_test.TestError.Failed(f"the worker did not end: {detail}"))
}

proc eventually(location: Path) -> Result[Str, Error] {
  for _ in range(500) {
    let text = location.read_text() ?? ""
    return Ok(text) when text != ""
    time.sleep(20ms)?
  }
  Err(xsh_test.TestError.Failed(f"{location} did not appear"))
}

proc job(ran: Str) -> Result[Any, Error] {
  json.read(fp"{at(json.decode(ran)?, ["output"])}.job.json")
}

proc succeeded(lab: Lab, given: Map[Any] = {}, changes: Map[Str] = {}) -> Result[Str, Error] {
  let ran = probe(lab, "start", given:, changes:)?
  xsh_test.expect("refused" not in ran, ran)?
  let outcome = ended(lab, ran, given:)?
  xsh_test.expect(at(outcome, ["state"]) == "succeeded" and at(outcome, ["text"]) == TEXT, json.encode(outcome)?)?
  Ok(ran)
}

proc files(directory: Path) -> Result[Str, Error] {
  let names = [entry.name for entry in fs.children(directory)?] |> sort
  Ok(names.join(" "))
}

proc requests_of(upstream: Upstream) -> Result[List[Any], Error] {
  let text = upstream.requests.read_text() ?? ""
  if text.trim() == "" { return Ok([]) }
  Ok([json.decode(line)? for line in text.split("\n") if line.trim() != ""])
}

proc headers_of(request: Any) -> Map[Str] {
  var found: Map[Str] = {}
  for header in json.get(request, ["headers"], []).require(List[Any])? {
    let name = json.get(header, ["name"], "").require(Str)?
    let value = json.get(header, ["value"], "").require(Str)?
    found[name.lower()] = value
  }
  found
}

proc secrets_in(directory: Path) -> Result[List[Str], Error] {
  var hits: List[Str] = []
  for entry in fs.children(directory)? {
    if entry.kind == "dir" {
      hits += secrets_in(entry.path)?
    } else if entry.kind == "file" {
      let text = entry.path.read_text() ?? ""
      if TOKEN in text { hits += [entry.path.display()] }
    }
  }
  Ok(hits)
}

proc files_with(directory: Path, needle: Str) -> Result[List[Str], Error] {
  var hits: List[Str] = []
  if !(directory.exists() ?? false) { return Ok(hits) }
  for entry in fs.children(directory)? {
    if entry.kind == "dir" {
      hits += files_with(entry.path, needle)?
    } else if entry.kind == "file" {
      let text = entry.path.read_text() ?? ""
      if needle in text { hits += [entry.path.display()] }
    }
  }
  Ok(hits)
}

proc sub_given(extra: Map[Any] = {}) -> Map[Any] {
  var given: Map[Any] = {provider: SUB_PROVIDER, model: SUB_MODEL, effort: SUB_EFFORT}
  for {key, value} in extra { given[key] = value }
  given
}

proc stencil_given(extra: Map[Any] = {}) -> Map[Any] {
  var given: Map[Any] = {provider: STENCIL_PROVIDER, model: STENCIL_MODEL, effort: STENCIL_EFFORT}
  for {key, value} in extra { given[key] = value }
  given
}

proc stencil_lab(name: Str) -> Result[Lab, Error] {
  let lab = new_lab(name, "sse")?
  (lab.root / "mode").write("end-turn")?
  Ok(lab)
}

proc stencil_transport() -> Result[Unit, Error] {
  let lab = stencil_lab("stencil-transport")?
  defer { stop_upstream(lab.upstream) }
  let profile = json.read(lab.checkout / "dotfiles/base/.fx/profiles/stencil/settings.json")?
  xsh_test.same("profile provider", at(profile, ["provider"]), STENCIL_PROVIDER)?
  xsh_test.same("profile protocol", at(profile, ["providers", STENCIL_PROVIDER, "protocol"]), "openai-chat-completions")?
  xsh_test.same("profile auth", at(profile, ["providers", STENCIL_PROVIDER, "auth", "type"]), "broker")?
  xsh_test.same("profile base url", at(profile, ["providers", STENCIL_PROVIDER, "base_url"]), "http://127.0.0.1:0/v1")?
  let profile_text = json.encode(profile)?
  for banned in ["api_key", "apiKey", "\"token\"", "cloud.stencil.so"] {
    xsh_test.expect(banned not in profile_text, f"the stencil profile contains {banned}")?
  }
  mode(lab, "gate")?
  let ran = probe(lab, "start", given: stencil_given())?
  xsh_test.expect("refused" not in ran, ran)?
  let output = at(json.decode(ran)?, ["output"])
  let job_record = json.read(fp"{output}.job.json")?
  let home = at(job_record, ["fxHome"])
  xsh_test.same("job provider", at(job_record, ["selection", "provider"]), STENCIL_PROVIDER)?
  xsh_test.same("job model", at(job_record, ["selection", "model"]), STENCIL_MODEL)?
  xsh_test.same("job effort", at(job_record, ["selection", "effort"]), STENCIL_EFFORT)?
  xsh_test.same("job runtime", at(job_record, ["selection", "runtimeVersion"]), RUNTIME)?
  let env_text = json.encode(json.get(job_record, ["env"], null))?
  for banned in ["XFX_BROKER_KEY", "OPENAI_API_KEY", "OPENCODE_API_KEY", "VERCEL_TOKEN_PASS_API_KEY", TOKEN] {
    xsh_test.expect(banned not in env_text, f"the worker env record holds {banned}")?
  }
  let key_file = at(job_record, ["env_files", "XFX_BROKER_KEY"])
  xsh_test.expect(key_file.starts_with("/"), f"the key file path is not absolute: {key_file}")?
  xsh_test.expect(!key_file.starts_with(home + "/"), "the key file is inside the worker FX_HOME")?
  let key_dir = fp"{key_file}".parent()
  let key = wait_saw_key(lab)?.trim()
  xsh_test.same_int("key length", key.count_chars(), 64)?
  xsh_test.expect(!(fp"{key_file}".exists() ?? true), f"the broker key file {key_file} existed while the worker ran")?
  xsh_test.expect(!(key_dir.exists() ?? true), f"the broker key directory {key_dir.display()} existed while the worker ran")?
  let settings = json.read(fp"{home}/settings.json")?
  let port = at(json.get(job_record, ["proxy"], {}).require(Map[Any])?, ["port"])
  xsh_test.same("settings provider", at(settings, ["provider"]), STENCIL_PROVIDER)?
  xsh_test.same("settings protocol", at(settings, ["providers", STENCIL_PROVIDER, "protocol"]), "openai-chat-completions")?
  xsh_test.same("settings auth", at(settings, ["providers", STENCIL_PROVIDER, "auth", "type"]), "broker")?
  xsh_test.same("settings base url", at(settings, ["providers", STENCIL_PROVIDER, "base_url"]), f"http://127.0.0.1:{port}/v1")?
  xsh_test.same("settings model", at(settings, ["models", STENCIL_PROVIDER]), STENCIL_MODEL)?
  xsh_test.same("settings effort", at(settings, ["effort"]), STENCIL_EFFORT)?
  xsh_test.same("settings steps", at(settings, ["max_agent_steps"]), "1000")?
  let tools = [value.require(Str)? for value in json.get(settings, ["tools"], []).require(List[Any])?]
  xsh_test.same("settings tools", tools.join(" "), "read_file write_file edit_file shell")?
  let settings_text = json.encode(settings)?
  for banned in ["api_key", "apiKey", "\"key\"", "\"token\"", "cloud.stencil.so", key] {
    xsh_test.expect(banned not in settings_text, f"the worker settings contain {banned}")?
  }
  let broker_out = fp"{output}.broker.out".read_text() ?? ""
  xsh_test.has("broker banner", broker_out, f"xfx stencil broker listening on 127.0.0.1:{port}")?
  xsh_test.expect(key not in broker_out, "the broker printed its key")?
  let base = f"http://127.0.0.1:{port}/v1"
  let post_body = bytes.from_text(json.encode({model: STENCIL_MODEL, messages: [{role: "user", content: "hi"}], stream: true})?)
  let json_head = [{name: "Content-Type", value: "application/json"}]
  let missing = net.request({method: "POST", url: f"{base}/chat/completions", headers: json_head, body: post_body, timeout: 10s, redirects: 0})?
  xsh_test.same_int("broker missing key", missing.status, 401)?
  let wrong = net.request({method: "POST", url: f"{base}/chat/completions",
                           headers: [{name: "Content-Type", value: "application/json"}, {name: "Authorization", value: "Bearer wrong-key"}],
                           body: post_body, timeout: 10s, redirects: 0})?
  xsh_test.same_int("broker wrong key", wrong.status, 401)?
  let unlisted_body = bytes.from_text(json.encode({model: "other-model", messages: [], stream: true})?)
  let unlisted = net.request({method: "POST", url: f"{base}/chat/completions",
                              headers: [{name: "Content-Type", value: "application/json"}, {name: "Authorization", value: f"Bearer {key}"}],
                              body: unlisted_body, timeout: 10s, redirects: 0})?
  xsh_test.same_int("broker unlisted model", unlisted.status, 403)?
  xsh_test.has("broker model_not_allowed", unlisted.body.utf8() ?? "", "model_not_allowed")?
  let models = net.request({method: "GET", url: f"{base}/models", headers: [{name: "Authorization", value: f"Bearer {key}"}], timeout: 10s, redirects: 0})?
  xsh_test.same_int("broker models", models.status, 200)?
  (lab.root / "xfx-release").write("go\n")?
  let outcome = ended(lab, ran, given: stencil_given())?
  xsh_test.expect(at(outcome, ["state"]) == "succeeded" and at(outcome, ["text"]) == TEXT, json.encode(outcome)?)?
  xsh_test.same("the ACP worker received the broker key", (fp"{lab.root}/xfx-acp-saw-key".read_text() ?? "").trim(), key)?
  xsh_test.expect(!(fp"{key_file}".exists() ?? true), f"the broker key file {key_file} survived teardown")?
  let proxy = json.get(job_record, ["proxy"], {}).require(Map[Any])?
  let broker_pid = json.get(proxy, ["pid"], 0).require(Int)?
  xsh_test.expect(!(bridge_lab.alive(f"{broker_pid}")?), "the broker process survived teardown")?
  let receipt = json.read(fp"{output}")?
  xsh_test.same("receipt reason", at(receipt, ["reason"]), "end_turn")?
  xsh_test.same("receipt termination", at(receipt, ["termination"]), "verified")?
  xsh_test.same("receipt provider", at(receipt, ["selection", "provider"]), STENCIL_PROVIDER)?
  xsh_test.same("receipt model", at(receipt, ["selection", "model"]), STENCIL_MODEL)?
  xsh_test.same("receipt effort", at(receipt, ["selection", "effort"]), STENCIL_EFFORT)?
  let requests = broker_requests(lab)?
  let completions = [row for row in requests if at(row, ["path"]) == "/v1/chat/completions" and at(row, ["authorized"]) == "true" and at(row, ["model"]) == STENCIL_MODEL]
  xsh_test.same_int("broker worker completions", completions.len(), 1)?
  xsh_test.same("broker request model", at(completions[0], ["model"]), STENCIL_MODEL)?
  xsh_test.same("broker request stream", at(completions[0], ["stream_true"]), "true")?
  let request_log = (lab.root / "xfx-broker-requests.jsonl").read_text() ?? ""
  xsh_test.expect(key not in request_log, "the broker request log holds a secret")?
  for needle in [key, TOKEN] {
    let hits = files_with(lab.logs, needle)? + files_with(fp"{home}", needle)? + files_with(lab.root / ".local/share", needle)?
    xsh_test.same(f"files holding secret {needle[..8]}", hits.join(" "), "")?
  }
  let calls = (fp"{lab.root}/xfx-calls".read_text() ?? "").split("\n") |> sort
  let call_text = calls.join("\n")
  xsh_test.expect("login" not in call_text, f"usr launched a login command: {call_text}")?
  xsh_test.expect(key not in call_text, "the launcher arguments hold a secret")?
  Ok()
}

proc sub_status(account: Str = "acct-fixture", host_id: Str = "host-fixture", configured: Bool = true, cached: Bool = true, expired: Bool = false,
                plan_usage: Bool = true, models: Int = 1) -> Map[Any] {
  var fetched: Any = null
  var expires_at: Any = null
  var model_count: Any = null
  if cached { fetched = 1; expires_at = 9999999999999; model_count = models }
  let entitlement: Map[Any] = {cached: cached, fetched_at: fetched, expires_at: expires_at, expired: expired, model_count: model_count}
  var host: Any = null
  var account_map: Any = null
  if configured {
    host = host_id
    account_map = {subject: account, email: SUB_EMAIL}
  }
  {configured: configured, plan_usage: plan_usage, host_id: host, account: account_map, scopes: ["chatgpt.tokens.use.direct"],
   expires_at: 9999999999999, expired: false, entitlement: entitlement, limits: {known: false, last_event: null}}
}

proc write_status(lab: Lab, value: Any) -> Result[Unit, Error] {
  (lab.root / "xfx-subscription-status.json").write(json.encode(value)? + "\n")?
  Ok()
}

proc raw_status(lab: Lab, text: Str) -> Result[Unit, Error] {
  (lab.root / "xfx-subscription-status.json").write(text)?
  Ok()
}

proc broker_mode(lab: Lab, name: Str) -> Result[Unit, Error] {
  (lab.root / "xfx-subscription-broker-mode").write(name)?
  Ok()
}

proc broker_requests(lab: Lab) -> Result[List[Any], Error] {
  let text = (lab.root / "xfx-broker-requests.jsonl").read_text() ?? ""
  if text.trim() == "" { return Ok([]) }
  Ok([json.decode(line)? for line in text.split("\n") if line.trim() != ""])
}

proc subscription_lab(name: Str) -> Result[Lab, Error] {
  let lab = new_lab(name, "sse")?
  switched(lab, "xfx-subscription", true)?
  (lab.root / "mode").write("end-turn")?
  Ok(lab)
}

proc scoped_profile() -> Result[Unit, Error] {
  let lab = new_lab("scoped-profile", "sse")?
  defer { stop_upstream(lab.upstream) }
  let writer_ran = succeeded(lab)?
  let writer_job = job(writer_ran)?
  let home = fp"{at(writer_job, ["fxHome"])}"
  let settings = json.read(home / "settings.json")?
  let template = json.read(lab.checkout / "dotfiles/base/.fx/profiles/worker/settings.json")?
  let port = at(json.get(writer_job, ["proxy"], {}).require(Map[Any])?, ["port"])
  for field in ["schema", "provider", "models", "effort", "tools", "permission", "interactive"] {
    xsh_test.same(f"worker {field}", json.encode(json.get(settings, [field], null))?, json.encode(json.get(template, [field], null))?)?
  }
  xsh_test.same("worker protocol", at(settings, ["providers", PROVIDER, "protocol"]), at(template, ["providers", PROVIDER, "protocol"]))?
  xsh_test.same("worker auth", at(settings, ["providers", PROVIDER, "auth", "type"]), "none")?
  xsh_test.same("worker base_url", at(settings, ["providers", PROVIDER, "base_url"]), f"http://127.0.0.1:{port}/v1")?
  xsh_test.same("worker auto upgrade", at(settings, ["auto_upgrade"]), "false")?
  xsh_test.same("worker step limit", at(settings, ["max_agent_steps"]), "1000")?
  xsh_test.same("worker workspaces", json.encode(json.get(settings, ["workspaces"], null))?, json.encode({[at(writer_job, ["cwd"])]: {enableAllProjectMcpServers: false}})?)?
  xsh_test.same_int("worker settings mode", fs.stat(home / "settings.json", follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  xsh_test.same_int("worker home mode", fs.stat(home, follow_symlinks: false)?.mode.bit_and(0o777), 0o700)?
  for name in ["hooks.json", "hooks-trust.json", "mcp.json"] {
    xsh_test.same_int(f"{name} mode", fs.stat(home / name, follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  }
  let hooks = json.read(home / "hooks.json")?
  let hook_events = ["PreToolUse", "PostToolUse", "UserPromptSubmit", "SessionStart", "Stop"]
  let hook_counts: Map[Int] = {PreToolUse: 1, PostToolUse: 3, UserPromptSubmit: 1, SessionStart: 1, Stop: 2}
  let hook_matchers: Map[List[Str]] = {
    PreToolUse: ["shell"], PostToolUse: ["shell|edit_file|write_file", "edit_file|write_file", ""],
    UserPromptSubmit: [""], SessionStart: [""], Stop: ["", ""],
  }
  let hook_args: Map[List[Str]] = {
    PreToolUse: ["shellrule"], PostToolUse: ["disk", "standards", "mail PostToolUse"],
    UserPromptSubmit: ["mail UserPromptSubmit"], SessionStart: ["disk"], Stop: ["mail Stop", "hook"],
  }
  let hook_timeouts: Map[List[Int]] = {
    PreToolUse: [5], PostToolUse: [5, 5, 10], UserPromptSubmit: [10], SessionStart: [5], Stop: [10, 10],
  }
  for event in hook_events {
    let groups = json.get(hooks, ["hooks", event], []).require(List[Any])?
    xsh_test.same_int(f"{event} hook groups", groups.len(), hook_counts.get(event) ?? 0)?
    let matchers = hook_matchers[event]
    let arguments = hook_args[event]
    for index in range(groups.len()) {
      xsh_test.same(f"{event} hook matcher", at(groups[index], ["matcher"]), matchers[index])?
      let handlers = json.get(groups[index], ["hooks"], []).require(List[Any])?
      xsh_test.same_int(f"{event} hook handlers", handlers.len(), 1)?
      xsh_test.same("handler type", json.get(handlers[0], ["type"], "").require(Str)?, "command")
      xsh_test.same_int(f"{event} hook timeout", json.get(handlers[0], ["timeout"], 0).require(Int)?, hook_timeouts[event][index])?
      let command = json.get(handlers[0], ["command"], "").require(Str)?
      let prefix = if arguments[index] == "hook" {
        "h=\"$HOME/.local/bin/agent-goal\"; [ -x \"$h\" ] && exec \"$h\" "
      } else {
        "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" "
      }
      xsh_test.expect(f"exec \"$h\" {arguments[index]}" in command and prefix in command, f"hook command: {command}")?
    }
  }
  let trust = json.read(home / "hooks-trust.json")?
  xsh_test.same("trust version", at(trust, ["version"]), "1")?
  let approved = json.get(trust, ["approved"], []).require(List[Any])?
  xsh_test.same_int("approved count", approved.len(), 1)?
  xsh_test.same("approved path", at(approved[0], ["path"]), f"{home}/hooks.json")?
  let golden = json.read(lab.checkout / "tools/policy/tests/fixtures/xfx-hooks-trust.json")?
  xsh_test.same("approved hash", at(approved[0], ["hooks_sha256"]), at(golden, ["hooks_sha256"]))?
  let mcp = json.read(home / "mcp.json")?
  xsh_test.same("mcp servers", json.encode(mcp)?, json.encode({mcp: {"agent-mail": {command: "agent-mail", args: ["mcp"]}, goal: {command: "agent-goal", args: ["mcp"]}}})?)?
  let agents = home / ".agents/instructions/AGENTS.md"
  xsh_test.expect(agents.exists()?, "the scoped instructions are missing")?
  xsh_test.same("instructions contract", agents.read_text()?, (lab.checkout / "dotfiles/base/.agents/instructions/AGENTS.md").read_text()?)?
  xsh_test.same_int("instructions mode", fs.stat(agents, follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  xsh_test.same("worker secret files", (secrets_in(lab.logs)? + secrets_in(home)?).join(" "), "")?
  let scout_ran = succeeded(lab, given: {read_only: true})?
  let scout_job = job(scout_ran)?
  let scout_home = fp"{at(scout_job, ["fxHome"])}"
  let scout_settings = json.read(scout_home / "settings.json")?
  let scout_template = json.read(lab.checkout / "dotfiles/base/.fx/profiles/scout/settings.json")?
  for field in ["schema", "provider", "models", "effort", "tools", "permission", "interactive"] {
    xsh_test.same(f"scout {field}", json.encode(json.get(scout_settings, [field], null))?, json.encode(json.get(scout_template, [field], null))?)?
  }
  let scout_port = at(json.get(scout_job, ["proxy"], {}).require(Map[Any])?, ["port"])
  xsh_test.same("scout base_url", at(scout_settings, ["providers", PROVIDER, "base_url"]), f"http://127.0.0.1:{scout_port}/v1")?
  xsh_test.expect((scout_home / "hooks.json").exists()? and (scout_home / "hooks-trust.json").exists()? and (scout_home / "mcp.json").exists()?, "the scout has no scoped profile")?
  xsh_test.same("scout instructions", (scout_home / ".agents/instructions/AGENTS.md").read_text()?, (lab.checkout / "dotfiles/base/.agents/instructions/AGENTS.md").read_text()?)?
  Ok()
}

proc writer() -> Result[Unit, Error] {
  let lab = new_lab("writer", "sse")?
  defer { stop_upstream(lab.upstream) }
  let ran = succeeded(lab)?
  let first = job(ran)?
  let home = at(first, ["fxHome"])
  let settings = fp"{home}/settings.json".read_text()?
  let decoded = json.decode(settings)?
  xsh_test.expect("\"permission\":{\"*\":\"deny\"," in settings, "the catch-all permission rule is not the first")?
  xsh_test.same("the shell permissions", [at(decoded, ["permission", name]) for name in ["bash", "shell", "terminal", "edit", "subagent", "web_fetch"]].join(" "), "ask ask ask allow deny deny")?
  xsh_test.same("the tools", [at(decoded, ["tools", 0]), at(decoded, ["tools", 1]), at(decoded, ["tools", 2]), at(decoded, ["tools", 3])].join(" "), "read_file write_file edit_file shell")?
  xsh_test.same("the protocol", at(decoded, ["providers", PROVIDER, "protocol"]), "openai-chat-completions")?
  xsh_test.same("the auth", at(decoded, ["providers", PROVIDER, "auth", "type"]), "none")?
  xsh_test.same("the model", at(decoded, ["models", PROVIDER]), MODEL)?
  xsh_test.same("the step limit", at(decoded, ["max_agent_steps"]), "1000")?
  xsh_test.same("the goal", at(decoded, ["auto_upgrade"]), "false")?
  xsh_test.same_int("the settings mode", fs.stat(fp"{home}/settings.json", follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  xsh_test.same_int("the private home", fs.stat(fp"{home}", follow_symlinks: false)?.mode.bit_and(0o777), 0o700)?
  xsh_test.expect((fp"{home}/hooks.json".exists()?) and (fp"{home}/hooks-trust.json".exists()?), "the scoped XFX hooks are missing")?
  xsh_test.same("the executable", at(first, ["executable"]), f"{lab.root}/.local/bin/xfx")?
  let args = [value.require(Str)? for value in json.get(first, ["args"], []).require(List[Any])?]
  xsh_test.same("the launcher arguments", args.join(" "),
                f"acp --provider {PROVIDER} --model {MODEL} --effort high --log-file {at(json.decode(ran)?, ["output"])}.acp.log")?
  xsh_test.same("the shell approval", at(first, ["approve_shell"]), "true")?
  xsh_test.same("the ungated tools", json.encode(json.get(first, ["ungated_tools"], null))?, "[]")?
  let proxy = json.get(first, ["proxy"], {}).require(Map[Any])?
  let port = at(proxy, ["port"])
  xsh_test.same("the loopback base URL", at(decoded, ["providers", PROVIDER, "base_url"]), f"http://127.0.0.1:{port}/v1")?
  let requests = requests_of(lab.upstream)?
  xsh_test.same_int("the upstream requests", requests.len(), 1)?
  let headers = headers_of(requests[0])
  xsh_test.same("the upstream authorization", headers.get("authorization") ?? "", f"Bearer {TOKEN}")?
  xsh_test.same("the upstream content type", headers.get("content-type") ?? "", "application/json")?
  xsh_test.expect("x-opencode-session" in headers and (headers.get("x-opencode-session") ?? "") != "", f"the session header is missing from {json.encode(headers)?}")?
  xsh_test.expect(TOKEN not in json.encode(first)? and TOKEN not in settings, "the proxy token reached the job record or settings")?
  let scanned = secrets_in(lab.logs)? + secrets_in(fp"{home}")?
  xsh_test.same("files holding the token", scanned.join(" "), "")?
  xsh_test.expect((fp"{at(json.decode(ran)?, ["output"])}.acp.log.fixture".read_text() ?? "").starts_with("ok "), "the fixture did not see a streamed reply")?
  let token = probe(lab, "token", ran:)?
  xsh_test.expect(token.starts_with(f"xfx:{RUNTIME}:"), f"the token is {token}")?
  xsh_test.same("the preflight", probe(lab, "preflight", given: {resume: token})?, "ok")?
  let old_settings = settings
  let old_port = port
  let again = succeeded(lab, given: {resume: token})?
  let second = job(again)?
  let new_port = at(json.get(second, ["proxy"], {}).require(Map[Any])?, ["port"])
  xsh_test.expect(at(second, ["fxHome"]) == home and at(second, ["resume"]) == "0123456789abcdef0123456789abcdef", "the resumed run left its session")?
  xsh_test.same("the resumed token", probe(lab, "token", ran: again)?, token)?
  let new_settings = fp"{home}/settings.json".read_text()?
  let new_decoded = json.decode(new_settings)?
  xsh_test.same("the resumed port", at(new_decoded, ["providers", PROVIDER, "base_url"]), f"http://127.0.0.1:{new_port}/v1")?
  xsh_test.expect(new_port != old_port, f"the resumed run kept port {new_port}")?
  xsh_test.same("the settings besides the port", new_settings.replace(f"127.0.0.1:{new_port}", with: "127.0.0.1:PORT"), old_settings.replace(f"127.0.0.1:{old_port}", with: "127.0.0.1:PORT"))?
  xsh_test.same_int("the resumed settings mode", fs.stat(fp"{home}/settings.json", follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  xsh_test.same_int("the upstream requests after resume", requests_of(lab.upstream)?.len(), 2)?
  Ok()
}

proc scout() -> Result[Unit, Error] {
  let lab = new_lab("scout", "sse")?
  defer { stop_upstream(lab.upstream) }
  let first = job(succeeded(lab, given: {read_only: true})?)?
  let home = fp"{at(first, ["fxHome"])}"
  let settings = json.read(home / "settings.json")?
  let tools = json.get(settings, ["tools"], []).require(List[Any])?
  xsh_test.same("the tools", [value.require(Str)? for value in tools].join(" "), "read_file")?
  xsh_test.same("the shell permission", at(settings, ["permission", "shell"]), "deny")?
  xsh_test.same("the bash permission", at(settings, ["permission", "bash"]), "deny")?
  xsh_test.same("the edit permission", at(settings, ["permission", "edit"]), "deny")?
  xsh_test.same("the read permission", at(settings, ["permission", "read"]), "allow")?
  xsh_test.same("the supervisor's shell approval", at(first, ["approve_shell"]), "false")?
  xsh_test.expect((home / "hooks.json").exists()? and (home / "mcp.json").exists()? and (home / "hooks-trust.json").exists()?, "the scout has no scoped profile")?
  Ok()
}


proc mode(lab: Lab, name: Str) -> Result[Unit, Error] {
  (lab.root / "mode").write(name)?
  Ok()
}

proc provider_mode(lab: Lab, provider: Str, name: Str) -> Result[Unit, Error] {
  (lab.root / f"mode-{provider}").write(name)?
  Ok()
}

proc root_mode(root: Path, name: Str) -> Result[Unit, Error] {
  (root / "mode").write(name)?
  Ok()
}

proc root_provider_mode(root: Path, provider: Str, name: Str) -> Result[Unit, Error] {
  (root / f"mode-{provider}").write(name)?
  Ok()
}

proc routes_line(lab: Lab, tier: Str = "worker") -> Result[Str, Error] {
  let listed = json.decode(probe(lab, "routes", given: {tier: tier})?)?
  let rows = listed.require(List[Any])?
  Ok([f"{json.get(row, ["executor"], "").require(Str)?}:{json.get(row, ["provider"], "").require(Str)?}/{json.get(row, ["model"], "").require(Str)?}/{json.get(row, ["effort"], "").require(Str)?}" for row in rows].join(" "))
}

proc plan_of_lab(lab: Lab, tier: Str = "worker") -> Result[Map[Any], Error] {
  let shown = json.decode(probe(lab, "plan", given: {tier: tier})?)?
  shown.require(Map[Any])
}

proc exhaust_routes(lab: bridge_lab.Lab, keys: List[Str]) -> Result[Unit, Error] {
  lab.state.mkdir(parents: true)?
  var routes: Map[Any] = {}
  for key in keys { routes[key] = {until: 9999999999999, reason: "fixture exhaustion", recorded_at: "2026-01-01T00:00:00.000Z"} }
  (lab.state / "exhaustion.json").write(json.encode({schema_version: 1, routes: routes, probes: {}})? + "\n")?
  Ok()
}

proc switched_off() -> Result[Unit, Error] {
  let lab = new_lab("switched-off", "sse")?
  defer { stop_upstream(lab.upstream) }
  let marker = lab.root / "spawned"
  let xsh = applet.current_exe()?.display()
  let modules: Map[Str] = {XSH_MODULE_PATH: f"{lab.checkout}/tools/policy"}
  let reasons: Map[Str] = {
    xfx: "XFX is disabled in harnesses.json", "opencode-go": "OpenCode Go is disabled in harnesses.json",
    "subagent-bridge": "subagent-bridge is disabled in harnesses.json",
  }
  for {key: id, value: reason} in reasons {
    switched(lab, id, false)?
    xsh_test.same(f"without {id}", probe(lab, "available")?, "false")?
    let answer = json.decode(probe(lab, "start")?)?
    xsh_test.expect(reason in at(answer, ["refused"]), f"{id}: {json.encode(answer)?}")?
    xsh_test.same(f"the files of a start without {id}", files(lab.logs)?, "")?
    let stem = lab.root / f"supervisor-{id}"
    fp"{stem}.job".write(json.encode({
      nonce: "off", executable: "/bin/sh", args: ["-c", f": >{marker}"], cwd: lab.work.display(), env: {}, env_files: {}, wallMs: 1000,
      output: f"{stem}.out", errors: f"{stem}.err", prompt: "fixture", acp_log: f"{stem}.acp", events: f"{stem}.events",
      selection: {provider: PROVIDER, model: MODEL, effort: "high", runtimeVersion: RUNTIME}, ungated_tools: [],
      approve_shell: false, executor: "xfx",
    })?)?
    let ran = xsh_test.exec([xsh, f"{lab.checkout}/tools/subagent-bridge/src/fx_acp_supervisor.xsh", f"{stem}.job"], lab.work, overlay: modules, drop: bridge_checkout.MARKERS)?
    xsh_test.same_int(f"the supervisor without {id}", ran.code, 1)?
    let receipt = json.read(fp"{stem}.out")?
    xsh_test.same(f"the receipt without {id}", at(receipt, ["reason"]) + at(receipt, ["child_pid"]), "spawn")?
    xsh_test.has(f"the supervisor message without {id}", at(receipt, ["stderr"]), reason)?
    xsh_test.expect(!(fp"{stem}.err".exists()?), f"{id}: the supervisor opened its error log")?
    switched(lab, id, true)?
  }
  xsh_test.expect(!marker.exists()?, "a command was started")?
  xsh_test.same("the restored runtime", probe(lab, "available")?, "true")?
  Ok()
}

proc available() -> Result[Unit, Error] {
  let lab = new_lab("available", "sse")?
  defer { stop_upstream(lab.upstream) }
  xsh_test.same("the pinned runtime", probe(lab, "available")?, "true")?
  let launcher = lab.root / ".local/bin/xfx"
  let saved_launcher = launcher.read_text()?
  launcher.remove()?
  xsh_test.same("without a launcher", probe(lab, "available")?, "false")?
  xsh_test.same("the refusal without a launcher", at(json.decode(probe(lab, "start")?)?, ["refused"]), "Pinned XFX runtime/provider unavailable")?
  xsh_test.same("the files without a launcher", files(lab.logs)?, "")?
  xsh_test.write_exec(launcher, "#!/bin/sh\nprintf '0.0.21\\n'\n")?
  xsh_test.same("a foreign launcher", probe(lab, "available")?, "false")?
  xsh_test.same("the refusal of a foreign launcher", at(json.decode(probe(lab, "start")?)?, ["refused"]), "Pinned XFX runtime/provider unavailable")?
  xsh_test.write_exec(launcher, saved_launcher)?
  install_pin(lab.checkout, bytes.from_text("another pin").sha256().hex())?
  xsh_test.same("another digest", probe(lab, "available")?, "false")?
  xsh_test.same("the refusal of another digest", at(json.decode(probe(lab, "start")?)?, ["refused"]), "Pinned XFX runtime/provider unavailable")?
  install_pin(lab.checkout, lab.digest)?
  let main = lab.payload / "src/main.xsh"
  let saved_main = main.read_text()?
  main.remove()?
  xsh_test.same("a payload missing a file", probe(lab, "available")?, "false")?
  xsh_test.same("the refusal of an incomplete payload", at(json.decode(probe(lab, "start")?)?, ["refused"]), "Pinned XFX runtime/provider unavailable")?
  main.write(saved_main)?
  let xfx = lab.payload / "xfx"
  let saved_xfx = xfx.read_text()?
  xsh_test.write_exec(xfx, saved_xfx.replace("printf '0.0.21\\n'", with: "printf '0.0.20\\n'"))?
  xsh_test.same("another version", probe(lab, "available")?, "false")?
  xsh_test.same("the refusal of another version", at(json.decode(probe(lab, "start")?)?, ["refused"]), "Pinned XFX runtime/provider unavailable")?
  xsh_test.write_exec(xfx, saved_xfx)?
  xsh_test.same("the restored runtime", probe(lab, "available")?, "true")?
  xsh_test.same("the files of refused starts", files(lab.logs)?, "")?
  Ok()
}

proc changed() -> Result[Unit, Error] {
  let lab = new_lab("changed", "sse")?
  defer { stop_upstream(lab.upstream) }
  let ran = succeeded(lab)?
  let token = probe(lab, "token", ran:)?
  let home = fp"{at(job(ran)?, ["fxHome"])}"
  let other = lab.root / "other"
  other.mkdir()?
  let identity = "XFX resume identity/worktree/pin mismatch"
  xsh_test.same("another worktree", probe(lab, "preflight", given: {resume: token, directory: other.display()})?, identity)?
  xsh_test.same("another effort", probe(lab, "preflight", given: {resume: token, effort: "low"})?, identity)?
  xsh_test.same("another state directory", probe(lab, "preflight", given: {resume: token, logs: other.display()})?, identity)?
  xsh_test.same("another release", probe(lab, "preflight", given: {resume: token.replace(RUNTIME, with: "0.0.20")})?, "Unsupported XFX resume token")?
  xsh_test.same("a writer resumed as a scout", probe(lab, "preflight", given: {resume: token, read_only: true})?, "XFX saved configuration changed; refusing to resume")?
  let settings = json.read(home / "settings.json")?
  (home / "settings.json").write(json.encode(json.set(settings, ["permission", "web_fetch"], "allow")?)?)?
  xsh_test.same("a loosened permission", probe(lab, "preflight", given: {resume: token})?, "XFX saved configuration changed; refusing to resume")?
  let before = files(lab.logs)?
  let answer = json.decode(probe(lab, "start", given: {resume: token})?)?
  xsh_test.expect("refusing to resume" in at(answer, ["refused"]) and files(lab.logs)? == before, "a refused continuation left files")?
  let mismatched = json.decode(probe(lab, "start", given: {resume: token, directory: other.display()})?)?
  xsh_test.expect(identity in at(mismatched, ["refused"]) and files(lab.logs)? == before, "a mismatched continuation left files")?
  (home / "settings.json").remove()?
  xsh_test.same("no configuration", probe(lab, "preflight", given: {resume: token})?, "XFX saved configuration is missing; refusing to resume")?
  Ok()
}

proc cancelled() -> Result[Unit, Error] {
  let lab = new_lab("cancelled", "sse")?
  defer { stop_upstream(lab.upstream) }
  mode(lab, "hold")?
  let ran = probe(lab, "start")?
  xsh_test.expect("refused" not in ran, ran)?
  let output = at(json.decode(ran)?, ["output"])
  let _ = eventually(fp"{output}.native.json")?
  let _ = eventually(lab.upstream.requests)?
  xsh_test.same("the cancellation", probe(lab, "cancel", ran:)?, "true")?
  let outcome = ended(lab, ran)?
  xsh_test.same("the outcome", at(outcome, ["state"]), "cancelled")?
  let token = probe(lab, "token", ran:)?
  xsh_test.expect(token.starts_with(f"xfx:{RUNTIME}:"), f"the token is {token}")?
  mode(lab, "end-turn")?
  let _ = succeeded(lab, given: {resume: token})?
  Ok()
}

proc crash() -> Result[Unit, Error] {
  let lab = new_lab("crash", "sse")?
  defer { stop_upstream(lab.upstream) }
  mode(lab, "crash")?
  let ran = probe(lab, "start")?
  xsh_test.expect("refused" not in ran, ran)?
  let outcome = ended(lab, ran)?
  xsh_test.same("the crash outcome", at(outcome, ["state"]), "failed")?
  xsh_test.expect("crash" in at(outcome, ["error"]), f"the crash error is {json.encode(outcome)?}")?
  let token = probe(lab, "token", ran:)?
  xsh_test.expect(token.starts_with(f"xfx:{RUNTIME}:"), f"the token is {token}")?
  mode(lab, "end-turn")?
  xsh_test.same("the preflight", probe(lab, "preflight", given: {resume: token})?, "ok")?
  let again = succeeded(lab, given: {resume: token})?
  xsh_test.same("the native session", at(job(again)?, ["resume"]), "0123456789abcdef0123456789abcdef")?
  xsh_test.same("the token after resume", probe(lab, "token", ran: again)?, token)?
  Ok()
}

type Reply = {status: Int, kind: Str, text: Str}

proc send_raw(port: Int, method: Str, path: Str, headers: List[Any], body: Str) -> Result[Reply, Error] {
  let answer = net.request({method: method, url: f"http://127.0.0.1:{port}{path}", headers: headers, body: bytes.from_text(body), timeout: 10s, redirects: 0, max_body_bytes: 1048576})?
  var kind = ""
  for header in answer.headers {
    if header.name.lower() == "content-type" { kind = header.value.split(";")[0].trim().lower() }
  }
  Ok(Reply(status: answer.status, kind: kind, text: answer.body.utf8() ?? ""))
}

proc proxy_refuses() -> Result[Unit, Error] {
  for name in ["json", "error"] {
    let mode = name
    let lab = new_lab(f"proxy-{name}", mode)?
    defer { stop_upstream(lab.upstream) }
    let ran = probe(lab, "start")?
    xsh_test.expect("refused" not in ran, ran)?
    let outcome = ended(lab, ran)?
    xsh_test.same(f"{name}: the outcome", at(outcome, ["state"]), "failed")?
    let output = at(json.decode(ran)?, ["output"])
    let receipt = json.read(fp"{output}")?
    let answer = if mode == "json" { "provider proxy answered 502" } else { "provider proxy answered 503" }
    xsh_test.has(f"{name}: the worker error", at(receipt, ["stderr"]), answer)?
    xsh_test.same_int(f"{name}: the upstream requests", requests_of(lab.upstream)?.len(), 1)?
    let home = fp"{at(job(ran)?, ["fxHome"])}"
    xsh_test.same(f"{name}: the token files", (secrets_in(lab.logs)? + secrets_in(fp"{home}")?).join(" "), "")?
  }
  let lab = new_lab("proxy-protocol", "sse")?
  defer { stop_upstream(lab.upstream) }
  mode(lab, "hold")?
  let ran = probe(lab, "start")?
  xsh_test.expect("refused" not in ran, ran)?
  let output = at(json.decode(ran)?, ["output"])
  let _ = eventually(fp"{output}.native.json")?
  let home = fp"{at(job(ran)?, ["fxHome"])}"
  let settings = json.read(home / "settings.json")?
  let base = at(settings, ["providers", PROVIDER, "base_url"])
  let port = base["http://127.0.0.1:".count_chars()..].split("/")[0].parse_int()?
  for _ in range(200) { if requests_of(lab.upstream)?.len() >= 1 { break } time.sleep(20ms)? }
  let before = requests_of(lab.upstream)?.len()
  let body_ok = json.encode({model: MODEL, stream: true, stream_options: {include_usage: true}, messages: [{role: "user", content: "hi"}]})?
  let body_bad = json.encode({model: "another-model", stream: true, messages: [{role: "user", content: "hi"}]})?
  let body_quiet = json.encode({model: MODEL, stream: false, messages: [{role: "user", content: "hi"}]})?
  let headers: List[Any] = [{name: "Content-Type", value: "application/json"}]
  let get = send_raw(port, "GET", "/v1/chat/completions", [], "")?
  xsh_test.same_int("GET status", get.status, 404)?
  xsh_test.has("GET message", get.text, "only POST /v1/chat/completions is served")?
  let wrong_path = send_raw(port, "POST", "/v1/models", headers, body_ok)?
  xsh_test.same_int("another path", wrong_path.status, 404)?
  let wrong_model = send_raw(port, "POST", "/v1/chat/completions", headers, body_bad)?
  xsh_test.same_int("another model", wrong_model.status, 400)?
  xsh_test.has("another model message", wrong_model.text, "only a streaming request for the configured model is served")?
  let not_stream = send_raw(port, "POST", "/v1/chat/completions", headers, body_quiet)?
  xsh_test.same_int("a non-stream request", not_stream.status, 400)?
  xsh_test.same_int("the upstream after refusals", requests_of(lab.upstream)?.len(), before)?
  let rogue: List[Any] = [{name: "Content-Type", value: "application/json"}, {name: "Authorization", value: "Bearer worker-supplied-secret"}]
  let streamed = send_raw(port, "POST", "/v1/chat/completions", rogue, body_ok)?
  xsh_test.same_int("the streamed reply", streamed.status, 200)?
  xsh_test.same("the streamed type", streamed.kind, "text/event-stream")?
  xsh_test.has("the streamed terminator", streamed.text, "data: [DONE]")?
  let after = requests_of(lab.upstream)?
  xsh_test.same_int("the upstream after the stream", after.len(), before + 1)?
  let headers_seen = headers_of(after[-1])
  xsh_test.same("the proxy token", headers_seen.get("authorization") ?? "", f"Bearer {TOKEN}")?
  xsh_test.expect("worker-supplied-secret" not in json.encode(after[-1])?, "a worker authorization header reached the upstream")?
  xsh_test.expect((headers_seen.get("x-opencode-session") ?? "") != "", "the proxy dropped the session header")?
  xsh_test.same("the streamed request model", at(json.decode(json.get(after[-1], ["body"], "{}").require(Str)?)?, ["model"]), MODEL)?
  xsh_test.same("the token files", (secrets_in(lab.logs)? + secrets_in(fp"{home}")?).join(" "), "")?
  xsh_test.same("the cancellation", probe(lab, "cancel", ran:)?, "true")?
  let outcome = ended(lab, ran)?
  xsh_test.same("the held outcome", at(outcome, ["state"]), "cancelled")?
  Ok()
}

type BridgeLab = {lab: bridge_lab.Lab, upstream: Upstream}

proc updates_of(output: Str) -> Result[List[Any], Error] {
  let text = fp"{output}.events.ndjson".read_text() ?? ""
  var updates: List[Any] = []
  for line in text.split("\n") {
    if line.trim() == "" { continue }
    updates += [json.get(json.decode(line)?, ["update"], null)]
  }
  Ok(updates)
}

proc decision_lines(output: Str) -> Result[List[Str], Error] {
  var lines: List[Str] = []
  for update in updates_of(output)? {
    if at(update, ["sessionUpdate"]) != "permission_request_decided" { continue }
    let option = at(update, ["decision", "optionId"])
    let reason = at(update, ["decision", "reason"])
    let command = at(update, ["params", "toolCall", "rawInput", "command"])
    lines += [f"{option}|{reason}|{command}"]
  }
  Ok(lines)
}

proc tool_statuses(output: Str) -> Result[List[Str], Error] {
  var order: List[Str] = []
  var statuses: Map[Str] = {}
  for update in updates_of(output)? {
    let kind = at(update, ["sessionUpdate"])
    if kind != "tool_call" and kind != "tool_call_update" { continue }
    let id = at(update, ["toolCallId"])
    if id not in order { order += [id] }
    let status = at(update, ["status"])
    if status != "" { statuses[id] = status }
  }
  Ok([f"{id}={statuses.get(id) ?? ""}" for id in order])
}

proc waited(lab: bridge_lab.Lab, id: Str, changes: Map[Str] = {}, tries: Int = 1000) -> Result[Any, Error] {
  for _ in range(tries) {
    let found = bridge_lab.status(lab, id, changes: changes)?
    return Ok(found) when at(found, ["state"]) not in ["running", "queued"]
    time.sleep(50ms)?
  }
  Err(xsh_test.TestError.Failed("the worker did not end"))
}

proc new_bridge_lab(name: Str) -> Result[BridgeLab, Error] {
  let lab = bridge_lab.create(source, temp, name)?
  let upstream = start_upstream(lab.root, "sse")?
  errdefer { stop_upstream(upstream) }
  xsh_test.write_exec(lab.root / ".local/bin/opencode", OPENCODE)?
  xsh_test.write_exec(lab.root / ".local/bin/usr-hook", RULE)?
  let digest = payload_digest()
  let payload = write_payload(lab.root, digest)?
  write_launcher(lab.root, payload)?
  (lab.root / "xfx-upstream.port").write(f"{upstream.port}\n")?
  rewrite_base_url(lab.checkout, upstream.port)?
  install_pin(lab.checkout, digest)?
  bridge_lab.routes(lab, ["xfx", "xfx-worker", "opencode-go"])?
  (lab.root / "mode").write("end-turn")?
  Ok(BridgeLab(lab:, upstream:))
}

proc bridge() -> Result[Unit, Error] {
  let found = new_bridge_lab("bridge")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share"}
  let id = bridge_lab.start(lab, tier: "worker", scope: {attempt_limit: 2}, changes:)?
  let record = json.read(lab.state / f"{id}.json")?
  xsh_test.same("the plan kind", bridge_lab.at(record, ["plan", "kind"]), "xfx-fallback")?
  xsh_test.same("the plan provider", bridge_lab.at(record, ["plan", "xfx", "provider"]), PROVIDER)?
  xsh_test.same("the plan model", bridge_lab.at(record, ["plan", "xfx", "model"]), MODEL)?
  xsh_test.same("the plan runtime", bridge_lab.at(record, ["plan", "xfx", "runtimeVersion"]), RUNTIME)?
  xsh_test.same("the backend", bridge_lab.at(record, ["backend"]), "xfx")?
  xsh_test.same("the executor", bridge_lab.at(record, ["execution", "executor"]), "xfx")?
  let first_output = bridge_lab.at(record, ["execution", "run", "output"])
  xsh_test.expect(first_output.ends_with(".xfx.json"), f"the output is {first_output}")?
  xsh_test.expect(bridge_lab.leased(lab)?, "the worktree was not leased while the worker ran")?
  let ended = bridge_lab.ended(lab, id, changes:)?
  bridge_lab.shows("the worker", ended, {state: "succeeded", acceptance_claim: "met", backend: "xfx"})?
  xsh_test.expect(!bridge_lab.leased(lab)?, "the lease was not released")?
  let first_job = json.read(fp"{first_output}.job.json")?
  let home = bridge_lab.at(first_job, ["fxHome"])
  xsh_test.same("the native session", bridge_lab.at(first_job, ["resume"]), "")?
  let answer = bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "go on")?, changes:)?
  bridge_lab.shows("the resume", answer, {status: "admitted", backend: "xfx"})?
  let again = bridge_lab.ended(lab, id, changes:)?
  bridge_lab.shows("the resumed worker", again, {state: "succeeded", backend: "xfx"})?
  let record2 = json.read(lab.state / f"{id}.json")?
  xsh_test.same("the second attempt", bridge_lab.at(record2, ["attempts"]), "2")?
  xsh_test.same("the plan kind after resume", bridge_lab.at(record2, ["plan", "kind"]), "xfx-fallback")?
  let second_output = bridge_lab.at(record2, ["execution", "run", "output"])
  xsh_test.expect(second_output != first_output and second_output.ends_with(".xfx.json"), f"the resumed output is {second_output}")?
  let second_job = json.read(fp"{second_output}.job.json")?
  xsh_test.same("the resumed home", bridge_lab.at(second_job, ["fxHome"]), home)?
  xsh_test.same("the resumed session", bridge_lab.at(second_job, ["resume"]), "0123456789abcdef0123456789abcdef")?
  xsh_test.expect(!bridge_lab.leased(lab)?, "the lease was not released after the resumed turn")?
  let token = bridge_lab.at(again, ["backend"])
  xsh_test.same("the backend after resume", token, "xfx")?
  Ok()
}


proc tier_bridge(tier: Str) -> Result[Unit, Error] {
  let found = new_bridge_lab(f"bridge-{tier}")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share"}
  let id = bridge_lab.start(lab, tier: tier, scope: {attempt_limit: 1}, changes: changes)?
  xsh_test.expect(bridge_lab.leased(lab)?, f"{tier}: the worktree was not leased")?
  let record = json.read(lab.state / f"{id}.json")?
  let effort = if tier == "scout" { "low" } else { "high" }
  xsh_test.same(f"{tier}: the tier", bridge_lab.at(record, ["tier"]), tier)?
  xsh_test.same(f"{tier}: the plan kind", bridge_lab.at(record, ["plan", "kind"]), "xfx-fallback")?
  xsh_test.same(f"{tier}: the plan provider", bridge_lab.at(record, ["plan", "xfx", "provider"]), PROVIDER)?
  xsh_test.same(f"{tier}: the plan model", bridge_lab.at(record, ["plan", "xfx", "model"]), MODEL)?
  xsh_test.same(f"{tier}: the plan effort", bridge_lab.at(record, ["plan", "xfx", "effort"]), effort)?
  xsh_test.same(f"{tier}: the plan runtime", bridge_lab.at(record, ["plan", "xfx", "runtimeVersion"]), RUNTIME)?
  xsh_test.same(f"{tier}: the backend", bridge_lab.at(record, ["backend"]), "xfx")?
  xsh_test.same(f"{tier}: the executor", bridge_lab.at(record, ["execution", "executor"]), "xfx")?
  let output = bridge_lab.at(record, ["execution", "run", "output"])
  xsh_test.expect(output.ends_with(".xfx.json"), f"{tier}: the output is {output}")?
  let job = json.read(fp"{output}.job.json")?
  xsh_test.same(f"{tier}: the selection provider", at(job, ["selection", "provider"]), PROVIDER)?
  xsh_test.same(f"{tier}: the selection model", at(job, ["selection", "model"]), MODEL)?
  xsh_test.same(f"{tier}: the selection effort", at(job, ["selection", "effort"]), effort)?
  let args = [value.require(Str)? for value in json.get(job, ["args"], []).require(List[Any])?]
  xsh_test.same(f"{tier}: the launcher arguments", args.join(" "),
                f"acp --provider {PROVIDER} --model {MODEL} --effort {effort} --log-file {output}.acp.log")?
  xsh_test.same(f"{tier}: the shell approval", at(job, ["approve_shell"]), if tier == "scout" { "false" } else { "true" })?
  let home = at(job, ["fxHome"])
  let settings = json.read(fp"{home}/settings.json")?
  let tools = [value.require(Str)? for value in json.get(settings, ["tools"], []).require(List[Any])?]
  xsh_test.same(f"{tier}: the model", at(settings, ["models", PROVIDER]), MODEL)?
  if tier == "scout" {
    xsh_test.same(f"{tier}: the tools", tools.join(" "), "read_file")?
    xsh_test.same(f"{tier}: the shell permission", at(settings, ["permission", "shell"]), "deny")?
    xsh_test.same(f"{tier}: the bash permission", at(settings, ["permission", "bash"]), "deny")?
    xsh_test.same(f"{tier}: the edit permission", at(settings, ["permission", "edit"]), "deny")?
  } else {
    xsh_test.same(f"{tier}: the tools", tools.join(" "), "read_file write_file edit_file shell")?
    xsh_test.same(f"{tier}: the shell permission", at(settings, ["permission", "shell"]), "ask")?
    xsh_test.same(f"{tier}: the edit permission", at(settings, ["permission", "edit"]), "allow")?
  }
  let ended = bridge_lab.ended(lab, id, changes: changes)?
  bridge_lab.shows(f"{tier}: the worker", ended, {state: "succeeded", acceptance_claim: "met", backend: "xfx"})?
  let receipt = json.read(fp"{output}")?
  xsh_test.same(f"{tier}: the receipt reason", at(receipt, ["reason"]), "end_turn")?
  xsh_test.same(f"{tier}: the receipt termination", at(receipt, ["termination"]), "verified")?
  xsh_test.same(f"{tier}: the receipt text", at(receipt, ["final_text"]), TEXT)?
  let requests = requests_of(found.upstream)?
  xsh_test.same_int(f"{tier}: the upstream requests", requests.len(), 1)?
  let headers = headers_of(requests[0])
  xsh_test.same(f"{tier}: the upstream authorization", headers.get("authorization") ?? "", f"Bearer {TOKEN}")?
  xsh_test.expect((headers.get("x-opencode-session") ?? "") != "", f"{tier}: the session header is missing")?
  xsh_test.expect((fp"{output}.acp.log.fixture".read_text() ?? "").starts_with("ok "), f"{tier}: the fixture saw no streamed reply")?
  xsh_test.expect(!bridge_lab.leased(lab)?, f"{tier}: the lease was not released")?
  Ok()
}

proc affinity_start(lab: Lab, label: Str, given: Map[Any] = {}, changes: Map[Str] = {}) -> Result[Str, Error] {
  let ran = probe(lab, "start", given:, changes:)?
  xsh_test.expect("refused" not in ran, f"{label}: {ran}")?
  let outcome = ended(lab, ran, given:)?
  xsh_test.expect(at(outcome, ["state"]) == "succeeded" and at(outcome, ["text"]) == TEXT, f"{label}: {json.encode(outcome)?}")?
  Ok(ran)
}

proc affinity() -> Result[Unit, Error] {
  let lab = new_lab("affinity", "sse")?
  defer { stop_upstream(lab.upstream) }
  let ran = affinity_start(lab, "first")?
  let first = headers_of(requests_of(lab.upstream)?[0]).get("x-opencode-session") ?? ""
  xsh_test.expect(first != "", "the initial session header is missing")?
  let home = at(job(ran)?, ["fxHome"])
  let session_file = fp"{home}/.opencode-session"
  xsh_test.same("the persisted session id", (session_file.read_text() ?? "").trim(), first)?
  xsh_test.same_int("the persisted session mode", fs.stat(session_file, follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  let token = probe(lab, "token", ran:)?
  let _ = affinity_start(lab, "resume", given: {resume: token})?
  let requests = requests_of(lab.upstream)?
  xsh_test.same_int("the upstream requests after resume", requests.len(), 2)?
  xsh_test.same("the first session header", headers_of(requests[0]).get("x-opencode-session") ?? "", first)?
  xsh_test.same("the resumed session header", headers_of(requests[1]).get("x-opencode-session") ?? "", first)?
  xsh_test.same("the persisted id after resume", (session_file.read_text() ?? "").trim(), first)?
  let fresh = affinity_start(lab, "second")?
  let second = headers_of(requests_of(lab.upstream)?[2]).get("x-opencode-session") ?? ""
  xsh_test.expect(second != "" and second != first, f"the second session header is {second}")?
  let second_home = at(job(fresh)?, ["fxHome"])
  xsh_test.same("the second persisted id", (fp"{second_home}/.opencode-session".read_text() ?? "").trim(), second)?
  let override = "affinity-override-fixture"
  let overridden = affinity_start(lab, "override", changes: {FX_OPENCODE_SESSION: override})?
  let third = headers_of(requests_of(lab.upstream)?[3]).get("x-opencode-session") ?? ""
  xsh_test.same("the overridden header", third, override)?
  let override_home = at(job(overridden)?, ["fxHome"])
  xsh_test.expect(!(fp"{override_home}/.opencode-session").exists()?, "an overridden session persisted an id")?
  let override_token = probe(lab, "token", ran: overridden)?
  let _ = affinity_start(lab, "override resume", given: {resume: override_token}, changes: {FX_OPENCODE_SESSION: override})?
  let fourth = headers_of(requests_of(lab.upstream)?[4]).get("x-opencode-session") ?? ""
  xsh_test.same("the resumed overridden header", fourth, override)?
  Ok()
}

proc identity_mismatch() -> Result[Unit, Error] {
  let lab = new_lab("identity", "sse")?
  defer { stop_upstream(lab.upstream) }
  let pins: List[List[Str]] = [
    ["wrong-provider", "provider", "other-provider"], ["wrong-model", "model", "other-model"], ["wrong-effort", "effort", "low"],
  ]
  for entry in pins {
    mode(lab, entry[0])?
    let ran = probe(lab, "start")?
    xsh_test.expect("refused" not in ran, ran)?
    let outcome = ended(lab, ran)?
    xsh_test.same(f"{entry[0]}: the outcome", at(outcome, ["state"]), "failed")?
    xsh_test.has(f"{entry[0]}: the error", at(outcome, ["error"]), "XFX effective provider/model/effort differed from the admitted pins")?
    let output = at(json.decode(ran)?, ["output"])
    let receipt = json.read(fp"{output}")?
    xsh_test.same(f"{entry[0]}: the reason", at(receipt, ["reason"]), "pin_mismatch")?
    xsh_test.same(f"{entry[0]}: the termination", at(receipt, ["termination"]), "verified")?
    xsh_test.has(f"{entry[0]}: the effective value", at(receipt, ["stderr"]), f"ACP effective {entry[1]} \"{entry[2]}\" differs from admitted")?
  }
  xsh_test.same_int("the identity upstream requests", requests_of(lab.upstream)?.len(), 0)?
  mode(lab, "wrong-agent")?
  let ran = probe(lab, "start")?
  xsh_test.expect("refused" not in ran, ran)?
  let outcome = ended(lab, ran)?
  xsh_test.same("wrong-agent: the outcome", at(outcome, ["state"]), "failed")?
  xsh_test.has("wrong-agent: the error", at(outcome, ["error"]), "protocol: XFX ACP run ended without completing")?
  let receipt = json.read(fp"{at(json.decode(ran)?, ["output"])}")?
  xsh_test.same("wrong-agent: the reason", at(receipt, ["reason"]), "protocol")?
  xsh_test.has("wrong-agent: the agent", at(receipt, ["stderr"]), "unexpected ACP agent")?
  xsh_test.same_int("the runtime upstream requests", requests_of(lab.upstream)?.len(), 0)?
  Ok()
}

proc deadline() -> Result[Unit, Error] {
  let lab = new_lab("deadline", "sse")?
  defer { stop_upstream(lab.upstream) }
  mode(lab, "deadline")?
  let root = lab.root / "deadline"
  let home = root / "home"
  let work = root / "work"
  let logs = root / "logs"
  for directory in [home, work, logs] { directory.mkdir(parents: true)? }
  let output = f"{logs}/deadline.out"
  let log = f"{output}.acp.log"
  var job: Map[Any] = {
    transport: "acp", executor: "xfx", nonce: "deadline", cwd: work.display(), fxHome: home.display(), output: output, errors: f"{output}.err",
    prompt: "fixture task", acp_log: log, events: f"{output}.events.ndjson", executable: f"{lab.root}/.local/bin/xfx",
    args: ["acp", "--provider", PROVIDER, "--model", MODEL, "--effort", "high", "--log-file", log],
    selection: {provider: PROVIDER, model: MODEL, effort: "high", runtimeVersion: RUNTIME},
    ungated_tools: [], approve_shell: true, env_files: {}, wallMs: 2000, maxSteps: 1000,
    env: {HOME: lab.root.display(), FX_HOME: home.display(), PATH: f"{lab.root}/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"},
    exhaustion: {dir: f"{home}/sessions/v2", retry_after_seconds: 2},
  }
  let job_path = fp"{output}.job.json"
  job_path.write(json.encode(job)?, mode: 0o600)?
  let xsh = applet.current_exe()?.display()
  let modules: Map[Str] = {XSH_MODULE_PATH: f"{lab.checkout}/tools/policy"}
  let drops = [name for name in [@bridge_checkout.MARKERS, @EXTRA_DROPS]]
  let ran = xsh_test.exec([xsh, f"{lab.checkout}/tools/subagent-bridge/src/fx_acp_supervisor.xsh", job_path.display()], work,
                          overlay: modules, drop: drops, limit: 30s)?
  xsh_test.same_int(f"the deadline supervisor: {ran.err}", ran.code, 0)?
  let receipt = json.read(fp"{output}")?
  xsh_test.same("the deadline reason", at(receipt, ["reason"]), "deadline")?
  xsh_test.same("the deadline termination", at(receipt, ["termination"]), "verified")?
  let supervisor_pid = json.get(receipt, ["supervisor_pid"], 0).require(Int)?
  let recorded: Map[Any] = {pid: supervisor_pid, output: output, errors: f"{output}.err", started_at: "", proc_start: null}
  let outcome = json.decode(probe(lab, "outcome", ran: json.encode(recorded)?)?)?
  xsh_test.same("the deadline outcome", at(outcome, ["state"]), "timed_out")?
  Ok()
}

proc quota() -> Result[Unit, Error] {
  let lab = new_lab("quota", "sse")?
  defer { stop_upstream(lab.upstream) }
  mode(lab, "quota")?
  let ran = probe(lab, "start")?
  xsh_test.expect("refused" not in ran, ran)?
  let outcome = ended(lab, ran)?
  xsh_test.same("quota: the outcome", at(outcome, ["state"]), "failed")?
  xsh_test.has("quota: the error", at(outcome, ["error"]), "provider quota exhaustion")?
  let receipt = json.read(fp"{at(json.decode(ran)?, ["output"])}")?
  xsh_test.same("quota: the reason", at(receipt, ["reason"]), "exhausted")?
  xsh_test.same("quota: the stop reason", at(receipt, ["stop_reason"]), "cancelled")?
  xsh_test.expect(at(receipt, ["quota_resets_at"]) != "", "quota: no quota reset time")?
  xsh_test.same("quota: the termination", at(receipt, ["termination"]), "verified")?
  mode(lab, "rate-limit")?
  let retried = probe(lab, "start")?
  xsh_test.expect("refused" not in retried, retried)?
  let finish = ended(lab, retried)?
  xsh_test.same("rate-limit: the outcome", at(finish, ["state"]), "succeeded")?
  xsh_test.same("rate-limit: the text", at(finish, ["text"]), "PROOF fixture\nACCEPTANCE: met")?
  let retried_receipt = json.read(fp"{at(json.decode(retried)?, ["output"])}")?
  xsh_test.same("rate-limit: the reason", at(retried_receipt, ["reason"]), "end_turn")?
  xsh_test.same("rate-limit: the stop reason", at(retried_receipt, ["stop_reason"]), "end_turn")?
  xsh_test.same("rate-limit: the termination", at(retried_receipt, ["termination"]), "verified")?
  xsh_test.same_int("the quota upstream requests", requests_of(lab.upstream)?.len(), 0)?
  Ok()
}

proc descendant() -> Result[Unit, Error] {
  let lab = new_lab("descendant", "sse")?
  defer { stop_upstream(lab.upstream) }
  defer { kill_left_children(lab.root) }
  mode(lab, "detached")?
  let ran = succeeded(lab)?
  let output = at(json.decode(ran)?, ["output"])
  let receipt = json.read(fp"{output}")?
  xsh_test.same("the descendant reason", at(receipt, ["reason"]), "end_turn")?
  xsh_test.same("the descendant termination", at(receipt, ["termination"]), "verified")?
  let home = at(job(ran)?, ["fxHome"])
  let child = (fp"{home}/child".read_text() ?? "").trim().parse_int()?
  xsh_test.expect(child > 0, "the detached descendant recorded no pid")?
  xsh_test.expect(!(process.list()? |> any { |entry| entry.pid == child and !entry.status.starts_with("Z") }),
                  f"the detached descendant {child} survived")?
  Ok()
}

proc receipts() -> Result[Unit, Error] {
  let lab = new_lab("receipts", "sse")?
  defer { stop_upstream(lab.upstream) }
  defer { kill_left_children(lab.root) }
  mode(lab, "escaped")?
  let ran = probe(lab, "start")?
  xsh_test.expect("refused" not in ran, ran)?
  let outcome = ended(lab, ran)?
  xsh_test.same("the unverified outcome", at(outcome, ["state"]), "unknown_or_interrupted")?
  let output = at(json.decode(ran)?, ["output"])
  let receipt = json.read(fp"{output}")?
  xsh_test.same("the unverified reason", at(receipt, ["reason"]), "end_turn")?
  xsh_test.same("the unverified termination", at(receipt, ["termination"]), "unverified")?
  let home = at(job(ran)?, ["fxHome"])
  let orphan = (fp"{home}/child".read_text() ?? "").trim().parse_int()?
  xsh_test.expect(orphan > 0, "the escaped descendant recorded no pid")?
  let native = json.read(fp"{output}.native.json")?
  let child_pid = json.get(native, ["child_pid"], 0).require(Int)?
  xsh_test.expect(child_pid > 0, "the supervisor recorded no child pid")?
  let _ = process.kill_group(child_pid, signal: "KILL")
  for _ in range(200) {
    if !(process.list()? |> any { |entry| entry.pid == orphan and !entry.status.starts_with("Z") }) { break }
    time.sleep(20ms)?
  }
  xsh_test.expect(!(process.list()? |> any { |entry| entry.pid == orphan and !entry.status.starts_with("Z") }),
                  "the escaped descendant survived cleanup")?
  mode(lab, "end-turn")?
  let done = succeeded(lab)?
  let done_output = at(json.decode(done)?, ["output"])
  fp"{done_output}".remove()?
  let missing = json.decode(probe(lab, "outcome", ran: done)?)?
  xsh_test.same("a missing receipt", at(missing, ["state"]), "unknown_or_interrupted")?
  fp"{done_output}".write("not-json\n")?
  let broken = json.decode(probe(lab, "outcome", ran: done)?)?
  xsh_test.same("a malformed receipt", at(broken, ["state"]), "unknown_or_interrupted")?
  Ok()
}

proc bridge_rollback() -> Result[Unit, Error] {
  let found = new_bridge_lab("bridge-rollback")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  bridge_lab.routes(lab, ["xfx", "xfx-worker", "opencode-go", "fx", "fx-worker"])?
  bridge_lab.step(lab, "fx", "end-turn")?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share"}
  let id = bridge_lab.start(lab, tier: "worker", scope: {attempt_limit: 2}, changes:)?
  let ended = bridge_lab.ended(lab, id, changes:)?
  bridge_lab.shows("the pilot worker", ended, {state: "succeeded", acceptance_claim: "met", backend: "xfx"})?
  bridge_lab.routes(lab, ["opencode-go", "fx", "fx-worker"])?
  let answer = bridge_lab.ask(lab, bridge_lab.about(lab, "rollback", id, text: "continue on the incumbent route")?, changes:)?
  bridge_lab.shows("the rollback", answer, {status: "admitted", backend: "fx"})?
  let rolled = bridge_lab.ended(lab, id, changes:)?
  bridge_lab.shows("the incumbent worker", rolled, {state: "succeeded", acceptance_claim: "met", backend: "fx"})?
  let record = json.read(lab.state / f"{id}.json")?
  xsh_test.same("the attempts", bridge_lab.at(record, ["attempts"]), "2")?
  xsh_test.same("the route switch from", bridge_lab.at(record, ["route_switches", 0, "from"]), "xfx")?
  xsh_test.same("the route switch to", bridge_lab.at(record, ["route_switches", 0, "to"]), "fx")?
  xsh_test.same("the previous native session", bridge_lab.at(record, ["route_switches", 0, "previous_native"]), "0123456789abcdef0123456789abcdef")?
  xsh_test.same("the plan kind", bridge_lab.at(record, ["plan", "kind"]), "xfx-fallback")?
  let output = bridge_lab.at(record, ["execution", "run", "output"])
  xsh_test.expect(output.ends_with(".fx.json"), f"the incumbent output is {output}")?
  let incumbent_job = json.read(fp"{output}.job.json")?
  xsh_test.same("the incumbent run resume", bridge_lab.at(incumbent_job, ["resume"]), "")?
  xsh_test.has("the incumbent prompt lead", bridge_lab.at(incumbent_job, ["prompt"]), "ROUTE ROLLBACK CONTINUATION")?
  xsh_test.has("the incumbent prompt feedback", bridge_lab.at(incumbent_job, ["prompt"]), "continue on the incumbent route")?
  xsh_test.expect(bridge_lab.at(record, ["execution", "executor"]) == "fx", "the executor")?
  xsh_test.expect(!bridge_lab.leased(lab)?, "the lease was not released after the rollback")?
  Ok()
}

proc rollback_refusals() -> Result[Unit, Error] {
  let limited = new_bridge_lab("bridge-rollback-limited")?
  defer { stop_upstream(limited.upstream) }
  bridge_lab.routes(limited.lab, ["xfx", "xfx-worker", "opencode-go", "fx", "fx-worker"])?
  bridge_lab.step(limited.lab, "fx", "end-turn")?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{limited.lab.root}/.local/share"}
  let first = bridge_lab.start(limited.lab, tier: "worker", scope: {attempt_limit: 1}, changes:)?
  let ended = bridge_lab.ended(limited.lab, first, changes:)?
  bridge_lab.shows("the pilot", ended, {state: "succeeded", acceptance_claim: "met", backend: "xfx"})?
  bridge_lab.refuses(limited.lab, "attempt limit", bridge_lab.about(limited.lab, "rollback", first, text: "go on")?, "Task attempt limit reached", changes:)?
  bridge_lab.routes(limited.lab, ["xfx", "xfx-worker", "opencode-go", "fx-worker"])?
  let second = bridge_lab.start(limited.lab, tier: "worker", scope: {attempt_limit: 2}, changes:)?
  let ended2 = bridge_lab.ended(limited.lab, second, changes:)?
  bridge_lab.shows("the second pilot", ended2, {state: "succeeded", acceptance_claim: "met", backend: "xfx"})?
  bridge_lab.refuses(limited.lab, "without fx", bridge_lab.about(limited.lab, "rollback", second, text: "go on")?, "incumbent FX route opencode-go/deepseek-v4.1-flash is disabled in harnesses.json", changes:)?
  bridge_lab.routes(limited.lab, ["xfx", "xfx-worker", "fx", "fx-worker"])?
  bridge_lab.refuses(limited.lab, "without opencode-go", bridge_lab.about(limited.lab, "rollback", second, text: "go on")?, "incumbent FX route opencode-go/deepseek-v4.1-flash is disabled in harnesses.json", changes:)?
  bridge_lab.routes(limited.lab, ["xfx", "xfx-worker", "opencode-go", "fx", "fx-worker"])?
  let policy_path = limited.lab.checkout / "tools/policy/policy_data.xsh"
  let policy_text = policy_path.read_text()?
  let pin_re = regex.compile("(binarySha256: \")[0-9a-f]{64}")?
  let changed_policy = pin_re.replace(policy_text, with: r"""${1}""" + "0".repeat(64)?)?
  xsh_test.expect(changed_policy != policy_text, "the FX binary pin did not change")?
  policy_path.write(changed_policy)?
  bridge_lab.refuses(limited.lab, "unpinned FX binary", bridge_lab.about(limited.lab, "rollback", second, text: "go on")?, "The incumbent FX worker is unavailable or not pinned", changes:)?
  policy_path.write(policy_text)?
  let incumbent = new_bridge_lab("bridge-rollback-incumbent")?
  defer { stop_upstream(incumbent.upstream) }
  bridge_lab.routes(incumbent.lab, ["fx", "fx-worker", "opencode-go"])?
  bridge_lab.step(incumbent.lab, "fx", "end-turn")?
  let changes2: Map[Str] = {XDG_DATA_HOME: f"{incumbent.lab.root}/.local/share"}
  let on_fx = bridge_lab.start(incumbent.lab, tier: "worker", scope: {attempt_limit: 2}, changes: changes2)?
  let ended3 = bridge_lab.ended(incumbent.lab, on_fx, changes: changes2)?
  bridge_lab.shows("the FX worker", ended3, {state: "succeeded", acceptance_claim: "met", backend: "fx"})?
  bridge_lab.refuses(incumbent.lab, "already on FX", bridge_lab.about(incumbent.lab, "rollback", on_fx, text: "go on")?, "The session is already on the incumbent FX route; use worker_resume", changes2)?
  Ok()
}

proc profile_launchers(root: Path, mail_url: Str) -> Result[Unit, Error] {
  let cache = env.get("SYNC_XSH_CACHE") ?? f"{env.get("XDG_CACHE_HOME") ?? f"{env.get("HOME")?}/.cache"}/usr-xsh"
  let bin_dir = root / ".local/bin"
  let goal = source / "dotfiles/base/.local/bin/agent-goal"
  let mail = source / "dotfiles/base/.local/bin/agent-mail"
  xsh_test.write_exec(bin_dir / "agent-goal", "#!/bin/sh\nset -eu\nexport SYNC_XSH_CACHE='" + cache + "'\nexec '" + goal.display() + "' \"$@\"\n")?
  xsh_test.write_exec(bin_dir / "agent-mail", "#!/bin/sh\nset -eu\nexport SYNC_XSH_CACHE='" + cache + "'\nexport XDG_CONFIG_HOME='" + (root / ".config").display() + "'\nexport XDG_STATE_HOME='" + (root / ".local/state").display() + "'\nexport AGENT_MAIL_SESSION='fixture'\nexec '" + mail.display() + "' \"$@\"\n")?
  xsh_test.write_exec(bin_dir / "usr-hook", RULE)?
  let config = root / ".config/agent-mail"
  config.mkdir(parents: true)?
  config.chmod(0o700)
  (config / "host.json").write(json.encode({host: "host", token: "fixture-token", url: mail_url})? + "\n", mode: 0o600)?
  Ok(())
}

proc new_real_lab(name: Str, artifact: Path, mode: Str, mail_url: Str = "http://127.0.0.1:1") -> Result[Lab, Error] {
  let host = system.uname()?
  let machine = if host.machine in ["arm64", "aarch64"] { "arm64" } else { "x64" }
  let target = f"{host.sysname.lower()}-{machine}"
  let root = temp / name
  let checkout = root / "checkout"
  let work = root / "work"
  let logs = root / "logs"
  for directory in [checkout, work, logs, root / ".local/bin", root / ".local/share/buildlib"] { directory.mkdir(parents: true)? }
  let upstream = start_upstream(root, mode)?
  errdefer { stop_upstream(upstream) }
  let pin = json.read(source / "tools/sync/xfx.pin.json")?
  let digest = json.get(pin, ["assets", target, "sha256"], null).require(Str)?
  xsh_test.same("the artifact digest", hash.digest_file(artifact, "sha256")?.hex(), digest)?
  let payload = root / f".local/share/buildlib/cache/xfx/{digest}"
  payload.mkdir(parents: true)?
  let extracted = xsh_test.exec(["tar", "-xJf", artifact.display(), "-C", payload.display()], root, drop: bridge_checkout.MARKERS)?
  xsh_test.same_int(f"tar -xJf {artifact}: {extracted.err}", extracted.code, 0)?
  let lab = Lab(root:, checkout:, work:, logs:, upstream:, payload:, digest:)
  (payload / "xfx").chmod(0o755)?
  write_launcher(root, payload)?
  xsh_test.write_exec(root / ".local/bin/opencode", OPENCODE)?
  profile_launchers(root, mail_url)?
  bridge_checkout.install(source, checkout)?
  for id in ["xfx", "xfx-worker", "opencode-go"] { switched(lab, id, true)? }
  rewrite_base_url(checkout, upstream.port)?
  let pins = checkout / "tools/sync"
  pins.mkdir(parents: true)?
  (pins / "xfx.pin.json").write(json.encode(pin)? + "\n")?
  (root / "mode").write("end-turn")?
  Ok(lab)
}

proc observe_real(lab: Lab, home: Str, id: Str) -> Result[Any, Error] {
  let overlay: Map[Str] = {
    HOME: lab.root.display(), FX_HOME: home, XFX_STATE_HOME: f"{lab.root}/.local/state/xfx",
    PATH: f"{lab.root}/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
  }
  let dropped = [name for name in [@bridge_checkout.MARKERS, @EXTRA_DROPS, "XFX_XD_DIR", "XDG_STATE_HOME", "XSH_MODULE_PATH", "SYNC_XSH_CACHE"]]
  let done = xsh_test.exec([f"{lab.root}/.local/bin/xfx", "observe", "--json", "--session", id], lab.work, overlay: overlay, drop: dropped)?
  xsh_test.same_int(f"xfx observe: {done.err}", done.code, 0)?
  json.decode(done.out)
}

proc interrupted(lifecycle: Any) -> Bool {
  let items = lifecycle.require(List[Any]) ?? []
  items |> any { |item| at(item, ["kind"]) == "interrupted" }
}

proc real_artifact() -> Result[Unit, Error] {
  let given = env.get_or("XFX_REAL_ARTIFACT", "") ?? ""
  xsh_test.expect(given != "", "XFX_REAL_ARTIFACT is not set")?
  let artifact = fp"{given}".resolve()?
  let lab = new_real_lab("real", artifact, "sse")?
  defer { stop_upstream(lab.upstream) }
  let ran = succeeded(lab)?
  let outcome = json.decode(probe(lab, "outcome", ran:)?)?
  xsh_test.same("the outcome", at(outcome, ["state"]), "succeeded")?
  let first = job(ran)?
  let home = at(first, ["fxHome"])
  let output = at(json.decode(ran)?, ["output"])
  let receipt = json.read(fp"{output}")?
  xsh_test.same("the receipt transport", at(receipt, ["transport"]), "acp")?
  xsh_test.same("the receipt reason", at(receipt, ["reason"]), "end_turn")?
  xsh_test.same("the receipt termination", at(receipt, ["termination"]), "verified")?
  xsh_test.same("the receipt text", at(receipt, ["final_text"]), TEXT)?
  let session_id = at(receipt, ["session_id"])
  xsh_test.expect(session_id.count_chars() == 32, f"the session id is {session_id}")?
  let settings = json.read(fp"{home}/settings.json")?
  xsh_test.same("the protocol", at(settings, ["providers", PROVIDER, "protocol"]), "openai-chat-completions")?
  xsh_test.same("the auth", at(settings, ["providers", PROVIDER, "auth", "type"]), "none")?
  xsh_test.same("the tools", [at(settings, ["tools", 0]), at(settings, ["tools", 1]), at(settings, ["tools", 2]), at(settings, ["tools", 3])].join(" "), "read_file write_file edit_file shell")?
  xsh_test.expect((fp"{home}/hooks.json".exists()?) and (fp"{home}/hooks-trust.json".exists()?), "the scoped XFX hooks are missing")?
  let requests = requests_of(lab.upstream)?
  xsh_test.same_int("the upstream requests", requests.len(), 1)?
  let headers = headers_of(requests[0])
  xsh_test.same("the upstream authorization", headers.get("authorization") ?? "", f"Bearer {TOKEN}")?
  xsh_test.expect((headers.get("x-opencode-session") ?? "") != "", "the session header is missing upstream")?
  xsh_test.expect(TOKEN not in json.encode(first)? and TOKEN not in (fp"{home}/settings.json".read_text()?), "the proxy token reached the job record or settings")?
  xsh_test.same("the token files", (secrets_in(lab.logs)? + secrets_in(fp"{home}")?).join(" "), "")?
  let token = probe(lab, "token", ran:)?
  xsh_test.expect(token.starts_with(f"xfx:{RUNTIME}:"), f"the token is {token}")?
  let clean = observe_real(lab, home, session_id)?
  xsh_test.same("the observed session", at(clean, ["session", "id"]), session_id)?
  xsh_test.same("the observed schema", at(clean, ["schema"]), "session.observe/v1")?
  xsh_test.expect(!interrupted(json.get(clean, ["lifecycle"], [])), "a clean turn was reported interrupted")?

  let kill_lab = new_real_lab("real-kill", artifact, "hold")?
  defer { stop_upstream(kill_lab.upstream) }
  let held_ran = probe(kill_lab, "start")?
  xsh_test.expect("refused" not in held_ran, held_ran)?
  let held_output = at(json.decode(held_ran)?, ["output"])
  let native = json.decode(eventually(fp"{held_output}.native.json")?)?
  let held_id = at(native, ["session_id"])
  xsh_test.expect(held_id.count_chars() == 32, f"the killed session id is {held_id}")?
  let child_pid = json.get(native, ["child_pid"], 0).require(Int)?
  xsh_test.expect(child_pid > 0, "the supervisor recorded no child pid")?
  let held_home = at(job(held_ran)?, ["fxHome"])
  let session_log = fp"{held_home}/sessions/v2/{held_id}/log.jsonl"
  let _ = eventually(session_log)?
  for _ in range(500) {
    if "turn_pending" in (session_log.read_text() ?? "") { break }
    time.sleep(20ms)?
  }
  xsh_test.has("the pending turn", session_log.read_text()?, "\"turn_pending\"")?
  for _ in range(500) {
    if requests_of(kill_lab.upstream)?.len() >= 1 { break }
    time.sleep(20ms)?
  }
  xsh_test.same_int("the held request", requests_of(kill_lab.upstream)?.len(), 1)?
  process.kill(child_pid, signal: "KILL")?
  let killed = ended(kill_lab, held_ran)?
  xsh_test.expect(at(killed, ["state"]) in ["failed", "unknown_or_interrupted"], f"the killed outcome is {json.encode(killed)?}")?
  let before = observe_real(kill_lab, held_home, held_id)?
  xsh_test.expect(interrupted(json.get(before, ["lifecycle"], [])), f"observe before resume: {json.encode(before)?}")?
  let resumed_upstream = start_upstream(kill_lab.root, "sse")?
  defer { stop_upstream(resumed_upstream) }
  rewrite_base_url(kill_lab.checkout, resumed_upstream.port)?
  let held_token = probe(kill_lab, "token", ran: held_ran)?
  xsh_test.expect(held_token.starts_with(f"xfx:{RUNTIME}:"), f"the token is {held_token}")?
  xsh_test.same("the preflight", probe(kill_lab, "preflight", given: {resume: held_token})?, "ok")?
  let again = succeeded(kill_lab, given: {resume: held_token})?
  let after = observe_real(kill_lab, held_home, held_id)?
  xsh_test.expect(interrupted(json.get(after, ["lifecycle"], [])), f"observe after resume: {json.encode(after)?}")?
  xsh_test.same_int("the resumed upstream requests", requests_of(resumed_upstream)?.len(), 1)?
  xsh_test.same("the resumed token", probe(kill_lab, "token", ran: again)?, held_token)?
  Ok()
}

proc rollback_continuation() -> Result[Unit, Error] {
  let lab = new_lab("rollback", "sse")?
  defer { stop_upstream(lab.upstream) }
  let ran = succeeded(lab)?
  let token = probe(lab, "token", ran:)?
  xsh_test.expect(token.starts_with("xfx:0.0.21:"), token)?
  let record = job(ran)?
  let leaf = at(record, ["proxy", "leaf"])
  xsh_test.expect(leaf == f"bridge-xfx-proxy-{at(record, ["nonce"])}", f"the proxy leaf is {leaf}")?
  switched(lab, "xfx-worker", false)?
  xsh_test.same("admitted session stays available", probe(lab, "available")?, "true")?
  xsh_test.same("admitted session preflight", probe(lab, "preflight", given: {resume: token})?, "ok")?
  let again = probe(lab, "start", given: {resume: token})?
  xsh_test.expect("refused" not in again, again)?
  let outcome = ended(lab, again, given: {resume: token})?
  xsh_test.expect(at(outcome, ["state"]) == "succeeded", json.encode(outcome)?)?
  switched(lab, "xfx", false)?
  xsh_test.same("without xfx", probe(lab, "available")?, "false")?
  let refused = json.decode(probe(lab, "start", given: {resume: token})?)?
  xsh_test.expect("XFX is disabled in harnesses.json" in at(refused, ["refused"]), json.encode(refused)?)?
  Ok()
}

proc real_bridge_rollback() -> Result[Unit, Error] {
  let given = env.get_or("XFX_REAL_ARTIFACT", "") ?? ""
  xsh_test.expect(given != "", "XFX_REAL_ARTIFACT is not set")?
  let artifact = fp"{given}".resolve()?
  let host = system.uname()?
  let machine = if host.machine in ["arm64", "aarch64"] { "arm64" } else { "x64" }
  let target = f"{host.sysname.lower()}-{machine}"
  let lab = bridge_lab.create(source, temp, "real-rollback")?
  let upstream = start_upstream(lab.root, "sse")?
  defer { stop_upstream(upstream) }
  xsh_test.write_exec(lab.root / ".local/bin/opencode", OPENCODE)?
  profile_launchers(lab.root, "http://127.0.0.1:1")?
  let pin = json.read(source / "tools/sync/xfx.pin.json")?
  let digest = json.get(pin, ["assets", target, "sha256"], null).require(Str)?
  xsh_test.same("the artifact digest", hash.digest_file(artifact, "sha256")?.hex(), digest)?
  let payload = lab.root / f".local/share/buildlib/cache/xfx/{digest}"
  payload.mkdir(parents: true)?
  let extracted = xsh_test.exec(["tar", "-xJf", artifact.display(), "-C", payload.display()], lab.root, drop: bridge_checkout.MARKERS)?
  xsh_test.same_int(f"tar -xJf {artifact}: {extracted.err}", extracted.code, 0)?
  (payload / "xfx").chmod(0o755)?
  write_launcher(lab.root, payload)?
  rewrite_base_url(lab.checkout, upstream.port)?
  install_pin(lab.checkout, digest)?
  bridge_lab.routes(lab, ["xfx", "xfx-worker", "opencode-go", "fx", "fx-worker"])?
  bridge_lab.step(lab, "fx", "end-turn")?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share"}
  let id = bridge_lab.start(lab, tier: "worker", scope: {attempt_limit: 2}, changes:)?
  let ended = bridge_lab.ended(lab, id, changes:)?
  bridge_lab.shows("the real pilot worker", ended, {state: "succeeded", acceptance_claim: "met", backend: "xfx"})?
  let pilot = json.read(lab.state / f"{id}.json")?
  let pilot_output = bridge_lab.at(pilot, ["execution", "run", "output"])
  let pilot_native = bridge_lab.at(json.read(fp"{pilot_output}.native.json")?, ["session_id"])
  xsh_test.expect(pilot_native.count_chars() == 32, f"the pilot native session is {pilot_native}")?
  xsh_test.same_int("the upstream requests before rollback", requests_of(upstream)?.len(), 1)?
  (lab.work / "src").mkdir(parents: true)?
  (lab.work / "src/acknowledged.txt").write("acknowledged pilot work\n")?
  let answer = bridge_lab.ask(lab, bridge_lab.about(lab, "rollback", id, text: "continue on the incumbent route")?, changes:)?
  bridge_lab.shows("the rollback", answer, {status: "admitted", backend: "fx"})?
  let rolled = bridge_lab.ended(lab, id, changes:)?
  bridge_lab.shows("the incumbent worker", rolled, {state: "succeeded", acceptance_claim: "met", backend: "fx"})?
  let record = json.read(lab.state / f"{id}.json")?
  xsh_test.same("the attempts", bridge_lab.at(record, ["attempts"]), "2")?
  xsh_test.same("the route switch from", bridge_lab.at(record, ["route_switches", 0, "from"]), "xfx")?
  xsh_test.same("the route switch to", bridge_lab.at(record, ["route_switches", 0, "to"]), "fx")?
  xsh_test.same("the previous native session", bridge_lab.at(record, ["route_switches", 0, "previous_native"]), pilot_native)?
  let output = bridge_lab.at(record, ["execution", "run", "output"])
  xsh_test.expect(output.ends_with(".fx.json"), f"the incumbent output is {output}")?
  let incumbent_native = bridge_lab.at(json.read(fp"{output}.native.json")?, ["session_id"])
  xsh_test.expect(incumbent_native != "" and incumbent_native != pilot_native, f"the incumbent native session is {incumbent_native}")?
  let incumbent_job = json.read(fp"{output}.job.json")?
  xsh_test.same("the incumbent run resume", bridge_lab.at(incumbent_job, ["resume"]), "")?
  xsh_test.has("the incumbent prompt lead", bridge_lab.at(incumbent_job, ["prompt"]), "ROUTE ROLLBACK CONTINUATION")?
  xsh_test.has("the incumbent prompt feedback", bridge_lab.at(incumbent_job, ["prompt"]), "continue on the incumbent route")?
  xsh_test.same_int("the upstream requests after rollback", requests_of(upstream)?.len(), 1)?
  xsh_test.same("the acknowledged work", (lab.work / "src/acknowledged.txt").read_text() ?? "", "acknowledged pilot work\n")?
  xsh_test.same("the changed paths", bridge_lab.at(rolled, ["changed_paths"]), "[\"src/acknowledged.txt\"]")?
  xsh_test.expect(!bridge_lab.leased(lab)?, "the lease was not released after the rollback")?
  let control_lab = new_bridge_lab("real-rollback-control")?
  defer { stop_upstream(control_lab.upstream) }
  bridge_lab.routes(control_lab.lab, ["fx", "fx-worker", "opencode-go"])?
  bridge_lab.step(control_lab.lab, "fx", "end-turn")?
  let control_changes: Map[Str] = {XDG_DATA_HOME: f"{control_lab.lab.root}/.local/share"}
  let control_id = bridge_lab.start(control_lab.lab, tier: "worker", scope: {attempt_limit: 2}, changes: control_changes)?
  let control_end = bridge_lab.ended(control_lab.lab, control_id, changes: control_changes)?
  bridge_lab.shows("the uninterrupted control", control_end, {state: "succeeded", acceptance_claim: "met", backend: "fx"})?
  (control_lab.lab.work / "src").mkdir(parents: true)?
  (control_lab.lab.work / "src/acknowledged.txt").write("acknowledged pilot work\n")?
  let control = bridge_lab.status(control_lab.lab, control_id, changes: control_changes)?
  xsh_test.same("the control changed paths", bridge_lab.at(control, ["changed_paths"]), bridge_lab.at(rolled, ["changed_paths"]))?
  xsh_test.same("the control acceptance", bridge_lab.at(control, ["acceptance_claim"]), bridge_lab.at(rolled, ["acceptance_claim"]))?
  Ok()
}

proc wait_saw_key(lab: Lab) -> Result[Str, Error] {
  let location = fp"{lab.root}/xfx-acp-saw-key"
  for _ in range(900) {
    let text = location.read_text() ?? ""
    return Ok(text) when text != ""
    time.sleep(100ms)?
  }
  Err(xsh_test.TestError.Failed(f"{location} did not appear"))
}

proc subscription_transport() -> Result[Unit, Error] {
  let lab = subscription_lab("subscription-transport")?
  defer { stop_upstream(lab.upstream) }
  let profile = json.read(lab.checkout / "dotfiles/base/.fx/profiles/subscription/settings.json")?
  xsh_test.same("profile provider", at(profile, ["provider"]), SUB_PROVIDER)?
  xsh_test.same("profile protocol", at(profile, ["providers", SUB_PROVIDER, "protocol"]), "openai-responses")?
  xsh_test.same("profile auth", at(profile, ["providers", SUB_PROVIDER, "auth", "type"]), "broker")?
  xsh_test.same("profile base url", at(profile, ["providers", SUB_PROVIDER, "base_url"]), "http://127.0.0.1:0/v1")?
  let profile_text = json.encode(profile)?
  for banned in ["api_key", "apiKey", "\"token\"", "chatgpt.com/backend-api", "auth.openai.com"] {
    xsh_test.expect(banned not in profile_text, f"the subscription profile contains {banned}")?
  }
  let codex_dir = lab.root / ".codex"
  codex_dir.mkdir(parents: true)?
  let legacy_file = codex_dir / "auth.json"
  legacy_file.write(json.encode({tokens: {access_token: SUB_LEGACY, refresh_token: SUB_LEGACY}})? + "\n")?
  let legacy_before = legacy_file.read_text()?
  mode(lab, "gate")?
  let ran = probe(lab, "start", given: sub_given())?
  xsh_test.expect("refused" not in ran, ran)?
  let output = at(json.decode(ran)?, ["output"])
  let job_record = json.read(fp"{output}.job.json")?
  let home = at(job_record, ["fxHome"])
  xsh_test.same("job provider", at(job_record, ["selection", "provider"]), SUB_PROVIDER)?
  xsh_test.same("job model", at(job_record, ["selection", "model"]), SUB_MODEL)?
  xsh_test.same("job effort", at(job_record, ["selection", "effort"]), SUB_EFFORT)?
  xsh_test.same("job runtime", at(job_record, ["selection", "runtimeVersion"]), RUNTIME)?
  xsh_test.same("job account", at(job_record, ["subscription", "account"]), "acct-fixture")?
  xsh_test.same("job host id", at(job_record, ["subscription", "host_id"]), "host-fixture")?
  xsh_test.same("job entitlement", at(job_record, ["subscription", "entitlement"]), "cached")?
  xsh_test.same("job budgets steps", at(job_record, ["budgets", "maxAgentSteps"]), "1000")?
  xsh_test.same("job budgets wall", at(job_record, ["budgets", "wallMs"]), "14400000")?
  xsh_test.same("job budgets tools", at(job_record, ["budgets", "maxToolCalls"]), "256")?
  xsh_test.same("job budgets output", at(job_record, ["budgets", "maxOutputTokens"]), "128000")?
  xsh_test.same("job budgets attempts", at(job_record, ["budgets", "maxAttempts"]), "2")?
  xsh_test.same("job budgets continuations", at(job_record, ["budgets", "maxContinuations"]), "2")?
  xsh_test.same("job wall", at(job_record, ["wallMs"]), "14400000")?
  xsh_test.same("job steps", at(job_record, ["maxSteps"]), "1000")?
  let env_text = json.encode(json.get(job_record, ["env"], null))?
  for banned in ["XFX_BROKER_KEY", "OPENAI_API_KEY", "OPENCODE_API_KEY", "VERCEL_TOKEN_PASS_API_KEY", SUB_LEGACY, TOKEN] {
    xsh_test.expect(banned not in env_text, f"the worker env record holds {banned}")?
  }
  let key_file = at(job_record, ["env_files", "XFX_BROKER_KEY"])
  xsh_test.expect(key_file.starts_with("/"), f"the key file path is not absolute: {key_file}")?
  xsh_test.expect(!key_file.starts_with(home + "/"), "the key file is inside the worker FX_HOME")?
  let key_dir = fp"{key_file}".parent()
  let key = wait_saw_key(lab)?.trim()
  xsh_test.same_int("key length", key.count_chars(), 64)?
  xsh_test.expect(key != SUB_LEGACY and key != TOKEN, "the broker key reused a legacy token")?
  xsh_test.expect(!(fp"{key_file}".exists() ?? true), f"the broker key file {key_file} existed while the worker ran")?
  xsh_test.expect(!(key_dir.exists() ?? true), f"the broker key directory {key_dir.display()} existed while the worker ran")?
  xsh_test.expect(!key_file.starts_with(f"{home}/"), "the key file is inside the worker FX_HOME")?
  let settings = json.read(fp"{home}/settings.json")?
  let port = at(json.get(job_record, ["proxy"], {}).require(Map[Any])?, ["port"])
  xsh_test.same("settings provider", at(settings, ["provider"]), SUB_PROVIDER)?
  xsh_test.same("settings protocol", at(settings, ["providers", SUB_PROVIDER, "protocol"]), "openai-responses")?
  xsh_test.same("settings auth", at(settings, ["providers", SUB_PROVIDER, "auth", "type"]), "broker")?
  xsh_test.same("settings base url", at(settings, ["providers", SUB_PROVIDER, "base_url"]), f"http://127.0.0.1:{port}/v1")?
  xsh_test.same("settings model", at(settings, ["models", SUB_PROVIDER]), SUB_MODEL)?
  xsh_test.same("settings effort", at(settings, ["effort"]), SUB_EFFORT)?
  xsh_test.same("settings steps", at(settings, ["max_agent_steps"]), "1000")?
  let tools = [value.require(Str)? for value in json.get(settings, ["tools"], []).require(List[Any])?]
  xsh_test.same("settings tools", tools.join(" "), "read_file write_file edit_file shell")?
  let settings_text = json.encode(settings)?
  for banned in ["api_key", "apiKey", "\"key\"", "\"token\"", "chatgpt.com/backend-api", SUB_EMAIL, SUB_LEGACY, key] {
    xsh_test.expect(banned not in settings_text, f"the worker settings contain {banned}")?
  }
  let broker_out = fp"{output}.broker.out".read_text() ?? ""
  xsh_test.has("broker banner", broker_out, f"xfx subscription broker listening on 127.0.0.1:{port}")?
  xsh_test.expect(key not in broker_out, "the broker printed its key")?
  let base = f"http://127.0.0.1:{port}/v1"
  let post_body = bytes.from_text(json.encode({model: SUB_MODEL, input: [{role: "user", content: "hi"}], store: false, stream: true})?)
  let json_head = [{name: "Content-Type", value: "application/json"}]
  let missing = net.request({method: "POST", url: f"{base}/responses", headers: json_head, body: post_body, timeout: 10s, redirects: 0})?
  xsh_test.same_int("broker missing key", missing.status, 401)?
  let wrong = net.request({method: "POST", url: f"{base}/responses",
                           headers: [{name: "Content-Type", value: "application/json"}, {name: "Authorization", value: "Bearer wrong-key"}],
                           body: post_body, timeout: 10s, redirects: 0})?
  xsh_test.same_int("broker wrong key", wrong.status, 401)?
  let unlisted_body = bytes.from_text(json.encode({model: "other-model", input: [], store: false, stream: true})?)
  let unlisted = net.request({method: "POST", url: f"{base}/responses",
                              headers: [{name: "Content-Type", value: "application/json"}, {name: "Authorization", value: f"Bearer {key}"}],
                              body: unlisted_body, timeout: 10s, redirects: 0})?
  xsh_test.same_int("broker unlisted model", unlisted.status, 403)?
  xsh_test.has("broker model_not_entitled", unlisted.body.utf8() ?? "", "model_not_entitled")?
  let models = net.request({method: "GET", url: f"{base}/models", headers: [{name: "Authorization", value: f"Bearer {key}"}], timeout: 10s, redirects: 0})?
  xsh_test.same_int("broker models", models.status, 200)?
  (lab.root / "xfx-release").write("go\n")?
  let outcome = ended(lab, ran, given: sub_given())?
  xsh_test.expect(at(outcome, ["state"]) == "succeeded" and at(outcome, ["text"]) == TEXT, json.encode(outcome)?)?
  xsh_test.same("the ACP worker received the broker key", (fp"{lab.root}/xfx-acp-saw-key".read_text() ?? "").trim(), key)?
  xsh_test.expect(!(fp"{key_file}".exists() ?? true), f"the broker key file {key_file} survived teardown")?
  let proxy = json.get(job_record, ["proxy"], {}).require(Map[Any])?
  let broker_pid = json.get(proxy, ["pid"], 0).require(Int)?
  xsh_test.expect(!(bridge_lab.alive(f"{broker_pid}")?), "the broker process survived teardown")?
  let receipt = json.read(fp"{output}")?
  xsh_test.same("receipt reason", at(receipt, ["reason"]), "end_turn")?
  xsh_test.same("receipt termination", at(receipt, ["termination"]), "verified")?
  xsh_test.same("receipt provider", at(receipt, ["subscription", "provider"]), SUB_PROVIDER)?
  xsh_test.same("receipt model", at(receipt, ["subscription", "model"]), SUB_MODEL)?
  xsh_test.same("receipt effort", at(receipt, ["subscription", "effort"]), SUB_EFFORT)?
  xsh_test.same("receipt account", at(receipt, ["subscription", "account"]), "acct-fixture")?
  xsh_test.same("receipt host id", at(receipt, ["subscription", "host_id"]), "host-fixture")?
  xsh_test.same("receipt entitlement", at(receipt, ["subscription", "entitlement"]), "cached")?
  xsh_test.same("receipt budgets", at(receipt, ["budgets", "maxToolCalls"]), "256")?
  let requests = broker_requests(lab)?
  let responses = [row for row in requests if at(row, ["path"]) == "/v1/responses" and at(row, ["authorized"]) == "true" and at(row, ["model"]) == SUB_MODEL]
  xsh_test.same_int("broker worker responses", responses.len(), 1)?
  xsh_test.same("broker request model", at(responses[0], ["model"]), SUB_MODEL)?
  xsh_test.same("broker request store", at(responses[0], ["store_false"]), "true")?
  xsh_test.same("broker request stream", at(responses[0], ["stream_true"]), "true")?
  let request_log = (lab.root / "xfx-broker-requests.jsonl").read_text() ?? ""
  xsh_test.expect(key not in request_log and SUB_LEGACY not in request_log, "the broker request log holds a secret")?
  for needle in [key, TOKEN, SUB_LEGACY, SUB_EMAIL] {
    let hits = files_with(lab.logs, needle)? + files_with(fp"{home}", needle)? + files_with(lab.root / ".local/share", needle)?
    xsh_test.same(f"files holding secret {needle[..8]}", hits.join(" "), "")?
  }
  xsh_test.same("legacy codex login untouched", legacy_file.read_text()?, legacy_before)?
  xsh_test.expect(!((fp"{home}/.codex").exists() ?? false), "the worker FX_HOME holds a copied codex login")?
  let calls = (fp"{lab.root}/xfx-calls".read_text() ?? "").split("\n") |> sort
  let call_text = calls.join("\n")
  xsh_test.expect("login" not in call_text, f"usr launched a login command: {call_text}")?
  xsh_test.expect(key not in call_text and SUB_LEGACY not in call_text, "the launcher arguments hold a secret")?
  mode(lab, "end-turn")?
  let scout = succeeded(lab, given: sub_given({read_only: true}))?
  let scout_job = job(scout)?
  let scout_home = fp"{at(scout_job, ["fxHome"])}"
  let scout_settings = json.read(scout_home / "settings.json")?
  let scout_tools = [value.require(Str)? for value in json.get(scout_settings, ["tools"], []).require(List[Any])?]
  xsh_test.same("scout subscription tools", scout_tools.join(" "), "read_file")?
  xsh_test.same("scout subscription shell", at(scout_settings, ["permission", "shell"]), "deny")?
  xsh_test.same("scout subscription edit", at(scout_settings, ["permission", "edit"]), "deny")?
  xsh_test.same("scout subscription read", at(scout_settings, ["permission", "read"]), "allow")?
  xsh_test.same("scout subscription approval", at(scout_job, ["approve_shell"]), "false")?
  Ok()
}

proc subscription_refusals() -> Result[Unit, Error] {
  let lab = subscription_lab("subscription-refusals")?
  defer { stop_upstream(lab.upstream) }
  let before = files(lab.logs)?
  raw_status(lab, json.encode(sub_status(configured: false))?)?
  xsh_test.same("not configured", at(json.decode(probe(lab, "start", given: sub_given())?)?, ["refused"]), "XFX subscription is not configured")?
  xsh_test.same("not configured leaves files", files(lab.logs)?, before)?
  raw_status(lab, json.encode(sub_status(expired: true))?)?
  xsh_test.same("entitlement expired", at(json.decode(probe(lab, "start", given: sub_given())?)?, ["refused"]), "XFX subscription entitlement is expired")?
  xsh_test.same("expired leaves files", files(lab.logs)?, before)?
  raw_status(lab, "{}")?
  xsh_test.same("invalid shape", at(json.decode(probe(lab, "start", given: sub_given())?)?, ["refused"]), "XFX subscription status has an invalid shape")?
  raw_status(lab, json.encode(sub_status(models: 0))?)?
  xsh_test.same("empty cached catalog", at(json.decode(probe(lab, "start", given: sub_given())?)?, ["refused"]), "XFX subscription entitlement lists no models")?
  raw_status(lab, json.encode(sub_status(plan_usage: false))?)?
  xsh_test.same("plan usage", at(json.decode(probe(lab, "start", given: sub_given())?)?, ["refused"]), "XFX subscription plan usage is not granted")?
  raw_status(lab, json.encode(sub_status(account: ""))?)?
  xsh_test.same("unknown account", at(json.decode(probe(lab, "start", given: sub_given())?)?, ["refused"]), "XFX subscription account is unknown")?
  write_status(lab, sub_status())?
  xsh_test.same("model mismatch", at(json.decode(probe(lab, "start", given: sub_given({model: "other-model"}))?)?, ["refused"]),
                "Unsupported XFX subscription model or effort")?
  xsh_test.same("effort mismatch", at(json.decode(probe(lab, "start", given: sub_given({effort: "low"}))?)?, ["refused"]),
                "Unsupported XFX subscription model or effort")?
  xsh_test.same("unknown provider", at(json.decode(probe(lab, "start", given: sub_given({provider: "mystery"}))?)?, ["refused"]),
                "Pinned XFX runtime/provider unavailable")?
  xsh_test.same("model mismatch leaves files", files(lab.logs)?, before)?
  switched(lab, "xfx-subscription", false)?
  xsh_test.same("switch off available", probe(lab, "available", given: sub_given())?, "false")?
  xsh_test.same("switch off", at(json.decode(probe(lab, "start", given: sub_given())?)?, ["refused"]), "XFX subscription route is disabled in harnesses.json")?
  switched(lab, "xfx-subscription", true)?
  write_status(lab, sub_status(cached: false))?
  let ran = succeeded(lab, given: sub_given())?
  let ran_job = job(ran)?
  xsh_test.same("uncached entitlement pin", at(ran_job, ["subscription", "entitlement"]), "unknown")?
  let ran_receipt = json.read(fp"{at(json.decode(ran)?, ["output"])}")?
  xsh_test.same("uncached entitlement receipt", at(ran_receipt, ["subscription", "entitlement"]), "unknown")?
  let token = probe(lab, "token", given: sub_given(), ran: ran)?
  xsh_test.expect(token.starts_with(f"xfx:{RUNTIME}:"), f"the token is {token}")?
  write_status(lab, sub_status(account: "acct-other"))?
  xsh_test.same("changed account preflight", probe(lab, "preflight", given: sub_given({resume: token}))?, "XFX subscription account changed; refusing to resume")?
  let before_resume = files(lab.logs)?
  xsh_test.same("changed account start", at(json.decode(probe(lab, "start", given: sub_given({resume: token}))?)?, ["refused"]),
                "XFX subscription account changed; refusing to resume")?
  xsh_test.same("changed account leaves files", files(lab.logs)?, before_resume)?
  write_status(lab, sub_status(expired: true))?
  xsh_test.same("expired resume", probe(lab, "preflight", given: sub_given({resume: token}))?, "XFX subscription entitlement is expired")?
  write_status(lab, sub_status())?
  xsh_test.same("restored preflight", probe(lab, "preflight", given: sub_given({resume: token}))?, "ok")?
  Ok()
}

proc subscription_stops() -> Result[Unit, Error] {
  let cases = [["plan-limit", "subscription route rejected (429): subscription_sharing_usage_limit_exceeded", "plan_limit"],
               ["not-entitled", "subscription route rejected (403): model_not_entitled", "model_not_entitled"],
               ["unauthorized", "subscription route rejected (401): subscription_sharing_invalid_user", "invalid_credential"]]
  for entry in cases {
    let name = entry[0]
    let lab = subscription_lab(f"subscription-stop-{name}")?
    defer { stop_upstream(lab.upstream) }
    broker_mode(lab, name)?
    let ran = probe(lab, "start", given: sub_given())?
    xsh_test.expect("refused" not in ran, ran)?
    let outcome = ended(lab, ran, given: sub_given())?
    xsh_test.same(f"{name}: state", at(outcome, ["state"]), "failed")?
    xsh_test.has(f"{name}: error", at(outcome, ["error"]), f"XFX {entry[1]}")?
    let output = at(json.decode(ran)?, ["output"])
    let receipt = json.read(fp"{output}")?
    xsh_test.same(f"{name}: reason", at(receipt, ["reason"]), "provider_stop")?
    xsh_test.same(f"{name}: typed stop", at(receipt, ["provider_stop"]), entry[1])?
    xsh_test.same(f"{name}: stop kind", at(receipt, ["provider_stop_kind"]), entry[2])?
    xsh_test.same(f"{name}: termination", at(receipt, ["termination"]), "verified")?
    xsh_test.same_int(f"{name}: broker requests", broker_requests(lab)?.len(), 1)?
    let job_record = job(ran)?
    xsh_test.expect("OPENAI_API_KEY" not in json.encode(json.get(job_record, ["env"], null))?, f"{name}: OPENAI_API_KEY in worker env")?
    let key_file = at(job_record, ["env_files", "XFX_BROKER_KEY"])
    xsh_test.expect(!(fp"{key_file}".exists() ?? true), f"{name}: the broker key file survived")?
  }
  let lab = subscription_lab("subscription-stop-stream")?
  defer { stop_upstream(lab.upstream) }
  broker_mode(lab, "stream-failed")?
  let ran = probe(lab, "start", given: sub_given())?
  xsh_test.expect("refused" not in ran, ran)?
  let outcome = ended(lab, ran, given: sub_given())?
  xsh_test.same("stream-failed: state", at(outcome, ["state"]), "failed")?
  xsh_test.has("stream-failed: error", at(outcome, ["error"]), "XFX provider response failed: subscription_sharing_usage_unavailable")?
  let receipt = json.read(fp"{at(json.decode(ran)?, ["output"])}")?
  xsh_test.same("stream-failed: reason", at(receipt, ["reason"]), "provider_stop")?
  xsh_test.same("stream-failed: typed", at(receipt, ["provider_stop"]), "provider response failed: subscription_sharing_usage_unavailable")?
  xsh_test.same("stream-failed: kind", at(receipt, ["provider_stop_kind"]), "usage_unavailable")?
  xsh_test.same_int("stream-failed: broker requests", broker_requests(lab)?.len(), 1)?
  let failed = subscription_lab("subscription-broker-fail")?
  defer { stop_upstream(failed.upstream) }
  broker_mode(failed, "fail")?
  xsh_test.same("broker failure", at(json.decode(probe(failed, "start", given: sub_given())?)?, ["refused"]), "XFX subscription broker did not start")?
  xsh_test.same("broker failure leaves files", files(failed.logs)?, "")?
  Ok()
}

proc subscription_cancellation() -> Result[Unit, Error] {
  let lab = subscription_lab("subscription-cancellation")?
  defer { stop_upstream(lab.upstream) }
  mode(lab, "hold")?
  let ran = probe(lab, "start", given: sub_given())?
  xsh_test.expect("refused" not in ran, ran)?
  let output = at(json.decode(ran)?, ["output"])
  let _ = eventually(fp"{output}.native.json")?
  let _ = eventually(lab.root / "xfx-broker-requests.jsonl")?
  xsh_test.same("the cancellation", probe(lab, "cancel", given: sub_given(), ran: ran)?, "true")?
  let outcome = ended(lab, ran, given: sub_given())?
  xsh_test.same("the cancelled outcome", at(outcome, ["state"]), "cancelled")?
  let receipt = json.read(fp"{output}")?
  xsh_test.same("the cancelled reason", at(receipt, ["reason"]), "cancelled")?
  xsh_test.same("the cancelled termination", at(receipt, ["termination"]), "verified")?
  let job_record = job(ran)?
  let key_file = at(job_record, ["env_files", "XFX_BROKER_KEY"])
  xsh_test.expect(key_file != "" and !(fp"{key_file}".exists() ?? true), "the cancelled run kept its key file")?
  let broker_pid = at(json.get(job_record, ["proxy"], {}).require(Map[Any])?, ["pid"])
  xsh_test.expect(!(bridge_lab.alive(broker_pid)?), "the cancelled run kept its broker")?
  Ok()
}

proc subscription_bridge() -> Result[Unit, Error] {
  let found = new_bridge_lab("bridge-subscription")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  xsh_test.write_exec(lab.root / ".local/bin/opencode", "#!/bin/sh\nexit 1\n")?
  bridge_lab.routes(lab, ["xfx", "xfx-worker", "opencode-go", "xfx-subscription"])?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share"}
  let id = bridge_lab.start(lab, tier: "worker", scope: {attempt_limit: 2}, changes: changes)?
  let record = json.read(lab.state / f"{id}.json")?
  xsh_test.same("plan kind", bridge_lab.at(record, ["plan", "kind"]), "xfx-fallback")?
  xsh_test.same("plan subscription provider", at(record, ["plan", "subscription", "provider"]), SUB_PROVIDER)?
  xsh_test.same("plan subscription model", at(record, ["plan", "subscription", "model"]), SUB_MODEL)?
  xsh_test.same("plan subscription effort", at(record, ["plan", "subscription", "effort"]), SUB_EFFORT)?
  xsh_test.same("plan subscription runtime", at(record, ["plan", "subscription", "runtimeVersion"]), RUNTIME)?
  xsh_test.same("target provider", at(record, ["execution", "selection", "provider"]), SUB_PROVIDER)?
  xsh_test.same("target model", at(record, ["execution", "selection", "model"]), SUB_MODEL)?
  xsh_test.same("target effort", at(record, ["execution", "selection", "effort"]), SUB_EFFORT)?
  xsh_test.same("session account", at(record, ["subscription", "account"]), "acct-fixture")?
  xsh_test.same("session host id", at(record, ["subscription", "host_id"]), "host-fixture")?
  xsh_test.same("session model", at(record, ["subscription", "model"]), SUB_MODEL)?
  xsh_test.same("session effort", at(record, ["subscription", "effort"]), SUB_EFFORT)?
  xsh_test.same("session entitlement", at(record, ["subscription", "entitlement"]), "cached")?
  let raw_record = (lab.state / f"{id}.json").read_text()?
  xsh_test.expect("XFX_BROKER_KEY" not in raw_record and SUB_EMAIL not in raw_record, "the session record holds broker key material or the account email")?
  let ended = bridge_lab.ended(lab, id, changes: changes)?
  bridge_lab.shows("the subscription worker", ended, {state: "succeeded", acceptance_claim: "met", backend: "xfx"})?
  xsh_test.expect("XFX_BROKER_KEY" not in json.encode(ended)? and SUB_EMAIL not in json.encode(ended)?, "CLI output leaked broker key material or the account email")?
  let first_output = bridge_lab.at(record, ["execution", "run", "output"])
  let first_job = json.read(fp"{first_output}.job.json")?
  let first_job_text = fp"{first_output}.job.json".read_text()?
  xsh_test.expect(SUB_EMAIL not in first_job_text and "private-email" not in first_job_text, "the job record holds the account email")?
  let first_receipt_text = fp"{first_output}".read_text()?
  xsh_test.expect("XFX_BROKER_KEY" not in first_receipt_text and SUB_EMAIL not in first_receipt_text, "the receipt holds broker key material or the account email")?
  let key_file = at(first_job, ["env_files", "XFX_BROKER_KEY"])
  xsh_test.expect(key_file != "" and !(fp"{key_file}".exists() ?? true), "the first key file survived")?
  (lab.root / "xfx-subscription-status.json").write(json.encode(sub_status(account: "acct-other"))? + "\n")?
  bridge_lab.refuses(lab, "account change", bridge_lab.about(lab, "resume", id, text: "go on")?, "XFX subscription account changed; refusing to resume", changes)?
  let after = json.read(lab.state / f"{id}.json")?
  xsh_test.same("refused resume keeps account pin", at(after, ["subscription", "account"]), "acct-fixture")?
  xsh_test.same("refused resume keeps attempts", bridge_lab.at(after, ["attempts"]), "1")?
  (lab.root / "xfx-subscription-status.json").write(json.encode(sub_status())? + "\n")?
  let answer = bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "go on")?, changes:)?
  bridge_lab.shows("the subscription resume", answer, {status: "admitted", backend: "xfx"})?
  let again = bridge_lab.ended(lab, id, changes:)?
  bridge_lab.shows("the resumed subscription worker", again, {state: "succeeded", backend: "xfx"})?
  let record2 = json.read(lab.state / f"{id}.json")?
  xsh_test.same("the second attempt", bridge_lab.at(record2, ["attempts"]), "2")?
  xsh_test.same("resumed account pin", at(record2, ["subscription", "account"]), "acct-fixture")?
  xsh_test.same("resumed host pin", at(record2, ["subscription", "host_id"]), "host-fixture")?
  xsh_test.same("resumed model pin", at(record2, ["subscription", "model"]), SUB_MODEL)?
  xsh_test.same("resumed effort pin", at(record2, ["subscription", "effort"]), SUB_EFFORT)?
  let second_output = bridge_lab.at(record2, ["execution", "run", "output"])
  xsh_test.expect(second_output != first_output, "the resumed turn reused the first output")?
  let second_job = json.read(fp"{second_output}.job.json")?
  let second_key = at(second_job, ["env_files", "XFX_BROKER_KEY"])
  xsh_test.expect(second_key != "" and second_key != key_file and !(fp"{second_key}".exists() ?? true), "the resumed key file is wrong")?
  xsh_test.same("resumed job account", at(second_job, ["subscription", "account"]), "acct-fixture")?
  bridge_lab.routes(lab, ["xfx", "xfx-worker", "opencode-go"])?
  bridge_lab.refuses(lab, "switch off", bridge_lab.about(lab, "resume", id, text: "again")?, "is disabled in harnesses.json", changes)?
  Ok()
}

proc gateway_route() -> Result[Unit, Error] {
  let found = new_bridge_lab("bridge-gateway")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  xsh_test.write_exec(lab.root / ".local/bin/opencode", "#!/bin/sh\nexit 1\n")?
  bridge_lab.routes(lab, ["xfx", "xfx-worker", "opencode-go", "vercel-token-pass"])?
  root_mode(lab.root, "gate")?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share", VERCEL_TOKEN_PASS_API_KEY: GATEWAY_KEY}
  let id = bridge_lab.start(lab, tier: "worker", scope: {attempt_limit: 2}, changes: changes)?
  let record = json.read(lab.state / f"{id}.json")?
  let plan = json.get(record, ["plan"], {}).require(Map[Any])?
  xsh_test.same("the gateway plan kind", at(record, ["plan", "kind"]), "xfx-fallback")?
  xsh_test.same("the gateway plan provider", at(plan, ["xfxGateway", "provider"]), GATEWAY_PROVIDER)?
  xsh_test.same("the gateway plan model", at(plan, ["xfxGateway", "model"]), CHECKPOINT)?
  xsh_test.same("the gateway plan effort", at(plan, ["xfxGateway", "effort"]), "max")?
  xsh_test.same("the gateway plan runtime", at(plan, ["xfxGateway", "runtimeVersion"]), RUNTIME)?
  xsh_test.expect("xfxOpenRouter" not in plan and "subscription" not in plan, "the gateway plan admitted disabled routes")?
  xsh_test.same("the gateway selection provider", at(record, ["execution", "selection", "provider"]), GATEWAY_PROVIDER)?
  xsh_test.same("the gateway selection model", at(record, ["execution", "selection", "model"]), CHECKPOINT)?
  xsh_test.same("the gateway selection effort", at(record, ["execution", "selection", "effort"]), "max")?
  let output = at(record, ["execution", "run", "output"])
  let job_record = json.read(fp"{output}.job.json")?
  let home = at(job_record, ["fxHome"])
  let settings = json.read(fp"{home}/settings.json")?
  let key_file = at(settings, ["providers", GATEWAY_PROVIDER, "auth", "path"])
  xsh_test.same("the gateway settings model", at(settings, ["models", GATEWAY_PROVIDER]), CHECKPOINT)?
  xsh_test.same("the gateway settings effort", at(settings, ["effort"]), "max")?
  xsh_test.same("the gateway settings protocol", at(settings, ["providers", GATEWAY_PROVIDER, "protocol"]), "vercel-ai-gateway")?
  xsh_test.same("the gateway settings base url", at(settings, ["providers", GATEWAY_PROVIDER, "base_url"]), "https://ai-gateway.vercel.sh/v1")?
  xsh_test.same("the gateway settings auth", at(settings, ["providers", GATEWAY_PROVIDER, "auth", "type"]), "file")?
  xsh_test.expect(key_file.starts_with("/") and !key_file.starts_with(home + "/"), f"the gateway key file is {key_file}")?
  xsh_test.same("the gateway job cleanup", json.encode(json.get(job_record, ["cleanup_files"], null))?, json.encode([key_file])?)?
  xsh_test.same_int("the gateway key file mode", fs.stat(fp"{key_file}", follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  xsh_test.same_int("the gateway key directory mode", fs.stat(fp"{key_file}".parent(), follow_symlinks: false)?.mode.bit_and(0o777), 0o700)?
  xsh_test.same("the gateway key file content", fp"{key_file}".read_text()?, GATEWAY_KEY + "\n")?
  xsh_test.expect(json.get(job_record, ["proxy"], null) == null, "the gateway route started a proxy")?
  let env_text = json.encode(json.get(job_record, ["env"], null))?
  let env_files_text = json.encode(json.get(job_record, ["env_files"], null))?
  let job_text = fp"{output}.job.json".read_text()?
  let record_text = (lab.state / f"{id}.json").read_text()?
  let settings_text = fp"{home}/settings.json".read_text()?
  for text in [env_text, env_files_text, job_text, record_text, settings_text] {
    xsh_test.expect(GATEWAY_KEY not in text and "VERCEL_TOKEN_PASS_API_KEY" not in text, "the gateway key reached a bridge record")?
  }
  (lab.root / "xfx-release").write("go\n")?
  let ended = bridge_lab.ended(lab, id, changes: changes)?
  bridge_lab.shows("the gateway worker", ended, {state: "succeeded", acceptance_claim: "met", backend: "xfx"})?
  let requests = requests_of(found.upstream)?
  xsh_test.same_int("the gateway upstream requests", requests.len(), 1)?
  xsh_test.same("the gateway authorization", headers_of(requests[0]).get("authorization") ?? "", f"Bearer {GATEWAY_KEY}")?
  xsh_test.same("the gateway request model", at(json.decode(json.get(requests[0], ["body"], "{}").require(Str)?)?, ["model"]), CHECKPOINT)?
  xsh_test.expect(!(fp"{key_file}".exists() ?? true), "the gateway key file survived teardown")?
  xsh_test.expect(!(fp"{key_file}".parent().exists() ?? true), "the gateway key directory survived teardown")?
  xsh_test.same("the gateway key files left", files_with(lab.state, GATEWAY_KEY)?.join(" "), "")?
  let receipt = json.read(fp"{output}")?
  xsh_test.same("the gateway receipt reason", at(receipt, ["reason"]), "end_turn")?
  xsh_test.same("the gateway receipt termination", at(receipt, ["termination"]), "verified")?
  xsh_test.expect(GATEWAY_KEY not in fp"{output}".read_text()?, "the gateway receipt holds the key")?
  let refusals = new_lab("gateway-refusals", "sse")?
  defer { stop_upstream(refusals.upstream) }
  switched(refusals, "vercel-token-pass", true)?
  let given: Map[Any] = {provider: GATEWAY_PROVIDER, model: CHECKPOINT, effort: "max", runtime: RUNTIME, tier: "worker", read_only: false}
  let unkeyed = json.decode(probe(refusals, "start", given: given)?)?
  xsh_test.same("the missing gateway key", at(unkeyed, ["refused"]), "Token Pass credentials unavailable: set the restricted VERCEL_TOKEN_PASS_API_KEY in vault or the environment")?
  xsh_test.same("the missing gateway key leaves files", files(refusals.logs)?, "")?
  let changed_model: Map[Any] = {provider: GATEWAY_PROVIDER, model: "other", effort: "max", runtime: RUNTIME, tier: "worker", read_only: false}
  let wrong_model = json.decode(probe(refusals, "start", given: changed_model, changes: {VERCEL_TOKEN_PASS_API_KEY: GATEWAY_KEY})?)?
  xsh_test.same("the gateway model refusal", at(wrong_model, ["refused"]), "Unsupported XFX gateway model or effort")?
  xsh_test.same("the gateway model refusal leaves files", files(refusals.logs)?, "")?
  let changed_effort: Map[Any] = {provider: GATEWAY_PROVIDER, model: CHECKPOINT, effort: "high", runtime: RUNTIME, tier: "worker", read_only: false}
  let wrong_effort = json.decode(probe(refusals, "start", given: changed_effort, changes: {VERCEL_TOKEN_PASS_API_KEY: GATEWAY_KEY})?)?
  xsh_test.same("the gateway effort refusal", at(wrong_effort, ["refused"]), "Unsupported XFX gateway model or effort")?
  switched(refusals, "vercel-token-pass", false)?
  let disabled = json.decode(probe(refusals, "start", given: given, changes: {VERCEL_TOKEN_PASS_API_KEY: GATEWAY_KEY})?)?
  xsh_test.same("the gateway switch refusal", at(disabled, ["refused"]), "XFX gateway route is disabled in harnesses.json")?
  xsh_test.same("the gateway switch refusal leaves files", files(refusals.logs)?, "")?
  Ok()
}

proc openrouter_route() -> Result[Unit, Error] {
  let found = new_bridge_lab("bridge-openrouter")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  xsh_test.write_exec(lab.root / ".local/bin/opencode", "#!/bin/sh\nexit 1\n")?
  bridge_lab.routes(lab, ["xfx", "xfx-worker", "opencode-go", "openrouter"])?
  root_mode(lab.root, "gate")?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share", OPENROUTER_API_KEY: OPENROUTER_KEY}
  let id = bridge_lab.start(lab, tier: "worker", scope: {attempt_limit: 2}, changes: changes)?
  let record = json.read(lab.state / f"{id}.json")?
  let plan = json.get(record, ["plan"], {}).require(Map[Any])?
  xsh_test.same("the openrouter plan kind", at(record, ["plan", "kind"]), "xfx-fallback")?
  xsh_test.same("the openrouter plan provider", at(plan, ["xfxOpenRouter", "provider"]), OPENROUTER_PROVIDER)?
  xsh_test.same("the openrouter plan model", at(plan, ["xfxOpenRouter", "model"]), CHECKPOINT)?
  xsh_test.same("the openrouter plan effort", at(plan, ["xfxOpenRouter", "effort"]), "max")?
  xsh_test.expect("xfxGateway" not in plan and "subscription" not in plan, "the openrouter plan admitted disabled routes")?
  xsh_test.same("the openrouter selection provider", at(record, ["execution", "selection", "provider"]), OPENROUTER_PROVIDER)?
  xsh_test.same("the openrouter selection model", at(record, ["execution", "selection", "model"]), CHECKPOINT)?
  xsh_test.same("the openrouter selection effort", at(record, ["execution", "selection", "effort"]), "max")?
  let output = at(record, ["execution", "run", "output"])
  let job_record = json.read(fp"{output}.job.json")?
  let home = at(job_record, ["fxHome"])
  let settings = json.read(fp"{home}/settings.json")?
  let key_file = at(settings, ["providers", OPENROUTER_PROVIDER, "auth", "path"])
  xsh_test.same("the openrouter settings model", at(settings, ["models", OPENROUTER_PROVIDER]), CHECKPOINT)?
  xsh_test.same("the openrouter settings effort", at(settings, ["effort"]), "max")?
  xsh_test.same("the openrouter settings protocol", at(settings, ["providers", OPENROUTER_PROVIDER, "protocol"]), "openai-chat-completions")?
  xsh_test.same("the openrouter settings base url", at(settings, ["providers", OPENROUTER_PROVIDER, "base_url"]), "https://openrouter.ai/api/v1")?
  xsh_test.same("the openrouter settings auth", at(settings, ["providers", OPENROUTER_PROVIDER, "auth", "type"]), "file")?
  xsh_test.expect(key_file.starts_with("/") and !key_file.starts_with(home + "/"), f"the openrouter key file is {key_file}")?
  xsh_test.same_int("the openrouter key file mode", fs.stat(fp"{key_file}", follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  xsh_test.same_int("the openrouter key directory mode", fs.stat(fp"{key_file}".parent(), follow_symlinks: false)?.mode.bit_and(0o777), 0o700)?
  xsh_test.same("the openrouter key file content", fp"{key_file}".read_text()?, OPENROUTER_KEY + "\n")?
  xsh_test.expect(json.get(job_record, ["proxy"], null) == null, "the openrouter route started a proxy")?
  let env_text = json.encode(json.get(job_record, ["env"], null))?
  let job_text = fp"{output}.job.json".read_text()?
  let record_text = (lab.state / f"{id}.json").read_text()?
  let settings_text = fp"{home}/settings.json".read_text()?
  for text in [env_text, job_text, record_text, settings_text] {
    xsh_test.expect(OPENROUTER_KEY not in text and "OPENROUTER_API_KEY" not in text, "the openrouter key reached a bridge record")?
  }
  (lab.root / "xfx-release").write("go\n")?
  let ended = bridge_lab.ended(lab, id, changes: changes)?
  bridge_lab.shows("the openrouter worker", ended, {state: "succeeded", acceptance_claim: "met", backend: "xfx"})?
  let requests = requests_of(found.upstream)?
  xsh_test.same_int("the openrouter upstream requests", requests.len(), 1)?
  xsh_test.same("the openrouter authorization", headers_of(requests[0]).get("authorization") ?? "", f"Bearer {OPENROUTER_KEY}")?
  xsh_test.same("the openrouter request model", at(json.decode(json.get(requests[0], ["body"], "{}").require(Str)?)?, ["model"]), CHECKPOINT)?
  xsh_test.expect(!(fp"{key_file}".exists() ?? true), "the openrouter key file survived teardown")?
  xsh_test.expect(!(fp"{key_file}".parent().exists() ?? true), "the openrouter key directory survived teardown")?
  xsh_test.same("the openrouter key files left", files_with(lab.state, OPENROUTER_KEY)?.join(" "), "")?
  let receipt = json.read(fp"{output}")?
  xsh_test.same("the openrouter receipt reason", at(receipt, ["reason"]), "end_turn")?
  xsh_test.same("the openrouter receipt termination", at(receipt, ["termination"]), "verified")?
  xsh_test.expect(OPENROUTER_KEY not in fp"{output}".read_text()?, "the openrouter receipt holds the key")?
  let resume_answer = bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "go on")?, changes: changes)?
  bridge_lab.shows("the openrouter resume", resume_answer, {status: "admitted", backend: "xfx"})?
  let resumed = bridge_lab.ended(lab, id, changes: changes)?
  bridge_lab.shows("the resumed openrouter worker", resumed, {state: "succeeded", acceptance_claim: "met", backend: "xfx"})?
  let record2 = json.read(lab.state / f"{id}.json")?
  xsh_test.same("the resumed openrouter plan", json.encode(json.get(record2, ["plan"], null))?, json.encode(json.get(record, ["plan"], null))?)?
  xsh_test.same("the resumed openrouter provider", at(record2, ["execution", "selection", "provider"]), OPENROUTER_PROVIDER)?
  let output2 = at(record2, ["execution", "run", "output"])
  xsh_test.expect(output2 != output, "the resumed openrouter run reused the output")?
  let job2 = json.read(fp"{output2}.job.json")?
  let settings2 = json.read(fp"{at(job2, ["fxHome"])}/settings.json")?
  let key_file2 = at(settings2, ["providers", OPENROUTER_PROVIDER, "auth", "path"])
  xsh_test.expect(key_file2 != key_file and !(fp"{key_file2}".exists() ?? true), "the resumed openrouter key file is wrong")?
  xsh_test.same_int("the resumed openrouter upstream requests", requests_of(found.upstream)?.len(), 2)?
  xsh_test.same("the resumed openrouter key files left", files_with(lab.state, OPENROUTER_KEY)?.join(" "), "")?
  let refusals = new_lab("openrouter-refusals", "sse")?
  defer { stop_upstream(refusals.upstream) }
  switched(refusals, "openrouter", true)?
  let given: Map[Any] = {provider: OPENROUTER_PROVIDER, model: CHECKPOINT, effort: "max", runtime: RUNTIME, tier: "worker", read_only: false}
  let unkeyed = json.decode(probe(refusals, "start", given: given)?)?
  xsh_test.same("the missing openrouter key", at(unkeyed, ["refused"]), "OpenRouter credentials are not configured in this worker (vault OPENROUTER_API_KEY unavailable; run `vault set OPENROUTER_API_KEY`, then `vault unlock OPENROUTER_API_KEY --for 30m` or start the worker through `vault OPENROUTER_API_KEY --`); admission refused")?
  xsh_test.same("the missing openrouter key leaves files", files(refusals.logs)?, "")?
  let changed_model: Map[Any] = {provider: OPENROUTER_PROVIDER, model: "other", effort: "max", runtime: RUNTIME, tier: "worker", read_only: false}
  let wrong_model = json.decode(probe(refusals, "start", given: changed_model, changes: {OPENROUTER_API_KEY: OPENROUTER_KEY})?)?
  xsh_test.same("the openrouter model refusal", at(wrong_model, ["refused"]), "Unsupported XFX openrouter model or effort")?
  let changed_effort: Map[Any] = {provider: OPENROUTER_PROVIDER, model: CHECKPOINT, effort: "high", runtime: RUNTIME, tier: "worker", read_only: false}
  let wrong_effort = json.decode(probe(refusals, "start", given: changed_effort, changes: {OPENROUTER_API_KEY: OPENROUTER_KEY})?)?
  xsh_test.same("the openrouter effort refusal", at(wrong_effort, ["refused"]), "Unsupported XFX openrouter model or effort")?
  switched(refusals, "openrouter", false)?
  let disabled = json.decode(probe(refusals, "start", given: given, changes: {OPENROUTER_API_KEY: OPENROUTER_KEY})?)?
  xsh_test.same("the openrouter switch refusal", at(disabled, ["refused"]), "XFX OpenRouter route is disabled in harnesses.json")?
  xsh_test.same("the openrouter switch refusal leaves files", files(refusals.logs)?, "")?
  Ok()
}

proc switches_order() -> Result[Unit, Error] {
  let lab = new_lab("route-order", "sse")?
  defer { stop_upstream(lab.upstream) }
  let names = ["xfx", "xfx-worker", "opencode-go", "vercel-token-pass", "openrouter", "xfx-subscription", "fx", "fx-worker", "codex",
               "codex-bridge-worker", "pi", "pi-codex-api", "subagent-bridge"]
  for name in names { switched(lab, name, false)? }
  for name in names { switched(lab, name, true)? }
  let all_on = "pi:openai/gpt-6.1-terra/high xfx:opencode-go/deepseek-v4.1-flash/high xfx:gateway/deepseek/deepseek-v4.1-flash-1214/max xfx:subscription/gpt-5/high fx:opencode-go/deepseek-v4.1-flash/high fx:gateway/deepseek/deepseek-v4.1-flash-1214/high codex:/gpt-6.1-terra/high pi:opencode-go/deepseek-v4.1-flash/high pi:vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214/high xfx:openrouter/deepseek/deepseek-v4.1-flash-1214/max pi:openrouter/deepseek/deepseek-v4.1-flash-1214/high"
  xsh_test.same("the full worker ladder", routes_line(lab)?, all_on)?
  let full_plan = plan_of_lab(lab)?
  for key in ["xfx", "xfxGateway", "xfxOpenRouter", "subscription", "fx", "codex", "pi"] { xsh_test.expect(key in full_plan, f"the full plan lacks {key}")? }
  xsh_test.same("the scout gateway effort", at(plan_of_lab(lab, "scout")?, ["xfxGateway", "effort"]), "low")?
  xsh_test.same("the mechanic gateway effort", at(plan_of_lab(lab, "mechanic")?, ["xfxGateway", "effort"]), "high")?
  xsh_test.same("the worker gateway effort", at(plan_of_lab(lab, "worker")?, ["xfxGateway", "effort"]), "max")?
  switched(lab, "pi-codex-api", false)?
  switched(lab, "vercel-token-pass", false)?
  xsh_test.same("the ladder without Token Pass", routes_line(lab)?,
                "xfx:opencode-go/deepseek-v4.1-flash/high xfx:subscription/gpt-5/high fx:opencode-go/deepseek-v4.1-flash/high codex:/gpt-6.1-terra/high pi:opencode-go/deepseek-v4.1-flash/high xfx:openrouter/deepseek/deepseek-v4.1-flash-1214/max pi:openrouter/deepseek/deepseek-v4.1-flash-1214/high")?
  let no_gateway = plan_of_lab(lab)?
  xsh_test.expect("xfxGateway" not in no_gateway and "xfxOpenRouter" in no_gateway, "the plan without Token Pass is wrong")?
  switched(lab, "vercel-token-pass", true)?
  switched(lab, "openrouter", false)?
  xsh_test.same("the ladder without OpenRouter", routes_line(lab)?,
                "xfx:opencode-go/deepseek-v4.1-flash/high xfx:gateway/deepseek/deepseek-v4.1-flash-1214/max xfx:subscription/gpt-5/high fx:opencode-go/deepseek-v4.1-flash/high fx:gateway/deepseek/deepseek-v4.1-flash-1214/high codex:/gpt-6.1-terra/high pi:opencode-go/deepseek-v4.1-flash/high pi:vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214/high")?
  let no_openrouter = plan_of_lab(lab)?
  xsh_test.expect("xfxOpenRouter" not in no_openrouter and "xfxGateway" in no_openrouter, "the plan without OpenRouter is wrong")?
  switched(lab, "vercel-token-pass", false)?
  xsh_test.same("the ladder without either", routes_line(lab)?,
                "xfx:opencode-go/deepseek-v4.1-flash/high xfx:subscription/gpt-5/high fx:opencode-go/deepseek-v4.1-flash/high codex:/gpt-6.1-terra/high pi:opencode-go/deepseek-v4.1-flash/high")?
  let neither = plan_of_lab(lab)?
  xsh_test.expect("xfxGateway" not in neither and "xfxOpenRouter" not in neither, "the plan admitted a disabled key route")?
  switched(lab, "vercel-token-pass", true)?
  switched(lab, "openrouter", true)?
  switched(lab, "xfx-worker", false)?
  let no_xfx = plan_of_lab(lab)?
  xsh_test.same("the plan without xfx-worker", at(no_xfx, ["kind"]), "fx-fallback")?
  xsh_test.expect("xfx" not in no_xfx and "xfxGateway" not in no_xfx and "xfxOpenRouter" not in no_xfx, "the plan admitted XFX without xfx-worker")?
  xsh_test.same("the ladder without xfx-worker", routes_line(lab)?,
                "fx:opencode-go/deepseek-v4.1-flash/high fx:gateway/deepseek/deepseek-v4.1-flash-1214/high codex:/gpt-6.1-terra/high pi:opencode-go/deepseek-v4.1-flash/high pi:vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214/high pi:openrouter/deepseek/deepseek-v4.1-flash-1214/high")?
  switched(lab, "xfx-worker", true)?
  switched(lab, "xfx-subscription", false)?
  let no_subscription = plan_of_lab(lab)?
  xsh_test.expect("subscription" not in no_subscription and "xfxGateway" in no_subscription and "xfxOpenRouter" in no_subscription, "the plan without subscription is wrong")?
  xsh_test.same("the ladder without subscription", routes_line(lab)?,
                "xfx:opencode-go/deepseek-v4.1-flash/high xfx:gateway/deepseek/deepseek-v4.1-flash-1214/max fx:opencode-go/deepseek-v4.1-flash/high fx:gateway/deepseek/deepseek-v4.1-flash-1214/high codex:/gpt-6.1-terra/high pi:opencode-go/deepseek-v4.1-flash/high pi:vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214/high xfx:openrouter/deepseek/deepseek-v4.1-flash-1214/max pi:openrouter/deepseek/deepseek-v4.1-flash-1214/high")?
  Ok()
}

proc quota_fallback() -> Result[Unit, Error] {
  let gateway = new_bridge_lab("quota-gateway")?
  defer { stop_upstream(gateway.upstream) }
  let lab = gateway.lab
  bridge_lab.routes(lab, ["xfx", "xfx-worker", "opencode-go", "vercel-token-pass"])?
  root_provider_mode(lab.root, PROVIDER, "quota")?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share", VERCEL_TOKEN_PASS_API_KEY: GATEWAY_KEY}
  let id = bridge_lab.start(lab, tier: "worker", scope: {attempt_limit: 2}, changes: changes)?
  let ended = bridge_lab.ended(lab, id, changes: changes)?
  bridge_lab.shows("the gateway fallback", ended, {state: "succeeded", acceptance_claim: "met", backend: "xfx"})?
  let record = json.read(lab.state / f"{id}.json")?
  xsh_test.same("the quota fallback plan kind", at(record, ["plan", "kind"]), "xfx-fallback")?
  xsh_test.same("the quota fallback started on opencode-go", at(record, ["plan", "xfx", "model"]), MODEL)?
  xsh_test.same("the quota fallback gateway pin", at(record, ["plan", "xfxGateway", "model"]), CHECKPOINT)?
  xsh_test.same("the quota fallback provider", at(record, ["execution", "selection", "provider"]), GATEWAY_PROVIDER)?
  xsh_test.same("the quota fallback model", at(record, ["execution", "selection", "model"]), CHECKPOINT)?
  xsh_test.same("the quota fallback effort", at(record, ["execution", "selection", "effort"]), "max")?
  xsh_test.same("the quota fallback reason", at(record, ["fallback_reason"]), "XFX provider/model exhausted or unavailable; continued on XFX before edits.")?
  xsh_test.has("the quota fallback detail", at(record, ["fallback_detail"]), "provider quota exhaustion")?
  let store = json.read(lab.state / "exhaustion.json")?
  let entries = json.get(store, ["routes"], {}).require(Map[Any])?
  let key = "xfx:opencode-go/deepseek-v4.1-flash"
  xsh_test.expect(key in entries, f"the exhausted opencode-go route was not recorded: {json.encode(store)?}")?
  xsh_test.has("the exhaustion reason", at(entries[key].require(Map[Any])?, ["reason"]), "provider quota exhaustion")?
  let output = at(record, ["execution", "run", "output"])
  let job_record = json.read(fp"{output}.job.json")?
  xsh_test.same("the quota fallback job model", at(job_record, ["selection", "model"]), CHECKPOINT)?
  let args = [value.require(Str)? for value in json.get(job_record, ["args"], []).require(List[Any])?].join(" ")
  xsh_test.has("the quota fallback job arguments", args, f"--model {CHECKPOINT}")?
  let requests = requests_of(gateway.upstream)?
  xsh_test.same_int("the quota fallback upstream requests", requests.len(), 1)?
  xsh_test.same("the quota fallback authorization", headers_of(requests[0]).get("authorization") ?? "", f"Bearer {GATEWAY_KEY}")?
  xsh_test.same("the quota fallback request model", at(json.decode(json.get(requests[0], ["body"], "{}").require(Str)?)?, ["model"]), CHECKPOINT)?
  let fx_found = new_bridge_lab("quota-fx")?
  defer { stop_upstream(fx_found.upstream) }
  let fx_lab = fx_found.lab
  bridge_lab.routes(fx_lab, ["xfx", "xfx-worker", "opencode-go", "fx", "fx-worker"])?
  bridge_lab.step(fx_lab, "fx", "end-turn")?
  root_provider_mode(fx_lab.root, PROVIDER, "quota")?
  let fx_changes: Map[Str] = {XDG_DATA_HOME: f"{fx_lab.root}/.local/share"}
  let fx_id = bridge_lab.start(fx_lab, tier: "worker", scope: {attempt_limit: 2}, changes: fx_changes)?
  let fx_ended = bridge_lab.ended(fx_lab, fx_id, changes: fx_changes)?
  bridge_lab.shows("the FX fallback", fx_ended, {state: "succeeded", acceptance_claim: "met", backend: "fx"})?
  let fx_record = json.read(fx_lab.state / f"{fx_id}.json")?
  let fx_plan = json.get(fx_record, ["plan"], {}).require(Map[Any])?
  xsh_test.expect("xfxGateway" not in fx_plan and "xfxOpenRouter" not in fx_plan and "subscription" not in fx_plan, "the FX fallback plan admitted disabled routes")?
  xsh_test.same("the FX fallback executor", at(fx_record, ["execution", "executor"]), "fx")?
  xsh_test.same("the FX fallback provider", at(fx_record, ["execution", "selection", "provider"]), PROVIDER)?
  xsh_test.same("the FX fallback model", at(fx_record, ["execution", "selection", "model"]), MODEL)?
  xsh_test.same("the FX fallback effort", at(fx_record, ["execution", "selection", "effort"]), "high")?
  xsh_test.same("the FX fallback reason", at(fx_record, ["fallback_reason"]), "XFX provider/model exhausted or unavailable; continued on FX before edits.")?
  Ok()
}

proc go_expiry_fallback() -> Result[Unit, Error] {
  for tier in ["scout", "worker"] {
    let found = new_bridge_lab(f"go-expired-{tier}")?
    defer { stop_upstream(found.upstream) }
    let lab = found.lab
    bridge_lab.routes(lab, ["xfx", "xfx-worker", "opencode-go", "vercel-token-pass"])?
    root_provider_mode(lab.root, PROVIDER, "go-expired")?
    let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share", VERCEL_TOKEN_PASS_API_KEY: GATEWAY_KEY}
    let id = bridge_lab.start(lab, tier: tier, scope: {attempt_limit: 2}, changes: changes)?
    let ended = bridge_lab.ended(lab, id, changes: changes)?
    bridge_lab.shows("the Go expiry fallback", ended, {state: "succeeded", acceptance_claim: "met", backend: "xfx"})?
    let record = json.read(lab.state / f"{id}.json")?
    xsh_test.same("the next provider", at(record, ["execution", "selection", "provider"]), GATEWAY_PROVIDER)?
    xsh_test.has("the typed failure", at(record, ["fallback_detail"]), "opencode-go subscription unavailable")?
    let store = json.read(lab.state / "exhaustion.json")?
    let entries = json.get(store, ["routes"], {}).require(Map[Any])?
    xsh_test.expect("opencode-go:entitlement" in entries, "Go entitlement pool not recorded")?
  }
  let found = new_bridge_lab("go-forbidden")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  bridge_lab.routes(lab, ["xfx", "xfx-worker", "opencode-go", "vercel-token-pass"])?
  root_provider_mode(lab.root, PROVIDER, "go-forbidden")?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share", VERCEL_TOKEN_PASS_API_KEY: GATEWAY_KEY}
  let id = bridge_lab.start(lab, tier: "worker", scope: {attempt_limit: 2}, changes: changes)?
  let ended = bridge_lab.ended(lab, id, changes: changes)?
  bridge_lab.shows("an unknown 403 stays terminal", ended, {state: "failed", backend: "xfx"})?
  let record = json.read(lab.state / f"{id}.json")?
  xsh_test.same("no fallback after ambiguous 403", at(record, ["execution", "selection", "provider"]), PROVIDER)?
  xsh_test.same_int("no gateway request after ambiguous 403", requests_of(found.upstream)?.len(), 0)?
  Ok()
}

proc fallback_exhaustion() -> Result[Unit, Error] {
  let found = new_bridge_lab("exhaustion-chain")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  bridge_lab.routes(lab, ["xfx", "xfx-worker", "opencode-go", "vercel-token-pass", "openrouter", "xfx-subscription", "fx", "fx-worker"])?
  bridge_lab.prefer(lab, ["xfx:opencode-go", "xfx:gateway", "xfx:subscription", "xfx:openrouter"])?
  root_provider_mode(lab.root, PROVIDER, "quota")?
  root_provider_mode(lab.root, GATEWAY_PROVIDER, "quota")?
  root_provider_mode(lab.root, OPENROUTER_PROVIDER, "quota")?
  (lab.root / "xfx-subscription-status.json").write(json.encode(sub_status(configured: false))? + "\n")?
  bridge_lab.step(lab, "fx", "end-turn")?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share", VERCEL_TOKEN_PASS_API_KEY: GATEWAY_KEY, OPENROUTER_API_KEY: OPENROUTER_KEY}
  let id = bridge_lab.start(lab, tier: "worker", scope: {attempt_limit: 2}, changes: changes)?
  let ended = bridge_lab.ended(lab, id, changes: changes)?
  bridge_lab.shows("the exhausted chain", ended, {state: "succeeded", acceptance_claim: "met", backend: "fx"})?
  let record = json.read(lab.state / f"{id}.json")?
  let plan = json.get(record, ["plan"], {}).require(Map[Any])?
  xsh_test.same("the chain plan go provider", at(plan, ["xfx", "provider"]), PROVIDER)?
  xsh_test.same("the chain plan gateway provider", at(plan, ["xfxGateway", "provider"]), GATEWAY_PROVIDER)?
  xsh_test.same("the chain plan openrouter provider", at(plan, ["xfxOpenRouter", "provider"]), OPENROUTER_PROVIDER)?
  xsh_test.same("the chain plan subscription provider", at(plan, ["subscription", "provider"]), SUB_PROVIDER)?
  xsh_test.same("the chain plan fx model", at(plan, ["fx", "model"]), MODEL)?
  xsh_test.same("the chain executor", at(record, ["execution", "executor"]), "fx")?
  xsh_test.same("the chain provider", at(record, ["execution", "selection", "provider"]), PROVIDER)?
  xsh_test.same("the chain model", at(record, ["execution", "selection", "model"]), at(plan, ["fx", "model"]))?
  xsh_test.same("the chain effort", at(record, ["execution", "selection", "effort"]), "high")?
  xsh_test.same("the chain fallback reason", at(record, ["fallback_reason"]), "XFX provider/model exhausted or unavailable; continued on FX before edits.")?
  let store = json.read(lab.state / "exhaustion.json")?
  let entries = json.get(store, ["routes"], {}).require(Map[Any])?
  for key in ["xfx:opencode-go/deepseek-v4.1-flash", "xfx:gateway/deepseek/deepseek-v4.1-flash-1214", "xfx:openrouter/deepseek/deepseek-v4.1-flash-1214"] {
    xsh_test.expect(key in entries, f"the exhausted route {key} was not recorded: {json.encode(store)?}")?
    xsh_test.has(f"the exhaustion reason of {key}", at(entries[key].require(Map[Any])?, ["reason"]), "provider quota exhaustion")?
  }
  xsh_test.expect("xfx:subscription/gpt-5" not in entries, "a refused subscription route was recorded as quota exhausted")?
  let keys = ["xfx:opencode-go/deepseek-v4.1-flash", "xfx:gateway/deepseek/deepseek-v4.1-flash-1214", "xfx:openrouter/deepseek/deepseek-v4.1-flash-1214", "xfx:subscription/gpt-5"]
  let codex_found = new_bridge_lab("exhaustion-codex")?
  defer { stop_upstream(codex_found.upstream) }
  bridge_lab.routes(codex_found.lab, ["xfx", "xfx-worker", "opencode-go", "vercel-token-pass", "openrouter", "xfx-subscription", "codex", "codex-bridge-worker"])?
  exhaust_routes(codex_found.lab, keys)?
  let codex_changes: Map[Str] = {XDG_DATA_HOME: f"{codex_found.lab.root}/.local/share"}
  let codex_id = bridge_lab.start(codex_found.lab, tier: "worker", scope: {attempt_limit: 1}, changes: codex_changes)?
  let codex_ended = bridge_lab.ended(codex_found.lab, codex_id, changes: codex_changes)?
  bridge_lab.shows("the exhausted Codex fallback", codex_ended, {state: "succeeded", acceptance_claim: "met", backend: "codex"})?
  let codex_record = json.read(codex_found.lab.state / f"{codex_id}.json")?
  xsh_test.same("the Codex fallback executor", at(codex_record, ["execution", "executor"]), "codex")?
  xsh_test.same("the Codex fallback model", at(codex_record, ["execution", "selection", "model"]), "gpt-6.1-terra")?
  xsh_test.same("the Codex fallback reason", at(codex_record, ["fallback_reason"]), "Earlier enabled routes are unavailable; continued on Codex before edits.")?
  let pi_found = new_bridge_lab("exhaustion-pi")?
  defer { stop_upstream(pi_found.upstream) }
  bridge_lab.serve(pi_found.lab, ["opencode-go"])?
  bridge_lab.step(pi_found.lab, "pi", "say 'proof\\nACCEPTANCE: met'")?
  bridge_lab.routes(pi_found.lab, ["xfx", "xfx-worker", "opencode-go", "vercel-token-pass", "openrouter", "xfx-subscription"])?
  exhaust_routes(pi_found.lab, keys)?
  let pi_changes: Map[Str] = {XDG_DATA_HOME: f"{pi_found.lab.root}/.local/share"}
  let pi_id = bridge_lab.start(pi_found.lab, tier: "worker", scope: {attempt_limit: 1}, changes: pi_changes)?
  let pi_ended = bridge_lab.ended(pi_found.lab, pi_id, changes: pi_changes)?
  bridge_lab.shows("the exhausted Pi fallback", pi_ended, {state: "succeeded", acceptance_claim: "met", backend: "pi"})?
  let pi_record = json.read(pi_found.lab.state / f"{pi_id}.json")?
  xsh_test.same("the Pi fallback backend", at(pi_record, ["backend"]), "pi")?
  xsh_test.same("the Pi fallback provider", at(pi_record, ["execution", "selection", "providerID"]), PROVIDER)?
  xsh_test.same("the Pi fallback model", at(pi_record, ["execution", "selection", "id"]), MODEL)?
  xsh_test.same("the Pi fallback reason", at(pi_record, ["fallback_reason"]), "Earlier enabled routes are unavailable; continued on an approved Pi provider before edits.")?
  Ok()
}

proc immutable_plan() -> Result[Unit, Error] {
  let found = new_bridge_lab("immutable-plan")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  bridge_lab.routes(lab, ["xfx", "xfx-worker", "opencode-go", "fx", "fx-worker"])?
  bridge_lab.step(lab, "fx", "end-turn")?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share"}
  let id = bridge_lab.start(lab, tier: "worker", scope: {attempt_limit: 2}, changes: changes)?
  bridge_lab.shows("the first worker", bridge_lab.ended(lab, id, changes: changes)?, {state: "succeeded", acceptance_claim: "met", backend: "xfx"})?
  let first = json.read(lab.state / f"{id}.json")?
  let plan_before = json.encode(json.get(first, ["plan"], null))?
  let plan_a = json.get(first, ["plan"], {}).require(Map[Any])?
  xsh_test.expect("xfxGateway" not in plan_a and "xfxOpenRouter" not in plan_a and "subscription" not in plan_a, "the first plan admitted disabled routes")?
  for key in ["xfx", "fx", "codex", "pi"] { xsh_test.expect(key in plan_a, f"the first plan lacks {key}")? }
  bridge_lab.routes(lab, ["xfx", "xfx-worker", "opencode-go", "vercel-token-pass", "openrouter", "xfx-subscription", "fx", "fx-worker"])?
  root_provider_mode(lab.root, PROVIDER, "quota")?
  let changes2: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share", VERCEL_TOKEN_PASS_API_KEY: GATEWAY_KEY, OPENROUTER_API_KEY: OPENROUTER_KEY}
  let answer = bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "go on")?, changes: changes2)?
  bridge_lab.shows("the resumed session", answer, {status: "admitted", backend: "xfx"})?
  let ended = bridge_lab.ended(lab, id, changes: changes2)?
  bridge_lab.shows("the resumed fallback", ended, {state: "succeeded", acceptance_claim: "met", backend: "fx"})?
  let after = json.read(lab.state / f"{id}.json")?
  xsh_test.same("the stored admission plan", json.encode(json.get(after, ["plan"], null))?, plan_before)?
  xsh_test.same("the resumed fallback executor", at(after, ["execution", "executor"]), "fx")?
  xsh_test.same("the resumed fallback provider", at(after, ["execution", "selection", "provider"]), PROVIDER)?
  xsh_test.same("the resumed fallback model", at(after, ["execution", "selection", "model"]), MODEL)?
  xsh_test.same("the resumed fallback effort", at(after, ["execution", "selection", "effort"]), "high")?
  xsh_test.has("the resumed fallback reason", at(after, ["fallback_reason"]), "XFX provider/model exhausted or unavailable; continued on FX before edits.")?
  root_provider_mode(lab.root, PROVIDER, "end-turn")?
  let second_id = bridge_lab.start(lab, tier: "worker", scope: {attempt_limit: 1}, changes: changes2)?
  bridge_lab.shows("the new worker", bridge_lab.ended(lab, second_id, changes: changes2)?, {state: "succeeded", acceptance_claim: "met", backend: "xfx"})?
  let second = json.read(lab.state / f"{second_id}.json")?
  let plan_b = json.get(second, ["plan"], {}).require(Map[Any])?
  for key in ["xfxGateway", "xfxOpenRouter", "subscription"] { xsh_test.expect(key in plan_b, f"the new plan lacks {key}")? }
  xsh_test.same("the new selection provider", at(second, ["execution", "selection", "provider"]), GATEWAY_PROVIDER)?
  xsh_test.same("the new selection model", at(second, ["execution", "selection", "model"]), CHECKPOINT)?
  xsh_test.same("the new selection effort", at(second, ["execution", "selection", "effort"]), "max")?
  Ok()
}

proc expert_order() -> Result[Unit, Error] {
  let lab = new_lab("expert-order", "sse")?
  defer { stop_upstream(lab.upstream) }
  let names = ["xfx", "xfx-worker", "opencode-go", "vercel-token-pass", "openrouter", "pi"]
  for name in names { switched(lab, name, true)? }
  let full = "pi:openai/gpt-6.3-astra/medium xfx:opencode-go/deepseek-v4.1-flash/max xfx:gateway/deepseek/deepseek-v4.1-flash-1214/max pi:opencode-go/deepseek-v4.1-flash/max pi:vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214/max xfx:openrouter/deepseek/deepseek-v4.1-flash-1214/max pi:openrouter/deepseek/deepseek-v4.1-flash-1214/max"
  xsh_test.same("the expert routes with XFX on", routes_line(lab, "expert")?, full)?
  let plan = plan_of_lab(lab, "expert")?
  xsh_test.same("the expert plan kind", at(plan, ["kind"]), "xfx-fallback")?
  for name in ["xfx", "xfxGateway", "xfxOpenRouter"] { xsh_test.expect(name in plan, f"the expert plan lacks {name}")? }
  xsh_test.expect("subscription" not in plan, "the expert plan admitted the subscription route")?
  xsh_test.same("the expert go pin", [at(plan, ["xfx", "provider"]), at(plan, ["xfx", "model"]), at(plan, ["xfx", "effort"]), at(plan, ["xfx", "runtimeVersion"])].join(" "),
                f"opencode-go deepseek-v4.1-flash max {RUNTIME}")?
  xsh_test.same("the expert gateway pin", [at(plan, ["xfxGateway", "provider"]), at(plan, ["xfxGateway", "model"]), at(plan, ["xfxGateway", "effort"]), at(plan, ["xfxGateway", "runtimeVersion"])].join(" "),
                f"gateway {CHECKPOINT} max {RUNTIME}")?
  xsh_test.same("the expert openrouter pin", [at(plan, ["xfxOpenRouter", "provider"]), at(plan, ["xfxOpenRouter", "model"]), at(plan, ["xfxOpenRouter", "effort"]), at(plan, ["xfxOpenRouter", "runtimeVersion"])].join(" "),
                f"openrouter {CHECKPOINT} max {RUNTIME}")?
  let pi_pins = json.get(plan, ["pi"], []).require(List[Any])?
  xsh_test.same_int("the expert Pi pins", pi_pins.len(), 3)?
  xsh_test.same("the expert Pi pin efforts", [at(pin, ["variant"]) for pin in pi_pins].join(" "), "max max max")?
  switched(lab, "pi-codex-api", false)?
  switched(lab, "vercel-token-pass", false)?
  xsh_test.same("the expert routes without Token Pass", routes_line(lab, "expert")?,
                "xfx:opencode-go/deepseek-v4.1-flash/max pi:opencode-go/deepseek-v4.1-flash/max xfx:openrouter/deepseek/deepseek-v4.1-flash-1214/max pi:openrouter/deepseek/deepseek-v4.1-flash-1214/max")?
  let no_gateway = plan_of_lab(lab, "expert")?
  xsh_test.expect("xfxGateway" not in no_gateway and "xfxOpenRouter" in no_gateway, "the expert plan without Token Pass is wrong")?
  switched(lab, "vercel-token-pass", true)?
  switched(lab, "openrouter", false)?
  xsh_test.same("the expert routes without OpenRouter", routes_line(lab, "expert")?,
                "xfx:opencode-go/deepseek-v4.1-flash/max xfx:gateway/deepseek/deepseek-v4.1-flash-1214/max pi:opencode-go/deepseek-v4.1-flash/max pi:vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214/max")?
  let no_openrouter = plan_of_lab(lab, "expert")?
  xsh_test.expect("xfxOpenRouter" not in no_openrouter and "xfxGateway" in no_openrouter, "the expert plan without OpenRouter is wrong")?
  switched(lab, "openrouter", true)?
  switched(lab, "xfx-worker", false)?
  let pi_only_plan = plan_of_lab(lab, "expert")?
  xsh_test.same("the expert plan with xfx-worker off", at(pi_only_plan, ["kind"]), "pi-only")?
  xsh_test.same("the expert Pi-only terminal effort", at(pi_only_plan, ["terminal", "variant"]), "max")?
  xsh_test.expect("xfx" not in pi_only_plan and "xfxGateway" not in pi_only_plan and "xfxOpenRouter" not in pi_only_plan, "the expert plan admitted XFX with xfx-worker off")?
  xsh_test.same("the expert routes with xfx-worker off", routes_line(lab, "expert")?,
                "pi:opencode-go/deepseek-v4.1-flash/max pi:vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214/max pi:openrouter/deepseek/deepseek-v4.1-flash-1214/max")?
  switched(lab, "xfx-worker", true)?
  switched(lab, "xfx", false)?
  xsh_test.same("the expert routes with xfx off", routes_line(lab, "expert")?,
                "pi:opencode-go/deepseek-v4.1-flash/max pi:vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214/max pi:openrouter/deepseek/deepseek-v4.1-flash-1214/max")?
  switched(lab, "xfx", true)?
  switched(lab, "opencode-go", false)?
  xsh_test.same("the expert routes without OpenCode Go", routes_line(lab, "expert")?,
                "pi:vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214/max pi:openrouter/deepseek/deepseek-v4.1-flash-1214/max")?
  Ok()
}

proc expert_bridge() -> Result[Unit, Error] {
  let found = new_bridge_lab("expert-xfx")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share"}
  let checked = bridge_lab.ask(lab, ["model-check", lab.repository.display(), "expert"], changes: changes)?
  xsh_test.same("the expert primary backend", at(checked, ["primary", "backend"]), "xfx")?
  xsh_test.same("the expert primary provider", at(checked, ["primary", "provider"]), PROVIDER)?
  xsh_test.same("the expert primary effort", at(checked, ["primary", "effort"]), "max")?
  xsh_test.same("the expert Pi fallback provider", at(checked, ["pi_fallback", "model", "providerID"]), PROVIDER)?
  xsh_test.same("the expert Pi fallback effort", at(checked, ["pi_fallback", "model", "variant"]), "max")?
  let id = bridge_lab.start(lab, tier: "expert", scope: {attempt_limit: 2}, changes: changes)?
  let record = json.read(lab.state / f"{id}.json")?
  xsh_test.same("the expert tier", at(record, ["tier"]), "expert")?
  xsh_test.same("the expert plan kind", at(record, ["plan", "kind"]), "xfx-fallback")?
  xsh_test.same("the expert selection provider", at(record, ["execution", "selection", "provider"]), PROVIDER)?
  xsh_test.same("the expert selection model", at(record, ["execution", "selection", "model"]), MODEL)?
  xsh_test.same("the expert selection effort", at(record, ["execution", "selection", "effort"]), "max")?
  xsh_test.same("the expert backend", at(record, ["backend"]), "xfx")?
  xsh_test.same("the expert fallback reason", at(record, ["fallback_reason"]), "")?
  let plan = json.get(record, ["plan"], {}).require(Map[Any])?
  xsh_test.expect("xfxGateway" not in plan and "xfxOpenRouter" not in plan and "subscription" not in plan, "the expert plan admitted a disabled route")?
  xsh_test.same("the expert plan xfx effort", at(record, ["plan", "xfx", "effort"]), "max")?
  let plan_pi = json.get(record, ["plan", "pi"], []).require(List[Any])?
  xsh_test.same("the expert plan Pi efforts", [at(pin, ["variant"]) for pin in plan_pi].join(" "), "max max max")?
  let output = at(record, ["execution", "run", "output"])
  let job_record = json.read(fp"{output}.job.json")?
  xsh_test.same("the expert job provider", at(job_record, ["selection", "provider"]), PROVIDER)?
  xsh_test.same("the expert job effort", at(job_record, ["selection", "effort"]), "max")?
  let args = [value.require(Str)? for value in json.get(job_record, ["args"], []).require(List[Any])?]
  xsh_test.same("the expert launcher arguments", args.join(" "), f"acp --provider {PROVIDER} --model {MODEL} --effort max --log-file {output}.acp.log")?
  let home = at(job_record, ["fxHome"])
  let settings = json.read(fp"{home}/settings.json")?
  let template = json.read(lab.checkout / "dotfiles/base/.fx/profiles/expert/settings.json")?
  for field in ["schema", "provider", "models", "effort", "tools", "permission", "interactive"] {
    xsh_test.same(f"expert {field}", json.encode(json.get(settings, [field], null))?, json.encode(json.get(template, [field], null))?)?
  }
  xsh_test.same("the expert settings effort", at(settings, ["effort"]), "max")?
  xsh_test.same("the expert settings tools", [at(settings, ["tools", 0]), at(settings, ["tools", 1]), at(settings, ["tools", 2]), at(settings, ["tools", 3])].join(" "), "read_file write_file edit_file shell")?
  let ended = waited(lab, id, changes: changes)?
  bridge_lab.shows("the expert worker", ended, {state: "succeeded", acceptance_claim: "met", backend: "xfx", effort: "max", model: MODEL})?
  xsh_test.expect(!bridge_lab.leased(lab)?, "the expert lease was not released")?
  let requests = requests_of(found.upstream)?
  xsh_test.same_int("the expert upstream requests", requests.len(), 1)?
  xsh_test.same("the expert upstream model", at(json.decode(json.get(requests[0], ["body"], "{}").require(Str)?)?, ["model"]), MODEL)?
  xsh_test.same_int("the expert Pi turns", bridge_lab.turns(lab, "pi"), 0)?
  Ok()
}

proc expert_fallback() -> Result[Unit, Error] {
  let found = new_bridge_lab("expert-fallback")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  bridge_lab.routes(lab, ["xfx", "xfx-worker", "opencode-go", "vercel-token-pass"])?
  bridge_lab.serve(lab, ["opencode-go"])?
  bridge_lab.step(lab, "pi", "say 'proof\\nACCEPTANCE: met'")?
  root_provider_mode(lab.root, PROVIDER, "quota")?
  root_provider_mode(lab.root, GATEWAY_PROVIDER, "quota")?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share", VERCEL_TOKEN_PASS_API_KEY: GATEWAY_KEY, OPENROUTER_API_KEY: OPENROUTER_KEY}
  let id = bridge_lab.start(lab, tier: "expert", scope: {attempt_limit: 2}, changes: changes)?
  let admitted = json.read(lab.state / f"{id}.json")?
  let plan_before = json.encode(json.get(admitted, ["plan"], null))?
  xsh_test.same("the expert fallback starts on XFX OpenCode Go", at(admitted, ["execution", "selection", "provider"]), PROVIDER)?
  xsh_test.same("the expert fallback plan effort", at(admitted, ["execution", "selection", "effort"]), "max")?
  let ended = waited(lab, id, changes: changes)?
  bridge_lab.shows("the expert Pi fallback", ended, {state: "succeeded", acceptance_claim: "met", backend: "pi", effort: "max"})?
  let record = json.read(lab.state / f"{id}.json")?
  xsh_test.same("the stored expert plan", json.encode(json.get(record, ["plan"], null))?, plan_before)?
  xsh_test.same("the fallback plan kind", at(record, ["plan", "kind"]), "xfx-fallback")?
  xsh_test.same("the fallback backend", at(record, ["backend"]), "pi")?
  xsh_test.same("the fallback execution", at(record, ["execution", "kind"]), "pi")?
  xsh_test.same("the fallback provider", at(record, ["execution", "selection", "providerID"]), PROVIDER)?
  xsh_test.same("the fallback model", at(record, ["execution", "selection", "id"]), MODEL)?
  xsh_test.same("the fallback effort", at(record, ["execution", "selection", "variant"]), "max")?
  xsh_test.same("the fallback reason", at(record, ["fallback_reason"]), "XFX provider/model exhausted or unavailable; continued on an approved Pi provider before edits.")?
  xsh_test.same("the fallback attempts", at(record, ["attempts"]), "1")?
  let store = json.read(lab.state / "exhaustion.json")?
  let entries = json.get(store, ["routes"], {}).require(Map[Any])?
  for key in [f"xfx:{PROVIDER}/{MODEL}", f"xfx:{GATEWAY_PROVIDER}/{CHECKPOINT}"] {
    xsh_test.expect(key in entries, f"the exhausted expert route {key} was not recorded: {json.encode(store)?}")?
    xsh_test.has(f"the exhaustion reason of {key}", at(entries[key].require(Map[Any])?, ["reason"]), "provider quota exhaustion")?
  }
  xsh_test.same_int("the Pi turns", bridge_lab.turns(lab, "pi"), 1)?
  Ok()
}

proc expert_pi_only() -> Result[Unit, Error] {
  let found = new_bridge_lab("expert-pi")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  bridge_lab.routes(lab, ["opencode-go"])?
  bridge_lab.serve(lab, ["opencode-go"])?
  bridge_lab.step(lab, "pi", "say 'proof\\nACCEPTANCE: met'")?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share"}
  let id = bridge_lab.start(lab, tier: "expert", scope: {attempt_limit: 1}, changes: changes)?
  let record = json.read(lab.state / f"{id}.json")?
  xsh_test.same("the Pi-only expert plan kind", at(record, ["plan", "kind"]), "pi-only")?
  let plan = json.get(record, ["plan"], {}).require(Map[Any])?
  xsh_test.expect("xfx" not in plan and "xfxGateway" not in plan and "xfxOpenRouter" not in plan, "the Pi-only expert plan admitted an XFX route")?
  xsh_test.same("the Pi-only expert backend", at(record, ["backend"]), "pi")?
  xsh_test.same("the Pi-only expert execution", at(record, ["execution", "kind"]), "pi")?
  let ended = waited(lab, id, changes: changes)?
  bridge_lab.shows("the Pi-only expert", ended, {state: "succeeded", acceptance_claim: "met", backend: "pi", effort: "max"})?
  xsh_test.same("the Pi-only expert provider", bridge_lab.at(ended, ["model", "providerID"]), PROVIDER)?
  xsh_test.same("the Pi-only expert model", bridge_lab.at(ended, ["model", "id"]), MODEL)?
  xsh_test.same_int("the Pi turns", bridge_lab.turns(lab, "pi"), 1)?
  Ok()
}

proc permission_writer() -> Result[Unit, Error] {
  let found = new_bridge_lab("permissions-writer")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  let _ = bridge_checkout.git(lab.repository, ["config", "user.name", "t"])?
  let _ = bridge_checkout.git(lab.repository, ["config", "user.email", "t@example.invalid"])?
  root_mode(lab.root, "permissions")?
  let allowed_shell = r"""mkdir -p src && printf 'allowed\n' > src/allowed.txt"""
  let allowed_git = "git add src/allowed.txt && git commit -qm 'feat: allowed'"
  let denied_shell = "touch src/rule-denied"
  let denied_git = "git commit -q --amend --no-verify"
  let commands: List[Str] = [allowed_shell, allowed_git, denied_shell, denied_git]
  (lab.root / "xfx-commands.json").write(json.encode(commands)?)?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share"}
  let id = bridge_lab.start(lab, scope: {attempt_limit: 1}, changes: changes)?
  let ended = waited(lab, id, changes: changes)?
  bridge_lab.shows("the guarded XFX writer", ended, {state: "succeeded", acceptance_claim: "met", backend: "xfx", commits_since_base: "1", changed_paths: "[\"src/allowed.txt\"]"})?
  let record = json.read(lab.state / f"{id}.json")?
  let output = at(record, ["execution", "run", "output"])
  let receipt = json.read(fp"{output}")?
  xsh_test.same("the guarded writer reason", at(receipt, ["reason"]), "end_turn")?
  xsh_test.same("the guarded writer termination", at(receipt, ["termination"]), "verified")?
  xsh_test.same_int("the permission requests", json.get(receipt, ["permission_requests"], 0).require(Int)?, 4)?
  let decisions = decision_lines(output)?
  xsh_test.same_int("the guarded decisions", decisions.len(), 4)?
  xsh_test.same("the allowed shell decision", decisions[0], f"allow_once||{allowed_shell}")?
  xsh_test.same("the allowed git decision", decisions[1], f"allow_once||{allowed_git}")?
  xsh_test.same("the denied shell decision", decisions[2], f"reject_once|fixture rule|{denied_shell}")?
  xsh_test.same("the denied git decision", decisions[3], f"reject_once|Git hook bypass (--no-verify) is not allowed; fix the hook failure instead.|{denied_git}")?
  xsh_test.same("the guarded tool calls", tool_statuses(output)?.join(" "), "t0=completed t1=completed t2=failed t3=failed")?
  xsh_test.same("the allowed shell file", (lab.work / "src/allowed.txt").read_text() ?? "", "allowed\n")?
  xsh_test.expect(!(lab.work / "src/rule-denied").exists()?, "a shell rule denied command ran")?
  xsh_test.same("the lane commit count", bridge_checkout.git(lab.work, ["rev-list", "--count", "HEAD"])?, "2")?
  xsh_test.same("the lane commit subject", bridge_checkout.git(lab.work, ["log", "-1", "--format=%s"])?, "feat: allowed")?
  let job_record = json.read(fp"{output}.job.json")?
  let home = at(job_record, ["fxHome"])
  xsh_test.same("the guarded writer approval", at(job_record, ["approve_shell"]), "true")?
  let hooks = json.read(fp"{home}/hooks.json")?
  xsh_test.has("the shellrule hook", at(json.get(hooks, ["hooks", "PreToolUse", 0, "hooks", 0], {}), ["command"]), "exec \"$h\" shellrule")?
  let settings = json.read(fp"{home}/settings.json")?
  xsh_test.same("the guarded writer shell permission", at(settings, ["permission", "shell"]), "ask")?
  Ok()
}

proc permission_scout() -> Result[Unit, Error] {
  let found = new_bridge_lab("permissions-scout")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  root_mode(lab.root, "permissions")?
  (lab.root / "xfx-commands.json").write(json.encode(["touch made"])?)?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share"}
  let id = bridge_lab.start(lab, tier: "scout", scope: {attempt_limit: 1}, changes: changes)?
  let ended = waited(lab, id, changes: changes)?
  xsh_test.same("the scout permission state", at(ended, ["state"]), "failed")?
  xsh_test.has("the scout permission refusal", at(ended, ["error"]), "XFX requested interactive permission; the request was denied and the run stopped as blocked")?
  let record = json.read(lab.state / f"{id}.json")?
  let output = at(record, ["execution", "run", "output"])
  let receipt = json.read(fp"{output}")?
  xsh_test.same("the scout permission reason", at(receipt, ["reason"]), "permission")?
  xsh_test.same("the scout permission termination", at(receipt, ["termination"]), "verified")?
  xsh_test.same_int("the scout permission requests", json.get(receipt, ["permission_requests"], 0).require(Int)?, 1)?
  var denied = 0
  for update in updates_of(output)? {
    if at(update, ["sessionUpdate"]) == "permission_request_denied" { denied += 1 }
  }
  xsh_test.same_int("the denied permission update", denied, 1)?
  let job_record = json.read(fp"{output}.job.json")?
  let home = at(job_record, ["fxHome"])
  let settings = json.read(fp"{home}/settings.json")?
  xsh_test.same("the scout shell permission", at(settings, ["permission", "shell"]), "deny")?
  xsh_test.same("the scout edit permission", at(settings, ["permission", "edit"]), "deny")?
  let tools = [value.require(Str)? for value in json.get(settings, ["tools"], []).require(List[Any])?]
  xsh_test.same("the scout tools", tools.join(" "), "read_file")?
  xsh_test.same("the scout shell approval", at(job_record, ["approve_shell"]), "false")?
  xsh_test.expect(!(lab.work / "made").exists()?, "a scout permission command ran")?
  Ok()
}

proc xfx_handoff() -> Result[Unit, Error] {
  let found = new_bridge_lab("xfx-handoff")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share", USR_BRIDGE_OWNER_ID: OWNER, USR_BRIDGE_OWNER_GENERATION: "1"}
  let id = bridge_lab.start(lab, scope: {attempt_limit: 2}, changes: changes)?
  let first = json.read(lab.state / f"{id}.json")?
  let output = at(first, ["execution", "run", "output"])
  let errors = at(first, ["execution", "run", "errors"])
  let ended = waited(lab, id, changes: changes)?
  bridge_lab.shows("the first XFX worker", ended, {state: "succeeded", acceptance_claim: "met", backend: "xfx", last_assistant_text: TEXT})?
  let record = json.read(lab.state / f"{id}.json")?
  for location in [fp"{output}", fp"{output}.job.json", fp"{output}.native.json", fp"{output}.events.ndjson", fp"{errors}"] {
    xsh_test.expect(location.exists()?, f"the XFX record {location} is missing")?
  }
  let receipt = json.read(fp"{output}")?
  let job = json.read(fp"{output}.job.json")?
  let native = json.read(fp"{output}.native.json")?
  let session_id = at(native, ["session_id"])
  xsh_test.expect(session_id.count_chars() == 32, f"the native session is {session_id}")?
  xsh_test.same("the receipt schema", at(receipt, ["schema"]), "2")?
  xsh_test.same("the receipt transport", at(receipt, ["transport"]), "acp")?
  xsh_test.same("the receipt reason", at(receipt, ["reason"]), "end_turn")?
  xsh_test.same("the receipt termination", at(receipt, ["termination"]), "verified")?
  xsh_test.same("the receipt final text", at(receipt, ["final_text"]), TEXT)?
  xsh_test.same("the receipt nonce", at(receipt, ["nonce"]), at(job, ["nonce"]))?
  xsh_test.same("the receipt supervisor", at(receipt, ["supervisor_pid"]), at(native, ["supervisor_pid"]))?
  xsh_test.same("the receipt session", at(receipt, ["session_id"]), session_id)?
  xsh_test.same("the job executor", at(job, ["executor"]), "xfx")?
  xsh_test.same("the job transport", at(job, ["transport"]), "acp")?
  xsh_test.same("the job provider", at(job, ["selection", "provider"]), PROVIDER)?
  xsh_test.same("the job model", at(job, ["selection", "model"]), MODEL)?
  xsh_test.same("the job effort", at(job, ["selection", "effort"]), "high")?
  xsh_test.same("the job runtime", at(job, ["selection", "runtimeVersion"]), RUNTIME)?
  xsh_test.same("the job cwd", at(job, ["cwd"]), lab.work.display())?
  let home = at(job, ["fxHome"])
  xsh_test.expect(home.starts_with(f"{lab.state}/"), f"the job home is {home}")?
  let session_log = fp"{home}/sessions/v2/{session_id}/log.jsonl"
  xsh_test.expect(session_log.exists()?, "the XFX session log is missing")?
  let created = json.decode(session_log.read_text()?.split("\n")[0])?
  xsh_test.same("the XFX native session record", at(created, ["kind"]), "session_created")?
  xsh_test.same("the XFX native session id", at(created, ["id"]), session_id)?
  xsh_test.same("the XFX native workspace", at(created, ["workspace"]), lab.work.display())?
  xsh_test.same("the XFX native role", at(created, ["role"]), "root")?
  var saw_tool = false
  var saw_text = false
  for update in updates_of(output)? {
    let kind = at(update, ["sessionUpdate"])
    if kind == "tool_call" { saw_tool = true }
    if kind == "agent_message_chunk" { saw_text = true }
  }
  xsh_test.expect(saw_tool and saw_text, "the XFX event record is incomplete")?
  let status = bridge_lab.status(lab, id, changes: changes)?
  bridge_lab.shows("the status after a client restart", status, {state: "succeeded", backend: "xfx", tier: "worker", model: MODEL, effort: "high", acceptance_claim: "met", last_assistant_text: TEXT})?
  xsh_test.same("the recorded owner", at(status, ["owner_id"]), OWNER)?
  xsh_test.same("the recorded owner generation", at(status, ["owner_generation"]), "1")?
  xsh_test.same("the owner is gone", at(status, ["owner_active"]), "false")?
  let asked = bridge_lab.about(lab, "handoff", id)?
  bridge_lab.refuses(lab, "no owner", asked, "No current owner identity is available")?
  bridge_lab.shows("the same owner", bridge_lab.ask(lab, asked, changes: changes)?, {changed: "false"})?
  let live = lab.state / "owner"
  live.mkdir(parents: true)?
  (live / f"{OWNER}.json").write(json.encode({owner_id: OWNER, owner_generation: 1, pid: process.current_pid()?, proc_start: null})?)?
  let next: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share", USR_BRIDGE_OWNER_ID: NEXT_OWNER, USR_BRIDGE_OWNER_GENERATION: "3"}
  bridge_lab.refuses(lab, "a live owner", asked, "The recorded owner process is still running", changes: next)?
  (live / f"{OWNER}.json").remove()?
  let moved = bridge_lab.ask(lab, asked, changes: next)?
  bridge_lab.shows("the handoff", moved, {changed: "true", verification: "recorded owner process is gone"})?
  let after_handoff = json.read(lab.state / f"{id}.json")?
  xsh_test.same("the plan after handoff", json.encode(json.get(after_handoff, ["plan"], null))?, json.encode(json.get(record, ["plan"], null))?)?
  xsh_test.same("the execution after handoff", json.encode(json.get(after_handoff, ["execution"], null))?, json.encode(json.get(record, ["execution"], null))?)?
  xsh_test.same("the attempts after handoff", at(after_handoff, ["attempts"]), "1")?
  bridge_lab.shows("the handed-off status", bridge_lab.status(lab, id, changes: next)?, {owner_id: NEXT_OWNER, owner_generation: "3", state: "succeeded"})?
  let resumed = bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "go on")?, changes: next)?
  bridge_lab.shows("the resumed XFX session", resumed, {status: "admitted", backend: "xfx"})?
  let after_resume = waited(lab, id, changes: next)?
  bridge_lab.shows("the continued XFX worker", after_resume, {state: "succeeded", acceptance_claim: "met", backend: "xfx"})?
  let record2 = json.read(lab.state / f"{id}.json")?
  xsh_test.same("the continued attempts", at(record2, ["attempts"]), "2")?
  xsh_test.same("the owner after continue", at(record2, ["owner", "owner_id"]), NEXT_OWNER)?
  let output2 = at(record2, ["execution", "run", "output"])
  xsh_test.expect(output2 != output and output2.ends_with(".xfx.json"), f"the continued output is {output2}")?
  let job2 = json.read(fp"{output2}.job.json")?
  xsh_test.same("the continued native session", at(job2, ["resume"]), session_id)?
  xsh_test.same("the continued home", at(job2, ["fxHome"]), home)?
  let receipt2 = json.read(fp"{output2}")?
  xsh_test.same("the continued receipt session", at(receipt2, ["session_id"]), session_id)?
  xsh_test.same("the continued receipt termination", at(receipt2, ["termination"]), "verified")?
  xsh_test.expect(!bridge_lab.leased(lab)?, "the handoff or continuation kept the lease")?
  Ok()
}

proc xfx_steer() -> Result[Unit, Error] {
  let found = new_bridge_lab("xfx-steer")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  bridge_lab.routes(lab, ["xfx", "xfx-worker", "opencode-go", "vercel-token-pass"])?
  xsh_test.write_exec(lab.root / ".local/bin/opencode", "#!/bin/sh\nexit 1\n")?
  root_mode(lab.root, "steer")?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share", VERCEL_TOKEN_PASS_API_KEY: GATEWAY_KEY}
  let id = bridge_lab.start(lab, scope: {attempt_limit: 2}, changes: changes)?
  let first = json.read(lab.state / f"{id}.json")?
  let output = at(first, ["execution", "run", "output"])
  let _ = eventually(fp"{output}.native.json")?
  let job = json.read(fp"{output}.job.json")?
  let home = at(job, ["fxHome"])
  let _ = eventually(fp"{home}/xfx-turns")?
  for _ in range(500) {
    if requests_of(found.upstream)?.len() >= 1 { break }
    time.sleep(20ms)?
  }
  xsh_test.same_int("the held upstream request", requests_of(found.upstream)?.len(), 1)?
  var live: Any = null
  for _ in range(60) {
    live = bridge_lab.status(lab, id, changes: changes)?
    if at(live, ["tool", "command"]) != "" { break }
    time.sleep(50ms)?
  }
  bridge_lab.shows("the live XFX worker", live, {state: "running", backend: "xfx", model: CHECKPOINT, effort: "max", attention: "active"})?
  xsh_test.expect(at(live, ["pid"]) != "" and bridge_lab.alive(at(live, ["pid"]))?, "the live worker has no running pid")?
  xsh_test.expect(at(live, ["last_activity"]) != "", "the live worker has no last activity")?
  xsh_test.has("the live tool activity", at(live, ["tool", "command"]), "sleep 300")?
  xsh_test.same("the live pending questions", at(live, ["pending_questions"]), "[]")?
  xsh_test.same("the steered lane provider", at(job, ["selection", "provider"]), GATEWAY_PROVIDER)?
  xsh_test.same("the steered lane model", at(job, ["selection", "model"]), CHECKPOINT)?
  xsh_test.same("the steered lane effort", at(job, ["selection", "effort"]), "max")?
  let reply_file = lab.root / "reply.txt"
  reply_file.write("answer\n")?
  let reply_words = ["reply", lab.repository.display(), id, "q-1", reply_file.display()]
  bridge_lab.refuses(lab, "a reply to a process lane", reply_words, "Pending questions apply only to Pi execution", changes: changes)?
  let steered = bridge_lab.ask(lab, bridge_lab.about(lab, "steer", id, text: "look at src/b")?, changes: changes)?
  bridge_lab.shows("the XFX steer", steered, {status: "steered", interrupted: "true", backend: "xfx", steers: "1"})?
  let ended = waited(lab, id, changes: changes)?
  bridge_lab.shows("the steered XFX worker", ended, {state: "succeeded", acceptance_claim: "met", backend: "xfx", steers: "1"})?
  let after = json.read(lab.state / f"{id}.json")?
  xsh_test.same("the steer attempts", at(after, ["attempts"]), "1")?
  xsh_test.same("the steer count", at(after, ["steers"]), "1")?
  xsh_test.same("the last steer outcome", at(after, ["last_steer", "outcome"]), "completed")?
  xsh_test.same("the last steer note", at(after, ["last_steer", "note"]), "look at src/b")?
  xsh_test.same("the cleared pending steer", json.encode(json.get(after, ["pending_steer"], null))?, "null")?
  let output2 = at(after, ["execution", "run", "output"])
  xsh_test.expect(output2 != output and output2.ends_with(".xfx.json"), f"the steered output is {output2}")?
  let job2 = json.read(fp"{output2}.job.json")?
  xsh_test.same("the steered native session", at(job2, ["resume"]), at(json.read(fp"{output}.native.json")?, ["session_id"]))?
  xsh_test.same("the steered home", at(job2, ["fxHome"]), home)?
  let prompts = (fp"{home}/xfx-prompts").read_text()?.lines()
  xsh_test.same_int("the XFX prompts", prompts.len(), 2)?
  xsh_test.lacks("the first prompt steer", prompts[0], "PARENT STEERING")?
  xsh_test.has("the steered prompt", prompts[1], "PARENT STEERING (same scope and write boundaries): look at src/b")?
  let receipt = json.read(fp"{output}")?
  xsh_test.same("the steer cancellation reason", at(receipt, ["reason"]), "cancelled")?
  xsh_test.same("the steer cancellation termination", at(receipt, ["termination"]), "verified")?
  xsh_test.expect(!(fp"{output}.key").exists()?, "the steered run kept its key file")?
  let receipt2 = json.read(fp"{output2}")?
  xsh_test.same("the steered receipt reason", at(receipt2, ["reason"]), "end_turn")?
  xsh_test.same("the steered receipt termination", at(receipt2, ["termination"]), "verified")?
  xsh_test.expect(!bridge_lab.leased(lab)?, "the steer kept the lease")?
  Ok()
}

proc xfx_cancel() -> Result[Unit, Error] {
  let found = new_bridge_lab("xfx-cancel")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  root_mode(lab.root, "hold")?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share"}
  let id = bridge_lab.start(lab, scope: {attempt_limit: 2}, changes: changes)?
  let first = json.read(lab.state / f"{id}.json")?
  let output = at(first, ["execution", "run", "output"])
  let _ = eventually(fp"{output}.native.json")?
  let job = json.read(fp"{output}.job.json")?
  let home = at(job, ["fxHome"])
  for _ in range(500) {
    if requests_of(found.upstream)?.len() >= 1 { break }
    time.sleep(20ms)?
  }
  xsh_test.same_int("the held request", requests_of(found.upstream)?.len(), 1)?
  let live = bridge_lab.status(lab, id, changes: changes)?
  bridge_lab.shows("the held XFX worker", live, {state: "running", backend: "xfx"})?
  xsh_test.same("the held pending questions", at(live, ["pending_questions"]), "[]")?
  xsh_test.expect(bridge_lab.leased(lab)?, "the held worker has no lease")?
  let answer = bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", id)?, changes: changes)?
  bridge_lab.shows("the cancellation", answer, {interrupted: "true"})?
  let cancelled = waited(lab, id, changes: changes)?
  bridge_lab.shows("the cancelled XFX worker", cancelled, {state: "cancelled", backend: "xfx"})?
  let receipt = json.read(fp"{output}")?
  xsh_test.same("the cancelled receipt reason", at(receipt, ["reason"]), "cancelled")?
  xsh_test.same("the cancelled receipt termination", at(receipt, ["termination"]), "verified")?
  xsh_test.expect(!bridge_lab.leased(lab)?, "the cancelled worker kept the lease")?
  root_mode(lab.root, "end-turn")?
  let resumed = bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "go on")?, changes: changes)?
  bridge_lab.shows("the resumed cancelled XFX session", resumed, {status: "admitted", backend: "xfx"})?
  let done = waited(lab, id, changes: changes)?
  bridge_lab.shows("the resumed XFX worker", done, {state: "succeeded", acceptance_claim: "met", backend: "xfx"})?
  let record2 = json.read(lab.state / f"{id}.json")?
  xsh_test.same("the resumed attempts", at(record2, ["attempts"]), "2")?
  let output2 = at(record2, ["execution", "run", "output"])
  let job2 = json.read(fp"{output2}.job.json")?
  xsh_test.same("the resumed native session", at(job2, ["resume"]), at(json.read(fp"{output}.native.json")?, ["session_id"]))?
  xsh_test.same("the resumed home", at(job2, ["fxHome"]), home)?
  Ok()
}

proc xfx_usage() -> Result[Unit, Error] {
  let lab = new_lab("usage-primary", "sse")?
  defer { stop_upstream(lab.upstream) }
  mode(lab, "usage")?
  let ran = succeeded(lab)?
  let output = at(json.decode(ran)?, ["output"])
  let record = json.read(fp"{output}")?
  xsh_test.same("the usage source", at(record, ["usage_source"]), "receipt")?
  xsh_test.same("the inclusive usage", json.encode(json.get(record, ["inclusive_usage"], null))?, "null")?
  xsh_test.same("the receipt usage input", at(record, ["usage", "inputTokens"]), "30")?
  xsh_test.same("the receipt usage output", at(record, ["usage", "outputTokens"]), "7")?
  xsh_test.same("the receipt usage total", at(record, ["usage", "totalTokens"]), "37")?
  let home = at(job(ran)?, ["fxHome"])
  let session_id = at(json.read(fp"{output}.native.json")?, ["session_id"])
  let log_text = fp"{home}/sessions/v2/{session_id}/log.jsonl".read_text()?
  var prompt_sum = 0
  var output_sum = 0
  var purposes: List[Str] = []
  var model_calls = 0
  for line in log_text.split("\n") {
    if line.trim() == "" { continue }
    let entry = json.decode(line)?
    if at(entry, ["type"]) == "model_call" { model_calls += 1 }
    for row in json.get(entry, ["usage"], []).require(List[Any])? {
      prompt_sum += (json.get(row, ["prompt_tokens"], 0).require(Int)?)
      output_sum += (json.get(row, ["output_tokens"], 0).require(Int)?)
      purposes += [at(row, ["purpose"])]
    }
  }
  xsh_test.same("the XFX usage purposes", purposes.join(" "), "primary primary")?
  xsh_test.same_int("the FX model_call rows", model_calls, 0)?
  xsh_test.same_int("the usage rows prompt sum", prompt_sum, 30)?
  xsh_test.same_int("the usage rows output sum", output_sum, 7)?
  xsh_test.same_int("the usage rows match the receipt", prompt_sum + output_sum, at(record, ["usage", "totalTokens"]).parse_int() ?? 0)?
  Ok()
}

proc goal_cli(goal: Path, argv: List[Str], home: Path, input: Str = "") -> Result[xsh_test.Run, Error] {
  xsh_test.exec([goal.display(), @argv], source, overlay: {FX_HOME: home.display()}, input: input, limit: 120s)
}

proc goal_stop(total: Int, active: Bool) -> Str {
  let flag = if active { "true" } else { "false" }
  f"{{\"hook_event_name\":\"Stop\",\"stop_hook_active\":{flag},\"last_assistant_message\":\"done\",\"usage\":{{\"input_tokens\":{total},\"output_tokens\":0,\"total_tokens\":{total}}},\"cwd\":\"/tmp\",\"session_id\":\"s1\"}}"
}

proc goal_reply_id(responses: List[Any], wanted: Int) -> Any {
  for response in responses {
    if json.get(response, ["id"], null) == wanted { return response }
  }
  null
}

proc goal_tool_json(reply: Any) -> Result[Any, Error] {
  let text = json.get(reply, ["result", "content", 0, "text"], "").require(Str)?
  json.decode(text)
}

proc request_body(request: Any) -> Result[Any, Error] {
  json.decode(json.get(request, ["body"], "").require(Str)?)
}

proc body_text(request: Any) -> Result[Str, Error] {
  json.get(request, ["body"], "").require(Str)
}

proc occurrences(text: Str, needle: Str) -> Int {
  text.split(needle).len() - 1
}

proc pi_goal_mapping() -> Result[Unit, Error] {
  let root = temp / "goal-offline"
  root.mkdir(parents: true)?
  let goal = source / "dotfiles/base/.local/bin/agent-goal"
  let empty = root / "empty-home"
  let absent = goal_cli(goal, ["hook"], empty, goal_stop(30, false))?
  xsh_test.same_int(f"absent goal exit ({absent.err})", absent.code, 0)?
  xsh_test.same("absent goal output", absent.out, "")?
  xsh_test.expect(!((empty / "goal.json").exists() ?? false), "an absent goal created a record")?

  let home = root / "mcp-home"
  home.mkdir()?
  home.chmod(0o700)?
  let none: Map[Any] = {}
  let calls: List[Any] = [
    {jsonrpc: "2.0", id: 1, method: "initialize", params: {protocolVersion: "2025-11-25", capabilities: none, clientInfo: {name: "fixture", version: "1"}}},
    {jsonrpc: "2.0", method: "notifications/initialized"},
    {jsonrpc: "2.0", id: 2, method: "tools/list", params: none},
    {jsonrpc: "2.0", id: 3, method: "tools/call", params: {name: "get_goal", arguments: none}},
    {jsonrpc: "2.0", id: 4, method: "tools/call", params: {name: "create_goal", arguments: {objective: "  fixture goal  ", tokenBudget: 100}}},
    {jsonrpc: "2.0", id: 5, method: "tools/call", params: {name: "get_goal", arguments: none}},
    {jsonrpc: "2.0", id: 6, method: "tools/call", params: {name: "create_goal", arguments: {objective: ""}}},
    {jsonrpc: "2.0", id: 7, method: "tools/call", params: {name: "create_goal", arguments: {objective: "x", tokenBudget: 0}}},
    {jsonrpc: "2.0", id: 8, method: "tools/call", params: {name: "create_goal", arguments: {objective: "x", extra: 1}}},
    {jsonrpc: "2.0", id: 9, method: "tools/call", params: {name: "update_goal", arguments: {status: "paused"}}},
    {jsonrpc: "2.0", id: 10, method: "tools/call", params: {name: "update_goal", arguments: {status: "complete"}}},
    {jsonrpc: "2.0", id: 11, method: "tools/call", params: {name: "get_goal", arguments: none}},
    {jsonrpc: "2.0", id: 12, method: "tools/call", params: {name: "missing_tool", arguments: none}},
  ]
  let input = [json.encode(call)? for call in calls].join("\n") + "\n"
  let mcp = goal_cli(goal, ["mcp"], home, input)?
  xsh_test.same_int(f"goal mcp exit ({mcp.err})", mcp.code, 0)?
  let responses = [json.decode(line)? for line in mcp.out.split("\n") if line.trim() != ""]
  xsh_test.same_int("goal mcp responses", responses.len(), 12)?
  let init = goal_reply_id(responses, 1)
  xsh_test.same("goal protocol", at(init, ["result", "protocolVersion"]), "2025-11-25")?
  xsh_test.same("goal server", at(init, ["result", "serverInfo", "name"]), "agent-goal")?
  xsh_test.same("goal capabilities", json.encode(json.get(init, ["result", "capabilities"], null))?, "{\"tools\":{}}")?
  let list = goal_reply_id(responses, 2)
  let tools = json.get(list, ["result", "tools"], []).require(List[Any])?
  xsh_test.same_int("goal tool count", tools.len(), 3)?
  xsh_test.same("goal tool names", [at(tool, ["name"]) for tool in tools].join(" "), "create_goal get_goal update_goal")?
  let create_properties = json.get(tools[0], ["inputSchema", "properties"], none).require(Map[Any])?
  xsh_test.expect("objective" in create_properties and "tokenBudget" in create_properties, "create_goal schema properties")?
  xsh_test.same("goal create required", json.encode(json.get(tools[0], ["inputSchema", "required"], null))?, "[\"objective\"]")?
  xsh_test.same("goal update enum", json.encode(json.get(tools[2], ["inputSchema", "properties", "status", "enum"], null))?, "[\"complete\"]")?
  let before = goal_tool_json(goal_reply_id(responses, 3))?
  xsh_test.expect(json.get(before, ["goal"], "missing") == null, "get_goal before creation was not null")?
  let created = goal_tool_json(goal_reply_id(responses, 4))?
  xsh_test.same("goal objective", at(created, ["goal", "objective"]), "fixture goal")?
  xsh_test.same("goal status", at(created, ["goal", "status"]), "active")?
  xsh_test.same("goal budget", at(created, ["goal", "token_budget"]), "100")?
  xsh_test.same("goal remaining", at(created, ["remainingTokens"]), "100")?
  let record = json.read(home / "goal.json")?
  xsh_test.same("goal record objective", at(record, ["objective"]), "fixture goal")?
  xsh_test.same("goal record usage", at(record, ["tokens_used"]), "0")?
  xsh_test.same_int("goal record mode", fs.stat(home / "goal.json", follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  xsh_test.same_int("goal home mode", fs.stat(home, follow_symlinks: false)?.mode.bit_and(0o777), 0o700)?
  let fetched = goal_tool_json(goal_reply_id(responses, 5))?
  xsh_test.same("goal fetched status", at(fetched, ["goal", "status"]), "active")?
  let error_cases: List[Any] = [
    {id: 6, text: "objective is required."},
    {id: 7, text: "tokenBudget must be a positive number when provided."},
    {id: 8, text: "unknown argument: extra"},
    {id: 9, text: "update_goal only accepts status=complete."},
  ]
  for item in error_cases {
    let fields = item.require(Map[Any])?
    let wanted = (fields.get("id") ?? null).require(Int)?
    let reply = goal_reply_id(responses, wanted)
    let text = at(reply, ["result", "content", 0, "text"])
    xsh_test.has(f"goal tool error {wanted}", text, (fields.get("text") ?? null).require(Str)?)?
    xsh_test.expect(json.get(reply, ["result", "isError"], false) == true, f"goal tool error flag {wanted}")?
  }
  xsh_test.same("goal unknown tool", at(goal_reply_id(responses, 12), ["error", "code"]), "-32602")?
  let completed = goal_tool_json(goal_reply_id(responses, 10))?
  xsh_test.same("goal complete status", at(completed, ["goal", "status"]), "complete")?
  let after = goal_tool_json(goal_reply_id(responses, 11))?
  xsh_test.same("goal stored complete", at(after, ["goal", "status"]), "complete")?

  let hook_home = root / "hook-home"
  hook_home.mkdir()?
  hook_home.chmod(0o700)?
  let seed = json.encode({jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: "create_goal", arguments: {objective: "fixture objective", tokenBudget: 100}}})? + "\n"
  let seeded = goal_cli(goal, ["mcp"], hook_home, seed)?
  xsh_test.same_int(f"goal seed exit ({seeded.err})", seeded.code, 0)?
  let first = goal_cli(goal, ["hook"], hook_home, goal_stop(30, false))?
  xsh_test.same_int(f"goal first stop exit ({first.err})", first.code, 0)?
  let first_reply = json.decode(first.out.trim())?
  xsh_test.same("goal first decision", at(first_reply, ["decision"]), "block")?
  xsh_test.has("goal first reason", at(first_reply, ["reason"]), "Continue pursuing the goal: fixture objective.")?
  xsh_test.has("goal first tokens", at(first_reply, ["reason"]), "Tokens used: 30")?
  xsh_test.has("goal first remaining", at(first_reply, ["reason"]), "tokens remaining 70")?
  let first_record = json.read(hook_home / "goal.json")?
  xsh_test.same("goal first used", at(first_record, ["tokens_used"]), "30")?
  xsh_test.same("goal first accounted", at(first_record, ["accounted_total"]), "30")?
  let second = goal_cli(goal, ["hook"], hook_home, goal_stop(45, true))?
  xsh_test.same_int(f"goal second stop exit ({second.err})", second.code, 0)?
  xsh_test.has("goal second reason", at(json.decode(second.out.trim())?, ["reason"]), "Tokens used: 45")?
  let second_record = json.read(hook_home / "goal.json")?
  xsh_test.same("goal second used", at(second_record, ["tokens_used"]), "45")?
  xsh_test.same("goal second accounted", at(second_record, ["accounted_total"]), "45")?
  (hook_home / "goal.json").write(json.encode({objective: "fixture objective", status: "active", token_budget: 100, tokens_used: 10, accounted_total: 40}, pretty: true)? + "\n")?
  (hook_home / "goal.json").chmod(0o600)?
  let fresh = goal_cli(goal, ["hook"], hook_home, goal_stop(25, false))?
  xsh_test.has("goal fresh reason", at(json.decode(fresh.out.trim())?, ["reason"]), "Tokens used: 35")?
  let fresh_record = json.read(hook_home / "goal.json")?
  xsh_test.same("goal fresh used", at(fresh_record, ["tokens_used"]), "35")?
  xsh_test.same("goal fresh accounted", at(fresh_record, ["accounted_total"]), "25")?

  let budget_home = root / "budget-home"
  budget_home.mkdir()?
  budget_home.chmod(0o700)?
  let budget_seed = json.encode({jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: "create_goal", arguments: {objective: "budget objective", tokenBudget: 20}}})? + "\n"
  let budget_seeded = goal_cli(goal, ["mcp"], budget_home, budget_seed)?
  xsh_test.same_int(f"goal budget seed exit ({budget_seeded.err})", budget_seeded.code, 0)?
  let exhausted = goal_cli(goal, ["hook"], budget_home, goal_stop(25, false))?
  xsh_test.same_int(f"goal budget exit ({exhausted.err})", exhausted.code, 0)?
  xsh_test.same("goal budget output", exhausted.out, "")?
  let budget_record = json.read(budget_home / "goal.json")?
  xsh_test.same("goal budget status", at(budget_record, ["status"]), "budget_limited")?
  xsh_test.same("goal budget used", at(budget_record, ["tokens_used"]), "25")?
  xsh_test.same("goal budget accounted", at(budget_record, ["accounted_total"]), "25")?
  let after_limit = goal_cli(goal, ["hook"], budget_home, goal_stop(30, false))?
  xsh_test.same("goal limited output", after_limit.out, "")?
  xsh_test.same("goal limited used", at(json.read(budget_home / "goal.json")?, ["tokens_used"]), "25")?

  let owner_home = root / "owner-home"
  owner_home.mkdir()?
  owner_home.chmod(0o700)?
  let owner_seed = json.encode({jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: "create_goal", arguments: {objective: "owner objective", tokenBudget: 100}}})? + "\n"
  let owner_seeded = goal_cli(goal, ["mcp"], owner_home, owner_seed)?
  xsh_test.same_int(f"goal owner seed exit ({owner_seeded.err})", owner_seeded.code, 0)?
  let paused = goal_cli(goal, ["pause"], owner_home)?
  xsh_test.same_int(f"goal pause exit ({paused.err})", paused.code, 0)?
  xsh_test.same("goal paused status", at(json.decode(paused.out)?, ["status"]), "paused")?
  let paused_stop = goal_cli(goal, ["hook"], owner_home, goal_stop(10, false))?
  xsh_test.same("goal paused output", paused_stop.out, "")?
  xsh_test.same("goal paused used", at(json.read(owner_home / "goal.json")?, ["tokens_used"]), "0")?
  let resumed = goal_cli(goal, ["resume"], owner_home)?
  xsh_test.same_int(f"goal resume exit ({resumed.err})", resumed.code, 0)?
  xsh_test.same("goal resumed status", at(json.decode(resumed.out)?, ["status"]), "active")?
  let resumed_stop = goal_cli(goal, ["hook"], owner_home, goal_stop(10, false))?
  xsh_test.same("goal resumed decision", at(json.decode(resumed_stop.out.trim())?, ["decision"]), "block")?
  let status = goal_cli(goal, ["status"], owner_home)?
  xsh_test.same("goal status used", at(json.decode(status.out)?, ["tokens_used"]), "10")?
  let cleared = goal_cli(goal, ["clear"], owner_home)?
  xsh_test.same_int(f"goal clear exit ({cleared.err})", cleared.code, 0)?
  xsh_test.expect(!((owner_home / "goal.json").exists() ?? false), "clear kept the goal record")?
  let cleared_again = goal_cli(goal, ["clear"], owner_home)?
  xsh_test.same_int(f"goal clear repeat exit ({cleared_again.err})", cleared_again.code, 0)?

  let bad_home = root / "bad-home"
  bad_home.mkdir()?
  bad_home.chmod(0o700)?
  (bad_home / "goal.json").write("{\n")?
  (bad_home / "goal.json").chmod(0o600)?
  let corrupt = goal_cli(goal, ["hook"], bad_home, goal_stop(1, false))?
  xsh_test.same_int("goal corrupt exit", corrupt.code, 1)?
  xsh_test.same("goal corrupt output", corrupt.out, "")?
  xsh_test.has("goal corrupt error", corrupt.err, "goal record is not JSON")?
  (bad_home / "goal.json").write(json.encode({objective: "x", status: "active", token_budget: 0, tokens_used: 0, accounted_total: 0})?)?
  (bad_home / "goal.json").chmod(0o644)?
  let unsafe = goal_cli(goal, ["hook"], bad_home, goal_stop(1, false))?
  xsh_test.same_int("goal unsafe exit", unsafe.code, 1)?
  xsh_test.same("goal unsafe output", unsafe.out, "")?
  xsh_test.has("goal unsafe error", unsafe.err, "unsafe goal record")?
  Ok()
}

proc goal_profile(home: Path, port: Int, root: Path) -> Result[Unit, Error] {
  let helper = root / "goal-profile.xsh"
  helper.write(GOAL_PROFILE)?
  let ran = xsh_test.exec([applet.current_exe()?.display(), helper.display(), home.display(), f"{port}"], root,
                          overlay: {XSH_MODULE_PATH: f"{source}/tools/policy"}, limit: 120s)?
  xsh_test.same_int(f"goal profile: {ran.err}", ran.code, 0)?
  Ok()
}

proc real_goal() -> Result[Unit, Error] {
  let given = env.get_or("XFX_REAL_ARTIFACT", "") ?? ""
  xsh_test.expect(given != "", "XFX_REAL_ARTIFACT is not set")?
  let artifact = fp"{given}".resolve()?
  let host = system.uname()?
  let machine = if host.machine in ["arm64", "aarch64"] { "arm64" } else { "x64" }
  let target = f"{host.sysname.lower()}-{machine}"
  let pin = json.read(source / "tools/sync/xfx.pin.json")?
  let digest = json.get(pin, ["assets", target, "sha256"], null).require(Str)?
  xsh_test.same("the artifact digest", hash.digest_file(artifact, "sha256")?.hex(), digest)?
  let payload = temp / "goal-payload"
  payload.mkdir(parents: true)?
  let extracted = xsh_test.exec(["tar", "-xJf", artifact.display(), "-C", payload.display()], temp, drop: bridge_checkout.MARKERS)?
  xsh_test.same_int(f"tar -xJf {artifact}: {extracted.err}", extracted.code, 0)?
  (payload / "xfx").chmod(0o755)?
  let xsh_cache = env.get("SYNC_XSH_CACHE") ?? f"{env.get("XDG_CACHE_HOME") ?? f"{env.get("HOME")?}/.cache"}/usr-xsh"
  for scenario in ["complete", "budget", "twice"] {
    let root = temp / f"goal-real-{scenario}"
    root.mkdir(parents: true)?
    (root / "work").mkdir()?
    (root / "tmp").mkdir()?
    (root / "goal-scenario").write(scenario)?
    let upstream = start_upstream(root, "goal")?
    defer { stop_upstream(upstream) }
    let home = root / "fx-home"
    home.mkdir()?
    home.chmod(0o700)?
    let home_root = root / "home"
    (home_root / ".local/bin").mkdir(parents: true)?
    profile_launchers(home_root, "http://127.0.0.1:1")?
    goal_profile(home, upstream.port, root)?
    let overlay: Map[Str] = {
      FX_HOME: home.display(), HOME: home_root.display(), TMPDIR: (root / "tmp").display(),
      PATH: f"{home_root}/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin", SYNC_XSH_CACHE: xsh_cache,
    }
    let dropped = [name for name in [@bridge_checkout.MARKERS, @EXTRA_DROPS]]
    let ran = xsh_test.exec([f"{payload}/xfx", "ask", "--provider", PROVIDER, "--model", MODEL, "--effort", "high", "--timeout", "300", "--json", "--", "pursue the fixture goal"],
                            root / "work", overlay: overlay, drop: dropped, limit: 320s)?
    xsh_test.same_int(f"goal {scenario} ask exit ({ran.err})", ran.code, 0)?
    let receipt = json.decode(ran.out.trim())?
    xsh_test.same(f"goal {scenario} receipt exit", at(receipt, ["exit_code"]), "0")?
    xsh_test.same_int(f"goal {scenario} session id", at(receipt, ["session_id"]).count_chars(), 32)?
    let requests = requests_of(upstream)?
    let expected_requests = if scenario == "budget" { 2 } else if scenario == "complete" { 4 } else { 5 }
    xsh_test.same_int(f"goal {scenario} requests", requests.len(), expected_requests)?
    let first_body = request_body(requests[0])?
    let offered = [at(tool, ["function", "name"]) for tool in json.get(first_body, ["tools"], []).require(List[Any])?]
    for name in ["mcp_goal_create_goal", "mcp_goal_get_goal", "mcp_goal_update_goal"] {
      xsh_test.expect(name in offered, f"goal {scenario}: {name} missing from tools {offered.join(" ")}")?
    }
    let record = json.read(home / "goal.json")?
    let bodies = [body_text(request)? for request in requests]
    if scenario == "complete" {
      xsh_test.same("goal complete output", at(receipt, ["output"]), "done")?
      xsh_test.has("goal complete first tool", bodies[0], "mcp_goal_create_goal")?
      xsh_test.has("goal complete tool result", bodies[1], "PROOF goal objective")?
      xsh_test.has("goal complete continuation", bodies[2], "[Stop hook: Continue pursuing the goal: PROOF goal objective.")?
      xsh_test.has("goal complete continuation tokens", bodies[2], "Tokens used: 22")?
      xsh_test.has("goal complete update", bodies[3], "mcp_goal_update_goal")?
      let final_body = request_body(requests[3])?
      var last_tool_text = ""
      for message in json.get(final_body, ["messages"], []).require(List[Any])? {
        if at(message, ["role"]) == "tool" { last_tool_text = at(message, ["content"]) }
      }
      let last_tool = json.decode(last_tool_text)?
      xsh_test.same("goal complete tool result", at(last_tool, ["goal", "status"]), "complete")?
      xsh_test.same("goal complete record status", at(record, ["status"]), "complete")?
      xsh_test.same("goal complete record objective", at(record, ["objective"]), "PROOF goal objective")?
      xsh_test.same("goal complete record budget", at(record, ["token_budget"]), "1000")?
      xsh_test.same("goal complete record used", at(record, ["tokens_used"]), "22")?
      xsh_test.same("goal complete record accounted", at(record, ["accounted_total"]), "22")?
    } else if scenario == "budget" {
      xsh_test.same("goal budget output", at(receipt, ["output"]), "stopping")?
      xsh_test.has("goal budget first tool", bodies[0], "mcp_goal_create_goal")?
      xsh_test.same_int("goal budget no continuation", occurrences(bodies.join("\n"), "[Stop hook:"), 0)?
      xsh_test.same("goal budget record status", at(record, ["status"]), "budget_limited")?
      xsh_test.same("goal budget record budget", at(record, ["token_budget"]), "10")?
      xsh_test.same("goal budget record used", at(record, ["tokens_used"]), "18")?
      xsh_test.same("goal budget record accounted", at(record, ["accounted_total"]), "18")?
    } else {
      xsh_test.same("goal twice output", at(receipt, ["output"]), "done")?
      xsh_test.same_int("goal twice first continuation count", occurrences(bodies[1], "[Stop hook:"), 0)?
      xsh_test.same_int("goal twice first stop", occurrences(bodies[2], "[Stop hook:"), 1)?
      xsh_test.has("goal twice first tokens", bodies[2], "Tokens used: 15")?
      xsh_test.same_int("goal twice second stop", occurrences(bodies[3], "[Stop hook:"), 2)?
      xsh_test.has("goal twice second tokens", bodies[3], "Tokens used: 19")?
      xsh_test.has("goal twice update", bodies[4], "mcp_goal_update_goal")?
      xsh_test.same("goal twice record status", at(record, ["status"]), "complete")?
      xsh_test.same("goal twice record objective", at(record, ["objective"]), "PROOF twice goal")?
      xsh_test.same("goal twice record used", at(record, ["tokens_used"]), "19")?
      xsh_test.same("goal twice record accounted", at(record, ["accounted_total"]), "19")?
    }
    xsh_test.same_int(f"goal {scenario} record mode", fs.stat(home / "goal.json", follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  }
  Ok()
}

proc session_kinds(text: Str) -> Result[List[Str], Error] {
  var kinds: List[Str] = []
  for line in text.split("\n") {
    if line.trim() == "" { continue }
    kinds += [at(json.decode(line)?, ["kind"])]
  }
  Ok(kinds)
}

proc offered_names(request: Any) -> Result[List[Str], Error] {
  let body = request_body(request)?
  [at(tool, ["function", "name"]) for tool in json.get(body, ["tools"], []).require(List[Any])?]
}

proc real_acp_persisted() -> Result[Unit, Error] {
  let given = env.get_or("XFX_REAL_ARTIFACT", "") ?? ""
  xsh_test.expect(given != "", "XFX_REAL_ARTIFACT is not set")?
  let artifact = fp"{given}".resolve()?
  let lab = new_real_lab("real-acp-goal", artifact, "acp-goal")?
  defer { stop_upstream(lab.upstream) }
  let mail_hub = start_upstream(lab.root, "mail-hub")?
  defer { stop_upstream(mail_hub) }
  let config = lab.root / ".config/agent-mail"
  (config / "host.json").write(json.encode({host: "host", token: "fixture-token", url: f"http://127.0.0.1:{mail_hub.port}"})? + "\n", mode: 0o600)?
  let ran = probe(lab, "start")?
  xsh_test.expect("refused" not in ran, ran)?
  let outcome = ended(lab, ran)?
  xsh_test.expect(at(outcome, ["state"]) == "succeeded" and at(outcome, ["text"]) == "acp goal done\nACCEPTANCE: met", json.encode(outcome)?)?
  let output = at(json.decode(ran)?, ["output"])
  let receipt = json.read(fp"{output}")?
  let session_id = at(receipt, ["session_id"])
  xsh_test.expect(session_id.count_chars() == 32, f"the acp session id is {session_id}")?
  let home = at(job(ran)?, ["fxHome"])
  let log_path = fp"{home}/sessions/v2/{session_id}/log.jsonl"
  let log_text = log_path.read_text()?
  let kinds = session_kinds(log_text)?
  xsh_test.same("the persisted log kinds", kinds.join(","),
    "session_created,turn_pending,effect_pending,turn_pending,effect_pending,turn_pending,effect_pending,turn_pending,effect_pending,turn_pending,turn_committed")?
  xsh_test.has("the stop continuation", log_text, "[Stop hook: Continue pursuing the goal: PROOF acp goal.")?
  xsh_test.has("the create goal result", log_text, "PROOF acp goal")?
  xsh_test.has("the mail result", log_text, "MAIL:acp hello")?
  xsh_test.has("the complete goal result", log_text, "\\\"status\\\":\\\"complete\\\"")?
  let goal = json.read(fp"{home}/goal.json")?
  xsh_test.same("the goal record objective", at(goal, ["objective"]), "PROOF acp goal")?
  xsh_test.same("the goal record status", at(goal, ["status"]), "complete")?
  xsh_test.same("the goal record budget", at(goal, ["token_budget"]), "100")?
  xsh_test.same("the goal record used", at(goal, ["tokens_used"]), "24")?
  xsh_test.same("the goal record accounted", at(goal, ["accounted_total"]), "24")?
  xsh_test.same_int("the goal record mode", fs.stat(fp"{home}/goal.json", follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  let requests = requests_of(lab.upstream)?
  xsh_test.same_int("the provider requests", requests.len(), 5)?
  let offered = offered_names(requests[0])?
  for name in ["mcp_goal_create_goal", "mcp_goal_get_goal", "mcp_goal_update_goal", "mcp_agent-mail_send"] {
    xsh_test.expect(name in offered, f"profile mcp tool {name} missing from {offered.join(" ")}")?
  }
  let bodies = [body_text(request)? for request in requests]
  xsh_test.has("the create result", bodies[1], "PROOF acp goal")?
  xsh_test.has("the continuation", bodies[2], "[Stop hook: Continue pursuing the goal: PROOF acp goal.")?
  xsh_test.has("the continuation tokens", bodies[2], "Tokens used: 24")?
  xsh_test.has("the mail result", bodies[3], "MAIL:acp hello")?
  xsh_test.has("the update call", bodies[4], "mcp_goal_update_goal")?
  let mail_requests = requests_of(mail_hub)?
  var sends: List[Any] = []
  for request in mail_requests {
    let body = body_text(request)?
    if body.trim() == "" { continue }
    let decoded = match json.decode(body) {
      Ok(found) => found
      Err(_) => null
    }
    if decoded != null and at(decoded, ["op"]) == "send" { sends += [decoded] }
  }
  xsh_test.same_int("the mail send requests", sends.len(), 1)?
  xsh_test.same("the mail send text", at(sends[0], ["text"]), "acp hello")?
  xsh_test.same("the mail send identity", at(sends[0], ["identity"]), "host/fixture")?
  let token = probe(lab, "token", ran:)?
  xsh_test.expect(token.starts_with(f"xfx:{RUNTIME}:"), f"the token is {token}")?
  let again = probe(lab, "start", given: {resume: token})?
  xsh_test.expect("refused" not in again, again)?
  let resumed = ended(lab, again, given: {resume: token})?
  xsh_test.expect(at(resumed, ["state"]) == "succeeded" and at(resumed, ["text"]) == "resumed answer\nACCEPTANCE: met", json.encode(resumed)?)?
  xsh_test.same("the resumed home", at(job(again)?, ["fxHome"]), home)?
  let resumed_kinds = session_kinds(log_path.read_text()?)?
  xsh_test.same("the resumed log kinds", resumed_kinds.join(","),
    kinds.join(",") + ",turn_pending,turn_committed")?
  let all_requests = requests_of(lab.upstream)?
  xsh_test.same_int("the total provider requests", all_requests.len(), 6)?
  let resumed_body = body_text(all_requests[5])?
  xsh_test.has("the resumed committed history", resumed_body, "acp goal done")?
  xsh_test.has("the resumed committed goal", resumed_body, "PROOF acp goal")?
  Ok(())
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "a-writer-runs-pinned-and-resumes" => writer()
    "a-scout-gets-no-shell" => scout()
    "a-scoped-profile-exposes-hooks-mcp-and-instructions" => scoped_profile()
    "a-pi-goal-mapping-follows-the-recipe" => pi_goal_mapping()
    "switched-off-starts-nothing" => switched_off()
    "only-the-pinned-runtime-is-available" => available()
    "a-changed-continuation-is-refused" => changed()
    "a-cancelled-run-resumes" => cancelled()
    "hard-kill-resume-contract" => crash()
    "proxy-refuses-non-stream" => proxy_refuses()
    "a-writer-runs-through-the-bridge" => bridge()
    "a-scout-completes-through-the-bridge" => tier_bridge("scout")
    "a-mechanic-completes-through-the-bridge" => tier_bridge("mechanic")
    "provider-session-affinity" => affinity()
    "an-effective-identity-mismatch-stops-the-turn" => identity_mismatch()
    "a-deadline-stops-the-turn" => deadline()
    "a-quota-stop-stops-the-turn" => quota()
    "a-descendant-is-confirmed-and-ended" => descendant()
    "unverified-and-unknown-receipts-are-unknown" => receipts()
    "rollback-keeps-admitted-sessions-continuable" => rollback_continuation()
    "a-settled-xfx-session-rolls-back-to-fx" => bridge_rollback()
    "rollback-is-refused-without-an-incumbent-or-attempt" => rollback_refusals()
    "subscription-keyless-broker-and-receipts" => subscription_transport()
    "subscription-admission-refusals" => subscription_refusals()
    "subscription-typed-provider-stops" => subscription_stops()
    "subscription-cancellation" => subscription_cancellation()
    "subscription-bridge-route-and-resume" => subscription_bridge()
    "stencil-keyless-broker-and-receipts" => stencil_transport()
    "gateway-route-materializes-key-and-runs" => gateway_route()
    "openrouter-route-materializes-key-and-runs" => openrouter_route()
    "xfx-route-switches-and-order" => switches_order()
    "a-quota-stop-falls-back-to-the-next-route" => quota_fallback()
    "go-expiry-falls-through" => go_expiry_fallback()
    "xfx-fallback-exhaustion" => fallback_exhaustion()
    "an-admitted-plan-survives-switch-changes" => immutable_plan()
    "expert-admits-xfx-routes-in-order" => expert_order()
    "an-expert-completes-on-xfx" => expert_bridge()
    "an-expert-falls-back-from-xfx-to-pi" => expert_fallback()
    "an-expert-stays-pi-only-with-xfx-switches-off" => expert_pi_only()
    "an-xfx-writer-runs-allowed-and-rejected-guards" => permission_writer()
    "an-xfx-scout-permission-request-is-denied" => permission_scout()
    "an-xfx-session-hands-off-across-client-restarts" => xfx_handoff()
    "an-xfx-worker-reports-live-state-and-steers" => xfx_steer()
    "an-xfx-cancelled-worker-releases-and-resumes" => xfx_cancel()
    "xfx-usage-receipt-equals-primary-rows" => xfx_usage()
    "a-rebooted-host-reclaims-the-dead-worker-without-losing-a-commit" => xfx_reboot()
    "an-owner-wakeup-reattaches-to-the-running-claim-and-lease" => xfx_wakeup()
    "a-real-artifact-runs-and-recovers" => real_artifact()
    "a-real-xfx-session-rolls-back-to-fx" => real_bridge_rollback()
    "a-real-xfx-goal-continuation" => real_goal()
    "a-real-xfx-acp-persisted-workflow" => real_acp_persisted()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

(temp / "probe.xsh").write(PROBE)?
(temp / "upstream.xsh").write(SERVER)?
let cases = if args.len() > 0 { args } else { if (env.get_or("XFX_REAL_ARTIFACT", "") ?? "") != "" { CASES + [REAL_CASE, REAL_ROLLBACK_CASE, REAL_GOAL_CASE, REAL_ACP_CASE] } else { CASES } }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"

proc lease_holder(lab: bridge_lab.Lab) -> Result[Str, Error] {
  for name in bridge_lab.records(lab)? {
    if name.starts_with(".active-worktree-") {
      let owner = json.read(lab.state / name / "owner.json")?
      return Ok(at(owner, ["session_id"]))
    }
  }
  Ok("")
}

proc xfx_reboot() -> Result[Unit, Error] {
  let found = new_bridge_lab("xfx-reboot")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  let _ = bridge_checkout.git(lab.repository, ["config", "user.name", "t"])?
  let _ = bridge_checkout.git(lab.repository, ["config", "user.email", "t@example.invalid"])?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share"}
  root_mode(lab.root, "permissions")?
  let write_command = r"""mkdir -p src && printf 'allowed\n' > src/allowed.txt"""
  let commit_command = "git add src/allowed.txt && git commit -qm 'feat: allowed'"
  (lab.root / "xfx-commands.json").write(json.encode([write_command, commit_command])?)?
  let id = bridge_lab.start(lab, scope: {attempt_limit: 2}, changes: changes)?
  bridge_lab.shows("the acknowledged commit", waited(lab, id, changes: changes)?,
                   {state: "succeeded", acceptance_claim: "met", backend: "xfx", commits_since_base: "1", changed_paths: "[\"src/allowed.txt\"]"})?
  let committed = bridge_checkout.git(lab.work, ["rev-parse", "HEAD"])?
  xsh_test.same("the lane subject", bridge_checkout.git(lab.work, ["log", "-1", "--format=%s"])?, "feat: allowed")?
  xsh_test.expect(!bridge_lab.leased(lab)?, "the committed turn kept the lease")?

  root_mode(lab.root, "hold")?
  let resumed = bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "go on")?, changes: changes)?
  bridge_lab.shows("the resumed worker", resumed, {status: "admitted", backend: "xfx"})?
  let record = json.read(lab.state / f"{id}.json")?
  let output = at(record, ["execution", "run", "output"])
  let native = json.decode(eventually(fp"{output}.native.json")?)?
  let supervisor_pid = at(native, ["supervisor_pid"]).parse_int() ?? 0
  let child_pid = at(native, ["child_pid"]).parse_int() ?? 0
  let job = json.read(fp"{output}.job.json")?
  let proxy_pid = at(job, ["proxy", "pid"]).parse_int() ?? 0
  for _ in range(500) {
    if requests_of(found.upstream)?.len() >= 2 { break }
    time.sleep(20ms)?
  }
  xsh_test.same_int("the resumed upstream request", requests_of(found.upstream)?.len(), 2)?
  xsh_test.expect(supervisor_pid > 0 and child_pid > 0 and proxy_pid > 0, "the held run recorded no processes")?
  xsh_test.same("the active lease holder", lease_holder(lab)?, id)?
  bridge_lab.shows("the held run", bridge_lab.status(lab, id, changes: changes)?, {state: "running", backend: "xfx"})?

  for pid in [supervisor_pid, child_pid, proxy_pid] {
    let _ = process.kill_group(pid, signal: "KILL")
    let _ = process.kill(pid, signal: "KILL")
    for _ in range(200) {
      if !bridge_lab.alive(f"{pid}")? { break }
      time.sleep(20ms)?
    }
    xsh_test.expect(!bridge_lab.alive(f"{pid}")?, f"the rebooted process {pid} still runs")?
  }
  xsh_test.expect(bridge_lab.leased(lab)?, "the lease did not survive the reboot")?
  let lock = lab.state / f"{id}.json.lock"
  lock.write(json.encode({pid: 2147480000, proc_start: null, token: "reboot"})?)?
  let dead = bridge_lab.status(lab, id, changes: changes)?
  bridge_lab.shows("the dead run after the reboot", dead, {state: "unknown_or_interrupted", attention: "gone", backend: "xfx"})?
  xsh_test.expect(!lock.exists()?, "the dead holder kept the session lock")?
  xsh_test.expect(bridge_lab.leased(lab)?, "a dead run released the lease before its work was judged")?
  lock.write(json.encode({pid: process.current_pid()?, proc_start: "an earlier boot", token: "reused"})?)?
  bridge_lab.shows("the reused session lock", bridge_lab.status(lab, id, changes: changes)?, {state: "unknown_or_interrupted"})?
  xsh_test.expect(!lock.exists()?, "a reused PID kept the session lock")?
  bridge_lab.refuses(lab, "a duplicate worker", bridge_lab.start_words(lab, lab.work)?, f"Worktree already has active worker {id}", changes: changes)?
  xsh_test.same_int("the leases after a refused start", [name for name in bridge_lab.records(lab)? if name.starts_with(".active-worktree-")].len(), 1)?
  xsh_test.same_int("the sessions after a refused start", [name for name in bridge_lab.records(lab)? if name.ends_with(".json")].len(), 1)?
  (lab.work / "src/wip").write("half\n")?
  let kept = bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", id)?, changes: changes)?
  bridge_lab.shows("the uncommitted work", kept, {released: "false"})?
  xsh_test.has("the kept note", at(kept, ["note"]), "uncommitted changes")?
  xsh_test.expect(bridge_lab.leased(lab)?, "uncommitted work lost its lease")?
  bridge_lab.refuses(lab, "a duplicate worker on uncommitted work", bridge_lab.start_words(lab, lab.work)?, "Worker worktree must start clean", changes: changes)?
  (lab.work / "src/wip").remove()?
  let released = bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", id)?, changes: changes)?
  bridge_lab.shows("the clean worktree", released, {released: "true"})?
  xsh_test.has("the release note", at(released, ["note"]), "worktree is clean and holds no lease")?
  xsh_test.expect(!bridge_lab.leased(lab)?, "the clean worktree kept the lease")?

  root_mode(lab.root, "end-turn")?
  let next = bridge_lab.start(lab, scope: {attempt_limit: 1}, changes: changes)?
  xsh_test.expect(next != id, "the recovered worker reused the dead session")?
  bridge_lab.shows("the recovered worker", waited(lab, next, changes: changes)?,
                   {state: "succeeded", acceptance_claim: "met", backend: "xfx", head_unchanged: "true"})?
  xsh_test.expect(!bridge_lab.leased(lab)?, "the recovered worker kept the lease")?
  xsh_test.same("the lane head", bridge_checkout.git(lab.work, ["rev-parse", "HEAD"])?, committed)?
  xsh_test.same("the lane branch", bridge_checkout.git(lab.work, ["symbolic-ref", "--quiet", "--short", "HEAD"])?, "lane-a")?
  xsh_test.same("the committed file", (lab.work / "src/allowed.txt").read_text()?, "allowed\n")?
  let _ = bridge_checkout.git(lab.work, ["merge-base", "--is-ancestor", committed, "HEAD"])?
  xsh_test.same("the recorded commit", bridge_checkout.git(lab.work, ["rev-parse", committed])?, committed)?
  xsh_test.expect((lab.state / f"{id}.json").exists()?, "the rebooted session record was removed")?
  Ok()
}

proc xfx_wakeup() -> Result[Unit, Error] {
  let found = new_bridge_lab("xfx-wakeup")?
  defer { stop_upstream(found.upstream) }
  let lab = found.lab
  bridge_lab.routes(lab, ["xfx", "xfx-worker", "opencode-go", "vercel-token-pass"])?
  xsh_test.write_exec(lab.root / ".local/bin/opencode", "#!/bin/sh\nexit 1\n")?
  root_mode(lab.root, "steer")?
  let changes: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share", USR_BRIDGE_OWNER_ID: OWNER, USR_BRIDGE_OWNER_GENERATION: "1",
                           VERCEL_TOKEN_PASS_API_KEY: GATEWAY_KEY}
  let next: Map[Str] = {XDG_DATA_HOME: f"{lab.root}/.local/share", USR_BRIDGE_OWNER_ID: NEXT_OWNER, USR_BRIDGE_OWNER_GENERATION: "3",
                        VERCEL_TOKEN_PASS_API_KEY: GATEWAY_KEY}
  let id = bridge_lab.start(lab, scope: {attempt_limit: 2}, changes: changes)?
  let record = json.read(lab.state / f"{id}.json")?
  let output = at(record, ["execution", "run", "output"])
  let _ = eventually(fp"{output}.native.json")?
  let job = json.read(fp"{output}.job.json")?
  let home = at(job, ["fxHome"])
  let session_id = at(json.read(fp"{output}.native.json")?, ["session_id"])
  let _ = eventually(fp"{home}/xfx-turns")?
  for _ in range(500) {
    if requests_of(found.upstream)?.len() >= 1 { break }
    time.sleep(20ms)?
  }
  xsh_test.same_int("the held upstream request", requests_of(found.upstream)?.len(), 1)?
  xsh_test.same("the active lease holder", lease_holder(lab)?, id)?
  let owners = lab.state / "owner"
  owners.mkdir(parents: true)?
  (owners / f"{OWNER}.json").write(json.encode({owner_id: OWNER, owner_generation: 1, pid: process.current_pid()?, proc_start: null})?)?
  let asked = bridge_lab.about(lab, "handoff", id)?
  bridge_lab.refuses(lab, "a live owner", asked, "The recorded owner process is still running", changes: next)?
  bridge_lab.shows("the owner before its death", bridge_lab.status(lab, id, changes: changes)?,
                   {state: "running", backend: "xfx", owner_id: OWNER, owner_generation: "1", owner_active: "true"})?
  (owners / f"{OWNER}.json").write(json.encode({owner_id: OWNER, owner_generation: 1, pid: process.current_pid()?, proc_start: "an earlier boot"})?)?
  let lock = lab.state / f"{id}.json.lock"
  lock.write(json.encode({pid: 2147480000, proc_start: null, token: "owner-death"})?)?
  let moved = bridge_lab.ask(lab, asked, changes: next)?
  bridge_lab.shows("the handoff after owner death", moved, {changed: "true", verification: "recorded owner process is gone"})?
  xsh_test.same("the handed-off owner", at(moved, ["owner", "owner_id"]), NEXT_OWNER)?
  xsh_test.same("the handed-off generation", at(moved, ["owner", "owner_generation"]), "3")?
  xsh_test.same("the previous owner", at(moved, ["previous_owner", "owner_id"]), OWNER)?
  xsh_test.expect(!lock.exists()?, "the dead owner's session lock stayed")?
  let woke = bridge_lab.status(lab, id, changes: next)?
  bridge_lab.shows("the woken owner", woke,
                   {state: "running", backend: "xfx", model: CHECKPOINT, effort: "max", owner_id: NEXT_OWNER, owner_generation: "3", owner_active: "false"})?
  xsh_test.same("the woken run", bridge_lab.at(woke, ["pid"]), at(record, ["execution", "run", "pid"]))?
  xsh_test.same("the lease after wakeup", lease_holder(lab)?, id)?
  xsh_test.same_int("the leases after wakeup", [name for name in bridge_lab.records(lab)? if name.starts_with(".active-worktree-")].len(), 1)?
  xsh_test.same_int("the sessions after wakeup", [name for name in bridge_lab.records(lab)? if name.ends_with(".json")].len(), 1)?
  bridge_lab.refuses(lab, "a duplicate worker on the active lease", bridge_lab.start_words(lab, lab.work)?, f"Worktree already has active worker {id}", changes: next)?
  let steered = bridge_lab.ask(lab, bridge_lab.about(lab, "steer", id, text: "look at src/b")?, changes: next)?
  bridge_lab.shows("the steer on the existing claim", steered, {status: "steered", interrupted: "true", backend: "xfx", steers: "1"})?
  bridge_lab.shows("the steered worker", waited(lab, id, changes: next)?,
                   {state: "succeeded", acceptance_claim: "met", backend: "xfx", owner_id: NEXT_OWNER, owner_generation: "3"})?
  xsh_test.expect(!bridge_lab.leased(lab)?, "the steer kept the lease")?
  let resumed = bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "go on")?, changes: next)?
  bridge_lab.shows("the resumed session", resumed, {status: "admitted", backend: "xfx"})?
  bridge_lab.shows("the continued session", waited(lab, id, changes: next)?,
                   {state: "succeeded", acceptance_claim: "met", backend: "xfx", owner_id: NEXT_OWNER, owner_generation: "3"})?
  let record2 = json.read(lab.state / f"{id}.json")?
  let output2 = at(record2, ["execution", "run", "output"])
  let job2 = json.read(fp"{output2}.job.json")?
  xsh_test.same("the continued attempts", at(record2, ["attempts"]), "2")?
  xsh_test.same("the continued session id", at(record2, ["id"]), id)?
  xsh_test.same("the continued native session", at(job2, ["resume"]), session_id)?
  xsh_test.same("the continued home", at(job2, ["fxHome"]), home)?
  xsh_test.same("the continued owner", at(record2, ["owner", "owner_id"]), NEXT_OWNER)?
  xsh_test.same("the continued owner generation", at(record2, ["owner", "owner_generation"]), "3")?
  xsh_test.expect(!bridge_lab.leased(lab)?, "the resumed session kept the lease")?
  Ok()
}
