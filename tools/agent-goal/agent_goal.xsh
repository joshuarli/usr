##! Command line of agent-goal: the usr-native Pi pi-goal mapping for XFX.

use goal_mcp
use goal_store
use io
use json

const USAGE = "usage: agent-goal [-h] {mcp,hook,status,pause,resume,clear}"
const HELP = """usage: agent-goal [-h] {mcp,hook,status,pause,resume,clear}

Provide XFX goal mode without a native goal tool: scoped MCP tools, a Stop hook
that continues an active goal, and owner-side record commands.

positional arguments:
  mcp      serve create_goal, get_goal and update_goal over stdio MCP
  hook     handle one Stop hook event from standard input
  status   print the current goal record, or null
  pause    pause continuation
  resume   resume continuation
  clear    remove the goal record

The goal record is <FX_HOME>/goal.json (FX_HOME defaults to ~/.fx). One record
is kept per profile home; scoped XFX workers keep a private FX_HOME per session.

options:
  -h, --help  show this help message and exit
"""

proc usage_failure(message: Str) -> Int {
  eprint $USAGE
  eprint f"agent-goal: error: {message}"
  2
}

proc hook() -> Result[Int, Error] {
  let raw = io.stdin_read(goal_store.INPUT_LIMIT + 1) ?? bytes.from_text("")
  if raw.len() > goal_store.INPUT_LIMIT { return Ok(0) }
  let decoded = match json.decode(raw.utf8()?) {
    Ok(found) => found,
    Err(_) => { return Ok(0) }
  }
  let event = match decoded.require(Map[Any]) {
    Ok(found) => found,
    Err(_) => { return Ok(0) }
  }
  let event_name = match (event.get("hook_event_name") ?? null).require(Str) {
    Ok(found) => found,
    Err(_) => ""
  }
  if event_name != "" and event_name != "Stop" { return Ok(0) }
  let reason = goal_store.stop_reason(event)?
  if let text = reason {
    let reply: Map[Any] = {decision: "block", reason: text}
    io.write_stdout(json.encode(reply)? + "\n")?
    let _ = io.flush_stdout()
  }
  Ok(0)
}

proc owner_status() -> Result[Int, Error] {
  let current = goal_store.current()?
  if let record = current {
    io.write_stdout(goal_store.rendered(record)?)?
  } else {
    io.write_stdout("null\n")?
  }
  let _ = io.flush_stdout()
  Ok(0)
}

proc owner_set(status: Str) -> Result[Int, Error] {
  let record = goal_store.set_status(status)?
  io.write_stdout(goal_store.rendered(record)?)?
  let _ = io.flush_stdout()
  Ok(0)
}

proc run_cli(argv: List[Str]) -> Result[Int, Error] {
  if argv.len() == 0 {
    eprint $HELP
    return Ok(2)
  }
  let command = argv[0]
  if command == "-h" or command == "--help" {
    io.write_stdout(HELP)?
    let _ = io.flush_stdout()
    return Ok(0)
  }
  let rest = if argv.len() > 1 { argv[1..argv.len()] } else { [] }
  if rest.len() > 0 { return Ok(usage_failure(f"unrecognized arguments: {rest.join(" ")}")) }
  if command == "mcp" { return goal_mcp.serve() }
  if command == "hook" { return hook() }
  if command == "status" { return owner_status() }
  if command == "pause" { return owner_set("paused") }
  if command == "resume" { return owner_set("active") }
  if command == "clear" {
    goal_store.clear()?
    return Ok(0)
  }
  Ok(usage_failure(f"argument command: invalid choice: '{command}' (choose from 'mcp', 'hook', 'status', 'pause', 'resume', 'clear')"))
}

match run_cli(args) {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"agent-goal: {failure.message}"
    exit 1
  }
}
