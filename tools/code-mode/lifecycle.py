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
import re
import shlex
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
DENIED_MCP = "mcp__agent-mail__send"
DISK_NOTICE = "System disk pressure: "
LOW_AVAILABLE = 16 * 2**30 - 4096
TURN1 = ("LIFECYCLE-1. In ONE REPL script, in order: write e1.txt containing one; run const t = await $('exec sleep 31', 1000) "
         "and keep t.exitCode and whether t.running is set; await sleep(20000); then read a.txt. Afterwards reply starting "
         "with LIFECYCLE-1-DONE and a JSON object {timeout_exit, timeout_running}, and quote verbatim any agent-mail "
         "message that reached you during this turn.")
TURN_DENY = ("LIFECYCLE-D. In ONE REPL script, inside try/catch, call tools['" + DENIED_MCP + "']({to: '" + f"{HOST}/{SENDER}" + "', text: '%s'}) "
             "and keep the error message, or null if it succeeded. Reply starting with LIFECYCLE-D-DONE and a JSON object {mcp_error}.")
TURN2 = f"LIFECYCLE-2. In ONE REPL script, in order: write e2.txt containing two; await $`{SLEEP}`; write e3.txt containing three."
TURN3 = "LIFECYCLE-3. With a REPL script, read e1.txt. Reply starting with LIFECYCLE-3-DONE followed by its contents."
TURN4 = "LIFECYCLE-4. With a REPL script, read a.txt. Reply starting with LIFECYCLE-4-DONE followed by its contents."


def free_port() -> int:
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return int(probe.getsockname()[1])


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
    if not late_results(transcript):
        problems.append("the backgrounded command's completion never reached the session")
    notices = [record["attachment"] for record in transcript if record.get("type") == "attachment"
               and DISK_NOTICE in json.dumps(record.get("attachment"))]
    if len(notices) != 1:
        problems.append(f"expected one disk notice, found {len(notices)}")
    elif not str(notices[0].get("toolUseID", "")).startswith("repl_"):
        problems.append("the disk notice did not arrive on a script call's hook")
    if observed.get("denied_delivered"):
        problems.append("the denied MCP call delivered mail")
    denial = " ".join(replies(transcript, "LIFECYCLE-D-DONE"))
    if not re.search(r'mcp_error\W*:\s*"(?:[^"\\]|\\.)*?(not a function|undefined|denied)', denial):
        problems.append("the denied MCP call did not reach the script as a missing or denied tool")
    if any(hook.get("tool") == DENIED_MCP and hook.get("event") == "PostToolUse" for hook in hooks):
        problems.append("PostToolUse fired for the denied MCP call")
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


def fixture_hook() -> Path | str:
    """Build usr-hook with the fixture feature, which reads its free-space counter from HOOK_FASTPATH_AVAILABLE.

    Returns the binary, or why it could not be built."""
    target = ROOT / ".work/hook-fastpath/target-fixture"
    try:
        result = subprocess.run(["cargo", "build", "--quiet", "--release", "--locked", "--features", "fixture",
                                 "--manifest-path", str(ROOT / "tools/usr-hook/Cargo.toml")],
                                env={**os.environ, "CARGO_TARGET_DIR": str(target)}, capture_output=True, text=True, timeout=900)
    except FileNotFoundError:
        return "cargo is not on PATH"
    except subprocess.TimeoutExpired:
        return "the fixture usr-hook build exceeded 900 s"
    if result.returncode != 0:
        return "the fixture usr-hook build failed: " + result.stderr.strip()[-400:]
    return target / "release/usr-hook"


def restrict(workspace: Path, binary: Path, state: Path) -> None:
    """Deny one agent-mail MCP tool and add a disk hook that always reads a low counter.

    The fixture hook keeps its own state: the user's disk hook reads the real, healthy counter and clears a shared claim."""
    path = workspace / ".claude/settings.json"
    settings = json.loads(path.read_text())
    settings["permissions"]["deny"].append(DENIED_MCP)
    command = f"env HOOK_FASTPATH_AVAILABLE={LOW_AVAILABLE} XDG_STATE_HOME={shlex.quote(str(state / 'disk-fixture'))} {shlex.quote(str(binary))} disk"
    settings["hooks"]["PostToolUse"].append({"matcher": "Bash|Edit|Write", "hooks": [{"type": "command", "command": command}]})
    path.write_text(json.dumps(settings, indent=2))


def late_results(transcript: Sequence[Mapping[str, Any]]) -> list[str]:
    """Completion notices for a command a script started: a new turn when idle, a queued command when busy."""
    texts = [(record.get("message") or {}).get("content") if record.get("type") == "user"
             else (record.get("attachment") or {}).get("prompt") if record.get("type") == "attachment"
             and (record.get("attachment") or {}).get("type") == "queued_command" else None for record in transcript]
    return [text for text in texts if isinstance(text, str) and text.startswith("<task-notification>")
            and "<tool-use-id>repl_" in text and "<status>completed</status>" in text]


def idle(transcript: Sequence[Mapping[str, Any]]) -> bool:
    """True when the model's last reply ended its turn after the last prompt or notification."""
    for record in reversed(transcript):
        if record.get("type") == "user" and isinstance((record.get("message") or {}).get("content"), str):
            return False
        if record.get("type") == "assistant" and not record.get("isVirtual"):
            return bool((record.get("message") or {}).get("stop_reason") == "end_turn")
    return False


def sleeping() -> bool:
    return subprocess.run(["pgrep", "-f", f"^{SLEEP}$"], capture_output=True).returncode == 0


def run(root: Path) -> tuple[list[str], dict[str, Any], list[dict[str, Any]], list[dict[str, Any]]]:
    binary = fixture_hook()
    if isinstance(binary, str):
        return [f"gate: {binary}"], {}, [], []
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
    restrict(workspace, binary, state)
    hub = subprocess.Popen([str(AGENT_MAIL), "hub", "--listen", f"127.0.0.1:{port}", "--state", str(root / "hub")], env=env,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    observed: dict[str, Any] = {"mail_token": "MAILTOKEN-" + secrets.token_hex(4), "ask_token": "ASKTOKEN-" + secrets.token_hex(4),
                                "deny_token": "DENYTOKEN-" + secrets.token_hex(4)}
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

        def notified() -> bool:
            return any(late_results(journey.records(path)) for path in journey.transcripts(workspace))

        session.wait(notified, 90)
        session.wait(lambda: idle([r for p in journey.transcripts(workspace) for r in journey.records(p)]), 120)
        session.pump(3)
        session.send(TURN_DENY % observed["deny_token"])
        session.wait(lambda: found("LIFECYCLE-D-DONE"), 180)
        inbox = json.dumps([mail(env, SENDER, "pending"), mail(env, SENDER, "list")])
        observed["denied_delivered"] = observed["deny_token"] in inbox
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
                          "replies": [text[:600] for marker in ("LIFECYCLE-1-DONE", "LIFECYCLE-D-DONE", "LIFECYCLE-3-DONE", "LIFECYCLE-4-DONE")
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
