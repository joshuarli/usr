type Object = Map[Str, Any]
enum Action: Str { Capture = "capture", Edit = "edit", Cancel = "cancel", Resume = "resume" }
enum TicketState: Str { Open = "open", Closed = "closed" }
error IntakeError = Conflict

proc validate(reader: Path, runtime: Path, directory: Path, repo: Str, revision: Str) {
  let result = run.capture --text --timeout=30s XSH_PREPARED_CACHE=off $runtime $reader "--" snapshot-v2 --source $repo $revision $directory
  fail f"reader rejected catalog: {result.stderr}" unless result.status.ok
}

proc run_intake() {
  fail "usage: intake ACTION DIR REPO REVISION ID EXPECTED JSON" unless args.len() == 7
  let action: Action = match args[0] {
    "capture" => Capture,
    "edit" => Edit,
    "cancel" => Cancel,
    "resume" => Resume,
    else => { fail "unknown action" },
  }
  let directory = fp"{args[1]}".resolve()?
  let repo = args[2]
  let revision = args[3]
  var id = args[4]
  let expected = args[5]
  if action == .Capture and rx"^[A-Za-z][A-Za-z0-9_]*$".matches(id) {
    let nonce = random.bytes(12)?
    id += "-1"
    for index in range(12) {
      let byte = (nonce.byte_at(index) ?? 0) + 1000
      id += f"{byte}"[1..4]
    }
  }
  fail "invalid ticket ID" unless rx"^[A-Za-z][A-Za-z0-9_-]*-[0-9]+$".matches(id)
  let patch = json.decode(args[6])?.require(Object)?
  fail "unsupported field" unless [key for key in patch.keys() if key not in ["title", "scope"]].is_empty()
  fail "unexpected patch" when (action == .Cancel or action == .Resume) and !patch.is_empty()
  let lock = fs.lock(fp"{directory}.intake.lock")?
  let runtime = fp"{e"WORK_XSH"?}"
  fail "WORK_XSH must be absolute" unless runtime.starts_with(p"/")
  let reader = process.script_path()?.parent() / "work.xsh"
  let file = fp"{directory}/{id}.json"
  let staged = fs.tempdir()?
  let target = staged.host_path()?
  var count = 0
  for entry in fs.children(directory, ordered: true)? {
    fail "catalog contains non-file" unless entry.kind == "file" and entry.name.ends_with(".json")
    count += 1
    fail "catalog exceeds reader limits" when count > 1024 or entry.size > 65536
    entry.path.copy(to: fp"{target}/{entry.name}")
  }
  if action == .Capture {
    fail "capture requires absent fingerprint" unless expected == "-"
    fail "ticket already exists" unless fs.stat(file, follow_symlinks: false) is Err(is NotFound)
    fail "capture requires only title" unless patch.keys() == ["title"]
    let record: Object = {kind: "ticket", version: 2, ref: {repo, id}, title: patch.get("title")?, state: "open"}
    fp"{target}/{id}.json".write(json.encode(record)?)
  } else {
    let old = file.read_bytes()?
    return Err(IntakeError.Conflict("stale fingerprint")) unless old.sha256().hex() == expected
    let record = json.decode(old as Str)?.require(Object)?
    let reference = record.get("ref")?.require(Object)?
    fail "ticket identity mismatch" unless reference.get("repo")?.require(Str)? == repo and reference.get("id")?.require(Str)? == id
    fail "not a compact ticket" unless record.get("kind")? is "ticket" and record.get("version")? is 2
    let state = record.get("state")?.require(TicketState)?
    var updated = record
    if action == .Edit {
      fail "only open tickets can be edited" unless state == .Open
      fail "empty edit" when patch.is_empty()
      for item in patch { updated = updated.set(item.key, item.value) }
    } else if action == .Cancel {
      fail "only open tickets can be cancelled" unless state == .Open
      updated = updated.set("state", "closed").set("resolution", "cancelled")
    } else {
      fail "only cancelled tickets can resume" unless state == .Closed and record.get("resolution")? is "cancelled"
      updated = updated.set("state", "open").remove("resolution")
    }
    fp"{target}/{id}.json".write(json.encode(updated)?)
  }
  validate(reader, runtime, target, repo, revision)
  let bytes = fp"{target}/{id}.json".read_bytes()?
  if action == .Capture {
    let sibling = fs.tempdir_in(directory)?
    sibling.write_atomic(p"ticket", bytes)
    fs.rename_noreplace(sibling.host_path()? / "ticket", file)
  } else {
    return Err(IntakeError.Conflict("stale fingerprint")) unless file.read_bytes()?.sha256().hex() == expected
    file.write_atomic(bytes)
  }
  fs.fsync(directory)
  fs.unlock(lock)
  print ${json.encode({id, fingerprint: bytes.sha256().hex()})?}
  Ok()
}

match run_intake() {
  Ok(_) => exit 0
  Err(failure) => { eprint f"intake: {failure.message}"; exit if failure is IntakeError.Conflict { 3 } else { 1 } }
}
