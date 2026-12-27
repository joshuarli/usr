##! Dispatch lane commands by harness and list run records with their live state.

use arguments
use claude
use record
use runner
use sync_json_text

## One run record projected for \`agent-run list\`.
export type Row = {
  run_dir: Str,
  harness: Str,
  tier: Str?,
  host: Str?,
  requested_model: Str,
  observed_model: Str?,
  effort: Str,
  transport: Str,
  execution: Str,
  exit_code: Int?,
  turns: Int,
  slot: Str?,
  session: Str?,
  detail: Str?,
  state_source: Str,
}

proc harness_of(run_dir: Path) -> Result[Str, Error] {
  Ok(record.load(run_dir)?.harness)
}

## Launch a lane with the harness's own runner.
export proc launch(root: Path, opts: arguments.RunOptions) -> Result[runner.LaneResult, Error] {
  if opts.harness == "claude" { claude.run_lane(root, opts) } else { runner.run_lane(root, opts) }
}

## Resume a lane with the harness's own runner.
export proc resume_run(root: Path, opts: arguments.ResumeOptions) -> Result[runner.LaneResult, Error] {
  let run_dir = runner.absolute_path(opts.run_dir)?
  if harness_of(run_dir)? == "claude" {
    if opts.timeout_seconds != null {
      return Err(runner.RunnerError.Refused("--timeout is not supported for claude lanes (they run in tmux); bound the wait with: agent-run wait --timeout"))
    }
    claude.resume_lane(root, opts)
  } else {
    runner.resume_lane(root, opts)
  }
}

## Refresh and return a lane's status.
export proc status_run(opts: arguments.StatusOptions) -> Result[runner.LaneResult, Error] {
  let run_dir = runner.absolute_path(opts.run_dir)?
  let rec = record.load(run_dir)?
  if rec.harness == "claude" { claude.status_lane(run_dir) } else { runner.status_lane(opts) }
}

## Wait for a lane to settle.
export proc wait_run(root: Path, opts: arguments.WaitOptions) -> Result[runner.LaneResult, Error] {
  let run_dir = runner.absolute_path(opts.run_dir)?
  if harness_of(run_dir)? == "claude" {
    claude.wait_lane(root, run_dir, opts)
  } else {
    if opts.auto_continue != null {
      return Err(runner.RunnerError.Refused("--auto-continue is only supported for claude lanes"))
    }
    runner.wait_lane(opts)
  }
}

proc project(run_dir: Path, rec: record.RunRecord, source: Str) -> Row {
  let held = if let reserved = rec.slot { reserved.id ?? "pending" } else { null }
  let session = if rec.ids.session_id != null {
    rec.ids.session_id
  } else if rec.ids.thread_id != null {
    rec.ids.thread_id
  } else {
    rec.ids.conversation_id
  }
  Row(
    run_dir: run_dir.display(),
    harness: rec.harness,
    tier: rec.tier,
    host: rec.host,
    requested_model: rec.requested.model,
    observed_model: rec.model_evidence.resolved,
    effort: record.effort_status(rec.harness, rec.model_evidence.resolved_effort),
    transport: rec.completion.transport.state,
    execution: rec.completion.execution.status,
    exit_code: rec.completion.transport.exit_code,
    turns: rec.turns,
    slot: held,
    session: session,
    detail: rec.completion.execution.detail,
    state_source: source,
  )
}

proc run_dirs_under(dir: Path) -> List[Path] {
  if fp"{dir}/run.json".is_file() ?? false { return [dir] }
  let listing = match fs.children(dir, stat: true) {
    Ok(entries) => entries |> sort-by() { |e| e.name } |> collect()
    Err(_) => { return [] }
  }
  var found: List[Path] = []
  for child in listing {
    if child.kind == "dir" and (fp"{child.path}/run.json".is_file() ?? false) {
      found = found.push(child.path)
    }
  }
  found
}

proc default_dirs() -> List[Str] {
  let tmp = env.get("TMPDIR") ?? ""
  var dirs = [".work/tmp/agent-run"]
  if tmp != "" { dirs = dirs.push(f"{tmp}/agent-run") }
  dirs
}

## Project every run record under the given directories, refreshing the ones still marked running.
## A host that cannot be reached is tried once; its runs keep their stored state.
export proc list_runs(opts: arguments.ListOptions) -> Result[List[Row], Error] {
  let roots = if opts.dirs.len() == 0 { default_dirs() } else { opts.dirs }
  var rows: List[Row] = []
  var down: List[Str] = []
  var seen: List[Str] = []
  for raw in roots {
    let root = runner.absolute_path(raw)?
    if opts.dirs.len() > 0 and !(root.is_dir() ?? false) { return Err(runner.RunnerError.Failed(f"no directory {raw}")) }
    for run_dir in run_dirs_under(root) {
      if run_dir.display() in seen { continue }
      seen = seen.push(run_dir.display())
      let rec = match record.load(run_dir) {
        Ok(found) => found
        Err(failure) => {
          eprint f"agent-run: skipped {run_dir.display()}: {failure.message}"
          continue
        }
      }
      var shown = rec
      var source = "stored"
      if rec.completion.transport.state == "running" {
        let host = rec.host ?? ""
        if host != "" and host in down {
          source = "unreachable"
        } else {
          match status_run(arguments.StatusOptions(run_dir: run_dir.display(), as_json: false)) {
            Ok(fresh) => {
              shown = fresh.rec
              source = "live"
            }
            Err(_) => {
              source = "unreachable"
              if host != "" { down = down.push(host) }
            }
          }
        }
      }
      if opts.active_only and shown.completion.transport.state != "running" { continue }
      rows = rows.push(project(run_dir, shown, source))
    }
  }
  Ok(rows)
}

## Render rows as a JSON array.
export proc encode_rows(rows: List[Row]) -> Result[Str, Error] {
  let raw = json.encode(rows)?
  let tokens = sync_json_text.tokens(raw)?
  Ok(sync_json_text.render(tokens, false)? + "\n")
}

proc cell(text: Str, width: Int) -> Str {
  let pad = width - text.count_chars()
  if pad <= 0 { return text }
  var out = text
  for _ in range(pad) { out = out + " " }
  out
}

## Render rows as an aligned table.
export proc format_rows(rows: List[Row]) -> Str {
  let header = ["RUN", "HARNESS", "HOST", "MODEL", "STATE", "EXIT", "TURNS", "SLOT", "SOURCE"]
  var table: List[List[Str]] = [header]
  for row in rows {
    let exit_text = if let code = row.exit_code { f"{code}" } else { "-" }
    table = table.push([
      Path(row.run_dir).basename(),
      row.harness,
      row.host ?? "-",
      row.observed_model ?? row.requested_model,
      row.execution,
      exit_text,
      f"{row.turns}",
      row.slot ?? "-",
      row.state_source,
    ])
  }
  var widths: List[Int] = []
  for column in range(header.len()) {
    var widest = 0
    for line in table {
      let size = line[column].count_chars()
      if size > widest { widest = size }
    }
    widths = widths.push(widest)
  }
  var out: List[Str] = []
  for line in table {
    var parts: List[Str] = []
    for column in range(header.len()) {
      parts = parts.push(if column == header.len() - 1 { line[column] } else { cell(line[column], widths[column]) })
    }
    out = out.push(parts.join(separator: "  "))
  }
  out.join(separator: "\n") + "\n"
}
