##! Documentation path findings emitted from explicit docstring records.

use markdown_links as links
use metadata

const DOC = rx"""(?u)(?:\b(?:[A-Za-z0-9_.-]+/)*[A-Za-z0-9_.-]+\.(?:mdx?|rst)\b|\bdocs/[\w./-]+|\bREADME(?:\.(?:mdx?|rst))?\b|\bAGENTS\.md\b)"""
const TRAILER = rx"[./]+$"
const TOKEN_START = rx"[^ \n]*\z"
const UNSAFE = rx"://|[*{}$<>]"
const DOC_FILE = rx"(?i)\.(?:md|markdown|mdx|rst)$"
const VENDORED = rx"(?:^|/)(?:vendor(?:ed)?|third[_-]party|node_modules|external)/"

pure nested(file_path: Str, scope: Str) -> Bool {
  scope == "." or file_path == scope or file_path.starts_with(scope + "/")
}

pure beside(file_path: Str, target: Str) -> Str? {
  var parts = file_path.split("/")[..-1]
  for piece in target.split("/") {
    if piece in ["", "."] { continue }
    if piece == ".." {
      if parts.is_empty() { return null }
      parts = parts[..-1]
    } else {
      parts = parts + [piece]
    }
  }
  if parts.is_empty() { "." } else { parts.join("/") }
}

type Index = {files: Map[Bool], dirs: Map[Bool], basenames: Map[Int]}

proc index(root: FsRoot, paths: List[Str]) -> Result[Index, Error] {
  var files: Map[Bool] = {}
  var dirs: Map[Bool] = {}
  var basenames: Map[Int] = {}
  for file_path in paths {
    if file_path in files { continue }
    let entry = Path(file_path).require(RelPath)?
    let state = root.stat(entry, follow_symlinks: false) ?? { |_error| continue }
    if state.kind != "file" { continue }
    files = files.set(file_path, true)
    let name = entry.name()
    basenames = basenames.set(name, (basenames.get(name) ?? 0) + 1)
    var prefix = ""
    for piece in file_path.split("/")[..-1] {
      prefix = if prefix == "" { piece } else { prefix + "/" + piece }
      dirs = dirs.set(prefix, true)
    }
  }
  Ok(Index(files:, dirs:, basenames:))
}

pure documentation(docstring: metadata.Docstring, inventory: Index) -> List[links.Finding] {
  collect {
    for match_at in DOC.find(docstring.text) {
      let target = TRAILER.replace(match_at.text, with: "")
      let before = docstring.text.byte_slice(0, length: match_at.start)
      let word = TOKEN_START.find(before)
      let token = (if word.is_empty() { "" } else { word[0].text }) + match_at.text
      if UNSAFE.matches(token) or token.starts_with("/") or token.starts_with("~") { continue }
      let adjacent = beside(docstring.path, target)
      let line = docstring.line + before.split("\n").len() - 1
      let resolved = target in inventory.files or (adjacent ?? "") in inventory.files
      let unique = "/" not in target and (inventory.basenames.get(target) ?? 0) == 1
      if resolved or unique {
        yield links.Finding(file: docstring.path, line:, col: 1, code: "P001", severity: "note",
                            message: "comment points to repository documentation", target:)
      } else if "/" in target and DOC_FILE.matches(target) and target not in inventory.dirs and (adjacent ?? "") not in inventory.dirs {
        let first = target.split("/")[0]
        let local = beside(docstring.path, first)
        if first in inventory.dirs or (local ?? "") in inventory.dirs {
          yield links.Finding(file: docstring.path, line:, col: 1, code: "P004", severity: "warn",
                              message: "comment points to a missing document", target:)
        }
      }
    }
  }
}

## Audit documentation path pointers supplied explicitly for checked-out Python files.
## No source file or destination file is opened, and no Python syntax is interpreted.
export proc check(root: FsRoot, declared: metadata.Metadata, paths: List[Str], scopes: List[Str]) -> Result[List[links.Finding], Error] {
  let inventory = index(root, paths)?
  var found: List[links.Finding] = []
  for entry in declared.docstrings {
    if entry.path not in inventory.files or VENDORED.matches(entry.path) { continue }
    if [scope for scope in scopes if nested(entry.path, scope)].is_empty() { continue }
    found = found + documentation(entry, inventory)
  }
  Ok(found)
}
