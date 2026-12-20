use std::collections::BTreeSet;
use debloat_mac::graph::{capability_graph, coverage_strict, dependency_closure, reconcile};
use debloat_mac::model::*;

fn rec(id: &str, disp: Disposition, edges: Vec<Edge>, ev_kind: EvidenceKind) -> Record {
    Record {
        id: id.into(), kind: Kind::LaunchdAgent, build: BuildId::new("27.2.1", "26B131"),
        location: format!("user:{id}"), owning_bundle: None, purpose: None,
        capabilities: vec![], edges,
        evidence: vec![Evidence { kind: ev_kind, source: "test".into(), detail: String::new() }],
        security: "unknown".into(), disposition: disp, mechanism: None, qualified: false, necessity: Necessity::Unknown, control: Control::Unknown, qualification: Qualification::Unverified,
    }
}

fn ev(target: &str) -> Edge {
    Edge::new(debloat_mac::model::EdgeKind::MachService, target, EvidenceKind::Observed)
}

#[test]
fn reconcile_counts_and_gaps() {
    let atlas = Atlas {
        build: BuildId::new("27.2.1", "26B131"),
        records: vec![
            rec("com.a", Disposition::Protected, vec![ev("com.b")], EvidenceKind::Documented),
            rec("com.b", Disposition::Unknown, vec![], EvidenceKind::Observed),
        ],
        errors: vec![CollectorError { path: "x.plist".into(), error: "boom".into() }],
    };
    let c = reconcile(&atlas);
    assert_eq!(c.total, 2);
    assert_eq!(c.classified, 1);
    assert_eq!(c.unknown, 1);
    assert_eq!(c.protected, 1);
    assert_eq!(c.gaps.len(), 2); // com.b unknown + collector error
    assert!(coverage_strict(&atlas).is_err());
}

#[test]
fn graph_and_closure_cycle_safe() {
    let atlas = Atlas {
        build: BuildId::new("27.2.1", "26B131"),
        records: vec![
            rec("com.a", Disposition::Retain, vec![ev("com.b")], EvidenceKind::Observed),
            rec("com.b", Disposition::Retain, vec![ev("com.c"), ev("com.a")], EvidenceKind::Observed),
            rec("com.c", Disposition::Retain, vec![], EvidenceKind::Observed),
        ],
        errors: vec![],
    };
    let g = capability_graph(&atlas);
    assert_eq!(g["com.b"], ["com.a".to_string(), "com.c".to_string()].into_iter().collect::<BTreeSet<_>>());
    let closure = dependency_closure(&atlas, "com.a");
    assert!(closure.contains("com.b") && closure.contains("com.c"));
    // Cycle a->b->a terminates (seen-set); a is reachable from itself via the
    // cycle, which is the honest answer for a cyclic graph.
    assert!(closure.contains("com.a"));
}

#[test]
fn strict_passes_when_all_classified() {
    let atlas = Atlas {
        build: BuildId::new("27.2.1", "26B131"),
        records: vec![rec("com.a", Disposition::Protected, vec![], EvidenceKind::Documented)],
        errors: vec![],
    };
    assert!(coverage_strict(&atlas).is_ok());
}
