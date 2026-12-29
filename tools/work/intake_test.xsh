type Object = Map[Str, Any]
type Outcome = {ok: Bool, code: Int, stdout: Str}

const repo = "example/test"
const revision = "1111111111111111111111111111111111111111"

proc invoke(runtime: Path, action: Str, dir: Path, id: Str, fingerprint: Str, payload: Str) -> Result[Outcome, Error] {
  let script = fp"{e"INTAKE_SCRIPT"?}"
  let result = run.capture --text --timeout=30s WORK_XSH=$runtime $runtime $script "--" $action $dir $repo $revision $id $fingerprint $payload
  Ok(Outcome(result.status.ok, result.status.exit_code()?, result.stdout))
}

test capture_edit_cancel_and_resume_reject_stale_and_gate_changes { |ctx|
  let runtime = fp"{e"WORK_XSH"?}"
  let dir = test.temp_dir(ctx, name: "intake")?
  let first = invoke(runtime, "capture", dir, "TEST-1", "-", "{\"title\":\"new\"}")?
  assert first.ok
  let reader = fp"{e"INTAKE_SCRIPT"?}".parent() / "work.xsh"
  let triage = run.capture --text $runtime $reader "--" snapshot-v2 --source $repo $revision $dir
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
  let ready = run.capture --text $runtime $reader "--" snapshot-v2 --source $repo $revision $dir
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
