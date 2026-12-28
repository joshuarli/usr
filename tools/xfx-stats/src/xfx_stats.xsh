##! Sends the XFX request usage of the local session store to Stats as application events, once per request, and exits.
##! Cron runs it; tools/xfx-stats/README.md describes the setup. Without a configuration file it does nothing.
##!
##! Every event is one deduplicated request row of tools/xfx-telemetry: its purpose is the operation, its status is the
##! outcome, and its returned token counters are work. It never holds prompts, model output, tool text, xd payloads or
##! credentials.

use observe
use stats_producer
use view

# The version of the translation from a request row to an event. Stats keeps the first event it got for a request.
error Failure = Failed

const RELEASE = "1"
const USAGE = """usage: xfx-stats

Sends the XFX request usage rows that Stats does not have yet, and exits.
It does nothing without ~/.config/xfx-stats/stats.json. For the setup, see
tools/xfx-stats/README.md in https://github.com/joshuarli/usr.

Exit status: 0 when nothing is left to send, 1 when the rest waits for the next
run, 2 for a usage or setup error."""
const MAINTAINER = """
Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""
const ANSWER_LIMIT = 5s
# Stats keeps events for 7 days; an entry absent from the store for longer is settled and dropped.
const PRUNE_MS = 8 * 86400000
const TOKEN_FIELDS = ["input_tokens", "prompt_tokens", "output_tokens", "reasoning_tokens", "cache_read_tokens", "cache_write_tokens"]

# What the cursor remembers per settled request: the digest of its canonical request row and when it was settled.
type Settled = {digest: Str, settled_at: Int}
type Cursor = {events: Map[Settled]}
type Pending = {event: stats_producer.Event, key: Str, digest: Str}
type Prepared = {pending: List[Pending], dropped: Map[Int], seen: Set[Str], settled: Map[Settled], wait_code: Str?}
type Captured = {code: Int, out: Str, err: Str, timed_out: Bool}

proc directory(variable: Str, usual: Str) -> Result[Path, Error] {
  let chosen = env.get(variable) ?? ""
  Ok(fp"{if chosen == "" { f"{e"HOME"?}/{usual}" } else { chosen }}/xfx-stats")
}

proc run_captured(target: Str, arguments: List[Str], input: Str, seconds: Int) -> Result[Captured, Error] {
  let resolved = match process.which(target) {
    Ok(found) => found
    Err(_) => { return Err(Failure.Failed(f"cannot run {target}: No such file or directory")) }
  }
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let temp = scratch.host_path()?
  let out = fp"{temp}/stdout"
  let err = fp"{temp}/stderr"
  let command = process.command_argv(resolved, [target] + arguments, stdin: bytes.from_text(input), stdout: out, stderr: err, timeout: seconds * 1s)
  match process.run(command) {
    Ok(status) => {
      let code = if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? }
      Ok(Captured(code: code, out: out.read_text()?, err: err.read_text()?, timed_out: false))
    }
    Err(problem) => {
      if "timed out" in problem.message { return Ok(Captured(code: 0 - 1, out: "", err: "", timed_out: true)) }
      Err(problem)
    }
  }
}

proc documents(home: Path) -> Result[List[observe.Document], Error] {
  match observe.documents(home) {
    Ok(found) => Ok(found)
    Err(problem) => {
      if problem.message.starts_with("no XFX session store") { return Ok([]) }
      Err(problem)
    }
  }
}

proc telemetry_report(root: Str, doc: observe.Document) -> Result[Any, Error] {
  let runner = fp"{root}/tools/xfx-telemetry/run.sh"
  if !(runner.is_file() ?? false) { fail f"missing XFX telemetry runner: {runner.display()}" }
  let payload = json.encode(doc.document)?
  let ran = run_captured("sh", [runner.display(), "--json", "-"], payload, 60)?
  if ran.timed_out { fail "XFX telemetry timed out" }
  if ran.code != 0 {
    let detail = ran.err.trim()
    if detail != "" { fail detail }
    fail f"XFX telemetry exited with status {ran.code}"
  }
  let decoded = match json.decode(ran.out) {
    Ok(value) => value
    Err(_) => { fail "XFX telemetry returned invalid JSON" }
  }
  if view.text_member(decoded, "schema") != "xfx.telemetry/v1" {
    fail "XFX telemetry returned an unexpected report"
  }
  Ok(decoded)
}

pure request_outcome(status: Str) -> Str {
  if status == "completed" { "ok" } else { status }
}

pure request_error(status: Str) -> Str? {
  if status == "completed" { return null }
  f"request.{status}"
}

pure prune(events: Map[Settled], seen: Set[Str], now: Int) -> Map[Settled] {
  var kept: Map[Settled] = {}
  for {key, value} in events {
    if key in seen or value.settled_at > now - PRUNE_MS { kept[key] = value }
  }
  kept
}

proc save_cursor(file: Path, events: Map[Settled]) -> Result[Unit, Error] {
  file.parent().mkdir()?
  file.write_atomic(json.encode(Cursor(events:))? + "\n")?
  Ok(())
}

proc prepare(config: stats_producer.Config, docs: List[observe.Document], root: Str, events: Map[Settled], now: Int) -> Result[Prepared, Error] {
  var pending: List[Pending] = []
  var dropped: Map[Int] = {}
  var requests: Map[Str] = {}
  var seen: Set[Str] = set.empty()
  var settled: Map[Settled] = events
  var wait_code: Str? = null
  for doc in docs {
    let report = telemetry_report(root, doc)?
    let session_micros = observe.time_micros(view.member(view.member(doc.document, "session"), "updated_at"))?
    var noids: Map[Int] = {}
    for raw in view.elements(view.member(report, "requests")) {
      let canonical = json.encode(raw)?
      let digest = hash.sha256(bytes.from_text(canonical)).hex()
      let fields = match raw.require(Map[Any]) {
        Ok(found) => found
        Err(_) => { return Err(Failure.Failed("XFX telemetry returned an invalid request row")) }
      }
      var durable = ""
      let rid_value = fields.get("request_id") ?? null
      if rid_value != null {
        let rid = view.string(rid_value) ?? ""
        if rid == "" { return Err(Failure.Failed("XFX telemetry returned an empty request_id")) }
        match requests.get(rid) {
          Ok(previous) => {
            if previous != digest { return Err(Failure.Failed(f"conflicting duplicate request_id {rid} in XFX usage")) }
            continue
          }
          Err(_) => { requests[rid] = digest }
        }
        durable = f"request:{rid}"
      } else {
        let copies = (noids.get(digest) ?? 0) + 1
        noids[digest] = copies
        durable = f"row:{doc.id}:{digest}:{copies}"
      }
      let key = hash.sha256(bytes.from_text(durable)).hex()
      seen = seen.add(key)
      match settled.get(key) {
        Ok(previous) => {
          if previous.digest != digest { dropped["event_conflict"] = (dropped.get("event_conflict") ?? 0) + 1 }
          continue
        }
        Err(_) => {}
      }
      let purpose = view.string(fields.get("purpose") ?? null) ?? ""
      let status = view.string(fields.get("status") ?? null) ?? ""
      if purpose == "" or status == "" {
        return Err(Failure.Failed("XFX telemetry returned a request row without purpose or status"))
      }
      var at_ms = now
      var time_unknown = true
      if let micros = observe.time_micros(fields.get("timestamp") ?? null)? {
        at_ms = micros / 1000
        time_unknown = false
      } else if let micros = session_micros {
        at_ms = micros / 1000
      }
      var work: Map[Int] = {duration_unknown: 1}
      if time_unknown { work["time_unknown"] = 1 }
      for field in TOKEN_FIELDS {
        if let number = view.integer(fields.get(field) ?? null) {
          work[field] = number
        } else {
          work[field + "_unknown"] = 1
        }
      }
      let described = stats_producer.Operation(
        id: stats_producer.event_id(config, durable),
        ended_ms: at_ms,
        name: "xfx.usage." + purpose,
        outcome: request_outcome(status),
        duration_ms: 0,
        work:,
        release: RELEASE,
        error_code: request_error(status),
      )
      match stats_producer.build(config, described, now) {
        Ok(event) => { pending = pending + [Pending(event:, key:, digest:)] }
        Err(stats_producer.EventError.Refused {code, ..}) => {
          if code == "future_event" {
            wait_code = code
          } else {
            dropped[code] = (dropped.get(code) ?? 0) + 1
            settled[key] = Settled(digest:, settled_at: now)
          }
        }
        Err(failure) => { return Err(failure) }
      }
    }
  }
  Ok(Prepared(pending:, dropped:, seen:, settled:, wait_code:))
}

# Send in order and save the cursor after each settled batch. Two runs at once only send some rows twice.
proc main() -> Result[Int, Error] {
  let config = stats_producer.load(directory("XDG_CONFIG_HOME", ".config")? / "stats.json")?
  return Ok(0) when config == null
  let root = env.get("XFX_STATS_ROOT") ?? ""
  if root == "" { fail "xfx-stats must be started through its launcher" }
  let home = env.get("HOME") ?? ""
  if home == "" { fail "HOME is not set" }
  let state = directory("XDG_STATE_HOME", ".local/state")?
  let sent = state / "stats-sent.json"
  let cursor = if sent.exists()? { json.read(sent)?.require(Cursor)? } else { Cursor(events: {}) }
  let now = time.now()
  let docs = documents(Path(home))?
  let prepared = prepare(config, docs, root, cursor.events, now)?
  var settled = prune(prepared.settled, prepared.seen, now)
  let batches = stats_producer.batches([item.event for item in prepared.pending])?
  let by_id = {item.event.id: item for item in prepared.pending}
  var dropped = prepared.dropped
  var stored = 0
  var known = 0
  var left = prepared.wait_code ?? ""
  var queue = batches
  while !queue.is_empty() and left == "" {
    let batch = queue[0]
    queue = queue[1..]
    match stats_producer.send(config, batch, deadline: ANSWER_LIMIT) {
      stats_producer.Acknowledged(counts) => {
        stored += counts.accepted
        known += counts.duplicate
        for id in batch.ids {
          let item = by_id.get(id)?
          settled[item.key] = Settled(digest: item.digest, settled_at: time.now())
        }
        save_cursor(sent, settled)?
      }
      stats_producer.Conflict(refusal) | stats_producer.Refused(refusal) => {
        if refusal.code == "future_event" {
          left = refusal.code
        } else if refusal.id == null {
          let middle = batch.ids.len() / 2
          for half in [batch.ids[middle..], batch.ids[..middle]] {
            var half_events: List[stats_producer.Event] = []
            for id in half {
              let item = by_id.get(id)?
              half_events += [item.event]
            }
            queue = stats_producer.batches(half_events)? + queue
          }
        } else {
          let item = by_id.get(refusal.id ?? "")?
          dropped[refusal.code] = (dropped.get(refusal.code) ?? 0) + 1
          settled[item.key] = Settled(digest: item.digest, settled_at: time.now())
          save_cursor(sent, settled)?
        }
      }
      stats_producer.RateLimited => { left = "rate_limited" }
      stats_producer.Misconfigured(code) | stats_producer.Uncertain(code) => { left = code }
    }
  }
  if left == "" and (prepared.pending.len() > 0 or !dropped.is_empty()) {
    save_cursor(sent, settled)?
  }
  print f"{stored} stored, {known} already known"
  for {key, value} in dropped { print f"{value} dropped: {key}" }
  return Ok(0) when left == ""
  eprint f"xfx-stats: the rest waits for the next run: {left}"
  Ok(1)
}

if !args.is_empty() {
  if args in [["-h"], ["--help"]] {
    print $USAGE
    print $MAINTAINER
    exit 0
  }
  eprint $USAGE
  exit 2
}
match main() {
  Ok(code) => { exit code }
  Err(failure) => {
    eprint f"xfx-stats: {failure.message}"
    exit 2
  }
}
