##! A directory of downloaded files named by their SHA-256, and the lists that say which file stands for which path on Alpine's mirror.

## Why a list or a stored file cannot be used. Cut is a download that ended after its first bytes had been passed on.
export error StoreError = Invalid(message: Str) | Missing(message: Str) | Cut(message: Str)

## Takes the bytes of a download that start at offset AT, as they arrive.
export type Take = proc(data: Bytes, at: Int) -> Result[Unit, Error]

const ATTEMPTS = 5
const CHUNK = 1048576

## Whether PATH is a plain path below the mirror's address: no empty, hidden or parent component, and no character with a meaning in a URL or a list.
export pure valid_path(path: Str) -> Bool {
  rx"^[A-Za-z0-9][A-Za-z0-9._+~-]*(/[A-Za-z0-9][A-Za-z0-9._+~-]*)*$".matches(path)
}

## Read a list: one "PATH SHA256" on each line.
export pure parse(text: Str) -> Result[Map[Str], Error] {
  var entries: Map[Str] = {}
  for line in text.lines() {
    let fields = line.split(" ")
    if fields.len() != 2 or !valid_path(fields[0]) or !rx"^[0-9a-f]{64}$".matches(fields[1]) {
      return Err(StoreError.Invalid(f"not a path and a SHA-256: {line}"))
    }
    if fields[0] in entries { return Err(StoreError.Invalid(f"listed twice: {fields[0]}")) }
    entries[fields[0]] = fields[1]
  }
  Ok(entries)
}

pure ordered(entries: Map[Str]) -> List[Str] {
  entries.keys() |> sort
}

## Write a list in the order of its paths.
export pure render(entries: Map[Str]) -> Str {
  let lines = [f"{path} {entries.get(path) ?? ""}\n" for path in ordered(entries)]
  lines.join("")
}

## What changed between two lists, as lines that start with "-" or "+".
export pure difference(old: Map[Str], new: Map[Str]) -> List[Str] {
  let gone = [f"- {path}" for path in ordered(old) if path not in new]
  let added = [f"+ {path}" for path in ordered(new) if path not in old]
  let changed = [f"+ {path} (new content)" for path in ordered(new) if path in old and (old.get(path) ?? "") != (new.get(path) ?? "")]
  gone + added + changed
}

## The stored file with this digest, checked against it.
export proc checked(store: Path, sha256: Str) -> Result[Path, Error] {
  let found = fp"{store}/{sha256}"
  if !found.exists()? { return Err(StoreError.Missing(f"{store} does not hold {sha256}")) }
  if hash.digest_file(found, "sha256")?.hex() != sha256 { return Err(StoreError.Invalid(f"{found} does not match its name")) }
  Ok(found)
}

proc keep_only(data: Bytes, at: Int) -> Result[Unit, Error] {
  Ok()
}

# Pass on what FD, which stands at offset AT, still holds, and return the offset after it.
proc pass_on(fd: Int, at: Int, take: Take) -> Result[Int, Error] {
  var end = at
  loop {
    let data = unix.read_fd(fd, CHUNK)?
    if data.len() == 0 { return Ok(end) }
    take(data, end)?
    end += data.len()
  }
}

type Attempt = {whole: Bool, said: Str, end: Int}

# Add the rest of ADDRESS to PART while passing it on. WHOLE says that nothing is missing, SAID is what curl wrote about it, and END is the offset reached.
proc attempt(address: Str, part: Path, fd: Int, at: Int, take: Take) -> Result[Attempt, Error] {
  let said = fp"{part}.err"
  defer { let _ = said.remove() }
  let child = spawn run curl -sS --fail --location --connect-timeout 10 --speed-limit 1000 --speed-time 30 --proto "=https" --proto-redir "=https" --continue-at "-" -o $part $address 2> $said ?
  errdefer { let _ = process.kill(child.pid) }
  var end = at
  loop {
    let done = process.wait_timeout([child], 100ms)?
    end = pass_on(fd, end, take)?
    if let ended = done { return Ok(Attempt(whole: ended.status.ok, said: said.read_text()?.trim(), end:)) }
  }
}

## Download ADDRESS into the store and return its digest. TAKE gets the bytes as they arrive, so that whoever waits for
## them does not give up on a slow connection. A download that breaks off is continued.
export proc fetch(store: Path, address: Str, take: Take = keep_only) -> Result[Str, Error] {
  store.mkdir(parents: true)?
  let part = fp"{store}/.part-{process.current_pid()?}"
  defer { let _ = part.remove() }
  part.write("")?
  let fd = unix.open_fd(part)?
  defer { let _ = unix.close_fd(fd) }
  var end = 0
  for tried in range(ATTEMPTS) {
    let got = attempt(address, part, fd, end, take)?
    end = got.end
    if got.whole { break }
    let message = f"{address}: {got.said}"
    if tried == ATTEMPTS - 1 { return Err(if end == 0 { StoreError.Missing(message) } else { StoreError.Cut(message) }) }
    time.sleep(1s)?
  }
  let sha256 = hash.digest_file(part, "sha256")?.hex()
  let kept = fp"{store}/{sha256}"
  part.rename(to: kept, overwrite: true)?
  Ok(sha256)
}

## The stored file with this digest, downloaded from ADDRESS when the store does not hold it.
export proc ensure(store: Path, sha256: Str, address: Str) -> Result[Path, Error] {
  if let Ok(found) = checked(store, sha256) { return Ok(found) }
  if fetch(store, address)? != sha256 { return Err(StoreError.Invalid(f"{address} is not the file with the SHA-256 {sha256}")) }
  checked(store, sha256)
}

## A file a bootstrap lock pins; NAME is what the guest calls it.
export type Pin = {name: Str, url: Str, size: Int, sha256: Str}

type LauncherPin = {tag: Str, target: Str, sha256: Str}

## The launcher that the provisioner installs. Its release is in a private repository.
export proc launcher_pin(root: Path) -> Result[LauncherPin, Error] {
  json.read(fp"{root}/tools/sync/launcher.pin.json")?.require(LauncherPin)
}

type ToolAsset = {name: Str, size: Int, sha256: Str}
type Tool = {repository: Str, tag: Str, assets: Map[ToolAsset]}
type ToolLock = {tools: Map[Tool]}

## The release files that sync's lock pins for NAMES on ARCH.
export proc tool_pins(root: Path, arch: Str, names: List[Str]) -> Result[List[Pin], Error] {
  let lock = json.read(fp"{root}/tools/sync/tools.lock.json")?.require(ToolLock)?
  var found: List[Pin] = []
  for name in names {
    let tool = lock.tools.get(name)?
    let asset = tool.assets.get(f"{arch}-unknown-linux-musl")?
    found += [Pin(name: asset.name, url: f"https://github.com/{tool.repository}/releases/download/{tool.tag}/{asset.name}", size: asset.size, sha256: asset.sha256)]
  }
  Ok(found)
}

## The files the bootstrap locks pin for ARCH: the XSH runtime and the buildlib library.
export proc pins(root: Path, arch: Str) -> Result[List[Pin], Error] {
  var found: List[Pin] = []
  for pin in [
    {name: "xsh", lock: "xsh-runtime.lock", row: f"{arch}-unknown-linux-musl"},
    {name: "library.zip", lock: "xsh-library.lock", row: "archive"},
  ] {
    for line in fp"{root}/bootstrap/{pin.lock}".read_text()?.lines() {
      let fields = line.split(" ")
      if fields[0] == pin.row and fields.len() >= 4 {
        found += [Pin(name: pin.name, url: fields[1], size: fields[2].parse_int() ?? 0, sha256: fields[3])]
      }
    }
  }
  if found.len() != 2 { return Err(StoreError.Invalid(f"the locks in bootstrap do not each pin one file for {arch}")) }
  Ok(found)
}
