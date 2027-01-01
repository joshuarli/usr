use ghapi
use harness
use jv
use stdlib.github

const FIXTURES_DIR = "tools/ci-campaign/tests"
const FETCH_RUN = 100
const FETCH_START = "2026-12-02T00:43:00Z"
const EXTERNAL_APP_ID = 66573

type Route = {key: Str, status: Int, headers: List[Str], body: Any}

proc fetch_job(id: Int, name: Str) -> Result[Map[Any], Error] {
  var spec = harness.job_spec(id, name, harness.SHA_A, FETCH_RUN, "2026-12-02T00:43:11Z", "2026-12-02T00:43:20Z", "2026-12-02T00:44:20Z")
  spec.id = id
  var row = harness.job_row(spec)
  row = row.set("runner_name", "runner-1")
  row = row.set("html_url", null)
  row = row.set("workflow_name", "backend")
  Ok(row)
}

pure check_run_node(database_id: Int, name: Str, app_id: Int, slug: Str) -> Map[Any] {
  {
    __typename: "CheckRun",
    databaseId: database_id,
    name: name,
    status: "COMPLETED",
    conclusion: "SUCCESS",
    startedAt: "2026-12-02T00:43:20Z",
    completedAt: "2026-12-02T00:45:00Z",
    detailsUrl: null,
    checkSuite: {databaseId: database_id + 1, app: {databaseId: app_id, slug: slug, name: slug}, workflowRun: null},
  }
}

pure rollup_reply(nodes: List[Any], total: Int, cursor: Str?) -> Map[Any] {
  let contexts: Map[Any] = {totalCount: total, pageInfo: {hasNextPage: cursor != null, endCursor: cursor}, nodes: nodes}
  {data: {repository: {object: {statusCheckRollup: {contexts: contexts}}}}}
}

proc github_routes(base: Str) -> Result[List[Route], Error] {
  event_routes(base, "pull_request")
}

proc event_routes(base: Str, event: Str) -> Result[List[Route], Error] {
  let jobs_path = f"repos/{harness.REPO}/actions/runs/{FETCH_RUN}/jobs"
  let second_page = f"repositories/1/actions/runs/{FETCH_RUN}/jobs?filter=all&per_page=100&page=2"
  let status: Map[Any] = {
    __typename: "StatusContext",
    context: "deploy",
    state: "ERROR",
    targetUrl: null,
    createdAt: "2026-12-02T00:43:30Z",
    updatedAt: "2026-12-02T00:44:00Z",
    creator: {__typename: "Bot", login: "deployer"},
  }
  let required_checks: List[Any] = [
    {context: "Backend", integration_id: 15368},
    {context: "getsentry / backend", integration_id: EXTERNAL_APP_ID},
    {context: "deploy"},
  ]
  let rule: Map[Any] = {
    type: "required_status_checks",
    ruleset_id: 9,
    ruleset_source_type: "Repository",
    parameters: {strict_required_status_checks_policy: false, required_status_checks: required_checks},
  }
  let first_nodes: List[Any] = [check_run_node(10, "Backend", 15368, "github-actions"), check_run_node(900, "getsentry / backend", EXTERNAL_APP_ID, "getsantry")]
  let second_nodes: List[Any] = [status]
  let pull_requests: List[Any] = [{number: 3, base: {ref: "stacked-base", sha: harness.SHA_B}, head: {ref: "feature", sha: harness.SHA_A}}]
  let first_jobs: List[Any] = [fetch_job(10, "Backend")?, fetch_job(11, "select tests")?]
  let second_jobs: List[Any] = [fetch_job(12, "backend test (1)")?]
  let repository: Map[Any] = {
    id: 1,
    name: "repo",
    full_name: harness.REPO,
    owner: {login: "example"},
    private: false,
    default_branch: "main",
    archived: false,
    fork: false,
    html_url: "https://github.invalid/" + harness.REPO,
  }
  let run_document: Map[Any] = {
    id: FETCH_RUN,
    name: "backend",
    workflow_id: 5,
    path: ".github/workflows/backend.yml",
    run_number: 7,
    run_attempt: 1,
    event: event,
    status: "completed",
    conclusion: "success",
    head_sha: harness.SHA_A,
    head_branch: "feature",
    created_at: FETCH_START,
    updated_at: "2026-12-02T00:46:00Z",
    run_started_at: FETCH_START,
    html_url: "https://github.invalid/run",
    url: harness.run_url(harness.REPO, FETCH_RUN),
    pull_requests: pull_requests,
  }
  let branch_document: Map[Any] = {
    name: "main",
    protected: true,
    protection: {enabled: false, required_status_checks: {enforcement_level: "off", contexts: [], checks: []}},
  }
  Ok([
    Route(key: "GET repos/" + harness.REPO, status: 200, headers: [], body: repository),
    Route(key: "GET repos/" + harness.REPO + "/actions/runs/" + f"{FETCH_RUN}", status: 200, headers: [], body: run_document),
    Route(key: "GET " + jobs_path + "?filter=all&per_page=100", status: 200, headers: ["Link: <" + base + "/" + second_page + ">; rel=\"next\""], body: {total_count: 3, jobs: first_jobs}),
    Route(key: "GET " + second_page, status: 200, headers: [], body: {total_count: 3, jobs: second_jobs}),
    Route(key: "POST graphql#None", status: 200, headers: [], body: rollup_reply(first_nodes, 3, "c1")),
    Route(key: "POST graphql#c1", status: 200, headers: [], body: rollup_reply(second_nodes, 3, null)),
    Route(key: "GET repos/" + harness.REPO + "/rules/branches/main?per_page=100", status: 200, headers: [], body: [rule]),
    Route(key: "GET repos/" + harness.REPO + "/branches/main", status: 200, headers: [], body: branch_document),
  ])
}

proc route_name(key: Str) -> Result[Str, Error] {
  Ok(regex.compile("[^A-Za-z0-9]")?.replace(key, with: "_"))
}

proc install_routes(directory: Path, routes: List[Route]) -> Result[Unit, Error] {
  let table = fp"{directory}/routes"
  table.mkdir(parents: true)?
  for route in routes {
    let name = route_name(route.key)?
    fp"{table}/{name}.status".write(f"{route.status}")?
    var header_text = ""
    for line in route.headers { header_text += line + "\n" }
    fp"{table}/{name}.headers".write(header_text)?
    fp"{table}/{name}.body".write(harness.jtext(route.body)?)?
  }
  Ok()
}

proc without_route(routes: List[Route], key: Str) -> List[Route] {
  [route for route in routes if route.key != key]
}

proc install_gh(ctx: harness.Ctx, routes: List[Route]) -> Result[Path, Error] {
  let bin = fp"{ctx.tmp}/bin"
  bin.mkdir(parents: true)?
  install_routes(bin, routes)?
  let gh = fp"{bin}/gh"
  gh.write(fp"{ctx.suite.root}/{FIXTURES_DIR}/fake_gh.sh".read_text()?)?
  gh.chmod(493)?
  Ok(bin)
}

proc fetch_args(out: Path, run_id: Str) -> List[Str] {
  ["fetch", "--repo", harness.REPO, "--run-id", run_id, "--out", out.display()]
}

proc fetch_with_gh(ctx: harness.Ctx, routes: List[Route]) -> Result[Path, Error] {
  let bin = install_gh(ctx, routes)?
  let out = fp"{ctx.tmp}/receipts.json"
  let result = harness.invoke_in(ctx.suite, ctx.tmp, fetch_args(out, f"{FETCH_RUN}"), {PATH: bin.display()})?
  harness.succeeded("fetch through gh", result)?
  Ok(out)
}

proc default_routes() -> Result[List[Route], Error] {
  github_routes("https://api.github.com")
}

proc collect_receipts(ctx: harness.Ctx, receipts: Path, extra: List[Str], head: Str) -> Result[harness.Cli, Error] {
  harness.invoke(ctx, ["collect", "--receipts", receipts.display(), "--scenario", "backend-selected", "--repo", harness.REPO, "--run-id", f"{FETCH_RUN}", "--head", head, "--out", f"{ctx.tmp}/evidence.json"] + extra)
}

proc evidence_of(ctx: harness.Ctx) -> Result[Any, Error] {
  harness.jread(fp"{ctx.tmp}/evidence.json")
}

proc test_fetch_through_gh_feeds_collect(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "fetch-gh")?
  let receipts = fetch_with_gh(ctx, default_routes()?)?
  let bundle = harness.jread(receipts)?
  harness.eq_str("transport", harness.at_str(bundle, ["transport"])?, "gh")?
  harness.eq_str("branch", harness.at_str(bundle, ["branch"])?, "main")?
  var ids: List[Int] = []
  for job in harness.at_list(bundle, ["jobs", "jobs"])? { ids = ids.push(harness.at_int(job, ["id"])?) }
  harness.eq_json("job ids", ids, [10, 11, 12])?
  harness.eq_int("rollup nodes", harness.at_list(bundle, ["rollup", "nodes"])?.len(), 3)?
  let requests = fp"{ctx.tmp}/bin/requests.log".read_text()?
  harness.lacks("requests avoid the stacked base", requests.replace("\n", with: " "), "stacked-base")?

  let result = collect_receipts(ctx, receipts, [], harness.SHA_A)?
  harness.succeeded("collect", result)?
  let evidence = evidence_of(ctx)?
  harness.eq_str("trigger", harness.at_str(evidence, ["trigger"])?, FETCH_START)?
  harness.eq_str("Backend via", harness.at_str(evidence, ["gates", "Backend", "via"])?, "actions")?
  harness.eq_str("external required_app", harness.at_str(evidence, ["gates", "getsentry / backend", "required_app"])?, "getsantry")?
  harness.eq_str("external state", harness.at_str(evidence, ["gates", "getsentry / backend", "state"])?, "success")?
  harness.eq_str("deploy state", harness.at_str(evidence, ["gates", "deploy", "state"])?, "failure")?
  harness.eq_json("failed", harness.at(evidence, ["failed"])?, ["deploy"])?
  harness.eq_bool("complete_run", harness.at_bool(evidence, ["complete_run"])?, false)?
  for item in harness.at_list(evidence, ["collections"])? {
    harness.check("collection complete", harness.at_bool(item, ["complete"])?)?
  }
  harness.finish(ctx)
}

proc test_merge_group(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "merge-group")?
  let bin = install_gh(ctx, event_routes("https://api.github.com", "merge_group")?)?
  let receipts = fp"{ctx.tmp}/group.json"
  let flags = fetch_args(receipts, f"{FETCH_RUN}")
  let missing = harness.invoke_in(suite, ctx.tmp, flags, {PATH: bin.display()})?
  harness.exited("unknown target", missing, 1)?
  harness.has("need explicit branch", missing.stderr, "merge_group requires --branch")?
  harness.check("no assumed rules", !receipts.exists()?)?
  harness.succeeded("fetch group", harness.invoke_in(suite, ctx.tmp, flags + ["--branch", "main"], {PATH: bin.display()})?)?
  let result = harness.invoke(ctx, ["inspect", "--receipts", receipts.display(), "--limit", "1"])?
  harness.succeeded("inspect group", result)?
  let output = fp"{ctx.tmp}/summary.json"
  output.write(result.stdout)?
  let report = harness.jread(output)?
  harness.eq_int("omitted", harness.at_int(report, ["omitted_successful_jobs"])?, 2)?
  harness.eq_json("combined jobs before display limit", harness.at(report, ["merge_group"])?, {
    combined_sha: harness.SHA_A, timed_jobs: 3, observed_job_seconds: 180.0,
  })?
  harness.finish(ctx)
}

proc test_shard_cost(suite: harness.Suite) {
  let ctx = harness.context(suite, "shard-spreads")?
  let receipts = fetch_with_gh(ctx, default_routes()?)?
  let bundle = harness.jread(receipts)?
  let run_doc = harness.at_map(bundle, ["run"])?.set("run_attempt", 2)
  let page = harness.at_map(bundle, ["jobs"])?
  let first = fetch_job(20, "Test shard native 1/2")?.set("run_attempt", 2).set("labels", ["x64", "linux"])
  let second = first.set("id", 21).set("name", "Test shard native 2/2").set("labels", ["linux", "x64"]).set("completed_at", "2026-12-02T00:46:10Z")
  let prior = first.set("run_attempt", 1).set("id", 10)
  let flags = ["inspect", "--receipts", receipts.display(), "--limit", "1"]
  let output = fp"{ctx.tmp}/summary.json"
  let complete = [second, first, prior]
  harness.edit_json(receipts, {run: run_doc, jobs: page.set("jobs", complete).set("total_count", complete.len())})
  let result = harness.invoke(ctx, flags)?
  harness.succeeded("inspect complete shards", result)
  output.write(result.stdout)
  let report = harness.jread(output)?
  harness.eq_int("one displayed job", harness.at_list(report, ["jobs"])?.len(), 1)
  harness.eq_json("same runner set", harness.at(report, ["shard_spreads"])?, [
    {family: "Test shard native", labels: ["linux", "x64"], jobs: 2, shortest_s: 60.0, longest_s: 170.0, spread_s: 110.0}
  ])
  for rows in [
    [second, prior], [first, first.set("id", 22)], [first, second, first.set("id", 23)],
    [first, second.set("labels", ["arm64"])], [first, second.set("labels", [])],
    [first, second.set("conclusion", "failure")], [first, second.set("conclusion", "timed_out")],
    [first, second.set("conclusion", "future_conclusion")], [first, second.set("status", "future_status")],
    [first, second.set("completed_at", "2026-12-02T00:42:01Z")],
    [first, second.set("name", "Test shard native 2/3")], [first, second.set("name", "Test shard rust 2/2")]
  ] {
    harness.edit_json(receipts, {jobs: page.set("jobs", rows).set("total_count", rows.len())})
    let probe = harness.invoke(ctx, flags)?
    harness.succeeded("inspect incomparable shards", probe)
    output.write(probe.stdout)
    harness.eq_json("no comparison", harness.at(harness.jread(output)?, ["shard_spreads"])?, [])
  }
  harness.finish(ctx)
}

pure repeat_step(name: Str, number: Int, start: Str?, end: Str?) -> Map[Any] {
  {name, number, status: "completed", conclusion: "success", started_at: start, completed_at: end}
}

proc test_repeated_steps(suite: harness.Suite) {
  let ctx = harness.context(suite, "repeated-steps")?
  let receipts = fetch_with_gh(ctx, default_routes()?)?
  let bundle = harness.jread(receipts)?
  let run_doc = harness.at_map(bundle, ["run"])?.set("run_attempt", 2)
  let page = harness.at_map(bundle, ["jobs"])?
  let start = "2026-12-02T00:43:20Z"
  let first_steps = [
    repeat_step("Compile", 1, start, "2026-12-02T00:43:30Z"),
    repeat_step("Alpha", 2, start, "2026-12-02T00:43:25Z"),
    repeat_step("Beta", 3, start, "2026-12-02T00:43:24Z"),
    repeat_step("", 4, start, "2026-12-02T00:43:25Z"),
    repeat_step("Zero", 5, start, start),
    repeat_step("Backwards", 6, "2026-12-02T00:43:30Z", start),
    repeat_step("Outside", 7, "2026-12-02T00:43:19Z", "2026-12-02T00:43:25Z"),
    repeat_step("Late", 8, start, "2026-12-02T00:44:21Z"),
    repeat_step("Missing", 9, null, "2026-12-02T00:43:25Z"),
    repeat_step("Failed", 10, start, "2026-12-02T00:43:25Z").set("conclusion", "failure"),
    repeat_step("Incomplete", 11, start, "2026-12-02T00:43:25Z").set("status", "in_progress"),
    repeat_step("Malformed", 12, "bad", "2026-12-02T00:43:25Z"),
    repeat_step("Unknown", 13, start, "2026-12-02T00:43:25Z").set("status", "unexpected"),
    repeat_step("Unresolved", 14, start, "2026-12-02T00:43:25Z").set("conclusion", "unexpected"),
  ]
  let second_steps = [
    repeat_step("Compile", 1, start, "2026-12-02T00:43:32Z"),
    repeat_step("Alpha", 2, start, "2026-12-02T00:43:25Z"),
    repeat_step("Beta", 3, start, "2026-12-02T00:43:26Z"),
    @first_steps[3..],
  ]
  let first = (fetch_job(20, "Test shard native 1/2")?).set("run_attempt", 2).set("labels", ["x64", "linux"]).set("steps", first_steps)
  let second = first.set("id", 21).set("name", "Test shard native 2/2").set("labels", ["linux", "x64"]).set("steps", second_steps)
  let ambiguous = first.set("id", 22).set("steps", [first_steps[0], first_steps[0].set("number", 2).set("conclusion", "failure")])
  let prior = first.set("id", 23).set("run_attempt", 1)
  let failed = first.set("id", 24).set("conclusion", "failure")
  let incomplete = first.set("id", 25).set("status", "in_progress")
  let bad_job = first.set("id", 26).set("completed_at", "2026-12-02T00:43:19Z")
  let bad_labels = first.set("id", 27).set("labels", [""])
  let bad_labels_other = bad_labels.set("id", 28)
  let no_labels = first.set("id", 29).set("labels", [])
  let no_labels_other = no_labels.set("id", 30)
  let no_start = first.set("id", 31).set("started_at", null)
  let no_conclusion = first.set("id", 32).set("conclusion", null)
  let arm = first.set("id", 40).set("labels", ["linux", "arm64"]).set("steps", [repeat_step("Compile", 1, start, "2026-12-02T00:43:31Z")])
  let arm_other = arm.set("id", 41).set("labels", ["arm64", "linux"])
  let rows = [arm_other, second, failed, ambiguous, prior, arm, bad_labels, no_labels, no_start, no_conclusion,
    first, bad_job, incomplete, bad_labels_other, no_labels_other]
  harness.edit_json(receipts, {run: run_doc, jobs: page.set("jobs", rows).set("total_count", rows.len())})
  let result = harness.invoke(ctx, ["inspect", "--receipts", receipts.display(), "--limit", "1"])?
  harness.succeeded("inspect repeated steps", result)
  let report = harness.jparse(result.stdout)?
  assert harness.at_int(report, ["omitted_successful_jobs"])? > 0
  harness.eq_json("all eligible repeated steps before limit", harness.at(report, ["repeated_steps"])?, [
    {name: "Compile", labels: ["arm64", "linux"], job_ids: [40, 41], observed_s: 22.0},
    {name: "Compile", labels: ["linux", "x64"], job_ids: [20, 21], observed_s: 22.0},
    {name: "Alpha", labels: ["linux", "x64"], job_ids: [20, 21], observed_s: 10.0},
    {name: "Beta", labels: ["linux", "x64"], job_ids: [20, 21], observed_s: 10.0},
  ])
  let old = harness.invoke(ctx, ["inspect", "--receipts", receipts.display(), "--attempt", "1"])?
  harness.succeeded("inspect prior attempt", old)
  harness.eq_json("one prior job is not repeated", harness.at(harness.jparse(old.stdout)?, ["repeated_steps"])?, [])
  harness.finish(ctx)
}

proc test_unassigned_cancellations(suite: harness.Suite) {
  let ctx = harness.context(suite, "unassigned-cancellations")?
  let receipts = fetch_with_gh(ctx, default_routes()?)?
  let bundle = harness.jread(receipts)?
  let run_doc = harness.at_map(bundle, ["run"])?.set("run_attempt", 2).set("event", "merge_group")
  let page = harness.at_map(bundle, ["jobs"])?
  let seed = (fetch_job(30, "unassigned")?).set("run_attempt", 2).set("conclusion", "cancelled").set("runner_id", 0).set("runner_name", null).set("steps", []).set("created_at", "2026-12-30T05:00:27Z").set("started_at", "2026-12-30T05:00:27Z").set("completed_at", "2026-12-30T05:30:15Z")
  let second = seed.set("id", 31).set("conclusion", "canceled").set("runner_name", "")
  let assigned = seed.set("id", 32).set("runner_id", 42).set("runner_name", "runner")
  let legacy = seed.set("id", 33).set("runner_id", null)
  let invalid_time = seed.set("id", 34).set("completed_at", "bad")
  let prior = fetch_job(10, "prior")?
  let rows = [seed, second, assigned, legacy, invalid_time, prior]
  harness.edit_json(receipts, {run: run_doc, jobs: page.set("jobs", rows).set("total_count", rows.len())})
  let flags = ["inspect", "--receipts", receipts.display(), "--limit", "1"]
  let result = harness.invoke(ctx, [@flags, "--handoff", "30:32", "--handoff", "32:31"])?
  harness.succeeded("inspect cancellations", result)
  let output = fp"{ctx.tmp}/summary.json"
  output.write(result.stdout)
  let report = harness.jread(output)?
  harness.eq_json("attempt cost", harness.at(report, ["attempt_cost"])?, {timed_jobs: 2, observed_job_seconds: 3576.0, failed_job_seconds: 0.0, cancelled_job_seconds: 3576.0, unassigned_cancellations: 3})
  harness.eq_json("merge group excludes unassigned", harness.at(report, ["merge_group"])?, {combined_sha: harness.SHA_A, timed_jobs: 2, observed_job_seconds: 3576.0})
  let seen = harness.at_list(report, ["jobs"])?
  var found = 0
  for job in seen {
    let id = harness.at_int(job, ["id"])?
    if id == 30 or id == 31 {
      harness.eq_json("no execution", harness.at(job, ["duration_s"])?, null)
      harness.eq_json("no start wait", harness.at(job, ["job_created_to_started_s"])?, null)
      harness.eq_json("cancellation wait", harness.at(job, ["job_created_to_cancelled_s"])?, 1788.0)
      found += 1
    }
    if id == 34 { harness.eq_json("invalid cancellation time", harness.at(job, ["job_created_to_cancelled_s"])?, null) }
  }
  harness.eq_int("both spellings", found, 2)
  for handoff in harness.at_list(report, ["handoffs"])? { harness.eq_json("unassigned handoff", harness.at(handoff, ["end_to_start_s"])?, null) }
  var missing_name: Map[Any] = {}
  var missing_steps: Map[Any] = {}
  var missing_runner: Map[Any] = {}
  for key in seed.keys() {
    if key != "runner_name" { missing_name = missing_name.set(key, jv.member(seed, key)) }
    if key != "steps" { missing_steps = missing_steps.set(key, jv.member(seed, key)) }
    if key != "runner_id" { missing_runner = missing_runner.set(key, jv.member(seed, key)) }
  }
  for control in [
    missing_steps, missing_runner,
    seed.set("runner_name", "runner"),
    seed.set("steps", [{name: "setup", number: 1, status: "completed", conclusion: "success", started_at: null, completed_at: null}]),
    seed.set("started_at", "2026-12-30T05:00:28Z"),
    seed.set("conclusion", "failure"),
  ] {
    harness.edit_json(receipts, {jobs: page.set("jobs", [control]).set("total_count", 1)})
    let checked = harness.invoke(ctx, flags)?
    harness.succeeded("negative control", checked)
    output.write(checked.stdout)
    let control_report = harness.jread(output)?
    harness.eq_int("not proven unassigned", harness.at_int(control_report, ["attempt_cost", "unassigned_cancellations"])?, 0)
    harness.eq_int("control timed", harness.at_int(control_report, ["attempt_cost", "timed_jobs"])?, 1)
  }
  harness.edit_json(receipts, {jobs: page.set("jobs", [missing_name]).set("total_count", 1)})
  harness.exited("missing required runner name", harness.invoke(ctx, flags)?, 2)
  harness.edit_json(receipts, {jobs: page.set("jobs", rows).set("total_count", rows.len())})
  let old = harness.invoke(ctx, [@flags, "--attempt", "1"])?
  harness.succeeded("old attempt", old)
  output.write(old.stdout)
  harness.eq_json("prior attempt cost", harness.at(harness.jread(output)?, ["attempt_cost"])?, {timed_jobs: 1, observed_job_seconds: 60.0, failed_job_seconds: 0.0, cancelled_job_seconds: 0.0, unassigned_cancellations: 0})
  harness.finish(ctx)
}

proc test_inspect_provider_choices(suite: harness.Suite) {
  let ctx = harness.context(suite, "inspect-provider-choices")?
  let receipts = fetch_with_gh(ctx, default_routes()?)?
  let bundle = harness.jread(receipts)?
  let page = harness.at_map(bundle, ["jobs"])?
  let seed = fetch_job(50, "choice")?
  let rows = [
    seed, seed.set("id", 51).set("conclusion", "failure"),
    seed.set("id", 52).set("conclusion", "timed_out"),
    seed.set("id", 53).set("conclusion", "cancelled"),
    seed.set("id", 54).set("conclusion", "canceled"),
    seed.set("id", 55).set("conclusion", "future_conclusion"),
    seed.set("id", 56).set("conclusion", null),
    seed.set("id", 57).set("conclusion", "skipped"),
    seed.set("id", 58).set("status", "future_status"),
    seed.set("id", 60).set("status", "in_progress").set("conclusion", null).set("started_at", "2026-12-02T00:45:00Z"),
    seed.set("id", 61).set("status", "queued"),
    seed.set("id", 62).set("status", "waiting"),
    seed.set("id", 63).set("status", "pending"),
    seed.set("id", 64).set("status", "requested"),
  ]
  harness.edit_json(receipts, {jobs: page.set("jobs", rows).set("total_count", rows.len()), fetched_at: "2026-12-02T00:50:00Z"})
  let result = harness.invoke(ctx, ["inspect", "--receipts", receipts.display(), "--limit", "1", "--handoff", "55:60", "--handoff", "58:60", "--handoff", "55:58", "--handoff", "57:60"])?
  harness.succeeded("inspect provider choices", result)
  let output = fp"{ctx.tmp}/choices.json"
  output.write(result.stdout)
  let report = harness.jread(output)?
  harness.eq_json("failure and cancellation buckets", harness.at(report, ["attempt_cost"])?, {timed_jobs: 7, observed_job_seconds: 420.0, failed_job_seconds: 120.0, cancelled_job_seconds: 120.0, unassigned_cancellations: 0})
  let handoffs = harness.at_list(report, ["handoffs"])?
  harness.eq_json("unknown conclusion retains handoff semantics", harness.at(handoffs[0], ["end_to_start_s"])?, 40.0)
  for handoff in handoffs[1..] { harness.eq_json("unknown status and skipped handoffs", harness.at(handoff, ["end_to_start_s"])?, null) }
  var checked_choices = 0
  for job in harness.at_list(report, ["jobs"])? {
    let id = harness.at_int(job, ["id"])?
    if id == 55 or id == 56 or id == 58 or id >= 61 { checked_choices += 1 }
    if id == 55 or id == 56 {
      harness.eq_json("unknown conclusion timed", harness.at(job, ["duration_s"])?, 60.0)
      harness.eq_json("raw conclusion preserved", harness.at(job, ["conclusion"])?, if id == 55 { "future_conclusion" } else { null })
    }
    if id == 58 {
      harness.eq_json("unknown status not timed", harness.at(job, ["duration_s"])?, null)
      harness.eq_json("unknown status not waiting", harness.at(job, ["waiting_as_of_receipt_s"])?, null)
      harness.eq_json("unknown status retains start interval", harness.at(job, ["job_created_to_started_s"])?, 9.0)
      harness.eq_json("raw status preserved", harness.at(job, ["status"])?, "future_status")
    }
    if id >= 61 {
      harness.eq_json("waiting has no start interval", harness.at(job, ["job_created_to_started_s"])?, null)
      harness.eq_json("waiting age", harness.at(job, ["waiting_as_of_receipt_s"])?, 409.0)
    }
  }
  harness.eq_int("all unknown and waiting choices retained", checked_choices, 7)
  harness.edit_json(receipts, {jobs: page.set("jobs", [seed.set("status", null)]).set("total_count", 1)})
  harness.exited("null status is an invalid receipt", harness.invoke(ctx, ["inspect", "--receipts", receipts.display()])?, 2)
  let backend = fetch_job(10, "Backend")?
  let other_jobs = [fetch_job(11, "select tests")?, fetch_job(12, "backend test (1)")?]
  for choice in [
    {status: "future_status", conclusion: "success", verdict: "running"},
    {status: "completed", conclusion: "future_conclusion", verdict: "running"},
    {status: "completed", conclusion: "timed_out", verdict: "timed_out"},
  ] {
    let gate_job = backend.set("status", choice.status).set("conclusion", choice.conclusion)
    harness.edit_json(receipts, {jobs: page.set("jobs", [gate_job, @other_jobs]).set("total_count", 3)})
    harness.succeeded("collect raw provider choice", collect_receipts(ctx, receipts, [], harness.SHA_A)?)
    let evidence = evidence_of(ctx)?
    harness.eq_str("gate verdict unchanged", harness.at_str(evidence, ["gates", "Backend", "state"])?, choice.verdict)
    let observations = harness.at_list(evidence, ["gates", "Backend", "observations"])?
    harness.eq_int("one action observation", observations.len(), 1)
    harness.eq_str("gate raw status", harness.at_str(observations[0], ["state"])?, choice.status)
    harness.eq_str("gate raw conclusion", harness.at_str(observations[0], ["conclusion"])?, choice.conclusion)
  }
  harness.finish(ctx)
}

proc test_inspect_uses_saved_attempt_without_gate_policy(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "inspect-receipt")?
  let receipts = fetch_with_gh(ctx, default_routes()?)?
  let bundle = harness.jread(receipts)?
  let run_doc = harness.at_map(bundle, ["run"])?.set("run_attempt", 2)
  let page = harness.at_map(bundle, ["jobs"])?
  let seed = (fetch_job(20, "rerun")?).set("run_attempt", 2)
  let other = seed.set("id", 21).set("name", "same duration")
  let broken = seed.set("id", 22).set("name", "failed").set("conclusion", "failure")
  let skipped = seed.set("id", 23).set("name", "skipped").set("conclusion", "skipped")
  let pending = seed.set("id", 24).set("name", "in flight").set("status", "in_progress").set("conclusion", null).set("completed_at", null)
  # GitHub can supply a placeholder started_at for a queued job. Its current wait is
  # right-censored at the observation, not a completed creation-to-start interval.
  let queued = seed.set("id", 25).set("name", "Build the Linux test products (xsh)").set("status", "queued").set("conclusion", null).set("started_at", "2026-12-02T00:43:11Z").set("completed_at", null)
  let canceled = seed.set("id", 26).set("name", "canceled relevant gate").set("conclusion", "cancelled")
  let prior = fetch_job(10, "old attempt")?
  let jobs = page.set("total_count", 8).set("jobs", [other, pending, queued, skipped, prior, broken, seed, canceled])
  harness.edit_json(receipts, {run: run_doc, jobs: jobs, rules: [], fetched_at: "2026-12-02T00:50:00Z"})?
  let flags = ["inspect", "--receipts", receipts.display(), "--limit", "1"]
  let result = harness.invoke(ctx, flags)?
  harness.succeeded("inspect receipt", result)?
  let output = fp"{ctx.tmp}/summary.json"
  output.write(result.stdout)?
  let report = harness.jread(output)?
  harness.eq_int("attempt", harness.at_int(report, ["run_attempt"])?, 2)?
  harness.check("ordinary run", jv.member(harness.at_map(report, [])?, "merge_group") == null)?
  harness.eq_int("observed", harness.at_int(report, ["observed_jobs"])?, 7)?
  harness.eq_int("omitted", harness.at_int(report, ["omitted_successful_jobs"])?, 1)?
  harness.eq_json("ordinary attempt cost before limit", harness.at(report, ["attempt_cost"])?, {timed_jobs: 4, observed_job_seconds: 240.0, failed_job_seconds: 60.0, cancelled_job_seconds: 60.0, unassigned_cancellations: 0})
  let seen = harness.at_list(report, ["jobs"])?
  var ids: List[Int] = []
  for job in seen { ids = ids.push(harness.at_int(job, ["id"])?) }
  harness.eq_json("sorted, cap, preserve abnormal", ids, [20, 22, 26, 23, 24, 25])?
  harness.eq_json("execution seconds", harness.at(seen[0], ["duration_s"])?, 60.0)?
  harness.eq_json("job-created wait seconds", harness.at(seen[0], ["job_created_to_started_s"])?, 9.0)?
  harness.eq_json("skipped time unknown", harness.at(seen[3], ["duration_s"])?, null)?
  harness.eq_json("in-flight time unknown", harness.at(seen[4], ["duration_s"])?, null)?
  harness.eq_json("in-flight wait known", harness.at(seen[4], ["job_created_to_started_s"])?, 9.0)
  harness.eq_json("in-flight observed run age", harness.at(seen[4], ["running_as_of_receipt_s"])?, 400.0)
  harness.eq_json("queued placeholder is not a start", harness.at(seen[5], ["job_created_to_started_s"])?, null)
  harness.eq_json("queued observed wait age", harness.at(seen[5], ["waiting_as_of_receipt_s"])?, 409.0)
  harness.eq_json("queued is not running", harness.at(seen[5], ["running_as_of_receipt_s"])?, null)
  harness.eq_json("canceled gate remains canceled", harness.at(seen[2], ["conclusion"])?, "cancelled")
  harness.eq_json("canceled is not waiting", harness.at(seen[2], ["waiting_as_of_receipt_s"])?, null)
  for bad_observation in ["2026-12-02T00:42:00Z", "unreadable"] {
    harness.edit_json(receipts, {fetched_at: bad_observation})
    let stale = harness.invoke(ctx, flags)?
    harness.succeeded("inspect untrustworthy observation time", stale)
    output.write(stale.stdout)
    let stale_jobs = harness.at_list(harness.jread(output)?, ["jobs"])?
    harness.eq_json("stale running age unknown", harness.at(stale_jobs[4], ["running_as_of_receipt_s"])?, null)
    harness.eq_json("stale waiting age unknown", harness.at(stale_jobs[5], ["waiting_as_of_receipt_s"])?, null)
  }
  let impossible = pending.set("started_at", "2026-12-02T00:43:10Z")
  harness.edit_json(receipts, {fetched_at: "2026-12-02T00:50:00Z", jobs: jobs.set("jobs", [other, impossible, queued, skipped, prior, broken, seed, canceled])})
  let inconsistent = harness.invoke(ctx, flags)?
  harness.succeeded("inspect impossible start", inconsistent)
  output.write(inconsistent.stdout)
  let inconsistent_jobs = harness.at_list(harness.jread(output)?, ["jobs"])?
  harness.eq_json("start before creation wait unknown", harness.at(inconsistent_jobs[4], ["job_created_to_started_s"])?, null)
  harness.eq_json("start before creation running age unknown", harness.at(inconsistent_jobs[4], ["running_as_of_receipt_s"])?, null)
  let later = other.set("started_at", "2026-12-02T00:45:00Z").set("completed_at", "2026-12-02T00:46:00Z")
  harness.edit_json(receipts, {jobs: jobs.set("jobs", [later, pending, queued, skipped, prior, broken, seed, canceled])})
  let log = fp"{suite.root}/tools/ci-campaign/tests/fixtures/cache-restore.log"
  let logged = harness.invoke(ctx, [@flags, "--job-log", "20=" + log.display(), "--handoff", "20:21", "--handoff", "20:25", "--handoff", "21:20"])?
  harness.succeeded("cache receipt and handoffs", logged)
  output.write(logged.stdout)
  let extended = harness.jread(output)?
  let restores = harness.at_list(extended, ["cache_logs"])?
  harness.eq_int("cache job", harness.at_int(restores[0], ["job_id"])?, 20)
  let hits = harness.at_list(restores[0], ["cache_restores"])?
  harness.eq_int("two cache hits", hits.len(), 2)
  harness.eq_json("tool bytes", harness.at(hits[0], ["archive_bytes"])?, 65890407)
  harness.eq_json("Forge bytes", harness.at(hits[1], ["archive_bytes"])?, 6953399970)
  harness.eq_json("Forge kind", harness.at(hits[1], ["hit_kind"])?, "restore_key")
  harness.eq_json("Forge download", harness.at(hits[1], ["download_s"])?, 156.723466)
  harness.eq_json("Forge extraction", harness.at(hits[1], ["extract_s"])?, 64.247892)
  harness.eq_json("Forge total restore", harness.at(hits[1], ["restore_s"])?, 220.971358)
  let handoffs = harness.at_list(extended, ["handoffs"])?
  harness.eq_json("producer end to start", harness.at(handoffs[0], ["end_to_start_s"])?, 40.0)
  harness.eq_json("queued placeholder", harness.at(handoffs[1], ["end_to_start_s"])?, null)
  harness.eq_json("overlap", harness.at(handoffs[2], ["end_to_start_s"])?, null)
  let partial_log = fp"{ctx.tmp}/partial.log"
  let actual = log.read_text()?
  for incomplete_text in [
    actual.replace("Cache restored successfully", with: "omitted"),
    actual.replace("Cache restored from key:", with: "omitted terminal:"),
    actual.replace("2026-12-23T20:23:36.5627970Z", with: "2026-99-23T20:23:36.5627970Z").replace("2026-12-23T20:23:40.6107394Z", with: "2026-99-23T20:23:40.6107394Z"),
    actual.replace("2026-12-23T20:23:38.8460693Z Cache restored successfully", with: "2026-12-23T20:23:38.8460693Z Cache restored successfully\n2026-12-23T20:23:38.8460693Z Cache restored successfully").replace("2026-12-23T20:27:21.5820979Z Cache restored successfully", with: "2026-12-23T20:27:21.5820979Z Cache restored successfully\n2026-12-23T20:27:21.5820979Z Cache restored successfully"),
    actual.replace("65890407 B", with: "65890408 B").replace("6953399970 B", with: "6953399971 B"),
    actual.replace("Cache restored from key: ", with: "Cache restored from key: wrong-"),
    actual.replace("2026-12-23T20:23:38.8460693Z", with: "2026-12-23T20:23:38.1750146Z").replace("2026-12-23T20:27:21.5820979Z", with: "2026-12-23T20:26:17.3365049Z"),
    actual.replace("2026-12-23T20:27:21.5820979Z", with: "2026-12-23T20:26:17.3350000Z").replace("2026-12-23T20:23:38.8460693Z", with: "2026-12-23T20:23:38.1749000Z"),
  ] {
    partial_log.write(incomplete_text)
    let incomplete = harness.invoke(ctx, [@flags, "--job-log", "20=" + partial_log.display()])?
    harness.succeeded("incomplete cache log", incomplete)
    output.write(incomplete.stdout)
    let partial_logs = harness.at_list(harness.jread(output)?, ["cache_logs"])?
    let partial_hits = harness.at_list(partial_logs[0], ["cache_restores"])?
    harness.eq_int("preserve incomplete hit observations", partial_hits.len(), 2)
    for hit in partial_hits {
      harness.eq_json("incomplete archive bytes", harness.at(hit, ["archive_bytes"])?, null)
      harness.eq_json("incomplete restore", harness.at(hit, ["restore_s"])?, null)
    }
  }
  let first_line = actual.split("\n")[0]
  let first_hit = first_line + "\n" + first_line + "\n" + actual.split("\n", 1)[1]
  partial_log.write(first_hit)
  let overlapping = harness.invoke(ctx, [@flags, "--job-log", "20=" + partial_log.display()])?
  harness.succeeded("overlapping same-key hits are ambiguous", overlapping)
  output.write(overlapping.stdout)
  let overlap_logs = harness.at_list(harness.jread(output)?, ["cache_logs"])?
  let overlap_hits = harness.at_list(overlap_logs[0], ["cache_restores"])?
  harness.eq_int("overlapping hits preserved", overlap_hits.len(), 3)
  harness.eq_json("first overlapping hit unknown", harness.at(overlap_hits[0], ["restore_s"])?, null)
  harness.eq_json("second overlapping hit unknown", harness.at(overlap_hits[1], ["restore_s"])?, null)
  harness.eq_json("independent later hit known", harness.at(overlap_hits[2], ["restore_s"])?, 220.971358)
  partial_log.write("2026-12-23T20:23:36.5627970Z Cache not found for input keys: missed\n")
  let repeated = harness.invoke(ctx, [@flags, "--job-log", "20=" + log.display(), "--job-log", "21=" + partial_log.display()])?
  harness.succeeded("repeatable logs; no observed hit", repeated)
  output.write(repeated.stdout)
  let repeated_logs = harness.at_list(harness.jread(output)?, ["cache_logs"])?
  harness.eq_int("two specified job logs", repeated_logs.len(), 2)
  harness.eq_json("miss not a hit", harness.at(repeated_logs[1], ["cache_restores"])?, [])
  let duplicate = harness.invoke(ctx, [@flags, "--job-log", "20=" + log.display(), "--job-log", "20=" + partial_log.display()])?
  harness.exited("duplicate job log", duplicate, 2)
  let wrong_attempt = harness.invoke(ctx, [@flags, "--job-log", "10=" + log.display()])?
  harness.exited("wrong attempt job", wrong_attempt, 2)
  for invalid_pair in ["20", "20:20", "20:10"] {
    let rejected = harness.invoke(ctx, [@flags, "--handoff", invalid_pair])?
    harness.exited("invalid handoff", rejected, 2)
  }
  harness.edit_json(receipts, {jobs: jobs})
  let previous = harness.invoke(ctx, flags + ["--attempt", "1"])?
  harness.succeeded("inspect prior attempt", previous)?
  harness.has("prior observation", previous.stdout, "old attempt")?
  harness.lacks("no later jobs", previous.stdout, "same duration")?
  harness.edit_json(receipts, {jobs: jobs.set("total_count", 9)})?
  let partial = harness.invoke(ctx, flags)?
  harness.exited("partial receipt", partial, 2)?
  harness.has("partial reason", partial.stderr, "incomplete jobs receipt")?
  harness.edit_json(receipts, {jobs: jobs, head_sha: harness.SHA_B})?
  let mismatch = harness.invoke(ctx, flags)?
  harness.exited("mismatched head", mismatch, 2)?
  harness.has("mismatch reason", mismatch.stderr, "does not match its run metadata")?
  harness.finish(ctx)
}

## Start the fake GitHub server over a directory; the caller ends its process group.
proc start_fake_server(suite: harness.Suite, ctx: harness.Ctx, server_dir: Path) -> Result[ProcessHandle, Error] {
  server_dir.mkdir(parents: true)?
  let script = f"{suite.root}/{FIXTURES_DIR}/fake_github_server.xsh"
  let server = spawn process.command_argv(suite.xsh, [suite.xsh, script, server_dir], stdin: p"/dev/null", stdout: fp"{ctx.tmp}/server.out", stderr: fp"{ctx.tmp}/server.err", new_session: true)?
  Ok(server)
}

proc fake_server_port(ctx: harness.Ctx, server_dir: Path) -> Result[Int, Error] {
  let port_file = fp"{server_dir}/port"
  for attempt in range(600) {
    if port_file.exists()? { return Ok(port_file.read_text()? as Int) }
    time.sleep(50ms)?
  }
  let errors = fp"{ctx.tmp}/server.err".read_text() ?? ""
  Err(harness.failure("the fake server never listened: " + errors))
}

proc response_of(connection: TcpConnection) -> Result[Str, Error] {
  connection.send(bytes.from_text("GET /absent HTTP/1.1\r\nHost: fake\r\n\r\n"))?
  var got = b""
  while true {
    let piece = connection.recv(65536, timeout: 30s)?
    break when piece.is_empty()
    got = bytes.concat([got, piece])
  }
  Ok(got.utf8()?)
}

proc test_fake_server_accepts_while_serving(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "fake-server")?
  let server_dir = fp"{ctx.tmp}/server"
  let server = start_fake_server(suite, ctx, server_dir)?
  defer { let _ = process.kill_group(server.pid, "TERM") }
  let port = fake_server_port(ctx, server_dir)?
  let first = net.connect("127.0.0.1", port)?
  let second = net.connect("127.0.0.1", port)?
  harness.has("first response", response_of(first)?, "HTTP/1.1 404")?
  harness.has("second response", response_of(second)?, "HTTP/1.1 404")?
  harness.finish(ctx)
}

proc test_direct_http_boundaries(suite: harness.Suite) {
  let ctx = harness.context(suite, "direct-http")?
  let dir = ctx.tmp / "server"
  let server = start_fake_server(suite, ctx, dir)?
  defer { let _ = process.kill_group(server.pid, "TERM") }
  let base = f"http://127.0.0.1:{fake_server_port(ctx, dir)?}/api/v3"
  install_routes(dir, [
    Route(key: "POST unavailable", status: 503, headers: ["Retry-After: 0"], body: {}),
    Route(key: "GET moved", status: 302, headers: [f"Location: {base}/redirected"], body: {}),
  ])
  let client = ghapi.client_for(ghapi.Transport(kind: .Http, executable: "", host: "127.0.0.1", token: "fixture", api_url: base))
  assert ghapi.request(client, "POST", "interrupted", "{}") is Err(_)
  assert (dir / "requests.log").read_lines()?.len() == 1
  let unavailable = ghapi.request(client, "POST", "unavailable", "{}")?
  assert unavailable.status == 503 and unavailable.headers.get("retry-after")? == "0"
  assert (dir / "requests.log").read_lines()?.len() == 2
  assert ghapi.request(client, "GET", "moved", null) is Err(github.GithubError.Permanent {..})
  let requests = (dir / "requests.log").read_lines()?
  assert [line.split("\t")[0] for line in requests] == ["POST interrupted", "POST unavailable", "GET moved"]
  let bin = install_gh(ctx, [Route(key: "POST unavailable", status: 503, headers: ["Retry-After: 0"], body: {})])?
  let account = ghapi.client_for(ghapi.Transport(
    kind: .GhCli, executable: (bin / "gh").display(), host: "github.com", token: null, api_url: github.API_URL,
  ))
  assert ghapi.request(account, "POST", "unavailable", "{}")?.status == 503
  assert (bin / "requests.log").read_lines()? == ["POST unavailable"]
  harness.finish(ctx)
}

proc fetch_over_http(suite: harness.Suite, name: Str, prefix: Str) -> Result[Unit, Error] {
  let ctx = harness.context(suite, name)?
  let server_dir = fp"{ctx.tmp}/server"
  let server = start_fake_server(suite, ctx, server_dir)?
  defer { let _ = process.kill_group(server.pid, "TERM") }
  let base = f"http://127.0.0.1:{fake_server_port(ctx, server_dir)?}{prefix}"
  install_routes(server_dir, github_routes(base)?)?
  let path = if prefix == "" { install_gh(ctx, [])? } else { server_dir }
  let out = fp"{ctx.tmp}/receipts.json"
  let result = harness.invoke_in(suite, ctx.tmp, fetch_args(out, f"{FETCH_RUN}"), {PATH: path.display(), GITHUB_API_URL: base, GH_TOKEN: "github-token", GH_ENTERPRISE_TOKEN: "test-token"})?
  harness.succeeded("fetch over http", result)?
  harness.eq_str("transport", harness.at_str(harness.jread(out)?, ["transport"])?, "http")?
  var tokens: List[Str] = []
  for line in fp"{server_dir}/requests.log".read_text()?.lines() {
    let parts = line.split("\t")
    let seen = if parts.len() > 1 { parts[1] } else { "" }
    if !(seen in tokens) { tokens = tokens.push(seen) }
  }
  harness.eq_json("tokens", tokens, ["Bearer test-token"])?
  let gh_dir = fp"{ctx.tmp}/gh"
  gh_dir.mkdir(parents: true)?
  let gh_ctx = harness.Ctx(suite: suite, tmp: gh_dir, record: fp"{gh_dir}/campaign.json")
  let gh_bundle = harness.jread(fetch_with_gh(gh_ctx, default_routes()?)?)?
  let http_bundle = harness.jread(out)?
  let gh_table = jv.as_object(gh_bundle, "gh bundle")?
  let http_table = jv.as_object(http_bundle, "http bundle")?
  for name in gh_table.keys() {
    if name == "transport" or name == "fetched_at" { continue }
    harness.check("http bundle has " + name, name in http_table)?
    harness.eq_json("bundle member " + name, jv.member(http_table, name), jv.member(gh_table, name))?
  }
  for name in http_table.keys() {
    if name == "transport" or name == "fetched_at" { continue }
    harness.check("gh bundle has " + name, name in gh_table)?
  }
  harness.finish(ctx)
}

proc test_fetch_over_http_sends_a_host_only_its_own_token(suite: harness.Suite) -> Result[Unit, Error] {
  fetch_over_http(suite, "fetch-http", "")?
  fetch_over_http(suite, "fetch-http-enterprise", "/api/v3")
}

proc test_token_transport(suite: harness.Suite) {
  let ctx = harness.context(suite, "token-transport")?
  let bin = install_gh(ctx, [])?
  for row in [
    {host: "github.com", primary: "public", enterprise: "other", expected: "public"},
    {host: "github.com", primary: "", enterprise: "other", expected: "public-second"},
    {host: "forge.example", primary: "other", enterprise: "private", expected: "private"},
    {host: "forge.example", primary: "other", enterprise: "", expected: "private-second"},
  ] {
    env ({
      PATH: bin.display(), GH_HOST: row.host, GITHUB_API_URL: "",
      GH_TOKEN: row.primary, GITHUB_TOKEN: "public-second",
      GH_ENTERPRISE_TOKEN: row.enterprise, GITHUB_ENTERPRISE_TOKEN: "private-second",
    }) {
      let transport = ghapi.default_transport()?
      harness.eq_str("token transport", ghapi.transport_name(transport), "http")
      harness.check("host-specific token precedence", transport.token == row.expected)
    }
  }
  harness.finish(ctx)
}

proc test_fetch_through_gh_names_the_configured_host(suite: harness.Suite) -> Result[Unit, Error] {
  let forge = "https://forge.example/api/v3"
  let cases = [
    {name: "default", host: "github.com", base: "https://api.github.com", variables: {GH_HOST: "", GITHUB_API_URL: ""}},
    {name: "gh-host", host: "forge.example", base: forge, variables: {GH_HOST: "Forge.Example", GITHUB_API_URL: ""}},
    {name: "api-url", host: "forge.example", base: forge, variables: {GH_HOST: "", GITHUB_API_URL: forge + "/"}},
    {name: "both", host: "forge.example", base: forge, variables: {GH_HOST: "forge.example", GITHUB_API_URL: forge}},
  ]
  for case in cases {
    let ctx = harness.context(suite, "fetch-gh-" + case.name)?
    let bin = install_gh(ctx, github_routes(case.base)?)?
    let out = fp"{ctx.tmp}/receipts.json"
    let result = harness.invoke_in(suite, ctx.tmp, fetch_args(out, f"{FETCH_RUN}"), {PATH: bin.display(), GH_HOST: case.variables.GH_HOST, GITHUB_API_URL: case.variables.GITHUB_API_URL})?
    harness.succeeded(case.name, result)?
    harness.eq_str(case.name + " transport", harness.at_str(harness.jread(out)?, ["transport"])?, "gh")?
    for host in fp"{bin}/hosts.log".read_text()?.lines() { harness.eq_str(case.name + " host", host, case.host)? }
    harness.finish(ctx)?
  }
  Ok()
}

proc test_fetch_refuses_two_different_hosts(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "fetch-two-hosts")?
  let bin = install_gh(ctx, default_routes()?)?
  let out = fp"{ctx.tmp}/receipts.json"
  let result = harness.invoke_in(suite, ctx.tmp, fetch_args(out, f"{FETCH_RUN}"), {PATH: bin.display(), GH_HOST: "forge.example", GITHUB_API_URL: "https://api.github.com"})?
  harness.exited("fetch", result, 1)?
  harness.has("conflict", result.stderr, "GITHUB_API_URL conflicts with GH_HOST")
  env ({GH_HOST: "", GITHUB_API_URL: "http://forge.example/api/v3", GH_ENTERPRISE_TOKEN: "fixture"}) {
    assert ghapi.default_transport() is Err(github.GithubError.Permanent {..})
  }
  harness.check("no request", !fp"{bin}/requests.log".exists()?)?
  harness.finish(ctx)
}

proc test_fetch_reports_github_errors(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "fetch-errors")?
  let routes = without_route(default_routes()?, "GET repos/" + harness.REPO + "/rules/branches/main?per_page=100")
  let bin = install_gh(ctx, routes)?
  let out = fp"{ctx.tmp}/receipts.json"
  let result = harness.invoke_in(suite, ctx.tmp, fetch_args(out, f"{FETCH_RUN}"), {PATH: bin.display()})?
  harness.exited("fetch", result, 1)?
  harness.has("HTTP 404", result.stderr, "HTTP 404")?
  harness.check("no receipts written", !out.exists()?)?
  harness.finish(ctx)
}

proc test_receipts_schema_must_be_the_integer_version(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "fetch-schema")?
  let receipts = fetch_with_gh(ctx, default_routes()?)?
  harness.edit_json(receipts, {schema: true})?
  let result = collect_receipts(ctx, receipts, [], harness.SHA_A)?
  harness.exited("collect", result, 2)?
  harness.has("schema message", result.stderr, "has schema true")?
  harness.finish(ctx)
}

proc test_fetch_rejects_a_non_numeric_run_id(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "fetch-run-id")?
  let result = harness.invoke(ctx, fetch_args(fp"{ctx.tmp}/r.json", "abc"))?
  harness.exited("fetch", result, 2)?
  harness.has("int message", result.stderr, "invalid int value")?
  harness.lacks("no traceback", result.stderr, "Traceback")?
  harness.finish(ctx)
}

proc test_receipts_must_match_the_selectors(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "fetch-selectors")?
  let result = collect_receipts(ctx, fetch_with_gh(ctx, default_routes()?)?, [], harness.SHA_B)?
  harness.check("collect refused", result.code != 0)?
  harness.has("head message", result.stderr, "--head names " + harness.SHA_B)?
  harness.finish(ctx)
}

proc test_receipts_replace_the_dump_flags(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "fetch-dump-flags")?
  let receipts = fetch_with_gh(ctx, default_routes()?)?
  let result = collect_receipts(ctx, receipts, ["--jobs", receipts.display()], harness.SHA_A)?
  harness.check("collect refused", result.code != 0)?
  harness.has("drop message", result.stderr, "drop --jobs")?
  harness.finish(ctx)
}

proc test_receipts_are_validated_against_the_github_schemas(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "fetch-validation")?
  let receipts = fetch_with_gh(ctx, default_routes()?)?
  let bundle = harness.jread(receipts)?
  var jobs = harness.at_list(bundle, ["jobs", "jobs"])?
  let first = harness.with_members(jobs[0], {run_attempt: "1"})?
  jobs[0] = first
  let jobs_page = harness.with_members(harness.at(bundle, ["jobs"])?, {jobs: jobs})?
  harness.edit_json(receipts, {jobs: jobs_page})?
  let result = collect_receipts(ctx, receipts, [], harness.SHA_A)?
  harness.check("collect refused", result.code != 0)?
  harness.has("schema message", result.stderr, "jobs.jobs[0].run_attempt: expected an integer")?
  harness.finish(ctx)
}

proc test_receipts_without_required_checks_are_refused(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "fetch-no-required")?
  let receipts = fetch_with_gh(ctx, default_routes()?)?
  harness.edit_json(receipts, {rules: []})?
  let result = collect_receipts(ctx, receipts, [], harness.SHA_A)?
  harness.check("collect refused", result.code != 0)?
  harness.has("required message", result.stderr, "no required checks")?
  harness.finish(ctx)
}

proc test_receipts_can_use_explicit_gates_when_the_branch_has_none(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "fetch-explicit-gates")?
  let policy = fp"{ctx.tmp}/gates.json"
  harness.jwrite(policy, [{context: "Backend", app: "github-actions"}])?
  let receipts = fetch_with_gh(ctx, default_routes()?)?
  harness.edit_json(receipts, {rules: []})?
  let result = collect_receipts(ctx, receipts, ["--required", policy.display()], harness.SHA_A)?
  harness.succeeded("collect", result)?
  let evidence = evidence_of(ctx)?
  harness.eq_json("gate names", harness.at_map(evidence, ["gates"])?.keys(), ["Backend"])?
  harness.eq_str("required_app", harness.at_str(evidence, ["gates", "Backend", "required_app"])?, "github-actions")?
  harness.eq_str("state", harness.at_str(evidence, ["gates", "Backend", "state"])?, "success")?
  harness.finish(ctx)
}

proc test_explicit_gates_cannot_replace_github_required_checks(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "fetch-replace-gates")?
  let policy = fp"{ctx.tmp}/gates.json"
  harness.jwrite(policy, [{context: "Backend", app: "github-actions"}])?
  let result = collect_receipts(ctx, fetch_with_gh(ctx, default_routes()?)?, ["--required", policy.display()], harness.SHA_A)?
  harness.exited("collect", result, 2)?
  harness.has("replace message", result.stderr, "cannot replace required checks from GitHub")?
  harness.check("no evidence written", !fp"{ctx.tmp}/evidence.json".exists()?)?
  harness.finish(ctx)
}

proc test_required_app_absent_from_the_rollup_stays_unobserved(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "fetch-absent-app")?
  let receipts = fetch_with_gh(ctx, default_routes()?)?
  let bundle = harness.jread(receipts)?
  var kept: List[Any] = []
  for node in harness.at_list(bundle, ["rollup", "nodes"])? {
    let name = jv.opt_str_field(jv.as_object(node, "node")?, "name")
    if name != "getsentry / backend" { kept = kept.push(node) }
  }
  let rollup = harness.with_members(harness.at(bundle, ["rollup"])?, {nodes: kept, total_count: kept.len()})?
  harness.edit_json(receipts, {rollup: rollup})?
  let result = collect_receipts(ctx, receipts, [], harness.SHA_A)?
  harness.succeeded("collect", result)?
  let evidence = evidence_of(ctx)?
  harness.eq_str("required_app", harness.at_str(evidence, ["gates", "getsentry / backend", "required_app"])?, f"app-id:{EXTERNAL_APP_ID}")?
  harness.check("unobserved", "getsentry / backend" in harness.at_strs(evidence, ["unobserved"])?)?
  harness.finish(ctx)
}

proc test_incomplete_rollup_is_not_complete_evidence(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "fetch-incomplete-rollup")?
  let receipts = fetch_with_gh(ctx, default_routes()?)?
  let bundle = harness.jread(receipts)?
  let rollup = harness.with_members(harness.at(bundle, ["rollup"])?, {complete: false})?
  harness.edit_json(receipts, {rollup: rollup})?
  let result = collect_receipts(ctx, receipts, [], harness.SHA_A)?
  harness.succeeded("collect", result)?
  let evidence = evidence_of(ctx)?
  var flags: List[Bool] = []
  for item in harness.at_list(evidence, ["collections"])? {
    if harness.at_str(item, ["endpoint"])? == "status_check_rollup" { flags = flags.push(harness.at_bool(item, ["complete"])?) }
  }
  harness.eq_json("rollup complete flags", flags, [false])?
  harness.eq_bool("results_known", harness.at_bool(evidence, ["readiness", "results_known"])?, false)?
  harness.finish(ctx)
}

proc main_tests(suite: harness.Suite) -> Int {
  var failures = 0
  failures += harness.report("HTTP does not replay POST or follow redirects", test_direct_http_boundaries(suite))
  failures += harness.report("fetch through gh feeds collect", test_fetch_through_gh_feeds_collect(suite))
  failures += harness.report("compare complete shards within the same attempt", test_shard_cost(suite))
  failures += harness.report("aggregate repeated steps from eligible jobs", test_repeated_steps(suite))
  failures += harness.report("inspect provider timing choices", test_inspect_provider_choices(suite))
  failures += harness.report("inspect saved job observations by attempt", test_inspect_uses_saved_attempt_without_gate_policy(suite))
  failures += harness.report("fetch and inspect a combined merge group", test_merge_group(suite))
  failures += harness.report("unassigned cancellations", test_unassigned_cancellations(suite))
  failures += harness.report("fake server accepts a request while serving another", test_fake_server_accepts_while_serving(suite))
  failures += harness.report("fetch over http sends a host only its own token", test_fetch_over_http_sends_a_host_only_its_own_token(suite))
  failures += harness.report("explicit tokens select direct HTTP", test_token_transport(suite))
  failures += harness.report("fetch through gh names the configured host", test_fetch_through_gh_names_the_configured_host(suite))
  failures += harness.report("fetch refuses two different hosts", test_fetch_refuses_two_different_hosts(suite))
  failures += harness.report("fetch reports GitHub errors", test_fetch_reports_github_errors(suite))
  failures += harness.report("receipts schema must be the integer version", test_receipts_schema_must_be_the_integer_version(suite))
  failures += harness.report("fetch rejects a non-numeric run id", test_fetch_rejects_a_non_numeric_run_id(suite))
  failures += harness.report("receipts must match the selectors", test_receipts_must_match_the_selectors(suite))
  failures += harness.report("receipts replace the dump flags", test_receipts_replace_the_dump_flags(suite))
  failures += harness.report("receipts are validated against the GitHub schemas", test_receipts_are_validated_against_the_github_schemas(suite))
  failures += harness.report("receipts without required checks are refused", test_receipts_without_required_checks_are_refused(suite))
  failures += harness.report("receipts can use explicit gates when the branch has none", test_receipts_can_use_explicit_gates_when_the_branch_has_none(suite))
  failures += harness.report("explicit gates cannot replace GitHub required checks", test_explicit_gates_cannot_replace_github_required_checks(suite))
  failures += harness.report("required app absent from the rollup stays unobserved", test_required_app_absent_from_the_rollup_stays_unobserved(suite))
  failures += harness.report("incomplete rollup is not complete evidence", test_incomplete_rollup_is_not_complete_evidence(suite))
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
