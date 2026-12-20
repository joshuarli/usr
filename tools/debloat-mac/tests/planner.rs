use debloat_mac::model::*;
use debloat_mac::planner::{plan_capabilities, Profile};

fn rec(id: &str, disp: Disposition, qualified: bool, caps: Vec<&str>, edges: Vec<&str>, mech: bool) -> Record {
    Record {
        id: id.into(), kind: Kind::LaunchdAgent, build: BuildId::new("27.2.1", "26B131"),
        location: format!("user:{id}"), owning_bundle: None, purpose: None,
        capabilities: caps.into_iter().map(str::to_string).collect(),
        edges: edges.into_iter().map(|t| Edge::new(debloat_mac::model::EdgeKind::DependsOn, t, EvidenceKind::Observed)).collect(),
        evidence: vec![Evidence { kind: EvidenceKind::Observed, source: "test".into(), detail: String::new() }],
        security: "unknown".into(), disposition: disp,
        mechanism: if mech { Some("launchctl-disable".into()) } else { None },
        qualified,
        necessity: Necessity::Unknown, control: Control::Unknown, qualification: Qualification::Unverified,
    }
}

fn atlas(records: Vec<Record>) -> Atlas {
    Atlas { build: BuildId::new("27.2.1", "26B131"), records, errors: vec![] }
}

#[test]
fn required_capability_and_closure_are_retained() {
    let a = atlas(vec![
        rec("com.desktop", Disposition::Suppressible, true, vec!["desktop"], vec!["com.helper"], true),
        rec("com.helper", Disposition::Suppressible, true, vec![], vec![], true),
        rec("com.telemetry", Disposition::Suppressible, true, vec!["telemetry"], vec![], true),
    ]);
    let p = plan_capabilities(&a, Profile::MinimalDesktop, &[], false);
    assert!(p.mandatory_retained.contains(&"com.desktop".to_string()));
    assert!(p.mandatory_retained.contains(&"com.helper".to_string())); // closure
    assert_eq!(p.actions.iter().map(|x| x.id.as_str()).collect::<Vec<_>>(), ["com.telemetry"]);
}

#[test]
fn forbidden_capability_and_unknown_fail_closed() {
    let a = atlas(vec![
        rec("com.updater", Disposition::Suppressible, true, vec!["kernel"], vec![], true),
        rec("com.mystery", Disposition::Unknown, false, vec![], vec![], false),
        rec("com.unqualified", Disposition::Suppressible, false, vec![], vec![], true),
    ]);
    let p = plan_capabilities(&a, Profile::Desktop, &[], false);
    assert!(p.actions.is_empty());
    assert!(p.blocked.iter().any(|b| b.contains("com.updater") && b.contains("forbidden")));
    assert!(p.blocked.iter().any(|b| b.contains("com.mystery") && b.contains("fail closed")));
    assert!(p.blocked.iter().any(|b| b.contains("com.unqualified") && b.contains("not qualified")));
}

#[test]
fn experimental_requires_opt_in() {
    let a = atlas(vec![rec("com.exp", Disposition::Experimental, true, vec!["exp"], vec![], true)]);
    let off = plan_capabilities(&a, Profile::MinimalDesktop, &[], false);
    assert!(off.actions.is_empty());
    assert!(off.blocked.iter().any(|b| b.contains("experimental")));
    let on = plan_capabilities(&a, Profile::MinimalDesktop, &[], true);
    assert_eq!(on.actions.len(), 1);
}

#[test]
fn custom_profile_uses_only_explicit_required() {
    let a = atlas(vec![
        rec("com.desktop", Disposition::Suppressible, true, vec!["desktop"], vec![], true),
        rec("com.telemetry", Disposition::Suppressible, true, vec![], vec![], true),
    ]);
    // Custom with no required: desktop is suppressible (not mandatory).
    let p = plan_capabilities(&a, Profile::Custom, &[], false);
    assert_eq!(p.actions.len(), 2);
    // Custom requiring desktop: retained.
    let p2 = plan_capabilities(&a, Profile::Custom, &["desktop"], false);
    assert!(p2.mandatory_retained.contains(&"com.desktop".to_string()));
    assert_eq!(p2.actions.len(), 1);
}

#[test]
fn plan_is_deterministic() {
    let a = atlas(vec![
        rec("com.z", Disposition::Suppressible, true, vec![], vec![], true),
        rec("com.a", Disposition::Suppressible, true, vec![], vec![], true),
    ]);
    let p1 = plan_capabilities(&a, Profile::Desktop, &[], false);
    let p2 = plan_capabilities(&a, Profile::Desktop, &[], false);
    assert_eq!(p1, p2);
    assert_eq!(p1.actions.iter().map(|x| x.id.as_str()).collect::<Vec<_>>(), ["com.a", "com.z"]);
}
