//! The shell-command rule for Claude Code and Codex PreToolUse: a Bash command whose first command
//! word is grep, egrep, fgrep, find or jq is denied with the replacement named, and so is `pkill`
//! with `-f` or `--full`, which spkill replaces. Pipe filters (`... | grep -c x`), words inside
//! quotes and arguments of other tools are allowed.
//! There is no Python reference; input that is not a Bash command event is allowed.

use serde_json::{Value, json};

use crate::guard::{LexError, Rule, Scope, basename, scan};
use crate::input::Input;

const REPLACEMENTS: [(&str, &str); 5] = [("grep", "rg"), ("egrep", "rg"), ("fgrep", "rg"), ("find", "fd"), ("jq", "jaq")];
const PKILL_VALUE_OPTIONS: &str = "FGPUgtu";

#[derive(Clone, Copy, Debug, PartialEq)]
enum Denial {
    Replaced { name: &'static str, instead: &'static str },
    FullCommandLineKill,
}

fn is_signal(cluster: &str) -> bool {
    let digits = !cluster.is_empty() && cluster.chars().all(|c| c.is_ascii_digit());
    let named = cluster.len() > 1 && cluster.chars().all(|c| c.is_ascii_uppercase() || c.is_ascii_digit());
    digits || named
}

fn kills_by_full_command_line(arguments: &[String]) -> bool {
    for argument in arguments {
        if argument == "--" {
            return false;
        }
        if argument == "-" || !argument.starts_with('-') {
            continue;
        }
        if let Some(long) = argument.strip_prefix("--") {
            if long == "full" {
                return true;
            }
            continue;
        }
        let cluster = &argument[1..];
        if is_signal(cluster) {
            continue;
        }
        for option in cluster.chars() {
            if option == 'f' {
                return true;
            }
            if PKILL_VALUE_OPTIONS.contains(option) {
                break;
            }
        }
    }
    false
}

fn denial(word: &str, arguments: &[String]) -> Option<Denial> {
    let base = basename(word);
    if base == "pkill" && kills_by_full_command_line(arguments) {
        return Some(Denial::FullCommandLineKill);
    }
    REPLACEMENTS.iter().find(|(name, _)| *name == base).map(|&(name, instead)| Denial::Replaced { name, instead })
}

fn reason(denial: Denial) -> String {
    match denial {
        Denial::Replaced { name, instead } => format!(
            "Use {instead} instead of {name}: a command that starts with grep, egrep, fgrep, find or jq is rejected (use rg, fd and jaq). \
             A pipe filter such as `cmd | {name} ...` is allowed."
        ),
        Denial::FullCommandLineKill => "Use spkill PATTERN instead of pkill -f: pkill -f signals every process whose command line \
             contains the pattern, including the shell running it and other sessions' processes. spkill matches the same way but \
             signals only your own processes, never itself or its ancestors (spkill --list previews the matches)."
            .to_string(),
    }
}

fn deny(denial: Denial) -> Vec<u8> {
    let output = json!({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "deny",
        "permissionDecisionReason": reason(denial),
    }});
    let mut stdout = serde_json::to_vec(&output).unwrap_or_default();
    stdout.push(b'\n');
    stdout
}

fn decide(data: &Value) -> Vec<u8> {
    let tool = data.get("tool_name").and_then(Value::as_str);
    let command = data.get("tool_input").and_then(|input| input.get("command")).and_then(Value::as_str);
    let (Some("Bash"), Some(command)) = (tool, command) else { return Vec::new() };
    let rule = Rule { hit: &denial, scope: Scope::Invocations };
    match scan(command, 0, &rule) {
        Ok(Some(found)) => deny(found),
        Ok(None) | Err(LexError) => Vec::new(),
    }
}

pub fn hook(input: &mut Input) -> Vec<u8> {
    let Ok(raw) = input.read_all() else { return Vec::new() };
    match serde_json::from_slice::<Value>(raw) {
        Ok(data) => decide(&data),
        Err(_) => Vec::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn verdict(command: &str) -> Option<String> {
        let event = json!({"tool_name": "Bash", "tool_input": {"command": command}});
        let stdout = decide(&event);
        if stdout.is_empty() {
            return None;
        }
        let output: Value = serde_json::from_slice(&stdout).unwrap();
        let hook = &output["hookSpecificOutput"];
        assert_eq!(hook["hookEventName"], "PreToolUse");
        assert_eq!(hook["permissionDecision"], "deny");
        Some(hook["permissionDecisionReason"].as_str().unwrap().to_string())
    }

    #[test]
    fn a_first_command_word_is_denied_with_its_replacement() {
        let rejected = [
            ("grep foo file", "Use rg instead of grep"),
            ("egrep -n 'a|b' file", "Use rg instead of egrep"),
            ("fgrep -x a file", "Use rg instead of fgrep"),
            ("find . -name '*.rs'", "Use fd instead of find"),
            ("jq .a file.json", "Use jaq instead of jq"),
            ("/usr/bin/grep foo file", "Use rg instead of grep"),
            ("cd x && grep foo file", "Use rg instead of grep"),
            ("cd x; find .", "Use fd instead of find"),
            ("make test || jq .", "Use jaq instead of jq"),
            ("ls\ngrep foo file", "Use rg instead of grep"),
            ("FOO=1 BAR=2 grep foo file", "Use rg instead of grep"),
            ("sudo -u root find /etc", "Use fd instead of find"),
            ("env -i grep foo", "Use rg instead of grep"),
            ("nohup time find . &", "Use fd instead of find"),
            ("sh -c 'grep foo file'", "Use rg instead of grep"),
            ("bash -lc \"cd x && find .\"", "Use fd instead of find"),
            ("eval grep foo file", "Use rg instead of grep"),
            ("env -S 'jq .' file", "Use jaq instead of jq"),
            ("if grep -q foo file; then echo yes; fi", "Use rg instead of grep"),
            ("for f in *; do find $f; done", "Use fd instead of find"),
            ("(cd x && grep foo file)", "Use rg instead of grep"),
            ("echo $(grep foo file)", "Use rg instead of grep"),
            ("echo done; cat <<EOF\nbody\nEOF\ngrep foo file", "Use rg instead of grep"),
            ("echo a | cat; grep foo file", "Use rg instead of grep"),
            ("echo a | cat && jq . file", "Use jaq instead of jq"),
            ("grep foo file | wc -l", "Use rg instead of grep"),
            ("grep foo file; echo 'unterminated", "Use rg instead of grep"),
        ];
        for (command, reason) in rejected {
            let found = verdict(command).unwrap_or_else(|| panic!("{command:?} was allowed"));
            assert!(found.starts_with(reason), "{command:?}: {found}");
        }
    }

    #[test]
    fn pipe_filters_arguments_quotes_and_subcommands_are_allowed() {
        let allowed = [
            "git log | grep -c fix",
            "curl -s url | jq .",
            "cat file | head -3 | grep x | wc -l",
            "make |& grep error",
            "cat file |\n  grep x",
            "cat file | sudo grep x",
            "cat file | (grep x)",
            "cd x && ls | find . -name a",
            "rg grep docs",
            "rg -n 'find|jq' docs",
            "git grep foo",
            "git -C x grep foo",
            "gh repo find x",
            "docker run --rm busybox find /",
            "npm find-dupes",
            "fd find",
            "echo grep",
            "echo \"find . -name a\"",
            "echo 'jq .'",
            "printf '%s\\n' \"grep foo\"",
            "cat <<EOF\ngrep foo\nfind .\nEOF",
            "cat <<-'EOF' > notes.txt\n\tjq . file\n\tEOF\necho ok",
            "git commit -m \"$(cat <<'EOF'\nfix: grep the log\nEOF\n)\"",
            "command -v grep",
            "command -V find",
            "which jq",
            "type grep",
            "ls # grep foo",
            "echo 'unterminated grep",
            "ls",
            "",
        ];
        for command in allowed {
            assert_eq!(verdict(command), None, "{command:?}");
        }
    }

    #[test]
    fn pkill_matching_full_command_lines_is_denied_in_favor_of_spkill() {
        let rejected = [
            "pkill -f 'qemu-system.*stats'",
            "pkill --full server",
            "pkill -9 -f server",
            "pkill -KILL -f server",
            "pkill -SIGTERM -f server",
            "pkill -fl server",
            "pkill -lf server",
            "pkill -x -f server",
            "pkill -u josh -f server",
            "pkill --signal KILL --full server",
            "pkill --signal=KILL -f server",
            "/usr/bin/pkill -f server",
            "cd x && pkill -f server",
            "sleep 1; sudo pkill -f server",
            "sh -c 'pkill -f server'",
            "nohup pkill -f server &",
            "pkill server -f",
            "pkill -q 15 -f server",
            "pkill -q -f server",
        ];
        for command in rejected {
            let found = verdict(command).unwrap_or_else(|| panic!("{command:?} was allowed"));
            assert!(found.starts_with("Use spkill PATTERN instead of pkill -f"), "{command:?}: {found}");
        }
    }

    #[test]
    fn pkill_without_full_matching_and_spkill_are_allowed() {
        let allowed = [
            "pkill server",
            "pkill -x server",
            "pkill -9 server",
            "pkill -HUP server",
            "pkill -u josh server",
            "pkill -F server.pid",
            "pkill -U fred server",
            "pkill -G staff -x server",
            "pkill -- -f",
            "pkill -ufred server",
            "pkill -Ffile.pid",
            "pkill --signal KILL server",
            "pgrep -f server",
            "spkill server",
            "spkill --list 'soak --sessions 8'",
            "echo 'pkill -f server'",
            "rg 'pkill -f' docs",
            "ps ax | pkill -f server",
        ];
        for command in allowed {
            assert_eq!(verdict(command), None, "{command:?}");
        }
    }

    #[test]
    fn events_that_are_not_bash_commands_are_allowed() {
        for event in [
            json!({"tool_name": "Edit", "tool_input": {"command": "grep foo"}}),
            json!({"tool_name": "Bash", "tool_input": {"command": ["grep", "foo"]}}),
            json!({"tool_name": "Bash", "tool_input": "grep foo"}),
            json!({"tool_name": "Bash"}),
            json!([]),
        ] {
            assert!(decide(&event).is_empty(), "{event}");
        }
    }
}
