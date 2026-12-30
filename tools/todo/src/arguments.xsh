##! Parse the todo interface and preserve its existing usage diagnostics.

## The CLI selected by parsing, including the command-specific switches.
export type Options = {command: Str, filename: Str?, id: Str?, blocker: Str, priority: Str, as_json: Bool, check_only: Bool, json_input: Bool}

## A usage error or a successful request to show help.
export type Invocation = {options: Options, help: Bool, version: Bool, error: Str}

const COMMANDS = ["list", "ready", "tree", "show", "add", "edit", "block", "unblock", "close", "check", "fmt", "version"]

proc describe(command: Str, message: Str, filename: Str?) -> Invocation {
  Invocation(options: Options(command: command, filename: filename, id: null, blocker: "", priority: "", as_json: false, check_only: false, json_input: false),
             help: false, version: false, error: message)
}

proc help(command: Str) -> Invocation {
  Invocation(options: Options(command: command, filename: null, id: null, blocker: "", priority: "", as_json: false, check_only: false, json_input: false),
             help: true, version: false, error: "")
}

proc version_request() -> Invocation {
  Invocation(options: Options(command: "", filename: null, id: null, blocker: "", priority: "", as_json: false, check_only: false, json_input: false),
             help: false, version: true, error: "")
}

## Use Python's spelling for an argument displayed in an error.
export proc repr(value: Str) -> Str {
  let delimiter = if value.find("'") != null and value.find("\"") == null { "\"" } else { "'" }
  let escaped = value.replace("\\", with: "\\\\").replace(delimiter, with: "\\" + delimiter)
  delimiter + escaped.replace("\t", with: "\\t").replace("\r", with: "\\r").replace("\n", with: "\\n") + delimiter
}

proc dash_option(word: Str, negative: Regex) -> Bool {
  word.starts_with("-") and word != "-" and !negative.matches(word)
}

## Parse argv without reading stdin or consulting the filesystem.
export proc parse(words: List[Str]) -> Result[Invocation, Error] {
  if words.is_empty() { return Ok(help("")) }
  let negative = regex.compile("^-(?:[0-9]+(?:\\.[0-9]+)?|\\.[0-9]+)$")?
  var command = ""
  var filename: Str? = null
  var priority = ""
  var as_json = false
  var check_only = false
  var json_input = false
  var extras: List[Str] = []
  var positionals: List[Str] = []
  var literal = false
  var index = 0
  while index < words.len() {
    let word = words[index]
    index = index + 1
    if word == "--" and !literal {
      literal = true
      continue
    }
    if !literal and dash_option(word, negative) {
      let supported = match command {
        "" => ["--help", "--file", "--version"]
        "list" => ["--help", "--priority", "--json"]
        "fmt" => ["--help", "--check"]
        "ready" | "tree" | "show" | "add" | "edit" | "close" | "check" => ["--help", "--json"]
        else => ["--help"]
      }
      let parts = word.split("=")
      let flag = if parts[0] == "-h" { "--help" } else { parts[0] }
      let matches = [candidate for candidate in supported if flag.starts_with("--") and candidate.starts_with(flag)]
      if matches.is_empty() {
        extras = extras + [word]
        continue
      }
      let selected = matches[0]
      let takes_value = selected in ["--file", "--priority"] or (selected == "--json" and command in ["add", "edit", "close"])
      let explicit: Str? = if parts.len() > 1 { word.byte_slice(parts[0].byte_len() + 1) } else { null }
      if !takes_value {
        if let value = explicit {
          let spelling = if selected == "--help" { "-h/--help" } else { selected }
          return Ok(describe(command, f"argument {spelling}: ignored explicit argument {repr(value)}", filename))
        }
        if selected == "--help" { return Ok(help(command)) }
        if selected == "--version" { return Ok(version_request()) }
        if selected == "--json" { as_json = true }
        if selected == "--check" { check_only = true }
        continue
      }
      let value = if let given = explicit { given } else {
        if index == words.len() or dash_option(words[index], negative) {
          return Ok(describe(command, f"argument {selected}: expected one argument", filename))
        }
        index = index + 1
        words[index - 1]
      }
      if selected == "--file" { filename = value }
      if selected == "--priority" { priority = value }
      if selected == "--json" {
        if value != "-" {
          return Ok(describe(command, f"argument --json: invalid choice: {repr(value)} (choose from '-')", filename))
        }
        json_input = true
      }
      continue
    }
    if command == "" {
      if !(word in COMMANDS) {
        let choices = [repr(name) for name in COMMANDS].join(separator: ", ")
        return Ok(describe("", f"argument COMMAND: invalid choice: {repr(word)} (choose from {choices})", filename))
      }
      command = word
      literal = false
    } else {
      positionals = positionals + [word]
    }
  }
  let required = match command {
    "" => ["COMMAND"]
    "show" | "close" | "edit" => ["ID"]
    "block" | "unblock" => ["ID", "BLOCKER"]
    else => []
  }
  let missing = if command == "" { required } else {
    [required[i] for i in range(0, required.len()) if i >= positionals.len()]
  }
  let necessities = if command in ["add", "edit"] and !json_input { missing + ["--json"] } else { missing }
  if !necessities.is_empty() {
    return Ok(describe(command, "the following arguments are required: " + necessities.join(separator: ", "), filename))
  }
  let capacity = if command == "tree" { 1 } else { required.len() }
  let unmatched = extras + [positionals[i] for i in range(0, positionals.len()) if i >= capacity]
  if !unmatched.is_empty() {
    return Ok(describe("", "unrecognized arguments: " + unmatched.join(separator: " "), filename))
  }
  let id: Str? = if positionals.is_empty() { null } else { positionals[0] }
  let blocker = positionals.get(1) ?? ""
  Ok(Invocation(options: Options(command: command, filename: filename, id: id, blocker: blocker, priority: priority, as_json: as_json,
                                 check_only: check_only, json_input: json_input), help: false, version: false, error: ""))
}

## Read the complete help or the synopsis for a usage error.
export proc reference(directory: Path, command: Str) -> Result[Str, Error] {
  let documents = json.read(fp"{directory}/help.json")?.require(Map[Str])?
  documents.get(command)
}
