##! Follows one worker session until it ends, stalls or needs its parent.

use bridge_access
use durable_sessions
use json_record as records
use process_table
use session_location
use session_record
use session_settle
use session_snapshot as snapshots
use worker_resources

type Request = {root: Str, id: Str, idle_minutes: Int, state_only: Bool}
type Glance = {state: Str, attention: Str, look: snapshots.Look?, reason: Str?}

const USAGE = "usage: subagent-bridge watch [--state] ROOT SESSION_ID [IDLE_MINUTES]\nexit codes: 0 finished, 2 stalled, 3 exited without a terminal result, 4 uninspectable, 5 pending question, 6 resource warning while the worker runs"
const STALLED = 2
const GONE = 3
const UNINSPECTABLE = 4
const QUESTION = 5
const RESOURCE_WARNING = 6
const DEFAULT_IDLE_MINUTES = 45
const LONGEST_IDLE_MINUTES = 100000000
const POLL = 15s
const LONGEST_POLL = 60s
const RESOURCE_POLL = 2s
const TEXT_LIMIT = 2000
const DIGITS = rx"^\d+$"

pure request_of(argv: List[Str]) -> Request? {
  let state_only = argv != [] and argv[0] == "--state"
  let words = if state_only { argv[1..] } else { argv }
  return null when words.len() not in [2, 3] or words[0] == "" or words[1] == "" or (state_only and words.len() == 3)
  let idle = if words.len() == 3 { words[2] } else { f"{DEFAULT_IDLE_MINUTES}" }
  return null when !DIGITS.matches(idle)
  Request(root: words[0], id: words[1], idle_minutes: idle.parse_int() ?? LONGEST_IDLE_MINUTES, state_only:)
}

proc glance(directory: Path, id: Str) -> Result[Glance, Error] {
  match snapshots.load(directory, id) {
    snapshots.Damaged(unread) => Ok(Glance(state: "unknown", attention: "unknown", look: null, reason: unread.reason))
    snapshots.Readable(session) => {
      let observation = snapshots.observe(session, snapshots.context(directory, process_table.rows()))
      session_settle.release_ended(session, observation.state, directory)
      let look = snapshots.judge(session, observation, .Reason)?
      Ok(Glance(state: look.state, attention: look.attention, look:, reason: look.reason))
    }
  }
}

proc uninspectable(request: Request, reason: Str) -> Int {
  if request.state_only {
    print "unknown"
    return 0
  }
  print f"{request.id}: {reason}; inspect worker_status"
  UNINSPECTABLE
}

pure first_text(evidence: Str, fallback: Str) -> Str {
  if evidence == "" { fallback } else { evidence }
}

# Waits for the next look at the session, or returns early with a resource warning.
proc pause(pid: Int?, delay: Duration) -> Result[Str, Error] {
  var left = delay
  while left > 0ms {
    let news = if pid == null { "" } else { worker_resources.news(pid) }
    return Ok(news) when news != ""
    let step = if left < RESOURCE_POLL { left } else { RESOURCE_POLL }
    time.sleep(step)?
    left = left - step
  }
  Ok("")
}

proc follow(request: Request) -> Result[Int, Error] {
  if durable_sessions.is_id(request.id) { return follow_durable(request) }
  return uninspectable(request, "not a worker session ID") when !session_record.is_session_id(request.id)
  let location = session_location.resolve(request.root, request.id) ?? { |failure| return uninspectable(request, failure.message) }
  var delay = POLL
  var last_activity = ""
  var last_tool = ""
  while true {
    let seen = glance(location.state_directory, request.id)?
    if request.state_only {
      print f"{seen.state}"
      return 0
    }
    let look = seen.look
    if look == null { return uninspectable(request, seen.reason ?? seen.state) }
    let observation = look.observation
    if observation.questions != [] {
      let question = observation.questions[0]
      print f"pending question {question.id} ({question.reason}): {snapshots.question_text(question)}"
      print f"answer: subagent-bridge reply {json.encode(location.worktree)?} {request.id} {question.id} REPLY_FILE"
      return QUESTION
    }
    let error = snapshots.shown(observation.error)
    if seen.attention in ["unknown", "needs_attention"] {
      return uninspectable(request, seen.reason ?? first_text(error, seen.state))
    }
    if seen.attention == "finished" {
      let evidence = records.tail(observation.text ?? "", 5000)
      print f"finished: {seen.state}"
      print f"{records.head(first_text(evidence, error), TEXT_LIMIT)}"
      return 0
    }
    if seen.attention == "gone" {
      print f"exited without terminal result (pid {observation.pid ?? 0}); last event: {observation.last_event}"
      return GONE
    }
    let quiet_seconds = if observation.last_activity == null { -1 } else { (time.now() - (observation.last_activity ?? 0)) / 1000 }
    let tool = observation.tool
    if quiet_seconds >= request.idle_minutes * 60 {
      if tool == null {
        print f"stalled: no executor output for {quiet_seconds / 60} min; last event: {observation.last_event}"
        return STALLED
      }
      let named = f"{tool.pid}:{tool.command}"
      if named != last_tool { print --flush f"tool running for {tool.running_ms / 60000} min (pid {tool.pid}): {tool.command}" }
      last_tool = named
    }
    let activity = f"{observation.last_activity ?? 0}\n{observation.last_event}"
    delay = if activity != last_activity { POLL } else if delay * 2 > LONGEST_POLL { LONGEST_POLL } else { delay * 2 }
    last_activity = activity
    let news = pause(observation.pid, delay)?
    if news != "" {
      print f"{news}"
      print "The worker is still running. Watch it again after you act on this."
      return RESOURCE_WARNING
    }
  }
  0
}

proc follow_durable(request: Request) -> Result[Int, Error] {
  var delay = POLL
  var last_activity = ""
  while true {
    let seen = match durable_sessions.load(request.root, request.id, !request.state_only) {
      Ok(found) => found,
      Err(failure) => {
        if request.state_only {
          print "unknown"
          return 0
        }
        return uninspectable(request, durable_sessions.rendered(failure))
      },
    }
    if request.state_only {
      print f"{seen.state}"
      return 0
    }
    if let question = seen.question {
      print f"pending question {question.id} ({question.reason}): {snapshots.question_text(question)}"
      print f"answer: xfx subagent action=answer session={seen.id} question={question.id} text=TEXT"
      return QUESTION
    }
    let error = seen.error ?? ""
    if seen.attention in ["unknown", "needs_attention"] {
      return uninspectable(request, seen.reason ?? first_text(error, seen.state))
    }
    if seen.attention == "finished" {
      let evidence = records.tail(seen.text ?? "", 5000)
      print f"finished: {seen.state}"
      print f"{records.head(first_text(evidence, error), TEXT_LIMIT)}"
      return 0
    }
    if seen.attention == "gone" {
      print f"exited without terminal result (pid {seen.pid ?? 0}); last event: {seen.last_event}"
      return GONE
    }
    let quiet_seconds = if seen.last_activity == null { -1 } else { (time.now() - (seen.last_activity ?? 0)) / 1000 }
    if quiet_seconds >= request.idle_minutes * 60 {
      print f"stalled: no executor output for {quiet_seconds / 60} min; last event: {seen.last_event}"
      return STALLED
    }
    let activity = f"{seen.last_activity ?? 0}\n{seen.last_event}"
    delay = if activity != last_activity { POLL } else if delay * 2 > LONGEST_POLL { LONGEST_POLL } else { delay * 2 }
    last_activity = activity
    time.sleep(delay)?
  }
  0
}

proc run_command(argv: List[Str]) -> Result[Int, Error] {
  bridge_access.require_parent()?
  let request = request_of(argv)
  if request == null {
    eprint $USAGE
    return Ok(2)
  }
  for signal in ["INT", "TERM"] { process.set_signal_action(signal, "default")? }
  snapshots.yield_to_workers()
  follow(request)
}

match run_command(args) {
  Ok(code) => exit code
  Err(failure) => {
    io.write_stderr(f"subagent-bridge: Error: {failure.message}\n")?
    exit 1
  }
}
