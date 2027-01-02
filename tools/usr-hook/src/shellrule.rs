//! The shell-command rule for the PreToolUse hooks of Claude Code, Codex, Devin, FX and the Pi
//! extension: a shell command whose first command word is egrep, fgrep or jq is denied
//! with the replacement named; so are `pkill` with `-f` or `--full`, which spkill replaces, and
//! in-place file edits through `sed -i`, `perl -i` or a Python string replace that writes a file,
//! which the harness's edit tool replaces. `grep` and `find` are allowed because the PATH shims
//! translate them to rg and fd. `yes` is denied outright: it spins a core until killed and
//! outlives the shell that started it. Google Chrome and Chrome for Testing are denied in favor of the
//! Helium that `agent-helium` runs, and so is any command text that holds the path of a Google Chrome executable.
//! Otherwise pipe filters (`... | grep -c x`), words inside quotes and arguments of other tools are
//! allowed.
//! FX runs commands in /bin/zsh without the darwin shim, so an allowed FX `run` comes back with its
//! command wrapped to execute under zsh's sh emulation. FX shows the model the wrapped command, and the
//! model copies it into later calls, so a wrapped command is unwrapped before it is judged and wrapped.
//! There is no Python reference; input that is not a shell command event is allowed.

use serde_json::{Map, Value, json};

use crate::guard::{LexError, Rule, Scope, basename, scan};
use crate::input::Input;

const REPLACEMENTS: [(&str, &str); 3] = [("egrep", "rg"), ("fgrep", "rg"), ("jq", "jaq")];
const PKILL_VALUE_OPTIONS: &str = "FGPUgtu";
const SED_VALUE_OPTIONS: &str = "efl";
const PERL_VALUE_OPTIONS: &str = "eEIMmxlCdDF0";
const CHROME_EXECUTABLE: &str = "/Contents/MacOS/Google Chrome";
const SHELL_TOOLS: [&str; 4] = ["Bash", "bash", "shell", "exec"];
const COMMAND_FIELDS: [&str; 2] = ["command", "cmd"];
const FX_SHELL_TOOL: &str = "shell";
const DEVIN_SHELL_TOOL: &str = "exec";
const EMULATION_PREFIX: &str = "__usr_agent_cmd=";
const EMULATION_SUFFIX: &str = "; if [ -n \"${ZSH_VERSION-}\" ]; then emulate sh -c \"unset __usr_agent_cmd; $__usr_agent_cmd\"; \
     else eval \"unset __usr_agent_cmd; $__usr_agent_cmd\"; fi";

#[derive(Clone, Copy, Debug, PartialEq)]
enum Denial {
    Replaced { name: &'static str, instead: &'static str },
    FullCommandLineKill,
    InPlaceEdit { name: &'static str },
    Yes,
    GoogleChrome,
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

fn edits_in_place(arguments: &[String], value_options: &str) -> bool {
    let mut skip_value = false;
    for argument in arguments {
        if skip_value {
            skip_value = false;
            continue;
        }
        if argument == "--" {
            return false;
        }
        if argument == "--in-place" || argument.starts_with("--in-place=") {
            return true;
        }
        if argument.starts_with("--") || !argument.starts_with('-') || argument == "-" {
            continue;
        }
        let cluster = &argument[1..];
        for (index, option) in cluster.char_indices() {
            if option == 'i' {
                return true;
            }
            if value_options.contains(option) {
                skip_value = index + option.len_utf8() == cluster.len();
                break;
            }
        }
    }
    false
}

fn installs_chrome(base: &str, arguments: &[String]) -> bool {
    let downloads = |word: &str| matches!(basename(word).split('@').next(), Some("playwright" | "agent-browser"));
    let installs = downloads(base) && arguments.first().is_some_and(|word| word == "install")
        || arguments.windows(2).any(|pair| downloads(&pair[0]) && pair[1] == "install");
    installs && !arguments.iter().any(|word| matches!(word.as_str(), "firefox" | "webkit"))
}

fn runs_google_chrome(base: &str, arguments: &[String]) -> bool {
    match base {
        "chrome-headless-shell" => true,
        "open" => arguments.iter().any(|argument| argument.contains("Google Chrome")),
        "playwright" | "agent-browser" | "npx" | "npm" | "pnpm" | "yarn" | "bun" | "bunx" => installs_chrome(base, arguments),
        _ => base.starts_with("google-chrome") || base.starts_with("Google Chrome"),
    }
}

fn denial(word: &str, arguments: &[String]) -> Option<Denial> {
    let base = basename(word);
    if runs_google_chrome(base, arguments) {
        return Some(Denial::GoogleChrome);
    }
    if base == "yes" {
        return Some(Denial::Yes);
    }
    if base == "pkill" && kills_by_full_command_line(arguments) {
        return Some(Denial::FullCommandLineKill);
    }
    if base == "sed" && edits_in_place(arguments, SED_VALUE_OPTIONS) {
        return Some(Denial::InPlaceEdit { name: "sed -i" });
    }
    if base == "perl" && edits_in_place(arguments, PERL_VALUE_OPTIONS) {
        return Some(Denial::InPlaceEdit { name: "perl -i" });
    }
    REPLACEMENTS.iter().find(|(name, _)| *name == base).map(|&(name, instead)| Denial::Replaced { name, instead })
}

fn reason(denial: Denial) -> String {
    match denial {
        Denial::Replaced { name, instead } => format!(
            "Use {instead} instead of {name}: a command that starts with egrep, fgrep or jq is rejected (use rg and jaq). \
             A pipe filter such as `cmd | {name} ...` is allowed."
        ),
        Denial::InPlaceEdit { name } => format!(
            "Use your edit tool (Edit, apply_patch or edit_file) instead of {name}: an in-place rewrite succeeds even when \
             its pattern matches nothing, while the edit tool fails on a missing or ambiguous match. For a rename across \
             files use fastermod."
        ),
        Denial::Yes => "Use printf 'y\\n' instead of yes: yes is banned because it spins a CPU core until something kills it, \
             and a backgrounded or orphaned yes keeps running after the command that started it. Pipe a fixed answer such as \
             `printf 'y\\n' | cmd` or use the tool's non-interactive flag. Do not generate artificial CPU load on shared hosts."
            .to_string(),
        Denial::GoogleChrome => "Use the agent Helium over CDP at http://127.0.0.1:9222 instead of Google Chrome: installing, \
             launching or targeting Google Chrome or Chrome for Testing (Playwright's cached browsers included) is banned. \
             If nothing answers there, run `agent-helium` in the background: on macOS it starts a headless Helium on that port \
             with its own profile. Never start or attach to the user's everyday browser (`helium`), and never launch a visible \
             one: it takes the user's focus. Other agents share the agent Helium: open your own tabs and leave the others alone."
            .to_string(),
        Denial::FullCommandLineKill => "Use spkill PATTERN instead of pkill -f: pkill -f signals every process whose command line \
             contains the pattern, including the shell running it and other sessions' processes. spkill matches the same way but \
             signals only your own processes, never itself or its ancestors (spkill --list previews the matches)."
            .to_string(),
    }
}

fn deny(tool: &str, denial: Denial) -> Vec<u8> {
    let output = if tool == DEVIN_SHELL_TOOL {
        json!({"decision": "block", "reason": reason(denial)})
    } else {
        json!({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "deny",
        "permissionDecisionReason": reason(denial),
    }})
    };
    let mut stdout = serde_json::to_vec(&output).unwrap_or_default();
    stdout.push(b'\n');
    stdout
}

fn is_python(word: &str, _arguments: &[String]) -> Option<()> {
    basename(word).starts_with("python").then_some(())
}

fn python_string_edit(command: &str) -> Option<Denial> {
    let writes = command.contains(".write(") || command.contains("write_text(");
    if !(command.contains(".replace(") && writes) {
        return None;
    }
    let rule = Rule { hit: &is_python, scope: Scope::Invocations };
    match scan(command, 0, &rule) {
        Ok(Some(())) => Some(Denial::InPlaceEdit { name: "a Python string replace" }),
        Ok(None) | Err(LexError) => None,
    }
}

fn names_chrome_executable(command: &str) -> Option<Denial> {
    command.replace('\\', "").contains(CHROME_EXECUTABLE).then_some(Denial::GoogleChrome)
}

fn single_quoted(text: &str) -> String {
    format!("'{}'", text.replace('\'', "'\\''"))
}

fn sh_emulated(command: &str) -> String {
    format!("{EMULATION_PREFIX}{}{EMULATION_SUFFIX}", single_quoted(command))
}

fn unwrapped_once(command: &str) -> Option<String> {
    let quoted = command.trim().strip_prefix(EMULATION_PREFIX)?.strip_suffix(EMULATION_SUFFIX)?;
    let inner = quoted.strip_prefix('\'')?.strip_suffix('\'')?.replace("'\\''", "'");
    (single_quoted(&inner) == quoted).then_some(inner)
}

fn without_emulation(command: &str) -> String {
    let mut command = command.to_string();
    while let Some(inner) = unwrapped_once(&command) {
        command = inner;
    }
    command
}

fn rewrite(input: &Map<String, Value>, field: &str, command: &str) -> Vec<u8> {
    let mut updated = input.clone();
    updated.insert(field.to_string(), Value::String(sh_emulated(command)));
    let output = json!({"hookSpecificOutput": {"hookEventName": "PreToolUse", "updatedInput": updated}});
    let mut stdout = serde_json::to_vec(&output).unwrap_or_default();
    stdout.push(b'\n');
    stdout
}

fn decide(data: &Value) -> Vec<u8> {
    let Some(tool) = data.get("tool_name").and_then(Value::as_str) else { return Vec::new() };
    if !SHELL_TOOLS.contains(&tool) {
        return Vec::new();
    }
    let Some(input) = data.get("tool_input").and_then(Value::as_object) else { return Vec::new() };
    let Some((field, command)) =
        COMMAND_FIELDS.iter().find_map(|field| input.get(*field).and_then(Value::as_str).map(|command| (*field, command)))
    else {
        return Vec::new();
    };
    let command = &without_emulation(command);
    let rule = Rule { hit: &denial, scope: Scope::Invocations };
    if let Ok(Some(found)) = scan(command, 0, &rule) {
        return deny(tool, found);
    }
    if let Some(found) = python_string_edit(command).or_else(|| names_chrome_executable(command)) {
        return deny(tool, found);
    }
    let fx_run = tool == FX_SHELL_TOOL && input.get("action").and_then(Value::as_str) == Some("run");
    if fx_run && !command.trim().is_empty() { rewrite(input, field, command) } else { Vec::new() }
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
            ("egrep -n 'a|b' file", "Use rg instead of egrep"),
            ("fgrep -x a file", "Use rg instead of fgrep"),
            ("jq .a file.json", "Use jaq instead of jq"),
            ("/usr/bin/egrep foo file", "Use rg instead of egrep"),
            ("cd x && egrep foo file", "Use rg instead of egrep"),
            ("cd x; fgrep foo file", "Use rg instead of fgrep"),
            ("make test || jq .", "Use jaq instead of jq"),
            ("ls\njq .a file.json", "Use jaq instead of jq"),
            ("FOO=1 BAR=2 egrep foo file", "Use rg instead of egrep"),
            ("sudo -u root fgrep foo /etc", "Use rg instead of fgrep"),
            ("env -i egrep foo", "Use rg instead of egrep"),
            ("nohup time jq . &", "Use jaq instead of jq"),
            ("sh -c 'egrep foo file'", "Use rg instead of egrep"),
            ("bash -lc \"cd x && fgrep foo file\"", "Use rg instead of fgrep"),
            ("eval jq . file.json", "Use jaq instead of jq"),
            ("env -S 'jq .' file", "Use jaq instead of jq"),
            ("if egrep -q foo file; then echo yes; fi", "Use rg instead of egrep"),
            ("for f in *; do jq . \"$f\"; done", "Use jaq instead of jq"),
            ("(cd x && egrep foo file)", "Use rg instead of egrep"),
            ("echo $(jq . file.json)", "Use jaq instead of jq"),
            ("echo done; cat <<EOF\nbody\nEOF\njq . file.json", "Use jaq instead of jq"),
            ("echo a | cat; egrep foo file", "Use rg instead of egrep"),
            ("echo a | cat && jq . file.json", "Use jaq instead of jq"),
            ("jq . file.json | wc -l", "Use jaq instead of jq"),
            ("jq . file.json; echo 'unterminated", "Use jaq instead of jq"),
        ];
        for (command, reason) in rejected {
            let found = verdict(command).unwrap_or_else(|| panic!("{command:?} was allowed"));
            assert!(found.starts_with(reason), "{command:?}: {found}");
        }
    }

    #[test]
    fn grep_and_find_first_command_words_are_allowed() {
        let allowed = [
            "grep foo file",
            "grep -rn TODO src",
            "grep foo file | wc -l",
            "/usr/bin/grep foo file",
            "cd x && grep foo file",
            "ls\ngrep foo file",
            "FOO=1 BAR=2 grep foo file",
            "sudo -u root find /etc",
            "env -i grep foo",
            "nohup time find . &",
            "sh -c 'grep foo file'",
            "bash -lc \"cd x && find .\"",
            "eval grep foo file",
            "if grep -q foo file; then echo yes; fi",
            "for f in *; do find \"$f\"; done",
            "(cd x && grep foo file)",
            "echo $(grep foo file)",
            "echo done; cat <<EOF\nbody\nEOF\ngrep foo file",
            "echo a | cat; find .",
            "find . -name '*.rs'",
            "find . -type f -maxdepth 2",
            "grep foo file; echo 'unterminated",
        ];
        for command in allowed {
            assert_eq!(verdict(command), None, "{command:?}");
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
    fn yes_is_denied_wherever_it_runs() {
        let rejected = [
            "yes",
            "yes > /dev/null &",
            "/usr/bin/yes y | head -3",
            "for i in 1 2 3; do yes > /dev/null & done",
            "cd x && yes",
            "nohup yes &",
            "sh -c 'yes > /dev/null'",
        ];
        for command in rejected {
            let found = verdict(command).unwrap_or_else(|| panic!("{command:?} was allowed"));
            assert!(found.starts_with("Use printf 'y\\n' instead of yes:"), "{command:?}: {found}");
        }
        for command in ["echo yes", "printf 'y\\n' | cmd", "git commit -m 'say yes'", "rg yes src"] {
            assert_eq!(verdict(command), None, "{command:?}");
        }
    }

    #[test]
    fn google_chrome_is_denied_in_favor_of_helium() {
        let rejected = [
            "'/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' --headless",
            "/Applications/Google\\ Chrome.app/Contents/MacOS/Google\\ Chrome --headless",
            "BROWSER=\"$HOME/Library/Caches/ms-playwright/chromium-1/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing\" make test",
            "google-chrome --headless",
            "cd x && /usr/bin/google-chrome-stable --headless",
            "chrome-headless-shell --dump-dom about:blank",
            "open -a 'Google Chrome' https://example.com",
            "open -na \"Google Chrome Canary\"",
            "playwright install",
            "npx playwright install chromium",
            "npx -y playwright install --with-deps",
            "pnpm exec playwright install chrome",
            "npx playwright@latest install",
            "npx -p playwright playwright install",
            "yarn playwright install",
            "agent-browser install",
        ];
        for command in rejected {
            let found = verdict(command).unwrap_or_else(|| panic!("{command:?} was allowed"));
            assert!(found.starts_with("Use the agent Helium over CDP at http://127.0.0.1:9222"), "{command:?}: {found}");
        }
        let allowed = [
            "curl -s http://127.0.0.1:9222/json/version",
            "agent-browser --cdp 9222 open https://example.com",
            "open -a Helium",
            "agent-helium",
            "rg 'Google Chrome' docs",
            "git commit -m 'ban Google Chrome'",
            "npx playwright test",
            "npx playwright install firefox",
            "pnpm install playwright",
            "pkill -x 'Google Chrome for Testing'",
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

    #[test]
    fn in_place_edits_are_denied_in_favor_of_the_edit_tool() {
        let rejected = [
            "sed -i 's/a/b/' file",
            "sed -i.bak '/x/d' file",
            "sed -i '' 's/a/b/' file",
            "sed -Ei 's/a/b/' file",
            "sed --in-place 's/a/b/' file",
            "sed -e 's/a/b/' -i file",
            "cd x && sed -i 's/a/b/' file",
            "perl -pi -e 's/a/b/' file",
            "perl -i.bak -pe 's/a/b/' file",
            "perl -pie 's/a/b/' file",
            "python3 - <<'PY'\np='f';s=open(p).read().replace('a','b');open(p,'w').write(s)\nPY",
            "python3 -c \"from pathlib import Path; p=Path('f'); p.write_text(p.read_text().replace('a','b'))\"",
        ];
        for command in rejected {
            let found = verdict(command).unwrap_or_else(|| panic!("{command:?} was allowed"));
            assert!(found.starts_with("Use your edit tool"), "{command:?}: {found}");
        }
    }

    #[test]
    fn reading_with_sed_perl_and_python_is_allowed() {
        let allowed = [
            "sed -n '10,20p' file",
            "sed 's/a/b/' file > out",
            "sed -e 's/i/I/' file",
            "sed -f script.sed file",
            "sed -l 5 's/a/b/' file",
            "perl -ne 'print if /i/' file",
            "perl -e 'print 1'",
            "perl -I lib -e 'print 1'",
            "python3 -c \"print('a'.replace('a','b'))\"",
            "python3 - <<'PY'\nimport json\nopen('out','w').write(json.dumps({}))\nPY",
            "echo \"sed -i 's/a/b/' file\"",
            "rg 'sed -i' docs",
        ];
        for command in allowed {
            assert_eq!(verdict(command), None, "{command:?}");
        }
    }

    fn output(event: Value) -> Value {
        serde_json::from_slice(&decide(&event)).unwrap()
    }

    #[test]
    fn every_harness_shell_tool_is_checked() {
        for event in [
            json!({"tool_name": "bash", "tool_input": {"command": "egrep foo file"}}),
            json!({"tool_name": "shell", "tool_input": {"action": "run", "command": "sed -i s/a/b/ f"}}),
        ] {
            assert_eq!(output(event.clone())["hookSpecificOutput"]["permissionDecision"], "deny", "{event}");
        }
        for event in [
            json!({"tool_name": "exec", "tool_input": {"command": "fgrep foo file"}}),
            json!({"tool_name": "exec", "tool_input": {"cmd": "jq . f"}}),
        ] {
            let devin = output(event.clone());
            assert_eq!(devin["decision"], "block", "{event}");
            assert!(devin["reason"].as_str().unwrap().starts_with("Use "), "{event}");
        }
    }

    #[test]
    fn an_allowed_fx_run_is_rewritten_to_run_under_sh_emulation() {
        let event = json!({"tool_name": "shell", "tool_input": {"action": "run", "command": "echo it's", "timeout": 5}});
        let hook = &output(event)["hookSpecificOutput"];
        assert_eq!(hook["hookEventName"], "PreToolUse");
        assert!(hook.get("permissionDecision").is_none(), "{hook}");
        assert_eq!(hook["updatedInput"]["action"], "run");
        assert_eq!(hook["updatedInput"]["timeout"], 5);
        assert_eq!(hook["updatedInput"]["command"], sh_emulated("echo it's"));
        for event in [
            json!({"tool_name": "shell", "tool_input": {"action": "interact", "command": "q"}}),
            json!({"tool_name": "shell", "tool_input": {"action": "run", "command": "  "}}),
            json!({"tool_name": "Bash", "tool_input": {"command": "echo ok"}}),
        ] {
            assert!(decide(&event).is_empty(), "{event}");
        }
    }

    #[test]
    fn a_wrapped_command_sent_back_by_the_model_is_judged_and_wrapped_as_the_original() {
        let run = |command: &str| {
            let event = json!({"tool_name": "shell", "tool_input": {"action": "run", "command": command}});
            output(event)["hookSpecificOutput"].clone()
        };
        for command in ["echo it's", "printf '%s\\n' 'a'\\''b'", "''", "echo a\necho 'b c'"] {
            let once = sh_emulated(command);
            let nested = sh_emulated(&sh_emulated(&once));
            for sent in [once.clone(), nested, format!("{once}\n")] {
                assert_eq!(run(&sent)["updatedInput"]["command"], once, "{sent:?}");
            }
        }
        let edited = format!("{}; echo done", sh_emulated("echo ok"));
        let wrapped = sh_emulated(&edited);
        assert_eq!(run(&edited)["updatedInput"]["command"], wrapped);
        assert_eq!(run(&wrapped)["updatedInput"]["command"], wrapped);
        assert_eq!(run(&sh_emulated("sed -i s/a/b/ f"))["permissionDecision"], "deny");
    }

    #[test]
    fn the_fx_wrapper_runs_the_command_unchanged_in_sh_and_without_zsh_parsing_in_zsh() {
        let command = "b=ref/x; echo \"$b:t it's\" nm:*.zzqq; echo \"$0 $#\"";
        for shell in ["/bin/sh", "/bin/zsh"] {
            if !std::path::Path::new(shell).exists() {
                continue;
            }
            let out = std::process::Command::new(shell).args(["-f", "-c", &sh_emulated(command)]).output().unwrap();
            assert!(out.status.success(), "{shell}: {out:?}");
            let text = String::from_utf8(out.stdout).unwrap();
            assert!(text.starts_with("ref/x:t it's nm:*.zzqq\n"), "{shell}: {text:?}");
        }
    }
}
