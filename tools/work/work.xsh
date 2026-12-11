##! Read declared work records and project readiness from local inputs.

error WorkError = Usage | Invalid | Unavailable | Cycle

type Ref = {repo: Str, id: Str}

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

type Records = {
  project: Project,
  campaigns: Map[Campaign],
  gates: Map[Gate],
  tickets: Map[Ticket],
  evidence: Map[Evidence],
}

type Reason = {code: Str, ref: Ref}

type Readiness = {status: Str, reasons: List[Reason]}

type Row = {
  ref: Ref,
  campaign: Str?,
  title: Str,
  priority: Str?,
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
  usage: WORK_XSH=/absolute/verified/xsh tools/work/work (validate|snapshot) DIR [DEP-DIR...]
         WORK_XSH=/absolute/verified/xsh tools/work/work (snapshot-v2|ready) [--source REPO REVISION] DIR [DEP-DIR...]
         WORK_XSH=/absolute/verified/xsh tools/work/work show ID [--source REPO REVISION] DIR [DEP-DIR...]
         WORK_SCRATCH_CATALOG=/checkout/.work/tmp/work-capture/CATALOG tools/work/work capture TITLE
  """

const MAX_ENTRIES = 1024
const MAX_RECORD_BYTES = 65536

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

proc read_bytes(root: FsRoot, location: RelPath) -> Result[Bytes, Error] {
  let stat = root.stat(location, follow_symlinks: false)?
  return Err(WorkError.Invalid("expected a regular JSON file")) when stat.kind != "file"
  let read = root.read_result(location, max_bytes: MAX_RECORD_BYTES)?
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
    or (ticket.priority ?? "") not in ["P1", "P2", "P3", "P4"] or ! safe_scope(ticket.scope) or ! names(ticket.gate_ids)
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
        if record.resolution == "accepted" {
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

  Ok(Records(project: records.project, campaigns:, gates:, tickets:, evidence:))
}

proc load(root: FsRoot, compact: Bool, source: SourcePin?, capturing = false) -> Result[Records, Error] {
  let limit = if capturing { MAX_ENTRIES - 1 } else { MAX_ENTRIES }
  let listed = root.children(p".", max_entries: limit)?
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

  var records = Records(project:, campaigns: {}, gates: {}, tickets: {}, evidence: {})
  for location in listed.children {
    continue when location.name() == "project.json"
    if ! location.name().ends_with(".json") { return Err(WorkError.Invalid(f"unexpected record entry {location}")) }
    records = add_record(root, location, records, compact) ?? {
      return Err(WorkError.Invalid(f"{location}: {.message}"))
    }
  }

  return Err(WorkError.Invalid("project has no tickets")) when ! capturing and records.tickets.is_empty()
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
  let untriaged = ticket.state == "open" and ticket.scope.is_empty()
  var issues: List[Reason] = []
  var eligibility: List[Reason] = []
  if let id = ticket.campaign {
    if let Ok(current) = records.campaigns.get(id) {
      if ! within_scope(ticket.scope, current.scope) { issues += [reason("campaign-scope", ticket.ref)] }
      if ticket.state == "open" and current.disposition != "active" {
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
    campaign: if let Ok(found) = records.campaigns.get(ticket.campaign ?? "") { found } else { null },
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

type CompactRecord = {
  kind: Str,
  version: Int,
  ref: Ref,
  title: Str,
  state: Str,
  scope: List[Str]?,
  resolution: Str?,
  proof: Evidence?,
  campaign: Str?,
  priority: Str?,
  gate_ids: List[Str],
  depends_on: List[Ref],
  capabilities: List[Str],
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
      value.require(Str)?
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
  )
  if ticket.kind != "ticket" or ticket.version != 2 or ticket.ref.repo != repo or ! is_ticket(ticket.ref.id)
    or ! is_text(ticket.title) or ! valid_refs(ticket.depends_on) or ! names(ticket.gate_ids) or ! names(
      ticket.capabilities,
    ) {
    return Err(WorkError.Invalid("invalid compact ticket identity or requirements"))
  }

  if let campaign = ticket.campaign {
    return Err(WorkError.Invalid("invalid compact campaign")) unless is_name(campaign)
  }

  if let priority = ticket.priority {
    return Err(WorkError.Invalid("invalid compact priority")) when priority not in ["P1", "P2", "P3", "P4"]
  }

  if let scope = ticket.scope {
    return Err(WorkError.Invalid("invalid compact scope")) unless safe_scope(scope)
  }

  if (ticket.state == "open" and ticket.resolution == null and ticket.proof == null)
    or (ticket.state == "closed" and ticket.resolution == "cancelled" and ticket.proof == null)
    or (ticket.state == "closed" and ticket.resolution == "accepted" and ticket.scope != null and ticket.proof != null) {
    return Ok(ticket)
  }

  Err(WorkError.Invalid("invalid compact ticket state or proof"))
}

proc capture() {
  return Err(WorkError.Usage(USAGE)) when args.len() != 2
  let title = args[1]
  return Err(WorkError.Invalid("expected a nonempty single-line title")) unless is_text(title)
  let directory = env.path("WORK_SCRATCH_CATALOG")?
  let checkout = process.script_path()?.resolve()?.parent().parent().parent()
  let scratch = fp"{checkout}/.work/tmp/work-capture"
  if directory != fs.cwd()? or directory != directory.resolve()? or directory == scratch
    or directory.relative_to(scratch) == directory {
    return Err(WorkError.Usage(USAGE))
  }

  let root = fs.open_root(p".")?
  defer { root.close() }
  if root.stat(p"records", follow_symlinks: false)?.kind != "dir" {
    return Err(WorkError.Invalid("expected a real records directory inside the scratch catalog"))
  }

  let records_root = root.open_root(p"records")?
  defer { records_root.close() }
  let records = load(records_root, true, null, capturing: true)?
  let _ = resolve({[records.project.repo.lower()]: records})?
  for _ in range(8) {
    # Reuse the everyday fixture's 96-bit ID with the reader's decimal syntax.
    let nonce = random.bytes(12)?
    var id = "WRK-1"
    for index in range(12) {
      let byte = (nonce.byte_at(index) ?? 0) + 1000
      id += f"{byte}"[1..4]
    }

    continue when id in records.tickets
    let file = fp"records/{id}.json".require(RelPath)?
    match root.stat(file, follow_symlinks: false) {
      Ok(_) => continue
      Err(is NotFound) => {}
      Err(error) => return Err(error)
    }

    let ticket = {kind: "ticket", version: 2, ref: Ref(repo: records.project.repo, id:), title: title, state: "open"}
    let encoded = json.encode(ticket)?
    let content = bytes.from_text(encoded + "\n")
    if content.len() > MAX_RECORD_BYTES {
      return Err(WorkError.Invalid("record exceeds 64 KiB"))
    }

    # Stage outside records so a killed writer cannot leave a partial catalog.
    let stage = root.tempdir(prefix: ".capture-")?
    defer { stage.close() }
    stage.write(p"ticket", content)
    stage.fsync(p"ticket", durability: .Full)
    let staged = fp"{stage.host_path()?.name()}/ticket".require(RelPath)?
    root.rename(from: staged, to: file, replace: false)
    records_root.fsync(p".", durability: .Full)
    print ${encoded}
    return
  }

  Err(WorkError.Invalid("could not allocate a unique ticket ID"))
}

proc main() {
  let command = if ! args.is_empty() { args[0] } else { "" }
  return capture() when command == "capture"
  let showing = command == "show"
  let source_at = if showing { 2 } else { 1 }
  let supplied = command in ["snapshot-v2", "ready", "show"] and args.len() > source_at and args[source_at] == "--source"
  let compact = command == "snapshot-v2" or supplied
  let primary = if supplied { source_at + 3 } else { source_at }
  if command not in ["validate", "snapshot", "snapshot-v2", "ready", "show"] or args.len() <= primary
    or (showing and ! is_ticket(args[1])) {
    return Err(WorkError.Usage(USAGE))
  }

  let source = if supplied { SourcePin(repo: args[source_at + 1], revision: args[source_at + 2]) } else { null }
  var catalogs: Map[Records] = {}
  var root = ""
  for argument in args[primary..args.len()] {
    let directory = fs.open_root(fp"{argument}") ?? {
      return Err(WorkError.Invalid(f"{argument}: {.message}"))
    }
    defer { directory.close() }
    let records = load(directory, compact, if root == "" { source } else { null }) ?? {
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
  if command == "ready" {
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
