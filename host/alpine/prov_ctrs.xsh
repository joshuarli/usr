##! The pinned ctrs release: pin validation, the installed-engine probe and the checksum-verified install.

use prov_sys
use sync_fetch

## One archive the pin lists, with the executable it installs.
export type Asset = {name: Str, archive: Str, sha256: Str}

## The release the host's musl target installs.
export type Release = {tag: Str, base: Str, triple: Str, assets: List[Asset]}

const REPOSITORY = "joshuarli/ctrs"
const MAX_ARCHIVE_BYTES = 1073741824
const MAX_SUMS_BYTES = 1048576

pure python_repr(text: Str) -> Str {
  let quote = if "'" in text and "\"" not in text { "\"" } else { "'" }
  var body = text.replace("\\", with: "\\\\").replace("\n", with: "\\n").replace("\r", with: "\\r").replace("\t", with: "\\t")
  if quote == "'" { body = body.replace("'", with: "\\'") }
  quote + body + quote
}

proc repr_of(value: Any) -> Str {
  match value.require(Str) {
    Ok(text) => python_repr(text)
    Err(_) => {
      let encoded = json.encode(value) ?? ""
      if encoded == "null" { "None" } else if encoded == "true" { "True" } else if encoded == "false" { "False" } else { encoded }
    }
  }
}

proc asset_problem(value: Any, forms: List[Str]) -> Result[Str, Error] {
  let entry = match value.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Ok("each asset needs exactly an archive and a sha256") }
  }
  if entry.keys().to_set() != ["archive", "sha256"].to_set() { return Ok("each asset needs exactly an archive and a sha256") }
  let named = entry.get("archive")?
  let file_name = match named.require(Str) {
    Ok(found) => found
    Err(_) => { return Ok(f"asset name {repr_of(named)} is not a plain release file name") }
  }
  if file_name == "" or "/" in file_name or file_name.starts_with(".") {
    return Ok(f"asset name {python_repr(file_name)} is not a plain release file name")
  }
  if [form for form in forms if file_name.ends_with(form)].is_empty() {
    return Ok(f"asset {file_name} is not a {forms.join(" or ")} archive")
  }
  let digest = entry.get("sha256")?.require(Str) ?? ""
  if !regex.compile("^[0-9a-f]{64}$")?.matches(digest) { return Ok(f"asset {file_name} has no SHA256SUMS sha256") }
  Ok("")
}

## Why a ctrs release pin cannot be trusted, or an empty string when it is well formed.
export proc pin_problem(value: Any) -> Result[Str, Error] {
  let shape = "the pin needs exactly schema, repo, tag, release_url, targets and guest"
  let pin = match value.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Ok(shape) }
  }
  if pin.keys().to_set() != ["schema", "repo", "tag", "release_url", "targets", "guest"].to_set() { return Ok(shape) }
  if (pin.get("schema")?.require(Int) ?? 0) != 1 { return Ok("unsupported schema") }
  if (pin.get("repo")?.require(Str) ?? "") != REPOSITORY { return Ok(f"repo must be {REPOSITORY}") }
  let tag = pin.get("tag")?.require(Str) ?? ""
  if !regex.compile("^release-[0-9a-f]{40}$")?.matches(tag) { return Ok("tag must be a release-<commit> prerelease") }
  let url = pin.get("release_url")?.require(Str) ?? ""
  if !regex.compile("^https?://")?.matches(url) or !url.ends_with("/") { return Ok("release_url must be an http(s) URL ending in /") }
  let targets = match pin.get("targets")?.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Ok("targets must be a non-empty object") }
  }
  if targets.is_empty() { return Ok("targets must be a non-empty object") }
  for pair in targets {
    let triple = pair.key
    let bad = f"target {triple} needs a binary and at most an init asset"
    let entry = match pair.value.require(Map[Any]) {
      Ok(found) => found
      Err(_) => { return Ok(bad) }
    }
    if "binary" not in entry or [key for key in entry.keys() if key not in ["binary", "init"]].len() > 0 { return Ok(bad) }
    for part in entry {
      let found = asset_problem(part.value, [".tar.xz", ".zip"])?
      if found != "" { return Ok(f"target {triple} {part.key}: {found}") }
    }
  }
  let guest = asset_problem(pin.get("guest")?, [".tar.xz", ".tar.gz"])?
  Ok(if guest != "" { "guest: " + guest } else { "" })
}

pure trim_slashes(url: Str) -> Str {
  var trimmed = url
  while trimmed.ends_with("/") { trimmed = trimmed[0..trimmed.count_chars() - 1] }
  trimmed
}

pure triple_for(arch: Str) -> Str {
  match arch {
    "x86_64" => "x86_64-unknown-linux-musl"
    "aarch64" => "aarch64-unknown-linux-musl"
    else => ""
  }
}

proc asset_of(name: Str, value: Any) -> Result[Asset, Error] {
  let entry = value.require(Map[Any])?
  Ok(Asset(name: name, archive: entry.get("archive")?.require(Str)?, sha256: entry.get("sha256")?.require(Str)?))
}

## The pin file the release comes from; USR_CTRS_RELEASE_PIN overrides it as it does for sync.
export proc pin_path(c: prov_sys.Context) -> Result[Path, Error] {
  let configured = env.get_or("USR_CTRS_RELEASE_PIN", "")?
  Ok(if configured == "" { fp"{c.usr}/tools/sync/ctrs.pin.json" } else { Path(configured) })
}

## The pinned release the host's musl target installs, validated by the same pin rules sync uses.
export proc release_for(c: prov_sys.Context) -> Result[Release, Error] {
  pinned(pin_path(c)?, c.arch)
}

## The release the pin at LOCATION gives ARCH's musl target.
export proc pinned(location: Path, arch: Str) -> Result[Release, Error] {
  let value = match json.read(location) {
    Ok(found) => found
    Err(_) => { return Err(prov_sys.ProvisionError.Runtime(f"cannot read the ctrs release pin {location}")) }
  }
  let problem = pin_problem(value)?
  if problem != "" { return Err(prov_sys.ProvisionError.Runtime(f"{location}: {problem}")) }
  let pin = value.require(Map[Any])?
  let tag = pin.get("tag")?.require(Str)?
  let triple = triple_for(arch)
  let targets = pin.get("targets")?.require(Map[Any])?
  let entry = if triple != "" and triple in targets { targets.get(triple)?.require(Map[Any])? } else { {} }
  if triple == "" or entry.keys().to_set() != ["binary", "init"].to_set() {
    let shown = if triple == "" { arch } else { triple }
    return Err(prov_sys.ProvisionError.Runtime(f"{tag} pins no ctrs engine and agent for {shown}"))
  }
  let base = trim_slashes(pin.get("release_url")?.require(Str)?)
  Ok(Release(tag: tag, base: base, triple: triple, assets: [asset_of("ctrs", entry.get("binary")?)?, asset_of("ctrs-init", entry.get("init")?)?]))
}

## The text recorded beside the installed binaries.
export pure record_of(source: Release) -> Str {
  f"{source.tag}:{source.triple}:" + [f"{asset.archive}={asset.sha256}" for asset in source.assets].join(",")
}

pure member_of(file_name: Str) -> Str {
  if file_name.ends_with(".tar.xz") { file_name.byte_slice(0, length: file_name.byte_len() - 7) } else { file_name.byte_slice(0, length: file_name.byte_len() - 4) }
}

## Whether the installed engine is the pinned release, and why not.
export proc binaries_probe(c: prov_sys.Context, source: Release) -> Result[prov_sys.Probe, Error] {
  let dir = prov_sys.at(c, "/usr/local/libexec/ctrs")
  let record = fp"{dir}/release"
  let paths = [fp"{dir}/{asset.name}" for asset in source.assets]
  var installed: List[Path] = []
  for candidate in paths + [record] {
    if prov_sys.present(candidate)? { installed += [candidate] }
  }
  if installed.is_empty() { return Ok(prov_sys.verdict(false, f"{dir} is empty")) }
  for candidate in installed {
    if !prov_sys.is_plain_file(candidate)? {
      return Ok(prov_sys.clash(f"{candidate} exists and is not a regular file; move it aside"))
    }
  }
  if !prov_sys.is_file(record)? { return Ok(prov_sys.clash(f"{dir} was not installed by home; move it aside")) }
  let held = record.read_text()?.trim()
  if held != record_of(source) {
    return Ok(prov_sys.verdict(false, f"{dir} holds {held.split(":")[0]}, not the pinned {source.tag}"))
  }
  let missing = [candidate for candidate in paths if !(prov_sys.is_file(candidate)?)]
  if !missing.is_empty() { return Ok(prov_sys.verdict(false, f"{missing[0]} is missing")) }
  var owned = prov_sys.root_owned(c, dir, 0o755)? and prov_sys.root_owned(c, record, 0o644)?
  for candidate in paths {
    if !prov_sys.root_owned(c, candidate, 0o755)? { owned = false }
  }
  if !owned { return Ok(prov_sys.verdict(false, f"{dir} needs root ownership and modes 755 and 644")) }
  Ok(prov_sys.verdict(true, f"ctrs {source.tag} for {source.triple}"))
}

pure sum_for(sums: Str, file_name: Str) -> Str {
  for line in sums.lines() {
    let fields = line.fields()
    if fields.len() == 2 and fields[1] == file_name { return fields[0] }
  }
  ""
}

pure sums_problem(sums: Str, assets: List[Asset]) -> Str {
  for asset in assets {
    if sum_for(sums, asset.archive) != asset.sha256 { return f"does not list {asset.archive} with the pinned digest" }
  }
  ""
}

proc payload_of(archive_path: Path, member: Str, zipped: Bool) -> Result[Bytes?, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let tree = fp"{scratch.host_path()?}/tree"
  tree.mkdir()?
  let extracted = if zipped {
    archive.extract(archive_path, tree, .Zip, members: [Path(member)], collision: .Replace, links: .Contained, special: .Refuse)
  } else {
    archive.extract(archive_path, tree, .Tar, compression: .Xz, members: [Path(member)], collision: .Replace, links: .Refuse, special: .Refuse)
  }
  match extracted {
    Ok(_) => {}
    Err(_) => { return Ok(null) }
  }
  let found = fp"{tree}/{member}"
  if !prov_sys.is_plain_file(found)? { return Ok(null) }
  Ok(found.read_bytes()?)
}

## Where a release lists the digest of every archive.
export pure sums_url(source: Release) -> Str {
  f"{source.base}/SHA256SUMS"
}

## Where a release serves one archive.
export pure archive_url(source: Release, asset: Asset) -> Str {
  f"{source.base}/{asset.archive}"
}

## Download the pinned engine and agent, verify every digest against SHA256SUMS and the pin, then install them root-owned.
export proc install(c: prov_sys.Context) -> Result[Unit, Error] {
  let source = release_for(c)?
  let sums = sums_url(source)
  let fetched = match sync_fetch.get(sums, MAX_SUMS_BYTES) {
    Ok(response) => response
    Err(failure) => { return Err(prov_sys.ProvisionError.Runtime(f"cannot download {sums}: {failure.message}")) }
  }
  let problem = sums_problem(fetched.body.utf8() ?? "", source.assets)
  if problem != "" { return Err(prov_sys.ProvisionError.Runtime(f"{source.tag}/SHA256SUMS {problem}")) }
  var payloads: List[Bytes] = []
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  for asset in source.assets {
    let archive_path = fp"{scratch.host_path()?}/{asset.archive}"
    match sync_fetch.download_https(archive_url(source, asset), MAX_ARCHIVE_BYTES, archive_path, 600s, 60s) {
      Ok(_) => {}
      Err(failure) => { return Err(prov_sys.ProvisionError.Runtime(f"{asset.archive} download failed: {failure.message}")) }
    }
    let found = hash.digest_file(archive_path, "sha256")?.hex()
    if found != asset.sha256 {
      return Err(prov_sys.ProvisionError.Runtime(f"{asset.archive} has digest {found}, not the pinned {asset.sha256}"))
    }
    let member = member_of(asset.archive)
    let payload = payload_of(archive_path, member, asset.archive.ends_with(".zip"))?
    let content = if let found = payload { found } else {
      return Err(prov_sys.ProvisionError.Runtime(f"{asset.archive} does not contain {member}"))
    }
    payloads += [content]
  }
  let dir = prov_sys.at(c, "/usr/local/libexec/ctrs")
  dir.mkdir(parents: true)?
  prov_sys.chown_root(c, dir)?
  dir.chmod(0o755)?
  # A binary with no record beside it counts as somebody else's. The record names the release only once both are in
  # place, so a run that stops before that leaves one that the next run replaces.
  prov_sys.write_atomic(c, fp"{dir}/release", bytes.from_text(f"unfinished:{source.tag}\n"), 0o644)?
  for i in range(source.assets.len()) {
    prov_sys.write_atomic(c, fp"{dir}/{source.assets[i].name}", payloads[i], 0o755)?
  }
  prov_sys.write_atomic(c, fp"{dir}/release", bytes.from_text(record_of(source) + "\n"), 0o644)?
  print f"home: installed ctrs {source.tag} in {dir}"
  Ok()
}
