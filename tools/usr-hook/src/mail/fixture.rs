//! A scripted loopback hub for tests, owned by a guard that stops and joins its thread.

use std::io::{BufRead, BufReader, Read, Write};
use std::net::{Ipv4Addr, TcpListener, TcpStream};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

pub fn reply(status: &str, body: &str) -> Option<String> {
    Some(format!("HTTP/1.1 {status}\r\nContent-Length: {}\r\n\r\n{body}", body.len()))
}

pub fn raw(text: &str) -> Option<String> {
    Some(text.to_string())
}

pub struct Hub {
    pub port: u16,
    stop: Arc<AtomicBool>,
    handle: Option<std::thread::JoinHandle<Vec<String>>>,
}

pub fn serve(script: Vec<Option<String>>) -> Hub {
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).expect("bind loopback");
    let port = listener.local_addr().expect("bound address").port();
    let stop = Arc::new(AtomicBool::new(false));
    let flag = stop.clone();
    let handle = std::thread::spawn(move || {
        let mut seen = Vec::new();
        for reply in script {
            let (mut stream, _) = listener.accept().expect("accept");
            if flag.load(Ordering::SeqCst) {
                break;
            }
            let mut reader = BufReader::new(stream.try_clone().expect("clone stream"));
            let mut head = String::new();
            let mut length = 0;
            loop {
                let mut line = String::new();
                reader.read_line(&mut line).expect("read request line");
                if let Some(value) = line.to_ascii_lowercase().strip_prefix("content-length:") {
                    length = value.trim().parse().expect("content length");
                }
                head.push_str(&line);
                if line == "\r\n" || line.is_empty() {
                    break;
                }
            }
            let mut body = vec![0u8; length];
            reader.read_exact(&mut body).expect("read request body");
            head.push_str(&String::from_utf8(body).expect("UTF-8 body"));
            seen.push(head);
            if let Some(text) = reply {
                stream.write_all(text.as_bytes()).expect("write reply");
            }
        }
        seen
    });
    Hub { port, stop, handle: Some(handle) }
}

impl Hub {
    pub fn requests(mut self) -> Vec<String> {
        self.handle.take().expect("not yet joined").join().expect("hub thread")
    }
}

impl Drop for Hub {
    fn drop(&mut self) {
        if let Some(handle) = self.handle.take() {
            self.stop.store(true, Ordering::SeqCst);
            let _ = TcpStream::connect((Ipv4Addr::LOCALHOST, self.port));
            let _ = handle.join();
        }
    }
}
