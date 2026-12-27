##! sync_auth login probes on a disposable home with fake harness CLIs, replayed against fixtures recorded from Python's auth.login_lines.

use sync_auth
use sync_links
use sync_locked
use xsh_prepared as xp

const MODULE = "test_xsh_auth"
const SIGNED_IN = "LoginProbeTests.test_signed_in_harnesses"
const SIGNED_OUT = "LoginProbeTests.test_signed_out_and_unknown_answers"
const DISABLED = "LoginProbeTests.test_disabled_and_missing_harnesses_are_skipped"
const CORRUPTED = "LoginProbeTests.test_a_corrupted_fixture_fails_the_replay"
const TOKEN_HARNESSES = ["devin", "cmd", "pi", "muse"]

proc home_of(c: xp.Case) -> Result[Path, Error] {
  let home = fp"{c.root}/home"
  fp"{home}/.local/bin".mkdir(parents: true)?
  Ok(home)
}

proc fake(c: xp.Case, name: Str, body: Str) -> Result[Unit, Error] {
  fp"{home_of(c)?}/.local/bin/{name}".write("#!/bin/sh\n" + body, mode: 0o755)
}

proc file_at(c: xp.Case, relative: Str, text: Str) -> Result[Unit, Error] {
  let target = fp"{home_of(c)?}/{relative}"
  target.parent().mkdir(parents: true)?
  target.write(text)
}

proc everything_on() -> Result[Map[Bool], Error] {
  let names = json.read(fp"{xp.repository()?}/harnesses.json")?.require(Map[Any])?.keys()
  var on: Map[Bool] = {}
  for name in names { on = on.set(name, true) }
  Ok(on)
}

proc replay(c: xp.Case, fixture: xp.Fixture, switches: Map[Bool]) -> Result[Unit, Error] {
  let _ = compare(c, fixture, switches)?
  Ok()
}

proc compare(c: xp.Case, fixture: xp.Fixture, switches: Map[Bool]) -> Result[List[List[Str]], Error] {
  let home = home_of(c)?
  fp"{c.root}/harnesses.json".write(json.encode(switches)?)?
  let found = xp.environment(c.root, {META_API_KEY: "", PI_CODING_AGENT_DIR: "", DL_PROFILE: ""}, home: home)?
  let probed = env (found) { sync_auth.login_lines(home, sync_links.read_switches(c.root)?)? }?
  var lines: List[List[Str]] = []
  for line in probed { lines = lines.push([line.name, line.state, line.detail]) }
  xp.check(fixture, lines)?
  Ok(lines)
}

pure states(lines: List[List[Str]]) -> List[Str] {
  [line[1] for line in lines]
}

pure repeated(word: Str, count: Int) -> List[Str] {
  [word for _ in range(count)]
}

proc signed_in_harnesses(c: xp.Case) -> Result[Unit, Error] {
  fake(c, "codex", "exit 0\n")?
  fake(c, "claude", "printf '{\"loggedIn\": true}'\n")?
  fake(c, "opencode", "echo '2 credentials stored'\n")?
  fake(c, "agy", "exit 0\n")?
  fake(c, "fx", "printf '{\"auth\": \" oauth \"}'\n")?
  for name in TOKEN_HARNESSES { fake(c, name, "exit 0\n")? }
  file_at(c, ".local/share/devin/credentials.toml", "x")?
  file_at(c, ".pi/agent/auth.json", "{\"p\": 1}")?
  file_at(c, ".config/muse/auth.json", "{\"providers\": [\"meta\"]}")?
  let lines = compare(c, c.fixture, everything_on()?)?
  xp.same_json("states", states(lines), repeated("current", 8))?
  xp.expect(["auth:fx", "current", "signed in (oauth)"] in lines, "auth:fx is not reported as signed in (oauth)")
}

proc signed_out_and_unknown_answers(c: xp.Case) -> Result[Unit, Error] {
  fake(c, "codex", "echo 'Not logged in' >&2; exit 1\n")?
  fake(c, "claude", "printf '{\"loggedIn\": false}'; exit 1\n")?
  fake(c, "opencode", "echo 'No authenticated integrations'\n")?
  fake(c, "agy", "echo 'Please sign in'; exit 2\n")?
  fake(c, "fx", "printf '{\"auth\": \"missing\"}'\n")?
  for name in TOKEN_HARNESSES { fake(c, name, "exit 0\n")? }
  file_at(c, ".pi/agent/auth.json", "[1]")?
  xp.same_json("signed out", states(compare(c, c.fixture, everything_on()?)?), repeated("login", 8))?
  for name in ["codex", "claude", "opencode", "agy", "fx"] { fake(c, name, "echo garbage; exit 3\n")? }
  xp.same_json("unknown answers", states(compare(c, c.fixture, everything_on()?)?), repeated("login", 8))
}

proc disabled_and_missing_harnesses_are_skipped(c: xp.Case) -> Result[Unit, Error] {
  fake(c, "codex", "exit 0\n")?
  fake(c, "claude", "exit 0\n")?
  let switches = everything_on()?.set("codex", false)
  xp.same_json("codex off", [line[0] for line in compare(c, c.fixture, switches)?], ["auth:claude"])?
  xp.same_json("both off", compare(c, c.fixture, switches.set("claude", false))?, [])
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  let recorded = json.read(fp"{xp.fixtures()?}/{MODULE}/{DISABLED}.json")?.require(List[Any])?
  let first = recorded[0].require(List[Any])?
  let row = first[0].require(List[Any])?
  let name = row[0].require(Str)?
  let state = row[1].require(Str)?
  let detail = row[2].require(Str)?
  fake(c, "codex", "exit 0\n")?
  fake(c, "claude", "exit 0\n")?
  let switches = everything_on()?.set("codex", false)
  let directory = fp"{c.scratch}/corrupted"
  directory.mkdir(parents: true)?
  let documents: List[Any] = [
    first,
    [],
    [[name, "login", detail]],
    first + [["auth:codex", "current", ""]],
    [[name, state, detail + "x"]],
  ]
  for index in range(documents.len()) {
    fp"{directory}/{DISABLED}.json".write(json.encode([documents[index]])?)?
    let fixture = xp.open_fixture(MODULE, DISABLED, c.root, fp"{c.scratch}/corrupted-observed-{index}", directory)?
    let outcome = replay(c, fixture, switches)
    if index == 0 { outcome? } else { xp.refused(f"corrupted recording {index}", outcome)? }
  }
  Ok()
}

proc portable_probes(c: xp.Case) -> Result[Unit, Error] {
  let home = home_of(c)?
  for name in ["pi", "fx", "xfx"] { fake(c, name, "exit 1\n")? }
  fake(c, "opencode", "touch \"\x24HOME/opencode.db\"\n")?
  let found = xp.environment(c.root, {SYNC_CPU: "portable"}, home: home)?
  let switches = everything_on()?
  let lines = env (found) { sync_auth.login_lines(home, switches)? }?
  xp.same_json("portable", [line.name for line in lines], ["auth:opencode"])?
  xp.expect(!sync_locked.lexists(fp"{home}/opencode.db"), "auth probe started OpenCode and wrote its database")?
  xp.expect(lines[0].state == "skipped", "portable auth status was guessed")?
  xp.has("optional login", lines[0].detail, "opencode auth list --standalone")?
  let off = env (found) { sync_auth.login_lines(home, switches.set("opencode", false))? }?
  xp.expect(off.len() == 0, "disabled OpenCode was probed")
}

const CASES = [SIGNED_IN, SIGNED_OUT, DISABLED]
const REPLAY_CASES = [CORRUPTED, "LoginProbeTests.test_portable_probes"]

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name {
    "LoginProbeTests.test_portable_probes" => portable_probes(c)
    "LoginProbeTests.test_signed_in_harnesses" => signed_in_harnesses(c)
    "LoginProbeTests.test_signed_out_and_unknown_answers" => signed_out_and_unknown_answers(c)
    "LoginProbeTests.test_disabled_and_missing_harnesses_are_skipped" => disabled_and_missing_harnesses_are_skipped(c)
    "LoginProbeTests.test_a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, CASES, REPLAY_CASES, dispatch, args)
