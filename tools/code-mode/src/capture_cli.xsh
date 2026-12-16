const LIMIT = 4096

proc bounded(text: Str) -> Result[Str?, Error] {
  return Ok(null) when text.byte_len() > LIMIT or json.encode(text)?.byte_len() > LIMIT
  Ok(text)
}

if args.len() < 2 {
  eprint "capture: missing command. Try capture -h"
  exit 2
}
let command = args[1]
if command in ["-h", "--help"] {
  print f"""Usage: capture COMMAND [ARG...]
Run a short text query with literal arguments and a 30s timeout.
Return JSON with exit_code, stdout, stderr, stdout_bytes and stderr_bytes.
Each stream over {LIMIT} encoded JSON bytes becomes null. Narrow the query.
Exit with the child status (128 + signal), 2 for usage, 1 for capture failure.
Example: capture gh pr view 195 --json number,state"""
  exit 0
}
let words = args[2..]
let result = match try run.capture --text --timeout=30s $command @words {
  Ok(done) => done
  Err(failure) => {
    eprint f"capture: {failure.message}"
    exit 1
  }
}
let status = result.status
let code = if status.signaled() { 128 + status.signal_number()? } else { status.exit_code()? }
print (json.encode({exit_code: code, stdout: bounded(result.stdout)?, stderr: bounded(result.stderr)?,
                    stdout_bytes: result.stdout.byte_len(), stderr_bytes: result.stderr.byte_len()})?)
exit code
