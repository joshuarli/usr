##! The Claude bridge worker command line (bridge_worker.xsh) on disposable homes, offline: registration, ownership, legacy migration and the disabled bridge.

use xsh_prepared as xp
use xsh_tools_rig as rig

const MODULE = "test_xsh_bridge_worker"
const OWNER = "WorkerTests."
const BRIDGE = "subagent-bridge"
const LEGACY = "pi-subagent-bridge"

type Setup = {root: Path, home: Path, project: Path, config: Path, found: Map[Str]}

proc switches(enabled: Bool) -> Result[Str, Error] {
  let base = json.decode(fp"{xp.repository()?}/harnesses.json".read_text()?)?.require(Map[Any])?
  Ok(json.encode(base.set(BRIDGE, enabled))?)
}

proc stub(root: Path, name: Str, text: Str) -> Result[Unit, Error] {
  fp"{root}/bin/{name}".write(text, 0o755)
}

proc setup(c: xp.Case) -> Result[Setup, Error] {
  let root = fp"{c.root}/claude"
  let home = fp"{root}/home"
  let project = fp"{root}/tools/subagent-bridge"
  fp"{project}/src".mkdir(parents: true)?
  fp"{root}/bin".mkdir(parents: true)?
  home.mkdir(parents: true)?
  fp"{root}/harnesses.json".write(switches(true)?)?
  fp"{project}/src/server.ts".write("export {}\n")?
  stub(root, "opencode", "#!/bin/sh\nif [ \"$1\" = service ]; then echo stopped; exit 0; fi\nexit 1\n")?
  var found = xp.environment(c.root, {PATH: f"{root}/bin:/usr/bin:/bin"}, home: home)?
  let cache = Path(found.get("XSH_PREPARED_CACHE")?)
  if fs.stat(cache)?.mode.bit_and(4095) != 0o700 { rig.change_mode(c, "700", cache, found)? }
  Ok(Setup(root: root, home: home, project: project, config: fp"{home}/.claude.json", found: found))
}

## Runs one worker action and fails unless it succeeded exactly when success says it should.
proc action(s: Setup, words: List[Str], success: Bool = true) -> Result[xp.Run, Error] {
  let ran = xp.run_script(fp"{xp.source()?}/bridge_worker.xsh", ["claude"] + words, s.found, s.root)?
  let succeeded = ran.code == 0
  xp.expect(succeeded == success, f"claude {words.join(separator: " ")}: exit {ran.code}, wanted success {success}: {ran.out}{ran.err}")?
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

proc enable(s: Setup, enabled: Bool) -> Result[Unit, Error] {
  fp"{s.root}/harnesses.json".write(switches(enabled)?)
}

proc offline_install_check_remove_and_idempotence(s: Setup) -> Result[Unit, Error] {
  xp.has("claude", action(s, ["plan"])?.out, "MCP: register subagent-bridge with Claude user scope")?
  let _ = action(s, ["check"], success: false)?
  let _ = action(s, ["install"])?
  xp.expect(BRIDGE in servers(s)?, "the bridge is not registered")?
  let _ = action(s, ["check"])?
  let before = s.config.read_text()?
  let _ = action(s, ["install"])?
  xp.same("config", s.config.read_text()?, before)?
  let _ = action(s, ["remove"])?
  xp.expect(BRIDGE not in servers(s)?, "the bridge is still registered")
}

proc foreign_registration_is_preserved(s: Setup) -> Result[Unit, Error] {
  let given = r"""{"mcpServers": {"subagent-bridge": {"command": "another", "args": ["different"]}}}"""
  s.config.parent().mkdir(parents: true)?
  s.config.write(given)?
  let _ = action(s, ["install"], success: false)?
  xp.same_json("config", json.decode(s.config.read_text()?)?, json.decode(given)?)?
  Ok()
}

proc legacy_owned_registration_migrates(s: Setup) -> Result[Unit, Error] {
  let _ = action(s, ["install"])?
  register_legacy(s, false)?
  let _ = action(s, ["check"], success: false)?
  let _ = action(s, ["install"])?
  xp.expect(LEGACY not in servers(s)?, "the legacy registration remains")
}

proc disabled_bridge_reconciles_owned_entries(s: Setup) -> Result[Unit, Error] {
  let _ = action(s, ["install"])?
  register_legacy(s, true)?
  enable(s, false)?
  xp.has("plan", action(s, ["plan"])?.out, "unregister disabled")?
  let _ = action(s, ["check"], success: false)?
  let _ = action(s, ["install"])?
  xp.same_json("servers", servers(s)?, json.decode(r"""{"unrelated": {"command": "keep", "args": []}}""")?)?
  xp.same("setting", document(s)?.get("unrelatedSetting")?.require(Str)?, "keep")?
  xp.expect(!xp.has_entry(fp"{s.home}/.local/state/sync/claude-mcp-owner.json"), "the ownership record remains")?
  let _ = action(s, ["check"])?
  let before = s.config.read_text()?
  let _ = action(s, ["install"])?
  xp.same("config", s.config.read_text()?, before)?
  xp.same("plan", action(s, ["plan"])?.out, "")
}

proc disabled_bridge_preserves_foreign_registration(s: Setup) -> Result[Unit, Error] {
  enable(s, false)?
  let given = r"""{"mcpServers": {"subagent-bridge": {"command": "foreign", "args": []}}}"""
  s.config.parent().mkdir(parents: true)?
  s.config.write(given)?
  let _ = action(s, ["install"], success: false)?
  xp.same_json("config", json.decode(s.config.read_text()?)?, json.decode(given)?)?
  Ok()
}

proc disabled_bridge_fresh_home_does_not_create_configuration(s: Setup) -> Result[Unit, Error] {
  enable(s, false)?
  let _ = action(s, ["install"])?
  let _ = action(s, ["check"])?
  xp.expect(!xp.has_entry(s.config), "a configuration was created")
}

proc a_bad_command_line_is_a_usage_error(s: Setup) -> Result[Unit, Error] {
  for words in [[], ["plan", "--bogus"], ["plan", "--core", "extra"]] {
    let ran = action(s, words, success: false)?
    xp.same_int("claude", ran.code, 1)?
    xp.has("claude", ran.err, "sync: Claude worker bridge: usage: bridge_worker.xsh claude {plan|check|install|remove}")?
    xp.same("claude", ran.out, "")?
  }
  Ok()
}

proc the_entry_point_names_its_helpers(c: xp.Case) -> Result[Unit, Error] {
  let s = setup(c)?
  for words in [[], ["opencode", "check"], ["plan"], ["pi", "plan"]] {
    let ran = xp.run_script(fp"{xp.source()?}/bridge_worker.xsh", words, s.found, s.root)?
    xp.same_int("exit", ran.code, 2)?
    xp.has("usage", ran.err, "usage: bridge_worker.xsh claude {plan|check|install|remove}")?
  }
  Ok()
}

proc launched(s: Setup, words: List[Str]) -> Result[xp.Run, Error] {
  let rt = xp.runtime()?
  let found = s.found.set("SYNC_LINKS_XSH", rt.exe).set("SYNC_LINKS_XSH_BUILDLIB", rt.library).set("BRIDGE_ROOT", s.root.display())
  xp.exec(["/bin/sh", fp"{xp.source()?}/run-xsh.sh".display(), "bridge_worker", "claude"] + words, found, xp.repository()?)
}

proc the_launcher_runs_the_worker_on_the_named_checkout(c: xp.Case) -> Result[Unit, Error] {
  let s = setup(c)?
  let usage = launched(s, ["plan", "extra"])?
  xp.same_int("usage exit", usage.code, 1)?
  xp.has("usage", usage.err, "sync: Claude worker bridge: usage: bridge_worker.xsh claude {plan|check|install|remove}")?
  let missing = launched(s, ["check"])?
  xp.same_int("unregistered exit", missing.code, 1)?
  xp.has("unregistered", missing.err, "MCP registration is missing, unowned, or outdated")?
  let installed = launched(s, ["install"])?
  xp.same_int("install exit", installed.code, 0)?
  xp.has("install", installed.out, "sync: registered subagent-bridge for Claude Code")?
  xp.expect(xp.has_file(s.config), "the registration was not written under the named home")?
  let current = launched(s, ["check"])?
  xp.same_int("check exit", current.code, 0)?
  xp.same("check", current.out, "ok: subagent-bridge MCP registration current\n")
}

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  let s = setup(c)?
  match c.name[OWNER.byte_len()..c.name.byte_len()] {
    "test_offline_install_check_remove_and_idempotence" => offline_install_check_remove_and_idempotence(s)
    "test_foreign_registration_is_preserved" => foreign_registration_is_preserved(s)
    "test_legacy_owned_registration_migrates" => legacy_owned_registration_migrates(s)
    "test_disabled_bridge_reconciles_owned_entries" => disabled_bridge_reconciles_owned_entries(s)
    "test_disabled_bridge_preserves_foreign_registration" => disabled_bridge_preserves_foreign_registration(s)
    "test_disabled_bridge_fresh_home_does_not_create_configuration" => disabled_bridge_fresh_home_does_not_create_configuration(s)
    "test_a_bad_command_line_is_a_usage_error" => a_bad_command_line_is_a_usage_error(s)
    "test_the_entry_point_names_its_helpers" => the_entry_point_names_its_helpers(c)
    "test_the_launcher_runs_the_worker_on_the_named_checkout" => the_launcher_runs_the_worker_on_the_named_checkout(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

const CASES = [
  "test_offline_install_check_remove_and_idempotence", "test_foreign_registration_is_preserved", "test_legacy_owned_registration_migrates",
  "test_disabled_bridge_reconciles_owned_entries", "test_disabled_bridge_preserves_foreign_registration",
  "test_disabled_bridge_fresh_home_does_not_create_configuration", "test_a_bad_command_line_is_a_usage_error",
  "test_the_entry_point_names_its_helpers", "test_the_launcher_runs_the_worker_on_the_named_checkout",
]

exit xp.suite(MODULE, [], [OWNER + name for name in CASES], dispatch, args)
