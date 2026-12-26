##! Offline contract for the pinned Grok Build installer: pin validation, target mapping, and install journeys over a served fake asset.
use sync_grok
use sync_locked
use sync_tools
use xsh_prepared as xp

const VERSION = "2.0.25"
const LINUX = "x86_64-unknown-linux-musl"
const FAKE = "#!/bin/sh\necho \"grok 2.0.25 (fake) [unified]\"\n"
const OTHER_DIGEST = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

proc write_pin(root: Path, linux_digest: Str) -> Result[Unit, Error] {
  let directory = fp"{root}/tools/sync"
  directory.mkdir(parents: true)?
  fp"{directory}/grok.pin.json".write(json.encode({
    schema: 1, version: VERSION, feed: "https://x.ai/cli/unified", codesign_team: "5Y6N3AJ54S",
    targets: {
      "aarch64-apple-darwin": OTHER_DIGEST,
      "aarch64-unknown-linux-musl": OTHER_DIGEST,
      "x86_64-apple-darwin": OTHER_DIGEST,
      "x86_64-unknown-linux-musl": linux_digest,
    },
  })? + "\n")?
  Ok(())
}

proc site_for(home: Path, triple: Str) -> Result[sync_locked.Site, Error] {
  let site = sync_locked.site(home, fp"{home}/tools.lock", triple, fp"{home}/.local/state/sync/ownership")?
  site.ownership.parent().mkdir(parents: true)?
  Ok(site)
}

proc apply_grok(site: sync_locked.Site, root: Path, offline_map: Path?) -> Result[Unit, Error] {
  if let map = offline_map {
    let scoped = env ({SYNC_XSH_OFFLINE_URLS: map.display()}) { sync_tools.apply(site, root, site.ownership, "grok") }?
    return scoped
  }
  sync_tools.apply(site, root, site.ownership, "grok")
}

proc journey() -> Result[Unit, Error] {
  let tmp = fs.tempdir()?
  defer { tmp.close()? }
  let root = tmp.host_path()?
  let repo = fp"{root}/repo"
  write_pin(repo, "cafe")?
  xp.expect(sync_grok.pin(repo) is Err(_), "accepted malformed pin digest")?
  let digest = bytes.from_text(FAKE).sha256().hex()
  write_pin(repo, digest)?
  let loaded = sync_grok.pin(repo)?
  xp.same("pin version", loaded.version, VERSION)?

  let home = fp"{root}/home"
  home.mkdir(parents: true)?
  let site = site_for(home, LINUX)?
  let target = sync_grok.target(site, loaded)?
  xp.same("linux asset", target.asset, f"agent-host-{VERSION}-linux-x86_64")?
  xp.same("linux digest", target.sha256, digest)?
  let alien = site_for(home, "riscv64-unknown-linux-musl")?
  xp.expect(sync_grok.target(alien, loaded) is Err(_), "accepted unsupported target")?
  let mac = site_for(home, "aarch64-apple-darwin")?
  xp.same("mac asset", sync_grok.target(mac, loaded)?.asset, f"agent-host-{VERSION}-macos-aarch64")?

  let asset = fp"{root}/agent-host-{VERSION}-linux-x86_64"
  asset.write(FAKE)?
  let url = f"https://x.ai/cli/unified/agent-host-{VERSION}-linux-x86_64"
  let offline_map = fp"{root}/offline.json"
  let served: Map[Any] = {}
  offline_map.write(json.encode(served.set(url, {path: asset.display()}))?)

  apply_grok(site, repo, offline_map)?
  let launcher = fp"{site.dest}/grok"
  xp.expect(sync_tools.probe(site, repo, "grok")?.current, "installed grok does not probe current")?
  xp.same("state record", sync_locked.state_text(site, "grok"), digest)?
  xp.same("launcher bytes", launcher.read_text()?, FAKE)?

  apply_grok(site, repo, offline_map)?
  xp.same("idempotent bytes", launcher.read_text()?, FAKE)?

  write_pin(repo, OTHER_DIGEST)?
  offline_map.write(json.encode({})?)
  apply_grok(site, repo, offline_map)?
  xp.same("kept bytes after download failure", launcher.read_text()?, FAKE)?

  let corrupt = fp"{root}/corrupt"
  corrupt.write(FAKE + "# corrupted\n")?
  offline_map.write(json.encode(served.set(url, {path: corrupt.display()}))?)
  xp.expect(apply_grok(site, repo, offline_map) is Err(_), "a corrupt upgrade was accepted")?
  xp.same("kept bytes after a corrupt upgrade", launcher.read_text()?, FAKE)?

  write_pin(repo, bytes.from_text(FAKE + "# corrupted\n").sha256().hex())?
  fp"{site.state}/grok".remove()?
  site.state.remove()?
  site.state.write("not a directory")?
  xp.expect(apply_grok(site, repo, offline_map) is Err(_), "an unrecordable install succeeded")?
  xp.same("launcher rolled back", launcher.read_text()?, FAKE)?
  xp.same("no staged or backup files left", [entry.name for entry in fs.children(site.dest)?].join(","), "grok")?
  Ok(())
}

proc unsigned_on_macos() -> Result[Unit, Error] {
  let tmp = fs.tempdir()?
  defer { tmp.close()? }
  let root = tmp.host_path()?
  let repo = fp"{root}/repo"
  write_pin(repo, OTHER_DIGEST)?
  let pinned = fp"{repo}/tools/sync/grok.pin.json"
  pinned.write(pinned.read_text()?.replace(OTHER_DIGEST, with: bytes.from_text(FAKE).sha256().hex()))?
  let asset = fp"{root}/asset"
  asset.write(FAKE)?
  let offline_map = fp"{root}/offline.json"
  let served: Map[Any] = {}
  offline_map.write(json.encode(served.set(f"https://x.ai/cli/unified/agent-host-{VERSION}-macos-aarch64", {path: asset.display()}))?)
  let home = fp"{root}/home"
  home.mkdir()?
  let site = site_for(home, "aarch64-apple-darwin")?
  xp.expect(apply_grok(site, repo, offline_map) is Err(_), "installed a macOS binary without xAI's signature")?
  xp.expect(fs.stat(fp"{site.dest}/grok", follow_symlinks: false) is Err(_), "an unsigned binary was left in place")
}

proc mismatch_and_foreign() -> Result[Unit, Error] {
  let tmp = fs.tempdir()?
  defer { tmp.close()? }
  let root = tmp.host_path()?
  let digest = bytes.from_text(FAKE).sha256().hex()
  let asset = fp"{root}/asset"
  asset.write(FAKE)?
  let url = f"https://x.ai/cli/unified/agent-host-{VERSION}-linux-x86_64"
  let offline_map = fp"{root}/offline.json"
  let served: Map[Any] = {}
  offline_map.write(json.encode(served.set(url, {path: asset.display()}))?)

  let repo = fp"{root}/repo-mismatch"
  write_pin(repo, OTHER_DIGEST)?
  let home = fp"{root}/home-mismatch"
  home.mkdir(parents: true)?
  let site = site_for(home, LINUX)?
  xp.expect(apply_grok(site, repo, offline_map) is Err(_), "installed bytes that mismatch the pin")?
  xp.expect(fs.stat(fp"{site.dest}/grok", follow_symlinks: false) is Err(_), "mismatched bytes were installed")?

  let repo2 = fp"{root}/repo-foreign"
  write_pin(repo2, digest)?
  let home2 = fp"{root}/home-foreign"
  home2.mkdir(parents: true)?
  let site2 = site_for(home2, LINUX)?
  fp"{site2.dest}".mkdir(parents: true)?
  fp"{site2.dest}/grok".write("#!/bin/sh\necho foreign\n")?
  let probe = sync_tools.probe(site2, repo2, "grok")?
  xp.expect(probe.conflict, "foreign launcher does not conflict")?
  xp.expect(apply_grok(site2, repo2, offline_map) is Err(_), "foreign launcher was replaced")?
  xp.expect(fp"{site2.dest}/grok".read_text()? == "#!/bin/sh\necho foreign\n", "foreign launcher mutated")?
  Ok(())
}

proc served_slowly() -> Result[Unit, Error] {
  let tmp = fs.tempdir()?
  defer { tmp.close()? }
  let root = tmp.host_path()?
  let listener = net.listen("127.0.0.1", 0)?
  defer { let _ = listener.close() }
  let directory = fp"{root}/download"
  directory.mkdir()?
  let dest = fp"{directory}/asset"
  let printed = fp"{root}/printed"
  let exe = xp.runtime()?.exe
  let argv = [exe, f"{xp.source()?}/test_xsh_tools_grok.xsh", "--", f"http://127.0.0.1:{listener.port}/asset", dest.display()]
  let child = spawn process.command_argv(exe, argv, env: {SYNC_XSH_OFFLINE_URLS: "", DL_COLOR: "never"}, stdin: p"/dev/null", stdout: printed, stderr: fp"{root}/err")?
  let connection = listener.accept(timeout: 20s)?
  let _ = connection.recv(65536, timeout: 10s)?
  let half = "x".repeat(2097152)?
  connection.send(bytes.from_text(f"HTTP/1.1 200 OK\r\nContent-Length: {half.byte_len() * 2}\r\nConnection: close\r\n\r\n{half}"), timeout: 10s)?
  let deadline = time.now() + 20000
  while "asset: 2 MiB received" not in (printed.read_text() ?? "") and time.now() < deadline { time.sleep(50ms) }
  xp.has("progress before the body ends", printed.read_text()?, "asset: 2 MiB received")?
  connection.send(bytes.from_text(half), timeout: 10s)?
  connection.close()?
  let done = process.wait_timeout([child], 20s)?
  xp.expect(done != null, "the download did not end with its body")?
  xp.same_int("downloaded size", fs.stat(dest)?.size, half.byte_len() * 2)
}

if args.len() == 2 {
  let site = sync_locked.site(p".", p"lock", LINUX, p"ownership")?
  sync_grok.download_reporting(site, args[0], Path(args[1]), interval: 200ms)?
  exit 0
}

served_slowly()?
journey()?
mismatch_and_foreign()?
unsigned_on_macos()?
print "Grok pinned installer fixtures passed"
