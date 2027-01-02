##! Install the Stats collector (`stats`) and menu-bar viewer (`stats-menu-bar`) on Apple Silicon
##! macOS hosts, as pinned, checksummed release assets of joshuarli/stats, plus their LaunchAgents.

use sync_fetch
use sync_locked
use sync_release

const REPOSITORY = "joshuarli/stats"
## The Stats tools this module installs on Apple Silicon macOS.
export const TOOLS = ["stats", "stats-menu-bar"]
const MAX_BODY = 4294967296
const MAX_TEXT = 16777216
const UNLOAD_TIMEOUT_MS = 10000

## Whether this module installs a tool: both are macOS-only.
export pure supported(platform: Str, tool: Str) -> Bool {
  platform == "darwin" and tool in TOOLS
}

pure label(tool: Str) -> Str {
  if tool == "stats-menu-bar" { "xyz.17166969.stats-menu-bar" } else { "xyz.17166969.stats" }
}

pure launchctl_env(tool: Str) -> Str {
  if tool == "stats-menu-bar" { "STATS_MENU_BAR_LAUNCHCTL" } else { "STATS_AGENT_LAUNCHCTL" }
}

## The LaunchAgent plist sync writes for tool.
export pure agent_path(site: sync_locked.Site, tool: Str) -> Path {
  fp"{site.home}/Library/LaunchAgents/{label(tool)}.plist"
}

proc domain() -> Result[Str, Error] {
  Ok(f"gui/{unix.id()?.uid}")
}

proc launchctl_program(tool: Str) -> Result[Str, Error] {
  let configured = env.get_or(launchctl_env(tool), "")?
  Ok(if configured == "" { "/bin/launchctl" } else { configured })
}

proc launchctl_ok(tool: Str, arguments: List[Str]) -> Result[Bool, Error] {
  let program = launchctl_program(tool)?
  match process.capture(process.command_argv(program, [program] + arguments)) {
    Ok(found) => Ok(found.status.ok)
    Err(_) => Ok(false)
  }
}

proc agent_loaded(tool: Str) -> Result[Bool, Error] {
  Ok(launchctl_ok(tool, ["print", f"{domain()?}/{label(tool)}"])?)
}

proc wait_unloaded(site: sync_locked.Site, tool: Str) -> Result[Unit, Error] {
  let deadline = time.now() + UNLOAD_TIMEOUT_MS
  while agent_loaded(tool)? {
    if time.now() >= deadline {
      return Err(sync_locked.skip(site, tool, f"launchctl bootout left {label(tool)} loaded"))
    }
    time.sleep(100ms)?
  }
  Ok(())
}

## Unload the LaunchAgent when it is loaded and wait until launchd finishes removing it.
export proc unload(site: sync_locked.Site, tool: Str) -> Result[Unit, Error] {
  if agent_loaded(tool)? {
    let program = launchctl_program(tool)?
    let dom = domain()?
    let status = process.capture(process.command_argv(program, [program, "bootout", f"{dom}/{label(tool)}"]))?
    return Err(sync_locked.skip(site, tool, f"launchctl bootout failed: {status.stderr.decode_lossy().trim()}")) when !status.status.ok
    wait_unloaded(site, tool)?
  }
  Ok(())
}

proc load_agent(site: sync_locked.Site, tool: Str) -> Result[Unit, Error] {
  let plist = agent_path(site, tool)
  unload(site, tool)?
  let program = launchctl_program(tool)?
  let dom = domain()?
  let status = process.capture(process.command_argv(program, [program, "bootstrap", f"{dom}", plist.display()]))?
  return Ok(()) when status.status.ok
  Err(sync_locked.skip(site, tool, f"launchctl bootstrap failed: {status.stderr.decode_lossy().trim()}"))
}

proc pin_asset(site: sync_locked.Site, tool: Str) -> Result[sync_locked.PinnedAsset, Error] {
  let held = if let found = sync_locked.pinned_release(site, tool)? { found } else {
    return Err(sync_locked.skip(site, tool, f"build.pin.json pins no {tool} release"))
  }
  return Err(sync_locked.skip(site, tool, f"build.pin.json pins {tool} to {held.repository}, not {REPOSITORY}")) when held.repository != REPOSITORY
  match held.assets.get(site.triple) {
    Ok(found) => Ok(found)
    Err(_) => Err(sync_locked.skip(site, tool, f"build.pin.json pins no {site.triple} asset for {tool}"))
  }
}

proc sums_match(site: sync_locked.Site, tool: Str, held: sync_locked.PinnedRelease, asset: sync_locked.PinnedAsset) -> Result[Unit, Error] {
  let url = f"https://github.com/{REPOSITORY}/releases/download/{held.tag}/SHA256SUMS"
  let sums = match sync_fetch.get(url, MAX_TEXT) {
    Ok(response) => response.body.utf8() ?? ""
    Err(failure) => { return Err(sync_locked.skip(site, tool, f"SHA256SUMS download failed: {failure.message}")) }
  }
  let listed = sync_release.sums_for(sums, asset.name)
  return Ok(()) when listed == asset.sha256
  Err(sync_locked.skip(site, tool, f"pinned {tool} release {held.tag} lists {asset.name} with sha256 {listed}, not the pinned {asset.sha256}"))
}

pure plist_text(site: sync_locked.Site, tool: Str) -> Str {
  if tool == "stats-menu-bar" {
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
    return template.replace("HOME_DIR", with: site.home.display())
  }
  let template = r"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>xyz.17166969.stats</string>
  <key>ProgramArguments</key>
  <array>
    <string>HOME_DIR/.local/bin/stats</string>
    <string>--config</string>
    <string>HOME_DIR/.config/stats/agent.json</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>30</integer>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>StandardErrorPath</key>
  <string>HOME_DIR/Library/Logs/stats.log</string>
</dict>
</plist>
"""
  template.replace("HOME_DIR", with: site.home.display())
}

proc plist_current(site: sync_locked.Site, tool: Str) -> Bool {
  match agent_path(site, tool).read_text() {
    Ok(found) => found == plist_text(site, tool)
    Err(_) => false
  }
}

## Observe a tool without network access: current only when the binary, plist, state record
## and loaded agent all match the pin, as `install`'s current check does.
export proc observe(site: sync_locked.Site, tool: Str) -> Result[sync_locked.Observation, Error] {
  let asset = match pin_asset(site, tool) {
    Ok(found) => found
    Err(_) => {
      if sync_locked.followed_file(fp"{site.dest}/{tool}") {
        return Ok(sync_locked.Observation(state: "current", detail: f"installed {tool} is not pinned; keeping it", record: "", bindir: null))
      }
      return Ok(sync_locked.Observation(state: "missing", detail: f"no {tool} release is pinned", record: "", bindir: null))
    }
  }
  let binary = fp"{site.dest}/{tool}"
  if binary_current(site, tool, asset) and plist_current(site, tool) and sync_locked.state_text(site, tool) == asset.sha256 and agent_loaded(tool)? {
    return Ok(sync_locked.Observation(state: "current", detail: f"{tool} {asset.sha256[0..12]} is current", record: asset.sha256, bindir: binary.parent()))
  }
  let kept = if sync_locked.followed_file(binary) { "usable" } else { "missing" }
  let detail = if sync_locked.lexists(binary) { f"keeps the installed {tool}; the pinned {asset.sha256[0..12]} is not selected yet" } else { f"missing {tool}" }
  Ok(sync_locked.Observation(state: kept, detail: detail, record: asset.sha256, bindir: null))
}

proc binary_current(site: sync_locked.Site, tool: Str, asset: sync_locked.PinnedAsset) -> Bool {
  let binary = fp"{site.dest}/{tool}"
  sync_locked.followed_file(binary) and (hash.sha256(binary)?.hex() ?? "") == asset.sha256
}

## Install, keep or update the pinned tool and its LaunchAgent.
export proc install(site: sync_locked.Site, tool: Str) -> Result[sync_locked.Effect, Error] {
  site.dest.mkdir(parents: true)?
  site.state.mkdir(parents: true)?
  let held = if let found = sync_locked.pinned_release(site, tool)? { found } else {
    if sync_locked.followed_file(fp"{site.dest}/{tool}") {
      sync_locked.warn(site, f"Warning: keeping installed {tool} (no release is pinned; will retry next run)")
      return Ok(sync_locked.UNCHANGED)
    }
    return Err(sync_locked.skip(site, tool, f"build.pin.json pins no {tool} release"))
  }
  return Err(sync_locked.skip(site, tool, f"build.pin.json pins {tool} to {held.repository}, not {REPOSITORY}")) when held.repository != REPOSITORY
  let asset = pin_asset(site, tool)?
  let binary = fp"{site.dest}/{tool}"
  let plist = agent_path(site, tool)
  if binary_current(site, tool, asset) and plist_current(site, tool) and sync_locked.state_text(site, tool) == asset.sha256 and agent_loaded(tool)? {
    sync_locked.current(site, f"{tool} is current ({held.tag})")
    return Ok(sync_locked.Effect(claims: [sync_locked.owned("F", binary), sync_locked.owned("F", plist), sync_locked.owned("F", fp"{site.state}/{tool}")],
                                 removed: [], changed: false))
  }
  var binary_changed = false
  if !binary_current(site, tool, asset) {
    binary_changed = true
    return Err(sync_locked.skip(site, tool, f"{binary} is not a regular file sync can replace")) when sync_locked.lexists(binary) and !sync_locked.followed_file(binary)
    sums_match(site, tool, held, asset)?
    let staged = fs.tempdir_in(site.dest)?
    defer { let _ = staged.close() }
    let download = fp"{staged.host_path()?}/{asset.name}"
    sync_locked.fetching(site, f"Downloading {asset.name} ({held.tag}) ...")
    let url = f"https://github.com/{REPOSITORY}/releases/download/{held.tag}/{asset.name}"
    sync_fetch.download(url, MAX_BODY, download)?
    let digest = hash.sha256(download)?.hex()
    return Err(sync_locked.skip(site, tool, f"{asset.name} served sha256 {digest}, pinned {asset.sha256}")) when digest != asset.sha256
    download.rename(to: binary, overwrite: true)?
    binary.chmod(493)?
    sync_locked.ok(site, f"Installed {binary} ({held.tag})")
  }
  var plist_changed = false
  if !plist_current(site, tool) {
    plist_changed = true
    sync_locked.intend(site, [sync_locked.owned("F", plist)])?
    plist.parent().mkdir(parents: true)?
    plist.write(plist_text(site, tool), mode: 0o644)?
    sync_locked.ok(site, f"Installed {plist}")
  }
  if binary_changed or plist_changed or !agent_loaded(tool)? {
    load_agent(site, tool)?
  }
  let recorded = sync_locked.write_state(site, tool, asset.sha256)?
  Ok(sync_locked.Effect(claims: [sync_locked.owned("F", binary), sync_locked.owned("F", plist), recorded], removed: [], changed: true))
}
