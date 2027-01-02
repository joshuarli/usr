use xsh_test

type World = {root: Path, bin: Path, app: Path}

let source = p".".resolve()?
let launchers = fp"{source}/dotfiles/darwin/.local/bin"

const LAUNCHED = """
printf 'arg:%s\n' "$@"
"""
const FAKE_LSOF = """
case "$*" in *"-iTCP:$HELD "*) echo 4242;; *) exit 1;; esac
"""
const FAKE_PS = """
echo "$OWNER"
"""
const FAKE_PGREP = """
exit "$NO_PROFILE_PROCESS"
"""

proc fake(location: Path, body: Str) -> Result[Unit, Error] {
  xsh_test.write_exec(location, "#!/bin/sh\n" + body + "\n")
}

pure profile(world: World) -> Str { f"{world.root}/Library/Application Support/net.imput.helium-agent" }

proc launch(world: World, args: List[Str], tool: Str = "agent-helium", port: Str = "", held: Str = "none", owner: Str = "", profile_running: Bool = false) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([f"{launchers}/{tool}", @args], source, overlay: {
    HOME: world.root.display(), HELIUM_APP: world.app.display(), PATH: f"{world.bin}:/usr/bin:/bin", AGENT_HELIUM_PORT: port,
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
  xsh_test.same("arguments", result.out, f"arg:--remote-debugging-port=9222\narg:--headless=new\narg:--user-data-dir={profile(world)}\narg:--no-first-run\narg:--no-default-browser-check\narg:https://example.com\n")
}

proc a_port_held_by_another_browser_is_refused(world: World) -> Result[Unit, Error] {
  let everyday = f"{world.app}/Contents/MacOS/Helium --remote-debugging-port=9222"
  for owner in [everyday, f"{everyday} --user-data-dir={profile(world)} --no-first-run"] {
    let refused = launch(world, [], held: "9222", owner: owner)?
    xsh_test.same_int(refused.err, refused.code, 1)?
    xsh_test.same("stdout", refused.out, "")?
    xsh_test.has("stderr", refused.err, "port 9222 belongs to PID 4242")?
  }
  let moved = launch(world, [], port: "9333", held: "9222", owner: everyday)?
  xsh_test.same_int(moved.err, moved.code, 0)?
  xsh_test.has("arguments", moved.out, "arg:--remote-debugging-port=9333\n")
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
  fake(fp"{world.bin}/lsof", FAKE_LSOF)?
  fake(fp"{world.bin}/ps", FAKE_PS)?
  fake(fp"{world.bin}/pgrep", FAKE_PGREP)?
  match name {
    "helium-opens-the-everyday-browser-without-a-port" => helium_opens_the_everyday_browser_without_a_port(world)
    "agent-helium-is-headless-on-its-own-profile" => agent_helium_is_headless_on_its_own_profile(world)
    "a-port-held-by-another-browser-is-refused" => a_port_held_by_another_browser_is_refused(world)
    "a-running-agent-browser-is-left-alone" => a_running_agent_browser_is_left_alone(world)
    "a-second-port-for-the-same-profile-is-refused" => a_second_port_for_the_same_profile_is_refused(world)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "helium-opens-the-everyday-browser-without-a-port", "agent-helium-is-headless-on-its-own-profile",
  "a-port-held-by-another-browser-is-refused", "a-running-agent-browser-is-left-alone", "a-second-port-for-the-same-profile-is-refused",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
