use debloat_mac::dimensions::{coverage_dimensions_strict, dimension_report};
use debloat_mac::model::*;
use debloat_mac::surfaces::manifest;

fn rec(id: &str, purpose: Option<&str>, edges: usize, disp: Disposition) -> Record {
    Record {
        id: id.into(), kind: Kind::LaunchdAgent, build: BuildId::new("27.2.1", "26B131"),
        location: format!("user:{id}"), owning_bundle: None, purpose: purpose.map(str::to_string),
        capabilities: vec![], edges: (0..edges).map(|i| Edge::new(EdgeKind::DependsOn, format!("dep{i}"), EvidenceKind::Observed)).collect(),
        evidence: vec![Evidence { kind: EvidenceKind::Observed, source: "test".into(), detail: "x".into() }],
        security: "unknown".into(), disposition: disp, mechanism: None, qualified: false, necessity: Necessity::Unknown, control: Control::Unknown, qualification: Qualification::Unverified,
    }
}

#[test]
fn dimensions_are_independent() {
    // Discovered but not understood: no purpose, no edges, unknown.
    let atlas = Atlas { build: BuildId::new("27.2.1", "26B131"),
        records: vec![rec("com.a", None, 0, Disposition::Unknown)], errors: vec![] };
    let r = dimension_report(&atlas, &[], &manifest());
    assert_eq!(r.discovery.total, 13);
    assert_eq!(r.understanding.gap, 1);
    assert_eq!(r.relationships.gap, 1);
    assert_eq!(r.controllability.gap, 1);
    assert_eq!(r.unclassified_ids, vec!["com.a".to_string()]);
    // Strict gate must fail: discovery incomplete (12 unmeasured surfaces).
    assert!(coverage_dimensions_strict(&atlas, &[], &manifest()).is_err());
}

#[test]
fn strict_gate_rejects_partial_corpus() {
    let atlas = Atlas { build: BuildId::new("27.2.1", "26B131"),
        records: vec![rec("com.a", Some("thing"), 1, Disposition::Protected)], errors: vec![] };
    let cat = vec![debloat_mac::catalog::CatalogEntry {
        id: "com.a".into(), disposition: Disposition::Protected, mechanism: None, builds: vec![],
        qualified: false, provenance: "test".into(), necessity: Necessity::Unknown, control: Control::Unknown, qualification: Qualification::Unverified,
        evidence: Evidence { kind: EvidenceKind::Documented, source: "test".into(), detail: "x".into() },
        capabilities: vec![], purpose: Some("thing".into()),
    }];
    // Only relationships/understanding/controllability pass; discovery still
    // fails (12 surfaces unmeasured) — the gate must not pass on a thin corpus.
    assert!(coverage_dimensions_strict(&atlas, &cat, &manifest()).is_err());
}
