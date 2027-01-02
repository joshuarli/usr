##! Decodes a worker session record and refuses one the bridge could not have admitted.

use json_record as records
use policy_data as data
use process_table

## The record breaks a rule of the session format; the message names it.
export error RecordError = Invalid

## The program or SDK that runs a worker.
export enum Executor: Str { Codex = "codex", Pi = "pi", Fx = "fx", Xfx = "xfx" }
## An executor with its pinned model. Codex has no provider, and only FX pins a runtime version.
export type Target = {executor: Executor, provider: Str?, model: Str, effort: Str, runtime: Str?}
## One durable XD driver task: its store, XFX session and latest Report.
export type XdTurn = {
  store: Str, home: Str, session: Str, task: Str, status: Str, generation: Int, submitted: Bool, report: Str,
  verdict: Str?, due: Int?, point: Str?, owner_pid: Int?, owner_start: Str?, error: Str?,
  lease: Str?, worker: Str?, epoch: Int?, xd_src: Str?,
}
## How far a session has come: a started process, a Pi session, an interrupted change of executor, or a durable XD task.
export enum Execution { Process(process_table.Run), PiSession(Str), Transition(Bool), Xd(XdTurn) }
## The scope a session was admitted with.
export type Scope = {base_revision: Str, writable_paths: List[Str], stop_on: Str}
## The routes a session was admitted with. An fx-fallback plan starts on FX and ends with every Pi route, a codex-last plan starts on Pi and may
## end on a terminal route, a pi-only plan never leaves Pi, and a leaf plan has one process route.
export type Plan = {kind: Str, directApi: Target?, pi: List[Target], codex: Target?, fx: Target?, gateway: Target?, xfx: Target?, xfxGateway: Target?, xfxOpenRouter: Target?, subscription: Target?, terminal: Target?}
## The owner process that manages a session.
export type Owner = {id: Str, generation: Int}
## A decoded session record.
export type Session = {
  id: Str, cwd: Str, title: Str, tier: Str, attempts: Int, scope: Scope, plan: Plan, target: Target, execution: Execution,
  lane_branch: Str?, fallback_reason: Str?, fallback_detail: Str?, fallback_blocked: Str?,
  continuations: Int, steers: Int, extensions: Int, cancel_requested: Bool,
  pending_steer: Map[Any]?, last_steer: Map[Any]?, owner: Owner?, admitting_parent: Str?,
}

const SESSION_ID = rx"^usrw_[a-f0-9-]{36}$"
const XD_SESSION = rx"^[A-Za-z0-9_-]{1,128}$"
const XD_STATUSES = ["running", "idle", "crashed", "done", "failed"]
const XD_VERDICTS = ["completed", "failed", "cancelled", "faulted"]
const OWNER_ID = rx"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
const REVISION = rx"^[a-f0-9]{40}$"
const FX_VERSION = rx"^\d{1,4}\.\d{1,4}\.\d{1,4}$"
const LINE_BREAKING = rx"[\x00-\x1F\x7F-\x9F\x{2028}\x{2029}]"
const PATTERN = rx"[*?\[\]\\\x00]"
const EFFORTS = ["off", "low", "medium", "high", "xhigh", "max"]
const FX_WORKER_PROVIDERS = ["opencode-go", "gateway"]
const XFX_WORKER_PROVIDERS = ["opencode-go", "gateway", "openrouter", "subscription"]
const LIFECYCLE = "Invalid persisted worker lifecycle; manual reconciliation required"
const SCOPE_FIELDS = ["base_revision", "writable_paths", "acceptance_proof", "attempt_limit", "stop_on"]
const EXPECTATIONS: Map[Str] = {
  base_revision: """40 hex characters: one string of exactly 40 lowercase hex digits (0-9, a-f), such as "0123456789abcdef0123456789abcdef01234567\"""",
  writable_paths: """an array of unique relative path strings, at most 20 items, each a non-empty string of at most 512 characters with no leading /, no *, ?, [, ] or \\ characters, and no . / .. / .git / .work segments, such as ["src/"]""",
  acceptance_proof: """one non-empty string of at most 2000 characters, such as "make test exits 0\"""",
  attempt_limit: "the integer 1 or 2, such as 1",
  stop_on: """one non-empty string, or a list of at most 20 non-empty strings, of at most 2000 characters in total, such as "Stop on: ambiguity; new dependency; ...\"""",
}
const SCOPE_EXAMPLE = """{"base_revision":"0123456789abcdef0123456789abcdef01234567","writable_paths":["src/"],"acceptance_proof":"make test exits 0","attempt_limit":1,"stop_on":"Stop on: ambiguity; new dependency; ..."}"""

pure invalid(message: Str) -> Error {
  RecordError.Invalid(message)
}

## Whether a text has the form of a worker session ID.
export pure is_session_id(value: Str) -> Bool {
  SESSION_ID.matches(value)
}

## A value that must be text with something in it, at most limit UTF-16 units long.
export pure required(value: Any, name: Str, limit: Int? = 2000) -> Result[Str, Error] {
  let text = value.require(Str) ?? { |_| return Err(invalid(f"Invalid {name}")) }
  return Err(invalid(f"Invalid {name}")) when text.trim() == "" or (limit != null and records.units(text) > limit)
  Ok(text)
}

pure optional(record: Map[Any], key: Str, name: Str, limit: Int = 2000) -> Result[Str?, Error] {
  if key in record { Ok(required(record[key], name, limit)?) } else { Ok(null) }
}

pure object(value: Any, message: Str) -> Result[Map[Any], Error] {
  value.require(Map[Any]) ?? { |_| return Err(invalid(message)) }
}

pure counter(record: Map[Any], key: Str) -> Result[Int, Error] {
  return Ok(0) when key not in record
  let value = record[key].require(Int) ?? -1
  return Err(invalid(f"Invalid persisted {key}")) when value < 0
  Ok(value)
}

pure effort_of(value: Any) -> Result[Str, Error] {
  let effort = value.require(Str) ?? ""
  return Err(invalid("Invalid persisted effort")) when effort not in EFFORTS
  Ok(effort)
}

pure model_of(value: Any) -> Result[Str, Error] {
  let model = required(value, "persisted model", limit: 512)?
  return Err(invalid(f"Prohibited persisted model; manual reconciliation required: {model}")) when data.banned(model, data.BANNED_MODELS)
  Ok(model)
}

pure codex_target(value: Any) -> Result[Target, Error] {
  let pin = object(value, "Invalid persisted model pin")?
  Ok(Target(executor: Codex, provider: null, model: model_of(records.field(pin, "model"))?, effort: effort_of(records.field(pin, "effort"))?, runtime: null))
}

## Decodes the pin of an FX run.
export pure fx_target(value: Any) -> Result[Target, Error] {
  let pin = object(value, "Invalid persisted FX version")?
  let runtime = records.text(pin, "runtimeVersion") ?? ""
  return Err(invalid("Invalid persisted FX version")) when !FX_VERSION.matches(runtime)
  let model = model_of(records.field(pin, "model"))?
  let effort = effort_of(records.field(pin, "effort"))?
  Ok(Target(executor: Fx, provider: required(records.field(pin, "provider"), "FX provider", limit: 128)?, model:, effort:, runtime:))
}

## Decodes the pin of an opt-in XFX run.
export pure xfx_target(value: Any) -> Result[Target, Error] {
  let pin = object(value, "Invalid persisted XFX version")?
  let runtime = records.text(pin, "runtimeVersion") ?? ""
  return Err(invalid("Invalid persisted XFX version")) when !FX_VERSION.matches(runtime)
  let model = model_of(records.field(pin, "model"))?
  let effort = effort_of(records.field(pin, "effort"))?
  let provider = required(records.field(pin, "provider"), "XFX provider", limit: 128)?
  return Err(invalid("Unsupported persisted XFX worker provider")) when provider not in XFX_WORKER_PROVIDERS
  Ok(Target(executor: Xfx, provider:, model:, effort:, runtime:))
}

pure fx_worker_target(value: Any) -> Result[Target, Error] {
  let target = fx_target(value)?
  return Err(invalid("Unsupported persisted FX worker provider")) when (target.provider ?? "") not in FX_WORKER_PROVIDERS
  Ok(target)
}

## A direct API route is bound to one credential class across restarts.
export const DIRECT_CREDENTIAL = "openai-api:CODEX_API_KEY"

## Whether a Pi worker is using the direct Responses API.
export pure direct(target: Target) -> Bool {
  target.executor == Pi and target.provider == f"{data.DirectApiProvider}"
}

## The provider, model, effort and any credential class kept by both session records.
export pure pi_model(target: Target) -> Map[Any] {
  let pin: Map[Any] = {providerID: target.provider, id: target.model, variant: target.effort}
  if direct(target) { pin.set("credentialClass", DIRECT_CREDENTIAL) } else { pin }
}

## The only direct API worker a tier may admit.
export pure direct_api_model(tier: Str) -> Map[Any] {
  let pin = data.direct_api_pin(tier)
  pi_model(Target(executor: Pi, provider: f"{pin.providerID}", model: pin.id, effort: f"{pin.variant}", runtime: null))
}

pure pi_target(value: Any) -> Result[Target, Error] {
  let pin = object(value, "Invalid persisted Pi model")?
  return Err(invalid("Missing admitted Pi effort; manual reconciliation required")) when "variant" not in pin
  let target = Target(executor: Pi, provider: required(records.field(pin, "providerID"), "Pi provider", limit: 512)?,
            model: model_of(records.field(pin, "id"))?, effort: effort_of(pin["variant"])?, runtime: null)
  if direct(target) {
    return Err(invalid("Invalid direct API credential class")) when records.field(pin, "credentialClass") != DIRECT_CREDENTIAL
    return Err(invalid("Invalid direct API model or effort")) when !(data.TIERS |> any { |tier| direct_api_model(tier) == pi_model(target) })
  } else if "credentialClass" in pin {
    return Err(invalid("Unexpected credential class on Pi route"))
  }
  Ok(target)
}

pure pi_targets(value: Any) -> Result[List[Target], Error] {
  let pins = value.require(List[Any]) ?? []
  return Err(invalid("Invalid persisted Pi plan")) when pins == [] or pins.len() > 8
  let targets = [pi_target(pin)? for pin in pins]
  return Err(invalid("Direct API requires a separate admitted route")) when targets |> any { |target| direct(target) }
  Ok(targets)
}

pure target_of(value: Any) -> Result[Target, Error] {
  let record = object(value, LIFECYCLE)?
  let selection = records.field(record, "selection")
  match records.text(record, "executor") {
    "fx" => fx_target(selection)
    "xfx" => xfx_target(selection)
    "pi" => pi_target(selection)
    "codex" => codex_target(selection)
    else => Err(invalid(LIFECYCLE))
  }
}

## Decodes the plan a session was admitted with.
export pure plan_of(value: Any) -> Result[Plan, Error] {
  let plan = object(value, "Invalid persisted worker plan")?
  let kind = records.text(plan, "kind") ?? ""
  let directApi = if "directApi" in plan { pi_target(plan["directApi"])? } else { null }
  if directApi != null and (kind == "leaf" or !direct(directApi)) { return Err(invalid("Invalid direct API route")) }
  match kind {
    "leaf" => {
      let target = target_of(records.field(plan, "target"))?
      return Err(invalid("A leaf plan requires a subprocess runtime")) when target.executor == Pi
      let on_fx = target.executor == Fx
      Ok(Plan(kind:, directApi:, pi: [], codex: if on_fx { null } else { target }, fx: if on_fx { target } else { null }, gateway: null, xfx: null,
              xfxGateway: null, xfxOpenRouter: null, subscription: null, terminal: null))
    }
    "fx-fallback" => {
      return Err(invalid("Persisted retired executor plan; manual reconciliation required")) when "command" in plan
      Ok(Plan(kind:, directApi:, fx: fx_target(records.field(plan, "fx"))?, gateway: if "fxGateway" in plan { fx_target(plan["fxGateway"])? } else { null },
              codex: codex_target(records.field(plan, "codex"))?, pi: pi_targets(records.field(plan, "pi"))?, xfx: null, xfxGateway: null, xfxOpenRouter: null,
              subscription: null, terminal: null))
    }
    "xfx-fallback" => {
      return Err(invalid("Persisted retired executor plan; manual reconciliation required")) when "command" in plan
      Ok(Plan(kind:, directApi:, fx: if "fx" in plan { fx_target(plan["fx"])? } else { null },
              gateway: if "fxGateway" in plan { fx_target(plan["fxGateway"])? } else { null },
              xfx: xfx_target(records.field(plan, "xfx"))?,
              xfxGateway: if "xfxGateway" in plan { xfx_target(plan["xfxGateway"])? } else { null },
              xfxOpenRouter: if "xfxOpenRouter" in plan { xfx_target(plan["xfxOpenRouter"])? } else { null },
              subscription: if "subscription" in plan { xfx_target(plan["subscription"])? } else { null },
              codex: if "codex" in plan { codex_target(plan["codex"])? } else { null }, pi: pi_targets(records.field(plan, "pi"))?, terminal: null))
    }
    "codex-last" => {
      return Err(invalid("Persisted retired executor plan; manual reconciliation required")) when "command" in plan
      Ok(Plan(kind:, directApi:, pi: pi_targets(records.field(plan, "pi"))?, codex: codex_target(records.field(plan, "codex"))?,
              fx: if "fx" in plan { fx_worker_target(plan["fx"])? } else { null }, gateway: if "fxGateway" in plan { fx_worker_target(plan["fxGateway"])? } else { null },
              xfx: if "xfx" in plan { xfx_target(plan["xfx"])? } else { null },
              xfxGateway: if "xfxGateway" in plan { xfx_target(plan["xfxGateway"])? } else { null },
              xfxOpenRouter: if "xfxOpenRouter" in plan { xfx_target(plan["xfxOpenRouter"])? } else { null },
              subscription: if "subscription" in plan { xfx_target(plan["subscription"])? } else { null }, terminal: terminal_of(plan)?))
    }
    "pi-only" => Ok(Plan(kind:, directApi:, pi: pi_targets(records.field(plan, "pi"))?, codex: null, fx: null, gateway: null, xfx: null, xfxGateway: null, xfxOpenRouter: null,
                         subscription: null, terminal: terminal_of(plan)?))
    else => Err(invalid("Invalid persisted worker plan"))
  }
}

pure terminal_of(plan: Map[Any]) -> Result[Target?, Error] {
  return Ok(null) when "terminal" not in plan
  let target = pi_target(plan["terminal"])?
  if direct(target) { Err(invalid("Direct API cannot replace terminal route")) } else { Ok(target) }
}

pure destinations(plan: Plan) -> List[Target] {
  var found = plan.pi
  for target in [plan.codex, plan.fx, plan.gateway, plan.xfx, plan.xfxGateway, plan.xfxOpenRouter, plan.subscription, plan.directApi, plan.terminal] {
    if target != null { found += [target] }
  }
  found
}

## Decodes the recorded process of a run.
export pure run_of(value: Any) -> Result[process_table.Run, Error] {
  const REFUSAL = "Invalid persisted worker process"
  let record = object(value, REFUSAL)?
  let proc_start = records.field(record, "proc_start").require(Str?) ?? { |_| return Err(invalid(REFUSAL)) }
  let pid = records.integer(record, "pid") ?? 0
  return Err(invalid(REFUSAL)) when pid <= 0
  Ok(process_table.Run(pid:, output: required(records.field(record, "output"), "process output", limit: 4096)?,
                       errors: required(records.field(record, "errors"), "process errors", limit: 4096)?,
                       started_at: required(records.field(record, "started_at"), "process start")?, proc_start:))
}

type Course = {target: Target, execution: Execution}

pure nullable_text(record: Map[Any], key: Str, label: Str, limit: Int) -> Result[Str?, Error] {
  if key not in record { return Ok(null) }
  let value = record[key]
  if value == null { return Ok(null) }
  let text = value.require(Str) ?? { |_| return Err(invalid(f"Invalid persisted {label}")) }
  return Err(invalid(f"Invalid persisted {label}")) when records.units(text) > limit
  Ok(text)
}

pure nullable_int(record: Map[Any], key: Str, label: Str) -> Result[Int?, Error] {
  if key not in record { return Ok(null) }
  let value = record[key]
  if value == null { return Ok(null) }
  Ok(value.require(Int) ?? { |_| return Err(invalid(f"Invalid persisted {label}")) })
}

pure xd_turn_of(value: Any) -> Result[XdTurn, Error] {
  const REFUSAL = "Invalid persisted XD task"
  let details = object(value, REFUSAL)?
  let store = records.text(details, "store") ?? ""
  let home = records.text(details, "home") ?? ""
  let session = records.text(details, "session") ?? ""
  let task = records.text(details, "task") ?? ""
  let report = records.text(details, "report") ?? ""
  if store == "" or records.units(store) > 4096 or home == "" or records.units(home) > 4096 or report == "" or records.units(report) > 4096 {
    return Err(invalid(REFUSAL))
  }
  if task == "" or records.units(task) > 128 or !XD_SESSION.matches(session) { return Err(invalid(REFUSAL)) }
  let status = records.text(details, "status") ?? ""
  return Err(invalid("Invalid persisted XD status")) when status not in XD_STATUSES
  let generation = records.integer(details, "generation") ?? -1
  return Err(invalid("Invalid persisted XD generation")) when generation < 0
  let submitted = (details.get("submitted") ?? null).require(Bool) ?? { |_| return Err(invalid("Invalid persisted XD submission state")) }
  let verdict = nullable_text(details, "verdict", "XD verdict", 64)?
  if let found = verdict { return Err(invalid("Invalid persisted XD verdict")) when found not in XD_VERDICTS }
  let point = nullable_text(details, "point", "XD crash point", 64)?
  let error = nullable_text(details, "error", "XD error", 4000)?
  let due = nullable_int(details, "due", "XD due time")?
  let owner_pid = nullable_int(details, "owner_pid", "XD owner pid")?
  let owner_start = nullable_text(details, "owner_start", "XD owner start", 128)?
  let lease = nullable_text(details, "lease", "XD lease", 256)?
  let worker = nullable_text(details, "worker", "XD worker", 256)?
  let epoch = nullable_int(details, "epoch", "XD lease epoch")?
  if lease != null and lease == "" { return Err(invalid("Invalid persisted XD lease")) }
  if worker != null and worker == "" { return Err(invalid("Invalid persisted XD worker")) }
  if epoch != null and epoch < 0 { return Err(invalid("Invalid persisted XD lease epoch")) }
  let xd_src = nullable_text(details, "xd_src", "XD source", 4096)?
  Ok(XdTurn(store:, home:, session:, task:, status:, generation:, submitted:, report:, verdict:, due:, point:, owner_pid:, owner_start:,
    error:, lease:, worker:, epoch:, xd_src:))
}

pure course_of(value: Any) -> Result[Course, Error] {
  let record = object(value, LIFECYCLE)?
  match records.text(record, "kind") {
    "process" => {
      let target = target_of(value)?
      return Err(invalid("Pi is not a subprocess execution")) when target.executor == Pi
      Ok(Course(target:, execution: Process(run_of(records.field(record, "run"))?)))
    }
    "pi" => {
      let target = pi_target(records.field(record, "selection"))?
      Ok(Course(target:, execution: PiSession(required(records.field(record, "session_id"), "Pi session", limit: 32000)?)))
    }
    "transition" => {
      if "previous_run" in record { let _ = run_of(record["previous_run"])? }
      let _ = optional(record, "pi_id", "Pi session", limit: 32000)?
      let destination = records.object(records.field(record, "to")) ?? {}
      let target = target_of(destination)?
      Ok(Course(target:, execution: Transition(target.executor == Pi and records.field(destination, "admitting") == true)))
    }
    "xd" => {
      let target = target_of(value)?
      return Err(invalid("XD execution requires an XFX target")) when target.executor != Xfx
      Ok(Course(target:, execution: Xd(xd_turn_of(records.field(record, "xd"))?)))
    }
    else => Err(invalid(LIFECYCLE))
  }
}

pure requirement(field: Str) -> Str {
  f"{field} must be {EXPECTATIONS[field]}"
}

pure kind_of(value: Any) -> Str {
  if value == null { "null" } else if value is List[Any] { "array" } else if value is Str { "string" } else if value is Bool { "boolean" } else if value is Map[Any] { "object" } else { "number" }
}

pure mismatch(field: Str, value: Any, detail: Str = "") -> Error {
  invalid(f"{requirement(field)} (got {kind_of(value)}){detail}")
}

pure valid_path(name: Str) -> Bool {
  let segments = (if name.ends_with("/") { name[..-1] } else { name }).split("/")
  !name.starts_with("/") and records.units(name) <= 512 and !PATTERN.matches(name) and !(segments |> any { |part| part in ["", ".", "..", ".git", ".work"] })
}

pure stop_text(value: Any) -> Str? {
  let items = if value is Str { [value] } else { value.require(List[Str]) ?? [] }
  return null when items == [] or items.len() > 20 or "" in [item.trim() for item in items]
  let joined = items.join("; ")
  if records.units(joined) > 2000 { null } else { joined }
}

## Decodes a scope and refuses one the tier may not have.
export pure scope_of(value: Any, tier: Str) -> Result[Scope, Error] {
  let fields = SCOPE_FIELDS.join(", ")
  let scope = object(value, f"scope must be an object with fields {fields}, such as {SCOPE_EXAMPLE}")?
  for key in SCOPE_FIELDS { return Err(invalid(f"Missing scope field: {key}; {requirement(key)}")) when key not in scope }
  for {key} in scope {
    return Err(invalid(f"Unknown scope field: {key}; allowed fields are {fields}, such as {SCOPE_EXAMPLE}")) when key not in SCOPE_FIELDS
  }
  let base_revision = records.text(scope, "base_revision") ?? ""
  return Err(mismatch("base_revision", scope["base_revision"])) when !REVISION.matches(base_revision)
  let refusal = mismatch("writable_paths", scope["writable_paths"], detail: "; must name at most 20 exact files or directories")
  let writable_paths = scope["writable_paths"].require(List[Str]) ?? { |_| return Err(refusal) }
  return Err(refusal) when writable_paths.len() > 20
  if tier == "scout" and writable_paths != [] {
    return Err(invalid("writable_paths: scouts are read-only and writable_paths must be an empty array [] (type: array, limit: 0 items), such as []"))
  }
  if tier != "scout" and writable_paths == [] {
    return Err(invalid(f"writable_paths: writers need specific writable_paths; {requirement("writable_paths")} and the array must be non-empty"))
  }
  for name in writable_paths { return Err(invalid(f"Invalid writable path: {json.encode(name)?}; {requirement("writable_paths")}")) when !valid_path(name) }
  return Err(invalid(f"Duplicate writable_paths; {requirement("writable_paths")}")) when (writable_paths |> unique-by .).len() != writable_paths.len()
  let _ = required(scope["acceptance_proof"], "proof") ?? { |_| return Err(mismatch("acceptance_proof", scope["acceptance_proof"])) }
  let stop_on = stop_text(scope["stop_on"])
  return Err(mismatch("stop_on", scope["stop_on"])) when stop_on == null
  return Err(mismatch("attempt_limit", scope["attempt_limit"])) when scope["attempt_limit"] != 1 and scope["attempt_limit"] != 2
  Ok(Scope(base_revision:, writable_paths:, stop_on:))
}

pure note_of(record: Map[Any], key: Str) -> Result[Str?, Error] {
  return Ok(null) when key not in record
  let note = record[key].require(Str) ?? { |_| return Err(invalid(f"Invalid persisted {key}")) }
  return Err(invalid(f"Invalid persisted {key}")) when records.units(note) > 32000
  Ok(note)
}

pure extensions_of(record: Map[Any]) -> Result[Int, Error] {
  return Ok(0) when "attempt_extensions" not in record
  let entries = record["attempt_extensions"].require(List[Any]) ?? { |_| return Err(invalid("Invalid persisted attempt extensions")) }
  var added = 0
  for value in entries {
    let entry = object(value, "Invalid persisted attempt extension")?
    let count = records.integer(entry, "added") ?? 0
    return Err(invalid("Invalid persisted attempt extension")) when count not in [1, 2]
    let _ = required(records.field(entry, "reason"), "extension reason")?
    let _ = required(records.field(entry, "at"), "extension time")?
    added += count
  }
  return Err(invalid("Invalid persisted attempt extensions")) when added > 2
  Ok(added)
}

pure pending_steer_of(record: Map[Any]) -> Result[Map[Any]?, Error] {
  return Ok(null) when "pending_steer" not in record
  const REFUSAL = "Invalid persisted pending steer"
  let pending = object(record["pending_steer"], REFUSAL)?
  let phase = records.text(pending, "phase") ?? ""
  let caller_pid = records.integer(pending, "caller_pid") ?? 0
  return Err(invalid(REFUSAL)) when phase not in ["signaling", "relaunching"] or caller_pid <= 0 or "previous_output" not in pending
  let previous_output = pending["previous_output"].require(Str?) ?? { |_| return Err(invalid(REFUSAL)) }
  var steer: Map[Any] = {
    note: required(records.field(pending, "note"), "steer note", limit: null)?,
    requested_at: required(records.field(pending, "requested_at"), "steer time")?, phase, caller_pid, previous_output,
  }
  if "request_id" in pending { steer["request_id"] = required(pending["request_id"], "steer request", limit: 128)? }
  if "planned_run" in pending {
    let planned = object(pending["planned_run"], "Invalid planned steer run")?
    steer["planned_run"] = {
      output: required(records.field(planned, "output"), "planned output", limit: 4096)?,
      errors: required(records.field(planned, "errors"), "planned errors", limit: 4096)?,
      started_at: required(records.field(planned, "started_at"), "planned start")?,
    }
  }
  Ok(steer)
}

pure last_steer_of(record: Map[Any]) -> Result[Map[Any]?, Error] {
  return Ok(null) when "last_steer" not in record
  let last = object(record["last_steer"], "Invalid persisted steer outcome")?
  let outcome = records.text(last, "outcome") ?? ""
  return Err(invalid("Invalid persisted steer outcome")) when outcome not in ["completed", "failed"]
  let steer: Map[Any] = {
    note: required(records.field(last, "note"), "steer note", limit: null)?,
    requested_at: required(records.field(last, "requested_at"), "steer time")?, outcome,
    at: required(records.field(last, "at"), "steer outcome time")?,
  }
  Ok(steer)
}

pure owner_of(record: Map[Any]) -> Result[Owner?, Error] {
  return Ok(null) when "owner" not in record
  const REFUSAL = "Invalid persisted session owner"
  let owner = object(record["owner"], REFUSAL)?
  let id = records.text(owner, "owner_id") ?? ""
  let generation = records.integer(owner, "owner_generation") ?? 0
  return Err(invalid(REFUSAL)) when !OWNER_ID.matches(id) or generation < 1
  Ok(Owner(id:, generation:))
}

## Whether a text can name the parent that admits a session.
export pure is_parent_id(value: Str) -> Bool {
  value not in ["", "unknown"] and records.units(value) <= 256 and value == value.trim() and !LINE_BREAKING.matches(value)
}

pure parent_of(record: Map[Any]) -> Result[Str?, Error] {
  return Ok(null) when "admitting_parent" not in record
  let parent = records.text(record, "admitting_parent") ?? ""
  if is_parent_id(parent) { Ok(parent) } else { Err(invalid("Invalid persisted admitting parent")) }
}

## Decodes the record stored under a session ID.
export pure decode(value: Any, id: Str) -> Result[Session, Error] {
  let record = object(value, "Invalid persisted worker session")?
  let cwd = records.field(record, "cwd").require(Str) ?? { |_| return Err(invalid("Invalid persisted worker session")) }
  let version = records.integer(record, "schema_version") ?? 0
  return Err(invalid("Unsupported worker session version; manual reconciliation required")) when version not in [2, 3, 4, 5]
  return Err(invalid("Persisted worker session id does not match; manual reconciliation required")) when records.field(record, "id") != id
  let tier = records.text(record, "tier") ?? ""
  if tier not in data.TIERS or (tier == "expert" and version < 4) {
    return Err(invalid("Unsupported persisted worker tier; manual reconciliation required"))
  }
  let plan = plan_of(records.field(record, "plan"))?
  if let target = plan.directApi {
    return Err(invalid("Direct API pin does not match worker tier")) when pi_model(target) != direct_api_model(tier)
  }
  let course = course_of(records.field(record, "execution"))?
  if version == 2 and (plan.kind in ["leaf", "fx-fallback", "xfx-fallback"] or course.target.executor in [Fx, Xfx]) {
    return Err(invalid("FX/leaf routes require session schema 3; manual reconciliation required"))
  }
  if version != 5 and plan.kind in ["codex-last", "xfx-fallback"] {
    return Err(invalid(f"The {plan.kind} plan requires session schema 5; manual reconciliation required"))
  }
  return Err(invalid("Execution leaves the admitted plan; manual reconciliation required")) when course.target not in destinations(plan)
  let title = required(records.field(record, "title"), "title", limit: 100)?
  let _ = required(records.field(record, "task"), "task", limit: null)?
  let saved_scope = records.field(record, "scope")
  let scope = scope_of(if saved_scope is Map[Any] { saved_scope.remove("network") } else { saved_scope }, tier)?
  return Err(invalid("Invalid persisted attempts")) when "attempts" not in record
  let attempts = counter(record, "attempts")?
  let lane_branch = if records.field(record, "lane_branch") == null { null } else { required(record["lane_branch"], "persisted lane branch", limit: 1024)? }
  let cancel_requested = if "cancel_requested" in record {
    record["cancel_requested"].require(Bool) ?? { |_| return Err(invalid("Invalid persisted cancellation state")) }
  } else {
    false
  }
  Ok(Session(
    id:, cwd:, title:, tier:, attempts:, scope:, plan:, target: course.target, execution: course.execution, lane_branch:,
    fallback_reason: note_of(record, "fallback_reason")?, fallback_detail: note_of(record, "fallback_detail")?,
    fallback_blocked: note_of(record, "fallback_blocked")?, continuations: counter(record, "continuations")?, steers: counter(record, "steers")?,
    extensions: extensions_of(record)?, cancel_requested:, pending_steer: pending_steer_of(record)?, last_steer: last_steer_of(record)?,
    owner: owner_of(record)?, admitting_parent: parent_of(record)?,
  ))
}

## The name a session's executor has in listings; it also tells an interrupted change of executor.
export pure backend(session: Session) -> Str {
  match session.execution {
    Transition(true) => "pi-admitting"
    Transition(false) => f"{session.target.executor}-transition"
    Xd(_) => "xd"
    else => f"{session.target.executor}"
  }
}
