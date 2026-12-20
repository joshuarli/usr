//! Static inventory collectors: walk a fixture tree standing in for
//! `/System` and record bundles, executables, XPC services, and the
//! dyld shared cache. Read-only; no subprocesses.
//!
//! Every record is unclassified (`Disposition::Unknown`, `qualified`
//! false, no mechanism): classification is catalog/planner work, never
//! guessed here. Unreadable entries become `CollectorError`s and the
//! walk continues with siblings.
//!
//! Symlink policy (documented choice): symlinks are never followed
//! during descent. A symlink whose canonical target was already
//! recorded yields no duplicate record — the existing record gains a
//! `symlink-to` edge pointing at the alias path (dedupe is silent, no
//! error). A symlink to an unseen target is processed once through the
//! alias; the real path, when reached later, dedupes against the
//! canonical-path visited set. Symlink loops therefore terminate: a
//! looped or dangling symlink fails `canonicalize` and becomes a
//! `CollectorError` instead of being descended into.
//!
//! dyld mapping: there is no `Kind` variant for the dyld shared cache,
//! so a `dyld_shared_cache_*` file is recorded as `Kind::Bundle` with
//! id `dyld-shared-cache:<basename>`, capabilities
//! `["dyld-shared-cache"]`, and purpose `"dyld shared cache"`.

use crate::collectors::launchd::{plist_all, plist_get};
use crate::model::*;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

struct State {
    records: Vec<Record>,
    errors: Vec<CollectorError>,
    /// Canonical paths already descended into / recorded.
    visited: HashSet<PathBuf>,
    /// Canonical path -> index into `records`, for dedupe + alias edges.
    by_canonical: HashMap<PathBuf, usize>,
}

fn base_record(id: String, kind: Kind, build: &BuildId, location: String) -> Record {
    Record {
        id,
        kind,
        build: build.clone(),
        location,
        owning_bundle: None,
        purpose: None,
        capabilities: Vec::new(),
        edges: Vec::new(),
        evidence: Vec::new(),
        security: "unknown".into(),
        disposition: Disposition::Unknown,
        mechanism: None,
        qualified: false,
    }
}

fn push_error(state: &mut State, path: &Path, error: String) {
    state.errors.push(CollectorError { path: path.display().to_string(), error });
}

/// Mach-O magic (first 4 bytes, as stored) -> arch label.
/// Note: the magic alone cannot distinguish arm64 from x86_64 for
/// 64-bit Mach-O; the convention here is little-endian 64-bit = arm64,
/// big-endian 64-bit = x86_64, matching the common fixture layout.
fn macho_arch(b: &[u8]) -> Option<&'static str> {
    match b {
        [0xFE, 0xED, 0xFA, 0xCE, ..] => Some("x86"),
        [0xFE, 0xED, 0xFA, 0xCF, ..] => Some("x86_64"),
        [0xCE, 0xFA, 0xED, 0xFE, ..] => Some("i386"),
        [0xCF, 0xFA, 0xED, 0xFE, ..] => Some("arm64"),
        [0xCA, 0xFE, 0xBA, 0xBE, ..] | [0xBE, 0xBA, 0xFE, 0xCA, ..] => Some("universal"),
        _ => None,
    }
}

fn bundle_kind(name: &str) -> Option<Kind> {
    if name.ends_with(".app") {
        Some(Kind::Bundle)
    } else if name.ends_with(".framework") {
        Some(Kind::Framework)
    } else if name.ends_with(".appex") || name.ends_with(".plugin") || name.ends_with(".wdgt") {
        Some(Kind::Extension)
    } else if name.ends_with(".xpc") {
        Some(Kind::XpcService)
    } else {
        None
    }
}

/// Walk `root` recursively and collect static records.
/// Returns records sorted by id and errors in walk order (sorted by
/// path for determinism).
pub fn collect_static(root: &Path, build: &BuildId) -> (Vec<Record>, Vec<CollectorError>) {
    let mut state = State { records: Vec::new(), errors: Vec::new(), visited: HashSet::new(), by_canonical: HashMap::new() };
    visit(root, build, &mut state);
    state.records.sort_by(|a, b| a.id.cmp(&b.id));
    state.errors.sort();
    (state.records, state.errors)
}

fn visit(path: &Path, build: &BuildId, state: &mut State) {
    let meta = match std::fs::symlink_metadata(path) {
        Ok(m) => m,
        Err(e) => { push_error(state, path, e.to_string()); return; }
    };
    if meta.file_type().is_symlink() {
        visit_symlink(path, build, state);
        return;
    }
    if meta.is_dir() {
        visit_dir(path, build, state, None);
    } else if meta.is_file() {
        let canonical = match std::fs::canonicalize(path) {
            Ok(c) => c,
            Err(e) => { push_error(state, path, e.to_string()); return; }
        };
        if state.by_canonical.contains_key(&canonical) {
            return; // duplicate identity: dedupe silently
        }
        process_file(path, &canonical, build, state);
    }
    // Other file types (sockets, fifos, ...) are not inventory.
}

fn visit_symlink(path: &Path, build: &BuildId, state: &mut State) {
    let target = match std::fs::read_link(path) {
        Ok(t) => t,
        Err(e) => { push_error(state, path, e.to_string()); return; }
    };
    let canonical = match std::fs::canonicalize(path) {
        Ok(c) => c,
        // Loop or dangling target: do not follow; report, do not recurse.
        Err(e) => { push_error(state, path, format!("symlink to {}: {e}", target.display())); return; }
    };
    if state.visited.contains(&canonical) {
        // Already recorded: keep the alias as an edge, no duplicate.
        if let Some(&idx) = state.by_canonical.get(&canonical) {
            state.records[idx].edges.push(Edge {
                kind: "symlink-to".into(),
                target: path.display().to_string(),
                evidence: EvidenceKind::Observed,
            });
        }
        return;
    }
    // Unseen target: process it once through the alias. The real path
    // dedupes against `visited` when reached later.
    let meta = match std::fs::metadata(path) {
        Ok(m) => m,
        Err(e) => { push_error(state, path, e.to_string()); return; }
    };
    if meta.is_dir() {
        visit_dir(path, build, state, Some(canonical));
    } else if meta.is_file() {
        process_file(path, &canonical, build, state);
    }
}

fn visit_dir(path: &Path, build: &BuildId, state: &mut State, canonical_hint: Option<PathBuf>) {
    let canonical = match canonical_hint.or_else(|| std::fs::canonicalize(path).ok()) {
        Some(c) => c,
        None => { push_error(state, path, "cannot canonicalize directory".into()); return; }
    };
    if !state.visited.insert(canonical.clone()) {
        return; // cycle / repeat: already walked
    }
    if let Some(kind) = bundle_kind(path.file_name().and_then(|n| n.to_str()).unwrap_or("")) {
        let created = process_bundle(path, kind, build, state, &canonical);
        if !created {
            // e.g. a non-.xpc bundle without readable Info.plist: still
            // walk its contents, but record nothing for the bundle itself.
        }
    }
    let rd = match std::fs::read_dir(path) {
        Ok(rd) => rd,
        Err(e) => { push_error(state, path, e.to_string()); return; }
    };
    let mut entries: Vec<PathBuf> = Vec::new();
    for entry in rd {
        match entry {
            Ok(e) => entries.push(e.path()),
            Err(e) => push_error(state, path, e.to_string()),
        }
    }
    entries.sort();
    for entry in entries {
        visit(&entry, build, state);
    }
}

/// Returns true when a bundle record was created.
fn process_bundle(path: &Path, kind: Kind, build: &BuildId, state: &mut State, canonical: &Path) -> bool {
    let info = path.join("Contents").join("Info.plist");
    let xml = match std::fs::read_to_string(&info) {
        Ok(x) => Some(x),
        Err(e) => {
            if kind != Kind::XpcService {
                push_error(state, &info, e.to_string());
                return false;
            }
            None // .xpc without Info.plist still yields a record below
        }
    };
    let identifier = xml.as_deref().and_then(|x| plist_get(x, "CFBundleIdentifier"));
    let executable = xml.as_deref().and_then(|x| plist_get(x, "CFBundleExecutable"));
    let id = match &identifier {
        Some(id) if !id.is_empty() => id.clone(),
        _ => format!("{}:{}", kind.as_str(), path.display()),
    };
    let mut record = base_record(id, kind, build, path.display().to_string());
    record.evidence.push(Evidence {
        kind: EvidenceKind::Observed,
        source: "static:plist".into(),
        detail: if xml.is_some() { "Contents/Info.plist".into() } else { "directory listing".into() },
    });
    if let Some(exe) = executable {
        record.edges.push(Edge { kind: "executable".into(), target: exe, evidence: EvidenceKind::Observed });
    }
    if kind == Kind::XpcService {
        // MachServices from Info.plist and from Contents/Library/Services/*.plist.
        if let Some(x) = &xml {
            for svc in plist_all(x, "MachServices") {
                record.edges.push(Edge { kind: "mach-service".into(), target: svc, evidence: EvidenceKind::Observed });
            }
        }
        let services = path.join("Contents").join("Library").join("Services");
        if let Ok(rd) = std::fs::read_dir(&services) {
            let mut plists: Vec<PathBuf> = rd.filter_map(|e| e.ok()).map(|e| e.path())
                .filter(|p| p.extension().and_then(|x| x.to_str()) == Some("plist"))
                .collect();
            plists.sort();
            for plist in plists {
                match std::fs::read_to_string(&plist) {
                    Ok(x) => {
                        for svc in plist_all(&x, "MachServices") {
                            record.edges.push(Edge { kind: "mach-service".into(), target: svc, evidence: EvidenceKind::Observed });
                        }
                    }
                    Err(e) => push_error(state, &plist, e.to_string()),
                }
            }
        }
    }
    record.edges.sort();
    state.by_canonical.insert(canonical.to_path_buf(), state.records.len());
    state.records.push(record);
    true
}

fn process_file(path: &Path, canonical: &Path, build: &BuildId, state: &mut State) {
    let name = path.file_name().and_then(|n| n.to_str()).unwrap_or("");
    if name.starts_with("dyld_shared_cache_") {
        let mut record = base_record(format!("dyld-shared-cache:{name}"), Kind::Bundle, build, path.display().to_string());
        record.purpose = Some("dyld shared cache".into());
        record.capabilities = vec!["dyld-shared-cache".into()];
        record.evidence.push(Evidence {
            kind: EvidenceKind::Observed,
            source: "static:dyld".into(),
            detail: "dyld shared cache file".into(),
        });
        state.by_canonical.insert(canonical.to_path_buf(), state.records.len());
        state.records.push(record);
        return;
    }
    let mut head = [0u8; 4];
    let file = match std::fs::File::open(path) {
        Ok(f) => f,
        Err(e) => { push_error(state, path, e.to_string()); return; }
    };
    use std::io::Read;
    let mut file = file;
    match file.read_exact(&mut head) {
        Ok(()) => {}
        Err(_) => return, // short / non-regular file: not a Mach-O
    }
    let Some(arch) = macho_arch(&head) else { return };
    let mut record = base_record(format!("executable:{}", path.display()), Kind::Executable, build, path.display().to_string());
    record.capabilities = vec![format!("arch:{arch}")];
    record.evidence.push(Evidence {
        kind: EvidenceKind::Observed,
        source: "static:magic".into(),
        detail: format!("Mach-O magic, arch {arch}"),
    });
    state.by_canonical.insert(canonical.to_path_buf(), state.records.len());
    state.records.push(record);
}
