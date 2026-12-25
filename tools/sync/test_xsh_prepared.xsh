##! The XSH test harness itself: the hermetic environment, the tree listing, the fingerprint and the fixture replay and update flow.

use sync_ownership
use xsh_prepared as xp

const MODULE = "test_xsh_prepared"
const CASES = [
  "HermeticEnvironmentTests.test_an_environment_inherits_nothing_and_points_inside_its_root",
  "HermeticEnvironmentTests.test_a_leaked_variable_is_refused",
  "HermeticEnvironmentTests.test_the_runtime_inputs_are_accepted",
  "HermeticEnvironmentTests.test_a_child_gets_exactly_the_environment_it_is_given",
  "HermeticEnvironmentTests.test_the_prepared_cache_is_private",
  "FixtureTreeTests.test_a_home_lists_without_the_test_root_or_host_bits",
  "FixtureTreeTests.test_a_set_group_id_bit_the_home_lacks_is_listed",
  "FixtureTreeTests.test_an_unreadable_file_and_sorted_ownership_lines_list_as_a_reader_returns_them",
  "FixtureTreeTests.test_fingerprints_follow_their_claim_kind",
  "FixtureTreeTests.test_fixture_update_preserves_inputs_and_replays_staged_observations",
  "FixtureTreeTests.test_platform_replay_requires_both_recordings",
  "FixtureTreeTests.test_paired_recordings_report_the_same_task_states",
  "FixtureTreeTests.test_fixture_update_refuses_an_absolute_path_outside_the_test_root",
  "FixtureTreeTests.test_host_text_masks_the_host_name",
]

proc the_home() -> Result[Str, Error] {
  Ok(env.get("HOME")?)
}

proc leaked(label: Str, outcome: Result[Unit, Error], needle: Str) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => xp.fail(f"{label}: the environment was accepted")
    Err(failure) => {
      xp.expect(failure is xp.LeakedEnvironment.Leaked, f"{label}: the error is not LeakedEnvironment: {failure.message}")?
      xp.has(label, failure.message, needle)
    }
  }
}

proc inherits_nothing(c: xp.Case) -> Result[Unit, Error] {
  let real = the_home()?
  let inherited: Map[Str] = {
    SYNC_EXECUTOR: "xsh",
    SYNC_TOLERATE: "links",
    SYNC_XSH_CACHE: f"{real}/.cache/usr-xsh",
    XSH_PREPARED_CACHE: f"{real}/Library/Caches/xsh/prepared",
    GITHUB_TOKEN: "secret",
    PYTHONPATH: "/inherited",
    XDG_CONFIG_HOME: f"{real}/.config",
  }
  let found = env (inherited) { xp.environment(c.root, {DL_PROFILE: "server"}, search: [fp"{c.root}/bin"])? }?
  let home = fp"{c.root}/home"
  let cache = xp.prepared_cache()?
  let expected: Map[Str] = {
    LC_ALL: "C.UTF-8",
    HOME: home.display(),
    XDG_CONFIG_HOME: f"{home}/.config",
    XDG_CACHE_HOME: f"{home}/.cache",
    XDG_DATA_HOME: f"{home}/.local/share",
    XDG_STATE_HOME: f"{home}/.local/state",
    TMPDIR: f"{c.root}/tmp",
    XSH_PREPARED_CACHE: cache,
    SYNC_HOST_ROOT: f"{c.root}/host-root",
    SYNC_APPLICATIONS_DIR: f"{home}/Applications",
    GHOSTTY_APPLICATIONS_DIR: f"{home}/Applications",
    SYNC_XSH_OFFLINE_URLS: f"{c.root}/offline-urls.json",
    DL_PROFILE: "server",
    PATH: f"{c.root}/bin:/usr/bin:/bin:/usr/sbin:/sbin",
  }
  xp.same_json("environment", found, expected)?
  xp.same("offline URL map", fp"{c.root}/offline-urls.json".read_text()?, "{}")?
  xp.expect(cache != inherited.get("XSH_PREPARED_CACHE")?, "the prepared cache is the inherited one")
}

proc a_leaked_variable_is_refused(c: xp.Case) -> Result[Unit, Error] {
  let found = xp.environment(c.root)?
  let real = the_home()?
  let leaks: Map[Str] = {
    HOME: real,
    TMPDIR: "/tmp",
    XDG_STATE_HOME: f"{real}/.local/state",
    SYNC_HOST_ROOT: "/",
    SYNC_XSH_CACHE: f"{real}/.cache/usr-xsh",
    SYNC_APPLICATIONS_DIR: "/Applications",
    XSH_PREPARED_CACHE: f"{real}/Library/Caches/xsh/prepared",
    BUILDLIB_CACHE: f"{real}/.cache/laputa-buildlib",
    PATH: "/opt/homebrew/bin:" + found.get("PATH")?,
    PYTHONPATH: f"{real}/site-packages",
    XSH_MODULE_PATH: f"{real}/buildlib/src/buildlib/xsh",
    SYNC_FD_XSH: f"{real}/.local/bin/xsh",
  }
  for pair in leaks {
    leaked(pair.key, xp.verify(found.set(pair.key, pair.value), c.root), f"{pair.key}={pair.value.split(":")[0]}")?
  }
  for name in ["HOME", "SYNC_HOST_ROOT", "GHOSTTY_APPLICATIONS_DIR"] {
    leaked(f"{name} unset", xp.verify(found.remove(name), c.root), f"{name} is unset")?
  }
  var copied: Map[Str] = {PATH: "/opt/homebrew/bin:/usr/bin:/bin", SHELL: "/bin/zsh", SYNC_JOBS: "2"}
  for name in ["HOME", "TMPDIR", "XSH_PREPARED_CACHE", "SYNC_HOST_ROOT", "SYNC_APPLICATIONS_DIR", "GHOSTTY_APPLICATIONS_DIR"] {
    copied = copied.set(name, found.get(name)?)
  }
  match xp.verify(copied, c.root) {
    Ok(_) => xp.fail("a copy of the parent environment was accepted")?
    Err(failure) => xp.expect(failure.message.ends_with("PATH=/opt/homebrew/bin, SHELL=/bin/zsh"), f"unexpected message: {failure.message}")?
  }
  match xp.environment(c.root, {HOME: real}) {
    Ok(_) => xp.fail("a real HOME was accepted through environment()")
    Err(failure) => xp.has("HOME through environment()", failure.message, "HOME=")
  }
}

proc the_runtime_inputs_are_accepted(c: xp.Case) -> Result[Unit, Error] {
  let known = xp.runtime()?
  let _ = xp.environment(c.root, {
    SYNC_FD_XSH: known.exe,
    SYNC_FD_XSH_ENTRY: f"{known.library}/install.xsh",
    XSH_MODULE_PATH: xp.module_path()?,
  })?
  Ok()
}

proc a_child_gets_exactly_the_environment_it_is_given(c: xp.Case) -> Result[Unit, Error] {
  let found = xp.environment(c.root, {ONLY_HERE: "1"})?
  let ran = xp.exec(["/usr/bin/env"], found, c.root)?
  xp.same_int("env exit", ran.code, 0)?
  var seen: List[Str] = ran.out.split("\n")
  seen = [line for line in seen if line != ""]
  xp.same_json("child environment", seen |> sort() |> collect(), [f"{pair.key}={pair.value}" for pair in found])?
  let script = fp"{c.root}/probe.xsh"
  script.write("let here = env.get(\"ONLY_HERE\") ?? \"unset\"\nlet other = env.get(\"USER\") ?? \"unset\"\nprint $here\nprint $other\n")?
  let probed = xp.run_script(script, [], found, c.root)?
  xp.expect(probed.code == 0, f"script exit {probed.code}: {probed.err}")?
  xp.same("script sees only its environment", probed.out, "1\nunset\n")
}

proc the_prepared_cache_is_private(c: xp.Case) -> Result[Unit, Error] {
  let cache = Path(xp.prepared_cache()?)
  let left = [entry.name for entry in fs.children(cache)?]
  xp.expect(left.len() == 0, f"an earlier case left {left.join(", ")} in the prepared cache")?
  xp.same_int("created", xp.mode_at(cache)?.bit_and(0o777), 0o700)?
  sync_ownership.set_directory_mode(cache, 0o755)?
  xp.same("same cache", xp.prepared_cache()?, cache.display())?
  xp.same_int("narrowed", xp.mode_at(cache)?, 0o700)
}

const SCRIPT_BODY = "#!/bin/sh\n"

pure filler(count: Int) -> Str {
  var found = ""
  for _ in range(count) { found += "x" }
  found
}

proc chmod(c: xp.Case, mode: Str, target: Path) -> Result[Unit, Error] {
  let ran = xp.exec(["/bin/chmod", mode, target.display()], xp.environment(c.root)?, c.root)?
  xp.expect(ran.code == 0, f"chmod {mode} {target}: {ran.err}")
}

proc build_home(c: xp.Case, setgid: Bool) -> Result[Path, Error] {
  let home = fp"{c.root}/{if setgid { "setgid" } else { "plain" }}"
  fp"{home}/bin".mkdir(parents: true)?
  fp"{home}/cache/payload".mkdir(parents: true)?
  let tool = fp"{home}/bin/tool"
  tool.write(f"#!/bin/sh\nexec {c.root}/elsewhere\n", mode: 0o755)?
  fp"{home}/link".symlink(to: tool)?
  fp"{home}/blob".write(bytes.from_ints([255, 0])?, mode: 0o644)?
  fp"{home}/big".write(filler(xp.TEXT_LIMIT + 1), mode: 0o644)?
  let current = xp.fingerprint(tool, .File)? ?? ""
  let zeros = filler(64).replace("x", with: "0")
  fp"{home}/dl-owned.verified.json".write(f"{{\"schema\": 1, \"entries\": {{{json.encode(tool.display())?}: {{\"kind\": \"F\", \"fingerprint\": \"{current}\"}}, {json.encode(f"{home}/link")?}: {{\"kind\": \"F\", \"fingerprint\": \"{zeros}\"}}}}}}", mode: 0o644)?
  let mode = if setgid { "2755" } else { "755" }
  chmod(c, mode, fp"{home}/bin")?
  chmod(c, mode, home)?
  Ok(home)
}

proc setgid_sticks(home: Path) -> Result[Bool, Error] {
  Ok(fs.stat(home)?.mode.bit_and(1024) != 0)
}

proc a_home_lists_without_the_test_root_or_host_bits(c: xp.Case) -> Result[Unit, Error] {
  for setgid in [false, true] {
    let home = build_home(c, setgid)?
    if setgid and !setgid_sticks(home)? {
      print "note: this user cannot set the set-group-ID bit on a directory here; the set-group-ID listing is not checked"
      continue
    }
    let name = home.name()
    let big = hash.sha256(bytes.from_text(filler(xp.TEXT_LIMIT + 1))).hex()
    let blob = hash.sha256(bytes.from_ints([255, 0])?).hex()
    let expected: Map[Str] = {
      big: f"file 644 sha256:{big}",
      bin: "dir 755",
      "bin/tool": "file 755 text:#!/bin/sh\nexec $ROOT/elsewhere\n",
      blob: f"file 644 sha256:{blob}",
      "dl-owned.verified.json": f"file 644 text:{{\"entries\": {{\"$ROOT/{name}/bin/tool\": {{\"fingerprint\": \"current\", \"kind\": \"F\"}}, \"$ROOT/{name}/link\": {{\"fingerprint\": \"stale\", \"kind\": \"F\"}}}}, \"schema\": 1}}",
      link: f"link $ROOT/{name}/bin/tool",
    }
    xp.same_json(f"home {name}", xp.tree(home, c.root, ["cache"])?, expected)?
  }
  Ok()
}

proc a_set_group_id_bit_the_home_lacks_is_listed(c: xp.Case) -> Result[Unit, Error] {
  let home = build_home(c, false)?
  chmod(c, "2755", fp"{home}/bin")?
  if fs.stat(fp"{home}/bin")?.mode.bit_and(1024) == 0 {
    print "note: this user cannot set the set-group-ID bit on a directory here"
    return Ok()
  }
  xp.same("bin", xp.tree(home, c.root)?.get("bin")?, "dir 2755")
}

proc nothing_readable(location: Path) -> Result[Bytes?, Error] {
  let none: Bytes? = null
  Ok(none)
}

proc an_unreadable_file_and_sorted_ownership_lines_list_as_a_reader_returns_them(c: xp.Case) -> Result[Unit, Error] {
  let home = fp"{c.root}/reads"
  home.mkdir(parents: true)?
  fp"{home}/dl-owned".write("F\tb\nE\ta\nF\tc\n")?
  fp"{home}/other".write("z\ny\n")?
  let listed = xp.tree(home, c.root, [], xp.sorted_ownership)?
  xp.same("sorted record", listed.get("dl-owned")?, "file 644 text:E\ta\nF\tb\nF\tc\n")?
  xp.same("other file", listed.get("other")?, "file 644 text:z\ny\n")?
  let blind = xp.tree(home, c.root, [], nothing_readable)?
  xp.same("unreadable", blind.get("other")?, "file 644 unreadable")
}

proc fingerprints_follow_their_claim_kind(c: xp.Case) -> Result[Unit, Error] {
  let directory = fp"{c.root}/claims"
  fp"{directory}/__pycache__".mkdir(parents: true)?
  fp"{directory}/a.txt".write("one", mode: 0o644)?
  fp"{directory}/mod.py".write("# module\n", mode: 0o644)?
  fp"{directory}/__pycache__/a.pyc".write("cache", mode: 0o644)?
  xp.expect(xp.fingerprint(fp"{directory}/missing", .File)? == null, "an absent path has a fingerprint")?
  xp.expect(xp.fingerprint(directory, .File)? == null, "a directory has a file fingerprint")?
  xp.expect(xp.fingerprint(fp"{directory}/a.txt", .Directory)? == null, "a file has a directory fingerprint")?
  let plain = xp.fingerprint(directory, .Directory)? ?? ""
  let exact = xp.fingerprint(directory, .Directory, true)? ?? ""
  xp.expect(plain != "" and exact != "" and plain != exact, "the exact fingerprint counts __pycache__")?
  fp"{directory}/__pycache__/a.pyc".write("changed", mode: 0o644)?
  xp.same("pycache ignored", xp.fingerprint(directory, .Directory)? ?? "", plain)?
  let file = xp.fingerprint(fp"{directory}/a.txt", .File)? ?? ""
  let sized = xp.fingerprint(fp"{directory}/a.txt", .Shape)? ?? ""
  fp"{directory}/a.txt".write("two", mode: 0o644)?
  xp.expect((xp.fingerprint(fp"{directory}/a.txt", .File)? ?? "") != file, "a file fingerprint ignores content")?
  xp.same("size claim", xp.fingerprint(fp"{directory}/a.txt", .Shape)? ?? "", sized)?
  let counted_tree = fp"{c.root}/claims-counted"
  fp"{counted_tree}/__pycache__".mkdir(parents: true)?
  fp"{counted_tree}/data.bin".write("one", mode: 0o644)?
  fp"{counted_tree}/__pycache__/data.pyc".write("cache", mode: 0o644)?
  let counted = sync_ownership.fingerprint(counted_tree, "D")? ?? ""
  xp.expect(counted != "" and counted == (xp.fingerprint(counted_tree, .Directory)? ?? ""), "a non-Python tree fingerprint disagrees with the oracle")?
  fp"{counted_tree}/__pycache__/data.pyc".write("changed", mode: 0o644)?
  xp.expect((sync_ownership.fingerprint(counted_tree, "D")? ?? "") != counted, "drift under __pycache__ in a non-Python tree is invisible")
}

proc fixture_update_preserves_inputs_and_replays_staged_observations(c: xp.Case) -> Result[Unit, Error] {
  let name = "FixtureTreeTests.test_fixture_update_preserves_inputs_and_replays_staged_observations"
  let references = fp"{c.scratch}/fixtures"
  let reference = fp"{references}/{MODULE}"
  reference.mkdir(parents: true)?
  fp"{reference}/{name}.json".write("[\"seed\", \"previous result\"]\n")?
  let overlay = fp"{c.scratch}/stage"
  env ({SYNC_UPDATE_FIXTURES: overlay.display()}) {
    let fixture = xp.open_fixture(MODULE, name, c.root, fp"{c.scratch}/updating", reference)?
    xp.same_json("input", xp.given(fixture)?, "seed")?
    xp.check(fixture, f"{c.root}/current")?
    xp.finish(fixture)?
  }?
  xp.same_json("staged", json.read(fp"{overlay}/{MODULE}/{name}.json")?, ["seed", "$ROOT/current"])?
  xp.same_json("reference", json.read(fp"{reference}/{name}.json")?, ["seed", "previous result"])?
  env ({SYNC_FIXTURE_OVERLAY: overlay.display(), SYNC_UPDATE_FIXTURES: ""}) {
    let replay = xp.open_fixture(MODULE, name, c.root, fp"{c.scratch}/replaying", null, references)?
    xp.same_json("replayed input", xp.given(replay)?, "seed")?
    xp.check(replay, f"{c.root}/current")?
    xp.finish(replay)?
  }?
  Ok()
}

proc a_platform_branch_is_required(c: xp.Case, name: Str, platform: Str, store: Str) -> Result[Unit, Error] {
  match xp.open_fixture(MODULE, name, c.root, fp"{c.scratch}/{store}", c.root) {
    Ok(_) => xp.fail(f"a recording without its {platform} pair was accepted")
    Err(failure) => xp.has("missing pair", failure.message, f"fixtures/update {MODULE} {name} on {platform}")
  }
}

proc platform_replay_requires_both_recordings(c: xp.Case) -> Result[Unit, Error] {
  let name = "FixtureTreeTests.test_platform_replay_requires_both_recordings"
  let host = system.uname()?.sysname.lower()
  for platform in ["darwin", "linux"] { fp"{c.root}/{name}.{platform}.json".write(f"[\"{platform}\"]")? }
  env ({SYNC_UPDATE_FIXTURES: ""}) {
    xp.check(xp.open_fixture(MODULE, name, c.root, fp"{c.scratch}/both", c.root)?, host)?
    for platform in ["darwin", "linux"] {
      let branch = fp"{c.root}/{name}.{platform}.json"
      branch.unlink()?
      a_platform_branch_is_required(c, name, platform, f"without-{platform}")?
      branch.write(f"[\"{platform}\"]")?
    }
    let shared = fp"{c.root}/{name}.json"
    shared.write("[1]")?
    match xp.open_fixture(MODULE, name, c.root, fp"{c.scratch}/conflict", c.root) {
      Ok(_) => xp.fail("a shared recording beside platform recordings was accepted")?
      Err(failure) => xp.has("conflict", failure.message, "conflicts with platform recordings")?
    }
  }?
  Ok()
}

proc states(value: Any) -> List[Str] {
  match value.require(Map[Any]) {
    Ok(table) => {
      match table.get("state") {
        Ok(state) => { if table.get("name") is Ok(_) and table.get("detail") is Ok(_) { return [state.require(Str) ?? ""] } }
        Err(_) => {}
      }
      var found: List[Str] = []
      for pair in table { found = found + states(pair.value) }
      found
    }
    Err(_) => match value.require(List[Any]) {
      Ok(items) => {
        var found: List[Str] = []
        for item in items { found = found + states(item) }
        found
      }
      Err(_) => []
    }
  }
}

proc paired_recordings_report_the_same_task_states(c: xp.Case) -> Result[Unit, Error] {
  let library = xp.fixtures()?
  let pairs = [entry.path for entry in fs.walk(library, gitignore: false)? if entry.name.ends_with(".linux.json")]
  xp.expect(pairs.len() > 0, "no paired recordings")?
  var differing: List[Str] = []
  for recorded in pairs {
    let darwin = Path(recorded.display().replace(".linux.json", with: ".darwin.json"))
    if xp.has_file(darwin) {
      let both = [states(json.read(recorded)?), states(json.read(darwin)?)]
      if both[0] != both[1] { differing = differing.push(recorded.relative_to(library).display()) }
    }
  }
  xp.expect(differing.len() == 0, "a platform recording was updated without its pair; run sh tools/sync/fixtures/update on the other host: " + differing.join(separator: ", "))
}

proc fixture_update_refuses_an_absolute_path_outside_the_test_root(c: xp.Case) -> Result[Unit, Error] {
  let stage = fp"{c.scratch}/stage"
  let outside = Path(env.get("TMPDIR") ?? "/tmp").resolve()?
  env ({SYNC_UPDATE_FIXTURES: stage.display()}) {
    let fixture = xp.open_fixture(MODULE, "FixtureTreeTests.test_x", c.root, fp"{c.scratch}/leaky", c.root)?
    xp.check(fixture, f"{outside}/outside")?
    xp.refused("writing a path outside the root", xp.finish(fixture))?
  }?
  xp.expect(!xp.has_entry(stage), "the staging directory was created")
}

proc host_text_masks_the_host_name(c: xp.Case) -> Result[Unit, Error] {
  let host = system.uname()?.nodename.split(".")[0]
  let text = f"sync links  {host}\nsync links  other\n{{\"host\": {json.encode(host)?}}}\n{{\"host\":\"{host}\"}}"
  xp.same("masked", xp.host_text(text)?, "sync links  <host>\nsync links  other\n{\"host\": \"<host>\"}\n{\"host\":\"<host>\"}")
}

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name {
    "HermeticEnvironmentTests.test_an_environment_inherits_nothing_and_points_inside_its_root" => inherits_nothing(c)
    "HermeticEnvironmentTests.test_a_leaked_variable_is_refused" => a_leaked_variable_is_refused(c)
    "HermeticEnvironmentTests.test_the_runtime_inputs_are_accepted" => the_runtime_inputs_are_accepted(c)
    "HermeticEnvironmentTests.test_a_child_gets_exactly_the_environment_it_is_given" => a_child_gets_exactly_the_environment_it_is_given(c)
    "HermeticEnvironmentTests.test_the_prepared_cache_is_private" => the_prepared_cache_is_private(c)
    "FixtureTreeTests.test_a_home_lists_without_the_test_root_or_host_bits" => a_home_lists_without_the_test_root_or_host_bits(c)
    "FixtureTreeTests.test_a_set_group_id_bit_the_home_lacks_is_listed" => a_set_group_id_bit_the_home_lacks_is_listed(c)
    "FixtureTreeTests.test_an_unreadable_file_and_sorted_ownership_lines_list_as_a_reader_returns_them" => an_unreadable_file_and_sorted_ownership_lines_list_as_a_reader_returns_them(c)
    "FixtureTreeTests.test_fingerprints_follow_their_claim_kind" => fingerprints_follow_their_claim_kind(c)
    "FixtureTreeTests.test_fixture_update_preserves_inputs_and_replays_staged_observations" => fixture_update_preserves_inputs_and_replays_staged_observations(c)
    "FixtureTreeTests.test_platform_replay_requires_both_recordings" => platform_replay_requires_both_recordings(c)
    "FixtureTreeTests.test_paired_recordings_report_the_same_task_states" => paired_recordings_report_the_same_task_states(c)
    "FixtureTreeTests.test_fixture_update_refuses_an_absolute_path_outside_the_test_root" => fixture_update_refuses_an_absolute_path_outside_the_test_root(c)
    "FixtureTreeTests.test_host_text_masks_the_host_name" => host_text_masks_the_host_name(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, CASES, [], dispatch, args)
