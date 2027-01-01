##! Isolated qualification of the replacement configuration on the retirement branch: the shipped harnesses.json
##! enables the XFX worker routes (xfx, xfx-worker, opencode-go, subagent-bridge) and the direct API route while
##! FX, Pi and Codex stay off and their executables are denied by traps; the copied checkout keeps those shipped
##! switches unchanged, and the real pinned XFX archive runs under the usr bridge
##! through one worker lifecycle (a committed turn, an automatically compacted resumed turn, and a resumed turn
##! that seals the journal into a segment) plus the XD durable lane, and proves nothing outside the namespace or
##! the caller's production bridge state was touched.

use bridge_checkout
use replacement_inputs
use xsh_test

error FixtureError = Failed(message: Str)

const MAX_LOG = 524288
const RUNTIME = "0.0.21"
const MODEL = "deepseek-v4.1-flash"
const PROVIDER = "opencode-go"
const LEAD = "SAME-SCOPE CORRECTION ONLY: "
const SUMMARY_TEXT = "SUMMARY: the replacement worker committed src/replacement.txt on lane-a and met its acceptance proof; no open tasks."
const BASE_URL = "baseUrl: \"https://opencode.ai/inference/go/openai/v1\""
const TOKEN = "opencode-go-token-canary-7f3a"
const SESSION_ID = rx"^usrw_[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$"
const XD_SESSION = rx"^[0-9a-f]{32}$"
const TRAP_NAMES = ["fx", "pi", "codex"]
const DISABLED_SWITCHES = ["fx", "fx-worker", "pi", "codex", "codex-bridge-worker", "xfx-subscription"]
const ENABLED_SWITCHES = ["xfx", "xfx-worker", "pi-codex-api"]
const SWITCH_STATES = ["fx", "fx-worker", "pi", "pi-codex-api", "codex", "codex-bridge-worker", "xfx-subscription", "xfx", "xfx-worker"]
const WORKER_PATH_TAIL = ":/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/opt/rustup/bin"
const DROP = ["OPENROUTER_API_KEY", "VERCEL_TOKEN_PASS_API_KEY", "AI_GATEWAY_API_KEY", "OPENCODE_API_KEY", "USR_CONTRIBUTOR_MODE",
  "USR_BRIDGE_OWNER_ID", "USR_BRIDGE_OWNER_GENERATION", "USR_NATIVE_PARENT", "USR_DELEGATION", "GIT_DIR", "GIT_WORK_TREE",
  "GIT_INDEX_FILE", "XFX_STATE_HOME", "XD_STATE_HOME", "XDG_RUNTIME_DIR", "XFX_MODULES", "FX_OPENCODE_SESSION", "XFX_BROKER_KEY",
  "USR_BRIDGE_PARENT_ID", "XSH_MODULE_PATH"]
const OPENCODE = r"""#!/bin/sh
case "$*" in
  "auth export opencode") printf '%s' '{"opencode":{"active":true,"value":{"access":"opencode-go-token-canary-7f3a"}}}' ;;
  "auth export") printf '%s' '[{"active":true,"integrationID":"opencode","value":{"type":"oauth","access":"opencode-go-token-canary-7f3a"}}]' ;;
  *) exit 1 ;;
esac
"""
const HOOK_STUB = r"""#!/bin/sh
exit 0
"""
const UPSTREAM_SOURCE = r"""##! Scripted loopback provider upstream for the replacement-configuration fixture.
##!
##!   xsh upstream.xsh PLAN PORT_FILE LOG_FILE USAGE_FILE
##!
##! A chat-completions request whose body holds the compaction instruction is answered with the fixed
##! summary; every other chat-completions request consumes the next primary plan step. Any other HTTP
##! request is answered as the fixture agent-mail hub.

use bytes
use json
use net

const SUMMARY = "__SUMMARY_TEXT__"
const SUMMARY_PREFIX = "Summarize the conversation so far"
const DEFAULT_MODEL = "deepseek-v4.1-flash"
const MAIL_REPLY = "{\"result\":{\"id\":\"mail-1\",\"from\":\"host/worker\",\"to\":\"host/recipient\",\"type\":\"send\",\"text\":\"MAIL:fixture\"}}"

type Request = {method: Str, target: Str, authorized: Bool, content_type: Bool, body: Bytes}

proc at(value: Any, place: List[Any]) -> Str {
  let found = json.get(value, place, null)
  if found is Str { found } else if found == null { "" } else { json.encode(found) ?? "" }
}

proc usage_of(inputs: Int, outputs: Int) -> Map[Any] {
  {prompt_tokens: inputs, completion_tokens: outputs, total_tokens: inputs + outputs}
}

proc sse_text(model: Str, ident: Str, text: Str, inputs: Int, outputs: Int) -> Result[Str, Error] {
  let chunk = json.encode({id: ident, object: "chat.completion.chunk", created: 1, model: model,
    choices: [{index: 0, delta: {role: "assistant", content: text}, finish_reason: "stop"}],
    usage: usage_of(inputs, outputs)})?
  Ok("data: " + chunk + "\n\ndata: [DONE]\n\n")
}

proc sse_tool(model: Str, ident: Str, call_id: Str, name: Str, arguments: Str, inputs: Int, outputs: Int) -> Result[Str, Error] {
  let chunk = json.encode({id: ident, object: "chat.completion.chunk", created: 1, model: model,
    choices: [{index: 0, delta: {role: "assistant", tool_calls: [{index: 0, id: call_id, type: "function", function: {name: name, arguments: arguments}}]},
               finish_reason: "tool_calls"}],
    usage: usage_of(inputs, outputs)})?
  Ok("data: " + chunk + "\n\ndata: [DONE]\n\n")
}

proc append(location: Path, text: Str) -> Result[Unit, Error] {
  let existing = location.read_text() ?? ""
  location.write(existing + text, mode: 0o600)
}

proc respond(conn: TcpConnection, status: Str, content_type: Str, body: Str) -> Result[Unit, Error] {
  let data = bytes.from_text(body)
  let head = f"HTTP/1.1 {status}\r\nContent-Type: {content_type}\r\nContent-Length: {data.len()}\r\nConnection: close\r\n\r\n"
  let _ = conn.send(bytes.concat([bytes.from_text(head), data]), timeout: 60s)
  let _ = conn.close()
  Ok(())
}

proc read_request(conn: TcpConnection) -> Result[Request, Error] {
  var raw = b""
  var open = true
  while net.parse_request_head(raw)? == null and open {
    match conn.recv(65536, timeout: 10s) {
      Ok(part) => { if part.is_empty() { open = false } else { raw = bytes.concat([raw, part]) } }
      Err(_) => { open = false }
    }
  }
  guard let head = net.parse_request_head(raw)? else { fail "missing request head" }
  let sizes = [h.value.parse_int() ?? 0 for h in head.headers if h.name.lower() == "content-length"]
  let want = if sizes.is_empty() { 0 } else { sizes[0] }
  var body = raw[head.consumed..]
  while body.len() < want {
    match conn.recv(65536, timeout: 10s) {
      Ok(part) => { if part.is_empty() { break } else { body = bytes.concat([body, part]) } }
      Err(_) => { break }
    }
  }
  let authorized = head.headers |> any { |h| h.name.lower() == "authorization" and h.value.trim() != "" }
  let content_type = head.headers |> any { |h| h.name.lower() == "content-type" and "application/json" in h.value.lower() }
  Ok(Request(method: head.method, target: head.target, authorized:, content_type:, body:))
}

proc answer(conn: TcpConnection, request: Request, count: Int, index: Int, plan_path: Path, log: Path, usage_log: Path) -> Result[Int, Error] {
  if request.method != "POST" or request.target != "/v1/chat/completions" {
    append(log, json.encode({index: -1, method: request.method, target: request.target, body_len: request.body.len()})? + "\n")?
    respond(conn, "200 OK", "application/json", MAIL_REPLY)?
    return Ok(0)
  }
  let body_text = request.body.utf8() ?? ""
  let decoded = match json.decode(body_text) {
    Ok(value) => value
    Err(_) => null
  }
  var model = at(decoded, ["model"])
  if model == "" { model = DEFAULT_MODEL }
  let ident = f"chat-local-{count}"
  var kind = "compaction"
  var inputs = 40
  var outputs = 8
  var replied = sse_text(model, ident, SUMMARY, inputs, outputs)?
  var plan_index: Any = null
  if !(SUMMARY_PREFIX in body_text) {
    kind = "primary"
    plan_index = index
    let plan = match json.decode(plan_path.read_text() ?? "[]") {
      Ok(value) => value
      Err(_) => null
    }
    let raw_step = json.get(plan, [index], null)
    if raw_step == null {
      append(log, json.encode({index: count, kind: "exhausted", plan_index: index})? + "\n")?
      respond(conn, "500 Internal Server Error", "text/plain", "primary plan exhausted\n")?
      return Ok(3)
    }
    let step = raw_step.require(Map[Any])?
    let step_kind = at(step, ["kind"])
    inputs = json.get(step, ["inputs"], 0).require(Int)?
    outputs = json.get(step, ["outputs"], 0).require(Int)?
    if step_kind == "tool" {
      replied = sse_tool(model, ident, at(step, ["call_id"]), at(step, ["name"]), at(step, ["arguments"]), inputs, outputs)?
    } else if step_kind == "repeat" {
      let fill = at(step, ["fill"])
      let many = json.get(step, ["count"], 0).require(Int)?
      replied = sse_text(model, ident, fill.repeat(many)? + at(step, ["suffix"]), inputs, outputs)?
    } else {
      replied = sse_text(model, ident, at(step, ["text"]), inputs, outputs)?
    }
  }
  append(log, json.encode({index: count, method: request.method, target: request.target, model: model, authorization: request.authorized,
    content_type: request.content_type, body_len: request.body.len(), kind: kind, plan_index: plan_index,
    prompt_tokens: inputs, output_tokens: outputs})? + "\n")?
  append(usage_log, json.encode({index: count, kind: kind, model: model, prompt_tokens: inputs, output_tokens: outputs})? + "\n")?
  let data = bytes.from_text(replied)
  let head = f"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: {data.len()}\r\nConnection: close\r\n\r\n"
  let _ = conn.send(bytes.concat([bytes.from_text(head), data]), timeout: 60s)
  let _ = conn.close()
  let outcome = if kind == "primary" { 2 } else { 1 }
  Ok(outcome)
}

proc serve(plan_path: Path, port_path: Path, log: Path, usage_log: Path) -> Result[Unit, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  port_path.write(f"{listener.port}\n", mode: 0o600)?
  log.write("", mode: 0o600)?
  usage_log.write("", mode: 0o600)?
  var count = 0
  var index = 0
  loop {
    let conn = match listener.accept(timeout: 600s) {
      Ok(found) => found
      Err(_) => { break }
    }
    match read_request(conn) {
      Ok(request) => {
        match answer(conn, request, count, index, plan_path, log, usage_log) {
          Ok(code) => {
            if code > 0 { count += 1 }
            if code == 2 { index += 1 }
          }
          Err(failure) => {
            let _ = conn.close()
            eprint f"replacement-upstream: {failure.message}"
          }
        }
      }
      Err(_) => { let _ = conn.close() }
    }
  }
  Ok(())
}

match serve(fp"{args[0]}", fp"{args[1]}", fp"{args[2]}", fp"{args[3]}") {
  Ok(_) => exit 0
  Err(failure) => { eprint f"replacement-upstream: {failure.message}"; exit 1 }
}
"""

pure failed(message: Str) -> Error {
  FixtureError.Failed(message)
}

## The text of a value inside decoded JSON; the JSON of anything but text, and nothing when it is missing.
pure at(value: Any, place: List[Any]) -> Str {
  let found = json.get(value, place, null)
  if found is Str { found } else if found == null { "" } else { json.encode(found) ?? "" }
}

proc expect(condition: Bool, message: Str) -> Result[Unit, Error] {
  return Err(failed(message)) when !condition
  Ok()
}

proc same(label: Str, got: Str, wanted: Str) -> Result[Unit, Error] {
  expect(got == wanted, f"{label}: got {json.encode(got)?}, expected {json.encode(wanted)?}")
}

proc same_int(label: Str, got: Int, wanted: Int) -> Result[Unit, Error] {
  expect(got == wanted, f"{label}: got {got}, expected {wanted}")
}

proc host_triple() -> Result[Str, Error] {
  let host = system.uname()?
  let machine = if host.machine in ["arm64", "aarch64"] { "aarch64" } else { "x86_64" }
  if host.sysname == "Darwin" { return Ok(f"{machine}-apple-darwin") }
  Ok(f"{machine}-unknown-linux-musl")
}

proc runtime_digest(repo: Path, triple: Str) -> Result[Str, Error] {
  for line in (repo / "bootstrap/xsh-runtime.lock").read_text()?.split("\n") {
    let fields = line.split(" ")
    if fields.len() >= 5 and fields[0] == triple { return Ok(fields[3]) }
  }
  Err(failed(f"no pinned XSH runtime for {triple} in bootstrap/xsh-runtime.lock"))
}

proc fingerprint_dir(root: Path, relative: Str) -> Result[List[Str], Error] {
  let place = if relative == "" { root } else { root / relative }
  let names = [entry.name for entry in fs.children(place)?] |> sort
  var found: List[Str] = []
  for name in names {
    let rel = if relative == "" { name } else { f"{relative}/{name}" }
    let path = root / rel
    let info = fs.stat(path, follow_symlinks: false)?
    if info.kind == "dir" {
      found += [f"{rel}/"]
      found += fingerprint_dir(root, rel)?
    } else {
      found += [f"{rel} {info.kind} {info.size} {info.mtime_ns}"]
    }
  }
  Ok(found)
}

proc fingerprint(location: Path) -> Result[List[Str], Error] {
  if !(location.exists() ?? false) { return Ok(["<absent>"]) }
  fingerprint_dir(location, "")
}

proc encoded(values: Map[Str]) -> Map[Bytes] {
  {name: bytes.from_text(value) for {key: name, value} in values}
}

proc bridge(checkout: Path, repository: Path, argv: List[Str], overlay: Map[Str], drop: List[Str], limit: Duration = 180s) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([bridge_checkout.launcher(checkout), @argv], repository, overlay:, drop:, limit:)
}

proc wait_terminal(checkout: Path, repository: Path, id: Str, overlay: Map[Str], drop: List[Str]) -> Result[Map[Any], Error] {
  for _ in range(240) {
    let ran = bridge(checkout, repository, ["status", repository.display(), id], overlay, drop)?
    if ran.code == 0 {
      let found = json.decode(ran.out)?.require(Map[Any])?
      if at(found, ["state"]) not in ["running", "queued", "idle_or_queued"] { return Ok(found) }
    }
    time.sleep(250ms)?
  }
  Err(failed("the worker did not reach a terminal state"))
}

proc log_lines(location: Path) -> Result[List[Any], Error] {
  let text = location.read_text() ?? ""
  var rows: List[Any] = []
  for line in text.split("\n") {
    if line.trim() != "" { rows += [json.decode(line)?] }
  }
  Ok(rows)
}

proc record_paths(fx_home: Path, session: Str) -> Result[List[Path], Error] {
  var paths: List[Path] = []
  let segments = fx_home / f"sessions/v2/{session}/segments"
  if segments.exists() ?? false {
    let names = [entry.name for entry in fs.children(segments)?] |> sort
    for name in names { paths += [segments / name] }
  }
  let active = fx_home / f"sessions/v2/{session}/log.jsonl"
  if active.exists() ?? false { paths += [active] }
  Ok(paths)
}

proc sealed_names(fx_home: Path, session: Str) -> Result[List[Str], Error] {
  let segments = fx_home / f"sessions/v2/{session}/segments"
  if !(segments.exists() ?? false) { return Ok([]) }
  Ok([entry.name for entry in fs.children(segments)?] |> sort)
}

type RawUsage = {prompt: Int, output: Int, primary: Int, compaction: Int, auxiliary: Int, records: Int, seqs: List[Int]}

proc raw_usage(fx_home: Path, session: Str) -> Result[RawUsage, Error] {
  var prompt_sum = 0
  var output_sum = 0
  var primary = 0
  var compaction = 0
  var auxiliary = 0
  var records = 0
  var seqs: List[Int] = []
  for path in record_paths(fx_home, session)? {
    for entry in log_lines(path)? {
      let seq = json.get(entry, ["seq"], null).require(Int)?
      seqs += [seq]
      records += 1
      for row in json.get(entry, ["usage"], []).require(List[Any])? {
        let purpose = at(row, ["purpose"])
        if purpose == "compaction" {
          compaction += 1
        } else if purpose == "primary" {
          primary += 1
        } else if purpose == "auxiliary" {
          auxiliary += 1
        }
        prompt_sum += json.get(row, ["prompt_tokens"], 0).require(Int)?
        output_sum += json.get(row, ["output_tokens"], 0).require(Int)?
      }
    }
  }
  Ok(RawUsage(prompt: prompt_sum, output: output_sum, primary:, compaction:, auxiliary:, records:, seqs:))
}

type Observed = {prompt: Int, output: Int, primary: Int, compaction: Int, auxiliary: Int, compaction_entries: Int, summary_entries: Int}

proc observed(fx_home: Path, session: Str, home: Path, bin: Path, cwd: Path) -> Result[Observed, Error] {
  let overlay: Map[Str] = {
    HOME: home.display(), FX_HOME: fx_home.display(), XFX_STATE_HOME: f"{home}/.local/state/xfx",
    XDG_CACHE_HOME: f"{home}/.cache", XDG_STATE_HOME: f"{home}/.local/state", XDG_CONFIG_HOME: f"{home}/.config",
    PATH: f"{bin.display()}{WORKER_PATH_TAIL}",
  }
  let done = xsh_test.exec([(bin / "xfx").display(), "observe", "--json", "--store", fx_home.display(), "--session", session], cwd,
                           overlay: overlay, drop: DROP, limit: 60s)?
  same_int(f"xfx observe: {done.err}", done.code, 0)?
  let document = json.decode(done.out)?
  same("the observed session id", at(document, ["session", "id"]), session)?
  var prompt_sum = 0
  var output_sum = 0
  var primary = 0
  var compaction = 0
  var auxiliary = 0
  for row in json.get(document, ["usage"], []).require(List[Any])? {
    let purpose = at(row, ["purpose"])
    if purpose == "compaction" {
      compaction += 1
    } else if purpose == "primary" {
      primary += 1
    } else if purpose == "auxiliary" {
      auxiliary += 1
    }
    prompt_sum += json.get(row, ["prompt_tokens"], 0).require(Int)?
    output_sum += json.get(row, ["output_tokens"], 0).require(Int)?
  }
  var markers = 0
  var summaries = 0
  for entry in json.get(document, ["entries"], []).require(List[Any])? {
    if at(entry, ["kind"]) == "compaction" { markers += 1 }
    if at(entry, ["kind"]) == "summary" { summaries += 1 }
  }
  Ok(Observed(prompt: prompt_sum, output: output_sum, primary:, compaction:, auxiliary:,
              compaction_entries: markers, summary_entries: summaries))
}

proc trap_script(name: Str, log: Str) -> Str {
  "#!/bin/sh\nprintf '" + name + "\\n' >> '" + log + "'\nexit 99\n"
}

proc switch_copy(switches: Map[Any], name: Str) -> Str {
  at(switches, [name])
}

proc main() -> Result[Unit, Error] {
  if args.len() < 2 { return Err(failed("usage: fixture.xsh REPO NAMESPACE")) }
  let repo = fp"{args[0]}".resolve()?
  let resolution = replacement_inputs.discover()?
  if !resolution.ready { return Err(failed(f"xfx-adoption-replacement: {resolution.reason}")) }
  let source_inputs = resolution.inputs
  let xfx_src = fp"{source_inputs.xfx_src}"
  let xd_src = fp"{source_inputs.xd_src}"
  let artifact = fp"{source_inputs.artifact}"
  let modules = source_inputs.modules
  let base = repo / ".work/tmp"
  base.mkdir(parents: true)?
  let base_real = base.resolve()?
  expect(fp"{args[1]}".display().starts_with(base_real.display() + "/"), f"namespace must be under {base_real.display()}/")?
  let ns = fp"{args[1]}".resolve()?
  expect(ns.display().starts_with(base_real.display() + "/"), f"namespace must be under {base_real.display()}/")?
  expect([entry.name for entry in fs.children(ns)?].is_empty(), "namespace must be an empty directory")?

  let common = bridge_checkout.git(repo, ["rev-parse", "--path-format=absolute", "--git-common-dir"])?
  let production_journal = fp"{common}".parent() / ".work/worker-bridge"
  let production_before = fingerprint(production_journal)?
  let policy_before = (repo / "tools/policy/policy_data.xsh").read_bytes()?.sha256().hex()
  let harnesses_before = (repo / "harnesses.json").read_bytes()?.sha256().hex()

  # A. The branch ships the replacement configuration: XFX and its worker on, the direct API route on, FX/Pi/Codex off.
  let source_switches = json.read(repo / "harnesses.json")?.require(Map[Any])?
  for name in DISABLED_SWITCHES {
    same(f"the branch harnesses.json {name}", switch_copy(source_switches, name), "false")?
  }
  for name in ENABLED_SWITCHES {
    same(f"the branch harnesses.json {name}", switch_copy(source_switches, name), "true")?
  }

  let home = ns / "home"
  let tmp = ns / "tmp"
  let inputs = ns / "input"
  let checkout = ns / "checkout"
  let repository = home / "repository"
  let work = repository / ".work/wt/lane-a"
  let work2 = repository / ".work/wt/lane-b"
  let state = repository / ".work/worker-bridge"
  let cache = ns / "cache/usr-xsh"
  let bin = home / ".local/bin"
  let trap_log = ns / "traps.log"
  for directory in [
    home, tmp, inputs, checkout, repository, repository / ".work/wt", cache, bin,
    home / ".local/state/xfx", home / ".local/state/xd", home / ".cache", home / ".local/share", home / ".config/agent-mail",
  ] {
    directory.mkdir(parents: true)?
    directory.chmod(0o700)
  }
  (home / ".xfx-replacement-namespace").write("isolated\n", mode: 0o600)?

  let triple = host_triple()?
  let digest = runtime_digest(repo, triple)?
  let active = source_inputs.cache
  let source_product = fp"{active}/{digest}"
  expect(source_product.exists() ?? false, f"pinned XSH runtime is not installed at {source_product}; run one pinned XSH command first")?
  let product = cache / digest
  source_product.copy(to: product)?
  product.chmod(0o700)?
  let prepared = cache / "prepared"
  prepared.mkdir(parents: true)?
  prepared.chmod(0o700)?

  # The real pinned archive, verified against tools/sync/xfx.pin.json before it is installed in the namespace.
  let host = system.uname()?
  let machine = if host.machine in ["arm64", "aarch64"] { "arm64" } else { "x64" }
  let target = f"{host.sysname.lower()}-{machine}"
  let pin = json.read(repo / "tools/sync/xfx.pin.json")?
  let asset = json.get(pin, ["assets", target], null).require(Map[Any])?
  let xfx_digest = at(asset, ["sha256"])
  let xfx_size = json.get(asset, ["size"], 0).require(Int) ?? 0
  expect(xfx_size > 0, "the pin's asset size")?
  same_int("the pinned archive size", fs.stat(artifact, follow_symlinks: true)?.size ?? 0, xfx_size)?
  same("the pinned archive digest", hash.digest_file(artifact, "sha256")?.hex(), xfx_digest)?
  let payload = home / f".local/share/buildlib/cache/xfx/{xfx_digest}"
  payload.mkdir(parents: true)?
  let extracted = xsh_test.exec(["tar", "-xJf", artifact.display(), "-C", payload.display()], home, drop: bridge_checkout.MARKERS)?
  same_int(f"tar -xJf {artifact.display()}: {extracted.err}", extracted.code, 0)?
  for name in ["xfx", "bin/xsh", "xsht-config.ini", "src/main.xsh"] {
    expect((payload / name).exists() ?? false, f"the extracted archive lacks {name}")?
  }
  (payload / "xfx").chmod(0o755)?
  xsh_test.write_exec(bin / "xfx", f"#!/bin/sh\nexec '{payload.display()}/xfx' \"$@\"\n")?
  let version = xsh_test.exec([(bin / "xfx").display(), "--version"], home, overlay: {HOME: home.display()}, drop: DROP)?
  same_int(f"xfx --version: {version.err}", version.code, 0)?
  same("the pinned XFX runtime version", version.out.trim(), RUNTIME)?

  # FX, Pi and Codex are denied executables: any attempt is trapped in the trap log and fails.
  for name in TRAP_NAMES {
    xsh_test.write_exec(bin / name, trap_script(name, trap_log.display()))?
  }
  xsh_test.write_exec(bin / "opencode", OPENCODE)?
  xsh_test.write_exec(bin / "usr-hook", HOOK_STUB)?
  let agent_goal_launcher = f"""#!/bin/sh
set -eu
export SYNC_XSH_CACHE='{cache.display()}'
export XSH_PREPARED_CACHE='{prepared.display()}'
exec '{repo}/dotfiles/base/.local/bin/agent-goal' "$@"
"""
  let agent_mail_launcher = f"""#!/bin/sh
set -eu
export SYNC_XSH_CACHE='{cache.display()}'
export XSH_PREPARED_CACHE='{prepared.display()}'
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_STATE_HOME="$HOME/.local/state"
export AGENT_MAIL_SESSION='fixture'
exec '{repo}/dotfiles/base/.local/bin/agent-mail' "$@"
"""
  xsh_test.write_exec(bin / "agent-goal", agent_goal_launcher)?
  xsh_test.write_exec(bin / "agent-mail", agent_mail_launcher)?

  # The upstream server answers the scripted provider turns and the fixture agent-mail hub.
  let runtime = applet.current_exe()?
  let upstream_path = home / "upstream.xsh"
  upstream_path.write(UPSTREAM_SOURCE.replace("__SUMMARY_TEXT__", with: SUMMARY_TEXT))?
  let plan_path = inputs / "primary-plan.json"
  plan_path.write("[]", mode: 0o600)?
  let port_path = ns / "upstream.port"
  let upstream_log = ns / "upstream.log"
  let upstream_usage = ns / "upstream-usage.jsonl"
  let upstream = spawn process.command_argv(runtime.display(), [runtime.display(), upstream_path.display(), plan_path.display(),
                                                              port_path.display(), upstream_log.display(), upstream_usage.display()],
                                           cwd: home, stdin: p"/dev/null", stdout: ns / "upstream.out", stderr: ns / "upstream.err")?
  defer { let _ = upstream.cancel(signal: "TERM", kill_after: 2s) }
  var port = 0
  for _ in range(600) {
    let text = (port_path.read_text() ?? "").trim()
    if text != "" { port = text.parse_int() ?? 0 }
    break when port > 0
    let gone = process.wait_timeout([upstream], 0ms)?
    if gone != null {
      let detail = (ns / "upstream.err").read_text() ?? ""
      return Err(failed(f"the upstream server exited: {detail}"))
    }
    time.sleep(10ms)?
  }
  expect(port > 0, "the upstream server did not start")?
  (home / ".config/agent-mail/host.json").write(json.encode({host: "host", token: "fixture-token", url: f"http://127.0.0.1:{port}"})? + "\n", mode: 0o600)?

  # The isolated checkout: the shipped replacement switches unchanged, loopback provider endpoint, forced compaction.
  bridge_checkout.install(repo, checkout)?
  let harnesses_path = checkout / "harnesses.json"
  let isolated = json.read(harnesses_path)?.require(Map[Any])?
  for name in SWITCH_STATES {
    same(f"the isolated harnesses.json keeps the shipped {name}", switch_copy(isolated, name), switch_copy(source_switches, name))?
  }
  for name in ["opencode-go", "subagent-bridge"] {
    same(f"the isolated harnesses.json {name}", switch_copy(isolated, name), "true")?
  }
  let pins_dir = checkout / "tools/sync"
  pins_dir.mkdir(parents: true)?
  (pins_dir / "xfx.pin.json").write(json.encode(pin)? + "\n")?
  let policy = checkout / "tools/policy/policy_data.xsh"
  let wanted = f"baseUrl: \"http://127.0.0.1:{port}/v1\""
  let updated = (policy.read_text()?).replace(BASE_URL, with: wanted)
  expect(wanted in updated, f"{policy} did not take the loopback base URL")?
  policy.write(updated)?
  let profile_path = checkout / "dotfiles/base/.fx/profiles/worker/settings.json"
  var profile = json.read(profile_path)?.require(Map[Any])?
  profile["compaction"] = {auto: true, threshold_bytes: 32768}
  profile_path.write(json.encode(profile, pretty: true)? + "\n")?

  # The isolated repository with two lane worktrees.
  let _ = bridge_checkout.git(repository, ["init", "-q", "."])?
  let _ = bridge_checkout.git(repository, ["config", "user.name", "fixture"])?
  let _ = bridge_checkout.git(repository, ["config", "user.email", "fixture@example.invalid"])?
  (repository / ".gitignore").write(".work/\n")?
  (repository / "README").write("replacement fixture repository\n")?
  (repository / "src").mkdir(parents: true)?
  (repository / "src/keep.txt").write("base\n")?
  let _ = bridge_checkout.git(repository, ["add", "."])?
  let _ = bridge_checkout.git(repository, ["commit", "-qm", "init"])?
  let _ = bridge_checkout.git(repository, ["worktree", "add", "-qb", "lane-a", work.display()])?
  let _ = bridge_checkout.git(repository, ["worktree", "add", "-qb", "lane-b", work2.display()])?
  let base_revision = bridge_checkout.git(work, ["rev-parse", "HEAD"])?
  let base_revision2 = bridge_checkout.git(work2, ["rev-parse", "HEAD"])?

  let scope_path = inputs / "scope.json"
  scope_path.write(json.encode({
    base_revision: base_revision, writable_paths: ["src/"], acceptance_proof: "the fixture worker commits src/replacement.txt",
    attempt_limit: 2, stop_on: "scope expansion; new dependency",
  })?, mode: 0o600)?
  let brief_path = inputs / "brief.txt"
  brief_path.write("replacement fixture task\n", mode: 0o600)?
  let scope2_path = inputs / "scope-xd.json"
  scope2_path.write(json.encode({
    base_revision: base_revision2, writable_paths: ["src/"], acceptance_proof: "fixture durable lane meets its acceptance",
    attempt_limit: 1, stop_on: "scope expansion; new dependency",
  })?, mode: 0o600)?
  let brief2_path = inputs / "brief-xd.txt"
  brief2_path.write("replacement durable lane task\n", mode: 0o600)?

  let worker_path = f"{bin.display()}{WORKER_PATH_TAIL}"
  var overlay: Map[Str] = {
    HOME: home.display(), TMPDIR: tmp.display(), SYNC_XSH_CACHE: cache.display(), XSH_PREPARED_CACHE: prepared.display(),
    XDG_CACHE_HOME: f"{home}/.cache", XDG_STATE_HOME: f"{home}/.local/state", XDG_DATA_HOME: f"{home}/.local/share",
    XDG_CONFIG_HOME: f"{home}/.config",
    USR_ADMISSION: "off", USR_BRIDGE_PARENT_ID: "xfx-replacement-fixture", PATH: worker_path,
  }
  if modules != "" { overlay["XFX_MODULES"] = modules }
  let drop = [name for name in [@bridge_checkout.MARKERS, @DROP] if name not in overlay]

  # No directory of the worker PATH but the trap directory holds an fx, pi or codex executable.
  for directory in worker_path.split(":") {
    if directory == bin.display() { continue }
    if !(fp"{directory}".exists() ?? false) { continue }
    for name in TRAP_NAMES {
      match fs.stat(fp"{directory}/{name}", follow_symlinks: true) {
        Ok(info) => {
          if info.mode.bit_and(0o111) != 0 { return Err(failed(f"a real {name} executable is on the worker PATH: {directory}/{name}")) }
        }
        Err(_) => ()
      }
    }
  }
  let resolved = xsh_test.exec(["/bin/sh", "-c", "command -v fx; command -v pi; command -v codex"], home,
                               overlay: {HOME: home.display(), PATH: worker_path}, drop: DROP)?
  same("the trap resolution", resolved.out.trim(), [f"{bin.display()}/{name}" for name in TRAP_NAMES].join("\n"))?

  # B. The worker lifecycle on the XFX route.
  let commit_command = "printf 'replacement worker proof\\n' > src/replacement.txt && git add src/replacement.txt && git commit -q -m 'feat: prove the replacement worker commit'"
  let commit_arguments = json.encode({action: "run", command: commit_command})?
  let turn1_tool = json.encode({kind: "tool", call_id: "call_commit", name: "shell", arguments: commit_arguments, inputs: 100, outputs: 10})?
  let turn1_final = json.encode({kind: "text", text: "PROOF RECORD: committed src/replacement.txt.\nACCEPTANCE: met", inputs: 200, outputs: 20})?
  plan_path.write("[" + turn1_tool + "," + turn1_final + "]", mode: 0o600)?

  let check = bridge(checkout, repository, ["model-check", work.display(), "worker"], overlay, drop)?
  if check.code != 0 { return Err(failed(f"model-check failed ({check.code}): {check.out}{check.err}")) }
  let checked = json.decode(check.out)?.require(Map[Any])?
  expect(json.get(checked, ["fx"], null) == null, f"the worker routes keep FX: {json.encode(checked)?}")?
  expect(json.get(checked, ["fx_gateway"], null) == null, f"the worker routes keep FX gateway: {json.encode(checked)?}")?
  expect(json.get(checked, ["codex"], null) == null, f"the worker routes keep Codex: {json.encode(checked)?}")?
  expect(json.get(checked, ["pi_fallback"], null) == null, f"the worker routes keep Pi: {json.encode(checked)?}")?
  # The shipped route order ranks the retained direct OpenAI API-credit route first; without a direct key it is
  # unavailable and the admitted worker falls through to the XFX opencode-go route.
  same("the primary route backend", at(checked, ["primary", "backend"]), "pi")?
  same("the primary route availability", at(checked, ["primary", "available"]), "false")?
  same("the direct api route backend", at(checked, ["direct_api", "backend"]), "pi")?
  same("the fallback route backend", at(checked, ["fallback", "backend"]), "xfx")?
  same("the xfx route backend", at(checked, ["xfx", "backend"]), "xfx")?
  same("the xfx route model", at(checked, ["xfx", "model"]), MODEL)?
  same("the xfx route availability", at(checked, ["xfx", "available"]), "true")?

  let started = bridge(checkout, repository, ["start", work.display(), "Lane", "worker", scope_path.display(), brief_path.display()], overlay, drop)?
  if started.code != 0 { return Err(failed(f"worker start failed ({started.code}): {started.out}{started.err}")) }
  let admission = json.decode(started.out)?.require(Map[Any])?
  same("the worker admission status", at(admission, ["status"]), "admitted")?
  let id = at(admission, ["session_id"])
  expect(SESSION_ID.matches(id), f"session id: {id}")?
  let record_path = state / f"{id}.json"
  let status1 = wait_terminal(checkout, repository, id, overlay, drop)?
  same("turn 1 state", at(status1, ["state"]), "succeeded")?
  same("turn 1 acceptance", at(status1, ["acceptance_claim"]), "met")?
  same("turn 1 backend", at(status1, ["backend"]), "xfx")?
  same("turn 1 commits", at(status1, ["commits_since_base"]), "1")?
  same("turn 1 changed paths", at(status1, ["changed_paths"]), "[\"src/replacement.txt\"]")?
  let record1 = json.read(record_path)?.require(Map[Any])?
  same("the plan kind", at(record1, ["plan", "kind"]), "xfx-fallback")?
  same("the plan provider", at(record1, ["plan", "xfx", "provider"]), PROVIDER)?
  same("the plan model", at(record1, ["plan", "xfx", "model"]), MODEL)?
  same("the plan effort", at(record1, ["plan", "xfx", "effort"]), "high")?
  same("the plan runtime", at(record1, ["plan", "xfx", "runtimeVersion"]), RUNTIME)?
  same("the record tier", at(record1, ["tier"]), "worker")?
  same("the record cwd", at(record1, ["cwd"]), work.display())?
  let output1 = at(record1, ["execution", "run", "output"])
  expect(output1.starts_with(state.display() + "/"), f"the turn 1 output is outside the bridge state: {output1}")?
  let receipt1 = json.read(fp"{output1}")?.require(Map[Any])?
  same("turn 1 receipt reason", at(receipt1, ["reason"]), "end_turn")?
  same("turn 1 receipt termination", at(receipt1, ["termination"]), "verified")?
  same("turn 1 usage source", at(receipt1, ["usage_source"]), "receipt")?
  same("turn 1 inclusive usage", json.encode(json.get(receipt1, ["inclusive_usage"], null))?, "null")?
  same("turn 1 receipt input", at(receipt1, ["usage", "inputTokens"]), "300")?
  same("turn 1 receipt output", at(receipt1, ["usage", "outputTokens"]), "30")?
  same("turn 1 receipt total", at(receipt1, ["usage", "totalTokens"]), "330")?
  expect(json.get(receipt1, ["permission_requests"], 0) == 1, f"the turn 1 shell permission request count: {at(receipt1, ["permission_requests"])}")?
  let xfx_session = at(receipt1, ["session_id"])
  expect(XD_SESSION.matches(xfx_session), f"the ACP session id: {xfx_session}")?
  let job1 = json.read(fp"{output1}.job.json")?.require(Map[Any])?
  let fx_home = fp"{at(job1, ["fxHome"])}"
  expect(at(job1, ["fxHome"]).starts_with(state.display() + "/"), f"FX_HOME is outside the bridge state: {at(job1, ["fxHome"])}")?
  same("the committed subject", bridge_checkout.git(work, ["log", "-1", "--format=%s"])?, "feat: prove the replacement worker commit")?
  same("the committed file", (work / "src/replacement.txt").read_text() ?? "", "replacement worker proof\n")?
  let lease = state / f".active-worktree-{bytes.from_text(work.display()).sha256().hex()}"
  expect(!(lease.exists() ?? false), "the ended worker retained its worktree lease")?
  expect(!((home / ".local/state/xfx/sessions").exists() ?? false), "the worker wrote an XFX compact store instead of its scoped FX_HOME")?
  let log_path = fx_home / f"sessions/v2/{xfx_session}/log.jsonl"
  expect(log_path.exists() ?? false, f"the worker journal is missing: {log_path}")?
  same("the sealed segments after turn 1", json.encode(sealed_names(fx_home, xfx_session)?)?, "[]")?

  # The resumed turn records the worker prompt, so its byte length fixes how large the pending record of a
  # resumed turn is; the turn 2 reply inflates the active segment so turn 3's settled pending record rolls it.
  var prompt1_bytes = 0
  for entry in log_lines(log_path)? {
    if at(entry, ["kind"]) == "turn_pending" and prompt1_bytes == 0 {
      let messages = json.get(entry, ["messages"], []).require(List[Any])?
      if messages.len() > 0 {
        let last = messages[messages.len() - 1]
        prompt1_bytes = at(last, ["content"]).byte_len()
      }
    }
  }
  expect(prompt1_bytes > 0, "the turn 1 pending record carries no prompt")?
  let feedback2_prefix = "feedback one: confirm the committed replacement proof. "
  let feedback2 = feedback2_prefix + "a".repeat(30000 - feedback2_prefix.byte_len())?
  let feedback2_path = inputs / "feedback2.txt"
  feedback2_path.write(feedback2, mode: 0o600)?
  let prompt2_bytes = prompt1_bytes + 1 + LEAD.byte_len() + feedback2.byte_len()
  let summary_prefix_bytes = "Conversation summary (compacted context):\n".byte_len()
  let p2_est = summary_prefix_bytes + SUMMARY_TEXT.byte_len() + prompt2_bytes + 300
  let active1 = fs.stat(log_path, follow_symlinks: false)?.size ?? 0
  let target2 = MAX_LOG - 2 * p2_est + 24000
  let compact_est = SUMMARY_TEXT.byte_len() + 600
  let reply2_bytes = target2 - active1 - compact_est - p2_est - (p2_est + 400)
  expect(reply2_bytes > 1000 and reply2_bytes < 600000, f"the computed turn 2 reply length is out of range: {reply2_bytes}")?
  let plan2 = "[" + turn1_tool + "," + turn1_final + "," + json.encode({kind: "repeat", fill: "R", count: reply2_bytes, suffix: "\nACCEPTANCE: met", inputs: 60, outputs: 6})? + "]"
  plan_path.write(plan2, mode: 0o600)?

  let resumed2 = bridge(checkout, repository, ["resume", repository.display(), id, feedback2_path.display()], overlay, drop)?
  if resumed2.code != 0 { return Err(failed(f"the turn 2 resume failed ({resumed2.code}): {resumed2.out}{resumed2.err}")) }
  let status2 = wait_terminal(checkout, repository, id, overlay, drop)?
  same("turn 2 state", at(status2, ["state"]), "succeeded")?
  same("turn 2 acceptance", at(status2, ["acceptance_claim"]), "met")?
  let record2 = json.read(record_path)?.require(Map[Any])?
  let output2 = at(record2, ["execution", "run", "output"])
  expect(output2 != output1, "the turn 2 receipt reused the turn 1 output")?
  let receipt2 = json.read(fp"{output2}")?.require(Map[Any])?
  same("turn 2 receipt reason", at(receipt2, ["reason"]), "end_turn")?
  same("turn 2 receipt termination", at(receipt2, ["termination"]), "verified")?
  same("turn 2 receipt session", at(receipt2, ["session_id"]), xfx_session)?
  same("turn 2 receipt input", at(receipt2, ["usage", "inputTokens"]), "100")?
  same("turn 2 receipt output", at(receipt2, ["usage", "outputTokens"]), "14")?
  same("turn 2 receipt total", at(receipt2, ["usage", "totalTokens"]), "114")?
  same("turn 2 segments", json.encode(sealed_names(fx_home, xfx_session)?)?, "[]")?
  var compacted_rows = 0
  var compaction_record = false
  for entry in log_lines(log_path)? {
    if at(entry, ["kind"]) == "turn_compacted" {
      compacted_rows += 1
      let rows = json.get(entry, ["usage"], []).require(List[Any])?
      if rows.len() == 1 and at(rows[0], ["purpose"]) == "compaction" { compaction_record = true }
      expect(json.get(entry, ["summarized"], 0).require(Int)? >= 1, "the compaction summarized count")?
    }
  }
  same_int("the turn 2 compaction records", compacted_rows, 1)?
  expect(compaction_record, "the turn 2 turn_compacted record carries no compaction usage row")?
  let seen2 = observed(fx_home, xfx_session, home, bin, work)?
  same_int("the turn 2 observed prompt total", seen2.prompt, 400)?
  same_int("the turn 2 observed output total", seen2.output, 44)?
  same_int("the turn 2 observed primary rows", seen2.primary, 3)?
  same_int("the turn 2 observed compaction rows", seen2.compaction, 1)?
  same_int("the turn 2 observed auxiliary rows", seen2.auxiliary, 0)?
  expect(seen2.compaction_entries == 1 and seen2.summary_entries == 1, f"the turn 2 compaction entries: {seen2.compaction_entries}/{seen2.summary_entries}")?

  # Turn 3 resumes with a same-length feedback so its pending record matches the predicted size, and the
  # settled pending record now exceeds MAX_LOG with the active segment, sealing segments/000001.jsonl.
  let feedback3_prefix = "feedback two: seal the replacement journal segment. "
  let feedback3 = feedback3_prefix + "b".repeat(30000 - feedback3_prefix.byte_len())?
  let feedback3_path = inputs / "feedback3.txt"
  feedback3_path.write(feedback3, mode: 0o600)?
  let p3_est = p2_est
  let active2 = fs.stat(log_path, follow_symlinks: false)?.size ?? 0
  expect(active2 + compact_est + 2 * p3_est > MAX_LOG,
         f"the turn 3 settled submission would not roll: active {active2} + {compact_est} + 2*{p3_est} <= {MAX_LOG}")?
  let plan3 = "[" + turn1_tool + "," + turn1_final + "," +
    json.encode({kind: "repeat", fill: "R", count: reply2_bytes, suffix: "\nACCEPTANCE: met", inputs: 60, outputs: 6})? + "," +
    json.encode({kind: "text", text: "PROOF RECORD: the replacement journal segment is sealed.\nACCEPTANCE: met", inputs: 60, outputs: 6})? + "]"
  plan_path.write(plan3, mode: 0o600)?

  let resume_words = ["resume", repository.display(), id, feedback3_path.display(), "--extend-attempts", "1", "--reason", "the replacement qualification resumes a third turn"]
  let resumed3 = bridge(checkout, repository, resume_words, overlay, drop)?
  if resumed3.code != 0 { return Err(failed(f"the turn 3 resume failed ({resumed3.code}): {resumed3.out}{resumed3.err}")) }
  let status3 = wait_terminal(checkout, repository, id, overlay, drop)?
  same("turn 3 state", at(status3, ["state"]), "succeeded")?
  same("turn 3 acceptance", at(status3, ["acceptance_claim"]), "met")?
  let record3 = json.read(record_path)?.require(Map[Any])?
  let output3 = at(record3, ["execution", "run", "output"])
  expect(output3 != output2, "the turn 3 receipt reused the turn 2 output")?
  let receipt3 = json.read(fp"{output3}")?.require(Map[Any])?
  same("turn 3 receipt reason", at(receipt3, ["reason"]), "end_turn")?
  same("turn 3 receipt termination", at(receipt3, ["termination"]), "verified")?
  same("turn 3 receipt session", at(receipt3, ["session_id"]), xfx_session)?
  same("turn 3 receipt input", at(receipt3, ["usage", "inputTokens"]), "100")?
  same("turn 3 receipt output", at(receipt3, ["usage", "outputTokens"]), "14")?
  same("turn 3 receipt total", at(receipt3, ["usage", "totalTokens"]), "114")?
  same("the sealed segments", json.encode(sealed_names(fx_home, xfx_session)?)?, "[\"000001.jsonl\"]")?
  let active_bytes = fs.stat(log_path, follow_symlinks: false)?.size ?? 0
  expect(active_bytes > 0 and active_bytes <= MAX_LOG, f"the active segment is {active_bytes} bytes")?
  let sealed_bytes = fs.stat(fx_home / f"sessions/v2/{xfx_session}/segments/000001.jsonl", follow_symlinks: false)?.size ?? 0
  expect(sealed_bytes > 0 and sealed_bytes <= MAX_LOG, f"the sealed segment is {sealed_bytes} bytes")?
  expect(!(lease.exists() ?? false), "the resumed worker retained its worktree lease")?

  let raw = raw_usage(fx_home, xfx_session)?
  same_int("the raw prompt total", raw.prompt, 500)?
  same_int("the raw output total", raw.output, 58)?
  same_int("the raw primary rows", raw.primary, 4)?
  same_int("the raw compaction rows", raw.compaction, 2)?
  same_int("the raw auxiliary rows", raw.auxiliary, 0)?
  expect(raw.records > 0, "the journal holds no records")?
  for index in range(raw.seqs.len()) {
    same_int(f"the journal seq continuity at {index}", raw.seqs[index], index + 1)?
  }
  let seen3 = observed(fx_home, xfx_session, home, bin, work)?
  same_int("the observed prompt total", seen3.prompt, 500)?
  same_int("the observed output total", seen3.output, 58)?
  same_int("the observed primary rows", seen3.primary, 4)?
  same_int("the observed compaction rows", seen3.compaction, 2)?
  same_int("the observed auxiliary rows", seen3.auxiliary, 0)?
  same_int("the observed compaction markers", seen3.compaction_entries, 2)?
  same_int("the observed summary entries", seen3.summary_entries, 2)?

  let usage_rows = log_lines(upstream_usage)?
  expect(usage_rows.len() >= 6, f"the upstream served {usage_rows.len()} chat requests")?
  var worker_prompt = 0
  var worker_output = 0
  for index in range(6) {
    worker_prompt += json.get(usage_rows[index], ["prompt_tokens"], 0).require(Int)?
    worker_output += json.get(usage_rows[index], ["output_tokens"], 0).require(Int)?
  }
  same_int("the upstream worker prompt total", worker_prompt, raw.prompt)?
  same_int("the upstream worker output total", worker_output, raw.output)?
  same("the upstream worker row purposes", [at(row, ["kind"]) for row in usage_rows[..6]].join(","), "primary,primary,compaction,primary,compaction,primary")?
  same("the upstream first compaction counts", f"{at(usage_rows[2], ["prompt_tokens"])}/{at(usage_rows[2], ["output_tokens"])}", "40/8")?
  same("the upstream second compaction counts", f"{at(usage_rows[4], ["prompt_tokens"])}/{at(usage_rows[4], ["output_tokens"])}", "40/8")?

  # C. The XD durable lane on the same replacement configuration.
  let xd_run_step = json.encode({kind: "text", text: "PROOF fixture\nACCEPTANCE: met", inputs: 12, outputs: 3})?
  let repeat_step = json.encode({kind: "repeat", fill: "R", count: reply2_bytes, suffix: "\nACCEPTANCE: met", inputs: 60, outputs: 6})?
  let turn3_step = json.encode({kind: "text", text: "PROOF RECORD: the replacement journal segment is sealed.\nACCEPTANCE: met", inputs: 60, outputs: 6})?
  plan_path.write("[" + turn1_tool + "," + turn1_final + "," + repeat_step + "," + turn3_step + "," + xd_run_step + "]", mode: 0o600)?
  let xd_store = home / ".local/state/xd/fleet.sqlite"
  let xd_run = ["xd-run", work2.display(), "Lane", "worker", scope2_path.display(), brief2_path.display(),
                "--xfx-src", xfx_src.display(), "--xd-src", xd_src.display()]
  let xd_started = bridge(checkout, repository, xd_run, overlay, drop)?
  if xd_started.code != 0 { return Err(failed(f"xd-run failed ({xd_started.code}): {xd_started.out}{xd_started.err}")) }
  let xd_answer = json.decode(xd_started.out)?.require(Map[Any])?
  same("the xd-run status", at(xd_answer, ["status"]), "admitted")?
  same("the xd-run backend", at(xd_answer, ["backend"]), "xd")?
  same("the xd-run report status", at(xd_answer, ["xd", "status"]), "done")?
  same("the xd-run report verdict", at(xd_answer, ["xd", "verdict"]), "completed")?
  same("the xd-run store", at(xd_answer, ["xd", "store"]), xd_store.display())?
  let xd_id = at(xd_answer, ["session_id"])
  expect(SESSION_ID.matches(xd_id), f"the xd session id: {xd_id}")?
  let xd_generation = json.get(xd_answer, ["xd", "generation"], 0).require(Int) ?? 0
  expect(xd_generation >= 1, "the xd generation")?
  let xd_record_path = state / f"{xd_id}.json"
  let xd_record = json.read(xd_record_path)?.require(Map[Any])?
  same("the xd record backend", at(xd_record, ["backend"]), "xd")?
  same("the xd record execution", at(xd_record, ["execution", "kind"]), "xd")?
  same("the xd record plan kind", at(xd_record, ["plan", "kind"]), "xfx-fallback")?
  let xd_session = at(xd_record, ["execution", "xd", "session"])
  expect(XD_SESSION.matches(xd_session), f"the xd driver session: {xd_session}")?
  expect(xd_store.exists() ?? false, "the XD store is missing")?
  let xd_receipt = json.read(state / f"{xd_id}.xd.json")?.require(Map[Any])?
  same("the xd receipt session", at(xd_receipt, ["session_id"]), xd_id)?
  same("the xd receipt status", at(xd_receipt, ["status"]), "done")?
  let lease2 = state / f".active-worktree-{bytes.from_text(work2.display()).sha256().hex()}"
  expect(!(lease2.exists() ?? false), "the XD lane retained its worktree lease")?
  same("the XD worktree clean", bridge_checkout.git(work2, ["status", "--porcelain", "--untracked-files=all"])?, "")?
  let xd_driven = bridge(checkout, repository, ["xd-drive", repository.display(), xd_id, "--xfx-src", xfx_src.display(), "--xd-src", xd_src.display()], overlay, drop)?
  if xd_driven.code != 0 { return Err(failed(f"xd-drive failed ({xd_driven.code}): {xd_driven.out}{xd_driven.err}")) }
  let driven = json.decode(xd_driven.out)?.require(Map[Any])?
  same("the xd-drive status", at(driven, ["status"]), "driven")?
  same("the xd-drive report status", at(driven, ["xd", "status"]), "done")?
  let drive_generation = json.get(driven, ["xd", "generation"], 0).require(Int) ?? 0
  expect(drive_generation > xd_generation, f"the xd-drive generation {drive_generation} did not advance past {xd_generation}")?
  expect(json.get(driven, ["xd", "submitted"], null) == false, "xd-drive submitted again")?
  expect(!(lease2.exists() ?? false), "the XD lane retained its worktree lease after xd-drive")?
  let usage_all = log_lines(upstream_usage)?
  same_int("the upstream chat requests", usage_all.len(), 7)?
  same("the xd upstream purposes", [at(row, ["kind"]) for row in usage_all[6..7]].join(","), "primary")?
  same("the xd upstream counts", f"{at(usage_all[6], ["prompt_tokens"])}/{at(usage_all[6], ["output_tokens"])}", "12/3")?

  # D. Isolation: nothing outside the namespace changed and no denied executable ran.
  expect(!(trap_log.exists() ?? false), f"a denied executable ran: {(trap_log.read_text() ?? "").trim()}")?
  let production_after = fingerprint(production_journal)?
  same("the production bridge journal", production_after.join("\n"), production_before.join("\n"))?
  same("the source policy", (repo / "tools/policy/policy_data.xsh").read_bytes()?.sha256().hex(), policy_before)?
  same("the source harnesses.json", (repo / "harnesses.json").read_bytes()?.sha256().hex(), harnesses_before)?
  let final_status = wait_terminal(checkout, repository, id, overlay, drop)?
  same("the worker status after the run", at(final_status, ["state"]), "succeeded")?

  var source_map: Map[Any] = {}
  var isolated_map: Map[Any] = {}
  for name in SWITCH_STATES {
    source_map[name] = switch_copy(source_switches, name)
    isolated_map[name] = switch_copy(isolated, name)
  }
  let sealed = sealed_names(fx_home, xfx_session)?
  let turn1_usage_text = f"{at(receipt1, ["usage", "inputTokens"])}/{at(receipt1, ["usage", "outputTokens"])}"
  let turn2_usage_text = f"{at(receipt2, ["usage", "inputTokens"])}/{at(receipt2, ["usage", "outputTokens"])}"
  let turn3_usage_text = f"{at(receipt3, ["usage", "inputTokens"])}/{at(receipt3, ["usage", "outputTokens"])}"
  let summary: Map[Any] = {
    fixture: "xfx-replacement", namespace: ns.display(), home: home.display(), repository: repository.display(),
    worktree: work.display(), xd_worktree: work2.display(),
    source_switches: source_map, isolated_switches: isolated_map,
    archive_target: target, archive_size: xfx_size, archive_sha256: xfx_digest, runtime: RUNTIME,
    worker_session: id, xfx_session: xfx_session, fx_home: fx_home.display(),
    plan_kind: at(record1, ["plan", "kind"]), primary_backend: at(checked, ["primary", "backend"]),
    fallback_backend: at(checked, ["fallback", "backend"]), primary_available: at(checked, ["primary", "available"]),
    turn1_usage: turn1_usage_text, turn2_usage: turn2_usage_text, turn3_usage: turn3_usage_text,
    usage_rows_primary: raw.primary, usage_rows_compaction: raw.compaction, usage_rows_auxiliary: raw.auxiliary,
    prompt_tokens_total: raw.prompt, output_tokens_total: raw.output,
    observed_primary: seen3.primary, observed_compaction: seen3.compaction,
    observed_prompt_tokens: seen3.prompt, observed_output_tokens: seen3.output,
    observed_compaction_entries: seen3.compaction_entries, observed_summary_entries: seen3.summary_entries,
    sealed_segments: sealed, active_log_bytes: active_bytes, sealed_bytes: sealed_bytes,
    journal_records: raw.records,
    upstream_worker_prompt_tokens: worker_prompt, upstream_worker_output_tokens: worker_output, upstream_chat_requests: usage_all.len(),
    trap_log_absent: true, trap_resolution: resolved.out.trim(), worker_path: worker_path,
    xd_session: xd_session, xd_worker_session: xd_id, xd_generation: xd_generation, xd_drive_generation: drive_generation,
    xd_status: "done", xd_store: xd_store.display(),
    receipt_turn1: output1, receipt_turn2: output2, receipt_turn3: output3,
    lease_released: true, production_journal_unchanged: true, source_checkout_unchanged: true,
    harnesses_sha256: harnesses_before, policy_sha256: policy_before,
  }
  (ns / "summary.json").write(json.encode(summary, pretty: true)? + "\n", mode: 0o600)?
  print (json.encode(summary)?)
  Ok(())
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    io.write_stderr(f"fx-replacement: {failure.message}\n")?
    exit 1
  }
}
