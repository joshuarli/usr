##! Handle a removable filesystem event.

## Identify the disk attachment used to scope automount inhibition.
export type DiskAttachment = {diskseq: Str, device: Str}

error AutomountError = Invalid

## Translate a block event into the disk attachment used by inhibit markers.
export proc attachment_for_event(dev: Str, diskseq: Str, devtype: Str, devpath: Str) -> DiskAttachment {
  let device = if dev == "" { "" } else if devtype == "partition" {
    if devpath == "" { "" } else { Path(devpath).parent().name() }
  } else { Path(dev).name() }
  DiskAttachment(diskseq:, device:)
}

proc marker_inhibits(marker: Path, attachment: DiskAttachment) -> Result[Bool, Error] {
  let contents = marker.read_text()?
  return Ok(true) when contents == ""
  let targets = contents.lines()
  if targets.len() != 2 or !rx"^D:[0-9]+$".matches(targets[0]) or !rx"^N:[A-Za-z0-9._-]+$".matches(targets[1]) {
    return Ok(true)
  }
  if attachment.diskseq != "" {
    return Ok(true) unless rx"^[0-9]+$".matches(attachment.diskseq)
    return Ok(targets[0] == f"D:{attachment.diskseq}")
  }
  return Ok(true) unless rx"^[A-Za-z0-9._-]+$".matches(attachment.device)
  Ok(targets[1] == f"N:{attachment.device}")
}

proc inhibit(directory: Path, attachment: DiskAttachment) -> Result[Bool, Error] {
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
  for entry in fs.children(directory)? {
    return Ok(true) unless rx"^[0-9]+$".matches(entry.name)
    if let Ok(pid) = entry.name.parse_int() {
      if pid <= 0 { return Ok(true) }
    } else {
      return Ok(true)
    }
    return Ok(true) when marker_inhibits(entry.path, attachment)?
  }
  Ok(false)
}

## Handle an event using the supplied mount table, inhibit directory, media root, and disk attachment.
export proc handle(dev: Str, action: Str, fstype: Str, raw: Str, uuid: Str, vfat: Str, attachment: DiskAttachment,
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
  return Ok() when inhibit(inhibit_dir, attachment)?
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
