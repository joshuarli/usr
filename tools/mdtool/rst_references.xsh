##! Generic reStructuredText reference definitions and uses (not Sphinx roles).

use markdown_links as links
use rst_anchors as rst

const TARGET = rx"""(?u)^\s*\.\.\s+_(\x60[^\x60]+\x60|[^:\x60][^:]*):(?:\s+(.*))?$"""
const INLINE_TARGET = rx"""(?u)(?<![\w\x60])_\x60([^\x60]+)\x60"""
const SUB_DEFINITION = rx"""(?u)^\s*\.\.\s+\|"""
const PHRASE = rx"""(?u)(:[\w:.+-]+:)?\x60((?:[^\x60\n]|\n(?![ \t]*\n))+)\x60(:[\w:.+-]+:)?(__?)?"""
const PHRASE_TEXT = rx"""\x60([^\x60]+)\x60"""
const ROLE = rx"""(?u)^:[\w:.+-]+:|:[\w:.+-]+:__?$|:[\w:.+-]+:$"""
const EMBEDDED = rx"""(?su)^(.*?)\s*<([^<>]+)>$"""
const SUB_USE = rx"""\|([^|\n]+)\|(__?)"""
const SHORT = rx"""(?u)(?<![\w\x60|\]\\])([A-Za-z0-9](?:[\w.+-]*[A-Za-z0-9])?)_(?![\w\x60])"""
const SPACE = rx"(?u)\s+"
const SCALAR = rx"(?su)."

type Reference = {offset: Int, label: Str}
type Definition = {line: Int, label: Str}

pure mask(text: Str, start: Int, end: Int) -> Str {
  let span = text.byte_slice(start, length: end - start)
  let blank = [if char.text == "\n" { "\n" } else { [" " for _ in range(char.text.byte_len())].join("") }
    for char in SCALAR.find(span)].join("")
  text.byte_slice(0, length: start) + blank + text.byte_slice(end)
}

pure ref_at(file: Str, body: Str, reference: Reference) -> links.Finding {
  let lines = body.byte_slice(0, length: reference.offset).split("\n")
  links.Finding(file:, line: lines.len(), col: lines[-1].count_chars() + 1,
    code: "L005", severity: "error", message: "missing reference target", target: reference.label)
}

## Only generic named references; rooted destinations and Sphinx roles are not inputs.
export pure check(file: Str, clean: List[Str], headings: List[Str]) -> List[links.Finding] {
  var known: Map[Bool] = {}
  var defined: Map[Bool] = {}
  var used: Map[Bool] = {}
  var definitions: List[Definition] = []
  for heading in headings { known = known.set(rst.name(heading), true) }
  var body_lines: List[Str] = []
  for row in clean |> enumerate() {
    let target = TARGET.captures(row.value)
    if target.len() >= 2 {
      let label = rst.name(target[1])
      known = known.set(label, true)
      let destination = if target.len() >= 3 { target[2].trim() } else { "" }
      if destination.ends_with("_") {
        used = used.set(rst.name(destination.byte_slice(0, length: destination.byte_len() - 1)), true)
      } else if destination != "" and label not in defined {
        defined = defined.set(label, true)
        definitions = definitions + [Definition(line: row.index + 1, label:)]
      }
      body_lines = body_lines + [""]
      continue
    }
    for hit in INLINE_TARGET.find(row.value) {
      let fields = INLINE_TARGET.captures(hit.text)
      known = known.set(rst.name(fields[1]), true)
    }
    body_lines = body_lines + [if SUB_DEFINITION.matches(row.value) { "" } else { row.value }]
  }
  let body = body_lines.join("\n")
  var masked = body
  var references: List[Reference] = []
  for hit in PHRASE.find(body) {
    masked = mask(masked, hit.start, hit.end)
    if ROLE.matches(hit.text) or !hit.text.ends_with("_") { continue }
    let fields = PHRASE_TEXT.captures(hit.text)
    let payload = fields[1]
    let embedded = EMBEDDED.captures(payload)
    if embedded.len() >= 3 {
      let target = SPACE.replace(embedded[2].trim(), with: " ")
      if target.ends_with("_") {
        references = references + [Reference(offset: hit.start, label: rst.name(target.byte_slice(0, length: target.byte_len() - 1)))]
      } else if !hit.text.ends_with("__") and embedded[1].trim() != "" {
        known = known.set(rst.name(embedded[1]), true)
      }
    } else if !hit.text.ends_with("__") {
      references = references + [Reference(offset: hit.start, label: rst.name(payload))]
    }
  }
  for hit in SUB_USE.find(body) {
    masked = mask(masked, hit.start, hit.end)
    if !hit.text.ends_with("__") {
      let fields = SUB_USE.captures(hit.text)
      references = references + [Reference(offset: hit.start, label: rst.name(fields[1]))]
    }
  }
  for hit in SHORT.find(masked) {
    let fields = SHORT.captures(hit.text)
    references = references + [Reference(offset: hit.start, label: rst.name(fields[1]))]
  }
  var findings: List[links.Finding] = []
  for reference in references {
    used = used.set(reference.label, true)
    if reference.label not in known { findings = findings + [ref_at(file, body, reference)] }
  }
  for item in definitions {
    if item.label not in used {
      findings = findings + [links.Finding(file:, line: item.line, col: 1, code: "L006", severity: "warn",
        message: "unused reference definition", target: item.label)]
    }
  }
  findings
}
