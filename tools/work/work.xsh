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

type TicketFile = {path: Str, sha256: Str}

type AcceptRequest = {ref: Ref, expected_sha256: Str, scope: List[Str], acceptance: Acceptance}

type PriorTicket = {ref: Ref, catalog_revision: Str, path: Str, sha256: Str}

type AcceptPlan = {outcome: Str, prior: PriorTicket, proposed: Ticket?}

type Records = {
  project: Project,
  campaigns: Map[Campaign],
  gates: Map[Gate],
  tickets: Map[Ticket],
  evidence: Map[Evidence],
  fixture_proof: Evidence?,
  captured: TicketFile?,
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
  usage: WORK_XSH=/absolute/verified/xsh tools/work/work (validate|snapshot|ready) DIR [DEP-DIR...]
         WORK_XSH=/absolute/verified/xsh tools/work/work snapshot-v2 [--source REPO REVISION [--fixture-proof GIT-DIR COMMIT]] DIR [DEP-DIR...]
         WORK_XSH=/absolute/verified/xsh tools/work/work historical-fixture GIT-DIR SOURCE-COMMIT CLOSE-COMMIT CATALOG-COMMIT
         WORK_XSH=/absolute/verified/xsh tools/work/work show ID DIR [DEP-DIR...]
         WORK_XSH=/absolute/verified/xsh tools/work/work propose-accept REQUEST DIR [DEP-DIR...]
  """

const CHECK_PATH = "tools/work/fixture-check.txt"
const FIXTURE_TICKET = "tickets/WRK-1.json"
const CHECK_TEXT = b"everyday-fixture-check-v1\n"
const CHECK_TARGET = "linux-x86-64"
const CHECK_TOOL = "fixture-check@1"
const DRAFT_CAMPAIGN = "fixture-draft"
const DRAFT_GATE = "linux-fixture"
const FIXTURE_REF = Ref(repo: "fixture/usr", id: "WRK-1")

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

pure fixture_gate() -> Gate {
  Gate(kind: "gate", version: 1, id: DRAFT_GATE, scope: [CHECK_PATH], targets: [CHECK_TARGET], tool: CHECK_TOOL)
}

pure fixture_evidence(ref: Ref, revision: Str, input: Bytes) -> Result[Evidence, Error] {
  return Err(WorkError.Invalid("registered inert check did not pass on the committed input")) when input != CHECK_TEXT
  Ok(fixture_receipt(ref, revision, input.sha256().hex()))
}

pure fixture_receipt(ref: Ref, revision: Str, digest: Str) -> Evidence {
  Evidence(
    kind: "evidence",
    version: 1,
    id: ref.id.lower(),
    ticket: ref,
    gate: DRAFT_GATE,
    source_revision: revision,
    input_digest: digest,
    scope: [CHECK_PATH],
    target: CHECK_TARGET,
    tool: CHECK_TOOL,
    result: "pass",
    reference: f"sha256:{digest}",
  )
}

proc fixture_git(directory: Str, arguments: List[Str]) -> Result[Bytes, Error] {
  let git_dir = f"--git-dir={directory}"
  let result = run.capture --bytes --timeout=3s (
    /usr/bin/env
    -i
    PATH=/usr/bin:/bin
    GIT_CONFIG_NOSYSTEM=1
    GIT_CONFIG_GLOBAL=/dev/null
    GIT_GRAFT_FILE=/dev/null
    GIT_SHALLOW_FILE=/dev/null
    GIT_OPTIONAL_LOCKS=0
    GIT_NO_LAZY_FETCH=1
    "GIT_ALLOW_PROTOCOL="
    /usr/bin/git
    --no-replace-objects
    $git_dir
    @arguments
    < /dev/null
  )
  if ! result.status.ok { return Err(WorkError.Invalid("cannot read the independently selected Git fixture")) }
  Ok(result.stdout)
}

proc fixture_blob(directory: Str, revision: Str, member: Str, maximum: Int) -> Result[Bytes, Error] {
  let tree = fixture_git(directory, ["ls-tree", revision, "--", member])?
  let parts = (tree as Str).trim().split("\t")
  if parts.len() != 2 or parts[1] != member or ! matches(parts[0], "^100644 blob [0-9a-f]{40}$") {
    return Err(WorkError.Invalid("unknown registered fixture artifact"))
  }

  let object = f"{revision}:{member}"
  let size = fixture_git(directory, ["cat-file", "-s", object])?
  if (size as Str).trim().parse_int_decimal()? > maximum {
    return Err(WorkError.Invalid("registered fixture artifact is too large"))
  }

  fixture_git(directory, ["cat-file", "blob", object])
}

proc fixture_commit(directory: Str, revision: Str) {
  let commit = fixture_git(directory, ["rev-parse", "--verify", "--end-of-options", revision + "^{commit}"]) ?? {
    return Err(WorkError.Invalid(f"fixture pin does not identify an exact commit: {.message}"))
  }
  if commit != bytes.from_text(revision + "\n") {
    return Err(WorkError.Invalid("fixture pin does not identify an exact commit"))
  }

  Ok()
}

proc fixture_open_input(directory: Str, revision: Str) -> Result[Bytes, Error] {
  let seed_bytes = fixture_blob(directory, revision, FIXTURE_TICKET, 1024)?
  let seed_fields = json.decode(seed_bytes as Str)?.require(Map[Any])?
  let seed = compact_record(seed_fields, FIXTURE_REF.repo, extended: false)?
  if seed.ref != FIXTURE_REF or seed.state != "open" or seed.scope != [CHECK_PATH] {
    return Err(WorkError.Invalid("source does not contain the registered open fixture ticket"))
  }

  fixture_blob(directory, revision, CHECK_PATH, 26)
}

proc check_fixture_proof(directory: Str, revision: Str) -> Result[Evidence, Error] {
  if ! directory.starts_with("/") or ! is_revision(revision) {
    return Err(WorkError.Invalid("fixture proof requires an absolute Git directory and exact source commit"))
  }

  let platform = run.capture --text --timeout=3s /usr/bin/uname -sm
  if ! platform.status.ok or platform.stdout != "Linux x86_64\n" {
    return Err(WorkError.Invalid("the inert check targets Linux x86-64"))
  }

  fixture_commit(directory, revision)
  fixture_evidence(FIXTURE_REF, revision, fixture_open_input(directory, revision)?)
}

proc historical_fixture() {
  if args.len() != 5 or "--requalify" in args {
    return Err(
      WorkError.Usage(
        "historical-fixture requires Git directory, source, reviewed close and catalog commit; fresh requalification needs new evidence",
      ),
    )
  }

  let directory = args[1]
  let source = args[2]
  let close = args[3]
  let catalog = args[4]
  if ! directory.starts_with("/") or ! is_revision(source) or ! is_revision(close) or ! is_revision(catalog) {
    return Err(WorkError.Invalid("historical fixture requires an absolute Git directory and exact commit pins"))
  }

  fixture_commit(directory, catalog)
  let parents = fixture_git(directory, ["rev-list", "--parents", "-n", "1", close])?
  if parents != bytes.from_text(f"{close} {source}\n") {
    return Err(WorkError.Invalid("reviewed fixture close must have the pinned source as its sole parent"))
  }

  let changed = fixture_git(directory, ["diff-tree", "--no-commit-id", "--no-renames", "--name-only", "-r", close])?
  if changed != bytes.from_text(FIXTURE_TICKET + "\n") {
    return Err(WorkError.Invalid("reviewed fixture close must change only the canonical ticket"))
  }

  if fixture_git(directory, ["merge-base", "--is-ancestor", close, catalog]) is Err(_) {
    return Err(WorkError.Invalid("fixture catalog does not descend from the reviewed close"))
  }

  let drift = fixture_git(
    directory,
    [
      "rev-list",
      "--full-history",
      "--max-count=1",
      f"{close}..{catalog}",
      "--",
      FIXTURE_TICKET,
      CHECK_PATH,
    ],
  )?
  if ! drift.is_empty() {
    return Err(WorkError.Invalid("canonical ticket or locked input changed after the reviewed close"))
  }

  let locked_input = fixture_open_input(directory, source)?
  let reviewed_ticket = fixture_blob(directory, close, FIXTURE_TICKET, 65536)?
  let repo = FIXTURE_REF.repo
  let reviewed = compact_record(json.decode(reviewed_ticket as Str)?.require()?, repo, extended: true)?
  guard let receipt = reviewed.proof else {
    return Err(WorkError.Invalid("reviewed fixture close has no acceptance receipt"))
  }
  if receipt != fixture_receipt(FIXTURE_REF, source, locked_input.sha256().hex()) {
    return Err(WorkError.Invalid("compact receipt or scope differs from verified fixture evidence"))
  }

  let project = Project(kind: "project", version: 1, repo:, revision: catalog, capabilities: [])
  var tickets: Map[Ticket] = {}
  let listing = fixture_git(directory, ["ls-tree", "--name-only", catalog, "--", "tickets/"])?
  let members = (listing as Str).trim().split("\n")
  return Err(WorkError.Invalid("invalid historical fixture catalog size")) when members.len() > 1024
  for member in members {
    guard matches(member, "^tickets/[A-Z]{3,4}-[1-9][0-9]*\\.json$") else {
      return Err(WorkError.Invalid("unexpected historical fixture catalog entry"))
    }

    let blob = fixture_blob(directory, catalog, member, 65536)?
    let fields = json.decode(blob as Str)?.require(Map[Any])?
    let draft = compact_record(fields, repo, extended: true)?
    if member != f"tickets/{draft.ref.id}.json" {
      return Err(WorkError.Invalid("fixture ticket identity does not match its canonical Git path"))
    }

    if member == FIXTURE_TICKET and blob != reviewed_ticket {
      return Err(WorkError.Invalid("canonical ticket differs from the reviewed close"))
    }

    tickets = tickets.set(draft.ref.id, compact_ticket(draft, receipt)?)
  }

  let records = Records(
    project:,
    campaigns: {},
    gates: {},
    tickets:,
    evidence: {},
    fixture_proof: receipt,
    captured: null,
  )
  let done = resolve({[repo]: records})?
  if ! done.get(reference_key(FIXTURE_REF))?.accepted {
    return Err(WorkError.Invalid("reviewed fixture close does not qualify as accepted"))
  }

  print ${json.encode({
    authority: "none",
    historical_acceptance: {
      close_revision: close,
      ticket_sha256: reviewed_ticket.sha256().hex(),
      receipt: receipt,
    },
    fresh_evidence: "unavailable",
    snapshot: Snapshot(
      schema: "work-snapshot/2",
      repo:,
      revision: catalog,
      tickets: [
        entry.row
        for entry in done.values()
      ],
    ),
  })?}
  Ok()
}

proc add_record(
  root: FsRoot,
  location: RelPath,
  records: Records,
  capture: Str?,
  compact: Bool,
) -> Result[Records, Error] {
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
      let ticket = if version == 2 {
        compact_ticket(compact_record(fields, records.project.repo, extended: true)?, records.fixture_proof)?
      } else {
        ticket_record(raw, records.project)?
      }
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

  Ok({...records, campaigns: campaigns, gates: gates, tickets: tickets, evidence: evidence, captured: captured})
}

proc load(
  directory: Path,
  capture: Str?,
  compact: Bool,
  source: SourcePin?,
  fixture_proof: Evidence?,
) -> Result[Records, Error] {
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

  var records = Records(project:, campaigns: {}, gates: {}, tickets: {}, evidence: {}, fixture_proof:, captured: null)
  for location in listed.children {
    continue when location.name() == "project.json"
    if ! location.name().ends_with(".json") { return Err(WorkError.Invalid(f"unexpected record entry {location}")) }
    records = add_record(root, location, records, capture, compact) ?? {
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
      let found: Evidence? = if ticket.version == 2 {
        records.fixture_proof
      } else if let Ok(receipt) = records.evidence.get(id) {
        receipt
      } else {
        null
      }
      if let receipt = found {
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
    let found: Gate? = if ticket.version == 2 and ticket.acceptance != null and id == DRAFT_GATE {
      fixture_gate()
    } else if let Ok(gate) = records.gates.get(id) {
      gate
    } else {
      null
    }
    if let gate = found {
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

proc read_accept_request(location: Path) -> Result[AcceptRequest, Error] {
  let parent = location.parent()
  let root = fs.open_root(if parent.bytes().is_empty() { p"." } else { parent })?
  let name = fp"{location.name()}".require(RelPath)?
  let contents = read_bytes(root, name)?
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
  return Err(WorkError.Invalid("compact tickets are query-only")) when ticket.version != 1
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

# The locally scoped fixture experiment is independent of the v1 wire.
type DraftTicket = {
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

type DraftInput = {ticket: DraftTicket, sha256: Str}

proc compact_record(fields: Map[Any], repo: Str, extended: Bool) -> Result[DraftTicket, Error] {
  let base = ["kind", "version", "ref", "title", "state", "scope", "resolution", "proof"]
  let keys = if extended {
    [@base, "campaign", "priority", "gate_ids", "depends_on", "capabilities"]
  } else {
    base
  }
  if ! [key for key in fields.keys() if key not in keys].is_empty() {
    return Err(WorkError.Invalid("unexpected compact ticket field"))
  }

  let ticket = DraftTicket(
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

  Err(
    WorkError.Invalid(
      if extended {
        "invalid compact ticket state or proof"
      } else {
        "invalid fixture ticket state or proof"
      },
    ),
  )
}

pure compact_ticket(draft: DraftTicket, proof: Evidence?) -> Result[Ticket, Error] {
  let acceptance = if let submitted = draft.proof {
    guard let verified = proof else {
      return Err(WorkError.Invalid("compact accepted tickets require an independently locked claim"))
    }
    if draft.ref != verified.ticket or draft.scope != verified.scope or submitted != verified
      or draft.gate_ids not in [[], [DRAFT_GATE]] {
      return Err(WorkError.Invalid("compact receipt or scope differs from verified fixture evidence"))
    }

    Acceptance(
      source_revision: verified.source_revision,
      input_digest: verified.input_digest,
      evidence_ids: [verified.id],
    )
  } else {
    null
  }

  Ok(
    Ticket(
      kind: draft.kind,
      version: draft.version,
      ref: draft.ref,
      campaign: draft.campaign,
      title: draft.title,
      priority: draft.priority,
      state: draft.state,
      resolution: draft.resolution,
      scope: draft.scope ?? [],
      gate_ids: if acceptance != null {
        [DRAFT_GATE]
      } else {
        draft.gate_ids
      },
      depends_on: draft.depends_on,
      capabilities: draft.capabilities,
      acceptance:,
    ),
  )
}

proc draft_read(root: FsRoot, repo: Str) -> Result[Map[DraftInput], Error] {
  let listed = root.children(p"tickets", max_entries: 1024)?
  return Err(WorkError.Invalid("cannot list fixture tickets")) when ! listed.enumeration_succeeded or listed.state != "complete"
  var tickets: Map[DraftInput] = {}
  for location in listed.children {
    guard location.name().ends_with(".json") else { continue }
    let content = read_bytes(root, location)?
    let fields = json.decode(content as Str)?.require(Map[Any])?
    let ticket = compact_record(fields, repo, extended: false)?
    let id = ticket.ref.id
    if location.name() != f"{id}.json" or id in tickets {
      return Err(WorkError.Invalid(f"invalid or duplicate fixture ticket identity: {location}"))
    }

    if ticket.scope != null and ticket.scope != [CHECK_PATH] {
      return Err(WorkError.Invalid(f"unsupported fixture scope: {id}"))
    }

    if ticket.state == "open" and ticket.resolution == null and ticket.proof == null {
      tickets = tickets.set(id, DraftInput(ticket:, sha256: content.sha256().hex()))
    } else if ticket.state == "closed" and ticket.resolution == "accepted" and ticket.scope != null and ticket.proof != null {
      tickets = tickets.set(id, DraftInput(ticket:, sha256: content.sha256().hex()))
    } else {
      return Err(WorkError.Invalid(f"invalid fixture ticket state or proof: {id}"))
    }
  }

  Ok(tickets)
}

proc draft_records(inputs: Map[DraftInput], repo: Str, revision: Str, captured: TicketFile?) -> Result[Records, Error] {
  let project = Project(kind: "project", version: 1, repo:, revision:, capabilities: [])
  let campaign = Campaign(
    kind: "campaign",
    version: 1,
    id: DRAFT_CAMPAIGN,
    objective: "Resolve the disposable fixture",
    disposition: "active",
    scope: [CHECK_PATH],
    required_tickets: [],
    gate_ids: [],
  )
  let gate = fixture_gate()
  var tickets: Map[Ticket] = {}
  var evidence: Map[Evidence] = {}
  for input in inputs.values() {
    let draft = input.ticket
    guard let scope = draft.scope else { continue }
    var acceptance: Acceptance? = null
    if let proof = draft.proof {
      let receipt = evidence_record(proof, project)?
      if receipt.id != draft.ref.id.lower() or receipt.input_digest != CHECK_TEXT.sha256().hex()
        or receipt.reference != f"sha256:{receipt.input_digest}" {
        return Err(WorkError.Invalid("unverified fixture receipt"))
      }

      acceptance = Acceptance(
        source_revision: receipt.source_revision,
        input_digest: receipt.input_digest,
        evidence_ids: [receipt.id],
      )
      evidence = evidence.set(receipt.id, receipt)
    }

    let ticket = Ticket(
      kind: "ticket",
      version: 1,
      ref: draft.ref,
      campaign: DRAFT_CAMPAIGN,
      title: draft.title,
      priority: "P2",
      state: draft.state,
      resolution: draft.resolution,
      scope:,
      gate_ids: [DRAFT_GATE],
      depends_on: [],
      capabilities: [],
      acceptance:,
    )
    tickets = tickets.set(draft.ref.id, ticket)
  }

  Ok(
    Records(
      project:,
      campaigns: {[DRAFT_CAMPAIGN]: campaign},
      gates: {[DRAFT_GATE]: gate},
      tickets:,
      evidence:,
      fixture_proof: null,
      captured:,
    ),
  )
}

proc draft_capture(root: FsRoot, repo: Str, title: Str, lock_path: Path) {
  return Err(WorkError.Invalid("expected a nonempty single-line title")) when ! is_text(title)
  let lock = fs.lock(lock_path)?
  let inputs = draft_read(root, repo)?
  # Encode 96 random bits as decimal groups to retain the reader's ticket ID syntax.
  for _ in range(8) {
    let nonce = random.bytes(12)?
    var id = "WRK-1"
    for index in range(12) {
      let byte = (nonce.byte_at(index) ?? 0) + 1000
      id += f"{byte}"[1..4]
    }

    guard id not in inputs else { continue }
    let file = fp"tickets/{id}.json".require(RelPath)?
    guard root.stat(file, follow_symlinks: false) is Err(is NotFound) else { continue }
    let ticket = {kind: "ticket", version: 2, ref: Ref(repo:, id:), title: title, state: "open"}
    root.write_atomic(file, json.encode(ticket, pretty: true)? + "\n", replace: "regular_or_absent")
    fs.unlock(lock)
    print ${json.encode(ticket)?}
    return
  }

  Err(WorkError.Invalid("could not allocate a unique fixture ticket ID"))
}

proc draft_triage(root: FsRoot, repo: Str, revision: Str) {
  let inputs = draft_read(root, repo)?
  let records = draft_records(inputs, repo, revision, null)?
  let done = resolve({[repo.lower()]: records})?
  let rows = [
    {
      ref: input.ticket.ref,
      title: input.ticket.title,
      state: input.ticket.state,
      status: if let Ok(found) = done.get(reference_key(input.ticket.ref)) {
        found.row.readiness.status
      } else {
        "untriaged"
      },
    }
    for input in inputs.values()
  ]
  print ${json.encode(rows)?}
  Ok()
}

proc draft_close(
  root: FsRoot,
  repo: Str,
  revision: Str,
  committed_sha: Str,
  lock_path: Path,
  head_file: Path,
  id: Str,
) {
  return Err(WorkError.Invalid("invalid fixture ticket ID")) unless is_ticket(id)
  let inputs = draft_read(root, repo)?
  let current = inputs.get(id)?
  guard let scope = current.ticket.scope else { return Err(WorkError.Invalid("ticket is untriaged")) }
  return Err(WorkError.Invalid("ticket is already closed")) when current.ticket.state != "open"
  let file = fp"tickets/{id}.json".require(RelPath)?
  let input = read_bytes(root, p"tools/work/fixture-check.txt")?
  let proof = fixture_evidence(current.ticket.ref, revision, input)?
  if proof.input_digest != committed_sha {
    return Err(WorkError.Invalid("registered inert check did not pass on the committed input"))
  }

  let records = draft_records(inputs, repo, revision, TicketFile(path: file.name(), sha256: current.sha256))?
  let checked = {...records, evidence: records.evidence.set(proof.id, proof)}
  let catalogs = {[repo.lower()]: checked}
  let done = resolve(catalogs)?
  let request = AcceptRequest(
    ref: current.ticket.ref,
    expected_sha256: current.sha256,
    scope:,
    acceptance: Acceptance(source_revision: revision, input_digest: proof.input_digest, evidence_ids: [proof.id]),
  )
  let plan = acceptance_plan(request, checked, catalogs, done)?
  guard let proposed = plan.proposed else { return Err(WorkError.Invalid("expected one changed ticket")) }
  let replacement = {
    kind: "ticket",
    version: 2,
    ref: proposed.ref,
    title: proposed.title,
    state: proposed.state,
    scope: proposed.scope,
    resolution: proposed.resolution,
    proof: proof,
  }
  let lock = fs.lock(lock_path)?
  if read_bytes(root, file)?.sha256().hex() != plan.prior.sha256 {
    return Err(WorkError.Invalid("stale record fingerprint"))
  }

  if head_file.read_text()? != revision + "\n" or read_bytes(root, p"tools/work/fixture-check.txt")? != input {
    return Err(WorkError.Invalid("stale fixture source"))
  }

  root.write_atomic(file, json.encode(replacement, pretty: true)? + "\n", replace: "regular_or_absent")
  fs.unlock(lock)
  print ${json.encode(replacement)?}
  Ok()
}

proc draft_everyday() {
  const help = "usage: everyday/work capture TITLE | triage | close ID (disposable fixture only)"
  return Err(WorkError.Usage(help)) when args.len() not in [6, 7]
  let gitdir = fp"{args[1]}"
  let repo = args[2]
  let revision = args[3]
  let committed_sha = args[4]
  let action = args[5]
  let head_file = fp"{gitdir}/HEAD"
  let root = fs.open_root(p".")?
  let link = read_bytes(root, p".git")? as Str
  if repo != "fixture/usr" or ! is_revision(revision) or committed_sha != CHECK_TEXT.sha256().hex()
    or link != f"gitdir: {gitdir}\n" or head_file.read_text()? != revision + "\n" {
    return Err(WorkError.Invalid("expected the detached inert fixture"))
  }

  let lock_path = fp"{gitdir}/work-everyday.lock"
  return draft_triage(root, repo, revision) when action == "triage" and args.len() == 6
  if action == "capture" and args.len() == 7 { return draft_capture(root, repo, args[6], lock_path) }
  if action == "close" and args.len() == 7 {
    return draft_close(root, repo, revision, committed_sha, lock_path, head_file, args[6])
  }

  Err(WorkError.Usage(help))
}

proc main() {
  let command = if ! args.is_empty() { args[0] } else { "" }
  return draft_everyday() when command == "draft-everyday"
  return historical_fixture() when command == "historical-fixture"
  let showing = command == "show"
  let proposing = command == "propose-accept"
  let compact = command == "snapshot-v2"
  let supplied = compact and args.len() > 1 and args[1] == "--source"
  let checked = supplied and args.len() > 4 and args[4] == "--fixture-proof"
  let primary = if checked { 7 } else if supplied { 4 } else if showing or proposing { 2 } else { 1 }
  if command not in ["validate", "snapshot", "snapshot-v2", "ready", "show", "propose-accept"] or args.len() <= primary
    or (showing and ! is_ticket(args[1])) {
    return Err(WorkError.Usage(USAGE))
  }

  let request = if proposing { read_accept_request(fp"{args[1]}")? } else { null }
  let source = if supplied { SourcePin(repo: args[2], revision: args[3]) } else { null }
  let fixture_proof = if checked {
    guard args[2] == FIXTURE_REF.repo else {
      return Err(WorkError.Invalid("fixture proof is limited to fixture/usr"))
    }
    check_fixture_proof(args[5], args[6])?
  } else {
    null
  }
  var catalogs: Map[Records] = {}
  var root = ""
  for argument in args[primary..args.len()] {
    let capture = if let selected = request { selected.ref.id } else { null }
    let records = load(
      fp"{argument}",
      if root == "" {
        capture
      } else {
        null
      },
      compact,
      if root == "" {
        source
      } else {
        null
      },
      if root == "" {
        fixture_proof
      } else {
        null
      },
    ) ?? {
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
