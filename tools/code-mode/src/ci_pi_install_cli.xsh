use sync_pi

## Install the pinned Pi runtime for one target and print its release directory.
proc run_cli(argv: List[Str], root: Path) -> Int {
  if argv.len() != 3 {
    eprint "usage: ci_pi_install PREFIX TARGET CACHE"
    return 2
  }
  let pin = match sync_pi.load_pin(fp"{root}/tools/pi/runtime.pin.json") {
    Ok(found) => found
    Err(failure) => {
      eprint f"ci-pi-install: {failure.message}"
      return 1
    }
  }
  match sync_pi.install_release(Path(argv[0]), pin, argv[1], Path(argv[2])) {
    Ok(release) => {
      print f"{release}"
      0
    }
    Err(failure) => {
      eprint f"ci-pi-install: {failure.message}"
      1
    }
  }
}

exit run_cli(args[1..], Path(args[0]))
