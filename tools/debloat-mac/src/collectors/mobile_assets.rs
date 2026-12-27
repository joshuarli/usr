//! MobileAsset collector: inventories downloadable asset families
//! from an explicit root (offline-image friendly). Two sources:
//!   <root>/System/Library/AssetsV2/com_apple_MobileAsset_*  (asset families)
//!   <root>/System/Library/AssetTypeDescriptors/*.plist      (type descriptors)
//! Produces one record per family/descriptor with the root-relative path.
//! Inaccessible roots are errors, never silent gaps.

use crate::model::{BuildId, CollectorError, Disposition, Evidence, EvidenceKind, Kind, Record};
use std::path::{Path, PathBuf};

pub fn collect_mobile_assets(root: &Path, build: &BuildId, source: &str) -> (Vec<Record>, Vec<CollectorError>) {
    let mut records = Vec::new();
    let mut errors = Vec::new();

    // Asset families.
    let families = root.join("System/Library/AssetsV2");
    match std::fs::read_dir(&families) {
        Ok(rd) => {
            let mut entries: Vec<PathBuf> = rd.filter_map(|e| e.ok().map(|e| e.path())).collect();
            entries.sort();
            for path in entries {
                let Some(name) = path.file_name().map(|n| n.to_string_lossy().into_owned()) else { continue };
                if !name.starts_with("com_apple_MobileAsset_") { continue; }
                let family = name.strip_prefix("com_apple_MobileAsset_").unwrap_or(&name).to_string();
                let mut record = Record {
                    id: format!("mobile-asset:{family}"),
                    kind: Kind::Asset,
                    build: build.clone(),
                    location: path.strip_prefix(root).unwrap_or(&path).display().to_string(),
                    owning_bundle: None,
                    purpose: None,
                    capabilities: vec!["asset".into()],
                    edges: vec![],
                    evidence: vec![Evidence {
                        kind: EvidenceKind::Observed,
                        source: source.to_string(),
                        detail: format!("MobileAsset family directory {name} under AssetsV2"),
                    }],
                    security: "unknown".into(),
                    disposition: Disposition::Unknown,
                    mechanism: None,
                    qualified: false,
                    necessity: crate::model::Necessity::Unknown,
                    control: crate::model::Control::Unknown,
                    qualification: crate::model::Qualification::Unverified,
                };
                // Count installed assets for context.
                if let Ok(inner) = std::fs::read_dir(&path) {
                    let n = inner.filter_map(|e| e.ok()).count();
                    record.evidence.push(Evidence {
                        kind: EvidenceKind::Observed,
                        source: source.to_string(),
                        detail: format!("{n} entries in family directory"),
                    });
                }
                records.push(record);
            }
        }
        Err(e) => errors.push(CollectorError {
            path: families.display().to_string(),
            error: format!("AssetsV2 unreadable: {e}"),
        }),
    }

    // Type descriptors (plist files, XML or binary).
    let descriptors = root.join("System/Library/AssetTypeDescriptors");
    match std::fs::read_dir(&descriptors) {
        Ok(rd) => {
            let mut entries: Vec<PathBuf> = rd.filter_map(|e| e.ok().map(|e| e.path()))
                .filter(|p| p.extension().is_some_and(|x| x == "plist"))
                .collect();
            entries.sort();
            for path in entries {
                let stem = path.file_stem().map(|n| n.to_string_lossy().into_owned())
                    .unwrap_or_else(|| path.display().to_string());
                let mut record = Record {
                    id: format!("asset-type:{stem}"),
                    kind: Kind::Asset,
                    build: build.clone(),
                    location: path.strip_prefix(root).unwrap_or(&path).display().to_string(),
                    owning_bundle: None,
                    purpose: None,
                    capabilities: vec!["asset-type".into()],
                    edges: vec![],
                    evidence: vec![Evidence {
                        kind: EvidenceKind::Observed,
                        source: source.to_string(),
                        detail: "MobileAsset type descriptor plist".into(),
                    }],
                    security: "unknown".into(),
                    disposition: Disposition::Unknown,
                    mechanism: None,
                    qualified: false,
                    necessity: crate::model::Necessity::Unknown,
                    control: crate::model::Control::Unknown,
                    qualification: crate::model::Qualification::Unverified,
                };
                if let Ok(bytes) = std::fs::read(&path) {
                    // XML: look for the AssetTypeDescriptor string directly.
                    // Binary: the bplist parser exposes top-level string values.
                    if let Ok(text) = String::from_utf8(bytes.clone()) {
                        if let Some(desc) = crate::collectors::launchd::plist_get(&text, "Asset Type") {
                            record.purpose = Some(desc);
                        }
                    }
                    if record.purpose.is_none() {
                        if let Ok(v) = crate::collectors::bplist::parse(&bytes) {
                            if let Some(desc) = v.strings.get("Asset Type") {
                                record.purpose = Some(desc.clone());
                            }
                        }
                    }
                }
                records.push(record);
            }
        }
        Err(e) => errors.push(CollectorError {
            path: descriptors.display().to_string(),
            error: format!("AssetTypeDescriptors unreadable: {e}"),
        }),
    }

    (records, errors)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn fixture() -> std::path::PathBuf {
        let root = std::env::temp_dir().join(format!("debloat-mac-ma-{}-{}", std::process::id(), std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        let _ = std::fs::remove_dir_all(&root);

        let fam = root.join("System/Library/AssetsV2/com_apple_MobileAsset_TestFamily");
        std::fs::create_dir_all(fam.join("1")).unwrap();
        let desc = root.join("System/Library/AssetTypeDescriptors");
        std::fs::create_dir_all(&desc).unwrap();
        let mut f = std::fs::File::create(desc.join("com.apple.MobileAsset.AssetTypeDescriptor.Test.plist")).unwrap();
        f.write_all(b"<?xml version=\"1.0\"?><plist><dict><key>Asset Type</key><string>Test family</string></dict></plist>").unwrap();
        root
    }

    #[test]
    fn collects_families_and_descriptors() {
        let dir = fixture();
        let (records, errors) = collect_mobile_assets(&dir, &BuildId::new("27.2.1", "26B131"), "test");
        assert!(errors.is_empty(), "{errors:?}");
        assert_eq!(records.len(), 2);
        assert!(records.iter().any(|r| r.id == "mobile-asset:TestFamily"));
        assert!(records.iter().any(|r| r.id.starts_with("asset-type:") && r.purpose.as_deref() == Some("Test family")));
    }

    #[test]
    fn missing_roots_are_errors_not_silence() {
        let dir = std::env::temp_dir().join(format!("debloat-mac-ma-empty-{}-{}", std::process::id(), std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        let _ = std::fs::remove_dir_all(&dir);
        let (_, errors) = collect_mobile_assets(&dir, &BuildId::new("27.2.1", "26B131"), "test");
        assert_eq!(errors.len(), 2);
    }
}
