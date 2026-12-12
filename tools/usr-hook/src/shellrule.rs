//! The shell-command rule for Claude Code and Codex PreToolUse: a Bash command whose first command
//! word is grep, egrep, fgrep, find or jq is denied with the replacement named. Pipe filters
//! (`... | grep -c x`), words inside quotes and arguments of other tools are allowed.
//! There is no Python reference; input that is not a Bash command event is allowed.

use serde_json::{Value, json};

use crate::guard::{LexError, Rule, Scope, basename, scan};
use crate::input::Input;

const REPLACEMENTS: [(&str, &str); 5] = [("grep", "rg"), ("egrep", "rg"), ("fgrep", "rg"), ("find", "fd"), ("jq", "jaq")];

fn replacement(word: &str) -> Option<(&'static str, &'static str)> {
    let base = basename(word);
    REPLACEMENTS.iter().find(|(name, _)| *name == base).copied()
}

fn reason(name: &str, instead: &str) -> String {
    format!(
        "Use {instead} instead of {name}: a command that starts with grep, egrep, fgrep, find or jq is rejected (use rg, fd and jaq). \
         A pipe filter such as `cmd | {name} ...` is allowed."
    )
}

fn deny(name: &str, instead: &str) -> Vec<u8> {
    let output = json!({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "deny",
        "permissionDecisionReason": reason(name, instead),
    }});
    let mut stdout = serde_json::to_vec(&output).unwrap_or_default();
    stdout.push(b'\n');
    stdout
}

fn decide(data: &Value) -> Vec<u8> {
    let tool = data.get("tool_name").and_then(Value::as_str);
    let command = data.get("tool_input").and_then(|input| input.get("command")).and_then(Value::as_str);
    let (Some("Bash"), Some(command)) = (tool, command) else { return Vec::new() };
    let rule = Rule { hit: &replacement, scope: Scope::Invocations };
    match scan(command, 0, &rule) {
        Ok(Some((name, instead))) => deny(name, instead),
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
