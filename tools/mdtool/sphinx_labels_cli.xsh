##! Draft RST Sphinx label checker with explicit project metadata.

use metadata
use report
use sphinx_labels

error UsageError = Invalid(message: Str)

proc tracked(base: Path) -> Result[List[Str]?, Error> {
  let repo = run.capture --text git -c core.fsmonitor=false -C $base rev-parse --is-inside-work-tree
  if !repo.status.ok or repo.stdout.trim() != "true" { return Ok(null) }
  let listing = run.capture --text git -c core.fsmonitor=false -C $base ls-files --cached -t -z
  if !listing.status.ok { return Err(UsageError.Invalid(listing.stderr.trim())) }
  Ok([row.byte_slice(2) for row in listing.stdout.split("\0") if row.byte_len() > 2 and !row.starts_with("S ")])
}

proc main() -> Result[Int, Error] {
  if args.len() < 2 { return Err(UsageError.Invalid("expected ROOT and at least one path")) }
  let base = Path(args[0]).resolve()?
  let root = fs.open_root(base)?
  var scopes: List[Str] = []
  for value in args[1..] {
    scopes = scopes + [Path(value).require(RelPath)?.display()]
  }
  let declared = metadata.load(root)?
  let found = sphinx_labels.check(root, declared, scopes, tracked(base)?)?
  report.emit(found, scopes.len(), report.Options(quiet: true, verbose: false, json_lines: true))
}

match main() {
  Ok(code) => exit code
  Err(error) => {
    eprint f"mdtool: {error.message}"
    exit 2
  }
}
