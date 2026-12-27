##! Install the node-build, uv and zig releases as Python sync's installer does.

use sync_fetch
use sync_inventory
use sync_locked
use sync_ownership
use sync_release

const NODE_BUILD_REPOSITORY = "laputa-systems/node-build"
const ZIG_REPOSITORY = "laputa-systems/zig-build"
const ZIG_VERSION = "0.17.1"
const ZIG_HELP_LINE = "Maintained by Joshua Li: https://github.com/laputa-systems/zig-build"
const UV_FEED = "https://github.com/astral-sh/uv/releases.atom"
const BUILD_RELEASE_CANDIDATES = 5
const UNLIMITED = 4294967296
const NODE_BUILD_TRIPLES = ["aarch64-apple-darwin", "x86_64-unknown-linux-musl"]
const RELEASE_TRIPLES = ["aarch64-apple-darwin", "x86_64-unknown-linux-musl", "aarch64-unknown-linux-musl"]
const ZIG_SMOKE_SOURCE = "const std = @import(\"std\"); pub fn main() void { std.debug.print(\"zig-smoke-ok\", .{}); }\n"

## The tools this module installs.
export const TOOLS = ["node-build", "uv", "zig"]

## An install step that failed in a way Python sync reports as an `InstallError` or as the `OSError` of a command that cannot start.
export error BundleError = Command | Missing | Denied | Format

type Captured = {code: Int, out: Str, err: Str}
type Candidate = {tag: Str, base: Str, listing: sync_release.Listing}
type LockedPin = {name: Str, sha256: Str, size: Int}
type Locked = {tag: Str, name: Str, sha256: Str, size: Int}
type Zig = {tag: Str, triple: Str, asset: Str, expected: Str, releases: Path, current: Path, launcher: Path, receipt: Path}

proc path_env(site: sync_locked.Site) -> Result[Str, Error] {
  let inherited = env.get_or("PATH", "")?
  let managed = fp"{site.data}/nodejs/current/bin"
  Ok(if sync_inventory.runnable(fp"{managed}/node") { managed.display() + ":" + inherited } else { inherited })
}

proc spawn_failure(program: Path) -> Error {
  let quoted = program.display()
  if !sync_locked.lexists(program) { return BundleError.Missing(f"[Errno 2] No such file or directory: '{quoted}'") }
  if !sync_inventory.runnable(program) { return BundleError.Denied(f"[Errno 13] Permission denied: '{quoted}'") }
  let head = match program.read_bytes() {
    Ok(found) => found.slice(0, 2).utf8() ?? ""
    Err(_) => ""
  }
  if head == "#!" { return BundleError.Missing(f"[Errno 2] No such file or directory: '{quoted}'") }
  BundleError.Format(f"[Errno 8] Exec format error: '{quoted}'")
}

# env's execvp falls back to /bin/sh on ENOEXEC and exits 127 for a missing interpreter, so a
# program the kernel would refuse to start must be refused here, with spawn_failure's detail,
# before the scrubbed spawn can mask the failure as an ordinary nonzero exit.
proc interpreter_missing(head: Bytes) -> Bool {
  let text = head.utf8() ?? ""
  let first = text.split(separator: "\n")[0]
  let line = first[2..first.byte_len()].trim()
  let field = line.split(separator: " ")[0].split(separator: "\t")[0]
  field.starts_with("/") and !sync_locked.lexists(Path(field))
}

proc cannot_start(program: Path) -> Result[Bool, Error] {
  if !sync_locked.lexists(program) or !sync_inventory.runnable(program) { return Ok(true) }
  let head = match program.read_bytes() {
    Ok(found) => found.slice(0, 256)
    Err(_) => b""
  }
  if head.starts_with(bytes.from_text("#!")) { return Ok(interpreter_missing(head)) }
  for magic in [[127, 69, 76, 70], [254, 237, 250, 206], [206, 250, 237, 254], [254, 237, 250, 207],
                [207, 250, 237, 254], [202, 254, 186, 190], [202, 254, 186, 191]] {
    if head.starts_with(bytes.from_ints(magic)?) { return Ok(false) }
  }
  Ok(true)
}

proc capture(site: sync_locked.Site, program: Path, arguments: List[Str]) -> Result[Captured, Error] {
  return Err(spawn_failure(program)) when cannot_start(program)?
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/stdout"
  let err = fp"{scratch.host_path()?}/stderr"
  let argv = [program.display()] + arguments
  let status = process.run(process.command_argv(sync_locked.ENV_PROGRAM, [sync_locked.ENV_PROGRAM, @sync_locked.scrub_argv(argv)], env: {PATH: path_env(site)?},
                                                stdin: p"/dev/null", stdout: out, stderr: err))?
  return Err(spawn_failure(program)) when !status.exited() and !status.signaled()
  Ok(Captured(code: if status.exited_with(0) { 0 } else { 1 }, out: out.read_text() ?? "", err: err.read_text() ?? ""))
}

proc installed(site: sync_locked.Site, name: Str) -> Bool {
  match fs.stat(fp"{site.dest}/{name}", follow_symlinks: true) {
    Ok(stat) => stat.kind != "dir"
    Err(_) => false
  }
}

proc unchecked(site: sync_locked.Site, tool: Str, reason: Str) -> Result[sync_locked.Effect, Error] {
  if installed(site, tool) {
    sync_locked.warn(site, f"Warning: keeping installed {tool} ({reason}; will retry next run)")
    return Ok(sync_locked.UNCHANGED)
  }
  Err(sync_locked.skip(site, tool, reason))
}

proc is_current(site: sync_locked.Site, name: Str, record: Str) -> Bool {
  installed(site, name) and sync_locked.state_text(site, name) == record
}

pure trim_slashes(name: Str) -> Str {
  var text = name
  while text.ends_with("/") {
    text = text[0..text.count_chars() - 1]
  }
  text
}

pure arch_of(site: sync_locked.Site) -> Str {
  site.triple.split("-")[0]
}

proc archive_names(file: Path) -> Result[List[Str], Error] {
  let found: Result[List[Str], Error] = try {
    let entries = archive.list(file, .Tar, compression: .Auto)?
    let names: List[Str] = [trim_slashes(entry.path.display()) for entry in entries |> collect()]
    names
  }
  found
}

proc extract_into(file: Path, destination: Path) -> Result[Bool, Error] {
  match archive.extract(file, destination, .Tar, compression: .Auto, collision: .Replace, links: .Contained, special: .Refuse) {
    Ok(_) => Ok(true)
    Err(failure) => {
      sync_fetch.room(failure, destination)?
      Ok(false)
    }
  }
}

proc strip_top(staged: Path) -> Result[Bool, Error] {
  let entries = fs.children(staged)? |> collect()
  return Ok(false) when entries.len() != 1
  let top = entries[0].path
  return Ok(false) when !(match fs.stat(top, follow_symlinks: true) { Ok(stat) => stat.kind == "dir", Err(_) => false })
  let inner = fs.children(top, ordered: true)? |> collect()
  for child in inner {
    child.path.rename(to: fp"{staged}/{child.name}", overwrite: true)?
  }
  top.remove_dir()?
  Ok(true)
}

proc leave_staged(tool: Str, root: Path, staged: Path) -> Result[Unit, Error] {
  let suffix = staged.basename().replace(".tmp", with: "")
  staged.rename(to: fp"{root}/.{tool}.{suffix}", overwrite: false)
}

proc fetch_archive(site: sync_locked.Site, tool: Str, tag: Str, repository: Str, triple: Str, name: Str, expected: Str,
                   size: Int?, scratch: Path, top: Str) -> Result[Path, Error] {
  let url = f"https://github.com/{repository}/releases/download/{tag}/" + name.replace("+", with: "%2B")
  sync_locked.fetching(site, f"Downloading {tool} {tag} ({triple}) ...")
  let file = fp"{scratch}/archive"
  match sync_release.download_pinned(name, url, size, expected, file) {
    Ok(_) => {}
    Err(failure) => { return Err(sync_locked.skip(site, tool, failure.message)) }
  }
  let names = match archive_names(file) {
    Ok(found) => found
    Err(_) => { return Err(sync_locked.skip(site, tool, "archive contains an invalid path")) }
  }
  let misplaced = [member for member in names if member != top and !member.starts_with(top + "/")]
  if sync_release.archive_paths_bad(names) or (top != "" and misplaced.len() > 0) {
    return Err(sync_locked.skip(site, tool, "archive contains an invalid path"))
  }
  Ok(file)
}

proc extract_staged(site: sync_locked.Site, tool: Str, file: Path, staged: Path, top: Str) -> Result[Unit, Error] {
  let extracted = match extract_into(file, staged) {
    Ok(done) => done
    Err(failure) => {
      staged.remove()?
      return Err(failure)
    }
  }
  if !extracted or (top != "" and !strip_top(staged)?) {
    staged.remove()?
    return Err(sync_locked.skip(site, tool, "archive could not be extracted"))
  }
  Ok()
}

proc finish_extra(site: sync_locked.Site, tool: Str, root: Path, staged: Path, reason: Str) -> Result[Unit, Error] {
  leave_staged(tool, root, staged)?
  Err(sync_locked.skip(site, tool, reason))
}

proc build_release(site: sync_locked.Site, tool: Str, repository: Str, product: Str, triple: Str) -> Result[Candidate?, Error] {
  if let held = sync_locked.pinned_release(site, tool)? {
    if held.repository != repository {
      return Err(sync_locked.skip(site, tool, f"build.pin.json pins {tool} to {held.repository}, not {repository}"))
    }
    let wanted = match held.assets.get(triple) {
      Ok(found) => found
      Err(_) => { return Err(sync_locked.skip(site, tool, f"build.pin.json pins no {triple} asset for {tool}")) }
    }
    let base = f"https://github.com/{repository}/releases/download/{held.tag}"
    let listing = if let found = sync_release.release_listing(base, product, triple, "")? { found } else {
      return Ok(null)
    }
    if listing.asset != wanted.name or listing.sha256 != wanted.sha256 {
      return Err(sync_locked.skip(site, tool, f"pinned {tool} release {held.tag} lists {listing.asset} with sha256 {listing.sha256}, not the pinned {wanted.name} with sha256 {wanted.sha256}"))
    }
    return Ok(Candidate(tag: held.tag, base: base, listing: listing))
  }
  let tags = sync_release.release_tags(f"https://github.com/{repository}/releases.atom", "release-", "")?
  var index = 0
  while index < tags.len() and index < BUILD_RELEASE_CANDIDATES {
    let tag = tags[index]
    let base = f"https://github.com/{repository}/releases/download/{tag}"
    if let listing = sync_release.release_listing(base, product, triple, "")? {
      return Ok(Candidate(tag: tag, base: base, listing: listing))
    }
    index += 1
  }
  Ok(null)
}

proc install_nodebuild(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let tool = "node-build"
  if site.triple not in NODE_BUILD_TRIPLES {
    return Err(sync_locked.skip(site, tool, f"no node-build release for {site.platform}/{arch_of(site)}"))
  }
  let triple = site.triple
  let found = if let value = build_release(site, tool, NODE_BUILD_REPOSITORY, "node", triple)? { value } else {
    return unchecked(site, tool, "no release found")
  }
  let tag = found.tag
  let asset = found.listing.asset
  let expected = sync_release.sums_for(found.listing.sums, asset)
  if expected.count_chars() != 64 {
    return unchecked(site, tool, f"{NODE_BUILD_REPOSITORY} {tag} has no {triple} artifact")
  }
  let launcher = fp"{site.dest}/node-build"
  let state = fp"{site.state}/node-build"
  if is_current(site, tool, expected) {
    sync_locked.current(site, f"node-build is current ({tag})")
    return Ok(sync_locked.Effect(claims: [sync_locked.owned("F", launcher), sync_locked.owned("F", state)], removed: [], changed: false))
  }
  sync_release.check_release_manifest(site, tool, found.base, tag, "node", triple, found.listing.version, asset, found.listing.sums)?
  let root = fp"{site.data}/node-build"
  let release_dir = fp"{root}/{tag}"
  if sync_locked.lexists(release_dir) {
    let existing = fp"{release_dir}/node/bin/node"
    if sync_locked.followed_file(existing) and sync_inventory.runnable(existing) and capture(site, existing, ["--version"])?.code == 0 {
      sync_locked.link_claimed(site, launcher, existing.display())?
      let recorded = sync_locked.write_state(site, tool, expected)?
      let discarded = sync_locked.retain(root, "^release-[0-9a-f]{40}$", [tag], 1) ?? []
      sync_locked.ok(site, f"Installed {site.dest}/node-build")
      return Ok(sync_locked.Effect(claims: [sync_locked.owned("F", launcher), recorded], removed: discarded, changed: true))
    }
    return Err(sync_locked.skip(site, tool, f"{release_dir} already exists"))
  }
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let file = fetch_archive(site, tool, tag, NODE_BUILD_REPOSITORY, triple, asset, expected, null, scratch.host_path()?, "")?
  let claims = sync_locked.claim_dirs(site, root)?
  root.mkdir(parents: true)?
  let holder = fs.tempdir_in(root)?
  let staged = holder.host_path()?
  extract_staged(site, tool, file, staged, "")?
  let inner = fp"{staged}/node/bin/node"
  if !sync_locked.followed_file(inner) or !sync_inventory.runnable(inner) {
    finish_extra(site, tool, root, staged, "archive is missing node/bin/node")?
  }
  let ran = match capture(site, inner, ["--version"]) {
    Ok(found) => found
    Err(failure) => {
      leave_staged(tool, root, staged)?
      return Err(failure)
    }
  }
  if ran.code != 0 {
    finish_extra(site, tool, root, staged, "staged node binary does not run")?
  }
  staged.rename(to: release_dir, overwrite: true)?
  let target = fp"{release_dir}/node/bin/node"
  sync_locked.link_claimed(site, launcher, target.display())?
  let recorded = sync_locked.write_state(site, tool, expected)?
  let discarded = sync_locked.retain(root, "^release-[0-9a-f]{40}$", [tag], 1) ?? []
  sync_locked.ok(site, f"Installed {site.dest}/node-build")
  Ok(sync_locked.Effect(claims: claims + [sync_locked.owned("D", release_dir), sync_locked.owned("F", launcher), recorded],
                        removed: discarded, changed: true))
}

proc read_lock(site: sync_locked.Site, tool: Str, triple: Str) -> Result[Locked, Error] {
  let document = json.read(site.lock)?.require(Map[Any])?
  let entry = document.get("tools")?.require(Map[Any])?.get(tool)?.require(Map[Any])?
  let tag = entry.get("tag")?.require(Str)?
  let pin = entry.get("assets")?.require(Map[Any])?.get(triple)?.require(LockedPin)?
  Ok(Locked(tag: tag, name: pin.name, sha256: pin.sha256, size: pin.size))
}

proc locked_asset(site: sync_locked.Site, tool: Str, triple: Str) -> Locked? {
  match read_lock(site, tool, triple) {
    Ok(found) => {
      if found.tag != "" and found.name != "" and found.sha256 != "" and found.size > 0 { found } else { null }
    }
    Err(_) => null
  }
}

pure hex4(value: Int) -> Str {
  let digits = "0123456789abcdef".split("")
  digits[value / 4096 % 16] + digits[value / 256 % 16] + digits[value / 16 % 16] + digits[value % 16]
}

pure codepoint(char: Str) -> Int {
  let first = char.byte_at(0) ?? 0
  let second = (char.byte_at(1) ?? 0).bit_and(63)
  let third = (char.byte_at(2) ?? 0).bit_and(63)
  let fourth = (char.byte_at(3) ?? 0).bit_and(63)
  if first < 128 { first } else if first < 224 { first.bit_and(31) * 64 + second } else if first < 240 { first.bit_and(15) * 4096 + second * 64 + third } else { first.bit_and(7) * 262144 + second * 4096 + third * 64 + fourth }
}

pure json_string(text: Str) -> Str {
  var out = "\""
  for char in text.split("") {
    let code = codepoint(char)
    if char == "\"" {
      out += "\\\""
    } else if char == "\\" {
      out += "\\\\"
    } else if char == "\n" {
      out += "\\n"
    } else if char == "\r" {
      out += "\\r"
    } else if char == "\t" {
      out += "\\t"
    } else if code == 8 {
      out += "\\b"
    } else if code == 12 {
      out += "\\f"
    } else if code >= 32 and code < 127 {
      out += char
    } else if code < 65536 {
      out += "\\u" + hex4(code)
    } else {
      let offset = code - 65536
      out += "\\u" + hex4(55296 + offset / 1024) + "\\u" + hex4(56320 + offset % 1024)
    }
  }
  out + "\""
}

proc refused(site: sync_locked.Site, reason: Str) -> Error {
  sync_locked.skip(site, "zig", reason)
}

type Verdict = {valid: Bool, state: Str}

proc nonempty(object: Map[Any], key: Str) -> Result[Bool, Error] {
  Ok((object.get(key)?.require(Str) ?? "") != "")
}

proc judge(zig: Zig, bundle: Path, body: Bytes, identity: Map[Any]) -> Result[Verdict, Error] {
  let binary = fp"{bundle}/bin/zig"
  let upstream = identity.get("upstream")?.require(Map[Any])?
  let downstream = identity.get("downstream")?.require(Map[Any])?
  let llvm = identity.get("llvm")?.require(Map[Any])?
  var valid = json.encode(identity.get("schema_version")?)? in ["1", "1.0", "true"]
  if valid {
    valid = (upstream.get("version")?.require(Str) ?? "") == ZIG_VERSION
  }
  if valid {
    valid = json.encode(downstream.get("dirty")?)? == "false"
  }
  if valid {
    valid = (llvm.get("repository")?.require(Str) ?? "") == "laputa-systems/llvm-prebuilt-musl"
  }
  if valid {
    let linked = binary.is_symlink() ?? false
    valid = sync_locked.followed_file(binary) and !linked and sync_inventory.runnable(binary)
  }
  if valid {
    let compiler = identity.get("compiler_sha256")?
    let digest = hash.sha256(binary)?.hex()
    valid = json.encode(compiler)? == json.encode(digest)?
  }
  if valid {
    let upstream_named = nonempty(upstream, "revision")?
    let downstream_named = nonempty(downstream, "revision")?
    let source_named = nonempty(llvm, "source_revision")?
    valid = upstream_named and downstream_named and source_named
  }
  if valid {
    let release = llvm.get("release_tag")?
    valid = json.encode(release)? == "null" or release.require(Str) is Ok(_)
  }
  let upstream_revision = upstream.get("revision")?
  let downstream_revision = downstream.get("revision")?
  let source_revision = llvm.get("source_revision")?
  let release = llvm.get("release_tag")?
  if !valid {
    return Ok(Verdict(valid: false, state: ""))
  }
  let release_json = if json.encode(release)? == "null" { "null" } else { json_string(release.require(Str)?) }
  let state = f"{{\"asset\": {json_string(zig.asset)}, \"downstream_revision\": {json_string(downstream_revision.require(Str)?)}, "
    + f"\"identity_sha256\": {json_string(body.sha256().hex())}, \"llvm_release_tag\": {release_json}, "
    + f"\"llvm_source_revision\": {json_string(source_revision.require(Str)?)}, \"release_tag\": {json_string(zig.tag)}, "
    + f"\"sha256\": {json_string(zig.expected)}, \"upstream_revision\": {json_string(upstream_revision.require(Str)?)}}}"
  Ok(Verdict(valid: true, state: state))
}

proc identity_state(site: sync_locked.Site, zig: Zig, bundle: Path) -> Result[Str, Error] {
  let body = match fp"{bundle}/share/zig-build/identity.json".read_bytes() {
    Ok(found) => found
    Err(failure) => { return Err(refused(site, "invalid identity.json")) }
  }
  let identity = match json.decode(body.utf8() ?? "\u{0}") {
    Ok(found) => found.require(Map[Any]) ?? {}
    Err(failure) => { return Err(refused(site, "invalid identity.json")) }
  }
  let verdict = match judge(zig, bundle, body, identity) {
    Ok(found) => found
    Err(failure) => { return Err(refused(site, "invalid identity.json")) }
  }
  if !verdict.valid or !sync_locked.followed_dir(fp"{bundle}/lib") {
    return Err(refused(site, "invalid identity.json or toolchain"))
  }
  Ok(verdict.state)
}

proc smoke(site: sync_locked.Site, bundle: Path) -> Result[Unit, Error] {
  let binary = fp"{bundle}/bin/zig"
  let version = match capture(site, binary, ["version"]) {
    Ok(found) => found
    Err(failure) => { return Err(refused(site, f"staged smoke failed: {failure.message}")) }
  }
  let help = match capture(site, binary, ["--help"]) {
    Ok(found) => found
    Err(failure) => { return Err(refused(site, f"staged smoke failed: {failure.message}")) }
  }
  if version.code != 0 or version.out != f"{ZIG_VERSION}\n" or help.code != 0 or ZIG_HELP_LINE not in help.out.lines() {
    return Err(refused(site, "staged version or help smoke failed"))
  }
  let holder = fs.tempdir_in(bundle)?
  defer { holder.close()? }
  let scratch = holder.host_path()?
  let source = fp"{scratch}/hello.zig"
  source.write(ZIG_SMOKE_SOURCE)?
  let cache = fp"{scratch}/cache"
  let global = fp"{scratch}/global-cache"
  let result = match capture(site, binary, ["run", source.display(), "--cache-dir", cache.display(), "--global-cache-dir", global.display()]) {
    Ok(found) => found
    Err(failure) => { return Err(refused(site, f"staged smoke failed: {failure.message}")) }
  }
  if result.code != 0 or "zig-smoke-ok" not in result.out + result.err {
    return Err(refused(site, "staged compile/run smoke failed"))
  }
  Ok()
}

proc validate(site: sync_locked.Site, zig: Zig, bundle: Path) -> Result[Str, Error] {
  let state = identity_state(site, zig, bundle)?
  smoke(site, bundle)?
  Ok(state)
}

proc fingerprint_of(location: Path, kind: Str) -> Result[Str?, Error] {
  sync_ownership.fingerprint(location, kind)
}

proc proved(proofs: Map[sync_ownership.Claim], location: Path, kind: Str) -> Result[Bool, Error] {
  let proof = match proofs.get(location.display()) {
    Ok(found) => found
    Err(_) => { return Ok(false) }
  }
  let current = match fingerprint_of(location, kind) {
    Ok(found) => found
    Err(_) => { return Ok(false) }
  }
  Ok(current != null and proof.kind == kind and proof.fingerprint == current)
}

proc cached(zig: Zig, bundle: Path, ownership: Path) -> Result[Bool, Error] {
  let text = match zig.receipt.read_text() {
    Ok(found) => found
    Err(_) => { return Ok(false) }
  }
  let data = match json.decode(text) {
    Ok(found) => found.require(Map[Any]) ?? {}
    Err(_) => { return Ok(false) }
  }
  return Ok(false) when zig.receipt.is_symlink() ?? false
  let recorded = match data.get("sha256") {
    Ok(found) => found.require(Str) ?? ""
    Err(_) => ""
  }
  let identity: Str? = match data.get("fingerprint") {
    Ok(found) => {
      if json.encode(found)? == "null" {
        null
      } else {
        match found.require(Str) {
          Ok(text) => text
          Err(_) => { return Ok(false) }
        }
      }
    }
    Err(_) => { return Ok(false) }
  }
  return Ok(false) when recorded != zig.expected
  let actual = match fingerprint_of(bundle, "D") {
    Ok(found) => found
    Err(_) => { return Ok(false) }
  }
  return Ok(false) when actual != identity
  let manifest = Path(ownership.display() + ".verified.json")
  if sync_locked.followed_file(manifest) {
    let proofs = match sync_ownership.load(ownership) {
      Ok(found) => found
      Err(_) => { return Ok(false) }
    }
    return Ok(proved(proofs, bundle, "D")? and proved(proofs, zig.receipt, "F")?)
  }
  Ok(true)
}

proc activate(site: sync_locked.Site, zig: Zig, bundle: Path, state: Str, reused: Bool,
              claims: List[sync_ownership.Owned]) -> Result[sync_locked.Effect, Error] {
  let current_target = fp"{zig.current}/bin/zig".display()
  if reused and sync_locked.state_text(site, "zig") == state and sync_locked.link_text(zig.current) == bundle.display()
     and sync_locked.link_text(zig.launcher) == current_target {
    sync_locked.current(site, f"zig is current ({zig.tag})")
    return Ok(sync_locked.UNCHANGED)
  }
  if !reused {
    let identity = fingerprint_of(bundle, "D")?
    let shown = if let found = identity { json_string(found) } else { "null" }
    zig.receipt.write(f"{{\"sha256\": {json_string(zig.expected)}, \"fingerprint\": {shown}}}\n")?
  }
  if !(zig.launcher.is_symlink() ?? false) {
    sync_locked.link_claimed(site, zig.launcher, current_target)?
  }
  match sync_locked.link_claimed(site, zig.current, bundle.display()) {
    Ok(_) => {}
    Err(_) => { return Err(sync_locked.skip(site, "zig", f"could not switch {zig.current}")) }
  }
  let recorded = sync_locked.write_state(site, "zig", state)?
  var discarded = sync_locked.retain(zig.releases, "^release-[0-9a-f]{40}-[a-z0-9_-]+$", [bundle.basename()], 1) ?? []
  for prune in discarded {
    let receipt = fp"{zig.releases}/.{prune.basename()}.json"
    if sync_locked.followed_file(receipt) and !(receipt.is_symlink() ?? false) {
      match receipt.remove() {
        Ok(_) => discarded = discarded.push(receipt)
        Err(_) => {}
      }
    }
  }
  sync_locked.ok(site, f"Installed {zig.launcher} ({zig.tag})")
  Ok(sync_locked.Effect(claims: claims + [sync_locked.owned("D", bundle), sync_locked.owned("F", zig.receipt),
                                          sync_locked.owned("F", zig.launcher), sync_locked.owned("F", zig.current), recorded],
                        removed: discarded, changed: true))
}

proc managed_directory(location: Path) -> Bool {
  !(location.is_symlink() ?? false) and !(sync_locked.lexists(location) and !sync_locked.followed_dir(location))
}

proc install_zig(site: sync_locked.Site, ownership: Path) -> Result[sync_locked.Effect, Error] {
  let tool = "zig"
  if site.triple not in RELEASE_TRIPLES {
    return Err(sync_locked.skip(site, tool, f"no zig release for {site.platform}/{arch_of(site)}"))
  }
  let triple = site.triple
  let home = fp"{site.data}/zig"
  let releases = fp"{home}/releases"
  let current = fp"{home}/current"
  let launcher = fp"{site.dest}/zig"
  let state_path = fp"{site.state}/zig"
  if state_path.is_symlink() ?? false {
    return Err(sync_locked.skip(site, tool, f"{state_path} is not a managed state file"))
  }
  for location in [home, releases] {
    if !managed_directory(location) {
      return Err(sync_locked.skip(site, tool, f"{location} is not a managed directory"))
    }
  }
  let recorded = sync_locked.followed_file(state_path)
  if sync_locked.lexists(launcher) {
    if !(launcher.is_symlink() ?? false) or sync_locked.link_text(launcher) != fp"{current}/bin/zig".display() or !recorded {
      return Err(sync_locked.skip(site, tool, f"{launcher} is not a managed launcher"))
    }
  }
  if sync_locked.lexists(current) {
    let target = sync_locked.link_text(current)
    if !(current.is_symlink() ?? false) or !target.starts_with("/") or Path(target).parent().display() != releases.display() or !recorded {
      return Err(sync_locked.skip(site, tool, f"{current} is not a managed release link"))
    }
  }
  let pin = if let found = locked_asset(site, tool, triple) { found } else {
    return Err(sync_locked.skip(site, tool, f"tools.lock.json has no zig asset for {triple}"))
  }
  let shaped = regex.compile("^release-[0-9a-f]{40}$")?.matches(pin.tag)
  if !shaped or pin.name != f"zig-{ZIG_VERSION}-{triple}.tar.xz" {
    return Err(sync_locked.skip(site, tool, "invalid release tag or asset in tools.lock.json"))
  }
  let tag = pin.tag
  let base = f"https://github.com/{ZIG_REPOSITORY}/releases/download/{tag}"
  let listing = if let found = sync_release.release_listing(base, "zig", triple, ZIG_VERSION)? { found } else {
    return unchecked(site, tool, f"{tag} lists no zig asset for {triple}")
  }
  if listing.asset != pin.name or listing.sha256 != pin.sha256 {
    return Err(sync_locked.skip(site, tool, f"{tag} SHA256SUMS differs from tools.lock.json"))
  }
  let receipt = fp"{releases}/.{tag}-{triple}.json"
  let release_dir = fp"{releases}/{tag}-{triple}"
  if sync_locked.lexists(receipt) and !(fs.stat(release_dir, follow_symlinks: true) is Ok(_)) {
    return Err(sync_locked.skip(site, tool, f"{receipt} already exists"))
  }
  let zig = Zig(tag: tag, triple: triple, asset: pin.name, expected: listing.sha256, releases: releases, current: current,
                launcher: launcher, receipt: receipt)
  if zig.expected.count_chars() != 64 {
    return unchecked(site, tool, f"{ZIG_REPOSITORY} {tag} has no {triple} artifact")
  }
  sync_release.check_release_manifest(site, tool, base, tag, "zig", triple, listing.version, pin.name, listing.sums)?
  if sync_locked.lexists(release_dir) {
    if (release_dir.is_symlink() ?? false) or !cached(zig, release_dir, ownership)? {
      return Err(sync_locked.skip(site, tool, f"{release_dir} is not a verified cached release"))
    }
    let state = validate(site, zig, release_dir)?
    return activate(site, zig, release_dir, state, true, [])
  }
  let top = f"zig-{ZIG_VERSION}-{triple}"
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let file = fetch_archive(site, tool, tag, ZIG_REPOSITORY, triple, pin.name, zig.expected, pin.size, scratch.host_path()?, top)?
  let claims = sync_locked.claim_dirs(site, releases)?
  releases.mkdir(parents: true)?
  let holder = fs.tempdir_in(releases)?
  let staged = holder.host_path()?
  extract_staged(site, tool, file, staged, top)?
  let state = match validate(site, zig, staged) {
    Ok(found) => found
    Err(failure) => {
      staged.remove()?
      return Err(failure)
    }
  }
  staged.rename(to: release_dir, overwrite: true)?
  activate(site, zig, release_dir, state, false, claims)
}

proc install_binary(site: sync_locked.Site, name: Str, member: Bytes, record: Str) -> Result[List[sync_ownership.Owned], Error] {
  let holder = fs.tempdir_in(site.dest)?
  defer { holder.close()? }
  let staged = fp"{site.dest}/.{name}.{holder.host_path()?.basename().replace(".tmp", with: "")}"
  staged.write(member)?
  staged.chmod(384)?
  if site.platform == "darwin" {
    let search = path_env(site)?
    let location = staged.display()
    let _ = process.run(process.command_argv("xattr", ["xattr", "-d", "com.apple.quarantine", location], env: {PATH: search}))
    let signed = process.run(process.command_argv("codesign", ["codesign", "-fs", "-", location], env: {PATH: search}))?
    if !signed.exited_with(0) {
      let code = if signed.signaled() { 0 - signed.signal_number()? } else { signed.exit_code()? }
      return Err(BundleError.Command(f"command failed ({code}): codesign -fs - {location}"))
    }
  }
  staged.chmod(457)?
  let launcher = fp"{site.dest}/{name}"
  staged.rename(to: launcher, overwrite: true)?
  let recorded = sync_locked.write_state(site, name, record)?
  sync_locked.ok(site, f"Installed {launcher}")
  Ok([sync_locked.owned("F", launcher), recorded])
}

proc tar_member(scratch: Path, file: Path, member: Str, index: Int) -> Result[Bytes?, Error] {
  let target = fp"{scratch}/member-{index}"
  match target.mkdir() {
    Ok(_) => {}
    Err(failure) => {
      sync_fetch.room(failure, target)?
      return Ok(null)
    }
  }
  match archive.extract(file, target, .Tar, compression: .Auto, members: [Path(member)], collision: .Replace, links: .Contained, special: .Refuse) {
    Ok(_) => {}
    Err(failure) => {
      sync_fetch.room(failure, target)?
      return Ok(null)
    }
  }
  return Ok(null) when !sync_locked.followed_file(fp"{target}/{member}")
  match fp"{target}/{member}".read_bytes() {
    Ok(body) => Ok(body)
    Err(_) => Ok(null)
  }
}

proc stage_uv_pair(file: Path, tree: Path, asset: Str) -> Bool {
  let members = [f"{asset}/uv", f"{asset}/uvx"]
  # The pair must be independent. Let the sequential path handle links and repeated names.
  match archive.extract(file, tree, .Tar, compression: .Auto, members: [Path(member) for member in members],
                        collision: .Refuse, links: .Refuse, special: .Refuse) {
    Ok(_) => {}
    Err(_) => { return false }
  }
  for member in members {
    match fs.stat(fp"{tree}/{member}", follow_symlinks: false) {
      Ok(stat) => { return false when stat.kind != "file" }
      Err(_) => { return false }
    }
  }
  true
}

proc install_uv(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let tool = "uv"
  let target = if site.platform == "darwin" { f"{arch_of(site)}-apple-darwin" } else { f"{arch_of(site)}-unknown-linux-musl" }
  if site.triple not in RELEASE_TRIPLES {
    return Err(sync_locked.skip(site, tool, f"no upstream release for {site.platform}/{arch_of(site)}"))
  }
  let asset = f"uv-{target}"
  var pinned_sha = ""
  var tag = ""
  if let held = sync_locked.pinned_release(site, tool)? {
    if held.repository != "astral-sh/uv" {
      return Err(sync_locked.skip(site, tool, f"build.pin.json pins uv to {held.repository}, not astral-sh/uv"))
    }
    let wanted = match held.assets.get(site.triple) {
      Ok(found) => found
      Err(_) => { return Err(sync_locked.skip(site, tool, f"build.pin.json pins no {site.triple} asset for uv")) }
    }
    if wanted.name != f"{asset}.tar.gz" {
      return Err(sync_locked.skip(site, tool, f"pinned uv release {held.tag} lists {wanted.name}, not {asset}.tar.gz"))
    }
    pinned_sha = wanted.sha256
    tag = held.tag
  } else {
    let tags = sync_release.release_tags(UV_FEED, "", "")?
    if tags.len() == 0 {
      return unchecked(site, tool, "no release found")
    }
    tag = tags[0]
  }
  let url = f"https://github.com/astral-sh/uv/releases/download/{tag}/{asset}.tar.gz"
  let record = sync_release.asset_record(url)?
  if record == "" {
    return unchecked(site, tool, f"{asset}.tar.gz is not available in {tag}")
  }
  let commands = ["uv", "uvx"]
  if is_current(site, "uv", record) and is_current(site, "uvx", record) {
    sync_locked.current(site, f"uv is current ({tag})")
    var held: List[sync_ownership.Owned] = []
    for command in commands {
      held = held.push(sync_locked.owned("F", fp"{site.dest}/{command}"))
      held = held.push(sync_locked.owned("F", fp"{site.state}/{command}"))
    }
    return Ok(sync_locked.Effect(claims: held, removed: [], changed: false))
  }
  sync_locked.fetching(site, f"Downloading {asset}.tar.gz ...")
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let root = scratch.host_path()?
  let file = fp"{root}/archive"
  match sync_fetch.download(url, UNLIMITED, file) {
    Ok(_) => {}
    Err(failure) => {
      sync_fetch.room(failure, file)?
      return Err(sync_locked.skip(site, tool, "download failed"))
    }
  }
  var expected = pinned_sha
  if expected == "" {
    match sync_fetch.get(url + ".sha256", UNLIMITED) {
      Ok(response) => { expected = sync_release.sums_for(response.body.utf8() ?? "", f"{asset}.tar.gz") }
      Err(_) => { return Err(sync_locked.skip(site, tool, "checksum download failed")) }
    }
  }
  if expected.count_chars() != 64 or hash.sha256(file)?.hex() != expected {
    return Err(sync_locked.skip(site, tool, "checksum mismatch"))
  }
  let tree = fp"{root}/members"
  var pair_staged = stage_uv_pair(file, tree, asset)
  if !pair_staged { let _ = tree.remove(missing_ok: true) }
  var claims: List[sync_ownership.Owned] = []
  var index = 0
  for command in commands {
    index += 1
    let name = f"{asset}/{command}"
    var staged: Bytes? = null
    if pair_staged {
      match fp"{tree}/{name}".read_bytes() {
        Ok(body) => { staged = body }
        Err(_) => {
          pair_staged = false
          let _ = tree.remove(missing_ok: true)
        }
      }
    }
    let member = if let found = staged { found } else if let found = tar_member(root, file, name, index)? { found } else {
      return Err(sync_locked.skip(site, tool, f"{asset}.tar.gz does not contain {command}"))
    }
    claims = claims + install_binary(site, command, member, record)?
  }
  Ok(sync_locked.Effect(claims: claims, removed: [], changed: true))
}

## Install node-build, uv or zig; the caller merges the effect's claims under the writer lease when it changed.
export proc install(site: sync_locked.Site, tool: Str, ownership: Path) -> Result[sync_locked.Effect, Error] {
  match tool {
    "node-build" => install_nodebuild(site)
    "uv" => install_uv(site)
    "zig" => install_zig(site, ownership)
    else => Err(sync_locked.skip(site, tool, "not a bundle tool"))
  }
}
