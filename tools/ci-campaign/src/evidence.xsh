##! Provider evidence: its typed form, validation, and what makes two samples comparable.

use clock
use jv
use model
use pyjson

## The evidence schema this tool reads and writes.
export const EVIDENCE_SCHEMA = 3

## What a gate resolved to.
export enum GateOutcome: Str {
  GateUnobserved = "unobserved",
  GateRunning = "running",
  GateUnresolved = "unresolved",
  GateSuccess = "success",
  GateSkipped = "skipped",
  GateFailure = "failure",
  GateCancelled = "cancelled",
  GateTimedOut = "timed_out",
  GateCanceled = "canceled",
}

## The descriptors a treatment may change.
export enum Descriptor: Str {
  Selection = "selection",
  Coverage = "coverage",
  Balancer = "balancer",
  Shards = "shards",
  Cache = "cache",
}

## The fields every sample of one comparison shares.
export enum SharedField: Str {
  Scenario = "scenario",
  ContractDigest = "contract_digest",
  RunnerClass = "runner_class",
  ProviderRepo = "provider.repo",
  ExpectedDigest = "work.expected_digest",
  GatePolicyField = "gate_policy",
}

## Every descriptor in the order the evidence reports them.
export const DESCRIPTORS = [Selection, Coverage, Balancer, Shards, Cache]
## Every shared field in the order the evidence reports them.
export const SHARED_FIELDS = [Scenario, ContractDigest, RunnerClass, ProviderRepo, ExpectedDigest, GatePolicyField]

## The conclusions that finish a gate well.
export const TERMINAL_OK = ["success", "skipped", "neutral"]
## The conclusions that finish a gate badly.
export const TERMINAL_BAD = ["failure", "cancelled", "timed_out", "canceled"]

## Provider job states needed for timing; unknown includes missing and future values.
export enum JobTiming: Str {
  JobCompleted = "completed",
  JobRunning = "running",
  JobWaiting = "waiting",
  JobTimingUnknown = "unknown",
}

## Provider conclusions needed for timing; other or missing values stay unknown.
export enum JobConclusion: Str {
  JobSuccess = "success",
  JobSkipped = "skipped",
  JobFailure = "failure",
  JobTimedOut = "timed_out",
  JobCancelled = "cancelled",
  JobConclusionUnknown = "unknown",
}

## The job receipt of one provider job.
export type JobReceipt = {
  id: Int,
  repo: Str,
  run_id: Str,
  run_attempt: Int,
  head_sha: Str,
  name: Str,
  status: Str?,
  conclusion: Str?,
  timing: JobTiming,
  result: JobConclusion,
  created_at: Str?,
  started_at: Str?,
  completed_at: Str?,
}
## How completely one provider collection was read.
export type CollectionState = {endpoint: Str, scope: Str, total: Int?, rows: Int, complete: Bool}
## The provider execution evidence describes.
export type ProviderIdentity = {repo: Str, run_id: Str, run_attempt: Int, head_sha: Str, created_at: Str, job_ids: List[Int]}
## One provider observation of a required gate.
export type Observation = {
  source: Str,
  app: Str?,
  id: Int?,
  run_id: Str?,
  attempt: Int?,
  state: Str,
  conclusion: Str?,
  started_at: Str?,
  completed_at: Str?,
  duration_s: Float?,
}
## One required gate and what resolved it.
export type Gate = {
  context: Str,
  required_app: Str?,
  state: GateOutcome,
  observations: List[Observation],
  attempts: Int,
  completed_at: Str?,
  duration_s: Float?,
  via: Str?,
}
## The executed test identities.
export type TestsState = {count: Int, digest: Str}
## The correctness oracle of a sample.
export type CorrectnessState = {oracle: Str, passed: Bool}
## What work the run executed.
export type WorkState = {
  expected: Any,
  expected_digest: Str?,
  missing: List[Str],
  executed: Bool?,
  tests: TestsState?,
  correctness: CorrectnessState?,
}
## What the evidence establishes.
export type Readiness = {results_known: Bool, acceptable: Bool, completions_known: Bool, work_executed: Bool?}
## Normalized evidence for one provider run.
export type EvidenceRecord = {
  schema: Int,
  scenario: Str,
  contract_digest: Str?,
  trigger: Str,
  head: Str,
  base: Str?,
  merge_revision: Str?,
  runner_class: Str?,
  cache: Any,
  coverage: Any,
  balancer: Any,
  selection: Any,
  shards: Any,
  provider: ProviderIdentity,
  collections: List[CollectionState],
  gates: Map[Gate],
  constituents: Map[Any],
  unobserved: List[Str],
  failed: List[Str],
  skipped: List[Str],
  wall_s: Float?,
  critical_gate: Str?,
  components: Map[Float?],
  component_notes: List[Str],
  metrics: Map[Float],
  work: WorkState,
  complete_run: Bool,
  readiness: Readiness,
  collected_at: Str,
}
## A labelled evidence sample.
export type Sample = {label: Str, evidence: EvidenceRecord}
## A reason two samples cannot be compared, tagged with what differs.
export type Difference = {field: Str, message: Str}

type KeyedPolicy = {key: Str, entry: model.GatePolicyEntry}

## The text of a gate outcome.
export pure outcome_text(outcome: GateOutcome) -> Str {
  match outcome {
    GateUnobserved => "unobserved"
    GateRunning => "running"
    GateUnresolved => "unresolved"
    GateSuccess => "success"
    GateSkipped => "skipped"
    GateFailure => "failure"
    GateCancelled => "cancelled"
    GateTimedOut => "timed_out"
    GateCanceled => "canceled"
  }
}

## The text of a descriptor.
export pure descriptor_text(field: Descriptor) -> Str {
  match field {
    Selection => "selection"
    Coverage => "coverage"
    Balancer => "balancer"
    Shards => "shards"
    Cache => "cache"
  }
}

## The text of a shared field.
export pure shared_text(field: SharedField) -> Str {
  match field {
    Scenario => "scenario"
    ContractDigest => "contract_digest"
    RunnerClass => "runner_class"
    ProviderRepo => "provider.repo"
    ExpectedDigest => "work.expected_digest"
    GatePolicyField => "gate_policy"
  }
}

## Whether a gate outcome is a bad terminal conclusion.
export pure outcome_failed(outcome: GateOutcome) -> Bool {
  outcome == .GateFailure or outcome == .GateCancelled or outcome == .GateTimedOut or outcome == .GateCanceled
}

## Python's str() of a decoded value, for messages.
export proc py_text(value: Any) -> Str {
  if value == null {
    return "None"
  }
  match value.require(Bool) {
    Ok(flag) => { return if flag { "True" } else { "False" } }
    Err(_) => {}
  }
  match value.require(Str) {
    Ok(text) => { return text }
    Err(_) => {}
  }
  match value.require(Int) {
    Ok(whole) => { return f"{whole}" }
    Err(_) => {}
  }
  match value.require(Float) {
    Ok(real) => { return pyjson.float_text(real) }
    Err(_) => {}
  }
  pyjson.dumps_default(value) ?? ""
}

## The digest of a value's canonical compact JSON.
export proc json_digest(value: Any) -> Result[Str, Error] {
  Ok(pyjson.sha256_hex(pyjson.dumps_compact(value)?))
}

## A value without the collection timestamps that differ between collections of the same run.
export proc strip_volatile(value: Any) -> Result[Any, Error] {
  match value.require(Map[Any]) {
    Ok(table) => {
      var kept: Map[Any] = {}
      for {key: name, value: item} in table {
        if name != "collected_at" {
          kept[name] = strip_volatile(item)?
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
        kept += [strip_volatile(item)?]
      }
      return Ok(kept)
    }
    Err(_) => {}
  }
  Ok(value)
}

## The digest of evidence without its volatile members.
export proc evidence_digest(evidence: Map[Any]) -> Result[Str, Error] {
  json_digest(strip_volatile(evidence)?)
}

## The text that names one provider execution.
export pure observation_key(provider: ProviderIdentity) -> Str {
  provider.repo + "/actions/runs/" + provider.run_id + "/attempts/" + f"{provider.run_attempt}"
}

## The state a run's evidence puts it in.
export pure run_state(evidence: EvidenceRecord) -> model.RunState {
  if evidence.failed.len() > 0 {
    return .RunFailed
  }
  if evidence.unobserved.len() > 0 {
    return .RunPending
  }
  .RunComplete
}

## The job name of a provider row.
export proc job_name(job: Map[Any], where: Str) -> Result[Str, Error] {
  match jv.member(job, "name").require(Str) {
    Ok(name) => {
      if name != "" {
        return Ok(name)
      }
    }
    Err(_) => {}
  }
  Err(jv.invalid(where + " lacks a job name"))
}

pure job_timing(status: Str?) -> JobTiming {
  match status ?? "" {
    "completed" => .JobCompleted
    "in_progress" => .JobRunning
    "queued" => .JobWaiting
    "waiting" => .JobWaiting
    "pending" => .JobWaiting
    "requested" => .JobWaiting
    else => .JobTimingUnknown
  }
}

pure job_conclusion(conclusion: Str?) -> JobConclusion {
  match conclusion ?? "" {
    "success" => .JobSuccess
    "skipped" => .JobSkipped
    "failure" => .JobFailure
    "timed_out" => .JobTimedOut
    "cancelled" => .JobCancelled
    "canceled" => .JobCancelled
    else => .JobConclusionUnknown
  }
}

## The receipt of one provider job row.
export proc job_receipt(job: Map[Any], where: Str) -> Result[JobReceipt, Error] {
  let job_id = jv.strict_int(jv.member(job, "id"))
  let run_id = jv.strict_int(jv.member(job, "run_id"))
  let attempt = jv.strict_int(jv.member(job, "run_attempt"))
  let head = jv.member(job, "head_sha").require(Str) ?? ""
  let url_value = jv.member(job, "run_url")
  if job_id == null {
    return Err(jv.invalid(where + " lacks the provider job id"))
  }
  if run_id == null or attempt == null {
    return Err(jv.invalid(where + " lacks the provider run_id and run_attempt"))
  }
  if head == "" {
    return Err(jv.invalid(where + " lacks head_sha"))
  }
  match url_value.require(Str) {
    Ok(url) => {
      let found = regex.compile("/repos/([^/]+/[^/]+)/actions/runs/([0-9]+)$")?.captures(url)
      if found.len() == 0 or found[2] != f"{run_id}" {
        return Err(jv.invalid(where + " run_url " + url + " does not name run " + f"{run_id}"))
      }
      let status = jv.opt_str_field(job, "status")
      let conclusion = jv.opt_str_field(job, "conclusion")
      Ok(JobReceipt(
        id: job_id,
        repo: found[1],
        run_id: f"{run_id}",
        run_attempt: attempt,
        head_sha: head,
        name: job_name(job, where)?,
        status: status,
        conclusion: conclusion,
        timing: job_timing(status),
        result: job_conclusion(conclusion),
        created_at: jv.opt_str_field(job, "created_at"),
        started_at: jv.opt_str_field(job, "started_at"),
        completed_at: jv.opt_str_field(job, "completed_at"),
      ))
    }
    Err(_) => Err(jv.invalid(where + " lacks run_url, which names the provider repository"))
  }
}

proc opt_bool_field(owner: Map[Any], key: Str, what: Str) -> Result[Bool?, Error] {
  let value = jv.member(owner, key)
  if value == null {
    return Ok(null)
  }
  let flag = jv.as_bool(value, what + "." + key)?
  Ok(flag)
}

proc float_dict(owner: Map[Any], key: Str, what: Str) -> Result[Map[Float], Error] {
  let raw = jv.as_object(jv.member(owner, key), what + "." + key)?
  var checked: Map[Float] = {}
  for {key: name, value: item} in raw {
    let number = jv.number_of(item)
    if number == null or !jv.finite(number) {
      return Err(jv.invalid(what + "." + key + "." + name + " must be a finite number"))
    }
    checked[name] = number
  }
  Ok(checked)
}

proc check_provider(value: Any, label: Str) -> Result[ProviderIdentity, Error] {
  let owner = jv.as_object(value, label + ".provider")?
  var job_ids: List[Int] = []
  for item in jv.as_list(jv.member(owner, "job_ids"), label + ".provider.job_ids")? {
    let job_id = jv.strict_int(item)
    if job_id == null {
      return Err(jv.invalid(label + ".provider.job_ids must hold integers"))
    }
    job_ids += [job_id]
  }
  Ok(ProviderIdentity(
    repo: jv.as_str(jv.member(owner, "repo"), label + ".provider.repo")?,
    run_id: jv.as_str(jv.member(owner, "run_id"), label + ".provider.run_id")?,
    run_attempt: jv.as_int(jv.member(owner, "run_attempt"), label + ".provider.run_attempt")?,
    head_sha: jv.as_str(jv.member(owner, "head_sha"), label + ".provider.head_sha")?,
    created_at: jv.as_str(jv.member(owner, "created_at"), label + ".provider.created_at")?,
    job_ids: job_ids,
  ))
}

proc check_collection(value: Any, label: Str) -> Result[CollectionState, Error] {
  let owner = jv.as_object(value, label + " collection")?
  var total: Int? = null
  let raw_total = jv.member(owner, "total")
  if raw_total != null {
    total = jv.as_int(raw_total, label + ".collection.total")?
  }
  Ok(CollectionState(
    endpoint: jv.as_str(jv.member(owner, "endpoint"), label + ".collection.endpoint")?,
    scope: jv.as_str(jv.member(owner, "scope"), label + ".collection.scope")?,
    total: total,
    rows: jv.as_int(jv.member(owner, "rows"), label + ".collection.rows")?,
    complete: jv.as_bool(jv.member(owner, "complete"), label + ".collection.complete")?,
  ))
}

proc check_observation(value: Any) -> Result[Observation, Error] {
  let owner = jv.as_object(value, "gate observation")?
  Ok(Observation(
    source: jv.as_str(jv.member(owner, "source"), "observation.source")?,
    app: jv.opt_str_field(owner, "app"),
    id: jv.strict_int(jv.member(owner, "id")),
    run_id: jv.opt_str_field(owner, "run_id"),
    attempt: jv.strict_int(jv.member(owner, "attempt")),
    state: jv.as_str(jv.member(owner, "state"), "observation.state")?,
    conclusion: jv.opt_str_field(owner, "conclusion"),
    started_at: jv.opt_str_field(owner, "started_at"),
    completed_at: jv.opt_str_field(owner, "completed_at"),
    duration_s: jv.number_of(jv.member(owner, "duration_s")),
  ))
}

proc check_gate(name: Str, value: Any) -> Result[Gate, Error] {
  let owner = jv.as_object(value, "gate " + name)?
  var observations: List[Observation] = []
  for item in jv.as_list(jv.member(owner, "observations"), "gate.observations")? {
    observations += [check_observation(item)?]
  }
  let state_text = jv.as_str(jv.member(owner, "state"), "gate.state")?
  let boxed: Any = state_text
  let state = match boxed.require(GateOutcome) {
    Ok(outcome) => outcome
    Err(_) => { return Err(jv.invalid("gate.state must be a known gate outcome, got " + state_text)) }
  }
  Ok(Gate(
    context: jv.as_str(jv.member(owner, "context"), "gate.context")?,
    required_app: jv.opt_str_field(owner, "required_app"),
    state: state,
    observations: observations,
    attempts: jv.as_int(jv.member(owner, "attempts"), "gate.attempts")?,
    completed_at: jv.opt_str_field(owner, "completed_at"),
    duration_s: jv.number_of(jv.member(owner, "duration_s")),
    via: jv.opt_str_field(owner, "via"),
  ))
}

proc check_readiness(value: Any) -> Result[Readiness, Error] {
  let owner = jv.as_object(value, "evidence.readiness")?
  Ok(Readiness(
    results_known: jv.as_bool(jv.member(owner, "results_known"), "readiness.results_known")?,
    acceptable: jv.as_bool(jv.member(owner, "acceptable"), "readiness.acceptable")?,
    completions_known: jv.as_bool(jv.member(owner, "completions_known"), "readiness.completions_known")?,
    work_executed: opt_bool_field(owner, "work_executed", "readiness")?,
  ))
}

proc check_work(value: Any, label: Str) -> Result[WorkState, Error] {
  let owner = jv.as_object(value, label + ".work")?
  var tests: TestsState? = null
  let tests_raw = jv.member(owner, "tests")
  if tests_raw != null {
    let tests_owner = jv.as_object(tests_raw, label + ".work.tests")?
    tests = TestsState(
      count: jv.as_int(jv.member(tests_owner, "count"), label + ".work.tests.count")?,
      digest: jv.as_str(jv.member(tests_owner, "digest"), label + ".work.tests.digest")?,
    )
  }
  var correctness: CorrectnessState? = null
  let correctness_raw = jv.member(owner, "correctness")
  if correctness_raw != null {
    let correctness_owner = jv.as_object(correctness_raw, label + ".work.correctness")?
    correctness = CorrectnessState(
      oracle: jv.as_str(jv.member(correctness_owner, "oracle"), label + ".work.correctness.oracle")?,
      passed: jv.as_bool(jv.member(correctness_owner, "passed"), label + ".work.correctness.passed")?,
    )
  }
  Ok(WorkState(
    expected: jv.member(owner, "expected"),
    expected_digest: jv.opt_str_field(owner, "expected_digest"),
    missing: jv.as_str_list(jv.member(owner, "missing"), label + ".work.missing")?,
    executed: opt_bool_field(owner, "executed", label + ".work")?,
    tests: tests,
    correctness: correctness,
  ))
}

## The reasons the provider identity does not agree with the retained job receipts.
export proc receipt_problems(evidence: EvidenceRecord, label: Str) -> Result[List[Str], Error] {
  let provider = evidence.provider
  var problems: List[Str] = []
  if provider.head_sha != evidence.head {
    problems += ["provider head " + provider.head_sha + " differs from evidence head " + evidence.head]
  }
  var run_rows: List[JobReceipt] = []
  let rows = jv.as_list(jv.member(evidence.constituents, "jobs"), label + ".constituents.jobs")?
  for position in range(rows.len()) {
    let job = jv.as_object(rows[position], label + ".constituents.jobs row")?
    let receipt = job_receipt(job, label + " constituent job " + f"{position}")?
    if receipt.run_id == provider.run_id {
      run_rows += [receipt]
    }
  }
  let designated = [row for row in run_rows if row.run_attempt == provider.run_attempt]
  if designated.len() == 0 {
    problems += ["no retained job receipt belongs to run " + provider.run_id + " attempt " + f"{provider.run_attempt}"]
    return Ok(problems)
  }
  if run_rows |> any { |row| row.run_attempt > provider.run_attempt } {
    problems += ["retained receipts show a later attempt of run " + provider.run_id]
  }
  let ids = designated |> map { |row| row.id } |> sort()
  let expected_ids = provider.job_ids |> sort()
  if ids != expected_ids {
    problems += ["provider job_ids differ from the retained job receipts"]
  }
  if designated |> any { |row| row.repo != provider.repo } {
    problems += ["provider repo " + provider.repo + " differs from the retained job receipts"]
  }
  if designated |> any { |row| row.head_sha != provider.head_sha } {
    problems += ["retained job receipts ran a different revision than " + provider.head_sha]
  }
  var created: List[Str] = []
  for row in designated {
    if row.created_at != null {
      created += [row.created_at]
    }
  }
  let earliest = earliest_time(created)?
  if earliest == null or earliest != provider.created_at {
    problems += ["provider created_at differs from the retained job receipts"]
  }
  Ok(problems)
}

## The earliest of several timestamps, as written, or null for none.
export proc earliest_time(times: List[Str]) -> Result[Str?, Error] {
  var best: Str? = null
  var best_micros = 0
  for text in times {
    let micros = clock.parse_time(text)?
    if best == null or micros < best_micros {
      best = text
      best_micros = micros
    }
  }
  Ok(best)
}

## Check a decoded document is schema 3 evidence.
export proc check_evidence(value: Any, label: Str) -> Result[EvidenceRecord, Error] {
  let owner = jv.as_object(value, label)?
  if jv.strict_int(jv.member(owner, "schema")) != EVIDENCE_SCHEMA {
    return Err(jv.invalid(label + " requires evidence schema " + f"{EVIDENCE_SCHEMA}" + ", got " + py_text(jv.member(owner, "schema")) + "; recollect it with this collector"))
  }
  let wall = jv.member(owner, "wall_s")
  if wall != null and jv.number_of(wall) == null {
    return Err(jv.invalid(label + " wall_s is not a nonnegative duration"))
  }
  var components: Map[Float?] = {}
  for {key: name, value: entry} in jv.as_object(jv.member(owner, "components"), label + ".components")? {
    if entry == null {
      components[name] = null
    } else {
      let number = jv.number_of(entry)
      if number == null {
        return Err(jv.invalid(label + ".components." + name + " is not a number"))
      }
      components[name] = number
    }
  }
  var collections: List[CollectionState] = []
  for item in jv.as_list(jv.member(owner, "collections"), label + ".collections")? {
    collections += [check_collection(item, label)?]
  }
  var gates: Map[Gate] = {}
  for {key: name, value: item} in jv.as_object(jv.member(owner, "gates"), label + ".gates")? {
    gates[name] = check_gate(name, item)?
  }
  let record = EvidenceRecord(
    schema: EVIDENCE_SCHEMA,
    scenario: jv.as_str(jv.member(owner, "scenario"), label + ".scenario")?,
    contract_digest: jv.opt_str_field(owner, "contract_digest"),
    trigger: jv.as_str(jv.member(owner, "trigger"), label + ".trigger")?,
    head: jv.as_str(jv.member(owner, "head"), label + ".head")?,
    base: jv.opt_str_field(owner, "base"),
    merge_revision: jv.opt_str_field(owner, "merge_revision"),
    runner_class: jv.opt_str_field(owner, "runner_class"),
    cache: jv.member(owner, "cache"),
    coverage: jv.member(owner, "coverage"),
    balancer: jv.member(owner, "balancer"),
    selection: jv.member(owner, "selection"),
    shards: jv.member(owner, "shards"),
    provider: check_provider(jv.member(owner, "provider"), label)?,
    collections: collections,
    gates: gates,
    constituents: jv.as_object(jv.member(owner, "constituents"), label + ".constituents")?,
    unobserved: jv.as_str_list(jv.member(owner, "unobserved"), label + ".unobserved")?,
    failed: jv.as_str_list(jv.member(owner, "failed"), label + ".failed")?,
    skipped: jv.as_str_list(jv.member(owner, "skipped"), label + ".skipped")?,
    wall_s: jv.number_of(wall),
    critical_gate: jv.opt_str_field(owner, "critical_gate"),
    components: components,
    component_notes: jv.as_str_list(jv.member(owner, "component_notes"), label + ".component_notes")?,
    metrics: float_dict(owner, "metrics", label)?,
    work: check_work(jv.member(owner, "work"), label)?,
    complete_run: jv.as_bool(jv.member(owner, "complete_run"), label + ".complete_run")?,
    readiness: check_readiness(jv.member(owner, "readiness"))?,
    collected_at: jv.as_str(jv.member(owner, "collected_at"), label + ".collected_at")?,
  )
  let problems = receipt_problems(record, label)?
  if problems.len() > 0 {
    return Err(jv.invalid(label + " provider identity does not match its receipts: " + problems.join("; ")))
  }
  Ok(record)
}

## The gates the evidence pins, ordered by context then app.
export proc gate_policy(evidence: EvidenceRecord) -> List[model.GatePolicyEntry] {
  var keyed: List[KeyedPolicy] = []
  for {key: _name, value: gate} in evidence.gates {
    let entry = model.GatePolicyEntry(context: gate.context, app: gate.required_app)
    keyed += [KeyedPolicy(key: gate.context + "\t" + (gate.required_app ?? ""), entry: entry)]
  }
  let ordered = keyed |> sort-by .key
  [item.entry for item in ordered]
}

## The gate policy as the message names it.
export pure describe_gate_policy(policy: List[model.GatePolicyEntry]) -> Str {
  let parts = [item.context + " (" + (item.app ?? "any app") + ")" for item in policy]
  "[" + parts.join(", ") + "]"
}

## The reasons a run cannot count as a measurement sample.
export proc sample_problems(label: Str, evidence: EvidenceRecord) -> List[Str] {
  var problems: List[Str] = []
  if evidence.scenario == "" {
    problems += [label + " is missing required provenance: scenario"]
  }
  if evidence.head == "" {
    problems += [label + " is missing required provenance: head"]
  }
  if (evidence.contract_digest ?? "") == "" {
    problems += [label + " is missing required provenance: contract_digest"]
  }
  if (evidence.runner_class ?? "") == "" {
    problems += [label + " is missing required provenance: runner_class"]
  }
  for collection in evidence.collections {
    if !collection.complete {
      problems += [label + " " + collection.endpoint + " collection for " + collection.scope + " is incomplete"]
    }
  }
  if evidence.gates.len() == 0 {
    problems += [label + " has no required gates; a run with no gates cannot be complete"]
  }
  for gate in evidence.unobserved {
    problems += [label + " gate " + gate + " has no governing terminal observation"]
  }
  for gate in evidence.failed {
    problems += [label + " gate " + gate + " failed"]
  }
  if !evidence.readiness.results_known {
    problems += [label + " results_known is not established"]
  }
  if !evidence.readiness.acceptable {
    problems += [label + " acceptable is not established"]
  }
  if !evidence.readiness.completions_known {
    problems += [label + " completions_known is not established"]
  }
  if !evidence.complete_run {
    problems += [label + " is not a complete run"]
  }
  let wall = evidence.wall_s
  if wall == null or wall < 0.0 {
    problems += [label + " wall_s is not a nonnegative duration"]
  }
  let executed = evidence.work.executed
  if executed == null {
    problems += [label + " workload execution is unknown; collect with --expected-work"]
  } else if !executed {
    problems += [label + " expected work did not execute: " + evidence.work.missing.join(", ")]
  }
  problems
}

## One shared field of the evidence as a decoded value.
export proc shared_value(evidence: EvidenceRecord, field: SharedField) -> Result[Any, Error] {
  match field {
    Scenario => { let value: Any = evidence.scenario
      Ok(value) }
    ContractDigest => { let value: Any = evidence.contract_digest
      Ok(value) }
    RunnerClass => { let value: Any = evidence.runner_class
      Ok(value) }
    ProviderRepo => { let value: Any = evidence.provider.repo
      Ok(value) }
    ExpectedDigest => { let value: Any = evidence.work.expected_digest
      Ok(value) }
    GatePolicyField => model.to_any(gate_policy(evidence))
  }
}

## One descriptor of the evidence.
export pure descriptor_value(evidence: EvidenceRecord, field: Descriptor) -> Any {
  match field {
    Selection => evidence.selection
    Coverage => evidence.coverage
    Balancer => evidence.balancer
    Shards => evidence.shards
    Cache => evidence.cache
  }
}

proc distinct_shared(samples: List[Sample], field: SharedField) -> Result[List[Str], Error] {
  var found: Map[Bool] = {}
  for sample in samples {
    found[pyjson.dumps_default(shared_value(sample.evidence, field)?)?] = true
  }
  Ok(found.keys())
}

proc distinct_descriptor(samples: List[Sample], field: Descriptor) -> Result[List[Str], Error] {
  var found: Map[Bool] = {}
  for sample in samples {
    found[pyjson.dumps_default(descriptor_value(sample.evidence, field))?] = true
  }
  Ok(found.keys())
}

## The reasons baseline and candidate samples cannot be compared.
export proc comparable_problems(baselines: List[Sample], candidates: List[Sample], allowed: List[Str]) -> Result[List[Difference], Error] {
  let everything = baselines + candidates
  var found: List[Difference] = []
  for field in SHARED_FIELDS {
    let values = distinct_shared(everything, field)?
    if values.len() > 1 {
      found += [Difference(field: shared_text(field), message: "samples differ in " + shared_text(field) + ": " + values.join(", "))]
    }
  }
  var treated: List[Descriptor] = []
  for field in DESCRIPTORS {
    let name = descriptor_text(field)
    if distinct_descriptor(baselines, field)?.len() > 1 {
      found += [Difference(field: name, message: "baseline samples differ in " + name + "; a descriptor stays fixed within a side")]
    }
    if distinct_descriptor(candidates, field)?.len() > 1 {
      found += [Difference(field: name, message: "candidate samples differ in " + name + "; a descriptor stays fixed within a side")]
    }
    if distinct_descriptor(everything, field)?.len() > 1 {
      if name in allowed {
        treated += [field]
      } else {
        found += [Difference(field: name, message: "baseline and candidate differ in " + name + "; declare it as a treatment or keep it fixed")]
      }
    }
  }
  if Shards in treated {
    var missing = false
    var digests: Map[Bool] = {}
    for sample in everything {
      let tests = sample.evidence.work.tests
      if tests == null {
        missing = true
      } else {
        digests[tests.digest] = true
      }
    }
    if missing {
      found += [Difference(field: "shards", message: "a shards treatment needs executed test identities (--executed-tests) on every sample")]
    } else if digests.len() > 1 {
      found += [Difference(field: "shards", message: "sharded samples executed different test sets")]
    }
  }
  if Selection in treated {
    for sample in candidates {
      let correctness = sample.evidence.work.correctness
      if correctness == null or !correctness.passed {
        found += [Difference(field: "selection", message: sample.label + " lacks a passing correctness oracle (--correctness) for the selection treatment")]
      }
    }
  }
  var owners: Map[Str] = {}
  for sample in everything {
    let key = observation_key(sample.evidence.provider)
    if key in owners {
      found += [Difference(field: "observation", message: sample.label + " and " + owners[key] + " are the same provider execution " + key)]
    } else {
      owners[key] = sample.label
    }
  }
  Ok(found)
}

## The reasons an attempt's recorded revisions, scenario, contract or gates do not match its evidence.
export proc binding_problems(entry: model.ExperimentRecord, attempt: model.AttemptRecord, side: Str, evidence: EvidenceRecord, label: Str) -> List[Str] {
  var problems: List[Str] = []
  if side != "baseline" and side != "candidate" {
    return ["side must be baseline or candidate, got " + side]
  }
  let expected = if side == "baseline" { attempt.base_revision } else { attempt.candidate_revision }
  if evidence.head != expected {
    problems += [label + " identifies " + evidence.head + " which cannot certify " + side + " revision " + expected]
  }
  if evidence.scenario != entry.scenario {
    problems += [label + " scenario " + evidence.scenario + " does not match experiment scenario " + entry.scenario]
  }
  let contract = entry.contract_digest
  if contract == null or contract == "" {
    problems += ["experiment has no contract digest registered"]
  } else if evidence.contract_digest != contract {
    problems += [label + " contract " + (evidence.contract_digest ?? "None") + " does not match experiment contract " + contract]
  }
  let pinned = entry.gate_policy
  if pinned != null and gate_policy(evidence) != pinned {
    problems += [label + " requires gates " + describe_gate_policy(gate_policy(evidence)) + " but the experiment contract requires " + describe_gate_policy(pinned) + "; a different finish line needs a new experiment and contract"]
  }
  problems
}

## The reasons a run executed before its confirmation was registered.
export proc freshness_problems(attempt: model.AttemptRecord, phase: model.Phase, evidence: EvidenceRecord, label: Str) -> Result[List[Str], Error] {
  let confirmation = attempt.confirmation
  if phase != .Confirmation or confirmation == null {
    return Ok([])
  }
  let created = evidence.provider.created_at
  if clock.parse_time(created)? <= clock.parse_time(confirmation.registered_at)? {
    return Ok([label + " executed at " + created + ", before confirmation was registered at " + confirmation.registered_at + "; confirmation counts only executions dispatched after registration"])
  }
  Ok([])
}
