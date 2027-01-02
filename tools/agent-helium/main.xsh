##! Runs the headless Helium that agents drive over CDP, apart from the everyday browser.

const HELP = """Usage: agent-helium [CHROMIUM_ARG ...]
       agent-helium open [URL] [CHROMIUM_ARG ...]
Run the Helium that agents and tools drive over CDP on 127.0.0.1, in the
foreground until it exits. It is headless and has its own profile, so it runs
beside the everyday browser. If it already has the port, it is left running and
the exit status is 0; a port held by another browser is refused.
  CHROMIUM_ARG  Passed to Helium after the launcher's own arguments.
  open          Open the same profile headed, on the same debugging port, so a
                person can sign in. URL defaults to https://x.com. Refused while
                the headless browser holds the port; quit it first.
  -h, --help    Show this help.
Environment:
  AGENT_HELIUM_PORT  Debugging port from 1 to 65535 (default 9222).
  HELIUM_APP         App to run a copy of (default /Applications/Helium.app).
Examples:
  agent-helium
  AGENT_HELIUM_PORT=9333 agent-helium https://example.com
  agent-helium open
"""

proc setting(name: Str, default: Str) -> Str {
  let given = env.get(name) ?? ""
  if given == "" { default } else { given }
}

proc refuse(message: Str, code: Int) {
  eprint f"agent-helium: {message}"
  exit code
}

## macOS sends "open Helium" (a Dock click, a link) to any process running from
## that app, headless ones included, and a headless browser it activated this
## way keeps taking the focus. A copy at another path is a different app to it.
## On APFS the copy shares its blocks with the original.
proc private_copy(app: Path, copy: Path) -> Result[Path, Error] {
  let current = copy / "Contents/Info.plist"
  if !current.exists()? or current.read_bytes()? != (app / "Contents/Info.plist").read_bytes()? {
    let staged = fp"{copy}.new"
    staged.remove()?
    copy.parent().mkdir(parents: true)?
    run cp -cR $app $staged
    copy.remove()?
    staged.rename(to: copy)?
  }
  Ok(copy / "Contents/MacOS/Helium")
}

proc launch(arguments: List[Str], headed: Bool) -> Result[Unit, Error] {
  let app = fp"{setting("HELIUM_APP", "/Applications/Helium.app")}"
  if !(app / "Contents/MacOS/Helium").exists()? { refuse(f"{app} is not a Helium app", 127) }
  let port_text = setting("AGENT_HELIUM_PORT", "9222")
  let port = port_text.parse_int() ?? 0
  if port < 1 or port > 65535 { refuse(f"AGENT_HELIUM_PORT must be from 1 to 65535, not {port_text}", 2) }

  let support = fp"{env.get("HOME")?}/Library/Application Support"
  let profile = support / "net.imput.helium-agent"
  let identity = f"--user-data-dir={profile}"

  # lsof and pgrep exit 1 when nothing matches.
  let owner = (run.text --accept=[0, 1] lsof -nP f"-iTCP:{port}" -sTCP:LISTEN -t).trim()
  if owner != "" {
    let command = run.text ps -ww -o args= -p $owner
    if identity in command {
      refuse(f"already running on 127.0.0.1:{port} (PID {owner})", if headed { 1 } else { 0 })
    }
    refuse(f"port {port} belongs to PID {owner}, which is not agent-helium; do not attach to it. Quit it, or set AGENT_HELIUM_PORT to a free port", 1)
  }
  let holder = run.text --accept=[0, 1] pgrep -f -- f"^/.*/Contents/MacOS/Helium .*--user-data-dir={profile} "
  if holder != "" { refuse(f"its profile is already in use on another port; quit that browser to use port {port}", 1) }

  let browser = private_copy(app, support / "net.imput.helium-agent-app/Helium.app")?
  eprint f"agent-helium: remote debugging on 127.0.0.1:{port}"
  let mode = if headed { [] } else { ["--headless=new"] }
  unix.exec(process.command_argv(browser, [
    browser.display(), f"--remote-debugging-port={port}", @mode, f"--user-data-dir={profile}",
    "--no-first-run", "--no-default-browser-check", @arguments,
  ]))?
  Ok(())
}

if args.len() > 0 and args[0] in ["-h", "--help"] {
  io.write_stdout(HELP)?
  exit 0
}
if args.len() > 0 and args[0] == "open" {
  let rest = args[1..]
  launch(if rest.is_empty() { ["https://x.com"] } else { rest }, true)?
} else {
  launch(args, false)?
}
