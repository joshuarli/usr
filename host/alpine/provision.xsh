##! Provision or verify an Alpine edge host: provision.xsh plan|apply|verify [server|desktop] [--all].

use prov_cli

proc main() -> Result[Int, Error] {
  let outcome = prov_cli.entry(args, prov_cli.real_host()?)?
  if outcome.message != "" { eprint $outcome.message }
  Ok(outcome.code)
}

match main() {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"home: {failure.message}"
    exit 1
  }
}
