"""Actual harness protocol check: the installed Claude Code CLI, a scripted loopback model, production hooks.

The fake Anthropic Messages API answers the first request with a Bash tool call, the second with a
Write tool call and the third with text. Claude Code runs the real tools and dispatches the
production hook commands from dotfiles/base/.claude/settings.json in a scratch HOME. The check
then reads what Claude Code sent back to the model: each hook's additionalContext must arrive
exactly where the reference contract puts it. No request leaves loopback.
"""
from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass, field
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import shutil
import subprocess
import threading

import replay

HARNESSES = ("claude",)
MAIL_TEXT = "harness mail"
LATE_MAIL = "late harness mail"


@dataclass
class Model:
    """Scripted Messages API: Bash, then Write, then end_turn; records every request body."""

    target: str
    on_first: Callable[[], None]
    requests: list[dict[str, object]] = field(default_factory=list)

    def reply(self, body: dict[str, object]) -> tuple[list[dict[str, object]], str]:
        turns = sum(1 for m in body.get("messages", []) if isinstance(m, dict) and m.get("role") == "assistant")
        if turns == 0:
            return [{"type": "tool_use", "id": "toolu_bash", "name": "Bash",
                     "input": {"command": "printf journey", "description": "print"}}], "tool_use"
        if turns == 1:
            return [{"type": "tool_use", "id": "toolu_write", "name": "Write",
                     "input": {"file_path": self.target, "content": "x = 1\n"}}], "tool_use"
        return [{"type": "text", "text": "done"}], "end_turn"


def serve(model: Model) -> ThreadingHTTPServer:
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: object) -> None:
            pass

        def do_GET(self) -> None:
            self.send_response(404)
            self.end_headers()

        def do_POST(self) -> None:
            body = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
            if not self.path.startswith("/v1/messages") or "count_tokens" in self.path:
                data = b'{"input_tokens": 10}'
                self.send_response(200)
                self.send_header("content-type", "application/json")
                self.send_header("content-length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return
            model.requests.append(body)
            if len(model.requests) == 1:
                model.on_first()
            blocks, stop = model.reply(body)
            message = {"id": f"msg_{len(model.requests)}", "type": "message", "role": "assistant", "model": body.get("model"),
                       "content": [], "stop_reason": None, "stop_sequence": None, "usage": {"input_tokens": 10, "output_tokens": 1}}
            if not body.get("stream"):
                data = json.dumps({**message, "content": blocks, "stop_reason": stop}).encode()
                self.send_response(200)
                self.send_header("content-type", "application/json")
                self.send_header("content-length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return
            self.send_response(200)
            self.send_header("content-type", "text/event-stream")
            self.end_headers()

            def event(name: str, data: dict[str, object]) -> None:
                self.wfile.write(f"event: {name}\ndata: {json.dumps(data)}\n\n".encode())

            event("message_start", {"type": "message_start", "message": message})
            for index, block in enumerate(blocks):
                if block["type"] == "text":
                    event("content_block_start", {"type": "content_block_start", "index": index, "content_block": {"type": "text", "text": ""}})
                    delta = {"type": "text_delta", "text": block["text"]}
                else:
                    event("content_block_start", {"type": "content_block_start", "index": index,
                                                  "content_block": {**block, "input": {}}})
                    delta = {"type": "input_json_delta", "partial_json": json.dumps(block["input"])}
                event("content_block_delta", {"type": "content_block_delta", "index": index, "delta": delta})
                event("content_block_stop", {"type": "content_block_stop", "index": index})
            event("message_delta", {"type": "message_delta", "delta": {"stop_reason": stop, "stop_sequence": None},
                                    "usage": {"output_tokens": 5}})
            event("message_stop", {"type": "message_stop"})
            self.wfile.flush()

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def tool_call_hooks(settings: dict[str, object]) -> dict[str, object]:
    """The production hook groups the campaign owns; session hooks (worktrees, instructions) are out of scope."""
    kept: dict[str, list[object]] = {}
    for event, groups in replay.as_object(settings.get("hooks"), "claude hooks").items():
        assert isinstance(groups, list)
        for group in groups:
            hooks = [{**h, "command": replay.counters_command(h["command"])}
                     if replay.classify(h["command"], event) == "disk" else h
                     for h in group["hooks"] if replay.classify(h["command"], event) != "session"]
            if hooks:
                kept.setdefault(event, []).append({**group, "hooks": hooks})
    return kept


def text_of(request: dict[str, object]) -> str:
    return json.dumps(request.get("messages", []))


@dataclass(frozen=True)
class HarnessRun:
    harness: str
    version: str
    variant: str
    model_requests: int
    python_starts: int
    seconds: float


def run(harness: str, native: str | None, root: str, hub: replay.Hub) -> HarnessRun:
    if harness != "claude":
        raise replay.Invalid(f"no native protocol fixture for {harness}")
    client = shutil.which("claude", path=os.path.expanduser("~/.local/bin"))
    if not client:
        raise replay.Invalid("Claude Code is not installed at ~/.local/bin/claude")
    version = subprocess.run([client, "--version"], capture_output=True, text=True, timeout=60).stdout.strip()
    variant = "native" if native else "missing-binary"
    session = f"harness-{harness}-{variant}"
    world = replay.World(os.path.join(root, f"harness-{harness}-{variant}"), hub, native)
    world.count_python()
    world.enroll()
    world.mail("sender", "send", f"{replay.MAIL_HOST}/{session}", MAIL_TEXT)
    settings = replay.read_table(replay.HOOK_CONFIGS["claude"])
    os.makedirs(os.path.join(world.home, ".claude"), exist_ok=True)
    with open(os.path.join(world.home, ".claude/settings.json"), "w", encoding="utf-8") as stream:
        json.dump({"hooks": tool_call_hooks(settings)}, stream)
    target = os.path.join(world.repo, "journey.py")
    model = Model(target, lambda: world.mail("sender", "send", f"{replay.MAIL_HOST}/{session}", LATE_MAIL))
    server = serve(model)
    env = {**world.env, "CLAUDE_CONFIG_DIR": os.path.join(world.home, ".claude"),
           "ANTHROPIC_BASE_URL": f"http://127.0.0.1:{server.server_address[1]}", "ANTHROPIC_API_KEY": "sk-ant-loopback",
           "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_AUTOUPDATER": "1", "DISABLE_TELEMETRY": "1",
           "AGENT_MAIL_SESSION": session, "HOOK_FASTPATH_AVAILABLE": str(replay.LOW),
           "HOOK_FASTPATH_STATVFS": replay.STATVFS_PRELUDE}
    try:
        result = replay.execute([client, "-p", "run the journey", "--allowedTools", "Bash,Write", "--output-format", "json"],
                                b"", env, world.repo)
    finally:
        server.shutdown()
    if result.exit_code != 0:
        raise replay.Invalid(f"{harness} exited {result.exit_code}: {result.stderr[-500:]!r}")
    if json.loads(result.stdout).get("result") != "done":
        raise replay.Invalid(f"{harness} did not finish the scripted turn")
    with open(target, encoding="utf-8") as stream:
        if stream.read() != "x = 1\n":
            raise replay.Invalid("the Write tool did not run")
    if len(model.requests) != 3:
        raise replay.Invalid(f"{len(model.requests)} model requests, expected 3")
    first, after_bash, after_write = (text_of(r) for r in model.requests)
    notice = "System disk pressure: "
    if first.count(notice) != 1 or after_bash.count(notice) != 1 or after_write.count(notice) != 1:
        raise replay.Invalid("the SessionStart disk notice did not reach the model exactly once")
    if f"]: {MAIL_TEXT}" not in first or LATE_MAIL in first:
        raise replay.Invalid("mail queued before the prompt was not delivered by UserPromptSubmit")
    if after_bash.count(LATE_MAIL) != 1 or after_write.count(LATE_MAIL) != 1:
        raise replay.Invalid("mail that arrived during the turn was not delivered exactly once by PostToolUse")
    standards = "Coding standards now apply to this session's edits: "
    if standards in after_bash or after_write.count(standards) != 1 or "`python`" not in after_write:
        raise replay.Invalid("the standards notice for the Write did not reach the model exactly once")
    starts = world.python_spawns()
    if native and starts:
        raise replay.Invalid(f"{starts} python3 starts with usr-hook installed; every hook path should be native")
    return HarnessRun(harness, version, variant, len(model.requests), starts, round(result.wall, 3))
