##! The disposable checkout, home, served URLs, fake commands and archives that the XSH tools tests share, as sync tools sees them offline.
##!
##! setup() builds the checkout under the case root as the Python SyncFixture, XshToolsFixture and XshHomeFixture did: the real sync sources, a seeded tool cache and fake leaf installers. What a Python test kept in attributes lives in files under the root, so it survives between the procs of one case: the platform in "platform", environment overrides in "env-overrides.json", and the served URLs in "offline-urls.json".

use xsh_prepared as xp

## The path in a home that holds the seeded tool cache, which fixtures do not record.
export const SKIPPED = [".local/share/buildlib/cache"]
const COPIED_FILES = ["usr-hook.pin.json", "omp.pin.json", "omp-release-key.pem", "omp-config.yml", "omp-launch.sh"]
const PROGRAM_TEXT = "#!/bin/sh\nexit 0\n"

## The host identity the launcher reads from uname.
export enum Platform: Str { Darwin = "darwin", Linux = "linux" }

## What an archive member is.
export enum Kind { File, Dir, Sym, Hard, Fifo }

## One member of an archive; target is a link's destination. A tar stores mode & 0o7777; a zip stores mode as the whole Unix mode.
export type Member = {name: Str, kind: Kind, data: Bytes, target: Str, mode: Int}

## What uname reports for a platform.
export type Identity = {system: Str, machine: Str, arch: Str}

## The uname identity of platform.
export proc identity(platform: Platform) -> Identity {
  if platform == .Darwin { Identity(system: "Darwin", machine: "arm64", arch: "aarch64") } else { Identity(system: "Linux", machine: "x86_64", arch: "x86_64") }
}

## A regular file.
export proc file(name: Str, data: Bytes, mode: Int = 0o755) -> Member {
  Member(name: name, kind: .File, data: data, target: "", mode: mode)
}

## A regular file of text.
export proc text_file(name: Str, text: Str, mode: Int = 0o755) -> Member {
  file(name, bytes.from_text(text), mode)
}

## A directory.
export proc dir(name: Str, mode: Int = 0o700) -> Member {
  Member(name: name, kind: .Dir, data: bytes.from_text(""), target: "", mode: mode)
}

## A symbolic link to target.
export proc sym(name: Str, target: Str, mode: Int = 0o755) -> Member {
  Member(name: name, kind: .Sym, data: bytes.from_text(""), target: target, mode: mode)
}

## A hard link to target.
export proc hard(name: Str, target: Str, mode: Int = 0o755) -> Member {
  Member(name: name, kind: .Hard, data: bytes.from_text(""), target: target, mode: mode)
}

## A FIFO.
export proc fifo(name: Str) -> Member {
  Member(name: name, kind: .Fifo, data: bytes.from_text(""), target: "", mode: 0o755)
}

## The SHA-256 of data, in hex.
export proc digest(data: Bytes) -> Str {
  hash.sha256(data).hex()
}

## The SHA-256 of text, in hex.
export proc digest_text(text: Str) -> Str {
  digest(bytes.from_text(text))
}

## The lines of text, which Python's splitlines() finds when text holds only newlines.
export proc lines_of(text: Str) -> List[Str] {
  return [] when text == ""
  let pieces = text.split("\n")
  if text.ends_with("\n") { pieces[0..pieces.len() - 1] } else { pieces }
}

## A Bytes of the byte values.
export proc octets(values: List[Int]) -> Result[Bytes, Error] {
  bytes.from_ints(values)
}

proc octal_digits(value: Int, width: Int) -> Str {
  var digits = ""
  var rest = value
  while rest > 0 {
    digits = f"{rest % 8}" + digits
    rest = rest / 8
  }
  while digits.byte_len() < width { digits = "0" + digits }
  digits
}

proc octal_field(value: Int, width: Int) -> Result[Bytes, Error] {
  Ok(bytes.concat([bytes.from_text(octal_digits(value, width - 1)), bytes.zero(1)?]))
}

proc padded(text: Str, width: Int) -> Result[Bytes, Error] {
  let encoded = bytes.from_text(text)
  Ok(bytes.concat([encoded, bytes.zero(width - encoded.len())?]))
}

proc byte_sum(data: Bytes) -> Int {
  var total = 0
  for index in range(data.len()) { total += data.byte_at(index) ?? 0 }
  total
}

proc tar_type(kind: Kind) -> Str {
  if kind == .Dir { return "5" }
  if kind == .Sym { return "2" }
  if kind == .Hard { return "1" }
  if kind == .Fifo { return "6" }
  "0"
}

proc tar_header(member: Member) -> Result[Bytes, Error] {
  let name = if member.kind == .Dir and !member.name.ends_with("/") { member.name + "/" } else { member.name }
  let size = if member.kind == .File { member.data.len() } else { 0 }
  let before = bytes.concat([padded(name, 100)?, octal_field(member.mode.bit_and(0o7777), 8)?, octal_field(0, 8)?, octal_field(0, 8)?,
                             octal_field(size, 12)?, octal_field(0, 12)?])
  let after = bytes.concat([padded(member.target, 100)?, bytes.from_text("ustar"), bytes.zero(1)?, bytes.from_text("00"), bytes.zero(64)?,
                            bytes.zero(16)?, bytes.zero(155)?])
  let kind = bytes.from_text(tar_type(member.kind))
  let blank = bytes.from_text("        ")
  let sum = byte_sum(before) + byte_sum(blank) + byte_sum(kind) + byte_sum(after)
  let checksum = bytes.concat([bytes.from_text(octal_digits(sum, 6)), bytes.zero(1)?, bytes.from_text(" ")])
  Ok(bytes.concat([before, checksum, kind, after, bytes.zero(12)?]))
}

## The members as an uncompressed tar the way Python's tarfile writes one: ustar headers, no timestamps or owners, two zero blocks, and padding to 10240 bytes.
export proc tar(members: List[Member]) -> Result[Bytes, Error] {
  var chunks: List[Bytes] = []
  var size = 0
  for member in members {
    let header = tar_header(member)?
    chunks = chunks.push(header)
    size += header.len()
    if member.kind == .File and member.data.len() > 0 {
      let rounded = (member.data.len() + 511) / 512 * 512
      chunks = chunks.push(member.data)
      chunks = chunks.push(bytes.zero(rounded - member.data.len())?)
      size += rounded
    }
  }
  chunks = chunks.push(bytes.zero(1024)?)
  size += 1024
  let rest = size % 10240
  if rest > 0 { chunks = chunks.push(bytes.zero(10240 - rest)?) }
  Ok(bytes.concat(chunks))
}

## data compressed as format ("gzip" or "xz") at level.
export proc compressed(c: xp.Case, data: Bytes, format: Str, level: Int) -> Result[Bytes, Error] {
  let place = fp"{c.scratch}/pack"
  place.mkdir(parents: true)?
  let source = fp"{place}/in"
  let target = fp"{place}/out"
  source.write(data)?
  target.remove()?
  compression.transform(source, target, format, false, level, false, false, true)?
  let found = target.read_bytes()?
  source.remove()?
  target.remove()?
  Ok(found)
}

## How a tar is compressed.
export enum Packing { Xz, Gzip, Plain }

## The members as a tar compressed as packing says.
export proc packed(c: xp.Case, members: List[Member], packing: Packing = .Xz) -> Result[Bytes, Error] {
  let whole = tar(members)?
  if packing == .Plain { return Ok(whole) }
  if packing == .Gzip { compressed(c, whole, "gzip", 9) } else { compressed(c, whole, "xz", 6) }
}

proc le(value: Int, width: Int) -> Result[Bytes, Error] {
  bytes.pack_le(value, width)
}

## The members as a zip of stored entries: external attributes are mode << 16, and a symbolic link's data is its target.
export proc zip_pack(members: List[Member]) -> Result[Bytes, Error] {
  var body: List[Bytes] = []
  var directory: List[Bytes] = []
  var offset = 0
  for member in members {
    let label = if member.kind == .Dir and !member.name.ends_with("/") { member.name + "/" } else { member.name }
    let name = bytes.from_text(label)
    let data = if member.kind == .Sym { bytes.from_text(member.target) } else { member.data }
    let crc = hash.crc32(data)
    let tail = bytes.concat([le(crc, 4)?, le(data.len(), 4)?, le(data.len(), 4)?, le(name.len(), 2)?])
    let local = bytes.concat([octets([80, 75, 3, 4])?, le(20, 2)?, le(0, 2)?, le(0, 2)?, le(0, 2)?, le(33, 2)?, tail, le(0, 2)?, name, data])
    let attributes = if member.kind == .Sym { 0o120777 } else { member.mode }
    let entry = bytes.concat([octets([80, 75, 1, 2])?, le(788, 2)?, le(20, 2)?, le(0, 2)?, le(0, 2)?, le(0, 2)?, le(33, 2)?, tail, le(0, 2)?, le(0, 2)?,
                              le(0, 2)?, le(0, 2)?, le(attributes * 65536, 4)?, le(offset, 4)?, name])
    body = body.push(local)
    directory = directory.push(entry)
    offset += local.len()
  }
  let central = bytes.concat(directory)
  let finish = bytes.concat([octets([80, 75, 5, 6])?, le(0, 2)?, le(0, 2)?, le(members.len(), 2)?, le(members.len(), 2)?, le(central.len(), 4)?, le(offset, 4)?, le(0, 2)?])
  Ok(bytes.concat(body + [central, finish]))
}

## A path below the test home.
export proc home(c: xp.Case, relative: Str) -> Path {
  fp"{c.root}/home/{relative}"
}

## Writes an executable (by default) script under the case root.
export proc script(c: xp.Case, relative: Str, text: Str, mode: Int = 0o755) -> Result[Unit, Error] {
  let target = fp"{c.root}/{relative}"
  target.parent().mkdir(parents: true)?
  target.write(text, mode)
}

## Writes a file below the home, creating its directories.
export proc write(c: xp.Case, relative: Str, text: Str = "", mode: Int = 0o755) -> Result[Unit, Error] {
  let target = home(c, relative)
  target.parent().mkdir(parents: true)?
  target.write(text, mode)
}

## Writes a file of bytes below the home, creating its directories.
export proc write_bytes(c: xp.Case, relative: Str, data: Bytes, mode: Int = 0o755) -> Result[Unit, Error] {
  let target = home(c, relative)
  target.parent().mkdir(parents: true)?
  target.write(data, mode)
}

## Makes a symbolic link below the home, creating its directories.
export proc link(c: xp.Case, relative: Str, target: Str) -> Result[Unit, Error] {
  let place = home(c, relative)
  place.parent().mkdir(parents: true)?
  place.symlink(to: Path(target))
}

## Creates a directory below the home.
export proc mkdir(c: xp.Case, relative: Str) -> Result[Unit, Error] {
  home(c, relative).mkdir(parents: true)
}

proc seed(c: xp.Case) -> Result[Unit, Error] {
  let cache = home(c, ".local/share/buildlib/cache")
  let bundles: List[List[Str]] = [["fd", "fd"], ["gluon", "gluon-build", "meson", "ninja"],
                                  ["git", "bin/git", "bin/git-shell", "bin/git-upload-archive", "bin/git-upload-pack", "bin/git-receive-pack"], ["cpython", "bin/python3.15"]]
  for bundle in bundles {
    let payload = fp"{cache}/{bundle[0]}/{digest_text(bundle[0])}"
    for member in bundle[1..bundle.len()] {
      let program = fp"{payload}/{member}"
      program.parent().mkdir(parents: true)?
      program.write(PROGRAM_TEXT, 0o755)?
    }
  }
  fp"{cache}/cpython/{digest_text("cpython")}/bin/python3".symlink(to: Path("python3.15"))?
  Ok()
}

## Empties the home and reseeds the tool cache.
export proc reset_home(c: xp.Case) -> Result[Unit, Error] {
  let place = fp"{c.root}/home"
  place.remove()?
  place.mkdir(parents: true)?
  seed(c)
}

proc host_triple() -> Result[Str, Error] {
  let host = system.uname()?
  let machine = if host.machine == "arm64" { "aarch64" } else { host.machine }
  Ok(if host.sysname == "Darwin" { f"{machine}-apple-darwin" } else { f"{machine}-unknown-linux-musl" })
}

proc copy_into(from: Path, to: Path) -> Result[Unit, Error] {
  let _ = fs.copy_file(from, to)?
  Ok()
}

proc locked_tools(triple: Str) -> Result[Map[Any], Error] {
  let rows: List[List[Str]] = [["fd", "laputa-systems/fd", ""], ["gluon", "laputa-systems/gluon", ""], ["git", "laputa-systems/git-build", "2.50.0"],
                               ["cpython", "laputa-systems/python-build", "3.15.1"]]
  var entries: Map[Any] = {}
  for row in rows {
    let tool = row[0]
    let name = if row[2] != "" { f"{tool}-{row[2]}-{triple}.tar.xz" } else { f"{tool}-{triple}.tar.xz" }
    var assets: Map[Any] = {}
    assets = assets.set(triple, {name: name, size: 1, sha256: digest_text(tool)})
    entries = entries.set(tool, {repository: row[1], tag: "release-test", product: tool, version: row[2], assets: assets})
  }
  Ok(entries)
}

## Builds the checkout under the case root: the sync launcher and sources, all switches on, fake leaf installers, a seeded home, and for home_files the host files plan and doctor read. The platform starts as the one uname reports for real.
export proc setup(c: xp.Case, home_files: Bool = false) -> Result[Unit, Error] {
  let root = c.root
  let repository = xp.repository()?
  for relative in ["tools/sync", "dotfiles/base", "dotfiles/linux", "bin", "home", "host-root", "bootstrap"] { fp"{root}/{relative}".mkdir(parents: true)? }
  let switches = json.read(fp"{repository}/harnesses.json")?.require(Map[Any])?
  var enabled: Map[Any] = {}
  for pair in switches { enabled = enabled.set(pair.key, true) }
  fp"{root}/harnesses.json".write(json.encode(enabled)?)?
  copy_into(fp"{repository}/sync", fp"{root}/sync")?
  script(c, "bootstrap/buildlib-run", "#!/bin/sh\necho python-attempted >&2\nexit 99\n")?
  for entry in fs.children(fp"{repository}/tools/sync")? {
    if entry.kind == "file" and entry.name.ends_with(".xsh") and !entry.name.starts_with("test_") {
      copy_into(entry.path, fp"{root}/tools/sync/{entry.name}")?
    }
  }
  for name in COPIED_FILES {
    if xp.has_file(fp"{repository}/tools/sync/{name}") { copy_into(fp"{repository}/tools/sync/{name}", fp"{root}/tools/sync/{name}")? }
  }
  let triple = host_triple()?
  var lock: Map[Any] = {}
  lock = lock.set("schema", 1)
  lock = lock.set("tools", locked_tools(triple)?)
  fp"{root}/tools.lock.json".write(json.encode(lock)?)?
  for name in ["launchctl", "codesign", "xattr"] { script(c, f"bin/{name}", "#!/bin/sh\nexit 0\n")? }
  if home_files {
    for relative in ["host/alpine/tools-server.txt", "host/macos/Brewfile"] {
      fp"{root}/{relative}".parent().mkdir(parents: true)?
      copy_into(fp"{repository}/{relative}", fp"{root}/{relative}")?
    }
    script(c, "bin/brew", "#!/bin/sh\nexit 1\n")?
  }
  fp"{root}/env-overrides.json".write("{}")?
  seed(c)
}

proc overrides(c: xp.Case) -> Result[Map[Str], Error] {
  Ok(json.read(fp"{c.root}/env-overrides.json")?.require(Map[Str])?)
}

## Sets (or with an empty value, blanks) a variable in every later sync run of this case.
export proc setenv(c: xp.Case, name: Str, value: Str) -> Result[Unit, Error] {
  let found = overrides(c)?
  fp"{c.root}/env-overrides.json".write(json.encode(found.set(name, value))?)?
  let gone = dropped(c)?
  if name in gone { fp"{c.root}/env-drops.json".write(json.encode([each for each in gone if each != name])?)? }
  Ok()
}

proc dropped(c: xp.Case) -> Result[List[Str], Error] {
  let location = fp"{c.root}/env-drops.json"
  if !xp.has_file(location) { return Ok([]) }
  Ok(json.read(location)?.require(List[Str])?)
}

## Removes a variable from every later sync run of this case, as if the host never set it.
export proc unsetenv(c: xp.Case, name: Str) -> Result[Unit, Error] {
  let found = overrides(c)?
  fp"{c.root}/env-overrides.json".write(json.encode(found.remove(name))?)?
  let gone = dropped(c)?
  if name not in gone { fp"{c.root}/env-drops.json".write(json.encode(gone.push(name))?)? }
  Ok()
}

## The child environment: hermetic, with the fixture's lock and profile and the pinned runtime, and the case's overrides last.
export proc environment(c: xp.Case) -> Result[Map[Str], Error] {
  let known = xp.runtime()?
  var variables: Map[Str] = {DL_PROFILE: "server", TARGET: f"{c.root}/home", USR_BUILDLIB_LOCK: f"{c.root}/tools.lock.json", SYNC_JOBS: "4",
                             SYNC_FD_XSH: known.exe, SYNC_FD_XSH_ENTRY: f"{known.library}/install.xsh"}
  for pair in overrides(c)? { variables = variables.set(pair.key, pair.value) }
  let found = xp.environment(c.root, variables, drop: dropped(c)?, search: [fp"{c.root}/bin"])?
  let cache = Path(found.get("XSH_PREPARED_CACHE")?)
  if fs.stat(cache)?.mode.bit_and(4095) != 0o700 { change_mode(c, "700", cache, found)? }
  Ok(found)
}

## Changes the mode of target (octal text such as "2755") with the system chmod, under the case environment.
export proc change_mode(c: xp.Case, mode: Str, target: Path, found: Map[Str]? = null) -> Result[Unit, Error] {
  let ran = xp.exec(["/bin/chmod", mode, target.display()], found ?? environment(c)?, c.root)?
  xp.expect(ran.code == 0, f"chmod {mode} {target}: {ran.err}")
}

## Sets the host identity the launcher reads from uname.
export proc use_platform(c: xp.Case, platform: Platform) -> Result[Unit, Error] {
  let known = identity(platform)
  fp"{c.root}/platform".write(json.encode(platform)?)?
  script(c, "bin/uname", "#!/bin/sh\ncase \"$1\" in -s) echo " + known.system + " ;; -m) echo " + known.machine + " ;; *) exec /usr/bin/uname \"$@\" ;; esac\n")
}

## Sets switches in the checkout's harnesses.json.
export proc switch(c: xp.Case, changes: Map[Bool]) -> Result[Unit, Error] {
  var found = json.read(fp"{c.root}/harnesses.json")?.require(Map[Any])?
  for pair in changes { found = found.set(pair.key, pair.value) }
  fp"{c.root}/harnesses.json".write(json.encode(found)?)
}

## The platform last set by use_platform().
export proc platform_of(c: xp.Case) -> Result[Platform, Error] {
  Ok(json.read(fp"{c.root}/platform")?.require(Platform)?)
}

proc urls_of(c: xp.Case) -> Result[Map[Any], Error] {
  Ok(json.read(fp"{c.root}/offline-urls.json")?.require(Map[Any])?)
}

proc store_urls(c: xp.Case, urls: Map[Any]) -> Result[Unit, Error] {
  fp"{c.root}/offline-urls.json".write(json.encode(urls)?)
}

proc entry_with(base: Map[Any], extra: Map[Any]) -> Map[Any] {
  var found = base
  for pair in extra { found = found.set(pair.key, pair.value) }
  found
}

## Forgets every served URL.
export proc clear_urls(c: xp.Case) -> Result[Unit, Error] {
  store_urls(c, {})
}

## Serves body at url, with extra fields in the offline map entry.
export proc put(c: xp.Case, url: Str, body: Bytes, extra: Map[Any] = {}) -> Result[Unit, Error] {
  let served = fp"{c.root}/served"
  served.mkdir(parents: true)?
  let target = fp"{served}/{digest_text(url)}"
  target.write(body)?
  store_urls(c, urls_of(c)?.set(url, entry_with({path: target.display()}, extra)))
}

## Serves text at url.
export proc put_text(c: xp.Case, url: Str, text: Str, extra: Map[Any] = {}) -> Result[Unit, Error] {
  put(c, url, bytes.from_text(text), extra)
}

## Makes url answer with status.
export proc refuse(c: xp.Case, url: Str, status: Int = 404, extra: Map[Any] = {}) -> Result[Unit, Error] {
  store_urls(c, urls_of(c)?.set(url, entry_with({status: status}, extra)))
}

## Stops serving url.
export proc unserve(c: xp.Case, url: Str) -> Result[Unit, Error] {
  store_urls(c, urls_of(c)?.remove(url))
}

## The text served at url, or null when it is not served from a file.
export proc served_text(c: xp.Case, url: Str) -> Result[Str?, Error] {
  let urls = urls_of(c)?
  if url not in urls { return Ok(null) }
  let entry = urls.get(url)?.require(Map[Any])?
  if "path" not in entry { return Ok(null) }
  let text: Str? = Path(entry.get("path")?.require(Str)?).read_text()?
  Ok(text)
}

## Serves the Atom feed of a repository's releases; each tag has the updated time next to it.
export proc feed(c: xp.Case, repository: Str, tags: List[List[Str]]) -> Result[Unit, Error] {
  var entries = ""
  for item in tags {
    entries += "<entry><updated>" + item[1] + "</updated><link rel=\"alternate\" href=\"https://github.com/" + repository + "/releases/tag/" + item[0] + "\"/></entry>"
  }
  put_text(c, f"https://github.com/{repository}/releases.atom", "<?xml version=\"1.0\"?><feed>" + entries + "</feed>")
}

## Serves a SHA256SUMS at base/SHA256SUMS listing each name and digest, sorted by name.
export proc sums(c: xp.Case, base: Str, lines: Map[Str]) -> Result[Unit, Error] {
  var text = ""
  let names = lines.keys() |> sort() |> collect()
  for name in names { text += lines.get(name)? + "  " + name + "\n" }
  put_text(c, f"{base}/SHA256SUMS", text)
}

## Empties the served URLs, the command log and the signing status, and reseeds the home: the start of one trace.
export proc begin(c: xp.Case) -> Result[Unit, Error] {
  reset_home(c)?
  clear_urls(c)?
  fp"{c.root}/commands.log".remove()?
  fp"{c.root}/signing-status".remove()?
  Ok()
}

## Runs sh sync with args under the case environment and fails unless it exits with status.
export proc sync(c: xp.Case, args: List[Str], status: Int = 0) -> Result[xp.Run, Error] {
  let found = environment(c)?
  let ran = xp.exec(["/bin/sh", f"{c.root}/sync"] + args, found, c.root)?
  xp.lacks("python was attempted", ran.err, "python-attempted")?
  xp.expect(ran.code == status, f"expected status {status}, got {ran.code}: {ran.out}{ran.err}")?
  Ok(ran)
}

## How a test turns a line or a listing key into the form its recordings hold.
export type Normalize = proc(text: Str) -> Result[Str, Error]

## What one sync tools run observed: its exit status, standard output without its last line (the JSON report), standard error without the lines a test hides, the report, the home as a tree, and the command log.
export type Seen = {status: Int, stdout: List[Str], stderr: List[Str], report: Map[Any], home: Map[Str], commands: List[Str]}

proc masked(normalize: Normalize, root: Str, text: Str) -> Result[Str, Error] {
  let shown = normalize(text.replace(root, with: xp.ROOT_TOKEN))?
  Ok(shown.replace(xp.ROOT_TOKEN, with: root))
}

## The home as a tree, as observe records it.
export proc listing(c: xp.Case, normalizer: Normalize) -> Result[Map[Str], Error] {
  let root = c.root.display()
  var listed: Map[Str] = {}
  for pair in xp.tree(fp"{c.root}/home", c.root, SKIPPED)? {
    listed = listed.set(masked(normalizer, root, pair.key)?, masked(normalizer, root, pair.value.replace(xp.ROOT_TOKEN, with: root))?)
  }
  Ok(listed)
}

## value in octal, written as Python's oct() writes it.
export proc oct_text(value: Int) -> Str {
  "0o" + octal_digits(value, 1)
}

## Observes a finished sync tools run; hide lists the prefixes of the standard error lines a test ignores.
export proc observe(c: xp.Case, ran: xp.Run, normalizer: Normalize, hide: List[Str]) -> Result[Seen, Error] {
  let root = c.root.display()
  let log = fp"{c.root}/commands.log"
  let commands = if xp.has_file(log) { lines_of(log.read_text()?) } else { [] }
  log.remove()?
  let out = lines_of(ran.out)
  var report = json.decode(masked(normalizer, root, out[out.len() - 1])?)?.require(Map[Any])?
  let host = system.uname()?.nodename.split(".")[0]
  if (report.get("host") ?? "") == host { report = report.set("host", "<host>") }
  var shown: List[Str] = []
  for line in out[0..out.len() - 1] { shown = shown.push(masked(normalizer, root, line)?) }
  var errors: List[Str] = []
  for line in lines_of(ran.err) {
    if [prefix for prefix in hide if line.starts_with(prefix)].len() == 0 { errors = errors.push(masked(normalizer, root, line)?) }
  }
  let listed = listing(c, normalizer)?
  var normal: List[Str] = []
  for line in commands { normal = normal.push(masked(normalizer, root, line)?) }
  Ok(Seen(status: ran.code, stdout: shown, stderr: errors, report: report, home: listed, commands: normal))
}

## The observation as a fixture holds it, with the exit status when with_status.
export proc recorded(seen: Seen, with_status: Bool = true) -> Map[Any] {
  var found: Map[Any] = {stdout: seen.stdout, stderr: seen.stderr, report: seen.report, home: seen.home, commands: seen.commands}
  if with_status { found = found.set("status", seen.status) }
  found
}

## Runs sync tools for tools and fails unless it exits with status.
export proc tools_run(c: xp.Case, tools: List[Str], status: Int = 0) -> Result[xp.Run, Error] {
  sync(c, ["tools"] + tools + ["--json"], status)
}

## Each task's state in a report.
export proc states(seen: Seen) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for task in seen.report.get("tasks")?.require(List[Map[Any]])? { found = found.push(task.get("state")?.require(Str)?) }
  Ok(found)
}

## Each task's detail in a report.
export proc details(seen: Seen) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for task in seen.report.get("tasks")?.require(List[Map[Any]])? { found = found.push(task.get("detail")?.require(Str)?) }
  Ok(found)
}

## Fails unless the report holds one failed task whose detail has every fragment.
export proc expect_failure(seen: Seen, fragments: List[Str]) -> Result[Unit, Error] {
  xp.same_json("states", states(seen)?, ["failed"])?
  let detail = details(seen)?[0]
  for fragment in fragments { xp.has("detail", detail, fragment)? }
  Ok()
}

## The permission bits a listing entry ("file 755 text:...") records.
export proc mode_of(entry: Str) -> Int {
  var found = 0
  let digits = entry.split(" ", maxsplit: 2)[1]
  for index in range(digits.byte_len()) { found = found * 8 + digits[index..index + 1] as Int }
  found
}

## The content of a listing entry, without the text: prefix.
export proc content_of(entry: Str) -> Str {
  let found = entry.split(" ", maxsplit: 2)[2]
  if found.starts_with("text:") { found[5..found.byte_len()] } else { found }
}

## The lines of the ownership record in a home listing.
export proc owned(home: Map[Str]) -> Result[List[Str], Error] {
  Ok(lines_of(content_of(home.get(".local/state/sync/dl-owned")?)))
}

## The rewrites that turn staged names and temporary paths in a listing or in output into placeholders.
export type Rules = {rules: List[Regex], replacements: List[Str]}

## The rules the archive and recovery tests share.
export proc rules() -> Result[Rules, Error] {
  let patterns = ["(/releases/\\.)(?:(?:ssh|oxish|bctl|ffmpeg)\\.\\w+(?:\\.tmp)?|tmp\\w+)", "(/\\.local/bin/)\\.([\\w-]+)\\.\\w{6,}(?:\\.tmp)?",
                  "(/Applications/\\.)(?:player\\.\\w+|tmp\\w+)", "(/releases/\\.)(?:player\\.\\w+|tmp\\w+)", "(\\.tar\\.xz: )tmp\\w+(: )", "-D \\S+"]
  let replacements = ["$1<stage>", "$1.$2.<stage>", "$1<stage>", "$1<stage>", "$1<archive>$2", "-D <tmp>"]
  Ok(Rules(rules: [regex.compile(each)? for each in patterns], replacements: replacements))
}

## Text with every rule applied in order.
export proc normalize(text: Str, found: Rules) -> Str {
  var shown = text
  for index in range(found.rules.len()) { shown = found.rules[index].replace(shown, with: found.replacements[index]) }
  shown
}

## Each row normalized.
export proc normalized(rows: List[Str], found: Rules) -> List[Str] {
  [normalize(row, found) for row in rows]
}

## A listing row for a file whose content is not recorded.
export proc file_head(mode: Int) -> List[Any] {
  let found: List[Any] = ["file", mode]
  found
}

## The listing row of the writer lease file.
export proc lock_row() -> List[Any] {
  let found: List[Any] = ["lock"]
  found
}

## The listing row of an ownership record the executor reads as lines.
export proc record_rows(mode: Int, lines: List[Str]) -> List[Any] {
  let found: List[Any] = ["record", mode, lines]
  found
}

## The listing row of a verified manifest, as decoded JSON.
export proc record_json(mode: Int, document: Any) -> List[Any] {
  let found: List[Any] = ["record", mode, document]
  found
}

## The listing row of a record file below state/dl, as text.
export proc record_row(text: Str) -> List[Any] {
  let found: List[Any] = ["record", text]
  found
}

proc link_row(target: Str) -> List[Any] {
  let found: List[Any] = ["link", target]
  found
}

proc dir_row(mode: Int) -> List[Any] {
  let found: List[Any] = ["dir", mode]
  found
}

proc file_row(mode: Int, sum: Str) -> List[Any] {
  let found: List[Any] = ["file", mode, sum]
  found
}

## Every entry of the home by normalized name: links with their targets, directories with their modes, ownership records and manifests with their content, and other files by mode and digest.
export proc snapshot(c: xp.Case, found_rules: Rules) -> Result[Map[List[Any]], Error] {
  let root = fp"{c.root}/home"
  var found: Map[List[Any]] = {}
  for entry in fs.walk(root, hidden: true, gitignore: false)? {
    continue when entry.path == root
    let relative = normalize(entry.path.relative_to(root).display(), found_rules)
    let mode = entry.mode.bit_and(0o777)
    if entry.kind == "symlink" {
      found = found.set(relative, link_row(entry.path.readlink()?.display()))
    } else if entry.kind == "dir" {
      found = found.set(relative, dir_row(entry.mode.bit_and(0o7777)))
    } else if entry.name == "dl-owned.lock" {
      found = found.set(relative, lock_row())
    } else if entry.path.parent() == fp"{root}/.local/state/dl" {
      found = found.set(relative, record_row(entry.path.read_text()?))
    } else if entry.name == "dl-owned" {
      found = found.set(relative, record_rows(mode, lines_of(entry.path.read_text()?)))
    } else if entry.name.ends_with(".verified.json") {
      found = found.set(relative, record_json(mode, json.decode(entry.path.read_text()?)?))
    } else {
      found = found.set(relative, file_row(mode, digest(entry.path.read_bytes()?)))
    }
  }
  Ok(found)
}

## Puts the fake xattr and codesign on PATH: they log each call to commands.log, and codesign exits with the status in signing-status when that file exists.
export proc signing_stubs(c: xp.Case) -> Result[Unit, Error] {
  let log = fp"{c.root}/commands.log"
  let status = fp"{c.root}/signing-status"
  script(c, "bin/xattr", f"#!/bin/sh\nprintf 'xattr %s\\n' \"$*\" >> '{log}'\nprintf 'xattr: No such xattr: com.apple.quarantine\\n' >&2\nexit 1\n")?
  script(c, "bin/codesign", f"#!/bin/sh\nprintf 'codesign %s\\n' \"$*\" >> '{log}'\ncksum \"$3\" >> '{log}'\n[ ! -f '{status}' ] || exit \"$(cat '{status}')\"\n")
}
