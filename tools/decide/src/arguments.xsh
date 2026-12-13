##! Parse the decide command line and render its reference.

use request
use route
use wire

const COMMANDS = ["doctor", "version", "route", "eval"]
const ROOT_OPTIONS = ["--help", "--model", "--version"]
const ROUTE_OPTIONS = ["--help", "--guide", "--baseline", "--tiers"]
const EVAL_OPTIONS = ["--help", "--live", "--max-calls"]

## One parsed command line: the command, its options, or the usage error to report.
export type Invocation = {command: Str, model: Str, version: Bool, help: Bool, guide: Bool, baseline: Str?, tiers: Str?, live: Bool, max_calls: Int?, path: Str?, error: Str}

proc blank() -> Invocation {
  Invocation(command: "", model: request.MODEL, version: false, help: false, guide: false, baseline: null, tiers: null, live: false, max_calls: null, path: null, error: "")
}

proc failed(found: Invocation, message: Str) -> Invocation {
  Invocation(command: found.command, model: found.model, version: found.version, help: found.help, guide: found.guide, baseline: found.baseline, tiers: found.tiers, live: found.live, max_calls: found.max_calls, path: found.path, error: message)
}

proc expand(word: Str, options: List[Str]) -> Str {
  return word when !word.starts_with("--") or word in options
  let matches = [option for option in options if option.starts_with(word)]
  if matches.len() == 1 { matches[0] } else { word }
}

proc ambiguous(word: Str, options: List[Str]) -> Bool {
  word.starts_with("--") and !(word in options) and [option for option in options if option.starts_with(word)].len() > 1
}

## The usage line of a command; the root usage for an empty name.
export proc usage(command: Str) -> Str {
  match command {
    "doctor" => "usage: decide doctor [-h]"
    "version" => "usage: decide version [-h]"
    "route" => "usage: decide route [-h] [--guide] [--baseline {scout,mechanic,worker,expert}] [--tiers TIERS]"
    "eval" => "usage: decide eval [-h] [--live] [--max-calls MAX_CALLS] path"
    else => "usage: decide [-h] [--model {clef-flash}] [--version] command ..."
  }
}

## Parse the words after the program name into an Invocation, following argparse: unique prefixes of long options, errors worded as it words them.
export proc parse(words: List[Str]) -> Invocation {
  var found = blank()
  var index = 0
  var rest: List[Str] = []
  while index < words.len() {
    let raw = words[index]
    index += 1
    let split = raw.split("=")
    let word = if raw.starts_with("--") { expand(split[0], ROOT_OPTIONS) } else { raw }
    let inline: Str? = if raw.starts_with("--") and split.len() > 1 { raw.byte_slice(split[0].byte_len() + 1) } else { null }
    if found.command != "" {
      rest = rest + [raw]
      continue
    }
    if raw == "-h" or word == "--help" {
      found = Invocation(command: found.command, model: found.model, version: found.version, help: true, guide: false, baseline: null, tiers: null, live: false, max_calls: null, path: null, error: "")
      return found
    }
    if word == "--version" {
      found = Invocation(command: found.command, model: found.model, version: true, help: false, guide: false, baseline: null, tiers: null, live: false, max_calls: null, path: null, error: "")
      continue
    }
    if word == "--model" {
      let value = if inline != null { inline ?? "" } else if index < words.len() { words[index] } else { "" }
      if inline == null and index >= words.len() { return failed(found, "argument --model: expected one argument") }
      if inline == null { index += 1 }
      if value != request.MODEL { return failed(found, f"argument --model: invalid choice: '{value}' (choose from 'clef-flash')") }
      found = Invocation(command: found.command, model: value, version: found.version, help: false, guide: false, baseline: null, tiers: null, live: false, max_calls: null, path: null, error: "")
      continue
    }
    if ambiguous(word, ROOT_OPTIONS) { return failed(found, f"ambiguous option: {raw} could match {[option for option in ROOT_OPTIONS if option.starts_with(word)].join(separator: ", ")}") }
    if raw.starts_with("-") and raw != "-" { return failed(found, f"unrecognized arguments: {raw}") }
    if !(raw in COMMANDS) {
      return failed(found, "argument command: invalid choice: '" + raw + "' (choose from 'doctor', 'version', 'route', 'eval')")
    }
    found = Invocation(command: raw, model: found.model, version: found.version, help: false, guide: false, baseline: null, tiers: null, live: false, max_calls: null, path: null, error: "")
  }
  parse_command(found, rest)
}

proc parse_command(found: Invocation, rest: List[Str]) -> Invocation {
  var current = found
  var extras: List[Str] = []
  var index = 0
  while index < rest.len() {
    let raw = rest[index]
    index += 1
    let split = raw.split("=")
    let options = if current.command == "route" { ROUTE_OPTIONS } else if current.command == "eval" { EVAL_OPTIONS } else { ["--help"] }
    let word = if raw.starts_with("--") { expand(split[0], options) } else { raw }
    let inline: Str? = if raw.starts_with("--") and split.len() > 1 { raw.byte_slice(split[0].byte_len() + 1) } else { null }
    if raw == "-h" or word == "--help" { return Invocation(command: current.command, model: current.model, version: current.version, help: true, guide: false, baseline: null, tiers: null, live: false, max_calls: null, path: null, error: "") }
    if current.command == "route" and word == "--guide" {
      current = Invocation(command: current.command, model: current.model, version: current.version, help: false, guide: true, baseline: current.baseline, tiers: current.tiers, live: false, max_calls: null, path: null, error: "")
    } else if current.command == "route" and (word == "--baseline" or word == "--tiers") {
      let value = if inline != null { inline ?? "" } else if index < rest.len() { rest[index] } else { "" }
      if inline == null and index >= rest.len() { return failed(current, f"argument {word}: expected one argument") }
      if inline == null { index += 1 }
      if word == "--baseline" and !(value in route.ROUTABLE_TIERS) {
        return failed(current, f"argument --baseline: invalid choice: '{value}' (choose from 'scout', 'mechanic', 'worker', 'expert')")
      }
      current = Invocation(command: current.command, model: current.model, version: current.version, help: false, guide: current.guide, baseline: if word == "--baseline" { value } else { current.baseline }, tiers: if word == "--tiers" { value } else { current.tiers }, live: false, max_calls: null, path: null, error: "")
    } else if current.command == "eval" and word == "--live" {
      current = Invocation(command: current.command, model: current.model, version: current.version, help: false, guide: false, baseline: null, tiers: null, live: true, max_calls: current.max_calls, path: current.path, error: "")
    } else if current.command == "eval" and word == "--max-calls" {
      let value = if inline != null { inline ?? "" } else if index < rest.len() { rest[index] } else { "" }
      if inline == null and index >= rest.len() { return failed(current, "argument --max-calls: expected one argument") }
      if inline == null { index += 1 }
      let parsed: Int? = match value.parse_int() {
        Ok(number) => number
        Err(_) => null
      }
      if parsed == null { return failed(current, f"argument --max-calls: invalid int value: '{value}'") }
      current = Invocation(command: current.command, model: current.model, version: current.version, help: false, guide: false, baseline: null, tiers: null, live: current.live, max_calls: parsed, path: current.path, error: "")
    } else if ambiguous(word, options) {
      return failed(current, f"ambiguous option: {raw} could match {[option for option in options if option.starts_with(word)].join(separator: ", ")}")
    } else if current.command == "eval" and current.path == null and !(raw.starts_with("-") and raw != "-") {
      current = Invocation(command: current.command, model: current.model, version: current.version, help: false, guide: false, baseline: null, tiers: null, live: current.live, max_calls: current.max_calls, path: raw, error: "")
    } else {
      extras = extras + [raw]
    }
  }
  if !extras.is_empty() { return failed(current, "unrecognized arguments: " + extras.join(separator: " ")) }
  if current.command == "eval" and current.path == null { return failed(current, "the following arguments are required: path") }
  current
}

## The reference text printed by -h, for a command or the whole tool.
export proc help_text(command: Str, tool_root: Path) -> Str {
  let example = match command {
    "doctor" => "decide doctor"
    "route" => "decide route --guide"
    "eval" => "decide eval cases.jsonl"
    else => "decide version"
  }
  if command != "" {
    let details = match command {
      "doctor" => "check local configuration without a request"
      "version" => "print the name and version; on a terminal also the maintainer footer"
      "route" => "advise on task tier from a structured, evidence-backed JSON brief"
      else => "evaluate supplied labeled JSONL cases"
    }
    let options = match command {
      "route" => "\noptions:\n  -h, --help            show this help message and exit\n  --guide               print an offline calling guide, schema, and example\n  --baseline {scout,mechanic,worker,expert}\n                        deterministic tier to keep on abstention (default: scout for read_only; worker for write)\n  --tiers TIERS         comma-separated eligible tiers excluding god (default derives from brief mode)\n"
      "eval" => "\npositional arguments:\n  path                  JSONL cases file\n\noptions:\n  -h, --help            show this help message and exit\n  --live                make live model requests (refuses without --live)\n  --max-calls MAX_CALLS\n                        live request budget, 1 to 50\n"
      else => "\noptions:\n  -h, --help  show this help message and exit\n"
    }
    return usage(command) + "\n\n" + details + "\n" + options + f"\nExample: {example}\nFull reference: decide -h\n"
  }
  let cards = "Commands:\nusage: decide doctor [-h]\ncheck local configuration without a request\n  help: show this help message and exit\n\nusage: decide version [-h]\nprint the name and version; on a terminal also the maintainer footer\n  help: show this help message and exit\n\n" + usage("route") + "\nadvise on task tier from a structured, evidence-backed JSON brief\n  --guide: print an offline calling guide, schema, and example\n  --baseline: deterministic tier to keep on abstention (default: scout for read_only; worker for write)\n  --tiers: comma-separated eligible tiers excluding god (default derives from brief mode)\n\n" + usage("eval") + "\nevaluate supplied labeled JSONL cases\n  --live: make live model requests (refuses without --live)\n  --max-calls: live request budget, 1 to 50\n  path: JSONL cases file\n\n"
  usage("") + "\n\nAsk a bounded advisory decision question using Cloudflare Workers AI. It does not deploy a Worker. Uses an existing cf auth login session by default, or explicit CLOUDFLARE_API_TOKEN and CLOUDFLARE_ACCOUNT_ID.\n\npositional arguments:\n  command\n    doctor              check local configuration without a request\n    version             print the name and version; on a terminal also the maintainer footer\n    route               advise on task tier from a structured, evidence-backed JSON brief\n    eval                evaluate supplied labeled JSONL cases\n\noptions:\n  -h, --help            show this help message and exit\n  --model {clef-flash}  model to ask (default clef-flash)\n  --version             print the name and version; on a terminal also the maintainer footer\n\n" + cards + "Examples:\n  decide doctor\n  decide version    # or decide --version\n  decide route --guide    # schema, example and when to call\n  decide --model clef-flash < request.json\n  decide eval cases.jsonl\n  decide eval --live --max-calls 5 cases.jsonl\n\n" + f"Full setup (cf login, optional REST credentials, budgets): {tool_root}/tools/decide/README.md\nand {tool_root}/docs/agent-setup.md.\n\n" + wire.FOOTER + "\n"
}

