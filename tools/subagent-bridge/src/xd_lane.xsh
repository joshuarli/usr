##! The opt-in durable XD lane: admits one scoped worker session on the XFX xd driver behind `xfx-worker`, claims its worktree lease,
##! drives the store through one short XSH owner process per call, and records the Report in the session record and receipt.

use host_admission as admission
use json_record as records
use lane_git
use policy_data as data
use process_table
use provider_access as access
use random
use session_location
use session_record
use session_settle
use session_snapshot as snapshots
use session_lock
use worker_control
use worker_record
use worker_session
use worker_start
use worker_status
use worktree_lease
use xd_delegation
use xsh_program

## The durable lane refused before starting, failed while driving, or failed before its owner process started.
export error XdError = Refused(message: Str) | Failed(message: Str) | Unstarted(message: Str)

## A new durable lane: its worktree, scope, brief and optional store and source checkouts.
export type Start = {cwd: Str, title: Str, tier: Str, scope: Map[Any], brief: Str, store: Str?, xfx_src: Str?, xd_src: Str?}
## Another drive call of an existing durable lane.
export type Drive = {cwd: Str, id: Str, store: Str?, xfx_src: Str?, xd_src: Str?}

type Sources = {xfx: Path, xd: Path}
type Profile = {tools: List[Str], policy: Map[Any]}
type Proxy = {pid: Int, proc_start: Str?, leaf: Str, port: Int}
type Active = {target: session_record.Target, sources: Sources, modules: Path, profile: Profile, store: Path, home: Path}
type OwnerSpec = {
  home: Str, session: Str, task: Str, prompt: Str, url: Str, provider: Str, model: Str, effort: Str, steps: Int, timeout_ms: Int,
  workspace: Str, tools: List[Str], policy: Map[Any],
}
type OwnerKnobs = {stop_on_idle: Bool, store_path: Str?}

const PROVIDER = "opencode-go"
const STORE_FILE = "fleet.sqlite"
const OWNER_WAIT_MS = 14400000
const PORT_WAIT_MS = 20000
const STOP_WAIT_MS = 5000
const STEP_LIMIT = 1000
const REQUEST_TIMEOUT_MS = 300000
const EXECUTION_KIND = "xd"
const WORKER_POLL_MS = 1000

pure refused(message: Str) -> Error {
  XdError.Refused(message)
}

proc checkout() -> Result[Path, Error] {
  path.absolute((module.path() ?? p"xd_lane.xsh").parent() / "../../..")
}

proc chosen(given: Str?, variable: Str) -> Str {
  if given != null { return given ?? "" }
  env.get_or(variable, "") ?? ""
}

proc source_of(given: Str?, flag: Str, variable: Str, label: Str, marker: Str) -> Result[Path, Error] {
  let value = chosen(given, variable)
  if value.trim() == "" {
    return Err(refused(f"{label} source checkout is required: pass {flag} or set {variable}"))
  }
  let location = path.absolute(fp"{value}")?
  if !(location / marker).exists()? {
    return Err(refused(f"{label} source checkout has no {marker}: {location}"))
  }
  Ok(location)
}

proc resolve_sources(xfx: Str?, xd: Str?) -> Result[Sources, Error] {
  let xfx_path = source_of(xfx, "--xfx-src", "XFX_SRC", "XFX", "integrations/xd/src/xd_driver.xsh")?
  let xd_path = source_of(xd, "--xd-src", "XD_SRC", "XD", "xd/runtime.xsh")?
  Ok(Sources(xfx: xfx_path, xd: xd_path))
}

proc has_mcp(location: Path) -> Bool {
  (location / "mcp.xsh").exists() ?? false
}

proc installed_modules() -> Path? {
  let text = match (checkout()? / "tools/sync/xfx.pin.json").read_text() {
    Ok(found) => found
    Err(_) => { return null }
  }
  let decoded = match json.decode(text) {
    Ok(found) => found
    Err(_) => { return null }
  }
  guard let fields = records.object(decoded) else { return null }
  guard let assets = records.object(records.field(fields, "assets")) else { return null }
  let host = system.uname() ?? { |_| return null }
  let machine = if host.machine in ["arm64", "aarch64"] { "arm64" } else { "x64" }
  let target = f"{host.sysname.lower()}-{machine}"
  guard let asset = records.object(records.field(assets, target)) else { return null }
  let digest = records.text(asset, "sha256") ?? ""
  if digest == "" { return null }
  let data = env.get_or("XDG_DATA_HOME", "") ?? ""
  let base = if data != "" { fp"{data}" } else { fp"{env.get_or("HOME", "") ?? ""}/.local/share" }
  let candidate = base / f"buildlib/cache/xfx/{digest}/modules"
  if has_mcp(candidate) { return candidate }
  null
}

proc dev_modules(xfx: Path) -> Path? {
  let archive = xfx / "conformance/x3/xmcp-modules.zip"
  if !(archive.exists() ?? false) { return null }
  let digest = match archive.read_bytes() {
    Ok(content) => content.sha256().hex()
    Err(_) => { return null }
  }
  let candidate = xfx / f".work/tmp/x3-modules-cache/buildlib-xsh/buildlib-{digest}"
  if has_mcp(candidate) { return candidate }
  null
}

# The XMCP module tree that the XFX xd_driver imports: XFX_MODULES, the checkout's modules, the installed pinned payload, or the dev cache.
proc xd_modules(xfx: Path) -> Result[Path, Error] {
  let explicit = env.get_or("XFX_MODULES", "") ?? ""
  if explicit != "" {
    let location = path.absolute(fp"{explicit}")?
    if !has_mcp(location) { return Err(refused(f"XFX_MODULES has no mcp.xsh: {location}")) }
    return Ok(location)
  }
  if has_mcp(xfx / "modules") { return Ok(xfx / "modules") }
  if let found = installed_modules() { return Ok(found) }
  if let found = dev_modules(xfx) { return Ok(found) }
  Err(refused("The XFX XMCP modules are required: install the pinned XFX payload (sh sync tools xfx), set XFX_MODULES, or build the xfx dev module cache"))
}

proc require_switches() -> Result[List[data.SwitchState], Error] {
  let switches = data.parse_switches((checkout()? / "harnesses.json").read_text()?)?
  if !data.xfx_worker_enabled(switches) {
    return Err(refused("The durable XD lane is opt-in behind xfx-worker: enable xfx-worker, xfx and opencode-go in harnesses.json"))
  }
  Ok(switches)
}

proc target_of(tier: Str) -> Result[session_record.Target, Error] {
  return Err(refused("Unknown bridge tier")) when tier not in data.TIERS
  guard let pin = data.pins().xfxWorker.tiers.get(tier) else {
    return Err(refused(f"No pinned opencode-go XFX route for tier {tier}"))
  }
  Ok(session_record.Target(executor: session_record.Xfx, provider: PROVIDER, model: pin.model, effort: f"{pin.effort}", runtime: pin.runtimeVersion))
}

pure pi_pin(pin: data.PiPin) -> Map[Any] {
  {providerID: f"{pin.providerID}", id: pin.id, variant: f"{pin.variant}"}
}

# The XD lane records the XFX target it runs and the Pi pins of its tier in an `xfx-fallback` plan.
proc plan_of(tier: Str, switches: List[data.SwitchState], target: session_record.Target) -> Result[Map[Any], Error] {
  let pins = match data.plan_of(tier) {
    data.PiOnly(only) => [@only.pi, only.terminal]
    data.CodexLast(ladder) => [@ladder.pi, ladder.terminal]
  }
  var plan: Map[Any] = {kind: "xfx-fallback", xfx: worker_record.selection(target), pi: [pi_pin(pin) for pin in pins]}
  if data.pi_provider_enabled(.DirectApiProvider, switches) { plan["directApi"] = session_record.direct_api_model(tier) }
  Ok(plan)
}

proc profile_of(tier: Str, target: session_record.Target) -> Result[Profile, Error] {
  let location = checkout()? / f"dotfiles/base/.fx/profiles/{tier}/settings.json"
  let text = match location.read_text() {
    Ok(found) => found
    Err(_) => { return Err(refused(f"Generated XFX profile unavailable: {location}")) }
  }
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(_) => { return Err(refused(f"Generated XFX profile is not JSON: {location}")) }
  }
  guard let found = records.object(decoded) else { return Err(refused(f"Generated XFX profile is not an object: {location}")) }
  if (records.text(found, "provider") ?? "") != PROVIDER { return Err(refused(f"Generated XFX profile provider mismatch: {location}")) }
  guard let models = records.object(records.field(found, "models")) else { return Err(refused(f"Generated XFX profile has no models: {location}")) }
  if (records.text(models, PROVIDER) ?? "") != target.model { return Err(refused(f"Generated XFX profile model mismatch: {location}")) }
  if (records.text(found, "effort") ?? "") != target.effort { return Err(refused(f"Generated XFX profile effort mismatch: {location}")) }
  guard let policy = records.object(records.field(found, "permission")) else { return Err(refused(f"Generated XFX profile has no permission map: {location}")) }
  let tools = records.field(found, "tools").require(List[Str]) ?? { |_| return Err(refused(f"Generated XFX profile has no tools: {location}")) }
  Ok(Profile(tools:, policy:))
}

proc xfx_home() -> Result[Path, Error] {
  let explicit = env.get_or("XFX_STATE_HOME", "") ?? ""
  if explicit != "" { return path.absolute(fp"{explicit}")? }
  let home = env.get("HOME")?
  path.absolute(fp"{home}/.local/state/xfx")
}

proc xd_store(given: Str?) -> Result[Path, Error] {
  if let explicit = given { return path.absolute(fp"{explicit}")? }
  let xd_state = env.get_or("XD_STATE_HOME", "") ?? ""
  if xd_state != "" { return path.absolute(fp"{xd_state}/{STORE_FILE}")? }
  let xdg = env.get_or("XDG_STATE_HOME", "") ?? ""
  if xdg != "" { return path.absolute(fp"{xdg}/xd/{STORE_FILE}")? }
  let home = env.get_or("HOME", "") ?? ""
  if home != "" { return path.absolute(fp"{home}/.local/state/xd/{STORE_FILE}")? }
  Err(refused("Cannot resolve the XD store: pass --store or set XD_STATE_HOME, XDG_STATE_HOME or HOME"))
}

proc private_write(directory: Path, name: Str, text: Str) -> Result[Unit, Error] {
  with root = fs.open_root(directory)? {
    root.write_atomic(fp"{name}".require()?, text, mode: 0o600)
  }
}

proc worker_path() -> Result[Str, Error] {
  let search = access.worker_environment()?["PATH"].utf8()?
  if search.split(":") |> any { |part| !part.starts_with("/") } { return Err(refused("XFX PATH entries must be absolute")) }
  Ok(search)
}

proc base_environment(directory: Path) -> Result[Map[Str], Error] {
  Ok({
    HOME: env.get("HOME")?, PATH: worker_path()?, SHELL: "/bin/sh", TMPDIR: directory.display(),
    USR_SCOPED_WORKER: "1", GIT_EDITOR: ":", GIT_SEQUENCE_EDITOR: ":", GIT_MERGE_AUTOEDIT: "no",
  })
}

proc encoded(values: Map[Str]) -> Map[Bytes] {
  {name: bytes.from_text(value) for {key: name, value} in values}
}

# The environment of the XD owner and of the delegation helper: the worker base plus the XFX/XD module path,
# the pinned runtime cache and the host admission settings the bridge forwards to its workers.
proc owner_environment(active: Active, directory: Path) -> Result[Map[Str], Error] {
  var values = base_environment(directory)?
  values["XSH_MODULE_PATH"] = f"{active.modules}:{active.sources.xfx}/src:{active.sources.xfx}/integrations/xd/src:{active.sources.xd}"
  values["XSH_PREPARED_CACHE"] = "off"
  let cache = env.get_or("SYNC_XSH_CACHE", "") ?? ""
  if cache != "" { values["SYNC_XSH_CACHE"] = cache }
  for name in ["USR_ADMISSION_TREE", "USR_ADMISSION_LAUNCHER", "USR_ADMISSION_REGISTRY"] {
    if let found = env.get_or(name, "") ?? null {
      if found != "" { values[name] = found }
    }
  }
  values
}

proc proxy_environment(base: Map[Str]) -> Result[Map[Bytes], Error] {
  var given = encoded(base)
  let cache = env.get_or("SYNC_XSH_CACHE", "") ?? ""
  if cache != "" { given["SYNC_XSH_CACHE"] = bytes.from_text(cache) }
  given["XSH_MODULE_PATH"] = bytes.from_text((checkout()? / "tools/policy").display())
  Ok(given)
}

proc settle_holder(lane: lane_git.Lane) -> Result[Unit, Error] {
  guard let holder = worktree_lease.holder(lane.state_directory, lane.worktree)? else { return Ok() }
  let _ = worker_status.advance(session_location.Location(state_directory: lane.state_directory, worktree: lane.worktree), holder) ?? { |_| return Ok() }
  Ok()
}

pure xd_turn(store: Path, home: Path, xd_session: Str, task: Str, report: Path, status: Str, generation: Int, submitted: Bool, verdict: Str?,
             due: Int?, point: Str?, owner_pid: Int?, owner_start: Str?, error: Str?, lease: Str? = null, worker: Str? = null,
             epoch: Int? = null, xd_src: Str? = null) -> Map[Any] {
  var turn: Map[Any] = {
    store: store.display(), home: home.display(), session: xd_session, task: task, status: status, generation: generation,
    submitted: submitted, report: report.display(), verdict: verdict, due: due, point: point, owner_pid: owner_pid, owner_start: owner_start,
    error: error,
  }
  if lease != null { turn["lease"] = lease }
  if worker != null { turn["worker"] = worker }
  if epoch != null { turn["epoch"] = epoch }
  if xd_src != null { turn["xd_src"] = xd_src }
  turn
}

pure xd_execution(target: session_record.Target, turn: Map[Any]) -> Map[Any] {
  {kind: EXECUTION_KIND, executor: f"{target.executor}", selection: worker_record.selection(target), xd: turn}
}

proc saved_turn(job: worker_record.Job, turn: Map[Any]) -> Result[worker_record.Job, Error] {
  var execution = records.object(records.field(job.record, "execution")) ?? {}
  execution["xd"] = turn
  worker_record.save(worker_record.changed(job, {execution: execution})?)
}

proc turn_of(session: session_record.Session) -> Result[session_record.XdTurn, Error] {
  match session.execution {
    session_record.Xd(turn) => Ok(turn)
    else => Err(refused("The session is not a durable XD lane"))
  }
}

proc stop_proxy(proxy: Proxy, worktree: Str, directory: Path) {
  let ran = process_table.Run(pid: proxy.pid, output: "", errors: "", started_at: "", proc_start: proxy.proc_start)
  let _ = process_table.terminate(ran, fp"{worktree}", "proxy")
  let deadline = time.now() + STOP_WAIT_MS
  while process_table.alive(ran) and time.now() < deadline { let _ = time.sleep(50ms) }
  let _ = admission.release_leaf(proxy.leaf)
}

proc remove_scratch(prefix: Str) {
  for suffix in [".port", ".auth.json", ".parent", ".proxy.out", ".proxy.err", ".owner.out", ".owner.err",
                 ".spec.json", ".knobs.json", ".admitted", ".ensure.out", ".ensure.err", ".launch.out", ".launch.err", ".wait.out", ".wait.err",
                 ".release.out", ".release.err", ".cancel.out", ".cancel.err"] {
    let _ = fp"{prefix}{suffix}".remove()
  }
}

proc start_proxy(target: session_record.Target, worktree: Str, directory: Path, prefix: Str, environment: Map[Bytes]) -> Result[Proxy, Error] {
  let port_path = fp"{prefix}.port"
  let auth_path = fp"{prefix}.auth.json"
  let parent_path = fp"{prefix}.parent"
  let words = [@data.pins().fx.authCommand]
  auth_path.write(json.encode(words)?, mode: 0o600)?
  parent_path.write(f"{process.current_pid()?}\n", mode: 0o600)?
  let upstream = f"{data.pins().fx.baseUrl}/chat/completions"
  let argv = xsh_program.argv("xfx_provider_proxy.xsh", ["--port-file", port_path.display(), "--upstream", upstream, "--model", target.model,
                                                          "--auth-file", auth_path.display(), "--parent-file", parent_path.display()])?
  let leaf = admission.leaf_of("xd-proxy", fp"{prefix}.proxy.out")
  let worker = match admission.worker(argv, leaf, environment) {
    Ok(found) => found
    Err(failure) => {
      let _ = admission.release_leaf(leaf)
      return Err(XdError.Unstarted(failure.message), cause: failure)
    }
  }
  let pid = match admission.start(worker, fp"{worktree}", directory, fp"{prefix}.proxy.out", fp"{prefix}.proxy.err") {
    Ok(found) => found
    Err(failure) => {
      let _ = admission.release_leaf(leaf)
      return Err(XdError.Unstarted(failure.message), cause: failure)
    }
  }
  let proc_start = process_table.start_time(pid)
  let deadline = time.now() + PORT_WAIT_MS
  loop {
    let text = port_path.read_text() ?? ""
    if text.trim() != "" {
      let port = text.trim().parse_int() ?? 0
      if port > 0 { return Ok(Proxy(pid:, proc_start:, leaf:, port:)) }
    }
    if !process_table.exists(pid) {
      let detail = records.tail(fp"{prefix}.proxy.err".read_text() ?? "", 2000).trim()
      let _ = admission.release_leaf(leaf)
      return Err(XdError.Unstarted(f"The XFX provider proxy exited before listening: {detail}"))
    }
    if time.now() >= deadline {
      stop_proxy(Proxy(pid:, proc_start:, leaf:, port: 0), worktree, directory)
      return Err(XdError.Unstarted("The XFX provider proxy did not start"))
    }
    let _ = time.sleep(20ms)
  }
  Err(XdError.Unstarted("The XFX provider proxy did not start"))
}

proc record_failed(job: worker_record.Job, active: Active, turn: session_record.XdTurn, prefix: Str, message: Str) -> Result[Map[Any], Error] {
  if xd_delegation.enabled() and turn.lease != null {
    let _ = delegation_cleanup(active, job.directory, job.session.cwd, job.session.id)
  }
  let failed = xd_turn(active.store, active.home, turn.session, turn.task, fp"{turn.report}", "failed", turn.generation, turn.submitted,
                       null, null, null, null, null, records.head(message, 4000), turn.lease, turn.worker, turn.epoch, turn.xd_src)
  let updated = saved_turn(job, failed)?
  let state = worker_session.observe(updated).state
  session_settle.release_ended(updated.session, state, updated.directory)
  remove_scratch(prefix)
  Err(XdError.Failed(records.head(message, 2000)))
}

proc receipt_of(session_id: Str, active: Active, turn: session_record.XdTurn, report: Map[Any]) -> Map[Any] {
  {
    schema_version: 1, session_id: session_id, store: active.store.display(), home: active.home.display(), xd_session: turn.session, task: turn.task,
    generation: records.field(report, "generation"), submitted: records.field(report, "submitted"), status: records.field(report, "status"),
    point: records.field(report, "point"), verdict: records.field(report, "verdict"), due: records.field(report, "due"),
    outcome: records.field(report, "outcome"),
  }
}

proc answer_of(job: worker_record.Job, verb: Str, turn: session_record.XdTurn) -> Result[Map[Any], Error] {
  let root = job.directory.parent().parent()
  Ok({
    session_id: job.session.id, backend: "xd", status: verb, watch: f"subagent-bridge watch {json.encode(root.display())?} {job.session.id}",
    xd: {
      store: turn.store, session: turn.session, task: turn.task, generation: turn.generation, submitted: turn.submitted, status: turn.status,
      verdict: turn.verdict, due: turn.due, point: turn.point, receipt: turn.report,
    },
  })
}

proc drive_once(job: worker_record.Job, active: Active, verb: Str) -> Result[Map[Any], Error] {
  let session = job.session
  let turn = turn_of(session)?
  let directory = job.directory
  let worktree = session.cwd
  let scratch_name = f"{session.id}.xd-{records.uuid()?}"
  let scratch = f"{directory.display()}/{scratch_name}"
  let base = base_environment(directory)?
  let owner_values = owner_environment(active, directory)?
  let owner_env = encoded(owner_values)
  let proxy_env = proxy_environment(base)?
  let proxy = match start_proxy(active.target, worktree, directory, scratch, proxy_env) {
    Ok(found) => found
    Err(failure) => {
      remove_scratch(scratch)
      return Err(XdError.Unstarted(failure.message))
    }
  }
  let spec: OwnerSpec = {
    home: active.home.display(), session: turn.session, task: turn.task, prompt: records.text(job.record, "task") ?? "",
    url: f"http://127.0.0.1:{proxy.port}/v1/chat/completions",
    provider: active.target.provider ?? PROVIDER, model: active.target.model, effort: active.target.effort, steps: STEP_LIMIT,
    timeout_ms: REQUEST_TIMEOUT_MS, workspace: worktree, tools: active.profile.tools, policy: active.profile.policy,
  }
  let knobs: OwnerKnobs = {stop_on_idle: true, store_path: active.store.display()}
  match private_write(directory, f"{scratch_name}.spec.json", json.encode(spec)?) {
    Ok(_) => ()
    Err(failure) => {
      stop_proxy(proxy, worktree, directory)
      remove_scratch(scratch)
      return Err(XdError.Unstarted(failure.message))
    }
  }
  match private_write(directory, f"{scratch_name}.knobs.json", json.encode(knobs)?) {
    Ok(_) => ()
    Err(failure) => {
      stop_proxy(proxy, worktree, directory)
      remove_scratch(scratch)
      return Err(XdError.Unstarted(failure.message))
    }
  }
  let argv = xsh_program.argv("xd_owner.xsh", [active.store.display(), f"{scratch}.spec.json", f"{scratch}.knobs.json", f"{scratch}.owner.out"])?
  let leaf = admission.leaf_of("xd", fp"{scratch}.owner.out")
  let worker = match admission.worker(argv, leaf, owner_env) {
    Ok(found) => found
    Err(failure) => {
      stop_proxy(proxy, worktree, directory)
      remove_scratch(scratch)
      return Err(XdError.Unstarted(failure.message))
    }
  }
  let words = admission.command(worker, fp"{scratch}.admitted")
  let plan = process.command_argv(words[0], words, cwd: fp"{worktree}", env: worker.environment, env_clear: true, stdin: p"/dev/null",
                                 stdout: fp"{scratch}.owner.out", stderr: fp"{scratch}.owner.err")
  let child = match spawn plan {
    Ok(found) => found
    Err(failure) => {
      stop_proxy(proxy, worktree, directory)
      remove_scratch(scratch)
      return Err(XdError.Unstarted(f"The XD owner program could not start: {failure.message}"))
    }
  }
  let running = xd_turn(active.store, active.home, turn.session, turn.task, fp"{turn.report}", "running", turn.generation, turn.submitted,
                        turn.verdict, turn.due, turn.point, child.pid, process_table.start_time(child.pid), null)
  let saved = match saved_turn(job, running) {
    Ok(found) => found
    Err(failure) => {
      let _ = child.cancel(signal: "KILL", kill_after: 2s)
      let _ = admission.release_leaf(leaf)
      stop_proxy(proxy, worktree, directory)
      remove_scratch(scratch)
      return Err(XdError.Unstarted(failure.message))
    }
  }
  let waited = process.wait_timeout([child], time.millis(OWNER_WAIT_MS))
  let finished = match waited {
    Ok(found) => found,
    Err(failure) => {
      let _ = child.cancel(signal: "KILL", kill_after: 2s)
      let _ = admission.release_leaf(leaf)
      stop_proxy(proxy, worktree, directory)
      return record_failed(saved, active, turn, scratch, f"The XD owner wait failed: {failure.message}")
    }
  }
  guard let outcome_wait = finished else {
    let _ = child.cancel(signal: "KILL", kill_after: 2s)
    let _ = admission.release_leaf(leaf)
    stop_proxy(proxy, worktree, directory)
    return record_failed(saved, active, turn, scratch, f"The XD owner program did not finish within {OWNER_WAIT_MS} ms")
  }
  let _ = admission.release_leaf(leaf)
  stop_proxy(proxy, worktree, directory)
  let code = if outcome_wait.status.signaled() { 0 - outcome_wait.status.signal_number()? } else { outcome_wait.status.exit_code()? }
  let owner_err = records.tail(fp"{scratch}.owner.err".read_text() ?? "", 2000).trim()
  if code != 0 {
    let message = if owner_err == "" { f"The XD owner program exited with status {code}" } else { f"The XD owner program exited with status {code}: {owner_err}" }
    return record_failed(saved, active, turn, scratch, message)
  }
  let value = match records.read(fp"{scratch}.owner.out") {
    Ok(found) => found
    Err(failure) => { return record_failed(saved, active, turn, scratch, f"The XD owner program printed no Report: {failure.message}") }
  }
  finalize_report(saved, active, turn, scratch, verb, value)
}

proc finalize_report(saved: worker_record.Job, active: Active, turn: session_record.XdTurn, scratch: Str, verb: Str, value: Any) -> Result[Map[Any], Error] {
  let session = saved.session
  let directory = saved.directory
  guard let report = records.object(value) else { return record_failed(saved, active, turn, scratch, f"The XD owner program printed no Report object: {json.encode(value)?}") }
  let status = records.text(report, "status") ?? ""
  let generation = records.integer(report, "generation") ?? 0
  let submitted_raw = records.field(report, "submitted")
  let valid = status in ["done", "idle", "crashed"] and generation >= 1 and submitted_raw.require(Bool) is Ok(_)
  let verdict = records.text(report, "verdict")
  if let found = verdict {
    if found not in ["completed", "failed", "cancelled", "faulted"] {
      return record_failed(saved, active, turn, scratch, f"The XD owner program printed an invalid Report: {json.encode(report)?}")
    }
  }
  return record_failed(saved, active, turn, scratch, f"The XD owner program printed an invalid Report: {json.encode(report)?}") when !valid
  let submitted = submitted_raw.require(Bool) ?? false
  let point = records.text(report, "point")
  let due = records.integer(report, "due")
  if fp"{turn.report}".parent() != directory {
    return record_failed(saved, active, turn, scratch, f"The XD receipt path is outside the bridge state directory: {turn.report}")
  }
  let receipt = receipt_of(session.id, active, turn, report)
  private_write(directory, fp"{turn.report}".name(), json.encode(receipt)?)?
  let final_map = xd_turn(active.store, active.home, turn.session, turn.task, fp"{turn.report}", status, generation, submitted, verdict, due, point, null, null, null,
                          turn.lease, turn.worker, turn.epoch, turn.xd_src)
  let updated = saved_turn(saved, final_map)?
  let state = worker_session.observe(updated).state
  session_settle.release_ended(updated.session, state, updated.directory)
  remove_scratch(scratch)
  answer_of(updated, verb, turn_of(updated.session)?)
}

proc delegation_context(active: Active, directory: Path, cwd: Path, scratch: Str) -> Result[xd_delegation.Context, Error] {
  let values = owner_environment(active, directory)?
  Ok(xd_delegation.Context(store: active.store, xd: active.sources.xd, cwd: cwd, directory: directory, scratch: scratch, environment: encoded(values)))
}

proc delegation_claim(session: session_record.Session, directory: Path, worktree: Str) -> xd_delegation.Claim {
  xd_delegation.Claim(cwd: worktree, holder: session.id, target: directory.parent().parent().display(), base: session.scope.base_revision,
                      writable: session.scope.writable_paths, branch: session.lane_branch, scope_ok: true, reason: null)
}

proc delegation_cleanup(active: Active, directory: Path, worktree: Str, holder: Str) -> Result[Unit, Error] {
  let context = delegation_context(active, directory, directory, f"{directory.display()}/{holder}.xd-cleanup")?
  let _ = xd_delegation.release(context, worktree, holder, null)
  Ok(())
}

proc read_report(location: Path) -> Any {
  match records.read(location) {
    Ok(value) => {
      if records.object(value) != null { return value }
      return null
    }
    Err(_) => return null
  }
  null
}

proc drive_once_delegated(job: worker_record.Job, active: Active, verb: Str, claim: xd_delegation.Claim,
                          ensured: xd_delegation.Lease) -> Result[Map[Any], Error] {
  let session = job.session
  let turn = turn_of(session)?
  let directory = job.directory
  let worktree = session.cwd
  let scratch_name = f"{session.id}.xd-{records.uuid()?}"
  let scratch = f"{directory.display()}/{scratch_name}"
  let base = base_environment(directory)?
  let owner_values = owner_environment(active, directory)?
  let proxy_env = proxy_environment(base)?
  let context = delegation_context(active, directory, fp"{worktree}", scratch)?
  let proxy = match start_proxy(active.target, worktree, directory, scratch, proxy_env) {
    Ok(found) => found,
    Err(failure) => {
      remove_scratch(scratch)
      let _ = xd_delegation.release(context, worktree, session.id, ensured.epoch)
      return Err(XdError.Unstarted(failure.message))
    }
  }
  let spec: OwnerSpec = {
    home: active.home.display(), session: turn.session, task: turn.task, prompt: records.text(job.record, "task") ?? "",
    url: f"http://127.0.0.1:{proxy.port}/v1/chat/completions",
    provider: active.target.provider ?? PROVIDER, model: active.target.model, effort: active.target.effort, steps: STEP_LIMIT,
    timeout_ms: REQUEST_TIMEOUT_MS, workspace: worktree, tools: active.profile.tools, policy: active.profile.policy,
  }
  let knobs: OwnerKnobs = {stop_on_idle: true, store_path: active.store.display()}
  match private_write(directory, f"{scratch_name}.spec.json", json.encode(spec)?) {
    Ok(_) => ()
    Err(failure) => {
      stop_proxy(proxy, worktree, directory)
      remove_scratch(scratch)
      let _ = xd_delegation.release(context, worktree, session.id, ensured.epoch)
      return Err(XdError.Unstarted(failure.message))
    }
  }
  match private_write(directory, f"{scratch_name}.knobs.json", json.encode(knobs)?) {
    Ok(_) => ()
    Err(failure) => {
      stop_proxy(proxy, worktree, directory)
      remove_scratch(scratch)
      let _ = xd_delegation.release(context, worktree, session.id, ensured.epoch)
      return Err(XdError.Unstarted(failure.message))
    }
  }
  let out_path = fp"{scratch}.owner.out"
  let log_path = fp"{scratch}.owner.log"
  let owner_argv = xsh_program.argv("xd_owner.xsh", [active.store.display(), f"{scratch}.spec.json", f"{scratch}.knobs.json", out_path.display()])?
  let leaf = admission.leaf_of("xd", out_path)
  let worker = match admission.worker(owner_argv, leaf, encoded(owner_values)) {
    Ok(found) => found,
    Err(failure) => {
      stop_proxy(proxy, worktree, directory)
      remove_scratch(scratch)
      let _ = xd_delegation.release(context, worktree, session.id, ensured.epoch)
      return Err(XdError.Unstarted(failure.message))
    }
  }
  let words = admission.command(worker, fp"{scratch}.admitted")
  var env_words: List[Str] = []
  for {key: name, value} in owner_values { env_words += [f"{name}={value}"] }
  let spawn_argv: List[Str] = ["/usr/bin/env", "-i", @env_words, @words]
  let launch = xd_delegation.Launch(argv: spawn_argv, log: log_path.display(), poll_ms: WORKER_POLL_MS)
  let admitted = match xd_delegation.launch(context, claim, launch) {
    Ok(found) => found,
    Err(failure) => {
      let _ = admission.release_leaf(leaf)
      stop_proxy(proxy, worktree, directory)
      remove_scratch(scratch)
      let _ = xd_delegation.release(context, worktree, session.id, null)
      return Err(XdError.Unstarted(f"The XD worker could not be launched: {failure.message}"))
    }
  }
  if !admitted.created {
    let _ = admission.release_leaf(leaf)
    stop_proxy(proxy, worktree, directory)
    remove_scratch(scratch)
    return Err(refused("A durable XD drive is already running for this session; wait for it to finish or cancel it through the XD store"))
  }
  let pid = admitted.worker.pid ?? 0
  let running = xd_turn(active.store, active.home, turn.session, turn.task, fp"{turn.report}", "running", turn.generation, turn.submitted,
                        turn.verdict, turn.due, turn.point, pid, process_table.start_time(pid), null,
                        admitted.lease.name, admitted.worker.id, admitted.lease.epoch, active.sources.xd.display())
  let saved = match saved_turn(job, running) {
    Ok(found) => found,
    Err(failure) => {
      let _ = xd_delegation.cancel(context, admitted.lease.name, admitted.worker.id, turn.task, "the bridge could not record the XD worker", worktree, session.id, admitted.lease.epoch)
      let _ = admission.release_leaf(leaf)
      stop_proxy(proxy, worktree, directory)
      remove_scratch(scratch)
      return Err(XdError.Unstarted(failure.message))
    }
  }
  let finished = match xd_delegation.await_worker(context, admitted.lease.name, admitted.worker.id, OWNER_WAIT_MS) {
    Ok(found) => found,
    Err(failure) => {
      let _ = xd_delegation.cancel(context, admitted.lease.name, admitted.worker.id, turn.task, f"the bridge could not supervise the XD worker: {failure.message}", worktree, session.id, admitted.lease.epoch)
      let _ = admission.release_leaf(leaf)
      stop_proxy(proxy, worktree, directory)
      return record_failed(saved, active, turn_of(saved.session)?, scratch, f"The XD worker wait failed: {failure.message}")
    }
  }
  let _ = admission.release_leaf(leaf)
  stop_proxy(proxy, worktree, directory)
  let outcome = finished.outcome
  let exit_value = outcome.get("exit") ?? null
  let exit_code = if let Ok(found) = exit_value.require(Int) { found } else { null }
  if finished.verdict == xd_delegation.Cancelled {
    let report_value = read_report(out_path)
    if report_value != null {
      return finalize_report(saved, active, turn_of(saved.session)?, scratch, verb, report_value)
    }
    let fallback_generation = if turn.generation >= 1 { turn.generation } else { 1 }
    let report_map: Map[Any] = {generation: fallback_generation, submitted: turn.submitted, status: "done", point: null, verdict: "cancelled", due: null, outcome: null}
    return finalize_report(saved, active, turn_of(saved.session)?, scratch, verb, report_map)
  }
  if exit_code == null {
    let note = records.text(outcome, "note") ?? records.text(outcome, "phase") ?? "no exit status was written"
    return record_failed(saved, active, turn_of(saved.session)?, scratch, f"The XD owner worker ended without an exit status ({note})")
  }
  if (exit_code ?? 0) != 0 {
    let log_tail = records.tail(log_path.read_text() ?? "", 2000).trim()
    let message = if log_tail == "" { f"The XD owner program exited with status {exit_code ?? 0}" } else { f"The XD owner program exited with status {exit_code ?? 0}: {log_tail}" }
    return record_failed(saved, active, turn_of(saved.session)?, scratch, message)
  }
  let value = match records.read(out_path) {
    Ok(found) => found,
    Err(failure) => { return record_failed(saved, active, turn_of(saved.session)?, scratch, f"The XD owner program printed no Report: {failure.message}") }
  }
  finalize_report(saved, active, turn_of(saved.session)?, scratch, verb, value)
}

proc start_delegated(request: Start) -> Result[Map[Any], Error] {
  let switches = require_switches()?
  let target = target_of(request.tier)?
  let sources = resolve_sources(request.xfx_src, request.xd_src)?
  let modules = xd_modules(sources.xfx)?
  let profile = profile_of(request.tier, target)?
  let store = xd_store(request.store)?
  let home = xfx_home()?
  let lane = lane_git.worker_lane(request.cwd)?
  let cwd = fp"{lane.worktree}"
  let head = lane_git.head_of(cwd)?
  let base = records.text(request.scope, "base_revision") ?? ""
  let dirty = lane_git.read(cwd, ["status", "--porcelain", "--untracked-files=all"])? != ""
  let branch = lane_git.current_branch(cwd)?
  var scope_ok = true
  var reason: Str? = null
  if dirty {
    scope_ok = false
    reason = "Worker worktree must start clean"
  }
  if scope_ok and base != head {
    scope_ok = false
    reason = f"base_revision {base} differs from HEAD {head}"
  }
  let writable = match records.field(request.scope, "writable_paths").require(List[Str]) {
    Ok(found) => found
    Err(_) => { return Err(refused("scope writable_paths must be an array of strings")) }
  }
  let plan = plan_of(request.tier, switches, target)?
  let active = Active(target: target, sources: sources, modules: modules, profile: profile, store: store, home: home)
  let directory = lane.state_directory
  let id = f"usrw_{records.uuid()?}"
  let scratch_dir = if (directory.exists() ?? false) { directory } else { directory.parent() }
  let setup_scratch = f"{scratch_dir.display()}/{id}.xd-claim"
  let setup_context = match delegation_context(active, scratch_dir, fp"{cwd}", setup_scratch) {
    Ok(found) => found,
    Err(failure) => { return Err(refused(failure.message)) }
  }
  let claim = xd_delegation.Claim(cwd: lane.worktree, holder: id, target: directory.parent().parent().display(), base: base,
                                  writable: writable, branch: branch, scope_ok: scope_ok, reason: reason)
  let lease = match xd_delegation.ensure(setup_context, claim) {
    Ok(found) => found,
    Err(failure) => {
      remove_scratch(setup_scratch)
      return Err(refused(failure.message))
    }
  }
  remove_scratch(setup_scratch)
  let _ = lane_git.writable_state_directory(cwd)?
  let xd_session = random.secure_bytes(16)?.hex()
  let task = f"usr-{xd_session}"
  let report = directory / f"{id}.xd.json"
  let admitting = process.current_pid()?
  let turn = xd_turn(store, home, xd_session, task, report, "running", 0, false, null, null, null, admitting, process_table.start_time(admitting), null,
                     lease.name, null, lease.epoch, sources.xd.display())
  var record: Map[Any] = {
    schema_version: 5, id: id, cwd: lane.worktree, tier: request.tier, title: request.title, scope: request.scope, task: request.brief,
    lane_branch: branch, plan: plan, attempts: 1, execution: xd_execution(target, turn),
  }
  if let parent = worker_start.parent_id()? { record["admitting_parent"] = parent }
  if let owner = worker_control.current_owner() { record["owner"] = worker_control.owner_record(owner) }
  let job = worker_record.of(directory, record, id)?
  let saved = match worker_record.save(job) {
    Ok(found) => found,
    Err(failure) => {
      let _ = xd_delegation.release(setup_context, lane.worktree, id, lease.epoch)
      return Err(failure)
    }
  }
  match drive_once_delegated(saved, active, "admitted", claim, lease) {
    Ok(answer) => Ok(answer)
    Err(failure) => {
      if failure is XdError.Unstarted {
        let _ = xd_delegation.release(setup_context, lane.worktree, id, null)
        let location = directory / f"{id}.json"
        if location.exists()? { let _ = location.remove() }
      }
      Err(failure)
    }
  }
}

## Admits a new durable lane on the opencode-go XFX route and runs its first drive call.
export proc start(request: Start) -> Result[Map[Any], Error] {
  if xd_delegation.enabled() { return start_delegated(request) }
  let switches = require_switches()?
  let target = target_of(request.tier)?
  let sources = resolve_sources(request.xfx_src, request.xd_src)?
  let modules = xd_modules(sources.xfx)?
  let profile = profile_of(request.tier, target)?
  let store = xd_store(request.store)?
  let home = xfx_home()?
  let lane = lane_git.worker_lane(request.cwd)?
  let cwd = fp"{lane.worktree}"
  let _ = lane_git.writable_state_directory(cwd)?
  return Err(refused("Worker worktree must start clean")) when lane_git.read(cwd, ["status", "--porcelain", "--untracked-files=all"])? != ""
  let head = lane_git.head_of(cwd)?
  let base = records.text(request.scope, "base_revision") ?? ""
  return Err(refused(f"base_revision {base} differs from HEAD {head}")) when base != head
  let plan = plan_of(request.tier, switches, target)?
  let directory = lane.state_directory
  let id = f"usrw_{records.uuid()?}"
  let xd_session = random.secure_bytes(16)?.hex()
  let task = f"usr-{xd_session}"
  let report = directory / f"{id}.xd.json"
  let admitting = process.current_pid()?
  let turn = xd_turn(store, home, xd_session, task, report, "running", 0, false, null, null, null, admitting, process_table.start_time(admitting), null)
  var record: Map[Any] = {
    schema_version: 5, id, cwd: lane.worktree, tier: request.tier, title: request.title, scope: request.scope, task: request.brief,
    lane_branch: lane_git.current_branch(cwd)?, plan, attempts: 1, execution: xd_execution(target, turn),
  }
  if let parent = worker_start.parent_id()? { record["admitting_parent"] = parent }
  if let owner = worker_control.current_owner() { record["owner"] = worker_control.owner_record(owner) }
  let job = worker_record.of(directory, record, id)?
  settle_holder(lane)?
  worktree_lease.claim(directory, lane.worktree, id)?
  let saved = worker_record.save(job) ?? { |failure| let _ = worktree_lease.release(directory, lane.worktree, id); return Err(failure) }
  let active = Active(target:, sources:, modules:, profile:, store:, home:)
  match drive_once(saved, active, "admitted") {
    Ok(answer) => Ok(answer)
    Err(failure) => {
      if failure is XdError.Unstarted {
        let _ = worktree_lease.release(directory, lane.worktree, id)
        let location = directory / f"{id}.json"
        if location.exists()? { let _ = location.remove() }
      }
      Err(failure)
    }
  }
}

## Runs another drive call of an existing durable lane, reconciling its store and recording the Report.
export proc drive(request: Drive) -> Result[Map[Any], Error] {
  let switches = require_switches()?
  let sources = resolve_sources(request.xfx_src, request.xd_src)?
  let modules = xd_modules(sources.xfx)?
  let place = session_location.resolve_for_change(request.cwd, request.id)?
  let held = worker_session.hold(place, request.id)?
  defer { let _ = session_lock.release(held.lock) }
  let job = held.job
  let session = job.session
  let turn = turn_of(session)?
  return Err(refused("A durable XD drive is already running for this session; wait for it to finish or cancel it through the XD store")) when turn.status == "running" and snapshots.xd_owner_alive(turn)
  let target = session.target
  if target.executor != session_record.Xfx or target.provider != PROVIDER {
    return Err(refused("The durable XD lane requires the opencode-go XFX route"))
  }
  let profile = profile_of(session.tier, target)?
  let store = fp"{turn.store}"
  if let given = request.store {
    if path.absolute(fp"{given}")? != store { return Err(refused(f"The durable XD task is bound to store {turn.store}")) }
  }
  let home = fp"{turn.home}"
  let active = Active(target:, sources:, modules:, profile:, store:, home:)
  if xd_delegation.enabled() {
    let claim = delegation_claim(session, job.directory, session.cwd)
    let context = match delegation_context(active, job.directory, fp"{session.cwd}", f"{job.directory.display()}/{session.id}.xd-drive") {
      Ok(found) => found,
      Err(failure) => { return Err(refused(failure.message)) }
    }
    let ensured = match xd_delegation.ensure(context, claim) {
      Ok(found) => found,
      Err(failure) => { return Err(refused(failure.message)) }
    }
    let answered: Result[Map[Any], Error] = match drive_once_delegated(job, active, "driven", claim, ensured) {
      Ok(answer) => Ok(answer),
      Err(failure) => {
        if failure is XdError.Unstarted { let _ = xd_delegation.release(context, session.cwd, session.id, null) }
        Err(failure)
      }
    }
    return answered
  }
  let was_held = worktree_lease.holder(job.directory, session.cwd)? == session.id
  worktree_lease.ensure(job.directory, session.cwd, session.id)?
  match drive_once(job, active, "driven") {
    Ok(answer) => Ok(answer)
    Err(failure) => {
      if failure is XdError.Unstarted and !was_held { let _ = worktree_lease.release(job.directory, session.cwd, session.id) }
      Err(failure)
    }
  }
}
