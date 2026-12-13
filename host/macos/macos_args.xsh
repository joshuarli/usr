##! Subcommand-line parsing for macos: the argparse grammar, messages and exit statuses of the Python tool it replaces.

enum Subcommand { CmdSnapshot, CmdPromote, CmdDiff, CmdApply, CmdRollback, CmdLean }

enum Opt { OptSelect, OptLive, OptSnapshots, OptDryRun, OptBackup, OptRestart }

## The two snapshots of macos diff --snapshots.
export type SnapshotPair = {before: Path, after: Path}

## Arguments of macos snapshot.
export type SnapshotArgs = {output: Path}

## Arguments of macos promote.
export type PromoteArgs = {snapshot: Path, manifest: Path, selections: List[Str]}

## Arguments of macos apply.
export type ApplyArgs = {manifest: Path, dry_run: Bool, backup: Path?, restart: List[Str]}

## Arguments of macos rollback.
export type RollbackArgs = {backup: Path, dry_run: Bool, restart: List[Str]}

## A parsed command line.
export enum Request {
  TakeSnapshot(SnapshotArgs),
  PromoteKeys(PromoteArgs),
  DiffLive(Path),
  DiffSnapshots(SnapshotPair),
  ApplyManifest(ApplyArgs),
  RollbackBackup(RollbackArgs),
  LeanRequest,
}

## The result of parsing: a request to run, help text for standard output, or a usage error for standard error (exit status 2).
export enum Parsed { Run(Request), Help(Str), Usage(Str) }

enum ArgKind { Positional, Unknown, Rejected(Str), Known(Opt, Str?), HelpFlag }

type Done = {parsed: Parsed, extras: List[Str]}

const TOP_USAGE = "usage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ...\n"
const TOP_HELP = "usage: macos [-h] {snapshot,promote,diff,apply,rollback,lean} ...\n\nDiscover and manage macOS user preferences.\n\npositional arguments:\n  {snapshot,promote,diff,apply,rollback,lean}\n    snapshot            export all defaults domains to a private snapshot\n    promote             select snapshot keys for a portable manifest\n    diff                compare snapshots or managed preferences\n    apply               merge and verify managed preferences\n    rollback            restore preference keys from an apply backup\n    lean                audit or converge macOS services and system\n                        preferences\n\noptions:\n  -h, --help            show this help message and exit"
const SNAPSHOT_HELP = "usage: macos snapshot [-h] output\n\npositional arguments:\n  output\n\noptions:\n  -h, --help  show this help message and exit"
const PROMOTE_HELP = "usage: macos promote [-h] --select DOMAIN:KEY snapshot manifest\n\npositional arguments:\n  snapshot\n  manifest\n\noptions:\n  -h, --help           show this help message and exit\n  --select DOMAIN:KEY"
const DIFF_HELP = "usage: macos diff [-h] (--live MANIFEST | --snapshots BEFORE AFTER)\n\noptions:\n  -h, --help            show this help message and exit\n  --live MANIFEST\n  --snapshots BEFORE AFTER"
const APPLY_HELP = "usage: macos apply [-h] [--dry-run] [--backup PATH] [--restart BUNDLE_ID]\n                   manifest\n\npositional arguments:\n  manifest\n\noptions:\n  -h, --help           show this help message and exit\n  --dry-run\n  --backup PATH        save changed preference keys for selective rollback\n  --restart BUNDLE_ID  gracefully restart this running application after\n                       applying"
const ROLLBACK_HELP = "usage: macos rollback [-h] [--dry-run] [--restart BUNDLE_ID] backup\n\npositional arguments:\n  backup\n\noptions:\n  -h, --help           show this help message and exit\n  --dry-run\n  --restart BUNDLE_ID  gracefully restart this running application after\n                       rollback"
const LEAN_HELP = "usage: macos lean [-h]\n\noptions:\n  -h, --help  show this help message and exit\n"
const COMMANDS = ["snapshot", "promote", "diff", "apply", "rollback", "lean"]
const NEGATIVE_NUMBER = rx"^-[0-9]+$|^-[0-9]*\.[0-9]+$"

pure command_word(command: Subcommand) -> Str {
  match command {
    CmdSnapshot => "snapshot"
    CmdPromote => "promote"
    CmdDiff => "diff"
    CmdApply => "apply"
    CmdRollback => "rollback"
    CmdLean => "lean"
  }
}

pure command_of(word: Str) -> Subcommand? {
  match word {
    "snapshot" => CmdSnapshot
    "promote" => CmdPromote
    "diff" => CmdDiff
    "apply" => CmdApply
    "rollback" => CmdRollback
    "lean" => CmdLean
    else => null
  }
}

pure command_help(command: Subcommand) -> Str {
  match command {
    CmdSnapshot => SNAPSHOT_HELP
    CmdPromote => PROMOTE_HELP
    CmdDiff => DIFF_HELP
    CmdApply => APPLY_HELP
    CmdRollback => ROLLBACK_HELP
    CmdLean => LEAN_HELP
  }
}

pure command_usage(command: Subcommand) -> Str {
  command_help(command).split("\n\n")[0] + "\n"
}

pure command_options(command: Subcommand) -> List[Opt] {
  match command {
    CmdPromote => [OptSelect]
    CmdDiff => [OptLive, OptSnapshots]
    CmdApply => [OptDryRun, OptBackup, OptRestart]
    CmdRollback => [OptDryRun, OptRestart]
    else => []
  }
}

pure command_positionals(command: Subcommand) -> List[Str] {
  match command {
    CmdSnapshot => ["output"]
    CmdPromote => ["snapshot", "manifest"]
    CmdApply => ["manifest"]
    CmdRollback => ["backup"]
    else => []
  }
}

pure flag_text(option: Opt) -> Str {
  match option {
    OptSelect => "--select"
    OptLive => "--live"
    OptSnapshots => "--snapshots"
    OptDryRun => "--dry-run"
    OptBackup => "--backup"
    OptRestart => "--restart"
  }
}

pure arity(option: Opt) -> Int {
  match option {
    OptDryRun => 0
    OptSnapshots => 2
    else => 1
  }
}

pure usage_error(prog: Str, usage: Str, message: Str) -> Parsed {
  Usage(f"{usage}{prog}: error: {message}\n")
}

pure classify(command: Subcommand, arg: Str) -> ArgKind {
  if !arg.starts_with("-") { return Positional }
  if arg == "-h" or arg == "--help" { return HelpFlag }
  let options = command_options(command)
  for option in options {
    if flag_text(option) == arg { return Known(option, null) }
  }
  if arg.byte_len() == 1 { return Positional }
  let equals = arg.find("=")
  if equals != null {
    let name = arg.byte_slice(0, equals ?? 0)
    let explicit = arg.byte_slice((equals ?? 0) + 1)
    if name == "--help" { return Rejected(f"argument -h/--help: ignored explicit argument '{explicit}'") }
    for option in options {
      if flag_text(option) == name { return Known(option, explicit) }
    }
  }
  if arg.starts_with("--") {
    let prefix = if equals != null { arg.byte_slice(0, equals ?? 0) } else { arg }
    let explicit: Str? = if equals != null { arg.byte_slice((equals ?? 0) + 1) } else { null }
    let named = [flag_text(option) for option in options if flag_text(option).starts_with(prefix)]
    let help_match = "--help".starts_with(prefix)
    if named.len() + (if help_match { 1 } else { 0 }) > 1 {
      return Rejected(f"ambiguous option: {prefix} could match {(named + (if help_match { ["--help"] } else { [] })).join(", ")}")
    }
    if help_match {
      if explicit != null { return Rejected(f"argument -h/--help: ignored explicit argument '{explicit ?? ""}'") }
      return HelpFlag
    }
    for option in options {
      if flag_text(option).starts_with(prefix) { return Known(option, explicit) }
    }
  }
  if NEGATIVE_NUMBER.matches(arg) { return Positional }
  if " " in arg { return Positional }
  Unknown
}

pure appends(option: Opt) -> Bool {
  match option {
    OptSelect => true
    OptRestart => true
    else => false
  }
}

pure expected_text(count: Int) -> Str {
  if count == 1 { "expected one argument" } else { f"expected {count} arguments" }
}

pure build_request(command: Subcommand, positionals: List[Str], values: Map[List[Str]]) -> Request {
  let select = values.get("--select") ?? []
  let restart = values.get("--restart") ?? []
  let dry_run = "--dry-run" in values
  match command {
    CmdSnapshot => TakeSnapshot(SnapshotArgs(output: Path(positionals[0])))
    CmdPromote => PromoteKeys(PromoteArgs(snapshot: Path(positionals[0]), manifest: Path(positionals[1]), selections: select))
    CmdDiff => {
      if "--live" in values {
        DiffLive(Path((values.get("--live") ?? [""])[0]))
      } else {
        let pair = values.get("--snapshots") ?? ["", ""]
        DiffSnapshots(SnapshotPair(before: Path(pair[0]), after: Path(pair[1])))
      }
    }
    CmdApply => ApplyManifest(ApplyArgs(manifest: Path(positionals[0]), dry_run: dry_run, backup: if "--backup" in values { Path((values.get("--backup") ?? [""])[0]) } else { null }, restart: restart))
    CmdRollback => RollbackBackup(RollbackArgs(backup: Path(positionals[0]), dry_run: dry_run, restart: restart))
    CmdLean => LeanRequest
  }
}

pure parse_sub(command: Subcommand, rest: List[Str]) -> Done {
  let prog = f"macos {command_word(command)}"
  let usage = command_usage(command)
  var positionals: List[Str] = []
  var extras: List[Str] = []
  var values: Map[List[Str]] = {}
  var failure: Str? = null
  var literal = false
  var i = 0
  while i < rest.len() and failure == null {
    let arg = rest[i]
    i += 1
    if literal {
      positionals += [arg]
    } else if arg == "--" {
      literal = true
    } else {
      match classify(command, arg) {
        Positional => positionals += [arg]
        Unknown => extras += [arg]
        Rejected(message) => failure = message
        HelpFlag => return Done(parsed: Help(command_help(command)), extras: [])
        Known(option, explicit) => {
          let flag = flag_text(option)
          let count = arity(option)
          var taken: List[Str] = []
          if count == 0 {
            if explicit != null { failure = f"argument {flag}: ignored explicit argument '{explicit ?? ""}'" }
          } else if explicit != null {
            if count == 1 { taken = [explicit ?? ""] } else { failure = f"argument {flag}: {expected_text(count)}" }
          } else {
            var ok = i + count <= rest.len()
            if ok {
              for offset in range(count) {
                if rest[i + offset] == "--" or classify(command, rest[i + offset]) != Positional { ok = false }
              }
            }
            if ok {
              taken = rest[i..i + count]
              i += count
            } else {
              failure = f"argument {flag}: {expected_text(count)}"
            }
          }
          if failure == null and command == CmdDiff {
            let other = if option == OptLive { "--snapshots" } else { "--live" }
            if other in values { failure = f"argument {flag}: not allowed with argument {other}" }
          }
          if failure == null {
            let prior = if appends(option) { values.get(flag) ?? [] } else { [] }
            values = values.set(flag, prior + taken)
          }
        }
      }
    }
  }
  if failure != null { return Done(parsed: usage_error(prog, usage, failure ?? ""), extras: []) }
  let names = command_positionals(command)
  var missing = [names[index] for index in range(names.len()) if index >= positionals.len()]
  if command == CmdPromote and !("--select" in values) { missing += ["--select"] }
  if !missing.is_empty() {
    return Done(parsed: usage_error(prog, usage, f"the following arguments are required: {missing.join(", ")}"), extras: [])
  }
  if command == CmdDiff and !("--live" in values or "--snapshots" in values) {
    return Done(parsed: usage_error(prog, usage, "one of the arguments --live --snapshots is required"), extras: [])
  }
  if positionals.len() > names.len() { extras += positionals[names.len()..positionals.len()] }
  Done(parsed: Run(build_request(command, positionals, values)), extras: extras)
}

## Parse the arguments after the program name, as argparse would for macos.
export pure parse(argv: List[Str]) -> Parsed {
  var extras: List[Str] = []
  var i = 0
  var forced = false
  while i < argv.len() {
    let arg = argv[i]
    i += 1
    if arg == "--" and !forced {
      forced = true
      if i >= argv.len() { break }
      continue
    }
    let is_option = !forced and arg.starts_with("-") and arg.byte_len() > 1 and !NEGATIVE_NUMBER.matches(arg) and !(" " in arg)
    if is_option {
      if arg == "-h" or (arg.starts_with("--h") and "--help".starts_with(arg)) { return Help(TOP_HELP) }
      extras += [arg]
      continue
    }
    let found = command_of(arg)
    if found == null { return usage_error("macos", TOP_USAGE, f"argument command: invalid choice: {quoted_choices(arg)}") }
    let command = found ?? CmdLean
    let done = parse_sub(command, argv[i..argv.len()])
    match done.parsed {
      Run(_) => {
        let all = extras + done.extras
        if !all.is_empty() { return usage_error("macos", TOP_USAGE, f"unrecognized arguments: {all.join(" ")}") }
        return done.parsed
      }
      else => return done.parsed
    }
  }
  usage_error("macos", TOP_USAGE, "the following arguments are required: command")
}

pure quoted_choices(arg: Str) -> Str {
  f"'{arg}' (choose from {[f"'{word}'" for word in COMMANDS].join(", ")})"
}
