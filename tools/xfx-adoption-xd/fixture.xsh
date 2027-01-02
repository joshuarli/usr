##! Builds an isolated XFX/XD durable-lane namespace under <repo>/.work/tmp, drives the real usr bridge
##! `xd-run`/`xd-drive` entrypoint through the real XFX xd_driver and XD store with a scripted loopback
##! upstream, and proves the default-off gate, admission, lease, session record, receipt, outside
##! observation and claim refusal.

use bridge_checkout
use xsh_test

error FixtureError = Failed(message: Str)

const DROP = ["OPENROUTER_API_KEY", "VERCEL_TOKEN_PASS_API_KEY", "AI_GATEWAY_API_KEY", "OPENCODE_API_KEY", "USR_CONTRIBUTOR_MODE",
  "USR_BRIDGE_OWNER_ID", "USR_BRIDGE_OWNER_GENERATION", "XFX_STATE_HOME", "XD_STATE_HOME", "XDG_RUNTIME_DIR", "XFX_MODULES", "USR_XD_DELEGATE"]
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

type Delegate = {
  source: Path, xd_src: Path, xfx_src: Path, modules: Str, home: Path, tmp: Path, ns: Path, inputs: Path, checkout: Path,
  repository: Path, work: Path, state: Path, store: Path, runtime: Path, cache: Path, base_revision: Str,
  scope_path: Path, brief_path: Path, overlay: Map[Str], drop: List[Str], launcher: Str,
}

proc as_object(value: Any) -> Map[Any]? {
  if let Ok(found) = value.require(Map[Any]) { return found }
  null
}

proc read_json_or_null(location: Path) -> Any {
  if !(location.exists() ?? false) { return null }
  match json.read(location) {
    Ok(value) => value,
    Err(_) => null
  }
}

proc pid_alive(pid: Int) -> Bool {
  match process.kill(pid, signal: "0") {
    Ok(_) => true,
    Err(failure) => failure.errno == 1
  }
}

proc wait_pid_gone(pid: Int, limit_ms: Int) -> Result[Unit, Error] {
  let deadline = time.now() + limit_ms
  loop {
    if !pid_alive(pid) { return Ok(()) }
    if time.now() >= deadline { return Err(failed(f"process {pid} still runs")) }
    time.sleep(20ms)?
  }
  Ok(())
}

proc d_bridge(ctx: Delegate, words: List[Str], limit: Duration = 180s) -> Result[xsh_test.Run, Error] {
  bridge(ctx.checkout, ctx.repository, words, ctx.overlay, ctx.drop, limit)
}

proc d_probe(ctx: Delegate, words: List[Str], limit: Duration = 180s) -> Result[Map[Any], Error] {
  let overlay: Map[Str] = {
    HOME: ctx.home.display(), TMPDIR: ctx.tmp.display(), SYNC_XSH_CACHE: ctx.cache.display(),
    XSH_MODULE_PATH: ctx.xd_src.display(), XSH_PREPARED_CACHE: "off",
  }
  let drop = ["USR_XD_DELEGATE", "XD_STATE_HOME", "XFX_STATE_HOME"]
  let ran = xsh_test.exec([ctx.runtime.display(), f"{ctx.source}/tools/xfx-adoption-xd/probe.xsh", @words], ctx.home,
                          overlay: overlay, drop: drop, limit: limit)?
  if ran.code != 0 { return Err(failed(f"the delegation probe {words[0]} failed ({ran.code}): {ran.err}{ran.out}")) }
  Ok(json.decode(ran.out)?.require(Map[Any])?)
}

proc d_try_show(ctx: Delegate, task: Str) -> Any {
  match d_show(ctx, task) {
    Ok(value) => value,
    Err(_) => null
  }
}

proc d_show(ctx: Delegate, task: Str) -> Result[Map[Any], Error] {
  let module_path = if ctx.modules != "" { f"{ctx.xd_src.display()}:{ctx.modules}" } else { ctx.xd_src.display() }
  let overlay: Map[Str] = {
    HOME: ctx.home.display(), TMPDIR: ctx.tmp.display(), SYNC_XSH_CACHE: ctx.cache.display(),
    XSH_MODULE_PATH: module_path, XSH_PREPARED_CACHE: "off",
  }
  let drop = ["USR_XD_DELEGATE", "XD_STATE_HOME", "XFX_STATE_HOME"]
  let ran = xsh_test.exec([ctx.runtime.display(), f"{ctx.xd_src.display()}/xd.xsh", "show", ctx.store.display(), task], ctx.home,
                          overlay: overlay, drop: drop, limit: 60s)?
  if ran.code != 0 { return Err(failed(f"xd.xsh show {task} failed ({ran.code}): {ran.err}")) }
  Ok(json.decode(ran.out)?.require(Map[Any])?)
}

proc d_checkpoint(show: Map[Any]) -> Result[Map[Any], Error] {
  let text = at(show, ["task", "checkpoint"])
  if text == "" { return Err(failed("the XD task has no committed checkpoint")) }
  Ok(json.decode(text)?.require(Map[Any])?)
}

proc d_outcome(show: Map[Any]) -> Result[Map[Any], Error] {
  let text = at(show, ["task", "value"])
  if text == "" { return Err(failed("the XD task has no outcome")) }
  Ok(json.decode(text)?.require(Map[Any])?)
}

proc await_running(state: Path, child: ProcessHandle, known: List[Str], limit_ms: Int) -> Result[Map[Any], Error] {
  let deadline = time.now() + limit_ms
  loop {
    if state.exists() ?? false {
      for entry in fs.children(state)? {
        if SESSION_FILE.matches(entry.name) {
          let id = entry.name.replace(".json", with: "")
          if id not in known {
            if let loaded = as_object(read_json_or_null(entry.path)) {
              if at(loaded, ["execution", "xd", "status"]) == "running" and at(loaded, ["execution", "xd", "worker"]) != "" {
                return Ok(loaded)
              }
            }
          }
        }
      }
    }
    let gone = process.wait_timeout([child], 0ms)?
    if gone != null { return Err(failed("the xd-run ended before it recorded its XD worker")) }
    if time.now() >= deadline { return Err(failed("the xd-run did not record its XD worker in time")) }
    time.sleep(20ms)?
  }
  Err(failed("unreachable"))
}

proc await_performing(ctx: Delegate, task: Str, child: ProcessHandle, limit_ms: Int) -> Result[Unit, Error] {
  let deadline = time.now() + limit_ms
  loop {
    if let show = as_object(d_try_show(ctx, task)) {
      if at(show, ["task", "phase"]) == "performing" { return Ok(()) }
    }
    let gone = process.wait_timeout([child], 0ms)?
    if gone != null { return Err(failed("the xd-run ended before its turn reached the provider effect")) }
    if time.now() >= deadline { return Err(failed("the turn did not reach its provider effect in time")) }
    time.sleep(20ms)?
  }
  Ok(())
}

proc finish_child(child: ProcessHandle, out_path: Path, err_path: Path, label: Str, limit_ms: Int) -> Result[xsh_test.Run, Error] {
  let waited = process.wait_timeout([child], time.millis(limit_ms))?
  guard let finished = waited else { return Err(failed(f"{label} did not finish")) }
  let code = if finished.status.signaled() { 0 - finished.status.signal_number()? } else { finished.status.exit_code()? }
  let out = out_path.read_text() ?? ""
  let err = err_path.read_text() ?? ""
  if code != 0 { return Err(failed(f"{label} failed ({code}): {out}{err}")) }
  Ok(xsh_test.Run(code: code, out: out, err: err))
}

proc delegate_flow(ctx: Delegate) -> Result[Map[Any], Error] {
  var switches = json.read(ctx.checkout / "harnesses.json")?.require(Map[Any])?
  switches = switches.set("xfx", true).set("xfx-worker", true)
  (ctx.checkout / "harnesses.json").write(json.encode(switches)?)?
  let work_real = ctx.work.resolve()?
  let repo_real = ctx.repository.resolve()?
  let lease_name = f"w_{bytes.from_text(work_real.display()).sha256().hex()[..48]}"

  # (b) A refused scope commits the refusal to the lease record and creates no lane.
  let scope_value = json.read(ctx.scope_path)?.require(Map[Any])?
  let bad_scope_path = ctx.inputs / "scope-bad.json"
  bad_scope_path.write(json.encode(scope_value.set("base_revision", "0000000000000000000000000000000000000000"))?, mode: 0o600)?
  let bad_words = ["xd-run", ctx.work.display(), "Refused", "worker", bad_scope_path.display(), ctx.brief_path.display(),
                   "--xfx-src", ctx.xfx_src.display(), "--xd-src", ctx.xd_src.display()]
  let refused_scope = d_bridge(ctx, bad_words)?
  if refused_scope.code != 1 { return Err(failed(f"a refused scope xd-run must exit 1, got {refused_scope.code}: {refused_scope.out}{refused_scope.err}")) }
  expect("differs from HEAD" in refused_scope.err, f"the refused scope message: {refused_scope.err}")?
  let state_after_refusal = if (ctx.state.exists() ?? false) { [entry.name for entry in fs.children(ctx.state)?] } else { [] }
  expect(state_after_refusal.is_empty(), f"a refused scope created bridge state: {state_after_refusal.join(", ")}")?
  let refused_lease = d_checkpoint(d_show(ctx, lease_name)?)?
  same("refused scope lease state", at(refused_lease, ["state"]), "free")?
  expect(json.get(refused_lease, ["holder"], null) == null, "a refused scope kept a holder")?
  expect(json.get(refused_lease, ["target"], null) == null, "a refused scope kept a target")?
  expect(json.get(refused_lease, ["branch"], null) == null, "a refused scope kept a branch")?
  expect("differs from HEAD" in at(refused_lease, ["refused"]), f"the refused lease reason: {at(refused_lease, ["refused"])}")?

  # (c) The claim commits holder, epoch, target, base, writable paths and branch together; (a) one holder per worktree;
  # (d) the worker record launches one detached process with its log and poll deadline.
  let hold = ctx.ns / "hold"
  hold.write("hold\n", mode: 0o600)?
  let held_out = ctx.ns / "delegate-held.out"
  let held_err = ctx.ns / "delegate-held.err"
  let run_words = ["xd-run", ctx.work.display(), "Lane", "worker", ctx.scope_path.display(), ctx.brief_path.display(),
                   "--xfx-src", ctx.xfx_src.display(), "--xd-src", ctx.xd_src.display()]
  let child = spawn process.command_argv(ctx.launcher, [ctx.launcher, @run_words], cwd: ctx.repository, env: encoded(ctx.overlay), env_clear: true,
                                         stdin: p"/dev/null", stdout: held_out, stderr: held_err)?
  defer { let _ = child.cancel(signal: "KILL", kill_after: 2s) }
  let record = await_running(ctx.state, child, [], 60000)?
  let session_id = at(record, ["id"])
  let record_worker = at(record, ["execution", "xd", "worker"])
  let record_epoch = json.get(record, ["execution", "xd", "epoch"], 0).require(Int) ?? 0
  let owner_pid = json.get(record, ["execution", "xd", "owner_pid"], 0).require(Int) ?? 0
  same("record lease", at(record, ["execution", "xd", "lease"]), lease_name)?
  same_int("record epoch", record_epoch, 1)?
  same("record worker", record_worker, f"{lease_name}/w1")?
  expect(owner_pid > 0, "the session record has no owner pid")?
  let held_lease = d_checkpoint(d_show(ctx, lease_name)?)?
  same("held lease state", at(held_lease, ["state"]), "held")?
  same("held lease holder", at(held_lease, ["holder"]), session_id)?
  same_int("held lease epoch", json.get(held_lease, ["epoch"], 0).require(Int) ?? 0, 1)?
  same("held lease target", at(held_lease, ["target"]), repo_real.display())?
  same("held lease base", at(held_lease, ["base"]), ctx.base_revision)?
  same("held lease branch", at(held_lease, ["branch"]), "lane-a")?
  expect(json.encode(json.get(held_lease, ["writable"], null))? == json.encode(["src/"])?, "the held lease writable paths")?
  expect(json.get(held_lease, ["claimed_at"], null) != null, "the held lease has no claimed_at")?
  let worker_show = d_show(ctx, record_worker)?
  same("worker kind", at(worker_show, ["task", "kind"]), "xd.worker")?
  let worker_input = json.decode(at(worker_show, ["task", "input"]))?.require(Map[Any])?
  same("worker input lease", at(worker_input, ["lease"]), lease_name)?
  same("worker input holder", at(worker_input, ["holder"]), session_id)?
  same_int("worker input epoch", json.get(worker_input, ["epoch"], 0).require(Int) ?? 0, 1)?
  same("worker input cwd", at(worker_input, ["cwd"]), work_real.display())?
  same_int("worker input poll", json.get(worker_input, ["poll_ms"], 0).require(Int) ?? 0, 1000)?
  let worker_state = d_checkpoint(worker_show)?
  let worker_pid = json.get(worker_state, ["pid"], 0).require(Int) ?? 0
  let worker_start = json.get(worker_state, ["start"], 0).require(Int) ?? 0
  expect(worker_pid > 0 and worker_start > 0, "the worker record has no launch identity")?
  expect(worker_pid == owner_pid, "the worker pid differs from the session record owner pid")?
  expect(json.get(worker_show, ["task", "due"], null) != null, "the worker record has no poll deadline")?
  let worker_log = fp"{at(worker_input, ["log"])}"
  expect(worker_log.exists() ?? false, "the worker log file is missing")?

  let concurrent = d_bridge(ctx, ["xd-run", ctx.work.display(), "Taken", "worker", ctx.scope_path.display(), ctx.brief_path.display(),
                                  "--xfx-src", ctx.xfx_src.display(), "--xd-src", ctx.xd_src.display()])?
  if concurrent.code != 1 { return Err(failed(f"a concurrent xd-run must exit 1, got {concurrent.code}: {concurrent.out}{concurrent.err}")) }
  expect("Worktree already has active worker" in concurrent.err and session_id in concurrent.err, f"the concurrent claim refusal: {concurrent.err}")?
  same_int("sessions after the concurrent refusal", sessions_in(ctx.state)?.len() ?? -1, 1)?
  let concurrent_drive = d_bridge(ctx, ["xd-drive", ctx.repository.display(), session_id, "--xfx-src", ctx.xfx_src.display(), "--xd-src", ctx.xd_src.display()])?
  if concurrent_drive.code != 1 { return Err(failed(f"a concurrent xd-drive must exit 1, got {concurrent_drive.code}: {concurrent_drive.out}{concurrent_drive.err}")) }
  expect("A durable XD drive is already running" in concurrent_drive.err, f"the concurrent drive refusal: {concurrent_drive.err}")?

  hold.remove()?
  let held_run = finish_child(child, held_out, held_err, "the held xd-run", 120000)?
  let answer = json.decode(held_run.out)?.require(Map[Any])?
  same("xd-run answer status", at(answer, ["status"]), "admitted")?
  same("xd-run answer report status", at(answer, ["xd", "status"]), "done")?
  same("xd-run answer verdict", at(answer, ["xd", "verdict"]), "completed")?
  let settled_record = json.read(ctx.state / f"{session_id}.json")?.require(Map[Any])?
  same("settled record status", at(settled_record, ["execution", "xd", "status"]), "done")?
  same("settled record verdict", at(settled_record, ["execution", "xd", "verdict"]), "completed")?
  same("settled record lease", at(settled_record, ["execution", "xd", "lease"]), lease_name)?
  same("settled record worker", at(settled_record, ["execution", "xd", "worker"]), record_worker)?
  same_int("settled record epoch", json.get(settled_record, ["execution", "xd", "epoch"], 0).require(Int) ?? 0, 1)?
  let receipt_path = ctx.state / f"{session_id}.xd.json"
  expect(receipt_path.exists() ?? false, "the receipt file is missing")?
  let settled_lease = d_checkpoint(d_show(ctx, lease_name)?)?
  same("settled lease state", at(settled_lease, ["state"]), "free")?
  expect(json.get(settled_lease, ["holder"], null) == null, "the settled lease kept a holder")?
  same_int("settled lease epoch", json.get(settled_lease, ["epoch"], 0).require(Int) ?? 0, 1)?
  let settled_worker_show = d_show(ctx, record_worker)?
  same("settled worker verdict", at(settled_worker_show, ["task", "verdict"]), "completed")?
  let settled_worker_outcome = d_outcome(settled_worker_show)?
  same("settled worker phase", at(settled_worker_outcome, ["phase"]), "exited")?
  expect(json.get(settled_worker_outcome, ["exit"], null) == 0, "the settled worker exit status")?
  same("worker exit file", ((fp"{worker_log}.exit".read_text() ?? "").trim()), "0")?
  let settled_names = ([entry.name for entry in fs.children(ctx.state)?] |> sort)
  expect(f"{session_id}.json" in settled_names and f"{session_id}.xd.json" in settled_names, f"settled state entries: {settled_names.join(", ")}")?
  let leftovers = [name for name in settled_names if name.ends_with(".lock") or name.ends_with(".spec.json") or name.ends_with(".knobs.json") or
                   name.ends_with(".owner.out") or name.ends_with(".owner.err") or name.ends_with(".proxy.out") or name.ends_with(".proxy.err") or
                   name.ends_with(".port") or name.ends_with(".admitted")]
  expect(leftovers.is_empty(), f"scratch files remain after the drive: {leftovers.join(", ")}")?

  # Store-level delegation laws on the same real XD store: wrong epoch/holder release ignored, takeover, worker exit
  # status, poll by deadline, Once launch reconciled by identity and identity-checked stop compensation.
  let probe_ran = d_probe(ctx, ["all", ctx.store.display(), ctx.tmp.display()], 180s)?
  expect(at(probe_ran, ["lease_laws"]) == "true" and at(probe_ran, ["takeover"]) == "true" and at(probe_ran, ["worker_exit"]) == "true" and
         at(probe_ran, ["worker_poll"]) == "true" and at(probe_ran, ["launch_reconcile"]) == "true" and
         at(probe_ran, ["stop_identity"]) == "true" and at(probe_ran, ["old_epoch_worker"]) == "true",
         f"the delegation probe summary: {json.encode(probe_ran)?}")?

  # One holder per worktree at the lease record itself: another holder's claim refuses the bridge and creates no lane,
  # and wrong-epoch or wrong-holder release commands are ignored.
  let other = d_probe(ctx, ["claim-worktree", ctx.store.display(), work_real.display(), ctx.base_revision, "lane-a"])?
  let other_epoch = json.get(other, ["epoch"], 0).require(Int) ?? 0
  same("other holder lease", at(other, ["name"]), lease_name)?
  same("other holder", at(other, ["holder"]), "probe-other")?
  same_int("other holder epoch", other_epoch, 2)?
  let taken = d_bridge(ctx, ["xd-run", ctx.work.display(), "Taken", "worker", ctx.scope_path.display(), ctx.brief_path.display(),
                             "--xfx-src", ctx.xfx_src.display(), "--xd-src", ctx.xd_src.display()])?
  if taken.code != 1 { return Err(failed(f"an xd-run on another holder's lease must exit 1, got {taken.code}: {taken.out}{taken.err}")) }
  expect("Worktree already has active worker probe-other" in taken.err, f"the other-holder refusal: {taken.err}")?
  same_int("sessions after the other-holder refusal", sessions_in(ctx.state)?.len() ?? -1, 1)?
  let wrong_epoch = d_probe(ctx, ["try-release", ctx.store.display(), work_real.display(), "probe-other", f"{other_epoch + 1}"])?
  same("wrong epoch release state", at(wrong_epoch, ["state"]), "held")?
  same("wrong epoch release holder", at(wrong_epoch, ["holder"]), "probe-other")?
  same_int("wrong epoch release epoch", json.get(wrong_epoch, ["epoch"], 0).require(Int) ?? 0, other_epoch)?
  let wrong_holder = d_probe(ctx, ["try-release", ctx.store.display(), work_real.display(), session_id, f"{other_epoch}"])?
  same("wrong holder release state", at(wrong_holder, ["state"]), "held")?
  same("wrong holder release holder", at(wrong_holder, ["holder"]), "probe-other")?
  let probe_release = d_probe(ctx, ["release", ctx.store.display(), work_real.display(), "probe-other", f"{other_epoch}"])?
  expect(at(probe_release, ["released"]) == "true", "the probe could not release the lease")?
  same("released probe lease", at(probe_release, ["state"]), "free")?

  # Cancel maps to the worker's compensated stop: the bridge marks the worker and turn task cancelled in the store and
  # the worker record ends cancelled through the identity-checked stop effect.
  hold.write("hold\n", mode: 0o600)?
  let cancel_out = ctx.ns / "delegate-cancel.out"
  let cancel_err = ctx.ns / "delegate-cancel.err"
  let known_before_cancel = sessions_in(ctx.state) ?? []
  let cancel_child = spawn process.command_argv(ctx.launcher, [ctx.launcher, @run_words], cwd: ctx.repository, env: encoded(ctx.overlay), env_clear: true,
                                               stdin: p"/dev/null", stdout: cancel_out, stderr: cancel_err)?
  defer { let _ = cancel_child.cancel(signal: "KILL", kill_after: 2s) }
  let cancel_record = await_running(ctx.state, cancel_child, known_before_cancel, 60000)?
  let cancel_id = at(cancel_record, ["id"])
  let cancel_worker = at(cancel_record, ["execution", "xd", "worker"])
  let cancel_task = at(cancel_record, ["execution", "xd", "task"])
  await_performing(ctx, cancel_task, cancel_child, 60000)?
  let cancelled = d_bridge(ctx, ["cancel", ctx.repository.display(), cancel_id])?
  if cancelled.code != 0 { return Err(failed(f"cancel on a delegate XD lane failed ({cancelled.code}): {cancelled.out}{cancelled.err}")) }
  let cancel_answer = json.decode(cancelled.out)?.require(Map[Any])?
  expect(json.get(cancel_answer, ["interrupted"], null) == true, f"cancel did not interrupt the live worker: {cancelled.out}")?
  expect("XD" in at(cancel_answer, ["note"]), f"the cancel note: {at(cancel_answer, ["note"])}")?
  expect(json.get(d_show(ctx, cancel_worker)?, ["task", "cancelled"], null) == 1, "the worker record was not marked cancelled")?
  expect(json.get(d_show(ctx, cancel_task)?, ["task", "cancelled"], null) == 1, "the turn task was not marked cancelled")?
  hold.remove()?
  let cancel_run = finish_child(cancel_child, cancel_out, cancel_err, "the cancelled xd-run", 120000)?
  let cancel_run_answer = json.decode(cancel_run.out)?.require(Map[Any])?
  same("cancelled answer verdict", at(cancel_run_answer, ["xd", "verdict"]), "cancelled")?
  let cancelled_record = json.read(ctx.state / f"{cancel_id}.json")?.require(Map[Any])?
  same("cancelled record verdict", at(cancelled_record, ["execution", "xd", "verdict"]), "cancelled")?
  let cancelled_worker_show = d_show(ctx, cancel_worker)?
  same("cancelled worker verdict", at(cancelled_worker_show, ["task", "verdict"]), "cancelled")?
  let cancelled_outcome = d_outcome(cancelled_worker_show)?
  same("cancelled worker phase", at(cancelled_outcome, ["phase"]), "stopped")?
  expect(json.get(cancelled_outcome, ["stopped"], null) == true or json.get(cancelled_outcome, ["gone"], null) == true,
         "the cancelled worker was neither stopped nor gone")?
  let cancel_lease = d_checkpoint(d_show(ctx, lease_name)?)?
  same("cancelled lease state", at(cancel_lease, ["state"]), "free")?
  same_int("cancelled lease epoch", json.get(cancel_lease, ["epoch"], 0).require(Int) ?? 0, 3)?

  # Crash recovery: kill the bridge while its worker runs the turn; the detached xd.worker keeps the lease and turn
  # durable, and xd-drive reconciles the worker from the store (exit status from <log>.exit), releases the lease and
  # resumes the turn under a fresh owner and worker. The interrupted provider effect waits for an XD resolve.
  hold.write("hold\n", mode: 0o600)?
  let crash_out = ctx.ns / "delegate-crash.out"
  let crash_err = ctx.ns / "delegate-crash.err"
  let known_before_crash = sessions_in(ctx.state) ?? []
  let crash_child = spawn process.command_argv(ctx.launcher, [ctx.launcher, @run_words], cwd: ctx.repository, env: encoded(ctx.overlay), env_clear: true,
                                              stdin: p"/dev/null", stdout: crash_out, stderr: crash_err)?
  defer { let _ = crash_child.cancel(signal: "KILL", kill_after: 2s) }
  let crash_record = await_running(ctx.state, crash_child, known_before_crash, 60000)?
  let crash_id = at(crash_record, ["id"])
  let crash_worker = at(crash_record, ["execution", "xd", "worker"])
  let crash_task = at(crash_record, ["execution", "xd", "task"])
  let crash_epoch = json.get(crash_record, ["execution", "xd", "epoch"], 0).require(Int) ?? 0
  let crash_pid = json.get(crash_record, ["execution", "xd", "owner_pid"], 0).require(Int) ?? 0
  expect(crash_pid > 0, "the crashing session record has no owner pid")?
  await_performing(ctx, crash_task, crash_child, 60000)?
  xsh_test.send_signal(crash_child.pid, "KILL")?
  let _ = process.wait_timeout([crash_child], 5000ms)?
  hold.remove()?
  wait_pid_gone(crash_pid, 60000)?
  let crash_lease_before = d_checkpoint(d_show(ctx, lease_name)?)?
  same("crash lease held", at(crash_lease_before, ["state"]), "held")?
  same("crash lease holder", at(crash_lease_before, ["holder"]), crash_id)?
  same_int("crash lease epoch", json.get(crash_lease_before, ["epoch"], 0).require(Int) ?? 0, crash_epoch)?
  expect(at(d_show(ctx, crash_worker)?, ["task", "phase"]) != "done", "the crashed worker record ended without a driver")?
  let crash_drive = d_bridge(ctx, ["xd-drive", ctx.repository.display(), crash_id, "--xfx-src", ctx.xfx_src.display(), "--xd-src", ctx.xd_src.display()], 240s)?
  if crash_drive.code != 0 { return Err(failed(f"xd-drive after the crash failed ({crash_drive.code}): {crash_drive.out}{crash_drive.err}")) }
  let crash_answer = json.decode(crash_drive.out)?.require(Map[Any])?
  same("crash drive status", at(crash_answer, ["status"]), "driven")?
  same("crash drive report status", at(crash_answer, ["xd", "status"]), "done")?
  same("crash drive verdict", at(crash_answer, ["xd", "verdict"]), "completed")?
  let crashed_record = json.read(ctx.state / f"{crash_id}.json")?.require(Map[Any])?
  same("crashed record status", at(crashed_record, ["execution", "xd", "status"]), "done")?
  same("crashed record verdict", at(crashed_record, ["execution", "xd", "verdict"]), "completed")?
  same_int("crashed record epoch", json.get(crashed_record, ["execution", "xd", "epoch"], 0).require(Int) ?? 0, crash_epoch + 1)?
  let crash_worker_after = d_show(ctx, crash_worker)?
  same("reconciled old worker verdict", at(crash_worker_after, ["task", "verdict"]), "completed")?
  let crash_worker_outcome = d_outcome(crash_worker_after)?
  same("reconciled old worker phase", at(crash_worker_outcome, ["phase"]), "exited")?
  expect(json.get(crash_worker_outcome, ["exit"], null) == 0, "the old worker exit status was not read from its log")?
  let crash_old_input = json.decode(at(crash_worker_after, ["task", "input"]))?.require(Map[Any])?
  same("crashed worker exit file", ((fp"{at(crash_old_input, ["log"])}.exit".read_text() ?? "").trim()), "0")?
  let crash_new_worker = at(crashed_record, ["execution", "xd", "worker"])
  expect(crash_new_worker != crash_worker, "xd-drive reused the ended worker record")?
  let crash_new_show = d_show(ctx, crash_new_worker)?
  same("resumed worker verdict", at(crash_new_show, ["task", "verdict"]), "completed")?
  expect(json.get(d_outcome(crash_new_show)?, ["exit"], null) == 0, "the resumed worker exit status")?
  let crash_lease_after = d_checkpoint(d_show(ctx, lease_name)?)?
  same("crash lease settled", at(crash_lease_after, ["state"]), "free")?
  same_int("crash lease settled epoch", json.get(crash_lease_after, ["epoch"], 0).require(Int) ?? 0, crash_epoch + 1)?
  let crash_turn_show = d_show(ctx, crash_task)?
  same("resumed turn verdict", at(crash_turn_show, ["task", "verdict"]), "completed")?

  # Owner kill: the bridge survives the killed worker; the worker record polls the missing process with no
  # <log>.exit status, the run is recorded failed, and xd-drive resumes the durable turn to its unresolved effect.
  hold.write("hold\n", mode: 0o600)?
  let owner_out = ctx.ns / "delegate-owner.out"
  let owner_err = ctx.ns / "delegate-owner.err"
  let known_before_owner = sessions_in(ctx.state) ?? []
  let owner_child = spawn process.command_argv(ctx.launcher, [ctx.launcher, @run_words], cwd: ctx.repository, env: encoded(ctx.overlay), env_clear: true,
                                              stdin: p"/dev/null", stdout: owner_out, stderr: owner_err)?
  defer { let _ = owner_child.cancel(signal: "KILL", kill_after: 2s) }
  let owner_record = await_running(ctx.state, owner_child, known_before_owner, 60000)?
  let owner_id = at(owner_record, ["id"])
  let owner_worker = at(owner_record, ["execution", "xd", "worker"])
  let owner_task = at(owner_record, ["execution", "xd", "task"])
  let owner_epoch = json.get(owner_record, ["execution", "xd", "epoch"], 0).require(Int) ?? 0
  let killed_pid = json.get(owner_record, ["execution", "xd", "owner_pid"], 0).require(Int) ?? 0
  expect(killed_pid > 0, "the owner-killed session record has no owner pid")?
  await_performing(ctx, owner_task, owner_child, 60000)?
  let _ = process.kill_group(killed_pid, signal: "KILL")
  hold.remove()?
  let owner_waited = process.wait_timeout([owner_child], time.millis(120000))?
  guard let owner_finished = owner_waited else { return Err(failed("the owner-killed xd-run did not finish")) }
  let owner_code = if owner_finished.status.signaled() { 0 - owner_finished.status.signal_number()? } else { owner_finished.status.exit_code()? }
  expect(owner_code == 1, f"the owner-killed xd-run must exit 1, got {owner_code}: {owner_out.read_text() ?? ""}{owner_err.read_text() ?? ""}")?
  let failed_record = json.read(ctx.state / f"{owner_id}.json")?.require(Map[Any])?
  same("owner-killed record status", at(failed_record, ["execution", "xd", "status"]), "failed")?
  expect("exit status" in at(failed_record, ["execution", "xd", "error"]), f"the owner-killed error: {at(failed_record, ["execution", "xd", "error"])}")?
  let killed_worker_show = d_show(ctx, owner_worker)?
  let killed_outcome = d_outcome(killed_worker_show)?
  same("killed worker phase", at(killed_outcome, ["phase"]), "exited")?
  expect(json.get(killed_outcome, ["exit"], null) == null, "the killed worker reported an exit status")?
  let killed_input = json.decode(at(killed_worker_show, ["task", "input"]))?.require(Map[Any])?
  expect(!(fp"{at(killed_input, ["log"])}.exit".exists() ?? false), "the killed worker left an exit status file")?
  let killed_lease = d_checkpoint(d_show(ctx, lease_name)?)?
  same("owner-killed lease state", at(killed_lease, ["state"]), "free")?
  same_int("owner-killed lease epoch", json.get(killed_lease, ["epoch"], 0).require(Int) ?? 0, owner_epoch)?
  let owner_drive = d_bridge(ctx, ["xd-drive", ctx.repository.display(), owner_id, "--xfx-src", ctx.xfx_src.display(), "--xd-src", ctx.xd_src.display()], 240s)?
  if owner_drive.code != 0 { return Err(failed(f"xd-drive after the owner kill failed ({owner_drive.code}): {owner_drive.out}{owner_drive.err}")) }
  let owner_drive_answer = json.decode(owner_drive.out)?.require(Map[Any])?
  same("owner-killed drive status", at(owner_drive_answer, ["status"]), "driven")?
  same("owner-killed drive report status", at(owner_drive_answer, ["xd", "status"]), "idle")?
  let owner_resumed_record = json.read(ctx.state / f"{owner_id}.json")?.require(Map[Any])?
  same("owner-killed resumed status", at(owner_resumed_record, ["execution", "xd", "status"]), "idle")?
  expect(at(owner_resumed_record, ["execution", "xd", "verdict"]) == "", "the owner-killed turn settled without waiting for resolve")?
  same_int("owner-killed resumed epoch", json.get(owner_resumed_record, ["execution", "xd", "epoch"], 0).require(Int) ?? 0, owner_epoch + 1)?
  let owner_turn_show = d_show(ctx, owner_task)?
  expect(at(owner_turn_show, ["task", "phase"]) != "done", "the owner-killed turn task ended unexpectedly")?
  var owner_unknown = false
  let owner_effects: List[Any] = match json.get(owner_turn_show, ["effects"], []).require(List[Any]) {
    Ok(found) => found,
    Err(_) => []
  }
  for item in owner_effects {
    if at(item, ["operation"]) == "provider.submit" and at(item, ["state"]) == "unknown" { owner_unknown = true }
  }
  expect(owner_unknown, "the owner-killed provider effect is not recorded unknown")?
  let owner_lease_after = d_checkpoint(d_show(ctx, lease_name)?)?
  same("owner-killed lease resumed", at(owner_lease_after, ["state"]), "free")?
  same_int("owner-killed lease resumed epoch", json.get(owner_lease_after, ["epoch"], 0).require(Int) ?? 0, owner_epoch + 1)?

  Ok({
    fixture: "xfx-xd-delegate", namespace: ctx.ns.display(), store: ctx.store.display(), lease: lease_name,
    session_id: session_id, cancel_session_id: cancel_id, crash_session_id: crash_id,
    refused_scope_no_lane: true, lease_committed: true, concurrent_refused: true, lease_released: true,
    other_holder_refused: true, wrong_release_ignored: true, worker_record: true, cancel_compensated: true,
    owner_killed_recovered: true, crash_recovered: true, probe_lease_laws: true, probe_takeover: true, probe_worker_exit: true,
    probe_worker_poll: true, probe_launch_reconcile: true, probe_stop_identity: true, probe_old_epoch_worker: true,
  })
}

proc main() -> Result[Unit, Error] {
  if args.len() < 2 { return Err(failed("usage: fixture.xsh REPO NAMESPACE [MODE]")) }
  let mode = if args.len() > 2 and args[2] != "" { args[2] } else { "lane" }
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
  plan_path.write(json.encode({text: TEXT, inputs: 12, outputs: 3, count: 5, hold: f"{ns}/hold"})?, mode: 0o600)?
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

  if mode == "delegate" {
    var delegate_overlay = overlay
    delegate_overlay["USR_XD_DELEGATE"] = "1"
    let delegate_drop = [name for name in [@bridge_checkout.MARKERS, @DROP] if name not in delegate_overlay]
    let summary = delegate_flow(Delegate(source: repo, xd_src: xd_src, xfx_src: xfx_src, modules: modules, home: home, tmp: tmp, ns: ns,
      inputs: inputs, checkout: checkout, repository: repository, work: work, state: state, store: store, runtime: runtime, cache: cache,
      base_revision: base_revision, scope_path: scope_path, brief_path: brief_path, overlay: delegate_overlay, drop: delegate_drop,
      launcher: bridge_checkout.launcher(checkout)))?
    print (json.encode(summary)?)
    return Ok(())
  }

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
