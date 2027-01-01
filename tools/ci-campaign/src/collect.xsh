##! The collect and fetch commands: normalize provider receipts or dumps into evidence.

use cache_log
use clock
use cmdline
use errors
use evidence
use ghapi
use jv
use model
use observe
use ordered
use pyjson

const RECEIPTS_SCHEMA = 1
const GITHUB_ACTIONS_SLUG = "github-actions"

type JobPage = {label: Str, rows: List[Map[Any]], total: Int?, attempt_listing: Bool}
type Items = {rows: List[Map[Any]], total: Int?}
type JobsCollected = {rows: List[Map[Any]], receipts: List[evidence.JobReceipt], collections: List[evidence.CollectionState]}
type Entry = {context: Str, app: Str?}
type Inputs = {
  jobs: List[Map[Any]],
  receipts: List[evidence.JobReceipt],
  collections: List[evidence.CollectionState],
  checks: List[Map[Any]],
  statuses: List[Map[Any]],
  required: List[Entry],
  trigger: Str?,
  latest_attempt: Int?,
}
type PageStat = {key: Str, repo: Str, run_id: Str, attempt: Int?, size: Int, totals: List[Int]}
type RunKinds = {key: Str, run_id: Str, all_attempts: Bool, one_attempt: Bool}
type Slug = {app_id: Int, slug: Str}

proc invalid(message: Str) -> Error {
  jv.invalid(message)
}

proc padded(value: Int) -> Str {
  let text = f"{value}"
  var zeros = ""
  for step in range(20 - text.byte_len()) { zeros += "0" }
  zeros + text
}

proc ascending(values: List[Int]) -> List[Int] {
  values |> sort()
}

proc distinct(values: List[Str]) -> List[Str] {
  var kept: List[Str] = []
  for value in values {
    if !(value in kept) { kept = kept.push(value) }
  }
  kept
}

proc complete_collection(count: Int, total: Int?, expected: Int?) -> Bool {
  if expected != null and count != expected { return false }
  if total != null { return count == total }
  expected != null
}

proc complete_statuses(count: Int, total: Int?, expected: Int?) -> Bool {
  if total == null and expected == null { return true }
  complete_collection(count, total, expected)
}

proc read_items(file: Str, key: Str) -> Result[Items, Error] {
  let value = model.load_json(fp"{file}")?
  match value.require(Map[Any]) {
    Ok(table) => {
      if key in table {
        let raw = match jv.member(table, key).require(List[Any]) {
          Ok(rows) => rows
          Err(_) => { return Err(invalid("expected a list under " + key + " in " + file)) }
        }
        var rows: List[Map[Any]] = []
        for item in raw { rows = rows.push(jv.as_object(item, key + " row")?) }
        return Ok(Items(rows: rows, total: jv.strict_int(jv.member(table, "total_count"))))
      }
    }
    Err(_) => {}
  }
  match value.require(List[Any]) {
    Ok(raw) => {
      var rows: List[Map[Any]] = []
      for item in raw { rows = rows.push(jv.as_object(item, key + " row")?) }
      Ok(Items(rows: rows, total: null))
    }
    Err(_) => Err(invalid("expected a list or an object with " + key + " in " + file))
  }
}

proc item_identity(source: Str, item: Map[Any]) -> Result[Str, Error] {
  let identity = jv.member(item, "id")
  if source in ["jobs", "check_runs", "statuses"] and identity != null {
    return Ok(source + ":id:" + evidence.py_text(identity))
  }
  Ok(source + ":row:" + evidence.json_digest(item)?)
}

proc reject_duplicates(source: Str, items: List[Map[Any]]) -> Result[Unit, Error] {
  var seen: Map[Int] = {}
  for position in range(items.len()) {
    let identity = item_identity(source, items[position])?
    if identity in seen {
      return Err(invalid(source + " row " + f"{position}" + " duplicates row " + f"{seen.get(identity) ?? 0}" + "; a repeated page is not a complete collection"))
    }
    seen = seen.set(identity, position)
  }
  Ok()
}

proc collect_jobs(job_pages: List[JobPage], expected_total: Int?) -> Result[JobsCollected, Error] {
  var rows: List[Map[Any]] = []
  var receipts: List[evidence.JobReceipt] = []
  var stats: List[PageStat] = []
  var kinds: List[RunKinds] = []
  for page in job_pages {
    let raw = page.label
    if page.rows.len() == 0 {
      return Err(invalid("jobs page " + raw + " is empty; an empty page cannot be attributed to a provider run"))
    }
    var page_receipts: List[evidence.JobReceipt] = []
    for position in range(page.rows.len()) {
      page_receipts = page_receipts.push(evidence.job_receipt(page.rows[position], "jobs page " + raw + " row " + f"{position}")?)
    }
    let runs = distinct([receipt.repo + "\t" + receipt.run_id for receipt in page_receipts]) |> sort()
    if runs.len() > 1 {
      let names = [item.replace("\t", with: "#") for item in runs]
      return Err(invalid("jobs page " + raw + " spans provider runs " + names.join(", ") + "; a page belongs to one run's collection"))
    }
    let repo = page_receipts[0].repo
    let run_id = page_receipts[0].run_id
    var attempt: Int? = null
    if page.attempt_listing {
      let attempts = ascending([receipt.run_attempt for receipt in page_receipts])
      var unique: List[Int] = []
      for item in attempts {
        if !(item in unique) { unique = unique.push(item) }
      }
      if unique.len() > 1 {
        return Err(invalid("attempt jobs page " + raw + " spans attempts " + [f"{item}" for item in unique].join(", ") + "; an attempt listing holds one attempt"))
      }
      attempt = unique[0]
    }
    let run_key = repo + "\t" + run_id
    var found_kind = false
    var next_kinds: List[RunKinds] = []
    for kind in kinds {
      if kind.key == run_key {
        found_kind = true
        next_kinds = next_kinds.push(RunKinds(key: run_key, run_id: run_id, all_attempts: kind.all_attempts or !page.attempt_listing, one_attempt: kind.one_attempt or page.attempt_listing))
      } else {
        next_kinds = next_kinds.push(kind)
      }
    }
    if !found_kind { next_kinds = next_kinds.push(RunKinds(key: run_key, run_id: run_id, all_attempts: !page.attempt_listing, one_attempt: page.attempt_listing)) }
    kinds = next_kinds
    let page_key = repo + "\t" + run_id + "\t" + padded(attempt ?? 0) + (if attempt == null { "-" } else { "+" })
    var found_stat = false
    var next_stats: List[PageStat] = []
    for stat in stats {
      if stat.key == page_key {
        found_stat = true
        var totals = stat.totals
        if page.total != null { totals = totals.push(page.total) }
        next_stats = next_stats.push(PageStat(key: page_key, repo: repo, run_id: run_id, attempt: attempt, size: stat.size + page.rows.len(), totals: totals))
      } else {
        next_stats = next_stats.push(stat)
      }
    }
    if !found_stat {
      var totals: List[Int] = []
      if page.total != null { totals = [page.total] }
      next_stats = next_stats.push(PageStat(key: page_key, repo: repo, run_id: run_id, attempt: attempt, size: page.rows.len(), totals: totals))
    }
    stats = next_stats
    rows = rows + page.rows
    receipts = receipts + page_receipts
  }
  for kind in (kinds |> sort-by .key) {
    if kind.all_attempts and kind.one_attempt {
      return Err(invalid("run " + kind.run_id + " mixes an all-attempt jobs listing (--jobs) with attempt listings (--attempt-jobs); their totals count different collections"))
    }
  }
  reject_duplicates("jobs", rows)?
  if expected_total != null and stats.len() != 1 {
    return Err(invalid("--total-jobs describes one collection, but the jobs span " + f"{stats.len()}" + " collections"))
  }
  var collections: List[evidence.CollectionState] = []
  for stat in (stats |> sort-by .key) {
    var scope = stat.repo + "/actions/runs/" + stat.run_id
    let attempt = stat.attempt
    if attempt != null { scope += "/attempts/" + f"{attempt}" }
    var totals: List[Int] = []
    for item in ascending(stat.totals) {
      if !(item in totals) { totals = totals.push(item) }
    }
    if totals.len() > 1 {
      return Err(invalid("jobs pages of " + scope + " disagree on total_count: " + [f"{item}" for item in totals].join(", ")))
    }
    let total: Int? = if totals.len() == 1 { totals[0] } else { null }
    collections = collections.push(evidence.CollectionState(
      endpoint: if attempt == null { "jobs" } else { "attempt_jobs" },
      scope: scope,
      total: total,
      rows: stat.size,
      complete: complete_collection(stat.size, total, expected_total),
    ))
  }
  Ok(JobsCollected(rows: rows, receipts: receipts, collections: collections))
}

proc designate_run(receipts: List[evidence.JobReceipt], repo: Str, run_id: Str, run_attempt: Int?, head: Str) -> Result[evidence.ProviderIdentity, Error] {
  let run_jobs = [receipt for receipt in receipts if receipt.run_id == run_id]
  if run_jobs.len() == 0 {
    return Err(invalid("--run-id " + run_id + " names no run in the jobs receipts; collect the designated run's jobs"))
  }
  let repos = distinct([receipt.repo for receipt in run_jobs]) |> sort()
  if repos != [repo] {
    return Err(invalid("--repo " + repo + " does not match the receipts' repository " + repos.join(", ")))
  }
  var latest = run_jobs[0].run_attempt
  for receipt in run_jobs {
    if receipt.run_attempt > latest { latest = receipt.run_attempt }
  }
  if run_attempt != null and run_attempt != latest {
    return Err(invalid("receipts show attempt " + f"{latest}" + " of run " + run_id + "; --run-attempt " + f"{run_attempt}" + " is not the governing attempt"))
  }
  let attempt_jobs = [receipt for receipt in run_jobs if receipt.run_attempt == latest]
  let heads = distinct([receipt.head_sha for receipt in attempt_jobs]) |> sort()
  if heads != [head] {
    return Err(invalid("run " + run_id + " ran " + heads.join(", ") + " but --head names " + head))
  }
  var created: List[Str] = []
  for receipt in attempt_jobs {
    let stamp = receipt.created_at
    if stamp != null { created = created.push(stamp) }
  }
  let earliest = evidence.earliest_time(created)?
  if earliest == null {
    return Err(invalid("run " + run_id + " attempt " + f"{latest}" + " jobs carry no created_at; the execution cannot be placed in time"))
  }
  Ok(evidence.ProviderIdentity(
    repo: repo,
    run_id: run_id,
    run_attempt: latest,
    head_sha: head,
    created_at: earliest,
    job_ids: [receipt.id for receipt in attempt_jobs] |> sort(),
  ))
}

proc read_required_gates(file: Str) -> Result[List[Entry], Error] {
  let loaded = model.load_json(fp"{file}")?
  let raw = match loaded.require(List[Any]) {
    Ok(items) => items
    Err(_) => { return Err(invalid("required file must be a list of {context, app}")) }
  }
  var required: List[Entry] = []
  for raw_entry in raw {
    let item = jv.as_object(raw_entry, "required entry")?
    let context = jv.opt_str_field(item, "context")
    if context == null or context == "" {
      return Err(invalid("required entries must be objects with a context"))
    }
    let app_value = jv.member(item, "app")
    var app: Str? = null
    if app_value != null {
      match app_value.require(Str) {
        Ok(text) => {
          if text == "" { return Err(invalid("required entry app must be a nonempty string or null")) }
          app = text
        }
        Err(_) => { return Err(invalid("required entry app must be a nonempty string or null")) }
      }
    }
    required = required.push(Entry(context: context, app: app))
  }
  for position in range(required.len()) {
    for earlier in range(position) {
      if required[earlier].context == required[position].context and required[earlier].app == required[position].app {
        return Err(invalid("required file lists the same context and App more than once"))
      }
    }
  }
  Ok(required)
}

proc dump_inputs(opts: cmdline.Opts) -> Result[Inputs, Error] {
  let jobs_flags = cmdline.repeated(opts, "jobs") ?? []
  let attempt_flags = cmdline.repeated(opts, "attempt_jobs") ?? []
  if jobs_flags.len() == 0 and attempt_flags.len() == 0 {
    return Err(invalid("collect requires --receipts, or --jobs or --attempt-jobs dumps for the designated run"))
  }
  for flag in ["checks", "statuses", "required"] {
    if cmdline.text(opts, flag) == null { return Err(invalid("collect from dumps requires --" + flag)) }
  }
  let head = cmdline.text(opts, "head") ?? ""
  var job_pages: List[JobPage] = []
  for raw in jobs_flags {
    let loaded = read_items(raw, "jobs")?
    job_pages = job_pages.push(JobPage(label: raw, rows: loaded.rows, total: loaded.total, attempt_listing: false))
  }
  for raw in attempt_flags {
    let loaded = read_items(raw, "jobs")?
    job_pages = job_pages.push(JobPage(label: raw, rows: loaded.rows, total: loaded.total, attempt_listing: true))
  }
  let collected = collect_jobs(job_pages, cmdline.whole(opts, "total_jobs"))?
  var collections = collected.collections
  let checks = read_items(cmdline.text(opts, "checks") ?? "", "check_runs")?
  reject_duplicates("check_runs", checks.rows)?
  collections = collections.push(evidence.CollectionState(endpoint: "check_runs", scope: head, total: checks.total, rows: checks.rows.len(), complete: complete_collection(checks.rows.len(), checks.total, cmdline.whole(opts, "total_checks"))))
  let statuses = read_items(cmdline.text(opts, "statuses") ?? "", "statuses")?
  reject_duplicates("statuses", statuses.rows)?
  collections = collections.push(evidence.CollectionState(endpoint: "statuses", scope: head, total: statuses.total, rows: statuses.rows.len(), complete: complete_statuses(statuses.rows.len(), statuses.total, cmdline.whole(opts, "total_statuses"))))
  let required = read_required_gates(cmdline.text(opts, "required") ?? "")?
  Ok(Inputs(jobs: collected.rows, receipts: collected.receipts, collections: collections, checks: checks.rows, statuses: statuses.rows, required: required, trigger: null, latest_attempt: null))
}

proc lowered(value: Any) -> Any {
  match value.require(Str) {
    Ok(text) => text.lower()
    Err(_) => null
  }
}

proc rollup_check_row(node: Map[Any], head: Str) -> Result[Map[Any], Error] {
  let suite_value = jv.member(node, "checkSuite")
  var app: Any = null
  var suite_row: Any = null
  var run_id: Any = null
  if suite_value != null {
    let suite = jv.as_object(suite_value, "checkSuite")?
    let app_value = jv.member(suite, "app")
    if app_value != null {
      let found = jv.as_object(app_value, "app")?
      app = {slug: jv.member(found, "slug"), id: jv.member(found, "databaseId")}
    }
    suite_row = {id: jv.member(suite, "databaseId")}
    let run_value = jv.member(suite, "workflowRun")
    if run_value != null { run_id = jv.member(jv.as_object(run_value, "workflowRun")?, "databaseId") }
  }
  Ok({
    id: jv.member(node, "databaseId"),
    name: jv.member(node, "name"),
    status: lowered(jv.member(node, "status")),
    conclusion: lowered(jv.member(node, "conclusion")),
    started_at: jv.member(node, "startedAt"),
    completed_at: jv.member(node, "completedAt"),
    head_sha: head,
    app: app,
    check_suite: suite_row,
    workflow_run_id: run_id,
    details_url: jv.member(node, "detailsUrl"),
  })
}

proc rollup_status_row(node: Map[Any]) -> Result[Map[Any], Error] {
  let creator_value = jv.member(node, "creator")
  var creator: Any = null
  if creator_value != null {
    let actor = jv.as_object(creator_value, "creator")?
    let login = jv.opt_str_field(actor, "login") ?? ""
    let named = if jv.opt_str_field(actor, "__typename") == "Bot" { login + "[bot]" } else { login }
    creator = {login: named}
  }
  Ok({
    context: jv.member(node, "context"),
    state: lowered(jv.member(node, "state")),
    created_at: jv.member(node, "createdAt"),
    updated_at: jv.member(node, "updatedAt"),
    target_url: jv.member(node, "targetUrl"),
    creator: creator,
  })
}

proc required_app(app_id: Int?, slugs: List[Slug]) -> Str? {
  if app_id == null { return null }
  if app_id == ghapi.GITHUB_ACTIONS_APP_ID { return GITHUB_ACTIONS_SLUG }
  for item in slugs {
    if item.app_id == app_id { return item.slug }
  }
  "app-id:" + f"{app_id}"
}

proc check_receipts(value: Any, file: Str) -> Result[Map[Any], Error] {
  let bundle = jv.as_object(value, "receipts " + file)?
  let schema = jv.member(bundle, "schema")
  if jv.strict_int(schema) != RECEIPTS_SCHEMA {
    return Err(invalid("receipts " + file + " has schema " + pyjson.dumps_default(schema)? + "; this tool reads schema " + f"{RECEIPTS_SCHEMA}"))
  }
  for key in ["repo", "run_id", "head_sha", "branch", "transport", "fetched_at"] {
    let _ = jv.as_str(jv.member(bundle, key), "receipts." + key)?
  }
  match ghapi.parse(jv.member(bundle, "run"), "WorkflowRun", "receipts run") {
    Ok(_) => {}
    Err(failure) => { return Err(invalid(file + ": " + failure.message)) }
  }
  match ghapi.parse(jv.member(bundle, "jobs"), "WorkflowJobs", "receipts jobs") {
    Ok(_) => {}
    Err(failure) => { return Err(invalid(file + ": " + failure.message)) }
  }
  match ghapi.parse(jv.member(bundle, "rollup"), "StatusCheckRollup", "receipts rollup") {
    Ok(_) => {}
    Err(failure) => { return Err(invalid(file + ": " + failure.message)) }
  }
  match ghapi.parse_list(jv.member(bundle, "rules"), "BranchRule", "receipts rules") {
    Ok(_) => {}
    Err(failure) => { return Err(invalid(file + ": " + failure.message)) }
  }
  match ghapi.parse(jv.member(bundle, "protection"), "Branch", "receipts protection") {
    Ok(_) => {}
    Err(failure) => { return Err(invalid(file + ": " + failure.message)) }
  }
  Ok(bundle)
}

proc receipt_inputs(opts: cmdline.Opts) -> Result[Inputs, Error] {
  var dump_flags: List[Str] = []
  for flag in ["jobs", "attempt_jobs", "checks", "statuses", "total_jobs", "total_checks", "total_statuses"] {
    if cmdline.text(opts, flag) != null or cmdline.whole(opts, flag) != null or cmdline.repeated(opts, flag) != null {
      dump_flags = dump_flags.push("--" + flag.replace("_", with: "-"))
    }
  }
  if dump_flags.len() > 0 {
    return Err(invalid("--receipts already holds the provider data; drop " + dump_flags.join(", ")))
  }
  let file = cmdline.text(opts, "receipts") ?? ""
  let repo = cmdline.text(opts, "repo") ?? ""
  let run_id = cmdline.text(opts, "run_id") ?? ""
  let head = cmdline.text(opts, "head") ?? ""
  let bundle = check_receipts(model.load_json(fp"{file}")?, file)?
  let run_doc = jv.as_object(jv.member(bundle, "run"), "receipts run")?
  let bundle_repo = jv.opt_str_field(bundle, "repo") ?? ""
  let bundle_run = jv.opt_str_field(bundle, "run_id") ?? ""
  let run_text = evidence.py_text(jv.member(run_doc, "id"))
  if bundle_repo != repo or bundle_run != run_id or run_text != run_id {
    return Err(invalid("receipts describe " + bundle_repo + " run " + bundle_run + ", not --repo " + repo + " --run-id " + run_id))
  }
  let run_head = jv.opt_str_field(run_doc, "head_sha") ?? ""
  if run_head != head or (jv.opt_str_field(bundle, "head_sha") ?? "") != head {
    return Err(invalid("receipts ran " + run_head + " but --head names " + head))
  }
  let rules = jv.as_list(jv.member(bundle, "rules"), "receipts rules")?
  let protection = jv.as_object(jv.member(bundle, "protection"), "receipts protection")?
  let required_checks = match ghapi.required_checks(rules, protection) {
    Ok(found) => found
    Err(failure) => { return Err(invalid(file + ": " + failure.message)) }
  }
  let jobs_page = jv.as_object(jv.member(bundle, "jobs"), "receipts jobs")?
  var job_rows: List[Map[Any]] = []
  for job in jv.as_list(jv.member(jobs_page, "jobs"), "receipts jobs")? {
    job_rows = job_rows.push(jv.as_object(job, "receipts job")?)
  }
  let collected = collect_jobs([JobPage(label: file + " jobs", rows: job_rows, total: jv.strict_int(jv.member(jobs_page, "total_count")), attempt_listing: false)], null)?
  var collections = collected.collections
  let rollup = jv.as_object(jv.member(bundle, "rollup"), "receipts rollup")?
  var checks: List[Map[Any]] = []
  var statuses: List[Map[Any]] = []
  var slugs: List[Slug] = []
  let nodes = jv.as_list(jv.member(rollup, "nodes"), "rollup nodes")?
  for raw in nodes {
    let node = jv.as_object(raw, "rollup node")?
    if jv.opt_str_field(node, "__typename") == "CheckRun" {
      let suite_value = jv.member(node, "checkSuite")
      if suite_value != null {
        let app_value = jv.member(jv.as_object(suite_value, "checkSuite")?, "app")
        if app_value != null {
          let app = jv.as_object(app_value, "app")?
          let app_id = jv.strict_int(jv.member(app, "databaseId"))
          if app_id != null { slugs = slugs.push(Slug(app_id: app_id, slug: jv.opt_str_field(app, "slug") ?? "")) }
        }
      }
      checks = checks.push(rollup_check_row(node, head)?)
    } else {
      statuses = statuses.push(rollup_status_row(node)?)
    }
  }
  reject_duplicates("check_runs", checks)?
  let total = jv.strict_int(jv.member(rollup, "total_count"))
  let complete = ((jv.member(rollup, "complete")).require(Bool) ?? false) and nodes.len() == (total ?? -1)
  collections = collections.push(evidence.CollectionState(endpoint: "status_check_rollup", scope: head, total: total, rows: nodes.len(), complete: complete))
  var required: List[Entry] = []
  for check in required_checks {
    required = required.push(Entry(context: check.context, app: required_app(check.app_id, slugs)))
  }
  let required_flag = cmdline.text(opts, "required")
  if required_flag != null {
    if required.len() > 0 { return Err(invalid("--required cannot replace required checks from GitHub")) }
    required = read_required_gates(required_flag)?
  } else if required.len() == 0 {
    return Err(invalid("no required checks are configured for " + (jv.opt_str_field(bundle, "branch") ?? "") + "; pass --required with the campaign's gate policy"))
  }
  let started = jv.opt_str_field(run_doc, "run_started_at")
  let trigger = if started != null { started } else { jv.opt_str_field(run_doc, "created_at") }
  Ok(Inputs(jobs: collected.rows, receipts: collected.receipts, collections: collections, checks: checks, statuses: statuses, required: required, trigger: trigger, latest_attempt: jv.strict_int(jv.member(run_doc, "run_attempt"))))
}

proc reject_mixed_runs(head: Str, jobs: List[Map[Any]], checks: List[Map[Any]]) -> Result[Unit, Error] {
  var observed: List[Str] = []
  for item in jobs + checks {
    let sha = jv.opt_str_field(item, "head_sha")
    if sha != null and sha != "" and !(sha in observed) { observed = observed.push(sha) }
  }
  let sorted_shas = observed |> sort()
  if sorted_shas.len() > 1 {
    return Err(invalid("dumps span revisions " + sorted_shas.join(", ") + "; collect one revision per evidence file"))
  }
  if sorted_shas.len() > 0 and !(head in sorted_shas) {
    return Err(invalid("dumps identify " + sorted_shas.join(", ") + " but --head names " + head))
  }
  Ok()
}

proc is_glob(text: Str) -> Bool {
  "*" in text or "?" in text or "[" in text
}

proc expected_job(item: Any, where: Str) -> Result[observe.ExpectedJob, Error] {
  match item.require(Str) {
    Ok(name) => {
      if is_glob(name) {
        let shown = pyjson.dumps_default(name)?
        return Err(invalid(where + " " + shown + " is a job family; write {\"match\": " + shown + ", \"instances\": N} so every expected instance is counted"))
      }
      return Ok(observe.ExpectedJob(pattern: name, instances: 1))
    }
    Err(_) => {}
  }
  let family = jv.as_object(item, where)?
  var unknown: List[Str] = []
  for key in family.keys() {
    if key != "match" and key != "instances" { unknown = unknown.push(key) }
  }
  if unknown.len() > 0 { return Err(invalid(where + " has unknown keys: " + unknown.join(", "))) }
  let instances = jv.as_int(jv.member(family, "instances"), where + ".instances")?
  if instances < 1 { return Err(invalid(where + ".instances must be at least 1")) }
  Ok(observe.ExpectedJob(pattern: jv.as_str(jv.member(family, "match"), where + ".match")?, instances: instances))
}

proc expected_alternatives(spec: Map[Any]) -> Result[List[List[observe.ExpectedJob]], Error] {
  var groups: List[List[observe.ExpectedJob]] = []
  let items = jv.as_list(jv.member(spec, "jobs"), "--expected-work.jobs")?
  for position in range(items.len()) {
    let where = "--expected-work.jobs entry " + f"{position}"
    match items[position].require(List[Any]) {
      Ok(choices) => {
        if choices.len() == 0 { return Err(invalid(where + " names no job")) }
        var alternatives: List[observe.ExpectedJob] = []
        for index in range(choices.len()) {
          alternatives = alternatives.push(expected_job(choices[index], where + " alternative " + f"{index}")?)
        }
        groups = groups.push(alternatives)
      }
      Err(_) => { groups = groups.push([expected_job(items[position], where)?]) }
    }
  }
  if groups.len() == 0 { return Err(invalid("--expected-work must name at least one expected job")) }
  Ok(groups)
}

proc given(opts: cmdline.Opts, dest: Str) -> Str? {
  let value = cmdline.text(opts, dest)
  if value == null or value == "" { return null }
  value
}

proc assess_work(opts: cmdline.Opts, designated: List[evidence.JobReceipt], unobserved: List[Str]) -> Result[evidence.WorkState, Error] {
  var work = evidence.WorkState(expected: null, expected_digest: null, missing: [], executed: null, tests: null, correctness: null)
  let expected_file = given(opts, "expected_work")
  if expected_file != null {
    let spec = jv.as_object(model.load_json(fp"{expected_file}")?, "--expected-work")?
    var missing: List[Str] = []
    for alternatives in expected_alternatives(spec)? {
      var gaps: List[Str] = []
      var satisfied = false
      for choice in alternatives {
        let gap = observe.coverage_gap(choice, designated)?
        if gap == null { satisfied = true } else { gaps = gaps.push(gap) }
      }
      if !satisfied { missing = missing.push(gaps.join(" | ")) }
    }
    work.expected = spec
    work.expected_digest = evidence.json_digest(spec)?
    work.missing = missing
    if missing.len() == 0 {
      work.executed = true
    } else if unobserved.len() == 0 {
      work.executed = false
    }
  }
  let tests_file = given(opts, "executed_tests")
  if tests_file != null {
    let listed = jv.as_str_list(model.load_json(fp"{tests_file}")?, "--executed-tests")?
    let tests = distinct(listed) |> sort()
    if tests.len() == 0 { return Err(invalid("--executed-tests names no test")) }
    work.tests = evidence.TestsState(count: tests.len(), digest: evidence.json_digest(tests)?)
  }
  let correctness_file = given(opts, "correctness")
  if correctness_file != null {
    let oracle = jv.as_object(model.load_json(fp"{correctness_file}")?, "--correctness")?
    work.correctness = evidence.CorrectnessState(oracle: jv.as_str(jv.member(oracle, "oracle"), "--correctness.oracle")?, passed: jv.as_bool(jv.member(oracle, "passed"), "--correctness.passed")?)
  }
  Ok(work)
}

proc summarize_step(step: Any) -> Result[Map[Any], Error] {
  let record = jv.as_object(step, "step")?
  Ok({
    name: jv.opt_str_field(record, "name"),
    conclusion: jv.opt_str_field(record, "conclusion"),
    duration_s: observe.step_duration(jv.member(record, "started_at"), jv.member(record, "completed_at")),
  })
}

proc summarize_job(job: Map[Any], receipt: evidence.JobReceipt) -> Result[Map[Any], Error] {
  var steps: List[Any] = []
  match jv.member(job, "steps").require(List[Any]) {
    Ok(raw) => {
      for step in raw { steps = steps.push(summarize_step(step)?) }
    }
    Err(_) => {}
  }
  Ok({
    id: receipt.id,
    run_id: receipt.run_id.parse_int() ?? 0,
    run_attempt: receipt.run_attempt,
    run_url: jv.opt_str_field(job, "run_url"),
    head_sha: receipt.head_sha,
    name: receipt.name,
    conclusion: receipt.conclusion,
    status: receipt.status,
    created_at: receipt.created_at,
    started_at: receipt.started_at,
    completed_at: receipt.completed_at,
    duration_s: observe.step_duration(receipt.started_at, receipt.completed_at),
    labels: jv.member(job, "labels"),
    steps: steps,
  })
}

proc app_of(row: Map[Any]) -> Map[Any] {
  match jv.member(row, "app").require(Map[Any]) {
    Ok(found) => found
    Err(_) => empty_object()
  }
}

proc empty_object() -> Map[Any] {
  let none: Map[Any] = {}
  none
}

proc summarize_check(row: Map[Any]) -> Map[Any] {
  let app = app_of(row)
  {
    id: jv.strict_int(jv.member(row, "id")),
    head_sha: jv.opt_str_field(row, "head_sha"),
    name: jv.opt_str_field(row, "name"),
    app: jv.opt_str_field(app, "slug"),
    conclusion: jv.opt_str_field(row, "conclusion"),
    state: jv.opt_str_field(row, "status"),
    started_at: jv.opt_str_field(row, "started_at"),
    completed_at: jv.opt_str_field(row, "completed_at"),
    duration_s: observe.step_duration(jv.member(row, "started_at"), jv.member(row, "completed_at")),
  }
}

type NamedGate = {name: Str, gate: evidence.Gate}

proc gate_key(contexts: List[Str], entry: Entry) -> Str {
  var count = 0
  for context in contexts {
    if context == entry.context { count += 1 }
  }
  if count == 1 { entry.context } else { entry.context + " [" + evidence.py_text(entry.app) + "]" }
}

proc observe_gate(entry: Entry, receipts: List[evidence.JobReceipt], checks: List[Map[Any]], statuses: List[Map[Any]], job_ids: List[Int]) -> List[evidence.Observation] {
  var observations: List[evidence.Observation] = []
  let app = entry.app
  if app == null or app == GITHUB_ACTIONS_SLUG {
    for receipt in receipts {
      if receipt.name == entry.context {
        observations = observations.push(observe.gate_observation("actions", "github-actions", receipt.id, receipt.run_id, receipt.run_attempt, receipt.status ?? "completed", receipt.conclusion, receipt.started_at, receipt.completed_at))
      }
    }
  }
  for row in checks {
    let name = evidence.py_text(jv.member(row, "name"))
    let slug = evidence.py_text(jv.member(app_of(row), "slug"))
    if name != entry.context { continue }
    if app != null and slug != app { continue }
    let identity = jv.strict_int(jv.member(row, "id"))
    if slug == "github-actions" and identity != null and identity in job_ids { continue }
    let state = if "status" in row { evidence.py_text(jv.member(row, "status")) } else { "completed" }
    observations = observations.push(observe.gate_observation("check-runs", slug, identity, null, null, state, jv.member(row, "conclusion"), jv.member(row, "started_at"), jv.member(row, "completed_at")))
  }
  for status in statuses {
    if evidence.py_text(jv.member(status, "context")) != entry.context { continue }
    var creator_record: Map[Any] = {}
    match jv.member(status, "creator").require(Map[Any]) {
      Ok(found) => { creator_record = found }
      Err(_) => {}
    }
    let creator_name = jv.opt_str_field(creator_record, "login")
    if app != null and app != "github-actions" { continue }
    if app == "github-actions" and creator_name != "github-actions[bot]" { continue }
    let state = evidence.py_text(jv.member(status, "state"))
    let conclusion: Str? = match state {
      "success" => "success"
      "failure" => "failure"
      "error" => "failure"
      "pending" => null
      "expected" => null
      else => state
    }
    let finished = conclusion != null and conclusion in observe.TERMINAL
    let completed: Any = if finished { jv.member(status, "updated_at") } else { null }
    observations = observations.push(observe.gate_observation("statuses", creator_name, jv.strict_int(jv.member(status, "id")), null, null, if finished { "completed" } else { "queued" }, conclusion, jv.member(status, "created_at"), completed))
  }
  observations
}

proc names_where(gates: List[NamedGate], wanted: List[evidence.GateOutcome]) -> List[Str] {
  var found: List[Str] = []
  for item in gates {
    if item.gate.state in wanted { found = found.push(item.name) }
  }
  found |> sort()
}

proc completed_of(gate: evidence.Gate) -> Str {
  gate.completed_at ?? ""
}

proc number_map(opts: cmdline.Opts, dest: Str) -> Result[Map[Any]?, Error] {
  let file = given(opts, dest)
  if file == null { return Ok(null) }
  match model.load_json(fp"{file}")?.require(Map[Any]) {
    Ok(table) => Ok(table)
    Err(_) => Err(invalid("--" + dest + " must be a JSON object"))
  }
}

## Normalize fetched receipts or provider dumps into evidence.
export proc collect(opts: cmdline.Opts) -> Result[Int, Error] {
  let repo = cmdline.text(opts, "repo") ?? ""
  let run_id = cmdline.text(opts, "run_id") ?? ""
  let head = cmdline.text(opts, "head") ?? ""
  if repo == "" or run_id == "" or head == "" {
    return Err(invalid("collect requires --repo, --run-id, and --head provider selectors"))
  }
  let inputs = if cmdline.text(opts, "receipts") != null { receipt_inputs(opts)? } else { dump_inputs(opts)? }
  if inputs.required.len() == 0 {
    return Err(invalid("no required checks define this run's gates; a run with no gates cannot be complete"))
  }
  reject_mixed_runs(head, inputs.jobs, inputs.checks)?
  let provider = designate_run(inputs.receipts, repo, run_id, cmdline.whole(opts, "run_attempt"), head)?
  let latest_attempt = inputs.latest_attempt
  if latest_attempt != null and provider.run_attempt != latest_attempt {
    return Err(invalid("the run receipt names attempt " + f"{latest_attempt}" + " but the jobs reach attempt " + f"{provider.run_attempt}" + "; refetch the run"))
  }
  let trigger_option = cmdline.text(opts, "trigger")
  let trigger_text = if trigger_option != null { trigger_option } else { inputs.trigger }
  if trigger_text == null { return Err(invalid("collect from dumps requires --trigger")) }
  let trigger = clock.parse_time(trigger_text)?
  if trigger > clock.parse_time(provider.created_at)? {
    return Err(invalid("trigger " + trigger_text + " is after run " + provider.run_id + " created its first job at " + provider.created_at))
  }
  let job_ids = [receipt.id for receipt in inputs.receipts]
  let contexts = [entry.context for entry in inputs.required]
  var named: List[NamedGate] = []
  var gates: Map[evidence.Gate] = {}
  for entry in inputs.required {
    let key = gate_key(contexts, entry)
    let observations = observe_gate(entry, inputs.receipts, inputs.checks, inputs.statuses, job_ids)
    let resolution = observe.resolve_gate(observations)
    let via = resolution.via
    let gate = evidence.Gate(
      context: entry.context,
      required_app: entry.app,
      state: resolution.state,
      observations: observations,
      attempts: observations.len(),
      completed_at: if via != null { via.completed_at } else { null },
      duration_s: if via != null { via.duration_s } else { null },
      via: if via != null { via.source } else { null },
    )
    named = named.push(NamedGate(name: key, gate: gate))
    gates = gates.set(key, gate)
  }
  let unobserved = names_where(named, [.GateUnobserved, .GateRunning, .GateUnresolved])
  let failed = names_where(named, [.GateFailure, .GateCancelled, .GateTimedOut, .GateCanceled])
  let skipped = names_where(named, [.GateSkipped])
  var designated: List[evidence.JobReceipt] = []
  for receipt in inputs.receipts {
    if receipt.run_id == provider.run_id and receipt.run_attempt == provider.run_attempt { designated = designated.push(receipt) }
  }
  let work = assess_work(opts, designated, unobserved)?
  var results_known = unobserved.len() == 0
  for collection in inputs.collections {
    if !collection.complete { results_known = false }
  }
  var acceptable = unobserved.len() == 0
  var completions_known = unobserved.len() == 0
  for item in named {
    if !(item.gate.state in [evidence.GateSuccess, evidence.GateSkipped]) { acceptable = false }
    if item.gate.completed_at == null { completions_known = false }
  }
  let complete_run = results_known and acceptable and completions_known
  var wall_s: Float? = null
  var critical_gate: Str? = null
  if unobserved.len() == 0 and named.len() > 0 {
    var latest: Str? = null
    for item in named {
      let finished = item.gate.completed_at
      if finished != null and (latest == null or finished > (latest ?? "")) { latest = finished }
    }
    if latest != null {
      wall_s = clock.seconds_between(trigger_text, latest)?
      var best = named[0]
      for item in named {
        if completed_of(item.gate) > completed_of(best.gate) { best = item }
      }
      critical_gate = best.name
    }
  }
  var components: Map[Float?] = {queue_s: null, runner_wait_s: null, setup_s: null, execution_s: null, downstream_s: null}
  let override = number_map(opts, "components")?
  if override != null {
    for name in ["queue_s", "runner_wait_s", "setup_s", "execution_s", "downstream_s"] {
      if !(name in override) { continue }
      let number = jv.number_of(jv.member(override, name))
      if number == null { return Err(invalid("--components." + name + " is not a number")) }
      components = components.set(name, number)
    }
  }
  var job_rows: List[Any] = []
  for position in range(inputs.jobs.len()) {
    job_rows = job_rows.push(summarize_job(inputs.jobs[position], inputs.receipts[position])?)
  }
  var skipped_names: List[Str] = []
  for receipt in designated {
    if receipt.conclusion == "skipped" and !(receipt.name in skipped_names) { skipped_names = skipped_names.push(receipt.name) }
  }
  var check_rows: List[Any] = []
  for row in inputs.checks { check_rows = check_rows.push(summarize_check(row)) }
  let constituents: Map[Any] = {jobs: job_rows, skipped_jobs: skipped_names |> sort(), check_runs: check_rows}
  var metrics: Map[Float] = {}
  let extra = number_map(opts, "metrics")?
  if extra != null {
    if "wall_s" in extra { return Err(invalid("wall_s is a provider-derived metric and cannot be overridden by --metrics")) }
    for name in extra.keys() {
      let number = jv.number_of(jv.member(extra, name))
      if number == null or !jv.finite(number) { return Err(invalid("--metrics value for " + name + " is not a finite number")) }
      metrics = metrics.set(name, number)
    }
  }
  if wall_s != null { metrics = metrics.set("wall_s", wall_s) }
  let record = evidence.EvidenceRecord(
    schema: evidence.EVIDENCE_SCHEMA,
    scenario: cmdline.text(opts, "scenario") ?? "",
    contract_digest: cmdline.text(opts, "contract_digest"),
    trigger: trigger_text,
    head: head,
    base: cmdline.text(opts, "base"),
    merge_revision: cmdline.text(opts, "merge_revision"),
    runner_class: cmdline.text(opts, "runner_class"),
    cache: cmdline.text(opts, "cache"),
    coverage: cmdline.text(opts, "coverage"),
    balancer: cmdline.text(opts, "balancer"),
    selection: cmdline.text(opts, "selection"),
    shards: cmdline.text(opts, "shards"),
    provider: provider,
    collections: inputs.collections,
    gates: gates,
    constituents: constituents,
    unobserved: unobserved,
    failed: failed,
    skipped: skipped,
    wall_s: wall_s,
    critical_gate: critical_gate,
    components: components,
    component_notes: ["components stay null where the provider dump does not expose them;", "pass --components with caller-derived values to fill them in."],
    metrics: metrics,
    work: work,
    complete_run: complete_run,
    readiness: evidence.Readiness(results_known: results_known, acceptable: acceptable, completions_known: completions_known, work_executed: work.executed),
    collected_at: clock.utc_now(false)?,
  )
  let out = cmdline.text(opts, "out") ?? ""
  model.write_json(fp"{out}", model.to_any(record)?)?
  io.write_stdout(out + "\n")?
  Ok(0)
}

type StepJob = {id: Int, started_at: Str?, completed_at: Str?, labels: Any, steps: Any}
type RepeatedStep = {name: Str, labels: List[Str], job_ids: List[Int], observed_s: Float}

pure labels_before(left: List[Str], right: List[Str]) -> Bool {
  for i in range(if left.len() < right.len() { left.len() } else { right.len() }) {
    if left[i] != right[i] { return left[i] < right[i] }
  }
  left.len() < right.len()
}

proc repeated_steps(jobs: List[StepJob]) -> List[RepeatedStep] {
  var groups: List[RepeatedStep] = []
  for job in jobs {
    let labels = (job.labels.require(List[Str]) ?? []) |> sort()
    if labels.is_empty() or [label for label in labels if label.trim() == ""].len() > 0 { continue }
    let steps = job.steps.require(List[Map[Any]]) ?? []
    for step in steps {
      let name = jv.opt_str_field(step, "name") ?? ""
      if name.trim() == "" or jv.opt_str_field(step, "status") != "completed" or jv.opt_str_field(step, "conclusion") != "success" { continue }
      if [other for other in steps if jv.opt_str_field(other, "name") == name].len() != 1 { continue }
      let started = jv.member(step, "started_at")
      let completed = jv.member(step, "completed_at")
      let seconds = observe.step_duration(started, completed)
      let after_start = observe.step_duration(job.started_at, started)
      let before_end = observe.step_duration(completed, job.completed_at)
      if seconds == null or seconds <= 0.0 or after_start == null or after_start < 0.0 or before_end == null or before_end < 0.0 { continue }
      var found = false
      for i in range(groups.len()) {
        let group = groups[i]
        if group.name == name and group.labels == labels {
          groups[i] = RepeatedStep(name:, labels:, job_ids: group.job_ids + [job.id], observed_s: group.observed_s + seconds)
          found = true
          break
        }
      }
      if !found { groups += [RepeatedStep(name:, labels:, job_ids: [job.id], observed_s: seconds)] }
    }
  }
  var ordered: List[RepeatedStep] = []
  for group in groups {
    if group.job_ids.len() < 2 { continue }
    let item = RepeatedStep(name: group.name, labels: group.labels, job_ids: group.job_ids |> sort(), observed_s: group.observed_s)
    var position = 0
    for current in ordered {
      if item.name < current.name or (item.name == current.name and labels_before(item.labels, current.labels)) { break }
      position += 1
    }
    ordered = ordered[0..position] + [item] + ordered[position..ordered.len()]
  }
  ordered |> sort-by(desc: true) .observed_s
}

## Print job diagnostics for one attempt in a saved receipt; this is not a gate verdict.
export proc inspect(opts: cmdline.Opts) -> Result[Int, Error] {
  let file = cmdline.text(opts, "receipts") ?? ""
  let bundle = check_receipts(model.load_json(fp"{file}")?, file)?
  let run_doc = jv.as_object(jv.member(bundle, "run"), "receipts run")?
  let repo = jv.opt_str_field(bundle, "repo") ?? ""
  let run_id = jv.opt_str_field(bundle, "run_id") ?? ""
  let head = jv.opt_str_field(bundle, "head_sha") ?? ""
  if run_id != evidence.py_text(jv.member(run_doc, "id")) or head != (jv.opt_str_field(run_doc, "head_sha") ?? "") {
    return Err(invalid("receipt run ID or head does not match its run metadata"))
  }
  let latest = jv.strict_int(jv.member(run_doc, "run_attempt")) ?? 0
  let attempt = cmdline.whole(opts, "attempt") ?? latest
  let limit = cmdline.whole(opts, "limit") ?? 10
  if attempt < 1 or attempt > latest { return Err(invalid("attempt is not in this receipt's run history")) }
  if limit < 1 { return Err(invalid("--limit must be positive")) }
  let page = jv.as_object(jv.member(bundle, "jobs"), "receipts jobs")?
  let raw = jv.as_list(jv.member(page, "jobs"), "receipts jobs")?
  if jv.strict_int(jv.member(page, "total_count")) != raw.len() {
    return Err(invalid("incomplete jobs receipt: its row count does not match total_count"))
  }
  var rows: List[Map[Any]] = []
  for item in raw { rows = rows.push(jv.as_object(item, "receipts job")?) }
  reject_duplicates("jobs", rows)?
  var timed_seconds = 0.0
  var timed_jobs = 0
  var failed_seconds = 0.0
  var cancelled_seconds = 0.0
  var unassigned_count = 0
  var ranked: List[InspectJob] = []
  var shards: List[observe.Shard] = []
  var step_jobs: List[StepJob] = []
  for i in range(rows.len()) {
    let job = rows[i]
    let receipt = evidence.job_receipt(job, "receipts job " + f"{i}")?
    if receipt.repo != repo or receipt.run_id != run_id or receipt.head_sha != head or (receipt.run_attempt < 1 or receipt.run_attempt > latest) {
      return Err(invalid("receipt job does not match its repository, run, head or attempt"))
    }
    if receipt.run_attempt != attempt { continue }
    let timing = job_timing(receipt.status)
    let conclusion = job_conclusion(receipt.conclusion)
    let successful = timing == .JobCompleted and conclusion == .JobSuccess
    let cancelled = timing == .JobCompleted and conclusion == .JobCancelled
    let raw_wait = observe.step_duration(receipt.created_at, receipt.started_at)
    let runner_name = jv.member(job, "runner_name")
    let empty_steps = if let Ok(steps) = jv.member(job, "steps").require(List[Any]) { steps.is_empty() } else { false }
    let unassigned = cancelled and jv.strict_int(jv.member(job, "runner_id")) == 0 and "runner_name" in job and (runner_name == null or runner_name == "") and empty_steps and receipt.created_at != null and receipt.created_at == receipt.started_at and raw_wait == 0.0
    if unassigned { unassigned_count += 1 }
    let raw_elapsed = observe.step_duration(receipt.started_at, receipt.completed_at)
    let elapsed = if !unassigned and timing == .JobCompleted and conclusion != .JobSkipped and raw_elapsed != null and raw_elapsed >= 0.0 { raw_elapsed } else { null }
    if successful and elapsed != null {
      step_jobs += [StepJob(id: receipt.id, started_at: receipt.started_at, completed_at: receipt.completed_at, labels: jv.member(job, "labels"), steps: jv.member(job, "steps"))]
    }
    # A queued provider row can carry a placeholder started_at equal to created_at.
    # Report only its observed waiting age, never a completed start interval.
    let waiting = timing == .JobWaiting
    let observed = jv.opt_str_field(bundle, "fetched_at")
    let observed_wait = observe.step_duration(receipt.created_at, observed)
    let observed_running = observe.step_duration(receipt.started_at, observed)
    let wait_seconds = if !unassigned and !waiting and conclusion != .JobSkipped and raw_wait != null and raw_wait >= 0.0 { raw_wait } else { null }
    let cancellation_wait = if unassigned and raw_elapsed != null and raw_elapsed >= 0.0 { raw_elapsed } else { null }
    let waiting_age = if waiting and observed_wait != null and observed_wait >= 0.0 { observed_wait } else { null }
    let running_age = if timing == .JobRunning and wait_seconds != null and observed_running != null and observed_running >= 0.0 { observed_running } else { null }
    if let shard = observe.shard(receipt.name, jv.member(job, "labels"), if successful { elapsed } else { null }) {
      shards += [shard]
    }
    var value = summarize_job(job, receipt)?
    if let seconds = elapsed {
      timed_seconds += seconds
      timed_jobs += 1
      if conclusion == .JobFailure or conclusion == .JobTimedOut { failed_seconds += seconds }
      if cancelled { cancelled_seconds += seconds }
    }
    value = value.set("duration_s", elapsed).set("job_created_to_started_s", wait_seconds).set("job_created_to_cancelled_s", cancellation_wait).set("waiting_as_of_receipt_s", waiting_age).set("running_as_of_receipt_s", running_age)
    ranked += [InspectJob(
      id: receipt.id, name: receipt.name, started_at: receipt.started_at, completed_at: receipt.completed_at,
      started: wait_seconds != null and (timing == .JobCompleted or timing == .JobRunning), timed: elapsed != null,
      rank: (0.0 - ((elapsed ?? -1.0) * 1000.0)).floor()?, retain: !successful or elapsed == null, value: value,
    )]
  }
  if ranked.len() == 0 { return Err(invalid("receipt has no job observations for the selected attempt")) }
  var jobs: List[Map[Any]] = []
  var normal = 0
  var omitted = 0
  let by_id = ranked |> sort-by .id
  for job in (by_id |> sort-by .rank) {
    if job.retain or normal < limit {
      jobs = jobs.push(job.value)
      if !job.retain { normal += 1 }
    } else { omitted += 1 }
  }
  var report: Map[Any] = {
    repo: repo, run_id: run_id, head_sha: head, run_attempt: attempt, latest_receipt_attempt: latest,
    event: jv.opt_str_field(run_doc, "event"), run_created_at: jv.opt_str_field(run_doc, "created_at"),
    fetched_at: jv.opt_str_field(bundle, "fetched_at"), observed_jobs: ranked.len(),
    omitted_successful_jobs: omitted, jobs: jobs,
    shard_spreads: observe.shard_spreads(shards),
    repeated_steps: repeated_steps(step_jobs),
    attempt_cost: {timed_jobs: timed_jobs, observed_job_seconds: timed_seconds, failed_job_seconds: failed_seconds, cancelled_job_seconds: cancelled_seconds, unassigned_cancellations: unassigned_count},
  }
  if run_scope(run_doc) == .MergeGroup {
    report = report.set("merge_group", {
      combined_sha: head, timed_jobs: timed_jobs, observed_job_seconds: timed_seconds,
    })
  }
  let log_flags = cmdline.repeated(opts, "job_log") ?? []
  if !log_flags.is_empty() {
    var logs: List[Map[Any]] = []
    var seen = []
    for flag in log_flags {
      let parts = flag.split("=", 1)
      return Err(invalid("--job-log expects ID=PATH")) when parts.len() != 2 or parts[1] == ""
      let job = inspect_job(ranked, parts[0])?
      return Err(invalid("duplicate --job-log job ID")) when job.id in seen
      seen += [job.id]
      let restores = cache_log.parse(fp"{parts[1]}".read_text()?)?
      logs += [{job_id: job.id, cache_restores: restores}]
    }
    report = report.set("cache_logs", logs)
  }
  let handoff_flags = cmdline.repeated(opts, "handoff") ?? []
  if !handoff_flags.is_empty() {
    let handoffs: List[Map[Any]] = collect {
      for flag in handoff_flags {
        let parts = flag.split(":")
        return Err(invalid("--handoff expects PRODUCER_ID:CONSUMER_ID")) when parts.len() != 2
        let producer = inspect_job(ranked, parts[0])?
        let consumer = inspect_job(ranked, parts[1])?
        return Err(invalid("--handoff requires distinct jobs")) when producer.id == consumer.id
        let delta = observe.step_duration(producer.completed_at, consumer.started_at)
        let known = producer.timed and consumer.started and delta != null and delta >= 0.0
        yield {
          producer_id: producer.id, producer_name: producer.name, consumer_id: consumer.id, consumer_name: consumer.name,
          producer_completed_at: producer.completed_at, consumer_started_at: consumer.started_at,
          end_to_start_s: if known { delta } else { null },
        }
      }
    }
    report = report.set("handoffs", handoffs)
  }
  io.write_stdout(pyjson.dumps_compact(report)? + "\n")?
  Ok(0)
}

proc inspect_job(jobs: List[InspectJob], id: Str) -> Result[InspectJob, Error] {
  let number = id.parse_int() ?? 0
  for job in jobs {
    return Ok(job) when job.id == number
  }
  Err(invalid("job ID is not in the selected receipt attempt: " + id))
}

type InspectJob = {
  id: Int, name: Str, started_at: Str?, completed_at: Str?, started: Bool, timed: Bool,
  rank: Int, retain: Bool, value: Map[Any],
}

enum JobTiming { JobCompleted, JobRunning, JobWaiting, JobTimingUnknown }
enum JobConclusion { JobSuccess, JobSkipped, JobFailure, JobTimedOut, JobCancelled, JobConclusionUnknown }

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

enum RunScope { MergeGroup, Ordinary }

proc run_scope(run_doc: Map[Any]) -> RunScope {
  match jv.opt_str_field(run_doc, "event") ?? "" {
    "merge_group" => MergeGroup
    else => Ordinary
  }
}

## Fetch a run's provider data into a receipts bundle.
export proc fetch(opts: cmdline.Opts) -> Result[Int, Error] {
  let repo = cmdline.text(opts, "repo") ?? ""
  let run_number = cmdline.whole(opts, "run_id") ?? 0
  let fetched = fetch_bundle(repo, run_number, cmdline.text(opts, "branch"))
  match fetched {
    Ok(bundle) => {
      let out = cmdline.text(opts, "out") ?? ""
      model.write_json(fp"{out}", bundle)?
      io.write_stdout(out + "\n")?
      Ok(0)
    }
    Err(failure) => {
      io.write_stderr("ci-campaign: fetch failed, nothing written: " + failure.message + "\n")?
      Ok(1)
    }
  }
}

proc fetch_bundle(repo: Str, run_number: Int, branch_option: Str?) -> Result[Map[Any], Error] {
  let client = ghapi.default_client()?
  let run_doc = ghapi.workflow_run(client, repo, run_number)?
  if run_scope(run_doc) == .MergeGroup and (branch_option ?? "").trim() == "" {
    return Err(invalid("merge_group requires --branch with the queue target branch"))
  }
  let run_key = jv.strict_int(jv.member(run_doc, "id")) ?? 0
  let head_sha = jv.opt_str_field(run_doc, "head_sha") ?? ""
  let jobs = ghapi.workflow_jobs(client, repo, run_key)?
  let rollup = ghapi.status_check_rollup(client, repo, head_sha)?
  var branch = branch_option
  if branch == null { branch = jv.opt_str_field(ghapi.repository(client, repo)?, "default_branch") }
  let branch_name = branch ?? ""
  let rules = ghapi.branch_rules(client, repo, branch_name)?
  let protection = ghapi.branch(client, repo, branch_name)?
  var bundle: Map[Any] = {schema: RECEIPTS_SCHEMA, repo: repo, run_id: f"{run_key}", head_sha: head_sha, branch: branch_name}
  bundle = bundle.set("transport", ghapi.transport_name(client.transport))
  bundle = bundle.set("fetched_at", clock.utc_now(false)?)
  bundle = bundle.set("run", run_doc)
  bundle = bundle.set("jobs", jobs)
  bundle = bundle.set("rollup", rollup)
  bundle = bundle.set("rules", rules)
  bundle = bundle.set("protection", protection)
  Ok(bundle)
}
