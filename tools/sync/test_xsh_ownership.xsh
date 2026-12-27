##! One ownership record under a non-default XDG_STATE_HOME through the launcher on the XSH executor, replayed against fixtures recorded from the Python executor.

use xsh_prepared as xp
use xsh_tools_rig as rig

const MODULE = "test_xsh_ownership"
const OWNER = "XshOwnershipTests."
const SKIPPED = [".local/share/buildlib/cache", "Library"]
const SETGID = 0o2000
const CONFLICT_ADVICE = "; reconcile them by hand or set DL_OWNED_FILE to one record"

const SERIAL = "XshOwnershipTests.test_every_serial_order_records_the_directories_the_runs_create"
const UNINSTALL = "XshOwnershipTests.test_tools_then_uninstall_removes_the_tool"
const DOCTOR = "XshOwnershipTests.test_links_then_doctor_check_the_record_links_wrote"
const FOLDS = "XshOwnershipTests.test_the_executor_folds_the_earlier_record_and_uninstall_sees_every_claim"
const ALIAS = "XshOwnershipTests.test_a_state_directory_named_through_a_symlink_is_not_folded_into_itself"
const CONFLICT = "XshOwnershipTests.test_a_conflict_is_refused_and_leaves_both_records"
const UNFOLDED = "XshOwnershipTests.test_plan_and_doctor_report_an_unfolded_record_and_never_migrate_it"
const INTERRUPTED = "XshOwnershipTests.test_every_interrupted_fold_completes_the_same_way"
const SETGID_CASE = "XshOwnershipTests.test_a_folded_journal_keeps_the_set_group_id_bit_its_state_directory_passes_down"
const SPELLINGS = "XshOwnershipTests.test_one_state_directory_under_two_spellings_is_one_record"
const UNSAFE = "XshOwnershipTests.test_unsafe_state_is_refused_by_plan_and_a_mutating_run"
const UNREADABLE = "XshOwnershipTests.test_unreadable_state_is_refused_by_plan_and_a_mutating_run"
const TRAILING = "XshOwnershipTests.test_state_home_spelled_with_a_trailing_slash_or_dot_names_the_same_record"
const NOT_UTF8 = "XshOwnershipTests.test_record_bytes_that_are_not_utf8_fold_unchanged"
const UNPUBLISHABLE = "XshOwnershipTests.test_a_fold_that_cannot_publish_keeps_everything_it_has_not_moved"
const LEASE = "XshOwnershipTests.test_the_executor_waits_for_the_lease_on_the_earlier_record"
const UNSTARTABLE = "XshOwnershipTests.test_doctor_names_a_program_it_cannot_start"
const CORRUPTED = "XshOwnershipTests.test_a_corrupted_fixture_fails_the_replay"

proc set_mode(c: xp.Case, value: Int, target: Path) -> Result[Unit, Error] {
  var digits = ""
  var rest = value
  for index in range(5) {
    let low = rest - rest / 8 * 8
    digits = f"{low}" + digits
    rest = rest / 8
  }
  rig.change_mode(c, digits, target)
}

proc state_dir(c: xp.Case) -> Path {
  fp"{c.root}/home/.xdg-state"
}

proc record_of(c: xp.Case) -> Path {
  fp"{c.root}/home/.xdg-state/sync/dl-owned"
}

proc previous_of(c: xp.Case) -> Path {
  fp"{c.root}/home/.local/state/sync/dl-owned"
}

proc manifest_of(record: Path) -> Path {
  Path(record.display() + ".verified.json")
}

proc journal_of(record: Path) -> Path {
  Path(record.display() + ".pending-links")
}

proc lease_of(record: Path) -> Path {
  Path(record.display() + ".lock")
}

proc use_state(c: xp.Case, value: Str) -> Result[Unit, Error] {
  fp"{c.root}/state-home".write(value)
}

proc git(c: xp.Case, arguments: List[Str]) -> Result[Unit, Error] {
  let ran = xp.exec(["/usr/bin/git"] + arguments, rig.environment(c)?, c.root)?
  xp.expect(ran.code == 0, f"git {arguments.join(separator: " ")}: {ran.err}")
}

proc start(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  use_state(c, state_dir(c).display())?
  rig.write(c, "../dotfiles/base/.bashrc", "bash", 0o644)?
  git(c, ["init", "-q", c.root.display()])?
  git(c, ["-C", c.root.display(), "add", "dotfiles"])
}

proc sync_env(c: xp.Case) -> Result[Map[Str], Error] {
  let found = rig.environment(c)?
  let value = fp"{c.root}/state-home".read_text()?
  Ok(if value == "-" { found.remove("XDG_STATE_HOME") } else { found.set("XDG_STATE_HOME", value) })
}

proc sync(c: xp.Case, arguments: List[Str], status: Int = 0) -> Result[xp.Run, Error] {
  let ran = xp.exec(["/bin/sh", f"{c.root}/sync"] + arguments, sync_env(c)?, c.root)?
  xp.lacks("python was attempted", ran.err, "python-attempted")?
  xp.expect(ran.code == status, f"expected status {status}, got {ran.code}: {ran.out}{ran.err}")?
  Ok(ran)
}

proc old_layout(c: xp.Case, arguments: List[Str]) -> Result[Unit, Error] {
  let saved = fp"{c.root}/state-home".read_text()?
  use_state(c, "-")?
  let ran = sync(c, arguments)
  use_state(c, saved)?
  let _ = ran?
  Ok()
}

proc home_tree(c: xp.Case) -> Result[Map[Str], Error] {
  var found: Map[Str] = {}
  for pair in xp.tree(fp"{c.root}/home", c.root, SKIPPED)? {
    if !pair.key.ends_with(".lock") { found = found.set(pair.key, pair.value) }
  }
  Ok(found)
}

proc files(c: xp.Case) -> Result[Map[Str], Error] {
  var found: Map[Str] = {}
  for pair in home_tree(c)? {
    if pair.value.starts_with("file") and (pair.key.starts_with(".xdg-state/") or pair.key.starts_with(".local/state/")) { found = found.set(pair.key, pair.value) }
  }
  Ok(found)
}

proc lines(record: Path) -> Result[List[Str], Error] {
  Ok(if xp.has_entry(record) { rig.lines_of(record.read_text()?) } else { [] })
}

proc proofs(record: Path) -> Result[Map[Any], Error] {
  let manifest = manifest_of(record)
  if !xp.has_entry(manifest) { return Ok({}) }
  Ok(json.read(manifest)?.require(Map[Any])?.get("entries")?.require(Map[Any])?)
}

proc unique(items: List[Str]) -> List[Str] {
  var seen: Map[Bool] = {}
  for item in items { seen = seen.set(item, true) }
  seen.keys()
}

proc ordered(items: List[Str]) -> List[Str] {
  items |> sort() |> collect()
}

proc last_lines(text: Str) -> List[Str] {
  let all = rig.lines_of(text)
  if all.len() == 0 { [] } else { [all[all.len() - 1]] }
}

proc final_line(text: Str) -> Str {
  let all = rig.lines_of(text)
  if all.len() == 0 { "" } else { all[all.len() - 1] }
}

proc merged(first: Map[Any], second: Map[Any]) -> Map[Any] {
  var found = first
  for pair in second { found = found.set(pair.key, pair.value) }
  found
}

proc without(keys: List[Str], dropped: Str) -> List[Str] {
  [key for key in keys if key != dropped]
}

proc position(all: List[Str], wanted: Str) -> Result[Int, Error] {
  for index in range(all.len()) {
    if all[index] == wanted { return Ok(index) }
  }
  xp.fail(f"no {wanted} line")?
  Ok(0)
}

proc ownership_paths(c: xp.Case) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for base in [record_of(c).parent(), previous_of(c).parent(), fp"{state_dir(c)}/make"] {
    if xp.has_entry(base) {
      for entry in fs.walk(base, hidden: true, gitignore: false)? {
        if entry.path != base { found = found.push(entry.path.display()) }
      }
    }
  }
  Ok(ordered(found))
}

proc without_leases(paths: List[Str]) -> List[Str] {
  [item for item in paths if !item.ends_with(".lock")]
}

proc ownership_tasks(c: xp.Case, command: Str, status: Int) -> Result[List[Any], Error] {
  let ran = sync(c, [command, "--json"], status)?
  let report = json.decode(final_line(ran.out))?.require(Map[Any])?
  var found: List[Any] = []
  for task in report.get("tasks")?.require(List[Map[Any]])? {
    if task.get("name")?.require(Str)? == "ownership" { found = found.push(task) }
  }
  Ok(found)
}

proc ownership_task(state: Str, detail: Str) -> Map[Any] {
  {name: "ownership", state: state, detail: detail}
}

proc conflict_detail(c: xp.Case, disputed: Str) -> Str {
  f"ownership records conflict: {previous_of(c)} and {record_of(c)} disagree on {disputed}" + CONFLICT_ADVICE
}

proc write_record(record: Path, text: Str) -> Result[Unit, Error] {
  record.parent().mkdir(parents: true)?
  record.write(text)
}

proc write_manifest(record: Path, entries: Map[Any]) -> Result[Unit, Error] {
  manifest_of(record).write(json.encode({schema: 1, entries: entries})?)
}

proc proof_entry(kind: Str, fingerprint: Str) -> Map[Any] {
  {kind: kind, fingerprint: fingerprint}
}

proc disagreeing(c: xp.Case, kind: Str) -> Result[Str, Error] {
  let rows: List[List[Str]] = [[previous_of(c).display(), "old", "F"], [record_of(c).display(), "new", "D"]]
  for row in rows {
    let record = Path(row[0])
    write_record(record, f"F\t{c.root}/outside/{row[1]}\n")?
    var entries: Map[Any] = {}
    if kind == "proof" {
      write_manifest(record, entries.set("/outside/x", proof_entry("F", row[1])))?
    } else if kind == "proof-kind" {
      write_manifest(record, entries.set("/outside/x", proof_entry(row[2], "same")))?
    } else {
      journal_of(record).mkdir()?
      fp"{journal_of(record)}/a.json".write(row[1])?
    }
  }
  Ok(if kind == "journal" { f"{journal_of(previous_of(c))}/a.json" } else { "/outside/x" })
}

proc removal(c: xp.Case) -> Result[Map[Any], Error] {
  let home = fp"{c.root}/home"
  rig.reset_home(c)?
  let _ = sync(c, ["tools", "fd"])?
  xp.expect(f"F\t{home}/.local/bin/fd" in lines(record_of(c))?, "the record holds no claim on fd")?
  xp.expect(f"{home}/.local/bin/fd" in proofs(record_of(c))?, "the record holds no proof of fd")?
  xp.expect(!xp.has_entry(previous_of(c)), "the earlier record exists")?
  let installed = home_tree(c)?
  xp.expect(".local/bin/fd" in installed, "fd is not installed")?
  let ran = sync(c, ["uninstall"])?
  let after = home_tree(c)?
  xp.expect(".local/bin/fd" not in after, "fd survived uninstall")?
  xp.expect(!(xp.has_entry(record_of(c)) or xp.has_entry(manifest_of(record_of(c)))), "uninstall left the record")?
  let found: Map[Any] = {installed: installed, after: after, stdout: ran.out}
  Ok(found)
}

proc every_serial_order_records_the_directories_the_runs_create(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.write(c, "../dotfiles/base/.local/bin/mine", "#!/bin/sh\n")?
  git(c, ["-C", c.root.display(), "add", "dotfiles"])?
  var records: Map[List[Str]] = {}
  for order in [["links", "tools"], ["tools", "links"]] {
    rig.reset_home(c)?
    for command in order {
      let _ = sync(c, if command == "tools" { ["tools", "fd"] } else { [command] })?
    }
    records = records.set(order.join(separator: ","), ordered([line for line in lines(record_of(c))? if line.starts_with("E\t")]))
  }
  let home = f"{c.root}/home"
  xp.same_json("links then tools", records.get("links,tools")?, [f"E\t{home}/.local/bin", f"E\t{home}/.xdg-state/dl"])?
  xp.same_json("tools then links", records.get("tools,links")?, records.get("links,tools")?)
}

proc tools_then_uninstall_removes_the_tool(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  xp.check(c.fixture, removal(c)?)
}

proc links_then_doctor_check_the_record_links_wrote(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let other = fp"{c.root}/other"
  for target in [fp"{c.root}/home", other] {
    let is_home = target.name() == "home"
    rig.reset_home(c)?
    other.remove()?
    target.mkdir(parents: true)?
    rig.setenv(c, "TARGET", target.display())?
    let _ = sync(c, ["links"])?
    let record = if is_home { record_of(c) } else { fp"{target}/.local/state/sync/dl-owned" }
    xp.expect(f"F\t{target}/.bashrc" in lines(record)?, "links wrote no claim on .bashrc")?
    xp.expect(xp.has_entry(state_dir(c)) == is_home, "the state directory exists when the target is not the home")?
    xp.expect(!xp.has_entry(previous_of(c)), "the earlier record exists")?
    fp"{target}/.bashrc".unlink()?
    let doctor = rig.lines_of(sync(c, ["doctor"], 1)?.out)
    let first = position(doctor, "owned paths:")?
    let last = position(doctor, "default tools:")?
    let owned = doctor[first..last]
    xp.check(c.fixture, owned)?
    xp.expect(f"missing: {target}/.bashrc" in owned, "doctor does not report the removed link")?
  }
  Ok()
}

proc the_executor_folds_the_earlier_record_and_uninstall_sees_every_claim(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let home = fp"{c.root}/home"
  let previous = previous_of(c)
  let record = record_of(c)
  rig.reset_home(c)?
  let _ = sync(c, ["tools", "fd"])?
  old_layout(c, ["links"])?
  xp.expect(f"F\t{home}/.bashrc" in lines(previous)?, "the earlier record holds no claim on .bashrc")?
  xp.expect(f"F\t{home}/.local/bin/fd" in lines(record)?, "the record holds no claim on fd")?
  let claims = unique(lines(previous)? + lines(record)?)
  let proven = merged(proofs(previous)?, proofs(record)?)
  lease_of(previous).unlink()?
  lease_of(record).unlink()?
  let _ = sync(c, ["links"])?
  xp.same_int("earlier lease mode", xp.mode_at(lease_of(previous))?.bit_and(0o777), 0o600)?
  xp.same_int("record lease mode", xp.mode_at(lease_of(record))?.bit_and(0o777), 0o600)?
  xp.expect(!(xp.has_entry(previous) or xp.has_entry(manifest_of(previous))), "the earlier record survived the fold")?
  xp.same_json("folded claims", unique(lines(record)?), claims)?
  xp.same_json("folded proofs", proofs(record)?, proven)?
  let folded = files(c)?
  let _ = sync(c, ["uninstall"])?
  let after = home_tree(c)?
  xp.check(c.fixture, {folded: folded, after: after})?
  xp.expect(xp.kind_at(fp"{home}/.bashrc") != "symlink", "uninstall left the .bashrc link")?
  xp.expect(".local/bin/fd" not in after, "uninstall left fd")
}

proc a_state_directory_named_through_a_symlink_is_not_folded_into_itself(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let home = fp"{c.root}/home"
  let alias = fp"{c.root}/alias"
  alias.symlink(to: fp"{home}/.local/state")?
  use_state(c, alias.display())?
  rig.reset_home(c)?
  fp"{home}/.local/state".mkdir(parents: true)?
  let _ = sync(c, ["tools", "fd"])?
  let previous = previous_of(c)
  let claims = lines(previous)?
  let proven = proofs(previous)?
  xp.expect(f"F\t{home}/.local/bin/fd" in claims, "the record holds no claim on fd")?
  let _ = sync(c, ["links"])?
  xp.same_json("claims", unique(lines(previous)?), unique(claims + [f"F\t{home}/.bashrc"]))?
  xp.same_json("proofs", without(proofs(previous)?.keys(), f"{home}/.bashrc"), proven.keys())?
  xp.check(c.fixture, {claims: ordered(lines(previous)?), proofs: ordered(proofs(previous)?.keys())})
}

proc a_conflict_is_refused_and_leaves_both_records(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let rows: List[List[Any]] = [["proof", ["links", "tools", "uninstall"]], ["journal", ["links", "tools", "uninstall"]], ["proof-kind", ["links"]]]
  for row in rows {
    let kind = row[0].require(Str)?
    for command in row[1].require(List[Str])? {
      rig.reset_home(c)?
      let disputed = disagreeing(c, kind)?
      let before = home_tree(c)?
      let ran = sync(c, if command == "tools" { [command, "fd"] } else { [command] }, 1)?
      xp.same_json("home", home_tree(c)?, before)?
      xp.check(c.fixture, {stdout: ran.out, stderr: last_lines(ran.err)})?
      xp.same_json("message", last_lines(ran.err), [f"sync: {conflict_detail(c, disputed)}"])?
    }
  }
  Ok()
}

proc plan_and_doctor_report_an_unfolded_record_and_never_migrate_it(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let legacy = fp"{state_dir(c)}/make/dl-owned"
  for name in ["fold", "adopt", "conflict"] {
    rig.reset_home(c)?
    var expected = ownership_task("apply", f"{previous_of(c)} is not folded into {record_of(c)}; run apply to migrate")
    if name == "fold" {
      let _ = sync(c, ["tools", "fd"])?
      old_layout(c, ["links"])?
    } else if name == "adopt" {
      write_record(legacy, f"F\t{c.root}/home/.bashrc\n")?
      expected = ownership_task("apply", f"{legacy} is not adopted as {record_of(c)}; run apply to migrate")
    } else {
      expected = ownership_task("conflict", conflict_detail(c, disagreeing(c, "proof")?))
    }
    let state = ownership_paths(c)?
    let before = files(c)?
    let reports: List[Any] = [ownership_tasks(c, "plan", if name == "conflict" { 1 } else { 0 })?, ownership_tasks(c, "doctor", 1)?]
    xp.check(c.fixture, reports)?
    xp.same_json(f"{name} reports", reports, [[expected], [expected]])?
    xp.same_json(f"{name} paths", ownership_paths(c)?, state)?
    xp.same_json(f"{name} files", files(c)?, before)?
  }
  Ok()
}

type Fold = {record: Str, lines: List[Str], proofs: Map[Str], pending: Map[Str]}

proc prepare_fold(c: xp.Case) -> Result[Unit, Error] {
  let rows: List[Fold] = [
    {record: previous_of(c).display(), lines: ["F\t/outside/link", "E\t/outside/dir", "D\t/outside/shared", "D\t/outside/kind"],
     proofs: {"/outside/link": "l", "/outside/shared": "s"}, pending: {"a.json": "pending-a\n"}},
    {record: record_of(c).display(), lines: ["D\t/outside/tool", "D\t/outside/shared", "F\t/outside/kind"],
     proofs: {"/outside/tool": "t", "/outside/shared": "s"}, pending: {"b.json": "pending-b\n"}},
  ]
  for row in rows {
    let record = Path(row.record)
    var text = ""
    for line in row.lines { text += line + "\n" }
    write_record(record, text)?
    var entries: Map[Any] = {}
    for pair in row.proofs { entries = entries.set(pair.key, proof_entry("F", pair.value)) }
    write_manifest(record, entries)?
    journal_of(record).mkdir()?
    for pair in row.pending { fp"{journal_of(record)}/{pair.key}".write(pair.value)? }
  }
  Ok()
}

proc restore(c: xp.Case, left: Map[Any]) -> Result[Unit, Error] {
  let home = fp"{c.root}/home"
  for base in [state_dir(c), fp"{home}/.local/state"] { base.remove()? }
  for pair in left {
    let entry = pair.value.require(List[Any])?
    let target = fp"{home}/{pair.key}"
    if entry.get(0)?.require(Str)? == "dir" {
      target.mkdir(parents: true)?
    } else {
      target.parent().mkdir(parents: true)?
      let raw = entry.get(2)?.require(Str)?
      let token = xp.ROOT_TOKEN
      let text = raw.replace(token, with: c.root.display())
      target.write(text)?
    }
    set_mode(c, entry.get(1)?.require(Int)?, target)?
  }
  Ok()
}

proc every_interrupted_fold_completes_the_same_way(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  var step = 0
  var finished = false
  while !finished {
    rig.reset_home(c)?
    prepare_fold(c)?
    let left = xp.given(c.fixture)?.require(Map[Any])?
    restore(c, left.get("left")?.require(Map[Any])?)?
    finished = left.get("finished")?.require(Bool)?
    let ran = sync(c, ["uninstall"], 1)?
    let previous = previous_of(c)
    xp.expect(!(xp.has_entry(previous) or xp.has_entry(manifest_of(previous)) or xp.has_entry(journal_of(previous))), f"step {step}: the earlier record survived")?
    xp.same_json(f"step {step} record", lines(record_of(c))?,
                 ["D\t/outside/tool", "D\t/outside/shared", "F\t/outside/kind", "F\t/outside/link", "E\t/outside/dir", "D\t/outside/kind"])?
    var pending: List[Str] = []
    for entry in fs.children(journal_of(record_of(c)))? { pending = pending.push(entry.name) }
    xp.same_json(f"step {step} journal", ordered(pending), ["a.json", "b.json"])?
    xp.check(c.fixture, {state: files(c)?, stderr: last_lines(ran.err)})?
    step += 1
  }
  xp.expect(step >= 7, f"only {step} interrupted folds")
}

proc a_folded_journal_keeps_the_set_group_id_bit_its_state_directory_passes_down(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.reset_home(c)?
  let record = record_of(c)
  record.parent().mkdir(parents: true)?
  set_mode(c, 0o2755, record.parent())?
  let probe = fp"{record.parent()}/probe"
  probe.mkdir()?
  let made = xp.mode_at(probe)?
  probe.remove_dir()?
  if made.bit_and(SETGID) == 0 {
    let _ = xp.given(c.fixture)?
    return Ok()
  }
  let previous = previous_of(c)
  write_record(previous, "F\t/outside/link\n")?
  journal_of(previous).mkdir()?
  fp"{journal_of(previous)}/a.json".write("pending-a\n")?
  let _ = sync(c, ["uninstall"], 1)?
  xp.expect(!xp.has_entry(journal_of(previous)), "the earlier journal survived")?
  let mode = rig.oct_text(xp.mode_at(journal_of(record))?)
  xp.check(c.fixture, mode)?
  xp.same("journal mode", mode, "0o2700")
}

proc spelling_of(c: xp.Case, name: Str) -> Result[Path?, Error] {
  let state = fp"{c.root}/home/.local/state"
  state.mkdir(parents: true)?
  let identity = fs.stat(state, follow_symlinks: true)?
  let spelled = if name == "firmlink" { Path("/System/Volumes/Data" + state.display()) } else { fp"{c.root}/home/.local/State" }
  match fs.stat(spelled, follow_symlinks: true) {
    Ok(found) => { if found.dev == identity.dev and found.ino == identity.ino { Ok(spelled) } else { Ok(null) } }
    Err(_) => Ok(null)
  }
}

proc one_state_directory_under_two_spellings_is_one_record(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let home = fp"{c.root}/home"
  for name in ["firmlink", "case"] {
    rig.reset_home(c)?
    let found = spelling_of(c, name)?
    guard let spelling = found else {
      let _ = xp.given(c.fixture)?
      continue
    }
    use_state(c, spelling.display())?
    let _ = sync(c, ["tools", "fd"])?
    let previous = previous_of(c)
    let claims = lines(previous)?
    let proven = proofs(previous)?
    xp.expect(f"F\t{home}/.local/bin/fd" in claims, "the record holds no claim on fd")?
    xp.same_json("plan", ownership_tasks(c, "plan", 0)?, [])?
    let _ = sync(c, ["links"])?
    xp.same_json("claims", unique(lines(previous)?), unique(claims + [f"F\t{home}/.bashrc"]))?
    xp.same_json("proofs", without(proofs(previous)?.keys(), f"{home}/.bashrc"), proven.keys())?
    xp.check(c.fixture, files(c)?)?
  }
  Ok()
}

proc refused(c: xp.Case, message: Str, unreadable: Bool = false) -> Result[Unit, Error] {
  let before_paths = ownership_paths(c)?
  let before_files = files(c)?
  if unreadable { set_mode(c, 0, previous_of(c).parent())? }
  let planned = ownership_tasks(c, "plan", 1)
  let ran = sync(c, ["links"], 1)
  if unreadable { set_mode(c, 0o755, previous_of(c).parent())? }
  let plan = planned?
  let attempt = ran?
  xp.same_json("plan", plan, [ownership_task("conflict", message)])?
  xp.same_json("message", last_lines(attempt.err), [f"sync: {message}"])?
  xp.same_json("paths", without_leases(ownership_paths(c)?), without_leases(before_paths))?
  xp.same_json("files", files(c)?, before_files)?
  xp.check(c.fixture, {plan: plan, stdout: attempt.out, stderr: last_lines(attempt.err)})
}

proc unsafe_state_is_refused_by_plan_and_a_mutating_run(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let legacy = fp"{state_dir(c)}/make/dl-owned"
  let elsewhere = fp"{c.root}/home/elsewhere"
  let previous = previous_of(c)
  let record = record_of(c)
  rig.reset_home(c)?
  legacy.parent().mkdir(parents: true)?
  elsewhere.write("F\t/outside/x\n")?
  legacy.symlink(to: elsewhere)?
  refused(c, f"symlinked legacy ownership record: {legacy}")?
  rig.reset_home(c)?
  previous.mkdir(parents: true)?
  refused(c, f"invalid ownership state: {previous}")?
  rig.reset_home(c)?
  write_record(previous, "F\t/outside/x\n")?
  record.parent().mkdir(parents: true)?
  elsewhere.write("F\t/outside/y\n")?
  record.symlink(to: elsewhere)?
  refused(c, f"refusing symlinked ownership state: {record}")?
  rig.reset_home(c)?
  write_record(previous, "F\t/outside/x\n")?
  manifest_of(previous).write("{\"schema\": 2, \"entries\": {}}")?
  refused(c, f"unrecognized ownership manifest: {manifest_of(previous)}")
}

proc unreadable_state_is_refused_by_plan_and_a_mutating_run(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.reset_home(c)?
  write_record(previous_of(c), "F\t/outside/x\n")?
  refused(c, f"{previous_of(c)}: Permission denied (os error 13)", unreadable: true)
}

proc state_home_spelled_with_a_trailing_slash_or_dot_names_the_same_record(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  for spelling in [f"{state_dir(c)}/", f"{c.root}/home/./.xdg-state", f"{c.root}/home//.xdg-state/."] {
    use_state(c, spelling)?
    rig.reset_home(c)?
    let disputed = disagreeing(c, "proof")?
    let tasks = ownership_tasks(c, "plan", 1)?
    xp.check(c.fixture, tasks)?
    xp.same_json("tasks", tasks, [ownership_task("conflict", conflict_detail(c, disputed))])?
  }
  Ok()
}

proc record_bytes_that_are_not_utf8_fold_unchanged(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.reset_home(c)?
  let previous = previous_of(c)
  let record = record_of(c)
  previous.parent().mkdir(parents: true)?
  let accent = rig.octets([233])?
  previous.write(bytes.concat([bytes.from_text("F\t/outside/caf"), accent, bytes.from_text("\nF\t/outside/cr\r\nF\t/outside/x\n")]))?
  record.parent().mkdir(parents: true)?
  record.write(bytes.from_text("F\t/outside/x\n"))?
  xp.same_json("plan", ownership_tasks(c, "plan", 0)?, [ownership_task("apply", f"{previous} is not folded into {record}; run apply to migrate")])?
  let _ = sync(c, ["uninstall"], 1)?
  xp.expect(!xp.has_entry(previous), "the earlier record survived")?
  let want = bytes.concat([bytes.from_text("F\t/outside/x\nF\t/outside/caf"), accent, bytes.from_text("\nF\t/outside/cr\r\n")])
  xp.expect(record.read_bytes()? == want, "the fold changed the record bytes")?
  xp.check(c.fixture, files(c)?)
}

proc blocked_manifest(c: xp.Case) -> Result[Path, Error] {
  write_record(previous_of(c), "F\t/outside/x\n")?
  let entries: Map[Any] = {}
  write_manifest(previous_of(c), entries.set("/outside/x", proof_entry("F", "x")))?
  record_of(c).parent().mkdir(parents: true)?
  Ok(record_of(c).parent())
}

proc blocked_journal(c: xp.Case) -> Result[Path, Error] {
  write_record(previous_of(c), "F\t/outside/x\n")?
  journal_of(previous_of(c)).mkdir()?
  fp"{journal_of(previous_of(c))}/a.json".write("pending-a\n")?
  journal_of(record_of(c)).mkdir(parents: true)?
  Ok(journal_of(record_of(c)))
}

proc blocked_record(c: xp.Case) -> Result[Path, Error] {
  write_record(previous_of(c), "F\t/outside/old\n")?
  write_record(record_of(c), "F\t/outside/new\n")?
  Ok(record_of(c).parent())
}

proc a_fold_that_cannot_publish_keeps_everything_it_has_not_moved(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  for name in ["manifest", "journal", "record"] {
    rig.reset_home(c)?
    let blocked = if name == "manifest" { blocked_manifest(c)? } else if name == "journal" { blocked_journal(c)? } else { blocked_record(c)? }
    lease_of(record_of(c)).write("")?
    lease_of(previous_of(c)).write("")?
    let before = files(c)?
    set_mode(c, 0o555, blocked)?
    let ran = sync(c, ["links"], 1)
    set_mode(c, 0o755, blocked)?
    let _ = ran?
    xp.same_json(f"{name} files", files(c)?, before)?
    let _ = sync(c, ["uninstall"], 1)?
    let previous = previous_of(c)
    xp.expect(!(xp.has_entry(previous) or xp.has_entry(manifest_of(previous)) or xp.has_entry(journal_of(previous))), f"{name}: the earlier record survived")?
    xp.check(c.fixture, files(c)?)?
  }
  Ok()
}

proc lease_taken(lease: Path, child: ProcessHandle) -> Result[Bool, Error] {
  for _ in range(600) {
    if process.wait_timeout([child], 0ms)? != null { return Ok(false) }
    if xp.has_entry(lease) {
      match fs.lock(lease, nonblocking: true) {
        Ok(probe) => { fs.unlock(probe)? }
        Err(_) => { return Ok(true) }
      }
    }
    time.sleep(100ms)?
  }
  Ok(false)
}

proc the_executor_waits_for_the_lease_on_the_earlier_record(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.reset_home(c)?
  let previous = previous_of(c)
  let record = record_of(c)
  write_record(previous, "F\t/outside/old\n")?
  let held = fs.lock(lease_of(previous))?
  let found = sync_env(c)?
  let command = process.command_argv("/usr/bin/env", ["/usr/bin/env", "-i"] + xp.assignments_for(found) + ["/bin/sh", f"{c.root}/sync", "uninstall"],
    cwd: c.root, stdin: p"/dev/null", stdout: fp"{c.root}/run.out", stderr: fp"{c.root}/run.err", new_session: true)
  let child = spawn command?
  defer { let _ = process.kill_group(child.pid, "KILL") }
  xp.expect(lease_taken(lease_of(record), child)?, "the run never took the record's lease")?
  time.sleep(2s)?
  xp.expect(process.wait_timeout([child], 0ms)? == null, "the run finished while the earlier record was leased")?
  xp.same_json("earlier record", lines(previous)?, ["F\t/outside/old"])?
  xp.expect(!xp.has_entry(record), "the run wrote the record before it held the lease")?
  fs.unlock(held)?
  let done = process.wait_timeout([child], 120s)?
  guard let finished = done else { return xp.fail("the run did not finish after the lease was released") }
  let code = if finished.status.signaled() { 0 - finished.status.signal_number()? } else { finished.status.exit_code()? }
  xp.same_int("exit", code, 1)?
  xp.expect(!xp.has_entry(previous), "the earlier record survived")?
  xp.same_json("record", lines(record)?, ["F\t/outside/old"])?
  xp.check(c.fixture, {exit: code, record: lines(record)?})
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let recorded = json.read(fp"{xp.fixtures()?}/{MODULE}/{UNINSTALL}.json")?.require(List[Any])?[0].require(Map[Any])?
  let observation = removal(c)?
  let installed = recorded.get("installed")?.require(Map[Any])?
  let after = recorded.get("after")?.require(Map[Any])?
  var entry = ""
  for pair in installed {
    if entry == "" and pair.value.require(Str)?.starts_with("file") { entry = pair.key }
  }
  let dropped = after.keys()[0]
  let stdout = recorded.get("stdout")?.require(Str)?
  let documents: List[Any] = [
    recorded,
    recorded.set("stdout", stdout + "x"),
    recorded.set("after", after.set("extra", "dir 755")),
    recorded.set("after", after.remove(dropped)),
    recorded.set("installed", installed.set(entry, installed.get(entry)?.require(Str)? + "0")),
    recorded.set("installed", installed.remove(entry)),
  ]
  let directory = fp"{c.scratch}/corrupted"
  directory.mkdir(parents: true)?
  for index in range(documents.len()) {
    fp"{directory}/{UNINSTALL}.json".write(json.encode([documents[index]])?)?
    let fixture = xp.open_fixture(MODULE, UNINSTALL, c.root, fp"{c.scratch}/corrupted-observed-{index}", directory)?
    let outcome = xp.check(fixture, observation)
    if index == 0 { outcome? } else { xp.refused(f"corrupted recording {index}", outcome)? }
  }
  Ok()
}

proc doctor_names_a_program_it_cannot_start(c: xp.Case) {
  start(c)
  # What the launcher and the link probe need, without the sh that doctor starts by name.
  let programs = fp"{c.root}/programs"
  programs.mkdir()
  for name in ["uname", "dirname", "git"] { fp"{programs}/{name}".symlink(to: process.which(name)?) }
  let ran = xp.exec(["/bin/sh", f"{c.root}/sync", "doctor"], sync_env(c)?.set("PATH", programs.display()), c.root)?
  xp.expect(ran.code == 1, f"expected status 1, got {ran.code}: {ran.out}{ran.err}")
  xp.has("doctor", ran.err, "executable not found: \"sh\"")
}

proc cases() -> Result[List[Str], Error] {
  let host = system.uname()?.sysname
  let root = applet.current_euid() == 0
  var found = [SERIAL, UNINSTALL, DOCTOR, FOLDS, ALIAS, CONFLICT, UNFOLDED, INTERRUPTED]
  if host == "Linux" { found = found.push(SETGID_CASE) }
  if host == "Darwin" { found = found.push(SPELLINGS) }
  found = found + [UNSAFE]
  if !root { found = found.push(UNREADABLE) }
  found = found + [TRAILING, NOT_UTF8]
  if !root { found = found.push(UNPUBLISHABLE) }
  Ok([@found, LEASE, UNSTARTABLE])
}

const REPLAY_CASES = [CORRUPTED]

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name {
    "XshOwnershipTests.test_every_serial_order_records_the_directories_the_runs_create" => every_serial_order_records_the_directories_the_runs_create(c)
    "XshOwnershipTests.test_tools_then_uninstall_removes_the_tool" => tools_then_uninstall_removes_the_tool(c)
    "XshOwnershipTests.test_links_then_doctor_check_the_record_links_wrote" => links_then_doctor_check_the_record_links_wrote(c)
    "XshOwnershipTests.test_the_executor_folds_the_earlier_record_and_uninstall_sees_every_claim" => the_executor_folds_the_earlier_record_and_uninstall_sees_every_claim(c)
    "XshOwnershipTests.test_a_state_directory_named_through_a_symlink_is_not_folded_into_itself" => a_state_directory_named_through_a_symlink_is_not_folded_into_itself(c)
    "XshOwnershipTests.test_a_conflict_is_refused_and_leaves_both_records" => a_conflict_is_refused_and_leaves_both_records(c)
    "XshOwnershipTests.test_plan_and_doctor_report_an_unfolded_record_and_never_migrate_it" => plan_and_doctor_report_an_unfolded_record_and_never_migrate_it(c)
    "XshOwnershipTests.test_every_interrupted_fold_completes_the_same_way" => every_interrupted_fold_completes_the_same_way(c)
    "XshOwnershipTests.test_a_folded_journal_keeps_the_set_group_id_bit_its_state_directory_passes_down" => a_folded_journal_keeps_the_set_group_id_bit_its_state_directory_passes_down(c)
    "XshOwnershipTests.test_one_state_directory_under_two_spellings_is_one_record" => one_state_directory_under_two_spellings_is_one_record(c)
    "XshOwnershipTests.test_unsafe_state_is_refused_by_plan_and_a_mutating_run" => unsafe_state_is_refused_by_plan_and_a_mutating_run(c)
    "XshOwnershipTests.test_unreadable_state_is_refused_by_plan_and_a_mutating_run" => unreadable_state_is_refused_by_plan_and_a_mutating_run(c)
    "XshOwnershipTests.test_state_home_spelled_with_a_trailing_slash_or_dot_names_the_same_record" => state_home_spelled_with_a_trailing_slash_or_dot_names_the_same_record(c)
    "XshOwnershipTests.test_record_bytes_that_are_not_utf8_fold_unchanged" => record_bytes_that_are_not_utf8_fold_unchanged(c)
    "XshOwnershipTests.test_a_fold_that_cannot_publish_keeps_everything_it_has_not_moved" => a_fold_that_cannot_publish_keeps_everything_it_has_not_moved(c)
    "XshOwnershipTests.test_the_executor_waits_for_the_lease_on_the_earlier_record" => the_executor_waits_for_the_lease_on_the_earlier_record(c)
    "XshOwnershipTests.test_doctor_names_a_program_it_cannot_start" => doctor_names_a_program_it_cannot_start(c)
    "XshOwnershipTests.test_a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, cases()?, REPLAY_CASES, dispatch, args)
