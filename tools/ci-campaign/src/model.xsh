##! The campaign record: its closed sets, typed records, validation and atomic storage.

use clock
use errors
use jv
use pyjson

## The side of a run.
export enum Side: Str { Baseline = "baseline", Candidate = "candidate" }

## The phase a run or decision belongs to.
export enum Phase: Str { Screening = "screening", Confirmation = "confirmation" }

## What the recorded run's evidence shows.
export enum RunState: Str { RunPending = "pending", RunComplete = "complete", RunFailed = "failed", RunIneligible = "ineligible" }

## Where an attempt stands.
export enum AttemptStatus: Str {
  Proposed = "proposed",
  Measured = "measured",
  Confirming = "confirming",
  Selected = "selected",
  Accepted = "accepted",
  NotSelected = "not-selected",
  RejectedStale = "rejected-stale",
  AttemptInvalid = "invalid",
}

## Whether the candidate descends from its base.
export enum LineageStatus: Str { Verified = "verified", Unverified = "unverified", LineageRejected = "rejected" }

## The verdict of a decision.
export enum DecisionResult: Str {
  Better = "better",
  Worse = "worse",
  Equivalent = "equivalent",
  Inconclusive = "inconclusive",
  DecisionInvalid = "invalid",
}

## How a metric is compared.
export enum MetricKind: Str { WallTime = "wall_time", Exact = "exact" }

## Which direction improves a metric.
export enum Direction: Str { Minimize = "min", Maximize = "max" }

## Where a composition stands.
export enum CombinationStatus: Str { CombinationProposed = "proposed", CombinationSelected = "selected", CombinationRejected = "rejected" }

## The record schema this tool reads and writes.
export const SCHEMA = 2

## The revision an experiment starts from.
export type RevisionRef = {revision: Str}
## The planned and spent provider runs.
export type Budget = {runs: Int, spent_runs: Int}
## A previous position of a branch.
export type HistoryEntry = {base: Str, head: Str}
## The pull request metadata of a branch; absent members are null.
export type PullRequest = {
  repo: Str?,
  number: Int?,
  parent: Str?,
  merge_revision: Str?,
  stack_trunk: Str?,
  stack_registered: Bool?,
  native_chain: Bool?,
}
## A branch composition.
export type BranchRecord = {base: Str, head: Str, frozen: Bool, history: List[HistoryEntry], pull_request: PullRequest?}
## The accepted revision of an experiment.
export type AcceptedState = {revision: Str, branch: Str?, pr: Int?}
## One recorded provider run; its evidence stays as the collector wrote it.
export type RunRecord = {
  run_id: Str,
  side: Side,
  phase: Phase,
  state: RunState,
  observation: Str,
  evidence: Map[Any],
  recorded_at: Str,
  branch: Str?,
  conclusion: Str?,
  refreshed_at: Str?,
}
## A registered confirmation plan.
export type ConfirmationRecord = {policy_digest: Str, metric: Str, kind: MetricKind, registered_at: Str, samples_per_side: Int}
## The verified or unverified ancestry of an attempt.
export type LineageRecord = {status: LineageStatus, base: Str, candidate: Str, repo: Str?, detail: Str?}
## A stored decision.
export type DecisionRecord = {
  plan: Phase,
  result: DecisionResult,
  decided_at: Str,
  metric: Str?,
  kind: MetricKind?,
  detail: Map[Any]?,
  problems: List[Str]?,
  unrecorded_descriptors: List[Str]?,
  evidence_digest: Str?,
  policy_digest: Str?,
  accepted_after: Str?,
}
## One attempt at an experiment.
export type AttemptRecord = {
  attempt: Int,
  hypothesis: Str,
  base_revision: Str,
  candidate_revision: Str,
  status: AttemptStatus,
  lineage: LineageRecord,
  runs: List[RunRecord],
  created_at: Str,
  candidate_patch: Str?,
  treatments: List[Str],
  reason: Str?,
  decision: DecisionRecord?,
  confirmation: ConfirmationRecord?,
}
## A required gate pinned by an experiment contract.
export type GatePolicyEntry = {context: Str, app: Str?}
## One experiment family.
export type ExperimentRecord = {
  id: Str,
  hypothesis: Str,
  mechanism: Str,
  scenario: Str,
  budget: Budget,
  owned_paths: List[Str],
  shared_resources: List[Str],
  depends_on: List[Str],
  competes_with: List[Str],
  baseline: RevisionRef,
  accepted: AcceptedState,
  attempts: List[AttemptRecord],
  branches: Map[BranchRecord],
  disposition: Str,
  contract_digest: Str?,
  owner: Str?,
  stack: Map[Any]?,
  gate_policy: List[GatePolicyEntry]?,
}
## An experiment's accepted revision as a combination source.
export type SourceContribution = {experiment: Str, accepted_revision: Str, contained: Bool?}
## The confirmation that measured a composition.
export type ConfirmedBy = {experiment: Str, attempt: Int}
## A composition of accepted changes.
export type CombinationRecord = {
  into: Str,
  composition_of: List[SourceContribution],
  base: Str,
  candidate_revision: Str,
  status: CombinationStatus,
  needs_remeasure: Bool,
  created_at: Str,
  branch: Str?,
  reason: Str?,
  resolved_at: Str?,
  confirmed_by: ConfirmedBy?,
}
## The campaign record file.
export type CampaignRecord = {
  schema: Int,
  campaign: Str,
  objective: Str,
  created_at: Str,
  updated_at: Str,
  experiments: Map[ExperimentRecord],
  combinations: List[CombinationRecord],
}

## The text a side is stored as.
export pure side_text(side: Side) -> Str {
  match side {
    Baseline => "baseline"
    Candidate => "candidate"
  }
}

## The text a phase is stored as.
export pure phase_text(phase: Phase) -> Str {
  match phase {
    Screening => "screening"
    Confirmation => "confirmation"
  }
}

## The text a run state is stored as.
export pure run_state_text(state: RunState) -> Str {
  match state {
    RunPending => "pending"
    RunComplete => "complete"
    RunFailed => "failed"
    RunIneligible => "ineligible"
  }
}

## The text an attempt status is stored as.
export pure status_text(status: AttemptStatus) -> Str {
  match status {
    Proposed => "proposed"
    Measured => "measured"
    Confirming => "confirming"
    Selected => "selected"
    Accepted => "accepted"
    NotSelected => "not-selected"
    RejectedStale => "rejected-stale"
    AttemptInvalid => "invalid"
  }
}

## The text a lineage status is stored as.
export pure lineage_text(status: LineageStatus) -> Str {
  match status {
    Verified => "verified"
    Unverified => "unverified"
    LineageRejected => "rejected"
  }
}

## The text a decision result is stored as.
export pure result_text(result: DecisionResult) -> Str {
  match result {
    Better => "better"
    Worse => "worse"
    Equivalent => "equivalent"
    Inconclusive => "inconclusive"
    DecisionInvalid => "invalid"
  }
}

## The text a metric kind is stored as.
export pure kind_text(kind: MetricKind) -> Str {
  match kind {
    WallTime => "wall_time"
    Exact => "exact"
  }
}

## The text a combination status is stored as.
export pure combination_text(status: CombinationStatus) -> Str {
  match status {
    CombinationProposed => "proposed"
    CombinationSelected => "selected"
    CombinationRejected => "rejected"
  }
}

## Whether a status ends the attempt for good: a final decision or an ineligible attempt.
export pure is_closed(status: AttemptStatus) -> Bool {
  match status {
    Accepted => true
    NotSelected => true
    RejectedStale => true
    AttemptInvalid => true
    else => false
  }
}

## Whether a status is a settled decision.
export pure is_final(status: AttemptStatus) -> Bool {
  status == .Accepted or status == .NotSelected
}

## Whether a status can never be decided.
export pure is_ineligible(status: AttemptStatus) -> Bool {
  status == .RejectedStale or status == .AttemptInvalid
}

## Whether an attempt in this status accepts runs.
export pure is_recordable(status: AttemptStatus) -> Bool {
  status == .Proposed or status == .Measured or status == .Confirming
}

## Whether an attempt in this status can still be screened.
export pure is_screenable(status: AttemptStatus) -> Bool {
  status == .Proposed or status == .Measured
}

proc choose_side(value: Any, what: Str) -> Result[Side, Error] {
  let text = jv.as_str(value, what)?
  let boxed: Any = text
  match boxed.require(Side) {
    Ok(side) => Ok(side)
    Err(_) => Err(jv.invalid(what + " must be one of baseline, candidate, got " + text))
  }
}

proc choose_phase(value: Any, what: Str) -> Result[Phase, Error] {
  let text = jv.as_str(value, what)?
  let boxed: Any = text
  match boxed.require(Phase) {
    Ok(phase) => Ok(phase)
    Err(_) => Err(jv.invalid(what + " must be one of screening, confirmation, got " + text))
  }
}

proc choose_run_state(value: Any, what: Str) -> Result[RunState, Error] {
  let text = jv.as_str(value, what)?
  let boxed: Any = text
  match boxed.require(RunState) {
    Ok(state) => Ok(state)
    Err(_) => Err(jv.invalid(what + " must be one of pending, complete, failed, ineligible, got " + text))
  }
}

proc choose_status(value: Any, what: Str) -> Result[AttemptStatus, Error] {
  let text = jv.as_str(value, what)?
  let boxed: Any = text
  match boxed.require(AttemptStatus) {
    Ok(status) => Ok(status)
    Err(_) => Err(jv.invalid(what + " must be one of proposed, measured, confirming, selected, accepted, not-selected, rejected-stale, invalid, got " + text))
  }
}

proc choose_lineage(value: Any, what: Str) -> Result[LineageStatus, Error] {
  let text = jv.as_str(value, what)?
  let boxed: Any = text
  match boxed.require(LineageStatus) {
    Ok(status) => Ok(status)
    Err(_) => Err(jv.invalid(what + " must be one of verified, unverified, rejected, got " + text))
  }
}

proc choose_result(value: Any, what: Str) -> Result[DecisionResult, Error] {
  let text = jv.as_str(value, what)?
  let boxed: Any = text
  match boxed.require(DecisionResult) {
    Ok(result) => Ok(result)
    Err(_) => Err(jv.invalid(what + " must be one of better, worse, equivalent, inconclusive, invalid, got " + text))
  }
}

proc choose_kind(value: Any, what: Str) -> Result[MetricKind, Error] {
  let text = jv.as_str(value, what)?
  let boxed: Any = text
  match boxed.require(MetricKind) {
    Ok(kind) => Ok(kind)
    Err(_) => Err(jv.invalid(what + " must be one of wall_time, exact, got " + text))
  }
}

proc choose_combination(value: Any, what: Str) -> Result[CombinationStatus, Error] {
  let text = jv.as_str(value, what)?
  let boxed: Any = text
  match boxed.require(CombinationStatus) {
    Ok(status) => Ok(status)
    Err(_) => Err(jv.invalid(what + " must be one of proposed, selected, rejected, got " + text))
  }
}

proc opt_str(owner: Map[Any], key: Str, what: Str) -> Result[Str?, Error] {
  let value = jv.member(owner, key)
  if value == null {
    return Ok(null)
  }
  let text = jv.as_str(value, what)?
  Ok(text)
}

proc opt_int(owner: Map[Any], key: Str, what: Str) -> Result[Int?, Error] {
  let value = jv.member(owner, key)
  if value == null {
    return Ok(null)
  }
  let whole = jv.as_int(value, what)?
  Ok(whole)
}

proc opt_bool(owner: Map[Any], key: Str, what: Str) -> Result[Bool?, Error] {
  let value = jv.member(owner, key)
  if value == null {
    return Ok(null)
  }
  let flag = jv.as_bool(value, what)?
  Ok(flag)
}

proc check_budget(value: Any) -> Result[Budget, Error] {
  let owner = jv.as_object(value, "budget")?
  Ok(Budget(
    runs: jv.as_int(jv.member(owner, "runs"), "budget.runs")?,
    spent_runs: jv.as_int(jv.member(owner, "spent_runs"), "budget.spent_runs")?,
  ))
}

proc check_run(value: Any) -> Result[RunRecord, Error] {
  let owner = jv.as_object(value, "run")?
  Ok(RunRecord(
    run_id: jv.as_str(jv.member(owner, "run_id"), "run.run_id")?,
    side: choose_side(jv.member(owner, "side"), "run.side")?,
    phase: choose_phase(jv.member(owner, "phase"), "run.phase")?,
    state: choose_run_state(jv.member(owner, "state"), "run.state")?,
    observation: jv.as_str(jv.member(owner, "observation"), "run.observation")?,
    evidence: jv.as_object(jv.member(owner, "evidence"), "run.evidence")?,
    recorded_at: jv.as_str(jv.member(owner, "recorded_at"), "run.recorded_at")?,
    branch: opt_str(owner, "branch", "run.branch")?,
    conclusion: opt_str(owner, "conclusion", "run.conclusion")?,
    refreshed_at: opt_str(owner, "refreshed_at", "run.refreshed_at")?,
  ))
}

proc check_decision(value: Any) -> Result[DecisionRecord, Error] {
  let owner = jv.as_object(value, "decision")?
  var detail: Map[Any]? = null
  let raw_detail = jv.member(owner, "detail")
  if raw_detail != null {
    detail = jv.as_object(raw_detail, "decision.detail")?
  }
  var problems: List[Str]? = null
  let raw_problems = jv.member(owner, "problems")
  if raw_problems != null {
    problems = jv.as_str_list(raw_problems, "decision.problems")?
  }
  var unrecorded: List[Str]? = null
  let raw_unrecorded = jv.member(owner, "unrecorded_descriptors")
  if raw_unrecorded != null {
    unrecorded = jv.as_str_list(raw_unrecorded, "decision.unrecorded_descriptors")?
  }
  var kind: MetricKind? = null
  let raw_kind = jv.member(owner, "kind")
  if raw_kind != null {
    kind = choose_kind(raw_kind, "decision.kind")?
  }
  Ok(DecisionRecord(
    plan: choose_phase(jv.member(owner, "plan"), "decision.plan")?,
    result: choose_result(jv.member(owner, "result"), "decision.result")?,
    decided_at: jv.as_str(jv.member(owner, "decided_at"), "decision.decided_at")?,
    metric: opt_str(owner, "metric", "decision.metric")?,
    kind: kind,
    detail: detail,
    problems: problems,
    unrecorded_descriptors: unrecorded,
    evidence_digest: opt_str(owner, "evidence_digest", "decision.evidence_digest")?,
    policy_digest: opt_str(owner, "policy_digest", "decision.policy_digest")?,
    accepted_after: opt_str(owner, "accepted_after", "decision.accepted_after")?,
  ))
}

proc check_confirmation(value: Any) -> Result[ConfirmationRecord, Error] {
  let owner = jv.as_object(value, "confirmation")?
  Ok(ConfirmationRecord(
    policy_digest: jv.as_str(jv.member(owner, "policy_digest"), "confirmation.policy_digest")?,
    metric: jv.as_str(jv.member(owner, "metric"), "confirmation.metric")?,
    kind: choose_kind(jv.member(owner, "kind"), "confirmation.kind")?,
    registered_at: jv.as_str(jv.member(owner, "registered_at"), "confirmation.registered_at")?,
    samples_per_side: jv.as_int(jv.member(owner, "samples_per_side"), "confirmation.samples_per_side")?,
  ))
}

proc check_lineage_record(value: Any) -> Result[LineageRecord, Error] {
  let owner = jv.as_object(value, "lineage")?
  Ok(LineageRecord(
    status: choose_lineage(jv.member(owner, "status"), "lineage.status")?,
    base: jv.as_str(jv.member(owner, "base"), "lineage.base")?,
    candidate: jv.as_str(jv.member(owner, "candidate"), "lineage.candidate")?,
    repo: jv.opt_str_field(owner, "repo"),
    detail: jv.opt_str_field(owner, "detail"),
  ))
}

proc check_attempt(value: Any) -> Result[AttemptRecord, Error] {
  let owner = jv.as_object(value, "attempt")?
  var runs: List[RunRecord] = []
  for item in jv.as_list(jv.member(owner, "runs"), "attempt.runs")? {
    runs += [check_run(item)?]
  }
  var treatments: List[Str] = []
  let raw_treatments = jv.member(owner, "treatments")
  if raw_treatments != null {
    treatments = jv.as_str_list(raw_treatments, "attempt.treatments")?
  }
  var decision: DecisionRecord? = null
  let raw_decision = jv.member(owner, "decision")
  if raw_decision != null {
    decision = check_decision(raw_decision)?
  }
  var confirmation: ConfirmationRecord? = null
  let raw_confirmation = jv.member(owner, "confirmation")
  if raw_confirmation != null {
    confirmation = check_confirmation(raw_confirmation)?
  }
  Ok(AttemptRecord(
    attempt: jv.as_int(jv.member(owner, "attempt"), "attempt.attempt")?,
    hypothesis: jv.as_str(jv.member(owner, "hypothesis"), "attempt.hypothesis")?,
    base_revision: jv.as_str(jv.member(owner, "base_revision"), "attempt.base_revision")?,
    candidate_revision: jv.as_str(jv.member(owner, "candidate_revision"), "attempt.candidate_revision")?,
    status: choose_status(jv.member(owner, "status"), "attempt.status")?,
    lineage: check_lineage_record(jv.member(owner, "lineage"))?,
    runs: runs,
    created_at: jv.as_str(jv.member(owner, "created_at"), "attempt.created_at")?,
    candidate_patch: opt_str(owner, "candidate_patch", "attempt.candidate_patch")?,
    treatments: treatments,
    reason: opt_str(owner, "reason", "attempt.reason")?,
    decision: decision,
    confirmation: confirmation,
  ))
}

proc check_history(value: Any) -> Result[HistoryEntry, Error] {
  let owner = jv.as_object(value, "branch history entry")?
  Ok(HistoryEntry(
    base: jv.as_str(jv.member(owner, "base"), "history.base")?,
    head: jv.as_str(jv.member(owner, "head"), "history.head")?,
  ))
}

proc check_pull_request(value: Any) -> Result[PullRequest, Error] {
  let owner = jv.as_object(value, "branch pull request")?
  Ok(PullRequest(
    repo: opt_str(owner, "repo", "pull_request.repo")?,
    number: opt_int(owner, "number", "pull_request.number")?,
    parent: opt_str(owner, "parent", "pull_request.parent")?,
    merge_revision: opt_str(owner, "merge_revision", "pull_request.merge_revision")?,
    stack_trunk: opt_str(owner, "stack_trunk", "pull_request.stack_trunk")?,
    stack_registered: opt_bool(owner, "stack_registered", "pull_request.stack_registered")?,
    native_chain: opt_bool(owner, "native_chain", "pull_request.native_chain")?,
  ))
}

proc check_branch(value: Any) -> Result[BranchRecord, Error] {
  let owner = jv.as_object(value, "branch")?
  var history: List[HistoryEntry] = []
  for item in jv.as_list(jv.member(owner, "history"), "branch.history")? {
    history += [check_history(item)?]
  }
  var pull: PullRequest? = null
  let raw_pull = jv.member(owner, "pull_request")
  if raw_pull != null {
    pull = check_pull_request(raw_pull)?
  }
  Ok(BranchRecord(
    base: jv.as_str(jv.member(owner, "base"), "branch.base")?,
    head: jv.as_str(jv.member(owner, "head"), "branch.head")?,
    frozen: jv.as_bool(jv.member(owner, "frozen"), "branch.frozen")?,
    history: history,
    pull_request: pull,
  ))
}

proc check_accepted(value: Any) -> Result[AcceptedState, Error] {
  let owner = jv.as_object(value, "accepted revision")?
  Ok(AcceptedState(
    revision: jv.as_str(jv.member(owner, "revision"), "accepted.revision")?,
    branch: opt_str(owner, "branch", "accepted.branch")?,
    pr: opt_int(owner, "pr", "accepted.pr")?,
  ))
}

proc check_experiment(name: Str, value: Any) -> Result[ExperimentRecord, Error] {
  let owner = jv.as_object(value, "experiment " + name)?
  var attempts: List[AttemptRecord] = []
  for item in jv.as_list(jv.member(owner, "attempts"), "experiment.attempts")? {
    attempts += [check_attempt(item)?]
  }
  var branches: Map[BranchRecord] = {}
  let raw_branches = jv.as_object(jv.member(owner, "branches"), "experiment.branches")?
  for {key: branch_name, value: item} in raw_branches {
    branches[branch_name] = check_branch(item)?
  }
  let baseline = jv.as_object(jv.member(owner, "baseline"), "experiment.baseline")?
  var stack: Map[Any]? = null
  let raw_stack = jv.member(owner, "stack")
  if raw_stack != null {
    stack = jv.as_object(raw_stack, "experiment.stack")?
  }
  var policy: List[GatePolicyEntry]? = null
  let raw_policy = jv.member(owner, "gate_policy")
  if raw_policy != null {
    var entries: List[GatePolicyEntry] = []
    for item in jv.as_list(raw_policy, "experiment.gate_policy")? {
      let gate = jv.as_object(item, "experiment.gate_policy entry")?
      entries += [GatePolicyEntry(
        context: jv.as_str(jv.member(gate, "context"), "experiment.gate_policy.context")?,
        app: opt_str(gate, "app", "experiment.gate_policy.app")?,
      )]
    }
    policy = entries
  }
  Ok(ExperimentRecord(
    id: jv.as_str(jv.member(owner, "id"), "experiment.id")?,
    hypothesis: jv.as_str(jv.member(owner, "hypothesis"), "experiment.hypothesis")?,
    mechanism: jv.as_str(jv.member(owner, "mechanism"), "experiment.mechanism")?,
    scenario: jv.as_str(jv.member(owner, "scenario"), "experiment.scenario")?,
    budget: check_budget(jv.member(owner, "budget"))?,
    owned_paths: jv.as_str_list(jv.member(owner, "owned_paths"), "experiment.owned_paths")?,
    shared_resources: jv.as_str_list(jv.member(owner, "shared_resources"), "experiment.shared_resources")?,
    depends_on: jv.as_str_list(jv.member(owner, "depends_on"), "experiment.depends_on")?,
    competes_with: jv.as_str_list(jv.member(owner, "competes_with"), "experiment.competes_with")?,
    baseline: RevisionRef(revision: jv.as_str(jv.member(baseline, "revision"), "experiment.baseline.revision")?),
    accepted: check_accepted(jv.member(owner, "accepted"))?,
    attempts: attempts,
    branches: branches,
    disposition: jv.as_str(jv.member(owner, "disposition"), "experiment.disposition")?,
    contract_digest: opt_str(owner, "contract_digest", "experiment.contract_digest")?,
    owner: opt_str(owner, "owner", "experiment.owner")?,
    stack: stack,
    gate_policy: policy,
  ))
}

proc check_combination(value: Any) -> Result[CombinationRecord, Error] {
  let owner = jv.as_object(value, "combination")?
  var sources: List[SourceContribution] = []
  for item in jv.as_list(jv.member(owner, "composition_of"), "combination.composition_of")? {
    let source = jv.as_object(item, "combination source")?
    sources += [SourceContribution(
      experiment: jv.as_str(jv.member(source, "experiment"), "combination source.experiment")?,
      accepted_revision: jv.as_str(jv.member(source, "accepted_revision"), "combination source.accepted_revision")?,
      contained: opt_bool(source, "contained", "combination source.contained")?,
    )]
  }
  var confirmed: ConfirmedBy? = null
  let raw_confirmed = jv.member(owner, "confirmed_by")
  if raw_confirmed != null {
    let confirmed_owner = jv.as_object(raw_confirmed, "combination.confirmed_by")?
    confirmed = ConfirmedBy(
      experiment: jv.as_str(jv.member(confirmed_owner, "experiment"), "confirmed_by.experiment")?,
      attempt: jv.as_int(jv.member(confirmed_owner, "attempt"), "confirmed_by.attempt")?,
    )
  }
  Ok(CombinationRecord(
    into: jv.as_str(jv.member(owner, "into"), "combination.into")?,
    composition_of: sources,
    base: jv.as_str(jv.member(owner, "base"), "combination.base")?,
    candidate_revision: jv.as_str(jv.member(owner, "candidate_revision"), "combination.candidate_revision")?,
    status: choose_combination(jv.member(owner, "status"), "combination.status")?,
    needs_remeasure: jv.as_bool(jv.member(owner, "needs_remeasure"), "combination.needs_remeasure")?,
    created_at: jv.as_str(jv.member(owner, "created_at"), "combination.created_at")?,
    branch: opt_str(owner, "branch", "combination.branch")?,
    reason: opt_str(owner, "reason", "combination.reason")?,
    resolved_at: opt_str(owner, "resolved_at", "combination.resolved_at")?,
    confirmed_by: confirmed,
  ))
}

## The JSON document at a path, with Python's numbers.
export proc load_json(target: Path) -> Result[Any, Error] {
  let shown = target.display()
  if !(target.exists() ?? false) {
    return Err(jv.invalid("missing file: " + shown))
  }
  let text = match target.read_text() {
    Ok(content) => content
    Err(_) => { return Err(jv.invalid("invalid JSON in " + shown + ": file is not UTF-8 text")) }
  }
  match pyjson.parse(text) {
    Ok(value) => Ok(value)
    Err(error) => Err(jv.invalid("invalid JSON in " + shown + ": " + error.message))
  }
}

## Replace a file with a document, as one atomic durable write; a symbolic link is never replaced.
export proc write_json(target: Path, value: Any) -> Result[Unit, Error] {
  if target.is_symlink() ?? false {
    return Err(jv.invalid("refusing to replace symlink: " + target.display()))
  }
  let parent = target.parent()
  parent.mkdir(parents: true)?
  let text = pyjson.dumps_indent(value)? + "\n"
  target.write_atomic(text)?
  fs.sync_path(target)?
  fs.sync_path(parent)?
  Ok()
}

## Convert a typed value to a document that keeps float and integer apart.
export proc to_any(value: Any) -> Result[Any, Error] {
  pyjson.parse(json.encode(value)?)
}

## Check a document is a campaign record.
export proc check_record(value: Any, target: Path) -> Result[CampaignRecord, Error] {
  let shown = target.display()
  let top = jv.as_object(value, "record " + shown)?
  let schema = jv.member(top, "schema")
  if jv.strict_int(schema) == 1 {
    return Err(jv.invalid("record " + shown + " uses schema 1, which predates receipt-derived observation identity; start a new record with init"))
  }
  if jv.strict_int(schema) != SCHEMA {
    return Err(jv.invalid("not a ci-campaign record: " + shown))
  }
  var experiments: Map[ExperimentRecord] = {}
  let raw_experiments = jv.as_object(jv.member(top, "experiments"), "record experiments")?
  for {key: name, value: item} in raw_experiments {
    experiments[name] = check_experiment(name, item)?
  }
  var combinations: List[CombinationRecord] = []
  for item in jv.as_list(jv.member(top, "combinations"), "record combinations")? {
    combinations += [check_combination(item)?]
  }
  Ok(CampaignRecord(
    schema: SCHEMA,
    campaign: jv.as_str(jv.member(top, "campaign"), "record.campaign")?,
    objective: jv.as_str(jv.member(top, "objective"), "record.objective")?,
    created_at: jv.as_str(jv.member(top, "created_at"), "record.created_at")?,
    updated_at: jv.as_str(jv.member(top, "updated_at"), "record.updated_at")?,
    experiments: experiments,
    combinations: combinations,
  ))
}

## Read and check the campaign record at a path.
export proc load_record(target: Path) -> Result[CampaignRecord, Error] {
  check_record(load_json(target)?, target)
}

proc prune(value: Any, keep_nulls: Bool) -> Result[Any, Error] {
  match value.require(Map[Any]) {
    Ok(table) => {
      var kept: Map[Any] = {}
      for {key: name, value: item} in table {
        if item == null {
          if keep_nulls {
            kept[name] = item
          }
        } else if name == "evidence" or name == "stack" or name == "detail" {
          kept[name] = item
        } else {
          kept[name] = prune(item, name == "lineage" or name == "gate_policy" or name == "composition_of")?
        }
      }
      return Ok(kept)
    }
    Err(_) => {}
  }
  match value.require(List[Any]) {
    Ok(items) => {
      var kept: List[Any] = []
      for item in items {
        kept += [prune(item, keep_nulls)?]
      }
      return Ok(kept)
    }
    Err(_) => {}
  }
  Ok(value)
}

## Stamp and write the campaign record; absent optional members are left out, as a reload leaves them.
export proc save_record(target: Path, value: CampaignRecord) -> Result[Unit, Error] {
  var stamped = value
  stamped.updated_at = clock.utc_now(false)?
  write_json(target, prune(to_any(stamped)?, false)?)
}

## The experiment with an ID, or the failure naming it.
export proc get_experiment(record: CampaignRecord, experiment: Str) -> Result[ExperimentRecord, Error] {
  if experiment not in record.experiments {
    return Err(jv.invalid("unknown experiment: " + experiment))
  }
  Ok(record.experiments[experiment])
}

## The position of an attempt number among an experiment's attempts.
export proc attempt_index(entry: ExperimentRecord, number: Int) -> Result[Int, Error] {
  for position in range(entry.attempts.len()) {
    if entry.attempts[position].attempt == number {
      return Ok(position)
    }
  }
  Err(jv.invalid("unknown attempt: " + f"{number}"))
}

## The position of a run label among an attempt's runs, or null.
export pure run_index(attempt: AttemptRecord, run_id: Str) -> Int? {
  for position in range(attempt.runs.len()) {
    if attempt.runs[position].run_id == run_id {
      return position
    }
  }
  null
}

## Whether text is a 40-hex SHA in lowercase.
export proc valid_sha(value: Str) -> Result[Bool, Error] {
  Ok(regex.compile("^[0-9a-f]{40}$")?.matches(value))
}

## The value when it is a 40-hex SHA.
export proc require_sha(value: Str, field: Str) -> Result[Str, Error] {
  if !valid_sha(value)? {
    return Err(jv.invalid(field + " must be a 40-hex SHA, got " + value))
  }
  Ok(value)
}
