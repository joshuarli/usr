##! Text that others wrote, made safe to decode, to show and to print.

const PIECE_BYTES = 1024
const REPLACEMENT = "\u{FFFD}"
const DELETE = 127
# Bytes that can start a character of two to four bytes.
const FIRST_LEAD = 194
const LAST_LEAD = 244
# Control characters that take two bytes, the first of which is 194.
const FIRST_WIDE = 128
const LAST_WIDE = 159
const DIGITS = "0123456789abcdef"

# How many bytes the character that starts at a position has, or 0 if none starts there.
pure width_at(data: Bytes, at: Int) -> Int {
  let lead = data.byte_at(at) ?? 0
  if lead < 128 { return 1 }
  let width = if lead >= 194 and lead < 224 { 2 } else if lead >= 224 and lead < 240 { 3 } else if lead >= 240 and lead < 245 { 4 } else { 0 }
  if width == 0 or at + width > data.len() or data.slice(at, width).utf8() is Err(_) { return 0 }
  width
}

## Bytes as text. Each byte that belongs to no character is replaced. The time this takes grows only with the length.
export pure decoded(data: Bytes) -> Str {
  if let Ok(whole) = data.utf8() { return whole }
  var out: List[Str] = []
  var at = 0
  while at < data.len() {
    if let Ok(piece) = data.slice(at, PIECE_BYTES).utf8() {
      out += [piece]
      at += PIECE_BYTES
      continue
    }
    let end = if at + PIECE_BYTES < data.len() { at + PIECE_BYTES } else { data.len() }
    while at < end {
      let start = at
      while at < end {
        let lead = data.byte_at(at) ?? 0
        if lead < 128 {
          at += 1
          continue
        }
        if lead < FIRST_LEAD or lead > LAST_LEAD { break }
        let width = width_at(data, at)
        if width == 0 { break }
        at += width
      }
      if at > start { out += [data.slice(start, at - start).utf8() ?? ""] }
      let lost = at
      while at < end {
        let lead = data.byte_at(at) ?? 0
        if lead < 128 or (lead >= FIRST_LEAD and lead <= LAST_LEAD and width_at(data, at) > 0) { break }
        at += 1
      }
      if at > lost { out += [[REPLACEMENT for _ in range(at - lost)].join("")] }
    }
  }
  out.join("")
}

## The same text with each control character except newline and tab spelled as a JSON escape. A JSON encoder leaves DEL
## and the C1 characters as they are, and terminals obey some of them, so this also makes JSON safe to print.
export pure escaped(text: Str) -> Str {
  if !rx"[\x00-\x08\x0b-\x1f\x{7f}-\x{9f}]".matches(text) { return text }
  var out = text
  for code in [code for code in range(LAST_WIDE + 1) if (code < 32 and code != 9 and code != 10) or code >= DELETE] {
    if let Ok(control) = bytes.from_ints(if code < FIRST_WIDE { [code] } else { [194, code] }) {
      out = out.replace(control.utf8() ?? "", with: f"\\u00{DIGITS.byte_slice(code / 16, 1)}{DIGITS.byte_slice(code % 16, 1)}")
    }
  }
  out
}

## Text for one line of a person's terminal: whatever is not printable ASCII becomes a question mark.
export pure printable(text: Str) -> Str {
  rx"[^\x20-\x7e]".replace(text, with: "?")
}

## A path as a file system that ignores case and invisible characters sees it.
export pure folded(name: Str) -> Str {
  rx"[\x{200c}-\x{200f}\x{202a}-\x{202e}\x{206a}-\x{206f}\x{feff}]".replace(name, with: "").upper().lower()
}
