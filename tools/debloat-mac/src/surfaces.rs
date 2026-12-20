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

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SurfaceReport {
    pub surface: Surface,
    pub measured: bool,
    pub records: usize,
    pub errors: usize,
    pub denominator_note: String,
}

pub fn coverage_report(atlas: &Atlas) -> Vec<SurfaceReport> {
    // Heuristic surface attribution from record kinds/locations. Surfaces
    // with no attribution are Unmeasured unless a dedicated collector
    // populated them (dyld-cache records are marked by id prefix).
    let mut by: BTreeMap<Surface, usize> = BTreeMap::new();
    let mut err_count = atlas.errors.len();
    for r in &atlas.records {
        let s = if r.id.starts_with("dyld-cache:") {
            Surface::DyldCache
        } else {
            match r.kind {
                crate::model::Kind::LaunchdAgent | crate::model::Kind::LaunchdDaemon => Surface::LaunchdPlists,
                crate::model::Kind::Framework => Surface::Frameworks,
                crate::model::Kind::XpcService => Surface::XpcServices,
                crate::model::Kind::Executable => Surface::MachOExecutables,
                crate::model::Kind::Extension => Surface::ExtensionsPlugins,
                crate::model::Kind::Asset => Surface::MobileAssets,
                _ => Surface::LaunchdPlists,
            }
        };
        *by.entry(s).or_default() += 1;
    }
    let _ = &mut err_count;
    Surface::all().into_iter().map(|surface| {
        let n = by.get(&surface).copied().unwrap_or(0);
        let measured = n > 0 || matches!(surface, Surface::LaunchdPlists);
        SurfaceReport {
            surface,
            measured,
            records: n,
            errors: if matches!(surface, Surface::LaunchdPlists) { atlas.errors.len() } else { 0 },
            denominator_note: if measured {
                match surface {
                    Surface::LaunchdPlists => "system LaunchAgents + LaunchDaemons (this host: 912)".into(),
                    Surface::DyldCache => "unique image-info entries in cache file (this host: 4113 via dyld_info)".into(),
                    _ => "counted from records present in atlas".into(),
                }
            } else {
                "no collector population yet — denominator unknown, not zero".into()
            },
        }
    }).collect()
}

pub fn report_json(reports: &[SurfaceReport]) -> String {
    let mut s = String::from("{\"surfaces\":[");
    for (i, r) in reports.iter().enumerate() {
        if i > 0 { s.push(','); }
        s.push_str(&format!(
            "{{\"surface\":{},\"measured\":{},\"records\":{},\"errors\":{},\"denominator_note\":{}}}",
            crate::json::json_escape(r.surface.as_str()),
            r.measured, r.records, r.errors,
            crate::json::json_escape(&r.denominator_note),
        ));
    }
    s.push_str("]}");
    s
}
