##! The Stats collector and menu-bar installers: pinned release assets, LaunchAgents and launchctl, on disposable homes.

use sync_json_text
use sync_ownership
use xsh_prepared as xp
use xsh_tools_kit as kit

const MODULE = "test_xsh_stats"
const CLASS = "XshStatsTests"
const TAG = "v0.1.1"
const TRIPLE = "aarch64-apple-darwin"
const REPOSITORY = "joshuarli/stats"

type Tool = {name: Str, label: Str, env: Str, asset: Str}
type Seen = {report: List[Any], stdout: List[Str], stderr: List[Str], tree: Map[Str], launchctl: List[Str]}

proc tools() -> List[Tool] {
  [Tool(name: "stats", label: "xyz.17166969.stats", env: "STATS_AGENT_LAUNCHCTL", asset: "stats-0.1.0-aarch64-apple-darwin"),
   Tool(name: "stats-menu-bar", label: "xyz.17166969.stats-menu-bar", env: "STATS_MENU_BAR_LAUNCHCTL", asset: "stats-menu-bar-0.1.0-aarch64-apple-darwin")]
}

proc bytes_of(text: Str) -> Bytes {
  bytes.from_text(text)
}

proc digest(data: Bytes) -> Str {
  data.sha256().hex()
}

proc home(c: xp.Case, relative: Str) -> Path {
  kit.home_at(c, relative)
}

proc plist_path(c: xp.Case, tool: Tool) -> Str {
  f"{c.root.display()}/home/Library/LaunchAgents/{tool.label}.plist"
}

proc launchctl_log(c: xp.Case, tool: Tool) -> Path {
  fp"{c.root}/launchctl-{tool.name}.log"
}

proc plist_text(c: xp.Case, tool: Tool) -> Str {
  if tool.name == "stats-menu-bar" {
    return r"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>xyz.17166969.stats-menu-bar</string>
  <key>ProgramArguments</key>
  <array>
    <string>HOME/.local/bin/stats-menu-bar</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>
  <key>ThrottleInterval</key>
  <integer>30</integer>
  <key>LimitLoadToSessionType</key>
  <string>Aqua</string>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>StandardErrorPath</key>
  <string>HOME/Library/Logs/stats-menu-bar.log</string>
</dict>
</plist>
""" |> replace("HOME", with: c.root.display() + "/home")
  }
  r"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>xyz.17166969.stats</string>
  <key>ProgramArguments</key>
  <array>
    <string>HOME/.local/bin/stats</string>
    <string>--config</string>
    <string>HOME/.config/stats/agent.json</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>30</integer>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>StandardErrorPath</key>
  <string>HOME/Library/Logs/stats.log</string>
</dict>
</plist>
""" |> replace("HOME", with: c.root.display() + "/home")
}

proc fake_launchctl(c: xp.Case, tool: Tool) -> Result[Unit, Error] {
  let log = f"{c.root.display()}/launchctl-{tool.name}.log"
  let loaded = f"{c.root.display()}/loaded-{tool.name}"
  let unloading = f"{c.root.display()}/unloading-{tool.name}"
  kit.script(c, f"bin/launchctl-{tool.name}", "#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"" + log + "\"\ncase \"$1\" in\nprint) [ -f \"" + loaded + "\" ] && exit 0; [ -f \"" + unloading + "\" ] && { rm -f \"" + unloading + "\"; exit 0; }; exit 113 ;;\nbootstrap) { [ -f \"" + loaded + "\" ] || [ -f \"" + unloading + "\" ]; } && exit 5; touch \"" + loaded + "\" ;;\nbootout) mv \"" + loaded + "\" \"" + unloading + "\" 2>/dev/null || true ;;\n*) ;;\nesac\nexit 0\n")?
  kit.set_env(c, tool.env, fp"{c.root}/bin/launchctl-{tool.name}".display())?
  Ok(())
}

proc sync_with(c: xp.Case, args: List[Str], status: Int = 0) -> Result[xp.Run, Error] {
  kit.sync_with(c, args, status)
}

proc run_tool(c: xp.Case, tool: Tool, status: Int = 0) -> Result[Seen, Error] {
  let ran = sync_with(c, ["tools", tool.name, "--json"], status)?
  let rows = kit.lines_of(ran.out)
  let log = launchctl_log(c, tool)
  let launchctl = if xp.has_file(log) { kit.lines_of(log.read_text()?) } else { [] }
  log.remove()?
  let report = json.decode(rows[rows.len() - 1])?.require(Map[Any])?.get("tasks")?.require(List[Any])?
  Ok(Seen(report: report, stdout: rows[0..rows.len() - 1], stderr: kit.lines_of(ran.err), tree: xp.tree(home(c, ""), c.root, [".local/share/buildlib/cache"])?, launchctl: launchctl))
}

proc detail(s: Seen) -> Result[Str, Error] {
  Ok(s.report[0].require(Map[Any])?.get("detail")?.require(Str)?)
}

proc state_of(s: Seen) -> Result[Str, Error] {
  Ok(s.report[0].require(Map[Any])?.get("state")?.require(Str)?)
}

proc serve_release(c: xp.Case, tool: Tool, body: Bytes, pin_digest: Str? = null, pin_name: Str? = null) -> Result[Unit, Error] {
  let base = f"https://github.com/{REPOSITORY}/releases/download/{TAG}"
  let name = pin_name ?? tool.asset
  let asset_path = kit.release_file(c, f"asset-{tool.name}", body)?
  let sums_path = kit.release_file(c, f"sums-{tool.name}", bytes_of(f"{pin_digest ?? digest(body)}  {name}\n"))?
  kit.offer(c, kit.one(f"{base}/{name}", kit.from_file(asset_path)))
  kit.offer(c, kit.one(f"{base}/SHA256SUMS", kit.from_file(sums_path)))
  var assets: Map[Any] = {}
  assets = assets.set(TRIPLE, {name: name, sha256: pin_digest ?? digest(body)})
  var entries: Map[Any] = {}
  entries = entries.set(tool.name, {repository: REPOSITORY, tag: TAG, assets: assets})
  fp"{c.root}/build.pin.json".write(json.encode({schema: 1, tools: entries})?)
  Ok(())
}

proc viewer(tool: Tool, version: Str = "0.1.0") -> Bytes {
  bytes_of("#!/bin/sh\nprintf '%s\\n' '" + tool.name + " " + version + "'\n")
}

proc installs_repeats_and_upgrades(c: xp.Case) -> Result[Unit, Error] {
  let config_text = "{\"endpoint\":\"https://stats.example\",\"hostId\":\"h_test\",\"tokenFile\":\"token\"}\n"
  let config = home(c, ".config/stats/agent.json")
  let token = home(c, ".config/stats/token")
  config.parent().mkdir(parents: true)?
  config.write(config_text, mode: 0o600)?
  token.write("secret-token\n", mode: 0o600)?
  for tool in tools() {
    let first = viewer(tool)?
    serve_release(c, tool, first)?
    let installed = run_tool(c, tool)?
    xp.same_json(f"{tool.name} install state", state_of(installed)?, "applied")?
    xp.has(f"{tool.name} install message", installed.stderr.join(separator: "\n"), f"✓ Installed {c.root.display()}/home/.local/bin/{tool.name} ({TAG})")?
    xp.same_json(f"{tool.name} bootstrap", installed.launchctl, [f"print gui/{unix.id()?.uid}/{tool.label}",
                                                                 f"bootstrap gui/{unix.id()?.uid} {plist_path(c, tool)}",
                                                                 f"print gui/{unix.id()?.uid}/{tool.label}"])?
    let tree = installed.tree
    xp.has(f"{tool.name} binary", tree.get(f".local/bin/{tool.name}") ?? "", "file 755 text:#!/bin/sh")?
    xp.same_json(f"{tool.name} plist", tree.get(f"Library/LaunchAgents/{tool.label}.plist")?, "file 644 text:" + plist_text(c, tool).replace(c.root.display(), with: xp.ROOT_TOKEN))?
    xp.same_json(f"{tool.name} record", tree.get(f".local/state/dl/{tool.name}")?, "file 644 text:" + digest(first) + "\n")?
    xp.same_json(f"{tool.name} keeps agent config", config.read_text()?, config_text)?
    xp.same_json(f"{tool.name} keeps token", token.read_text()?, "secret-token\n")?
    let again = run_tool(c, tool)?
    xp.same_json(f"{tool.name} repeat state", state_of(again)?, "current")?
    xp.same_json(f"{tool.name} repeat launchctl", again.launchctl, [f"print gui/{unix.id()?.uid}/{tool.label}",
                                                                     f"print gui/{unix.id()?.uid}/{tool.label}",
                                                                     f"print gui/{unix.id()?.uid}/{tool.label}"])?
    xp.same_json(f"{tool.name} repeat tree", again.tree, tree)?
    let second = viewer(tool, "0.2.0")?
    serve_release(c, tool, second)?
    let upgraded = run_tool(c, tool)?
    xp.same_json(f"{tool.name} upgrade state", state_of(upgraded)?, "applied")?
    xp.has(f"{tool.name} upgrade record", upgraded.tree.get(f".local/state/dl/{tool.name}") ?? "", digest(second))?
    xp.same_json(f"{tool.name} upgrade launchctl", upgraded.launchctl, [f"print gui/{unix.id()?.uid}/{tool.label}",
                                                                         f"bootout gui/{unix.id()?.uid}/{tool.label}",
                                                                         f"print gui/{unix.id()?.uid}/{tool.label}",
                                                                         f"print gui/{unix.id()?.uid}/{tool.label}",
                                                                         f"bootstrap gui/{unix.id()?.uid} {plist_path(c, tool)}",
                                                                         f"print gui/{unix.id()?.uid}/{tool.label}"])?
    xp.same_json(f"{tool.name} upgrade keeps agent config", config.read_text()?, config_text)?
    xp.same_json(f"{tool.name} upgrade keeps token", token.read_text()?, "secret-token\n")?
  }
  Ok(())
}

proc refuses_a_digest_mismatch(c: xp.Case) -> Result[Unit, Error] {
  for tool in tools() {
    serve_release(c, tool, viewer(tool), pin_digest: digest(bytes_of("something else")))?
    let failed = run_tool(c, tool, 1)?
    xp.same_json(f"{tool.name} state", state_of(failed)?, "failed")?
    xp.has(f"{tool.name} detail", detail(failed)?, "served sha256")?
    xp.expect(!xp.has_file(home(c, f".local/bin/{tool.name}")), f"a mismatched digest installed {tool.name}")
  }
  Ok(())
}

proc keeps_an_installed_tool_when_the_pin_is_missing(c: xp.Case) -> Result[Unit, Error] {
  for tool in tools() {
    serve_release(c, tool, viewer(tool))?
    let _ = run_tool(c, tool)?
    fp"{c.root}/build.pin.json".write("{\"schema\": 1, \"tools\": {}}")?
    let kept = run_tool(c, tool)?
    xp.same_json(f"{tool.name} state", state_of(kept)?, "current")?
    xp.has(f"{tool.name} kept", kept.stderr.join(separator: "\n"), f"keeping installed {tool.name}")?
    xp.expect(xp.has_file(home(c, f".local/bin/{tool.name}")), f"the installed {tool.name} was removed")
  }
  Ok(())
}

proc refuses_an_unpinned_tool(c: xp.Case) -> Result[Unit, Error] {
  for tool in tools() {
    fp"{c.root}/build.pin.json".write("{\"schema\": 1, \"tools\": {}}")?
    let failed = run_tool(c, tool, 1)?
    xp.same_json(f"{tool.name} state", state_of(failed)?, "failed")?
    xp.has(f"{tool.name} detail", detail(failed)?, f"pins no {tool.name} release")?
  }
  Ok(())
}

const CASES = ["XshStatsTests.test_installs_repeats_and_upgrades",
               "XshStatsTests.test_refuses_a_digest_mismatch",
               "XshStatsTests.test_keeps_an_installed_tool_when_the_pin_is_missing",
               "XshStatsTests.test_refuses_an_unpinned_tool"]

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  kit.setup(c)?
  kit.set_env(c, "SYNC_VERBOSE", "1")?
  for tool in tools() { fake_launchctl(c, tool)? }
  match c.name {
    "XshStatsTests.test_installs_repeats_and_upgrades" => installs_repeats_and_upgrades(c)
    "XshStatsTests.test_refuses_a_digest_mismatch" => refuses_a_digest_mismatch(c)
    "XshStatsTests.test_keeps_an_installed_tool_when_the_pin_is_missing" => keeps_an_installed_tool_when_the_pin_is_missing(c)
    "XshStatsTests.test_refuses_an_unpinned_tool" => refuses_an_unpinned_tool(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, CASES, [], dispatch, args)
