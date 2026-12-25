##! Find, and optionally delete, old remote branches associated with closed PRs.

const HELP = """usage: close-stale-prs [-h] [--dry-run | --delete]

Find, and optionally delete, old remote branches associated with closed PRs.

Branch tip dates come from GitHub's API; branch deletion is performed with
`git push --force-with-lease` so GitHub's own receive-pack verifies the
branch is still at the observed tip OID before the delete is applied. The
default behavior is a dry run. A branch is eligible for deletion only when:

* it is a branch in the current repository, not a fork's branch;
* it has no open pull request;
* every associated pull request is closed, merged, and at least one year old;
* its latest commit is at least one calendar year old;
* its tip is the final head of a merged pull request or an ancestor of the
  default branch; and
* it is neither the default nor a protected branch.

A branch whose tip moved after the snapshot is refused, reported, and left
for a later run; closed but unmerged pull requests are printed for review but
are never deleted. `gh` is used for all API reads; `git` is used only for
the lease-protected deletion.

options:
  -h, --help  show this help message and exit
  --version   print the name and version
  --dry-run   only report candidates; this is the default
  --delete    delete eligible branches through the GitHub API

Examples:
  close-stale-prs
  close-stale-prs --delete


Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""
const USAGE = "usage: close-stale-prs [-h] [--dry-run | --delete]"
const NANOSECONDS = 1000000000
const GIT_TIMEOUT = 120s
const OID = rx"^[0-9a-f]{40}$"
const TIMESTAMP = rx"^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?(Z|z|[+-]\d{2}:\d{2})$"
const NAIVE_TIMESTAMP = rx"^\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?)?$"

error Failure = Failed

type PullRequest = {number: Int, title: Str, branch: Str, state: Str, closed_at: Int?, merged_at: Int?, url: Str, head_oid: Str?}
type Branch = {name: Str, last_commit_at: Int, tip_oid: Str, protected: Bool, pulls: List[PullRequest], complete: Bool}
type Captured = {code: Int, out: Str, err: Str}
type Remote = {url: Str, extra: List[Str]}

pure member(value: Any, key: Str) -> Any {
  match value.require(Map[Any]) {
    Ok(table) => table.get(key) ?? null
    Err(_) => null
  }
}

pure text_of(value: Any) -> Str? {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => null
  }
}

pure int_of(value: Any) -> Int? {
  match value.require(Int) {
    Ok(number) => number
    Err(_) => null
  }
}

pure list_of(value: Any) -> List[Any]? {
  match value.require(List[Any]) {
    Ok(items) => items
    Err(_) => null
  }
}

pure pad(number: Int, width: Int) -> Str {
  var text = f"{number}"
  while text.byte_len() < width { text = "0" + text }
  text
}

proc parse_timestamp(value: Any, field_name: Str) -> Result[Int, Error] {
  guard let text = text_of(value) else { return Err(Failure.Failed(f"missing or invalid {field_name} timestamp")) }
  let found = TIMESTAMP.captures(text)
  if found.len() == 0 {
    if NAIVE_TIMESTAMP.matches(text) { return Err(Failure.Failed(f"{field_name} timestamp has no timezone: {text}")) }
    return Err(Failure.Failed(f"invalid {field_name} timestamp: {text}"))
  }
  let hour = found[4].parse_int()?
  let minute = found[5].parse_int()?
  let second = found[6].parse_int()?
  if hour > 23 or minute > 59 or second > 59 { return Err(Failure.Failed(f"invalid {field_name} timestamp: {text}")) }
  let moment = match time.from_calendar(found[1].parse_int()?, found[2].parse_int()?, found[3].parse_int()?, hour, minute, second, true) {
    Ok(epoch) => epoch
    Err(_) => { return Err(Failure.Failed(f"invalid {field_name} timestamp: {text}")) }
  }
  let digits = found[7]
  let micros = if digits == "" { 0 } else { (digits + "000000")[0..6].parse_int()? }
  let zone = found[8]
  var shift = 0
  if zone != "Z" and zone != "z" {
    let sign = if zone[0..1] == "-" { -1 } else { 1 }
    shift = sign * (zone[1..3].parse_int()? * 3600 + zone[4..6].parse_int()? * 60)
  }
  Ok(moment - shift * NANOSECONDS + micros * 1000)
}

proc isoformat(epoch: Int) -> Result[Str, Error] {
  let calendar = time.to_calendar(epoch, true)?
  let micros = calendar.nanosecond / 1000
  let fraction = if micros == 0 { "" } else { "." + pad(micros, 6) }
  Ok(f"{pad(calendar.year, 4)}-{pad(calendar.month, 2)}-{pad(calendar.day, 2)}T{pad(calendar.hour, 2)}:{pad(calendar.minute, 2)}:{pad(calendar.second, 2)}{fraction}+00:00")
}

proc iso_date(epoch: Int) -> Result[Str, Error] {
  let calendar = time.to_calendar(epoch, true)?
  Ok(f"{pad(calendar.year, 4)}-{pad(calendar.month, 2)}-{pad(calendar.day, 2)}")
}

proc one_year_ago(now: Int) -> Result[Int, Error] {
  let calendar = time.to_calendar(now, true)?
  let earlier = match time.from_calendar(calendar.year - 1, calendar.month, calendar.day, calendar.hour, calendar.minute, calendar.second, true) {
    Ok(epoch) => epoch
    Err(_) => time.from_calendar(calendar.year - 1, calendar.month, 28, calendar.hour, calendar.minute, calendar.second, true)?
  }
  Ok(earlier + calendar.nanosecond)
}

proc ensure_tool(name: Str, message: Str) -> Result[Unit, Error] {
  match process.which(name) {
    Ok(_) => Ok()
    Err(_) => Err(Failure.Failed(message))
  }
}

proc capture_gh(arguments: List[Str]) -> Result[Captured, Error] {
  let result = run.capture --text gh @arguments
  Ok(Captured(code: result.status.exit_code()?, out: result.stdout, err: result.stderr))
}

proc run_gh(arguments: List[Str]) -> Result[Str, Error] {
  ensure_tool("gh", "gh CLI is not installed or is not on PATH")?
  let result = capture_gh(arguments)?
  if result.code != 0 {
    let details = if result.err.trim() != "" { result.err.trim() } else { result.out.trim() }
    var message = f"gh {arguments.join(" ")} failed"
    if details != "" { message = message + f": {details}" }
    return Err(Failure.Failed(message))
  }
  Ok(result.out)
}

proc run_gh_json(arguments: List[Str]) -> Result[Any, Error] {
  let output = run_gh(arguments)?
  match json.decode(output) {
    Ok(value) => Ok(value)
    Err(failure) => Err(Failure.Failed(f"gh returned invalid JSON: {failure.message}"))
  }
}

proc repository_name() -> Result[Str, Error] {
  let repository = run_gh_json(["repo", "view", "--json", "nameWithOwner"])?
  guard let name = text_of(member(repository, "nameWithOwner")) else {
    return Err(Failure.Failed("could not determine the current GitHub repository"))
  }
  Ok(name)
}

proc default_branch_name() -> Result[Str, Error] {
  let repository = run_gh_json(["repo", "view", "--json", "defaultBranchRef"])?
  guard let name = text_of(member(member(repository, "defaultBranchRef"), "name")) else {
    return Err(Failure.Failed("could not determine the repository's default branch"))
  }
  Ok(name)
}

proc head_oid(pull: Any) -> Result[Str?, Error] {
  let value = member(pull, "headRefOid")
  if value == null { return Ok(null) }
  let text = text_of(value)
  if text != null and OID.matches(text) { return Ok(text) }
  Err(Failure.Failed("GitHub returned a pull request with an invalid head OID"))
}

proc closed_pull_requests(cutoff: Int) -> Result[Map[List[PullRequest]], Error] {
  let pulls = run_gh_json([
    "pr", "list", "--state", "closed", "--limit", "1000", "--search", f"closed:<{iso_date(cutoff)?}",
    "--json", "number,title,headRefName,headRefOid,isCrossRepository,closedAt,mergedAt,url"
  ])?
  guard let entries = list_of(pulls) else { return Err(Failure.Failed("expected a JSON array from gh pr list")) }
  var by_branch: Map[List[PullRequest]] = {}
  for pull in entries {
    if pull.require(Map[Any]) is Err(_) { continue }
    if member(pull, "isCrossRepository").require(Bool) != Ok(false) { continue }
    guard let head_branch = text_of(member(pull, "headRefName")) else { continue }
    let closed_at = parse_timestamp(member(pull, "closedAt"), "closedAt")?
    if closed_at > cutoff { continue }
    let merged_value = member(pull, "mergedAt")
    let merged_at: Int? = if merged_value == null { null } else { parse_timestamp(merged_value, "merged_at")? }
    let number = int_of(member(pull, "number"))
    let title = text_of(member(pull, "title"))
    let url = text_of(member(pull, "url"))
    if number == null or title == null or url == null {
      return Err(Failure.Failed("GitHub returned a pull request with invalid fields"))
    }
    let entry = PullRequest(number: number, title: title, branch: head_branch, state: if merged_at != null { "MERGED" } else { "CLOSED" },
                            closed_at: closed_at, merged_at: merged_at, url: url, head_oid: head_oid(pull)?)
    by_branch[head_branch] = (by_branch.get(head_branch) ?? []).push(entry)
  }
  Ok(by_branch)
}

const BRANCH_FIELD = """
    branch_INDEX: ref(qualifiedName: QUALIFIED) {
      name
      branchProtectionRule {
        allowsDeletions
      }
      associatedPullRequests(first: 100) {
        nodes {
          number
          title
          state
          closedAt
          mergedAt
          url
          headRefOid
        }
        pageInfo {
          hasNextPage
        }
      }
      target {
        ... on Commit {
          oid
          committedDate
        }
      }
    }
"""

proc associated_pull_request(pull: Any, branch_name: Str) -> Result[PullRequest, Error] {
  if pull.require(Map[Any]) is Err(_) { return Err(Failure.Failed("GitHub returned an invalid associated PR")) }
  let number = int_of(member(pull, "number"))
  let title = text_of(member(pull, "title"))
  let state = text_of(member(pull, "state"))
  let url = text_of(member(pull, "url"))
  if number == null or title == null or state == null or url == null {
    return Err(Failure.Failed("GitHub returned an associated PR with invalid fields"))
  }
  let closed_value = member(pull, "closedAt")
  let merged_value = member(pull, "mergedAt")
  let closed_at: Int? = if closed_value == null { null } else { parse_timestamp(closed_value, "closedAt")? }
  let merged_at: Int? = if merged_value == null { null } else { parse_timestamp(merged_value, "mergedAt")? }
  Ok(PullRequest(number: number, title: title, branch: branch_name, state: state, closed_at: closed_at,
                 merged_at: merged_at, url: url, head_oid: head_oid(pull)?))
}

proc branch_snapshot(branch_data: Any, branch_name: Str) -> Result[Branch, Error] {
  let target = member(branch_data, "target")
  let tip_oid = text_of(member(target, "oid"))
  if tip_oid == null or !OID.matches(tip_oid) {
    return Err(Failure.Failed(f"GitHub returned an invalid branch tip OID for '{branch_name}'"))
  }
  let associated = member(branch_data, "associatedPullRequests")
  let nodes = list_of(member(associated, "nodes"))
  let page_info = member(associated, "pageInfo")
  if nodes == null or page_info.require(Map[Any]) is Err(_) {
    return Err(Failure.Failed("GitHub returned invalid associated PR data"))
  }
  var pulls: List[PullRequest] = []
  for node in nodes { pulls = pulls.push(associated_pull_request(node, branch_name)?) }
  Ok(Branch(name: branch_name, last_commit_at: parse_timestamp(member(target, "committedDate"), "commit date")?, tip_oid: tip_oid,
            protected: member(branch_data, "branchProtectionRule") != null, pulls: pulls,
            complete: member(page_info, "hasNextPage").require(Bool) == Ok(false)))
}

proc branches(repository: Str, names: List[Str]) -> Result[Map[Branch], Error] {
  let parts = repository.split("/")
  let owner = parts[0]
  let name = parts[1..parts.len()].join("/")
  var found: Map[Branch] = {}
  var offset = 0
  while offset < names.len() {
    let end = if offset + 50 < names.len() { offset + 50 } else { names.len() }
    let batch = names[offset..end]
    var fields = ""
    for index in range(batch.len()) {
      fields = fields + BRANCH_FIELD.replace("INDEX", with: f"{index}").replace("QUALIFIED", with: json.encode(f"refs/heads/{batch[index]}")?)
    }
    let query = "query($owner: String!, $name: String!) { repository(owner: $owner, name: $name) { " + fields + " } }"
    let response = run_gh_json(["api", "graphql", "-F", f"owner={owner}", "-F", f"name={name}", "-f", f"query={query}"])?
    let data = member(member(response, "data"), "repository")
    if data.require(Map[Any]) is Err(_) { return Err(Failure.Failed("GitHub returned invalid branch GraphQL data")) }
    for index in range(batch.len()) {
      let branch_data = member(data, f"branch_{index}")
      if branch_data == null { continue }
      if branch_data.require(Map[Any]) is Err(_) { return Err(Failure.Failed("GitHub returned an invalid branch GraphQL object")) }
      found[batch[index]] = branch_snapshot(branch_data, batch[index])?
    }
    offset = offset + 50
  }
  Ok(found)
}

proc git_raw(dir: Path, arguments: List[Str]) -> Result[Captured, Error] {
  let result = cd (dir) { run.capture --text --timeout=GIT_TIMEOUT /usr/bin/env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git @arguments }?
  Ok(Captured(code: result.status.exit_code()?, out: result.stdout, err: result.stderr))
}

proc git(dir: Path, arguments: List[Str]) -> Result[Captured, Error] {
  ensure_tool("git", "git CLI is not installed or is not on PATH")?
  match git_raw(dir, arguments) {
    Ok(result) => Ok(result)
    Err(failure) => {
      if "timed out" in failure.message { return Err(Failure.Failed("git push timed out")) }
      Err(failure)
    }
  }
}

proc repository_remote() -> Result[Remote, Error] {
  let data = run_gh_json(["repo", "view", "--json", "url,sshUrl"])?
  if data.require(Map[Any]) is Err(_) { return Err(Failure.Failed("could not determine the repository remote URL")) }
  let configured = run_gh(["config", "get", "git_protocol"])?.trim()
  if configured == "ssh" {
    let ssh_url = text_of(member(data, "sshUrl")) ?? ""
    if ssh_url == "" { return Err(Failure.Failed("could not determine the repository SSH URL")) }
    return Ok(Remote(url: ssh_url, extra: []))
  }
  let url = text_of(member(data, "url")) ?? ""
  if url == "" { return Err(Failure.Failed("could not determine the repository HTTPS URL")) }
  Ok(Remote(url: url, extra: ["-c", "credential.helper=!gh auth git-credential"]))
}

proc branch_tip(repository: Str, branch: Str) -> Result[Str?, Error] {
  let parts = repository.split("/")
  let query = "query($owner: String!, $name: String!, $ref: String!) { repository(owner: $owner, name: $name) { ref(qualifiedName: $ref) { target { ... on Commit { oid } } } } }"
  let response = run_gh_json(["api", "graphql", "-F", f"owner={parts[0]}", "-F", f"name={parts[1..parts.len()].join("/")}",
                              "-F", f"ref=refs/heads/{branch}", "-f", f"query={query}"])?
  let data = member(member(response, "data"), "repository")
  if data.require(Map[Any]) is Err(_) { return Err(Failure.Failed("GitHub returned invalid branch ref data")) }
  let ref = member(data, "ref")
  if ref == null { return Ok(null) }
  if ref.require(Map[Any]) is Err(_) { return Err(Failure.Failed("GitHub returned an invalid branch ref object")) }
  let oid = text_of(member(member(ref, "target"), "oid"))
  if oid == null { return Err(Failure.Failed("GitHub returned an invalid branch tip OID")) }
  Ok(oid)
}

proc push_delete(url: Str, extra: List[Str], ref: Str, expected_oid: Str) -> Result[Captured, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let directory = scratch.host_path()?
  let init = git(directory, ["init", "-q"])?
  if init.code != 0 { return Err(Failure.Failed(f"git init failed: {init.err.trim()}")) }
  git(directory, extra + ["push", f"--force-with-lease={ref}:{expected_oid}", url, "--delete", ref])
}

proc delete_branch(repository: Str, branch: Str, expected_oid: Str) -> Result[Str, Error] {
  if !OID.matches(expected_oid) { return Err(Failure.Failed(f"refusing to delete '{branch}': invalid tip OID")) }
  let remote = repository_remote()?
  let ref = f"refs/heads/{branch}"
  let push = push_delete(remote.url, remote.extra, ref, expected_oid)?
  if push.code == 0 { return Ok("deleted") }
  let detail = if push.err.trim() != "" { push.err.trim() } else if push.out.trim() != "" { push.out.trim() } else { "git push failed" }
  let tip = match branch_tip(repository, branch) {
    Ok(found) => found
    Err(failure) => {
      return Err(Failure.Failed(f"git push failed to delete {branch}: {detail}; could not re-check the branch tip: {failure.message}"))
    }
  }
  if tip == null { return Ok("already-gone") }
  if tip != expected_oid { return Ok("advanced") }
  Err(Failure.Failed(f"git push failed to delete {branch}: {detail}"))
}

proc print_pull_request(pull: PullRequest) -> Result[Unit, Error] {
  let closed = if pull.closed_at == null { "open" } else { iso_date(pull.closed_at)? }
  print f"    PR #{pull.number} [{pull.state.lower()}] {closed} {pull.url} — {pull.title}"
  Ok()
}

proc tip_integrated(repository: Str, default_branch: Str, branch: Branch) -> Result[Bool, Error] {
  for pull in branch.pulls {
    if pull.state == "MERGED" and pull.head_oid == branch.tip_oid { return Ok(true) }
  }
  let comparison = run_gh_json(["api", f"repos/{repository}/compare/{branch.tip_oid}...{default_branch}"])?
  let status = text_of(member(comparison, "status"))
  if comparison.require(Map[Any]) is Err(_) or status == null or status not in ["ahead", "identical", "behind", "diverged"] {
    return Err(Failure.Failed("GitHub returned invalid comparison data"))
  }
  Ok(status in ["ahead", "identical"])
}

proc eligibility(branch: Branch, branch_name: Str, default_branch: Str, cutoff: Int) -> List[Str] {
  var reasons: List[Str] = []
  if !branch.complete { reasons = reasons.push("has more than 100 associated pull requests") }
  if [pull for pull in branch.pulls if pull.state == "OPEN"].len() > 0 { reasons = reasons.push("has an open pull request") }
  if branch_name == default_branch { reasons = reasons.push("is the default branch") }
  if branch.protected { reasons = reasons.push("is protected") }
  if [pull for pull in branch.pulls if pull.closed_at != null and pull.closed_at > cutoff].len() > 0 {
    reasons = reasons.push("has a pull request closed after the cutoff")
  }
  if [pull for pull in branch.pulls if pull.state == "CLOSED"].len() > 0 {
    reasons = reasons.push("has a closed but unmerged pull request")
  }
  reasons
}

proc scan(delete: Bool) -> Result[Int, Error] {
  let now = time.now() * 1000000
  let cutoff = one_year_ago(now)?
  let repository = repository_name()?
  let default_branch = default_branch_name()?
  print f"Repository: {repository}"
  print f"Cutoff:     {isoformat(cutoff)?}"
  print f"Mode:       {if delete { "delete" } else { "dry run" }}"
  let closed = closed_pull_requests(cutoff)?
  let candidates_names = [key for {key, value} in closed] |> sort()
  let remote_branches = branches(repository, candidates_names)?
  var candidates = 0
  var skipped = 0
  var deletion_failed = false
  for branch_name in candidates_names {
    guard let branch = remote_branches.get(branch_name) else { continue }
    if branch.last_commit_at > cutoff { continue }
    print f"\n{branch_name} (last commit {isoformat(branch.last_commit_at)?})"
    for pull in branch.pulls { print_pull_request(pull)? }
    let reasons = eligibility(branch, branch_name, default_branch, cutoff)
    if reasons.len() > 0 {
      skipped += 1
      print f"    SKIP: {reasons.join("; ")}"
      continue
    }
    if !tip_integrated(repository, default_branch, branch)? {
      skipped += 1
      print "    SKIP: tip is neither a merged pull request head nor in the default branch"
      continue
    }
    candidates += 1
    if !delete {
      print "    DRY RUN: would delete"
      continue
    }
    match delete_branch(repository, branch_name, branch.tip_oid) {
      Ok(outcome) => {
        if outcome == "deleted" {
          print "    DELETED"
        } else if outcome == "advanced" {
          skipped += 1
          print "    SKIP: branch advanced since the snapshot; left for a later run"
        } else {
          skipped += 1
          print "    SKIP: branch no longer exists"
        }
      }
      Err(failure) => {
        eprint f"    ERROR: {failure.message}"
        deletion_failed = true
      }
    }
  }
  print f"\nEligible branches: {candidates}"
  print f"Skipped branches:  {skipped}"
  Ok(if deletion_failed { 1 } else { 0 })
}

proc usage_error(message: Str) -> Int {
  eprint $USAGE
  eprint f"close-stale-prs: error: {message}"
  2
}

proc run_cli(argv: List[Str]) -> Int {
  var delete = false
  var dry_run = false
  var unknown: List[Str] = []
  for word in argv {
    if word == "-h" or word == "--help" {
      match io.write_stdout(HELP) {
        Ok(_) => { return 0 }
        Err(_) => { return 1 }
      }
    }
    if word == "--delete" { delete = true } else if word == "--dry-run" { dry_run = true } else { unknown = unknown.push(word) }
  }
  if delete and dry_run { return usage_error("argument --delete: not allowed with argument --dry-run") }
  if unknown.len() > 0 { return usage_error(f"unrecognized arguments: {unknown.join(" ")}") }
  match scan(delete) {
    Ok(code) => code
    Err(failure) => {
      eprint f"error: {failure.message}"
      1
    }
  }
}

exit run_cli(args)
