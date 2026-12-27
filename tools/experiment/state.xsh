##! Durable experiment state: its records, their JSON form, locks, worktree cleanup and initialization.

use contract
use decision
use definition
use gitops
use stdlib.git
use value

## The accepted revision and the experiment-owned ref that names it.
export type Accepted = {revision: Str, ref: Str}

## A candidate published as a ref and a retained patch.
export type Snapshot = {commit: Str, ref: Str, patch: Str, head: Str?, tree: Str}

## An operation that has begun and not been recorded; stage is snapshot or evaluate.
export type Pending = {run: Str, attempt: Int, hypothesis: Str, accepted_before: Str, candidate: Snapshot?, contract_digest: Str,
                       started_at: Str, stage: Str?}

## One recorded attempt.
export type Attempt = {attempt: Int, run: Str, hypothesis: Str, result: Str, candidate_ref: Str?, candidate_commit: Str?, patch: Str?,
                       metric: decision.Detail?, constraint_violations: List[decision.Violation], usage: Any, error: Str?, at: Str}

## Everything the experiment keeps between operations.
export type State = {schema: Int, experiment: Str, objective: Str, definition: Str, contract_digest: Str, accepted: Accepted,
                     created_at: Str, updated_at: Str, next_attempt: Int, attempts: List[Attempt], contract_changes: List[Any],
                     pending: Pending?, worktrees: List[Str], leaked_pgids: List[Int]}

## The kind of a path without following a final symlink, or null when it is missing.
export proc kind_of(target: Path) -> Str? {
  match fs.stat(target, follow_symlinks: false) {
    Ok(found) => found.kind
    Err(_) => null
  }
}

## Whether a path exists, as a regular file or directory or anything else, without following a final symlink.
export proc present(target: Path) -> Bool {
  kind_of(target) != null
}

proc text_of(found: Any, key: Str) -> Str {
  value.text_member(found, key) ?? ""
}

proc number_of(found: Any, key: Str) -> Float {
  value.number(value.member(found, key)) ?? 0.0
}

proc integer_of(found: Any, key: Str) -> Int {
  value.integer(value.member(found, key)) ?? 0
}

## A recorded snapshot, or null when the value names no commit.
export proc snapshot_from(found: Any) -> Snapshot? {
  if value.text_member(found, "commit") == null { return null }
  Snapshot(commit: text_of(found, "commit"), ref: text_of(found, "ref"), patch: text_of(found, "patch"),
           head: value.text_member(found, "head"), tree: text_of(found, "tree"))
}

## A recorded metric detail, or null for the empty object an attempt without a measurement carries.
export proc detail_from(found: Any) -> decision.Detail? {
  if value.text_member(found, "name") == null { return null }
  decision.Detail(name: text_of(found, "name"), unit: text_of(found, "unit"), direction: text_of(found, "direction"),
                  kind: text_of(found, "kind"), source: text_of(found, "source"), accepted_median: number_of(found, "accepted_median"),
                  candidate_median: number_of(found, "candidate_median"), change: number_of(found, "change"),
                  relative_change: value.number(value.member(found, "relative_change")), improvement: number_of(found, "improvement"),
                  threshold: number_of(found, "threshold"),
                  improvement_interval: [value.number(item) ?? 0.0 for item in value.elements(value.member(found, "improvement_interval"))],
                  equivalent_within: number_of(found, "equivalent_within"))
}

## The recorded constraint violations.
export proc violations_from(found: Any) -> List[decision.Violation] {
  [decision.Violation(name: text_of(item, "name"), side: text_of(item, "side"), reason: text_of(item, "reason"),
                      limit: number_of(item, "limit"), observed: value.member(item, "observed")) for item in value.elements(found)]
}

proc attempt_from(found: Any) -> Attempt {
  Attempt(attempt: integer_of(found, "attempt"), run: text_of(found, "run"), hypothesis: text_of(found, "hypothesis"),
          result: text_of(found, "result"), candidate_ref: value.text_member(found, "candidate_ref"),
          candidate_commit: value.text_member(found, "candidate_commit"), patch: value.text_member(found, "patch"),
          metric: detail_from(value.member(found, "metric")),
          constraint_violations: violations_from(value.member(found, "constraint_violations")), usage: value.member(found, "usage"),
          error: value.text_member(found, "error"), at: text_of(found, "at"))
}

proc pending_from(found: Any) -> Pending? {
  if value.fields(found) == null { return null }
  Pending(run: text_of(found, "run"), attempt: integer_of(found, "attempt"), hypothesis: text_of(found, "hypothesis"),
          accepted_before: text_of(found, "accepted_before"), candidate: snapshot_from(value.member(found, "candidate")),
          contract_digest: text_of(found, "contract_digest"), started_at: text_of(found, "started_at"), stage: value.text_member(found, "stage"))
}

## The state a decoded document holds; a missing worktree or leaked-group list is empty.
export proc state_from(found: Any) -> Result[State, Error] {
  value.ensure(value.fields(found) != null and value.integer(value.member(found, "schema")) == definition.SCHEMA, "unsupported experiment state")?
  let accepted = value.member(found, "accepted")
  Ok(State(schema: definition.SCHEMA, experiment: text_of(found, "experiment"), objective: text_of(found, "objective"),
           definition: text_of(found, "definition"), contract_digest: text_of(found, "contract_digest"),
           accepted: Accepted(revision: text_of(accepted, "revision"), ref: text_of(accepted, "ref")),
           created_at: text_of(found, "created_at"), updated_at: text_of(found, "updated_at"), next_attempt: integer_of(found, "next_attempt"),
           attempts: [attempt_from(item) for item in value.elements(value.member(found, "attempts"))],
           contract_changes: value.elements(value.member(found, "contract_changes")), pending: pending_from(value.member(found, "pending")),
           worktrees: [value.string(item) ?? "" for item in value.elements(value.member(found, "worktrees"))],
           leaked_pgids: [value.integer(item) ?? 0 for item in value.elements(value.member(found, "leaked_pgids"))]))
}

## The directory holding one experiment's durable state, inside the Git common directory.
export proc state_dir_of(root: Path, spec: definition.Definition) -> Result[Path, Error] {
  Ok(fp"{gitops.common_dir(root)?}/usr-experiment/{spec.id}")
}

## The state file inside a state directory.
export proc state_file(state_dir: Path) -> Path {
  fp"{state_dir}/state.json"
}

## The ref that names an experiment's accepted revision.
export pure accepted_ref(experiment: Str) -> Str {
  "refs/experiments/" + experiment + "/accepted"
}

## Read the state; an uninitialized experiment is an error.
export proc load_state(state_dir: Path) -> Result[State, Error] {
  let file = state_file(state_dir)
  if kind_of(file) != "file" { return Err(value.failure("experiment is not initialized; run experiment init")) }
  let decoded = match file.read_text() {
    Ok(text) => match json.decode(text) {
      Ok(found) => found
      Err(error) => { return Err(value.failure(f"cannot read {file.display()}: {error.message}")) }
    }
    Err(error) => { return Err(value.failure(f"cannot read {file.display()}: {error.message}")) }
  }
  state_from(decoded)
}

## Persist the state with a fresh update time and return it.
export proc save_state(state_dir: Path, state: State) -> Result[State, Error] {
  let saved = {...state, updated_at: value.now()}
  value.write_json(state_file(state_dir), saved)?
  Ok(saved)
}

## The next unused attempt number, from the attempt refs.
export proc next_attempt(root: Path, experiment: Str) -> Result[Int, Error] {
  let prefix = "refs/experiments/" + experiment + "/"
  var highest = 0
  for reference in git.text(root, ["for-each-ref", "--format=%(refname)", prefix])?.lines() {
    if reference.starts_with(prefix) {
      let suffix = reference.byte_slice(prefix.byte_len())
      let found = suffix.parse_int() ?? -1
      if suffix != "" and found >= 0 and found > highest { highest = found }
    }
  }
  Ok(highest + 1)
}

## Take the exclusive lock on a file without waiting; the caller's scope owns and releases it.
export proc acquire(file: Path) -> Result[FsLock, Error] {
  file.parent().mkdir(true)?
  match fs.lock(file, nonblocking: true) {
    Ok(held) => Ok(held)
    Err(_) => Err(value.failure(f"another experiment operation holds {file.display()}"))
  }
}

## The file that serializes measurements on this host.
export proc measurement_lock() -> Result[Path, Error] {
  match env.get("USR_EXPERIMENT_MEASURE_LOCK") {
    Ok(override) => if override != "" { return Ok(value.resolved(Path(override))?) }
    Err(_) => {}
  }
  let state_home = match env.get("XDG_STATE_HOME") {
    Ok(found) => if found != "" { found } else { "" }
    Err(_) => ""
  }
  if state_home != "" { return Ok(fp"{state_home}/usr-experiment/measure.lock") }
  let home = match env.get("HOME") {
    Ok(found) => found
    Err(_) => ""
  }
  Ok(fp"{home}/.local/state/usr-experiment/measure.lock")
}

## The directory that holds evaluation worktrees, created private; a symlink there is refused.
export proc ensure_runtime_dir(state_dir: Path) -> Result[Path, Error] {
  let runtime = fp"{state_dir}/wt"
  if kind_of(runtime) == "symlink" { return Err(value.failure(f"refusing to use a symlinked experiment worktree root {runtime.display()}")) }
  if kind_of(runtime) == null { value.private_dir(runtime)? }
  if kind_of(runtime) != "dir" { return Err(value.failure(f"experiment worktree root is not a directory: {runtime.display()}")) }
  Ok(runtime)
}

proc is_under(target: Path, boundary: Path) -> Bool {
  target.display().starts_with(boundary.display() + "/")
}

## Remove exactly the worktrees the state records, refusing symlinks and paths outside the worktree root.
export proc cleanup_worktrees(root: Path, state: State, state_dir: Path) -> Result[State, Error] {
  let runtime = fp"{state_dir}/wt"
  let kind = kind_of(runtime)
  if kind == "symlink" { return Err(value.failure(f"refusing to clean a symlinked experiment worktree root {runtime.display()}")) }
  if kind != null and kind != "dir" { return Err(value.failure(f"experiment worktree root is not a directory: {runtime.display()}")) }
  if !state.worktrees.is_empty() and kind != "dir" {
    return Err(value.failure(f"experiment worktrees are recorded but their root is missing: {runtime.display()}"))
  }
  let boundary = if kind == "dir" { runtime.resolve()? } else { null }
  for recorded in state.worktrees {
    let target = Path(recorded)
    if target.parent().display() != runtime.display() {
      return Err(value.failure(f"refusing to remove an unowned experiment worktree {target.display()}"))
    }
    if kind_of(target) == "symlink" { return Err(value.failure(f"refusing to remove a symlinked experiment worktree {target.display()}")) }
    if kind_of(target) != null {
      let inside = match boundary {
        null => false
        else => is_under(target.resolve()?, boundary ?? runtime)
      }
      if !inside { return Err(value.failure(f"refusing to remove an experiment worktree outside {runtime.display()}")) }
    }
    let _ = git.text(root, ["worktree", "unlock", target.display()])
    let _ = git.text(root, ["worktree", "remove", "--force", target.display()])
    if kind_of(target) != null {
      let _ = target.remove()
    }
  }
  let _ = git.text(root, ["worktree", "prune"])?
  save_state(state_dir, {...state, worktrees: []})
}

## Record a worktree path before it is created, so a crash leaves it known.
export proc register_worktree(state: State, state_dir: Path, target: Path) -> Result[State, Error] {
  save_state(state_dir, {...state, worktrees: state.worktrees + [target.display()]})
}

proc update_ref(root: Path, reference: Str, revision: Str) -> Result[Unit, Error] {
  let _ = git.text(root, ["update-ref", "--stdin"], input: bytes.from_text(f"create {reference} {revision}\n"))?
  Ok()
}

## The definition's path as the state records it: repository-relative when inside, else absolute.
export proc stored_definition(root: Path, source: Path) -> Result[Str, Error] {
  let found = value.resolved(source)?
  let base = root.resolve()?.display()
  if found.display().starts_with(base + "/") { Ok(found.display().byte_slice(base.byte_len() + 1)) } else { Ok(found.display()) }
}

proc definition_file(root: Path, source: Path) -> Result[Str?, Error] {
  let found = value.resolved(source)?
  let base = root.resolve()?.display()
  if !found.display().starts_with(base + "/") { return Ok(null) }
  let relative = found.display().byte_slice(base.byte_len() + 1)
  if definition.contract_path(relative) { Ok(relative) } else { Ok(null) }
}

## Require the definition file to be committed at the revision and to equal that committed copy.
export proc ensure_definition_matches(root: Path, revision: Str, source: Path) -> Result[Unit, Error] {
  let relative = match definition_file(root, source)? {
    null => { return Ok() }
    else => definition_file(root, source)? ?? ""
  }
  if gitops.optional(root, ["rev-parse", "--verify", revision + ":" + relative]) == null {
    return Err(value.failure("experiment definition is not committed at the accepted revision; commit it and run experiment baseline --revision HEAD"))
  }
  if git.output(root, ["show", revision + ":" + relative])? != source.read_bytes()? {
    return Err(value.failure("the experiment definition differs from the accepted revision; commit it and run experiment baseline --revision HEAD"))
  }
  Ok()
}

## Create the experiment's state and accepted ref, or verify an existing pair, for a definition.
export proc initialize(root: Path, spec: definition.Definition, source: Path) -> Result[State, Error] {
  let state_dir = state_dir_of(root, spec)?
  value.private_dir(state_dir)?
  let ref_name = accepted_ref(spec.id)
  let head = git.commit_id(root, "HEAD")?
  var ref_value = gitops.optional(root, ["rev-parse", "--verify", ref_name])
  if kind_of(state_file(state_dir)) != null {
    let state = load_state(state_dir)?
    value.ensure(state.experiment == spec.id, "state directory belongs to another experiment")?
    if ref_value == null {
      value.ensure(gitops.optional(root, ["cat-file", "-e", state.accepted.revision + "^{commit}"]) != null,
                   f"accepted revision {state.accepted.revision} is missing")?
      update_ref(root, ref_name, state.accepted.revision)?
      ref_value = state.accepted.revision
    }
    value.ensure(ref_value == state.accepted.revision,
                 f"experiment state and accepted ref disagree; inspect {state_dir.display()} before continuing")?
    let _ = contract.at_revision(root, ref_value ?? "", spec)?
    return Ok(state)
  }
  var accepted_revision = head
  if ref_value == null {
    let _ = contract.at_revision(root, head, spec)?
    update_ref(root, ref_name, head)?
  } else {
    let _ = contract.at_revision(root, ref_value ?? "", spec)?
    accepted_revision = ref_value ?? ""
  }
  let frozen = contract.at_revision(root, accepted_revision, spec)?
  let created = value.now()
  let state = State(schema: definition.SCHEMA, experiment: spec.id, objective: spec.objective, definition: stored_definition(root, source)?,
                    contract_digest: frozen.digest, accepted: Accepted(revision: accepted_revision, ref: ref_name), created_at: created,
                    updated_at: created, next_attempt: next_attempt(root, spec.id)?, attempts: [], contract_changes: [], pending: null,
                    worktrees: [], leaked_pgids: [])
  value.write_json(state_file(state_dir), state)?
  Ok(state)
}
