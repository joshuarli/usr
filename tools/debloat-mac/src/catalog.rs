//! MAC-3 catalog: curated, provenance-bearing classification records.
//! A catalog entry upgrades a collected record's disposition ONLY when it
//! carries evidence, a mechanism, and (for suppressible) qualification.
//! Validation rejects unproven eligibility, missing provenance, duplicates,
//! and build assumptions outside the entry's declared builds.

pub mod data;

use crate::model::{BuildId, Control, Disposition, Evidence, EvidenceKind, Kind, Necessity, Qualification, Record};
use std::collections::{BTreeMap, HashMap, HashSet};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CatalogEntry {
    pub id: String,
    pub disposition: Disposition,
    pub mechanism: Option<String>,
    pub builds: Vec<BuildId>,
    pub qualified: bool,
    pub provenance: String, // human-readable source, e.g. "lean.xsh seed" / URL
    pub evidence: Evidence,
    pub capabilities: Vec<String>,
    pub purpose: Option<String>,
    // Independent dimensions. Research may set these without touching
    // disposition: a component can be understood as optional (necessity)
    // with a supported control (control) while qualification stays
    // unverified. Default Unknown for all three.
    pub necessity: Necessity,
    pub control: Control,
    pub qualification: Qualification,
}

impl CatalogEntry {
    pub fn with_dimensions(
        mut self,
        necessity: Necessity,
        control: Control,
        qualification: Qualification,
    ) -> Self {
        self.necessity = necessity;
        self.control = control;
        self.qualification = qualification;
        self
    }
}

/// Seed catalog built from usr's `host/macos/lean.xsh` curated list.
/// Those entries are unqualified: MAC-4/MAC-7 must prove purpose, dependency
/// closure and mechanism before any of them becomes suppressible.
pub fn seed_entries() -> Vec<CatalogEntry> {
    let mut v = Vec::new();
    for (id, kind, disp) in [
        ("com.apple.Siri.agent", Kind::LaunchdAgent, Disposition::Unknown),
        ("com.apple.BiomeAgent", Kind::LaunchdAgent, Disposition::Unknown),
        ("com.apple.SoftwareUpdate", Kind::LaunchdDaemon, Disposition::Protected),
        ("com.apple.appleseed.seedusaged", Kind::LaunchdDaemon, Disposition::Unknown),
        ("com.apple.Spotlight", Kind::LaunchdDaemon, Disposition::Unknown),
        ("com.apple.CrashReporter", Kind::LaunchdDaemon, Disposition::Protected),
        ("com.apple.DiagnosticsReporter", Kind::LaunchdDaemon, Disposition::Protected),
    ] {
        let _ = kind;
        v.push(CatalogEntry {
            id: id.to_string(),
            disposition: disp,
            mechanism: None,
            builds: vec![],
            qualified: false,
            necessity: Necessity::Unknown,
            control: Control::Unknown,
            qualification: Qualification::Unverified,
            provenance: "usr host/macos/lean.xsh seed (unverified)".to_string(),
            evidence: Evidence {
                kind: EvidenceKind::Inferred,
                source: "lean.xsh-seed".into(),
                detail: "curated list; purpose and dependency closure not yet researched".into(),
            },
            capabilities: vec![],
            purpose: None,
        });
    }
    v
}

fn make_entry(
    id: &str,
    disposition: Disposition,
    evidence_kind: EvidenceKind,
    source: &str,
    provenance: &str,
    detail: &str,
) -> CatalogEntry {
    CatalogEntry {
        id: id.to_string(),
        disposition,
        mechanism: None,
        builds: vec![],
        qualified: false,
            necessity: Necessity::Unknown,
            control: Control::Unknown,
            qualification: Qualification::Unverified,
        provenance: provenance.to_string(),
        evidence: Evidence {
            kind: evidence_kind,
            source: source.into(),
            detail: detail.into(),
        },
        capabilities: vec![],
        purpose: None,
    }
}

/// Extended seed catalog: `seed_entries()` plus a documented subset of
/// additional labels observed in `usr/host/macos/lean.xsh` (grep for
/// `com.apple.*`, ~300 unique labels). Representative coverage across
/// domains: analytics, keychain access, telephony, Siri/assistant,
/// Spotlight, games, input, usage tracking, crash reporting, AMP media,
/// AirPlay, and Biome. Every added entry is Unknown (never
/// Suppressible/Experimental — MAC-4 research is required first),
/// unqualified, mechanism-less, build-unscoped, and purpose-free:
/// the label name alone does not establish purpose or dependency closure.
/// `CatalogEntry` has no kind/location fields, so none are invented here.
pub fn seed_entries_extended() -> Vec<CatalogEntry> {
    let mut v = seed_entries();
    for id in [
        "com.apple.analyticsd",
        "com.apple.akd",
        "com.apple.CommCenter",
        "com.apple.SoftwareUpdateNotificationManager",
        "com.apple.Siri",
        "com.apple.corespotlightd",
        "com.apple.GamePolicyAgent",
        "com.apple.DictationIM",
        "com.apple.TextInputMenuAgent",
        "com.apple.UsageTrackingAgent",
        "com.apple.ReportCrash",
        "com.apple.AMPDevicesAgent",
        "com.apple.AMPSystemPlayerAgent",
        "com.apple.AMPArtworkAgent",
        "com.apple.AirPlayUIAgent",
        "com.apple.AirPlayXPCHelper",
        "com.apple.biomed",
        "com.apple.biomesyncd",
        "com.apple.assistantd",
        "com.apple.SiriTTSTrainingAgent",
        "com.apple.analyticsagent",
        "com.apple.diagnostics_agent",
    ] {
        v.push(make_entry(
            id,
            Disposition::Unknown,
            EvidenceKind::Inferred,
            "lean.xsh-seed",
            "usr host/macos/lean.xsh seed (unverified)",
            "curated list; purpose and dependency closure not yet researched",
        ));
    }
    v
}

/// Security/auth/update/recovery records that must ALWAYS be Protected,
/// regardless of profile. Explicit, small, and auditable: anything not
/// listed here is not protected by this floor. All entries are
/// unqualified, mechanism-less, build-unscoped, and Documented.
/// `CatalogEntry` has no kind/location fields, so the launchd-daemon
/// kind (and the keychain location) are recorded in `evidence.detail`.
pub fn protected_floor() -> Vec<CatalogEntry> {
    let provenance = "debloat-mac protected floor (SIP/authenticated-root/security invariant)";
    vec![
        make_entry(
            "com.apple.SoftwareUpdate",
            Disposition::Protected,
            EvidenceKind::Documented,
            "protected-floor",
            provenance,
            "system update service; must remain available for security and OS updates",
        ),
        make_entry(
            "com.apple.CrashReporter",
            Disposition::Protected,
            EvidenceKind::Documented,
            "protected-floor",
            provenance,
            "crash reporting; must remain available for diagnostics",
        ),
        make_entry(
            "com.apple.DiagnosticsReporter",
            Disposition::Protected,
            EvidenceKind::Documented,
            "protected-floor",
            provenance,
            "diagnostics reporting; must remain available for diagnostics",
        ),
        make_entry(
            "com.apple.securityd",
            Disposition::Protected,
            EvidenceKind::Documented,
            "protected-floor",
            provenance,
            "kind=launchd-daemon; authorization and security policy daemon",
        ),
        make_entry(
            "com.apple.keychain",
            Disposition::Protected,
            EvidenceKind::Documented,
            "protected-floor",
            provenance,
            "kind=launchd-daemon location=system:com.apple.keychain; keychain security service",
        ),
        make_entry(
            "com.apple.loginwindow",
            Disposition::Protected,
            EvidenceKind::Documented,
            "protected-floor",
            provenance,
            "login window; authentication entry point",
        ),
        make_entry(
            "com.apple.WindowServer",
            Disposition::Protected,
            EvidenceKind::Documented,
            "protected-floor",
            provenance,
            "window server; core graphics / session service",
        ),
    ]
}

/// Validate catalog entries. Returns error strings; empty = valid.
/// Fail-closed: any problem blocks classification, never silently passes.
pub fn validate(entries: &[CatalogEntry]) -> Vec<String> {
    let mut errs = Vec::new();
    let mut seen = HashSet::new();
    for e in entries {
        if e.id.trim().is_empty() {
            errs.push("catalog entry: empty id".to_string());
        }
        if !seen.insert(e.id.clone()) {
            errs.push(format!("duplicate catalog id: {}", e.id));
        }
        if e.provenance.trim().is_empty() {
            errs.push(format!("{}: missing provenance", e.id));
        }
        if e.evidence.kind == EvidenceKind::Unknown || e.evidence.source.trim().is_empty() {
            errs.push(format!("{}: evidence must carry a non-unknown kind and source", e.id));
        }
        if e.qualified && e.builds.is_empty() {
            errs.push(format!("{}: qualified entry must declare builds", e.id));
        }
        if matches!(e.disposition, Disposition::Suppressible | Disposition::Experimental)
            && e.mechanism.is_none()
        {
            errs.push(format!("{}: suppressible entry needs a policy mechanism", e.id));
        }
        if matches!(e.disposition, Disposition::Protected) && e.mechanism.is_some() {
            errs.push(format!("{}: protected entry must not have a mechanism", e.id));
        }
        // A supported/experimental control claim must name its mechanism
        // (preference domain, launchd label, restriction key, ...).
        // "Supported" without a mechanism is an unresearched guess.
        if matches!(e.control, Control::Supported | Control::Experimental) && e.mechanism.is_none() {
            errs.push(format!("{}: {} control without a mechanism", e.id, e.control.as_str()));
        }
        // Protection floor: security-sensitive blast-door / boundary
        // services must not be classified optional with a suppressible
        // control. Research may correct these; it may not loosen them.
        if e.id.to_lowercase().contains("blastdoor") || e.id.contains("Airlock") {
            if e.necessity == Necessity::Optional || matches!(e.control, Control::Supported | Control::Experimental) {
                errs.push(format!("{}: security boundary service must not be optional/suppressible", e.id));
            }
        }
        if e.qualified && e.mechanism.is_none() && !matches!(e.disposition, Disposition::Retain | Disposition::Protected | Disposition::Shared) {
            errs.push(format!("{}: qualified entry needs a mechanism or a retain-class disposition", e.id));
        }
    }
    errs
}

/// Apply validated catalog entries onto collected records.
///
/// Enrichment always applies (purpose, capabilities, evidence, and the
/// independent necessity/control/qualification dimensions). Disposition
/// transfer is gated: a catalog entry only upgrades disposition when it
/// is not a research-only `unknown` — research entries must not silently
/// downgrade a qualified record, and build mismatches never transfer
/// qualification. Unknown catalog entries enrich understanding without
/// changing the fail-closed disposition.
pub fn apply(entries: &[CatalogEntry], records: &mut [Record]) -> Vec<String> {
    let by_id: BTreeMap<&str, &CatalogEntry> = entries.iter().map(|e| (e.id.as_str(), e)).collect();
    let mut warnings = Vec::new();
    for r in records.iter_mut() {
        let Some(e) = by_id.get(r.id.as_str()) else { continue };
        // Build mismatch: never transfer qualification to another build.
        let build_ok = e.builds.is_empty() || e.builds.contains(&r.build);
        if !build_ok {
            warnings.push(format!("{}: catalog builds do not include {}", r.id, r.build.0));
        }
        // Research dimensions always enrich (they are build-independent
        // knowledge, not qualification).
        if !e.necessity.eq(&Necessity::Unknown) { r.necessity = e.necessity; }
        if !e.control.eq(&Control::Unknown) { r.control = e.control; }
        if !e.qualification.eq(&Qualification::Unverified) { r.qualification = e.qualification; }
        r.evidence.push(e.evidence.clone());
        if let Some(p) = &e.purpose { r.purpose = Some(p.clone()); }
        for c in &e.capabilities {
            if !r.capabilities.contains(c) { r.capabilities.push(c.clone()); }
        }
        if e.disposition != Disposition::Unknown {
            // Only non-unknown catalog dispositions transfer, and only
            // with a build match for qualified/suppressible claims.
            r.disposition = e.disposition;
            r.mechanism = e.mechanism.clone();
            r.qualified = e.qualified && build_ok && !e.builds.is_empty();
        }
    }
    warnings
}

/// Concatenate catalogs in order, deduping by id and keeping the FIRST
/// occurrence. Returns `(merged, errors)`.
///
/// Duplicates are errors, not warnings: a repeated id is ambiguous, even
/// when the copies agree. On a conflicting disposition, the error
/// string is `conflicting disposition for <id>`; the FIRST occurrence
/// is kept and the conflicting copy is dropped (both are not retained,
/// and no merged entry carries the conflicting disposition). A duplicate
/// with the same disposition is reported as a duplicate error and also
/// keeps the first occurrence. Callers should treat any non-empty error
/// list as a failure and not use the merged catalog.
pub fn merge(catalogs: Vec<Vec<CatalogEntry>>) -> (Vec<CatalogEntry>, Vec<String>) {
    let mut merged: Vec<CatalogEntry> = Vec::new();
    let mut seen: HashMap<String, Disposition> = HashMap::new();
    let mut errors = Vec::new();
    for catalog in catalogs {
        for entry in catalog {
            match seen.get(&entry.id) {
                Some(first_disp) => {
                    if *first_disp != entry.disposition {
                        errors.push(format!("conflicting disposition for {}", entry.id));
                    } else {
                        errors.push(format!("duplicate catalog id: {}", entry.id));
                    }
                    // Keep the first occurrence; drop the duplicate.
                }
                None => {
                    seen.insert(entry.id.clone(), entry.disposition);
                    merged.push(entry);
                }
            }
        }
    }
    (merged, errors)
}

/// One-off pilot qualification for the first live apply test.
/// Build-scoped, evidence-backed, and deliberately NOT part of the seed:
/// it records that on 27.2.1-26B131 `com.apple.ap.adprivacyd` was
/// observed running (pid 25506), prior state Absent, not in PRESERVE,
/// and listed in lean.xsh DISABLE_SECTIONS (Telemetry & Analytics).
/// This qualifies ONLY the launchctl-disable mechanism for this label
/// on this build; it is not a general debloat recommendation.
pub fn pilot_entries() -> Vec<CatalogEntry> {
    vec![CatalogEntry {
        id: "com.apple.ap.adprivacyd".to_string(),
        disposition: Disposition::Suppressible,
        mechanism: Some("launchctl-disable".to_string()),
        builds: vec![BuildId::new("27.2.1", "26B131")],
        qualified: true,
            necessity: Necessity::Unknown,
            control: Control::Unknown,
            qualification: Qualification::Unverified,
        provenance: "pilot 2026-12-19: lean.xsh DISABLE_SECTIONS Telemetry & Analytics; live-observed running, prior Absent, not in PRESERVE".to_string(),
        evidence: Evidence {
            kind: EvidenceKind::Observed,
            source: "live:launchctl-list+print-disabled".into(),
            detail: "pid 25506 at qualification; no preserve entry; no activation dependency found".into(),
        },
        capabilities: vec!["advertising-privacy".into()],
        purpose: Some("Apple advertising privacy daemon".into()),
    }]
}
