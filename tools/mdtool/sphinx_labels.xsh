##! Resolve RST Sphinx label references from explicit, rooted project metadata.

use metadata
use git_history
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

proc document(entry: RelPath, relative: Str, ending: Str, text: Str) -> Document {
  let name = relative.byte_slice(0, length: relative.byte_len() - ending.byte_len())
  let is_rst = ending == ".rst"
  let clean = if is_rst { rst.scan(text).clean.join("\n") } else { myst.references(text) }
  Document(name:, file_path: entry.display(), text:, clean:, is_rst:)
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
        let content = root.read_regular(entry, max_bytes: 2 * 1024 * 1024)?
        if let Ok(text) = content.data.utf8() { view = view + [document(entry, relative, ending, text)] }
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

proc tracked_documents(root: FsRoot, names: List[Str], prefix: Str, patterns: List[Regex], suffixes: List[Str], snapshot: git_history.Tree?, contents: Map[Str]?) -> Result[List[Document], Error] {
  var result: List[Document] = []
  var seen: Map[Bool] = {}
  for file_path in names {
    if !file_path.starts_with(prefix) or file_path in seen { continue }
    let relative = file_path.byte_slice(prefix.byte_len())
    if excluded(patterns, relative) { continue }
    let entry = Path(file_path).require(RelPath)?
    if let ending = suffix_for(relative, suffixes) {
      if let supplied = contents {
        if let Ok(text) = supplied.get(file_path) { result += [document(entry, relative, ending, text)] }
      } else if let tree = snapshot {
        if let text = git_history.blob_text(tree, entry)? {
          result = result + [document(entry, relative, ending, text)]
        }
      } else {
        if root.stat(entry, follow_symlinks: false)?.kind != "file" { continue }
        let content = root.read_regular(entry, max_bytes: 2 * 1024 * 1024)?
        if let Ok(text) = content.data.utf8() { result = result + [document(entry, relative, ending, text)] }
      }
    }
    seen = seen.set(file_path, true)
  }
  Ok(result)
}


const RST_DIRECTIVE = rx"(?u)^(\s*)\.\.\s+([\w:.+-]+)::(.*)$"
const MYST_TREE = rx"""(?u)^\s{0,3}(`{3,}|:{3,})\{toctree\}"""
const MYST_INCLUDE = rx"""(?u)^\s{0,3}(?:`{3,}|:{3,})\{include\}\s+(\S+)"""
const TREE_OPTION = rx"(?u)^[\w-]+:\s"
const INDENT = rx"(?u)^\s*"
const SCHEME = rx"^[A-Za-z][A-Za-z0-9+.-]*:"
const ANGLED = rx"^.*<([^<>]+)>$"
const STAR = rx"[*?\[]"
const ORPHAN_RST = rx"(?mu)^:orphan:\s*$"
const ORPHAN_MYST = rx"(?mu)\A---\s*\n(?:.*\n)*?orphan:\s*true\s*\n"
const OPAQUE = ["sphinx_external_toc", "ablog", "sphinx_gallery.gen_gallery", "jupyter_book",
                "sphinx_click", "sphinx_click.ext", "autoapi.extension"]

type Tree = {entries: List[Str], expands: Bool}

pure indentation(line: Str) -> Int {
  let leading = INDENT.find(line)[0].text
  SCALAR.find(leading).len()
}

proc trees(doc: Document) -> List[Tree] {
  let lines = (if doc.is_rst { doc.clean } else { doc.text }).lines()
  var cursor = 0
  collect {
    while cursor < lines.len() {
      let line = lines[cursor]
      cursor += 1
      let directive = if doc.is_rst { RST_DIRECTIVE.captures(line) } else { MYST_TREE.captures(line) }
      if directive.len() < 2 { continue }
      if doc.is_rst and (directive.len() < 3 or directive[2].lower() != "toctree") { continue }
      var entries: List[Str] = []
      var expands = false
      let base = indentation(line)
      let fence = directive[1]
      while cursor < lines.len() {
        let raw = lines[cursor]
        let entry = raw.trim()
        if doc.is_rst {
          if entry != "" and indentation(raw) <= base { break }
        } else if entry.starts_with(fence) { break }
        cursor += 1
        if entry == "" { continue }
        let option = entry.starts_with(":") or (!doc.is_rst and (entry == "---" or (entries.is_empty() and TREE_OPTION.matches(entry))))
        if option {
          expands = expands or entry.starts_with(":glob:") or (!doc.is_rst and entry.starts_with("glob:"))
        } else {
          entries = entries + [entry]
        }
      }
      yield Tree(entries:, expands:)
    }
  }
}

pure relative_doc(doc: Str, target: Str) -> Str? {
  var chunks: List[Str] = if target.starts_with("/") { [] } else { doc.split("/")[..-1] }
  for part in target.split("/") {
    if part in ["", "."] { continue }
    if part == ".." {
      if chunks.len() == 0 { return null }
      chunks = chunks[..-1]
    } else {
      chunks = chunks + [part]
    }
  }
  chunks.join("/")
}

proc includes(doc: Document) -> List[Str] {
  collect {
    for line in (if doc.is_rst { doc.clean } else { doc.text }).lines() {
      let fields = if doc.is_rst { RST_DIRECTIVE.captures(line) } else { MYST_INCLUDE.captures(line) }
      if doc.is_rst {
        if fields.len() >= 4 and fields[2].lower() in ["include", "literalinclude"] { yield fields[3].trim() }
      } else if fields.len() >= 2 {
        yield fields[1]
      }
    }
  }
}

proc navigation(project: metadata.SphinxProject, docs: List[Document], prefix: Str, opaque: Bool, scopes: List[Str]) -> Result[List[links.Finding], Error] {
  if opaque { return Ok([]) }
  var by_name: Map[Bool] = {}
  for doc in docs { by_name = by_name.set(doc.name, true) }
  var children: Map[List[Str]] = {}
  var included_files: Map[Bool] = {}
  for doc in docs {
    for target in includes(doc) {
      if let normalized = relative_doc(doc.name, target) {
        included_files = included_files.set(prefix + normalized, true)
      }
    }
    var next: List[Str] = []
    for tree in trees(doc) {
      for entry in tree.entries {
        let titled = ANGLED.captures(entry)
        let name = (if titled.len() >= 2 { titled[1] } else { entry }).trim()
        if name == "self" or SCHEME.matches(name) { continue }
        guard let normalized = relative_doc(doc.name, name) else { continue }
        var target = normalized
        for ending in [".rst", ".md", ".txt"] {
          if !target.ends_with(ending) { continue }
          let stem = target.byte_slice(0, length: target.byte_len() - ending.byte_len())
          if stem in by_name {
            target = stem
            break
          }
        }
        if tree.expands and STAR.matches(name) {
          let pattern = glob(target)?
          next = next + [key for key in by_name.keys() if pattern.matches(key)]
        } else if target in by_name {
          next = next + [target]
        }
      }
    }
    children = children.set(doc.name, next)
  }
  var pending: List[Str] = [project.root_doc]
  var reached: Map[Bool] = {}
  while pending.len() > 0 {
    let name = pending[-1]
    pending = pending[..-1]
    if name in reached { continue }
    reached = reached.set(name, true)
    pending = pending + (children.get(name) ?? [])
  }
  var out: List[links.Finding] = []
  for doc in docs {
    if doc.name in reached or doc.file_path in included_files { continue }
    if [scope for scope in scopes if included(doc.file_path, scope)].is_empty() { continue }
    let lines = doc.text.lines()
    let head = lines[..if lines.len() > 30 { 30 } else { lines.len() }].join("\n")
    if ORPHAN_RST.matches(head) or ORPHAN_MYST.matches(doc.text) { continue }
    out = out + [links.Finding(file: doc.file_path, line: 1, col: 1, code: "L008", severity: "warn",
                               message: "document is not in any toctree; add it to one or mark it :orphan:", target: doc.name)]
  }
  Ok(out)
}

## Identify selected files for which the explicit Sphinx audit owns labels and navigation.
export pure covers(declared: metadata.Metadata, file_path: Str) -> Bool {
  for project in declared.sphinx {
    if included(file_path, project.source) and suffix_for(file_path, project.suffixes) != null { return true }
  }
  false
}

## Audit mixed RST/MyST project namespaces declared by explicit metadata.
## Only the selected documents produce findings, while unselected project docs supply labels.
export proc check(root: FsRoot, declared: metadata.Metadata, scopes: List[Str], tracked: List[Str]?, snapshot: git_history.Tree?) -> Result[List[links.Finding], Error] {
  check_from(root, declared, scopes, tracked, snapshot, null)
}

## Use already-validated bounded documents for the composite audit.
export proc check_from(root: FsRoot, declared: metadata.Metadata, scopes: List[Str], tracked: List[Str]?, snapshot: git_history.Tree?, contents: Map[Str]?) -> Result[List[links.Finding], Error] {
  var result: List[links.Finding] = []
  for project in declared.sphinx {
    if [scope for scope in scopes if included(scope, project.source) or included(project.source, scope)].is_empty() { continue }
    if ![ending for ending in project.suffixes if ending not in [".rst", ".md", ".mdx", ".markdown"]].is_empty() {
      return Err(ProjectError.Invalid(f"unsupported Sphinx label source suffix: {project.source}"))
    }
    let prefix = if project.source == "." { "" } else { project.source + "/" }
    let start = Path(project.source).require(RelPath)?
    if snapshot == null and root.stat(start, follow_symlinks: false)?.kind != "dir" {
      return Err(ProjectError.Invalid(f"Sphinx source must be a non-symlink directory: {project.source}"))
    }
    var patterns: List[Regex] = []
    for entry in project.exclude + ["_build"] { patterns = patterns + [glob(entry)?] }
    let docs = if let names = tracked {
      tracked_documents(root, names, prefix, patterns, project.suffixes, snapshot, contents)?
    } else {
      documents(root, start, prefix, patterns, project.suffixes)?
    }
    if [doc for doc in docs if doc.name == project.root_doc].is_empty() { continue }
    let known = labels(project, docs)
    let toc = prefix + "_toc.yml"
    let external = if let names = tracked { toc in names } else {
      if let Ok(info) = root.stat(Path(toc).require(RelPath)?, follow_symlinks: false) { info.kind == "file" } else { false }
    }
    let opaque = external or ![extension for extension in project.extensions if extension in OPAQUE].is_empty()
    result = result + navigation(project, docs, prefix, opaque, scopes)?
    for doc in docs {
      if [scope for scope in scopes if included(doc.file_path, scope)].is_empty() { continue }
      result = result + findings(doc, known, INTERSPHINX in project.extensions)
    }
  }
  Ok(result)
}
