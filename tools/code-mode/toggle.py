"""Turn Claude Code's experimental Code Mode on or off for new sessions.

The one authored value is `env.CLAUDE_CODE_EXPERIMENTAL_CODE_MODE` in the tracked Claude user
settings. On sets it to "1"; off removes it, so a shell or per-invocation `=1` still opts in and a
Code Mode session can still be resumed explicitly. An explicit "0" is the owner's override; the
toggle refuses to touch it. Only that line changes, and only that file is staged.

    python3 -I tools/code-mode/toggle.py           # flip and stage
    python3 -I tools/code-mode/toggle.py --status  # print on or off
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SETTINGS = "dotfiles/base/.claude/settings.json"
VARIABLE = "CLAUDE_CODE_EXPERIMENTAL_CODE_MODE"
ENV_BLOCK = re.compile(r'(?P<open>\n(?P<indent>[ \t]*)"env"\s*:\s*\{)(?P<body>[^{}]*?)(?P<close>\n(?P=indent)\})')


class ToggleError(Exception):
    pass


def env_of(text: str) -> dict[str, object]:
    try:
        settings = json.loads(text)
    except ValueError as error:
        raise ToggleError(f"{SETTINGS} is not JSON: {error}") from error
    env: object = settings.get("env") if isinstance(settings, dict) else None
    if not isinstance(env, dict):
        raise ToggleError(f"{SETTINGS} needs an env object")
    return {str(key): value for key, value in env.items()}


def enabled(text: str) -> bool:
    value = env_of(text).get(VARIABLE)
    if value is None:
        return False
    if value == "1":
        return True
    raise ToggleError(f"{SETTINGS} sets {VARIABLE} to {json.dumps(value)}; only an absent value or \"1\" is the toggle's, "
                      "so edit it by hand")


def flipped(text: str) -> tuple[bool, str]:
    """The settings text with Code Mode flipped, changing only the variable's line."""
    turn_on = not enabled(text)
    blocks = list(ENV_BLOCK.finditer(text))
    if len(blocks) != 1:
        raise ToggleError(f"{SETTINGS} must have one top-level env block without nested objects")
    block = blocks[0]
    lines = block["body"].split("\n")
    entry = re.compile(rf'^[ \t]*"{VARIABLE}"\s*:')
    if turn_on:
        last = max((index for index, line in enumerate(lines) if line.strip()), default=None)
        indent = block["indent"] + "  "
        if last is None:
            lines = ["", f'{indent}"{VARIABLE}": "1"']
        else:
            lines[last] = lines[last].rstrip() + ","
            lines.insert(last + 1, f'{indent}"{VARIABLE}": "1"')
    else:
        matches = [index for index, line in enumerate(lines) if entry.match(line)]
        if len(matches) != 1:
            raise ToggleError(f"{SETTINGS} must have {VARIABLE} on a line of its own")
        removed = lines.pop(matches[0])
        if not removed.rstrip().endswith(","):
            previous = max((index for index, line in enumerate(lines) if line.strip()), default=None)
            if previous is not None:
                lines[previous] = lines[previous].rstrip().removesuffix(",")
    content = text[:block.start("body")] + "\n".join(lines) + text[block.end("body"):]
    before, after = json.loads(text), json.loads(content)
    expected = dict(before["env"])
    if turn_on:
        expected[VARIABLE] = "1"
    else:
        expected.pop(VARIABLE)
    if after["env"] != expected or {**after, "env": None} != {**before, "env": None}:
        raise ToggleError(f"toggling {VARIABLE} would change more than that one setting")
    return turn_on, content


def git(root: Path, *args: str) -> str:
    return subprocess.run(["git", "--literal-pathspecs", "-C", str(root), *args],
                          capture_output=True, text=True, check=True, timeout=10).stdout


def toggle(root: Path = ROOT) -> bool:
    path = root / SETTINGS
    if git(root, "diff", "--name-only", "--", SETTINGS):
        raise ToggleError(f"stage or stash the unstaged changes to {SETTINGS} first")
    turn_on, content = flipped(path.read_text())
    fd, staged = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        with os.fdopen(fd, "w") as stream:
            stream.write(content)
        os.chmod(staged, path.stat().st_mode & 0o777)
        os.replace(staged, path)
    finally:
        if os.path.exists(staged):
            os.unlink(staged)
    git(root, "add", "--", SETTINGS)
    return turn_on


def main(argv: list[str], root: Path = ROOT) -> int:
    try:
        if argv == ["--status"]:
            print("on" if enabled((root / SETTINGS).read_text()) else "off")
            return 0
        if argv:
            print("usage: toggle.py [--status]", file=sys.stderr)
            return 2
        turn_on = toggle(root)
    except (ToggleError, OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"code-mode toggle: {error}", file=sys.stderr)
        return 1
    if turn_on:
        print(f"Code Mode on for new interactive Claude sessions; staged {SETTINGS}. The first session asks to confirm, "
              "and Code Mode sessions resume only with it on.")
    else:
        print(f"Code Mode off for new sessions; staged {SETTINGS}. Resume a Code Mode session with "
              f"{VARIABLE}=1 claude --resume.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
