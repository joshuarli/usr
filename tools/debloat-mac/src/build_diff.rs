//! MAC-8: build-to-build diff and searchable atlas index.
//! Pure functions over two Atlases; deterministic JSON output.

use crate::model::{Atlas, Disposition};
use std::collections::BTreeMap;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Diff {
    pub added: Vec<String>,
    pub removed: Vec<String>,
    pub changed: Vec<String>,       // id present in both, fields differ
    pub renamed: Vec<(String, String)>, // (old_id, new_id) same location, different id
    pub expired_qualification: Vec<String>, // qualified in old, not in new
}

fn signature(r: &crate::model::Record) -> String {
    format!(
        "{}|{}|{:?}|{:?}|{}|{}",
        r.kind.as_str(), r.location, r.capabilities, r.edges, r.disposition.as_str(), r.qualified
    )
}

pub fn diff(old: &Atlas, new: &Atlas) -> Diff {
    let old_map: BTreeMap<&str, &crate::model::Record> = old.records.iter().map(|r| (r.id.as_str(), r)).collect();
    let new_map: BTreeMap<&str, &crate::model::Record> = new.records.iter().map(|r| (r.id.as_str(), r)).collect();
    let mut added = Vec::new();
    let mut removed = Vec::new();
    let mut changed = Vec::new();
    let mut expired = Vec::new();
    for (id, n) in &new_map {
        match old_map.get(id) {
            None => added.push((*id).to_string()),
            Some(o) => {
                if signature(o) != signature(n) { changed.push((*id).to_string()); }
                if o.qualified && !n.qualified { expired.push((*id).to_string()); }
            }
        }
    }
    for id in old_map.keys() {
        if !new_map.contains_key(id) { removed.push((*id).to_string()); }
    }
    // Rename detection: removed+added sharing the same location.
    let mut renamed = Vec::new();
    let mut remaining_added = added.clone();
    let mut remaining_removed = Vec::new();
    for r_id in &removed {
        let o = old_map[r_id.as_str()];
        if let Some(n_id) = remaining_added.iter().find(|a| new_map[a.as_str()].location == o.location).cloned() {
            renamed.push((r_id.clone(), n_id.clone()));
            remaining_added.retain(|x| x != &n_id);
        } else {
            remaining_removed.push(r_id.clone());
        }
    }
    added = remaining_added;
    removed = remaining_removed;
    added.sort(); removed.sort(); changed.sort(); expired.sort();
    Diff { added, removed, changed, renamed, expired_qualification: expired }
}

pub fn diff_json(d: &Diff) -> String {
    let arr = |v: &[String]| -> String {
        format!("[{}]", v.iter().map(|s| format!("\"{}\"", s.replace('\\', "\\\\").replace('"', "\\\""))).collect::<Vec<_>>().join(","))
    };
    let renames = d.renamed.iter().map(|(a, b)| format!("\"{} -> {}\"", a, b)).collect::<Vec<_>>().join(",");
    format!(
        "{{\"added\":{},\"removed\":{},\"changed\":{},\"renamed\":[{}],\"expired_qualification\":{}}}",
        arr(&d.added), arr(&d.removed), arr(&d.changed), renames, arr(&d.expired_qualification)
    )
}

/// Deterministic inverted index: token -> sorted ids.
/// Tokens: lowercased words from id, location, purpose, capabilities.
pub fn build_index(atlas: &Atlas) -> BTreeMap<String, Vec<String>> {
    let mut idx: BTreeMap<String, Vec<String>> = BTreeMap::new();
    for r in &atlas.records {
        let mut tokens: Vec<String> = Vec::new();
        for src in std::iter::once(r.id.clone())
            .chain(std::iter::once(r.location.clone()))
            .chain(r.purpose.clone().into_iter())
            .chain(r.capabilities.clone())
        {
            for word in src.split(|c: char| !c.is_ascii_alphanumeric() && c != '-') {
                // Split camelCase: "BiomeAgent" -> "biome", "agent".
                let mut cur = String::new();
                for (i, ch) in word.char_indices() {
                    if ch.is_ascii_uppercase() && i > 0 && !cur.is_empty() {
                        tokens.push(cur.to_ascii_lowercase());
                        cur = String::new();
                    }
                    cur.push(ch);
                }
                if word.len() >= 3 {
                    tokens.push(cur.to_ascii_lowercase());
                }
            }
        }
        tokens.sort();
        tokens.dedup();
        for t in tokens {
            let entry = idx.entry(t).or_default();
            if !entry.contains(&r.id) { entry.push(r.id.clone()); }
        }
    }
    for v in idx.values_mut() { v.sort(); }
    idx
}

pub fn search(atlas: &Atlas, query: &str) -> Vec<String> {
    let idx = build_index(atlas);
    let mut out: Vec<String> = Vec::new();
    for token in query.split_whitespace() {
        let t = token.to_ascii_lowercase();
        if let Some(ids) = idx.get(&t) {
            for id in ids { if !out.contains(id) { out.push(id.clone()); } }
        }
    }
    out.sort();
    out
}

pub fn disposition_summary(atlas: &Atlas) -> BTreeMap<&'static str, usize> {
    let mut m: BTreeMap<&'static str, usize> = BTreeMap::new();
    for r in &atlas.records {
        *m.entry(r.disposition.as_str()).or_default() += 1;
    }
    m
}
