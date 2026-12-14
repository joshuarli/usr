//! Native port of `standards hook` (tools/standards/standards.xsh).
//!
//! Trigger metadata comes from `tools/standards/hook-manifest.json`, which the
//! XSH tool generates from the canonical Markdown standards. Every call
//! verifies the manifest against the standards directory by file set and
//! SHA-256, so an edited, added or removed standard runs the reference instead.
//! Text the two regex engines could read differently (anything outside printable
//! ASCII and whitespace), unproven constructs, and unusual filesystem errors also
//! run the reference. All of that happens before the first state write.

use std::cell::OnceCell;
use std::collections::BTreeSet;
use std::io::{Read, Write};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

use regex::bytes::RegexSetBuilder;
use serde_json::Value;
use sha2::{Digest, Sha256};

use crate::input::Input;
use crate::{Outcome, pyjson};

const INPUT_LIMIT: usize = 1 << 20;
const MAX_TEXT: usize = 1 << 20;
const STATE_SECONDS: f64 = 7.0 * 86400.0;
const MANIFEST_VERSION: i64 = 1;
const PATCH_PREFIXES: [&str; 2] = ["*** Add File: ", "*** Update File: "];

struct Fallback;

type Native<T> = Result<T, Fallback>;

impl From<std::io::Error> for Fallback {
    fn from(_: std::io::Error) -> Self {
        Fallback
    }
}

enum Item {
    Lit(char),
    Question,
    Star,
    Any,
    DirPrefix,
    SlashAny,
}

struct PathPattern {
    negated: bool,
    anchored: bool,
    dir_only: bool,
    items: Vec<Item>,
}

struct Trigger {
    paths: Vec<PathPattern>,
    shebang: Vec<String>,
    content: Vec<String>,
}

struct Standard {
    name: String,
    sha256: String,
    exact: bool,
    triggers: Vec<Trigger>,
}

struct Change {
    path: String,
    text: Vec<u8>,
    plain: OnceCell<bool>,
}

impl Change {
    fn first_line(&self) -> &[u8] {
        self.text.split(|&b| b == b'\n').next().unwrap_or(&[])
    }

    fn plain_text(&self) -> bool {
        *self.plain.get_or_init(|| plain(&self.text))
    }
}

/// Printable ASCII plus `\t \n \v \f \r`: text on which Python's `re` and the
/// Rust engine with Unicode off agree.
fn plain(bytes: &[u8]) -> bool {
    bytes.iter().all(|b| matches!(b, 0x20..=0x7e | 0x09..=0x0d))
}

fn py_space(c: char) -> bool {
    c.is_whitespace() || ('\x1c'..='\x1f').contains(&c)
}

fn patch_files(text: &str) -> Vec<String> {
    let mut found = Vec::new();
    for line in text.split('\n') {
        for prefix in PATCH_PREFIXES {
            if let Some(rest) = line.strip_prefix(prefix) {
                if !rest.is_empty() {
                    found.push(rest.trim_matches(py_space).to_owned());
                }
                break;
            }
        }
    }
    found
}

fn edited_paths(tool_input: Option<&Value>) -> Native<Vec<String>> {
    let mut paths = Vec::new();
    let mut texts: Vec<&str> = Vec::new();
    match tool_input {
        Some(Value::Object(fields)) => {
            for key in ["file_path", "notebook_path"] {
                if let Some(Value::String(value)) = fields.get(key)
                    && !value.is_empty()
                {
                    paths.push(value.clone());
                }
            }
            texts.extend(fields.values().filter_map(Value::as_str));
        }
        Some(Value::String(text)) => texts.push(text),
        _ => {}
    }
    let mut sources = 0;
    for text in texts {
        let found = patch_files(text);
        sources += usize::from(!found.is_empty());
        paths.extend(found);
    }
    // serde_json sorts object keys; the reference keeps their order, which decides
    // the order of paths found in more than one string value.
    if sources > 1 {
        return Err(Fallback);
    }
    let mut seen = BTreeSet::new();
    paths.retain(|path| seen.insert(path.clone()));
    Ok(paths)
}

fn python_path(raw: &str) -> Native<PathBuf> {
    if raw.contains('\0') {
        return Err(Fallback);
    }
    let parts: Vec<&str> = raw.split('/').filter(|part| !part.is_empty() && *part != ".").collect();
    let mut path = String::from(if raw.starts_with('/') { "/" } else { "" });
    path.push_str(&parts.join("/"));
    Ok(PathBuf::from(if path.is_empty() { ".".to_owned() } else { path }))
}

fn absent(error: &std::io::Error) -> bool {
    matches!(error.raw_os_error(), Some(libc::ENOENT | libc::ENOTDIR))
}

fn exists(path: &Path) -> Native<bool> {
    match std::fs::metadata(path) {
        Ok(_) => Ok(true),
        Err(error) if absent(&error) => Ok(false),
        Err(_) => Err(Fallback),
    }
}

fn is_file(path: &Path) -> Native<bool> {
    match std::fs::metadata(path) {
        Ok(metadata) => Ok(metadata.is_file()),
        Err(error) if absent(&error) => Ok(false),
        Err(_) => Err(Fallback),
    }
}

/// `read_text`: NUL bytes read as no text; files over the reference's limit run the reference.
fn read_text(path: &Path) -> Native<Vec<u8>> {
    let mut data = Vec::new();
    std::fs::File::open(path)?.take(MAX_TEXT as u64 + 1).read_to_end(&mut data)?;
    if data.len() > MAX_TEXT {
        return Err(Fallback);
    }
    if data.contains(&0) {
        data.clear();
    }
    Ok(data)
}

fn repo_relative(resolved: &Path) -> Native<String> {
    for parent in resolved.ancestors().skip(1) {
        if exists(&parent.join(".git"))? {
            let relative = resolved.strip_prefix(parent).map_err(|_| Fallback)?;
            return relative.to_str().map(str::to_owned).ok_or(Fallback);
        }
    }
    resolved.to_str().map(str::to_owned).ok_or(Fallback)
}

fn changes(event: &serde_json::Map<String, Value>) -> Native<Vec<Change>> {
    let cwd = match event.get("cwd") {
        Some(Value::String(cwd)) => python_path(cwd)?,
        _ => std::env::current_dir()?,
    };
    let mut found = Vec::new();
    for name in edited_paths(event.get("tool_input"))? {
        let path = if name.starts_with('/') { python_path(&name)? } else { cwd.join(python_path(&name)?) };
        if is_file(&path)? {
            let text = read_text(&path)?;
            let path = repo_relative(&std::fs::canonicalize(&path)?)?;
            found.push(Change { path, text, plain: OnceCell::new() });
        }
    }
    Ok(found)
}

fn parse_glob(body: &str) -> Vec<Item> {
    let chars: Vec<char> = body.chars().collect();
    let starts = |i: usize, token: &str| chars[i..].iter().take(token.len()).copied().eq(token.chars());
    let mut items = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        if starts(i, "**/") {
            items.push(Item::DirPrefix);
            i += 3;
        } else if starts(i, "/**") && i + 3 == chars.len() {
            items.push(Item::SlashAny);
            i += 3;
        } else if starts(i, "**") {
            items.push(Item::Any);
            i += 2;
        } else {
            items.push(match chars[i] {
                '*' => Item::Star,
                '?' => Item::Question,
                other => Item::Lit(other),
            });
            i += 1;
        }
    }
    items
}

fn run_of(text: &[char], allowed: impl Fn(char) -> bool) -> usize {
    text.iter().take_while(|&&c| allowed(c)).count()
}

fn fullmatch(items: &[Item], text: &[char]) -> bool {
    let Some((item, rest)) = items.split_first() else { return text.is_empty() };
    match item {
        Item::Lit(c) => text.first() == Some(c) && fullmatch(rest, &text[1..]),
        Item::Question => !text.is_empty() && fullmatch(rest, &text[1..]),
        Item::Star => (0..=run_of(text, |c| c != '/')).any(|k| fullmatch(rest, &text[k..])),
        Item::Any => (0..=run_of(text, |c| c != '\n')).any(|k| fullmatch(rest, &text[k..])),
        Item::DirPrefix => {
            fullmatch(rest, text)
                || text.iter().enumerate().take_while(|&(_, &c)| c != '\n').any(|(k, &c)| c == '/' && fullmatch(rest, &text[k + 1..]))
        }
        Item::SlashAny => {
            text.first() == Some(&'/') && (0..=run_of(&text[1..], |c| c != '\n')).any(|k| fullmatch(rest, &text[1 + k..]))
        }
    }
}

fn pattern_hits(pattern: &PathPattern, path: &str) -> bool {
    let parts: Vec<&str> = path.split('/').collect();
    let mut candidates: Vec<String> = if pattern.anchored {
        (1..parts.len()).map(|k| parts[..k].join("/")).collect()
    } else {
        parts[..parts.len() - 1].iter().map(|part| (*part).to_owned()).collect()
    };
    if !pattern.dir_only {
        candidates.push(if pattern.anchored { path.to_owned() } else { parts[parts.len() - 1].to_owned() });
    }
    candidates.iter().any(|candidate| fullmatch(&pattern.items, &candidate.chars().collect::<Vec<_>>()))
}

fn paths_match(patterns: &[PathPattern], path: &str) -> bool {
    let mut matched = false;
    for pattern in patterns {
        if pattern_hits(pattern, path) {
            matched = !pattern.negated;
        }
    }
    matched
}

fn any_match(patterns: &[String], haystack: &[u8]) -> Native<bool> {
    let set = RegexSetBuilder::new(patterns).unicode(false).multi_line(true).build().map_err(|_| Fallback)?;
    Ok(set.is_match(haystack))
}

fn gate(trigger: &Trigger, change: &Change) -> Native<bool> {
    if !trigger.paths.is_empty() && !paths_match(&trigger.paths, &change.path) {
        return Ok(false);
    }
    if trigger.shebang.is_empty() {
        return Ok(true);
    }
    let line = change.first_line();
    if !line.starts_with(b"#!") {
        return Ok(false);
    }
    if !plain(line) {
        return Err(Fallback);
    }
    any_match(&trigger.shebang, line)
}

fn scratch(path: &str) -> bool {
    path == ".work" || path.starts_with(".work/")
}

fn select<'a>(standards: &'a [Standard], announced: &BTreeSet<String>, changes: &'a [Change]) -> Native<Vec<(&'a Standard, &'a Change)>> {
    let pending: Vec<&Standard> = standards.iter().filter(|s| !announced.contains(&s.name)).collect();
    if pending.iter().any(|standard| !standard.exact) {
        return Err(Fallback);
    }
    let mut found: Vec<Option<&Change>> = vec![None; pending.len()];
    for change in changes.iter().filter(|change| !scratch(&change.path)) {
        let mut patterns: Vec<&str> = Vec::new();
        let mut owners: Vec<usize> = Vec::new();
        for (index, standard) in pending.iter().enumerate() {
            if found[index].is_some() {
                continue;
            }
            let mut contents: Vec<&Trigger> = Vec::new();
            for trigger in &standard.triggers {
                if !gate(trigger, change)? {
                    continue;
                }
                if trigger.content.is_empty() {
                    found[index] = Some(change);
                    break;
                }
                contents.push(trigger);
            }
            if found[index].is_none() {
                for pattern in contents.iter().flat_map(|trigger| &trigger.content) {
                    patterns.push(pattern);
                    owners.push(index);
                }
            }
        }
        if patterns.is_empty() {
            continue;
        }
        if !change.plain_text() {
            return Err(Fallback);
        }
        let set = RegexSetBuilder::new(&patterns).unicode(false).multi_line(true).build().map_err(|_| Fallback)?;
        for hit in set.matches(&change.text).iter() {
            found[owners[hit]].get_or_insert(change);
        }
    }
    Ok(pending.into_iter().zip(found).filter_map(|(standard, change)| change.map(|change| (standard, change))).collect())
}

fn text_of<'a>(value: &'a Value, key: &str) -> Native<&'a str> {
    value.get(key).and_then(Value::as_str).ok_or(Fallback)
}

fn list_of<'a>(value: &'a Value, key: &str) -> Native<&'a Vec<Value>> {
    value.get(key).and_then(Value::as_array).ok_or(Fallback)
}

fn flag(value: &Value, key: &str) -> Native<bool> {
    value.get(key).and_then(Value::as_bool).ok_or(Fallback)
}

fn strings(value: &Value, key: &str) -> Native<Vec<String>> {
    list_of(value, key)?.iter().map(|item| item.as_str().map(str::to_owned).ok_or(Fallback)).collect()
}

fn parse_manifest(raw: &[u8]) -> Native<Vec<Standard>> {
    let document: Value = serde_json::from_slice(raw).map_err(|_| Fallback)?;
    if document.get("version").and_then(Value::as_i64) != Some(MANIFEST_VERSION) {
        return Err(Fallback);
    }
    let mut standards = Vec::new();
    for entry in list_of(&document, "standards")? {
        let mut triggers = Vec::new();
        for trigger in list_of(entry, "triggers")? {
            let mut paths = Vec::new();
            for pattern in list_of(trigger, "paths")? {
                paths.push(PathPattern {
                    negated: flag(pattern, "negated")?,
                    anchored: flag(pattern, "anchored")?,
                    dir_only: flag(pattern, "dir")?,
                    items: parse_glob(text_of(pattern, "body")?),
                });
            }
            triggers.push(Trigger { paths, shebang: strings(trigger, "shebang")?, content: strings(trigger, "content")? });
        }
        standards.push(Standard {
            name: text_of(entry, "name")?.to_owned(),
            sha256: text_of(entry, "sha256")?.to_owned(),
            exact: flag(entry, "exact")?,
            triggers,
        });
    }
    Ok(standards)
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

const DIGEST_BUFFER: usize = 128 * 1024;

/// SHA-256 of a standard's file, read with one `read` unless it fills the buffer. A short read on a
/// regular file that is not at its end only makes the digest differ, which runs the reference.
fn file_digest(directory: &std::fs::File, name: &std::ffi::CStr, buffer: &mut Vec<u8>) -> Native<String> {
    use std::os::fd::{AsRawFd, FromRawFd};
    // SAFETY: directory is an open descriptor and name is NUL-terminated.
    let descriptor = unsafe { libc::openat(directory.as_raw_fd(), name.as_ptr(), libc::O_RDONLY | libc::O_CLOEXEC) };
    if descriptor < 0 {
        return Err(Fallback);
    }
    // SAFETY: openat returned a fresh descriptor this function now owns.
    let mut file = unsafe { std::fs::File::from_raw_fd(descriptor) };
    buffer.resize(DIGEST_BUFFER, 0);
    let mut filled = file.read(buffer)?;
    if filled == DIGEST_BUFFER {
        file.read_to_end(buffer)?;
        filled = buffer.len();
    }
    Ok(hex(&Sha256::digest(&buffer[..filled])))
}

/// The reference lists `directory.glob("*.md")`; the manifest is trusted only when that
/// listing and every file's content match what it was generated from.
fn verified_standards(directory: &Path, manifest: &Path) -> Native<Vec<Standard>> {
    let standards = parse_manifest(&std::fs::read(manifest)?)?;
    let mut listed = BTreeSet::new();
    for entry in std::fs::read_dir(directory)? {
        let name = entry?.file_name();
        let bytes = std::os::unix::ffi::OsStrExt::as_bytes(name.as_os_str());
        if bytes.len() >= 3 && bytes[bytes.len() - 3..].eq_ignore_ascii_case(b".md") {
            listed.insert(name.into_string().map_err(|_| Fallback)?);
        }
    }
    let expected: BTreeSet<String> = standards.iter().map(|s| format!("{}.md", s.name)).collect();
    if listed != expected {
        return Err(Fallback);
    }
    let directory = std::fs::File::open(directory)?;
    let mut buffer = Vec::with_capacity(DIGEST_BUFFER);
    for standard in &standards {
        let name = std::ffi::CString::new(format!("{}.md", standard.name)).map_err(|_| Fallback)?;
        if file_digest(&directory, &name, &mut buffer)? != standard.sha256 {
            return Err(Fallback);
        }
    }
    Ok(standards)
}

/// Where the reference finds its standards: the installed wrapper resolves to the repository, whose
/// `tools/standards/standards.xsh` names the standards directory and holds the manifest.
fn locate(home: &std::ffi::OsStr) -> Native<(PathBuf, PathBuf)> {
    let wrapper = std::fs::canonicalize(Path::new(home).join(".local/bin/standards"))?;
    let root = wrapper.ancestors().nth(5).ok_or(Fallback)?;
    let script = std::fs::canonicalize(root.join("tools/standards/standards.xsh"))?;
    let repository = script.ancestors().nth(3).ok_or(Fallback)?;
    let directory = repository.join("dotfiles/base/.agents/standards");
    directory.to_str().ok_or(Fallback)?;
    Ok((directory, script.with_file_name("hook-manifest.json")))
}

fn home() -> Native<std::ffi::OsString> {
    std::env::var_os("HOME").filter(|home| !home.is_empty()).ok_or(Fallback)
}

fn state_directory() -> Native<PathBuf> {
    let base = match std::env::var_os("XDG_CACHE_HOME").filter(|dir| !dir.is_empty()) {
        Some(dir) => PathBuf::from(dir),
        None => Path::new(&home()?).join(".cache"),
    };
    Ok(base.join("standards-hook"))
}

fn state_key(event: &serde_json::Map<String, Value>, session: &str) -> Native<String> {
    let agent = match event.get("agent_id") {
        None => "",
        Some(Value::String(agent)) => agent,
        Some(_) => return Err(Fallback),
    };
    Ok(hex(&Sha256::digest(format!("{session}\0{agent}"))))
}

fn announced(path: &Path) -> Native<BTreeSet<String>> {
    if !exists(path)? {
        return Ok(BTreeSet::new());
    }
    let raw = std::fs::read(path)?;
    if !plain(&raw) {
        return Err(Fallback);
    }
    let text = String::from_utf8(raw).map_err(|_| Fallback)?;
    Ok(text.split(|c: char| matches!(c, ' ' | '\t'..='\r')).filter(|name| !name.is_empty()).map(str::to_owned).collect())
}

fn seconds(seconds: i64, nanoseconds: i64) -> f64 {
    seconds as f64 + nanoseconds as f64 * 1e-9
}

fn prune(directory: &Path, now: f64) -> Native<()> {
    for entry in std::fs::read_dir(directory)? {
        let entry = entry?;
        let metadata = std::fs::metadata(entry.path())?;
        if now - seconds(metadata.mtime(), metadata.mtime_nsec()) > STATE_SECONDS {
            match std::fs::remove_file(entry.path()) {
                Ok(()) => {}
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
                Err(_) => return Err(Fallback),
            }
        }
    }
    Ok(())
}

fn save(state: &Path, names: &BTreeSet<String>) -> Native<()> {
    let name = state.file_name().and_then(|name| name.to_str()).ok_or(Fallback)?;
    let partial = state.with_file_name(format!("{name}.{}.tmp", std::process::id()));
    let mut body = names.iter().map(String::as_str).collect::<Vec<_>>().join("\n");
    body.push('\n');
    let written = std::fs::File::create(&partial).and_then(|mut file| file.write_all(body.as_bytes()))
        .and_then(|()| std::fs::rename(&partial, state));
    if written.is_err() {
        let _ = std::fs::remove_file(&partial);
        return Err(Fallback);
    }
    Ok(())
}

fn now() -> f64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0)
}

fn answer(input: &mut Input) -> Native<Vec<u8>> {
    let Ok(raw) = input.read_up_to(INPUT_LIMIT + 1) else { return Ok(Vec::new()) };
    if raw.len() > INPUT_LIMIT {
        return Ok(Vec::new());
    }
    let event: Value = serde_json::from_slice(raw).map_err(|_| Fallback)?;
    let Value::Object(event) = event else { return Ok(Vec::new()) };
    if event.get("hook_event_name").and_then(Value::as_str) != Some("PostToolUse") {
        return Ok(Vec::new());
    }
    let session = match event.get("session_id") {
        Some(Value::String(session)) if !session.is_empty() => session,
        Some(other) if !pyjson::truthy(other) => return Ok(Vec::new()),
        None => return Ok(Vec::new()),
        Some(_) => return Err(Fallback),
    };
    let changes = changes(&event)?;
    if changes.is_empty() {
        return Ok(Vec::new());
    }
    let state_dir = state_directory()?;
    let state = state_dir.join(state_key(&event, session)?);
    let announced = announced(&state)?;
    let (directory, manifest) = locate(&home()?)?;
    let standards = verified_standards(&directory, &manifest)?;
    let fresh = select(&standards, &announced, &changes)?;
    if fresh.is_empty() {
        return Ok(Vec::new());
    }
    std::fs::create_dir_all(&state_dir)?;
    prune(&state_dir, now())?;
    let mut names = announced;
    names.extend(fresh.iter().map(|(standard, _)| standard.name.clone()));
    save(&state, &names)?;
    let listed: Vec<String> = fresh.iter()
        .map(|(standard, change)| format!("`{}` ({}/{}.md, for {})", standard.name, directory.display(), standard.name, change.path))
        .collect();
    let message = format!(
        "Coding standards now apply to this session's edits: {}. Follow their `## Code` rules while writing; \
the completion gate in ~/.agents/instructions/coding-standards.md checks them before you report done.",
        listed.join("; ")
    );
    Ok(pyjson::additional_context("PostToolUse", &message))
}

pub fn hook(input: &mut Input) -> Outcome {
    match answer(input) {
        Ok(stdout) => Outcome::Exit { stdout, code: 0 },
        Err(Fallback) => Outcome::Fallback,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn glob(body: &str, path: &str, anchored: bool, dir_only: bool) -> bool {
        let pattern = PathPattern { negated: false, anchored, dir_only, items: parse_glob(body) };
        pattern_hits(&pattern, path)
    }

    #[test]
    fn globs_follow_gitignore_semantics() {
        assert!(glob("*.css", "web/src/card.css", false, false));
        assert!(!glob("src/main.rs", "crates/x/src/main.rs", true, false));
        assert!(glob("**/src/main.rs", "crates/x/src/main.rs", true, false));
        assert!(glob("**/src/main.rs", "src/main.rs", true, false));
        assert!(glob("bin", "tools/bin/run", false, true));
        assert!(!glob("bin", "tools/bin", false, true));
        assert!(glob(".github/workflows/**", ".github/workflows/ci.yml", true, false));
        assert!(!glob(".github/workflows/**", "svc/.github/workflows/ci.yml", true, false));
        assert!(glob("a?c", "abc", false, false));
        assert!(!glob("a?c", "a/c", false, false));
    }

    #[test]
    fn disposable_scratch_under_work_is_never_selected() {
        assert!(scratch(".work/tmp/brief.md"));
        assert!(scratch(".work/wt"));
        assert!(scratch(".work"));
        assert!(!scratch("docs/.work/notes.md"));
        assert!(!scratch(".workspace/a.md"));
        assert!(!scratch("work/a.md"));
    }

    #[test]
    fn patch_headers_are_stripped_like_python() {
        let text = "*** Begin Patch\n*** Update File:  a b.py \r\n*** Add File: \n*** Add File: c.rs\n*** Add File:    \n";
        assert_eq!(patch_files(text), vec!["a b.py", "c.rs", ""]);
        assert_eq!(patch_files("*** Add File: \x1cx\x1f"), vec!["x"]);
    }

    #[test]
    fn plain_text_is_printable_ascii_and_whitespace() {
        assert!(plain(b"fn main() {}\r\n\t\x0b\x0c"));
        assert!(!plain("caf\u{e9}".as_bytes()));
        assert!(!plain(b"a\x1fb"));
        assert!(!plain(b"a\x7f"));
    }

    #[test]
    fn python_paths_drop_dot_components() {
        assert_eq!(python_path("a//./b/").ok().unwrap(), PathBuf::from("a/b"));
        assert_eq!(python_path("/a/./b").ok().unwrap(), PathBuf::from("/a/b"));
        assert_eq!(python_path("").ok().unwrap(), PathBuf::from("."));
        assert!(python_path("a\0b").is_err());
    }
}
