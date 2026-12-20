//! Coverage dimensions: discovery, understanding, relationships and
//! controllability are independent axes. A record can be discovered
//! without being understood, and understood without being suppressible.
//! This report keeps them separate so "classified" can never mask an
//! incomplete corpus: the strict gate requires understanding AND a
//! declared denominator for every surface, not just a count of records
//! that happen to be in the atlas.

use crate::catalog::CatalogEntry;
use crate::graph::reconcile;
use crate::model::{Atlas, Disposition};
use crate::surfaces::{coverage_report, Surface, SurfaceManifest};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DimensionReport {
    pub discovery: Dimension,
    pub understanding: Dimension,
    pub relationships: Dimension,
    pub controllability: Dimension,
    pub surfaces: Vec<crate::surfaces::SurfaceReport>,
    pub unclassified_ids: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Dimension {
    pub total: usize,
    pub covered: usize,
    pub gap: usize,
    pub note: String,
}

pub fn dimension_report(atlas: &Atlas, catalog: &[CatalogEntry], manifest: &[SurfaceManifest]) -> DimensionReport {
    // Discovery: records present vs. declared surface denominators.
    let surfaces = coverage_report(atlas);
    let measured_surfaces = surfaces.iter().filter(|s| s.measured).count();
    // `covered` counts surfaces that are *measured* (collector + records).
    // "countable" denominators are self-referential (the walk defines the
    // total), so discovery is never "complete" from one collector alone —
    // the strict gate below still requires zero gap on all dimensions,
    // which surfaces with `pending` collectors can never satisfy.
    let discovery = Dimension {
        total: manifest.len(),
        covered: measured_surfaces,
        gap: manifest.len() - measured_surfaces,
        note: "surfaces measured by a collector in this atlas (countable != complete; independent reconciliation required)".into(),
    };

    // Understanding: records whose identity has purpose + evidence.
    let understood = atlas.records.iter().filter(|r| r.purpose.is_some() && !r.evidence.is_empty()).count();
    let understanding = Dimension {
        total: atlas.records.len(),
        covered: understood,
        gap: atlas.records.len() - understood,
        note: "records with purpose and at least one evidence entry".into(),
    };

    // Relationships: records with at least one typed edge.
    let linked = atlas.records.iter().filter(|r| !r.edges.is_empty()).count();
    let relationships = Dimension {
        total: atlas.records.len(),
        covered: linked,
        gap: atlas.records.len() - linked,
        note: "records with at least one typed edge (depends-on, activates, registration, ...)".into(),
    };

    // Controllability: records with a qualified mechanism, or explicitly
    // protected (a decision, not a gap).
    let controllable = atlas.records.iter().filter(|r| {
        r.disposition.suppressible() && r.qualified && r.mechanism.is_some()
    }).count();
    let protected = atlas.records.iter().filter(|r| r.disposition == Disposition::Protected).count();
    let controllability = Dimension {
        total: atlas.records.len(),
        covered: controllable + protected,
        gap: atlas.records.len() - controllable - protected,
        note: "qualified+mechanism, or explicitly protected (decision, not gap)".into(),
    };

    let catalog_ids: std::collections::BTreeSet<&str> =
        catalog.iter().map(|e| e.id.as_str()).collect();
    let unclassified_ids: Vec<String> = atlas.records.iter()
        .filter(|r| !catalog_ids.contains(r.id.as_str()))
        .map(|r| r.id.clone())
        .collect();

    DimensionReport { discovery, understanding, relationships, controllability, surfaces, unclassified_ids }
}

pub fn dimension_report_json(r: &DimensionReport) -> String {
    let d = |d: &Dimension| format!(
        "{{\"total\":{},\"covered\":{},\"gap\":{},\"note\":{}}}",
        d.total, d.covered, d.gap, crate::json::json_escape(&d.note));
    let mut s = String::from("{\"discovery\":");
    s.push_str(&d(&r.discovery));
    s.push_str(",\"understanding\":");
    s.push_str(&d(&r.understanding));
    s.push_str(",\"relationships\":");
    s.push_str(&d(&r.relationships));
    s.push_str(",\"controllability\":");
    s.push_str(&d(&r.controllability));
    s.push_str(",\"unclassified\":");
    s.push_str(&format!("{{\"count\":{},\"ids\":[{}]}}", r.unclassified_ids.len(),
        r.unclassified_ids.iter().map(|i| crate::json::json_escape(i)).collect::<Vec<_>>().join(",")));
    s.push('}');
    s
}

/// Strict gate: all four dimensions must be complete AND the underlying
/// reconciliation must have zero gaps. This replaces any "all records in
/// the atlas are classified" test, which passes trivially on a corpus
/// that never discovered most of the userspace.
pub fn coverage_dimensions_strict(atlas: &Atlas, catalog: &[CatalogEntry], manifest: &[SurfaceManifest]) -> Result<DimensionReport, Vec<String>> {
    let report = dimension_report(atlas, catalog, manifest);
    let mut failures = Vec::new();
    for (name, d) in [
        ("discovery", &report.discovery),
        ("understanding", &report.understanding),
        ("relationships", &report.relationships),
        ("controllability", &report.controllability),
    ] {
        if d.gap != 0 {
            failures.push(format!("{name}: {} gap(s) of {}", d.gap, d.total));
        }
    }
    if !report.unclassified_ids.is_empty() {
        failures.push(format!("{} records not in catalog", report.unclassified_ids.len()));
    }
    let rec = reconcile(atlas);
    if !rec.gaps.is_empty() {
        failures.push(format!("reconciliation: {} gaps", rec.gaps.len()));
    }
    if failures.is_empty() { Ok(report) } else { Err(failures) }
}
