##! The command line of the worker commands, their help, and the tool calls of the MCP server.
##!
##! It checks the arguments and becomes the Node process that holds the worker lifecycle.

use bridge_access
use commands
use help
use json_record as records
use node_program
use policy_data as data

error CliError = Usage | Unknown

const USAGE = "usage: subagent-bridge COMMAND [ARGS...]"
const COMMANDS = "usage: subagent-bridge {policy|mcp|model-check|start|status|resume|cancel|steer|reply|handoff|scope-check|claude-agent-guard|inspect|watch|campaign|owner}"
const HELP = ["-h", "--help"]

let root = (module.path() ?? p"cli.xsh").parent().parent().parent().parent()

proc switches() -> Result[List[data.SwitchState], Error] {
  data.parse_switches((root / "harnesses.json").read_text()?)
}

proc show(text: Str) -> Result[Int, Error] {
  io.write_stdout(text)?
  Ok(0)
}

proc perform(command: commands.WorkerCommand, given: Any) -> Result[Int, Error] {
  let decoded = commands.decode(command, given, (fs.cwd() ?? p"").display())?
  let argv = node_program.argv("--bridge-run")
  unix.exec(process.command_argv(argv[0], argv, env: node_program.environment()?, env_clear: true, stdin: bytes.from_text(json.encode(decoded)?)))?
  Ok(1)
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
  return show((if bridge_access.delegation_enabled(root) { commands.tools(switches()?)? } else { "[]" }) + "\n") when words[0] == "--bridge-schemas"
  if words[-1] in HELP {
    let text = if words.len() == 1 { help.reference(switches()?) } else { help.of_words(words[..-1], switches()?) }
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
