//! Live parser acceptance: captured `launchctl list`, login-item dump, and
//! MobileAsset dump -> records. Parse-only: no subprocesses, no host access.

use debloat_mac::collectors::live::{normalize_label, parse_launchctl_list, parse_login_items, parse_mobileasset};
use debloat_mac::model::{BuildId, Disposition, EvidenceKind, Kind};

fn build() -> BuildId {
    BuildId::new("14.0", "23A344")
}

fn assert_unknown_unqualified(records: &[debloat_mac::model::Record]) {
    for r in records {
        assert_eq!(r.disposition, Disposition::Unknown, "{}", r.id);
        assert!(!r.qualified, "{}", r.id);
        assert_eq!(r.build, build());
    }
}

#[test]
fn launchctl_fixture_running_not_running_and_dead() {
    let output = "PID\tStatus\tLabel\n\
                  1234\t0\tcom.example.running\n\
                  -\t0\tcom.example.not-running\n\
                  -\t1\tcom.apple.dead-agent\n";
    let (records, errors) = parse_launchctl_list(output, "user", &build());
    assert!(errors.is_empty(), "errors: {errors:?}");
    assert_eq!(records.len(), 3);
    assert_eq!(records[0].id, "com.example.running");
    assert_eq!(records[0].kind, Kind::LaunchdAgent);
    assert_eq!(records[0].location, "user:com.example.running");
    assert_eq!(records[1].id, "com.example.not-running");
    assert_eq!(records[1].kind, Kind::LaunchdAgent);
    assert_eq!(records[2].id, "com.apple.dead-agent");
    assert_eq!(records[2].kind, Kind::LaunchdAgent);
    assert!(records.iter().all(|r| r.evidence.iter().any(|e| e.kind == EvidenceKind::Observed && e.source == "live:launchctl-list")));
    assert_unknown_unqualified(&records);
}

#[test]
fn launchctl_system_domain_maps_to_daemon() {
    let (records, errors) = parse_launchctl_list("PID Status Label\n- 0 com.apple.systemd", "system", &build());
    assert!(errors.is_empty());
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].kind, Kind::LaunchdDaemon);
    assert_eq!(records[0].location, "system:com.apple.systemd");
}

#[test]
fn launchctl_malformed_line_is_error_others_still_parse() {
    let output = "PID Status Label\n\
                  42\t0\tcom.example.ok\n\
                  only-one-column\n\
                  -\t0\tcom.example.also-ok\n";
    let (records, errors) = parse_launchctl_list(output, "user", &build());
    assert_eq!(records.len(), 2);
    assert_eq!(errors.len(), 1);
    assert!(errors[0].error.contains("3 columns"), "{}", errors[0].error);
    assert_unknown_unqualified(&records);
}

#[test]
fn launchctl_duplicate_label_keeps_first_and_errors_second() {
    let output = "PID Status Label\n\
                  1\t0\tcom.example.dup\n\
                  2\t0\tcom.example.dup\n";
    let (records, errors) = parse_launchctl_list(output, "user", &build());
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].evidence[0].detail, "pid=1 status=0");
    assert_eq!(errors.len(), 1);
    assert!(errors[0].error.contains("duplicate label"), "{}", errors[0].error);
}

#[test]
fn login_items_fixture() {
    let text = "com.example.helper\t/Applications/Example.app/Contents/MacOS/Helper\n\
                com.apple.dock\t/System/Library/CoreServices/Dock.app\n";
    let (records, errors) = parse_login_items(text, &build());
    assert!(errors.is_empty(), "errors: {errors:?}");
    assert_eq!(records.len(), 2);
    assert_eq!(records[0].id, "com.example.helper");
    assert_eq!(records[0].kind, Kind::Bundle);
    assert!(records[0].capabilities.contains(&"login-item".to_string()));
    assert_eq!(records[0].location, "/Applications/Example.app/Contents/MacOS/Helper");
    assert!(records[0].evidence.iter().any(|e| e.source == "live:login-items" && e.kind == EvidenceKind::Observed));
    assert_unknown_unqualified(&records);
}

#[test]
fn login_items_malformed_and_duplicate() {
    let text = "com.example.a\t/path/A\nbad-line\ncom.example.a\t/path/B\n";
    let (records, errors) = parse_login_items(text, &build());
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].location, "/path/A");
    assert_eq!(errors.len(), 2);
    assert!(errors.iter().any(|e| e.error.contains("duplicate label")));
    assert_unknown_unqualified(&records);
}

#[test]
fn mobileasset_fixture_with_unknown_state() {
    let text = "com.apple.asset.installed\tinstalled\t/System/Assets/1\n\
                com.apple.asset.mystery\tfrigate-mode\t/System/Assets/2\n";
    let (records, errors) = parse_mobileasset(text, &build());
    assert!(errors.is_empty(), "errors: {errors:?}");
    assert_eq!(records.len(), 2);
    assert_eq!(records[0].kind, Kind::Asset);
    assert!(records[0].capabilities.contains(&"mobile-asset".to_string()));
    assert_eq!(records[0].evidence[0].kind, EvidenceKind::Observed);
    // Unknown state: record present, evidence Unknown, disposition Unknown.
    assert_eq!(records[1].id, "com.apple.asset.mystery");
    assert_eq!(records[1].evidence[0].kind, EvidenceKind::Unknown);
    assert_eq!(records[1].evidence[0].detail, "frigate-mode");
    assert_unknown_unqualified(&records);
}

#[test]
fn mobileasset_malformed_line_is_error() {
    let (records, errors) = parse_mobileasset("only-id\nok\tinstalled\t/path\n", &build());
    assert_eq!(records.len(), 1);
    assert_eq!(errors.len(), 1);
    assert_unknown_unqualified(&records);
}

#[test]
fn empty_inputs_are_empty_no_panic() {
    let (r, e) = parse_launchctl_list("", "user", &build());
    assert!(r.is_empty() && e.is_empty());
    let (r, e) = parse_launchctl_list("PID Status Label\n", "user", &build());
    assert!(r.is_empty() && e.is_empty());
    let (r, e) = parse_login_items("", &build());
    assert!(r.is_empty() && e.is_empty());
    let (r, e) = parse_mobileasset("", &build());
    assert!(r.is_empty() && e.is_empty());
}

#[test]
fn normalize_label_trims_but_preserves_case() {
    assert_eq!(normalize_label("  com.Example.MixedCase  "), "com.Example.MixedCase");
    assert_eq!(normalize_label(""), "");
    assert_eq!(normalize_label("   "), "");
}
