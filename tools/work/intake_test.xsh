type Object = Map[Str, Any]
type Outcome = {ok: Bool, code: Int, stdout: Str}

const repo = "example/test"
const fixture_revision = "1111111111111111111111111111111111111111"

proc invoke(runtime: Path, action: Str, dir: Path, id: Str, fingerprint: Str, payload: Str) -> Result[Outcome, Error] {
  let script = fp"{e"INTAKE_SCRIPT"?}"
  let result = run.capture --text --timeout=30s WORK_XSH=$runtime $runtime $script "--" $action $dir $repo $fixture_revision $id $fingerprint $payload
  Ok(Outcome(result.status.ok, result.status.exit_code()?, result.stdout))
}

test capture_edit_cancel_and_resume_reject_stale_and_gate_changes { |ctx|
  let runtime = fp"{e"WORK_XSH"?}"
  let dir = test.temp_dir(ctx, name: "intake")?
  let first = invoke(runtime, "capture", dir, "TEST-1", "-", "{\"title\":\"new\"}")?
  assert first.ok
  let reader = fp"{e"INTAKE_SCRIPT"?}".parent() / "work.xsh"
  let triage = run.capture --text $runtime $reader "--" snapshot-v2 --source $repo $fixture_revision $dir
  assert triage.status.ok
  let first_snapshot = json.decode(triage.stdout)?.require(Object)?
  let first_ticket = first_snapshot.get("tickets")?.require(List[Object])?[0]
  assert first_ticket.get("readiness")?.require(Object)?.get("status")? is "not-eligible"
  let created = json.decode(first.stdout)?.require(Object)?
  let initial = created.get("fingerprint")?.require(Str)?
  assert !invoke(runtime, "capture", dir, "TEST-1", "-", "{\"title\":\"duplicate\"}")?.ok
  assert invoke(runtime, "edit", dir, "TEST-1", "wrong", "{\"title\":\"stale\"}")?.code == 3
  assert !invoke(runtime, "edit", dir, "TEST-1", initial, "{\"decision_ids\":[]}")?.ok
  assert !invoke(runtime, "edit", dir, "TEST-1", initial, "{\"scope\":[\"../bad\"]}")?.ok
  let edited = invoke(runtime, "edit", dir, "TEST-1", initial, "{\"scope\":[\"src/a\"]}")?
  assert edited.ok
  let ready = run.capture --text $runtime $reader "--" snapshot-v2 --source $repo $fixture_revision $dir
  assert ready.status.ok
  let ready_snapshot = json.decode(ready.stdout)?.require(Object)?
  let ready_ticket = ready_snapshot.get("tickets")?.require(List[Object])?[0]
  assert ready_ticket.get("readiness")?.require(Object)?.get("status")? is "ready"
  assert !invoke(runtime, "cancel", dir, "TEST-1", initial, "{}")?.ok
  let current = json.decode(edited.stdout)?.require(Object)?.get("fingerprint")?.require(Str)?
  let cancelled = invoke(runtime, "cancel", dir, "TEST-1", current, "{}")?
  assert cancelled.ok
  let closed = json.decode(cancelled.stdout)?.require(Object)?.get("fingerprint")?.require(Str)?
  assert !invoke(runtime, "edit", dir, "TEST-1", closed, "{\"title\":\"bad\"}")?.ok
  let resumed = invoke(runtime, "resume", dir, "TEST-1", closed, "{}")?
  assert resumed.ok
  let record = json.decode(fp"{dir}/TEST-1.json".read_text()?)?.require(Object)?
  assert record.get("state")? is "open" and "resolution" not in record
  assert record.get("scope")?.require(List[Str])? == ["src/a"]
  let auto = invoke(runtime, "capture", dir, "TEST", "-", "{\"title\":\"another\"}")?
  assert auto.ok
  let allocated = json.decode(auto.stdout)?.require(Object)?.get("id")?.require(Str)?
  assert allocated.starts_with("TEST-") and allocated != "TEST-1"
}

test edits_preserve_existing_owner_gates { |ctx|
  let runtime = fp"{e"WORK_XSH"?}"
  let dir = test.temp_dir(ctx, name: "intake-gate")?
  let file = fp"{dir}/TEST-1.json"
  let record = {kind: "ticket", version: 2, ref: {repo, id: "TEST-1"}, title: "held", state: "open", decision_ids: ["TEST-1/choice"]}
  file.write(json.encode(record)?)
  let old = file.read_bytes()?.sha256().hex()
  let result = invoke(runtime, "edit", dir, "TEST-1", old, "{\"title\":\"renamed\"}")?
  assert result.ok
  let updated = json.decode(file.read_text()?)?.require(Object)?
  assert updated.get("decision_ids")?.require(List[Str])? == ["TEST-1/choice"]
}

test concurrent_edits_do_not_overwrite_each_other { |ctx|
  let runtime = fp"{e"WORK_XSH"?}"
  let dir = test.temp_dir(ctx, name: "intake-concurrent")?
  let first = invoke(runtime, "capture", dir, "TEST-1", "-", "{\"title\":\"new\"}")?
  assert first.ok
  let fingerprint = json.decode(first.stdout)?.require(Object)?.get("fingerprint")?.require(Str)?
  let outcomes = ["first", "second"] |> par-map(jobs: 2) { |title|
    invoke(runtime, "edit", dir, "TEST-1", fingerprint, json.encode({title})?)?
  }
  assert [outcome for outcome in outcomes if outcome.ok].len() == 1
}

test rejects_symlinks_and_duplicate_ticket_identity { |ctx|
  let runtime = fp"{e"WORK_XSH"?}"
  let dir = test.temp_dir(ctx, name: "intake-invalid")?
  let file = fp"{dir}/TEST-1.json"
  let record = {kind: "ticket", version: 2, ref: {repo, id: "TEST-1"}, title: "held", state: "open"}
  file.write(json.encode(record)?)
  let before = file.read_bytes()?
  fp"{dir}/other.json".write(before)
  let rejected = invoke(runtime, "edit", dir, "TEST-1", before.sha256().hex(), "{\"title\":\"changed\"}")?
  assert !rejected.ok and file.read_bytes()? == before
  fp"{dir}/other.json".remove()
  fp"{dir}/link.json".symlink(to: file)
  let linked = invoke(runtime, "edit", dir, "TEST-1", before.sha256().hex(), "{\"title\":\"changed\"}")?
  assert !linked.ok and file.read_bytes()? == before
}

proc live(runtime: Path, action: Str, root: Path, revision: Str, id: Str, fingerprint: Str, payload: Str) -> Result[Outcome, Error] {
  let script = fp"{e"INTAKE_SCRIPT"?}"
  let result = run.capture --text --timeout=30s WORK_XSH=$runtime $runtime $script "--" git $action $root fixture/usr $revision $id $fingerprint $payload
  Ok(Outcome(result.status.ok, result.status.exit_code()?, result.stdout))
}

test git_bound_transitions_and_conflicts { |ctx|
  let runtime = fp"{e"WORK_XSH"?}"
  let root = test.temp_dir(ctx, name: "intake-git")?
  run git init -q $root
  run git -C $root config user.email "test@example.com"
  run git -C $root config user.name Test
  run git -C $root remote add origin https://github.com/fixture/usr.git
  run mkdir -p $root/work/tickets $root/work/decisions
  let fixture = fp"{e"INTAKE_SCRIPT"?}".parent()
  (fixture / "decisions/fixture.json").copy(to: root / "work/decisions/fixture.json")
  let file = root / "work/tickets/WRK-1.json"
  file.write(json.encode({kind: "ticket", version: 2, ref: {repo: "fixture/usr", id: "WRK-1"}, title: "held", state: "open", decision_ids: ["WRK-1/limits"]})?)
  (root / "work/tickets/WRK-3.json").write(json.encode({kind: "ticket", version: 2, ref: {repo: "fixture/usr", id: "WRK-3"}, title: "prerequisite", state: "open", campaign: "reader", scope: ["src"]})?)
  (root / "work/tickets/gate.json").write(json.encode({kind: "gate", version: 1, id: "check", scope: ["src"], targets: ["linux-x86-64"], tool: "fixture@1"})?)
  (root / "work/tickets/campaign.json").write(json.encode({kind: "campaign", version: 1, id: "reader", objective: "Example", disposition: "active", required_tickets: [{repo: "fixture/usr", id: "WRK-3"}], scope: ["src"], gate_ids: ["check"]})?)
  run git -C $root add work
  run git -C $root commit -qm initial
  let revision = (run.text git -C $root rev-parse HEAD).trim()
  let before = file.read_bytes()?
  let fingerprint = before.sha256().hex()
  run git -C $root remote set-url origin https://github.com/other/repo.git
  assert !live(runtime, "capture", root, revision, "WRK-2", "-", "{\"title\":\"new\"}")?.ok
  run git -C $root remote set-url origin https://github.com/fixture/usr.git
  let link = root.parent() / "intake-git-link"
  link.symlink(to: root)
  assert !live(runtime, "capture", link, revision, "WRK-2", "-", "{\"title\":\"new\"}")?.ok
  link.remove()
  assert !live(runtime, "triage", root, revision, "WRK-1", fingerprint, "{\"decision_ids\":[]}")?.ok
  assert !live(runtime, "triage", root, revision, "WRK-1", fingerprint, "{\"scope\":[\"src/a\"],\"gate_ids\":[\"missing\"]}")?.ok
  assert !live(runtime, "triage", root, revision, "WRK-1", fingerprint, "{\"scope\":[\"other\"],\"gate_ids\":[\"check\"]}")?.ok
  assert !live(runtime, "triage", root, revision, "WRK-1", fingerprint, "{\"scope\":[\"other\"],\"campaign\":\"reader\"}")?.ok
  assert !live(runtime, "triage", root, revision, "WRK-1", fingerprint, "{\"scope\":[\"src/a\"],\"depends_on\":[{\"repo\":\"fixture/usr\",\"id\":\"WRK-9\"}]}")?.ok
  assert file.read_bytes()? == before
  assert live(runtime, "triage", root, "1111111111111111111111111111111111111111", "WRK-1", fingerprint, "{\"scope\":[\"src/a\"]}")?.code == 3
  let edited = live(runtime, "triage", root, revision, "WRK-1", fingerprint, "{\"scope\":[\"src/a\"],\"priority\":\"P1\",\"campaign\":\"reader\",\"gate_ids\":[\"check\"],\"depends_on\":[{\"repo\":\"fixture/usr\",\"id\":\"WRK-3\"}]}")?
  assert edited.ok
  let updated = json.decode(file.read_text()?)?.require(Object)?
  assert updated.get("decision_ids")?.require(List[Str])? == ["WRK-1/limits"]
  let current = json.decode(edited.stdout)?.require(Object)?.get("fingerprint")?.require(Str)?
  assert live(runtime, "cancel", root, revision, "WRK-1", current, "{}")?.code == 3
  run git -C $root add work/tickets
  run git -C $root commit -qm triage
  let next = (run.text git -C $root rev-parse HEAD).trim()
  let cancelled = live(runtime, "cancel", root, next, "WRK-1", current, "{}")?
  assert cancelled.ok
  run git -C $root add work/tickets
  run git -C $root commit -qm cancel
  let resumed_at = (run.text git -C $root rev-parse HEAD).trim()
  let closed = json.decode(cancelled.stdout)?.require(Object)?.get("fingerprint")?.require(Str)?
  assert live(runtime, "resume", root, resumed_at, "WRK-1", closed, "{}")?.ok
  run git -C $root add work/tickets
  run git -C $root commit -qm resume
  let capture_at = (run.text git -C $root rev-parse HEAD).trim()
  let captures = ["first", "second"] |> par-map(jobs: 2) { |title|
    live(runtime, "capture", root, capture_at, "WRK-2", "-", json.encode({title})?)?
  }
  assert [result for result in captures if result.ok].len() == 1
  run git -C $root add work/tickets
  run git -C $root rm -q work/decisions/fixture.json
  run git -C $root commit -qm "remove decision fixture"
  let missing_at = (run.text git -C $root rev-parse HEAD).trim()
  let existing = (root / "work/tickets/WRK-2.json").read_bytes()?.sha256().hex()
  assert !live(runtime, "edit", root, missing_at, "WRK-2", existing, "{\"decision_ids\":[\"WRK-2/missing\"]}")?.ok
}

test git_maintains_full_tickets_without_dropping_registration_or_proof { |ctx|
  let runtime = fp"{e"WORK_XSH"?}"
  let root = test.temp_dir(ctx, name: "migrated-campaign")?
  run git init -q $root
  run git -C $root config user.email "test@example.invalid"
  run git -C $root config user.name "Fixture"
  run git -C $root remote add origin https://github.com/fixture/usr.git
  let dir = root / "work/tickets"
  dir.mkdir()
  let file = dir / "WRK-1.json"
  let ref = {repo: "fixture/usr", id: "WRK-1"}
  let ticket: Object = {
    kind: "ticket", version: 1, ref, title: "migrated", campaign: "reader", priority: "P0",
    scope: ["src"], gate_ids: ["check"], depends_on: [], capabilities: [], state: "open", resolution: null, acceptance: null,
  }
  file.write(json.encode(ticket)?)
  (dir / "campaign.json").write(json.encode({kind: "campaign", version: 1, id: "reader", objective: "Example",
    disposition: "active", required_tickets: [ref], scope: ["src"], gate_ids: ["check"]})?)
  (dir / "check.json").write(json.encode({kind: "gate", version: 1, id: "check", scope: ["src"],
    targets: ["linux-aarch64"], tool: "fixture@1"})?)
  run git -C $root add work
  run git -C $root commit -qm initial
  let revision = (run.text git -C $root rev-parse HEAD).trim()
  let old = file.read_bytes()?.sha256().hex()
  for denied in ["{\"acceptance\":{}}", "{\"decision_ids\":[]}", "{\"gate_ids\":[\"unknown\"]}", "{\"version\":2}"] {
    assert !live(runtime, "edit", root, revision, "WRK-1", old, denied)?.ok
  }
  assert live(runtime, "edit", root, revision, "WRK-1", old, "{\"title\":\"qualified scope\"}")?.ok
  let edited = ticket.set("title", "qualified scope")
  assert json.decode(file.read_text()?)?.require(Object)? == edited
  run git -C $root commit -qam edit
  let after = (run.text git -C $root rev-parse HEAD).trim()
  assert live(runtime, "cancel", root, after, "WRK-1", old, "{}")?.code == 3
  assert live(runtime, "cancel", root, after, "WRK-1", file.read_bytes()?.sha256().hex(), "{}")?.ok
  run git -C $root commit -qam cancel
  let cancelled = (run.text git -C $root rev-parse HEAD).trim()
  assert live(runtime, "resume", root, cancelled, "WRK-1", file.read_bytes()?.sha256().hex(), "{}")?.ok
  assert json.decode(file.read_text()?)?.require(Object)? == edited
  file.write(json.encode(edited.set("state", "closed").set("resolution", "accepted").set("acceptance", {
    source_revision: revision, input_digest: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    evidence_ids: ["receipt"],
  }))?)
  run git -C $root commit -qam claim
  let claimed = (run.text git -C $root rev-parse HEAD).trim()
  let accepted = file.read_bytes()?
  for action in ["edit", "cancel", "resume"] {
    let payload = if action == "edit" { "{\"title\":\"changed\"}" } else { "{}" }
    assert !live(runtime, action, root, claimed, "WRK-1", accepted.sha256().hex(), payload)?.ok
  }
  assert file.read_bytes()? == accepted
}

test capture_bootstraps_only_a_visible_ticket { |ctx|
  let root = test.temp_dir(ctx, name: "empty-catalog")?
  run git init -q $root
  run git -C $root remote add origin https://github.com/fixture/usr.git
  (root / ".gitignore").write("work/tickets/WRK-1.json\n")
  run git -C $root add .gitignore
  run git -C $root -c "user.email=test@example.invalid" -c user.name=Fixture commit -qm initial
  let revision = (run.text git -C $root rev-parse HEAD).trim()
  let runtime = fp"{e"WORK_XSH"?}"
  assert !live(runtime, "capture", root, revision, "WRK-1", "-", "{\"title\":\"ignored\"}")?.ok
  assert live(runtime, "capture", root, revision, "WRK-2", "-", "{\"title\":\"visible\"}")?.ok
  let files = run.text git -C $root ls-files --others --exclude-standard
  assert files.trim() == "work/tickets/WRK-2.json"
}

proc commit(root: Path) -> Result[Str, Error] {
  run git -C $root add .
  run git -C $root commit -qm change
  Ok((run.text git -C $root rev-parse HEAD).trim())
}

proc close(root: Path, at: Str, id: Str, expected: Str, revision: Str) -> Result[Outcome, Error] {
  live(fp"{e"WORK_XSH"?}", "close", root, at, id, expected, json.encode({revision, verified: "Read a"})?)
}

test ordinary_ticket_is_filed_closed_and_reopened { |ctx|
  let runtime = fp"{e"WORK_XSH"?}"
  let root = test.temp_dir(ctx, name: "intake-close")?
  run git init -q $root
  run git -C $root config user.email "test@example.com"
  run git -C $root config user.name Test
  run git -C $root remote add origin https://github.com/fixture/usr.git
  run mkdir -p $root/src $root/work/tickets
  (root / "src/a").write("before")
  (root / "other").write("before")
  let reader = fp"{e"INTAKE_SCRIPT"?}".parent() / "work.xsh"
  let tickets = root / "work/tickets"
  let file = tickets / "WRK-1.json"
  let initial = commit(root)?
  let filed = live(runtime, "capture", root, initial, "WRK-1", "-", json.encode({
    title: "Fix a", problem: "a is wrong", recommendation: "Change a", done_when: ["a is right"], priority: "P2", scope: ["src/a"],
  })?)?
  assert filed.ok
  let dependent = {kind: "ticket", version: 2, ref: {repo: "fixture/usr", id: "WRK-2"}, title: "after", state: "open", scope: ["src"], depends_on: [{repo: "fixture/usr", id: "WRK-1"}]}
  (tickets / "WRK-2.json").write(json.encode(dependent)?)
  let gated = {kind: "ticket", version: 2, ref: {repo: "fixture/usr", id: "WRK-3"}, title: "gated", state: "open", scope: ["src/a"], gate_ids: ["check"]}
  (tickets / "WRK-3.json").write(json.encode(gated)?)
  (tickets / "gate.json").write(json.encode({kind: "gate", version: 1, id: "check", scope: ["src"], targets: ["linux-x86-64"], tool: "fixture@1"})?)
  let filed_at = commit(root)?
  assert !live(runtime, "capture", root, filed_at, "WRK-5", "-", "{\"title\":\"no scope\",\"gate_ids\":[\"check\"]}")?.ok
  let own = {kind: "ticket", version: 2, ref: {repo: "fixture/usr", id: "WRK-4"}, title: "own record", state: "open", scope: ["work"]}
  (tickets / "WRK-4.json").write(json.encode(own)?)
  let own_at = commit(root)?
  let own_fingerprint = (tickets / "WRK-4.json").read_bytes()?.sha256().hex()
  assert !close(root, own_at, "WRK-4", own_fingerprint, own_at)?.ok
  let packet = run.text $runtime $reader "--" show WRK-1 --source fixture/usr $filed_at $tickets
  let shown = json.decode(packet)?.require(Object)?
  assert shown.get("problem")? is "a is wrong" and shown.get("recommendation")? is "Change a"
  assert shown.get("done_when")?.require(List[Str])? == ["a is right"] and "completion" not in shown
  (root / "other").write("after")
  let unrelated = commit(root)?
  (root / "src/a").write("after")
  let fixed = commit(root)?
  let fingerprint = file.read_bytes()?.sha256().hex()
  for refused in [unrelated, "1111111111111111111111111111111111111111", "HEAD"] {
    assert !close(root, fixed, "WRK-1", fingerprint, refused)?.ok
  }
  assert !live(runtime, "close", root, fixed, "WRK-1", fingerprint, json.encode({revision: fixed})?)?.ok
  assert !close(root, fixed, "WRK-2", (tickets / "WRK-2.json").read_bytes()?.sha256().hex(), fixed)?.ok
  let gate_fingerprint = (tickets / "WRK-3.json").read_bytes()?.sha256().hex()
  assert !close(root, fixed, "WRK-3", gate_fingerprint, fixed)?.ok
  assert !live(runtime, "edit", root, fixed, "WRK-3", gate_fingerprint, "{\"gate_ids\":[]}")?.ok
  assert file.read_bytes()?.sha256().hex() == fingerprint
  assert close(root, fixed, "WRK-1", fingerprint, fixed)?.ok
  let closed_at = commit(root)?
  let closed_packet = run.text $runtime $reader "--" show WRK-1 --source fixture/usr $closed_at $tickets
  let closed = json.decode(closed_packet)?.require(Object)?
  assert closed.get("resolution")? is "done" and closed.get("acceptance")? is null
  assert closed.get("completion")?.require(Object)?.get("revision")? == fixed
  let ready = run.text $runtime $reader "--" ready --source fixture/usr $closed_at $tickets
  assert "WRK-2" in ready
  let second = (tickets / "WRK-2.json").read_bytes()?.sha256().hex()
  assert live(runtime, "edit", root, closed_at, "WRK-2", second, "{\"capabilities\":[\"macos-host\"]}")?.ok
  let waiting = run.text $runtime $reader "--" show WRK-2 --source fixture/usr $closed_at $tickets
  assert "capability-unavailable" in waiting
  (tickets / "WRK-2.json").write(json.encode(dependent)?)
  let reopened = live(runtime, "resume", root, closed_at, "WRK-1", file.read_bytes()?.sha256().hex(), "{}")?
  assert reopened.ok
  let record = json.decode(file.read_text()?)?.require(Object)?
  assert record.get("state")? is "open" and "completion" not in record and "resolution" not in record
  let blocked = run.text $runtime $reader "--" ready --source fixture/usr $closed_at $tickets
  assert "WRK-2" not in blocked
}
