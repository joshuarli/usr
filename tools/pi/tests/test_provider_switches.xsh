##! The provider-switches SDK case against an installed Pi runtime: uses the given runtime, a bridge development install, or the user's installed runtime.

use sdk_cases
use xsh_test

let root = Path(args[0])
let runtime = sdk_cases.runtime_for(root, if args.len() > 1 { args[1] } else { "" })?
match sdk_cases.test_provider_switches(root, runtime) {
  Ok(_) => print "PASS provider-switches-sdk"
  Err(failure) => {
    eprint f"FAIL provider-switches-sdk: {failure.message}"
    exit 1
  }
}
