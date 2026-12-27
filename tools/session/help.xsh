##! The usage and help text session-inspect prints.

## The maintainer footer every owned tool shows.
export const FOOTER = """Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""

## The usage line of the program.
export const USAGE = "usage: session-inspect [-h] [--version] {inspect,handoff,scan,cost} ..."

## The usage text of the inspect command.
export const INSPECT_USAGE = """usage: session-inspect inspect [-h] [--home HOME] [--dir DIR] [--json]
                               {claude,codex,pi,opencode,devin,antigravity,fx,xfx,xd}
                               session_id"""

## The usage text of the handoff command.
export const HANDOFF_USAGE = """usage: session-inspect handoff [-h] [--home HOME] [--dir DIR] [--output OUTPUT]
                               {claude,codex,pi,opencode,devin,antigravity,fx,xfx}
                               session_id"""

## The usage text of the scan command.
export const SCAN_USAGE = """usage: session-inspect scan [-h] [--home HOME] --since TIME [--until TIME]
                            [--match TEXT]... {claude,codex,pi,xfx} FILTER"""

## The usage text of the cost command.
export const COST_USAGE = """usage: session-inspect cost [-h] [--home HOME] --since TIME [--until TIME] [--json]
                            {claude,codex,pi,xfx}"""

## The full help of the program.
export const HELP = USAGE + """

Inspect or export one local coding-agent session.

positional arguments:
  {inspect,handoff,scan,cost}
    inspect          read one session as a normalized record
    handoff          render a private Markdown draft from one session
    scan             filter the records of every session in a time window
    cost             show which sessions and subagents spent the tokens

options:
  -h, --help         show this help message and exit
  --version          show program's version number and exit

Examples:
  session-inspect inspect claude 1b2d3a7c-d195-4365-991a-90369661fb28
  session-inspect inspect codex 01a20eb5-e359-7483-93bc-e566a01039cc --json
  session-inspect inspect pi latest --dir /repo --json
  session-inspect inspect xfx latest --dir /repo --json
  session-inspect handoff pi 01a2148f-e088-72f4-9741-9a034070601c --output ~/handoff.md
  session-inspect scan claude --since 2026-12-20T16:54:58Z --match '"is_error":true' '.timestamp'
  session-inspect cost claude --since 2026-12-21T00:00:00Z
  session-inspect cost codex --since 2026-12-21T00:00:00Z

""" + FOOTER + "\n"

## The full help of the inspect command.
export const INSPECT_HELP = INSPECT_USAGE + """

Verify an exact session ID, or resolve latest in a directory, and print
ordered events, workspace, lineage and read extent.

positional arguments:
  {claude,codex,pi,opencode,devin,antigravity,fx,xfx,xd}
  session_id            exact ID or latest; xd reads a task view and needs an
                        exact task ID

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
  {claude,codex,pi,opencode,devin,antigravity,fx,xfx}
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
one record at a time for Claude, Codex and Pi, and print what it yields:
strings raw, other values as one line of JSON. For XFX it validates each
session.observe/v1 document in the store and filters the selected documents in
one batch, so memory follows the store. On a host with a memory budget the
scan runs in its own 4G leaf and waits up to 10 minutes for room.

positional arguments:
  {claude,codex,pi,xfx}
                   the store to read; xfx reads session.observe/v1 documents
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

## The full help of the cost command.
export const COST_HELP = COST_USAGE + """

Show where the tokens of Claude Code, Codex, Pi and XFX sessions went, grouped
by model. It reads transcripts only: no request, no quota. Codex, Pi and XFX
reports count each model request once and keep missing token fields unknown,
never zero.

A share is weighted by price relative to one uncached input token: 5-minute
cache write 1.25, 1-hour cache write 2, cache read 0.1, output 5. These are
assumed list-price ratios, not a bill. Models are never added together.

columns:
  share      part of this model's weighted total
  calls      model calls, each counted once
  context    average input tokens per call, cached or not
  written, read, output
             cache-write, cache-read and output tokens
  >200k      calls with more than 200,000 input tokens
  waits      calls that did nothing but Poll
  rewrites   calls after the first that wrote more than 40,000 cache tokens

positional arguments:
  {claude,codex,pi,xfx}  the store to read

options:
  -h, --help       show this help message and exit
  --home HOME      home directory holding the harness state (default: $HOME)
  --since TIME     first call time, in UTC such as 2026-12-21T00:00:00Z
  --until TIME     exclusive end time (default: no end)
  --json           print the exact counts, weights and transcript paths

session-inspect cost claude --since 2026-12-21T00:00:00Z
session-inspect cost codex --since 2026-12-21T00:00:00Z
"""

const VERSION = "session-inspect 1 (source tree)\n"

## The text of --version; the maintainer footer follows it on a terminal.
export pure version_text(terminal: Bool) -> Str {
  if terminal { VERSION + "\n" + FOOTER + "\n" } else { VERSION }
}
