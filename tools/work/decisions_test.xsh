##! Exercise decision inspection and unauthorized answer controls.

type Projection = {schema: Str, repo: Str, revision: Str, decisions: List[Decision]}
type Decision = {id: Str, status: Str, fingerprint: Str}
type Proposal = {schema: Str, authority: Str, id: Str, option: Str, fingerprint: Str}
type GateReason = {code: Str, decision_id: Str?, fingerprint: Str?}
type TicketReadiness = {status: Str, reasons: List[GateReason]}
type TicketRow = {readiness: TicketReadiness}
type TicketSnapshot = {schema: Str, tickets: List[TicketRow]}

let revision = "1111111111111111111111111111111111111111"
let launcher = p"tools/work/work"
let fixture = p"tools/work/decisions/fixture.json".read_text()?

tempdir dir {
  let file = dir / "decision.json"
  file.write(fixture)?
  let query = run.capture --text $launcher decisions $dir --source fixture/usr $revision
  assert query.status.ok
  let snapshot = json.decode(query.stdout)?.require(Projection)?
  assert snapshot.schema == "work-decisions/1"
  assert snapshot.decisions.len() == 1
  assert snapshot.decisions[0].status == "answerable-now"
  let answer = run.capture --text $launcher decision answer $dir WRK-1/limits small --source fixture/usr $revision
  assert answer.status.ok
  let proposal = json.decode(answer.stdout)?.require(Proposal)?
  assert proposal.schema == "work-answer-proposal/1" and proposal.authority == "none"
  assert proposal.fingerprint == snapshot.decisions[0].fingerprint
  let bad_option = run.capture --text $launcher decision answer $dir WRK-1/limits absent --source fixture/usr $revision
  assert ! bad_option.status.ok and bad_option.stdout == ""
  let duplicate = dir / "duplicate.json"
  duplicate.write(fixture)?
  let repeated = run.capture --text $launcher decisions $dir --source fixture/usr $revision
  assert ! repeated.status.ok and repeated.stdout == ""
  duplicate.remove()?
  file.write(fixture.replace("\"status\":\"ready\"", with: "\"status\":\"pending\""))?
  let waiting = run.capture --text $launcher decisions $dir --source fixture/usr $revision
  assert waiting.status.ok
  assert json.decode(waiting.stdout)?.require(Projection)?.decisions[0].status == "waiting-on-evidence"
  let refused = run.capture --text $launcher decision answer $dir WRK-1/limits small --source fixture/usr $revision
  assert ! refused.status.ok and refused.stdout == ""
  file.write(fixture.replace("\"answers\":[]", with: "\"answers\":[\"approved\"]"))?
  let forged = run.capture --text $launcher decisions $dir --source fixture/usr $revision
  assert ! forged.status.ok and forged.stdout == ""
  file.write(fixture.replace("\"prerequisites\":[]", with: "\"prerequisites\":[\"WRK-1/limits\"]"))?
  let cycle = run.capture --text $launcher decisions $dir --source fixture/usr $revision
  assert ! cycle.status.ok and cycle.stdout == ""
  file.write(fixture.replace("\"prerequisites\":[]", with: "\"prerequisites\":[\"WRK-2/absent\"]"))?
  let missing = run.capture --text $launcher decisions $dir --source fixture/usr $revision
  assert ! missing.status.ok and missing.stdout == ""
}

tempdir dir {
  let tickets = dir / "tickets"
  let decisions = dir / "decisions"
  tickets.mkdir()?
  decisions.mkdir()?
  let base = p"tools/work/compact/standalone/WRK-1.json".read_text()?
  let record = base.replace("\"version\": 2", with: "\"decision_ids\": [\"WRK-1/limits\",\"WRK-1/other\"], \"depends_on\": [{\"repo\":\"fixture/usr\",\"id\":\"WRK-2\"}], \"version\": 2")
  (tickets / "ticket.json").write(record)?
  (decisions / "first.json").write(fixture)?
  (decisions / "second.json").write(fixture.replace("WRK-1/limits", with: "WRK-1/other"))?
  let snapshot = run.capture --text $launcher snapshot-v2 --source fixture/usr $revision $tickets --decisions $decisions
  assert snapshot.status.ok
  let parsed = json.decode(snapshot.stdout)?.require(TicketSnapshot)?
  assert parsed.schema == "work-snapshot/3" and parsed.tickets[0].readiness.status == "blocked"
  let reasons = parsed.tickets[0].readiness.reasons
  assert [reason.code for reason in reasons] == ["owner-decision", "owner-decision", "dependency-missing"]
  assert reasons[0].decision_id == "WRK-1/limits" and reasons[1].decision_id == "WRK-1/other"
  assert reasons[0].fingerprint == "cf589a832d24b1b2e29373e7a1f3ff6ef650d31de559a5e2448ec458d7925b05"
  assert reasons[2].decision_id == null
  (decisions / "first.json").write(fixture.replace("\"status\":\"ready\"", with: "\"status\":\"pending\""))?
  (decisions / "second.json").write(fixture.replace("WRK-1/limits", with: "WRK-1/other").replace("\"kind\":\"decision\"", with: "\"kind\":\"action\""))?
  let pending = run.capture --text $launcher snapshot-v2 --source fixture/usr $revision $tickets --decisions $decisions
  assert pending.status.ok
  let pending_reasons = json.decode(pending.stdout)?.require(TicketSnapshot)?.tickets[0].readiness.reasons
  assert [reason.code for reason in pending_reasons] == ["owner-evidence", "owner-action", "dependency-missing"]
  (decisions / "second.json").write(fixture.replace("WRK-1/limits", with: "WRK-1/other").replace("\"kind\":\"decision\"", with: "\"kind\":\"hold\""))?
  let hold = run.capture --text $launcher snapshot-v2 --source fixture/usr $revision $tickets --decisions $decisions
  assert hold.status.ok
  assert json.decode(hold.stdout)?.require(TicketSnapshot)?.tickets[0].readiness.reasons[1].code == "owner-hold"
  let omitted = run.capture --text $launcher snapshot-v2 --source fixture/usr $revision $tickets
  assert omitted.status.ok
  let blocked = json.decode(omitted.stdout)?.require(TicketSnapshot)?
  assert blocked.tickets[0].readiness.status == "blocked"
  (decisions / "second.json").remove()?
  let absent = run.capture --text $launcher snapshot-v2 --source fixture/usr $revision $tickets --decisions $decisions
  assert absent.status.ok
  let absent_rows = json.decode(absent.stdout)?.require(TicketSnapshot)?
  assert absent_rows.tickets[0].readiness.reasons[1].code == "owner-decision-missing"
  (decisions / "first.json").write(fixture.replace("\"id\":\"WRK-1\"", with: "\"id\":\"WRK-9\""))?
  let wrong_scope = run.capture --text $launcher snapshot-v2 --source fixture/usr $revision $tickets --decisions $decisions
  assert wrong_scope.status.ok
  let scoped = json.decode(wrong_scope.stdout)?.require(TicketSnapshot)?
  assert scoped.tickets[0].readiness.reasons[0].code == "owner-decision-scope"
  (decisions / "first.json").remove()?
  let empty = run.capture --text $launcher snapshot-v2 --source fixture/usr $revision $tickets --decisions $decisions
  assert ! empty.status.ok and empty.stdout == ""
}
