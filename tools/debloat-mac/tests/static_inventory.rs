//! Static inventory fixture: bundles, Mach-O files, XPC services,
//! symlink loops, dyld shared cache, unreadable directories.

use debloat_mac::collectors::static_inventory::collect_static;
use debloat_mac::json::{atlas_from_json, atlas_json};
use debloat_mac::model::{Atlas, BuildId, Disposition, Kind};

const BUILD: &str = "27.2.1-26B131";

fn build() -> BuildId { BuildId("27.2.1-26B131".into()) }

static UNIQUE_COUNTER: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

const APP_PLIST: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.example.Hello</string>
  <key>CFBundleExecutable</key><string>Hello</string>
</dict></plist>"#;

const FRAMEWORK_PLIST: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.example.Framework</string>
  <key>CFBundleExecutable</key><string>Framework</string>
</dict></plist>"#;

const XPC_PLIST: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.example.xpc</string>
  <key>CFBundleExecutable</key><string>ExampleXPC</string>
</dict></plist>"#;

fn fixture() -> std::path::PathBuf {
    // Unique per call: tests run in parallel threads within one process.
    let dir = std::env::temp_dir().join(format!("debloat-mac-static-{}-{}", std::process::id(), UNIQUE_COUNTER.fetch_add(1, std::sync::atomic::Ordering::SeqCst)));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(dir.join("Hello.app/Contents/MacOS")).unwrap();
    std::fs::write(dir.join("Hello.app/Contents/Info.plist"), APP_PLIST).unwrap();
    // Fake Mach-O inside the app.
    let mut macho = vec![0xCFu8, 0xFA, 0xED, 0xFE];
    macho.extend_from_slice(&0x0100_000c_u32.to_le_bytes());
    macho.resize(64, 0);
    std::fs::write(dir.join("Hello.app/Contents/MacOS/Hello"), &macho).unwrap();

    std::fs::create_dir_all(dir.join("Example.framework/Contents")).unwrap();
    std::fs::write(dir.join("Example.framework/Contents/Info.plist"), FRAMEWORK_PLIST).unwrap();

    std::fs::create_dir_all(dir.join("ExampleXPC.xpc/Contents/Library/Services")).unwrap();
    std::fs::write(dir.join("ExampleXPC.xpc/Contents/Info.plist"), XPC_PLIST).unwrap();
    std::fs::write(
        dir.join("ExampleXPC.xpc/Contents/Library/Services/ExampleXPC.plist"),
        r#"<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>MachServices</key><dict><key>com.example.xpc.service</key><true/></dict>
</dict></plist>"#,
    )
    .unwrap();

    // Standalone Mach-O arm64: magic + CPU_TYPE_ARM64 (0x0100000c).
    let mut arm = vec![0xCFu8, 0xFA, 0xED, 0xFE];
    arm.extend_from_slice(&0x0100_000c_u32.to_le_bytes());
    arm.resize(32, 0);
    std::fs::write(dir.join("tool_arm64"), &arm).unwrap();
    // Fat/universal: two fat_arch entries, arm64 + x86_64.
    let mut fat = vec![0xCAu8, 0xFE, 0xBA, 0xBE];
    fat.extend_from_slice(&2u32.to_be_bytes()); // nfat_arch
    fat.extend_from_slice(&0x0100_000c_u32.to_be_bytes()); // arm64
    fat.extend_from_slice(&[0u8; 16]); // rest of fat_arch 0
    fat.extend_from_slice(&0x0100_0007_u32.to_be_bytes()); // x86_64
    fat.extend_from_slice(&[0u8; 16]);
    std::fs::write(dir.join("tool_fat"), &fat).unwrap();
    // Non-Mach-O file: ignored.
    std::fs::write(dir.join("README.txt"), b"hello").unwrap();

    // Symlink loop: a -> b -> a (directories).
    std::fs::create_dir_all(dir.join("real")).unwrap();
    std::os::unix::fs::symlink("b", dir.join("a")).unwrap();
    std::os::unix::fs::symlink("a", dir.join("b")).unwrap();
    // Alias to the app: duplicate identity via symlink.
    std::os::unix::fs::symlink("Hello.app", dir.join("HelloAlias.app")).unwrap();

    std::fs::write(dir.join("dyld_shared_cache_arm64e"), b"dyld-cache").unwrap();
    dir
}

fn collect() -> (Vec<debloat_mac::model::Record>, Vec<debloat_mac::model::CollectorError>) {
    let dir = fixture();
    let (records, errors) = collect_static(&dir, &build());
    let _ = std::fs::remove_dir_all(&dir);
    (records, errors)
}

#[test]
fn bundle_id_from_info_plist() {
    let (records, errors) = collect();
    let app = records.iter().find(|r| r.id == "com.example.Hello").expect("bundle id from Info.plist");
    assert_eq!(app.kind, Kind::Bundle);
    assert!(app.edges.iter().any(|e| e.kind == debloat_mac::model::EdgeKind::Executable && e.target == "Hello"));
    assert_eq!(app.disposition, Disposition::Unknown);
    assert!(!app.qualified);
    assert!(app.mechanism.is_none());
    assert_eq!(app.security, "unknown");
    assert_eq!(app.build.0, BUILD);
    // Errors from the symlink loop are expected; just don't panic.
    let _ = errors;
    let fw = records.iter().find(|r| r.id == "com.example.Framework").expect("framework");
    assert_eq!(fw.kind, Kind::Framework);
}

#[test]
fn macho_arch_detection() {
    let (records, _) = collect();
    let arm = records.iter().find(|r| r.location.ends_with("tool_arm64")).expect("arm64 executable");
    assert_eq!(arm.kind, Kind::Executable);
    assert!(arm.capabilities.iter().any(|c| c == "arch:arm64"), "{:?}", arm.capabilities);
    assert!(arm.evidence.iter().any(|e| e.kind == debloat_mac::model::EvidenceKind::Observed && e.source == "static:header"));
    let fat = records.iter().find(|r| r.location.ends_with("tool_fat")).expect("universal executable");
    assert!(fat.capabilities.iter().any(|c| c == "arch:arm64") && fat.capabilities.iter().any(|c| c == "arch:x86_64"), "{:?}", fat.capabilities);
    // Non-Mach-O file ignored.
    assert!(!records.iter().any(|r| r.location.ends_with("README.txt")));
}

#[test]
fn duplicate_identity_deduped_via_symlink() {
    let (records, _) = collect();
    let apps: Vec<_> = records.iter().filter(|r| r.id == "com.example.Hello").collect();
    assert_eq!(apps.len(), 1, "alias symlink must not create a duplicate record");
    assert!(
        apps[0].edges.iter().any(|e| e.kind == debloat_mac::model::EdgeKind::SymlinkTo),
        "expected symlink-to edge on the deduped record, got {:?}",
        apps[0].edges
    );
}

#[test]
fn symlink_loop_terminates() {
    let (records, errors) = collect();
    // Returning at all proves termination; loop symlinks surface as errors.
    assert!(!records.is_empty());
    assert!(errors.iter().any(|e| e.path.ends_with("/a") || e.path.ends_with("/b")), "loop should be an error, not a hang: {errors:?}");
}

#[test]
fn dyld_record_present() {
    let (records, _) = collect();
    let d = records.iter().find(|r| r.id == "dyld-shared-cache:dyld_shared_cache_arm64e").expect("dyld record");
    assert_eq!(d.kind, Kind::Bundle); // documented mapping; no dyld Kind variant
    assert!(d.capabilities.contains(&"dyld-shared-cache".to_string()));
    assert_eq!(d.purpose.as_deref(), Some("dyld shared cache"));
}

#[test]
fn xpc_record_with_mach_service_edges() {
    let (records, _) = collect();
    let x = records.iter().find(|r| r.id == "com.example.xpc").expect("xpc record");
    assert_eq!(x.kind, Kind::XpcService);
    assert!(x.edges.iter().any(|e| e.kind == debloat_mac::model::EdgeKind::MachService && e.target == "com.example.xpc.service"));
    assert_eq!(x.disposition, Disposition::Unknown);
}

#[test]
fn deterministic_second_run_byte_identical() {
    let dir = fixture();
    let (r1, e1) = collect_static(&dir, &build());
    let (r2, e2) = collect_static(&dir, &build());
    let a1 = Atlas { build: build(), records: r1.clone(), errors: e1.clone() };
    let a2 = Atlas { build: build(), records: r2, errors: e2 };
    let j1 = atlas_json(&a1);
    let back = atlas_from_json(&j1).unwrap();
    assert_eq!(back, a1);
    assert_eq!(atlas_json(&a2), j1, "second run must be byte-identical");
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn unreadable_subdir_becomes_error_not_panic() {
    let dir = std::env::temp_dir().join(format!("debloat-mac-static-unreadable-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(dir.join("locked")).unwrap();
    std::fs::write(dir.join("locked/secret.txt"), b"nope").unwrap();
    // chmod 000
    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(dir.join("locked"), std::fs::Permissions::from_mode(0o000)).unwrap();
    let (records, errors) = collect_static(&dir, &build());
    // Probe before restoring: if the FS actually denied access (non-root),
    // the walk must have recorded a CollectorError for `locked`.
    let denied = std::fs::read_dir(dir.join("locked")).is_err();
    // Restore so cleanup works.
    let _ = std::fs::set_permissions(dir.join("locked"), std::fs::Permissions::from_mode(0o755));
    let _ = std::fs::remove_dir_all(&dir);
    if denied {
        assert!(errors.iter().any(|e| e.path.contains("locked")), "unreadable dir should surface as CollectorError: {errors:?}");
    }
    let _ = records;
}

#[test]
fn macho_arch_from_cputype_not_magic() {
    // arm64 and x86_64 share the 64-bit magic; cputype distinguishes them.
    let dir = std::env::temp_dir().join(format!("debloat-macho-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let mut arm64 = vec![0xCF, 0xFA, 0xED, 0xFE];
    arm64.extend_from_slice(&0x0100_000c_u32.to_le_bytes()); // CPU_TYPE_ARM64
    arm64.extend_from_slice(&[0u8; 24]);
    let mut x86_64 = vec![0xCF, 0xFA, 0xED, 0xFE];
    x86_64.extend_from_slice(&0x0100_0007_u32.to_le_bytes()); // CPU_TYPE_X86_64
    x86_64.extend_from_slice(&[0u8; 24]);
    std::fs::write(dir.join("arm64bin"), arm64).unwrap();
    std::fs::write(dir.join("x86bin"), x86_64).unwrap();
    let (records, _) = debloat_mac::collectors::static_inventory::collect_static(
        &dir, &debloat_mac::model::BuildId::new("27.2.1", "26B131"));
    let by_name: std::collections::HashMap<&str, &debloat_mac::model::Record> =
        records.iter().map(|r| (r.id.rsplit('/').next().unwrap_or(""), r)).collect();
    assert!(by_name["arm64bin"].capabilities.contains(&"arch:arm64".to_string()));
    assert!(by_name["x86bin"].capabilities.contains(&"arch:x86_64".to_string()));
    std::fs::remove_dir_all(&dir).unwrap();
}
