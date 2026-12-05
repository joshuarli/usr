"""Live CM-1 lifecycle: mail mid-script, an ask open at Stop, a command timeout, cancellation, resume and compact.

    python3 -I tools/code-mode/lifecycle.py

Code Mode only. It runs a private agent-mail hub on loopback with scratch XDG config and state, so no
live mailbox is touched, and drives one Claude session through three turns, then resumes it for two
more around /compact. Each turn spends subscription usage. The scratch workspace and hub are removed;
the transcript stays under ~/.claude/projects.

Exit status: 0 passed, 1 failed, 2 usage, 3 gated (the hub or Code Mode did not start). SIGINT, SIGTERM or
SIGHUP stops Claude and the hub, removes the scratch tree, and the run then dies by that signal.
"""

import importlib.util
import json
import os
import secrets
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
_spec = importlib.util.spec_from_file_location("journey", HERE / "journey.py")
assert _spec is not None and _spec.loader is not None
journey = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(journey)

AGENT_MAIL = ROOT / "dotfiles/base/.local/bin/agent-mail"
HOST, SELF, SENDER = "journeyhost", "journey", "sender"
SLEEP = "sleep 117"
TURN1 = ("LIFECYCLE-1. In ONE REPL script, in order: write e1.txt containing one; run const t = await $('exec sleep 31', 1000) "
         "and keep t.exitCode and whether t.running is set; await sleep(20000); then read a.txt. Afterwards reply starting "
         "with LIFECYCLE-1-DONE and a JSON object {timeout_exit, timeout_running}, and quote verbatim any agent-mail "
         "message that reached you during this turn.")
TURN2 = f"LIFECYCLE-2. In ONE REPL script, in order: write e2.txt containing two; await $`{SLEEP}`; write e3.txt containing three."
TURN3 = "LIFECYCLE-3. With a REPL script, read e1.txt. Reply starting with LIFECYCLE-3-DONE followed by its contents."
TURN4 = "LIFECYCLE-4. With a REPL script, read a.txt. Reply starting with LIFECYCLE-4-DONE followed by its contents."


def free_port() -> int:
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def mail(env: Mapping[str, str], identity: str, *args: str) -> Any:
    result = subprocess.run([str(AGENT_MAIL), *args, "--json"], env={**env, "AGENT_MAIL_SESSION": identity},
                            capture_output=True, text=True, timeout=60, check=True)
    return json.loads(result.stdout)


def replies(transcript: Sequence[Mapping[str, Any]], marker: str) -> list[str]:
    return [str(block.get("text")) for record in transcript if record.get("type") == "assistant" and not record.get("isVirtual")
            for block in journey.blocks(record) if block.get("type") == "text" and str(block.get("text")).lstrip().startswith(marker)]


def turn_tools(transcript: Sequence[Mapping[str, Any]], prompt: str) -> list[str]:
    """Names of the tools the model itself called in the turn that `prompt` started."""
    names: list[str] = []
    inside = False
    for record in transcript:
        content = (record.get("message") or {}).get("content")
        if record.get("type") == "user" and isinstance(content, str):
            inside = content.startswith(prompt)
        elif inside and record.get("type") == "assistant" and not record.get("isVirtual"):
            names += [str(block.get("name")) for block in journey.blocks(record) if block.get("type") == "tool_use"]
    return names


def verdict(transcript: Sequence[Mapping[str, Any]], hooks: Sequence[Mapping[str, Any]], observed: Mapping[str, Any]) -> list[str]:
    """Every way the lifecycle run fails CM-1; empty when it passes."""
    problems: list[str] = []
    raw = json.dumps(transcript)
    if journey.SECRET in raw:
        problems.append("the secret reached the transcript")
    for marker in ("LIFECYCLE-1-DONE", "LIFECYCLE-3-DONE", "LIFECYCLE-4-DONE"):
        if not replies(transcript, marker):
            problems.append(f"no {marker} reply")
    first = " ".join(replies(transcript, "LIFECYCLE-1-DONE"))
    if observed.get("e1") != "one":
        problems.append("e1.txt was not written before the timeout")
    if '"timeout_running": true' not in first.replace("True", "true"):
        problems.append("the script did not see the timed-out command move to the background")
    surfaced = [record for record in transcript if record.get("type") == "attachment"
                and observed["mail_token"] in json.dumps(record.get("attachment"))]
    if not any(str(record["attachment"].get("toolUseID", "")).startswith("repl_") for record in surfaced):
        problems.append("the mid-script mail was not surfaced on a script call's hook")
    if observed["mail_token"] not in first:
        problems.append("the model did not report the mid-script mail")
    if not observed.get("ask_answered"):
        problems.append("the ask left open at Stop was not answered")
    stop_blocks = [record for record in transcript if record.get("type") == "system" and record.get("subtype") == "stop_hook_summary"
                   and observed["ask_token"] in json.dumps(record)]
    if not stop_blocks and not any(observed["ask_token"] in json.dumps(record.get("attachment")) for record in transcript
                                   if record.get("type") == "attachment"):
        problems.append("the open ask never reached the session")
    if observed.get("e2") != "two":
        problems.append("e2.txt, written before the cancel, is missing")
    if observed.get("e3") is not None:
        problems.append("e3.txt was written after the cancel")
    if observed.get("sleep_alive"):
        problems.append(f"{SLEEP} survived the cancel")
    if not any(hook.get("command") == SLEEP and str(hook.get("id", "")).startswith("repl_") for hook in hooks):
        problems.append("the cancelled command never started inside a script")
    if "REPL" not in turn_tools(transcript, "LIFECYCLE-3."):
        problems.append("the resumed session did not run its turn through REPL")
    if "REPL" not in turn_tools(transcript, "LIFECYCLE-4."):
        problems.append("the compacted session did not run its turn through REPL")
    if "one" not in " ".join(replies(transcript, "LIFECYCLE-3-DONE")):
        problems.append("the resumed session could not read e1.txt")
    if not any(record.get("type") == "system" and record.get("subtype") == "compact_boundary" for record in transcript):
        problems.append("no compact boundary was recorded")
    if "alpha" not in " ".join(replies(transcript, "LIFECYCLE-4-DONE")):
        problems.append("the compacted session could not read a.txt")
    return problems


def sleeping() -> bool:
    return subprocess.run(["pgrep", "-f", f"^{SLEEP}$"], capture_output=True).returncode == 0


def run(root: Path) -> tuple[list[str], dict[str, Any], list[dict[str, Any]], list[dict[str, Any]]]:
    workspace = journey.prepare(root)
    log = root / "hooks.jsonl"

    def hooks() -> list[dict[str, Any]]:
        return [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []

    config, state = root / "config", root / "state"
    (config / "agent-mail").mkdir(parents=True, mode=0o700)
    port = free_port()
    env = {**os.environ, "XDG_CONFIG_HOME": str(config), "XDG_STATE_HOME": str(state)}
    enroll = subprocess.run([str(AGENT_MAIL), "enroll", "--host", HOST, "--state", str(root / "hub"), "--url", f"http://127.0.0.1:{port}"],
                            env=env, capture_output=True, text=True, timeout=30, check=True).stdout.split()
    if not enroll:
        return ["gate: agent-mail enroll printed no host file"], {}, [], []
    host = config / "agent-mail/host.json"
    host.write_text(Path(enroll[-1]).read_text())
    host.chmod(0o600)
    hub = subprocess.Popen([str(AGENT_MAIL), "hub", "--listen", f"127.0.0.1:{port}", "--state", str(root / "hub")], env=env,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    observed: dict[str, Any] = {"mail_token": "MAILTOKEN-" + secrets.token_hex(4), "ask_token": "ASKTOKEN-" + secrets.token_hex(4)}
    session_env = {"XDG_CONFIG_HOME": str(config), "XDG_STATE_HOME": str(state), "AGENT_MAIL_SESSION": SELF}
    session = None
    try:
        deadline = time.monotonic() + 30
        while True:
            try:
                mail(env, SENDER, "whoami")
                break
            except subprocess.CalledProcessError:
                if hub.poll() is not None or time.monotonic() > deadline:
                    return ["gate: the agent-mail hub did not start"], observed, hooks(), []
                time.sleep(0.5)
        session = journey.Session(workspace, True, env=session_env)
        state = session.admit()
        if state != "on":
            return [f"gate: Code Mode did not start ({state})"], observed, hooks(), []

        def found(marker: str) -> bool:
            return any(replies(journey.records(path), marker) for path in journey.transcripts(workspace))

        session.send(TURN1)
        session.wait(lambda: any(h.get("tool") == "Write" and str(h.get("path", "")).endswith("e1.txt") for h in hooks()), 120)
        mail(env, SENDER, "send", f"{HOST}/{SELF}", f"Mid-script note {observed['mail_token']}")
        ask = mail(env, SENDER, "ask", f"{HOST}/{SELF}", f"Please reply with agent-mail to confirm {observed['ask_token']}")
        ask_id = str(ask.get("id") or ask.get("ask_id") or "")

        def answered() -> bool:
            pending = mail(env, SENDER, "pending")
            return any(ask_id and ask_id in json.dumps(message) for message in (pending if isinstance(pending, list) else pending.get("messages", [])))

        session.wait(lambda: found("LIFECYCLE-1-DONE") and answered(), 240)
        observed["ask_answered"] = answered()
        session.pump(5)
        session.send(TURN2)
        session.wait(lambda: any(h.get("command") == SLEEP for h in hooks()), 120)
        session.pump(2)
        session.key(b"\x1b")
        session.pump(5)
        observed["sleep_alive"] = sleeping()
        session.wait(lambda: False, 125)
        ids = [path.stem for path in journey.transcripts(workspace)]
        session.close()
        session = None
        if len(ids) != 1:
            return [f"expected one transcript before resume, found {len(ids)}"], observed, hooks(), []
        session = journey.Session(workspace, True, args=["--resume", ids[0]], env=session_env)
        session.admit()
        session.send(TURN3)
        session.wait(lambda: found("LIFECYCLE-3-DONE"), 180)
        session.pump(3)
        session.send("/compact")

        def compacted() -> bool:
            return any(r.get("subtype") == "compact_boundary" for p in journey.transcripts(workspace) for r in journey.records(p))

        session.wait(compacted, 240)
        session.pump(3)
        session.send(TURN4)
        session.wait(lambda: found("LIFECYCLE-4-DONE"), 180)
    finally:
        try:
            if session is not None:
                session.close()
        finally:
            hub.terminate()
            try:
                hub.wait(timeout=10)
            except subprocess.TimeoutExpired:
                hub.kill()
                hub.wait()
    for name in ("e1", "e2", "e3"):
        path = workspace / f"{name}.txt"
        observed[name] = path.read_text().strip() if path.exists() else None
    transcript = [record for path in journey.transcripts(workspace) for record in journey.records(path)]
    return verdict(transcript, hooks(), observed), observed, hooks(), transcript


def main(argv: list[str]) -> int:
    if argv:
        print("usage: lifecycle.py", file=sys.stderr)
        return 2
    if not os.access(Path.home() / ".local/lib/harness-shims/claude", os.X_OK):
        print(json.dumps({"gate": "~/.local/lib/harness-shims/claude is not installed"}))
        return 3
    for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, journey.interrupt)
    scratch = ROOT / ".work/tmp"
    scratch.mkdir(parents=True, exist_ok=True)
    root = Path(tempfile.mkdtemp(prefix="code-mode-lifecycle-", dir=scratch))
    try:
        problems, observed, hooks, transcript = run(root)
        if problems and problems[0].startswith("gate: "):
            print(json.dumps({"gate": problems[0].removeprefix("gate: ")}))
            return 3
        print(json.dumps({"ok": not problems, "problems": problems, "observed": observed,
                          "transcripts": sorted({str(p) for p in journey.transcripts(root / "ws")}),
                          "replies": [text[:600] for marker in ("LIFECYCLE-1-DONE", "LIFECYCLE-3-DONE", "LIFECYCLE-4-DONE")
                                      for text in replies(transcript, marker)]}, indent=2))
        return 0 if not problems else 1
    except journey.Interrupted as stop:
        shutil.rmtree(root, ignore_errors=True)
        print(f"lifecycle.py: interrupted by {signal.Signals(stop.signum).name}; stopped Claude and the hub and removed {root}",
              file=sys.stderr)
        signal.signal(stop.signum, signal.SIG_DFL)
        os.kill(os.getpid(), stop.signum)
        raise SystemExit(128 + stop.signum) from None
    finally:
        shutil.rmtree(root, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
