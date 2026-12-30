//! The ancestor walk of `session_name()` in tools/mail/mail_lib.xsh.

use sha2::{Digest, Sha256};

pub const AGENTS: [&str; 9] =
    ["claude", "codex", "pi", "opencode", "devin", "agy", "dsh", "fx", "muse"];

/// One row of the reference's `ps` table.
pub struct Process {
    pub parent: u32,
    pub started: String,
    pub command: String,
}

/// A running agent harness.
pub struct Agent {
    pub name: &'static str,
    pub pid: u32,
    pub started: String,
}

impl Agent {
    /// Unique across PID reuse.
    pub fn identity(&self) -> String {
        let digest = Sha256::digest(self.started.as_bytes());
        let hex: String = digest.iter().take(8).map(|b| format!("{b:02x}")).collect();
        format!("{}-{}-{hex}", self.name, self.pid)
    }
}

fn nearest(parent: u32, mut inspect: impl FnMut(u32) -> Option<Process>) -> Option<Agent> {
    let mut pid = parent;
    while pid > 1 {
        let process = inspect(pid)?;
        let command = process.command.rsplit('/').next().unwrap_or("");
        if let Some(name) = AGENTS.into_iter().find(|agent| *agent == command) {
            return Some(Agent { name, pid, started: process.started });
        }
        pid = process.parent;
    }
    None
}

/// The nearest agent ancestor, without starting a process.
pub fn agent(parent: u32) -> Option<Agent> {
    nearest(parent, platform::inspect)
}

/// The identity of the nearest agent ancestor, or None when the reference would
/// fail or this platform cannot read the table.
pub fn derive(parent: u32, inspect: impl FnMut(u32) -> Option<Process>) -> Option<String> {
    nearest(parent, inspect).map(|agent| agent.identity())
}

#[cfg(not(target_os = "linux"))]
pub fn lookup(parent: u32) -> Option<String> {
    derive(parent, platform::inspect)
}

#[cfg(target_os = "linux")]
pub fn lookup(parent: u32) -> Option<String> {
    let output = std::process::Command::new("ps")
        .args(["-axo", "pid=,ppid=,lstart=,comm="])
        .env("LC_ALL", "C")
        .output().ok()?;
    if !output.status.success() || !output.stderr.is_empty() {
        return None;
    }
    linux_lookup(parent, std::str::from_utf8(&output.stdout).ok()?)
}

#[cfg(any(target_os = "linux", test))]
fn linux_lookup(parent: u32, listing: &str) -> Option<String> {
    let row = regex::Regex::new(r"^ *([0-9]+) +([0-9]+) +([^ ]+ +[^ ]+ +[0-9]+ +[^ ]+ +[0-9]+) +(.+?) *$").expect("ps pattern");
    let mut processes = std::collections::HashMap::new();
    for fields in listing.lines().filter_map(|line| row.captures(line)) {
        let pid: u32 = fields[1].parse().ok()?;
        processes.insert(pid, Process {
            parent: fields[2].parse().ok()?,
            started: fields[3].to_owned(),
            command: fields[4].trim().to_owned(),
        });
    }
    derive(parent, |pid| processes.remove(&pid))
}

#[cfg(target_os = "macos")]
mod platform {
    use super::Process;
    use std::ffi::CStr;

    unsafe extern "C" {
        fn tzset();
    }

    const WEEKDAYS: [&str; 7] = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
    const MONTHS: [&str; 12] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

    /// `lstart` as `ps` prints it in the C locale: `%a %b %e %H:%M:%S %Y` in local time.
    fn started(seconds: u64) -> Option<String> {
        let time = libc::time_t::try_from(seconds).ok()?;
        // SAFETY: tzset has no preconditions.
        unsafe { tzset() };
        // SAFETY: tm is plain data for which all-zero bytes are valid.
        let mut local: libc::tm = unsafe { std::mem::zeroed() };
        // SAFETY: both pointers are valid for the call.
        if unsafe { libc::localtime_r(&time, &mut local) }.is_null() {
            return None;
        }
        let weekday = WEEKDAYS.get(usize::try_from(local.tm_wday).ok()?)?;
        let month = MONTHS.get(usize::try_from(local.tm_mon).ok()?)?;
        Some(format!(
            "{weekday} {month} {:2} {:02}:{:02}:{:02} {}",
            local.tm_mday,
            local.tm_hour,
            local.tm_min,
            local.tm_sec,
            i64::from(local.tm_year) + 1900
        ))
    }

    /// `argv[0]` from the kernel's argument block, which is what `ps comm=` prints.
    fn argv0(pid: u32) -> Option<String> {
        let mut mib = [libc::CTL_KERN, libc::KERN_PROCARGS2, libc::c_int::try_from(pid).ok()?];
        let mut size: libc::size_t = 0;
        // SAFETY: a size query with a null buffer.
        if unsafe { libc::sysctl(mib.as_mut_ptr(), 3, std::ptr::null_mut(), &mut size, std::ptr::null_mut(), 0) } != 0 {
            return None;
        }
        let mut buffer = vec![0u8; size];
        // SAFETY: buffer holds `size` writable bytes.
        if unsafe { libc::sysctl(mib.as_mut_ptr(), 3, buffer.as_mut_ptr().cast(), &mut size, std::ptr::null_mut(), 0) } != 0 {
            return None;
        }
        buffer.truncate(size);
        let count = i32::from_ne_bytes(buffer.get(..4)?.try_into().ok()?);
        if count < 1 {
            return None;
        }
        let rest = buffer.get(4..)?;
        let path_end = rest.iter().position(|&b| b == 0)?;
        let after = &rest[path_end..];
        let skip = after.iter().position(|&b| b != 0)?;
        let argument = CStr::from_bytes_until_nul(&after[skip..]).ok()?;
        let text = argument.to_str().ok()?;
        let printable = text.bytes().all(|b| (0x20..0x7f).contains(&b));
        (printable && !text.is_empty() && text.trim() == text).then(|| text.to_string())
    }

    pub fn inspect(pid: u32) -> Option<Process> {
        // SAFETY: proc_bsdinfo is plain data for which all-zero bytes are valid.
        let mut info: libc::proc_bsdinfo = unsafe { std::mem::zeroed() };
        let size = std::mem::size_of::<libc::proc_bsdinfo>() as libc::c_int;
        let target = libc::c_int::try_from(pid).ok()?;
        // SAFETY: proc_pidinfo writes at most `size` bytes into info.
        let got = unsafe { libc::proc_pidinfo(target, libc::PROC_PIDTBSDINFO, 0, (&mut info as *mut libc::proc_bsdinfo).cast(), size) };
        if got != size || info.pbi_pid != pid {
            return None;
        }
        Some(Process { parent: info.pbi_ppid, started: started(info.pbi_start_tvsec)?, command: argv0(pid)? })
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        fn listing() -> Vec<(u32, u32, String, String)> {
            let output = std::process::Command::new("ps")
                .args(["-axo", "pid=,ppid=,lstart=,comm="])
                .env("LC_ALL", "C")
                .output()
                .expect("ps runs");
            let text = String::from_utf8(output.stdout).expect("ps output is UTF-8");
            text.lines()
                .filter_map(|line| {
                    let mut fields = line.split_whitespace();
                    let pid = fields.next()?.parse().ok()?;
                    let parent = fields.next()?.parse().ok()?;
                    let start: Vec<&str> = fields.by_ref().take(5).collect();
                    let command: Vec<&str> = fields.collect();
                    Some((pid, parent, start.join(" "), command.join(" ")))
                })
                .collect()
        }

        #[test]
        fn matches_ps_for_every_readable_process() {
            let before = listing();
            let inspected: Vec<_> = before.iter().map(|row| inspect(row.0)).collect();
            let after = listing();
            let mut compared = 0;
            for (row, process) in before.iter().zip(inspected) {
                let (pid, parent, start, command) = row;
                let steady = after.iter().any(|other| other == row);
                let Some(process) = process.filter(|_| steady) else { continue };
                assert_eq!(process.parent, *parent, "ppid of {pid}");
                assert_eq!(&process.started.split_whitespace().collect::<Vec<_>>().join(" "), start, "lstart of {pid}");
                assert_eq!(&process.command.split_whitespace().collect::<Vec<_>>().join(" "), command, "comm of {pid}");
                compared += 1;
            }
            assert!(compared > 5, "only {compared} processes were comparable");
        }

        #[test]
        fn lstart_keeps_the_padding_the_digest_covers() {
            let (pid, _, _, _) = listing().into_iter().find(|row| row.0 == std::process::id()).expect("own process");
            let reference = std::process::Command::new("ps")
                .args(["-o", "lstart=", "-p", &pid.to_string()])
                .env("LC_ALL", "C")
                .output()
                .expect("ps runs");
            let text = String::from_utf8(reference.stdout).expect("UTF-8");
            assert_eq!(inspect(pid).expect("own process is readable").started, text.trim());
        }
    }
}

#[cfg(target_os = "linux")]
mod platform {
    use super::Process;

    /// `started` is in clock ticks since boot, not the `lstart` text that `lookup` digests.
    pub fn inspect(pid: u32) -> Option<Process> {
        let stat = std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
        let (head, tail) = stat.rsplit_once(')')?;
        let command = head.split_once('(')?.1.to_owned();
        let mut fields = tail.split_whitespace();
        let parent = fields.nth(1)?.parse().ok()?;
        Some(Process { parent, started: fields.nth(17)?.to_owned(), command })
    }
}

#[cfg(not(any(target_os = "macos", target_os = "linux")))]
mod platform {
    use super::Process;

    pub fn inspect(_pid: u32) -> Option<Process> {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn table(rows: &'static [(u32, u32, &'static str, &'static str)]) -> impl Fn(u32) -> Option<Process> {
        move |pid| {
            rows.iter().find(|row| row.0 == pid).map(|row| Process { parent: row.1, started: row.2.to_string(), command: row.3.to_string() })
        }
    }

    #[test]
    fn linux_table_preserves_start_padding_and_nearest_comm() {
        let rows = " 80  40 Fri Dec  4 10:00:00 2026 sh (worker)\n\
                    40 30 Fri Dec  4 09:00:00 2026 /opt/bin/codex  \n\
                    30 1 Thu Dec  3 10:00:00 2026 claude\n";
        assert_eq!(linux_lookup(80, rows), derive(40, table(&[(40, 1, "Fri Dec  4 09:00:00 2026", "codex")])));
        assert_eq!(linux_lookup(80, &rows.replace("codex", "codex helper")), linux_lookup(30, rows));
        assert_eq!(linux_lookup(80, &rows.replace("40 30", "bad")), None);
        assert_eq!(linux_lookup(80, &rows.replace("80  40", "80  80")), None);
        assert_eq!(linux_lookup(1, rows), None);
    }

    #[test]
    fn nearest_agent_wins_and_basename_is_compared() {
        let inspect = table(&[
            (50, 40, "Fri Dec  4 10:00:00 2026", "/bin/sh"),
            (40, 30, "Fri Dec  4 09:00:00 2026", "/opt/bin/codex"),
            (30, 1, "Fri Dec  4 08:00:00 2026", "claude"),
        ]);
        let digest = Sha256::digest(b"Fri Dec  4 09:00:00 2026");
        let hex: String = digest.iter().take(8).map(|b| format!("{b:02x}")).collect();
        assert_eq!(derive(50, inspect), Some(format!("codex-40-{hex}")));
    }

    #[test]
    fn unreadable_ancestors_and_missing_agents_are_left_to_the_reference() {
        assert_eq!(derive(50, table(&[(50, 40, "x", "sh")])), None);
        assert_eq!(derive(50, table(&[(50, 1, "x", "sh")])), None);
        assert_eq!(derive(1, table(&[])), None);
    }

    #[test]
    fn a_path_ending_in_a_slash_is_not_an_agent() {
        assert_eq!(derive(50, table(&[(50, 1, "x", "/usr/claude/")])), None);
    }
}
