##! Draft links command: ordinary Markdown plus declared Sphinx labels and navigation.

use markdown_links as links
use source
use report
use metadata
use repository_scope
use sphinx_labels

error UsageError = Invalid(message: Str)

proc main() -> Result[Int, Error] {
  var home: Str? = null
  var untracked = false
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
    } else if !pos and word.starts_with("--root=") {
      home = word.byte_slice(7)
    } else if !pos and word == "--untracked" {
      untracked = true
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
  let context = repository_scope.open(home, untracked)?
  let selected = repository_scope.select(context, paths, false)?
  let base = context.base
  let root = context.root
  let declared = metadata.load(root)?
  var sphinx_scopes: List[Str] = []
  var findings: List[links.Finding] = []
  for raw in selected {
    let relative = Path(raw).require(RelPath)?
    let file = relative.display()
    let name = file.lower()
    let sphinx = sphinx_labels.covers(declared, file)
    let ordinary = name.ends_with(".md") or name.ends_with(".markdown")
    if !ordinary and !sphinx {
      if name.ends_with(".rst") or name.ends_with(".mdx") {
        return Err(UsageError.Invalid(f"not a supported Markdown or declared Sphinx file: {file}"))
      }
      continue
    }
    if sphinx { sphinx_scopes = sphinx_scopes + [file] }
    if ordinary {
      let content = source.read(root, base, relative)?
      if let bytes = content { findings = findings + links.check(root, base, file, bytes.utf8()?)? }
    }
  }
  if !sphinx_scopes.is_empty() {
    findings = findings + sphinx_labels.check(root, declared, sphinx_scopes, if context.git { [name for name in context.names if name not in context.sparse] } else { null })?
  }
  report.emit(findings, selected.len(), report.Options(quiet:, verbose:, json_lines:))
}

match main() {
  Ok(code) => exit code
  Err(error) => {
    eprint f"mdtool: {error.message}"
    exit 2
  }
}
