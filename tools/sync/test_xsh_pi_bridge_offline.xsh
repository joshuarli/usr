##! Prove sh sync bridge is npm-free from a fresh user HOME; the XSH form of tools/pi/test_sync_bridge_offline.py.
##!
##! CI-only: installs an ignored bridge node_modules symlink in this checkout. Use a disposable checkout to avoid disturbing an existing developer setup.

use harnesses
use sync_locked
use sync_pi
use xsh_prepared as xp
use xsh_tools_kit as kit

const MODULE = "test_xsh_pi_bridge_offline"
const REPORT = "SKIPPED test_sync_bridge_offline"
const PI_VERSION = "1.10.0"
const CASES = ["test_rejects_other_node_releases", "test_existing_installation_is_named_as_the_reason", "test_a_skipped_journey_prints_why_to_stderr",
               "test_fresh_home_and_second_sync_do_not_invoke_npm"]
const FAKE_NPM = r"""#!/bin/sh
if [ "$1" = --version ]; then printf "11.20.0\n"; exit 0; fi
printf "%s\n" "$*" >> "$NPM_FORBIDDEN_LOG"
exit 97
"""
const FAKE_NPX = "#!/bin/sh\nexit 97\n"
const FAKE_OPENCODE = r"""#!/bin/sh
if [ "$1/$2" = service/status ]; then printf "stopped\n"; exit 0; fi
exit 98
"""

proc read_node_pin() -> Result[Str, Error] {
  let source = fp"{xp.source()?}/sync_node.xsh"
  for line in source.read_text()?.lines() {
    let head = "const NODEJS_VERSION = \""
    if line.starts_with(head) and line.ends_with("\"") and line.count_chars() > head.count_chars() + 1 {
      return Ok(line[head.count_chars()..line.count_chars() - 1])
    }
  }
  xp.fail(f"missing Node.js pin in {source}")?
  Ok("")
}

proc node_release_matches(version: Str) -> Result[Bool, Error] {
  Ok(version == read_node_pin()?)
}

proc skip_reason(node: Path?, version: Str, link: Path) -> Result[Str?, Error] {
  if node == null { return Ok("Node.js unavailable") }
  if !node_release_matches(version)? { return Ok(f"Requires Node.js {read_node_pin()?}; found {version}") }
  if xp.has_entry(link) {
    return Ok(f"Refusing to change the existing developer bridge installation {link}; run this test in a disposable checkout to exercise the no-npm journey")
  }
  Ok(null)
}

proc node_path() -> Path? {
  match process.which("node") {
    Ok(found) => found
    Err(_) => null
  }
}

proc node_version(node: Path?) -> Result[Str, Error] {
  guard let found = node else { return Ok("") }
  let ran = xp.exec([found.display(), "-p", "process.versions.node"], {}, xp.repository()?)?
  xp.expect(ran.code == 0, f"node -p failed: {ran.err}")?
  Ok(ran.out.trim())
}

proc bridge_link() -> Result[Path, Error] {
  Ok(fp"{xp.repository()?}/tools/pi-subagent-bridge/node_modules")
}

proc fields_of(value: Any) -> Result[Map[Any], Error] {
  Ok(value.require(Map[Any])?)
}

proc member(value: Any, name: Str) -> Result[Any, Error] {
  let fields = fields_of(value)?
  xp.expect(name in fields, f"missing {name}")?
  Ok(fields.get(name)?)
}

proc servers_of(document: Any, key: Str) -> Result[Map[Any], Error] {
  let fields = fields_of(document)?
  if key not in fields { return Ok({}) }
  fields_of(fields.get(key)?)
}

proc node_target() -> Result[Str, Error] {
  let host = system.uname()?
  let name = host.sysname.lower()
  let machine = host.machine.lower()
  let arch = if machine in ["aarch64", "arm64"] { "arm64" } else { "x64" }
  return Ok("darwin-" + arch) when name == "darwin"
  let probe = process.which("getconf")
  var glibc = false
  if let Ok(found) = probe {
    let ran = xp.exec([found.display(), "GNU_LIBC_VERSION"], {}, xp.repository()?)?
    glibc = ran.code == 0
  }
  Ok("linux-" + arch + (if glibc { "" } else { "-musl" }))
}

proc seed(cache: Path) -> Result[Path, Error] {
  let root = xp.repository()?
  let pin = sync_pi.load_pin(fp"{root}/tools/pi/runtime.pin.json")?
  let key = sync_pi.host_key() ?? ""
  xp.expect(key != "", "no Pi release target for this host")?
  let cached = sync_pi.acquire(pin, key, fp"{root}/.work/cache/pi-releases")?
  cache.mkdir(parents: true)?
  let seeded = fp"{cache}/{cached.basename()}"
  if !xp.has_entry(seeded) {
    match cached.hardlink(at: seeded) {
      Ok(_) => {}
      Err(_) => { cached.copy(to: seeded)? }
    }
  }
  Ok(seeded)
}

proc journey(node: Path?, link: Path) -> Result[Unit, Error] {
  let version = node_version(node)?
  if let reason = skip_reason(node, version, link)? {
    eprint f"{REPORT}: {reason}"
    return Ok()
  }
  guard let found_node = node else { return xp.fail("Node.js unavailable") }
  let root = xp.repository()?
  let scratch_root = fp"{root}/.work/tmp"
  scratch_root.mkdir(parents: true)?
  let scratch = fs.tempdir_in(scratch_root)?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?.resolve()?
  let home = fp"{base}/home"
  let bindir = fp"{home}/.local/bin"
  bindir.mkdir(parents: true)?
  let release = fp"{home}/.local/share/nodejs/{version}-npm11.20.0-{node_target()?}"
  let nodebin = fp"{release}/bin"
  nodebin.mkdir(parents: true)?
  sync_locked.link_symlink(fp"{nodebin}/node", found_node.display())?
  let marker = fp"{base}/forbidden-npm-invocations"
  kit.put(fp"{nodebin}/npm", FAKE_NPM, 0o755)?
  kit.put(fp"{nodebin}/npx", FAKE_NPX, 0o755)?
  kit.put(fp"{bindir}/opencode", FAKE_OPENCODE, 0o755)?
  let current = fp"{home}/.local/share/nodejs/current"
  sync_locked.link_symlink(current, release.display())?
  for tool in ["node", "npm", "npx"] { sync_locked.link_symlink(fp"{bindir}/{tool}", fp"{current}/bin/{tool}".display())? }
  let config = fp"{home}/.offline-opencode/opencode/opencode.json"
  var owned: Map[Any] = {}
  owned = owned.set("type", "local").set("command", ["node", "--experimental-strip-types", fp"{root}/tools/pi-subagent-bridge/src/server.ts".display()])
  var other: Map[Any] = {}
  other = other.set("type", "local").set("command", ["node", "other.js"])
  var listed: Map[Any] = {}
  listed = listed.set("pi-subagent-bridge", owned).set("unrelated", other)
  var mcp: Map[Any] = {}
  mcp = mcp.set("servers", listed)
  var document: Map[Any] = {}
  document = document.set("mcp", mcp)
  config.parent().mkdir(parents: true)?
  config.write(json.encode(document)? + "\n")?
  let known = xp.runtime()?
  let found_env = xp.environment(base, {TARGET: home.display(), XDG_CONFIG_HOME: fp"{home}/.offline-opencode".display(), SYNC_FD_XSH: known.exe,
    SYNC_FD_XSH_ENTRY: f"{known.library}/install.xsh", NPM_FORBIDDEN_LOG: marker.display(), npm_config_registry: "http://127.0.0.1:9", PI_OFFLINE: "1"},
    home: home, search: [bindir])?
  let _ = seed(fp"{home}/.cache/usr/pi-releases")?
  let auth = fp"{home}/.pi/agent/auth.json"
  auth.parent().mkdir(parents: true)?
  var credential: Map[Any] = {}
  credential = credential.set("type", "api_key").set("key", "fixture only")
  var accounts: Map[Any] = {}
  accounts = accounts.set("unrelated-provider", credential)
  auth.write(json.encode(accounts)? + "\n")?
  let runtime = fp"{home}/.local/share/pi-runtime/current"
  let receipt = fp"{runtime}/.usr-pi-release.json"
  let pin = json.read(fp"{root}/tools/pi/runtime.pin.json")?
  let linked = bridge_link()?
  let expected = fp"{home}/.local/share/pi-runtime/current/node_modules".display()
  defer {
    if (linked.is_symlink() ?? false) and (linked.readlink() ?? p"/").display() == expected { let _ = linked.remove() }
  }
  for attempt in [1, 2] {
    let ran = xp.exec(["/bin/sh", fp"{root}/sync".display(), "bridge"], found_env, root, limit: 180s)?
    xp.expect(ran.code == 0, f"attempt {attempt}: {ran.out}\n{ran.err}")?
    xp.same_json("the unrelated credential", member(json.read(auth)?, "unrelated-provider")?, credential)?
    xp.same_json("the receipt pin", member(json.read(receipt)?, "pin")?, pin)?
    xp.expect(!xp.has_entry(marker), "A Pi setup action invoked npm: " + (if xp.has_entry(marker) { marker.read_text()? } else { "" }))?
  }
  let pi = fp"{bindir}/pi"
  xp.expect(pi.is_symlink() ?? false, "pi is not a symlink")?
  xp.expect(fs.stat(pi, follow_symlinks: true)?.mode.bit_and(0o111) != 0, "pi is not executable")?
  xp.same("the pi link", pi.readlink()?.display(), fp"{runtime}/bin/pi".display())?
  let wrapper = pi.resolve()?.read_text()?
  xp.has("the wrapper", wrapper, "PI_OFFLINE=1")?
  xp.has("the wrapper", wrapper, "pi-subagents/index.js")?
  xp.lacks("the wrapper", wrapper, "agent-intercom")?
  let bridged = harnesses.bridge_enabled(harnesses.read_switches(root)?)
  if bridged {
    xp.same("the bridge link", linked.readlink()?.display(), expected)?
  } else {
    xp.expect(!xp.has_entry(linked), "the bridge link exists with the bridge disabled")?
  }
  xp.expect(xp.has_file(fp"{home}/.pi/agent/mcp.json"), "no Pi MCP config")?
  xp.expect(xp.has_file(fp"{home}/.claude.json"), "no Claude config")?
  let opencode = servers_of(member(json.read(config)?, "mcp")?, "servers")?
  xp.expect("pi-subagent-bridge" not in opencode, "OpenCode still registers the bridge")?
  xp.expect("usr-opencode-worker" not in opencode, "OpenCode registers the worker")?
  xp.same_json("the unrelated OpenCode server", member(opencode, "unrelated")?, other)?
  let claude = json.read(fp"{home}/.claude.json")?
  var claude_mail: Map[Any] = {}
  claude_mail = claude_mail.set("type", "stdio").set("command", "agent-mail").set("args", ["mcp"])
  xp.same_json("the Claude mail server", member(servers_of(claude, "mcpServers")?, "agent-mail")?, claude_mail)?
  let pi_mail = json.read(fp"{home}/.pi/agent/mcp.json")?
  var direct: Map[Any] = {}
  direct = direct.set("command", "agent-mail").set("args", ["mcp"]).set("exposure", "direct")
  xp.same_json("the Pi mail server", member(servers_of(pi_mail, "mcpServers")?, "agent-mail")?, direct)?
  for each in [claude, pi_mail] {
    xp.expect("pi-subagent-bridge" in servers_of(each, "mcpServers")? == bridged, "the bridge registration does not follow its switch")?
  }
  xp.expect(!xp.has_entry(fp"{home}/.pi/agent/intercom"), "retired Pi intercom state exists")?
  xp.expect(!xp.has_entry(fp"{home}/.local/share/agent-intercom"), "retired intercom data exists")?
  for retired in ["claude-intercom-mcp", "codex-intercom-mcp"] {
    xp.expect(!xp.has_entry(fp"{bindir}/{retired}"), f"{retired} exists")?
  }
  let codex = fp"{home}/.codex/config.toml".read_text()?
  xp.has("the Codex config", codex, "[mcp_servers.agent-mail]")?
  xp.lacks("the Codex config", codex, "codex-intercom")?
  let opencode_linked = fs_json(fp"{home}/.config/opencode/opencode.json")?
  var local_mail: Map[Any] = {}
  local_mail = local_mail.set("type", "local").set("command", ["agent-mail", "mcp"])
  xp.same_json("the linked OpenCode mail server", member(servers_of(member(opencode_linked, "mcp")?, "servers")?, "agent-mail")?, local_mail)?
  xp.expect(!xp.has_entry(fp"{home}/.config/opencode/plugins"), "OpenCode plugins exist")?
  let version_run = xp.exec([pi.display(), "--version"], found_env, base, limit: 30s)?
  xp.expect(version_run.code == 0, version_run.out + version_run.err)?
  xp.has("the Pi version", version_run.out, PI_VERSION)?
  for subcommand in ["update", "install"] {
    let refused = xp.exec([pi.display(), subcommand, "npm:bad@latest"], found_env, base, limit: 15s)?
    xp.same_int(f"pi {subcommand} status", refused.code, 64)?
    xp.has(f"pi {subcommand}", refused.err, "/pi-update")?
  }
  xp.expect(!xp.has_entry(marker), "npm was invoked")
}

proc fs_json(location: Path) -> Result[Any, Error] {
  Ok(json.read(location)?)
}

proc rejects_other_node_releases() -> Result[Unit, Error] {
  xp.expect(node_release_matches(read_node_pin()?)?, "the pinned release does not match itself")?
  xp.expect(!node_release_matches("26.12.0")?, "26.12.0 matches the Node.js pin")?
  xp.expect(!node_release_matches("27.0.0")?, "27.0.0 matches the Node.js pin")
}

proc existing_installation_reason() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  let place = scratch.host_path()?.resolve()?
  let reason = skip_reason(Path("/bin/node"), read_node_pin()?, place)?
  guard let found = reason else { return xp.fail("an existing installation was not a reason to skip") }
  xp.has("the reason", found, "existing developer bridge installation")?
  xp.has("the reason", found, place.display())
}

proc skipped_journey_prints_why() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  let place = scratch.host_path()?.resolve()?
  let node = node_path()
  let version = node_version(node)?
  let reason = skip_reason(node, version, place)?
  guard let why = reason else { return xp.fail("the scratch directory was not a reason to skip") }
  let probe = fp"{xp.source()?}/{MODULE}.xsh"
  let ran = xp.run_script(probe, ["skip-probe", place.display(), (node ?? p"").display()], xp.environment(place, unchecked: ["HOME"])?, xp.repository()?)?
  xp.same_int("the skipped journey's status", ran.code, 0)?
  xp.same("the skipped journey's stderr", ran.err, f"{REPORT}: {why}\n")
}

proc dispatch(name: Str) -> Result[Unit, Error] {
  match name {
    "test_rejects_other_node_releases" => rejects_other_node_releases()
    "test_existing_installation_is_named_as_the_reason" => existing_installation_reason()
    "test_a_skipped_journey_prints_why_to_stderr" => skipped_journey_prints_why()
    "test_fresh_home_and_second_sync_do_not_invoke_npm" => journey(node_path(), bridge_link()?)
    else => xp.fail(f"unknown case: {name}")
  }
}

proc suite(selected: List[Str]) -> Int {
  var failures = 0
  var ran = 0
  for wanted in selected {
    if wanted not in CASES {
      eprint f"FAIL {wanted}: no such case in {MODULE}"
      failures += 1
    }
  }
  for name in CASES {
    continue when selected.len() > 0 and name not in selected
    ran += 1
    if !xp.report(name, dispatch(name)) { failures += 1 }
  }
  let cache = xp.prepared_cache() ?? ""
  if cache != "" { let _ = run.capture --text rm -rf $cache }
  return 1 when failures > 0
  print f"{ran} cases passed"
  0
}

proc probe(words: List[Str]) -> Int {
  let node = if words[2] == "" { null } else { Path(words[2]) }
  let _ = journey(node, Path(words[1])) ?? { |failure|
    eprint $failure.message
  }
  0
}

if args.len() == 3 and args[0] == "skip-probe" {
  exit probe(args)
}
exit suite(args)
