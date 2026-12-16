##! Run all mdtool checks over one bounded repository input per revision.

use cli_options
use repository_scope as scope
use git_history
use source
use metadata
use markdown_links as links
use links_cli
use rst_file_targets
use sphinx_labels
use reference_entry as refs
use consumer_findings as consumers
use duplicate_blocks as dups
use context_audits
use pointer_audit
use router
use check_findings as composite
use findings_policy as policy
use report

const DOC = rx"(?i)\.(?:md|markdown|mdx|rst)$|(?:^|/)llms(?:-full)?\.txt$"
const GITHUB = rx"(?i)github\.com[/:]([\w.-]+/[\w.-]+?)(?:\.git)?(?:[/?#)\s]|$)"
type Batch = {rows: List[links.Finding], unavailable: List[links.Finding], count: Int, config: Str, declared: metadata.Metadata, selected: List[Str]}

proc origin(repo: scope.Scope) -> Str? {
  if !repo.git { return null }
  let base = repo.base
  let got = run.capture --text git -c core.fsmonitor=false -C $base config --get remote.origin.url
  if !got.status.ok { return null }
  let found = GITHUB.captures(got.stdout.trim())
  if found.len() < 2 { null } else { found[1].lower() }
}

proc inspect(repo: scope.Scope, opts: cli_options.Options, old: git_history.Tree?, aliases: Map[Bool], origin_name: Str?, requested: List[Str]) -> Result[Batch, Error] {
  let names = [name for name in repo.names if name not in repo.sparse]
  let selected = if requested.is_empty() { names } else { scope.select(repo, requested, false, old == null)? }
  let docs = [file for file in selected if DOC.matches(file)]
  var selected_index: Map[Bool] = {}
  for file in selected { selected_index = selected_index.set(file, true) }
  var content: Map[Str] = {}
  var unreadable: List[links.Finding] = []
  for name in names {
    let file = Path(name).require(RelPath)?
    if let tree = old {
      if let text = git_history.blob_text(tree, file)? { content = content.set(name, text) }
    } else {
      let got = source.read(repo.root, repo.base, file) ?? {
        |_error|
        unreadable += [policy.unreadable(name, name in selected_index)]
        continue
      }
      if let bytes = got {
        if let Ok(text) = bytes.utf8() { content = content.set(name, text) }
      }
    }
  }
  let declared = if let Ok(raw) = content.get("mdtool.json") {
    metadata.decode(raw)?
  } else if "mdtool.json" in names {
    let message = if old == null { "mdtool.json is not readable" } else { "historical mdtool.json is not readable" }
    return Err(cli_options.UsageError.Invalid(message))
  } else if old == null and "mdtool.json" not in repo.names {
    # Explicit project metadata can be supplied before it is staged, just as in
    # standalone audits. This path was not part of the inventory above.
    metadata.load(repo.root)?
  } else { metadata.empty() }
  let inv = links.with_contents(links.context(declared.sites, names, selected), content)
  var link_rows: List[links.Finding] = []
  for file in docs {
    if let Ok(text) = content.get(file) {
      let rows = if file.lower().ends_with(".rst") {
        rst_file_targets.check(repo.root, repo.base, file, text, old, inv)?
      } else {
        links_cli.markdown(repo.root, repo.base, file, text, old, inv)?
      }
      link_rows += rows
    }
  }
  let sphinx_scopes = [file for file in docs if sphinx_labels.covers(declared, file)]
  link_rows += sphinx_labels.check_from(repo.root, declared, sphinx_scopes, names, old, content)?
  let ref_rows = refs.findings(repo, refs.Batch(names:, selected: docs, contents: content, sites: declared.sites, origin: origin_name))
  let consumer_rows = consumers.findings(docs, names, content)
  let pointer_rows = context_audits.pointer_rows(names, names, content, declared, opts.labels)?
  let dup_rows = dups.findings([file for file in names if DOC.matches(file) and file not in aliases], content, opts.code)
  let router_rows = router.findings(names, content, names, [item.root for item in declared.sites] + [item.source for item in declared.sphinx], opts.max_lines ?? 150)
  let rows = composite.combine(composite.Checks(links: link_rows, refs: ref_rows, consumers: consumer_rows,
    pointers: pointer_rows, dups: dup_rows, router: router_rows), selected, docs, requested)
  Ok(Batch(rows:, unavailable: unreadable, count: names.len(), config: content.get("agents.toml") ?? "", declared:, selected:))
}

## Dispatch explicit or default check through current and historical shared input maps.
export proc execute(opts: cli_options.Options) -> Result[Int, Error] {
  let _label = pointer_audit.label_pattern(opts.labels)?
  let repo = scope.open(opts.root, opts.untracked)?
  if opts.since != null and !repo.git { return Err(cli_options.UsageError.Invalid("--since requires a Git repository")) }
  let aliases = links_cli.duplicate_aliases(repo)
  let origin_name = origin(repo)
  var requested: List[Str] = []
  for name in opts.paths { requested += [scope.normalize(name)?] }
  let current = inspect(repo, opts, null, aliases, origin_name, requested)?
  var baseline: Map[Bool] = {}
  if let revision = opts.since {
    let tree = git_history.open(repo.base, revision)?
    if "mdtool.json" not in tree.names {
      links_cli.require_historical_declarations(current.declared, current.selected, tree.names)?
    }
    let old = scope.Scope(base: repo.base, root: repo.root, git: true, names: tree.names, sparse: [])
    for row in inspect(old, opts, tree, aliases, origin_name, requested)?.rows {
      baseline = baseline.set(policy.identity(row), true)
    }
  }
  let active = policy.finalize_with_config(repo, current.rows, current.unavailable, baseline, opts.ignore, current.config)
  report.emit(active, current.count, report.Options(quiet: opts.quiet, json_lines: opts.json_lines, verbose: opts.verbose))
}
