##! Result records, acceptance, recovery of interrupted operations, and the run state machine.

use contract
use decision
use definition
use gitops
use measure
use owned
use snapshot
use state
use value

## What one run decided and left behind; it is written to result.json in the run's evidence directory.
export type Finding = {schema: Int, experiment: Str, run: Str, attempt: Int, hypothesis: Str, contract_digest: Str, result: Str,
                      accepted_before: Str, accepted_after: Str, candidate: state.Snapshot?, metric: decision.Detail?,
                      constraint_violations: List[decision.Violation], error: Str?, samples: Any, usage: Any, evidence: Str,
                      created_at: Str, recovered: Str?}

## A record, and the state after acceptance was applied to it.
export type Finalized = {state: state.State, record: Finding}

proc sample_view(sample: decision.Sample) -> Any {
  let found: Any = {metrics: sample.metrics, cases: sample.cases, outputs: sample.outputs, wall_ms: sample.wall_ms,
                    metric_source: sample.metric_source, usage: sample.usage}
  found
}

proc samples_view(samples: measure.Samples) -> Any {
  let found: Any = {accepted: [sample_view(item) for item in samples.accepted], candidate: [sample_view(item) for item in samples.candidate]}
  found
}

proc usage_view(samples: measure.Samples) -> Any {
  let found: Any = {accepted: [item.usage for item in samples.accepted], candidate: [item.usage for item in samples.candidate]}
  found
}

## The record of one attempt, before acceptance is applied.
export proc result_record(experiment: Str, contract_digest: Str, run_id: Str, attempt: Int, hypothesis: Str, accepted_before: Str,
                          snapshot: state.Snapshot?, result: Str, metric: decision.Detail?, violations: List[decision.Violation],
                          error: Str?, samples: measure.Samples, run_dir: Path) -> Finding {
  Finding(schema: definition.SCHEMA, experiment: experiment, run: run_id, attempt: attempt, hypothesis: hypothesis, contract_digest: contract_digest,
         result: result, accepted_before: accepted_before, accepted_after: accepted_before, candidate: snapshot, metric: metric,
         constraint_violations: violations, error: error, samples: samples_view(samples), usage: usage_view(samples), evidence: run_dir.display(),
         created_at: value.now(), recovered: null)
}

## The record a decoded result document holds.
export proc record_from(found: Any) -> Finding {
  Finding(schema: definition.SCHEMA, experiment: value.text_member(found, "experiment") ?? "", run: value.text_member(found, "run") ?? "",
         attempt: value.integer(value.member(found, "attempt")) ?? 0, hypothesis: value.text_member(found, "hypothesis") ?? "",
         contract_digest: value.text_member(found, "contract_digest") ?? "", result: value.text_member(found, "result") ?? "",
         accepted_before: value.text_member(found, "accepted_before") ?? "", accepted_after: value.text_member(found, "accepted_after") ?? "",
         candidate: state.snapshot_from(value.member(found, "candidate")), metric: state.detail_from(value.member(found, "metric")),
         constraint_violations: state.violations_from(value.member(found, "constraint_violations")), error: value.text_member(found, "error"),
         samples: value.member(found, "samples"), usage: value.member(found, "usage"), evidence: value.text_member(found, "evidence") ?? "",
         created_at: value.text_member(found, "created_at") ?? "", recovered: value.text_member(found, "recovered"))
}

proc advance_accepted(root: Path, current: state.State, expected: Str, candidate: Str) -> Result[state.State, Error] {
  let reference = current.accepted.ref
  let found = gitops.git(root, ["rev-parse", reference])?
  if found == candidate { return Ok({...current, accepted: {...current.accepted, revision: candidate}}) }
  value.ensure(found == expected, f"accepted ref changed during the run (expected {expected}, found {found})")?
  let _ = gitops.git(root, ["update-ref", reference, candidate, expected])?
  Ok({...current, accepted: {...current.accepted, revision: candidate}})
}

## Move the accepted ref to a better candidate; a ref that moved since makes the record invalid instead.
export proc finalize_result(root: Path, current: state.State, result: Finding) -> Finalized {
  if result.result != "better" { return Finalized(state: current, record: result) }
  let published = match result.candidate {
    null => {
      return Finalized(state: current, record: {...result, result: "invalid", error: "acceptance conflict: no candidate commit to accept"})
    }
    else => result.candidate ?? state.Snapshot(commit: "", ref: "", patch: "", head: null, tree: "")
  }
  match advance_accepted(root, current, result.accepted_before, published.commit) {
    Ok(advanced) => Finalized(state: advanced, record: {...result, accepted_after: published.commit})
    Err(error) => Finalized(state: current, record: {...result, result: "invalid", accepted_after: result.accepted_before,
                                                      error: "acceptance conflict: " + error.message})
  }
}

## The state with the record's attempt added, or replacing the one already recorded under its number.
export proc record_attempt(current: state.State, result: Finding) -> state.State {
  let published = result.candidate
  let entry = state.Attempt(attempt: result.attempt, run: result.run, hypothesis: result.hypothesis, result: result.result,
                            candidate_ref: published?.ref, candidate_commit: published?.commit, patch: published?.patch, metric: result.metric,
                            constraint_violations: result.constraint_violations, usage: result.usage, error: result.error, at: result.created_at)
  var replaced = false
  var attempts: List[state.Attempt] = []
  for existing in current.attempts {
    if existing.attempt == result.attempt {
      attempts = attempts + [entry]
      replaced = true
    } else {
      attempts = attempts + [existing]
    }
  }
  if !replaced { attempts = attempts + [entry] }
  {...current, attempts: attempts}
}

proc none() -> measure.Samples {
  measure.Samples(accepted: [], candidate: [])
}

## Finish an operation that never reached its end: record what is retained, accept a recorded better result once.
export proc reconcile(root: Path, spec: definition.Definition, current: state.State, state_dir: Path) -> Result[state.State, Error] {
  let pending = match current.pending {
    null => { return Ok(current) }
    else => current.pending ?? state.Pending(run: "", attempt: 0, hypothesis: "", accepted_before: "", candidate: null, contract_digest: "",
                                              started_at: "", stage: null)
  }
  let run_dir = fp"{state_dir}/runs/{pending.run}"
  let result_path = fp"{run_dir}/result.json"
  var after = current
  if state.kind_of(result_path) == "file" {
    var result = record_from(json.decode(result_path.read_text()?)?)
    if result.candidate == null { result = {...result, candidate: snapshot.recover(root, current, state_dir, pending)?} }
    let had_attempt = ![item for item in current.attempts if item.attempt == result.attempt].is_empty()
    let settled = finalize_result(root, current, result)
    after = record_attempt(settled.state, settled.record)
    let note: Str? = if had_attempt { "attempt was already recorded" } else { null }
    let written = {...settled.record, recovered: note}
    value.write_json(result_path, written)?
  } else {
    let found = match pending.candidate {
      null => snapshot.recover(root, current, state_dir, pending)?
      else => pending.candidate
    }
    let error = if found != null { "operation did not finish; candidate is retained" } else { "operation did not finish before a candidate was published" }
    let result = result_record(current.experiment, pending.contract_digest, pending.run, pending.attempt, pending.hypothesis,
                               pending.accepted_before, found, "interrupted", null, [], error, none(), run_dir)
    value.write_json(result_path, result)?
    after = record_attempt(current, result)
  }
  state.save_state(state_dir, {...after, pending: null})
}

proc run_stamp() -> Str {
  match time.format(time.now() * 1000000, "%Y%m%dT%H%M%SZ", utc: true) {
    Ok(text) => text
    Err(_) => ""
  }
}

## Snapshot the working tree, measure it against the accepted revision, record the decision and accept a better candidate.
export proc perform(root: Path, spec: definition.Definition, source: Path, hypothesis: Str) -> Result[Finding, Error] {
  value.ensure(hypothesis.trim() != "", "hypothesis is required")?
  let state_dir = state.state_dir_of(root, spec)?
  value.private_dir(state_dir)?
  let operation = state.acquire(fp"{state_dir}/operation.lock")?
  if state.kind_of(state.state_file(state_dir)) != null {
    state.ensure_definition_matches(root, state.load_state(state_dir)?.accepted.revision, source)?
  }
  var current = state.initialize(root, spec, source)?
  current = reconcile(root, spec, current, state_dir)?
  state.ensure_definition_matches(root, current.accepted.revision, source)?
  let measuring = state.acquire(state.measurement_lock()?)?
  let alive = [pgid for pgid in current.leaked_pgids if owned.group_exists(pgid)]
  value.ensure(alive.is_empty(), "a previous evaluation process group is still running (pgid " +
               [f"{pgid}" for pgid in alive].join(separator: ", ") + "); stop it before continuing")?
  if !current.leaked_pgids.is_empty() { current = state.save_state(state_dir, {...current, leaked_pgids: []})? }
  current = state.cleanup_worktrees(root, current, state_dir)?
  let accepted = current.accepted
  let ref_revision = gitops.git(root, ["rev-parse", accepted.ref])?
  value.ensure(ref_revision == accepted.revision, "accepted ref moved outside the experiment; inspect before continuing")?
  let frozen = contract.at_revision(root, accepted.revision, spec)?
  let attempt = current.next_attempt
  let run_id = "run_" + run_stamp() + "_" + value.token(8)
  let run_dir = fp"{state_dir}/runs/{run_id}"
  value.ensure(state.kind_of(run_dir) == null, f"run directory already exists: {run_dir.display()}")?
  run_dir.mkdir(true)?
  if frozen.digest != current.contract_digest {
    let change: Any = {at: value.now(), from: current.contract_digest, to: frozen.digest, run: run_id}
    current = {...current, contract_changes: current.contract_changes + [change], contract_digest: frozen.digest}
  }
  current = state.save_state(state_dir, {...current, pending: state.Pending(run: run_id, attempt: attempt, hypothesis: hypothesis,
                                         accepted_before: accepted.revision, candidate: null, contract_digest: frozen.digest,
                                         started_at: value.now(), stage: "snapshot"), next_attempt: attempt + 1})?
  let published = match snapshot.candidate(root, state_dir, current.experiment, accepted.revision, attempt, hypothesis) {
    Ok(found) => found
    Err(error) => {
      let retained = snapshot.recover(root, current, state_dir, current.pending ?? state.Pending(run: "", attempt: 0, hypothesis: "",
                                      accepted_before: "", candidate: null, contract_digest: "", started_at: "", stage: null))?
      let refused = result_record(current.experiment, frozen.digest, run_id, attempt, hypothesis, accepted.revision, retained, "invalid", null,
                                  [], error.message, none(), run_dir)
      value.write_json(fp"{run_dir}/result.json", refused)?
      let _ = state.save_state(state_dir, {...record_attempt(current, refused), pending: null})?
      return Ok(refused)
    }
  }
  current = state.save_state(state_dir, {...current, pending: {...(current.pending ?? state.Pending(run: "", attempt: 0, hypothesis: "",
                                         accepted_before: "", candidate: null, contract_digest: "", started_at: "", stage: null)),
                                         candidate: published, stage: "evaluate"}})?
  let executed = measure.execute(spec, root, state_dir, current, accepted.revision, published.commit, frozen, run_dir, spec.samples)?
  current = executed.state
  let drafted = result_record(current.experiment, frozen.digest, run_id, attempt, hypothesis, accepted.revision, published, executed.decision.result,
                              executed.decision.detail, executed.decision.violations, executed.decision.error, executed.samples, run_dir)
  value.write_json(fp"{run_dir}/result.json", drafted)?
  let settled = finalize_result(root, current, drafted)
  value.write_json(fp"{run_dir}/result.json", settled.record)?
  let _ = state.save_state(state_dir, {...record_attempt(settled.state, settled.record), pending: null})?
  Ok(settled.record)
}
