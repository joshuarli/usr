##! Validate the frozen XFX/XD retirement corpus and its consumer inventory document.
##!
##! Usage: inventory.xsh ROOT [CORPUS] [DOC]
##! Corpus and doc paths are relative to ROOT unless absolute.

error InventoryError = Invalid(message: Str)

enum Slice: Str { A0 = "A0", A1 = "A1", A2 = "A2", A3 = "A3", A4 = "A4" }

type Consumer = {id: Str, capability: Str, incumbent: Str, replacement: Str, required: Bool, check: Str, acceptance: Str}
type Gate = {id: Str, name: Str, required: Bool, acceptance: Str}
type Corpus = {schema: Int, gates: List[Gate], consumers: List[Consumer]}
type Report = {consumers: Int, gates: Int, citations: Int}

const CONSUMER_COUNT = 119
const GATE_COUNT = 9
const CORPUS_PATH = "docs/xfx-xd-retirement-corpus.json"
const DOC_PATH = "docs/verification/xfx-xd-inventory-2026-12-26.md"

proc resolve(root: Path, given: Str, fallback: Str) -> Path {
  if given == "" { fp"{root}/{fallback}" } else if given.starts_with("/") { Path(given) } else { fp"{root}/{given}" }
}

pure line_count(text: Str) -> Int {
  if text == "" { 0 } else if text.ends_with("\n") { text.split("\n").len() - 1 } else { text.split("\n").len() }
}

proc citation_failures(root: Path, doc_text: Str) -> Result[Int, Error] {
  let range_pattern = match regex.compile("^([A-Za-z0-9_.@/+~-]+):([0-9]+)-([0-9]+)$") {
    Ok(compiled) => compiled
    Err(failure) => { return Err(InventoryError.Invalid(f"cannot compile range pattern: {failure.message}")) }
  }
  let single_pattern = match regex.compile("^([A-Za-z0-9_.@/+~-]+):([0-9]+)$") {
    Ok(compiled) => compiled
    Err(failure) => { return Err(InventoryError.Invalid(f"cannot compile citation pattern: {failure.message}")) }
  }
  let citation_start = match regex.compile("^[A-Za-z0-9_.@/+~-]+:[0-9]") {
    Ok(compiled) => compiled
    Err(failure) => { return Err(InventoryError.Invalid(f"cannot compile citation start pattern: {failure.message}")) }
  }
  let root_resolved = match root.resolve() {
    Ok(value) => value.display()
    Err(failure) => { return Err(InventoryError.Invalid(f"cannot resolve repository root {root.display()}: {failure.message}")) }
  }
  var counts: Map[Int] = {}
  var citations = 0
  var failures: List[Str] = []
  for line in doc_text.split("\n") {
    let pieces = line.split("`")
    if pieces.len() % 2 == 0 {
      failures += [f"unbalanced backticks in line: {line.trim()}"]
      continue
    }
    var index = 1
    while index + 1 < pieces.len() {
      let span = pieces[index].trim()
      var path_text = ""
      var first = 0
      var last = 0
      let ranged = range_pattern.captures(span)
      if ranged.len() == 4 {
        path_text = ranged[1]
        first = ranged[2].parse_int() ?? 0
        last = ranged[3].parse_int() ?? 0
      } else {
        let single = single_pattern.captures(span)
        if single.len() == 3 {
          path_text = single[1]
          first = single[2].parse_int() ?? 0
          last = first
        }
      }
      if path_text == "" {
        if citation_start.matches(span) {
          failures += [f"malformed citation `{span}`"]
        }
        index += 2
        continue
      }
      citations += 1
      var unsafe = path_text.starts_with("/")
      for part in path_text.split("/") {
        if part == "" or part == "." or part == ".." { unsafe = true }
      }
      if unsafe {
        failures += [f"{path_text}:{first}: citation path must be repository-relative without dot segments"]
        index += 2
        continue
      }
      let location = match fp"{root}/{path_text}".resolve() {
        Ok(value) => value
        Err(failure) => {
          failures += [f"{path_text}:{first}: missing cited path ({failure.message})"]
          index += 2
          continue
        }
      }
      if !location.display().starts_with(root_resolved + "/") {
        failures += [f"{path_text}:{first}: citation path resolves outside the repository"]
        index += 2
        continue
      }
      let checked = match fs.stat(location, follow_symlinks: false) {
        Ok(stat) => {
          if stat.kind != "file" {
            failures += [f"{path_text}:{first}: cited path is not a file"]
            -1
          } else {
            match counts.get(path_text) {
              Ok(value) => value
              Err(_) => {
                match location.read_text() {
                  Ok(content) => { let total = line_count(content); counts[path_text] = total; total }
                  Err(failure) => { failures += [f"{path_text}:{first}: cannot read cited path ({failure.message})"]; -1 }
                }
              }
            }
          }
        }
        Err(failure) => { failures += [f"{path_text}:{first}: missing cited path ({failure.message})"]; -1 }
      }
      if checked >= 0 and (first < 1 or last < first or last > checked) {
        failures += [f"{path_text}:{first}: lines {first}-{last} are outside 1..{checked}"]
      }
      index += 2
    }
  }
  if failures.len() > 0 {
    let shown = failures[0..if failures.len() > 20 { 20 } else { failures.len() }]
    return Err(InventoryError.Invalid(f"{failures.len()} invalid citation(s): " + shown.join("; ")))
  }
  Ok(citations)
}

proc check(root: Path, corpus_path: Path, doc_path: Path) -> Result[Report, Error] {
  let corpus_text = match corpus_path.read_text() {
    Ok(text) => text
    Err(failure) => { return Err(InventoryError.Invalid(f"cannot read corpus {corpus_path.display()}: {failure.message}")) }
  }
  let decoded = match json.decode(corpus_text) {
    Ok(value) => value
    Err(failure) => { return Err(InventoryError.Invalid(f"corpus JSON is invalid: {failure.message}")) }
  }
  let corpus = match decoded.require(Corpus) {
    Ok(value) => value
    Err(failure) => { return Err(InventoryError.Invalid(f"corpus JSON does not match schema 1: {failure.message}")) }
  }
  if corpus.schema != 1 or corpus.consumers.len() != CONSUMER_COUNT or corpus.gates.len() != GATE_COUNT {
    return Err(InventoryError.Invalid(f"corpus must have schema 1, {CONSUMER_COUNT} consumers and {GATE_COUNT} gates; got schema {corpus.schema}, {corpus.consumers.len()} consumers, {corpus.gates.len()} gates"))
  }
  var replacements: Map[Str] = {}
  for consumer in corpus.consumers {
    if consumer.id in replacements { return Err(InventoryError.Invalid(f"duplicate corpus consumer id {consumer.id}")) }
    if consumer.id == "" or consumer.capability == "" or consumer.acceptance == "" {
      return Err(InventoryError.Invalid(f"corpus consumer {consumer.id} is missing required text"))
    }
    if !consumer.required {
      return Err(InventoryError.Invalid(f"corpus consumer {consumer.id} is not required"))
    }
    replacements[consumer.id] = consumer.replacement
  }
  var gate_ids: Map[Bool] = {}
  for gate in corpus.gates {
    if gate.id == "" or gate.id in gate_ids { return Err(InventoryError.Invalid(f"duplicate or empty gate id {gate.id}")) }
    if !gate.required { return Err(InventoryError.Invalid(f"corpus gate {gate.id} is not required")) }
    gate_ids[gate.id] = true
  }
  let doc_text = match doc_path.read_text() {
    Ok(text) => text
    Err(failure) => { return Err(InventoryError.Invalid(f"cannot read inventory {doc_path.display()}: {failure.message}")) }
  }
  let row_pattern = match regex.compile("^(FX|PI|CX|CG|OB|XD|SY|BR)-[0-9]{2}$") {
    Ok(compiled) => compiled
    Err(failure) => { return Err(InventoryError.Invalid(f"cannot compile row pattern: {failure.message}")) }
  }
  var seen: Map[Bool] = {}
  var mapped = 0
  var row_failures: List[Str] = []
  for line in doc_text.split("\n") {
    if !line.starts_with("|") { continue }
    let cells = [cell.trim() for cell in line.split("|")]
    if cells.len() < 7 { continue }
    let id = cells[1]
    if !row_pattern.matches(id) { continue }
    if !(id in replacements) {
      row_failures += [f"unknown corpus row id {id}"]
      continue
    }
    if id in seen {
      row_failures += [f"duplicate mapping row for {id}"]
      continue
    }
    seen[id] = true
    mapped += 1
    if cells[2] != replacements[id] {
      row_failures += [f"{id}: replacement {cells[2]} does not match corpus {replacements[id]}"]
    }
    if cells[3].require(Slice) is Err(_) {
      row_failures += [f"{id}: owning slice {cells[3]} is not one of A0-A4"]
    }
    if cells[4] == "" { row_failures += [f"{id}: incumbent evidence is empty"] }
    if cells[5] == "" { row_failures += [f"{id}: notes are empty"] }
  }
  for consumer in corpus.consumers {
    if !(consumer.id in seen) { row_failures += [f"missing corpus row for {consumer.id}"] }
  }
  if row_failures.len() > 0 {
    let shown = row_failures[0..if row_failures.len() > 20 { 20 } else { row_failures.len() }]
    return Err(InventoryError.Invalid(f"{row_failures.len()} mapping failure(s): " + shown.join("; ")))
  }
  let citations = citation_failures(root, doc_text)?
  Ok(Report(consumers: mapped, gates: corpus.gates.len(), citations: citations))
}

if args.len() < 1 or args.len() > 3 {
  eprint "usage: inventory.xsh ROOT [CORPUS] [DOC]"
  exit 2
}
let root = Path(args[0])
let corpus_path = resolve(root, if args.len() >= 2 { args[1] } else { "" }, CORPUS_PATH)
let doc_path = resolve(root, if args.len() >= 3 { args[2] } else { "" }, DOC_PATH)
match check(root, corpus_path, doc_path) {
  Ok(report) => {
    print f"ok: corpus schema 1, {report.consumers} consumers, {report.gates} gates"
    print f"ok: {report.consumers} corpus rows mapped to A0-A4 with matching replacements"
    print f"ok: {report.citations} citations resolve within file bounds"
  }
  Err(failure) => {
    eprint f"inventory: {failure.message}"
    exit 1
  }
}
