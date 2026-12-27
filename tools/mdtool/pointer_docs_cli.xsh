##! Draft documentation path pointer audit for explicit docstrings.

use metadata
use pointer_docs
use report
use repository_inventory

error UsageError = Invalid(message: Str)

proc main() -> Result[Int, Error] {
  if args.len() < 2 { return Err(UsageError.Invalid("expected ROOT and at least one path")) }
  let base = Path(args[0]).resolve()?
  let root = fs.open_root(base)?
  var scopes: List[Str] = []
  for value in args[1..] { scopes = scopes + [Path(value).require(RelPath)?.display()] }
  guard let paths = repository_inventory.tracked(base)? else {
    return Err(UsageError.Invalid("explicit docstring pointer preview requires a Git checkout"))
  }
  let found = pointer_docs.check(root, metadata.load(root)?, paths, scopes)?
  report.emit(found, scopes.len(), report.Options(quiet: true, verbose: false, json_lines: true))
}

match main() {
  Ok(code) => exit code
  Err(error) => {
    eprint f"mdtool: {error.message}"
    exit 2
  }
}
