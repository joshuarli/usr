##! upgrade.xsh plan|apply: bring an Alpine edge host to the newest edge packages.

use prov_sys
use tuning
use upgrade

proc main() -> Result[Int, Error] {
  let script = path.absolute(process.script_path()?)?
  let here = script.parent()
  let c = prov_sys.Context(mode: "", user: prov_sys.Account(name: "", uid: 0, gid: 0, home: Path("/")),
                           arch: "", cpu: tuning.parse_cpuinfo("", ""), authkey: "", root: "",
                           usr: here.parent().parent().display(), here: here.display(),
                           owner_uid: 0, owner_gid: 0, pause: 1s, skipped: [])
  let running = match system.uname() {
    Ok(info) => info.release
    Err(_) => ""
  }
  let outcome = upgrade.entry(args, c, unix.id()?.euid, running)?
  if outcome.message != "" { print $outcome.message }
  Ok(outcome.code)
}

match main() {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"home: {failure.message}"
    exit 1
  }
}
