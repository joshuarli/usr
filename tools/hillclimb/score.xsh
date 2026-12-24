##! Compare two complete, independently produced reference-campaign ledgers.

enum Outcome { Native, Unsupported, Incorrect, Blocked, Delegated, Untested, Excluded, ReferenceFailure }
type Case = {profile: Str, id: Str, reference: Str, expected: Str, observed: Str, artifact: Str, outcome: Str, reason: Str, applicable: Bool}
type Report = {version: Int, evaluator: Str, corpus: Str, subject: Str, cases: List[Case]}
type Evidence = {row: Case, outcome: Outcome}

const DIGEST = rx"^[0-9a-f]{64}$"
const REVISION = rx"^[0-9a-f]{40}$"
const NAME = rx"^[a-zA-Z0-9._/-]+$"

proc outcome(value: Str) -> Result[Outcome] {
  match value {
    "native" => Ok(Native)
    "unsupported" => Ok(Unsupported)
    "incorrect" => Ok(Incorrect)
    "blocked" => Ok(Blocked)
    "delegated" => Ok(Delegated)
    "untested" => Ok(Untested)
    "excluded" => Ok(Excluded)
    "reference_failure" => Ok(ReferenceFailure)
    else => fail f"invalid outcome: {value}"
  }
}

proc index(report: Report, revision: Str) -> Result[Map[Evidence]] {
  fail "unknown score version" unless report.version == 1
  fail "subject mismatch" unless REVISION.matches(revision) and report.subject == revision
  fail "invalid campaign identity" unless DIGEST.matches(report.evaluator) and DIGEST.matches(report.corpus)
  var rows: Map[Evidence] = {}
  for row in report.cases {
    fail "invalid case identity" unless NAME.matches(row.profile) and NAME.matches(row.id)
    let key = f"{row.profile}:{row.id}"
    fail f"duplicate case {key}" when key in rows
    let status = outcome(row.outcome)?
    fail f"inconsistent applicability {key}" unless row.applicable == (status != Excluded)
    fail f"invalid reference {key}" unless DIGEST.matches(row.reference) and !row.expected.trim().is_empty()
    if status == Native {
      fail f"unmatched native evidence {key}" unless row.expected == row.observed and row.reference == row.artifact
    } else {
      fail f"missing reason {key}" when row.reason.trim().is_empty()
      fail f"invalid artifact {key}" unless row.artifact.is_empty() or DIGEST.matches(row.artifact)
    }
    rows[key] = Evidence(row:, outcome: status)
  }
  Ok(rows)
}

## Exact newly passing and outstanding profile-qualified IDs in deterministic order.
export type Delta = {required: Int, native: Int, gained: List[Str], remaining: List[Str]}

## Reject any epoch change or lost native case before reporting coverage.
export proc compare(accepted: Path, base: Str, candidate: Path, head: Str) -> Result[Delta, Error] {
  let before = json.read(accepted)?.require(Report)?
  let after = json.read(candidate)?.require(Report)?
  let old = index(before, base)?
  let new = index(after, head)?
  fail "changed evaluator or corpus" unless before.evaluator == after.evaluator and before.corpus == after.corpus
  fail "case count changed" unless old.len() == new.len()
  var gained = []
  var remaining = []
  var required = 0
  for {key, value} in old {
    guard let next = new.get(key) else { fail f"missing case {key}" }
    let a = value.row
    let b = next.row
    fail f"changed case {key}" unless a.reference == b.reference and a.expected == b.expected and a.applicable == b.applicable
    if !a.applicable {
      fail f"changed exclusion {key}" unless a.reason == b.reason
      continue
    }
    required += 1
    if next.outcome == Native {
      if value.outcome != Native { gained += [key] }
    } else {
      fail f"native regression {key}" when value.outcome == Native
      remaining += [key]
    }
  }
  fail "no applicable cases" when required == 0
  Ok(Delta(required:, native: required - remaining.len(), gained:, remaining:))
}

## Applicable case ownership and outstanding evidence grouped by reason.
export type Inventory = {ids: List[Str], incorrect: List[Str], blockers: Map[Int]}

## Validate the ledger before deriving scheduling inputs.
export proc inventory(file: Path, revision: Str) -> Result[Inventory, Error] {
  let rows = index(json.read(file)?.require()?, revision)?
  var ids = []
  var incorrect = []
  var blockers: Map[Int] = {}
  for {key, value} in rows {
    continue if value.outcome == Excluded
    ids += [key]
    if value.outcome == Incorrect { incorrect += [key] }
    if value.outcome != Native {
      let reason = value.row.reason
      blockers[reason] = (blockers.get(reason) ?? 0) + 1
    }
  }
  Ok(Inventory(ids:, incorrect:, blockers:))
}
