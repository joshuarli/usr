##! Caller-owned goal record and Stop-hook accounting for the Pi pi-goal mapping.
##!
##! One record, `<FX_HOME>/goal.json`, holds the objective, status, optional token budget, tokens used and the
##! Stop event's last accounted cumulative usage. XFX `hooks.md` defines the Stop continuation contract; the
##! scoped worker's FX_HOME is private to its session, and `xfx ask` owns one record per profile home.

use json

## Failure classes for goal record operations.
export error GoalError = Invalid(message: Str) | Unsafe(message: Str)

## The largest hook event or record accepted.
export const INPUT_LIMIT = 1048576
const RECORD_LIMIT = 65536
const RECORD_NAME = "goal.json"
const STATUSES = ["active", "paused", "complete", "budget_limited"]

## One goal record.
export type Goal = {objective: Str, status: Str, token_budget: Int?, tokens_used: Int, accounted_total: Int}

## The profile home holding the record: FX_HOME, else $HOME/.fx.
export proc home() -> Result[Path, Error] {
  let configured = env.get_or("FX_HOME", "") ?? ""
  if configured != "" { return Ok(fp"{configured}") }
  let user = env.get_or("HOME", "") ?? ""
  if user == "" { return Err(GoalError.Invalid("FX_HOME and HOME are unset")) }
  Ok(fp"{user}/.fx")
}

pure record_path(directory: Path) -> Path {
  directory / RECORD_NAME
}

# Create missing ancestors and require an owner-private final directory.
proc ensure_home(directory: Path) -> Result[Unit, Error] {
  var missing: List[Path] = []
  var current = directory
  while !(current.exists() ?? false) {
    missing = missing.push(current)
    let parent = current.parent()
    if parent == current { break }
    current = parent
  }
  var index = missing.len() - 1
  while index >= 0 {
    let part = missing[index]
    match part.mkdir() {
      Ok(_) => part.chmod(0o700)?,
      Err(_) => {
        if !(part.is_dir() ?? false) { return Err(GoalError.Unsafe(f"cannot create {part}")) }
      }
    }
    index -= 1
  }
  let info = match fs.stat(directory, follow_symlinks: false) {
    Ok(found) => found,
    Err(_) => { return Err(GoalError.Unsafe(f"missing goal home: {directory}")) }
  }
  let uid = unix.id()?.uid
  if info.kind != "dir" or info.uid != uid or info.mode.bit_and(0o077) != 0 {
    return Err(GoalError.Unsafe(f"unsafe goal home: {directory}"))
  }
  Ok()
}

## One record's JSON object fields, in the order the docs list them.
export pure fields(record: Goal) -> Map[Any] {
  {
    objective: record.objective,
    status: record.status,
    token_budget: record.token_budget,
    tokens_used: record.tokens_used,
    accounted_total: record.accounted_total,
  }
}

proc decode(text: Str) -> Result[Goal, Error] {
  let decoded = match json.decode(text) {
    Ok(found) => found,
    Err(_) => { return Err(GoalError.Invalid("goal record is not JSON")) }
  }
  let table = match decoded.require(Map[Any]) {
    Ok(found) => found,
    Err(_) => { return Err(GoalError.Invalid("goal record is not an object")) }
  }
  let objective = match (table.get("objective") ?? null).require(Str) {
    Ok(found) => found,
    Err(_) => { return Err(GoalError.Invalid("goal record needs a string objective")) }
  }
  let status = match (table.get("status") ?? null).require(Str) {
    Ok(found) => found,
    Err(_) => { return Err(GoalError.Invalid("goal record needs a string status")) }
  }
  if status not in STATUSES { return Err(GoalError.Invalid(f"unknown goal status: {status}")) }
  var token_budget: Int? = null
  let raw_budget = table.get("token_budget") ?? null
  if raw_budget != null {
    if !(raw_budget is Int) { return Err(GoalError.Invalid("goal token_budget must be an integer or null")) }
    token_budget = raw_budget.require(Int)?
    if (token_budget ?? 0) < 0 { return Err(GoalError.Invalid("goal token_budget cannot be negative")) }
  }
  let tokens_used = match (table.get("tokens_used") ?? null).require(Int) {
    Ok(found) => found,
    Err(_) => { return Err(GoalError.Invalid("goal record needs an integer tokens_used")) }
  }
  let accounted_total = match (table.get("accounted_total") ?? null).require(Int) {
    Ok(found) => found,
    Err(_) => { return Err(GoalError.Invalid("goal record needs an integer accounted_total")) }
  }
  if tokens_used < 0 or accounted_total < 0 { return Err(GoalError.Invalid("goal usage cannot be negative")) }
  Ok(Goal(objective:, status:, token_budget:, tokens_used:, accounted_total:))
}

proc read_record(directory: Path) -> Result[Goal?, Error] {
  let target = record_path(directory)
  let present = match target.exists() {
    Ok(found) => found,
    Err(_) => false
  }
  if !present { return Ok(null) }
  let info = fs.stat(target, follow_symlinks: false)?
  let uid = unix.id()?.uid
  if info.kind != "file" or info.uid != uid or info.mode.bit_and(0o077) != 0 {
    return Err(GoalError.Unsafe("unsafe goal record"))
  }
  if info.size > RECORD_LIMIT { return Err(GoalError.Invalid("goal record is too large")) }
  let text = target.read_text()?
  Ok(decode(text)?)
}

proc write_record(directory: Path, record: Goal) -> Result[Unit, Error] {
  ensure_home(directory)?
  let text = json.encode(fields(record), pretty: true)? + "\n"
  fs.open_root(directory)?.write_atomic(Path(RECORD_NAME).require(RelPath)?, text, mode: 0o600)
}

## Validate a new objective and token budget.
export proc make(objective: Str, token_budget: Int?) -> Result[Goal, Error] {
  let trimmed = objective.trim()
  if trimmed == "" { return Err(GoalError.Invalid("objective is required.")) }
  if let budget = token_budget {
    if budget <= 0 { return Err(GoalError.Invalid("tokenBudget must be a positive number when provided.")) }
  }
  Ok(Goal(objective: trimmed, status: "active", token_budget:, tokens_used: 0, accounted_total: 0))
}

## Create and persist a new active goal, replacing any earlier one.
export proc create(objective: Str, token_budget: Int?) -> Result[Goal, Error] {
  let next = make(objective, token_budget)?
  write_record(home()?, next)?
  Ok(next)
}

## The current goal recorded under FX_HOME, or null when none exists.
export proc current() -> Result[Goal?, Error] {
  read_record(home()?)
}

## Mark the current goal complete.
export proc complete() -> Result[Goal, Error] {
  let directory = home()?
  if let existing = read_record(directory)? {
    let next = Goal(objective: existing.objective, status: "complete", token_budget: existing.token_budget,
                      tokens_used: existing.tokens_used, accounted_total: existing.accounted_total)
    write_record(directory, next)?
    return Ok(next)
  }
  Err(GoalError.Invalid("No goal is set."))
}

## Set an owner-chosen status (pause or resume).
export proc set_status(status: Str) -> Result[Goal, Error] {
  if status not in ["active", "paused"] { return Err(GoalError.Invalid(f"unsupported owner status: {status}")) }
  let directory = home()?
  if let existing = read_record(directory)? {
    let next = Goal(objective: existing.objective, status:, token_budget: existing.token_budget,
                    tokens_used: existing.tokens_used, accounted_total: existing.accounted_total)
    write_record(directory, next)?
    return Ok(next)
  }
  Err(GoalError.Invalid("No goal is set."))
}

## Remove the goal record; clearing without a record succeeds.
export proc clear() -> Result[Unit, Error] {
  let target = record_path(home()?)
  match fs.stat(target, follow_symlinks: false) {
    Ok(info) => {
      if info.kind != "file" { return Err(GoalError.Unsafe("unsafe goal record")) }
      target.remove()?
    },
    Err(_) => {}
  }
  Ok(())
}

## The pretty JSON document for a record.
export proc rendered(record: Goal) -> Result[Str, Error] {
  Ok(json.encode(fields(record), pretty: true)? + "\n")
}

proc usage_total(event: Map[Any]) -> Result[Int, Error] {
  let raw_usage = event.get("usage") ?? null
  if !(raw_usage is Map[Any]) { return Err(GoalError.Invalid("the Stop event carries no usage")) }
  let usage = raw_usage.require(Map[Any])?
  let raw_total = usage.get("total_tokens") ?? null
  if !(raw_total is Int) { return Err(GoalError.Invalid("usage.total_tokens must be an integer")) }
  let total = raw_total.require(Int)?
  if total < 0 { return Err(GoalError.Invalid("usage.total_tokens must be non-negative")) }
  Ok(total)
}

pure continuation_reason(record: Goal) -> Str {
  let budget = if let limit = record.token_budget {
    let left = limit - record.tokens_used
    let remaining = if left > 0 { left } else { 0 }
    f"token budget {limit}, tokens remaining {remaining}"
  } else {
    "no token budget"
  }
  f"Continue pursuing the goal: {record.objective}. Tokens used: {record.tokens_used}; {budget}. " +
    "Avoid repeating work that is already done, choose the next concrete action toward the objective, and audit it " +
    "against current evidence before calling update_goal with status \"complete\"; call update_goal only when the " +
    "objective is achieved and no required work remains."
}

## Account one Stop event and return the block reason, or null when the turn should end.
export proc stop_reason(event: Map[Any]) -> Result[Str?, Error] {
  let directory = home()?
  if let existing = read_record(directory)? {
    if existing.status != "active" { return Ok(null) }
    let total = usage_total(event)?
    let stop_hook_active = (event.get("stop_hook_active") ?? null) == true
    let base = if stop_hook_active { existing.accounted_total } else { 0 }
    let delta = if total > base { total - base } else { 0 }
    let used = existing.tokens_used + delta
    var status = "active"
    if let limit = existing.token_budget {
      if used >= limit { status = "budget_limited" }
    }
    let next = Goal(objective: existing.objective, status:, token_budget: existing.token_budget, tokens_used: used,
                      accounted_total: total)
    write_record(directory, next)?
    if status == "budget_limited" { return Ok(null) }
    return Ok(continuation_reason(next))
  }
  Ok(null)
}
