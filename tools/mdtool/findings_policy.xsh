##! Shared report policy, applied once after rule evaluation.

use markdown_links as links
use repository_scope
use source
use check_findings as policy

const URL = rx"(?i)^[a-z][a-z0-9+.-]*:"
const TRAIL = rx"/+$"

## Match historical records by code, reporting path and normalized target.
export pure identity(row: links.Finding) -> Str { policy.identity(row) }

## Represent a failed input read without changing status to failure.
export pure unreadable(name: Str, selected: Bool) -> links.Finding {
  let message = if selected { "file is missing or unreadable" } else { "context file is missing or unreadable; analysis may be incomplete" }
  links.Finding(file: name, line: 1, col: 1, code: "IO01", severity: "note", message:, target: name)
}

pure ignored_key(row: links.Finding) -> Str? {
  let key = if row.code in ["R001", "R004", "R005", "R007"] {
    if row.target.starts_with("./") { row.target.byte_slice(2) } else { row.target }
  } else if row.code in ["L001", "T004"] and !URL.matches(row.target) {
    let path = row.target.split("#")[0].percent_decode() ?? { |_error| return null }
    if path == "" { return null }
    links.normalized(row.file, path) ?? ""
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

proc managed(ctx: repository_scope.Scope) -> List[policy.ManagedSkill] {
  let input = source.read(ctx.root, ctx.base, p"agents.toml") ?? { |_error| return [] }
  guard let bytes = input else { return [] }
  let text = bytes.utf8() ?? { |_error| return [] }
  policy.managed_skills(text)
}

## Apply current ignore/demotion policy, then historical and explicit code filtering.
export proc finalize(ctx: repository_scope.Scope, rows: List[links.Finding], unavailable: List[links.Finding], baseline: Map[Bool], codes: List[Str]) -> List[links.Finding] {
  finalize_rules(ctx, rows, unavailable, baseline, codes, managed(ctx))
}

## Finalize using the tracked configuration already in the aggregate input map.
export proc finalize_with_config(ctx: repository_scope.Scope, rows: List[links.Finding], unavailable: List[links.Finding], baseline: Map[Bool], codes: List[Str], config: Str) -> List[links.Finding] {
  finalize_rules(ctx, rows, unavailable, baseline, codes, policy.managed_skills(config))
}

proc finalize_rules(ctx: repository_scope.Scope, rows: List[links.Finding], unavailable: List[links.Finding], baseline: Map[Bool], codes: List[Str], sources: List[policy.ManagedSkill]) -> List[links.Finding] {
  let excluded = ignored(ctx, rows)
  let findings = [row for row in rows if (ignored_key(row) ?? "") not in excluded]
  policy.finish_indexed(findings, unavailable, sources, baseline, codes)
}
