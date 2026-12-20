//! MAC-4: capability graph + coverage reconciliation.
//! Builds the dependency/capability graph from atlas edges only.
//! Reconciliation asserts every discovered identity is accounted for:
//! classified, explicitly unknown, or in error. No disposition is invented.

use crate::model::{Atlas, Disposition, EvidenceKind};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Gap {
    pub id: String,
    pub reason: String, // "unknown-disposition" | "no-evidence" | "collector-error"
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Coverage {
    pub total: usize,
    pub classified: usize,
    pub unknown: usize,
    pub protected: usize,
    pub suppressible: usize,
    pub qualified: usize,
    pub gaps: Vec<Gap>,
}

pub fn reconcile(atlas: &Atlas) -> Coverage {
    let mut gaps = Vec::new();
    for r in &atlas.records {
        if r.disposition == Disposition::Unknown {
            gaps.push(Gap { id: r.id.clone(), reason: "unknown-disposition".into() });
        }
        if r.evidence.is_empty() {
            gaps.push(Gap { id: r.id.clone(), reason: "no-evidence".into() });
        }
        if r.evidence.iter().all(|e| e.kind == EvidenceKind::Unknown) {
            gaps.push(Gap { id: r.id.clone(), reason: "evidence-unknown-only".into() });
        }
    }
    for e in &atlas.errors {
        gaps.push(Gap { id: e.path.clone(), reason: "collector-error".into() });
    }
    gaps.sort_by(|a, b| a.id.cmp(&b.id).then(a.reason.cmp(&b.reason)));
    Coverage {
        total: atlas.records.len(),
        classified: atlas.records.iter().filter(|r| r.disposition != Disposition::Unknown).count(),
        unknown: atlas.unknown_count(),
        protected: atlas.protected_count(),
        suppressible: atlas.records.iter().filter(|r| r.disposition.suppressible()).count(),
        qualified: atlas.records.iter().filter(|r| r.qualified).count(),
        gaps,
    }
}

/// Adjacency: id -> sorted unique edge targets. Deterministic (BTreeMap).
pub fn capability_graph(atlas: &Atlas) -> BTreeMap<String, BTreeSet<String>> {
    let mut g: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
    for r in &atlas.records {
        let entry = g.entry(r.id.clone()).or_default();
        for e in &r.edges {
            entry.insert(e.target.clone());
        }
    }
    g
}

/// Transitive closure of dependencies for `id` (edges followed, cycle-safe).
/// Returns sorted ids reachable from `id` (excluding `id` itself).
pub fn dependency_closure<'a>(atlas: &'a Atlas, id: &str) -> BTreeSet<String> {
    let graph = capability_graph(atlas);
    let mut seen = BTreeSet::new();
    let mut stack = vec![id.to_string()];
    while let Some(cur) = stack.pop() {
        if let Some(targets) = graph.get(&cur) {
            for t in targets {
                if seen.insert(t.clone()) {
                    stack.push(t.clone());
                }
            }
        }
    }
    seen
}

/// Strict coverage gate for MAC-9: zero unknown, zero errors, and every
/// record carries at least one non-unknown evidence entry.
pub fn coverage_strict(atlas: &Atlas) -> Result<Coverage, Vec<Gap>> {
    let c = reconcile(atlas);
    if c.unknown == 0 && c.gaps.is_empty() { Ok(c) } else { Err(c.gaps) }
}
