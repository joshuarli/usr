use arguments
use policy
use record
use runner

proc execution_exit_code(rec: record.RunRecord) -> Int {
  let status = rec.completion.execution.status
  if status == "succeeded" or status == "running" { return 0 }
  if status == "provider-refused" { return 3 }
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
    let outcome = match runner.run_lane(root, opts) {
      Ok(found) => found
      Err(failure) => {
        eprint f"agent-run: {failure.message}"
        return if failure is policy.PolicyError.Prohibited or failure is policy.PolicyError.Disabled { 2 } else { 1 }
      }
    }
    let _ = io.write_stdout(record.format_human(outcome.run_dir, outcome.rec))
    return execution_exit_code(outcome.rec)
  }
  if command.kind == "resume" {
    let opts = if let value = command.resume { value } else { return 2 }
    let outcome = match runner.resume_lane(root, opts) {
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
    let outcome = match runner.status_lane(opts) {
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
    let outcome = match runner.wait_lane(opts) {
      Ok(found) => found
      Err(failure) => {
        eprint f"agent-run: {failure.message}"
        return if failure is runner.RunnerError.Timeout { 124 } else { 1 }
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
  2
}

exit run_cli(args)
