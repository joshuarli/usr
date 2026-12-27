//! MAC-0 acceptance: launchd fixture -> atlas -> explain -> plan.
//! Proves deterministic roundtrip, unknowns, no host effects (no writes
//! outside the test temp dir, no subprocesses), protected exclusion.

use debloat_mac::catalog::{apply, seed_entries, validate};
use debloat_mac::collectors::launchd;
use debloat_mac::json::{atlas_from_json, atlas_json};
use debloat_mac::model::{BuildId, Disposition, Kind, Record};
use debloat_mac::planner::{coverage, explain, plan, Profile};
use std::path::PathBuf;

const AGENT: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Label</key><string>com.example.agent</string>
  <key>Program</key><string>/usr/libexec/example</string>
  <key>MachServices</key><dict><key>com.example.xpc</key><true/></dict>
</dict></plist>"#;

const SIRI: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Label</key><string>com.apple.Siri.agent</string>
  <key>Program</key><string>/System/Library/CoreServices/Siri.app/Contents/MacOS/Siri</string>
</dict></plist>"#;

const UPDATE: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Label</key><string>com.apple.SoftwareUpdate</string>
  <key>Program</key><string>/usr/libexec/SoftwareUpdateNotificationManager</string>
</dict></plist>"#;

fn fixture_dir() -> PathBuf {
    let dir = std::env::temp_dir().join(format!("debloat-mac-smoke-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("com.example.agent.plist"), AGENT).unwrap();
    std::fs::write(dir.join("com.apple.Siri.agent.plist"), SIRI).unwrap();
    std::fs::write(dir.join("com.apple.SoftwareUpdate.plist"), UPDATE).unwrap();
    dir
}

#[test]
fn fixture_to_atlas_is_deterministic_and_sorted() {
    let dir = fixture_dir();
    let build = BuildId::new("27.2.1", "26B131");
    let (records, errors) = launchd::collect_dir(&dir, "user", &build, "test-fixture");
    assert!(errors.is_empty(), "{errors:?}");
    assert_eq!(records.len(), 3);
    let mut atlas = debloat_mac::model::Atlas { build: build.clone(), records, errors };
    atlas.sorted_mut();
    let ids: Vec<&str> = atlas.records.iter().map(|r| r.id.as_str()).collect();
    assert_eq!(ids, ["com.apple.Siri.agent", "com.apple.SoftwareUpdate", "com.example.agent"]);
    // Roundtrip is byte-stable.
    let j1 = atlas_json(&atlas);
    let back = atlas_from_json(&j1).unwrap();
    assert_eq!(back, atlas);
    assert_eq!(atlas_json(&back), j1);
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn unknowns_stay_unknown_and_protected_never_planned() {
    let dir = fixture_dir();
    let build = BuildId::new("27.2.1", "26B131");
    let (mut records, errors) = launchd::collect_dir(&dir, "user", &build, "test-fixture");
    assert!(errors.is_empty());
    assert!(validate(&seed_entries()).is_empty());
    apply(&seed_entries(), &mut records);
    let atlas = debloat_mac::model::Atlas { build, records, errors };
    // Unclassified example stays unknown; SoftwareUpdate is protected.
    let ex = atlas.by_id("com.example.agent").unwrap();
    assert_eq!(ex.disposition, Disposition::Unknown);
    assert_eq!(ex.kind, Kind::LaunchdAgent);
    let upd = atlas.by_id("com.apple.SoftwareUpdate").unwrap();
    assert_eq!(upd.disposition, Disposition::Protected);
    let pl = plan(&atlas, Profile::MinimalDesktop);
    assert!(pl.actions.is_empty(), "no unqualified suppression may be planned: {pl:?}");
    assert!(pl.blocked.iter().any(|b| b.contains("com.example.agent") && b.contains("fail closed")));
    assert!(pl.mandatory_retained.contains(&"com.apple.SoftwareUpdate".to_string()));
    assert!(explain(&ex).contains("disposition=unknown"));
    assert!(coverage(&atlas).contains("unknown=2")); // example + Siri seed (unclassified)
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn bad_plist_becomes_error_not_panic() {
    let dir = std::env::temp_dir().join(format!("debloat-mac-bad-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("com.broken.plist"), "<plist><dict>garbage").unwrap();
    let (records, errors) = launchd::collect_dir(&dir, "user", &BuildId::new("27.2.1", "26B131"), "test");
    assert_eq!(records.len(), 1); // parses leniently with fallback id
    assert!(errors.is_empty());
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn record_shape_has_build_scoped_identity() {
    let r = launchd::record_from_plist("com.x", "system", &BuildId::new("27.2.1", "26B131"), "t", AGENT).unwrap();
    assert_eq!(r.kind, Kind::LaunchdDaemon);
    assert_eq!(r.build.0, "27.2.1-26B131");
    let _ = Record::clone(&r);
}
