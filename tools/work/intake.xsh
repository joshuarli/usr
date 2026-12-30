type Object = Map[Str, Any]
enum Mode { Fixture, Checkout }
enum Field: Str {
  Title = "title", Scope = "scope", Priority = "priority", Campaign = "campaign",
  Gates = "gate_ids", Dependencies = "depends_on", Decisions = "decision_ids", Capabilities = "capabilities",
  Problem = "problem", Recommendation = "recommendation", DoneWhen = "done_when",
}
enum CloseField: Str { Revision = "revision", Verified = "verified" }
enum Action: Str { Capture = "capture", Edit = "edit", Cancel = "cancel", Close = "close", Resume = "resume" }
enum TicketState: Str { Open = "open", Closed = "closed" }
enum Resolution: Str { Accepted = "accepted", Cancelled = "cancelled", Done = "done" }
enum ReasonCode: Str {
  CampaignMissing = "campaign-missing", CampaignScope = "campaign-scope", CampaignPaused = "campaign-paused",
  CampaignRetired = "campaign-retired", GateMissing = "gate-missing", GateScope = "gate-scope",
  DependencyMissing = "dependency-missing", DependencyUnavailable = "dependency-unavailable",
  DependencyUnaccepted = "dependency-unaccepted", OwnerDecision = "owner-decision",
  OwnerDecisionMissing = "owner-decision-missing", OwnerDecisionScope = "owner-decision-scope",
  OwnerAction = "owner-action", OwnerEvidence = "owner-evidence", OwnerHold = "owner-hold",
  CapabilityUnavailable = "capability-unavailable", EvidenceMissing = "evidence-missing",
  EvidenceStale = "evidence-stale", EvidenceAmbiguous = "evidence-ambiguous",
  EvidenceNotPassing = "evidence-not-passing", TicketClosed = "ticket-closed", Untriaged = "untriaged",
}
type ResultRef = {id: Str}
type ResultReason = {code: ReasonCode}
type ResultReadiness = {reasons: List[ResultReason]}
type ResultTicket = {ref: ResultRef, readiness: ResultReadiness}
type ResultSnapshot = {tickets: List[ResultTicket]}
error IntakeError = Conflict

proc validate(reader: Path, runtime: Path, directory: Path, repo: Str, revision: Str, decisions: Path?, id: Str, live: Bool, startable: Bool) {
  var extra = []
  if let path = decisions { extra = ["--decisions", path.display()] }
  let result = run.capture --text --timeout=30s XSH_PREPARED_CACHE=off $runtime $reader "--" snapshot-v2 --source $repo $revision $directory @extra
  fail f"reader rejected catalog: {result.stderr}" unless result.status.ok
  if live {
    let snapshot = json.decode(result.stdout)?.require(ResultSnapshot)?
    for ticket in snapshot.tickets {
      continue unless ticket.ref.id == id
      fail f"ticket is not ready: {[f"{item.code}" for item in ticket.readiness.reasons].join(", ")}" when startable and !ticket.readiness.reasons.is_empty()
      for reason in ticket.readiness.reasons {
        let code = reason.code
        let unresolved: List[ReasonCode] = [.CampaignMissing, .CampaignScope, .GateMissing, .GateScope, .DependencyMissing, .DependencyUnavailable, .OwnerDecisionMissing, .OwnerDecisionScope]
        fail f"unresolved reference: {code}" when code in unresolved or (code == .OwnerDecision and decisions == null)
      }
    }
  }
}

proc check_git(root: Path, repo: Str, revision: Str) {
  let top = run.text git -C $root rev-parse --show-toplevel
  fail "checkout root mismatch" unless top.trim() == root.display()
  let head = run.text git -C $root rev-parse HEAD
  return Err(IntakeError.Conflict("stale HEAD")) unless head.trim() == revision
  let origin = run.text git -C $root remote get-url origin
  let url = origin.trim()
  fail "origin mismatch" unless url in [f"https://github.com/{repo}", f"https://github.com/{repo}.git", f"git@github.com:{repo}", f"git@github.com:{repo}.git", f"ssh://git@github.com/{repo}.git", f"ssh://git@github.com/{repo}"]
  let dirty = run.text git -C $root status --porcelain --untracked-files=all -- work/tickets work/decisions
  return Err(IntakeError.Conflict("dirty work inputs")) unless dirty.is_empty()
  let ignored = run.text git -C $root ls-files --others --ignored --exclude-standard -- work/tickets work/decisions
  return Err(IntakeError.Conflict("ignored work inputs")) unless ignored.is_empty()
}

## Require a commit already in this history that changed the ticket's scope. Ticket records don't count as the work.
proc check_completion(root: Path, revision: Str, completed: Str, scope: List[Str]) {
  fail "completion needs a full commit ID" unless rx"^[0-9a-f]{40}$".matches(completed)
  fail "completion needs a scoped ticket" when scope.is_empty()
  let ancestor = run.capture --text git --no-replace-objects -C $root merge-base --is-ancestor $completed $revision
  fail "completion commit is not in this history" unless ancestor.status.ok
  let changed = run.text git --no-replace-objects --literal-pathspecs -C $root show --format= --name-only --diff-merges=first-parent $completed -- @scope
  fail "completion commit does not change the ticket scope" when [name for name in changed.lines() if name != "" and !name.starts_with("work/tickets/")].is_empty()
}

proc run_intake() {
  let mode: Mode = match args.len() {
    7 => Fixture,
    8 => match args[0] { "git" => Checkout, else => { fail "unknown intake mode" } },
    else => { fail "usage: intake [git] ACTION DIR REPO REVISION ID EXPECTED JSON" },
  }
  let live = mode == .Checkout
  let input = if live { args[1..] } else { args }
  let action: Action = match input[0] {
    "capture" => Capture,
    "edit" | "triage" => Edit,
    "cancel" => Cancel,
    "close" => Close,
    "resume" => Resume,
    else => { fail "unknown action" },
  }
  let supplied = fp"{input[1]}"
  let root = supplied.resolve()?
  fail "root must be an absolute path without symlinks" when live and supplied.display() != root.display()
  let directory = if live { root / "work/tickets" } else { root }
  let repo = input[2]
  let revision = input[3]
  var id = input[4]
  let expected = input[5]
  if action == .Capture and rx"^[A-Za-z][A-Za-z0-9_]*$".matches(id) {
    let nonce = random.bytes(12)?
    id += "-1"
    for index in range(12) {
      let byte = (nonce.byte_at(index) ?? 0) + 1000
      id += f"{byte}"[1..4]
    }
  }
  fail "invalid ticket ID" unless rx"^[A-Za-z][A-Za-z0-9_-]*-[0-9]+$".matches(id)
  let patch = json.decode(input[6])?.require(Object)?
  let keys: Any = patch.keys()
  var fields: List[Field] = []
  if action == .Close {
    fail "close requires a Git checkout" unless live
    let supplied_fields = keys.require(List[CloseField])?
    fail "close requires revision and verified" unless Revision in supplied_fields and Verified in supplied_fields
  } else {
    fields = keys.require(List[Field])?
  }
  if mode == .Fixture {
    fail "unsupported field" unless [field for field in fields if field != .Title and field != .Scope].is_empty()
  }
  fail "unexpected patch" when (action == .Cancel or action == .Resume) and !patch.is_empty()
  let lock_path = if live {
    let git_dir = (run.text git -C $root rev-parse --absolute-git-dir).trim()
    fp"{git_dir}/work-intake.lock"
  } else {
    fp"{directory}.intake.lock"
  }
  let lock = fs.lock(lock_path)?
  if live {
    check_git(root, repo, revision)
    for path in [root / "work", directory] {
      if action == .Capture and fs.stat(path, follow_symlinks: false) is Err(is NotFound) {
        path.mkdir()
      }
      fail "ticket directory contains symlinks" unless path.resolve()? == path
    }
    let ignored = run.capture --text git -C $root check-ignore -q -- "work/tickets/${id}.json"
    fail "ignored ticket path or unreadable ignore rules" unless ignored.status.exit_code()? == 1
  }
  let runtime = fp"{e"WORK_XSH"?}"
  fail "WORK_XSH must be absolute" unless runtime.starts_with(p"/")
  let reader = process.script_path()?.parent() / "work.xsh"
  let file = fp"{directory}/{id}.json"
  let staged = fs.tempdir()?
  let target = staged.host_path()?
  var count = 0
  for entry in fs.children(directory, ordered: true)? {
    fail "catalog contains non-file" unless entry.kind == "file" and entry.name.ends_with(".json")
    count += 1
    fail "catalog exceeds reader limits" when count > 1024 or entry.size > 65536
    entry.path.copy(to: fp"{target}/{entry.name}")
  }
  if action == .Capture {
    fail "capture requires absent fingerprint" unless expected == "-"
    fail "ticket already exists" unless fs.stat(file, follow_symlinks: false) is Err(is NotFound)
    fail "capture requires a title" unless Title in fields
    var record: Object = {kind: "ticket", version: 2, ref: {repo, id}, title: patch.get("title")?, state: "open"}
    for item in patch { record = record.set(item.key, item.value) }
    fp"{target}/{id}.json".write(json.encode(record)?)
  } else {
    let old = file.read_bytes()?
    return Err(IntakeError.Conflict("stale fingerprint")) unless old.sha256().hex() == expected
    let record = json.decode(old as Str)?.require(Object)?
    if Decisions in fields {
      let existing = if let Ok(value) = record.get("decision_ids") { value.require(List[Str])? } else { [] }
      let replacement = patch.get("decision_ids")?.require(List[Str])?
      fail "cannot remove owner blockers" unless [blocker for blocker in existing if blocker not in replacement].is_empty()
    }
    if Gates in fields {
      let existing = if let Ok(value) = record.get("gate_ids") { value.require(List[Str])? } else { [] }
      let replacement = patch.get("gate_ids")?.require(List[Str])?
      fail "cannot remove required gates" unless [gate for gate in existing if gate not in replacement].is_empty()
    }
    let reference = record.get("ref")?.require(Object)?
    fail "ticket identity mismatch" unless reference.get("repo")?.require(Str)? == repo and reference.get("id")?.require(Str)? == id
    let version = record.get("version")?.require(Int)?
    fail "unsupported ticket" unless record.get("kind")? is "ticket" and (version == 2 or (live and version == 1))
    if version == 1 {
      fail "full tickets cannot carry decision_ids" when Decisions in fields
      fail "cannot modify an acceptance" unless record.get("acceptance")? is null
    }
    let state = record.get("state")?.require(TicketState)?
    var updated = record
    if action == .Edit {
      fail "only open tickets can be edited" unless state == .Open
      fail "empty edit" when patch.is_empty()
      for item in patch { updated = updated.set(item.key, item.value) }
    } else if action == .Cancel {
      fail "only open tickets can be cancelled" unless state == .Open
      updated = updated.set("state", "closed").set("resolution", "cancelled")
    } else if action == .Close {
      fail "only open compact tickets can be closed as done" unless state == .Open and version == 2
      let scope = if let Ok(value) = record.get("scope") { value.require(List[Str])? } else { [] }
      check_completion(root, revision, patch.get("revision")?.require(Str)?, scope)
      # Judge readiness before closing: a closed ticket no longer reports a paused campaign.
      let held = root / "work/decisions"
      validate(reader, runtime, target, repo, revision, if held.exists() { held } else { null }, id, live, true)
      updated = updated.set("state", "closed").set("resolution", Done).set("completion", patch)
    } else {
      let resolution: Resolution? = if let Ok(value) = record.get("resolution") { value.require()? } else { null }
      fail "only cancelled or done tickets can resume" unless state == .Closed and (resolution == .Cancelled or resolution == .Done)
      updated = updated.set("state", "open").remove("completion")
      updated = if version == 1 { updated.set("resolution", null) } else { updated.remove("resolution") }
    }
    fp"{target}/{id}.json".write(json.encode(updated)?)
  }
  if live {
    let candidate = json.decode(fp"{target}/{id}.json".read_text()?)?.require(Object)?
    if ![key for key in ["campaign", "gate_ids", "depends_on"] if key in candidate].is_empty() {
      fail "references require scope" unless "scope" in candidate and !candidate.get("scope")?.require(List[Str])?.is_empty()
    }
  }
  let decision_path = root / "work/decisions"
  if live and fs.stat(decision_path, follow_symlinks: false) is Ok(_) {
    fail "decision directory contains symlinks" unless decision_path.resolve()? == decision_path
  }
  let decisions: Path? = if live and decision_path.exists() { decision_path } else { null }
  if live and decisions == null {
    let candidate = json.decode(fp"{target}/{id}.json".read_text()?)?.require(Object)?
    if let Ok(value) = candidate.get("decision_ids") {
      fail "decision directory is missing" unless value.require(List[Str])?.is_empty()
    }
  }
  validate(reader, runtime, target, repo, revision, decisions, id, live, false)
  let bytes = fp"{target}/{id}.json".read_bytes()?
  if live { check_git(root, repo, revision) }
  if action == .Capture {
    let sibling = fs.tempdir_in(directory)?
    sibling.write_atomic(p"ticket", bytes)
    fs.rename_noreplace(sibling.host_path()? / "ticket", file)
  } else {
    return Err(IntakeError.Conflict("stale fingerprint")) unless file.read_bytes()?.sha256().hex() == expected
    file.write_atomic(bytes)
  }
  fs.fsync(directory)
  fs.unlock(lock)
  print ${json.encode({id, fingerprint: bytes.sha256().hex()})?}
  Ok()
}

match run_intake() {
  Ok(_) => exit 0
  Err(failure) => { eprint f"intake: {failure.message}"; exit if failure is IntakeError.Conflict { 3 } else { 1 } }
}
