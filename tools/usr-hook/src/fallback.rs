//! Run the reference hook with the exact stdin bytes it would have read.

use std::ffi::OsString;
use std::io::{Seek, SeekFrom, Write};
use std::os::fd::AsRawFd;
use std::os::unix::fs::OpenOptionsExt;
use std::os::unix::process::CommandExt;
use std::process::{Command, ExitCode};

use crate::input::Input;

pub enum Reference {
    Disk,
    Standards,
    Guard,
    Mail(String),
}

/// The reference hook command line, as the `sh -c` hook command would run it.
fn argv(reference: Reference) -> Vec<OsString> {
    let home = std::env::var_os("HOME").unwrap_or_default();
    match reference {
        Reference::Disk => {
            let mut path = home;
            path.push("/.local/bin/agent-disk-pressure");
            let mut argv: Vec<OsString> = vec!["python3".into(), "-I".into(), "-S".into()];
            argv.extend(fixture_prelude());
            argv.push(path);
            argv.push("hook".into());
            argv
        }
        Reference::Standards => {
            let mut path = home;
            path.push("/.local/bin/standards");
            vec![path, "hook".into()]
        }
        Reference::Guard => {
            let mut path = home;
            path.push("/.config/devin/hooks/subagent-bridge-guard");
            vec![path]
        }
        Reference::Mail(event) => vec!["agent-mail".into(), "hook".into(), event.into()],
    }
}

/// Test builds forward the replay fixture's controlled statvfs counters to the reference.
#[cfg(feature = "fixture")]
fn fixture_prelude() -> Vec<OsString> {
    match std::env::var_os("HOOK_FASTPATH_STATVFS") {
        Some(prelude) => vec!["-c".into(), prelude],
        None => Vec::new(),
    }
}

#[cfg(not(feature = "fixture"))]
fn fixture_prelude() -> Vec<OsString> {
    Vec::new()
}

fn replay_file(bytes: &[u8]) -> std::io::Result<std::fs::File> {
    let configured = std::env::var_os("TMPDIR").filter(|d| !d.is_empty());
    let mut last = std::io::Error::other("no unique replay file name");
    for directory in configured.iter().map(std::path::PathBuf::from).chain([std::path::PathBuf::from("/tmp")]) {
        match replay_file_in(&directory, bytes) {
            Ok(file) => return Ok(file),
            Err(error) => last = error,
        }
    }
    Err(last)
}

fn replay_file_in(directory: &std::path::Path, bytes: &[u8]) -> std::io::Result<std::fs::File> {
    let stamp = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
    for attempt in 0..16u32 {
        let path = directory.join(format!(".usr-hook-{}-{stamp:x}-{attempt}", std::process::id()));
        match std::fs::OpenOptions::new().read(true).write(true).create_new(true).mode(0o600).open(&path) {
            Ok(mut file) => {
                let _ = std::fs::remove_file(&path);
                file.write_all(bytes)?;
                file.seek(SeekFrom::Start(0))?;
                return Ok(file);
            }
            Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(error) => return Err(error),
        }
    }
    Err(std::io::Error::other("no unique replay file name"))
}

pub fn run(reference: Reference, input: &mut Input) -> ExitCode {
    let argv = argv(reference);
    let file = match input.drain().and_then(replay_file) {
        Ok(file) => file,
        Err(error) => {
            eprintln!("usr-hook: cannot replay stdin to {}: {error}", argv[0].to_string_lossy());
            return ExitCode::from(125);
        }
    };
    // SAFETY: dup2 on two valid descriptors; the file stays open until exec replaces this process.
    let error = if unsafe { libc::dup2(file.as_raw_fd(), 0) } < 0 {
        std::io::Error::last_os_error()
    } else {
        // SAFETY: restoring the default disposition before exec has no preconditions.
        unsafe { libc::signal(libc::SIGPIPE, libc::SIG_DFL) };
        Command::new(&argv[0]).args(&argv[1..]).exec()
    };
    eprintln!("usr-hook: cannot run {}: {error}", argv[0].to_string_lossy());
    ExitCode::from(125)
}
