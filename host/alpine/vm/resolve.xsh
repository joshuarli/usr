##! Resolve everything the Alpine VM journey's guest consumes into exact artifacts before any guest runs, and stage them for a guest that has no network.
##!
##! An artifact is the URL it came from, its SHA-256 and its size. The resolved manifest lists every artifact; the store keeps
##! each body once, by digest, below `blobs/`, and every manifest below `manifests/`. A manifest is named by its own digest,
##! which checkpoint keys bind, so a changed resolution never reuses an image. Resolution covers:
##! - Alpine packages: the edge main and community indexes are fetched, and apk resolves, against exactly those indexes,
##!   every package the installer, the journey, the package lists and the build scripts (`--packages`) install.
##! - sync: an Alpine root of the guest's architecture is built from those packages, and `sync links`, `sync tools` and
##!   `sync bridge` run in it for the server and desktop profiles, as provisioning runs them, with `SYNC_XSH_RECORD_URLS`:
##!   what sync fetches is recorded, the release feeds and "latest" answers it decides from included. The installers that
##!   download with curl themselves find `OFFLINE_CURL` first, which records the same way, and npm keeps its cache.
##! - Build scripts: the URLs each prints with `--urls`, which name the release it would install.
##! - Pins: the XSH runtime and library the bootstrap locks pin, the ctrs release, and the
##!   Tinyland bundle x86_64 desktops install.
##!
##! A guest gets the artifacts on a read-only disk labelled `STAGED_LABEL`: the packages as an Alpine repository below
##! `alpine/`, the rest below `blobs/`, and the offline map `SYNC_XSH_OFFLINE_URLS` reads, which refuses any URL it lacks.

use guest
use store
use prov_ctrs
use prov_tinyland
use sync_fetch

## Why the journey's inputs could not be resolved or staged. A checkpoint is never keyed on a guess, so the journey stops.
export error ResolveError = Failed(message: Str)

## The manifest format.
export const SCHEMA = 1
## The Alpine repositories below edge that the guest installs from (`host/setup.sh`).
export const REPOSITORIES = ["main", "community"]
## What setup-alpine installs for the journey's answers, in the live system and on the disk, beside the package lists.
export const INSTALLER_PACKAGES = ["alpine-base", "busybox-mdev-openrc", "doas", "dosfstools", "e2fsprogs", "grub-efi", "linux-firmware-none", "linux-stable", "openssl", "sfdisk", "xfsprogs"]
# What only boots the guest, which the Alpine root sync runs in does without.
const BOOT_PACKAGES = ["linux-stable", "linux-firmware-none", "grub-efi"]
## What the journey installs before it provisions, and the root sync is recorded in has: openssl serves `REPLAYED_ORIGIN`, and
## with zstd Claude Code's installer fetches the compressed release, which is what its binary fetches again.
export const JOURNEY_PACKAGES = ["git", "curl", "openssl", "zstd"]
## Package lists every provisioned guest installs, the server's and then the desktop's; the architecture adds its own (`journey.arch_packages`).
export const PACKAGE_LISTS = ["host/alpine/packages.txt", "host/alpine/packages-desktop.txt"]
## What `setup-devd udev` installs for the desktop's udev task (`prov_tasks.xsh`), in place of `MDEV_PACKAGE`.
export const SETUP_DEVD_PACKAGES = ["eudev", "udev-init-scripts", "udev-init-scripts-openrc"]
## The installer's device manager, which the desktop replaces.
export const MDEV_PACKAGE = "busybox-mdev-openrc"
## Build scripts: each prints the packages it installs with `--packages` and the URLs it fetches with `--urls`.
export const BUILD_SCRIPTS = ["host/alpine/build/dwl.sh", "host/alpine/build/ghostty.sh", "host/alpine/build/helium.sh"]
## The script that runs sync inside the Alpine root while its downloads are recorded.
export const RECORD_SCRIPT = "host/alpine/vm/record.sh"
## Where a guest mounts the staged disk.
export const STAGED_MOUNT = "/media/staged"
## The label a guest finds the staged disk by.
export const STAGED_LABEL = "staged"
## The offline map at the root of the staged disk.
export const OFFLINE_MAP = "urls.json"
## The ctrs release pin provisioning installs from.
export const CTRS_PIN = "tools/sync/ctrs.pin.json"
## The curl that third-party installers sync runs find first: it records what they download, or serves it offline.
export const OFFLINE_CURL = "host/alpine/vm/offline-curl.sh"
## The origin a guest serves itself over TLS: Claude Code's official installer has the binary it downloads fetch its release
## again over its own client, which neither the offline map nor the offline curl reaches. It fetches what the installer did.
export const REPLAYED_ORIGIN = "downloads.claude.ai"
## The artifact that holds npm's cache as sync's npm installs left it, a tar of the `npm` directory npm reads offline.
export const NPM_CACHE = "npm:cache"

## One artifact. ETAG and STATUS replay what the origin answered: its ETag header, or a non-2xx status it refused the
## URL with (0 for none). An artifact sync only probed, or that was refused, has no body: SHA256 is empty and SIZE 0.
export type Artifact = {url: Str, sha256: Str, size: Int, etag: Str, status: Int}
## Everything the guest of ARCH consumes. BASIS digests the checkout's files that steer resolution.
export type Manifest = {schema: Int, arch: Str, basis: Str, artifacts: List[Artifact]}
## A manifest and its digest.
export type Resolved = {digest: Str, manifest: Manifest}

pure failed(message: Str) -> Error {
  ResolveError.Failed(message)
}

proc say(message: Str) -> Result[Unit, Error] {
  print f"resolve: {message}"
  Ok()
}

## Where the store keeps bodies.
export pure blobs(cas: Path) -> Path {
  fp"{cas}/blobs"
}

## The address of a package index.
export pure index_url(repository: Str, arch: Str) -> Str {
  f"{guest.MIRROR}/edge/{repository}/{arch}/APKINDEX.tar.gz"
}

## The path below Alpine's mirror of an artifact it serves, or empty text for any other artifact.
export pure mirror_path(url: Str) -> Str {
  let prefix = guest.MIRROR + "/"
  if url.starts_with(prefix) { url[prefix.count_chars()..] } else { "" }
}

## Where the staged disk holds an artifact's body, below its root, or empty text for an artifact without one.
export pure staged_path(artifact: Artifact) -> Str {
  if artifact.sha256 == "" { return "" }
  let below = mirror_path(artifact.url)
  if below != "" { f"alpine/{below}" } else { f"blobs/{artifact.sha256}" }
}

## The offline map a guest reads: every artifact by its URL, with the path of its staged body below MOUNT.
export pure offline_map(manifest: Manifest, mount: Str) -> Map[Map[Any]] {
  var urls: Map[Map[Any]] = {}
  for artifact in manifest.artifacts {
    var entry: Map[Any] = {}
    let below = staged_path(artifact)
    if below != "" { entry["path"] = f"{mount}/{below}" }
    if artifact.etag != "" {
      entry["etag"] = artifact.etag
      let headers: Map[Str] = {ETag: artifact.etag}
      entry["headers"] = headers
    }
    if artifact.status != 0 { entry["status"] = artifact.status }
    urls[artifact.url] = entry
  }
  urls
}

## The artifact that holds npm's recorded cache, when sync's npm installs left one.
export pure npm_cache(manifest: Manifest) -> List[Artifact] {
  [artifact for artifact in manifest.artifacts if artifact.url == NPM_CACHE]
}

## The words of a package list: one package per line, blank lines and `#` comments skipped.
export pure list_words(text: Str) -> List[Str] {
  [line.trim() for line in text.lines() if line.trim() != "" and !line.trim().starts_with("#")]
}

# The worlds apk installs in turn, each solved on its own because a later one replaces packages of an earlier one: the
# installer's, the provisioned server's and the provisioned desktop's, whose udev replaces mdev.
proc worlds(root: Path, arch: Str, arch_list: Str) -> Result[List[List[Str]], Error] {
  let installed = INSTALLER_PACKAGES + JOURNEY_PACKAGES
  let server = installed + listed(root, PACKAGE_LISTS[0])? + listed(root, arch_list)?
  var desktop = [name for name in server if name != MDEV_PACKAGE] + listed(root, PACKAGE_LISTS[1])? + SETUP_DEVD_PACKAGES
  if arch == "x86_64" { desktop += ["foot"] }
  for script in BUILD_SCRIPTS { desktop += script_lines(root, script, arch, "--packages")? }
  Ok([installed, server, desktop])
}

proc listed(root: Path, list: Str) -> Result[List[Str], Error] {
  let file = fp"{root}/{list}"
  if file.exists()? { Ok(list_words(file.read_text()?)) } else { Ok([]) }
}

# The packages of the package lists, which the Alpine root sync runs in gets too.
proc provisioned(root: Path, arch_list: Str) -> Result[List[Str], Error] {
  var names: List[Str] = []
  for list in PACKAGE_LISTS + [arch_list] { names += listed(root, list)? }
  Ok(names + JOURNEY_PACKAGES)
}

proc script_lines(root: Path, script: Str, arch: Str, mode: Str) -> Result[List[Str], Error] {
  let ran = env ({HOME_ARCH: arch}) { run.capture --text sh fp"{root}/{script}" $mode }?
  if !ran.status.ok { return Err(failed(f"{script} {mode} failed: {ran.stderr.trim()}")) }
  Ok([line.trim() for line in ran.stdout.lines() if line.trim() != ""])
}

# Remove TREE, which the Alpine root may have filled with files only its namespace's root may change.
proc wipe(tree: Path) -> Result[Unit, Error] {
  if !tree.exists()? { return Ok() }
  let removed = run.capture --text unshare -r rm -rf $tree?
  if !removed.status.ok { return Err(failed(f"cannot remove {tree}: {removed.stderr.trim()}")) }
  Ok()
}

## Download URLS into the store, several at a time, and say what each one is. A URL whose body KNOWN names, and that
## the store holds, is not downloaded again: pinned files and package files never change.
export proc fetch_all(cas: Path, work: Path, urls: List[Str], known: Map[Str]) -> Result[List[Artifact], Error] {
  let kept = blobs(cas)
  kept.mkdir(parents: true)?
  let dir = fp"{work}/download"
  let _ = dir.remove()
  dir.mkdir(parents: true)?
  var found: List[Artifact] = []
  var pending: List[Str] = []
  var argv: List[Str] = []
  let wanted = urls.to_set().to_list() |> sort
  for url in wanted {
    if url in known {
      match store.checked(kept, known.get(url) ?? "") {
        Ok(blob) => {
          found += [Artifact(url:, sha256: known.get(url) ?? "", size: fs.stat(blob, follow_symlinks: false)?.size, etag: "", status: 0)]
          continue
        }
        Err(_) => {}
      }
    }
    argv += ["-o", fp"{dir}/{pending.len()}".display(), url]
    pending += [url]
  }
  if pending.is_empty() { return Ok(found) }
  let got = run.capture --text curl -sS --fail --location --retry 5 --retry-all-errors --connect-timeout 10 --speed-limit 1024 --speed-time 60 --max-time 1800 --proto "=https" --proto-redir "=https" --parallel --parallel-max 8 --write-out "%{http_code} %{url}\n" @argv?
  if !got.status.ok {
    let refused = [line for line in got.stdout.lines() if !line.starts_with("200 ")]
    return Err(failed(f"cannot download every artifact: {got.stderr.trim()}\n{refused.join("\n")}"))
  }
  for index in range(pending.len()) {
    let part = fp"{dir}/{index}"
    let sha256 = hash.digest_file(part, "sha256")?.hex()
    let size = fs.stat(part, follow_symlinks: false)?.size
    part.rename(to: fp"{kept}/{sha256}", overwrite: true)?
    found += [Artifact(url: pending[index], sha256:, size:, etag: "", status: 0)]
  }
  dir.remove()?
  Ok(found)
}

## The version of each package an index lists, by name.
export proc index_versions(index: Path) -> Result[Map[Str], Error] {
  let text = run.text tar -xzOf $index APKINDEX?
  var versions: Map[Str] = {}
  var name = ""
  for line in text.lines() {
    if line.starts_with("P:") { name = line[2..] }
    if line.starts_with("V:") and name != "" { versions[name] = line[2..] }
    if line == "" { name = "" }
  }
  Ok(versions)
}

## The packages an `apk add --simulate` would install, as NAME-VERSION, from its "(N/M) Installing NAME (VERSION)" lines.
export pure planned(output: Str) -> List[Str] {
  var found: List[Str] = []
  for line in output.lines() {
    let parts = line.split(" Installing ")
    if parts.len() == 2 {
      let words = parts[1].trim().split(" ")
      if words.len() == 2 and words[1].starts_with("(") and words[1].ends_with(")") {
        found += [f"{words[0]}-{words[1][1..words[1].count_chars() - 1]}"]
      }
    }
  }
  found
}

# The apk program: the host's own, or else the static apk of the resolved main index.
proc apk_program(cas: Path, work: Path, arch: Str, main_versions: Map[Str]) -> Result[Str, Error] {
  match process.which("apk") {
    Ok(found) => { return Ok(found.display()) }
    Err(_) => {}
  }
  let version = main_versions.get("apk-tools-static") ?? ""
  if version == "" { return Err(failed("no apk on this host, and the main index lists no apk-tools-static")) }
  let fetched = fetch_all(cas, work, [f"{guest.MIRROR}/edge/main/{arch}/apk-tools-static-{version}.apk"], {})?
  let dir = fp"{work}/apk-static"
  dir.mkdir(parents: true)?
  let unpacked = run.capture --text tar -xzf fp"{blobs(cas)}/{fetched[0].sha256}" -C $dir "sbin/apk.static"?
  if !unpacked.status.ok { return Err(failed(f"cannot unpack apk.static: {unpacked.stderr.trim()}")) }
  Ok(fp"{dir}/sbin/apk.static".display())
}

# The options every apk run takes: the architecture, the staged indexes and the keys that sign them. A host without
# Alpine's keys reads the indexes unverified: the guest verifies every index and package with its installer's keys.
proc apk_options(repo: Path, arch: Str) -> Result[List[Str], Error] {
  var options = ["--arch", arch, "--no-cache"]
  for repository in REPOSITORIES { options += ["--repository", fp"{repo}/edge/{repository}".display()] }
  let keyed = match fs.stat(p"/etc/apk/keys", follow_symlinks: true) { Ok(found) => found.kind == "dir", Err(_) => false }
  if keyed { options += ["--keys-dir", "/etc/apk/keys"] } else { options += ["--allow-untrusted"] }
  Ok(options)
}

# Every package that installing NAMES into an empty root would install, as NAME-VERSION.
proc solve(apk: Str, options: List[Str], work: Path, names: List[Str]) -> Result[List[Str], Error] {
  let root = fp"{work}/solve"
  let _ = root.remove()
  root.mkdir(parents: true)?
  let base = [apk, "--root", root.display()] + options + ["--usermode"]
  let made = run.capture --text @base --initdb add?
  if !made.status.ok { return Err(failed(f"apk cannot start a root to resolve in: {made.stderr.trim()}")) }
  let plan = run.capture --text @base --simulate add @names?
  if !plan.status.ok { return Err(failed(f"apk cannot resolve the journey's packages: {(plan.stdout + plan.stderr).trim()}")) }
  root.remove()?
  let chosen = planned(plan.stdout)
  if chosen.is_empty() { return Err(failed("apk resolved no packages")) }
  Ok(chosen)
}

# The URLs of earlier package downloads whose bodies the store still holds: a package file never changes.
proc known_packages(cas: Path) -> Result[Map[Str], Error] {
  var known: Map[Str] = {}
  let dir = fp"{cas}/manifests"
  if !dir.exists()? { return Ok(known) }
  for entry in fs.children(dir, ordered: true)? {
    if !entry.name.ends_with(".json") { continue }
    match json.read(entry.path) {
      Ok(value) => {
        match value.require(Manifest) {
          Ok(manifest) => {
            for artifact in manifest.artifacts {
              if artifact.url.ends_with(".apk") and artifact.sha256 != "" { known[artifact.url] = artifact.sha256 }
            }
          }
          Err(_) => {}
        }
      }
      Err(_) => {}
    }
  }
  Ok(known)
}

# Run sync in an Alpine root built from the resolved packages, as provisioning runs it, and return what it fetched.
proc record_sync(root: Path, cas: Path, work: Path, arch: Str, apk: Str, options: List[Str], names: List[Str], seeded: List[store.Pin]) -> Result[List[Artifact], Error] {
  let rootfs = fp"{work}/rootfs"
  wipe(rootfs)?
  rootfs.mkdir(parents: true)?
  say(f"building an Alpine root of {names.len()} packages for sync")?
  let built = run.capture --text unshare -r $apk --root $rootfs @options --initdb add @names?
  if !built.status.ok { return Err(failed(f"apk cannot build the Alpine root sync runs in: {(built.stdout + built.stderr).trim()}")) }
  for dir in ["proc", "dev", "record", "seed", "root"] { fp"{rootfs}/{dir}".mkdir(parents: true)? }
  fp"{rootfs}/etc/resolv.conf".write(p"/etc/resolv.conf".read_text()?)?
  let cloned = run.capture --text git clone -q $root fp"{rootfs}/root/usr"?
  if !cloned.status.ok { return Err(failed(f"cannot clone {root}: {cloned.stderr.trim()}")) }
  let curl = fp"{rootfs}/usr/local/bin/curl"
  curl.parent().mkdir(parents: true)?
  fp"{root}/{OFFLINE_CURL}".copy(to: curl)?
  curl.chmod(0o755)?
  for pin in seeded { fp"{blobs(cas)}/{pin.sha256}".copy(to: fp"{rootfs}/seed/{pin.name}")? }
  var environment = ["HOME=/root", "PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "SYNC_XSH_RECORD_URLS=/record", "npm_config_cache=/record/npm",
                     "SYNC_XSH_ASSET=/seed/xsh", "SYNC_XSH_LIBRARY_ASSET=/seed/library.zip"]
  for name in ["GITHUB_TOKEN", "GH_TOKEN"] {
    let value = env.get(name) ?? ""
    if value != "" { environment += [f"{name}={value}"] }
  }
  let enter = "mount -t proc proc \"$1/proc\" && mount --rbind /dev \"$1/dev\" && exec chroot \"$1\" /bin/sh /root/usr/$2 $3"
  say("running sync in the Alpine root, recording what it fetches")?
  let log = fp"{work.display()}.record.log"
  let triple = f"{arch}-unknown-linux-musl"
  let ran = run.capture --text env -i @environment unshare -r -m -p -f sh -c $enter sh $rootfs $RECORD_SCRIPT $triple?
  log.write(ran.stdout + ran.stderr)?
  if !ran.status.ok {
    let text = log.read_text() ?? ""
    let shown = if text.count_chars() > 4000 { text[text.count_chars() - 4000..] } else { text }
    return Err(failed(f"sync failed in the Alpine root (log {log}):\n{shown}{ran.stderr.trim()}"))
  }
  for line in (ran.stdout + ran.stderr).lines() {
    if line.starts_with("record: incomplete:") or line.starts_with("✗ ") { say(f"warning: {line}")? }
  }
  var found: List[Artifact] = []
  let urls = fp"{rootfs}/record/urls"
  if urls.exists()? {
    for entry in fs.children(urls, ordered: true)? {
      let kept = json.read(entry.path)?.require(sync_fetch.Recorded)?
      if kept.sha256 != "" {
        let blob = fp"{rootfs}/record/blobs/{kept.sha256}"
        if hash.digest_file(blob, "sha256")?.hex() != kept.sha256 { return Err(failed(f"the recorded body of {kept.url} does not match its digest")) }
        blob.rename(to: fp"{blobs(cas)}/{kept.sha256}", overwrite: true)?
      }
      found += [Artifact(url: kept.url, sha256: kept.sha256, size: kept.size, etag: kept.etag, status: kept.status)]
    }
  }
  if fp"{rootfs}/record/npm".exists()? {
    let packed = fp"{work}/npm.tar"
    let tarred = run.capture --text tar -C fp"{rootfs}/record" -cf $packed npm?
    if !tarred.status.ok { return Err(failed(f"cannot pack npm's cache: {tarred.stderr.trim()}")) }
    let sha256 = hash.digest_file(packed, "sha256")?.hex()
    let size = fs.stat(packed, follow_symlinks: false)?.size
    packed.rename(to: fp"{blobs(cas)}/{sha256}", overwrite: true)?
    found += [Artifact(url: NPM_CACHE, sha256:, size:, etag: "", status: 0)]
  }
  wipe(rootfs)?
  Ok(found)
}

## Whether this host can resolve for ARCH: sync runs for the guest's architecture, so only a Linux host of it can.
export proc can_resolve(arch: Str) -> Result[Bool, Error] {
  let host = system.uname()?
  Ok(host.sysname == "Linux" and host.machine == arch)
}

## Resolve every input of the journey's guest of ARCH, which must be this host's architecture: sync's choices are recorded
## by running it. BASIS digests the files that steer resolution; ARCH_LIST is the architecture's package list; WORK is scratch,
## and what sync printed is kept beside it in WORK.record.log.
export proc resolve(root: Path, cas: Path, arch: Str, basis: Str, arch_list: Str, work: Path) -> Result[Resolved, Error] {
  if !can_resolve(arch)? {
    let host = system.uname()?
    return Err(failed(f"resolving for {arch} runs sync for {arch}, which needs a Linux {arch} host, not {host.sysname} {host.machine}"))
  }
  wipe(work)?
  work.mkdir(parents: true)?
  let indexes = fetch_all(cas, work, [index_url(repository, arch) for repository in REPOSITORIES], {})?
  let repo = fp"{work}/repo"
  var versions: Map[Map[Str]] = {}
  for repository in REPOSITORIES {
    let index = [found for found in indexes if found.url == index_url(repository, arch)][0]
    let dir = fp"{repo}/edge/{repository}/{arch}"
    dir.mkdir(parents: true)?
    fp"{blobs(cas)}/{index.sha256}".copy(to: fp"{dir}/APKINDEX.tar.gz")?
    versions[repository] = index_versions(fp"{dir}/APKINDEX.tar.gz")?
  }
  let apk = apk_program(cas, work, arch, versions.get("main") ?? {})?
  let options = apk_options(repo, arch)?
  var chosen: List[Str] = []
  var names = 0
  let solved = worlds(root, arch, arch_list)?
  for world in solved {
    chosen += solve(apk, options, work, world.to_set().to_list() |> sort)?
    names += world.len()
  }
  chosen = chosen.to_set().to_list() |> sort
  var package_urls: List[Str] = []
  for item in chosen {
    var located = ""
    for repository in REPOSITORIES {
      let listed = versions.get(repository) ?? {}
      for entry in listed {
        if located == "" and f"{entry.key}-{entry.value}" == item { located = repository }
      }
    }
    if located == "" { return Err(failed(f"apk chose {item}, which neither index lists")) }
    package_urls += [f"{guest.MIRROR}/edge/{located}/{arch}/{item}.apk"]
  }
  say(f"{names} names in {solved.len()} worlds resolve to {package_urls.len()} package files")?
  let packages = fetch_all(cas, work, package_urls, known_packages(cas)?)?
  for artifact in packages {
    fp"{blobs(cas)}/{artifact.sha256}".copy(to: fp"{repo}/{mirror_path(artifact.url)}")?
  }
  let seeded = store.pins(root, arch)?
  let ctrs = prov_ctrs.pinned(fp"{root}/{CTRS_PIN}", arch)?
  var known: Map[Str] = {}
  for pin in seeded { known[pin.url] = pin.sha256 }
  for asset in ctrs.assets { known[prov_ctrs.archive_url(ctrs, asset)] = asset.sha256 }
  if arch == "x86_64" { known[prov_tinyland.bundle_url()] = prov_tinyland.DIGEST }
  let pinned = fetch_all(cas, work, known.keys() + [prov_ctrs.sums_url(ctrs)], known)?
  for artifact in pinned {
    if artifact.url in known and (known.get(artifact.url) ?? "") != artifact.sha256 {
      return Err(failed(f"{artifact.url} has digest {artifact.sha256}, not the pinned {known.get(artifact.url) ?? ""}"))
    }
  }
  var script_urls: List[Str] = []
  for script in BUILD_SCRIPTS { script_urls += script_lines(root, script, arch, "--urls")? }
  let built = fetch_all(cas, work, script_urls, {})?
  let system = [name for name in INSTALLER_PACKAGES if name not in BOOT_PACKAGES]
  let recorded = record_sync(root, cas, work, arch, apk, options, system + provisioned(root, arch_list)?, seeded)?
  var merged: Map[Artifact] = {}
  for artifact in indexes + packages + pinned + built + recorded { merged[artifact.url] = artifact }
  let artifacts = merged.values() |> sort-by { |each| each.url }
  let manifest = Manifest(schema: SCHEMA, arch:, basis:, artifacts:)
  let text = json.encode(manifest)? + "\n"
  let digest = bytes.from_text(text).sha256().hex()
  let dir = fp"{cas}/manifests"
  dir.mkdir(parents: true)?
  fp"{dir}/{arch}-{digest}.json".write_atomic(text)?
  wipe(work)?
  var total = 0
  for artifact in artifacts { total += artifact.size }
  say(f"{artifacts.len()} artifacts, {total / 1048576} MiB: manifest {digest}")?
  Ok(Resolved(digest:, manifest:))
}

## Read the manifest FILE, named ARCH-DIGEST.json, and check that it matches its name and the store holds every body it lists.
export proc load(cas: Path, file: Path) -> Result[Resolved, Error] {
  let text = file.read_text()?
  let digest = bytes.from_text(text).sha256().hex()
  let manifest = json.decode(text)?.require(Manifest)?
  if file.name() != f"{manifest.arch}-{digest}.json" { return Err(failed(f"{file} does not match its digest {digest}")) }
  if manifest.schema != SCHEMA { return Err(failed(f"{file} has schema {manifest.schema}, not {SCHEMA}")) }
  for artifact in manifest.artifacts {
    if artifact.sha256 != "" {
      let blob = fp"{blobs(cas)}/{artifact.sha256}"
      if !blob.exists()? or fs.stat(blob, follow_symlinks: false)?.size != artifact.size {
        return Err(failed(f"{cas} does not hold the body of {artifact.url}"))
      }
    }
  }
  Ok(Resolved(digest:, manifest:))
}

## The newest manifest resolved for ARCH from BASIS that the store holds whole, or null.
export proc newest(cas: Path, arch: Str, basis: Str) -> Result[Resolved?, Error] {
  let dir = fp"{cas}/manifests"
  if !dir.exists()? { return Ok(null) }
  var best: Resolved? = null
  var best_ns = -1
  for entry in fs.children(dir, ordered: true)? {
    if !entry.name.starts_with(f"{arch}-") or !entry.name.ends_with(".json") { continue }
    let ns = fs.stat(entry.path, follow_symlinks: false)?.mtime_ns
    if ns <= best_ns { continue }
    match load(cas, entry.path) {
      Ok(found) => {
        if found.manifest.basis == basis {
          best = found
          best_ns = ns
        }
      }
      Err(_) => {}
    }
  }
  Ok(best)
}

## Build the staged disk a guest gets at OUT: each body checked against its digest and placed at `staged_path`, and the
## offline map at the root, with paths below `STAGED_MOUNT`. WORK is scratch.
export proc stage(cas: Path, resolved: Resolved, work: Path, out: Path) -> Result[Unit, Error] {
  let tree = fp"{work}/staged"
  let _ = tree.remove()
  tree.mkdir(parents: true)?
  var total = 0
  for artifact in resolved.manifest.artifacts {
    let below = staged_path(artifact)
    if below == "" { continue }
    let target = fp"{tree}/{below}"
    if target.exists()? { continue }
    let blob = store.checked(blobs(cas), artifact.sha256)?
    target.parent().mkdir(parents: true)?
    let _ = fs.copy_file(blob, target, reflink: "auto")?
    target.chmod(0o644)?
    total += artifact.size
  }
  fp"{tree}/{OFFLINE_MAP}".write(json.encode(offline_map(resolved.manifest, STAGED_MOUNT))?)?
  let part = fp"{out.display()}.part"
  let _ = part.remove()
  let kib = total / 1024 * 11 / 10 + 65536
  let search = f"{env.get("PATH") ?? ""}:/usr/sbin:/sbin:/opt/homebrew/opt/e2fsprogs/sbin"
  let made = env ({PATH: search}) { run.capture --text mke2fs -q -F -t ext4 -O "^has_journal" -m 0 -L $STAGED_LABEL -E "root_owner=0:0" -d $tree $part f"{kib}k" }?
  if !made.status.ok { return Err(failed(f"mke2fs cannot build the staged disk: {made.stderr.trim()}")) }
  part.rename(to: out, overwrite: true)?
  tree.remove()?
  say(f"staged {total / 1048576} MiB for the guest in {out}")
}

## What a prune of the store kept and removed.
export type Pruned = {manifests: Int, removed_manifests: Int, removed_blobs: Int}

type Listed = {path: Path, arch: Str, digest: Str, ns: Int}

## Keep the KEEP newest manifests of each architecture and those HELD names by digest, and remove every other manifest and
## every body no kept manifest lists. A body written in the last hour is kept: a resolution may still be writing its manifest.
export proc prune(cas: Path, keep: Int, held: List[Str]) -> Result[Pruned, Error] {
  let dir = fp"{cas}/manifests"
  if !dir.exists()? { return Ok(Pruned(manifests: 0, removed_manifests: 0, removed_blobs: 0)) }
  var listed: List[Listed] = []
  for entry in fs.children(dir, ordered: true)? {
    let parts = entry.name.split("-")
    if !entry.name.ends_with(".json") or parts.len() != 2 { continue }
    listed += [Listed(path: entry.path, arch: parts[0], digest: parts[1].split(".")[0], ns: fs.stat(entry.path, follow_symlinks: false)?.mtime_ns)]
  }
  var kept: List[Path] = []
  var removed_manifests = 0
  for arch in [item.arch for item in listed].to_set().to_list() {
    let ordered = [item for item in listed if item.arch == arch] |> sort-by { |each| 0 - each.ns }
    for index in range(ordered.len()) {
      let is_held = ordered[index].digest in held
      if index < keep or is_held {
        kept += [ordered[index].path]
      } else {
        ordered[index].path.remove()?
        removed_manifests += 1
      }
    }
  }
  var wanted: Map[Bool] = {}
  for path in kept {
    match json.read(path) {
      Ok(value) => {
        match value.require(Manifest) {
          Ok(manifest) => { for artifact in manifest.artifacts { wanted[artifact.sha256] = true } }
          Err(_) => {}
        }
      }
      Err(_) => {}
    }
  }
  var removed_blobs = 0
  let kept_blobs = blobs(cas)
  if kept_blobs.exists()? {
    let recent = time.now() * 1000000 - 3600000000000
    for entry in fs.children(kept_blobs, ordered: true)? {
      if entry.name in wanted or fs.stat(entry.path, follow_symlinks: false)?.mtime_ns > recent { continue }
      entry.path.remove()?
      removed_blobs += 1
    }
  }
  Ok(Pruned(manifests: kept.len(), removed_manifests:, removed_blobs:))
}
