use std::os::unix::fs::PermissionsExt;

use super::fixture::{reply, serve};
use super::*;

struct Home {
    root: PathBuf,
}

impl Home {
    fn new(name: &str) -> Home {
        let base = std::env::var_os("TMPDIR").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
        let root = base.join(format!("usr-hook-mail-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        Home { root }
    }

    fn enroll(&self, url: &str) {
        let directory = self.root.join(".config/agent-mail");
        std::fs::create_dir_all(&directory).unwrap();
        let path = directory.join("host.json");
        std::fs::write(&path, format!("{{\"host\": \"fx\", \"token\": \"tok\", \"url\": \"{url}\"}}")).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
    }

    fn env(&self, session: &str) -> Env {
        Env {
            home: Some(self.root.clone().into_os_string()),
            config_home: None,
            state_home: None,
            session: Some(session.into()),
            proxied: false,
            parent: 0,
            timeout: Duration::from_millis(500),
        }
    }

    fn state(&self) -> PathBuf {
        self.root.join(".local/state/agent-mail")
    }

    fn key(identity: &str) -> String {
        Sha256::digest(identity.as_bytes()).iter().map(|b| format!("{b:02x}")).collect()
    }
}

fn call(env: &Env, event: &str) -> (Result<(), Flow>, String) {
    let mut out = Vec::new();
    let result = run(env, event, &mut out);
    (result, String::from_utf8(out).unwrap())
}

fn reference(result: &Result<(), Flow>) -> bool {
    matches!(result, Err(Flow::Reference))
}

fn ready() -> Option<String> {
    reply("200 OK", "{\"result\": [{\"id\": \"a1\", \"from\": \"fx/s\", \"type\": \"send\", \"text\": \"h\\u00e9llo\", \"sequence\": 3}]}\n")
}

fn empty() -> Option<String> {
    reply("200 OK", "{\"result\": []}")
}

#[test]
fn an_unconfigured_host_touches_nothing_and_asks_nobody() {
    let home = Home::new("unconfigured");
    let (result, out) = call(&home.env("work"), "PostToolUse");
    assert!(result.is_ok() && out.is_empty());
    assert_eq!(std::fs::read_dir(&home.root).unwrap().count(), 0);
}

#[test]
fn an_empty_mailbox_takes_the_lock_but_writes_no_cursor() {
    let home = Home::new("empty");
    let server = serve(vec![empty()]);
    let port = server.port;
    home.enroll(&format!("http://127.0.0.1:{port}"));
    let (result, out) = call(&home.env("work"), "UserPromptSubmit");
    assert!(result.is_ok() && out.is_empty());
    let key = Home::key("fx/work");
    let seen = server.requests();
    assert!(seen[0].starts_with("GET /pending?identity=fx%2Fwork&after=0 "));
    assert_eq!(std::fs::metadata(home.state()).unwrap().permissions().mode() & 0o777, 0o700);
    assert_eq!(std::fs::metadata(home.state().join(format!("{key}.lock"))).unwrap().permissions().mode() & 0o777, 0o600);
    assert!(!home.state().join(format!("{key}.json")).exists());
}

#[test]
fn a_message_is_printed_before_the_cursor_moves_and_is_not_repeated() {
    let home = Home::new("ready");
    let server = serve(vec![ready(), empty()]);
    let port = server.port;
    home.enroll(&format!("http://127.0.0.1:{port}"));
    let env = home.env("work");
    let (result, out) = call(&env, "PostToolUse");
    assert!(result.is_ok());
    assert_eq!(
        out,
        "{\"hookSpecificOutput\": {\"hookEventName\": \"PostToolUse\", \"additionalContext\": \"send from fx/s [a1]: h\\u00e9llo\"}}\n"
    );
    let cursor = home.state().join(format!("{}.json", Home::key("fx/work")));
    assert_eq!(std::fs::read(&cursor).unwrap(), b"3");
    let (result, out) = call(&env, "PostToolUse");
    assert!(result.is_ok() && out.is_empty());
    let seen = server.requests();
    assert!(seen[1].starts_with("GET /pending?identity=fx%2Fwork&after=3 "));
}

#[test]
fn a_failed_print_leaves_the_cursor_for_redelivery() {
    struct Closed;
    impl Write for Closed {
        fn write(&mut self, _: &[u8]) -> std::io::Result<usize> {
            Err(std::io::Error::from_raw_os_error(libc::EPIPE))
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }
    let home = Home::new("closed");
    let server = serve(vec![ready()]);
    let port = server.port;
    home.enroll(&format!("http://127.0.0.1:{port}"));
    let result = run(&home.env("work"), "PostToolUse", &mut Closed);
    server.requests();
    assert!(matches!(result, Err(Flow::Fatal(message)) if message == "[Errno 32] Broken pipe"));
    assert!(!home.state().join(format!("{}.json", Home::key("fx/work"))).exists());
}

#[test]
fn stop_blocks_on_open_asks_without_touching_state() {
    let home = Home::new("stop");
    let server = serve(vec![reply("200 OK", "{\"result\": [{\"id\": \"q1\", \"from\": \"fx/s\", \"to\": \"fx/work\", \"text\": \"why?\", \"status\": \"open\"}]}")]);
    let port = server.port;
    home.enroll(&format!("http://127.0.0.1:{port}"));
    let (result, out) = call(&home.env("work"), "Stop");
    assert!(result.is_ok());
    assert_eq!(out, "{\"decision\": \"block\", \"reason\": \"Unanswered asks:\\nq1 from fx/s: why?\"}\n");
    assert!(server.requests()[0].starts_with("POST /command "));
    assert!(!home.root.join(".local").exists());
}

#[test]
fn an_unreachable_hub_is_retried_and_reported_like_urlopen() {
    let home = Home::new("down");
    let port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    home.enroll(&format!("http://127.0.0.1:{port}"));
    let (result, out) = call(&home.env("work"), "PostToolUse");
    assert!(out.is_empty());
    match result {
        Err(Flow::Fatal(message)) => assert!(message.starts_with("<urlopen error [Errno ") && message.ends_with("Connection refused>")),
        _ => panic!("expected the urlopen message"),
    }
    assert!(home.state().join(format!("{}.lock", Home::key("fx/work"))).exists());
}

#[test]
fn what_cannot_be_proved_runs_the_reference_before_any_request() {
    let home = Home::new("reference");
    let env = || home.env("work");
    home.enroll("https://hub.example:1");
    assert!(reference(&call(&env(), "PostToolUse").0));
    home.enroll("http://127.0.0.1:1");
    let mut invalid_session = env();
    invalid_session.session = Some("bad name".into());
    assert!(reference(&call(&invalid_session, "PostToolUse").0));
    let mut unset = env();
    unset.session = None;
    unset.parent = 1;
    assert!(reference(&call(&unset, "PostToolUse").0));
    let mut proxied = env();
    proxied.proxied = true;
    assert!(reference(&call(&proxied, "PostToolUse").0));
    let mut homeless = env();
    homeless.home = None;
    assert!(reference(&call(&homeless, "PostToolUse").0));
    let path = home.root.join(".config/agent-mail/host.json");
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644)).unwrap();
    assert!(reference(&call(&env(), "PostToolUse").0));
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
    std::fs::write(&path, "{\"host\": \"fx\"}").unwrap();
    assert!(reference(&call(&env(), "PostToolUse").0));
    assert!(!home.root.join(".local").exists());
}

#[test]
fn a_cursor_that_is_not_an_integer_runs_the_reference_without_a_request() {
    let home = Home::new("corrupt");
    home.enroll("http://127.0.0.1:1");
    state::private_dir(&home.state()).unwrap();
    std::fs::write(home.state().join(format!("{}.json", Home::key("fx/work"))), "oops").unwrap();
    assert!(reference(&call(&home.env("work"), "PostToolUse").0));
}

#[test]
fn a_reply_with_the_wrong_shape_runs_the_reference_and_leaves_the_cursor() {
    let home = Home::new("shape");
    let server = serve(vec![reply("200 OK", "{\"result\": [{\"id\": 1, \"from\": \"a\", \"type\": \"x\", \"text\": \"t\"}]}")]);
    let port = server.port;
    home.enroll(&format!("http://127.0.0.1:{port}"));
    let (result, out) = call(&home.env("work"), "PostToolUse");
    server.requests();
    assert!(reference(&result) && out.is_empty());
    assert!(!home.state().join(format!("{}.json", Home::key("fx/work"))).exists());
}

#[test]
fn the_lock_serializes_concurrent_deliveries() {
    let home = Home::new("race");
    let server = serve(vec![ready(), empty(), empty(), empty()]);
    let port = server.port;
    home.enroll(&format!("http://127.0.0.1:{port}"));
    let env = std::sync::Arc::new(home.env("work"));
    let workers: Vec<_> = (0..4)
        .map(|_| {
            let env = env.clone();
            std::thread::spawn(move || call(&env, "PostToolUse").1)
        })
        .collect();
    let printed: Vec<String> = workers.into_iter().map(|worker| worker.join().unwrap()).filter(|out| !out.is_empty()).collect();
    let seen = server.requests();
    assert_eq!(printed.len(), 1);
    assert_eq!(seen.iter().filter(|head| head.contains("after=0 ")).count(), 1);
}
