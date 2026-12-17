##! Run `sync hosts` and map `--all`: visit every policy host in parallel and print the fleet report.

use sync_inventory
use sync_json_text
use sync_report

## A fleet request Python's `sync` refuses, a policy it cannot read, or a host that cannot be run.
export error FleetError = Invalid | Timeout | Spawn

## One machine of the tailnet policy `hosts` map; `local` when its IP is one of this machine's.
export type Host = {name: Str, ip: Str, local: Bool}

## What one host reported: the checkout's key=value pairs, the sync report and its exit status, or the reason it has none.
export type Outcome = {host: Host, repo: Map[Str], sync: List[sync_report.TaskLine]?, error: Str?, sync_exit: Int?}

type Ran = {code: Int, stdout: Str, stderr: Str}
type RepoText = {text: Str, ok: Bool}
type Detail = {name: Str, shown: List[Str]}
type Row = {label: Str, revision: Str, repo: Str, repo_plain: Str, sync: Str}

const COMMANDS = ["pull", "plan", "doctor", "apply"]
const FLEET_OPS = ["apply", "plan", "doctor"]
const USAGE = "usage: sync hosts [pull|plan|doctor|apply] [HOST...] [--all] [--show-all]"
const PREAMBLE = "export PATH=\"$HOME/.local/bin:/opt/homebrew/bin:$PATH\"; cd \"$HOME/usr\" 2>/dev/null || { echo \"repo=missing\"; exit 0; }; "
const REPO_LINES = [
  "",
  "echo \"before=$(git rev-parse --short=7 HEAD)\"",
  "echo \"branch=$(git symbolic-ref --short -q HEAD || echo HEAD)\"",
  "echo \"dirty=$(git status --porcelain | wc -l | tr -d ' ')\"",
  "if ! git fetch -q origin 2>/dev/null; then echo \"fetch=failed\"; exit 0; fi",
  "echo \"behind=$(git rev-list --count HEAD..origin/main)\"",
  "echo \"ahead=$(git rev-list --count origin/main..HEAD)\"",
  ""
]
const PULL_LINES = [
  "",
  "if [ \"$(git symbolic-ref --short -q HEAD)\" = main ] && [ \"$(git rev-list --count origin/main..HEAD)\" = 0 ] && [ \"$(git rev-list --count HEAD..origin/main)\" != 0 ]; then",
  "  if git merge --ff-only -q origin/main >/dev/null 2>&1; then echo \"pull=updated\"; else echo \"pull=blocked\"; fi",
  "fi",
  "echo \"after=$(git rev-parse --short=7 HEAD)\"",
  ""
]

pure repo_script() -> Str {
  REPO_LINES.join(separator: "\n")
}

pure pull_script() -> Str {
  repo_script() + PULL_LINES.join(separator: "\n")
}

const PULL_LIMIT = 120s

pure sync_limit(command: Str) -> Duration {
  if command == "apply" { 1800s } else if command == "pull" { 120s } else { 300s }
}

proc invalid(message: Str) -> Error {
  FleetError.Invalid(message)
}

proc on_path(name: Str) -> Result[Path?, Error] {
  for directory in env.get_or("PATH", "")?.split(":") {
    if directory == "" { continue }
    let candidate = fp"{directory}/{name}"
    return Ok(candidate) when sync_inventory.runnable(candidate)
  }
  Ok(null)
}

proc rstrip(text: Str) -> Str {
  match regex.compile("\\s+$") {
    Ok(pattern) => pattern.replace(text, with: "")
    Err(_) => text
  }
}

proc cut(text: Str, width: Int) -> Str {
  if text.count_chars() > width { text[..width] } else { text }
}

pure field(pairs: Map[Str], key: Str, fallback: Str) -> Str {
  pairs.get(key) ?? fallback
}

pure count_of(pairs: Map[Str], key: Str) -> Int {
  let text = field(pairs, key, "0")
  if text == "" { 0 } else { text.parse_int() ?? 0 }
}

## Map `sync COMMAND --all` onto the fleet arguments, or none when the arguments carry no `--all`; refuse it as Python does.
export proc all_machines(arguments: List[Str], command: Str) -> Result[List[Str]?, Error] {
  return Ok(null) when "--all" not in arguments
  let rest = [item for item in arguments if item != "--all"]
  if command not in FLEET_OPS {
    return Err(invalid(f"{command} --all: --all selects all machines; use 'sh sync hosts apply' to sync every machine"))
  }
  return Err(invalid("--all --json: a fleet run has no JSON output; use 'sh sync plan --json' for this machine")) when "--json" in rest
  let show_all = "--show-all" in rest
  let remaining = [item for item in rest if item != "--show-all"]
  if remaining.len() > 0 {
    return Err(invalid(f"{command} --all: unexpected argument '{remaining[0]}'; use 'sh sync hosts {command} HOST' to select machines"))
  }
  Ok([command] + (if show_all { ["--show-all"] } else { [] }))
}

proc python_str(value: Any) -> Str {
  match value.require(Str) {
    Ok(text) => { return text }
    Err(_) => {}
  }
  match value.require(Bool) {
    Ok(flag) => { return if flag { "True" } else { "False" } }
    Err(_) => {}
  }
  let text = json.encode(value) ?? ""
  if text == "null" { "None" } else { text }
}

proc read_policy(root: Path) -> Result[List[Host], Error] {
  let location = fp"{root}/tailscale/policy.json"
  let raw = match location.read_text() {
    Ok(text) => text
    Err(failure) => {
      let code = failure.errno ?? 0
      return Err(invalid(if code == 2 { f"[Errno 2] No such file or directory: '{location}'" } else { failure.message }))
    }
  }
  let comments = regex.compile("(?m)^\\s*//.*$")?
  let commas = regex.compile(",(\\s*[}\\]])")?
  let text = commas.replace(comments.replace(raw, with: ""), with: "$1")
  if let message = sync_json_text.python_error(text) { return Err(invalid(message)) }
  let found = sync_json_text.tokens(text)?
  var hosts: List[Host] = []
  var mapped = false
  if found[0].kind == "{" {
    for member in sync_json_text.members(found, 0) {
      if member.key == "hosts" and found[member.value].kind == "{" {
        mapped = true
        for entry in sync_json_text.members(found, member.value) {
          let token = found[entry.value]
          let ip = if token.kind == "lit" { python_str(json.decode(token.text) ?? token.text) } else { token.text }
          hosts = hosts.push(Host(name: entry.key, ip: ip, local: false))
        }
      }
    }
  }
  return Err(invalid("tailscale/policy.json has no hosts map; add the usr machines there")) when !mapped or hosts.len() == 0
  Ok(hosts)
}

proc interface_ips() -> Result[Set[Str], Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let directory = scratch.host_path()?
  let out = fp"{directory}/stdout"
  let plan = process.command_argv("sh", ["sh", "-c", "ifconfig -a 2>/dev/null || /sbin/ifconfig -a 2>/dev/null || ip -o addr show"], stdin: p"/dev/null", stdout: out, stderr: p"/dev/null", timeout: 10s)
  let status = match process.run(plan) {
    Ok(found) => found
    Err(_) => { return Ok([].to_set()) }
  }
  return Ok([].to_set()) when !status.exited() and !status.signaled()
  var found: Set[Str] = set.empty()
  for line in out.read_text()?.lines() {
    let words = [word for word in line.trim().split(" ") if word != ""]
    var index = 0
    while index + 1 < words.len() {
      if words[index] == "inet" {
        var address = words[index + 1]
        if address.starts_with("addr:") { address = address[5..] }
        if "/" in address { address = address.split("/")[0] }
        if address != "" { found = found.add(address) }
      }
      index = index + 1
    }
  }
  Ok(found)
}

proc local_ips() -> Result[Set[Str], Error] {
  if let tailscale = on_path("tailscale")? {
    let scratch = fs.tempdir()?
    defer { let _ = scratch.close() }
    let directory = scratch.host_path()?
    let out = fp"{directory}/stdout"
    let plan = process.command_argv(tailscale.display(), ["tailscale", "ip"], stdin: p"/dev/null", stdout: out, stderr: p"/dev/null", timeout: 10s)
    let found = match process.run(plan) {
      Ok(status) => if status.exited() { [line.trim() for line in out.read_text()?.lines() if line.trim() != ""] } else { [] },
      Err(_) => []
    }
    if found.len() > 0 { return Ok(found.to_set()) }
  }
  interface_ips()
}

proc select_hosts(policy: List[Host], mine: Set[Str], only: List[Str]) -> Result[List[Host], Error] {
  let names = [host.name for host in policy]
  let unknown = [name for name in only if name not in names]
  return Err(invalid(f"not in the tailnet policy hosts: {unknown.join(separator: ", ")}")) when unknown.len() > 0
  Ok([Host(name: host.name, ip: host.ip, local: host.ip in mine) for host in policy if only.len() == 0 or host.name in only])
}

proc exec(root: Path, host: Host, script: Str, limit: Duration) -> Result[Ran, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let directory = scratch.host_path()?
  let out = fp"{directory}/stdout"
  let err = fp"{directory}/stderr"
  let plan = if host.local {
    process.command_argv("sh", ["sh", "-c", script], cwd: root, stdin: p"/dev/null", stdout: out, stderr: err, timeout: limit)
  } else {
    let remote = if let found = on_path("ssh")? { found } else {
      return Err(FleetError.Spawn("FileNotFoundError: [Errno 2] No such file or directory: 'ssh'"))
    }
    process.command_argv(remote.display(), ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", host.name, PREAMBLE + script],
                         stdin: p"/dev/null", stdout: out, stderr: err, timeout: limit)
  }
  let status = match process.run(plan) {
    Ok(found) => found
    Err(failure) => { return Err(if failure is ProcessError.Timeout { FleetError.Timeout("timed out") } else { failure }) }
  }
  let code = if status.signaled() {
    0 - status.signal_number()?
  } else if status.exited() {
    status.exit_code()?
  } else {
    return Err(FleetError.Spawn(f"FileNotFoundError: [Errno 2] No such file or directory: '{if host.local { "sh" } else { "ssh" }}'"))
  }
  Ok(Ran(code: code, stdout: out.read_text()?, stderr: err.read_text()?))
}

proc parse_pairs(text: Str) -> Map[Str] {
  let name = match regex.compile("^[a-z]+$") {
    Ok(found) => found
    Err(_) => { return {} }
  }
  var pairs: Map[Str] = {}
  for line in text.lines() {
    if let at = line.find("=") {
      let key = line[..at]
      if name.matches(key) { pairs = pairs.set(key, line[at + 1..].trim()) }
    }
  }
  pairs
}

proc last_json(text: Str) -> List[sync_report.TaskLine]? {
  var lines = text.lines()
  var index = lines.len()
  while index > 0 {
    index -= 1
    let line = lines[index].trim()
    if !line.starts_with("{") { continue }
    let value = match json.decode(line) {
      Ok(found) => found
      Err(_) => { return null }
    }
    let object = match value.require(Map[Any]) {
      Ok(found) => found
      Err(_) => { return null }
    }
    let schema = match object.get("schema") {
      Ok(found) => found.require(Int) ?? 0
      Err(_) => 0
    }
    return null when schema != 1
    var found: List[sync_report.TaskLine] = []
    let tasks = match object.get("tasks") {
      Ok(listed) => listed.require(List[Any]) ?? []
      Err(_) => []
    }
    for item in tasks {
      match item.require(Map[Any]) {
        Ok(task) => {
          let name = match task.get("name") {
            Ok(field_value) => python_str(field_value)
            Err(_) => "None"
          }
          let state = match task.get("state") {
            Ok(field_value) => python_str(field_value)
            Err(_) => "None"
          }
          let detail = match task.get("detail") {
            Ok(field_value) => python_str(field_value)
            Err(_) => ""
          }
          found = found.push(sync_report.TaskLine(name: name, state: state, detail: detail))
        }
        Err(_) => {}
      }
    }
    return found
  }
  null
}

pure repo_text(repo: Map[Str]) -> RepoText {
  return RepoText(text: "no ~/usr", ok: false) when field(repo, "repo", "") == "missing"
  var parts: List[Str] = []
  var ok = true
  if field(repo, "fetch", "") == "failed" {
    parts = parts.push("fetch failed")
    ok = false
  } else if field(repo, "pull", "") == "updated" {
    parts = parts.push(f"updated {field(repo, "before", "None")}→{field(repo, "after", "None")}")
  } else if field(repo, "pull", "") == "blocked" {
    parts = parts.push("pull blocked by local changes")
    ok = false
  } else if field(repo, "branch", "None") != "main" {
    parts = parts.push(f"on {field(repo, "branch", "None")}, not main")
    ok = false
  } else {
    let behind = count_of(repo, "behind")
    let ahead = count_of(repo, "ahead")
    if behind > 0 and ahead > 0 {
      parts = parts.push(f"diverged ({ahead} ahead, {behind} behind)")
      ok = false
    } else if behind > 0 {
      parts = parts.push(f"{behind} behind")
    } else if ahead > 0 {
      parts = parts.push(f"{ahead} unpushed")
    } else {
      parts = parts.push("up to date")
    }
  }
  let dirty = count_of(repo, "dirty")
  if dirty > 0 { parts = parts.push(f"{dirty} local change{if dirty != 1 { "s" } else { "" }}") }
  RepoText(text: parts.join(separator: ", "), ok: ok)
}

pure bare(host: Host, error: Str) -> Outcome {
  Outcome(host: host, repo: {}, sync: null, error: error, sync_exit: null)
}

pure message_of(failure: Error) -> Str {
  failure.message
}

## Visit one host: update or inspect its checkout, then run `sync COMMAND --json` there, and classify what came back.
export proc visit(root: Path, host: Host, command: Str, pull_limit: Duration, run_limit: Duration) -> Outcome {
  let updating = command in ["pull", "apply"]
  let repo = match exec(root, host, if updating { pull_script() } else { repo_script() }, pull_limit) {
    Ok(found) => found
    Err(failure) => { return bare(host, message_of(failure)) }
  }
  return bare(host, "unreachable") when repo.code == 255 and repo.stdout == ""
  return bare(host, f"repository update failed (exit {repo.code})") when command == "apply" and repo.code != 0
  let pairs = parse_pairs(repo.stdout)
  return Outcome(host: host, repo: pairs, sync: null, error: "repository update check produced no output", sync_exit: null) when command == "apply" and pairs.len() == 0
  let held = Outcome(host: host, repo: pairs, sync: null, error: null, sync_exit: null)
  return held when command == "pull" or field(pairs, "repo", "") == "missing"
  return held when command == "apply" and !repo_text(pairs).ok
  let result = match exec(root, host, f"sh sync {command} --json", run_limit) {
    Ok(found) => found
    Err(failure) => {
      if failure is FleetError.Timeout {
        return Outcome(host: host, repo: pairs, sync: null, error: f"sync {command} timed out", sync_exit: null)
      }
      return bare(host, message_of(failure))
    }
  }
  let report = last_json(result.stdout)
  if report == null {
    let text = (if result.stderr != "" { result.stderr } else { result.stdout }).trim()
    let tail = if text == "" { f"exit {result.code}" } else { text.lines()[text.lines().len() - 1] }
    return Outcome(host: host, repo: pairs, sync: null, error: f"sync {command}: {cut(tail, 160)}", sync_exit: result.code)
  }
  var error: Str? = null
  if result.code != 0 and command == "doctor" {
    var detail = ""
    let lines = result.stderr.lines()
    var index = lines.len()
    while index > 0 and detail == "" {
      index -= 1
      detail = lines[index].trim()
    }
    if detail != "" { error = f"sync doctor: {cut(detail, 160)}" }
  }
  Outcome(host: host, repo: pairs, sync: report, error: error, sync_exit: result.code)
}

pure sync_healthy(outcome: Outcome, command: Str) -> Bool {
  let lines = outcome.sync ?? []
  let tally = sync_report.counts(lines, sync_report.states_for(command))
  sync_report.healthy(tally, command) and outcome.sync_exit == 0
}

pure host_ok(outcome: Outcome, command: Str) -> Bool {
  return false when outcome.error != null and outcome.repo.len() == 0
  return false when !repo_text(outcome.repo).ok
  return true when command == "pull"
  return false when outcome.error != null
  return true when outcome.sync == null
  sync_healthy(outcome, command)
}

proc render(command: Str, outcomes: List[Outcome], show_all: Bool) -> Result[Bool, Error] {
  let color = sync_report.color_output()?
  let states = sync_report.states_for(command)
  var rows: List[Row] = []
  var details: List[Detail] = []
  var all_ok = true
  for outcome in outcomes {
    let label = outcome.host.name + (if outcome.host.local { "*" } else { "" })
    let error = outcome.error ?? ""
    if outcome.error != null and outcome.repo.len() == 0 {
      rows = rows.push(Row(label: label, revision: "-", repo: sync_report.paint(error, "31", color), repo_plain: error, sync: ""))
      all_ok = false
      continue
    }
    let revision = if field(outcome.repo, "after", "") != "" { field(outcome.repo, "after", "") } else if field(outcome.repo, "before", "") != "" { field(outcome.repo, "before", "") } else { "-" }
    let repo = repo_text(outcome.repo)
    if !host_ok(outcome, command) { all_ok = false }
    var cell = ""
    if command == "pull" {
      cell = ""
    } else if outcome.error != null {
      cell = sync_report.paint(error, "31", color)
    } else if let lines = outcome.sync {
      let tally = sync_report.counts(lines, states)
      let preview = count_of(outcome.repo, "behind") > 0 and field(outcome.repo, "pull", "") != "updated"
      let mark = if !sync_healthy(outcome, command) {
        sync_report.paint("✗", "31", color)
      } else if preview {
        sync_report.paint("~", "33", color)
      } else {
        sync_report.paint("✓", "32", color)
      }
      cell = f"{mark} {sync_report.summary(tally, color)}" + (if preview { f" (preview of {revision})" } else { "" })
      let shown = sync_report.rows(lines, show_all, color)
      if shown.len() > 0 { details = details.push(Detail(name: outcome.host.name, shown: shown)) }
    } else {
      cell = sync_report.paint("skipped", "33", color)
    }
    rows = rows.push(Row(label: label, revision: revision, repo: if repo.ok { repo.text } else { sync_report.paint(repo.text, "33", color) },
                         repo_plain: repo.text, sync: cell))
  }
  print sync_report.paint(f"sync hosts {command}", "1", color)
  let headers = ["host", "revision", "repo", if command == "pull" { "" } else { "sync" }]
  var host_width = headers[0].count_chars()
  var revision_width = headers[1].count_chars()
  var repo_width = headers[2].count_chars()
  for row in rows {
    if row.label.count_chars() > host_width { host_width = row.label.count_chars() }
    if row.revision.count_chars() > revision_width { revision_width = row.revision.count_chars() }
    if row.repo_plain.count_chars() > repo_width { repo_width = row.repo_plain.count_chars() }
  }
  let widths = [host_width, revision_width, repo_width]
  let head = [sync_report.pad(headers[0], host_width), sync_report.pad(headers[1], revision_width), sync_report.pad(headers[2], repo_width), headers[3]].join(separator: "  ")
  print f"  {sync_report.paint(rstrip(head), "2", color)}"
  for row in rows {
    let plain = [row.label, row.revision, row.repo_plain]
    let painted = [row.label, row.revision, row.repo]
    var cells: List[Str] = []
    var index = 0
    while index < 3 {
      cells = cells.push(painted[index] + sync_report.pad("", widths[index] - plain[index].count_chars()))
      index += 1
    }
    let line = (cells + [row.sync]).join(separator: "  ")
    print f"  {rstrip(line)}"
  }
  if [item for item in outcomes if item.host.local].len() > 0 {
    print sync_report.paint("  * this machine", "2", color)
  }
  for detail in details {
    print ""
    print sync_report.paint(detail.name, "1", color)
    for line in detail.shown {
      print $line
    }
  }
  Ok(all_ok)
}

## Run `sync hosts` for the arguments after `hosts`: visit the selected policy hosts in parallel and print the fleet report; returns the exit status.
export proc hosts(root: Path, arguments: List[Str]) -> Result[Int, Error] {
  hosts_within(root, arguments, PULL_LIMIT, null)
}

## `hosts` with the repository step limited to `pull_limit` and, when given, the sync step to `sync_override`; the limits are Python's otherwise.
export proc hosts_within(root: Path, arguments: List[Str], pull_limit: Duration, sync_override: Duration?) -> Result[Int, Error] {
  let show_all = "--show-all" in arguments
  let kept = [item for item in arguments if item != "--show-all"]
  let every_host = "--all" in kept
  let rest = [item for item in kept if item != "--all"]
  let command = if rest.len() > 0 and rest[0] in COMMANDS { rest[0] } else { "plan" }
  let names = if rest.len() > 0 and rest[0] in COMMANDS { rest[1..] } else { rest }
  return Err(invalid(USAGE)) when [item for item in names if item.starts_with("-")].len() > 0
  return Err(invalid("hosts: use either --all or host names, not both")) when every_host and names.len() > 0
  let policy = read_policy(root.resolve() ?? root)?
  let mine = local_ips()?
  let selected = select_hosts(policy, mine, names)?
  let started = time.monotonic()?
  eprint --flush f"sync hosts {command}: {[host.name for host in selected].join(separator: " ")}"
  let limit = if let given = sync_override { given } else { sync_limit(command) }
  let work = selected.to_queue()
  var finished: Map[Outcome] = {}
  for outcome in work |> par-map(jobs: selected.len()) { |host| visit(root, host, command, pull_limit, limit) } {
    let mark = if host_ok(outcome, command) { "·" } else { "✗" }
    eprint --flush f"{mark} {outcome.host.name} done in {((time.monotonic() ?? started) - started) / 1000000000}s"
    finished = finished.set(outcome.host.name, outcome)
  }
  var ordered: List[Outcome] = []
  for host in selected {
    let outcome = match finished.get(host.name) {
      Ok(found) => found
      Err(_) => { return Err(invalid(f"no fleet result for {host.name}")) }
    }
    ordered = ordered.push(outcome)
  }
  let ok = render(command, ordered, show_all)?
  Ok(if ok { 0 } else { 1 })
}
