use clock
use harness
use jv
use pyjson

## One page of a listing and the flag that carries it to collect.
type Page = {flag: Str, body: Map[Any]}

## One recorded collection of an evidence file.
type Coll = {endpoint: Str, scope: Str, rows: Int, complete: Bool}

pure jobs_page(rows: List[Any], total: Int) -> Map[Any] {
  {total_count: total, jobs: rows}
}

pure job(id: Int, name: Str, head: Str, run_number: Int, created: Str, started: Str?, completed: Str?, conclusion: Str, attempt: Int) -> Map[Any] {
  var spec = harness.job_spec(id, name, head, run_number, created, started, completed)
  spec.conclusion = conclusion
  spec.attempt = attempt
  harness.job_row(spec)
}

pure success_job(id: Int, name: Str, head: Str, run_number: Int, created: Str, started: Str?, completed: Str?) -> Map[Any] {
  job(id, name, head, run_number, created, started, completed, "success", 1)
}

pure backend_required() -> List[Any] {
  [{context: "Backend", app: "github-actions"}]
}

proc eq_float(label: Str, got: Float, want: Float) -> Result[Unit, Error] {
  if got != want { return harness.fail(f"{label}: expected {want}, got {got}") }
  Ok()
}

## Take back the last run number handed out, as Python's next_run -= 1.
proc rewind_run(ctx: harness.Ctx) -> Result[Unit, Error] {
  let counter = fp"{ctx.tmp}/next-run"
  let current = counter.read_text()?.trim().parse_int() ?? 0
  counter.write(f"{current - 1}")?
  Ok()
}

## ---------------------------------------------------------------- GatePolicyTest

proc gate_collect(ctx: harness.Ctx, label: Str, head: Str, wall: Float, downstream: Bool) -> Result[Path, Error] {
  let number = harness.next_run(ctx)?
  var options = harness.provider_options()
  if downstream { options.downstream_wall = 100.0 }
  let provider = harness.provider_run(ctx, label, head, wall, number, options)?
  if !downstream { harness.jwrite(provider.required, backend_required())? }
  let out = fp"{ctx.tmp}/evidence-{label}.json"
  let collected = harness.collect_provider(ctx, provider, out, [], null, null)?
  harness.succeeded("collect " + label, collected)?
  Ok(out)
}

proc test_dropping_a_required_gate_is_not_a_comparable_improvement(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "policy-drop-gate")?
  let baseline = gate_collect(ctx, "baseline", harness.SHA_A, 20.0, true)?
  let candidate = gate_collect(ctx, "candidate", harness.SHA_B, 20.0, false)?
  eq_float("baseline wall_s", harness.at_float(harness.jparse(baseline.read_text()?)?, ["wall_s"])?, 100.0)?
  eq_float("candidate wall_s", harness.at_float(harness.jparse(candidate.read_text()?)?, ["wall_s"])?, 20.0)?

  let result = harness.invoke(ctx, ["compare", "--baseline", baseline.display(), "--candidate", candidate.display()])?

  harness.exited("compare: " + result.stdout, result, 1)?
  let report = harness.jparse(result.stdout)?
  harness.eq_bool("comparable", harness.at_bool(report, ["comparable"])?, false)?
  harness.has("report", pyjson.dumps_default(report)?, "gate_policy")?
  harness.finish(ctx)
}

proc test_the_experiment_contract_pins_the_required_gates(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "policy-pin-gates")?
  harness.init_campaign(ctx)?
  harness.add_experiment(ctx, "setup", harness.SHA_A)?
  let proposed = harness.propose(ctx, "setup", harness.SHA_B, harness.SHA_A, [])?
  harness.exited("propose", proposed, 0)?
  let full = gate_collect(ctx, "baseline-1", harness.SHA_A, 20.0, true)?
  let first = harness.record_run(ctx, "setup", 1, "baseline-1", "baseline", full)?
  harness.exited("record full baseline", first, 0)?
  let policy = harness.at_list(harness.load_record(ctx)?, ["experiments", "setup", "gate_policy"])?
  harness.eq_json("gate_policy", policy, [{context: "Backend", app: "github-actions"}, {context: "downstream", app: "external-ci"}])?
  let narrow = gate_collect(ctx, "candidate-1", harness.SHA_B, 20.0, false)?

  let result = harness.record_run(ctx, "setup", 1, "candidate-1", "candidate", narrow)?

  harness.exited("record narrow candidate", result, 1)?
  harness.has("narrow message", result.stdout, "a different finish line needs a new experiment")?
  harness.eq_int("runs", harness.at_list(harness.attempt_of(ctx, 1, "setup")?, ["runs"])?.len(), 1)?
  harness.finish(ctx)
}

proc test_decide_refuses_samples_whose_gates_left_the_contract(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "policy-decide-gates")?
  harness.init_campaign(ctx)?
  harness.add_experiment(ctx, "setup", harness.SHA_A)?
  let proposed = harness.propose(ctx, "setup", harness.SHA_B, harness.SHA_A, [])?
  harness.exited("propose", proposed, 0)?
  for side in ["baseline", "candidate"] {
    let head = if side == "baseline" { harness.SHA_A } else { harness.SHA_B }
    for index in range(3) {
      let label = side + "-" + f"{index}"
      let sample = gate_collect(ctx, label, head, 20.0, true)?
      let recorded = harness.record_run(ctx, "setup", 1, label, side, sample)?
      harness.exited("record " + label, recorded, 0)?
    }
  }
  let record = harness.load_record(ctx)?
  let experiments = harness.at_map(record, ["experiments"])?
  let experiment = harness.at_map(record, ["experiments", "setup"])?
  let changed = experiment.set("gate_policy", backend_required())
  harness.edit_json(ctx.record, {experiments: experiments.set("setup", changed)})?

  let result = harness.decide(ctx, "setup", 1, "screening")?

  harness.exited("decide", result, 1)?
  harness.has("decide output", harness.output_of(result), "finish line")?
  harness.finish(ctx)
}

## ---------------------------------------------------------------- WorkCoverageTest

proc work_collect(ctx: harness.Ctx, shards: List[Str?], spec: Any, extra_jobs: List[Any]) -> Result[harness.Cli, Error] {
  let created = "2026-12-02T00:43:11Z"
  var rows: List[Any] = []
  for index in range(shards.len()) {
    let conclusion = shards[index]
    if conclusion != null {
      rows = rows.push(job(10 + index, "backend test (" + f"{index}" + ")", harness.SHA_A, 100, created, created, created, conclusion, 1))
    }
  }
  rows = rows + extra_jobs
  rows = rows.push(success_job(90, "Backend", harness.SHA_A, 100, created, "2026-12-02T00:43:20Z", "2026-12-02T00:43:25Z"))
  let jobs = fp"{ctx.tmp}/jobs.json"
  harness.jwrite(jobs, jobs_page(rows, rows.len()))?
  let checks = fp"{ctx.tmp}/checks.json"
  harness.jwrite(checks, {total_count: 0, check_runs: []})?
  let statuses = fp"{ctx.tmp}/statuses.json"
  statuses.write("[]")?
  let required = fp"{ctx.tmp}/required.json"
  harness.jwrite(required, backend_required())?
  let work_file = fp"{ctx.tmp}/work.json"
  harness.jwrite(work_file, spec)?
  harness.invoke(ctx, [
    "collect", "--jobs", jobs.display(), "--checks", checks.display(), "--statuses", statuses.display(),
    "--required", required.display(), "--trigger", "2026-12-02T00:43:11Z",
    "--scenario", "backend-selected", "--repo", harness.REPO, "--run-id", "100", "--head", harness.SHA_A,
    "--expected-work", work_file.display(), "--out", f"{ctx.tmp}/evidence.json",
  ])
}

proc work_of(ctx: harness.Ctx, shards: List[Str?], spec: Any, extra_jobs: List[Any]) -> Result[Map[Any], Error] {
  let result = work_collect(ctx, shards, spec, extra_jobs)?
  harness.exited("collect: " + result.stderr, result, 0)?
  harness.at_map(harness.jread(fp"{ctx.tmp}/evidence.json")?, ["work"])
}

proc test_a_partially_skipped_matrix_did_not_execute(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "policy-work-skipped")?
  let spec = {jobs: [harness.family("backend test (*)", 2)]}
  let work = work_of(ctx, ["success", "skipped"], spec, [])?

  harness.eq_bool("executed", harness.at_bool(work, ["executed"])?, false)?
  harness.eq_json("missing", harness.at(work, ["missing"])?, ["backend test (*): 1 of 2 expected instances succeeded (backend test (1) skipped)"])?
  harness.finish(ctx)
}

proc test_an_omitted_matrix_instance_did_not_execute(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "policy-work-omitted")?
  let spec = {jobs: [harness.family("backend test (*)", 2)]}
  let work = work_of(ctx, ["success", null], spec, [])?

  harness.eq_bool("executed", harness.at_bool(work, ["executed"])?, false)?
  harness.eq_json("missing", harness.at(work, ["missing"])?, ["backend test (*): 1 of 2 expected instances succeeded (1 matching jobs)"])?
  harness.finish(ctx)
}

proc test_the_full_matrix_executed(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "policy-work-full")?
  let wanted: List[Any] = [harness.family("backend test (*)", 2), "Backend"]
  let work = work_of(ctx, ["success", "success"], {jobs: wanted}, [])?

  harness.eq_bool("executed", harness.at_bool(work, ["executed"])?, true)?
  harness.finish(ctx)
}

proc test_a_job_family_must_state_its_instances(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "policy-work-instances")?
  let result = work_collect(ctx, ["success"], {jobs: ["backend test (*)"]}, [])?

  harness.exited("collect", result, 2)?
  harness.has("stderr", result.stderr, "\"instances\": N")?
  harness.finish(ctx)
}

proc test_a_conditional_alternative_still_satisfies_the_contract(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "policy-work-conditional")?
  let created = "2026-12-02T00:43:11Z"
  let migrations = success_job(50, "backend migration tests", harness.SHA_A, 100, created, created, created)
  let alternative: List[Any] = [harness.family("backend test (*)", 2), "backend migration tests"]
  let wanted: List[Any] = [alternative]
  let spec = {jobs: wanted}

  let with_migrations = work_of(ctx, ["success", "skipped"], spec, [migrations])?
  harness.eq_bool("executed with migrations", harness.at_bool(with_migrations, ["executed"])?, true)?
  let without = work_of(ctx, ["success", "skipped"], spec, [])?
  harness.eq_bool("executed without migrations", harness.at_bool(without, ["executed"])?, false)?
  harness.finish(ctx)
}

## ---------------------------------------------------------------- AttemptPaginationTest

pure attempt_rows(attempt: Int, count: Int) -> List[Any] {
  let created = f"2026-12-02T00:4{attempt * 2}:11Z"
  var rows: List[Any] = []
  for step in range(count - 1) {
    let index = step + 1
    rows = rows.push(job(attempt * 100 + index, f"shard ({index})", harness.SHA_A, 100, created, created, created, "success", attempt))
  }
  rows.push(job(attempt * 100, "Backend", harness.SHA_A, 100, created, created, created, "success", attempt))
}

proc pages_collect(ctx: harness.Ctx, pages: List[Page]) -> Result[harness.Cli, Error] {
  var words: List[Str] = ["collect"]
  for index in range(pages.len()) {
    let target = fp"{ctx.tmp}/page-{index}.json"
    harness.jwrite(target, pages[index].body)?
    words = words + [pages[index].flag, target.display()]
  }
  let checks = fp"{ctx.tmp}/checks.json"
  harness.jwrite(checks, {total_count: 0, check_runs: []})?
  let statuses = fp"{ctx.tmp}/statuses.json"
  statuses.write("[]")?
  let required = fp"{ctx.tmp}/required.json"
  harness.jwrite(required, backend_required())?
  words = words + [
    "--checks", checks.display(), "--statuses", statuses.display(),
    "--required", required.display(), "--trigger", "2026-12-02T00:40:00Z",
    "--scenario", "backend-selected", "--repo", harness.REPO, "--run-id", "100", "--head", harness.SHA_A,
    "--out", f"{ctx.tmp}/evidence.json",
  ]
  harness.invoke(ctx, words)
}

proc collections_of(ctx: harness.Ctx) -> Result[List[Coll], Error] {
  let evidence = harness.jread(fp"{ctx.tmp}/evidence.json")?
  var found: List[Coll] = []
  for item in harness.at_list(evidence, ["collections"])? {
    let endpoint = harness.at_str(item, ["endpoint"])?
    if endpoint == "jobs" or endpoint == "attempt_jobs" {
      let flag = match harness.at(item, ["complete"])?.require(Bool) {
        Ok(value) => value
        Err(_) => false
      }
      found = found.push(Coll(endpoint: endpoint, scope: harness.at_str(item, ["scope"])?, rows: harness.at_float(item, ["rows"])?.round()?, complete: flag))
    }
  }
  Ok(found)
}

pure describe(found: List[Coll]) -> Str {
  [f"({item.endpoint}, {item.scope}, {item.rows}, {item.complete})" for item in found].join(", ")
}

proc expect_collections(label: Str, ctx: harness.Ctx, want: List[Coll]) -> Result[Unit, Error] {
  harness.eq_str(label, describe(collections_of(ctx)?), describe(want))
}

proc test_old_attempt_rows_cannot_fill_a_missing_current_attempt_job(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "policy-attempts-old-rows")?
  let first = attempt_rows(1, 3)
  let second = attempt_rows(2, 3)
  let scope = harness.REPO + "/actions/runs/100"

  let as_all = pages_collect(ctx, [Page(flag: "--jobs", body: jobs_page(first, 3)), Page(flag: "--jobs", body: jobs_page(second[0..2], 3))])?
  harness.exited("all-attempt collect: " + as_all.stderr, as_all, 0)?
  expect_collections("all-attempt collections", ctx, [Coll(endpoint: "jobs", scope: scope, rows: 5, complete: false)])?
  harness.eq_bool("all-attempt complete_run", harness.at_bool(harness.jread(fp"{ctx.tmp}/evidence.json")?, ["complete_run"])?, false)?

  let per_attempt = pages_collect(ctx, [Page(flag: "--attempt-jobs", body: jobs_page(first, 3)), Page(flag: "--attempt-jobs", body: jobs_page(second[0..2], 3))])?
  harness.exited("per-attempt collect: " + per_attempt.stderr, per_attempt, 0)?
  expect_collections("per-attempt collections", ctx, [
    Coll(endpoint: "attempt_jobs", scope: scope + "/attempts/1", rows: 3, complete: true),
    Coll(endpoint: "attempt_jobs", scope: scope + "/attempts/2", rows: 2, complete: false),
  ])?
  let evidence = harness.jread(fp"{ctx.tmp}/evidence.json")?
  harness.eq_int("run_attempt", harness.at_int(evidence, ["provider", "run_attempt"])?, 2)?
  harness.eq_bool("per-attempt complete_run", harness.at_bool(evidence, ["complete_run"])?, false)?
  harness.finish(ctx)
}

proc test_complete_attempt_listings_and_all_attempt_listings_are_complete(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "policy-attempts-complete")?
  let first = attempt_rows(1, 3)
  let second = attempt_rows(2, 3)

  let separate = pages_collect(ctx, [Page(flag: "--attempt-jobs", body: jobs_page(first, 3)), Page(flag: "--attempt-jobs", body: jobs_page(second, 3))])?
  harness.exited("separate collect: " + separate.stderr, separate, 0)?
  for item in collections_of(ctx)? {
    harness.check(f"collection {item.scope} is complete", item.complete)?
  }

  let listing = pages_collect(ctx, [Page(flag: "--jobs", body: jobs_page(first + second[0..1], 6)), Page(flag: "--jobs", body: jobs_page(second[1..second.len()], 6))])?
  harness.exited("listing collect: " + listing.stderr, listing, 0)?
  expect_collections("listing collections", ctx, [Coll(endpoint: "jobs", scope: harness.REPO + "/actions/runs/100", rows: 6, complete: true)])?
  harness.finish(ctx)
}

proc test_listing_kinds_and_attempt_boundaries_are_enforced(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "policy-attempts-kinds")?
  let first = attempt_rows(1, 2)
  let second = attempt_rows(2, 2)

  let mixed = pages_collect(ctx, [Page(flag: "--jobs", body: jobs_page(first, 4)), Page(flag: "--attempt-jobs", body: jobs_page(second, 2))])?
  harness.exited("mixed", mixed, 2)?
  harness.has("mixed message", mixed.stderr, "mixes an all-attempt jobs listing")?

  let spanning = pages_collect(ctx, [Page(flag: "--attempt-jobs", body: jobs_page(first + second, 4))])?
  harness.exited("spanning", spanning, 2)?
  harness.has("spanning message", spanning.stderr, "an attempt listing holds one attempt")?
  harness.finish(ctx)
}

## ---------------------------------------------------------------- RefreshFreshnessTest

proc confirmation_evidence(ctx: harness.Ctx, label: Str, head: Str, registered_ns: Int, partial: Bool) -> Result[Path, Error] {
  let number = harness.next_run(ctx)?
  let early = harness.iso_moment(registered_ns, -10.0)?
  let late = harness.iso_moment(registered_ns, 5.0)?
  let test_job = success_job(number * 10, "backend test (0)", head, number, early, early, harness.iso_moment(registered_ns, 20.0)?)
  let gate = success_job(number * 10 + 1, "Backend", head, number, late, late, harness.iso_moment(registered_ns, 30.0)?)
  let rows: List[Any] = if partial { [gate] } else { [test_job, gate] }
  let variant = if partial { "partial" } else { "full" }
  let jobs = fp"{ctx.tmp}/{label}-{variant}-jobs.json"
  harness.jwrite(jobs, jobs_page(rows, 2))?
  let checks = fp"{ctx.tmp}/{label}-{variant}-checks.json"
  harness.jwrite(checks, {total_count: 0, check_runs: []})?
  let statuses = fp"{ctx.tmp}/{label}-{variant}-statuses.json"
  harness.jwrite(statuses, [])?
  let required = fp"{ctx.tmp}/{label}-{variant}-required.json"
  harness.jwrite(required, backend_required())?
  let work_file = fp"{ctx.tmp}/{label}-{variant}-work.json"
  harness.jwrite(work_file, harness.work_spec())?
  let out = fp"{ctx.tmp}/evidence-{label}-{variant}.json"
  let result = harness.invoke(ctx, [
    "collect", "--jobs", jobs.display(), "--checks", checks.display(),
    "--statuses", statuses.display(), "--required", required.display(),
    "--trigger", harness.iso_moment(registered_ns, -20.0)?, "--scenario", "backend-selected",
    "--repo", harness.REPO, "--run-id", f"{number}", "--head", head,
    "--contract-digest", "contract-1", "--runner-class", "ubuntu-24.04-arm",
    "--expected-work", work_file.display(), "--out", out.display(),
  ])?
  harness.exited("collect " + label + ": " + result.stderr, result, 0)?
  Ok(out)
}

proc test_a_refresh_that_reveals_a_pre_registration_execution_is_ineligible(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "policy-refresh")?
  let campaign = harness.git_campaign(ctx, "setup")?
  let revision_a = campaign.lineage.a
  let revision_b = campaign.lineage.b
  let proposed = harness.propose(ctx, "setup", revision_b, revision_a, ["--repo", campaign.repo.display()])?
  harness.exited("propose", proposed, 0)?
  let _ = harness.screen(ctx, "setup", 1, revision_a, revision_b, 100.0, 70.0)?
  let registration = harness.register(ctx, "setup", 1, [])?
  harness.exited("register", registration, 0)?
  let registered_ns = clock.parse_time(harness.at_str(harness.attempt_of(ctx, 1, "setup")?, ["confirmation", "registered_at"])?)? * 1000
  for side in ["baseline", "candidate"] {
    let head = if side == "baseline" { revision_a } else { revision_b }
    for index in range(3) {
      let label = f"confirm-{side}-{index}"
      let partial = confirmation_evidence(ctx, label, head, registered_ns, true)?
      let admitted = harness.record_run(ctx, "setup", 1, label, side, partial)?
      harness.exited("admit " + label + ": " + harness.output_of(admitted), admitted, 0)?
      rewind_run(ctx)?
      let full = confirmation_evidence(ctx, label, head, registered_ns, false)?

      let refreshed = harness.record_run(ctx, "setup", 1, label, side, full)?

      harness.exited("refresh " + label + ": " + refreshed.stdout, refreshed, 1)?
      harness.has("refresh " + label, refreshed.stdout, "before confirmation was registered")?
    }
  }
  var confirmation: List[Any] = []
  for stored in harness.at_list(harness.attempt_of(ctx, 1, "setup")?, ["runs"])? {
    if harness.at_str(stored, ["phase"])? == "confirmation" { confirmation = confirmation.push(stored) }
  }
  harness.check("confirmation runs exist", confirmation.len() > 0)?
  for stored in confirmation {
    harness.eq_str("confirmation state", harness.at_str(stored, ["state"])?, "ineligible")?
  }

  let pending = harness.decide(ctx, "setup", 1, "confirmation")?

  harness.eq_str("pending result: " + harness.output_of(pending), harness.result_of(pending)?, "pending")?
  harness.eq_str("attempt status", harness.at_str(harness.attempt_of(ctx, 1, "setup")?, ["status"])?, "confirming")?
  harness.eq_str("accepted", harness.accepted_of(ctx, "setup")?, revision_a)?

  let record = harness.load_record(ctx)?
  let experiments = harness.at_map(record, ["experiments"])?
  let experiment = harness.at_map(record, ["experiments", "setup"])?
  let attempts = harness.at_list(record, ["experiments", "setup", "attempts"])?
  var runs: List[Any] = []
  for stored in harness.at_list(attempts[0], ["runs"])? {
    if harness.at_str(stored, ["state"])? == "ineligible" {
      runs = runs.push(jv.as_object(stored, "run")?.set("state", "complete"))
    } else {
      runs = runs.push(stored)
    }
  }
  let reopened: List[Any] = [jv.as_object(attempts[0], "attempt")?.set("runs", runs)] + attempts[1..attempts.len()]
  harness.edit_json(ctx.record, {experiments: experiments.set("setup", experiment.set("attempts", reopened))})?

  let forced = harness.decide(ctx, "setup", 1, "confirmation")?

  harness.exited("forced decide", forced, 1)?
  harness.has("forced decide", harness.output_of(forced), "before confirmation was registered")?
  harness.eq_str("accepted after forced", harness.accepted_of(ctx, "setup")?, revision_a)?
  harness.finish(ctx)
}

proc main_tests(suite: harness.Suite) -> Int {
  var failures = 0
  failures += harness.report("dropping a required gate is not a comparable improvement", test_dropping_a_required_gate_is_not_a_comparable_improvement(suite))
  failures += harness.report("the experiment contract pins the required gates", test_the_experiment_contract_pins_the_required_gates(suite))
  failures += harness.report("decide refuses samples whose gates left the contract", test_decide_refuses_samples_whose_gates_left_the_contract(suite))
  failures += harness.report("a partially skipped matrix did not execute", test_a_partially_skipped_matrix_did_not_execute(suite))
  failures += harness.report("an omitted matrix instance did not execute", test_an_omitted_matrix_instance_did_not_execute(suite))
  failures += harness.report("the full matrix executed", test_the_full_matrix_executed(suite))
  failures += harness.report("a job family must state its instances", test_a_job_family_must_state_its_instances(suite))
  failures += harness.report("a conditional alternative still satisfies the contract", test_a_conditional_alternative_still_satisfies_the_contract(suite))
  failures += harness.report("old attempt rows cannot fill a missing current attempt job", test_old_attempt_rows_cannot_fill_a_missing_current_attempt_job(suite))
  failures += harness.report("complete attempt listings and all attempt listings are complete", test_complete_attempt_listings_and_all_attempt_listings_are_complete(suite))
  failures += harness.report("listing kinds and attempt boundaries are enforced", test_listing_kinds_and_attempt_boundaries_are_enforced(suite))
  failures += harness.report("a refresh that reveals a pre-registration execution is ineligible", test_a_refresh_that_reveals_a_pre_registration_execution_is_ineligible(suite))
  failures
}

match harness.open_suite(args) {
  Ok(suite) => {
    let failures = main_tests(suite)
    exit if failures == 0 { 0 } else { 1 }
  }
  Err(failure) => {
    eprint f"FAIL: {failure.message}"
    exit 1
  }
}
