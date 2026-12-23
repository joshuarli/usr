##! Fill the XSH locks from published releases.
##!
##! Usage:
##!   sh tools/sync/run-xsh.sh xsh_lock runtime TAG [--lock PATH]
##!   sh tools/sync/run-xsh.sh xsh_lock checker TAG [--lock PATH]
##!   sh tools/sync/run-xsh.sh xsh_lock library VERSION [--lock PATH]
##!
##! runtime downloads each target's raw xsh asset of the XSH release TAG (release-<40 hex>), checks it against the release's .sha256 sidecar and writes bootstrap/xsh-runtime.lock. checker does the same for the raw xsht asset and writes bootstrap/xsh-checker.lock; pin both at one TAG. library downloads the laputa-buildlib wheel VERSION from the stuff PyPI registry, checks every buildlib/xsh module against the wheel's RECORD and that it holds each buildlib module tools/sync/*.xsh imports, and writes bootstrap/xsh-library.lock. Every download and redirect must stay on HTTPS, and a lock is replaced only whole.

use sync_xsh_lock

const USAGE = "usage: xsh_lock.xsh runtime|checker|library RELEASE [--lock PATH]"

enum LockKind: Str { Runtime = "runtime", Checker = "checker", Library = "library" }

proc rows_for(kind: LockKind, release: Str) -> Result[List[Str], Error] {
  match kind {
    Runtime => sync_xsh_lock.product_rows(.Runtime, release)
    Checker => sync_xsh_lock.product_rows(.Checker, release)
    Library => sync_xsh_lock.library_rows(release, Path("tools/sync"))
  }
}

proc fill(kind: LockKind, release: Str, lock: Path) -> Result[Unit, Error] {
  sync_xsh_lock.write_lock(lock, rows_for(kind, release)?)
}

proc usage_error(detail: Str) -> Int {
  eprint $USAGE
  eprint f"xsh_lock.xsh: error: {detail}"
  2
}

proc entry(words: List[Str]) -> Int {
  if "-h" in words or "--help" in words {
    print $USAGE
    print "examples:"
    print "  sh tools/sync/run-xsh.sh xsh_lock runtime release-<40 hex>"
    print "  sh tools/sync/run-xsh.sh xsh_lock checker release-<40 hex>"
    print "  sh tools/sync/run-xsh.sh xsh_lock library 0.13.0"
    return 0
  }
  var positional: List[Str] = []
  var chosen: Str? = null
  var index = 0
  while index < words.len() {
    if words[index] == "--lock" {
      return usage_error("argument --lock: expected one argument") when index + 1 >= words.len()
      chosen = words[index + 1]
      index += 2
    } else {
      positional = positional.push(words[index])
      index += 1
    }
  }
  return usage_error("the following arguments are required: kind, release") when positional.len() < 2
  let kind = match positional[0] {
    "runtime" => Runtime
    "checker" => Checker
    "library" => Library
    else => { return usage_error(f"argument kind: invalid choice: {positional[0]} (choose from runtime, checker, library)") }
  }
  return usage_error("unrecognized arguments: " + positional[2..positional.len()].join(separator: " ")) when positional.len() > 2
  let lock = if let given = chosen { Path(given) } else { Path(f"bootstrap/xsh-{kind}.lock") }
  match fill(kind, positional[1], lock) {
    Ok(_) => 0
    Err(failure) => {
      eprint f"xsh_lock: {failure.message}"
      1
    }
  }
}

exit entry(args)
