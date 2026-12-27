##! Send the transport cases of test_xsh_acquire.xsh to its HTTPS fixture server through sync_net and print one line per case, so the runtime's client and the system curl (SYNC_CPU=portable) can be compared.
##!
##! Usage: test_net_driver.xsh ORIGIN BODY_LIMIT DIRECTORY

use sync_net

const AUTHORIZED = [{name: "User-Agent", value: "usr-sync"}, {name: "Authorization", value: "Bearer \"quoted\\secret"}]

pure variant(failure: Error) -> Str {
  match failure {
    NetError.Dns {..} => "Dns"
    NetError.Connect {..} => "Connect"
    NetError.ConnectTimeout {..} => "ConnectTimeout"
    NetError.Timeout {..} => "Timeout"
    NetError.Tls {..} => "Tls"
    NetError.Certificate {..} => "Certificate"
    NetError.EmptyReply {..} => "EmptyReply"
    NetError.Status {status} => f"Status {status ?? 0}"
    NetError.Redirect {..} => "Redirect"
    NetError.Unsupported {..} => "Unsupported"
    NetError.Io {..} => "Io"
    NetError.Other {..} => if "exceeds" in failure.message { failure.message } else { "Other" }
    else => "another family"
  }
}

proc told(name: Str, result: Result[sync_net.Answer, Error], body: Bytes) -> Result[Unit, Error] {
  match result {
    Ok(answer) => {
      let named = [f"{header.name.lower()}={header.value}" for header in answer.headers if header.name.lower() in ["etag", "location"]]
      print f"{name}: {answer.status} {answer.effective_url} {named.join(separator: " ")} {body.len()} {body.sha256().hex()}"
      if "echo" in answer.effective_url { print f"{name} sent: {body.decode_lossy()}" }
    }
    Err(failure) => print f"{name}: {variant(failure)}"
  }
  Ok()
}

proc asked(name: Str, sent: Record) -> Result[Unit, Error] {
  let result = sync_net.request(sent)
  let body = match result { Ok(answer) => answer.body
    Err(_) => b"" }
  told(name, result, body)
}

proc saved(name: Str, sent: Record, dest: Path) -> Result[Unit, Error] {
  let result = sync_net.download(sent)
  let kept = fs.stat(dest) is Ok(_)
  told(name, result, if kept { dest.read_bytes()? } else { b"" })?
  let mode = if kept { f"{fs.stat(dest)?.mode.bit_and(0o777)}" } else { "no file" }
  let beside = [entry.name for entry in fs.children(dest.parent(), ordered: true)? if entry.name.starts_with(".")]
  print f"{name} left: {mode} {beside.len()}"
  if kept { dest.remove()? }
  Ok()
}

let origin = args[0]
let limit = args[1].parse_int()?
let directory = Path(args[2])
let dest = fp"{directory}/body"
for path in ["/wheel", "/echo", "/same", "/cross", "/absolute", "/loop", "/empty", "/missing", "/unavailable", "/not-modified", "/oversized", "/unsized",
             "/truncated", "/no-reply"] {
  asked(f"get {path}", {url: origin + path, method: "GET", max_body_bytes: limit, fail_status: true, connect_timeout: 5s, timeout: 10s, headers: AUTHORIZED})?
  saved(f"download {path}", {url: origin + path, dest: dest, max_body_bytes: limit, fail_status: true, connect_timeout: 5s, tls_timeout: 5s,
                             headers_timeout: 5s, body_idle_timeout: 5s, headers: AUTHORIZED}, dest)?
}
asked("ranged", {url: f"{origin}/cross", method: "GET", max_body_bytes: 65536, fail_status: true, timeout: 10s, headers: AUTHORIZED + [{name: "Range", value: "bytes=0-0"}]})?
asked("head", {url: f"{origin}/same", method: "HEAD", max_body_bytes: 0, fail_status: true, timeout: 10s, headers: AUTHORIZED})?
asked("head missing", {url: f"{origin}/missing", method: "HEAD", max_body_bytes: 0, fail_status: true, timeout: 10s, headers: AUTHORIZED})?
for path in ["/wheel", "/relative", "/downgrade", "/missing"] {
  dest.write("previous")?
  saved(f"by hand {path}", {url: origin + path, dest: dest, overwrite: true, max_body_bytes: limit, fail_status: true, redirects: 0, redirect_limit: "return",
                            timeout: 10s, connect_timeout: 5s, body_idle_timeout: 5s, headers: AUTHORIZED}, dest)?
}
dest.write("previous")?
saved("existing", {url: f"{origin}/wheel", dest: dest, max_body_bytes: limit, fail_status: true, headers: AUTHORIZED}, dest)?
asked("silent", {url: f"{origin}/silent", method: "GET", max_body_bytes: limit, fail_status: true, connect_timeout: 5s, timeout: 1500ms, headers: AUTHORIZED})?
saved("silent download", {url: f"{origin}/silent", dest: dest, max_body_bytes: limit, fail_status: true, connect_timeout: 5s, tls_timeout: 2s, headers_timeout: 2s,
                          body_idle_timeout: 2s, headers: AUTHORIZED}, dest)?
saved("stalled", {url: f"{origin}/stalled", dest: dest, max_body_bytes: limit, fail_status: true, connect_timeout: 5s, body_idle_timeout: 2s, headers: AUTHORIZED}, dest)?
let named = origin.replace("127.0.0.1", with: "ip6-localhost")
for url in ["https://nonexistent.invalid/", "http://127.0.0.1:9/", "ftp://127.0.0.1/", named] {
  asked(f"get {url.replace(origin.split(":")[2], with: "PORT")}", {url: url, method: "GET", max_body_bytes: limit, fail_status: true, connect_timeout: 5s, timeout: 10s, headers: AUTHORIZED})?
}
asked("unroutable", {url: "https://192.0.2.1/", method: "GET", max_body_bytes: limit, fail_status: true, connect_timeout: 1s, timeout: 10s, headers: AUTHORIZED})?
asked("header injection", {url: f"{origin}/echo", method: "GET", max_body_bytes: limit, fail_status: true, timeout: 10s, headers: [{name: "User-Agent", value: "a\r\nX: y"}]})?
