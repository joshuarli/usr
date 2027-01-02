##! Resolves the packaged XFX archive the direct-API adoption check drives from tools/sync/xfx.pin.json:
##! the pinned release asset for this host verified against the pin's size and sha256, kept under TMPDIR.

## The resolved inputs of one direct-API adoption run.
export type Inputs = {archive: Str}

## Ready carries the resolved archive; Skip names a host the check does not support.
export type Resolution = {ready: Bool, reason: Str, inputs: Inputs}

error DirectInputsError = Failed(message: Str)

proc empty_inputs() -> Inputs {
  Inputs(archive: "")
}

proc override_archive() -> Str {
  env.get_or("XFX_REAL_ARTIFACT", "") ?? ""
}

proc failed(message: Str) -> Error {
  DirectInputsError.Failed(message)
}

proc host_asset() -> Result[Str?, Error] {
  let host = system.uname()?
  if host.sysname == "Darwin" and host.machine == "arm64" { return Ok("darwin-arm64") }
  if host.sysname == "Linux" and host.machine == "x86_64" { return Ok("linux-x64") }
  if host.sysname == "Linux" and host.machine in ["aarch64", "arm64"] { return Ok("linux-arm64") }
  Ok(null)
}

proc matches(location: Path, size: Int, sha256: Str) -> Result[Bool, Error] {
  let info = fs.stat(location)?
  if info.kind != "file" or info.size != size { return Ok(false) }
  Ok(hash.sha256(location)?.hex() == sha256)
}

## Resolve the pinned XFX release archive for this host, downloading it into the TMPDIR cache when needed.
export proc discover(root: Path) -> Result[Resolution, Error] {
  let given = override_archive()
  if given != "" {
    if !(fp"{given}".is_file() ?? false) { return Err(failed(f"XFX_REAL_ARTIFACT is not a file: {given}")) }
    return Ok(Resolution(ready: true, reason: "", inputs: Inputs(archive: fp"{given}".resolve()?.display())))
  }
  let found = host_asset()?
  if found == null {
    let host = system.uname()?
    return Ok(Resolution(ready: false, reason: f"unsupported XSH host: {host.sysname} {host.machine}", inputs: empty_inputs()))
  }
  let target = found ?? ""
  let pin = json.read(root / "tools/sync/xfx.pin.json")?.require(Map[Any])?
  let tag = (pin.get("tag") ?? null).require(Str)?
  let assets = (pin.get("assets") ?? null).require(Map[Any])?
  let raw = (assets.get(target) ?? null).require(Map[Any])?
  let name = (raw.get("name") ?? null).require(Str)?
  let size = (raw.get("size") ?? null).require(Int)?
  let sha256 = (raw.get("sha256") ?? null).require(Str)?
  let url = f"https://github.com/laputa-systems/xfx/releases/download/{tag}/{name}"
  let scratch_text = env.get_or("TMPDIR", "") ?? ""
  let scratch = if scratch_text != "" { fp"{scratch_text}" } else { root / ".work/tmp" }
  let cache = scratch / "xfx-adoption-direct-api"
  cache.mkdir(parents: true)?
  let archive = cache / f"{sha256}-{name}"
  if !(archive.is_file() ?? false) or !(matches(archive, size, sha256)?) {
    let part = cache / f"{sha256}-{name}.part.{process.current_pid()?}"
    let ran = run.capture --text --timeout=600s curl -fsSL --retry 3 --connect-timeout 20 -o $part.display() $url
    if !ran.status.ok {
      let _ = part.remove()
      return Err(failed(f"cannot download the pinned XFX archive {url}: {ran.stderr.trim()}"))
    }
    let ok = matches(part, size, sha256)?
    if !ok {
      let _ = part.remove()
      return Err(failed(f"the XFX archive from {url} does not match the pin {size} bytes sha256 {sha256}"))
    }
    part.rename(to: archive)?
  }
  Ok(Resolution(ready: true, reason: "", inputs: Inputs(archive: archive.display())))
}
