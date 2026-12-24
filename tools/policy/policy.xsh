use policy_cli

match policy_cli.run_cli(args, fs.cwd()?) {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"policy {if args[0..1] == ["generate"] { "generation" } else { "toggle" }}: {failure.message}"
    exit 1
  }
}
