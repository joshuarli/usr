##! Ask a bounded advisory decision question using Cloudflare Workers AI, and advise on subagent tiers.

use arguments
use evaluate
use provider
use request
use route
use wire

const VERSION = "0.1.0"
proc print_version() -> Result[Unit, Error] {
  io.write_stdout(f"decide {VERSION} (source tree)\n")?
  if !unix.isatty(1) { return Ok() }
  io.write_stdout("\n" + wire.FOOTER + "\n")
}

proc current_env() -> Result[Map[Str], Error] {
  var table: Map[Str] = {}
  for entry in env.list()? { table = table.set(entry.name, entry.value) }
  Ok(table)
}

proc read_stdin(limit: Int) -> Result[Bytes, Error] {
  var data = b""
  while data.len() < limit {
    let chunk = io.stdin_read(limit - data.len())?
    break when chunk.is_empty()
    data = bytes.concat([data, chunk])
  }
  Ok(data)
}

proc emit(outcome: Map[Any]) -> Result[Unit, Error] {
  io.write_stdout(wire.line(outcome)? + "\n")
}

proc code_for(outcome: Map[Any]) -> Int {
  if wire.get(outcome, "status") == "invalid" { 2 } else { 0 }
}

proc run_route(found: arguments.Invocation, variables: Map[Str]) -> Result[Int, Error] {
  if found.guide {
    io.write_stdout(json.encode(route.route_guide())? + "\n")?
    return Ok(0)
  }
  let data = read_stdin(route.MAX_ROUTE_BYTES + 1)?
  let tiers: List[Str]? = if found.tiers != null { (found.tiers ?? "").split(",") } else { null }
  let outcome = match route.parse_brief(data) {
    Err(failure) => provider.outcome("invalid", failure.message)
    Ok(brief) => route.route_task(brief, found.baseline, tiers, variables, provider.live(), null)?
  }
  emit(outcome)?
  Ok(code_for(outcome))
}

proc run_eval(found: arguments.Invocation, variables: Map[Str]) -> Result[Int, Error] {
  let location = Path(found.path ?? "")
  let data = match location.read_bytes() {
    Err(_) => {
      emit(provider.outcome("invalid", "evaluation_file_unavailable"))?
      return Ok(2)
    }
    Ok(content) => content
  }
  match evaluate.evaluate_jsonl(data, found.live, found.max_calls, found.model, variables, provider.live()) {
    Err(failure) => {
      emit(provider.outcome("invalid", if failure is wire.InvalidInput.Reason { failure.message } else { "invalid_input" }))?
      Ok(2)
    }
    Ok(report) => {
      emit(report)?
      Ok(0)
    }
  }
}

proc run_request(found: arguments.Invocation, variables: Map[Str]) -> Result[Int, Error] {
  let outcome = match request.parse_request_bytes(read_stdin(request.MAX_REQUEST_BYTES + 1)?) {
    Err(failure) => provider.outcome("invalid", if failure is wire.InvalidInput.Reason { failure.message } else { "invalid_input" })
    Ok(parsed) => provider.run_decision_auto(parsed, found.model, variables, provider.live(), null)?
  }
  emit(outcome)?
  Ok(code_for(outcome))
}

proc main() -> Result[Int, Error] {
  let tool_root = Path(args[0])
  let found = arguments.parse(args[1..args.len()])
  if found.error != "" {
    eprint arguments.usage(found.command)
    eprint f"decide{if found.command == "" { "" } else { " " + found.command }}: error: {found.error}"
    return Ok(2)
  }
  if found.help {
    io.write_stdout(arguments.help_text(found.command, tool_root))?
    return Ok(0)
  }
  if found.version or found.command == "version" {
    print_version()?
    return Ok(0)
  }
  let variables = current_env()?
  if found.command == "" and unix.isatty(0) {
    io.write_stdout(arguments.help_text("", tool_root))?
    return Ok(0)
  }
  if found.command == "doctor" {
    let outcome = provider.doctor(variables)
    emit(outcome)?
    return Ok(if wire.get(outcome, "status") == "ok" { 0 } else { 1 })
  }
  if found.command == "route" { return run_route(found, variables) }
  if found.command == "eval" { return run_eval(found, variables) }
  run_request(found, variables)
}

match main() {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"decide: {failure.message}"
    exit 1
  }
}
