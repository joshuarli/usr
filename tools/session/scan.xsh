##! Filter many session transcripts one record at a time, so memory follows the longest record and not the store.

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
    else => Err(invalid(f"scan reads claude and codex transcripts, not {transcript.harness_name(harness)}"))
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

## Print what the filter yields for every record in the window and return the number of transcripts read.
export proc scan(request: Request) -> Result[Int, Error] {
  let names = transcripts(request)?
  let wanted = patterns(request)
  let end = request.end ?? ""
  let program = program_of(request)
  for name in names {
    run --accept=[0, 1] rg --no-config --text --fixed-strings --no-filename --no-line-number --color never @wanted -- $name | run jaq -Rrc --arg file $name --arg since $request.since --arg until $end $program
  }
  Ok(names.len())
}
