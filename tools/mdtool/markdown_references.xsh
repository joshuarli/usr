##! Markdown link locations and named-reference diagnostics in legacy report order.
#
# Keep link targets separate from diagnostics so the caller can use its one
# rooted destination resolver. The legacy report places L005 with other
# per-line findings, then destination findings, then L006.

use markdown_links as links

const LINE_END = rx"\r\n|[\n\r\x0b\x0c\x1c-\x1e\u{85}\u{2028}\u{2029}]"
const FENCE = rx"(?u)^\s{0,3}(\x60{3,}|~{3,})"
const FOOTNOTE = rx"^ {0,3}\[\^[^]\n]+\]:"
const CODE = rx"""(?u)(?<!\x60)(\x60+)(?!\x60)((?:(?!\n[ \t]*\n)[\s\S])+?)(?<!\x60)\1(?!\x60)"""
const NOT_NEWLINE = rx"[^\n]"
const DEF = rx"""(?u)^\s{0,3}\[(?!\^)([^]]+)\]:(?:\s*(?:<([^>]+)>|(\S+)))?"""
const INLINE = rx"""(?u)!?\[[^]]*\]\((?:<([^>]+)>|((?:\([^\s()]*\)|[^\s)])+))(?:\s+['"][^'"]*['"])?\)"""
const AUTO = rx"""(?iu)<((?:https?://|mailto:)[^>]+)>|<a\s+href=['"]([^'"]+)['"]"""
const USE = rx"\[([^]]+)\](?:\[([^]]*)\])?"
const MULTILINE_USE = rx"\[([^]\n]*\n[^]]*)\](?:\[([^]]*)\])?"
const EXPLICIT = rx"\]\[[^]]*\]\z"
const BLANK = rx"(?u)[\s\u{1c}-\u{1f}]+"
const SCALAR = rx"(?s)."
const NON_ASCII = rx"[^\x00-\x7f]"

# Full default casefold differs from lowercase for these Unicode 16.0.0
# scalars (CaseFolding.txt C/F entries against scalar lowercase).
# © 2024 Unicode, Inc. Unicode-3.0: see UNICODE-LICENSE.txt
const CASEFOLD: Map[Str] = {
  "µ": "μ", "ß": "ss", "ŉ": "ʼn", "ſ": "s", "ǰ": "ǰ", "ͅ": "ι",
  "ΐ": "ΐ", "ΰ": "ΰ", "ς": "σ", "ϐ": "β", "ϑ": "θ", "ϕ": "φ",
  "ϖ": "π", "ϰ": "κ", "ϱ": "ρ", "ϵ": "ε", "և": "եւ", "ᏸ": "Ᏸ",
  "ᏹ": "Ᏹ", "ᏺ": "Ᏺ", "ᏻ": "Ᏻ", "ᏼ": "Ᏼ", "ᏽ": "Ᏽ", "ᲀ": "в",
  "ᲁ": "д", "ᲂ": "о", "ᲃ": "с", "ᲄ": "т", "ᲅ": "т", "ᲆ": "ъ",
  "ᲇ": "ѣ", "ᲈ": "ꙋ", "ẖ": "ẖ", "ẗ": "ẗ", "ẘ": "ẘ", "ẙ": "ẙ",
  "ẚ": "aʾ", "ẛ": "ṡ", "ẞ": "ss", "ὐ": "ὐ", "ὒ": "ὒ", "ὔ": "ὔ",
  "ὖ": "ὖ", "ᾀ": "ἀι", "ᾁ": "ἁι", "ᾂ": "ἂι", "ᾃ": "ἃι", "ᾄ": "ἄι",
  "ᾅ": "ἅι", "ᾆ": "ἆι", "ᾇ": "ἇι", "ᾈ": "ἀι", "ᾉ": "ἁι", "ᾊ": "ἂι",
  "ᾋ": "ἃι", "ᾌ": "ἄι", "ᾍ": "ἅι", "ᾎ": "ἆι", "ᾏ": "ἇι", "ᾐ": "ἠι",
  "ᾑ": "ἡι", "ᾒ": "ἢι", "ᾓ": "ἣι", "ᾔ": "ἤι", "ᾕ": "ἥι", "ᾖ": "ἦι",
  "ᾗ": "ἧι", "ᾘ": "ἠι", "ᾙ": "ἡι", "ᾚ": "ἢι", "ᾛ": "ἣι", "ᾜ": "ἤι",
  "ᾝ": "ἥι", "ᾞ": "ἦι", "ᾟ": "ἧι", "ᾠ": "ὠι", "ᾡ": "ὡι", "ᾢ": "ὢι",
  "ᾣ": "ὣι", "ᾤ": "ὤι", "ᾥ": "ὥι", "ᾦ": "ὦι", "ᾧ": "ὧι", "ᾨ": "ὠι",
  "ᾩ": "ὡι", "ᾪ": "ὢι", "ᾫ": "ὣι", "ᾬ": "ὤι", "ᾭ": "ὥι", "ᾮ": "ὦι",
  "ᾯ": "ὧι", "ᾲ": "ὰι", "ᾳ": "αι", "ᾴ": "άι", "ᾶ": "ᾶ", "ᾷ": "ᾶι",
  "ᾼ": "αι", "ι": "ι", "ῂ": "ὴι", "ῃ": "ηι", "ῄ": "ήι", "ῆ": "ῆ",
  "ῇ": "ῆι", "ῌ": "ηι", "ῒ": "ῒ", "ΐ": "ΐ", "ῖ": "ῖ", "ῗ": "ῗ",
  "ῢ": "ῢ", "ΰ": "ΰ", "ῤ": "ῤ", "ῦ": "ῦ", "ῧ": "ῧ", "ῲ": "ὼι",
  "ῳ": "ωι", "ῴ": "ώι", "ῶ": "ῶ", "ῷ": "ῶι", "ῼ": "ωι", "ꭰ": "Ꭰ",
  "ꭱ": "Ꭱ", "ꭲ": "Ꭲ", "ꭳ": "Ꭳ", "ꭴ": "Ꭴ", "ꭵ": "Ꭵ", "ꭶ": "Ꭶ",
  "ꭷ": "Ꭷ", "ꭸ": "Ꭸ", "ꭹ": "Ꭹ", "ꭺ": "Ꭺ", "ꭻ": "Ꭻ", "ꭼ": "Ꭼ",
  "ꭽ": "Ꭽ", "ꭾ": "Ꭾ", "ꭿ": "Ꭿ", "ꮀ": "Ꮀ", "ꮁ": "Ꮁ", "ꮂ": "Ꮂ",
  "ꮃ": "Ꮃ", "ꮄ": "Ꮄ", "ꮅ": "Ꮅ", "ꮆ": "Ꮆ", "ꮇ": "Ꮇ", "ꮈ": "Ꮈ",
  "ꮉ": "Ꮉ", "ꮊ": "Ꮊ", "ꮋ": "Ꮋ", "ꮌ": "Ꮌ", "ꮍ": "Ꮍ", "ꮎ": "Ꮎ",
  "ꮏ": "Ꮏ", "ꮐ": "Ꮐ", "ꮑ": "Ꮑ", "ꮒ": "Ꮒ", "ꮓ": "Ꮓ", "ꮔ": "Ꮔ",
  "ꮕ": "Ꮕ", "ꮖ": "Ꮖ", "ꮗ": "Ꮗ", "ꮘ": "Ꮘ", "ꮙ": "Ꮙ", "ꮚ": "Ꮚ",
  "ꮛ": "Ꮛ", "ꮜ": "Ꮜ", "ꮝ": "Ꮝ", "ꮞ": "Ꮞ", "ꮟ": "Ꮟ", "ꮠ": "Ꮠ",
  "ꮡ": "Ꮡ", "ꮢ": "Ꮢ", "ꮣ": "Ꮣ", "ꮤ": "Ꮤ", "ꮥ": "Ꮥ", "ꮦ": "Ꮦ",
  "ꮧ": "Ꮧ", "ꮨ": "Ꮨ", "ꮩ": "Ꮩ", "ꮪ": "Ꮪ", "ꮫ": "Ꮫ", "ꮬ": "Ꮬ",
  "ꮭ": "Ꮭ", "ꮮ": "Ꮮ", "ꮯ": "Ꮯ", "ꮰ": "Ꮰ", "ꮱ": "Ꮱ", "ꮲ": "Ꮲ",
  "ꮳ": "Ꮳ", "ꮴ": "Ꮴ", "ꮵ": "Ꮵ", "ꮶ": "Ꮶ", "ꮷ": "Ꮷ", "ꮸ": "Ꮸ",
  "ꮹ": "Ꮹ", "ꮺ": "Ꮺ", "ꮻ": "Ꮻ", "ꮼ": "Ꮼ", "ꮽ": "Ꮽ", "ꮾ": "Ꮾ",
  "ꮿ": "Ꮿ", "ﬀ": "ff", "ﬁ": "fi", "ﬂ": "fl", "ﬃ": "ffi", "ﬄ": "ffl",
  "ﬅ": "st", "ﬆ": "st", "ﬓ": "մն", "ﬔ": "մե", "ﬕ": "մի", "ﬖ": "վն",
  "ﬗ": "մխ",
}

type Definition = {target: Str, line: Int}
## Positioned targets, missing-reference errors, and final unused warnings.
export type Scan = {targets: List[links.Link], missing: List[links.Finding], unused: List[links.Finding], definition_lines: List[Int]}
type View = {raw: List[Str], clean: List[Str]}

## Split lines using the same boundaries as Markdown reference scanning.
export pure split_lines(text: Str) -> List[Str] {
  var start = 0
  collect {
    for sep in LINE_END.find(text) {
      yield text.byte_slice(start, length: sep.start - start)
      start = sep.end
    }
    if start < text.byte_len() { yield text.byte_slice(start) }
  }
}

pure visible(text: Str) -> View {
  let raw = split_lines(text)
  var fence = ""
  var footnote = false
  let admitted = collect {
    for row in raw {
      if fence == "" and FOOTNOTE.matches(row) {
        footnote = true
      } else if ! (footnote and row.starts_with("    ")) and BLANK.replace(row, with: "") != "" and fence == "" {
        footnote = false
      }
      let scan = if footnote and row.starts_with("    ") { row.byte_slice(4) } else { row }
      let mark = FENCE.captures(scan)
      if mark.len() >= 2 {
        if fence == "" { fence = mark[1] } else if mark[1].starts_with(fence) { fence = "" }
        yield ""
      } else if fence != "" or scan.starts_with("    ") or scan.starts_with("\t") {
        yield ""
      } else {
        yield row
      }
    }
  }
  let joined = admitted.join("\n")
  var offset = 0
  let parts = collect {
    for hit in CODE.find(joined) {
      yield joined.byte_slice(offset, length: hit.start - offset)
      yield NOT_NEWLINE.replace(hit.text, with: "\0")
      offset = hit.end
    }
    yield joined.byte_slice(offset)
  }
  View(raw:, clean: if raw.is_empty() { [] } else { parts.join("").split("\n") })
}

pure label(text: Str) -> Str {
  let compact = BLANK.replace(text, with: " ").trim()
  if ! NON_ASCII.matches(compact) { return compact.lower() }
  [CASEFOLD.get(c.text) ?? c.text.lower() for c in SCALAR.find(compact)].join("")
}

pure reference_label(parts: List[Str]) -> Str {
  label(if parts.len() >= 3 and parts[2] != "" { parts[2] } else { parts[1] })
}

## Scan one bounded Markdown document without accessing the checkout.
export pure scan(file: Str, text: Str) -> Scan {
  let view = visible(text)
  var defs: Map[Definition] = {}
  var order: List[Str] = []
  var by_line: Map[Int, Str] = {}
  var definition_lines: List[Int] = []
  var used: Map[Bool] = {}
  for row in view.clean |> enumerate() {
    let parts = DEF.captures(row.value)
    if parts.len() < 2 { continue }
    var dest = if parts.len() >= 3 and parts[2] != "" { parts[2] } else if parts.len() >= 4 { parts[3] } else { "" }
    if dest == "" and row.index + 1 < view.raw.len() {
      let words = BLANK.replace(view.raw[row.index + 1], with: " ").trim().split(" ")
      dest = rx"^[<>]+|[<>]+$".replace(words[0], with: "")
    }
    if dest == "" { continue }
    let key = label(parts[1])
    if key not in defs { order += [key] }
    defs = defs.set(key, Definition(target: dest, line: row.index + 1))
    by_line = by_line.set(row.index + 1, dest)
    definition_lines += [row.index + 1]
  }
  for hit in MULTILINE_USE.find(view.clean.join("\n")) {
    let key = reference_label(MULTILINE_USE.captures(hit.text))
    if key in defs { used = used.set(key, true) }
  }
  var targets: List[links.Link] = []
  var missing: List[links.Finding] = []
  for row in view.clean |> enumerate() {
    let n = row.index + 1
    let line = row.value
    if let Ok(target) = by_line.get(n) {
      targets += [links.Link(line: n, col: 1, target:)]
      continue
    }
    for hit in INLINE.find(line) {
      let parts = INLINE.captures(hit.text)
      let target = if parts[1] != "" { parts[1] } else { parts[2] }
      targets += [links.Link(line: n, col: line.byte_slice(0, length: hit.start).count_chars() + 1, target:)]
    }
    for hit in AUTO.find(line) {
      let parts = AUTO.captures(hit.text)
      let target = if parts[1] != "" { parts[1] } else { parts[2] }
      targets += [links.Link(line: n, col: line.byte_slice(0, length: hit.start).count_chars() + 1, target:)]
    }
    for hit in USE.find(line) {
      let key = reference_label(USE.captures(hit.text))
      let col = line.byte_slice(0, length: hit.start).count_chars() + 1
      if let Ok(definition) = defs.get(key) {
        used = used.set(key, true)
        if ! line.byte_slice(hit.end).starts_with("(") {
          targets += [links.Link(line: n, col:, target: definition.target)]
        }
      } else if EXPLICIT.matches(hit.text) {
        missing += [links.Finding(file:, line: n, col:, code: "L005", severity: "error",
          message: "missing reference definition", target: key)]
      }
    }
  }
  let unused = collect {
    for key in order {
      if key not in used {
        yield links.Finding(file:, line: defs[key].line, col: 1, code: "L006", severity: "warn",
          message: "unused reference definition", target: key)
      }
    }
  }
  Scan(targets:, missing:, unused:, definition_lines:)
}
