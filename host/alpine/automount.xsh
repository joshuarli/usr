##! Handle a removable filesystem event.

error AutomountError = Invalid

proc inhibit(directory: Path) -> Result[Bool, Error] {
  return Ok(false) unless directory.kind(follow_symlinks: true)? == "dir"
  for entry in fs.children(directory)? {
    continue unless rx"^[0-9]+$".matches(entry.name)
    if let Ok(pid) = entry.name.parse_int() {
      if pid <= 0 { continue }
      let liveness = process.kill(pid, signal: "0")
      if liveness is Err(is PermissionDenied) { continue }
      if liveness is Err(_) {
        return Err(AutomountError.Invalid("cannot verify inhibitor liveness")) unless p"/proc/self".exists()?
        if !(fp"/proc/{pid}".exists()?) { entry.path.remove()? }
      }
    }
  }
  for entry in fs.children(directory)? { return Ok(true) }
  Ok(false)
}

## Handle an event using the supplied mount table, inhibition directory, and media root.
export proc handle(dev: Str, action: Str, fstype: Str, raw: Str, uuid: Str, vfat: Str,
                   mounts_file: Path, inhibit_dir: Path, media: Path) -> Result[Unit, Error] {
  return Ok() when dev == ""
  let name = Path(dev).name()
  let mounts = mounts_file.read_text()?.lines()
  let rows = [line.fields() for line in mounts]
  let mounted = [row for row in rows if row.len() >= 2 and row[0] == dev]
  if action == "remove" {
    if !mounted.is_empty() {
      let result = run.status umount $dev 2> /dev/null
      if !result.ok {
        let lazy = run.status umount -l $dev 2> /dev/null
        if !lazy.ok { let _ = run.status logger -t automount-usb f"failed unmount {dev}" }
      }
      let _ = run.status rmdir ${mounted[0][1]} 2> /dev/null
    }
    return Ok()
  }
  return Ok() when inhibit(inhibit_dir)?
  return Ok() when fstype == "swap"
  let opts = if fstype in ["iso9660", "udf"] { "ro" } else if fstype == "vfat" {
    vfat
  } else { "rw" }
  return Ok() unless mounted.is_empty()
  let raw_label = raw.replace("\"", with: "")
  let safe_label = rx"[^A-Za-z0-9._-]".replace(raw_label, with: "_")
  let label = rx"_+$".replace(rx"^_+".replace(safe_label, with: ""), with: "")
  let fallback = if uuid == "" { name } else { uuid }
  let chosen = if label == "" { rx"[^A-Za-z0-9._-]".replace(fallback, with: "_") } else { label }
  if chosen in ["", ".", ".."] or name in ["", ".", ".."] {
    return Err(AutomountError.Invalid("invalid automount name"))
  }
  var destination = fp"{media}/{chosen}".display()
  if ![row for row in rows if row.len() >= 2 and row[1] == destination and row[0] != dev].is_empty() {
    destination = fp"{media}/{chosen}-{name}".display()
  }
  if ![row for row in rows if row.len() >= 2 and row[1] == destination and row[0] != dev].is_empty() {
    return Err(AutomountError.Invalid("automount destination is occupied"))
  }
  let media_kind = media.kind()?
  if media_kind != null and media_kind != "dir" { return Err(AutomountError.Invalid("invalid media directory")) }
  let destination_kind = Path(destination).kind()?
  if destination_kind != null and destination_kind != "dir" {
    return Err(AutomountError.Invalid("invalid automount destination"))
  }
  Path(destination).mkdir(parents: true)?
  let result = if fstype != "" {
    run.status mount -t $fstype -o $opts $dev $destination 2> /dev/null
  } else {
    run.status mount -o $opts $dev $destination 2> /dev/null
  }
  if !result.ok { let _ = run.status logger -t automount-usb f"failed mount {dev} ({fstype}) on {destination}" }
  Ok()
}
