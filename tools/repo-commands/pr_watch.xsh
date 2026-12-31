##! Print the reviews, review comments, issue comments and checks a pull request collected, optionally only those created at or after a timestamp, so watch loops poll one command instead of retyping four gh calls (USR-185).

use footer
use stdlib.github

error WatchError = Usage | Command

type Ran = {code: Int, out: Str, err: Str}

const PAGE_SIZE = 100
# Timestamps are compared as text, so an offset such as +02:00 would give a wrong answer.
const UTC_TIME = rx"^\d{4}-\d{2}-\d{2}(T\d{2}:\d{2}(:\d{2}(\.\d+)?)?Z?)?$"

const USAGE = """
usage: pr-watch OWNER/REPO#N [--since YYYY-MM-DDTHH:MM:SSZ]
       pr-watch OWNER/REPO#N --wait [--required] [--timeout SECONDS] [--interval SECONDS]
       pr-watch OWNER/REPO#N --wait --integrated HEAD [--entry ID] [--timeout SECONDS] [--interval SECONDS]
       pr-watch -h | --version

Prints one JSON object with reviews, review_comments, issue_comments and checks.
With --since, only items created at or after the timestamp are printed.

--wait polls the checks (every 30 seconds) and prints one JSON object when they
finish: pr, head, verdict, passed, failures and pending. It stops at the first
failure. Checks count as passed only when two polls in a row agree on the head
commit and the number of checks, because workflows register late after a push.
--required reads only the required checks. Verdicts and exit statuses:
  pass     0  every check passed or was skipped
  fail     4  a check failed or was cancelled
  timeout  5  checks were still pending after --timeout (default 1800)
  none     6  four polls in a row found no checks
--integrated waits for a merged PR at the exact qualified 40-hex HEAD.
Use --entry to resume an observed queue entry. A replacement, removal,
changed head or closed PR exits 4. An open PR, even with a mergeable group,
waits until merge or timeout (5). Uses the XSH GitHub environment credential.
Other failures exit 1, and a wrong command line exits 2.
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

enum Bucket: Str { Passed = "pass", Skipped = "skipping", Pending = "pending", Failed = "fail", Cancelled = "cancel" }
enum Verdict: Str { Pass = "pass", Fail = "fail", Timeout = "timeout", NoChecks = "none" }

type Check = {name: Str, url: Str, bucket: Bucket}
type Poll = {head: Str, checks: List[Check]}
type Named = {name: Str, url: Str}
type Waiting = {pr: Str, repo: Str, spec: Str, required: Bool, limit: Int, interval: Int}

proc check_of(item: Map[Any]) -> Result[Check, Error] {
  let name = text_field(item, "name")
  let word = text_field(item, "bucket")
  let known: Bucket? = match word {
    "pass" => .Passed
    "skipping" => .Skipped
    "pending" => .Pending
    "fail" => .Failed
    "cancel" => .Cancelled
    else => null
  }
  if let bucket = known { return Ok(Check(name: name, url: text_field(item, "link"), bucket: bucket)) }
  Err(WatchError.Command(f"gh reported an unknown status for {name}: {word}"))
}

proc poll_checks(wanted: Waiting) -> Result[Poll, Error] {
  let view = gh_json(["pr", "view", wanted.pr, "--repo", wanted.repo, "--json", "headRefOid"])?
  let head = text_field(view.require(Map[Any])?, "headRefOid")
  let only: List[Str] = if wanted.required { ["--required"] } else { [] }
  let ran = run_capture(["gh", "pr", "checks", wanted.pr, "--repo", wanted.repo, "--json", "name,bucket,link"] + only)?
  if ran.code == 1 and "checks reported on the" in ran.err { return Ok(Poll(head: head, checks: [])) }
  if ran.out.trim() == "" {
    return Err(WatchError.Command(f"gh pr checks {wanted.pr} failed ({ran.code}): {ran.err.trim()}"))
  }
  Ok(Poll(head: head, checks: [check_of(item)? for item in json.decode(ran.out)?.require(List[Map[Any]])?]))
}

pure in_buckets(poll: Poll, buckets: List[Bucket]) -> List[Check] {
  [check for check in poll.checks if check.bucket in buckets]
}

pure exit_status(verdict: Verdict) -> Int {
  match verdict {
    Pass => 0
    Fail => 4
    Timeout => 5
    NoChecks => 6
  }
}

proc finish(wanted: Waiting, poll: Poll, verdict: Verdict) -> Result[Int, Error] {
  let failures = [Named(name: check.name, url: check.url) for check in in_buckets(poll, [.Failed, .Cancelled])]
  let pending = [check.name for check in in_buckets(poll, [.Pending])]
  print json.encode({pr: wanted.spec, head: poll.head, verdict: verdict, passed: in_buckets(poll, [.Passed, .Skipped]).len(), failures: failures, pending: pending})?
  Ok(exit_status(verdict))
}

proc wait_checks(wanted: Waiting) -> Result[Int, Error] {
  let deadline = time.now()? + wanted.limit * 1000
  var last: Poll? = null
  var agreed = 0
  var errors = 0
  while true {
    match poll_checks(wanted) {
      Err(failure) => {
        errors += 1
        if errors >= 3 { return Err(failure) }
      }
      Ok(poll) => {
        errors = 0
        if in_buckets(poll, [.Failed, .Cancelled]).len() > 0 { return finish(wanted, poll, .Fail) }
        var same = false
        if let previous = last { same = previous.head == poll.head and previous.checks.len() == poll.checks.len() }
        let settled = in_buckets(poll, [.Pending]).len() == 0
        agreed = if !settled { 0 } else if same { agreed + 1 } else { 1 }
        last = poll
        if poll.checks.len() > 0 and agreed >= 2 { return finish(wanted, poll, .Pass) }
        if poll.checks.len() == 0 and agreed >= 4 { return finish(wanted, poll, .NoChecks) }
      }
    }
    if time.now()? >= deadline {
      if let poll = last { return finish(wanted, poll, .Timeout) }
      return Err(WatchError.Command(f"no answer from gh within {wanted.limit} seconds"))
    }
    time.sleep(wanted.interval * 1s)
  }
  Err(WatchError.Command("unreachable"))
}

enum Outcome: Str { Merged = "merged", Closed = "closed", Stale = "stale", Removed = "removed", Replaced = "replaced", Expired = "timeout" }

type QualifiedHead = {oid: Str}
type EntryId = {value: Str}

proc wait_integration(wanted: Waiting, expected: QualifiedHead, initial: EntryId?) -> Result[Int, Error] {
  let client = github.default_client()?
  let parts = wanted.repo.split("/")
  let number = wanted.pr.parse_int() ?? 0
  if number < 1 or number > 2147483647 { return Err(usage("expected a positive PR number")) }
  let deadline = time.now()? + wanted.limit * 1000
  var entry: Str? = if let id = initial { id.value } else { null }
  while true {
    let pull = github.pull_request(client, parts[0], parts[1], number)?
    var verdict: Outcome? = null
    match github.integration(pull, expected.oid, entry) {
      github.Integrated => { verdict = .Merged }
      github.Abandoned => { verdict = .Closed }
      github.Stale => { verdict = .Stale }
      github.Removed => { verdict = .Removed }
      github.Replaced => { verdict = .Replaced }
      github.InQueue(current) => { entry = current.id }
      github.Pending => {}
    }
    if verdict == null and time.now()? >= deadline { verdict = .Expired }
    if let result = verdict {
      print json.encode({pr: wanted.spec, head: pull.headRefOid, verdict: result, entry: pull.entry})?
      return Ok(if result == .Merged { 0 } else if result == .Expired { 5 } else { 4 })
    }
    let now = time.now()?
    let left = deadline - now
    let interval = wanted.interval * 1000
    if left > 0 { time.sleep((if left < interval { left } else { interval }) * 1ms) }
  }
  Err(WatchError.Command("unreachable"))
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
  var waits = false
  var required = false
  var expected: Str? = null
  var entry: EntryId? = null
  var limit = 1800
  var interval = 30
  var wait_only = ""
  var index = 1
  while index < argv.len() {
    if argv[index] == "--since" {
      if index + 1 >= argv.len() { return Err(usage("--since requires a timestamp")) }
      since = argv[index + 1]
      if !UTC_TIME.matches(since) { return Err(usage(f"invalid --since {since}: expected YYYY-MM-DDTHH:MM:SSZ")) }
      index += 1
    } else if argv[index] == "--wait" {
      waits = true
    } else if argv[index] in ["--integrated", "--entry"] {
      wait_only = argv[index]
      if index + 1 >= argv.len() or argv[index + 1] == "" { return Err(usage(f"{wait_only} requires a value")) }
      index += 1
      if wait_only == "--entry" { entry = EntryId(argv[index]) } else { expected = argv[index] }
    } else if argv[index] == "--required" {
      required = true
      wait_only = argv[index]
    } else if argv[index] in ["--timeout", "--interval"] {
      wait_only = argv[index]
      let raw = if index + 1 < argv.len() { argv[index + 1] } else { "" }
      let seconds = raw.parse_int() ?? -1
      if seconds < 0 { return Err(usage(f"{wait_only} requires a number of seconds")) }
      if wait_only == "--timeout" { limit = seconds } else { interval = seconds }
      index += 1
    } else {
      return Err(usage(f"unknown argument {argv[index]}"))
    }
    index += 1
  }
  let repo = parts[0]
  let number = parts[1]
  if waits and since != "" { return Err(usage("--wait and --since do not combine")) }
  if !waits and wait_only != "" { return Err(usage(f"{wait_only} requires --wait")) }
  if entry != null and expected == null { return Err(usage("--entry requires --integrated")) }
  if waits {
    let wanted = Waiting(pr: number, repo:, spec:, required:, limit:, interval:)
    if let head = expected {
      if required or !rx"^[0-9a-f]{40}$".matches(head) { return Err(usage("--integrated needs a full head SHA without --required")) }
      return wait_integration(wanted, QualifiedHead(head), entry)
    }
    return wait_checks(wanted)
  }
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
