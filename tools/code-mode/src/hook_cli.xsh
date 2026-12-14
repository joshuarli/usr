##! The hook the journeys install in their scratch workspace: it appends one JSON line per tool event to the log named on its command line and blocks a Write to blocked.txt with exit status 2.

use transcript

proc record(log: Path, event: Any) -> Result[Unit, Error] {
  var entry: Map[Any] = {}
  entry["event"] = transcript.any_at(event, ["hook_event_name"])
  entry["tool"] = transcript.any_at(event, ["tool_name"])
  entry["id"] = transcript.any_at(event, ["tool_use_id"])
  entry["agent"] = transcript.any_at(event, ["agent_id"])
  entry["path"] = transcript.any_at(event, ["tool_input", "file_path"])
  entry["command"] = transcript.any_at(event, ["tool_input", "command"])
  let descriptor = unix.open_fd(log, write: true, flags: ["append"])?
  defer { let _ = unix.close_fd(descriptor) }
  let _ = unix.write_fd(descriptor, bytes.from_text(json.encode(entry)? + "\n"))?
  Ok()
}

proc run_cli(argv: List[Str]) -> Result[Int, Error] {
  let event = json.decode(io.stdin_text()?)?
  record(Path(argv[0]), event)?
  let tool = transcript.text_at(event, ["tool_name"])
  let target = transcript.text_at(event, ["tool_input", "file_path"])
  if transcript.text_at(event, ["hook_event_name"]) == "PreToolUse" and tool == "Write" and target.ends_with("blocked.txt") {
    eprint "fixture hook blocks blocked.txt"
    return Ok(2)
  }
  Ok(0)
}

match run_cli(args[1..]) {
  Ok(status) => { exit status }
  Err(failure) => {
    eprint f"hook: {failure.message}"
    exit 1
  }
}
