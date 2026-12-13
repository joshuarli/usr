use clock
use harness
use jv

const FIXTURES_DIR = "tools/ci-campaign/tests/fixtures"

type SentryOptions = {
  pages: List[Str],
  repo: Str,
  run_id: Str,
  head: Str,
  required: Path?,
}

pure sentry_defaults() -> SentryOptions {
  SentryOptions(pages: ["page1", "page2"], repo: "getsentry/sentry", run_id: "46781258758", head: harness.SENTRY_HEAD, required: null)
}

proc fixture(ctx: harness.Ctx, name: Str) -> Str {
  f"{ctx.suite.root}/{FIXTURES_DIR}/{name}"
}

proc page_file(ctx: harness.Ctx, page: Str) -> Str {
  match page {
    "page1" => fixture(ctx, "sentry-backend-jobs-page1.json")
    "page2" => fixture(ctx, "sentry-backend-jobs-page2.json")
    else => fixture(ctx, "sentry-backend-jobs.json")
  }
}

proc sentry_collect(ctx: harness.Ctx, out: Path, extra: List[Str], options: SentryOptions) -> Result[harness.Cli, Error] {
  var words = ["collect"]
  for page in options.pages { words = words + ["--jobs", page_file(ctx, page)] }
  let required = options.required
  let required_file = if required != null { required.display() } else { fixture(ctx, "sentry-required.json") }
  words = words + [
    "--checks", fixture(ctx, "sentry-check-runs.json"),
    "--statuses", fixture(ctx, "sentry-statuses.json"),
    "--required", required_file,
    "--trigger", "2026-12-02T00:43:11Z",
    "--scenario", "backend-selected",
    "--repo", options.repo,
    "--run-id", options.run_id,
    "--head", options.head,
    "--out", out.display(),
  ] + extra
  harness.invoke(ctx, words)
}

proc test_sentry_backend_run_collects_all_required_gates(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-sentry")?
  let out = fp"{ctx.tmp}/evidence.json"
  let required = fp"{ctx.tmp}/required.json"
  var entries = jv.as_list(harness.jread(fp"{suite.root}/{FIXTURES_DIR}/sentry-required.json")?, "required")?
  entries = entries.push({context: "backend migration tests", app: "github-actions"})
  harness.jwrite(required, entries)?
  let work = fp"{ctx.tmp}/work.json"
  let wanted: List[Any] = [{match: "backend test (*)", instances: 3}, "select tests"]
  harness.jwrite(work, {jobs: wanted})?
  var options = sentry_defaults()
  options.required = required
  let result = sentry_collect(ctx, out, ["--expected-work", work.display()], options)?
  harness.succeeded("collect", result)?
  let evidence = harness.jread(out)?
  harness.eq_bool("complete_run", harness.at_bool(evidence, ["complete_run"])?, true)?
  harness.eq_json("unobserved", harness.at(evidence, ["unobserved"])?, [])?
  harness.eq_str("Backend state", harness.at_str(evidence, ["gates", "Backend", "state"])?, "success")?
  harness.eq_int("Backend attempts", harness.at_int(evidence, ["gates", "Backend", "attempts"])?, 1)?
  harness.eq_str("getsentry state", harness.at_str(evidence, ["gates", "getsentry / backend", "state"])?, "success")?
  harness.eq_str("getsentry via", harness.at_str(evidence, ["gates", "getsentry / backend", "via"])?, "check-runs")?
  harness.check("skipped holds the migration job", "backend migration tests" in harness.at_strs(evidence, ["skipped"])?)?
  harness.eq_str("provider repo", harness.at_str(evidence, ["provider", "repo"])?, "getsentry/sentry")?
  harness.eq_str("provider run", harness.at_str(evidence, ["provider", "run_id"])?, "46781258758")?
  harness.eq_int("provider attempt", harness.at_int(evidence, ["provider", "run_attempt"])?, 1)?
  harness.eq_int("job ids", harness.at_list(evidence, ["provider", "job_ids"])?.len(), 16)?
  harness.eq_str("created_at", harness.at_str(evidence, ["provider", "created_at"])?, "2026-12-02T00:43:11Z")?
  harness.check("skipped_jobs holds the migration job", "backend migration tests" in harness.at_strs(evidence, ["constituents", "skipped_jobs"])?)?
  let first_job = harness.at_list(evidence, ["constituents", "jobs"])?[0]
  harness.eq_int("first job run", harness.at_int(first_job, ["run_id"])?, 46781258758)?
  harness.eq_int("first job attempt", harness.at_int(first_job, ["run_attempt"])?, 1)?
  harness.eq_str("first job head", harness.at_str(first_job, ["head_sha"])?, harness.SENTRY_HEAD)?
  harness.eq_bool("work executed", harness.at_bool(evidence, ["work", "executed"])?, true)?
  harness.eq_json("readiness", harness.at(evidence, ["readiness"])?, {results_known: true, acceptable: true, completions_known: true, work_executed: true})?
  let critical = harness.at_str(evidence, ["critical_gate"])?
  let finished = harness.at_str(evidence, ["gates", critical, "completed_at"])?
  harness.eq_json("wall_s", harness.at(evidence, ["wall_s"])?, clock.seconds_between("2026-12-02T00:43:11Z", finished)?)?
  harness.finish(ctx)
}

proc test_missing_page_is_incomplete_not_zero(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-missing-page")?
  let out = fp"{ctx.tmp}/evidence.json"
  var options = sentry_defaults()
  options.pages = ["page1"]
  let result = sentry_collect(ctx, out, [], options)?
  harness.succeeded("collect", result)?
  let evidence = harness.jread(out)?
  let jobs = harness.at_list(evidence, ["collections"])?[0]
  harness.eq_str("scope", harness.at_str(jobs, ["scope"])?, "getsentry/sentry/actions/runs/46781258758")?
  harness.eq_int("total", harness.at_int(jobs, ["total"])?, 16)?
  harness.eq_int("rows", harness.at_int(jobs, ["rows"])?, 8)?
  harness.eq_bool("complete", harness.at_bool(jobs, ["complete"])?, false)?
  harness.eq_bool("complete_run", harness.at_bool(evidence, ["complete_run"])?, false)?
  harness.finish(ctx)
}

proc test_duplicate_page_is_rejected(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-duplicate-page")?
  var options = sentry_defaults()
  options.pages = ["page1", "page1"]
  let result = sentry_collect(ctx, fp"{ctx.tmp}/evidence.json", [], options)?
  harness.exited("duplicate page", result, 2)?
  harness.has("duplicate message", result.stderr, "duplicate")?
  harness.finish(ctx)
}

type RawCollect = {
  jobs: List[Str],
  checks: Str,
  statuses: Str,
  required: Str,
  trigger: Str,
  scenario: Str,
  repo: Str,
  run_id: Str,
  head: Str,
  out: Path,
}

## The collect arguments over the recorded sentry run, with every fixture at its usual place.
proc sentry_raw(ctx: harness.Ctx) -> RawCollect {
  RawCollect(
    jobs: [fixture(ctx, "sentry-backend-jobs.json")],
    checks: fixture(ctx, "sentry-check-runs.json"),
    statuses: fixture(ctx, "sentry-statuses.json"),
    required: fixture(ctx, "sentry-required.json"),
    trigger: "2026-12-02T00:43:11Z",
    scenario: "backend-selected",
    repo: "getsentry/sentry",
    run_id: "46781258758",
    head: harness.SENTRY_HEAD,
    out: fp"{ctx.tmp}/evidence.json",
  )
}

## The collect arguments over synthetic dumps of run 100 in the test repository.
pure plain_raw(ctx: harness.Ctx, jobs: List[Str], checks: Str, statuses: Str, required: Str, out: Path) -> RawCollect {
  RawCollect(
    jobs: jobs,
    checks: checks,
    statuses: statuses,
    required: required,
    trigger: "2026-12-02T00:43:11Z",
    scenario: "backend-selected",
    repo: harness.REPO,
    run_id: "100",
    head: harness.SHA_A,
    out: out,
  )
}

proc raw_collect(ctx: harness.Ctx, raw: RawCollect, extra: List[Str]) -> Result[harness.Cli, Error] {
  var words = ["collect"]
  for page in raw.jobs { words = words + ["--jobs", page] }
  words = words + [
    "--checks", raw.checks,
    "--statuses", raw.statuses,
    "--required", raw.required,
    "--trigger", raw.trigger,
    "--scenario", raw.scenario,
    "--repo", raw.repo,
    "--run-id", raw.run_id,
    "--head", raw.head,
    "--out", raw.out.display(),
  ] + extra
  harness.invoke(ctx, words)
}

## Write a document into the test's directory and return its path.
proc write_doc(ctx: harness.Ctx, name: Str, value: Any) -> Result[Str, Error] {
  let target = fp"{ctx.tmp}/{name}"
  harness.jwrite(target, value)?
  Ok(target.display())
}

proc empty_checks(ctx: harness.Ctx) -> Result[Str, Error] {
  write_doc(ctx, "checks.json", {total_count: 0, check_runs: []})
}

## Collect evidence from job rows grouped by run and check runs, and return the evidence document.
proc collect_rows(ctx: harness.Ctx, jobs: List[Any], checks: List[Any], run_id: Str, extra: List[Str], required: List[Any]?, total: Int?) -> Result[Any, Error] {
  var runs: List[Int] = []
  for job in jobs {
    let number = harness.at_int(job, ["run_id"])?
    if !(number in runs) { runs = runs.push(number) }
  }
  runs = runs |> sort()
  var job_pages: List[Str] = []
  for number in runs {
    var rows: List[Any] = []
    for job in jobs {
      if harness.at_int(job, ["run_id"])? == number { rows = rows.push(job) }
    }
    let count = total ?? rows.len()
    job_pages = job_pages + [write_doc(ctx, f"jobs-{number}.json", {total_count: count, jobs: rows})?]
  }
  let checks_file = write_doc(ctx, "checks.json", {total_count: checks.len(), check_runs: checks})?
  let statuses = write_doc(ctx, "statuses.json", [])?
  var required_doc: List[Any] = [{context: "Backend", app: "github-actions"}]
  if required != null { required_doc = required }
  let required_file = write_doc(ctx, "required.json", required_doc)?
  let raw = plain_raw(ctx, job_pages, checks_file, statuses, required_file, fp"{ctx.tmp}/evidence.json")
  let result = raw_collect(ctx, raw, extra)?
  harness.succeeded("collect", result)?
  harness.jread(raw.out)
}

## The usual job row of the Backend gate.
pure backend_job() -> Map[Any] {
  harness.job_row(harness.job_spec(10, "Backend", harness.SHA_A, 100, "2026-12-02T00:43:11Z", "2026-12-02T00:43:20Z", "2026-12-02T00:44:20Z"))
}

## Collect a page of jobs with no check runs or statuses.
proc collect_page(ctx: harness.Ctx, page: Any) -> Result[harness.Cli, Error] {
  let jobs = write_doc(ctx, "jobs.json", page)?
  let checks = empty_checks(ctx)?
  let statuses = write_doc(ctx, "statuses.json", [])?
  let required: List[Any] = [{context: "Backend"}]
  let required_file = write_doc(ctx, "required.json", required)?
  raw_collect(ctx, plain_raw(ctx, [jobs], checks, statuses, required_file, fp"{ctx.tmp}/evidence.json"), [])
}

## The evidence document a collect command wrote.
proc evidence_of(raw: RawCollect) -> Result[Any, Error] {
  harness.jread(raw.out)
}

type Selector = {flag: Str, value: Str, message: Str}

type MalformedCase = {name: Str, row: Any, message: Str}

proc test_mixed_revision_rows_are_rejected(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-mixed-revision")?
  var options = sentry_defaults()
  options.head = harness.JSTACK_HEAD
  let result = sentry_collect(ctx, fp"{ctx.tmp}/evidence.json", [], options)?
  harness.exited("mixed revision", result, 2)?
  harness.has("mixed revision message", result.stderr, "dumps identify")?
  harness.finish(ctx)
}

proc test_collect_requires_job_receipts(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-requires-receipts")?
  var raw = sentry_raw(ctx)
  raw.jobs = []
  let result = raw_collect(ctx, raw, [])?
  harness.exited("no job receipts", result, 2)?
  harness.has("jobs message", result.stderr, "--jobs")?
  harness.finish(ctx)
}

proc test_selectors_must_match_receipts(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-selectors")?
  let selectors = [
    Selector(flag: "--run-id", value: "999", message: "names no run"),
    Selector(flag: "--repo", value: "wrong/repo", message: "does not match"),
    Selector(flag: "--run-attempt", value: "99", message: "not the governing attempt"),
  ]
  for selector in selectors {
    var extra: List[Str] = []
    if selector.flag == "--run-attempt" { extra = ["--run-attempt", selector.value] }
    var options = sentry_defaults()
    options.run_id = if selector.flag == "--run-id" { selector.value } else { "46781258758" }
    options.repo = if selector.flag == "--repo" { selector.value } else { "getsentry/sentry" }
    let result = sentry_collect(ctx, fp"{ctx.tmp}/evidence.json", extra, options)?
    harness.exited("selector " + selector.flag, result, 2)?
    harness.has("selector " + selector.flag + " message", result.stderr, selector.message)?
  }
  harness.finish(ctx)
}

proc test_trigger_after_first_job_is_rejected(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-late-trigger")?
  var raw = sentry_raw(ctx)
  raw.trigger = "2026-12-02T00:50:00Z"
  let result = raw_collect(ctx, raw, [])?
  harness.exited("late trigger", result, 2)?
  harness.has("late trigger message", result.stderr, "is after run")?
  harness.finish(ctx)
}

proc test_retries_stay_separate_attempts(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-retries")?
  var raw = sentry_raw(ctx)
  raw.jobs = [fixture(ctx, "retry-jobs.json")]
  raw.checks = fixture(ctx, "retry-checks.json")
  raw.statuses = fixture(ctx, "retry-statuses.json")
  raw.required = fixture(ctx, "retry-required.json")
  raw.repo = harness.REPO
  raw.run_id = "900"
  raw.head = harness.SHA_A
  let result = raw_collect(ctx, raw, [])?
  harness.succeeded("collect", result)?
  let evidence = evidence_of(raw)?
  harness.eq_str("Backend state", harness.at_str(evidence, ["gates", "Backend", "state"])?, "success")?
  harness.eq_int("Backend attempts", harness.at_int(evidence, ["gates", "Backend", "attempts"])?, 2)?
  harness.eq_int("provider attempt", harness.at_int(evidence, ["provider", "run_attempt"])?, 2)?
  harness.eq_json("job ids", harness.at(evidence, ["provider", "job_ids"])?, [502])?
  harness.finish(ctx)
}

proc test_actions_job_and_its_check_run_are_one_observation(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-one-observation")?
  var raw = sentry_raw(ctx)
  raw.jobs = [fixture(ctx, "jstack-check-jobs.json")]
  raw.checks = fixture(ctx, "jstack-check-runs.json")
  raw.statuses = fixture(ctx, "jstack-statuses.json")
  raw.required = fixture(ctx, "jstack-required.json")
  raw.trigger = "2026-12-01T23:42:04Z"
  raw.scenario = "release-gate"
  raw.repo = "joshuarli/jstack"
  raw.run_id = "46772246417"
  raw.head = harness.JSTACK_HEAD
  let result = raw_collect(ctx, raw, [])?
  harness.succeeded("collect", result)?
  let evidence = evidence_of(raw)?
  harness.eq_bool("complete_run", harness.at_bool(evidence, ["complete_run"])?, true)?
  harness.eq_int("check attempts", harness.at_int(evidence, ["gates", "check", "attempts"])?, 1)?
  harness.eq_json("work executed", harness.at(evidence, ["work", "executed"])?, null)?
  harness.finish(ctx)
}

proc test_pagination_completeness_is_per_run(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-pagination")?
  let created = "2026-12-02T00:43:11Z"
  let backend = harness.job_row(harness.job_spec(1001, "Backend", harness.SHA_A, 100, created, "2026-12-02T00:43:20Z", "2026-12-02T00:44:20Z"))
  let frontend = harness.job_row(harness.job_spec(2001, "Frontend", harness.SHA_A, 200, created, "2026-12-02T00:43:20Z", "2026-12-02T00:44:30Z"))
  let first_rows: List[Any] = [backend]
  let second_rows: List[Any] = [frontend]
  let page_100 = write_doc(ctx, "jobs-100.json", {total_count: 2, jobs: first_rows})?
  let page_200 = write_doc(ctx, "jobs-200.json", {total_count: 1, jobs: second_rows})?
  let checks = empty_checks(ctx)?
  let statuses = write_doc(ctx, "statuses.json", [])?
  let required: List[Any] = [{context: "Backend", app: "github-actions"}, {context: "Frontend", app: "github-actions"}]
  let required_file = write_doc(ctx, "required.json", required)?
  let raw = plain_raw(ctx, [page_100, page_200], checks, statuses, required_file, fp"{ctx.tmp}/evidence.json")
  let result = raw_collect(ctx, raw, [])?
  harness.succeeded("collect", result)?
  let evidence = evidence_of(raw)?
  var states: Map[Any] = {}
  for item in harness.at_list(evidence, ["collections"])? {
    if harness.at_str(item, ["endpoint"])? == "jobs" {
      states = states.set(harness.at_str(item, ["scope"])?, harness.at_bool(item, ["complete"])?)
    }
  }
  harness.eq_int("jobs collections", states.len(), 2)?
  harness.eq_bool("run 100 complete", harness.at_bool(states, [harness.REPO + "/actions/runs/100"])?, false)?
  harness.eq_bool("run 200 complete", harness.at_bool(states, [harness.REPO + "/actions/runs/200"])?, true)?
  harness.eq_bool("complete_run", harness.at_bool(evidence, ["complete_run"])?, false)?
  harness.finish(ctx)
}

proc test_page_spanning_runs_is_rejected(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-page-spanning")?
  let created = "2026-12-02T00:43:11Z"
  let rows: List[Any] = [
    harness.job_row(harness.job_spec(1001, "Backend", harness.SHA_A, 100, created, created, created)),
    harness.job_row(harness.job_spec(2001, "Backend", harness.SHA_A, 200, created, created, created)),
  ]
  let page = write_doc(ctx, "jobs.json", {total_count: 2, jobs: rows})?
  let checks = empty_checks(ctx)?
  let statuses = write_doc(ctx, "statuses.json", [])?
  let required: List[Any] = [{context: "Backend"}]
  let required_file = write_doc(ctx, "required.json", required)?
  let raw = plain_raw(ctx, [page], checks, statuses, required_file, fp"{ctx.tmp}/e.json")
  let result = raw_collect(ctx, raw, [])?
  harness.exited("page spanning runs", result, 2)?
  harness.has("spanning message", result.stderr, "spans provider runs")?
  harness.finish(ctx)
}

proc test_missing_external_gate_is_unobserved(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-missing-external")?
  let checks = harness.jread(fp"{suite.root}/{FIXTURES_DIR}/sentry-check-runs.json")?
  var kept: List[Any] = []
  for item in harness.at_list(checks, ["check_runs"])? {
    if harness.at_str(item, ["name"])? != "getsentry / backend" { kept = kept.push(item) }
  }
  let partial = write_doc(ctx, "checks-partial.json", harness.with_members(checks, {check_runs: kept, total_count: kept.len()})?)?
  var raw = sentry_raw(ctx)
  raw.checks = partial
  let result = raw_collect(ctx, raw, [])?
  harness.succeeded("collect", result)?
  let evidence = evidence_of(raw)?
  harness.eq_str("getsentry state", harness.at_str(evidence, ["gates", "getsentry / backend", "state"])?, "unobserved")?
  harness.check("unobserved holds getsentry / backend", "getsentry / backend" in harness.at_strs(evidence, ["unobserved"])?)?
  harness.eq_json("wall_s", harness.at(evidence, ["wall_s"])?, null)?
  harness.eq_bool("complete_run", harness.at_bool(evidence, ["complete_run"])?, false)?
  harness.finish(ctx)
}

proc test_spoofed_status_cannot_satisfy_external_gate(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-spoofed-status")?
  let spoof: List[Any] = [{
    context: "getsentry / backend",
    state: "success",
    target_url: "https://example.invalid/1",
    creator: {login: "vercel[bot]"},
    created_at: "2026-12-02T00:44:00Z",
    updated_at: "2026-12-02T00:45:00Z",
  }]
  let statuses = write_doc(ctx, "statuses-spoof.json", spoof)?
  var raw = sentry_raw(ctx)
  raw.checks = write_doc(ctx, "checks-empty.json", {total_count: 0, check_runs: []})?
  raw.statuses = statuses
  let result = raw_collect(ctx, raw, [])?
  harness.succeeded("collect", result)?
  let evidence = evidence_of(raw)?
  harness.eq_str("getsentry state", harness.at_str(evidence, ["gates", "getsentry / backend", "state"])?, "unobserved")?
  harness.eq_bool("complete_run", harness.at_bool(evidence, ["complete_run"])?, false)?
  harness.finish(ctx)
}

proc test_running_check_supersedes_older_success(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-running-check")?
  let jobs: List[Any] = [backend_job()]
  let checks: List[Any] = [{
    id: 11,
    name: "Backend",
    head_sha: harness.SHA_A,
    status: "in_progress",
    conclusion: null,
    started_at: "2026-12-02T00:46:00Z",
    completed_at: null,
    app: {slug: "github-actions"},
  }]
  let evidence = collect_rows(ctx, jobs, checks, "100", [], null, null)?
  harness.eq_str("Backend state", harness.at_str(evidence, ["gates", "Backend", "state"])?, "running")?
  harness.eq_bool("complete_run", harness.at_bool(evidence, ["complete_run"])?, false)?
  harness.eq_json("wall_s", harness.at(evidence, ["wall_s"])?, null)?
  harness.finish(ctx)
}

proc test_queued_check_without_start_supersedes_older_success(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-queued-check")?
  let jobs: List[Any] = [backend_job()]
  let checks: List[Any] = [{
    id: 12,
    name: "Backend",
    head_sha: harness.SHA_A,
    status: "queued",
    conclusion: null,
    started_at: null,
    completed_at: null,
    app: {slug: "github-actions"},
  }]
  let evidence = collect_rows(ctx, jobs, checks, "100", [], null, null)?
  harness.eq_str("Backend state", harness.at_str(evidence, ["gates", "Backend", "state"])?, "running")?
  harness.eq_bool("complete_run", harness.at_bool(evidence, ["complete_run"])?, false)?
  harness.finish(ctx)
}

proc test_unordered_queued_status_leaves_gate_unresolved(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-queued-status")?
  let rows: List[Any] = [
    {context: "Backend", state: "success", creator: {login: "github-actions[bot]"}, created_at: "2026-12-02T00:44:00Z", updated_at: "2026-12-02T00:45:00Z"},
    {context: "Backend", state: "pending", creator: {login: "github-actions[bot]"}, created_at: null, updated_at: null},
  ]
  let statuses = write_doc(ctx, "statuses-queued.json", rows)?
  let lint: List[Any] = [harness.job_row(harness.job_spec(10, "lint", harness.SHA_A, 100, "2026-12-02T00:43:11Z", null, null))]
  let page = write_doc(ctx, "jobs.json", {total_count: 1, jobs: lint})?
  let checks = empty_checks(ctx)?
  let required: List[Any] = [{context: "Backend", app: "github-actions"}]
  let required_file = write_doc(ctx, "required.json", required)?
  let raw = plain_raw(ctx, [page], checks, statuses, required_file, fp"{ctx.tmp}/evidence.json")
  let result = raw_collect(ctx, raw, [])?
  harness.succeeded("collect", result)?
  let evidence = evidence_of(raw)?
  harness.eq_str("Backend state", harness.at_str(evidence, ["gates", "Backend", "state"])?, "unresolved")?
  harness.eq_bool("complete_run", harness.at_bool(evidence, ["complete_run"])?, false)?
  harness.finish(ctx)
}

proc test_late_status_sets_wall_time(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-late-status")?
  let rows: List[Any] = [{
    id: 5,
    context: "slow downstream",
    state: "success",
    creator: {login: "github-actions[bot]"},
    created_at: "2026-12-02T00:44:00Z",
    updated_at: "2026-12-02T00:53:11Z",
  }]
  let statuses = write_doc(ctx, "statuses-late.json", rows)?
  let jobs: List[Any] = [backend_job()]
  let page = write_doc(ctx, "jobs.json", {total_count: 1, jobs: jobs})?
  let checks = empty_checks(ctx)?
  let required: List[Any] = [{context: "Backend", app: "github-actions"}, {context: "slow downstream", app: "github-actions"}]
  let required_file = write_doc(ctx, "required.json", required)?
  let raw = plain_raw(ctx, [page], checks, statuses, required_file, fp"{ctx.tmp}/evidence.json")
  let result = raw_collect(ctx, raw, [])?
  harness.succeeded("collect", result)?
  let evidence = evidence_of(raw)?
  harness.eq_bool("complete_run", harness.at_bool(evidence, ["complete_run"])?, true)?
  harness.check("wall_s is 600.0", harness.at_float(evidence, ["wall_s"])? == 600.0)?
  harness.eq_str("critical_gate", harness.at_str(evidence, ["critical_gate"])?, "slow downstream")?
  harness.finish(ctx)
}

proc test_same_context_different_apps_stay_distinct(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-distinct-apps")?
  let jobs: List[Any] = [backend_job()]
  let checks: List[Any] = [{
    id: 12,
    name: "Backend",
    head_sha: harness.SHA_A,
    status: "completed",
    conclusion: "failure",
    started_at: "2026-12-02T00:43:25Z",
    completed_at: "2026-12-02T00:45:20Z",
    app: {slug: "external-ci"},
  }]
  let required: List[Any] = [{context: "Backend", app: "github-actions"}, {context: "Backend", app: "external-ci"}]
  let evidence = collect_rows(ctx, jobs, checks, "100", [], required, null)?
  harness.eq_str("github-actions state", harness.at_str(evidence, ["gates", "Backend [github-actions]", "state"])?, "success")?
  harness.eq_str("external-ci state", harness.at_str(evidence, ["gates", "Backend [external-ci]", "state"])?, "failure")?
  harness.eq_bool("complete_run", harness.at_bool(evidence, ["complete_run"])?, false)?
  harness.finish(ctx)
}

proc test_skipped_constituent_tests_do_not_count_as_executed_work(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-skipped-tests")?
  let created = "2026-12-02T00:43:11Z"
  var skipped = harness.job_spec(10, "backend test (0)", harness.SHA_A, 100, created, created, created)
  skipped.conclusion = "skipped"
  let jobs: List[Any] = [
    harness.job_row(skipped),
    harness.job_row(harness.job_spec(11, "Backend", harness.SHA_A, 100, created, "2026-12-02T00:43:20Z", "2026-12-02T00:43:25Z")),
  ]
  let work = fp"{ctx.tmp}/work.json"
  harness.jwrite(work, harness.work_spec())?
  let evidence = collect_rows(ctx, jobs, [], "100", ["--expected-work", work.display()], null, null)?
  harness.eq_str("Backend state", harness.at_str(evidence, ["gates", "Backend", "state"])?, "success")?
  harness.eq_bool("complete_run", harness.at_bool(evidence, ["complete_run"])?, true)?
  harness.eq_json("work executed", harness.at(evidence, ["work", "executed"])?, false)?
  harness.eq_json("work missing", harness.at(evidence, ["work", "missing"])?, ["backend test (*): 0 of 1 expected instances succeeded (backend test (0) skipped)"])?
  harness.eq_json("readiness work_executed", harness.at(evidence, ["readiness", "work_executed"])?, false)?
  let unknown = collect_rows(ctx, jobs, [], "100", [], null, null)?
  harness.eq_json("unknown work executed", harness.at(unknown, ["work", "executed"])?, null)?
  harness.finish(ctx)
}

proc test_conditional_skip_satisfies_an_alternative(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-conditional-skip")?
  let work = fp"{ctx.tmp}/work.json"
  let alternative: List[Any] = ["backend migration tests", harness.family("backend test (*)", 3)]
  let wanted: List[Any] = [alternative]
  harness.jwrite(work, {jobs: wanted})?
  let out = fp"{ctx.tmp}/evidence.json"
  let result = sentry_collect(ctx, out, ["--expected-work", work.display()], sentry_defaults())?
  harness.succeeded("collect", result)?
  let evidence = harness.jread(out)?
  harness.eq_json("work executed", harness.at(evidence, ["work", "executed"])?, true)?
  harness.finish(ctx)
}

proc test_malformed_receipts_are_usage_errors(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-malformed")?
  let good = backend_job()
  let cases = [
    MalformedCase(name: "timestamp", row: harness.with_members(good, {created_at: "yesterday"})?, message: "invalid timestamp"),
    MalformedCase(name: "name", row: harness.with_members(good, {name: null})?, message: "lacks a job name"),
  ]
  for case in cases {
    let rows: List[Any] = [case.row]
    let result = collect_page(ctx, {total_count: 1, jobs: rows})?
    harness.exited("malformed " + case.name, result, 2)?
    harness.has("malformed " + case.name + " message", result.stderr, case.message)?
    harness.lacks("malformed " + case.name + " traceback", result.stderr, "Traceback")?
  }
  harness.finish(ctx)
}

proc test_jobs_without_a_total_are_incomplete(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-no-total")?
  let page: List[Any] = [backend_job()]
  let result = collect_page(ctx, page)?
  harness.succeeded("collect", result)?
  let evidence = harness.jread(fp"{ctx.tmp}/evidence.json")?
  let collection = harness.at_list(evidence, ["collections"])?[0]
  harness.eq_bool("collection complete", harness.at_bool(collection, ["complete"])?, false)?
  harness.eq_bool("complete_run", harness.at_bool(evidence, ["complete_run"])?, false)?
  harness.finish(ctx)
}

proc test_reserved_metric_override_is_rejected(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "collect-reserved-metric")?
  let metrics = write_doc(ctx, "metrics.json", {wall_s: 1})?
  let result = sentry_collect(ctx, fp"{ctx.tmp}/evidence.json", ["--metrics", metrics], sentry_defaults())?
  harness.exited("reserved metric", result, 2)?
  harness.has("reserved metric message", result.stderr, "wall_s")?
  harness.finish(ctx)
}

proc main_tests(suite: harness.Suite) -> Int {
  var failures = 0
  failures += harness.report("sentry backend run collects all required gates", test_sentry_backend_run_collects_all_required_gates(suite))
  failures += harness.report("missing page is incomplete not zero", test_missing_page_is_incomplete_not_zero(suite))
  failures += harness.report("duplicate page is rejected", test_duplicate_page_is_rejected(suite))
  failures += harness.report("mixed revision rows are rejected", test_mixed_revision_rows_are_rejected(suite))
  failures += harness.report("collect requires job receipts", test_collect_requires_job_receipts(suite))
  failures += harness.report("selectors must match receipts", test_selectors_must_match_receipts(suite))
  failures += harness.report("trigger after first job is rejected", test_trigger_after_first_job_is_rejected(suite))
  failures += harness.report("retries stay separate attempts", test_retries_stay_separate_attempts(suite))
  failures += harness.report("actions job and its check run are one observation", test_actions_job_and_its_check_run_are_one_observation(suite))
  failures += harness.report("pagination completeness is per run", test_pagination_completeness_is_per_run(suite))
  failures += harness.report("page spanning runs is rejected", test_page_spanning_runs_is_rejected(suite))
  failures += harness.report("missing external gate is unobserved", test_missing_external_gate_is_unobserved(suite))
  failures += harness.report("spoofed status cannot satisfy external gate", test_spoofed_status_cannot_satisfy_external_gate(suite))
  failures += harness.report("running check supersedes older success", test_running_check_supersedes_older_success(suite))
  failures += harness.report("queued check without start supersedes older success", test_queued_check_without_start_supersedes_older_success(suite))
  failures += harness.report("unordered queued status leaves gate unresolved", test_unordered_queued_status_leaves_gate_unresolved(suite))
  failures += harness.report("late status sets wall time", test_late_status_sets_wall_time(suite))
  failures += harness.report("same context different apps stay distinct", test_same_context_different_apps_stay_distinct(suite))
  failures += harness.report("skipped constituent tests do not count as executed work", test_skipped_constituent_tests_do_not_count_as_executed_work(suite))
  failures += harness.report("conditional skip satisfies an alternative", test_conditional_skip_satisfies_an_alternative(suite))
  failures += harness.report("malformed receipts are usage errors", test_malformed_receipts_are_usage_errors(suite))
  failures += harness.report("jobs without a total are incomplete", test_jobs_without_a_total_are_incomplete(suite))
  failures += harness.report("reserved metric override is rejected", test_reserved_metric_override_is_rejected(suite))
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
