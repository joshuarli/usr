##! The command line of the worker commands, their help, and the tool calls of the MCP server.
##!
##! Each command checks its arguments and then runs in this process.

use bridge_access
use commands
use help
use json_record as records
use policy_data as data
use worker_command
use xd_cli

error CliError = Usage | Unknown | Stale

const USAGE = "usage: subagent-bridge COMMAND [ARGS...]"
const COMMANDS = "usage: subagent-bridge {policy|mcp|model-check|start|status|resume|rollback|cancel|steer|reply|handoff|scope-check|claude-agent-guard|inspect|watch|campaign|owner|xd-run|xd-drive}"
const HELP = ["-h", "--help"]

let root = (module.path() ?? p"cli.xsh").parent().parent().parent().parent()

proc current() -> Result[data.Policy, Error] {
  let config = (root / "harnesses.json").read_text()?
  Ok(data.policy_for(data.parse_switches(config)?, data.parse_route_order(config)?))
}

proc show(text: Str) -> Result[Int, Error] {
  io.write_stdout(text)?
  Ok(0)
}

proc perform(command: commands.WorkerCommand, given: Any) -> Result[Int, Error] {
  let decoded = commands.decode(command, given, (fs.cwd() ?? p"").display())?
  show(json.encode(worker_command.perform(decoded)?)? + "\n")
}

pure by_name(states: List[data.SwitchState]) -> Map[Bool] {
  {[f"{state.id}"]: state.on for state in states}
}

# The committed projection is what other tools read, so it must describe the switches and route order in force.
proc policy() -> Result[Int, Error] {
  let text = (root / "tools/policy/policy.generated.json").read_text()?
  let policy = json.decode(text)?.require(Map[Any])?
  let projected = data.parse_switches(json.encode(records.field(policy, "harnesses"))?)?
  let wanted = current()?
  let order = [f"{id}" for id in wanted.routeOrder]
  return Err(CliError.Stale("policy.generated.json does not match harnesses.json; run make generate")) when by_name(projected) != by_name(wanted.switches) or records.field(policy, "routeOrder") != order
  show(json.encode(policy)? + "\n")
}

# Servers started from earlier source pass only the parameters.
proc call_tool() -> Result[Int, Error] {
  bridge_access.require_enabled(root)?
  let message = json.decode(io.stdin_bytes()?.decode_lossy())?.require(Map[Any])?
  let given = if "jsonrpc" in message { records.object(records.field(message, "params")) ?? {} } else { message }
  guard let command = commands.of_tool(records.text(given, "name") ?? "") else { return Err(CliError.Unknown("Unknown tool")) }
  perform(command, records.field(given, "arguments"))
}

proc run_words(words: List[Str]) -> Result[Int, Error] {
  if words[0] == "policy" { return if words.len() == 1 { policy() } else { Err(CliError.Usage("usage: subagent-bridge policy")) } }
  if words[0] == "xd-run" or words[0] == "xd-drive" {
    bridge_access.require_enabled(root)?
    return xd_cli.dispatch(words)
  }
  let command = commands.of_word(words[0])
  if command == null or command.name != "cancel" { bridge_access.require_enabled(root)? }
  return Err(CliError.Usage(COMMANDS)) when command == null
  perform(command, commands.from_words(command, words[1..])?)
}

proc run_command(words: List[Str]) -> Result[Int, Error] {
  bridge_access.require_parent()?
  if words == [] {
    io.write_stderr(USAGE + "\n")?
    return Ok(2)
  }
  return call_tool() when words[0] == "--bridge-dispatch"
  return show((if bridge_access.delegation_enabled(root) { commands.tools(current()?)? } else { "[]" }) + "\n") when words[0] == "--bridge-schemas"
  if words[-1] in HELP {
    let text = if words.len() == 1 { help.reference(current()?) } else { help.of_words(words[..-1], current()?) }
    if text != null { return show(text) }
  }
  run_words(words)
}

match run_command(args) {
  Ok(code) => exit code
  Err(failure) => {
    io.write_stderr(f"subagent-bridge: Error: {failure.message}\n")?
    exit 1
  }
}
