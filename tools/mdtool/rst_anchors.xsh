##! reStructuredText block scanning and anchor discovery for mdtool.

use markdown_anchors as anchors

const ADORN = rx"""^([!-/:-@\[-`{-~])\1+\s*$"""
const DIRECTIVE = rx"(?u)^(\s*)\.\.\s+([\w:.+-]+)::(.*)$"
const TARGET = rx"""(?u)^\s*\.\.\s+_(`[^`]+`|[^:`][^:]*):(?:\s+(.*))?$"""
const INLINE = rx"""(?u)(?<![\w`])_`([^`]+)`"""
const INLINE_LITERAL = rx"""(?u)``(?=\S)(.+?)(?<=\S)``"""
const CHARACTER = rx"(?su)."
const LEADING = rx"(?u)^\s*"
const TRAILING = rx"(?u)\s*$"
const WHITESPACE = rx"(?u)\s+"
const TICKS = rx"^`+|`+$"
const VISIBLE = rx"""(?u)[`*|]|_+$|(?<=\w)__?(?=\s|$)"""
const ASCII_STRIP = rx"[^\x00-\x7f]"
const LEVEL_SEPARATOR = rx"[^a-z0-9]+"
const ID_LEADING = rx"^[^a-z]+"
const ID_TRAILING = rx"-+$"
const SHELL_OPTION = rx"(?u)^\s*:[\w-]+:"
const LITERAL_DIRECTIVES = ["code", "code-block", "sourcecode", "parsed-literal", "doctest", "highlight", "math", "raw", "csv-table", "graphviz", "mermaid"]
const SHELLS = ["sh", "bash", "shell", "console", "shell-session"]

## Raw and non-literal line views with shell-code locations, numbered from one.
export type Scan = {raw: List[Str], clean: List[Str], shell: List[Int]}

## Normalize a target name the same way reStructuredText link lookup does.
export pure name(text: Str) -> Str {
  WHITESPACE.replace(TICKS.replace(text.trim(), with: ""), with: " ").lower()
}

## Convert a heading or explicit target name to its Sphinx-compatible identifier.
export pure id(text: Str) -> Str {
  let letters = ASCII_STRIP.replace(text.nfkd(), with: "").lower()
  let separators = LEVEL_SEPARATOR.replace(letters, with: "-")
  ID_TRAILING.replace(ID_LEADING.replace(separators, with: ""), with: "")
}

## Track literal blocks, directives, and consecutive doctest lines.
export proc scan(text: Str) -> Scan {
  let raw = text.lines()
  var clean: List[Str] = []
  var shell: List[Int] = []
  var base = 0
  var is_shell = false
  var active = false
  var doctest = false
  for item in raw |> enumerate() {
    let line = item.value
    let trimmed = line.trim()
    let leading = LEADING.captures(line)
    let indent = if leading.len() == 0 { 0 } else { leading[0].count_chars() }
    let left = LEADING.replace(line, with: "")
    if doctest or (!active and left.starts_with(">>>")) {
      doctest = trimmed != ""
      if doctest {
        clean = clean + [""]
        continue
      }
    }
    if active {
      if trimmed == "" or indent > base {
        clean = clean + [""]
        if trimmed != "" and is_shell and !SHELL_OPTION.matches(line) { shell = shell + [item.index + 1] }
        continue
      }
      active = false
    }
    let directive = DIRECTIVE.captures(line)
    if directive.len() >= 4 and directive[2].lower() in LITERAL_DIRECTIVES {
      base = indent
      active = true
      is_shell = directive[3].trim().lower() in SHELLS
    } else if directive.len() == 0 and trimmed.ends_with("::") and !trimmed.starts_with("..") {
      base = indent
      active = true
      is_shell = false
    }
    # Inline literal contents are masked without shifting later matches on the line.
    var stripped = line
    for literal in INLINE_LITERAL.find(line) {
      let blank = CHARACTER.replace(literal.text, with: "\0")
      stripped = stripped.replace(literal.text, with: blank)
    }
    clean = clean + [stripped]
  }
  Scan(raw: raw, clean: clean, shell: shell)
}

pure visible(title: Str) -> Str {
  VISIBLE.replace(title, with: "").trim()
}

pure unique(elements: List[Str], value: Str) -> List[Str] {
  if value in elements { elements } else { elements + [value] }
}

## Find titles, explicit link targets, and inline target names.
export proc headings(text: Str) -> anchors.Anchors {
  let scanned = scan(text)
  let lines = [if item.value.trim() != "" and scanned.clean[item.index] == "" { "" } else { item.value } for item in scanned.raw |> enumerate()]
  var found: List[anchors.Heading] = []
  var styles: List[Str] = []
  var extra: List[Str] = []
  for item in lines |> enumerate() {
    let i = item.index
    let line = item.value
    if i + 1 >= lines.len() or line.trim() == "" or ADORN.matches(line) { continue }
    let under = ADORN.captures(lines[i + 1])
    if under.len() < 2 { continue }
    let adorn = TRAILING.replace(lines[i + 1], with: "")
    if adorn.count_chars() < TRAILING.replace(line, with: "").count_chars() { continue }
    let over = i > 0 and TRAILING.replace(lines[i - 1], with: "") == adorn
    if !over and (line != LEADING.replace(line, with: "") or (i > 0 and lines[i - 1].trim() != "")) { continue }
    let style = (if over { "over:" } else { "under:" }) + under[1]
    styles = unique(styles, style)
    var level = 1
    for entry in styles {
      if entry == style { break }
      level += 1
    }
    let title = visible(line)
    found = found + [anchors.Heading(line: i + 1, level: level, slug: id(title), title: title)]
  }
  for line in scanned.clean {
    let target = TARGET.captures(line)
    if target.len() >= 2 and (target.len() < 3 or target[2] == "") { extra = unique(extra, id(name(target[1]))) }
    for item in INLINE.find(line) {
      let entry = INLINE.captures(item.text)
      if entry.len() >= 2 { extra = unique(extra, id(name(entry[1]))) }
    }
  }
  anchors.Anchors(headings: found, extra: extra)
}
