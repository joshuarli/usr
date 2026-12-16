##! Remove the objects sync's ownership records prove it installed, refusing to touch anything else, as Python sync's `uninstall` does.

use sync_locked
use sync_ownership

## A refusal or failed removal, carrying Python sync's message.
export error UninstallError = Refused

## Run kache's own uninstaller and return its exit status.
export type RemoveKache = proc() -> Result[Int, Error]

## One ownership record line: its kind and path.
export type Entry = {kind: Str, path: Path}

pure record_key(item: Entry) -> Str {
  f"{item.kind}\t{item.path.display()}"
}

## The record lines in `ownership`, deduplicated and ordered by kind then path, as Python's `records` reads them.
export proc records(ownership: Path) -> Result[List[Entry], Error] {
  return Ok([]) when !sync_locked.followed_file(ownership)
  var seen: Set[Str] = set.empty()
  var found: List[Entry] = []
  for line in ownership.read_text()?.lines() {
    let parts = line.split("\t", maxsplit: 1)
    if parts.len() == 2 and parts[0] in ["F", "D", "E", "K", "S"] and parts[1] != "" {
      let item = Entry(kind: parts[0], path: Path(parts[1]))
      if record_key(item) not in seen {
        seen = seen.add(record_key(item))
        found = found.push(item)
      }
    }
  }
  let keyed = [{key: record_key(item), item: item} for item in found] |> sort-by .key
  Ok([entry.item for entry in keyed])
}

proc lenient_resolve(location: Path, hops: Int) -> Path {
  match location.resolve() {
    Ok(found) => found
    Err(_) => {
      let parent = location.parent()
      if parent == location { return location }
      let base = lenient_resolve(parent, hops)
      if hops < 40 and (location.is_symlink() ?? false) {
        match location.readlink() {
          Ok(target) => { return lenient_resolve(if target.display().starts_with("/") { target } else { fp"{base}/{target}" }, hops + 1) }
          Err(_) => {}
        }
      }
      fp"{base}/{location.name()}"
    }
  }
}

## The directory sync's caches live under, `${XDG_CACHE_HOME:-$HOME/.cache}/usr`.
export proc cache_root(home: Path) -> Result[Path, Error] {
  let configured = env.get_or("XDG_CACHE_HOME", "")?
  Ok(fp"{if configured.starts_with("/") { configured } else { fp"{home}/.cache".display() }}/usr")
}

## The Pi releases cache, `${XDG_CACHE_HOME:-$HOME/.cache}/usr/pi-releases`, when no directory between `home` and it is a symlink; null otherwise.
export proc releases_cache(home: Path) -> Result[Path?, Error] {
  let releases = fp"{cache_root(home)?}/pi-releases"
  return Ok(null) when !releases.starts_with(home) or releases == home
  var walked = home
  for name in releases.components()[home.components().len()..] {
    walked = fp"{walked}/{name}"
    return Ok(null) when (walked.is_symlink() ?? false)
  }
  Ok(releases)
}

proc disposable(item: Entry, cache: Path?) -> Bool {
  if let releases = cache { item.kind == "D" and item.path == releases } else { false }
}

proc present(item: Entry) -> Bool {
  match fs.stat(item.path, follow_symlinks: false) {
    Ok(stat) => if item.kind == "D" { stat.kind == "dir" } else { stat.kind != "dir" }
    Err(_) => false
  }
}

proc judged(manifest: Map[sync_ownership.Claim], item: Entry, identity: Str, cache: Path?) -> Result[Str, Error] {
  return Ok("ok") when disposable(item, cache)
  let key = item.path.display()
  return Ok("unverified") when key not in manifest.keys()
  let claim = manifest.get(key)?
  return Ok("intent") when sync_ownership.intended(claim)
  return Ok("drifted") when claim.kind != item.kind
  return Ok("ok") when claim.fingerprint == identity
  if item.kind == "D" and (sync_ownership.exact_fingerprint(item.path, "D")? ?? "") == claim.fingerprint { return Ok("ok") }
  Ok("drifted")
}

## One recorded path and why uninstall would refuse it.
export type Finding = {item: Entry, state: Str}

## The present recorded files, directories, kache and structure claims uninstall would refuse or leave, in record order: `unverified` when no proof exists, `drifted` when the object no longer matches it, `intent` when an install recorded the path before activating it and never proved it, which uninstall leaves in place. The Pi releases cache needs no proof, because tools besides sync write into it, and a directory proof recorded before runtime caches were left out still counts.
export proc audit(inventory: List[Entry], manifest: Map[sync_ownership.Claim], cache: Path?) -> Result[List[Finding], Error] {
  var found: List[Finding] = []
  for item in inventory {
    if item.kind == "E" or disposable(item, cache) { continue }
    let key = item.path.display()
    if key not in manifest.keys() {
      if present(item) { found = found.push(Finding(item: item, state: "unverified")) }
      continue
    }
    if sync_ownership.intended(manifest.get(key)?) {
      if present(item) { found = found.push(Finding(item: item, state: "intent")) }
      continue
    }
    if let identity = sync_ownership.fingerprint(item.path, item.kind)? {
      let state = judged(manifest, item, identity, cache)?
      if state != "ok" { found = found.push(Finding(item: item, state: state)) }
    }
  }
  Ok(found)
}

proc screen(home: Path, resolved_home: Path, kache: Path, item: Entry) -> Result[Unit, Error] {
  if item.kind == "K" and item.path != kache {
    return Err(UninstallError.Refused(f"unrecognized kache ownership path: {item.path.display()}"))
  }
  let absolute = item.path.display().starts_with("/")
  let allowed = absolute and (item.path.starts_with(home) or item.path.starts_with(p"/Applications"))
  if !allowed or ".." in item.path.display().split("/") {
    return Err(UninstallError.Refused(f"unsafe recorded uninstall path: {item.path.display()}"))
  }
  let parent = lenient_resolve(item.path.parent(), 0)
  if !(parent.starts_with(resolved_home) or parent.starts_with(p"/Applications")) {
    return Err(UninstallError.Refused(f"recorded uninstall path escapes its owner: {item.path.display()}"))
  }
  Ok()
}

## Refuse unless every recorded path lies in `home` or `/Applications` and a kache record names `kache`.
export proc screened(home: Path, kache: Path, inventory: List[Entry]) -> Result[Unit, Error] {
  let resolved_home = lenient_resolve(home, 0)
  for item in inventory { screen(home, resolved_home, kache, item)? }
  Ok()
}

## Record the proof of each unverified path, and of each drifted one when `drifted` is set, under the writer lease; returns what it recorded.
export proc prove(ownership: Path, findings: List[Finding], drifted: Bool) -> Result[List[Entry], Error] {
  let chosen = [found.item for found in findings if found.state == "unverified" or (drifted and found.state == "drifted")]
  let claims = [sync_ownership.Owned(kind: item.kind, path: item.path) for item in chosen]
  sync_ownership.merge(ownership, claims, [])?
  Ok(chosen)
}

## Clear intents whose paths no longer exist, returning what was cleared. An absent path can
## never be proved, and a tool still in the plan records a fresh intent when it next installs,
## so clearing cannot lose a claim sync still needs; intents over present paths stay until their
## install finishes or uninstall leaves them. Audit never reports absent paths (they have no
## fingerprint to judge), so this scans the manifest's intent proofs directly.
export proc clear_stale_intents(ownership: Path) -> Result[List[Entry], Error] {
  let manifest = sync_ownership.load(ownership)?
  var stale: List[Entry] = []
  for pair in manifest {
    let location = Path(pair.key)
    if sync_ownership.intended(pair.value) and !(sync_locked.followed_file(location) or sync_locked.followed_dir(location)) {
      stale = stale.push(Entry(kind: pair.value.kind, path: location))
    }
  }
  if stale.len() > 0 { sync_ownership.clear_intents(ownership, [item.path for item in stale])? }
  Ok(stale)
}

## Refuse unless every recorded path lies in `home` or `/Applications`, a kache record names `kache`, and each present object matches its verified fingerprint.
export proc verify(home: Path, kache: Path, inventory: List[Entry], manifest: Map[sync_ownership.Claim]) -> Result[Unit, Error] {
  let resolved_home = lenient_resolve(home, 0)
  let cache = releases_cache(home)?
  for item in inventory {
    screen(home, resolved_home, kache, item)?
    if item.kind == "E" or disposable(item, cache) { continue }
    let key = item.path.display()
    if key not in manifest.keys() {
      if present(item) {
        return Err(UninstallError.Refused(f"unverified or modified managed path: {item.path.display()}; preserving all files"))
      }
      continue
    }
    if sync_ownership.intended(manifest.get(key)?) { continue }
    if let identity = sync_ownership.fingerprint(item.path, item.kind)? {
      let state = judged(manifest, item, identity, cache)?
      if state != "ok" and state != "intent" {
        return Err(UninstallError.Refused(f"unverified or modified managed path: {item.path.display()}; preserving all files"))
      }
    }
  }
  Ok()
}

proc real_dir(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: false) {
    Ok(found) => found.kind == "dir"
    Err(_) => false
  }
}

proc removed_under(location: Path, removed: List[Path]) -> Bool {
  [parent for parent in removed if location.starts_with(parent)].len() > 0
}

proc by_depth(items: List[Entry], deepest_first: Bool) -> List[Entry] {
  let depths = [item.path.components().len() for item in items]
  let ascending = depths.to_set().to_list() |> sort
  let levels = if deepest_first { [0 - level for level in [0 - level for level in ascending] |> sort] } else { ascending }
  var ordered: List[Entry] = []
  for level in levels {
    for index in range(items.len()) {
      if depths[index] == level { ordered = ordered.push(items[index]) }
    }
  }
  ordered
}

## Remove the verified directories, files and kache (through `remove_kache`, which returns its exit status), then the empty `E` directories and both ownership records; the bridges are already removed.
export proc remove(ownership: Path, manifest_file: Path, inventory: List[Entry], manifest: Map[sync_ownership.Claim],
                   cache: Path?, remove_kache: RemoveKache) -> Result[Unit, Error] {
  var removed: List[Path] = []
  let directories = by_depth([item for item in inventory if item.kind == "D"], false)
  for item in directories {
    if removed_under(item.path, removed) { continue }
    if real_dir(item.path) {
      let identity = if disposable(item, cache) { "" } else { sync_ownership.fingerprint(item.path, "D")? ?? "" }
      let state = judged(manifest, item, identity, cache)?
      if state == "intent" { continue }
      return Err(UninstallError.Refused(f"changed during uninstall: {item.path.display()}")) when state != "ok"
      item.path.remove()?
      removed = removed.push(item.path)
    }
  }
  for item in inventory {
    if removed_under(item.path, removed) { continue }
    if item.kind in ["F", "K", "S"] {
      if let identity = sync_ownership.fingerprint(item.path, item.kind)? {
        let state = judged(manifest, item, identity, cache)?
        if state == "intent" { continue }
        return Err(UninstallError.Refused(f"changed during uninstall: {item.path.display()}")) when state != "ok"
        if item.kind == "K" {
          let status = remove_kache()?
          return Err(UninstallError.Refused(f"kache uninstall failed with status {status}")) when status != 0
        } else {
          item.path.unlink()?
        }
      }
    }
  }
  let empties = by_depth([item for item in inventory if item.kind == "E"], true)
  for item in empties {
    if real_dir(item.path) {
      let _ = item.path.remove_dir()
    }
  }
  ownership.remove(missing_ok: true)?
  manifest_file.remove(missing_ok: true)
}
