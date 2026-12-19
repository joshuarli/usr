//! Whether the installed reference is the source this binary was ported from.
//!
//! The reference hooks are symlinks into the checkout, so a `git pull` changes them before
//! `sync` installs a matching binary. A native answer is only sound against the exact reference
//! it mirrors; any other installed reference, or one that cannot be read, runs the reference.

use std::ffi::OsStr;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};

use crate::fallback::Reference;

const DISK_LAUNCHER: &[u8] = include_bytes!("../../../dotfiles/base/.local/bin/agent-disk-pressure");
const DISK_MODULES: &[(&str, &[u8])] = &[
    ("agent-disk-pressure.xsh", include_bytes!("../../../tools/agent-disk-pressure/src/agent-disk-pressure.xsh")),
    ("agent_disk_pressure.xsh", include_bytes!("../../../tools/agent-disk-pressure/src/agent_disk_pressure.xsh")),
];
const GUARD_LAUNCHER: &[u8] = include_bytes!("../../../dotfiles/base/.config/devin/hooks/subagent-bridge-guard");
const GUARD_SCRIPT: &[u8] = include_bytes!("../../../dotfiles/base/.config/devin/hooks/subagent-bridge-guard.xsh");
const MAIL_LAUNCHER: &[u8] = include_bytes!("../../../dotfiles/base/.local/bin/agent-mail");
const MAIL_MODULES: &[(&str, &[u8])] = &[
    ("mail.xsh", include_bytes!("../../../tools/mail/mail.xsh")),
    ("mail_client.xsh", include_bytes!("../../../tools/mail/mail_client.xsh")),
    ("mail_help.xsh", include_bytes!("../../../tools/mail/mail_help.xsh")),
    ("mail_hub.xsh", include_bytes!("../../../tools/mail/mail_hub.xsh")),
    ("mail_json.xsh", include_bytes!("../../../tools/mail/mail_json.xsh")),
    ("mail_lib.xsh", include_bytes!("../../../tools/mail/mail_lib.xsh")),
    ("mail_mcp.xsh", include_bytes!("../../../tools/mail/mail_mcp.xsh")),
    ("mail_store.xsh", include_bytes!("../../../tools/mail/mail_store.xsh")),
    ("mail_worker.xsh", include_bytes!("../../../tools/mail/mail_worker.xsh")),
];

fn same(path: &Path, expected: &[u8]) -> bool {
    std::fs::read(path).is_ok_and(|bytes| bytes == expected)
}

/// The first `name` on `PATH` that is an executable file, as `sh` would find it.
fn on_path(path: &OsStr, name: &str) -> Option<PathBuf> {
    use std::os::unix::fs::PermissionsExt;
    path.as_bytes().split(|&byte| byte == b':').find_map(|entry| {
        let directory = if entry.is_empty() { Path::new(".") } else { Path::new(OsStr::from_bytes(entry)) };
        let candidate = directory.join(name);
        let metadata = std::fs::metadata(&candidate).ok()?;
        (metadata.is_file() && metadata.permissions().mode() & 0o111 != 0).then_some(candidate)
    })
}

/// Follow a launcher's symlinks to its checkout file, then resolve a path from that checkout root.
fn script_in_checkout(launcher: &Path, up: &str, relative: &str) -> Option<PathBuf> {
    let mut script = launcher.to_path_buf();
    for _ in 0..40 {
        let Ok(link) = std::fs::read_link(&script) else {
            let root = script.parent()?.join(up).canonicalize().ok()?;
            return Some(root.join(relative));
        };
        script = if link.is_absolute() { link } else { script.parent()?.join(link) };
    }
    None
}

/// `tools/mail/` as the `agent-mail` launcher resolves it.
fn mail_directory(launcher: &Path) -> Option<PathBuf> {
    script_in_checkout(launcher, "../../../..", "tools/mail")
}

/// Whether every embedded mail module matches the checkout the `agent-mail` launcher uses.
fn mail_current(launcher: &Path) -> bool {
    let Some(directory) = mail_directory(launcher) else { return false };
    MAIL_MODULES.iter().all(|(name, expected)| same(&directory.join(name), expected))
}

/// Whether every embedded disk module matches the checkout the `agent-disk-pressure` launcher uses.
fn disk_current(launcher: &Path) -> bool {
    let Some(directory) = script_in_checkout(launcher, "../../../..", "tools/agent-disk-pressure/src") else { return false };
    DISK_MODULES.iter().all(|(name, expected)| same(&directory.join(name), expected))
}

/// `subagent-bridge-guard.xsh` as the guard launcher resolves it.
fn guard_script(launcher: &Path) -> Option<PathBuf> {
    script_in_checkout(launcher, "../../../../..", "dotfiles/base/.config/devin/hooks/subagent-bridge-guard.xsh")
}

pub fn current(reference: &Reference) -> bool {
    let Some(home) = std::env::var_os("HOME") else { return false };
    let home = Path::new(&home);
    match reference {
        Reference::Disk => {
            let launcher = home.join(".local/bin/agent-disk-pressure");
            same(&launcher, DISK_LAUNCHER) && disk_current(&launcher)
        }
        Reference::Guard => {
            let launcher = home.join(".config/devin/hooks/subagent-bridge-guard");
            same(&launcher, GUARD_LAUNCHER) && guard_script(&launcher).is_some_and(|script| same(&script, GUARD_SCRIPT))
        }
        Reference::Mail(_) => {
            let Some(launcher) = std::env::var_os("PATH").and_then(|path| on_path(&path, "agent-mail")) else {
                return false;
            };
            same(&launcher, MAIL_LAUNCHER) && mail_current(&launcher)
        }
        Reference::Standards => true,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(name: &str) -> PathBuf {
        let root = std::env::temp_dir().join(format!("usr-hook-reference-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        root
    }

    #[test]
    fn mail_modules_follow_relative_links_from_the_final_launcher() {
        let root = scratch("links");
        let bin = root.join("checkout/dotfiles/base/.local/bin");
        std::fs::create_dir_all(&bin).unwrap();
        let modules = root.join("checkout/tools/mail");
        std::fs::create_dir_all(&modules).unwrap();
        std::fs::write(bin.join("agent-mail"), MAIL_LAUNCHER).unwrap();
        std::fs::create_dir_all(root.join("home/.local/bin")).unwrap();
        std::os::unix::fs::symlink("../../../checkout/dotfiles/base/.local/bin/agent-mail",
                                   root.join("home/.local/bin/agent-mail")).unwrap();
        let launcher = root.join("home/.local/bin/agent-mail");
        assert_eq!(mail_directory(&launcher).unwrap(), root.join("checkout").canonicalize().unwrap().join("tools/mail"));
        assert!(!mail_current(&launcher));
        for (name, bytes) in MAIL_MODULES {
            std::fs::write(modules.join(name), bytes).unwrap();
        }
        assert!(mail_current(&launcher));
        let (name, bytes) = MAIL_MODULES[0];
        std::fs::write(modules.join(name), [bytes, b"\n"].concat()).unwrap();
        assert!(!mail_current(&launcher));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn disk_modules_follow_relative_links_from_the_final_launcher() {
        let root = scratch("disk-links");
        let bin = root.join("checkout/dotfiles/base/.local/bin");
        std::fs::create_dir_all(&bin).unwrap();
        let modules = root.join("checkout/tools/agent-disk-pressure/src");
        std::fs::create_dir_all(&modules).unwrap();
        std::fs::write(bin.join("agent-disk-pressure"), DISK_LAUNCHER).unwrap();
        std::fs::create_dir_all(root.join("home/.local/bin")).unwrap();
        std::os::unix::fs::symlink("../../../checkout/dotfiles/base/.local/bin/agent-disk-pressure",
                                   root.join("home/.local/bin/agent-disk-pressure")).unwrap();
        let launcher = root.join("home/.local/bin/agent-disk-pressure");
        assert!(!disk_current(&launcher));
        for (name, bytes) in DISK_MODULES {
            std::fs::write(modules.join(name), bytes).unwrap();
        }
        assert!(disk_current(&launcher));
        let (name, bytes) = DISK_MODULES[1];
        std::fs::write(modules.join(name), [bytes, b"\n"].concat()).unwrap();
        assert!(!disk_current(&launcher));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn on_path_skips_non_executable_entries() {
        let root = scratch("path");
        for (directory, mode) in [("a", 0o644), ("b", 0o755)] {
            use std::os::unix::fs::PermissionsExt;
            std::fs::create_dir_all(root.join(directory)).unwrap();
            let file = root.join(directory).join("agent-mail");
            std::fs::write(&file, b"").unwrap();
            std::fs::set_permissions(&file, std::fs::Permissions::from_mode(mode)).unwrap();
        }
        let path = std::env::join_paths([root.join("missing"), root.join("a"), root.join("b")]).unwrap();
        assert_eq!(on_path(&path, "agent-mail"), Some(root.join("b/agent-mail")));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn guard_script_follows_relative_links_from_the_final_launcher() {
        let root = scratch("guard-links");
        let hooks = root.join("checkout/dotfiles/base/.config/devin/hooks");
        std::fs::create_dir_all(&hooks).unwrap();
        std::fs::write(hooks.join("subagent-bridge-guard"), GUARD_LAUNCHER).unwrap();
        std::fs::create_dir_all(root.join("home/.config/devin/hooks")).unwrap();
        std::os::unix::fs::symlink("../../../../checkout/dotfiles/base/.config/devin/hooks/subagent-bridge-guard",
                                   root.join("home/.config/devin/hooks/subagent-bridge-guard")).unwrap();
        let resolved = guard_script(&root.join("home/.config/devin/hooks/subagent-bridge-guard")).unwrap();
        assert_eq!(resolved,
                   root.join("checkout").canonicalize().unwrap().join("dotfiles/base/.config/devin/hooks/subagent-bridge-guard.xsh"));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn a_changed_or_unreadable_reference_is_not_current() {
        let root = scratch("same");
        let file = root.join("guard.xsh");
        std::fs::write(&file, GUARD_SCRIPT).unwrap();
        assert!(same(&file, GUARD_SCRIPT));
        std::fs::write(&file, [GUARD_SCRIPT, b"\n"].concat()).unwrap();
        assert!(!same(&file, GUARD_SCRIPT));
        assert!(!same(&root.join("missing"), GUARD_SCRIPT));
        std::fs::remove_dir_all(root).unwrap();
    }
}
