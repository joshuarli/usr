##! HTTP below `sync_fetch`: the runtime's own client or, on a CPU the runtime's TLS cannot run on, the system curl with the same limits and typed failures.
##!
##! curl reads the URL and headers from standard input, so neither a credential nor a signed URL reaches its arguments. It ignores curlrc files, verifies TLS like any curl and drops the Authorization header when a redirect leaves the origin. Its connect timeout covers the TLS handshake too.

## One header of a request or a response.
export type Header = {name: Str, value: Str}

## One response: `net.request`'s status, final URL and headers; the body is empty after a download.
export type Answer = {status: Int, effective_url: Str, headers: List[Header], body: Bytes}

const DEFAULT_REDIRECTS = 3
# Runs curl so that it stops with this process, which a hangup ends at once without stopping its children.
const TIED_CURL = "linux.set_parent_death_signal(15)?\nunix.exec(process.command_argv(\"curl\", [\"curl\"] + args))?\n"

## Whether `bootstrap/xsh-run` chose the plain x86-64 runtime for this CPU. There the runtime's HTTP (plain HTTP too), SSH and signatures fail, and the owned x86-64-v3 programs do not run beside it.
export proc portable() -> Result[Bool, Error] {
  Ok(env.get_or("SYNC_CPU", "")? == "portable")
}

## `net.request` for a request that sets `fail_status`.
export proc request(sent: Record) -> Result[Answer, Error] {
  if !portable()? {
    let found = net.request(sent)?
    return Ok(Answer(status: found.status, effective_url: found.effective_url, headers: found.headers, body: found.body))
  }
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let kept = fp"{scratch.host_path()?}/body"
  let answer = curl(sent, kept)?
  Ok({...answer, body: kept.read_bytes()?})
}

## `net.download` for a request that sets `fail_status`: `dest` is published whole or not at all.
export proc download(sent: Record) -> Result[Answer, Error] {
  if !portable()? {
    let found = net.download(sent)?
    return Ok(Answer(status: found.status, effective_url: found.effective_url, headers: found.headers, body: b""))
  }
  let dest = sent.get("dest")?.require(Path)?
  let part = fs.temp_sibling(dest)?
  defer { let _ = part.remove() }
  let answer = curl(sent, part)?
  part.rename(to: dest, overwrite: (sent.get("overwrite") ?? false).require(Bool)?)?
  Ok(answer)
}

proc duration(sent: Record, name: Str) -> Result[Duration?, Error] {
  return Ok(null) when !(sent.get(name) is Ok(_))
  Ok(sent.get(name)?.require(Duration)?)
}

pure seconds(given: Duration) -> Str {
  let milliseconds = given / 1ms
  f"{milliseconds / 1000}.{f"{1000 + milliseconds % 1000}".byte_slice(1, 3)}"
}

# One line of a curl config file.
proc option(name: Str, value: Str) -> Result[Str, Error] {
  if regex.compile("[\\x00-\\x1f\\x7f]")?.matches(value) { return Err(NetError.Other(f"a control character in the {name} of a request", status: null)) }
  Ok(f"{name} = \"" + value.replace("\\", with: "\\\\").replace("\"", with: "\\\"") + "\"\n")
}

proc curl(sent: Record, body: Path) -> Result[Answer, Error] {
  let url = sent.get("url")?.require(Str)?
  let limit = sent.get("max_body_bytes")?.require(Int)?
  let redirects = (sent.get("redirects") ?? DEFAULT_REDIRECTS).require(Int)?
  var config = option("url", url)?
  for header in sent.get("headers")?.require(List[Header])? { config += option("header", f"{header.name}: {header.value}")? }
  var words = ["--disable", "--config", "-", "--silent", "--show-error", "--fail", "--globoff", "--proto", "=http,https", "--proto-redir", "=http,https",
               "--write-out", "%{response_code}\n%{time_connect}\n%{url_effective}\n%{header_json}"]
  if (sent.get("method") ?? "GET").require(Str)? == "HEAD" {
    body.write(b"")?
    words += ["--head", "--output", "/dev/null"]
  } else {
    words += ["--output", body.display(), "--max-filesize", f"{limit}"]
  }
  if redirects > 0 { words += ["--location", "--max-redirs", f"{redirects}"] }
  if let given = duration(sent, "connect_timeout")? { words += ["--connect-timeout", seconds(given)] }
  if let given = duration(sent, "timeout")? { words += ["--max-time", seconds(given)] }
  if let given = duration(sent, "body_idle_timeout")? { words += ["--speed-limit", "1", "--speed-time", if given < 1s { "1" } else { f"{given / 1s}" }] }
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let launcher = fp"{scratch.host_path()?}/curl.xsh"
  launcher.write(TIED_CURL)?
  let xsh = p"/proc/self/exe".resolve()?.display()
  let ran = process.capture(process.command_argv(xsh, [xsh, launcher.display(), "--"] + words, stdin: bytes.from_text(config)))?
  let told = ran.stdout.utf8()?.split("\n", maxsplit: 3)
  if told.len() < 4 { return Err(error.failure(f"this CPU needs the system curl for downloads: {ran.stderr.decode_lossy().trim()}")) }
  let status = told[0].parse_int()?
  let code = ran.status.shell_code()?
  if status >= 400 or (code == 0 and status >= 300 and redirects > 0) { return Err(NetError.Status(f"HTTP status {status}", status: status)) }
  if code != 0 { return Err(failed(code, told[1].parse_float()? > 0.0, limit, ran.stderr.decode_lossy().trim())) }
  if !(fs.stat(body) is Ok(_)) { body.write(b"")? }
  if fs.stat(body)?.size > limit { return Err(failed(63, true, limit, "")) }
  var headers: List[Header] = []
  for pair in json.decode(told[3])?.require(Map[List[Str]])? {
    for value in pair.value { headers = headers.push(Header(name: pair.key, value: value)) }
  }
  Ok(Answer(status: status, effective_url: told[2], headers: headers, body: b""))
}

# The typed failure net reports for what curl's exit code means.
pure failed(code: Int, connected: Bool, limit: Int, said: Str) -> Error {
  match code {
    5 | 6 => NetError.Dns(said, status: null)
    7 => NetError.Connect(said, status: null)
    18 | 55 | 56 => NetError.Io(said, status: null)
    23 => NetError.Write(said, status: null)
    28 => if connected { NetError.Timeout(said, status: null) } else { NetError.ConnectTimeout(said, status: null) }
    35 => NetError.Tls(said, status: null)
    47 => NetError.Redirect(said, status: null)
    51 | 60 => NetError.Certificate(said, status: null)
    52 => NetError.EmptyReply(said, status: null)
    63 => NetError.Other(f"response body exceeds {limit} bytes", status: null)
    77 => NetError.TrustStore(said, status: null)
    1 | 3 => NetError.Unsupported(said, status: null)
    else => NetError.Other(said, status: null)
  }
}
