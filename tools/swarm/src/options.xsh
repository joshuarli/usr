##! The swarm command line: one declaration of each command drives parsing, usage and help.

## An option of a command. `value` names its argument and is empty for a switch.
export type Option = {name: Str, value: Str, help: Str}
type Operand = {name: Str, repeated: Bool, help: Str}
type Subcommand = {name: Str, operands: List[Operand], options: List[Option], summary: Str, example: Str}

## The arguments of one command, after they were checked against its declaration.
export type Words = {command: Str, operands: List[Str], options: Map[Str]}

## What a command line asks for.
export enum Request { Help, CommandHelp(Str), Version, Misuse(Str), Perform(Words) }

## The option of swarm run and of boxes fork for a filesystem that cannot clone files.
export const FULL_COPY = "--full-copy"
const BOXES = Option(name: "--boxes", value: "ENV", help: "an environment that separates its commands from its host, such as a container")
const NATIVE = Option(name: "--native", value: "ENV", help: "instead of --boxes, an environment that may be native. A native one isolates nothing: an agent's commands run as you")
const HOST = Option(name: "--host", value: "HOST", help: "the machine that holds ENV, as for boxes (default: $BOXES_HOST, or this machine)")
const JSON = Option(name: "--json", value: "", help: "print one JSON object")
const RUN_DIR = Operand(name: "DIR", repeated: false, help: "the directory that swarm run printed")

const COMMANDS: List[Subcommand] = [
  Subcommand(
    name: "run", operands: [Operand(name: "TASK_FILE", repeated: true, help: "a text that tells one agent what to do")],
    options: [
      BOXES, NATIVE, HOST,
      Option(name: "--tier", value: "TIER", help: "scout, mechanic, worker or expert: the model that usr's policy gives Claude Code for it"),
      Option(name: "--model", value: "ID", help: "instead of --tier, a model that the policy allows"),
      Option(name: "--effort", value: "EFFORT", help: "with --model, how hard it thinks"),
      Option(name: FULL_COPY, value: "", help: "copy every byte of ENV for each task, as boxes needs where the filesystem cannot clone files"),
      Option(name: "--wait", value: "SECONDS", help: "how long to try again, for all tasks together, while the machine has no room to start a fork (default: try once)"),
      Option(name: "--out", value: "DIR", help: "a new directory for the records and logs (default: .work/tmp/swarm/ID-ENV)"),
    ],
    summary: "Fork ENV once for each task, and start an agent for each on this machine. The agents' only tools act inside the forks. Returns when all are started. ENV's workspace must be a Git repository without uncommitted changes.",
    example: "swarm run --boxes xsh --host threadripper --tier worker parser.md lexer.md",
  ),
  Subcommand(
    name: "status", operands: [RUN_DIR], options: [JSON],
    summary: "Show each agent's state, and its branch, commits and changed files. Runs Git inside each environment and changes nothing.",
    example: "swarm status .work/tmp/swarm/1766250000-xsh --json",
  ),
  Subcommand(
    name: "wait", operands: [RUN_DIR],
    options: [Option(name: "--timeout", value: "SECONDS", help: "how long to wait for all of them (default: no limit)"), JSON],
    summary: "Wait until every agent has ended, then do as status does. Exits 1 unless all succeeded, and 124 when the time is up.",
    example: "swarm wait .work/tmp/swarm/1766250000-xsh --timeout 3600",
  ),
  Subcommand(
    name: "fetch", operands: [RUN_DIR, Operand(name: "ENV", repeated: false, help: "a fork that swarm status lists")],
    options: [Option(name: "--into", value: "REPOSITORY", help: "a repository of this machine that has the commit ENV was forked at")],
    summary: "Bring a fork's branch into a repository as a branch of the same name. The commits are checked in a repository of their own first. Checks nothing out.",
    example: "swarm fetch .work/tmp/swarm/1766250000-xsh xsh-1 --into ~/repos/xsh",
  ),
  Subcommand(
    name: "serve", operands: [],
    options: [BOXES, NATIVE, HOST, Option(name: "--program", value: "PATH", help: "the boxes to use (default: the one on PATH, or ~/repos/iac/bin/boxes)")],
    summary: "Serve the tools that act in ENV over MCP on standard input and output. swarm run starts this for each agent.",
    example: "swarm serve --boxes xsh-1 --host threadripper",
  ),
]

## Who maintains swarm, and where its problems belong.
export const FOOTER = """Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""

pure padded(text: Str) -> Str {
  var out = text
  while out.count_chars() < 22 { out += " " }
  out
}

pure spelled(option: Option) -> Str {
  if option.value == "" { option.name } else { f"{option.name} {option.value}" }
}

pure lines_of(command: Subcommand) -> List[Str] {
  let operands = [if operand.repeated { f"{operand.name}..." } else { operand.name } for operand in command.operands]
  let usage = ["  swarm", command.name] + [f"[{spelled(option)}]" for option in command.options] + operands
  [usage.join(" "), f"    {command.summary}"] + [f"      {padded(operand.name)} {operand.help}" for operand in command.operands] +
    [f"      {padded(spelled(option))} {option.help}" for option in command.options] + [f"      Example: {command.example}"]
}

## The complete help text.
export pure reference() -> Str {
  var lines = ["usage: swarm COMMAND [OPTIONS]", "", "Agents on this machine that work in forks of a boxes environment, and can touch nothing else.", "",
    "  -h, --help  print this reference, or one command's help after its name", "  --version   print the version", "", "Commands:"]
  for command in COMMANDS { lines += lines_of(command) }
  lines += ["", "Nothing is ever removed. When you have what you need, remove a fork with boxes rm ENV.",
    "Exit status: 0 success, 1 failure, 2 usage error, 124 when wait ran out of time.", "", FOOTER]
  lines.join("\n")
}

## Help for one command.
export pure command_help(name: Str) -> Str {
  var lines = ["usage:"]
  for command in COMMANDS { if command.name == name { lines += lines_of(command) } }
  (lines + ["", "See 'swarm -h' for every command."]).join("\n")
}

pure misuse(problem: Str) -> Request {
  Misuse(f"{problem}. See 'swarm -h'.")
}

pure parse_command(command: Subcommand, words: List[Str]) -> Request {
  var operands: List[Str] = []
  var options: Map[Str] = {}
  var i = 0
  var ended = false
  while i < words.len() {
    let word = words[i]
    i += 1
    if word == "--" and !ended {
      ended = true
      continue
    }
    if ended or !word.starts_with("-") {
      operands += [word]
      continue
    }
    let name = word.split("=")[0]
    let declared = [option for option in command.options if option.name == name]
    if declared.is_empty() { return misuse(f"{command.name}: unknown option {name}") }
    if name in options { return misuse(f"{command.name}: {name} is given twice") }
    if declared[0].value == "" {
      if name != word { return misuse(f"{command.name}: {name} takes no value") }
      options[name] = ""
      continue
    }
    if name != word {
      options[name] = word.byte_slice(name.byte_len() + 1)
    } else if i < words.len() {
      options[name] = words[i]
      i += 1
    }
    if (options.get(name) ?? "") == "" { return misuse(f"{command.name}: {name} needs {declared[0].value}") }
  }
  let repeated = command.operands |> any { .repeated }
  if operands.len() < command.operands.len() { return misuse(f"{command.name}: missing {command.operands[operands.len()].name}") }
  if operands.len() > command.operands.len() and !repeated { return misuse(f"{command.name}: unexpected argument {operands[command.operands.len()]}") }
  Perform(Words(command: command.name, operands:, options:))
}

pure given(words: Words, names: List[Str]) -> Int {
  [name for name in names if name in words.options].len()
}

# The rules that concern more than one option.
pure checked(words: Words) -> Request {
  if words.command in ["run", "serve"] and given(words, ["--boxes", "--native"]) != 1 { return misuse(f"{words.command}: needs either --boxes ENV or --native ENV") }
  if words.command == "run" and given(words, ["--tier", "--model"]) != 1 { return misuse("run: needs either --tier TIER or --model ID") }
  if "--effort" in words.options and "--model" not in words.options { return misuse("run: --effort needs --model ID") }
  if words.command == "fetch" and "--into" not in words.options { return misuse("fetch: needs --into REPOSITORY") }
  for name in ["--timeout", "--wait"] {
    if name in words.options and (words.options[name].parse_int() ?? 0) < 1 { return misuse(f"{words.command}: {name} needs a number of seconds") }
  }
  Perform(words)
}

## Interpret the arguments after the program name.
export pure parse(words: List[Str]) -> Request {
  if words.is_empty() or words in [["-h"], ["--help"]] { return Help }
  if words == ["--version"] { return Version }
  for command in COMMANDS {
    if command.name != words[0] { continue }
    for word in words[1..] {
      if word == "--" { break }
      if word in ["-h", "--help"] { return CommandHelp(command.name) }
    }
    return match parse_command(command, words[1..]) {
      Perform(sorted) => checked(sorted)
      else => parse_command(command, words[1..])
    }
  }
  misuse(f"unknown command or option {words[0]}")
}

## The example of every command.
export pure examples() -> List[Str] {
  [command.example for command in COMMANDS]
}
