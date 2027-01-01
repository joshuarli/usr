const LIMIT = 4096

proc bounded(text: Str) -> Result[Str?, Error] {
  return Ok(null) when text.byte_len() > LIMIT or json.encode(text)?.byte_len() > LIMIT
  Ok(text)
}

let filtering = args[1..2] == ["--match"]
let start = if filtering { 3 } else { 1 }
if args.len() <= start {
  eprint "capture: missing command. Try capture -h"
  exit 2
}
let command = args[start]
if !filtering and command in ["-h", "--help"] {
  print f"""Usage: capture [--match TEXT] COMMAND [ARG...]
Run a short text query with literal arguments and a 30s timeout.
Return JSON with exit_code, stdout, stderr, stdout_bytes and stderr_bytes.
--match selects stdout lines containing literal TEXT before bounding them.
Byte counts describe the original streams. No matches gives empty stdout.
Each stream over {LIMIT} encoded JSON bytes becomes null. Narrow the query.
Exit with the child status (128 + signal), 2 for usage, 1 for capture failure.
Example: capture gh pr view 195 --json number,state"""
  exit 0
}
let words = args[start + 1..]
let result = match try run.capture --text --timeout=30s $command @words {
  Ok(done) => done
  Err(failure) => {
    eprint f"capture: {failure.message}"
    exit 1
  }
}
let status = result.status
let code = if status.signaled() { 128 + status.signal_number()? } else { status.exit_code()? }
let output = if filtering {
  [line for line in result.stdout.split("\n") if args[2] in line].join("\n")
} else { result.stdout }
print (json.encode({exit_code: code, stdout: bounded(output)?, stderr: bounded(result.stderr)?,
                    stdout_bytes: result.stdout.byte_len(), stderr_bytes: result.stderr.byte_len()})?)
exit code
