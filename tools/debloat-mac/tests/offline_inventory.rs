//! Offline end-to-end: build a fake root on disk (no host, no live
//! macOS), run every root-relative collector against it, and assert the
//! merged atlas. This is the proof that `--root` analysis works on an
//! extracted image, not just the running OS.

use std::path::PathBuf;
use std::io::Write;

fn fake_root() -> PathBuf {
    let root = std::env::temp_dir().join(format!(
        "debloat-mac-offline-{}-{}", std::process::id(),
        std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
    let _ = std::fs::remove_dir_all(&root);

    let agents = root.join("System/Library/LaunchAgents");
    std::fs::create_dir_all(&agents).unwrap();
    let mut f = std::fs::File::create(agents.join("com.example.test.plist")).unwrap();
    f.write_all(b"<?xml version=\"1.0\"?><plist><dict><key>Label</key><string>com.example.test</string><key>ProgramArguments</key><array><string>/usr/bin/test</string></array><key>MachServices</key><dict><key>com.example.test.service</key><true/></dict></dict></plist>").unwrap();

    let fam = root.join("System/Library/AssetsV2/com_apple_MobileAsset_OfflineFamily");
    std::fs::create_dir_all(&fam).unwrap();
    let desc = root.join("System/Library/AssetTypeDescriptors");
    std::fs::create_dir_all(&desc).unwrap();
    let mut f = std::fs::File::create(desc.join("com.apple.MobileAsset.AssetTypeDescriptor.Offline.plist")).unwrap();
    f.write_all(b"<?xml version=\"1.0\"?><plist><dict><key>Asset Type</key><string>com.apple.MobileAsset.Offline</string></dict></plist>").unwrap();

    let btm = root.join("System/Library/LaunchDaemons");
    std::fs::create_dir_all(&btm).unwrap();
    std::fs::write(btm.join("com.apple.backgroundtaskmanagementd.plist"),
        b"<?xml version=\"1.0\"?><plist><dict><key>Label</key><string>com.apple.backgroundtaskmanagementd</string></dict></plist>").unwrap();
    std::fs::create_dir_all(root.join("System/Library/PrivateFrameworks/BackgroundTaskManagement.framework")).unwrap();

    root
}

#[test]
fn offline_root_collects_every_surface() {
    use debloat_mac::model::BuildId;
    let root = fake_root();
    let build = BuildId::new("27.2.1", "26B131");

    let (launchd, launchd_err) = debloat_mac::collectors::launchd::collect_dir(
        &root.join("System/Library/LaunchAgents"), "system-agent", &build, "offline-test");
    assert!(launchd_err.is_empty(), "{launchd_err:?}");
    assert!(launchd.iter().any(|r| r.id == "com.example.test"), "launchd record missing");

    let (assets, asset_err) = debloat_mac::collectors::mobile_assets::collect_mobile_assets(&root, &build, "offline-test");
    assert!(asset_err.is_empty(), "{asset_err:?}");
    assert!(assets.iter().any(|r| r.id == "mobile-asset:OfflineFamily"));
    assert!(assets.iter().any(|r| r.id.starts_with("asset-type:") && r.purpose.as_deref() == Some("com.apple.MobileAsset.Offline")));

    let (btm, _) = debloat_mac::collectors::background_tasks::collect_background_tasks(&root, &build, "offline-test");
    assert!(btm.iter().any(|r| r.id == "background-task-registrations:inaccessible"),
        "inaccessible surface must be marked, not dropped");

    let (mach, _) = debloat_mac::collectors::mach_services::collect_mach_services(&root.join("System/Library/LaunchAgents"), "system", &build);
    assert!(mach.iter().any(|r| r.id.contains("com.example.test.service")), "mach service missing: {:?}", mach.iter().map(|r| &r.id).collect::<Vec<_>>());

    // Catalog enrichment on the merged set.
    let mut all: Vec<_> = launchd.into_iter().chain(assets).chain(btm).chain(mach).collect();
    let catalog = debloat_mac::catalog::data::load_catalog_json(
        r#"[{"id":"com.example.test","disposition":"unknown","mechanism":null,"builds":[],"qualified":false,"provenance":"offline-test","evidence":{"kind":"inferred","source":"test","detail":"fixture"},"capabilities":["test"],"purpose":"Offline test service"}]"#).unwrap();
    let warnings = debloat_mac::catalog::apply(&catalog, &mut all);
    assert!(warnings.is_empty());
    assert_eq!(all.iter().find(|r| r.id == "com.example.test").unwrap().purpose.as_deref(), Some("Offline test service"));

    let _ = std::fs::remove_dir_all(&root);
}
