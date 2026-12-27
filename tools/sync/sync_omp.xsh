##! Install an exact OMP release from Stencil's signed manifest without running its installer.
use check_graph
use sync_fetch
use sync_inventory
use sync_locked
use sync_ownership

const BASE = "https://build.stencil.so"
const MAX_BINARY = 536870912
type Pin = {schema: Int, version: Str, source: Str}
type Target = {id: Str, name: Str}
## The bytes and digest attested by the signed manifest.
export type Asset = {sha256: Str, size: Int}

proc refused(reason: Str) -> Error {
  sync_locked.InstallError.Skip(reason)
}

proc pin(root: Path) -> Result[Pin, Error] {
  let p = json.read(fp"{root}/tools/sync/omp.pin.json")?.require(Pin)?
  return Err(refused("invalid OMP release pin")) when p.schema != 1 or !regex.compile("^[0-9]+\\.[0-9]+\\.[0-9]+$")?.matches(p.version) or !regex.compile("^can1357/oh-my-pi@[0-9a-f]{40}$")?.matches(p.source)
  Ok(p)
}

proc target(site: sync_locked.Site) -> Result[Target, Error] {
  match site.triple {
    "aarch64-apple-darwin" => Ok(Target(id: "macos-arm64", name: "omp-darwin-arm64"))
    "aarch64-unknown-linux-musl" => Ok(Target(id: "linux-musl-arm64", name: "omp-linux-musl-arm64"))
    "x86_64-unknown-linux-musl" => Ok(Target(id: "linux-musl-x86_64", name: "omp-linux-musl-x64"))
    else => Err(refused(f"unsupported OMP target {site.triple}"))
  }
}

proc regular(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: false) {
    Ok(stat) => stat.kind == "file"
    Err(_) => false
  }
}

proc real_directory(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: false) {
    Ok(stat) => stat.kind == "dir"
    Err(_) => false
  }
}

proc signature(root: Path, directory: Path) -> Result[Unit, Error] {
  let manifest = fp"{directory}/manifest"
  let sig = fp"{directory}/signature"
  return Err(refused("missing OMP signed manifest")) when !regular(manifest) or !regular(sig)
  return Err(refused("oversized OMP manifest or signature")) when fs.stat(manifest)?.size > 65536 or fs.stat(sig)?.size > 1024
  let temp = fs.tempdir()?
  defer { temp.close()? }
  let message = fp"{temp.host_path()?}/message"
  message.write(bytes.concat([bytes.from_text("stencil.build-manifest.v1\n"), manifest.read_bytes()?]))?
  let key = fp"{root}/tools/sync/omp-release-key.pem"
  let argv = ["openssl", "dgst", "-sha256", "-verify", key.display(), "-signature", sig.display(), message.display()]
  let status = process.run(process.command_argv("openssl", argv, stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null", timeout: 10s))?
  return Err(refused("cannot start openssl to verify the OMP manifest signature")) when status.kind == "exec"
  return Err(refused("OMP manifest signature did not verify")) when !status.exited_with(0)
  Ok()
}

## Parse the authenticated manifest, binding the pin, target, name, size and digest.
export proc manifest_asset(body: Str, version: Str, source: Str, target_id: Str, name: Str) -> Result[Asset, Error] {
  var fields: Map[Str] = {}
  var asset: Asset? = null
  for line in body.lines() {
    let words = line.words()
    if words.len() == 0 { continue }
    let key = words[0]
    if key in ["product", "version", "channel", "source"] {
      return Err(refused("duplicate or malformed OMP manifest field")) when key in fields or words.len() != 2
      fields = fields.set(key, words[1])
    } else if key == "file" {
      return Err(refused("malformed OMP manifest file row")) when words.len() != 5
      if words[3] == target_id and words[4] == name {
        return Err(refused("duplicate OMP target in manifest")) when asset != null
        let size = words[2].parse_int()?
        return Err(refused("invalid OMP signed asset")) when size <= 0 or size > MAX_BINARY or !regex.compile("^[0-9a-f]{64}$")?.matches(words[1])
        asset = Asset(sha256: words[1], size: size)
      }
    }
  }
  return Err(refused("OMP signed manifest does not match the pinned stable release")) when (fields.get("product") ?? "") != "omp" or (fields.get("channel") ?? "") != "stable" or (fields.get("version") ?? "") != version or (fields.get("source") ?? "") != source
  if let found = asset { return Ok(found) }
  Err(refused("OMP signed manifest has no matching target"))
}

proc signed_asset(root: Path, directory: Path, p: Pin, t: Target) -> Result[Asset, Error] {
  signature(root, directory)?
  manifest_asset(fp"{directory}/manifest".read_text()?, p.version, p.source, t.id, t.name)
}

proc binary_ok(binary: Path, asset: Asset) -> Result[Bool, Error] {
  if !regular(binary) or !sync_inventory.runnable(binary) { return Ok(false) }
  Ok(fs.stat(binary)?.size == asset.size and hash.sha256(binary)?.hex() == asset.sha256)
}

proc generation(site: sync_locked.Site, root: Path, p: Pin, t: Target) -> Result[Path, Error] {
  let policy = hash.sha256(fp"{root}/tools/sync/omp-config.yml")?.hex()
  let launch = hash.sha256(fp"{root}/tools/sync/omp-launch.sh")?.hex()
  let identity = hash.sha256(bytes.from_text(p.source + "\n" + policy + "\n" + launch)).hex()
  Ok(fp"{site.data}/omp-native/releases/{p.version}-{t.id}-{identity}")
}

proc verify(root: Path, directory: Path, p: Pin, t: Target) -> Result[Bool, Error] {
  if !real_directory(directory) { return Ok(false) }
  for name in ["omp", "launch", "config.yml"] {
    if !regular(fp"{directory}/{name}") { return Ok(false) }
  }
  let asset = signed_asset(root, directory, p, t)?
  Ok(binary_ok(fp"{directory}/omp", asset)? and sync_inventory.runnable(fp"{directory}/launch") and
     hash.sha256(fp"{directory}/config.yml")?.hex() == hash.sha256(fp"{root}/tools/sync/omp-config.yml")?.hex() and
     hash.sha256(fp"{directory}/launch")?.hex() == hash.sha256(fp"{root}/tools/sync/omp-launch.sh")?.hex())
}

proc foreign(site: sync_locked.Site, location: Path) -> Result[Bool, Error] {
  Ok(sync_locked.lexists(location) and !sync_ownership.owns(site.ownership, "F", location)?)
}

## Local-only plan/doctor: the selected launcher, receipt, policy and signed bytes must agree.
export proc probe(site: sync_locked.Site, root: Path) -> Result[check_graph.Probe, Error] {
  let launcher = fp"{site.dest}/omp"
  let receipt = fp"{site.state}/omp"
  if foreign(site, launcher)? or foreign(site, receipt)? {
    return Ok(check_graph.Probe(current: false, detail: "foreign OMP launcher or receipt; refusing to replace", conflict: true))
  }
  let p = pin(root)?
  let t = target(site)?
  let directory = generation(site, root, p, t)?
  let wanted = f"OMP {p.version} needs verified installation"
  let selected = sync_locked.link_text(launcher) == fp"{directory}/launch".display() and sync_locked.state_text(site, "omp") == directory.basename()
  if !selected { return Ok(check_graph.Probe(current: false, detail: wanted, conflict: false)) }
  match verify(root, directory, p, t) {
    Ok(verified) => Ok(check_graph.Probe(current: verified, detail: if verified { f"OMP {p.version} is current" } else { wanted }, conflict: false))
    Err(failure) => Ok(check_graph.Probe(current: false, detail: f"{wanted}: {failure.message}", conflict: false))
  }
}

proc stage(site: sync_locked.Site, root: Path, p: Pin, t: Target, final: Path) -> Result[Unit, Error] {
  let temp = fs.tempdir_in(final.parent())?
  defer { temp.close()? }
  let staging = fp"{temp.host_path()?}/payload"
  staging.mkdir()?
  let manifest_base = f"{BASE}/web/omp/{p.version}/omp-build-manifest.txt"
  sync_locked.fetching(site, f"Downloading signed OMP {p.version} ({t.id}) ...")
  sync_fetch.download_https(manifest_base, 65536, fp"{staging}/manifest", 60s, 20s)?
  sync_fetch.download_https(manifest_base + ".sig", 1024, fp"{staging}/signature", 60s, 20s)?
  let asset = signed_asset(root, staging, p, t)?
  let api = f"{BASE}/api/products/omp/versions/{p.version}/{t.id}"
  let metadata = fp"{temp.host_path()?}/build.json"
  sync_fetch.download_https(api, 262144, metadata, 60s, 20s)?
  let answer = json.read(metadata)?.require(Map[Any])?
  let file = answer.get("file")?.require(Map[Any])?
  let url = answer.get("download")?.require(Str)?
  return Err(refused("OMP build service returned an unexpected file or URL")) when file.get("name")?.require(Str)? != t.name or !url.starts_with("https://")
  let binary = fp"{staging}/omp"
  sync_fetch.download_https(url, asset.size, binary, 600s, 30s)?
  binary.chmod(493)?
  return Err(refused("OMP binary does not match signed size and SHA-256")) when !binary_ok(binary, asset)?
  let _ = fs.copy_file(fp"{root}/tools/sync/omp-config.yml", fp"{staging}/config.yml")?
  let _ = fs.copy_file(fp"{root}/tools/sync/omp-launch.sh", fp"{staging}/launch")?
  fp"{staging}/launch".chmod(493)?
  let scratch = fp"{temp.host_path()?}/home"
  scratch.mkdir()?
  let output = fp"{temp.host_path()?}/version"
  let status = process.run(process.command_argv(binary.display(), [binary.display(), "--version"], env: {HOME: scratch.display()}, stdin: p"/dev/null", stdout: output, stderr: p"/dev/null", timeout: 30s))?
  return Err(refused("OMP staged binary failed its version smoke; check musl libgcc/libstdc++ prerequisites")) when !status.exited_with(0) or p.version not in (output.read_text() ?? "")
  sync_locked.intend(site, [sync_locked.owned("D", final)])?
  staging.rename(to: final, overwrite: false)?
}

## Activate only a verified generation. Prior generations and native auth/session data stay untouched.
export proc install(site: sync_locked.Site, root: Path) -> Result[sync_locked.Effect, Error] {
  let launcher = fp"{site.dest}/omp"
  let receipt = fp"{site.state}/omp"
  return Err(refused("foreign OMP launcher or receipt; refusing to replace")) when foreign(site, launcher)? or foreign(site, receipt)?
  let p = pin(root)?
  let t = target(site)?
  let final = generation(site, root, p, t)?
  let claims = [sync_locked.owned("D", final), sync_locked.owned("F", launcher), sync_locked.owned("F", receipt)]
  if probe(site, root)?.current { return Ok(sync_locked.Effect(claims: claims, removed: [], changed: false)) }
  let directories = sync_locked.claim_dirs(site, final.parent())?
  final.parent().mkdir(parents: true)?
  if sync_locked.lexists(final) {
    return Err(refused("existing OMP generation is not owned and verified; refusing to overwrite")) when !sync_ownership.owns(site.ownership, "D", final)? or !verify(root, final, p, t)?
  } else {
    stage(site, root, p, t, final)?
  }
  sync_locked.link_claimed(site, launcher, fp"{final}/launch".display())?
  let _ = sync_locked.write_state(site, "omp", final.basename())?
  sync_locked.ok(site, f"Installed OMP {p.version} ({t.id})")
  Ok(sync_locked.Effect(claims: directories + claims, removed: [], changed: true))
}
