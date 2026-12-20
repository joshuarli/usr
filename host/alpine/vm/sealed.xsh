##! What an exported disk may not hold of the machine that built it, and how that is removed and looked for. `erase` and `findings` work on the disk's mounted filesystems; `clear_unused` and `scan` on the raw disk, while no machine uses it.

## Why a disk does not pass: it is not laid out as expected, or it still holds something.
export error SealError = Invalid(message: Str) | Unsealed(message: Str)

## Something that the raw disk may not hold, and the byte at which it starts.
export type Found = {what: Str, at: Int}
## A text that a build put on its disk as WHAT, so that nothing but a working seal can make the disk pass.
export type Canary = {what: Str, text: Str}
type State = {what: Str, paths: List[Str]}
type Extent = {start: Int, end: Int}
type Partition = {start: Int, end: Int, kind: Bytes}

## What `scan` calls a private key.
export const PRIVATE_KEY = "private key"
const UNUSED = "data in space that nothing uses"
# Paths below the root. One `*` in a name stands for any text. A directory stands for every file in it. The directory
# itself stays, because packages own some of them.
const STATE = [
  State(what: "SSH host key", paths: ["etc/ssh/ssh_host_*"]),
  State(what: "machine ID", paths: ["etc/machine-id", "var/lib/dbus/machine-id"]),
  State(what: "random seed", paths: ["var/lib/seedrng", "var/lib/urandom", "var/lib/random-seed", "var/lib/misc/random-seed"]),
  State(what: "enrollment", paths: ["var/lib/tailscale", "var/cache/tailscale", "var/lib/cloud"]),
  State(what: "DHCP lease", paths: ["var/lib/dhcpcd", "etc/dhcpcd.duid", "var/lib/dhcp", "var/lib/udhcpc"]),
  State(what: "clock drift", paths: ["var/lib/chrony"]),
  State(what: "log", paths: ["var/log"]),
  State(what: "shell history", paths: ["root/.*_history", "home/*/.*_history"]),
  State(what: "old account file", paths: ["etc/passwd-", "etc/shadow-", "etc/group-", "etc/gshadow-"]),
  State(what: "package cache", paths: ["var/cache/apk"]),
  # QEMU's firmware keeps its variables in this file when it can, and takes its boot order from there on another machine.
  State(what: "firmware variables", paths: ["boot/efi/NvVars"]),
  State(what: "build-time file", paths: ["root/install.log", "etc/fstab.old", "tmp", "var/tmp"]),
]
const KEY_TEXT_LIMIT = 1048576
const KEY_LABELS = ["", "OPENSSH ", "RSA ", "EC ", "DSA ", "ENCRYPTED "]
# A line break may be written as `\n` and a slash as `\/`, as in the JSON of a cloud credential. JSON within JSON has more backslashes.
const KEY_BODY = r"^([[:space:]]|\\+[rn])+(([A-Za-z0-9+/]|\\+/){40}|Proc-Type: )"
const SECTOR = 512
const CHUNK = 4194304
# Longer than anything that `scan` looks for, so that nothing is missed between two reads.
const OVERLAP = 256
const SWAP_HEADER = 4096
# Partition types as a partition table holds them: 0657FD6D-A4AB-43C4-84E5-0933C84B4F4F and C12A7328-F81F-11D2-BA4B-00A0C93EC93B.
const SWAP = b"\x6d\xfd\x57\x06\xab\xa4\xc4\x43\x84\xe5\x09\x33\xc8\x4b\x4f\x4f"
const EFI_SYSTEM = b"\x28\x73\x2a\xc1\x1f\xf8\xd2\x11\xba\x4b\x00\xa0\xc9\x3e\xc9\x3b"

proc files_below(top: Path) -> Result[List[Path], Error] {
  if fs.stat(top, follow_symlinks: false)?.kind != "dir" { return Ok([top]) }
  Ok([entry.path for entry in fs.walk(top, gitignore: false, hidden: true)? if entry.kind != "dir"])
}

pure name_matches(name: Str, pattern: Str) -> Bool {
  let parts = pattern.split("*")
  if parts.len() == 1 { return name == pattern }
  name.byte_len() >= pattern.byte_len() - 1 and name.starts_with(parts[0]) and name.ends_with(parts[1])
}

# What PATTERN names below ROOT. A symbolic link on the way is an error: it can lead out of ROOT, and what it leads to
# would be neither removed nor found.
proc named(root: Path, pattern: Str) -> Result[List[Path], Error] {
  var found = [root]
  for part in pattern.split("/") {
    var next: List[Path] = []
    for directory in found {
      if fs.stat(directory, follow_symlinks: false)?.kind != "dir" { continue }
      for entry in fs.children(directory, ordered: true)? {
        if !name_matches(entry.name, part) { continue }
        if entry.kind == "symlink" {
          return Err(SealError.Invalid(f"{entry.path.relative_to(root)} is a symbolic link, so {pattern} cannot be checked"))
        }
        next += [entry.path]
      }
    }
    found = next
  }
  Ok(found)
}

proc state_files(root: Path, state: State) -> Result[List[Path], Error] {
  Ok([file for pattern in state.paths for top in named(root, pattern)? for file in files_below(top)?])
}

# `!` before a hash locks the account but still carries the hash.
pure has_password(field: Str) -> Bool {
  !rx"^([!*]+|x)$".matches(field)
}

pure without_password(line: Str) -> Str {
  let fields = line.split(":")
  if fields.len() < 2 or !has_password(fields[1]) { return line }
  ([fields[0], "*"] + fields[2..]).join(":")
}

# Where the needle is first found at or after START.
pure position(data: Bytes, needle: Bytes, start: Int) -> Int? {
  if needle not in data[start..] { return null }
  # The shortest part that holds the needle ends with it.
  var low = start + needle.len()
  var high = data.len()
  while low < high {
    let middle = (low + high) / 2
    if needle in data[start..middle] { high = middle } else { low = middle + 1 }
  }
  low - needle.len()
}

# Programs contain the first line of a key too, but no key after it.
proc private_keys(data: Bytes) -> Result[List[Int], Error] {
  var found: List[Int] = []
  for label in KEY_LABELS {
    let first_line = bytes.from_text(f"-----BEGIN {label}PRIVATE KEY-----")
    var at = position(data, first_line, 0)
    while at != null {
      let after = data[at + first_line.len()..at + OVERLAP]
      let body = after[..position(after, b"\0", 0) ?? after.len()]
      if !regex.find_bytes(KEY_BODY, body, true)?.is_empty() { found += [at] }
      at = position(data, first_line, at + 1)
    }
  }
  Ok(found)
}

## Remove everything below ROOT that must differ between machines or stay secret. No account keeps a password.
export proc erase(root: Path) -> Result[Unit, Error] {
  for state in STATE {
    for file in state_files(root, state)? { file.remove()? }
  }
  let _ = named(root, "etc/shadow")?
  let shadow = fp"{root}/etc/shadow"
  shadow.write([without_password(line) + "\n" for line in shadow.read_text()?.lines()].join(""))
}

## Everything below ROOT that `erase` removes, and every private key wherever it is.
export proc findings(root: Path) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for state in STATE { found += [f"{state.what} {file.relative_to(root)}" for file in state_files(root, state)?] }
  for name in ["etc/passwd", "etc/shadow", "etc/group", "etc/gshadow"] {
    let files = named(root, name)?
    let of_groups = name in ["etc/group", "etc/gshadow"]
    if files.is_empty() and !of_groups { return Err(SealError.Invalid(f"{root} has no {name}")) }
    for file in files {
      for line in file.read_text()?.lines() {
        let fields = line.split(":")
        # An account with an empty field needs no password, but a group with one has none.
        if line == "" or (of_groups and fields.len() > 1 and fields[1] == "") { continue }
        if fields.len() < 2 or has_password(fields[1]) { found += [f"password of {fields[0]} in {name}"] }
      }
    }
  }
  for entry in fs.walk(root, gitignore: false, hidden: true)? {
    if entry.kind == "file" and entry.size <= KEY_TEXT_LIMIT and !private_keys(entry.path.read_bytes()?)?.is_empty() {
      found += [f"{PRIVATE_KEY} {entry.path.relative_to(root)}"]
    }
  }
  Ok(found)
}

# The parts of an extent that are not holes, in pieces that can be read whole.
proc stored(disk: Path, wanted: Extent) -> Result[List[Extent], Error] {
  var pieces: List[Extent] = []
  for data in fs.data_ranges(disk)? {
    var start = if data.offset > wanted.start { data.offset } else { wanted.start }
    let end = if data.offset + data.length < wanted.end { data.offset + data.length } else { wanted.end }
    while start < end {
      let next = if end - start > CHUNK { start + CHUNK } else { end }
      pieces += [Extent(start:, end: next)]
      start = next
    }
  }
  Ok(pieces)
}

# XFS sets a few free blocks of each allocation group aside for its own trees. They still hold what was deleted from
# them, and a discard does not reach them.
proc set_aside(disk: Path, start: Int) -> Result[List[Extent], Error] {
  let super = bytes.read_at(disk, start, 104)?
  let block = bytes.unpack_be(super, 4, 4)?
  let group = bytes.unpack_be(super, 4, 84)? * block
  let sector = bytes.unpack_be(super, 2, 102)?
  var found: List[Extent] = []
  for number in range(bytes.unpack_be(super, 4, 88)?) {
    let base = start + number * group
    let space = bytes.read_at(disk, base + sector, sector)?
    let blocks = bytes.read_at(disk, base + 3 * sector, sector)?
    if !space.starts_with(b"XAGF") or !blocks.starts_with(b"XAFL") {
      return Err(SealError.Invalid(f"{disk} has no list of free blocks in allocation group {number} of the filesystem at byte {start}"))
    }
    let slots = (sector - 36) / 4
    let first = bytes.unpack_be(space, 4, 40)?
    for i in range(bytes.unpack_be(space, 4, 48)?) {
      let at = base + bytes.unpack_be(blocks, 4, 36 + (first + i) % slots * 4)? * block
      found += [Extent(start: at, end: at + block)]
    }
  }
  Ok(found)
}

# What belongs to no file, and what no discard by a filesystem reaches: the space between the partition tables and
# around the partitions, swap after its header, and the blocks that XFS sets aside.
proc unused(disk: Path) -> Result[List[Extent], Error] {
  let header = bytes.read_at(disk, SECTOR, 92)?
  if !header.starts_with(b"EFI PART") { return Err(SealError.Invalid(f"{disk} has no GUID partition table")) }
  let table = bytes.unpack_le(header, 8, 72)? * SECTOR
  let width = bytes.unpack_le(header, 4, 84)?
  let length = bytes.unpack_le(header, 4, 80)? * width
  let entries = bytes.read_at(disk, table, length)?
  var partitions: List[Partition] = []
  for row in range(length / width) {
    let at = row * width
    let kind = entries[at..at + 16]
    if kind == bytes.zero(16)? { continue }
    partitions += [Partition(start: bytes.unpack_le(entries, 8, at + 32)? * SECTOR, end: (bytes.unpack_le(entries, 8, at + 40)? + 1) * SECTOR, kind:)]
  }
  var found: List[Extent] = []
  var from = table + length
  for partition in partitions |> sort-by { |each| each.start } {
    found += [Extent(start: from, end: partition.start)]
    if partition.kind == SWAP {
      if bytes.read_at(disk, partition.start + SWAP_HEADER - 10, 10)? != b"SWAPSPACE2" {
        return Err(SealError.Invalid(f"{disk} has a swap partition without swap at byte {partition.start}"))
      }
      found += [Extent(start: partition.start + SWAP_HEADER, end: partition.end)]
    } else if bytes.read_at(disk, partition.start, 4)? == b"XFSB" {
      found += set_aside(disk, partition.start)?
    } else if partition.kind != EFI_SYSTEM {
      return Err(SealError.Invalid(f"{disk} has a partition that is neither swap, the EFI system partition nor XFS at byte {partition.start}"))
    }
    from = partition.end
  }
  # The second table is directly before its header.
  Ok(found + [Extent(start: from, end: bytes.unpack_le(header, 8, 32)? * SECTOR - length)])
}

## Zero the parts of the raw disk that a filesystem cannot discard: swap, the space around the partitions, and free blocks that XFS sets aside.
export proc clear_unused(disk: Path) -> Result[Unit, Error] {
  for extent in unused(disk)? {
    for piece in stored(disk, extent)? { let _ = bytes.zero_at(disk, piece.start, piece.end - piece.start)? }
  }
  Ok()
}

## Every private key and canary in the raw disk, also in space that no file uses, and everything in the parts that `clear_unused` zeroes.
export proc scan(disk: Path, canaries: List[Canary]) -> Result[List[Found], Error] {
  let size = disk.metadata()?.size
  var found: List[Found] = []
  for piece in stored(disk, Extent(start: 0, end: size))? {
    let length = piece.end - piece.start
    let end = if piece.end + OVERLAP < size { piece.end + OVERLAP } else { size }
    let data = bytes.read_at(disk, piece.start, end - piece.start)?
    found += [Found(what: PRIVATE_KEY, at: piece.start + at) for at in private_keys(data)? if at < length]
    for canary in canaries {
      let at = position(data, bytes.from_text(canary.text), 0)
      if at != null and at < length { found += [Found(what: canary.what, at: piece.start + at)] }
    }
  }
  for extent in unused(disk)? {
    for piece in stored(disk, extent)? {
      let data = bytes.read_at(disk, piece.start, piece.end - piece.start)?
      let zeros = bytes.repeat_prefix_count(data, b"\0")?
      if zeros < data.len() { found += [Found(what: UNUSED, at: piece.start + zeros)] }
    }
  }
  Ok(found)
}
