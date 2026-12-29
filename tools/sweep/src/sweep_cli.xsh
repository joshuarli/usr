##! Command line of sweep: argument parsing, the home lock, interruption and the exit status.

use sweep_core

const USAGE = """usage: sweep [-h] [-n] [--days DAYS] [-j JOBS] [DIR]
"""
const HELP = """usage: sweep [-h] [-n] [--days DAYS] [-j JOBS] [DIR]

Clean npm's download cache, prune uv and Go build caches, remove old Git-ignored project caches, delete merged local branches, and run git gc in Git repositories under HOME, or under DIR when one is given. With DIR, only DIR is swept: project caches and Git repositories outside it are left alone, and the npm, uv and Go cache pruning is skipped unless DIR is the home directory. DIR must resolve inside HOME. Project caches include node_modules (with a lockfile), .mypy_cache, .pytest_cache, .ruff_cache, .parcel-cache, .zig-cache, zig-cache (with build.zig) and target (with Cargo.toml). Discovery skips hidden directories other than .work, ~/Library and other volumes. On macOS it also skips ~/Desktop, ~/Documents, ~/Downloads, ~/Movies, ~/Music and ~/Pictures. Project caches under .work are removed regardless of age. Bare repositories are included; linked worktrees sharing one object store are collected once. A nested repository whose files are tracked by an enclosing repository is skipped. A repository whose own config, includes counted, sets gc.auto=0 is left alone: run git config gc.auto 0 in it to keep sweep from running git gc there. A global gc.auto=0 does not count. uv, Go cache and Git repository locations must resolve inside HOME.

Before git gc, sweep deletes local branches that are merged into the default branch named by origin/HEAD. It never fetches: it acts only when the local default branch and its origin tracking ref are the same commit, and skips shallow repositories and repositories with a merge, rebase or similar operation in progress. The default branch, branches checked out in any worktree, and branches git branch -d would refuse are kept. Remote branches are never deleted. gc.auto=0 also turns this off for a repository.

options:
  -h, --help       show this help message and exit
  --version        print the name and version
  -n, --dry-run    preview without changing files
  --days DAYS      minimum age of Go and project caches outside .work
                   (default: 7)
  -j, --jobs JOBS  parallel project and Git workers (default: 4)
  DIR              only sweep this directory, which must resolve inside
                   HOME (default: HOME)

Examples
  sweep --dry-run
  sweep
  sweep ~/repos/project --dry-run

Ctrl-C finishes any directory deletion in progress and stops git gc children (shell status 130). Exit status: 0 completed, 1 cleanup failed, 2 invalid usage.

Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""
const OPTIONS = ["--help", "--dry-run", "--days", "--jobs"]
const NEGATIVE_NUMBER = rx"^-[0-9]+$|^-[0-9]*[.][0-9]+$"
const INTEGER = rx"^[+-]?[0-9]+(_[0-9]+)*$"
const DAY_MS = 86400000

error UsageError = Invalid

type Parsed = {help: Bool, dry_run: Bool, days: Int, jobs: Int, dir: Str?, extra: List[Str]}

pure option_like(arg: Str) -> Bool {
  arg.starts_with("-") and arg.byte_len() > 1 and !NEGATIVE_NUMBER.matches(arg)
}

pure resolve_option(name: Str) -> Result[Str?, Error] {
  for option in OPTIONS {
    return Ok(option) when option == name
  }
  let matched = [option for option in OPTIONS if option.starts_with(name)]
  if matched.len() > 1 { return Err(UsageError.Invalid(f"ambiguous option: {name} could match {matched.join(", ")}")) }
  if matched.len() == 1 { return Ok(matched[0]) }
  Ok(null)
}

pure label(option: Str) -> Str {
  if option == "--help" {
    "-h/--help"
  } else if option == "--dry-run" {
    "-n/--dry-run"
  } else if option == "--jobs" {
    "-j/--jobs"
  } else {
    "--days"
  }
}

pure parse_int(option: Str, text: Str) -> Result[Int, Error] {
  let bad = UsageError.Invalid(f"argument {label(option)}: invalid int value: '{text}'")
  let trimmed = text.trim()
  return Err(bad) unless INTEGER.matches(trimmed)
  let digits = trimmed.replace("_", with: "")
  guard let value = digits.parse_int() else {
    return Ok(if digits.starts_with("-") { -1000000000 } else { 1000000000 })
  }
  Ok(value)
}

pure parse_args(argv: List[Str]) -> Result[Parsed, Error] {
  var dry_run = false
  var days = 7
  var jobs = 4
  var dir: Str? = null
  var extra: List[Str] = []
  var only_positional = false
  var index = 0
  let helped = Parsed(help: true, dry_run: false, days: 7, jobs: 4, dir: null, extra: [])
  while index < argv.len() {
    let arg = argv[index]
    index += 1
    if !only_positional and arg == "--" {
      only_positional = true
      continue
    }
    if only_positional or !option_like(arg) {
      if dir == null { dir = arg } else { extra += [arg] }
      continue
    }
    var option = ""
    var explicit: Str? = null
    if arg.starts_with("--") {
      let pieces = arg.split("=", 1)
      guard let chosen = resolve_option(pieces[0])? else {
        extra += [arg]
        continue
      }
      option = chosen
      if pieces.len() == 2 { explicit = pieces[1] }
      if option == "--help" or option == "--dry-run" {
        if explicit != null { return Err(UsageError.Invalid(f"argument {label(option)}: ignored explicit argument '{explicit ?? ""}'")) }
      }
    } else {
      var position = 1
      var consumed = false
      while position < arg.byte_len() {
        let flag = arg[position..position + 1]
        let rest = arg[position + 1..]
        if flag == "h" { return Ok(helped) }
        if flag == "n" {
          dry_run = true
          position += 1
          continue
        }
        if flag == "j" {
          option = "--jobs"
          if rest != "" { explicit = rest }
          consumed = true
          break
        }
        extra += [f"-{arg[position..]}"]
        consumed = true
        option = ""
        break
      }
      if !consumed or option == "" { continue }
    }
    if option == "--help" { return Ok(helped) }
    if option == "--dry-run" {
      dry_run = true
      continue
    }
    var text = ""
    if explicit != null {
      text = explicit ?? ""
    } else if index >= argv.len() or option_like(argv[index]) {
      return Err(UsageError.Invalid(f"argument {label(option)}: expected one argument"))
    } else {
      text = argv[index]
      index += 1
    }
    let number = parse_int(option, text)?
    if option == "--days" { days = number } else { jobs = number }
  }
  Ok(Parsed(help: false, dry_run: dry_run, days: days, jobs: jobs, dir: dir, extra: extra))
}

proc usage_failure(message: Str) -> Int {
  eprint $USAGE.trim()
  eprint f"sweep: error: {message}"
  2
}

proc die_by(name: Str) -> Int {
  eprint "Sweep interrupted. Run it again to continue."
  match io.flush_stdout() {
    Ok(_) => {}
    Err(_) => {}
  }
  match io.flush_stderr() {
    Ok(_) => {}
    Err(_) => {}
  }
  match process.set_signal_action(name, "default") {
    Ok(_) => {}
    Err(_) => {}
  }
  match process.current_pid() {
    Ok(pid) => {
      match process.kill(pid, name) {
        Ok(_) => {}
        Err(_) => {}
      }
    }
    Err(_) => {}
  }
  128
}

proc home_directory() -> Result[Path, Error] {
  let configured = env.get("HOME") ?? ""
  let given = if configured == "" { user.current()?.home } else { Path(configured) }
  given.resolve()
}

proc sweep_locked(parsed: Parsed, root: Path, uid: Int, home: Path, skew_ms: Int, remover: proc(target: Path) -> Result[Unit, Error]) -> Result[Int, Error] {
  let device = fs.stat(home, follow_symlinks: true)?.dev
  let now_ms = time.now() + skew_ms
  let span = parsed.days * DAY_MS
  let cutoff_ms = if span > now_ms { 0 } else { now_ms - span }
  let darwin = system.uname()?.sysname == "Darwin"
  let settings = sweep_core.Settings(home: home, root: root, device: device, uid: uid, now_ms: now_ms, cutoff_ms: cutoff_ms,
                                     dry_run: parsed.dry_run, jobs: parsed.jobs, darwin: darwin)
  var failed = sweep_core.sweep_package_caches(settings)?
  eprint f"Scanning {root} for stale project caches and Git repositories"
  failed = sweep_core.sweep_root(settings, remover)? or failed
  Ok(if failed { 1 } else { 0 })
}

proc sweep_run(parsed: Parsed, skew_ms: Int, remover: proc(target: Path) -> Result[Unit, Error]) -> Result[Int, Error] {
  let uid = user.current()?.uid
  if uid == 0 { return Ok(usage_failure("run as your regular user")) }
  let home = home_directory()?
  var root = home
  if parsed.dir != null {
    let given = parsed.dir ?? ""
    let wanted = path.absolute(Path(given))?
    match fs.stat(wanted, follow_symlinks: true) {
      Ok(info) => {
        if info.kind != "dir" { return Ok(usage_failure(f"not a directory: {given}")) }
        root = wanted.resolve()?
      }
      Err(is NotFound) => { return Ok(usage_failure(f"directory does not exist: {given}")) }
      Err(failure) => { return Err(failure) }
    }
    if !sweep_core.inside_home(home, root) { return Ok(usage_failure(f"directory is outside HOME: {given}")) }
  }
  unix.signal_setup(["INT", "TERM"])?
  let held = fs.lock(home, nonblocking: true)
  match held {
    Ok(_) => {}
    Err(failure) => {
      if "os error 11" in failure.message or "os error 35" in failure.message {
        eprint f"sweep: another sweep is already using {home}"
        return Ok(1)
      }
      return Err(failure)
    }
  }
  sweep_locked(parsed, root, uid, home, skew_ms, remover)
}

## Runs the sweep command line. skew_ms moves the clock and remover deletes a staged tree; the real command passes 0 and sweep_core.plain_remove.
export proc execute(argv: List[Str], skew_ms: Int, remover: proc(target: Path) -> Result[Unit, Error]) -> Int {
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
  if parsed.days < 1 { return usage_failure("--days must be at least 1") }
  if parsed.jobs < 1 { return usage_failure("--jobs must be at least 1") }
  match sweep_run(parsed, skew_ms, remover) {
    Ok(code) => code
    Err(failure) => {
      if sweep_core.stopped(failure) { return die_by(failure.message) }
      eprint f"sweep: {failure.message}"
      1
    }
  }
}
