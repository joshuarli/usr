##! The XSH Pi release installer on disposable homes, over a served fake pi-build release, offline, replayed against fixtures recorded from Python sync.

use sync_json_text
use xsh_prepared as xp
use xsh_tools_kit as kit

const MODULE = "test_xsh_tools_pi"
const CLASS = "XshPiToolsTests"
const PI = ["pi"]
const URL = "https://pi.example.test/release/"
const REVISION = "8888888888888888888888888888888888888888"
const NINES = "9999999999999999999999999999999999999999"
const LEGACY = ".usr-pi-runtime.json"
const SHELL = "#!/bin/sh\n"
const PACKAGES = [["@earendil-works/pi-coding-agent", "1.10.0"], ["pi-subagents", "0.90.0"], ["pi-muse-subscription", "0.1.0"], ["pi-devin-local", "0.4.2"]]
const TRIPLES: Map[Str] = {"darwin-arm64": "aarch64-apple-darwin", "linux-x64": "x86_64-unknown-linux-musl", "linux-arm64": "aarch64-unknown-linux-musl"}
const BRIDGE_CONFIG: Map[Str] = {"claude-mcp-owner.json": ".claude.json", "pi-mcp-owner.json": ".pi/agent/mcp.json"}

type Entry = {key: Str, body: Str?}
type Row = {label: Str, changes: List[kit.Step], detail: Str}

proc case_name(short: Str) -> Str {
  f"{CLASS}.{short}"
}

proc target_key() -> Result[Str, Error] {
  let triple = kit.triple()?
  match triple {
    "aarch64-apple-darwin" => Ok("darwin-arm64")
    "x86_64-unknown-linux-musl" => Ok("linux-x64")
    else => Ok("linux-arm64")
  }
}

proc quote(text: Str) -> Result[Str, Error] {
  Ok(json.encode(text)?)
}

proc object_text(pairs: List[List[Str]]) -> Str {
  "{" + [f"{pair[0]}: {pair[1]}" for pair in pairs].join(separator: ", ") + "}"
}

proc with_pair(pairs: List[List[Str]], key: Str, value: Str) -> Result[List[List[Str]], Error] {
  let name = quote(key)?
  var found: List[List[Str]] = []
  var replaced = false
  for pair in pairs {
    if pair[0] == name {
      found = found.push([name, value])
      replaced = true
    } else {
      found = found.push(pair)
    }
  }
  if !replaced { found = found.push([name, value]) }
  Ok(found)
}

proc applied(pairs: List[List[Str]], changes: List[List[Str]]) -> Result[List[List[Str]], Error] {
  var found = pairs
  for change in changes { found = with_pair(found, change[0], change[1])? }
  Ok(found)
}

proc file_entry(key: Str, body: Str) -> Entry {
  Entry(key: key, body: body)
}

proc dir_entry(key: Str) -> Entry {
  Entry(key: key, body: null)
}

proc manifest(name: Str, version: Str) -> Str {
  "{\"name\": \"" + name + "\", \"version\": \"" + version + "\"}"
}

proc put_entry(found: List[Entry], key: Str, body: Str?) -> List[Entry] {
  var result: List[Entry] = []
  var replaced = false
  for each in found {
    if each.key == key {
      result = result.push(Entry(key: key, body: body))
      replaced = true
    } else {
      result = result.push(each)
    }
  }
  if !replaced { result = result.push(Entry(key: key, body: body)) }
  result
}

proc drop_entry(found: List[Entry], key: Str) -> List[Entry] {
  [each for each in found if each.key != key]
}

proc closure(profile: Str = "headless-usr") -> List[Entry] {
  var found = [dir_entry("node_modules")]
  for pair in PACKAGES { found = found.push(file_entry(f"node_modules/{pair[0]}/package.json", manifest(pair[0], pair[1]))) }
  found = found.push(file_entry("node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js", "cli\n"))
  found = found.push(file_entry(if profile == "full" { "node_modules/pi-subagents/index.ts" } else { "node_modules/pi-subagents/index.js" }, "subagents\n"))
  found = found.push(file_entry("node_modules/pi-muse-subscription/src/index.js", "muse\n"))
  found = found.push(file_entry("node_modules/pi-devin-local/extensions/index.js", "devin\n"))
  found.push(file_entry("node_modules/.bin/pi", SHELL))
}

proc closure_with(profile: Str, changes: List[List[Str]]) -> List[Entry] {
  var found = closure(profile)
  for change in changes { found = put_entry(found, f"node_modules/{change[0]}", change[1]) }
  found
}

proc members_of(found: List[Entry], modes: Map[Int], plain: Bool = false) -> Result[List[kit.Member], Error] {
  var parts: List[kit.Member] = []
  for each in found {
    let fallback = if each.body == null { 0o755 } else { 0o644 }
    let mode = if plain { 0o644 } else { modes.get(each.key) ?? fallback }
    if each.body == null {
      parts = parts.push(kit.dir(each.key, mode))
    } else if each.key.starts_with("fifo:") {
      parts = parts.push(kit.fifo(each.key[5..each.key.byte_len()], mode))
    } else if each.key.starts_with("link:") or each.key.starts_with("hard:") {
      let rest = each.key[5..each.key.byte_len()]
      let at = rest.find("=") ?? rest.byte_len()
      let name = rest[0..at]
      let target = rest[at + 1..rest.byte_len()]
      parts = parts.push(if each.key.starts_with("link:") { kit.symlink(name, target, mode) } else { kit.hardlink(name, target, mode) })
    } else {
      parts = parts.push(kit.file(each.key, bytes.from_text(each.body ?? ""), mode))
    }
  }
  Ok(parts)
}

proc memo_key(found: List[Entry], modes: Map[Int]) -> Str {
  let rows = [f"{each.key}={each.body ?? "<dir>"}" for each in found]
  let kept = [f"{name}:{modes.get(name) ?? 0}" for name in modes.keys()]
  rows.join(separator: "\n") + "\n--\n" + kept.join(separator: "\n")
}

proc pack(c: xp.Case, found: List[Entry], modes: Map[Int] = {}) -> Result[Bytes, Error] {
  let key = memo_key(found, modes)
  let remembered = kit.root_at(c, "pack-memo.txt")
  let archive_memo = kit.root_at(c, "pack-memo.bin")
  if xp.has_file(remembered) and xp.has_file(archive_memo) and remembered.read_text()? == key { return Ok(archive_memo.read_bytes()?) }
  let packed = kit.compressed(kit.tar(members_of(found, modes)?)?, "xz", fp"{c.scratch}/pack")?
  kit.put_bytes(archive_memo, packed)?
  remembered.write(key)?
  Ok(packed)
}

type Release = {members: List[Entry]? = null, profile: Str = "headless-usr", version: Str = "1.10.0", revision: Str = REVISION, url: Str = URL,
                raw: Bytes? = null, modes: Map[Int] = {}, pin: List[List[Str]] = [], provenance: List[List[Str]] = [], sums: Str? = null,
                provenance_entry: List[List[Str]] = [], provenance_raw: Bytes? = null, serve: Bool = true, serve_archive: Bytes? = null,
                pinned: Bytes? = null, drop: List[Str] = []}

proc slashless(text: Str) -> Str {
  var found = text
  while found.ends_with("/") { found = found[0..found.byte_len() - 1] }
  found
}

proc parts_path(c: xp.Case, name: Str) -> Path {
  kit.root_at(c, f"parts-{name}")
}

proc part(c: xp.Case, name: Str) -> Result[Str, Error] {
  Ok(parts_path(c, name).read_text()?)
}

proc sha_of(c: xp.Case) -> Result[Str, Error] {
  part(c, "sha")
}

proc pin_release(c: xp.Case, r: Release) -> Result[Unit, Error] {
  let key = target_key()?
  let triple = TRIPLES.get(key)?
  let kept = [each for each in r.members ?? closure(r.profile) if each.key not in r.drop]
  let body = r.pinned ?? r.raw ?? pack(c, kept, r.modes)?
  let asset = f"pi-{r.profile}-{r.version}-{triple}.tar.xz"
  let sha = body.sha256().hex()
  let size = body.len()
  let entry_pairs = applied([["\"target\"", quote(triple)?], ["\"profile\"", quote(r.profile)?], ["\"archive\"", quote(asset)?], ["\"sha256\"", quote(sha)?], ["\"bytes\"", f"{size}"]], r.provenance_entry)?
  let document = applied([["\"schema\"", "1"], ["\"builder_revision\"", quote(r.revision)?], ["\"version\"", quote(r.version)?],
                          ["\"targets\"", object_text([[quote(triple)?, object_text(entry_pairs)]])]], r.provenance)?
  let provenance = r.provenance_raw ?? bytes.from_text(object_text(document))
  let wanted_entry = object_text([["\"archive\"", quote(asset)?], ["\"sha256\"", quote(sha)?], ["\"bytes\"", f"{size}"]])
  let wanted = applied([["\"schema\"", "1"], ["\"release_url\"", quote(r.url)?], ["\"builder_revision\"", quote(r.revision)?], ["\"profile\"", quote(r.profile)?],
                        ["\"version\"", quote(r.version)?], ["\"provenance_sha256\"", quote(provenance.sha256().hex())?],
                        ["\"targets\"", object_text([[quote(key)?, wanted_entry]])]], r.pin)?
  let pin_file = kit.root_at(c, "pin.json")
  kit.set_env(c, "USR_PI_RUNTIME_PIN", pin_file.display())?
  if xp.kind_at(pin_file) == "dir" { pin_file.remove()? }
  pin_file.write(object_text(wanted))?
  let served = r.serve_archive ?? body
  let sums = r.sums ?? f"{sha}  {asset}\n"
  if r.serve {
    let base = slashless(r.url) + "/"
    let listing = kit.release_file(c, "provenance.json", provenance)?
    let sums_file = kit.release_file(c, "SHA256SUMS", bytes.from_text(sums))?
    let asset_file = kit.release_file(c, asset, served)?
    var offered: Map[Any] = kit.one(base + "provenance.json", kit.from_file(listing))
    offered = offered.set(base + "SHA256SUMS", kit.from_file(sums_file))
    offered = offered.set(base + asset, kit.from_file(asset_file))
    kit.offer(c, offered)?
  }
  parts_path(c, "archive").write(asset)?
  parts_path(c, "sha").write(sha)?
  parts_path(c, "pin").write(object_text(wanted))?
  kit.put_bytes(parts_path(c, "body"), body)?
  Ok()
}

proc pi_reader(location: Path) -> Result[Bytes?, Error] {
  let data = kit.readable(location)?
  guard let found = data else { return Ok(null) }
  let name = location.name()
  if name in BRIDGE_CONFIG {
    let root = location.display().split("/root/home/")[0] + "/root"
    let owner = json.decode(found.utf8()?)?.require(Map[Any])?
    let config = json.decode(fp"{root}/home/{BRIDGE_CONFIG.get(name)?}".read_text()?)?.require(Map[Any])?
    let entry = config.get("mcpServers")?.require(Map[Any])?.get("pi-subagent-bridge")?
    let fingerprint = bytes.from_text(json.encode(entry)?).sha256().hex()
    let judged = owner.set("fingerprint", if owner.get("fingerprint")?.require(Str)? == fingerprint { "current" } else { "stale" })
    let text = sync_json_text.render_flat(sync_json_text.tokens(json.encode(judged)?)?, true)? + "\n"
    let rendered: Bytes? = bytes.from_text(text)
    return Ok(rendered)
  }
  if name != ".usr-pi-release.json" { return Ok(found) }
  let pieces = found.utf8()?.split("\"sha256\": \"")
  let tail = regex.compile("\"([^\"]+)\": \\{\"mode\": [0-9]+, $")?
  let hex = regex.compile("^[0-9a-f]{64}\"\\}")?
  var text = pieces[0]
  for index in range(pieces.len() - 1) {
    let before = pieces[index]
    let piece = pieces[index + 1]
    if tail.matches(before) and hex.matches(piece) {
      let member = fp"{location.parent()}/{tail.captures(before)[1]}"
      let current = xp.has_file(member) and member.read_bytes()?.sha256().hex() == piece[0..64]
      text += "\"sha256\": \"" + (if current { "current" } else { "stale" }) + piece[64..piece.byte_len()]
    } else {
      text += "\"sha256\": \"" + piece
    }
  }
  let rendered: Bytes? = bytes.from_text(text)
  Ok(rendered)
}

proc prefix_at(c: xp.Case) -> Path {
  kit.home_at(c, ".local/share/pi-runtime")
}

proc pi_setup(c: xp.Case) -> Result[Unit, Error] {
  kit.node_setup(c)?
  kit.set_env(c, "USR_PI_RUNTIME_PIN", kit.root_at(c, "pin.json").display())?
  kit.set_env(c, "PI_CODING_AGENT_DIR", kit.root_at(c, "pi-agent").display())
}

proc journey(c: xp.Case, steps: List[kit.Step], changes: List[kit.Step] = [], unordered: List[Str] = []) -> Result[List[kit.Obs], Error] {
  kit.journey(c, doer, steps, changes, unordered, pi_reader)
}

proc refused_pi(c: xp.Case, label: Str, changes: List[kit.Step], detail: Str, status: Int = 1) -> Result[kit.Obs, Error] {
  let outcome = kit.refusal(c, doer, PI, changes, detail, status, pi_reader)?
  xp.same(f"{label} state", kit.states(outcome.report)?[outcome.report.len() - 1], "failed")?
  Ok(outcome)
}

proc ready(release: Release = Release()) -> kit.Step {
  kit.act("ready", release)
}

proc release_of(arg: Any) -> Result[Release, Error] {
  Ok(arg.require(Release)?)
}

proc ready_with(c: xp.Case, r: Release) -> Result[Unit, Error] {
  kit.current_node(c)?
  pin_release(c, r)
}

proc map_arg(arg: Any) -> Result[Map[Str], Error] {
  Ok(arg.require(Map[Str])?)
}

const NONE: Map[Str] = {}

proc opts(key: Str, value: Str) -> Map[Str] {
  NONE.set(key, value)
}

proc pin_edit(c: xp.Case, key: Str, value: Str, entry: Bool) -> Result[Unit, Error] {
  let location = kit.root_at(c, "pin.json")
  var document = json.decode(location.read_text()?)?.require(Map[Any])?
  let decoded = json.decode(value)?
  if entry {
    let targets = document.get("targets")?.require(Map[Any])?
    let name = target_key()?
    let updated = targets.get(name)?.require(Map[Any])?.set(key, decoded)
    document = document.set("targets", targets.set(name, updated))
  } else {
    document = document.set(key, decoded)
  }
  location.write(json.encode(document)?)
}

proc pi_change(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  let home = kit.home_at(c, "")
  let sha = if xp.has_file(parts_path(c, "sha")) { sha_of(c)? } else { "" }
  let prefix = prefix_at(c)
  match name {
    "pin" => pin_release(c, release_of(arg)?)
    "ready" => ready_with(c, release_of(arg)?)
    "unlink_pi" => kit.home_at(c, ".local/bin/pi").unlink()
    "mark" => {
      let marks = kit.root_at(c, "marks.txt")
      let before = if xp.has_file(marks) { marks.read_text()? } else { "" }
      let stamp = fs.stat(fp"{prefix}/releases/{sha}/.usr-pi-release.json")?.mtime_ns
      marks.write(before + f"{stamp}\n")
    }
    "repin" => pin_release(c, Release(revision: NINES, pinned: parts_path(c, "body").read_bytes()?))
    "edit_pin" => {
      ready_with(c, Release())?
      let o = map_arg(arg)?
      pin_edit(c, o.get("key")?, o.get("value")?, false)
    }
    "edit_entry" => {
      ready_with(c, Release())?
      let o = map_arg(arg)?
      pin_edit(c, o.get("key")?, o.get("value")?, true)
    }
    "overwrite_pin" => {
      ready_with(c, Release())?
      kit.root_at(c, "pin.json").write(map_arg(arg)?.get("text")?)
    }
    "missing_target" => {
      ready_with(c, Release())?
      let location = kit.root_at(c, "pin.json")
      let document = json.decode(location.read_text()?)?.require(Map[Any])?
      let empty: Map[Any] = {}
      location.write(json.encode(document.set("targets", empty))?)
    }
    "no_pin" => {
      ready_with(c, Release())?
      kit.root_at(c, "pin.json").unlink()
    }
    "pin_directory" => {
      ready_with(c, Release())?
      kit.root_at(c, "pin.json").unlink()?
      kit.root_at(c, "pin.json").mkdir(parents: true)
    }
    "relative_pin" => {
      ready_with(c, Release())?
      kit.set_env(c, "USR_PI_RUNTIME_PIN", "relative/pin.json")
    }
    "no_node" => {
      ready_with(c, Release())?
      kit.home_at(c, ".local/share/nodejs").remove()?
      for each in ["node", "npm", "npx"] { kit.home_at(c, f".local/bin/{each}").unlink()? }
      Ok()
    }
    "old_node" => {
      ready_with(c, Release())?
      kit.script(c, "bin/node", "#!/bin/sh\nprintf '%s\\n' 26.11.0\n")?
      kit.home_at(c, ".local/share/nodejs").remove()?
      for each in ["node", "npm", "npx"] { kit.home_at(c, f".local/bin/{each}").unlink()? }
      let _ = kit.node_home(c, kit.release_name("new")?, kit.NodeHome(npm: "11.1.0", version: "26.11.0"))?
      Ok()
    }
    "foreign" => {
      ready_with(c, Release())?
      kit.home_at(c, ".local/bin/pi").write(SHELL)
    }
    "elsewhere" => {
      ready_with(c, Release())?
      kit.home_at(c, ".local/bin/pi").symlink(to: kit.root_at(c, "elsewhere"))?
      kit.home_at(c, ".local/state/dl").mkdir(parents: true)?
      kit.home_at(c, ".local/state/dl/pi").write("x\n")
    }
    "without_state" => {
      ready_with(c, Release())?
      kit.home_at(c, ".local/bin/pi").symlink(to: fp"{prefix}/current/bin/pi")
    }
    "drop_auth_agent_dir" => kit.drop_env(c, "PI_CODING_AGENT_DIR")
    else => pi_change_more(c, name, arg)
  }
}

proc repeated(text: Str, count: Int) -> Str {
  var found = ""
  var chunk = text
  var rest = count
  while rest > 0 {
    if rest % 2 == 1 { found += chunk }
    chunk += chunk
    rest = rest / 2
  }
  found
}

proc jstr(text: Str) -> Str {
  "\"" + text + "\""
}

proc archive_url(c: xp.Case) -> Result[Str, Error] {
  Ok(URL + part(c, "archive")?)
}

proc replace_archive(c: xp.Case, label: Str, body: Bytes) -> Result[Unit, Error] {
  let file = kit.release_file(c, label, body)?
  kit.offer(c, kit.one(archive_url(c)?, kit.from_file(file)))
}

proc sums_variant(c: xp.Case, variant: Str) -> Result[Unit, Error] {
  let sha = sha_of(c)?
  let asset = part(c, "archive")?
  let text = match variant {
    "disagree" => f"{repeated("0", 64)}  {asset}\n"
    "missing" => "\n"
    "duplicated" => f"{sha}  {asset}\n{sha}  {asset}\n"
    else => f"{sha} *{asset}\n"
  }
  let file = kit.release_file(c, "SHA256SUMS", bytes.from_text(text))?
  kit.offer(c, kit.one(URL + "SHA256SUMS", kit.from_file(file)))
}

proc marked(c: xp.Case) -> Result[Unit, Error] {
  fp"{prefix_at(c)}/releases".mkdir(parents: true)?
  fp"{prefix_at(c)}/.usr-pi-releases".touch(true)
}

proc receipt_set(receipt: Path, outer: Str?, key: Str, value: Str) -> Result[Unit, Error] {
  let found = sync_json_text.tokens(receipt.read_text()?)?
  var start = 0
  if let name = outer {
    guard let at = sync_json_text.lookup(found, 0, name) else { return xp.fail(f"receipt has no {name}") }
    start = at
  }
  let edited = sync_json_text.set_member(found, start, key, sync_json_text.tokens(value)?)
  receipt.write(sync_json_text.render_flat(edited, true)?)
}

proc other_key() -> Result[Str, Error] {
  let here = target_key()?
  let others = [name for name in ["darwin-arm64", "linux-x64", "linux-arm64"] if name != here]
  Ok(others[0])
}

proc tamper(c: xp.Case, which: Str) -> Result[Unit, Error] {
  let release = fp"{prefix_at(c)}/releases/{sha_of(c)?}"
  let receipt = fp"{release}/.usr-pi-release.json"
  match which {
    "content" => fp"{release}/bin/pi".write(SHELL)
    "mode" => kit.set_mode(fp"{release}/bin/pi", 0o700)
    "link" => {
      fp"{release}/node_modules/pi-subagents/index.js".unlink()?
      fp"{release}/node_modules/pi-subagents/index.js".symlink(to: Path("elsewhere"))
    }
    "extra_link" => fp"{release}/extra-link".symlink(to: Path("pi"))
    "target" => receipt_set(receipt, null, "target", jstr(other_key()?))
    "profile" => receipt_set(receipt, "pin", "profile", jstr("full"))
    "version" => receipt_set(receipt, "pin", "version", jstr("1.8.1"))
    "files" => receipt_set(receipt, null, "files", "{}")
    "no_files" => receipt_set(receipt, null, "files", "null")
    "pin_shape" => receipt_set(receipt, null, "pin", "{}")
    "no_receipt" => receipt.unlink()
    "retarget" => {
      fp"{prefix_at(c)}/current".unlink()?
      fp"{prefix_at(c)}/current".symlink(to: Path(f"releases/{repeated("0", 64)}"))
    }
    else => xp.fail(f"unknown tamper: {which}")
  }
}

proc desktop(c: xp.Case, switches: Map[Str]) -> Result[Unit, Error] {
  ready_with(c, Release())?
  kit.set_env(c, "DL_PROFILE", "desktop")?
  let location = kit.root_at(c, "harnesses.json")
  var current = json.read(location)?.require(Map[Any])?
  for name in current.keys() { current = current.set(name, true) }
  for name in switches.keys() { current = current.set(name.replace("_", with: "-"), switches.get(name)? == "true") }
  json.write(location, current)?
  let settings = kit.root_at(c, "dotfiles/base/.pi/agent/settings.json")
  settings.parent().mkdir(parents: true)?
  if xp.kind_at(settings) == "" { fp"{xp.repository()?}/dotfiles/base/.pi/agent/settings.json".copy(to: settings)? }
  kit.home_at(c, ".pi/agent").mkdir(parents: true)
}

proc odd_data(c: xp.Case) -> Result[Unit, Error] {
  let data = kit.home_at(c, "odd data/it's")
  kit.set_env(c, "XDG_DATA_HOME", data.display())?
  pin_release(c, Release())?
  let release = fp"{data}/nodejs/{kit.release_name("new")?}"
  for member in kit.node_scripts(kit.node_version()?, "11.1.0") {
    kit.put_bytes(fp"{release}/{member.name}", member.data, 0o755)?
  }
  fp"{data}/nodejs/current".symlink(to: release)?
  for each in ["node", "npm", "npx"] {
    kit.home_at(c, f".local/bin/{each}").symlink(to: fp"{data}/nodejs/current/bin/{each}")?
  }
  Ok()
}

proc pi_change_more(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  let sha = if xp.has_file(parts_path(c, "sha")) { sha_of(c)? } else { "" }
  let prefix = prefix_at(c)
  let release = fp"{prefix}/releases/{sha}"
  match name {
    "unlist" => kit.unserve(c, URL + map_arg(arg)?.get("suffix")?)
    "status" => kit.offer(c, kit.one(URL + map_arg(arg)?.get("suffix")?, kit.from_status(404)))
    "archive_status" => kit.offer(c, kit.one(archive_url(c)?, kit.from_status(404)))
    "archive_unlist" => kit.unserve(c, archive_url(c)?)
    "oversize" => replace_archive(c, "big.tar.xz", bytes.concat([parts_path(c, "body").read_bytes()?, bytes.from_text("x")]))
    "short" => {
      let whole = parts_path(c, "body").read_bytes()?
      replace_archive(c, "short.tar.xz", whole[..whole.len() - 1])
    }
    "other" => {
      let whole = parts_path(c, "body").read_bytes()?
      let first = bytes.unpack_le(whole, 1, 0)?
      let flipped = bytes.from_ints([if first % 2 == 1 { first - 1 } else { first + 1 }])?
      replace_archive(c, "other.tar.xz", bytes.concat([flipped, whole[1..]]))
    }
    "symlinked_cache" => {
      kit.home_at(c, ".cache/usr").mkdir(parents: true)?
      kit.home_at(c, ".cache/usr/pi-releases").symlink(to: c.root)
    }
    "sums" => sums_variant(c, map_arg(arg)?.get("variant")?)
    "corrupt_cache" => {
      let target = kit.home_at(c, ".cache/usr/pi-releases")
      target.mkdir(parents: true)?
      fp"{target}/{sha}.tar.xz".write("junk")?
      fp"{target}/other.tar.xz".write("left alone")
    }
    "foreign_prefix" => fp"{prefix}/stray".mkdir(parents: true)
    "symlinked_prefix" => {
      prefix.parent().mkdir(parents: true)?
      prefix.symlink(to: c.root)
    }
    "symlinked_releases" => {
      prefix.mkdir(parents: true)?
      fp"{prefix}/releases".symlink(to: c.root)
    }
    "symlinked_marker" => {
      prefix.mkdir(parents: true)?
      fp"{prefix}/.usr-pi-releases".symlink(to: kit.root_at(c, "marker"))
    }
    "foreign_selection" => {
      marked(c)?
      fp"{prefix}/current".mkdir()
    }
    "modified_release" => {
      marked(c)?
      release.mkdir()?
      fp"{release}/stray".write("x")
    }
    "modified_receipt" => {
      marked(c)?
      release.mkdir()?
      fp"{release}/.usr-pi-release.json".write("{")
    }
    "release_is_a_file" => {
      marked(c)?
      release.write("x")
    }
    "prefix_is_a_file" => {
      prefix.parent().mkdir(parents: true)?
      prefix.write("x")
    }
    "legacy_runtime" => {
      let directory = kit.home_at(c, ".local/share/pi")
      fp"{directory}/bin".mkdir(parents: true)?
      if map_arg(arg)?.get("stamp")? == "yes" { fp"{directory}/{LEGACY}".write("{}")? }
      fp"{directory}/bin/pi".write(SHELL)
    }
    "legacy_state" => {
      kit.home_at(c, ".local/state/dl").mkdir(parents: true)?
      kit.home_at(c, ".local/state/dl/pi").write("legacy\n")?
      kit.home_at(c, ".local/bin/pi").symlink(to: kit.home_at(c, ".local/share/pi/bin/pi"))
    }
    "default_pin" => {
      kit.drop_env(c, "USR_PI_RUNTIME_PIN")?
      let location = kit.root_at(c, "tools/pi/runtime.pin.json")
      location.parent().mkdir(parents: true)?
      location.write(kit.root_at(c, "pin.json").read_text()?)
    }
    "absent_pin" => {
      location_remove(kit.root_at(c, "tools/pi/runtime.pin.json"))?
      kit.drop_env(c, "USR_PI_RUNTIME_PIN")
    }
    "fail_new_release" => {
      pin_release(c, Release(members: put_entry(closure(), "node_modules/extra", "new"), serve: false))?
      let nothing: Map[Any] = {}
      kit.serve(c, nothing)
    }
    "desktop" => desktop(c, map_arg(arg)?)
    "tamper" => tamper(c, map_arg(arg)?.get("kind")?)
    "state_text" => kit.home_at(c, ".local/state/dl/pi").write(map_arg(arg)?.get("text")?)
    "legacy_launcher" => {
      kit.home_at(c, ".local/bin/pi").unlink()?
      kit.home_at(c, ".local/bin/pi").symlink(to: kit.home_at(c, ".local/share/pi/bin/pi"))
    }
    "unlink_state" => kit.home_at(c, ".local/state/dl/pi").unlink()
    "odd_data" => odd_data(c)
    else => xp.fail(f"unknown change: {name}")
  }
}

proc location_remove(location: Path) -> Result[Unit, Error] {
  if xp.kind_at(location) != "" { location.unlink()? }
  Ok()
}

proc doer(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  pi_change(c, name, arg)
}

proc state_list(found: kit.Obs, name: Str) -> Result[List[Str], Error] {
  let names = kit.fields(found.report, "name")?
  let states = kit.states(found.report)?
  var matching: List[Str] = []
  for index in range(names.len()) {
    if names[index] == name { matching = matching.push(states[index]) }
  }
  Ok(matching)
}

proc last_state(found: kit.Obs) -> Result[Str, Error] {
  let states = kit.states(found.report)?
  Ok(states[states.len() - 1])
}

proc owns(found: kit.Obs, line: Str) -> Result[Unit, Error] {
  xp.expect(line in kit.owned_lines(found)?, f"the ownership record lacks {line}")
}

proc progress_has(found: kit.Obs, line: Str) -> Result[Unit, Error] {
  xp.expect(line in found.stderr, f"progress lacks {line}")
}

proc kind_of(found: kit.Obs, name: Str) -> Result[Str, Error] {
  kit.str_of(kit.entry(found, name)?[0])
}

proc mode_of(found: kit.Obs, name: Str) -> Result[Int, Error] {
  Ok(kit.entry(found, name)?[1].require(Int)?)
}

proc report_text(found: kit.Obs) -> Result[Str, Error] {
  Ok(json.encode(found.report)?)
}

proc release_dir(sha: Str) -> Str {
  f".local/share/pi-runtime/releases/{sha}"
}

proc install_repeat_and_heal(c: xp.Case) -> Result[Unit, Error] {
  pin_release(c, Release())?
  let sha = sha_of(c)?
  let asset = part(c, "archive")?
  let runs = journey(c, [kit.go(PI), kit.go(PI), kit.act("unlink_pi"), kit.go(PI)], [ready()])?
  let installed = runs[0]
  let current = runs[1]
  let healed = runs[2]
  var states: List[Str] = []
  for found in runs { states = states + state_list(found, "tool:pi")? }
  xp.same_json("pi states", states, ["applied", "current", "applied"])?
  xp.same_json("installed lines", [line for line in installed.stderr if "Pi" in line],
               [f"↓ Installing Pi runtime {asset} from {URL} ...", "✓ Installed Pi CLI, SDK and subagents from the pinned release (no npm)"])?
  xp.same_json("installed stdout", installed.stdout, [])?
  progress_has(current, "· pi is current (pinned release; no npm)")?
  let release = release_dir(sha)
  xp.same_json("launcher link", kit.entry(installed, ".local/bin/pi")?, kit.link_of("<root>/home/.local/share/pi-runtime/current/bin/pi"))?
  xp.same_json("current link", kit.entry(installed, ".local/share/pi-runtime/current")?, kit.link_of(f"releases/{sha}"))?
  xp.same("state kind", kind_of(installed, ".local/state/dl/pi")?, "file")?
  xp.same_int("launcher mode", mode_of(installed, f"{release}/bin/pi")?, 0o755)?
  xp.same_int("receipt mode", mode_of(installed, f"{release}/.usr-pi-release.json")?, 0o644)?
  xp.same("marker kind", kind_of(installed, ".local/share/pi-runtime/.usr-pi-releases")?, "file")?
  xp.same("lock kind", kind_of(installed, ".local/share/pi-runtime.install.lock")?, "file")?
  xp.same("cache kind", kind_of(installed, f".cache/usr/pi-releases/{sha}.tar.xz")?, "file")?
  xp.same_json("subagents entry", kit.entry(installed, f"{release}/node_modules/pi-subagents/index.js")?, kit.file_of(0o644, kit.sha_text("subagents\n")))?
  xp.same_json("healed launcher", kit.entry(healed, ".local/bin/pi")?, kit.entry(installed, ".local/bin/pi")?)?
  for found in [installed, healed] {
    owns(found, "D\t<root>/home/.local/share/pi-runtime")?
    owns(found, "F\t<root>/home/.local/bin/pi")?
    owns(found, "F\t<root>/home/.local/state/dl/pi")?
    owns(found, "F\t<root>/home/.local/share/pi-runtime.install.lock")?
  }
  owns(installed, "D\t<root>/home/.cache/usr/pi-releases")
}

proc release_directories_keep_the_set_group_id_bit(c: xp.Case) -> Result[Unit, Error] {
  kit.setgid_home(c)?
  pin_release(c, Release())?
  let tree = journey(c, [kit.go(PI)], [ready()])?[0].tree
  var released: List[Str] = []
  for name in tree.keys() {
    if name.starts_with(".local/share/pi-runtime/releases/") and tree.get(name)?[0] == "dir" { released = released.push(name) }
  }
  xp.expect([name for name in released if "/node_modules/" in name].len() > 0, "no release node_modules directory was observed")?
  var bits: Map[Any] = {}
  var missing: List[Str] = []
  for name in released {
    let mode = xp.mode_at(kit.home_at(c, name))?
    bits = bits.set(name, kit.octal_text(mode))
    if mode.bit_and(0o2000) == 0 { missing = missing.push(name) }
  }
  xp.check(c.fixture, bits)?
  xp.same_json("directories without the set-group-ID bit", missing, [])
}

proc receipt_and_launcher_bytes(c: xp.Case) -> Result[Unit, Error] {
  pin_release(c, Release())?
  kit.reset_home(c)?
  kit.home_at(c, ".local/bin").mkdir(parents: true)?
  ready_with(c, Release())?
  let _ = kit.sync_with(c, ["tools", "pi", "--json"])?
  let release = fp"{prefix_at(c)}/releases/{sha_of(c)?}"
  let receipt_path = fp"{release}/.usr-pi-release.json"
  let receipt_bytes = receipt_path.read_bytes()?
  let launcher = fp"{release}/bin/pi".read_text()?
  let normalized = pi_reader(receipt_path)?
  guard let shown = normalized else { return xp.fail("the receipt is unreadable") }
  let seen: Map[Any] = {receipt: shown.utf8()?, launcher: launcher}
  xp.check(c.fixture, seen)?
  let receipt = json.decode(receipt_bytes.utf8()?)?.require(Map[Any])?
  xp.same_json("receipt keys", receipt.keys() |> sort() |> collect(), ["files", "pin", "target"])?
  xp.has("receipt files", receipt_bytes.utf8()?, "\"files\": {\"bin/pi\": {\"mode\": 493, \"sha256\": \"")?
  xp.same_json("receipt pin", receipt.get("pin")?, json.decode(part(c, "pin")?)?)?
  xp.expect(launcher.starts_with("#!/bin/sh\n# Bundled in usr;"), "the launcher does not start with the bundled header")?
  xp.has("launcher", launcher, "export PI_OFFLINE=1 PI_SKIP_VERSION_CHECK=1 PI_PROGRAM_STATUS=1\n")?
  xp.has("launcher", launcher, "\nesac\nexec node ")?
  xp.expect("pi-devin-local" not in launcher, "Devin must not load in Pi")
}

proc uninstall_removes_every_managed_path(c: xp.Case) -> Result[Unit, Error] {
  for relative in ["host/alpine/tools-server.txt", "host/macos/Brewfile"] {
    fp"{c.root}/{relative}".parent().mkdir(parents: true)?
    fp"{xp.repository()?}/{relative}".copy(to: fp"{c.root}/{relative}")?
  }
  kit.script(c, "bin/brew", "#!/bin/sh\nexit 1\n")?
  pin_release(c, Release())?
  kit.reset_home(c)?
  kit.home_at(c, ".local/bin").mkdir(parents: true)?
  ready_with(c, Release())?
  let _ = kit.sync_with(c, ["tools", "python3"])?
  let _ = kit.sync_with(c, ["tools", "pi"])?
  let home = kit.home_at(c, "")
  let payload = kit.home_at(c, ".local/bin/python3.15").resolve()?.parent().parent()
  fp"{payload}/bin/__pycache__".mkdir()?
  fp"{payload}/bin/__pycache__/site.cpython-315.pyc".write("written by running python3")?
  let cache = kit.home_at(c, ".cache/usr/pi-releases")
  fp"{cache}/companions-mcp.tar.xz".write("archive another tool cached")?
  fp"{cache}/SHA256SUMS".write("sums another tool wrote\n")?
  let owned = kit.home_at(c, ".local/state/sync/dl-owned")
  var recorded: List[List[Str]] = []
  for line in owned.read_text()?.lines() {
    let at = line.find("\t") ?? 0
    recorded = recorded.push([line[0..at], line[at + 1..line.byte_len()]])
  }
  xp.expect(["D", cache.display()] in recorded, "the cache is not recorded as owned")?
  xp.expect(["D", payload.display()] in recorded, "the python payload is not recorded as owned")?
  let install_lock = kit.home_at(c, ".local/share/pi-runtime.install.lock")
  xp.expect(["F", install_lock.display()] in recorded, "the Pi install lock is not recorded as owned")?
  xp.verify(kit.env_of(c)?, c.root)?
  let doctor = xp.exec(["/bin/sh", fp"{c.root}/sync".display(), "doctor"], kit.env_of(c)?, c.root, limit: 300s)?
  xp.has("doctor", doctor.out, "ok: uninstall would remove every recorded path (0 drifted, 0 unverified)")?
  let _ = kit.sync_with(c, ["uninstall"])?
  var left: List[Str] = []
  for pair in recorded {
    if pair[0] != "E" and xp.kind_at(Path(pair[1])) != "" { left = left.push(pair[1]) }
  }
  xp.same_json("paths left after uninstall", left, [])?
  xp.expect(!xp.has_entry(install_lock), "uninstall left the Pi install lock")?
  xp.same("ownership record", xp.kind_at(owned), "")
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  let name = case_name("test_install_repeat_and_heal_match_python")
  let opened = xp.open_fixture(MODULE, name, c.root, fp"{c.scratch}/source-observed")?
  let recorded = (opened.recorded ?? []).require(List[Any])?
  let first = recorded[0].require(Map[Any])?
  let tree = first.get("tree")?.require(Map[Any])?
  let corrupted = first.set("tree", tree.set("extra", "unexpected entry"))
  let directory = fp"{c.scratch}/corrupted"
  directory.mkdir(parents: true)?
  for host in ["darwin", "linux"] { fp"{directory}/{name}.{host}.json".write(json.encode([corrupted])?)? }
  pin_release(c, Release())?
  let fixture = xp.open_fixture(MODULE, name, c.root, fp"{c.scratch}/corrupted-observed", directory)?
  let other = {...c, fixture: fixture}
  let outcome = journey(other, [kit.go(PI)], [ready()])
  match outcome {
    Ok(_) => xp.fail("corrupted recording: expected a failure")
    Err(e) => xp.has("corrupted recording", e.message, "observation 1 of")
  }
}

proc full_profile_modes_and_links(c: xp.Case) -> Result[Unit, Error] {
  var modes: Map[Int] = {}
  modes = modes.set("node_modules/pi-subagents/index.ts", 0).set("node_modules/pi-devin-local/extensions/index.js", 0o4755).set("node_modules/pi-muse-subscription/src/index.js", 0o600)
  let members = put_entry(put_entry(closure("full"), "node_modules/emptydir", null), "link:node_modules/pi-subagents/alias.ts=index.ts", "")
  let release_of_full = Release(profile: "full", modes: modes, members: members)
  pin_release(c, release_of_full)?
  let tree = journey(c, [kit.go(PI)], [ready(release_of_full)])?[0]
  let release = release_dir(sha_of(c)?)
  xp.same_int("index.ts mode", mode_of(tree, f"{release}/node_modules/pi-subagents/index.ts")?, 0o644)?
  xp.same_int("devin mode", mode_of(tree, f"{release}/node_modules/pi-devin-local/extensions/index.js")?, 0o755)?
  xp.same_int("muse mode", mode_of(tree, f"{release}/node_modules/pi-muse-subscription/src/index.js")?, 0o600)?
  xp.same("emptydir kind", kind_of(tree, f"{release}/node_modules/emptydir")?, "dir")?
  xp.same_json("alias", kit.entry(tree, f"{release}/node_modules/pi-subagents/alias.ts")?, kit.link_of("index.ts"))?
  xp.same_int("release mode", mode_of(tree, release)?, mode_of(tree, f"{release}/node_modules")?)
}

proc paths_that_need_shell_quoting(c: xp.Case) -> Result[Unit, Error] {
  pin_release(c, Release())?
  let outcome = journey(c, [kit.go(PI)], [kit.act("odd_data")])?[0]
  let data = kit.home_at(c, "odd data/it's")
  let launcher = fp"{data}/pi-runtime/releases/{sha_of(c)?}/bin/pi".read_text()?
  xp.has("quoted launcher", launcher, "'\"'\"'")?
  xp.same("last state", last_state(outcome)?, "applied")
}

proc unchanged_install_does_not_touch_the_receipt(c: xp.Case) -> Result[Unit, Error] {
  pin_release(c, Release())?
  let _ = journey(c, [kit.go(PI), kit.act("mark"), kit.go(PI), kit.act("mark")], [ready()])?
  let marks = [line for line in kit.root_at(c, "marks.txt").read_text()?.lines() if line != ""]
  xp.same_int("marks", marks.len(), 2)?
  xp.same("receipt mtime", marks[0], marks[1])
}

proc old_pi_generations_are_pruned(c: xp.Case) -> Result[Unit, Error] {
  kit.reset_home(c)?
  kit.home_at(c, ".local/bin").mkdir(parents: true)?
  kit.current_node(c)?
  var shas: List[Str] = []
  var runs: List[kit.Obs] = []
  for number in [1, 2, 3] {
    pin_release(c, Release(members: closure_with("headless-usr", [["pi-devin-local/extensions/index.js", f"devin{number}\n"]])))?
    shas = shas.push(sha_of(c)?)
    runs = runs.push(kit.step(c, PI, 0, "tools", pi_reader)?)
  }
  xp.expect(shas[0] != shas[1] and shas[1] != shas[2] and shas[0] != shas[2], "the generations are not distinct")?
  let listed = regex.compile("^\\.local/share/pi-runtime/releases/[0-9a-f]{64}$")?
  let expected = [[shas[0]], [shas[0], shas[1]], [shas[1], shas[2]]]
  for index in range(3) {
    var found: List[Str] = []
    for name in runs[index].tree.keys() {
      if listed.matches(name) { found = found.push(name.split("/")[4]) }
    }
    xp.same_json(f"releases {index}", found |> sort() |> collect(), expected[index] |> sort() |> collect())?
  }
  xp.same_json("selection", kit.entry(runs[2], ".local/share/pi-runtime/current")?, kit.link_of(f"releases/{shas[2]}"))?
  xp.lacks("ownership", kit.owned_lines(runs[2])?.join(separator: "\n"), shas[0])
}

proc repinning_the_same_archive_rewrites_the_receipt(c: xp.Case) -> Result[Unit, Error] {
  pin_release(c, Release())?
  let runs = journey(c, [kit.go(PI), kit.act("repin"), kit.go(PI), kit.go(PI)], [ready()])?
  let first = runs[0]
  let second = runs[1]
  let third = runs[2]
  let sha = sha_of(c)?
  let receipt = f"{release_dir(sha)}/.usr-pi-release.json"
  xp.same_int("receipt mode", mode_of(second, receipt)?, 0o600)?
  xp.expect(kit.entry(second, receipt)?[2] != kit.entry(first, receipt)?[2], "the receipt was not rewritten")?
  xp.same_json("state digest", kit.entry(second, ".local/state/dl/pi")?[2], kit.sha_text(f"release:{NINES}:{sha}\n"))?
  xp.same_json("settled tree", third.tree, second.tree)
}

proc edit(key: Str, value: Str) -> kit.Step {
  kit.act("edit_pin", opts("key", key).set("value", value))
}

proc edit_entry(key: Str, value: Str) -> kit.Step {
  kit.act("edit_entry", opts("key", key).set("value", value))
}

proc overwritten(text: Str) -> kit.Step {
  kit.act("overwrite_pin", opts("text", text))
}

proc rows_of(rows: List[List[Any]]) -> Result[List[Row], Error] {
  var found: List[Row] = []
  for row in rows {
    found = found.push(Row(label: kit.str_of(row[0])?, changes: row[1].require(List[kit.Step])?, detail: kit.str_of(row[2])?))
  }
  Ok(found)
}

proc refused_rows(c: xp.Case, rows: List[Row]) -> Result[Unit, Error] {
  for row in rows {
    let _ = refused_pi(c, row.label, row.changes, row.detail)?
  }
  Ok()
}

proc refused_pins(c: xp.Case) -> Result[Unit, Error] {
  let identity = "invalid Pi release pin: invalid identity"
  let shape = "invalid Pi release pin: "
  let url = "\"https://pi.example.test/release/"
  let rows: List[List[Any]] = [
    ["no pin", [kit.act("no_pin")], "cannot read Pi release pin"], ["pin directory", [kit.act("pin_directory")], "Is a directory"],
    ["not json", [overwritten("{nope")], "Expecting property name enclosed in double quotes"],
    ["empty", [overwritten("")], "Expecting value: line 1 column 1 (char 0)"], ["array", [overwritten("[]")], shape],
    ["relative", [kit.act("relative_pin")], "USR_PI_RUNTIME_PIN must be absolute"],
    ["schema", [edit("schema", "2")], identity], ["schema type", [edit("schema", "\"1\"")], shape],
    ["bool schema", [edit("schema", "true")], shape], ["profile", [edit("profile", "\"slim\"")], identity],
    ["version", [edit("version", "\"1.8\"")], identity], ["revision", [edit("builder_revision", "\"abc\"")], identity],
    ["provenance digest", [edit("provenance_sha256", jstr(repeated("A", 64)))], identity],
    ["http host", [edit("release_url", "\"http://pi.example.test/release/\"")], identity],
    ["query", [edit("release_url", url + "?x=1\"")], identity], ["fragment", [edit("release_url", url + "#x\"")], identity],
    ["userinfo", [edit("release_url", "\"https://user@pi.example.test/release/\"")], identity],
    ["password", [edit("release_url", "\"https://:secret@pi.example.test/release/\"")], identity],
    ["scheme", [edit("release_url", "\"ftp://pi.example.test/release/\"")], identity],
    ["no host", [edit("release_url", "\"https:///release/\"")], identity],
    ["brackets", [edit("release_url", "\"https://[pi.example.test/release/\"")], "invalid Pi release pin: Invalid IPv6 URL"],
    ["no target", [kit.act("missing_target")], f"invalid Pi release pin: '{target_key()?}'"],
    ["archive name", [edit_entry("archive", "\"other.tar.xz\"")], identity], ["archive digest", [edit_entry("sha256", jstr(repeated("G", 64)))], identity],
    ["zero bytes", [edit_entry("bytes", "0")], identity], ["string bytes", [edit_entry("bytes", "\"9\"")], shape],
    ["bool bytes", [edit_entry("bytes", "true")], shape],
  ]
  refused_rows(c, rows_of(rows)?)
}

proc accepted_pin_locations(c: xp.Case) -> Result[Unit, Error] {
  for url in ["http://127.0.0.1/release/", "http://localhost/release/", "http://[::1]/release/", "HTTPS://pi.example.test/release/", "https://@pi.example.test/release/",
              "https://pi.example.test/release", "https://pi.example.test:8443/release/"] {
    let outcome = journey(c, [kit.go(PI)], [ready(Release(url: url))])?[0]
    xp.same(f"{url} state", last_state(outcome)?, "applied")?
  }
  Ok()
}

proc node_launcher_and_pi_auth_refusals(c: xp.Case) -> Result[Unit, Error] {
  let outside = "already exists outside dl management"
  let rows: List[List[Any]] = [["foreign launcher", [kit.act("foreign")], outside], ["foreign link", [kit.act("elsewhere")], outside],
                               ["link without state", [kit.act("without_state")], outside]]
  refused_rows(c, rows_of(rows)?)?
  for row in [["no node", "no_node"], ["old node", "old_node"]] {
    let outcome = journey(c, [kit.go(PI, 1)], [kit.act(row[1])])?[0]
    xp.same(f"{row[0]} state", last_state(outcome)?, "blocked")?
  }
  let installed = journey(c, [kit.go(PI)], [kit.act("drop_auth_agent_dir"), ready()])?[0]
  xp.expect("pi-auth" in kit.fields(installed.report, "name")?, "the report has no pi-auth task")
}

proc wrong_digest() -> Str {
  repeated("0", 64)
}

proc suffix_step(name: Str, suffix: Str) -> kit.Step {
  kit.act(name, opts("suffix", suffix))
}

proc raw_provenance(text: Str, pin: List[List[Str]] = []) -> kit.Step {
  ready(Release(provenance_raw: bytes.from_text(text), pin: pin))
}

proc provenance_with(key: Str, value: Str) -> kit.Step {
  ready(Release(provenance: [[key, value]]))
}

proc entry_with(key: Str, value: Str) -> kit.Step {
  ready(Release(provenance_entry: [[key, value]]))
}

proc sums_with(variant: Str) -> List[kit.Step] {
  [ready(), kit.act("sums", opts("variant", variant))]
}

proc release_acquisition_refusals(c: xp.Case) -> Result[Unit, Error] {
  let download = "cannot download the pinned Pi release from https://pi.example.test/release/ (Not Found); the existing Pi installation is unchanged"
  let unchanged = "(Not Found); the existing Pi installation is unchanged"
  let attribute = "AttributeError: '"
  let identity = "Pi provenance identity mismatch"
  let sums = "Pi release SHA256SUMS disagrees with pin"
  let mismatch = "Pi release archive hash or size mismatch"
  let size = "Pi release asset exceeds pinned size"
  let other = bytes.from_text("other").sha256().hex()
  let rows: List[List[Any]] = [
    ["no provenance", [ready(), suffix_step("unlist", "provenance.json")], "offline fixture has no https://pi.example.test/release/provenance.json"],
    ["provenance 404", [ready(), suffix_step("status", "provenance.json")], download],
    ["sums 404", [ready(), suffix_step("status", "SHA256SUMS")], unchanged],
    ["archive 404", [ready(), kit.act("archive_status")], unchanged],
    ["no archive", [ready(), kit.act("archive_unlist")], "offline fixture has no"],
    ["provenance digest", [raw_provenance("{}", [["provenance_sha256", jstr(other)]])], "Pi provenance digest mismatch"],
    ["provenance syntax", [raw_provenance("{broken")], "Expecting property name enclosed in double quotes"],
    ["provenance empty", [raw_provenance("")], "Expecting value: line 1 column 1 (char 0)"],
    ["provenance array", [raw_provenance("[]")], attribute + "list' object has no attribute 'get'"],
    ["provenance null", [raw_provenance("null")], attribute + "NoneType' object has no attribute 'get'"],
    ["provenance number", [raw_provenance("3")], attribute + "int' object has no attribute 'get'"],
    ["provenance string", [raw_provenance("\"x\"")], attribute + "str' object has no attribute 'get'"],
    ["provenance bool", [raw_provenance("true")], attribute + "bool' object has no attribute 'get'"],
    ["provenance too big", [raw_provenance(repeated(" ", 8 * 1024 * 1024 + 1))], size],
    ["schema", [provenance_with("schema", "2")], identity],
    ["revision", [provenance_with("builder_revision", jstr(repeated("1", 40)))], identity],
    ["version", [provenance_with("version", "\"9.9.9\"")], identity],
    ["targets empty", [provenance_with("targets", "{}")], identity],
    ["targets list", [provenance_with("targets", "[]")], attribute + "list' object has no attribute 'get'"],
    ["targets null", [provenance_with("targets", "null")], attribute + "NoneType' object has no attribute 'get'"],
    ["entry digest", [entry_with("sha256", jstr(wrong_digest()))], identity],
    ["entry profile", [entry_with("profile", "\"full\"")], identity],
    ["entry extra", [entry_with("extra", "true")], identity],
    ["sums disagree", sums_with("disagree"), sums], ["sums missing", sums_with("missing"), sums],
    ["sums duplicated", sums_with("duplicated"), sums], ["sums binary marker", sums_with("marker"), sums],
    ["archive too big", [ready(), kit.act("oversize")], size], ["archive short", [ready(), kit.act("short")], mismatch],
    ["archive altered", [ready(), kit.act("other")], mismatch], ["symlinked cache", [ready(), kit.act("symlinked_cache")], "refusing symlinked Pi cache"],
  ]
  refused_rows(c, rows_of(rows)?)
}

proc corrupt_cached_archive_is_replaced(c: xp.Case) -> Result[Unit, Error] {
  pin_release(c, Release())?
  let outcome = journey(c, [kit.go(PI)], [ready(), kit.act("corrupt_cache")])?[0]
  xp.same("cached archive", kind_of(outcome, f".cache/usr/pi-releases/{sha_of(c)?}.tar.xz")?, "file")?
  let _ = kit.entry(outcome, ".cache/usr/pi-releases/other.tar.xz")?
  Ok()
}

proc layout(label: Str, members: List[Entry], detail: Str) -> List[Any] {
  [label, [ready(Release(members: members))], detail]
}

proc archive_layout_refusals(c: xp.Case) -> Result[Unit, Error] {
  let base = closure()
  let unsafe = "unsafe Pi release archive member: "
  let traverse = "Pi archive traverses a link: "
  let chained = "unsafe or chained Pi archive link: "
  let missing = "Pi release missing required runtime packages"
  let rows: List[List[Any]] = [
    layout("outside node_modules", put_entry(base, "other/file", "x"), unsafe + "other/file"),
    layout("top level file", put_entry(base, "stray", "x"), unsafe + "stray"),
    layout("duplicate", put_entry(put_entry(base, "node_modules/dup", "a"), "node_modules/./dup", "b"), unsafe + "node_modules/dup"),
    layout("hardlink", put_entry(base, "hard:node_modules/h=node_modules/pi-subagents/index.js", ""), unsafe + "node_modules/h"),
    layout("hardlink escape", put_entry(base, "hard:node_modules/h=../x", ""), "unsafe archive member path: '../x'"),
    layout("absolute member", put_entry(base, "/etc/x", "x"), "unsafe archive member path: '/etc/x'"),
    layout("dotdot member", put_entry(base, "node_modules/../x", "x"), "unsafe archive member path: 'node_modules/../x'"),
    layout("absolute link", put_entry(base, "link:node_modules/l=/etc/passwd", ""), "unsafe archive link target: '/etc/passwd'"),
    layout("escaping link", put_entry(base, "link:node_modules/l=../../x", ""), "archive link escapes the root: '../../x'"),
    layout("empty link", put_entry(base, "link:node_modules/l=", ""), "unsafe archive link target: ''"),
    layout("dangling link", put_entry(base, "link:node_modules/l=missing", ""), chained + "node_modules/l"),
    layout("link to directory", put_entry(base, "link:node_modules/l=pi-subagents", ""), chained + "node_modules/l"),
    layout("chained links", put_entry(put_entry(base, "link:node_modules/a=b", ""), "link:node_modules/b=pi-subagents/index.js", ""), chained + "node_modules/a"),
    layout("below a link", put_entry(put_entry(base, "link:node_modules/l=pi-subagents/index.js", ""), "node_modules/l/x", "x"), traverse + "node_modules/l/x"),
    layout("below a file", put_entry(put_entry(base, "node_modules/f", "x"), "node_modules/f/g", "y"), traverse + "node_modules/f/g"),
    layout("fifo", put_entry(base, "fifo:node_modules/q", ""), "unsupported member type b'6' in 'node_modules/q'"),
    layout("old version", put_entry(base, "node_modules/pi-subagents/package.json", "{\"version\": \"0.1.0\"}"), missing),
    layout("no manifest", drop_entry(base, "node_modules/pi-devin-local/package.json"), missing),
    layout("non-string version", put_entry(base, "node_modules/pi-subagents/package.json", "{\"version\": 87}"), missing),
    layout("manifest array", put_entry(base, "node_modules/pi-subagents/package.json", "[]"), missing),
    layout("manifest syntax", put_entry(base, "node_modules/pi-subagents/package.json", "{"), missing),
    layout("no entry point", drop_entry(base, "node_modules/pi-subagents/index.js"), missing),
    layout("no muse entry", drop_entry(base, "node_modules/pi-muse-subscription/src/index.js"), missing),
    layout("no devin entry", drop_entry(base, "node_modules/pi-devin-local/extensions/index.js"), missing),
    layout("no cli", drop_entry(base, "node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"), missing),
  ]
  refused_rows(c, rows_of(rows)?)
}

proc truncated_tar(c: xp.Case) -> Result[Bytes, Error] {
  let plain = kit.tar(members_of(closure(), {}, true)?)?
  Ok(kit.compressed(plain[..1200], "xz", fp"{c.scratch}/pack")?)
}

proc unreadable_archives(c: xp.Case) -> Result[Unit, Error] {
  let junk = bytes.from_text("not an archive at all")
  let bodies: List[Bytes] = [junk, truncated_tar(c)?]
  for body in bodies {
    kit.reset_home(c)?
    kit.home_at(c, ".local/bin").mkdir(parents: true)?
    ready_with(c, Release(pinned: body))?
    let outcome = kit.step(c, PI, 1, "tools", pi_reader)?
    let seen: Map[Any] = {tree: outcome.tree, ownership: outcome.ownership}
    xp.check(c.fixture, seen)?
    xp.has("unreadable archive", report_text(outcome)?, f"install pi skipped: unsafe Pi release archive: {sha_of(c)?}.tar.xz: not a readable tar archive: ")?
  }
  Ok()
}

proc truncated_compression(c: xp.Case) -> Result[Unit, Error] {
  let whole = pack(c, closure())?
  let outcome = journey(c, [kit.go(PI, 1)], [ready(Release(pinned: whole[..whole.len() / 2]))])?[0]
  xp.has("truncated stream", report_text(outcome)?, "EOFError: Compressed file ended before the end-of-stream marker was reached")
}

proc prefix_refusals(c: xp.Case) -> Result[Unit, Error] {
  let foreign = "refusing foreign Pi release prefix"
  let symlink = "refusing foreign symlink in Pi release prefix"
  let modified = "existing Pi release is modified; preserve and inspect before retry"
  let rows: List[List[Any]] = [
    ["foreign prefix", [ready(), kit.act("foreign_prefix")], foreign], ["symlinked prefix", [ready(), kit.act("symlinked_prefix")], foreign],
    ["symlinked releases", [ready(), kit.act("symlinked_releases")], symlink], ["symlinked marker", [ready(), kit.act("symlinked_marker")], symlink],
    ["foreign selection", [ready(), kit.act("foreign_selection")], "refusing foreign Pi selection"],
    ["modified release", [ready(), kit.act("modified_release")], modified], ["modified receipt", [ready(), kit.act("modified_receipt")], modified],
    ["release is a file", [ready(), kit.act("release_is_a_file")], modified], ["prefix is a file", [ready(), kit.act("prefix_is_a_file")], foreign],
  ]
  pin_release(c, Release())?
  refused_rows(c, rows_of(rows)?)
}

proc legacy_runtime_is_kept_and_reported(c: xp.Case) -> Result[Unit, Error] {
  let legacy = kit.act("legacy_runtime", opts("stamp", "yes"))
  let outcome = journey(c, [kit.go(PI)], [ready(), legacy, kit.act("legacy_state")])?[0]
  xp.expect("! Previous vendored Pi runtime kept at <root>/home/.local/share/pi; remove it once the release runtime is confirmed (sync uninstall also removes it)" in outcome.stderr,
            "the legacy runtime warning is missing")?
  owns(outcome, "D\t<root>/home/.local/share/pi")?
  xp.same_json("launcher link", kit.entry(outcome, ".local/bin/pi")?, kit.link_of("<root>/home/.local/share/pi-runtime/current/bin/pi"))?
  let incomplete = journey(c, [kit.go(PI)], [ready(), kit.act("legacy_runtime", opts("stamp", "no"))])?[0]
  xp.same_json("incomplete warnings", [line for line in incomplete.stderr if line.starts_with("!")], [])?
  xp.expect("D\t<root>/home/.local/share/pi" not in kit.owned_lines(incomplete)?, "the incomplete legacy runtime is owned")
}

proc default_pin_location(c: xp.Case) -> Result[Unit, Error] {
  let outcome = journey(c, [kit.go(PI)], [ready(), kit.act("default_pin")])?[0]
  xp.same("last state", last_state(outcome)?, "applied")?
  let missing = journey(c, [kit.go(PI, 1)], [ready(), kit.act("absent_pin")])?[0]
  xp.has("missing pin", report_text(missing)?, "cannot read Pi release pin")
}

proc download_failure_leaves_the_existing_installation_alone(c: xp.Case) -> Result[Unit, Error] {
  pin_release(c, Release())?
  let old = sha_of(c)?
  let outcomes = journey(c, [kit.go(PI), kit.act("fail_new_release"), kit.go(PI, 1)], [ready()])?
  xp.has("unchanged", report_text(outcomes[outcomes.len() - 1])?, "the existing Pi installation is unchanged")?
  xp.same_json("launcher", kit.entry(outcomes[outcomes.len() - 1], ".local/bin/pi")?, kit.entry(outcomes[0], ".local/bin/pi")?)?
  let _ = kit.entry(outcomes[outcomes.len() - 1], f"{release_dir(old)}/bin/pi")?
  Ok()
}

proc desktop_bridge(c: xp.Case) -> Result[Unit, Error] {
  let rows: List[List[Any]] = [
    ["every switch on", opts("opencode_go", "false"), ["applied", "applied"], ["current", "current"]],
    ["bridge disabled", opts("pi_subagent_bridge", "false").set("opencode_go", "false"), ["current", "current"], ["current", "current"]],
    ["no pi", opts("pi", "false").set("opencode_go", "false"), ["applied", ""], ["current", ""]],
  ]
  for row in rows {
    let label = kit.str_of(row[0])?
    let steps = [kit.go([], 0, "bridge"), kit.go([], 0, "bridge")]
    let outcome = journey(c, steps, [kit.act("desktop", row[1])], ["stdout", "stderr", "log"])?
    for index in range(2) {
      let wanted = row[2 + index].require(List[Str])?
      xp.same_json(f"{label} claude-mcp {index}", state_list(outcome[index], "claude-mcp")?, [wanted[0]])?
      xp.same_json(f"{label} pi-mcp {index}", state_list(outcome[index], "pi-mcp")?, if wanted[1] == "" { [] } else { [wanted[1]] })?
    }
  }
  Ok()
}

proc large_closure(c: xp.Case) -> Result[Unit, Error] {
  var members = closure()
  for index in range(4000) { members = members.push(file_entry(f"node_modules/bulk/d{index % 40}/file{index}.js", f"module {index}\n")) }
  let big = Release(members: members)
  let outcome = journey(c, [kit.go(PI), kit.go(PI)], [ready(big)])?[0]
  xp.same("bulk file", kind_of(outcome, f"{release_dir(sha_of(c)?)}/node_modules/bulk/d27/file3987.js")?, "file")
}

proc tamper_step(kind: Str) -> kit.Step {
  kit.act("tamper", opts("kind", kind))
}

proc tampered_generations(c: xp.Case) -> Result[Unit, Error] {
  pin_release(c, Release())?
  for row in [["content", "content"], ["mode", "mode"], ["link", "link"], ["extra link", "extra_link"], ["target", "target"], ["profile", "profile"],
              ["version", "version"], ["files", "files"], ["no files", "no_files"], ["pin shape", "pin_shape"], ["no receipt", "no_receipt"]] {
    let outcome = journey(c, [kit.go(PI), tamper_step(row[1]), kit.go(PI, 1)], [ready()])?
    xp.has(f"{row[0]} refusal", report_text(outcome[outcome.len() - 1])?, "existing Pi release is modified; preserve and inspect before retry")?
  }
  let moved = journey(c, [kit.go(PI), tamper_step("retarget"), kit.go(PI)], [ready()])?
  xp.same_json("selection moved", kit.entry(moved[moved.len() - 1], ".local/share/pi-runtime/current")?, kit.link_of(f"releases/{sha_of(c)?}"))
}

proc unchanged_checks_follow_the_receipt_state_and_launcher(c: xp.Case) -> Result[Unit, Error] {
  let changes: List[List[Any]] = [["other state", kit.act("state_text", opts("text", "other\n"))], ["legacy launcher", kit.act("legacy_launcher")], ["no launcher", kit.act("unlink_pi")]]
  for row in changes {
    let label = kit.str_of(row[0])?
    let runs = journey(c, [kit.go(PI), row[1].require(kit.Step)?, kit.go(PI)], [ready()])?
    xp.same_json(f"{label} launcher", kit.entry(runs[1], ".local/bin/pi")?, kit.entry(runs[0], ".local/bin/pi")?)?
    xp.same_json(f"{label} state", kit.entry(runs[1], ".local/state/dl/pi")?[2], kit.entry(runs[0], ".local/state/dl/pi")?[2])?
  }
  let outcome = journey(c, [kit.go(PI), kit.act("unlink_state"), kit.go(PI, 1)], [ready()])?
  xp.has("no state", report_text(outcome[outcome.len() - 1])?, "already exists outside dl management")
}

proc cases() -> Result[List[Str], Error] {
  var found: List[Str] = []
  for short in TESTS { found = found.push(case_name(short)) }
  if kit.on_linux()? { found = found.push(case_name(SETGID)) }
  Ok(found)
}

const SETGID = "test_release_directories_keep_the_set_group_id_bit_their_home_passes_down_like_python"
const REPLAY_TEST = "test_a_corrupted_fixture_fails_the_replay"
const TESTS = ["test_install_repeat_and_heal_match_python", "test_receipt_and_launcher_bytes_match_python",
               "test_uninstall_removes_every_managed_path_after_python_runs_and_companions_write_the_cache", "test_a_corrupted_fixture_fails_the_replay",
               "test_full_profile_modes_and_links_match_python", "test_paths_that_need_shell_quoting_match_python",
               "test_unchanged_install_does_not_touch_the_receipt", "test_old_pi_generations_are_pruned_to_the_current_and_one_previous",
               "test_repinning_the_same_archive_rewrites_the_receipt_like_python", "test_refused_pins_match_python", "test_accepted_pin_locations_match_python",
               "test_node_launcher_and_pi_auth_refusals_match_python", "test_release_acquisition_refusals_match_python",
               "test_corrupt_cached_archive_is_replaced_like_python", "test_archive_layout_refusals_match_python", "test_unreadable_archives_are_refused",
               "test_truncated_compression_matches_python", "test_prefix_refusals_match_python", "test_legacy_runtime_is_kept_and_reported_like_python",
               "test_default_pin_location_matches_python", "test_download_failure_leaves_the_existing_installation_alone", "test_desktop_bridge_matches_python",
               "test_large_closure_matches_python", "test_tampered_generations_are_preserved_like_python", "test_unchanged_checks_follow_the_receipt_state_and_launcher"]

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  pi_setup(c)?
  let short = c.name[CLASS.byte_len() + 1..c.name.byte_len()]
  match short {
    "test_install_repeat_and_heal_match_python" => install_repeat_and_heal(c)
    "test_release_directories_keep_the_set_group_id_bit_their_home_passes_down_like_python" => release_directories_keep_the_set_group_id_bit(c)
    "test_receipt_and_launcher_bytes_match_python" => receipt_and_launcher_bytes(c)
    "test_uninstall_removes_every_managed_path_after_python_runs_and_companions_write_the_cache" => uninstall_removes_every_managed_path(c)
    "test_a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    "test_full_profile_modes_and_links_match_python" => full_profile_modes_and_links(c)
    "test_paths_that_need_shell_quoting_match_python" => paths_that_need_shell_quoting(c)
    "test_unchanged_install_does_not_touch_the_receipt" => unchanged_install_does_not_touch_the_receipt(c)
    "test_old_pi_generations_are_pruned_to_the_current_and_one_previous" => old_pi_generations_are_pruned(c)
    "test_repinning_the_same_archive_rewrites_the_receipt_like_python" => repinning_the_same_archive_rewrites_the_receipt(c)
    "test_refused_pins_match_python" => refused_pins(c)
    "test_accepted_pin_locations_match_python" => accepted_pin_locations(c)
    "test_node_launcher_and_pi_auth_refusals_match_python" => node_launcher_and_pi_auth_refusals(c)
    "test_release_acquisition_refusals_match_python" => release_acquisition_refusals(c)
    "test_corrupt_cached_archive_is_replaced_like_python" => corrupt_cached_archive_is_replaced(c)
    "test_archive_layout_refusals_match_python" => archive_layout_refusals(c)
    "test_unreadable_archives_are_refused" => unreadable_archives(c)
    "test_truncated_compression_matches_python" => truncated_compression(c)
    "test_prefix_refusals_match_python" => prefix_refusals(c)
    "test_legacy_runtime_is_kept_and_reported_like_python" => legacy_runtime_is_kept_and_reported(c)
    "test_default_pin_location_matches_python" => default_pin_location(c)
    "test_download_failure_leaves_the_existing_installation_alone" => download_failure_leaves_the_existing_installation_alone(c)
    "test_desktop_bridge_matches_python" => desktop_bridge(c)
    "test_large_closure_matches_python" => large_closure(c)
    "test_tampered_generations_are_preserved_like_python" => tampered_generations(c)
    "test_unchanged_checks_follow_the_receipt_state_and_launcher" => unchanged_checks_follow_the_receipt_state_and_launcher(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, [name for name in cases()? if name != case_name(REPLAY_TEST)], [case_name(REPLAY_TEST)], dispatch, args)
