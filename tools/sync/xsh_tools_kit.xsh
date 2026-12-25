##! Shared fixtures for the XSH sync tool tests: a disposable checkout and home, served offline URLs, archives that match Python's tarfile bytes, and the observations the recordings hold.

use sync_ownership
use xsh_prepared as xp

## One archive member. kind is "file", "dir", "symlink", "hardlink" or "fifo"; link is the target of a link.
export type Member = {name: Str, kind: Str, data: Bytes, mode: Int, link: Str}

## A regular file member.
export pure file(name: Str, data: Bytes, mode: Int = 0o644) -> Member {
  Member(name: name, kind: "file", data: data, mode: mode, link: "")
}

## A directory member.
export pure dir(name: Str, mode: Int = 0o755) -> Member {
  Member(name: name, kind: "dir", data: bytes.from_text(""), mode: mode, link: "")
}

## A symlink member.
export pure symlink(name: Str, target: Str, mode: Int = 0o644) -> Member {
  Member(name: name, kind: "symlink", data: bytes.from_text(""), mode: mode, link: target)
}

## A hard link member.
export pure hardlink(name: Str, target: Str, mode: Int = 0o644) -> Member {
  Member(name: name, kind: "hardlink", data: bytes.from_text(""), mode: mode, link: target)
}

## A FIFO member.
export pure fifo(name: Str, mode: Int = 0o644) -> Member {
  Member(name: name, kind: "fifo", data: bytes.from_text(""), mode: mode, link: "")
}

pure octal_digits(value: Int, width: Int) -> Str {
  var rest = value
  var digits = ""
  while rest > 0 {
    digits = f"{rest % 8}" + digits
    rest = rest / 8
  }
  var padded = digits
  while padded.byte_len() < width { padded = "0" + padded }
  padded
}

proc text_field(text: Str, width: Int) -> List[Int] {
  let found = [byte for byte in bytes.from_text(text)]
  found + [0 for _ in range(width - found.len())]
}

proc number_field(value: Int, width: Int) -> List[Int] {
  text_field(octal_digits(value, width - 1), width)
}

pure type_flag(kind: Str) -> Str {
  match kind {
    "dir" => "5"
    "symlink" => "2"
    "hardlink" => "1"
    "fifo" => "6"
    else => "0"
  }
}

proc header(member: Member) -> Result[Bytes, Error] {
  let named = if member.kind == "dir" and !member.name.ends_with("/") { member.name + "/" } else { member.name }
  if named.byte_len() > 100 or member.link.byte_len() > 100 { fail f"tar member name too long: {named}" }
  let size = if member.kind == "file" { member.data.len() } else { 0 }
  let blank = [32 for _ in range(8)]
  let words = text_field(named, 100) + number_field(member.mode.bit_and(0o7777), 8) + number_field(0, 8) + number_field(0, 8)
    + number_field(size, 12) + number_field(0, 12)
  let rest = text_field(type_flag(member.kind), 1) + text_field(member.link, 100) + text_field("ustar", 6) + text_field("00", 2)
    + [0 for _ in range(80)] + [0 for _ in range(167)]
  var sum = 0
  for byte in words + blank + rest { sum += byte }
  let seal = text_field(octal_digits(sum, 6), 7) + [32]
  Ok(bytes.from_ints(words + seal + rest)?)
}

## The bytes Python's tarfile writes for members: ustar headers, 512-byte blocks and a 10240-byte record at the end.
export proc tar(members: List[Member]) -> Result[Bytes, Error] {
  var chunks: List[Bytes] = []
  var length = 0
  for member in members {
    let head = header(member)?
    chunks = chunks.push(head)
    length += 512
    if member.kind == "file" and member.data.len() > 0 {
      let size = member.data.len()
      let padding = (512 - size % 512) % 512
      chunks = chunks.push(member.data)
      length += size
      if padding > 0 {
        chunks = chunks.push(bytes.zero(padding)?)
        length += padding
      }
    }
  }
  length += 1024
  let remainder = length % 10240
  let closing = 1024 + (if remainder > 0 { 10240 - remainder } else { 0 })
  chunks = chunks.push(bytes.zero(closing)?)
  Ok(bytes.concat(chunks))
}

pure le_bytes(value: Int, width: Int) -> List[Int] {
  var found: List[Int] = []
  var rest = value
  for _ in range(width) {
    found = found.push(rest.bit_and(255))
    rest = rest / 256
  }
  found
}

## A stored zip of file and symlink members, laid out as Python's zipfile writes them apart from the modification times.
export proc zip(members: List[Member]) -> Result[Bytes, Error] {
  var pieces: List[Bytes] = []
  var central: List[Bytes] = []
  var offset = 0
  for member in members {
    let name = bytes.from_text(member.name)
    let body = if member.kind == "symlink" { bytes.from_text(member.link) } else { member.data }
    let attributes = if member.kind == "symlink" { 0o120777 * 65536 } else { 0o600 * 65536 }
    let fields = le_bytes(20, 2) + le_bytes(0, 2) + le_bytes(0, 2) + le_bytes(0, 2) + le_bytes(33, 2) + le_bytes(hash.crc32(body), 4) + le_bytes(body.len(), 4) + le_bytes(body.len(), 4) + le_bytes(name.len(), 2) + le_bytes(0, 2)
    let local = bytes.concat([bytes.from_ints([80, 75, 3, 4] + fields)?, name, body])
    let entry = [80, 75, 1, 2] + le_bytes(789, 2) + fields + le_bytes(0, 2) + le_bytes(0, 2) + le_bytes(0, 2) + le_bytes(attributes, 4) + le_bytes(offset, 4)
    central = central.push(bytes.concat([bytes.from_ints(entry)?, name]))
    pieces = pieces.push(local)
    offset += local.len()
  }
  let directory = bytes.concat(central)
  let ending = [80, 75, 5, 6] + le_bytes(0, 2) + le_bytes(0, 2) + le_bytes(members.len(), 2) + le_bytes(members.len(), 2) + le_bytes(directory.len(), 4) + le_bytes(offset, 4) + le_bytes(0, 2)
  Ok(bytes.concat(pieces + [directory, bytes.from_ints(ending)?]))
}

## One altered copy of a recorded value and where it was altered.
export type Corruption = {where: Str, value: Any}

proc dropped(found: Map[Any], key: Str) -> Result[Map[Any], Error] {
  var kept: Map[Any] = {}
  for name in found.keys() { if name != key { kept = kept.set(name, found.get(name)?) } }
  Ok(kept)
}

## Each copy of value with one leaf changed or one key dropped, named by where the change is.
export proc corruptions(value: Any, where: Str = "") -> Result[List[Corruption], Error] {
  var found: List[Corruption] = []
  match value.require(Map[Any]) {
    Ok(members) => {
      for key in members.keys() {
        found = found.push(Corruption(where: f"{where}/{key} dropped", value: dropped(members, key)?))
        for inner in corruptions(members.get(key)?, f"{where}/{key}")? { found = found.push(Corruption(where: inner.where, value: members.set(key, inner.value))) }
      }
      return Ok(found)
    }
    Err(_) => {}
  }
  match value.require(List[Any]) {
    Ok(items) => {
      found = found.push(Corruption(where: f"{where}[+]", value: items.push("extra")))
      var index = 0
      for item in items {
        for inner in corruptions(item, f"{where}[{index}]")? {
          var changed: List[Any] = []
          var at = 0
          for other in items {
            changed = changed.push(if at == index { inner.value } else { other })
            at += 1
          }
          found = found.push(Corruption(where: inner.where, value: changed))
        }
        index += 1
      }
      return Ok(found)
    }
    Err(_) => {}
  }
  match value.require(Str) {
    Ok(text) => return Ok([Corruption(where: where, value: text + "x")])
    Err(_) => {}
  }
  match value.require(Int) {
    Ok(number) => return Ok([Corruption(where: where, value: number + 1)])
    Err(_) => {}
  }
  match value.require(Bool) {
    Ok(flag) => return Ok([Corruption(where: where, value: !flag)])
    Err(_) => {}
  }
  Ok(found)
}


## data compressed as format ("xz" or "gz"), or unchanged for "tar", through files in scratch.
export proc compressed(data: Bytes, format: Str, scratch: Path) -> Result[Bytes, Error] {
  return Ok(data) when format == "tar"
  scratch.mkdir(parents: true)?
  let source = fp"{scratch}/plain.tar"
  let packed = fp"{scratch}/plain.tar.{format}"
  source.remove()?
  packed.remove()?
  source.write(data)?
  if format == "xz" { archive.compress(source, packed, .Xz)? } else { archive.compress(source, packed, .Gzip, 9)? }
  Ok(packed.read_bytes()?)
}

## The platform triple Python's fixture used for locked tools: aarch64 or x86_64 on Darwin or musl Linux.
export proc triple() -> Result[Str, Error] {
  let host = system.uname()?
  let machine = if host.machine == "arm64" { "aarch64" } else { host.machine }
  Ok(if host.sysname == "Darwin" { f"{machine}-apple-darwin" } else { f"{machine}-unknown-linux-musl" })
}

## Whether this host is Linux.
export proc on_linux() -> Result[Bool, Error] {
  Ok(system.uname()?.sysname == "Linux")
}

## Writes text at location with exactly mode, creating its parents.
export proc put(location: Path, text: Str, mode: Int = 0o644) -> Result[Unit, Error] {
  location.parent().mkdir(parents: true)?
  location.write(text, mode)?
  Ok()
}

## Gives the file at location exactly mode, keeping its content.
export proc set_mode(location: Path, mode: Int) -> Result[Unit, Error] {
  put_bytes(location, location.read_bytes()?, mode)
}

## Writes bytes at location with exactly mode, creating its parents.
export proc put_bytes(location: Path, data: Bytes, mode: Int = 0o644) -> Result[Unit, Error] {
  location.parent().mkdir(parents: true)?
  location.write(data, mode)?
  Ok()
}

## An executable script below the test root.
export proc script(c: xp.Case, relative: Str, text: Str) -> Result[Unit, Error] {
  put(fp"{c.root}/{relative}", text, 0o755)
}

## The lines of text as Python's splitlines gives them for output ending in newlines.
export pure lines_of(text: Str) -> List[Str] {
  return [] when text == ""
  let pieces = text.split("\n")
  if pieces[pieces.len() - 1] == "" { pieces[0..pieces.len() - 1] } else { pieces }
}

## The digest of text's UTF-8 bytes in hex.
export pure sha_text(text: Str) -> Str {
  hash.sha256(bytes.from_text(text)).hex()
}

## An integer as Python's oct() writes it: "0o" and its octal digits.
export pure octal_text(value: Int) -> Str {
  var rest = value
  var digits = ""
  while rest > 0 {
    digits = f"{rest % 8}" + digits
    rest = rest / 8
  }
  "0o" + digits
}

## The octal digits of text as an integer.
export proc parse_octal(text: Str) -> Result[Int, Error] {
  var value = 0
  for each in text {
    value = value * 8 + each.parse_int()?
  }
  Ok(value)
}


const BUNDLES: Map[List[Str]] = {
  fd: ["fd"],
  gluon: ["gluon-build", "meson", "ninja"],
  git: ["bin/git", "bin/git-shell", "bin/git-upload-archive", "bin/git-upload-pack", "bin/git-receive-pack"],
  cpython: ["bin/python3.15"],
}
const REPOSITORIES: Map[Str] = {fd: "laputa-systems/fd", gluon: "laputa-systems/gluon", git: "laputa-systems/git-build", cpython: "laputa-systems/python-build"}
const VERSIONS: Map[Str] = {fd: "", gluon: "", git: "2.50.0", cpython: "3.15.1"}
const EXIT_SCRIPT = r"""#!/bin/sh
exit 0
"""

## The digest of a locked tool name the fixture pins its cached payload under.
export pure digest_name(tool: Str) -> Str {
  sha_text(tool)
}

## The disposable home's tool cache: every locked bundle's payload, cached.
export proc seed(c: xp.Case) -> Result[Unit, Error] {
  let cache = fp"{c.root}/home/.local/share/buildlib/cache"
  for pair in BUNDLES {
    let payload = fp"{cache}/{pair.key}/{digest_name(pair.key)}"
    for member in pair.value { put(fp"{payload}/{member}", EXIT_SCRIPT, 0o755)? }
  }
  fp"{cache}/cpython/{digest_name("cpython")}/bin/python3".symlink(to: Path("python3.15"))?
  Ok()
}

## Replaces the home with an empty one holding only the seeded cache.
export proc reset_home(c: xp.Case) -> Result[Unit, Error] {
  fp"{c.root}/home".remove()?
  fp"{c.root}/home".mkdir()?
  seed(c)
}

type EnvState = {set: Map[Str], drop: List[Str]}

proc env_state(c: xp.Case) -> Result[EnvState, Error] {
  json.read(fp"{c.root}/env-state.json")?.require(EnvState)
}

## Sets a variable in the environment every later sync run receives.
export proc set_env(c: xp.Case, name: Str, value: Str) -> Result[Unit, Error] {
  let found = env_state(c)?
  json.write(fp"{c.root}/env-state.json", EnvState(set: found.set.set(name, value), drop: [each for each in found.drop if each != name]))?
  Ok()
}

## Removes a variable from the environment every later sync run receives.
export proc drop_env(c: xp.Case, name: Str) -> Result[Unit, Error] {
  let found = env_state(c)?
  json.write(fp"{c.root}/env-state.json", EnvState(set: found.set.remove(name), drop: found.drop.push(name)))?
  Ok()
}

## Restricts this process's prepared-program cache to its owner, as the runtime requires before it stores programs there.
export proc private_cache() -> Result[Unit, Error] {
  sync_ownership.make_private(Path(xp.prepared_cache()?))
}

## The variables a sync run receives: the hermetic environment and the test's changes, verified to stay inside the test root.
export proc env_of(c: xp.Case) -> Result[Map[Str], Error] {
  private_cache()?
  let known = xp.runtime()?
  let found = env_state(c)?
  var variables: Map[Str] = {
    DL_PROFILE: "server",
    TARGET: fp"{c.root}/home".display(),
    USR_BUILDLIB_LOCK: fp"{c.root}/tools.lock.json".display(),
    SYNC_JOBS: "4",
    SYNC_FD_XSH: known.exe,
    SYNC_FD_XSH_ENTRY: f"{known.library}/install.xsh",
  }
  for pair in found.set { variables = variables.set(pair.key, pair.value) }
  xp.environment(c.root, variables, drop: found.drop, search: [fp"{c.root}/bin"])
}

## A disposable checkout with the real sync sources, a seeded tool cache and a locked tool list, offline: what Python's integration fixtures set up.
export proc setup(c: xp.Case) -> Result[Unit, Error] {
  let root = c.root
  for relative in ["tools/sync", "dotfiles/base", "dotfiles/linux", "bin", "home", "host-root", "bootstrap", "served"] { fp"{root}/{relative}".mkdir(parents: true)? }
  let repository = xp.repository()?
  let source = xp.source()?
  let switches = fp"{repository}/harnesses.json".read_text()?
  fp"{root}/harnesses.json".write(switches.replace(": false", with: ": true"))?
  fp"{repository}/sync".copy(to: fp"{root}/sync")?
  put(fp"{root}/bootstrap/buildlib-run", "#!/bin/sh\necho python-attempted >&2\nexit 99\n", 0o755)?
  for name in ["usr-hook.pin.json", "omp.pin.json", "omp-release-key.pem", "omp-config.yml", "omp-launch.sh"] {
    if xp.has_file(fp"{source}/{name}") { fp"{source}/{name}".copy(to: fp"{root}/tools/sync/{name}")? }
  }
  for item in fs.children(source)? {
    if item.kind == "file" and item.name.ends_with(".xsh") { item.path.copy(to: fp"{root}/tools/sync/{item.name}")? }
  }
  let target = triple()?
  var entries: Map[Any] = {}
  for pair in BUNDLES {
    let version = VERSIONS.get(pair.key)?
    let name = if version != "" { f"{pair.key}-{version}-{target}.tar.xz" } else { f"{pair.key}-{target}.tar.xz" }
    let assets: Map[Any] = {}
    entries = entries.set(pair.key, {
      repository: REPOSITORIES.get(pair.key)?,
      tag: "release-test",
      product: pair.key,
      version: version,
      assets: assets.set(target, {name: name, size: 1, sha256: digest_name(pair.key)}),
    })
  }
  json.write(fp"{root}/tools.lock.json", {schema: 1, tools: entries})?
  json.write(fp"{root}/env-state.json", EnvState(set: {}, drop: []))?
  json.write(fp"{root}/offline-urls.json", {})?
  for name in ["launchctl", "codesign", "xattr"] { script(c, f"bin/{name}", EXIT_SCRIPT)? }
  seed(c)
}

## The directory-mode bit a new home directory gets on this filesystem: the set-group-ID bit under a set-group-ID parent, as on an adduser home.
export proc made(c: xp.Case, mode: Int) -> Result[Int, Error] {
  Ok(mode.bit_or(fs.stat(fp"{c.root}/home")?.mode.bit_and(0o2000)))
}

## Gives every home this test creates the set-group-ID bit, as Alpine's adduser home passes it down.
export proc setgid_home(c: xp.Case) -> Result[Unit, Error] {
  sync_ownership.set_directory_mode(c.root, 0o2755)?
  reset_home(c)?
  xp.expect(made(c, 0)? != 0, "this filesystem does not pass a set-group-ID bit to new directories")
}

## One sync run through the public launcher, which must exit status and never reach for Python.
export proc sync_with(c: xp.Case, args: List[Str], status: Int = 0) -> Result[xp.Run, Error] {
  let ran = xp.exec(["/bin/sh", fp"{c.root}/sync".display()] + args, env_of(c)?, c.root, limit: 120s)?
  xp.expect(ran.code == status, f"sync {args.join(separator: " ")} exited {ran.code}, expected {status}: {ran.out}{ran.err}")?
  xp.lacks("a Python run", ran.err, "python-attempted")?
  Ok(ran)
}

## A served-URL map as sync reads it: an entry holds a file path or an HTTP status and any headers.
export proc urls_of(c: xp.Case) -> Result[Map[Any], Error] {
  Ok(json.read(fp"{c.root}/offline-urls.json")?.require(Map[Any])?)
}

## Serves exactly urls.
export proc serve(c: xp.Case, urls: Map[Any]) -> Result[Unit, Error] {
  json.write(fp"{c.root}/offline-urls.json", urls)?
  Ok()
}

## Serves the Atom feed of a repository's releases; each tag has the updated time next to it.
export proc feed(c: xp.Case, repository: Str, tags: List[List[Str]]) -> Result[Unit, Error> {
  var entries = ""
  for item in tags {
    entries += "<entry><updated>" + item[1] + "</updated><link rel=\"alternate\" href=\"https://github.com/" + repository + "/releases/tag/" + item[0] + "\"/></entry>"
  }
  let location = fp"{c.root}/feed-{repository.replace("/", with: "-")}.xml"
  location.write("<?xml version=\"1.0\"?><feed>" + entries + "</feed>")?
  offer(c, one(f"https://github.com/{repository}/releases.atom", {path: location.display()}))?
  Ok()
}

## Serves urls beside the ones already served.
export proc offer(c: xp.Case, urls: Map[Any]) -> Result[Unit, Error] {
  var found = urls_of(c)?
  for pair in urls { found = found.set(pair.key, pair.value) }
  serve(c, found)
}

## Stops serving url.
export proc unserve(c: xp.Case, url: Str) -> Result[Unit, Error] {
  serve(c, urls_of(c)?.remove(url))
}

## A map of one entry, for serving a single URL.
export pure one(key: Str, value: Any) -> Map[Any] {
  let empty: Map[Any] = {}
  empty.set(key, value)
}

## An entry that answers url from the file at location.
export pure from_file(location: Path) -> Map[Any] {
  {path: location.display()}
}

## An entry that answers url with an HTTP status.
export pure from_status(code: Int) -> Map[Any] {
  {status: code}
}

## Writes data as a served file below the test root and returns where.
export proc release_file(c: xp.Case, name: Str, data: Bytes) -> Result[Path, Error] {
  let location = fp"{c.root}/release/{name}"
  location.parent().mkdir(parents: true)?
  location.write(data)?
  Ok(location)
}

const FAKE_NPM = r"""#!/bin/sh
printf 'npm %s | %s\n' "$*" "${PATH%%:*}" >> "$FAKE_LOG"
fixtures="$NPM_FIXTURES"
case "$1" in
--version) echo @VERSION@ ;;
view)
  file="$fixtures/view/$(printf '%s' "$2" | tr '/@' '__')"
  [ -f "$file" ] || exit 1
  cat "$file"
  ;;
install)
  [ ! -f "$fixtures/fail-install" ] || exit 1
  while [ "$1" != "--prefix" ]; do shift; done
  prefix="$2"
  shift 2
  [ ! -f "$fixtures/appear" ] || mkdir -p "$(cat "$fixtures/appear")"
  for spec in "$@"; do
    name="${spec%@*}"
    dir="$prefix/lib/node_modules/$name"
    mkdir -p "$dir/bin" "$prefix/bin"
    printf '#!/bin/sh\necho %s\n' "$spec" > "$dir/bin/run"
    chmod 755 "$dir/bin/run"
    case "$name" in
      cf) bin=cf ;;
      @deepseek-ai/dsh) bin=dsh ;;
      @deepseek-harness-tui/dsh-tui) bin=dsh-tui; [ ! -f "$fixtures/cordis.patch.yml" ] || cp "$fixtures/cordis.patch.yml" "$dir/cordis.patch.yml" ;;
    esac
    [ -f "$fixtures/no-bin" ] || [ -f "$fixtures/no-bin-$bin" ] || ln -sf "../lib/node_modules/$name/bin/run" "$prefix/bin/$bin"
  done
  ;;
uninstall)
  [ ! -f "$fixtures/fail-uninstall" ] || exit 1
  while [ "$1" != "--prefix" ]; do shift; done
  rm -rf "$2/lib/node_modules/$3"
  ;;
esac
"""
const FAKE_NODE = r"""#!/bin/sh
printf 'node %s | %s\n' "$*" "${PATH%%:*}" >> "$FAKE_LOG"
case "$1" in -p) echo @VERSION@ ;; *) echo v@VERSION@ ;; esac
"""
const NODE_DIGESTS: Map[Str] = {
  "darwin-arm64": "ed2461748e9a1e17ade92ec7b2a55c23ec72f09b6ff7eeb00202bd788484a15c",
  "linux-arm64-musl": "670be6eca85943fb8960e036126976e0ffff655ccfed705b388ac221710c3d13",
  "linux-x64-musl": "ef5f1552b595f6d76856934f92512460cfdd62035384e4677c79f7689ae3c141",
}
## The mirror every Node.js release is served from.
export const MIRROR = "https://mirror.17166969.xyz/current"
## The PATH entry Node.js commands see once the managed release is selected.
export const NODE_PATH = "<root>/home/.local/share/nodejs/current/bin"

## The fake node script printing version.
export pure fake_node(version: Str) -> Str {
  FAKE_NODE.replace("@VERSION@", with: version)
}

## The fake npm script reporting version.
export pure fake_npm(version: Str) -> Str {
  FAKE_NPM.replace("@VERSION@", with: version)
}

## The Node.js mirror build this host installs: darwin-arm64, linux-arm64-musl or linux-x64-musl.
export proc node_target() -> Result[Str, Error] {
  let host = system.uname()?
  let key = f"{host.sysname} {host.machine}"
  return Ok("darwin-arm64") when key == "Darwin arm64"
  return Ok("linux-arm64-musl") when key == "Linux aarch64" or key == "Linux arm64"
  return Ok("linux-x64-musl") when key == "Linux x86_64"
  xp.fail("no Node.js mirror build for this host")?
  Ok("")
}

## The Node.js version the mirror serves this host.
export proc node_version() -> Result[Str, Error] {
  Ok(if node_target()? == "linux-arm64-musl" { "26.13.1" } else { "26.14.0" })
}

## The mirror archive name for this host.
export proc mirror_asset() -> Result[Str, Error] {
  Ok(f"node-v{node_version()?}-{node_target()?}.tar.xz")
}

## The sources whose pinned Node.js digest a test replaces with its archive's.
export proc pin_sources(c: xp.Case) -> Result[List[Str], Error] {
  Ok(json.read(fp"{c.root}/pin-sources.json")?.require(List[Str])?)
}

## What node tests need beyond the integration fixture: fake npm and node, an npm fixtures directory, a command log and verbose output.
export proc node_setup(c: xp.Case) -> Result[Unit, Error] {
  setup(c)?
  let _ = node_target()?
  fp"{c.root}/npm-fixtures/view".mkdir(parents: true)?
  script(c, "bin/npm", fake_npm("9.9.9"))?
  script(c, "bin/node", fake_node("26.14.0"))?
  script(c, "bin/getconf", "#!/bin/sh\nexit 1\n")?
  set_env(c, "PYTHONDONTWRITEBYTECODE", "1")?
  set_env(c, "FAKE_LOG", fp"{c.root}/fake.log".display())?
  set_env(c, "NPM_FIXTURES", fp"{c.root}/npm-fixtures".display())?
  set_env(c, "SYNC_JOBS", "1")?
  set_env(c, "SYNC_VERBOSE", "1")?
  json.write(fp"{c.root}/pin-sources.json", ["sync_node.xsh"])?
  fp"{c.root}/fake.log".write("")?
  Ok()
}

## Text as the recordings hold it: the test root as <root>, the offline status text as a real one, and the random suffix of a staging name as <stage>.
export proc normalize(c: xp.Case, text: Str) -> Result[Str, Error] {
  let plain = text.replace(c.root.display(), with: "<root>").replace(": fixture status", with: ": Not Found").replace("(fixture status)", with: "(Not Found)")
  let staged = regex.compile(r"\b(nodejs|pnpm|agent-browser|cf|dsh)\.[0-9a-z_]{8}\b")?.replace(plain, with: r"${1}.<stage>")
  Ok(regex.compile(r"\.(download|stage|receipt)-[0-9a-z_]{6,}")?.replace(staged, with: r".${1}-<stage>"))
}

## Every normalized line of a list of lines.
export proc normalized(c: xp.Case, rows: List[Str]) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for row in rows { found = found.push(normalize(c, row)?) }
  Ok(found)
}

## The bytes of a file, or null when it cannot be read.
export proc readable(location: Path) -> Result[Bytes?, Error] {
  match location.read_bytes() {
    Ok(data) => {
      let found: Bytes? = data
      Ok(found)
    }
    Err(_) => {
      let none: Bytes? = null
      Ok(none)
    }
  }
}

const CACHE_SKIP = ".local/share/buildlib/cache"
const OWNED = ".local/state/sync/dl-owned"

## The home as the recordings hold it: each entry as [kind, mode, digest], [kind, target] or [kind, mode], with the test root as <root>.
export proc home_tree(c: xp.Case, reader: xp.Reader = readable, skip: List[Str] = [CACHE_SKIP, OWNED, f"{OWNED}.lock", f"{OWNED}.verified.json"]) -> Result[Map[List[Any]], Error] {
  let listing = xp.tree(fp"{c.root}/home", c.root, skip, reader)?
  var found: Map[List[Any]] = {}
  for pair in listing {
    let name = normalize(c, pair.key)?
    let cut = pair.value.find(" ") ?? pair.value.byte_len()
    let kind = pair.value[0..cut]
    let value = if cut < pair.value.byte_len() { pair.value[cut + 1..pair.value.byte_len()] } else { "" }
    if kind == "link" {
      let target = normalize(c, value.replace(xp.ROOT_TOKEN, with: c.root.display()))?
      let entry: List[Any] = [kind, target]
      found = found.set(name, entry)
    } else if kind == "file" {
      let gap = value.find(" ") ?? value.byte_len()
      let mode = parse_octal(value[0..gap])?
      let content = if gap < value.byte_len() { value[gap + 1..value.byte_len()] } else { "" }
      let digest: Str? = if content.starts_with("text:") {
        sha_text(content[5..content.byte_len()].replace(xp.ROOT_TOKEN, with: "<root>"))
      } else if content == "unreadable" {
        null
      } else {
        content[7..content.byte_len()]
      }
      found = found.set(name, [kind, mode, digest])
    } else {
      let mode = parse_octal(value)?
      found = found.set(name, [kind, mode])
    }
  }
  Ok(found)
}

## The ownership record's sorted normalized lines, and the manifest with each fingerprint judged "current" or "stale"; null for what is absent.
export proc home_ownership(c: xp.Case) -> Result[List[Any], Error] {
  let owned = fp"{c.root}/home/{OWNED}"
  let manifest = fp"{c.root}/home/{OWNED}.verified.json"
  var recorded: List[Str]? = null
  if xp.has_file(owned) {
    var sorted_lines: List[Str] = []
    for row in owned.read_text()?.lines() { sorted_lines = sorted_lines.push(normalize(c, row)?) }
    recorded = sorted_lines |> sort() |> collect()
  }
  var judged: Any = null
  if xp.has_file(manifest) { judged = json.decode(normalize(c, xp.verdicts(manifest.read_text()?)?)?)? }
  Ok([recorded, judged])
}

## What one sync tools run observed: its report, output, command log, files and ownership, all as the recordings hold them.
export type Obs = {report: List[Any], stdout: List[Str], stderr: List[Str], log: List[Str], tree: Map[List[Any]], ownership: List[Any]}

## Runs sync COMMAND ARGS --json and observes it.
export proc step(c: xp.Case, args: List[Str], status: Int = 0, command: Str = "tools", reader: xp.Reader = readable) -> Result[Obs, Error] {
  fp"{c.root}/fake.log".write("")?
  let ran = sync_with(c, [command] + args + ["--json"], status)?
  let rows = lines_of(ran.out)
  xp.expect(rows.len() > 0, "sync printed no report")?
  let report = json.decode(normalize(c, rows[rows.len() - 1])?)?.require(Map[Any])?.get("tasks")?.require(List[Any])?
  Ok(Obs(report: report, stdout: normalized(c, rows[0..rows.len() - 1])?, stderr: normalized(c, lines_of(ran.err))?,
         log: normalized(c, fp"{c.root}/fake.log".read_text()?.lines())?, tree: home_tree(c, reader)?, ownership: home_ownership(c)?))
}

## One step of a journey: a sync run (act is empty) or a named change to the home that the module's doer performs.
export type Step = {act: Str, arg: Any, args: List[Str], status: Int, command: Str}

## A step that runs sync COMMAND ARGS --json and checks its exit status.
export proc go(args: List[Str], status: Int = 0, command: Str = "tools") -> Step {
  Step(act: "", arg: null, args: args, status: status, command: command)
}

## A step that makes the named change.
export proc act(name: Str, arg: Any = null) -> Step {
  Step(act: name, arg: arg, args: [], status: 0, command: "tools")
}

## What a module does for a named change between runs.
export type Act = proc(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error]

## Makes each prepared change.
export proc prepared(c: xp.Case, doer: Act, changes: List[Step]) -> Result[Unit, Error] {
  for change in changes { doer(c, change.act, change.arg)? }
  Ok()
}

## Runs steps on a fresh home after the prepared changes, checks each run against the next recorded observation, and returns the observations. The observed lists named in unordered are sorted.
export proc journey(c: xp.Case, doer: Act, steps: List[Step], changes: List[Step] = [], unordered: List[Str] = [], reader: xp.Reader = readable) -> Result[List[Obs], Error] {
  reset_home(c)?
  fp"{c.root}/home/.local/bin".mkdir(parents: true)?
  prepared(c, doer, changes)?
  var found: List[Obs] = []
  for each in steps {
    if each.act != "" {
      doer(c, each.act, each.arg)?
    } else {
      var seen = step(c, each.args, each.status, each.command, reader)?
      if "stdout" in unordered { seen = {...seen, stdout: seen.stdout |> sort() |> collect()} }
      if "stderr" in unordered { seen = {...seen, stderr: seen.stderr |> sort() |> collect()} }
      if "log" in unordered { seen = {...seen, log: seen.log |> sort() |> collect()} }
      xp.check(c.fixture, seen)?
      found = found.push(seen)
    }
  }
  Ok(found)
}

## The names of tree entries that carry a staging suffix.
export proc staged(found: Obs) -> Result[List[Str], Error] {
  let suffix = regex.compile(r"\.[0-9a-z_]{8}\b")?
  Ok([name for name in found.tree.keys() if suffix.matches(name)])
}

## One refused run: its report, progress, warnings, files and ownership match the recording, it mentions detail and leaves no staged file behind.
export proc refusal(c: xp.Case, doer: Act, args: List[Str], changes: List[Step], detail: Str, status: Int = 1, reader: xp.Reader = readable) -> Result[Obs, Error] {
  let outcome = journey(c, doer, [go(args, status)], changes, reader: reader)?[0]
  xp.has("refusal", json.encode(outcome.report)? + "\n" + outcome.stderr.join(separator: "\n"), detail)?
  xp.same_json("staged files", staged(outcome)?, [])?
  Ok(outcome)
}

## The state of every task of a report.
export proc states(report: List[Any]) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for task in report { found = found.push(task.require(Map[Any])?.get("state")?.require(Str)?) }
  Ok(found)
}

## The text of one field of every task of a report.
export proc fields(report: List[Any], name: Str) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for task in report { found = found.push(task.require(Map[Any])?.get(name)?.require(Str)?) }
  Ok(found)
}

## The ownership record's lines, or none.
export proc owned_lines(found: Obs) -> Result[List[Str], Error] {
  Ok(found.ownership[0].require(List[Str]?)? ?? [])
}

## The entry at name in the observed tree.
export proc entry(found: Obs, name: Str) -> Result[List[Any], Error] {
  Ok(found.tree.get(name)?)
}

## Fails unless the observed tree holds no entry at name.
export proc absent(found: Obs, name: Str) -> Result[Unit, Error] {
  xp.expect(name not in found.tree, f"unexpected tree entry {name}")
}

## The node scripts (bin/node, bin/npm and bin/npx) of a release at version with npm, as members and as files.
export proc node_scripts(version: Str, npm: Str) -> List[Member] {
  [file("bin/node", bytes.from_text(fake_node(version)), 0o755), file("bin/npm", bytes.from_text(fake_npm(npm)), 0o755),
   file("bin/npx", bytes.from_text("#!/bin/sh\nexit 0\n"), 0o755)]
}

## What a test changes about the Node.js archive it serves.
export type NodeArchive = {version: Str = "", npm: Str = "11.1.0", drop: List[Str] = [], raw: Bytes? = null, replace: Map[Bytes] = {}}

## Makes the executor accept the archive as the pinned Node.js release.
export proc pin_node(c: xp.Case, packed: Path) -> Result[Unit, Error] {
  let digest = hash.sha256(packed)?.hex()
  let known = NODE_DIGESTS.get(node_target()?)?
  for name in pin_sources(c)? {
    let text = fp"{xp.source()?}/{name}".read_text()?
    let replaced = text.replace(known, with: digest)
    xp.expect(replaced != text, f"{name} holds no pinned Node.js digest")?
    fp"{c.root}/tools/sync/{name}".write(replaced)?
  }
  Ok()
}

## Serves a Node.js archive from the mirror and pins its digest.
export proc node_archive(c: xp.Case, options: NodeArchive = NodeArchive()) -> Result[Path, Error] {
  let version = if options.version == "" { node_version()? } else { options.version }
  var members: List[Member] = [dir("bin"), dir("share", 0o775), dir("share/doc")]
  for script_member in node_scripts(version, options.npm) {
    let body = options.replace.get(script_member.name) ?? script_member.data
    members = members.push(file(script_member.name, body, 0o755))
  }
  members = members.push(file("share/doc/README", bytes.from_text("readme\n")))
  let kept = [member for member in members if member.name not in options.drop]
  let body = options.raw ?? compressed(tar(kept)?, "xz", fp"{c.scratch}/pack")?
  let asset = mirror_asset()?
  let packed = release_file(c, asset, body)?
  pin_node(c, packed)?
  offer(c, one(f"{MIRROR}/{asset}", from_file(packed)))?
  Ok(packed)
}

## A managed Node.js release directory as an earlier sync left it: its scripts, the current link (absolute, a relative target, or none) and the launchers.
export type NodeHome = {link: Str? = "absolute", launchers: Bool = true, npm: Str = "10.0.0", version: Str = "26.13.0"}

## Makes a managed Node.js release directory and returns it.
export proc node_home(c: xp.Case, release: Str, options: NodeHome = NodeHome()) -> Result[Path, Error] {
  let home = fp"{c.root}/home"
  let directory = fp"{home}/.local/share/nodejs/{release}"
  for member in node_scripts(options.version, options.npm) {
    put_bytes(fp"{directory}/{member.name}", member.data, 0o755)?
  }
  if let target = options.link {
    let selected = if target == "absolute" { directory.display() } else { target }
    fp"{directory.parent()}/current".symlink(to: Path(selected))?
  }
  if options.launchers {
    for name in ["node", "npm", "npx"] {
      fp"{home}/.local/bin/{name}".parent().mkdir(parents: true)?
      fp"{home}/.local/bin/{name}".symlink(to: fp"{directory.parent()}/current/bin/{name}")?
    }
  }
  Ok(directory)
}

## The release directory name Node.js installs under: "new" for the served one, otherwise the older one tests leave behind.
export proc release_name(which: Str) -> Result[Str, Error] {
  Ok(if which == "new" { f"{node_version()?}-npm11.1.0-{node_target()?}" } else { f"26.13.0-npm10.0.0-{node_target()?}" })
}

## The managed Node.js the npm tools need: already selected, so the nodejs task only verifies it.
export proc current_node(c: xp.Case) -> Result[Unit, Error] {
  let _ = node_home(c, release_name("new")?, NodeHome(npm: "11.1.0", version: node_version()?))?
  Ok()
}

## Sets an npm view answer: the version npm view reports for spec, or none.
export proc view(c: xp.Case, spec: Str, version: Str?) -> Result[Unit, Error] {
  let name = spec.replace("/", with: "_").replace("@", with: "_")
  let location = fp"{c.root}/npm-fixtures/view/{name}"
  if let found = version { location.write(found + "\n")? } else { location.remove()? }
  Ok()
}

## Raises a flag the fake npm reads.
export proc flag(c: xp.Case, name: Str, text: Str = "") -> Result[Unit, Error] {
  fp"{c.root}/npm-fixtures/{name}".write(text)
}

## Lowers a flag the fake npm reads.
export proc unflag(c: xp.Case, name: Str) -> Result[Unit, Error] {
  fp"{c.root}/npm-fixtures/{name}".remove()
}

## A path below the test's home.
export proc home_at(c: xp.Case, relative: Str) -> Path {
  fp"{c.root}/home/{relative}"
}

## A path below the test root.
export proc root_at(c: xp.Case, relative: Str) -> Path {
  fp"{c.root}/{relative}"
}

## The text of a JSON-shaped value that must be a string.
export proc str_of(value: Any) -> Result[Str, Error] {
  Ok(value.require(Str)?)
}

## The list of strings a JSON-shaped value holds.
export proc strs_of(value: Any) -> Result[List[Str], Error] {
  Ok(value.require(List[Str])?)
}

## A name's change recorded in argument position: the arguments of an act as a list of text.
export proc args_of(value: Any) -> Result[List[Str], Error] {
  Ok(value.require(List[Str])?)
}

## The observed form of a directory entry.
export proc dir_of(mode: Int) -> List[Any] {
  let found: List[Any] = ["dir", mode]
  found
}

## The observed form of a symlink entry.
export proc link_of(target: Str) -> List[Any] {
  let found: List[Any] = ["link", target]
  found
}

## The observed form of a regular file entry.
export proc file_of(mode: Int, digest: Str?) -> List[Any] {
  let found: List[Any] = ["file", mode, digest]
  found
}
