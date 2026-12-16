##! Draft native audit dispatcher for links and duplicate-document checks.

use cli_options
use markdown_links as links
use markdown_references
use rst_file_targets
use duplicate_blocks as duplicates
use source
use report
use metadata
use git_history
use repository_scope
use sphinx_labels
use site_routes
use findings_policy as policy

error UsageError = Invalid(message: Str)

const DOC = rx"(?i)(?:^|/)[^/]+\.(?:md|markdown|mdx|rst)$|(?:^|/)llms(?:-full)?\.txt$"

## Identify in-root documentation aliases without reading or following them in scans.
export proc duplicate_aliases(context: repository_scope.Scope) -> Map[Bool] {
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
        unreadable += [policy.unreadable(file, true)]
      }
      continue
    }
    if let bytes = got {
      if let Ok(text) = bytes.utf8() { content = content.set(file, text) }
    }
  }
  let requested = [file for file in selected if file not in aliases]
  let findings = duplicates.findings(requested, content, code)
  var baseline: Map[Bool] = {}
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
    for finding in duplicates.findings(old_docs, old_content, code) {
      baseline = baseline.set(policy.identity(finding), true)
    }
  }
  report.emit(policy.finalize(context, findings, unreadable, baseline, ignored), selected.len(), output)
}

## Evaluate one Markdown document with the shared link target resolver.
export proc markdown(root: FsRoot, base: Path, file: Str, text: Str, snapshot: git_history.Tree?, inventory: links.Context) -> Result[List[links.Finding], Error] {
  let scan = markdown_references.scan(file, text)
  let line_rows = links.line_references(root, base, file, text, snapshot, inventory, false, scan.definition_lines)?
  let destinations = links.check_targets(root, base, file, text, snapshot, inventory, scan.targets)?
  Ok(scan.missing + line_rows + destinations + scan.unused)
}

## Decline a legacy-only historical project touched by the current report scope.
## Filenames are markers only: they never supply site or Sphinx policy.
export proc require_historical_declarations(declared: metadata.Metadata, selected: List[Str], old_names: List[Str]) -> Result[Unit, Error] {
  if [file for file in selected if sphinx_labels.covers(declared, file)].len() > 0 {
    for project in declared.sphinx {
      let conf = if project.source == "." { "conf.py" } else { project.source + "/conf.py" }
      if conf in old_names {
        return Err(UsageError.Invalid(f"historical Sphinx project needs explicit mdtool.json; not reading {conf}"))
      }
    }
  }
  for site in declared.sites {
    if [file for file in selected if site_routes.contains(site, file)].is_empty() { continue }
    if ![file for file in old_names if site_routes.legacy_marker(site, file)].is_empty() {
      return Err(UsageError.Invalid(f"historical site needs explicit mdtool.json: {site.root}"))
    }
  }
  Ok(())
}

## Run one of the shared links or duplicate audits with validated flags.
export proc execute(opts: cli_options.Options) -> Result[Int, Error] {
  let duplicate = opts.command == "dups"
  let home = opts.root
  let untracked = opts.untracked
  let since = opts.since
  let paths = opts.paths
  let code = opts.code
  let ignored = opts.ignore
  let verbose = opts.verbose
  let quiet = opts.quiet
  let json_lines = opts.json_lines
  let context = repository_scope.open(home, untracked)?
  let selected = repository_scope.select(context, paths, false, true)?
  let base = context.base
  let root = context.root
  if since != null and !context.git { return Err(UsageError.Invalid("--since requires a Git repository")) }
  if duplicate {
    let docs = if paths.is_empty() { [file for file in selected if DOC.matches(file)] } else { selected }
    return duplicates_report(context, docs, paths, since, code, ignored, report.Options(quiet:, verbose:, json_lines:))
  }
  let declared = metadata.load(root)?
  var sphinx_scopes: List[Str] = []
  let names = [name for name in context.names if name not in context.sparse]
  let inventory = links.context(declared.sites, names, selected)
  var findings: List[links.Finding] = []
  var unreadable: List[links.Finding] = []
  var baseline: Map[Bool] = {}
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
      let content = source.read(root, base, relative) ?? {
        |_error|
        unreadable += [policy.unreadable(file, true)]
        continue
      }
      if let bytes = content {
        let text = bytes.utf8()?
        let rows = if is_rst {
          rst_file_targets.check(root, base, file, text, null, inventory)?
        } else {
          markdown(root, base, file, text, null, inventory)?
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
    for file in old_files {
      let name = file.lower()
      if !name.ends_with(".md") and !name.ends_with(".markdown") and !name.ends_with(".mdx") and !name.ends_with(".rst") { continue }
      let entry = Path(file).require(RelPath)?
      if let text = git_history.blob_text(snapshot, entry)? {
        let rows = if name.ends_with(".rst") {
          rst_file_targets.check(root, base, file, text, snapshot, old_inventory)?
        } else {
          markdown(root, base, file, text, snapshot, old_inventory)?
        }
        for finding in rows {
          baseline = baseline.set(policy.identity(finding), true)
        }
      }
    }
    if old_metadata != null {
      for finding in sphinx_labels.check(root, prior_declaration, old_files, snapshot.names, snapshot)? {
        baseline = baseline.set(policy.identity(finding), true)
      }
    } else if "mdtool.json" in snapshot.names {
      return Err(UsageError.Invalid("historical mdtool.json is not readable"))
    } else {
      require_historical_declarations(declared, selected, snapshot.names)?
    }
  }
  report.emit(policy.finalize(context, findings, unreadable, baseline, ignored), selected.len(), report.Options(quiet:, verbose:, json_lines:))
}
