##! Read declared work records and project readiness from local inputs.

error WorkError = Usage | Invalid | Unavailable | Cycle

type Ref = {repo: Str, id: Str}

enum State: Str { Open = "open", Closed = "closed" }
enum Resolution: Str { Accepted = "accepted", Cancelled = "cancelled", Done = "done" }

type SourcePin = {repo: Str, revision: Str}

type Project = {kind: Str, version: Int, repo: Str, revision: Str, capabilities: List[Str]}

type Campaign = {
  kind: Str,
  version: Int,
  id: Str,
  objective: Str,
  disposition: Str,
  scope: List[Str],
  required_tickets: List[Ref],
  gate_ids: List[Str],
}

type Gate = {kind: Str, version: Int, id: Str, scope: List[Str], targets: List[Str], tool: Str}

type Acceptance = {source_revision: Str, input_digest: Str, evidence_ids: List[Str]}

type Ticket = {
  kind: Str,
  version: Int,
  ref: Ref,
  campaign: Str?,
  title: Str,
  priority: Str?,
  state: State,
  resolution: Resolution?,
  scope: List[Str],
  gate_ids: List[Str],
  depends_on: List[Ref],
  capabilities: List[Str],
  acceptance: Acceptance?,
}

type Evidence = {
  kind: Str,
  version: Int,
  id: Str,
  ticket: Ref,
  gate: Str,
  source_revision: Str,
  input_digest: Str,
  scope: List[Str],
  target: Str,
  tool: Str,
  result: Str,
  reference: Str,
}

type Completion = {revision: Str, verified: Str}

type Details = {
  problem: Str?,
  recommendation: Str?,
  done_when: List[Str],
  completion: Completion?,
}

type Records = {
  project: Project,
  campaigns: Map[Campaign],
  gates: Map[Gate],
  tickets: Map[Ticket],
  evidence: Map[Evidence],
  decision_ids: Map[List[Str]],
  details: Map[Details],
}

type Reason = {code: Str, ref: Ref}

type Readiness = {status: Str, reasons: List[Reason]}

type Row = {
  ref: Ref,
  campaign: Str?,
  title: Str,
  priority: Str?,
  state: State,
  scope: List[Str],
  gate_ids: List[Str],
  depends_on: List[Ref],
  readiness: Readiness,
}

type Snapshot = {schema: Str, repo: Str, revision: Str, tickets: List[Row]}

type Evaluation = {row: Row, accepted: Bool}

type Prerequisite = {ref: Ref, ticket: Row?, accepted: Bool?}

enum DecisionKind: Str { Decision = "decision", OwnerAction = "action", StandingHold = "hold" }
enum DecisionEvidenceStatus: Str { Ready = "ready", Pending = "pending", Stale = "stale", Unavailable = "unavailable" }
enum DecisionStatus: Str { Answerable = "answerable-now", Waiting = "waiting-on-evidence", Hold = "standing-hold", Action = "owner-action", Resolved = "resolved" }
type DecisionOption = {id: Str, label: Str}
type DecisionEvidence = {ref: Str, revision: Str, status: DecisionEvidenceStatus}
type Answer = {
  option: Str,
  text: Str,
  at: Str,
  revision: Str,
  fingerprint: Str,
  previous: Str,
  signature: Str,
}
type Authority = {
  version: Int,
  schema: Str,
  key: Str,
  public_key: Str,
  fingerprint: Str,
  provenance: Str,
}
type DecisionRecord = {
  version: Int,
  id: Str,
  repo: Str,
  question: Str,
  kind: DecisionKind,
  options: List[DecisionOption],
  reason: Str,
  risk: Str,
  recommendation: Str?,
  blocked: List[Ref],
  evidence: List[DecisionEvidence],
  prerequisites: List[Str],
  answers: List[Answer],
  fulfillment: List[DecisionEvidence],
}

type DecisionRow = {
  version: Int, id: Str, repo: Str, question: Str, kind: DecisionKind,
  options: List[DecisionOption], reason: Str, risk: Str, recommendation: Str?,
  blocked: List[Ref], evidence: List[DecisionEvidence], prerequisites: List[Str],
  answers: List[Answer], fulfillment: List[DecisionEvidence], fingerprint: Str, status: DecisionStatus,
}
type DecisionReason = {code: Str, ref: Ref, decision_id: Str?, fingerprint: Str?}
type DecisionReadiness = {status: Str, reasons: List[DecisionReason]}
type DecisionTicketRow = {
  ref: Ref, campaign: Str?, title: Str, priority: Str?, state: State, scope: List[Str],
  gate_ids: List[Str], depends_on: List[Ref], readiness: DecisionReadiness,
}

const USAGE = """
  usage: WORK_XSH=/absolute/verified/xsh tools/work/work (validate|snapshot) DIR [DEP-DIR...]
         WORK_XSH=/absolute/verified/xsh tools/work/work (snapshot-v2|ready) [--source REPO REVISION] DIR [DEP-DIR...]
         WORK_XSH=/absolute/verified/xsh tools/work/work show ID [--source REPO REVISION] DIR [DEP-DIR...]
         WORK_XSH=/absolute/verified/xsh tools/work/work decisions DIR --source REPO REVISION [--authority FILE]
         WORK_XSH=/absolute/verified/xsh tools/work/work decision answer DIR ID OPTION --source REPO REVISION [--authority FILE]
         WORK_XSH=/absolute/verified/xsh tools/work/work snapshot-v2 --source REPO REVISION DIR [DEP-DIR...] --decisions DIR [--authority FILE]
         WORK_XSH=/absolute/verified/xsh tools/work/work answer sign DIR ID OPTION --source REPO REVISION --text TEXT --at RFC3339 --key FILE [--previous HEX] [--authority FILE]
  """

pure reference_key(ref: Ref) -> Str {
  f"{ref.repo.lower()}:{ref.id}"
}

proc matches(value: Str, pattern: Str) -> Bool {
  if let Ok(compiled) = regex.compile(pattern) {
    compiled.matches(value)
  } else {
    false
  }
}

proc is_repo(value: Str) -> Bool {
  matches(value, "^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")
    and [part for part in value.split("/") if part in [".", ".."]].is_empty()
}

proc is_ticket(value: Str) -> Bool {
  matches(value, "^[A-Z]{3,4}-[1-9][0-9]*$")
}

proc valid_refs(refs: List[Ref]) -> Bool {
  unique([reference_key(ref) for ref in refs])
    and [ref for ref in refs if ! is_repo(ref.repo) or ! is_ticket(ref.id)].is_empty()
}

proc is_name(value: Str) -> Bool {
  matches(value, "^[a-z0-9][a-z0-9._-]*$")
}

proc is_text(value: Str) -> Bool {
  value.trim() != "" and ! matches(value, "[\\x00-\\x1f\\x7f]")
}

proc is_revision(value: Str) -> Bool {
  matches(value, "^[0-9a-f]{40}$")
}

proc is_digest(value: Str) -> Bool {
  matches(value, "^[0-9a-f]{64}$")
}

proc is_hex(value: Str) -> Bool {
  matches(value, "^([0-9a-f]{2})+$")
}

proc is_rfc3339(value: Str) -> Bool {
  matches(value, "^[0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\\.[0-9]{1,9})?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])$")
}

proc hex_bytes(value: Str) -> Result[Bytes, Error] {
  return Err(WorkError.Invalid("invalid hexadecimal encoding")) unless is_hex(value)
  let items = collect {
    for index in range(value.byte_len() / 2) {
      let high = value.byte_at(index * 2) ?? 48
      let low = value.byte_at(index * 2 + 1) ?? 48
      let high_value = if high >= 97 { high - 87 } else { high - 48 }
      let low_value = if low >= 97 { low - 87 } else { low - 48 }
      yield high_value * 16 + low_value
    }
  }
  bytes.from_ints(items)
}

proc read_authority(path: Path) -> Result[Authority, Error] {
  let kind = path.kind(follow_symlinks: false)?
  return Err(WorkError.Invalid("authority record must be a regular JSON file")) unless kind == "file"
  let contents = path.read_bytes()?
  return Err(WorkError.Invalid("authority record exceeds 64 KiB")) when contents.len() > 65536
  let authority = decode_record(contents)?.require_exact(Authority)?
  if authority.version != 1 or authority.schema != "work-authority/1" or authority.key != "p256"
    or ! matches(authority.public_key, "^04[0-9a-f]{128}$")
    or ! is_digest(authority.fingerprint) or ! is_text(authority.provenance) {
    return Err(WorkError.Invalid("invalid authority record"))
  }
  let fields: Map[Str, Any] = {
    version: authority.version,
    schema: authority.schema,
    key: authority.key,
    public_key: authority.public_key,
    provenance: authority.provenance,
  }
  let expected = hash.sha256(bytes.from_text(json.encode(fields)?)).hex()
  return Err(WorkError.Invalid("authority record fingerprint mismatch")) unless authority.fingerprint == expected
  Ok(authority)
}

pure answer_payload(repo: Str, id: Str, answer: Answer) -> Str {
  f"work-answer/1\n{repo}\n{id}\n{answer.revision}\n{answer.fingerprint}\n{answer.option}\n{answer.text}\n{answer.at}\n{answer.previous}"
}

pure unique(items: List[Str]) -> Bool {
  set.from(items).len() == items.len()
}

proc safe_scope(paths: List[Str]) -> Bool {
  return false when paths.is_empty() or ! unique(paths)
  for location in paths {
    if ! is_text(location) or "\\" in location or ! [part for part in location.split("/") if part in [
      "",
      ".",
      "..",
      ".git",
    ]].is_empty() {
      return false
    }
  }

  true
}

pure within_scope(paths: List[Str], roots: List[Str]) -> Bool {
  for location in paths {
    if [root for root in roots if location == root or location.starts_with(root + "/")].is_empty() { return false }
  }

  true
}

proc names(items: List[Str]) -> Bool {
  unique(items) and [item for item in items if ! is_name(item)].is_empty()
}

proc valid_acceptance(claim: Acceptance) -> Bool {
  is_revision(claim.source_revision) and is_digest(claim.input_digest) and names(claim.evidence_ids)
}

proc read_bytes(root: FsRoot, location: RelPath) -> Result[Bytes, Error] {
  let stat = root.stat(location, follow_symlinks: false)?
  return Err(WorkError.Invalid("expected a regular JSON file")) when stat.kind != "file"
  let read = root.read_result(location, max_bytes: 65536)?
  return Err(WorkError.Invalid("record exceeds 64 KiB")) when read.truncated
  return Err(WorkError.Invalid(f"cannot read complete record ({read.state})")) when read.state != "observed"

  Ok(read.data ?? bytes.from_text(""))
}

pure decode_record(contents: Bytes) -> Result[Any, Error] {
  let raw = json.decode(contents as Str)?
  let fields = raw.require(Map[Any])?
  let version = fields.get("version")?.require(Int)?
  return Err(WorkError.Invalid(f"unsupported record version {version}")) when version != 1
  Ok(raw)
}

proc campaign_record(raw: Any) -> Result[Campaign, Error] {
  let campaign = raw.require_exact(Campaign)?
  if ! is_name(campaign.id) or ! is_text(campaign.objective) or ! safe_scope(campaign.scope)
    or campaign.disposition not in ["active", "paused", "retired"]
    or campaign.required_tickets.is_empty() or ! valid_refs(campaign.required_tickets)
    or ! names(campaign.gate_ids) {
    return Err(WorkError.Invalid("invalid campaign identity, disposition, scope or requirements"))
  }

  Ok(campaign)
}

proc gate_record(raw: Any) -> Result[Gate, Error] {
  let gate = raw.require_exact(Gate)?
  if ! is_name(gate.id) or ! safe_scope(gate.scope) or ! names(gate.targets) or gate.targets.is_empty() or ! is_text(
    gate.tool,
  ) {
    return Err(WorkError.Invalid("invalid gate identity, scope, targets or tool"))
  }

  Ok(gate)
}

proc ticket_record(raw: Any, project: Project) -> Result[Ticket, Error] {
  let ticket = raw.require_exact(Ticket)?
  if ticket.ref.repo != project.repo or ! is_ticket(ticket.ref.id) or ! is_name(ticket.campaign ?? "") or ! is_text(
    ticket.title,
  )
    or (ticket.priority ?? "") not in ["P0", "P1", "P2", "P3", "P4"] or ! safe_scope(ticket.scope) or ! names(ticket.gate_ids)
    or ! names(ticket.capabilities) or ! valid_refs(ticket.depends_on) {
    return Err(WorkError.Invalid("invalid ticket identity, priority, scope, requirements or references"))
  }

  if ticket.state == .Open and ticket.resolution == null and ticket.acceptance == null { return Ok(ticket) }
  if ticket.state == .Closed {
    return Ok(ticket) when ticket.resolution == .Cancelled and ticket.acceptance == null
    if ticket.resolution == .Accepted {
      if let claim = ticket.acceptance {
        return Ok(ticket) when valid_acceptance(claim)
      }
    }
  }

  Err(WorkError.Invalid("invalid ticket state, resolution or acceptance"))
}

proc evidence_record(raw: Any, project: Project) -> Result[Evidence, Error] {
  let receipt = raw.require_exact(Evidence)?
  if ! is_name(receipt.id) or receipt.ticket.repo != project.repo or ! is_ticket(receipt.ticket.id)
    or ! is_name(receipt.gate) or ! is_revision(receipt.source_revision) or ! is_digest(receipt.input_digest)
    or ! safe_scope(receipt.scope) or ! is_name(receipt.target) or ! is_text(receipt.tool) or ! is_text(
      receipt.reference,
    )
    or receipt.result not in ["pass", "fail", "skipped", "incomplete"] {
    return Err(WorkError.Invalid("invalid evidence identity, result or reference"))
  }

  Ok(receipt)
}

proc add_record(root: FsRoot, location: RelPath, records: Records, compact: Bool) -> Result[Records, Error] {
  let contents = read_bytes(root, location)?
  let raw = if compact { json.decode(contents as Str)? } else { decode_record(contents)? }
  let fields = raw.require(Map[Any])?
  let kind = fields.get("kind")?.require(Str)?
  let version = fields.get("version")?.require(Int)?
  if version != 1 and ! (compact and version == 2 and kind == "ticket") {
    return Err(WorkError.Invalid(f"unsupported record version {version}"))
  }

  var campaigns = records.campaigns
  var gates = records.gates
  var tickets = records.tickets
  var evidence = records.evidence
  var decision_ids = records.decision_ids
  var details = records.details
  match kind {
    "campaign" => {
      let campaign = campaign_record(raw)?
      return Err(WorkError.Invalid(f"duplicate campaign {campaign.id}")) when campaign.id in campaigns
      campaigns = campaigns.set(campaign.id, campaign)
    }
    "gate" => {
      let gate = gate_record(raw)?
      return Err(WorkError.Invalid(f"duplicate gate {gate.id}")) when gate.id in gates
      gates = gates.set(gate.id, gate)
    }
    "ticket" => {
      let ticket = if version == 2 {
        let record = compact_record(fields, records.project.repo)?
        decision_ids = decision_ids.set(reference_key(record.ref), record.decision_ids)
        details = details.set(record.ref.id, record.details)
        if record.resolution == .Accepted {
          return Err(WorkError.Invalid("compact accepted tickets require an independently locked claim"))
        }

        Ticket(
          kind: record.kind,
          version: record.version,
          ref: record.ref,
          campaign: record.campaign,
          title: record.title,
          priority: record.priority,
          state: record.state,
          resolution: record.resolution,
          scope: record.scope ?? [],
          gate_ids: record.gate_ids,
          depends_on: record.depends_on,
          capabilities: record.capabilities,
          acceptance: null,
        )
      } else {
        ticket_record(raw, records.project)?
      }
      return Err(WorkError.Invalid(f"duplicate ticket {ticket.ref.id}")) when ticket.ref.id in tickets
      tickets = tickets.set(ticket.ref.id, ticket)
    }
    "evidence" => {
      let receipt = evidence_record(raw, records.project)?
      return Err(WorkError.Invalid(f"duplicate evidence {receipt.id}")) when receipt.id in evidence
      evidence = evidence.set(receipt.id, receipt)
    }
    else => return Err(WorkError.Invalid(f"unexpected record kind {kind}"))
  }

  Ok(Records(project: records.project, campaigns:, gates:, tickets:, evidence:, decision_ids:, details:))
}

proc load(directory: Path, compact: Bool, source: SourcePin?) -> Result[Records, Error] {
  let root = fs.open_root(directory)?
  let listed = root.children(p".", max_entries: 1024)?
  if ! listed.enumeration_succeeded or listed.state != "complete" {
    return Err(WorkError.Unavailable(f"cannot list complete project ({listed.state})"))
  }

  let project = if let supplied = source {
    if root.stat(p"project.json", follow_symlinks: false) is Err(is NotFound) {
      Project(kind: "project", version: 1, ...supplied, capabilities: [])
    } else {
      let declared = decode_record(read_bytes(root, p"project.json")?)?.require_exact(Project)?
      if declared.repo != supplied.repo or declared.revision != supplied.revision {
        return Err(WorkError.Invalid("source pin disagrees with project declaration"))
      }

      declared
    }
  } else {
    decode_record(read_bytes(root, p"project.json")?)?.require_exact(Project)?
  }
  if project.kind != "project" or ! is_repo(project.repo) or ! is_revision(project.revision) or ! names(
    project.capabilities,
  ) {
    return Err(WorkError.Invalid("invalid project identity, revision or capabilities"))
  }

  var records = Records(project:, campaigns: {}, gates: {}, tickets: {}, evidence: {}, decision_ids: {}, details: {})
  for location in listed.children {
    continue when location.name() == "project.json"
    if ! location.name().ends_with(".json") { return Err(WorkError.Invalid(f"unexpected record entry {location}")) }
    records = add_record(root, location, records, compact) ?? {
      return Err(WorkError.Invalid(f"{location}: {.message}"))
    }
  }

  return Err(WorkError.Invalid("project has no tickets")) when records.tickets.is_empty()
  for campaign in records.campaigns.values() {
    for ref in campaign.required_tickets {
      let owner = if let Ok(ticket) = records.tickets.get(ref.id) { ticket.campaign ?? "" } else { "" }
      if ref.repo.lower() != project.repo.lower() or owner != campaign.id {
        return Err(
          WorkError.Invalid(f"campaign {campaign.id} requires missing or unrelated ticket {reference_key(ref)}"),
        )
      }
    }

    for gate in campaign.gate_ids {
      return Err(WorkError.Invalid(f"campaign {campaign.id} requires missing gate {gate}")) when gate not in records.gates
    }
  }

  Ok(records)
}

pure reason(code: Str, ref: Ref) -> Reason {
  Reason(code, ref)
}

pure gate_evidence(ticket: Ticket, claim: Acceptance, gate: Gate, evidence: List[Evidence]) -> List[Reason] {
  var exact: Map[List[Evidence]] = {}
  var stale = false
  for receipt in evidence {
    guard receipt.gate == gate.id else { continue }
    if receipt.ticket != ticket.ref or receipt.source_revision != claim.source_revision
      or receipt.input_digest != claim.input_digest or set.from(receipt.scope) != set.from(ticket.scope)
      or receipt.target not in gate.targets or receipt.tool != gate.tool {
      stale = true
    } else {
      let receipts = exact.get(receipt.target) ?? []
      exact = exact.set(receipt.target, receipts.push(receipt))
    }
  }

  let issues: List[Reason] = collect {
    yield reason("evidence-stale", ticket.ref) when stale
    for target in gate.targets {
      let receipts = exact.get(target) ?? []
      if receipts.is_empty() {
        yield reason("evidence-missing", ticket.ref) unless stale
      } else if receipts.len() > 1 {
        yield reason("evidence-ambiguous", ticket.ref)
      } else if receipts[0].result != "pass" {
        yield reason("evidence-not-passing", ticket.ref)
      }
    }
  }
  issues
}

pure evaluate(ticket: Ticket, catalogs: Map[Records], done: Map[Evaluation]) -> Result[Evaluation, Error] {
  let records = catalogs.get(ticket.ref.repo.lower())?
  let untriaged = ticket.state == .Open and ticket.scope.is_empty()
  var issues: List[Reason] = []
  var eligibility: List[Reason] = []
  let required_decisions = records.decision_ids.get(reference_key(ticket.ref)) ?? []
  if ! required_decisions.is_empty() { issues += [reason("owner-decision", ticket.ref)] }
  if let id = ticket.campaign {
    if let Ok(current) = records.campaigns.get(id) {
      if ! within_scope(ticket.scope, current.scope) { issues += [reason("campaign-scope", ticket.ref)] }
      if ticket.state == .Open and current.disposition != "active" {
        eligibility += [reason("campaign-" + current.disposition, ticket.ref)]
      }
    } else {
      issues += [reason("campaign-missing", ticket.ref)]
    }
  }

  for dep in ticket.depends_on {
    let result = done.get(reference_key(dep))
    if let Ok(current) = result {
      if ! current.accepted { issues += [reason("dependency-unaccepted", dep)] }
    } else {
      let code = if dep.repo.lower() in catalogs { "dependency-missing" } else { "dependency-unavailable" }
      issues += [reason(code, dep)]
    }
  }

  if ticket.state == .Open {
    for capability in ticket.capabilities {
      if capability not in records.project.capabilities {
        issues += [reason("capability-unavailable", ticket.ref)]
      }
    }
  }

  var evidence: List[Evidence] = []
  if let claim = ticket.acceptance {
    for id in claim.evidence_ids {
      if let Ok(receipt) = records.evidence.get(id) {
        if receipt.gate not in ticket.gate_ids {
          issues += [reason("evidence-stale", ticket.ref)]
        } else {
          evidence += [receipt]
        }
      } else {
        issues += [reason("evidence-missing", ticket.ref)]
      }
    }
  }

  for id in ticket.gate_ids {
    if let Ok(gate) = records.gates.get(id) {
      if ! within_scope(ticket.scope, gate.scope) { issues += [reason("gate-scope", ticket.ref)] }
      if let claim = ticket.acceptance { issues = issues + gate_evidence(ticket, claim, gate, evidence) }
    } else {
      issues += [reason("gate-missing", ticket.ref)]
    }
  }

  if ticket.state == .Closed { eligibility += [reason("ticket-closed", ticket.ref)] }
  let status = if untriaged {
    "not-eligible"
  } else if ! issues.is_empty() {
    "blocked"
  } else if ! eligibility.is_empty() {
    "not-eligible"
  } else {
    "ready"
  }
  var reasons: List[Reason] = []
  for item in issues + eligibility {
    if item not in reasons { reasons += [item] }
  }

  let row = Row(
    ref: ticket.ref,
    campaign: ticket.campaign,
    title: ticket.title,
    priority: ticket.priority,
    state: ticket.state,
    scope: ticket.scope,
    gate_ids: ticket.gate_ids,
    depends_on: ticket.depends_on,
    readiness: Readiness(status, if untriaged { [reason("untriaged", ticket.ref)] } else { reasons }),
  )
  Ok(Evaluation(row, (ticket.resolution == .Accepted or ticket.resolution == .Done) and issues.is_empty()))
}

proc resolve(catalogs: Map[Records]) -> Result[Map[Evaluation], Error] {
  var tickets: Map[Ticket] = {}
  for records in catalogs.values() {
    for ticket in records.tickets.values() { tickets = tickets.set(reference_key(ticket.ref), ticket) }
  }

  var pending = tickets
  var done: Map[Evaluation] = {}
  while ! pending.is_empty() {
    var next: Map[Ticket] = {}
    for entry in pending {
      let ticket = entry.value
      if ! [dep for dep in ticket.depends_on if reference_key(dep) in tickets and reference_key(dep) not in done].is_empty() {
        next = next.set(entry.key, ticket)
      } else {
        done = done.set(entry.key, evaluate(ticket, catalogs, done)?)
      }
    }

    if next.len() == pending.len() {
      return Err(WorkError.Cycle("dependency-cycle prevents resolving " + next.keys().join(", ")))
    }

    pending = next
  }

  Ok(done)
}

proc show(records: Records, ticket_id: Str, done: Map[Evaluation]) {
  let ticket = if let Ok(found) = records.tickets.get(ticket_id) {
    found
  } else {
    return Err(WorkError.Invalid(f"unknown ticket {records.project.repo}:{ticket_id}"))
  }
  let evaluation = done.get(reference_key(ticket.ref))?
  let prerequisites: List[Prerequisite] = collect {
    for dep in ticket.depends_on {
      if let Ok(found) = done.get(reference_key(dep)) {
        yield Prerequisite(ref: dep, ticket: found.row, accepted: found.accepted)
      } else {
        yield Prerequisite(ref: dep, ticket: null, accepted: null)
      }
    }
  }
  let evidence_ids = if let claim = ticket.acceptance { claim.evidence_ids } else { [] }
  var packet: Map[Str, Any] = {
    repo: records.project.repo,
    revision: records.project.revision,
    ticket: evaluation.row,
    campaign: if let Ok(found) = records.campaigns.get(ticket.campaign ?? "") { found } else { null },
    capabilities: ticket.capabilities,
    gates: [if let Ok(found) = records.gates.get(id) { found } else { null } for id in ticket.gate_ids],
    prerequisites: prerequisites,
    resolution: ticket.resolution,
    accepted: evaluation.accepted,
    acceptance: ticket.acceptance,
    evidence: [if let Ok(found) = records.evidence.get(id) { found } else { null } for id in evidence_ids],
  }
  if let Ok(found) = records.details.get(ticket_id) {
    if let problem = found.problem { packet = packet.set("problem", problem) }
    if let recommendation = found.recommendation { packet = packet.set("recommendation", recommendation) }
    if ! found.done_when.is_empty() { packet = packet.set("done_when", found.done_when) }
    if let completion = found.completion { packet = packet.set("completion", completion) }
  }
  print ${json.encode(packet)?}
  Ok()
}

type CompactRecord = {
  kind: Str,
  version: Int,
  ref: Ref,
  title: Str,
  state: State,
  scope: List[Str]?,
  resolution: Resolution?,
  proof: Evidence?,
  campaign: Str?,
  priority: Str?,
  gate_ids: List[Str],
  depends_on: List[Ref],
  capabilities: List[Str],
  decision_ids: List[Str],
  details: Details,
}

## Keep prose short enough that a ticket stays a work item, not a document.
proc is_note(value: Str) -> Bool {
  is_text(value) and value.byte_len() <= 2000
}

proc compact_details(fields: Map[Any]) -> Result[Details, Error] {
  let details = Details(
    problem: if let Ok(value) = fields.get("problem") { value.require(Str)? } else { null },
    recommendation: if let Ok(value) = fields.get("recommendation") { value.require(Str)? } else { null },
    done_when: if let Ok(value) = fields.get("done_when") { value.require()? } else { [] },
    completion: if let Ok(value) = fields.get("completion") { value.require_exact(Completion)? } else { null },
  )
  let notes = [note for note in [details.problem, details.recommendation] if note != null]
  if ! [note for note in notes if ! is_note(note ?? "")].is_empty()
    or details.done_when.len() > 20 or ! unique(details.done_when)
    or ! [item for item in details.done_when if ! is_note(item)].is_empty() {
    return Err(WorkError.Invalid("invalid compact problem, recommendation or done_when"))
  }

  if let completion = details.completion {
    return Err(WorkError.Invalid("invalid compact completion")) unless is_revision(completion.revision) and is_note(completion.verified)
  }

  Ok(details)
}

proc compact_record(fields: Map[Any], repo: Str) -> Result[CompactRecord, Error] {
  let keys = [
    "kind",
    "version",
    "ref",
    "title",
    "state",
    "scope",
    "resolution",
    "proof",
    "campaign",
    "priority",
    "gate_ids",
    "depends_on",
    "capabilities",
    "decision_ids",
    "problem",
    "recommendation",
    "done_when",
    "completion",
  ]
  if ! [key for key in fields.keys() if key not in keys].is_empty() {
    return Err(WorkError.Invalid("unexpected compact ticket field"))
  }

  let ticket = CompactRecord(
    kind: fields.get("kind")?.require()?,
    version: fields.get("version")?.require()?,
    ref: fields.get("ref")?.require_exact()?,
    title: fields.get("title")?.require()?,
    state: fields.get("state")?.require()?,
    scope: if let Ok(value) = fields.get("scope") {
      value.require(List[Str])?
    } else {
      null
    },
    resolution: if let Ok(value) = fields.get("resolution") {
      value.require(Resolution)?
    } else {
      null
    },
    proof: if let Ok(value) = fields.get("proof") {
      value.require_exact(Evidence)?
    } else {
      null
    },
    campaign: if let Ok(value) = fields.get("campaign") {
      value.require(Str)?
    } else {
      null
    },
    priority: if let Ok(value) = fields.get("priority") {
      value.require(Str)?
    } else {
      null
    },
    gate_ids: if let Ok(value) = fields.get("gate_ids") {
      value.require()?
    } else {
      []
    },
    depends_on: if let Ok(value) = fields.get("depends_on") {
      value.require_exact()?
    } else {
      []
    },
    capabilities: if let Ok(value) = fields.get("capabilities") {
      value.require()?
    } else {
      []
    },
    decision_ids: if let Ok(value) = fields.get("decision_ids") {
      value.require()?
    } else {
      []
    },
    details: compact_details(fields)?,
  )
  if ticket.kind != "ticket" or ticket.version != 2 or ticket.ref.repo != repo or ! is_ticket(ticket.ref.id)
    or ! is_text(ticket.title) or ! valid_refs(ticket.depends_on) or ! names(ticket.gate_ids) or ! names(
      ticket.capabilities,
    ) or ! unique(ticket.decision_ids) or ! [id for id in ticket.decision_ids if ! decision_id(id)].is_empty() {
    return Err(WorkError.Invalid("invalid compact ticket identity or requirements"))
  }

  if let campaign = ticket.campaign {
    return Err(WorkError.Invalid("invalid compact campaign")) unless is_name(campaign)
  }

  if let priority = ticket.priority {
    return Err(WorkError.Invalid("invalid compact priority")) when priority not in ["P0", "P1", "P2", "P3", "P4"]
  }

  if let scope = ticket.scope {
    return Err(WorkError.Invalid("invalid compact scope")) unless safe_scope(scope)
  }

  let completion = ticket.details.completion
  if ticket.resolution == .Done {
    # A gate or owner decision needs its own authenticated proof, which a completion does not carry.
    return Ok(ticket) when ticket.state == .Closed and ticket.scope != null and ticket.proof == null
      and completion != null and ticket.gate_ids.is_empty() and ticket.decision_ids.is_empty()
    return Err(WorkError.Invalid("done requires a scope and completion, and no gates or decisions"))
  }

  return Err(WorkError.Invalid("completion requires a done ticket")) when completion != null
  if (ticket.state == .Open and ticket.resolution == null and ticket.proof == null)
    or (ticket.state == .Closed and ticket.resolution == .Cancelled and ticket.proof == null)
    or (ticket.state == .Closed and ticket.resolution == .Accepted and ticket.scope != null and ticket.proof != null) {
    return Ok(ticket)
  }

  Err(WorkError.Invalid("invalid compact ticket state or proof"))
}

proc decision_id(value: Str) -> Bool {
  matches(value, "^[A-Z]{3,4}-[1-9][0-9]*/[a-z0-9][a-z0-9._-]*$")
}

proc validate_answers(record: DecisionRecord, option_ids: List[Str], authority: Authority?) {
  return when record.answers.is_empty()
  let given = if let present = authority {
    present
  } else {
    return Err(WorkError.Invalid(f"decision {record.id} has answers without an authority record"))
  }
  let public_key = hex_bytes(given.public_key)?
  var previous = ""
  for answer in record.answers {
    if answer.option not in option_ids or ! is_text(answer.text) or ! is_rfc3339(answer.at)
      or ! is_revision(answer.revision) or ! is_digest(answer.fingerprint)
      or ! (answer.previous == "" or is_digest(answer.previous)) or ! is_hex(answer.signature) {
      return Err(WorkError.Invalid(f"invalid answer for decision {record.id}"))
    }
    return Err(WorkError.Invalid(f"invalid answer chain for decision {record.id}")) unless answer.previous == previous
    let signature = hex_bytes(answer.signature)?
    let message = bytes.from_text(answer_payload(record.repo, record.id, answer))
    let verified = if let Ok(value) = crypto.p256_ecdsa_verify(public_key, message, signature) {
      value
    } else {
      return Err(WorkError.Invalid(f"invalid answer authority for decision {record.id}"))
    }
    return Err(WorkError.Invalid(f"invalid answer signature for decision {record.id}")) unless verified
    previous = hash.sha256(bytes.from_text(json.encode(answer)?)).hex()
  }
}

proc decision_rows(directory: Path, repo: Str, revision: Str, authority: Authority?) -> Result[List[DecisionRow], Error] {
  return Err(WorkError.Invalid("invalid source")) when ! is_repo(repo) or ! is_revision(revision)
  let root = fs.open_root(directory)?
  let listed = root.children(p".", max_entries: 1024)?
  if ! listed.enumeration_succeeded or listed.state != "complete" {
    return Err(WorkError.Unavailable("cannot list complete decision directory"))
  }
  var records: Map[DecisionRecord] = {}
  for location in listed.children {
    return Err(WorkError.Invalid("unexpected decision entry")) unless location.name().ends_with(".json")
    let raw = decode_record(read_bytes(root, location)?)?
    let record = raw.require_exact(DecisionRecord) ?? {
      return Err(WorkError.Invalid(f"invalid decision record: {.message}"))
    }
    let option_ids = [option.id for option in record.options]
    if record.version != 1 or record.repo != repo or ! decision_id(record.id)
      or ! is_text(record.question)
      or ! is_text(record.reason) or ! is_text(record.risk) or ! names(option_ids)
      or ! [option for option in record.options if ! is_text(option.label)].is_empty()
      or ! valid_refs(record.blocked) or record.blocked.is_empty()
      or ! unique(record.prerequisites) or ! [id for id in record.prerequisites if ! decision_id(id)].is_empty() {
      return Err(WorkError.Invalid(f"invalid decision {record.id}"))
    }
    validate_answers(record, option_ids, authority)
    if let recommended = record.recommendation {
      return Err(WorkError.Invalid("unknown recommendation")) when recommended not in option_ids
    }
    if record.kind == .Decision and record.options.is_empty() {
      return Err(WorkError.Invalid("decision has no options"))
    }
    for item in record.evidence + record.fulfillment {
      if ! is_text(item.ref) or ! is_revision(item.revision) {
        return Err(WorkError.Invalid("invalid decision evidence"))
      }
    }
    return Err(WorkError.Invalid(f"duplicate decision {record.id}")) when record.id in records
    records = records.set(record.id, record)
  }
  return Err(WorkError.Invalid("decision directory is empty")) when records.is_empty()
  var pending = records
  var checked = []
  while ! pending.is_empty() {
    var next: Map[DecisionRecord] = {}
    for entry in pending {
      let missing = [id for id in entry.value.prerequisites if id not in records]
      return Err(WorkError.Invalid("missing decision prerequisite")) unless missing.is_empty()
      if ! [id for id in entry.value.prerequisites if id not in checked].is_empty() {
        next = next.set(entry.key, entry.value)
      } else {
        checked += [entry.key]
      }
    }
    return Err(WorkError.Cycle("decision-cycle")) when next.len() == pending.len()
    pending = next
  }
  let rows: List[DecisionRow] = collect {
    for record in records.values() {
      let proposal = {version: record.version, id: record.id, repo: record.repo, question: record.question,
        kind: record.kind, options: record.options, reason: record.reason, risk: record.risk,
        recommendation: record.recommendation, blocked: record.blocked, evidence: record.evidence,
        prerequisites: record.prerequisites}
      let fingerprint = hash.sha256(bytes.from_text(json.encode(proposal)?)).hex()
      let last_answer = if record.answers.is_empty() { null } else { record.answers[-1] }
      let resolved = if let answer = last_answer { answer.fingerprint == fingerprint } else { false }
      let status = if resolved {
        Resolved
      } else if record.kind == .StandingHold {
        Hold
      } else if record.evidence.is_empty()
        or ! [item for item in record.evidence if item.status != .Ready].is_empty()
        or ! record.prerequisites.is_empty() { Waiting } else if record.kind == .OwnerAction {
        Action
      } else { Answerable }
      yield DecisionRow(...record, fingerprint:, status:)
    }
  }
  Ok(rows)
}

proc decisions() {
  let shape = if args.len() == 5 { args[2] == "--source" } else if args.len() == 7 {
    args[2] == "--source" and args[5] == "--authority"
  } else {
    false
  }
  if ! shape { return Err(WorkError.Usage("usage: work decisions DIR --source REPO REVISION [--authority FILE]")) }
  var authority: Authority? = null
  if args.len() == 7 { authority = read_authority(fp"{args[6]}")? }
  let rows = decision_rows(fp"{args[1]}", args[3], args[4], authority)?
  print ${json.encode({schema: "work-decisions/1", repo: args[3], revision: args[4], decisions: rows})?}
  Ok()
}

proc decision_proposal() {
  let shape = if args.len() == 8 { true } else if args.len() == 10 { args[8] == "--authority" } else { false }
  if ! shape or args[1] != "answer" or args[5] != "--source" {
    return Err(WorkError.Usage("usage: work decision answer DIR ID OPTION --source REPO REVISION [--authority FILE]"))
  }
  var authority: Authority? = null
  if args.len() == 10 { authority = read_authority(fp"{args[9]}")? }
  let rows = decision_rows(fp"{args[2]}", args[6], args[7], authority)?
  let selected = [row for row in rows if row.id == args[3]]
  return Err(WorkError.Invalid("unknown decision")) when selected.len() != 1
  let row = selected[0]
  if row.status != .Answerable or args[4] not in [option.id for option in row.options] {
    return Err(WorkError.Invalid("decision is not answerable or option is unknown"))
  }
  print ${json.encode({schema: "work-answer-proposal/1", repo: args[6], revision: args[7], id: row.id,
    fingerprint: row.fingerprint, option: args[4], authority: "none"})?}
  Ok()
}

proc answer_sign() {
  let usage = "usage: work answer sign DIR ID OPTION --source REPO REVISION --text TEXT --at RFC3339 --key FILE [--previous HEX] [--authority FILE]"
  return Err(WorkError.Usage(usage)) when args.len() < 6 or args[1] != "sign"
  let directory = fp"{args[2]}"
  let id = args[3]
  let option = args[4]
  var repo = null
  var revision = null
  var text = null
  var at = null
  var key_file = null
  var authority_file = null
  var previous = ""
  var previous_given = false
  var index = 5
  while index < args.len() {
    let flag = args[index]
    if flag == "--source" {
      return Err(WorkError.Usage(usage)) when repo != null or index + 2 >= args.len()
      repo = args[index + 1]
      revision = args[index + 2]
      index += 3
    } else if flag == "--text" {
      return Err(WorkError.Usage(usage)) when text != null or index + 1 >= args.len()
      text = args[index + 1]
      index += 2
    } else if flag == "--at" {
      return Err(WorkError.Usage(usage)) when at != null or index + 1 >= args.len()
      at = args[index + 1]
      index += 2
    } else if flag == "--key" {
      return Err(WorkError.Usage(usage)) when key_file != null or index + 1 >= args.len()
      key_file = fp"{args[index + 1]}"
      index += 2
    } else if flag == "--previous" {
      return Err(WorkError.Usage(usage)) when previous_given or index + 1 >= args.len()
      previous = args[index + 1]
      previous_given = true
      index += 2
    } else if flag == "--authority" {
      return Err(WorkError.Usage(usage)) when authority_file != null or index + 1 >= args.len()
      authority_file = fp"{args[index + 1]}"
      index += 2
    } else {
      return Err(WorkError.Usage(usage))
    }
  }
  if repo == null or revision == null or text == null or at == null or key_file == null {
    return Err(WorkError.Usage(usage))
  }
  let source_repo = repo
  let source_revision = revision
  let answer_text_value = text
  let answer_at = at
  let key_path = key_file
  let authority_record = if let path = authority_file { read_authority(path)? } else { null }
  let rows = decision_rows(directory, source_repo, source_revision, authority_record)?
  let selected = [row for row in rows if row.id == id]
  return Err(WorkError.Invalid("unknown decision")) when selected.len() != 1
  let row = selected[0]
  if row.status != .Answerable or option not in [candidate.id for candidate in row.options] {
    return Err(WorkError.Invalid("decision is not answerable or option is unknown"))
  }
  if ! is_text(answer_text_value) or ! is_rfc3339(answer_at) or ! (previous == "" or is_digest(previous)) {
    return Err(WorkError.Invalid("invalid answer text, timestamp or previous digest"))
  }
  let key_kind = key_path.kind(follow_symlinks: false)?
  return Err(WorkError.Invalid("signing key must be a regular file")) unless key_kind == "file"
  let key_stat = key_path.metadata()?
  return Err(WorkError.Invalid("signing key file is too large")) when key_stat.size > 4096
  let key_text = key_path.read_bytes()?.utf8()?.trim()
  return Err(WorkError.Invalid("signing key must be one 64-digit lowercase hex P-256 scalar")) unless matches(key_text, "^[0-9a-f]{64}$")
  let secret = hex_bytes(key_text)?
  let draft = Answer(option:, text: answer_text_value, at: answer_at, revision: source_revision,
    fingerprint: row.fingerprint, previous:, signature: "")
  let signature = crypto.p256_ecdsa_sign(secret, bytes.from_text(answer_payload(row.repo, row.id, draft)))?
  let signed = Answer(option:, text: answer_text_value, at: answer_at, revision: source_revision,
    fingerprint: row.fingerprint, previous:, signature: signature.hex())
  print ${json.encode(signed)?}
  Ok()
}

proc main() {
  let command = if ! args.is_empty() { args[0] } else { "" }
  return decisions() when command == "decisions"
  return decision_proposal() when command == "decision"
  return answer_sign() when command == "answer"
  let showing = command == "show"
  let source_at = if showing { 2 } else { 1 }
  let supplied = command in ["snapshot-v2", "ready", "show"] and args.len() > source_at and args[source_at] == "--source"
  let compact = command == "snapshot-v2" or supplied
  let primary = if supplied { source_at + 3 } else { source_at }
  var raw_end = args.len()
  var authority_path = null
  if command == "snapshot-v2" and raw_end >= 2 and args[raw_end - 2] == "--authority" {
    authority_path = fp"{args[raw_end - 1]}"
    raw_end -= 2
  }
  if command != "snapshot-v2" and ! [argument for argument in args if argument == "--authority"].is_empty() {
    return Err(WorkError.Usage("--authority requires snapshot-v2 with --decisions"))
  }
  let with_decisions = raw_end >= primary + 3 and args[raw_end - 2] == "--decisions"
  if with_decisions and (command != "snapshot-v2" or ! supplied) {
    return Err(WorkError.Usage("--decisions requires snapshot-v2 and --source"))
  }
  if authority_path != null and ! with_decisions {
    return Err(WorkError.Usage("--authority requires --decisions"))
  }
  if command not in ["validate", "snapshot", "snapshot-v2", "ready", "show"] or raw_end <= primary
    or (showing and ! is_ticket(args[1])) {
    return Err(WorkError.Usage(USAGE))
  }

  let source = if supplied { SourcePin(repo: args[source_at + 1], revision: args[source_at + 2]) } else { null }
  var catalogs: Map[Records] = {}
  var root = ""
  let end = if with_decisions { raw_end - 2 } else { raw_end }
  for argument in args[primary..end] {
    let records = load(fp"{argument}", compact, if root == "" { source } else { null }) ?? {
      return Err(WorkError.Invalid(f"{argument}: {.message}"))
    }
    let key = records.project.repo.lower()
    if root == "" { root = key }
    return Err(WorkError.Invalid(f"duplicate project {records.project.repo}")) when key in catalogs
    catalogs = catalogs.set(key, records)
  }

  let done = resolve(catalogs)?
  let local = catalogs.get(root)?
  return show(local, args[1], done) when showing
  let tickets = [entry.row for entry in done.values() if entry.row.ref.repo == local.project.repo]
  let {project: {repo, revision, ..}, ..} = local
  if with_decisions {
    let authority = if let path = authority_path { read_authority(path)? } else { null }
    let listed_decisions = decision_rows(fp"{args[raw_end - 1]}", repo, revision, authority)?
    let rows: List[DecisionTicketRow] = collect {
      for row in tickets {
        let ids = local.decision_ids.get(reference_key(row.ref)) ?? []
        let reasons: List[DecisionReason] = collect {
          for id in ids {
            let found = [decision for decision in listed_decisions if decision.id == id]
            let code = if found.is_empty() { "owner-decision-missing" } else if row.ref not in found[0].blocked {
              "owner-decision-scope"
            } else if found[0].status == .Waiting {
              "owner-evidence"
            } else if found[0].status == .Action {
              "owner-action"
            } else if found[0].status == .Hold {
              "owner-hold"
            } else if found[0].status == .Answerable {
              "owner-decision"
            } else {
              ""
            }
            let fingerprint = if found.is_empty() { null } else { found[0].fingerprint }
            yield DecisionReason(code:, ref: row.ref, decision_id: id, fingerprint:) when code != ""
          }
          for item in row.readiness.reasons {
            if item.code != "owner-decision" {
              yield DecisionReason(...item, decision_id: null, fingerprint: null)
            }
          }
        }
        let status = if row.readiness.status == "blocked" and reasons.is_empty() { "ready" } else { row.readiness.status }
        yield DecisionTicketRow(ref: row.ref, campaign: row.campaign, title: row.title, priority: row.priority,
          state: row.state, scope: row.scope, gate_ids: row.gate_ids, depends_on: row.depends_on,
          readiness: DecisionReadiness(status:, reasons:))
      }
    }
    print ${json.encode({schema: "work-snapshot/3", repo: repo, revision: revision, tickets: rows})?}
  } else if command == "ready" {
    let ready = [row for row in tickets if row.readiness.status == "ready"]
    print ${json.encode({repo: repo, revision: revision, tickets: ready})?}
  } else if command == "snapshot" or compact {
    let schema = if compact { "work-snapshot/2" } else { "work-snapshot/1" }
    print ${json.encode(Snapshot(schema:, repo:, revision:, tickets:))?}
  }

  Ok()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"work: {failure.message}"
    exit if failure is WorkError.Usage { 2 } else { 1 }
  }
}
