##! sync_pi_tasks pi-auth and pi-extensions tasks, replayed against fixtures recorded from Python sync.

use sync_pi_tasks
use xsh_prepared as xp

const MODULE = "test_xsh_pi_tasks"
const SEEDS = "PiTaskTests.test_auth_seeds_a_missing_file_and_reports_current"
const PRESERVES = "PiTaskTests.test_auth_preserves_existing_entries_order_and_values"
const ABSOLUTE = "PiTaskTests.test_auth_honours_an_absolute_agent_directory_only"
const REFUSES = "PiTaskTests.test_auth_refuses_symlinked_and_unreadable_files"
const EXTENSIONS = "PiTaskTests.test_extensions_require_an_empty_package_list"
const CORRUPTED = "PiTaskTests.test_a_corrupted_fixture_fails_the_replay"
const AUTH_FILE = "home/.pi/agent/auth.json"
const READY = "true false opencode-go provider configured"
const PRIOR = r"""{
  "zeta": {"type": "oauth", "note": "café ☃"},
  "alpha": [1, 2.50, 1e400],
  "zeta": 3
}
"""
const BAD_PACKAGES = "Pi npm/git/package installs are forbidden by offline usr runtime"
const NOT_AN_ARRAY = "Pi packages must be an array"

proc lane_of(c: xp.Case) -> Result[Path, Error] {
  let lane = fp"{c.root}/lane"
  fp"{lane}/home".mkdir(parents: true)?
  fp"{lane}/usr/dotfiles/base/.pi/agent".mkdir(parents: true)?
  Ok(lane)
}

proc put(c: xp.Case, relative: Str, data: Bytes) -> Result[Unit, Error] {
  let target = fp"{lane_of(c)?}/{relative}"
  target.parent().mkdir(parents: true)?
  target.write(data)
}

proc put_text(c: xp.Case, relative: Str, text: Str) -> Result[Unit, Error] {
  put(c, relative, bytes.from_text(text))
}

proc run_task(home: Path, root: Path, task: Str, action: Str) -> Str {
  if action == "status" {
    let found = if task == "auth" { sync_pi_tasks.auth_status(home) } else { sync_pi_tasks.extensions_status(root) }
    match found {
      Ok(probe) => f"{probe.current} {probe.conflict} {probe.detail}"
      Err(failure) => f"error: {failure.message}"
    }
  } else {
    let done = if task == "auth" { sync_pi_tasks.auth_apply(home) } else { sync_pi_tasks.extensions_apply(root) }
    match done {
      Ok(_) => "ok"
      Err(failure) => f"error: {failure.message}"
    }
  }
}

proc step(c: xp.Case, fixture: xp.Fixture, extra: Map[Str], task: Str, action: Str) -> Result[Str, Error] {
  let lane = lane_of(c)?
  var variables: Map[Str] = {}
  for pair in extra { variables = variables.set(pair.key, pair.value.replace("<LANE>", with: lane.display())) }
  let found = xp.environment(c.root, variables, home: fp"{lane}/home")?
  let scoped = if "PI_CODING_AGENT_DIR" in found { found } else { found.set("PI_CODING_AGENT_DIR", "") }
  let report = env (scoped) { run_task(fp"{lane}/home", fp"{lane}/usr", task, action) }?
  let output = (report + "\n").replace(lane.display(), with: "<LANE>")
  xp.check(fixture, {stdout: output, tree: xp.tree(lane, c.root)?})?
  Ok(output.trim())
}

proc replay(c: xp.Case, fixture: xp.Fixture) -> Result[Unit, Error] {
  let _ = step(c, fixture, {}, "auth", "status")?
  Ok()
}

proc auth_seeds_a_missing_file_and_reports_current(c: xp.Case) -> Result[Unit, Error] {
  xp.same("missing", step(c, c.fixture, {}, "auth", "status")?, "false false Pi credential file missing the opencode-go provider")?
  xp.same("seeded", step(c, c.fixture, {}, "auth", "apply")?, "ok")?
  xp.same("configured", step(c, c.fixture, {}, "auth", "status")?, READY)?
  xp.same_int("credential mode", xp.mode_at(fp"{lane_of(c)?}/{AUTH_FILE}")?.bit_and(0o777), 0o600)?
  xp.same("applied again", step(c, c.fixture, {}, "auth", "apply")?, "ok")
}

proc auth_preserves_existing_entries_order_and_values(c: xp.Case) -> Result[Unit, Error] {
  put_text(c, AUTH_FILE, PRIOR)?
  xp.same("preserved", step(c, c.fixture, {}, "auth", "apply")?, "ok")?
  xp.same("configured", step(c, c.fixture, {}, "auth", "status")?, READY)?
  put_text(c, AUTH_FILE, "{\"opencode-go\": {\"type\": \"custom\"}}")?
  xp.same("custom entry", step(c, c.fixture, {}, "auth", "apply")?, "ok")
}

proc auth_honours_an_absolute_agent_directory_only(c: xp.Case) -> Result[Unit, Error] {
  let lane = lane_of(c)?
  xp.same("absolute", step(c, c.fixture, {PI_CODING_AGENT_DIR: "<LANE>/agent"}, "auth", "apply")?, "ok")?
  xp.expect(xp.has_file(fp"{lane}/agent/auth.json"), "the absolute agent directory holds no credential file")?
  xp.same("relative", step(c, c.fixture, {PI_CODING_AGENT_DIR: "relative/agent"}, "auth", "apply")?, "ok")?
  xp.expect(xp.has_file(fp"{lane}/{AUTH_FILE}"), "the home agent directory holds no credential file")
}

proc blob(parts: List[Any]) -> Result[Bytes, Error] {
  var pieces: List[Bytes] = []
  for part in parts {
    match part.require(Str) {
      Ok(text) => { pieces = pieces.push(bytes.from_text(text)) }
      Err(_) => { pieces = pieces.push(bytes.from_ints(part.require(List[Int])?)?) }
    }
  }
  Ok(bytes.concat(pieces))
}

proc unreadable_credentials() -> Result[List[Bytes], Error] {
  Ok([
    blob(["[]"])?,
    blob([""])?,
    blob(["{"])?,
    blob(["{\"a\": 1,}"])?,
    blob(["{\"a\" 1}"])?,
    blob(["{\"a\": tru}"])?,
    blob(["{} x"])?,
    blob([[239, 187, 191], "{}"])?,
    blob([[255], "{}"])?,
    blob(["{\"a\": \"", [195], "\"}"])?,
    blob(["{\"a\": \"", [224, 128], "\"}"])?,
    blob(["{\"a\": \"", [192, 128], "\"}"])?,
    blob([[128], "{}"])?,
    blob(["{\"a\": \"", [237, 160, 128], "\"}"])?,
    blob(["{\"a\": \"", [240, 159, 152]])?,
    blob(["{\"a\": \"", [1], "\"}"])?,
    blob(["{\n  \"a\": [1,\n 2,]\n}"])?,
  ])
}

pure padding(count: Int) -> Str {
  var found = ""
  var unit = " "
  var left = count
  while left > 0 {
    if left.bit_and(1) == 1 { found = found + unit }
    unit = unit + unit
    left = left / 2
  }
  found
}

proc auth_refuses_symlinked_and_unreadable_files(c: xp.Case) -> Result[Unit, Error] {
  let lane = lane_of(c)?
  let credential = fp"{lane}/{AUTH_FILE}"
  credential.parent().mkdir(parents: true)?
  credential.symlink(to: Path("elsewhere.json"))?
  xp.same("symlink status", step(c, c.fixture, {}, "auth", "status")?, "false true refusing to manage a symlinked Pi credential file")?
  xp.has("symlink apply", step(c, c.fixture, {}, "auth", "apply")?, "refusing to manage a symlinked Pi credential file")?
  credential.unlink()?
  for data in unreadable_credentials()? {
    put(c, AUTH_FILE, data)?
    let status = step(c, c.fixture, {}, "auth", "status")?
    xp.expect(status.starts_with("false true unreadable Pi credential file: "), status)?
    xp.has("unreadable apply", step(c, c.fixture, {}, "auth", "apply")?, "refusing to rewrite unreadable Pi credential file")?
  }
  put_text(c, AUTH_FILE, "{}" + padding(1000001))?
  xp.same("too large", step(c, c.fixture, {}, "auth", "status")?, "false true unreadable Pi credential file: file too large to be a Pi credential file")?
  credential.unlink()?
  credential.mkdir()?
  xp.has("a directory", step(c, c.fixture, {}, "auth", "status")?, "Is a directory")
}

proc extensions_require_an_empty_package_list(c: xp.Case) -> Result[Unit, Error] {
  let settings = "usr/dotfiles/base/.pi/agent/settings.json"
  let rows: List[List[Str]] = [
    ["{\"packages\": []}", "true false Pi extensions are bundled locally (no npm)", "ok"],
    ["{\"other\": 1}", f"false true Invalid Pi package profile: {NOT_AN_ARRAY}", f"error: ValueError: {NOT_AN_ARRAY}"],
    ["{\"packages\": {}}", f"false true Invalid Pi package profile: {NOT_AN_ARRAY}", f"error: ValueError: {NOT_AN_ARRAY}"],
    ["{\"packages\": [\"npm:x\"]}", f"false true Invalid Pi package profile: {BAD_PACKAGES}", f"error: ValueError: {BAD_PACKAGES}"],
    ["{\"packages\": [], \"packages\": [1]}", f"false true Invalid Pi package profile: {BAD_PACKAGES}", f"error: ValueError: {BAD_PACKAGES}"],
    ["{", "false true Invalid Pi package profile: Expecting property name enclosed in double quotes: line 1 column 2 (char 1)",
     "error: JSONDecodeError: Expecting property name enclosed in double quotes: line 1 column 2 (char 1)"],
  ]
  xp.has("no settings", step(c, c.fixture, {}, "extensions", "status")?, "No such file or directory")?
  xp.has("no settings apply", step(c, c.fixture, {}, "extensions", "apply")?, "FileNotFoundError")?
  for row in rows {
    put_text(c, settings, row[0])?
    xp.same("status", step(c, c.fixture, {}, "extensions", "status")?, row[1])?
    xp.same("apply", step(c, c.fixture, {}, "extensions", "apply")?, row[2])?
  }
  Ok()
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  let recorded = json.read(fp"{xp.fixtures()?}/{MODULE}/{SEEDS}.json")?.require(List[Any])?
  let first = recorded[0].require(Map[Any])?
  let stdout = first.get("stdout")?.require(Str)?
  let tree = first.get("tree")?.require(Map[Any])?
  let name = tree.keys()[0]
  let kept = tree.remove(name)
  let documents: List[Any] = [
    first,
    first.set("stdout", stdout + "x"),
    first.set("tree", tree.set("extra", "dir 755")),
    first.set("tree", kept),
    first.set("tree", tree.set(name, tree.get(name)?.require(Str)? + "0")),
  ]
  let directory = fp"{c.scratch}/corrupted"
  directory.mkdir(parents: true)?
  for index in range(documents.len()) {
    fp"{directory}/{SEEDS}.json".write(json.encode([documents[index]])?)?
    let fixture = xp.open_fixture(MODULE, SEEDS, c.root, fp"{c.scratch}/corrupted-observed-{index}", directory)?
    let outcome = replay(c, fixture)
    if index == 0 { outcome? } else { xp.refused(f"corrupted recording {index}", outcome)? }
  }
  Ok()
}

const CASES = [SEEDS, PRESERVES, ABSOLUTE, REFUSES, EXTENSIONS]
const REPLAY_CASES = [CORRUPTED]

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name {
    "PiTaskTests.test_auth_seeds_a_missing_file_and_reports_current" => auth_seeds_a_missing_file_and_reports_current(c)
    "PiTaskTests.test_auth_preserves_existing_entries_order_and_values" => auth_preserves_existing_entries_order_and_values(c)
    "PiTaskTests.test_auth_honours_an_absolute_agent_directory_only" => auth_honours_an_absolute_agent_directory_only(c)
    "PiTaskTests.test_auth_refuses_symlinked_and_unreadable_files" => auth_refuses_symlinked_and_unreadable_files(c)
    "PiTaskTests.test_extensions_require_an_empty_package_list" => extensions_require_an_empty_package_list(c)
    "PiTaskTests.test_a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, CASES, REPLAY_CASES, dispatch, args)
