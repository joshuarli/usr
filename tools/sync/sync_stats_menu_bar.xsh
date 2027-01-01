##! Install the Stats menu-bar viewer (`stats-menu-bar`) on Apple Silicon macOS hosts,
##! as a pinned, checksummed release asset of joshuarli/stats, plus its LaunchAgent.

use sync_fetch
use sync_locked
use sync_release

const REPOSITORY = "joshuarli/stats"
const TOOL = "stats-menu-bar"
const LABEL = "xyz.17166969.stats-menu-bar"
const MAX_BODY = 4294967296
const MAX_TEXT = 16777216

## Whether this module installs a tool: the menu-bar viewer is macOS-only.
export pure supported(platform: Str, tool: Str) -> Bool {
  platform == "darwin" and tool == TOOL
}

pure agent_path(site: sync_locked.Site) -> Path {
  fp"{site.home}/Library/LaunchAgents/{LABEL}.plist"
}

proc domain() -> Result[Str, Error> {
  Ok(f"gui/{unix.id()?.uid}")
}

proc launchctl_program() -> Result[Str, Error> {
  let configured = env.get_or("STATS_MENU_BAR_LAUNCHCTL", "")?
  Ok(if configured == "" { "/bin/launchctl" } else { configured })
}

proc launchctl_ok(arguments: List[Str]) -> Result[Bool, Error> {
  let program = launchctl_program()?
  match process.capture(process.command_argv(program, [program] + arguments)) {
    Ok(found) => Ok(found.status.ok)
    Err(_) => Ok(false)
  }
}

proc agent_loaded() -> Result[Bool, Error> {
  Ok(launchctl_ok(["print", f"{domain()?}/{LABEL}"])?)
}

## Unload the LaunchAgent when it is loaded; a not-loaded agent is already gone.
export proc unload(site: sync_locked.Site) -> Result[Unit, Error> {
  if agent_loaded()? {
    let program = launchctl_program()?
    let dom = domain()?
    let status = process.capture(process.command_argv(program, [program, "bootout", f"{dom}/{LABEL}"]))?
    return Ok(()) when status.status.ok
    return Err(sync_locked.skip(site, TOOL, f"launchctl bootout failed: {status.stderr.decode_lossy().trim()}"))
  }
  Ok(())
}

proc load_agent(site: sync_locked.Site) -> Result[Unit, Error> {
  let plist = agent_path(site)
  if agent_loaded()? {
    let _ = launchctl_ok(["bootout", f"{domain()?}/{LABEL}"])?
  }
  let program = launchctl_program()?
  let dom = domain()?
  let status = process.capture(process.command_argv(program, [program, "bootstrap", f"{dom}", plist.display()]))?
  return Ok(()) when status.status.ok
  Err(sync_locked.skip(site, TOOL, f"launchctl bootstrap failed: {status.stderr.decode_lossy().trim()}"))
}

proc pin_asset(site: sync_locked.Site) -> Result[sync_locked.PinnedAsset, Error> {
  let held = if let found = sync_locked.pinned_release(site, TOOL)? { found } else {
    return Err(sync_locked.skip(site, TOOL, f"build.pin.json pins no {TOOL} release"))
  }
  return Err(sync_locked.skip(site, TOOL, f"build.pin.json pins {TOOL} to {held.repository}, not {REPOSITORY}")) when held.repository != REPOSITORY
  match held.assets.get(site.triple) {
    Ok(found) => Ok(found)
    Err(_) => Err(sync_locked.skip(site, TOOL, f"build.pin.json pins no {site.triple} asset for {TOOL}"))
  }
}

proc sums_match(site: sync_locked.Site, held: sync_locked.PinnedRelease, asset: sync_locked.PinnedAsset) -> Result[Unit, Error> {
  let url = f"https://github.com/{REPOSITORY}/releases/download/{held.tag}/SHA256SUMS"
  let sums = match sync_fetch.get(url, MAX_TEXT) {
    Ok(response) => response.body.utf8() ?? ""
    Err(failure) => { return Err(sync_locked.skip(site, TOOL, f"SHA256SUMS download failed: {failure.message}")) }
  }
  let listed = sync_release.sums_for(sums, asset.name)
  return Ok(()) when listed == asset.sha256
  Err(sync_locked.skip(site, TOOL, f"pinned {TOOL} release {held.tag} lists {asset.name} with sha256 {listed}, not the pinned {asset.sha256}"))
}

pure plist_text(site: sync_locked.Site) -> Str {
  let template = r"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>xyz.17166969.stats-menu-bar</string>
  <key>ProgramArguments</key>
  <array>
    <string>HOME_DIR/.local/bin/stats-menu-bar</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>
  <key>ThrottleInterval</key>
  <integer>30</integer>
  <key>LimitLoadToSessionType</key>
  <string>Aqua</string>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>StandardErrorPath</key>
  <string>HOME_DIR/Library/Logs/stats-menu-bar.log</string>
</dict>
</plist>
"""
  template.replace("HOME_DIR", with: site.home.display())
}

proc plist_current(site: sync_locked.Site) -> Bool {
  match agent_path(site).read_text() {
    Ok(found) => found == plist_text(site)
    Err(_) => false
  }
}

## Observe the viewer without network access: current only when the binary, plist, state record
## and loaded agent all match the pin, as `install`'s current check does.
export proc observe(site: sync_locked.Site) -> Result[sync_locked.Observation, Error> {
  let asset = match pin_asset(site) {
    Ok(found) => found
    Err(_) => {
      if sync_locked.followed_file(fp"{site.dest}/{TOOL}") {
        return Ok(sync_locked.Observation(state: "current", detail: f"installed {TOOL} is not pinned; keeping it", record: "", bindir: null))
      }
      return Ok(sync_locked.Observation(state: "missing", detail: f"no {TOOL} release is pinned", record: "", bindir: null))
    }
  }
  let binary = fp"{site.dest}/{TOOL}"
  if binary_current(site, asset) and plist_current(site) and sync_locked.state_text(site, TOOL) == asset.sha256 and agent_loaded()? {
    return Ok(sync_locked.Observation(state: "current", detail: f"{TOOL} {asset.sha256[0..12]} is current", record: asset.sha256, bindir: binary.parent()))
  }
  let kept = if sync_locked.followed_file(binary) { "usable" } else { "missing" }
  let detail = if sync_locked.lexists(binary) { f"keeps the installed {TOOL}; the pinned {asset.sha256[0..12]} is not selected yet" } else { f"missing {TOOL}" }
  Ok(sync_locked.Observation(state: kept, detail: detail, record: asset.sha256, bindir: null))
}

proc binary_current(site: sync_locked.Site, asset: sync_locked.PinnedAsset) -> Bool {
  let binary = fp"{site.dest}/{TOOL}"
  sync_locked.followed_file(binary) and (hash.sha256(binary)?.hex() ?? "") == asset.sha256
}

## Install, keep or update the pinned viewer and its LaunchAgent.
export proc install(site: sync_locked.Site) -> Result[sync_locked.Effect, Error> {
  site.dest.mkdir(parents: true)?
  site.state.mkdir(parents: true)?
  let held = if let found = sync_locked.pinned_release(site, TOOL)? { found } else {
    if sync_locked.followed_file(fp"{site.dest}/{TOOL}") {
      sync_locked.warn(site, f"Warning: keeping installed {TOOL} (no release is pinned; will retry next run)")
      return Ok(sync_locked.UNCHANGED)
    }
    return Err(sync_locked.skip(site, TOOL, f"build.pin.json pins no {TOOL} release"))
  }
  return Err(sync_locked.skip(site, TOOL, f"build.pin.json pins {TOOL} to {held.repository}, not {REPOSITORY}")) when held.repository != REPOSITORY
  let asset = pin_asset(site)?
  let binary = fp"{site.dest}/{TOOL}"
  if binary_current(site, asset) and plist_current(site) and sync_locked.state_text(site, TOOL) == asset.sha256 and agent_loaded()? {
    sync_locked.current(site, f"{TOOL} is current ({held.tag})")
    return Ok(sync_locked.Effect(claims: [sync_locked.owned("F", binary), sync_locked.owned("F", agent_path(site)), sync_locked.owned("F", fp"{site.state}/{TOOL}")],
                                 removed: [], changed: false))
  }
  var binary_changed = false
  if !binary_current(site, asset) {
    binary_changed = true
    return Err(sync_locked.skip(site, TOOL, f"{binary} is not a regular file sync can replace")) when sync_locked.lexists(binary) and !sync_locked.followed_file(binary)
    sums_match(site, held, asset)?
    let staged = fs.tempdir_in(site.dest)?
    defer { let _ = staged.close() }
    let download = fp"{staged.host_path()?}/{asset.name}"
    sync_locked.fetching(site, f"Downloading {asset.name} ({held.tag}) ...")
    let url = f"https://github.com/{REPOSITORY}/releases/download/{held.tag}/{asset.name}"
    sync_fetch.download(url, MAX_BODY, download)?
    let digest = hash.sha256(download)?.hex()
    return Err(sync_locked.skip(site, TOOL, f"{asset.name} served sha256 {digest}, pinned {asset.sha256}")) when digest != asset.sha256
    download.rename(to: binary, overwrite: true)?
    binary.chmod(493)?
    sync_locked.ok(site, f"Installed {binary} ({held.tag})")
  }
  let plist = agent_path(site)
  if !plist_current(site) {
    sync_locked.intend(site, [sync_locked.owned("F", plist)])?
    plist.parent().mkdir(parents: true)?
    plist.write(plist_text(site), mode: 0o644)?
    sync_locked.ok(site, f"Installed {plist}")
  }
  if binary_changed or !agent_loaded()? {
    load_agent(site)?
  }
  let recorded = sync_locked.write_state(site, TOOL, asset.sha256)?
  Ok(sync_locked.Effect(claims: [sync_locked.owned("F", binary), sync_locked.owned("F", plist), recorded], removed: [], changed: true))
}
