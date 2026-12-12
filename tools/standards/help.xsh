##! Render standards command help.

## Commands in help order.
export const COMMANDS = ["select", "gate", "explain", "list", "check", "manifest", "hook"]
const USAGE: Map[Str] = {
  select: " [--base REV | --tree] [--json] [FILE ...]",
  explain: " FILE [FILE ...]",
  gate: " --base REV [--json]",
  list: " [--json]",
  manifest: " [--check] [--out FILE]",
}
const SUMMARY: Map[Str] = {
  select: "Print the standards a change, tree, or file list triggers.",
  gate: "Select standards from commits since --base and prepare a reviewer worktree with the diff, those standards and a brief.",
  explain: "Show how every trigger evaluates for each file.",
  list: "Print every standard.",
  check: "Validate every standard and its examples.",
  manifest: "Write the trigger manifest that usr-hook verifies by content digest before answering the hook natively.",
  hook: "Read a Claude Code or Codex PostToolUse event on stdin and announce standards the edited files trigger, once per session.",
}
const EXAMPLES: Map[List[Str]] = {
  select: ["", " --base origin/main --json", " --tree", " tools/cli.py"],
  gate: [" --base origin/main", " --base @{upstream} --json"],
  explain: [" tools/cli.py"],
  list: [" --json"],
  check: [""],
  manifest: ["", " --check"],
  hook: [" < post-tool-use.json"],
}
const FOOTER = r"""Exit status: 0 success (selecting nothing is success), 1 invalid standards from check, 2 usage or operational error; killed by SIGINT or SIGTERM when interrupted (130 or 143 in a shell).
Ctrl-C stops at once. Only hook state and gate worktrees are written; an interrupted gate removes its worktree, so re-running is always safe.

Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""

## Return the synopsis without the usage prefix.
export proc usage(command: Str) -> Str {
  return "standards [-h] [--dir DIR] COMMAND ..." when command == ""
  f"standards {command} [-h]" + (USAGE.get(command) ?? "")
}

proc option(name: Str, detail: Str, top: Bool) -> Str {
  let padded = name + "                       "
  let width = if top { 23 } else { 12 }
  "  " + padded[0..width] + detail
}

## Print top-level or command-specific help with the installed paths.
export proc show(command: Str, directory: Path, output: Path) {
  let top = command == ""
  print f"usage: {usage(command)}\n"
  if top {
    print "Select the coding standards that apply to a change or a tree.\n\nOptions:"
    print option("--dir DIR", f"standards directory (default: {directory})", true)
  }
  for name in COMMANDS {
    if !top and command != name { continue }
    if top {
      print f"\n{usage(name)}\n  {SUMMARY[name]}"
    } else {
      print SUMMARY[name]
      if name in ["select", "explain"] {
        print "\npositional arguments:"
        print option("FILE", if name == "select" { "match these whole files instead of the Git diff" } else { "files to evaluate in full" }, false)
      }
      print "\noptions:\n  -h, --help  show this help message and exit"
    }
    if name == "select" {
      print option("--base REV", "diff the working tree against REV instead of HEAD; untracked files always count", top)
      print option("--tree", "match every tracked and untracked non-ignored file in full, reporting the first matching file per standard", top)
    }
    if name == "gate" {
      print option("--base REV", "review commits from the merge base of REV and HEAD; uncommitted work is not reviewed", top)
      print option("--json", "print a JSON object", top)
    }
    if name in ["select", "list"] { print option("--json", "print a JSON array", top) }
    if top and name == "select" { print option("FILE", "match these whole files instead of the Git diff", true) }
    if top and name == "explain" { print option("FILE", "files to evaluate in full", true) }
    if name == "manifest" {
      print option("--check", "exit 1 instead of writing when the manifest is stale", top)
      print option("--out FILE", f"manifest file (default: {output})", top)
    }
    if !top { print "" }
    let prefix = if top { "  " } else { "" }
    for suffix in EXAMPLES[name] { print f"{prefix}example: standards {name}{suffix}" }
  }
  if top { print f"\n{FOOTER}" }
}
