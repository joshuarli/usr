use debloat_mac::model::BuildId;
use debloat_mac::qualify::{judge, EvidenceLevel, QualificationRecord, Rejection};
use std::collections::BTreeMap;

const JOURNAL: &str = r#"{"actions":[{"domain":"gui/501","label":"com.apple.ap.adprivacyd","prior":"absent"}],"applied":["com.apple.ap.adprivacyd"],"committed":true}"#;

fn record(level: EvidenceLevel, build: &str) -> QualificationRecord {
    QualificationRecord {
        id: "com.apple.ap.adprivacyd".into(),
        build: BuildId(build.into()),
        level,
        journal: JOURNAL.into(),
        sip_enabled: true,
        authenticated_root: true,
        reboot_persisted: true,
        functional_retention: BTreeMap::from([("desktop".into(), true), ("networking".into(), true)]),
        restore_proven: true,
        evidence_note: "test fixture".into(),
    }
}

#[test]
fn vm_qualified_record_passes_vm_gate() {
    let r = record(EvidenceLevel::VmQualified, "27.2.1-26B131");
    assert!(judge(&r, EvidenceLevel::VmQualified, &BuildId("27.2.1-26B131".into())).is_empty());
}

#[test]
fn host_pilot_does_not_satisfy_vm_gate() {
    let r = record(EvidenceLevel::HostPilot, "27.2.1-26B131");
    let rej = judge(&r, EvidenceLevel::VmQualified, &BuildId("27.2.1-26B131".into()));
    assert!(rej.contains(&Rejection::InsufficientLevel { have: EvidenceLevel::HostPilot, need: EvidenceLevel::VmQualified }));
}

#[test]
fn build_mismatch_and_security_gates_reject() {
    let mut r = record(EvidenceLevel::VmQualified, "27.2.2-26C100");
    r.sip_enabled = false;
    let rej = judge(&r, EvidenceLevel::VmQualified, &BuildId("27.2.1-26B131".into()));
    assert!(rej.iter().any(|x| matches!(x, Rejection::BuildMismatch { .. })));
    assert!(rej.contains(&Rejection::SipDisabled));
}

#[test]
fn missing_reboot_and_restore_reject() {
    let mut r = record(EvidenceLevel::VmQualified, "27.2.1-26B131");
    r.reboot_persisted = false;
    r.restore_proven = false;
    r.functional_retention.insert("audio".into(), false);
    let rej = judge(&r, EvidenceLevel::VmQualified, &BuildId("27.2.1-26B131".into()));
    assert!(rej.contains(&Rejection::NoRebootPersistence));
    assert!(rej.contains(&Rejection::RestoreNotProven));
    assert!(rej.contains(&Rejection::FunctionalCheckFailed("audio".into())));
}

#[test]
fn uncommitted_journal_rejects() {
    let mut r = record(EvidenceLevel::VmQualified, "27.2.1-26B131");
    r.journal = r#"{"actions":[],"applied":[],"committed":false}"#.to_string();
    let rej = judge(&r, EvidenceLevel::VmQualified, &BuildId("27.2.1-26B131".into()));
    assert!(rej.contains(&Rejection::UncommittedJournal));
}
