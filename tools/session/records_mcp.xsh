##! Read-only MCP server for XFX and XD worker records: worker_list, worker_status and worker_receipts.
##!
##! Reads FX_HOME child records, XFX usage through `xfx observe --json` (validated by the observe
##! module's session.observe/v1 parser) and the XD store through `xd.xsh observe` and `xd.xsh show`.
##! It executes no worker, writes no state and reads no bridge state or harness switches.

use observe
use view

error RecordsError = Failed(message: Str)

const SERVER_NAME = "usr-session-records"
const SERVER_VERSION = "0.1.0"
const PROTOCOL_VERSION = "2025-06-18"
const INVALID_PARAMS = -32602
const UNKNOWN_METHOD = -32601
const SESSION_ID = rx"^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$"
const TOOL_NAMES = ["worker_list", "worker_status", "worker_receipts"]

type Captured = {ok: Bool, out: Str, err: Str}
type Places = {fx_home: Path, xfx_state: Path, xd_state: Path}
type Xd = {src: Str?, script: Str}
type Route = {provider: Str?, model: Str?, effort: Str?}
type OwnerChange = {session: Str, at: Int?}
type Question = {id: Str?, text: Str?, asked_at: Int?}
type ChildRecord = {
  parent: Str,
  owner: Str,
  workspace: Str,
  state: Str,
  owner_history: List[OwnerChange],
  pending_question: Question?,
  steer_count: Int,
  pending_steers: Int,
  route: Route?,
  route_status: Str?,
  worktree: Str?,
  branch: Str?,
  lease: Str?,
  lease_epoch: Int?,
  worker: Str?,
}
type Child = {id: Str, record: ChildRecord}
type Effect = {key: Str?, operation: Str?, state: Str?, note: Str?, resolution: Str?}
type WorkerRecord = {
  task_id: Str,
  kind: Str,
  phase: Str?,
  task_phase: Str?,
  verdict: Str?,
  pid: Int?,
  start: Int?,
  exit: Int?,
  effects: List[Effect],
}
type LeaseRecord = {
  task_id: Str,
  kind: Str,
  phase: Str?,
  verdict: Str?,
  state: Str?,
  epoch: Int?,
  holder: Str?,
  target: Str?,
  base: Str?,
  branch: Str?,
  writable: List[Str],
  refused: Str?,
  claimed_at: Int?,
  effects: List[Effect],
}
type Links = {lease: LeaseRecord?, worker: WorkerRecord?}
type UsageRow = {
  request_id: Str?,
  purpose: Str,
  status: Str,
  model: Str?,
  effort: Str?,
  input_tokens: Int?,
  output_tokens: Int?,
  reasoning_tokens: Int?,
  cache_read_tokens: Int?,
  cache_write_tokens: Int?,
  unknown: List[Str],
}
type Totals = {
  calls: Int,
  input_tokens: Int?,
  output_tokens: Int?,
  reasoning_tokens: Int?,
  cache_read_tokens: Int?,
  cache_write_tokens: Int?,
  unknown: Map[Int],
}

proc failed(message: Str) -> Error {
  RecordsError.Failed(message)
}

proc text_env(name: Str) -> Str? {
  match env.get(name) {
    Ok(value) => if value.trim() == "" { null } else { value }
    Err(_) => null
  }
}

proc places_of() -> Result[Places, Error] {
  let home = text_env("HOME") ?? ""
  let root = if home == "" { p"." } else { fp"{home}" }
  let roots = observe.roots(root)
  Ok(Places(fx_home: roots.legacy, xfx_state: roots.xfx, xd_state: roots.xd))
}

proc source_map(places: Places, store: Path) -> Map[Any] {
  {
    fx_home: places.fx_home.display(),
    xfx_state_home: places.xfx_state.display(),
    xd_store: store.display(),
  }
}

proc child_store(places: Places) -> Result[Path, Error] {
  let base = places.fx_home / "sessions/v2"
  if !(base.is_dir() ?? false) {
    return Err(failed(f"FX_HOME session store is missing: {base.display()} (set FX_HOME)"))
  }
  Ok(base)
}

proc xd_store_of(places: Places) -> Result[Path, Error] {
  let store = if let given = text_env("XFX_XD_STORE") { fp"{given}" } else { places.xd_state / "fleet.sqlite" }
  if !(store.is_file() ?? false) {
    return Err(failed(f"XD store is missing: {store.display()} (set XFX_XD_STORE or XD_STATE_HOME)"))
  }
  Ok(store)
}

proc xd_of() -> Result[Xd, Error] {
  if let src = text_env("XD_SRC") {
    let script = fp"{src}/xd.xsh"
    if !(script.is_file() ?? false) { return Err(failed(f"XD_SRC has no xd.xsh: {src}")) }
    return Ok(Xd(src: src, script: script.display()))
  }
  match process.which("xd.xsh") {
    Ok(found) => Ok(Xd(src: null, script: found.display())),
    Err(_) => Err(failed("xd.xsh is unavailable: set XD_SRC to the XD checkout or put xd.xsh on PATH")),
  }
}

proc xfx_command() -> Result[Str, Error] {
  if let given = text_env("XFX_EXEC") { return Ok(given) }
  match process.which("xfx") {
    Ok(_) => Ok("xfx"),
    Err(_) => Err(failed("xfx executable is unavailable: set XFX_EXEC or put xfx on PATH")),
  }
}

proc require_xfx() -> Result[Unit, Error] {
  let _ = xfx_command()?
  Ok(())
}

proc run_command(command: Str, words: List[Str], overlay: Map[Str], label: Str) -> Result[Captured, Error] {
  let outcome = env (overlay) { try { run.capture --text --timeout=30s $command @words } }
  match outcome {
    Err(error) => Err(failed(f"cannot run {label}: {error.message}")),
    Ok(found) => Ok(Captured(ok: found.status.ok, out: found.stdout, err: found.stderr)),
  }
}

proc run_xd(xd: Xd, words: List[Str]) -> Result[Captured, Error] {
  if let src = xd.src {
    guard let runtime = applet.current_exe() else { return Err(failed("cannot resolve the XSH runtime")) }
    return run_command(runtime.display(), [xd.script, @words], {XSH_MODULE_PATH: src, XSH_PREPARED_CACHE: "off"}, "xd.xsh")
  }
  run_command(xd.script, words, {}, "xd.xsh")
}

proc observe_document(places: Places, id: Str) -> Result[Map[Any], Error] {
  let command = xfx_command()?
  let captured = run_command(command, ["observe", "--json", "--session", id], {
    FX_HOME: places.fx_home.display(),
    XFX_STATE_HOME: places.xfx_state.display(),
    XD_STATE_HOME: places.xd_state.display(),
  }, "xfx observe")?
  if !captured.ok {
    let detail = captured.err.trim()
    return Err(failed(f"xfx observe failed for {id}: " + (if detail != "" { detail } else { "exit status nonzero" })))
  }
  match observe.parse(captured.out, id) {
    Ok(document) => Ok(document),
    Err(failure) => Err(failed(f"xfx observe failed for {id}: {failure.message}")),
  }
}

proc xd_observe(xd: Xd, store: Path) -> Result[List[Map[Any]], Error] {
  let captured = run_xd(xd, ["observe", store.display(), "--jsonl"])?
  if !captured.ok {
    let detail = captured.err.trim()
    return Err(failed("xd.xsh observe failed: " + (if detail != "" { detail } else { "exit status nonzero" })))
  }
  var elements: List[Map[Any]] = []
  for line in captured.out.split("\n") {
    let trimmed = line.trim()
    if trimmed == "" { continue }
    let decoded = match json.decode(trimmed) {
      Ok(value) => value,
      Err(error) => { return Err(failed(f"invalid xd.xsh observe output: {error.message}")) }
    }
    guard let fields = view.fields(decoded) else { return Err(failed("invalid xd.xsh observe output: expected an object")) }
    if view.text_member(fields, "task_id") == null { return Err(failed("invalid xd.xsh observe output: missing task_id")) }
    elements += [fields]
  }
  Ok(elements)
}

proc xd_show(xd: Xd, store: Path, task: Str) -> Result[Map[Any], Error] {
  let captured = run_xd(xd, ["show", store.display(), task])?
  if !captured.ok {
    let detail = captured.err.trim()
    return Err(failed(f"xd.xsh show {task} failed: " + (if detail != "" { detail } else { "exit status nonzero" })))
  }
  let decoded = match json.decode(captured.out) {
    Ok(value) => value,
    Err(error) => { return Err(failed(f"invalid xd.xsh show output for {task}: {error.message}")) }
  }
  guard let fields = view.fields(decoded) else { return Err(failed(f"invalid xd.xsh show output for {task}: expected an object")) }
  if view.fields(fields.get("task") ?? null) == null {
    return Err(failed(f"invalid xd.xsh show output for {task}: missing task"))
  }
  Ok(fields)
}

proc find_element(elements: List[Map[Any]], task: Str) -> Map[Any]? {
  for element in elements {
    if view.text_member(element, "task_id") == task { return element }
  }
  null
}

proc decode_state(row: Map[Any], field: Str) -> Result[Map[Any]?, Error] {
  let value = row.get(field) ?? null
  if value == null { return Ok(null) }
  guard let text = view.string(value) else { return Err(failed(f"invalid XD {field}: expected a JSON string or null")) }
  if text.trim() == "" { return Ok(null) }
  let decoded = match json.decode(text) {
    Ok(found) => found,
    Err(error) => { return Err(failed(f"invalid XD {field} JSON: {error.message}")) }
  }
  guard let fields = view.fields(decoded) else { return Err(failed(f"invalid XD {field} JSON: expected an object")) }
  Ok(fields)
}

proc effects_of(element: Map[Any]) -> List[Effect] {
  var effects: List[Effect] = []
  for item in view.elements(element.get("effects") ?? null) {
    effects += [Effect(
      key: view.text_member(item, "key"),
      operation: view.text_member(item, "operation"),
      state: view.text_member(item, "state"),
      note: view.text_member(item, "note"),
      resolution: view.text_member(item, "resolution"),
    )]
  }
  effects
}

proc worker_record_of(element: Map[Any], shown: Map[Any], task: Str) -> Result[WorkerRecord, Error] {
  let row = view.fields(shown.get("task") ?? null) ?? {}
  let checkpoint = decode_state(row, "checkpoint")?
  let value = decode_state(row, "value")?
  var state: Any = null
  if let found = checkpoint { state = found }
  if state == null and value != null { state = value }
  var phase: Str? = null
  var pid: Int? = null
  var start: Int? = null
  if let found = view.fields(state) {
    phase = view.text_member(found, "phase")
    pid = view.integer(view.member(found, "pid"))
    start = view.integer(view.member(found, "start"))
  }
  var exit: Int? = null
  if let found = value {
    exit = view.integer(view.member(found, "exit"))
  }
  Ok(WorkerRecord(
    task_id: task,
    kind: "xd.worker",
    phase: phase,
    task_phase: view.text_member(row, "phase"),
    verdict: view.text_member(row, "verdict"),
    pid: pid,
    start: start,
    exit: exit,
    effects: effects_of(element),
  ))
}

proc lease_record_of(element: Map[Any], shown: Map[Any], task: Str) -> Result[LeaseRecord, Error] {
  let row = view.fields(shown.get("task") ?? null) ?? {}
  let checkpoint = decode_state(row, "checkpoint")?
  let value = decode_state(row, "value")?
  var state: Any = null
  if let found = checkpoint { state = found }
  if state == null and value != null { state = value }
  var state_name: Str? = null
  var epoch: Int? = null
  var holder: Str? = null
  var target: Str? = null
  var base: Str? = null
  var branch: Str? = null
  var refused: Str? = null
  var claimed_at: Int? = null
  var writable: List[Str] = []
  if let found = view.fields(state) {
    state_name = view.text_member(found, "state")
    epoch = view.integer(view.member(found, "epoch"))
    holder = view.text_member(found, "holder")
    target = view.text_member(found, "target")
    base = view.text_member(found, "base")
    branch = view.text_member(found, "branch")
    refused = view.text_member(found, "refused")
    claimed_at = view.integer(view.member(found, "claimed_at"))
    writable = [view.string(item) ?? "" for item in view.elements(found.get("writable") ?? null)]
  }
  Ok(LeaseRecord(
    task_id: task,
    kind: "xd.lease",
    phase: view.text_member(row, "phase"),
    verdict: view.text_member(row, "verdict"),
    state: state_name,
    epoch: epoch,
    holder: holder,
    target: target,
    base: base,
    branch: branch,
    writable: writable,
    refused: refused,
    claimed_at: claimed_at,
    effects: effects_of(element),
  ))
}

proc lease_prefix(worker: Str?) -> Str? {
  guard let reference = worker else { return null }
  let parts = reference.split("/")
  if parts.len() != 2 or parts[0] == "" or parts[1] == "" { return null }
  parts[0]
}

proc links_from(elements: List[Map[Any]], xd: Xd, store: Path, record: ChildRecord) -> Result[Links, Error] {
  var lease_name: Str? = record.lease
  if let reference = record.worker {
    guard let prefix = lease_prefix(reference) else {
      return Err(failed(f"invalid XD worker reference on child record: {reference}"))
    }
    if lease_name == null { lease_name = prefix }
  }
  var worker_record: WorkerRecord? = null
  var lease_record: LeaseRecord? = null
  if record.worker != null or record.lease_epoch != null {
    if let reference = record.worker {
      guard let element = find_element(elements, reference) else {
        return Err(failed(f"XD worker record {reference} is missing from store {store.display()}"))
      }
      let shown = xd_show(xd, store, reference)?
      worker_record = worker_record_of(element, shown, reference)?
    }
    if let name = lease_name {
      guard let element = find_element(elements, name) else {
        return Err(failed(f"XD lease record {name} is missing from store {store.display()}"))
      }
      let shown = xd_show(xd, store, name)?
      lease_record = lease_record_of(element, shown, name)?
    }
  }
  Ok(Links(lease: lease_record, worker: worker_record))
}

proc linked_records(xd: Xd, store: Path, record: ChildRecord) -> Result[Links, Error] {
  if record.worker == null and record.lease_epoch == null { return Ok(Links(lease: null, worker: null)) }
  let elements = xd_observe(xd, store)?
  links_from(elements, xd, store, record)
}

proc parse_owner_history(record: Map[Any], path: Path) -> Result[List[OwnerChange], Error] {
  let raw = record.get("owner_history") ?? null
  if raw == null { return Ok([]) }
  if !(raw is List[Any]) {
    return Err(failed(f"invalid child record {path.display()}: owner_history must be an array"))
  }
  var rows: List[OwnerChange] = []
  for item in view.elements(raw) {
    guard let fields = view.fields(item) else {
      return Err(failed(f"invalid child record {path.display()}: owner_history entry must be an object"))
    }
    guard let session = view.text_member(fields, "session") else {
      return Err(failed(f"invalid child record {path.display()}: owner_history entry needs a session"))
    }
    if session == "" {
      return Err(failed(f"invalid child record {path.display()}: owner_history entry needs a session"))
    }
    rows += [OwnerChange(session: session, at: view.integer(view.member(fields, "at")))]
  }
  Ok(rows)
}

proc parse_question(record: Map[Any], path: Path) -> Result[Question?, Error] {
  let raw = record.get("question") ?? null
  if raw == null { return Ok(null) }
  guard let fields = view.fields(raw) else {
    return Err(failed(f"invalid child record {path.display()}: question must be an object"))
  }
  if view.member(fields, "answered_at") != null { return Ok(null) }
  Ok(Question(
    id: view.text_member(fields, "id"),
    text: view.text_member(fields, "text"),
    asked_at: view.integer(view.member(fields, "asked_at")),
  ))
}

proc parse_route(record: Map[Any], path: Path) -> Result[Route?, Error] {
  let raw = record.get("route") ?? null
  if raw == null { return Ok(null) }
  guard let fields = view.fields(raw) else {
    return Err(failed(f"invalid child record {path.display()}: route must be an object"))
  }
  Ok(Route(
    provider: view.text_member(fields, "provider"),
    model: view.text_member(fields, "model"),
    effort: view.text_member(fields, "effort"),
  ))
}

proc child_record(fields: Map[Any], path: Path) -> Result[ChildRecord, Error] {
  if "v" in fields or !("parent" in fields) {
    guard let version = view.integer(fields.get("v") ?? null) else {
      return Err(failed(f"invalid child record {path.display()}: missing version"))
    }
    if version != 1 { return Err(failed(f"foreign child record version {version} in {path.display()}")) }
  }
  guard let parent = view.text_member(fields, "parent") else {
    return Err(failed(f"invalid child record {path.display()}: missing parent"))
  }
  if parent == "" { return Err(failed(f"invalid child record {path.display()}: missing parent")) }
  let owner_value = view.text_member(fields, "owner") ?? ""
  let owner = if owner_value == "" { parent } else { owner_value }
  let steers = view.elements(fields.get("steers") ?? null)
  let steer_count = view.integer(view.member(fields, "steer_count")) ?? steers.len()
  Ok(ChildRecord(
    parent: parent,
    owner: owner,
    workspace: view.text_member(fields, "workspace") ?? "",
    state: view.text_member(fields, "state") ?? "completed",
    owner_history: parse_owner_history(fields, path)?,
    pending_question: parse_question(fields, path)?,
    steer_count: steer_count,
    pending_steers: steers.len(),
    route: parse_route(fields, path)?,
    route_status: view.text_member(fields, "route_status"),
    worktree: view.text_member(fields, "worktree"),
    branch: view.text_member(fields, "branch"),
    lease: view.text_member(fields, "lease"),
    lease_epoch: view.integer(view.member(fields, "lease_epoch")),
    worker: view.text_member(fields, "worker"),
  ))
}

proc load_child_at(base: Path, id: Str) -> Result[ChildRecord, Error] {
  let path = base / f"{id}/child.json"
  if !(path.is_file() ?? false) { return Err(failed(f"unknown child session: {id}")) }
  let text = match path.read_text() {
    Ok(found) => found,
    Err(error) => { return Err(failed(f"cannot read child record {path.display()}: {error.message}")) }
  }
  let decoded = match json.decode(text) {
    Ok(value) => value,
    Err(error) => { return Err(failed(f"invalid child record {path.display()}: {error.message}")) }
  }
  guard let fields = view.fields(decoded) else {
    return Err(failed(f"invalid child record {path.display()}: expected an object"))
  }
  child_record(fields, path)
}

proc load_child(places: Places, id: Str) -> Result[ChildRecord, Error] {
  if !SESSION_ID.matches(id) { return Err(failed(f"invalid session id: {id}")) }
  let base = child_store(places)?
  load_child_at(base, id)
}

proc has_session(places: Places, id: Str) -> Bool {
  for base in [places.fx_home, places.xfx_state] {
    let directory = base / f"sessions/v2/{id}"
    if ((directory / "checkpoint.json").is_file() ?? false) { return true }
    if ((directory / "log.jsonl").is_file() ?? false) { return true }
    if ((directory / "segments").is_dir() ?? false) { return true }
  }
  false
}

proc list_children(places: Places) -> Result[List[Child], Error] {
  let base = child_store(places)?
  let listing = match fs.children(base) {
    Ok(rows) => rows,
    Err(error) => { return Err(failed(f"cannot read XFX child records {base.display()}: {error.message}")) }
  }
  var ids: List[Str] = []
  for row in listing {
    if row.kind != "dir" { continue }
    if !SESSION_ID.matches(row.name) { continue }
    if !((base / f"{row.name}/child.json").is_file() ?? false) { continue }
    ids += [row.name]
  }
  var children: List[Child] = []
  for id in ids |> sort {
    children += [Child(id: id, record: load_child_at(base, id)?)]
  }
  Ok(children)
}

proc usage_rows_of(doc: Map[Any]) -> List[UsageRow] {
  var rows: List[UsageRow] = []
  for item in view.elements(doc.get("usage") ?? null) {
    rows += [UsageRow(
      request_id: view.text_member(item, "request_id"),
      purpose: view.text_member(item, "purpose") ?? "",
      status: view.text_member(item, "status") ?? "",
      model: view.text_member(item, "model"),
      effort: view.text_member(item, "effort"),
      input_tokens: view.integer(view.member(item, "input_tokens")),
      output_tokens: view.integer(view.member(item, "output_tokens")),
      reasoning_tokens: view.integer(view.member(item, "reasoning_tokens")),
      cache_read_tokens: view.integer(view.member(item, "cache_read_tokens")),
      cache_write_tokens: view.integer(view.member(item, "cache_write_tokens")),
      unknown: [view.string(entry) ?? "" for entry in view.elements(view.member(item, "unknown"))],
    )]
  }
  rows
}

proc sum_known(values: List[Int?]) -> Int? {
  var total = 0
  var known = 0
  for value in values {
    if let number = value { total += number; known += 1 }
  }
  if known == 0 { null } else { total }
}

proc missing_count(values: List[Int?]) -> Int {
  var count = 0
  for value in values {
    if value == null { count += 1 }
  }
  count
}

proc totals_of(rows: List[UsageRow]) -> Totals {
  var unknown: Map[Int] = {}
  unknown["input_tokens"] = missing_count([row.input_tokens for row in rows])
  unknown["output_tokens"] = missing_count([row.output_tokens for row in rows])
  unknown["reasoning_tokens"] = missing_count([row.reasoning_tokens for row in rows])
  unknown["cache_read_tokens"] = missing_count([row.cache_read_tokens for row in rows])
  unknown["cache_write_tokens"] = missing_count([row.cache_write_tokens for row in rows])
  Totals(
    calls: rows.len(),
    input_tokens: sum_known([row.input_tokens for row in rows]),
    output_tokens: sum_known([row.output_tokens for row in rows]),
    reasoning_tokens: sum_known([row.reasoning_tokens for row in rows]),
    cache_read_tokens: sum_known([row.cache_read_tokens for row in rows]),
    cache_write_tokens: sum_known([row.cache_write_tokens for row in rows]),
    unknown: unknown,
  )
}

proc row_json(row: UsageRow) -> Map[Any] {
  {
    request_id: row.request_id,
    purpose: row.purpose,
    status: row.status,
    model: row.model,
    effort: row.effort,
    input_tokens: row.input_tokens,
    output_tokens: row.output_tokens,
    reasoning_tokens: row.reasoning_tokens,
    cache_read_tokens: row.cache_read_tokens,
    cache_write_tokens: row.cache_write_tokens,
    unknown: row.unknown,
  }
}

proc workspace_of(given: Str?) -> Result[Path, Error] {
  let text = (given ?? "").trim()
  let raw = if text == "" {
    match fs.cwd() {
      Ok(found) => found,
      Err(error) => { return Err(failed(f"cannot resolve the working directory: {error.message}")) }
    }
  } else {
    fp"{text}"
  }
  match raw.resolve() {
    Ok(found) => Ok(found),
    Err(error) => Err(failed(f"cannot resolve workspace {raw.display()}: {error.message}")),
  }
}

proc validate_arguments(arguments: Map[Any], allowed: List[Str]) -> Result[Unit, Error] {
  for {key} in arguments {
    if !(key in allowed) { return Err(failed(f"Unknown tool argument: {key}")) }
  }
  Ok(())
}

proc text_argument(arguments: Map[Any], name: Str) -> Result[Str?, Error] {
  if !(name in arguments) { return Ok(null) }
  if let text = view.string(arguments.get(name) ?? null) { return Ok(text) }
  Err(failed(f"{name} must be a string"))
}

proc required_session(arguments: Map[Any]) -> Result[Str, Error] {
  let given = text_argument(arguments, "session_id")?
  let text = (given ?? "").trim()
  if text == "" { return Err(failed("Missing tool argument: session_id")) }
  Ok(text)
}

proc member_for_workspace(places: Places, id: Str, workspace: Path) -> Result[ChildRecord, Error] {
  let record = load_child(places, id)?
  if record.workspace != workspace.display() {
    return Err(failed(f"child session {id} is not in workspace {workspace.display()}"))
  }
  Ok(record)
}

proc worker_list(arguments: Map[Any]) -> Result[Any, Error] {
  validate_arguments(arguments, ["cwd"])?
  let workspace = workspace_of(text_argument(arguments, "cwd")?)?
  let places = places_of()?
  let _ = child_store(places)?
  let store = xd_store_of(places)?
  let xd = xd_of()?
  require_xfx()?
  let elements = xd_observe(xd, store)?
  let children = list_children(places)?
  var workers: List[Any] = []
  for child in children {
    let record = child.record
    if record.workspace != workspace.display() { continue }
    let links = links_from(elements, xd, store, record)?
    var worker_phase: Str? = null
    var worker_verdict: Str? = null
    if let found = links.worker {
      worker_phase = found.phase
      worker_verdict = found.verdict
    }
    var totals: Totals? = null
    if has_session(places, child.id) {
      totals = totals_of(usage_rows_of(observe_document(places, child.id)?))
    }
    let row: Map[Any] = {
      session: child.id,
      state: record.state,
      owner: record.owner,
      parent: record.parent,
      owner_history: record.owner_history,
      worktree: record.worktree,
      branch: record.branch,
      lease: record.lease,
      lease_epoch: record.lease_epoch,
      worker: record.worker,
      route: record.route,
      worker_phase: worker_phase,
      worker_verdict: worker_verdict,
      totals: totals,
    }
    workers += [row]
  }
  Ok({workspace: workspace.display(), source: source_map(places, store), workers: workers})
}

proc worker_status(arguments: Map[Any]) -> Result[Any, Error] {
  validate_arguments(arguments, ["cwd", "session_id"])?
  let workspace = workspace_of(text_argument(arguments, "cwd")?)?
  let id = required_session(arguments)?
  let places = places_of()?
  let store = xd_store_of(places)?
  let xd = xd_of()?
  let record = member_for_workspace(places, id, workspace)?
  let links = linked_records(xd, store, record)?
  Ok({
    session: id,
    workspace: record.workspace,
    state: record.state,
    owner: record.owner,
    parent: record.parent,
    owner_history: record.owner_history,
    lineage: {parent: record.parent, relation: "subagent"},
    pending_question: record.pending_question,
    steers: record.steer_count,
    pending_steers: record.pending_steers,
    route: record.route,
    route_status: record.route_status,
    worktree: record.worktree,
    branch: record.branch,
    lease: record.lease,
    lease_record: links.lease,
    worker: record.worker,
    worker_record: links.worker,
    source: source_map(places, store),
  })
}

proc worker_receipts(arguments: Map[Any]) -> Result[Any, Error] {
  validate_arguments(arguments, ["cwd", "session_id"])?
  let workspace = workspace_of(text_argument(arguments, "cwd")?)?
  let id = required_session(arguments)?
  let places = places_of()?
  let _ = child_store(places)?
  let store = xd_store_of(places)?
  let xd = xd_of()?
  require_xfx()?
  let record = member_for_workspace(places, id, workspace)?
  let doc = observe_document(places, id)?
  let rows = usage_rows_of(doc)
  let links = linked_records(xd, store, record)?
  Ok({
    session: id,
    workspace: record.workspace,
    rows: [row_json(row) for row in rows],
    totals: totals_of(rows),
    xd: {store: store.display(), lease: links.lease, worker: links.worker},
    source: source_map(places, store),
  })
}

proc perform(name: Str, arguments: Map[Any]) -> Result[Any, Error] {
  match name {
    "worker_list" => worker_list(arguments),
    "worker_status" => worker_status(arguments),
    "worker_receipts" => worker_receipts(arguments),
    else => Err(failed(f"Unknown tool: {name}")),
  }
}

proc tool_definitions() -> List[Any] {
  [
    {
      name: "worker_list",
      description: "Read-only: list the XFX child workers whose recorded workspace is cwd, with their XD worker phase and verdict and XFX usage totals. Reads FX_HOME child records and session observation, the XD store through xd.xsh observe and show, and runs no worker.",
      inputSchema: {
        type: "object",
        properties: {cwd: {type: "string", description: "Workspace directory; defaults to the server's working directory."}},
        required: [],
        additionalProperties: false,
      },
    },
    {
      name: "worker_status",
      description: "Read-only: report one child session's state, owner, lineage, pending question, steer counts, route, worktree, lease record and XD worker record (phase, pid, verdict, exit and effects).",
      inputSchema: {
        type: "object",
        properties: {
          cwd: {type: "string", description: "Workspace directory; defaults to the server's working directory."},
          session_id: {type: "string", description: "XFX child session id."},
        },
        required: ["session_id"],
        additionalProperties: false,
      },
    },
    {
      name: "worker_receipts",
      description: "Read-only: report the XFX usage rows and totals for one child session (purpose, model, effort, input/output/reasoning/cache tokens, request_id, status), plus the XD worker record's exit status, verdict and effects when present.",
      inputSchema: {
        type: "object",
        properties: {
          cwd: {type: "string", description: "Workspace directory; defaults to the server's working directory."},
          session_id: {type: "string", description: "XFX child session id."},
        },
        required: ["session_id"],
        additionalProperties: false,
      },
    },
  ]
}

proc send_line(value: Map[Any]) -> Result[Unit, Error] {
  io.write_stdout(json.encode(value)? + "\n")?
  io.flush_stdout()
  Ok(())
}

proc reply_result(id: Any, result: Any) -> Result[Unit, Error] {
  send_line({jsonrpc: "2.0", id: id, result: result})
}

proc reply_error(id: Any, code: Int, message: Str) -> Result[Unit, Error] {
  send_line({jsonrpc: "2.0", id: id, error: {code: code, message: message}})
}

proc reply_tool_error(id: Any, message: Str) -> Result[Unit, Error] {
  reply_result(id, {content: [{type: "text", text: f"Error: {message}"}], isError: true})
}

proc tools_call(id: Any, message: Map[Any]) -> Result[Unit, Error] {
  let params = view.fields(message.get("params") ?? null) ?? {}
  let name = view.text_member(params, "name") ?? ""
  if !(name in TOOL_NAMES) { return reply_error(id, INVALID_PARAMS, "Unknown tool") }
  var arguments: Map[Any] = {}
  let raw = params.get("arguments") ?? null
  if raw != null {
    guard let given = view.fields(raw) else { return reply_tool_error(id, "Tool arguments must be an object") }
    arguments = given
  }
  match perform(name, arguments) {
    Ok(result) => match json.encode(result) {
      Ok(text) => reply_result(id, {content: [{type: "text", text: text}]}),
      Err(error) => reply_tool_error(id, f"cannot encode result: {error.message}"),
    },
    Err(failure) => reply_tool_error(id, failure.message),
  }
}

proc answer_line(line: Str) -> Result[Unit, Error] {
  let decoded = match json.decode(line) {
    Ok(value) => value,
    Err(_) => { eprint "usr-session-records: invalid MCP JSON"; return Ok(()) }
  }
  guard let message = view.fields(decoded) else { return Ok(()) }
  if !("id" in message) { return Ok(()) }
  let id = message.get("id") ?? null
  let method = view.text_member(message, "method") ?? ""
  match method {
    "initialize" => reply_result(id, {
      protocolVersion: PROTOCOL_VERSION,
      capabilities: {tools: {listChanged: false}},
      serverInfo: {name: SERVER_NAME, version: SERVER_VERSION},
    }),
    "ping" => reply_result(id, {}),
    "tools/list" => reply_result(id, {tools: tool_definitions()}),
    "tools/call" => tools_call(id, message),
    "notifications/initialized" => Ok(()),
    else => reply_error(id, UNKNOWN_METHOD, f"Method not found: {method}"),
  }
}

proc serve() -> Result[Unit, Error] {
  loop {
    let line = match io.stdin_line() {
      Ok(found) => found,
      Err(error) => { return Err(failed(f"cannot read standard input: {error.message}")) }
    }
    if line == "" { return Ok(()) }
    let trimmed = line.trim()
    if trimmed == "" { continue }
    answer_line(trimmed)?
  }
  Ok(())
}

proc main() -> Result[Unit, Error] {
  if args != [] { return Err(failed("usage: sh tools/session/records-mcp.sh (serves MCP over stdin and stdout, no arguments)")) }
  serve()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"usr-session-records: {failure.message}"
    exit 1
  }
}
