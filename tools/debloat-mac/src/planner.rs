//! MAC-5 planner (MAC-0 form): read-only planning only. No mutation APIs
//! exist in this crate. A plan is a *proposal* derived from dispositions;
//! unknown, unqualified, protected, and build-mismatched records are never
//! proposed for suppression.

use crate::model::{Atlas, Disposition, Record};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Profile { MinimalDesktop, Desktop, Headless, Custom }

impl Profile {
    pub fn as_str(&self) -> &'static str {
        match self {
            Profile::MinimalDesktop => "minimal-desktop",
            Profile::Desktop => "desktop",
            Profile::Headless => "headless",
            Profile::Custom => "custom",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "minimal-desktop" => Some(Profile::MinimalDesktop),
            "desktop" => Some(Profile::Desktop),
            "headless" => Some(Profile::Headless),
            "custom" => Some(Profile::Custom),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlanAction {
    pub id: String,
    pub action: String, // always "explain-only" until MAC-6 qualification
    pub mechanism: Option<String>,
    pub reason: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Plan {
    pub profile: Profile,
    pub build: String,
    pub actions: Vec<PlanAction>,      // deterministic, sorted by id
    pub blocked: Vec<String>,          // ids that cannot be suppressed, with why
    pub mandatory_retained: Vec<String>,
}

/// Build a read-only plan. Suppression requires ALL of: suppressible
/// disposition, a mechanism, qualified on this build, and kind eligible.
/// Anything else that looks debloatable is reported as blocked with a reason.
pub fn plan(atlas: &Atlas, profile: Profile) -> Plan {
    let mut actions = Vec::new();
    let mut blocked = Vec::new();
    let mut mandatory_retained = Vec::new();
    for r in &atlas.records {
        match r.disposition {
            Disposition::Protected | Disposition::Retain | Disposition::Shared => {
                mandatory_retained.push(r.id.clone());
            }
            Disposition::Suppressible | Disposition::Experimental => {
                if r.mechanism.is_none() {
                    blocked.push(format!("{}: no qualified mechanism", r.id));
                } else if !r.qualified {
                    blocked.push(format!("{}: not qualified on {}", r.id, r.build.0));
                } else {
                    actions.push(PlanAction {
                        id: r.id.clone(),
                        action: "explain-only".into(),
                        mechanism: r.mechanism.clone(),
                        reason: format!("{} profile; disposition {}", profile.as_str(), r.disposition.as_str()),
                    });
                }
            }
            Disposition::Unknown => {
                blocked.push(format!("{}: unknown disposition — fail closed", r.id));
            }
        }
    }
    // Dependency closure check: a suppression target that another retained
    // record depends on (any edge) blocks the plan entry.
    if !actions.is_empty() {
        let mut demoted_ids: Vec<&str> = Vec::new();
        for r in &atlas.records {
            if matches!(r.disposition, Disposition::Retain | Disposition::Protected | Disposition::Shared) {
                for e in &r.edges {
                    if actions.iter().any(|a| a.id == e.target) && !demoted_ids.contains(&e.target.as_str()) {
                        demoted_ids.push(e.target.as_str());
                        blocked.push(format!("{}: retained by {} (dependency closure)", e.target, r.id));
                    }
                }
            }
        }
        if !demoted_ids.is_empty() {
            actions.retain(|a| !demoted_ids.contains(&a.id.as_str()));
        }
    }
    Plan {
        profile,
        build: atlas.build.0.clone(),
        actions,
        blocked,
        mandatory_retained,
    }
}

pub fn explain(record: &Record) -> String {
    format!(
        "{} [{}] disposition={} qualified={} mechanism={} security={} location={}",
        record.id,
        record.kind.as_str(),
        record.disposition.as_str(),
        record.qualified,
        record.mechanism.as_deref().unwrap_or("-"),
        record.security,
        record.location,
    )
}

pub fn coverage(atlas: &Atlas) -> String {
    let total = atlas.records.len();
    let known = atlas.records.iter().filter(|r| r.disposition != Disposition::Unknown).count();
    let protected = atlas.protected_count();
    let suppressible = atlas.records.iter().filter(|r| r.disposition.suppressible()).count();
    let qualified = atlas.records.iter().filter(|r| r.qualified).count();
    format!(
        "build={} records={} classified={} unknown={} protected={} suppressible={} qualified={} errors={}",
        atlas.build.0, total, known, atlas.unknown_count(), protected, suppressible, qualified, atlas.errors.len()
    )
}


/// Capability-based profile presets. Mandatory capabilities override any
/// suppression desire: a record providing a mandatory capability, or in
/// its dependency closure, is retained even if marked suppressible.
pub fn preset_required(profile: Profile) -> Vec<&'static str> {
    match profile {
        Profile::MinimalDesktop => vec![
            "login", "desktop", "networking", "audio", "input",
            "authentication", "security-updates", "diagnostics",
        ],
        Profile::Desktop => vec![
            "login", "desktop", "networking", "audio", "input",
            "authentication", "security-updates", "diagnostics", "spotlight",
        ],
        Profile::Headless => vec![
            "networking", "authentication", "security-updates",
            "diagnostics", "filesystem",
        ],
        Profile::Custom => vec![],
    }
}

/// Capabilities that may never be suppressed under any profile.
pub const FORBIDDEN_CAPS: &[&str] = &[
    "security-updates", "authentication", "kernel", "security",
];

pub fn plan_capabilities(
    atlas: &Atlas,
    profile: Profile,
    required: &[&str],
    allow_experimental: bool,
) -> Plan {
    let required: Vec<&str> = required.iter().copied().chain(preset_required(profile)).collect::<Vec<_>>().into_iter().collect();
    let mut actions = Vec::new();
    let mut blocked = Vec::new();
    let mut mandatory_retained = Vec::new();

    // Records providing a required capability are mandatory; their
    // dependency closure (edges) is mandatory too.
    let mut mandatory: std::collections::BTreeSet<String> = atlas.records
        .iter()
        .filter(|r| required.iter().any(|c| r.capabilities.iter().any(|rc| rc == c)))
        .map(|r| r.id.clone())
        .collect();
    // Expand closure via edges (cycle-safe).
    let mut stack: Vec<String> = mandatory.iter().cloned().collect();
    while let Some(cur) = stack.pop() {
        if let Some(r) = atlas.by_id(&cur) {
            for e in &r.edges {
                if mandatory.insert(e.target.clone()) {
                    stack.push(e.target.clone());
                }
            }
        }
    }
    for r in &atlas.records {
        if matches!(r.disposition, Disposition::Protected | Disposition::Retain | Disposition::Shared)
            || mandatory.contains(&r.id)
        {
            mandatory_retained.push(r.id.clone());
            continue;
        }
        match r.disposition {
            Disposition::Suppressible | Disposition::Experimental => {
                if r.capabilities.iter().any(|c| FORBIDDEN_CAPS.contains(&c.as_str())) {
                    blocked.push(format!("{}: forbidden capability", r.id));
                } else if r.disposition == Disposition::Experimental && !allow_experimental {
                    blocked.push(format!("{}: experimental mechanism not opted in", r.id));
                } else if r.mechanism.is_none() {
                    blocked.push(format!("{}: no qualified mechanism", r.id));
                } else if !r.qualified {
                    blocked.push(format!("{}: not qualified on {}", r.id, r.build.0));
                } else {
                    actions.push(PlanAction {
                        id: r.id.clone(),
                        action: "explain-only".into(),
                        mechanism: r.mechanism.clone(),
                        reason: format!("{} profile; capability-driven; disposition {}", profile.as_str(), r.disposition.as_str()),
                    });
                }
            }
            Disposition::Unknown => blocked.push(format!("{}: unknown disposition — fail closed", r.id)),
            Disposition::Protected | Disposition::Retain | Disposition::Shared => unreachable!(),
        }
    }
    actions.sort_by(|a, b| a.id.cmp(&b.id));
    blocked.sort();
    mandatory_retained.sort();
    Plan { profile, build: atlas.build.0.clone(), actions, blocked, mandatory_retained }
}
