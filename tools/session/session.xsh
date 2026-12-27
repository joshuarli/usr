##! session-inspect: read one local coding-agent session into a normalized record, or render its handoff draft.

use cost
use handoff
use help
use observe
use readers
use scan
use transcript

## What the command line asks for.
enum Action { Inspect, Handoff }
enum Target { Latest, Exact(Str) }

type Invocation = {command: Action, harness: transcript.Harness, target: Target, home: Str?, directory: Str?, as_json: Bool, output: Str?}

type Search = {harness: transcript.Harness, home: Str?, since: Str, end: Str?, literals: List[Str], filter: Str}

type Spending = {harness: transcript.Harness, home: Str?, since: Str, end: Str?, as_json: Bool}

## The outcome of parsing: text to show, a usage error, or a request to run.
enum Parsed { Show(Str), Usage(Str, Str), Run(Invocation), Scan(Search), Cost(Spending) }

const INSPECT_HARNESSES = "'claude', 'codex', 'pi', 'opencode', 'devin', 'antigravity', 'fx', 'xfx', 'xd'"
const HANDOFF_HARNESSES = "'claude', 'codex', 'pi', 'opencode', 'devin', 'antigravity', 'fx', 'xfx'"
const SESSION_ID = rx"^[A-Za-z0-9][A-Za-z0-9._-]*$"

proc harness_of(name: Str) -> transcript.Harness? {
  match name {
    "claude" => transcript.Claude
    "codex" => transcript.Codex
    "pi" => transcript.Pi
    "opencode" => transcript.Opencode
    "devin" => transcript.Devin
    "antigravity" => transcript.Antigravity
    "fx" => transcript.Fx
    "xfx" => transcript.Xfx
    "xd" => transcript.Xd
    else => null
  }
}

proc usage_of(command: Action) -> Str {
  match command {
    Inspect => help.INSPECT_USAGE
    Handoff => help.HANDOFF_USAGE
  }
}

proc help_of(command: Action) -> Str {
  match command {
    Inspect => help.INSPECT_HELP
    Handoff => help.HANDOFF_HELP
  }
}

proc quoted(value: Str) -> Str { "'" + value + "'" }

## Whether the argument spells the long option, as argparse accepts any unique prefix.
pure abbreviates(word: Str, option: Str) -> Bool {
  word.starts_with("--") and word.byte_len() > 2 and option.starts_with(word)
}

proc parse_command(command: Action, words: List[Str]) -> Parsed {
  var positionals: List[Str] = []
  var home: Str? = null
  var directory: Str? = null
  var as_json = false
  var output: Str? = null
  var literal = false
  var index = 0
  var extras: List[Str] = []
  let specific = if command == Inspect { "--json" } else { "--output" }
  while index < words.len() {
    let word = words[index]
    index += 1
    if literal or !word.starts_with("-") or word == "-" {
      positionals = positionals + [word]
      continue
    }
    if word == "--" {
      literal = true
      continue
    }
    let parts = word.split("=", 1)
    let flag = parts[0]
    let attached: Str? = if parts.len() > 1 and flag.starts_with("--") { parts[1] } else { null }
    if word == "-h" or abbreviates(flag, "--help") {
      return Show(help_of(command))
    }
    let home_flag = abbreviates(flag, "--home")
    let dir_flag = abbreviates(flag, "--dir")
    let output_flag = command == Handoff and abbreviates(flag, "--output")
    if home_flag or dir_flag or output_flag {
      let name = if home_flag { "--home" } else if dir_flag { "--dir" } else { "--output" }
      let value = if let given = attached { given } else {
        if index >= words.len() or (words[index].starts_with("-") and words[index] != "-") {
          return Usage(usage_of(command), f"argument {name}: expected one argument")
        }
        index += 1
        words[index - 1]
      }
      if name == "--home" { home = value } else if name == "--dir" { directory = value } else { output = value }
      continue
    }
    if command == Inspect and abbreviates(flag, "--json") {
      if attached != null { return Usage(usage_of(command), f"argument --json: ignored explicit argument {quoted(attached ?? "")}") }
      as_json = true
      continue
    }
    extras = extras + [word]
  }
  let missing = [name for name in ["agent", "session_id"][0..2] if positionals.len() < (if name == "agent" { 1 } else { 2 })]
  if !missing.is_empty() {
    return Usage(usage_of(command), "the following arguments are required: " + missing.join(separator: ", "))
  }
  let choices = if command == Inspect { INSPECT_HARNESSES } else { HANDOFF_HARNESSES }
  let harness = harness_of(positionals[0])
  if harness == null or (command == Handoff and harness == transcript.Xd) {
    return Usage(usage_of(command), f"argument agent: invalid choice: {quoted(positionals[0])} (choose from {choices})")
  }
  let leftover = extras + positionals[2..positionals.len()]
  if !leftover.is_empty() {
    return Usage(help.USAGE, "unrecognized arguments: " + leftover.join(separator: " "))
  }
  let raw = positionals[1]
  let target: Target = if raw == "latest" {
    Latest
  } else {
    if !SESSION_ID.matches(raw) or ".." in raw {
      return Usage(usage_of(command), f"invalid session ID: {raw}")
    }
    Exact(raw)
  }
  if directory != null {
    match target {
      Exact(_) => return Usage(usage_of(command), "argument --dir is only valid with latest")
      Latest => {}
    }
  }
  Run(Invocation(command: command, harness: harness ?? transcript.Claude, target: target, home: home,
                  directory: directory, as_json: as_json, output: output))
}

type Options = {positionals: List[Str], given: Map[Str], literals: List[Str], as_json: Bool}

enum Words { Settled(Parsed), Given(Options) }

proc window_options(words: List[Str], usage: Str, help_text: Str, valued: List[Str], json_flag: Bool) -> Words {
  var positionals: List[Str] = []
  var given: Map[Str] = {}
  var literals: List[Str] = []
  var as_json = false
  var index = 0
  while index < words.len() {
    let word = words[index]
    index += 1
    if word in ["-h", "--help"] { return Settled(Show(help_text)) }
    if word == "--" {
      positionals += words[index..words.len()]
      break
    }
    if json_flag and word == "--json" {
      if as_json { return Settled(Usage(usage, "argument --json: given twice")) }
      as_json = true
      continue
    }
    let named = [name for name in valued if word == name or word.starts_with(name + "=")]
    if !named.is_empty() {
      let name = named[0]
      var value = ""
      if word == name {
        if index >= words.len() { return Settled(Usage(usage, f"argument {name}: expected one argument")) }
        value = words[index]
        index += 1
      } else {
        value = word.byte_slice(name.byte_len() + 1)
      }
      if name in given { return Settled(Usage(usage, f"argument {name}: given twice")) }
      if name == "--match" { literals += [value] } else { given[name] = value }
      continue
    }
    if word.starts_with("-") { return Settled(Usage(usage, f"unrecognized arguments: {word}")) }
    positionals += [word]
  }
  Given(Options(positionals:, given:, literals:, as_json:))
}

pure named(given: Map[Str], option: Str) -> Str? {
  if option in given { given[option] } else { null }
}

proc parse_scan(words: List[Str]) -> Parsed {
  let options = match window_options(words, help.SCAN_USAGE, help.SCAN_HELP, ["--home", "--since", "--until", "--match"], false) {
    Settled(outcome) => { return outcome }
    Given(found) => found
  }
  let positionals = options.positionals
  if positionals.len() != 2 { return Usage(help.SCAN_USAGE, "expected a store and one FILTER") }
  if "--since" not in options.given { return Usage(help.SCAN_USAGE, "the following arguments are required: --since") }
  guard let harness = harness_of(positionals[0]) else {
    return Usage(help.SCAN_USAGE, f"argument agent: invalid choice: {quoted(positionals[0])} (choose from 'claude', 'codex', 'pi', 'xfx')")
  }
  if harness != transcript.Claude and harness != transcript.Codex and harness != transcript.Pi and harness != transcript.Xfx {
    return Usage(help.SCAN_USAGE, f"argument agent: invalid choice: {quoted(positionals[0])} (choose from 'claude', 'codex', 'pi', 'xfx')")
  }
  Scan(Search(harness:, home: named(options.given, "--home"), since: options.given["--since"], end: named(options.given, "--until"),
              literals: options.literals, filter: positionals[1]))
}

proc parse_cost(words: List[Str]) -> Parsed {
  let options = match window_options(words, help.COST_USAGE, help.COST_HELP, ["--home", "--since", "--until"], true) {
    Settled(outcome) => { return outcome }
    Given(found) => found
  }
  let positionals = options.positionals
  if positionals.len() != 1 { return Usage(help.COST_USAGE, "expected one store") }
  let harness = harness_of(positionals[0])
  if harness == null or (harness != transcript.Claude and harness != transcript.Codex and harness != transcript.Pi and harness != transcript.Xfx) {
    return Usage(help.COST_USAGE, f"argument agent: invalid choice: {quoted(positionals[0])} (choose from 'claude', 'codex', 'pi', 'xfx')")
  }
  if "--since" not in options.given { return Usage(help.COST_USAGE, "the following arguments are required: --since") }
  Cost(Spending(harness: harness ?? transcript.Claude, home: named(options.given, "--home"), since: options.given["--since"],
                end: named(options.given, "--until"), as_json: options.as_json))
}

proc count_read(read: Int, noun: Str = "transcripts") -> Result[Unit, Error] {
  io.write_stderr(f"session-inspect: read {read} {noun}\n")
}

proc search(wanted: Search) -> Result[Unit, Error] {
  let read = scan.scan(scan.Request(harness: wanted.harness, home: home_of(wanted.home)?, since: wanted.since, end: wanted.end,
                                    literals: wanted.literals, filter: wanted.filter))?
  if wanted.harness == transcript.Xfx { count_read(read, "sessions") } else { count_read(read) }
}

proc spending(wanted: Spending) -> Result[Unit, Error] {
  let read = cost.report(cost.Request(harness: wanted.harness, home: home_of(wanted.home)?, since: wanted.since, end: wanted.end,
                                      as_json: wanted.as_json))?
  if wanted.harness == transcript.Xfx { count_read(read, "sessions") } else { count_read(read) }
}

proc parse(words: List[Str]) -> Parsed {
  if words.is_empty() { return Show(help.HELP) }
  var index = 0
  while index < words.len() {
    let word = words[index]
    if word == "-h" or abbreviates(word, "--help") { return Show(help.HELP) }
    if abbreviates(word, "--version") { return Show(help.version_text(unix.isatty(1))) }
    if word.starts_with("-") and word != "-" {
      return Usage(help.USAGE, f"unrecognized arguments: {word}")
    }
    if word == "scan" { return parse_scan(words[index + 1..words.len()]) }
    if word == "cost" { return parse_cost(words[index + 1..words.len()]) }
    let command = match word {
      "inspect" => Inspect
      "handoff" => Handoff
      else => {
        return Usage(help.USAGE, f"argument command: invalid choice: {quoted(word)} (choose from 'inspect', 'handoff', 'scan', 'cost')")
      }
    }
    return parse_command(command, words[index + 1..words.len()])
  }
  Usage(help.USAGE, "the following arguments are required: command")
}

proc home_of(value: Str?) -> Result[Path, Error] {
  if let given = value {
    if given == "~" or given.starts_with("~/") {
      return Ok(fp"{env.get("HOME")?}{given.byte_slice(1)}")
    }
    return Ok(Path(given))
  }
  Ok(Path(env.get("HOME")?))
}

proc session_id(value: Str) -> Result[Str, Error] {
  if !SESSION_ID.matches(value) or ".." in value {
    return Err(transcript.SessionError.Invalid(f"invalid session ID: {value}"))
  }
  Ok(value)
}

proc show(session: transcript.Transcript) -> Result[Unit, Error] {
  let relation = match session.relation {
    transcript.Root => "root"
    transcript.Child => "child"
    transcript.Subagent => "subagent"
    transcript.Compacted => "compaction"
  }
  let lines = [f"harness: {transcript.harness_name(session.harness)}", f"session: {session.id}",
               f"workspace: {session.workspace ?? "unknown"}", f"transcript: {session.transcript}",
               f"events: {session.events.len()}", f"lineage: {relation}",
               "unknowns: " + (if session.unknowns.is_empty() { "none" } else { session.unknowns.join(separator: "; ") })]
  io.write_stdout(lines.join(separator: "\n") + "\n")
}

proc execute(invocation: Invocation) -> Result[Unit, Error] {
  let root = home_of(invocation.home)?
  let identifier = match invocation.target {
    Latest => {
      let directory = if let given = invocation.directory { given } else {
        match fs.cwd() {
          Ok(found) => found.display()
          Err(error) => { return Err(transcript.SessionError.Failed(f"cannot read current directory: {error.message}")) }
        }
      }
      session_id(readers.latest(invocation.harness, root, directory)?)?
    }
    Exact(value) => session_id(value)?
  }
  if invocation.harness == transcript.Xd {
    let task = observe.xd_task(root, identifier)?
    if invocation.as_json { return io.write_stdout(observe.render_xd(task)?) }
    return observe.show_xd(task)
  }
  let session = readers.read(invocation.harness, root, identifier)?
  if invocation.command == Inspect {
    if invocation.as_json { return io.write_stdout(transcript.render(session)? + "\n") }
    return show(session)
  }
  let draft = handoff.render(session)?
  if let output = invocation.output {
    let destination = home_of_output(output)?
    handoff.write_private(destination, draft)?
    return io.write_stdout(destination.display() + "\n")
  }
  io.write_stdout(draft)
}

proc home_of_output(value: Str) -> Result[Path, Error] {
  if value == "~" or value.starts_with("~/") { return Ok(fp"{env.get("HOME")?}{value.byte_slice(1)}") }
  Ok(Path(value))
}

proc settled(outcome: Result[Unit, Error]) -> Int {
  match outcome {
    Ok(_) => 0
    Err(transcript.SessionError.Invalid {message}) => {
      let _ = io.write_stderr(f"session-inspect: {message}\n")
      2
    }
    Err(transcript.SessionError.Failed {message}) => {
      let _ = io.write_stderr(f"session-inspect: {message}\n")
      1
    }
    Err(error) => {
      let _ = io.write_stderr(f"session-inspect: cannot read session state: {error.message}\n")
      1
    }
  }
}

proc dispatch(words: List[Str]) -> Int {
  match parse(words) {
    Show(text) => {
      let _ = io.write_stdout(text)
      0
    }
    Usage(usage, message) => {
      let _ = io.write_stderr(usage + "\nsession-inspect: error: " + message + "\n")
      2
    }
    Run(invocation) => settled(execute(invocation))
    Scan(wanted) => settled(search(wanted))
    Cost(wanted) => settled(spending(wanted))
  }
}

exit dispatch(args)
