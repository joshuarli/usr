##! `sync hosts repos`: bring the repositories in Stuff's catalog up to date on every machine usr keeps current.
##! Each host runs repomod from its own cached copy of one Stuff revision, chosen here once per run, so
##! neither the host's Stuff checkout nor its state decides what runs. Repomod owns every repository decision.

use sync_fleet
use sync_registry
use sync_report

## A request this command refuses, or a Stuff revision it cannot resolve.
export error ReposError = Invalid

# What repomod did, or would do, with one repository. An action not listed here makes its report unreadable.
enum Action: Str {
  Kept = "current",
  Updated = "updated",
  Cloned = "cloned",
  Fetched = "fetched",
  Skipped = "skipped",
  Planned = "planned",
  Removed = "removed",
  Untracked = "untracked",
  Broken = "failed",
}

## How one host's run ended, or `Unknown` when this machine has no record of one.
export enum State: Str {
  Current = "current",
  Partial = "partial",
  Preview = "preview",
  Failed = "failed",
  Offline = "offline",
  Unknown = "unknown",
}

type Repository = {repository: Str, action: Action, message: Str, failed: Bool}
type Report = {schema: Int, dry_run: Bool, failed: Bool, repositories: List[Repository]}
type Flags = {names: List[Str], dry_run: Bool, machine: Bool, show_all: Bool}

## One host's result, also the record `sync hosts status` reads back.
export type HostRun = {
  host: Str,
  state: State,
  revision: Str,
  finished: Int,
  detail: Str,
  counts: Map[Int],
  repositories: List[Repository],
}

const USAGE = "usage: sync hosts repos|reconcile|status [HOST...] [--dry-run] [--json] [--show-all]"
const STUFF = "https://github.com/laputa-systems/stuff.git"
const LIMIT = 1200s
const SHOWN: List[Action] = [.Kept, .Updated, .Cloned, .Fetched, .Skipped, .Planned, .Removed, .Untracked, .Broken]
const UNREACHABLE = ["timed out", "Connection refused", "No route to host", "Could not resolve hostname", "Network is unreachable", "Host is down"]
const HOST_SCRIPT = r"""
  export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH:/usr/sbin:/sbin" GIT_TERMINAL_PROMPT=0
  set -eu
  if command -v gh >/dev/null && ! gh auth status --hostname github.com >/dev/null 2>&1; then
    echo "gh auth status failed for github.com: run 'gh auth login' on this host" >&2
    exit 1
  fi
  base="${XDG_CACHE_HOME:-$HOME/.cache}/usr/fleet-stuff"
  tree="$base/$revision"
  if [ ! -d "$tree" ]; then
    mkdir -p "$base"
    stage=$(mktemp -d "$base/.stage-XXXXXX")
    trap 'rm -rf "$stage"' 0
    git init -q "$stage"
    git -C "$stage" fetch -q --depth 1 "$stuff" "$revision"
    git -C "$stage" checkout -q --detach FETCH_HEAD
    mv "$stage" "$tree"
    trap - 0
  fi
  touch "$tree"
  status=0
  sh "$tree/fleet/repomod" sync --keep-archived --json --workers 8 $preview || status=$?
  find "$base" -mindepth 1 -maxdepth 1 ! -name "$revision" -mtime +1 -exec rm -rf {} + || :
  exit "$status"
  """

proc invalid(message: Str) -> Error {
  ReposError.Invalid(message)
}

proc parse(arguments: List[Str]) -> Result[Flags, Error] {
  let names = [item for item in arguments if !item.starts_with("-")]
  let flags = [item for item in arguments if item.starts_with("-") and item != "--all"]
  let known = ["--dry-run", "--json", "--show-all"]
  return Err(invalid(USAGE)) when [item for item in flags if item not in known].len() > 0
  return Err(invalid("hosts: use either --all or host names, not both")) when "--all" in arguments and names.len() > 0
  Ok(Flags(names: names, dry_run: "--dry-run" in flags, machine: "--json" in flags, show_all: "--show-all" in flags))
}

proc stuff_revision() -> Result[Str, Error] {
  let ref = env.get_or("SYNC_STUFF_REF", "refs/heads/main")?
  let ran = run.capture --text --timeout=60s GIT_TERMINAL_PROMPT=0 git ls-remote $STUFF $ref
  let revision = if ran.status.ok { ran.stdout.split("\t")[0].trim() } else { "" }
  return Err(invalid(f"cannot read {ref} of {STUFF}")) when !rx"^[0-9a-f]{40}$".matches(revision)
  Ok(revision)
}

pure script(revision: Str, dry_run: Bool) -> Str {
  f"revision={revision} stuff={STUFF} preview={if dry_run { "--dry-run" } else { "" }}\n{HOST_SCRIPT}"
}

pure report_in(text: Str) -> Report? {
  var found: Report? = null
  for line in text.lines() {
    if line.starts_with("{") {
      let decoded = try { json.decode(line)?.require(Report)? }
      if let Ok(report) = decoded {
        if report.schema == 1 { found = report }
      }
    }
  }
  found
}

pure last_line(text: Str) -> Str {
  let lines = [line.trim() for line in text.lines() if line.trim() != ""]
  if lines.len() == 0 { "" } else { lines[lines.len() - 1] }
}

pure counted(rows: List[Repository]) -> Map[Int] {
  var counts: Map[Int] = {}
  for row in rows { counts = counts.set(f"{row.action}", (counts.get(f"{row.action}") ?? 0) + 1) }
  counts
}

pure state_of(report: Report) -> State {
  if report.failed {
    .Failed
  } else if report.dry_run {
    .Preview
  } else if [row for row in report.repositories if row.action == .Fetched].len() > 0 {
    .Partial
  } else {
    .Current
  }
}

# ssh exits 255 for its own failures and says which only in words.
pure unreachable(code: Int, detail: Str) -> Bool {
  code == 255 and [text for text in UNREACHABLE if text in detail].len() > 0
}

proc visit(root: Path, host: sync_fleet.Host, revision: Str, dry_run: Bool, limit: Duration) -> HostRun {
  let ran = sync_fleet.exec(root, host, script(revision, dry_run), limit)
  let finished = time.now()
  let bare = HostRun(host: host.name, state: .Failed, revision: revision, finished: finished, detail: "", counts: {}, repositories: [])
  match ran {
    Err(failure) => {...bare, detail: failure.message}
    Ok(found) => {
      if let report = report_in(found.stdout) {
        {...bare, state: state_of(report), counts: counted(report.repositories), repositories: report.repositories}
      } else {
        let detail = last_line(found.stderr)
        {...bare, state: if unreachable(found.code, detail) { .Offline } else { .Failed }, detail: if found.code == 0 { "this sync cannot read repomod's report" } else if detail == "" { f"exit {found.code}" } else { detail }}
      }
    }
  }
}

proc records() -> Result[Path, Error] {
  let home = env.path("HOME")?
  Ok(fp"{env.path("XDG_STATE_HOME", fallback: fp"{home}/.local/state")?}/sync/fleet")
}

proc remember(result: HostRun) -> Result[Unit, Error] {
  let directory = records()?
  directory.mkdir(parents: true)?
  let kept = {...result, repositories: attention(result.repositories)}
  fp"{directory}/{result.host}.json".write_atomic(json.encode(kept)? + "\n")?
  Ok()
}

# The repositories a person may want to look at: failures and checkouts that kept local work.
pure attention(rows: List[Repository]) -> List[Repository] {
  [row for row in rows if row.failed or row.action == .Fetched]
}

pure summary(result: HostRun) -> Str {
  return result.detail when result.counts.is_empty()
  var parts: List[Str] = []
  for action in SHOWN {
    let count = result.counts.get(f"{action}") ?? 0
    let label = if action == .Fetched { "kept local work" } else if action == .Planned { "to check" } else { f"{action}" }
    if count > 0 { parts = parts.push(f"{count} {label}") }
  }
  parts.join(separator: " · ")
}

pure tint(state: State) -> Str {
  match state {
    Current => "32"
    Failed | Unknown => "31"
    Partial | Preview | Offline => "33"
  }
}

pure age(finished: Int, now: Int) -> Str {
  let minutes = (now - finished) / 60000
  if minutes < 60 { f"{minutes}m ago" } else if minutes < 2880 { f"{minutes / 60}h ago" } else { f"{minutes / 1440}d ago" }
}

proc render(command: Str, results: List[HostRun], left_alone: List[sync_registry.Excluded], show_all: Bool, now: Int?) -> Result[Unit, Error] {
  let color = sync_report.color_output()?
  print sync_report.paint(f"sync hosts {command}", "1", color)
  var width = 0
  for result in results { if result.host.count_chars() > width { width = result.host.count_chars() } }
  for result in results {
    let ago = if now != null and result.finished > 0 { f"  {age(result.finished, now ?? 0)}" } else { "" }
    print f"  {sync_report.pad(result.host, width)}  {sync_report.paint(sync_report.pad(f"{result.state}", 7), tint(result.state), color)}  {summary(result)}{ago}"
  }
  if left_alone.len() > 0 {
    let names = [f"{item.host} ({item.reason})" for item in left_alone]
    print sync_report.paint(f"  left alone: {names.join(separator: ", ")}", "2", color)
  }
  for result in results {
    let shown = if show_all { result.repositories } else { attention(result.repositories) }
    if shown.len() > 0 {
      print ""
      print sync_report.paint(result.host, "1", color)
      for row in shown { print f"  {row.repository}: {row.message}" }
    }
  }
  Ok()
}

## The exit status of a run: 1 when a host failed or has no result, 3 when the only trouble is a host that is offline, else 0.
export pure status_of(states: List[State]) -> Int {
  if [state for state in states if state == .Failed or state == .Unknown].len() > 0 {
    1
  } else if [state for state in states if state == .Offline].len() > 0 {
    3
  } else {
    0
  }
}

proc finish(command: Str, flags: Flags, results: List[HostRun], machines: List[sync_registry.Machine], now: Int?) -> Result[Int, Error] {
  let left_alone = if flags.names.len() > 0 { [] } else { sync_registry.excluded(machines, .Checkouts) }
  let status = status_of([result.state for result in results])
  if flags.machine {
    print (json.encode({schema: 1, command: command, dry_run: flags.dry_run, ok: status == 0, hosts: results, excluded: left_alone})?)
  } else {
    render(command, results, left_alone, flags.show_all, now)?
  }
  Ok(status)
}

proc repos(root: Path, flags: Flags, limit: Duration) -> Result[Int, Error] {
  let machines = sync_registry.read(root)?
  let hosts = sync_fleet.hosts_of(sync_registry.select(machines, .Checkouts, flags.names)?)?
  let revision = stuff_revision()?
  eprint --flush f"sync hosts repos: {[host.name for host in hosts].join(separator: " ")} (stuff {revision[..7]})"
  let started = time.monotonic()?
  var finished: Map[HostRun] = {}
  for result in hosts.to_queue() |> par-map(jobs: hosts.len()) { |host| visit(root, host, revision, flags.dry_run, limit) } {
    eprint --flush f"{result.host}: {result.state} in {(time.monotonic()? - started) / 1000000000}s"
    if !flags.dry_run { remember(result)? }
    finished = finished.set(result.host, result)
  }
  finish("repos", flags, [finished.get(host.name)? for host in hosts], machines, null)
}

proc status(root: Path, flags: Flags) -> Result[Int, Error] {
  let machines = sync_registry.read(root)?
  let directory = records()?
  var results: List[HostRun] = []
  for machine in sync_registry.select(machines, .Checkouts, flags.names)? {
    let recorded = try { json.decode(fp"{directory}/{machine.name}.json".read_text()?)?.require(HostRun)? }
    results = results.push(match recorded {
      Ok(found) => found
      Err(_) => HostRun(host: machine.name, state: .Unknown, revision: "", finished: 0, detail: "no recorded run from this machine", counts: {}, repositories: [])
    })
  }
  finish("status", flags, results, machines, time.now())
}

# usr itself first, then the checkouts, on the machines each covers. The checkouts do not depend on the
# result of the first step, so a conflict in one host's home does not leave its repositories behind.
proc reconcile(root: Path, flags: Flags, limit: Duration) -> Result[Int, Error] {
  return Err(invalid("hosts reconcile has no JSON output; use 'sh sync hosts repos --json'")) when flags.machine
  let command = if flags.dry_run { "plan" } else { "apply" }
  let applied = sync_fleet.hosts(root, [command] + flags.names + (if flags.show_all { ["--show-all"] } else { [] }))?
  print ""
  let synced = repos(root, flags, limit)?
  Ok(if applied != 0 { applied } else { synced })
}

## The `sync hosts` commands this module runs.
export const COMMANDS = ["repos", "reconcile", "status"]

## Run one of `COMMANDS` with the arguments after it; returns the exit status.
export proc run_command(root: Path, command: Str, arguments: List[Str]) -> Result[Int, Error] {
  run_within(root, command, arguments, LIMIT)
}

## `run_command` with each host limited to `limit`.
export proc run_within(root: Path, command: Str, arguments: List[Str], limit: Duration) -> Result[Int, Error] {
  let flags = parse(arguments)?
  let base = root.resolve() ?? root
  match command {
    "repos" => repos(base, flags, limit)
    "status" => status(base, flags)
    "reconcile" => reconcile(base, flags, limit)
    else => Err(invalid(USAGE))
  }
}
