//! usr-hook: native fast path for usr's per-tool-call agent hooks.
//!
//! `usr-hook COMPONENT [ARG...]` reads the hook event on stdin and either answers
//! it natively or runs the Python reference hook with the identical stdin bytes.
//! The process never exits 126 or 127 itself: the hook command treats those
//! statuses as "binary unusable" and runs the reference instead.

mod disk;
mod fallback;
mod guard;
mod input;
mod mail;
mod pyjson;
mod standards;

use std::io::Write;
use std::process::ExitCode;

use fallback::Reference;
use input::Input;

const MAIL_EVENTS: [&str; 3] = ["PostToolUse", "UserPromptSubmit", "Stop"];

pub enum Outcome {
    Exit { stdout: Vec<u8>, code: u8 },
    Fallback,
}

impl Outcome {
    pub fn silent() -> Self {
        Outcome::Exit { stdout: Vec::new(), code: 0 }
    }
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if matches!(args.as_slice(), [flag] if flag == "--version") {
        println!("usr-hook {}", env!("CARGO_PKG_VERSION"));
        return ExitCode::SUCCESS;
    }
    let mut input = Input::stdin();
    let (reference, outcome) = match args.as_slice() {
        [component] if component == "disk" => (Reference::Disk, disk::hook(&mut input)),
        [component] if component == "standards" => (Reference::Standards, standards::hook(&mut input)),
        [component] if component == "guard" => (Reference::Guard, guard::hook(&mut input)),
        [component, event] if component == "mail" && MAIL_EVENTS.contains(&event.as_str()) => {
            (Reference::Mail(event.clone()), mail::hook(&mut input, event))
        }
        _ => {
            eprintln!("usage: usr-hook disk|standards|guard|mail EVENT < event.json");
            return ExitCode::from(2);
        }
    };
    match outcome {
        Outcome::Exit { stdout, code } => {
            if !stdout.is_empty() {
                let mut out = std::io::stdout().lock();
                if out.write_all(&stdout).and_then(|()| out.flush()).is_err() {
                    return ExitCode::from(code);
                }
            }
            ExitCode::from(code)
        }
        Outcome::Fallback => fallback::run(reference, &mut input),
    }
}
