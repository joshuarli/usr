##! Bounded reads of the logs that running workers append to.

const HEAD_BYTES = 65536
const TAIL_BYTES = 1048576

proc span(location: Path, offset: Int, limit: Int) -> Result[Str, Error] {
  let descriptor = unix.open_fd(location)?
  defer { unix.close_fd(descriptor)? }
  let _ = unix.seek_fd(descriptor, offset)?
  var parts: List[Bytes] = []
  var left = limit
  while left > 0 {
    let part = unix.read_fd(descriptor, left)?
    break when part.len() == 0
    parts += [part]
    left -= part.len()
  }
  Ok(bytes.concat(parts).decode_lossy())
}

## The last bytes of a file, or nothing when it cannot be read.
export proc tail(location: Path, limit: Int) -> Str {
  let size = (fs.stat(location, follow_symlinks: true) ?? { |_| return "" }).size
  span(location, if size > limit { size - limit } else { 0 }, limit) ?? ""
}

## The whole lines among the first 64 KiB and the last 1 MiB of a log.
export proc lines(location: Path) -> Result[List[Str], Error] {
  let size = fs.stat(location, follow_symlinks: true)?.size
  return Ok(span(location, 0, size)?.split("\n")) when size <= HEAD_BYTES + TAIL_BYTES
  let start = span(location, 0, HEAD_BYTES)?.split("\n")
  let end = span(location, size - TAIL_BYTES - 1, TAIL_BYTES + 1)?.split("\n")
  Ok(start[..-1] + end[1..])
}

## When a file was last written, in epoch milliseconds, or null when it cannot be read.
export proc modified(location: Path) -> Int? {
  let stat = fs.stat(location, follow_symlinks: true) ?? { |_| return null }
  stat.mtime_ns / 1000000
}
