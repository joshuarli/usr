##! Draft RST Sphinx label checker with explicit project metadata.

use metadata
use repository_inventory
use report
use sphinx_labels

error UsageError = Invalid(message: Str)

proc main() -> Result[Int, Error] {
  if args.len() < 2 { return Err(UsageError.Invalid("expected ROOT and at least one path")) }
  let base = Path(args[0]).resolve()?
  let root = fs.open_root(base)?
  var scopes: List[Str] = []
  for value in args[1..] {
    scopes = scopes + [Path(value).require(RelPath)?.display()]
  }
  let declared = metadata.load(root)?
  let found = sphinx_labels.check(root, declared, scopes, repository_inventory.tracked(base)?)?
  report.emit(found, scopes.len(), report.Options(quiet: true, verbose: false, json_lines: true))
}

match main() {
  Ok(code) => exit code
  Err(error) => {
    eprint f"mdtool: {error.message}"
    exit 2
  }
}
