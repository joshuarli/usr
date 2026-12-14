use matrix

match matrix.run_cli(args[1..], Path(args[0])) {
  Ok(status) => { exit status }
  Err(failure) => {
    eprint f"matrix: {failure.message}"
    exit 1
  }
}
