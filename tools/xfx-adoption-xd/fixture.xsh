##! Builds an isolated XFX/XD durable-lane namespace under <repo>/.work/tmp, drives the real usr bridge
##! `xd-run`/`xd-drive` entrypoint through the real XFX xd_driver and XD store with a scripted loopback
##! upstream, and proves the default-off gate, admission, lease, session record, receipt, outside
##! observation and claim refusal.

use bridge_checkout
use xsh_test

error FixtureError = Failed(message: Str)

const DROP = ["OPENROUTER_API_KEY", "VERCEL_TOKEN_PASS_API_KEY", "AI_GATEWAY_API_KEY", "OPENCODE_API_KEY", "USR_CONTRIBUTOR_MODE",
  "USR_BRIDGE_OWNER_ID", "USR_BRIDGE_OWNER_GENERATION", "XFX_STATE_HOME", "XD_STATE_HOME", "XDG_RUNTIME_DIR", "XFX_MODULES"]
const TOKEN = "opencode-go-token-canary-7f3a"
const MODEL = "deepseek-v4.1-flash"
const TEXT = "PROOF fixture\nACCEPTANCE: met"
const BASE_URL = "baseUrl: \"https://opencode.ai/inference/go/openai/v1\""
const SESSION_FILE = rx"^usrw_[a-f0-9-]{36}\.json$"
const SESSION_ID = rx"^usrw_[a-f0-9-]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$"
const XD_SESSION = rx"^[0-9a-f]{32}$"
const OPENCODE = r"""#!/bin/sh
case "$*" in
  "auth export opencode") printf '%s' '{"opencode":{"active":true,"value":{"access":"opencode-go-token-canary-7f3a"}}}' ;;
  *) exit 1 ;;
esac
"""
const UPSTREAM = r"""##! Scripted loopback OpenAI chat-completions upstream for the usr XFX/XD durable fixture.
##!
##!   xsh upstream.xsh PLAN PORT_FILE LOG_FILE
##!
##! PLAN holds text, inputs, outputs, count and hold. While HOLD exists the reply waits, so a concurrent
##! claim can be tried against a held drive call. Nothing here reads a secret or reaches the network.

use bytes
use json
use net

type Plan = {text: Str, inputs: Int, outputs: Int, count: Int, hold: Str}

proc at(value: Any, place: List[Any]) -> Str {
  let found = json.get(value, place, null)
  if found is Str { found } else if found == null { "" } else { json.encode(found) ?? "" }
}

proc sse(model: Str, plan: Plan) -> Result[Str, Error] {
  let rows: List[Any] = [
    {id: "chat-local", model: model, choices: [{index: 0, delta: {role: "assistant", content: plan.text}, finish_reason: null}]},
    {id: "chat-local", model: model, choices: [{index: 0, delta: {}, finish_reason: "stop"}]},
    {id: "chat-local", model: model, choices: [], usage: {prompt_tokens: plan.inputs, completion_tokens: plan.outputs, total_tokens: plan.inputs + plan.outputs}},
  ]
  Ok([f"data: {json.encode(row)?}" for row in rows].join("\n\n") + "\n\ndata: [DONE]\n\n")
}

proc serve_one(listener: TcpListener, plan: Plan, log: Path) -> Result[Bool, Error] {
  let accepted = listener.accept(timeout: 60s)
  let conn = match accepted {
    Ok(found) => found
    Err(_) => { return Ok(false) }
  }
  var raw = b""
  while net.parse_request_head(raw)? == null {
    let part = conn.recv(8192, timeout: 10s)?
    if part.is_empty() { return Ok(false) }
    raw = bytes.concat([raw, part])
  }
  guard let head = net.parse_request_head(raw)? else { fail "missing request head" }
  let sizes = [h.value.parse_int() ?? 0 for h in head.headers if h.name.lower() == "content-length"]
  let want = if sizes.is_empty() { 0 } else { sizes[0] }
  var body = raw[head.consumed..]
  while body.len() < want {
    let part = conn.recv(8192, timeout: 10s)?
    if part.is_empty() { break }
    body = bytes.concat([body, part])
  }
  let authorization = head.headers |> any { |h| h.name.lower() == "authorization" and h.value.trim() != "" }
  let content_type = head.headers |> any { |h| h.name.lower() == "content-type" and "application/json" in h.value.lower() }
  var model = ""
  match json.decode(body.utf8() ?? "") {
    Ok(value) => { model = at(value, ["model"]) }
    Err(_) => ()
  }
  if plan.hold != "" {
    let deadline = time.now() + 90000
    while (fp"{plan.hold}".exists() ?? false) and time.now() < deadline {
      let _ = time.sleep(20ms)
    }
  }
  let line = {method: head.method, target: head.target, model: model, authorization: authorization, content_type: content_type, body_len: body.len()}
  let existing = log.read_text() ?? ""
  log.write(existing + json.encode(line)? + "\n", mode: 0o600)
  let reply = bytes.from_text(sse(model, plan)?)
  let response_head = f"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: {reply.len()}\r\nConnection: close\r\n\r\n"
  let _ = conn.send(bytes.concat([bytes.from_text(response_head), reply]), timeout: 10s)
  let _ = conn.close()
  Ok(true)
}

match args {
  [plan_path, port_path, log_path] => {
    let plan = json.decode(fp"{plan_path}".read_text()?)?.require(Plan)?
    let listener = net.listen("127.0.0.1", 0)?
    fp"{port_path}".write(f"{listener.port}\n", mode: 0o600)?
    fp"{log_path}".write("", mode: 0o600)?
    for _ in range(plan.count) {
      match serve_one(listener, plan, fp"{log_path}") {
        Ok(more) => { if !more { break } }
        Err(failure) => {
          eprint f"xd-upstream: {failure.message}"
          exit 1
        }
      }
    }
    exit 0
  }
  else => {
    eprint "usage: upstream.xsh PLAN PORT LOG"
    exit 2
  }
}
"""

pure failed(message: Str) -> Error {
  FixtureError.Failed(message)
}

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

proc sessions_in(state: Path) -> Result[List[Str], Error] {
  if !(state.exists() ?? false) { return Ok([]) }
  let names = [entry.name for entry in fs.children(state)? if SESSION_FILE.matches(entry.name)]
  Ok(names |> sort)
}

proc lease_of(state: Path, worktree: Str) -> Path {
  state / f".active-worktree-{bytes.from_text(worktree).sha256().hex()}"
}

proc main() -> Result[Unit, Error] {
  if args.len() < 2 { return Err(failed("usage: fixture.xsh REPO NAMESPACE")) }
  let repo = fp"{args[0]}".resolve()?
  let xfx_src = fp"{env.get("XFX_SRC")?}".resolve()?
  let xd_src = fp"{env.get("XD_SRC")?}".resolve()?
  let modules = env.get_or("XFX_MODULES", "") ?? ""
  let base = repo / ".work/tmp"
  base.mkdir(parents: true)?
  let base_real = base.resolve()?
  let ns = fp"{args[1]}".resolve()?
  expect(ns.display().starts_with(base_real.display() + "/"), f"namespace must be beneath {base_real.display()}/")?
  let initial_entries = [entry.name for entry in fs.children(ns)?]
  expect(initial_entries.is_empty(), "namespace must be an empty directory")?

  let common = bridge_checkout.git(repo, ["rev-parse", "--path-format=absolute", "--git-common-dir"])?
  let production_journal = fp"{common}".parent() / ".work/worker-bridge"
  let production_before = fingerprint(production_journal)?
  let policy_before = (repo / "tools/policy/policy_data.xsh").read_bytes()?.sha256().hex()
  let harnesses_before = (repo / "harnesses.json").read_bytes()?.sha256().hex()

  let home = ns / "home"
  let tmp = ns / "tmp"
  let inputs = ns / "input"
  let checkout = ns / "checkout"
  let repository = home / "repository"
  let work = repository / ".work/wt/lane"
  let state = repository / ".work/worker-bridge"
  let cache = ns / "cache/usr-xsh"
  let bin = home / ".local/bin"
  for directory in [
    home, tmp, inputs, checkout, repository, repository / ".work/wt", cache, bin,
    home / ".local/state/xfx", home / ".local/state/xd", home / ".cache",
  ] {
    directory.mkdir(parents: true)?
    directory.chmod(0o700)
  }
  (home / ".xfx-xd-namespace").write("isolated\n", mode: 0o600)?

  let triple = host_triple()?
  let digest = runtime_digest(repo, triple)?
  var active = env.get_or("XFX_XD_RUNTIME_CACHE", "") ?? ""
  if active == "" {
    let caller_home = env.get("HOME")?
    let xdg = env.get_or("XDG_CACHE_HOME", f"{caller_home}/.cache") ?? f"{caller_home}/.cache"
    active = f"{xdg}/usr-xsh"
  }
  let source_product = fp"{active}/{digest}"
  expect(source_product.exists() ?? false, f"pinned XSH runtime is not installed at {source_product}; run one pinned XSH command first")?
  let product = cache / digest
  source_product.copy(to: product)?
  product.chmod(0o700)?

  bridge_checkout.install(repo, checkout)?
  # The shipped candidate on this branch enables xfx and xfx-worker; the copied checkout starts from them off
  # so the default-off gate below is exercised on any harnesses.json.
  var copied = json.read(checkout / "harnesses.json")?.require(Map[Any])?
  copied = copied.set("xfx", false)
  copied = copied.set("xfx-worker", false)
  (checkout / "harnesses.json").write(json.encode(copied)?)?
  xsh_test.write_exec(bin / "opencode", OPENCODE)?
  xsh_test.write_exec(home / "upstream.xsh", UPSTREAM)?

  let runtime = applet.current_exe()?
  let plan_path = inputs / "upstream-plan.json"
  plan_path.write(json.encode({text: TEXT, inputs: 12, outputs: 3, count: 4, hold: f"{ns}/hold"})?, mode: 0o600)?
  let port_path = ns / "upstream.port"
  let log_path = ns / "upstream.log"
  let up_out = ns / "upstream.out"
  let up_err = ns / "upstream.err"
  let upstream = spawn process.command_argv(runtime.display(), [runtime.display(), f"{home}/upstream.xsh", plan_path.display(), port_path.display(), log_path.display()],
                                           cwd: home, stdin: p"/dev/null", stdout: up_out, stderr: up_err)?
  defer { let _ = upstream.cancel(signal: "TERM", kill_after: 2s) }
  var port = 0
  for _ in range(500) {
    let text = (port_path.read_text() ?? "").trim()
    if text != "" { port = text.parse_int() ?? 0 }
    break when port > 0
    let gone = process.wait_timeout([upstream], 0ms)?
    if gone != null {
      let detail = up_err.read_text() ?? ""
      return Err(failed(f"the upstream server exited: {detail}"))
    }
    time.sleep(10ms)?
  }
  expect(port > 0, "the upstream server did not start")?

  let policy = checkout / "tools/policy/policy_data.xsh"
  let wanted = f"baseUrl: \"http://127.0.0.1:{port}/v1\""
  let updated = (policy.read_text()?).replace(BASE_URL, with: wanted)
  expect(wanted in updated, f"{policy} did not take the loopback base URL")?
  policy.write(updated)?

  let _ = bridge_checkout.git(repository, ["init", "-q", "."])?
  (repository / ".gitignore").write(".work/\n")?
  (repository / "README").write("XFX/XD durable fixture repository\n")?
  let _ = bridge_checkout.git(repository, ["add", "."])?
  let _ = bridge_checkout.git(repository, ["commit", "-qm", "init"])?
  let _ = bridge_checkout.git(repository, ["worktree", "add", "-qb", "lane-a", work.display()])?
  let base_revision = bridge_checkout.git(work, ["rev-parse", "HEAD"])?

  let scope_path = inputs / "scope.json"
  scope_path.write(json.encode({
    base_revision: base_revision, writable_paths: ["src/"], acceptance_proof: "fixture durable lane meets its acceptance",
    attempt_limit: 1, stop_on: "scope expansion; new dependency",
  })?, mode: 0o600)?
  let brief_path = inputs / "brief.txt"
  brief_path.write("XFX/XD durable fixture task\n", mode: 0o600)?

  var overlay: Map[Str] = {
    HOME: home.display(), TMPDIR: tmp.display(), SYNC_XSH_CACHE: cache.display(),
    XDG_CACHE_HOME: f"{home}/.cache", XDG_STATE_HOME: f"{home}/.local/state",
    USR_ADMISSION: "off", USR_BRIDGE_PARENT_ID: "xd-xd-fixture",
    PATH: f"{bin.display()}:{env.get_or("PATH", "/usr/bin:/bin") ?? "/usr/bin:/bin"}",
  }
  if modules != "" { overlay["XFX_MODULES"] = modules }
  let drop = [name for name in [@bridge_checkout.MARKERS, @DROP] if name not in overlay]
  let store = home / ".local/state/xd/fleet.sqlite"
  let run_words = ["xd-run", work.display(), "Lane", "worker", scope_path.display(), brief_path.display(),
                   "--xfx-src", xfx_src.display(), "--xd-src", xd_src.display()]

  let refused = bridge(checkout, repository, run_words, overlay, drop)?
  if refused.code != 1 { return Err(failed(f"the default-off xd-run must exit 1, got {refused.code}: {refused.out}{refused.err}")) }
  expect("opt-in behind xfx-worker" in refused.err, f"the default-off refusal message is missing: {refused.err}")?
  expect(!(state.exists() ?? false), "the default-off refusal created the bridge state directory")?
  expect(!(store.exists() ?? false), "the default-off refusal created the XD store")?

  let harnesses = checkout / "harnesses.json"
  var switches = json.decode(harnesses.read_text()?)?.require(Map[Any])?
  switches["xfx"] = true
  switches["xfx-worker"] = true
  harnesses.write(json.encode(switches)?)?

  let started = bridge(checkout, repository, run_words, overlay, drop)?
  if started.code != 0 { return Err(failed(f"xd-run failed ({started.code}): {started.out}{started.err}")) }
  let answer = json.decode(started.out)?.require(Map[Any])?
  same("xd-run status", at(answer, ["status"]), "admitted")?
  same("xd-run backend", at(answer, ["backend"]), "xd")?
  same("xd-run report status", at(answer, ["xd", "status"]), "done")?
  same("xd-run report verdict", at(answer, ["xd", "verdict"]), "completed")?
  same("xd-run store", at(answer, ["xd", "store"]), store.display())?
  let id = at(answer, ["session_id"])
  expect(SESSION_ID.matches(id), f"session id: {id}")?
  let generation = json.get(answer, ["xd", "generation"], 0).require(Int) ?? 0
  expect(generation >= 1, "xd generation")?
  expect(json.get(answer, ["xd", "submitted"], null) == true, "xd-run must submit the root task")?
  let record_path = state / f"{id}.json"
  let receipt_path = state / f"{id}.xd.json"
  let record = json.read(record_path)?.require(Map[Any])?
  same("record id", at(record, ["id"]), id)?
  expect(json.get(record, ["schema_version"], null) == 5, "record schema_version")?
  same("record cwd", at(record, ["cwd"]), work.display())?
  same("record title", at(record, ["title"]), "Lane")?
  same("record task", at(record, ["task"]), "XFX/XD durable fixture task\n")?
  same("record tier", at(record, ["tier"]), "worker")?
  same("record backend", at(record, ["backend"]), "xd")?
  same("record lane branch", at(record, ["lane_branch"]), "lane-a")?
  same("record admitting parent", at(record, ["admitting_parent"]), "xd-xd-fixture")?
  expect(json.get(record, ["owner"], null) == null, "a CLI admission must not record an owner")?
  expect(json.get(record, ["attempts"], null) == 1, "record attempts")?
  same("plan kind", at(record, ["plan", "kind"]), "xfx-fallback")?
  same("plan xfx provider", at(record, ["plan", "xfx", "provider"]), "opencode-go")?
  same("plan xfx model", at(record, ["plan", "xfx", "model"]), MODEL)?
  same("plan xfx effort", at(record, ["plan", "xfx", "effort"]), "high")?
  same("plan xfx runtime", at(record, ["plan", "xfx", "runtimeVersion"]), "0.0.21")?
  same("execution kind", at(record, ["execution", "kind"]), "xd")?
  same("execution executor", at(record, ["execution", "executor"]), "xfx")?
  same("execution selection", at(record, ["execution", "xd", "store"]), store.display())?
  same("xd store", at(record, ["execution", "xd", "store"]), store.display())?
  same("xd home", at(record, ["execution", "xd", "home"]), f"{home}/.local/state/xfx")?
  same("xd report path", at(record, ["execution", "xd", "report"]), receipt_path.display())?
  let xd_session = at(record, ["execution", "xd", "session"])
  expect(XD_SESSION.matches(xd_session), f"xd session: {xd_session}")?
  same("xd task", at(record, ["execution", "xd", "task"]), f"usr-{xd_session}")?
  same("xd status", at(record, ["execution", "xd", "status"]), "done")?
  same("xd verdict", at(record, ["execution", "xd", "verdict"]), "completed")?
  expect(json.get(record, ["execution", "xd", "generation"], null) == generation, "record generation")?
  expect(json.get(record, ["execution", "xd", "submitted"], null) == true, "record submitted")?
  expect(json.get(record, ["execution", "xd", "owner_pid"], null) == null, "record owner pid cleared")?
  expect(json.get(record, ["execution", "xd", "error"], null) == null, "record error cleared")?
  expect(json.get(record, ["execution", "xd", "due"], null) == null, "record due")?
  expect(json.get(record, ["execution", "xd", "point"], null) == null, "record point")?
  same_int("record mode", fs.stat(record_path, follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  expect(receipt_path.exists() ?? false, "the receipt file is missing")?
  same_int("receipt mode", fs.stat(receipt_path, follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  let receipt = json.read(receipt_path)?.require(Map[Any])?
  same("receipt session", at(receipt, ["session_id"]), id)?
  same("receipt store", at(receipt, ["store"]), store.display())?
  same("receipt xd session", at(receipt, ["xd_session"]), xd_session)?
  same("receipt task", at(receipt, ["task"]), f"usr-{xd_session}")?
  same("receipt status", at(receipt, ["status"]), "done")?
  same("receipt verdict", at(receipt, ["verdict"]), "completed")?
  same("receipt outcome stop", at(receipt, ["outcome", "stop"]), "end_turn")?
  same("receipt outcome text", at(receipt, ["outcome", "text"]), TEXT)?
  same("receipt outcome session", at(receipt, ["outcome", "session"]), xd_session)?
  expect(json.get(receipt, ["generation"], null) == generation, "receipt generation")?

  let xfx_home = home / ".local/state/xfx"
  for name in ["checkpoint.json", "request.json", "outcome.json"] {
    expect((xfx_home / f"sessions/v2/{xd_session}/{name}").exists() ?? false, f"the XFX compact store lacks {name}")?
  }
  expect(store.exists() ?? false, "the XD store is missing")?
  same_int("store mode", fs.stat(store, follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  expect(!(fp"{store}.wake".exists() ?? false), "the XD gate wake socket was left behind")?
  let lease = lease_of(state, work.display())
  expect(!(lease.exists() ?? false), "the worktree lease remains after the drive call")?
  expect(!((state / f"{id}.json.lock").exists() ?? false), "the session lock remains after the drive call")?
  let names = ([entry.name for entry in fs.children(state)?] |> sort)
  same("state entries", json.encode(names)?, json.encode([f"{id}.json", f"{id}.xd.json"] |> sort)?)?
  same("worktree clean", bridge_checkout.git(work, ["status", "--porcelain", "--untracked-files=all"])?, "")?

  let requests = [json.decode(line)? for line in (log_path.read_text() ?? "").split("\n") if line.trim() != ""]
  same_int("upstream requests", requests.len(), 1)?
  same("upstream method", at(requests[0], ["method"]), "POST")?
  same("upstream target", at(requests[0], ["target"]), "/v1/chat/completions")?
  same("upstream model", at(requests[0], ["model"]), MODEL)?
  expect(json.get(requests[0], ["authorization"], null) == true, "the proxy did not authorize the upstream request")?
  expect(json.get(requests[0], ["content_type"], null) == true, "the upstream request lacks its JSON content type")?
  for text in [record_path.read_text()?, receipt_path.read_text()?, log_path.read_text()?, (xfx_home / f"sessions/v2/{xd_session}/request.json").read_text()?] {
    expect(!(TOKEN in text), "the provider token leaked into bridge or XFX records")?
  }

  (ns / "hold").write("hold\n", mode: 0o600)?
  let async_out = ns / "held.out"
  let async_err = ns / "held.err"
  let launcher = bridge_checkout.launcher(checkout)
  let child = spawn process.command_argv(launcher, [launcher, @run_words], cwd: repository, env: encoded(overlay), env_clear: true,
                                         stdin: p"/dev/null", stdout: async_out, stderr: async_err)?
  var held = false
  for _ in range(1500) {
    if (lease.exists() ?? false) and (sessions_in(state)?.len() ?? 0) == 2 {
      held = true
      break
    }
    let gone = process.wait_timeout([child], 0ms)?
    if gone != null { break }
    time.sleep(20ms)?
  }
  if !held {
    let _ = child.cancel(signal: "KILL", kill_after: 2s)
    let detail = async_err.read_text() ?? ""
    return Err(failed(f"the held xd-run did not claim the worktree: {detail}"))
  }
  let held_names = [name for name in sessions_in(state) ?? [] if name != f"{id}.json"]
  if held_names.len() != 1 {
    let _ = child.cancel(signal: "KILL", kill_after: 2s)
    return Err(failed(f"expected one held session record, found {held_names.join(", ")}"))
  }
  let held_during = held_names[0].replace(".json", with: "")
  let second_drive = bridge(checkout, repository, ["xd-drive", repository.display(), held_during, "--xfx-src", xfx_src.display(), "--xd-src", xd_src.display()], overlay, drop)?
  if second_drive.code != 1 {
    let _ = child.cancel(signal: "KILL", kill_after: 2s)
    return Err(failed(f"a concurrent xd-drive on a live owner must exit 1, got {second_drive.code}: {second_drive.out}{second_drive.err}"))
  }
  expect("A durable XD drive is already running" in second_drive.err, f"the concurrent xd-drive refusal: {second_drive.err}")?
  let refused_cancel = bridge(checkout, repository, ["cancel", repository.display(), held_during], overlay, drop)?
  if refused_cancel.code != 1 {
    let _ = child.cancel(signal: "KILL", kill_after: 2s)
    return Err(failed(f"cancel on an XD lane must refuse, got {refused_cancel.code}: {refused_cancel.out}{refused_cancel.err}"))
  }
  expect("durable XD task is driven by xd-drive" in refused_cancel.err, f"the XD cancel refusal: {refused_cancel.err}")?
  let taken = bridge(checkout, repository, run_words, overlay, drop)?
  if taken.code != 1 { return Err(failed(f"a concurrent xd-run on a leased worktree must exit 1, got {taken.code}: {taken.out}{taken.err}")) }
  expect("Worktree already has active worker" in taken.err, f"the concurrent refusal must name the lease: {taken.err}")?
  same_int("sessions after refused duplicate", sessions_in(state)?.len() ?? -1, 2)?
  let release = ns / "hold"
  release.remove()?
  let waited = process.wait_timeout([child], time.millis(180000))?
  guard let finished = waited else {
    let _ = child.cancel(signal: "KILL", kill_after: 2s)
    return Err(failed("the held xd-run did not finish"))
  }
  let held_code = if finished.status.signaled() { 0 - finished.status.signal_number()? } else { finished.status.exit_code()? }
  if held_code != 0 {
    let detail = async_err.read_text() ?? ""
    return Err(failed(f"the held xd-run failed ({held_code}): {detail}"))
  }
  let held_answer = json.decode(async_out.read_text()?)?.require(Map[Any])?
  let held_id = at(held_answer, ["session_id"])
  expect(held_id != id and SESSION_ID.matches(held_id), f"held session id: {held_id}")?
  same("held status", at(held_answer, ["status"]), "admitted")?
  same("held report status", at(held_answer, ["xd", "status"]), "done")?
  expect(!(lease.exists() ?? false), "the held worktree lease remains after the drive call")?
  same_int("sessions after held run", sessions_in(state)?.len() ?? -1, 2)?

  let drive_words = ["xd-drive", repository.display(), id, "--xfx-src", xfx_src.display(), "--xd-src", xd_src.display()]
  let driven = bridge(checkout, repository, drive_words, overlay, drop)?
  if driven.code != 0 { return Err(failed(f"xd-drive failed ({driven.code}): {driven.out}{driven.err}")) }
  let driven_answer = json.decode(driven.out)?.require(Map[Any])?
  same("xd-drive status", at(driven_answer, ["status"]), "driven")?
  same("xd-drive report status", at(driven_answer, ["xd", "status"]), "done")?
  same("xd-drive report verdict", at(driven_answer, ["xd", "verdict"]), "completed")?
  let drive_generation = json.get(driven_answer, ["xd", "generation"], 0).require(Int) ?? 0
  expect(drive_generation > generation, f"xd-drive generation {drive_generation} did not advance past {generation}")?
  expect(json.get(driven_answer, ["xd", "submitted"], null) == false, "xd-drive must not submit again")?
  expect(!(lease.exists() ?? false), "the worktree lease remains after xd-drive")?
  let updated_receipt = json.read(receipt_path)?.require(Map[Any])?
  expect(json.get(updated_receipt, ["generation"], null) == drive_generation, "the receipt did not record the drive generation")?
  same_int("upstream requests after xd-drive", ([line for line in (log_path.read_text() ?? "").split("\n") if line.trim() != ""]).len(), 2)?
  let mismatch = bridge(checkout, repository, ["xd-drive", repository.display(), id, "--store", f"{ns}/other.sqlite",
                                               "--xfx-src", xfx_src.display(), "--xd-src", xd_src.display()], overlay, drop)?
  if mismatch.code != 1 { return Err(failed(f"xd-drive with a different store must exit 1, got {mismatch.code}")) }
  expect("bound to store" in mismatch.err, f"xd-drive store mismatch refusal: {mismatch.err}")?

  let status_run = bridge(checkout, repository, ["status", repository.display(), id], overlay, drop)?
  if status_run.code != 0 { return Err(failed(f"status failed ({status_run.code}): {status_run.err}")) }
  let status_answer = json.decode(status_run.out)?.require(Map[Any])?
  same("status state", at(status_answer, ["state"]), "succeeded")?
  same("status acceptance", at(status_answer, ["acceptance_claim"]), "met")?
  same("status backend", at(status_answer, ["backend"]), "xd")?
  same("status xd status", at(status_answer, ["xd", "status"]), "done")?
  same("status xd verdict", at(status_answer, ["xd", "verdict"]), "completed")?
  same("status xd store", at(status_answer, ["xd", "store"]), store.display())?
  expect(json.get(status_answer, ["xd", "generation"], null) == drive_generation, "status xd generation")?
  let inspect_run = bridge(checkout, repository, ["inspect", repository.display(), id], overlay, drop)?
  if inspect_run.code != 0 { return Err(failed(f"inspect failed ({inspect_run.code}): {inspect_run.err}")) }
  let snapshot = json.decode(inspect_run.out)?.require(Map[Any])?
  same("inspect execution state", at(snapshot, ["execution_state"]), "succeeded")?
  same("inspect backend", at(snapshot, ["backend"]), "xd")?
  same("inspect acceptance", at(snapshot, ["acceptance_claim"]), "met")?

  let module_path = if modules != "" { f"{xd_src}:{modules}" } else { xd_src.display() }
  let observe_overlay: Map[Str] = {
    HOME: home.display(), TMPDIR: tmp.display(), SYNC_XSH_CACHE: cache.display(), XSH_MODULE_PATH: module_path, XSH_PREPARED_CACHE: "off",
  }
  let observed = xsh_test.exec([runtime.display(), f"{xd_src}/xd.xsh", "observe", store.display(), "--jsonl"], home,
                               overlay: observe_overlay, drop: drop, limit: 60s)?
  if observed.code != 0 { return Err(failed(f"xd.xsh observe failed ({observed.code}): {observed.err}")) }
  var observe_hits = 0
  for line in observed.out.split("\n") {
    if line.trim() == "" { continue }
    let element = json.decode(line)?.require(Map[Any])?
    if at(element, ["task_id"]) == f"usr-{xd_session}" {
      observe_hits += 1
      same("observe kind", at(element, ["kind"]), "xfx.turn")?
      same("observe phase", at(element, ["phase"]), "done")?
      same("observe verdict", at(element, ["verdict"]), "completed")?
      let effects: List[Any] = json.get(element, ["effects"], []).require(List[Any]) ?? []
      expect(effects.len() == 1, "observe effects count")?
    }
  }
  same_int("observed tasks", observe_hits, 1)?
  expect(!(lease.exists() ?? false), "outside observation took the worktree lease")?

  let production_after = fingerprint(production_journal)?
  same("production bridge journal", production_after.join("\n"), production_before.join("\n"))?
  same("source policy", (repo / "tools/policy/policy_data.xsh").read_bytes()?.sha256().hex(), policy_before)?
  same("source harnesses", (repo / "harnesses.json").read_bytes()?.sha256().hex(), harnesses_before)?

  let summary: Map[Any] = {
    fixture: "xfx-xd", namespace: ns.display(), home: home.display(), repository: repository.display(), worktree: work.display(),
    state_directory: state.display(), store: store.display(), session_id: id, held_session_id: held_id, xd_session: xd_session,
    generation: generation, drive_generation: drive_generation, observed_tasks: observe_hits, upstream_requests: 2,
    default_off_refused: true, concurrent_refused: true, lease_released: true, source_checkout_unchanged: true,
    production_journal_unchanged: true, record: record_path.display(), receipt: receipt_path.display(),
  }
  (ns / "summary.json").write(json.encode(summary, pretty: true)? + "\n", mode: 0o600)?
  print (json.encode(summary)?)
  Ok(())
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    io.write_stderr(f"fx-xd: {failure.message}\n")?
    exit 1
  }
}
