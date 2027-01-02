##! Qualify the frozen XFX/XD retirement corpus against the per-item evidence table.
##! --status counts items and gates, --verify re-runs the checks named by pass and verified
##! rows, --lint gates evidence integrity alone (exit 0 with pending rows, 1 on any evidence
##! error); the three modes are mutually exclusive and exit 2 together.
##! A `verified` row has its replacement capability functionally verified with the evidence bar
##! of a pass row while its production activation awaits the principal's G6/G7 decision.
##!
##! Usage: qualify.xsh ROOT [--status|--verify|--lint] [--evidence PATH] [--corpus PATH]

error QualifyError = Invalid(message: Str)

enum QualifyStatus: Str {
  Pass = "pass",
  Verified = "verified",
  Pending = "pending",
  Fail = "fail",
  Blocked = "blocked",
  OwnerDecision = "owner-decision",
  Deferred = "deferred",
}

type Consumer = {id: Str, capability: Str, incumbent: Str, replacement: Str, required: Bool, check: Str, acceptance: Str}
type Gate = {id: Str, name: Str, required: Bool, acceptance: Str}
type Corpus = {schema: Int, gates: List[Gate], consumers: List[Consumer]}

type Row = {id: Str, raw_status: Str, status: QualifyStatus?, evidence: Str, date: Str, notes: Str, line: Int}
type Entry = {id: Str, raw_status: Str, status: QualifyStatus?, evidence: Str, date: Str, notes: Str, present: Bool}
type Parsed = {rows: List[Row], failures: List[Str]}
type Counts = {passed: Int, verified: Int, pending: Int, failed: Int, blocked: Int, owner_decision: Int, missing: Int, invalid: Int}
type Options = {root: Str, status: Bool, verify: Bool, lint: Bool, evidence: Str, corpus: Str, help: Bool}
type CheckResult = {id: Str, ok: Bool, detail: Str}

const CONSUMER_COUNT = 119
const GATE_COUNT = 9
const CORPUS_PATH = "docs/xfx-xd-retirement-corpus.json"
const EVIDENCE_PATH = "docs/verification/xfx-xd-retirement-2026-12-26.md"
const PLACEHOLDERS = ["", "-", "—", "none", "pending", "n/a", "tbd"]
const GROUPS = ["FX", "PI", "CX", "CG", "OB", "XD", "SY", "BR"]

const USAGE = """usage: qualify.xsh ROOT [--status|--verify|--lint] [--evidence PATH] [--corpus PATH]
       qualify.xsh --help

Qualify every required consumer and gate in the frozen XFX/XD retirement corpus
against the per-item evidence table. ROOT is the repository root; PATH values
are relative to ROOT unless absolute.

  --status        print counts per status and per slice group and the gate table
  --verify        run each check named by a pass or verified row's `check:<id>` reference
                  once through `sh ROOT/sync check --only <id>`; a failing or skipped
                  check fails its pass or verified rows. Evidence errors stop
                  verification before any check runs
  --lint          evidence-integrity gate: exit 0 when every row, citation and
                  check reference is valid and 1 on any evidence error, without
                  requiring every item to pass. The check id is only required
                  to be registered; what backs a pass row is review's job
  --evidence PATH override the evidence table (default docs/verification/xfx-xd-retirement-2026-12-26.md)
  --corpus PATH   override the corpus (default docs/xfx-xd-retirement-corpus.json)
  -h, --help      print this help

A pass row needs a YYYY-MM-DD date, a backticked `path:line` evidence citation
and a backticked `check:<id>` naming a check registered in
tools/checks/check_registry.xsh (via `chk(` or `xsh_check(`); --verify executes
those checks so closure can be re-run, not just read.

A `verified` row separates functional qualification from authorized production
activation: its replacement capability is functionally verified with the same
evidence bar as a pass row (citation, registered check, date) and its notes name
the activation gate G7, while retiring the incumbent path or flipping a default
awaits the principal's G6/G7 decision. Functional qualification counts pass and
verified alike and never waits on that decision; the principal's approval flips
the verified rows to pass. A verified row is a consumer status only, never a
gate. A non-pass row records what remains. --status, --verify and --lint are
mutually exclusive.

Exit status: 0 only when all 119 required items pass and all gates are satisfied
(G6/G7 pass with recorded principal approval, G8 deferred); 3 when every item is
pass or verified and the other gates are satisfied with G6 or G7 owner-decision
(functional qualification complete, activation pending principal decision); 1 for
incomplete, missing, invalid or unverified evidence; 2 for usage errors. With
--lint the exit status is 0 when every row, citation and check reference is valid
and 1 on any evidence error, whatever the pending count."""

proc invalid(message: Str) -> Error {
  QualifyError.Invalid(message)
}

pure status_text(status: QualifyStatus) -> Str {
  match status {
    Pass => "pass"
    Verified => "verified"
    Pending => "pending"
    Fail => "fail"
    Blocked => "blocked"
    OwnerDecision => "owner-decision"
    Deferred => "deferred"
  }
}

proc parse_status(text: Str) -> QualifyStatus? {
  let parsed: QualifyStatus = match text.require(QualifyStatus) {
    Ok(value) => value
    Err(_) => { return null }
  }
  parsed
}

pure is_status(entry: Entry, wanted: QualifyStatus) -> Bool {
  guard let status = entry.status else { return false }
  status == wanted
}

pure status_label(entry: Entry, is_gate: Bool) -> Str {
  if !entry.present { return "missing" }
  guard let status = entry.status else { return "invalid" }
  if !is_gate and status == .Deferred { return "invalid" }
  if is_gate and status == .Verified { return "invalid" }
  status_text(status)
}

proc parse_options(words: List[Str]) -> Result[Options, Error] {
  var root = ""
  var status = false
  var verify = false
  var lint = false
  var evidence = ""
  var corpus = ""
  var help = false
  var index = 0
  while index < words.len() {
    let word = words[index]
    if word == "-h" or word == "--help" {
      help = true
      index += 1
      continue
    }
    if word == "--status" {
      status = true
      index += 1
      continue
    }
    if word == "--verify" {
      verify = true
      index += 1
      continue
    }
    if word == "--lint" {
      lint = true
      index += 1
      continue
    }
    if word == "--evidence" or word == "--corpus" {
      if index + 1 >= words.len() {
        return Err(invalid(f"{word} requires PATH\n{USAGE}"))
      }
      if word == "--evidence" { evidence = words[index + 1] } else { corpus = words[index + 1] }
      index += 2
      continue
    }
    if word.starts_with("-") {
      return Err(invalid(f"unrecognized option {word}\n{USAGE}"))
    }
    if root != "" {
      return Err(invalid(f"expected one ROOT, got {word}\n{USAGE}"))
    }
    root = word
    index += 1
  }
  if help { return Ok(Options(root: root, status: status, verify: verify, lint: lint, evidence: evidence, corpus: corpus, help: true)) }
  if root == "" { return Err(invalid(f"missing ROOT\n{USAGE}")) }
  let modes = (if status { 1 } else { 0 }) + (if verify { 1 } else { 0 }) + (if lint { 1 } else { 0 })
  if modes > 1 { return Err(invalid(f"--status, --verify and --lint are mutually exclusive\n{USAGE}")) }
  Ok(Options(root: root, status: status, verify: verify, lint: lint, evidence: evidence, corpus: corpus, help: false))
}

proc resolve(root: Path, given: Str, fallback: Str) -> Path {
  if given == "" { fp"{root}/{fallback}" } else if given.starts_with("/") { Path(given) } else { fp"{root}/{given}" }
}

pure line_count(text: Str) -> Int {
  if text == "" { 0 } else if text.ends_with("\n") { text.split("\n").len() - 1 } else { text.split("\n").len() }
}

pure placeholder(text: Str) -> Bool {
  text.lower() in PLACEHOLDERS
}

proc valid_date(text: Str) -> Bool {
  let pattern = match regex.compile("^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$") {
    Ok(compiled) => compiled
    Err(_) => { return false }
  }
  pattern.matches(text)
}

proc citation_failures(root: Path, doc_text: Str) -> Result[Int, Error] {
  let range_pattern = match regex.compile("^([A-Za-z0-9_.@/+~-]+):([0-9]+)-([0-9]+)$") {
    Ok(compiled) => compiled
    Err(failure) => { return Err(invalid(f"cannot compile range pattern: {failure.message}")) }
  }
  let single_pattern = match regex.compile("^([A-Za-z0-9_.@/+~-]+):([0-9]+)$") {
    Ok(compiled) => compiled
    Err(failure) => { return Err(invalid(f"cannot compile citation pattern: {failure.message}")) }
  }
  let citation_start = match regex.compile("^[A-Za-z0-9_.@/+~-]+:[0-9]") {
    Ok(compiled) => compiled
    Err(failure) => { return Err(invalid(f"cannot compile citation start pattern: {failure.message}")) }
  }
  let root_resolved = match root.resolve() {
    Ok(value) => value.display()
    Err(failure) => { return Err(invalid(f"cannot resolve repository root {root.display()}: {failure.message}")) }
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
      var invalid_path = path_text.starts_with("/")
      for part in path_text.split("/") {
        if part == "" or part == "." or part == ".." { invalid_path = true }
      }
      if invalid_path {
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
    return Err(invalid(f"{failures.len()} invalid citation(s): " + shown.join("; ")))
  }
  Ok(citations)
}

proc registered_checks(root: Path) -> Result[Map[Bool], Error] {
  let location = root / "tools/checks/check_registry.xsh"
  let text = match location.read_text() {
    Ok(value) => value
    Err(failure) => { return Err(invalid(f"cannot read check registry {location.display()}: {failure.message}")) }
  }
  var ids: Map[Bool] = {}
  for line in text.split("\n") {
    let trimmed = line.trim()
    if trimmed.starts_with("#") { continue }
    for marker in ["xsh_check(\"", "chk(\""] {
      if let at = line.find(marker) {
        let rest = line[at + marker.byte_len()..]
        if let close = rest.find("\"") {
          let id = rest[..close]
          if id != "" { ids[id] = true }
        }
      }
    }
  }
  if ids.is_empty() { return Err(invalid(f"the check registry {location.display()} lists no checks")) }
  Ok(ids)
}

pure check_references(evidence: Str) -> List[Str] {
  var ids: List[Str] = []
  let pieces = evidence.split("`")
  if pieces.len() < 3 { return ids }
  var index = 1
  while index + 1 < pieces.len() {
    let span = pieces[index].trim()
    if span.starts_with("check:") {
      let id = span["check:".byte_len()..span.byte_len()].trim()
      if id != "" { ids = ids.push(id) }
    }
    index += 2
  }
  ids
}

proc load_corpus(path: Path) -> Result[Corpus, Error] {
  let text = match path.read_text() {
    Ok(value) => value
    Err(failure) => { return Err(invalid(f"cannot read corpus {path.display()}: {failure.message}")) }
  }
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(failure) => { return Err(invalid(f"corpus JSON is invalid: {failure.message}")) }
  }
  let corpus = match decoded.require(Corpus) {
    Ok(value) => value
    Err(failure) => { return Err(invalid(f"corpus JSON does not match schema 1: {failure.message}")) }
  }
  if corpus.schema != 1 or corpus.consumers.len() != CONSUMER_COUNT or corpus.gates.len() != GATE_COUNT {
    return Err(invalid(f"corpus must have schema 1, {CONSUMER_COUNT} consumers and {GATE_COUNT} gates; got schema {corpus.schema}, {corpus.consumers.len()} consumers, {corpus.gates.len()} gates"))
  }
  var consumers: Map[Bool] = {}
  for consumer in corpus.consumers {
    if consumer.id == "" or consumer.id in consumers {
      return Err(invalid(f"duplicate or empty corpus consumer id {consumer.id}"))
    }
    if consumer.capability == "" or consumer.acceptance == "" {
      return Err(invalid(f"corpus consumer {consumer.id} is missing required text"))
    }
    if !consumer.required {
      return Err(invalid(f"corpus consumer {consumer.id} is not required"))
    }
    consumers[consumer.id] = true
  }
  var gates: Map[Bool] = {}
  for gate in corpus.gates {
    if gate.id == "" or gate.id in gates {
      return Err(invalid(f"duplicate or empty gate id {gate.id}"))
    }
    if !gate.required {
      return Err(invalid(f"corpus gate {gate.id} is not required"))
    }
    gates[gate.id] = true
  }
  Ok(corpus)
}

proc parse_rows(doc_text: Str) -> Result[Parsed, Error] {
  let consumer_pattern = match regex.compile("^(FX|PI|CX|CG|OB|XD|SY|BR)-[0-9]{2}$") {
    Ok(compiled) => compiled
    Err(failure) => { return Err(invalid(f"cannot compile consumer row pattern: {failure.message}")) }
  }
  let gate_pattern = match regex.compile("^G[0-9]+$") {
    Ok(compiled) => compiled
    Err(failure) => { return Err(invalid(f"cannot compile gate row pattern: {failure.message}")) }
  }
  let separator_pattern = match regex.compile("^:?-+:?$") {
    Ok(compiled) => compiled
    Err(failure) => { return Err(invalid(f"cannot compile separator pattern: {failure.message}")) }
  }
  var rows: List[Row] = []
  var failures: List[Str] = []
  let lines = doc_text.split("\n")
  var number = 0
  for line in lines {
    number += 1
    if !line.starts_with("|") { continue }
    let cells = [cell.trim() for cell in line.split("|")]
    if cells.len() < 2 { continue }
    let id = cells[1]
    if id == "" or id == "ID" or separator_pattern.matches(id) { continue }
    if !consumer_pattern.matches(id) and !gate_pattern.matches(id) {
      failures += [f"{id}: unknown evidence row id at line {number}"]
      continue
    }
    if cells.len() < 7 {
      failures += [f"{id}: malformed evidence row at line {number}; expected ID, Status, Evidence, Date and Notes columns"]
      rows += [Row(id: id, raw_status: "", status: null, evidence: "", date: "", notes: "", line: number)]
      continue
    }
    rows += [Row(id: id, raw_status: cells[2], status: parse_status(cells[2]), evidence: cells[3], date: cells[4], notes: cells[5], line: number)]
  }
  Ok(Parsed(rows: rows, failures: failures))
}

proc evidence_reference(evidence: Str) -> Bool {
  let range_pattern = match regex.compile("^([A-Za-z0-9_.@/+~-]+):([0-9]+)-([0-9]+)$") {
    Ok(compiled) => compiled
    Err(_) => { return false }
  }
  let single_pattern = match regex.compile("^([A-Za-z0-9_.@/+~-]+):([0-9]+)$") {
    Ok(compiled) => compiled
    Err(_) => { return false }
  }
  let pieces = evidence.split("`")
  if pieces.len() < 3 { return false }
  var index = 1
  while index + 1 < pieces.len() {
    let span = pieces[index].trim()
    if range_pattern.matches(span) or single_pattern.matches(span) { return true }
    index += 2
  }
  false
}

proc validate_row(row: Row, is_gate: Bool, known: Map[Bool]) -> List[Str] {
  var failures: List[Str] = []
  guard let status = row.status else {
    return [f"{row.id}: invalid status {row.raw_status}"]
  }
  if !is_gate and status == .Deferred {
    return [f"{row.id}: invalid status {row.raw_status}"]
  }
  if is_gate and status == .Verified {
    return [f"{row.id}: verified is a consumer status, not a gate status"]
  }
  if status == .Pass or status == .Verified {
    let word = if status == .Pass { "pass" } else { "verified" }
    if placeholder(row.evidence) {
      failures += [f"{row.id}: {word} requires evidence"]
    } else {
      if !evidence_reference(row.evidence) {
        failures += [f"{row.id}: {word} evidence requires a backticked path:line reference"]
      }
      let named = check_references(row.evidence)
      if named.is_empty() {
        failures += [f"{row.id}: {word} requires a backticked check:<check-id> reference"]
      }
      for check_id in named {
        if !(check_id in known) {
          failures += [f"{row.id}: unknown check id {check_id}"]
        }
      }
    }
    if !valid_date(row.date) {
      failures += [f"{row.id}: {word} requires a YYYY-MM-DD date"]
    }
    if status == .Verified and !("G7" in row.notes) {
      failures += [f"{row.id}: verified requires the activation gate G7 in its notes"]
    }
    if is_gate and row.id == "G2" {
      if !("live-check" in row.evidence.lower()) {
        failures += ["G2: pass requires a dated live-check record"]
      }
    }
    if is_gate and (row.id == "G6" or row.id == "G7") {
      if !("approval" in row.evidence.lower()) {
        failures += [f"{row.id}: pass requires a recorded approval reference"]
      }
    }
  } else {
    if !placeholder(row.date) and !valid_date(row.date) {
      failures += [f"{row.id}: invalid date {row.date}"]
    }
    if is_gate and row.id == "G8" and status == .Deferred {
      if placeholder(row.evidence) {
        failures += ["G8: deferred requires evidence"]
      }
      if !valid_date(row.date) {
        failures += ["G8: deferred requires a YYYY-MM-DD date"]
      }
    }
  }
  failures
}

pure empty_counts() -> Counts {
  Counts(passed: 0, verified: 0, pending: 0, failed: 0, blocked: 0, owner_decision: 0, missing: 0, invalid: 0)
}

proc count_items(entries: List[Entry]) -> Counts {
  var counts = empty_counts()
  for entry in entries {
    if !entry.present {
      counts.missing += 1
      continue
    }
    guard let status = entry.status else {
      counts.invalid += 1
      continue
    }
    match status {
      Pass => { counts.passed += 1 }
      Verified => { counts.verified += 1 }
      Pending => { counts.pending += 1 }
      Fail => { counts.failed += 1 }
      Blocked => { counts.blocked += 1 }
      OwnerDecision => { counts.owner_decision += 1 }
      Deferred => { counts.invalid += 1 }
    }
  }
  counts
}

pure label_of(entry: Entry, is_gate: Bool) -> Str {
  status_label(entry, is_gate).upper()
}

pure detail_of(entry: Entry) -> Str {
  if is_status(entry, .Pass) and !placeholder(entry.evidence) { return entry.evidence }
  if entry.notes != "" and entry.notes != "-" { return entry.notes }
  if !placeholder(entry.evidence) { return entry.evidence }
  "no evidence recorded"
}

pure missing_entry(id: Str) -> Entry {
  Entry(id: id, raw_status: "", status: null, evidence: "", date: "", notes: "", present: false)
}

proc run_check(root: Path, id: Str) -> Result[CheckResult, Error] {
  let command = process.command_argv("sh", ["sh", f"{root}/sync", "check", "--only", id], cwd: root)
  let ran = match process.capture(command) {
    Ok(value) => value
    Err(failure) => { return Ok(CheckResult(id: id, ok: false, detail: f"could not start: {failure.message}")) }
  }
  if !ran.status.ok { return Ok(CheckResult(id: id, ok: false, detail: f"exit {ran.status.exit_code() ?? 1}")) }
  let output = ran.stdout.utf8() ?? ""
  if f"skipped {id}: " in output { return Ok(CheckResult(id: id, ok: false, detail: "skipped on this host")) }
  Ok(CheckResult(id: id, ok: true, detail: "pass"))
}

proc check(root: Path, corpus_path: Path, evidence_path: Path, status_mode: Bool, verify_mode: Bool, lint_mode: Bool) -> Result[Int, Error] {
  let corpus = load_corpus(corpus_path)?
  let doc_text = match evidence_path.read_text() {
    Ok(value) => value
    Err(failure) => { return Err(invalid(f"cannot read evidence {evidence_path.display()}: {failure.message}")) }
  }
  let parsed = parse_rows(doc_text)?
  var failures: List[Str] = parsed.failures
  var rows: Map[Row] = {}
  var seen: Map[Bool] = {}
  for row in parsed.rows {
    if row.id in seen {
      failures += [f"duplicate evidence row for {row.id}"]
      continue
    }
    seen[row.id] = true
    rows[row.id] = row
  }
  var consumer_ids: Map[Bool] = {}
  for consumer in corpus.consumers { consumer_ids[consumer.id] = true }
  var gate_ids: Map[Bool] = {}
  for gate in corpus.gates { gate_ids[gate.id] = true }
  for row in parsed.rows {
    if row.id in consumer_ids or row.id in gate_ids { continue }
    if row.id.starts_with("G") {
      failures += [f"unknown gate id {row.id}"]
    } else {
      failures += [f"unknown corpus row id {row.id}"]
    }
  }
  let known = registered_checks(root)?
  var citations = 0
  match citation_failures(root, doc_text) {
    Ok(value) => { citations = value }
    Err(failure) => { failures += [failure.message] }
  }

  var items: List[Entry] = []
  for consumer in corpus.consumers {
    let entry = match rows.get(consumer.id) {
      Ok(row) => {
        for message in validate_row(row, false, known) { failures += [message] }
        Entry(id: row.id, raw_status: row.raw_status, status: row.status, evidence: row.evidence, date: row.date, notes: row.notes, present: true)
      }
      Err(_) => {
        failures += [f"missing evidence row for {consumer.id}"]
        missing_entry(consumer.id)
      }
    }
    items += [entry]
  }
  let counts = count_items(items)
  let qualified = counts.passed + counts.verified
  let open_count = items.len() - qualified

  var gates: List[Entry] = []
  for gate in corpus.gates {
    let entry = match rows.get(gate.id) {
      Ok(row) => {
        for message in validate_row(row, true, known) { failures += [message] }
        Entry(id: row.id, raw_status: row.raw_status, status: row.status, evidence: row.evidence, date: row.date, notes: row.notes, present: true)
      }
      Err(_) => {
        failures += [f"missing gate row for {gate.id}"]
        missing_entry(gate.id)
      }
    }
    gates += [entry]
  }
  var gate_map: Map[Entry] = {}
  var gate_index = 0
  for gate in corpus.gates {
    gate_map[gate.id] = gates[gate_index]
    gate_index += 1
  }

  var verify_results: List[CheckResult] = []
  if verify_mode and failures.len() == 0 {
    var ordered: List[Str] = []
    var seen_checks: Map[Bool] = {}
    for entry in items + gates {
      if !(is_status(entry, .Pass) or is_status(entry, .Verified)) { continue }
      for check_id in check_references(entry.evidence) {
        if check_id in known and !(check_id in seen_checks) {
          seen_checks[check_id] = true
          ordered = ordered.push(check_id)
        }
      }
    }
    for check_id in ordered {
      let result = run_check(root, check_id)?
      verify_results = verify_results.push(result)
      if !result.ok {
        for entry in items + gates {
          if (is_status(entry, .Pass) or is_status(entry, .Verified)) and check_id in check_references(entry.evidence) {
            failures += [f"{entry.id}: check {check_id} failed ({result.detail})"]
          }
        }
      }
    }
  }

  var principal_pending: List[Str] = []
  var gate_unmet: List[Str] = []
  for gate in corpus.gates {
    let entry = gate_map.get(gate.id) ?? missing_entry(gate.id)
    if gate.id == "G6" or gate.id == "G7" {
      if !is_status(entry, .Pass) {
        principal_pending += [f"{gate.id} {gate.name}"]
        if !is_status(entry, .OwnerDecision) {
          gate_unmet += [f"{gate.id} {gate.name} must be pass or owner-decision, got {status_label(entry, true)}"]
        }
      }
    } else if gate.id == "G8" {
      if !is_status(entry, .Deferred) {
        gate_unmet += [f"G8 {gate.name} must be deferred, got {status_label(entry, true)}"]
      }
    } else if !is_status(entry, .Pass) {
      gate_unmet += [f"{gate.id} {gate.name} ({status_label(entry, true)})"]
    }
  }
  if counts.verified > 0 and is_status(gate_map.get("G7") ?? missing_entry("G7"), .Pass) {
    failures += [f"{counts.verified} verified rows remain after G7 pass; flip them to pass"]
  }

  var code = 1
  if lint_mode {
    code = if failures.len() == 0 { 0 } else { 1 }
  } else if failures.len() > 0 {
    code = 1
  } else if open_count > 0 or gate_unmet.len() > 0 {
    code = 1
  } else if principal_pending.len() > 0 {
    code = 3
  } else {
    code = 0
  }

  var out_lines: List[Str] = []
  if !status_mode {
    for entry in items {
      let label = label_of(entry, false)
      out_lines += [f"{label} {entry.id} — {detail_of(entry)}"]
    }
  } else {
    out_lines += [f"counts by status: pass={counts.passed} verified={counts.verified} pending={counts.pending} fail={counts.failed} blocked={counts.blocked} owner-decision={counts.owner_decision} missing={counts.missing} invalid={counts.invalid}"]
    for group in GROUPS {
      let group_items = [entry for entry in items if entry.id.starts_with(group + "-")]
      let gc = count_items(group_items)
      out_lines += [f"group {group}: {group_items.len()} total, {gc.passed} pass, {gc.verified} verified, {gc.pending} pending, {gc.failed} fail, {gc.blocked} blocked, {gc.owner_decision} owner-decision, {gc.missing} missing, {gc.invalid} invalid"]
    }
  }
  out_lines += [f"items: {counts.passed} pass, {counts.verified} verified, {counts.pending} pending, {counts.failed} fail, {counts.blocked} blocked, {counts.owner_decision} owner-decision, {counts.missing} missing, {counts.invalid} invalid"]
  out_lines += [f"functional: {qualified} of {items.len()} required items verified by pass or verified rows; open: {open_count}"]
  if counts.verified > 0 {
    let verified_ids = [entry.id for entry in items if is_status(entry, .Verified)]
    out_lines += [f"activation: {counts.verified} verified rows await the principal's G6/G7 decision ({verified_ids.join(separator: ", ")})"]
  }
  out_lines += [f"pending: {open_count} of {items.len()} required items not pass or verified"]
  for result in verify_results {
    out_lines += [f"verify {result.id}: {result.detail}"]
  }
  var gate_parts: List[Str] = []
  var gate_table: List[Str] = []
  for gate in corpus.gates {
    let entry = gate_map.get(gate.id) ?? missing_entry(gate.id)
    let label = status_label(entry, true)
    gate_parts += [f"{gate.id} {label}"]
    let evidence = if entry.evidence == "" { "-" } else { entry.evidence }
    let date = if entry.date == "" { "-" } else { entry.date }
    let notes = if entry.notes == "" { "-" } else { entry.notes }
    gate_table += [f"  {gate.id} {gate.name}: {label} | evidence: {evidence} | date: {date} | notes: {notes}"]
  }
  out_lines += ["gates: " + gate_parts.join(separator: ", ")]
  if status_mode {
    out_lines += ["gate table:"]
    out_lines += gate_table
  }
  if gate_unmet.len() > 0 {
    out_lines += ["gates not satisfied: " + gate_unmet.join(separator: "; ")]
  }
  if principal_pending.len() > 0 {
    out_lines += ["pending principal decision: " + principal_pending.join(separator: ", ")]
  }
  if code == 0 and lint_mode and failures.len() == 0 {
    out_lines += [f"ok: evidence valid ({counts.passed} pass, {counts.verified} verified of {items.len()} items, {citations} citations valid)"]
  } else if code == 0 {
    out_lines += [f"ok: {items.len()} required items pass and gates G1-G9 satisfied ({citations} citations valid)"]
  }
  io.write_stdout(out_lines.join(separator: "\n") + "\n")?
  if failures.len() > 0 {
    let shown = failures[0..if failures.len() > 20 { 20 } else { failures.len() }]
    let detail = shown.join(separator: "; ")
    eprint f"qualify: {failures.len()} evidence error(s): {detail}"
  }
  Ok(code)
}

proc run_cli(words: List[Str]) -> Result[Int, Error] {
  let options = match parse_options(words) {
    Ok(value) => value
    Err(failure) => {
      eprint f"qualify: {failure.message}"
      return Ok(2)
    }
  }
  if options.help {
    io.write_stdout(USAGE + "\n")?
    return Ok(0)
  }
  let given = Path(options.root)
  let root = match given.resolve() {
    Ok(value) => value
    Err(_) => given
  }
  let corpus_path = resolve(root, options.corpus, CORPUS_PATH)
  let evidence_path = resolve(root, options.evidence, EVIDENCE_PATH)
  check(root, corpus_path, evidence_path, options.status, options.verify, options.lint)
}

match run_cli(args) {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"qualify: {failure.message}"
    exit 1
  }
}
