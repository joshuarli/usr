##! The bridge worker command line (bridge_worker.xsh) for Claude and Pi on disposable homes, offline: the cases the Python claude-worker-test.py and pi-worker-test.py covered, run as child processes.

use xsh_prepared as xp
use xsh_tools_rig as rig

const MODULE = "test_xsh_bridge_worker"
const OWNER = "WorkerTests."
const BRIDGE = "pi-subagent-bridge"
const LEGACY = "usr-opencode-worker"
const SHA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const HELPERS = ["claude", "pi"]

type Package = {name: Str, version: Str}

const PACKAGES = [
  Package(name: "@earendil-works/pi-coding-agent", version: "1.10.0"),
  Package(name: "pi-subagents", version: "0.90.0"),
  Package(name: "pi-muse-subscription", version: "0.1.0"),
]

## One helper's disposable checkout and home: the checkout root is also the working directory the command runs in.
type Setup = {helper: Str, root: Path, home: Path, project: Path, runtime: Path, config: Path, found: Map[Str]}

proc host_names() -> Result[List[Str], Error] {
  let host = system.uname()?
  let darwin = host.sysname == "Darwin"
  if darwin and host.machine == "arm64" { return Ok(["darwin-arm64", "aarch64-apple-darwin"]) }
  if !darwin and host.machine == "x86_64" { return Ok(["linux-x64", "x86_64-unknown-linux-musl"]) }
  if !darwin and host.machine == "aarch64" { return Ok(["linux-arm64", "aarch64-unknown-linux-musl"]) }
  Err(xp.TestError.Failed(f"no host platform for {host.sysname} {host.machine}"))
}

proc switches(enabled: Bool) -> Result[Str, Error] {
  let base = json.decode(fp"{xp.repository()?}/harnesses.json".read_text()?)?.require(Map[Any])?
  Ok(json.encode(base.set(BRIDGE, enabled))?)
}

proc config_of(helper: Str) -> Str {
  if helper == "claude" { ".claude.json" } else { ".pi/agent/mcp.json" }
}

proc stub(root: Path, name: Str, text: Str) -> Result[Unit, Error] {
  fp"{root}/bin/{name}".write(text, 0o755)
}

proc setup(c: xp.Case, helper: Str) -> Result[Setup, Error] {
  let root = fp"{c.root}/{helper}"
  let home = fp"{root}/home"
  let project = fp"{root}/tools/pi-subagent-bridge"
  fp"{project}/src".mkdir(parents: true)?
  fp"{root}/bin".mkdir(parents: true)?
  home.mkdir(parents: true)?
  fp"{root}/harnesses.json".write(switches(true)?)?
  fp"{project}/src/server.ts".write("export {}\n")?
  var dependencies: Map[Any] = {}
  for package in PACKAGES { dependencies = dependencies.set(package.name, package.version) }
  fp"{project}/package.json".write(json.encode({dependencies: dependencies})?)?
  stub(root, "node", "#!/bin/sh\nprintf 'v26.13.1\\n'\n")?
  stub(root, "npm", "#!/bin/sh\necho illegal-npm >&2\nexit 99\n")?
  stub(root, "opencode", "#!/bin/sh\nif [ \"$1\" = service ]; then echo stopped; exit 0; fi\nexit 1\n")?
  let names = host_names()?
  let target: Map[Any] = {archive: f"pi-full-1.5.0-{names[1]}.tar.xz", sha256: SHA, bytes: 1}
  var targets: Map[Any] = {}
  targets = targets.set(names[0], target)
  let pin: Map[Any] = {schema: 1, release_url: "https://example.invalid/pi/", builder_revision: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", profile: "full", version: "1.5.0",
                       provenance_sha256: "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc", targets: targets}
  fp"{root}/tools/pi".mkdir(parents: true)?
  fp"{root}/tools/pi/runtime.pin.json".write(json.encode(pin)?)?
  let prefix = fp"{home}/.local/share/pi-runtime"
  let runtime = fp"{prefix}/releases/{SHA}"
  for package in PACKAGES {
    fp"{runtime}/node_modules/{package.name}".mkdir(parents: true)?
    fp"{runtime}/node_modules/{package.name}/package.json".write(json.encode({version: package.version})?)?
  }
  fp"{runtime}/node_modules/@earendil-works/pi-coding-agent/dist/bundle".mkdir(parents: true)?
  fp"{runtime}/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js".write("export {}")?
  fp"{runtime}/.usr-pi-release.json".write(json.encode({pin: pin, target: names[0], files: {}})?)?
  fp"{prefix}/.usr-pi-releases".write("")?
  fp"{prefix}/current".symlink(to: Path(f"releases/{SHA}"))?
  var found = xp.environment(c.root, {PATH: f"{root}/bin:/usr/bin:/bin"}, home: home)?
  let cache = Path(found.get("XSH_PREPARED_CACHE")?)
  if fs.stat(cache)?.mode.bit_and(4095) != 0o700 { rig.change_mode(c, "700", cache, found)? }
  Ok(Setup(helper: helper, root: root, home: home, project: project, runtime: runtime, config: fp"{home}/{config_of(helper)}", found: found))
}

## Runs one worker action and fails unless it succeeded exactly when success says it should.
proc action(s: Setup, words: List[Str], success: Bool = true) -> Result[xp.Run, Error] {
  let ran = xp.run_script(fp"{xp.source()?}/bridge_worker.xsh", [s.helper] + words, s.found, s.root)?
  let succeeded = ran.code == 0
  xp.expect(succeeded == success, f"{s.helper} {words.join(separator: " ")}: exit {ran.code}, wanted success {success}: {ran.out}{ran.err}")?
  Ok(ran)
}

proc document(s: Setup) -> Result[Map[Any], Error] {
  Ok(json.decode(s.config.read_text()?)?.require(Map[Any])?)
}

proc servers(s: Setup) -> Result[Map[Any], Error] {
  Ok(document(s)?.get("mcpServers")?.require(Map[Any])?)
}

## Adds the legacy registration as a copy of the bridge's, and with unrelated set an unrelated server and setting.
proc register_legacy(s: Setup, unrelated: Bool) -> Result[Unit, Error] {
  let found = document(s)?
  let listed = found.get("mcpServers")?.require(Map[Any])?
  let legacy = listed.set(LEGACY, listed.get(BRIDGE)?)
  if !unrelated {
    s.config.write(json.encode(found.set("mcpServers", legacy))?)?
    return Ok()
  }
  let keep = json.decode(r"""{"command": "keep", "args": []}""")?
  s.config.write(json.encode(found.set("mcpServers", legacy.set("unrelated", keep)).set("unrelatedSetting", "keep"))?)
}

proc dependency_link(s: Setup) -> Path {
  fp"{s.project}/node_modules"
}

proc enable(s: Setup, enabled: Bool) -> Result[Unit, Error] {
  fp"{s.root}/harnesses.json".write(switches(enabled)?)
}

type Scenario = proc(s: Setup) -> Result[Unit, Error]

proc each_helper(c: xp.Case, body: Scenario) -> Result[Unit, Error] {
  for helper in HELPERS { body(setup(c, helper)?)? }
  Ok()
}

proc offline_install_check_remove_and_idempotence(s: Setup) -> Result[Unit, Error] {
  xp.has(s.helper, action(s, ["plan"])?.out, "OFFLINE:")?
  xp.expect(!xp.has_entry(dependency_link(s)), f"{s.helper}: plan linked the dependency")?
  let _ = action(s, ["check"], success: false)?
  let _ = action(s, ["install"])?
  xp.expect(xp.kind_at(dependency_link(s)) == "symlink", f"{s.helper}: the dependency is not a symlink")?
  xp.same(s.helper, dependency_link(s).resolve()?.display(), fp"{s.runtime}/node_modules".resolve()?.display())?
  xp.expect(BRIDGE in servers(s)?, f"{s.helper}: the bridge is not registered")?
  let _ = action(s, ["check"])?
  let before = s.config.read_text()?
  let _ = action(s, ["install"])?
  xp.same(s.helper, s.config.read_text()?, before)?
  let _ = action(s, ["remove"])?
  xp.expect(BRIDGE not in servers(s)?, f"{s.helper}: the bridge is still registered")
}

proc foreign_bridge_dependency_directory_is_preserved(s: Setup) -> Result[Unit, Error] {
  let foreign = fp"{dependency_link(s)}/.pnpm"
  foreign.mkdir(parents: true)?
  fp"{foreign}/do-not-delete".write("sentinel")?
  let _ = action(s, ["install"], success: false)?
  xp.same(s.helper, fp"{foreign}/do-not-delete".read_text()?, "sentinel")
}

proc foreign_registration_is_preserved(s: Setup) -> Result[Unit, Error] {
  let given = r"""{"mcpServers": {"pi-subagent-bridge": {"command": "another", "args": ["different"]}}}"""
  s.config.parent().mkdir(parents: true)?
  s.config.write(given)?
  let _ = action(s, ["install"], success: false)?
  xp.same_json(s.helper, json.decode(s.config.read_text()?)?, json.decode(given)?)?
  xp.expect(!xp.has_entry(dependency_link(s)), f"{s.helper}: the dependency was linked")
}

proc runtime_unavailable_fails_closed(s: Setup) -> Result[Unit, Error] {
  fp"{s.runtime}/.usr-pi-release.json".remove()?
  let _ = action(s, ["install"], success: false)?
  xp.expect(!xp.has_entry(dependency_link(s)), f"{s.helper}: the dependency was linked")
}

proc legacy_owned_registration_migrates(s: Setup) -> Result[Unit, Error] {
  let _ = action(s, ["install"])?
  register_legacy(s, false)?
  let _ = action(s, ["check"], success: false)?
  let _ = action(s, ["install"])?
  xp.expect(LEGACY not in servers(s)?, f"{s.helper}: the legacy registration remains")
}

proc disabled_bridge_reconciles_owned_entries_without_runtime(s: Setup) -> Result[Unit, Error] {
  let _ = action(s, ["install"])?
  register_legacy(s, true)?
  enable(s, false)?
  fp"{s.runtime}/.usr-pi-release.json".remove()?
  dependency_link(s).remove()?
  xp.has(s.helper, action(s, ["plan"])?.out, "unregister disabled")?
  let _ = action(s, ["check"], success: false)?
  let _ = action(s, ["install"])?
  xp.same_json(s.helper, servers(s)?, json.decode(r"""{"unrelated": {"command": "keep", "args": []}}""")?)?
  xp.same(s.helper, document(s)?.get("unrelatedSetting")?.require(Str)?, "keep")?
  xp.expect(!xp.has_entry(dependency_link(s)), f"{s.helper}: the dependency was linked")?
  xp.expect(!xp.has_entry(fp"{s.home}/.local/state/sync/{s.helper}-mcp-owner.json"), f"{s.helper}: the ownership record remains")?
  let _ = action(s, ["check"])?
  let before = s.config.read_text()?
  let _ = action(s, ["install"])?
  xp.same(s.helper, s.config.read_text()?, before)?
  xp.same(s.helper, action(s, ["plan"])?.out, "")
}

proc disabled_bridge_preserves_foreign_registration(s: Setup) -> Result[Unit, Error] {
  enable(s, false)?
  let given = r"""{"mcpServers": {"pi-subagent-bridge": {"command": "foreign", "args": []}}}"""
  s.config.parent().mkdir(parents: true)?
  s.config.write(given)?
  let _ = action(s, ["install"], success: false)?
  xp.same_json(s.helper, json.decode(s.config.read_text()?)?, json.decode(given)?)?
  xp.expect(!xp.has_entry(dependency_link(s)), f"{s.helper}: the dependency was linked")
}

proc disabled_bridge_fresh_home_does_not_create_configuration(s: Setup) -> Result[Unit, Error] {
  enable(s, false)?
  fp"{s.runtime}/.usr-pi-release.json".remove()?
  let _ = action(s, ["install"])?
  let _ = action(s, ["check"])?
  xp.expect(!xp.has_entry(s.config), f"{s.helper}: a configuration was created")?
  xp.expect(!xp.has_entry(dependency_link(s)), f"{s.helper}: the dependency was linked")
}

proc a_bad_command_line_is_a_usage_error(s: Setup) -> Result[Unit, Error] {
  let label = if s.helper == "claude" { "Claude" } else { "Pi" }
  for words in [[], ["plan", "--bogus"], ["plan", "--core", "extra"]] {
    let ran = action(s, words, success: false)?
    xp.same_int(s.helper, ran.code, 1)?
    xp.has(s.helper, ran.err, f"sync: {label} worker bridge: usage: bridge_worker.xsh {s.helper} {{plan|check|install|remove}} [--core]")?
    xp.same(s.helper, ran.out, "")?
  }
  Ok()
}

proc the_entry_point_names_its_helpers(c: xp.Case) -> Result[Unit, Error] {
  let s = setup(c, "claude")?
  for words in [[], ["opencode", "check"], ["plan"]] {
    let ran = xp.run_script(fp"{xp.source()?}/bridge_worker.xsh", words, s.found, s.root)?
    xp.same_int("exit", ran.code, 2)?
    xp.has("usage", ran.err, "usage: bridge_worker.xsh claude|pi {plan|check|install|remove} [--core]")?
  }
  Ok()
}

proc launched(s: Setup, words: List[Str]) -> Result[xp.Run, Error] {
  let rt = xp.runtime()?
  let found = s.found.set("SYNC_LINKS_XSH", rt.exe).set("SYNC_LINKS_XSH_BUILDLIB", rt.library).set("BRIDGE_ROOT", s.root.display())
  xp.exec(["/bin/sh", fp"{xp.source()?}/run-xsh.sh".display(), "bridge_worker", s.helper] + words, found, xp.repository()?)
}

proc the_launcher_runs_the_worker_on_the_named_checkout(c: xp.Case) -> Result[Unit, Error] {
  let s = setup(c, "pi")?
  let usage = launched(s, ["plan", "--core", "extra"])?
  xp.same_int("usage exit", usage.code, 1)?
  xp.has("usage", usage.err, "sync: Pi worker bridge: usage: bridge_worker.xsh pi {plan|check|install|remove} [--core]")?
  let missing = launched(s, ["check", "--core"])?
  xp.same_int("unregistered exit", missing.code, 1)?
  xp.has("unregistered", missing.err, "MCP registration is missing, unowned, or outdated")?
  let installed = launched(s, ["install", "--core"])?
  xp.same_int("install exit", installed.code, 0)?
  xp.has("install", installed.out, "sync: registered pi-subagent-bridge for Pi")?
  xp.expect(xp.has_file(s.config), "the registration was not written under the named home")?
  let current = launched(s, ["check", "--core"])?
  xp.same_int("check exit", current.code, 0)?
  xp.same("check", current.out, "ok: pi-subagent-bridge MCP and dependency current\n")
}

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name[OWNER.byte_len()..c.name.byte_len()] {
    "test_offline_install_check_remove_and_idempotence" => each_helper(c, offline_install_check_remove_and_idempotence)
    "test_foreign_bridge_dependency_directory_is_preserved" => each_helper(c, foreign_bridge_dependency_directory_is_preserved)
    "test_foreign_registration_is_preserved" => each_helper(c, foreign_registration_is_preserved)
    "test_runtime_unavailable_fails_closed" => each_helper(c, runtime_unavailable_fails_closed)
    "test_legacy_owned_registration_migrates" => each_helper(c, legacy_owned_registration_migrates)
    "test_disabled_bridge_reconciles_owned_entries_without_runtime" => each_helper(c, disabled_bridge_reconciles_owned_entries_without_runtime)
    "test_disabled_bridge_preserves_foreign_registration" => each_helper(c, disabled_bridge_preserves_foreign_registration)
    "test_disabled_bridge_fresh_home_does_not_create_configuration" => each_helper(c, disabled_bridge_fresh_home_does_not_create_configuration)
    "test_a_bad_command_line_is_a_usage_error" => each_helper(c, a_bad_command_line_is_a_usage_error)
    "test_the_entry_point_names_its_helpers" => the_entry_point_names_its_helpers(c)
    "test_the_launcher_runs_the_worker_on_the_named_checkout" => the_launcher_runs_the_worker_on_the_named_checkout(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

const CASES = [
  "test_offline_install_check_remove_and_idempotence", "test_foreign_bridge_dependency_directory_is_preserved", "test_foreign_registration_is_preserved",
  "test_runtime_unavailable_fails_closed", "test_legacy_owned_registration_migrates", "test_disabled_bridge_reconciles_owned_entries_without_runtime",
  "test_disabled_bridge_preserves_foreign_registration", "test_disabled_bridge_fresh_home_does_not_create_configuration", "test_a_bad_command_line_is_a_usage_error",
  "test_the_entry_point_names_its_helpers", "test_the_launcher_runs_the_worker_on_the_named_checkout",
]

exit xp.suite(MODULE, [], [OWNER + name for name in CASES], dispatch, args)
