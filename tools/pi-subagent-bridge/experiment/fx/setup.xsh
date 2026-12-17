error SetupError = Invalid

type Asset = {asset: Str, sha256: Str, binary_sha256: Str}
type Release = {version: Str, tag: Str, source_revision: Str, targets: Map[Asset]}
type Fixture = {path: Str}

proc verify_binary(binary: Path, expected: Str) -> Result[Unit, Error] {
  if fs.stat(binary, follow_symlinks: false)?.kind != "file" or hash.sha256(binary)?.hex() != expected {
    return Err(SetupError.Invalid(f"FX binary {binary} does not match the qualification pin"))
  }
  Ok()
}

proc install(repo: Path, target: Str) -> Result[Unit, Error] {
  let scratch = fp"{repo}/.work/tmp".resolve()?
  if scratch != fp"{repo}/.work/tmp" {
    return Err(SetupError.Invalid("FX installation must be under usr/.work/tmp"))
  }
  let release = json.read(fp"{repo}/tools/pi-subagent-bridge/experiment/fx/pin.json")?.require(Release)?
  if target not in ["darwin-arm64", "linux-arm64", "linux-x64"] {
    return Err(SetupError.Invalid(f"no pinned FX artifact for {target}"))
  }
  let pin = release.targets.get(target)?
  let tag = release.tag
  if tag != f"release-{release.source_revision}" or
     !regex.compile("^[0-9a-f]{40}$")?.matches(release.source_revision) or
     !pin.asset.starts_with(f"fx-{release.version}-") or !pin.asset.ends_with(".tar.xz") {
    return Err(SetupError.Invalid("invalid pinned FX release tag or asset name"))
  }
  let home = fp"{scratch}/fx-spike/{target}/installed-home"
  for directory in [fp"{scratch}/fx-spike", home.parent(), home, fp"{home}/.local", fp"{home}/.local/bin",
                    fp"{home}/.local/state", fp"{home}/.local/state/dl", fp"{home}/.fx"] {
    if directory.is_symlink() ?? false { return Err(SetupError.Invalid(f"refusing symlinked FX directory {directory}")) }
    directory.mkdir(parents: true)?
  }
  let binary = fp"{home}/.local/bin/fx"
  let receipt = fp"{home}/.local/state/dl/fx"
  if receipt.is_symlink() ?? false { return Err(SetupError.Invalid(f"refusing symlinked FX receipt {receipt}")) }
  let record = f"{tag}:{pin.sha256}"
  let current = (receipt.read_text() ?? "").trim() == record and (binary.exists() ?? false)
  if current { verify_binary(binary, pin.binary_sha256)? }

  let stage = fs.tempdir_in(scratch)?
  defer { stage.close()? }
  let dir = stage.host_path()?
  let feed = fp"{dir}/release.atom"
  let archive_path = fp"{dir}/{pin.asset}"
  let checksum = fp"{dir}/SHA256SUMS"
  let routes = fp"{dir}/urls.json"
  let base = f"https://github.com/laputa-systems/fx/releases"
  let release_base = f"{base}/download/{tag}"
  let url = f"{release_base}/{pin.asset}"
  feed.write(f"<feed><entry><updated>2026-01-02T00:00:00Z</updated><link rel=\"alternate\" href=\"{base}/tag/{tag}\"/></entry></feed>")?
  checksum.write(f"{pin.sha256}  {pin.asset}\n")?
  let library_lock = fp"{repo}/bootstrap/xsh-library.lock".read_text()?
  let library_pin = regex.compile("(?m)^(?:wheel|archive) (https://[^\\s]+) [0-9]+ ([0-9a-f]{64})$")?.captures(library_lock)
  if library_pin.len() != 3 {
    return Err(SetupError.Invalid("xsh-library.lock has no wheel or archive pin"))
  }
  let buildlib_asset = fp"{dir}/buildlib.asset"
  let _ = net.download({url: library_pin[1], dest: buildlib_asset, max_body_bytes: 67108864, fail_status: true})?
  if hash.sha256(buildlib_asset)?.hex() != library_pin[2] {
    return Err(SetupError.Invalid("buildlib asset does not match xsh-library.lock"))
  }
  if !current {
    let _ = net.download({url: url, dest: archive_path, max_body_bytes: 268435456, fail_status: true})?
    if hash.sha256(archive_path)?.hex() != pin.sha256 {
      return Err(SetupError.Invalid(f"FX archive {pin.asset} does not match the qualification pin"))
    }
    let payload = fp"{dir}/payload"
    let stem = pin.asset[0..pin.asset.count_chars() - 7]
    let member = f"{stem}/bin/fx"
    archive.extract(archive_path, payload, .Tar, compression: .Xz, members: [Path(member)], links: .Contained, special: .Refuse)?
    verify_binary(fp"{payload}/{member}", pin.binary_sha256)?
  }
  let fixtures: Map[Fixture] = {}
  routes.write(json.encode(fixtures.set(base + ".atom", Fixture(path: feed.display()))
    .set(f"{release_base}/SHA256SUMS", Fixture(path: checksum.display())).set(url, Fixture(path: archive_path.display())))?)?
  let search = env.get("PATH")?
  let cache = env.get_or("SYNC_XSH_CACHE", fp"{scratch}/fx-xsh-runtime".display())?
  let sync = fp"{repo}/sync"
  let status = process.run(process.command_argv("env", ["env", "-i", f"PATH={search}", f"HOME={home}", f"TARGET={home}",
    f"TMPDIR={dir}", f"SYNC_XSH_CACHE={cache}", f"SYNC_XSH_LIBRARY_ASSET={buildlib_asset}", f"SYNC_XSH_OFFLINE_URLS={routes}", "XSH_PREPARED_CACHE=off", "sh", sync, "tools", "fx"]))?
  if !status.exited_with(0) or receipt.read_text()?.trim() != record {
    return Err(SetupError.Invalid("pinned FX installation was not verified"))
  }
  verify_binary(binary, pin.binary_sha256)?
  print (binary.display())
  Ok()
}

install(Path(args[0]).resolve()?, args[1])?
