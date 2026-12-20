##! The dependencies a guest resolves while it runs, resolved on the host before a checkpoint key is made.
##! A checkpoint is reused only when the same package index and the same release artifacts would be fetched again.

use guest

## Why a dependency could not be resolved. A checkpoint is never keyed on a guess, so the journey stops.
export error ResolveError = Failed(message: Str)

## The Alpine repositories below edge that the guest installs from (`host/setup.sh`).
export const REPOSITORIES = ["main", "community"]
## A build script that fetches a release artifact, and the checkpoint input its artifact digest becomes.
export type Release = {input: Str, script: Str}

## The release artifacts the desktop stage fetches.
export const RELEASES = [
  Release(input: "release.ghostty", script: "host/alpine/build/ghostty.sh"),
  Release(input: "release.helium", script: "host/alpine/build/helium.sh"),
]

pure failed(message: Str) -> Error {
  ResolveError.Failed(message)
}

## The SHA-256 of the package index `apk` reads for REPOSITORY and ARCH. The index lists every package's version and
## checksum, so with the same index and the same package lists `apk` resolves the same packages: any change to it
## misses the cache. SCRATCH holds the download while it is hashed.
export proc index_digest(mirror: Str, repository: Str, arch: Str, scratch: Path) -> Result[Str, Error] {
  scratch.mkdir(parents: true)?
  let part = fp"{scratch}/index.{repository}.{process.current_pid()?}"
  defer { let _ = part.remove() }
  let address = f"{mirror}/edge/{repository}/{arch}/APKINDEX.tar.gz"
  let got = run.capture --text curl -sS --fail --location --retry 3 --connect-timeout 10 --max-time 120 --proto "=https" --proto-redir "=https" -o $part $address?
  if !got.status.ok { return Err(failed(f"cannot resolve the package index {address}: {got.stderr.trim()}")) }
  Ok(hash.digest_file(part, "sha256")?.hex())
}

## One input per repository: `apk.main` and `apk.community`.
export proc apk_indexes(mirror: Str, arch: Str, scratch: Path) -> Result[Map[Str], Error] {
  var found: Map[Str] = {}
  for repository in REPOSITORIES {
    found[f"apk.{repository}"] = index_digest(mirror, repository, arch, scratch)?
  }
  Ok(found)
}

## The digest of the newest release artifact for ARCH that SCRIPT would install, which `SCRIPT --resolve` prints as
## "TAG SHA256". Null when the artifact does not exist for ARCH.
export proc release_digest(root: Path, script: Str, arch: Str) -> Result[Str?, Error] {
  let ran = env ({HOME_ARCH: arch}) { run.capture --text sh fp"{root}/{script}" --resolve }?
  if !ran.status.ok { return Err(failed(f"{script} --resolve failed: {ran.stderr.trim()}")) }
  let line = ran.stdout.trim()
  if line == "" { return Ok(null) }
  let fields = line.split(" ")
  if fields.len() != 2 or !rx"^[0-9a-f]{64}$".matches(fields[1]) { return Err(failed(f"{script} --resolve printed {line}, not a tag and a SHA-256")) }
  Ok(fields[1])
}

## One input per release artifact that exists for ARCH.
export proc releases(root: Path, arch: Str) -> Result[Map[Str], Error] {
  var found: Map[Str] = {}
  for release in RELEASES {
    if let digest = release_digest(root, release.script, arch)? { found[release.input] = digest }
  }
  Ok(found)
}
