##! Upgrade an Alpine edge host to the newest packages in the edge repositories.

use prov_cli
use prov_sys
use tuning

## One package whose repository version is newer than the installed one.
export type Outdated = {name: Str, installed: Str, available: Str}

## The upgrade decision for a host: packages `apk version` reports as
## installed-but-behind after a fresh `apk update`, the exact world
## pins holding them, and the running kernel's release.
export type Upgrade = {outdated: List[Outdated], pinned: List[Outdated], running_kernel: Str}

## Why an upgrade is refused.
export error UpgradeError = Refusal

## Split `name-version` at a dash that ends a known package name. Names
## and versions both contain dashes (`ada-libs-4.0.0-r0`), so a lone
## token is ambiguous: the split is unambiguous only against the
## installed set, and the longest matching name wins.
export pure split_name_version(word: Str, names: Set[Str]) -> List[Str] {
  var found: List[Str] = []
  for i in range(1, word.count_chars()) {
    if word.byte_slice(i, length: 1) == "-" and word.byte_slice(0, length: i) in names {
      found = [word.byte_slice(0, length: i), word.byte_slice(i + 1)]
    }
  }
  found
}

## The longest dash-prefix of a `name-version` token. `apk info -v`
## lists only installed packages, so the name is the longest prefix
## that leaves a version beginning with a digit.
export pure split_installed(word: Str) -> List[Str] {
  var found: List[Str] = []
  for i in range(1, word.count_chars()) {
    if word.byte_slice(i, length: 1) == "-" and word.byte_slice(i + 1, length: 1) in ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"] {
      found = [word.byte_slice(0, length: i), word.byte_slice(i + 1)]
    }
  }
  found
}

## Parse `apk info -v` output into a name-to-version map.
export pure parse_installed_versions(text: Str) -> Map[Str] {
  var versions: Map[Str] = {}
  for line in text.lines() {
    let fields = line.fields()
    if fields.len() == 1 {
      let parts = split_installed(fields[0])
      if parts.len() == 2 { versions[parts[0]] = parts[1] }
    }
  }
  versions
}

## Parse `apk version` output, disambiguating names with the installed
## set. A line `name-installed < available` is an upgrade; `name-installed
## = available` is current; any other shape is not an upgrade.
export pure parse_outdated(text: Str, installed: Map[Str]) -> List[Outdated] {
  var found: List[Outdated] = []
  let names = installed.keys().to_set()
  for line in text.lines() {
    let fields = line.fields()
    if fields.len() != 3 or fields[1] != "<" { continue }
    let parts = split_name_version(fields[0], names)
    if parts.len() == 2 {
      found += [Outdated(name: parts[0], installed: parts[1], available: fields[2])]
    }
  }
  found
}

## The outdated packages pinned in world with an exact `name=version`.
## `apk upgrade` without `--available` leaves world untouched, but a
## package whose installed version no longer satisfies its pin would
## still be upgraded and leave the pin holding the *next* run back;
## holding these explicitly keeps the pin's promise.
export pure pinned_subset(world: List[Str], outdated: List[Outdated]) -> List[Outdated] {
  var found: List[Outdated] = []
  for item in outdated {
    if f"{item.name}={item.installed}" in world { found += [item] }
  }
  found
}

## The names to hold with `apk upgrade --ignore`: the exact world pins.
export pure held_names(state: Upgrade) -> List[Str] {
  [item.name for item in state.pinned]
}

## The command lines `apply` runs. `apk update` first, so a stale index
## never upgrades against old metadata. `--cache-predownload` fetches
## every package before any file changes, so a failed download leaves
## the system untouched. No `--available`: it resets every versioned
## world constraint (including `>=` floors) and may downgrade. No
## `--force-*`: world pins and broken worlds refuse instead of being
## silently rewritten.
export pure upgrade_argv(state: Upgrade) -> List[List[Str]] {
  let held = held_names(state)
  if held.is_empty() {
    [["apk", "update"], ["apk", "upgrade", "--cache-predownload", "--no-progress"]]
  } else {
    [["apk", "update"], ["apk", "upgrade", "--cache-predownload", "--no-progress", "--ignore"] + held]
  }
}

## Gather the upgrade state for a host, refusing anything that is not a
## root, edge-only Alpine install. Changing nothing.
export proc gather(c: prov_sys.Context, euid: Int, running_kernel: Str) -> Result[Upgrade, Error] {
  if euid != 0 {
    return Err(UpgradeError.Refusal("run as root, for example: doas sh usr/host/alpine/upgrade.sh apply"))
  }
  if "ID=alpine" not in prov_sys.text_or_empty(prov_sys.at(c, "/etc/os-release"))? {
    return Err(UpgradeError.Refusal("this upgrade supports only Alpine Linux"))
  }
  let refusal = prov_cli.repository_refusal(prov_sys.text_or_empty(prov_sys.at(c, "/etc/apk/repositories"))?)
  if refusal != "" { return Err(UpgradeError.Refusal(refusal)) }
  let _ = prov_sys.checked(c, ["apk", "update"])?
  let installed = parse_installed_versions(prov_sys.checked(c, ["apk", "info", "-v"]?)?.stdout)
  let shown = prov_sys.checked(c, ["apk", "version"]?)?.stdout
  let world = prov_sys.text_or_empty(prov_sys.at(c, "/etc/apk/world"))?.fields()
  let outdated = parse_outdated(shown, installed)
  Ok(Upgrade(outdated: outdated, pinned: pinned_subset(world, outdated), running_kernel: running_kernel))
}

## Print the outdated set without changing anything.
export proc report(state: Upgrade) -> Result[Unit, Error] {
  if state.outdated.is_empty() {
    print "home: already at the latest edge packages"
    return Ok()
  }
  print f"home: {state.outdated.len()} packages to upgrade:"
  for item in state.outdated {
    let marker = if item.name in [held.name for held in state.pinned] { " (held: pinned in /etc/apk/world)" } else { "" }
    print f"  {item.name}: {item.installed} -> {item.available}{marker}"
  }
  if !state.pinned.is_empty() {
    print f"home: {state.pinned.len()} held by an exact world pin; release them with apk add name=version or apk del name"
  }
  Ok()
}

pure revision_of(version: Str) -> Str {
  let parts = version.split("-")
  if parts.len() < 2 { return "" }
  for part in parts[1..] {
    if part.count_chars() > 1 and part.byte_slice(0, length: 1) == "r" and part.byte_slice(1, length: 1) in ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"] {
      return part.byte_slice(1)
    }
    if part.count_chars() > 0 and part.byte_slice(0, length: 1) in ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"] {
      return part
    }
  }
  ""
}

pure base_version(version: Str) -> Str {
  version.split("-")[0]
}

## The running kernel predates the installed linux-stable when the
## version or revision differs.
export pure kernel_stale(running: Str, installed: Str) -> Bool {
  if running == "" or installed == "" { return false }
  if base_version(running) != base_version(installed) { return true }
  let run_rev = revision_of(running)
  let new_rev = revision_of(installed)
  if run_rev == "" or new_rev == "" { return false }
  run_rev != new_rev
}

## Run the upgrade and report whether the running kernel is stale.
## Changing: `gather` refreshes the index, then `apk upgrade` runs with
## predownload; exact world pins are held with `--ignore`.
export proc apply(c: prov_sys.Context, euid: Int, running_kernel: Str) -> Result[Str, Error] {
  let state = gather(c, euid, running_kernel)?
  if state.outdated.is_empty() {
    return Ok("home: already at the latest edge packages; nothing to upgrade")
  }
  let _ = prov_sys.checked(c, upgrade_argv(state)[1])?
  let installed = parse_installed_versions(prov_sys.checked(c, ["apk", "info", "-v"]?)?.stdout)
  if kernel_stale(state.running_kernel, installed.get("linux-stable") ?? "") {
    return Ok("home: upgraded; the running kernel is stale; reboot to use the new linux-stable")
  }
  Ok("home: upgraded to the latest edge packages")
}

## An exit code and what to tell the operator on standard error.
export type Exit = {code: Int, message: Str}

pure usage_error(message: Str) -> Exit {
  Exit(code: 2, message: message)
}

## The command line: `upgrade plan` (default) or `upgrade apply`.
export proc parse(argv: List[Str]) -> Result[Str, Exit] {
  let top = "usage: upgrade [-h] {plan,apply}"
  if argv.is_empty() { return Ok("plan") }
  if argv[0] in ["-h", "--help"] { return Err(Exit(code: 0, message: top)) }
  if argv[0] in ["plan", "apply"] and argv.len() == 1 { return Ok(argv[0]) }
  Err(usage_error(f"{top}\nupgrade: error: unrecognized arguments: {argv.join(" ")}"))
}

## Run one command line against a context: the exit code and what to
## tell the operator. `plan` reports without changing anything and
## exits 1 when packages are outdated; `apply` upgrades and exits 0.
export proc entry(argv: List[Str], c: prov_sys.Context, euid: Int, running_kernel: Str) -> Result[Exit, Error] {
  let command = match parse(argv) {
    Ok(found) => found
    Err(stop) => { return Ok(stop) }
  }
  match command {
    "plan" => {
      let state = gather(c, euid, running_kernel)?
      report(state)?
      Ok(Exit(code: if state.outdated.is_empty() { 0 } else { 1 }, message: ""))
    }
    else => Ok(Exit(code: 0, message: apply(c, euid, running_kernel)?))
  }
}
