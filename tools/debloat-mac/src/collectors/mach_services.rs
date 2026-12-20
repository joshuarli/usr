//! Mach service registration surface: every `MachServices` key found in
//! launchd plists, normalized to one record per service name. This is the
//! denominator for "what can be activated by name", distinct from the
//! plist files themselves. Read-only; works on XML and bplist plists
//! via the existing launchd helpers.

use crate::collectors::launchd::{domain_kind, plist_all};
use crate::model::{BuildId, CollectorError, Disposition, Evidence, EvidenceKind, Kind, Record, Necessity, Control, Qualification};
use std::collections::BTreeMap;
use std::path::Path;

pub fn collect_mach_services(root: &Path, domain: &str, build: &BuildId) -> (Vec<Record>, Vec<CollectorError>) {
    let mut by_service: BTreeMap<String, Vec<String>> = BTreeMap::new();
    let mut errors = Vec::new();
    let mut entries: Vec<_> = match std::fs::read_dir(root) {
        Ok(rd) => rd.filter_map(|e| e.ok()).map(|e| e.path()).collect(),
        Err(e) => return (vec![], vec![CollectorError { path: root.display().to_string(), error: e.to_string() }]),
    };
    entries.sort();
    for path in entries {
        if path.extension().and_then(|e| e.to_str()) != Some("plist") { continue; }
        let bytes = match std::fs::read(&path) {
            Ok(b) => b,
            Err(e) => { errors.push(CollectorError { path: path.display().to_string(), error: e.to_string() }); continue; }
        };
        let label = path.file_stem().and_then(|s| s.to_str()).unwrap_or("").to_string();
        if bytes.starts_with(b"bplist00") {
            match crate::collectors::bplist::parse(&bytes) {
                Ok(pl) => {
                    if let Some(keys) = pl.dict_keys.get("MachServices") {
                        for svc in keys {
                            by_service.entry(svc.clone()).or_default().push(label.clone());
                        }
                    }
                }
                Err(e) => errors.push(CollectorError { path: path.display().to_string(), error: e }),
            }
        } else if let Ok(xml) = String::from_utf8(bytes) {
            for svc in plist_all(&xml, "MachServices") {
                by_service.entry(svc).or_default().push(label.clone());
            }
        } else {
            errors.push(CollectorError { path: path.display().to_string(), error: "not UTF-8 or bplist".into() });
        }
    }
    let mut records: Vec<Record> = by_service.into_iter().map(|(svc, owners)| {
        let mut owners = owners;
        owners.sort();
        owners.dedup();
        Record {
            id: format!("mach-service:{svc}"),
            kind: Kind::XpcService,
            build: build.clone(),
            location: format!("{domain}:mach-service"),
            owning_bundle: owners.first().cloned(),
            purpose: None,
            capabilities: vec!["mach-service".into()],
            edges: owners.into_iter().map(|o| crate::model::Edge::new(crate::model::EdgeKind::Registers, o, EvidenceKind::Observed)).collect(),
            evidence: vec![Evidence {
                kind: EvidenceKind::Observed, source: "launchd:MachServices".into(),
                detail: format!("{domain} plists"), 
            }],
            security: "unknown".into(),
            disposition: Disposition::Unknown,
            mechanism: None,
            qualified: false,
        necessity: Necessity::Unknown,
        control: Control::Unknown,
        qualification: Qualification::Unverified,
        }
    }).collect();
    records.sort_by(|a, b| a.id.cmp(&b.id));
    let _ = domain_kind;
    (records, errors)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn collects_mach_services_from_xml() {
        let dir = std::env::temp_dir().join(format!("debloat-mac-mach-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("com.example.agent.plist"), r#"<plist><dict>
            <key>Label</key><string>com.example.agent</string>
            <key>MachServices</key><dict><key>com.example.xpc</key><true/></dict>
        </dict></plist>"#).unwrap();
        let (records, errors) = collect_mach_services(&dir, "user", &BuildId::new("27.2.1", "26B131"));
        assert!(errors.is_empty());
        assert_eq!(records.len(), 1);
        assert_eq!(records[0].id, "mach-service:com.example.xpc");
        assert_eq!(records[0].edges.len(), 1);
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn missing_dir_is_error_not_panic() {
        let (r, e) = collect_mach_services(Path::new("/nonexistent"), "user", &BuildId::new("1", "2"));
        assert!(r.is_empty() && !e.is_empty());
    }
}
