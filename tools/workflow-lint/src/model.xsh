##! Read positioned YAML nodes and construct workflow diagnostics.

use rules
use unicode

## One composed document, indexed by node identity.
export type Document = List[YamlNode]
## One ordered mapping entry.
export type Entry = {key: YamlNode, value: YamlNode}

## The location for file-level findings.
export const START = {line: 1, column: 1}
pure missing() -> YamlNode { {kind: "", style: "", text: "", line: 1, column: 1, end_line: 1, end_column: 1, items: [], entries: []} }

## Return the first matching mapping entry, or nodes with an empty kind.
export pure lookup(doc: Document, parent: YamlNode, name: Str) -> Entry {
  for pair in parent.entries {
    let key = doc[pair.key]
    if key.kind == "scalar" and key.text == name {
      return Entry(key: key, value: doc[pair.value])
    }
  }
  Entry(key: missing(), value: missing())
}

## Return a mapping value, or a node with an empty kind.
export pure get(doc: Document, parent: YamlNode, name: Str) -> YamlNode {
  lookup(doc, parent, name).value
}

## Resolve ordered key and value nodes.
export pure pairs(doc: Document, node: YamlNode) -> List[Entry] {
  [Entry(key: doc[pair.key], value: doc[pair.value]) for pair in node.entries]
}

## Resolve a sequence in source order.
export pure items(doc: Document, node: YamlNode) -> List[YamlNode] {
  [doc[index] for index in node.items]
}

## Return the scalar mapping keys in source order.
export pure keys(doc: Document, node: YamlNode) -> List[Str] {
  [entry.key.text for entry in pairs(doc, node) if entry.key.kind == "scalar"]
}

## Return workflow jobs that have scalar IDs and mapping bodies.
export pure jobs(doc: Document) -> List[Entry] {
  [entry for entry in pairs(doc, get(doc, doc[0], "jobs")) if entry.key.kind == "scalar" and entry.value.kind == "mapping"]
}

## Return mapping-valued steps beneath a job or action runs node.
export pure step_mappings(doc: Document, parent: YamlNode) -> List[YamlNode] {
  [step for step in items(doc, get(doc, parent, "steps")) if step.kind == "mapping"]
}

## Test for the GitHub action metadata basenames.
export pure action_path(source: Path) -> Bool {
  source.basename() in ["action.yml", "action.yaml"]
}

## Recognize metadata by basename or document shape.
export pure action_file(source: Path, docs: List[Document]) -> Bool {
  if action_path(source) { return true }
  for doc in docs {
    let names = keys(doc, doc[0])
    if "runs" in names and !("jobs" in names or "on" in names) { return true }
  }
  false
}

## Report repeated scalar keys once per composed mapping.
export pure duplicates(doc: Document) -> List[rules.Diagnostic] {
  var findings: List[rules.Diagnostic] = []
  var pending = [0]
  var visited: List[Int] = []
  while !pending.is_empty() {
    let index = pending[-1]
    pending = pending[..-1]
    if index in visited { continue }
    let node = doc[index]
    if node.kind == "scalar" { continue }
    visited = visited.push(index)
    var names: List[Str] = []
    for pair in node.entries {
      let key = doc[pair.key]
      if key.kind == "scalar" {
        if key.text in names {
          findings = findings.push(rules.report(key, .DuplicateKey, f"duplicate key '{key.text}'"))
        }
        names = names.push(key.text)
      }
    }
    pending = pending + [pair.value for pair in node.entries] + node.items
  }
  findings
}

## Keep the first occurrence of each value.
export pure unique(values: List[Str]) -> List[Str] {
  var distinct: List[Str] = []
  for value in values {
    if !(value in distinct) { distinct = distinct.push(value) }
  }
  distinct
}

## Quote text in diagnostics using the pinact message convention.
export pure repr(text: Str) -> Str {
  let quote = if "'" in text and !("\"" in text) { "\"" } else { "'" }
  var out = quote
  for char in text {
    out = out + match char {
      "\\" => "\\\\"
      "\n" => "\\n"
      "\r" => "\\r"
      "\t" => "\\t"
      else => if char == quote { "\\" + char } else if unicode.printable(char) { char } else { escape(unicode.codepoint(char)) }
    }
  }
  out + quote
}

pure escape(point: Int) -> Str {
  let size = if point < 256 { 2 } else if point < 65536 { 4 } else { 8 }
  let prefix = if size == 2 { "\\x" } else if size == 4 { "\\u" } else { "\\U" }
  prefix + unicode.hex(point, size)
}
