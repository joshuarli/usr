##! Fill the XSH runtime, checker and library locks from published releases: the lock rows, the HTTPS-only fetch they come through and the scan of the buildlib modules that sync imports. xsh_lock.xsh is the command that writes them.

use sync_fetch
use sync_net

## A release asset, redirect or wheel that cannot be pinned.
export error LockError = Refused

const RUNTIME_RELEASES = "https://github.com/laputa-systems/xsh/releases/download"
const LIBRARY_RELEASES = "https://github.com/laputa-systems/buildlib/releases/download"
const WHEELS = "https://pypi.17166969.xyz/current/wheels"
const TARGETS = ["aarch64-apple-darwin", "aarch64-unknown-linux-musl", "x86_64-unknown-linux-musl"]
const SUFFIXES = ["aarch64-apple-darwin", "aarch64-linux-musl", "x86_64-linux-musl"]
const BODY_LIMIT = 1073741824
const REDIRECT_LIMIT = 10
const LOCK_MODE = 0o644

proc refused(message: Str) -> Error {
  LockError.Refused(message)
}

## The absolute HTTPS location a redirect from from names, or a refusal for any other location. An absolute path stays on from's host.
export proc redirect_target(from: Str, location: Str) -> Result[Str, Error] {
  return Ok(location) when location.starts_with("https://")
  if location.starts_with("/") and !location.starts_with("//") {
    return Ok("https://" + from.split("/", maxsplit: 3)[2] + location)
  }
  Err(refused(f"refusing a redirect from {from} to a non-HTTPS location: {location}"))
}

proc online(url: Str) -> Result[Bytes, Error] {
  var target = sync_fetch.routed(url)?
  var hops = 0
  while true {
    let authorization = sync_fetch.forge_authorization(target)?
    var headers = [{name: "User-Agent", value: "usr-sync"}]
    if authorization != "" { headers = headers.push({name: "Authorization", value: authorization}) }
    let response = match sync_net.request({url: target, method: "GET", max_body_bytes: BODY_LIMIT, fail_status: true, redirects: 0,
                                           redirect_limit: "return", timeout: 120s, headers: headers}) {
      Ok(found) => found
      Err(failure) => { return Err(sync_fetch.forge_failure(failure, target)?) }
    }
    return Ok(response.body) when response.status < 300 or response.status >= 400
    return Err(refused(f"more than {REDIRECT_LIMIT} redirects from {url}")) when hops == REDIRECT_LIMIT
    let locations = [header.value for header in response.headers if header.name.lower() == "location"]
    return Err(refused(f"redirect from {target} names no location")) when locations.len() != 1
    target = redirect_target(target, locations[0])?
    hops += 1
  }
  Ok(bytes.from_text(""))
}

## The body of an HTTPS URL, following redirects only to HTTPS locations. SYNC_XSH_OFFLINE_URLS serves a fixture map instead of the network.
export proc fetch(url: Str) -> Result[Bytes, Error] {
  return online(url) when env.get_or("SYNC_XSH_OFFLINE_URLS", "")? == ""
  let response = sync_fetch.get(url, BODY_LIMIT)?
  return Err(refused(f"{url} was answered from a non-HTTPS location: {response.url}")) when !response.url.starts_with("https://")
  Ok(response.body)
}

## The raw executables an XSH release publishes that usr pins.
export enum Product: Str { Runtime = "xsh", Checker = "xsht" }

proc asset_row(target: Str, release: Str, name: Str, revision: Str) -> Result[Str, Error] {
  let url = f"{RUNTIME_RELEASES}/{release}/{name}"
  let body = fetch(url)?
  let digest = hash.sha256(body).hex()
  return Err(refused(f"{name} is empty")) when body.is_empty()
  return Err(refused(f"{name} does not match its .sha256 sidecar")) when fetch(url + ".sha256")?.utf8()? != f"{digest}  {name}\n"
  Ok(f"{target} {url} {body.len()} {digest} {revision}")
}

## The lock rows pinning every target's raw asset of product in the release tag, each checked against its .sha256 sidecar.
export proc product_rows(product: Product, tag: Str) -> Result[List[Str], Error] {
  return Err(refused(f"not an XSH release tag: {tag}")) when !regex.compile("^release-[0-9a-f]{40}$")?.matches(tag)
  let revision = tag.replace("release-", with: "")
  var rows: List[Str] = []
  for index in range(TARGETS.len()) { rows = rows.push(asset_row(TARGETS[index], tag, f"{product}-{tag}-{SUFFIXES[index]}", revision)?) }
  Ok(rows)
}

## The lock beside the runtime lock that pins the same XSH revision built for plain x86-64. While it exists, both move together.
export pure portable_lock(lock: Path) -> Path {
  fp"{lock.parent()}/{lock.name().replace(".lock", with: "")}-portable.lock"
}

## The one row pinning the plain x86-64 product published for the release tag, which has its own release portable-REVISION.
export proc portable_row(product: Product, tag: Str) -> Result[Str, Error] {
  return Err(refused(f"not an XSH release tag: {tag}")) when !regex.compile("^release-[0-9a-f]{40}$")?.matches(tag)
  let revision = tag.replace("release-", with: "")
  match asset_row("x86_64-unknown-linux-musl", f"portable-{revision}", f"{product}-portable-{revision}-x86_64-linux-musl", revision) {
    Ok(row) => Ok(row)
    Err(failure) => Err(refused(f"cannot pin a portable {product} for {tag}: {failure.message}; publish portable-{revision} first, or delete the portable lock to drop CPUs older than x86-64-v3"))
  }
}

## The XSH revision a runtime lock pins for x86_64 Linux.
export proc x86_revision(lock: Path) -> Result[Str, Error] {
  for line in lock.read_text()?.lines() {
    let fields = line.fields()
    return Ok(fields[4]) when fields.len() == 5 and fields[0] == "x86_64-unknown-linux-musl"
  }
  Err(refused(f"{lock} pins no x86_64 Linux runtime"))
}

proc use_lines(text: Str) -> List[Str] {
  [line.trim() for line in text.lines() if line.trim().starts_with("use ")]
}

## The buildlib modules the sync sources import: every module a use line in source names, except the modules source holds.
export proc imported_buildlib_modules(source: Path) -> Result[List[Str], Error] {
  var local: Map[Bool] = {}
  var sources: List[Path] = []
  for entry in fs.children(source)? {
    if entry.kind == "file" and entry.name.ends_with(".xsh") {
      local = local.set(entry.name.replace(".xsh", with: ""), true)
      sources = sources.push(entry.path)
    }
  }
  var wanted: Map[Bool] = {}
  for location in sources {
    for line in use_lines(location.read_text()?) {
      let name = line.fields()[1]
      if regex.compile("^[A-Za-z0-9_]+$")?.matches(name) and name not in local { wanted = wanted.set(name, true) }
    }
  }
  Ok(wanted.keys() |> sort() |> collect())
}

pure record_digest(content: Bytes) -> Str {
  "sha256=" + hash.sha256(content).base64().replace("+", with: "-").replace("/", with: "_").replace("=", with: "")
}

enum LibraryRelease { Archive, Wheel }

proc parse_library_release(release: Str) -> Result[LibraryRelease, Error] {
  return Ok(.Archive) when regex.compile("^release-[0-9a-f]{40}$")?.matches(release)
  return Err(refused(f"not a release version: {release}")) when !regex.compile("^[0-9]+(\\.[0-9]+)*$")?.matches(release)
  Ok(.Wheel)
}

proc archive_library_rows(tag: Str, source: Path) -> Result[List[Str], Error] {
  let url = f"{LIBRARY_RELEASES}/{tag}/buildlib-xsh.zip"
  let body = fetch(url)?
  return Err(refused("the buildlib XSH archive is empty")) when body.is_empty()
  var members: List[Str] = []
  for entry in archive.list(body, .Zip)? {
    let name = entry.path.display()
    if regex.compile("^[A-Za-z0-9_][A-Za-z0-9_.]*\\.xsh$")?.matches(name) and !name.ends_with("_test.xsh") {
      members = members.push(name)
    }
  }
  return Err(refused("the buildlib XSH archive holds no modules")) when members.is_empty()
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let unpacked = fp"{scratch.host_path()?}/archive"
  archive.extract(body, unpacked, .Zip, members: [Path(name) for name in members], collision: .Refuse, links: .Refuse, special: .Refuse)?
  var modules: Map[Str] = {}
  for name in members {
    let content = fp"{unpacked}/{name}".read_bytes()?
    modules = modules.set(name, hash.sha256(content).hex())
  }
  let missing = [f"{name}.xsh" for name in imported_buildlib_modules(source)? if f"{name}.xsh" not in modules]
  return Err(refused("the archive lacks modules sync imports: " + missing.join(separator: " "))) when missing.len() > 0
  var rows = [f"archive {url} {body.len()} {hash.sha256(body).hex()}"]
  for name in modules.keys() |> sort() |> collect() { rows = rows.push(f"module {name} {modules.get(name)?}") }
  Ok(rows)
}

## The lock rows pinning a laputa-buildlib wheel version or standalone XSH archive release tag, its untested modules and the modules the sync sources in source import. A wheel checks each module against its RECORD; an archive pins its byte count and SHA-256.
export proc library_rows(release: Str, source: Path) -> Result[List[Str], Error] {
  let kind = parse_library_release(release)?
  if kind == .Archive { return archive_library_rows(release, source) }
  wheel_library_rows(release, source)
}

proc wheel_library_rows(version: Str, source: Path) -> Result[List[Str], Error] {
  let url = f"{WHEELS}/laputa_buildlib-{version}-py3-none-any.whl"
  let body = fetch(url)?
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let record_name = f"laputa_buildlib-{version}.dist-info/RECORD"
  var members: List[Str] = []
  for entry in archive.list(body, .Zip)? {
    let name = entry.path.display()
    let leaf = name.replace("buildlib/xsh/", with: "")
    if name.starts_with("buildlib/xsh/") and regex.compile("^[A-Za-z0-9_][A-Za-z0-9_.]*\\.xsh$")?.matches(leaf) and !leaf.ends_with("_test.xsh") {
      members = members.push(name)
    }
  }
  let unpacked = fp"{scratch.host_path()?}/wheel"
  archive.extract(body, unpacked, .Zip, members: [Path(record_name)] + [Path(name) for name in members], collision: .Replace, links: .Refuse, special: .Refuse)?
  var recorded: Map[Str] = {}
  for row in csv.decode(fp"{unpacked}/{record_name}".read_text()?, headers: false)?.require(List[List[Str]])? {
    if row.len() > 1 { recorded = recorded.set(row[0], row[1]) }
  }
  var modules: Map[Str] = {}
  for name in members {
    let content = fp"{unpacked}/{name}".read_bytes()?
    return Err(refused(f"{name} does not match the wheel's RECORD")) when (recorded.get(name) ?? "") != record_digest(content)
    modules = modules.set(name.replace("buildlib/xsh/", with: ""), hash.sha256(content).hex())
  }
  let missing = [f"{name}.xsh" for name in imported_buildlib_modules(source)? if f"{name}.xsh" not in modules]
  return Err(refused("the wheel lacks modules sync imports: " + missing.join(separator: " "))) when missing.len() > 0
  var rows = [f"wheel {url} {body.len()} {hash.sha256(body).hex()}"]
  for name in modules.keys() |> sort() |> collect() { rows = rows.push(f"module {name} {modules.get(name)?}") }
  Ok(rows)
}

## Replaces lock with the rows, whole, mode 0644.
export proc write_lock(lock: Path, rows: List[Str]) -> Result[Unit, Error] {
  let root = fs.open_root(lock.parent())?
  defer { root.close()? }
  root.write_atomic(Path(lock.name()).require(RelPath)?, [row + "\n" for row in rows].join(separator: ""), mode: LOCK_MODE)
}
