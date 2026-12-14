##! Verify a succeeded lane run, merge its pull request, retire its worktree, and record the outcome.

use arguments
use claude_script
use record
use runner
use sync_json_text

## Raised when the accept command cannot complete for an operational reason.
export error AcceptError = Failed

## One accept result, printed as one JSON object with --json.
export type Report = {
  ok: Bool,
  exit_code: Int,
  dry_run: Bool,
  run_dir: Str,
  pr: Str,
  url: Str?,
  merge_sha: Str?,
  checks: List[record.AcceptCheck],
  ignored_files: List[Str],
  retire_status: Str?,
  retire_detail: Str?,
  claim: Str?,
  plan: List[Str],
  errors: List[Str],
}

## Exit code paired with the report.
export type AcceptOutcome = {code: Int, report: Report}

type Captured = {code: Int, out: Str, err: Str}
type PrInfo = {
  state: Str,
  is_draft: Bool,
  mergeable: Str,
  head_ref: Str,
  head_sha: Str,
  base_sha: Str?,
  url: Str?,
  checks: List[Any],
}
type MergedInfo = {state: Str, merge_sha: Str?, url: Str?}

const GH_VIEW_FIELDS = "state,isDraft,mergeable,headRefName,headRefOid,baseRefOid,statusCheckRollup,mergeCommit,url"
const HEX_OID = rx"^[0-9a-f]{40,64}$"

const CHECK_SCRIPT = r"""
PATH=@PATH@
export PATH
GIT_OPTIONAL_LOCKS=0
export GIT_OPTIONAL_LOCKS
cd @CWD@ || { printf '@@cwd\nmissing\n'; exit 0; }
printf '@@cwd\nok\n'
printf '@@branch\n'
git symbolic-ref --quiet --short HEAD 2>/dev/null || true
printf '@@head\n'
git rev-parse --verify HEAD 2>/dev/null || true
printf '@@status\n'
git status --porcelain --untracked-files=all 2>&1
printf '@@ignored\n'
git status --porcelain --ignored=matching --untracked-files=all 2>&1
printf '@@remote\n'
git ls-remote origin @REMOTE_REF@ 2>&1
printf '@@diffcheck\n'
git diff --check @DIFF_RANGE@ 2>&1
diff_rc=$?
printf '@@diffcode\n'
printf '%s\n' "$diff_rc"
"""

const LIVE_REMOTE_SCRIPT = r"""
PATH=@PATH@
export PATH
tm=$(command -v tmux || true)
if [ -n "$tm" ] && "$tm" has-session -t @SESSION@ 2>/dev/null; then printf 'ALIVE=1\n'; else printf 'ALIVE=0\n'; fi
if [ -f @EXITFILE@ ]; then printf 'EXIT=%s\n' "$(cat @EXITFILE@)"; else printf 'EXIT=\n'; fi
"""

pure q(text: Str) -> Str {
  runner.sh_quote(text)
}

proc fill(body: Str, name: Str, value: Str) -> Str {
  body.replace("@" + name + "@", with: value)
}

proc fail(message: Str) -> Error {
  AcceptError.Failed(message)
}

proc member(value: Any, key: Str) -> Any {
  match value.require(Map[Any]) {
    Ok(table) => table.get(key) ?? null
    Err(_) => null
  }
}

proc text_of(value: Any) -> Str? {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => null
  }
}

proc bool_of(value: Any) -> Bool? {
  match value.require(Bool) {
    Ok(flag) => flag
    Err(_) => null
  }
}

proc list_of(value: Any) -> List[Any]? {
  match value.require(List[Any]) {
    Ok(items) => items
    Err(_) => null
  }
}

proc parse_sections(text: Str) -> Map[List[Str]] {
  var sections: Map[List[Str]] = {}
  var current = ""
  var lines: List[Str] = []
  for raw in text.lines() {
    if raw.starts_with("@@") {
      if current != "" { sections = sections.set(current, lines) }
      current = raw[2..].trim()
      lines = []
    } else if current != "" {
      lines = lines.push(raw)
    }
  }
  if current != "" { sections = sections.set(current, lines) }
  sections
}

proc first_trimmed(sections: Map[List[Str]], name: Str) -> Str? {
  let lines = sections.get(name) ?? []
  for line in lines {
    let clean = line.trim()
    if clean != "" { return clean }
  }
  null
}

proc section_lines(sections: Map[List[Str]], name: Str) -> List[Str] {
  let lines = sections.get(name) ?? []
  var out: List[Str] = []
  for line in lines {
    if line.trim() != "" { out = out.push(line) }
  }
  out
}

proc porcelain_path(line: Str) -> Str {
  if line.byte_len() > 3 { line.byte_slice(3) } else { line.trim() }
}

proc gh_run(argv: List[Str]) -> Result[Captured, Error] {
  match process.which("gh") {
    Ok(_) => {}
    Err(_) => { return Err(fail("gh CLI is not on PATH")) }
  }
  let res = run.capture --text --timeout=60s gh @argv
  let code = match res.status.exit_code() {
    Ok(found) => found
    Err(failure) => { return Err(fail(f"failed to run gh: {failure.message}")) }
  }
  Ok(Captured(code: code, out: res.stdout, err: res.stderr))
}

proc gh_view(spec: arguments.PrSpec, fields: Str) -> Result[Str, Error] {
  let argv = ["pr", "view", f"{spec.number}", "--repo", spec.repo, "--json", fields]
  let res = gh_run(argv)?
  if res.code != 0 {
    let detail = if res.err.trim() != "" { res.err.trim() } else { res.out.trim() }
    return Err(fail(f"gh pr view {spec.number} failed (exit {res.code}): {detail}"))
  }
  Ok(res.out)
}

proc parse_pr_info(text: Str) -> Result[PrInfo, Error] {
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(failure) => { return Err(fail(f"gh pr view returned invalid JSON: {failure.message}")) }
  }
  let state = text_of(member(decoded, "state")) ?? ""
  let draft = bool_of(member(decoded, "isDraft"))
  let mergeable = text_of(member(decoded, "mergeable")) ?? "UNKNOWN"
  let head_ref = text_of(member(decoded, "headRefName")) ?? ""
  let head_sha = text_of(member(decoded, "headRefOid")) ?? ""
  if state == "" or head_ref == "" or head_sha == "" or draft == null {
    return Err(fail("gh pr view returned incomplete pull request data"))
  }
  let checks = list_of(member(decoded, "statusCheckRollup")) ?? []
  Ok(PrInfo(
    state: state,
    is_draft: draft ?? false,
    mergeable: mergeable,
    head_ref: head_ref,
    head_sha: head_sha,
    base_sha: text_of(member(decoded, "baseRefOid")),
    url: text_of(member(decoded, "url")),
    checks: checks,
  ))
}

proc parse_merged_info(text: Str) -> Result[MergedInfo, Error] {
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(failure) => { return Err(fail(f"gh pr view after merge returned invalid JSON: {failure.message}")) }
  }
  let state = text_of(member(decoded, "state")) ?? ""
  let merge_sha = text_of(member(member(decoded, "mergeCommit"), "oid"))
  Ok(MergedInfo(state: state, merge_sha: merge_sha, url: text_of(member(decoded, "url"))))
}

proc derive_checks(entries: List[Any], ignored_names: List[Str]) -> List[record.AcceptCheck] {
  var out: List[record.AcceptCheck] = []
  for raw in entries {
    let table = match raw.require(Map[Any]) {
      Ok(found) => found
      Err(_) => { continue }
    }
    let kind = text_of(table.get("__typename") ?? null) ?? ""
    var name = ""
    var status = ""
    var conclusion: Str? = null
    if kind == "StatusContext" or ("context" in table and "state" in table) {
      name = text_of(table.get("context") ?? null) ?? ""
      let raw_state = text_of(table.get("state") ?? null) ?? ""
      let state = raw_state.upper()
      if state != "" { conclusion = state }
      if state == "SUCCESS" {
        status = "passed"
      } else if state == "PENDING" or state == "EXPECTED" {
        status = "pending"
      } else {
        status = "failed"
      }
    } else {
      name = text_of(table.get("name") ?? null) ?? ""
      if name == "" { name = text_of(table.get("context") ?? null) ?? "" }
      let run_state = (text_of(table.get("status") ?? null) ?? "").upper()
      let raw_conclusion = text_of(table.get("conclusion") ?? null) ?? ""
      let conclusion_text = raw_conclusion.upper()
      if conclusion_text != "" {
        conclusion = conclusion_text
      } else if run_state != "" {
        conclusion = run_state
      }
      if run_state == "COMPLETED" and conclusion_text != "" {
        if conclusion_text == "SUCCESS" or conclusion_text == "SKIPPED" or conclusion_text == "NEUTRAL" {
          status = "passed"
        } else {
          status = "failed"
        }
      } else {
        status = "pending"
      }
    }
    out = out.push(record.AcceptCheck(name: name, status: status, conclusion: conclusion, ignored: name in ignored_names))
  }
  out
}

proc check_script(cwd: Str, branch: Str, base_sha: Str, head_sha: Str) -> Str {
  var script = fill(CHECK_SCRIPT.trim(), "PATH", runner.REMOTE_PATH)
  script = fill(script, "CWD", q(cwd))
  script = fill(script, "REMOTE_REF", q("refs/heads/" + branch))
  script = fill(script, "DIFF_RANGE", q(f"{base_sha}...{head_sha}"))
  script + "\n"
}

proc remote_live_script(remote: record.RemoteInfo) -> Str {
  var script = fill(LIVE_REMOTE_SCRIPT.trim(), "PATH", runner.REMOTE_PATH)
  script = fill(script, "SESSION", q("=" + remote.tmux_session))
  script = fill(script, "EXITFILE", q(remote.run_dir + "/exit_code"))
  script + "\n"
}

proc host_sections(host: Str, script: Str, timeout: Int) -> Result[Map[List[Str]], Error] {
  let res = runner.ssh_run(host, script, p"/dev/null", timeout)?
  if res.code != 0 {
    let detail = if res.stderr.trim() != "" { res.stderr.trim() } else { f"exit {res.code}" }
    return Err(fail(f"command on {host} failed: {detail}"))
  }
  Ok(parse_sections(res.stdout))
}

proc host_git(host: Str, cwd: Str, git_args: List[Str], timeout: Int) -> Result[runner.SshResult, Error] {
  var parts: List[Str] = ["git", "-C", q(cwd)]
  for arg in git_args {
    parts = parts.push(q(arg))
  }
  let script = "PATH=" + runner.REMOTE_PATH + "; export PATH; GIT_OPTIONAL_LOCKS=0; export GIT_OPTIONAL_LOCKS; " + parts.join(separator: " ")
  runner.ssh_run(host, script, p"/dev/null", timeout)
}

proc retire_command(cwd: Str, merge_sha: Str) -> Str {
  "PATH=" + runner.REMOTE_PATH + "; export PATH; worktree-retire " + q(cwd) + " --into " + q(merge_sha) + " --discard-ignored"
}

proc record_run_problems(rec: record.RunRecord) -> List[Str] {
  var problems: List[Str] = []
  if rec.completion.transport.state == "running" {
    problems = problems.push("run is still running (transport state is running)")
  }
  if rec.completion.execution.status == "ended-with-background-work" {
    problems = problems.push("run ended with background work")
  } else if rec.completion.execution.status != "succeeded" {
    problems = problems.push(f"run execution status is {rec.completion.execution.status}, expected succeeded")
  }
  if let code = rec.completion.transport.exit_code {
    if code != 0 { problems = problems.push(f"run exit code is {code}, expected 0") }
  } else {
    problems = problems.push("run has no recorded exit code")
  }
  problems
}

proc local_launcher_problems(run_dir: Path) -> List[Str] {
  let text = match fp"{run_dir}/launcher.pid".read_text() {
    Ok(content) => content.trim()
    Err(_) => ""
  }
  if text == "" { return [] }
  match text.parse_int() {
    Ok(pid) => {
      match process.kill(pid, signal: "0") {
        Ok(_) => { return [f"launcher process {pid} is still running"] }
        Err(_) => { return [] }
      }
    }
    Err(_) => { return [] }
  }
}

proc claude_live_problems(rec: record.RunRecord) -> List[Str] {
  let host = rec.host ?? "localhost"
  let remote = if let info = rec.remote { info } else {
    return ["claude run record has no remote metadata"]
  }
  let script = claude_script.status_script(remote.run_dir, rec.turns, remote.tmux_session)
  let res = match runner.ssh_run(host, script, p"/dev/null", 30) {
    Ok(found) => found
    Err(failure) => { return [f"could not inspect the lane on {host}: {failure.message}"] }
  }
  if res.code != 0 {
    let detail = if res.stderr.trim() != "" { res.stderr.trim() } else { f"exit {res.code}" }
    return [f"could not inspect the lane on {host}: {detail}"]
  }
  let sections = parse_sections(res.stdout)
  var problems: List[Str] = []
  if (first_trimmed(sections, "alive") ?? "0") == "1" {
    problems = problems.push(f"tmux session {remote.tmux_session} is still alive")
  }
  let live = section_lines(sections, "live")
  if live.len() > 0 {
    let shown = if live.len() > 5 { live[0..5] } else { live }
    problems = problems.push(f"{live.len()} lane process(es) are still running: " + shown.join(separator: ", "))
  }
  if let raw_exit = first_trimmed(sections, "exit_code") {
    match raw_exit.parse_int() {
      Ok(code) => {
        if code != 0 { problems = problems.push(f"the lane turn exited {code} on the lane host") }
      }
      Err(_) => { problems = problems.push(f"the lane host recorded an invalid exit code: {raw_exit}") }
    }
  } else {
    problems = problems.push("the lane host recorded no exit code for the current turn")
  }
  problems
}

proc remote_live_problems(rec: record.RunRecord) -> List[Str] {
  let host = rec.host ?? "localhost"
  let remote = if let info = rec.remote { info } else {
    return ["host run record has no remote metadata"]
  }
  let script = remote_live_script(remote)
  let res = match runner.ssh_run(host, script, p"/dev/null", 30) {
    Ok(found) => found
    Err(failure) => { return [f"could not inspect the lane on {host}: {failure.message}"] }
  }
  if res.code != 0 {
    let detail = if res.stderr.trim() != "" { res.stderr.trim() } else { f"exit {res.code}" }
    return [f"could not inspect the lane on {host}: {detail}"]
  }
  var problems: List[Str] = []
  var exit_text = ""
  for line in res.stdout.lines() {
    let clean = line.trim()
    if clean == "ALIVE=1" {
      problems = problems.push(f"tmux session {remote.tmux_session} is still alive")
    }
    if clean.starts_with("EXIT=") { exit_text = clean[5..].trim() }
  }
  if exit_text == "" {
    problems = problems.push("the lane host recorded no exit code")
  } else {
    match exit_text.parse_int() {
      Ok(code) => {
        if code != 0 { problems = problems.push(f"the lane turn exited {code} on the lane host") }
      }
      Err(_) => { problems = problems.push(f"the lane host recorded an invalid exit code: {exit_text}") }
    }
  }
  problems
}

proc run_live_problems(rec: record.RunRecord, run_dir: Path) -> Result[List[Str], Error] {
  var problems: List[Str] = []
  if rec.harness == "claude" {
    problems = problems + claude_live_problems(rec)
  } else if rec.host != null {
    problems = problems + remote_live_problems(rec)
  } else {
    problems = problems + local_launcher_problems(run_dir)
  }
  Ok(problems)
}

proc remote_sha_of(lines: List[Str]) -> Str? {
  for line in lines {
    let clean = line.trim()
    if clean == "" { continue }
    let fields = clean.split("\t")
    let first = fields[0].split(" ")[0].trim()
    if HEX_OID.matches(first) { return first }
  }
  null
}

proc add_unique(target: List[Str], item: Str) -> List[Str] {
  if item in target { target } else { target.push(item) }
}

proc build_plan(rec: record.RunRecord, spec: arguments.PrSpec, pr: PrInfo, host: Str) -> List[Str] {
  let remote = !arguments.is_local_host(host)
  let prefix = if remote { f"ssh {host} " } else { "" }
  let merge_line = f"gh pr merge {spec.number} --repo {spec.repo} --merge"
  let fetch_line = f"{prefix}git -C {rec.cwd} fetch origin"
  let delete_line = f"{prefix}git -C {rec.cwd} push origin --delete refs/heads/{pr.head_ref}"
  let retire_line = f"{prefix}worktree-retire {rec.cwd} --into <merge-sha> --discard-ignored"
  var plan = [merge_line, fetch_line, delete_line, retire_line]
  if let claim = rec.claim {
    if process.which("fleet") is Ok(_) {
      plan = plan.push(f"fleet claim release {claim.target} --as {claim.name}")
    } else {
      plan = plan.push("claim not released (fleet is not on PATH)")
    }
  }
  plan = plan.push(f"record the accept outcome in {rec.cwd}")
  plan
}

## Perform all checks, then merge, retire, and record the outcome; dry-run reports the plan without mutating.
export proc accept_run(opts: arguments.AcceptOptions) -> Result[AcceptOutcome, Error] {
  let run_dir = runner.absolute_path(opts.run_dir)?
  if opts.dry_run { return accept_held(run_dir, opts) }
  runner.lock_run(run_dir)?
  let result = accept_held(run_dir, opts)
  runner.unlock_run(run_dir)
  result
}

proc accept_held(run_dir: Path, opts: arguments.AcceptOptions) -> Result[AcceptOutcome, Error] {
  let rec = record.load(run_dir)?
  let spec = arguments.parse_pr_spec(opts.pr)?
  let pr_label = f"{spec.repo}#{spec.number}"
  let view_text = gh_view(spec, GH_VIEW_FIELDS)?
  let pr = parse_pr_info(view_text)?

  var errors: List[Str] = []

  let live_problems = run_live_problems(rec, run_dir)?
  let state_problems = record_run_problems(rec) + live_problems
  for problem in state_problems {
    errors = errors.push("check 1 (run terminal and succeeded): " + problem)
  }

  let host = rec.host ?? "localhost"
  let base_text = pr.base_sha ?? ""
  let script = check_script(rec.cwd, pr.head_ref, base_text, pr.head_sha)
  let sections = host_sections(host, script, 60)?

  var ignored_files: List[Str] = []
  let ignored_lines = section_lines(sections, "ignored")
  for line in ignored_lines {
    if line.starts_with("!! ") { ignored_files = ignored_files.push(line.byte_slice(3)) }
  }

  let cwd_state = first_trimmed(sections, "cwd") ?? "missing"
  if cwd_state != "ok" {
    errors = errors.push(f"check 2 (clean worktree): lane worktree is missing: {rec.cwd}")
  } else {
    let dirty = section_lines(sections, "status")
    if dirty.len() > 0 {
      var paths: List[Str] = []
      for line in dirty { paths = paths.push(porcelain_path(line)) }
      errors = errors.push("check 2 (clean worktree): modified, staged or untracked paths: " + paths.join(separator: ", "))
    }
  }

  if cwd_state == "ok" {
    let local_branch = first_trimmed(sections, "branch") ?? ""
    let local_head = first_trimmed(sections, "head") ?? ""
    if local_branch == "" {
      errors = errors.push(f"check 3 (branch matches PR and origin): worktree {rec.cwd} has a detached HEAD")
    } else if local_branch != pr.head_ref {
      errors = errors.push(f"check 3 (branch matches PR and origin): lane branch {local_branch} does not match PR head branch {pr.head_ref}")
    }
    if local_head == "" {
      errors = errors.push(f"check 3 (branch matches PR and origin): could not read HEAD in {rec.cwd}")
    } else if local_head != pr.head_sha {
      errors = errors.push(f"check 3 (branch matches PR and origin): lane HEAD {local_head} does not match PR head {pr.head_sha}")
    }
    let remote_lines = section_lines(sections, "remote")
    let remote_sha = remote_sha_of(remote_lines)
    if remote_sha == null {
      let detail = remote_lines.join(separator: "; ")
      errors = errors.push(f"check 3 (branch matches PR and origin): origin has no branch ref refs/heads/{pr.head_ref}" + (if detail != "" { f" ({detail})" } else { "" }))
    } else if local_head != "" and remote_sha != local_head {
      errors = errors.push(f"check 3 (branch matches PR and origin): origin refs/heads/{pr.head_ref} is {remote_sha ?? ""}, lane HEAD is {local_head}")
    } else if remote_sha != pr.head_sha {
      errors = errors.push(f"check 3 (branch matches PR and origin): origin refs/heads/{pr.head_ref} is {remote_sha ?? ""}, PR head is {pr.head_sha}")
    }
    if base_text == "" {
      errors = errors.push("check 4 (diff --check): PR has no baseRefOid")
    } else {
      let diff_out = section_lines(sections, "diffcheck").join(separator: "\n").trim()
      let diff_code_text = first_trimmed(sections, "diffcode") ?? ""
      let diff_code = match diff_code_text.parse_int() {
        Ok(code) => code
        Err(_) => 1
      }
      if diff_code != 0 or diff_out != "" {
        let detail = if diff_out != "" { diff_out } else { f"exit {diff_code}" }
        errors = errors.push(f"check 4 (diff --check): git diff --check {base_text}...{pr.head_sha} is not clean: {detail}")
      }
    }
  } else {
    errors = errors.push(f"check 3 (branch matches PR and origin): cannot read the lane branch because {rec.cwd} is missing")
    errors = errors.push(f"check 4 (diff --check): cannot run git diff --check because {rec.cwd} is missing")
  }

  let checks = derive_checks(pr.checks, opts.ignore_checks)
  if pr.state != "OPEN" {
    errors = errors.push(f"check 5 (PR open, not draft, mergeable, checks green): PR is {pr.state}, expected OPEN")
  }
  if pr.is_draft {
    errors = errors.push("check 5 (PR open, not draft, mergeable, checks green): PR is a draft")
  }
  if pr.mergeable != "MERGEABLE" {
    errors = errors.push(f"check 5 (PR open, not draft, mergeable, checks green): PR mergeable is {pr.mergeable}, expected MERGEABLE")
  }
  var pending_names: List[Str] = []
  var failed_names: List[Str] = []
  for check in checks {
    if check.ignored { continue }
    if check.status == "pending" {
      pending_names = add_unique(pending_names, check.name)
    } else if check.status == "failed" {
      failed_names = add_unique(failed_names, check.name)
    }
  }
  if failed_names.len() > 0 {
    errors = errors.push("check 5 (PR open, not draft, mergeable, checks green): checks failed: " + failed_names.join(separator: ", "))
  }
  let hard_error = errors.len() > 0
  if pending_names.len() > 0 {
    errors = errors.push("checks pending: " + pending_names.join(separator: ", "))
  }

  let plan = build_plan(rec, spec, pr, host)
  let code = if hard_error { 3 } else if pending_names.len() > 0 { 5 } else { 0 }
  if code != 0 {
    return Ok(AcceptOutcome(code: code, report: Report(
      ok: false,
      exit_code: code,
      dry_run: opts.dry_run,
      run_dir: run_dir.display(),
      pr: pr_label,
      url: pr.url,
      merge_sha: null,
      checks: checks,
      ignored_files: ignored_files,
      retire_status: null,
      retire_detail: null,
      claim: null,
      plan: plan,
      errors: errors,
    )))
  }
  if opts.dry_run {
    return Ok(AcceptOutcome(code: 0, report: Report(
      ok: true,
      exit_code: 0,
      dry_run: true,
      run_dir: run_dir.display(),
      pr: pr_label,
      url: pr.url,
      merge_sha: null,
      checks: checks,
      ignored_files: ignored_files,
      retire_status: null,
      retire_detail: null,
      claim: null,
      plan: plan,
      errors: [],
    )))
  }

  let merge_argv = ["pr", "merge", f"{spec.number}", "--repo", spec.repo, "--merge"]
  let merge_res = gh_run(merge_argv)?
  if merge_res.code != 0 {
    let detail = if merge_res.err.trim() != "" { merge_res.err.trim() } else { merge_res.out.trim() }
    let message = f"gh pr merge {spec.number} --merge failed (exit {merge_res.code}): {detail}"
    return Ok(AcceptOutcome(code: 1, report: Report(
      ok: false,
      exit_code: 1,
      dry_run: false,
      run_dir: run_dir.display(),
      pr: pr_label,
      url: pr.url,
      merge_sha: null,
      checks: checks,
      ignored_files: ignored_files,
      retire_status: null,
      retire_detail: null,
      claim: null,
      plan: plan,
      errors: [message],
    )))
  }

  let merged_text = gh_view(spec, "state,mergeCommit,url")?
  let merged = parse_merged_info(merged_text)?
  if merged.state != "MERGED" or merged.merge_sha == null {
    let message = if merged.state != "MERGED" {
      f"PR state after merge is {merged.state}, expected MERGED"
    } else {
      "gh pr view after merge reported no merge commit"
    }
    return Ok(AcceptOutcome(code: 1, report: Report(
      ok: false,
      exit_code: 1,
      dry_run: false,
      run_dir: run_dir.display(),
      pr: pr_label,
      url: if let found = merged.url { found } else { pr.url },
      merge_sha: merged.merge_sha,
      checks: checks,
      ignored_files: ignored_files,
      retire_status: null,
      retire_detail: null,
      claim: null,
      plan: plan,
      errors: [message],
    )))
  }
  let merge_sha = merged.merge_sha ?? ""
  let report_url: Str? = if let found = merged.url { found } else { pr.url }

  var post_errors: List[Str] = []
  var retire_status = "not-run"
  var retire_detail: Str? = null
  var claim_status: Str? = null

  var fetched_ok = false
  match host_git(host, rec.cwd, ["fetch", "origin"], 120) {
    Ok(fetched) => {
      if fetched.code == 0 {
        fetched_ok = true
      } else {
        let detail = if fetched.stderr.trim() != "" { fetched.stderr.trim() } else { f"exit {fetched.code}" }
        post_errors = post_errors.push(f"git fetch origin failed: {detail}")
      }
    }
    Err(failure) => { post_errors = post_errors.push(f"git fetch origin failed: {failure.message}") }
  }

  match host_git(host, rec.cwd, ["push", "origin", "--delete", f"refs/heads/{pr.head_ref}"], 120) {
    Ok(deleted) => {
      if deleted.code != 0 {
        let detail = if deleted.stderr.trim() != "" { deleted.stderr.trim() } else { f"exit {deleted.code}" }
        post_errors = post_errors.push(f"failed to delete remote branch {pr.head_ref}: {detail}")
      }
    }
    Err(failure) => { post_errors = post_errors.push(f"failed to delete remote branch {pr.head_ref}: {failure.message}") }
  }

  if fetched_ok {
    match runner.ssh_run(host, retire_command(rec.cwd, merge_sha), p"/dev/null", 180) {
      Ok(retired) => {
        if retired.code == 0 {
          retire_status = "retired"
          let detail = retired.stdout.trim()
          if detail != "" { retire_detail = detail }
        } else {
          retire_status = "failed"
          let raw_detail = if retired.stderr.trim() != "" { retired.stderr.trim() } else { retired.stdout.trim() }
          if raw_detail != "" { retire_detail = raw_detail }
          let detail = if raw_detail != "" { raw_detail } else { f"exit {retired.code}" }
          post_errors = post_errors.push(f"worktree-retire failed (exit {retired.code}): {detail}")
        }
      }
      Err(failure) => {
        retire_status = "failed"
        retire_detail = failure.message
        post_errors = post_errors.push(f"worktree-retire failed: {failure.message}")
      }
    }
  } else {
    retire_detail = "not run because git fetch origin failed"
  }

  if let claim = rec.claim {
    match process.which("fleet") {
      Ok(_) => {
        let argv = ["claim", "release", claim.target, "--as", claim.name]
        let res = run.capture --text --timeout=60s fleet @argv
        let claim_code = match res.status.exit_code() {
          Ok(found) => found
          Err(failure) => -1
        }
        if claim_code == 0 {
          claim_status = "released"
        } else {
          claim_status = "claim not released"
          let detail = if res.stderr.trim() != "" { res.stderr.trim() } else { res.stdout.trim() }
          let reason = if detail != "" { detail } else { f"exit {claim_code}" }
          post_errors = post_errors.push(f"fleet claim release {claim.target} --as {claim.name} failed: {reason}")
        }
      }
      Err(_) => { claim_status = "claim not released" }
    }
  }

  var updated = rec
  updated.accept = record.AcceptRecord(
    pr: pr_label,
    merge_sha: merge_sha,
    url: report_url,
    checks: checks,
    retire: record.AcceptRetire(status: retire_status, detail: retire_detail),
    claim: claim_status,
  )
  record.save(run_dir, updated)?

  let final_code = if post_errors.len() > 0 { 1 } else { 0 }
  Ok(AcceptOutcome(code: final_code, report: Report(
    ok: final_code == 0,
    exit_code: final_code,
    dry_run: false,
    run_dir: run_dir.display(),
    pr: pr_label,
    url: report_url,
    merge_sha: merge_sha,
    checks: checks,
    ignored_files: ignored_files,
    retire_status: retire_status,
    retire_detail: retire_detail,
    claim: claim_status,
    plan: plan,
    errors: post_errors,
  )))
}

proc check_summary(checks: List[record.AcceptCheck]) -> Str {
  var parts: List[Str] = []
  for check in checks {
    let ignored = if check.ignored { " (ignored)" } else { "" }
    parts = parts.push(f"{check.name}: {check.status}{ignored}")
  }
  parts.join(separator: ", ")
}

## Render a concise human summary or dry-run plan.
export proc format_report(report: Report) -> Str {
  var lines: List[Str] = []
  if report.dry_run {
    lines = lines.push(f"accept dry-run {report.pr}: all checks passed")
    if let url = report.url { lines = lines.push(f"pr: {url}") }
    if report.checks.len() > 0 { lines = lines.push("checks: " + check_summary(report.checks)) }
    if report.ignored_files.len() > 0 {
      lines = lines.push("ignored files (not blocking): " + report.ignored_files.join(separator: ", "))
    }
    for step in report.plan { lines = lines.push(f"plan: {step}") }
    return lines.join(separator: "\n") + "\n"
  }
  let merge_sha = report.merge_sha ?? "(unknown)"
  lines = lines.push(f"accept {report.pr}: merged {merge_sha}")
  if let url = report.url { lines = lines.push(f"pr: {url}") }
  if report.checks.len() > 0 { lines = lines.push("checks: " + check_summary(report.checks)) }
  if report.ignored_files.len() > 0 {
    lines = lines.push("ignored files (not blocking): " + report.ignored_files.join(separator: ", "))
  }
  if let status = report.retire_status {
    let detail = if let text = report.retire_detail { f" ({text})" } else { "" }
    lines = lines.push(f"retire: {status}{detail}")
  }
  if let claim = report.claim { lines = lines.push(f"claim: {claim}") }
  if report.errors.len() > 0 {
    for line in report.errors { lines = lines.push(f"error: {line}") }
  }
  lines.join(separator: "\n") + "\n"
}

## Encode one result object as formatted JSON.
export proc encode_report(report: Report) -> Result[Str, Error] {
  let raw = json.encode(report)?
  let tokens = sync_json_text.tokens(raw)?
  Ok(sync_json_text.render(tokens, false)? + "\n")
}
