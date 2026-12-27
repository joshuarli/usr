//! Real `launchctl` backend for MAC-6 transactions.
//! All mutations go through `Backend` — no direct system calls elsewhere.
//! Domain format: "gui/<uid>" or "system". `launchctl disable|enable`
//! writes the domain override; `print-disabled` reads it back.

use crate::transaction::{parse_print_disabled, Backend, PriorState};
use std::collections::BTreeMap;
use std::process::Command;

pub struct LaunchctlBackend;

fn run(args: &[&str]) -> Result<String, String> {
    let out = Command::new("launchctl")
        .args(args)
        .output()
        .map_err(|e| format!("launchctl {args:?}: {e}"))?;
    if out.status.success() {
        Ok(String::from_utf8_lossy(&out.stdout).into_owned())
    } else {
        Err(format!(
            "launchctl {} exited {}: {}",
            args.join(" "),
            out.status,
            String::from_utf8_lossy(&out.stderr).trim()
        ))
    }
}

fn current_map(domain: &str) -> Result<BTreeMap<String, PriorState>, String> {
    let text = run(&["print-disabled", domain])?;
    Ok(parse_print_disabled(&text))
}

impl Backend for LaunchctlBackend {
    fn prior_state(&self, domain: &str, label: &str) -> Result<PriorState, String> {
        Ok(current_map(domain)?.get(label).copied().unwrap_or(PriorState::Absent))
    }
    fn disable(&self, domain: &str, label: &str) -> Result<(), String> {
        run(&["disable", &format!("{domain}/{label}")]).map(|_| ())
    }
    fn enable(&self, domain: &str, label: &str) -> Result<(), String> {
        run(&["enable", &format!("{domain}/{label}")]).map(|_| ())
    }
    fn current_state(&self, domain: &str, label: &str) -> Result<PriorState, String> {
        Ok(current_map(domain)?.get(label).copied().unwrap_or(PriorState::Absent))
    }
}
