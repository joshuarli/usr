##! Private Niceforge releases supplied by the operator to the Alpine provisioner and VM builder.

error PinError = Invalid

## The operator must supply this release's bytes for the target machine.
export type Pin = {tag: Str, target: Str, sha256: Str}

type Lock = {schema: Int, targets: Map[Pin]}

## Read a target pin before staging or installing a launcher.
export proc read(root: Path, arch: Str) -> Result[Pin, Error] {
  let location = fp"{root}/tools/sync/launcher.pin.json"
  let lock = json.read(location)?.require(Lock)?
  if lock.schema != 2 { return Err(PinError.Invalid(f"{location} requires launcher schema 2")) }
  let pin = lock.targets.get(arch)?
  if pin.target != f"{arch}-unknown-linux-musl" or !rx"^[0-9a-f]{64}$".matches(pin.sha256) {
    return Err(PinError.Invalid(f"{location} has an invalid launcher for {arch}"))
  }
  Ok(pin)
}
