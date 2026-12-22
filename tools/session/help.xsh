##! The usage and help text session-inspect prints.

## The maintainer footer every owned tool shows.
export const FOOTER = """Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""

## The usage line of the program.
export const USAGE = "usage: session-inspect [-h] [--version] {inspect,handoff,scan} ..."

## The usage text of the inspect command.
export const INSPECT_USAGE = """usage: session-inspect inspect [-h] [--home HOME] [--dir DIR] [--json]
                               {claude,codex,pi,opencode,devin,antigravity,fx}
                               session_id"""

## The usage text of the handoff command.
export const HANDOFF_USAGE = """usage: session-inspect handoff [-h] [--home HOME] [--dir DIR] [--output OUTPUT]
                               {claude,codex,pi,opencode,devin,antigravity,fx}
                               session_id"""

## The usage text of the scan command.
export const SCAN_USAGE = """usage: session-inspect scan [-h] [--home HOME] --since TIME [--until TIME]
                            [--match TEXT]... {claude,codex} FILTER"""

## The full help of the program.
export const HELP = USAGE + """

Inspect or export one local coding-agent session.

positional arguments:
  {inspect,handoff,scan}
    inspect          read one session as a normalized record
    handoff          render a private Markdown draft from one session
    scan             filter the records of every session in a time window

options:
  -h, --help         show this help message and exit
  --version          show program's version number and exit

Examples:
  session-inspect inspect claude 1b2d3a7c-d195-4365-991a-90369661fb28
  session-inspect inspect codex 01a20eb5-e359-7483-93bc-e566a01039cc --json
  session-inspect inspect pi latest --dir /repo --json
  session-inspect handoff pi 01a2148f-e088-72f4-9741-9a034070601c --output ~/handoff.md
  session-inspect scan claude --since 2026-12-20T16:54:58Z --match '"is_error":true' '.timestamp'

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

## The full help of the scan command.
export const SCAN_HELP = SCAN_USAGE + """

Run a jaq filter over each transcript record in a time window, one file and
one record at a time, and print what it yields: strings raw, other values as
one line of JSON. On a host with a memory budget the scan runs in its own 4G
leaf and waits up to 10 minutes for room.

positional arguments:
  {claude,codex}   the store to read
  FILTER           jaq filter for one record; $file is the transcript's path.
                   input and inputs are refused: aggregate the output instead

options:
  -h, --help       show this help message and exit
  --home HOME      home directory holding the harness state (default: $HOME)
  --since TIME     first record time, in UTC such as 2026-12-20T16:54:58Z
  --until TIME     exclusive end time (default: no end)
  --match TEXT     read only lines whose raw JSON contains TEXT; repeat for
                   any of several. Give one whenever possible: it is far
                   cheaper than parsing

The number of transcripts read goes to stderr, so no output is not a failure.

session-inspect scan codex --since 2026-12-20T16:54:58Z '.type' | sort | uniq -c
"""

## The version text.
export const VERSION = "session-inspect 1 (source tree)\n\n" + FOOTER + "\n"
