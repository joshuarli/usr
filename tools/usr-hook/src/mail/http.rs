//! The hub client of tools/mail/mail.py `Client.call`, for plain-HTTP reads: what
//! urllib sends, which failures it retries once, and the exact text main() prints.
//!
//! A failure this module models is `Flow::Fatal` with the reference's message.
//! What it does not model (a response that is not well-formed HTTP or JSON, a
//! redirect, a host name that does not resolve) is `Flow::Reference`; the
//! requests involved are idempotent reads, so the reference repeats them safely.

use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpStream, ToSocketAddrs};
use std::time::Duration;

use serde_json::Value;

use super::Flow;

const LINE_LIMIT: u64 = 65537;
const HEADER_LIMIT: usize = 100;
const BODY_LIMIT: u64 = 64 << 20;

pub struct Endpoint {
    host: String,
    port: u16,
    host_header: String,
}

impl Endpoint {
    /// `http://HOST[:PORT]` with an ASCII host name or IPv4 address and nothing else.
    pub fn parse(url: &str) -> Option<Endpoint> {
        let authority = url.strip_prefix("http://")?;
        let (host, port) = match authority.split_once(':') {
            Some((host, port)) => (host, Some(port)),
            None => (authority, None),
        };
        let name = !host.is_empty()
            && !host.starts_with(['-', '.'])
            && host.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-');
        if !name {
            return None;
        }
        let port = match port {
            None => 80,
            Some(digits) => {
                let canonical = !digits.starts_with('0') && digits.len() <= 5 && digits.bytes().all(|b| b.is_ascii_digit());
                if !canonical {
                    return None;
                }
                digits.parse::<u16>().ok()?
            }
        };
        let host_header = if port == 80 { host.to_string() } else { format!("{host}:{port}") };
        Some(Endpoint { host: host.to_string(), port, host_header })
    }
}

pub enum Request<'a> {
    Pending { identity: &'a str, after: i64 },
    OpenAsks { identity: &'a str },
}

impl Request<'_> {
    fn render(&self, endpoint: &Endpoint, token: &str) -> Vec<u8> {
        let (line, body) = match self {
            Request::Pending { identity, after } => {
                (format!("GET /pending?identity={}&after={after} HTTP/1.1", identity.replace('/', "%2F")), None)
            }
            Request::OpenAsks { identity } => {
                let body = format!("{{\"op\": \"open_asks\", \"identity\": \"{identity}\"}}");
                ("POST /command HTTP/1.1".to_string(), Some(body))
            }
        };
        let mut head = format!(
            "{line}\r\nAccept-Encoding: identity\r\nHost: {}\r\nUser-Agent: usr-hook\r\nConnection: close\r\nContent-Type: application/json\r\nAuthorization: Bearer {token}\r\n",
            endpoint.host_header
        );
        if let Some(body) = &body {
            head.push_str(&format!("Content-Length: {}\r\n", body.len()));
        }
        head.push_str("\r\n");
        head.push_str(body.as_deref().unwrap_or(""));
        head.into_bytes()
    }
}

/// How an attempt failed: `retry` marks what the reference's `except (TimeoutError, ConnectionError, URLError)` retries.
enum Fail {
    Transport { message: String, retry: bool },
    Odd,
}

/// `str(OSError(errno))`: `[Errno N] text`, with the C library's text like Python's.
pub fn errno_message(errno: i32) -> String {
    // SAFETY: strerror returns a pointer to a NUL-terminated string that outlives this call.
    let text = unsafe { libc::strerror(errno) };
    // SAFETY: text is non-null and NUL-terminated, per strerror.
    let text = unsafe { std::ffi::CStr::from_ptr(text) };
    format!("[Errno {errno}] {}", text.to_string_lossy())
}

fn timed_out(error: &std::io::Error) -> bool {
    match error.raw_os_error() {
        Some(errno) => errno == libc::EAGAIN || errno == libc::EWOULDBLOCK,
        None => matches!(error.kind(), std::io::ErrorKind::TimedOut | std::io::ErrorKind::WouldBlock),
    }
}

/// `str(OSError)` as Python prints it.
fn reason(error: &std::io::Error) -> Option<String> {
    if timed_out(error) {
        return Some("timed out".to_string());
    }
    error.raw_os_error().map(errno_message)
}

/// An error before the response: urllib wraps every OSError there in a URLError.
fn before_response(error: &std::io::Error) -> Fail {
    match reason(error) {
        Some(text) => Fail::Transport { message: format!("<urlopen error {text}>"), retry: true },
        None => Fail::Odd,
    }
}

/// An error while reading the response: only TimeoutError and ConnectionError are retried.
fn during_response(error: &std::io::Error) -> Fail {
    if timed_out(error) {
        return Fail::Transport { message: "timed out".to_string(), retry: true };
    }
    match error.raw_os_error() {
        Some(errno) => {
            let retry = matches!(
                errno,
                libc::EPIPE | libc::ESHUTDOWN | libc::ECONNABORTED | libc::ECONNREFUSED | libc::ECONNRESET | libc::ETIMEDOUT
            );
            Fail::Transport { message: errno_message(errno), retry }
        }
        None => Fail::Odd,
    }
}

enum Framing {
    Length(u64),
    Chunked,
    Close,
}

struct Reply {
    status: u16,
    framing: Framing,
    stream: BufReader<TcpStream>,
}

fn read_line(stream: &mut BufReader<TcpStream>) -> Result<Option<Vec<u8>>, Fail> {
    let mut line = Vec::new();
    match stream.by_ref().take(LINE_LIMIT).read_until(b'\n', &mut line) {
        Ok(0) => Ok(None),
        Ok(_) if line.last() == Some(&b'\n') => Ok(Some(line)),
        Ok(_) => Err(Fail::Odd),
        Err(error) => Err(during_response(&error)),
    }
}

fn trim_line(mut line: Vec<u8>) -> Vec<u8> {
    while matches!(line.last(), Some(b'\n' | b'\r')) {
        line.pop();
    }
    line
}

fn connect(endpoint: &Endpoint, timeout: Duration) -> Result<TcpStream, Fail> {
    let addresses: Vec<_> = (endpoint.host.as_str(), endpoint.port).to_socket_addrs().map_err(|_| Fail::Odd)?.collect();
    let mut last = None;
    for address in addresses {
        match TcpStream::connect_timeout(&address, timeout) {
            Ok(stream) => return Ok(stream),
            Err(error) => last = Some(error),
        }
    }
    match last {
        Some(error) => Err(before_response(&error)),
        None => Err(Fail::Odd),
    }
}

fn send(endpoint: &Endpoint, request: &[u8], timeout: Duration) -> Result<Reply, Fail> {
    let mut stream = connect(endpoint, timeout)?;
    stream.set_read_timeout(Some(timeout)).map_err(|e| before_response(&e))?;
    stream.set_write_timeout(Some(timeout)).map_err(|e| before_response(&e))?;
    stream.write_all(request).map_err(|e| before_response(&e))?;
    let mut stream = BufReader::new(stream);
    let Some(status_line) = read_line(&mut stream)? else {
        return Err(Fail::Transport { message: "Remote end closed connection without response".to_string(), retry: true });
    };
    let status_line = trim_line(status_line);
    let text = std::str::from_utf8(&status_line).map_err(|_| Fail::Odd)?;
    let mut parts = text.splitn(3, ' ');
    let version = parts.next().unwrap_or("");
    let code = parts.next().ok_or(Fail::Odd)?;
    if !(version == "HTTP/1.1" || version == "HTTP/1.0") || code.len() != 3 || !code.bytes().all(|b| b.is_ascii_digit()) {
        return Err(Fail::Odd);
    }
    let status: u16 = code.parse().map_err(|_| Fail::Odd)?;
    if status < 200 {
        return Err(Fail::Odd);
    }
    let mut length = None;
    let mut chunked = false;
    for count in 0.. {
        let line = trim_line(read_line(&mut stream)?.ok_or(Fail::Odd)?);
        if line.is_empty() {
            break;
        }
        if count >= HEADER_LIMIT || line[0] == b' ' || line[0] == b'\t' {
            return Err(Fail::Odd);
        }
        let text = std::str::from_utf8(&line).map_err(|_| Fail::Odd)?;
        let (name, value) = text.split_once(':').ok_or(Fail::Odd)?;
        let (name, value) = (name.trim().to_ascii_lowercase(), value.trim());
        if name == "content-length" && length.is_none() {
            length = Some(value.parse::<u64>().map_err(|_| Fail::Odd)?);
        } else if name == "transfer-encoding" {
            chunked = value.eq_ignore_ascii_case("chunked");
            if !chunked {
                return Err(Fail::Odd);
            }
        }
    }
    let framing = match (status, chunked, length) {
        (204 | 304, _, _) => Framing::Length(0),
        (_, true, _) => Framing::Chunked,
        (_, false, Some(length)) => Framing::Length(length),
        (_, false, None) => Framing::Close,
    };
    Ok(Reply { status, framing, stream })
}

fn exact(stream: &mut BufReader<TcpStream>, length: u64) -> Result<Vec<u8>, Fail> {
    if length > BODY_LIMIT {
        return Err(Fail::Odd);
    }
    let mut body = Vec::new();
    match stream.by_ref().take(length).read_to_end(&mut body) {
        Ok(_) if body.len() as u64 == length => Ok(body),
        Ok(_) => Err(Fail::Odd),
        Err(error) => Err(during_response(&error)),
    }
}

impl Reply {
    fn body(mut self) -> Result<Vec<u8>, Fail> {
        match self.framing {
            Framing::Length(length) => exact(&mut self.stream, length),
            Framing::Close => {
                let mut body = Vec::new();
                match self.stream.by_ref().take(BODY_LIMIT + 1).read_to_end(&mut body) {
                    Ok(_) if body.len() as u64 <= BODY_LIMIT => Ok(body),
                    Ok(_) => Err(Fail::Odd),
                    Err(error) => Err(during_response(&error)),
                }
            }
            Framing::Chunked => {
                let mut body = Vec::new();
                loop {
                    let line = trim_line(read_line(&mut self.stream)?.ok_or(Fail::Odd)?);
                    let text = std::str::from_utf8(&line).map_err(|_| Fail::Odd)?;
                    let digits = text.split(';').next().unwrap_or("").trim();
                    let size = u64::from_str_radix(digits, 16).map_err(|_| Fail::Odd)?;
                    if size == 0 {
                        break;
                    }
                    if body.len() as u64 + size > BODY_LIMIT {
                        return Err(Fail::Odd);
                    }
                    body.extend(exact(&mut self.stream, size)?);
                    if !trim_line(read_line(&mut self.stream)?.ok_or(Fail::Odd)?).is_empty() {
                        return Err(Fail::Odd);
                    }
                }
                loop {
                    if trim_line(read_line(&mut self.stream)?.ok_or(Fail::Odd)?).is_empty() {
                        return Ok(body);
                    }
                }
            }
        }
    }
}

/// `json.load(response)['result']`.
fn result_of(body: &[u8]) -> Result<Value, Flow> {
    match serde_json::from_slice::<Value>(body) {
        Ok(Value::Object(mut fields)) => fields.remove("result").ok_or_else(|| Flow::Fatal("'result'".to_string())),
        _ => Err(Flow::Reference),
    }
}

/// `ValueError(json.load(exc)['error'])`.
fn error_of(body: &[u8]) -> Flow {
    match serde_json::from_slice::<Value>(body) {
        Ok(Value::Object(fields)) => match fields.get("error") {
            Some(Value::String(text)) => Flow::Fatal(text.clone()),
            None => Flow::Fatal("'error'".to_string()),
            Some(_) => Flow::Reference,
        },
        _ => Flow::Reference,
    }
}

#[derive(Clone, Copy, PartialEq)]
enum Attempt {
    First,
    Second,
}

/// Ok means try again: only the first attempt retries, and only what the reference retries.
fn failed(fail: Fail, attempt: Attempt) -> Result<(), Flow> {
    match fail {
        Fail::Odd => Err(Flow::Reference),
        Fail::Transport { retry: true, .. } if attempt == Attempt::First => Ok(()),
        Fail::Transport { message, .. } => Err(Flow::Fatal(message)),
    }
}

/// A read request: tried twice, because the reference retries once after a 503, a timeout or a connection error.
pub fn read(endpoint: &Endpoint, token: &str, request: &Request, timeout: Duration) -> Result<Value, Flow> {
    let bytes = request.render(endpoint, token);
    for attempt in [Attempt::First, Attempt::Second] {
        let reply = match send(endpoint, &bytes, timeout) {
            Ok(reply) => reply,
            Err(fail) => {
                failed(fail, attempt)?;
                continue;
            }
        };
        if (200..300).contains(&reply.status) {
            match reply.body() {
                Ok(body) => return result_of(&body),
                Err(fail) => {
                    failed(fail, attempt)?;
                    continue;
                }
            }
        }
        if (300..400).contains(&reply.status) {
            return Err(Flow::Reference);
        }
        if reply.status == 503 && attempt == Attempt::First {
            continue;
        }
        return match reply.body() {
            Ok(body) => Err(error_of(&body)),
            Err(Fail::Odd) => Err(Flow::Reference),
            Err(Fail::Transport { message, .. }) => Err(Flow::Fatal(message)),
        };
    }
    Err(Flow::Reference)
}

#[cfg(test)]
mod tests {
    use super::super::fixture::{raw, reply, serve};
    use super::*;
    use std::net::TcpListener;

    fn ok() -> Option<String> {
        reply("200 OK", "{\"result\": [1, 2]}")
    }

    fn busy() -> Option<String> {
        reply("503 Service Unavailable", "{\"error\": \"hi\"}")
    }

    const SECOND: Duration = Duration::from_secs(1);

    fn ask(port: u16) -> Result<Value, Flow> {
        let endpoint = Endpoint::parse(&format!("http://127.0.0.1:{port}")).unwrap();
        read(&endpoint, "tok", &Request::Pending { identity: "h/s", after: 4 }, SECOND)
    }

    fn fatal(result: Result<Value, Flow>) -> String {
        match result {
            Err(Flow::Fatal(message)) => message,
            Err(Flow::Reference) => "reference".to_string(),
            Ok(value) => format!("ok {value}"),
        }
    }

    #[test]
    fn sends_what_urllib_sends_and_reads_the_result() {
        let server = serve(vec![ok()]);
        let port = server.port;
        assert_eq!(ask(port).ok(), Some(serde_json::json!([1, 2])));
        let seen = server.requests();
        assert!(seen[0].starts_with("GET /pending?identity=h%2Fs&after=4 HTTP/1.1\r\n"));
        assert!(seen[0].contains("\r\nAuthorization: Bearer tok\r\n"));
        assert!(seen[0].contains("\r\nConnection: close\r\n"));
        assert!(seen[0].contains("\r\nAccept-Encoding: identity\r\n"));
    }

    #[test]
    fn open_asks_posts_json_with_python_separators() {
        let server = serve(vec![ok()]);
        let port = server.port;
        let endpoint = Endpoint::parse(&format!("http://127.0.0.1:{port}")).unwrap();
        read(&endpoint, "tok", &Request::OpenAsks { identity: "h/s" }, SECOND).unwrap();
        let seen = server.requests();
        assert!(seen[0].starts_with("POST /command HTTP/1.1\r\n"));
        assert!(seen[0].contains("\r\nContent-Length: 38\r\n"));
        assert!(seen[0].ends_with("{\"op\": \"open_asks\", \"identity\": \"h/s\"}"));
    }

    #[test]
    fn a_503_is_retried_once_then_reported_with_the_hub_text() {
        let server = serve(vec![busy(), ok()]);
        let port = server.port;
        assert_eq!(ask(port).ok(), Some(serde_json::json!([1, 2])));
        assert_eq!(server.requests().len(), 2);
        let server = serve(vec![busy(), busy()]);
        let port = server.port;
        assert_eq!(fatal(ask(port)), "hi");
        assert_eq!(server.requests().len(), 2);
    }

    #[test]
    fn other_statuses_are_not_retried() {
        let server = serve(vec![reply("401 Unauthorized", "{\"error\": \"unauthorized\"}")]);
        let port = server.port;
        assert_eq!(fatal(ask(port)), "unauthorized");
        assert_eq!(server.requests().len(), 1);
    }

    #[test]
    fn a_closed_connection_is_retried_then_reported() {
        let server = serve(vec![None, ok()]);
        let port = server.port;
        assert_eq!(ask(port).ok(), Some(serde_json::json!([1, 2])));
        server.requests();
        let server = serve(vec![None, None]);
        let port = server.port;
        assert_eq!(fatal(ask(port)), "Remote end closed connection without response");
        server.requests();
    }

    #[test]
    fn a_refused_connection_reads_like_urlopen() {
        let port = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        let message = fatal(ask(port));
        assert!(message.starts_with("<urlopen error [Errno ") && message.ends_with("Connection refused>"), "{message}");
    }

    #[test]
    fn a_silent_server_times_out_after_one_retry() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let endpoint = Endpoint::parse(&format!("http://127.0.0.1:{port}")).unwrap();
        let started = std::time::Instant::now();
        let result = read(&endpoint, "tok", &Request::Pending { identity: "h/s", after: 0 }, Duration::from_millis(150));
        assert_eq!(fatal(result), "timed out");
        assert!(started.elapsed() >= Duration::from_millis(300), "one retry doubles the wait");
        drop(listener);
    }

    #[test]
    fn chunked_and_unframed_bodies_decode() {
        let server = serve(vec![raw("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n6\r\n{\"resu\r\n9\r\nlt\": [3]}\r\n0\r\n\r\n")]);
        let port = server.port;
        assert_eq!(ask(port).ok(), Some(serde_json::json!([3])));
        server.requests();
        let server = serve(vec![raw("HTTP/1.0 200 OK\r\n\r\n{\"result\": null}")]);
        let port = server.port;
        assert_eq!(ask(port).ok(), Some(Value::Null));
        server.requests();
    }

    #[test]
    fn what_python_would_decode_differently_goes_to_the_reference() {
        let server = serve(vec![reply("200 OK", "nope")]);
        let port = server.port;
        assert_eq!(fatal(ask(port)), "reference");
        server.requests();
        let server = serve(vec![reply("302 Found", "")]);
        let port = server.port;
        assert_eq!(fatal(ask(port)), "reference");
        server.requests();
        let server = serve(vec![raw("garbage\r\n\r\n")]);
        let port = server.port;
        assert_eq!(fatal(ask(port)), "reference");
        server.requests();
    }

    #[test]
    fn a_missing_result_reads_like_the_keyerror() {
        let server = serve(vec![reply("200 OK", "{}")]);
        let port = server.port;
        assert_eq!(fatal(ask(port)), "'result'");
        server.requests();
    }

    #[test]
    fn only_plain_http_origins_are_accepted() {
        assert!(Endpoint::parse("http://100.100.100.11:47831").is_some());
        assert_eq!(Endpoint::parse("http://hub.example:80").unwrap().host_header, "hub.example");
        for url in [
            "https://hub:1", "HTTP://hub", "http://hub/", "http://hub:0", "http://hub:070", "http://hub:65536", "http://user@hub",
            "http://[::1]:1", "http://", "http://hub:1/x", "http://hub:1?q", "http://-hub",
        ] {
            assert!(Endpoint::parse(url).is_none(), "{url}");
        }
    }
}
