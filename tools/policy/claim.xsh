use claim_core

match claim_core.run_cli(args, fs.cwd()?) {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"policy claim: {failure.message}"
    exit 1
  }
}
