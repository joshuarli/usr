##! Shared helpers for the ci-campaign tests: running the CLI, building fixtures, and asserting on results.

use clock
use jv
use model
use pyjson

## A test failed.
export error TestError = Failed

## The first full commit ID used as a test revision.
export const SHA_A = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
## The second full commit ID used as a test revision.
export const SHA_B = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
## The third full commit ID used as a test revision.
export const SHA_C = "cccccccccccccccccccccccccccccccccccccccc"
## The repository the tests collect evidence for.
export const REPO = "example/repo"
## The head of the recorded sentry fixtures.
export const SENTRY_HEAD = "4326f15b05ed36cc5ca0ec9522cc63bee5a9d151"
## The head of the recorded jstack fixtures.
export const JSTACK_HEAD = "179ca0c8a8fe5e263891d44b574c422854cae693"

## Where the suite runs: the repository root, the pinned runtime, and a scratch directory.
export type Suite = {root: Path, xsh: Str, scratch: Path}
## One test's working directory and its campaign record path.
export type Ctx = {suite: Suite, tmp: Path, record: Path}
## What a command printed and how it ended.
export type Cli = {code: Int, stdout: Str, stderr: Str}

## The suite described by the arguments the test launcher passes: ROOT and the runtime path.
export proc open_suite(argv: List[Str]) -> Result[Suite, Error] {
  if argv.len() < 2 { return Err(TestError.Failed("expected ROOT and the XSH runtime path")) }
  let base = Path(env.get("TMPDIR") ?? argv[0] + "/.work/tmp")
  base.mkdir(parents: true)?
  Ok(Suite(root: Path(argv[0]), xsh: argv[1], scratch: base.resolve()?))
}

## A fresh working directory for one test.
export proc context(suite: Suite, name: Str) -> Result[Ctx, Error] {
  let dir = fp"{suite.scratch}/{name}"
  remove_tree(dir)?
  dir.mkdir(parents: true)?
  Ok(Ctx(suite: suite, tmp: dir, record: fp"{dir}/campaign.json"))
}

## Remove a test's working directory.
export proc finish(ctx: Ctx) -> Result[Unit, Error] {
  remove_tree(ctx.tmp)
}

## Remove a directory tree.
export proc remove_tree(target: Path) -> Result[Unit, Error] {
  let res = run.capture --text rm -rf $target
  if res.status.exit_code()? != 0 { return fail("cannot remove " + target.display() + ": " + res.stderr) }
  Ok()
}

## Fail with a message.
export proc fail(message: Str) -> Result[Unit, Error] {
  Err(TestError.Failed(message))
}

## The error of a failed test, for results that are not Unit.
export proc failure(message: Str) -> Error {
  TestError.Failed(message)
}

## Run the CLI in a directory with extra environment variables.
export proc invoke_in(suite: Suite, dir: Path, argv: List[Str], variables: Map[Str]) -> Result[Cli, Error] {
  let script = f"{suite.root}/tools/ci-campaign/src/ci_campaign.xsh"
  let words = [script] + argv
  let modules = f"{suite.root}/tools/sync:{suite.root}/tools/ci-campaign/src"
  var overlay: Map[Str] = {
    XSH_MODULE_PATH: modules, GH_HOST: "", GITHUB_API_URL: "",
    GH_TOKEN: "", GITHUB_TOKEN: "", GH_ENTERPRISE_TOKEN: "", GITHUB_ENTERPRISE_TOKEN: "",
  }
  for {key: name, value: setting} in variables { overlay = overlay.set(name, setting) }
  cd (dir) {
    env (overlay) {
      let res = run.capture --text --timeout=120s $suite.xsh @words
      let code = if res.status.signaled() { 0 - res.status.signal_number()? } else { res.status.exit_code()? }
      return Ok(Cli(code: code, stdout: res.stdout, stderr: res.stderr))
    }
  }
  Err(TestError.Failed("cli did not run"))
}

## Run the CLI in a test's directory.
export proc invoke(ctx: Ctx, argv: List[Str]) -> Result[Cli, Error] {
  invoke_in(ctx.suite, ctx.tmp, argv, {})
}

## What a command left on either stream.
export pure output_of(res: Cli) -> Str {
  res.stdout + res.stderr
}

## Assert a condition.
export proc check(label: Str, condition: Bool) -> Result[Unit, Error] {
  if !condition { return fail(f"{label}: assertion failed") }
  Ok()
}

## Assert two strings are equal.
export proc eq_str(label: Str, got: Str, want: Str) -> Result[Unit, Error] {
  if got != want { return fail(f"{label}: expected {want}, got {got}") }
  Ok()
}

## Assert two integers are equal.
export proc eq_int(label: Str, got: Int, want: Int) -> Result[Unit, Error] {
  if got != want { return fail(f"{label}: expected {want}, got {got}") }
  Ok()
}

## Assert two booleans are equal.
export proc eq_bool(label: Str, got: Bool, want: Bool) -> Result[Unit, Error] {
  if got != want { return fail(f"{label}: expected {want}, got {got}") }
  Ok()
}

## Assert two decoded values are equal, with integers and floats kept apart.
export proc eq_json(label: Str, got: Any, want: Any) -> Result[Unit, Error] {
  let first = pyjson.dumps_compact(got)?
  let second = pyjson.dumps_compact(want)?
  if first != second { return fail(f"{label}: expected {second}, got {first}") }
  Ok()
}

## Assert text contains a substring.
export proc has(label: Str, text: Str, needle: Str) -> Result[Unit, Error] {
  if !(needle in text) { return fail(f"{label}: expected {needle} in {text}") }
  Ok()
}

## Assert text does not contain a substring.
export proc lacks(label: Str, text: Str, needle: Str) -> Result[Unit, Error] {
  if needle in text { return fail(f"{label}: unexpected {needle} in {text}") }
  Ok()
}

## Assert a command exited with a status; the message carries what it printed.
export proc exited(label: Str, res: Cli, want: Int) -> Result[Unit, Error] {
  if res.code != want { return fail(f"{label}: exit {res.code}, wanted {want}: {res.stdout}{res.stderr}") }
  Ok()
}

## Assert a command succeeded.
export proc succeeded(label: Str, res: Cli) -> Result[Unit, Error] {
  exited(label, res, 0)
}

## Write a document in the shape `json.dumps` prints.
export proc jwrite(target: Path, value: Any) -> Result[Unit, Error] {
  target.write(pyjson.dumps_default(value)?)?
  Ok()
}

## A document in the shape json.dumps prints it.
export proc jtext(value: Any) -> Result[Str, Error] {
  pyjson.dumps_default(value)
}

## Read a document with Python's numbers.
export proc jread(target: Path) -> Result[Any, Error] {
  model.load_json(target)
}

## Parse JSON text with Python's numbers.
export proc jparse(text: Str) -> Result[Any, Error] {
  pyjson.parse(text)
}

## The member of a decoded document at a path of keys; every key must exist.
export proc at(value: Any, keys: List[Str]) -> Result[Any, Error] {
  var current = value
  for key in keys {
    let table = match current.require(Map[Any]) {
      Ok(found) => found
      Err(_) => { return Err(failure("expected an object at " + key)) }
    }
    if !(key in table) { return Err(failure("missing key " + key)) }
    current = jv.member(table, key)
  }
  Ok(current)
}

## The string at a path of keys.
export proc at_str(value: Any, keys: List[Str]) -> Result[Str, Error] {
  match at(value, keys)?.require(Str) {
    Ok(text) => Ok(text)
    Err(_) => Err(failure("expected a string at " + keys.join(".")))
  }
}

## The integer at a path of keys.
export proc at_int(value: Any, keys: List[Str]) -> Result[Int, Error] {
  match at(value, keys)?.require(Int) {
    Ok(whole) => Ok(whole)
    Err(_) => Err(failure("expected an integer at " + keys.join(".")))
  }
}

## The number at a path of keys, as a float.
export proc at_float(value: Any, keys: List[Str]) -> Result[Float, Error] {
  match jv.number_of(at(value, keys)?) {
    null => Err(failure("expected a number at " + keys.join(".")))
    found => Ok(found ?? 0.0)
  }
}

## The boolean at a path of keys.
export proc at_bool(value: Any, keys: List[Str]) -> Result[Bool, Error] {
  match at(value, keys)?.require(Bool) {
    Ok(flag) => Ok(flag)
    Err(_) => Err(failure("expected a boolean at " + keys.join(".")))
  }
}

## The list at a path of keys.
export proc at_list(value: Any, keys: List[Str]) -> Result[List[Any], Error] {
  match at(value, keys)?.require(List[Any]) {
    Ok(items) => Ok(items)
    Err(_) => Err(failure("expected a list at " + keys.join(".")))
  }
}

## The object at a path of keys.
export proc at_map(value: Any, keys: List[Str]) -> Result[Map[Any], Error] {
  match at(value, keys)?.require(Map[Any]) {
    Ok(table) => Ok(table)
    Err(_) => Err(failure("expected an object at " + keys.join(".")))
  }
}

## Whether a path of keys is present.
export proc has_key(value: Any, keys: List[Str]) -> Bool {
  match at(value, keys) {
    Ok(_) => true
    Err(_) => false
  }
}

## The strings of a list at a path of keys.
export proc at_strs(value: Any, keys: List[Str]) -> Result[List[Str], Error] {
  jv.as_str_list(at(value, keys)?, keys.join("."))
}

## A string-keyed copy of a document with members replaced.
export proc with_members(value: Any, changes: Map[Any]) -> Result[Any, Error] {
  var table = jv.as_object(value, "document")?
  for {key: name, value: item} in changes { table = table.set(name, item) }
  Ok(table)
}

## Replace members of a JSON file in place.
export proc edit_json(target: Path, changes: Map[Any]) -> Result[Unit, Error] {
  jwrite(target, with_members(jread(target)?, changes)?)
}

## Run a git command in a repository and return what it printed.
export proc git(repo: Path, argv: List[Str]) -> Result[Str, Error] {
  let words = ["-C", repo.display()] + argv
  let res = run.capture --text --timeout=60s git @words
  if res.status.exit_code()? != 0 { return Err(failure("git " + argv.join(" ") + ": " + res.stderr)) }
  Ok(res.stdout.trim())
}

## The three revisions of a lineage repository: A, its child B, and C, another child of A.
export type Lineage = {a: Str, b: Str, c: Str}

## A repository with commits A, B (child of A) and C (another child of A).
export proc make_git_repo(root: Path) -> Result[Lineage, Error] {
  root.mkdir(parents: true)?
  let _ = git(root, ["init", "-q"])?
  let _ = git(root, ["config", "user.email", "test@example.invalid"])?
  let _ = git(root, ["config", "user.name", "Test"])?
  fp"{root}/vals.txt".write("100 100\n")?
  let _ = git(root, ["add", "."])?
  let _ = git(root, ["commit", "-qm", "A"])?
  let a = git(root, ["rev-parse", "HEAD"])?
  fp"{root}/vals.txt".write("50 100\n")?
  let _ = git(root, ["commit", "-qam", "B"])?
  let b = git(root, ["rev-parse", "HEAD"])?
  let _ = git(root, ["checkout", "-q", a])?
  fp"{root}/vals.txt".write("100 1\n")?
  let _ = git(root, ["commit", "-qam", "C"])?
  let c = git(root, ["rev-parse", "HEAD"])?
  Ok(Lineage(a: a, b: b, c: c))
}

## Merge two revisions into a composed commit whose content is the union of both changes.
export proc git_merge(root: Path, first: Str, second: Str) -> Result[Str, Error] {
  let _ = git(root, ["checkout", "-q", first])?
  let _ = git(root, ["merge", "-q", "-s", "ours", "--no-edit", second])?
  fp"{root}/vals.txt".write("50 1\n")?
  let _ = git(root, ["commit", "-qam", "compose"])?
  git(root, ["rev-parse", "HEAD"])
}

proc two(value: Int) -> Str {
  if value < 10 { f"0{value}" } else { f"{value}" }
}

proc micros_text(value: Int) -> Str {
  let text = f"{value}"
  var zeros = ""
  for step in range(6 - text.byte_len()) { zeros += "0" }
  zeros + text
}

## The instant a number of seconds after a base time, in the form `isoformat(timespec="microseconds")` prints with Z for UTC.
export proc iso_moment(base_ns: Int, seconds: Float) -> Result[Str, Error] {
  let shifted = base_ns + (seconds * 1000000.0).round()? * 1000
  let calendar = time.to_calendar(shifted, true)?
  let micros = (shifted / 1000) % 1000000
  Ok(f"{calendar.year}-{two(calendar.month)}-{two(calendar.day)}T{two(calendar.hour)}:{two(calendar.minute)}:{two(calendar.second)}.{micros_text(micros)}Z")
}

## The current time as an ISO instant.
export proc now_iso() -> Result[Str, Error] {
  iso_moment(clock.now_ns(), 0.0)
}

## The URL of a workflow run_number in the API.
export pure run_url(repo: Str, run_number: Int) -> Str {
  "https://api.github.com/repos/" + repo + "/actions/runs/" + f"{run_number}"
}

## What differs from a default job row.
export type JobSpec = {
  id: Int,
  name: Str,
  head: Str,
  run_number: Int,
  created: Str,
  started: Str?,
  completed: Str?,
  conclusion: Str?,
  status: Str,
  attempt: Int,
  repo: Str,
}

## A job row spec with the usual defaults: successful, completed, attempt 1, in the test repository.
export pure job_spec(id: Int, name: Str, head: Str, run_number: Int, created: Str, started: Str?, completed: Str?) -> JobSpec {
  JobSpec(id: id, name: name, head: head, run_number: run_number, created: created, started: started, completed: completed, conclusion: "success", status: "completed", attempt: 1, repo: REPO)
}

## The provider's job row for a spec.
export pure job_row(spec: JobSpec) -> Map[Any] {
  {
    id: spec.id,
    name: spec.name,
    status: spec.status,
    conclusion: spec.conclusion,
    created_at: spec.created,
    started_at: spec.started,
    completed_at: spec.completed,
    run_id: spec.run_number,
    run_attempt: spec.attempt,
    run_url: run_url(spec.repo, spec.run_number),
    head_sha: spec.head,
    labels: ["ubuntu-24.04-arm"],
    steps: [],
  }
}

## An expected job family: a name or glob and how many instances must succeed.
export pure family(pattern: Str, instances: Int) -> Map[Any] {
  var table: Map[Any] = {}
  table = table.set("match", pattern)
  table.set("instances", instances)
}

## The work spec most evidence expects.
export pure work_spec() -> Map[Any] {
  {jobs: [{match: "backend test (*)", instances: 1}]}
}

## What evidence the tests write: only what differs from the usual sample.
export type EvidenceSpec = {
  wall: Float,
  head: Str,
  run_number: Int,
  scenario: Str,
  complete: Bool,
  contract: Str,
  runner: Str,
  repo: Str,
  created: Str?,
}

## The usual evidence for a wall time: head A, run_number 1, complete, contract-1.
export pure evidence_spec(wall: Float) -> EvidenceSpec {
  EvidenceSpec(wall: wall, head: SHA_A, run_number: 1, scenario: "backend-selected", complete: true, contract: "contract-1", runner: "ubuntu-24.04-arm", repo: REPO, created: null)
}

## Write a schema 3 evidence file.
export proc write_evidence(target: Path, spec: EvidenceSpec) -> Result[Unit, Error] {
  let created_at = spec.created ?? now_iso()?
  let run_number = spec.run_number
  var job_data = job_spec(run_number * 10, "backend test (0)", spec.head, run_number, created_at, created_at, created_at)
  job_data.repo = spec.repo
  let complete = spec.complete
  let wall_value: Any = if complete { spec.wall } else { null }
  let gate_state = if complete { "success" } else { "running" }
  let finished: Any = if complete { created_at } else { null }
  let via: Any = if complete { "actions" } else { null }
  let critical: Any = if complete { "Backend" } else { null }
  let unobserved: List[Any] = if complete { [] } else { ["Backend"] }
  let metrics: Map[Any] = if complete { {wall_s: spec.wall} } else { {} }
  let executed: Any = if complete { true } else { null }
  let document: Map[Any] = {
    schema: 3,
    scenario: spec.scenario,
    contract_digest: spec.contract,
    trigger: created_at,
    head: spec.head,
    base: SHA_B,
    merge_revision: null,
    runner_class: spec.runner,
    cache: "cache-1",
    coverage: "cov-1",
    balancer: "bal-1",
    selection: "sel-1",
    shards: "3",
    provider: {repo: spec.repo, run_id: f"{run_number}", run_attempt: 1, head_sha: spec.head, created_at: created_at, job_ids: [run_number * 10]},
    collections: [{endpoint: "jobs", scope: spec.repo + "/actions/runs/" + f"{run_number}", total: 1, rows: 1, complete: true}],
    gates: {Backend: {context: "Backend", required_app: "github-actions", state: gate_state, observations: [], attempts: 0, completed_at: finished, duration_s: null, via: via}},
    constituents: {jobs: [job_row(job_data)], skipped_jobs: [], check_runs: []},
    unobserved: unobserved,
    failed: [],
    skipped: [],
    wall_s: wall_value,
    critical_gate: critical,
    components: {queue_s: null, runner_wait_s: null, setup_s: null, execution_s: null, downstream_s: null},
    component_notes: [],
    metrics: metrics,
    work: {expected: work_spec(), expected_digest: "work-1", missing: [], executed: executed, tests: null, correctness: null},
    complete_run: complete,
    readiness: {results_known: complete, acceptable: complete, completions_known: complete, work_executed: executed},
    collected_at: "2026-12-02T01:00:00Z",
  }
  target.write(pyjson.dumps_default(document)? + "\n")?
  Ok()
}

## What differs from the usual synthetic provider run_number.
export type ProviderOptions = {
  repo: Str,
  test_conclusion: Str,
  gate_status: Str,
  downstream_wall: Float?,
}

## The usual synthetic provider run_number: in the test repository, a passing test job, a completed gate, no downstream check.
export pure provider_options() -> ProviderOptions {
  ProviderOptions(repo: REPO, test_conclusion: "success", gate_status: "completed", downstream_wall: null)
}

## Raw GitHub API dumps for one synthetic workflow run_number whose jobs back required check runs.
export type ProviderRun = {
  tmp: Path,
  head: Str,
  run_number: Int,
  repo: Str,
  trigger_ns: Int,
  jobs: Path,
  checks: Path,
  statuses: Path,
  required: Path,
  work: Path,
}

proc provider_file(tmp: Path, prefix: Str, name: Str, value: Any) -> Result[Path, Error] {
  let target = fp"{tmp}/{prefix}-{name}.json"
  jwrite(target, value)?
  Ok(target)
}

## Write the dumps of a synthetic run_number whose gate finishes the given seconds after the trigger.
export proc provider_run(ctx: Ctx, prefix: Str, head: Str, wall: Float, run_number: Int, options: ProviderOptions) -> Result[ProviderRun, Error] {
  let trigger_ns = clock.now_ns() + 1000000000
  let created = iso_moment(trigger_ns, 0.0)?
  let test_done = if options.test_conclusion != "skipped" { iso_moment(trigger_ns, wall - 5.0)? } else { iso_moment(trigger_ns, 2.0)? }
  let finished = options.gate_status == "completed"
  let backend_done: Any = if finished { iso_moment(trigger_ns, wall)? } else { null }
  var test_job = job_spec(run_number * 10 + 1, "backend test (0)", head, run_number, created, iso_moment(trigger_ns, 2.0)?, test_done)
  test_job.conclusion = options.test_conclusion
  test_job.repo = options.repo
  var gate_job = job_spec(run_number * 10 + 2, "Backend", head, run_number, created, iso_moment(trigger_ns, wall - 4.0)?, null)
  gate_job.status = options.gate_status
  gate_job.conclusion = if finished { "success" } else { null }
  gate_job.repo = options.repo
  var job_rows: List[Any] = [job_row(test_job), job_row(gate_job)]
  var gate_row = job_row(gate_job)
  gate_row = gate_row.set("completed_at", backend_done)
  job_rows = [job_row(test_job), gate_row]
  var checks: List[Any] = []
  for row in job_rows {
    let table = jv.as_object(row, "job")?
    checks = checks.push({
      id: jv.member(table, "id"),
      name: jv.member(table, "name"),
      head_sha: head,
      status: jv.member(table, "status"),
      conclusion: jv.member(table, "conclusion"),
      started_at: jv.member(table, "started_at"),
      completed_at: jv.member(table, "completed_at"),
      app: {slug: "github-actions"},
    })
  }
  var required: List[Any] = [{context: "Backend", app: "github-actions"}]
  let downstream = options.downstream_wall
  if downstream != null {
    checks = checks.push({id: run_number * 10 + 9, name: "downstream", head_sha: head, status: "completed", conclusion: "success", started_at: iso_moment(trigger_ns, 1.0)?, completed_at: iso_moment(trigger_ns, downstream)?, app: {slug: "external-ci"}})
    required = required.push({context: "downstream", app: "external-ci"})
  }
  Ok(ProviderRun(
    tmp: ctx.tmp,
    head: head,
    run_number: run_number,
    repo: options.repo,
    trigger_ns: trigger_ns,
    jobs: provider_file(ctx.tmp, prefix, "jobs", {total_count: job_rows.len(), jobs: job_rows})?,
    checks: provider_file(ctx.tmp, prefix, "checks", {total_count: checks.len(), check_runs: checks})?,
    statuses: provider_file(ctx.tmp, prefix, "statuses", [])?,
    required: provider_file(ctx.tmp, prefix, "required", required)?,
    work: provider_file(ctx.tmp, prefix, "work", work_spec())?,
  ))
}

## The collect command over a synthetic run_number's dumps, with extra arguments and optional selector overrides.
export proc collect_provider(ctx: Ctx, provider: ProviderRun, out: Path, extra: List[Str], run_id: Str?, repo: Str?) -> Result[Cli, Error] {
  let words = [
    "collect",
    "--jobs", provider.jobs.display(),
    "--checks", provider.checks.display(),
    "--statuses", provider.statuses.display(),
    "--required", provider.required.display(),
    "--trigger", iso_moment(provider.trigger_ns, 0.0)?,
    "--scenario", "backend-selected",
    "--repo", repo ?? provider.repo,
    "--run-id", run_id ?? f"{provider.run_number}",
    "--head", provider.head,
    "--contract-digest", "contract-1",
    "--runner-class", "ubuntu-24.04-arm",
    "--expected-work", provider.work.display(),
    "--out", out.display(),
  ] + extra
  invoke(ctx, words)
}

## The campaign record of a test as a document.
export proc load_record(ctx: Ctx) -> Result[Any, Error] {
  jread(ctx.record)
}

## The attempt with a one-based number of an experiment.
export proc attempt_of(ctx: Ctx, number: Int, experiment: Str) -> Result[Any, Error] {
  let attempts = at_list(load_record(ctx)?, ["experiments", experiment, "attempts"])?
  Ok(attempts[number - 1])
}

## The accepted revision of an experiment.
export proc accepted_of(ctx: Ctx, experiment: Str) -> Result[Str, Error] {
  at_str(load_record(ctx)?, ["experiments", experiment, "accepted", "revision"])
}

## The next provider run_number number of a test: 101, 102, and so on.
export proc next_run(ctx: Ctx) -> Result[Int, Error] {
  let counter = fp"{ctx.tmp}/next-run"
  var current = 100
  if counter.exists()? { current = counter.read_text()?.trim().parse_int() ?? 100 }
  current += 1
  counter.write(f"{current}")?
  Ok(current)
}

## Create the campaign record.
export proc init_campaign(ctx: Ctx) -> Result[Unit, Error] {
  let res = invoke(ctx, ["init", "--record", ctx.record.display(), "--campaign", "ci", "--objective", "cut wall time"])?
  succeeded("init", res)
}

## Add the usual experiment with a baseline revision.
export proc add_experiment(ctx: Ctx, name: Str, baseline: Str) -> Result[Unit, Error] {
  let res = invoke(ctx, [
    "add-experiment",
    "--record", ctx.record.display(),
    "--id", name,
    "--hypothesis", "cache the toolchain",
    "--mechanism", "skip the rebuild",
    "--scenario", "backend-selected",
    "--baseline", baseline,
    "--contract-digest", "contract-1",
    "--owner", "coordinator",
    "--budget-runs", "40",
  ])?
  succeeded("add-experiment", res)
}

## Propose a candidate against a base.
export proc propose(ctx: Ctx, experiment: Str, candidate: Str, base: Str, extra: List[Str]) -> Result[Cli, Error] {
  invoke(ctx, ["propose", "--record", ctx.record.display(), "--experiment", experiment, "--candidate-rev", candidate, "--base-rev", base] + extra)
}

## Record an evidence file as a run_number of an attempt.
export proc record_run(ctx: Ctx, experiment: Str, attempt: Int, label: Str, side: Str, evidence_file: Path) -> Result[Cli, Error] {
  invoke(ctx, ["record-run", "--record", ctx.record.display(), "--experiment", experiment, "--attempt", f"{attempt}", "--run-id", label, "--side", side, "--evidence", evidence_file.display()])
}

## A recorded run_number: its label and its evidence file.
export type Recorded = {label: Str, file: Path}

## Write and record one synthetic evidence file per wall time on a side.
export proc record_side(ctx: Ctx, experiment: Str, attempt: Int, side: Str, walls: List[Float], head: Str, repo: Str) -> Result[List[Recorded], Error] {
  var recorded: List[Recorded] = []
  for wall in walls {
    let number = next_run(ctx)?
    let label = f"{side}-{number}"
    let target = fp"{ctx.tmp}/evidence-{label}.json"
    var spec = evidence_spec(wall)
    spec.head = head
    spec.run_number = number
    spec.repo = repo
    write_evidence(target, spec)?
    let res = record_run(ctx, experiment, attempt, label, side, target)?
    succeeded("record-run " + label, res)?
    recorded = recorded.push(Recorded(label: label, file: target))
  }
  Ok(recorded)
}

## Decide an attempt under a plan.
export proc decide(ctx: Ctx, experiment: Str, attempt: Int, plan: Str) -> Result[Cli, Error] {
  invoke(ctx, ["decide", "--record", ctx.record.display(), "--experiment", experiment, "--attempt", f"{attempt}", "--plan", plan])
}

## Register the confirmation plan of an attempt.
export proc register(ctx: Ctx, experiment: Str, attempt: Int, extra: List[Str]) -> Result[Cli, Error] {
  invoke(ctx, ["register-confirmation", "--record", ctx.record.display(), "--experiment", experiment, "--attempt", f"{attempt}"] + extra)
}

## The result field a decide command printed.
export proc result_of(res: Cli) -> Result[Str, Error] {
  at_str(jparse(res.stdout)?, ["result"])
}

## Record three baseline and three candidate runs and expect screening to call the candidate better.
export proc screen(ctx: Ctx, experiment: Str, attempt: Int, base: Str, candidate: Str, base_wall: Float, cand_wall: Float) -> Result[List[Recorded], Error] {
  var runs = record_side(ctx, experiment, attempt, "baseline", [base_wall, base_wall + 1.0, base_wall - 1.0], base, REPO)?
  runs = runs + record_side(ctx, experiment, attempt, "candidate", [cand_wall, cand_wall + 1.0, cand_wall - 1.0], candidate, REPO)?
  let screened = decide(ctx, experiment, attempt, "screening")?
  eq_str("screening result: " + output_of(screened), result_of(screened)?, "better")?
  Ok(runs)
}

## Register, run_number, and decide a confirmation for an attempt.
export proc confirm(ctx: Ctx, experiment: Str, attempt: Int, base: Str, candidate: Str, base_wall: Float, cand_wall: Float) -> Result[Cli, Error] {
  let registered = register(ctx, experiment, attempt, [])?
  succeeded("register-confirmation", registered)?
  let _ = record_side(ctx, experiment, attempt, "baseline", [base_wall + 2.0, base_wall - 2.0, base_wall], base, REPO)?
  let _ = record_side(ctx, experiment, attempt, "candidate", [cand_wall + 2.0, cand_wall - 2.0, cand_wall], candidate, REPO)?
  decide(ctx, experiment, attempt, "confirmation")
}

## Collect each wall time of a side from a synthetic provider run_number and record the evidence.
export proc collect_side(ctx: Ctx, experiment: Str, attempt: Int, side: Str, head: Str, walls: List[Float]) -> Result[List[Recorded], Error] {
  var recorded: List[Recorded] = []
  for wall in walls {
    let number = next_run(ctx)?
    let label = f"{side}-{number}"
    let provider = provider_run(ctx, label, head, wall, number, provider_options())?
    let out = fp"{ctx.tmp}/evidence-{label}.json"
    let collected = collect_provider(ctx, provider, out, [], null, null)?
    succeeded("collect " + label, collected)?
    let res = record_run(ctx, experiment, attempt, label, side, out)?
    succeeded("record-run " + label, res)?
    recorded = recorded.push(Recorded(label: label, file: out))
  }
  Ok(recorded)
}

## A lineage repository and its revisions.
export type GitCampaign = {repo: Path, lineage: Lineage}

## A lineage repository with an initialised campaign whose experiment baselines at revision A.
export proc git_campaign(ctx: Ctx, experiment: Str) -> Result[GitCampaign, Error] {
  let repo = fp"{ctx.tmp}/lineage-repo"
  let lineage = make_git_repo(repo)?
  init_campaign(ctx)?
  add_experiment(ctx, experiment, lineage.a)?
  Ok(GitCampaign(repo: repo, lineage: lineage))
}

## Propose, screen, confirm, and accept a candidate.
export proc accept(ctx: Ctx, experiment: Str, repo: Path, base: Str, candidate: Str, attempt: Int) -> Result[Unit, Error] {
  let proposed = propose(ctx, experiment, candidate, base, ["--repo", repo.display()])?
  succeeded("propose", proposed)?
  let _ = screen(ctx, experiment, attempt, base, candidate, 100.0, 70.0)?
  let confirmed = confirm(ctx, experiment, attempt, base, candidate, 100.0, 70.0)?
  eq_str("confirmation result: " + output_of(confirmed), result_of(confirmed)?, "better")?
  eq_str("accepted revision", accepted_of(ctx, experiment)?, candidate)
}

## Run a test body over a fresh context, print its outcome, and keep going; the count of failures is returned.
export proc report(name: Str, outcome: Result[Unit, Error]) -> Int {
  match outcome {
    Ok(_) => {
      print f"ok: {name}"
      0
    }
    Err(failure) => {
      eprint f"FAIL: {name}: {failure.message}"
      1
    }
  }
}
