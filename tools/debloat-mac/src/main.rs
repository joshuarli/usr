use debloat_mac::catalog::{apply, seed_entries, validate};
use debloat_mac::collectors::launchd;
use debloat_mac::json::{atlas_from_json, atlas_json};
use debloat_mac::model::{Atlas, BuildId};
use debloat_mac::planner::{coverage, explain, plan, Profile};
use std::path::PathBuf;

fn uid() -> String {
    std::env::var("UID").unwrap_or_else(|_| "501".into())
}

fn usage() -> ! {
    eprintln!("debloat-mac 0.1.0 — read-only macOS userspace atlas (no host changes)");
    eprintln!("usage:");
    eprintln!("  debloat-mac inventory --root <dir> --domain system|user --build <ver>-<build>");
    eprintln!("  debloat-mac explain <atlas.json> <id>");
    eprintln!("  debloat-mac plan <atlas.json> <profile>");
    eprintln!("  debloat-mac coverage <atlas.json>");
    eprintln!("  debloat-mac unknown <atlas.json>");
    eprintln!("  debloat-mac catalog-check");
    eprintln!("  debloat-mac apply <atlas.json> <profile> --journal <file>   # mutating; journaled, verified, rollback on failure");
    eprintln!("  debloat-mac restore <journal-file>                          # restore prior states from journal");
    eprintln!("  debloat-mac verify <journal-file>                           # verify journal intent against live state");
    std::process::exit(2);
}

fn arg<'a>(args: &'a [String], flag: &str) -> Option<&'a str> {
    args.windows(2).find(|w| w[0] == flag).map(|w| w[1].as_str())
}

fn load(path: &str) -> Atlas {
    let text = std::fs::read_to_string(path).unwrap_or_else(|e| {
        eprintln!("cannot read {path}: {e}");
        std::process::exit(1);
    });
    atlas_from_json(&text).unwrap_or_else(|e| {
        eprintln!("invalid atlas {path}: {e}");
        std::process::exit(1);
    })
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let Some(cmd) = args.first().map(String::as_str) else { usage() };
    match cmd {
        "inventory-all" => {
            // Unified root-relative inventory: every offline-capable
            // collector over the same root, merged into one atlas.
            // Catalog enrichment via --catalog applies to all records.
            let root = arg(&args, "--root").unwrap_or_else(|| { eprintln!("--root required"); std::process::exit(2); });
            let build = debloat_mac::model::BuildId(arg(&args, "--build").unwrap_or("unknown-unknown").to_string());
            let mut records: Vec<debloat_mac::model::Record> = Vec::new();
            let mut errors: Vec<debloat_mac::model::CollectorError> = Vec::new();
            let launchd_dir = PathBuf::from(&root).join("System/Library/LaunchAgents");
            let (mut r, mut e) = debloat_mac::collectors::launchd::collect_dir(&launchd_dir, "user", &build, "cli:inventory-all");
            records.append(&mut r); errors.append(&mut e);
            let (mut r, mut e) = debloat_mac::collectors::launchd::collect_dir(&PathBuf::from(&root).join("System/Library/LaunchDaemons"), "system", &build, "cli:inventory-all");
            records.append(&mut r); errors.append(&mut e);
            let (mut r, mut e) = debloat_mac::collectors::mobile_assets::collect_mobile_assets(&PathBuf::from(&root), &build, "cli:inventory-all");
            records.append(&mut r); errors.append(&mut e);
            let (mut r, mut e) = debloat_mac::collectors::background_tasks::collect_background_tasks(&PathBuf::from(&root), &build, "cli:inventory-all");
            records.append(&mut r); errors.append(&mut e);
            let (mut r, mut e) = debloat_mac::collectors::mach_services::collect_mach_services(&PathBuf::from(&root).join("System/Library/LaunchAgents"), "system", &build);
            records.append(&mut r); errors.append(&mut e);
            if let Some(cat_path) = arg(&args, "--catalog") {
                match debloat_mac::catalog::data::load_and_validate(&PathBuf::from(cat_path)) {
                    Ok(entries) => {
                        let _ = debloat_mac::catalog::apply(&entries, &mut records);
                    }
                    Err(errs) => { for x in errs { eprintln!("catalog error: {x}"); } std::process::exit(1); }
                }
            }
            for e in &errors { eprintln!("collector error: {}: {}", e.path, e.error); }
            println!("{}", debloat_mac::json::atlas_json(&debloat_mac::model::Atlas { build, records, errors }));
        }
        "inventory-mobile-assets" => {
            // Offline-capable: root-relative AssetsV2 + AssetTypeDescriptors.
            let root = arg(&args, "--root").unwrap_or("/");
            let build = debloat_mac::model::BuildId(arg(&args, "--build").unwrap_or("unknown-unknown").to_string());
            let (records, errors) = debloat_mac::collectors::mobile_assets::collect_mobile_assets(
                &PathBuf::from(root), &build, "cli:mobile-assets");
            for e in &errors { eprintln!("collector error: {}: {}", e.path, e.error); }
            println!("{}", debloat_mac::json::atlas_json(&debloat_mac::model::Atlas { build, records, errors }));
        }
        "inventory" => {
            let root = arg(&args, "--root").unwrap_or_else(|| { eprintln!("--root required"); std::process::exit(2); });
            let domain = arg(&args, "--domain").unwrap_or("user");
            let build_s = arg(&args, "--build").unwrap_or("unknown-unknown");
            let build = BuildId(build_s.to_string());
            let (mut records, errors) = launchd::collect_dir(&PathBuf::from(root), domain, &build, "cli:inventory");
            // Catalog enrichment: --catalog <file> loads data shards
            // (catalog/*.json); otherwise the built-in seed applies.
            // Enrichment adds purpose/capabilities/evidence/dimensions;
            // disposition transfer is gated in catalog::apply.
            let mut catalog_entries: Vec<debloat_mac::catalog::CatalogEntry> = Vec::new();
            if let Some(cat_path) = arg(&args, "--catalog") {
                match debloat_mac::catalog::data::load_and_validate(&PathBuf::from(cat_path)) {
                    Ok(entries) => catalog_entries.extend(entries),
                    Err(errs) => {
                        for e in errs { eprintln!("catalog error: {e}"); }
                        std::process::exit(1);
                    }
                }
            } else {
                catalog_entries = seed_entries();
            }
            let errs = validate(&catalog_entries);
            if !errs.is_empty() {
                for e in &errs { eprintln!("catalog error: {e}"); }
                std::process::exit(1);
            }
            let warnings = apply(&catalog_entries, &mut records);
            for w in &warnings { eprintln!("catalog warning: {w}"); }
            let mut atlas = Atlas { build, records, errors };
            atlas.sorted_mut();
            print!("{}", atlas_json(&atlas));
            println!();
        }
        "explain" => {
            let (Some(atlas_path), Some(id)) = (args.get(1), args.get(2)) else { usage() };
            let atlas = load(atlas_path);
            match atlas.by_id(id) {
                Some(r) => println!("{}", explain(r)),
                None => {
                    eprintln!("no record {id}");
                    std::process::exit(1);
                }
            }
        }
        "plan" => {
            let (Some(atlas_path), Some(p)) = (args.get(1), args.get(2)) else { usage() };
            let Some(profile) = Profile::parse(p) else { eprintln!("bad profile {p}"); std::process::exit(2); };
            let atlas = load(atlas_path);
            let pl = debloat_mac::planner::plan_capabilities(&atlas, profile, &[], args.iter().any(|a| a == "--experimental"));
            println!("profile={} build={} actions={} blocked={} retained={}", pl.profile.as_str(), pl.build, pl.actions.len(), pl.blocked.len(), pl.mandatory_retained.len());
            for a in &pl.actions { println!("  SUPPRESS {} via {} ({})", a.id, a.mechanism.as_deref().unwrap_or("-"), a.reason); }
            for b in &pl.blocked { println!("  BLOCKED {b}"); }
            std::process::exit(0);
        }
        "plan-legacy" => {
            let (Some(atlas_path), Some(p)) = (args.get(1), args.get(2)) else { usage() };
            let Some(profile) = Profile::parse(p) else { eprintln!("bad profile {p}"); std::process::exit(2); };
            let atlas = load(atlas_path);
            let pl = plan(&atlas, profile);
            println!("profile={} build={} actions={} blocked={} retained={}", pl.profile.as_str(), pl.build, pl.actions.len(), pl.blocked.len(), pl.mandatory_retained.len());
            for a in &pl.actions { println!("  SUPPRESS {} via {} ({})", a.id, a.mechanism.as_deref().unwrap_or("-"), a.reason); }
            for b in &pl.blocked { println!("  BLOCKED {b}"); }
        }
        "coverage" => {
            let Some(atlas_path) = args.get(1) else { usage() };
            println!("{}", coverage(&load(atlas_path)));
        }
        "coverage-report" => {
            // Four-dimension coverage report against a merged catalog.
            // --catalog <file> is required; --strict exits non-zero on gaps.
            let Some(atlas_path) = args.get(1) else { usage() };
            let Some(cat_path) = arg(&args, "--catalog") else { eprintln!("--catalog required"); std::process::exit(2); };
            let atlas = load(atlas_path);
            let catalog = match debloat_mac::catalog::data::load_and_validate(&PathBuf::from(cat_path)) {
                Ok(e) => e,
                Err(errs) => { for x in errs { eprintln!("catalog error: {x}"); } std::process::exit(1); }
            };
            let manifest = debloat_mac::surfaces::manifest();
            if args.iter().any(|a| a == "--strict") {
                match debloat_mac::dimensions::coverage_dimensions_strict(&atlas, &catalog, &manifest) {
                    Ok(r) => println!("{}", debloat_mac::dimensions::dimension_report_json(&r)),
                    Err(failures) => {
                        for f in failures { eprintln!("coverage gap: {f}"); }
                        std::process::exit(1);
                    }
                }
            } else {
                let r = debloat_mac::dimensions::dimension_report(&atlas, &catalog, &manifest);
                println!("{}", debloat_mac::dimensions::dimension_report_json(&r));
            }
        }
        "unknown" => {
            let Some(atlas_path) = args.get(1) else { usage() };
            for r in load(atlas_path).records.iter().filter(|r| r.disposition == debloat_mac::model::Disposition::Unknown) {
                println!("{}", r.id);
            }
        }
        "mach-services" => {
            let (Some(root), Some(domain)) = (args.get(1), args.get(2)) else { usage() };
            let build_s = arg(&args, "--build").unwrap_or("unknown-unknown");
            let (records, errors) = debloat_mac::collectors::mach_services::collect_mach_services(
                &PathBuf::from(root), domain, &BuildId(build_s.to_string()));
            let mut atlas = debloat_mac::model::Atlas { build: BuildId(build_s.to_string()), records, errors };
            atlas.sorted_mut();
            print!("{}", debloat_mac::json::atlas_json(&atlas));
            println!();
        }
        "surfaces" => {
            let Some(atlas_path) = args.get(1) else { usage() };
            let reports = debloat_mac::surfaces::coverage_report(&load(atlas_path));
            println!("{}", debloat_mac::surfaces::report_json(&reports));
        }
        "dyld-cache" => {
            let Some(path) = args.get(1) else { usage() };
            let build_s = arg(&args, "--build").unwrap_or("unknown-unknown");
            let (records, errors) = debloat_mac::collectors::dyld_cache::collect_cache_file(
                &PathBuf::from(path), &BuildId(build_s.to_string()));
            let mut atlas = debloat_mac::model::Atlas { build: BuildId(build_s.to_string()), records, errors };
            atlas.sorted_mut();
            print!("{}", debloat_mac::json::atlas_json(&atlas));
            println!();
        }
        "diff" => {
            let (Some(old_path), Some(new_path)) = (args.get(1), args.get(2)) else { usage() };
            let old = load(old_path);
            let new = load(new_path);
            println!("{}", debloat_mac::build_diff::diff_json(&debloat_mac::build_diff::diff(&old, &new)));
        }
        "search" => {
            let (Some(atlas_path), Some(query)) = (args.get(1), args.get(2)) else { usage() };
            for id in debloat_mac::build_diff::search(&load(atlas_path), query) { println!("{id}"); }
        }
        "catalog-check" => {
            let errs = validate(&seed_entries());
            if errs.is_empty() { println!("catalog ok ({} seed entries)", seed_entries().len()); }
            else { for e in &errs { eprintln!("catalog error: {e}"); } std::process::exit(1); }
        }
        "catalog-merge" => {
            // Merge shard JSON files into one validated catalog.
            // Protected wins over unknown on duplicate ids; a duplicate
            // with a different disposition is an error, not a silent pick.
            // --build <build> stamps entries observed on that build when
            // they carry no build scope; without it, entries keep their
            // recorded scope (empty = unscoped, not silently assumed).
            let stamp = arg(&args, "--build").map(|b| debloat_mac::model::BuildId(b.to_string()));
            let mut files: Vec<&String> = Vec::new();
            let mut skip_next = false;
            for a in &args[1..] {
                if skip_next { skip_next = false; continue; }
                if a == "--build" { skip_next = true; continue; }
                if !a.starts_with("--") { files.push(a); }
            }
            // Field-level merge by id: disposition conflicts resolve
            // protected-wins; every other field adopts the better value
            // (non-default wins, evidence is appended, not discarded).
            let mut by_id: std::collections::BTreeMap<String, debloat_mac::catalog::CatalogEntry> = Default::default();
            let mut conflicts = 0usize;
            for path in &files {
                let entries = match debloat_mac::catalog::data::load_and_validate(&PathBuf::from(path)) {
                    Ok(e) => e,
                    Err(errs) => { for x in errs { eprintln!("{path}: {x}"); } std::process::exit(1); }
                };
                for mut e in entries {
                    if let Some(stamp) = &stamp {
                        if e.builds.is_empty() { e.builds.push(stamp.clone()); }
                    }
                    match by_id.get_mut(&e.id) {
                        Some(existing) => {
                            // Disposition: protected wins; other conflicts error.
                            if existing.disposition != e.disposition {
                                if e.disposition == debloat_mac::model::Disposition::Protected {
                                    existing.disposition = e.disposition;
                                } else if existing.disposition != debloat_mac::model::Disposition::Protected {
                                    conflicts += 1;
                                    eprintln!("conflicting disposition for {}: {:?} vs {:?}", e.id, existing.disposition, e.disposition);
                                }
                            }
                            // Enrich: adopt better (non-default) values.
                            if existing.purpose.is_none() && e.purpose.is_some() {
                                existing.purpose = e.purpose.clone();
                            }
                            if existing.mechanism.is_none() && e.mechanism.is_some() {
                                existing.mechanism = e.mechanism.clone();
                            }
                            if existing.necessity == debloat_mac::model::Necessity::Unknown
                                && e.necessity != debloat_mac::model::Necessity::Unknown {
                                existing.necessity = e.necessity;
                            }
                            if existing.control == debloat_mac::model::Control::Unknown
                                && e.control != debloat_mac::model::Control::Unknown {
                                existing.control = e.control;
                            }
                            if existing.qualification == debloat_mac::model::Qualification::Unverified
                                && e.qualification != debloat_mac::model::Qualification::Unverified {
                                existing.qualification = e.qualification;
                            }
                            for c in e.capabilities {
                                if !existing.capabilities.contains(&c) { existing.capabilities.push(c); }
                            }
                            for b in e.builds {
                                if !existing.builds.contains(&b) { existing.builds.push(b); }
                            }
                            // Evidence is preserved, not discarded: append
                            // distinct evidence to the provenance note.
                            if e.evidence.detail != existing.evidence.detail {
                                existing.evidence.detail.push_str(" | also: ");
                                existing.evidence.detail.push_str(&e.evidence.detail);
                            }
                            if e.qualified && !existing.qualified { existing.qualified = true; }
                        }
                        None => { by_id.insert(e.id.clone(), e); }
                    }
                }
            }
            if conflicts > 0 { eprintln!("{conflicts} unresolved disposition conflicts"); std::process::exit(1); }
            let mut merged: Vec<debloat_mac::catalog::CatalogEntry> = by_id.into_values().collect();
            merged.sort_by(|a, b| a.id.cmp(&b.id));
            // Serialize via the same JSON writer shape as data files.
            let mut out = String::from("[");
            for (i, e) in merged.iter().enumerate() {
                if i > 0 { out.push(','); }
                out.push_str(&format!(
                    "{{\"id\":{},\"disposition\":{},\"mechanism\":{},\"builds\":[{}],\"qualified\":{},\"provenance\":{},\"evidence\":{{\"kind\":{},\"source\":{},\"detail\":{}}},\"capabilities\":[{}],\"purpose\":{},\"necessity\":{},\"control\":{},\"qualification\":{}}}",
                    debloat_mac::json::json_escape(&e.id),
                    debloat_mac::json::json_escape(e.disposition.as_str()),
                    e.mechanism.as_deref().map(debloat_mac::json::json_escape).unwrap_or("null".into()),
                    e.builds.iter().map(|b| debloat_mac::json::json_escape(&b.0)).collect::<Vec<_>>().join(","),
                    e.qualified,
                    debloat_mac::json::json_escape(&e.provenance),
                    debloat_mac::json::json_escape(e.evidence.kind.as_str()),
                    debloat_mac::json::json_escape(&e.evidence.source),
                    debloat_mac::json::json_escape(&e.evidence.detail),
                    e.capabilities.iter().map(|c| debloat_mac::json::json_escape(c)).collect::<Vec<_>>().join(","),
                    e.purpose.as_deref().map(debloat_mac::json::json_escape).unwrap_or("null".into()),
                    debloat_mac::json::json_escape(e.necessity.as_str()),
                    debloat_mac::json::json_escape(e.control.as_str()),
                    debloat_mac::json::json_escape(e.qualification.as_str()),
                ));
            }
            out.push(']');
            println!("{out}");
        }
        "catalog-load" => {
            // Validate one or more data shards (tools/debloat-mac/catalog/*.json)
            // through the same fail-closed rules as in-code entries.
            let mut all: Vec<debloat_mac::catalog::CatalogEntry> = Vec::new();
            let mut bad = false;
            for path in &args[1..] {
                match debloat_mac::catalog::data::load_and_validate(&PathBuf::from(path)) {
                    Ok(entries) => { println!("{path}: ok ({} entries)", entries.len()); all.extend(entries); }
                    Err(errs) => {
                        bad = true;
                        for e in errs { eprintln!("{path}: {e}"); }
                    }
                }
            }
            let dup_errs = debloat_mac::catalog::validate(&all);
            if !dup_errs.is_empty() {
                bad = true;
                for e in dup_errs { eprintln!("merged catalog: {e}"); }
            }
            if bad { std::process::exit(1); }
            println!("catalog-load ok: {} total entries", all.len());
        }
        "apply" => {
            let (Some(atlas_path), Some(p)) = (args.get(1), args.get(2)) else { usage() };
            let Some(journal_path) = arg(&args, "--journal") else { eprintln!("--journal <file> required"); std::process::exit(2); };
            let Some(profile) = Profile::parse(p) else { eprintln!("bad profile {p}"); std::process::exit(2); };
            let mut atlas = load(atlas_path);
            if args.iter().any(|a| a == "--pilot") {
                // Pilot qualification is build-scoped; refuse if the atlas
                // build differs from the qualified build.
                let pilot = debloat_mac::catalog::pilot_entries();
                if !validate(&pilot).is_empty() {
                    eprintln!("pilot catalog invalid"); std::process::exit(1);
                }
                if !pilot.iter().all(|e| e.builds.contains(&atlas.build)) {
                    eprintln!("pilot qualification does not cover build {}", atlas.build.0);
                    std::process::exit(1);
                }
                apply(&pilot, &mut atlas.records);
            }
            // The capability plan is authoritative: only ids it selects
            // under this profile may become actions. build_plan then
            // re-checks disposition/mechanism/qualification per record.
            let cap = debloat_mac::planner::plan_capabilities(
                &atlas, profile, &[], args.iter().any(|a| a == "--experimental"));
            if cap.actions.is_empty() {
                eprintln!("apply: capability plan selected nothing ({} blocked, {} retained)",
                    cap.blocked.len(), cap.mandatory_retained.len());
                std::process::exit(1);
            }
            let selected: std::collections::HashSet<String> =
                cap.actions.iter().map(|a| a.id.clone()).collect();
            let records: Vec<_> = atlas.records.iter()
                .filter(|r| selected.contains(&r.id))
                .cloned().collect();
            let backend = debloat_mac::launchctl_backend::LaunchctlBackend;
            let domain = format!("gui/{}", uid());
            let (actions, refusals) = debloat_mac::transaction::build_plan(&records, &|_| domain.clone(), &backend);
            for r in &refusals { eprintln!("refused: {r}"); }
            if actions.is_empty() {
                eprintln!("apply: capability plan selected records but none are launchctl-disable actions");
                std::process::exit(1);
            }
            let mut journal = debloat_mac::transaction::Journal { actions: actions.clone(), applied: vec![], committed: false };
            let persist = |j: &debloat_mac::transaction::Journal| {
                if let Err(e) = std::fs::write(journal_path, j.to_json()) {
                    eprintln!("journal write failed: {e}");
                    std::process::exit(1);
                }
            };
            // Write journal BEFORE mutating, so an interruption is recoverable.
            persist(&journal);
            match debloat_mac::transaction::apply(&actions, &backend, &mut journal, &persist) {
                Ok(outcomes) => {
                    for o in &outcomes { println!("{o:?}"); }
                    let problems = debloat_mac::transaction::verify(&journal, &backend);
                    if problems.is_empty() {
                        println!("apply ok: {} action(s), verified", outcomes.len());
                    } else {
                        for pr in &problems { eprintln!("verify: {pr}"); }
                        std::process::exit(1);
                    }
                }
                Err((msg, rollback)) => {
                    eprintln!("apply failed: {msg}");
                    for o in &rollback { println!("rollback: {o:?}"); }
                    std::process::exit(1);
                }
            }
        }
        "restore" => {
            let Some(journal_path) = args.get(1) else { usage() };
            let text = std::fs::read_to_string(journal_path).unwrap_or_else(|e| { eprintln!("cannot read journal: {e}"); std::process::exit(1); });
            let journal = debloat_mac::transaction::Journal::from_json(&text).unwrap_or_else(|e| { eprintln!("bad journal: {e}"); std::process::exit(1); });
            let backend = debloat_mac::launchctl_backend::LaunchctlBackend;
            let outcomes = debloat_mac::transaction::restore(&journal, &backend);
            for o in &outcomes { println!("{o:?}"); }
            if debloat_mac::transaction::restore_all_ok(&outcomes) {
                println!("restore ok");
            } else {
                eprintln!("restore FAILED: some prior states were not restored");
                std::process::exit(1);
            }
        }
        "verify" => {
            let Some(journal_path) = args.get(1) else { usage() };
            let text = std::fs::read_to_string(journal_path).unwrap_or_else(|e| { eprintln!("cannot read journal: {e}"); std::process::exit(1); });
            let journal = debloat_mac::transaction::Journal::from_json(&text).unwrap_or_else(|e| { eprintln!("bad journal: {e}"); std::process::exit(1); });
            let backend = debloat_mac::launchctl_backend::LaunchctlBackend;
            let problems = debloat_mac::transaction::verify(&journal, &backend);
            if problems.is_empty() { println!("verify ok"); } else { for pr in &problems { eprintln!("verify: {pr}"); } std::process::exit(1); }
        }
        _ => usage(),
    }
}
