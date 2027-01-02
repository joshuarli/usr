##! Exercise decision inspection and unauthorized answer controls.

type AnswerEntry = {option: Str, text: Str, at: Str, revision: Str, fingerprint: Str, previous: Str, signature: Str}
type Projection = {schema: Str, repo: Str, revision: Str, decisions: List[Decision]}
type Decision = {id: Str, status: Str, fingerprint: Str, answers: List[AnswerEntry]}
type Proposal = {schema: Str, authority: Str, id: Str, option: Str, fingerprint: Str}
type GateReason = {code: Str, decision_id: Str?, fingerprint: Str?}
type TicketReadiness = {status: Str, reasons: List[GateReason]}
type TicketRow = {readiness: TicketReadiness}
type TicketSnapshot = {schema: Str, tickets: List[TicketRow]}

let revision = "1111111111111111111111111111111111111111"
let launcher = p"tools/work/work"
let fixture = p"tools/work/decisions/fixture.json".read_text()?

proc answer_json(at: Str, fingerprint: Str, option: Str, previous: Str, revision: Str, signature: Str, text: Str) -> Str {
  "{\"at\":\"" + at + "\",\"fingerprint\":\"" + fingerprint + "\",\"option\":\"" + option
    + "\",\"previous\":\"" + previous + "\",\"revision\":\"" + revision + "\",\"signature\":\""
    + signature + "\",\"text\":\"" + text + "\"}"
}

proc with_answers(base: Str, answers: List[Str]) -> Str {
  base.replace("\"answers\":[]", with: "\"answers\":[" + answers.join(",") + "]")
}

proc signed_answer(launcher: Path, revision: Str, decisions: Path, id: Str, option: Str, key: Path, text: Str, at: Str, previous: Str?, authority: Path?) -> Str {
  var extra: List[Str] = []
  if let value = previous { extra += ["--previous", value] }
  if let value = authority { extra += ["--authority", value.display()] }
  let result = run.capture --text $launcher answer sign $decisions $id $option --source fixture/usr $revision --text $text --at $at --key $key.display() @extra
  assert result.status.ok
  result.stdout.trim()
}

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
  assert file.read_text()? == fixture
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

tempdir dir {
  let secret_hex = "0101010101010101010101010101010101010101010101010101010101010101"
  let public_hex = "046ff03b949241ce1dadd43519e6960e0a85b41a69a05c328103aa2bce1594ca163c4f753a55bf01dc53f6c0b0c7eee78b40c6ff7d25a96e2282b989cef71c144a"
  let authority_fingerprint = "70af69a2f16d56311b24b27571bfdaa7d31667380458494fe0075e6ea1292dd5"
  let provenance = "owner direction STUF-285/authority (test fixture)"
  let fixed_signature = "304502205df049cf597d0010af0af31512d0ac00a4472e8397b47e77e3785a73898750bc022100f3b2c663d532d1525f40652d06221db52f58781d19876aac1f46528c363e2bf7"
  let first_answer_hash = "abb547b364e4f5a192e8232ae5ba1ffce87f97c70e481278173d03f50af59ae6"
  let fixed_fingerprint = "cf589a832d24b1b2e29373e7a1f3ff6ef650d31de559a5e2448ec458d7925b05"
  let authority_json = "{\"version\":1,\"schema\":\"work-authority/1\",\"key\":\"p256\",\"public_key\":\"" + public_hex + "\",\"fingerprint\":\"" + authority_fingerprint + "\",\"provenance\":\"" + provenance + "\"}"
  let decisions = dir / "decisions"
  decisions.mkdir()?
  let key = dir / "owner.key"
  key.write(secret_hex + "\n")?
  let authority = dir / "authority.json"
  authority.write(authority_json)?
  let record = decisions / "decision.json"
  let tickets = dir / "tickets"
  tickets.mkdir()?
  let ticket = tickets / "ticket.json"
  let base = p"tools/work/compact/standalone/WRK-1.json".read_text()?
  let ticket_only = base.replace("\"version\": 2", with: "\"decision_ids\": [\"WRK-1/limits\"], \"version\": 2")
  ticket.write(ticket_only)?

  record.write(fixture)?
  let proposal_run = run.capture --text $launcher decision answer $decisions WRK-1/limits small --source fixture/usr $revision
  assert proposal_run.status.ok
  assert record.read_text()? == fixture
  let unknown_option = run.capture --text $launcher answer sign $decisions WRK-1/limits absent --source fixture/usr $revision --text approved --at 2027-01-01T00:00:00Z --key $key.display()
  assert ! unknown_option.status.ok and unknown_option.stdout == ""
  record.write(fixture.replace("\"status\":\"ready\"", with: "\"status\":\"pending\""))?
  let waiting_sign = run.capture --text $launcher answer sign $decisions WRK-1/limits small --source fixture/usr $revision --text approved --at 2027-01-01T00:00:00Z --key $key.display()
  assert ! waiting_sign.status.ok and waiting_sign.stdout == ""
  record.write(fixture)?

  let generated = signed_answer(launcher, revision, decisions, "WRK-1/limits", "small", key, "approved", "2027-01-01T00:00:00Z", null, null)
  assert record.read_text()? == fixture
  let entry = json.decode(generated)?.require_exact(AnswerEntry)?
  assert entry.option == "small" and entry.text == "approved" and entry.at == "2027-01-01T00:00:00Z"
  assert entry.revision == revision and entry.fingerprint == fixed_fingerprint and entry.previous == ""
  assert entry.signature.byte_len() >= 16
  assert generated == answer_json(entry.at, entry.fingerprint, entry.option, entry.previous, entry.revision, entry.signature, entry.text)
  record.write(with_answers(fixture, [generated]))?
  let roundtrip = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $authority
  assert roundtrip.status.ok
  let roundtrip_projection = json.decode(roundtrip.stdout)?.require(Projection)?
  assert roundtrip_projection.decisions[0].status == "resolved"
  assert roundtrip_projection.decisions[0].answers.len() == 1
  assert roundtrip_projection.decisions[0].answers[0].signature == entry.signature
  let no_authority = run.capture --text $launcher decisions $decisions --source fixture/usr $revision
  assert ! no_authority.status.ok and no_authority.stdout == ""
  let snapshot_ready = run.capture --text $launcher snapshot-v2 --source fixture/usr $revision $tickets --decisions $decisions --authority $authority
  assert snapshot_ready.status.ok
  let ready_row = json.decode(snapshot_ready.stdout)?.require(TicketSnapshot)?
  assert ready_row.tickets[0].readiness.status == "ready" and ready_row.tickets[0].readiness.reasons.is_empty()
  let no_authority_snapshot = run.capture --text $launcher snapshot-v2 --source fixture/usr $revision $tickets --decisions $decisions
  assert ! no_authority_snapshot.status.ok and no_authority_snapshot.stdout == ""
  let resolved_proposal = run.capture --text $launcher decision answer $decisions WRK-1/limits small --source fixture/usr $revision --authority $authority
  assert ! resolved_proposal.status.ok and resolved_proposal.stdout == ""

  let fixed_answer = answer_json("2027-01-01T00:00:00Z", fixed_fingerprint, "small", "", revision, fixed_signature, "approved")
  assert hash.sha256(bytes.from_text(fixed_answer)).hex() == first_answer_hash
  record.write(with_answers(fixture, [fixed_answer]))?
  let fixed_run = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $authority
  assert fixed_run.status.ok
  let fixed_projection = json.decode(fixed_run.stdout)?.require(Projection)?
  assert fixed_projection.decisions[0].status == "resolved"
  assert fixed_projection.decisions[0].answers[0].signature == fixed_signature

  record.write(fixture.replace("\"answers\":[]", with: "\"answers\":[\"approved\"]"))?
  let plain_with_authority = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $authority
  assert ! plain_with_authority.status.ok and plain_with_authority.stdout == ""
  record.write(fixture.replace("\"answers\":[]", with: "\"answers\":[{\"option\":\"small\"}]"))?
  let malformed = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $authority
  assert ! malformed.status.ok and malformed.stdout == ""

  let bad_signature = fixed_signature.byte_slice(0, length: fixed_signature.byte_len() - 1) + "6"
  let bad_answer = answer_json("2027-01-01T00:00:00Z", fixed_fingerprint, "small", "", revision, bad_signature, "approved")
  record.write(with_answers(fixture, [bad_answer]))?
  let bad_signature_run = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $authority
  assert ! bad_signature_run.status.ok and bad_signature_run.stdout == ""
  let missing_signature = fixed_answer.replace(",\"signature\":\"" + fixed_signature + "\"", with: "")
  assert missing_signature != fixed_answer
  record.write(with_answers(fixture, [missing_signature]))?
  let missing_signature_run = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $authority
  assert ! missing_signature_run.status.ok and missing_signature_run.stdout == ""
  record.write(with_answers(fixture, [fixed_answer.replace(fixed_signature, with: "zz")]))?
  let bad_hex_run = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $authority
  assert ! bad_hex_run.status.ok and bad_hex_run.stdout == ""
  record.write(with_answers(fixture, [fixed_answer.replace("\"option\":\"small\"", with: "\"option\":\"absent\"")]))?
  let option_run = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $authority
  assert ! option_run.status.ok and option_run.stdout == ""

  record.write(fixture)?
  let wrong_previous = signed_answer(launcher, revision, decisions, "WRK-1/limits", "small", key, "approved", "2027-01-01T00:00:00Z", fixed_fingerprint, null)
  record.write(with_answers(fixture, [wrong_previous]))?
  let chain_mismatch = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $authority
  assert ! chain_mismatch.status.ok and chain_mismatch.stdout == ""

  let other_public = crypto.p256_public(bytes.from_text("22222222222222222222222222222222"))?.hex()
  assert other_public != public_hex
  let other_fields: Map[Str, Any] = {version: 1, schema: "work-authority/1", key: "p256", public_key: other_public, provenance: provenance}
  let other_fingerprint = hash.sha256(bytes.from_text(json.encode(other_fields)?)).hex()
  let other_authority = dir / "other-authority.json"
  other_authority.write(authority_json.replace(public_hex, with: other_public).replace(authority_fingerprint, with: other_fingerprint))?
  record.write(with_answers(fixture, [fixed_answer]))?
  let unknown_key = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $other_authority
  assert ! unknown_key.status.ok and unknown_key.stdout == ""

  let wrong_digest = hash.sha256(bytes.from_text("wrong authority")).hex()
  let tampered_fingerprint = dir / "tampered-fingerprint.json"
  tampered_fingerprint.write(authority_json.replace(authority_fingerprint, with: wrong_digest))?
  let tampered_fp_run = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $tampered_fingerprint
  assert ! tampered_fp_run.status.ok and tampered_fp_run.stdout == ""
  record.write(fixture)?
  let tampered_fp_plain = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $tampered_fingerprint
  assert ! tampered_fp_plain.status.ok and tampered_fp_plain.stdout == ""
  let tampered_provenance = dir / "tampered-provenance.json"
  tampered_provenance.write(authority_json.replace(provenance, with: "forged owner direction"))?
  let tampered_provenance_run = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $tampered_provenance
  assert ! tampered_provenance_run.status.ok and tampered_provenance_run.stdout == ""
  let bad_schema = dir / "bad-schema.json"
  bad_schema.write(authority_json.replace("work-authority/1", with: "work-authority/2"))?
  let bad_schema_run = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $bad_schema
  assert ! bad_schema_run.status.ok and bad_schema_run.stdout == ""
  let bad_key = dir / "bad-key.json"
  bad_key.write(authority_json.replace("\"key\":\"p256\"", with: "\"key\":\"ed25519\""))?
  let bad_key_run = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $bad_key
  assert ! bad_key_run.status.ok and bad_key_run.stdout == ""
  let bad_public = dir / "bad-public.json"
  bad_public.write(authority_json.replace(public_hex, with: "04"))?
  let bad_public_run = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $bad_public
  assert ! bad_public_run.status.ok and bad_public_run.stdout == ""
  let missing_authority_run = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority fp"{dir}/missing.json"
  assert ! missing_authority_run.status.ok and missing_authority_run.stdout == ""

  record.write(fixture)?
  let earlier_revision = "2222222222222222222222222222222222222222"
  let earlier_answer = signed_answer(launcher, earlier_revision, decisions, "WRK-1/limits", "small", key, "approved", "2027-01-03T00:00:00Z", null, null)
  let earlier_entry = json.decode(earlier_answer)?.require_exact(AnswerEntry)?
  assert earlier_entry.revision == earlier_revision and earlier_entry.revision != revision
  record.write(with_answers(fixture, [earlier_answer]))?
  let revision_run = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $authority
  assert revision_run.status.ok
  assert json.decode(revision_run.stdout)?.require(Projection)?.decisions[0].status == "resolved"

  let edited_fixture = fixture.replace("\"question\":\"Which limit?\"", with: "\"question\":\"Which limit now?\"")
  assert edited_fixture != fixture
  let stale_record = with_answers(edited_fixture, [fixed_answer])
  record.write(stale_record)?
  let stale = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $authority
  assert stale.status.ok
  let stale_projection = json.decode(stale.stdout)?.require(Projection)?
  assert stale_projection.decisions[0].status == "answerable-now"
  assert stale_projection.decisions[0].fingerprint != fixed_fingerprint
  assert stale_projection.decisions[0].answers.len() == 1
  let stale_snapshot = run.capture --text $launcher snapshot-v2 --source fixture/usr $revision $tickets --decisions $decisions --authority $authority
  assert stale_snapshot.status.ok
  let stale_row = json.decode(stale_snapshot.stdout)?.require(TicketSnapshot)?
  assert stale_row.tickets[0].readiness.status == "blocked"
  assert [reason.code for reason in stale_row.tickets[0].readiness.reasons] == ["owner-decision"]
  assert stale_row.tickets[0].readiness.reasons[0].decision_id == "WRK-1/limits"
  assert stale_row.tickets[0].readiness.reasons[0].fingerprint == stale_projection.decisions[0].fingerprint

  let no_auth_second = run.capture --text $launcher answer sign $decisions WRK-1/limits large --source fixture/usr $revision --text changed --at 2027-01-02T00:00:00Z --key $key.display() --previous $first_answer_hash
  assert ! no_auth_second.status.ok and no_auth_second.stdout == ""
  let second_answer = signed_answer(launcher, revision, decisions, "WRK-1/limits", "large", key, "changed", "2027-01-02T00:00:00Z", first_answer_hash, authority)
  let second_entry = json.decode(second_answer)?.require_exact(AnswerEntry)?
  assert second_entry.previous == first_answer_hash and second_entry.option == "large"
  assert second_entry.fingerprint == stale_projection.decisions[0].fingerprint
  let chained = with_answers(edited_fixture, [fixed_answer, second_answer])
  record.write(chained)?
  let chain_run = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $authority
  assert chain_run.status.ok
  let chain_projection = json.decode(chain_run.stdout)?.require(Projection)?
  assert chain_projection.decisions[0].status == "resolved"
  assert chain_projection.decisions[0].answers.len() == 2
  assert chain_projection.decisions[0].answers[1].previous == first_answer_hash
  let chain_snapshot = run.capture --text $launcher snapshot-v2 --source fixture/usr $revision $tickets --decisions $decisions --authority $authority
  assert chain_snapshot.status.ok
  assert json.decode(chain_snapshot.stdout)?.require(TicketSnapshot)?.tickets[0].readiness.status == "ready"
  record.write(with_answers(edited_fixture, [second_answer]))?
  let orphan = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $authority
  assert ! orphan.status.ok and orphan.stdout == ""
  let edited_first = fixed_answer.replace("\"text\":\"approved\"", with: "\"text\":\"tampered\"")
  assert edited_first != fixed_answer
  record.write(with_answers(edited_fixture, [edited_first, second_answer]))?
  let edited_chain = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $authority
  assert ! edited_chain.status.ok and edited_chain.stdout == ""
  record.write(with_answers(edited_fixture, [fixed_answer, fixed_answer]))?
  let repeated_chain = run.capture --text $launcher decisions $decisions --source fixture/usr $revision --authority $authority
  assert ! repeated_chain.status.ok and repeated_chain.stdout == ""

  record.write(chained)?
  let ticket_with_dep = base.replace("\"version\": 2", with: "\"decision_ids\": [\"WRK-1/limits\"], \"depends_on\": [{\"repo\":\"fixture/usr\",\"id\":\"WRK-2\"}], \"version\": 2")
  ticket.write(ticket_with_dep)?
  let blocked_snapshot = run.capture --text $launcher snapshot-v2 --source fixture/usr $revision $tickets --decisions $decisions --authority $authority
  assert blocked_snapshot.status.ok
  let blocked_row = json.decode(blocked_snapshot.stdout)?.require(TicketSnapshot)?
  assert blocked_row.tickets[0].readiness.status == "blocked"
  assert [reason.code for reason in blocked_row.tickets[0].readiness.reasons] == ["dependency-missing"]
  let pair = dir / "pair-decisions"
  pair.mkdir()?
  (pair / "resolved.json").write(chained)?
  (pair / "other.json").write(fixture.replace("\"id\":\"WRK-1/limits\"", with: "\"id\":\"WRK-1/other\""))?
  let ticket_pair = base.replace("\"version\": 2", with: "\"decision_ids\": [\"WRK-1/limits\",\"WRK-1/other\"], \"depends_on\": [{\"repo\":\"fixture/usr\",\"id\":\"WRK-2\"}], \"version\": 2")
  ticket.write(ticket_pair)?
  let pair_snapshot = run.capture --text $launcher snapshot-v2 --source fixture/usr $revision $tickets --decisions $pair --authority $authority
  assert pair_snapshot.status.ok
  let pair_row = json.decode(pair_snapshot.stdout)?.require(TicketSnapshot)?
  assert pair_row.tickets[0].readiness.status == "blocked"
  let pair_reasons = pair_row.tickets[0].readiness.reasons
  assert [reason.code for reason in pair_reasons] == ["owner-decision", "dependency-missing"]
  assert pair_reasons[0].decision_id == "WRK-1/other"
}
