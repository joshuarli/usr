##! Draft native audit dispatcher for links and duplicate-document checks.

use markdown_links as links
use rst_file_targets
use duplicate_blocks as duplicates
use source
use report
use metadata
use git_history
use repository_scope
use sphinx_labels
use site_routes

error UsageError = Invalid(message: Str)

pure identity(finding: links.Finding) -> Str {
  let target = if finding.code == "D001" { rx":\d+-\d+".replace(finding.target, with: "") } else { finding.target }
  finding.code + "\0" + finding.file + "\0" + target
}

const DOC = rx"(?i)(?:^|/)[^/]+\.(?:md|markdown|mdx|rst)$|(?:^|/)llms(?:-full)?\.txt$"
const IGNORE_CODE = rx"^(?:L00[1-9]|R00[1-6]|C00[1-3]|P00[1-4]|D001|T00[0-5]|IO01)$"

proc duplicate_aliases(context: repository_scope.Scope) -> Map[Bool] {
  var known: Map[Bool] = {}
  for name in context.names { known = known.set(name, true) }
  var aliases: Map[Bool] = {}
  for file in context.names {
    if !DOC.matches(file) { continue }
    let entry = Path(file).require(RelPath) ?? { |_error| continue }
    let info = context.root.stat(entry, follow_symlinks: false) ?? { |_error| continue }
    if info.kind != "symlink" { continue }
    let target = fp"{context.base}/{entry}".resolve() ?? { |_error| continue }
    let relative = target.relative_to(context.base).require(RelPath) ?? { |_error| continue }
    let name = relative.display()
    if name != file and name in known { aliases = aliases.set(file, true) }
  }
  aliases
}

proc unreadable_duplicate_input(context: repository_scope.Scope, entry: RelPath) -> Bool {
  let kind = source.kind(context.root, context.base, entry) ?? ""
  if kind == "dir" { return false }
  let raw = context.root.stat(entry, follow_symlinks: false) ?? { |_error| return true }
  raw.kind != "symlink" or DOC.matches(entry.display())
}

proc duplicates_report(context: repository_scope.Scope, selected: List[Str], paths: List[Str], since: Str?, code: Bool, ignored: List[Str], output: report.Options) -> Result[Int, Error] {
  let aliases = duplicate_aliases(context)
  var content: Map[Str] = {}
  var unreadable: List[links.Finding] = []
  for file in selected {
    let entry = Path(file).require(RelPath)?
    let got = source.read(context.root, context.base, entry) ?? {
      |_error|
      if unreadable_duplicate_input(context, entry) {
        unreadable += [{file, line: 1, col: 1, code: "IO01", severity: "note", message: "file is missing or unreadable", target: file}]
      }
      continue
    }
    if let bytes = got {
      if let Ok(text) = bytes.utf8() { content = content.set(file, text) }
    }
  }
  let requested = [file for file in selected if file not in aliases]
  var findings = duplicates.findings(requested, content, code) + unreadable
  if let revision = since {
    let snapshot = git_history.open(context.base, revision)?
    let prior = repository_scope.Scope(base: context.base, root: context.root, git: true, names: snapshot.names, sparse: [])
    let old_files = repository_scope.select(prior, paths, false, false)?
    let old_docs = [file for file in old_files if file not in aliases and DOC.matches(file)]
    var old_content: Map[Str] = {}
    for file in old_docs {
      let entry = Path(file).require(RelPath)?
      if let text = git_history.blob_text(snapshot, entry)? {
        old_content = old_content.set(file, text)
      }
    }
    var baseline: Map[Bool] = {}
    for finding in duplicates.findings(old_docs, old_content, code) {
      baseline = baseline.set(identity(finding), true)
    }
    findings = [finding for finding in findings if identity(finding) not in baseline]
  }
  report.emit([finding for finding in findings if finding.code not in ignored], selected.len(), output)
}

proc main() -> Result[Int, Error] {
  let duplicate = args.len() > 0 and args[0] == "dups"
  let explicit_links = args.len() > 0 and args[0] == "links"
  var code = false
  var ignored: List[Str] = []
  var home: Str? = null
  var untracked = false
  var since: Str? = null
  var paths: List[Str] = []
  var verbose = false
  var quiet = false
  var json_lines = false
  var pos = false
  var i = if duplicate or explicit_links { 1 } else { 0 }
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
    } else if !pos and duplicate and word == "--code" {
      code = true
    } else if !pos and duplicate and word == "--ignore" {
      if i >= args.len() { return Err(UsageError.Invalid("--ignore requires a code")) }
      ignored += [args[i]]
      i += 1
    } else if !pos and duplicate and word.starts_with("--ignore=") {
      ignored += [word.byte_slice(9)]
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
  if duplicate {
    let invalid = [item for item in ignored if !IGNORE_CODE.matches(item)] |> sort()
    if !invalid.is_empty() { return Err(UsageError.Invalid("unknown ignore code: " + invalid.join(", "))) }
    let docs = if paths.is_empty() { [file for file in selected if DOC.matches(file)] } else { selected }
    return duplicates_report(context, docs, paths, since, code, ignored, report.Options(quiet:, verbose:, json_lines:))
  }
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
