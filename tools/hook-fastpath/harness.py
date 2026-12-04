"""Actual harness protocol check: an installed harness CLI, a scripted loopback model, production hooks.

A fake model API (Anthropic Messages for Claude Code, OpenAI Responses for Codex) answers the
first request with a shell tool call, the second with a file edit (Write, or Codex's native
apply_patch) and the third with text. The harness runs the real tools and dispatches the
production tool-call hooks in a scratch HOME. The check then reads what the harness sent back to
the model: each hook's additionalContext must arrive exactly where the reference contract puts
it. No request leaves loopback.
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

HARNESSES = ("claude", "codex")
MAIL_TEXT = "harness mail"
LATE_MAIL = "late harness mail"


@dataclass
class Model:
    """Scripted Messages API: Bash, then Write, then end_turn; records every request body."""

    target: str
    on_first: Callable[[], None]
    requests: list[dict[str, object]] = field(default_factory=list)

    def reply(self, body: dict[str, object]) -> tuple[list[dict[str, object]], str]:
        turns = sum(1 for m in replay.objects(body.get("messages"), "messages") if m.get("role") == "assistant")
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


@dataclass
class CodexModel:
    """Scripted Responses API: exec_command, then the native apply_patch tool, then a message."""

    requests: list[dict[str, object]] = field(default_factory=list)

    def reply(self, body: dict[str, object]) -> dict[str, object]:
        calls = sum(1 for item in replay.objects(body.get("input"), "input")
                    if item.get("type") in ("function_call_output", "custom_tool_call_output"))
        if calls == 0:
            return {"type": "function_call", "id": "fc_1", "call_id": "call_1", "name": "exec_command",
                    "arguments": json.dumps({"cmd": "printf journey"})}
        if calls == 1:
            return {"type": "custom_tool_call", "id": "ctc_2", "call_id": "call_2", "name": "apply_patch",
                    "input": "*** Begin Patch\n*** Add File: journey.py\n+x = 1\n*** End Patch\n"}
        return {"type": "message", "id": "msg_3", "role": "assistant",
                "content": [{"type": "output_text", "text": "done", "annotations": []}]}


def serve_codex(model: CodexModel) -> ThreadingHTTPServer:
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: object) -> None:
            pass

        def do_GET(self) -> None:
            self.send_response(404)
            self.end_headers()

        def do_POST(self) -> None:
            body = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
            if not self.path.endswith("/responses"):
                self.send_response(404)
                self.end_headers()
                return
            model.requests.append(body)
            item = model.reply(body)
            identity = f"resp_{len(model.requests)}"
            self.send_response(200)
            self.send_header("content-type", "text/event-stream")
            self.end_headers()
            usage = {"input_tokens": 10, "input_tokens_details": {"cached_tokens": 0}, "output_tokens": 5,
                     "output_tokens_details": {"reasoning_tokens": 0}, "total_tokens": 15}
            for data in ({"type": "response.created", "response": {"id": identity}},
                         {"type": "response.output_item.done", "output_index": 0, "item": item},
                         {"type": "response.completed", "response": {"id": identity, "usage": usage}}):
                self.wfile.write(f"event: {data['type']}\ndata: {json.dumps(data)}\n\n".encode())
            self.wfile.flush()

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def codex_config(path: str, port: int) -> str:
    """Loopback provider plus the production tool-call hooks, each trusted under this config path."""
    hooks = replay.as_object(replay.read_table(replay.CODEX_CONFIG).get("hooks"), "codex hooks")
    lines = ['model = "gpt-6.1-terra"', 'model_provider = "loopback"', 'approval_policy = "never"',
             'sandbox_mode = "danger-full-access"', "", "[model_providers.loopback]", 'name = "loopback"',
             f'base_url = "http://127.0.0.1:{port}/v1"', 'wire_api = "responses"', 'env_key = "LOOPBACK_KEY"',
             "request_max_retries = 0", "stream_max_retries = 0", ""]
    trust = []
    for event, groups in hooks.items():
        if event == "state":
            continue
        kept = 0
        for group in replay.objects(groups, f"hooks.{event}"):
            entries = [h for h in replay.objects(group.get("hooks"), f"hooks.{event} group") if replay.classify(str(h["command"]), event) != "session"]
            if not entries:
                continue
            lines.append(f"[[hooks.{event}]]")
            if "matcher" in group:
                lines.append(f"matcher = {json.dumps(group['matcher'])}")
            for index, hook in enumerate(entries):
                if replay.classify(str(hook["command"]), event) == "disk":
                    hook = {**hook, "command": replay.counters_command(str(hook["command"]))}
                lines.append(f"[[hooks.{event}.hooks]]")
                lines.extend(f"{key} = {json.dumps(value)}" for key, value in hook.items())
                digest = replay.codex_trust_hash(event, group, hook)
                trust.append(f'[hooks.state."{path}:{replay.snake(event)}:{kept}:{index}"]\ntrusted_hash = "sha256:{digest}"')
            kept += 1
            lines.append("")
    return "\n".join(lines + trust) + "\n"


def tool_call_hooks(settings: dict[str, object]) -> dict[str, list[object]]:
    """The production hook groups the campaign owns; session hooks (worktrees, instructions) are out of scope."""
    kept: dict[str, list[object]] = {}
    for event, groups in replay.as_object(settings.get("hooks"), "claude hooks").items():
        for group in replay.objects(groups, f"claude hooks.{event}"):
            hooks = [{**h, "command": replay.counters_command(str(h["command"]))}
                     if replay.classify(str(h["command"]), event) == "disk" else h
                     for h in replay.objects(group.get("hooks"), f"claude hooks.{event} group")
                     if replay.classify(str(h["command"]), event) != "session"]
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


def input_text(request: dict[str, object]) -> str:
    return json.dumps(request.get("input", []))


def run_codex(native: str | None, root: str, hub: replay.Hub) -> HarnessRun:
    client = shutil.which("codex", path=os.path.expanduser("~/.local/bin"))
    if not client:
        raise replay.Invalid("Codex is not installed at ~/.local/bin/codex")
    version = subprocess.run([client, "--version"], capture_output=True, text=True, timeout=60).stdout.strip()
    variant = "native" if native else "missing-binary"
    world = replay.World(os.path.join(root, f"harness-codex-{variant}"), hub, native)
    world.count_python()
    model = CodexModel()
    server = serve_codex(model)
    codex_home = os.path.join(world.home, ".codex")
    os.makedirs(codex_home)
    config = os.path.join(codex_home, "config.toml")
    with open(config, "w", encoding="utf-8") as stream:
        stream.write(codex_config(config, server.server_address[1]))
    env = {**world.env, "CODEX_HOME": codex_home, "LOOPBACK_KEY": "loopback", "SHELL": "/bin/sh",
           "HOOK_FASTPATH_AVAILABLE": str(replay.LOW), "HOOK_FASTPATH_STATVFS": replay.STATVFS_PRELUDE}
    try:
        result = replay.execute([client, "exec", "--skip-git-repo-check", "--dangerously-bypass-approvals-and-sandbox",
                                 "run the journey"], b"", env, world.repo)
    finally:
        server.shutdown()
    if result.exit_code != 0:
        raise replay.Invalid(f"codex exited {result.exit_code}: {result.stderr[-500:]!r}")
    if len(model.requests) != 3:
        raise replay.Invalid(f"{len(model.requests)} model requests, expected 3: {result.stdout[-400:]!r}")
    try:
        with open(os.path.join(world.repo, "journey.py"), encoding="utf-8") as stream:
            patched = stream.read() == "x = 1\n"
    except FileNotFoundError:
        patched = False
    if not patched:
        raise replay.Invalid(f"the apply_patch tool did not run: {input_text(model.requests[-1])[-400:]}")
    first, after_bash, after_patch = (input_text(r) for r in model.requests)
    notice = "System disk pressure: "
    if first.count(notice) != 1 or after_bash.count(notice) != 1 or after_patch.count(notice) != 1:
        raise replay.Invalid("the SessionStart disk notice did not reach the model exactly once")
    standards = "Coding standards now apply to this session's edits: "
    if standards in after_bash or after_patch.count(standards) != 1:
        raise replay.Invalid("the standards notice for apply_patch did not reach the model exactly once")
    if "`portability`" in after_patch or "`python`" not in after_patch:
        raise replay.Invalid("the standards notice named the wrong standards")
    starts = world.python_spawns()
    if native and starts:
        raise replay.Invalid(f"{starts} python3 starts with usr-hook installed; every hook path should be native")
    return HarnessRun("codex", version, variant, len(model.requests), starts, round(result.wall, 3))


def run(harness: str, native: str | None, root: str, hub: replay.Hub) -> HarnessRun:
    if harness == "codex":
        return run_codex(native, root, hub)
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
