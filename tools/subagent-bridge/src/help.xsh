##! The help of the subagent-bridge command.

use commands
use policy_data as data

type Topic = {name: Str, usage: Str, description: Str, details: List[Str], example: Str}
type Method = {name: Str, description: Str, details: List[Str], example: Str}

const FOOTER = """
Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""
const ENVIRONMENT = """
Environment (unset by default):
  USR_NATIVE_PARENT  Any nonempty value forbids every bridge command. Managed
    native-only harness shims set this marker and preserve an inherited value.
  USR_DEVIN_NATIVE=1, nonempty DEVIN_SESSION_ID, or AI_AGENT=devin_<session>_agent
    with a nonempty session name impose the same complete ban.
  USR_DELEGATION=native  Disable bridge workers and provider probes, including
    status because it may advance fallback. MCP advertises no tools. Use native
    subagents; inspect, watch and cancel remain available for bridge recovery.
    With the global harnesses.json bridge switch enabled, scope and campaign
    bookkeeping and owner hello/jobs/status/command/interrupt remain available.
  Native parent restrictions take precedence over recovery and worker roles.
"""
const TOPICS: List[Topic] = [
  Topic(name: "policy", usage: "policy", description: "Print the approved routing policy as JSON.",
        details: [],
        example: "policy"),
  Topic(name: "mcp", usage: "mcp [--repo DIR]...", description: "Serve the MCP bridge.",
        details: ["--repo DIR  Register an owner for DIR; may be repeated."],
        example: "mcp --repo /work/project"),
  Topic(name: "scope-check", usage: "scope-check CWD SCOPE_JSON_FILE [BRANCH]", description: "Check a lane the bridge did not admit, such as a native expert subagent, against a scope: changed and out-of-scope paths since base_revision and whether HEAD stayed on the lane. Exits 1 when the lane is out of scope.",
        details: ["CWD  Lane worktree root (required).",
                  "SCOPE_JSON_FILE  Scope JSON with base_revision and writable_paths (required).",
                  "BRANCH  Lane branch HEAD must stay on (default: the current branch).",
                  "--register TITLE  Record a native lane; scope-check --lane ID checks it from its repository."],
        example: "scope-check /work/project/.work/wt/lane scope.json lane/name"),
  Topic(name: "claude-agent-guard", usage: "claude-agent-guard", description: "Claude Code PreToolUse hook for the Agent tool: read the event on stdin and deny a native sonnet lane while a bridge route is available. A check still running after 10 seconds denies too. A failed check exits 1, which Claude Code does not treat as a denial.",
        details: [],
        example: "claude-agent-guard < event.json"),
  Topic(name: "inspect", usage: "inspect PATH SESSION_ID", description: "Print a session snapshot as JSON.",
        details: ["PATH  Repository, primary checkout, or the session's own worktree path (required).",
                  "SESSION_ID  Worker session ID (required)."],
        example: "inspect /work/project usrw_12345678-1234-1234-1234-123456789abc"),
  Topic(name: "watch", usage: "watch [--state] ROOT SESSION_ID [IDLE_MINUTES]", description: "Watch a session until it finishes or needs attention.",
        details: ["--state  Print state only; cannot be combined with IDLE_MINUTES.",
                  "ROOT  Repository, primary checkout, or the session's own worktree path (required).",
                  "SESSION_ID  Worker session ID (required).",
                  "IDLE_MINUTES  Idle threshold in minutes (default: 45).",
                  "Exit codes: 0 finished, 2 stalled, 3 exited without a terminal result, 4 uninspectable, 5 pending question (prints the question ID, reason, and reply command)."],
        example: "watch /work/project usrw_12345678-1234-1234-1234-123456789abc 45"),
  Topic(name: "campaign wait", usage: "campaign wait [--timeout DURATION] [ROOT...]", description: "Wait for unacknowledged sessions needing attention.",
        details: ["--timeout DURATION  Timeout in seconds, or with s, m, or h suffix (default: no timeout).",
                  "ROOT  Repository roots, repeated; defaults to WORKER_CAMPAIGN_ROOTS (colon-separated).",
                  "--  End options."],
        example: "campaign wait --timeout 5m /work/project"),
  Topic(name: "campaign ack", usage: "campaign ack ID...", description: "Acknowledge sessions in campaign state.",
        details: ["ID  Session ID (required, repeated).",
                  "XDG_STATE_HOME  State directory; defaults to HOME/.local/state."],
        example: "campaign ack usrw_12345678-1234-1234-1234-123456789abc"),
  Topic(name: "campaign list", usage: "campaign list [--json] [ROOT...]", description: "List campaign sessions.",
        details: ["--json  Print JSON snapshots.",
                  "ROOT  Repository roots, repeated; defaults to WORKER_CAMPAIGN_ROOTS (colon-separated)."],
        example: "campaign list --json /work/project"),
  Topic(name: "xd-run", usage: "xd-run CWD TITLE TIER SCOPE_JSON_FILE BRIEF_FILE [--store PATH] [--xfx-src DIR] [--xd-src DIR]", description: "Opt-in durable XFX worker: admit a scoped lane on the XFX xd driver behind xfx-worker, claim its worktree lease, run one xd owner drive call and record the Report. Refuses unless xfx-worker, xfx and opencode-go are enabled. The XFX and XD source checkouts are required.",
        details: ["CWD  Existing clean, separate worktree root under <repo>/.work/wt/<name> (required).",
                  "TITLE  Short task title (required).", "TIER  scout, mechanic, worker or expert (required).",
                  "SCOPE_JSON_FILE  Scope JSON with base_revision, writable_paths, acceptance_proof, attempt_limit and stop_on (required).",
                  "BRIEF_FILE  Path to task brief text file (required).",
                  "--store PATH  XD SQLite store; defaults to $XD_STATE_HOME/fleet.sqlite, $XDG_STATE_HOME/xd/fleet.sqlite or $HOME/.local/state/xd/fleet.sqlite.",
                  "--xfx-src DIR  XFX checkout with integrations/xd/src/xd_driver.xsh (or XFX_SRC).",
                  "--xd-src DIR  XD checkout with xd/runtime.xsh (or XD_SRC)."],
        example: "xd-run /work/project/.work/wt/lane Lane worker scope.json brief.txt --store /work/state/fleet.sqlite --xfx-src /work/xfx --xd-src /work/xd"),
  Topic(name: "xd-drive", usage: "xd-drive CWD SESSION_ID [--store PATH] [--xfx-src DIR] [--xd-src DIR]", description: "Run another drive call of an existing durable XD lane, reconciling its store and recording the Report in the session record and receipt.",
        details: ["CWD  Repository primary checkout or the session's own worktree (required).",
                  "SESSION_ID  Worker session ID returned by xd-run (required).",
                  "--store PATH  Must match the session's recorded XD store when given.",
                  "--xfx-src DIR  XFX checkout with integrations/xd/src/xd_driver.xsh (or XFX_SRC).",
                  "--xd-src DIR  XD checkout with xd/runtime.xsh (or XD_SRC)."],
        example: "xd-drive /work/project usrw_12345678-1234-1234-1234-123456789abc --xfx-src /work/xfx --xd-src /work/xd"),
]
const OWNER = ["--repo DIR  Repository path (required).", "--owner ID  Owner ID (required).", "--timeout MS  Positive timeout in milliseconds (default: 10000)."]
const TARGET = ["--job ID, --job-id ID  Job ID (required).", "--run ID, --run-id ID  Run ID (required).",
                "--generation N, --owner-generation N  Owner generation, positive integer (required)."]
const COMMAND = "--command ID, --command-id ID  Command ID (required)."
const A_RUN = " --job usrw_12345678-1234-1234-1234-123456789abc --run run_123456789abcdef0123456789abcdef0 --generation 1"
let METHODS: List[Method] = [
  Method(name: "hello", description: "Read owner capabilities.", details: [], example: ""),
  Method(name: "jobs", description: "List owner jobs.", details: [], example: ""),
  Method(name: "status", description: "Read a job's status.", details: TARGET, example: A_RUN),
  Method(name: "steer", description: "Steer a running job.", details: [@TARGET, COMMAND, "--note TEXT or --note-file PATH  Steering note (one required)."],
         example: f"{A_RUN} --command cmd1 --note 'Focus on tests'"),
  Method(name: "interrupt", description: "Interrupt a running job.", details: [@TARGET, COMMAND], example: f"{A_RUN} --command cmd1"),
  Method(name: "resume", description: "Resume a job with feedback.", details: [@TARGET, COMMAND, "--feedback TEXT or --feedback-file PATH  Feedback (one required)."],
         example: f"{A_RUN} --command cmd1 --feedback 'Fix the test'"),
  Method(name: "command", description: "Read a command receipt.", details: [COMMAND], example: " --command cmd1"),
]

pure owner_topic(method: Method) -> Topic {
  let name = f"owner {method.name}"
  Topic(name:, usage: f"{name} --repo DIR --owner ID [options]", description: method.description, details: OWNER + method.details,
        example: f"{name} --repo /work/project --owner 12345678-1234-1234-1234-123456789abc{method.example}")
}

pure worker_topic(command: commands.WorkerCommand, switches: List[data.SwitchState]) -> Topic {
  Topic(name: command.cli, usage: f"{command.cli}|{commands.tool_of(command)} {commands.operands(command)}", description: commands.described(command, switches),
        details: commands.details(command), example: command.example)
}

pure block(topic: Topic) -> Str {
  let details = if topic.details == [] { "Options: none." } else { topic.details.join("\n  ") }
  f"usage: subagent-bridge {topic.usage}\n{topic.description}\n  {details}"
}

pure page(topics: List[Topic]) -> Str {
  [block(topic) for topic in topics].join("\n\n")
}

pure examples(topics: List[Topic]) -> Str {
  "Examples:\n" + [f"  subagent-bridge {topic.example}" for topic in topics].join("\n")
}

## The help of one command or group of commands, or null when there is none.
export pure of_words(words: List[Str], switches: List[data.SwitchState]) -> Str? {
  let named = words.join(" ")
  let command = commands.of_word(named)
  let name = if command == null { named } else { command.cli }
  let topics = [topic for topic in every_topic(switches) if topic.name == name or topic.name.starts_with(f"{name} ")]
  return null when topics == []
  f"Options:\n  -h, --help  Show this help.\n\n{page(topics)}\n\n{examples(topics)}\n\nSee subagent-bridge -h for the complete reference.\n"
}

pure every_topic(switches: List[data.SwitchState]) -> List[Topic] {
  [@TOPICS, @[owner_topic(method) for method in METHODS], @[worker_topic(command, switches) for command in commands.COMMANDS]]
}

## The complete reference.
export pure reference(switches: List[data.SwitchState]) -> Str {
  let topics = every_topic(switches)
  let heading = "usage: subagent-bridge COMMAND [ARGS...]\n\nDelegate and coordinate scoped worker sessions.\n\nOptions:\n  -h, --help  Show this reference.\n  --version   Print the name and version."
  [heading, page(topics), ENVIRONMENT.trim(), examples(topics), FOOTER.trim()].join("\n\n") + "\n"
}
