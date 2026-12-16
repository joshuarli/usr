##! Resolve RST Sphinx label references from explicit, rooted project metadata.

use metadata
use rst_anchors as rst
use markdown_links as links

const TARGET = rx"""(?u)^\s*\.\.\s+_(`[^`]+`|[^:`][^:]*):(?:\s+(.*))?$"""
const NAMED = rx"(?mu)^\s+:name:\s+(.+?)\s*$"
const ROLE = rx"""(?u)(?<![\w`]):(?:std:)?ref:`((?:[^`\n]|\n(?![ \t]*\n))+)`"""
const EXPLICIT = rx"^(.*?)\s*<([^<>]+)>$"
const SPACE = rx"(?u)\s+"
const SCALAR = rx"(?su)."
const GLOB_PART = rx"(?su)\*\*|."
const REGEX_SPECIAL = [".", "^", "$", "+", "{", "}", "[", "]", "(", ")", "|", "\\"]
const BUILTINS = ["genindex", "modindex", "py-modindex", "search"]
const AUTO = "sphinx.ext.autosectionlabel"
const INTERSPHINX = "sphinx.ext.intersphinx"

error ProjectError = Invalid(message: Str)

pure included(file_path: Str, scope: Str) -> Bool {
  scope == "." or file_path == scope or file_path.starts_with(scope + "/")
}

proc excluded(patterns: List[Regex], file_path: Str) -> Bool {
  var prefix = ""
  for name in file_path.split("/") {
    prefix = if prefix == "" { name } else { prefix + "/" + name }
    if ![pattern for pattern in patterns if pattern.matches(prefix)].is_empty() { return true }
  }
  false
}

proc glob(pattern: Str) -> Result[Regex, Error] {
  let parts = GLOB_PART.find(rx"/+$".replace(pattern, with: ""))
  var expr = "(?u)^"
  for part in parts {
    let ch = part.text
    expr += match ch {
      "**" => ".*"
      "*" => "[^/]*"
      "?" => "[^/]"
      else => if ch in REGEX_SPECIAL { "\\" + ch } else { ch }
    }
  }
  regex.compile(expr + r"\z")
}

type Document = {name: Str, file_path: Str, text: Str, clean: Str}

proc documents(root: FsRoot, directory: RelPath, prefix: Str, patterns: List[Regex]) -> Result[List[Document], Error] {
  let listing = root.children(directory)?
  if !listing.enumeration_succeeded or listing.state != "complete" {
    return Err(ProjectError.Invalid(f"cannot enumerate Sphinx project directory: {directory}"))
  }
  var view: List[Document] = []
  for entry in listing.children {
    let name = entry.name()
    if name == ".git" { continue }
    let file_path = entry.display()
    let relative = file_path.byte_slice(prefix.byte_len())
    if excluded(patterns, relative) { continue }
    let kind = root.stat(entry, follow_symlinks: false)?.kind
    if kind == "dir" {
      view = view + documents(root, entry, prefix, patterns)?
    } else if kind == "file" and relative.ends_with(".rst") {
      let content = root.read_regular(entry, max_bytes: 2 * 1024 * 1024)?
      let text = content.data.utf8()?
      let name = relative.byte_slice(0, length: relative.byte_len() - 4)
      view = view + [{name: name, file_path: file_path, text: text, clean: rst.scan(text).clean.join("\n")}]
    }
  }
  Ok(view)
}

proc labels(project: metadata.SphinxProject, docs: List[Document]) -> Map[Bool] {
  var names: Map[Bool] = {}
  for item in BUILTINS { names = names.set(item, true) }
  for doc in docs {
    for line in doc.clean.lines() {
      let fields = TARGET.captures(line)
      if fields.len() >= 2 and (fields.len() < 3 or fields[2].trim() == "") {
        names = names.set(rst.name(fields[1]), true)
      }
    }
    for entry in NAMED.find(doc.text) {
      let fields = NAMED.captures(entry.text)
      names = names.set(rst.name(fields[1]), true)
    }
    if AUTO in project.extensions {
      for heading in rst.headings(doc.text).headings {
        let value = if project.autosectionlabel_prefix_document { doc.name + ":" + heading.title } else { heading.title }
        names = names.set(rst.name(value), true)
      }
    }
  }
  names
}

proc findings(doc: Document, known: Map[Bool], intersphinx: Bool) -> List[links.Finding] {
  let choices = [key for key in known.keys() if key not in BUILTINS] |> sort()
  collect {
    for hit in ROLE.find(doc.clean) {
      let fields = ROLE.captures(hit.text)
      let normalized = SPACE.replace(fields[1].trim(), with: " ")
      let explicit = EXPLICIT.captures(normalized)
      let label = if explicit.len() >= 3 { explicit[2].trim() } else { normalized }
      let key = rst.name(label)
      if label == "" or key in known or (intersphinx and ":" in key) { continue }
      let before = doc.clean.byte_slice(0, length: hit.start).split("\n")
      let line = before.len()
      let col = SCALAR.find(before[-1]).len() + 1
      let matches = key.close_matches(choices, limit: 1)
      let qualifier = if intersphinx { "; intersphinx may resolve it" } else { "" }
      let suggestion = if matches.is_empty() { "" } else { f"; did you mean {matches[0]}?" }
      yield links.Finding(file: doc.file_path, line:, col:, code: "L007", severity: if intersphinx { "note" } else { "error" },
                          message: "Sphinx label is not defined" + qualifier + suggestion, target: label)
    }
  }
}

proc tracked_documents(root: FsRoot, names: List[Str], prefix: Str, patterns: List[Regex]) -> Result[List[Document], Error] {
  var result: List[Document] = []
  var seen: Map[Bool] = {}
  for file_path in names {
    if !file_path.starts_with(prefix) or !file_path.ends_with(".rst") or file_path in seen { continue }
    let relative = file_path.byte_slice(prefix.byte_len())
    if excluded(patterns, relative) { continue }
    let entry = Path(file_path).require(RelPath)?
    if root.stat(entry, follow_symlinks: false)?.kind != "file" { continue }
    let content = root.read_regular(entry, max_bytes: 2 * 1024 * 1024)?
    let text = content.data.utf8()?
    let name = relative.byte_slice(0, length: relative.byte_len() - 4)
    result = result + [{name: name, file_path: file_path, text: text, clean: rst.scan(text).clean.join("\n")}]
    seen = seen.set(file_path, true)
  }
  Ok(result)
}

## Audit explicit RST project namespaces; mixed MyST/RST sources are not supported by this slice.
## Only the selected documents produce findings, while unselected project docs supply labels.
export proc check(root: FsRoot, declared: metadata.Metadata, scopes: List[Str], tracked: List[Str]?) -> Result[List[links.Finding], Error] {
  var result: List[links.Finding] = []
  for project in declared.sphinx {
    if [scope for scope in scopes if included(scope, project.source) or included(project.source, scope)].is_empty() { continue }
    if project.suffixes != [".rst"] {
      return Err(ProjectError.Invalid(f"Sphinx label preview requires an RST-only source: {project.source}"))
    }
    let prefix = if project.source == "." { "" } else { project.source + "/" }
    let start = Path(project.source).require(RelPath)?
    if root.stat(start, follow_symlinks: false)?.kind != "dir" {
      return Err(ProjectError.Invalid(f"Sphinx source must be a non-symlink directory: {project.source}"))
    }
    var patterns: List[Regex] = []
    for entry in project.exclude + ["_build"] { patterns = patterns + [glob(entry)?] }
    let docs = if let names = tracked {
      tracked_documents(root, names, prefix, patterns)?
    } else {
      documents(root, start, prefix, patterns)?
    }
    if [doc for doc in docs if doc.name == project.root_doc].is_empty() { continue }
    let known = labels(project, docs)
    for doc in docs {
      if [scope for scope in scopes if included(doc.file_path, scope)].is_empty() { continue }
      result = result + findings(doc, known, INTERSPHINX in project.extensions)
    }
  }
  Ok(result)
}
