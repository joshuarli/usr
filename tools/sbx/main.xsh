##! Constrain one command with Seatbelt (macOS); the Linux backend is out of scope.

use sbx

const USAGE = """
usage: sbx [-h] [--ro DIR] [--rw DIR] [--offline] [--no-skills] [--explain]
           ...
"""
const HELP = """
usage: sbx [-h] [--ro DIR] [--rw DIR] [--offline] [--no-skills] [--explain]
           ...

run a command inside a narrow native process sandbox

positional arguments:
  COMMAND      command and arguments after -- (default: platform shell)

options:
  -h, --help   show this help message and exit
  --version    print the name and version
  --ro DIR     additional read-only host directory (repeatable; default: none)
  --rw DIR     additional read/write host directory (repeatable; default:
               none)
  --offline    deny network access
  --no-skills  do not expose tracked usr agent skills, instructions or PR template
  --explain    print grants and native enforcement plan without executing

Examples:
  sbx --offline -- make test

Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""

proc which_bwrap() -> Str? {
  match process.which("bwrap") {
    Ok(found) => found.display()
    else => null
  }
}

proc run_cli(argv: List[Str]) -> Int {
  match sbx.parse_options(argv) {
    Err(problem) => {
      eprint $USAGE
      eprint f"sbx: error: {problem.message}"
      return 2
    }
    Ok(options) => {
      if options.help {
        print $HELP
        return 0
      }
      sbx.main_flow(options, null, null, null, which_bwrap())
    }
  }
}

exit run_cli(args)
