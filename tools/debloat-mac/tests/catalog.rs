//! MAC-3 catalog acceptance: extended seeds, protected floor, merge,
//! validation rejections, and protected-floor apply -> planner behavior.

use debloat_mac::catalog::{
    apply, merge, protected_floor, seed_entries, seed_entries_extended, validate, CatalogEntry,
};
use debloat_mac::model::{
    Atlas, BuildId, Control, Disposition, Evidence, EvidenceKind, Kind, Necessity, Qualification, Record,
};
use debloat_mac::planner::{plan, Profile};

fn entry(
    id: &str,
    disposition: Disposition,
    mechanism: Option<&str>,
    qualified: bool,
    builds: Vec<BuildId>,
    provenance: &str,
) -> CatalogEntry {
    CatalogEntry {
        id: id.to_string(),
        disposition,
        mechanism: mechanism.map(str::to_string),
        builds,
        qualified,
        provenance: provenance.to_string(),
        evidence: Evidence {
            kind: EvidenceKind::Inferred,
            source: "test".into(),
            detail: "test entry".into(),
        },
        capabilities: vec![],
        purpose: None,
        necessity: Necessity::Unknown,
        control: Control::Unknown,
        qualification: Qualification::Unverified,
    }
}

fn seed_like(id: &str, disposition: Disposition) -> CatalogEntry {
    entry(
        id,
        disposition,
        None,
        false,
        vec![],
        "usr host/macos/lean.xsh seed (unverified)",
    )
}

fn build() -> BuildId {
    BuildId::new("27.2.1", "26B131")
}

#[test]
fn seed_entries_extended_valid_and_extended() {
    let seed = seed_entries_extended();
    assert!(
        validate(&seed).is_empty(),
        "extended seed must validate: {:?}",
        validate(&seed)
    );
    assert!(seed.len() > 7, "expected >7 seed entries, got {}", seed.len());
    assert!(
        seed.len() >= seed_entries().len() + 20,
        "expected at least 20 additional entries beyond seed_entries, got {} (seed {})",
        seed.len(),
        seed_entries().len()
    );
    // All entries are Unknown or Protected; none qualified, none
    // suppressible, no mechanisms, no purposes, no builds.
    for e in &seed {
        assert!(
            matches!(e.disposition, Disposition::Unknown | Disposition::Protected),
            "seed entry {} has non-seed disposition {:?}",
            e.id,
            e.disposition
        );
        assert!(!e.qualified, "seed entry {} must not be qualified", e.id);
        assert!(
            !e.disposition.suppressible(),
            "seed entry {} must not be suppressible",
            e.id
        );
        assert_eq!(e.mechanism, None, "seed entry {} must have no mechanism", e.id);
        assert_eq!(e.purpose, None, "seed entry {} must have no purpose", e.id);
        assert!(e.builds.is_empty(), "seed entry {} must not declare builds", e.id);
        assert_eq!(
            e.provenance,
            "usr host/macos/lean.xsh seed (unverified)",
            "seed entry {} provenance",
            e.id
        );
        assert_eq!(
            e.evidence.kind,
            EvidenceKind::Inferred,
            "seed entry {} evidence kind",
            e.id
        );
        assert_eq!(
            e.evidence.source, "lean.xsh-seed",
            "seed entry {} evidence source",
            e.id
        );
    }
    // The added entries are a superset of the original seed.
    let original_entries = seed_entries();
    let original: std::collections::HashSet<&str> =
        original_entries.iter().map(|e| e.id.as_str()).collect();
    let extended: std::collections::HashSet<&str> = seed.iter().map(|e| e.id.as_str()).collect();
    assert!(original.is_subset(&extended));
}

#[test]
fn seed_entries_extended_contains_representative_labels() {
    let extended = seed_entries_extended();
    let ids: std::collections::HashSet<&str> =
        extended.iter().map(|e| e.id.as_str()).collect();
    for expected in [
        "com.apple.analyticsd",
        "com.apple.akd",
        "com.apple.CommCenter",
        "com.apple.Siri",
        "com.apple.corespotlightd",
        "com.apple.GamePolicyAgent",
        "com.apple.DictationIM",
        "com.apple.TextInputMenuAgent",
        "com.apple.UsageTrackingAgent",
        "com.apple.ReportCrash",
        "com.apple.AMPDevicesAgent",
        "com.apple.AirPlayUIAgent",
        "com.apple.biomed",
    ] {
        assert!(ids.contains(expected), "missing expected seed label {expected}");
    }
}

#[test]
fn protected_floor_valid_and_protected() {
    let floor = protected_floor();
    assert!(
        validate(&floor).is_empty(),
        "protected floor must validate: {:?}",
        validate(&floor)
    );
    assert!(
        floor.len() >= 7,
        "expected at least 7 protected floor entries, got {}",
        floor.len()
    );
    for id in [
        "com.apple.SoftwareUpdate",
        "com.apple.CrashReporter",
        "com.apple.DiagnosticsReporter",
        "com.apple.securityd",
        "com.apple.keychain",
        "com.apple.loginwindow",
        "com.apple.WindowServer",
    ] {
        assert!(
            floor.iter().any(|e| e.id == id),
            "protected floor missing {id}"
        );
    }
    for e in &floor {
        assert_eq!(
            e.disposition,
            Disposition::Protected,
            "protected floor entry {} must be Protected",
            e.id
        );
        assert_eq!(e.mechanism, None, "protected floor entry {} mechanism", e.id);
        assert!(!e.qualified, "protected floor entry {} qualified", e.id);
        assert!(e.builds.is_empty(), "protected floor entry {} builds", e.id);
        assert_eq!(e.purpose, None, "protected floor entry {} purpose", e.id);
        assert_eq!(
            e.evidence.kind,
            EvidenceKind::Documented,
            "protected floor entry {} evidence kind",
            e.id
        );
        assert_eq!(
            e.provenance,
            "debloat-mac protected floor (SIP/authenticated-root/security invariant)",
            "protected floor entry {} provenance",
            e.id
        );
    }
    // keychain kind/location are recorded in evidence detail.
    let keychain = floor.iter().find(|e| e.id == "com.apple.keychain").unwrap();
    assert!(keychain.evidence.detail.contains("system:com.apple.keychain"));
    let securityd = floor.iter().find(|e| e.id == "com.apple.securityd").unwrap();
    assert!(securityd.evidence.detail.contains("launchd-daemon"));
}

#[test]
fn validate_rejects_suppressible_without_mechanism() {
    let entries = vec![entry(
        "com.example.suppressible",
        Disposition::Suppressible,
        None,
        false,
        vec![],
        "test",
    )];
    assert!(!validate(&entries).is_empty());
    let entries = vec![entry(
        "com.example.experimental",
        Disposition::Experimental,
        None,
        false,
        vec![],
        "test",
    )];
    assert!(!validate(&entries).is_empty());
    // With a mechanism it passes this specific check.
    let entries = vec![entry(
        "com.example.suppressible",
        Disposition::Suppressible,
        Some("launchd-disable"),
        false,
        vec![],
        "test",
    )];
    assert!(validate(&entries).is_empty());
}

#[test]
fn validate_rejects_qualified_without_builds() {
    let entries = vec![entry(
        "com.example.qualified",
        Disposition::Suppressible,
        Some("launchd-disable"),
        true,
        vec![],
        "test",
    )];
    let errs = validate(&entries);
    assert!(!errs.is_empty());
    assert!(errs.iter().any(|e| e.contains("builds")), "{errs:?}");
    // With a build it passes.
    let entries = vec![entry(
        "com.example.qualified",
        Disposition::Suppressible,
        Some("launchd-disable"),
        true,
        vec![build()],
        "test",
    )];
    assert!(validate(&entries).is_empty());
}

#[test]
fn validate_rejects_duplicate_ids() {
    let entries = vec![
        seed_like("com.apple.Siri.agent", Disposition::Unknown),
        seed_like("com.apple.Siri.agent", Disposition::Unknown),
    ];
    assert!(validate(&entries).iter().any(|e| e.contains("duplicate")));
}

#[test]
fn validate_rejects_empty_provenance() {
    let entries = vec![seed_like("com.example.x", Disposition::Unknown)];
    let mut bad = entries[0].clone();
    bad.provenance = "   ".to_string();
    assert!(validate(&[bad]).iter().any(|e| e.contains("provenance")));
}

#[test]
fn validate_rejects_empty_id() {
    let entries = vec![seed_like("", Disposition::Unknown)];
    let errs = validate(&entries);
    assert!(errs.iter().any(|e| e.contains("empty id")), "{errs:?}");
    let entries = vec![seed_like("   ", Disposition::Unknown)];
    assert!(validate(&entries).iter().any(|e| e.contains("empty id")));
}

#[test]
fn validate_rejects_protected_with_mechanism() {
    let entries = vec![entry(
        "com.apple.SoftwareUpdate",
        Disposition::Protected,
        Some("launchd-disable"),
        false,
        vec![],
        "test",
    )];
    assert!(validate(&entries).iter().any(|e| e.contains("protected")));
    // Protected without a mechanism is fine.
    let entries = vec![entry(
        "com.apple.SoftwareUpdate",
        Disposition::Protected,
        None,
        false,
        vec![],
        "test",
    )];
    assert!(validate(&entries).is_empty());
}

#[test]
fn merge_duplicate_id_is_error() {
    let first = seed_like("com.example.dup", Disposition::Unknown);
    let second = seed_like("com.example.dup", Disposition::Unknown);
    let (merged, errors) = merge(vec![vec![first], vec![second]]);
    assert_eq!(merged.len(), 1, "first occurrence kept, duplicate dropped");
    assert!(!errors.is_empty(), "duplicate id must be reported as an error");
    assert!(
        errors.iter().any(|e| e.contains("com.example.dup")),
        "{errors:?}"
    );
}

#[test]
fn merge_conflicting_disposition_is_error_and_keeps_first() {
    let first = seed_like("com.example.conflict", Disposition::Unknown);
    let second = seed_like("com.example.conflict", Disposition::Suppressible);
    // Give the second a mechanism so the error is about conflict, not mechanism.
    let mut second = second;
    second.mechanism = Some("launchd-disable".into());
    let (merged, errors) = merge(vec![vec![first.clone()], vec![second]]);
    assert_eq!(
        merged.len(),
        1,
        "conflicting copy dropped, first occurrence kept"
    );
    assert_eq!(merged[0].disposition, Disposition::Unknown);
    assert!(
        errors.iter().any(|e| *e == "conflicting disposition for com.example.conflict"),
        "{errors:?}"
    );
}

#[test]
fn merge_non_conflicting_duplicates_dedupe_to_one() {
    let first = seed_like("com.example.same", Disposition::Unknown);
    let second = seed_like("com.example.same", Disposition::Unknown);
    let (merged, errors) = merge(vec![vec![first], vec![second]]);
    assert_eq!(merged.len(), 1);
    // Still reported as a duplicate error (duplicates are errors, not warnings).
    assert!(!errors.is_empty());
    // Distinct ids across catalogs all survive, in order.
    let (merged, errors) = merge(vec![
        vec![
            seed_like("com.example.a", Disposition::Unknown),
            seed_like("com.example.b", Disposition::Unknown),
        ],
        vec![seed_like("com.example.c", Disposition::Unknown)],
    ]);
    assert!(errors.is_empty());
    assert_eq!(merged.len(), 3);
    assert_eq!(merged[0].id, "com.example.a");
    assert_eq!(merged[2].id, "com.example.c");
}

#[test]
fn apply_protected_floor_makes_record_protected_and_never_planned() {
    let mut records = vec![
        Record {
            id: "com.apple.securityd".to_string(),
            kind: Kind::LaunchdDaemon,
            build: build(),
            location: "/usr/libexec/securityd".to_string(),
            owning_bundle: None,
            purpose: None,
            capabilities: vec![],
            edges: vec![],
            evidence: vec![],
            security: "security-critical".to_string(),
            disposition: Disposition::Unknown,
            mechanism: None,
            qualified: false,
        necessity: Necessity::Unknown,
        control: Control::Unknown,
        qualification: Qualification::Unverified,
        },
        Record {
            id: "com.apple.keychain".to_string(),
            kind: Kind::LaunchdDaemon,
            build: build(),
            location: "system:com.apple.keychain".to_string(),
            owning_bundle: None,
            purpose: None,
            capabilities: vec![],
            edges: vec![],
            evidence: vec![],
            security: "security-critical".to_string(),
            disposition: Disposition::Unknown,
            mechanism: None,
            qualified: false,
        necessity: Necessity::Unknown,
        control: Control::Unknown,
        qualification: Qualification::Unverified,
        },
        Record {
            id: "com.example.agent".to_string(),
            kind: Kind::LaunchdAgent,
            build: build(),
            location: "/usr/local/bin/example".to_string(),
            owning_bundle: None,
            purpose: None,
            capabilities: vec![],
            edges: vec![],
            evidence: vec![],
            security: "normal".to_string(),
            disposition: Disposition::Unknown,
            mechanism: None,
            qualified: false,
        necessity: Necessity::Unknown,
        control: Control::Unknown,
        qualification: Qualification::Unverified,
        },
    ];
    let warnings = apply(&protected_floor(), &mut records);
    assert!(warnings.is_empty(), "{warnings:?}");
    for r in &records {
        match r.id.as_str() {
            "com.apple.securityd" | "com.apple.keychain" => {
                assert_eq!(r.disposition, Disposition::Protected, "{}", r.id);
                assert!(!r.disposition.suppressible());
                assert_eq!(r.mechanism, None);
                assert!(!r.qualified);
            }
            _ => assert_eq!(r.disposition, Disposition::Unknown),
        }
    }
    let atlas = Atlas {
        build: build(),
        records,
        errors: vec![],
    };
    let pl = plan(&atlas, Profile::MinimalDesktop);
    assert!(pl.actions.is_empty(), "no actions for protected floor: {pl:?}");
    assert!(pl.mandatory_retained.contains(&"com.apple.securityd".to_string()));
    assert!(pl.mandatory_retained.contains(&"com.apple.keychain".to_string()));
    assert!(!pl.actions.iter().any(|a| a.id == "com.apple.securityd"));
    assert!(!pl.actions.iter().any(|a| a.id == "com.apple.keychain"));
}
