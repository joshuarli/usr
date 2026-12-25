##! HTTPS loopback fixture for the XSH acquisition tests: serves the routes `test_xsh_acquire` pins through `net.listen` and `tls_accept` until its parent stops it.
##!
##! `/echo` answers with the Authorization, User-Agent and Range headers it was sent, and `/cross` redirects there under another host name.
##!
##! Accepts one connection at a time. A stalled response writes its headers and first 1000 bytes, marks the request file, then waits for the client to leave so the next connection can be served.

proc read_request(connection: TcpConnection) [net, error] -> Result[Bytes, Error] {
  var request = b""
  while b"\r\n\r\n" not in request {
    let chunk = connection.recv(65536, timeout: 10s)?
    if chunk == b"" { break }
    request = bytes.concat([request, chunk])
  }
  Ok(request)
}

proc respond(connection: TcpConnection, status: Str, location: Str, body: Bytes) [net, error] -> Result[Unit, Error] {
  let location_line = if location == "" { "" } else { f"Location: {location}\r\n" }
  let head = f"HTTP/1.1 {status}\r\n{location_line}Content-Length: {body.len()}\r\nConnection: close\r\n\r\n"
  let sent = connection.send(bytes.concat([bytes.from_text(head), body]), timeout: 30s)
  let _ = connection.close()
  match sent {
    Ok(_) => Ok(())
    Err(_) => Ok(())
  }
}

# The value a request gives a header, or - for none.
proc sent_header(request: Str, name: Str) -> Str {
  for line in request.split("\r\n") {
    if line.lower().starts_with(f"{name}:") { return line.split(":", maxsplit: 1)[1].trim() }
  }
  "-"
}

proc raw(connection: TcpConnection, answer: Str, body: Bytes) [net, error] -> Result[Unit, Error] {
  let _ = connection.send(bytes.concat([bytes.from_text(answer), body]), timeout: 30s)
  let _ = connection.close()
  Ok(())
}

proc silent(connection: TcpConnection) [net, error] -> Result[Unit, Error] {
  let _ = connection.recv(1, timeout: 20s)
  let _ = connection.close()
  Ok(())
}

proc stall(connection: TcpConnection, wheel: Bytes, marker: Path) [net, fs, time, error] -> Result[Unit, Error] {
  marker.write("stalled\n")?
  let head = f"HTTP/1.1 200 OK\r\nContent-Length: {wheel.len()}\r\nConnection: close\r\n\r\n"
  let prefix = wheel[0..1000]
  let sent = connection.send(bytes.concat([bytes.from_text(head), prefix]), timeout: 30s)
  match sent {
    Ok(_) => {
      let deadline = time.monotonic()? + 300000000000
      while time.monotonic()? < deadline {
        match connection.recv(4096, timeout: 100ms) {
          Ok(chunk) => { if chunk == b"" { break } }
          Err(failure) => {
            if failure is Timeout { continue }
            break
          }
        }
      }
    }
    Err(_) => {}
  }
  let _ = connection.close()
  Ok(())
}

proc handle(connection: TcpConnection, port: Int, leaf: Path, key: Path, wheel: Bytes, marker: Path) [net, fs, time, error] -> Result[Unit, Error] {
  match connection.tls_accept(cert_chain: leaf, key: key, timeout: 10s) {
    Ok(_) => {}
    Err(_) => {
      let _ = connection.close()
      return Ok(())
    }
  }
  let request = match read_request(connection) {
    Ok(found) => found
    Err(_) => {
      let _ = connection.close()
      return Ok(())
    }
  }
  let text = match request.utf8() {
    Ok(found) => found
    Err(_) => {
      let _ = connection.close()
      return Ok(())
    }
  }
  let line = text.split("\n")[0].trim_end()
  let pieces = line.split(" ")
  if pieces.len() < 2 {
    return respond(connection, "400 Bad Request", "", bytes.from_text(""))
  }
  let target = pieces[1]
  let origin = f"https://127.0.0.1:{port}"
  let oversized = bytes.concat([wheel, bytes.from_text("x")])
  match target {
    "/wheel" => respond(connection, "200 OK", "", wheel)
    "/relative" => respond(connection, "302 Found", "/wheel", bytes.from_text(""))
    "/absolute" => respond(connection, "302 Found", f"{origin}/relative", bytes.from_text(""))
    "/missing" => respond(connection, "404 Not Found", "", bytes.from_text(""))
    "/oversized" => respond(connection, "200 OK", "", oversized)
    "/downgrade" => respond(connection, "302 Found", f"http://127.0.0.1:{port}/plain", bytes.from_text(""))
    "/echo" => {
      let seen = [sent_header(text, name) for name in ["authorization", "user-agent", "range"]].join(separator: "|")
      raw(connection, f"HTTP/1.1 200 OK\r\nETag: \"seen\"\r\nContent-Length: {if pieces[0] == "HEAD" { 1000000 } else { seen.byte_len() }}\r\nConnection: close\r\n\r\n", bytes.from_text(if pieces[0] == "HEAD" { "" } else { seen }))
    }
    "/cross" => respond(connection, "302 Found", f"https://localhost:{port}/echo", bytes.from_text(""))
    "/same" => respond(connection, "302 Found", "/echo", bytes.from_text(""))
    "/loop" => respond(connection, "302 Found", "/loop", bytes.from_text(""))
    "/empty" => respond(connection, "200 OK", "", bytes.from_text(""))
    "/unavailable" => respond(connection, "503 Service Unavailable", "", oversized)
    "/not-modified" => raw(connection, "HTTP/1.1 304 Not Modified\r\nConnection: close\r\n\r\n", b"")
    "/unsized" => raw(connection, "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n", oversized)
    "/truncated" => raw(connection, f"HTTP/1.1 200 OK\r\nContent-Length: {wheel.len()}\r\nConnection: close\r\n\r\n", wheel[0..1000])
    "/no-reply" => raw(connection, "", b"")
    "/silent" => silent(connection)
    "/stalled" => stall(connection, wheel, marker)
    else => respond(connection, "404 Not Found", "", bytes.from_text(""))
  }
}

proc serve(arguments: List[Str]) [net, fs, time, error] -> Result[Unit, Error] {
  if arguments.len() < 5 { return Err(error.failure("usage: xsh_acquire_server.xsh PORT_FILE LEAF KEY WHEEL MARKER")) }
  let port_file = Path(arguments[0])
  let leaf = Path(arguments[1])
  let key = Path(arguments[2])
  let wheel = Path(arguments[3]).read_bytes()?
  let marker = Path(arguments[4])
  let listener = net.listen("127.0.0.1", 0)?
  let port = listener.port
  port_file.write(f"{port}\n")?
  while true {
    let connection = match listener.accept() {
      Ok(found) => found
      Err(_) => { break }
    }
    let _ = handle(connection, port, leaf, key, wheel, marker)
  }
  Ok(())
}

match serve(args) {
  Ok(_) => {}
  Err(failure) => {
    eprint f"{failure.message}\n"
    exit 1
  }
}
