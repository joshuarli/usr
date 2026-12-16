##! Resolve RST Sphinx label references from explicit, rooted project metadata.

use metadata
use rst_anchors as rst
use markdown_anchors as markdown
use myst_labels as myst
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

type Document = {name: Str, file_path: Str, text: Str, clean: Str, is_rst: Bool}

pure suffix_for(name: Str, suffixes: List[Str]) -> Str? {
  for ending in suffixes {
    if name.ends_with(ending) { return ending }
  }
  null
}

proc document(root: FsRoot, entry: RelPath, relative: Str, ending: Str) -> Result[Document, Error] {
  let content = root.read_regular(entry, max_bytes: 2 * 1024 * 1024)?
  let text = content.data.utf8()?
  let name = relative.byte_slice(0, length: relative.byte_len() - ending.byte_len())
  let is_rst = ending == ".rst"
  let clean = if is_rst { rst.scan(text).clean.join("\n") } else { myst.references(text) }
  Ok(Document(name:, file_path: entry.display(), text:, clean:, is_rst:))
}

proc documents(root: FsRoot, directory: RelPath, prefix: Str, patterns: List[Regex], suffixes: List[Str]) -> Result[List[Document], Error] {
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
      view = view + documents(root, entry, prefix, patterns, suffixes)?
    } else if kind == "file" {
      if let ending = suffix_for(relative, suffixes) {
        view = view + [document(root, entry, relative, ending)?]
      }
    }
  }
  Ok(view)
}

proc labels(project: metadata.SphinxProject, docs: List[Document]) -> Map[Bool] {
  var names: Map[Bool] = {}
  for item in BUILTINS { names = names.set(item, true) }
  for doc in docs {
    if doc.is_rst {
      for line in doc.clean.lines() {
        let fields = TARGET.captures(line)
        if fields.len() >= 2 and (fields.len() < 3 or fields[2].trim() == "") {
          names = names.set(rst.name(fields[1]), true)
        }
      }
    } else {
      for name in myst.labels(doc.text) { names = names.set(rst.name(name), true) }
    }
    let explicit = if doc.is_rst { NAMED } else { rx"(?m)^:name:\s+(.+?)\s*$" }
    for entry in explicit.find(doc.text) {
      let fields = explicit.captures(entry.text)
      names = names.set(rst.name(fields[1]), true)
    }
    if AUTO in project.extensions {
      let headings = if doc.is_rst { rst.headings(doc.text).headings } else { markdown.scan(doc.text, doc.file_path.ends_with(".mdx"), "").headings }
      for heading in headings {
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
    let role = if doc.is_rst { ROLE } else { myst.role() }
    for hit in role.find(doc.clean) {
      let fields = role.captures(hit.text)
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

proc tracked_documents(root: FsRoot, names: List[Str], prefix: Str, patterns: List[Regex], suffixes: List[Str]) -> Result[List[Document], Error] {
  var result: List[Document] = []
  var seen: Map[Bool] = {}
  for file_path in names {
    if !file_path.starts_with(prefix) or file_path in seen { continue }
    let relative = file_path.byte_slice(prefix.byte_len())
    if excluded(patterns, relative) { continue }
    let entry = Path(file_path).require(RelPath)?
    if root.stat(entry, follow_symlinks: false)?.kind != "file" { continue }
    if let ending = suffix_for(relative, suffixes) {
      result = result + [document(root, entry, relative, ending)?]
    }
    seen = seen.set(file_path, true)
  }
  Ok(result)
}

## Audit mixed RST/MyST project namespaces declared by explicit metadata.
## Only the selected documents produce findings, while unselected project docs supply labels.
export proc check(root: FsRoot, declared: metadata.Metadata, scopes: List[Str], tracked: List[Str]?) -> Result[List[links.Finding], Error] {
  var result: List[links.Finding] = []
  for project in declared.sphinx {
    if [scope for scope in scopes if included(scope, project.source) or included(project.source, scope)].is_empty() { continue }
    if ![ending for ending in project.suffixes if ending not in [".rst", ".md", ".mdx", ".markdown"]].is_empty() {
      return Err(ProjectError.Invalid(f"unsupported Sphinx label source suffix: {project.source}"))
    }
    let prefix = if project.source == "." { "" } else { project.source + "/" }
    let start = Path(project.source).require(RelPath)?
    if root.stat(start, follow_symlinks: false)?.kind != "dir" {
      return Err(ProjectError.Invalid(f"Sphinx source must be a non-symlink directory: {project.source}"))
    }
    var patterns: List[Regex] = []
    for entry in project.exclude + ["_build"] { patterns = patterns + [glob(entry)?] }
    let docs = if let names = tracked {
      tracked_documents(root, names, prefix, patterns, project.suffixes)?
    } else {
      documents(root, start, prefix, patterns, project.suffixes)?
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
