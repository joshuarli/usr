##! Render sync task states in Python sync's human and JSON report formats.

## One reported task.
export type TaskLine = {name: Str, state: Str, detail: Str}

const APPLY_STATES = ["failed", "blocked", "applied", "current", "tolerated", "login"]
const PLAN_STATES = ["conflict", "apply", "check", "current", "login", "warn"]
const UNHEALTHY = ["conflict", "failed", "blocked"]
const DOCTOR_UNHEALTHY = ["conflict", "apply", "failed", "blocked"]
const QUIET = ["current", "check"]
const HIDDEN = ["current", "check", "applied"]
const LABELS: Map[Str] = {current: "current", check: "checked", apply: "to apply", conflict: "conflict",
                          applied: "applied", failed: "failed", blocked: "blocked", tolerated: "tolerated",
                          login: "signed out", warn: "warning", skipped: "skipped"}
const COLORS: Map[Str] = {conflict: "31", failed: "31", blocked: "33", tolerated: "2", apply: "33",
                          applied: "32", current: "2", check: "2", login: "33", warn: "33", skipped: "2"}
const DETAIL_PREFIXES = ["LINK:", "CONFLICT:", "PRUNE:"]

## One state and how many tasks are in it.
export type Tally = {state: Str, count: Int}

## The states a command reports, in display order.
export pure states_for(command: Str) -> List[Str] {
  if command in ["apply", "tools", "links", "bridge"] { APPLY_STATES } else { PLAN_STATES }
}

## Count lines per state, the given states first.
export pure counts(lines: List[TaskLine], states: List[Str]) -> List[Tally] {
  var order = states
  for line in lines {
    if line.state not in order { order = order.push(line.state) }
  }
  [Tally(state: state, count: [line for line in lines if line.state == state].len()) for state in order]
}

## Wrap text in an ANSI color code when color is on.
export pure paint(text: Str, code: Str, color: Bool) -> Str {
  if color { f"\u{1b}[{code}m{text}\u{1b}[0m" } else { text }
}

## Pad text with spaces to a character width.
export pure pad(text: Str, width: Int) -> Str {
  var padded = text
  var length = text.count_chars()
  while length < width {
    padded += " "
    length += 1
  }
  padded
}

## The one-line summary of a tally.
export pure summary(tally: List[Tally], color: Bool) -> Str {
  var parts: List[Str] = []
  var settled = 0
  for item in tally {
    if item.state in QUIET {
      settled += item.count
    } else if item.count > 0 {
      let plural = if item.state == "conflict" and item.count != 1 { "s" } else { "" }
      parts = parts.push(paint(f"{item.count} {LABELS.get(item.state) ?? item.state}{plural}", COLORS.get(item.state) ?? "0", color))
    }
  }
  if settled > 0 { parts = parts.push(f"{settled} up to date") }
  if parts.len() == 0 { "nothing to do" } else { parts.join(separator: " · ") }
}

## Whether a tally holds no state the command treats as unhealthy.
export pure healthy(tally: List[Tally], command: Str) -> Bool {
  let unhealthy = if command == "doctor" { DOCTOR_UNHEALTHY } else { UNHEALTHY }
  [item for item in tally if item.state in unhealthy and item.count > 0].len() == 0
}

## The detail rows for the lines a report shows.
export pure rows(lines: List[TaskLine], show_all: Bool, color: Bool) -> List[Str] {
  format_rows([line for line in lines if show_all or line.state not in HIDDEN], color)
}

pure format_rows(shown: List[TaskLine], color: Bool) -> List[Str] {
  var width = 0
  for line in shown {
    if line.name.count_chars() > width { width = line.name.count_chars() }
  }
  var out: List[Str] = []
  for line in shown {
    let conflicts = [part for part in line.detail.split("; ") if part.starts_with("CONFLICT:")]
    # One conflict refuses every link, so a failed run names the conflicts and not the hundreds of links it left alone.
    let refused = line.state in ["failed", "tolerated"] and conflicts.len() > 0
    let details = if refused { conflicts } else { [part for part in line.detail.split("; ") if [prefix for prefix in DETAIL_PREFIXES if part.starts_with(prefix)].len() > 0] }
    let plural = if details.len() != 1 { "s" } else { "" }
    let head = if details.len() == 0 { line.detail } else if refused { f"{details.len()} conflict{plural}, no link was changed" } else { f"{details.len()} change{plural}" }
    out = out.push(f"  {paint(pad(line.state, 8), COLORS.get(line.state) ?? "0", color)}  {pad(line.name, width)}  {head}")
    for part in details {
      out = out.push(f"  {pad("", 8)}  {pad("", width)}  {part}")
    }
  }
  out
}

## Whether standard output takes color.
export proc color_output() -> Result[Bool, Error] {
  Ok(unix.isatty(1) and env.get("NO_COLOR") is Err(_) and env.get_or("TERM", "")? != "dumb")
}

## Print the human report.
export proc render(command: Str, host: Str, lines: List[TaskLine], show_all: Bool) -> Result[Unit, Error] {
  let color = color_output()?
  let tally = counts(lines, states_for(command))
  print f"{paint(f"sync {command}", "1", color)}  {host}"
  let versions = command in ["plan", "doctor"]
  let shown = [line for line in lines if show_all or line.state not in HIDDEN or
               (versions and line.name in ["tool:claude", "tool:codex", "tool:opencode", "tool:xfx"])]
  for row in format_rows(shown, color) {
    print $row
  }
  let mark = if healthy(tally, command) { paint("✓", "32", color) } else { paint("✗", "31", color) }
  print f"  {mark} {summary(tally, color)}"
  Ok()
}

## Print the JSON report.
export proc render_json(command: Str, host: Str, lines: List[TaskLine]) -> Result[Unit, Error] {
  var tally: Map[Int] = {}
  for item in counts(lines, states_for(command)) {
    tally = tally.set(item.state, item.count)
  }
  print (json.encode({schema: 1, command: command, host: host, tasks: lines, counts: tally})?)
  Ok()
}

## The short host name sync reports.
export proc host() -> Result[Str, Error] {
  Ok(system.hostname()?.split(".")[0])
}
