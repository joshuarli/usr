use probe

match probe.run_cli(args[1..], Path(args[0])) {
  Ok(status) => { exit status }
  Err(failure) => {
    eprint f"probe: {failure.message}"
    exit 1
  }
}
