//! Classification as data: catalog shards live as JSON files under
//! `catalog/`, not in Rust source. The loader parses and validates them
//! through the same fail-closed rules as in-code entries. Research agents
//! produce JSON; the coordinator owns schema, validation, and merging.
//!
//! Format: a top-level array of entries:
//!   {"id": "...", "disposition": "unknown|protected|retain|shared|
//!    suppressible|experimental", "mechanism": "launchctl-disable"|null,
//!    "builds": ["27.2.1-26B131"], "qualified": false,
//!    "provenance": "...", "evidence": {"kind": "observed|documented|
//!    inferred|unknown", "source": "...", "detail": "..."},
//!    "capabilities": ["..."], "purpose": "..."|null}
//!
//! Rules (enforced by `crate::catalog::validate`): suppressible/
//! experimental require mechanism + builds + qualified; protected/retain
//! never carry mechanisms; duplicates are errors. Unknown entries are
//! valid research targets — they say "not yet understood".

use crate::catalog::{CatalogEntry, validate};
use crate::json::Json;
use crate::model::{BuildId, Disposition, Evidence, EvidenceKind};

pub fn load_catalog_json(text: &str) -> Result<Vec<CatalogEntry>, String> {
    let root = crate::json::parse_json(text)?;
    let arr = root.as_arr().ok_or("catalog JSON must be an array")?;
    let mut entries = Vec::with_capacity(arr.len());
    for (i, e) in arr.iter().enumerate() {
        entries.push(entry_from_json(e).map_err(|m| format!("entry {i}: {m}"))?);
    }
    Ok(entries)
}

fn entry_from_json(e: &Json) -> Result<CatalogEntry, String> {
    let id = e.get("id").and_then(Json::as_str).ok_or("missing id")?.to_string();
    let disposition = Disposition::parse(
        e.get("disposition").and_then(Json::as_str).ok_or("missing disposition")?,
    ).ok_or("bad disposition")?;
    let ev = e.get("evidence").ok_or("missing evidence")?;
    let evidence = Evidence {
        kind: EvidenceKind::parse(ev.get("kind").and_then(Json::as_str).unwrap_or("unknown"))
            .ok_or("bad evidence kind")?,
        source: ev.get("source").and_then(Json::as_str).ok_or("missing evidence.source")?.to_string(),
        detail: ev.get("detail").and_then(Json::as_str).ok_or("missing evidence.detail")?.to_string(),
    };
    let mut builds = Vec::new();
    if let Some(arr) = e.get("builds").and_then(Json::as_arr) {
        for b in arr { builds.push(BuildId(b.as_str().unwrap_or("").to_string())); }
    }
    let mut capabilities = Vec::new();
    if let Some(arr) = e.get("capabilities").and_then(Json::as_arr) {
        for c in arr { capabilities.push(c.as_str().unwrap_or("").to_string()); }
    }
    Ok(CatalogEntry {
        id,
        disposition,
        mechanism: e.get("mechanism").and_then(Json::as_str).map(str::to_string),
        builds,
        qualified: e.get("qualified").and_then(Json::as_bool).unwrap_or(false),
        provenance: e.get("provenance").and_then(Json::as_str).unwrap_or("").to_string(),
        evidence,
        capabilities,
        purpose: e.get("purpose").and_then(Json::as_str).map(str::to_string),
        necessity: crate::model::Necessity::parse(e.get("necessity").and_then(Json::as_str).unwrap_or("unknown"))
            .unwrap_or(crate::model::Necessity::Unknown),
        control: crate::model::Control::parse(e.get("control").and_then(Json::as_str).unwrap_or("unknown"))
            .unwrap_or(crate::model::Control::Unknown),
        qualification: crate::model::Qualification::parse(e.get("qualification").and_then(Json::as_str).unwrap_or("unverified"))
            .unwrap_or(crate::model::Qualification::Unverified),
    })
}

/// Load and validate a catalog file. Returns entries plus validation
/// errors; callers must refuse to apply when errors are non-empty.
pub fn load_and_validate(path: &std::path::Path) -> Result<Vec<CatalogEntry>, Vec<String>> {
    let text = std::fs::read_to_string(path).map_err(|e| vec![format!("read {}: {e}", path.display())])?;
    let entries = load_catalog_json(&text).map_err(|e| vec![e])?;
    let errors = validate(&entries);
    if errors.is_empty() { Ok(entries) } else { Err(errors) }
}

#[cfg(test)]
mod tests {
    use super::*;

    const GOOD: &str = r#"[{"id":"com.example.x","disposition":"unknown","mechanism":null,"builds":[],"qualified":false,"provenance":"seed","evidence":{"kind":"inferred","source":"seed","detail":"curated"},"capabilities":["telemetry"],"purpose":null}]"#;

    #[test]
    fn loads_valid_entry() {
        let entries = load_catalog_json(GOOD).unwrap();
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].id, "com.example.x");
        assert_eq!(entries[0].disposition, Disposition::Unknown);
        assert!(validate(&entries).is_empty());
    }

    #[test]
    fn rejects_suppressible_without_mechanism() {
        let bad = r#"[{"id":"com.example.y","disposition":"suppressible","mechanism":null,"builds":["27.2.1-26B131"],"qualified":true,"provenance":"seed","evidence":{"kind":"documented","source":"x","detail":"y"},"capabilities":[],"purpose":"p"}]"#;
        let entries = load_catalog_json(bad).unwrap();
        assert!(!validate(&entries).is_empty());
    }

    #[test]
    fn rejects_duplicate_ids() {
        // Two identical entries in one array.
        let dup = format!("[{},{}]", &GOOD[1..GOOD.len() - 1], &GOOD[1..GOOD.len() - 1]);
        let entries = load_catalog_json(&dup).unwrap();
        assert!(!validate(&entries).is_empty());
    }
}
