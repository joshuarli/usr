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
        "inventory" => {
            let root = arg(&args, "--root").unwrap_or_else(|| { eprintln!("--root required"); std::process::exit(2); });
            let domain = arg(&args, "--domain").unwrap_or("user");
            let build_s = arg(&args, "--build").unwrap_or("unknown-unknown");
            let build = BuildId(build_s.to_string());
            let (mut records, errors) = launchd::collect_dir(&PathBuf::from(root), domain, &build, "cli:inventory");
            // Catalog classification is opt-in via seed only; it never
            // upgrades an unknown record to suppressible.
            let seed = seed_entries();
            let errs = validate(&seed);
            if !errs.is_empty() {
                for e in &errs { eprintln!("catalog error: {e}"); }
                std::process::exit(1);
            }
            let warnings = apply(&seed, &mut records);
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
            let pl = plan(&atlas, profile);
            println!("profile={} build={} actions={} blocked={} retained={}", pl.profile.as_str(), pl.build, pl.actions.len(), pl.blocked.len(), pl.mandatory_retained.len());
            for a in &pl.actions { println!("  SUPPRESS {} via {} ({})", a.id, a.mechanism.as_deref().unwrap_or("-"), a.reason); }
            for b in &pl.blocked { println!("  BLOCKED {b}"); }
        }
        "coverage" => {
            let Some(atlas_path) = args.get(1) else { usage() };
            println!("{}", coverage(&load(atlas_path)));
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
        "apply" => {
            let (Some(atlas_path), Some(p)) = (args.get(1), args.get(2)) else { usage() };
            let Some(journal_path) = arg(&args, "--journal") else { eprintln!("--journal <file> required"); std::process::exit(2); };
            let Some(profile) = Profile::parse(p) else { eprintln!("bad profile {p}"); std::process::exit(2); };
            let _ = profile; // profile is advisory in MAC-6 pilot; dispositions govern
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
            let backend = debloat_mac::launchctl_backend::LaunchctlBackend;
            let domain = format!("gui/{}", uid());
            // Only records already classified suppressible+qualified+mechanism
            // can act; build_plan refuses everything else. The atlas from
            // `inventory` is unclassified, so in practice apply refuses
            // unless a catalog has qualified the records.
            let (actions, refusals) = debloat_mac::transaction::build_plan(&atlas.records, &|_| domain.clone(), &backend);
            for r in &refusals { eprintln!("refused: {r}"); }
            if actions.is_empty() {
                eprintln!("apply: nothing to do ({} refusals)", refusals.len());
                std::process::exit(1);
            }
            let mut journal = debloat_mac::transaction::Journal { actions: actions.clone(), applied: vec![], committed: false };
            // Write journal BEFORE mutating, so an interruption is recoverable.
            std::fs::write(journal_path, journal.to_json()).unwrap_or_else(|e| { eprintln!("cannot write journal: {e}"); std::process::exit(1); });
            match debloat_mac::transaction::apply(&actions, &backend, &mut journal) {
                Ok(outcomes) => {
                    std::fs::write(journal_path, journal.to_json()).ok();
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
                    std::fs::write(journal_path, journal.to_json()).ok();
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
            for o in debloat_mac::transaction::restore(&journal, &backend) { println!("{o:?}"); }
            println!("restore ok");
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
