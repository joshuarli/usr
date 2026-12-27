##! The campaign commands that read and change a record, and the evidence commands.

use clock
use cmdline
use evidence
use gitops
use jv
use model
use ordered
use pyjson
use stats
use stdlib.git

proc required(opts: cmdline.Opts, dest: Str) -> Str {
  cmdline.text(opts, dest) ?? ""
}

proc record_file(opts: cmdline.Opts) -> Path {
  fp"{required(opts, "record")}"
}

proc whole_of(opts: cmdline.Opts, dest: Str) -> Int {
  cmdline.whole(opts, dest) ?? 0
}

pure fabs(value: Float) -> Float {
  if value < 0.0 {
    -value
  } else if value == 0.0 {
    0.0
  } else {
    value
  }
}

pure fmax(first: Float, second: Float) -> Float {
  if second > first {
    second
  } else {
    first
  }
}

proc comma_items(text: Str?) -> List[Str] {
  if text == null {
    return []
  }
  [item for item in text.split(",") if item != ""]
}

proc comma_list(text: Str?) -> List[Str] {
  if text == null or text == "" {
    return []
  }
  text.split(",")
}

proc short(revision: Str) -> Str {
  if revision.byte_len() > 12 {
    revision[0..12]
  } else {
    revision
  }
}

proc closed_message(attempt: model.AttemptRecord, action: Str) -> Str {
  let found = attempt.reason
  var reason = ""
  if found != null {
    reason = " (" + found + ")"
  }
  "ci-campaign: attempt " + f"{attempt.attempt}" + " is " + model.status_text(attempt.status) + reason + "; it " + action + "; propose a new attempt instead"
}

proc print_invalid(problems: List[Str]) -> Result[Int, Error] {
  let document = ordered.object([ordered.member("result", ordered.text("invalid")), ordered.member("problems", ordered.strings(problems))])
  let text = ordered.dumps(document)?
  print $text
  Ok(1)
}

proc say(text: Str) {
  print $text
}

proc complain(text: Str) {
  eprint $text
}

## Create a campaign record.
export proc init(opts: cmdline.Opts) -> Result[Int, Error] {
  let target = record_file(opts)
  if (target.exists() ?? false) and !cmdline.switched(opts, "force") {
    return Err(jv.invalid("record exists: " + target.display() + " (use --force to replace)"))
  }
  let record = model.CampaignRecord(
    schema: model.SCHEMA,
    campaign: required(opts, "campaign"),
    objective: required(opts, "objective"),
    created_at: clock.utc_now(false)?,
    updated_at: clock.utc_now(false)?,
    experiments: {},
    combinations: [],
  )
  model.write_json(target, model.to_any(record)?)?
  say(target.display())
  Ok(0)
}

## Register an experiment family.
export proc add_experiment(opts: cmdline.Opts) -> Result[Int, Error] {
  let target = record_file(opts)
  var record = model.load_record(target)?
  let id = required(opts, "id")
  if id in record.experiments {
    return Err(jv.invalid("experiment exists: " + id))
  }
  let baseline = model.require_sha(required(opts, "baseline"), "--baseline")?
  let depends = comma_items(cmdline.text(opts, "depends_on"))
  let competes = comma_items(cmdline.text(opts, "competes_with"))
  for name in depends + competes {
    if name not in record.experiments {
      return Err(jv.invalid("unknown related experiment: " + name))
    }
  }
  var stack: Map[Any] = {}
  record.experiments[id] = model.ExperimentRecord(
    id: id,
    hypothesis: required(opts, "hypothesis"),
    mechanism: required(opts, "mechanism"),
    scenario: required(opts, "scenario"),
    budget: model.Budget(runs: whole_of(opts, "budget_runs"), spent_runs: 0),
    owned_paths: comma_list(cmdline.text(opts, "owned_paths")),
    shared_resources: comma_list(cmdline.text(opts, "shared_resources")),
    depends_on: depends,
    competes_with: competes,
    baseline: model.RevisionRef(revision: baseline),
    accepted: model.AcceptedState(revision: baseline, branch: null, pr: null),
    attempts: [],
    branches: {},
    disposition: "open",
    contract_digest: cmdline.text(opts, "contract_digest"),
    owner: cmdline.text(opts, "owner"),
    stack: stack,
    gate_policy: null,
  )
  model.save_record(target, record)?
  say(id)
  Ok(0)
}

proc open_attempts_on_branch(entry: model.ExperimentRecord, branch: Str) -> List[Int] {
  var found: List[Int] = []
  for item in entry.attempts {
    if model.is_closed(item.status) {
      continue
    }
    for recorded in item.runs {
      if recorded.branch == branch {
        found += [item.attempt]
        break
      }
    }
  }
  found
}

pure pull_has_members(pull: model.PullRequest) -> Bool {
  pull.repo != null or pull.number != null or pull.parent != null or pull.merge_revision != null or pull.stack_trunk != null or pull.stack_registered != null or pull.native_chain != null
}

## Record a branch composition.
export proc set_branch(opts: cmdline.Opts) -> Result[Int, Error] {
  let target = record_file(opts)
  var record = model.load_record(target)?
  let experiment = required(opts, "experiment")
  let entry = model.get_experiment(record, experiment)?
  let name = required(opts, "name")
  let base = model.require_sha(required(opts, "base"), "--base")?
  let head = model.require_sha(required(opts, "head"), "--head")?
  let previous = if name in entry.branches { entry.branches[name] } else { null }
  let moved = previous != null and (previous.base != base or previous.head != head)
  if previous != null and previous.frozen and moved {
    complain("ci-campaign: branch " + name + " is frozen at " + short(previous.base) + ".." + short(previous.head) + "; unfreeze or record a new branch instead")
    return Ok(1)
  }
  if previous != null and moved {
    let blocking = open_attempts_on_branch(entry, name)
    if blocking.len() > 0 {
      let numbers = [f"{item}" for item in blocking]
      complain("ci-campaign: branch " + name + " moved while attempts " + numbers.join(", ") + " are open; wait for finalization or record a new branch")
      return Ok(1)
    }
  }
  var history: List[model.HistoryEntry] = []
  if previous != null {
    history = previous.history
    if moved {
      history += [model.HistoryEntry(base: previous.base, head: previous.head)]
    }
  }
  let frozen_text = cmdline.text(opts, "frozen")
  var frozen = false
  if frozen_text != null {
    frozen = frozen_text == "true"
  } else if previous != null {
    frozen = previous.frozen
  }
  var pull = model.PullRequest(repo: null, number: null, parent: null, merge_revision: null, stack_trunk: null, stack_registered: null, native_chain: null)
  if previous != null and !cmdline.switched(opts, "clear_pull_request") and previous.pull_request != null {
    pull = previous.pull_request
  }
  let repo_url = cmdline.text(opts, "repo_url")
  if repo_url != null {
    pull.repo = repo_url
  }
  let number = cmdline.whole(opts, "pr")
  if number != null {
    pull.number = number
  }
  let parent = cmdline.text(opts, "parent")
  if parent != null {
    pull.parent = parent
  }
  let merge_revision = cmdline.text(opts, "merge_revision")
  if merge_revision != null {
    pull.merge_revision = model.require_sha(merge_revision, "--merge-revision")?
  }
  let trunk = cmdline.text(opts, "stack_trunk")
  if trunk != null {
    pull.stack_trunk = trunk
  }
  let registered = cmdline.text(opts, "stack_registered")
  if registered != null {
    pull.stack_registered = if registered == "true" { true } else if registered == "false" { false } else { null }
    pull.native_chain = registered == "unknown"
  }
  var branch = model.BranchRecord(base: base, head: head, frozen: frozen, history: history, pull_request: null)
  if pull_has_members(pull) {
    branch.pull_request = pull
  }
  record.experiments[experiment].branches[name] = branch
  model.save_record(target, record)?
  say(name)
  Ok(0)
}

proc attempt_hypothesis(opts: cmdline.Opts, entry: model.ExperimentRecord) -> Str {
  let given = cmdline.text(opts, "hypothesis") ?? ""
  if given != "" {
    given
  } else {
    entry.hypothesis
  }
}

## Propose a candidate against the accepted revision.
export proc propose(opts: cmdline.Opts) -> Result[Int, Error] {
  let target = record_file(opts)
  var record = model.load_record(target)?
  let experiment = required(opts, "experiment")
  let entry = model.get_experiment(record, experiment)?
  let candidate = model.require_sha(required(opts, "candidate_rev"), "--candidate-rev")?
  let base = model.require_sha(required(opts, "base_rev"), "--base-rev")?
  let accepted = entry.accepted.revision
  let lineage = gitops.verify_lineage(cmdline.text(opts, "repo"), base, candidate)?
  let as_branch = cmdline.text(opts, "as_branch") ?? ""
  let stale_base = base != accepted and as_branch == ""
  if stale_base or lineage.status == .LineageRejected {
    var reasons: List[Str] = []
    if stale_base {
      reasons += ["base " + base + " is not the accepted revision " + accepted + "; rebase the candidate onto " + accepted + " and propose the new revision, or evaluate it with --as-branch"]
    }
    if lineage.status == .LineageRejected and lineage.detail != null {
      reasons += [lineage.detail]
    }
    let reason = reasons.join("; ")
    record.experiments[experiment].attempts += [model.AttemptRecord(
      attempt: entry.attempts.len() + 1,
      hypothesis: attempt_hypothesis(opts, entry),
      base_revision: base,
      candidate_revision: candidate,
      status: .RejectedStale,
      lineage: lineage,
      runs: [],
      created_at: clock.utc_now(false)?,
      candidate_patch: cmdline.text(opts, "patch"),
      treatments: [],
      reason: reason,
      decision: null,
      confirmation: null,
    )]
    model.save_record(target, record)?
    complain("ci-campaign: stale proposal: " + reason)
    return Ok(1)
  }
  let treatments = cmdline.repeated(opts, "treatment") ?? []
  if as_branch != "" {
    if as_branch in record.experiments {
      return Err(jv.invalid("experiment exists: " + as_branch))
    }
    let first = model.AttemptRecord(
      attempt: 1,
      hypothesis: attempt_hypothesis(opts, entry),
      base_revision: base,
      candidate_revision: candidate,
      status: .Proposed,
      lineage: lineage,
      runs: [],
      created_at: clock.utc_now(false)?,
      candidate_patch: cmdline.text(opts, "patch"),
      treatments: treatments,
      reason: "independent branch of " + experiment,
      decision: null,
      confirmation: null,
    )
    record.experiments[as_branch] = model.ExperimentRecord(
      id: as_branch,
      hypothesis: attempt_hypothesis(opts, entry),
      mechanism: entry.mechanism,
      scenario: entry.scenario,
      budget: model.Budget(runs: entry.budget.runs, spent_runs: 0),
      owned_paths: entry.owned_paths,
      shared_resources: entry.shared_resources,
      depends_on: [],
      competes_with: [experiment],
      baseline: model.RevisionRef(revision: base),
      accepted: model.AcceptedState(revision: base, branch: null, pr: null),
      attempts: [first],
      branches: {},
      disposition: "open",
      contract_digest: entry.contract_digest,
      owner: entry.owner,
      stack: entry.stack,
      gate_policy: null,
    )
    model.save_record(target, record)?
    say(as_branch + ":1")
    return Ok(0)
  }
  let number = entry.attempts.len() + 1
  record.experiments[experiment].attempts += [model.AttemptRecord(
    attempt: number,
    hypothesis: attempt_hypothesis(opts, entry),
    base_revision: base,
    candidate_revision: candidate,
    status: .Proposed,
    lineage: lineage,
    runs: [],
    created_at: clock.utc_now(false)?,
    candidate_patch: cmdline.text(opts, "patch"),
    treatments: treatments,
    reason: null,
    decision: null,
    confirmation: null,
  )]
  model.save_record(target, record)?
  say(experiment + ":" + f"{number}")
  Ok(0)
}

type Checked = {run: model.RunRecord, evidence: evidence.EvidenceRecord}

type Verdict = {result: model.DecisionResult, tokens: List[pyjson.Token]}

type MetricValues = {values: List[Float], problems: List[Str]}

type ConfirmationRuns = {chosen: List[model.RunRecord], short: List[Str]}

type KeyedRow = {key: Str, row: List[Any]}

proc phase_option(opts: cmdline.Opts) -> Result[model.Phase, Error] {
  let boxed: Any = required(opts, "plan")
  boxed.require(model.Phase)
}

proc kind_option(opts: cmdline.Opts) -> Result[model.MetricKind, Error] {
  let boxed: Any = required(opts, "kind")
  boxed.require(model.MetricKind)
}

proc direction_option(opts: cmdline.Opts) -> Result[model.Direction, Error] {
  let boxed: Any = required(opts, "direction")
  boxed.require(model.Direction)
}

proc describe_policy(plan: Str, opts: cmdline.Opts) -> Map[Any] {
  let rel: Any = cmdline.real(opts, "improvement_rel")
  let absolute: Any = cmdline.real(opts, "improvement_abs")
  let equivalence: Any = cmdline.real(opts, "equivalence_rel")
  let plan_any: Any = plan
  let metric: Any = required(opts, "metric")
  let kind: Any = required(opts, "kind")
  let direction: Any = required(opts, "direction")
  {plan: plan_any, metric: metric, kind: kind, direction: direction, improvement_rel: rel, improvement_abs: absolute, equivalence_rel: equivalence}
}

proc confirmation_policy(opts: cmdline.Opts, samples: Int) -> Map[Any] {
  var policy = describe_policy("confirmation", opts)
  let count: Any = samples
  policy["samples_per_side"] = count
  policy
}

proc policy_digest(policy: Map[Any]) -> Result[Str, Error] {
  Ok(pyjson.sha256_hex(pyjson.dumps_default(policy)?))
}

proc attempt_evidence_digest(attempt: model.AttemptRecord) -> Result[Str, Error] {
  var keyed: List[KeyedRow] = []
  for recorded in attempt.runs {
    let digest = evidence.evidence_digest(recorded.evidence)?
    let parts = [recorded.run_id, model.side_text(recorded.side), model.phase_text(recorded.phase), model.run_state_text(recorded.state), recorded.observation, digest]
    let cells: List[Any] = [part for part in parts]
    keyed += [KeyedRow(key: parts.join("\t"), row: cells)]
  }
  let ordered_rows = keyed |> sort-by .key
  let rows: List[Any] = [item.row for item in ordered_rows]
  Ok(pyjson.sha256_hex(pyjson.dumps_default(rows)?))
}

proc metric_values(checked: List[Checked], side: model.Side, metric: Str) -> MetricValues {
  var values: List[Float] = []
  var problems: List[Str] = []
  for item in checked {
    if item.run.side != side {
      continue
    }
    if metric not in item.evidence.metrics {
      problems += [item.run.run_id + " has no numeric metric " + metric]
      continue
    }
    let value = item.evidence.metrics[metric]
    if metric == "wall_s" and value < 0.0 {
      problems += [item.run.run_id + " wall_s is not a nonnegative duration"]
      continue
    }
    values += [value]
  }
  MetricValues(values: values, problems: problems)
}

proc confirmation_runs(attempt: model.AttemptRecord, samples: Int) -> ConfirmationRuns {
  var chosen: List[model.RunRecord] = []
  var short: List[Str] = []
  for side in [model.Baseline, model.Candidate] {
    var runs: List[model.RunRecord] = []
    for item in attempt.runs {
      if item.phase == .Confirmation and item.side == side and item.state != .RunIneligible {
        runs += [item]
      }
    }
    if runs.len() < samples {
      short += [model.side_text(side) + " has " + f"{runs.len()}" + " of " + f"{samples}"]
    }
    let limit = if runs.len() < samples { runs.len() } else { samples }
    chosen += runs[0..limit]
  }
  ConfirmationRuns(chosen: chosen, short: short)
}

proc store_invalid(target: Path, record: model.CampaignRecord, name: Str, index: Int, plan: model.Phase, policy: Str, problems: List[Str]) -> Result[Int, Error] {
  var stored = record
  stored.experiments[name].attempts[index].decision = model.DecisionRecord(
    plan: plan,
    result: .DecisionInvalid,
    decided_at: clock.utc_now(false)?,
    metric: null,
    kind: null,
    detail: null,
    problems: problems,
    unrecorded_descriptors: null,
    evidence_digest: null,
    policy_digest: policy,
    accepted_after: null,
  )
  model.save_record(target, stored)?
  print_invalid(problems)
}

proc decide_samples(baseline: List[Float], candidate: List[Float], direction: model.Direction, threshold: Float, equivalent_within: Float, seed: Str, kind: model.MetricKind) -> Result[Verdict, Error] {
  let base_median = stats.median(baseline)
  let candidate_median = stats.median(candidate)
  let delta = candidate_median - base_median
  let minimize = direction == .Minimize
  let improvement = if minimize { -delta } else { delta }
  var improvement_low = improvement
  var improvement_high = improvement
  if kind == .WallTime {
    let interval = stats.difference_interval(baseline, candidate, seed)?
    let low = interval[0]
    let high = interval[1]
    improvement_low = if minimize { -high } else { low }
    improvement_high = if minimize { -low } else { high }
  }
  let tokens = ordered.object([
    ordered.member("baseline_median", ordered.real(base_median)),
    ordered.member("candidate_median", ordered.real(candidate_median)),
    ordered.member("improvement", ordered.real(improvement)),
    ordered.member("threshold", ordered.real(threshold)),
    ordered.member("improvement_interval", ordered.array([ordered.real(improvement_low), ordered.real(improvement_high)])),
    ordered.member("equivalent_within", ordered.real(equivalent_within)),
  ])
  if improvement >= threshold and improvement_low >= threshold {
    return Ok(Verdict(result: .Better, tokens: tokens))
  }
  if improvement <= -threshold and improvement_high <= -threshold {
    return Ok(Verdict(result: .Worse, tokens: tokens))
  }
  if equivalent_within > 0.0 and improvement_low >= -equivalent_within and improvement_high <= equivalent_within {
    return Ok(Verdict(result: .Equivalent, tokens: tokens))
  }
  Ok(Verdict(result: .Inconclusive, tokens: tokens))
}

proc decision_tokens(result: model.DecisionResult, detail: List[pyjson.Token]) -> List[pyjson.Token] {
  ordered.object([ordered.member("result", ordered.text(model.result_text(result))), ordered.member("detail", detail)])
}

proc unrecorded_names(checked: List[Checked]) -> List[Str] {
  var names: Map[Bool] = {}
  for item in checked {
    for field in evidence.DESCRIPTORS {
      if evidence.descriptor_value(item.evidence, field) == null {
        names[evidence.descriptor_text(field)] = true
      }
    }
  }
  names.keys()
}

proc expect_pending(label: Str) -> Result[Int, Error] {
  let document = ordered.object([ordered.member("result", ordered.text("pending")), ordered.member("reason", ordered.text(label))])
  say(ordered.dumps(document)?)
  Ok(0)
}

## Attach provider evidence to an attempt.
export proc record_run(opts: cmdline.Opts) -> Result[Int, Error] {
  let target = record_file(opts)
  var record = model.load_record(target)?
  let name = required(opts, "experiment")
  let entry = model.get_experiment(record, name)?
  let index = model.attempt_index(entry, whole_of(opts, "attempt"))?
  let attempt = entry.attempts[index]
  if !model.is_recordable(attempt.status) {
    complain(closed_message(attempt, "accepts no runs"))
    return Ok(1)
  }
  let branch = cmdline.text(opts, "branch")
  if branch != null and branch != "" and branch not in entry.branches {
    return Err(jv.invalid("unknown branch: " + branch))
  }
  let run_id = required(opts, "run_id")
  let raw = model.load_json(fp"{required(opts, "evidence")}")?
  let current = match evidence.check_evidence(raw, run_id) {
    Ok(checked) => checked
    Err(failure) => { return print_invalid([failure.message]) }
  }
  let stored_evidence = jv.as_object(raw, run_id + " evidence")?
  let side = required(opts, "side")
  let existing = model.run_index(attempt, run_id)
  if existing != null and model.side_text(attempt.runs[existing].side) != side {
    return print_invalid(["run " + run_id + " was recorded as " + model.side_text(attempt.runs[existing].side) + "; a side change requires a new attempt"])
  }
  let problems = evidence.binding_problems(entry, attempt, side, current, run_id)
  if problems.len() > 0 {
    return print_invalid(problems)
  }
  let observation = evidence.observation_key(current.provider)
  let state = evidence.run_state(current)
  for position in range(attempt.runs.len()) {
    if position != existing and attempt.runs[position].observation == observation {
      return print_invalid(["provider execution " + observation + " is already recorded as " + attempt.runs[position].run_id])
    }
  }
  if existing != null {
    let previous = attempt.runs[existing]
    if previous.observation != observation {
      return print_invalid(["run " + run_id + " is provider execution " + previous.observation + "; a refresh cannot turn it into " + observation])
    }
    if evidence.evidence_digest(previous.evidence)? == evidence.evidence_digest(stored_evidence)? {
      say(run_id + " unchanged (" + model.run_state_text(previous.state) + ", " + model.phase_text(previous.phase) + ")")
      return Ok(0)
    }
    var settled = previous.state == .RunFailed or previous.state == .RunIneligible
    if !settled and previous.state == .RunComplete {
      let earlier = evidence.check_evidence(previous.evidence, run_id)?
      settled = evidence.sample_problems(run_id, earlier).len() == 0
    }
    if settled {
      return print_invalid(["run " + run_id + " is " + model.run_state_text(previous.state) + "; its evidence is fixed once settled"])
    }
    let stale = evidence.freshness_problems(attempt, previous.phase, current, run_id)?
    var refreshed = previous
    refreshed.evidence = stored_evidence
    refreshed.state = if stale.len() > 0 { .RunIneligible } else { state }
    refreshed.refreshed_at = clock.utc_now(true)?
    if branch != null and branch != "" {
      refreshed.branch = branch
    }
    let conclusion = cmdline.text(opts, "conclusion")
    if conclusion != null and conclusion != "" {
      refreshed.conclusion = conclusion
    }
    record.experiments[name].attempts[index].runs[existing] = refreshed
    model.save_record(target, record)?
    if stale.len() > 0 {
      return print_invalid(stale + [run_id + " keeps its receipt as ineligible; it cannot count"])
    }
    say(run_id + " refreshed (" + model.run_state_text(state) + ", " + model.phase_text(previous.phase) + ")")
    return Ok(0)
  }
  let phase = if attempt.status == .Confirming { model.Confirmation } else { model.Screening }
  let stale = evidence.freshness_problems(attempt, phase, current, run_id)?
  if stale.len() > 0 {
    return print_invalid(stale)
  }
  let side_value = if side == "baseline" { model.Baseline } else { model.Candidate }
  record.experiments[name].attempts[index].runs += [model.RunRecord(
    run_id: run_id,
    side: side_value,
    phase: phase,
    state: state,
    observation: observation,
    evidence: stored_evidence,
    recorded_at: clock.utc_now(true)?,
    branch: branch,
    conclusion: cmdline.text(opts, "conclusion"),
    refreshed_at: null,
  )]
  if entry.gate_policy == null and current.gates.len() > 0 {
    record.experiments[name].gate_policy = evidence.gate_policy(current)
  }
  if attempt.status == .Proposed {
    record.experiments[name].attempts[index].status = .Measured
  }
  record.experiments[name].budget.spent_runs = entry.budget.spent_runs + 1
  model.save_record(target, record)?
  say(run_id + " recorded (" + model.run_state_text(state) + ", " + model.phase_text(phase) + ")")
  Ok(0)
}

## Decide an attempt from recorded runs.
export proc decide(opts: cmdline.Opts) -> Result[Int, Error] {
  let target = record_file(opts)
  var record = model.load_record(target)?
  let name = required(opts, "experiment")
  let entry = model.get_experiment(record, name)?
  let index = model.attempt_index(entry, whole_of(opts, "attempt"))?
  var attempt = entry.attempts[index]
  let improvement_rel = cmdline.real(opts, "improvement_rel")
  let improvement_abs = cmdline.real(opts, "improvement_abs")
  let equivalence_rel = cmdline.real(opts, "equivalence_rel")
  if improvement_rel < 0.0 or improvement_abs < 0.0 or equivalence_rel < 0.0 {
    return Err(jv.invalid("thresholds must be nonnegative"))
  }
  let metric = required(opts, "metric")
  if metric == "" {
    return Err(jv.invalid("--metric must name a metric"))
  }
  let plan = phase_option(opts)?
  let plan_text = model.phase_text(plan)
  let kind = kind_option(opts)?
  let direction = direction_option(opts)?
  let status = attempt.status
  let confirmation = attempt.confirmation
  var policy = ""
  if plan == .Confirmation and confirmation != null {
    policy = policy_digest(confirmation_policy(opts, confirmation.samples_per_side))?
  } else {
    policy = policy_digest(describe_policy(plan_text, opts))?
  }
  let evidence_hash = attempt_evidence_digest(attempt)?
  let stored = attempt.decision
  let shown = model.status_text(status)
  if model.is_ineligible(status) {
    complain(closed_message(attempt, "is ineligible for decisions"))
    return Ok(1)
  }
  if model.is_final(status) or (status == .Selected and plan == .Screening) {
    if stored != null and stored.plan == plan and stored.evidence_digest == evidence_hash and stored.policy_digest == policy {
      let detail = stored.detail
      var detail_tokens = [pyjson.null_token()]
      if detail != null {
        detail_tokens = ordered.decoded(detail)?
      }
      say(ordered.dumps(decision_tokens(stored.result, detail_tokens))?)
      return Ok(if stored.result == .DecisionInvalid { 1 } else { 0 })
    }
    complain("ci-campaign: attempt " + f"{attempt.attempt}" + " is " + shown + "; its " + plan_text + " decision is settled and evidence or policy differ; propose a new attempt instead")
    return Ok(1)
  }
  if plan == .Screening and !model.is_screenable(status) {
    complain("ci-campaign: attempt " + f"{attempt.attempt}" + " is " + shown + "; screening is closed")
    return Ok(1)
  }
  if plan == .Confirmation and (status != .Confirming or confirmation == null) {
    complain("ci-campaign: attempt " + f"{attempt.attempt}" + " is " + shown + "; confirmation requires register-confirmation first")
    return Ok(1)
  }
  var active: List[model.RunRecord] = []
  if plan == .Confirmation and confirmation != null {
    if confirmation.policy_digest != policy {
      return store_invalid(target, record, name, index, plan, policy, ["confirmation policy differs from the registered plan; decide with the registered policy"])
    }
    let chosen = confirmation_runs(attempt, confirmation.samples_per_side)
    if chosen.short.len() > 0 {
      let document = ordered.object([ordered.member("result", ordered.text("pending")), ordered.member("reason", ordered.text("the registered plan needs more confirmation runs: " + chosen.short.join("; ")))])
      say(ordered.dumps(document)?)
      return Ok(0)
    }
    active = chosen.chosen
  } else {
    active = [item for item in attempt.runs if item.phase == .Screening]
  }
  let pending = [item.run_id for item in active if item.state == .RunPending]
  if pending.len() > 0 {
    let document = ordered.object([ordered.member("result", ordered.text("pending")), ordered.member("pending", ordered.strings(pending))])
    say(ordered.dumps(document)?)
    return Ok(0)
  }
  var problems: List[Str] = []
  var checked: List[Checked] = []
  for item in active {
    match evidence.check_evidence(item.evidence, item.run_id) {
      Ok(proven) => {
        checked += [Checked(run: item, evidence: proven)]
        problems += evidence.sample_problems(item.run_id, proven)
        problems += evidence.binding_problems(entry, attempt, model.side_text(item.side), proven, item.run_id)
        problems += evidence.freshness_problems(attempt, item.phase, proven, item.run_id)?
      }
      Err(failure) => { problems += [failure.message] }
    }
  }
  var baselines: List[evidence.Sample] = []
  var candidates: List[evidence.Sample] = []
  for item in checked {
    let sample = evidence.Sample(label: item.run.run_id, evidence: item.evidence)
    if item.run.side == .Baseline {
      baselines += [sample]
    } else {
      candidates += [sample]
    }
  }
  for difference in evidence.comparable_problems(baselines, candidates, attempt.treatments)? {
    problems += [difference.message]
  }
  if plan == .Confirmation {
    problems += lineage_problems(attempt)
  }
  if problems.len() > 0 {
    return store_invalid(target, record, name, index, plan, policy, problems)
  }
  let baseline = metric_values(checked, .Baseline, metric)
  let candidate = metric_values(checked, .Candidate, metric)
  if baseline.problems.len() > 0 or candidate.problems.len() > 0 {
    return store_invalid(target, record, name, index, plan, policy, baseline.problems + candidate.problems)
  }
  if baseline.values.len() == 0 or candidate.values.len() == 0 {
    return store_invalid(target, record, name, index, plan, policy, ["each side needs at least one complete sample"])
  }
  if kind == .WallTime and (baseline.values.len() < 3 or candidate.values.len() < 3) {
    record.experiments[name].attempts[index].decision = model.DecisionRecord(
      plan: plan,
      result: .Inconclusive,
      decided_at: clock.utc_now(false)?,
      metric: null,
      kind: null,
      detail: null,
      problems: ["fewer than 3 samples per side for wall_time"],
      unrecorded_descriptors: null,
      evidence_digest: null,
      policy_digest: policy,
      accepted_after: null,
    )
    if attempt.status == .Proposed {
      record.experiments[name].attempts[index].status = .Measured
    }
    model.save_record(target, record)?
    let document = ordered.object([ordered.member("result", ordered.text("inconclusive")), ordered.member("reason", ordered.text("fewer than 3 samples per side"))])
    say(ordered.dumps(document)?)
    return Ok(0)
  }
  let base_median = stats.median(baseline.values)
  let threshold = fmax(fabs(base_median) * improvement_rel, improvement_abs)
  let equivalent_within = fmax(fabs(base_median) * equivalence_rel, 0.0)
  var observations = [item.run.observation for item in checked] |> sort()
  let seed = pyjson.sha256_hex(observations.join(" "))[0..16]
  let verdict = decide_samples(baseline.values, candidate.values, direction, threshold, equivalent_within, seed, kind)?
  var decision = model.DecisionRecord(
    plan: plan,
    result: verdict.result,
    decided_at: clock.utc_now(false)?,
    metric: metric,
    kind: kind,
    detail: jv.as_object(ordered.parsed(verdict.tokens)?, "detail")?,
    problems: null,
    unrecorded_descriptors: unrecorded_names(checked),
    evidence_digest: evidence_hash,
    policy_digest: policy,
    accepted_after: null,
  )
  var next_status = attempt.status
  var reason = attempt.reason
  var result = verdict.result
  if plan == .Screening {
    if result == .Better {
      next_status = .Selected
    } else if result == .Worse or result == .Equivalent {
      next_status = .NotSelected
    } else {
      next_status = .Measured
    }
  } else if result == .Better {
    let expected = entry.accepted.revision
    if attempt.base_revision != expected {
      result = .DecisionInvalid
      decision.result = .DecisionInvalid
      let note = "accepted revision moved to " + expected + " during the run"
      decision.problems = [note]
      next_status = .AttemptInvalid
      reason = note
    } else {
      record.experiments[name].accepted.revision = attempt.candidate_revision
      next_status = .Accepted
      decision.accepted_after = attempt.candidate_revision
    }
  } else {
    next_status = .NotSelected
  }
  record.experiments[name].attempts[index].decision = decision
  record.experiments[name].attempts[index].status = next_status
  record.experiments[name].attempts[index].reason = reason
  model.save_record(target, record)?
  say(ordered.dumps(decision_tokens(result, verdict.tokens))?)
  Ok(if result != .DecisionInvalid { 0 } else { 1 })
}

proc lineage_problems(attempt: model.AttemptRecord) -> List[Str] {
  let lineage = attempt.lineage
  if lineage.status != .Verified {
    var detail = ""
    let found = lineage.detail
    if found != null {
      detail = ": " + found
    }
    return ["lineage is " + model.lineage_text(lineage.status) + detail + "; propose the candidate with --repo"]
  }
  if lineage.base != attempt.base_revision or lineage.candidate != attempt.candidate_revision {
    return ["verified lineage names " + lineage.base + ".." + lineage.candidate + ", not this attempt's revisions"]
  }
  []
}

## Register a fresh confirmation plan.
export proc register_confirmation(opts: cmdline.Opts) -> Result[Int, Error] {
  let target = record_file(opts)
  var record = model.load_record(target)?
  let name = required(opts, "experiment")
  let entry = model.get_experiment(record, name)?
  let index = model.attempt_index(entry, whole_of(opts, "attempt"))?
  let attempt = entry.attempts[index]
  if attempt.status != .Selected {
    complain("ci-campaign: confirmation registers only a selected screening attempt, found " + model.status_text(attempt.status))
    return Ok(1)
  }
  if cmdline.real(opts, "improvement_rel") < 0.0 or cmdline.real(opts, "improvement_abs") < 0.0 or cmdline.real(opts, "equivalence_rel") < 0.0 {
    return Err(jv.invalid("thresholds must be nonnegative"))
  }
  let kind = kind_option(opts)?
  let minimum = if kind == .WallTime { 3 } else { 1 }
  let samples = whole_of(opts, "samples")
  if samples < minimum {
    return Err(jv.invalid("--samples must be at least " + f"{minimum}" + " per side for " + required(opts, "kind")))
  }
  var problems = lineage_problems(attempt)
  if attempt.base_revision != entry.accepted.revision {
    problems += ["accepted revision moved to " + entry.accepted.revision + "; propose a candidate rebased onto it"]
  }
  if problems.len() > 0 {
    complain("ci-campaign: cannot register confirmation: " + problems.join("; "))
    return Ok(1)
  }
  record.experiments[name].attempts[index].confirmation = model.ConfirmationRecord(
    policy_digest: policy_digest(confirmation_policy(opts, samples))?,
    metric: required(opts, "metric"),
    kind: kind,
    registered_at: clock.utc_now(true)?,
    samples_per_side: samples,
  )
  record.experiments[name].attempts[index].status = .Confirming
  model.save_record(target, record)?
  say(name + ":" + f"{attempt.attempt}" + " confirming; dispatch " + f"{samples}" + " fresh runs per side")
  Ok(0)
}

## Record a composition of accepted changes.
export proc combine(opts: cmdline.Opts) -> Result[Int, Error] {
  let target = record_file(opts)
  var record = model.load_record(target)?
  let name = required(opts, "experiment")
  let entry = model.get_experiment(record, name)?
  let base = model.require_sha(required(opts, "base"), "--base")?
  let candidate = model.require_sha(required(opts, "candidate_rev"), "--candidate-rev")?
  let repo = cmdline.text(opts, "repo") ?? ""
  if repo != "" {
    match git.commit_id(Path(repo), candidate) {
      Ok(_) => {}
      Err(failure) => {
        complain("ci-campaign: " + failure.message)
        return Ok(1)
      }
    }
  }
  var sources: List[model.SourceContribution] = []
  for source_name in cmdline.repeated(opts, "from_experiment") ?? [] {
    let source = model.get_experiment(record, source_name)?
    let accepted = source.accepted.revision
    var contained: Bool? = null
    if repo != "" {
      contained = git.is_ancestor(Path(repo), accepted, candidate) ?? { |failure| return Err(jv.invalid(failure.message)) }
    }
    sources += [model.SourceContribution(experiment: source_name, accepted_revision: accepted, contained: contained)]
  }
  let missing = [source.experiment for source in sources if source.contained == false]
  if missing.len() > 0 {
    complain("ci-campaign: composed candidate " + candidate + " does not contain accepted revisions from " + missing.join(", ") + "; compose them first")
    return Ok(1)
  }
  record.combinations += [model.CombinationRecord(
    into: name,
    composition_of: sources,
    base: base,
    candidate_revision: candidate,
    status: .CombinationProposed,
    needs_remeasure: true,
    created_at: clock.utc_now(false)?,
    branch: cmdline.text(opts, "branch"),
    reason: null,
    resolved_at: null,
    confirmed_by: null,
  )]
  if entry.disposition == "open" {
    record.experiments[name].disposition = "confirm"
  }
  model.save_record(target, record)?
  say("combination proposed; propose " + candidate + " on " + name + " with --base-rev " + base + " and confirm it")
  Ok(0)
}

proc combination_problems(record: model.CampaignRecord, combination: model.CombinationRecord, number: Int) -> Result[List[Str], Error] {
  let into = model.get_experiment(record, combination.into)?
  let attempt = into.attempts[model.attempt_index(into, number)?]
  var problems: List[Str] = []
  if attempt.status != .Accepted {
    problems += ["attempt " + f"{number}" + " on " + combination.into + " is " + model.status_text(attempt.status) + ", not an accepted confirmation"]
  }
  if attempt.candidate_revision != combination.candidate_revision {
    problems += ["attempt " + f"{number}" + " measured " + attempt.candidate_revision + ", not the composed candidate " + combination.candidate_revision]
  }
  if attempt.base_revision != combination.base {
    problems += ["attempt " + f"{number}" + " measured against " + attempt.base_revision + ", not the composition base " + combination.base]
  }
  problems += lineage_problems(attempt)
  for source in combination.composition_of {
    if source.contained != true {
      problems += [source.experiment + " containment is unverified; combine with --repo"]
    }
    if source.experiment == combination.into {
      continue
    }
    let current = model.get_experiment(record, source.experiment)?.accepted.revision
    if current != source.accepted_revision {
      problems += [source.experiment + " accepted " + current + " since the combination was composed; re-verify before selecting"]
    }
  }
  Ok(problems)
}

## Close a proposed combination.
export proc resolve_combination(opts: cmdline.Opts) -> Result[Int, Error] {
  let target = record_file(opts)
  var record = model.load_record(target)?
  let index = whole_of(opts, "index")
  if index < 0 or index >= record.combinations.len() {
    return Err(jv.invalid("unknown combination: " + f"{index}"))
  }
  let combination = record.combinations[index]
  if combination.status != .CombinationProposed {
    complain("ci-campaign: combination " + f"{index}" + " is already " + model.combination_text(combination.status))
    return Ok(1)
  }
  let verdict = required(opts, "verdict")
  if verdict == "selected" {
    let number = cmdline.whole(opts, "attempt")
    if number == null {
      complain("ci-campaign: selecting a combination requires --attempt naming its accepted confirmation")
      return Ok(1)
    }
    let problems = combination_problems(record, combination, number)?
    if problems.len() > 0 {
      complain("ci-campaign: cannot select combination " + f"{index}" + ": " + problems.join("; "))
      return Ok(1)
    }
    record.combinations[index].confirmed_by = model.ConfirmedBy(experiment: combination.into, attempt: number)
    record.combinations[index].needs_remeasure = false
  }
  record.combinations[index].status = if verdict == "selected" { .CombinationSelected } else { .CombinationRejected }
  record.combinations[index].reason = cmdline.text(opts, "reason")
  record.combinations[index].resolved_at = clock.utc_now(false)?
  model.save_record(target, record)?
  say("combination " + f"{index}" + " " + verdict)
  Ok(0)
}

type RunSummary = {run_id: Str, side: Str, phase: Str, state: Str, observation: Str, branch: Str?, head: Str?}

type OpenSummary = {attempt: Int, status: Str, lineage: Str, base: Str, candidate: Str, runs: List[RunSummary]}

type ExperimentSummary = {
  disposition: Str,
  accepted: Str,
  attempts: Int,
  last_result: Str?,
  open_attempts: List[OpenSummary],
  budget: model.Budget,
  over_budget: Bool,
}

proc summarize_run(recorded: model.RunRecord, branches: Map[model.BranchRecord]) -> RunSummary {
  let branch = recorded.branch
  var head: Str? = null
  if branch != null and branch in branches {
    head = branches[branch].head
  }
  RunSummary(
    run_id: recorded.run_id,
    side: model.side_text(recorded.side),
    phase: model.phase_text(recorded.phase),
    state: model.run_state_text(recorded.state),
    observation: recorded.observation,
    branch: branch,
    head: head,
  )
}

proc summarize_experiment(entry: model.ExperimentRecord) -> ExperimentSummary {
  var last_result: Str? = null
  var position = entry.attempts.len()
  while position > 0 {
    position -= 1
    let decision = entry.attempts[position].decision
    if decision != null {
      last_result = model.result_text(decision.result)
      break
    }
  }
  var open_attempts: List[OpenSummary] = []
  for item in entry.attempts {
    if model.is_closed(item.status) {
      continue
    }
    open_attempts += [OpenSummary(
      attempt: item.attempt,
      status: model.status_text(item.status),
      lineage: model.lineage_text(item.lineage.status),
      base: item.base_revision,
      candidate: item.candidate_revision,
      runs: [summarize_run(recorded, entry.branches) for recorded in item.runs],
    )]
  }
  ExperimentSummary(
    disposition: entry.disposition,
    accepted: entry.accepted.revision,
    attempts: entry.attempts.len(),
    last_result: last_result,
    open_attempts: open_attempts,
    budget: entry.budget,
    over_budget: entry.budget.spent_runs > entry.budget.runs,
  )
}

proc summary_tokens(summary: ExperimentSummary) -> List[pyjson.Token] {
  let opened = [ordered.object([
    ordered.member("attempt", ordered.whole(item.attempt)),
    ordered.member("status", ordered.text(item.status)),
    ordered.member("lineage", ordered.text(item.lineage)),
    ordered.member("base", ordered.text(item.base)),
    ordered.member("candidate", ordered.text(item.candidate)),
    ordered.member("runs", ordered.array([ordered.object([
      ordered.member("run_id", ordered.text(recorded.run_id)),
      ordered.member("side", ordered.text(recorded.side)),
      ordered.member("phase", ordered.text(recorded.phase)),
      ordered.member("state", ordered.text(recorded.state)),
      ordered.member("observation", ordered.text(recorded.observation)),
      ordered.member("branch", ordered.maybe_text(recorded.branch)),
      ordered.member("head", ordered.maybe_text(recorded.head)),
    ]) for recorded in item.runs])),
  ]) for item in summary.open_attempts]
  ordered.object([
    ordered.member("disposition", ordered.text(summary.disposition)),
    ordered.member("accepted", ordered.text(summary.accepted)),
    ordered.member("attempts", ordered.whole(summary.attempts)),
    ordered.member("last_result", ordered.maybe_text(summary.last_result)),
    ordered.member("open_attempts", ordered.array(opened)),
    ordered.member("budget", ordered.object([
      ordered.member("runs", ordered.whole(summary.budget.runs)),
      ordered.member("spent_runs", ordered.whole(summary.budget.spent_runs)),
    ])),
    ordered.member("over_budget", ordered.flag(summary.over_budget)),
  ])
}

## Print the resume brief of a campaign record.
export proc status(opts: cmdline.Opts) -> Result[Int, Error] {
  let record = model.load_record(record_file(opts))?
  var experiments: List[ordered.Member] = []
  for {key: name, value: entry} in record.experiments {
    experiments += [ordered.member(name, summary_tokens(summarize_experiment(entry)))]
  }
  let combinations = [ordered.object([
    ordered.member("into", ordered.text(item.into)),
    ordered.member("composition_of", ordered.strings([source.experiment for source in item.composition_of])),
    ordered.member("status", ordered.text(model.combination_text(item.status))),
  ]) for item in record.combinations]
  let document = ordered.object([
    ordered.member("campaign", ordered.text(record.campaign)),
    ordered.member("objective", ordered.text(record.objective)),
    ordered.member("experiments", ordered.object(experiments)),
    ordered.member("combinations", ordered.array(combinations)),
    ordered.member("updated_at", ordered.text(record.updated_at)),
  ])
  say(ordered.dumps(document)?)
  Ok(0)
}

## Print a one-screen continuation brief.
export proc context(opts: cmdline.Opts) -> Result[Int, Error] {
  let record = model.load_record(record_file(opts))?
  var lines = ["campaign " + record.campaign + ": " + record.objective, "record: " + required(opts, "record")]
  for {key: name, value: entry} in record.experiments {
    let summary = summarize_experiment(entry)
    let last = summary.last_result ?? "none"
    var line = "experiment " + name + ": " + summary.disposition + ", accepted " + short(summary.accepted) + ", attempts " + f"{summary.attempts}" + ", last " + last + ", budget " + f"{summary.budget.spent_runs}" + "/" + f"{summary.budget.runs}"
    if summary.over_budget {
      line += ", OVER BUDGET"
    }
    lines += [line]
    for attempt in summary.open_attempts {
      lines += ["  attempt " + f"{attempt.attempt}" + " " + attempt.status + ": base " + short(attempt.base) + " candidate " + short(attempt.candidate) + ", lineage " + attempt.lineage]
      for recorded in attempt.runs {
        var handle = recorded.run_id + " (" + recorded.side + ", " + recorded.phase + ", " + recorded.state + ") provider " + recorded.observation
        let branch = recorded.branch
        if branch != null {
          handle += " on branch " + branch + "@" + short(recorded.head ?? "unknown")
        }
        lines += ["    run " + handle]
      }
    }
    for {key: branch_name, value: branch} in entry.branches {
      let pull = branch.pull_request
      if pull != null and pull.number != null {
        var line = "  branch " + branch_name + " PR #" + f"{pull.number}" + " in " + (pull.repo ?? "unknown repo") + " head " + short(branch.head)
        if branch.frozen {
          line += " frozen"
        }
        let trunk = pull.stack_trunk
        if trunk != null {
          line += " stack trunk " + trunk
        }
        if pull.stack_registered == true {
          line += " (native stack)"
        } else if pull.stack_registered == false {
          line += " (plain chain)"
        }
        lines += [line]
      }
    }
  }
  for item in record.combinations {
    let names = [source.experiment for source in item.composition_of]
    lines += ["combination into " + item.into + " from " + names.join("+") + ": " + model.combination_text(item.status) + (if item.needs_remeasure { ", remeasure before trusting it" } else { ", confirmed" }) + " candidate " + short(item.candidate_revision)]
  }
  lines += ["next: refresh pending runs from their provider handles, reconcile branches and PRs, then dispatch only what is missing."]
  say(lines.join("\n"))
  Ok(0)
}

type Loaded = {found: evidence.EvidenceRecord?, problems: List[Str]}

proc checked_evidence(label: Str, source: Path) -> Result[Loaded, Error] {
  match model.load_json(source) {
    Ok(document) => {
      match evidence.check_evidence(document, label) {
        Ok(found) => { return Ok(Loaded(found: found, problems: [])) }
        Err(failure) => {
          if !jv.is_invalid(failure) {
            return Err(failure)
          }
          return Ok(Loaded(found: null, problems: [failure.message]))
        }
      }
    }
    Err(failure) => {
      if !jv.is_invalid(failure) {
        return Err(failure)
      }
      Ok(Loaded(found: null, problems: [failure.message]))
    }
  }
}

proc sorted_unique(values: List[Str]) -> List[Str] {
  var seen: Map[Bool] = {}
  for item in values {
    seen[item] = true
  }
  seen.keys()
}

proc write_report(opts: cmdline.Opts, document: List[pyjson.Token]) -> Result[Unit, Error] {
  let out = cmdline.text(opts, "out") ?? ""
  if out != "" {
    model.write_json(fp"{out}", ordered.parsed(document)?)?
  }
  Ok()
}

## Judge two evidence files comparable or not.
export proc compare(opts: cmdline.Opts) -> Result[Int, Error] {
  let allowed = cmdline.repeated(opts, "allow_differing") ?? []
  let first = checked_evidence("baseline", fp"{required(opts, "baseline")}")?
  let second = checked_evidence("candidate", fp"{required(opts, "candidate")}")?
  var incomplete = first.problems + second.problems
  var differing: List[evidence.Difference] = []
  let baseline = first.found
  let candidate = second.found
  if baseline != null and candidate != null {
    incomplete += evidence.sample_problems("baseline", baseline)
    incomplete += evidence.sample_problems("candidate", candidate)
    differing = evidence.comparable_problems([evidence.Sample(label: "baseline", evidence: baseline)], [evidence.Sample(label: "candidate", evidence: candidate)], allowed)?
  }
  if differing.len() > 0 or incomplete.len() > 0 or baseline == null or candidate == null {
    let document = ordered.object([
      ordered.member("comparable", ordered.flag(false)),
      ordered.member("differing", ordered.strings(sorted_unique([item.field for item in differing]))),
      ordered.member("problems", ordered.strings([item.message for item in differing])),
      ordered.member("incomplete", ordered.strings(incomplete |> sort())),
    ])
    write_report(opts, document)?
    say(ordered.dumps(document)?)
    return Ok(1)
  }
  let base_wall = baseline.wall_s
  let candidate_wall = candidate.wall_s
  if base_wall == null or candidate_wall == null {
    return Err(jv.invalid("eligible evidence lacks wall_s"))
  }
  var deltas: List[ordered.Member] = []
  for {key: name, value: base_gate} in baseline.gates {
    if name not in candidate.gates {
      continue
    }
    let candidate_gate = candidate.gates[name]
    let base_duration = base_gate.duration_s
    let candidate_duration = candidate_gate.duration_s
    if base_duration != null and candidate_duration != null {
      deltas += [ordered.member(name, ordered.real(candidate_duration - base_duration))]
    }
  }
  var unrecorded: List[Str] = []
  for field in evidence.DESCRIPTORS {
    let name = evidence.descriptor_text(field)
    if name in allowed {
      continue
    }
    if evidence.descriptor_value(baseline, field) == null or evidence.descriptor_value(candidate, field) == null {
      unrecorded += [name]
    }
  }
  var relative: Float? = null
  if base_wall != 0.0 {
    relative = (candidate_wall - base_wall) / fabs(base_wall)
  }
  let document = ordered.object([
    ordered.member("comparable", ordered.flag(true)),
    ordered.member("baseline_wall_s", ordered.real(base_wall)),
    ordered.member("candidate_wall_s", ordered.real(candidate_wall)),
    ordered.member("delta_s", ordered.real(candidate_wall - base_wall)),
    ordered.member("relative", ordered.maybe_real(relative)),
    ordered.member("critical_gate", ordered.object([
      ordered.member("baseline", ordered.maybe_text(baseline.critical_gate)),
      ordered.member("candidate", ordered.maybe_text(candidate.critical_gate)),
    ])),
    ordered.member("gate_deltas_s", ordered.object(deltas)),
    ordered.member("unrecorded_descriptors", ordered.strings(sorted_unique(unrecorded))),
  ])
  write_report(opts, document)?
  say(ordered.dumps(document)?)
  Ok(0)
}
