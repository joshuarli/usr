##! Draft links command: explicit ordinary Markdown files, verbose quiet text output.

use markdown_links as links
use source

error UsageError = Invalid(message: Str)

proc main() -> Result[Int, Error] {
  var home = "."
  var paths: List[Str] = []
  var verbose = false
  var quiet = false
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
    } else if !pos and word == "--quiet" {
      quiet = true
    } else if !pos and word.starts_with("-") {
      return Err(UsageError.Invalid(f"unsupported draft links option: {word}"))
    } else {
      paths = paths + [word]
    }
  }
  if !verbose or !quiet or paths.is_empty() {
    return Err(UsageError.Invalid("draft links needs --verbose --quiet and explicit ordinary Markdown files"))
  }
  let base = Path(home).resolve()?
  let root = fs.open_root(base)?
  var visited: Map[Bool] = {}
  var findings: List[links.Finding] = []
  for raw in paths |> sort() {
    let relative = Path(raw).require(RelPath)?
    let file = relative.display()
    let name = file.lower()
    if !name.ends_with(".md") and !name.ends_with(".markdown") {
      return Err(UsageError.Invalid(f"not an ordinary Markdown file: {file}"))
    }
    if file in visited { continue }
    visited = visited.set(file, true)
    let content = source.read(root, base, relative)?
    if let bytes = content { findings = findings + links.check(root, base, file, bytes.utf8()?)? }
  }
  var failed = false
  for item in findings {
    print f"{item.file}:{item.line}:{item.col}: {item.severity} {item.code} {item.message}: {item.target}"
    if item.severity == "error" { failed = true }
  }
  Ok(if failed { 1 } else { 0 })
}

match main() {
  Ok(code) => exit code
  Err(error) => {
    eprint f"mdtool: {error.message}"
    exit 2
  }
}
