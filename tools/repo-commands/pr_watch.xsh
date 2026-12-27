##! Print the reviews, review comments, issue comments and checks a pull request collected, optionally only those created at or after a timestamp, so watch loops poll one command instead of retyping four gh calls (USR-185).

use footer

error WatchError = Usage | Command

type Ran = {code: Int, out: Str, err: Str}

const PAGE_SIZE = 100
# Timestamps are compared as text, so an offset such as +02:00 would give a wrong answer.
const UTC_TIME = rx"^\d{4}-\d{2}-\d{2}(T\d{2}:\d{2}(:\d{2}(\.\d+)?)?Z?)?$"

const USAGE = """
usage: pr-watch OWNER/REPO#N [--since YYYY-MM-DDTHH:MM:SSZ]
       pr-watch -h | --version

Prints one JSON object with reviews, review_comments, issue_comments and checks.
With --since, only items created at or after the timestamp are printed.
"""

proc usage(detail: Str) -> Error {
  WatchError.Usage(f"{detail}\n{USAGE}")
}

proc run_capture(argv: List[Str]) -> Result[Ran, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/out"
  let err = fp"{scratch.host_path()?}/err"
  let status = process.run(process.command_argv(argv[0], argv, stdout: out, stderr: err))?
  Ok(Ran(code: status.exit_code() ?? 1, out: out.read_text() ?? "", err: err.read_text() ?? ""))
}

proc gh_json(argv: List[Str]) -> Result[Any, Error] {
  let ran = run_capture(["gh"] + argv)?
  if ran.code != 0 {
    return Err(WatchError.Command(f"gh {argv.join(separator: " ")} failed ({ran.code}): {ran.err.trim()}"))
  }
  json.decode(ran.out)
}

## Read every page of a list; without this, comments after the thirtieth are never seen.
proc gh_list(endpoint: Str) -> Result[List[Map[Any]], Error] {
  var items: List[Map[Any]] = []
  var page = 1
  loop {
    let found = table(gh_json(["api", f"{endpoint}?per_page={PAGE_SIZE}&page={page}"])?)
    items += found
    return Ok(items) when found.len() < PAGE_SIZE
    page += 1
  }
}

proc table(value: Any) -> List[Map[Any]] {
  match value.require(List[Any]) {
    Ok(items) => [item.require(Map[Any]) ?? {} for item in items]
    Err(_) => []
  }
}

proc field(item: Map[Any], key: Str) -> Any {
  item.get(key) ?? null
}

proc text_field(item: Map[Any], key: Str) -> Str {
  match field(item, key).require(Str) {
    Ok(found) => found
    Err(_) => ""
  }
}

proc author_of(item: Map[Any]) -> Str {
  match field(item, "user").require(Map[Any]) {
    Ok(user) => text_field(user, "login")
    Err(_) => ""
  }
}

proc since_ok(item: Map[Any], since: Str) -> Bool {
  if since == "" { return true }
  var created = text_field(item, "created_at")
  if created == "" { created = text_field(item, "submitted_at") }
  created == "" or created >= since
}

proc review_rows(items: List[Map[Any]], since: Str) -> List[Any] {
  var rows: List[Any] = []
  for item in items {
    if !since_ok(item, since) { continue }
    rows = rows.push({id: field(item, "id"), author: author_of(item), state: field(item, "state"), submitted_at: field(item, "submitted_at"), url: field(item, "html_url")})
  }
  rows
}

proc comment_rows(items: List[Map[Any]], since: Str) -> List[Any] {
  var rows: List[Any] = []
  for item in items {
    if !since_ok(item, since) { continue }
    rows = rows.push({id: field(item, "id"), author: author_of(item), created_at: field(item, "created_at"), url: field(item, "html_url")})
  }
  rows
}

## gh pr checks exits 8 while any check is pending, but still prints the JSON
## rollup on stdout; only other exit codes are failures. A pull request without
## checks, such as one opened a moment ago, is an empty list rather than an error.
proc gh_checks(pr: Str, repo: Str) -> Result[Any, Error] {
  let ran = run_capture(["gh", "pr", "checks", pr, "--repo", repo, "--json", "name,state,bucket,startedAt,completedAt,link"])?
  return Ok([]) when ran.code == 1 and "no checks reported" in ran.err
  if ran.code != 0 and ran.code != 8 {
    return Err(WatchError.Command(f"gh pr checks {pr} failed ({ran.code}): {ran.err.trim()}"))
  }
  json.decode(ran.out)
}

## Queued and in-progress checks carry the zero time until they finish; a
## missing or zero startedAt means "not started yet", so --since keeps it.
const ZERO_TIME = "0001-01-01T00:00:00Z"

proc check_rows(pr: Str, repo: Str, since: Str) -> Result[List[Any], Error] {
  let checks = gh_checks(pr, repo)?
  var rows: List[Any] = []
  for item in table(checks) {
    let started = text_field(item, "startedAt")
    if since != "" and started != "" and started != ZERO_TIME and started < since { continue }
    rows = rows.push({name: field(item, "name"), state: field(item, "state"), bucket: field(item, "bucket"), started_at: field(item, "startedAt"), completed_at: field(item, "completedAt"), url: field(item, "link")})
  }
  Ok(rows)
}

proc dispatch(argv: List[Str]) -> Result[Int, Error] {
  if argv == ["-h"] or argv == ["--help"] {
    footer.help(USAGE)
    return Ok(0)
  }
  if argv.len() < 1 { return Err(usage("OWNER/REPO#N is required")) }
  let spec = argv[0]
  let parts = spec.split("#")
  if parts.len() != 2 or parts[0].split("/").len() != 2 or parts[0].split("/")[0] == "" or parts[0].split("/")[1] == "" {
    return Err(usage(f"invalid PR spec {spec}: expected OWNER/REPO#N"))
  }
  var since = ""
  var index = 1
  while index < argv.len() {
    if argv[index] == "--since" {
      if index + 1 >= argv.len() { return Err(usage("--since requires a timestamp")) }
      since = argv[index + 1]
      if !UTC_TIME.matches(since) { return Err(usage(f"invalid --since {since}: expected YYYY-MM-DDTHH:MM:SSZ")) }
      index += 1
    } else {
      return Err(usage(f"unknown argument {argv[index]}"))
    }
    index += 1
  }
  let repo = parts[0]
  let number = parts[1]
  let base = f"repos/{repo}/pulls/{number}"
  let reviews = review_rows(gh_list(base + "/reviews")?, since)
  let review_comments = comment_rows(gh_list(base + "/comments")?, since)
  let issue_comments = comment_rows(gh_list(f"repos/{repo}/issues/{number}/comments")?, since)
  let checks = check_rows(number, repo, since)?
  print json.encode({pr: spec, reviews: reviews, review_comments: review_comments, issue_comments: issue_comments, checks: checks})?
  Ok(0)
}

match dispatch(args) {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"pr-watch: {failure.message}"
    exit 2 when failure is WatchError.Usage
    exit 1
  }
}
