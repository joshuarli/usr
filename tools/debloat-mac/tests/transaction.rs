//! MAC-6 acceptance: transaction journal against a fake launchctl backend.
//! No real system calls anywhere in this file.

use debloat_mac::model::*; use debloat_mac::model::{Disposition, Kind, Record};
use debloat_mac::transaction::*;
use std::collections::{BTreeMap, HashSet};
use std::sync::Mutex;

/// In-memory fake: state map + failure injection for one label.
struct FakeBackend {
    state: Mutex<BTreeMap<(String, String), PriorState>>,
    fail_on: Mutex<HashSet<String>>,
}

impl FakeBackend {
    fn new(initial: Vec<(&str, &str, PriorState)>) -> Self {
        Self {
            state: Mutex::new(initial.into_iter().map(|(d, l, s)| ((d.to_string(), l.to_string()), s)).collect()),
            fail_on: Mutex::new(HashSet::new()),
        }
    }
    fn with_failure(self, label: &str) -> Self {
        self.fail_on.lock().unwrap().insert(label.to_string());
        self
    }
    fn lookup(&self, domain: &str, label: &str) -> PriorState {
        self.state.lock().unwrap().get(&(domain.into(), label.into())).copied().unwrap_or(PriorState::Absent)
    }
}

impl Backend for FakeBackend {
    fn prior_state(&self, domain: &str, label: &str) -> Result<PriorState, String> {
        Ok(self.lookup(domain, label))
    }
    fn disable(&self, domain: &str, label: &str) -> Result<(), String> {
        if self.fail_on.lock().unwrap().contains(label) {
            return Err(format!("simulated disable failure for {label}"));
        }
        self.state.lock().unwrap().insert((domain.into(), label.into()), PriorState::Disabled);
        Ok(())
    }
    fn enable(&self, domain: &str, label: &str) -> Result<(), String> {
        self.state.lock().unwrap().insert((domain.into(), label.into()), PriorState::Enabled);
        Ok(())
    }
    fn current_state(&self, domain: &str, label: &str) -> Result<PriorState, String> {
        Ok(self.lookup(domain, label))
    }
}

fn qualified(id: &str, mech: Option<&str>) -> Record {
    Record {
        id: id.into(), kind: Kind::LaunchdAgent, build: debloat_mac::model::BuildId::new("27.2.1", "26B131"),
        location: format!("user:{id}"), owning_bundle: None, purpose: None,
        capabilities: vec![], edges: vec![],
        evidence: vec![], security: "normal".into(),
        disposition: Disposition::Suppressible, mechanism: mech.map(str::to_string),
        qualified: true,
        necessity: Necessity::Unknown,
        control: Control::Unknown,
        qualification: Qualification::Unverified,
    }
}

fn rec_with(id: &str, disp: Disposition, is_qualified: bool) -> Record {
    let mut r = qualified(id, Some("launchctl-disable"));
    r.disposition = disp;
    r.qualified = is_qualified;
    r
}

#[test]
fn happy_path_apply_verify() {
    let backend = FakeBackend::new(vec![]);
    let (actions, refusals) = build_plan(&[qualified("com.a", Some("launchctl-disable"))], &|_| "gui/501".into(), &backend);
    assert!(refusals.is_empty());
    assert_eq!(actions.len(), 1);
    assert_eq!(actions[0].prior, PriorState::Absent);
    let mut journal = Journal { actions: actions.clone(), applied: vec![], committed: false };
    let out = apply(&actions, &backend, &mut journal, &|_| {}).unwrap();
    assert_eq!(out, vec![Outcome::Applied("com.a".into())]);
    assert!(journal.committed);
    assert!(verify(&journal, &backend).is_empty());
    assert_eq!(backend.lookup("gui/501", "com.a"), PriorState::Disabled);
}

#[test]
fn partial_failure_rolls_back_prior_applies() {
    let backend = FakeBackend::new(vec![]).with_failure("com.b");
    let (actions, _) = build_plan(
        &[qualified("com.a", Some("launchctl-disable")), qualified("com.b", Some("launchctl-disable"))],
        &|_| "gui/501".into(), &backend,
    );
    let mut journal = Journal { actions: actions.clone(), applied: vec![], committed: false };
    let (err, rollback) = apply(&actions, &backend, &mut journal, &|_| {}).unwrap_err();
    assert!(err.contains("com.b"));
    assert!(rollback.contains(&RestoreOutcome::RolledBack("com.a".into())));
    // com.a restored to Absent-prior -> enable() records Enabled in fake.
    assert_eq!(backend.lookup("gui/501", "com.a"), PriorState::Enabled);
    assert!(!journal.committed);
}

#[test]
fn absent_prior_restored_not_guessed() {
    // Prior state Absent must be captured and restored via enable, not
    // assumed. Fake models Absent as no entry; after restore the fake
    // records Enabled (the only public override-clearing op).
    let backend = FakeBackend::new(vec![]);
    let (actions, _) = build_plan(&[qualified("com.a", Some("launchctl-disable"))], &|_| "gui/501".into(), &backend);
    let mut journal = Journal { actions: actions.clone(), applied: vec![], committed: false };
    apply(&actions, &backend, &mut journal, &|_| {}).unwrap();
    let restored = restore(&journal, &backend);
    assert_eq!(restored, vec![RestoreOutcome::RolledBack("com.a".into())]);
    assert_eq!(backend.lookup("gui/501", "com.a"), PriorState::Enabled);
}

#[test]
fn explicit_disabled_prior_is_skipped_idempotently() {
    let backend = FakeBackend::new(vec![("gui/501", "com.a", PriorState::Disabled)]);
    let (actions, _) = build_plan(&[qualified("com.a", Some("launchctl-disable"))], &|_| "gui/501".into(), &backend);
    let mut journal = Journal { actions: actions.clone(), applied: vec![], committed: false };
    let out = apply(&actions, &backend, &mut journal, &|_| {}).unwrap();
    assert_eq!(out, vec![Outcome::Skipped("com.a".into())]);
}

#[test]
fn protected_unknown_unqualified_refused() {
    let backend = FakeBackend::new(vec![]);
    let recs = vec![
        rec_with("com.prot", Disposition::Protected, false),
        rec_with("com.unk", Disposition::Unknown, false),
        rec_with("com.unq", Disposition::Suppressible, false), // unqualified
        qualified("com.wrongmech", Some("defaults-write")),
    ];
    let (actions, refusals) = build_plan(&recs, &|_| "gui/501".into(), &backend);
    assert!(actions.is_empty());
    assert_eq!(refusals.len(), 4);
    assert!(refusals.iter().any(|r| r.label == "com.prot" && r.reason.contains("protected")));
    assert!(refusals.iter().any(|r| r.label == "com.unk" && r.reason.contains("fail closed")));
    assert!(refusals.iter().any(|r| r.label == "com.unq" && r.reason.contains("not qualified")));
    assert!(refusals.iter().any(|r| r.label == "com.wrongmech" && r.reason.contains("mechanism")));
}

#[test]
fn journal_roundtrip_json() {
    let j = Journal {
        actions: vec![Action { domain: "gui/501".into(), label: "com.a".into(), prior: PriorState::Absent }],
        applied: vec!["com.a".into()],
        committed: true,
    };
    let back = Journal::from_json(&j.to_json()).unwrap();
    assert_eq!(back, j);
}

#[test]
fn parse_print_disabled_extracts_states() {
    let text = "\tdisabled services = {\n\t\t\"com.a\" => enabled\n\t\t\"com.b\" => disabled\n\t}\n";
    let m = parse_print_disabled(text);
    assert_eq!(m["com.a"], PriorState::Enabled);
    assert_eq!(m["com.b"], PriorState::Disabled);
    assert!(!m.contains_key("com.absent"));
}

#[test]
fn verify_detects_drift() {
    let backend = FakeBackend::new(vec![]);
    let (actions, _) = build_plan(&[qualified("com.a", Some("launchctl-disable"))], &|_| "gui/501".into(), &backend);
    let mut journal = Journal { actions: actions.clone(), applied: vec![], committed: false };
    apply(&actions, &backend, &mut journal, &|_| {}).unwrap();
    backend.enable("gui/501", "com.a").unwrap(); // external drift
    let problems = verify(&journal, &backend);
    assert_eq!(problems.len(), 1);
    assert!(problems[0].contains("com.a"));
}

#[test]
fn journal_persists_after_each_mutation() {
    // Simulate an interruption after the first disable: the persist
    // callback must have recorded `com.a` before `com.b` is attempted.
    let backend = FakeBackend::new(vec![]).with_failure("com.b");
    let (actions, _) = build_plan(
        &[qualified("com.a", Some("launchctl-disable")), qualified("com.b", Some("launchctl-disable"))],
        &|_| "gui/501".into(), &backend,
    );
    let mut journal = Journal { actions: actions.clone(), applied: vec![], committed: false };
    let snapshots: std::cell::RefCell<Vec<Vec<String>>> = std::cell::RefCell::new(Vec::new());
    let _ = apply(&actions, &backend, &mut journal, &|j| snapshots.borrow_mut().push(j.applied.clone()));
    let snapshots = snapshots.into_inner();
    assert!(snapshots.iter().any(|s| s == &vec!["com.a".to_string()]),
        "interrupted journal must show first action applied: {snapshots:?}");
    assert!(!journal.committed);
}

#[test]
fn restore_failure_is_reported_not_swallowed() {
    // Backend whose enable() fails for one label: restore must report Failed,
    // and restore_all_ok must be false (CLI must not print "restore ok").
    struct FailEnable;
    impl Backend for FailEnable {
        fn prior_state(&self, _: &str, _: &str) -> Result<PriorState, String> { Ok(PriorState::Absent) }
        fn disable(&self, _: &str, _: &str) -> Result<(), String> { Ok(()) }
        fn enable(&self, _: &str, label: &str) -> Result<(), String> {
            Err(format!("enable denied for {label}"))
        }
        fn current_state(&self, _: &str, _: &str) -> Result<PriorState, String> { Ok(PriorState::Disabled) }
    }
    let backend = FailEnable;
    let journal = Journal {
        actions: vec![Action { domain: "gui/501".into(), label: "com.a".into(), prior: PriorState::Absent }],
        applied: vec!["com.a".into()],
        committed: true,
    };
    let out = restore(&journal, &backend);
    assert_eq!(out, vec![RestoreOutcome::Failed { label: "com.a".into(), error: "enable denied for com.a".into() }]);
    assert!(!restore_all_ok(&out));
}
