//! usr-hook: native fast path for usr's per-tool-call agent hooks.
//!
//! `usr-hook COMPONENT [ARG...]` reads the hook event on stdin and either answers
//! it natively or runs the reference hook with the identical stdin bytes.

mod disk;
mod fallback;
mod guard;
mod input;
mod mail;
mod pyjson;
mod reference;
mod resource;
mod shellrule;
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
    if matches!(args.as_slice(), [component] if component == "shellrule") {
        return emit(&shellrule::hook(&mut input), 0);
    }
    if matches!(args.as_slice(), [component] if component == "resource") {
        resource::hook(&mut input);
        return ExitCode::SUCCESS;
    }
    if let [command, worker] = args.as_slice()
        && command == "lane"
        && let Ok(worker) = worker.parse()
    {
        resource::lane(worker);
        return ExitCode::SUCCESS;
    }
    if let [command, option, host] = args.as_slice()
        && command == "lane"
        && option == "--from"
    {
        resource::lane_on(host, &mut input);
        return ExitCode::SUCCESS;
    }
    let reference = match args.as_slice() {
        [component] if component == "disk" => Reference::Disk,
        [component] if component == "standards" => Reference::Standards,
        [component] if component == "guard" => Reference::Guard,
        [component, event] if component == "mail" && MAIL_EVENTS.contains(&event.as_str()) => Reference::Mail(event.clone()),
        _ => {
            eprintln!("usage: usr-hook disk|standards|guard|shellrule|resource|mail EVENT < event.json\n       usr-hook lane PID\n       usr-hook lane --from HOST < warnings.json");
            return ExitCode::from(2);
        }
    };
    if !reference::current(&reference) {
        return fallback::run(reference, &mut input);
    }
    let outcome = match &reference {
        Reference::Disk => disk::hook(&mut input),
        Reference::Standards => standards::hook(&mut input),
        Reference::Guard => guard::hook(&mut input),
        Reference::Mail(event) => mail::hook(&mut input, event),
    };
    match outcome {
        Outcome::Exit { stdout, code } => emit(&stdout, code),
        Outcome::Fallback => fallback::run(reference, &mut input),
    }
}

fn emit(stdout: &[u8], code: u8) -> ExitCode {
    if !stdout.is_empty() {
        let mut out = std::io::stdout().lock();
        let _ = out.write_all(stdout).and_then(|()| out.flush());
    }
    ExitCode::from(code)
}
