##! One interactive Claude process on a pseudo terminal, launched through the harness shim, for the live qualification journeys, and the signal handling every journey shares: on SIGINT, SIGTERM or SIGHUP the run is unwound, cleans up, says so and dies by that signal.

use admission
use toggle

const SHIM = ".local/lib/harness-shims/claude"
const SLICE = 100
const TRUST = "Itrustthisfolder"

## An interrupt: the run was stopped by a signal, named without its SIG prefix.
export error Halt = Interrupted

## A running session; the terminal is replaced by each operation, so keep the latest one.
export type Session = {terminal: admission.Terminal, code_mode: Bool}

## The session after answering the startup: the startup it showed, or null when Code Mode was not requested.
export type Admitted = {session: Session, state: admission.State?}

## The harness shim's path, or null when it is not installed.
export proc shim() -> Result[Path?, Error] {
  let location = fp"{env.get("HOME")?}/{SHIM}"
  if fs.access(location, execute: true) ?? false { return Ok(location) }
  Ok(null)
}

## Starts catching SIGINT, SIGTERM and SIGHUP, so that pump reports them instead of the run dying where it stands.
export proc listen() -> Result[Unit, Error] {
  unix.signal_setup(["INT", "TERM", "HUP"])?
  Ok()
}

## Fails with Halt.Interrupted when a caught signal is pending.
export proc halted() -> Result[Unit, Error] {
  let got = unix.take_signals() ?? []
  if got.len() > 0 { return Err(Halt.Interrupted(got[0])) }
  Ok()
}

## Starts the shim in workspace with Code Mode requested or refused, a terminal type and the extra variables in overlay.
export proc launch(workspace: Path, code_mode: Bool, args: List[Str], overlay: Map[Str]) -> Result[Session, Error] {
  guard let location = shim()? else { return Err(admission.ProbeError.Stuck("the harness shim is not installed")) }
  launch_command(location, workspace, code_mode, args, overlay)
}

## Starts the executable at location as launch starts the shim.
export proc launch_command(location: Path, workspace: Path, code_mode: Bool, args: List[Str], overlay: Map[Str]) -> Result[Session, Error] {
  var variables: Map[Str] = {}
  variables[toggle.VARIABLE] = if code_mode { "1" } else { "0" }
  variables["TERM"] = "xterm-256color"
  for {key, value} in overlay { variables[key] = value }
  let argv = admission.scrubbed([location.display()] + args)?
  Ok(Session(terminal: admission.start(argv, workspace, variables)?, code_mode: code_mode))
}

## Reads the terminal for millis milliseconds, or limit the child exits; a caught signal ends the run with Halt.Interrupted.
export proc pump(session: Session, millis: Int) -> Result[Session, Error] {
  let limit = admission.now_millis()? + millis
  var terminal = session.terminal
  while admission.now_millis()? < limit and !terminal.exited {
    let next = admission.now_millis()? + SLICE
    terminal = admission.pump(terminal, if next < limit { next } else { limit })?
    halted()?
  }
  Ok(Session(terminal: terminal, code_mode: session.code_mode))
}

## The terminal text so far.
export proc screen(session: Session) -> Result[Str, Error] {
  admission.screen_of(session.terminal)
}

## Whether the child has exited.
export pure exited(session: Session) -> Bool {
  session.terminal.exited
}

## Types text and gives the screen a second.
export proc key(session: Session, text: Str) -> Result[Session, Error] {
  admission.write_text(session.terminal, text)?
  pump(session, 1000)
}

## Types a prompt and Enter.
export proc send(session: Session, prompt: Str) -> Result[Session, Error] {
  let typed = key(session, prompt)?
  key(typed, "\r")
}

proc trusted(session: Session) -> Result[Bool, Error] {
  Ok(TRUST in admission.squeeze(screen(session)?))
}

proc classified(session: Session) -> Result[admission.Admission?, Error] {
  admission.classify(screen(session)?)
}

## Answers the scratch folder's trust dialog, then waits up to a minute for the Code Mode line when it was requested.
export proc admit(start: Session) -> Result[Admitted, Error] {
  var session = start
  var limit = admission.now_millis()? + 60000
  while admission.now_millis()? < limit and !exited(session) {
    session = pump(session, 500)?
    if trusted(session)? or classified(session)? != null { break }
  }
  if trusted(session)? {
    session = key(session, "\x1b[B")?
    session = key(session, "\r")?
  }
  if !session.code_mode {
    session = pump(session, 10000)?
    return Ok(Admitted(session: session, state: null))
  }
  limit = admission.now_millis()? + 60000
  while admission.now_millis()? < limit and !exited(session) {
    session = pump(session, 500)?
    if classified(session)? != null { break }
  }
  let found = classified(session)?
  let state: admission.State = if found == null { .NoBanner } else { found.state }
  Ok(Admitted(session: session, state: state))
}

## Ends the session with SIGTERM to its group, then SIGKILL after 5 s, and closes the terminal; closing twice is harmless.
export proc close(session: Session) -> Result[Session, Error] {
  Ok(Session(terminal: admission.finish(session.terminal)?, code_mode: session.code_mode))
}

## The signal as the shell names it, with SIG.
export pure signal_name(name: Str) -> Str {
  f"SIG{name}"
}

## Restores the default action of the signal and sends it to this process, so the run ends as that signal ends it; stdout and stderr are flushed first.
export proc die_by(name: Str) -> Result[Int, Error] {
  let _ = io.flush_stdout()
  let _ = io.flush_stderr()
  process.set_signal_action(name, "default")?
  process.kill(process.current_pid()?, name)?
  Ok(128)
}
