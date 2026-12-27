use debloat_mac::model::*;
use debloat_mac::surfaces::{coverage_report, Surface};

fn atlas_with_launchd(n: usize) -> Atlas {
    let records: Vec<Record> = (0..n).map(|i| Record {
        id: format!("com.x.{i}"), kind: Kind::LaunchdAgent, build: BuildId::new("27.2.1", "26B131"),
        location: format!("user:com.x.{i}"), owning_bundle: None, purpose: None,
        capabilities: vec![], edges: vec![], evidence: vec![], security: "unknown".into(),
        disposition: Disposition::Unknown, mechanism: None, qualified: false, necessity: Necessity::Unknown, control: Control::Unknown, qualification: Qualification::Unverified,
    }).collect();
    Atlas { build: BuildId::new("27.2.1", "26B131"), records, errors: vec![] }
}

#[test]
fn launchd_coverage_is_not_userspace_coverage() {
    let reports = coverage_report(&atlas_with_launchd(912));
    let launchd = reports.iter().find(|r| r.surface == Surface::LaunchdPlists).unwrap();
    assert!(launchd.measured);
    assert_eq!(launchd.records, 912);
    // Every other surface must be explicitly Unmeasured, not silently zero.
    let unmeasured: Vec<&str> = reports.iter().filter(|r| !r.measured).map(|r| r.surface.as_str()).collect();
    assert!(unmeasured.contains(&"dyld-cache"), "dyld-cache should be unmeasured in launchd-only atlas");
    assert!(unmeasured.contains(&"mach-o-executables") || unmeasured.contains(&"macho-executables"));
}

#[test]
fn dyld_records_count_toward_dyld_surface() {
    let mut a = atlas_with_launchd(1);
    a.records.push(Record {
        id: "dyld-cache:/usr/lib/libSystem.dylib".into(), kind: Kind::Framework,
        build: BuildId::new("27.2.1", "26B131"), location: "/cache".into(),
        owning_bundle: None, purpose: None, capabilities: vec!["dyld-shared-cache".into()],
        edges: vec![], evidence: vec![], security: "unknown".into(),
        disposition: Disposition::Unknown, mechanism: None, qualified: false, necessity: Necessity::Unknown, control: Control::Unknown, qualification: Qualification::Unverified,
    });
    let reports = coverage_report(&a);
    let dyld = reports.iter().find(|r| r.surface == Surface::DyldCache).unwrap();
    assert!(dyld.measured);
    assert_eq!(dyld.records, 1);
}

#[test]
fn all_surfaces_reported() {
    let reports = coverage_report(&atlas_with_launchd(0));
    assert_eq!(reports.len(), Surface::all().len());
    assert_eq!(Surface::all().len(), 13);
}
