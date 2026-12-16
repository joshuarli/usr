##! Install, keep or refuse the pinned Pi release closure, and bind the Pi bridge to it, as Python sync's `pi_release.py` and `pi_offline.py` do.

use sync_fetch
use sync_json_text
use sync_locked
use sync_node
use sync_ownership

const DOLLAR = r"$"
## The file name Python sync gave the legacy Pi runtime stamp.
export const LEGACY_STAMP = ".usr-pi-runtime.json"
## The file name inside a Pi release generation that records its pin, target and file inventory.
export const RECEIPT = ".usr-pi-release.json"
const PACKAGE_NAMES = ["@earendil-works/pi-coding-agent", "pi-subagents", "pi-muse-subscription", "pi-devin-local"]
const PACKAGE_VERSIONS = ["1.10.0", "0.90.0", "0.1.0", "0.4.2"]
const PROVENANCE_LIMIT = 8388608
const SUMS_LIMIT = 1048576

## A Pi install Python's `OfflinePiError` or a handled OS error refuses (`Refused`), or a download that fails (`Network`, carrying the reason `URLError` reports).
export error PiError = Refused | Network

type Artifact = {archive: Str, sha256: Str, bytes: Int, value: Map[Any]}

## A Pi release pin as `pi_release.load_pin` reads it; `value` is the document as decoded.
export type Pin = {schema: Int, release_url: Str, builder_revision: Str, profile: Str, version: Str, provenance_sha256: Str,
                   targets: Map[Artifact], value: Any}

type Member = {name: Str, kind: Str, link: Str}
type Listed = {raw: Str, kind: Str, link: Str}

proc refused(message: Str) -> Error {
  PiError.Refused(message)
}

pure python_repr(text: Str) -> Str {
  let quote = if "'" in text and "\"" not in text { "\"" } else { "'" }
  var body = text.replace("\\", with: "\\\\").replace("\n", with: "\\n").replace("\r", with: "\\r").replace("\t", with: "\\t")
  if quote == "'" { body = body.replace("'", with: "\\'") }
  quote + body + quote
}

pure shell_quote(text: Str) -> Str {
  return "''" when text == ""
  return text when text.delete("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_@%+=:,./-") == ""
  "'" + text.replace("'", with: "'\"'\"'") + "'"
}

pure rstrip_slashes(text: Str) -> Str {
  var out = text
  while out.ends_with("/") { out = out[0..out.count_chars() - 1] }
  out
}

pure triple_of(target: Str) -> Str {
  match target {
    "darwin-arm64" => "aarch64-apple-darwin"
    "linux-x64" => "x86_64-unknown-linux-musl"
    "linux-arm64" => "aarch64-unknown-linux-musl"
    else => ""
  }
}

## The platform key Python's `pi_offline.platform_key` derives for this host, or the refusal it raises.
export proc platform_key(site: sync_locked.Site) -> Result[Str, Error] {
  let machine = site.triple.split("-")[0]
  let arch = match machine {
    "x86_64" => "x64"
    "aarch64" => "arm64"
    else => ""
  }
  return Err(refused(f"no prebuilt Pi runtime for {site.platform}/{machine}")) when arch == ""
  Ok(f"{site.platform}-{arch}")
}

proc oserror_text(failure: Error, location: Path) -> Str {
  return f"[Errno 2] No such file or directory: '{location}'" when failure.errno == 2
  return f"[Errno 13] Permission denied: '{location}'" when failure.errno == 13
  return f"[Errno 21] Is a directory: '{location}'" when failure.errno == 21
  failure.message
}

proc field_str(fields: Map[Any], key: Str) -> Str? {
  let found = match fields.get(key) {
    Ok(value) => value
    Err(_) => { return null }
  }
  match found.require(Str) {
    Ok(text) => text
    Err(_) => null
  }
}

proc field_int(fields: Map[Any], key: Str) -> Int? {
  let found = match fields.get(key) {
    Ok(value) => value
    Err(_) => { return null }
  }
  match found.require(Int) {
    Ok(number) => number
    Err(_) => null
  }
}

proc artifact_of(value: Any) -> Artifact? {
  let fields = match value.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return null }
  }
  let name = if let found = field_str(fields, "archive") { found } else { return null }
  let sha256 = if let found = field_str(fields, "sha256") { found } else { return null }
  let size = if let found = field_int(fields, "bytes") { found } else { return null }
  Artifact(archive: name, sha256: sha256, bytes: size, value: fields)
}

proc parse_pin(value: Any) -> Pin? {
  let fields = match value.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return null }
  }
  let schema = if let found = field_int(fields, "schema") { found } else { return null }
  let release_url = if let found = field_str(fields, "release_url") { found } else { return null }
  let builder = if let found = field_str(fields, "builder_revision") { found } else { return null }
  let profile = if let found = field_str(fields, "profile") { found } else { return null }
  let version = if let found = field_str(fields, "version") { found } else { return null }
  let provenance = if let found = field_str(fields, "provenance_sha256") { found } else { return null }
  let listed = match fields.get("targets") {
    Ok(found) => match found.require(Map[Any]) {
      Ok(targets) => targets
      Err(_) => { return null }
    }
    Err(_) => { return null }
  }
  var targets: Map[Artifact] = {}
  for pair in listed {
    let artifact = if let found = artifact_of(pair.value) { found } else { return null }
    targets = targets.set(pair.key, artifact)
  }
  Pin(schema: schema, release_url: release_url, builder_revision: builder, profile: profile, version: version,
      provenance_sha256: provenance, targets: targets, value: value)
}

## Read a pin as `pi_release.load_pin` does, refusing an unreadable or malformed one.
export proc load_pin(location: Path) -> Result[Pin, Error] {
  let text = match location.read_text() {
    Ok(found) => found
    Err(failure) => { return Err(refused(f"cannot read Pi release pin {location}: {oserror_text(failure, location)}")) }
  }
  if let problem = sync_json_text.python_error(text) {
    return Err(refused(f"cannot read Pi release pin {location}: {problem}"))
  }
  let value = match json.decode(text) {
    Ok(found) => found
    Err(failure) => { return Err(refused(f"cannot read Pi release pin {location}: {failure.message}")) }
  }
  if let pin = parse_pin(value) { return Ok(pin) }
  Err(refused(f"invalid Pi release pin: {location}"))
}

proc identity_problem(pin: Pin, target: Str, entry: Artifact) -> Result[Str, Error] {
  let cleaned = pin.release_url.replace("\t", with: "").replace("\r", with: "").replace("\n", with: "")
  var trimmed = cleaned
  while trimmed.starts_with(" ") { trimmed = trimmed[1..trimmed.count_chars()] }
  let scheme_match = regex.compile("^([A-Za-z][A-Za-z0-9+.-]*):")?
  let scheme = if scheme_match.matches(trimmed) { trimmed.split(":", maxsplit: 1)[0].lower() } else { "" }
  let after = if scheme == "" { trimmed } else { trimmed[scheme.count_chars() + 1..trimmed.count_chars()] }
  let netloc = if after.starts_with("//") { after[2..after.count_chars()].split("/", maxsplit: 1)[0].split("?", maxsplit: 1)[0].split("#", maxsplit: 1)[0] } else { "" }
  return Ok("Invalid IPv6 URL") when ("[" in netloc and "]" not in netloc) or ("]" in netloc and "[" not in netloc)
  let tail = if after.starts_with("//") { after[2 + netloc.count_chars()..after.count_chars()] } else { after }
  let query = "?" in tail.split("#", maxsplit: 1)[0]
  let fragment = "#" in tail
  let at_parts = netloc.split("@")
  let userinfo = at_parts[0..at_parts.len() - 1].join(separator: "@")
  let hostinfo = at_parts[at_parts.len() - 1]
  let username = if "@" in netloc { userinfo.split(":", maxsplit: 1)[0] } else { "" }
  let password = if "@" in netloc and ":" in userinfo { userinfo.split(":", maxsplit: 1)[1] } else { "" }
  let hostname = if "[" in hostinfo { hostinfo.split("[", maxsplit: 1)[1].split("]", maxsplit: 1)[0].lower() } else { hostinfo.split(":", maxsplit: 1)[0].lower() }
  let triple = triple_of(target)
  let invalid = pin.schema != 1 or triple == "" or pin.profile not in ["full", "headless-usr"]
    or !regex.compile("^[0-9]+\\.[0-9]+\\.[0-9]+$")?.matches(pin.version)
    or !regex.compile("^[0-9a-f]{40}$")?.matches(pin.builder_revision)
    or !regex.compile("^[0-9a-f]{64}$")?.matches(pin.provenance_sha256)
    or scheme not in ["https", "http"] or netloc == "" or query or fragment or username != "" or password != ""
    or (scheme == "http" and hostname not in ["127.0.0.1", "localhost", "::1"])
    or entry.archive != f"pi-{pin.profile}-{pin.version}-{triple}.tar.xz"
    or !regex.compile("^[0-9a-f]{64}$")?.matches(entry.sha256)
    or entry.bytes <= 0
  Ok(if invalid { "invalid identity" } else { "" })
}

## The pinned artifact for a platform key as `pi_release.pin_entry` validates it, or the refusal it raises.
export proc pin_entry(pin: Pin, target: Str) -> Result[Artifact, Error] {
  let entry = match pin.targets.get(target) {
    Ok(found) => found
    Err(_) => { return Err(refused(f"invalid Pi release pin: {python_repr(target)}")) }
  }
  let problem = identity_problem(pin, target, entry)?
  return Err(refused(f"invalid Pi release pin: {problem}")) when problem != ""
  Ok(entry)
}

proc same_value(left: Any, right: Any) -> Result[Bool, Error] {
  Ok(json.encode(left)? == json.encode(right)?)
}

proc digest_of(location: Path) -> Result[Str, Error] {
  Ok(location.read_bytes()?.sha256().hex())
}

proc exists_following(location: Path) -> Bool {
  fs.stat(location, follow_symlinks: true) is Ok(_)
}

proc verified(file: Path, sha256: Str, size: Int) -> Result[Bool, Error] {
  return Ok(false) when (file.is_symlink() ?? false) or !sync_locked.followed_file(file)
  return Ok(false) when fs.stat(file, follow_symlinks: true)?.size != size
  Ok(digest_of(file)? == sha256)
}

proc phrase_of(status: Str) -> Str {
  match status {
    "400" => "Bad Request"
    "401" => "Unauthorized"
    "403" => "Forbidden"
    "404" => "Not Found"
    "429" => "Too Many Requests"
    "500" => "Internal Server Error"
    "502" => "Bad Gateway"
    "503" => "Service Unavailable"
    "504" => "Gateway Timeout"
    else => status
  }
}

proc fetch_failure(failure: Error) -> Error {
  if failure is sync_fetch.FetchError.Status {
    if failure.message.starts_with("response body exceeds") { return refused("Pi release asset exceeds pinned size") }
    return PiError.Network(phrase_of(failure.message.replace("HTTP status ", with: "")))
  }
  PiError.Network(failure.message)
}

proc download(url: Str, limit: Int) -> Result[Bytes, Error] {
  match sync_fetch.get(url, limit) {
    Ok(response) => Ok(response.body)
    Err(failure) => Err(fetch_failure(failure))
  }
}

proc download_to(url: Str, limit: Int, dest: Path) -> Result[Unit, Error] {
  match sync_fetch.download(url, limit, dest) {
    Ok(_) => Ok()
    Err(failure) => Err(fetch_failure(failure))
  }
}

proc sync_directory(location: Path) -> Result[Unit, Error] {
  fs.fsync(location)
}

proc sync_tree(root: Path) -> Result[Unit, Error] {
  var directories: List[Path] = []
  for entry in fs.walk(root, gitignore: false, hidden: true)? {
    if entry.kind == "file" {
      fs.fsync(entry.path)?
    } else if entry.kind == "dir" {
      directories = directories.push(entry.path)
    }
  }
  var index = directories.len() - 1
  while index >= 0 {
    sync_directory(directories[index])?
    index -= 1
  }
  sync_directory(root)
}

proc json_object(text: Str) -> Result[Any, Error] {
  if let problem = sync_json_text.python_error(text) { return Err(refused(problem)) }
  match json.decode(text) {
    Ok(value) => Ok(value)
    Err(failure) => Err(refused(failure.message))
  }
}

proc crash_attribute(value: Any) -> Error {
  sync_node.NodeError.Crash(f"AttributeError: '{sync_node.python_type(value)}' object has no attribute 'get'")
}

proc check_provenance(body: Bytes, pin: Pin, target: Str, entry: Artifact) -> Result[Unit, Error] {
  return Err(refused("Pi provenance digest mismatch")) when body.sha256().hex() != pin.provenance_sha256
  let text = match body.utf8() {
    Ok(found) => found
    Err(failure) => { return Err(refused(failure.message)) }
  }
  let data = json_object(text)?
  let fields = match data.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Err(crash_attribute(data)) }
  }
  let mismatch = refused("Pi provenance identity mismatch")
  return Err(mismatch) when field_int(fields, "schema") != 1
  return Err(mismatch) when field_str(fields, "builder_revision") != pin.builder_revision
  return Err(mismatch) when field_str(fields, "version") != pin.version
  var wanted: Map[Any] = {}
  wanted = wanted.set("target", triple_of(target)).set("profile", pin.profile)
  for pair in entry.value {
    wanted = wanted.set(pair.key, pair.value)
  }
  if "targets" not in fields { return Err(mismatch) }
  let targets_value = fields.get("targets")?
  let targets = match targets_value.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Err(crash_attribute(targets_value)) }
  }
  let listed = match targets.get(triple_of(target)) {
    Ok(found) => found
    Err(_) => { return Err(mismatch) }
  }
  return Err(mismatch) when !same_value(listed, wanted)?
  Ok()
}

proc check_sums(body: Bytes, entry: Artifact) -> Result[Unit, Error] {
  let text = match body.utf8() {
    Ok(found) => found
    Err(failure) => { return Err(refused(failure.message)) }
  }
  var matched = 0
  var agreeing = true
  for line in text.lines() {
    let fields = line.words()
    if fields.len() == 2 and fields[1] == entry.archive {
      matched += 1
      if fields[0] != entry.sha256 { agreeing = false }
    }
  }
  return Err(refused("Pi release SHA256SUMS disagrees with pin")) when matched != 1 or !agreeing
  Ok()
}

## Return the verified pinned archive for a target from the cache, downloading and checking it only when the cache lacks it, as `pi_release.acquire` does.
export proc acquire(pin: Pin, target: Str, cache: Path) -> Result[Path, Error] {
  let entry = pin_entry(pin, target)?
  return Err(refused("refusing symlinked Pi cache")) when cache.is_symlink() ?? false
  cache.mkdir(parents: true)?
  let archive_path = fp"{cache}/{entry.sha256}.tar.xz"
  return Ok(archive_path) when verified(archive_path, entry.sha256, entry.bytes)?
  let stage = fs.tempdir_in(cache)?
  defer { let _ = stage.close() }
  let base = rstrip_slashes(pin.release_url) + "/"
  let provenance = download(base + "provenance.json", PROVENANCE_LIMIT)?
  check_provenance(provenance, pin, target, entry)?
  let sums = download(base + "SHA256SUMS", SUMS_LIMIT)?
  check_sums(sums, entry)?
  let candidate = fp"{stage.host_path()?}/archive.tar.xz"
  download_to(base + entry.archive, entry.bytes, candidate)?
  fs.fsync(candidate)?
  return Err(refused("Pi release archive hash or size mismatch")) when !verified(candidate, entry.sha256, entry.bytes)?
  candidate.rename(to: archive_path, overwrite: true)?
  sync_directory(cache)?
  Ok(archive_path)
}

pure parent_names(name: Str) -> List[Str] {
  let parts = name.split("/")
  var found: List[Str] = []
  var depth = 1
  while depth < parts.len() {
    found = found.push(parts[0..depth].join(separator: "/"))
    depth += 1
  }
  found
}

pure normpath(text: Str) -> Str {
  var kept: List[Str] = []
  for part in text.split("/") {
    if part in ["", "."] { continue }
    if part != ".." or kept.len() == 0 or kept[kept.len() - 1] == ".." {
      kept = kept.push(part)
    } else {
      kept = kept[0..kept.len() - 1]
    }
  }
  if kept.len() == 0 { "." } else { kept.join(separator: "/") }
}

pure normalized_member(name: Str) -> Str? {
  return null when name.starts_with("/") or "\u{0}" in name
  let parts = [part for part in name.split("/") if part not in ["", "."]]
  return null when parts.len() == 0 or ".." in parts
  parts.join(separator: "/")
}

pure dirname(name: Str) -> Str {
  let parts = name.split("/")
  if parts.len() == 1 { "" } else { parts[0..parts.len() - 1].join(separator: "/") }
}

proc listed_members(location: Path) -> Result[List[Member], Error] {
  let label = location.basename()
  let prefix = "unsafe Pi release archive: "
  let located = f"{prefix}{label}: "
  let read: Result[List[ArchiveEntry], Error] = try {
    let found = archive.list(location, .Tar, compression: .Auto)? |> collect()
    found
  }
  let entries = match read {
    Ok(found) => found
    Err(failure) => {
      if "premature eof" in failure.message {
        return Err(sync_node.NodeError.Crash("EOFError: Compressed file ended before the end-of-stream marker was reached"))
      }
      return Err(refused(f"{located}not a readable tar archive: {failure.message}"))
    }
  }
  let listed = [Listed(raw: entry.path.display(), link: (entry.link_name ?? p"").display(), kind: if entry.kind == .File { "file" } else if entry.kind == .Directory { "directory" } else if entry.kind == .Symlink { "symlink" } else if entry.kind == .Hardlink { "hardlink" } else if entry.kind == .Fifo { "b'6'" } else if entry.kind == .CharDevice { "b'3'" } else { "b'4'" }) for entry in entries]
  let members = [member_of(entry, prefix, located) for entry in listed]
  for member in members {
    return Err(refused(member.link)) when member.kind == "error"
  }
  Ok(members)
}

pure member_error(message: Str) -> Member {
  Member(name: "", kind: "error", link: message)
}

pure member_of(entry: Listed, prefix: Str, located: Str) -> Member {
  let raw = if entry.kind == "directory" { rstrip_slashes(entry.raw) } else { entry.raw }
  let name = if let found = normalized_member(raw) { found } else {
    return member_error(f"{prefix}unsafe archive member path: {python_repr(raw)}")
  }
  let link = entry.link
  if entry.kind == "file" { return Member(name: name, kind: "file", link: "") }
  if entry.kind == "directory" { return Member(name: name, kind: "directory", link: "") }
  if entry.kind == "symlink" {
    return member_error(f"{prefix}unsafe archive link target: {python_repr(link)}") when link == "" or link.starts_with("/") or "\u{0}" in link
    let resolved = normpath(if dirname(name) == "" { link } else { f"{dirname(name)}/{link}" })
    return member_error(f"{prefix}archive link escapes the root: {python_repr(link)}") when resolved == ".." or resolved.starts_with("../")
    return Member(name: name, kind: "symlink", link: link)
  }
  if entry.kind == "hardlink" {
    let target = if let found = normalized_member(link) { found } else {
      return member_error(f"{prefix}unsafe archive member path: {python_repr(link)}")
    }
    return Member(name: name, kind: "hardlink", link: target)
  }
  member_error(f"{located}unsupported member type {entry.kind} in {python_repr(raw)}")
}

proc check_layout(members: List[Member]) -> Result[Unit, Error] {
  var names: Map[Member] = {}
  for member in members {
    if member.name.split("/")[0] != "node_modules" or member.name in names or member.kind == "hardlink" {
      return Err(refused(f"unsafe Pi release archive member: {member.name}"))
    }
    names = names.set(member.name, member)
  }
  for member in members {
    for parent in parent_names(member.name) {
      if parent in names and names.get(parent)?.kind != "directory" {
        return Err(refused(f"Pi archive traverses a link: {member.name}"))
      }
    }
    if member.kind == "symlink" {
      let wanted = normpath(if dirname(member.name) == "" { member.link } else { f"{dirname(member.name)}/{member.link}" })
      let resolved = match names.get(wanted) {
        Ok(found) => found
        Err(_) => { return Err(refused(f"unsafe or chained Pi archive link: {member.name}")) }
      }
      return Err(refused(f"unsafe or chained Pi archive link: {member.name}")) when resolved.kind != "file"
    }
  }
  Ok()
}

proc package_version(root: Path, name: Str) -> Str? {
  let text = match fp"{root}/node_modules/{name}/package.json".read_text() {
    Ok(found) => found
    Err(_) => { return null }
  }
  let value = match json.decode(text) {
    Ok(found) => found
    Err(_) => { return null }
  }
  match value.require(Map[Any]) {
    Ok(fields) => field_str(fields, "version")
    Err(_) => null
  }
}

## Whether a Pi tree holds the pinned package versions and entry points of a profile, as `pi_offline.version_matches` decides.
export proc version_matches(root: Path, profile: Str) -> Bool {
  return false when profile not in ["full", "headless-usr"]
  var index = 0
  while index < PACKAGE_NAMES.len() {
    return false when package_version(root, PACKAGE_NAMES[index]) != PACKAGE_VERSIONS[index]
    index += 1
  }
  if profile == "headless-usr" {
    for entry in [["pi-subagents", "index.js"], ["pi-muse-subscription", "src/index.js"], ["pi-devin-local", "extensions/index.js"]] {
      return false when !sync_locked.followed_file(fp"{root}/node_modules/{entry[0]}/{entry[1]}")
    }
  }
  sync_locked.followed_file(fp"{root}/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js")
}

## The `bin/pi` launcher script for a release rooted at `root`, which names only the profile's bundled extensions, as `pi_offline.wrapper` writes it.
export pure wrapper(root: Path, profile: Str) -> Str {
  let suffix = if profile == "full" { "ts" } else { "js" }
  let sdk = shell_quote(fp"{root}/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js".display())
  let subagent = shell_quote(fp"{root}/node_modules/pi-subagents/index.{suffix}".display())
  let devin = shell_quote(fp"{root}/node_modules/pi-devin-local/extensions/index.js".display())
  let all = DOLLAR + "@"
  "#!/bin/sh\n# Bundled in usr; never install or update npm dependencies at runtime.\nset -eu\nexport PI_OFFLINE=1 PI_SKIP_VERSION_CHECK=1 PI_PROGRAM_STATUS=1\n" +
  "case \"" + DOLLAR + "{1:-}\" in\n  install|update) echo \"usr-managed Pi: use /pi-update to change packages\" >&2; exit 64;;\nesac\n" +
  f"if [ -f {devin} ]; then\n  set -- --extension {devin} \"{all}\"\nfi\nexec node {sdk} --extension {subagent} \"{all}\"\n"
}

proc inventory(root: Path) -> Result[Map[Any], Error] {
  var files: Map[Any] = {}
  let entries = fs.walk(root, gitignore: false, hidden: true)? |> collect()
  for entry in entries {
    let relative = entry.path.relative_to(root).display()
    if relative == RECEIPT { continue }
    if entry.kind == "symlink" {
      var record: Map[Any] = {}
      files = files.set(relative, record.set("link", entry.path.readlink()?.display()))
    } else if entry.kind == "file" {
      var record: Map[Any] = {}
      files = files.set(relative, record.set("sha256", digest_of(entry.path)?).set("mode", entry.mode.bit_and(511)))
    }
  }
  Ok(files)
}

proc receipt_text(fields: Map[Any]) -> Result[Str, Error] {
  sync_json_text.render_flat(sync_json_text.tokens(json.encode(fields)?)?, true)
}

proc load_receipt(release: Path) -> Result[Map[Any], Error] {
  let text = fp"{release}/{RECEIPT}".read_text()?
  let value = match json.decode(text) {
    Ok(found) => found
    Err(failure) => { return Err(refused(failure.message)) }
  }
  match value.require(Map[Any]) {
    Ok(fields) => Ok(fields)
    Err(_) => Err(refused("Pi release receipt is not an object"))
  }
}

proc generation(release: Path, pin: Pin, target: Str) -> Result[Bool, Error] {
  return Ok(false) when (release.is_symlink() ?? false) or !sync_locked.followed_dir(release)
  let receipt = match load_receipt(release) {
    Ok(found) => found
    Err(_) => { return Ok(false) }
  }
  let recorded = match receipt.get("pin") {
    Ok(found) => found
    Err(_) => { return Ok(false) }
  }
  let old = if let found = parse_pin(recorded) { found } else { return Ok(false) }
  return Ok(false) when field_str(receipt, "target") != target
  return Ok(false) when old.profile != pin.profile or old.version != pin.version
  let before = match pin_entry(old, target) {
    Ok(found) => found
    Err(_) => { return Ok(false) }
  }
  let now = pin_entry(pin, target)?
  return Ok(false) when !same_value(before.value, now.value)?
  let files = match receipt.get("files") {
    Ok(found) => found
    Err(_) => { return Ok(false) }
  }
  let actual = match inventory(release) {
    Ok(found) => found
    Err(_) => { return Ok(false) }
  }
  same_value(files, actual)
}

proc update_selection(release: Path, pin: Pin) -> Result[Unit, Error] {
  let receipt = fp"{release}/{RECEIPT}"
  let data = load_receipt(release)?
  return Ok() when same_value(data.get("pin")?, pin.value)?
  let text = receipt_text(data.set("pin", pin.value))?
  let temporary = fp"{release.parent()}/.receipt-{random.bytes(8)?.sha256().hex()[0..8]}"
  defer { let _ = temporary.remove(missing_ok: true) }
  temporary.write(text)?
  temporary.chmod(384)?
  fs.fsync(temporary)?
  temporary.rename(to: receipt, overwrite: true)?
  sync_directory(release)
}

proc select(prefix: Path, entry: Artifact, site: sync_locked.Site? = null) -> Result[Unit, Error] {
  let pointer = fp"{prefix}/current"
  if let found_site = site {
    sync_locked.link_claimed(found_site, pointer, "releases/" + entry.sha256)?
  } else {
    sync_locked.link_symlink(pointer, "releases/" + entry.sha256)?
  }
  sync_directory(prefix)?
  sync_directory(prefix.parent())
}

## The installed generation for the pin and target when its receipt and files are intact, else null, as `pi_release.current` returns.
export proc current(prefix: Path, pin: Pin, target: Str) -> Result[Path?, Error] {
  let entry = pin_entry(pin, target)?
  let release = fp"{prefix}/releases/{entry.sha256}"
  let pointer = fp"{prefix}/current"
  if (prefix.is_symlink() ?? false) or !(pointer.is_symlink() ?? false) or sync_locked.link_text(pointer) != "releases/" + entry.sha256 or (release.is_symlink() ?? false) {
    return Ok(null)
  }
  if generation(release, pin, target)? { return Ok(release) }
  Ok(null)
}

proc extract_release(archive_path: Path, stage: Path) -> Result[Unit, Error] {
  check_layout(listed_members(archive_path)?)?
  match archive.extract(archive_path, stage, .Tar, compression: .Auto, collision: .Replace, links: .Contained, special: .Refuse) {
    Ok(_) => {}
    Err(failure) => { return Err(refused(f"unsafe Pi release archive: {archive_path.basename()}: {failure.message}")) }
  }
  sync_node.normalize_modes(stage, false)
}

## Install the pinned release for one target under a prefix and return its release directory.
export proc install_release(prefix: Path, pin: Pin, target: Str, cache: Path, site: sync_locked.Site? = null) -> Result[Path, Error] {
  let entry = pin_entry(pin, target)?
  prefix.parent().mkdir(parents: true)?
  let lock = fs.lock(fp"{prefix.parent()}/{prefix.basename()}.install.lock")?
  defer { let _ = fs.unlock(lock) }
  let releases = fp"{prefix}/releases"
  let marker = fp"{prefix}/.usr-pi-releases"
  return Err(refused("refusing foreign symlink in Pi release prefix")) when (releases.is_symlink() ?? false) or (marker.is_symlink() ?? false)
  if let installed = current(prefix, pin, target)? {
    update_selection(installed, pin)?
    return Ok(installed)
  }
  if (prefix.is_symlink() ?? false) or (exists_following(prefix) and !sync_locked.followed_file(marker)) {
    return Err(refused(f"refusing foreign Pi release prefix: {prefix}"))
  }
  let pointer = fp"{prefix}/current"
  return Err(refused("refusing foreign Pi selection")) when exists_following(pointer) and !(pointer.is_symlink() ?? false)
  let destination = fp"{releases}/{entry.sha256}"
  if generation(destination, pin, target)? {
    update_selection(destination, pin)?
    select(prefix, entry, site)?
    return Ok(destination)
  }
  let archive_path = acquire(pin, target, cache)?
  if !exists_following(prefix) { prefix.mkdir()? }
  marker.touch()?
  if !exists_following(releases) { releases.mkdir()? }
  return Err(refused("refusing symlinked Pi releases directory")) when releases.is_symlink() ?? false
  let holder = fs.tempdir_in(releases)?
  defer { let _ = holder.close() }
  let stage = fp"{holder.host_path()?}/runtime"
  stage.mkdir()?
  extract_release(archive_path, stage)?
  return Err(refused("Pi release missing required runtime packages")) when !version_matches(stage, pin.profile)
  fp"{stage}/bin".mkdir()?
  let launcher = fp"{stage}/bin/pi"
  launcher.write(wrapper(destination, pin.profile))?
  launcher.chmod(493)?
  var document: Map[Any] = {}
  document = document.set("pin", pin.value).set("target", target).set("files", inventory(stage)?)
  fp"{stage}/{RECEIPT}".write(receipt_text(document)?)?
  return Err(refused("existing Pi release is modified; preserve and inspect before retry")) when sync_locked.lexists(destination)
  sync_tree(stage)?
  if let found_site = site {
    sync_locked.intend(found_site, [sync_locked.owned("D", destination)])?
  }
  stage.rename(to: destination)?
  sync_directory(releases)?
  select(prefix, entry, site)?
  Ok(destination)
}

proc is_legacy_runtime(root: Path) -> Bool {
  !(root.is_symlink() ?? false) and sync_locked.followed_dir(root) and sync_locked.followed_file(fp"{root}/{LEGACY_STAMP}")
    and sync_locked.followed_file(fp"{root}/bin/pi") and !(fp"{root}/bin/pi".is_symlink() ?? false)
}

proc cache_dir(site: sync_locked.Site) -> Result[Path, Error] {
  let configured = env.get_or("XDG_CACHE_HOME", "")?
  return Err(refused("XDG_CACHE_HOME must be absolute")) when configured != "" and !configured.starts_with("/")
  Ok(fp"{if configured == "" { fp"{site.home}/.cache".display() } else { configured }}/usr/pi-releases")
}

type Outcome = {unchanged: Bool, wanted: Str, claims: List[sync_ownership.Owned], discarded: List[Path]}

proc reconcile_pin(site: sync_locked.Site, root: Path, pi_root: Path, cache: Path, launcher: Path, target: Str) -> Result[Outcome, Error] {
  let pin_path = env.get_or("USR_PI_RUNTIME_PIN", "")?
  let pin = load_pin(if pin_path != "" { Path(pin_path) } else { fp"{root}/tools/pi/runtime.pin.json" })?
  let key = platform_key(site)?
  let entry = pin_entry(pin, key)?
  let wanted = f"release:{pin.builder_revision}:{entry.sha256}"
  let unchanged = sync_locked.state_text(site, "pi") == wanted and (launcher.is_symlink() ?? false) and sync_locked.link_text(launcher) == target
    and current(pi_root, pin, key)? != null
  var claims: List[sync_ownership.Owned] = []
  var discarded: List[Path] = []
  if !unchanged {
    claims = sync_locked.claim_dirs(site, pi_root.parent())? + sync_locked.claim_dirs(site, cache.parent())?
    sync_locked.fetching(site, f"Installing Pi runtime {entry.archive} from {pin.release_url} ...")
    match install_release(pi_root, pin, key, cache, site) {
      Ok(found) => { claims = claims + [sync_locked.owned("D", found), sync_locked.owned("F", fp"{pi_root}/current")] }
      Err(failure) => {
        if failure is PiError.Network {
          return Err(sync_locked.skip(site, "pi", f"cannot download the pinned Pi release from {pin.release_url} ({failure.message}); the existing Pi installation is unchanged"))
        }
        return Err(failure)
      }
    }
    discarded = sync_locked.retain(fp"{pi_root}/releases", "^[0-9a-f]{64}$", [entry.sha256], 1) ?? []
  }
  Ok(Outcome(unchanged: unchanged, wanted: wanted, claims: claims, discarded: discarded))
}

## Install, keep or refuse the pinned Pi release the way `Installer.install_pi` does; the caller merges the effect's claims when it changed.
export proc install(site: sync_locked.Site, root: Path) -> Result[sync_locked.Effect, Error] {
  if !sync_node.node_ready(site)? { return Err(sync_locked.skip(site, "pi", sync_node.node_required())) }
  let launcher = fp"{site.dest}/pi"
  let pi_root = fp"{site.data}/pi-runtime"
  let legacy = fp"{site.data}/pi"
  let target = fp"{pi_root}/current/bin/pi".display()
  if sync_locked.lexists(launcher) {
    let have = sync_locked.link_text(launcher)
    if !(launcher.is_symlink() ?? false) or (have != target and have != fp"{legacy}/bin/pi".display()) or !sync_locked.followed_file(fp"{site.state}/pi") {
      return Err(sync_locked.skip(site, "pi", f"{launcher} already exists outside dl management"))
    }
  }
  let pin_path = env.get_or("USR_PI_RUNTIME_PIN", "")?
  return Err(sync_locked.skip(site, "pi", "USR_PI_RUNTIME_PIN must be absolute")) when pin_path != "" and !pin_path.starts_with("/")
  let cache = match cache_dir(site) {
    Ok(found) => found
    Err(failure) => { return Err(sync_locked.skip(site, "pi", failure.message)) }
  }
  let outcome = match reconcile_pin(site, root, pi_root, cache, launcher, target) {
    Ok(found) => found
    Err(failure) => {
      return Err(failure) when failure is sync_node.NodeError.Crash or failure is sync_locked.InstallError.Skip
      return Err(sync_locked.skip(site, "pi", failure.message))
    }
  }
  var claims = outcome.claims + [sync_locked.owned("D", pi_root)]
  let install_lock = fp"{pi_root.parent()}/{pi_root.basename()}.install.lock"
  if sync_locked.followed_file(install_lock) { claims = claims.push(sync_locked.owned("F", install_lock)) }
  if sync_locked.followed_dir(cache) and !(cache.is_symlink() ?? false) { claims = claims.push(sync_locked.owned("D", cache)) }
  if is_legacy_runtime(legacy) { claims = claims.push(sync_locked.owned("D", legacy)) }
  let recorded = sync_locked.owned("F", fp"{site.state}/pi")
  if outcome.unchanged {
    sync_locked.current(site, "pi is current (pinned release; no npm)")
    return Ok(sync_locked.Effect(claims: claims + [sync_locked.owned("F", launcher), recorded], removed: [], changed: false))
  }
  sync_locked.link_claimed(site, launcher, target)?
  claims = claims + [sync_locked.owned("F", launcher), sync_locked.write_state(site, "pi", outcome.wanted)?]
  sync_locked.ok(site, "Installed Pi CLI, SDK and subagents from the pinned release (no npm)")
  if is_legacy_runtime(legacy) {
    sync_locked.warn(site, f"Previous vendored Pi runtime kept at {legacy}; remove it once the release runtime is confirmed (sync uninstall also removes it)")
  }
  Ok(sync_locked.Effect(claims: claims, removed: outcome.discarded, changed: true))
}

## The platform key Python's `pi_offline.platform_key` derives from the running host, or null where no prebuilt Pi runtime exists.
export proc host_key() -> Str? {
  let host = match system.uname() {
    Ok(found) => found
    Err(_) => { return null }
  }
  let name = host.sysname.lower()
  let arch = match host.machine.lower() {
    "x86_64" => "x64"
    "amd64" => "x64"
    "aarch64" => "arm64"
    "arm64" => "arm64"
    else => ""
  }
  return null when arch == "" or name not in ["linux", "darwin"]
  f"{name}-{arch}"
}

proc data_base(home: Str, data_home: Str) -> Result[Str, Error] {
  let base = if data_home == "" { rstrip_slashes(home) + "/.local/share" } else { data_home }
  return Err(refused("XDG_DATA_HOME must be absolute")) when !base.starts_with("/")
  Ok(base)
}

## The directory holding Pi release generations, as `pi_offline.runtime_dir` resolves it.
export proc runtime_dir(home: Str, data_home: Str) -> Result[Path, Error] {
  Ok(Path(data_base(home, data_home)? + "/pi-runtime").normalize())
}

## The legacy single-tree Pi runtime directory, as `pi_offline.legacy_dir` resolves it.
export proc legacy_dir(home: Str, data_home: Str) -> Result[Path, Error] {
  Ok(Path(data_base(home, data_home)? + "/pi").normalize())
}

proc installed_pin(prefix: Path, key: Str) -> Pin? {
  return null when (prefix.is_symlink() ?? true) or (fp"{prefix}/releases".is_symlink() ?? true)
  let pointer = sync_locked.link_text(fp"{prefix}/current")
  return null when !regex.compile("^releases/[0-9a-f]{64}$")?.matches(pointer)
  let release = fp"{prefix}/{pointer}"
  let receipt = fp"{release}/{RECEIPT}"
  return null when (release.is_symlink() ?? true) or (receipt.is_symlink() ?? true)
  let text = match receipt.read_text() {
    Ok(found) => found
    Err(_) => { return null }
  }
  let data = match json.decode(text) {
    Ok(found) => found
    Err(_) => { return null }
  }
  let fields = match data.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return null }
  }
  let recorded = match fields.get("pin") {
    Ok(found) => found
    Err(_) => { return null }
  }
  let pin = if let found = parse_pin(recorded) { found } else { return null }
  let entry = match pin_entry(pin, key) {
    Ok(found) => found
    Err(_) => { return null }
  }
  return null when field_str(fields, "target") != key or pointer != "releases/" + entry.sha256
  pin
}

proc bridge_target(prefix: Path) -> Str {
  f"{prefix}/current/node_modules"
}

## Whether the bridge project's `node_modules` already points at the selected closure under `prefix`, as `pi_release.bridge_current` decides without a pin.
export proc bridge_current(project: Path, prefix: Path) -> Bool {
  let key = if let found = host_key() { found } else { return false }
  let link = fp"{project}/node_modules"
  installed_pin(prefix, key) != null and (link.is_symlink() ?? false) and sync_locked.link_text(link) == bridge_target(prefix)
}

proc bridge_package(link: Path, name: Str) -> Str {
  let file = fp"{link}/{name}/package.json"
  return "absent" when fs.stat(file, follow_symlinks: true) is Err(_)
  let text = match file.read_text() {
    Ok(found) => found
    Err(_) => { return "unreadable" }
  }
  let value = match json.decode(text) {
    Ok(found) => found
    Err(_) => { return "unreadable" }
  }
  let fields = match value.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return "unreadable" }
  }
  field_str(fields, "version") ?? "unreadable"
}

proc replaceable_bridge(link: Path, legacy: Path) -> Bool {
  if link.is_symlink() ?? false {
    return sync_locked.link_text(link) == f"{legacy}/node_modules" and is_legacy_runtime(legacy)
  }
  return true when fs.stat(link, follow_symlinks: true) is Err(_)
  return false when fs.stat(fp"{link}/.pnpm", follow_symlinks: true) is Ok(_)
  return false when bridge_package(link, PACKAGE_NAMES[0]) != PACKAGE_VERSIONS[0] or bridge_package(link, PACKAGE_NAMES[1]) != PACKAGE_VERSIONS[1]
  bridge_package(link, PACKAGE_NAMES[2]) in ["absent", PACKAGE_VERSIONS[2]]
}

## Point the bridge project at the selected Pi closure, adopting only usr's own earlier layouts, as `pi_release.link_bridge` does without a pin; true when the link changed.
export proc link_bridge(project: Path, prefix: Path, legacy: Path) -> Result[Bool, Error] {
  let key = host_key()
  let valid = if let found = key { installed_pin(prefix, found) != null } else { false }
  return Err(refused("Pi runtime is not installed; run sh sync tools pi")) when !valid
  let link = fp"{project}/node_modules"
  let target = bridge_target(prefix)
  return Ok(false) when (link.is_symlink() ?? false) and sync_locked.link_text(link) == target
  if !replaceable_bridge(link, legacy) {
    let kind = if link.is_symlink() ?? false { "symlink" } else { "dependencies" }
    return Err(refused(f"refusing unmanaged bridge {kind}: {link}"))
  }
  project.mkdir(parents: true)?
  let real = fs.stat(link, follow_symlinks: true) is Ok(_) and !(link.is_symlink() ?? false)
  let backup = fp"{project}/.node_modules.previous-{random.bytes(16)?.sha256().hex()[0..16]}"
  if real { link.rename(to: backup)? }
  match sync_locked.link_symlink(link, target) {
    Ok(_) => {}
    Err(failure) => {
      if real {
        match backup.rename(to: link) {
          Ok(_) => {}
          Err(restore) => { return Err(refused(f"{failure.message}; restoring {link} from {backup} also failed: {restore.message}")) }
        }
      }
      return Err(failure)
    }
  }
  if real { backup.remove()? }
  Ok(true)
}
