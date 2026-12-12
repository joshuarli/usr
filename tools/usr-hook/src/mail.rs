//! Native port of `agent-mail hook EVENT` (tools/mail/mail.py `main` and `hook`).
//!
//! Delivery is the reference's: each enrolled `PostToolUse`/`UserPromptSubmit` makes one
//! synchronous `pending` read under the per-identity lock, prints the context, and only
//! then advances the cursor; `Stop` makes one synchronous `open_asks` read. Nothing is
//! delayed. Opt-in PostToolUse may reuse a concurrent poll. An unconfigured host is one `stat`.
//!
//! The port runs the reference whenever it cannot prove its answer: before any request
//! for unusual configuration, state or identity; after a request only when the reply is
//! not what Python would decode identically (see http.rs).

#[cfg(test)]
mod fixture;
mod http;
mod inbox;
mod session;
mod state;

use std::ffi::OsString;
use std::io::Write;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::Value;
use sha2::{Digest, Sha256};

use crate::input::Input;
use crate::{Outcome, pyjson};

const CONFIG_LIMIT: u64 = 1 << 20;
const REQUEST_TIMEOUT: Duration = Duration::from_secs(30);

/// Why the port stops short of a normal answer.
#[derive(Debug)]
pub enum Flow {
    /// Run the reference with the same stdin.
    Reference,
    /// The reference's `agent-mail: MESSAGE` on stderr and exit status 1.
    Fatal(String),
}

/// The process facts the hook depends on, injectable for tests.
pub struct Env {
    home: Option<OsString>,
    config_home: Option<OsString>,
    state_home: Option<OsString>,
    session: Option<OsString>,
    proxied: bool,
    parent: u32,
    timeout: Duration,
    boundary: Option<u64>,
}

impl Env {
    fn process() -> Env {
        let var = |name: &str| std::env::var_os(name);
        // urllib routes through any `*_proxy` variable; the native client connects directly.
        let proxied = std::env::vars_os().any(|(name, value)| {
            let name = name.to_string_lossy().to_ascii_lowercase();
            name.ends_with("_proxy") && name != "no_proxy" && !value.is_empty()
        });
        Env {
            boundary: inbox::boundary(),
            home: var("HOME"),
            config_home: var("XDG_CONFIG_HOME"),
            state_home: var("XDG_STATE_HOME"),
            session: var("AGENT_MAIL_SESSION"),
            proxied,
            // SAFETY: getppid has no preconditions.
            parent: unsafe { libc::getppid() } as u32,
            timeout: REQUEST_TIMEOUT,
        }
    }

    /// `Path(os.environ.get(VAR) or Path.home() / RELATIVE)`.
    fn directory(&self, configured: &Option<OsString>, relative: &str) -> Result<PathBuf, Flow> {
        if let Some(root) = configured.as_ref().filter(|root| !root.is_empty()) {
            return Ok(PathBuf::from(root));
        }
        let home = self.home.as_ref().filter(|home| home.as_bytes().first() == Some(&b'/')).ok_or(Flow::Reference)?;
        Ok(Path::new(home).join(relative))
    }
}

fn valid_name(text: &str) -> bool {
    let bytes = text.as_bytes();
    (1..=128).contains(&bytes.len())
        && bytes[0].is_ascii_alphanumeric()
        && bytes.iter().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
}

struct Config {
    host: String,
    token: String,
    url: String,
}

fn field(fields: &serde_json::Map<String, Value>, key: &str) -> Result<String, Flow> {
    match fields.get(key) {
        Some(Value::String(text)) => Ok(text.clone()),
        _ => Err(Flow::Reference),
    }
}

/// `config()`: a regular, unlinked, owner-only credential file.
fn config(path: &Path) -> Result<Config, Flow> {
    let info = std::fs::metadata(path).map_err(|_| Flow::Reference)?;
    let linked = std::fs::symlink_metadata(path).map_err(|_| Flow::Reference)?;
    // SAFETY: getuid has no preconditions.
    let owner = unsafe { libc::getuid() };
    if !info.is_file() || linked.file_type().is_symlink() || info.uid() != owner || info.mode() & 0o077 != 0 || info.len() > CONFIG_LIMIT {
        return Err(Flow::Reference);
    }
    let raw = std::fs::read(path).map_err(|_| Flow::Reference)?;
    let Ok(Value::Object(fields)) = serde_json::from_slice::<Value>(&raw) else { return Err(Flow::Reference) };
    let config = Config { host: field(&fields, "host")?, token: field(&fields, "token")?, url: field(&fields, "url")? };
    let token = !config.token.is_empty() && config.token.bytes().all(|b| b.is_ascii_alphanumeric() || b"._~+/=-".contains(&b));
    if !valid_name(&config.host) || !token {
        return Err(Flow::Reference);
    }
    Ok(config)
}

/// `session_name()`: the override, or the nearest agent ancestor.
fn session_name(env: &Env) -> Result<String, Flow> {
    match &env.session {
        Some(value) => value.to_str().filter(|text| valid_name(text)).map(str::to_string).ok_or(Flow::Reference),
        None => session::lookup(env.parent).ok_or(Flow::Reference),
    }
}

fn text(message: &Value, key: &str) -> Result<String, Flow> {
    match message.get(key) {
        Some(Value::String(text)) => Ok(text.clone()),
        _ => Err(Flow::Reference),
    }
}

fn io_failure(error: &std::io::Error) -> Flow {
    Flow::Fatal(error.raw_os_error().map_or_else(|| error.to_string(), http::errno_message))
}

/// `print(..., flush=True)`: a failed write is an OSError before the cursor moves.
fn emit(out: &mut dyn Write, bytes: &[u8]) -> Result<(), Flow> {
    out.write_all(bytes).and_then(|()| out.flush()).map_err(|error| io_failure(&error))
}

/// `print(json.dumps({"decision": "block", "reason": ...}))` for the unanswered asks.
fn stop(endpoint: &http::Endpoint, config: &Config, identity: &str, timeout: Duration, out: &mut dyn Write) -> Result<(), Flow> {
    let asks = http::read(endpoint, &config.token, &http::Request::OpenAsks { identity }, timeout)?;
    if !pyjson::truthy(&asks) {
        return Ok(());
    }
    let Value::Array(asks) = asks else { return Err(Flow::Reference) };
    let mut lines = Vec::new();
    for ask in &asks {
        lines.push(format!("{} from {}: {}", text(ask, "id")?, text(ask, "from")?, text(ask, "text")?));
    }
    let mut line = String::from("{\"decision\": \"block\", \"reason\": ");
    pyjson::string(&mut line, &format!("Unanswered asks:\n{}", lines.join("\n")));
    line.push_str("}\n");
    emit(out, line.as_bytes())
}

/// The context text and the cursor value for a non-empty `pending` reply.
fn delivery(messages: &Value) -> Result<(String, i64), Flow> {
    let Value::Array(messages) = messages else { return Err(Flow::Reference) };
    let mut lines = Vec::new();
    for message in messages {
        lines.push(format!("{} from {} [{}]: {}", text(message, "type")?, text(message, "from")?, text(message, "id")?, text(message, "text")?));
    }
    let sequence = match messages.last().and_then(|last| last.get("sequence")) {
        Some(Value::Number(number)) => number.as_i64().ok_or(Flow::Reference)?,
        _ => return Err(Flow::Reference),
    };
    Ok((lines.join("\n"), sequence))
}

fn deliver(
    env: &Env,
    endpoint: &http::Endpoint,
    config: &Config,
    identity: &str,
    event: &str,
    out: &mut dyn Write,
) -> Result<(), Flow> {
    let directory = env.directory(&env.state_home, ".local/state")?.join("agent-mail");
    state::private_dir(&directory)?;
    let key: String = Sha256::digest(identity.as_bytes()).iter().map(|b| format!("{b:02x}")).collect();
    let _held = state::Lock::acquire(&directory.join(format!("{key}.lock")))?;
    let cursor = directory.join(format!("{key}.json"));
    let after = state::read_cursor(&cursor)?;
    let snapshot = env.boundary.filter(|_| event == "PostToolUse").and_then(|start| {
        inbox::read(&directory.join(format!("{key}.inbox")), start, config, identity, after)
    });
    let messages = match snapshot {
        Some(messages) => messages,
        None => http::read(endpoint, &config.token, &http::Request::Pending { identity, after }, env.timeout)?,
    };
    if !pyjson::truthy(&messages) {
        return Ok(());
    }
    let (context, sequence) = delivery(&messages)?;
    emit(out, &pyjson::additional_context(event, &context))?;
    state::write_cursor(&cursor, sequence).map_err(|error| io_failure(&error))
}

fn run(env: &Env, event: &str, out: &mut dyn Write) -> Result<(), Flow> {
    let path = env.directory(&env.config_home, ".config")?.join("agent-mail/host.json");
    if !state::exists(&path)? {
        return Ok(());
    }
    if env.proxied {
        return Err(Flow::Reference);
    }
    let config = config(&path)?;
    let identity = format!("{}/{}", config.host, session_name(env)?);
    let endpoint = http::Endpoint::parse(&config.url).ok_or(Flow::Reference)?;
    match event {
        "Stop" => stop(&endpoint, &config, &identity, env.timeout, out),
        "PostToolUse" | "UserPromptSubmit" => deliver(env, &endpoint, &config, &identity, event, out),
        _ => Err(Flow::Reference),
    }
}

pub fn hook(_input: &mut Input, event: &str) -> Outcome {
    match run(&Env::process(), event, &mut std::io::stdout().lock()) {
        Ok(()) => Outcome::silent(),
        Err(Flow::Reference) => Outcome::Fallback,
        Err(Flow::Fatal(message)) => {
            eprintln!("agent-mail: {message}");
            Outcome::Exit { stdout: Vec::new(), code: 1 }
        }
    }
}

#[cfg(test)]
mod tests;
