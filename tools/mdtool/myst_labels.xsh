##! MyST label and role input, matching the existing Markdown visibility policy.

const FENCE = rx"(?u)^\s{0,3}(`{3,}|~{3,})"
const INLINE = rx"""(?u)(?<!`)(`+)(?!`)((?:(?!\n[ \t]*\n)[\s\S])+?)(?<!`)\1(?!`)"""
const MASK = rx"(?u)[^\n]"
const LABEL = rx"(?u)^\s{0,3}\(([^()\s][^()]*)\)=\s*$"
const ROLE = rx"""\{(?:std:)?ref\}`([^`\n]+)`"""

## Return explicit MyST label names, in source order.
export pure labels(text: Str) -> List[Str] {
  collect {
    for line in text.lines() {
      let matched = LABEL.captures(line)
      if matched.len() >= 2 { yield matched[1] }
    }
  }
}

## Retain raw content only on visible lines with a reference directive.
## Mask inline code and fenced/indented blocks without changing line numbers.
export pure references(text: Str) -> Str {
  let raw = text.lines()
  var fence = ""
  let visible = collect {
    for line in raw {
      let marker = FENCE.captures(line)
      if marker.len() >= 2 {
        let token = marker[1]
        if fence == "" { fence = token } else if token.starts_with(fence) { fence = "" }
        yield ""
      } else if fence != "" or line.starts_with("    ") or line.starts_with("\t") {
        yield ""
      } else {
        yield line
      }
    }
  }
  let body = visible.join("\n")
  var last = 0
  var masked = ""
  for span in INLINE.find(body) {
    masked += body.byte_slice(last, length: span.start - last)
    masked += MASK.replace(span.text, with: "\0")
    last = span.end
  }
  masked += body.byte_slice(last)
  let clean = masked.split("\n")
  [if "{ref}" in clean[index] or "{std:ref}" in clean[index] { raw[index] } else { clean[index] }
   for index in range(0, raw.len())].join("\n")
}

## MyST reference role matcher, incl. the optional standard domain prefix.
export pure role() -> Regex { ROLE }
