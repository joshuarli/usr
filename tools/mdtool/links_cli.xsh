##! Draft links command: ordinary Markdown plus declared Sphinx labels and navigation.

use markdown_links as links
use source
use report
use metadata
use git_history
use repository_scope
use sphinx_labels
use site_routes
use rst_file_targets

error UsageError = Invalid(message: Str)

pure identity(finding: links.Finding) -> Str {
  finding.code + "\0" + finding.file + "\0" + finding.target
}

proc main() -> Result[Int, Error] {
  var home: Str? = null
  var untracked = false
  var since: Str? = null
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
    } else if !pos and word == "--since" {
      if i >= args.len() { return Err(UsageError.Invalid("--since requires a revision")) }
      since = args[i]
      i += 1
    } else if !pos and word.starts_with("--since=") {
      since = word.byte_slice(8)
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
  let selected = repository_scope.select(context, paths, false, true)?
  let base = context.base
  let root = context.root
  if since != null and !context.git { return Err(UsageError.Invalid("--since requires a Git repository")) }
  let declared = metadata.load(root)?
  var sphinx_scopes: List[Str] = []
  let names = [name for name in context.names if name not in context.sparse]
  let inventory = links.context(declared.sites, names, selected)
  var findings: List[links.Finding] = []
  for raw in selected {
    let relative = Path(raw).require(RelPath)?
    let file = relative.display()
    let name = file.lower()
    let sphinx = sphinx_labels.covers(declared, file)
    let ordinary = name.ends_with(".md") or name.ends_with(".markdown") or name.ends_with(".mdx")
    let is_rst = name.ends_with(".rst")
    if !ordinary and !is_rst and !sphinx {
      if name.ends_with(".mdx") {
        return Err(UsageError.Invalid(f"not a supported Markdown or declared Sphinx file: {file}"))
      }
      continue
    }
    if sphinx { sphinx_scopes = sphinx_scopes + [file] }
    if ordinary or is_rst {
      let content = source.read(root, base, relative)?
      if let bytes = content {
        let text = bytes.utf8()?
        let rows = if is_rst {
          rst_file_targets.check(root, base, file, text, null, inventory)?
        } else {
          links.check(root, base, file, text, null, inventory)?
        }
        findings = findings + rows
      }
    }
  }
  if !sphinx_scopes.is_empty() {
    findings = findings + sphinx_labels.check(root, declared, sphinx_scopes, if context.git { [name for name in context.names if name not in context.sparse] } else { null }, null)?
  }
  if let revision = since {
    let snapshot = git_history.open(base, revision)?
    let prior = repository_scope.Scope(base:, root:, git: true, names: snapshot.names, sparse: [])
    let old_files = repository_scope.select(prior, paths, false, false)?
    let old_metadata = git_history.blob_text(snapshot, p"mdtool.json")?
    let prior_declaration = if let text = old_metadata { metadata.decode(text)? } else { metadata.empty() }
    let old_inventory = links.context(prior_declaration.sites, snapshot.names, old_files)
    var baseline: Map[Bool] = {}
    for file in old_files {
      let name = file.lower()
      if !name.ends_with(".md") and !name.ends_with(".markdown") and !name.ends_with(".mdx") and !name.ends_with(".rst") { continue }
      let entry = Path(file).require(RelPath)?
      if let text = git_history.blob_text(snapshot, entry)? {
        let rows = if name.ends_with(".rst") {
          rst_file_targets.check(root, base, file, text, snapshot, old_inventory)?
        } else {
          links.check(root, base, file, text, snapshot, old_inventory)?
        }
        for finding in rows {
          baseline = baseline.set(identity(finding), true)
        }
      }
    }
    if old_metadata != null {
      for finding in sphinx_labels.check(root, prior_declaration, old_files, snapshot.names, snapshot)? {
        baseline = baseline.set(identity(finding), true)
      }
    } else if "mdtool.json" in snapshot.names {
      return Err(UsageError.Invalid("historical mdtool.json is not readable"))
    } else if !sphinx_scopes.is_empty() {
      for project in declared.sphinx {
        let conf = if project.source == "." { "conf.py" } else { project.source + "/conf.py" }
        if conf in snapshot.names {
          return Err(UsageError.Invalid(f"historical Sphinx project needs explicit mdtool.json; not reading {conf}"))
        }
      }
    }
    if old_metadata == null {
      for site in declared.sites {
        if [file for file in selected if site_routes.contains(site, file)].is_empty() { continue }
        if ![file for file in snapshot.names if site_routes.legacy_marker(site, file)].is_empty() {
          return Err(UsageError.Invalid(f"historical site needs explicit mdtool.json: {site.root}"))
        }
      }
    }
    findings = [finding for finding in findings if identity(finding) not in baseline]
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
