##! Command line of worktree-prepare: argument parsing, help, interruption and the exit status.

use worktree_prepare

const USAGE = """usage: worktree-prepare [-h] [--source SOURCE] [--copy-fallback {never,always}]
                        worktree
"""
const HELP = """usage: worktree-prepare [-h] [--source SOURCE] [--copy-fallback {never,always}]
                        worktree

Seed a linked worktree with the ignored paths its source allowlists.

positional arguments:
  worktree              linked worktree to prepare

options:
  -h, --help            show this help message and exit
  --version             print the name and version
  --source SOURCE       worktree to copy state from (default: the worktree
                        containing the current directory)
  --copy-fallback {never,always}
                        copy bytes when copy-on-write is unavailable (default:
                        the policy file's directive)

SOURCE defaults to the worktree that contains the current directory. Its
.worktreeinclude lists paths with gitignore syntax. A path is seeded only when
both that file and Git's ignore rules select it, so a tracked path is never
replaced. Each entry is cloned copy-on-write; when the file system cannot clone,
it is skipped unless the policy file says "# worktree-copy-fallback: always"
or --copy-fallback always is given. Existing destinations are never replaced,
and an interrupted run leaves a temporary sibling that the next run removes.
Ctrl-C or SIGTERM stops after the current file; rerun to continue.
Exit status: 0 prepared (skips allowed), 1 could not prepare, 2 usage; an
interrupt removes the current temporary entry and dies by its signal.

Examples:
  worktree-prepare .work/wt/lane
  worktree-prepare .work/wt/lane --source .work/wt/source --copy-fallback always

Ctrl-C or SIGTERM stops after the current file; rerun to continue.

Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""
const LONG_OPTIONS = ["--help", "--source", "--copy-fallback"]

error UsageError = Invalid

type Taken = {value: Str, next: Int}
type Cli = {worktree: Str?, source: Str?, fallback: worktree_prepare.Fallback?, help: Bool, extra: List[Str]}

pure option_like(arg: Str) -> Bool {
  arg.starts_with("-") and arg.byte_len() > 1
}

pure resolve_option(name: Str) -> Result[Str?, Error] {
  for option in LONG_OPTIONS {
    return Ok(option) when option == name
  }
  let matched = [option for option in LONG_OPTIONS if option.starts_with(name)]
  if matched.len() > 1 { return Err(UsageError.Invalid(f"ambiguous option: {name} could match {matched.join(", ")}")) }
  if matched.len() == 1 { return Ok(matched[0]) }
  Ok(null)
}

pure parse_fallback(text: Str) -> Result[worktree_prepare.Fallback, Error] {
  match text {
    "always" => Ok(worktree_prepare.Always)
    "never" => Ok(worktree_prepare.Never)
    else => Err(UsageError.Invalid(f"argument --copy-fallback: invalid choice: '{text}' (choose from 'never', 'always')"))
  }
}

# The value of an option written --name VALUE or --name=VALUE; index moves past a separate value.
pure option_value(option: Str, inline: Str?, argv: List[Str], index: Int) -> Result[Taken, Error] {
  match inline {
    null => {
      if index >= argv.len() or option_like(argv[index]) { return Err(UsageError.Invalid(f"argument {option}: expected one argument")) }
      Ok(Taken(value: argv[index], next: index + 1))
    }
    else => Ok(Taken(value: inline ?? "", next: index))
  }
}

pure parse_args(argv: List[Str]) -> Result[Cli, Error] {
  var worktree: Str? = null
  var source: Str? = null
  var fallback: worktree_prepare.Fallback? = null
  var extra: List[Str] = []
  var only_positional = false
  var index = 0
  let helped = Cli(worktree: null, source: null, fallback: null, help: true, extra: [])
  while index < argv.len() {
    let arg = argv[index]
    index += 1
    if !only_positional and arg == "--" {
      only_positional = true
      continue
    }
    if only_positional or !option_like(arg) {
      if worktree == null { worktree = arg } else { extra += [arg] }
      continue
    }
    if !arg.starts_with("--") {
      if arg == "-h" { return Ok(helped) }
      extra += [arg]
      continue
    }
    let pieces = arg.split("=", 1)
    guard let option = resolve_option(pieces[0])? else {
      extra += [arg]
      continue
    }
    if option == "--help" { return Ok(helped) }
    let inline: Str? = if pieces.len() == 2 { pieces[1] } else { null }
    let taken = option_value(option, inline, argv, index)?
    index = taken.next
    if option == "--source" { source = taken.value } else { fallback = parse_fallback(taken.value)? }
  }
  if worktree == null { return Err(UsageError.Invalid("the following arguments are required: worktree")) }
  Ok(Cli(worktree: worktree, source: source, fallback: fallback, help: false, extra: extra))
}

proc usage_failure(message: Str) -> Int {
  eprint $USAGE.trim()
  eprint f"worktree-prepare: error: {message}"
  2
}

# Reports the interruption, then dies by the signal that stopped the run.
proc die_by(signal: Str) -> Result[Int, Error] {
  eprint "worktree-prepare: interrupted; rerun to continue"
  io.flush_stderr()?
  process.set_signal_action(signal, "default")?
  process.kill(process.current_pid()?, signal)?
  time.sleep(5s)?
  Ok(1)
}

proc run_cli(argv: List[Str]) -> Result[Int, Error] {
  if argv.len() == 0 {
    io.write_stdout(HELP)?
    return Ok(0)
  }
  let cli = match parse_args(argv) {
    Ok(parsed) => parsed
    Err(UsageError.Invalid {message: message}) => { return Ok(usage_failure(message)) }
    Err(failure) => { return Err(failure) }
  }
  if cli.help {
    io.write_stdout(HELP)?
    return Ok(0)
  }
  if cli.extra.len() > 0 { return Ok(usage_failure(f"unrecognized arguments: {cli.extra.join(" ")}")) }
  unix.signal_setup(["INT", "TERM"])?
  let source: Path? = match cli.source {
    null => null
    else => Path(cli.source ?? "")
  }
  match worktree_prepare.prepare(Path(cli.worktree ?? ""), source, cli.fallback) {
    Ok(code) => Ok(code)
    Err(worktree_prepare.PrepareError.Interrupted {signal: signal}) => die_by(signal)
    Err(failure) => {
      eprint f"worktree-prepare: {failure.message}"
      Ok(1)
    }
  }
}

match run_cli(args) {
  Ok(code) => { exit code }
  Err(failure) => {
    eprint f"worktree-prepare: {failure.message}"
    exit 1
  }
}
