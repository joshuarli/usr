//! Native port of `agent-disk-pressure hook` (dotfiles/base/.local/bin/agent-disk-pressure).
//!
//! Healthy events with no prior notice return after one statvfs: no state directory,
//! lock or interpreter. Inputs the reference would decode differently (anything
//! serde_json rejects) and undecodable notice state run the reference instead.

use std::ffi::CString;
use std::io::{Read, Write};
use std::os::fd::{AsRawFd, FromRawFd};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

use serde_json::Value;
use sha2::{Digest, Sha256};

use crate::input::Input;
use crate::{Outcome, pyjson};

const NOTICE_INTERVAL: f64 = 30.0 * 60.0;
const INPUT_LIMIT: usize = 1024 * 1024;
const STATE_LIMIT: usize = 4096;
const THRESHOLD_GIB: u64 = 16;
const THRESHOLD_BYTES: u64 = THRESHOLD_GIB << 30;
pub const EVENTS: [&str; 4] = ["SessionStart", "UserPromptSubmit", "PostToolUse", "PostToolUseFailure"];

#[cfg(target_os = "macos")]
const VOLUME: &str = "/System/Volumes/Data";
#[cfg(not(target_os = "macos"))]
const VOLUME: &str = "/";

struct Sample {
    available: u64,
}

impl Sample {
    fn low(&self) -> bool {
        self.available < THRESHOLD_BYTES
    }
}

/// Why the hook stops without output; every variant is the reference's silent exit 0
/// except `Reference`, which hands the event to the reference hook.
enum Stop {
    Silent,
    Reference,
}

impl From<std::io::Error> for Stop {
    fn from(_: std::io::Error) -> Self {
        Stop::Silent
    }
}

#[cfg(feature = "fixture")]
fn statvfs_available() -> Result<u64, Stop> {
    if let Some(value) = std::env::var_os("HOOK_FASTPATH_AVAILABLE") {
        let available: u64 = value.to_str().and_then(|v| v.parse().ok()).ok_or(Stop::Silent)?;
        return Ok(available / 4096 * 4096);
    }
    real_available()
}

#[cfg(not(feature = "fixture"))]
fn statvfs_available() -> Result<u64, Stop> {
    real_available()
}

fn real_available() -> Result<u64, Stop> {
    let path = CString::new(VOLUME).map_err(|_| Stop::Silent)?;
    let mut info: libc::statvfs = unsafe { std::mem::zeroed() };
    // SAFETY: path is NUL-terminated and info is a writable statvfs.
    if unsafe { libc::statvfs(path.as_ptr(), &mut info) } != 0 {
        return Err(Stop::Silent);
    }
    let size = if info.f_frsize != 0 { info.f_frsize as u64 } else { info.f_bsize as u64 };
    let blocks = info.f_blocks as u64;
    let available = info.f_bavail as u64;
    if blocks == 0 || size == 0 || available > blocks {
        return Err(Stop::Silent);
    }
    available.checked_mul(size).ok_or(Stop::Silent)
}

fn sample() -> Result<Sample, Stop> {
    Ok(Sample { available: statvfs_available()? })
}

fn hostname() -> Result<Vec<u8>, Stop> {
    let mut buffer = vec![0u8; 256];
    // SAFETY: buffer is writable for its full length.
    if unsafe { libc::gethostname(buffer.as_mut_ptr().cast(), buffer.len()) } != 0 {
        return Err(Stop::Silent);
    }
    let end = buffer.iter().position(|&b| b == 0).ok_or(Stop::Silent)?;
    buffer.truncate(end);
    Ok(buffer)
}

fn state_directory() -> Result<PathBuf, Stop> {
    let configured = std::env::var_os("XDG_STATE_HOME").unwrap_or_default();
    let root = if !configured.is_empty() && Path::new(&configured).is_absolute() {
        PathBuf::from(configured)
    } else {
        let home = std::env::var_os("HOME").filter(|h| !h.is_empty()).ok_or(Stop::Reference)?;
        Path::new(&home).join(".local/state")
    };
    let digest = Sha256::digest(hostname()?);
    let host: String = digest.iter().take(8).map(|b| format!("{b:02x}")).collect();
    Ok(root.join("usr-disk-pressure").join(host))
}

fn uid() -> u32 {
    // SAFETY: getuid has no preconditions.
    unsafe { libc::getuid() }
}

fn regular_owned(metadata: &std::fs::Metadata) -> bool {
    metadata.file_type().is_file() && metadata.uid() == uid() && metadata.nlink() == 1
}

const OPEN_FLAGS: i32 = libc::O_NONBLOCK | libc::O_NOFOLLOW | libc::O_CLOEXEC;

/// The held `notice.lock`, or None when another process holds it.
fn lock(directory: &Path) -> Result<Option<std::fs::File>, Stop> {
    std::fs::DirBuilder::new().recursive(true).mode(0o700).create(directory)?;
    let info = std::fs::symlink_metadata(directory)?;
    if !info.file_type().is_dir() || info.uid() != uid() {
        return Err(Stop::Silent);
    }
    let file = std::fs::OpenOptions::new().read(true).write(true).create(true).mode(0o600)
        .custom_flags(OPEN_FLAGS).open(directory.join("notice.lock"))?;
    if !regular_owned(&file.metadata()?) {
        return Err(Stop::Silent);
    }
    // SAFETY: flock on an open descriptor.
    if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
        let error = std::io::Error::last_os_error();
        return if error.raw_os_error() == Some(libc::EWOULDBLOCK) { Ok(None) } else { Err(Stop::Silent) };
    }
    Ok(Some(file))
}

fn read_notice(path: &Path) -> Result<Option<f64>, Stop> {
    let mut file = match std::fs::OpenOptions::new().read(true).custom_flags(OPEN_FLAGS).open(path) {
        Ok(file) => file,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(_) => return Err(Stop::Silent),
    };
    if !regular_owned(&file.metadata()?) {
        return Err(Stop::Silent);
    }
    let mut raw = Vec::new();
    (&mut file).take(STATE_LIMIT as u64 + 1).read_to_end(&mut raw)?;
    if raw.len() > STATE_LIMIT {
        return Ok(None);
    }
    let data: Value = match serde_json::from_slice(&raw) {
        Ok(data) => data,
        // json.loads also accepts UTF-16/32 and a UTF-8 BOM; let the reference decide those.
        Err(_) if raw.contains(&0) || raw.starts_with(b"\xef\xbb\xbf") => return Err(Stop::Reference),
        Err(_) => return Ok(None),
    };
    let Value::Object(fields) = data else { return Ok(None) };
    let version_one = match fields.get("version") {
        Some(Value::Bool(flag)) => *flag,
        Some(Value::Number(number)) => number.as_f64() == Some(1.0),
        _ => false,
    };
    if !version_one {
        return Ok(None);
    }
    Ok(match fields.get("notified_at") {
        Some(Value::Number(number)) => number.as_f64().filter(|s| s.is_finite() && *s >= 0.0),
        _ => None,
    })
}

fn save_notice(directory: &Path, path: &Path, now: f64) -> Result<(), Stop> {
    let mut template = directory.join(".notice-XXXXXXXX").into_os_string().into_vec();
    template.push(0);
    // SAFETY: template is a writable NUL-terminated mkstemp template.
    let descriptor = unsafe { libc::mkstemp(template.as_mut_ptr().cast()) };
    if descriptor < 0 {
        return Err(Stop::Silent);
    }
    template.pop();
    let temporary = PathBuf::from(std::ffi::OsString::from_vec(template));
    // SAFETY: mkstemp returned a fresh descriptor this function now owns.
    let mut file = unsafe { std::fs::File::from_raw_fd(descriptor) };
    let body = format!("{{\"version\": 1, \"notified_at\": {}}}\n", pyjson::float(now));
    let written = file.write_all(body.as_bytes()).and_then(|()| file.sync_all())
        .and_then(|()| { drop(file); std::fs::rename(&temporary, path) });
    if written.is_err() {
        let _ = std::fs::remove_file(&temporary);
        return Err(Stop::Silent);
    }
    Ok(())
}

fn cleanup_message(available: u64) -> String {
    let hundredths = available as u128 * 100 >> 30;
    format!(
        "System disk pressure: {VOLUME} has {}.{:02} GiB available, strictly below {THRESHOLD_GIB} GiB. \
The coordinator should use the cleanup skill for one bounded pass over its own \
completed worktrees and known disposable scratch. If you are a delegated worker, \
relay this to the parent; do not expand your scope. Recheck agent-disk-pressure status \
before removing anything and after each batch; stop at >=16 GiB. Preserve active, \
leased, dirty, parked, unknown-owner and unintegrated work. Use worktree-retire \
for accepted lanes; never rm a worktree. If no safe candidates remain, report \
the blocker and continue the original task where feasible. Do not poll or repeat \
a fruitless pass. This notice is shared for 30 minutes by harnesses using the same state directory.",
        hundredths / 100,
        hundredths % 100
    )
}

fn now() -> f64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0)
}

fn notification() -> Result<Option<String>, Stop> {
    if std::env::var_os("USR_SCOPED_WORKER").is_some_and(|v| v.as_bytes() == b"1") {
        return Ok(None);
    }
    let first = sample()?;
    let directory = state_directory()?;
    let path = directory.join("notice.json");
    // os.path.exists: any stat failure reads as absent.
    if !first.low() && std::fs::metadata(&path).is_err() {
        return Ok(None);
    }
    let Some(_held) = lock(&directory)? else { return Ok(None) };
    let previous = read_notice(&path)?;
    let current = sample()?;
    if !current.low() {
        match std::fs::remove_file(&path) {
            Ok(()) => {}
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(_) => return Err(Stop::Silent),
        }
        return Ok(None);
    }
    let now = now();
    if let Some(previous) = previous {
        if (0.0..NOTICE_INTERVAL).contains(&(now - previous)) {
            return Ok(None);
        }
    }
    save_notice(&directory, &path, now)?;
    Ok(Some(cleanup_message(current.available)))
}

pub fn hook(input: &mut Input) -> Outcome {
    let raw = match input.read_up_to(INPUT_LIMIT + 1) {
        Ok(raw) => raw,
        Err(_) => return Outcome::silent(),
    };
    if raw.len() > INPUT_LIMIT {
        return Outcome::silent();
    }
    let Ok(event) = serde_json::from_slice::<Value>(raw) else { return Outcome::Fallback };
    let Value::Object(fields) = &event else { return Outcome::silent() };
    let name = match fields.get("hook_event_name") {
        Some(Value::String(name)) if EVENTS.contains(&name.as_str()) => name.clone(),
        _ => return Outcome::silent(),
    };
    if fields.get("agent_id").is_some_and(pyjson::truthy) {
        return Outcome::silent();
    }
    match notification() {
        Ok(Some(message)) => Outcome::Exit { stdout: pyjson::additional_context(&name, &message), code: 0 },
        Ok(None) | Err(Stop::Silent) => Outcome::silent(),
        Err(Stop::Reference) => Outcome::Fallback,
    }
}
