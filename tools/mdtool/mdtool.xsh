##! Native mdtool command line. The installed launcher still uses Python.

use cli_options
use selftest
use anchors_cli as anchors
use links_cli as links
use context_audits
use aggregate_check

const VERSION = "0.1.0"
const FOOTER = """Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""

const USAGE = """usage: mdtool [-h] [--version] [--root ROOT] [--untracked] [--since REV]
              [--json] [--verbose] [--ignore CODE] [--quiet] [--label LABEL]
              [--code] [--max-lines MAX_LINES]
              [COMMAND] [PATH ...]"""
const OPTIONS = """Read-only audit of Markdown, MDX, reStructuredText, and code that depends on those docs.

Options:
  -h, --help         print help and exit
  --version          print the name and version; on a terminal also the maintainer footer
  --root ROOT        repository root (default: Git top level or current directory)
  --untracked        include untracked, non-ignored files
  --since REV        drop findings already present at REV, without checkout
  --json             one JSON object per finding (mutually exclusive with --verbose)
  --verbose          one text finding per line (mutually exclusive with --json)
  --ignore CODE      drop a finding code; repeatable
  --quiet            suppress the summary line
  --label LABEL      extra pointer labels (pointers and check only)
  --code             include fenced code (dups and check only)
  --max-lines LIMIT  AGENTS.md line limit (router and check only)"""
const EXAMPLES = """Examples:
  mdtool
  mdtool check docs/
  mdtool check --since HEAD
  mdtool links README.md
  mdtool anchors docs/router.md
  mdtool refs --json
  mdtool consumers skills/mine/SKILL.md
  mdtool pointers docs/
  mdtool dups docs/
  mdtool router docs/
  mdtool commands
  mdtool selftest
  mdtool version    # or mdtool --version
Full reference: mdtool -h
Exit status is 0 for no errors, 1 for error findings, and 2 for usage, root, or Git failure."""

proc show_help() {
  let text = USAGE + "\n\n" + OPTIONS + "\n\nCommands:\n" + cli_options.command_help() + "\n\n" + EXAMPLES + "\n\n" + FOOTER
  print $text
}

proc dispatch(opts: cli_options.Options) -> Result[Int, Error] {
  if opts.help {
    show_help()
    return Ok(0)
  }
  if opts.version or opts.command == "version" {
    print f"mdtool {VERSION} (source tree)"
    if unix.isatty(1) { print f"\n{FOOTER}" }
    return Ok(0)
  }
  if opts.command == "commands" {
    print cli_options.commands().join("\n")
    return Ok(0)
  }
  if opts.command == "selftest" {
    return Ok(selftest.smoke())
  }
  if opts.command == "anchors" {
    anchors.execute(opts)?
    return Ok(0)
  }
  if opts.command in ["links", "dups"] {
    return links.execute(opts)
  }
  if opts.command in ["consumers", "router", "pointers", "refs"] { return context_audits.execute(opts) }
  if opts.command == "check" { return aggregate_check.execute(opts) }
  # The branch remains additive. Adapters join this table as they qualify.
  Err(cli_options.UsageError.Invalid(f"native {opts.command} is not implemented in this draft"))
}

match cli_options.parse(args) {
  Err(error) => {
    eprint f"{USAGE}\nmdtool: error: {error.message}"
    exit 2
  }
  Ok(opts) => {
    match dispatch(opts) {
      Ok(code) => exit code
      Err(error) => {
        eprint f"mdtool: {error.message}"
        exit 2
      }
    }
  }
}
