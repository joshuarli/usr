##! sync uninstall and prove through the XSH executor, replayed against fixtures recorded from the Python executor.

use xsh_prepared as xp
use xsh_tools_rig as rig

const MODULE = "test_xsh_uninstall"
const OWNER = "XshUninstallTests."
const SKIPPED = [".local/share/buildlib/cache", "Library"]
const REFUSAL = "unverified or modified managed path"

const REMOVES = "XshUninstallTests.test_removes_verified_installs_and_both_records"
const MODIFIED = "XshUninstallTests.test_modified_install_preserves_every_file"
const FOREIGN = "XshUninstallTests.test_unrecorded_foreign_file_survives"
const OUTSIDE = "XshUninstallTests.test_refuses_recorded_paths_outside_the_home"
const DIRECTORIES = "XshUninstallTests.test_removes_verified_directories_and_empty_owned_directories"
const CHANGED = "XshUninstallTests.test_changed_directory_preserves_every_file"
const KACHE = "XshUninstallTests.test_removes_a_verified_kache_through_its_uninstaller"
const PYCACHE = "XshUninstallTests.test_runtime_written_pycache_does_not_block_uninstall"
const COUNTED = "XshUninstallTests.test_a_proof_recorded_with_its_pycache_counted_still_verifies"
const PRUNED = "XshUninstallTests.test_a_pycache_pruned_proof_still_refuses_changed_sources"
const SHARED = "XshUninstallTests.test_a_shared_cache_other_tools_write_into_does_not_block_uninstall"
const OUTSIDE_CACHE = "XshUninstallTests.test_a_changed_tree_outside_a_cache_is_still_refused"
const PROVE = "XshUninstallTests.test_prove_records_the_proofs_older_records_lack"
const DRIFTED = "XshUninstallTests.test_prove_accepts_a_drifted_path_only_when_asked"
const FAILED = "XshUninstallTests.test_a_failed_install_never_lets_prove_and_uninstall_delete_a_users_launcher"
const INTENT = "XshUninstallTests.test_prove_leaves_an_install_intent_alone_and_the_next_install_proves_it"
const STALE = "XshUninstallTests.test_prove_clears_a_stale_intent_whose_path_is_gone"
const SYMLINKED = "XshUninstallTests.test_a_cache_directory_through_a_symlinked_parent_keeps_its_tree"
const OTHER_CACHE = "XshUninstallTests.test_a_changed_directory_under_the_cache_other_than_pi_releases_is_refused"
const TARGET = "XshUninstallTests.test_refuses_a_target_other_than_home"
const CORRUPTED = "XshUninstallTests.test_a_corrupted_fixture_fails_the_replay"

type Seen = {observation: Map[Any], before: Map[Str], after: Map[Str], ran: xp.Run}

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

proc owned_of(c: xp.Case) -> Path {
  fp"{c.root}/home/.local/state/sync/dl-owned"
}

proc manifest_of(c: xp.Case) -> Path {
  fp"{c.root}/home/.local/state/sync/dl-owned.verified.json"
}

proc home_of(c: xp.Case) -> Path {
  fp"{c.root}/home"
}

proc home_tree(c: xp.Case) -> Result[Map[Str], Error] {
  xp.tree(home_of(c), c.root, SKIPPED)
}

proc last_lines(text: Str) -> List[Str] {
  let all = rig.lines_of(text)
  if all.len() == 0 { [] } else { [all[all.len() - 1]] }
}

proc sync(c: xp.Case, arguments: List[Str], status: Int = 0) -> Result[xp.Run, Error] {
  rig.sync(c, arguments, status)
}

proc owned_lines(c: xp.Case) -> Result[List[Str], Error] {
  Ok(rig.lines_of(owned_of(c).read_text()?))
}

proc installed(c: xp.Case, prepare: proc(c: xp.Case) -> Result[Unit, Error]) -> Result[Map[Str], Error] {
  rig.reset_home(c)?
  let _ = sync(c, ["tools", "fd"])?
  prepare(c)?
  home_tree(c)
}

proc nothing(c: xp.Case) -> Result[Unit, Error] {
  Ok()
}

proc observe(c: xp.Case, status: Int = 0, prepare: proc(c: xp.Case) -> Result[Unit, Error] = nothing) -> Result[Seen, Error] {
  let before = installed(c, prepare)?
  let ran = sync(c, ["uninstall"], status)?
  let after = home_tree(c)?
  let observation: Map[Any] = {before: before, after: after, stdout: ran.out, stderr: last_lines(ran.err), exit: ran.code}
  Ok(Seen(observation: observation, before: before, after: after, ran: ran))
}

proc compare(c: xp.Case, status: Int = 0, prepare: proc(c: xp.Case) -> Result[Unit, Error] = nothing) -> Result[Seen, Error] {
  let seen = observe(c, status, prepare)?
  xp.check(c.fixture, seen.observation)?
  Ok(seen)
}

proc record(c: xp.Case, line: Str) -> Result[Unit, Error] {
  let owned = owned_of(c)
  owned.write(owned.read_text()? + line + "\n")
}

proc claim_kind(kind: Str) -> xp.ClaimKind {
  if kind == "D" { .Directory } else { .Key }
}

proc seal(c: xp.Case) -> Result[Unit, Error] {
  var entries = json.read(manifest_of(c))?.require(Map[Any])?.get("entries")?.require(Map[Any])?
  for line in owned_lines(c)? {
    let parts = line.split("\t", maxsplit: 1)
    if parts.len() == 2 and (parts[0] == "D" or parts[0] == "K") {
      let proof: Any = {kind: parts[0], fingerprint: xp.fingerprint(Path(parts[1]), claim_kind(parts[0]))?}
      entries = entries.set(parts[1], proof)
    }
  }
  manifest_of(c).write(json.encode({schema: 1, entries: entries})?)
}

proc has_line(text: Str, needle: Str) -> Bool {
  needle in text
}

proc removes_verified_installs_and_both_records(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let seen = compare(c)?
  xp.expect(".local/state/sync/dl-owned" in seen.before, "the install recorded nothing")?
  xp.expect([name for name in seen.before.keys() if name.starts_with(".local/bin/fd")].len() > 0, "no fd launcher was installed")?
  xp.same_json("what remains", [name for name in seen.after.keys() if name.starts_with(".local/bin/fd") or name.starts_with(".local/state/sync/dl-owned")],
               [".local/state/sync/dl-owned.lock"])
}

proc modify_install(c: xp.Case) -> Result[Unit, Error] {
  let target = fp"{home_of(c)}/.local/bin/fd".resolve()?
  set_mode(c, 0o755, target)?
  target.write("#!/bin/sh\nexit 3\n")
}

proc modified_install_preserves_every_file(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let seen = compare(c, 1, modify_install)?
  xp.same_json("home", seen.after, seen.before)?
  xp.has("refusal", seen.ran.err, REFUSAL)?
  xp.has("preserved", seen.ran.err, "preserving all files")
}

proc add_foreign(c: xp.Case) -> Result[Unit, Error] {
  fp"{home_of(c)}/.local/bin/mine".write("keep")
}

proc unrecorded_foreign_file_survives(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let seen = compare(c, 0, add_foreign)?
  xp.expect(".local/bin/mine" in seen.after, "uninstall removed a file it never recorded")
}

proc plant_unsafe(c: xp.Case) -> Result[Unit, Error] {
  fp"{home_of(c)}/escape".symlink(to: fp"{c.root}/outside")?
  fp"{home_of(c)}/dangling".symlink(to: fp"{c.root}/outside/missing")?
  record(c, fp"{c.root}/unsafe-line".read_text()?)
}

proc refuses_recorded_paths_outside_the_home(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let outside = fp"{c.root}/outside"
  outside.mkdir()?
  fp"{outside}/victim".write("keep")?
  let home = home_of(c)
  let cases: List[List[Str]] = [
    [f"F\t{outside}/victim", "unsafe recorded uninstall path"],
    [f"F\t{home}/../outside/victim", "unsafe recorded uninstall path"],
    ["F\trelative/victim", "unsafe recorded uninstall path"],
    [f"F\t{home}/escape/victim", "recorded uninstall path escapes its owner"],
    [f"F\t{home}/dangling/victim", "recorded uninstall path escapes its owner"],
    [f"K\t{home}/.local/bin/kache", "unrecognized kache ownership path"],
  ]
  for row in cases {
    let line = row[0]
    fp"{c.root}/unsafe-line".write(line)?
    let seen = compare(c, 1, plant_unsafe)?
    xp.same_json(f"home for {line}", seen.after, seen.before)?
    xp.has(line, seen.ran.err, row[1])?
    xp.same("victim", fp"{outside}/victim".read_text()?, "keep")?
  }
  Ok()
}

proc owned_tree(c: xp.Case) -> Result[Unit, Error] {
  let home = home_of(c)
  let owned = fp"{home}/.local/share/owned-tree"
  fp"{owned}/nested".mkdir(parents: true)?
  fp"{owned}/nested/file".write("x")?
  let empty = fp"{home}/.local/share/empty/inner"
  empty.mkdir(parents: true)?
  let kept = fp"{home}/.local/share/kept"
  kept.mkdir(parents: true)?
  fp"{kept}/user".write("mine")?
  record(c, f"D\t{owned}")?
  record(c, f"E\t{empty.parent()}")?
  record(c, f"E\t{empty}")?
  record(c, f"E\t{kept}")?
  seal(c)
}

proc removes_verified_directories_and_empty_owned_directories(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let seen = compare(c, 0, owned_tree)?
  xp.expect(".local/share/owned-tree/nested/file" in seen.before, "the tree was not installed")?
  xp.expect(".local/share/owned-tree/nested/file" not in seen.after, "uninstall left the owned tree")?
  xp.expect(".local/share/kept/user" in seen.after, "uninstall removed a user file")?
  xp.expect(!xp.has_entry(fp"{home_of(c)}/.local/share/empty"), "uninstall left the empty owned directories")?
  xp.expect(!xp.has_entry(fp"{home_of(c)}/.local/share/owned-tree"), "uninstall left the owned directory")
}

proc changed_tree(c: xp.Case) -> Result[Unit, Error] {
  let owned = fp"{home_of(c)}/.local/share/owned-tree"
  owned.mkdir(parents: true)?
  fp"{owned}/file".write("x")?
  record(c, f"D\t{owned}")?
  seal(c)?
  fp"{owned}/added".write("y")
}

proc changed_directory_preserves_every_file(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let seen = compare(c, 1, changed_tree)?
  xp.same_json("home", seen.after, seen.before)?
  xp.has("refusal", seen.ran.err, REFUSAL)
}

proc plant_kache(c: xp.Case) -> Result[Unit, Error] {
  let binary = fp"{home_of(c)}/.cargo/bin/kache"
  binary.parent().mkdir(parents: true)?
  binary.write("#!/bin/sh\n", 0o755)?
  record(c, f"K\t{binary}")?
  seal(c)
}

proc removes_a_verified_kache_through_its_uninstaller(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  rig.script(c, "dotfiles/base/.local/bin/setup-kache", "#!/bin/sh\n[ \"$*\" = \"uninstall --purge\" ] || exit 9\nrm \"$HOME/.cargo/bin/kache\"\necho purged\n")?
  let seen = compare(c, 0, plant_kache)?
  xp.expect(".cargo/bin/kache" in seen.before, "kache was not planted")?
  xp.expect(".cargo/bin/kache" not in seen.after, "uninstall left kache")?
  xp.has("uninstaller output", seen.ran.out, "purged")
}

proc python_payload(c: xp.Case) -> Result[Path, Error] {
  rig.reset_home(c)?
  let _ = sync(c, ["tools", "python3"])?
  Ok(fp"{home_of(c)}/.local/bin/python3.15".resolve()?.parent().parent())
}

proc runtime_written_pycache_does_not_block_uninstall(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let payload = python_payload(c)?
  fp"{payload}/bin/__pycache__".mkdir()?
  fp"{payload}/bin/__pycache__/os.cpython-315.pyc".write(bytes.from_text("compiled by running the interpreter"))?
  let _ = sync(c, ["uninstall"])?
  xp.expect(!xp.has_entry(payload), "uninstall left the payload")?
  xp.expect(xp.kind_at(fp"{home_of(c)}/.local/bin/python3.15") != "symlink", "uninstall left the python3.15 link")
}

proc a_proof_recorded_with_its_pycache_counted_still_verifies(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let payload = python_payload(c)?
  fp"{payload}/bin/__pycache__".mkdir()?
  fp"{payload}/bin/__pycache__/os.pyc".write(bytes.from_text("compiled before the proof"))?
  var entries = json.read(manifest_of(c))?.require(Map[Any])?.get("entries")?.require(Map[Any])?
  let proof: Any = {kind: "D", fingerprint: xp.fingerprint(payload, .Directory, exact: true)?}
  entries = entries.set(payload.display(), proof)
  manifest_of(c).write(json.encode({schema: 1, entries: entries})?)?
  let _ = sync(c, ["uninstall"])?
  xp.expect(!xp.has_entry(payload), "uninstall left the payload")
}

proc a_pycache_pruned_proof_still_refuses_changed_sources(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let payload = python_payload(c)?
  fp"{payload}/bin/__pycache__".mkdir()?
  fp"{payload}/bin/os.py".write("tampered\n")?
  let ran = sync(c, ["uninstall"], 1)?
  xp.has("refusal", ran.err, REFUSAL)?
  xp.expect(xp.has_dir(payload), "uninstall removed the changed payload")
}

proc shared_cache(c: xp.Case) -> Result[Unit, Error] {
  let cache = fp"{home_of(c)}/.cache/usr/pi-releases"
  cache.mkdir(parents: true)?
  fp"{cache}/pinned.tar.xz".write("archive")?
  record(c, f"D\t{cache}")?
  seal(c)?
  fp"{cache}/companion.tar.xz".write("written by another tool")?
  fp"{cache}/SHA256SUMS".write("sums")
}

proc a_shared_cache_other_tools_write_into_does_not_block_uninstall(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let seen = observe(c, 0, shared_cache)?
  xp.expect(".cache/usr/pi-releases/companion.tar.xz" in seen.before, "the companion file was not written")?
  xp.expect(".cache/usr/pi-releases" not in seen.after, "uninstall left the shared cache")
}

proc outside_cache_tree(c: xp.Case) -> Result[Unit, Error] {
  let tree = fp"{home_of(c)}/.local/share/usr/owned"
  tree.mkdir(parents: true)?
  fp"{tree}/file".write("x")?
  record(c, f"D\t{tree}")?
  seal(c)?
  fp"{tree}/added".write("y")
}

proc a_changed_tree_outside_a_cache_is_still_refused(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let seen = observe(c, 1, outside_cache_tree)?
  xp.same_json("home", seen.after, seen.before)?
  xp.has("refusal", seen.ran.err, REFUSAL)
}

proc prove_records_the_proofs_older_records_lack(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let _ = installed(c, nothing)?
  manifest_of(c).unlink()?
  let before = home_tree(c)?
  let refused = sync(c, ["uninstall"], 1)?
  xp.has("refusal", refused.err, REFUSAL)?
  xp.same_json("home", home_tree(c)?, before)?
  let proved = sync(c, ["prove"])?
  xp.has("proved", proved.out, f"proved: {home_of(c)}/.local/bin/fd")?
  xp.expect(xp.has_file(manifest_of(c)), "prove wrote no manifest")?
  let _ = sync(c, ["uninstall"])?
  xp.expect(xp.kind_at(fp"{home_of(c)}/.local/bin/fd") != "symlink", "uninstall left the fd link")
}

proc prove_accepts_a_drifted_path_only_when_asked(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let _ = installed(c, nothing)?
  let target = fp"{home_of(c)}/.local/bin/fd".resolve()?
  set_mode(c, 0o755, target)?
  target.write("#!/bin/sh\nexit 3\n")?
  var payload = ""
  for line in owned_lines(c)? {
    if payload == "" and line.starts_with("D\t") and "/buildlib/cache/fd/" in line { payload = line.split("\t", maxsplit: 1)[1] }
  }
  xp.expect(payload != "", "no fd payload was recorded")?
  let kept = sync(c, ["prove"])?
  xp.lacks("kept", kept.out, "proved:")?
  xp.has("drifted", kept.out, f"drifted: {payload}")?
  let _ = sync(c, ["uninstall"], 1)?
  xp.expect(xp.has_file(manifest_of(c)), "the manifest vanished")?
  let accepted = sync(c, ["prove", "--drifted"])?
  xp.has("accepted", accepted.out, f"proved: {payload}")?
  let _ = sync(c, ["uninstall"])?
  Ok()
}

proc interrupted_install(c: xp.Case, user_file: Bool) -> Result[Path, Error] {
  rig.reset_home(c)?
  let bin_dir = fp"{home_of(c)}/.local/bin"
  bin_dir.mkdir(parents: true)?
  let launcher = fp"{bin_dir}/fd"
  if user_file { launcher.write("the user's own fd\n")? }
  set_mode(c, 0o555, bin_dir)?
  let ran = xp.exec(["/bin/sh", f"{c.root}/sync", "tools", "fd"], rig.environment(c)?, c.root)
  set_mode(c, 0o755, bin_dir)?
  let attempt = ran?
  xp.expect(attempt.code != 0, f"the interrupted install succeeded: {attempt.out}{attempt.err}")?
  Ok(launcher)
}

proc a_failed_install_never_lets_prove_and_uninstall_delete_a_users_launcher(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let launcher = interrupted_install(c, true)?
  xp.expect(f"F\t{launcher}" not in owned_lines(c)?, "the failed install claimed the user's launcher")?
  let proved = sync(c, ["prove", "--drifted"])?
  xp.lacks("proved", proved.out, "proved:")?
  let _ = sync(c, ["uninstall"])?
  xp.same("launcher", launcher.read_text()?, "the user's own fd\n")
}

proc prove_clears_a_stale_intent_whose_path_is_gone(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let _ = interrupted_install(c, false)?
  var lines: List[Str] = []
  for line in owned_lines(c)? {
    if line.starts_with("D\t") or line.starts_with("F\t") { lines = lines.push(line) }
  }
  xp.expect(lines.len() > 0, "the interrupted install recorded no intent")?
  var gone: List[Str] = []
  var present: List[Str] = []
  for line in lines {
    let item = Path(line.split("\t", maxsplit: 1)[1])
    if xp.has_entry(item) { present = present.push(line) } else { gone = gone.push(line) }
  }
  xp.expect(gone.len() > 0, "no intent path is absent")?
  xp.expect(present.len() > 0, "no intent path exists")?
  let proved = sync(c, ["prove"])?
  xp.same_int("prove exit", proved.code, 0)?
  for line in gone { xp.has("cleared", proved.out, f"cleared stale intent: {line.split("\t", maxsplit: 1)[1]}")? }
  for line in present { xp.has("intent", proved.out, f"intent: {line.split("\t", maxsplit: 1)[1]}")? }
  let after = owned_lines(c)?
  for line in gone { xp.expect(line not in after, f"stale intent still recorded: {line}")? }
  for line in present { xp.expect(line in after, f"present intent dropped: {line}")? }
  let again = sync(c, ["prove"])?
  xp.lacks("second prove", again.out, "cleared stale intent")
}

proc prove_leaves_an_install_intent_alone_and_the_next_install_proves_it(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let launcher = interrupted_install(c, false)?
  var intents: List[Str] = []
  for line in owned_lines(c)? {
    if line.starts_with("D\t") or line.starts_with("F\t") { intents = intents.push(line.split("\t", maxsplit: 1)[1]) }
  }
  xp.expect(intents.len() > 0, "the interrupted install recorded no intent")?
  let proved = sync(c, ["prove", "--drifted"])?
  xp.lacks("proved", proved.out, "proved:")?
  let present = [item for item in intents if xp.has_entry(Path(item))]
  xp.expect(present.len() > 0, "no intent path exists")?
  for item in present { xp.has("intent", proved.out, f"intent: {item}")? }
  let _ = sync(c, ["tools", "fd"])?
  xp.expect(xp.kind_at(launcher) == "symlink", "the next install left no launcher")?
  let _ = sync(c, ["uninstall"])?
  xp.expect(xp.kind_at(launcher) != "symlink", "uninstall left the launcher")
}

proc a_cache_directory_through_a_symlinked_parent_keeps_its_tree(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  rig.reset_home(c)?
  let _ = sync(c, ["tools", "fd"])?
  let real = fp"{home_of(c)}/real-cache/usr/pi-releases"
  real.mkdir(parents: true)?
  fp"{real}/pinned.tar.xz".write("archive")?
  fp"{home_of(c)}/.cache".symlink(to: fp"{home_of(c)}/real-cache")?
  record(c, f"D\t{home_of(c)}/.cache/usr/pi-releases")?
  let _ = sync(c, ["uninstall"], 1)?
  xp.same("archive", fp"{real}/pinned.tar.xz".read_text()?, "archive")
}

proc other_cache_tree(c: xp.Case) -> Result[Unit, Error] {
  let tree = fp"{home_of(c)}/.cache/usr/other"
  tree.mkdir(parents: true)?
  fp"{tree}/file".write("x")?
  record(c, f"D\t{tree}")?
  seal(c)?
  fp"{tree}/added".write("y")
}

proc a_changed_directory_under_the_cache_other_than_pi_releases_is_refused(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let seen = observe(c, 1, other_cache_tree)?
  xp.same_json("home", seen.after, seen.before)?
  xp.has("refusal", seen.ran.err, REFUSAL)
}

proc refuses_a_target_other_than_home(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let other = fp"{c.root}/other"
  other.mkdir()?
  let before = installed(c, nothing)?
  rig.setenv(c, "TARGET", other.display())?
  let ran = sync(c, ["uninstall"], 1)?
  let after = home_tree(c)?
  let observation: Map[Any] = {before: before, after: after, stdout: ran.out, stderr: last_lines(ran.err), exit: ran.code}
  xp.check(c.fixture, observation)?
  xp.same_json("home", after, before)?
  xp.has("refusal", ran.err, "TARGET different from HOME")
}

type Corruption = {where: Str, value: Any}

proc dropped(table: Map[Any], key: Str) -> Map[Any] {
  table.remove(key)
}

proc corruptions(value: Any, where: Str) -> Result[List[Corruption], Error] {
  var found: List[Corruption] = []
  if let Ok(table) = value.require(Map[Any]) {
    for pair in table {
      found = found.push(Corruption(where: f"{where}/{pair.key} dropped", value: dropped(table, pair.key)))
      for inner in corruptions(pair.value, f"{where}/{pair.key}")? {
        found = found.push(Corruption(where: inner.where, value: table.set(pair.key, inner.value)))
      }
    }
    return Ok(found)
  }
  if let Ok(items) = value.require(List[Any]) {
    found = found.push(Corruption(where: f"{where}[+]", value: items.push("extra")))
    for index in range(items.len()) {
      for inner in corruptions(items[index], f"{where}[{index}]")? {
        var changed: List[Any] = []
        for position in range(items.len()) { changed = changed.push(if position == index { inner.value } else { items[position] }) }
        found = found.push(Corruption(where: inner.where, value: changed))
      }
    }
    return Ok(found)
  }
  if let Ok(text) = value.require(Str) { return Ok([Corruption(where: where, value: text + "x")]) }
  if let Ok(number) = value.require(Int) { return Ok([Corruption(where: where, value: number + 1)]) }
  Ok(found)
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let recorded = json.read(fp"{xp.fixtures()?}/{MODULE}/{REMOVES}.json")?.require(List[Any])?
  let seen = observe(c)?
  let directory = fp"{c.scratch}/corrupted"
  directory.mkdir(parents: true)?
  fp"{directory}/{REMOVES}.json".write(json.encode(recorded)?)?
  let replayed = xp.open_fixture(MODULE, REMOVES, c.root, fp"{c.scratch}/corrupted-observed", directory)?
  xp.check(replayed, seen.observation)?
  let mutated = corruptions(recorded[0], "")?
  xp.expect(mutated.len() > 40, f"only {mutated.len()} corruptions")?
  for index in range(mutated.len()) {
    fp"{directory}/{REMOVES}.json".write(json.encode([mutated[index].value])?)?
    let fixture = xp.open_fixture(MODULE, REMOVES, c.root, fp"{c.scratch}/corrupted-observed-{index}", directory)?
    xp.refused(f"corruption {mutated[index].where}", xp.check(fixture, seen.observation))?
  }
  Ok()
}

const CASES = [REMOVES, MODIFIED, FOREIGN, OUTSIDE, DIRECTORIES, CHANGED, KACHE, PYCACHE, COUNTED, PRUNED, SHARED, OUTSIDE_CACHE, PROVE, DRIFTED, FAILED, INTENT, STALE,
               SYMLINKED, OTHER_CACHE, TARGET]
const REPLAY_CASES = [CORRUPTED]

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name {
    "XshUninstallTests.test_removes_verified_installs_and_both_records" => removes_verified_installs_and_both_records(c)
    "XshUninstallTests.test_modified_install_preserves_every_file" => modified_install_preserves_every_file(c)
    "XshUninstallTests.test_unrecorded_foreign_file_survives" => unrecorded_foreign_file_survives(c)
    "XshUninstallTests.test_refuses_recorded_paths_outside_the_home" => refuses_recorded_paths_outside_the_home(c)
    "XshUninstallTests.test_removes_verified_directories_and_empty_owned_directories" => removes_verified_directories_and_empty_owned_directories(c)
    "XshUninstallTests.test_changed_directory_preserves_every_file" => changed_directory_preserves_every_file(c)
    "XshUninstallTests.test_removes_a_verified_kache_through_its_uninstaller" => removes_a_verified_kache_through_its_uninstaller(c)
    "XshUninstallTests.test_runtime_written_pycache_does_not_block_uninstall" => runtime_written_pycache_does_not_block_uninstall(c)
    "XshUninstallTests.test_a_proof_recorded_with_its_pycache_counted_still_verifies" => a_proof_recorded_with_its_pycache_counted_still_verifies(c)
    "XshUninstallTests.test_a_pycache_pruned_proof_still_refuses_changed_sources" => a_pycache_pruned_proof_still_refuses_changed_sources(c)
    "XshUninstallTests.test_a_shared_cache_other_tools_write_into_does_not_block_uninstall" => a_shared_cache_other_tools_write_into_does_not_block_uninstall(c)
    "XshUninstallTests.test_a_changed_tree_outside_a_cache_is_still_refused" => a_changed_tree_outside_a_cache_is_still_refused(c)
    "XshUninstallTests.test_prove_records_the_proofs_older_records_lack" => prove_records_the_proofs_older_records_lack(c)
    "XshUninstallTests.test_prove_accepts_a_drifted_path_only_when_asked" => prove_accepts_a_drifted_path_only_when_asked(c)
    "XshUninstallTests.test_a_failed_install_never_lets_prove_and_uninstall_delete_a_users_launcher" => a_failed_install_never_lets_prove_and_uninstall_delete_a_users_launcher(c)
    "XshUninstallTests.test_prove_leaves_an_install_intent_alone_and_the_next_install_proves_it" => prove_leaves_an_install_intent_alone_and_the_next_install_proves_it(c)
    "XshUninstallTests.test_prove_clears_a_stale_intent_whose_path_is_gone" => prove_clears_a_stale_intent_whose_path_is_gone(c)
    "XshUninstallTests.test_a_cache_directory_through_a_symlinked_parent_keeps_its_tree" => a_cache_directory_through_a_symlinked_parent_keeps_its_tree(c)
    "XshUninstallTests.test_a_changed_directory_under_the_cache_other_than_pi_releases_is_refused" => a_changed_directory_under_the_cache_other_than_pi_releases_is_refused(c)
    "XshUninstallTests.test_refuses_a_target_other_than_home" => refuses_a_target_other_than_home(c)
    "XshUninstallTests.test_a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, CASES, REPLAY_CASES, dispatch, args)
