##! Replays recorded outcomes and filesystem changes of the OpenCode, agent-mail and worker bridge helpers against sync_bridges.xsh.

use xsh_prepared as xp
use xsh_tools_rig as rig

const MODULE = "test_xsh_bridges"
const OWNER = "BridgeTests."
const BRIDGE = "subagent-bridge"
const LEGACY = "pi-subagent-bridge"
const STRIP = "--experimental-strip-types"
const OPENCODE_CONFIG = ".config/opencode/opencode.json"
const OPENCODE_OWNER = ".local/state/sync/opencode-mcp-owner.json"
const SCHEMA_URL = "https://opencode.ai/config.json"
const NODE_STUB = "#!/bin/sh\n"
const SERVER_PATH = "tools/subagent-bridge/src/server.ts"

type Home = {path: Path, usr: Path, checkout: Bool}
type Outcome = {code: Int, out: Str, err: Str}
enum OpKind { OpPut, OpBinary, OpFolder, OpLink, OpMode, OpRename, OpRemove, OpRuntime, OpSocket }
type Op = {kind: OpKind, path: Str, text: Str, mode: Int, target: Str}

proc put(entry: Str, text: Str = "", mode: Int = 0o644) -> Op {
  Op(kind: .OpPut, path: entry, text: text, mode: mode, target: "")
}

proc binary(entry: Str, mode: Int = 0o644) -> Op {
  Op(kind: .OpBinary, path: entry, text: "", mode: mode, target: "")
}

proc folder(entry: Str) -> Op {
  Op(kind: .OpFolder, path: entry, text: "", mode: 0, target: "")
}

proc link(entry: Str, target: Str) -> Op {
  Op(kind: .OpLink, path: entry, text: "", mode: 0, target: target)
}

proc setmode(entry: Str, mode: Int) -> Op {
  Op(kind: .OpMode, path: entry, text: "", mode: mode, target: "")
}

proc rename(entry: Str, target: Str) -> Op {
  Op(kind: .OpRename, path: entry, text: "", mode: 0, target: target)
}

proc remove(entry: Str) -> Op {
  Op(kind: .OpRemove, path: entry, text: "", mode: 0, target: "")
}

proc runtime(data: Str, receipt: Str, pointer: Str) -> Op {
  Op(kind: .OpRuntime, path: data, text: receipt, mode: 0, target: pointer)
}

proc socket(entry: Str) -> Op {
  Op(kind: .OpSocket, path: entry, text: "", mode: 0, target: "")
}

proc host_names() -> Result[List[Str], Error] {
  let host = system.uname()?
  let darwin = host.sysname == "Darwin"
  if darwin and host.machine == "arm64" { return Ok(["darwin-arm64", "aarch64-apple-darwin"]) }
  if !darwin and host.machine == "x86_64" { return Ok(["linux-x64", "x86_64-unknown-linux-musl"]) }
  if !darwin and host.machine == "aarch64" { return Ok(["linux-arm64", "aarch64-unknown-linux-musl"]) }
  Err(xp.TestError.Failed(f"no host platform for {host.sysname} {host.machine}"))
}

proc normalized(text: Str, home: Str, usr: Str) -> Result[Str, Error] {
  let names = host_names()?
  Ok(text.replace(home, with: "<HOME>").replace(usr, with: "<USR>").replace(names[1], with: "<TRIPLE>").replace(names[0], with: "<TARGET>"))
}

proc fingerprint_of(text: Str) -> Str {
  hash.sha256(bytes.from_text(text)).hex()
}

proc fingerprints(text: Str) -> Result[Str, Error] {
  let lower = digests_in(text, "<FP>", "</FP>", false)?
  digests_in(lower, "<FPU>", "</FPU>", true)
}

proc digests_in(text: Str, open: Str, close: Str, upper: Bool) -> Result[Str, Error] {
  let parts = text.split(open)
  var found = parts[0]
  for part in parts[1..parts.len()] {
    let halves = part.split(close)
    let inner = json.decode("\"" + halves[0] + "\"")?.require(Str)?
    let digest = fingerprint_of(inner)
    found += (if upper { digest.upper() } else { digest }) + halves[1]
  }
  Ok(found)
}

proc substituted(h: Home, text: Str) -> Result[Str, Error] {
  let names = host_names()?
  let replaced = text.replace("<HOME>", with: h.path.display()).replace("<USR>", with: h.usr.display())
                     .replace("<SERVER>", with: f"{h.usr}/" + SERVER_PATH).replace("<LAUNCHER>", with: f"{h.usr}/dotfiles/base/.local/bin/subagent-bridge").replace("<PROJECT>", with: f"{h.usr}/tools/subagent-bridge")
                     .replace("<HOSTKEY>", with: names[0]).replace("<HOSTTRIPLE>", with: names[1])
  fingerprints(replaced)
}

proc located(h: Home, given_path: Str) -> Result[Path, Error] {
  let given = substituted(h, given_path)?
  if given.starts_with("/") { Ok(Path(given)) } else { Ok(fp"{h.path}/{given}") }
}

const PIN_SHA = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

proc apply(c: xp.Case, h: Home, ops: List[Op]) -> Result[Unit, Error] {
  for op in ops {
    if op.kind == .OpRuntime {
      let data = op.path
      let receipt = fp"{h.path}/{data}/pi-runtime/releases/{PIN_SHA}/.usr-pi-release.json"
      receipt.parent().mkdir(parents: true)?
      receipt.write(substituted(h, op.text)? + "\n", 0o644)?
      let current = fp"{h.path}/{data}/pi-runtime/current"
      current.parent().mkdir(parents: true)?
      current.symlink(to: Path(if op.target != "" { op.target } else { "releases/" + PIN_SHA }))?
      continue
    }
    let place = located(h, op.path)?
    if op.kind == .OpPut {
      place.parent().mkdir(parents: true)?
      place.write(substituted(h, op.text)?, op.mode)?
    }
    if op.kind == .OpBinary {
      place.parent().mkdir(parents: true)?
      place.write(bytes.concat([bytes.from_ints([255, 254])?, bytes.from_text(" binary "), bytes.from_text(spaces_of("x", 70000))]), op.mode)?
    }
    if op.kind == .OpFolder { place.mkdir(parents: true)? }
    if op.kind == .OpLink {
      place.parent().mkdir(parents: true)?
      place.symlink(to: Path(substituted(h, op.target)?))?
    }
    if op.kind == .OpMode { rig.change_mode(c, mode_text(op.mode), place, bare_environment())? }
    if op.kind == .OpRename { place.rename(to: located(h, op.target)?, overwrite: false)? }
    if op.kind == .OpRemove { place.remove()? }
    if op.kind == .OpSocket { make_socket(c, place)? }
  }
  Ok()
}

proc mode_text(mode: Int) -> Str {
  let top = mode / 64
  let middle = mode / 8 % 8
  let low = mode % 8
  f"{top}{middle}{low}"
}

proc bare_environment() -> Map[Str] {
  let found: Map[Str] = {PATH: "/usr/bin:/bin"}
  found
}

proc spaces_of(unit: Str, count: Int) -> Str {
  var found = ""
  for _ in range(count) { found += unit }
  found
}

proc make_socket(c: xp.Case, place: Path) -> Result[Unit, Error] {
  place.parent().mkdir(parents: true)?
  let script = "nc -lU \"\x241\" &\npid=\x24!\ni=0\nwhile [ ! -S \"\x241\" ] && [ \x24i -lt 100 ]; do sleep 0.1; i=\x24((i+1)); done\nkill \x24pid\nwait \x24pid 2>/dev/null\nexit 0\n"
  let names = place.display().split("/")
  let ran = xp.exec(["/bin/sh", "-c", script, "sh", names[names.len() - 1]], bare_environment(), place.parent())?
  xp.expect(ran.code == 0, f"creating the socket failed: {ran.err}")?
  xp.expect(fs.stat(place)?.mode.bit_and(0o170000) == 0o140000, f"{place} is not a socket")
}

proc service_script(service: Str) -> Result[Str, Error] {
  let body = match service {
    "stopped" => "if [ \"\x242\" = status ]; then echo stopped; exit 0; fi\nexit 9\n"
    "running" => "if [ \"\x242\" = status ]; then echo Running; exit 0; fi\nexit 0\n"
    "status-fails" => "echo \"no daemon\" >&2\nexit 3\n"
    "status-silent" => "exit 3\n"
    "restart-fails" => "if [ \"\x242\" = status ]; then echo running; exit 0; fi\necho \"restart refused\" >&2\nexit 4\n"
    else => ""
  }
  Ok("#!/bin/sh\necho \"\x24@\" >> \"\x24HOME/opencode.log\"\n" + body)
}

proc lay_usr(usr: Path) -> Result[Unit, Error] {
  fp"{usr}/tools/sync".mkdir(parents: true)?
  fp"{usr}/tools/subagent-bridge/src".mkdir(parents: true)?
  fp"{usr}/{SERVER_PATH}".write("export {}\n", 0o644)
}

proc start(c: xp.Case) -> Result[Unit, Error] {
  lay_usr(fp"{c.root}/usr")
}

proc switch_text(claude: Bool, pi: Bool, bridge: Bool, xfx: Bool = false) -> Result[Str, Error] {
  let base = json.decode(fp"{xp.repository()?}/harnesses.json".read_text()?)?.require(Map[Any])?
  let one = base.set("claude", claude).set("pi", pi)
  Ok(json.encode(one.set(BRIDGE, bridge).set("xfx", xfx))?)
}

proc next_round(c: xp.Case) -> Int {
  var number = 1
  while xp.has_entry(fp"{c.root}/round{number}") { number += 1 }
  number
}

proc environment_for(c: xp.Case, h: Home, extra: Map[Str], unchecked: List[Str]) -> Result[Map[Str], Error] {
  var variables: Map[Str] = {PATH: f"{h.path}/bin:/usr/bin:/bin"}
  for pair in extra { variables = variables.set(pair.key, pair.value.replace("<HOME>", with: h.path.display())) }
  let found = xp.environment(c.root, variables, drop: ["XDG_CACHE_HOME"], home: h.path, unchecked: unchecked)?
  let cache = Path(found.get("XSH_PREPARED_CACHE")?)
  if fs.stat(cache)?.mode.bit_and(4095) != 0o700 { rig.change_mode(c, "700", cache, found)? }
  Ok(found)
}

proc execute(c: xp.Case, h: Home, found: Map[Str], step: List[Str]) -> Result[Outcome, Error] {
  let with_root = found.set("BRIDGE_ROOT", h.usr.display())
  let ran = xp.run_script(fp"{xp.source()?}/test_bridges_driver.xsh", step, with_root, h.usr)?
  Ok(Outcome(code: ran.code, out: normalized(ran.out, h.path.display(), h.usr.display())?, err: normalized(ran.err, h.path.display(), h.usr.display())?))
}

const WORKER_HELPERS = ["claude", "pi"]

proc worker_config(helper: Str) -> Str {
  if helper == "claude" { ".claude.json" } else { ".pi/agent/mcp.json" }
}

proc worker_owner(helper: Str) -> Str {
  f".local/state/sync/{helper}-mcp-owner.json"
}

proc servers_of(text: Str) -> Map[Any]? {
  match json.decode(text) {
    Ok(document) => match document.require(Map[Any]) {
      Ok(top) => match top.get("mcpServers") {
        Ok(value) => match value.require(Map[Any]) {
          Ok(table) => table
          Err(_) => null
        }
        Err(_) => null
      }
      Err(_) => null
    }
    Err(_) => null
  }
}

proc remember_digests(h: Home, digests: Map[Str]) -> Result[Map[Str], Error] {
  var found = digests
  return Ok(found) when !h.checkout
  for helper in WORKER_HELPERS {
    let place = fp"{h.path}/{worker_config(helper)}"
    continue when (place.is_symlink() ?? false) or !xp.has_file(place)
    var text = place.read_text()?
    if text.starts_with("\u{feff}") { text = text[3..text.byte_len()] }
    guard let servers = servers_of(text) else { continue }
    continue when BRIDGE not in servers
    let canonical = json.encode(servers.get(BRIDGE)?)?
    let portable = normalized(canonical, h.path.display(), h.usr.display())?
    found = found.set(worker_owner(helper) + "\n" + fingerprint_of(canonical), fingerprint_of(portable))
  }
  Ok(found)
}

proc snapshot(c: xp.Case, h: Home, digests: Map[Str]) -> Result[Map[Str], Error] {
  let home_token = f"\x24ROOT/{h.path.relative_to(c.root)}"
  let usr_token = f"\x24ROOT/{h.usr.relative_to(c.root)}"
  var entries = observed_tree(c, h.path, home_token, usr_token)?
  if h.checkout {
    let project = fp"{h.usr}/tools/subagent-bridge"
    for pair in observed_tree(c, project, home_token, usr_token)? { entries = entries.set("usr/" + pair.key, pair.value) }
  }
  for helper in WORKER_HELPERS {
    let owner = worker_owner(helper)
    continue when owner not in entries
    var value = entries.get(owner)?
    if value.starts_with("file ") and " text:" in value {
      for pair in digests {
        let halves = pair.key.split("\n")
        if halves[0] == owner { value = value.replace("\"" + halves[1] + "\"", with: "\"" + pair.value + "\"") }
      }
      entries = entries.set(owner, value)
    }
  }
  Ok(entries)
}

proc observed_tree(c: xp.Case, directory: Path, home_token: Str, usr_token: Str) -> Result[Map[Str], Error] {
  var found: Map[Str] = {}
  for pair in xp.tree(directory, c.root)? {
    let shown = if pair.value.starts_with("other ") {
      "special " + rig.oct_text(fs.stat(fp"{directory}/{pair.key}")?.mode.bit_and(0o170000))
    } else {
      normalized_tokens(pair.value, home_token, usr_token)?
    }
    found = found.set(pair.key, shown)
  }
  Ok(found)
}

proc normalized_tokens(text: Str, home_token: Str, usr_token: Str) -> Result[Str, Error] {
  normalized(text, home_token, usr_token)
}

type Played = {outcomes: List[Outcome]}

proc play(c: xp.Case, ops: List[Op], steps: List[List[Str]], service: Str = "stopped", variables: Map[Str] = {}, unchecked: List[Str] = [], crash: Bool = false,
          claude: Bool = true, pi: Bool = true, bridge: Bool = false, xfx: Bool = false, checkout: Bool = false, fixture: xp.Fixture? = null) -> Result[List[Outcome], Error] {
  let shared = fp"{c.root}/usr"
  let number = next_round(c)
  let round = fp"{c.root}/round{number}"
  let usr = if checkout { fp"{round}/usr" } else { shared }
  let h = Home(path: fp"{round}/home", usr: usr, checkout: checkout)
  h.path.mkdir(parents: true)?
  if checkout { lay_usr(usr)? }
  fp"{usr}/harnesses.json".write(switch_text(claude, pi, bridge, xfx)?, 0o644)?
  if service != "" {
    fp"{h.path}/bin".mkdir(parents: true)?
    fp"{h.path}/bin/opencode".write(service_script(service)?, 0o755)?
  }
  apply(c, h, ops)?
  var digests = remember_digests(h, {})?
  var observed: List[Map[Any]] = []
  var outcomes: List[Outcome] = []
  let found = environment_for(c, h, variables, unchecked)?
  for step in steps {
    let outcome = execute(c, h, found, step)?
    digests = remember_digests(h, digests)?
    let state = snapshot(c, h, digests)?
    var record: Map[Any] = {exit: outcome.code, stdout: outcome.out, state: state}
    if crash and outcome.code != 0 {
      xp.expect(outcome.err.trim() != "", f"{step.join(separator: " ")} printed nothing to stderr")?
      let lines = outcome.err.trim().split("\n")
      record = record.set("last stderr line", lines[lines.len() - 1])
    } else {
      record = record.set("stderr", outcome.err)
    }
    observed = observed.push(record)
    outcomes = outcomes.push(outcome)
  }
  xp.check(fixture ?? c.fixture, observed)?
  Ok(outcomes)
}

proc codes(outcomes: List[Outcome]) -> List[Int] {
  [outcome.code for outcome in outcomes]
}

proc exits(label: Str, outcomes: List[Outcome], want: List[Int]) -> Result[Unit, Error] {
  xp.same_json(label, codes(outcomes), want)
}

proc remove_and_verify(c: xp.Case, ops: List[Op], service: Str = "stopped", variables: Map[Str] = {}, fixture: xp.Fixture? = null) -> Result[List[Outcome], Error] {
  play(c, ops, [["opencode", "verify-absent"], ["opencode", "remove"], ["opencode", "verify-absent"]], service: service, variables: variables, fixture: fixture)
}

proc usage_errors_exit_like_the_helpers(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let opencode = play(c, [], [["opencode"], ["opencode", "sync"], ["opencode", "remove", "extra"]])?
  exits("opencode", opencode, [1, 1, 1])?
  let mail = play(c, [], [["mail"], ["mail", "reinstall"], ["mail", "check", "extra"]])?
  exits("mail", mail, [2, 2, 2])
}

proc opencode_absent_configuration_is_a_noop(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  exits("absent", remove_and_verify(c, [])?, [0, 0, 0])
}

proc opencode_removes_owned_registration_and_owner_record(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put(".config/opencode/opencode.json", "{\n  \"theme\": \"dark\",\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"subagent-bridge\",\n          \"mcp\"\n        ],\n        \"codemode\": false\n      },\n      \"other\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"other\"\n        ]\n      }\n    }\n  }\n}\n", 0o644), put(".local/state/sync/opencode-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"\n}\n", 0o644)]
  let outcomes = remove_and_verify(c, ops)?
  exits("owned", outcomes, [1, 0, 0])?
  xp.has("unregistered", outcomes[1].out, "sync: unregistered subagent-bridge")
}

proc opencode_removes_both_names_in_sorted_order(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"pi-subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"<HOME>/usr/tools/pi-subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      },\n      \"keep\": {\n        \"command\": [\n          \"keep\"\n        ]\n      },\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"<SERVER>\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)]
  let outcomes = remove_and_verify(c, ops)?
  xp.has("both", outcomes[1].out, "unregistered subagent-bridge, pi-subagent-bridge")
}

proc opencode_recognizes_node_servers_under_known_homes_and_names(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"<HOME>/usr/tools/subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      },\n      \"pi-subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/Users/home/usr/tools/pi-subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)]
  xp.same_int("status", remove_and_verify(c, ops)?[1].code, 0)
}

proc opencode_preserves_foreign_registrations(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"subagent-bridge\",\n          \"mcp\"\n        ],\n        \"extra\": 1\n      },\n      \"pi-subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/elsewhere/usr/tools/pi-subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"subagent-bridge\",\n          \"mcp\",\n          \"more\"\n        ]\n      },\n      \"pi-subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/elsewhere/usr/tools/pi-subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"subagent-bridge\",\n          \"mcp\"\n        ],\n        \"codemode\": true\n      },\n      \"pi-subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/elsewhere/usr/tools/pi-subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": null,\n        \"command\": [\n          \"subagent-bridge\",\n          \"mcp\"\n        ]\n      },\n      \"pi-subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/elsewhere/usr/tools/pi-subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"command\": \"subagent-bridge\"\n      },\n      \"pi-subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/elsewhere/usr/tools/pi-subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"command\": [\n          \"node\",\n          \"--other\",\n          \"<SERVER>\"\n        ]\n      },\n      \"pi-subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/elsewhere/usr/tools/pi-subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"relative/tools/subagent-bridge/src/server.ts\"\n        ]\n      },\n      \"pi-subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/elsewhere/usr/tools/pi-subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/x/y.ts\"\n        ]\n      },\n      \"pi-subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/elsewhere/usr/tools/pi-subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          3\n        ]\n      },\n      \"pi-subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/elsewhere/usr/tools/pi-subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"command\": [\n          \"bash\",\n          \"--experimental-strip-types\",\n          \"<SERVER>\"\n        ]\n      },\n      \"pi-subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/elsewhere/usr/tools/pi-subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"command\": [\n          \"node\",\n          \"a\"\n        ]\n      },\n      \"pi-subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/elsewhere/usr/tools/pi-subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": [\n        1\n      ],\n      \"pi-subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/elsewhere/usr/tools/pi-subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": null,\n      \"pi-subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/elsewhere/usr/tools/pi-subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": \"text\",\n      \"pi-subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/elsewhere/usr/tools/pi-subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)]
    ]
  for ops in variants { let _ = remove_and_verify(c, ops)? }
  Ok()
}

proc opencode_codemode_zero_counts_as_disabled(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"subagent-bridge\",\n          \"mcp\"\n        ],\n        \"codemode\": 0\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"subagent-bridge\",\n          \"mcp\"\n        ],\n        \"codemode\": 0.0\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"subagent-bridge\",\n          \"mcp\"\n        ],\n        \"codemode\": null\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"subagent-bridge\",\n          \"mcp\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)]
    ]
  for ops in variants { let _ = remove_and_verify(c, ops)? }
  Ok()
}

proc opencode_non_string_node_command_is_an_uncaught_type_error(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"command\": [\n          7,\n          \"--experimental-strip-types\",\n          \"<SERVER>\"\n        ]\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"command\": [\n          null,\n          \"--experimental-strip-types\",\n          \"<SERVER>\"\n        ]\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"command\": [\n          true,\n          \"--experimental-strip-types\",\n          \"<SERVER>\"\n        ]\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"command\": [\n          1.5,\n          \"--experimental-strip-types\",\n          \"<SERVER>\"\n        ]\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"command\": [\n          [],\n          \"--experimental-strip-types\",\n          \"<SERVER>\"\n        ]\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"command\": [\n          {},\n          \"--experimental-strip-types\",\n          \"<SERVER>\"\n        ]\n      }\n    }\n  }\n}\n", 0o644)]
    ]
  for ops in variants {
    let outcomes = play(c, ops, [["opencode", "remove"]], crash: true)?
    xp.same_int("status", outcomes[0].code, 1)?
  }
  Ok()
}

proc opencode_owner_record_adopts_an_unrecognized_server(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put(".local/state/sync/opencode-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"codemode\\\":false,\\\"command\\\":[\\\"node\\\",\\\"--experimental-strip-types\\\",\\\"/opt/custom/tools/subagent-bridge/src/server.ts\\\"],\\\"type\\\":\\\"local\\\"}</FP>\"\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put(".local/state/sync/opencode-mcp-owner.json", "{\n  \"schema\": 1.0,\n  \"fingerprint\": \"<FP>{\\\"codemode\\\":false,\\\"command\\\":[\\\"node\\\",\\\"--experimental-strip-types\\\",\\\"/opt/custom/tools/subagent-bridge/src/server.ts\\\"],\\\"type\\\":\\\"local\\\"}</FP>\"\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put(".local/state/sync/opencode-mcp-owner.json", "{\n  \"schema\": true,\n  \"fingerprint\": \"<FP>{\\\"codemode\\\":false,\\\"command\\\":[\\\"node\\\",\\\"--experimental-strip-types\\\",\\\"/opt/custom/tools/subagent-bridge/src/server.ts\\\"],\\\"type\\\":\\\"local\\\"}</FP>\"\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put(".local/state/sync/opencode-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put(".local/state/sync/opencode-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": 1234567890123456789012345678901234567890123456789012345678901234\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put(".local/state/sync/opencode-mcp-owner.json", "{\n  \"schema\": 2,\n  \"fingerprint\": \"<FP>{\\\"codemode\\\":false,\\\"command\\\":[\\\"node\\\",\\\"--experimental-strip-types\\\",\\\"/opt/custom/tools/subagent-bridge/src/server.ts\\\"],\\\"type\\\":\\\"local\\\"}</FP>\"\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put(".local/state/sync/opencode-mcp-owner.json", "{\n  \"fingerprint\": \"<FP>{\\\"codemode\\\":false,\\\"command\\\":[\\\"node\\\",\\\"--experimental-strip-types\\\",\\\"/opt/custom/tools/subagent-bridge/src/server.ts\\\"],\\\"type\\\":\\\"local\\\"}</FP>\"\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put(".local/state/sync/opencode-mcp-owner.json", "{\n  \"schema\": 1\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put(".local/state/sync/opencode-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FPU>{\\\"codemode\\\":false,\\\"command\\\":[\\\"node\\\",\\\"--experimental-strip-types\\\",\\\"/opt/custom/tools/subagent-bridge/src/server.ts\\\"],\\\"type\\\":\\\"local\\\"}</FPU>\"\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put(".local/state/sync/opencode-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": null\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put(".local/state/sync/opencode-mcp-owner.json", "[\n  1\n]\n", 0o644)]
    ]
  for ops in variants { let _ = remove_and_verify(c, ops)? }
  Ok()
}

proc opencode_unreadable_owner_records(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
    [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put("elsewhere.json", "{}", 0o644), link(".local/state/sync/opencode-mcp-owner.json", "<HOME>/elsewhere.json")],
    [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"subagent-bridge\",\n          \"mcp\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put("elsewhere.json", "{}", 0o644), link(".local/state/sync/opencode-mcp-owner.json", "<HOME>/elsewhere.json")],
    [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), folder(".local/state/sync/opencode-mcp-owner.json")],
    [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {}\n  }\n}\n", 0o644), link(".local/state/sync/opencode-mcp-owner.json", "missing.json")],
    [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"subagent-bridge\",\n          \"mcp\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put(".local/state/sync/opencode-mcp-owner.json/inner", "x", 0o644)],
  ]
  for ops in variants { let _ = remove_and_verify(c, ops)? }
  Ok()
}

proc opencode_empty_servers_cleanup_removes_the_sections_it_empties(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
      [put(".config/opencode/opencode.json", "{\"mcp\": {\"servers\": {\"subagent-bridge\": {\"type\": \"local\", \"command\": [\"subagent-bridge\", \"mcp\"], \"codemode\": false}}}}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\"mcp\": {\"servers\": {\"subagent-bridge\": {\"type\": \"local\", \"command\": [\"subagent-bridge\", \"mcp\"], \"codemode\": false}}, \"keep\": {\"a\": [1, 2]}}, \"z\": 1}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\"a\": 1, \"mcp\": {\"servers\": {\"subagent-bridge\": {\"type\": \"local\", \"command\": [\"subagent-bridge\", \"mcp\"], \"codemode\": false}}}, \"b\": 2}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\"mcp\": {\"servers\": {}}, \"x\": 1}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\"mcp\": {\"servers\": {}, \"y\": 1}}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\"mcp\": {\"servers\": {\"other\": {}}}}\n", 0o644)]
    ]
  for ops in variants { let _ = remove_and_verify(c, ops)? }
  Ok()
}

proc opencode_remove_without_a_servers_key_is_an_uncaught_key_error(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {}\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"other\": 1\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"x\": 1,\n  \"mcp\": {\n    \"a\": {}\n  }\n}\n", 0o644)]
    ]
  for ops in variants {
    let outcomes = play(c, ops, [["opencode", "verify-absent"], ["opencode", "remove"]], crash: true)?
    exits("key error", outcomes, [0, 1])?
    xp.has("key error", outcomes[1].err, "KeyError: 'servers'")?
  }
  Ok()
}

proc opencode_remove_leaves_configurations_without_mcp_alone(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
      [put(".config/opencode/opencode.json", "{}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n    \"theme\": \"dark\"\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n    \"theme\": [\n        1\n    ]\n}\n", 0o644)]
    ]
  for ops in variants { let _ = remove_and_verify(c, ops)? }
  Ok()
}

proc opencode_rejects_configurations_of_the_wrong_shape(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
      [put(".config/opencode/opencode.json", "[]\n", 0o644)],
      [put(".config/opencode/opencode.json", "\"text\"\n", 0o644)],
      [put(".config/opencode/opencode.json", "3\n", 0o644)],
      [put(".config/opencode/opencode.json", "null\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": []\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": null\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": []\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": null\n  }\n}\n", 0o644)],
      [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": \"x\"\n  }\n}\n", 0o644)]
    ]
  for ops in variants { exits("shape", remove_and_verify(c, ops)?, [1, 1, 1])? }
  Ok()
}

proc opencode_rejects_unparseable_configurations(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let texts: List[Str] = [
      "",
      "   \n",
      "{",
      "}",
      "[1, 2",
      "{'a': 1}",
      "{\"a\": 1,}",
      "{\"a\" 1}",
      "{\"a\": }",
      "nope",
      "{\"a\": 1} x",
      "{\"a\": 1}{",
      "{\"a\": \"unterminated",
      "{\"a\": \"x\ty\"}",
      "{\"a\": \"bad \\q\"}",
      "{\"a\": 01}",
      "{\"a\": [1,]}",
      "{\"a\": tru}",
      "{\n  \"a\": 1,\n  // comment\n}\n",
      "{\"a\": 1,\n\"b\"}",
      "[\"a\" \"b\"]",
      "{\"a\": \"\\u12\"}",
      "{\"a\": 1.}",
      "{\"a\": -}",
      "{1: 2}",
      "[,]",
      "{,}",
      "{\"é\": nul}",
      "{\"é\": 1}  \n  x"
    ]
  for text in texts {
    let outcomes = remove_and_verify(c, [put(OPENCODE_CONFIG, text)])?
    xp.same_int("unparseable", outcomes[1].code, 1)?
  }
  Ok()
}

proc opencode_byte_order_mark_is_accepted_in_configurations_and_refused_in_the_owner_record(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
    [put(".config/opencode/opencode.json", "\u{feff}{\"mcp\": {\"servers\": {\"subagent-bridge\": {\"type\": \"local\", \"command\": [\"subagent-bridge\", \"mcp\"], \"codemode\": false}}}, \"a\": 1}", 0o644)],
    [put(".config/opencode/opencode.json", "\u{feff}{}", 0o644)],
    [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put(".local/state/sync/opencode-mcp-owner.json", "\u{feff}{\"schema\": 1, \"fingerprint\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"}", 0o644)],
  ]
  for ops in variants { let _ = remove_and_verify(c, ops)? }
  Ok()
}

proc opencode_unreadable_configuration_and_owner_text(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
    [folder(".config/opencode/opencode.json")],
    [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"node\",\n          \"--experimental-strip-types\",\n          \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put(".local/state/sync/opencode-mcp-owner.json", "{nope", 0o644)],
  ]
  for ops in variants { let _ = remove_and_verify(c, ops)? }
  Ok()
}

proc opencode_edits_the_target_of_a_symlinked_configuration_and_keeps_its_mode(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
    [folder(".config/opencode"), put(".config/opencode/opencode.json", "{\n  \"theme\": \"dark\",\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"subagent-bridge\",\n          \"mcp\"\n        ],\n        \"codemode\": false\n      },\n      \"keep\": {}\n    }\n  }\n}\n", 0o644), rename(".config/opencode/opencode.json", "dotfiles.json"), setmode("dotfiles.json", 0o640), link(".config/opencode/opencode.json", "../../dotfiles.json")],
    [put("real/opencode.json", "{\"mcp\": {\"servers\": {\"subagent-bridge\": {\"type\": \"local\", \"command\": [\"subagent-bridge\", \"mcp\"], \"codemode\": false}}}}", 0o600), link("middle.json", "<HOME>/real/opencode.json"), link(".config/opencode/opencode.json", "<HOME>/middle.json")],
    [link(".config/opencode/opencode.json", "nowhere/opencode.json")],
  ]
  for ops in variants { let _ = remove_and_verify(c, ops)? }
  Ok()
}

proc opencode_preserves_json_values_the_way_python_renders_them(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let text = "{\"mcp\": {\"servers\": {\"subagent-bridge\": {\"type\": \"local\", \"command\": [\"subagent-bridge\", \"mcp\"]}}},\n \"unicode\": \"caf\\u00e9 \\ud83d\\ude00 é 😀\", \"esc\": \"a\\\"b\\\\c\\n\\t\\u0001\\u007f/\", \"num\": [1, -0, 1.50, 1e5, 2E-3, -0.0, 12345678901234567890, 0.1],\n \"dup\": 1, \"dup\": 2, \"empty\": {}, \"list\": [], \"nest\": [[], [{}], {\"a\": [null, true, false]}], \"é\": 1}"
  xp.same_int("status", remove_and_verify(c, [put(OPENCODE_CONFIG, text)])?[1].code, 0)
}

proc opencode_service_restart_variants(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"subagent-bridge\",\n          \"mcp\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put(".local/state/sync/opencode-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc\"\n}\n", 0o644)]
  let services: List[Str] = ["stopped", "running", "status-fails", "status-silent", "restart-fails", ""]
  for service in services {
    let outcomes = remove_and_verify(c, ops, service: service)?
    let failing = service != "" and ("fails" in service or service == "status-silent")
    xp.same_int(service, outcomes[1].code, if failing { 1 } else { 0 })?
  }
  Ok()
}

proc opencode_session_never_restarts_the_service(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"subagent-bridge\",\n          \"mcp\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644)]
  let session: Map[Str] = {OPENCODE: "1"}
  let outcomes = remove_and_verify(c, ops, service: "running", variables: session)?
  xp.has("session", outcomes[1].out, "not restarting the service")?
  let plain: Map[Str] = {OPENCODE: ""}
  let _ = remove_and_verify(c, ops, service: "running", variables: plain)?
  Ok()
}

proc opencode_service_lookup_follows_the_search_path(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put(".config/opencode/opencode.json", "{\n  \"mcp\": {\n    \"servers\": {\n      \"subagent-bridge\": {\n        \"type\": \"local\",\n        \"command\": [\n          \"subagent-bridge\",\n          \"mcp\"\n        ],\n        \"codemode\": false\n      }\n    }\n  }\n}\n", 0o644), put("other/opencode", "#!/bin/sh\necho elsewhere >> \"\x24HOME/opencode.log\"\necho stopped\n", 0o755), put("plain/opencode", "not executable\n", 0o644)]
  let paths: List[Str] = ["<HOME>/plain:<HOME>/other:<HOME>/bin", "<HOME>/plain:/usr/bin:/bin", "", "<HOME>/other:<HOME>/nonexistent"]
  for entry in paths {
    let settings: Map[Str] = {PATH: entry}
    let _ = remove_and_verify(c, ops, service: "running", variables: settings)?
  }
  Ok()
}

proc mail_fresh_install_check_and_remove(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let outcomes = play(c, [], [["mail", "check"], ["mail", "install"], ["mail", "install"], ["mail", "check"], ["mail", "remove"], ["mail", "remove"]])?
  exits("fresh", outcomes, [1, 0, 0, 0, 0, 0])?
  xp.has("registered", outcomes[1].out, "registered agent-mail MCP server for Claude Code")?
  xp.same("second install", outcomes[2].out, "")
}

proc mail_enrolled_host_has_no_warning(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let enrolled = play(c, [put(".config/agent-mail/host.json", "{}", 0o644)], [["mail", "install"]])?
  xp.same("warning", enrolled[0].err, "")?
  let _ = play(c, [put("elsewhere.json", "{}", 0o644), link(".config/agent-mail/host.json", "<HOME>/elsewhere.json")], [["mail", "install"]])?
  let _ = play(c, [folder(".config/agent-mail/host.json")], [["mail", "install"]])?
  Ok()
}

proc mail_install_preserves_other_configuration_and_file_modes(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put(".claude.json", "{\n  \"mcpServers\": {\n    \"other\": {\n      \"command\": \"other\",\n      \"args\": []\n    }\n  },\n  \"projects\": {\n    \"/repo\": {\n      \"allowedTools\": [],\n      \"n\": 1.5\n    }\n  },\n  \"ü\": \"é\"\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"settings\": {\n    \"a\": 1\n  },\n  \"mcpServers\": {}\n}\n", 0o640)]
  let _ = play(c, ops, [["mail", "install"], ["mail", "check"], ["mail", "remove"]])?
  Ok()
}

proc mail_install_appends_servers_to_documents_without_them(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put(".claude.json", "{\"a\": 1}", 0o644), put(".pi/agent/mcp.json", "{}", 0o644)]
  let _ = play(c, ops, [["mail", "install"], ["mail", "install"], ["mail", "remove"]])?
  Ok()
}

proc mail_equivalent_and_foreign_entries(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let equivalent: List[List[Op]] = [
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"/opt/bin/agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"/opt/bin/agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"env\": {}\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"env\": {}\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail/\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"env\": \"\"\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail/\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"env\": \"\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"./agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"env\": []\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"./agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"env\": []\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"env\": 0\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"env\": 0\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"env\": false\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"env\": false\n    }\n  }\n}\n", 0o644)]
    ]
  for ops in equivalent {
    exits("equivalent", play(c, ops, [["mail", "check"], ["mail", "install"], ["mail", "check"], ["mail", "remove"]])?, [1, 0, 0, 0])?
  }
  let foreign: List[List[Op]] = [
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"someone-elses-mail\",\n      \"args\": [\n        \"serve\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\",\n        \"x\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": []\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"type\": \"http\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"type\": null,\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"env\": {\n        \"A\": \"b\"\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"env\": 1\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"cwd\": \"/\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": [\n        \"agent-mail\"\n      ],\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": \"mcp\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": [\n      1\n    ]\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": \"text\"\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": 5\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": true\n  }\n}\n", 0o644)]
    ]
  for ops in foreign {
    exits("foreign", play(c, ops, [["mail", "check"], ["mail", "install"], ["mail", "remove"]])?, [1, 1, 1])?
  }
  Ok()
}

proc mail_null_entries_count_as_absent(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put(".claude.json", "{\"mcpServers\": {\"agent-mail\": null, \"claude-intercom\": null, \"z\": 1}}", 0o644), put(".pi/agent/mcp.json", "{\"mcpServers\": {\"agent-mail\": null}}", 0o644)]
  let _ = play(c, ops, [["mail", "check"], ["mail", "remove"], ["mail", "install"], ["mail", "check"]])?
  Ok()
}

proc mail_retired_intercom_registrations(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let retired: List[List[Op]] = [
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"/home/x/.local/bin/claude-intercom-mcp\",\n      \"args\": []\n    },\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"/home/x/.local/bin/claude-intercom-mcp\",\n      \"args\": []\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"/home/x/.local/bin/cci\",\n      \"args\": []\n    },\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"/home/x/.local/bin/cci\",\n      \"args\": []\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"/home/x/.local/bin/ccim\",\n      \"args\": []\n    },\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"/home/x/.local/bin/ccim\",\n      \"args\": []\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"/home/x/.local/bin/coi\",\n      \"args\": []\n    },\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"/home/x/.local/bin/coi\",\n      \"args\": []\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"/home/x/.local/bin/codex-intercom-mcp\",\n      \"args\": []\n    },\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"/home/x/.local/bin/codex-intercom-mcp\",\n      \"args\": []\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"/home/x/.local/bin/claude-intercom-hook\",\n      \"args\": []\n    },\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"/home/x/.local/bin/claude-intercom-hook\",\n      \"args\": []\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"/x/agent-intercom-claude/dist/claude-server.mjs\"\n      ]\n    },\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"/x/agent-intercom-claude/dist/claude-server.mjs\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"/usr/bin/node\",\n      \"args\": [\n        \"/x/agent-intercom-claude/dist/claude-server.mjs\"\n      ]\n    },\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"/usr/bin/node\",\n      \"args\": [\n        \"/x/agent-intercom-claude/dist/claude-server.mjs\"\n      ]\n    }\n  }\n}\n", 0o644)]
    ]
  for ops in retired {
    exits("retired", play(c, ops, [["mail", "check"], ["mail", "install"], ["mail", "check"]])?, [1, 0, 0])?
  }
  let foreign: List[List[Op]] = [
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"/x/other.mjs\"\n      ]\n    },\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"exposure\": \"direct\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"node\",\n      \"args\": []\n    },\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"exposure\": \"direct\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"node\",\n      \"args\": [\n        1\n      ]\n    },\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"exposure\": \"direct\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"a\",\n        \"b\"\n      ]\n    },\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"exposure\": \"direct\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"other\"\n    },\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"exposure\": \"direct\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": 4\n    },\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"exposure\": \"direct\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"args\": []\n    },\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"exposure\": \"direct\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": [\n      1\n    ],\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"exposure\": \"direct\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": \"text\",\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"exposure\": \"direct\"\n    }\n  }\n}\n", 0o644)]
    ]
  for ops in foreign {
    let _ = play(c, ops, [["mail", "check"], ["mail", "install"], ["mail", "remove"]])?
  }
  Ok()
}

proc mail_remove_only_retired_entries_drops_empty_servers(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put(".claude.json", "{\n  \"x\": 1,\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"cci\"\n    }\n  },\n  \"y\": 2\n}\n", 0o644)]
  let _ = play(c, ops, [["mail", "remove"], ["mail", "remove"]])?
  Ok()
}

proc mail_switches_select_the_harnesses(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let claude: List[Bool] = [true, false, false]
  let pi: List[Bool] = [false, true, false]
  for index in range(claude.len()) {
    let _ = play(c, [], [["mail", "check"], ["mail", "install"], ["mail", "check"], ["mail", "remove"]], claude: claude[index], pi: pi[index])?
  }
  Ok()
}

proc mail_xfx_profile_registration(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let foreign = put(".fx/profiles/interactive/mcp.json", "{\n  \"mcp\": {\n    \"other\": {\n      \"command\": \"other\",\n      \"args\": []\n    }\n  }\n}\n", 0o644)
  let outcomes = play(c, [foreign], [["mail", "check"], ["mail", "install"], ["mail", "check"], ["mail", "install"], ["mail", "remove"]], claude: false, pi: false, xfx: true)?
  exits("xfx", outcomes, [1, 0, 0, 0, 0])?
  xp.has("registered", outcomes[1].out, "registered agent-mail MCP server for XFX")?
  xp.same("second install", outcomes[3].out, "")
  let off = play(c, [], [["mail", "check"], ["mail", "install"]], claude: false, pi: false, xfx: false)?
  exits("off", off, [0, 0])?
  let conflict_entry = [put(".fx/profiles/interactive/mcp.json", "{\n  \"mcp\": {\n    \"agent-mail\": {\n      \"command\": \"someone-elses-mail\",\n      \"args\": [\n        \"serve\"\n      ]\n    }\n  }\n}\n", 0o644)]
  let conflict = play(c, conflict_entry, [["mail", "check"], ["mail", "install"]], claude: false, pi: false, xfx: true)?
  exits("conflict", conflict, [1, 1])?
  Ok()
}

proc mail_malformed_and_misshapen_configurations(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let texts: List[Str] = [
      "",
      "{",
      "{nope}",
      "[]",
      "3",
      "null",
      "{\"mcpServers\": []}",
      "{\"mcpServers\": null}",
      "{\"mcpServers\": 1}",
      "{'a': 1}",
      "{\"a\": 1,}",
      "{\"mcpServers\": {\"agent-mail\": }}",
      "{\"a\": 1} {",
      "{\"mcpServers\": {\"agent-mail\": {\"command\": \"x\",}}}"
    ]
  let targets: List[Str] = [".claude.json", ".pi/agent/mcp.json"]
  for text in texts {
    for target in targets {
      let outcomes = play(c, [put(target, text)], [["mail", "check"], ["mail", "install"], ["mail", "remove"]])?
      xp.same_int("malformed", outcomes[1].code, 1)?
    }
  }
  Ok()
}

proc mail_byte_order_marks_are_accepted_in_configurations(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put(".claude.json", "\u{feff}{\"mcpServers\": {\"other\": {}}}", 0o644), put(".pi/agent/mcp.json", "\u{feff}{}", 0o644)]
  let _ = play(c, ops, [["mail", "check"], ["mail", "install"], ["mail", "check"], ["mail", "remove"]])?
  Ok()
}

proc mail_symlinked_and_unreadable_configurations_are_refused(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
    [put("elsewhere.json", "{}", 0o644), link(".claude.json", "<HOME>/elsewhere.json")],
    [put("elsewhere.json", "{}", 0o644), link(".pi/agent/mcp.json", "<HOME>/elsewhere.json")],
    [put("elsewhere.json", "{}", 0o644), link(".config/opencode/opencode.jsonc", "<HOME>/elsewhere.json")],
    [folder(".claude.json")],
  ]
  for ops in variants {
    let outcomes = play(c, ops, [["mail", "check"], ["mail", "install"], ["mail", "remove"]])?
    xp.same_int("refused", outcomes[1].code, 1)?
  }
  Ok()
}

proc mail_removes_only_launchers_that_belong_to_intercom(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put(".local/bin/claude-intercom-mcp", "#!/bin/sh\nexec node \"/x/agent-intercom-claude/dist/claude-server.mjs\" \"\x24@\"\n", 0o755), put(".local/bin/claude-intercom-hook", "// agent-intercom hook\n", 0o755), put(".local/bin/claude-intercom-worker", "plain claude-intercom text\n", 0o644), put(".local/bin/cci", "#!/bin/sh\necho mine\n", 0o755), put(".local/bin/codex-intercom-mcp", "codex-server.mjs and codex-intercom\n", 0o644), binary(".local/bin/coi", 0o644), folder(".local/bin/codex-intercom-bridge"), link(".local/bin/ccim", "<HOME>/.local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs"), put(".local/bin/unrelated", "keep\n", 0o644)]
  let outcomes = play(c, ops, [["mail", "install"], ["mail", "check"], ["mail", "remove"]])?
  xp.has("kept", outcomes[0].err, "keeping unrecognized launcher")
}

proc mail_launcher_links(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [link(".local/bin/cci", "/usr/bin/true"), link(".local/bin/ccim", "dangling-agent-intercom"), link(".local/bin/coi", "/nonexistent-target"), put("note.txt", "claude-intercom\n", 0o644), link(".local/bin/codex-intercom-bridge", "<HOME>/note.txt")]
  let _ = play(c, ops, [["mail", "check"], ["mail", "install"], ["mail", "check"]])?
  Ok()
}

proc mail_migration_retires_the_whole_intercom_installation(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let outcomes = play(c, [put(".local/share/agent-intercom/agent-intercom-claude/package.json", "{\"name\": \"@dataforxyz/agent-intercom-claude\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs", "// companion\n", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/package.json", "{\"name\": \"@dataforxyz/agent-intercom-codex\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/dist/claude-server.mjs", "// companion\n", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/.usr-companion.json", "{\"companion\": \"agent-intercom-claude\", \"pin\": {}, \"files\": {}}", 0o644), put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"<HOME>/.local/bin/claude-intercom-mcp\",\n      \"args\": []\n    }\n  }\n}\n", 0o644), put(".local/bin/claude-intercom-mcp", "#!/bin/sh\nexec node \"<HOME>/.local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs\" \"\x24@\"\n", 0o755), link(".local/bin/ccim", "<HOME>/.local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs"), put(".local/bin/claude-intercom-hook", "#!/usr/bin/env node\n// agent-intercom hook\n", 0o755), put(".pi/agent/intercom/config.json", "{\n  \"brokerCommand\": \"node\",\n  \"brokerArgs\": [],\n  \"inboundTrigger\": \"never\",\n  \"confirmSend\": true,\n  \"usrBrokerProfile\": \"headless-usr\"\n}\n", 0o644), put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": [\n    \"<HOME>/.local/share/agent-intercom/agent-intercom-opencode\"\n  ]\n}\n", 0o644)], [["mail", "check"], ["mail", "install"], ["mail", "check"]])?
  exits("migration", outcomes, [1, 0, 0])?
  xp.has("plugin", outcomes[1].out, "removed retired OpenCode Intercom plugin registration")
}

proc mail_remove_retires_the_installation_too(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  exits("remove", play(c, [put(".local/share/agent-intercom/agent-intercom-claude/package.json", "{\"name\": \"@dataforxyz/agent-intercom-claude\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs", "// companion\n", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/package.json", "{\"name\": \"@dataforxyz/agent-intercom-codex\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/dist/claude-server.mjs", "// companion\n", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/.usr-companion.json", "{\"companion\": \"agent-intercom-claude\", \"pin\": {}, \"files\": {}}", 0o644), put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"<HOME>/.local/bin/claude-intercom-mcp\",\n      \"args\": []\n    }\n  }\n}\n", 0o644), put(".local/bin/claude-intercom-mcp", "#!/bin/sh\nexec node \"<HOME>/.local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs\" \"\x24@\"\n", 0o755), link(".local/bin/ccim", "<HOME>/.local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs"), put(".local/bin/claude-intercom-hook", "#!/usr/bin/env node\n// agent-intercom hook\n", 0o755), put(".pi/agent/intercom/config.json", "{\n  \"brokerCommand\": \"node\",\n  \"brokerArgs\": [],\n  \"inboundTrigger\": \"never\",\n  \"confirmSend\": true,\n  \"usrBrokerProfile\": \"headless-usr\"\n}\n", 0o644), put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": [\n    \"<HOME>/.local/share/agent-intercom/agent-intercom-opencode\"\n  ]\n}\n", 0o644)], [["mail", "remove"], ["mail", "check"]])?, [0, 1])
}

proc mail_install_trees_with_receipts_manifests_and_foreign_contents(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put(".local/share/agent-intercom/agent-intercom-claude/package.json", "{\"name\": \"@dataforxyz/agent-intercom-claude\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs", "// companion\n", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/package.json", "{\"name\": \"@dataforxyz/agent-intercom-codex\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/dist/claude-server.mjs", "// companion\n", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/.usr-companion.json", "{\"companion\": \"agent-intercom-claude\", \"pin\": {}, \"files\": {}}", 0o644), put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"<HOME>/.local/bin/claude-intercom-mcp\",\n      \"args\": []\n    }\n  }\n}\n", 0o644), put(".local/bin/claude-intercom-mcp", "#!/bin/sh\nexec node \"<HOME>/.local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs\" \"\x24@\"\n", 0o755), link(".local/bin/ccim", "<HOME>/.local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs"), put(".local/bin/claude-intercom-hook", "#!/usr/bin/env node\n// agent-intercom hook\n", 0o755), put(".pi/agent/intercom/config.json", "{\n  \"brokerCommand\": \"node\",\n  \"brokerArgs\": [],\n  \"inboundTrigger\": \"never\",\n  \"confirmSend\": true,\n  \"usrBrokerProfile\": \"headless-usr\"\n}\n", 0o644), put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": [\n    \"<HOME>/.local/share/agent-intercom/agent-intercom-opencode\"\n  ]\n}\n", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/package.json", "{not json", 0o644), put(".local/share/agent-intercom/agent-intercom-opencode/package.json", "{\"name\": \"@dataforxyz/other\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/.usr-companion.json", "{\"companion\": \"someone\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/package.json", "{\"name\": \"@dataforxyz/agent-intercom-claude\"}", 0o644), put(".local/share/agent-intercom/notes/keep.txt", "keep\n", 0o644), put(".local/share/agent-intercom/loose.txt", "loose\n", 0o644), link(".local/share/agent-intercom/agent-intercom-claude/dist/loop", ".."), put(".local/share/agent-intercom/agent-intercom-claude/dist/deep/a/b.txt", "x", 0o644)]
  let _ = play(c, ops, [["mail", "install"], ["mail", "check"], ["mail", "install"]])?
  Ok()
}

proc mail_install_removes_trees_by_receipt_alone(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put(".local/share/agent-intercom/agent-intercom-claude/.usr-companion.json", "{\"companion\": \"agent-intercom-claude\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/sub/file", "x", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/.usr-companion.json", "{\"companion\": \"agent-intercom-codex\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/sub/file", "x", 0o644), put(".local/share/agent-intercom/agent-intercom-opencode/.usr-companion.json", "{\"companion\": \"agent-intercom-opencode\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-opencode/sub/file", "x", 0o644)]
  let outcomes = play(c, ops, [["mail", "install"], ["mail", "check"]])?
  xp.same_int("check", outcomes[1].code, 0)
}

proc mail_install_install_root_oddities(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
    [folder("elsewhere"), link(".local/share/agent-intercom", "<HOME>/elsewhere")],
    [folder("elsewhere"), link(".local/share/agent-intercom/agent-intercom-claude", "<HOME>/elsewhere")],
    [put(".local/share/agent-intercom/agent-intercom-claude", "file", 0o644)],
    [put(".local/share/agent-intercom", "file", 0o644)],
    [folder(".local/share/agent-intercom")],
  ]
  for ops in variants {
    let _ = play(c, ops, [["mail", "check"], ["mail", "install"], ["mail", "check"]])?
  }
  Ok()
}

proc mail_pi_broker_state_and_foreign_contents(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
    [put(".local/share/agent-intercom/agent-intercom-claude/package.json", "{\"name\": \"@dataforxyz/agent-intercom-claude\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs", "// companion\n", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/package.json", "{\"name\": \"@dataforxyz/agent-intercom-codex\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/dist/claude-server.mjs", "// companion\n", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/.usr-companion.json", "{\"companion\": \"agent-intercom-claude\", \"pin\": {}, \"files\": {}}", 0o644), put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"<HOME>/.local/bin/claude-intercom-mcp\",\n      \"args\": []\n    }\n  }\n}\n", 0o644), put(".local/bin/claude-intercom-mcp", "#!/bin/sh\nexec node \"<HOME>/.local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs\" \"\x24@\"\n", 0o755), link(".local/bin/ccim", "<HOME>/.local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs"), put(".local/bin/claude-intercom-hook", "#!/usr/bin/env node\n// agent-intercom hook\n", 0o755), put(".pi/agent/intercom/config.json", "{\n  \"brokerCommand\": \"node\",\n  \"brokerArgs\": [],\n  \"inboundTrigger\": \"never\",\n  \"confirmSend\": true,\n  \"usrBrokerProfile\": \"headless-usr\"\n}\n", 0o644), put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": [\n    \"<HOME>/.local/share/agent-intercom/agent-intercom-opencode\"\n  ]\n}\n", 0o644), put(".pi/agent/intercom/broker-access.json", "{}", 0o644), put(".pi/agent/intercom/broker-admin.json", "{}", 0o644), put(".pi/agent/intercom/inbox/0000000000000000000000000000000000000000000000000000000000000000.json", "{}", 0o644), put(".pi/agent/intercom/outbox/0000000000000000000000000000000000000000000000000000000000000000.json", "{}", 0o644), folder(".pi/agent/intercom/opencode-control")],
    [put(".local/share/agent-intercom/agent-intercom-claude/package.json", "{\"name\": \"@dataforxyz/agent-intercom-claude\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs", "// companion\n", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/package.json", "{\"name\": \"@dataforxyz/agent-intercom-codex\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/dist/claude-server.mjs", "// companion\n", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/.usr-companion.json", "{\"companion\": \"agent-intercom-claude\", \"pin\": {}, \"files\": {}}", 0o644), put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"<HOME>/.local/bin/claude-intercom-mcp\",\n      \"args\": []\n    }\n  }\n}\n", 0o644), put(".local/bin/claude-intercom-mcp", "#!/bin/sh\nexec node \"<HOME>/.local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs\" \"\x24@\"\n", 0o755), link(".local/bin/ccim", "<HOME>/.local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs"), put(".local/bin/claude-intercom-hook", "#!/usr/bin/env node\n// agent-intercom hook\n", 0o755), put(".pi/agent/intercom/config.json", "{\n  \"brokerCommand\": \"node\",\n  \"brokerArgs\": [],\n  \"inboundTrigger\": \"never\",\n  \"confirmSend\": true,\n  \"usrBrokerProfile\": \"headless-usr\"\n}\n", 0o644), put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": [\n    \"<HOME>/.local/share/agent-intercom/agent-intercom-opencode\"\n  ]\n}\n", 0o644), put(".pi/agent/intercom/inbox/notes.txt", "mine\n", 0o644), folder(".pi/agent/intercom/broker-access.json"), put(".pi/agent/intercom/other.txt", "mine\n", 0o644), put(".pi/agent/intercom/outbox/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA.json", "{}", 0o644), folder(".pi/agent/intercom/opencode-control/sub"), link(".pi/agent/intercom/broker-admin.json", "config.json")],
  ]
  for ops in variants {
    let _ = play(c, ops, [["mail", "install"], ["mail", "check"], ["mail", "remove"]])?
  }
  Ok()
}

proc mail_pi_socket_state_is_removed(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put(".local/share/agent-intercom/agent-intercom-claude/package.json", "{\"name\": \"@dataforxyz/agent-intercom-claude\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs", "// companion\n", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/package.json", "{\"name\": \"@dataforxyz/agent-intercom-codex\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/dist/claude-server.mjs", "// companion\n", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/.usr-companion.json", "{\"companion\": \"agent-intercom-claude\", \"pin\": {}, \"files\": {}}", 0o644), put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"<HOME>/.local/bin/claude-intercom-mcp\",\n      \"args\": []\n    }\n  }\n}\n", 0o644), put(".local/bin/claude-intercom-mcp", "#!/bin/sh\nexec node \"<HOME>/.local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs\" \"\x24@\"\n", 0o755), link(".local/bin/ccim", "<HOME>/.local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs"), put(".local/bin/claude-intercom-hook", "#!/usr/bin/env node\n// agent-intercom hook\n", 0o755), put(".pi/agent/intercom/config.json", "{\n  \"brokerCommand\": \"node\",\n  \"brokerArgs\": [],\n  \"inboundTrigger\": \"never\",\n  \"confirmSend\": true,\n  \"usrBrokerProfile\": \"headless-usr\"\n}\n", 0o644), put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": [\n    \"<HOME>/.local/share/agent-intercom/agent-intercom-opencode\"\n  ]\n}\n", 0o644), socket(".pi/agent/intercom/remote-gateway.sock"), put(".pi/agent/intercom/inbox", "a file, not a directory", 0o644)]
  let outcomes = play(c, ops, [["mail", "install"], ["mail", "check"]])?
  xp.same_int("check", outcomes[1].code, 1)
}

proc mail_pi_configuration_variants(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let texts: List[Str] = [
      "{}",
      "[]",
      "{nope",
      "{\"brokerArgs\": []}",
      "{\"other\": 1}",
      "",
      "{\"usrBrokerProfile\": null}"
    ]
  for text in texts {
    let _ = play(c, [put(".pi/agent/intercom/config.json", text)], [["mail", "install"], ["mail", "check"], ["mail", "remove"]])?
  }
  let variants: List[List[Op]] = [
    [folder(".pi/agent/intercom/config.json")],
    [put("elsewhere.json", "{}", 0o644), link(".pi/agent/intercom/config.json", "<HOME>/elsewhere.json")],
    [folder("elsewhere"), link(".pi/agent/intercom", "<HOME>/elsewhere")],
    [put(".pi/agent/intercom", "file", 0o644)],
  ]
  for ops in variants {
    let _ = play(c, ops, [["mail", "install"], ["mail", "check"], ["mail", "remove"]])?
  }
  Ok()
}

proc mail_legacy_opencode_plugin_registration(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
      [put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": [\n    \"<HOME>/.local/share/agent-intercom/agent-intercom-opencode\"\n  ]\n}\n", 0o640)],
      [put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": [\n    \"<HOME>/.local/share/agent-intercom/agent-intercom-opencode/dist/x.mjs\",\n    \"/opt/custom-plugin.mjs\"\n  ]\n}\n", 0o640)],
      [put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": [\n    \"<HOME>/.local/share/agent-intercom/agent-intercom-opencode/dist/x.js\"\n  ]\n}\n", 0o640)],
      [put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": [\n    \"<HOME>/.local/share/agent-intercom/agent-intercom-opencode/sub/x.mjs\"\n  ]\n}\n", 0o640)],
      [put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": [\n    \"<HOME>/.local/share/agent-intercom/agent-intercom-opencode\"\n  ],\n  \"theme\": \"dark\"\n}\n", 0o640)],
      [put(".config/opencode/opencode.jsonc", "{\n  \"plugins\": [\n    \"<HOME>/.local/share/agent-intercom/agent-intercom-opencode\"\n  ]\n}\n", 0o640)],
      [put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://other\",\n  \"plugins\": [\n    \"<HOME>/.local/share/agent-intercom/agent-intercom-opencode\"\n  ]\n}\n", 0o640)],
      [put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": []\n}\n", 0o640)],
      [put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\"\n}\n", 0o640)],
      [put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": \"x\"\n}\n", 0o640)],
      [put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": [\n    1\n  ]\n}\n", 0o640)],
      [put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": {}\n}\n", 0o640)],
      [put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": [\n    null\n  ]\n}\n", 0o640)],
      [put(".config/opencode/opencode.jsonc", "{\n  \"plugins\": [\n    \"<HOME>/.local/share/agent-intercom/agent-intercom-opencode\",\n    \"z\",\n    \"<HOME>/.local/share/agent-intercom/agent-intercom-opencode\"\n  ],\n  \"\x24schema\": \"https://opencode.ai/config.json\"\n}\n", 0o640)],
      [put(".config/opencode/opencode.jsonc", "[]\n", 0o640)],
      [put(".config/opencode/opencode.jsonc", "{}\n", 0o640)]
    ]
  for ops in variants {
    let _ = play(c, ops, [["mail", "install"], ["mail", "check"], ["mail", "remove"]])?
  }
  Ok()
}

proc mail_legacy_opencode_configuration_failures(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let texts: List[Str] = [
      "",
      "{",
      "// c\n{}",
      "{\"plugins\": [}"
    ]
  for text in texts {
    let _ = play(c, [put(".config/opencode/opencode.jsonc", text)], [["mail", "install"], ["mail", "remove"]])?
  }
  Ok()
}

proc mail_environment_must_be_absolute(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let names: List[Str] = ["HOME", "HOME", "XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CONFIG_HOME"]
  let values: List[Str] = ["relative/home", "", "relative", "relative", "", ""]
  for index in range(names.len()) {
    let settings: Map[Str] = {}
    let changed = settings.set(names[index], values[index])
    let unchecked: List[Str] = if names[index] == "HOME" { ["HOME"] } else { [] }
    let outcomes = play(c, [], [["mail", "check"], ["mail", "install"], ["mail", "remove"]], variables: changed, unchecked: unchecked)?
    xp.expect([item for item in codes(outcomes) if item != 0].len() > 0, f"{names[index]}={values[index]} was accepted")?
  }
  Ok()
}

proc mail_environment_overrides_relocate_the_data_and_config_roots(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put("data/agent-intercom/agent-intercom-claude/.usr-companion.json", "{\"companion\": \"agent-intercom-claude\"}", 0o644), put("conf/agent-mail/host.json", "{}", 0o644), put("conf/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": [\n    \"<HOME>/data/agent-intercom/agent-intercom-opencode\"\n  ]\n}\n", 0o644)]
  let settings: Map[Str] = {XDG_DATA_HOME: "<HOME>/data", XDG_CONFIG_HOME: "<HOME>/conf"}
  let _ = play(c, ops, [["mail", "install"], ["mail", "check"]], variables: settings)?
  Ok()
}

proc mail_home_with_extra_slashes_is_normalized(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let settings: Map[Str] = {HOME: "<HOME>//", XDG_DATA_HOME: "<HOME>/./.local//share/"}
  let _ = play(c, [put(".local/share/agent-intercom/agent-intercom-claude/package.json", "{\"name\": \"@dataforxyz/agent-intercom-claude\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs", "// companion\n", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/package.json", "{\"name\": \"@dataforxyz/agent-intercom-codex\"}", 0o644), put(".local/share/agent-intercom/agent-intercom-codex/dist/claude-server.mjs", "// companion\n", 0o644), put(".local/share/agent-intercom/agent-intercom-claude/.usr-companion.json", "{\"companion\": \"agent-intercom-claude\", \"pin\": {}, \"files\": {}}", 0o644), put(".claude.json", "{\n  \"mcpServers\": {\n    \"claude-intercom\": {\n      \"command\": \"<HOME>/.local/bin/claude-intercom-mcp\",\n      \"args\": []\n    }\n  }\n}\n", 0o644), put(".local/bin/claude-intercom-mcp", "#!/bin/sh\nexec node \"<HOME>/.local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs\" \"\x24@\"\n", 0o755), link(".local/bin/ccim", "<HOME>/.local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs"), put(".local/bin/claude-intercom-hook", "#!/usr/bin/env node\n// agent-intercom hook\n", 0o755), put(".pi/agent/intercom/config.json", "{\n  \"brokerCommand\": \"node\",\n  \"brokerArgs\": [],\n  \"inboundTrigger\": \"never\",\n  \"confirmSend\": true,\n  \"usrBrokerProfile\": \"headless-usr\"\n}\n", 0o644), put(".config/opencode/opencode.jsonc", "{\n  \"\x24schema\": \"https://opencode.ai/config.json\",\n  \"plugins\": [\n    \"<HOME>/.local/share/agent-intercom/agent-intercom-opencode\"\n  ]\n}\n", 0o644)], [["mail", "install"], ["mail", "check"]], variables: settings)?
  Ok()
}

proc mail_check_failure_modes(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
    [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644)],
    [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"exposure\": \"direct\"\n    }\n  }\n}\n", 0o644), put(".local/bin/cci", "agent-intercom\n", 0o644)],
    [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"exposure\": \"direct\"\n    }\n  }\n}\n", 0o644), folder(".local/share/agent-intercom")],
    [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"exposure\": \"direct\"\n    }\n  }\n}\n", 0o644), folder(".pi/agent/intercom")],
    [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"exposure\": \"direct\"\n    }\n  }\n}\n", 0o644), put(".local/bin/cci", "mine\n", 0o644)],
    [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    },\n    \"claude-intercom\": {\n      \"command\": \"cci\"\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"exposure\": \"direct\"\n    }\n  }\n}\n", 0o644)],
    [put(".claude.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"type\": \"stdio\",\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"agent-mail\": {\n      \"command\": \"agent-mail\",\n      \"args\": [\n        \"mcp\"\n      ],\n      \"exposure\": \"direct\"\n    }\n  }\n}\n", 0o644)],
  ]
  let expected: List[Int] = [1, 1, 1, 1, 0, 1, 0]
  for index in range(variants.len()) {
    let outcomes = play(c, variants[index], [["mail", "check"]])?
    xp.same_int(f"variant {index}", outcomes[0].code, expected[index])?
  }
  Ok()
}

proc workers_install_check_plan_and_remove_cycle(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")]
  for helper in WORKER_HELPERS {
    let outcomes = play(c, ops, [[helper, "check", "--core"], [helper, "plan", "--core"], [helper, "plan"], [helper, "check"], [helper, "install", "--core"], [helper, "check", "--core"], [helper, "plan", "--core"], [helper, "check"], [helper, "install"], [helper, "plan"], [helper, "check"], [helper, "install"], [helper, "remove"], [helper, "remove"], [helper, "check", "--core"]], service: "", checkout: true, bridge: true)?
    exits(helper, outcomes, [1, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 1])?
    xp.has(helper, outcomes[4].out, "sync: registered " + BRIDGE + " for " + (if helper == "claude" { "Claude Code" } else { "Pi" }))?
    xp.has(helper, outcomes[2].out, "OFFLINE: link vendored Pi SDK and extensions")?
    xp.same(helper, outcomes[10].out, "ok: " + BRIDGE + " MCP and dependency current\n")?
    xp.has(helper, outcomes[12].out, "sync: unregistered " + BRIDGE)?
    xp.same(helper, outcomes[13].out, "")?
  }
  Ok()
}

proc workers_refuse_a_missing_runtime(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  for helper in WORKER_HELPERS {
    let outcomes = play(c, [put("bin/node", "#!/bin/sh\n", 0o755)], [[helper, "install"], [helper, "install", "--core"]], service: "", checkout: true, bridge: true)?
    exits(helper, outcomes, [1, 0])?
    xp.has(helper, outcomes[0].err, "Pi runtime is not installed; run sh sync tools pi")?
  }
  Ok()
}

proc workers_refuse_a_missing_node(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  for helper in WORKER_HELPERS {
    let outcomes = play(c, [runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")], [[helper, "plan"], [helper, "install"], [helper, "install", "--core"], [helper, "check", "--core"]], service: "", checkout: true, bridge: true)?
    exits(helper, outcomes, [0, 1, 1, 1])?
    xp.has(helper, outcomes[1].err, "Node.js is missing")?
  }
  Ok()
}

proc workers_disabled_bridge_reports_and_unregisters(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let labels: List[Str] = ["clean", "registered", "legacy only", "owner only", "null entries"]
  let claude: List[List[Op]] = [
      [],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    },\n    \"keep\": {\n      \"command\": \"keep\"\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    },\n    \"keep\": {\n      \"command\": \"keep\"\n    }\n  }\n}\n", 0o644)],
      [put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": null,\n    \"pi-subagent-bridge\": null,\n    \"keep\": {\n      \"command\": \"keep\"\n    }\n  }\n}\n", 0o644)]
    ]
  let pi: List[List[Op]] = [
      [],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    },\n    \"keep\": {\n      \"command\": \"keep\"\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    },\n    \"keep\": {\n      \"command\": \"keep\"\n    }\n  }\n}\n", 0o644)],
      [put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": null,\n    \"pi-subagent-bridge\": null,\n    \"keep\": {\n      \"command\": \"keep\"\n    }\n  }\n}\n", 0o644)]
    ]
  let pending: List[Bool] = [false, true, true, true, false]
  for helper in WORKER_HELPERS {
    let variants = if helper == "claude" { claude } else { pi }
    for index in range(labels.len()) {
      let label = f"{helper} {labels[index]}"
      let outcomes = play(c, variants[index], [[helper, "plan"], [helper, "check"], [helper, "install"], [helper, "check"], [helper, "remove"]], service: "", checkout: true, bridge: false)?
      exits(label, outcomes, if pending[index] { [0, 1, 0, 0, 0] } else { [0, 0, 0, 0, 0] })?
      let reported = "MCP: unregister disabled " + BRIDGE + "\n" in outcomes[0].out
      xp.expect(reported == pending[index], f"{label}: the plan did not report the unregistration correctly")?
    }
  }
  Ok()
}

proc workers_migrate_an_owned_legacy_registration(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let claude: List[List[Op]] = [
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"theme\": \"dark\",\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<HOME>/old/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<HOME>/usr/tools/pi-subagent-bridge/src/server.ts\"\n      ]\n    },\n    \"keep\": {\n      \"command\": \"keep\"\n    }\n  }\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"theme\": \"dark\",\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<HOME>/old/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    },\n    \"pi-subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<HOME>/old/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<HOME>/usr/tools/pi-subagent-bridge/src/server.ts\"\n      ]\n    },\n    \"keep\": {\n      \"command\": \"keep\"\n    }\n  }\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"theme\": \"dark\",\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<HOME>/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    },\n    \"pi-subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<HOME>/old/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<HOME>/usr/tools/pi-subagent-bridge/src/server.ts\"\n      ]\n    },\n    \"keep\": {\n      \"command\": \"keep\"\n    }\n  }\n}\n", 0o644)]
    ]
  let pi: List[List[Op]] = [
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"theme\": \"dark\",\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": {\n      \"command\": \"<HOME>/old/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<HOME>/usr/tools/pi-subagent-bridge/src/server.ts\"\n      ]\n    },\n    \"keep\": {\n      \"command\": \"keep\"\n    }\n  }\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"theme\": \"dark\",\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"<HOME>/old/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    },\n    \"pi-subagent-bridge\": {\n      \"command\": \"<HOME>/old/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<HOME>/usr/tools/pi-subagent-bridge/src/server.ts\"\n      ]\n    },\n    \"keep\": {\n      \"command\": \"keep\"\n    }\n  }\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"theme\": \"dark\",\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"<HOME>/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    },\n    \"pi-subagent-bridge\": {\n      \"command\": \"<HOME>/old/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<HOME>/usr/tools/pi-subagent-bridge/src/server.ts\"\n      ]\n    },\n    \"keep\": {\n      \"command\": \"keep\"\n    }\n  }\n}\n", 0o644)]
    ]
  for helper in WORKER_HELPERS {
    let variants = if helper == "claude" { claude } else { pi }
    for ops in variants {
      let outcomes = play(c, ops, [[helper, "check", "--core"], [helper, "plan", "--core"], [helper, "install", "--core"], [helper, "check", "--core"], [helper, "install", "--core"]], service: "", checkout: true, bridge: true)?
      exits(helper, outcomes, [1, 0, 0, 0, 0])?
      xp.has(helper, outcomes[1].out, "MCP: migrate owned " + LEGACY + " to " + BRIDGE)?
    }
  }
  Ok()
}

proc workers_leave_foreign_registrations_alone(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let claude: List[List[Op]] = [
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"other\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": {\n      \"command\": \"other\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {}\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": {}\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": []\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": []\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": \"text\"\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": \"text\"\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": 0\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": 0\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": false\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": false\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/elsewhere/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/elsewhere/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"relative/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"relative/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/x/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/x/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)]
    ]
  let pi: List[List[Op]] = [
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"other\"\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": {\n      \"command\": \"other\"\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {}\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": {}\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": []\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": []\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": \"text\"\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": \"text\"\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": 0\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": 0\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": false\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": false\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/elsewhere/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/elsewhere/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"relative/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"relative/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/x/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"pi-subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/x/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)]
    ]
  for helper in WORKER_HELPERS {
    let variants = if helper == "claude" { claude } else { pi }
    for ops in variants {
      exits(helper, play(c, ops, [[helper, "check", "--core"], [helper, "install", "--core"], [helper, "remove"]], service: "", checkout: true, bridge: true)?, [1, 1, 1])?
      exits(helper, play(c, ops, [[helper, "plan"], [helper, "install"]], service: "", checkout: true, bridge: false)?, [1, 1])?
    }
  }
  Ok()
}

proc workers_recognize_owned_entries(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let claude: List[List[Op]] = [
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"/opt/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"env\": {}\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"env\": 0\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"env\": {\n        \"A\": \"1\"\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"env\": \"x\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"extra\": 1\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<HOME>/usr/tools/pi-subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/Users/home/usr/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--other\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\",\n        \"x\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": \"--experimental-strip-types\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": 7,\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": [\n        \"node\"\n      ],\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"bash\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\"\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        3\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"sse\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": null,\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"/opt/node/\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".claude.json", "{\"mcpServers\": {\"subagent-bridge\": {\"type\": \"stdio\", \"command\": \"<LAUNCHER>\", \"args\": [\"mcp\"]}}}\n", 0o644)],
      [put(".claude.json", "{\"mcpServers\": {\"subagent-bridge\": {\"type\": \"stdio\", \"command\": \"/Users/home/usr/dotfiles/base/.local/bin/subagent-bridge\", \"args\": [\"mcp\"]}}}\n", 0o644)],
      [put(".claude.json", "{\"mcpServers\": {\"subagent-bridge\": {\"type\": \"stdio\", \"command\": \"/opt/custom/dotfiles/base/.local/bin/subagent-bridge\", \"args\": [\"mcp\"]}}}\n", 0o644)],
      [put(".claude.json", "{\"mcpServers\": {\"subagent-bridge\": {\"type\": \"stdio\", \"command\": \"subagent-bridge\", \"args\": [\"mcp\"]}}}\n", 0o644)],
      [put(".claude.json", "{\"mcpServers\": {\"subagent-bridge\": {\"type\": \"stdio\", \"command\": \"<LAUNCHER>\", \"args\": [\"mcp\", \"--repo\"]}}}\n", 0o644)],
      [put(".claude.json", "{\"mcpServers\": {\"subagent-bridge\": {\"type\": \"stdio\", \"command\": \"<LAUNCHER>\", \"args\": [\"owner\"]}}}\n", 0o644)],
      [put(".claude.json", "{\"mcpServers\": {\"subagent-bridge\": {\"type\": \"stdio\", \"command\": \"<LAUNCHER>\", \"args\": [\"mcp\"], \"env\": {\"A\": \"1\"}}}}\n", 0o644)]
    ]
  let pi: List[List[Op]] = [
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"/opt/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"env\": {}\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"env\": 0\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"env\": {\n        \"A\": \"1\"\n      }\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"env\": \"x\"\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"extra\": 1\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<HOME>/usr/tools/pi-subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/Users/home/usr/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--other\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\",\n        \"x\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": \"--experimental-strip-types\"\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": 7,\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": [\n        \"node\"\n      ],\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"bash\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\"\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        3\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"type\": \"sse\"\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"type\": null\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"type\": \"stdio\"\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"/opt/node/\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\"mcpServers\": {\"subagent-bridge\": {\"command\": \"<LAUNCHER>\", \"args\": [\"mcp\"]}}}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\"mcpServers\": {\"subagent-bridge\": {\"command\": \"/Users/home/usr/dotfiles/base/.local/bin/subagent-bridge\", \"args\": [\"mcp\"]}}}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\"mcpServers\": {\"subagent-bridge\": {\"command\": \"/opt/custom/dotfiles/base/.local/bin/subagent-bridge\", \"args\": [\"mcp\"]}}}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\"mcpServers\": {\"subagent-bridge\": {\"command\": \"subagent-bridge\", \"args\": [\"mcp\"]}}}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\"mcpServers\": {\"subagent-bridge\": {\"command\": \"<LAUNCHER>\", \"args\": [\"mcp\", \"--repo\"]}}}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\"mcpServers\": {\"subagent-bridge\": {\"command\": \"<LAUNCHER>\", \"args\": [\"owner\"]}}}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\"mcpServers\": {\"subagent-bridge\": {\"command\": \"<LAUNCHER>\", \"args\": [\"mcp\"], \"env\": {\"A\": \"1\"}}}}\n", 0o644)]
    ]
  for helper in WORKER_HELPERS {
    let variants = if helper == "claude" { claude } else { pi }
    for ops in variants {
      let _ = play(c, ops, [[helper, "remove"]], service: "", checkout: true, bridge: true)?
    }
  }
  Ok()
}

proc workers_record_ownership_of_a_current_registration(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let claude: List[List[Op]] = [
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<LAUNCHER>\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<LAUNCHER>\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<LAUNCHER>\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"zz\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<LAUNCHER>\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"mcp\\\"],\\\"command\\\":\\\"<LAUNCHER>\\\",\\\"type\\\":\\\"stdio\\\"}</FP>\"\n}\n", 0o644)]
    ]
  let pi: List[List[Op]] = [
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"<LAUNCHER>\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"<LAUNCHER>\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"<LAUNCHER>\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"zz\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"<LAUNCHER>\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"mcp\\\"],\\\"command\\\":\\\"<LAUNCHER>\\\"}</FP>\"\n}\n", 0o644)]
    ]
  for helper in WORKER_HELPERS {
    let variants = if helper == "claude" { claude } else { pi }
    for index in range(variants.len()) {
      let outcomes = play(c, variants[index], [[helper, "check", "--core"], [helper, "plan", "--core"], [helper, "install", "--core"], [helper, "check", "--core"]], service: "", checkout: true, bridge: true)?
      xp.same_int(f"{helper} {index}", outcomes[0].code, if index == 3 { 0 } else { 1 })?
    }
  }
  Ok()
}

proc workers_replace_owned_entries_that_differ_from_the_desired_one(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let claude: List[List[Op]] = [
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<HOME>/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"env\": {}\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<SERVER>\\\"],\\\"command\\\":\\\"<HOME>/bin/node\\\",\\\"env\\\":{},\\\"type\\\":\\\"stdio\\\"}</FP>\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<HOME>/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"env\": 0\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<SERVER>\\\"],\\\"command\\\":\\\"<HOME>/bin/node\\\",\\\"env\\\":0,\\\"type\\\":\\\"stdio\\\"}</FP>\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<HOME>/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"env\": null\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<SERVER>\\\"],\\\"command\\\":\\\"<HOME>/bin/node\\\",\\\"env\\\":null,\\\"type\\\":\\\"stdio\\\"}</FP>\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"/old/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<SERVER>\\\"],\\\"command\\\":\\\"/old/bin/node\\\",\\\"type\\\":\\\"stdio\\\"}</FP>\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<HOME>/bin/node/\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<SERVER>\\\"],\\\"command\\\":\\\"<HOME>/bin/node/\\\",\\\"type\\\":\\\"stdio\\\"}</FP>\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<HOME>/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<HOME>/usr/tools/pi-subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<HOME>/usr/tools/pi-subagent-bridge/src/server.ts\\\"],\\\"command\\\":\\\"<HOME>/bin/node\\\",\\\"type\\\":\\\"stdio\\\"}</FP>\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"<HOME>/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<SERVER>\\\"],\\\"command\\\":\\\"<HOME>/bin/node\\\"}</FP>\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<HOME>/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<SERVER>\\\"],\\\"command\\\":\\\"<HOME>/bin/node\\\",\\\"type\\\":\\\"stdio\\\"}</FP>\"\n}\n", 0o644)]
    ]
  let pi: List[List[Op]] = [
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"<HOME>/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"env\": {}\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<SERVER>\\\"],\\\"command\\\":\\\"<HOME>/bin/node\\\",\\\"env\\\":{}}</FP>\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"<HOME>/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"env\": 0\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<SERVER>\\\"],\\\"command\\\":\\\"<HOME>/bin/node\\\",\\\"env\\\":0}</FP>\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"<HOME>/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ],\n      \"env\": null\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<SERVER>\\\"],\\\"command\\\":\\\"<HOME>/bin/node\\\",\\\"env\\\":null}</FP>\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"/old/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<SERVER>\\\"],\\\"command\\\":\\\"/old/bin/node\\\"}</FP>\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"<HOME>/bin/node/\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<SERVER>\\\"],\\\"command\\\":\\\"<HOME>/bin/node/\\\"}</FP>\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"<HOME>/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<HOME>/usr/tools/pi-subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<HOME>/usr/tools/pi-subagent-bridge/src/server.ts\\\"],\\\"command\\\":\\\"<HOME>/bin/node\\\"}</FP>\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"<HOME>/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<SERVER>\\\"],\\\"command\\\":\\\"<HOME>/bin/node\\\"}</FP>\"\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"<HOME>/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<SERVER>\\\"],\\\"command\\\":\\\"<HOME>/bin/node\\\"}</FP>\"\n}\n", 0o644)]
    ]
  for helper in WORKER_HELPERS {
    let variants = if helper == "claude" { claude } else { pi }
    for ops in variants {
      let _ = play(c, ops, [[helper, "check", "--core"], [helper, "plan", "--core"], [helper, "install", "--core"], [helper, "check", "--core"], [helper, "plan", "--core"]], service: "", checkout: true, bridge: true)?
    }
  }
  Ok()
}

proc workers_adopt_unrecognized_servers_through_the_owner_record(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let claude: List[List[Op]] = [
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"/opt/custom/tools/subagent-bridge/src/server.ts\\\"],\\\"command\\\":\\\"node\\\",\\\"type\\\":\\\"stdio\\\"}</FP>\"\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": true,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"/opt/custom/tools/subagent-bridge/src/server.ts\\\"],\\\"command\\\":\\\"node\\\",\\\"type\\\":\\\"stdio\\\"}</FP>\"\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1.0,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"/opt/custom/tools/subagent-bridge/src/server.ts\\\"],\\\"command\\\":\\\"node\\\",\\\"type\\\":\\\"stdio\\\"}</FP>\"\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 2,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"/opt/custom/tools/subagent-bridge/src/server.ts\\\"],\\\"command\\\":\\\"node\\\",\\\"type\\\":\\\"stdio\\\"}</FP>\"\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"/opt/custom/tools/subagent-bridge/src/server.ts\\\"],\\\"command\\\":\\\"node\\\",\\\"type\\\":\\\"stdio\\\"}</FP>\"\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": null\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"XYZ\"\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": 1234567890123456789012345678901234567890123456789012345678901234\n}\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "[\n  1\n]\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "\"text\"\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "7\n", 0o644)],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"relative/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"relative/tools/subagent-bridge/src/server.ts\\\"],\\\"command\\\":\\\"node\\\",\\\"type\\\":\\\"stdio\\\"}</FP>\"\n}\n", 0o644)]
    ]
  let pi: List[List[Op]] = [
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"/opt/custom/tools/subagent-bridge/src/server.ts\\\"],\\\"command\\\":\\\"node\\\"}</FP>\"\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": true,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"/opt/custom/tools/subagent-bridge/src/server.ts\\\"],\\\"command\\\":\\\"node\\\"}</FP>\"\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1.0,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"/opt/custom/tools/subagent-bridge/src/server.ts\\\"],\\\"command\\\":\\\"node\\\"}</FP>\"\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 2,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"/opt/custom/tools/subagent-bridge/src/server.ts\\\"],\\\"command\\\":\\\"node\\\"}</FP>\"\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"/opt/custom/tools/subagent-bridge/src/server.ts\\\"],\\\"command\\\":\\\"node\\\"}</FP>\"\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": null\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"XYZ\"\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": 1234567890123456789012345678901234567890123456789012345678901234\n}\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "[\n  1\n]\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "\"text\"\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "7\n", 0o644)],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"relative/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"relative/tools/subagent-bridge/src/server.ts\\\"],\\\"command\\\":\\\"node\\\"}</FP>\"\n}\n", 0o644)]
    ]
  for helper in WORKER_HELPERS {
    let variants = if helper == "claude" { claude } else { pi }
    for index in range(variants.len()) {
      if index < variants.len() - 1 {
        let _ = play(c, variants[index], [[helper, "remove"], [helper, "check", "--core"]], service: "", checkout: true, bridge: true)?
      } else {
        let outcomes = play(c, variants[index], [[helper, "remove"]], service: "", checkout: true, bridge: true)?
        xp.same_int(helper, outcomes[0].code, 1)?
      }
    }
  }
  Ok()
}

proc workers_unreadable_owner_records(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let claude: List[List[Op]] = [
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put("elsewhere.json", "{}", 0o644), link(".local/state/sync/claude-mcp-owner.json", "<HOME>/elsewhere.json")],
      [put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), folder(".local/state/sync/claude-mcp-owner.json")],
      [link(".local/state/sync/claude-mcp-owner.json", "missing.json")],
      [put(".local/state/sync/claude-mcp-owner.json", "{", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<LAUNCHER>\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "nope", 0o644)]
    ]
  let pi: List[List[Op]] = [
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), put("elsewhere.json", "{}", 0o644), link(".local/state/sync/pi-mcp-owner.json", "<HOME>/elsewhere.json")],
      [put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"/opt/custom/tools/subagent-bridge/src/server.ts\"\n      ]\n    }\n  }\n}\n", 0o644), folder(".local/state/sync/pi-mcp-owner.json")],
      [link(".local/state/sync/pi-mcp-owner.json", "missing.json")],
      [put(".local/state/sync/pi-mcp-owner.json", "{", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"<LAUNCHER>\",\n      \"args\": [\n        \"mcp\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "nope", 0o644)]
    ]
  for helper in WORKER_HELPERS {
    let variants = if helper == "claude" { claude } else { pi }
    for ops in variants {
      let _ = play(c, ops, [[helper, "check", "--core"], [helper, "install", "--core"], [helper, "remove"], [helper, "check", "--core"]], service: "", checkout: true, bridge: true)?
    }
  }
  Ok()
}

proc workers_reject_unreadable_or_misshapen_configurations(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let texts: List[Str] = [
      "",
      "   \n",
      "{",
      "[1, 2",
      "{'a': 1}",
      "{\"a\": 1,}",
      "nope",
      "{\"a\": 1} x",
      "{\"a\": 01}",
      "{\"a\": tru}",
      "[]",
      "3",
      "null",
      "\"text\"",
      "{\"mcpServers\": []}",
      "{\"mcpServers\": null}",
      "{\"mcpServers\": \"x\"}",
      "{\"mcpServers\": 3}",
      "{\"é\": nul}"
    ]
  for helper in WORKER_HELPERS {
    let config = worker_config(helper)
    for text in texts {
      exits(helper, play(c, [put(config, text)], [[helper, "check", "--core"], [helper, "install", "--core"], [helper, "remove"], [helper, "plan"]], service: "", checkout: true, bridge: true)?, [1, 1, 1, 1])?
    }
    let _ = play(c, [folder(config)], [[helper, "install", "--core"], [helper, "remove"]], service: "", checkout: true, bridge: true)?
    let linked = [put("elsewhere.json", "{}"), link(config, "<HOME>/elsewhere.json")]
    exits(helper, play(c, linked, [[helper, "install", "--core"], [helper, "check", "--core"], [helper, "remove"]], service: "", checkout: true, bridge: true)?, [1, 1, 1])?
    let marked = [put(config, "\u{feff}" + "{\n  \"keep\": 1\n}\n")]
    let _ = play(c, marked, [[helper, "install", "--core"], [helper, "check", "--core"], [helper, "remove"]], service: "", checkout: true, bridge: true)?
    exits(helper, play(c, [], [[helper, "remove"], [helper, "check", "--core"]], service: "", checkout: true, bridge: true)?, [0, 1])?
  }
  Ok()
}

proc workers_rewrite_configurations_like_python(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let documents: List[Str] = [
      "{\"theme\":\"dark\",\"mcpServers\":{\"keep\":{\"command\":\"keep\",\"args\":[\"é\",\"\\u00e9\",\"\\ud83d\\ude00\"]}},\"z\":[1,2.50,1e3]}\n",
      "{\"mcpServers\": {\"keep\": {}}, \"mcpServers\": {\"other\": 1}}",
      "{\"a\": 1}",
      "{}",
      "{\"mcpServers\": {}}",
      "{\"z\": {\"y\": [true, false, null]}, \"mcpServers\": {\"b\": 1, \"a\": 2}}\n",
      "{\n    \"mcpServers\": {\n        \"keep\": {\"command\": \"k\"}\n    }\n}\n"
    ]
  let modes: List[Int] = [0o600, 0o640, 0o644]
  for helper in WORKER_HELPERS {
    let config = worker_config(helper)
    for text in documents {
      for mode in modes {
        let outcomes = play(c, [put("bin/node", NODE_STUB, 0o755), put(config, text, mode)], [[helper, "install", "--core"], [helper, "install", "--core"], [helper, "remove"], [helper, "remove"]], service: "", checkout: true, bridge: true)?
        exits(helper, outcomes, [0, 0, 0, 0])?
      }
    }
  }
  Ok()
}

proc workers_resolve_node_like_python(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let claude: List[List[Op]] = [
      [put(".local/share/nodejs/current/bin/node", "#!/bin/sh\n", 0o755), put("bin/node", "#!/bin/sh\n", 0o755)],
      [put(".local/share/nodejs/current/bin/node", "#!/bin/sh\n", 0o644), put("bin/node", "#!/bin/sh\n", 0o755)],
      [folder(".local/share/nodejs/current/bin/node"), put("bin/node", "#!/bin/sh\n", 0o755)],
      [put("bin/node", "#!/bin/sh\n", 0o755)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"/old/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".claude.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"type\": \"stdio\",\n      \"command\": \"<HOME>/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/claude-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<SERVER>\\\"],\\\"command\\\":\\\"<HOME>/bin/node\\\",\\\"type\\\":\\\"stdio\\\"}</FP>\"\n}\n", 0o644)]
    ]
  let pi: List[List[Op]] = [
      [put(".local/share/nodejs/current/bin/node", "#!/bin/sh\n", 0o755), put("bin/node", "#!/bin/sh\n", 0o755)],
      [put(".local/share/nodejs/current/bin/node", "#!/bin/sh\n", 0o644), put("bin/node", "#!/bin/sh\n", 0o755)],
      [folder(".local/share/nodejs/current/bin/node"), put("bin/node", "#!/bin/sh\n", 0o755)],
      [put("bin/node", "#!/bin/sh\n", 0o755)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"/old/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), put(".pi/agent/mcp.json", "{\n  \"mcpServers\": {\n    \"subagent-bridge\": {\n      \"command\": \"<HOME>/bin/node\",\n      \"args\": [\n        \"--experimental-strip-types\",\n        \"<SERVER>\"\n      ]\n    }\n  }\n}\n", 0o644), put(".local/state/sync/pi-mcp-owner.json", "{\n  \"schema\": 1,\n  \"fingerprint\": \"<FP>{\\\"args\\\":[\\\"--experimental-strip-types\\\",\\\"<SERVER>\\\"],\\\"command\\\":\\\"<HOME>/bin/node\\\"}</FP>\"\n}\n", 0o644)]
    ]
  for helper in WORKER_HELPERS {
    let variants = if helper == "claude" { claude } else { pi }
    for ops in variants {
      let _ = play(c, ops, [[helper, "plan", "--core"], [helper, "check", "--core"], [helper, "install", "--core"], [helper, "check", "--core"], [helper, "plan", "--core"]], service: "", checkout: true, bridge: true)?
    }
  }
  Ok()
}

proc workers_link_only_layouts_they_own(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), put("<PROJECT>/node_modules/@earendil-works/pi-coding-agent/package.json", "{\"version\": \"1.10.0\"}", 0o644), put("<PROJECT>/node_modules/pi-subagents/package.json", "{\"version\": \"0.90.0\"}", 0o644), put("<PROJECT>/node_modules/pi-muse-subscription/package.json", "{\"version\": \"0.1.0\"}", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), put("<PROJECT>/node_modules/@earendil-works/pi-coding-agent/package.json", "{\"version\": \"1.10.0\"}", 0o644), put("<PROJECT>/node_modules/pi-subagents/package.json", "{\"version\": \"0.90.0\"}", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), put("<PROJECT>/node_modules/@earendil-works/pi-coding-agent/package.json", "{\"version\": \"1.10.0\"}", 0o644), put("<PROJECT>/node_modules/pi-subagents/package.json", "{\"version\": \"0.90.0\"}", 0o644), put("<PROJECT>/node_modules/pi-muse-subscription/package.json", "{\"version\": \"0.0.1\"}", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), put("<PROJECT>/node_modules/@earendil-works/pi-coding-agent/package.json", "{\"version\": \"1.9.0\"}", 0o644), put("<PROJECT>/node_modules/pi-subagents/package.json", "{\"version\": \"0.90.0\"}", 0o644), put("<PROJECT>/node_modules/pi-muse-subscription/package.json", "{\"version\": \"0.1.0\"}", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), put("<PROJECT>/node_modules/@earendil-works/pi-coding-agent/package.json", "{\"version\": \"1.10.0\"}", 0o644), put("<PROJECT>/node_modules/pi-muse-subscription/package.json", "{\"version\": \"0.1.0\"}", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), put("<PROJECT>/node_modules/@earendil-works/pi-coding-agent/package.json", "{\"version\": \"1.10.0\"}", 0o644), put("<PROJECT>/node_modules/pi-subagents/package.json", "{\"version\": \"0.90.0\"}", 0o644), put("<PROJECT>/node_modules/pi-muse-subscription/package.json", "{\"version\": \"0.1.0\"}", 0o644), folder("<PROJECT>/node_modules/.pnpm")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), put("<PROJECT>/node_modules/@earendil-works/pi-coding-agent/package.json", "{\"version\": \"1.10.0\"}", 0o644), put("<PROJECT>/node_modules/pi-subagents/package.json", "{\"version\": \"0.90.0\"}", 0o644), put("<PROJECT>/node_modules/pi-muse-subscription/package.json", "{\"version\": \"0.1.0\"}", 0o644), put("<PROJECT>/node_modules/pi-subagents/package.json", "{", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), put("<PROJECT>/node_modules/@earendil-works/pi-coding-agent/package.json", "{\"version\": \"1.10.0\"}", 0o644), put("<PROJECT>/node_modules/pi-subagents/package.json", "{\"version\": \"0.90.0\"}", 0o644), put("<PROJECT>/node_modules/pi-muse-subscription/package.json", "{\"version\": \"0.1.0\"}", 0o644), put("<PROJECT>/node_modules/pi-subagents/package.json", "[]", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), put("<PROJECT>/node_modules/@earendil-works/pi-coding-agent/package.json", "{\"version\": \"1.10.0\"}", 0o644), put("<PROJECT>/node_modules/pi-subagents/package.json", "{\"version\": \"0.90.0\"}", 0o644), put("<PROJECT>/node_modules/pi-muse-subscription/package.json", "{\"version\": \"0.1.0\"}", 0o644), put("<PROJECT>/node_modules/pi-muse-subscription/package.json", "{\"version\": 1}", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), link("<PROJECT>/node_modules", "<HOME>/.local/share/pi-runtime/current/node_modules")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), put(".local/share/pi/.usr-pi-runtime.json", "{}", 0o644), put(".local/share/pi/bin/pi", "#!/bin/sh\n", 0o644), link("<PROJECT>/node_modules", "<HOME>/.local/share/pi/node_modules")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), put(".local/share/pi/bin/pi", "#!/bin/sh\n", 0o644), link("<PROJECT>/node_modules", "<HOME>/.local/share/pi/node_modules")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), link("<PROJECT>/node_modules", "/elsewhere/node_modules")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), link("<PROJECT>/node_modules", "missing")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), put("<PROJECT>/node_modules", "x", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), folder("<PROJECT>/node_modules")]
    ]
  for helper in WORKER_HELPERS {
    for ops in variants {
      let _ = play(c, ops, [[helper, "check"], [helper, "plan"], [helper, "install"], [helper, "check"], [helper, "install"]], service: "", checkout: true, bridge: true)?
    }
  }
  Ok()
}

proc workers_judge_the_selected_runtime_like_python(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "releases/xyz")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "/tmp/x")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "releases/cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 2, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": true, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"x\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.8\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"zz\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"zz\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"ftp://x/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://x/?a=1\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": 3, \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"http://pi.example.test/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"http://127.0.0.1:8/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"x.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 0}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": true}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"other\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": [], \"target\": \"<HOSTKEY>\", \"files\": {}}", "")]
    ]
  for helper in WORKER_HELPERS {
    for ops in variants {
      let _ = play(c, ops, [[helper, "install", "--core"], [helper, "check"], [helper, "plan"], [helper, "install"], [helper, "check"]], service: "", checkout: true, bridge: true)?
    }
  }
  Ok()
}

proc workers_require_the_selection_to_name_the_pinned_generation(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), rename(".local/share/pi-runtime/releases/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", ".local/share/pi-runtime/releases/cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"), remove(".local/share/pi-runtime/current"), link(".local/share/pi-runtime/current", "releases/cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc")]
  for helper in WORKER_HELPERS {
    exits(helper, play(c, ops, [[helper, "install", "--core"], [helper, "check"], [helper, "install"]], service: "", checkout: true, bridge: true)?, [0, 1, 1])?
  }
  Ok()
}

proc workers_judge_runtime_files_and_links_like_python(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let variants: List[List[Op]] = [
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), remove(".local/share/pi-runtime/releases/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/.usr-pi-release.json")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), put(".local/share/pi-runtime/releases/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/.usr-pi-release.json", "{", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), put(".local/share/pi-runtime/releases/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/.usr-pi-release.json", "[]", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), put(".local/share/pi-runtime/releases/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/.usr-pi-release.json", "null", 0o644)],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), rename(".local/share/pi-runtime/releases/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/.usr-pi-release.json", ".local/share/pi-runtime/releases/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/moved.json"), link(".local/share/pi-runtime/releases/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/.usr-pi-release.json", "moved.json")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), rename(".local/share/pi-runtime/releases/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", ".local/share/pi-runtime/releases/moved"), link(".local/share/pi-runtime/releases/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "moved")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), rename(".local/share/pi-runtime/releases", ".local/share/pi-runtime/moved"), link(".local/share/pi-runtime/releases", "moved")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), rename(".local/share/pi-runtime", ".local/share/moved"), link(".local/share/pi-runtime", "moved")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), remove(".local/share/pi-runtime/current"), folder(".local/share/pi-runtime/current")],
      [put("bin/node", "#!/bin/sh\n", 0o755), runtime(".local/share", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", ""), remove(".local/share/pi-runtime/releases/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/.usr-pi-release.json"), folder(".local/share/pi-runtime/releases/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/.usr-pi-release.json")]
    ]
  for helper in WORKER_HELPERS {
    for ops in variants {
      let _ = play(c, ops, [[helper, "install", "--core"], [helper, "check"], [helper, "install"], [helper, "check"]], service: "", checkout: true, bridge: true)?
    }
  }
  Ok()
}

proc workers_honor_the_data_home(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ops = [put("bin/node", "#!/bin/sh\n", 0o755), runtime("custom/data", "{\"pin\": {\"schema\": 1, \"release_url\": \"https://pi.example.test/release/\", \"builder_revision\": \"8888888888888888888888888888888888888888\", \"profile\": \"headless-usr\", \"version\": \"1.10.0\", \"provenance_sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"targets\": {\"<HOSTKEY>\": {\"archive\": \"pi-headless-usr-1.10.0-<HOSTTRIPLE>.tar.xz\", \"sha256\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", \"bytes\": 10}}}, \"target\": \"<HOSTKEY>\", \"files\": {}}", "")]
  for helper in WORKER_HELPERS {
    let absolute: Map[Str] = {XDG_DATA_HOME: "<HOME>/custom/data"}
    let first = play(c, ops, [[helper, "check"], [helper, "install"], [helper, "check"], [helper, "plan"]], service: "", checkout: true, bridge: true, variables: absolute)?
    exits(helper, first, [1, 0, 0, 0])?
    let values: List[Str] = ["relative/data", "."]
    for value in values {
      let settings: Map[Str] = {XDG_DATA_HOME: value}
      let outcomes = play(c, ops, [[helper, "check"], [helper, "install"], [helper, "check"], [helper, "plan"], [helper, "install", "--core"], [helper, "check", "--core"]], service: "", checkout: true, bridge: true, variables: settings)?
      xp.has(value, outcomes[1].err, "XDG_DATA_HOME must be absolute")?
      xp.same_int(value, outcomes[outcomes.len() - 1].code, 0)?
    }
  }
  Ok()
}

proc workers_report_usage_like_python(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  for helper in WORKER_HELPERS {
    let usage = "usage: " + helper + "-worker.py {plan|check|install|remove} [--core]"
    let groups: List[List[Str]] = [[helper], [helper, "check", "--core", "extra"], [helper, "check", "--cor"], [helper, "frob"], [helper, "frob", "--core"]]
    for step in groups {
      let outcomes = play(c, [], [step], service: "", checkout: true, bridge: true)?
      xp.same_int(helper, outcomes[0].code, 1)?
      xp.has(helper, outcomes[0].err, usage)?
    }
    let disabled = play(c, [], [[helper, "frob"]], service: "", checkout: true, bridge: false)?
    xp.same_int(helper, disabled[0].code, 1)?
    xp.has(helper, disabled[0].err, usage)?
    let broken = play(c, [put(worker_config(helper), "{")], [[helper, "frob"]], service: "", checkout: true, bridge: true)?
    xp.lacks(helper, broken[0].err, "usage")?
  }
  Ok()
}

proc refused_at_first(outcome: Result[List[Outcome], Error]) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => xp.fail("a corrupted recording replayed")
    Err(failure) => xp.has("the failure names the observation", failure.message, "observation 1 of")
  }
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let name = OWNER + "test_opencode_absent_configuration_is_a_noop"
  let recorded = json.read(fp"{xp.fixtures()?}/{MODULE}/{name}.json")?.require(List[Any])?
  let steps = recorded[0].require(List[Any])?
  let first = steps[0].require(Map[Any])?
  var altered: List[Any] = [first.set("exit", 99)]
  for item in steps[1..steps.len()] { altered = altered.push(item) }
  let documents: List[Any] = [recorded[0], altered]
  let directory = fp"{c.scratch}/corrupted"
  directory.mkdir(parents: true)?
  for index in range(documents.len()) {
    fp"{directory}/{name}.json".write(json.encode([documents[index]])?)?
    let fixture = xp.open_fixture(MODULE, name, c.root, fp"{c.scratch}/corrupted-observed-{index}", directory)?
    let outcome = remove_and_verify(c, [], fixture: fixture)
    if index == 0 { let _ = outcome? } else { refused_at_first(outcome)? }
  }
  Ok()
}

const RECORDED = [
  "test_usage_errors_exit_like_the_helpers",
  "test_opencode_absent_configuration_is_a_noop",
  "test_opencode_removes_owned_registration_and_owner_record",
  "test_opencode_removes_both_names_in_sorted_order",
  "test_opencode_recognizes_node_servers_under_known_homes_and_names",
  "test_opencode_preserves_foreign_registrations",
  "test_opencode_codemode_zero_counts_as_disabled",
  "test_opencode_non_string_node_command_is_an_uncaught_type_error",
  "test_opencode_owner_record_adopts_an_unrecognized_server",
  "test_opencode_unreadable_owner_records",
  "test_opencode_empty_servers_cleanup_removes_the_sections_it_empties",
  "test_opencode_remove_without_a_servers_key_is_an_uncaught_key_error",
  "test_opencode_remove_leaves_configurations_without_mcp_alone",
  "test_opencode_rejects_configurations_of_the_wrong_shape",
  "test_opencode_rejects_unparseable_configurations",
  "test_opencode_byte_order_mark_is_accepted_in_configurations_and_refused_in_the_owner_record",
  "test_opencode_unreadable_configuration_and_owner_text",
  "test_opencode_edits_the_target_of_a_symlinked_configuration_and_keeps_its_mode",
  "test_opencode_preserves_json_values_the_way_python_renders_them",
  "test_opencode_service_restart_variants",
  "test_opencode_session_never_restarts_the_service",
  "test_opencode_service_lookup_follows_the_search_path",
  "test_mail_fresh_install_check_and_remove",
  "test_mail_enrolled_host_has_no_warning",
  "test_mail_install_preserves_other_configuration_and_file_modes",
  "test_mail_install_appends_servers_to_documents_without_them",
  "test_mail_equivalent_and_foreign_entries",
  "test_mail_null_entries_count_as_absent",
  "test_mail_retired_intercom_registrations",
  "test_mail_remove_only_retired_entries_drops_empty_servers",
  "test_mail_switches_select_the_harnesses",
  "test_mail_xfx_profile_registration",
  "test_mail_malformed_and_misshapen_configurations",
  "test_mail_byte_order_marks_are_accepted_in_configurations",
  "test_mail_symlinked_and_unreadable_configurations_are_refused",
  "test_mail_removes_only_launchers_that_belong_to_intercom",
  "test_mail_launcher_links",
  "test_mail_migration_retires_the_whole_intercom_installation",
  "test_mail_remove_retires_the_installation_too",
  "test_mail_install_trees_with_receipts_manifests_and_foreign_contents",
  "test_mail_install_removes_trees_by_receipt_alone",
  "test_mail_install_install_root_oddities",
  "test_mail_pi_broker_state_and_foreign_contents",
  "test_mail_pi_socket_state_is_removed",
  "test_mail_pi_configuration_variants",
  "test_mail_legacy_opencode_plugin_registration",
  "test_mail_legacy_opencode_configuration_failures",
  "test_mail_environment_must_be_absolute",
  "test_mail_environment_overrides_relocate_the_data_and_config_roots",
  "test_mail_home_with_extra_slashes_is_normalized",
  "test_mail_check_failure_modes",
  "test_workers_install_check_plan_and_remove_cycle",
  "test_workers_refuse_a_missing_runtime",
  "test_workers_refuse_a_missing_node",
  "test_workers_disabled_bridge_reports_and_unregisters",
  "test_workers_migrate_an_owned_legacy_registration",
  "test_workers_leave_foreign_registrations_alone",
  "test_workers_recognize_owned_entries",
  "test_workers_record_ownership_of_a_current_registration",
  "test_workers_replace_owned_entries_that_differ_from_the_desired_one",
  "test_workers_adopt_unrecognized_servers_through_the_owner_record",
  "test_workers_unreadable_owner_records",
  "test_workers_reject_unreadable_or_misshapen_configurations",
  "test_workers_rewrite_configurations_like_python",
  "test_workers_resolve_node_like_python",
  "test_workers_link_only_layouts_they_own",
  "test_workers_judge_the_selected_runtime_like_python",
  "test_workers_require_the_selection_to_name_the_pinned_generation",
  "test_workers_judge_runtime_files_and_links_like_python",
  "test_workers_honor_the_data_home",
  "test_workers_report_usage_like_python",
]

const NEEDS_NO_SYSTEM_NODE = "test_workers_refuse_a_missing_node"

proc recorded_cases() -> List[Str] {
  let system_node = xp.has_entry(p"/usr/bin/node") or xp.has_entry(p"/bin/node")
  [OWNER + name for name in RECORDED if !system_node or name != NEEDS_NO_SYSTEM_NODE]
}

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name[OWNER.byte_len()..c.name.byte_len()] {
    "test_usage_errors_exit_like_the_helpers" => usage_errors_exit_like_the_helpers(c)
    "test_opencode_absent_configuration_is_a_noop" => opencode_absent_configuration_is_a_noop(c)
    "test_opencode_removes_owned_registration_and_owner_record" => opencode_removes_owned_registration_and_owner_record(c)
    "test_opencode_removes_both_names_in_sorted_order" => opencode_removes_both_names_in_sorted_order(c)
    "test_opencode_recognizes_node_servers_under_known_homes_and_names" => opencode_recognizes_node_servers_under_known_homes_and_names(c)
    "test_opencode_preserves_foreign_registrations" => opencode_preserves_foreign_registrations(c)
    "test_opencode_codemode_zero_counts_as_disabled" => opencode_codemode_zero_counts_as_disabled(c)
    "test_opencode_non_string_node_command_is_an_uncaught_type_error" => opencode_non_string_node_command_is_an_uncaught_type_error(c)
    "test_opencode_owner_record_adopts_an_unrecognized_server" => opencode_owner_record_adopts_an_unrecognized_server(c)
    "test_opencode_unreadable_owner_records" => opencode_unreadable_owner_records(c)
    "test_opencode_empty_servers_cleanup_removes_the_sections_it_empties" => opencode_empty_servers_cleanup_removes_the_sections_it_empties(c)
    "test_opencode_remove_without_a_servers_key_is_an_uncaught_key_error" => opencode_remove_without_a_servers_key_is_an_uncaught_key_error(c)
    "test_opencode_remove_leaves_configurations_without_mcp_alone" => opencode_remove_leaves_configurations_without_mcp_alone(c)
    "test_opencode_rejects_configurations_of_the_wrong_shape" => opencode_rejects_configurations_of_the_wrong_shape(c)
    "test_opencode_rejects_unparseable_configurations" => opencode_rejects_unparseable_configurations(c)
    "test_opencode_byte_order_mark_is_accepted_in_configurations_and_refused_in_the_owner_record" => opencode_byte_order_mark_is_accepted_in_configurations_and_refused_in_the_owner_record(c)
    "test_opencode_unreadable_configuration_and_owner_text" => opencode_unreadable_configuration_and_owner_text(c)
    "test_opencode_edits_the_target_of_a_symlinked_configuration_and_keeps_its_mode" => opencode_edits_the_target_of_a_symlinked_configuration_and_keeps_its_mode(c)
    "test_opencode_preserves_json_values_the_way_python_renders_them" => opencode_preserves_json_values_the_way_python_renders_them(c)
    "test_opencode_service_restart_variants" => opencode_service_restart_variants(c)
    "test_opencode_session_never_restarts_the_service" => opencode_session_never_restarts_the_service(c)
    "test_opencode_service_lookup_follows_the_search_path" => opencode_service_lookup_follows_the_search_path(c)
    "test_mail_fresh_install_check_and_remove" => mail_fresh_install_check_and_remove(c)
    "test_mail_enrolled_host_has_no_warning" => mail_enrolled_host_has_no_warning(c)
    "test_mail_install_preserves_other_configuration_and_file_modes" => mail_install_preserves_other_configuration_and_file_modes(c)
    "test_mail_install_appends_servers_to_documents_without_them" => mail_install_appends_servers_to_documents_without_them(c)
    "test_mail_equivalent_and_foreign_entries" => mail_equivalent_and_foreign_entries(c)
    "test_mail_null_entries_count_as_absent" => mail_null_entries_count_as_absent(c)
    "test_mail_retired_intercom_registrations" => mail_retired_intercom_registrations(c)
    "test_mail_remove_only_retired_entries_drops_empty_servers" => mail_remove_only_retired_entries_drops_empty_servers(c)
    "test_mail_switches_select_the_harnesses" => mail_switches_select_the_harnesses(c)
    "test_mail_xfx_profile_registration" => mail_xfx_profile_registration(c)
    "test_mail_malformed_and_misshapen_configurations" => mail_malformed_and_misshapen_configurations(c)
    "test_mail_byte_order_marks_are_accepted_in_configurations" => mail_byte_order_marks_are_accepted_in_configurations(c)
    "test_mail_symlinked_and_unreadable_configurations_are_refused" => mail_symlinked_and_unreadable_configurations_are_refused(c)
    "test_mail_removes_only_launchers_that_belong_to_intercom" => mail_removes_only_launchers_that_belong_to_intercom(c)
    "test_mail_launcher_links" => mail_launcher_links(c)
    "test_mail_migration_retires_the_whole_intercom_installation" => mail_migration_retires_the_whole_intercom_installation(c)
    "test_mail_remove_retires_the_installation_too" => mail_remove_retires_the_installation_too(c)
    "test_mail_install_trees_with_receipts_manifests_and_foreign_contents" => mail_install_trees_with_receipts_manifests_and_foreign_contents(c)
    "test_mail_install_removes_trees_by_receipt_alone" => mail_install_removes_trees_by_receipt_alone(c)
    "test_mail_install_install_root_oddities" => mail_install_install_root_oddities(c)
    "test_mail_pi_broker_state_and_foreign_contents" => mail_pi_broker_state_and_foreign_contents(c)
    "test_mail_pi_socket_state_is_removed" => mail_pi_socket_state_is_removed(c)
    "test_mail_pi_configuration_variants" => mail_pi_configuration_variants(c)
    "test_mail_legacy_opencode_plugin_registration" => mail_legacy_opencode_plugin_registration(c)
    "test_mail_legacy_opencode_configuration_failures" => mail_legacy_opencode_configuration_failures(c)
    "test_mail_environment_must_be_absolute" => mail_environment_must_be_absolute(c)
    "test_mail_environment_overrides_relocate_the_data_and_config_roots" => mail_environment_overrides_relocate_the_data_and_config_roots(c)
    "test_mail_home_with_extra_slashes_is_normalized" => mail_home_with_extra_slashes_is_normalized(c)
    "test_mail_check_failure_modes" => mail_check_failure_modes(c)
    "test_workers_install_check_plan_and_remove_cycle" => workers_install_check_plan_and_remove_cycle(c)
    "test_workers_refuse_a_missing_runtime" => workers_refuse_a_missing_runtime(c)
    "test_workers_refuse_a_missing_node" => workers_refuse_a_missing_node(c)
    "test_workers_disabled_bridge_reports_and_unregisters" => workers_disabled_bridge_reports_and_unregisters(c)
    "test_workers_migrate_an_owned_legacy_registration" => workers_migrate_an_owned_legacy_registration(c)
    "test_workers_leave_foreign_registrations_alone" => workers_leave_foreign_registrations_alone(c)
    "test_workers_recognize_owned_entries" => workers_recognize_owned_entries(c)
    "test_workers_record_ownership_of_a_current_registration" => workers_record_ownership_of_a_current_registration(c)
    "test_workers_replace_owned_entries_that_differ_from_the_desired_one" => workers_replace_owned_entries_that_differ_from_the_desired_one(c)
    "test_workers_adopt_unrecognized_servers_through_the_owner_record" => workers_adopt_unrecognized_servers_through_the_owner_record(c)
    "test_workers_unreadable_owner_records" => workers_unreadable_owner_records(c)
    "test_workers_reject_unreadable_or_misshapen_configurations" => workers_reject_unreadable_or_misshapen_configurations(c)
    "test_workers_rewrite_configurations_like_python" => workers_rewrite_configurations_like_python(c)
    "test_workers_resolve_node_like_python" => workers_resolve_node_like_python(c)
    "test_workers_link_only_layouts_they_own" => workers_link_only_layouts_they_own(c)
    "test_workers_judge_the_selected_runtime_like_python" => workers_judge_the_selected_runtime_like_python(c)
    "test_workers_require_the_selection_to_name_the_pinned_generation" => workers_require_the_selection_to_name_the_pinned_generation(c)
    "test_workers_judge_runtime_files_and_links_like_python" => workers_judge_runtime_files_and_links_like_python(c)
    "test_workers_honor_the_data_home" => workers_honor_the_data_home(c)
    "test_workers_report_usage_like_python" => workers_report_usage_like_python(c)
    "test_a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, recorded_cases(), [OWNER + "test_a_corrupted_fixture_fails_the_replay"], dispatch, args)
