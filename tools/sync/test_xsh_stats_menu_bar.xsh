##! The stats-menu-bar installer: pinned release asset, LaunchAgent and launchctl, on disposable homes.

use sync_json_text
use sync_ownership
use xsh_prepared as xp
use xsh_tools_kit as kit

const MODULE = "test_xsh_stats_menu_bar"
const CLASS = "XshStatsMenuBarTests"
const TAG = "v0.1.1"
const TRIPLE = "aarch64-apple-darwin"
const ASSET = "stats-menu-bar-0.1.0-aarch64-apple-darwin"
const REPOSITORY = "joshuarli/stats"
const LAUNCHCTL_LOG = "launchctl.log"

type Seen = {report: List[Any], stdout: List[Str], stderr: List[Str], tree: Map[Str], launchctl: List[Str]}

proc bytes_of(text: Str) -> Bytes {
  bytes.from_text(text)
}

proc digest(data: Bytes) -> Str {
  data.sha256().hex()
}

proc home(c: xp.Case, relative: Str) -> Path {
  kit.home_at(c, relative)
}

## The plist sync writes for this home.
proc plist_text(c: xp.Case) -> Str {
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

## A fake launchctl that records every call and reports a loaded agent only after a bootstrap.
proc fake_launchctl(c: xp.Case) -> Result[Unit, Error] {
  kit.script(c, "bin/launchctl", "#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"" + c.root.display() + "/" + LAUNCHCTL_LOG + "\"\ncase \"$1\" in\nprint) [ -f \"" + c.root.display() + "/loaded\" ] && exit 0 || exit 113 ;;\nbootstrap) touch \"" + c.root.display() + "/loaded\" ;;\nbootout) rm -f \"" + c.root.display() + "/loaded\" ;;\n*) ;;\nesac\nexit 0\n")?
  kit.set_env(c, "STATS_MENU_BAR_LAUNCHCTL", fp"{c.root}/bin/launchctl".display())?
  Ok(())
}

## The launcher the fixture uses: /bin/sh with the case bin first on PATH.
proc sync_with(c: xp.Case, args: List[Str], status: Int = 0) -> Result[xp.Run, Error] {
  kit.sync_with(c, args, status)
}

proc run_tool(c: xp.Case, status: Int = 0) -> Result[Seen, Error> {
  let ran = sync_with(c, ["tools", "stats-menu-bar", "--json"], status)?
  let rows = kit.lines_of(ran.out)
  let launchctl = if xp.has_file(fp"{c.root}/{LAUNCHCTL_LOG}") { kit.lines_of(fp"{c.root}/{LAUNCHCTL_LOG}".read_text()?) } else { [] }
  fp"{c.root}/{LAUNCHCTL_LOG}".remove()?
  let report = json.decode(rows[rows.len() - 1])?.require(Map[Any])?.get("tasks")?.require(List[Any])?
  Ok(Seen(report: report, stdout: rows[0..rows.len() - 1], stderr: kit.lines_of(ran.err), tree: xp.tree(home(c, ""), c.root, [".local/share/buildlib/cache"])?, launchctl: launchctl))
}

proc detail(s: Seen) -> Result[Str, Error] {
  Ok(s.report[0].require(Map[Any])?.get("detail")?.require(Str)?)
}

proc state_of(s: Seen) -> Result[Str, Error> {
  Ok(s.report[0].require(Map[Any])?.get("state")?.require(Str)?)
}

## Serve the pinned release: the asset bytes, a SHA256SUMS listing them, and the pin.
proc serve_release(c: xp.Case, body: Bytes, pin_digest: Str? = null, pin_name: Str? = null) -> Result[Unit, Error] {
  let base = f"https://github.com/{REPOSITORY}/releases/download/{TAG}"
  let asset_path = kit.release_file(c, "asset", body)?
  let sums_path = kit.release_file(c, "sums", bytes_of(f"{pin_digest ?? digest(body)}  {pin_name ?? ASSET}\n"))?
  kit.offer(c, kit.one(f"{base}/{ASSET}", kit.from_file(asset_path)))
  kit.offer(c, kit.one(f"{base}/SHA256SUMS", kit.from_file(sums_path)))
  var assets: Map[Any] = {}
  assets = assets.set(TRIPLE, {name: pin_name ?? ASSET, sha256: pin_digest ?? digest(body)})
  var tools: Map[Any] = {}
  tools = tools.set("stats-menu-bar", {repository: REPOSITORY, tag: TAG, assets: assets})
  fp"{c.root}/build.pin.json".write(json.encode({schema: 1, tools: tools})?)
  Ok(())
}

## The executable served as the viewer.
proc viewer(version: Str = "0.1.0") -> Bytes {
  bytes_of("#!/bin/sh\nprintf '%s\\n' 'stats-menu-bar " + version + "'\n")
}

proc installs_repeats_and_upgrades(c: xp.Case) -> Result[Unit, Error> {
  let first = viewer()?
  serve_release(c, first)?
  let installed = run_tool(c)?
  xp.same_json("install state", state_of(installed)?, "applied")?
  xp.has("install message", installed.stderr.join(separator: "\n"), f"✓ Installed {c.root.display()}/home/.local/bin/stats-menu-bar ({TAG})")?
  xp.same_json("bootstrap", installed.launchctl, [f"print gui/{unix.id()?.uid}/xyz.17166969.stats-menu-bar",
                                                  f"bootstrap gui/{unix.id()?.uid} {c.root.display()}/home/Library/LaunchAgents/xyz.17166969.stats-menu-bar.plist",
                                                  f"print gui/{unix.id()?.uid}/xyz.17166969.stats-menu-bar"])?
  let tree = installed.tree
  xp.has("binary", tree.get(".local/bin/stats-menu-bar") ?? "", "file 755 text:#!/bin/sh")?
  xp.same_json("plist", tree.get("Library/LaunchAgents/xyz.17166969.stats-menu-bar.plist")?, "file 644 text:" + plist_text(c).replace(c.root.display(), with: xp.ROOT_TOKEN))?
  xp.same_json("record", tree.get(".local/state/dl/stats-menu-bar")?, "file 644 text:" + digest(first) + "\n")?
  let again = run_tool(c)?
  xp.same_json("repeat state", state_of(again)?, "current")?
  xp.same_json("repeat launchctl", again.launchctl, [f"print gui/{unix.id()?.uid}/xyz.17166969.stats-menu-bar",
                                                    f"print gui/{unix.id()?.uid}/xyz.17166969.stats-menu-bar",
                                                    f"print gui/{unix.id()?.uid}/xyz.17166969.stats-menu-bar"])?
  xp.same_json("repeat tree", again.tree, tree)?
  let second = viewer("0.2.0")?
  serve_release(c, second)?
  let upgraded = run_tool(c)?
  xp.same_json("upgrade state", state_of(upgraded)?, "applied")?
  xp.has("upgrade record", upgraded.tree.get(".local/state/dl/stats-menu-bar") ?? "", digest(second))?
  xp.same_json("upgrade launchctl", upgraded.launchctl, [f"print gui/{unix.id()?.uid}/xyz.17166969.stats-menu-bar",
                                                          f"bootout gui/{unix.id()?.uid}/xyz.17166969.stats-menu-bar",
                                                          f"bootstrap gui/{unix.id()?.uid} {c.root.display()}/home/Library/LaunchAgents/xyz.17166969.stats-menu-bar.plist",
                                                          f"print gui/{unix.id()?.uid}/xyz.17166969.stats-menu-bar"])?
  Ok(())
}

proc refuses_a_digest_mismatch(c: xp.Case) -> Result[Unit, Error> {
  serve_release(c, viewer(), pin_digest: digest(bytes_of("something else")))?
  let failed = run_tool(c, 1)?
  xp.same_json("state", state_of(failed)?, "failed")?
  xp.has("detail", detail(failed)?, "served sha256")?
  xp.expect(!xp.has_file(home(c, ".local/bin/stats-menu-bar")), "a mismatched digest installed a binary")
  Ok(())
}

proc keeps_an_installed_viewer_when_the_pin_is_missing(c: xp.Case) -> Result[Unit, Error> {
  let first = viewer()?
  serve_release(c, first)?
  let _ = run_tool(c)?
  fp"{c.root}/build.pin.json".write("{\"schema\": 1, \"tools\": {}}")?
  let kept = run_tool(c)?
  xp.same_json("state", state_of(kept)?, "current")?
  xp.has("kept", kept.stderr.join(separator: "\n"), "keeping installed stats-menu-bar")?
  xp.expect(xp.has_file(home(c, ".local/bin/stats-menu-bar")), "the installed viewer was removed")
  Ok(())
}

proc refuses_an_unpinned_tool(c: xp.Case) -> Result[Unit, Error> {
  fp"{c.root}/build.pin.json".write("{\"schema\": 1, \"tools\": {}}")?
  let failed = run_tool(c, 1)?
  xp.same_json("state", state_of(failed)?, "failed")?
  xp.has("detail", detail(failed)?, "pins no stats-menu-bar release")?
  Ok(())
}

const CASES = ["XshStatsMenuBarTests.test_installs_repeats_and_upgrades",
               "XshStatsMenuBarTests.test_refuses_a_digest_mismatch",
               "XshStatsMenuBarTests.test_keeps_an_installed_viewer_when_the_pin_is_missing",
               "XshStatsMenuBarTests.test_refuses_an_unpinned_tool"]

proc dispatch(c: xp.Case) -> Result[Unit, Error> {
  kit.setup(c)?
  kit.set_env(c, "SYNC_VERBOSE", "1")?
  fake_launchctl(c)?
  match c.name {
    "XshStatsMenuBarTests.test_installs_repeats_and_upgrades" => installs_repeats_and_upgrades(c)
    "XshStatsMenuBarTests.test_refuses_a_digest_mismatch" => refuses_a_digest_mismatch(c)
    "XshStatsMenuBarTests.test_keeps_an_installed_viewer_when_the_pin_is_missing" => keeps_an_installed_viewer_when_the_pin_is_missing(c)
    "XshStatsMenuBarTests.test_refuses_an_unpinned_tool" => refuses_an_unpinned_tool(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, CASES, [], dispatch, args)
