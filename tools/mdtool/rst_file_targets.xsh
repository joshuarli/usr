##! File destinations in RST. Named reference bookkeeping stays separate.

use git_history
use markdown_links as links
use rst_anchors as rst
use rst_references
use source

const TARGET = rx"""(?u)^\s*\.\.\s+_(`[^`]+`|[^:`][^:]*):(?:\s+(.*))?$"""
const DIRECTIVE = rx"(?u)^(\s*)\.\.\s+([\w:.+-]+)::(.*)$"
const FILE_ROLE = rx"""(?u)(?<![\w`]):(doc|download):`(?:[^`<]*<([^`>]+)>|([^`<]+))`"""
const INLINE = rx"""(?u)(:[\w:.+-]+:)?`((?:[^`\n]|\n(?![ \t]*\n))+)`(:[\w:.+-]+:)?(__?)?"""
const EMBEDDED = rx"(?s)^(.*?)\s*<([^<>]+)>$"
const TOCTREE_TITLE = rx"^.*<([^<>]+)>$"
const SUBSTITUTE = rx"(?u)^\s*\.\.\s+\|"
const LEADING = rx"(?u)^\s*"
const MODIFIERS = rx"^[~!]+"
const SPACES = rx"(?u)\s+"
const SCALAR = rx"(?su)."
const SCHEME = rx"(?i)^[a-z][a-z0-9+.-]*:"

type Special = {line: Int, col: Int, target: Str, role: Str}
type Spans = {plain: List[links.Link], special: List[Special]}

pure local(destination: Str) -> Bool {
  let bare = destination.split("#")[0]
  !SCHEME.matches(destination) and !destination.starts_with("/") and !destination.starts_with("#") and
  !destination.ends_with("_") and !bare.ends_with(".html") and !bare.ends_with(".htm")
}

pure indentation(line: Str) -> Int {
  SCALAR.find(LEADING.find(line)[0].text).len()
}

proc positioned(text: Str) -> Spans {
  let clean = rst.scan(text).clean
  var plain: List[links.Link] = []
  var special: List[Special] = []
  var cursor = 0
  while cursor < clean.len() {
    let raw = clean[cursor]
    let number = cursor + 1
    cursor += 1
    let target = TARGET.captures(raw)
    if target.len() >= 2 {
      let dest = (target.get(2) ?? "").trim()
      if dest != "" and local(dest) { plain = plain + [links.Link(line: number, col: 1, target: dest)] }
      continue
    }
    let directive = DIRECTIVE.captures(raw)
    if directive.len() == 4 {
      let name = directive[2].lower()
      let content = directive[3]
      let dest = content.trim()
      if name in ["include", "literalinclude", "image", "figure"] and dest != "" and !dest.starts_with("<") and local(dest) {
        let leading = LEADING.find(content)[0].text.byte_len()
        let col = SCALAR.find(raw.byte_slice(0, length: raw.byte_len() - content.byte_len() + leading)).len() + 1
        plain = plain + [links.Link(line: number, col:, target: dest)]
      }
    }
    for hit in FILE_ROLE.find(raw) {
      let fields = FILE_ROLE.captures(hit.text)
      let titled = fields.get(2) ?? ""
      let dest = MODIFIERS.replace((if titled == "" { fields.get(3) ?? "" } else { titled }).trim(), with: "")
      if dest != "" and local(dest) {
        let col = SCALAR.find(raw.byte_slice(0, length: hit.start)).len() + 1
        special = special + [Special(line: number, col:, target: dest, role: fields[1])]
      }
    }
  }
  cursor = 0
  while cursor < clean.len() {
    let raw = clean[cursor]
    let directive = DIRECTIVE.captures(raw)
    cursor += 1
    if directive.len() != 4 or directive[2].lower() != "toctree" { continue }
    let base = indentation(raw)
    while cursor < clean.len() {
      let entry = clean[cursor]
      let trimmed = entry.trim()
      if trimmed != "" and indentation(entry) <= base { break }
      cursor += 1
      if trimmed == "" or trimmed.starts_with(":") { continue }
      let titled = TOCTREE_TITLE.captures(trimmed)
      let value = (if titled.len() >= 2 { titled[1] } else { trimmed }).trim()
      if value == "self" or "*" in value or !local(value) { continue }
      special = special + [Special(line: cursor, col: indentation(entry) + 1, target: value, role: "toctree")]
    }
  }
  let body = [if !TARGET.captures(line).is_empty() or SUBSTITUTE.matches(line) { "" } else { line } for line in clean].join("\n")
  for hit in INLINE.find(body) {
    let fields = INLINE.captures(hit.text)
    if (fields.get(1) ?? "") != "" or (fields.get(3) ?? "") != "" or (fields.get(4) ?? "") == "" { continue }
    let embedded = EMBEDDED.captures(fields[2])
    if embedded.len() < 3 { continue }
    let destination = SPACES.replace(embedded[2].trim(), with: " ")
    if destination == "" or !local(destination) { continue }
    let before = body.byte_slice(0, length: hit.start).split("\n")
    plain = plain + [links.Link(line: before.len(), col: SCALAR.find(before[-1]).len() + 1, target: destination)]
  }
  Spans(plain:, special:)
}

proc exists(root: FsRoot, base: Path, candidate: Str, snapshot: git_history.Tree?, inventory: links.Context) -> Result[Bool, Error] {
  let entry = Path(candidate).require(RelPath)?
  let current = source.kind(root, base, entry)
  if (current ?? "") == "file" { return Ok(true) }
  if candidate not in inventory.known { return Ok(false) }
  if let tree = snapshot { return Ok((git_history.kind(tree, root, base, entry) ?? "") == "file") }
  # Git knows paths in a sparse checkout, but never let a physical unsafe alias
  # count as an existing regular destination.
  Ok(false)
}

proc resolves(root: FsRoot, base: Path, file: Str, target: Special, snapshot: git_history.Tree?, inventory: links.Context) -> Result[Bool, Error] {
  guard let normalized = links.normalized(file, target.target) else { return Ok(false) }
  let suffixes = if target.role == "download" { [""] } else { ["", ".rst", ".md", ".mdx", ".txt", ".ipynb"] }
  for suffix in suffixes {
    if exists(root, base, normalized + suffix, snapshot, inventory)? { return Ok(true) }
  }
  Ok(false)
}

## Check local RST targets, directives, document/download roles and toctree entries.
## Reuse the ordinary destination resolver for direct paths and fragments.
export proc check(root: FsRoot, base: Path, file: Str, text: Str, snapshot: git_history.Tree?, inventory: links.Context) -> Result[List[links.Finding], Error] {
  let found = positioned(text)
  var findings = links.check_targets(root, base, file, text, snapshot, inventory, found.plain)?
  for item in found.special {
    if resolves(root, base, file, item, snapshot, inventory)? { continue }
    let message = if item.role == "toctree" { "toctree entry does not exist" } else { "destination does not exist or escapes root" }
    findings = findings + [links.Finding(file:, line: item.line, col: item.col, target: item.target, code: "L001", severity: "error", message:)]
  }
  Ok(findings + rst_references.check(file, rst.scan(text).clean, [heading.title for heading in rst.headings(text).headings]) + links.line_references(root, base, file, text, snapshot, inventory, true, [])?)
}
