##! What the status, context and report commands print from the recorded state.

use decision
use state
use value

const SAFE = rx"^[A-Za-z0-9_@%+=:,./-]+$"
const OUTCOMES = ["better", "worse", "equivalent", "inconclusive", "invalid", "interrupted"]

pure strip_zeros(text: Str) -> Str {
  var found = text
  while found.ends_with("0") { found = found.byte_slice(0, found.byte_len() - 1) }
  found
}

## A number as Python's %.6g writes it: six significant digits, no trailing zeros, an exponent beyond 1e-4 and 1e6.
export pure general(number: Float) -> Str {
  if number == 0.0 { return "0" }
  let negative = number < 0.0
  var scaled = if negative { -number } else { number }
  var exponent = 0
  while scaled >= 10.0 {
    scaled = scaled / 10.0
    exponent += 1
  }
  while scaled < 1.0 {
    scaled = scaled * 10.0
    exponent -= 1
  }
  var digits = (scaled * 100000.0).round() ?? 100000
  if digits >= 1000000 {
    digits = digits / 10
    exponent += 1
  }
  let text = f"{digits}"
  var shown = ""
  if exponent < -4 or exponent >= 6 {
    let tail = strip_zeros(text[1..6])
    let mantissa = if tail == "" { text[0..1] } else { text[0..1] + "." + tail }
    let sign = if exponent < 0 { "-" } else { "+" }
    let size = if exponent < 0 { -exponent } else { exponent }
    shown = mantissa + "e" + sign + (if size < 10 { f"0{size}" } else { f"{size}" })
  } else if exponent >= 0 {
    let whole = text[0..exponent + 1]
    let tail = strip_zeros(text[exponent + 1..6])
    shown = if tail == "" { whole } else { whole + "." + tail }
  } else {
    let zeros = [ "0" for step in range(0, -exponent - 1) ].join(separator: "")
    shown = "0." + zeros + strip_zeros(text)
  }
  if negative { "-" + shown } else { shown }
}

## A word quoted for a POSIX shell as shlex.quote does.
export pure quoted(text: Str) -> Str {
  if text == "" { return "''" }
  if SAFE.matches(text) { return text }
  "'" + text.replace("'", with: "'\"'\"'") + "'"
}

## The machine-readable summary of the state.
export proc summary(current: state.State) -> Any {
  var counts: Map[Int] = {}
  for kind in OUTCOMES {
    counts = counts.set(kind, [item for item in current.attempts if item.result == kind].len())
  }
  let found: Any = {schema: current.schema, experiment: current.experiment, objective: current.objective, definition: current.definition,
                    accepted: current.accepted, contract_digest: current.contract_digest, next_attempt: current.next_attempt,
                    pending: current.pending, worktrees: current.worktrees, leaked_pgids: current.leaked_pgids,
                    contract_changes: current.contract_changes, attempts: current.attempts, results: counts}
  found
}

pure detail_text(found: decision.Detail?) -> Str {
  match found {
    null => ""
    else => {
      let metric = found ?? decision.Detail(name: "", unit: "", direction: "", kind: "", source: "", accepted_median: 0.0, candidate_median: 0.0,
                                           change: 0.0, relative_change: null, improvement: 0.0, threshold: 0.0, improvement_interval: [],
                                           equivalent_within: 0.0)
      f"; {metric.name} {general(metric.accepted_median)} -> {general(metric.candidate_median)} {metric.unit}"
    }
  }
}

## A factual brief for continuing the experiment: where it stands and the next commands.
export pure context_text(current: state.State) -> Str {
  let definition = quoted(if current.definition == "" { "experiment.json" } else { current.definition })
  let shown = if current.definition == "" { "experiment.json" } else { current.definition }
  var lines = ["# Experiment " + current.experiment, "", current.objective, "", f"- Definition: `{shown}`",
               f"- Accepted revision: `{current.accepted.revision}`", f"- Accepted ref: `{current.accepted.ref}`",
               f"- Contract digest: `{if current.contract_digest == "" { "unknown" } else { current.contract_digest }}`",
               f"- Attempts: {current.attempts.len()}"]
  if let pending = current.pending {
    lines = lines + ["", "## Pending operation", "", f"- Run {pending.run} attempt {pending.attempt} started at {pending.started_at}",
                     "- If it has no result, the next `experiment run` records it as interrupted and keeps its candidate."]
  }
  if !current.attempts.is_empty() {
    lines = lines + ["", "## Recent attempts", ""]
    let count = current.attempts.len()
    for attempt in current.attempts[if count > 8 { count - 8 } else { 0 }..count] {
      let failure = match attempt.error {
        null => ""
        else => "; " + (attempt.error ?? "")
      }
      lines = lines + [f"- {attempt.attempt}: {attempt.result} — {attempt.hypothesis}{detail_text(attempt.metric)}{failure}",
                       "  candidate `" + (attempt.candidate_commit ?? "none") + "`, patch `" + (attempt.patch ?? "none") + "`"]
    }
  }
  lines = lines + ["", "## Continue", "",
                   "- A candidate is the working tree on top of the checkout's `HEAD`, which must be the accepted revision or descend from it.",
                   "- Move the checkout onto the accepted revision before editing, and again after every better result; Git refuses if an uncommitted edit conflicts with it:",
                   "  `git add -A && git checkout --detach " + current.accepted.ref + "`",
                   "- Edit the working tree, then run `experiment run --definition " + definition + " --hypothesis \"...\"`.",
                   "- Inspect the accepted implementation in a separate worktree:",
                   "  `git worktree add --detach .work/accepted-ref " + current.accepted.ref + "`",
                   "- Rejected candidates remain reachable through their refs and patches.",
                   "- A deliberate evaluator or corpus change uses `experiment baseline --definition " + definition + " --revision <revision>` before the next candidate."]
  lines.join(separator: "\n") + "\n"
}

## The recorded attempts rendered as a Markdown report.
export proc report_markdown(current: state.State) -> Result[Str, Error] {
  let shown = if current.definition == "" { "experiment.json" } else { current.definition }
  var lines = ["# Experiment report: " + current.experiment, "", current.objective, "", f"- Definition: `{shown}`",
               f"- Accepted revision: `{current.accepted.revision}`",
               f"- Contract digest: `{if current.contract_digest == "" { "unknown" } else { current.contract_digest }}`", ""]
  if current.attempts.is_empty() { lines = lines + ["No attempts recorded."] }
  for attempt in current.attempts {
    lines = lines + [f"## Attempt {attempt.attempt}: {attempt.result}", "", attempt.hypothesis]
    if let metric = attempt.metric {
      lines = lines + ["", f"- {metric.name}: {general(metric.accepted_median)} -> {general(metric.candidate_median)} {metric.unit}",
                       f"- improvement interval: {general(metric.improvement_interval[0])} .. {general(metric.improvement_interval[1])}",
                       f"- threshold: {general(metric.threshold)}"]
    }
    if !attempt.constraint_violations.is_empty() {
      lines = lines + ["- constraint violations: `" + value.canonical(attempt.constraint_violations)? + "`"]
    }
    if let failure = attempt.error { lines = lines + ["- error: " + failure] }
    lines = lines + ["- candidate: `" + (attempt.candidate_commit ?? "none") + "`", ""]
  }
  Ok(lines.join(separator: "\n").trim() + "\n")
}
