##! Produce ordered, source-bound reference findings from repository inventory.

use markdown_links as links
use reference_commands as commands
use reference_paths as paths
use reference_spans as spans

## Repository facts supplied once by the existing audit inventory and site classifier.
export type Context = {
  paths: paths.Inventory,
  commands: commands.Inventory,
  foreign_skill: Bool,
  reader_page: Bool,
  own_origin: Str?,
}

## Immutable candidate set awaiting the caller's checked filesystem lookup.
export type Plan = {rows: List[paths.Candidate], disk_candidates: List[Str]}

const GITHUB = rx"""(?iu)github\.com[/:]([\w.-]+/[\w.-]+?)(?:\.git)?(?=[/#)\s\x60'"]|$)"""
const OTHER_REPO = rx"(?iu)\b(?:that|another|other|upstream|separate|target|consumer|downstream|host)\s+(?:[\w-]+\s+)?(?:repo|repository|checkout)\b"
const CREATES = rx"""(?iu)(?:\b(?:create[sd]?|creating|generate[sd]?|generating|scaffold(?:s|ed)?)\s+(?:(?:a|an|the|new|empty|file|directory|folder|named|called|at|in)\s+){0,3}|\b(?:copy|copies|move|moves|rename|renames)\b[^\x60]*\x60[^\x60]+\x60\s+(?:to|as)\s+)$"""
const CHAR = rx"(?su)."

pure names_foreign(line: Str, own_origin: Str?) -> Bool {
  if OTHER_REPO.matches(line) { return true }
  guard let own = own_origin else { return false }
  for found in GITHUB.find(line) {
    let groups = GITHUB.captures(found.text)
    if groups.len() == 2 and groups[1].lower() != own { return true }
  }
  false
}

pure prefix_at(line: Str, col: Int) -> Str {
  if col == 0 { return "" }
  let chars = CHAR.find(line)
  let prefix = if col >= chars.len() { line.byte_len() } else { chars[col].start }
  line.byte_slice(0, length: prefix)
}

pure demote(row: paths.Candidate, elsewhere: Str?, reader_page: Bool, created: Bool) -> paths.Candidate {
  let found = row.finding
  if found.severity == "note" { return row }
  let reason = if let foreign = elsewhere { foreign } else if reader_page and found.code in ["R001", "R004"] {
    "a docs-site page may describe the reader's project"
  } else if created and found.code == "R001" {
    "the text has the reader create it"
  } else { null }
  guard let explanation = reason else { return row }
  paths.Candidate(finding: links.Finding(file: found.file, line: found.line, col: found.col, code: found.code, severity: "note",
    message: found.message + "; " + explanation, target: found.target), probe: row.probe)
}

pure line_sources(parsed: List[spans.Span], lines: List[Str], context: Context) -> Map[Int, Str] {
  var elsewhere: Map[Int, Str] = {}
  # The fence pass seeds all explicit nearby foreign-repository context first.
  for span in parsed {
    if let note = span.elsewhere {
      elsewhere = elsewhere.set(span.line, note)
    }
  }
  for span in parsed {
    if span.line in elsewhere { continue }
    if span.shell {
      if context.foreign_skill {
        elsewhere = elsewhere.set(span.line, "the skill may run in another repo")
      }
    } else if span.line <= lines.len() and names_foreign(lines[span.line - 1], context.own_origin) {
      elsewhere = elsewhere.set(span.line, "the line names another repo")
    }
  }
  elsewhere
}

## Classify before touching disk; candidates use caller-relative paths and do not escape the checkout.
export proc prepare(file: Str, text: Str, context: Context) -> Plan {
  let parsed = spans.scan(text, file.lower().ends_with(".rst"))
  let lines = spans.lines_of(text)
  let elsewhere = line_sources(parsed, lines, context)
  var created: Map[Str, Bool] = {}
  for span in parsed {
    if !span.shell and span.line <= lines.len() and CREATES.matches(prefix_at(lines[span.line - 1], span.col)) {
      created = created.set(f"{span.line}:{span.col}", true)
    }
  }
  var ordered: List[paths.Candidate] = []
  var disk: Map[Str, Bool] = {}
  for span in parsed {
    guard let lexed = commands.words_for(span) else { continue }
    let invoked = commands.script_targets(lexed, span.shell)
    let before = paths.words(file, span, context.paths, lexed, invoked)
    let middle = [paths.Candidate(finding: row, probe: []) for row in commands.findings_for(file, span, context.foreign_skill, context.commands, lexed)]
    let after = paths.scripts(file, span, context.paths, invoked)
    let context_note: Str? = if let Ok(note) = elsewhere.get(span.line) { note } else { null }
    for row in before + middle + after {
      let classified = demote(row, context_note, context.reader_page, f"{span.line}:{span.col}" in created)
      ordered += [classified]
      for location in classified.probe {
        disk = disk.set(location, true)
      }
    }
  }
  Plan(rows: ordered, disk_candidates: disk.keys())
}

## Drop only candidates with a checked existing location; preserve plan order and all other findings.
## The caller supplies positives from its checked root-aware probe, never arbitrary source text.
export pure finish(plan: Plan, safe_existing: Map[Str, Bool]) -> List[links.Finding] {
  var out = []
  for row in plan.rows {
    if [location for location in row.probe if safe_existing.get(location) ?? false].is_empty() {
      out += [row.finding]
    }
  }
  out
}

