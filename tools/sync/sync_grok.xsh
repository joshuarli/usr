##! Install the pinned unified Grok Build release from xAI's feed without running its installer.
##! The pin is grok.pin.json: exact version and per-target SHA-256 digests recorded from the
##! vendor sidecars on 2026-12-24. Downloads are verified against the pin, never against a
##! sidecar fetched at install time, and installs never auto-update: grok.pin.json is the only
##! update path. The vendor Developer ID signature is verified on macOS and preserved, not
##! replaced with an ad-hoc signature. Opt-in only: reachable solely through an explicit
##! `sync tools grok` while the grok switch is on; never a default tool.
use check_graph
use sync_fetch
use sync_inventory
use sync_locked
use sync_ownership

const MAX_BINARY = 1073741824

## One pinned feed object: its file name under the feed and its expected SHA-256.
export type Target = {asset: Str, sha256: Str}
type Pin = {schema: Int, version: Str, feed: Str, codesign_team: Str, targets: Map[Str]}

proc refused(reason: Str) -> Error {
  sync_locked.InstallError.Skip(reason)
}

## The committed Grok Build pin, validated before any download.
export proc pin(root: Path) -> Result[Pin, Error] {
  let location = fp"{root}/tools/sync/grok.pin.json"
  let decoded = match json.read(location) {
    Ok(found) => found
    Err(failure) => { return Err(refused(f"cannot read the Grok pin {location.display()}: {failure.message}")) }
  }
  let p = match decoded.require(Pin) {
    Ok(found) => found
    Err(_) => { return Err(refused("grok.pin.json is not a valid Grok pin")) }
  }
  let valid = p.schema == 1 and regex.compile("^[0-9]+\\.[0-9]+\\.[0-9]+$")?.matches(p.version) and
    p.feed == "https://x.ai/cli/unified" and regex.compile("^[A-Z0-9]{10}$")?.matches(p.codesign_team) and
    p.targets.keys() == ["aarch64-apple-darwin", "aarch64-unknown-linux-musl", "x86_64-apple-darwin", "x86_64-unknown-linux-musl"] and
    [digest for digest in p.targets.values() if !regex.compile("^[0-9a-f]{64}$")?.matches(digest)].len() == 0
  return Err(refused("grok.pin.json does not pin the exact unified stable release for every supported target")) when !valid
  Ok(p)
}

## The pinned feed object for this host's triple.
export proc target(site: sync_locked.Site, p: Pin) -> Result[Target, Error] {
  let platform = match site.triple {
    "aarch64-apple-darwin" => Ok("macos-aarch64")
    "x86_64-apple-darwin" => Ok("macos-x86_64")
    "x86_64-unknown-linux-musl" => Ok("linux-x86_64")
    "aarch64-unknown-linux-musl" => Ok("linux-aarch64")
    else => Err(refused(f"unsupported Grok target {site.triple}"))
  }
  let name = match platform {
    Ok(found) => found
    Err(failure) => { return Err(failure) }
  }
  match p.targets.get(site.triple) {
    Ok(digest) => Ok(Target(asset: f"agent-host-{p.version}-{name}", sha256: digest))
    Err(_) => Err(refused(f"no Grok pin for {site.triple}"))
  }
}

proc foreign(site: sync_locked.Site, location: Path) -> Result[Bool, Error] {
  Ok(sync_locked.lexists(location) and !sync_ownership.owns(site.ownership, "F", location)?)
}

proc binary_current(site: sync_locked.Site, t: Target) -> Result[Bool, Error] {
  let launcher = fp"{site.dest}/grok"
  if !sync_inventory.runnable(launcher) { return Ok(false) }
  Ok(hash.sha256(launcher)?.hex() == t.sha256)
}

## Local-only plan/doctor probe: the installed bytes, runnable bit and state record must agree with the pin.
export proc probe(site: sync_locked.Site, root: Path) -> Result[check_graph.Probe, Error] {
  let launcher = fp"{site.dest}/grok"
  let receipt = fp"{site.state}/grok"
  if foreign(site, launcher)? or foreign(site, receipt)? {
    return Ok(check_graph.Probe(current: false, detail: "foreign Grok launcher or receipt; refusing to replace", conflict: true))
  }
  let p = pin(root)?
  let t = target(site, p)?
  let current = binary_current(site, t)? and sync_locked.state_text(site, "grok") == t.sha256
  Ok(check_graph.Probe(current: current, detail: if current { f"Grok Build {p.version} is current" } else { f"Grok Build {p.version} is not installed or does not match the pin" }, conflict: false))
}

proc signature_ok(staged: Path, team: Str) -> Result[Bool, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let report = fp"{scratch.host_path()?}/codesign.txt"
  let details = process.run(process.command_argv("codesign", ["codesign", "-dv", "--verbose=4", staged.display()],
                                                 env: {PATH: env.get_or("PATH", "")?}, stdin: p"/dev/null", stdout: p"/dev/null", stderr: report, timeout: 30s))?
  let text = report.read_text() ?? ""
  Ok(details.exited_with(0) and f"TeamIdentifier={team}" in text and f"X.AI Corporation ({team})" in text)
}

proc signature_strict(staged: Path) -> Result[Bool, Error] {
  let status = process.run(process.command_argv("codesign", ["codesign", "--verify", "--strict", staged.display()],
                                                env: {PATH: env.get_or("PATH", "")?}, stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null", timeout: 60s))?
  Ok(status.exited_with(0))
}

proc version_smoke(staged: Path, version: Str) -> Result[Bool, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let home = fp"{scratch.host_path()?}/home"
  home.mkdir()?
  let output = fp"{scratch.host_path()?}/version"
  let status = process.run(process.command_argv(staged.display(), [staged.display(), "--version"],
                                                env: {HOME: home.display(), PATH: "/usr/bin:/bin:/usr/sbin:/sbin"},
                                                stdin: p"/dev/null", stdout: output, stderr: p"/dev/null", timeout: 60s))?
  Ok(status.exited_with(0) and f"grok {version} " in (output.read_text() ?? ""))
}

proc undo(launcher: Path, backup: Path?) -> Result[Unit, Error] {
  if let kept = backup { kept.rename(to: launcher, overwrite: true) } else { launcher.remove(missing_ok: true) }
}

proc received(directory: Path) -> Int {
  var largest = 0
  if let Ok(entries) = fs.children(directory) {
    for entry in entries {
      if let Ok(info) = fs.stat(fp"{directory}/{entry.name}", follow_symlinks: false) {
        if info.size > largest { largest = info.size }
      }
    }
  }
  largest
}

## Download `url` to `dest`, whose directory must hold nothing else, and report the MiB received every `interval`.
export proc download_reporting(site: sync_locked.Site, url: Str, dest: Path, interval: Duration = 10s) -> Result[Unit, Error] {
  let control = fs.tempdir()?
  defer { control.close()? }
  let finished = fp"{control.host_path()?}/finished"
  let outcomes = ["fetch", "watch"] |> par-map(jobs: 2) { |role|
    if role == "fetch" {
      let outcome = sync_fetch.download(url, MAX_BINARY, dest)
      finished.write("")?
      outcome
    } else {
      var reported = time.now()
      while !sync_locked.lexists(finished) {
        time.sleep(100ms)
        if time.now() - reported >= interval / 1ms {
          reported = time.now()
          sync_locked.fetching(site, f"{dest.name()}: {received(dest.parent()) / 1048576} MiB received")
        }
      }
      Ok()
    }
  } |> collect()
  outcomes[0]
}

## Download, verify and atomically install the pinned Grok Build binary as ~/.local/bin/grok.
## A failed verification keeps any installed launcher untouched. The previous launcher is
## hard-linked aside before the rename and restored if recording the install fails.
export proc install(site: sync_locked.Site, root: Path) -> Result[sync_locked.Effect, Error] {
  let launcher = fp"{site.dest}/grok"
  let receipt = fp"{site.state}/grok"
  return Err(refused("foreign Grok launcher or receipt; refusing to replace")) when foreign(site, launcher)? or foreign(site, receipt)?
  let p = pin(root)?
  let t = target(site, p)?
  if probe(site, root)?.current {
    sync_locked.current(site, f"grok is current ({p.version})")
    return Ok(sync_locked.Effect(claims: [sync_locked.owned("F", launcher), sync_locked.owned("F", receipt)], removed: [], changed: false))
  }
  sync_locked.fetching(site, f"Downloading {t.asset} ...")
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let downloaded = fp"{scratch.host_path()?}/{t.asset}"
  match download_reporting(site, f"{p.feed}/{t.asset}", downloaded) {
    Ok(_) => {}
    Err(failure) => {
      if sync_inventory.runnable(launcher) {
        sync_locked.warn(site, f"Warning: keeping installed grok ({t.asset} download failed: {failure.message}; will retry next run)")
        return Ok(sync_locked.UNCHANGED)
      }
      return Err(refused(f"{t.asset} download failed: {failure.message}"))
    }
  }
  return Err(refused(f"{t.asset} SHA-256 mismatch against grok.pin.json; refusing to install")) when hash.sha256(downloaded)?.hex() != t.sha256
  let staged = fs.temp_sibling(launcher)?
  let _ = fs.copy_file(downloaded, staged, reflink: "never", mode: 493, overwrite: true)?
  if site.platform == "darwin" and (!signature_strict(staged)? or !signature_ok(staged, p.codesign_team)?) {
    let _ = staged.remove(missing_ok: true)
    return Err(refused("staged Grok binary does not carry a valid X.AI Developer ID signature; refusing to install"))
  }
  if !version_smoke(staged, p.version)? {
    let _ = staged.remove(missing_ok: true)
    return Err(refused("staged Grok binary failed its version smoke against the pin"))
  }
  var backup: Path? = null
  if sync_locked.lexists(launcher) {
    let aside = fs.temp_sibling(fp"{site.dest}/.grok-previous")?
    fs.link(launcher, aside, follow_symlinks: false)?
    backup = aside
  }
  if let Err(failure) = staged.rename(to: launcher, overwrite: true) {
    let _ = staged.remove(missing_ok: true)
    if let kept = backup { let _ = kept.remove(missing_ok: true) }
    return Err(failure)
  }
  let recorded = match sync_locked.write_state(site, "grok", t.sha256) {
    Ok(found) => found
    Err(failure) => {
      if let Err(stuck) = undo(launcher, backup) { sync_locked.warn(site, f"Warning: could not restore {launcher}: {stuck.message}") }
      return Err(failure)
    }
  }
  if let kept = backup { let _ = kept.remove(missing_ok: true) }
  sync_ownership.discard_temporaries(site.dest, "grok")?
  sync_locked.ok(site, f"Installed Grok Build {p.version} ({launcher})")
  Ok(sync_locked.Effect(claims: [sync_locked.owned("F", launcher), recorded], removed: [], changed: true))
}
