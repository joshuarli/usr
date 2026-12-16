##! Lexical source comments. Python docstrings stay explicit metadata.

use prose_pointers as pointers

const SCALAR = rx"(?su)."
const ALNUM = rx"(?u)^[\p{L}\p{N}]$"
const HEX = rx"^[0-9a-fA-F]+$"
const HASH = ["py", "sh", "bash", "toml", "yaml", "yml", "mk", "rb"]
const DASH = ["sql", "lua"]
const CHAR_LITERAL = ["rs", "c", "h", "cc", "cpp", "go", "java"]

pure peek(chars: List[Str], index: Int) -> Str {
  if index < 0 or index >= chars.len() { "" } else { chars[index] }
}

pure starts(chars: List[Str], at: Int, marker: List[Str]) -> Bool {
  if at + marker.len() > chars.len() { return false }
  for i in range(marker.len()) {
    if chars[at + i] != marker[i] { return false }
  }
  true
}

pure find_delimiter(chars: List[Str], start: Int, marker: List[Str]) -> Int {
  var i = start
  while i < chars.len() {
    if starts(chars, i, marker) { return i }
    i += 1
  }
  chars.len()
}

pure quote_end(chars: List[Str], start: Int, ext: Str, quote: Str) -> Int {
  let triple = peek(chars, start + 1) == quote and peek(chars, start + 2) == quote
  let width = if triple { 3 } else { 1 }
  let needle = if triple { [quote, quote, quote] } else { [quote] }
  let multiline = triple or quote == "`" or ext in ["sh", "bash"] or (ext == "rs" and quote == "\"")
  var i = start + width
  while i < chars.len() {
    if chars[i] == "\\" {
      i += 2
      continue
    }
    if chars[i] == "\n" and !multiline { break }
    if starts(chars, i, needle) { return i + width }
    i += 1
  }
  if i > chars.len() { chars.len() } else { i }
}

pure char_end(chars: List[Str], start: Int) -> Int {
  if peek(chars, start + 1) == "\\" {
    let escape = peek(chars, start + 2)
    if escape == "u" and peek(chars, start + 3) == "{" {
      var end = start + 4
      while HEX.matches(peek(chars, end)) { end += 1 }
      if end > start + 4 and peek(chars, end) == "}" and peek(chars, end + 1) == "'" { return end + 2 }
    }
    if escape == "x" and HEX.matches(peek(chars, start + 3)) and HEX.matches(peek(chars, start + 4)) and peek(chars, start + 5) == "'" { return start + 6 }
    if escape not in ["", "\n"] and peek(chars, start + 3) == "'" { return start + 4 }
  } else if peek(chars, start + 1) not in ["", "'", "\n"] and peek(chars, start + 2) == "'" {
    return start + 3
  }
  start + 1
}

## Extract comments in source order without interpreting source code or docstrings.
export pure comments(file: Str, text: Str) -> List[pointers.Comment] {
  if !pointers.eligible(file) { return [] }
  let ext = file.lower().split(".")[-1]
  let marker = if ext in HASH { ["#"] } else if ext in DASH { ["-", "-"] } else if ext == "html" { ["<", "!", "-", "-"] } else { ["/", "/"] }
  let block = ext not in HASH and ext not in DASH and ext != "html"
  let chars = [match_at.text for match_at in SCALAR.find(text)]
  var out: List[pointers.Comment] = []
  var line = 1
  var i = 0
  while i < chars.len() {
    var next = i + 1
    let ch = chars[i]
    if block and starts(chars, i, ["/", "*"]) {
      let end = find_delimiter(chars, i + 2, ["*", "/"])
      out = out + [pointers.Comment(line:, text: chars[i + 2..end].join(""))]
      next = if end == chars.len() { end } else { end + 2 }
    } else if starts(chars, i, marker) {
      let end = find_delimiter(chars, i + marker.len(), if ext == "html" { ["-", "-", ">"] } else { ["\n"] })
      out = out + [pointers.Comment(line:, text: chars[i + marker.len()..end].join(""))]
      next = if end == chars.len() { end } else if ext == "html" { end + 3 } else { end + 1 }
    } else if ext == "rs" and ch == "r" and !(ALNUM.matches(peek(chars, i - 1)) or peek(chars, i - 1) == "_") {
      var quote = i + 1
      while peek(chars, quote) == "#" { quote += 1 }
      if peek(chars, quote) == "\"" {
        let closer = ["\"", @chars[i + 1..quote]]
        let end = find_delimiter(chars, quote + 1, closer)
        next = if end == chars.len() { end } else { end + closer.len() }
      }
    } else if ch == "'" and ext in CHAR_LITERAL {
      next = char_end(chars, i)
    } else if ch == "'" and (ext in HASH or ext in DASH) and ext != "py" and ALNUM.matches(peek(chars, i - 1)) {
      next = i + 1
    } else if ch in ["\"", "'", "`"] {
      next = quote_end(chars, i, ext, ch)
    }
    for consumed in range(i, next) { line += 1 when chars[consumed] == "\n" }
    i = next
  }
  out
}
