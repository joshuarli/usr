##! Process sampling, process-tree tracking and CPU-use detection for cpu-guard.

## One process: its id, its parent, its cumulative CPU seconds, a start stamp that tells a reused id apart, and its command.
export type Row = {pid: Int, ppid: Int, cpu: Float, start: Str, command: Str}

## The descendants seen so far, keyed by process id text and holding each start stamp.
export type Members = Map[Str]

## The tree after a sample: every remembered member, and those of them still running.
export type Tree = {members: Members, live: List[Row]}

## What tells one process from a later one with the same id, and its process group.
export type Identity = {start: Str, group: Int}

type Mark = {at: Float, used: Float}

## The detector's memory between samples.
export type Detector = {cores: Float, window: Float, spin: Float?, history: List[Mark], spinning: Map[Float], previous: Map[Float], consumed: Float, last: Float?}

## A detector after one observation, and the reason to stop the tree, if any.
export type Verdict = {detector: Detector, reason: Str?}

const ROW = rx"^\s*(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)"
const FULL_CORE = 0.95

## Converts a ps CPU time, [[DD-]HH:]MM:SS[.ff], to seconds.
export pure parse_ps_time(text: Str) -> Result[Float, Error] {
  let dashed = text.split("-")
  var total = 0.0
  for part in dashed[dashed.len() - 1].split(":") {
    total = total * 60.0 + part.parse_float()?
  }
  if dashed.len() > 1 {
    total += dashed[0..dashed.len() - 1].join("-").parse_int()?.float() * 86400.0
  }
  Ok(total)
}

## Parses ps rows of pid, ppid, CPU time, a five-word start time and the command; rows with fewer than eight words are skipped.
export pure parse_ps(output: Str) -> Result[Map[Row], Error] {
  var procs: Map[Row] = {}
  for line in output.lines() {
    let found = ROW.find(line)
    if found.len() == 0 { continue }
    let words = ROW.captures(line)
    let pid = words[1].parse_int()?
    procs[f"{pid}"] = Row(pid: pid, ppid: words[2].parse_int()?, cpu: parse_ps_time(words[3])?,
                          start: words[4..9].join(" "), command: line[found[0].end..line.byte_len()].trim())
  }
  Ok(procs)
}

## Parses one /proc/PID/stat record, where the command name may itself contain parentheses; ticks is the clock tick rate.
export pure parse_proc_stat(pid: Int, stat: Str, ticks: Int) -> Result[Row, Error] {
  let pieces = stat.split(")")
  if pieces.len() < 2 { fail "malformed stat record" }
  let head = pieces[0..pieces.len() - 1].join(")")
  let open = head.find("(") ?? -1
  if open < 0 { fail "malformed stat record" }
  let rest = pieces[pieces.len() - 1].fields()
  if rest.len() < 20 { fail "short stat record" }
  let busy = rest[11].parse_int()? + rest[12].parse_int()?
  Ok(Row(pid: pid, ppid: rest[1].parse_int()?, cpu: busy.float() / ticks.float(), start: rest[19], command: head[open + 1..head.byte_len()]))
}

## The clock tick rate /proc counts CPU time in.
export proc clock_ticks() -> Int {
  let out = try run.capture --text getconf CLK_TCK
  match out {
    Ok(result) => result.stdout.trim().parse_int() ?? 100
    Err(_) => 100
  }
}

## Samples every process from /proc; entries that vanish or cannot be read are skipped.
export proc sample_proc(ticks: Int) -> Result[Map[Row], Error] {
  var procs: Map[Row] = {}
  for entry in fs.children(p"/proc")? {
    guard let pid = entry.name.parse_int() else { continue }
    guard let stat = fp"/proc/{entry.name}/stat".read_text() else { continue }
    guard let row = parse_proc_stat(pid, stat, ticks) else { continue }
    procs[entry.name] = row
  }
  Ok(procs)
}

## Samples every process through ps, with the C locale so start times parse the same everywhere.
export proc sample_ps() -> Result[Map[Row], Error] {
  let out = env ({LC_ALL: "C"}) { run.capture --text ps -A -o "pid=,ppid=,time=,lstart=,command=" }?
  if !out.status.ok { fail f"ps failed: {out.stderr.trim()}" }
  parse_ps(out.stdout)
}

proc has_proc() -> Result[Bool, Error] {
  p"/proc/self/stat".exists()
}

## Samples the process table the way the host exposes it: /proc where there is one, ps otherwise.
export proc sample(ticks: Int) -> Result[Map[Row], Error] {
  if has_proc()? { sample_proc(ticks) } else { sample_ps() }
}

## Reads the start time and process group of single processes, for when the whole table cannot be sampled. A process
## that cannot be read is left out.
export proc identities(pids: List[Str]) -> Map[Identity] {
  var found: Map[Identity] = {}
  if pids.len() == 0 { return found }
  if has_proc() ?? false {
    for pid in pids {
      guard let stat = fp"/proc/{pid}/stat".read_text() else { continue }
      let words = stat.split(")")[-1].fields()
      if words.len() < 20 { continue }
      found[pid] = Identity(start: words[19], group: words[2].parse_int() ?? 0)
    }
    return found
  }
  # ps exits 1 when some of them are gone, so its lines count and its status does not.
  let listed = pids.join(",")
  guard let out = env ({LC_ALL: "C"}) { run.capture --text ps -o "pid=,pgid=,lstart=" -p $listed } else { return found }
  for line in out.stdout.lines() {
    let words = line.fields()
    if words.len() == 7 { found[words[0]] = Identity(start: words[2..7].join(" "), group: words[1].parse_int() ?? 0) }
  }
  found
}

pure lookup(procs: Map[Row], id: Str) -> Row? {
  if id in procs { procs[id] } else { null }
}

## Adds the descendants of root, and of every remembered member that is still the same process, to the remembered members.
export pure tree_update(root: Int, members: Members, procs: Map[Row]) -> Tree {
  var children: Map[List[Int]] = {}
  for {key: _, value: row} in procs {
    let parent = f"{row.ppid}"
    children[parent] = (children.get(parent) ?? []) + [row.pid]
  }
  var known = members
  var queue: List[Int] = [root]
  for {key: id, value: start} in members {
    let seen = lookup(procs, id)
    if seen != null and seen.start == start { queue += [seen.pid] }
  }
  while queue.len() > 0 {
    let pid = queue[queue.len() - 1]
    queue = queue[0..queue.len() - 1]
    let id = f"{pid}"
    let seen = lookup(procs, id)
    if seen == null { continue }
    if id in known and known[id] != seen.start { continue }
    if id not in known { known[id] = seen.start }
    for child in children.get(id) ?? [] {
      if f"{child}" not in known { queue += [child] }
    }
  }
  var live: List[Row] = []
  for {key: id, value: start} in known {
    let seen = lookup(procs, id)
    if seen != null and seen.start == start { live += [seen] }
  }
  Tree(members: known, live: live)
}

## A detector that trips above cores averaged over window seconds, or when one process holds a full core for spin seconds.
export pure detector(cores: Float, window: Float, spin: Float?) -> Detector {
  Detector(cores: cores, window: window, spin: spin, history: [], spinning: {}, previous: {}, consumed: 0.0, last: null)
}

pure fixed(value: Float, digits: Int) -> Result[Str, Error] {
  value.format_number("f", digits)
}

pure general(value: Float) -> Result[Str, Error] {
  value.format_number("g")
}

pure positive(value: Float) -> Float {
  if value > 0.0 { value } else { 0.0 }
}

## Folds one sample of the live tree into the detector and returns the reason to stop it, if there is one.
export pure observe(before: Detector, now: Float, live: List[Row]) -> Result[Verdict, Error] {
  var current: Map[Float] = {}
  for row in live { current[f"{row.pid} {row.start}"] = row.cpu }
  let elapsed = if before.last == null { null } else { now - (before.last ?? 0.0) }
  var rates: Map[Float] = {}
  var consumed = before.consumed
  for {key, value: seconds} in current {
    let fallback = if elapsed == null { seconds } else { 0.0 }
    let delta = seconds - (before.previous.get(key) ?? fallback)
    consumed += positive(delta)
    if elapsed != null and elapsed != 0.0 { rates[key] = positive(delta) / (elapsed ?? 1.0) }
  }
  var history = before.history + [Mark(at: now, used: consumed)]
  while history.len() > 1 and now - history[1].at >= before.window {
    history = history[1..history.len()]
  }
  let after = Detector(cores: before.cores, window: before.window, spin: before.spin, history: history, spinning: before.spinning,
                       previous: current, consumed: consumed, last: now)
  let first = history[0]
  if now - first.at >= before.window {
    let used = (consumed - first.used) / (now - first.at)
    if used > before.cores {
      return Ok(Verdict(detector: after, reason: f"tree averaged {fixed(used, 1)?} cores over {fixed(now - first.at, 0)?}s (limit {general(before.cores)?})"))
    }
  }
  var spinning: Map[Float] = {}
  let limit = before.spin
  if limit != null and elapsed != null and elapsed != 0.0 {
    for {key, value: rate} in rates {
      if rate < FULL_CORE { continue }
      let began = before.spinning.get(key) ?? (now - (elapsed ?? 0.0))
      spinning[key] = began
      if now - began >= limit {
        let pid = key.split(" ")[0]
        return Ok(Verdict(detector: after, reason: f"pid {pid} held a full core for {fixed(now - began, 0)?}s (limit {general(limit)?}s)"))
      }
    }
  }
  Ok(Verdict(detector: Detector(cores: after.cores, window: after.window, spin: after.spin, history: history, spinning: spinning,
                                previous: current, consumed: consumed, last: now), reason: null))
}

## CPU-use thresholds for the host-wide watcher, scaled to the host's core count.
export type HostThresholds = {observe_cores: Float, observe_streak: Float, warn_cores: Float, warn_streak: Float, act_cores: Float, act_streak: Float}

## The watcher's memory between samples, keyed by process id and start stamp.
export type HostSnapshot = {at: Float, previous: Map[Float], first_seen: Map[Float], streaks: Map[Float], rates: Map[Float], reported: Map[Str]}

## One process the host-wide watcher flags, with the tier it reached.
export type HostFinding = {pid: Int, ppid: Int, rate: Float, tier: Str, streak: Float, age: Float?, start: Str, command: Str}

## One process burning CPU in the last sample, for status reporting.
export type HotRow = {pid: Int, ppid: Int, rate: Float, cpu: Float, command: Str}

## The host-wide watcher after one sample: the snapshot to persist and what it found.
export type HostReport = {snapshot: HostSnapshot, findings: List[HostFinding], hot: List[HotRow]}

## Default thresholds: warn at four cores or an eighth of the host for five minutes,
## act at two cores or a sixteenth of the host for ten, observe at two cores for a minute.
export pure host_thresholds(host_cores: Float) -> HostThresholds {
  HostThresholds(observe_cores: 2.0, observe_streak: 60.0,
                 warn_cores: if host_cores / 8.0 > 4.0 { host_cores / 8.0 } else { 4.0 }, warn_streak: 300.0,
                 act_cores: if host_cores / 16.0 > 2.0 { host_cores / 16.0 } else { 2.0 }, act_streak: 600.0)
}

pure comm(command: Str) -> Str {
  if command == "" { return "" }
  let first = command.fields()[0]
  let parts = first.split("/")
  if parts.len() > 0 { parts[parts.len() - 1] } else { first }
}

pure allowed(name: Str, prefixes: List[Str]) -> Bool {
  for prefix in prefixes { if name.starts_with(prefix) { return true } }
  false
}

## Folds one host-wide sample into the watcher state and reports runaway processes.
## A rate only counts when the previous sample is known; a streak starts at the
## previous sample and resets when the rate falls below half the observe threshold.
## PID 1, the watcher itself, and allowlisted commands never produce findings.
## `act` findings additionally require an orphan (parent 1) older than the age floor.
export pure host_observe(before: HostSnapshot, now: Float, rows: List[Row], thresholds: HostThresholds, ticks: Int, boot: Float?, age_floor: Float, own_pid: Int, allow: List[Str]) -> Result[HostReport, Error] {
  var current: Map[Row] = {}
  for row in rows { current[f"{row.pid} {row.start}"] = row }
  let elapsed = if before.previous.len() == 0 or before.at == 0.0 { null } else { now - before.at }
  var rates: Map[Float] = {}
  var first_seen: Map[Float] = {}
  var streaks: Map[Float] = {}
  var findings: List[HostFinding] = []
  var hot: List[HotRow] = []
  for {key, value: row} in current {
    if !(key in before.first_seen) { first_seen[key] = now } else { first_seen[key] = before.first_seen[key] ?? now }
    if elapsed != null and elapsed != 0.0 and key in before.previous {
      let rate = positive((row.cpu - (before.previous[key] ?? 0.0)) / (elapsed ?? 1.0))
      rates[key] = rate
      if rate >= thresholds.observe_cores { hot += [HotRow(pid: row.pid, ppid: row.ppid, rate: rate, cpu: row.cpu, command: row.command)] }
      if rate < thresholds.observe_cores * 0.5 {
        continue
      }
      let began = before.streaks.get(key) ?? now
      streaks[key] = began
      let streak = now - began
      var tier = ""
      if rate >= thresholds.observe_cores and streak >= thresholds.observe_streak { tier = "observe" }
      if rate >= thresholds.warn_cores and streak >= thresholds.warn_streak { tier = "warn" }
      if tier == "" or row.pid == 1 or row.pid == own_pid or allowed(comm(row.command), allow) { continue }
      var age: Float? = null
      match row.start.parse_float() {
        Ok(started) => if boot != null { age = now - ((boot ?? 0.0) + started / ticks.float()) }
        Err(_) => {}
      }
      if rate >= thresholds.act_cores and streak >= thresholds.act_streak and row.ppid == 1 and age != null and (age ?? 0.0) >= age_floor {
        tier = "act"
      }
      findings += [HostFinding(pid: row.pid, ppid: row.ppid, rate: rate, tier: tier, streak: streak, age: age, start: row.start, command: row.command)]
    }
  }
  var previous: Map[Float] = {}
  for row in rows { previous[f"{row.pid} {row.start}"] = row.cpu }
  var reported: Map[Str] = {}
  for {key: old_key, value: old_tier} in before.reported {
    if old_key in current { reported[old_key] = old_tier }
  }
  for finding in findings { reported[f"{finding.pid} {finding.start}"] = finding.tier }
  Ok(HostReport(snapshot: HostSnapshot(at: now, previous: previous, first_seen: first_seen, streaks: streaks, rates: rates, reported: reported),
                findings: findings, hot: hot))
}

## The five hottest live processes by CPU time, one per line.
export pure hottest(live: List[Row]) -> Result[Str, Error] {
  var rest = live
  var lines: List[Str] = []
  while lines.len() < 5 and rest.len() > 0 {
    var best = 0
    for index in range(rest.len()) {
      if rest[index].cpu > rest[best].cpu { best = index }
    }
    let row = rest[best]
    lines += [f"  pid {row.pid} cpu {fixed(row.cpu, 1)?}s: {clip(row.command, 160)}"]
    rest = rest[0..best] + rest[best + 1..rest.len()]
  }
  Ok(lines.join("\n"))
}

## The first count characters of text.
export pure clip(text: Str, count: Int) -> Str {
  if text.count_chars() <= count { text } else { [char for char in text][0..count].join("") }
}
