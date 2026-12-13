use journey

match journey.run_cli(args[1..], Path(args[0])) {
  Ok(status) => { exit status }
  Err(failure) => {
    eprint f"journey: {failure.message}"
    exit 1
  }
}
