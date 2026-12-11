##! Verify the pinned Buildlib asset, extract the locked XSH modules and publish them at DEST.
##! Usage: sync_library.xsh -- STAGE DEST FORMAT URL BYTE_COUNT SHA256 MODULE SHA256 [MODULE SHA256]...
##! `SYNC_XSH_LIBRARY_ASSET` names a local copy of the asset to verify instead of fetching URL. The caller validates a concurrent winner.
##! Arguments follow the library lock rules `bootstrap/xsh-library-run` enforces. Published modules are mode 0600 in a 0700 directory, which keeps a set-group-ID bit it inherited.

use sync_fetch
use sync_ownership

error LibraryError = Usage | Mismatch

type Pinned = {name: Str, sha256: Str}

const MEMBER_PREFIX = "buildlib/xsh"
const FETCH_TIMEOUT = 120s
const FETCH_IDLE = 30s
const MODULE_MODE = 0o600

proc fetch(url: Str, size: Int, asset: Path) -> Result[Unit, Error] {
  let preseed = env.get_or("SYNC_XSH_LIBRARY_ASSET", "")?
  if preseed == "" {
    return sync_fetch.download_https(url, size, asset, FETCH_TIMEOUT, FETCH_IDLE)
  }
  return Err(LibraryError.Usage("SYNC_XSH_LIBRARY_ASSET must be an absolute path")) when !preseed.starts_with("/")
  return Err(LibraryError.Usage("preseeded library asset is not a regular file")) when fs.stat(Path(preseed), follow_symlinks: true)?.kind != "file"
  let _ = fs.copy_file(Path(preseed), asset, reflink: "never")?
  Ok()
}

proc verify_tree(tree: Path, modules: List[Pinned]) -> Result[Unit, Error] {
  let names = [pinned.name for pinned in modules] |> sort
  let present = fs.children(tree, stat: false)? |> map .name |> sort
  return Err(LibraryError.Mismatch("library modules differ from the lock")) when present != names
  sync_ownership.make_private(tree)?
  for pinned in modules {
    let file = fp"{tree}/{pinned.name}"
    return Err(LibraryError.Mismatch(f"{pinned.name} is not a regular file")) when fs.stat(file)?.kind != "file"
    file.chmod(MODULE_MODE)?
    return Err(LibraryError.Mismatch(f"{pinned.name} SHA-256 differs from the lock")) when hash.sha256(file)?.hex() != pinned.sha256
  }
  Ok()
}

proc check_archive(asset: Path, names: List[Str], size: Int) -> Result[Unit, Error] {
  let entries = archive.list(asset, .Zip)? |> collect()
  let present = [entry.path.display() for entry in entries] |> sort
  if present != names {
    return Err(LibraryError.Mismatch("standalone archive modules differ from the lock"))
  }
  var remaining = size
  for entry in entries {
    let expanded = entry.size ?? -1
    if entry.kind != .File or expanded < 0 or expanded > remaining {
      return Err(LibraryError.Mismatch(f"invalid standalone archive member: {entry.path}"))
    }
    remaining -= expanded
  }
  Ok()
}

proc acquire(stage: Path, dest: Path, format: Str, url: Str, size: Int, digest: Str, modules: List[Pinned]) -> Result[Unit, Error] {
  let asset = fp"{stage}/buildlib.zip"
  fetch(url, size, asset)?
  if fs.stat(asset)?.size != size or hash.sha256(asset)?.hex() != digest {
    return Err(LibraryError.Mismatch("library size or SHA-256 mismatch"))
  }
  let tree = fp"{stage}/library"
  let names = [pinned.name for pinned in modules] |> sort
  if format == "archive" {
    check_archive(asset, names, size)?
  }
  let members = [Path(if format == "archive" { name } else { f"{MEMBER_PREFIX}/{name}" }) for name in names]
  let strip = if format == "archive" { 0 } else { 2 }
  archive.extract(asset, tree, .Zip, members: members, strip_components: strip, collision: .Refuse, links: .Refuse, special: .Refuse)?
  verify_tree(tree, modules)?
  match fs.rename_noreplace(tree, dest) {
    Ok(_) => Ok()
    Err(failure) => if dest.exists() { Ok() } else { Err(failure) }
  }
}

proc usage(problem: Str) -> Result[Unit, Error] {
  Err(LibraryError.Usage(problem))
}

proc parse() -> Result[Unit, Error] {
  if args.len() < 8 or args.len() % 2 != 0 {
    return usage("usage: sync_library.xsh -- STAGE DEST FORMAT URL BYTE_COUNT SHA256 MODULE SHA256 [MODULE SHA256]...")
  }
  let digest = regex.compile("^[0-9a-f]{64}$")?
  let module_name = regex.compile("^[A-Za-z0-9_][A-Za-z0-9_.]*[.]xsh$")?
  let format = args[2]
  return usage("unknown library format") when format not in ["archive", "wheel"]
  return usage("library URL must use HTTPS") when !regex.compile("^https://.")?.matches(args[3])
  return usage("invalid library size") when !regex.compile("^[1-9][0-9]*$")?.matches(args[4])
  return usage("invalid library SHA-256") when !digest.matches(args[5])
  var modules: List[Pinned] = []
  var index = 6
  while index < args.len() {
    let name = args[index]
    return usage(f"invalid library module name: {name}") when !module_name.matches(name)
    return usage(f"invalid SHA-256 for library module {name}") when !digest.matches(args[index + 1])
    return usage(f"duplicate library module: {name}") when name in [pinned.name for pinned in modules]
    modules = modules.push(Pinned(name: name, sha256: args[index + 1]))
    index += 2
  }
  acquire(Path(args[0]), Path(args[1]), format, args[3], args[4].parse_int()?, args[5], modules)
}

match parse() {
  Ok(_) => { exit 0 }
  Err(failure) => {
    eprint f"sync_library: {failure.message}"
    exit if failure is LibraryError.Usage { 2 } else { 1 }
  }
}
