##! Audit documentation routes from an already bounded repository inventory.

use markdown_links as links
use rst_anchors as rst

const HEAD_PREFIX = rx"(?u)^(#{1,6})\s+"
const INLINE_CODE = rx"(?<!\x60)(\x60+)(?!\x60)((?:(?!\n[ \t]*\n)[\s\S])+?)(?<!\x60)\1(?!\x60)"
const NOT_LF = rx"(?u)[^\n]"
const HEAD = rx"(?u)^(#{1,6})\s+(.+)"
const FENCE = rx"(?u)^\s{0,3}(\x60{3,}|~{3,})"
const MAP = rx"(?iu)\b(map|layout)\b"
const LINK = rx"\[[^]]*\]\(([^)#]+)(?:#[^)]*)?\)|\x60((?:docs/)?[^\x60]+\.(?:mdx?|markdown|rst))\x60"
const RST_LINK = rx"(?mu)\x60[^\x60<]*<([^<>\x60#]+)(?:#[^<>\x60]*)?>\x60__?|^\s*\.\.\s+_[^:]+:\s+(\S+)\s*$"
const DIRECTIVE = rx"(?iu)^(\s*)\.\.\s+toctree::"
const TITLED = rx"^.*<([^<>]+)>$"
const SKIP = rx"[*?\[<>{}]"
const HOST = rx"(?i)^(?:[a-z0-9-]+\.)+(?:com|org|net|io|dev|sh|app|ai|co|so|cloud|run|page|site|xyz)/"
const CHANGELOG = rx"(?i)(?:^|/)(?:CHANGELOG|CHANGES|HISTORY|NEWS|RELEASES?|RELEASE[-_]NOTES)(?:[-_.][^/]*)?\.(?:mdx?|rst|txt)$|(?:^|/)(?:changelogs?|release[-_]notes)/"
const DOC = rx"(?i)(?:^|/)[^/]+\.(?:md|markdown|mdx|rst)$|(?:^|/)llms(?:-full)?\.txt$"
const STUB = rx"(?mu)^\s*#.*$|\[[^]]*\]\([^)]*\)|\x60[^\x60]*\x60|\s+"
const TOPIC = rx"(?iu)\b(build|develop|contribut|architecture|layout|internals|invariant|testing)\b"
const README_HEAD = rx"(?miu)^#{1,6}\s+.*\b(build|develop|contribut|architecture|layout|internals|invariant|testing)\b"
const README_TEST = rx"(?su)\x60{3}.*?\b(?:make\s+ci|cargo\s+test|cargo\s+xtask)\b.*?\x60{3}"
const LINEBREAK = rx"\r\n|[\r\n\x0b\x0c\x1c-\x1e\u{85}\u{2028}\u{2029}]"
const SCALAR = rx"(?su)."

pure row(file: Str, line: Int, code: Str, severity: Str, message: Str, target: Str) -> links.Finding {
  links.Finding(file:, line:, col: 1, code:, severity:, message:, target:)
}

pure line_of(text: Str, offset: Int) -> Int { text.byte_slice(0, length: offset).split("\n").len() }

pure tail(path: Str) -> Str { path.split("/")[-1] }

pure is_rst(path: Str) -> Bool { path.lower().ends_with(".rst") }

pure shallow(files: List[Str]) -> Str {
  var best = ""
  for file in files {
    if best == "" or file.split("/").len() < best.split("/").len() or (file.split("/").len() == best.split("/").len() and file < best) {
      best = file
    }
  }
  best
}

pure split_lines(text: Str) -> List[Str] {
  var result: List[Str] = []
  var offset = 0
  for mark in LINEBREAK.find(text) {
    result += [text.byte_slice(offset, length: mark.start - offset)]
    offset = mark.end
  }
  if offset < text.byte_len() { result += [text.byte_slice(offset)] }
  result
}

pure visible(lines: List[Str]) -> List[Str] {
  var fence = ""
  let shown = collect {
    for line in lines {
      let parts = FENCE.captures(line)
      if parts.len() >= 2 {
        let fence_token = parts[1]
        if fence == "" { fence = fence_token } else if fence_token.starts_with(fence) { fence = "" }
        yield ""
      } else if fence != "" or line.starts_with("    ") or line.starts_with("\t") {
        yield ""
      } else {
        yield line
      }
    }
  }
  if shown.is_empty() { return [] }
  let joined = shown.join("\n")
  var masked = ""
  var start = 0
  for hit in INLINE_CODE.find(joined) {
    masked += joined.byte_slice(start, length: hit.start - start) + NOT_LF.replace(hit.text, with: "\0")
    start = hit.end
  }
  (masked + joined.byte_slice(start)).split("\n")
}

pure normalize(file: Str, target: Str) -> Str? {
  var parts: List[Str] = if target.starts_with("/") { [] } else { file.split("/")[..-1] }
  for part in target.split("/") {
    if part in ["", "."] { continue }
    if part == ".." {
      if parts.is_empty() { return null }
      parts = parts[..-1]
    } else { parts += [part] }
  }
  if parts.is_empty() { "." } else { parts.join("/").replace("\\", with: "/") }
}

type Target = {line: Int, label: Str}

pure candidates(source: Str, text: Str) -> List[Target] {
  var result: List[Target] = []
  for hit in LINK.find(text) {
    let parts = LINK.captures(hit.text)
    let target = parts.get(1) ?? ""
    let literal = parts.get(2) ?? ""
    if target == "" and !("/" in literal) { continue }
    result += [{line: line_of(text, hit.start), label: (if target == "" { literal } else { target }).trim()}]
  }
  if is_rst(source) {
    for hit in RST_LINK.find(text) {
      let parts = RST_LINK.captures(hit.text)
      let target = parts.get(1) ?? ""
      result += [{line: line_of(text, hit.start), label: (if target == "" { parts.get(2) ?? "" } else { target }).trim()}]
    }
  }
  result
}

const INDENT = rx"(?u)^\s*"
pure indent(line: Str) -> Int {
  let leading = INDENT.find(line)
  if leading.is_empty() { 0 } else { SCALAR.find(leading[0].text).len() }
}

proc toctree(text: Str) -> List[Str] {
  let lines = rst.scan(text).clean
  var i = 0
  collect {
    while i < lines.len() {
      let parts = DIRECTIVE.captures(lines[i])
      i += 1
      if parts.len() < 2 { continue }
      let base = SCALAR.find(parts[1]).len()
      while i < lines.len() and (lines[i].trim() == "" or indent(lines[i]) > base) {
        let entry = lines[i].trim()
        if entry != "" and !entry.starts_with(":") {
          yield (TITLED.captures(entry).get(1) ?? entry).trim()
        }
        i += 1
      }
    }
  }
}

pure parent_route(path: Str, targets: Map[Bool]) -> Bool {
  let parts = path.split("/")
  for i in range(1, parts.len()) {
    if parts[..i].join("/") in targets { return true }
  }
  false
}

pure site_of(path: Str, sites: List[Str]) -> Str {
  var best = ""
  for site in sites {
    if path.starts_with(site + "/") and site.byte_len() > best.byte_len() { best = site }
  }
  best
}

## Full inventory in caller order. Site bases come from explicit metadata, never config parsing.
## Caller owns scoping, historical subtraction and joint T004/L001 de-duplication.
export proc findings(files: List[Str], content: Map[Str], tracked: List[Str], site_bases: List[Str], max_lines: Int) -> List[links.Finding] {
  let agents = shallow([file for file in files if tail(file) == "AGENTS.md"])
  if agents == "" { return [row(".", 1, "T000", "note", "repository has no AGENTS.md", "AGENTS.md")] }
  let readme = shallow([file for file in files if tail(file).lower() in ["readme.md", "readme.mdx", "readme.markdown", "readme.rst"]])
  let text = content.get(agents) ?? ""
  let lines = split_lines(text)
  var out: List[links.Finding] = []
  if lines.len() > max_lines { out += [row(agents, max_lines + 1, "T002", "note", "AGENTS.md exceeds the line limit", f"{lines.len()}")] }
  let shown = visible(lines)
  let title_count = [item for item in shown if (HEAD_PREFIX.captures(item).get(1) ?? "") == "#"].len()
  for item in shown |> enumerate() {
    let head = HEAD.captures(item.value)
    if head.len() < 3 or MAP.matches(head[2]) or (head[1] == "#" and title_count == 1) { continue }
    var end = item.index + 1
    while end < shown.len() {
      let next = HEAD_PREFIX.captures(shown[end]).get(1) ?? ""
      if next != "" and next.byte_len() <= head[1].byte_len() { break }
      end += 1
    }
    if end - item.index > 30 { out += [row(agents, item.index + 1, "T002", "note", "router section exceeds 30 lines", head[2])] }
  }
  var known: Map[Bool] = {}
  for file in files + tracked { known = known.set(file, true) }
  var targets: Map[Bool] = {}
  var linked: Map[Bool] = {}
  for source in [agents, readme] {
    if !(source in content) { continue }
    let body = content[source]
    var missing: Map[Bool] = {}
    for hit in candidates(source, body) {
      let label = hit.label
      if label.starts_with("http://") or label.starts_with("https://") or label.starts_with("mailto:") or SKIP.matches(label) or HOST.matches(label) { continue }
      guard let path = normalize(source, label) else { continue }
      if source == agents { targets = targets.set(path, true) }
      if !DOC.matches(path) { continue }
      if path in content {
        linked = linked.set(path, true)
      } else if !(path in known) and !(label in missing) {
        missing = missing.set(label, true)
        out += [row(source, hit.line, "T004", "warn", "router names a missing document", label)]
      }
    }
  }
  var reached = targets
  var pending = [target for target in targets.keys() if is_rst(target) and target in content]
  while !pending.is_empty() {
    let doc = pending[-1]
    pending = pending[..-1]
    for entry in toctree(content[doc]) {
      guard let base = normalize(doc, entry) else { continue }
      for path in [base, base + ".markdown", base + ".md", base + ".mdx", base + ".rst"] {
        if path in content and !(path in reached) {
          reached = reached.set(path, true)
          pending += [path]
        }
      }
    }
  }
  let sites = [site for site in site_bases if site == "docs" or site.starts_with("docs/")]
  var routed: Map[Bool] = {}
  for path in targets.keys() {
    routed = routed.set(site_of(path, sites), true)
    if path in sites { routed = routed.set(path, true) }
  }
  var groups: Map[List[Str]] = {}
  for doc in files {
    if !doc.starts_with("docs/") or !DOC.matches(doc) or !(doc in content) or tail(doc) in ["AGENTS.md", "CLAUDE.md"] or CHANGELOG.matches(doc) { continue }
    if doc in reached or parent_route(doc, targets) { continue }
    let site = site_of(doc, sites)
    if site != "" {
      if !(site in routed) {
        out += [row(agents, 1, "T001", "warn", "docs site is not linked", site + "/")]
        routed = routed.set(site, true)
      }
    } else {
      let parts = doc.split("/")
      let tree = if parts.len() > 2 { parts[..2].join("/") } else { doc }
      groups = groups.set(tree, (groups.get(tree) ?? []) + [doc])
    }
  }
  for tree in (groups.keys() |> sort()) {
    let members = groups[tree]
    if members.len() > 5 {
      out += [row(agents, 1, "T001", "warn", "docs subtree is not linked", tree + "/")]
    } else {
      for doc in members { out += [row(agents, 1, "T001", "warn", "docs file is not linked directly", doc)] }
    }
  }
  for doc in (linked.keys() |> sort()) {
    if SCALAR.find(STUB.replace(content[doc], with: "")).len() < 40 {
      out += [row(doc, 1, "T005", "note", "linked document is short or only links elsewhere", doc)]
    }
  }
  if let Ok(body) = content.get(readme) {
    if is_rst(readme) {
      for heading in rst.headings(body).headings {
        if TOPIC.matches(heading.title) { out += [row(readme, heading.line, "T003", "note", "README has a developer-topic heading", heading.title)] }
      }
    } else {
      for hit in README_HEAD.find(body) {
        out += [row(readme, line_of(body, hit.start), "T003", "note", "README has a developer-topic heading", hit.text.trim())]
      }
      for hit in README_TEST.find(body) {
        out += [row(readme, line_of(body, hit.start), "T003", "note", "README contains a developer test command", split_lines(hit.text)[0])]
      }
    }
  }
  out
}
