##! Shared read-only readers for XFX child records, `xfx observe --json` documents and the XD store.
##!
##! Used by the read-only records MCP adapter (`records_mcp.xsh`) and the bridge's durable session
##! reporting (`tools/subagent-bridge/src/durable_sessions.xsh`). It executes no worker, writes no
##! state and never opens an XD SQLite store directly.

use observe
use view

## A reader failure: invalid input, missing source, dependency failure or corrupt record.
export error RecordsError = Invalid(field: Str, reason: Str) | Missing(resource: Str, path: Str, hint: Str) | Dependency(tool: Str, detail: Str) | Corrupt(resource: Str, path: Str, reason: Str)
## The session id shape the records adapter accepts.
export const SESSION_ID = rx"^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$"

## The child lifecycle state stored in an XFX child record.
export enum ChildState: Str {
  ChildQueued = "queued",
  ChildRunning = "running",
  ChildQuestion = "question",
  ChildCompleted = "completed",
  ChildFailed = "failed",
  ChildCancelled = "cancelled",
  ChildRefused = "refused",
  ChildStepLimit = "step_limit",
  ChildTokenLimit = "token_limit",
  ChildStoppedOn = "stopped_on",
}

## The route state of the recorded child attempt.
export enum RouteStatus: Str {
  RoutePending = "pending",
  RouteSelected = "selected",
  RouteSkipped = "skipped",
  RouteFallback = "fallback",
  RouteExhausted = "exhausted",
}

## The XD task kinds delegation reads.
export enum XdKind: Str {
  XdLease = "xd.lease",
  XdWorker = "xd.worker",
}

## The XD task phase of one task row.
export enum TaskPhase: Str {
  PhaseReady = "ready",
  PhaseJoining = "joining",
  PhaseSleeping = "sleeping",
  PhasePerforming = "performing",
  PhaseClosing = "closing",
  PhaseDone = "done",
}

## The XD task verdict.
export enum Verdict: Str {
  TaskCompleted = "completed",
  TaskFailed = "failed",
  TaskCancelled = "cancelled",
  TaskFaulted = "faulted",
}

## The XD worker checkpoint or outcome phase.
export enum WorkerPhase: Str {
  WorkerLaunching = "launching",
  WorkerChecking = "checking",
  WorkerRunning = "running",
  WorkerStopping = "stopping",
  WorkerExited = "exited",
  WorkerStopped = "stopped",
  WorkerFailed = "failed",
  WorkerCancelled = "cancelled",
}

## The XD lease state.
export enum LeaseState: Str {
  LeaseHeld = "held",
  LeaseFree = "free",
}

enum LeaseOutcomePhase: Str {
  LeaseCancelled = "cancelled",
}

## The state of one XD effect.
export enum EffectState: Str {
  EffectPending = "pending",
  EffectApplied = "applied",
  EffectRejected = "rejected",
  EffectNotApplied = "not_applied",
  EffectDoubt = "doubt",
  EffectUnknown = "unknown",
  EffectResolved = "resolved",
}

## The purpose of one XFX usage row.
export enum Purpose: Str {
  PurposePrimary = "primary",
  PurposeAuxiliary = "auxiliary",
  PurposeCompaction = "compaction",
  PurposeAborted = "aborted",
  PurposeInterrupted = "interrupted",
}

## The status of one XFX usage row.
export enum UsageStatus: Str {
  UsageCompleted = "completed",
  UsageAborted = "aborted",
  UsageInterrupted = "interrupted",
  UsageFailed = "failed",
}

## Where a record was read, for diagnostics.
export type At = {resource: Str, path: Str}
type Captured = {ok: Bool, out: Str, err: Str}
## The state roots resolved from HOME and environment overrides.
export type Places = {root: Path, fx_home: Path, xfx_state: Path, xd_state: Path}
## The XD command: its checkout directory and xd.xsh script.
export type Xd = {src: Str?, script: Str}
type Route = {provider: Str, model: Str, effort: Str}
type OwnerChange = {session: Str, at: Int}
type QuestionRecord = {id: Str, text: Str, asked_at: Int}
## The recorded process identity of an XFX child runner.
export type ChildRun = {pid: Int, start: Str?, start_ms: Int?}
## One decoded XFX child record with the fields reporting reads.
export type ChildRecord = {
  parent: Str,
  owner: Str,
  workspace: Str,
  state: ChildState,
  owner_history: List[OwnerChange],
  pending_question: QuestionRecord?,
  steer_count: Int,
  pending_steers: Int,
  route: Route?,
  route_status: RouteStatus,
  worktree: Str?,
  branch: Str?,
  lease: Str?,
  lease_epoch: Int?,
  worker: Str?,
  prompt: Str?,
  created_at: Int?,
  updated_at: Int?,
  model: Str?,
  effort: Str?,
  result_text: Str?,
  error: Str?,
  runner: ChildRun?,
  last_run: ChildRun?,
  cancel_requested: Bool,
  base_revision: Str?,
  writable_paths: List[Str],
  attempt_limit: Int?,
  acceptance_proof: Str?,
  stop_on: Str?,
  mode: Str?,
  fallback_detail: Str?,
}
## Child reader.
export type Child = {id: Str, record: ChildRecord}
## One XD effect row.
export type Effect = {key: Str, operation: Str, state: EffectState, note: Str?, resolution: Str?}
type XdTask = {task_id: Str, kind: XdKind, phase: TaskPhase, verdict: Verdict?, effects: List[Effect]}
type ShowRow = {
  task_id: Str,
  kind: XdKind,
  phase: TaskPhase,
  verdict: Verdict?,
  checkpoint: Map[Any]?,
  value: Map[Any]?,
}
type WorkerCheckpoint = {
  phase: WorkerPhase, pid: Int?, start: Int?, log: Str, exit: Str, poll_ms: Int, since: Int, log_bytes: Int,
  rss_bytes: Int?, cpu_ms: Int?, note: Str?,
}
type OutcomeEntry = {pid: Int?, start: Int?, exit: Int?}
enum WorkerOutcome {
  OutcomeExited(OutcomeEntry),
  OutcomeStopped(OutcomeEntry),
  OutcomeFailed(OutcomeEntry),
  OutcomeCancelled(OutcomeEntry),
}
type LeaseCheckpoint = {
  state: LeaseState, epoch: Int, awaiting: Int, holder: Str?, target: Str?, base: Str?, writable: List[Str],
  branch: Str?, claimed_at: Int?, refused: Str?,
}
type LeaseOutcome = {epoch: Int, holder: Str?, target: Str?, base: Str?, branch: Str?}
## The XD worker record projected from observe and show.
export type WorkerRecord = {
  task_id: Str,
  kind: XdKind,
  phase: WorkerPhase?,
  task_phase: TaskPhase,
  verdict: Verdict?,
  pid: Int?,
  start: Int?,
  exit: Int?,
  effects: List[Effect],
}
## The XD lease record projected from observe and show.
export type LeaseRecord = {
  task_id: Str,
  kind: XdKind,
  phase: TaskPhase,
  verdict: Verdict?,
  state: LeaseState?,
  epoch: Int?,
  awaiting: Int?,
  holder: Str?,
  target: Str?,
  base: Str?,
  branch: Str?,
  writable: List[Str],
  refused: Str?,
  claimed_at: Int?,
  effects: List[Effect],
}
## The XD lease and worker records linked from a child record.
export type Links = {lease: LeaseRecord?, worker: WorkerRecord?}
## One validated XFX usage row.
export type UsageRow = {
  request_id: Str?,
  purpose: Purpose,
  status: UsageStatus,
  model: Str?,
  effort: Str?,
  input_tokens: Int?,
  output_tokens: Int?,
  reasoning_tokens: Int?,
  cache_read_tokens: Int?,
  cache_write_tokens: Int?,
  unknown: List[Str],
}
## Usage totals over rows; missing fields stay null and are counted as unknown.
export type Totals = {
  calls: Int,
  input_tokens: Int?,
  output_tokens: Int?,
  reasoning_tokens: Int?,
  cache_read_tokens: Int?,
  cache_write_tokens: Int?,
  unknown: Map[Int],
}

## An invalid argument or record field.
export proc invalid(field: Str, reason: Str) -> Error {
  RecordsError.Invalid(field:, reason:)
}

## A missing source or record.
export proc missing(resource: Str, path: Str, hint: Str) -> Error {
  RecordsError.Missing(resource:, path:, hint:)
}

## A reader command that failed to run or exited nonzero.
export proc dependency(tool: Str, detail: Str) -> Error {
  RecordsError.Dependency(tool:, detail:)
}

proc corrupt(resource: Str, path: Str, reason: Str) -> Error {
  RecordsError.Corrupt(resource:, path:, reason:)
}

proc corrupt_at(at: At, reason: Str) -> Error {
  corrupt(at.resource, at.path, reason)
}

pure missing_text(resource: Str, path: Str, hint: Str) -> Str {
  if path == "" { return f"{resource} is missing ({hint})" }
  f"{resource} is missing: {path} ({hint})"
}

pure corrupt_text(resource: Str, path: Str, reason: Str) -> Str {
  if path == "" { return f"{resource} is invalid: {reason}" }
  f"{resource} {path} is invalid: {reason}"
}

## Renders any reader error as one diagnostic line.
export pure rendered(failure: Error) -> Str {
  match failure {
    RecordsError.Invalid {field, reason} => f"invalid {field}: {reason}"
    RecordsError.Missing {resource, path, hint} => missing_text(resource, path, hint)
    RecordsError.Dependency {tool, detail} => f"{tool} failed: {detail}"
    RecordsError.Corrupt {resource, path, reason} => corrupt_text(resource, path, reason)
    else => failure.message
  }
}

proc text_env(name: Str) -> Str? {
  # An unset or empty variable names no path; callers choose the default.
  match env.get(name) {
    Ok(value) => if value.trim() == "" { null } else { value }
    Err(_) => null
  }
}

## Resolves the XFX, legacy and XD state roots from the environment.
export proc places_of() -> Result[Places, Error] {
  guard let home = text_env("HOME") else {
    return Err(missing("HOME", "", "set HOME for state paths not named by the environment"))
  }
  let root = fp"{home}"
  let roots = observe.roots(root)
  Ok(Places(root: root, fx_home: roots.legacy, xfx_state: roots.xfx, xd_state: roots.xd))
}

## Names the sources a result came from.
export proc source_map(places: Places, store: Path) -> Map[Any] {
  {
    fx_home: places.fx_home.display(),
    xfx_state_home: places.xfx_state.display(),
    xd_store: store.display(),
  }
}

## The FX_HOME child session store; fails when it is missing.
export proc child_store(places: Places) -> Result[Path, Error] {
  let base = places.fx_home / "sessions/v2"
  if !(is_kind(base, observe.EntryDir)?) {
    return Err(missing("FX_HOME session store", base.display(), "set FX_HOME"))
  }
  Ok(base)
}

## The FX_HOME child store when it exists, or null so callers can stay bridge-only.
export proc child_store_present(places: Places) -> Result[Path?, Error] {
  let base = places.fx_home / "sessions/v2"
  if is_kind(base, observe.EntryDir)? { Ok(base) } else { Ok(null) }
}

## The XD delegation store path; fails when it is missing.
export proc xd_store_of(places: Places) -> Result[Path, Error] {
  let store = if let given = text_env("XFX_XD_STORE") { fp"{given}" } else { places.xd_state / "fleet.sqlite" }
  if !(is_kind(store, observe.EntryFile)?) {
    return Err(missing("XD store", store.display(), "set XFX_XD_STORE or XD_STATE_HOME"))
  }
  Ok(store)
}

proc kind_of(path: Path) -> Result[observe.EntryKind?, Error] {
  match fs.stat(path) {
    Ok(info) => Ok(observe.parse_entry_kind(info.kind)),
    Err(failure) => {
      if failure.errno == 2 or failure.errno == 20 { return Ok(null) }
      Err(dependency("filesystem", f"{path.display()}: {failure.message}"))
    },
  }
}

proc is_kind(path: Path, kind: observe.EntryKind) -> Result[Bool, Error] {
  guard let found = kind_of(path)? else { return Ok(false) }
  Ok(found == kind)
}

## Resolves the xd.xsh command from XD_SRC or PATH.
export proc xd_of() -> Result[Xd, Error] {
  if let src = text_env("XD_SRC") {
    let script = Path(src) / "xd.xsh"
    if !(is_kind(script, observe.EntryFile)?) {
      return Err(missing("XD_SRC xd.xsh", script.display(), "point XD_SRC at the XD checkout"))
    }
    return Ok(Xd(src: src, script: script.display()))
  }
  match process.which("xd.xsh") {
    Ok(found) => Ok(Xd(src: null, script: found.display())),
    Err(_) => Err(missing("xd.xsh", "", "set XD_SRC to the XD checkout or put xd.xsh on PATH")),
  }
}

proc xfx_command() -> Result[Str, Error] {
  if let given = text_env("XFX_EXEC") {
    match process.which(given) {
      Ok(found) => return Ok(found.display()),
      Err(_) => return Err(missing("xfx executable", given, "XFX_EXEC is not an executable")),
    }
  }
  match process.which("xfx") {
    Ok(found) => Ok(found.display()),
    Err(_) => Err(missing("xfx executable", "", "set XFX_EXEC or put xfx on PATH")),
  }
}

## Checks that an xfx executable can be resolved.
export proc require_xfx() -> Result[Unit, Error] {
  let _ = xfx_command()?
  Ok(())
}

proc run_command(command: Str, words: List[Str], overlay: Map[Str], tool: Str) -> Result[Captured, Error] {
  let outcome = env (overlay) { try { run.capture --text --timeout=30s $command @words } }
  match outcome {
    Err(error) => Err(dependency(tool, error.message)),
    Ok(found) => Ok(Captured(ok: found.status.ok, out: found.stdout, err: found.stderr)),
  }
}

proc run_xd(xd: Xd, words: List[Str]) -> Result[Captured, Error] {
  if let src = xd.src {
    guard let runtime = applet.current_exe() else {
      return Err(dependency("xd.xsh", "cannot resolve the XSH runtime"))
    }
    return run_command(runtime.display(), [xd.script, @words], {XSH_MODULE_PATH: src, XSH_PREPARED_CACHE: "off"}, "xd.xsh")
  }
  run_command(xd.script, words, {}, "xd.xsh")
}

## Runs xfx observe --json for one session and validates the session.observe/v1 document.
export proc observe_document(places: Places, id: Str) -> Result[Map[Any], Error] {
  let command = xfx_command()?
  let captured = run_command(command, ["observe", "--json", "--session", id], {
    FX_HOME: places.fx_home.display(),
    XFX_STATE_HOME: places.xfx_state.display(),
    XD_STATE_HOME: places.xd_state.display(),
  }, "xfx observe")?
  if !captured.ok {
    let detail = captured.err.trim()
    return Err(dependency("xfx observe", f"{id}: " + (if detail != "" { detail } else { "exit status nonzero" })))
  }
  match observe.parse(captured.out, id) {
    Ok(document) => Ok(document),
    Err(failure) => Err(corrupt("XFX observation", id, failure.message)),
  }
}

proc field_text(at: At, fields: Map[Any], key: Str) -> Result[Str, Error] {
  if !(key in fields) { return Err(corrupt_at(at, f"missing field {key}")) }
  guard let value = view.string(fields.get(key) ?? null) else {
    return Err(corrupt_at(at, f"field {key} must be a string"))
  }
  Ok(value)
}

proc field_text_or_null(at: At, fields: Map[Any], key: Str) -> Result[Str?, Error] {
  if !(key in fields) { return Err(corrupt_at(at, f"missing field {key}")) }
  let raw = fields.get(key) ?? null
  if raw == null { return Ok(null) }
  guard let value = view.string(raw) else {
    return Err(corrupt_at(at, f"field {key} must be a string or null"))
  }
  Ok(value)
}

proc maybe_text(at: At, fields: Map[Any], key: Str) -> Result[Str?, Error] {
  if !(key in fields) { return Ok(null) }
  let raw = fields.get(key) ?? null
  if raw == null { return Ok(null) }
  guard let value = view.string(raw) else {
    return Err(corrupt_at(at, f"field {key} must be a string or null"))
  }
  Ok(value)
}

proc field_int(at: At, fields: Map[Any], key: Str) -> Result[Int, Error] {
  if !(key in fields) { return Err(corrupt_at(at, f"missing field {key}")) }
  guard let value = view.integer(fields.get(key) ?? null) else {
    return Err(corrupt_at(at, f"field {key} must be an integer"))
  }
  Ok(value)
}

proc field_int_or_null(at: At, fields: Map[Any], key: Str) -> Result[Int?, Error] {
  if !(key in fields) { return Err(corrupt_at(at, f"missing field {key}")) }
  let raw = fields.get(key) ?? null
  if raw == null { return Ok(null) }
  guard let value = view.integer(raw) else {
    return Err(corrupt_at(at, f"field {key} must be an integer or null"))
  }
  Ok(value)
}

proc maybe_int(at: At, fields: Map[Any], key: Str) -> Result[Int?, Error] {
  if !(key in fields) { return Ok(null) }
  let raw = fields.get(key) ?? null
  if raw == null { return Ok(null) }
  guard let value = view.integer(raw) else {
    return Err(corrupt_at(at, f"field {key} must be an integer or null"))
  }
  Ok(value)
}

proc maybe_bool(at: At, fields: Map[Any], key: Str) -> Result[Bool, Error] {
  if !(key in fields) { return Ok(false) }
  let raw = fields.get(key) ?? null
  if raw is Bool {
    if raw == true { return Ok(true) }
    return Ok(false)
  }
  Err(corrupt_at(at, f"field {key} must be a boolean"))
}

proc field_bool(at: At, fields: Map[Any], key: Str) -> Result[Bool, Error] {
  if !(key in fields) { return Err(corrupt_at(at, f"missing field {key}")) }
  let raw = fields.get(key) ?? null
  if raw is Bool {
    if raw == true { return Ok(true) }
    return Ok(false)
  }
  Err(corrupt_at(at, f"field {key} must be a boolean"))
}

proc field_list(at: At, fields: Map[Any], key: Str) -> Result[List[Any], Error] {
  if !(key in fields) { return Err(corrupt_at(at, f"missing field {key}")) }
  let raw = fields.get(key) ?? null
  if !(raw is List[Any]) { return Err(corrupt_at(at, f"field {key} must be an array")) }
  Ok(view.elements(raw))
}

proc field_strings(at: At, fields: Map[Any], key: Str) -> Result[List[Str], Error] {
  var values: List[Str] = []
  for item in field_list(at, fields, key)? {
    guard let value = view.string(item) else {
      return Err(corrupt_at(at, f"field {key} must contain only strings"))
    }
    values += [value]
  }
  Ok(values)
}

proc parse_effects(at: At, fields: Map[Any]) -> Result[List[Effect], Error] {
  var effects: List[Effect] = []
  for item in field_list(at, fields, "effects")? {
    guard let effect = view.fields(item) else { return Err(corrupt_at(at, "effect must be an object")) }
    let key = field_text(at, effect, "key")?
    let operation = field_text(at, effect, "operation")?
    let state_text = field_text(at, effect, "state")?
    let state = match state_text.require(EffectState) {
      Ok(found) => found,
      Err(_) => { return Err(corrupt_at(at, f"unknown effect state {state_text}")) },
    }
    let note = field_text_or_null(at, effect, "note")?
    let resolution = field_text_or_null(at, effect, "resolution")?
    effects += [Effect(key:, operation:, state:, note:, resolution:)]
  }
  Ok(effects)
}

proc parse_xd_task(fields: Map[Any], at: At) -> Result[XdTask, Error] {
  match observe.validate_xd_element(fields, "xd task") {
    Ok(_) => (),
    Err(failure) => return Err(corrupt_at(at, failure.message)),
  }
  let task_id = field_text(at, fields, "task_id")?
  let kind_text = field_text(at, fields, "kind")?
  let kind = match kind_text.require(XdKind) {
    Ok(found) => found,
    Err(_) => { return Err(corrupt_at(at, f"unknown xd kind {kind_text}")) },
  }
  let version = field_int(at, fields, "version")?
  if version != 1 { return Err(corrupt_at(at, f"foreign xd task version {version}")) }
  let phase_text = field_text(at, fields, "phase")?
  let phase = match phase_text.require(TaskPhase) {
    Ok(found) => found,
    Err(_) => { return Err(corrupt_at(at, f"unknown xd task phase {phase_text}")) },
  }
  let verdict_text = field_text_or_null(at, fields, "verdict")?
  var verdict: Verdict? = null
  if let text = verdict_text {
    verdict = match text.require(Verdict) {
      Ok(found) => found,
      Err(_) => { return Err(corrupt_at(at, f"unknown xd verdict {text}")) },
    }
  }
  let effects = parse_effects(at, fields)?
  Ok(XdTask(task_id:, kind:, phase:, verdict:, effects:))
}

# Decode only the named tasks from `xd.xsh observe`; other tasks in the store are not inspected.
## Decodes only the named tasks from xd.xsh observe output.
export proc xd_observe(xd: Xd, store: Path, wanted: List[Str]) -> Result[List[XdTask], Error] {
  let captured = run_xd(xd, ["observe", store.display(), "--jsonl"])?
  if !captured.ok {
    let detail = captured.err.trim()
    return Err(dependency("xd.xsh observe", if detail != "" { detail } else { "exit status nonzero" }))
  }
  var tasks: List[XdTask] = []
  var line_number = 0
  for line in captured.out.split("\n") {
    let trimmed = line.trim()
    if trimmed == "" { continue }
    line_number += 1
    let decoded = match json.decode(trimmed) {
      Ok(value) => value,
      Err(error) => { return Err(corrupt("XD observe output", store.display(), f"line {line_number}: {error.message}")) },
    }
    guard let fields = view.fields(decoded) else {
      return Err(corrupt("XD observe output", store.display(), f"line {line_number}: expected an object"))
    }
    let line_at = At(resource: "XD observe output", path: f"{store.display()}#{line_number}")
    let task_id = field_text(line_at, fields, "task_id")?
    if task_id == "" { return Err(corrupt_at(line_at, "empty task_id")) }
    if task_id not in wanted { continue }
    if find_task(tasks, task_id) != null { return Err(corrupt_at(line_at, f"duplicate task {task_id}")) }
    tasks += [parse_xd_task(fields, line_at)?]
  }
  Ok(tasks)
}

proc decode_state(at: At, row: Map[Any], field: Str) -> Result[Map[Any]?, Error] {
  let text = field_text_or_null(at, row, field)?
  if text == null { return Ok(null) }
  if text == "" { return Err(corrupt_at(at, f"field {field} is empty")) }
  let decoded = match json.decode(text) {
    Ok(found) => found,
    Err(error) => { return Err(corrupt_at(at, f"field {field} is not valid JSON: {error.message}")) },
  }
  guard let fields = view.fields(decoded) else {
    return Err(corrupt_at(at, f"field {field} must be a JSON object"))
  }
  let version = field_int(at, fields, "v")?
  if version != 1 { return Err(corrupt_at(at, f"field {field} has foreign version {version}")) }
  Ok(fields)
}

proc decode_show(shown: Map[Any], task: Str, expected: XdKind, at: At) -> Result[ShowRow, Error] {
  guard let row = view.fields(shown.get("task") ?? null) else {
    return Err(corrupt_at(at, "missing task row"))
  }
  let task_id = field_text(at, row, "id")?
  if task_id != task { return Err(corrupt_at(at, f"task row names {task_id}, not {task}")) }
  let kind_text = field_text(at, row, "kind")?
  let kind = match kind_text.require(XdKind) {
    Ok(found) => found,
    Err(_) => { return Err(corrupt_at(at, f"unknown xd kind {kind_text}")) },
  }
  if kind != expected { return Err(corrupt_at(at, f"expected kind {expected}, got {kind}")) }
  let version = field_int(at, row, "version")?
  if version != 1 { return Err(corrupt_at(at, f"foreign xd task version {version}")) }
  let phase_text = field_text(at, row, "phase")?
  let phase = match phase_text.require(TaskPhase) {
    Ok(found) => found,
    Err(_) => { return Err(corrupt_at(at, f"unknown xd task phase {phase_text}")) },
  }
  let verdict_text = field_text_or_null(at, row, "verdict")?
  var verdict: Verdict? = null
  if let text = verdict_text {
    verdict = match text.require(Verdict) {
      Ok(found) => found,
      Err(_) => { return Err(corrupt_at(at, f"unknown xd verdict {text}")) },
    }
  }
  let checkpoint = decode_state(at, row, "checkpoint")?
  let value = decode_state(at, row, "value")?
  Ok(ShowRow(task_id:, kind:, phase:, verdict:, checkpoint:, value:))
}

proc xd_show(xd: Xd, store: Path, task: Str, expected: XdKind) -> Result[ShowRow, Error] {
  let at = At(resource: "XD show row", path: f"{store.display()}/{task}")
  let captured = run_xd(xd, ["show", store.display(), task])?
  if !captured.ok {
    let detail = captured.err.trim()
    return Err(dependency("xd.xsh show", f"{task}: " + (if detail != "" { detail } else { "exit status nonzero" })))
  }
  let decoded = match json.decode(captured.out) {
    Ok(value) => value,
    Err(error) => { return Err(corrupt_at(at, f"invalid JSON: {error.message}")) },
  }
  guard let fields = view.fields(decoded) else { return Err(corrupt_at(at, "expected an object")) }
  decode_show(fields, task, expected, at)
}

proc find_task(tasks: List[XdTask], task: Str) -> XdTask? {
  for element in tasks {
    if element.task_id == task { return element }
  }
  null
}

proc worker_phase(at: At, fields: Map[Any], key: Str) -> Result[WorkerPhase, Error] {
  let text = field_text(at, fields, key)?
  match text.require(WorkerPhase) {
    Ok(found) => Ok(found),
    Err(_) => Err(corrupt_at(at, f"field {key} has unknown worker phase {text}")),
  }
}

proc parse_worker_checkpoint(at: At, state: Map[Any]) -> Result[WorkerCheckpoint, Error] {
  Ok(WorkerCheckpoint(
    phase: worker_phase(at, state, "phase")?,
    pid: field_int_or_null(at, state, "pid")?,
    start: field_int_or_null(at, state, "start")?,
    log: field_text(at, state, "log")?,
    exit: field_text(at, state, "exit")?,
    poll_ms: field_int(at, state, "poll_ms")?,
    since: field_int(at, state, "since")?,
    log_bytes: field_int(at, state, "log_bytes")?,
    rss_bytes: field_int_or_null(at, state, "rss_bytes")?,
    cpu_ms: field_int_or_null(at, state, "cpu_ms")?,
    note: field_text_or_null(at, state, "note")?,
  ))
}

proc parse_worker_outcome(at: At, state: Map[Any]) -> Result[WorkerOutcome, Error] {
  let phase = worker_phase(at, state, "phase")?
  match phase {
    WorkerExited => {
      let pid = maybe_int(at, state, "pid")?
      let start = maybe_int(at, state, "start")?
      let exit = maybe_int(at, state, "exit")?
      let _ = maybe_int(at, state, "log_bytes")?
      let _ = maybe_int(at, state, "rss_bytes")?
      let _ = maybe_int(at, state, "cpu_ms")?
      Ok(OutcomeExited(OutcomeEntry(pid:, start:, exit:)))
    }
    WorkerStopped => {
      let pid = maybe_int(at, state, "pid")?
      let start = maybe_int(at, state, "start")?
      let exit = maybe_int(at, state, "exit")?
      let _ = field_bool(at, state, "stopped")?
      let _ = field_bool(at, state, "gone")?
      let _ = field_bool(at, state, "reused")?
      let _ = maybe_int(at, state, "log_bytes")?
      let _ = maybe_text(at, state, "note")?
      Ok(OutcomeStopped(OutcomeEntry(pid:, start:, exit:)))
    }
    WorkerFailed => {
      let pid = maybe_int(at, state, "pid")?
      let start = maybe_int(at, state, "start")?
      let exit = maybe_int(at, state, "exit")?
      let _ = maybe_int(at, state, "log_bytes")?
      let _ = maybe_text(at, state, "note")?
      Ok(OutcomeFailed(OutcomeEntry(pid:, start:, exit:)))
    }
    WorkerCancelled => {
      let pid = maybe_int(at, state, "pid")?
      let start = maybe_int(at, state, "start")?
      let exit = maybe_int(at, state, "exit")?
      let _ = maybe_int(at, state, "log_bytes")?
      let _ = maybe_text(at, state, "note")?
      Ok(OutcomeCancelled(OutcomeEntry(pid:, start:, exit:)))
    }
    else => Err(corrupt_at(at, f"worker outcome phase {f"{phase}"} is not terminal")),
  }
}

proc parse_lease_checkpoint(at: At, state: Map[Any]) -> Result[LeaseCheckpoint, Error] {
  let state_text = field_text(at, state, "state")?
  let lease_state = match state_text.require(LeaseState) {
    Ok(found) => found,
    Err(_) => { return Err(corrupt_at(at, f"field state has unknown lease state {state_text}")) },
  }
  Ok(LeaseCheckpoint(
    state: lease_state,
    epoch: field_int(at, state, "epoch")?,
    awaiting: field_int(at, state, "awaiting")?,
    holder: field_text_or_null(at, state, "holder")?,
    target: field_text_or_null(at, state, "target")?,
    base: field_text_or_null(at, state, "base")?,
    writable: field_strings(at, state, "writable")?,
    branch: field_text_or_null(at, state, "branch")?,
    claimed_at: field_int_or_null(at, state, "claimed_at")?,
    refused: field_text_or_null(at, state, "refused")?,
  ))
}

proc parse_lease_outcome(at: At, state: Map[Any]) -> Result[LeaseOutcome, Error] {
  let phase = field_text(at, state, "phase")?
  match phase.require(LeaseOutcomePhase) {
    Ok(_) => (),
    Err(_) => return Err(corrupt_at(at, f"lease outcome phase {phase} is not cancelled")),
  }
  Ok(LeaseOutcome(
    epoch: field_int(at, state, "epoch")?,
    holder: field_text_or_null(at, state, "holder")?,
    target: field_text_or_null(at, state, "target")?,
    base: field_text_or_null(at, state, "base")?,
    branch: field_text_or_null(at, state, "branch")?,
  ))
}

proc worker_record_of(element: XdTask, show: ShowRow, at: At) -> Result[WorkerRecord, Error] {
  if show.checkpoint != null and show.value != null {
    return Err(corrupt_at(at, "worker record has both a checkpoint and an outcome"))
  }
  var phase: WorkerPhase? = null
  var pid: Int? = null
  var start: Int? = null
  var exit: Int? = null
  if let checkpoint = show.checkpoint {
    let state = parse_worker_checkpoint(at, checkpoint)?
    phase = state.phase
    pid = state.pid
    start = state.start
  }
  if let value = show.value {
    match parse_worker_outcome(at, value)? {
      OutcomeExited(found) => {
        phase = WorkerExited; pid = found.pid; start = found.start; exit = found.exit
      }
      OutcomeStopped(found) => {
        phase = WorkerStopped; pid = found.pid; start = found.start; exit = found.exit
      }
      OutcomeFailed(found) => { phase = WorkerFailed; pid = found.pid; start = found.start; exit = found.exit }
      OutcomeCancelled(found) => { phase = WorkerCancelled; pid = found.pid; start = found.start; exit = found.exit }
    }
  }
  Ok(WorkerRecord(
    task_id: element.task_id,
    kind: XdWorker,
    phase: phase,
    task_phase: show.phase,
    verdict: show.verdict,
    pid: pid,
    start: start,
    exit: exit,
    effects: element.effects,
  ))
}

proc lease_record_of(element: XdTask, show: ShowRow, at: At) -> Result[LeaseRecord, Error] {
  if show.checkpoint != null and show.value != null {
    return Err(corrupt_at(at, "lease record has both a checkpoint and an outcome"))
  }
  var state_name: LeaseState? = null
  var epoch: Int? = null
  var awaiting: Int? = null
  var holder: Str? = null
  var target: Str? = null
  var base: Str? = null
  var branch: Str? = null
  var writable: List[Str] = []
  var refused: Str? = null
  var claimed_at: Int? = null
  if let checkpoint = show.checkpoint {
    let state = parse_lease_checkpoint(at, checkpoint)?
    state_name = state.state
    epoch = state.epoch
    awaiting = state.awaiting
    holder = state.holder
    target = state.target
    base = state.base
    branch = state.branch
    writable = state.writable
    refused = state.refused
    claimed_at = state.claimed_at
  }
  if let value = show.value {
    let outcome = parse_lease_outcome(at, value)?
    epoch = outcome.epoch
    holder = outcome.holder
    target = outcome.target
    base = outcome.base
    branch = outcome.branch
  }
  Ok(LeaseRecord(
    task_id: element.task_id,
    kind: XdLease,
    phase: show.phase,
    verdict: show.verdict,
    state: state_name,
    epoch: epoch,
    awaiting: awaiting,
    holder: holder,
    target: target,
    base: base,
    branch: branch,
    writable: writable,
    refused: refused,
    claimed_at: claimed_at,
    effects: element.effects,
  ))
}

# XD names a worker task `<lease>/<worker>`; its lease is the first segment.
proc lease_prefix(worker: Str?) -> Str? {
  guard let reference = worker else { return null }
  let parts = reference.split("/")
  if parts.len() != 2 or parts[0] == "" or parts[1] == "" { return null }
  parts[0]
}

proc lease_name_of(record: ChildRecord) -> Result[Str?, Error] {
  var lease_name: Str? = record.lease
  if let reference = record.worker {
    guard let prefix = lease_prefix(reference) else {
      return Err(invalid("worker", f"invalid XD worker reference on child record: {reference}"))
    }
    if lease_name == null { lease_name = prefix }
  }
  Ok(lease_name)
}

## The XD task names a child record links to.
export proc wanted_tasks(record: ChildRecord) -> Result[List[Str], Error] {
  if record.worker == null and record.lease_epoch == null { return Ok([]) }
  var wanted: List[Str] = []
  if let reference = record.worker { wanted += [reference] }
  if let name = lease_name_of(record)? { wanted += [name] }
  Ok(wanted)
}

## Projects the linked lease and worker records from observed XD tasks.
export proc links_from(tasks: List[XdTask], xd: Xd, store: Path, record: ChildRecord) -> Result[Links, Error] {
  var worker_record: WorkerRecord? = null
  var lease_record: LeaseRecord? = null
  if record.worker != null or record.lease_epoch != null {
    if let reference = record.worker {
      guard let element = find_task(tasks, reference) else {
        return Err(missing("XD worker record", f"{store.display()}/{reference}", "not found in the XD store"))
      }
      let at = At(resource: "XD worker record", path: f"{store.display()}/{reference}")
      if element.kind != XdWorker {
        return Err(corrupt_at(at, f"expected kind xd.worker, got {f"{element.kind}"}"))
      }
      let show = xd_show(xd, store, reference, XdWorker)?
      worker_record = worker_record_of(element, show, at)?
    }
    if let name = lease_name_of(record)? {
      guard let element = find_task(tasks, name) else {
        return Err(missing("XD lease record", f"{store.display()}/{name}", "not found in the XD store"))
      }
      let at = At(resource: "XD lease record", path: f"{store.display()}/{name}")
      if element.kind != XdLease {
        return Err(corrupt_at(at, f"expected kind xd.lease, got {f"{element.kind}"}"))
      }
      let show = xd_show(xd, store, name, XdLease)?
      lease_record = lease_record_of(element, show, at)?
    }
  }
  Ok(Links(lease: lease_record, worker: worker_record))
}

## Reads the XD lease and worker records named by a child record.
export proc linked_records(xd: Xd, store: Path, record: ChildRecord) -> Result[Links, Error] {
  let wanted = wanted_tasks(record)?
  if wanted.is_empty() { return Ok(Links(lease: null, worker: null)) }
  let tasks = xd_observe(xd, store, wanted)?
  links_from(tasks, xd, store, record)
}

proc parse_owner_history(at: At, record: Map[Any]) -> Result[List[OwnerChange], Error] {
  var rows: List[OwnerChange] = []
  for item in field_list(at, record, "owner_history")? {
    guard let fields = view.fields(item) else { return Err(corrupt_at(at, "owner_history entry must be an object")) }
    let session = field_text(at, fields, "session")?
    if session == "" { return Err(corrupt_at(at, "owner_history entry needs a session")) }
    let stamp = field_int(at, fields, "at")?
    rows += [OwnerChange(session:, at: stamp)]
  }
  Ok(rows)
}

proc parse_question(at: At, record: Map[Any]) -> Result[QuestionRecord?, Error] {
  let raw = record.get("question") ?? null
  if !("question" in record) { return Err(corrupt_at(at, "missing field question")) }
  if raw == null { return Ok(null) }
  guard let fields = view.fields(raw) else { return Err(corrupt_at(at, "field question must be an object or null")) }
  let id = field_text(at, fields, "id")?
  if id == "" { return Err(corrupt_at(at, "question id must not be empty")) }
  let text = field_text(at, fields, "text")?
  let asked_at = field_int(at, fields, "asked_at")?
  let answered_at = field_int_or_null(at, fields, "answered_at")?
  if answered_at != null { return Ok(null) }
  Ok(QuestionRecord(id:, text:, asked_at:))
}

proc parse_route(at: At, record: Map[Any]) -> Result[Route?, Error] {
  let raw = record.get("route") ?? null
  if !("route" in record) { return Err(corrupt_at(at, "missing field route")) }
  if raw == null { return Ok(null) }
  guard let fields = view.fields(raw) else { return Err(corrupt_at(at, "field route must be an object or null")) }
  let provider = field_text(at, fields, "provider")?
  let model = field_text(at, fields, "model")?
  let effort = field_text(at, fields, "effort")?
  Ok(Route(provider:, model:, effort:))
}

proc parse_steers(at: At, record: Map[Any]) -> Result[Int, Error] {
  let steers = field_list(at, record, "steers")?
  for item in steers {
    guard let fields = view.fields(item) else { return Err(corrupt_at(at, "steers entry must be an object")) }
    let _ = field_text(at, fields, "id")?
    let _ = field_text(at, fields, "text")?
    let _ = field_int(at, fields, "at")?
  }
  Ok(steers.len())
}

proc child_record(fields: Map[Any], path: Path) -> Result[ChildRecord, Error] {
  let at = At(resource: "child record", path: path.display())
  let version = field_int(at, fields, "v")?
  if version != 1 { return Err(corrupt_at(at, f"foreign child record version {version}")) }
  let parent = field_text(at, fields, "parent")?
  if parent == "" { return Err(corrupt_at(at, "field parent must not be empty")) }
  let owner = field_text(at, fields, "owner")?
  if owner == "" { return Err(corrupt_at(at, "field owner must not be empty")) }
  let workspace = field_text(at, fields, "workspace")?
  if workspace == "" { return Err(corrupt_at(at, "field workspace must not be empty")) }
  let state_text = field_text(at, fields, "state")?
  let state = match state_text.require(ChildState) {
    Ok(found) => found,
    Err(_) => { return Err(corrupt_at(at, f"field state has unknown value {state_text}")) },
  }
  let owner_history = parse_owner_history(at, fields)?
  let pending_question = parse_question(at, fields)?
  let pending_steers = parse_steers(at, fields)?
  let steer_count = field_int(at, fields, "steer_count")?
  let route = parse_route(at, fields)?
  let route_status_text = field_text(at, fields, "route_status")?
  let route_status = match route_status_text.require(RouteStatus) {
    Ok(found) => found,
    Err(_) => { return Err(corrupt_at(at, f"field route_status has unknown value {route_status_text}")) },
  }
  let worktree = field_text_or_null(at, fields, "worktree")?
  let branch = field_text_or_null(at, fields, "branch")?
  let lease = field_text_or_null(at, fields, "lease")?
  let lease_epoch = field_int_or_null(at, fields, "lease_epoch")?
  let worker = field_text_or_null(at, fields, "worker")?
  let prompt = maybe_text(at, fields, "prompt")?
  let created_at = maybe_int(at, fields, "created_at")?
  let updated_at = maybe_int(at, fields, "updated_at")?
  let model = maybe_text(at, fields, "model")?
  let effort = maybe_text(at, fields, "effort")?
  let result_text = parse_result_text(at, fields)?
  let error = maybe_text(at, fields, "error")?
  let runner = parse_child_run(at, fields, "run")?
  let last_run = parse_child_run(at, fields, "last_run")?
  let cancel_requested = maybe_bool(at, fields, "cancel_requested")?
  let base_revision = maybe_text(at, fields, "base_revision")?
  let writable_paths = if "writable_paths" in fields { field_strings(at, fields, "writable_paths")? } else { [] }
  let attempt_limit = maybe_int(at, fields, "attempt_limit")?
  let acceptance_proof = maybe_text(at, fields, "acceptance_proof")?
  let stop_on = maybe_text(at, fields, "stop_on")?
  let mode = maybe_text(at, fields, "mode")?
  let fallback_detail = maybe_text(at, fields, "fallback_detail")?
  Ok(ChildRecord(
    parent: parent,
    owner: owner,
    workspace: workspace,
    state: state,
    owner_history: owner_history,
    pending_question: pending_question,
    steer_count: steer_count,
    pending_steers: pending_steers,
    route: route,
    route_status: route_status,
    worktree: worktree,
    branch: branch,
    lease: lease,
    lease_epoch: lease_epoch,
    worker: worker,
    prompt: prompt,
    created_at: created_at,
    updated_at: updated_at,
    model: model,
    effort: effort,
    result_text: result_text,
    error: error,
    runner: runner,
    last_run: last_run,
    cancel_requested: cancel_requested,
    base_revision: base_revision,
    writable_paths: writable_paths,
    attempt_limit: attempt_limit,
    acceptance_proof: acceptance_proof,
    stop_on: stop_on,
    mode: mode,
    fallback_detail: fallback_detail,
  ))
}

proc parse_result_text(at: At, fields: Map[Any]) -> Result[Str?, Error] {
  if !("result" in fields) { return Ok(null) }
  let raw = fields.get("result") ?? null
  if raw == null { return Ok(null) }
  guard let result = view.fields(raw) else { return Err(corrupt_at(at, "field result must be an object or null")) }
  maybe_text(at, result, "text")
}

proc parse_child_run(at: At, fields: Map[Any], key: Str) -> Result[ChildRun?, Error] {
  if !(key in fields) { return Ok(null) }
  let raw = fields.get(key) ?? null
  if raw == null { return Ok(null) }
  guard let object = view.fields(raw) else { return Err(corrupt_at(at, f"field {key} must be an object or null")) }
  let pid = maybe_int(at, object, "pid")?
  if pid == null { return Ok(null) }
  let start = maybe_text(at, object, "start")?
  let start_ms = maybe_int(at, object, "start_ms")?
  Ok(ChildRun(pid: pid ?? 0, start:, start_ms:))
}

## Loads and validates one child.json under a session store.
export proc load_child_at(base: Path, id: Str) -> Result[ChildRecord, Error] {
  let path = base / f"{id}/child.json"
  if !(is_kind(path, observe.EntryFile)?) {
    return Err(missing("child session", id, f"unknown child session, no record at {path.display()}"))
  }
  let text = match path.read_text() {
    Ok(found) => found,
    Err(error) => { return Err(corrupt("child record", path.display(), f"cannot read: {error.message}")) },
  }
  let decoded = match json.decode(text) {
    Ok(value) => value,
    Err(error) => { return Err(corrupt("child record", path.display(), f"invalid JSON: {error.message}")) },
  }
  guard let fields = view.fields(decoded) else {
    return Err(corrupt("child record", path.display(), "expected an object"))
  }
  child_record(fields, path)
}

## Loads and validates one child record by session id.
export proc load_child(places: Places, id: Str) -> Result[ChildRecord, Error] {
  if !SESSION_ID.matches(id) {
    return Err(invalid("session_id", f"must match [A-Za-z0-9][A-Za-z0-9_-]{{0,127}}, got {json.encode(id)?}"))
  }
  let base = child_store(places)?
  load_child_at(base, id)
}

## Lists every valid child record in the FX_HOME child store.
export proc list_children(places: Places) -> Result[List[Child], Error] {
  let base = child_store(places)?
  let listing = match fs.children(base) {
    Ok(rows) => rows,
    Err(error) => { return Err(dependency("XFX child store", f"{base.display()}: {error.message}")) },
  }
  var ids: List[Str] = []
  for row in listing {
    if observe.parse_entry_kind(row.kind) != observe.EntryDir { continue }
    if !SESSION_ID.matches(row.name) { continue }
    if !(is_kind(base / f"{row.name}/child.json", observe.EntryFile)?) { continue }
    ids += [row.name]
  }
  var children: List[Child] = []
  for id in ids |> sort {
    children += [Child(id: id, record: load_child_at(base, id)?)]
  }
  Ok(children)
}

## Validates the usage rows of one observation document.
export proc usage_rows_of(at: At, doc: Map[Any]) -> Result[List[UsageRow], Error] {
  var rows: List[UsageRow] = []
  let raw = doc.get("usage") ?? null
  if !(raw is List[Any]) { return Err(corrupt_at(at, "field usage must be an array")) }
  var position = 0
  for item in view.elements(raw) {
    guard let fields = view.fields(item) else { return Err(corrupt_at(at, f"usage[{position}] must be an object")) }
    let request_id = field_text_or_null(at, fields, "request_id")?
    let purpose_text = field_text(at, fields, "purpose")?
    let purpose = match purpose_text.require(Purpose) {
      Ok(found) => found,
      Err(_) => { return Err(corrupt_at(at, f"usage[{position}] has unknown purpose {purpose_text}")) },
    }
    let status_text = field_text(at, fields, "status")?
    let status = match status_text.require(UsageStatus) {
      Ok(found) => found,
      Err(_) => { return Err(corrupt_at(at, f"usage[{position}] has unknown status {status_text}")) },
    }
    let model = field_text_or_null(at, fields, "model")?
    let effort = field_text_or_null(at, fields, "effort")?
    let input_tokens = field_int_or_null(at, fields, "input_tokens")?
    let output_tokens = field_int_or_null(at, fields, "output_tokens")?
    let reasoning_tokens = field_int_or_null(at, fields, "reasoning_tokens")?
    let cache_read_tokens = field_int_or_null(at, fields, "cache_read_tokens")?
    let cache_write_tokens = field_int_or_null(at, fields, "cache_write_tokens")?
    let unknown = field_strings(at, fields, "unknown")?
    rows += [UsageRow(
      request_id: request_id,
      purpose: purpose,
      status: status,
      model: model,
      effort: effort,
      input_tokens: input_tokens,
      output_tokens: output_tokens,
      reasoning_tokens: reasoning_tokens,
      cache_read_tokens: cache_read_tokens,
      cache_write_tokens: cache_write_tokens,
      unknown: unknown,
    )]
    position += 1
  }
  Ok(rows)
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

## Sums validated usage rows without filling missing fields with zero.
export proc totals_of(rows: List[UsageRow]) -> Totals {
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

## Whether the canonical or legacy XFX store has a journal entry for this session.
export proc observation_available(places: Places, id: Str) -> Result[Bool, Error] {
  observe.has_session(places.root, id)
}

## The session's XFX observation document, or null when the stores hold no journal yet.
export proc optional_observation(places: Places, id: Str) -> Result[Map[Any]?, Error] {
  if !(observe.has_session(places.root, id)?) { return Ok(null) }
  Ok(observe_document(places, id)?)
}

## The last update time the observation records, in epoch milliseconds.
export proc observation_updated_at(doc: Map[Any]?) -> Int? {
  guard let document = doc else { return null }
  let session = view.fields(document.get("session") ?? null) ?? {}
  let ticks = view.integer(session.get("updated_at") ?? null)
  guard let stamp = ticks else { return null }
  if stamp <= 0 { return null }
  if stamp < 100000000000 { stamp * 1000 } else { stamp }
}

## The last assistant message text in the observation, or null when it has none.
export proc last_assistant_text(doc: Map[Any]?) -> Str? {
  guard let document = doc else { return null }
  let raw = document.get("entries") ?? null
  if !(raw is List[Any]) { return null }
  let entries = view.elements(raw)
  for index in range(entries.len()) {
    let entry = view.fields(entries[entries.len() - 1 - index]) ?? {}
    if view.text_member(entry, "role") != "assistant" { continue }
    if let text = view.text_member(entry, "text") {
      if text != "" { return text }
    }
  }
  null
}

## A one-line description of the last recorded journal event.
export proc last_event_of(doc: Map[Any]?) -> Str {
  guard let document = doc else { return "" }
  let calls_raw = document.get("tool_calls") ?? null
  if calls_raw is List[Any] {
    let calls = view.elements(calls_raw)
    if !calls.is_empty() {
      let call = view.fields(calls[-1]) ?? {}
      let tool = view.text_member(call, "tool") ?? ""
      let arguments = (view.text_member(call, "arguments_text") ?? "").trim()
      if tool != "" {
        if arguments == "" { return tool }
        return f"{tool}: {arguments[..160]}"
      }
    }
  }
  let entries_raw = document.get("entries") ?? null
  if entries_raw is List[Any] {
    let entries = view.elements(entries_raw)
    if !entries.is_empty() {
      let entry = view.fields(entries[-1]) ?? {}
      let kind = view.text_member(entry, "kind") ?? ""
      let text = view.text_member(entry, "text") ?? ""
      if text != "" {
        if kind == "" { return text[..160] }
        return f"{kind}: {text[..160]}"
      }
      if kind != "" { return kind }
    }
  }
  ""
}

## The decoded child record object as written, or null when it cannot be read.
export proc raw_child_object(base: Path, id: Str) -> Map[Any]? {
  let text = match (base / f"{id}/child.json").read_text() {
    Ok(found) => found
    Err(_) => { return null }
  }
  let decoded = json.decode(text) ?? { |_| return null }
  view.fields(decoded)
}

## One usage row as the records adapter prints it.
export proc row_json(row: UsageRow) -> Map[Any] {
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
