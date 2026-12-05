##! Read the usr-hook release pin with the rules of `usr_hook_release.py`.

const REPOSITORY = "joshuarli/usr"
const TRIPLES = ["aarch64-apple-darwin", "aarch64-unknown-linux-musl", "x86_64-unknown-linux-musl"]

## One pinned release asset.
export type Asset = {name: Str, size: Int, sha256: Str}
## A well-formed usr-hook release pin.
export type Pin = {schema: Int, repository: Str, tag: Str, assets: Map[Asset]}
## A pin, no pin, or why the pin cannot be trusted.
export type PinRead = {pin: Pin?, problem: Str}

## The pin location sync reads.
export proc pin_path(root: Path) -> Result[Path, Error] {
  let custom = env.get_or("USR_HOOK_PIN", "")?
  Ok(if custom == "" { fp"{root}/tools/sync/usr-hook.pin.json" } else { Path(custom) })
}

proc problem(value: Any) -> Result[Str, Error] {
  let object = match value.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Ok("the pin needs exactly schema, repository, tag and assets") }
  }
  return Ok("the pin needs exactly schema, repository, tag and assets") when object.keys().to_set() != ["assets", "repository", "schema", "tag"].to_set()
  return Ok("unsupported schema") when (object.get("schema")?.require(Int) ?? 0) != 1
  return Ok(f"repository must be {REPOSITORY}") when (object.get("repository")?.require(Str) ?? "") != REPOSITORY
  let tag = object.get("tag")?.require(Str) ?? ""
  return Ok("tag must be a usr-hook-release-<40 hex commit> prerelease") when !regex.compile("^usr-hook-release-[0-9a-f]{40}$")?.matches(tag)
  let assets = match object.get("assets")?.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Ok("assets must be a non-empty object") }
  }
  return Ok("assets must be a non-empty object") when assets.len() == 0
  let digest = regex.compile("^[0-9a-f]{64}$")?
  for pair in assets {
    let triple = pair.key
    return Ok(f"unsupported target {triple}") when triple not in TRIPLES
    let asset = match pair.value.require(Map[Any]) {
      Ok(found) => found
      Err(_) => { return Ok(f"{triple}: each asset needs exactly a name, size and sha256") }
    }
    return Ok(f"{triple}: each asset needs exactly a name, size and sha256") when asset.keys().to_set() != ["name", "sha256", "size"].to_set()
    let name = f"usr-hook-{triple}.tar.xz"
    return Ok(f"{triple}: name must be {name}") when (asset.get("name")?.require(Str) ?? "") != name
    return Ok(f"{triple}: size must be a positive integer") when (asset.get("size")?.require(Int) ?? 0) <= 0
    return Ok(f"{triple}: sha256 must be 64 lowercase hex digits") when !digest.matches(asset.get("sha256")?.require(Str) ?? "")
  }
  Ok("")
}

## Read the pin; a missing file means no release is pinned.
export proc read_pin(location: Path) -> Result[PinRead, Error] {
  let text = match location.read_text() {
    Ok(found) => found
    Err(failure) => {
      return Ok(PinRead(pin: null, problem: "")) when failure.errno == 2
      return Ok(PinRead(pin: null, problem: f"cannot read {location}: {failure.message}"))
    }
  }
  let value = match json.decode(text) {
    Ok(found) => found
    Err(failure) => { return Ok(PinRead(pin: null, problem: f"{location} is not JSON: {failure.message}")) }
  }
  let found = problem(value)?
  return Ok(PinRead(pin: null, problem: f"{location}: {found}")) when found != ""
  Ok(PinRead(pin: value.require(Pin)?, problem: ""))
}
