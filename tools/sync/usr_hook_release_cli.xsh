##! Pin a published usr-hook release or compare the pinned commit with the working tree: usr_hook_release_cli.xsh ROOT pin [TAG] | drift.
##! `drift --github-output FILE` appends drifted=true|false to FILE and exits 0, or exits 2 when the pin is unusable or its commit is not in local history.
##! `pin` without TAG pins HEAD's release, waiting for the pull request's usr-hook-release run to publish it, or does nothing when HEAD's hook sources match the pin.

use sync_usr_hook
use usr_hook_release

const USAGE = "usage: usr-hook-release.sh pin [TAG] | drift [--github-output FILE]"

proc write_pin(root: Path, tag: Str, sums: Str) -> Result[Int, Error] {
  let built = usr_hook_release.build_pin(tag, sums, usr_hook_release.release_sizes(tag)?)?
  fp"{root}/tools/sync/usr-hook.pin.json".write_atomic(usr_hook_release.render(built)?)?
  print f"pinned {tag} in tools/sync/usr-hook.pin.json"
  Ok(0)
}

proc pin_head(root: Path) -> Result[Int, Error] {
  let read = sync_usr_hook.read_pin(fp"{root}/tools/sync/usr-hook.pin.json")?
  if read.problem != "" {
    eprint f"usr_hook_release: {read.problem}"
    return Ok(1)
  }
  let pinned: Str? = if let found = read.pin { found.tag } else { null }
  guard let tag = usr_hook_release.head_release(root, pinned, usr_hook_release.release_inputs(root)?)? else {
    print "the hook sources match the pinned release; nothing to pin"
    return Ok(0)
  }
  write_pin(root, tag, usr_hook_release.await_sums(tag)?)
}

proc append_output(file: Path, line: Str) -> Result[Unit, Error] {
  let existing = match file.read_text() {
    Ok(text) => text
    Err(_) => ""
  }
  file.write_atomic(existing + line + "\n")
}

proc drift(root: Path, output: Path?) -> Result[Int, Error] {
  let unusable = if output == null { 1 } else { 2 }
  let read = sync_usr_hook.read_pin(fp"{root}/tools/sync/usr-hook.pin.json")?
  if read.problem != "" {
    eprint f"usr_hook_release: {read.problem}"
    return Ok(unusable)
  }
  var changed: List[Str] = []
  if let found = read.pin {
    guard let paths = usr_hook_release.drifted_paths(root, found.tag, usr_hook_release.release_inputs(root)?)? else {
      eprint f"{found.tag} is not in local history; fetch it to compare"
      return Ok(unusable)
    }
    changed = paths
  } else {
    print "no usr-hook release is pinned"
    if output == null { return Ok(1) }
  }
  for name in changed {
    print $name
  }
  if let file = output {
    let drifted = if changed.is_empty() { "false" } else { "true" }
    append_output(file, f"drifted={drifted}")?
    return Ok(0)
  }
  Ok(if changed.is_empty() { 0 } else { 1 })
}

proc reported(outcome: Result[Int, Error]) -> Result[Int, Error] {
  match outcome {
    Ok(code) => Ok(code)
    Err(failure) => {
      eprint f"usr_hook_release: {failure.message}"
      Ok(1)
    }
  }
}

proc main() -> Result[Int, Error] {
  if args.len() == 3 and args[1] == "pin" {
    let root = Path(args[0])
    return reported(write_pin(root, args[2], usr_hook_release.release_sums(args[2])?))
  }
  if args.len() == 2 and args[1] == "pin" { return reported(pin_head(Path(args[0]))) }
  if args.len() == 2 and args[1] == "drift" { return drift(Path(args[0]), null) }
  if args.len() == 4 and args[1] == "drift" and args[2] == "--github-output" { return drift(Path(args[0]), Path(args[3])) }
  eprint $USAGE
  Ok(2)
}

exit main()?
