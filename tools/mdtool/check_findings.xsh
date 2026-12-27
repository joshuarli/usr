##! Compose already evaluated mdtool findings; never read the repository.

use markdown_links as policy

## One ordered list per legacy check family. Links, refs and consumers have
## already received their scoped input; pointer, duplicate and router rules
## need repository-wide context and are filtered by finding below.
export type Checks = {
  links: List[policy.Finding],
  refs: List[policy.Finding],
  consumers: List[policy.Finding],
  pointers: List[policy.Finding],
  dups: List[policy.Finding],
  router: List[policy.Finding],
}

const D001_RANGES = rx"(?u):\d+-\d+"
const DUPLICATE_SUFFIX = rx" \(\+.*$"
const CHANGELOG = rx"(?i)(?:^|/)(?:CHANGELOG|CHANGES|HISTORY|NEWS|RELEASES?|RELEASE[-_]NOTES)(?:[-_.][^/]*)?\.(?:mdx?|rst|txt)$|(?:^|/)(?:changelogs?|release[-_]notes)/"
const SKILLS = rx"(?mu)^\s*\[\[skills\]\]\s*$"
const TABLE = rx"(?mu)^\s*\["
const NAME = rx"""(?mu)^\s*name\s*=\s*["']([^"']+)["']"""
const SOURCE = rx"""(?mu)^\s*source\s*=\s*["']([^"']+)["']"""

pure key(left: Str, right: Str) -> Str { f"{left.byte_len()}:{left}{right}" }

pure key_for_link(f: policy.Finding) -> Str { key(f.file, key(f"{f.line}", f.target)) }

## Stable finding key for an indexed historical baseline.
export pure identity(f: policy.Finding) -> Str {
  let target = if f.code == "D001" { D001_RANGES.replace(f.target, with: "") } else { f.target }
  key(f.code, key(f.file, target))
}

pure dup_in_scope(target: Str, scope: Map[Bool]) -> Bool {
  for place in target.split(", ") {
    let bare = DUPLICATE_SUFFIX.replace(place, with: "")
    let split = bare.split(":")
    let file = if split.len() > 1 { split[..-1].join(":") } else { bare }
    if file in scope { return true }
  }
  false
}

pure pointer_in_scope(f: policy.Finding, scope: Map[Bool], names: Map[Bool], wanted: List[Str]) -> Bool {
  if f.file in scope { return true }
  if f.code == "P001" { return f.target in scope or (!("/" in f.target) and f.target in names) }
  if f.code == "P004" {
    for path in wanted {
      if path == "." or path == f.target or f.target.starts_with(path + "/") { return true }
    }
  }
  false
}

## Aggregate in legacy command order, then remove T004 only when an L001
## already reports that same file, line, and target. Report sorting is shared.
## requested: canonical user path arguments; [] means no finding filter.
export pure combine(checks: Checks, selected: List[Str], selected_docs: List[Str], requested: List[Str]) -> List[policy.Finding] {
  var scope: Map[Bool] = {}
  var names: Map[Bool] = {}
  for path in selected { scope = scope.set(path, true) }
  for doc in selected_docs { names = names.set(doc.split("/")[-1], true) }
  let pointers = if requested.is_empty() { checks.pointers } else { [f for f in checks.pointers if pointer_in_scope(f, scope, names, requested)] }
  let dups = if requested.is_empty() { checks.dups } else { [f for f in checks.dups if f.file in scope or f.target in scope or dup_in_scope(f.target, scope)] }
  let routers = if requested.is_empty() { checks.router } else { [f for f in checks.router if f.file in scope or f.target in scope] }
  var broken: Map[Bool] = {}
  for f in checks.links {
    if f.code == "L001" { broken = broken.set(key_for_link(f), true) }
  }
  checks.links + checks.refs + checks.consumers + pointers + dups + [f for f in routers if f.code != "T004" or !(key_for_link(f) in broken)]
}

## A declared managed skill prefix and its upstream identifier.
export type ManagedSkill = {prefix: Str, source: Str}

## Project the legacy lexical agents.toml skill declarations from bounded text.
export pure managed_skills(text: Str) -> List[ManagedSkill] {
  let headers = SKILLS.find(text)
  var order: List[Str] = []
  var by_prefix: Map[Str] = {}
  for i in range(0, headers.len()) {
    let start = headers[i].end
    let end = if i + 1 < headers.len() { headers[i + 1].start } else { text.byte_len() }
    let rest = text.byte_slice(start, length: end - start)
    let tables = TABLE.find(rest)
    let block = if tables.is_empty() { rest } else { rest.byte_slice(0, length: tables[0].start) }
    let name = NAME.captures(block).get(1) ?? ""
    let src = SOURCE.captures(block).get(1) ?? ""
    if name == "" or src == "" or src.starts_with("path:") { continue }
    let prefix = f".agents/skills/{name}/"
    if !(prefix in by_prefix) { order += [prefix] }
    by_prefix = by_prefix.set(prefix, src)
  }
  [ManagedSkill(prefix:, source: by_prefix[prefix]) for prefix in order]
}

pure demote(f: policy.Finding, managed: List[ManagedSkill]) -> policy.Finding {
  if f.severity == "note" { return f }
  var reason = ""
  for skill in managed {
    if f.file.starts_with(skill.prefix) {
      reason = f"managed by dotagents from {skill.source}; fix it upstream"
      break
    }
  }
  if reason == "" and CHANGELOG.matches(f.file) { reason = "release history is a dated record" }
  if reason == "" and f.file.split("/")[-1] == "SOURCES.md" and (f.code.starts_with("L") or f.code.starts_with("R")) { reason = "provenance names upstream paths" }
  if reason == "" { return f }
  policy.Finding(file: f.file, line: f.line, col: f.col, code: f.code, severity: "note", message: f.message + "; " + reason, target: f.target)
}

## Finish current findings after scoped assembly. The caller supplies freshly
## confirmed git-ignored findings (not guesses from path text), unreadable
## scan paths, and raw historical findings. Preserve legacy operation order.
export pure finish(current: List[policy.Finding], ignored_by_git: List[policy.Finding], unreadable: List[Str], selected: List[Str], managed: List[ManagedSkill], historical: List[policy.Finding], ignore_codes: List[Str]) -> List[policy.Finding] {
  var old: Map[Bool] = {}
  for f in historical { old = old.set(identity(f), true) }
  let active = [f for f in current if !(f in ignored_by_git)]
  let io = [policy.Finding(
    file: path, line: 1, col: 1, code: "IO01", severity: "note",
    message: if path in selected { "file is missing or unreadable" } else { "context file is missing or unreadable; analysis may be incomplete" },
    target: path,
  ) for path in unreadable]
  finish_indexed(active, io, managed, old, ignore_codes)
}

## Apply the same final policy to already-bounded current rows and indexed history.
export pure finish_indexed(current: List[policy.Finding], io: List[policy.Finding], managed: List[ManagedSkill], old: Map[Bool], ignore_codes: List[Str]) -> List[policy.Finding] {
  let active = [demote(f, managed) for f in current]
  [f for f in active + io if !(identity(f) in old) and !(f.code in ignore_codes)]
}
