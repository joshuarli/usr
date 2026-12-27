##! Immutable, content-keyed VM checkpoints: the manifest that admits an image, publication, leases for readers, retention and export.
##! A store holds one directory per checkpoint, named by its key. A directory appears whole through one rename and is never written again.
##! Readers hold a shared lock on the directory and removers need an exclusive one, so nothing is removed from under a reader.

## Why a checkpoint could not be trusted, is in use, or may not leave the host.
export error CheckpointError = Invalid(message: Str) | Busy(message: Str) | Private(message: Str)

pure invalid(message: Str) -> Error {
  CheckpointError.Invalid(message)
}

## The manifest file beside a checkpoint image.
export const MANIFEST = "manifest"
## The reproducibility level this journey's checkpoints claim: same packages,
## files and probe results, not necessarily the same image bytes.
export const CHECKPOINT_LEVEL = "functional"
## The input a sealed checkpoint must carry: the digest of the residue contract (`sealed.xsh`) its raw disk passed.
export const SEAL_INPUT = "seal"
## The input that names the checkpoint another one was built on.
export const BASE_INPUT = "base"

## Whether a checkpoint may leave the host. A private checkpoint keeps the journey's test
## passwords and identity, so it is never exported. A sealed one passed the raw-disk residue
## checks of `sealed.xsh`.
export enum Exposure: Str { Private = "private", Sealed = "sealed" }

## A checkpoint image and the manifest that admits it. IMAGE is the
## content-addressed filename below the checkpoint directory; KEY is the
## digest of every input that shaped the image.
export type Checkpoint = {
  name: Str,
  image: Path,
  sha256: Str,
  head: Str,
  arch: Str,
  key: Str,
  level: Str,
  exposure: Exposure,
  inputs: Map[Str],
}

## The name a manifest gives an exposure.
export pure exposure_name(exposure: Exposure) -> Str {
  if exposure == .Sealed { "sealed" } else { "private" }
}

pure exposure_of(text: Str) -> Result[Exposure, Error] {
  match text {
    "private" => Ok(.Private)
    "sealed" => Ok(.Sealed)
    else => Err(invalid(f"unknown checkpoint exposure: {text}"))
  }
}

## The checkpoint key: a digest over the stage, architecture, exposure and every input
## digest, so changed inputs never reuse a stale image and a private checkpoint never
## shares a key with a sealed one.
export pure checkpoint_key(name: Str, arch: Str, exposure: Exposure, inputs: Map[Str]) -> Result[Str, Error] {
  if !rx"^[a-z][a-z0-9-]*$".matches(name) { return Err(invalid(f"invalid checkpoint name: {name}")) }
  if arch != "x86_64" and arch != "aarch64" { return Err(invalid(f"invalid checkpoint architecture: {arch}")) }
  if exposure == .Sealed and SEAL_INPUT not in inputs { return Err(invalid(f"a sealed checkpoint must record the {SEAL_INPUT} input")) }
  var text = f"name {name}\narch {arch}\nexposure {exposure_name(exposure)}\n"
  for key in inputs.keys() |> sort {
    let value = inputs.get(key) ?? ""
    if !rx"^[a-z0-9][a-z0-9._/-]*$".matches(key) { return Err(invalid(f"invalid checkpoint input name: {key}")) }
    if !rx"^[0-9a-f]{64}$".matches(value) { return Err(invalid(f"checkpoint input {key} is not a SHA-256: {value}")) }
    text += f"{key} {value}\n"
  }
  Ok(bytes.from_text(text).sha256().hex())
}

## Render a checkpoint manifest. The image filename is the image digest and
## the key must match the inputs, so a manifest cannot drift from either.
export pure render_provenance(checkpoint: Checkpoint) -> Result[Str, Error] {
  if !rx"^[0-9a-f]{64}$".matches(checkpoint.sha256) { return Err(invalid(f"checkpoint image digest is not a SHA-256: {checkpoint.sha256}")) }
  if checkpoint.image.display() != f"{checkpoint.sha256}.qcow2" { return Err(invalid(f"checkpoint image must be named by its digest: {checkpoint.image}")) }
  if !rx"^[0-9a-f]{40}$".matches(checkpoint.head) { return Err(invalid(f"checkpoint usr commit is not a 40-hex revision: {checkpoint.head}")) }
  if checkpoint.level != CHECKPOINT_LEVEL { return Err(invalid(f"checkpoint level must be {CHECKPOINT_LEVEL}: {checkpoint.level}")) }
  let expected = checkpoint_key(checkpoint.name, checkpoint.arch, checkpoint.exposure, checkpoint.inputs)?
  if checkpoint.key != expected { return Err(invalid(f"checkpoint key {checkpoint.key} does not match its inputs ({expected})")) }
  var text = f"""name={checkpoint.name}
image={checkpoint.image.display()}
sha256={checkpoint.sha256}
head={checkpoint.head}
arch={checkpoint.arch}
key={checkpoint.key}
level={checkpoint.level}
exposure={exposure_name(checkpoint.exposure)}
"""
  for key in checkpoint.inputs.keys() |> sort {
    text += f"input.{key}={checkpoint.inputs.get(key) ?? ""}\n"
  }
  Ok(text)
}

## Write the checkpoint provenance next to the image.
export proc write_provenance(checkpoint: Checkpoint, file: Path) -> Result[Unit, Error] {
  file.write(render_provenance(checkpoint)?)?
  Ok()
}

## Parse and validate checkpoint provenance written by write_provenance.
export pure parse_provenance(text: Str) -> Result[Checkpoint, Error] {
  var fields: Map[Str] = {}
  for line in text.lines() {
    if line.trim() == "" { continue }
    let parts = line.split("=", maxsplit: 1)
    if parts.len() != 2 or parts[0] == "" { return Err(invalid(f"manifest line is not key=value: {line}")) }
    if parts[0] in fields { return Err(invalid(f"manifest repeats field {parts[0]}")) }
    fields[parts[0]] = parts[1]
  }
  let required = ["name", "image", "sha256", "head", "arch", "key", "level", "exposure"]
  for name in required {
    if name not in fields { return Err(invalid(f"manifest is missing {name}")) }
  }
  var inputs: Map[Str] = {}
  for field in fields {
    if field.key in required { continue }
    if !field.key.starts_with("input.") { return Err(invalid(f"manifest has unknown field {field.key}")) }
    let name = field.key[6..field.key.byte_len()]
    if name == "" { return Err(invalid("manifest has an empty input name")) }
    inputs[name] = field.value
  }
  let name = fields.get("name") ?? ""
  let arch = fields.get("arch") ?? ""
  let sha256 = fields.get("sha256") ?? ""
  let head = fields.get("head") ?? ""
  let key = fields.get("key") ?? ""
  let level = fields.get("level") ?? ""
  let image = fields.get("image") ?? ""
  let exposure = exposure_of(fields.get("exposure") ?? "")?
  if !rx"^[0-9a-f]{64}$".matches(sha256) { return Err(invalid(f"manifest image digest is not a SHA-256: {sha256}")) }
  if image != f"{sha256}.qcow2" { return Err(invalid(f"manifest image is not named by its digest: {image}")) }
  if !rx"^[0-9a-f]{40}$".matches(head) { return Err(invalid(f"manifest usr commit is not a 40-hex revision: {head}")) }
  if level != CHECKPOINT_LEVEL { return Err(invalid(f"manifest level must be {CHECKPOINT_LEVEL}: {level}")) }
  if !rx"^[0-9a-f]{64}$".matches(key) { return Err(invalid(f"manifest key is not a SHA-256: {key}")) }
  let computed = checkpoint_key(name, arch, exposure, inputs)?
  if computed != key { return Err(invalid(f"manifest key {key} does not match its inputs ({computed})")) }
  Ok(Checkpoint(name:, image: fp"{image}", sha256:, head:, arch:, key:, level:, exposure:, inputs:))
}

## Read checkpoint provenance written by write_provenance.
export proc read_provenance(file: Path) -> Result[Checkpoint, Error] {
  parse_provenance(file.read_text()?)
}

## Admit a checkpoint directory only when its manifest is well formed and its
## image still hashes to the digest the manifest names. A checkpoint that
## fails this is refused, never booted.
export proc checked_checkpoint(dir: Path) -> Result[Checkpoint, Error] {
  let manifest = fp"{dir}/{MANIFEST}"
  if !manifest.exists()? { return Err(invalid(f"{dir} has no {MANIFEST}")) }
  let checkpoint = read_provenance(manifest)?
  if dir.name() != checkpoint.key {
    return Err(invalid(f"{dir} is not named by checkpoint key {checkpoint.key}"))
  }
  let image = fp"{dir}/{checkpoint.image}"
  if !image.exists()? { return Err(invalid(f"checkpoint {checkpoint.name} image is missing: {image}")) }
  let actual = hash.digest_file(image, "sha256")?.hex()
  if actual != checkpoint.sha256 {
    return Err(invalid(f"checkpoint {checkpoint.name} image {image} has SHA-256 {actual}, not the manifest's {checkpoint.sha256}"))
  }
  Ok(checkpoint)
}

pure matches_plan(found: Checkpoint, name: Str, arch: Str, key: Str, exposure: Exposure) -> Bool {
  found.name == name and found.arch == arch and found.key == key and found.exposure == exposure
}

proc inode_of(path: Path) -> Int {
  match fs.stat(path, follow_symlinks: false) {
    Ok(found) => found.ino
    Err(_) => -1
  }
}

# A unique suffix for names that only one process may use.
proc unique() -> Result[Str, Error] {
  Ok(f"{process.current_pid()?}-{time.monotonic()?}")
}

# Take DIR out of the store and delete it. The exclusive lock proves that no reader holds it, and the rename makes it
# vanish whole, so a reader that arrives later finds nothing instead of a half-deleted checkpoint. False when a reader holds it.
proc discard(store: Path, dir: Path) -> Result[Bool, Error] {
  let before = inode_of(dir)
  let held = match fs.lock(dir, nonblocking: true) {
    Ok(lock) => lock
    Err(is WouldBlock) => { return Ok(false) }
    Err(is NotFound) => { return Ok(true) }
    Err(failure) => { return Err(failure) }
  }
  if inode_of(dir) != before {
    fs.unlock(held)?
    return Ok(false)
  }
  let trash = fp"{store}/.trash-{dir.name()}-{unique()?}"
  match dir.rename(to: trash, overwrite: false) {
    Ok(_) => {}
    Err(failure) => {
      fs.unlock(held)?
      return Err(failure)
    }
  }
  fs.unlock(held)?
  trash.remove()?
  Ok(true)
}

## A checkpoint being published: a private directory below the store that nobody else can see as a checkpoint. The
## image goes to `image.part` inside it. The lock lets `prune` tell a live publisher from a dead one.
export type Staging = {store: Path, key: Str, dir: Path, held: FsLock}

## Start publishing the checkpoint KEY.
export proc begin(store: Path, key: Str) -> Result[Staging, Error] {
  if !rx"^[0-9a-f]{64}$".matches(key) { return Err(invalid(f"not a checkpoint key: {key}")) }
  store.mkdir(parents: true)?
  let dir = fp"{store}/.stage-{key}-{unique()?}"
  dir.mkdir(parents: true)?
  dir.chmod(0o700)?
  Ok(Staging(store:, key:, dir:, held: fs.lock(dir)?))
}

## Give up on a publication: unlock and delete its staging directory. Also what `commit` does after it renames the directory away.
export proc abandon(staging: Staging) -> Result[Unit, Error] {
  let _ = fs.unlock(staging.held)
  let _ = staging.dir.remove()
  Ok()
}

## Where a caller puts the image it publishes.
export pure image_part(staging: Staging) -> Path {
  fp"{staging.dir}/image.part"
}

## Publish the image in the staging directory as a checkpoint, or adopt the one that is already there. A checkpoint that
## exists is kept unless REPLACE is set, and then only when no reader holds it. Whoever loses a race to publish the same
## key adopts the winner's directory, which is identical in everything but the image bytes.
export proc commit(staging: Staging, name: Str, arch: Str, exposure: Exposure, head: Str, inputs: Map[Str], replace: Bool) -> Result[Checkpoint, Error] {
  defer { let _ = abandon(staging) }
  let part = image_part(staging)
  if !part.exists()? { return Err(invalid(f"{staging.dir} holds no image")) }
  let key = checkpoint_key(name, arch, exposure, inputs)?
  if key != staging.key { return Err(invalid(f"checkpoint {name} has key {key}, not the staged {staging.key}")) }
  let sha = hash.digest_file(part, "sha256")?.hex()
  let image = fp"{sha}.qcow2"
  part.rename(to: fp"{staging.dir}/{image}")?
  let checkpoint = Checkpoint(name:, image:, sha256: sha, head:, arch:, key:, level: CHECKPOINT_LEVEL, exposure:, inputs:)
  let manifest = fp"{staging.dir}/{MANIFEST}"
  write_provenance(checkpoint, manifest)?
  if exposure == .Sealed {
    fp"{staging.dir}/{image}".chmod(0o444)?
    manifest.chmod(0o444)?
    staging.dir.chmod(0o755)?
  } else {
    fp"{staging.dir}/{image}".chmod(0o400)?
    manifest.chmod(0o400)?
  }
  let final = fp"{staging.store}/{key}"
  if final.exists()? {
    match checked_checkpoint(final) {
      Ok(found) => {
        if !matches_plan(found, name, arch, key, exposure) { return Err(invalid(f"checkpoint {final} does not match {name} for {arch}")) }
        if !replace { return Ok(found) }
      }
      Err(failure) => {
        if !replace { return Err(failure) }
      }
    }
    if !discard(staging.store, final)? { return Err(CheckpointError.Busy(f"checkpoint {key} is held by a reader and cannot be replaced")) }
  }
  match staging.dir.rename(to: final, overwrite: false) {
    Ok(_) => Ok(checkpoint)
    Err(failure) => {
      if !replace and final.exists()? {
        let found = checked_checkpoint(final)?
        if !matches_plan(found, name, arch, key, exposure) { return Err(invalid(f"checkpoint {final} does not match {name} for {arch}")) }
        return Ok(found)
      }
      Err(failure)
    }
  }
}

## A checkpoint a reader is using. The shared lock keeps `prune` and replacement away until `release`, also if the reader dies.
export type Lease = {checkpoint: Checkpoint, held: FsLock}

## Hold the checkpoint KEY for reading, after checking its image against its manifest. Null when the store has none.
export proc lease(store: Path, key: Str) -> Result[Lease?, Error] {
  let dir = fp"{store}/{key}"
  for _ in range(5) {
    if !dir.exists()? { return Ok(null) }
    let before = inode_of(dir)
    let held = match fs.lock(dir, shared: true) {
      Ok(lock) => lock
      Err(is NotFound) => { return Ok(null) }
      Err(failure) => { return Err(failure) }
    }
    if inode_of(dir) == before {
      match checked_checkpoint(dir) {
        Ok(found) => { return Ok(Lease(checkpoint: found, held:)) }
        Err(failure) => {
          fs.unlock(held)?
          return Err(failure)
        }
      }
    }
    fs.unlock(held)?
  }
  Err(CheckpointError.Busy(f"checkpoint {key} was replaced while it was being opened"))
}

## Let go of a lease.
export proc release(lease: Lease) -> Result[Unit, Error] {
  fs.unlock(lease.held)
}

## When a published checkpoint was written, in nanoseconds, or null when the store has none. This ranks checkpoints; it admits nothing.
export proc published_ns(store: Path, key: Str) -> Result[Int?, Error] {
  let manifest = fp"{store}/{key}/{MANIFEST}"
  if !manifest.exists()? { return Ok(null) }
  Ok(fs.stat(manifest, follow_symlinks: false)?.mtime_ns)
}

type Entry = {dir: Path, checkpoint: Checkpoint, ns: Int}

# The checkpoints whose manifests read and whose directories carry their keys, without hashing any image.
proc listed(store: Path) -> Result[List[Entry], Error] {
  var found: List[Entry] = []
  if !store.exists()? { return Ok(found) }
  for entry in fs.children(store, ordered: true)? {
    if entry.kind != "dir" or !rx"^[0-9a-f]{64}$".matches(entry.name) { continue }
    let manifest = fp"{entry.path}/{MANIFEST}"
    if !manifest.exists()? { continue }
    match read_provenance(manifest) {
      Ok(checkpoint) => {
        if checkpoint.key == entry.name {
          found += [Entry(dir: entry.path, checkpoint:, ns: fs.stat(manifest, follow_symlinks: false)?.mtime_ns)]
        }
      }
      Err(_) => {}
    }
  }
  Ok(found)
}

## What a prune did. BUSY lists checkpoints that a reader held and so were kept; STALE counts the staging and trash directories of dead processes that were removed.
export type Pruned = {removed: List[Str], kept: List[Str], busy: List[Str], stale: Int}

## Remove all but the newest KEEP checkpoints of each stage and architecture, and everything REFS and the
## retained checkpoints were built on (their `base` input). A checkpoint a reader holds stays. Directories that
## fail to read as checkpoints are left alone. Removal is a rename out of the store followed by a delete, so a
## reader sees a whole checkpoint or none. Staging directories of live publishers are left alone.
export proc prune(store: Path, keep: Int, refs: List[Str]) -> Result[Pruned, Error] {
  if keep < 1 { return Err(invalid(f"retention must keep at least one checkpoint per stage, not {keep}")) }
  var stale = 0
  if store.exists()? {
    for entry in fs.children(store, ordered: true)? {
      if entry.kind != "dir" { continue }
      if entry.name.starts_with(".trash-") {
        let _ = entry.path.remove()
        stale += 1
      } else if entry.name.starts_with(".stage-") {
        match fs.lock(entry.path, nonblocking: true) {
          Ok(held) => {
            let _ = entry.path.remove()
            let _ = fs.unlock(held)
            stale += 1
          }
          Err(_) => {}
        }
      }
    }
  }
  let entries = listed(store)?
  var retained: Map[Str] = {}
  for key in refs { retained[key] = "reference" }
  var groups: Map[List[Entry]] = {}
  for entry in entries {
    let group = f"{entry.checkpoint.name} {entry.checkpoint.arch}"
    groups[group] = (groups.get(group) ?? []) + [entry]
  }
  for group in groups.keys() {
    let newest = groups.get(group) ?? [] |> sort-by(desc: true) { |each| each.ns }
    for index in range(newest.len()) {
      if index < keep { retained[newest[index].checkpoint.key] = "newest" }
    }
  }
  var lineage = true
  while lineage {
    lineage = false
    for entry in entries {
      if entry.checkpoint.key in retained {
        let base = entry.checkpoint.inputs.get(BASE_INPUT) ?? ""
        if base != "" and base not in retained {
          retained[base] = "base"
          lineage = true
        }
      }
    }
  }
  var removed: List[Str] = []
  var kept: List[Str] = []
  var busy: List[Str] = []
  for entry in entries {
    if entry.checkpoint.key in retained {
      kept += [entry.checkpoint.key]
    } else if discard(store, entry.dir)? {
      removed += [entry.checkpoint.key]
    } else {
      busy += [entry.checkpoint.key]
    }
  }
  Ok(Pruned(removed:, kept:, busy:, stale:))
}

## Copy a sealed checkpoint to OUT, which must not exist, whole or not at all. A private checkpoint keeps the journey's
## test passwords and never leaves the host: it is refused before anything is read or copied.
export proc export_checkpoint(store: Path, key: Str, out: Path) -> Result[Checkpoint, Error] {
  let manifest = fp"{store}/{key}/{MANIFEST}"
  if !manifest.exists()? { return Err(invalid(f"{store} holds no checkpoint {key}")) }
  let named = read_provenance(manifest)?
  if named.exposure != .Sealed {
    return Err(CheckpointError.Private(f"checkpoint {named.name} {key} is private: it keeps test passwords and never leaves the host"))
  }
  if out.exists()? { return Err(invalid(f"{out} exists")) }
  let leased = lease(store, key)?
  let held = if let found = leased { found } else { return Err(invalid(f"{store} holds no checkpoint {key}")) }
  defer { let _ = release(held) }
  let part = fp"{out}.part-{unique()?}"
  defer { let _ = part.remove() }
  part.mkdir(parents: true)?
  fp"{store}/{key}/{held.checkpoint.image}".copy(to: fp"{part}/{held.checkpoint.image}")?
  fp"{store}/{key}/{MANIFEST}".copy(to: fp"{part}/{MANIFEST}")?
  part.rename(to: out, overwrite: false)?
  Ok(held.checkpoint)
}
