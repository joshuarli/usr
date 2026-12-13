##! Bench workloads: scratch fixtures, measured runs and the validation each row's output must pass.

use oracle
use sync_inventory
use sync_links

## The journeys the bench times.
export enum Row { SyncList, SyncLinksFresh, SyncLinksConverged, SyncToolsWarm, SyncToolsMixed, SyncPlan, Mdtool, TodoList, TodoCheck, TodoAdd }

## Where the XSH prepared-program cache stands for the sync rows.
export enum Cache: Str { Off = "off", Miss = "miss", Hit = "hit" }

## Every row in the order the bench lists and runs them.
export const ROWS = [SyncList, SyncLinksFresh, SyncLinksConverged, SyncToolsWarm, SyncToolsMixed, SyncPlan, Mdtool, TodoList, TodoCheck, TodoAdd]

const CHECKED = rx"files checked: [1-9]"
const XSH_SELECTION = ["SYNC_XSH_LOCK", "SYNC_XSH_BUILDLIB", "SYNC_XSH_ASSET", "SYNC_XSH_CACHE", "SYNC_FD_XSH", "SYNC_FD_XSH_ENTRY"]

## A candidate XSH runtime and the buildlib modules that go with it.
export type Candidate = {binary: Path, buildlib: Path}

## The scratch tree the rows run in and what the sync rows run on.
export type Fixture = {root: Path, scratch: Path, candidate: Candidate?, cache: Cache, platform: Str}

## One command to run: its environment is the parent's with the overlay set and the names in unset removed.
export type Invocation = {argv: List[Str], cwd: Path, env: Map[Str], unset: List[Str], stdin: Path?}

## What one run printed and cost.
export type Outcome = {code: Int, stdout: Str, stderr: Str, wall_us: Int, cpu_us: Int, maxrss: Int}

## One prepared run, with the home it uses and what the home looked like before it.
export type Prepared = {call: Invocation, home: Path, before: Map[oracle.Identity]}

## The name a row is selected and reported by.
export pure row_name(row: Row) -> Str {
  match row {
    SyncList => "sync-list.xsh"
    SyncLinksFresh => "sync-links-fresh.xsh"
    SyncLinksConverged => "sync-links-converged.xsh"
    SyncToolsWarm => "sync-tools-warm.xsh"
    SyncToolsMixed => "sync-tools-mixed.xsh"
    SyncPlan => "sync-plan.xsh"
    Mdtool => "mdtool-check"
    TodoList => "todo-list"
    TodoCheck => "todo-check"
    TodoAdd => "todo-add"
  }
}

## What a row does, in a sentence.
export pure journey(row: Row) -> Str {
  match row {
    SyncList => "list the server profile's default tools"
    SyncLinksFresh => "apply layer links into an empty scratch home"
    SyncLinksConverged => "reconcile links on an already linked home"
    SyncToolsWarm => "install four locked tools from a warm buildlib cache"
    SyncToolsMixed => "reconcile four locked tools, two current and two missing"
    SyncPlan => "preview the server profile on a linked home"
    Mdtool => "audit a copy of the tracked tree after a doc edit adds a broken link"
    TodoList => f"list a {oracle.TICKETS}-ticket backlog as JSON"
    TodoCheck => f"validate a {oracle.TICKETS}-ticket backlog"
    TodoAdd => f"file one ticket into a {oracle.TICKETS}-ticket backlog"
  }
}

## The scratch tree a run's fixtures live in.
export proc fixture(root: Path, scratch: Path, candidate: Candidate?, cache: Cache) -> Result[Fixture, Error] {
  let platform = (run.text uname -s).trim().lower()
  Ok(Fixture(root: root, scratch: scratch, candidate: candidate, cache: cache, platform: platform))
}

pure bin(f: Fixture) -> Path { fp"{f.root}/dotfiles/base/.local/bin" }

proc tail(text: Str, limit: Int) -> Str {
  let size = text.count_chars()
  (if size > limit { text[size - limit..] } else { text }).trim()
}

proc front(text: Str, limit: Int) -> Str {
  if text.count_chars() > limit { text[0..limit] } else { text }
}

proc expect_exit(outcome: Outcome, code: Int) -> Result[Unit, Error] {
  let shown = tail(if outcome.stderr != "" { outcome.stderr } else { outcome.stdout }, 400)
  oracle.expect(outcome.code == code, f"exit {outcome.code}, expected {code}: {shown}")
}

proc parse_json(text: Str) -> Result[Any, Error] {
  match json.decode(text) {
    Ok(value) => Ok(value)
    Err(failure) => Err(oracle.BenchError.Invalid(f"output is not JSON: {failure.message}"))
  }
}

proc last_json(text: Str) -> Result[Any, Error] {
  let lines = [line for line in text.lines() if line.trim() != ""]
  oracle.expect(!lines.is_empty(), "no output")?
  match json.decode(lines[lines.len() - 1]) {
    Ok(value) => Ok(value)
    Err(failure) => Err(oracle.BenchError.Invalid(f"last output line is not JSON: {failure.message}"))
  }
}

proc object_of(value: Any, what: Str) -> Result[Map[Any], Error] {
  match value.require(Map[Any]) {
    Ok(object) => Ok(object)
    Err(_) => Err(oracle.BenchError.Invalid(f"{what} is not a JSON object"))
  }
}

proc member(object: Map[Any], key: Str) -> Any {
  object.get(key) ?? null
}

proc text_of(value: Any) -> Str? {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => null
  }
}

proc int_of(value: Any) -> Int? {
  match value.require(Int) {
    Ok(number) => number
    Err(_) => null
  }
}

proc seconds_us(text: Str) -> Int {
  let parts = text.trim().split(".")
  let whole = parts[0].parse_int() ?? 0
  let fraction = if parts.len() > 1 { (parts[1] + "000000")[0..6].parse_int() ?? 0 } else { 0 }
  whole * 1000000 + fraction
}

## Run a command without measuring it.
export proc execute(f: Fixture, call: Invocation) -> Result[Outcome, Error] {
  let out = fp"{f.scratch}/execute-out"
  let err = fp"{f.scratch}/execute-err"
  let argv = launch(call)
  let started = time.monotonic()?
  let status = process.run(process.command_argv("env", argv, cwd: call.cwd, stdin: call.stdin ?? p"/dev/null", stdout: out, stderr: err))?
  let elapsed = time.monotonic()? - started
  Ok(Outcome(code: if status.exited() { status.exit_code()? } else { -1 }, stdout: out.read_text()?, stderr: err.read_text()?,
             wall_us: elapsed / 1000, cpu_us: 0, maxrss: 0))
}

pure launch(call: Invocation) -> List[Str] {
  let assignments = [f"{pair.key}={pair.value}" for pair in call.env]
  var argv = ["env"]
  for name in call.unset { argv = argv + ["-u", name] }
  argv + assignments + call.argv
}

## Run a command and record its wall time, CPU time and peak resident memory.
export proc measure(f: Fixture, call: Invocation) -> Result[Outcome, Error] {
  let out = fp"{f.scratch}/measure-out"
  let err = fp"{f.scratch}/measure-err"
  let report = fp"{f.scratch}/measure-time"
  let flags = if f.platform == "darwin" { ["-l"] } else { ["-v"] }
  let argv = ["/usr/bin/time"] + flags + ["-o", report.display()] + launch(call)
  let started = time.monotonic()?
  let status = process.run(process.command_argv(argv[0], argv, cwd: call.cwd, stdin: call.stdin ?? p"/dev/null", stdout: out, stderr: err))?
  let elapsed = time.monotonic()? - started
  var cpu_total = 0
  var maxrss = 0
  for line in report.read_text()?.lines() {
    let words = line.words()
    if f.platform == "darwin" {
      if words.len() == 6 and words[1] == "real" and words[3] == "user" and words[5] == "sys" { cpu_total = seconds_us(words[2]) + seconds_us(words[4]) }
      if words.len() > 3 and line.trim().ends_with("maximum resident set size") { maxrss = words[0].parse_int() ?? 0 }
    } else {
      let text = line.trim()
      if text.starts_with("User time (seconds):") { cpu_total = cpu_total + seconds_us(text.split(": ")[1]) }
      if text.starts_with("System time (seconds):") { cpu_total = cpu_total + seconds_us(text.split(": ")[1]) }
      if text.starts_with("Maximum resident set size") { maxrss = (text.split(": ")[1].parse_int() ?? 0) * 1024 }
    }
  }
  oracle.expect(maxrss > 0, f"the time report holds no peak memory: {report.read_text()?.trim()}")?
  Ok(Outcome(code: if status.exited() { status.exit_code()? } else { -1 }, stdout: out.read_text()?, stderr: err.read_text()?,
             wall_us: elapsed / 1000, cpu_us: cpu_total, maxrss: maxrss))
}

proc next_number(f: Fixture) -> Result[Int, Error] {
  let counter = fp"{f.scratch}/.rounds"
  let current = if counter.exists()? { counter.read_text()?.trim().parse_int()? } else { 0 }
  counter.write(f"{current + 1}\n")?
  Ok(current + 1)
}

proc fresh(f: Fixture, name: Str) -> Result[Path, Error] {
  let home = fp"{f.scratch}/{name}-{next_number(f)?}"
  home.mkdir(true)?
  Ok(home)
}

proc last_fresh(f: Fixture, name: Str) -> Result[Path, Error] {
  let counter = fp"{f.scratch}/.rounds"
  Ok(fp"{f.scratch}/{name}-{counter.read_text()?.trim()}")
}

proc clean_home(f: Fixture, name: Str) -> Result[Path, Error] {
  let home = fresh(f, name)?
  fp"{home}/{oracle.HOME_SENTINEL}".write(oracle.sentinel_data())?
  Ok(home)
}

pure home_env(home: Path) -> Map[Str] {
  {HOME: home.display(), TARGET: home.display(), NO_COLOR: "1", XDG_CONFIG_HOME: f"{home}/.config", XDG_CACHE_HOME: f"{home}/.cache",
   XDG_DATA_HOME: f"{home}/.local/share", XDG_STATE_HOME: f"{home}/.local/state"}
}

proc triple_of() -> Result[Str, Error] {
  let sysname = (run.text uname -s).trim()
  let machine = (run.text uname -m).trim()
  match f"{sysname} {machine}" {
    "Darwin arm64" => Ok("aarch64-apple-darwin")
    "Linux x86_64" => Ok("x86_64-unknown-linux-musl")
    "Linux aarch64" => Ok("aarch64-unknown-linux-musl")
    else => Err(oracle.BenchError.Invalid(f"sync rows support aarch64-apple-darwin, aarch64-unknown-linux-musl, x86_64-unknown-linux-musl, not {sysname} {machine}"))
  }
}

proc offline(f: Fixture) -> Result[Path, Error] {
  let dir = fp"{f.scratch}/offline"
  return Ok(dir) when dir.exists()?
  dir.mkdir()?
  fp"{dir}/urls.json".write("{}")?
  let triple = triple_of()?
  var entries: Map[Any] = {}
  for locked in oracle.LOCKED {
    let name = if locked.version != "" { f"{locked.tool}-{locked.version}-{triple}.tar.xz" } else { f"{locked.tool}-{triple}.tar.xz" }
    var assets: Map[Any] = {}
    assets = assets.set(triple, {name: name, size: 1, sha256: oracle.digest(locked.tool)})
    entries = entries.set(locked.tool, {repository: locked.repository, tag: "release-bench", product: locked.tool, version: locked.version, assets: assets})
  }
  fp"{dir}/tools.lock.json".write(json.encode({schema: 1, tools: entries})?)?
  Ok(dir)
}

proc runtime_cache(f: Fixture) -> Result[Path, Error] {
  let cache = fp"{f.scratch}/runtime-cache"
  return Ok(cache) when cache.exists()?
  cache.mkdir()?
  let configured = env.get_or("XDG_CACHE_HOME", "")?
  let user_home = env.get_or("HOME", "")?
  let fallback = fp"{if configured != "" { configured } else { user_home + "/.cache" }}/usr-xsh"
  let named = env.get_or("SYNC_XSH_CACHE", "")?
  let source = if named != "" { Path(named) } else { fallback }
  if source.is_dir()? {
    let staged = fp"{cache}.staged"
    let _ = fs.copy_tree(source, staged, overwrite: true, follow_symlinks: false)?
    cache.remove_dir()?
    staged.rename(to: cache)?
  }
  let warm = fresh(f, "runtime-warm")?
  var overlay = home_env(warm)
  overlay = overlay.set("DL_PROFILE", "server").set("SYNC_XSH_CACHE", cache.display()).set("XSH_PREPARED_CACHE", "off")
  let call = Invocation(argv: ["/bin/sh", "sync", "list"], cwd: f.root, env: overlay, unset: [n for n in XSH_SELECTION if n not in overlay.keys()], stdin: null)
  expect_exit(execute(f, call)?, 0)?
  Ok(cache)
}

proc prepared_cache(f: Fixture) -> Result[Str, Error] {
  match f.cache {
    Off => Ok("off")
    Hit => {
      let shared = fp"{f.scratch}/xsh-prepared"
      shared.mkdir(true)?
      shared.chmod(448)?
      Ok(shared.display())
    }
    Miss => {
      let empty = fresh(f, "xsh-prepared")?
      empty.chmod(448)?
      Ok(empty.display())
    }
  }
}

proc sync_env(f: Fixture, home: Path) -> Result[Map[Str], Error] {
  let offline_dir = offline(f)?
  var overlay = home_env(home)
  overlay = overlay.set("DL_PROFILE", "server").set("HOMEBREW_NO_AUTO_UPDATE", "1")
  overlay = overlay.set("HOMEBREW_CACHE", f"{f.scratch}/homebrew/cache").set("HOMEBREW_LOGS", f"{f.scratch}/homebrew/logs")
  overlay = overlay.set("SYNC_XSH_OFFLINE_URLS", f"{offline_dir}/urls.json").set("USR_BUILDLIB_LOCK", f"{offline_dir}/tools.lock.json")
  overlay = overlay.set("XSH_PREPARED_CACHE", prepared_cache(f)?)
  if let candidate = f.candidate {
    overlay = overlay.set("SYNC_FD_XSH", candidate.binary.display()).set("SYNC_FD_XSH_ENTRY", f"{candidate.buildlib}/install.xsh")
  } else {
    overlay = overlay.set("SYNC_XSH_CACHE", runtime_cache(f)?.display())
  }
  Ok(overlay)
}

proc sync_call(f: Fixture, home: Path, words: List[Str]) -> Result[Invocation, Error] {
  let overlay = sync_env(f, home)?
  Ok(Invocation(argv: ["/bin/sh", "sync"] + words, cwd: f.root, env: overlay, unset: [n for n in XSH_SELECTION + ["XSH_MODULE_PATH"] if n not in overlay.keys()], stdin: null))
}

proc tool_call(f: Fixture, program: Str, words: List[Str], cwd: Path, stdin: Path?) -> Invocation {
  Invocation(argv: [program] + words, cwd: cwd, env: {NO_COLOR: "1"}, unset: ["XSH_MODULE_PATH"], stdin: stdin)
}

proc seeded_home(f: Fixture, name: Str, installed: List[Str]) -> Result[Path, Error] {
  let home = fresh(f, name)?
  let cache = fp"{home}/{oracle.CACHE}"
  for locked in oracle.LOCKED {
    let payload = fp"{cache}/{locked.tool}/{oracle.digest(locked.tool)}"
    for member in locked.members {
      let program = fp"{payload}/{member}"
      program.parent().mkdir(true)?
      program.write(oracle.payload_data(), 493)?
    }
  }
  fp"{cache}/cpython/{oracle.digest("cpython")}/bin/python3".symlink(to: Path("python3.15"))?
  let sentinel = fp"{home}/{oracle.BIN_SENTINEL}"
  sentinel.parent().mkdir(true)?
  sentinel.write(oracle.sentinel_data())?
  if !installed.is_empty() {
    expect_exit(execute(f, sync_call(f, home, ["tools"] + installed + ["--json"])?)?, 0)?
  }
  Ok(home)
}

proc read_switches(f: Fixture) -> Result[Map[Bool], Error] { sync_links.read_switches(f.root) }

proc link_texts(f: Fixture, home: Path) -> Result[Map[Str], Error] {
  let specs = oracle.link_manifest(f.root, f.platform, read_switches(f)?)?
  oracle.link_texts(specs, home)
}

proc check_links(f: Fixture, home: Path, empty_ok: List[Str]) -> Result[Unit, Error] {
  var sentinels: Map[Bytes] = {}
  sentinels = sentinels.set(oracle.HOME_SENTINEL, oracle.sentinel_data())
  oracle.check_links_home(home, link_texts(f, home)?, sentinels, empty_ok)
}

proc check_tools(home: Path) -> Result[Unit, Error] {
  var sentinels: Map[Bytes] = {}
  sentinels = sentinels.set(oracle.BIN_SENTINEL, oracle.sentinel_data())
  oracle.check_tools_home(home, sentinels)
}

proc plan_wanted(f: Fixture) -> Result[Map[List[Str]], Error] {
  let switches = read_switches(f)?
  let release = fp"/etc/os-release"
  let alpine = oracle.regular(release) and "ID=alpine" in [line.trim() for line in release.read_text()?.lines()]
  let declared = fp"{f.root}/host/alpine/tools-server.txt".read_text()?.words()
  var disabled: List[Str] = []
  for tool in declared {
    if !sync_inventory.install_enabled(tool, switches)? { disabled = disabled.push(tool) }
  }
  Ok(oracle.plan_expectation(declared, f.platform, alpine, switches.get("pi-subagent-bridge")?, disabled))
}

proc server_tools(f: Fixture) -> Result[List[Str], Error] {
  [name[5..] for name in plan_wanted(f)?.keys() if name.starts_with("tool:")] |> sort()
}

proc git(f: Fixture, cwd: Path, words: List[Str]) -> Result[Unit, Error] {
  let ran = cd (cwd) { run.capture --text git -c core.fsmonitor=false @words }?
  oracle.expect(ran.status.exit_code()? == 0, f"git {words.join(separator: " ")} failed: {ran.stderr.trim()}")
}

proc linked_home(f: Fixture) -> Result[Path, Error] {
  let home = fp"{f.scratch}/linked-home"
  return Ok(home) when home.exists()?
  home.mkdir()?
  let empty = fp"{f.scratch}/plan-empty-home"
  empty.mkdir()?
  let plan = execute(f, sync_call(f, empty, ["plan", "--json"])?)?
  expect_exit(plan, 0)?
  let report = object_of(last_json(plan.stdout)?, "plan report")?
  let counts = object_of(member(report, "counts"), "plan counts")?
  oracle.expect(int_of(member(counts, "conflict")) == 0, "sync plan of an empty home reports conflicts")?
  var links: Map[Any] = {}
  for task in member(report, "tasks").require(List[Map[Any]]) ?? [] {
    if text_of(member(task, "name")) == "links" { links = task }
  }
  oracle.expect(text_of(member(links, "state")) == "apply", "sync plan of an empty home has no links to apply")?
  let real = f"{empty.resolve()?}"
  var planned: List[Str] = []
  for part in (text_of(member(links, "detail")) ?? "").split("; ") {
    if part.starts_with("LINK: ") { planned = planned.push(oracle.relpath(part[6..].split(" -> ", maxsplit: 1)[0], real)) }
  }
  let declared = set.from(link_texts(f, empty)?.keys())
  let listed = set.from(planned)
  let apart = oracle.only_in(listed, declared) + oracle.only_in(declared, listed)
  oracle.expect(apart.is_empty(), f"sync plan lists links {apart[0..(if apart.len() > 5 { 5 } else { apart.len() })].join(separator: " ")} that the link manifest does not, or the reverse")?
  fp"{home}/{oracle.HOME_SENTINEL}".write(oracle.sentinel_data())?
  expect_exit(execute(f, sync_call(f, home, ["links", "--json"])?)?, 0)?
  check_links(f, home, [])?
  Ok(home)
}

proc tracked(f: Fixture, root: Path) -> Result[List[Str], Error] {
  let ran = cd (root) { run.capture --text git -c core.fsmonitor=false ls-files -z }?
  oracle.expect(ran.status.exit_code()? == 0, f"git ls-files failed: {ran.stderr.trim()}")?
  Ok([name for name in ran.stdout.split("\u{0}") if name != ""])
}

proc copy_tracked(f: Fixture, source: Path, dest: Path) -> Result[Unit, Error] {
  for rel in tracked(f, source)? {
    let from_file = fp"{source}/{rel}"
    let to_file = fp"{dest}/{rel}"
    to_file.parent().mkdir(true)?
    let stat = fs.stat(from_file, follow_symlinks: false)?
    if stat.kind == "symlink" {
      to_file.symlink(to: Path(f"{from_file.readlink()?}"))?
    } else if stat.kind == "file" {
      from_file.copy(to: to_file)?
      to_file.chmod(stat.mode.bit_and(4095))?
    }
  }
  Ok()
}

proc docs_tree(f: Fixture) -> Result[Path, Error] {
  let tree = fp"{f.scratch}/docs-tree"
  return Ok(tree) when tree.exists()?
  tree.mkdir()?
  copy_tracked(f, f.root, tree)?
  fp"{tree}/{oracle.EDITED_DOC}".write(f"# Notes\n\nSee [the missing page]({oracle.BROKEN_LINK}) and [the guide](README.md).\n")?
  git(f, tree, ["init", "-q"])?
  git(f, tree, ["add", "-A"])?
  Ok(tree)
}

proc backlog_tree(f: Fixture) -> Result[Path, Error] {
  let tree = fp"{f.scratch}/backlog"
  return Ok(tree) when tree.exists()?
  tree.mkdir()?
  fp"{tree}/TODO.md".write(oracle.backlog(fp"{f.root}/TODO.md".read_text()?, oracle.TICKETS, "BEN")?)?
  git(f, tree, ["init", "-q"])?
  let checked = execute(f, tool_call(f, f"{bin(f)}/todo", ["check", "--json"], tree, null))?
  expect_exit(checked, 0)?
  let ok = object_of(parse_json(checked.stdout)?, "todo check")?
  oracle.expect(member(ok, "ok") == true, f"generated backlog fails todo check: {front(checked.stdout, 400)}")?
  Ok(tree)
}

proc todo_copy(f: Fixture) -> Result[Prepared, Error] {
  let source = backlog_tree(f)?
  let tree = fresh(f, "backlog-edit")?
  fp"{tree}/TODO.md".write(fp"{source}/TODO.md".read_text()?)?
  git(f, tree, ["init", "-q"])?
  let input = fp"{tree}.json"
  input.write(json.encode({priority: "P2", title: "benchmark added ticket", area: "Bench", where: "tools/bench/bench.xsh",
                           problem: "A representative ticket body.", recommendation: "Keep it.", fix_with: "none", effort: "S"})?)?
  Ok(Prepared(call: tool_call(f, f"{bin(f)}/todo", ["add", "--json", "-"], tree, input), home: tree, before: {}))
}

## Build the fixture a row runs on and the command that runs it.
export proc prepare(f: Fixture, row: Row) -> Result[Prepared, Error] {
  match row {
    SyncList => {
      let home = fresh(f, "list-home")?
      Ok(Prepared(call: sync_call(f, home, ["list"])?, home: home, before: {}))
    }
    SyncLinksFresh => {
      let _ = linked_home(f)?
      let home = clean_home(f, "links-fresh")?
      Ok(Prepared(call: sync_call(f, home, ["links", "--json"])?, home: home, before: {}))
    }
    SyncLinksConverged => {
      let home = linked_home(f)?
      let before = oracle.identities(home)?
      Ok(Prepared(call: sync_call(f, home, ["links", "--json"])?, home: home, before: before))
    }
    SyncToolsWarm => {
      let home = seeded_home(f, "tools-warm", [])?
      Ok(Prepared(call: sync_call(f, home, ["tools"] + oracle.TOOLS + ["--json"])?, home: home, before: {}))
    }
    SyncToolsMixed => {
      let home = seeded_home(f, "tools-mixed", oracle.TOOLS[0..2])?
      Ok(Prepared(call: sync_call(f, home, ["tools"] + oracle.TOOLS + ["--json"])?, home: home, before: {}))
    }
    SyncPlan => {
      let home = linked_home(f)?
      Ok(Prepared(call: sync_call(f, home, ["plan", "--json"])?, home: home, before: {}))
    }
    Mdtool => {
      let tree = docs_tree(f)?
      Ok(Prepared(call: tool_call(f, "python3", ["-I", f"{bin(f)}/mdtool", "check", "--json", "--root", tree.display()], tree, null), home: tree, before: {}))
    }
    TodoList => {
      let tree = backlog_tree(f)?
      Ok(Prepared(call: tool_call(f, f"{bin(f)}/todo", ["list", "--json"], tree, null), home: tree, before: {}))
    }
    TodoCheck => {
      let tree = backlog_tree(f)?
      Ok(Prepared(call: tool_call(f, f"{bin(f)}/todo", ["check", "--json"], tree, null), home: tree, before: {}))
    }
    TodoAdd => { todo_copy(f) }
  }
}

proc task_states(outcome: Outcome) -> Result[Map[Str], Error] {
  expect_exit(outcome, 0)?
  var found: Map[Str] = {}
  for task in member(object_of(last_json(outcome.stdout)?, "sync report")?, "tasks").require(List[Map[Any]]) ?? [] {
    found = found.set(text_of(member(task, "name")) ?? "", text_of(member(task, "state")) ?? "")
  }
  Ok(found)
}

proc single(key: Str, value: Str) -> Map[Str] {
  var found: Map[Str] = {}
  found.set(key, value)
}

proc tools_states(current: Int) -> Map[Str] {
  var expected: Map[Str] = {}
  for index in range(0, oracle.TOOLS.len()) { expected = expected.set(f"tool:{oracle.TOOLS[index]}", if index < current { "current" } else { "applied" }) }
  expected
}

## Check the output and resulting state of a run against what the fixture declares.
export proc validate(f: Fixture, row: Row, prepared: Prepared, outcome: Outcome) -> Result[Unit, Error] {
  match row {
    SyncList => {
      expect_exit(outcome, 0)?
      let printed = outcome.stdout.words() |> sort()
      let wanted = server_tools(f)?
      oracle.expect(printed == wanted, f"sync list printed {front(outcome.stdout, 200)}, expected {wanted.join(separator: " ")}")
    }
    SyncLinksFresh => {
      oracle.expect(task_states(outcome)? == single("links", "applied"), f"sync links on an empty home: {tail(outcome.stdout, 300)}")?
      check_links(f, prepared.home, [])
    }
    SyncLinksConverged => {
      oracle.expect(task_states(outcome)? == single("links", "current"), f"sync links on a linked home: {tail(outcome.stdout, 300)}")?
      check_links(f, prepared.home, oracle.PLAN_STATE_DIRS)?
      oracle.check_unchanged(prepared.before, oracle.identities(prepared.home)?)
    }
    SyncToolsWarm => {
      oracle.expect(task_states(outcome)? == tools_states(0), f"sync tools: {tail(outcome.stdout, 300)}")?
      check_tools(prepared.home)
    }
    SyncToolsMixed => {
      oracle.expect(task_states(outcome)? == tools_states(2), f"sync tools: {tail(outcome.stdout, 300)}")?
      check_tools(prepared.home)
    }
    SyncPlan => {
      expect_exit(outcome, 0)?
      oracle.check_plan(last_json(outcome.stdout)?, plan_wanted(f)?)
    }
    Mdtool => {
      expect_exit(outcome, 1)?
      var found = false
      for line in outcome.stdout.lines() {
        continue when line.trim() == ""
        let finding = object_of(parse_json(line)?, "mdtool finding")?
        if text_of(member(finding, "severity")) == "error" and text_of(member(finding, "code")) == "L001" and
           text_of(member(finding, "file")) == oracle.EDITED_DOC and text_of(member(finding, "target")) == oracle.BROKEN_LINK { found = true }
      }
      oracle.expect(found, f"expected L001 for {oracle.BROKEN_LINK} in {oracle.EDITED_DOC}, got {front(outcome.stdout, 300)}")?
      oracle.expect(CHECKED.matches(outcome.stderr), f"mdtool checked no files: {tail(outcome.stderr, 200)}")
    }
    TodoList => {
      expect_exit(outcome, 0)?
      let data = object_of(parse_json(outcome.stdout)?, "todo list")?
      let tickets = (member(data, "tickets").require(List[Any])) ?? []
      oracle.expect(tickets.len() == oracle.TICKETS and int_of(member(data, "next")) == oracle.TICKETS + 1,
                    f"todo list returned {tickets.len()} tickets and Next {int_of(member(data, "next")) ?? -1}")
    }
    TodoCheck => {
      expect_exit(outcome, 0)?
      let data = object_of(parse_json(outcome.stdout)?, "todo check")?
      oracle.expect(member(data, "ok") == true and json.encode(member(data, "errors"))? == "[]", f"todo check: {front(outcome.stdout, 400)}")
    }
    TodoAdd => {
      expect_exit(outcome, 0)?
      let expected = f"BEN-{oracle.TICKETS + 1}"
      let data = object_of(parse_json(outcome.stdout)?, "todo add")?
      oracle.expect(text_of(member(data, "id")) == expected, f"todo add returned {front(outcome.stdout, 200)}, expected {expected}")?
      let text = fp"{prepared.home}/TODO.md".read_text()?
      oracle.expect(f"Next: {oracle.TICKETS + 2}\n" in text and f"### {expected} · P2 ·" in text, "todo add did not write the ticket and advance Next")
    }
  }
}
