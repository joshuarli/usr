##! Answer one HTTP request of a guest that installs packages. QEMU starts this for each connection, which is its standard input and output.
##! Usage: serve.xsh LIST STORE REFUSED [MIRROR]. Serves the paths in LIST from STORE and writes every other request to REFUSED. With MIRROR, a path that is not in LIST is downloaded from there and added to it.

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

# The digest that stands for PATH, or an empty text when the guest may not have it.
proc digest_for(list: Path, kept: Path, path: Str) -> Result[Str, Error] {
  if !store.valid_path(path) { return Ok("") }
  let known = store.parse(list.read_text()?)?
  if path in known { return known.get(path) }
  if args.len() < 4 { return Ok("") }
  match store.fetch(kept, f"{args[3]}/{path}") {
    Ok(sha256) => {
      add_line(list, f"{path} {sha256}")?
      Ok(sha256)
    }
    Err(_) => Ok("")
  }
}

proc main() -> Result[Unit, Error] {
  let words = request_line()?.split(" ")
  let target = if words.len() == 3 and words[0] in ["GET", "HEAD"] { words[1].percent_decode()? } else { "" }
  let sha256 = if target.starts_with(PREFIX) { digest_for(fp"{args[0]}", fp"{args[1]}", target[PREFIX.count_chars()..])? } else { "" }
  if sha256 == "" {
    add_line(fp"{args[2]}", words.join(" "))?
    return send(bytes.from_text("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"))
  }
  let found = store.checked(fp"{args[1]}", sha256)?
  send(bytes.from_text(f"HTTP/1.1 200 OK\r\nContent-Length: {found.metadata()?.size}\r\nConnection: close\r\n\r\n"))?
  if words[0] == "HEAD" { return Ok(()) }
  let fd = unix.open_fd(found)?
  defer { let _ = unix.close_fd(fd) }
  loop {
    let data = unix.read_fd(fd, CHUNK)?
    if data.len() == 0 { break }
    send(data)?
  }
  Ok()
}

match main() {
  Ok(_) => exit 0
  Err(_) => exit 1
}
