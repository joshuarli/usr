use std::io::Read;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::Path;

use serde_json::Value;
use sha2::{Digest, Sha256};

use super::Config;

fn now() -> Option<u64> {
    let mut time = libc::timespec { tv_sec: 0, tv_nsec: 0 };
    // SAFETY: time points to writable timespec storage.
    if unsafe { libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut time) } != 0 {
        return None;
    }
    u64::try_from(time.tv_sec).ok()?.checked_mul(1_000_000_000)?.checked_add(u64::try_from(time.tv_nsec).ok()?)
}

pub(super) fn boundary() -> Option<u64> {
    if std::env::var_os("AGENT_MAIL_INBOX")?.as_os_str() != "1" {
        return None;
    }
    #[cfg(feature = "fixture")]
    if let Ok(start) = std::env::var("HOOK_FASTPATH_BOUNDARY_NS") {
        return start.parse().ok();
    }
    now()
}

pub(super) fn read(path: &Path, boundary: u64, config: &Config, identity: &str, after: i64) -> Option<Value> {
    let file = std::fs::OpenOptions::new().read(true).custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK).open(path).ok()?;
    let info = file.metadata().ok()?;
    // SAFETY: getuid has no preconditions.
    let uid = unsafe { libc::getuid() };
    if !info.is_file() || info.uid() != uid || info.mode() & 0o077 != 0 || info.nlink() != 1 || after < 0 {
        return None;
    }
    let mut bytes = Vec::new();
    (&file).take((1 << 20) + 1).read_to_end(&mut bytes).ok()?;
    if bytes.len() > 1 << 20 {
        return None;
    }
    let (owner, data) = bytes.split_at_checked(32)?;
    let expected = Sha256::digest(format!("{identity}\0{}\0{}", config.url, config.token));
    let (started, cursor, messages): (u64, i64, Vec<Value>) = serde_json::from_slice(data).ok()?;
    if owner != expected.as_slice() || started <= boundary || started > now()? || cursor != after {
        return None;
    }
    let mut sequence = after;
    for message in &messages {
        sequence = sequence.checked_add(1)?;
        if message.get("sequence")?.as_i64()? != sequence || message.get("to")?.as_str()? != identity {
            return None;
        }
        for field in ["type", "from", "id", "text"] {
            message.get(field)?.as_str()?;
        }
    }
    if !matches!(file.try_lock_shared(), Err(std::fs::TryLockError::WouldBlock)) {
        return None;
    }
    Some(Value::Array(messages))
}
