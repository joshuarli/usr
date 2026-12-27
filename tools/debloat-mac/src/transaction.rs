//! MAC-6: reversible launchd disable/enable transactions.
//!
//! Mechanism: `launchctl disable|enable <domain>/<label>` writes an override
//! in the domain's disabled-services state; `launchctl print-disabled` is
//! the source of truth for prior state. Prior state is therefore EXACT:
//! a label may be explicitly `enabled`, explicitly `disabled`, or ABSENT
//! (no override — default behavior). Restoration replays the captured
//! prior state, never a guessed default.
//!
//! Safety: every action must come from a qualified, suppressible plan
//! entry with a mechanism. Protected / unknown / unqualified / absent-
//! mechanism entries are refused before any mutation. A failure mid-apply
//! triggers rollback of everything applied so far, in reverse order.
//!
//! This module is backend-agnostic: production uses the real launchctl
//! subprocess backend; tests use an in-memory fake. No code here performs
//! I/O except through the `Backend` trait.

use crate::model::{Disposition, Record};
use std::collections::BTreeMap;
use std::fmt;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum PriorState {
    Enabled,  // explicit override: enabled
    Disabled,  // explicit override: disabled
    Absent,    // no override recorded — default behavior
}

impl PriorState {
    pub fn as_str(&self) -> &'static str {
        match self {
            PriorState::Enabled => "enabled",
            PriorState::Disabled => "disabled",
            PriorState::Absent => "absent",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "enabled" => Some(PriorState::Enabled),
            "disabled" => Some(PriorState::Disabled),
            "absent" => Some(PriorState::Absent),
            _ => None,
        }
    }
}

/// One planned suppression: disable `label` in `domain`.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Action {
    pub domain: String, // "gui/<uid>" or "system"
    pub label: String,
    pub prior: PriorState,
}

/// Journal entry, persisted before mutation so an interrupted apply can be
/// rolled back by replaying prior states.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Journal {
    pub actions: Vec<Action>,
    pub applied: Vec<String>, // labels applied so far (in order)
    pub committed: bool,
}

impl Journal {
    pub fn to_json(&self) -> String {
        let mut s = String::from("{\"actions\":[");
        for (i, a) in self.actions.iter().enumerate() {
            if i > 0 { s.push(','); }
            s.push_str(&format!(
                "{{\"domain\":{},\"label\":{},\"prior\":{}}}",
                json_str(&a.domain), json_str(&a.label), json_str(a.prior.as_str())
            ));
        }
        s.push_str("],\"applied\":[");
        for (i, l) in self.applied.iter().enumerate() {
            if i > 0 { s.push(','); }
            s.push_str(&json_str(l));
        }
        s.push_str(&format!("],\"committed\":{}}}", self.committed));
        s
    }

    pub fn from_json(text: &str) -> Result<Journal, String> {
        let root = crate::json::parse_json(text)?;
        let mut actions = Vec::new();
        for a in root.get("actions").and_then(crate::json::Json::as_arr).ok_or("missing actions")? {
            actions.push(Action {
                domain: a.get("domain").and_then(crate::json::Json::as_str).ok_or("action missing domain")?.to_string(),
                label: a.get("label").and_then(crate::json::Json::as_str).ok_or("action missing label")?.to_string(),
                prior: PriorState::parse(a.get("prior").and_then(crate::json::Json::as_str).unwrap_or(""))
                    .ok_or("action bad prior")?,
            });
        }
        let mut applied = Vec::new();
        for l in root.get("applied").and_then(crate::json::Json::as_arr).unwrap_or(&[]) {
            applied.push(l.as_str().unwrap_or("").to_string());
        }
        Ok(Journal {
            actions,
            applied,
            committed: root.get("committed").and_then(crate::json::Json::as_bool).unwrap_or(false),
        })
    }
}

fn json_str(s: &str) -> String {
    let mut out = String::from("\"");
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Refusal {
    pub label: String,
    pub reason: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    Applied(String),   // label
    Skipped(String),   // already in target state; no mutation needed
}

/// Backend: performs the actual disable/enable and reads current state.
/// Production implementation shells out to launchctl; tests use a fake.
pub trait Backend {
    fn prior_state(&self, domain: &str, label: &str) -> Result<PriorState, String>;
    fn disable(&self, domain: &str, label: &str) -> Result<(), String>;
    fn enable(&self, domain: &str, label: &str) -> Result<(), String>;
    fn current_state(&self, domain: &str, label: &str) -> Result<PriorState, String>;
}

/// Parse `launchctl print-disabled <domain>` output into a state map.
/// Format: `\t"LABEL" => enabled|disabled` inside a `disabled services = { ... }` block.
pub fn parse_print_disabled(text: &str) -> BTreeMap<String, PriorState> {
    let mut map = BTreeMap::new();
    for line in text.lines() {
        let line = line.trim();
        if let Some(rest) = line.strip_prefix('"') {
            if let Some((label, rhs)) = rest.split_once("\" => ") {
                match rhs.trim() {
                    "enabled" => { map.insert(label.to_string(), PriorState::Enabled); }
                    "disabled" => { map.insert(label.to_string(), PriorState::Disabled); }
                    _ => {}
                }
            }
        }
    }
    map
}

/// Build a plan from qualified, suppressible records. Anything else is a
/// Refusal, not a silent skip. `domain_for` maps a record id to its
/// launchd domain target (e.g. "gui/501").
pub fn build_plan(
    records: &[Record],
    domain_for: &dyn Fn(&Record) -> String,
    backend: &dyn Backend,
) -> (Vec<Action>, Vec<Refusal>) {
    let mut actions = Vec::new();
    let mut refusals = Vec::new();
    for r in records {
        match r.disposition {
            Disposition::Suppressible | Disposition::Experimental => {
                if r.mechanism.as_deref() != Some("launchctl-disable") {
                    refusals.push(Refusal { label: r.id.clone(), reason: "no launchctl-disable mechanism".into() });
                } else if !r.qualified {
                    refusals.push(Refusal { label: r.id.clone(), reason: "not qualified on this build".into() });
                } else {
                    let domain = domain_for(r);
                    match backend.prior_state(&domain, &r.id) {
                        Ok(PriorState::Disabled) => {
                            // Already in target state: record as action with
                            // prior Disabled; apply will skip it (idempotent).
                            actions.push(Action { domain, label: r.id.clone(), prior: PriorState::Disabled });
                        }
                        Ok(p) => actions.push(Action { domain, label: r.id.clone(), prior: p }),
                        Err(e) => refusals.push(Refusal { label: r.id.clone(), reason: format!("prior state unreadable: {e}") }),
                    }
                }
            }
            Disposition::Protected => refusals.push(Refusal {
                label: r.id.clone(),
                reason: "protected: security/auth/update invariant".into(),
            }),
            Disposition::Unknown => refusals.push(Refusal {
                label: r.id.clone(),
                reason: "unknown disposition: fail closed".into(),
            }),
            Disposition::Retain | Disposition::Shared => refusals.push(Refusal {
                label: r.id.clone(),
                reason: "retained / shared dependency".into(),
            }),
        }
    }
    actions.sort();
    (actions, refusals)
}

/// Apply actions in order. `persist` is called after EVERY mutation (and
/// after the initial journal write) so an interruption at any point
/// leaves a journal that accurately reflects what was mutated.
/// On any failure, roll back everything applied so far (reverse order)
/// and return the error with rollback outcomes; rollback failures are
/// reported, never discarded.
pub fn apply(
    actions: &[Action],
    backend: &dyn Backend,
    journal: &mut Journal,
    persist: &dyn Fn(&Journal),
) -> Result<Vec<Outcome>, (String, Vec<RestoreOutcome>)> {
    let mut outcomes = Vec::new();
    for action in actions {
        if action.prior == PriorState::Disabled {
            // Already disabled: no mutation (idempotent).
            journal.applied.push(action.label.clone());
            persist(journal);
            outcomes.push(Outcome::Skipped(action.label.clone()));
            continue;
        }
        match backend.disable(&action.domain, &action.label) {
            Ok(()) => {
                journal.applied.push(action.label.clone());
                persist(journal);
                outcomes.push(Outcome::Applied(action.label.clone()));
            }
            Err(e) => {
                let rollback = restore(journal, backend);
                return Err((format!("apply failed on {}: {e}", action.label), rollback));
            }
        }
    }
    journal.committed = true;
    persist(journal);
    Ok(outcomes)
}

/// Restore every applied action to its captured prior state, in reverse
/// order. Known fidelity gap (pilot-proven 2026-12-19): prior `Absent`
/// restores via `launchctl enable`, which records an explicit `enabled`
/// override instead of removing the entry — `launchctl` has no public
/// "unset override" API and `/private/var/db/com.apple.xpc.launchd/
/// disabled.<uid>.plist` is root-owned launchd state that must not be
/// edited directly. Functional state (service enabled and launching) is
/// restored exactly; byte-exact absence is not achievable through the
/// public API on this build. Prior `Enabled`/`Disabled` restore exactly.
///
/// Failures are returned as `Err` outcomes, never dropped: a caller must
/// be able to distinguish "restore ok" from "restore partially failed".
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RestoreOutcome {
    RolledBack(String),
    Failed { label: String, error: String },
}

pub fn restore(journal: &Journal, backend: &dyn Backend) -> Vec<RestoreOutcome> {
    let mut out = Vec::new();
    for action in journal.actions.iter().rev() {
        if !journal.applied.contains(&action.label) {
            continue;
        }
        let result = match action.prior {
            PriorState::Enabled | PriorState::Absent => backend.enable(&action.domain, &action.label),
            PriorState::Disabled => backend.disable(&action.domain, &action.label),
        };
        match result {
            Ok(()) => out.push(RestoreOutcome::RolledBack(action.label.clone())),
            Err(e) => out.push(RestoreOutcome::Failed { label: action.label.clone(), error: e }),
        }
    }
    out
}

pub fn restore_all_ok(outcomes: &[RestoreOutcome]) -> bool {
    outcomes.iter().all(|o| matches!(o, RestoreOutcome::RolledBack(_)))
}

/// Verify current state matches the journal's intent: applied labels are
/// Disabled; unapplied labels keep their prior state.
pub fn verify(journal: &Journal, backend: &dyn Backend) -> Vec<String> {
    let mut problems = Vec::new();
    for action in &journal.actions {
        let expected = if journal.applied.contains(&action.label) {
            PriorState::Disabled
        } else {
            action.prior
        };
        match backend.current_state(&action.domain, &action.label) {
            Ok(actual) if actual == expected => {}
            Ok(actual) => problems.push(format!("{}: expected {}, found {}", action.label, expected.as_str(), actual.as_str())),
            Err(e) => problems.push(format!("{}: state unreadable: {e}", action.label)),
        }
    }
    problems
}

impl fmt::Display for Refusal {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}: {}", self.label, self.reason)
    }
}
