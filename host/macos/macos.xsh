##! macos: snapshot, diff, apply and roll back selected macOS user preferences, or forward to macos lean.

use lean
use macos_prefs

proc host_platform() -> Result[macos_prefs.Platform, Error] {
  let host = system.uname()?
  Ok(if host.sysname == "Darwin" { macos_prefs.Darwin } else { macos_prefs.Elsewhere })
}

proc run_main() -> Result[Int, Error] {
  let argv = args[1..args.len()]
  if !argv.is_empty() and argv[0] == "lean" { return lean.main(@argv[1..argv.len()]) }
  let outcome = macos_prefs.run_cli(argv, host_platform()?)
  io.write_stdout(outcome.stdout)?
  io.write_stderr(outcome.stderr)?
  io.flush_stderr()?
  Ok(outcome.code)
}

match run_main() {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"macos: {failure.message}"
    exit 1
  }
}
