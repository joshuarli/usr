//! Live-data collectors: parse-only over captured host output.
//!
//! No subprocesses and no host probing here — callers capture text
//! (`launchctl list`, a login-item registration dump, a MobileAsset dump)
//! and these functions normalize it into atlas records. Real host probing
//! is a later qualification step (MAC-7); this module is parse -> normalize
//! -> explicit errors only. Inaccessible/unreadable inputs become
//! `CollectorError`s, never panics or silent drops.
//!
//! Collectors never set disposition or `qualified`: every record produced
//! here is `Disposition::Unknown` / unqualified, for classification by the
//! catalog and planner only.

use crate::collectors::launchd::domain_kind;
use crate::model::*;

/// Trim a label and keep it verbatim otherwise — macOS labels are
/// case-sensitive, so no case folding is applied.
///
/// Returns the empty string for empty/whitespace-only input; callers turn
/// that into a `CollectorError` rather than recording an empty id.
pub fn normalize_label(s: &str) -> String {
    s.trim().to_string()
}

/// Shared record construction for live parsers. Classification is never
/// done here: disposition stays `Unknown` and `qualified` stays `false`.
fn record(
    id: &str,
    kind: Kind,
    build: &BuildId,
    location: &str,
    caps: &[&str],
    evidence_source: &str,
    evidence_kind: EvidenceKind,
    evidence_detail: &str,
) -> Record {
    Record {
        id: id.to_string(),
        kind,
        build: build.clone(),
        location: location.to_string(),
        owning_bundle: None,
        purpose: None,
        capabilities: caps.iter().map(|c| (*c).to_string()).collect(),
        edges: Vec::new(),
        evidence: vec![Evidence {
            kind: evidence_kind,
            source: evidence_source.to_string(),
            detail: evidence_detail.to_string(),
        }],
        security: "unknown".into(),
        disposition: Disposition::Unknown,
        mechanism: None,
        qualified: false,
        necessity: Necessity::Unknown,
        control: Control::Unknown,
        qualification: Qualification::Unverified,
    }
}

fn duplicate_error(path: &str, id: &str) -> CollectorError {
    CollectorError {
        path: path.to_string(),
        error: format!("duplicate label: {id}"),
    }
}

/// Parse `launchctl list` tabular output.
///
/// Format: a header line `PID Status Label`, then one whitespace-separated
/// row per service: `<pid> <status> <label>`. `PID` is `-` when the service
/// is not running; `Status` is `-` or an exit status. The label becomes the
/// record id, the location is `domain:<label>`, and the kind comes from
/// `launchd::domain_kind`. Evidence is `Observed` from `"live:launchctl-list"`
/// with the pid/status preserved in the evidence detail.
///
/// Rows with a wrong column count (or a non-`-`/non-numeric pid/status) are
/// reported as `CollectorError`s; other rows still parse. Duplicate labels
/// are deduped by id, keeping the first occurrence; each repeat becomes a
/// `duplicate label` `CollectorError`. Empty input yields no records and no
/// errors.
pub fn parse_launchctl_list(
    output: &str,
    domain: &str,
    build: &BuildId,
) -> (Vec<Record>, Vec<CollectorError>) {
    let mut records = Vec::new();
    let mut errors = Vec::new();
    let mut seen: Vec<String> = Vec::new();
    let mut header_checked = false;

    for (idx, raw) in output.lines().enumerate() {
        let line = raw.trim();
        if line.is_empty() {
            continue;
        }
        let cols: Vec<&str> = line.split_whitespace().collect();
        // Skip the header once, on the first non-empty line.
        if !header_checked {
            header_checked = true;
            if cols.len() == 3 && cols[0] == "PID" && cols[1] == "Status" && cols[2] == "Label" {
                continue;
            }
        }
        let path = format!("launchctl-list line {}", idx + 1);
        if cols.len() != 3 {
            errors.push(CollectorError {
                path,
                error: format!("expected 3 columns (PID, Status, Label), found {}", cols.len()),
            });
            continue;
        }
        let (pid, status, label_raw) = (cols[0], cols[1], cols[2]);
        if !(pid == "-" || pid.bytes().all(|b| b.is_ascii_digit())) {
            errors.push(CollectorError {
                path,
                error: format!("invalid PID {pid:?}: expected '-' or a number"),
            });
            continue;
        }
        if !(status == "-" || status.parse::<i64>().is_ok()) {
            errors.push(CollectorError {
                path,
                error: format!("invalid Status {status:?}: expected '-' or an exit status"),
            });
            continue;
        }
        let label = normalize_label(label_raw);
        if label.is_empty() {
            errors.push(CollectorError {
                path,
                error: "empty label".into(),
            });
            continue;
        }
        if seen.iter().any(|s| *s == label) {
            errors.push(duplicate_error(&path, &label));
            continue;
        }
        seen.push(label.clone());
        records.push(record(
            &label,
            domain_kind(domain),
            build,
            &format!("{domain}:{label}"),
            &[],
            "live:launchctl-list",
            EvidenceKind::Observed,
            &format!("pid={pid} status={status}"),
        ));
    }
    (records, errors)
}

/// Parse a login-item registration dump.
///
/// Format: one entry per line, `label<TAB>path` — the login item's label
/// followed by the path it launches. No header. Blank lines are ignored.
/// Lines that are not exactly two non-empty tab-separated fields become
/// `CollectorError`s; other lines still parse. Duplicate labels are deduped
/// by id, keeping the first occurrence; each repeat becomes a
/// `duplicate label` `CollectorError`.
///
/// Records use `Kind::Bundle` with capability `"login-item"`, id = label,
/// location = path, evidence `Observed` from `"live:login-items"`.
pub fn parse_login_items(text: &str, build: &BuildId) -> (Vec<Record>, Vec<CollectorError>) {
    let mut records = Vec::new();
    let mut errors = Vec::new();
    let mut seen: Vec<String> = Vec::new();

    for (idx, raw) in text.lines().enumerate() {
        if raw.trim().is_empty() {
            continue;
        }
        let path = format!("login-items line {}", idx + 1);
        let fields: Vec<&str> = raw.split('\t').collect();
        if fields.len() != 2 {
            errors.push(CollectorError {
                path,
                error: format!(
                    "expected 2 tab-separated fields (label, path), found {}",
                    fields.len()
                ),
            });
            continue;
        }
        let label = normalize_label(fields[0]);
        let location = fields[1].trim();
        if label.is_empty() || location.is_empty() {
            errors.push(CollectorError {
                path,
                error: "empty label or path".into(),
            });
            continue;
        }
        if seen.iter().any(|s| *s == label) {
            errors.push(duplicate_error(&path, &label));
            continue;
        }
        seen.push(label.clone());
        records.push(record(
            &label,
            Kind::Bundle,
            build,
            location,
            &["login-item"],
            "live:login-items",
            EvidenceKind::Observed,
            "login item",
        ));
    }
    (records, errors)
}

/// Parse a MobileAsset registration dump.
///
/// Format: one entry per line, `asset_id<TAB>state<TAB>path` — the asset's
/// id, its state, and where it lives. No header. Blank lines are ignored.
/// Lines that are not exactly three non-empty tab-separated fields become
/// `CollectorError`s; other lines still parse. Duplicate asset ids are
/// deduped by id, keeping the first occurrence; each repeat becomes a
/// `duplicate label` `CollectorError`.
///
/// Records use `Kind::Asset` with capability `"mobile-asset"`, id = asset
/// id, location = path, and the state as the evidence detail. Recognized
/// states (`installed`, `downloaded`, `pending`, `available`, `queued`,
/// `updating`, `failed`) yield `Observed` evidence; an unrecognized state
/// is still recorded, but with `EvidenceKind::Unknown` evidence — the
/// state is never invented or guessed, and the record stays
/// `Disposition::Unknown`.
pub fn parse_mobileasset(text: &str, build: &BuildId) -> (Vec<Record>, Vec<CollectorError>) {
    const KNOWN_STATES: &[&str] = &[
        "installed", "downloaded", "pending", "available", "queued", "updating", "failed",
    ];
    let mut records = Vec::new();
    let mut errors = Vec::new();
    let mut seen: Vec<String> = Vec::new();

    for (idx, raw) in text.lines().enumerate() {
        if raw.trim().is_empty() {
            continue;
        }
        let path = format!("mobileasset line {}", idx + 1);
        let fields: Vec<&str> = raw.split('\t').collect();
        if fields.len() != 3 {
            errors.push(CollectorError {
                path,
                error: format!(
                    "expected 3 tab-separated fields (asset_id, state, path), found {}",
                    fields.len()
                ),
            });
            continue;
        }
        let id = normalize_label(fields[0]);
        let state = fields[1].trim();
        let location = fields[2].trim();
        if id.is_empty() || state.is_empty() || location.is_empty() {
            errors.push(CollectorError {
                path,
                error: "empty asset_id, state, or path".into(),
            });
            continue;
        }
        if seen.iter().any(|s| *s == id) {
            errors.push(duplicate_error(&path, &id));
            continue;
        }
        seen.push(id.clone());
        let evidence_kind = if KNOWN_STATES.iter().any(|s| s.eq_ignore_ascii_case(state)) {
            EvidenceKind::Observed
        } else {
            EvidenceKind::Unknown
        };
        records.push(record(
            &id,
            Kind::Asset,
            build,
            location,
            &["mobile-asset"],
            "live:mobileasset",
            evidence_kind,
            state,
        ));
    }
    (records, errors)
}
