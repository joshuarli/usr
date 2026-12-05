##! Remove the objects sync's ownership records prove it installed, refusing to touch anything else, as Python sync's `uninstall` does.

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
  return Ok([]) when !(ownership.is_file() ?? false)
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

proc proven(manifest: Map[sync_ownership.Claim], item: Entry, identity: Str) -> Result[Bool, Error] {
  let key = item.path.display()
  return Ok(false) when key not in manifest.keys()
  let claim = manifest.get(key)?
  Ok(claim.kind == item.kind and claim.fingerprint == identity)
}

## Refuse unless every recorded path lies in `home` or `/Applications`, a kache record names `kache`, and each present object matches its verified fingerprint.
export proc verify(home: Path, kache: Path, inventory: List[Entry], manifest: Map[sync_ownership.Claim], scratch: Path) -> Result[Unit, Error] {
  let resolved_home = lenient_resolve(home, 0)
  for item in inventory {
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
    if item.kind == "E" { continue }
    if let identity = sync_ownership.fingerprint(item.path, item.kind, scratch)? {
      if !proven(manifest, item, identity)? {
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
export proc remove(ownership: Path, manifest_file: Path, inventory: List[Entry], manifest: Map[sync_ownership.Claim], scratch: Path,
                   remove_kache: RemoveKache) -> Result[Unit, Error] {
  var removed: List[Path] = []
  let directories = by_depth([item for item in inventory if item.kind == "D"], false)
  for item in directories {
    if removed_under(item.path, removed) { continue }
    if real_dir(item.path) {
      let identity = sync_ownership.fingerprint(item.path, "D", scratch)? ?? ""
      return Err(UninstallError.Refused(f"changed during uninstall: {item.path.display()}")) when !proven(manifest, item, identity)?
      item.path.remove()?
      removed = removed.push(item.path)
    }
  }
  for item in inventory {
    if removed_under(item.path, removed) { continue }
    if item.kind in ["F", "K", "S"] {
      if let identity = sync_ownership.fingerprint(item.path, item.kind, scratch)? {
        return Err(UninstallError.Refused(f"changed during uninstall: {item.path.display()}")) when !proven(manifest, item, identity)?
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
