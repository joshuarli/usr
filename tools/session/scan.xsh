##! Filter many session transcripts one record at a time for Claude, Codex and Pi, so memory follows the longest record; XFX reads structured observation documents instead.

use observe
use readers
use transcript

## One scan: a store, a half-open time window, literal prefilters and the jaq filter each record passes through.
export type Request = {harness: transcript.Harness, home: Path, since: Str, end: Str?, literals: List[Str], filter: Str}

const STAMP = rx"^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})Z$"
const READS_AHEAD = rx"""(?<![.$\w"])inputs?(?![\w":])"""
const WINDOW = "fromjson? | select(type == \"object\" and (.timestamp | type) == \"string\" and .timestamp[0:19] >= $since[0:19] and ($until == \"\" or .timestamp[0:19] < $until[0:19])) | "

proc invalid(message: Str) -> Error { transcript.SessionError.Invalid(message) }

## Nanoseconds since the epoch of a UTC timestamp such as 2026-12-20T16:54:58Z.
export proc instant_of(text: Str, option: Str) -> Result[Int, Error] {
  let parts = STAMP.captures(text)
  if parts.len() != 7 { return Err(invalid(f"argument {option}: expected a UTC time such as 2026-12-20T16:54:58Z, got '{text}'")) }
  let fields = [part.parse_int() ?? 0 for part in parts[1..7]]
  match time.from_calendar(fields[0], fields[1], fields[2], fields[3], fields[4], fields[5], true) {
    Ok(found) => Ok(found)
    Err(_) => Err(invalid(f"argument {option}: no such time: '{text}'"))
  }
}

proc store(harness: transcript.Harness, home: Path) -> Result[Path, Error] {
  match harness {
    transcript.Claude => {
      let base = env.get("CLAUDE_CONFIG_DIR") ?? f"{home}/.claude"
      Ok(fp"{base}/projects")
    }
    transcript.Codex => {
      let base = env.get("CODEX_HOME") ?? f"{home}/.codex"
      Ok(fp"{base}/sessions")
    }
    transcript.Pi => Ok(readers.pi_store(home))
    else => Err(invalid(f"scan reads claude, codex and pi transcripts, not {transcript.harness_name(harness)}"))
  }
}

## The transcripts written to since the window opened, in path order.
export proc transcripts(request: Request) -> Result[List[Str], Error] {
  if READS_AHEAD.matches(request.filter) {
    return Err(invalid("argument FILTER: input and inputs read past the current record; print rows and aggregate them outside"))
  }
  let since = instant_of(request.since, "--since")?
  let end = request.end ?? ""
  if end != "" { let _ = instant_of(end, "--until")? }
  let base = store(request.harness, request.home)?
  if !base.exists()? { return Err(transcript.SessionError.Failed(f"no session store at {base}")) }
  var names: List[Str] = []
  for entry in fs.files(base, false, false, ["jsonl"], true)? {
    if fs.stat(entry.path)?.mtime_ns >= since { names += [entry.path.display()] }
  }
  Ok(names |> sort())
}

pure patterns(request: Request) -> List[Str] {
  if request.literals.is_empty() { return ["-e", ""] }
  var wanted: List[Str] = []
  for literal in request.literals { wanted += ["-e", literal] }
  wanted
}

pure program_of(request: Request) -> Str { WINDOW + "(" + request.filter + "\n)" }

## What the filter yields for one transcript.
export proc rows(request: Request, name: Str) -> Result[Str, Error] {
  let wanted = patterns(request)
  let end = request.end ?? ""
  let program = program_of(request)
  let found = run.text --accept=[0, 1] rg --no-config --text --fixed-strings --no-filename --no-line-number --color never @wanted -- $name | run jaq -Rrc --arg file $name --arg since $request.since --arg until $end $program
  Ok(found)
}

proc xfx_scan(request: Request) -> Result[Int, Error] {
  if READS_AHEAD.matches(request.filter) {
    return Err(invalid("argument FILTER: input and inputs read past the current record; print rows and aggregate them outside"))
  }
  if !request.literals.is_empty() {
    return Err(invalid("argument --match: scan xfx reads one structured session.observe/v1 document per record; filter inside FILTER instead"))
  }
  let since_ns = instant_of(request.since, "--since")?
  let since = since_ns / 1000
  var until_value: Int? = null
  if let end = request.end { until_value = instant_of(end, "--until")? / 1000 }
  let docs = observe.documents(request.home)?
  var selected: List[Str] = []
  var unknown_stamps = 0
  for item in docs {
    let stamp = observe.document_stamp(item.document)?
    if let value = stamp {
      if value < since { continue }
      if let limit = until_value { if value >= limit { continue } }
      selected = selected + [json.encode(item.document)?]
    } else {
      unknown_stamps += 1
    }
  }
  if unknown_stamps > 0 {
    let _ = io.write_stderr(f"session-inspect: {unknown_stamps} xfx sessions have no recorded timestamp\n")
  }
  let scratch = fs.tempdir()?
  let gathered = fp"{scratch.host_path()?}/observations.jsonl"
  let body = if selected.is_empty() { "" } else { selected.join(separator: "\n") + "\n" }
  gathered.write(body)
  let found = run.text jaq -rc $request.filter $gathered
  io.write_stdout(found)?
  Ok(docs.len())
}

## Print what the filter yields for every record in the window and return the number of transcripts read.
export proc scan(request: Request) -> Result[Int, Error] {
  if request.harness == transcript.Xfx { return xfx_scan(request) }
  let names = transcripts(request)?
  let wanted = patterns(request)
  let end = request.end ?? ""
  let program = program_of(request)
  for name in names {
    run --accept=[0, 1] rg --no-config --text --fixed-strings --no-filename --no-line-number --color never @wanted -- $name | run jaq -Rrc --arg file $name --arg since $request.since --arg until $end $program
  }
  Ok(names.len())
}
