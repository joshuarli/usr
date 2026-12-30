##! Bench tests: the shipped launcher, the row definitions, the home and plan oracles and the link manifest.

use oracle
use workload

error TestError = Failed(message: Str)

type Run = {code: Int, out: Str, err: Str}

const LINKS = [[".zshrc", "../src/.zshrc"], [".config/app/a", "../../../src/a"], [".config/app/b", "../../../src/b"], [".claude/skills", "../.agents/skills"]]
const SERVER = ["fd", "rg", "fs", "zzz", "git"]

let source = Path(args[0])
let triple = args[1]
let modules = f"{source}/tools/sync"
let launcher = fp"{source}/tools/bench/bench.sh"
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(TestError.Failed(detail)) when !condition
  Ok()
}

proc rejects(result: Result[Unit, Error], what: Str) -> Result[Unit, Error] {
  match result {
    Ok(_) => Err(TestError.Failed(f"{what} was accepted"))
    Err(_) => Ok()
  }
}

proc fresh(name: Str) -> Result[Path, Error] {
  let home = fp"{temp}/{name}"
  home.mkdir(true)?
  Ok(home)
}

proc sentinels() -> Map[Bytes] {
  var found: Map[Bytes] = {}
  found.set(oracle.HOME_SENTINEL, oracle.sentinel_data())
}

proc tool_sentinels() -> Map[Bytes] {
  var found: Map[Bytes] = {}
  found.set(oracle.BIN_SENTINEL, oracle.sentinel_data())
}

proc links() -> Map[Str] {
  var found: Map[Str] = {}
  for pair in LINKS { found = found.set(pair[0], pair[1]) }
  found
}

proc bench_cli(root: Path, words: List[Str]) -> Result[Run, Error] {
  let entry = fp"{source}/tools/bench/bench.xsh"
  let lock = fp"{source}/bootstrap/xsh-runtime.lock"
  let runner = fp"{source}/bootstrap/xsh-run"
  let ran = run.capture --text env XSH_MODULE_PATH=$modules sh $runner $triple $lock $entry -- $root @words
  Ok(Run(code: ran.status.exit_code()?, out: ran.stdout, err: ran.stderr))
}

proc shipped(words: List[Str]) -> Result[Run, Error] {
  let ran = run.capture --text sh $launcher @words
  Ok(Run(code: ran.status.exit_code()?, out: ran.stdout, err: ran.stderr))
}

proc names_of(listing: Str) -> List[Str] {
  [line.words()[0] for line in listing.lines() if line.trim() != ""]
}

proc materialize(home: Path, layout: oracle.Expected) -> Result[Unit, Error] {
  for item in layout.files {
    let location = fp"{home}/{item.key}"
    location.parent().mkdir(true)?
    match item.value.kind {
      oracle.Directory => { location.mkdir(true)? }
      oracle.Link => { location.symlink(to: Path(item.value.text))? }
      else => { location.write(item.value.data ?? bytes.from_text(""), if item.value.executable { 493 } else { 420 })? }
    }
  }
  var lines: List[Str] = []
  var claims: Map[Str] = {}
  for record in layout.records {
    lines = lines.push(f"{record.value}\t{home}/{record.key}")
    if record.value == "F" or record.value == "D" { claims = claims.set(f"{home}/{record.key}", record.value) }
  }
  fp"{home}/{oracle.OWNED}".write([line + "\n" for line in lines |> sort()].join(separator: ""))?
  var proven: Map[Any] = {}
  for found in oracle.fingerprints(claims)? {
    proven = proven.set(found.key, {kind: claims.get(found.key)?, fingerprint: found.value})
  }
  fp"{home}/{oracle.OWNED}.verified.json".write(json.encode({schema: 1, entries: proven})?)
}

proc links_home(home: Path, texts: Map[Str]) -> Result[Path, Error] {
  let real = home.resolve()?
  materialize(real, oracle.links_layout(texts, sentinels()))?
  Ok(real)
}

proc tools_home(home: Path) -> Result[Path, Error] {
  let real = home.resolve()?
  materialize(real, oracle.tools_layout(real, tool_sentinels()))?
  Ok(real)
}

proc drop_line(file: Path, needle: Str) -> Result[Unit, Error] {
  let lines = file.read_text()?.lines()
  let kept = [line for line in lines if needle not in line]
  expect(kept.len() == lines.len() - 1, f"{needle} did not name exactly one line")?
  file.write([line + "\n" for line in kept].join(separator: ""))
}

proc numeric(value: Any) -> Result[Float, Error] {
  match value.require(Float) {
    Ok(number) => Ok(number)
    Err(_) => f"{value.require(Int)?}".parse_float()
  }
}

proc check_links(home: Path, texts: Map[Str], empty_ok: List[Str]) -> Result[Unit, Error] {
  oracle.check_links_home(home, texts, sentinels(), empty_ok)
}

proc a_run_whose_output_fails_validation_exits_nonzero_without_timings() -> Result[Unit, Error] {
  let copy = fresh("invalid-run")?
  let shim = fp"{copy}/dotfiles/base/.local/bin/todo"
  shim.parent().mkdir(true)?
  let backlog = p"tools/bench/fixtures/backlog.txt"
  (copy / backlog).parent().mkdir(true)?
  (copy / backlog).write((source / backlog).read_text()?)?
  shim.write("#!/bin/sh\ncase \"$1\" in\n    check) printf '%s\\n' '{\"ok\":true,\"errors\":[]}' ;;\n    list) printf '%s\\n' '{\"tickets\":[],\"next\":1}' ;;\nesac\n", 493)?
  let ran = bench_cli(copy, ["--only", "todo-list", "--rounds", "1"])?
  expect(ran.code == 1, f"exit {ran.code}: {ran.err}")?
  expect("todo-list round 1: todo list returned 0 tickets and Next 1" in ran.err, f"stderr: {ran.err}")?
  expect("todo-list" not in ran.out, "timings were printed")?
  expect([child for child in fs.children(fp"{copy}/.work/bench")?].len() == 0, "the scratch fixture was left behind")
}

proc valid_runs_report_interleaved_wall_cpu_and_rss() -> Result[Unit, Error] {
  let ran = shipped(["--only", "todo-check,todo-list", "--rounds", "2", "--json"])?
  expect(ran.code == 0, ran.err)?
  let report = json.decode(ran.out)?.require(Map[Any])?
  let rows = report.get("workloads")?.require(List[Map[Any]])?
  var names: List[Str] = []
  for row in rows {
    names = names.push(row.get("name")?.require(Str)?)
    expect(row.get("rounds")?.require(Int)? == 2, "rounds")?
    let low = numeric(row.get("wall_min_ms")?)?
    let middle = numeric(row.get("wall_median_ms")?)?
    let high = numeric(row.get("wall_max_ms")?)?
    expect(low <= middle and middle <= high, "wall range")?
    expect(numeric(row.get("cpu_median_ms")?)? > 0.0, "cpu")?
    expect(numeric(row.get("maxrss_mib")?)? > 1.0, "rss")?
  }
  expect((names |> sort()) == ["todo-check", "todo-list"], "names " + names.join(separator: ","))
}

proc work_directory_holds_the_scratch_fixture_and_is_left_empty() -> Result[Unit, Error] {
  let work = fp"{temp}/bench-work"
  let kept = shipped(["--list", "--keep", "--work", work.display()])?
  expect(kept.code == 0, kept.err)?
  let held = [child for child in fs.children(work)?]
  expect(held.len() == 1, "the work directory holds one scratch fixture")?
  expect(f"fixture kept: {work}/{held[0].name}" in kept.err, f"stderr: {kept.err}")?
  held[0].path.remove()?
  let removed = shipped(["--list", "--work", work.display()])?
  expect(removed.code == 0, removed.err)?
  expect([child for child in fs.children(work)?].len() == 0, "the scratch fixture was left behind")
}

proc the_xsh_override_needs_a_complete_runtime() -> Result[Unit, Error] {
  let runtime = fresh("override")?
  let binary = fp"{runtime}/xsh"
  binary.write("#!/bin/sh\n", 493)?
  let program = binary.display()
  let directory = runtime.display()
  expect(shipped(["--list", "--xsh", program])?.code == 2, "--xsh alone")?
  expect(shipped(["--list", "--xsh", program, "--xsh-buildlib", directory])?.code == 2, "no install.xsh")?
  fp"{runtime}/install.xsh".write("")?
  let listed = shipped(["--list", "--xsh", program, "--xsh-buildlib", directory])?
  expect(listed.code == 0, listed.err)?
  let names = names_of(listed.out)
  expect("sync-links-fresh.xsh" in names, "xsh row listed")?
  expect([name for name in names if name.ends_with(".python")] == [], "no python row")?
  expect(shipped(["--list", "--xsh", program, "--xsh-buildlib", directory, "--xsh-prepared", "warm"])?.code == 2, "invalid prepared state")?
  for state in ["off", "miss", "hit"] {
    expect(shipped(["--list", "--xsh", program, "--xsh-buildlib", directory, "--xsh-prepared", state])?.code == 0, f"prepared state {state}")?
  }
  Ok()
}

proc the_sync_rows_exist_without_runtime_flags_and_none_is_python() -> Result[Unit, Error] {
  let listed = shipped(["--list"])?
  expect(listed.code == 0, listed.err)?
  let names = names_of(listed.out)
  for row in ["sync-list", "sync-links-fresh", "sync-links-converged", "sync-tools-warm", "sync-tools-mixed", "sync-plan"] {
    expect(f"{row}.xsh" in names, f"{row}.xsh is listed")?
  }
  expect([name for name in names if name.ends_with(".python")] == [], "no python row")
}

proc todo_journeys_launch_todo_directly() -> Result[Unit, Error] {
  let root = fresh("todo-rows")?
  let fixture = workload.fixture(source, root, null, workload.Miss)?
  let todo = f"{source}/dotfiles/base/.local/bin/todo"
  let rows = [workload.TodoList, workload.TodoCheck, workload.TodoAdd]
  let wanted = [["list", "--json"], ["check", "--json"], ["add", "--json", "-"]]
  for index in range(0, rows.len()) {
    let prepared = workload.prepare(fixture, rows[index])?
    expect(prepared.call.argv == [todo] + wanted[index], f"{workload.row_name(rows[index])} argv: {prepared.call.argv.join(separator: " ")}")?
    workload.validate(fixture, rows[index], prepared, workload.measure(fixture, prepared.call)?)?
  }
  Ok()
}

proc every_row_named_for_an_executor_launches_that_executor() -> Result[Unit, Error] {
  let root = fresh("executors")?
  let calls = fp"{root}/calls"
  let runtime = fp"{root}/runtime"
  let fakebin = fp"{root}/fakebin"
  runtime.mkdir(true)?
  fakebin.mkdir(true)?
  let binary = fp"{runtime}/xsh"
  binary.write(f"#!/bin/sh\necho \"$*\" >> \"{calls}\"\n", 493)?
  fp"{runtime}/install.xsh".write("")?
  fp"{fakebin}/curl".write("#!/bin/sh\nexit 22\n", 493)?
  let scratch_dir = fp"{root}/fixture"
  scratch_dir.mkdir(true)?
  fp"{scratch_dir}/linked-home".mkdir(true)?
  let fixture = workload.fixture(source, scratch_dir, workload.Candidate(binary: binary, buildlib: runtime), workload.Miss)?
  var launched_rows = 0
  for row in workload.ROWS {
    continue when "." not in workload.row_name(row)
    launched_rows += 1
    expect(workload.row_name(row).ends_with(".xsh"), "no executor but xsh exists")?
    let prepared = workload.prepare(fixture, row)?
    calls.write("")?
    var overlay = prepared.call.env
    overlay = overlay.set("PATH", f"{fakebin}:/usr/bin:/bin")
    let call = workload.Invocation(argv: prepared.call.argv, cwd: prepared.call.cwd, env: overlay, unset: prepared.call.unset, stdin: prepared.call.stdin)
    let _ = workload.execute(fixture, call)?
    let launched = calls.read_text()?.lines()
    expect(launched.len() == 1, f"{workload.row_name(row)} launched {launched.join(separator: " | ")}")?
    expect("tools/sync/sync.xsh" in launched[0], f"{workload.row_name(row)} launched {launched[0]}")?
  }
  expect(launched_rows >= 6, "every sync row was checked")
}

proc a_correct_links_home_is_accepted() -> Result[Unit, Error] {
  let home = links_home(fresh("accepted")?, links())?
  check_links(home, links(), [])
}

proc the_right_symlink_count_under_unrelated_names_is_rejected() -> Result[Unit, Error] {
  var wrong: Map[Str] = {}
  for index in range(0, LINKS.len()) { wrong = wrong.set(f".unrelated/{index}", "../nonexistent") }
  let home = links_home(fresh("unrelated")?, wrong)?
  var linked = 0
  for seen in oracle.observe(home)? {
    if seen.value.kind == oracle.Link { linked += 1 }
  }
  expect(linked == LINKS.len(), "the wrong home holds the right number of symlinks")?
  rejects(check_links(home, links(), []), "links under unrelated names")
}

proc the_right_link_names_with_wrong_destinations_are_rejected() -> Result[Unit, Error] {
  var wrong: Map[Str] = {}
  for pair in links() { wrong = wrong.set(pair.key, "../nonexistent") }
  let home = links_home(fresh("destinations")?, wrong)?
  rejects(check_links(home, links(), []), "links with wrong destinations")
}

proc a_link_replaced_by_a_file_is_rejected() -> Result[Unit, Error] {
  let home = links_home(fresh("replaced")?, links())?
  fp"{home}/.zshrc".remove()?
  fp"{home}/.zshrc".write("x")?
  rejects(check_links(home, links(), []), "a link replaced by a file")
}

proc a_missing_sentinel_or_leftover_journal_is_rejected() -> Result[Unit, Error] {
  let gone = links_home(fresh("gone")?, links())?
  fp"{gone}/{oracle.HOME_SENTINEL}".remove()?
  rejects(check_links(gone, links(), []), "a missing sentinel")?
  let leftover = links_home(fresh("leftover")?, links())?
  fp"{leftover}/.local/state/sync/.dl-owned-tmp".write("x")?
  rejects(check_links(leftover, links(), []), "a leftover journal")
}

proc a_missing_ownership_record_is_rejected() -> Result[Unit, Error] {
  let home = links_home(fresh("record")?, links())?
  drop_line(fp"{home}/{oracle.OWNED}", f"F\t{home}/.zshrc")?
  rejects(check_links(home, links(), []), "a missing ownership record")?
  let manifest = links_home(fresh("manifest")?, links())?
  let proofs = fp"{manifest}/{oracle.OWNED}.verified.json"
  let value = json.decode(proofs.read_text()?)?.require(Map[Any])?
  var entries = value.get("entries")?.require(Map[Any])?
  entries = entries.remove(f"{manifest}/.zshrc")
  proofs.write(json.encode({schema: 1, entries: entries})?)?
  rejects(check_links(manifest, links(), []), "a missing manifest entry")
}

proc a_tampered_ownership_fingerprint_is_rejected() -> Result[Unit, Error] {
  let home = links_home(fresh("tampered")?, links())?
  let proofs = fp"{home}/{oracle.OWNED}.verified.json"
  let value = json.decode(proofs.read_text()?)?.require(Map[Any])?
  var entries = value.get("entries")?.require(Map[Any])?
  entries = entries.set(f"{home}/.zshrc", {kind: "F", fingerprint: "0000000000000000000000000000000000000000000000000000000000000000"})
  proofs.write(json.encode({schema: 1, entries: entries})?)?
  rejects(check_links(home, links(), []), "a tampered fingerprint")
}

proc an_empty_state_directory_is_tolerated_only_where_declared() -> Result[Unit, Error] {
  let home = links_home(fresh("state")?, links())?
  fp"{home}/.local/state/dl".mkdir(true)?
  rejects(check_links(home, links(), []), "an undeclared empty directory")?
  check_links(home, links(), [".local/state/dl"])?
  fp"{home}/.local/state/dl/leftover".write("x")?
  rejects(check_links(home, links(), [".local/state/dl"]), "a declared directory holding a file")
}

proc a_modified_converged_home_is_rejected() -> Result[Unit, Error] {
  let home = links_home(fresh("converged")?, links())?
  let before = oracle.identities(home)?
  oracle.check_unchanged(before, oracle.identities(home)?)?
  fp"{home}/.zshrc".remove()?
  fp"{home}/.zshrc".symlink(to: Path(links().get(".zshrc")?))?
  rejects(oracle.check_unchanged(before, oracle.identities(home)?), "a modified converged home")
}

proc a_correct_tools_home_is_accepted() -> Result[Unit, Error] {
  oracle.check_tools_home(tools_home(fresh("tools-good")?)?, tool_sentinels())
}

proc executables_with_unrelated_bytes_and_no_receipt_are_rejected() -> Result[Unit, Error] {
  let home = tools_home(fresh("tools-unrelated")?)?
  home.remove()?
  home.mkdir(true)?
  for name in ["fd", "git", "gluon-build", "python3"] {
    let script = fp"{home}/.local/bin/{name}"
    script.parent().mkdir(true)?
    script.write("#!/bin/sh\nexit 1\n", 493)?
    expect(fs.stat(script)?.mode.bit_and(73) != 0, f"{name} is executable")?
  }
  fp"{home}/{oracle.BIN_SENTINEL}".write(oracle.sentinel_data())?
  rejects(oracle.check_tools_home(home, tool_sentinels()), "executables with unrelated bytes")
}

proc a_launcher_pointing_at_other_bytes_is_rejected() -> Result[Unit, Error] {
  let home = tools_home(fresh("tools-launcher")?)?
  fp"{home}/.local/bin/fd".remove()?
  let script = fp"{home}/elsewhere"
  script.write("#!/bin/sh\nexit 1\n", 493)?
  fp"{home}/.local/bin/fd".symlink(to: script)?
  rejects(oracle.check_tools_home(home, tool_sentinels()), "a launcher pointing at other bytes")
}

proc a_tool_payload_with_changed_bytes_is_rejected() -> Result[Unit, Error] {
  let home = tools_home(fresh("tools-payload")?)?
  fp"{home}/{oracle.CACHE}/fd/{oracle.digest("fd")}/fd".write("#!/bin/sh\nexit 1\n")?
  rejects(oracle.check_tools_home(home, tool_sentinels()), "a changed tool payload")
}

proc a_missing_tool_ownership_record_or_receipt_is_rejected() -> Result[Unit, Error] {
  for name in ["launcher", "payload", "state"] {
    let home = tools_home(fresh(f"tools-missing-{name}")?)?
    let needle = match name {
      "launcher" => f"F\t{home}/.local/bin/git-shell"
      "payload" => f"D\t{home}/{oracle.CACHE}/gluon"
      else => f"F\t{home}/.local/state/dl/fd"
    }
    drop_line(fp"{home}/{oracle.OWNED}", needle)?
    rejects(oracle.check_tools_home(home, tool_sentinels()), f"a tools home without its {name} record")?
  }
  let receipt = tools_home(fresh("tools-receipt")?)?
  fp"{receipt}/.local/state/dl/git".remove()?
  rejects(oracle.check_tools_home(receipt, tool_sentinels()), "a missing receipt")?
  let stale = tools_home(fresh("tools-stale")?)?
  fp"{stale}/.local/state/dl/git".write(oracle.digest("fd") + "\n")?
  rejects(oracle.check_tools_home(stale, tool_sentinels()), "a stale receipt")
}

proc tools_staging_leftovers_are_rejected() -> Result[Unit, Error] {
  let home = tools_home(fresh("tools-staged")?)?
  fp"{home}/.local/bin/.fd.staged".write("x")?
  rejects(oracle.check_tools_home(home, tool_sentinels()), "a staging leftover")
}

proc report_of(wanted: Map[List[Str]], states: Map[Str]) -> Result[Any, Error] {
  var tasks: List[Any] = []
  var tally: Map[Int] = {conflict: 0, apply: 0, check: 0, current: 0, login: 0, warn: 0}
  for task in wanted {
    let state = if task.key in states { states.get(task.key)? } else { task.value[0] }
    tasks = tasks.push({name: task.key, state: state, detail: if task.key == "links" { "links match" } else { "" }})
    tally = tally.set(state, (tally.get(state) ?? 0) + 1)
  }
  json.decode(json.encode({tasks: tasks, counts: tally})?)
}

proc inventory(bridge: Bool, platform: Str) -> Map[List[Str]] {
  oracle.plan_expectation(SERVER, platform, bridge, [])
}

proc the_expected_inventory_follows_the_server_profile() -> Result[Unit, Error] {
  let server = inventory(false, "linux")
  expect((server.keys() |> sort()) == ["claude-mcp", "links", "opencode-mcp", "pi-mcp", "tool:fd", "tool:git", "tool:rg", "tool:zzz"], "linux inventory " + server.keys().join(separator: ","))?
  expect("tool:zzz" not in inventory(false, "darwin"), "zzz is linux only")?
  expect("host:alpine" not in server, "home plan schedules Alpine setup")?
  expect("claude-mcp" not in inventory(true, "linux"), "bridge cleanup tasks")
}

proc the_complete_inventory_is_accepted() -> Result[Unit, Error] {
  let wanted = inventory(false, "linux")
  oracle.check_plan(report_of(wanted, {})?, wanted)
}

proc a_plan_with_only_the_links_task_is_rejected() -> Result[Unit, Error] {
  let wanted = inventory(false, "linux")
  let only_links = json.decode(r"""{"tasks": [{"name": "links", "state": "current", "detail": "links match"}], "counts": {"conflict": 0, "current": 1}}""")?
  rejects(oracle.check_plan(only_links, wanted), "a plan with only the links task")
}

proc a_wrong_state_extra_or_duplicate_task_is_rejected() -> Result[Unit, Error] {
  let wanted = inventory(false, "linux")
  var wrong: Map[Str] = {}
  wrong = wrong.set("tool:fd", "current")
  rejects(oracle.check_plan(report_of(wanted, wrong)?, wanted), "a task in the wrong state")?
  var extra = wanted
  extra = extra.set("tool:extra", ["apply"])
  rejects(oracle.check_plan(report_of(extra, {})?, wanted), "an unexpected task")?
  let base = report_of(wanted, {})?.require(Map[Any])?
  let listed = base.get("tasks")?.require(List[Any])?
  let counted = base.get("counts")?.require(Map[Int])?
  let doubled = listed.push(listed[1])
  rejects(oracle.check_plan(json.decode(json.encode({tasks: doubled, counts: counted.set("apply", (counted.get("apply") ?? 0) + 1)})?)?, wanted), "a duplicate task")?
  rejects(oracle.check_plan(json.decode(json.encode({tasks: listed, counts: counted.set("conflict", 1)})?)?, wanted), "a conflict count")
}

proc the_link_manifest_follows_layers_markers_and_declared_links() -> Result[Unit, Error] {
  let root = fp"{fresh("manifest-tree")?}/repo"
  for rel in ["dotfiles/base/.zshrc", "dotfiles/base/.config/app/.sym-dir", "dotfiles/base/.config/app/nested/file", "dotfiles/base/.agents/skills/.sym-dir",
              "dotfiles/base/.agents/skills/one/SKILL.md", "dotfiles/base/.fx/file", "dotfiles/base/.config/other/settings.json",
              "dotfiles/base/.config/other/.settings.json.lock", "dotfiles/linux/.profile", "dotfiles/darwin/.other"] {
    fp"{root}/{rel}".parent().mkdir(true)?
    fp"{root}/{rel}".write("x")?
  }
  for words in [["init", "-q"], ["add", "-A"]] {
    let ran = cd (root) { run.capture --text git -c core.fsmonitor=false @words }?
    expect(ran.status.exit_code()? == 0, ran.stderr)?
  }
  var switches: Map[Bool] = {}
  switches = switches.set("claude", true).set("fx", false)
  let specs = oracle.link_manifest(root, "linux", switches)?
  expect((specs.keys() |> sort()) == [".agents/skills", ".claude/skills", ".config/app", ".config/other/settings.json", ".profile", ".zshrc"],
         "declared links " + specs.keys().join(separator: ","))?
  let home = fresh("manifest-home")?
  let texts = oracle.link_texts(specs, home)?
  let base = f"{fp"{root}/dotfiles/base".resolve()?}"
  let real = f"{home.resolve()?}"
  expect(texts.get(".zshrc")? == oracle.relpath(f"{base}/.zshrc", real), "file link text")?
  expect(texts.get(".config/app")? == oracle.relpath(f"{base}/.config/app", f"{real}/.config"), "directory link text")?
  expect(texts.get(".claude/skills")? == "../.agents/skills", "declared link text")
}

proc relative_paths_follow_posixpath() -> Result[Unit, Error] {
  expect(oracle.relpath("/a/b/c", "/a/d") == "../b/c", "up and down")?
  expect(oracle.relpath("/a/b", "/a/b") == ".", "same path")?
  expect(oracle.relpath(".agents/skills", ".claude") == "../.agents/skills", "relative inputs")?
  expect(oracle.relpath(".agents/skills", "") == ".agents/skills", "an empty start")
}

proc a_backlog_has_the_requested_tickets_in_priority_order() -> Result[Unit, Error] {
  let seed = "Prefix: X\nNext: 3\n\n### X-1 · P1 · first title\n\n- **Area:** A\n- **Blocked by:** X-2, other/repo:Y-1\n\n### X-2 · P2 · second title\n\n- **Area:** B\n"
  let made = oracle.backlog(seed, 5, "BEN")?
  expect("**Blocked by:**" not in made, "source dependency metadata must not follow cloned ticket IDs")?
  let order = [line for line in made.lines() if line.starts_with("### ")]
  expect(order == ["### BEN-4 · P1 · second title", "### BEN-1 · P2 · first title", "### BEN-5 · P2 · first title", "### BEN-2 · P3 · second title", "### BEN-3 · P4 · first title"],
         "ticket order " + order.join(separator: " | "))?
  expect(made.starts_with("Prefix: BEN\nNext: 6\n\n### BEN-4 · P1 · second title\n\n- **Area:** B\n\n### BEN-1"), "backlog head: " + made)?
  match oracle.backlog("no tickets here\n", 3, "BEN") {
    Ok(_) => Err(TestError.Failed("a source without tickets was accepted"))
    Err(_) => Ok()
  }
}

proc outcome(name: Str, result: Result[Unit, Error]) -> Bool {
  match result {
    Ok(_) => {
      print f"ok: {name}"
      true
    }
    Err(failure) => {
      print f"FAIL: {name}: {failure.message}"
      false
    }
  }
}

let results = [
  outcome("a_run_whose_output_fails_validation_exits_nonzero_without_timings", a_run_whose_output_fails_validation_exits_nonzero_without_timings()),
  outcome("valid_runs_report_interleaved_wall_cpu_and_rss", valid_runs_report_interleaved_wall_cpu_and_rss()),
  outcome("work_directory_holds_the_scratch_fixture_and_is_left_empty", work_directory_holds_the_scratch_fixture_and_is_left_empty()),
  outcome("the_xsh_override_needs_a_complete_runtime", the_xsh_override_needs_a_complete_runtime()),
  outcome("the_sync_rows_exist_without_runtime_flags_and_none_is_python", the_sync_rows_exist_without_runtime_flags_and_none_is_python()),
  outcome("todo_journeys_launch_todo_directly", todo_journeys_launch_todo_directly()),
  outcome("every_row_named_for_an_executor_launches_that_executor", every_row_named_for_an_executor_launches_that_executor()),
  outcome("a_correct_links_home_is_accepted", a_correct_links_home_is_accepted()),
  outcome("the_right_symlink_count_under_unrelated_names_is_rejected", the_right_symlink_count_under_unrelated_names_is_rejected()),
  outcome("the_right_link_names_with_wrong_destinations_are_rejected", the_right_link_names_with_wrong_destinations_are_rejected()),
  outcome("a_link_replaced_by_a_file_is_rejected", a_link_replaced_by_a_file_is_rejected()),
  outcome("a_missing_sentinel_or_leftover_journal_is_rejected", a_missing_sentinel_or_leftover_journal_is_rejected()),
  outcome("a_missing_ownership_record_is_rejected", a_missing_ownership_record_is_rejected()),
  outcome("a_tampered_ownership_fingerprint_is_rejected", a_tampered_ownership_fingerprint_is_rejected()),
  outcome("an_empty_state_directory_is_tolerated_only_where_declared", an_empty_state_directory_is_tolerated_only_where_declared()),
  outcome("a_modified_converged_home_is_rejected", a_modified_converged_home_is_rejected()),
  outcome("a_correct_tools_home_is_accepted", a_correct_tools_home_is_accepted()),
  outcome("executables_with_unrelated_bytes_and_no_receipt_are_rejected", executables_with_unrelated_bytes_and_no_receipt_are_rejected()),
  outcome("a_launcher_pointing_at_other_bytes_is_rejected", a_launcher_pointing_at_other_bytes_is_rejected()),
  outcome("a_tool_payload_with_changed_bytes_is_rejected", a_tool_payload_with_changed_bytes_is_rejected()),
  outcome("a_missing_tool_ownership_record_or_receipt_is_rejected", a_missing_tool_ownership_record_or_receipt_is_rejected()),
  outcome("tools_staging_leftovers_are_rejected", tools_staging_leftovers_are_rejected()),
  outcome("the_expected_inventory_follows_the_server_profile", the_expected_inventory_follows_the_server_profile()),
  outcome("the_complete_inventory_is_accepted", the_complete_inventory_is_accepted()),
  outcome("a_plan_with_only_the_links_task_is_rejected", a_plan_with_only_the_links_task_is_rejected()),
  outcome("a_wrong_state_extra_or_duplicate_task_is_rejected", a_wrong_state_extra_or_duplicate_task_is_rejected()),
  outcome("the_link_manifest_follows_layers_markers_and_declared_links", the_link_manifest_follows_layers_markers_and_declared_links()),
  outcome("relative_paths_follow_posixpath", relative_paths_follow_posixpath()),
  outcome("a_backlog_has_the_requested_tickets_in_priority_order", a_backlog_has_the_requested_tickets_in_priority_order()),
]
let failed = [passed for passed in results if !passed]
exit 1 unless failed.is_empty()
