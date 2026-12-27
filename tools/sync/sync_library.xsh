##! Acquire the pinned buildlib wheel or standalone XSH module archive into STAGE, verify its byte count and SHA-256, extract the locked XSH modules and publish them at DEST.
##! Usage: sync_library.xsh -- [wheel|archive] STAGE DEST URL BYTE_COUNT SHA256 MODULE SHA256 [MODULE SHA256]...
##! The format defaults to wheel when omitted. `SYNC_XSH_LIBRARY_ASSET` names a local copy of the asset to verify instead of fetching URL. A concurrent launch that published DEST first wins; the caller verifies DEST.
##! Arguments follow the library lock rules `bootstrap/xsh-library-run` enforces. Published modules are mode 0600 in a 0700 directory, which keeps a set-group-ID bit it inherited.

use sync_fetch
use sync_ownership

error LibraryError = Usage | Mismatch

type Pinned = {name: Str, sha256: Str}

enum LibraryFormat { Wheel, Archive }

proc format_of(token: Str) -> Result[LibraryFormat, Error] {
  match token {
    "wheel" => Ok(.Wheel)
    "archive" => Ok(.Archive)
    else => Err(LibraryError.Usage(f"unknown library format: {token}"))
  }
}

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

proc verify_tree(tree: Path, modules: List[Pinned], format: LibraryFormat) -> Result[Unit, Error] {
  let names = [pinned.name for pinned in modules] |> sort
  let present = fs.children(tree, stat: false)? |> map .name |> sort
  let label = if format == .Archive { "archive" } else { f"wheel's {MEMBER_PREFIX}" }
  return Err(LibraryError.Mismatch(f"the {label} modules differ from the lock")) when present != names
  sync_ownership.make_private(tree)?
  for pinned in modules {
    let file = fp"{tree}/{pinned.name}"
    return Err(LibraryError.Mismatch(f"{pinned.name} is not a regular file")) when fs.stat(file)?.kind != "file"
    file.chmod(MODULE_MODE)?
    return Err(LibraryError.Mismatch(f"{pinned.name} SHA-256 differs from the lock")) when hash.sha256(file)?.hex() != pinned.sha256
  }
  Ok()
}

proc acquire(stage: Path, dest: Path, url: Str, size: Int, digest: Str, modules: List[Pinned], format: LibraryFormat) -> Result[Unit, Error] {
  let asset_name = if format == .Archive { "buildlib-xsh.zip" } else { "buildlib.whl" }
  let asset = fp"{stage}/{asset_name}"
  fetch(url, size, asset)?
  if fs.stat(asset)?.size != size or hash.sha256(asset)?.hex() != digest {
    return Err(LibraryError.Mismatch("library size or SHA-256 mismatch"))
  }
  let tree = fp"{stage}/library"
  let prefix = if format == .Archive { "" } else { f"{MEMBER_PREFIX}/" }
  let strip = if format == .Archive { 0 } else { 2 }
  let members = [Path(f"{prefix}{pinned.name}") for pinned in modules]
  archive.extract(asset, tree, .Zip, members: members, strip_components: strip,
                  collision: .Refuse, links: .Refuse, special: .Refuse)?
  verify_tree(tree, modules, format)?
  match fs.rename_noreplace(tree, dest) {
    Ok(_) => Ok()
    Err(failure) => if dest.exists() { Ok() } else { Err(failure) }
  }
}

proc usage(problem: Str) -> Result[Unit, Error] {
  Err(LibraryError.Usage(problem))
}

proc parse() -> Result[Unit, Error] {
  let expected = "usage: sync_library.xsh -- [wheel|archive] STAGE DEST URL BYTE_COUNT SHA256 MODULE SHA256 [MODULE SHA256]..."
  var format: LibraryFormat = .Wheel
  var operands = args
  if args.len() > 0 and (args[0] == "wheel" or args[0] == "archive") {
    format = format_of(args[0])?
    operands = args[1..]
  }
  if operands.len() < 7 or operands.len() % 2 == 0 {
    return usage(expected)
  }
  let digest = regex.compile("^[0-9a-f]{64}$")?
  let module_name = regex.compile("^[A-Za-z0-9_][A-Za-z0-9_.]*[.]xsh$")?
  return usage("library URL must use HTTPS") when !regex.compile("^https://.")?.matches(operands[2])
  return usage("invalid library size") when !regex.compile("^[1-9][0-9]*$")?.matches(operands[3])
  return usage("invalid library SHA-256") when !digest.matches(operands[4])
  var modules: List[Pinned] = []
  var index = 5
  while index < operands.len() {
    let name = operands[index]
    return usage(f"invalid library module name: {name}") when !module_name.matches(name)
    return usage(f"invalid SHA-256 for library module {name}") when !digest.matches(operands[index + 1])
    return usage(f"duplicate library module: {name}") when name in [pinned.name for pinned in modules]
    modules = modules.push(Pinned(name: name, sha256: operands[index + 1]))
    index += 2
  }
  acquire(Path(operands[0]), Path(operands[1]), operands[2], operands[3].parse_int()?, operands[4], modules, format)
}

match parse() {
  Ok(_) => { exit 0 }
  Err(failure) => {
    eprint f"sync_library: {failure.message}"
    exit if failure is LibraryError.Usage { 2 } else { 1 }
  }
}
