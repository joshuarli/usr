//! Background-task collector: inventories the Background Task Management
//! (BTM) subsystem itself from a root. Per-app background-task
//! registrations live in an in-process store with no public dump API;
//! those are reported as an explicit inaccessible surface, never as
//! zero. The collector emits records for the BTM launchd agents/daemons
//! and the BackgroundTaskManagement framework, plus a marker record
//! documenting the inaccessible per-app store.

use crate::model::{BuildId, CollectorError, Disposition, Evidence, EvidenceKind, Kind, Record};
use std::path::Path;

pub fn collect_background_tasks(root: &Path, build: &BuildId, source: &str) -> (Vec<Record>, Vec<CollectorError>) {
    let mut records = Vec::new();
    let mut errors = Vec::new();

    let targets: Vec<(&str, Kind)> = vec![
        ("System/Library/LaunchAgents/com.apple.backgroundtaskmanagement.agent.plist", Kind::LaunchdAgent),
        ("System/Library/LaunchDaemons/com.apple.backgroundtaskmanagementd.plist", Kind::LaunchdDaemon),
    ];
    for (rel, kind) in targets {
        let path = root.join(rel);
        match std::fs::read(&path) {
            Ok(bytes) => {
                let mut record = Record {
                    id: format!("background-task-subsystem:{}", rel.split('/').last().unwrap_or(rel)),
                    kind,
                    build: build.clone(),
                    location: rel.to_string(),
                    owning_bundle: Some("BackgroundTaskManagement.framework".into()),
                    purpose: Some("Background Task Management (BTM) subsystem".into()),
                    capabilities: vec!["background-tasks".into()],
                    edges: vec![],
                    evidence: vec![Evidence {
                        kind: EvidenceKind::Observed,
                        source: source.to_string(),
                        detail: "BTM launchd plist present in declared root".into(),
                    }],
                    security: "unknown".into(),
                    disposition: Disposition::Unknown,
                    mechanism: None,
                    qualified: false,
                    necessity: crate::model::Necessity::Unknown,
                    control: crate::model::Control::Unknown,
                    qualification: crate::model::Qualification::Unverified,
                };
                if let Ok(text) = String::from_utf8(bytes.clone()) {
                    if let Some(label) = crate::collectors::launchd::plist_get(&text, "Label") {
                        record.id = format!("background-task-subsystem:{label}");
                        record.evidence.push(Evidence {
                            kind: EvidenceKind::Observed,
                            source: source.to_string(),
                            detail: format!("Label={label}"),
                        });
                    }
                }
                records.push(record);
            }
            Err(e) => errors.push(CollectorError {
                path: path.display().to_string(),
                error: format!("BTM plist unreadable: {e}"),
            }),
        }
    }

    // The framework itself.
    let fw = root.join("System/Library/PrivateFrameworks/BackgroundTaskManagement.framework");
    if fw.is_dir() {
        records.push(Record {
            id: "framework:BackgroundTaskManagement".into(),
            kind: Kind::Framework,
            build: build.clone(),
            location: "System/Library/PrivateFrameworks/BackgroundTaskManagement.framework".into(),
            owning_bundle: None,
            purpose: Some("Background Task Management framework (per-app background task registrations)".into()),
            capabilities: vec!["background-tasks".into()],
            edges: vec![],
            evidence: vec![Evidence {
                kind: EvidenceKind::Observed,
                source: source.to_string(),
                detail: "framework directory present in declared root".into(),
            }],
            security: "unknown".into(),
            disposition: Disposition::Unknown,
            mechanism: None,
            qualified: false,
            necessity: crate::model::Necessity::Unknown,
            control: crate::model::Control::Unknown,
            qualification: crate::model::Qualification::Unverified,
        });
    }

    // Per-app registrations: no public API dumps them. Emit an explicit
    // marker so the surface is accounted as inaccessible, not empty.
    records.push(Record {
        id: "background-task-registrations:inaccessible".into(),
        kind: Kind::Unknown,
        build: build.clone(),
        location: "BTM in-process store (no public dump API)".into(),
        owning_bundle: None,
        purpose: None,
        capabilities: vec!["background-tasks".into()],
        edges: vec![],
        evidence: vec![Evidence {
            kind: EvidenceKind::Inferred,
            source: source.to_string(),
            detail: "Per-app registrations are held in the BTM in-process store; no public API enumerates them. Denominator unknown, not zero.".into(),
        }],
        security: "unknown".into(),
        disposition: Disposition::Unknown,
        mechanism: None,
        qualified: false,
        necessity: crate::model::Necessity::Unknown,
        control: crate::model::Control::Unknown,
        qualification: crate::model::Qualification::Unverified,
    });

    (records, errors)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn collects_btm_subsystem_from_fixture() {
        let root = std::env::temp_dir().join(format!("debloat-mac-btm-{}-{}", std::process::id(), std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        let _ = std::fs::remove_dir_all(&root);
        let agent = root.join("System/Library/LaunchAgents");
        std::fs::create_dir_all(&agent).unwrap();
        std::fs::write(agent.join("com.apple.backgroundtaskmanagement.agent.plist"),
            b"<?xml version=\"1.0\"?><plist><dict><key>Label</key><string>com.apple.backgroundtaskmanagement.agent</string></dict></plist>").unwrap();
        let fw = root.join("System/Library/PrivateFrameworks/BackgroundTaskManagement.framework");
        std::fs::create_dir_all(&fw).unwrap();
        let (records, errors) = collect_background_tasks(&root, &BuildId::new("27.2.1", "26B131"), "test");
        assert!(errors.len() <= 1, "{errors:?}"); // daemon plist missing is an error
        assert!(records.iter().any(|r| r.id == "background-task-subsystem:com.apple.backgroundtaskmanagement.agent"));
        assert!(records.iter().any(|r| r.id == "framework:BackgroundTaskManagement"));
        assert!(records.iter().any(|r| r.id == "background-task-registrations:inaccessible"));
        let _ = std::fs::remove_dir_all(&root);
    }
}
