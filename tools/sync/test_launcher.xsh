##! Behavior of the POSIX `sync` launcher.

use xsh_prepared as xp

const MODULE = "test_launcher"
const HELP = "LauncherTests.test_help_reference_and_command_pages_are_side_effect_free"
const DEFAULT = "LauncherTests.test_default_runs_xsh_and_spawns_no_python"
const SELECTOR = "LauncherTests.test_a_nonempty_executor_selector_exits_2"
const HOST_ROOT = "LauncherTests.test_a_relative_host_root_exits_2_before_any_executor_starts"
const ACCOUNT_PATHS = "LauncherTests.test_a_scratch_home_with_the_accounts_xdg_paths_exits_2"
const SCOPE = "LauncherTests.test_only_all_leaves_this_machine"
const RUNNERS = "LauncherTests.test_check_runs_the_xsh_driver"
const INVENTORY = "LauncherTests.test_inventory_report"
const TRIPLES = ["aarch64-apple-darwin", "x86_64-unknown-linux-musl", "aarch64-unknown-linux-musl"]
const COMMANDS = ["apply", "all", "plan", "doctor", "links", "tools", "bridge", "list", "launchers", "uninstall", "check", "check docs",
                  "layers", "hosts", "hosts pull", "hosts plan", "hosts doctor", "hosts apply"]
const FULL_PATH = "/usr/bin:/bin:/usr/sbin:/sbin"

proc launcher() -> Result[Path, Error] {
  Ok(fp"{xp.repository()?}/sync")
}

proc sync_run(c: xp.Case, launched: Path, arguments: List[Str], found: Map[Str]) -> Result[xp.Run, Error] {
  xp.exec(["/bin/sh", launched.display()] + arguments, found, xp.repository()?)
}

proc empty_home(c: xp.Case) -> Result[Path, Error] {
  let home = fp"{c.root}/home"
  home.mkdir(parents: true)?
  Ok(home)
}

proc no_entries(label: Str, directory: Path) -> Result[Unit, Error] {
  xp.same_json(label, [entry.name for entry in fs.children(directory)?], [])
}

proc help_arguments() -> List[List[Str]] {
  var found: List[List[Str]] = [["-h"], ["--help"], ["help"]]
  for command in COMMANDS {
    for flag in ["-h", "--help"] { found = found.push(command.split(" ") + [flag]) }
  }
  found
}

proc help_pages_are_side_effect_free(c: xp.Case) -> Result[Unit, Error] {
  let home = empty_home(c)?
  fp"{c.root}/tmp".mkdir(parents: true)?
  let found: Map[Str] = {HOME: home.display(), TMPDIR: f"{c.root}/tmp", PATH: FULL_PATH}
  var reference = ""
  for arguments in help_arguments() {
    let ran = sync_run(c, launcher()?, arguments, found)?
    let label = arguments.join(separator: " ")
    xp.same_int(f"{label} exit", ran.code, 0)?
    xp.same(f"{label} stderr", ran.err, "")?
    if reference == "" { reference = ran.out }
    xp.same(f"{label} stdout", ran.out, reference)?
  }
  for command in COMMANDS { xp.has(command, reference, "sh sync " + command)? }
  for option in ["--all", "--show-all", "--json", "--plan", "--changed", "--base REV", "--check"] { xp.has(option, reference, option)? }
  let halves = reference.split("Examples:\n", maxsplit: 1)
  xp.expect(halves.len() == 2, "the help page has no Examples section")?
  let examples = halves[1].lines()
  xp.expect(examples.len() > 0, "the help page lists no examples")?
  let option_form = regex.compile("^--[A-Za-z0-9_-]+")?
  for example in examples {
    xp.expect(example.starts_with("  sh sync "), f"example {example} does not start with sh sync")?
    for word in example.fields() {
      for found_option in option_form.find(word) { xp.has(f"option of {example}", halves[0], found_option.text)? }
    }
  }
  no_entries("home", home)
}

proc forbidden_python(directory: Path, log: Path) -> Result[Unit, Error] {
  directory.mkdir(parents: true)?
  for name in ["python3", "python"] {
    fp"{directory}/{name}".write("#!/bin/sh\necho \"" + "$" + "0\" >> " + log.display() + "\nexit 1\n", mode: 0o755)?
  }
  Ok()
}

proc default_runs_xsh_and_spawns_no_python(c: xp.Case) -> Result[Unit, Error] {
  if (env.get("SYNC_LINKS_XSH") ?? "") != "" or (env.get("SYNC_LINKS_XSH_BUILDLIB") ?? "") != "" {
    print "note: the launcher runs the pinned runtime, not SYNC_LINKS_XSH; this case does not run with the overrides"
    return Ok()
  }
  let home = empty_home(c)?
  let log = fp"{c.root}/host-python.log"
  let path_dir = fp"{c.root}/path"
  forbidden_python(fp"{home}/.local/bin", log)?
  forbidden_python(path_dir, log)?
  let known = xp.runtime()?
  let cache = fp"{c.root}/xsh-cache"
  cache.mkdir(parents: true)?
  let _ = fs.copy_file(Path(known.exe), fp"{cache}/{Path(known.exe).name()}", mode: 0o755)?
  let _ = fs.copy_tree(Path(known.library), fp"{cache}/{Path(known.library).name()}")?
  let forbidden = fp"{c.root}/forbidden-python-cache"
  let found = xp.environment(c.root, {SYNC_XSH_CACHE: cache.display(), BUILDLIB_CACHE: forbidden.display()}, home: home, search: [path_dir])?
  let ran = sync_run(c, launcher()?, ["list"], found)?
  xp.expect(ran.code == 0, f"sync list exited {ran.code}: {ran.err}")?
  xp.expect("fd" in ran.out.fields(), "sync list does not name fd")?
  xp.expect("fx" in ran.out.fields(), "sync list does not name fx")?
  xp.expect(!xp.has_entry(log), "sync ran a host python3")?
  xp.expect(!xp.has_entry(forbidden), "sync bootstrapped the buildlib Python")
}

proc a_nonempty_executor_selector_exits_2(c: xp.Case) -> Result[Unit, Error] {
  let home = empty_home(c)?
  for selector in ["python", "xsh", "fast"] {
    let ran = sync_run(c, launcher()?, ["list"], {HOME: home.display(), PATH: FULL_PATH, SYNC_EXECUTOR: selector})?
    xp.same_int(f"{selector} exit", ran.code, 2)?
    xp.same(f"{selector} stdout", ran.out, "")?
    xp.same(f"{selector} stderr", ran.err, "sync: SYNC_EXECUTOR is retired: XSH is the only sync executor\n")?
  }
  no_entries("home", home)
}

proc a_relative_host_root_exits_2(c: xp.Case) -> Result[Unit, Error] {
  let home = empty_home(c)?
  let ran = sync_run(c, launcher()?, ["plan"], {HOME: home.display(), PATH: FULL_PATH, SYNC_HOST_ROOT: "host-root"})?
  xp.same_int("exit", ran.code, 2)?
  xp.same("stdout", ran.out, "")?
  xp.same("stderr", ran.err, "sync: set SYNC_HOST_ROOT to an absolute path\n")?
  no_entries("home", home)
}

proc a_scratch_home_with_the_accounts_xdg_paths_exits_2(c: xp.Case) -> Result[Unit, Error] {
  let account = xp.exec(["/bin/sh", "-c", "eval \"cd ~$(id -un)\" && pwd -P"], {PATH: FULL_PATH}, xp.repository()?)?.out.trim()
  let home = empty_home(c)?
  let runtime = fp"{c.root}/xsh"
  runtime.write("#!/bin/sh\necho started\n", mode: 0o755)?
  let entry = fp"{c.root}/buildlib.xsh"
  entry.write("")?
  let base: Map[Str] = {HOME: home.display(), PATH: FULL_PATH, SYNC_FD_XSH: runtime.display(), SYNC_FD_XSH_ENTRY: entry.display()}
  let standard: Map[Str] = {XDG_DATA_HOME: ".local/share", XDG_STATE_HOME: ".local/state", XDG_CONFIG_HOME: ".config"}
  for {key, value} in standard {
    let refused = sync_run(c, launcher()?, ["tools", "git"], base.set(key, f"{account}/{value}"))?
    xp.same_int(f"{key} in the account's home", refused.code, 2)?
    xp.same(f"{key} stdout", refused.out, "")?
    xp.has(f"{key} stderr", refused.err, f"set {key} inside HOME")?
    let absent = f"{account}/{value}/absent-{key}"
    let missing = sync_run(c, launcher()?, ["tools", "git"], base.set(key, absent))?
    xp.same_int(f"{key} missing directory in the account's home", missing.code, 2)?
    xp.has(f"{key} missing directory stderr", missing.err, f"set {key} inside HOME")?
    let bare = sync_run(c, launcher()?, ["tools", "git"], base.set(key, f"{account}/{value}").set("PATH", f"{c.root}/no-programs"))?
    xp.same_int(f"{key} without id on PATH ({bare.err})", bare.code, 2)?
    xp.has(f"{key} without id on PATH", bare.err, f"set {key} inside HOME")?
    let scratch = sync_run(c, launcher()?, ["tools", "git"], base.set(key, f"{c.root}/elsewhere"))?
    xp.same(f"{key} in scratch ({scratch.err})", scratch.out, "started\n")?
    let own = sync_run(c, launcher()?, ["tools", "git"], base.set("HOME", account).set(key, f"{account}/{value}"))?
    xp.same(f"{key} with the account's HOME ({own.err})", own.out, "started\n")?
  }
  no_entries("home", home)
}

proc check_runs_the_xsh_driver(c: xp.Case) -> Result[Unit, Error] {
  let checkout = fp"{c.root}/checkout"
  fp"{checkout}/bootstrap".mkdir(parents: true)?
  fp"{c.root}/bin".mkdir(parents: true)?
  let copy = fp"{checkout}/sync"
  copy.write(launcher()?.read_text()?, mode: 0o755)?
  let log = fp"{c.root}/calls.log"
  for target in [fp"{checkout}/bootstrap/xsh-run"] {
    target.write("#!/bin/sh\nprintf \"%s\\n\" \"" + target.name() + " $*\" >> " + log.display() + "\nexit 0\n", mode: 0o755)?
  }
  let found: Map[Str] = {HOME: c.root.display(), PATH: f"{c.root}/bin:{FULL_PATH}"}
  let lists: List[List[Str]] = [["check"], ["check", "docs", "--check"], ["check", "--plan", "--base", "HEAD"], ["check", "--full", "--base", "HEAD^1", "--shard", "1/4"]]
  for arguments in lists {
    let ran = sync_run(c, copy, arguments, found)?
    xp.same_int(arguments.join(separator: " ") + " exit", ran.code, 0)?
    xp.same(arguments.join(separator: " ") + " stderr", ran.err, "")?
  }
  let calls = log.read_text()?.split("\n") |> where { |line| line != "" } |> collect()
  xp.same_int("call count", calls.len(), lists.len())?
  let driver = f"{checkout}/bootstrap/xsh-runtime.lock {checkout}/tools/checks/checks.xsh --"
  let rest: List[Str] = ["", " docs --check", " --plan --base HEAD", " --full --base HEAD^1 --shard 1/4"]
  for index in range(lists.len()) {
    let words = calls[index].split(" ", maxsplit: 2)
    xp.same(f"call {index} program", words[0], "xsh-run")?
    xp.expect(words[1] in TRIPLES, f"call {index} named the runtime target {words[1]}")?
    xp.same(f"call {index} arguments", words[2], driver + rest[index])?
  }
}

proc only_all_leaves_this_machine(c: xp.Case) -> Result[Unit, Error] {
  let home = empty_home(c)?
  let runtime = fp"{c.root}/xsh"
  runtime.write("#!/bin/sh\nwhile [ \"$1\" != -- ]; do shift; done\nshift 4\nprintf '%s\\n' \"$*\"\n", mode: 0o755)?
  let entry = fp"{c.root}/buildlib.xsh"
  entry.write("")?
  let found: Map[Str] = {HOME: home.display(), PATH: FULL_PATH, SYNC_FD_XSH: runtime.display(), SYNC_FD_XSH_ENTRY: entry.display()}
  let cases: List[List[Str]] = [["./sync", ""], ["sync", ""], [launcher()?.display(), ""], ["./sync plan", "plan"], ["./sync all", "hosts reconcile"],
                                 ["sync all --dry-run", "hosts reconcile --dry-run"]]
  for item in cases {
    let ran = xp.exec(["/bin/sh"] + item[0].split(" "), found, xp.repository()?)?
    xp.same_int(f"{item[0]} exit ({ran.err})", ran.code, 0)?
    xp.same(item[0], ran.out, item[1] + "\n")?
  }
}

proc inventory_report(c: xp.Case) -> Result[Unit, Error] {
  let home = empty_home(c)?
  let found = xp.environment(c.root, home: home)?
  let ran = xp.run_script(fp"{xp.repository()?}/tools/sync/test_xsh_inventory_report.xsh", [], found, xp.repository()?)?
  xp.same_int("inventory report exit: " + ran.err, ran.code, 0)?
  xp.same("inventory report", ran.out, "inventory observations passed\n")
}

const CASES = [HELP, DEFAULT, SELECTOR, HOST_ROOT, ACCOUNT_PATHS, SCOPE, RUNNERS, INVENTORY]

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name {
    "LauncherTests.test_help_reference_and_command_pages_are_side_effect_free" => help_pages_are_side_effect_free(c)
    "LauncherTests.test_default_runs_xsh_and_spawns_no_python" => default_runs_xsh_and_spawns_no_python(c)
    "LauncherTests.test_a_nonempty_executor_selector_exits_2" => a_nonempty_executor_selector_exits_2(c)
    "LauncherTests.test_a_relative_host_root_exits_2_before_any_executor_starts" => a_relative_host_root_exits_2(c)
    "LauncherTests.test_a_scratch_home_with_the_accounts_xdg_paths_exits_2" => a_scratch_home_with_the_accounts_xdg_paths_exits_2(c)
    "LauncherTests.test_only_all_leaves_this_machine" => only_all_leaves_this_machine(c)
    "LauncherTests.test_check_runs_the_xsh_driver" => check_runs_the_xsh_driver(c)
    "LauncherTests.test_inventory_report" => inventory_report(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, CASES, [], dispatch, args)
