##! The Pi launcher names the extensions of the pinned runtime profile and a profile outside the pin is refused.

use sync_pi
use xsh_test

const ROOT = "/runtime with spaces"
const TARGET = "darwin-arm64"

type Profile = {name: Str, suffix: Str}

proc profiles() -> List[Profile] {
  [Profile(name: "full", suffix: "ts"), Profile(name: "headless-usr", suffix: "js")]
}

proc test_launcher_uses_the_selected_profile() -> Result[Unit, Error] {
  for profile in profiles() {
    let launcher = sync_pi.wrapper(Path(ROOT), profile.name)
    xsh_test.has(profile.name, launcher, f"pi-subagents/index.{profile.suffix}'")?
    xsh_test.has(profile.name, launcher, "\"$@\"")?
    xsh_test.has(profile.name, launcher, "PI_OFFLINE=1")?
    xsh_test.has(profile.name, launcher, "PI_SKIP_VERSION_CHECK=1 PI_PROGRAM_STATUS=1")?
    xsh_test.has(profile.name, launcher, "pi-devin-local/extensions/index.js")?
    xsh_test.has(profile.name, launcher, "if [ -f ")?
    xsh_test.has(profile.name, launcher, "set -- --extension ")?
    xsh_test.has(profile.name, launcher, "'/runtime with spaces/node_modules/")?
  }
  Ok()
}

proc test_unknown_profile_is_refused(root: Path, base: Path) -> Result[Unit, Error] {
  let pinned = sync_pi.load_pin(fp"{root}/tools/pi/runtime.pin.json")?
  let document = json.set(pinned.value, ["profile"], "unknown")?
  let location = fp"{base}/unknown-profile.pin.json"
  location.write(json.encode(document)?)?
  let unknown = sync_pi.load_pin(location)?
  xsh_test.same("profile", unknown.profile, "unknown")?
  match sync_pi.pin_entry(unknown, TARGET) {
    Ok(_) => { return Err(xsh_test.TestError.Failed("a pin with an unknown profile was accepted")) }
    Err(failure) => { xsh_test.expect(failure is sync_pi.PiError.Refused, f"unexpected failure: {failure.message}")? }
  }
  xsh_test.expect(!sync_pi.version_matches(Path(ROOT), "unknown"), "version_matches accepted an unknown profile")
}

proc run_case(name: Str, root: Path) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  match name {
    "launcher-uses-the-selected-profile" => test_launcher_uses_the_selected_profile()
    "unknown-profile-is-refused" => test_unknown_profile_is_refused(root, scratch.host_path()?)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

const CASES = ["launcher-uses-the-selected-profile", "unknown-profile-is-refused"]

let root = Path(args[0])
let selected = if args.len() > 1 { args[1..] } else { CASES }
var failures = 0
for name in selected {
  if !xsh_test.report(name, run_case(name, root)) { failures += 1 }
}
if failures > 0 {
  eprint f"{failures} of {selected.len()} cases failed"
  exit 1
}
print f"{selected.len()} cases passed"
