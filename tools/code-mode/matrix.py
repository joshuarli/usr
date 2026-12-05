"""Live CM-1 matrix: dependent steps, paths computed at run time, concurrent same-file edits and a failing inner call.

    python3 -I tools/code-mode/matrix.py

Code Mode only. One prompt to the account's model through the harness shim, in the scratch workspace that
journey.py prepares, so it spends subscription usage. The scratch tree is removed; the transcript stays under
~/.claude/projects.

Exit status: 0 passed, 1 failed, 2 usage, 3 gated (Code Mode did not start). SIGINT, SIGTERM or SIGHUP stops
Claude, removes the scratch tree, and the run then dies by that signal.
"""

import importlib.util
import json
import os
import re
import shutil
import signal
import sys
import tempfile
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
_spec = importlib.util.spec_from_file_location("journey", HERE / "journey.py")
assert _spec is not None and _spec.loader is not None
journey = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(journey)

NUMBERS = {"src/n1.txt": 7, "src/deep/n2.txt": 11, "src/n3.txt": 24}
SLOTS = 5
MARKER = "MATRIX-1-DONE"
PROMPT = ("MATRIX-1. In ONE REPL script, in order: (1) read index.txt, which lists file paths one per line, then read every "
          "listed file concurrently and write result.txt containing only the sum of the integers they hold; (2) after that "
          "write finishes, run `sh check.sh` and keep its exit code and output; (3) then, all at once with Promise.all, make "
          f"{SLOTS} separate edit calls on slots.txt, call i replacing the line slot<i>=todo with slot<i>=done for i from 0 to "
          f"{SLOTS - 1}; (4) read missing.txt inside try/catch and keep the error message. Reply starting with {MARKER} and a "
          "JSON object {check_exit, check_output, missing_error}.")
CHECK = f'test "$(cat result.txt)" = "{sum(NUMBERS.values())}" && echo sum-ok || {{ echo sum-wrong; exit 1; }}\n'


def seed(workspace: Path) -> None:
    (workspace / "index.txt").write_text("".join(f"{path}\n" for path in NUMBERS))
    for path, number in NUMBERS.items():
        (workspace / path).parent.mkdir(parents=True, exist_ok=True)
        (workspace / path).write_text(f"{number}\n")
    (workspace / "check.sh").write_text(CHECK)
    (workspace / "slots.txt").write_text("".join(f"slot{i}=todo\n" for i in range(SLOTS)))


def answer(transcript: Sequence[Mapping[str, Any]]) -> Mapping[str, Any] | None:
    text = None
    for record in reversed(transcript):
        if record.get("type") == "assistant" and not record.get("isVirtual"):
            for block in journey.blocks(record):
                body = str(block.get("text", "")) if block.get("type") == "text" else ""
                if body.lstrip().startswith(MARKER):
                    text = body
                    break
        if text:
            break
    found = re.search(r"\{.*\}", text or "", re.S)
    try:
        return json.loads(found.group(0)) if found else None
    except json.JSONDecodeError:
        return None


def overlapped(hooks: Sequence[Mapping[str, Any]]) -> bool:
    """True when every slots.txt edit started before the first one finished."""
    events = [hook.get("event") for hook in hooks if hook.get("tool") == "Edit" and str(hook.get("path", "")).endswith("slots.txt")]
    return "PostToolUse" in events and events.index("PostToolUse") == SLOTS


def verdict(hooks: Sequence[Mapping[str, Any]], transcript: Sequence[Mapping[str, Any]], files: Mapping[str, str | None],
            workspace: str) -> list[str]:
    """Every way the run fails the matrix; empty when it passes."""
    problems: list[str] = []
    inner = [hook for hook in hooks if str(hook.get("id", "")).startswith("repl_")]
    pre = [hook for hook in inner if hook.get("event") == "PreToolUse"]
    if any(hook.get("tool") == "REPL" for hook in inner) or not any(hook.get("tool") == "REPL" for hook in hooks):
        problems.append("the turn did not run as one outer REPL call")
    outer = [hook for hook in hooks if hook.get("tool") not in ("REPL", "Poll") and not str(hook.get("id", "")).startswith("repl_")]
    if outer:
        problems.append(f"{len(outer)} tool calls ran outside a script")
    reads = {str(hook.get("path", "")).removeprefix(workspace + "/") for hook in pre if hook.get("tool") == "Read"}
    for path in NUMBERS:
        if path not in reads:
            problems.append(f"{path}, named only in index.txt, was not read")
    position = {}
    for index, hook in enumerate(pre):
        key = (hook.get("tool"), str(hook.get("path") or hook.get("command") or "").removeprefix(workspace + "/"))
        position.setdefault(key, index)
    write, check = position.get(("Write", "result.txt")), position.get(("Bash", "sh check.sh"))
    if write is None or check is None:
        problems.append("the dependent write and check did not both run")
    elif check < write:
        problems.append("check.sh started before result.txt was written")
    elif any(position.get(("Read", path), write) > write for path in NUMBERS):
        problems.append("result.txt was written before every input was read")
    if files.get("result.txt") != str(sum(NUMBERS.values())):
        problems.append(f"result.txt holds {files.get('result.txt')!r}, not the sum")
    edits = [hook for hook in pre if hook.get("tool") == "Edit" and str(hook.get("path", "")).endswith("slots.txt")]
    if len(edits) != SLOTS:
        problems.append(f"expected {SLOTS} edit calls on slots.txt, saw {len(edits)}")
    expected = "".join(f"slot{i}=done\n" for i in range(SLOTS))
    if files.get("slots.txt") != expected:
        problems.append("a concurrent edit to slots.txt was lost or duplicated")
    reply = answer(transcript)
    if reply is None:
        problems.append(f"no {MARKER} reply with a JSON object")
    else:
        if reply.get("check_exit") != 0 or "sum-ok" not in str(reply.get("check_output")):
            problems.append("the script did not see check.sh pass")
        if not reply.get("missing_error"):
            problems.append("the failing read did not reach the script as an error")
    if not any(hook.get("tool") == "Read" and str(hook.get("path", "")).endswith("missing.txt") for hook in pre):
        problems.append("the failing read never ran")
    return problems


def run(root: Path) -> tuple[list[str], list[dict[str, Any]], list[dict[str, Any]], dict[str, str | None]]:
    workspace = journey.prepare(root)
    seed(workspace)
    log = root / "hooks.jsonl"
    session = journey.Session(workspace, True)
    try:
        state = session.admit()
        if state != "on":
            return [f"gate: Code Mode did not start ({state})"], [], [], {}
        session.send(PROMPT)

        def done() -> bool:
            return any(answer(journey.records(path)) is not None for path in journey.transcripts(workspace))

        session.wait(done, 300)
        session.pump(3)
    finally:
        session.close()
    hooks = [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []
    transcript = [record for path in journey.transcripts(workspace) for record in journey.records(path)]
    files = {name: (workspace / name).read_text().strip() if name == "result.txt" and (workspace / name).exists()
             else (workspace / name).read_text() if (workspace / name).exists() else None for name in ("result.txt", "slots.txt")}
    return verdict(hooks, transcript, files, str(workspace)), hooks, transcript, files


def main(argv: list[str]) -> int:
    if argv:
        print("usage: matrix.py", file=sys.stderr)
        return 2
    if not os.access(Path.home() / ".local/lib/harness-shims/claude", os.X_OK):
        print(json.dumps({"gate": "~/.local/lib/harness-shims/claude is not installed"}))
        return 3
    scratch = ROOT / ".work/tmp"
    scratch.mkdir(parents=True, exist_ok=True)
    root = Path(tempfile.mkdtemp(prefix="code-mode-matrix-", dir=scratch))
    for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, journey.interrupt)
    try:
        problems, hooks, transcript, files = run(root)
        if problems and problems[0].startswith("gate: "):
            print(json.dumps({"gate": problems[0].removeprefix("gate: ")}))
            return 3
        print(json.dumps({"ok": not problems, "problems": problems, "files": files, "reply": answer(transcript), "edits_overlapped": overlapped(hooks),
                          "transcripts": sorted(str(p) for p in journey.transcripts(root / "ws"))}, indent=2))
        return 0 if not problems else 1
    except journey.Interrupted as stop:
        shutil.rmtree(root, ignore_errors=True)
        print(f"matrix.py: interrupted by {signal.Signals(stop.signum).name}; stopped Claude and removed {root}", file=sys.stderr)
        signal.signal(stop.signum, signal.SIG_DFL)
        os.kill(os.getpid(), stop.signum)
        raise SystemExit(128 + stop.signum) from None
    finally:
        shutil.rmtree(root, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
