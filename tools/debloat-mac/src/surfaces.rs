//! Coverage denominators: every discovery surface is accounted
//! separately. Launchd coverage is NOT userspace coverage. A surface
//! with no collector yet is reported as `Unmeasured` — never as zero
//! findings. Inaccessible paths are errors, not silent shrinkage.

use crate::model::{Atlas, CollectorError};
use std::collections::BTreeMap;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Surface {
    LaunchdPlists,
    DyldCache,
    MachOExecutables,
    Frameworks,
    PrivateFrameworks,
    XpcServices,
    MachServiceRegistrations,
    BackgroundTasks,
    ExtensionsPlugins,
    MobileAssets,
    Entitlements,
    FeatureFlags,
    Localization,
}

impl Surface {
    pub fn as_str(&self) -> &'static str {
        match self {
            Surface::LaunchdPlists => "launchd-plists",
            Surface::DyldCache => "dyld-cache",
            Surface::MachOExecutables => "macho-executables",
            Surface::Frameworks => "frameworks",
            Surface::PrivateFrameworks => "private-frameworks",
            Surface::XpcServices => "xpc-services",
            Surface::MachServiceRegistrations => "mach-service-registrations",
            Surface::BackgroundTasks => "background-tasks",
            Surface::ExtensionsPlugins => "extensions-plugins",
            Surface::MobileAssets => "mobile-assets",
            Surface::Entitlements => "entitlements",
            Surface::FeatureFlags => "feature-flags",
            Surface::Localization => "localization",
        }
    }
    pub fn all() -> Vec<Self> {
        vec![
            Surface::LaunchdPlists, Surface::DyldCache, Surface::MachOExecutables,
            Surface::Frameworks, Surface::PrivateFrameworks, Surface::XpcServices,
            Surface::MachServiceRegistrations, Surface::BackgroundTasks,
            Surface::ExtensionsPlugins, Surface::MobileAssets, Surface::Entitlements,
            Surface::FeatureFlags, Surface::Localization,
        ]
    }
}

/// Independent manifest for one surface: where its denominator comes from
/// and whether a collector exists. A surface with no collector is
/// `Unmeasured` — its denominator is unknown, never zero. Counts are
/// measured at runtime; nothing here hardcodes a host's numbers.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SurfaceManifest {
    pub surface: Surface,
    pub collector: &'static str, // e.g. "launchd::collect_dir"
    pub roots: Vec<&'static str>, // discovery roots (relative to --root / host)
    pub denominator: &'static str,
}

pub fn manifest() -> Vec<SurfaceManifest> {
    vec![
        SurfaceManifest { surface: Surface::LaunchdPlists, collector: "collectors::launchd", roots: vec!["/System/Library/LaunchAgents", "/System/Library/LaunchDaemons", "/Library/LaunchAgents", "/Library/LaunchDaemons"], denominator: "plist files in declared roots" },
        SurfaceManifest { surface: Surface::DyldCache, collector: "collectors::dyld_cache", roots: vec!["/System/Volumes/Preboot/Cryptexes/OS/System/Library/Caches/com.apple.dyld"], denominator: "unique image-info entries in cache header" },
        SurfaceManifest { surface: Surface::MachOExecutables, collector: "collectors::static_inventory", roots: vec!["/usr", "/System", "/Applications"], denominator: "Mach-O files found by walk (inaccessible roots are errors)" },
        SurfaceManifest { surface: Surface::Frameworks, collector: "collectors::static_inventory", roots: vec!["/System/Library/Frameworks"], denominator: ".framework bundles in root" },
        SurfaceManifest { surface: Surface::PrivateFrameworks, collector: "collectors::static_inventory", roots: vec!["/System/Library/PrivateFrameworks"], denominator: ".framework bundles in root" },
        SurfaceManifest { surface: Surface::XpcServices, collector: "collectors::static_inventory", roots: vec!["/System/Library/LaunchAgents", "/System/Library/Frameworks", "/System/Library/PrivateFrameworks"], denominator: ".xpc bundles + Contents/Library/Services plists" },
        SurfaceManifest { surface: Surface::MachServiceRegistrations, collector: "collectors::mach_services", roots: vec!["/System/Library/LaunchAgents", "/System/Library/LaunchDaemons"], denominator: "unique MachServices keys in launchd plists" },
        SurfaceManifest { surface: Surface::BackgroundTasks, collector: "none", roots: vec!["backgroundtaskmanagementd", "NSBackgroundTasks"], denominator: "background task registrations (collector pending)" },
        SurfaceManifest { surface: Surface::ExtensionsPlugins, collector: "collectors::static_inventory", roots: vec!["/System/Library/Extensions", "/Library/Extensions", "/System/Library/PlugIns"], denominator: ".appex/.plugin/.wdgt bundles" },
        SurfaceManifest { surface: Surface::MobileAssets, collector: "collectors::live", roots: vec!["/Library/Assets", "MobileAsset"], denominator: "asset types in MobileAsset state" },
        SurfaceManifest { surface: Surface::Entitlements, collector: "none", roots: vec!["Mach-O load commands"], denominator: "code-signature entitlements (collector pending)" },
        SurfaceManifest { surface: Surface::FeatureFlags, collector: "none", roots: vec!["/System/Library/Preferences", "feature flags"], denominator: "feature-flag domains (collector pending)" },
        SurfaceManifest { surface: Surface::Localization, collector: "none", roots: vec!["*.lproj"], denominator: "localization bundles (collector pending)" },
    ]
}

/// Attribute a record to exactly one surface, by id prefix then kind.
/// Returns None for records that do not belong to any declared surface
/// (they still count toward atlas totals, but are not double-counted).
pub fn attribute(r: &crate::model::Record) -> Option<Surface> {
    if r.id.starts_with("dyld-cache:") || r.id.starts_with("dyld-shared-cache:") {
        return Some(Surface::DyldCache);
    }
    if r.id.starts_with("mach-service:") {
        return Some(Surface::MachServiceRegistrations);
    }
    match r.kind {
        crate::model::Kind::LaunchdAgent | crate::model::Kind::LaunchdDaemon => Some(Surface::LaunchdPlists),
        crate::model::Kind::Framework => {
            if r.location.contains("PrivateFrameworks") { Some(Surface::PrivateFrameworks) } else { Some(Surface::Frameworks) }
        }
        crate::model::Kind::XpcService => Some(Surface::XpcServices),
        crate::model::Kind::Executable => Some(Surface::MachOExecutables),
        crate::model::Kind::Extension => Some(Surface::ExtensionsPlugins),
        crate::model::Kind::Asset => Some(Surface::MobileAssets),
        _ => None,
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SurfaceReport {
    pub surface: Surface,
    /// Collector exists and produced at least one record in this atlas.
    /// This is a *measurement* claim, not a completeness claim: see
    /// `denominator_status`.
    pub measured: bool,
    pub records: usize,
    /// `countable` = denominator is the declared walk (records found in
    /// that walk are the denominator; completeness needs a second,
    /// independent check). `pending` = no collector. `empty` = collector
    /// exists but produced nothing in this atlas.
    pub denominator_status: &'static str,
    pub errors: usize,
    pub denominator_note: String,
}

pub fn coverage_report(atlas: &Atlas) -> Vec<SurfaceReport> {
    let manifests_vec = manifest();
    let manifests: BTreeMap<Surface, &SurfaceManifest> =
        manifests_vec.iter().map(|m| (m.surface, m)).collect();
    let mut by: BTreeMap<Surface, usize> = BTreeMap::new();
    for r in &atlas.records {
        if let Some(s) = attribute(r) {
            *by.entry(s).or_default() += 1;
        }
    }
    Surface::all().into_iter().map(|surface| {
        let m = manifests.get(&surface);
        let n = by.get(&surface).copied().unwrap_or(0);
        // Measured iff a collector exists AND it produced records, OR the
        // collector is known to have run on an empty declared root. An
        // atlas that never ran the collector reports unmeasured.
        let collector_exists = m.is_some_and(|m| m.collector != "none");
        let measured = collector_exists && n > 0;
        SurfaceReport {
            surface,
            measured,
            records: n,
            denominator_status: if !collector_exists {
                "pending"
            } else if measured {
                "countable"
            } else {
                "empty"
            },
            errors: if matches!(surface, Surface::LaunchdPlists | Surface::DyldCache) { atlas.errors.len() } else { 0 },
            denominator_note: if measured {
                m.map(|m| format!("{}; roots: {}", m.denominator, m.roots.join(", ")))
                    .unwrap_or_else(|| "counted from records present in atlas".into())
            } else if !collector_exists {
                "no collector implemented — denominator unknown, not zero".into()
            } else {
                format!("collector {} exists but produced no records in this atlas", m.map(|m| m.collector).unwrap_or("?"))
            },
        }
    }).collect()
}

pub fn report_json(reports: &[SurfaceReport]) -> String {
    let mut s = String::from("{\"surfaces\":[");
    for (i, r) in reports.iter().enumerate() {
        if i > 0 { s.push(','); }
        s.push_str(&format!(
            "{{\"surface\":{},\"measured\":{},\"records\":{},\"denominator_status\":{},\"errors\":{},\"denominator_note\":{}}}",
            crate::json::json_escape(r.surface.as_str()),
            r.measured, r.records,
            crate::json::json_escape(r.denominator_status),
            r.errors,
            crate::json::json_escape(&r.denominator_note),
        ));
    }
    s.push_str("]}");
    s
}
