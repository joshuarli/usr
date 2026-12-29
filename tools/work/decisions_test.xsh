##! Exercise decision inspection and unauthorized answer controls.

type Projection = {schema: Str, repo: Str, revision: Str, decisions: List[Decision]}
type Decision = {id: Str, status: Str, fingerprint: Str}
type Proposal = {schema: Str, authority: Str, id: Str, option: Str, fingerprint: Str}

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
