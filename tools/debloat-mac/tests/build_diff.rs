use debloat_mac::build_diff::{build_index, diff, diff_json, search};
use debloat_mac::model::*;

fn rec(id: &str, location: &str, disp: Disposition, qualified: bool, caps: Vec<&str>) -> Record {
    Record {
        id: id.into(), kind: Kind::LaunchdAgent, build: BuildId::new("27.2.1", "26B131"),
        location: location.into(), owning_bundle: None, purpose: Some("test purpose".into()),
        capabilities: caps.into_iter().map(str::to_string).collect(),
        edges: vec![], evidence: vec![], security: "unknown".into(),
        disposition: disp, mechanism: None, qualified,
        necessity: Necessity::Unknown, control: Control::Unknown, qualification: Qualification::Unverified,
    }
}

fn atlas(records: Vec<Record>, build: &str) -> Atlas {
    Atlas { build: BuildId(build.into()), records, errors: vec![] }
}

#[test]
fn diff_added_removed_changed_renamed() {
    let old = atlas(vec![
        rec("com.a", "user:com.a", Disposition::Unknown, false, vec![]),
        rec("com.old", "user:com.old", Disposition::Unknown, false, vec![]),
        rec("com.qual", "user:com.qual", Disposition::Suppressible, true, vec![]),
    ], "27.2.1-26B131");
    let new = atlas(vec![
        rec("com.a", "user:com.a", Disposition::Suppressible, false, vec![]), // changed + expired
        rec("com.new", "user:com.old", Disposition::Unknown, false, vec![]), // rename of com.old
        rec("com.qual", "user:com.qual", Disposition::Suppressible, false, vec![]),
    ], "27.2.2-26C100");
    let d = diff(&old, &new);
    assert_eq!(d.added, Vec::<String>::new());
    assert_eq!(d.removed, Vec::<String>::new());
    assert_eq!(d.renamed, vec![("com.old".to_string(), "com.new".to_string())]);
    assert!(d.changed.contains(&"com.a".to_string()));
    assert!(d.expired_qualification.contains(&"com.qual".to_string()));
    assert!(diff_json(&d).contains("com.old -> com.new"));
}

#[test]
fn diff_pure_addition_and_removal() {
    let old = atlas(vec![rec("com.a", "user:com.a", Disposition::Unknown, false, vec![])], "1");
    let new = atlas(vec![rec("com.b", "user:com.b", Disposition::Unknown, false, vec![])], "2");
    let d = diff(&old, &new);
    assert_eq!(d.added, vec!["com.b"]);
    assert_eq!(d.removed, vec!["com.a"]);
    assert!(d.renamed.is_empty());
}

#[test]
fn search_finds_by_capability_and_id_token() {
    let a = atlas(vec![
        rec("com.apple.BiomeAgent", "user:com.apple.BiomeAgent", Disposition::Unknown, false, vec!["biome"]),
        rec("com.apple.Spotlight", "user:com.apple.Spotlight", Disposition::Unknown, false, vec!["search"]),
    ], "27.2.1-26B131");
    assert_eq!(search(&a, "biome"), vec!["com.apple.BiomeAgent".to_string()]);
    assert_eq!(search(&a, "spotlight"), vec!["com.apple.Spotlight".to_string()]);
    assert!(search(&a, "nonexistenttoken").is_empty());
    let idx = build_index(&a);
    assert!(idx.contains_key("biome"));
    assert_eq!(idx["apple"], vec!["com.apple.BiomeAgent".to_string(), "com.apple.Spotlight".to_string()]);
}

#[test]
fn diff_identical_atlases_empty() {
    let a = atlas(vec![rec("com.a", "user:com.a", Disposition::Unknown, false, vec![])], "1");
    let d = diff(&a, &a.clone());
    assert!(d.added.is_empty() && d.removed.is_empty() && d.changed.is_empty());
}
