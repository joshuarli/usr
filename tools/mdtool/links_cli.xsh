##! Draft links command: ordinary Markdown plus declared Sphinx labels and navigation.

use markdown_links as links
use source
use report
use metadata
use repository_inventory
use sphinx_labels

error UsageError = Invalid(message: Str)

proc main() -> Result[Int, Error] {
  var home = "."
  var paths: List[Str] = []
  var verbose = false
  var quiet = false
  var json_lines = false
  var pos = false
  var i = 0
  while i < args.len() {
    let word = args[i]
    i += 1
    if !pos and word == "--" {
      pos = true
    } else if !pos and word == "--root" {
      if i >= args.len() { return Err(UsageError.Invalid("--root requires a value")) }
      home = args[i]
      i += 1
    } else if !pos and word == "--verbose" {
      verbose = true
    } else if !pos and word == "--json" {
      json_lines = true
    } else if !pos and word == "--quiet" {
      quiet = true
    } else if !pos and word.starts_with("-") {
      return Err(UsageError.Invalid(f"unsupported draft links option: {word}"))
    } else {
      paths = paths + [word]
    }
  }
  if json_lines and verbose { return Err(UsageError.Invalid("--json and --verbose are mutually exclusive")) }
  if paths.is_empty() { return Err(UsageError.Invalid("draft links needs explicit documentation paths")) }
  let base = Path(home).resolve()?
  let root = fs.open_root(base)?
  let declared = metadata.load(root)?
  var visited: Map[Bool] = {}
  var sphinx_scopes: List[Str] = []
  var findings: List[links.Finding] = []
  for raw in paths |> sort() {
    let relative = Path(raw).require(RelPath)?
    let file = relative.display()
    let name = file.lower()
    if file in visited { continue }
    visited = visited.set(file, true)
    let sphinx = sphinx_labels.covers(declared, file)
    let ordinary = name.ends_with(".md") or name.ends_with(".markdown")
    if !ordinary and !sphinx {
      return Err(UsageError.Invalid(f"not a supported Markdown or declared Sphinx file: {file}"))
    }
    if sphinx { sphinx_scopes = sphinx_scopes + [file] }
    if ordinary {
      let content = source.read(root, base, relative)?
      if let bytes = content { findings = findings + links.check(root, base, file, bytes.utf8()?)? }
    }
  }
  if !sphinx_scopes.is_empty() {
    findings = findings + sphinx_labels.check(root, declared, sphinx_scopes, repository_inventory.tracked(base)?)?
  }
  report.emit(findings, visited.len(), report.Options(quiet:, verbose:, json_lines:))
}

match main() {
  Ok(code) => exit code
  Err(error) => {
    eprint f"mdtool: {error.message}"
    exit 2
  }
}
