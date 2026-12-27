##! Answer one HTTP request of a guest that installs packages. QEMU starts this for each connection, which is its standard input and output.
##! Usage: serve.xsh LIST STORE REFUSED [MIRROR]. Serves the paths in LIST from STORE and writes every request it cannot answer to REFUSED, with the reason. With MIRROR, a path that is not in LIST is downloaded from there, sent as it arrives, and added to it.

use store

const PREFIX = "/alpine/"
const CHUNK = 1048576

proc send(data: Bytes) -> Result[Unit, Error] {
  var rest = data
  while rest.len() > 0 {
    let sent = unix.write_fd(1, rest)?
    rest = rest.slice(sent, length: rest.len() - sent)
  }
  Ok()
}

proc request_line() -> Result[Str, Error] {
  var head = bytes.from_text("")
  while head.len() < 16384 {
    let more = unix.read_fd(0, 4096)?
    if more.len() == 0 { break }
    head = bytes.concat([head, more])
    let text = head.utf8()?
    if "\r\n\r\n" in text { return Ok(text.split("\r\n")[0]) }
  }
  Err(store.StoreError.Invalid("the request has no end"))
}

proc add_line(file: Path, line: Str) -> Result[Unit, Error] {
  let fd = unix.open_fd(file, write: true, flags: ["append"])?
  defer { let _ = unix.close_fd(fd) }
  let _ = unix.write_fd(fd, bytes.from_text(line + "\n"))?
  Ok()
}

# The path below the mirror's address that a request names.
pure requested(words: List[Str]) -> Result[Str, Error] {
  if words.len() != 3 or words[0] not in ["GET", "HEAD"] { return Err(store.StoreError.Invalid("not a request for a file")) }
  let target = words[1].percent_decode()?
  let path = if target.starts_with(PREFIX) { target[PREFIX.count_chars()..] } else { "" }
  if !store.valid_path(path) { return Err(store.StoreError.Invalid("not a path on the mirror")) }
  Ok(path)
}

# Without a length, the end of the connection ends the file. A guest checks what it installs against signed digests.
proc send_part(data: Bytes, at: Int) -> Result[Unit, Error] {
  if at == 0 { send(bytes.from_text("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n"))? }
  send(data)
}

proc send_file(found: Path, whole: Bool) -> Result[Unit, Error] {
  send(bytes.from_text(f"HTTP/1.1 200 OK\r\nContent-Length: {found.metadata()?.size}\r\nConnection: close\r\n\r\n"))?
  if !whole { return Ok(()) }
  let fd = unix.open_fd(found)?
  defer { let _ = unix.close_fd(fd) }
  loop {
    let data = unix.read_fd(fd, CHUNK)?
    if data.len() == 0 { break }
    send(data)?
  }
  Ok()
}

proc answer(words: List[Str], list: Path, kept: Path) -> Result[Unit, Error] {
  let path = requested(words)?
  let whole = words[0] == "GET"
  let known = store.parse(list.read_text()?)?
  if path in known { return send_file(store.checked(kept, known.get(path)?)?, whole) }
  if args.len() < 4 { return Err(store.StoreError.Missing("not in the lock")) }
  let address = f"{args[3]}/{path}"
  let sha256 = if whole { store.fetch(kept, address, take: send_part)? } else { store.fetch(kept, address)? }
  add_line(list, f"{path} {sha256}")?
  if whole { Ok() } else { send_file(store.checked(kept, sha256)?, whole) }
}

proc main() -> Result[Unit, Error] {
  let words = request_line()?.split(" ")
  match answer(words, fp"{args[0]}", fp"{args[1]}") {
    Ok(_) => Ok()
    Err(failure) => {
      add_line(fp"{args[2]}", f"{words.join(" ")}: {failure.message}")?
      # After the first bytes only the end of the connection can say that something is wrong.
      if let store.StoreError.Cut {message: _} = failure { return Ok(()) }
      send(bytes.from_text("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"))
    }
  }
}

match main() {
  Ok(_) => exit 0
  Err(_) => exit 1
}
