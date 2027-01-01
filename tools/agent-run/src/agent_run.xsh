use accept
use arguments
use lanes
use policy
use record
use runner

proc execution_exit_code(rec: record.RunRecord) -> Int {
  let status = rec.completion.execution.status
  if status == "succeeded" or status == "running" { return 0 }
  if status == "provider-refused" { return 3 }
  if status == "ended-with-background-work" { return 4 }
  1
}

proc run_cli(argv: List[Str]) -> Int {
  if argv.len() < 1 {
    eprint "agent-run: missing repository root argument"
    return 2
  }
  let root = Path(argv[0])
  let cli_args = argv[1..]
  let command = match arguments.parse(cli_args) {
    Ok(parsed) => parsed
    Err(failure) => {
      if failure is arguments.ArgError.Help {
        let _ = io.write_stdout(failure.message)
        return 0
      }
      eprint f"agent-run: {failure.message}"
      return 2
    }
  }
  if command.kind == "run" {
    let opts = if let value = command.run { value } else { return 2 }
    let outcome = match lanes.launch(root, opts) {
      Ok(found) => found
      Err(failure) => {
        eprint f"agent-run: {failure.message}"
        return if failure is policy.PolicyError.Prohibited or failure is policy.PolicyError.Disabled { 2 } else if failure is runner.RunnerError.Refused { 3 } else { 1 }
      }
    }
    let _ = io.write_stdout(record.format_human(outcome.run_dir, outcome.rec))
    return execution_exit_code(outcome.rec)
  }
  if command.kind == "resume" {
    let opts = if let value = command.resume { value } else { return 2 }
    let outcome = match lanes.resume_run(root, opts) {
      Ok(found) => found
      Err(failure) => {
        eprint f"agent-run: {failure.message}"
        return if failure is runner.RunnerError.Refused { 3 } else { 1 }
      }
    }
    let _ = io.write_stdout(record.format_human(outcome.run_dir, outcome.rec))
    return execution_exit_code(outcome.rec)
  }
  if command.kind == "status" {
    let opts = if let value = command.status { value } else { return 2 }
    let outcome = match lanes.status_run(opts) {
      Ok(found) => found
      Err(failure) => {
        eprint f"agent-run: {failure.message}"
        return 1
      }
    }
    if opts.as_json {
      match record.encode_json(outcome.rec) {
        Ok(text) => { let _ = io.write_stdout(text) }
        Err(failure) => {
          eprint f"agent-run: {failure.message}"
          return 1
        }
      }
    } else {
      let _ = io.write_stdout(record.format_human(outcome.run_dir, outcome.rec))
    }
    return 0
  }
  if command.kind == "wait" {
    let opts = if let value = command.wait { value } else { return 2 }
    let outcome = match lanes.wait_run(root, opts) {
      Ok(found) => found
      Err(failure) => {
        eprint f"agent-run: {failure.message}"
        return if failure is runner.RunnerError.Timeout { 124 } else if failure is runner.RunnerError.ResourceWarning { 5 } else if failure is runner.RunnerError.Refused { 3 } else { 1 }
      }
    }
    if opts.as_json {
      match record.encode_json(outcome.rec) {
        Ok(text) => { let _ = io.write_stdout(text) }
        Err(failure) => {
          eprint f"agent-run: {failure.message}"
          return 1
        }
      }
    } else {
      let _ = io.write_stdout(record.format_human(outcome.run_dir, outcome.rec))
    }
    return execution_exit_code(outcome.rec)
  }
  if command.kind == "accept" {
    let opts = if let value = command.accept { value } else { return 2 }
    let outcome = match accept.accept_run(opts) {
      Ok(found) => found
      Err(failure) => {
        eprint f"agent-run: {failure.message}"
        return 1
      }
    }
    if opts.as_json {
      match accept.encode_report(outcome.report) {
        Ok(text) => { let _ = io.write_stdout(text) }
        Err(failure) => {
          eprint f"agent-run: {failure.message}"
          return 1
        }
      }
    } else if outcome.report.ok or outcome.report.merge_sha != null {
      let _ = io.write_stdout(accept.format_report(outcome.report))
    }
    for line in outcome.report.errors {
      eprint f"agent-run: accept: {line}"
    }
    return outcome.code
  }
  if command.kind == "list" {
    let opts = if let value = command.list { value } else { return 2 }
    let rows = match lanes.list_runs(opts) {
      Ok(found) => found
      Err(failure) => {
        eprint f"agent-run: {failure.message}"
        return 1
      }
    }
    if opts.as_json {
      match lanes.encode_rows(rows) {
        Ok(text) => { let _ = io.write_stdout(text) }
        Err(failure) => {
          eprint f"agent-run: {failure.message}"
          return 1
        }
      }
    } else {
      let _ = io.write_stdout(lanes.format_rows(rows))
    }
    return 0
  }
  2
}

exit run_cli(args)
