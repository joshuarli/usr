//! MAC-7: qualification evidence model.
//!
//! A claim that a suppression is "qualified" requires a complete,
//! reproducible evidence record: build identity, SIP/authenticated-root
//! state, the journal that was applied, a post-reboot persistence check,
//! functional-retention checks, and a restore proof. Anything missing
//! is a rejection, never a pass. This module judges evidence; it does
//! not run VMs (the VM lane is environment-gated and recorded separately).

use crate::model::BuildId;
use std::collections::BTreeMap;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EvidenceLevel {
    /// Applied on a real host, verified, restored. Not a VM reboot proof.
    HostPilot,
    /// Applied in a disposable SIP-enabled VM, rebooted, verified, restored.
    VmQualified,
    /// Fixture only. Never sufficient to mark a catalog entry qualified.
    Fixture,
}

impl EvidenceLevel {
    pub fn as_str(&self) -> &'static str {
        match self {
            EvidenceLevel::HostPilot => "host-pilot",
            EvidenceLevel::VmQualified => "vm-qualified",
            EvidenceLevel::Fixture => "fixture",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "host-pilot" => Some(EvidenceLevel::HostPilot),
            "vm-qualified" => Some(EvidenceLevel::VmQualified),
            "fixture" => Some(EvidenceLevel::Fixture),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct QualificationRecord {
    pub id: String,
    pub build: BuildId,
    pub level: EvidenceLevel,
    pub journal: String, // journal JSON (must parse and be committed)
    pub sip_enabled: bool,
    pub authenticated_root: bool,
    pub reboot_persisted: bool,
    pub functional_retention: BTreeMap<String, bool>, // check name -> passed
    pub restore_proven: bool,
    pub evidence_note: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Rejection {
    UnparseableJournal,
    UncommittedJournal,
    BuildMismatch { expected: String, found: String },
    SipDisabled,
    AuthenticatedRootDisabled,
    NoRebootPersistence,
    FunctionalCheckFailed(String),
    RestoreNotProven,
    InsufficientLevel { have: EvidenceLevel, need: EvidenceLevel },
    MissingEvidence(String),
}

impl std::fmt::Display for Rejection {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Rejection::UnparseableJournal => write!(f, "journal does not parse"),
            Rejection::UncommittedJournal => write!(f, "journal is not committed"),
            Rejection::BuildMismatch { expected, found } => write!(f, "build mismatch: expected {expected}, found {found}"),
            Rejection::SipDisabled => write!(f, "SIP not enabled"),
            Rejection::AuthenticatedRootDisabled => write!(f, "authenticated root not enabled"),
            Rejection::NoRebootPersistence => write!(f, "no reboot-persistence proof"),
            Rejection::FunctionalCheckFailed(n) => write!(f, "functional retention check failed: {n}"),
            Rejection::RestoreNotProven => write!(f, "restore not proven"),
            Rejection::InsufficientLevel { have, need } => write!(f, "evidence level {} insufficient, need {}", have.as_str(), need.as_str()),
            Rejection::MissingEvidence(what) => write!(f, "missing evidence: {what}"),
        }
    }
}

/// Validate a qualification record for `need` level on `expected_build`.
/// Returns the list of rejections; empty = qualified.
pub fn judge(record: &QualificationRecord, need: EvidenceLevel, expected_build: &BuildId) -> Vec<Rejection> {
    let mut out = Vec::new();
    if record.build != *expected_build {
        out.push(Rejection::BuildMismatch { expected: expected_build.0.clone(), found: record.build.0.clone() });
    }
    let journal = crate::transaction::Journal::from_json(&record.journal);
    match journal {
        Err(_) => out.push(Rejection::UnparseableJournal),
        Ok(j) if !j.committed => out.push(Rejection::UncommittedJournal),
        Ok(j) if j.actions.is_empty() => out.push(Rejection::MissingEvidence("journal has no actions".into())),
        _ => {}
    }
    if !record.sip_enabled { out.push(Rejection::SipDisabled); }
    if !record.authenticated_root { out.push(Rejection::AuthenticatedRootDisabled); }
    if !record.reboot_persisted { out.push(Rejection::NoRebootPersistence); }
    if record.functional_retention.is_empty() {
        out.push(Rejection::MissingEvidence("functional retention checks".into()));
    }
    for (name, passed) in &record.functional_retention {
        if !*passed { out.push(Rejection::FunctionalCheckFailed(name.clone())); }
    }
    if !record.restore_proven { out.push(Rejection::RestoreNotProven); }
    let rank = |l: EvidenceLevel| match l { EvidenceLevel::Fixture => 0, EvidenceLevel::HostPilot => 1, EvidenceLevel::VmQualified => 2 };
    if rank(record.level) < rank(need) {
        out.push(Rejection::InsufficientLevel { have: record.level, need });
    }
    out
}
