##! Extract reference-audit code spans without resolving repository paths.

use rst_anchors as rst

## One inline or shell fragment with its original source location.
export type Span = {line: Int, col: Int, text: Str, shell: Bool, elsewhere: Str?}

const LINE_BREAK = rx"\r\n|[\n\r\x0b\x0c\x1c-\x1e\u{85}\u{2028}\u{2029}]"
const SPACE = rx"(?u)[\s\u{1c}-\u{1f}]+"
const FENCE = rx"""^ {0,3}(\x60{3,}|~{3,})(.*)$"""
const INLINE = rx"""(?u)(?<!\x60)(\x60+)(?!\x60)((?:(?!\n[ \t]*\n)[\s\S])+?)(?<!\x60)\1(?!\x60)"""
const ITEM = rx"^\s*(?:[-*+]|[0-9]{1,9}[.)])\s"
const RST_INLINE = rx"""(?u)\x60\x60(?=\S)(.+?)(?<=\S)\x60\x60"""
const OTHER_REPO = rx"(?iu)\b(?:that|another|other|upstream|separate|target|consumer|downstream|host)\s+(?:[\w-]+\s+)?(?:repo|repository|checkout)\b"
const PROMPT = rx"(?u)^\s*[$%]\s+"
const INDENT = rx"(?u)^\s*"
const SHELLS = ["sh", "bash", "shell", "zsh", "console", "shell-session", "sh-session", "shellsession", "terminal"]
const REQUIRE_PROMPT = ["console", "shell-session", "sh-session", "shellsession", "terminal"]
const BRACES = rx"^[{}]+|[{}]+$"

## Split source into Python-compatible logical source lines.
export pure lines_of(source: Str) -> List[Str] {
  var parts = []
  var offset = 0
  for found in LINE_BREAK.find(source) {
    parts += [source.byte_slice(offset, length: found.start - offset)]
    offset = found.start + found.text.byte_len()
  }
  if offset < source.byte_len() {
    parts += [source.byte_slice(offset)]
  }
  parts
}

pure opening_context(lines: List[Str], at: Int) -> Bool {
  var prior: List[Str] = []
  var cursor = at
  while cursor > 0 and prior.len() < 3 {
    cursor -= 1
    if lines[cursor].trim() == "" {
      if ! prior.is_empty() { break }
      continue
    }
    prior = [lines[cursor], @prior]
  }
  OTHER_REPO.matches(prior.join(" "))
}

pure closes(marker: List[Str], fence: Str) -> Bool {
  marker.len() == 3 and marker[1].byte_len() >= fence.byte_len() and marker[1].starts_with(fence) and marker[2].trim() == ""
}

# A code span cannot cross into the next list item, so an unpaired backtick must not shift the pairs after it.
pure inline_spans(prose: List[Str]) -> List[Span] {
  var output = []
  var start = 0
  for i in range(1, prose.len() + 1) {
    if i < prose.len() and !ITEM.matches(prose[i]) { continue }
    output += block_spans(prose[start..i], start)
    start = i
  }
  output
}

pure block_spans(prose: List[Str], offset: Int) -> List[Span] {
  let joined = prose.join("\n")
  var line_index = 0
  var line_start = 0
  var output = []
  for found in INLINE.find(joined) {
    while line_index < prose.len() and found.start > line_start + prose[line_index].byte_len() {
      line_start += prose[line_index].byte_len() + 1
      line_index += 1
    }
    let parts = INLINE.captures(found.text)
    # \x60 captures require their original left/right context only to distinguish
    # adjacent delimiters; a full span already has that boundary.
    if parts.len() != 3 { continue }
    let col = joined.byte_slice(line_start, length: found.start - line_start).count_chars()
    let text = SPACE.replace(parts[2].trim(), with: " ")
    output += [{line: offset + line_index + 1, col, text, shell: false, elsewhere: null}]
  }
  output
}

pure markdown(source: Str) -> List[Span] {
  let lines = lines_of(source)
  var prose = []
  var shell_spans: List[Span] = []
  var fence = ""
  var language = ""
  var foreign = false
  for i in range(0, lines.len()) {
    let line = lines[i]
    let marker = FENCE.captures(line)
    if fence == "" {
      if marker.len() == 3 {
        fence = marker[1]
        let info = SPACE.replace(marker[2].trim().lower(), with: " ").split(" ")
        language = BRACES.replace(info[0], with: "")
        foreign = opening_context(lines, i)
        prose += [""]
      } else {
        prose += [if line.starts_with("    ") or line.starts_with("\t") { "" } else { line }]
      }
    } else {
      prose += [""]
      if closes(marker, fence) {
        fence = ""
      } else if language in SHELLS {
        let prefixes = PROMPT.find(line)
        if prefixes.is_empty() and language in REQUIRE_PROMPT { continue }
        let offset = if prefixes.is_empty() { 0 } else { prefixes[0].text.byte_len() }
        let col = line.byte_slice(0, length: offset).count_chars()
        let elsewhere = if foreign { "the text says it runs in another repo" } else { null }
        shell_spans += [{line: i + 1, col, text: line.byte_slice(offset), shell: true, elsewhere}]
      }
    }
  }
  inline_spans(prose) + shell_spans
}

proc rst_spans(source: Str) -> List[Span] {
  let parsed = rst.scan(source)
  var output = []
  for i in range(0, parsed.raw.len()) {
    let line = parsed.raw[i]
    if i + 1 in parsed.shell {
      let indent = INDENT.find(line)[0].text.count_chars()
      output += [{line: i + 1, col: indent, text: line.trim(), shell: true, elsewhere: null}]
    } else if parsed.clean[i] != "" {
      for found in RST_INLINE.find(line) {
        let parts = RST_INLINE.captures(found.text)
        if parts.len() != 2 { continue }
        let col = line.byte_slice(0, length: found.start).count_chars()
        output += [{line: i + 1, col, text: parts[1], shell: false, elsewhere: null}]
      }
    }
  }
  output
}

## Lines are one-based; columns are zero-based Unicode scalar offsets, like the legacy auditor.
## Markdown emits prose inline spans first, then fenced shell spans, preserving legacy audit order.
export proc scan(source: Str, restructured: Bool) -> List[Span] {
  if restructured { rst_spans(source) } else { markdown(source) }
}

