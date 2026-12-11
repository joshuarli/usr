##! Read declared work records and project readiness from local inputs.

error WorkError = Usage | Invalid | Unavailable | Cycle

type Ref = {repo: Str, id: Str}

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
  campaign: Str,
  title: Str,
  priority: Str,
  state: Str,
  resolution: Str?,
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

type TicketFile = {path: Str, sha256: Str}

type AcceptRequest = {ref: Ref, expected_sha256: Str, scope: List[Str], acceptance: Acceptance}

type PriorTicket = {ref: Ref, catalog_revision: Str, path: Str, sha256: Str}

type AcceptPlan = {outcome: Str, prior: PriorTicket, proposed: Ticket?}

type LegacySource = {repo: Str, revision: Str, path: Str, sha256: Str}

type Ownership = {kind: Str, holder: Str}

type LegacyTicket = {ref: Ref, title: Str, priority: Str, ready: Bool, ownership: Ownership?}

type CutoverScan = {version: Int, source: LegacySource, tickets: List[LegacyTicket], checked_receipts: List[Evidence]}

type ReviewRef = {repo: Str, revision: Str, path: Str}

type CutoverTicket = {
  ref: Ref,
  state: Str,
  resolution: Str?,
  readiness: Readiness,
  ownership: Ownership?,
}

type CatalogPin = {repo: Str, revision: Str, sha256: Str}

type Rollback = {trigger: Str, restore: LegacySource}

type CutoverManifest = {
  version: Int,
  source: LegacySource,
  scan_sha256: Str,
  catalog: CatalogPin,
  tickets: List[CutoverTicket],
  writer: Str,
  review: ReviewRef,
  rollback: Rollback,
}

type CutoverDelta = {
  ref: Ref,
  legacy_ready: Bool,
  readiness: Readiness,
  state: Str,
  resolution: Str?,
  before_ownership: Ownership?,
  ownership: Ownership?,
}

type Records = {
  project: Project,
  campaigns: Map[Campaign],
  gates: Map[Gate],
  tickets: Map[Ticket],
  evidence: Map[Evidence],
  captured: TicketFile?,
  files: Map[Str]?,
}

type Reason = {code: Str, ref: Ref}

type Readiness = {status: Str, reasons: List[Reason]}

type Row = {
  ref: Ref,
  campaign: Str,
  title: Str,
  priority: Str,
  state: Str,
  scope: List[Str],
  gate_ids: List[Str],
  depends_on: List[Ref],
  readiness: Readiness,
}

type Snapshot = {schema: Str, repo: Str, revision: Str, tickets: List[Row]}

type Evaluation = {row: Row, accepted: Bool}

type Prerequisite = {ref: Ref, ticket: Row?, accepted: Bool?}

const USAGE = """
  usage: WORK_XSH=/absolute/verified/xsh tools/work/work (validate|snapshot|ready) DIR [DEP-DIR...]
         WORK_XSH=/absolute/verified/xsh tools/work/work show ID DIR [DEP-DIR...]
         WORK_XSH=/absolute/verified/xsh tools/work/work propose-accept REQUEST DIR [DEP-DIR...]
         WORK_XSH=/absolute/verified/xsh tools/work/work cutover-dry-run MANIFEST SCAN LEGACY-FILE DIR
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

proc read_bytes(root: FsRoot, location: RelPath, limit = 65536) -> Result[Bytes, Error] {
  let stat = root.stat(location, follow_symlinks: false)?
  return Err(WorkError.Invalid("expected a regular JSON file")) when stat.kind != "file"
  let read = root.read_result(location, max_bytes: limit)?
  if read.truncated {
    let bound = if limit == 65536 { "64 KiB" } else { f"{limit} bytes" }
    return Err(WorkError.Invalid(f"record exceeds {bound}"))
  }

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
  if ticket.ref.repo != project.repo or ! is_ticket(ticket.ref.id) or ! is_name(ticket.campaign) or ! is_text(
    ticket.title,
  )
    or ticket.priority not in ["P1", "P2", "P3", "P4"] or ! safe_scope(ticket.scope) or ! names(ticket.gate_ids)
    or ! names(ticket.capabilities) or ! valid_refs(ticket.depends_on) {
    return Err(WorkError.Invalid("invalid ticket identity, priority, scope, requirements or references"))
  }

  if ticket.state == "open" and ticket.resolution == null and ticket.acceptance == null { return Ok(ticket) }
  if ticket.state == "closed" {
    return Ok(ticket) when ticket.resolution == "cancelled" and ticket.acceptance == null
    if ticket.resolution == "accepted" {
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

proc add_record(root: FsRoot, location: RelPath, records: Records, capture: Str?) -> Result[Records, Error] {
  let contents = read_bytes(root, location)?
  let raw = decode_record(contents)?
  let kind = raw.require(Map[Any])?.get("kind")?.require(Str)?
  var campaigns = records.campaigns
  var gates = records.gates
  var tickets = records.tickets
  var evidence = records.evidence
  var captured = records.captured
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
      let ticket = ticket_record(raw, records.project)?
      return Err(WorkError.Invalid(f"duplicate ticket {ticket.ref.id}")) when ticket.ref.id in tickets
      tickets = tickets.set(ticket.ref.id, ticket)
      if ticket.ref.id == capture {
        let actual: Path = location
        captured = TicketFile(path: actual.bytes() as Str, sha256: contents.sha256().hex())
      }
    }
    "evidence" => {
      let receipt = evidence_record(raw, records.project)?
      return Err(WorkError.Invalid(f"duplicate evidence {receipt.id}")) when receipt.id in evidence
      evidence = evidence.set(receipt.id, receipt)
    }
    else => return Err(WorkError.Invalid(f"unexpected record kind {kind}"))
  }

  let files = if let previous = records.files {
    let actual: Path = location
    previous.set(actual.bytes() as Str, contents.sha256().hex())
  } else {
    null
  }
  Ok(Records(project: records.project, campaigns:, gates:, tickets:, evidence:, captured:, files:))
}

proc load(directory: Path, capture: Str?, track_files = false) -> Result[Records, Error] {
  let root = fs.open_root(directory)?
  let listed = root.children(p".", max_entries: 1024)?
  if ! listed.enumeration_succeeded or listed.state != "complete" {
    return Err(WorkError.Unavailable(f"cannot list complete project ({listed.state})"))
  }

  let project_bytes = read_bytes(root, p"project.json")?
  let raw = decode_record(project_bytes)?
  let project = raw.require_exact(Project)?
  if project.kind != "project" or ! is_repo(project.repo) or ! is_revision(project.revision) or ! names(
    project.capabilities,
  ) {
    return Err(WorkError.Invalid("invalid project identity, revision or capabilities"))
  }

  let files: Map[Str]? = if track_files { {["project.json"]: project_bytes.sha256().hex()} } else { null }
  var records = Records(project:, campaigns: {}, gates: {}, tickets: {}, evidence: {}, captured: null, files:)
  for location in listed.children {
    continue when location.name() == "project.json"
    if ! location.name().ends_with(".json") { return Err(WorkError.Invalid(f"unexpected record entry {location}")) }
    records = add_record(root, location, records, capture) ?? {
      return Err(WorkError.Invalid(f"{location}: {.message}"))
    }
  }

  return Err(WorkError.Invalid("project has no tickets")) when records.tickets.is_empty()
  for campaign in records.campaigns.values() {
    for ref in campaign.required_tickets {
      let owner = if let Ok(ticket) = records.tickets.get(ref.id) { ticket.campaign } else { "" }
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
  let campaign = records.campaigns.get(ticket.campaign)
  var issues: List[Reason] = []
  var eligibility: List[Reason] = []
  if let Ok(current) = campaign {
    if ! within_scope(ticket.scope, current.scope) { issues += [reason("campaign-scope", ticket.ref)] }
    if ticket.state == "open" and current.disposition != "active" {
      eligibility += [reason("campaign-" + current.disposition, ticket.ref)]
    }
  } else {
    issues += [reason("campaign-missing", ticket.ref)]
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

  if ticket.state == "open" {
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

  if ticket.state == "closed" { eligibility += [reason("ticket-closed", ticket.ref)] }
  let status = if ! issues.is_empty() { "blocked" } else if ! eligibility.is_empty() { "not-eligible" } else { "ready" }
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
    readiness: Readiness(status, reasons),
  )
  Ok(Evaluation(row, ticket.resolution == "accepted" and issues.is_empty()))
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
  print ${json.encode({
    repo: records.project.repo,
    revision: records.project.revision,
    ticket: evaluation.row,
    campaign: if let Ok(found) = records.campaigns.get(ticket.campaign) { found } else { null },
    capabilities: ticket.capabilities,
    gates: [if let Ok(found) = records.gates.get(id) { found } else { null } for id in ticket.gate_ids],
    prerequisites: prerequisites,
    resolution: ticket.resolution,
    accepted: evaluation.accepted,
    acceptance: ticket.acceptance,
    evidence: [if let Ok(found) = records.evidence.get(id) { found } else { null } for id in evidence_ids],
  })?}
  Ok()
}

proc read_file(location: Path, limit = 65536) -> Result[Bytes, Error] {
  let parent = location.parent()
  let root = fs.open_root(if parent.bytes().is_empty() { p"." } else { parent })?
  let name = fp"{location.name()}".require(RelPath)?
  read_bytes(root, name, limit)
}

proc read_accept_request(location: Path) -> Result[AcceptRequest, Error] {
  let contents = read_file(location)?
  let request = json.decode(contents as Str)?.require_exact(AcceptRequest)?
  if ! is_repo(request.ref.repo) or ! is_ticket(request.ref.id) or ! is_digest(request.expected_sha256)
    or ! safe_scope(request.scope) or ! valid_acceptance(request.acceptance) {
    return Err(WorkError.Invalid("invalid acceptance request"))
  }

  Ok(request)
}

pure acceptance_refusal(readiness: Readiness) -> Error {
  let reasons = [item.code for item in readiness.reasons if item.code != "ticket-closed"]
  WorkError.Invalid("cannot propose acceptance: " + reasons.join(", "))
}

pure acceptance_plan(
  request: AcceptRequest,
  records: Records,
  catalogs: Map[Records],
  done: Map[Evaluation],
) -> Result[AcceptPlan, Error] {
  return Err(WorkError.Invalid("request does not identify the primary repository")) when request.ref.repo != records.project.repo
  let ticket = records.tickets.get(request.ref.id)?
  let source = if let found = records.captured {
    found
  } else {
    return Err(WorkError.Invalid("missing ticket file observation"))
  }
  return Err(WorkError.Invalid("stale record fingerprint")) when source.sha256 != request.expected_sha256
  return Err(WorkError.Invalid("request scope does not match the ticket")) when set.from(request.scope) != set.from(
    ticket.scope,
  )
  return Err(WorkError.Invalid("acceptance proposal requires a named gate")) when ticket.gate_ids.is_empty()
  let prior = PriorTicket(
    ref: ticket.ref,
    catalog_revision: records.project.revision,
    ...source,
  )
  let current = done.get(reference_key(ticket.ref))?
  if ticket.state == "closed" {
    if let claim = ticket.acceptance {
      if claim.source_revision == request.acceptance.source_revision and claim.input_digest == request.acceptance.input_digest
        and set.from(claim.evidence_ids) == set.from(request.acceptance.evidence_ids) {
        return Err(acceptance_refusal(current.row.readiness)) unless current.accepted
        return Ok(AcceptPlan(outcome: "already-accepted", prior:, proposed: null))
      }
    }

    return Err(WorkError.Invalid("ticket is already closed with a different resolution or evidence"))
  }

  return Err(acceptance_refusal(current.row.readiness)) when current.row.readiness.status != "ready"
  let proposed = {...ticket, state: "closed", resolution: "accepted", acceptance: request.acceptance}
  let checked = evaluate(proposed, catalogs, done)?
  return Err(acceptance_refusal(checked.row.readiness)) unless checked.accepted
  Ok(AcceptPlan(outcome: "proposed", prior:, proposed:))
}

proc valid_ownership(ownership: Ownership) -> Bool {
  ownership.kind in ["owner", "reservation"] and is_name(ownership.holder)
}

proc invalid_cutover(detail: Str) -> Error {
  WorkError.Invalid(f"cutover refused: {detail}")
}

proc verify_cutover_inputs(
  manifest: CutoverManifest,
  scan: CutoverScan,
  scan_sha: Str,
  legacy_sha: Str,
  records: Records,
) {
  let source = scan.source
  if manifest.version != 1 or scan.version != 1 {
    return Err(invalid_cutover("unsupported manifest or scan version"))
  }

  if manifest.source != source or manifest.scan_sha256 != scan_sha or source.sha256 != legacy_sha
    or source.repo != records.project.repo or ! is_repo(source.repo) or ! is_revision(source.revision)
    or ! safe_scope([source.path]) {
    return Err(invalid_cutover("stale or mismatched legacy input"))
  }

  let files = if let observed = records.files {
    observed
  } else {
    return Err(invalid_cutover("catalog file observations unavailable"))
  }
  let catalog_sha = bytes.from_text(json.encode(files)?).sha256().hex()
  if manifest.catalog.repo != records.project.repo or manifest.catalog.revision != records.project.revision
    or manifest.catalog.sha256 != catalog_sha {
    return Err(invalid_cutover("stale or mismatched catalog input"))
  }

  if ! is_name(manifest.writer) {
    return Err(invalid_cutover("expected one proposed writer identity"))
  }

  let review = manifest.review
  if review.repo != source.repo or ! is_revision(review.revision) or ! safe_scope([review.path]) {
    return Err(invalid_cutover("invalid cohort review reference"))
  }

  if manifest.rollback.trigger != "post-cutover-verification-failed" or manifest.rollback.restore != source {
    return Err(invalid_cutover("rollback must name the failed verification trigger and exact verified legacy source"))
  }

  let observed = [reference_key(row.ref) for row in scan.tickets]
  let mapped = [reference_key(row.ref) for row in manifest.tickets]
  let actual = [reference_key(row.ref) for row in records.tickets.values()]
  if ! unique(observed) or ! unique(mapped) or set.from(observed) != set.from(actual) or set.from(mapped) != set.from(
    actual,
  ) {
    return Err(invalid_cutover("duplicate, missing or unexpected ticket mapping"))
  }

  for ticket in records.tickets.values() {
    for dep in ticket.depends_on {
      guard dep.repo.lower() == ticket.ref.repo.lower() else {
        return Err(invalid_cutover(f"external dependency closure: {reference_key(ticket.ref)} -> {reference_key(dep)}"))
      }

      if dep.id not in records.tickets {
        return Err(invalid_cutover(f"unresolved dependency closure: {reference_key(dep)}"))
      }
    }
  }

  Ok()
}

proc verify_reservations(manifest: CutoverManifest, records: Records) {
  for reserved in manifest.tickets {
    guard let reservation = reserved.ownership else { continue }
    guard reservation.kind == "reservation" else { continue }
    let reserved_scope = records.tickets.get(reserved.ref.id)?.scope
    for other in manifest.tickets {
      guard let owner = other.ownership else { continue }
      guard owner.holder != reservation.holder else { continue }
      let other_scope = records.tickets.get(other.ref.id)?.scope
      for location in reserved_scope {
        if within_scope([location], other_scope) or ! [candidate for candidate in other_scope if within_scope(
          [candidate],
          [location],
        )].is_empty() {
          return Err(invalid_cutover(f"competing ownership: {reserved.ref.id} / {other.ref.id}"))
        }
      }
    }
  }

  Ok()
}

proc verify_cutover_rows(
  manifest: CutoverManifest,
  scan: CutoverScan,
  records: Records,
  done: Map[Evaluation],
) -> Result[List[CutoverDelta], Error] {
  var delta: List[CutoverDelta] = []
  var used = []
  var checked: Map[Evidence] = {}
  for receipt in scan.checked_receipts {
    return Err(invalid_cutover(f"duplicate checked receipt {receipt.id}")) when receipt.id in checked
    checked = checked.set(receipt.id, receipt)
  }

  var scanned: Map[LegacyTicket] = {}
  for row in scan.tickets { scanned = scanned.set(reference_key(row.ref), row) }
  for mapping in manifest.tickets {
    let ticket = records.tickets.get(mapping.ref.id)?
    let current = done.get(reference_key(ticket.ref))?
    let observed = scanned.get(reference_key(ticket.ref))?
    if mapping.ref != ticket.ref or observed.ref != ticket.ref or observed.title != ticket.title or observed.priority != ticket.priority {
      return Err(invalid_cutover(f"changed ticket identity or legacy fields: {ticket.ref.id}"))
    }

    if mapping.state != ticket.state or mapping.resolution != ticket.resolution or mapping.readiness != current.row.readiness {
      return Err(invalid_cutover(f"unreviewed candidate disposition or readiness: {ticket.ref.id}"))
    }

    if let owner = mapping.ownership {
      return Err(invalid_cutover(f"invalid durable ownership intent: {ticket.ref.id}")) unless valid_ownership(owner)
    }

    if let previous = observed.ownership {
      return Err(invalid_cutover(f"invalid scanned ownership: {ticket.ref.id}")) unless valid_ownership(previous)
      return Err(invalid_cutover(f"known ownership omitted: {ticket.ref.id}")) when mapping.ownership == null
    }

    if let claim = ticket.acceptance {
      if ! current.accepted or ticket.gate_ids.is_empty() {
        return Err(invalid_cutover(f"unverified accepted disposition: {ticket.ref.id}"))
      }

      for id in claim.evidence_ids {
        let receipt = records.evidence.get(id)?
        let exact = if let Ok(independent) = checked.get(id) { independent == receipt } else { false }
        if ! receipt.reference.starts_with("sha256:") or ! is_digest(
          receipt.reference[7..receipt.reference.count_chars()],
        )
          or ! exact {
          return Err(invalid_cutover(f"missing or mismatched independently checked receipt: {id}"))
        }

        used += [id]
      }
    }

    delta += [
      CutoverDelta(
        ref: ticket.ref,
        legacy_ready: observed.ready,
        readiness: current.row.readiness,
        state: ticket.state,
        resolution: ticket.resolution,
        before_ownership: observed.ownership,
        ownership: mapping.ownership,
      ),
    ]
  }

  return Err(invalid_cutover("unused independently checked receipts")) when set.from(used) != set.from(checked.keys())
  Ok(delta)
}

proc cutover_dry_run() {
  guard args.len() == 5 else {
    return Err(WorkError.Usage("single-repository cutover requires MANIFEST SCAN LEGACY-FILE DIR"))
  }

  let manifest_bytes = read_file(fp"{args[1]}")?
  let manifest = json.decode(manifest_bytes as Str)?.require_exact(CutoverManifest)?
  let scan_bytes = read_file(fp"{args[2]}")?
  let scan = json.decode(scan_bytes as Str)?.require_exact(CutoverScan)?
  let legacy = read_file(fp"{args[3]}", 1048576)?
  let records = load(fp"{args[4]}", null, track_files: true)?
  verify_cutover_inputs(manifest, scan, scan_bytes.sha256().hex(), legacy.sha256().hex(), records)
  let done = resolve(map.empty().set(records.project.repo.lower(), records))?
  let delta = verify_cutover_rows(manifest, scan, records, done)?
  verify_reservations(manifest, records)
  print ${json.encode(
    {
      result: "dry-run-checked",
      authority: "none",
      verified: {
        manifest_sha256: manifest_bytes.sha256().hex(),
        source: scan.source,
        scan_sha256: manifest.scan_sha256,
        catalog: manifest.catalog,
        tickets: delta,
        pending_ownership: [row.ref for row in delta if row.ownership == null],
      },
      attestations: {
        writer: manifest.writer,
        review: manifest.review,
        rollback: manifest.rollback,
        unchecked: [
          "git-source-binding",
          "scan-completeness",
          "review-authority",
          "receipt-provenance",
          "live-writer-and-rollback",
        ],
      },
    },
  )?}
  Ok()
}

proc main() {
  let command = if ! args.is_empty() { args[0] } else { "" }
  return cutover_dry_run() when command == "cutover-dry-run"
  let showing = command == "show"
  let proposing = command == "propose-accept"
  let primary = if showing or proposing { 2 } else { 1 }
  if command not in ["validate", "snapshot", "ready", "show", "propose-accept"] or args.len() <= primary
    or (showing and ! is_ticket(args[1])) {
    return Err(WorkError.Usage(USAGE))
  }

  let request = if proposing { read_accept_request(fp"{args[1]}")? } else { null }
  var catalogs: Map[Records] = {}
  var root = ""
  for argument in args[primary..args.len()] {
    let capture = if let selected = request { selected.ref.id } else { null }
    let records = load(fp"{argument}", if root == "" { capture } else { null }) ?? {
      return Err(WorkError.Invalid(f"{argument}: {.message}"))
    }
    let key = records.project.repo.lower()
    if root == "" { root = key }
    return Err(WorkError.Invalid(f"duplicate project {records.project.repo}")) when key in catalogs
    catalogs = catalogs.set(key, records)
  }

  let done = resolve(catalogs)?
  let local = catalogs.get(root)?
  if let selected = request {
    print ${json.encode(acceptance_plan(selected, local, catalogs, done)?)?}
    return
  }

  return show(local, args[1], done) when showing
  let tickets = [entry.row for entry in done.values() if entry.row.ref.repo == local.project.repo]
  let {project: {repo, revision, ..}, ..} = local
  if command == "ready" {
    let ready = [row for row in tickets if row.readiness.status == "ready"]
    print ${json.encode({repo: repo, revision: revision, tickets: ready})?}
  } else if command == "snapshot" {
    print ${json.encode(Snapshot(schema: "work-snapshot/1", repo:, revision:, tickets:))?}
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
