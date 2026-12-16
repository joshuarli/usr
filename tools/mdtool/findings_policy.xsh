##! Shared report policy, applied once after rule evaluation.

use markdown_links as links
use repository_scope
use source

const CHANGELOG = rx"(?i)(?:^|/)(?:CHANGELOG|CHANGES|HISTORY|NEWS|RELEASES?|RELEASE[-_]NOTES)(?:[-_.][^/]*)?\.(?:mdx?|rst|txt)$|(?:^|/)(?:changelogs?|release[-_]notes)/"
const SKILLS = rx"(?m)^\s*\[\[skills\]\]\s*$"
const TABLE = rx"(?m)^\s*\["
const NAME = rx"""(?m)^\s*name\s*=\s*["']([^"']+)["']"""
const SOURCE = rx"""(?m)^\s*source\s*=\s*["']([^"']+)["']"""
const URL = rx"(?i)^[a-z][a-z0-9+.-]*:"
const TRAIL = rx"/+$"
const DUPS_LOC = rx":\d+-\d+"

## Match historical records by code, reporting path and normalized target.
export pure identity(row: links.Finding) -> Str {
  let target = if row.code == "D001" { DUPS_LOC.replace(row.target, with: "") } else { row.target }
  row.code + "\0" + row.file + "\0" + target
}

## Represent a failed input read without changing status to failure.
export pure unreadable(name: Str, selected: Bool) -> links.Finding {
  let message = if selected { "file is missing or unreadable" } else { "context file is missing or unreadable; analysis may be incomplete" }
  links.Finding(file: name, line: 1, col: 1, code: "IO01", severity: "note", message:, target: name)
}

pure ignored_key(row: links.Finding) -> Str? {
  let key = if row.code in ["R001", "R004", "R005"] {
    if row.target.starts_with("./") { row.target.byte_slice(2) } else { row.target }
  } else if row.code in ["L001", "T004"] and !URL.matches(row.target) {
    let path = row.target.split("#")[0].percent_decode() ?? { |_error| return null }
    if path == "" { return null }
    links.normalized(row.file, path) ?? { return null }
  } else { return null }
  let path = TRAIL.replace(key, with: "")
  if path == "" or path.starts_with("..") or path.starts_with("/") or "\0" in path { null } else { path }
}

proc ignored(ctx: repository_scope.Scope, rows: List[links.Finding]) -> Map[Bool] {
  if !ctx.git { return {} }
  var wanted: Map[Bool] = {}
  for row in rows {
    if let path = ignored_key(row) { wanted = wanted.set(path, true).set(path + "/", true) }
  }
  let base = ctx.base
  var result: Map[Bool] = {}
  for path in wanted.keys() |> sort() {
    let key = TRAIL.replace(path, with: "")
    if key in result { continue }
    let found = run.capture --text git -c core.fsmonitor=false -C $base check-ignore --no-index --quiet -- $path
    if found.status.ok { result = result.set(key, true) }
  }
  result
}

proc managed(ctx: repository_scope.Scope) -> Map[Str] {
  let input = source.read(ctx.root, ctx.base, p"agents.toml") ?? { |_error| return {} }
  guard let bytes = input else { return {} }
  let text = bytes.utf8() ?? { |_error| return {} }
  var result: Map[Str] = {}
  for block in SKILLS.replace(text, with: "\0").split("\0")[1..] {
    let table = TABLE.replace(block, with: "\0").split("\0")[0]
    let name = NAME.captures(table).get(1) ?? ""
    let url = SOURCE.captures(table).get(1) ?? ""
    if name != "" and url != "" and !url.starts_with("path:") { result = result.set(".agents/skills/" + name + "/", url) }
  }
  result
}

pure demote(row: links.Finding, sources: Map[Str]) -> links.Finding {
  if row.severity == "note" { return row }
  let reason = if let prefix = [prefix for prefix in sources.keys() if row.file.starts_with(prefix)].get(0) {
    "managed by dotagents from " + sources[prefix] + "; fix it upstream"
  } else if CHANGELOG.matches(row.file) {
    "release history is a dated record"
  } else if row.file.split("/")[-1] == "SOURCES.md" and (row.code.starts_with("L") or row.code.starts_with("R")) {
    "provenance names upstream paths"
  } else { return row }
  links.Finding(file: row.file, line: row.line, col: row.col, target: row.target, code: row.code, severity: "note", message: row.message + "; " + reason)
}

## Apply current ignore/demotion policy, then historical and explicit code filtering.
export proc finalize(ctx: repository_scope.Scope, rows: List[links.Finding], unavailable: List[links.Finding], baseline: Map[Bool], codes: List[Str]) -> List[links.Finding] {
  let excluded = ignored(ctx, rows)
  let sources = managed(ctx)
  let findings = [demote(row, sources) for row in rows if (ignored_key(row) ?? "") not in excluded]
  [row for row in findings + unavailable if identity(row) not in baseline and row.code not in codes]
}
