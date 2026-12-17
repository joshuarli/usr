##! The usage and help text session-inspect prints.

## The maintainer footer every owned tool shows.
export const FOOTER = """Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""

## The usage line of the program.
export const USAGE = "usage: session-inspect [-h] [--version] {inspect,handoff} ..."

## The usage text of the inspect command.
export const INSPECT_USAGE = """usage: session-inspect inspect [-h] [--home HOME] [--dir DIR] [--json]
                               {claude,codex,pi,opencode,devin,antigravity,fx}
                               session_id"""

## The usage text of the handoff command.
export const HANDOFF_USAGE = """usage: session-inspect handoff [-h] [--home HOME] [--dir DIR] [--output OUTPUT]
                               {claude,codex,pi,opencode,devin,antigravity,fx}
                               session_id"""

## The full help of the program.
export const HELP = USAGE + """

Inspect or export one local coding-agent session.

positional arguments:
  {inspect,handoff}
    inspect          read one session as a normalized record
    handoff          render a private Markdown draft from one session

options:
  -h, --help         show this help message and exit
  --version          show program's version number and exit

Examples:
  session-inspect inspect claude 1b2d3a7c-d195-4365-991a-90369661fb28
  session-inspect inspect codex 01a20eb5-e359-7483-93bc-e566a01039cc --json
  session-inspect inspect pi latest --dir /repo --json
  session-inspect handoff pi 01a2148f-e088-72f4-9741-9a034070601c --output ~/handoff.md

""" + FOOTER + "\n"

## The full help of the inspect command.
export const INSPECT_HELP = INSPECT_USAGE + """

Verify an exact session ID, or resolve latest in a directory, and print
ordered events, workspace, lineage and read extent.

positional arguments:
  {claude,codex,pi,opencode,devin,antigravity,fx}
  session_id            exact ID or latest

options:
  -h, --help            show this help message and exit
  --home HOME           home directory holding the harness state (default:
                        $HOME)
  --dir DIR             directory used to resolve latest (default: $PWD)
  --json                print the full normalized record

session-inspect inspect claude 1b2d3a7c-d195-4365-991a-90369661fb28 --json
"""

## The full help of the handoff command.
export const HANDOFF_HELP = HANDOFF_USAGE + """

Render the session record as a short handoff without resuming the source
agent.

positional arguments:
  {claude,codex,pi,opencode,devin,antigravity,fx}
  session_id            exact ID or latest

options:
  -h, --help            show this help message and exit
  --home HOME           home directory holding the harness state (default:
                        $HOME)
  --dir DIR             directory used to resolve latest (default: $PWD)
  --output OUTPUT       write the draft to a new private file instead of
                        stdout

session-inspect handoff pi 01a2148f-e088-72f4-9741-9a034070601c --output ~/handoff.md
"""

## The version text.
export const VERSION = "session-inspect 1 (source tree)\n\n" + FOOTER + "\n"
