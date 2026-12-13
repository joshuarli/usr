##! Pin a published usr-hook release or compare the pinned commit with the working tree: usr_hook_release_cli.xsh ROOT pin TAG | drift.

use sync_usr_hook
use usr_hook_release

const USAGE = "usage: usr-hook-release.sh pin TAG | drift"

proc pin(root: Path, tag: Str) -> Result[Int, Error] {
  let target = fp"{root}/tools/sync/usr-hook.pin.json"
  let built = usr_hook_release.build_pin(tag, usr_hook_release.release_sums(tag)?, usr_hook_release.release_sizes(tag)?)?
  target.write_atomic(usr_hook_release.render(built)?)?
  print f"pinned {tag} in tools/sync/usr-hook.pin.json"
  Ok(0)
}

proc drift(root: Path) -> Result[Int, Error] {
  let read = sync_usr_hook.read_pin(fp"{root}/tools/sync/usr-hook.pin.json")?
  if read.problem != "" {
    eprint f"usr_hook_release: {read.problem}"
    return Ok(1)
  }
  guard let found = read.pin else {
    print "no usr-hook release is pinned"
    return Ok(0)
  }
  let paths = usr_hook_release.drifted_paths(root, found.tag, usr_hook_release.release_inputs(root)?)?
  guard let changed = paths else {
    eprint f"{found.tag} is not in local history; fetch it to compare"
    return Ok(1)
  }
  for name in changed {
    print $name
  }
  Ok(if changed.is_empty() { 0 } else { 1 })
}

proc main() -> Result[Int, Error] {
  if args.len() == 3 and args[1] == "pin" {
    return match pin(Path(args[0]), args[2]) {
      Ok(code) => Ok(code)
      Err(failure) => {
        eprint f"usr_hook_release: {failure.message}"
        Ok(1)
      }
    }
  }
  if args.len() == 2 and args[1] == "drift" { return drift(Path(args[0])) }
  eprint $USAGE
  Ok(2)
}

exit main()?
