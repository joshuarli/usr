##! Check action-reference spelling and immutable pins without resolving Git refs.

use model
use rules

error ReferenceError = InvalidAction(spec: Str) | InvalidRepository(name: Str) | InvalidPath(name: Str) | InvalidRef(ref: Str)

type Ref = {repository: Str, ref: Str}
type Use = {index: Int, key: YamlNode, value: YamlNode, flow: Bool, scoped: Bool, lockable: Bool}
type Visit = {index: Int, flow: Bool, scoped: Bool}

const NON_ACTION = ["with", "env", "inputs", "outputs", "secrets", "permissions", "matrix", "concurrency"]
const USES_LINE = rx"""\A([ \t]*(?:-[ \t]+)?)(?:uses|'uses'|"uses")[ \t]*:[ \t]*(.*)\z"""
const USES_VALUE = rx"""\A(?:'([^ \t#'"]+)'|"([^ \t#'"]+)"|([^ \t#'"]+))[ \t]*(?:#.*)?\z"""
const SHA = rx"\A[0-9a-fA-F]{40}\z"

pure valid_ref(ref: Str) -> Bool {
  if ref == "" or ref.starts_with("-") or ref.ends_with(".") or ".." in ref or "@{" in ref or
    rx"[\x00-\x20\x7f~^:?*\[\\]".matches(ref) { return false }
  for part in ref.split("/") {
    if part == "" or part.starts_with(".") or part.ends_with(".lock") { return false }
  }
  true
}

pure parse(spec: Str) -> Result[Ref?, ReferenceError] {
  if spec.starts_with("./") or spec.starts_with("docker://") { return Ok(null) }
  if spec.starts_with("$/") {
    let relative = spec[2..]
    if relative != "" and ![part for part in relative.split("/") if part in ["", ".", ".."]].is_empty() {
      return Err(ReferenceError.InvalidPath(spec))
    }
    return Ok(null)
  }
  let pieces = spec.split("@")
  if pieces.len() != 2 { return Err(ReferenceError.InvalidAction(spec)) }
  let name = pieces[0]
  let ref = pieces[1]
  let parts = name.split("/")
  if parts.len() < 2 or parts[0] in [".", ".."] or parts[1] in [".", ".."] or
    !rx"\A[A-Za-z0-9_.-]+\z".matches(parts[0]) or !rx"\A[A-Za-z0-9_.-]+\z".matches(parts[1]) {
    return Err(ReferenceError.InvalidRepository(name))
  }
  for part in parts[2..] {
    if part in ["", ".", ".."] { return Err(ReferenceError.InvalidPath(name)) }
  }
  if !valid_ref(ref) { return Err(ReferenceError.InvalidRef(ref)) }
  Ok(Ref(repository: parts[..2].join(separator: "/"), ref: ref))
}

pure describe_error(problem: ReferenceError) -> Str {
  match problem {
    ReferenceError.InvalidAction {spec} => f"invalid remote action: {model.repr(spec)}"
    ReferenceError.InvalidRepository {name} => f"invalid GitHub action name: {model.repr(name)}"
    ReferenceError.InvalidPath {name} => f"invalid GitHub action path: {model.repr(name)}"
    ReferenceError.InvalidRef {ref} => f"invalid Git ref: {model.repr(ref)}"
  }
}

pure legacy_position(problem: ReferenceError) -> Int? {
  let input = match problem {
    ReferenceError.InvalidAction {spec} => spec
    ReferenceError.InvalidRepository {name} | ReferenceError.InvalidPath {name} => name
    ReferenceError.InvalidRef {ref} => ref
  }
  let embedded = rx":([0-9]+):".captures(input)
  if !embedded.is_empty() {
    if let Ok(line) = embedded[1].parse_int() { return line }
  }
  null
}

## Return the repository name of a remote action step.
export pure step_repository(doc: model.Document, step: YamlNode) -> Str {
  let reference = model.get(doc, step, "uses").text.trim()
  if r"""${{""" in reference { return "" }
  if let Ok(parsed) = parse(reference) {
    if let action = parsed { return action.repository }
  }
  ""
}

pure node_uses(doc: model.Document, lock_active: Bool) -> List[Use] {
  let steps = if lock_active {
    [step for job in model.jobs(doc) for step in model.step_mappings(doc, job.value)]
  } else { [] }
  let action_keys = [entry.key for step in steps for entry in model.pairs(doc, step) if entry.key.text == "uses"]
  var pending = [Visit(index: 0, flow: false, scoped: false)]
  var visited: List[Int] = []
  var found: List[Use] = []
  while !pending.is_empty() {
    let at = pending[-1]
    pending = pending[..-1]
    let node = doc[at.index]
    if at.index in visited or node.kind == "scalar" { continue }
    visited = visited.push(at.index)
    let flow = at.flow or node.style == "flow"
    for pair in node.entries {
      let key = doc[pair.key]
      if key.kind == "scalar" and key.text == "uses" {
        found = found.push(Use(index: key.line - 1, key: key, value: doc[pair.value],
          flow: flow, scoped: at.scoped, lockable: key in action_keys))
      }
    }
    let children = [Visit(index: pair.value, flow: flow, scoped: at.scoped or doc[pair.key].text in NON_ACTION) for pair in node.entries] +
      [Visit(index: index, flow: flow, scoped: at.scoped) for index in node.items]
    for index in range(children.len()) {
      pending = pending.push(children[children.len() - index - 1])
    }
  }
  found
}

pure invalid_model(entries: List[Use], detail: Str) -> List[rules.Diagnostic] {
  var findings: List[rules.Diagnostic] = []
  for entry in entries {
    if entry.flow or entry.scoped { continue }
    let value = entry.value
    var reason = ""
    if value.style == "flow" {
      reason = "unsupported inline uses syntax"
    } else if value.style in ["literal", "folded"] {
      reason = "unsupported block-scalar uses value"
    } else if value.kind != "scalar" {
      reason = "unsupported uses value"
    } else if let Err(problem) = parse(value.text) {
      reason = describe_error(problem)
    }
    if reason != "" { findings = findings.push(rules.report(entry.key, .InvalidUses, reason)) }
  }
  if findings.is_empty() { return [rules.report(model.START, .InvalidUses, detail)] }
  findings
}

pure invalid_line(location: Str, line: Int, detail: Str) -> List[rules.Diagnostic] {
  [rules.report({line: line, column: 1}, .InvalidUses, f"{location}:{line}: {detail}")]
}

## Report malformed or mutable remote references in source order.
export pure findings(docs: List[model.Document], source: Str, location: Str, locked: List[Str]) -> List[rules.Diagnostic] {
  var entries: List[Use] = []
  for doc in docs { entries = entries + node_uses(doc, !locked.is_empty()) }
  let ordered = entries |> sort-by {
    {first_index: .index, second_flow: .flow, third_scope: .scoped}
  }
  let lines = source.split("\n")
  var findings: List[rules.Diagnostic] = []
  for entry in ordered {
    let line = entry.index + 1
    if entry.flow { return invalid_line(location, line, "unsupported inline uses syntax") }
    if entry.scoped { continue }
    var text = lines[entry.index]
    if text.ends_with("\r") and entry.index < lines.len() - 1 { text = text[..-1] }
    if entry.index == 0 and text.starts_with("\u{feff}") { text = text[1..] }
    let invocation = USES_LINE.captures(text)
    if invocation.is_empty() { continue }
    let value = USES_VALUE.captures(invocation[2])
    if value.is_empty() { return invalid_line(location, line, "unsupported uses value") }
    let spec = [part for part in value[1..] if part != ""][0]
    match parse(spec) {
      Err(problem) => {
        let detail = describe_error(problem)
        if let tagged_line = legacy_position(problem) {
          return [rules.report({line: tagged_line, column: 1}, .InvalidUses, detail)]
        }
        return invalid_model(entries, detail)
      }
      Ok(result) => {
        if let reference = result {
          let pin = f"{reference.repository.lower()}@{reference.ref}"
          if !SHA.matches(reference.ref) and !(entry.lockable and pin in locked) {
            let prefix = invocation[1]
            let quote = if text[prefix.count_chars()..prefix.count_chars() + 1] in ["'", "\""] { 1 } else { 0 }
            let at = {line: line, column: prefix.count_chars() + quote + 1}
            findings = findings.push(rules.report(at, .UnpinnedUses,
              f"{reference.repository}@{reference.ref} is not pinned to an immutable commit SHA"))
          }
        }
      }
    }
  }
  findings
}
