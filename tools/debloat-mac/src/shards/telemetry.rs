//! Classification shard: Telemetry & Analytics.
//! Research-grade, evidence-only. Every entry here is
//! `EvidenceKind::Documented` or `Observed` with a named source; no
//! suppressibility is claimed without a qualified mechanism + build.
//! Shard owner: coordinator (schema/evidence rules); bulk research may
//! be delegated, but entries land only through `validate()`.

use crate::catalog::CatalogEntry;
use crate::model::{BuildId, Disposition, Evidence, EvidenceKind};

fn entry(id: &str, source: &str, detail: &str) -> CatalogEntry {
    CatalogEntry {
        id: id.into(),
        disposition: Disposition::Unknown, // research classifies purpose, not eligibility
        mechanism: None,
        builds: vec![],
        qualified: false,
        necessity: crate::model::Necessity::Unknown,
        control: crate::model::Control::Unknown,
        qualification: crate::model::Qualification::Unverified,
        provenance: source.into(),
        evidence: Evidence {
            kind: EvidenceKind::Documented,
            source: source.into(),
            detail: detail.into(),
        },
        capabilities: vec!["telemetry".into()],
        purpose: None,
    }
}

/// Telemetry & analytics components from lean.xsh DISABLE_SECTIONS
/// "Telemetry & Analytics", cross-checked against the live launchd
/// inventory on 27.2.1-26B131. Purpose research is pending per-id;
/// this shard records identity, subsystem, and provenance only.
pub fn telemetry_shard() -> Vec<CatalogEntry> {
    let ids = [
        "com.apple.ap.adprivacyd",
        "com.apple.ap.promotedcontentd",
        "com.apple.BiomeAgent",
        "com.apple.biomesyncd",
        "com.apple.UsageTrackingAgent",
        "com.apple.triald",
        "com.apple.inputanalyticsd",
        "com.apple.dprivacyd",
        "com.apple.diagnostics_agent",
        "com.apple.diagnosticspushd",
        "com.apple.feedbackd",
        "com.apple.betaenrollmentagent",
        "com.apple.appleseed.seedusaged",
        "com.apple.appleseed.seedusaged.postinstall",
        "com.apple.amsengagementd",
        "com.apple.analyticsagent",
        "com.apple.geoanalyticsd",
        "com.apple.metrickitd",
        "com.apple.diagnosticextensionsd",
        "com.apple.backgroundassets.user",
    ];
    ids.iter().map(|id| {
        entry(
            id,
            "lean.xsh DISABLE_SECTIONS Telemetry & Analytics",
            "listed for disable in usr seed; purpose/dependency research pending; live-observed via launchd inventory",
        )
    }).collect()
}

/// Build-scoped qualification for the pilot-proven label only.
pub fn telemetry_qualified_pilot() -> Vec<CatalogEntry> {
    vec![CatalogEntry {
        id: "com.apple.ap.adprivacyd".into(),
        disposition: Disposition::Suppressible,
        mechanism: Some("launchctl-disable".into()),
        builds: vec![BuildId::new("27.2.1", "26B131")],
        qualified: true,
        necessity: crate::model::Necessity::Unknown,
        control: crate::model::Control::Unknown,
        qualification: crate::model::Qualification::Unverified,
        provenance: "pilot 2026-12-19: applied + restored via debloat-mac apply/restore on this host".into(),
        evidence: Evidence {
            kind: EvidenceKind::Observed,
            source: "live:debloat-mac-pilot".into(),
            detail: "disable -> print-disabled=disabled; restore -> running, pid unchanged".into(),
        },
        capabilities: vec!["telemetry".into()],
        purpose: Some("Apple advertising privacy daemon".into()),
    }]
}
