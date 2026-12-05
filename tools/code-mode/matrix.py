"""Live CM-1 matrix: dependent steps, paths computed at run time, concurrent same-file edits and a failing inner call.

    python3 -I tools/code-mode/matrix.py

Code Mode only. One prompt to the account's model through the harness shim, in the scratch workspace that
journey.py prepares, so it spends subscription usage. The scratch tree is removed; the transcript stays under
~/.claude/projects.

Exit status: 0 passed, 1 failed, 2 usage, 3 gated (Code Mode did not start). SIGINT, SIGTERM or SIGHUP stops
Claude, removes the scratch tree, and the run then dies by that signal. Further signals during that cleanup are
ignored, so it always finishes: Claude gets SIGTERM, then SIGKILL after 5 s.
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


def script_errors(transcript: Sequence[Mapping[str, Any]], tool: str, suffix: str) -> list[bool]:
    """is_error of each script call to `tool` on a path ending in `suffix`, from the transcript's own records."""
    ids = {str(block.get("id")) for record in transcript if record.get("isVirtual") for block in journey.blocks(record)
           if block.get("type") == "tool_use" and block.get("name") == tool
           and str((block.get("input") or {}).get("file_path", "")).endswith(suffix)}
    return [bool(block.get("is_error")) for record in transcript if record.get("isVirtual") for block in journey.blocks(record)
            if block.get("type") == "tool_result" and str(block.get("tool_use_id")) in ids]


def verdict(hooks: Sequence[Mapping[str, Any]], transcript: Sequence[Mapping[str, Any]], files: Mapping[str, str | None],
            workspace: str) -> list[str]:
    """Every way the run fails the matrix; empty when it passes."""
    problems: list[str] = []

    def target(hook: Mapping[str, Any]) -> str:
        return str(hook.get("path") or hook.get("command") or "").removeprefix(workspace + "/")

    def first(event: str, tool: str, name: str) -> int | None:
        return next((i for i, hook in enumerate(hooks) if hook.get("event") == event and hook.get("tool") == tool
                     and str(hook.get("id", "")).startswith("repl_") and target(hook) == name), None)

    outer = [hook for hook in hooks if not str(hook.get("id", "")).startswith("repl_") and hook.get("event") == "PreToolUse"]
    if [hook.get("tool") for hook in outer if hook.get("tool") != "Poll"] != ["REPL"]:
        problems.append("the turn did not run as exactly one outer REPL call")
    if any(hook.get("tool") == "REPL" and str(hook.get("id", "")).startswith("repl_") for hook in hooks):
        problems.append("a script started another REPL call")
    for path in ("index.txt", *NUMBERS):
        if first("PreToolUse", "Read", path) is None:
            problems.append(f"{path} was not read" + (", though index.txt names it" if path != "index.txt" else ""))
    index_done = first("PostToolUse", "Read", "index.txt")
    write_start, write_done = first("PreToolUse", "Write", "result.txt"), first("PostToolUse", "Write", "result.txt")
    check_start = first("PreToolUse", "Bash", "sh check.sh")
    if write_start is None or write_done is None or check_start is None:
        problems.append("the dependent write and check did not both run")
    else:
        if check_start < write_done:
            problems.append("check.sh started before the write of result.txt finished")
        reads_done = [first("PostToolUse", "Read", path) for path in NUMBERS]
        if any(done is None or done > write_start for done in reads_done):
            problems.append("result.txt was written before every input was read")
    if index_done is not None and any(start is not None and start < index_done for start in (first("PreToolUse", "Read", path) for path in NUMBERS)):
        problems.append("a listed file was read before index.txt was")
    if files.get("result.txt") != str(sum(NUMBERS.values())):
        problems.append(f"result.txt holds {files.get('result.txt')!r}, not the sum")
    edits = [hook for hook in hooks if hook.get("tool") == "Edit" and target(hook) == "slots.txt" and hook.get("event") == "PreToolUse"]
    if len(edits) != SLOTS:
        problems.append(f"expected {SLOTS} edit calls on slots.txt, saw {len(edits)}")
    elif not overlapped(hooks):
        problems.append("the slots.txt edits ran one at a time, so the concurrent case was not exercised")
    if files.get("slots.txt") != "".join(f"slot{i}=done\n" for i in range(SLOTS)):
        problems.append("a concurrent edit to slots.txt was lost or duplicated")
    reply = answer(transcript)
    if reply is None:
        problems.append(f"no {MARKER} reply with a JSON object")
    elif type(reply.get("check_exit")) is not int or reply.get("check_exit") != 0 or "sum-ok" not in str(reply.get("check_output")):
        problems.append("the script did not see check.sh pass")
    if first("PreToolUse", "Read", "missing.txt") is None:
        problems.append("the failing read never ran")
    if script_errors(transcript, "Read", "missing.txt") != [True] or not (reply or {}).get("missing_error"):
        problems.append("the failing read did not reach the script as an error")
    return problems


class Gated(Exception):
    """An environment or owner gate stopped the run before any verdict."""


def run(root: Path) -> tuple[list[str], list[dict[str, Any]], list[dict[str, Any]], dict[str, str | None]]:
    workspace = journey.prepare(root)
    seed(workspace)
    log = root / "hooks.jsonl"
    session = journey.Session(workspace, True)
    try:
        state = session.admit()
        if state != "on":
            raise Gated(f"Code Mode did not start ({state})")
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
    if argv == ["--help"]:
        print(__doc__)
        return 0
    if argv:
        print("usage: matrix.py [--help]", file=sys.stderr)
        return 2
    if not os.access(Path.home() / ".local/lib/harness-shims/claude", os.X_OK):
        print(json.dumps({"gate": "~/.local/lib/harness-shims/claude is not installed"}))
        return 3
    for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, journey.interrupt)
    root: Path | None = None
    try:
        scratch = ROOT / ".work/tmp"
        scratch.mkdir(parents=True, exist_ok=True)
        root = Path(tempfile.mkdtemp(prefix="code-mode-matrix-", dir=scratch))
        try:
            problems, hooks, transcript, files = run(root)
        except Gated as gate:
            print(json.dumps({"gate": str(gate)}))
            return 3
        print(json.dumps({"ok": not problems, "problems": problems, "files": files, "reply": answer(transcript), "edits_overlapped": overlapped(hooks),
                          "transcripts": sorted(str(p) for p in journey.transcripts(root / "ws"))}, indent=2))
        return 0 if not problems else 1
    except journey.Interrupted as stop:
        if root is not None:
            shutil.rmtree(root, ignore_errors=True)
        left = f"; could not remove {root}" if root is not None and root.exists() else ""
        print(f"matrix.py: interrupted by {signal.Signals(stop.signum).name}; stopped Claude and removed the scratch tree{left}",
              file=sys.stderr)
        signal.signal(stop.signum, signal.SIG_DFL)
        os.kill(os.getpid(), stop.signum)
        raise SystemExit(128 + stop.signum) from None
    finally:
        if root is not None:
            shutil.rmtree(root, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
