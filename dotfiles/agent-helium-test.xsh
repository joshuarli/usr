use xsh_test

type World = {root: Path, bin: Path, app: Path}

let source = p".".resolve()?
let launchers = fp"{source}/dotfiles/darwin/.local/bin"

const LAUNCHED = """
printf 'arg:%s\n' "$@"
printf 'ran:%s\n' "$0" >&2
"""
# Linux runs these cases too, and its cp has no -c.
const FAKE_CP = """
[ "$1" = -cR ] || exit 2
shift
exec /bin/cp -R "$@"
"""
const FAKE_LSOF = """
case "$*" in *"-iTCP:$HELD "*) echo 4242;; *) exit 1;; esac
"""
const FAKE_PS = """
echo "$OWNER"
"""
const FAKE_PGREP = """
[ "$NO_PROFILE_PROCESS" = 1 ] || echo 4242
exit "$NO_PROFILE_PROCESS"
"""

proc fake(location: Path, body: Str) -> Result[Unit, Error] {
  xsh_test.write_exec(location, "#!/bin/sh\n" + body + "\n")
}

proc xsh_cache() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

pure copy(world: World) -> Path { fp"{world.root}/Library/Application Support/net.imput.helium-agent-app/Helium.app" }

pure profile(world: World) -> Str { f"{world.root}/Library/Application Support/net.imput.helium-agent" }

proc launch(world: World, args: List[Str], tool: Str = "agent-helium", port: Str = "", held: Str = "none", owner: Str = "", profile_running: Bool = false) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([f"{launchers}/{tool}", @args], source, overlay: {
    HOME: world.root.display(), HELIUM_APP: world.app.display(), PATH: f"{world.bin}:/usr/bin:/bin", SYNC_XSH_CACHE: xsh_cache(), AGENT_HELIUM_PORT: port,
    HELD: held, OWNER: owner, NO_PROFILE_PROCESS: if profile_running { "0" } else { "1" },
  })
}

proc helium_opens_the_everyday_browser_without_a_port(world: World) -> Result[Unit, Error] {
  let result = launch(world, ["https://example.com"], tool: "helium", held: "9222", owner: "other", profile_running: true)?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.same("arguments", result.out, "arg:https://example.com\n")
}

proc agent_helium_is_headless_on_its_own_profile(world: World) -> Result[Unit, Error] {
  let result = launch(world, ["https://example.com"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.same("arguments", result.out, f"arg:--remote-debugging-port=9222\narg:--headless=new\narg:--user-data-dir={profile(world)}\narg:--no-first-run\narg:--no-default-browser-check\narg:https://example.com\n")?
  xsh_test.has("program", result.err, f"ran:{copy(world)}/Contents/MacOS/Helium\n")
}

proc the_copy_follows_the_installed_app(world: World) -> Result[Unit, Error] {
  let kept = copy(world) / "kept"
  xsh_test.same_int("first launch", launch(world, [])?.code, 0)?
  kept.write("")?
  xsh_test.same_int("same version", launch(world, [])?.code, 0)?
  xsh_test.same("copy reused", f"{kept.exists()?}", "true")?
  fp"{world.app}/Contents/Info.plist".write("version 2")?
  xsh_test.same_int("new version", launch(world, [])?.code, 0)?
  xsh_test.same("copy replaced", f"{kept.exists()?}", "false")?
  xsh_test.same("version", fp"{copy(world)}/Contents/Info.plist".read_text()?, "version 2")
}

proc help_and_bad_settings_start_nothing(world: World) -> Result[Unit, Error] {
  let help = launch(world, ["--help"])?
  xsh_test.same_int(help.err, help.code, 0)?
  xsh_test.has("help", help.out, "Usage: agent-helium")?
  for port in ["0", "65536", "http"] {
    let refused = launch(world, [], port: port)?
    xsh_test.same_int(refused.err, refused.code, 2)?
    xsh_test.has("stderr", refused.err, f"not {port}")?
  }
  fp"{world.app}/Contents/MacOS/Helium".remove()?
  let missing = launch(world, [])?
  xsh_test.same_int(missing.err, missing.code, 127)?
  xsh_test.same("no copy", f"{copy(world).exists()?}", "false")
}

proc a_port_held_by_another_browser_is_refused(world: World) -> Result[Unit, Error] {
  let everyday = f"{world.app}/Contents/MacOS/Helium --remote-debugging-port=9222"
  let refused = launch(world, [], held: "9222", owner: everyday)?
  xsh_test.same_int(refused.err, refused.code, 1)?
  xsh_test.same("stdout", refused.out, "")?
  xsh_test.has("stderr", refused.err, "port 9222 belongs to PID 4242")?
  let moved = launch(world, [], port: "9333", held: "9222", owner: everyday)?
  xsh_test.same_int(moved.err, moved.code, 0)?
  xsh_test.has("arguments", moved.out, "arg:--remote-debugging-port=9333\n")
}

proc open_is_headed_on_the_agent_profile(world: World) -> Result[Unit, Error] {
  let result = launch(world, ["open"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.same("arguments", result.out, f"arg:--remote-debugging-port=9222\narg:--user-data-dir={profile(world)}\narg:--no-first-run\narg:--no-default-browser-check\narg:https://x.com\n")?
  xsh_test.has("program", result.err, f"ran:{copy(world)}/Contents/MacOS/Helium\n")?
}

proc open_passes_through_a_url(world: World) -> Result[Unit, Error] {
  let result = launch(world, ["open", "https://example.com"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.same("arguments", result.out, f"arg:--remote-debugging-port=9222\narg:--user-data-dir={profile(world)}\narg:--no-first-run\narg:--no-default-browser-check\narg:https://example.com\n")?
}

proc open_is_refused_while_the_headless_browser_holds_the_port(world: World) -> Result[Unit, Error] {
  let owner = f"{world.app}/Contents/MacOS/Helium --remote-debugging-port=9222 --headless=new --user-data-dir={profile(world)} --no-first-run"
  let result = launch(world, ["open"], held: "9222", owner: owner, profile_running: true)?
  xsh_test.same_int(result.err, result.code, 1)?
  xsh_test.same("stdout", result.out, "")?
  xsh_test.has("stderr", result.err, "already running on 127.0.0.1:9222 (PID 4242)")?
}

proc a_running_agent_browser_is_left_alone(world: World) -> Result[Unit, Error] {
  let owner = f"{world.app}/Contents/MacOS/Helium --remote-debugging-port=9222 --headless=new --user-data-dir={profile(world)} --no-first-run"
  let result = launch(world, [], held: "9222", owner: owner, profile_running: true)?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.same("stdout", result.out, "")?
  xsh_test.has("stderr", result.err, "already running on 127.0.0.1:9222 (PID 4242)")
}

proc a_second_port_for_the_same_profile_is_refused(world: World) -> Result[Unit, Error] {
  let result = launch(world, [], profile_running: true)?
  xsh_test.same_int(result.err, result.code, 1)?
  xsh_test.same("stdout", result.out, "")?
  xsh_test.has("stderr", result.err, "already in use on another port")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let temp = fs.tempdir()?
  defer { temp.close()? }
  let root = temp.host_path()?.resolve()?
  let world = World(root: root, bin: fp"{root}/bin", app: fp"{root}/Helium.app")
  world.bin.mkdir()?
  fp"{world.app}/Contents/MacOS".mkdir()?
  fake(fp"{world.app}/Contents/MacOS/Helium", LAUNCHED)?
  fp"{world.app}/Contents/Info.plist".write("version 1")?
  fake(fp"{world.bin}/cp", FAKE_CP)?
  fake(fp"{world.bin}/lsof", FAKE_LSOF)?
  fake(fp"{world.bin}/ps", FAKE_PS)?
  fake(fp"{world.bin}/pgrep", FAKE_PGREP)?
  match name {
    "helium-opens-the-everyday-browser-without-a-port" => helium_opens_the_everyday_browser_without_a_port(world)
    "agent-helium-is-headless-on-its-own-profile" => agent_helium_is_headless_on_its_own_profile(world)
    "a-port-held-by-another-browser-is-refused" => a_port_held_by_another_browser_is_refused(world)
    "a-running-agent-browser-is-left-alone" => a_running_agent_browser_is_left_alone(world)
    "open-is-headed-on-the-agent-profile" => open_is_headed_on_the_agent_profile(world)
    "open-passes-through-a-url" => open_passes_through_a_url(world)
    "open-is-refused-while-the-headless-browser-holds-the-port" => open_is_refused_while_the_headless_browser_holds_the_port(world)
    "a-second-port-for-the-same-profile-is-refused" => a_second_port_for_the_same_profile_is_refused(world)
    "the-copy-follows-the-installed-app" => the_copy_follows_the_installed_app(world)
    "help-and-bad-settings-start-nothing" => help_and_bad_settings_start_nothing(world)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "helium-opens-the-everyday-browser-without-a-port", "agent-helium-is-headless-on-its-own-profile",
  "a-port-held-by-another-browser-is-refused", "a-running-agent-browser-is-left-alone", "a-second-port-for-the-same-profile-is-refused",
  "the-copy-follows-the-installed-app", "help-and-bad-settings-start-nothing",
  "open-is-headed-on-the-agent-profile", "open-passes-through-a-url", "open-is-refused-while-the-headless-browser-holds-the-port",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
