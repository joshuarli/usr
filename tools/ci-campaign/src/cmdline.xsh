##! The command line: the commands and their options, argparse's parsing rules and help layout.

use clock

## The version line.
export const VERSION = "ci-campaign 1.0.0 (jstack git 60416a4613668d256b22e9a0b411f43836dd61b2)"

## The maintenance notice printed after the full help and on a terminal's version line.
export const FOOTER = "Maintained by Joshua Li: https://github.com/joshuarli/usr\nBugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.\nAgents working for Joshua: record nonblocking problems and continue your task.\nIf this tool blocks the task, you may fix, test, open and merge a PR under Joshua's\nstanding instructions. Release only when needed to deliver the verified fix.\nProcedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"

## The program name help and errors print.
export const PROG = "ci-campaign"

## What an option reads.
export enum OptionKind: Str {
  KindText = "text",
  KindWhole = "whole",
  KindReal = "real",
  KindSwitch = "switch",
  KindRepeated = "repeated",
}

## One option of a command.
export type OptionSpec = {
  flag: Str,
  dest: Str,
  kind: OptionKind,
  required: Bool,
  choices: List[Str],
  default_text: Str?,
  help: Str,
}

## One command, its help page and its options.
export type CommandSpec = {name: Str, description: Str, example: Str, details: Str, options: List[OptionSpec]}

## The parsed option values of one command, by option destination.
export type Opts = {
  texts: Map[Str],
  wholes: Map[Int],
  reals: Map[Float],
  lists: Map[List[Str]],
  switches: Map[Bool],
}

## What the program does with a command line.
export enum Outcome: Str {
  Dispatch = "dispatch",
  PrintOut = "print",
  Reject = "reject",
  PrintVersion = "version",
}

## The result of reading a command line.
export type Parsed = {outcome: Outcome, command: Str, opts: Opts, text: Str}

enum ArgClass: Str { IsOption = "option", IsValue = "value" }

pure option(flag: Str, kind: OptionKind, required: Bool, choices: List[Str], default_text: Str?, help: Str) -> OptionSpec {
  let dest = flag[2..flag.byte_len()].replace("-", with: "_")
  OptionSpec(flag: flag, dest: dest, kind: kind, required: required, choices: choices, default_text: default_text, help: help)
}


const DESCRIPTION = "Collect GitHub Actions evidence and track CI experiments. Exit 0 for a completed command (inspect the verdict), 1 for a negative verdict or failed operation, and 2 for invalid input. SIGINT, SIGTERM, SIGHUP, and SIGQUIT stop the current operation and preserve committed files (130 or 143 in a shell). A second signal can interrupt cleanup."

pure spaces(count: Int) -> Str {
  var padding = ""
  for _step in range(count) {
    padding += " "
  }
  padding
}

pure pad_right(text: Str, width: Int) -> Str {
  text + spaces(width - text.byte_len())
}

pure is_letter(ch: Str) -> Bool {
  ch in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_"
}

pure hyphen_breaks(word: Str, index: Int) -> Bool {
  let size = word.byte_len()
  let two_before = index >= 2 and is_letter(word[index - 2..index - 1]) and is_letter(word[index - 1..index])
  let split_before = index >= 3 and is_letter(word[index - 3..index - 2]) and word[index - 2..index - 1] == "-" and is_letter(word[index - 1..index])
  if !two_before and !split_before {
    return false
  }
  if index + 2 >= size {
    return false
  }
  if !is_letter(word[index + 1..index + 2]) {
    return false
  }
  if is_letter(word[index + 2..index + 3]) {
    return true
  }
  index + 3 < size and word[index + 2..index + 3] == "-" and is_letter(word[index + 3..index + 4])
}

pure word_chunks(word: Str) -> List[Str] {
  var found: List[Str] = []
  var start = 0
  let size = word.byte_len()
  for index in range(size) {
    if index > start and word[index..index + 1] == "-" and hyphen_breaks(word, index) {
      found += [word[start..index + 1]]
      start = index + 1
    }
  }
  found += [word[start..size]]
  found
}

pure text_chunks(text: Str) -> List[Str] {
  var chunks: List[Str] = []
  var first = true
  for word in text.fields() {
    if !first {
      chunks += [" "]
    }
    first = false
    chunks += word_chunks(word)
  }
  chunks
}

## Python's textwrap.wrap of whitespace-normalized text.
export pure wrap(text: Str, width: Int) -> List[Str] {
  var chunks = text_chunks(text)
  var lines: List[Str] = []
  var position = 0
  let total = chunks.len()
  while position < total {
    var line: List[Str] = []
    var used = 0
    if chunks[position] == " " and lines.len() > 0 {
      position += 1
    }
    while position < total {
      let size = chunks[position].byte_len()
      if used + size <= width {
        line += [chunks[position]]
        used += size
        position += 1
      } else {
        break
      }
    }
    if position < total and chunks[position].byte_len() > width {
      let room = if width < 1 { 1 } else { width - used }
      let chunk = chunks[position]
      var end = room
      var hyphen = -1
      for index in range(room) {
        if index < chunk.byte_len() and chunk[index..index + 1] == "-" {
          hyphen = index
        }
      }
      if hyphen > 0 {
        let lead = chunk[0..hyphen]
        if lead.replace("-", with: "").byte_len() > 0 {
          end = hyphen + 1
        }
      }
      if end > 0 {
        line += [chunk[0..end]]
        chunks[position] = chunk[end..chunk.byte_len()]
      }
    }
    if line.len() > 0 and line[line.len() - 1] == " " {
      line = line[0..line.len() - 1]
    }
    if line.len() > 0 {
      lines += [line.join("")]
    }
  }
  lines
}

pure metavar(opt: OptionSpec) -> Str {
  if opt.choices.len() > 0 {
    "{" + opt.choices.join(",") + "}"
  } else {
    opt.dest.upper()
  }
}

pure invocation(opt: OptionSpec) -> Str {
  if opt.kind == .KindSwitch {
    opt.flag
  } else {
    opt.flag + " " + metavar(opt)
  }
}

pure usage_part(opt: OptionSpec) -> Str {
  if opt.required {
    invocation(opt)
  } else {
    "[" + invocation(opt) + "]"
  }
}

pure usage_text(prog: Str, option_parts: List[Str], positional_parts: List[Str], width: Int) -> Str {
  let prefix = "usage: "
  let flat = ([prog] + option_parts + positional_parts).join(" ")
  let limit = if width > 11 { width } else { 11 }
  if prefix.byte_len() + flat.byte_len() <= limit {
    return prefix + flat
  }
  if (prefix.byte_len() + prog.byte_len()) * 4 > limit * 3 {
    let hanging = spaces(prefix.byte_len())
    var wrapped = usage_lines(option_parts + positional_parts, hanging, "", limit)
    if wrapped.len() > 1 {
      wrapped = usage_lines(option_parts, hanging, "", limit) + usage_lines(positional_parts, hanging, "", limit)
    }
    if wrapped.len() == 0 { return prefix + prog }
    return prefix + prog + "\n" + wrapped.join("\n")
  }
  let indent = spaces(prefix.byte_len() + prog.byte_len() + 1)
  var lines: List[Str] = []
  if option_parts.len() > 0 {
    lines += usage_lines([prog] + option_parts, indent, prefix, limit)
    lines += usage_lines(positional_parts, indent, "", limit)
  } else {
    lines += usage_lines([prog] + positional_parts, indent, prefix, limit)
  }
  prefix + lines.join("\n")
}

pure usage_lines(parts: List[Str], indent: Str, prefix: Str, limit: Int) -> List[Str] {
  var lines: List[Str] = []
  var line: List[Str] = []
  let indent_size = indent.byte_len()
  var used = if prefix == "" { indent_size - 1 } else { prefix.byte_len() - 1 }
  for part in parts {
    if used + 1 + part.byte_len() > limit and line.len() > 0 {
      lines += [indent + line.join(" ")]
      line = []
      used = indent_size - 1
    }
    line += [part]
    used += part.byte_len() + 1
  }
  if line.len() > 0 {
    lines += [indent + line.join(" ")]
  }
  if prefix != "" and lines.len() > 0 {
    lines[0] = lines[0][indent_size..lines[0].byte_len()]
  }
  lines
}

pure help_text(opt: OptionSpec) -> Str {
  if opt.required {
    opt.help
  } else {
    opt.help + " (default: " + (opt.default_text ?? "None") + ")"
  }
}


type HelpItem = {header: Str, text: Str}

pure format_items(items: List[HelpItem], width: Int) -> List[Str] {
  var longest = 0
  for item in items {
    let need = item.header.byte_len() + 2
    if need > longest {
      longest = need
    }
  }
  let cap = if width - 20 > 4 { width - 20 } else { 4 }
  let max_position = if cap < 24 { cap } else { 24 }
  let help_position = if longest + 2 < max_position { longest + 2 } else { max_position }
  let help_width = if width - help_position > 11 { width - help_position } else { 11 }
  let action_width = help_position - 4
  var lines: List[Str] = []
  for item in items {
    var chunk: List[Str] = []
    if item.text.trim() == "" {
      chunk += ["  " + item.header]
    } else {
      let wrapped = wrap(item.text, help_width)
      if item.header.byte_len() <= action_width {
        chunk += ["  " + pad_right(item.header, action_width) + "  " + wrapped[0]]
      } else {
        chunk += ["  " + item.header]
        chunk += [spaces(help_position) + wrapped[0]]
      }
      for position in range(1, wrapped.len()) {
        chunk += [spaces(help_position) + wrapped[position]]
      }
    }
    lines += [chunk.join("\n")]
  }
  lines
}

pure command_help(spec: CommandSpec, width: Int) -> Str {
  let parts = [usage_part(opt) for opt in spec.options]
  var lines = [usage_text(PROG + " " + spec.name, parts, [], width), "", spec.description, ""]
  if spec.options.len() > 0 {
    let items = [HelpItem(header: invocation(opt), text: help_text(opt)) for opt in spec.options]
    lines += ["options:"]
    lines += format_items(items, width)
    lines += [""]
  }
  var epilog = "Example: " + PROG + " " + spec.name
  if spec.example != "" {
    epilog += " " + spec.example
  }
  if spec.details != "" {
    epilog += "\n" + spec.details
  }
  lines += [epilog]
  lines.join("\n") + "\n"
}

pure main_usage(width: Int) -> Str {
  usage_text(PROG, ["[-h]", "[--version]"], ["COMMAND ..."], width)
}

pure main_help(width: Int) -> Str {
  let items = [
    HelpItem(header: "COMMAND", text: ""),
    HelpItem(header: "-h, --help", text: "show this help message and exit"),
    HelpItem(header: "--version", text: "print the source version"),
  ]
  let formatted = format_items(items, width)
  var lines = [main_usage(width), ""]
  lines += wrap(DESCRIPTION, if width > 11 { width } else { 11 })
  lines += ["", "positional arguments:", formatted[0], "", "options:", formatted[1], formatted[2]]
  lines.join("\n") + "\n"
}

## The help of one command, or null for an unknown name.
export pure help_of(name: Str, width: Int) -> Str? {
  for spec in commands() {
    if spec.name == name {
      return command_help(spec, width)
    }
  }
  null
}

## The full help: the program's page and every command's, then the maintenance notice.
export pure listing(width: Int) -> Str {
  var page = main_help(width).trim()
  for spec in commands() {
    page += "\n\n" + spec.name + "\n" + command_help(spec, width).trim()
  }
  page + "\n\n" + FOOTER + "\n"
}

## The version text; on a terminal it carries the maintenance notice.
export pure version_text(tty: Bool) -> Str {
  if tty {
    VERSION + "\n\n" + FOOTER + "\n"
  } else {
    VERSION + "\n"
  }
}

pure empty_opts() -> Opts {
  Opts(texts: {}, wholes: {}, reals: {}, lists: {}, switches: {})
}

pure rejection(usage: Str, prog: Str, message: Str) -> Parsed {
  Parsed(outcome: .Reject, command: "", opts: empty_opts(), text: usage + "\n" + prog + ": error: " + message + ". See " + prog + " -h.\n")
}

pure looks_negative(arg: Str) -> Bool {
  let size = arg.byte_len()
  if size < 2 or arg[0..1] != "-" {
    return false
  }
  let body = arg[1..size]
  let parts = body.split(".")
  if parts.len() == 1 {
    return body.replace("0", with: "").replace("1", with: "").replace("2", with: "").replace("3", with: "").replace("4", with: "").replace("5", with: "").replace("6", with: "").replace("7", with: "").replace("8", with: "").replace("9", with: "") == ""
  }
  if parts.len() != 2 or parts[1] == "" {
    return false
  }
  let digits = (parts[0] + parts[1]).replace("0", with: "").replace("1", with: "").replace("2", with: "").replace("3", with: "").replace("4", with: "").replace("5", with: "").replace("6", with: "").replace("7", with: "").replace("8", with: "").replace("9", with: "")
  digits == ""
}

pure classify(arg: Str, known: List[Str]) -> ArgClass {
  if arg.byte_len() == 0 or arg[0..1] != "-" {
    return .IsValue
  }
  if arg in known {
    return .IsOption
  }
  if arg.byte_len() == 1 {
    return .IsValue
  }
  if "=" in arg {
    let name = arg.split("=", 1)[0]
    if name in known {
      return .IsOption
    }
  }
  if looks_negative(arg) or " " in arg {
    return .IsValue
  }
  .IsOption
}

pure find_option(spec: CommandSpec, flag: Str) -> OptionSpec? {
  for opt in spec.options {
    if opt.flag == flag {
      return opt
    }
  }
  null
}

type ParsedCommand = {parsed: Parsed, extras: List[Str]}

proc parse_command(spec: CommandSpec, args: List[Str], width: Int) -> Result[ParsedCommand, Error] {
  let prog = PROG + " " + spec.name
  let usage = usage_text(prog, [usage_part(opt) for opt in spec.options], [], width)
  var known = ["-h", "--help"]
  for opt in spec.options {
    known += [opt.flag]
  }
  var opts = empty_opts()
  for opt in spec.options {
    if opt.default_text != null {
      match opt.kind {
        KindText => { opts.texts[opt.dest] = opt.default_text }
        KindWhole => { opts.wholes[opt.dest] = opt.default_text.parse_int() ?? 0 }
        KindReal => { opts.reals[opt.dest] = opt.default_text.parse_float() ?? 0.0 }
        KindSwitch => { opts.switches[opt.dest] = false }
        KindRepeated => {}
      }
    }
  }
  var seen: Map[Bool] = {}
  var extras: List[Str] = []
  var position = 0
  var literal = false
  while position < args.len() {
    let arg = args[position]
    if !literal and arg == "--" {
      literal = true
      position += 1
      continue
    }
    if literal or classify(arg, known) == .IsValue {
      extras += [arg]
      position += 1
      continue
    }
    var flag = arg
    var attached: Str? = null
    if "=" in arg and arg.split("=", 1)[0] in known {
      flag = arg.split("=", 1)[0]
      attached = arg.split("=", 1)[1]
    }
    if flag == "-h" or flag == "--help" {
      if attached != null {
        return Ok(ParsedCommand(parsed: rejection(usage, prog, "argument -h/--help: ignored explicit argument " + clock.py_repr(attached)), extras: extras))
      }
      return Ok(ParsedCommand(parsed: Parsed(outcome: .PrintOut, command: spec.name, opts: opts, text: command_help(spec, width)), extras: extras))
    }
    let found = find_option(spec, flag)
    if found == null {
      extras += [arg]
      position += 1
      continue
    }
    let opt = found
    if opt.kind == .KindSwitch {
      if attached != null {
        return Ok(ParsedCommand(parsed: rejection(usage, prog, "argument " + flag + ": ignored explicit argument " + clock.py_repr(attached)), extras: extras))
      }
      opts.switches[opt.dest] = true
      seen[opt.dest] = true
      position += 1
      continue
    }
    var value = ""
    if attached != null {
      value = attached
      position += 1
    } else {
      if position + 1 >= args.len() or classify(args[position + 1], known) == .IsOption {
        return Ok(ParsedCommand(parsed: rejection(usage, prog, "argument " + flag + ": expected one argument"), extras: extras))
      }
      value = args[position + 1]
      position += 2
    }
    match opt.kind {
      KindWhole => {
        match value.parse_int() {
          Ok(whole) => { opts.wholes[opt.dest] = whole }
          Err(_) => { return Ok(ParsedCommand(parsed: rejection(usage, prog, "argument " + flag + ": invalid int value: " + clock.py_repr(value)), extras: extras)) }
        }
      }
      KindReal => {
        match value.parse_float() {
          Ok(real) => { opts.reals[opt.dest] = real }
          Err(_) => { return Ok(ParsedCommand(parsed: rejection(usage, prog, "argument " + flag + ": invalid float value: " + clock.py_repr(value)), extras: extras)) }
        }
      }
      KindRepeated => {
        var gathered = opts.lists.get(opt.dest) ?? []
        gathered += [value]
        opts.lists[opt.dest] = gathered
      }
      else => {
        if opt.choices.len() > 0 and value not in opt.choices {
          let shown = [clock.py_repr(choice) for choice in opt.choices]
          return Ok(ParsedCommand(parsed: rejection(usage, prog, "argument " + flag + ": invalid choice: " + clock.py_repr(value) + " (choose from " + shown.join(", ") + ")"), extras: extras))
        }
        opts.texts[opt.dest] = value
      }
    }
    seen[opt.dest] = true
  }
  var missing: List[Str] = []
  for opt in spec.options {
    if opt.required and opt.dest not in seen {
      missing += [opt.flag]
    }
  }
  if missing.len() > 0 {
    return Ok(ParsedCommand(parsed: rejection(usage, prog, "the following arguments are required: " + missing.join(", ")), extras: extras))
  }
  Ok(ParsedCommand(parsed: Parsed(outcome: .Dispatch, command: spec.name, opts: opts, text: ""), extras: extras))
}


## Read a command line as argparse would: the command, its options, or the page to print.
export proc parse(args: List[Str], width: Int) -> Result[Parsed, Error] {
  if args.len() == 0 or args == ["-h"] or args == ["--help"] {
    return Ok(Parsed(outcome: .PrintOut, command: "", opts: empty_opts(), text: listing(width)))
  }
  let usage = main_usage(width)
  let known = ["-h", "--help", "--version"]
  var version = false
  var extras: List[Str] = []
  var position = 0
  var chosen = ""
  while position < args.len() {
    let arg = args[position]
    if classify(arg, known) == .IsValue {
      chosen = arg
      position += 1
      break
    }
    var flag = arg
    var attached: Str? = null
    if "=" in arg and arg.split("=", 1)[0] in known {
      flag = arg.split("=", 1)[0]
      attached = arg.split("=", 1)[1]
    }
    if flag == "-h" or flag == "--help" {
      if attached != null {
        return Ok(rejection(usage, PROG, "argument -h/--help: ignored explicit argument " + clock.py_repr(attached)))
      }
      return Ok(Parsed(outcome: .PrintOut, command: "", opts: empty_opts(), text: main_help(width)))
    }
    if flag == "--version" {
      if attached != null {
        return Ok(rejection(usage, PROG, "argument --version: ignored explicit argument " + clock.py_repr(attached)))
      }
      version = true
    } else {
      extras += [arg]
    }
    position += 1
  }
  var parsed = Parsed(outcome: .PrintVersion, command: "", opts: empty_opts(), text: "")
  if chosen != "" {
    var spec: CommandSpec? = null
    for candidate in commands() {
      if candidate.name == chosen {
        spec = candidate
      }
    }
    if spec == null {
      let names = [clock.py_repr(candidate.name) for candidate in commands()]
      return Ok(rejection(usage, PROG, "argument COMMAND: invalid choice: " + clock.py_repr(chosen) + " (choose from " + names.join(", ") + ")"))
    }
    let sub = parse_command(spec, args[position..args.len()], width)?
    if sub.parsed.outcome != .Dispatch {
      return Ok(sub.parsed)
    }
    parsed = sub.parsed
    extras += sub.extras
  }
  if extras.len() > 0 {
    return Ok(rejection(usage, PROG, "unrecognized arguments: " + extras.join(" ")))
  }
  if version and chosen != "" {
    return Ok(rejection(usage, PROG, "--version must be used without a command"))
  }
  if chosen == "" and !version {
    return Ok(Parsed(outcome: .PrintOut, command: "", opts: empty_opts(), text: listing(width)))
  }
  Ok(parsed)
}

## The text of an option, or null when it was not given and has no default.
export pure text(opts: Opts, dest: Str) -> Str? {
  if dest in opts.texts {
    opts.texts[dest]
  } else {
    null
  }
}

## The whole number of an option, or null.
export pure whole(opts: Opts, dest: Str) -> Int? {
  if dest in opts.wholes {
    opts.wholes[dest]
  } else {
    null
  }
}

## The real number of an option; the parser guarantees a default.
export pure real(opts: Opts, dest: Str) -> Float {
  opts.reals.get(dest) ?? 0.0
}

## The values of a repeatable option, or null when it was never given.
export pure repeated(opts: Opts, dest: Str) -> List[Str]? {
  if dest in opts.lists {
    opts.lists[dest]
  } else {
    null
  }
}

## Whether a switch was given.
export pure switched(opts: Opts, dest: Str) -> Bool {
  opts.switches.get(dest) ?? false
}

pure commands() -> List[CommandSpec] {
  [
    CommandSpec(
      name: "init",
      description: "Create a campaign record.",
      example: "--record campaign.json --campaign pr-ci --objective 'Shorten PR CI'",
      details: "",
      options: [
        option("--record", KindText, true, [], null, "path to the campaign record"),
        option("--campaign", KindText, true, [], null, "campaign name"),
        option("--objective", KindText, true, [], null, "pipeline outcome to improve"),
        option("--force", KindSwitch, false, [], "False", "replace an existing campaign record"),
      ],
    ),
    CommandSpec(
      name: "add-experiment",
      description: "Register an experiment family.",
      example: "--record campaign.json --id cache --hypothesis 'Restore dependencies' --mechanism 'Skip repeated downloads' --scenario pr --baseline aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      details: "",
      options: [
        option("--record", KindText, true, [], null, "path to the campaign record"),
        option("--id", KindText, true, [], null, "experiment ID"),
        option("--hypothesis", KindText, true, [], null, "change and improvement you expect"),
        option("--mechanism", KindText, true, [], null, "work that should disappear or overlap"),
        option("--scenario", KindText, true, [], null, "workload scenario name"),
        option("--baseline", KindText, true, [], null, "starting revision"),
        option("--contract-digest", KindText, false, [], null, "identity of the evaluation contract"),
        option("--owner", KindText, false, [], null, "experiment owner"),
        option("--budget-runs", KindWhole, false, [], "10", "maximum planned provider runs"),
        option("--owned-paths", KindText, false, [], null, "comma-separated paths reserved for the experiment"),
        option("--shared-resources", KindText, false, [], null, "comma-separated shared resources to coordinate"),
        option("--depends-on", KindText, false, [], null, "comma-separated prerequisite experiment IDs"),
        option("--competes-with", KindText, false, [], null, "comma-separated alternative experiment IDs"),
      ],
    ),
    CommandSpec(
      name: "set-branch",
      description: "Record a branch composition.",
      example: "--record campaign.json --experiment cache --name ci/cache --base aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --head bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      details: "",
      options: [
        option("--record", KindText, true, [], null, "path to the campaign record"),
        option("--experiment", KindText, true, [], null, "experiment ID"),
        option("--name", KindText, true, [], null, "branch name"),
        option("--base", KindText, true, [], null, "base revision"),
        option("--head", KindText, true, [], null, "head commit SHA"),
        option("--pr", KindWhole, false, [], null, "pull request number"),
        option("--repo-url", KindText, false, [], null, "repository URL for the pull request"),
        option("--parent", KindText, false, [], null, "direct parent in the stack"),
        option("--merge-revision", KindText, false, [], null, "revision produced by merging head with base"),
        option("--stack-trunk", KindText, false, [], null, "trunk of the pull request stack"),
        option("--stack-registered", KindText, false, ["true", "false", "unknown"], null, "whether the provider registered the stack"),
        option("--frozen", KindText, false, ["true", "false"], null, "whether the branch composition is frozen"),
        option("--clear-pull-request", KindSwitch, false, [], "False", "drop recorded PR and stack metadata"),
      ],
    ),
    CommandSpec(
      name: "propose",
      description: "Propose a candidate against the accepted revision.",
      example: "--record campaign.json --experiment cache --repo . --base-rev aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --candidate-rev bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      details: "",
      options: [
        option("--record", KindText, true, [], null, "path to the campaign record"),
        option("--experiment", KindText, true, [], null, "experiment ID"),
        option("--candidate-rev", KindText, true, [], null, "candidate commit SHA"),
        option("--base-rev", KindText, true, [], null, "revision the candidate was developed against"),
        option("--hypothesis", KindText, false, [], null, "change and improvement you expect"),
        option("--patch", KindText, false, [], null, "candidate patch identity"),
        option("--treatment", KindRepeated, false, [], null, "workload dimension the experiment deliberately changes (repeatable)"),
        option("--repo", KindText, false, [], null, "worktree for read-only lineage checks"),
        option("--as-branch", KindText, false, [], null, "new independent experiment ID for a stale proposal"),
      ],
    ),
    CommandSpec(
      name: "record-run",
      description: "Attach provider evidence to an attempt.",
      example: "--record campaign.json --experiment cache --attempt 1 --run-id candidate-1 --side candidate --evidence evidence.json",
      details: "",
      options: [
        option("--record", KindText, true, [], null, "path to the campaign record"),
        option("--experiment", KindText, true, [], null, "experiment ID"),
        option("--attempt", KindWhole, true, [], null, "campaign attempt number"),
        option("--run-id", KindText, true, [], null, "campaign label for this execution"),
        option("--side", KindText, true, [], null, "baseline or candidate"),
        option("--evidence", KindText, true, [], null, "normalized evidence JSON file"),
        option("--branch", KindText, false, [], null, "recorded branch for this execution"),
        option("--conclusion", KindText, false, [], null, "recorded provider conclusion"),
      ],
    ),
    CommandSpec(
      name: "decide",
      description: "Decide an attempt from recorded runs.",
      example: "--record campaign.json --experiment cache --attempt 1",
      details: "",
      options: [
        option("--record", KindText, true, [], null, "path to the campaign record"),
        option("--experiment", KindText, true, [], null, "experiment ID"),
        option("--attempt", KindWhole, true, [], null, "campaign attempt number"),
        option("--plan", KindText, false, ["screening", "confirmation"], "screening", "decision phase"),
        option("--metric", KindText, false, [], "wall_s", "metric key to compare"),
        option("--kind", KindText, false, ["wall_time", "exact"], "wall_time", "statistical timing comparison or exact comparison"),
        option("--direction", KindText, false, ["min", "max"], "min", "which direction improves the metric"),
        option("--improvement-rel", KindReal, false, [], "0.05", "minimum relative improvement"),
        option("--improvement-abs", KindReal, false, [], "0.0", "minimum absolute improvement"),
        option("--equivalence-rel", KindReal, false, [], "0.0", "relative equivalence margin"),
      ],
    ),
    CommandSpec(
      name: "register-confirmation",
      description: "Register a fresh confirmation plan.",
      example: "--record campaign.json --experiment cache --attempt 1 --samples 3",
      details: "",
      options: [
        option("--record", KindText, true, [], null, "path to the campaign record"),
        option("--experiment", KindText, true, [], null, "experiment ID"),
        option("--attempt", KindWhole, true, [], null, "campaign attempt number"),
        option("--metric", KindText, false, [], "wall_s", "metric key to compare"),
        option("--kind", KindText, false, ["wall_time", "exact"], "wall_time", "statistical timing comparison or exact comparison"),
        option("--direction", KindText, false, ["min", "max"], "min", "which direction improves the metric"),
        option("--improvement-rel", KindReal, false, [], "0.05", "minimum relative improvement"),
        option("--improvement-abs", KindReal, false, [], "0.0", "minimum absolute improvement"),
        option("--equivalence-rel", KindReal, false, [], "0.0", "relative equivalence margin"),
        option("--samples", KindWhole, false, [], "3", "confirmation runs per side the decision uses (default 3)"),
      ],
    ),
    CommandSpec(
      name: "fetch",
      description: "Read one workflow run's GitHub receipts into a bundle.",
      example: "--repo OWNER/REPO --run-id 123 --out receipts.json",
      details: "Uses direct HTTP with GH_TOKEN or GITHUB_TOKEN for github.com, or GH_ENTERPRISE_TOKEN or GITHUB_ENTERPRISE_TOKEN for another host. GITHUB_API_URL or GH_HOST selects the host. Without a matching token, uses gh for supported hosts when installed, otherwise anonymous HTTP. The bundle is written after all requests succeed.",
      options: [
        option("--repo", KindText, true, [], null, "owner/name"),
        option("--run-id", KindWhole, true, [], null, "workflow run ID"),
        option("--branch", KindText, false, [], null, "branch whose required checks define the gates (required for merge_group, otherwise the default branch)"),
        option("--out", KindText, true, [], null, "receipts bundle to write"),
      ],
    ),
    CommandSpec(
      name: "inspect",
      description: "Print JSON timings and outcomes for jobs in one saved workflow attempt.",
      example: "--receipts receipts.json --attempt 1",
      details: "Defaults to the receipt's latest attempt. Job creation-to-start time may include dependency waits; this does not infer gate policy or workflow conclusions.",
      options: [
        option("--receipts", KindText, true, [], null, "bundle written by fetch"),
        option("--attempt", KindWhole, false, [], null, "attempt number (default: latest recorded run attempt)"),
        option("--limit", KindWhole, false, [], "10", "maximum timed successful jobs; keep all other jobs"),
        option("--job-log", KindRepeated, false, [], null, "saved raw job log ID=PATH (repeatable)"),
        option("--handoff", KindRepeated, false, [], null, "caller-selected PRODUCER_ID:CONSUMER_ID (repeatable)"),
      ],
    ),
    CommandSpec(
      name: "collect",
      description: "Normalize fetched receipts or provider dumps into evidence.",
      example: "--receipts receipts.json --repo OWNER/REPO --run-id 123 --head bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb --scenario pr --out evidence.json",
      details: "",
      options: [
        option("--receipts", KindText, false, [], null, "bundle written by fetch; replaces the dump flags"),
        option("--jobs", KindRepeated, false, [], null, "page of an all-attempt jobs listing (filter=all); its total_count covers every attempt"),
        option("--attempt-jobs", KindRepeated, false, [], null, "page of one attempt's jobs listing (runs/N/attempts/M/jobs); its total covers that attempt"),
        option("--checks", KindText, false, [], null, "check-runs dump for the head (required without --receipts)"),
        option("--statuses", KindText, false, [], null, "commit statuses dump (required without --receipts)"),
        option("--required", KindText, false, [], null, "JSON list of {context, app} gates for dumps or a branch with no required GitHub checks"),
        option("--trigger", KindText, false, [], null, "ISO time the measured change was pushed (default with --receipts: run start)"),
        option("--scenario", KindText, true, [], null, "workload scenario name"),
        option("--repo", KindText, true, [], null, "GitHub repository in owner/name form"),
        option("--run-id", KindText, true, [], null, "provider workflow run ID"),
        option("--run-attempt", KindWhole, false, [], null, "provider run attempt number"),
        option("--head", KindText, true, [], null, "head commit SHA"),
        option("--out", KindText, true, [], null, "output JSON file"),
        option("--total-jobs", KindWhole, false, [], null, "provider job count for the supplied jobs dump"),
        option("--total-checks", KindWhole, false, [], null, "provider check run count for the supplied check runs dump"),
        option("--total-statuses", KindWhole, false, [], null, "provider status count for the supplied statuses dump"),
        option("--contract-digest", KindText, false, [], null, "identity of the evaluation contract"),
        option("--base", KindText, false, [], null, "base revision"),
        option("--merge-revision", KindText, false, [], null, "revision produced by merging head with base"),
        option("--runner-class", KindText, false, [], null, "runner class, including relevant platform and architecture"),
        option("--cache", KindText, false, [], null, "cache regime or key identity"),
        option("--coverage", KindText, false, [], null, "coverage artifact identity"),
        option("--balancer", KindText, false, [], null, "balancer artifact identity"),
        option("--selection", KindText, false, [], null, "test selection input or selected-test digest"),
        option("--shards", KindText, false, [], null, "shard assignment identity"),
        option("--components", KindText, false, [], null, "JSON file with additional timing components"),
        option("--metrics", KindText, false, [], null, "JSON file with additional finite numeric metrics"),
        option("--expected-work", KindText, false, [], null, "JSON {\"jobs\": [name, {\"match\": glob, \"instances\": N}, or [alternatives]]}; every expected instance must succeed"),
        option("--executed-tests", KindText, false, [], null, "JSON list of executed test IDs"),
        option("--correctness", KindText, false, [], null, "JSON {\"oracle\": NAME, \"passed\": BOOL}"),
      ],
    ),
    CommandSpec(
      name: "compare",
      description: "Judge two evidence files comparable or not.",
      example: "--baseline baseline.json --candidate evidence.json",
      details: "",
      options: [
        option("--baseline", KindText, true, [], null, "baseline evidence JSON file"),
        option("--candidate", KindText, true, [], null, "candidate evidence JSON file"),
        option("--allow-differing", KindRepeated, false, [], null, "declared treatment (repeatable)"),
        option("--out", KindText, false, [], null, "output JSON file"),
      ],
    ),
    CommandSpec(
      name: "combine",
      description: "Record a composition of accepted changes.",
      example: "--record campaign.json --experiment cache --from-experiment setup --repo . --base aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --candidate-rev bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      details: "",
      options: [
        option("--record", KindText, true, [], null, "path to the campaign record"),
        option("--experiment", KindText, true, [], null, "experiment ID"),
        option("--from-experiment", KindRepeated, true, [], null, "source experiment ID (repeatable)"),
        option("--base", KindText, true, [], null, "base revision"),
        option("--candidate-rev", KindText, true, [], null, "candidate commit SHA"),
        option("--repo", KindText, false, [], null, "worktree for read-only lineage checks"),
        option("--branch", KindText, false, [], null, "branch holding the composed candidate"),
      ],
    ),
    CommandSpec(
      name: "resolve-combination",
      description: "Close a proposed combination.",
      example: "--record campaign.json --index 1 --verdict selected --attempt 2",
      details: "",
      options: [
        option("--record", KindText, true, [], null, "path to the campaign record"),
        option("--index", KindWhole, true, [], null, "combination index"),
        option("--verdict", KindText, true, ["selected", "rejected"], null, "final disposition"),
        option("--attempt", KindWhole, false, [], null, "accepted confirmation attempt that measured the composition"),
        option("--reason", KindText, false, [], null, "reason for the final disposition"),
      ],
    ),
    CommandSpec(
      name: "status",
      description: "Resume brief for the campaign record.",
      example: "--record campaign.json",
      details: "",
      options: [
        option("--record", KindText, true, [], null, "path to the campaign record"),
      ],
    ),
    CommandSpec(
      name: "context",
      description: "One-screen continuation brief.",
      example: "--record campaign.json",
      details: "",
      options: [
        option("--record", KindText, true, [], null, "path to the campaign record"),
      ],
    ),
    CommandSpec(
      name: "version",
      description: "Print the source version.",
      example: "",
      details: "",
      options: [
      ],
    ),
  ]
}
