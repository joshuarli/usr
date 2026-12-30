##! Run, resume, inspect, and wait on Claude Code lanes: in tmux on this machine or on an ssh host.

use arguments
use claude_events
use claude_script
use evidence
use policy
use record
use resources
use runner
use slots

# How long one launch waits for a slot reservation, in seconds, before reading the lane's state.
const ADMISSION_SECONDS = 15

# The lane host's tools, resolved to absolute paths.
type Probe = {
  claude: Str,
  tmux: Str,
}

# One lane's state on its host, read in a single batched call.
type Snapshot = {
  alive: Bool,
  exit_code: Int?,
  slot_id: Str?,
  launch_error: Str?,
  background: claude_events.Background,
  live: List[Str],
  events: Str,
  stderr: Str,
}

# What launching one turn needs.
type Turn = {
  host: Str,
  resolved: policy.ResolvedTarget,
  cwd: Str,
  run_dir: Path,
  remote_dir: Str,
  tmux_session: Str,
  brief_local: Path,
  turn: Int,
  resume_id: Str?,
  only_mcp: claude_script.OnlyMcp?,
  pool: slots.Pool?,
  preferred_slot: Str?,
}

pure q(text: Str) -> Str {
  runner.sh_quote(text)
}

proc poll_interval(host: Str) -> Duration {
  if arguments.is_local_host(host) { 250ms } else { 2s }
}

proc probe(host: Str, remote_dir: Str, need_flock: Bool) -> Result[Probe, Error] {
  let script = "PATH=" + runner.REMOTE_PATH + "; export PATH; " +
    "mkdir -p " + q(remote_dir) + " || exit 1; " +
    "claude=$(command -v claude || true); tmux=$(command -v tmux || true); flock=$(command -v flock || true); " +
    r"""printf 'CLAUDE=%s\nTMUX=%s\nFLOCK=%s\n' "$claude" "$tmux" "$flock" """
  let probed = runner.ssh_run(host, script, p"/dev/null", 30)?
  if probed.code != 0 {
    return Err(runner.RunnerError.Failed(f"remote probe on {host} failed (exit {probed.code}): {probed.stderr.trim()}"))
  }
  var claude = ""
  var tmux = ""
  var flock = ""
  for line in probed.stdout.lines() {
    if line.starts_with("CLAUDE=") { claude = line[7..].trim() }
    if line.starts_with("TMUX=") { tmux = line[5..].trim() }
    if line.starts_with("FLOCK=") { flock = line[6..].trim() }
  }
  if claude == "" { return Err(runner.RunnerError.Failed(f"host {host}: claude not found on PATH")) }
  if tmux == "" { return Err(runner.RunnerError.Failed(f"host {host}: tmux not found on PATH")) }
  if need_flock and flock == "" { return Err(runner.RunnerError.Failed(f"host {host}: flock not found on PATH (needed for --slot-pool)")) }
  Ok(Probe(claude: claude, tmux: tmux))
}

proc start_turn(turn: Turn) -> Result[Unit, Error] {
  let host = turn.host
  let probed = probe(host, turn.remote_dir, turn.pool != null)?
  let brief_remote = f"{turn.remote_dir}/brief-turn-{turn.turn}.md"
  let copied = runner.ssh_run(host, f"cat > {q(brief_remote)}", turn.brief_local, 30)?
  if copied.code != 0 {
    return Err(runner.RunnerError.Failed(f"failed to copy the brief to {host}: {copied.stderr.trim()}"))
  }
  let spec = claude_script.TurnSpec(
    claude: probed.claude,
    run_dir: turn.remote_dir,
    cwd: turn.cwd,
    brief: brief_remote,
    turn: turn.turn,
    model: turn.resolved.model,
    effort: turn.resolved.effort,
    resume: turn.resume_id,
    only_mcp: turn.only_mcp,
    pool: turn.pool,
    preferred_slot: turn.preferred_slot,
  )
  let script_local = fp"{turn.run_dir}/remote-exec-turn-{turn.turn}.sh"
  script_local.write(claude_script.turn_script(spec))?
  let exec_remote = f"{turn.remote_dir}/exec-turn-{turn.turn}.sh"
  let turn_remote = claude_script.turn_dir(turn.remote_dir, turn.turn)
  let staged = runner.ssh_run(host, f"mkdir -p {q(turn_remote)} && cat > {q(exec_remote)} && chmod 700 {q(exec_remote)}", script_local, 30)?
  if staged.code != 0 {
    return Err(runner.RunnerError.Failed(f"failed to stage the lane script on {host}: {staged.stderr.trim()}"))
  }
  let start = f"{q(probed.tmux)} new-session -d -s {q(turn.tmux_session)} /bin/sh {q(exec_remote)}"
  let started = runner.ssh_run(host, start, p"/dev/null", 30)?
  if started.code != 0 {
    return Err(runner.RunnerError.Failed(f"failed to start tmux session {turn.tmux_session} on {host}: {started.stderr.trim()}"))
  }
  Ok()
}

proc read_snapshot(host: Str, remote_dir: Str, turn: Int, tmux_session: Str) -> Result[Snapshot, Error] {
  let res = runner.ssh_run(host, claude_script.status_script(remote_dir, turn, tmux_session), p"/dev/null", 30)?
  if res.code != 0 {
    return Err(runner.RunnerError.Failed(f"failed to inspect the lane on {host}: {res.stderr.trim()}"))
  }
  var section = ""
  var alive = false
  var exit_code: Int? = null
  var slot_id: Str? = null
  var launch_error: Str? = null
  var recorded: List[Str] = []
  var live_lines: List[Str] = []
  var event_lines: List[Str] = []
  var stderr_lines: List[Str] = []
  for line in res.stdout.lines() {
    if line.starts_with("@@") {
      section = line[2..]
      continue
    }
    if section == "alive" {
      if line.trim() == "1" { alive = true }
    } else if section == "exit_code" {
      if let Ok(code) = line.trim().parse_int() { exit_code = code }
    } else if section == "slot" {
      if line.trim() != "" { slot_id = line.trim() }
    } else if section == "launch-error" {
      if line.trim() != "" { launch_error = line.trim() }
    } else if section == "bg" {
      if line.trim() != "" { recorded = recorded.push(line.trim()) }
    } else if section == "live" {
      if line.trim() != "" { live_lines = live_lines.push(line.trim()) }
    } else if section == "stderr" {
      stderr_lines = stderr_lines.push(line)
    } else if section == "events" {
      event_lines = event_lines.push(line)
    }
  }
  let shown = if recorded.len() > 5 { recorded[0..5] } else { recorded }
  let listing = shown.join(separator: ", ")
  let still = if recorded.len() > 0 { f" ({live_lines.len()} still running now)" } else { "" }
  let background = claude_events.Background(
    count: recorded.len(),
    detail: if recorded.len() > 0 { listing + still } else { null },
  )
  Ok(Snapshot(
    alive: alive,
    exit_code: exit_code,
    slot_id: slot_id,
    launch_error: launch_error,
    background: background,
    live: live_lines,
    events: event_lines.join(separator: "\n"),
    stderr: stderr_lines.join(separator: "\n"),
  ))
}

proc await_admission(host: Str, remote_dir: Str, turn: Int) -> Result[Unit, Error] {
  let script = "cd " + q(claude_script.turn_dir(remote_dir, turn)) + " || exit 0; i=0; " +
    f"while [ \"$i\" -lt {ADMISSION_SECONDS} ]; do " +
    "if [ -f slot ] || [ -f launch-error ] || [ -f exit_code ]; then break; fi; sleep 1; i=$((i+1)); done"
  let waited = runner.ssh_run(host, script, p"/dev/null", ADMISSION_SECONDS + 30)?
  if waited.code != 0 {
    return Err(runner.RunnerError.Failed(f"failed while waiting for a slot on {host}: {waited.stderr.trim()}"))
  }
  Ok()
}

proc read_only_mcp(config: Path) -> Result[claude_script.OnlyMcp, Error] {
  let table = match json.read(config) {
    Ok(decoded) => decoded.require(Map[Any]) ?? {}
    Err(failure) => { return Err(runner.RunnerError.Failed(f"cannot read --only-mcp {config.display()}: {failure.message}")) }
  }
  let servers = ((table.get("mcpServers") ?? null).require(Map[Any]) ?? {}).keys()
  let name = regex.compile("^[a-z][a-z0-9-]*$")?
  if servers.is_empty() or (servers |> any { |server| !name.matches(server) }) {
    return Err(runner.RunnerError.Failed(f"{config.display()} must declare mcpServers, each named in lowercase letters, digits and hyphens"))
  }
  Ok(claude_script.OnlyMcp(config: config.display(), servers:))
}

proc only_mcp_of(rec: record.RunRecord) -> Result[claude_script.OnlyMcp?, Error] {
  if let config = rec.only_mcp { return Ok(read_only_mcp(Path(config))?) }
  Ok(null)
}

proc pool_of(rec: record.RunRecord) -> Result[slots.Pool?, Error] {
  if let held = rec.slot {
    let pool = slots.parse_pool(held.pool)?
    return Ok(pool)
  }
  Ok(null)
}

# Fold a lane snapshot into its record and save it. Nothing else writes a tmux lane's run.json while it runs, so a running record is saved too.
proc apply_snapshot(run_dir: Path, rec: record.RunRecord, snap: Snapshot) -> Result[record.RunRecord, Error] {
  let host = rec.host ?? "localhost"
  let remote = if let info = rec.remote { info } else {
    return Err(runner.RunnerError.Failed("claude run record has no remote metadata"))
  }
  let transport_state = if snap.exit_code != null { "exited" } else if snap.alive { "running" } else { "unknown" }
  let view = claude_events.parse(snap.events)
  Path(rec.artifacts.events).write(snap.events)?
  if snap.stderr != "" { Path(rec.artifacts.stderr).write(snap.stderr + "\n")? }
  let has_session = view.session_id != null or rec.ids.session_id != null
  let classified = claude_events.classify(view, snap.exit_code, transport_state, snap.background, has_session)
  let only = only_mcp_of(rec)?
  let tools_problem: Str? = if only != null and transport_state != "running" { claude_events.tools_problem(view, only.servers) } else { null }
  let execution = if let reason = snap.launch_error {
    # The turn never started, so the session (if there is one) is untouched and can be resumed.
    record.Execution(status: "failed", detail: reason, resumable: has_session, note: if has_session { "No turn ran. Resume again when a slot is free." } else { null })
  } else if transport_state == "unknown" and snap.live.len() > 0 {
    let shown = if snap.live.len() > 5 { snap.live[0..5] } else { snap.live }
    record.Execution(
      status: "unknown",
      detail: f"the tmux session ended without an exit code but {snap.live.len()} lane process(es) are still running: " + shown.join(separator: ", "),
      resumable: false,
      note: "A killed tmux session can leave the claude process behind. Stop the listed processes before resuming.",
    )
  } else if let problem = tools_problem {
    record.Execution(status: "failed", detail: problem, resumable: false, note: null)
  } else {
    classified
  }
  let terminal = if let subtype = view.result_subtype {
    if view.saw_result and !view.turn_open { f"result:{subtype}" } else { null }
  } else {
    null
  }
  var updated = rec
  updated.ids = record.Ids(thread_id: rec.ids.thread_id, conversation_id: rec.ids.conversation_id, session_id: if view.session_id != null { view.session_id } else { rec.ids.session_id })
  if let observed = view.model {
    updated.model_evidence = evidence.ModelEvidence(
      level: "resolved",
      requested: rec.requested.model,
      resolved: observed,
      resolved_effort: null,
      source: f"{host}:{claude_script.turn_dir(remote.run_dir, rec.turns)}/events.jsonl (stream-json init event)",
    )
  }
  if let held = rec.slot {
    if let reserved = snap.slot_id {
      let pool = slots.parse_pool(held.pool)?
      let number = match reserved.parse_int() {
        Ok(value) => value
        Err(_) => { return Err(runner.RunnerError.Failed(f"lane reported a non-numeric slot: {reserved}")) }
      }
      updated.slot = record.Slot(pool: held.pool, id: reserved, lock: slots.build_lock(pool, number))
    }
  }
  updated.completion = record.Completion(
    transport: record.Transport(state: transport_state, exit_code: snap.exit_code, terminal_event: terminal),
    execution: execution,
    accepted: null,
  )
  if transport_state != "running" {
    if let message = view.result_text {
      if !view.result_error { Path(rec.artifacts.last_message).write(message + "\n")? }
    }
  }
  record.save(run_dir, updated)?
  Ok(updated)
}

# A lane's snapshot and the record it was folded into.
type Refreshed = {
  snap: Snapshot,
  rec: record.RunRecord,
}

# Read the current turn's state and fold it into rec. The caller holds the run directory's lock.
proc refresh_held(run_dir: Path, rec: record.RunRecord) -> Result[Refreshed, Error] {
  let host = rec.host ?? "localhost"
  let remote = if let info = rec.remote { info } else {
    return Err(runner.RunnerError.Failed("claude run record has no remote metadata"))
  }
  let snap = read_snapshot(host, remote.run_dir, rec.turns, remote.tmux_session)?
  let updated = apply_snapshot(run_dir, rec, snap)?
  Ok(Refreshed(snap: snap, rec: updated))
}

proc refresh_loaded(run_dir: Path) -> Result[record.RunRecord, Error] {
  let loaded = record.load(run_dir)?
  Ok(refresh_held(run_dir, loaded)?.rec)
}

# Load, refresh and save a lane's record under the run directory's lock, so concurrent launchers cannot overwrite each other's update.
proc refresh(run_dir: Path) -> Result[record.RunRecord, Error] {
  let lock = runner.lock_run(run_dir)?
  let result = refresh_loaded(run_dir)
  runner.unlock_run(lock)
  result
}

# The record of a lane whose first turn could not be started.
proc with_launch_failure(rec: record.RunRecord, reason: Str) -> record.RunRecord {
  var failed = rec
  failed.completion = record.Completion(
    transport: record.Transport(state: "unknown", exit_code: null, terminal_event: null),
    execution: record.Execution(status: "failed", detail: f"the lane did not start: {reason}", resumable: false, note: null),
    accepted: null,
  )
  failed
}

## Launch the first turn of a claude lane.
export proc run_lane(root: Path, opts: arguments.RunOptions) -> Result[runner.LaneResult, Error] {
  let resolved = policy.resolve(root, "claude", opts.tier, opts.model, opts.effort)?
  let pool: slots.Pool? = if let spec = opts.slot_pool { slots.parse_pool(spec)? } else { null }
  let host = opts.host ?? "localhost"
  let local = arguments.is_local_host(host)
  let brief_src = runner.absolute_path(opts.brief)?
  let brief_text = match brief_src.read_text() {
    Ok(content) => content
    Err(failure) => { return Err(runner.RunnerError.Failed(f"cannot read brief {brief_src.display()}: {failure.message}")) }
  }
  var cwd = opts.cwd
  if local {
    let cwd_path = runner.absolute_path(opts.cwd)?
    if !(cwd_path.is_dir() ?? false) {
      return Err(runner.RunnerError.Failed(f"--cwd is not a directory: {cwd_path.display()}"))
    }
    cwd = cwd_path.resolve()?.display()
  }
  let run_dir = if let location = opts.out {
    runner.absolute_path(location)?
  } else {
    runner.default_run_dir(cwd, "claude", if local { null } else { host })?
  }
  let claim = runner.claim_run(run_dir, opts.out != null)?
  let brief_copy = fp"{run_dir}/brief.md"
  brief_copy.write(brief_text)?
  let only_mcp: claude_script.OnlyMcp? = if let source = opts.only_mcp {
    let config = fp"{run_dir}/mcp.json"
    config.write(runner.absolute_path(source)?.read_text()?, 0o600)?
    read_only_mcp(config)?
  } else {
    null
  }
  let run_name = run_dir.basename()
  let remote_dir = f"{cwd}/.work/tmp/agent-run/{run_name}/lane"
  let tmux_session = runner.sanitize_session(run_name)
  let first = Turn(
    host: host,
    resolved: resolved,
    cwd: cwd,
    run_dir: run_dir,
    remote_dir: remote_dir,
    tmux_session: tmux_session,
    brief_local: brief_copy,
    turn: 1,
    resume_id: null,
    only_mcp: only_mcp,
    pool: pool,
    preferred_slot: null,
  )
  let events_local = fp"{run_dir}/events.jsonl"
  let rec = record.RunRecord(
    schema_version: 1,
    harness: "claude",
    tier: resolved.tier,
    requested: record.Requested(model: resolved.model, effort: resolved.effort),
    profile: null,
    cwd: cwd,
    host: host,
    remote: record.RemoteInfo(run_dir: remote_dir, tmux_session: tmux_session),
    ids: record.Ids(thread_id: null, conversation_id: null, session_id: null),
    model_evidence: evidence.ModelEvidence(level: "requested", requested: resolved.model, resolved: null, resolved_effort: null, source: null),
    completion: record.Completion(
      transport: record.Transport(state: "running", exit_code: null, terminal_event: null),
      execution: record.Execution(status: "running", detail: null, resumable: true, note: null),
      accepted: null,
    ),
    artifacts: record.Artifacts(
      brief: brief_copy.display(),
      events: events_local.display(),
      stderr: fp"{run_dir}/stderr.log".display(),
      last_message: fp"{run_dir}/last.md".display(),
    ),
    turns: 1,
    slot: if let spec = opts.slot_pool { record.Slot(pool: spec, id: null, lock: null) } else { null },
    turn_guard: record.TurnGuard(auto_continue_max: opts.auto_continue ?? 0, continues: 0),
    only_mcp: if only_mcp != null { only_mcp.config } else { null },
    claim: null,
    accept: null,
  )
  # The record is written before the lane starts, so a launcher that dies after tmux started still leaves a record that names the lane.
  record.save(run_dir, rec)?
  runner.release_claim(claim)
  match start_turn(first) {
    Ok(_) => {}
    Err(failure) => {
      let _ = record.save(run_dir, with_launch_failure(rec, failure.message))
      return Err(failure)
    }
  }
  if pool != null {
    await_admission(host, remote_dir, 1)?
    let settled = refresh(run_dir)?
    return Ok(runner.LaneResult(run_dir: run_dir, rec: settled))
  }
  Ok(runner.LaneResult(run_dir: run_dir, rec: rec))
}

## Resume a settled claude lane with a follow-up brief or the standard continue prompt.
export proc resume_lane(root: Path, opts: arguments.ResumeOptions) -> Result[runner.LaneResult, Error] {
  let run_dir = runner.absolute_path(opts.run_dir)?
  let lock = runner.lock_run(run_dir)?
  let result = resume_held(root, run_dir, opts, null)
  runner.unlock_run(lock)
  result
}

# Resume for wait's auto-continue: another waiter that resumed first has already moved the lane to a later turn, so a lane that is no longer on seen_turns is left alone.
proc resume_auto(root: Path, run_dir: Path, seen_turns: Int) -> Result[runner.LaneResult, Error] {
  let lock = runner.lock_run(run_dir)?
  let opts = arguments.ResumeOptions(run_dir: run_dir.display(), brief: null, continue_run: true, timeout_seconds: null)
  let result = resume_held(root, run_dir, opts, seen_turns)
  runner.unlock_run(lock)
  result
}

# Resume a lane. The caller holds the run directory's lock.
proc resume_held(root: Path, run_dir: Path, opts: arguments.ResumeOptions, seen_turns: Int?) -> Result[runner.LaneResult, Error] {
  let existing = record.load(run_dir)?
  if let seen = seen_turns {
    if existing.turns != seen { return Ok(runner.LaneResult(run_dir: run_dir, rec: existing)) }
  }
  let settled = refresh_held(run_dir, existing)?.rec
  if settled.completion.transport.state == "running" {
    return Err(runner.RunnerError.Refused("the lane is still running; wait for it before resuming"))
  }
  let session = if let found = settled.ids.session_id { found } else {
    return Err(runner.RunnerError.Refused("cannot resume: no session id was recorded (the lane never started a session)"))
  }
  if !settled.completion.execution.resumable {
    return Err(runner.RunnerError.Refused(settled.completion.execution.note ?? "this run cannot be resumed; start a fresh lane"))
  }
  let resolved = policy.resolve(
    root, "claude", settled.tier,
    if settled.tier == null { settled.requested.model } else { null },
    if settled.tier == null { settled.requested.effort } else { null },
  )?
  let brief_text = if let brief_path = opts.brief {
    let brief_src = runner.absolute_path(brief_path)?
    match brief_src.read_text() {
      Ok(content) => content
      Err(failure) => { return Err(runner.RunnerError.Failed(f"cannot read brief {brief_src.display()}: {failure.message}")) }
    }
  } else {
    runner.CONTINUE_PROMPT
  }
  let remote = if let info = settled.remote { info } else {
    return Err(runner.RunnerError.Failed("claude run record has no remote metadata"))
  }
  let next_turn = settled.turns + 1
  let brief_copy = fp"{run_dir}/brief-turn-{next_turn}.md"
  brief_copy.write(brief_text)?
  let pool = pool_of(settled)?
  let tmux_session = f"{runner.sanitize_session(run_dir.basename())}-t{next_turn}"
  let host = settled.host ?? "localhost"
  let setting = settled.turn_guard ?? record.TurnGuard(auto_continue_max: 0, continues: 0)
  var next = settled
  next.turns = next_turn
  next.remote = record.RemoteInfo(run_dir: remote.run_dir, tmux_session: tmux_session)
  next.turn_guard = record.TurnGuard(
    auto_continue_max: setting.auto_continue_max,
    continues: if opts.continue_run { setting.continues + 1 } else { setting.continues },
  )
  next.completion = record.Completion(
    transport: record.Transport(state: "running", exit_code: null, terminal_event: null),
    execution: record.Execution(status: "running", detail: null, resumable: true, note: null),
    accepted: null,
  )
  # Written before the turn starts (see run_lane); put the settled record back if the turn cannot be started.
  record.save(run_dir, next)?
  match start_turn(Turn(
    host: host,
    resolved: resolved,
    cwd: settled.cwd,
    run_dir: run_dir,
    remote_dir: remote.run_dir,
    tmux_session: tmux_session,
    brief_local: brief_copy,
    turn: next_turn,
    resume_id: session,
    only_mcp: only_mcp_of(settled)?,
    pool: pool,
    preferred_slot: if let held = settled.slot { held.id } else { null },
  )) {
    Ok(_) => {}
    Err(failure) => {
      let _ = record.save(run_dir, settled)
      return Err(failure)
    }
  }
  if pool != null {
    await_admission(host, remote.run_dir, next_turn)?
    let admitted = refresh_held(run_dir, next)?
    if admitted.snap.launch_error != null and opts.continue_run {
      # No turn ran, so it does not count against the continue budget.
      var uncounted = admitted.rec
      uncounted.turn_guard = setting
      record.save(run_dir, uncounted)?
      return Ok(runner.LaneResult(run_dir: run_dir, rec: uncounted))
    }
    return Ok(runner.LaneResult(run_dir: run_dir, rec: admitted.rec))
  }
  Ok(runner.LaneResult(run_dir: run_dir, rec: next))
}

## Refresh and return the status of a claude lane.
export proc status_lane(run_dir: Path) -> Result[runner.LaneResult, Error] {
  let refreshed = refresh(run_dir)?
  Ok(runner.LaneResult(run_dir: run_dir, rec: refreshed))
}

## Poll a claude lane until it settles. A lane that ended with background work is resumed with the
## continue prompt while the run's auto-continue ceiling (or opts.auto_continue) allows. It also ends the
## wait with ResourceWarning (see runner.check_resources).
export proc wait_lane(root: Path, run_dir: Path, opts: arguments.WaitOptions) -> Result[runner.LaneResult, Error] {
  let started = time.monotonic()?
  var asked = started - resources.ASK_INTERVAL_NS
  while true {
    let rec = refresh(run_dir)?
    if rec.completion.transport.state != "running" and rec.completion.execution.status != "running" {
      let setting = rec.turn_guard ?? record.TurnGuard(auto_continue_max: 0, continues: 0)
      let ceiling = opts.auto_continue ?? setting.auto_continue_max
      if rec.completion.execution.status == claude_events.BACKGROUND_STATUS and setting.continues < ceiling {
        let _ = resume_auto(root, run_dir, rec.turns)?
        continue
      }
      return Ok(runner.LaneResult(run_dir: run_dir, rec: rec))
    }
    if let limit = opts.timeout_seconds {
      let elapsed_ns = time.monotonic()? - started
      if elapsed_ns >= limit * 1000000000 {
        return Err(runner.RunnerError.Timeout(f"wait timed out after {limit}s"))
      }
    }
    if time.monotonic()? - asked >= resources.ASK_INTERVAL_NS {
      asked = time.monotonic()?
      if let remote = rec.remote { runner.check_resources(rec.host, claude_script.turn_dir(remote.run_dir, rec.turns) + "/pid")? }
    }
    time.sleep(poll_interval(rec.host ?? "localhost"))?
  }
  Err(runner.RunnerError.Failed("unreachable wait loop exit"))
}
