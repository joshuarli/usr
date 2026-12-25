##! The provider-switches SDK case against an installed Pi runtime: uses the given runtime, a bridge development install, or the user's installed runtime.

use sdk_cases
use xsh_test

proc runtime_for(root: Path) -> Result[Path, Error] {
  if args.len() > 1 { return Ok(Path(args[1])) }
  match env.get("PI_RUNTIME") {
    Ok(named) => if !named.is_empty() { return Ok(Path(named)) }
    Err(_) => {}
  }
  let bridge = root / "tools/subagent-bridge/node_modules"
  if bridge.exists()? {
    return Ok(bridge.resolve()?.parent())
  }
  let data = match env.get("XDG_DATA_HOME") {
    Ok(found) => if found.is_empty() { return Err(xsh_test.TestError.Failed("no Pi runtime: pass RUNTIME or install it")) } else { Path(found) }
    Err(_) => Path(env.get_or("HOME", "")?) / ".local/share"
  }
  let installed = data / "pi-runtime/current"
  if !installed.exists()? { return Err(xsh_test.TestError.Failed(f"no Pi runtime at {installed.display()}; install it or pass RUNTIME")) }
  Ok(installed)
}

let root = Path(args[0])
let runtime = runtime_for(root)?
match sdk_cases.test_provider_switches(root, runtime) {
  Ok(_) => print "PASS provider-switches-sdk"
  Err(failure) => {
    eprint f"FAIL provider-switches-sdk: {failure.message}"
    exit 1
  }
}
