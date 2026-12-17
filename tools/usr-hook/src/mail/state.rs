//! The client's private state directory: `private_dir`, `locked`, `read_json` and
//! `atomic_write` of tools/mail/mail_lib.xsh. Any surprise is a `Flow::Reference`, which the
//! reference reproduces; whatever this module created beforehand is exactly what
//! the reference would have created first.

use std::io::{Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};

use super::Flow;

const CURSOR_LIMIT: u64 = 4096;

/// `Path.exists()`: ENOENT, ENOTDIR, ELOOP and EBADF read as absent; any other error is the reference's to raise.
pub fn exists(path: &Path) -> Result<bool, Flow> {
    match std::fs::metadata(path) {
        Ok(_) => Ok(true),
        Err(error) => match error.raw_os_error() {
            Some(libc::ENOENT | libc::ENOTDIR | libc::ELOOP | libc::EBADF) => Ok(false),
            _ => Err(Flow::Reference),
        },
    }
}

fn uid() -> u32 {
    // SAFETY: getuid has no preconditions.
    unsafe { libc::getuid() }
}

pub fn private_dir(path: &Path) -> Result<(), Flow> {
    let mut missing = Vec::new();
    let mut current = path;
    while !exists(current)? {
        missing.push(current);
        current = current.parent().ok_or(Flow::Reference)?;
    }
    for directory in missing.into_iter().rev() {
        match std::fs::DirBuilder::new().mode(0o700).create(directory) {
            Ok(()) => {}
            Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {}
            Err(_) => return Err(Flow::Reference),
        }
    }
    let linked = std::fs::symlink_metadata(path).map_err(|_| Flow::Reference)?;
    let info = std::fs::metadata(path).map_err(|_| Flow::Reference)?;
    if !info.is_dir() || linked.file_type().is_symlink() || info.uid() != uid() || info.mode() & 0o077 != 0 {
        return Err(Flow::Reference);
    }
    Ok(())
}

pub struct Lock {
    _file: std::fs::File,
}

impl Lock {
    pub fn acquire(path: &Path) -> Result<Lock, Flow> {
        let file = std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .mode(0o600)
            .open(path)
            .map_err(|_| Flow::Reference)?;
        loop {
            // SAFETY: flock on an open descriptor.
            if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX) } == 0 {
                return Ok(Lock { _file: file });
            }
            if std::io::Error::last_os_error().raw_os_error() != Some(libc::EINTR) {
                return Err(Flow::Reference);
            }
        }
    }
}

/// `read_json(cursor, 0)` for the values this module can prove: absent is 0, an integer is itself.
pub fn read_cursor(path: &Path) -> Result<i64, Flow> {
    let mut file = match std::fs::File::open(path) {
        Ok(file) => file,
        Err(error) if matches!(error.raw_os_error(), Some(libc::ENOENT | libc::ENOTDIR | libc::ELOOP)) => return Ok(0),
        Err(_) => return Err(Flow::Reference),
    };
    let mut raw = Vec::new();
    (&mut file).take(CURSOR_LIMIT + 1).read_to_end(&mut raw).map_err(|_| Flow::Reference)?;
    if raw.len() as u64 > CURSOR_LIMIT {
        return Err(Flow::Reference);
    }
    match serde_json::from_slice::<serde_json::Value>(&raw) {
        Ok(serde_json::Value::Number(number)) => number.as_i64().ok_or(Flow::Reference),
        _ => Err(Flow::Reference),
    }
}

/// `write_json(cursor, value)`: a private temporary file in the same directory, fsynced, renamed over the
/// cursor, then the directory fsynced.
pub fn write_cursor(path: &Path, value: i64) -> std::io::Result<()> {
    let directory = path.parent().ok_or_else(|| std::io::Error::other("cursor has no directory"))?;
    let name = path.file_name().ok_or_else(|| std::io::Error::other("cursor has no name"))?;
    let mut template = directory.as_os_str().as_bytes().to_vec();
    template.extend_from_slice(b"/.");
    template.extend_from_slice(name.as_bytes());
    template.extend_from_slice(b".XXXXXXXXXXXXXXXX\0");
    // SAFETY: template is a writable NUL-terminated mkstemp template.
    let descriptor = unsafe { libc::mkstemp(template.as_mut_ptr().cast()) };
    if descriptor < 0 {
        return Err(std::io::Error::last_os_error());
    }
    template.pop();
    let temporary = PathBuf::from(std::ffi::OsString::from_vec(template));
    // SAFETY: mkstemp returned a fresh descriptor that this function now owns.
    let mut file = unsafe { <std::fs::File as std::os::fd::FromRawFd>::from_raw_fd(descriptor) };
    let written = file
        .set_permissions(std::fs::Permissions::from_mode(0o600))
        .and_then(|()| file.write_all(value.to_string().as_bytes()))
        .and_then(|()| file.flush())
        .and_then(|()| fsync(&file))
        .and_then(|()| std::fs::rename(&temporary, path))
        .and_then(|()| fsync(&std::fs::File::open(directory)?));
    if written.is_err() {
        let _ = std::fs::remove_file(&temporary);
    }
    written
}

/// Plain `fsync`, like `os.fsync`; `File::sync_all` would request the much slower full flush on macOS.
fn fsync(file: &std::fs::File) -> std::io::Result<()> {
    // SAFETY: fsync on an open descriptor.
    if unsafe { libc::fsync(file.as_raw_fd()) } == 0 { Ok(()) } else { Err(std::io::Error::last_os_error()) }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(name: &str) -> PathBuf {
        let base = std::env::var_os("TMPDIR").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
        let path = base.join(format!("usr-hook-state-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&path);
        std::fs::create_dir_all(&path).unwrap();
        path
    }

    #[test]
    fn creates_every_missing_component_private() {
        let root = scratch("dirs");
        let target = root.join("a/b/state");
        private_dir(&target).unwrap();
        for part in ["a", "a/b", "a/b/state"] {
            assert_eq!(std::fs::metadata(root.join(part)).unwrap().mode() & 0o777, 0o700, "{part}");
        }
    }

    #[test]
    fn refuses_open_and_symlinked_directories() {
        let root = scratch("insecure");
        let open = root.join("open");
        std::fs::create_dir(&open).unwrap();
        std::fs::set_permissions(&open, std::fs::Permissions::from_mode(0o755)).unwrap();
        assert!(matches!(private_dir(&open), Err(Flow::Reference)));
        let link = root.join("link");
        std::os::unix::fs::symlink(root.join("open"), &link).unwrap();
        assert!(matches!(private_dir(&link), Err(Flow::Reference)));
    }

    #[test]
    fn cursor_round_trips_and_rejects_what_it_cannot_prove() {
        let root = scratch("cursor");
        let path = root.join("c.json");
        assert_eq!(read_cursor(&path).unwrap(), 0);
        write_cursor(&path, 7).unwrap();
        assert_eq!(std::fs::read(&path).unwrap(), b"7");
        assert_eq!(std::fs::metadata(&path).unwrap().mode() & 0o777, 0o600);
        assert_eq!(read_cursor(&path).unwrap(), 7);
        assert_eq!(std::fs::read_dir(&root).unwrap().count(), 1, "no temporary file is left behind");
        for bad in ["", "not json", "1.5", "\"3\"", "[1]", "true", "-0", "99999999999999999999"] {
            std::fs::write(&path, bad).unwrap();
            assert!(matches!(read_cursor(&path), Err(Flow::Reference)), "{bad}");
        }
    }
}
