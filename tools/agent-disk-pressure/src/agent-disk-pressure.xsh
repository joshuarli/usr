##! Command line of agent-disk-pressure: argument parsing, help and the exit status.

use agent_disk_pressure

const USAGE = "usage: agent-disk-pressure [-h] [{status,notify,hook}]"
const HELP = """usage: agent-disk-pressure [-h] [{status,notify,hook}]

Request one bounded cleanup pass only below 16 GiB available system disk space.

The hook never deletes anything and never runs Git, df, du, or a subprocess.
Healthy events are silent. Harnesses sharing a state directory share a cooldown.

positional arguments:
  {status,notify,hook}  status: fresh JSON (0 healthy, 1 low, 2 unknown);
                        notify: rate-limited text; hook: JSON event adapter

options:
  -h, --help            show this help message and exit

Examples:
  agent-disk-pressure status
  agent-disk-pressure notify
  agent-disk-pressure hook < event.json

Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""
const COMMANDS = ["status", "notify", "hook"]

error UsageError = Invalid

type Cli = {command: Str?, help: Bool, extra: List[Str]}

# argparse also takes any prefix of --help after the two dashes.
pure is_help(arg: Str) -> Bool {
  arg == "-h" or (arg.starts_with("--h") and "--help".starts_with(arg))
}

pure parse_args(argv: List[Str]) -> Result[Cli, Error] {
  var command: Str? = null
  var extra: List[Str] = []
  var only_positional = false
  for arg in argv {
    if !only_positional and arg == "--" {
      only_positional = true
      continue
    }
    if !only_positional and is_help(arg) { return Ok(Cli(command: null, help: true, extra: [])) }
    if !only_positional and arg.starts_with("-") and arg.byte_len() > 1 {
      extra += [arg]
      continue
    }
    if command == null { command = arg } else { extra += [arg] }
  }
  let named = command ?? ""
  if command != null and !(named in COMMANDS) {
    return Err(UsageError.Invalid(f"argument command: invalid choice: '{named}' (choose from 'status', 'notify', 'hook')"))
  }
  Ok(Cli(command: command, help: false, extra: extra))
}

proc usage_failure(message: Str) -> Int {
  eprint $USAGE
  eprint f"agent-disk-pressure: error: {message}"
  2
}

proc run_cli(argv: List[Str]) -> Result[Int, Error] {
  let cli = match parse_args(argv) {
    Ok(parsed) => parsed
    Err(UsageError.Invalid {message: message}) => { return Ok(usage_failure(message)) }
    Err(failure) => { return Err(failure) }
  }
  if cli.help or (cli.command == null and cli.extra.len() == 0) {
    io.write_stdout(HELP)?
    return Ok(0)
  }
  if cli.extra.len() > 0 { return Ok(usage_failure(f"unrecognized arguments: {cli.extra.join(" ")}")) }
  match cli.command ?? "" {
    "hook" => agent_disk_pressure.run_hook(agent_disk_pressure.Disk)
    "notify" => agent_disk_pressure.run_notify(agent_disk_pressure.Disk)
    else => agent_disk_pressure.run_status(agent_disk_pressure.Disk)
  }
}

match run_cli(args) {
  Ok(code) => { exit code }
  Err(failure) => {
    eprint f"agent-disk-pressure: cannot check or record pressure: {failure.message}"
    exit 2
  }
}
