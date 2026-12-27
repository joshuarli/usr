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
        necessity: Necessity::Unknown,
        control: Control::Unknown,
        qualification: Qualification::Unverified,
    }
}

fn push_error(state: &mut State, path: &Path, error: String) {
    state.errors.push(CollectorError { path: path.display().to_string(), error });
}

/// CPU type (Mach-O header bytes 4..8, endianness from magic) -> arch label.
/// The magic alone is NOT sufficient: arm64 and x86_64 share the same
/// 64-bit magic and differ only in `cputype`. Read cputype from the header;
/// for fat binaries (0xcafebabe / 0xcafebabf), read the fat_arch table and
/// report the set of architectures present.
const CPU_TYPE_X86: u32 = 7;
const CPU_TYPE_X86_64: u32 = 0x01000007;
const CPU_TYPE_ARM: u32 = 12;
const CPU_TYPE_ARM64: u32 = 0x0100000c;

fn cpu_type_label(cpu: u32) -> Option<&'static str> {
    match cpu {
        CPU_TYPE_X86 => Some("x86"),
        CPU_TYPE_X86_64 => Some("x86_64"),
        CPU_TYPE_ARM => Some("arm"),
        CPU_TYPE_ARM64 => Some("arm64"),
        _ => None,
    }
}

fn macho_arches(b: &[u8]) -> Option<Vec<&'static str>> {
    match b.get(0..4)? {
        [0xFE, 0xED, 0xFA, 0xCE, ..] | [0xCE, 0xFA, 0xED, 0xFE, ..] => {
            // Thin 32-bit: bytes 4..8 little-endian for CE FA ED FE, big-endian for FE ED FA CE.
            let cpu = if b[0] == 0xFE {
                u32::from_be_bytes(b[4..8].try_into().ok()?)
            } else {
                u32::from_le_bytes(b[4..8].try_into().ok()?)
            };
            cpu_type_label(cpu).map(|a| vec![a])
        }
        [0xFE, 0xED, 0xFA, 0xCF, ..] | [0xCF, 0xFA, 0xED, 0xFE, ..] => {
            let cpu = if b[0] == 0xFE {
                u32::from_be_bytes(b[4..8].try_into().ok()?)
            } else {
                u32::from_le_bytes(b[4..8].try_into().ok()?)
            };
            cpu_type_label(cpu).map(|a| vec![a])
        }
        [0xCA, 0xFE, 0xBA, 0xBE, ..] | [0xBE, 0xBA, 0xFE, 0xCA, ..] => {
            // Fat: nfat_arch at 4..8 (BE), then fat_arch entries of 20 bytes.
            let n = u32::from_be_bytes(b[4..8].try_into().ok()?) as usize;
            let mut arches = Vec::new();
            let mut off = 8usize;
            for _ in 0..n {
                if off + 4 > b.len() { return None; }
                let cpu = u32::from_be_bytes(b[off..off + 4].try_into().ok()?);
                if let Some(label) = cpu_type_label(cpu) {
                    if !arches.contains(&label) { arches.push(label); }
                }
                off += 20;
            }
            if arches.is_empty() { None } else { Some(arches) }
        }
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
            state.records[idx].edges.push(Edge::new(EdgeKind::SymlinkTo, path.display().to_string(), EvidenceKind::Observed));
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

/// Locate a bundle's Info.plist across the layouts Apple ships:
/// `Contents/Info.plist` (apps, extensions, XPC), and for frameworks
/// `Versions/<n>/Resources/Info.plist` (versioned) or
/// `Versions/Current/Resources/Info.plist`. Returns (path, bytes).
fn find_info_plist(path: &Path) -> Option<(PathBuf, Vec<u8>)> {
    let direct = path.join("Contents").join("Info.plist");
    if let Ok(bytes) = std::fs::read(&direct) { return Some((direct, bytes)); }
    let versions = path.join("Versions");
    if let Ok(rd) = std::fs::read_dir(&versions) {
        let mut candidates: Vec<PathBuf> = rd.filter_map(|e| e.ok()).map(|e| e.path())
            .filter(|p| p.is_dir())
            .map(|p| p.join("Resources").join("Info.plist"))
            .collect();
        candidates.sort();
        for c in candidates {
            if let Ok(bytes) = std::fs::read(&c) { return Some((c, bytes)); }
        }
    }
    None
}

/// Returns true when a bundle record was created.
fn process_bundle(path: &Path, kind: Kind, build: &BuildId, state: &mut State, canonical: &Path) -> bool {
    // XML or binary Info.plist; both layouts are read.
    let info = find_info_plist(path);
    let mut xml: Option<String> = None;
    let mut bplist: Option<crate::collectors::bplist::BPlist> = None;
    let info_source = info.as_ref().map(|(p, bytes)| {
        if bytes.starts_with(b"bplist00") {
            bplist = crate::collectors::bplist::parse(bytes).ok();
            format!("binary:{}", p.display())
        } else {
            xml = Some(String::from_utf8_lossy(bytes).into_owned());
            format!("xml:{}", p.display())
        }
    });
    if info.is_none() && kind != Kind::XpcService {
        push_error(state, &path.join("Contents").join("Info.plist"), "no Info.plist found".into());
        return false;
    }
    let identifier = xml.as_deref().and_then(|x| plist_get(x, "CFBundleIdentifier"))
        .or_else(|| bplist.as_ref().and_then(|p| p.strings.get("CFBundleIdentifier").cloned()));
    let executable = xml.as_deref().and_then(|x| plist_get(x, "CFBundleExecutable"))
        .or_else(|| bplist.as_ref().and_then(|p| p.strings.get("CFBundleExecutable").cloned()));
    let id = match &identifier {
        Some(id) if !id.is_empty() => id.clone(),
        _ => format!("{}:{}", kind.as_str(), path.display()),
    };
    let mut record = base_record(id, kind, build, path.display().to_string());
    record.evidence.push(Evidence {
        kind: EvidenceKind::Observed,
        source: "static:plist".into(),
        detail: info_source.unwrap_or_else(|| "directory listing".into()),
    });
    if let Some(exe) = executable {
        record.edges.push(Edge::new(EdgeKind::Executable, exe, EvidenceKind::Observed));
    }
    if kind == Kind::XpcService {
        // MachServices from Info.plist and from Contents/Library/Services/*.plist.
        if let Some(x) = &xml {
            for svc in plist_all(x, "MachServices") {
                record.edges.push(Edge::new(EdgeKind::MachService, svc, EvidenceKind::Observed));
            }
        }
        if let Some(bp) = &bplist {
            if let Some(keys) = bp.dict_keys.get("MachServices") {
                for svc in keys {
                    record.edges.push(Edge::new(EdgeKind::MachService, svc.clone(), EvidenceKind::Observed));
                }
            }
        }
        let services = path.join("Contents").join("Library").join("Services");
        if let Ok(rd) = std::fs::read_dir(&services) {
            let mut plists: Vec<PathBuf> = rd.filter_map(|e| e.ok()).map(|e| e.path())
                .filter(|p| p.extension().and_then(|x| x.to_str()) == Some("plist"))
                .collect();
            plists.sort();
            for plist in plists {
                match std::fs::read(&plist) {
                    Ok(bytes) if bytes.starts_with(b"bplist00") => {
                        if let Ok(bp) = crate::collectors::bplist::parse(&bytes) {
                            if let Some(keys) = bp.dict_keys.get("MachServices") {
                                for svc in keys {
                                    record.edges.push(Edge::new(EdgeKind::MachService, svc.clone(), EvidenceKind::Observed));
                                }
                            }
                        } else {
                            push_error(state, &plist, "bplist parse failed".into());
                        }
                    }
                    Ok(bytes) => {
                        if let Ok(x) = String::from_utf8(bytes) {
                            for svc in plist_all(&x, "MachServices") {
                                record.edges.push(Edge::new(EdgeKind::MachService, svc, EvidenceKind::Observed));
                            }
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
    let mut head = [0u8; 4096];
    let file = match std::fs::File::open(path) {
        Ok(f) => f,
        Err(e) => { push_error(state, path, e.to_string()); return; }
    };
    use std::io::Read;
    let mut file = file;
    let n = match file.read(&mut head) {
        Ok(n) => n,
        Err(_) => return, // non-regular file: not a Mach-O
    };
    if n < 8 { return; }
    let Some(arches) = macho_arches(&head[..n]) else { return };
    let mut record = base_record(format!("executable:{}", path.display()), Kind::Executable, build, path.display().to_string());
    record.capabilities = arches.iter().map(|a| format!("arch:{a}")).collect();
    record.evidence.push(Evidence {
        kind: EvidenceKind::Observed,
        source: "static:header".into(),
        detail: format!("Mach-O cputype: {}", arches.join(", ")),
    });
    state.by_canonical.insert(canonical.to_path_buf(), state.records.len());
    state.records.push(record);
}
