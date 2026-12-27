use action_lock
use expressions
use model
use rules
use security
use structure
use unicode
use uses

const CLI = {
  gnu: {prog: "workflow-lint", status: 2},
  profile: {form: "--profile PROFILE", default: "default",
            help: "correctness, default, or strict (default: default)"},
  format: {form: "--format FORMAT", default: "text",
           help: "text or json (default: text)"},
  select: {form: "--select ID,...", default: "", help: "Filter the profile to these comma-separated rule IDs"},
  files: {form: "...FILE", kind: "Path", help: "YAML paths (default: discover workflows and actions in Git)"},
  help: {form: "-h --help", default: false, stop: true, hidden: true},
}
const HELP = """
Lint GitHub Actions workflows and action metadata.
Exit status is 0 for clean input, 1 for findings, and 2 for usage or operational errors.

--version prints the name and version.

Example: workflow-lint --profile=strict --format=json -- .github/workflows/ci.yml

Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""

type Arguments = {profile: Str, format: Str, select: Str, files: List[Path], help: Bool}
type Options = {profile: rules.Profile, format: rules.OutputFormat, selected: List[rules.Rule], files: List[Path]}

error LintError =
  UnknownProfile(value: Str) |
  UnknownFormat(value: Str) |
  UnknownRules(ids: List[Str]) |
  DiscoveryFailed |
  NonUtf8Filename(file: Path) |
  Symlink(file: Path) |
  NotRegularFile(file: Path) |
  ReadSource(file: Path, cause: Error) |
  ComposeSource(file: Path, cause: Error)

pure options(arguments: Arguments) -> Result[Options, LintError] {
  let profile = arguments.profile.require(rules.Profile) ?? { |error| return Err(LintError.UnknownProfile(arguments.profile)) }
  let format = arguments.format.require(rules.OutputFormat) ?? { |error| return Err(LintError.UnknownFormat(arguments.format)) }
  var selected: List[rules.Rule] = []
  var unknown: List[Str] = []
  for id in arguments.select.split(",") {
    let name = id.trim()
    if name == "" { continue }
    match name.require(rules.Rule) {
      Ok(rule) => { selected = selected.push(rule) }
      Err(_) => { unknown = unknown.push(name) }
    }
  }
  if !unknown.is_empty() {
    return Err(LintError.UnknownRules(unknown |> sort() |> unique-by .))
  }
  Ok(Options(profile: profile, format: format, selected: selected, files: arguments.files))
}

pure workflow_file(location: Path) -> Bool {
  let parts = location.components()
  let name = location.basename()
  parts.len() == 3 and parts[0] == p".github" and parts[1] == p"workflows" and
    !(name in [".yml", ".yaml"]) and
    (name.ends_with(".yml") or name.ends_with(".yaml"))
}

# Search the whole repository also from a subdirectory; the paths found are relative to the current directory.
proc discover() -> Result[List[Path], Error] {
  let up = run.capture --text git rev-parse --show-cdup
  let listing = run.capture --bytes git ls-files -z --cached --others --exclude-standard --full-name ":/"
  if !listing.status.ok {
    return Err(LintError.DiscoveryFailed())
  }
  var found: List[Path] = []
  let names = listing.stdout.split(b"\0") |> unique-by .
  for name in names {
    if name.is_empty() { continue }
    let tracked = Path.parse_bytes(name)?
    if !(workflow_file(tracked) or model.action_path(tracked)) { continue }
    let location = if up.stdout.trim() == "" { tracked } else { Path(up.stdout.trim()).normalize() / tracked }
    if let Ok(info) = fs.stat(location, follow_symlinks: false) {
      if info.kind in ["file", "symlink"] { found = found.push(location) }
    }
  }
  Ok(found)
}

pure display(location: Path, root: Str) -> Str {
  let given = location.display()
  if !given.starts_with("/") or root == "" { return given }
  let base = Path(root).components()
  let parts = location.normalize().components()
  var common = 0
  while common < base.len() and common < parts.len() and base[common] == parts[common] {
    common = common + 1
  }
  let relative = ([".." for _ in range(base.len() - common)] + [part.display() for part in parts[common..]]).join(separator: "/")
  if relative == "" { "." } else { relative }
}

pure scanning(docs: List[model.Document], source: Str, location: Path, locked: List[Str]) -> List[rules.Diagnostic] {
  let is_action = model.action_file(location, docs)
  var found: List[rules.Diagnostic] = []
  for doc in docs {
    found = found + model.duplicates(doc) + structure.findings(doc, is_action)
    if doc[0].kind == "mapping" { found = found + security.findings(doc, is_action) }
  }
  found + expressions.findings(docs) + uses.findings(docs, source, location.display(), locked)
}

proc lint(location: Path, root: Str, cwd: Path, chosen: Options, lock: List[action_lock.Workflow]) -> Result[List[rules.Finding], Error] {
  let _ = location.bytes().utf8() ?? { |error| return Err(LintError.NonUtf8Filename(location)) }
  let info = fs.stat(location, follow_symlinks: false) ?? { return Err(LintError.ReadSource(location, cause: .)) }
  if info.kind == "symlink" { return Err(LintError.Symlink(location)) }
  if info.kind != "file" { return Err(LintError.NotRegularFile(location)) }
  let content = with directory = fs.open_root(location.parent())? {
    let leaf = Path(location.basename()).require(RelPath)?
    directory.read_regular(leaf, max_bytes: 16 * 1024 * 1024)
  } ?? { return Err(LintError.ReadSource(location, cause: .)) }
  let source = content.data.utf8() ?? { return Err(LintError.ReadSource(location, cause: .)) }
  let absolute = if location.display().starts_with("/") { location } else { fp"{cwd}/{location}" }
  let relative = Path(display(absolute, if root == "" { cwd.display() } else { root }))
  let locked = if workflow_file(relative) {
    [pin for workflow in lock if workflow.path == relative for pin in workflow.pins]
  } else { [] }
  let diagnostics = match yaml.compose(source) {
    Ok(docs) => scanning(docs, source, location, locked)
    Err(.Syntax {line, column, message, ..}) => {
      let row: Int = line ?? 1
      let col: Int = column ?? 1
      [rules.report({line: row, column: col}, .YamlSyntax, f"invalid YAML: {message}")]
    }
    Err(problem) => { return Err(LintError.ComposeSource(location, cause: problem)) }
  }
  let filepath = display(location, root)
  Ok([rules.Finding(filepath: filepath, line: item.line, column: item.column, id: item.id,
       severity: item.severity, message: item.message, fixable: false) for item in diagnostics
       if rules.enabled(chosen.profile, item.id) and (chosen.selected.is_empty() or item.id in chosen.selected)])
}

pure ascii_json(encoded: Str) -> Str {
  if encoded.count_chars() == encoded.byte_len() and !("\u{7f}" in encoded) { return encoded }
  var cursor = 0
  var first = 0
  var pieces: List[Str] = []
  for char in encoded {
    if char.byte_len() > 1 or char == "\u{7f}" {
      let point = unicode.codepoint(char)
      let escape = if point < 65536 {
        "\\u" + unicode.hex(point, 4)
      } else {
        let offset = point - 65536
        "\\u" + unicode.hex(55296 + offset / 1024, 4) + "\\u" + unicode.hex(56320 + offset % 1024, 4)
      }
      pieces = pieces.push(encoded.byte_slice(first, cursor - first)).push(escape)
      first = cursor + char.byte_len()
    }
    cursor = cursor + char.byte_len()
  }
  pieces.push(encoded.byte_slice(first)).join(separator: "")
}

proc lint_files(arguments: Arguments) -> Result[Int, Error] {
  if arguments.help {
    print cli.usage(CLI, "workflow-lint")
    print $HELP
    return Ok(0)
  }
  let chosen = options(arguments)?
  let files = if chosen.files.is_empty() { discover()? } else { chosen.files }
  let cwd = fs.cwd()?
  let repository = run.capture --text git rev-parse --show-toplevel
  let root = if repository.status.ok { repository.stdout[..-1] } else { "" }
  let lock = action_lock.read(if root == "" { cwd } else { Path(root) })?
  var found: List[rules.Finding] = []
  for file in files {
    found = found + lint(file, root, cwd, chosen, lock)?
  }
  let ordered = found |> sort-by {
    {a_filepath: .filepath, b_line: .line, c_column: .column, d_id: f"{.id}", e_message: .message}
  }
  if chosen.format == .Json {
    print ascii_json(json.encode(ordered, pretty: true)?)
  } else {
    for item in ordered {
      print f"{item.filepath}:{item.line}:{item.column}: {item.id} [{item.severity}] {item.message}"
    }
  }
  Ok(if ordered.is_empty() { 0 } else { 1 })
}

pure error_message(problem: Error) -> Str {
  match problem {
    action_lock.LockError.InvalidLock => action_lock.describe(problem)
    LintError.UnknownProfile {value} => f"unknown profile {model.repr(value)}; see workflow-lint -h"
    LintError.UnknownFormat {value} => f"unknown output format {model.repr(value)}; see workflow-lint -h"
    LintError.UnknownRules {ids} => "unknown rule ID(s): " + ids.join(separator: ", ") + "; see workflow-lint -h"
    LintError.DiscoveryFailed => "cannot discover files outside a Git repository; pass filenames"
    LintError.NonUtf8Filename {file} => f"{file}: cannot report a non-UTF-8 filename"
    LintError.Symlink {file} => f"{file}: refusing to read a symlink"
    LintError.NotRegularFile {file} => f"{file}: cannot read file"
    LintError.ReadSource {file, cause} => f"{file}: cannot read file ({cause.message})"
    LintError.ComposeSource {file, cause} => f"{file}: {cause.message}"
    else => problem.message
  }
}

let arguments = cli.applet(args, CLI)?.require(Arguments)?
match lint_files(arguments) {
  Ok(status) => exit status
  Err(problem) => {
    eprint f"workflow-lint: {error_message(problem)}"
    exit 2
  }
}
