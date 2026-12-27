##! Generic deploy-rollout watcher (shell tier, no model).
##!
##! Copy into the target repo's scratch dir (.work/tmp/), edit CONFIG below,
##! run once to seed a silent baseline (xsh deploy_watch.xsh), then schedule it
##! every 10-15 minutes (e.g. OpenCode automation, shell action). Sends a macOS
##! notification on transitions only. State lives next to this script as
##! deploy-watch-state.json. Requires: xsh, pup (Datadog CLI, authenticated),
##! gh, osascript (macOS). Exits 1 when any source failed.
##!
##! Covers: per-group traffic silence + decay vs seeded baseline, gated-PR
##! state guards, pin containment in a deploy branch, and watcher
##! self-health (a failing pup/gh must surface as "watch blind", not silence).
##! Downstream-consumer probes fit the same QUERIES shape, e.g. group
##! sentry.events.symbolicator.status_code by {status_code} with groups
##! ["200", "503", "401"]; interpret "quiet" per group (the 200s going quiet
##! is an outage, the 401s going quiet is health).

type Query = {label: Str, query: Str, group: Str, groups: List[Str]}
type Guard = {repo: Str, number: Int, label: Str}
type Pin = {repo: Str, sha: Str, label: Str, branch: Str = "HEAD"}

# --- EDIT ME -------------------------------------------------------------
# Each query: metric counted per group tag value ("by {group}.as_count()").
const QUERIES: List[Query] = [
  {
    label: "system-token fallback reads",
    query: "sum:sentry.options.store.get.count{source:store AND key:sentry:system-token} by {region}.as_count()",
    group: "region",
    groups: ["us", "de", "s4s2", "control", "geico", "goldmansachs", "ly"],
  },
]
# PRs whose state change must ping immediately (gate guards).
const GUARDS: List[Guard] = [
  {repo: "getsentry/sentry", number: 135022, label: "sentry#135022 store guard"},
]
# Required commits that must be ancestors of a deploy branch (pin landed).
# status ahead|equal from compare/<sha>...<branch> means contained.
const PINS: List[Pin] = [
  # {repo: "getsentry/getsentry", sha: "<full-required-sha>", branch: "master", label: "getsentry pin"},
]
const QUIET_MIN = 45        # minutes with zero nonzero points => quiet
const REACTIVE_PTS = 10     # points in window needed to re-alert a quiet group
const REACTIVE_TOTAL = 5000.0 # extrapolated count needed likewise
const REMIND_H = 4          # re-notify still-active groups at most this often
const WINDOW = "3h"         # pup lookback; must exceed QUIET_MIN comfortably
const FLIP_PCT = 10.0       # window total <= this % of seeded baseline => flipping
const FLIP_MIN_BASE = 5000.0 # ignore decay % when the baseline itself was tiny
# -------------------------------------------------------------------------

const TOOL_TIMEOUT = 240s   # pup and gh
const NOTIFY_TIMEOUT = 20s  # osascript

error WatchError = Failed(message: Str)

## How a group's traffic reads; the wire strings are what deploy-watch-state.json holds.
enum Traffic: Str { Unknown = "unknown", Quiet = "quiet", Active = "active" }

type Stat = {total: Float, pts: Int, last_ts: Float?, seen: Bool}

let STATE_PATH = fp"{process.script_path()?.resolve()?.parent()}/deploy-watch-state.json"
let NOW = time.now() / 1000

pure clip(text: Str, limit: Int) -> Str {
  if text.count_chars() > limit { text[0..limit] } else { text }
}

pure py_bool(flag: Bool) -> Str {
  if flag { "True" } else { "False" }
}

pure py_str(text: Str) -> Str {
  let escaped = text.replace("\\", with: "\\\\").replace("\n", with: "\\n")
  if "'" in escaped and !("\"" in escaped) { "\"" + escaped + "\"" } else { "'" + escaped.replace("'", with: "\\'") + "'" }
}

pure member(value: Any, key: Str) -> Any {
  match value.require(Map[Any]) {
    Ok(table) => table.get(key) ?? null
    Err(_) => null
  }
}

pure text_of(value: Any) -> Str? {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => null
  }
}

pure label(status: Traffic) -> Str {
  match status {
    Unknown => "unknown"
    Quiet => "quiet"
    Active => "active"
  }
}

pure status_of(value: Any) -> Traffic? {
  match value.require(Traffic) {
    Ok(status) => status
    Err(_) => null
  }
}

pure bool_of(value: Any) -> Bool? {
  match value.require(Bool) {
    Ok(flag) => flag
    Err(_) => null
  }
}

pure list_of(value: Any) -> List[Any]? {
  match value.require(List[Any]) {
    Ok(items) => items
    Err(_) => null
  }
}

pure int_of(value: Any) -> Int? {
  match value.require(Int) {
    Ok(whole) => whole
    Err(_) => null
  }
}

pure number_of(value: Any) -> Float? {
  match value.require(Int) {
    Ok(whole) => { return whole.float() }
    Err(_) => {}
  }
  match value.require(Float) {
    Ok(number) => number
    Err(_) => null
  }
}

## True for a non-empty JSON object, the Python truthiness the state file was written under.
pure nonempty(value: Any) -> Bool {
  match value.require(Map[Any]) {
    Ok(table) => !table.is_empty()
    Err(_) => false
  }
}

## A guard's gh answer printed the way the Python watcher printed its dict.
pure py_dict(value: Any) -> Str {
  match value.require(Map[Any]) {
    Ok(table) => {
      let items = [f"{py_str(key)}: {py_scalar(entry)}" for {key, value: entry} in table]
      "{" + items.join(", ") + "}"
    }
    Err(_) => py_scalar(value)
  }
}

pure py_scalar(value: Any) -> Str {
  if value == null { return "None" }
  match value.require(Bool) {
    Ok(flag) => { return py_bool(flag) }
    Err(_) => {}
  }
  match value.require(Str) {
    Ok(text) => { return py_str(text) }
    Err(_) => {}
  }
  json.encode(value) ?? ""
}

## The UTC HH:MM of an epoch-seconds timestamp.
proc clock(ts: Float) -> Result[Str, Error] {
  let millis = (ts * 1000.0).floor()?
  time.format(millis * 1000000, "%H:%M", utc: true)
}

proc notify(title: Str, msg: Str) -> Result[Unit, Error] {
  let script = f"display notification \"{clean(msg)}\" with title \"{clean(title)}\" sound name \"Glass\""
  let _ = run.capture --text --timeout=NOTIFY_TIMEOUT osascript -e $script
  Ok()
}

pure clean(text: Str) -> Str {
  text.replace("\"", with: " ").replace("\\", with: " ").replace("\n", with: " ")
}

## Runs a pup or gh command and returns its output, failing on a nonzero exit.
proc capture(argv: List[Str], what: Str) -> Result[Str, Error] {
  let out = run.capture --text --timeout=TOOL_TIMEOUT @argv
  let code = out.status.exit_code()?
  if code != 0 {
    return Err(WatchError.Failed(f"{what} failed rc={code}: {clip(out.stderr.trim(), 200)}"))
  }
  Ok(out.stdout)
}

proc run_json(argv: List[Str]) -> Result[Any, Error] {
  let text = capture(argv, argv[0])?
  json.decode(text)
}

proc query_stats(q: Query) -> Result[Map[Stat], Error] {
  let data = run_json(["pup", "metrics", "query", f"--query={q.query}", f"--from={WINDOW}", "--to=now"])?
  guard let series = list_of(member(member(data, "data"), "series")) else {
    return Err(WatchError.Failed("pup returned no data.series"))
  }
  var stats: Map[Stat] = {}
  for name in q.groups {
    stats[name] = Stat(total: 0.0, pts: 0, last_ts: null, seen: false)
  }
  let cutoff = (NOW - QUIET_MIN * 60).float()
  let prefix = f"{q.group}:"
  for s in series {
    let scope = text_of(member(s, "scope")) ?? ""
    let tags = if scope == "" { [] } else { scope.split(",(")[0].split(",") }
    # A series can carry the group tag twice (region:us + region:us-central1)
    # and the dual-tag series often carry most volume. Match the value that
    # is a known group; never require exactly one occurrence.
    let known = [tag[prefix.count_chars()..] for tag in tags if tag.starts_with(prefix) and tag[prefix.count_chars()..] in stats]
    if known.len() != 1 { continue }
    let name = known[0]
    var st = stats[name]
    st.seen = true
    for point in list_of(member(s, "pointlist")) ?? [] {
      let cells = list_of(point) ?? []
      if cells.len() < 2 { continue }
      let value = number_of(cells[1]) ?? 0.0
      if value == 0.0 { continue }
      let ts = (number_of(cells[0]) ?? 0.0) / 1000.0
      st.last_ts = if st.last_ts == null { ts } else if ts > (st.last_ts ?? ts) { ts } else { st.last_ts }
      if ts >= cutoff {
        st.total += value
        st.pts += 1
      }
    }
    stats[name] = st
  }
  Ok(stats)
}

proc guard_state(g: Guard) -> Result[Any, Error] {
  run_json(["gh", "pr", "view", f"{g.number}", "--repo", g.repo, "--json", "state,isDraft"])
}

proc pin_contained(p: Pin) -> Result[Bool, Error] {
  let out = capture(["gh", "api", f"repos/{p.repo}/compare/{p.sha}...{p.branch}", "--jq", ".status"], "gh compare")?
  Ok(out.trim().replace("\"", with: "") in ["ahead", "equal"])
}

proc main() -> Result[Int, Error] {
  let first_run = !STATE_PATH.exists()?
  var state: Map[Any] = if first_run { {} } else { json.decode(STATE_PATH.read_text()?)?.require(Map[Any])? }
  var lines: List[Str] = []
  var failures: List[Str] = []

  for q in QUERIES {
    guard let stats = query_stats(q) else { |failure|
      failures += [f"{q.label}: {failure.message}"]
      lines += [f"{q.label}: FAILED ({failure.message}) — keeping last good state"]
      continue
    }
    for name in q.groups {
      let key = f"{q.label}:{name}"
      let st = stats[name]
      let prev = state.get(key) ?? null
      let seen = nonempty(prev)
      let prev_status = status_of(member(prev, "status"))
      # No series at all != quiet: the group may report to another org
      # your pup login cannot see. Track it as unknown, never as cut over.
      let status: Traffic = if !st.seen { Unknown } else if st.pts == 0 { Quiet } else { Active }
      let quiet = status == Quiet
      let prev_base = number_of(member(prev, "baseline_total")) ?? 0.0
      let baseline = if prev_base != 0.0 { prev_base } else { st.total }
      let residual = if baseline > 0.0 { 100.0 * st.total / baseline } else { 0.0 }
      let last = if st.last_ts == null { "--:--" } else { clock(st.last_ts ?? 0.0)? }
      lines += [f"{q.label} [{name}]: {label(status)} (pts={st.pts} total={st.total.format(0)} residual={residual.format(0)}% last={last}Z)"]
      var flip_notified = bool_of(member(prev, "flip_notified")) ?? false
      let prev_remind = int_of(member(prev, "last_remind"))
      var last_remind = if seen { prev_remind ?? NOW } else { NOW }
      if seen {
        let flipping = status == Active and baseline >= FLIP_MIN_BASE and residual <= FLIP_PCT
        if flipping and !flip_notified {
          notify("Deploy watch", f"{q.label}: {name} flipping — residual {residual.format(0)}% of baseline, draining.")?
          flip_notified = true
        } else if residual > 25.0 {
          flip_notified = false
        }
        let enough = st.pts >= REACTIVE_PTS or st.total >= REACTIVE_TOTAL
        if prev_status == Active and quiet {
          notify("Deploy watch", f"{q.label}: {name} quiet for {QUIET_MIN}m — looks cut over.")?
        } else if prev_status == Quiet and !quiet and enough {
          notify("Deploy watch", f"{q.label}: {name} resumed ({st.pts} pts, {st.total.format(0)} in {QUIET_MIN}m) — regression?")?
        } else if prev_status == Unknown and status == Active and enough {
          notify("Deploy watch", f"{q.label}: {name} series appeared ({st.pts} pts, {st.total.format(0)} in {QUIET_MIN}m) — was unobservable.")?
        } else if status == Active and prev_status == Active and NOW - (prev_remind ?? 0) >= REMIND_H * 3600 {
          notify("Deploy watch", f"{q.label}: {name} still active ({st.pts} pts in {QUIET_MIN}m, last {last}Z).")?
          last_remind = NOW
        }
      }
      state[key] = {status: status,
                    last_ts: st.last_ts,
                    # Anchor the remind clock at first sight, or a fresh
                    # baseline spuriously fires "still active" on run 2.
                    last_remind: last_remind,
                    baseline_total: baseline,
                    flip_notified: flip_notified}
    }
  }

  for g in GUARDS {
    let key = f"guard:{g.repo}#{g.number}"
    guard let cur = guard_state(g) else { |failure|
      failures += [f"{g.label}: {failure.message}"]
      lines += [f"guard {g.label}: FAILED ({failure.message})"]
      continue
    }
    let prev = state.get(key) ?? null
    if nonempty(prev) and prev != cur {
      let cur_state = text_of(member(cur, "state")) ?? ""
      let draft = py_bool(bool_of(member(cur, "isDraft")) ?? false)
      let note = if cur_state == "MERGED" { "MERGED — check its gates NOW." } else { "Re-check gates." }
      notify("Deploy watch", f"{g.label} changed: state={cur_state} draft={draft}. {note}")?
    }
    state[key] = cur
    lines += [f"guard {g.label}: {py_dict(cur)}"]
  }

  for p in PINS {
    let key = f"pin:{p.repo}@{clip(p.sha, 12)}"
    guard let contained = pin_contained(p) else { |failure|
      failures += [f"{p.label}: {failure.message}"]
      lines += [f"pin {p.label}: FAILED ({failure.message})"]
      continue
    }
    let prev = state.get(key) ?? null
    if nonempty(prev) and bool_of(member(prev, "contained")) != contained {
      if contained {
        notify("Deploy watch", f"{p.label}: required commit now contained in {p.branch}.")?
      } else {
        notify("Deploy watch", f"{p.label}: required commit NO LONGER contained — investigate!")?
      }
    }
    state[key] = {contained: contained}
    lines += [f"pin {p.label}: contained={py_bool(contained)}"]
  }

  let health = state.get("_health") ?? null
  let was_failing = bool_of(member(health, "failing")) ?? false
  if !failures.is_empty() and !was_failing {
    notify("Deploy watch", f"Watcher failing (blind): {clip(failures.join("; "), 180)}")?
  } else if failures.is_empty() and was_failing {
    notify("Deploy watch", "Watcher recovered — all sources responding again.")?
  }
  if failures.is_empty() {
    state["_health"] = {last_run: NOW, last_success: NOW, failing: false, failures: failures}
  } else {
    state["_health"] = {last_run: NOW, last_success: member(health, "last_success"), failing: true, failures: failures}
  }

  STATE_PATH.write(json.encode(state, true)?)?
  let shown = if failures.is_empty() { "" } else { "[" + [py_str(f) for f in failures].join(", ") + "]" }
  let banner = if first_run { "BASELINE SEEDED\n" } else { "" }
  let report = banner + lines.join("\n") + f"\nhealth: failing={py_bool(!failures.is_empty())} {shown}"
  print $report
  Ok(if failures.is_empty() { 0 } else { 1 })
}

let code = main()?
exit code
