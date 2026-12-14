##! Build authenticated OSC 7577 program-resume reports and clears.

const TOKEN = rx"^[A-Za-z0-9_-]{22,64}$"
const CONTROL = rx"[\x00-\x1f\x7f\u{80}-\u{9f}]"

## Whether a token has the syntax the terminal protocol requires.
export pure valid_token(token: Str) -> Bool {
  TOKEN.matches(token)
}

## Whether text can appear in a report argument or working directory.
export pure reportable(text: Str) -> Bool {
  !CONTROL.matches(text)
}

pure sequence(token: Str, pid: Int, seconds: Int, pairs: Str) -> Str? {
  if !valid_token(token) or pid <= 0 or seconds <= 0 { return null }
  let body = f"pid={pid}:time={seconds}:{pairs}"
  let mac = bytes.from_text(body + ":" + token).sha256().hex()
  let report = "\x1b]7577;" + body + ":mac=" + mac + "\x1b\\"
  if report.byte_len() > 2048 { return null }
  report
}

## A report that asks the terminal to resume argv in cwd, or null when the protocol cannot carry it.
export pure report(token: Str, pid: Int, seconds: Int, argv: List[Str], cwd: Str) -> Str? {
  if argv.is_empty() or argv.len() > 64 { return null }
  let program = argv[0]
  let bare = program != "" and !program.starts_with("-") and "/" not in program
  if !bare and !program.starts_with("/") { return null }
  if !cwd.starts_with("/") or !reportable(cwd) { return null }
  for argument in argv {
    if !reportable(argument) { return null }
  }
  let encoded = [bytes.from_text(argument).base64() for argument in argv].join(",")
  sequence(token, pid, seconds, f"argv={encoded}:cwd={bytes.from_text(cwd).base64()}")
}

## A clear report that removes the record owned by pid.
export pure clear(token: Str, pid: Int, seconds: Int) -> Str? {
  sequence(token, pid, seconds, "clear=1")
}
