//! Native port of the Devin PreToolUse guard (dotfiles/base/.config/devin/hooks/pi-bridge-guard.py).
//!
//! MCP identity checks are exact. Command checks use a sound prefilter: Python's
//! POSIX shlex only removes `'`, `"` and `\` from the input and never synthesizes
//! characters, and every re-lex the guard performs (eval, sh -c, env -S) joins
//! words with spaces it never deletes. So no word at any depth can name
//! pi-subagent-bridge unless the input with those three characters removed
//! contains it. Such inputs run the reference lexer.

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

/// False only when the reference lexer provably cannot find an invocation.
pub fn may_invoke(command: &str) -> bool {
    let stripped: Vec<u8> = command.bytes().filter(|b| !matches!(b, b'\'' | b'"' | b'\\')).collect();
    stripped.windows(NAME.len()).any(|window| window == NAME)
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
    if COMMAND_FIELDS.iter().any(|f| matches!(fields.get(*f), Some(Value::String(v)) if may_invoke(v))) {
        return Outcome::Fallback;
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

    #[test]
    fn prefilter_sees_through_quotes_and_escapes() {
        for command in ["pi-subagent-\"bridge\" status", "pi-'subagent'-bridge", "pi\\-subagent-bridge", "eval \"pi-subagent-'\"'bridge'",
                        "rg pi-subagent-bridge docs"] {
            assert!(may_invoke(command), "{command:?}");
        }
        for command in ["ls -la", "pi-subagent- bridge", "pi-subagent-$bridge", "git status"] {
            assert!(!may_invoke(command), "{command:?}");
        }
        assert!(!"pi-subagent-\"bridge\" status".contains("pi-subagent-bridge"), "a raw substring gate would miss this block");
    }
}
