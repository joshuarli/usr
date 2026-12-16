##! Native mdtool option and command contract.

## A malformed invocation, before repository access.
export error UsageError = Invalid(message: Str)

## Parsed options consumed by the audit adapters.
export type Options = {
  command: Str, paths: List[Str], root: Str?, untracked: Bool, since: Str?,
  json_lines: Bool, verbose: Bool, quiet: Bool, ignore: List[Str], labels: List[Str],
  code: Bool, max_lines: Int?, help: Bool, version: Bool,
}

type AuditCommand = {name: Str, synopsis: Str, description: Str}
const AUDITS: List[AuditCommand] = [
  {name: "links", synopsis: "[OPTIONS] [PATH ...]", description: "Check local links."},
  {name: "anchors", synopsis: "PATH [PATH ...]", description: "Inspect anchors in the given paths."},
  {name: "refs", synopsis: "[OPTIONS] [PATH ...]", description: "Check references."},
  {name: "consumers", synopsis: "[OPTIONS] [PATH ...]", description: "Find consumers of documents."},
  {name: "pointers", synopsis: "[OPTIONS] [PATH ...]", description: "Check document pointers."},
  {name: "dups", synopsis: "[OPTIONS] [PATH ...]", description: "Find duplicate content."},
  {name: "router", synopsis: "[OPTIONS] [PATH ...]", description: "Check agent instruction routers."},
  {name: "check", synopsis: "[OPTIONS] [PATH ...]", description: "Run all checks."},
]
const META: List[AuditCommand] = [
  {name: "commands", synopsis: "", description: "Print check names; no options."},
  {name: "selftest", synopsis: "", description: "Run embedded tests; no options."},
  {name: "version", synopsis: "", description: "Print the name and version; on a terminal also the maintainer footer; no options."},
]

## Stable audit-only order consumed by the installed skills picker.
export pure commands() -> List[Str] { [item.name for item in AUDITS] }

## Render command descriptions from the same inventory accepted by the parser.
export pure command_help() -> Str {
  [f"  mdtool {item.name}" + (if item.synopsis == "" { "" } else { " " + item.synopsis }) + f"\n    {item.description}" for item in AUDITS + META].join("\n")
}

const VALUE_FLAGS = ["--root", "--since", "--ignore", "--label", "--max-lines"]
const IGNORE_CODE = rx"^(?:L00[1-9]|R00[1-6]|C00[1-3]|P00[1-4]|D001|T00[0-5]|IO01)$"
const INTEGER = rx"^[+-]?[0-9]+$"

pure limit(raw: Str) -> Result[Int, Error] {
  if !INTEGER.matches(raw) { return Err(UsageError.Invalid(f"argument --max-lines: invalid int value: '{raw}'")) }
  let digits = if raw.starts_with("+") or raw.starts_with("-") { raw.byte_slice(1) } else { raw }
  let d = rx"^0+".replace(digits, with: "")
  let normalized = if d == "" { "0" } else { d }
  let n = json.decode(normalized) ?? { |_error| return Err(UsageError.Invalid("--max-lines is out of range")) }
  let count = n.require(Int) ?? { |_error| return Err(UsageError.Invalid("--max-lines is out of range")) }
  Ok(if raw.starts_with("-") { -count } else { count })
}

## Parse flags once, before command dispatch. Flag order is unrestricted until --.
export pure parse(words: List[Str]) -> Result[Options, Error] {
  var options = Options(command: "", paths: [], root: null, untracked: false, since: null,
                       json_lines: false, verbose: false, quiet: false, ignore: [], labels: [],
                       code: false, max_lines: null, help: false, version: false)
  let known = [item.name for item in AUDITS + META]
  var positional = false
  var i = 0
  while i < words.len() {
    let word = words[i]
    i += 1
    if !positional and word == "--" {
      positional = true
      continue
    }
    if !positional and word.starts_with("-") and word != "-" {
      let parts = word.split("=")
      let option = parts[0]
      if option in VALUE_FLAGS {
        let value = if parts.len() > 1 { parts[1..].join("=") } else {
          if i == words.len() or words[i] == "--" or (words[i].starts_with("-") and !INTEGER.matches(words[i])) {
            return Err(UsageError.Invalid(f"argument {option}: expected one argument"))
          }
          let value = words[i]
          i += 1
          value
        }
        if option == "--root" { options.root = value } else if option == "--since" { options.since = value } else if option == "--ignore" { options.ignore += [value] } else if option == "--label" { options.labels += [value] } else { options.max_lines = limit(value)? }
      } else {
        if word in ["-h", "--help"] { options.help = true } else if word == "--version" { options.version = true } else if word == "--untracked" { options.untracked = true } else if word == "--json" { options.json_lines = true } else if word == "--verbose" { options.verbose = true } else if word == "--quiet" { options.quiet = true } else if word == "--code" { options.code = true } else { return Err(UsageError.Invalid(f"unrecognized arguments: {word}")) }
      }
    } else if options.command == "" {
      if word not in known {
        return Err(UsageError.Invalid(f"argument command: invalid choice: '{word}'"))
      }
      options.command = word
    } else {
      options.paths += [word]
    }
  }
  if options.command == "" { options.command = "check" }
  if options.help { return Ok(options) }
  let supplied = !options.paths.is_empty() or options.root != null or options.since != null or
    options.untracked or options.json_lines or options.verbose or !options.ignore.is_empty() or
    options.quiet or !options.labels.is_empty() or options.code or options.max_lines != null
  if options.command == "version" and supplied { return Err(UsageError.Invalid("version takes no options")) }
  if options.version { return Ok(options) }
  if options.command in ["selftest", "commands"] and supplied {
    return Err(UsageError.Invalid(f"{options.command} takes no options"))
  }
  if options.command == "anchors" and options.paths.is_empty() {
    return Err(UsageError.Invalid("anchors requires at least one path"))
  }
  if options.command not in ["pointers", "check"] and !options.labels.is_empty() {
    return Err(UsageError.Invalid("--label is only valid for pointers or check"))
  }
  if options.command not in ["dups", "check"] and options.code {
    return Err(UsageError.Invalid("--code is only valid for dups or check"))
  }
  if options.command not in ["router", "check"] and options.max_lines != null {
    return Err(UsageError.Invalid("--max-lines is only valid for router or check"))
  }
  if options.json_lines and options.verbose {
    return Err(UsageError.Invalid("--json and --verbose are mutually exclusive"))
  }
  if options.command == "anchors" and options.verbose {
    return Err(UsageError.Invalid("--verbose is not supported for anchors"))
  }
  if (options.max_lines ?? 150) < 1 {
    return Err(UsageError.Invalid("--max-lines must be positive"))
  }
  if options.command == "anchors" and (options.since != null or options.json_lines or !options.ignore.is_empty()) {
    return Err(UsageError.Invalid("unsupported anchors option"))
  }
  var unknown: Map[Bool] = {}
  for item in options.ignore {
    if !IGNORE_CODE.matches(item) { unknown = unknown.set(item, true) }
  }
  if !unknown.keys().is_empty() {
    let invalid = unknown.keys() |> sort()
    return Err(UsageError.Invalid("unknown ignore code: " + invalid.join(", ")))
  }
  Ok(options)
}
