//! Native port of the Devin PreToolUse guard (dotfiles/base/.config/devin/hooks/pi-bridge-guard.py),
//! including its POSIX `shlex.shlex(punctuation_chars=...)` lexer, so every decision is native.
//! Only JSON that serde_json rejects runs the reference.

use serde_json::{Map, Value};

use crate::Outcome;
use crate::input::Input;

const BLOCK: &[u8] = b"{\"decision\": \"block\", \"reason\": \"Devin sessions delegate only through native run_subagent subagents; pi-subagent-bridge is banned by policy.\"}\n";
const NAME: &[u8] = b"pi-subagent-bridge";
const MCP_FIELDS: [&str; 5] = ["server", "server_name", "name", "tool", "tool_name"];
const COMMAND_FIELDS: [&str; 3] = ["command", "text_input", "bytes_input"];

/// Python `re.search(r"(?:^|__)pi[-_]subagent[-_]bridge(?:__|$)", text)`.
pub fn mcp_bridge(text: &str) -> bool {
    let bytes = text.as_bytes();
    if bytes.len() < NAME.len() {
        return false;
    }
    (0..=bytes.len() - NAME.len()).any(|at| {
        let end = at + NAME.len();
        let core = bytes[at..end].iter().zip(NAME).all(|(&have, &want)| have == want || (want == b'-' && have == b'_'));
        let before = at == 0 || bytes[..at].ends_with(b"__");
        let after = end == bytes.len() || bytes[end..].starts_with(b"__") || (end + 1 == bytes.len() && bytes[end] == b'\n');
        core && before && after
    })
}

const SEPARATORS: &str = ";|&()`\n";
const WHITESPACE: &str = " \t\r";
const SHELLS: [&str; 5] = ["sh", "bash", "zsh", "dash", "ash"];
const WRAPPERS: [&str; 12] = ["sudo", "doas", "env", "command", "exec", "nohup", "time", "nice", "ionice", "stdbuf", "xargs", "builtin"];
const KEYWORDS: [&str; 6] = ["if", "then", "do", "else", "!", "{"];

fn option_takes_value(wrapper: &str, option: &str) -> bool {
    let values: &[&str] = match wrapper {
        "sudo" => &["-u", "--user", "-g", "--group", "-C", "--close-from"],
        "doas" => &["-u", "-C"],
        "env" => &["-u", "--unset", "-C", "--chdir"],
        "nice" => &["-n", "--adjustment"],
        "ionice" => &["-c", "-n", "-p"],
        "stdbuf" => &["-i", "-o", "-e"],
        "xargs" => &["-I", "-n", "-P", "-s"],
        _ => &[],
    };
    values.contains(&option)
}

/// Python raised ValueError ("No closing quotation" or "No escaped character").
pub struct LexError;

/// Which commands a walk visits. `Reference` is the Python `check()` walk; `Invocations` visits only
/// commands the shell would run on their own: not pipe filters, `command -v` lookups or here-document bodies.
#[derive(Clone, Copy, PartialEq)]
pub enum Scope {
    Reference,
    Invocations,
}

/// What a command walk looks for: `hit` judges each command word (after wrappers, assignments and keywords)
/// together with the words that follow it in the same simple command.
pub struct Rule<'a, T> {
    pub hit: &'a dyn Fn(&str, &[String]) -> Option<T>,
    pub scope: Scope,
}

#[derive(Clone, Copy, PartialEq)]
enum State {
    Space,
    Word,
    Punctuation,
    Quote(char),
    Escape { from_double_quote: bool },
    Done,
}

/// `shlex.shlex(text, posix=True, punctuation_chars=SEPARATORS)` with
/// `whitespace = " \t\r"` and `whitespace_split = True`.
struct Lexer {
    chars: Vec<char>,
    position: usize,
    pushback: Option<char>,
    state: State,
}

impl Lexer {
    fn new(text: &str) -> Self {
        Lexer { chars: text.chars().collect(), position: 0, pushback: None, state: State::Space }
    }

    fn read(&mut self) -> Option<char> {
        if let Some(c) = self.pushback.take() {
            return Some(c);
        }
        let c = self.chars.get(self.position).copied();
        self.position += usize::from(c.is_some());
        c
    }

    fn skip_comment(&mut self) {
        while let Some(c) = self.chars.get(self.position) {
            self.position += 1;
            if *c == '\n' {
                break;
            }
        }
    }

    fn next_token(&mut self) -> Result<Option<String>, LexError> {
        let mut token = String::new();
        let mut quoted = false;
        loop {
            let next = self.read();
            match self.state {
                State::Done => {
                    token.clear();
                    break;
                }
                State::Space => match next {
                    None => {
                        self.state = State::Done;
                        break;
                    }
                    Some(c) if WHITESPACE.contains(c) => {
                        if !token.is_empty() || quoted {
                            break;
                        }
                    }
                    Some('#') => self.skip_comment(),
                    Some('\\') => self.state = State::Escape { from_double_quote: false },
                    Some(c) if SEPARATORS.contains(c) => {
                        token.push(c);
                        self.state = State::Punctuation;
                    }
                    Some(c @ ('\'' | '"')) => self.state = State::Quote(c),
                    Some(c) => {
                        token.push(c);
                        self.state = State::Word;
                    }
                },
                State::Quote(quote) => {
                    quoted = true;
                    match next {
                        None => return Err(LexError),
                        Some(c) if c == quote => self.state = State::Word,
                        Some('\\') if quote == '"' => self.state = State::Escape { from_double_quote: true },
                        Some(c) => token.push(c),
                    }
                }
                State::Escape { from_double_quote } => {
                    let Some(c) = next else { return Err(LexError) };
                    if from_double_quote && c != '\\' && c != '"' {
                        token.push('\\');
                    }
                    token.push(c);
                    self.state = if from_double_quote { State::Quote('"') } else { State::Word };
                }
                State::Word | State::Punctuation => match next {
                    None => {
                        self.state = State::Done;
                        break;
                    }
                    Some(c) if WHITESPACE.contains(c) => {
                        self.state = State::Space;
                        if !token.is_empty() || quoted {
                            break;
                        }
                    }
                    Some('#') => {
                        self.skip_comment();
                        self.state = State::Space;
                        if !token.is_empty() || quoted {
                            break;
                        }
                    }
                    Some(c) if self.state == State::Punctuation => {
                        if SEPARATORS.contains(c) {
                            token.push(c);
                        } else {
                            self.pushback = Some(c);
                            self.state = State::Space;
                            break;
                        }
                    }
                    Some(c @ ('\'' | '"')) => self.state = State::Quote(c),
                    Some('\\') => self.state = State::Escape { from_double_quote: false },
                    Some(c) if !SEPARATORS.contains(c) => token.push(c),
                    Some(c) => {
                        self.pushback = Some(c);
                        self.state = State::Space;
                        if !token.is_empty() || quoted {
                            break;
                        }
                    }
                },
            }
        }
        Ok(if token.is_empty() && !quoted { None } else { Some(token) })
    }
}

pub fn basename(word: &str) -> &str {
    word.rsplit_once('/').map_or(word, |(_, base)| base)
}

fn is_invocation(word: &str, _arguments: &[String]) -> Option<()> {
    (basename(word) == "pi-subagent-bridge").then_some(())
}

fn is_assignment(word: &str) -> bool {
    let mut chars = word.chars();
    if !chars.next().is_some_and(|c| c.is_ascii_alphabetic() || c == '_') {
        return false;
    }
    for c in chars {
        if c == '=' {
            return true;
        }
        if !(c.is_ascii_alphanumeric() || c == '_') {
            return false;
        }
    }
    false
}

fn is_command_flag(word: &str) -> bool {
    word.strip_prefix('-').is_some_and(|rest| rest.contains('c') && rest.chars().all(|c| c.is_ascii_alphabetic()))
}

/// `shlex.quote`.
fn quote(word: &str) -> String {
    const SAFE: &str = "%+,-./0123456789:=@ABCDEFGHIJKLMNOPQRSTUVWXYZ_abcdefghijklmnopqrstuvwxyz";
    if word.is_empty() {
        return "''".into();
    }
    if word.chars().all(|c| SAFE.contains(c)) {
        return word.into();
    }
    format!("'{}'", word.replace('\'', "'\"'\"'"))
}

fn is_lookup_flag(option: &str) -> bool {
    option.strip_prefix('-').is_some_and(|rest| !rest.starts_with('-') && rest.contains(['v', 'V']))
}

fn check_words<T>(words: &[String], depth: u32, rule: &Rule<T>) -> Result<Option<T>, LexError> {
    let mut i = 0;
    while i < words.len() {
        let word = words[i].as_str();
        let base = basename(word);
        if is_assignment(word) || KEYWORDS.contains(&word) {
            i += 1;
            continue;
        }
        if let Some(found) = (rule.hit)(word, &words[i + 1..]) {
            return Ok(Some(found));
        }
        if base == "eval" {
            return scan(&words[i + 1..].join(" "), depth + 1, rule);
        }
        if SHELLS.contains(&base) {
            for j in i + 1..words.len() {
                let argument = words[j].as_str();
                if is_command_flag(argument) {
                    return if j + 1 < words.len() { scan(&words[j + 1], depth + 1, rule) } else { Ok(None) };
                }
                if !argument.starts_with('-') {
                    return Ok((rule.hit)(argument, &words[j + 1..]));
                }
            }
            return Ok(None);
        }
        if !WRAPPERS.contains(&base) {
            return Ok(None);
        }
        i += 1;
        while i < words.len() && words[i].starts_with('-') {
            let option = words[i].as_str();
            i += 1;
            if option == "--" {
                break;
            }
            if rule.scope == Scope::Invocations && base == "command" && is_lookup_flag(option) {
                return Ok(None);
            }
            let exact_split = option == "-S" || option == "--split-string";
            if base == "env" && (exact_split || option.starts_with("-S") || option.starts_with("--split-string=")) {
                let split = if exact_split {
                    if i >= words.len() {
                        return Ok(None);
                    }
                    i += 1;
                    words[i - 1].clone()
                } else if let Some(rest) = option.strip_prefix("-S") {
                    rest.to_string()
                } else {
                    option.split_once('=').map_or("", |(_, value)| value).to_string()
                };
                let rest: Vec<String> = words[i..].iter().map(|w| quote(w)).collect();
                return scan(&format!("env {split} {}", rest.join(" ")), depth + 1, rule);
            }
            if option_takes_value(base, option) {
                i += 1;
            }
        }
    }
    Ok(None)
}

/// Whether the command after this separator token is the right side of a pipe, given whether the
/// previous command was and whether any words came since it began.
fn follows_pipe(separator: &str, previous: bool, had_words: bool) -> bool {
    let core: String = separator.chars().filter(|c| !"()`".contains(*c)).collect();
    if core.is_empty() {
        return previous;
    }
    let core = core.replace('\n', "");
    if core.is_empty() {
        return previous && !had_words;
    }
    core == "|" || core == "|&"
}

/// Removes here-document bodies and their delimiter lines, which the lexer would read as commands.
fn strip_heredoc_bodies(text: &str) -> String {
    let chars: Vec<char> = text.chars().collect();
    let mut out = String::with_capacity(text.len());
    let mut pending: Vec<(String, bool)> = Vec::new();
    let (mut single, mut double) = (false, false);
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if single {
            out.push(c);
            single = c != '\'';
            i += 1;
        } else if c == '\\' {
            out.push(c);
            out.extend(chars.get(i + 1));
            i += 2;
        } else if double {
            out.push(c);
            double = c != '"';
            i += 1;
        } else if c == '\'' || c == '"' {
            out.push(c);
            single = c == '\'';
            double = c == '"';
            i += 1;
        } else if c == '#' && out.chars().next_back().is_none_or(|p| p.is_whitespace() || SEPARATORS.contains(p)) {
            while i < chars.len() && chars[i] != '\n' {
                out.push(chars[i]);
                i += 1;
            }
        } else if c == '<' && chars.get(i + 1) == Some(&'<') && chars.get(i + 2) != Some(&'<') && i.checked_sub(1).map(|p| chars[p]) != Some('<') {
            let start = i;
            i += 2;
            let strip_tabs = chars.get(i) == Some(&'-');
            i += usize::from(strip_tabs);
            while chars.get(i).is_some_and(|c| *c == ' ' || *c == '\t') {
                i += 1;
            }
            let mut delimiter = String::new();
            let mut quote = None;
            while let Some(&d) = chars.get(i) {
                match quote {
                    Some(q) if d == q => quote = None,
                    Some(_) => delimiter.push(d),
                    None if d == '\'' || d == '"' => quote = Some(d),
                    None if d == '\\' => {
                        i += 1;
                        delimiter.extend(chars.get(i));
                    }
                    None if d.is_whitespace() || ";|&()<>".contains(d) => break,
                    None => delimiter.push(d),
                }
                i += 1;
            }
            out.extend(&chars[start..i.min(chars.len())]);
            if !delimiter.is_empty() {
                pending.push((delimiter, strip_tabs));
            }
        } else if c == '\n' && !pending.is_empty() {
            out.push('\n');
            i += 1;
            for (delimiter, strip_tabs) in pending.drain(..) {
                while i < chars.len() {
                    let end = chars[i..].iter().position(|c| *c == '\n').map_or(chars.len(), |n| i + n);
                    let line: String = chars[i..end].iter().collect();
                    i = (end + 1).min(chars.len());
                    if (if strip_tabs { line.trim_start_matches('\t') } else { line.as_str() }) == delimiter {
                        break;
                    }
                }
            }
        } else {
            out.push(c);
            i += 1;
        }
    }
    out
}

/// Walks every simple command of `command` the way the reference `check` does, returning what `rule.hit` found.
pub fn scan<T>(command: &str, depth: u32, rule: &Rule<T>) -> Result<Option<T>, LexError> {
    if depth > 4 {
        return Ok(None);
    }
    let stripped;
    let command = if rule.scope == Scope::Invocations {
        stripped = strip_heredoc_bodies(command);
        stripped.as_str()
    } else {
        command
    };
    let mut lexer = Lexer::new(command);
    let mut words: Vec<String> = Vec::new();
    let mut piped = false;
    while let Some(word) = lexer.next_token()? {
        if word.chars().all(|c| SEPARATORS.contains(c)) {
            if !(rule.scope == Scope::Invocations && piped) {
                if let Some(found) = check_words(&words, depth, rule)? {
                    return Ok(Some(found));
                }
            }
            piped = follows_pipe(&word, piped, !words.is_empty());
            words.clear();
        } else {
            words.push(word);
        }
    }
    if rule.scope == Scope::Invocations && piped {
        return Ok(None);
    }
    check_words(&words, depth, rule)
}

/// The reference `check(command, depth)`: true when any simple command invokes the bridge.
pub fn check(command: &str, depth: u32) -> Result<bool, LexError> {
    let rule = Rule { hit: &is_invocation, scope: Scope::Reference };
    Ok(scan(command, depth, &rule)?.is_some())
}

fn block() -> Outcome {
    Outcome::Exit { stdout: BLOCK.to_vec(), code: 0 }
}

fn decide(data: &Map<String, Value>) -> Outcome {
    let tool_input = match data.get("tool_input") {
        Some(value) if crate::pyjson::truthy(value) => value,
        _ => &Value::Object(Map::new()),
    };
    let tool_name = match data.get("tool_name") {
        None => "",
        Some(Value::String(name)) => name.as_str(),
        Some(_) => return Outcome::silent(),
    };
    if mcp_bridge(tool_name) {
        return block();
    }
    let Value::Object(fields) = tool_input else { return Outcome::silent() };
    if tool_name == "mcp_call_tool"
        && MCP_FIELDS.iter().any(|f| matches!(fields.get(*f), Some(Value::String(v)) if mcp_bridge(v)))
    {
        return block();
    }
    for field in COMMAND_FIELDS {
        if let Some(Value::String(value)) = fields.get(field) {
            match check(value, 0) {
                Ok(true) => return block(),
                Ok(false) => {}
                Err(LexError) => return Outcome::silent(),
            }
        }
    }
    Outcome::silent()
}

pub fn hook(input: &mut Input) -> Outcome {
    let Ok(raw) = input.read_all() else { return Outcome::Fallback };
    match serde_json::from_slice::<Value>(raw) {
        Ok(Value::Object(data)) => decide(&data),
        Ok(_) => Outcome::silent(),
        Err(_) => Outcome::Fallback,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mcp_names_follow_the_reference_regex() {
        for name in ["pi-subagent-bridge", "mcp__pi-subagent-bridge__run", "mcp__pi_subagent_bridge", "pi_subagent-bridge__x",
                     "pi-subagent-bridge\n"] {
            assert!(mcp_bridge(name), "{name:?}");
        }
        for name in ["", "xpi-subagent-bridge", "pi-subagent-bridgex", "_pi-subagent-bridge", "pi-subagent-bridge\n\n",
                     "agent-mail", "pi-subagent_bridgE"] {
            assert!(!mcp_bridge(name), "{name:?}");
        }
    }

    fn corpus() -> Vec<String> {
        const PIECES: [&str; 48] = [
            "pi-subagent-bridge", "pi-subagent-", "bridge", "/opt/bin/", "sh", "-c", "bash", "-lc", "-x", "env", "-S", "-S'",
            "--split-string=", "-u", "root", "sudo", "eval", "nohup", "command", "--", "FOO=1", "if", "then", "!", "{",
            "'", "\"", "\\", ";", "|", "&", "&&", "(", ")", "`", "\n", "#", " ", " ", " ", "\t", "\r", "x", "rg", "\u{e9}",
            "$", "''", "xargs -I",
        ];
        let mut seed: u64 = 0x5eed;
        let mut next = move |bound: usize| {
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            (seed >> 33) as usize % bound
        };
        (0..30000).map(|_| (0..1 + next(14)).map(|_| PIECES[next(PIECES.len())]).collect()).collect()
    }

    #[test]
    fn lexer_and_checker_match_the_python_reference() {
        let guard = concat!(env!("CARGO_MANIFEST_DIR"), "/../../dotfiles/base/.config/devin/hooks/pi-bridge-guard.py");
        let script = "import importlib.util, json, sys\n\
            spec = importlib.util.spec_from_file_location('guard', sys.argv[1])\n\
            guard = importlib.util.module_from_spec(spec); spec.loader.exec_module(guard)\n\
            def run(command):\n    try:\n        return guard.check(command)\n    except ValueError:\n        return None\n\
            print(json.dumps([run(c) for c in json.load(sys.stdin)]))\n";
        let commands = corpus();
        let mut child = std::process::Command::new("python3").args(["-I", "-c", script, guard])
            .stdin(std::process::Stdio::piped()).stdout(std::process::Stdio::piped()).spawn().expect("python3");
        let payload = serde_json::to_vec(&commands).unwrap();
        let mut stdin = child.stdin.take().unwrap();
        let writer = std::thread::spawn(move || std::io::Write::write_all(&mut stdin, &payload).unwrap());
        let output = child.wait_with_output().unwrap();
        writer.join().unwrap();
        assert!(output.status.success());
        let expected: Vec<Option<bool>> = serde_json::from_slice(&output.stdout).unwrap();
        let (mut blocked, mut errors) = (0, 0);
        for (command, want) in commands.iter().zip(expected) {
            let have = check(command, 0).ok();
            assert_eq!(have, want, "{command:?}");
            blocked += usize::from(have == Some(true));
            errors += usize::from(have.is_none());
        }
        assert!(blocked > 300 && errors > 300, "corpus exercises too few blocks ({blocked}) or lexer errors ({errors})");
    }

    #[test]
    fn a_raw_substring_gate_would_miss_a_block() {
        let command = "pi-subagent-\"bridge\" status";
        assert!(!command.contains("pi-subagent-bridge"));
        assert!(matches!(check(command, 0), Ok(true)));
    }
}
