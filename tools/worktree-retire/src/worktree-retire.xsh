##! Command line of worktree-retire: argument parsing, the Claude Code hook mode and the exit status.

use worktree_retire

const HELP = """usage: worktree-retire [-h] --into INTO [--discard-ignored] [--dry-run]
                       worktree

Remove a lane worktree under .work/wt only when its work is safely integrated.

positional arguments:
  worktree           lane worktree under .work/wt to retire

options:
  -h, --help         show this help message and exit
  --version          print the name and version
  --into INTO        integration revision resolved against the current
                     directory when it belongs to this repository
  --discard-ignored  allow removal of ignored files
  --dry-run          report what would happen without removing anything

The caller must establish that the lane is finished and quiescent. The checkout
must be unlocked, clean and free of a bridge lease. Its HEAD must be an ancestor
of REV, REV must contain the exact net changes of a lane with no unique merge
commits, or every lane commit must have an equal patch on REV (git cherry) with
no later REV commit touching the lane's paths; such a lane keeps its branch. A
detached HEAD with no surviving ref is kept unless its patch is integrated into
a revision retained by a surviving ref. The integration check runs before the
ignored-files check. Before removing anything, every path under the checkout
must be owned by the caller, with owner rwx on
directories; otherwise the lane is kept with the offending paths and the chmod
or container chown that fixes them. A directory whose Git registration is
already gone (an interrupted removal) is finished by a rerun, which deletes the
directory and leaves branches alone. REV resolves against the current directory when it belongs to this
repository, otherwise against the primary checkout. Ignored files are listed
and block removal unless --discard-ignored is given; the checkout's own .work/
is disposable and does not count unless .work/wt holds another worktree, and an
ignored directory with a valid CACHEDIR.TAG (such as cargo's target/) never
counts. A branch is deleted only
when its history is in the integration revision, a surviving ref retains that
revision, and the branch is no longer checked out.

Environment (unset by default): a nonempty USR_NATIVE_PARENT, USR_DEVIN_NATIVE=1,
a nonempty DEVIN_SESSION_ID, or AI_AGENT=devin_<session>_agent with a nonempty
session name forbids bridge inspection. A leased worktree is kept; inspect and
settle its lease from an authorized bridge-capable session before retrying.
USR_DELEGATION=native by itself permits lease inspection.

Exit status: 0 retired (or would be), 1 kept with a reason on stderr, 2 usage.

Examples:
  worktree-retire .work/wt/lane --into main --dry-run

Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""
const USAGE = """usage: worktree-retire [-h] --into INTO [--discard-ignored] [--dry-run]
                       worktree
"""
const LONG_OPTIONS = ["--help", "--into", "--discard-ignored", "--dry-run"]
const NEGATIVE_NUMBER = rx"^-[0-9]+$|^-[0-9]*[.][0-9]+$"

error UsageError = Invalid

type Cli = {worktree: Str?, into: Str?, discard_ignored: Bool, dry_run: Bool, help: Bool, extra: List[Str]}

pure option_like(arg: Str) -> Bool {
  arg.starts_with("-") and arg.byte_len() > 1 and !NEGATIVE_NUMBER.matches(arg)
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

pure parse_args(argv: List[Str]) -> Result[Cli, Error] {
  var worktree: Str? = null
  var into: Str? = null
  var discard_ignored = false
  var dry_run = false
  var extra: List[Str] = []
  var only_positional = false
  var index = 0
  let helped = Cli(worktree: null, into: null, discard_ignored: false, dry_run: false, help: true, extra: [])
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
      if arg[1..2] == "h" { return Ok(helped) }
      extra += [arg]
      continue
    }
    let pieces = arg.split("=", 1)
    guard let option = resolve_option(pieces[0])? else {
      extra += [arg]
      continue
    }
    if option == "--help" { return Ok(helped) }
    if option == "--into" {
      if pieces.len() == 2 {
        into = pieces[1]
      } else if index >= argv.len() or option_like(argv[index]) {
        return Err(UsageError.Invalid("argument --into: expected one argument"))
      } else {
        into = argv[index]
        index += 1
      }
      continue
    }
    if pieces.len() == 2 { return Err(UsageError.Invalid(f"argument {option}: ignored explicit argument '{pieces[1]}'")) }
    if option == "--discard-ignored" { discard_ignored = true } else { dry_run = true }
  }
  var missing: List[Str] = []
  if worktree == null { missing += ["worktree"] }
  if into == null { missing += ["--into"] }
  if missing.len() > 0 { return Err(UsageError.Invalid(f"the following arguments are required: {missing.join(", ")}")) }
  Ok(Cli(worktree: worktree, into: into, discard_ignored: discard_ignored, dry_run: dry_run, help: false, extra: extra))
}

proc usage_failure(message: Str) -> Int {
  eprint $USAGE.trim()
  eprint f"worktree-retire: error: {message}"
  2
}

proc finish(outcome: Result[List[Str], Error]) -> Int {
  match outcome {
    Ok(lines) => {
      for line in lines { print $line }
      0
    }
    Err(failure) => {
      eprint $failure.message
      1
    }
  }
}

proc retire_from_hook(caller: Path, euid: Int) -> Result[List[Str], Error] {
  let given = worktree_retire.hook_worktree()?
  worktree_retire.retire_lane(given, null, false, false, caller, euid)
}

proc run_cli(argv: List[Str]) -> Int {
  let caller = match fs.cwd() {
    Ok(found) => found
    Err(failure) => {
      eprint $failure.message
      return 1
    }
  }
  let euid = match user.current() {
    Ok(found) => found.uid
    Err(failure) => {
      eprint $failure.message
      return 1
    }
  }
  if argv == ["--from-hook"] { return finish(retire_from_hook(caller, euid)) }
  if argv.len() == 0 {
    match io.write_stdout(HELP) {
      Ok(_) => { return 0 }
      Err(_) => { return 1 }
    }
  }
  let parsed = match parse_args(argv) {
    Ok(found) => found
    Err(UsageError.Invalid {message: message}) => { return usage_failure(message) }
    Err(failure) => {
      eprint $failure.message
      return 1
    }
  }
  if parsed.help {
    match io.write_stdout(HELP) {
      Ok(_) => { return 0 }
      Err(_) => { return 1 }
    }
  }
  if parsed.extra.len() > 0 { return usage_failure(f"unrecognized arguments: {parsed.extra.join(" ")}") }
  finish(worktree_retire.retire_lane(parsed.worktree ?? "", parsed.into, parsed.discard_ignored, parsed.dry_run, caller, euid))
}

exit run_cli(args)
