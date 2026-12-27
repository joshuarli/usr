##! Audit section and planning pointers in decoded source comments and docstrings.

use markdown_links as links

const SECTION = rx"(?iu)(?:§\s*|\b(?:section|sec\.|clause|chapter|milestone)\s+)\d+(?:\.\d+)*[a-z]?\b"
const STANDARD = rx"(?iu)\b(?:RFCs?|PEPs?|ISO|IEC|IEEE\d*|ECMA\w*|POSIX|W3C|WHATWG|IETF|SARIF|Unicode|UAX|UTS|TR\d+|OAuth|OpenAPI|Promises/A\+|spec\w*|standards?)\b|https?://"
const LABEL = rx"(?u)\b(?:M\d{1,2}|Phase\s+\d+)\b"
const PLAN = rx"(?iu)\b(?:milestones?|roadmap|plan(?:ned|s)?|rollout|TODO|FIXME|XXX|follow[- ]?ups?|defer(?:red)?|not yet|for now|temporar(?:y|ily)|later|until|ships?|lands?)\b"
const VENDORED = rx"""(?u)(?:^|/)(?:vendor(?:ed)?|third[_-]party|node_modules|external)/|\.min\.js$|(?:^|/)lib\.[\w.]+\.d\.ts$"""
const EXTENSION = rx"(?i)\.(?:py|sh|bash|toml|yaml|yml|mk|rb|sql|lua|rs|c|h|cc|cpp|go|java|js|ts|kdl|html)$"
const SCALAR = rx"(?su)."
const SPACE = rx"(?u)\s+"
const STOP = rx"(?s)(?=\. |\.\n|\n\n)"

## A decoded source comment or explicit docstring, with its source starting line.
export type Comment = {line: Int, text: Str}

## Whether this source file is in the pointer audit scope.
export pure eligible(file: Str) -> Bool {
  EXTENSION.matches(file) and !VENDORED.matches(file)
}

pure window(text: Str, offset: Int, end: Int) -> Str {
  let before = text.byte_slice(0, length: offset)
  let after = text.byte_slice(end)
  let prefix = SCALAR.find(before)
  let suffix = SCALAR.find(after)
  let bounded_before = if prefix.len() > 400 { before.byte_slice(prefix[prefix.len() - 400].start) } else { before }
  let bounded_after = if suffix.len() > 400 { after.byte_slice(0, length: suffix[400].start) } else { after }
  let left = STOP.find(bounded_before)
  let right = STOP.find(bounded_after)
  let tail = if left.is_empty() { bounded_before } else { bounded_before.byte_slice(left[-1].start + 1) }
  let head = if right.is_empty() { bounded_after } else { bounded_after.byte_slice(0, length: right[0].start) }
  tail + text.byte_slice(offset, length: end - offset) + head
}

pure finding(file: Str, item: Comment, offset: Int, code: Str, message: Str, target: Str) -> links.Finding {
  let line = item.line + item.text.byte_slice(0, length: offset).split("\n").len() - 1
  links.Finding(file:, line:, col: 1, code:, severity: "warn", message:, target:)
}

## Match Python's grouping of adjacent single-line spans, in extractor order.
export pure blocks(comments: List[Comment]) -> List[Comment] {
  var output: List[Comment] = []
  var expected = -1
  for comment in comments {
    if !output.is_empty() and comment.line == expected and "\n" not in comment.text {
      let last = output[-1]
      output = output[..-1] + [Comment(line: last.line, text: last.text + "\n" + comment.text)]
      expected += 1
    } else {
      output = output + [comment]
      expected = comment.line + comment.text.split("\n").len()
    }
  }
  output
}

## P002/P003 only. The caller owns lexical comments and explicit docstrings.
export pure check(file: Str, comments: List[Comment], custom: Regex?) -> List[links.Finding] {
  if !eligible(file) { return [] }
  collect {
    for item in blocks(comments) {
      let surface = item.text.trim()
      let quoted = surface.starts_with("\"") or surface.starts_with("“") or surface.starts_with(">")
      for hit in SECTION.find(item.text) {
        let scope = if hit.text.starts_with("§") { item.text } else { window(item.text, hit.start, hit.end) }
        if quoted or STANDARD.matches(scope) { continue }
        yield finding(file, item, hit.start, "P002", "comment points to a numbered section", SPACE.replace(hit.text, with: " "))
      }
      for hit in LABEL.find(item.text) {
        if PLAN.matches(window(item.text, hit.start, hit.end)) {
          yield finding(file, item, hit.start, "P003", "comment uses a planning label", hit.text)
        }
      }
      if let pattern = custom {
        for hit in pattern.find(item.text) {
          yield finding(file, item, hit.start, "P003", "comment uses a planning label", hit.text)
        }
      }
    }
  }
}
