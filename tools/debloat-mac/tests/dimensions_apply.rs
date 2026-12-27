use debloat_mac::catalog::{apply, CatalogEntry};
use debloat_mac::model::*;

fn entry(id: &str, disp: Disposition, necessity: Necessity, control: Control) -> CatalogEntry {
    CatalogEntry {
        id: id.into(), disposition: disp, mechanism: None, builds: vec![], qualified: false,
        provenance: "test".into(),
        evidence: Evidence { kind: EvidenceKind::Documented, source: "test".into(), detail: "x".into() },
        capabilities: vec!["telemetry".into()], purpose: Some("does telemetry".into()),
        necessity, control, qualification: Qualification::Unverified,
    }
}

fn record(id: &str) -> Record {
    Record {
        id: id.into(), kind: Kind::LaunchdAgent, build: BuildId::new("27.2.1", "26B131"),
        location: format!("user:{id}"), owning_bundle: None, purpose: None,
        capabilities: vec![], edges: vec![],
        evidence: vec![Evidence { kind: EvidenceKind::Observed, source: "launchd".into(), detail: "plist".into() }],
        security: "unknown".into(), disposition: Disposition::Unknown, mechanism: None, qualified: false,
        necessity: Necessity::Unknown, control: Control::Unknown, qualification: Qualification::Unverified,
    }
}

#[test]
fn research_enriches_dimensions_without_changing_disposition() {
    // An understood optional component with a supported control must NOT
    // become suppressible just because research understood it.
    let mut records = vec![record("com.apple.x")];
    let warnings = apply(&[entry("com.apple.x", Disposition::Unknown, Necessity::Optional, Control::Supported)], &mut records);
    assert!(warnings.is_empty());
    assert_eq!(records[0].disposition, Disposition::Unknown);
    assert_eq!(records[0].purpose.as_deref(), Some("does telemetry"));
    assert_eq!(records[0].necessity, Necessity::Optional);
    assert_eq!(records[0].control, Control::Supported);
    assert!(!records[0].qualified);
}

#[test]
fn protected_entry_transfers_disposition() {
    let mut records = vec![record("com.apple.y")];
    apply(&[entry("com.apple.y", Disposition::Protected, Necessity::Essential, Control::Protected)], &mut records);
    assert_eq!(records[0].disposition, Disposition::Protected);
    assert_eq!(records[0].necessity, Necessity::Essential);
}
