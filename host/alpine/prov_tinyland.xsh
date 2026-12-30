##! Portable Tinyland desktop generations. A running session keeps its original PATH across upgrades.

use prov_sys
use sync_fetch

const REVISION = "dfe7d72e1624199d6a8a9d8aca1d980917f9dca0"

## The SHA-256 of the pinned Tinyland bundle archive.
export const DIGEST = "46ad17b8b1d565dac009526aee7185a280b2544a61128e7db85d3cfcac6d281d"

## Where the pinned Tinyland bundle is downloaded from.
export pure bundle_url() -> Str {
  f"https://github.com/laputa-systems/tinyland/releases/download/release-{REVISION}/tinyland-x86_64-linux-musl-portable.tar.gz"
}
const ROOT = "/usr/local/lib/home-tinyland"
const FILES = ["tinyland", "tinyland-launcher", "tinyland-bar", "view", "see", "desktop.conf", "LICENSE", "LICENSING.md"]

proc complete(c: prov_sys.Context, tree: Path) -> Result[Bool, Error] {
  if prov_sys.kind_at(tree, false)? != "dir" or !prov_sys.root_owned(c, tree, 0o755)? { return Ok(false) }
  for name in FILES {
    let file = fp"{tree}/{name}"
    let mode = if name in ["desktop.conf", "LICENSE", "LICENSING.md"] { 0o644 } else { 0o755 }
    if !prov_sys.is_plain_file(file)? or !prov_sys.root_owned(c, file, mode)? { return Ok(false) }
  }
  Ok(true)
}

## Inspect the active generation without following a foreign pointer.
export proc probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let root = prov_sys.at(c, ROOT)
  let current = fp"{root}/current"
  if prov_sys.present(root)? and (prov_sys.kind_at(root, false)? != "dir" or !prov_sys.root_owned(c, root, 0o755)?) {
    return Ok(prov_sys.clash(f"{root} must be a root-owned directory with mode 0755"))
  }
  if !prov_sys.present(current)? { return Ok(prov_sys.verdict(false, "Tinyland is not installed")) }
  if !prov_sys.is_plain_file(current)? or !prov_sys.root_owned(c, current, 0o644)? or !rx"^[0-9a-f]{64}\n$".matches(current.read_text()?) {
    return Ok(prov_sys.clash(f"{current} is not a home desktop generation"))
  }
  if current.read_text()? != DIGEST + "\n" { return Ok(prov_sys.verdict(false, "Tinyland needs updating")) }
  Ok(prov_sys.verdict(complete(c, fp"{root}/{DIGEST}")?, f"Tinyland {REVISION}"))
}

## Check the entire archive before unpacking and switch only after every program is in place.
export proc activate(c: prov_sys.Context, bundle: Path, digest: Str) -> Result[Unit, Error] {
  if hash.digest_file(bundle, "sha256")?.hex() != digest {
    return Err(prov_sys.ProvisionError.Runtime("Tinyland archive SHA-256 does not match the pin"))
  }
  let root = prov_sys.at(c, ROOT)
  root.mkdir(parents: true)?
  let generation = fp"{root}/{digest}"
  if !prov_sys.present(generation)? {
    let stage = fs.temp_sibling(generation)?
    let _ = archive.extract(bundle, stage, .Tar, compression: .Gzip, links: .Refuse, special: .Refuse, max_output: 134217728)?
    errdefer { let _ = stage.remove() }
    stage.chmod(0o755)?
    if !complete(c, stage)? { return Err(prov_sys.ProvisionError.Runtime("incomplete Tinyland bundle")) }
    for name in FILES { fs.fsync(fp"{stage}/{name}")? }
    fs.fsync(stage)?
    stage.rename(to: generation, overwrite: false)?
    fs.fsync(root)?
  }
  if !complete(c, generation)? { return Err(prov_sys.ProvisionError.Runtime(f"invalid Tinyland generation at {generation}")) }
  prov_sys.write_atomic(c, fp"{root}/current", bytes.from_text(digest + "\n"), 0o644)
}

## Fetch the pinned baseline musl binaries on x86_64 desktops.
export proc install(c: prov_sys.Context) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let bundle = fp"{scratch.host_path()?}/tinyland.tar.gz"
  sync_fetch.download_https(bundle_url(), 67108864, bundle, 600s, 60s)?
  activate(c, bundle, DIGEST)
}
