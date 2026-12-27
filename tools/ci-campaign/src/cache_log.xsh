##! Cache restore observations from saved GitHub Actions job logs.

use observe

type Restore = {
  key: Str, hit_kind: Str, hit_at: Str, downloaded_at: Str?, bytes_received: Int?,
  archive_bytes: Int?, size_at: Str?, restored_at: Str?, valid: Bool,
}

pure sub_micro(stamp: Str) -> Int {
  let parts = stamp.split(".", 1)
  return 0 when parts.len() == 1
  let fraction = parts[1].byte_slice(0, parts[1].byte_len() - 1)
  (fraction + "000000000").byte_slice(6, 9).parse_int() ?? 0
}

proc ordered(first: Str?, second: Str?) -> Bool {
  return false when first == null or second == null
  let gap = observe.step_duration(first, second)
  gap != null and (gap > 0.0 or (gap == 0.0 and sub_micro(first) <= sub_micro(second)))
}

proc finish(row: Restore, matched: Bool) -> Map[Any] {
  let download = observe.step_duration(row.hit_at, row.downloaded_at)
  let extract = observe.step_duration(row.downloaded_at, row.restored_at)
  let total = observe.step_duration(row.hit_at, row.restored_at)
  let complete = matched and row.valid and row.archive_bytes != null and row.archive_bytes >= 0 and row.archive_bytes == row.bytes_received and download != null and extract != null and total != null and ordered(row.hit_at, row.downloaded_at) and ordered(row.downloaded_at, row.restored_at)
  {
    key: row.key, hit_kind: row.hit_kind, hit_at: row.hit_at, downloaded_at: row.downloaded_at,
    restored_at: row.restored_at, complete: complete,
    archive_bytes: if complete { row.archive_bytes } else { null },
    download_s: if complete { download } else { null },
    extract_s: if complete { extract } else { null },
    restore_s: if complete { total } else { null },
  }
}

## Only complete, matching sequences obtain metrics. Missing log lines are not cache misses.
export proc parse(log: Str) -> Result[List[Map[Any]], Error] {
  let line = rx"^([0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,9})?Z) (.*)$"
  let hit = rx"^Cache hit for( restore-key)?: (.+)$"
  let download = rx"^Received ([0-9]+) of ([0-9]+) \(100\.0%\), .+$"
  let size = rx"^Cache Size: ~[^()]+ \(([0-9]+) B\)$"
  let restored = rx"^Cache restored from key: (.+)$"
  var active = false
  var row = Restore(key: "", hit_kind: "", hit_at: "", downloaded_at: null, bytes_received: null, archive_bytes: null, size_at: null, restored_at: null, valid: false)
  let rows: List[Map[Any]] = collect {
    for raw in log.split("\n") {
      let parts = line.captures(raw)
      continue when parts.is_empty()
      let stamp = parts[1]
      let message = parts[2]
      let h = hit.captures(message)
      if !h.is_empty() {
        yield finish(row, false) when active
        row = Restore(key: h[2], hit_kind: if h[1] == "" { "primary" } else { "restore_key" }, hit_at: stamp, downloaded_at: null, bytes_received: null, archive_bytes: null, size_at: null, restored_at: null, valid: !active)
        active = true
        continue
      }
      continue unless active
      let d = download.captures(message)
      let s = size.captures(message)
      let r = restored.captures(message)
      if !d.is_empty() {
        if row.downloaded_at != null or row.archive_bytes != null or row.restored_at != null or d[1] != d[2] { row.valid = false }
        row.downloaded_at = stamp
        row.bytes_received = d[1].parse_int() ?? -1
      } else if !s.is_empty() {
        if row.downloaded_at == null or row.archive_bytes != null or row.restored_at != null { row.valid = false }
        if !ordered(row.downloaded_at, stamp) { row.valid = false }
        row.archive_bytes = s[1].parse_int() ?? -1
        row.size_at = stamp
      } else if message == "Cache restored successfully" {
        if row.archive_bytes == null or row.restored_at != null { row.valid = false }
        if !ordered(row.size_at, stamp) { row.valid = false }
        row.restored_at = stamp
      } else if !r.is_empty() {
        yield finish(row, r[1] == row.key and ordered(row.restored_at, stamp))
        active = false
      } else if message.starts_with("Cache not found for input keys:") {
        yield finish(row, false)
        active = false
      }
    }
    yield finish(row, false) when active
  }
  Ok(rows)
}
