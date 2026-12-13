use lifecycle

match lifecycle.run_cli(args[1..], Path(args[0])) {
  Ok(status) => { exit status }
  Err(failure) => {
    eprint f"lifecycle: {failure.message}"
    exit 1
  }
}
