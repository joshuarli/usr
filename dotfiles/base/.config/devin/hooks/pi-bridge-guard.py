#!/usr/bin/env python3
"""PreToolUse guard: Devin sessions never invoke pi-subagent-bridge.

Reads the hook event JSON on stdin and blocks bridge MCP tools and direct
or wrapped bridge commands, even when the binary is absent from this hook's
PATH. This is a native-harness policy guard, not a shell sandbox. Mentions in
arguments (rg, grep, cd into the source tree, echo) pass.
"""

import json
import re
import shlex
import sys

REASON = "Devin sessions delegate only through native run_subagent subagents; pi-subagent-bridge is banned by policy."

ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
SEPARATORS = ";|&()`\n"
SHELLS = {"sh", "bash", "zsh", "dash", "ash"}
WRAPPERS = {
    "sudo", "doas", "env", "command", "exec", "nohup", "time", "nice",
    "ionice", "stdbuf", "xargs", "builtin",
}
OPTION_VALUES = {
    "sudo": {"-u", "--user", "-g", "--group", "-C", "--close-from"},
    "doas": {"-u", "-C"},
    "env": {"-u", "--unset", "-C", "--chdir"},
    "nice": {"-n", "--adjustment"},
    "ionice": {"-c", "-n", "-p"},
    "stdbuf": {"-i", "-o", "-e"},
    "xargs": {"-I", "-n", "-P", "-s"},
}
MCP_BRIDGE = re.compile(r"(?:^|__)pi[-_]subagent[-_]bridge(?:__|$)")


def is_invocation(word: str) -> bool:
    return word.rsplit("/", 1)[-1] == "pi-subagent-bridge"


def check_words(words: list[str], depth: int) -> bool:
    i = 0
    while i < len(words):
        word = words[i]
        base = word.rsplit("/", 1)[-1]
        if ASSIGNMENT.match(word) or word in {"if", "then", "do", "else", "!", "{"}:
            i += 1
            continue
        if is_invocation(word):
            return True
        if base == "eval":
            return check(" ".join(words[i + 1:]), depth + 1)
        if base in SHELLS:
            for j in range(i + 1, len(words)):
                argument = words[j]
                if re.fullmatch(r"-[A-Za-z]*c[A-Za-z]*", argument):
                    return j + 1 < len(words) and check(words[j + 1], depth + 1)
                if not argument.startswith("-"):
                    return is_invocation(argument)
            return False
        if base not in WRAPPERS:
            return False
        i += 1
        while i < len(words) and words[i].startswith("-"):
            option = words[i]
            i += 1
            if option == "--":
                break
            if base == "env" and (option in {"-S", "--split-string"} or option.startswith(("-S", "--split-string="))):
                if option in {"-S", "--split-string"}:
                    if i >= len(words):
                        return False
                    split = words[i]
                    i += 1
                else:
                    split = option[2:] if option.startswith("-S") else option.partition("=")[2]
                return check("env " + split + " " + shlex.join(words[i:]), depth + 1)
            if option in OPTION_VALUES.get(base, set()):
                i += 1
    return False


def check(command: str, depth: int = 0) -> bool:
    if depth > 4:
        return False
    lexer = shlex.shlex(command, posix=True, punctuation_chars=SEPARATORS)
    lexer.whitespace = " \t\r"
    lexer.whitespace_split = True
    words: list[str] = []
    for word in lexer:
        if all(character in SEPARATORS for character in word):
            if check_words(words, depth):
                return True
            words = []
        else:
            words.append(word)
    return check_words(words, depth)


def main() -> int:
    data = json.load(sys.stdin)
    tool_input = data.get("tool_input") or {}
    tool_name = data.get("tool_name", "")
    if MCP_BRIDGE.search(tool_name) or (
        tool_name == "mcp_call_tool" and any(
            isinstance(value := tool_input.get(field), str) and MCP_BRIDGE.search(value)
            for field in ("server", "server_name", "name", "tool", "tool_name")
        )
    ):
        print(json.dumps({"decision": "block", "reason": REASON}))
        return 0
    for field in ("command", "text_input", "bytes_input"):
        value = tool_input.get(field)
        if isinstance(value, str) and check(value):
            print(json.dumps({"decision": "block", "reason": REASON}))
            return 0
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        sys.exit(0)
