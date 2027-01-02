##! Resolves the packaged XFX archive the bridge-free witness and the Boss CLI contract check drive
##! from the repository pin (tools/sync/xfx.pin.json): the pinned release asset for this host,
##! verified against the pin's size and sha256 and kept under the scratch TMPDIR. The archive must
##! ship the packaged XD delegation adapter (`integrations/xd`) and the packaged XD module
##! (`xd/xd.xsh`), so neither check needs an XFX checkout or an XD checkout.

## The resolved inputs of one witness run: the packaged XFX archive to extract and drive.
export type Inputs = {archive: Str}

## Ready carries the resolved archive; Skip names a host the witness does not support.
export type Resolution = {ready: Bool, reason: Str, inputs: Inputs}

error WitnessInputError = Failed(message: Str)

proc empty_inputs() -> Inputs {
  Inputs(archive: "")
}

proc failed(message: Str) -> Error {
  WitnessInputError.Failed(message)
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
  let digest = hash.sha256(location)?.hex()
  Ok(digest == sha256)
}

## Resolve the pinned XFX release archive for this host that ships integrations/xd and xd/xd.xsh.
export proc discover(root: Path) -> Result[Resolution, Error] {
  let found = host_asset()?
  if found == null {
    let host = system.uname()?
    return Ok(Resolution(ready: false, reason: f"unsupported XSH host: {host.sysname} {host.machine}", inputs: empty_inputs()))
  }
  let target = found ?? ""
  let pin_location = root / "tools/sync/xfx.pin.json"
  let pin = json.read(pin_location)?.require(Map[Any])?
  let tag = (pin.get("tag") ?? null).require(Str)?
  let assets = (pin.get("assets") ?? null).require(Map[Any])?
  let raw = (assets.get(target) ?? null).require(Map[Any])?
  let name = (raw.get("name") ?? null).require(Str)?
  let size = (raw.get("size") ?? null).require(Int)?
  let sha256 = (raw.get("sha256") ?? null).require(Str)?
  let url = f"https://github.com/laputa-systems/xfx/releases/download/{tag}/{name}"
  let scratch_text = env.get_or("TMPDIR", "") ?? ""
  let scratch = if scratch_text != "" { fp"{scratch_text}" } else { root / ".work/tmp" }
  let cache = scratch / "xfx-adoption-witness"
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
  let listed = run.capture --text --timeout=120s tar -tJf $archive.display()
  if !listed.status.ok {
    return Err(failed(f"the pinned XFX archive {archive.display()} cannot be listed: {listed.stderr.trim()}"))
  }
  var adapter = false
  var xd_module = false
  var runner = false
  for line in listed.stdout.split("\n") {
    let entry = line.trim()
    if entry == "integrations/xd/src/xd_delegate_cmd.xsh" { adapter = true }
    if entry == "xd/xd.xsh" { xd_module = true }
    if entry == "src/entry_subagent.xsh" { runner = true }
  }
  if !adapter or !xd_module or !runner {
    return Err(failed(f"the pinned XFX archive {archive.display()} does not ship integrations/xd and xd/xd.xsh; the bridge-free witness needs a release built with the packaged XD delegation adapter"))
  }
  Ok(Resolution(ready: true, reason: "", inputs: Inputs(archive: archive.display())))
}
