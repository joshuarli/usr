##! Find code and config that embeds, reads, or names documentation.

use markdown_links as links

const DOC_EXT = rx"(?i)^.+\.(?:md|markdown|mdx|rst)\z"
const CONFIG_EXT = rx"(?i)^.+\.(?:toml|yaml|yml|json|cfg|ini|txt|in|mk)\z"
const LEGAL = rx"(?iu)(?:^|/)(?:LICEN[CS]E|COPYING|NOTICE|THIRD[-_]PARTY[-_\p{L}\p{N}_]*|AUTHORS|CONTRIBUTORS|CODE[-_]OF[-_]CONDUCT)(?:[-_.][^/]*)?$"
const LITERAL = rx"(?iu)(?<![\p{L}\p{N}_/.@+-])(?:\.{1,2}/)*[\p{L}\p{N}_@+-][\p{L}\p{N}_.@+-]*(?:/[\p{L}\p{N}_.@+-]+)*\.(?:mdx?|markdown|rst)(?![\p{L}\p{N}_])"
const EMBED = rx"(?u)(?:(?<![\p{L}\p{N}_])(?:(?:include_str|include_bytes|include)!|go:embed(?![\p{L}\p{N}_])|embed[\s\u{1c}-\u{1f}]*\()|#[\s\u{1c}-\u{1f}]*include(?![\p{L}\p{N}_]))"
const READ = rx"(?u)(?<![\p{L}\p{N}_])(?:read|open|load|parse)[\p{L}\p{N}_]*[\s\u{1c}-\u{1f}]*\([^)]*\z"
const SCALAR = rx"(?s)."

type Index = {targets: Map[Bool], docs: Map[Bool], names: Map[List[Str]]}

pure basename(path: Str) -> Str {
  path.split("/")[-1]
}

pure markdown(path: Str) -> Bool {
  let name = basename(path)
  DOC_EXT.matches(name) or name.lower() in ["llms.txt", "llms-full.txt"]
}

pure index(files: List[Str], content_files: List[Str]) -> Index {
  var targets: Map[Bool] = {}
  var docs: Map[Bool] = {}
  var names: Map[List[Str]] = {}
  for file in files {
    if markdown(file) and ! LEGAL.matches(file) { targets = targets.set(file, true) }
  }
  for file in content_files + targets.keys() {
    if ! markdown(file) or file in docs { continue }
    docs = docs.set(file, true)
    let name = basename(file)
    names = names.set(name, (names.get(name) ?? []) + [file])
  }
  Index(targets:, docs:, names:)
}

# This is lexical, not a filesystem lookup. Only exact members of the supplied
# inventory can resolve, including when the literal traverses above its parent.
pure relative_target(parent: List[Str], literal: Str) -> Str {
  var parts = parent
  for part in literal.split("/") {
    if part in ["", "."] { continue }
    if part == ".." and ! parts.is_empty() and parts[-1] != ".." {
      parts = parts[..-1]
    } else {
      parts += [part]
    }
  }
  if parts.is_empty() { "." } else { parts.join("/").replace("\\", with: "/") }
}

pure find_in_file(file: Str, source: Str, inventory: Index) -> List[links.Finding] {
  if markdown(file) or (".md" not in source and ".rst" not in source) { return [] }
  let parent = file.split("/")[..-1]
  let config_file = CONFIG_EXT.matches(basename(file))
  var seen: Map[Bool] = {}
  var findings: List[links.Finding] = []
  for item in source.split("\n") |> enumerate() {
    let row = item.value
    let literals = LITERAL.find(row)
    if literals.is_empty() { continue }
    let scalars = SCALAR.find(row)
    var column = 0
    for hit in literals {
      while column < scalars.len() and scalars[column].start < hit.start { column += 1 }
      let left_start = scalars[if column > 80 { column - 80 } else { 0 }].start
      let left = row.byte_slice(left_start, length: hit.start - left_start)
      let code = if EMBED.matches(left) { "C001" } else if READ.matches(left) { "C002" } else { "C003" }
      let literal = hit.text
      let beside = relative_target(parent, literal)
      let from_root = if literal.starts_with("./") { literal.byte_slice(2) } else { literal }
      let resolved =
        if beside in inventory.docs { beside }
        else if ("/" in literal or parent.is_empty() or config_file) and from_root in inventory.docs { from_root }
        else { "" }
      let target =
        if resolved != "" {
          if resolved not in inventory.targets { continue }
          resolved
        } else {
          if code == "C003" or "/" in literal { continue }
          let candidates = inventory.names.get(literal) ?? []
          if candidates.len() != 1 or candidates[0] not in inventory.targets { continue }
          candidates[0] + " (name only)"
        }
      if code == "C003" and target in seen { continue }
      seen = seen.set(target, true)
      let message =
        if code == "C001" { "embedded documentation can affect built output" }
        else if code == "C002" { "read documentation can affect a check" }
        else { "literal consumer may affect generated data" }
      findings += [links.Finding(file:, line: item.index + 1, col: column + 1, code:,
        severity: if code == "C003" { "note" } else { "warn" }, message:, target:)]
    }
  }
  findings
}

## Audit safely decoded content in inventory order for consumers of selected docs.
## The caller supplies full context documents even when only some are selected.
export pure findings(files: List[Str], content_files: List[Str], content: Map[Str, Str]) -> List[links.Finding] {
  let inventory = index(files, content_files)
  collect {
    for file in content_files {
      if let Ok(source) = content.get(file) {
        for finding in find_in_file(file, source, inventory) { yield finding }
      }
    }
  }
}
