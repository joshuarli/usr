##! Ordinary Markdown inline-link destinations, for the draft native links command.

use markdown_anchors as anchors
use source
use git_history
use metadata
use site_routes
use rst_anchors

## One local Markdown finding, in source order.
export type Finding = {file: Str, line: Int, col: Int, code: Str, severity: Str, message: Str, target: Str}
## A positioned local destination from an input syntax.
export type Link = {line: Int, col: Int, target: Str}

const FENCE = rx"(?u)^\s{0,3}(`{3,}|~{3,})"
const CODE = rx"(?<!`)(`+)(?!`)(.+?)(?<!`)\1(?!`)"
const INLINE = rx"""!?\[[^]]*\]\((?:<([^>]+)>|([^\s)]+))(?:\s+['"][^'"]*['"])?\)"""
const SCHEME = rx"(?i)^[a-z][a-z0-9+.-]*:"
const PLACEHOLDER = rx"(?i)^(?:url|link|path|href|target|\.\.\.|<[^>]*>|\{[^}]*\})$"
const GITHUB_LINE = rx"^(?:top|L[0-9]+(?:C[0-9]+)?(?:-L[0-9]+(?:C[0-9]+)?)?)$"
const SCALAR = rx"(?u)."

pure spans(text: Str) -> List[Link] {
  var fence = ""
  collect {
    for item in text.lines() |> enumerate() {
      let line = item.value
      let fenced = FENCE.captures(line)
      if fenced.len() >= 2 {
        let token = fenced[1]
        if fence == "" { fence = token } else if token.starts_with(fence) { fence = "" }
        continue
      }
      if fence != "" or line.starts_with("    ") or line.starts_with("\t") { continue }
      let code = CODE.find(line)
      for found in INLINE.find(line) {
        if ![area for area in code if found.start < area.end and area.start < found.end].is_empty() { continue }
        let parts = INLINE.captures(found.text)
        let target = if parts[1] == "" { parts[2] } else { parts[1] }
        let prefix = line.byte_slice(0, length: found.start)
        let col = SCALAR.find(prefix).len() + 1
        yield Link(line: item.index + 1, col:, target:)
      }
    }
  }
}

## Normalize an explicit file destination without escaping the checkout.
export pure normalized(file: Str, path: Str) -> Str? {
  var parts: List[Str] = if path.starts_with("/") { [] } else { file.split("/")[..-1] }
  for part in path.split("/") {
    if part in ["", "."] { continue }
    if part == ".." {
      if parts.is_empty() { return null }
      parts = parts[..-1]
    } else {
      parts = parts + [part]
    }
  }
  if parts.is_empty() { "." } else { parts.join("/") }
}

pure finding(file: Str, link: Link, code: Str, severity: Str, message: Str) -> Finding {
  Finding(file:, line: link.line, col: link.col, code:, severity:, message:, target: link.target)
}

## Project paths used for inferred routes and case diagnostics.
export type Context = {sites: List[metadata.Site], known: Map[Bool], folded: Map[Bool]}

## Build a context once for the current or exact historical inventory.
export pure context(sites: List[metadata.Site], names: List[Str], selected: List[Str]) -> Context {
  var known: Map[Bool] = {}
  var folded: Map[Bool] = {}
  for label in names { known = known.set(label, true) }
  for label in selected { folded = folded.set(label.lower(), true) }
  Context(sites:, known:, folded:)
}

proc kind(root: FsRoot, base: Path, name: Str, snapshot: git_history.Tree?) -> Result[Str, Error] {
  let relative = Path(name).require(RelPath)?
  if let tree = snapshot { return git_history.kind(tree, root, base, relative) }
  source.kind(root, base, relative)
}

## Check positioned links using the shared rooted path, case and fragment resolver.
export proc check_targets(root: FsRoot, base: Path, file: Str, text: Str, snapshot: git_history.Tree?, inventory: Context, targets: List[Link]) -> Result[List[Finding], Error] {
  var findings: List[Finding] = []
  var cache: Map[List[Str]] = {}
  let site = site_routes.containing(inventory.sites, file)
  let mdx = file.lower().ends_with(".mdx")
  for link in targets {
    if link.target.starts_with("//") or (mdx and link.target.starts_with("/")) or SCHEME.matches(link.target) or PLACEHOLDER.matches(link.target) { continue }
    let parts = link.target.split("#")
    let path = parts[0].percent_decode() ?? { |_error| continue }
    let fragment = parts[1..].join("#").percent_decode() ?? { |_error| continue }
    let target = if path == "" { file } else { normalized(file, path) }
    if let spelling = target {
      let absolute = path.starts_with("/")
      let permitted = if let own = site { !absolute or site_routes.owns(own, inventory.sites, spelling) } else { true }
      if permitted and spelling not in inventory.known and spelling.lower() in inventory.folded {
        findings = findings + [finding(file, link, "L003", "error", "path differs only by letter case")]
        continue
      }
      var name = spelling
      var classification = if permitted { kind(root, base, name, snapshot) ?? "" } else { "" }
      if classification == "" {
        if let own = site {
          if let routed = site_routes.target(own, spelling, absolute, inventory.known, inventory.sites) {
            name = routed
            classification = kind(root, base, name, snapshot) ?? ""
          }
        }
      }
      if classification == "" {
        findings = findings + [finding(file, link, "L001", "error", "destination does not exist or escapes root")]
        continue
      }
      let relative = Path(name).require(RelPath)?
      if fragment == "" { continue }
      if classification == "dir" {
        findings = findings + [finding(file, link, "L002", "error", "directory has no fragment")]
        continue
      }
      let destination_site = site_routes.containing(inventory.sites, name)
      if destination_site == null and !mdx and !name.lower().ends_with(".rst") and GITHUB_LINE.matches(fragment) { continue }
      let lower_name = name.lower()
      if !lower_name.ends_with(".md") and !lower_name.ends_with(".markdown") and !lower_name.ends_with(".mdx") and !lower_name.ends_with(".rst") { continue }
      let known = if let Ok(existing) = cache.get(name) {
        existing
      } else {
        let content = if name == file { text } else {
          if let tree = snapshot {
            let target_text = git_history.target_text(tree, root, base, relative) ?? { |_error| continue }
            guard let found = target_text else { continue }
            found
          } else {
            let read = source.read(root, base, relative) ?? { |_error| continue }
            if let bytes = read { bytes.utf8() ?? { |_error| continue } } else { continue }
          }
        }
        let style = if let owner = destination_site { owner.kind } else { "" }
        let scanned = if lower_name.ends_with(".rst") { rst_anchors.headings(content) } else { anchors.scan(content, lower_name.ends_with(".mdx"), style) }
        var unique: Map[Bool] = {}
        for anchor in [heading.slug for heading in scanned.headings] + scanned.extra { unique = unique.set(anchor, true) }
        let found = unique.keys() |> sort()
        cache = cache.set(name, found)
        found
      }
      if fragment in known { continue }
      if fragment.lower() in [anchor.lower() for anchor in known] {
        findings = findings + [finding(file, link, "L009", "warn", "fragment matches a heading only when case is ignored")]
        continue
      }
      let hint = if known.is_empty() {
        "; target has no anchors"
      } else {
        let matches = fragment.close_matches(known)
        let suggestions = if matches.is_empty() { known[..(if known.len() < 3 { known.len() } else { 3 })] } else { matches }
        "; available: " + ["#" + value for value in suggestions].join(", ")
      }
      findings = findings + [finding(file, link, "L002", "error", "fragment does not exist" + hint)]
    } else {
      findings = findings + [finding(file, link, "L001", "error", "destination escapes root")]
    }
  }
  Ok(findings)
}

## Check inline Markdown links and fragments, including declared site routes.
export proc check(root: FsRoot, base: Path, file: Str, text: Str, snapshot: git_history.Tree?, inventory: Context) -> Result[List[Finding], Error] {
  check_targets(root, base, file, text, snapshot, inventory, spans(text))
}
