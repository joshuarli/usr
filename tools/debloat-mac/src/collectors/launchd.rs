//! Launchd collectors: parse XML property-list files into atlas records.
//! Read-only. MAC-0 covers fixture trees; MAC-2 adds live `launchctl` domains.

use crate::model::*;
use std::path::{Path, PathBuf};

/// Domain -> Kind mapping. `system` = root daemons, `user` = per-user agents.
pub fn domain_kind(domain: &str) -> Kind {
    match domain {
        "system" => Kind::LaunchdDaemon,
        "user" | "user-gui" => Kind::LaunchdAgent,
        _ => Kind::Unknown,
    }
}

pub struct LaunchdInput {
    pub path: PathBuf,
    pub domain: String,
    pub build: BuildId,
    /// Source tag recorded in evidence, e.g. "fixture" or "live:system".
    pub source: String,
}

/// Parse one plist into a Record. No I/O here except the read itself; the
/// caller supplies the bytes so tests need no filesystem.
pub fn record_from_plist(label: &str, domain: &str, build: &BuildId, source: &str, xml: &str) -> Result<Record, String> {
    let label_key = plist_get(xml, "Label").unwrap_or(label.to_string());
    let mut edges = Vec::new();
    if let Some(program) = plist_get(xml, "Program") {
        edges.push(Edge::new(EdgeKind::Program, program, EvidenceKind::Observed));
    }
    if let Some(prog_args) = plist_get(xml, "ProgramArguments") {
        edges.push(Edge::new(EdgeKind::ProgramArguments, prog_args, EvidenceKind::Observed));
    }
    for m in plist_all(xml, "MachServices") {
        edges.push(Edge::new(EdgeKind::MachService, m, EvidenceKind::Observed));
    }
    for d in plist_all(xml, "Sockets") {
        edges.push(Edge::new(EdgeKind::Socket, d, EvidenceKind::Observed));
    }
    // XPC services declared via XPCEnvironment / ServiceIPC are recorded as
    // an edge to the containing bundle path when present.
    let has_xpc = xml.contains("XPCEnvironment") || xml.contains("ServiceIPC");
    Ok(Record {
        id: label_key,
        kind: domain_kind(domain),
        build: build.clone(),
        location: format!("{domain}:{label}"),
        owning_bundle: None,
        purpose: None,
        capabilities: if has_xpc { vec!["xpc-service".into()] } else { vec![] },
        edges,
        evidence: vec![Evidence {
            kind: EvidenceKind::Observed,
            source: source.to_string(),
            detail: "launchd plist".into(),
        }],
        security: "unknown".into(),
        disposition: Disposition::Unknown, // classified by MAC-3/MAC-4, never guessed
        mechanism: None,
        qualified: false,
        necessity: Necessity::Unknown,
        control: Control::Unknown,
        qualification: Qualification::Unverified,
    })
}

/// Scan a directory of `.plist` files. A bad file becomes a CollectorError,
/// not a dropped record or a panic.
pub fn collect_dir(root: &Path, domain: &str, build: &BuildId, source: &str) -> (Vec<Record>, Vec<CollectorError>) {
    let mut records = Vec::new();
    let mut errors = Vec::new();
    let mut entries: Vec<_> = match std::fs::read_dir(root) {
        Ok(rd) => rd.filter_map(|e| e.ok()).map(|e| e.path()).collect(),
        Err(e) => {
            errors.push(CollectorError { path: root.display().to_string(), error: e.to_string() });
            return (records, errors);
        }
    };
    entries.sort();
    for path in entries {
        let Some(stem) = path.file_stem().and_then(|s| s.to_str()) else { continue };
        if path.extension().and_then(|e| e.to_str()) != Some("plist") {
            continue;
        }
        match std::fs::read(&path) {
            Ok(bytes) => {
                let result = if bytes.starts_with(b"bplist00") {
                    crate::collectors::bplist::parse(&bytes)
                        .and_then(|pl| record_from_bplist(stem, domain, build, source, &pl, &path))
                } else {
                    String::from_utf8(bytes).map_err(|e| e.to_string())
                        .and_then(|xml| record_from_plist(stem, domain, build, source, &xml))
                };
                match result {
                    Ok(r) => records.push(r),
                    Err(e) => errors.push(CollectorError { path: path.display().to_string(), error: e }),
                }
            }
            Err(e) => errors.push(CollectorError { path: path.display().to_string(), error: e.to_string() }),
        }
    }
    (records, errors)
}

/// Extract the value following a `<key>NAME</key>` in an XML plist.
/// Supports `<string>`, `<true/>`, `<false/>`, and scalar arrays reduced
/// to their first string element. Multi-value arrays are handled by
/// `plist_all`.
pub fn plist_get(xml: &str, key: &str) -> Option<String> {
    let needle = format!("<key>{}</key>", escape_key(key));
    let rest = xml.split_once(&needle)?.1;
    let rest = rest.trim_start();
    if let Some(v) = rest.strip_prefix("<string>") {
        let end = v.find("</string>")?;
        return Some(unxml(&v[..end]));
    }
    if rest.starts_with("<true") { return Some("true".into()); }
    if rest.starts_with("<false") { return Some("false".into()); }
    if let Some(arr) = rest.strip_prefix("<array>") {
        let Some(inner) = arr.strip_prefix("<string>") else { return None };
        let end = inner.find("</string>")?;
        return Some(unxml(&inner[..end]));
    }
    None
}

fn escape_key(k: &str) -> String { k.replace('&', "&amp;").replace('<', "&lt;") }

fn unxml(s: &str) -> String {
    s.replace("&lt;", "<").replace("&gt;", ">").replace("&amp;", "&").replace("&quot;", "\"").replace("&apos;", "'")
}

/// All string values inside the `<dict>` / `<array>` for `key`. For a
/// `<dict>` (e.g. MachServices) returns the keys; for an `<array>` returns
/// its string elements.
pub fn plist_all(xml: &str, key: &str) -> Vec<String> {
    let needle = format!("<key>{}</key>", escape_key(key));
    let Some(rest) = xml.split_once(&needle).map(|(_, r)| r) else { return vec![] };
    let rest = rest.trim_start();
    if let Some(dict) = rest.strip_prefix("<dict>") {
        // Depth-aware scan: only direct-child keys of this dict. Nested
        // dicts/arrays (e.g. MachServices with per-service option dicts)
        // must not leak their inner keys into the result.
        let mut keys = Vec::new();
        let mut depth: i32 = 1; // inside the target dict
        let mut rest = dict;
        while let Some((head, tail)) = rest.split_once('<') {
            let _ = head;
            let close = tail.find('>').map(|i| &tail[..i]);
            let Some(tag) = close else { break };
            match tag {
                "dict" | "array" => depth += 1,
                "/dict" | "/array" => {
                    depth -= 1;
                    if depth == 0 { break; }
                }
                _ => {}
            }
            let after = &tail[tag.len() + 1..];
            if tag == "key" && depth == 1 {
                if let Some(end) = after.find("</key>") {
                    keys.push(unxml(&after[..end]));
                }
            }
            rest = after;
        }
        return keys;
    }
    if let Some(arr) = rest.strip_prefix("<array>") {
        let Some(end) = arr.find("</array>") else { return vec![] };
        let body = &arr[..end];
        return body.split("<string>").skip(1).filter_map(|p| p.split_once("</string>").map(|(v, _)| unxml(v))).collect();
    }
    vec![]
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.example.agent</string>
  <key>Program</key><string>/usr/libexec/example</string>
  <key>RunAtLoad</key><true/>
  <key>MachServices</key><dict><key>com.example.xpc</key><true/></dict>
  <key>ProgramArguments</key><array><string>/usr/libexec/example</string><string>--serve</string></array>
</dict></plist>"#;

    #[test]
    fn parses_label_program_and_machservices() {
        let r = record_from_plist("com.example.agent", "user", &BuildId::new("27.2.1", "26B131"), "test", SAMPLE).unwrap();
        assert_eq!(r.id, "com.example.agent");
        assert_eq!(r.kind, Kind::LaunchdAgent);
        assert_eq!(r.disposition, Disposition::Unknown);
        assert!(r.edges.iter().any(|e| e.kind == EdgeKind::Program && e.target == "/usr/libexec/example"));
        assert!(r.edges.iter().any(|e| e.kind == EdgeKind::MachService && e.target == "com.example.xpc"));
    }

    #[test]
    fn plist_get_string_and_array() {
        assert_eq!(plist_get(SAMPLE, "Program").as_deref(), Some("/usr/libexec/example"));
        assert_eq!(plist_get(SAMPLE, "RunAtLoad").as_deref(), Some("true"));
        assert_eq!(plist_get(SAMPLE, "ProgramArguments").as_deref(), Some("/usr/libexec/example"));
        assert_eq!(plist_get(SAMPLE, "Missing"), None);
        assert_eq!(plist_all(SAMPLE, "ProgramArguments"), vec!["/usr/libexec/example", "--serve"]);
    }
}


/// Build a record from a parsed binary plist. Only top-level string
/// values are surfaced (Label, Program); MachServices dicts become edges.
pub fn record_from_bplist(
    label: &str,
    domain: &str,
    build: &BuildId,
    source: &str,
    pl: &crate::collectors::bplist::BPlist,
    path: &std::path::Path,
) -> Result<Record, String> {
    let id = pl.strings.get("Label").cloned().unwrap_or_else(|| label.to_string());
    let mut edges = Vec::new();
    if let Some(program) = pl.strings.get("Program") {
        edges.push(Edge::new(EdgeKind::Program, program.clone(), EvidenceKind::Observed));
    }
    if let Some(keys) = pl.dict_keys.get("MachServices") {
        for k in keys {
            edges.push(Edge::new(EdgeKind::MachService, k.clone(), EvidenceKind::Observed));
        }
    }
    let _ = path;
    Ok(Record {
        id,
        kind: domain_kind(domain),
        build: build.clone(),
        location: format!("{domain}:{label}"),
        owning_bundle: None,
        purpose: None,
        capabilities: vec![],
        edges,
        evidence: vec![Evidence { kind: EvidenceKind::Observed, source: source.to_string(), detail: "launchd bplist".into() }],
        security: "unknown".into(),
        disposition: Disposition::Unknown,
        mechanism: None,
        qualified: false,
        necessity: Necessity::Unknown,
        control: Control::Unknown,
        qualification: Qualification::Unverified,
    })
}
