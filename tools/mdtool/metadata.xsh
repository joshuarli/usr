##! Explicit Sphinx and documentation-pointer inputs for the Python-free mdtool.

## Invalid explicit metadata reported as a command usage error.
export error MetadataError = Invalid(message: Str)
## Inputs to Sphinx label, toctree, and orphan checks.
export type SphinxProject = {
  source: Str,
  root_doc: Str,
  suffixes: List[Str],
  exclude: List[Str],
  extensions: List[Str],
  autosectionlabel_prefix_document: Bool,
}
## A sourced pointer explicitly supplied for a Python docstring.
export type Docstring = {path: Str, line: Int, text: Str}
## A static site’s framework and repository-relative root (or '.' for the checkout).
export type Site = {root: Str, kind: Str}
## Root-scoped metadata for the audit.
## `records` names files or directories whose text describes past states of the repository.
export type Metadata = {sphinx: List[SphinxProject], docstrings: List[Docstring], sites: List[Site], records: List[Str]}

## Optional filename relative to the audited root.
export const FILE = "mdtool.json"

pure invalid(message: Str) -> MetadataError {
  MetadataError.Invalid(f"{FILE}: {message}")
}

pure object(value: Any, allowed: List[Str], label: Str) -> Result[Map[Any], Error] {
  let fields = value.require(Map[Any]) ?? { |_error| return Err(invalid(f"{label} must be an object")) }
  for key in fields.keys() {
    if !(key in allowed) { return Err(invalid(f"unknown {label} member: {key}")) }
  }
  Ok(fields)
}

pure array(value: Any, label: Str) -> Result[List[Any], Error] {
  let found = value.require(List[Any]) ?? { |_error| return Err(invalid(f"{label} must be an array")) }
  Ok(found)
}

pure string(value: Any, label: Str) -> Result[Str, Error] {
  let text = value.require(Str) ?? { |_error| return Err(invalid(f"{label} must be a string")) }
  if text.trim() == "" { return Err(invalid(f"{label} must not be empty")) }
  Ok(text)
}

pure strings(value: Any, label: Str) -> Result[List[Str], Error] {
  var out: List[Str] = []
  for entry in array(value, label)? {
    let text = string(entry, label)?
    if text in out { return Err(invalid(f"duplicate {label} entry: {text}")) }
    out = out + [text]
  }
  Ok(out)
}

pure relative(path: Str) -> Bool {
  if "\\" in path or "\0" in path { return false }
  for part in path.split("/") {
    if part in ["", ".", "..", ".git"] { return false }
  }
  true
}

pure project(input: Any) -> Result[SphinxProject, Error] {
  let m = object(input, ["source", "root_doc", "suffixes", "exclude", "extensions", "autosectionlabel_prefix_document"], "sphinx project")?
  let source = string(m.get("source") ?? null, "source")?
  if source != "." and !relative(source) { return Err(invalid("source must be a repository-relative directory or '.'")) }
  let root_doc = string(m.get("root_doc") ?? "index", "root_doc")?
  if !relative(root_doc) { return Err(invalid("root_doc must be relative to source")) }
  let suffixes = strings(m.get("suffixes") ?? [".rst"], "suffixes")?
  if suffixes.is_empty() { return Err(invalid("suffixes must not be empty")) }
  for suffix in suffixes {
    if !suffix.starts_with(".") or suffix == "." or "/" in suffix or "\\" in suffix {
      return Err(invalid(f"invalid document suffix: {suffix}"))
    }
  }
  let exclude = strings(m.get("exclude") ?? [], "exclude")?
  let extensions = strings(m.get("extensions") ?? [], "extensions")?
  let prefix = (m.get("autosectionlabel_prefix_document") ?? false).require(Bool) ?? {
    |_error| return Err(invalid("autosectionlabel_prefix_document must be a Boolean"))
  }
  Ok(SphinxProject(source: source, root_doc: root_doc, suffixes: suffixes, exclude: exclude,
                   extensions: extensions, autosectionlabel_prefix_document: prefix))
}

pure docstring(input: Any) -> Result[Docstring, Error] {
  let m = object(input, ["path", "line", "text"], "docstring")?
  let path = string(m.get("path") ?? null, "path")?
  if !relative(path) or !path.ends_with(".py") { return Err(invalid("docstring path must name a repository-relative .py file")) }
  let line = (m.get("line") ?? null).require(Int) ?? { |_error| return Err(invalid("docstring line must be an integer")) }
  if line < 1 { return Err(invalid("docstring line must be positive")) }
  let text = string(m.get("text") ?? null, "text")?
  Ok(Docstring(path: path, line: line, text: text))
}

## Default when the audited root has no metadata file.
export pure empty() -> Metadata {
  Metadata(sphinx: [], docstrings: [], sites: [], records: [])
}

## Decode the optional repository metadata; this never opens or executes a source file.
export proc decode(text: Str) -> Result[Metadata, Error] {
  let raw = json.decode(text) ?? { |error| return Err(invalid(error.message)) }
  let m = object(raw, ["version", "sphinx", "docstrings", "sites", "records"], "metadata")?
  let version = (m.get("version") ?? null).require(Int) ?? { |_error| return Err(invalid("version must be 1")) }
  if version != 1 { return Err(invalid("version must be 1")) }
  var sphinx: List[SphinxProject] = []
  var sources: List[Str] = []
  for item in array(m.get("sphinx") ?? [], "sphinx")? {
    let found = project(item)?
    if found.source in sources { return Err(invalid(f"duplicate Sphinx source: {found.source}")) }
    sources = sources + [found.source]
    sphinx = sphinx + [found]
  }
  var docstrings: List[Docstring] = []
  var locations: List[Str] = []
  for item in array(m.get("docstrings") ?? [], "docstrings")? {
    let found = docstring(item)?
    let location = f"{found.path}:{found.line}"
    if location in locations { return Err(invalid(f"duplicate docstring: {location}")) }
    locations = locations + [location]
    docstrings = docstrings + [found]
  }
  var sites: List[Site] = []
  var roots: List[Str] = []
  for item in array(m.get("sites") ?? [], "sites")? {
    let fields = object(item, ["root", "kind"], "site")?
    let root = string(fields.get("root") ?? null, "site root")?
    if root != "." and !relative(root) { return Err(invalid("site root must be repository-relative or '.'")) }
    let kind = string(fields.get("kind") ?? null, "site kind")?
    if kind not in ["vitepress", "vuepress", "docusaurus", "astro", "mkdocs", "mdbook"] {
      return Err(invalid(f"unknown site kind: {kind}"))
    }
    if root in roots { return Err(invalid(f"duplicate site root: {root}")) }
    roots = roots + [root]
    sites = sites + [Site(root:, kind:)]
  }
  let records = strings(m.get("records") ?? [], "records")?
  for entry in records {
    if !relative(entry) { return Err(invalid(f"records entry must be a repository-relative path: {entry}")) }
  }
  Ok(Metadata(sphinx: sphinx, docstrings: docstrings, sites: sites, records:))
}

## Read optional explicit metadata from a held checkout root. Missing metadata
## means no projects or docstrings; unreadable, oversized and symlinked inputs fail.
export proc load(root: FsRoot) -> Result[Metadata, Error] {
  let listing = root.children(p".")?
  if !listing.enumeration_succeeded or listing.state != "complete" {
    return Err(invalid("cannot determine whether metadata exists"))
  }
  let names = [entry.name() for entry in listing.children]
  if FILE not in names { return Ok(empty()) }
  let file = root.read_regular(p"mdtool.json", max_bytes: 2 * 1024 * 1024)?
  decode(file.data.utf8()?)
}
