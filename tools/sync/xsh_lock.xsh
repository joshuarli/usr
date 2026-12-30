##! Fill the XSH locks from published releases.
##!
##! Usage:
##!   sh tools/sync/run-xsh.sh xsh_lock runtime TAG [--lock PATH]
##!   sh tools/sync/run-xsh.sh xsh_lock portable TAG [--lock PATH]
##!   sh tools/sync/run-xsh.sh xsh_lock checker TAG [--lock PATH]
##!   sh tools/sync/run-xsh.sh xsh_lock library VERSION [--lock PATH]
##!
##! runtime downloads each target's raw xsh asset of the XSH release TAG (release-<40 hex>), checks it against the release's .sha256 sidecar and writes bootstrap/xsh-runtime.lock. While bootstrap/xsh-runtime-portable.lock exists it moves with that lock: runtime also pins the plain x86-64 runtime of the release portable-<40 hex>, or writes neither lock when there is none. portable writes only that second lock, for the revision the runtime lock (--lock) already pins. checker does the same for the raw xsht asset and writes bootstrap/xsh-checker.lock (and bootstrap/xsh-checker-portable.lock while it exists, for the raw portable xsht asset); pin both at one TAG. library downloads the laputa-buildlib wheel VERSION from the stuff PyPI registry, checks every buildlib/xsh module against the wheel's RECORD and that it holds each buildlib module tools/sync/*.xsh imports, and writes bootstrap/xsh-library.lock. Every download and redirect must stay on HTTPS, and a lock is replaced only whole.

use sync_xsh_lock

const USAGE = "usage: xsh_lock.xsh runtime|portable|checker|library RELEASE [--lock PATH]"

enum LockKind: Str { Runtime = "runtime", Portable = "portable", Checker = "checker", Library = "library" }

proc fill(kind: LockKind, release: Str, lock: Path) -> Result[Unit, Error] {
  let portable = sync_xsh_lock.portable_lock(lock)
  match kind {
    Runtime => {
      let rows = sync_xsh_lock.product_rows(.Runtime, release)?
      if fs.stat(portable) is Ok(_) { sync_xsh_lock.write_lock(portable, [sync_xsh_lock.portable_row(.Runtime, release)?])? }
      sync_xsh_lock.write_lock(lock, rows)
    }
    Portable => {
      let pinned = sync_xsh_lock.x86_revision(lock)?
      if release != f"release-{pinned}" { return Err(error.failure(f"{lock} pins release-{pinned}, not {release}")) }
      let product: sync_xsh_lock.Product = match lock.name() { "xsh-checker.lock" => .Checker, else => .Runtime }
      sync_xsh_lock.write_lock(portable, [sync_xsh_lock.portable_row(product, release)?])
    }
    Checker => {
      let rows = sync_xsh_lock.product_rows(.Checker, release)?
      if fs.stat(portable) is Ok(_) { sync_xsh_lock.write_lock(portable, [sync_xsh_lock.portable_row(.Checker, release)?])? }
      sync_xsh_lock.write_lock(lock, rows)
    }
    Library => sync_xsh_lock.write_lock(lock, sync_xsh_lock.library_rows(release, Path("tools/sync"))?)
  }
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
    print "  sh tools/sync/run-xsh.sh xsh_lock portable release-<40 hex>"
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
    "portable" => Portable
    "checker" => Checker
    "library" => Library
    else => { return usage_error(f"argument kind: invalid choice: {positional[0]} (choose from runtime, portable, checker, library)") }
  }
  return usage_error("unrecognized arguments: " + positional[2..positional.len()].join(separator: " ")) when positional.len() > 2
  let lock = if let given = chosen { Path(given) } else if kind == .Portable { Path("bootstrap/xsh-runtime.lock") } else { Path(f"bootstrap/xsh-{kind}.lock") }
  match fill(kind, positional[1], lock) {
    Ok(_) => 0
    Err(failure) => {
      eprint f"xsh_lock: {failure.message}"
      1
    }
  }
}

exit entry(args)
