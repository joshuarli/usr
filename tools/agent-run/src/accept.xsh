##! Verify a succeeded lane run, merge its pull request, retire its worktree, and record the outcome.

use arguments
use pr_arm
use stdlib.github
use claude_script
use record
use runner
use sync_json_text
use sync_fetch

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
  armed: Str?,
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

type Captured = {code: Int, out: Str, err: Str, timed_out: Bool}
type RepoMeta = {default_branch: Str?, name_with_owner: Str?}
type PrInfo = {
  state: Str,
  is_draft: Bool,
  mergeable: Str,
  head_ref: Str,
  head_sha: Str,
  base_ref: Str,
  base_sha: Str?,
  url: Str?,
  checks: List[Any],
  is_cross_repository: Bool,
  head_repo: Str?,
  base_repo: Str?,
  merge_commit: Str?,
  auto_merge: Bool,
}
type MergedInfo = {state: github.PullState, merge_sha: Str?, head_sha: Str?, url: Str?, auto_merge: Bool}

const GH_VIEW_FIELDS = "state,isDraft,mergeable,headRefName,headRefOid,baseRefName,baseRefOid,statusCheckRollup,mergeCommit,url,isCrossRepository,headRepository,autoMergeRequest"
const HEX_OID = rx"^([0-9a-f]{40}|[0-9a-f]{64})$"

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
printf '@@origin\n'
git config --get remote.origin.url 2>&1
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

proc fill_values(body: Str, values: Map[Str]) -> Str {
  var out = ""
  var i = 0
  let total = body.byte_len()
  while i < total {
    let rest = body.byte_slice(i)
    let at = rest.find("@")
    if at == null {
      out = out + rest
      break
    }
    let start = i + at
    if start > i {
      out = out + body.byte_slice(i, start - i)
    }
    let after = body.byte_slice(start + 1)
    if after.starts_with("@") {
      out = out + "@@"
      i = start + 2
      continue
    }
    let close = after.find("@")
    if close == null {
      out = out + body.byte_slice(start)
      break
    }
    let key = body.byte_slice(start + 1, close)
    if key in values {
      out = out + (values.get(key) ?? "@" + key + "@")
    } else {
      out = out + "@" + key + "@"
    }
    i = start + 1 + close + 1
  }
  out
}

proc fail(message: Str) -> Error {
  AcceptError.Failed(message)
}

proc arm_state_name(state: pr_arm.ArmState) -> Str {
  match state {
    pr_arm.Armed => "armed"
    pr_arm.AlreadyArmed => "already-armed"
    pr_arm.Refused => "refused"
  }
}

proc arm_pending(spec: arguments.PrSpec, head: Str) -> Result[pr_arm.ArmResult, Error] {
  let parts = spec.repo.split("/")
  guard parts.len() == 2 else { return Err(fail("invalid repository")) }
  let client = github.default_client()?
  pr_arm.arm_pull(client, parts[0], parts[1], spec.number, github.QualifiedHead(head), null)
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
  let gh = match process.which("gh") {
    Ok(found) => found
    Err(_) => { return Err(fail("gh CLI is not on PATH")) }
  }
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let dir = scratch.host_path()?
  let out = fp"{dir}/stdout"
  let err = fp"{dir}/stderr"
  let full_argv = [gh.display()] + argv
  let plan = process.command_argv(gh.display(), full_argv, stdin: p"/dev/null", stdout: out, stderr: err, timeout: time.seconds(60))
  let status = match process.run(plan) {
    Ok(found) => found
    Err(failure) => {
      if failure is ProcessError.Timeout {
        let out_text = match out.read_text() { Ok(found) => found, Err(_) => "" }
        let err_text = match err.read_text() { Ok(found) => found, Err(_) => "" }
        return Ok(Captured(code: -1, out: out_text, err: if err_text != "" { err_text } else { "timed out after 60s" }, timed_out: true))
      }
      return Err(fail(f"failed to run gh: {failure.message}"))
    }
  }
  let code = if status.signaled() {
    0 - status.signal_number()?
  } else if status.exited() {
    status.exit_code()?
  } else {
    -1
  }
  let out_text = match out.read_text() { Ok(found) => found, Err(_) => "" }
  let err_text = match err.read_text() { Ok(found) => found, Err(_) => "" }
  Ok(Captured(code: code, out: out_text, err: err_text, timed_out: false))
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

proc queue_observation(spec: arguments.PrSpec, head: github.QualifiedHead) -> Result[github.EntryId?, Error] {
  let parts = spec.repo.split("/")
  guard parts.len() == 2 else { return Err(fail("invalid repository")) }
  let response = gh_run(["api", "graphql", "-f", "query=" + github.PULL_QUERY,
    "-f", "owner=" + parts[0], "-f", "name=" + parts[1], "-F", f"number={spec.number}"])?
  if response.code != 0 {
    let diagnostic = response.err.lower()
    let cause = if response.timed_out {
      "timed out after 60s"
    } else if response.code == 4 or "http 401" in diagnostic or "bad credentials" in diagnostic {
      "authentication required"
    } else if "rate limit" in diagnostic {
      "rate limit reached"
    } else if "http 403" in diagnostic {
      "access denied"
    } else if "connect" in diagnostic or "dial tcp" in diagnostic or "timeout" in diagnostic {
      "network failure"
    } else {
      "GitHub API request failed"
    }
    return Err(fail(f"queue observation unavailable (gh api graphql exit {response.code}): {cause}"))
  }
  let pull = github.decode_pull(response.out, spec.number)?
  guard !pull.isDraft else { return Err(fail("PR became a draft")) }
  match github.integration(pull, head, null) {
    github.InQueue(entry) => Ok(github.EntryId(entry.id))
    github.Pending => Ok(null)
    else => Err(fail("PR state or head changed during queue observation"))
  }
}

proc parse_pr_info(text: Str, spec_repo: Str) -> Result[PrInfo, Error] {
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(failure) => { return Err(fail(f"gh pr view returned invalid JSON: {failure.message}")) }
  }
  let state = text_of(member(decoded, "state")) ?? ""
  let draft = bool_of(member(decoded, "isDraft"))
  let mergeable = text_of(member(decoded, "mergeable")) ?? "UNKNOWN"
  let head_ref = text_of(member(decoded, "headRefName")) ?? ""
  let head_sha = text_of(member(decoded, "headRefOid")) ?? ""
  let cross = bool_of(member(decoded, "isCrossRepository"))
  if state == "" or head_ref == "" or head_sha == "" or draft == null or cross == null {
    return Err(fail("gh pr view returned incomplete pull request data"))
  }
  let checks = list_of(member(decoded, "statusCheckRollup")) ?? []
  let head_repo = text_of(member(member(decoded, "headRepository"), "nameWithOwner"))
  Ok(PrInfo(
    state: state,
    is_draft: draft ?? false,
    mergeable: mergeable,
    head_ref: head_ref,
    head_sha: head_sha,
    base_ref: text_of(member(decoded, "baseRefName")) ?? "",
    base_sha: text_of(member(decoded, "baseRefOid")),
    url: text_of(member(decoded, "url")),
    checks: checks,
    is_cross_repository: cross ?? false,
    head_repo: head_repo,
    base_repo: spec_repo,
    merge_commit: text_of(member(member(decoded, "mergeCommit"), "oid")),
    auto_merge: member(decoded, "autoMergeRequest") != null,
  ))
}

proc parse_merged_info(text: Str) -> Result[MergedInfo, Error] {
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(failure) => { return Err(fail(f"gh pr view after merge returned invalid JSON: {failure.message}")) }
  }
  let state: github.PullState = match text_of(member(decoded, "state")) ?? "" {
    "MERGED" => github.Merged
    "OPEN" => github.Open
    "CLOSED" => github.Closed
    else => { return Err(fail("unexpected PR state after merge")) }
  }
  let merge_sha = text_of(member(member(decoded, "mergeCommit"), "oid"))
  Ok(MergedInfo(
    state: state,
    merge_sha: merge_sha,
    head_sha: text_of(member(decoded, "headRefOid")),
    url: text_of(member(decoded, "url")),
    auto_merge: member(decoded, "autoMergeRequest") != null,
  ))
}

proc repo_metadata(spec: arguments.PrSpec) -> Result[RepoMeta, Error] {
  let argv = ["repo", "view", spec.repo, "--json", "defaultBranchRef,nameWithOwner"]
  let res = gh_run(argv)?
  if res.code != 0 {
    let detail = if res.err.trim() != "" { res.err.trim() } else { res.out.trim() }
    return Err(fail(f"gh repo view {spec.repo} failed (exit {res.code}): {detail}"))
  }
  let decoded = match json.decode(res.out) {
    Ok(value) => value
    Err(failure) => { return Err(fail(f"gh repo view returned invalid JSON: {failure.message}")) }
  }
  Ok(RepoMeta(
    default_branch: text_of(member(member(decoded, "defaultBranchRef"), "name")),
    name_with_owner: text_of(member(decoded, "nameWithOwner")),
  ))
}

proc origin_host(url: Str) -> Str {
  let text = url.trim()
  if "://" in text {
    var hostport = text.split("://")[1].split("/")[0]
    let ats = hostport.split("@")
    hostport = ats[ats.len() - 1]
    return hostport.split(":")[0].lower()
  }
  if "@" in text {
    let ats = text.split("@")
    let rest = ats[ats.len() - 1]
    if ":" in rest { return rest.split(":")[0].lower() }
  }
  ""
}

proc origin_authority(url: Str) -> Str {
  let text = url.trim()
  if "://" in text {
    var authority = text.split("://")[1].split("/")[0]
    let ats = authority.split("@")
    authority = ats[ats.len() - 1]
    return authority.lower()
  }
  if "@" in text {
    let ats = text.split("@")
    let rest = ats[ats.len() - 1]
    if ":" in rest { return rest.split(":")[0].lower() }
    return rest.lower()
  }
  ""
}

proc origin_slug(url: Str) -> Str? {
  var text = url.trim()
  if text == "" { return null }
  var path_part = text
  if "://" in text {
    let parts = text.split("://")
    let rest = parts[1]
    let slash = rest.find("/")
    if slash == null { return null }
    path_part = rest.byte_slice(slash + 1)
  } else {
    let colon = text.find(":")
    let slash = text.find("/")
    if colon != null and (slash == null or colon < slash) {
      path_part = text.byte_slice(colon + 1)
    }
  }
  if path_part.ends_with(".git") {
    path_part = path_part.byte_slice(0, path_part.byte_len() - 4)
  }
  while path_part.ends_with("/") {
    path_part = path_part.byte_slice(0, path_part.byte_len() - 1)
  }
  while path_part.starts_with("/") {
    path_part = path_part.byte_slice(1)
  }
  let segments = path_part.split("/")
  if segments.len() < 2 { return null }
  let owner = segments[segments.len() - 2].trim()
  let name = segments[segments.len() - 1].trim()
  if owner == "" or name == "" { return null }
  f"{owner}/{name}".lower()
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
  let values: Map[Str] = {
    PATH: runner.REMOTE_PATH,
    CWD: q(cwd),
    REMOTE_REF: q("refs/heads/" + branch),
    DIFF_RANGE: q(f"{base_sha}...{head_sha}"),
  }
  fill_values(CHECK_SCRIPT.trim(), values) + "\n"
}

proc remote_live_script(remote: record.RemoteInfo) -> Str {
  let values: Map[Str] = {
    PATH: runner.REMOTE_PATH,
    SESSION: q("=" + remote.tmux_session),
    EXITFILE: q(remote.run_dir + "/exit_code"),
  }
  fill_values(LIVE_REMOTE_SCRIPT.trim(), values) + "\n"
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

proc remote_sha_of(lines: List[Str], expected_ref: Str) -> Str? {
  for line in lines {
    let clean = line.trim()
    if clean == "" { continue }
    let fields = clean.split("\t")
    if fields.len() < 2 { continue }
    if fields[1].trim() != expected_ref { continue }
    let first = fields[0].split(" ")[0].trim()
    if HEX_OID.matches(first) { return first }
  }
  null
}

proc add_unique(target: List[Str], item: Str) -> List[Str] {
  if item in target { target } else { target.push(item) }
}

proc build_plan(run_dir: Path, rec: record.RunRecord, spec: arguments.PrSpec, pr: PrInfo, host: Str) -> List[Str] {
  let remote = !arguments.is_local_host(host)
  let prefix = if remote { f"ssh {host} " } else { "" }
  let delete_ref = f"refs/heads/{pr.head_ref}"
  let merge_line = f"gh pr merge {spec.number} --repo {spec.repo} --merge --match-head-commit {pr.head_sha}"
  let fetch_line = f"{prefix}git -C {rec.cwd} fetch origin"
  let delete_line = f"{prefix}git -C {rec.cwd} push --force-with-lease={delete_ref}:{pr.head_sha} origin --delete {delete_ref}"
  let retire_line = f"{prefix}worktree-retire {rec.cwd} --into <merge-sha> --discard-ignored"
  var plan = [merge_line, fetch_line, delete_line, retire_line]
  if let claim = rec.claim {
    if process.which("fleet") is Ok(_) {
      plan = plan.push(f"fleet claim release {claim.target} --as {claim.name}")
    } else {
      plan = plan.push("claim not released (fleet is not on PATH)")
    }
  }
  plan = plan.push(f"record the accept outcome in {run_dir.display()}/run.json")
  plan
}

## Perform all checks, then merge, retire, and record the outcome; dry-run reports the plan without mutating.
export proc accept_run(opts: arguments.AcceptOptions) -> Result[AcceptOutcome, Error] {
  let run_dir = runner.absolute_path(opts.run_dir)?
  if opts.dry_run { return accept_held(run_dir, opts) }
  let lock = runner.lock_run(run_dir)?
  let result = accept_held(run_dir, opts)
  runner.unlock_run(lock)
  result
}

proc accept_held(run_dir: Path, opts: arguments.AcceptOptions) -> Result[AcceptOutcome, Error] {
  let rec = record.load(run_dir)?
  let spec = arguments.parse_pr_spec(opts.pr)?
  let pr_label = f"{spec.repo}#{spec.number}"
  let view_text = gh_view(spec, GH_VIEW_FIELDS)?
  let pr = parse_pr_info(view_text, spec.repo)?
  let repo_meta = repo_metadata(spec)?
  let default_branch = repo_meta.default_branch

  var errors: List[Str] = []

  let live_problems = run_live_problems(rec, run_dir)?
  let state_problems = record_run_problems(rec) + live_problems
  for problem in state_problems {
    errors = errors.push("check 1 (run terminal and succeeded): " + problem)
  }

  let host = rec.host ?? "localhost"
  let head_ok = HEX_OID.matches(pr.head_sha)
  if !head_ok {
    errors = errors.push(f"check 3 (branch matches PR and origin): PR head SHA is not a valid object id: {pr.head_sha}")
  }
  let base_raw = pr.base_sha ?? ""
  let base_ok = base_raw != "" and HEX_OID.matches(base_raw)
  if base_raw == "" {
    errors = errors.push("check 4 (diff --check): PR has no baseRefOid")
  } else if !base_ok {
    errors = errors.push(f"check 4 (diff --check): PR base SHA is not a valid object id: {base_raw}")
  }
  var base_ready = base_ok
  if base_ok {
    let exists_res = match host_git(host, rec.cwd, ["cat-file", "-e", base_raw + "^{commit}"], 30) {
      Ok(found) => found.code == 0
      Err(_) => false
    }
    if !exists_res {
      if pr.base_ref == "" {
        base_ready = false
        errors = errors.push(f"check 4 (diff --check): PR base {base_raw} is not present locally and the PR has no baseRefName to fetch")
      } else {
        match host_git(host, rec.cwd, ["fetch", "origin", "refs/heads/" + pr.base_ref], 120) {
          Ok(fetched) => {
            if fetched.code != 0 {
              base_ready = false
              let detail = if fetched.stderr.trim() != "" { fetched.stderr.trim() } else { f"exit {fetched.code}" }
              errors = errors.push(f"check 4 (diff --check): could not fetch PR base refs/heads/{pr.base_ref}: {detail}")
            } else {
              let present = match host_git(host, rec.cwd, ["cat-file", "-e", base_raw + "^{commit}"], 30) {
                Ok(found) => found.code == 0
                Err(_) => false
              }
              if !present {
                base_ready = false
                errors = errors.push(f"check 4 (diff --check): fetched refs/heads/{pr.base_ref} but PR base {base_raw} is still missing")
              }
            }
          }
          Err(failure) => {
            base_ready = false
            errors = errors.push(f"check 4 (diff --check): could not fetch PR base refs/heads/{pr.base_ref}: {failure.message}")
          }
        }
      }
    }
  }

  let diff_base = if base_ready { base_raw } else { "HEAD" }
  let diff_head = if head_ok { pr.head_sha } else { "HEAD" }
  let script = check_script(rec.cwd, pr.head_ref, diff_base, diff_head)
  let sections = host_sections(host, script, 60)?

  var ignored_files: List[Str] = []
  let ignored_lines = section_lines(sections, "ignored")
  for line in ignored_lines {
    if line.starts_with("!! ") { ignored_files = ignored_files.push(line.byte_slice(3)) }
  }

  let cwd_state = first_trimmed(sections, "cwd") ?? "missing"
  if cwd_state != "ok" {
    errors = errors.push(f"check 2 (clean worktree): lane worktree is missing: {rec.cwd}")
    errors = errors.push(f"check 3 (branch matches PR and origin): cannot read the lane branch because {rec.cwd} is missing")
    errors = errors.push(f"check 4 (diff --check): cannot run git diff --check because {rec.cwd} is missing")
  } else {
    let dirty = section_lines(sections, "status")
    if dirty.len() > 0 {
      var paths: List[Str] = []
      for line in dirty { paths = paths.push(porcelain_path(line)) }
      errors = errors.push("check 2 (clean worktree): modified, staged or untracked paths: " + paths.join(separator: ", "))
    }

    let local_branch = first_trimmed(sections, "branch") ?? ""
    let local_head = first_trimmed(sections, "head") ?? ""
    if local_branch == "" {
      errors = errors.push(f"check 3 (branch matches PR and origin): worktree {rec.cwd} has a detached HEAD")
    } else if local_branch != pr.head_ref {
      errors = errors.push(f"check 3 (branch matches PR and origin): lane branch {local_branch} does not match PR head branch {pr.head_ref}")
    }
    if local_head == "" {
      errors = errors.push(f"check 3 (branch matches PR and origin): could not read HEAD in {rec.cwd}")
    } else if head_ok and local_head != pr.head_sha {
      errors = errors.push(f"check 3 (branch matches PR and origin): lane HEAD {local_head} does not match PR head {pr.head_sha}")
    }
    let expected_ref = f"refs/heads/{pr.head_ref}"
    let remote_lines = section_lines(sections, "remote")
    let remote_sha = remote_sha_of(remote_lines, expected_ref)
    if remote_sha == null {
      let detail = remote_lines.join(separator: "; ")
      errors = errors.push(f"check 3 (branch matches PR and origin): origin has no exact branch ref {expected_ref}" + (if detail != "" { f" ({detail})" } else { "" }))
    } else if local_head != "" and remote_sha != local_head {
      errors = errors.push(f"check 3 (branch matches PR and origin): origin {expected_ref} is {remote_sha ?? ""}, lane HEAD is {local_head}")
    } else if head_ok and remote_sha != pr.head_sha {
      errors = errors.push(f"check 3 (branch matches PR and origin): origin {expected_ref} is {remote_sha ?? ""}, PR head is {pr.head_sha}")
    }

    let origin_url = first_trimmed(sections, "origin") ?? ""
    let origin = origin_slug(origin_url)
    let found_host = origin_host(origin_url)
    if found_host != "" and found_host != "github.com" {
      let forge = match sync_fetch.forge_host() {
        Ok(host) => host
        Err(failure) => {
          errors = errors.push(f"check 3 (repository matches PR and origin): {failure.message}")
          ""
        }
      }
      let authority = origin_authority(origin_url)
      let on_forge = forge != "" and (authority == forge or (":" not in forge and authority == forge + ":443"))
      if !on_forge {
        let suffix = if forge != "" { f" or the configured forge {forge}" } else { "" }
        errors = errors.push(f"check 3 (repository matches PR and origin): origin host {found_host} is not github.com{suffix}, which OWNER/REPO#N addresses")
      }
    }
    if pr.is_cross_repository {
      errors = errors.push("check 3 (repository matches PR and origin): cross-repository pull requests are refused")
    }
    if origin == null {
      errors = errors.push(f"check 3 (repository matches PR and origin): could not determine OWNER/REPO from origin URL: {origin_url}")
    } else {
      let base_slug = (pr.base_repo ?? "").lower()
      let head_slug = (pr.head_repo ?? "").lower()
      if base_slug != origin {
        let shown = if base_slug == "" { "(none)" } else { pr.base_repo ?? "" }
        errors = errors.push(f"check 3 (repository matches PR and origin): PR base repository {shown} does not match origin {origin}")
      }
      if let actual = repo_meta.name_with_owner {
        if actual.lower() != origin {
          errors = errors.push(f"check 3 (repository matches PR and origin): GitHub repository {actual} does not match origin {origin}")
        }
      }
      if head_slug != origin {
        let shown = if head_slug == "" { "(none)" } else { pr.head_repo ?? "" }
        errors = errors.push(f"check 3 (repository matches PR and origin): PR head repository {shown} does not match origin {origin}")
      }
    }

    if pr.head_ref == pr.base_ref {
      errors = errors.push(f"check 3 (branch matches PR and origin): refusing to delete branch {pr.head_ref} because it is the PR base branch")
    }
    if let def = default_branch {
      if pr.head_ref == def {
        errors = errors.push(f"check 3 (branch matches PR and origin): refusing to delete branch {pr.head_ref} because it is the repository default branch")
      }
    }

    if base_ready and head_ok {
      let diff_out = section_lines(sections, "diffcheck").join(separator: "\n").trim()
      let diff_code_text = first_trimmed(sections, "diffcode") ?? ""
      let diff_code = match diff_code_text.parse_int() {
        Ok(code) => code
        Err(_) => 1
      }
      if diff_code != 0 or diff_out != "" {
        let detail = if diff_out != "" { diff_out } else { f"exit {diff_code}" }
        errors = errors.push(f"check 4 (diff --check): git diff --check {base_raw}...{pr.head_sha} is not clean: {detail}")
      }
    }
  }

  let checks = derive_checks(pr.checks, opts.ignore_checks)
  let already_merged = pr.state == "MERGED"
  if already_merged and !HEX_OID.matches(pr.merge_commit ?? "") {
    errors = errors.push("check 5 (PR open, not draft, mergeable, checks green): PR is MERGED but reports no valid merge commit")
  }
  if !already_merged and pr.state != "OPEN" {
    errors = errors.push(f"check 5 (PR open, not draft, mergeable, checks green): PR is {pr.state}, expected OPEN")
  }
  if pr.is_draft and !already_merged {
    errors = errors.push("check 5 (PR open, not draft, mergeable, checks green): PR is a draft")
  }
  var pending_notes: List[Str] = []
  if !already_merged and pr.mergeable == "UNKNOWN" {
    pending_notes = pending_notes.push("mergeable is UNKNOWN; retry when GitHub reports a mergeability decision")
  } else if !already_merged and pr.mergeable != "MERGEABLE" {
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
  if !already_merged and failed_names.len() > 0 {
    errors = errors.push("check 5 (PR open, not draft, mergeable, checks green): checks failed: " + failed_names.join(separator: ", "))
  }
  if !already_merged and pending_names.len() > 0 {
    pending_notes = pending_notes.push("checks pending: " + pending_names.join(separator: ", "))
  }
  if !already_merged and checks.len() == 0 and !opts.allow_no_checks {
    pending_notes = pending_notes.push("checks pending: no checks were reported (pass --allow-no-checks to accept without checks)")
  }
  let qualified = github.QualifiedHead(pr.head_sha)
  var armed: Str? = null
  let pending_hard_clear = !already_merged and errors.is_empty()
  if pending_hard_clear and pending_names.len() > 0 and !opts.dry_run {
    match arm_pending(spec, pr.head_sha) {
      Ok(result) => {
        armed = arm_state_name(result.outcome)
        if result.outcome == pr_arm.Refused {
          let reason = result.reason ?? "mutation_refused"
          let detail = if let text = result.detail { f" ({text})" } else { "" }
          pending_notes = pending_notes.push(f"auto-merge refused: {reason}{detail}, nothing was retired")
        } else if result.outcome == pr_arm.Armed {
          pending_notes = pending_notes.push(f"auto-merge armed at {pr.head_sha}, nothing was retired")
        } else {
          pending_notes = pending_notes.push(f"auto-merge already armed at {pr.head_sha}, nothing was retired")
        }
      }
      Err(failure) => {
        armed = "refused"
        pending_notes = pending_notes.push(f"auto-merge not armed: {failure.message}")
      }
    }
  }
  if pending_hard_clear and pending_notes.len() == 0 {
    if pr.auto_merge {
      armed = "already-armed"
      pending_notes += ["auto-merge pending, nothing was retired"]
    } else {
      match queue_observation(spec, qualified) {
        Ok(entry) => {
          if let known = entry { pending_notes += [f"merge queue entry {known.value} pending, nothing was retired"] }
        }
        Err(failure) => { errors += ["cannot verify queue membership: " + failure.message] }
      }
    }
  }
  let hard_error = errors.len() > 0
  for note in pending_notes { errors = errors.push(note) }

  let plan = build_plan(run_dir, rec, spec, pr, host)
  let code = if hard_error { 3 } else if pending_notes.len() > 0 { 5 } else { 0 }
  if code != 0 {
    return Ok(AcceptOutcome(code: code, report: Report(
      ok: false,
      exit_code: code,
      dry_run: opts.dry_run,
      run_dir: run_dir.display(),
      pr: pr_label,
      url: pr.url,
      merge_sha: null,
      armed: armed,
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
      armed: null,
      checks: checks,
      ignored_files: ignored_files,
      retire_status: null,
      retire_detail: null,
      claim: null,
      plan: plan,
      errors: [],
    )))
  }

  let merge_argv = ["pr", "merge", f"{spec.number}", "--repo", spec.repo, "--merge", "--match-head-commit", pr.head_sha]
  var merge_failed = false
  var merge_detail = ""
  if !already_merged {
    match gh_run(merge_argv) {
      Ok(merge_res) => {
        if merge_res.code != 0 {
          merge_failed = true
          let detail = if merge_res.err.trim() != "" { merge_res.err.trim() } else { merge_res.out.trim() }
          merge_detail = f"exit {merge_res.code}: {detail}"
        }
      }
      Err(failure) => {
        merge_failed = true
        merge_detail = failure.message
      }
    }
  }

  let post_view_text = match gh_view(spec, "state,mergeCommit,url,headRefOid,autoMergeRequest") {
    Ok(found) => found
    Err(failure) => {
      let message = if merge_failed {
        f"gh pr merge {spec.number} --merge failed ({merge_detail}) and the PR could not be re-read: {failure.message}"
      } else {
        f"could not re-read the PR after merging: {failure.message}"
      }
      return Ok(AcceptOutcome(code: 1, report: Report(
        ok: false,
        exit_code: 1,
        dry_run: false,
        run_dir: run_dir.display(),
        pr: pr_label,
        url: pr.url,
        merge_sha: null,
        armed: null,
        checks: checks,
        ignored_files: ignored_files,
        retire_status: null,
        retire_detail: null,
        claim: null,
        plan: plan,
        errors: [message],
      )))
    }
  }
  let merged = parse_merged_info(post_view_text)?
  if merged.state != .Merged {
    var queue_entry: github.EntryId? = null
    let still_open = merged.state == .Open and merged.head_sha == pr.head_sha
    if still_open {
      queue_entry = queue_observation(spec, qualified)?
    }
    let pending_merge = still_open and (merged.auto_merge or queue_entry != null)
    let message = if let known = queue_entry {
      f"merge queue entry {known.value} pending, rerun accept after integration, nothing was retired"
    } else if pending_merge {
      "PR is still OPEN with auto-merge pending, rerun accept after integration, nothing was retired"
    } else if merged.state == .Open {
      let suffix = if merge_failed { f" ({merge_detail})" } else { "" }
      f"gh pr merge {spec.number} --merge did not complete: PR is still OPEN, not merged{suffix}; auto-merge or a merge queue may be pending, nothing was retired"
    } else if merge_failed {
      f"gh pr merge {spec.number} --merge failed ({merge_detail}) and PR state is CLOSED"
    } else {
      "PR state after merge is CLOSED, expected MERGED"
    }
    let outcome_code = if pending_merge { 5 } else { 1 }
    return Ok(AcceptOutcome(code: outcome_code, report: Report(
      ok: false,
      exit_code: outcome_code,
      dry_run: false,
      run_dir: run_dir.display(),
      pr: pr_label,
      url: if let found = merged.url { found } else { pr.url },
      merge_sha: null,
      armed: null,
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
  if !HEX_OID.matches(merge_sha) {
    return Ok(AcceptOutcome(code: 1, report: Report(
      ok: false,
      exit_code: 1,
      dry_run: false,
      run_dir: run_dir.display(),
      pr: pr_label,
      url: report_url,
      merge_sha: null,
      armed: null,
      checks: checks,
      ignored_files: ignored_files,
      retire_status: null,
      retire_detail: null,
      claim: null,
      plan: plan,
      errors: [f"gh pr view after merge reported an invalid merge commit: {merge_sha}"],
    )))
  }
  let merged_head = merged.head_sha ?? ""
  if merged_head != pr.head_sha {
    return Ok(AcceptOutcome(code: 1, report: Report(
      ok: false,
      exit_code: 1,
      dry_run: false,
      run_dir: run_dir.display(),
      pr: pr_label,
      url: report_url,
      merge_sha: merge_sha,
      armed: null,
      checks: checks,
      ignored_files: ignored_files,
      retire_status: null,
      retire_detail: null,
      claim: null,
      plan: plan,
      errors: [f"merged PR head {merged_head} does not equal the checked head {pr.head_sha}; the merged commit is not the reviewed commit"],
    )))
  }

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

  let delete_ref = f"refs/heads/{pr.head_ref}"
  let delete_args = ["push", f"--force-with-lease={delete_ref}:{pr.head_sha}", "origin", "--delete", delete_ref]
  match host_git(host, rec.cwd, delete_args, 120) {
    Ok(deleted) => {
      if deleted.code != 0 {
        let detail = if deleted.stderr.trim() != "" { deleted.stderr.trim() } else { deleted.stdout.trim() }
        let combined_lower = (deleted.stdout + "\n" + deleted.stderr).lower()
        var already_deleted = "remote ref does not exist" in combined_lower
        if !already_deleted {
          match host_git(host, rec.cwd, ["ls-remote", "origin", delete_ref], 60) {
            Ok(remaining) => {
              if remaining.code == 0 and remote_sha_of(remaining.stdout.lines(), delete_ref) == null {
                already_deleted = true
              }
            }
            Err(_) => {}
          }
        }
        if !already_deleted {
          post_errors = post_errors.push(f"failed to delete remote branch {pr.head_ref} (refusing to delete a moved ref): {detail}")
        }
      }
    }
    Err(failure) => {
      post_errors = post_errors.push(f"failed to delete remote branch {pr.head_ref}: {failure.message}")
    }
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
    armed: null,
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
  if let status = report.armed { lines = lines.push(f"auto-merge: {status}") }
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
