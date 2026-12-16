##! Standalone read-only repository-context audits.
use cli_options
use consumer_findings as consumers
use router
use pointer_audit as pointers
use prose_pointers as prose
use markdown_links as links
use repository_scope
use source
use metadata
use git_history
use report

const ROOT_DOC = rx"(?i)^readme\\.(?:md|mdx|markdown|rst)$"
type Read = {findings: List[links.Finding], unavailable: List[links.Finding], count: Int}

pure identity(row: links.Finding) -> Str { row.code + "\0" + row.file + "\0" + row.target }

proc inspect(ctx: repository_scope.Scope, opts: cli_options.Options, snapshot: git_history.Tree?) -> Result[Read, Error] {
  let all = [name for name in ctx.names if name not in ctx.sparse]
  let selected = if opts.paths.is_empty() and (opts.command != "router" or snapshot != null) { all } else {
    repository_scope.select(ctx, opts.paths, false, snapshot == null)?
  }
  var paths = if opts.command == "consumers" { all } else { selected }
  if opts.command == "router" {
    paths += [file for file in all if (file == "AGENTS.md" or ROOT_DOC.matches(file)) and file not in paths]
  }
  let declared = if opts.command == "consumers" { metadata.empty() } else if let tree = snapshot {
    if let text = git_history.blob_text(tree, p"mdtool.json")? { metadata.decode(text)? } else { metadata.empty() }
  } else { metadata.load(ctx.root)? }
  var content: Map[Str] = {}
  var unavailable: List[links.Finding] = []
  for name in paths {
    let file = Path(name).require(RelPath)?
    if let tree = snapshot {
      if let text = git_history.blob_text(tree, file)? { content = content.set(name, text) }
    } else {
      let read = source.read(ctx.root, ctx.base, file) ?? {
        |_error|
        let message = if name in selected { "file is missing or unreadable" } else { "context file is missing or unreadable; analysis may be incomplete" }
        unavailable += [links.Finding(file: name, line: 1, col: 1, code: "IO01", severity: "note", message:, target: name)]
        continue
      }
      if let bytes = read {
        if let Ok(text) = bytes.utf8() { content = content.set(name, text) }
      }
    }
  }
  let rows = if opts.command == "consumers" {
    consumers.findings(selected, all, content)
  } else if opts.command == "router" {
    router.findings(paths, content, all, [item.root for item in declared.sites] + [item.source for item in declared.sphinx], opts.max_lines ?? 150)
  } else {
    var explicit: Map[List[prose.Comment]] = {}
    for item in declared.docstrings {
      explicit = explicit.set(item.path, (explicit.get(item.path) ?? []) + [prose.Comment(line: item.line, text: item.text)])
    }
    var sources: List[pointers.Source] = []
    for file in selected {
      if let Ok(text) = content.get(file) {
        sources += [pointers.Source(file:, text:, explicit: explicit.get(file) ?? [])]
      }
    }
    pointers.check(sources, paths, opts.labels)?
  }
  Ok(Read(findings: rows, unavailable:, count: paths.len()))
}

## Read an audit's current and optional historical repository contexts and emit its report.
export proc execute(opts: cli_options.Options) -> Result[Int, Error] {
  if opts.command == "pointers" { let _pattern = pointers.label_pattern(opts.labels)? }
  let ctx = repository_scope.open(opts.root, opts.untracked)?
  if opts.since != null and !ctx.git { return Err(cli_options.UsageError.Invalid("--since requires a Git repository")) }
  let current = inspect(ctx, opts, null)?
  var baseline: Map[Bool] = {}
  if let revision = opts.since {
    let tree = git_history.open(ctx.base, revision)?
    let prior = repository_scope.Scope(base: ctx.base, root: ctx.root, names: tree.names, git: true, sparse: [])
    for row in inspect(prior, opts, tree)?.findings { baseline = baseline.set(identity(row), true) }
  }
  let chosen = [row for row in current.findings + current.unavailable if identity(row) not in baseline and row.code not in opts.ignore]
  let extra = if opts.command == "consumers" { "; runtime-built paths cannot be resolved" } else { "" }
  report.emit_with_summary(chosen, current.count, report.Options(quiet: opts.quiet, verbose: opts.verbose, json_lines: opts.json_lines), extra)
}
