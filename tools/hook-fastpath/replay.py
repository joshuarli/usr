#!/usr/bin/env python3
"""Replay production hook events against the reference hooks.

check: offline conformance of every per-tool-call subprocess hook registered by an
enabled harness, judged on exit status, output, stderr, state files and hub requests,
plus an emulated Claude/Codex tool lifecycle through the real hook chain.
bench: validated timings of the same hooks beside spawn, shell, interpreter and
import floors.
"""
from __future__ import annotations

import argparse
from collections.abc import Callable, Generator
from contextlib import contextmanager, nullcontext
from dataclasses import asdict, dataclass, field, replace
import hashlib
import importlib.util
import json
import os
import platform
import random
import re
import resource
import selectors
import shlex
import shutil
import signal
import socket
import statistics
import subprocess
import sys
import tempfile
import threading
import time
import tomllib
from typing import Literal

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BASE = os.path.join(ROOT, "dotfiles/base")
WORK = os.path.join(ROOT, ".work/hook-fastpath")
MAIL = os.path.join(BASE, ".local/bin/agent-mail")
THRESHOLD = 16 * 2**30
BLOCK_SIZE = 4096
LOW = THRESHOLD - BLOCK_SIZE
HEALTHY = THRESHOLD
GUARD_REASON = "Devin sessions delegate only through native run_subagent subagents; pi-subagent-bridge is banned by policy."
MAIL_HOST = "fixture"
HOOK_TIMEOUT = 30
NATIVE_CRATE = os.path.join(ROOT, "tools/usr-hook")
LINKS = {
    ".local/bin/agent-disk-pressure": "dotfiles/base/.local/bin/agent-disk-pressure",
    ".local/bin/standards": "dotfiles/base/.local/bin/standards",
    ".local/bin/agent-mail": "dotfiles/base/.local/bin/agent-mail",
    ".config/devin/hooks/pi-bridge-guard.py": "dotfiles/base/.config/devin/hooks/pi-bridge-guard.py",
}
STATVFS_PRELUDE = """\
import os, runpy, sys
available = int(os.environ["HOOK_FASTPATH_AVAILABLE"])
counters = os.statvfs_result((4096, 4096, 2**41 // 4096, available // 4096, available // 4096, 0, 0, 0, 0, 255))
os.statvfs = lambda path: counters
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
"""


class Invalid(Exception):
    pass


@dataclass(frozen=True)
class Registration:
    harness: str
    event: str
    matcher: str | None
    command: str
    component: str


REFERENCE_COMMANDS = {
    "disk": 'python3 -I -S "$HOME/.local/bin/agent-disk-pressure" hook',
    "standards": 'python3 -I -S "$HOME/.local/bin/standards" hook',
    "guard": 'python3 "$HOME/.config/devin/hooks/pi-bridge-guard.py"',
    "shellrule": "true",
}
MAIL_EVENTS = ("PostToolUse", "UserPromptSubmit", "Stop")
COMPONENTS = ("disk", "standards", "mail", "guard", "shellrule")


def reference_command(component: str, event: str) -> str:
    """The Python hook command each harness registered before the native fast path."""
    return f"agent-mail hook {event}" if component == "mail" else REFERENCE_COMMANDS[component]


def native_command(component: str, event: str) -> str:
    """The production hook command: exec usr-hook when installed, else the reference.

    An installed binary that cannot start fails loudly (the shell exits nonzero with a diagnostic) rather than
    paying a fork on every call to catch that status; sync's doctor verifies the installed binary.
    """
    args = f"mail {event}" if component == "mail" else component
    return f'h="$HOME/.local/bin/usr-hook"; [ -x "$h" ] && exec "$h" {args}; exec {reference_command(component, event)}'


SESSION_HOOKS = {
    "worktree-create", "worktree-remove",
    'python3 -I -S "$HOME/.local/bin/agent-instructions.py" claude',
    'python3 -I -S "$HOME/.local/bin/agent-instructions.py" codex',
    '"$HOME/.local/bin/codex-campaign-closeout.py" hook',
}
SESSION_EVENTS = {"SessionStart", "SubagentStart", "WorktreeCreate", "WorktreeRemove", "Stop", "UserPromptSubmit"}


def classify(command: str, event: str) -> str:
    for component in COMPONENTS:
        events = MAIL_EVENTS if component == "mail" else (event,)
        if any(command in (reference_command(component, e), native_command(component, e)) for e in events if e == event):
            return component
    if command in SESSION_HOOKS and event in SESSION_EVENTS:
        return "session"
    raise Invalid(f"unaccounted hook command on {event}: {command}")


def as_object(value: object, what: str) -> dict[str, object]:
    if not isinstance(value, dict) or not all(isinstance(key, str) for key in value):
        raise Invalid(f"{what} is not an object")
    return {str(key): item for key, item in value.items()}


def objects(value: object, what: str) -> list[dict[str, object]]:
    if not isinstance(value, list):
        raise Invalid(f"{what} is not a list")
    return [as_object(item, what) for item in value]


def hook_groups(harness: str, hooks: object) -> list[Registration]:
    found = []
    for event, groups in as_object(hooks, f"{harness} hooks").items():
        if event == "state":
            continue
        if not isinstance(groups, list):
            raise Invalid(f"{harness}: hooks.{event} is not a list")
        for group in groups:
            fields = as_object(group, f"{harness} {event} hook group")
            matcher, entries = fields.get("matcher"), fields.get("hooks")
            if not isinstance(entries, list) or not (matcher is None or isinstance(matcher, str)):
                raise Invalid(f"{harness}: malformed hook group on {event}")
            for entry in entries:
                hook = as_object(entry, f"{harness} {event} hook")
                command = hook.get("command")
                if hook.get("type") != "command" or not isinstance(command, str):
                    raise Invalid(f"{harness}: unsupported hook on {event}")
                found.append(Registration(harness, event, matcher, command, classify(command, event)))
    return found


def read_table(relative: str) -> dict[str, object]:
    with open(os.path.join(ROOT, relative), "rb") as stream:
        data = tomllib.load(stream) if relative.endswith(".toml") else json.load(stream)
    return as_object(data, relative)


HOOK_CONFIGS = {
    "claude": "dotfiles/base/.claude/settings.json",
    "codex": "dotfiles/base/.codex/config.toml",
    "devin": "dotfiles/base/.config/devin/config.json",
    "devin-free": "dotfiles/base/.config/devin/config.json",
}
IN_PROCESS = {"pi": ("dotfiles/base/.pi/agent/extensions/git-execution-guard.js", "dotfiles/base/.pi/agent/extensions/disk-pressure.js")}
NO_HOOKS = {"opencode", "opencode-go", "antigravity", "copilot", "fx", "muse"}


CODEX_CONFIG = "dotfiles/base/.codex/config.toml"
CODEX_STATE = re.compile(r'(\[hooks\.state\."[^"]*:([a-z_]+:\d+:\d+)"\]\ntrusted_hash = ")sha256:([0-9a-f]{64})(")')


def snake(event: str) -> str:
    return re.sub(r"(?<!^)(?=[A-Z])", "_", event).lower()


def codex_trust_hashes() -> dict[str, str]:
    """Codex's trust hash for each configured hook, keyed by `event:group:hook` (verified against Codex 0.173 hooks/list)."""
    hooks = as_object(read_table(CODEX_CONFIG).get("hooks"), "codex hooks")
    found = {}
    for event, groups in hooks.items():
        if event == "state" or not isinstance(groups, list):
            continue
        for g, group in enumerate(objects(groups, f"codex hooks.{event}")):
            for i, hook in enumerate(objects(group.get("hooks"), f"codex hooks.{event} group")):
                found[f"{snake(event)}:{g}:{i}"] = codex_trust_hash(event, group, hook)
    return found


def codex_trust_hash(event: str, group: dict[str, object], hook: dict[str, object]) -> str:
    normalized: dict[str, object] = {"event_name": snake(event), "hooks": [{"async": False, **hook}]}
    if "matcher" in group:
        normalized["matcher"] = group["matcher"]
    return hashlib.sha256(json.dumps(normalized, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode()).hexdigest()


def codex_trust_drift() -> list[str]:
    """Trusted Codex hooks whose definition changed: Codex silently skips them until re-trusted."""
    expected = codex_trust_hashes()
    with open(os.path.join(ROOT, CODEX_CONFIG), encoding="utf-8") as stream:
        text = stream.read()
    trusted = {match[2] for match in CODEX_STATE.finditer(text)}
    drift = [f"{match[2]} trusts sha256:{match[3][:12]}, definition is sha256:{expected.get(match[2], 'missing')[:12]}"
             for match in CODEX_STATE.finditer(text) if expected.get(match[2]) != match[3]]
    return drift + [f"{key} has no trust entry" for key in expected if key not in trusted]


def write_codex_trust() -> int:
    expected = codex_trust_hashes()
    path = os.path.join(ROOT, CODEX_CONFIG)
    with open(path, encoding="utf-8") as stream:
        text = stream.read()
    updated = CODEX_STATE.sub(lambda m: m[1] + "sha256:" + expected.get(m[2], m[3]) + m[4], text)
    with open(path, "w", encoding="utf-8") as stream:
        stream.write(updated)
    return sum(a != b for a, b in zip(text.splitlines(), updated.splitlines()))


def subprocess_hooks(harness: str) -> list[Registration]:
    return hook_groups(harness, read_table(HOOK_CONFIGS[harness]).get("hooks"))


@dataclass(frozen=True)
class HarnessHooks:
    harness: str
    kind: Literal["disabled", "none", "in-process", "subprocess"]
    registrations: tuple[Registration, ...] = ()
    sources: tuple[str, ...] = ()


def inventory() -> list[HarnessHooks]:
    rows = []
    for harness, enabled in sorted(read_table("harnesses.json").items()):
        if enabled is not True:
            rows.append(HarnessHooks(harness, "disabled"))
        elif harness in HOOK_CONFIGS:
            rows.append(HarnessHooks(harness, "subprocess", tuple(subprocess_hooks(harness))))
        elif harness in IN_PROCESS:
            missing = [path for path in IN_PROCESS[harness] if not os.path.isfile(os.path.join(ROOT, path))]
            if missing:
                raise Invalid(f"{harness}: in-process extension missing: {missing}")
            rows.append(HarnessHooks(harness, "in-process", sources=IN_PROCESS[harness]))
        elif harness in NO_HOOKS:
            rows.append(HarnessHooks(harness, "none"))
        else:
            raise Invalid(f"unaccounted harness switch: {harness}")
    return rows


def production_command(component: str, event: str) -> str:
    owner = "devin" if component == "guard" else "claude"
    for registration in subprocess_hooks(owner):
        if registration.component == component and (component != "mail" or registration.event == event):
            return registration.command
    raise Invalid(f"no production registration for {component} on {event}")


def cut_over(component: str) -> list[Registration]:
    """Every registration of the component, each of which must already run the native command."""
    found = [r for row in inventory() for r in row.registrations if r.component == component]
    stale = [f"{r.harness} {r.event}" for r in found if r.command != native_command(component, r.event)]
    if not found or stale:
        raise Invalid(f"{component} is not cut over to usr-hook: {', '.join(stale) or 'no registrations'}")
    return found


Variant = Literal["reference", "native", "missing-binary", "corrupt-binary", "stale-reference"]


def build_native(fixture: bool) -> str:
    """Release-build usr-hook; fixture builds read controlled statvfs counters from the environment."""
    target = os.path.join(WORK, "target-fixture" if fixture else "target")
    command = ["cargo", "build", "--quiet", "--release", "--locked", "--manifest-path", os.path.join(NATIVE_CRATE, "Cargo.toml")]
    result = subprocess.run(command + (["--features", "fixture"] if fixture else []),
                            env={**os.environ, "CARGO_TARGET_DIR": target}, capture_output=True, text=True)
    if result.returncode != 0:
        raise Invalid("usr-hook build failed:\n" + result.stderr[-4000:])
    return os.path.join(target, "release/usr-hook")


def counters_command(command: str) -> str:
    target = '"$HOME/.local/bin/agent-disk-pressure"'
    if target not in command:
        raise Invalid(f"disk command does not name the installed tool: {command}")
    return command.replace(target, '-c "$HOOK_FASTPATH_STATVFS" ' + target, 1)


class Proxy:
    """Loopback TCP relay that counts client connections; urllib opens one per request."""

    def __init__(self, upstream: int) -> None:
        self.upstream = upstream
        self.server = socket.create_server(("127.0.0.1", 0))
        self.port = self.server.getsockname()[1]
        self.connections = 0
        self.lock = threading.Lock()
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self) -> None:
        while True:
            try:
                client, _ = self.server.accept()
            except OSError:
                return
            with self.lock:
                self.connections += 1
            threading.Thread(target=self.relay, args=(client,), daemon=True).start()

    def relay(self, client: socket.socket) -> None:
        try:
            upstream = socket.create_connection(("127.0.0.1", self.upstream))
        except OSError:
            client.close()
            return
        peers = {client: upstream, upstream: client}
        with client, upstream, selectors.DefaultSelector() as selector:
            for sock in peers:
                selector.register(sock, selectors.EVENT_READ)
            try:
                while selector.get_map():
                    for key, _ in selector.select():
                        source = key.fileobj
                        assert isinstance(source, socket.socket)
                        data = source.recv(65536)
                        if data:
                            peers[source].sendall(data)
                        else:
                            selector.unregister(source)
                            peers[source].shutdown(socket.SHUT_WR)
            except OSError:
                return

    def count(self) -> int:
        with self.lock:
            return self.connections

    def close(self) -> None:
        self.server.close()


def free_port() -> int:
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


@dataclass
class Hub:
    enrollment: bytes
    proxy: Proxy


@contextmanager
def mail_hub(scratch: str) -> Generator[Hub, None, None]:
    state = os.path.join(scratch, "hub")
    port = free_port()
    env = minimal_env(os.path.join(scratch, "hub-home"))
    subprocess.run([MAIL, "enroll", "--state", state, "--host", MAIL_HOST, "--url", f"http://127.0.0.1:{port}"],
                   env=env, check=True, capture_output=True)
    process = subprocess.Popen([MAIL, "hub", "--listen", f"127.0.0.1:{port}", "--state", state],
                               env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    proxy = None
    try:
        for _ in range(200):
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=0.1):
                    break
            except OSError:
                if process.poll() is not None:
                    _, stderr = process.communicate()
                    raise Invalid("mail hub exited: " + stderr.decode(errors="replace")) from None
                time.sleep(0.025)
        else:
            raise Invalid("mail hub did not start")
        proxy = Proxy(port)
        with open(os.path.join(state, "enrollments", MAIL_HOST + ".json"), "rb") as stream:
            enrollment = json.loads(stream.read())
        enrollment["url"] = f"http://127.0.0.1:{proxy.port}"
        yield Hub(json.dumps(enrollment).encode(), proxy)
    finally:
        if proxy:
            proxy.close()
        process.terminate()
        process.communicate(timeout=10)


def minimal_env(home: str) -> dict[str, str]:
    return {
        "HOME": home,
        "PATH": os.path.join(home, ".local/bin") + os.pathsep + os.environ.get("PATH", "/usr/bin:/bin"),
        "XDG_CONFIG_HOME": os.path.join(home, ".config"),
        "XDG_STATE_HOME": os.path.join(home, ".local/state"),
        "XDG_CACHE_HOME": os.path.join(home, ".cache"),
        "TMPDIR": os.path.join(home, "tmp"),
        "LC_ALL": "C",
    }


class World:
    """One scratch home with the hook entry points linked as sync links them."""

    def __init__(self, root: str, hub: Hub | None, native: str | None = None) -> None:
        self.root = root
        self.home = os.path.join(root, "home")
        self.repo = os.path.join(root, "repo")
        self.hub = hub
        for relative, target in LINKS.items():
            path = os.path.join(self.home, relative)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            os.symlink(os.path.join(ROOT, target), path)
        os.makedirs(os.path.join(self.home, "tmp"))
        os.makedirs(os.path.join(self.repo, ".git"))
        self.env = minimal_env(self.home)
        self.python_log = os.path.join(root, "python-spawns.log")
        if native:
            os.symlink(native, os.path.join(self.home, ".local/bin/usr-hook"))

    def count_python(self) -> None:
        """Put a python3 first on PATH that records each start, so native paths can prove they spawn none."""
        real = shutil.which("python3")
        if not real:
            raise Invalid("python3 is not on PATH")
        shim = os.path.join(self.root, "shim")
        os.makedirs(shim)
        with open(os.path.join(shim, "python3"), "w", encoding="utf-8") as stream:
            stream.write(f'#!/bin/sh\necho x >> "{self.python_log}"\nexec "{real}" "$@"\n')
        os.chmod(os.path.join(shim, "python3"), 0o755)
        self.env["PATH"] = shim + os.pathsep + self.env["PATH"]

    def python_spawns(self) -> int:
        try:
            with open(self.python_log, encoding="utf-8") as stream:
                return len(stream.read().splitlines())
        except FileNotFoundError:
            return 0

    def enroll(self, url: str | None = None) -> None:
        assert self.hub is not None
        directory = os.path.join(self.home, ".config/agent-mail")
        os.makedirs(directory, mode=0o700)
        data = json.loads(self.hub.enrollment)
        if url:
            data["url"] = url
        path = os.path.join(directory, "host.json")
        descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(descriptor, "wb") as stream:
            stream.write(json.dumps(data).encode())

    def mail(self, session: str, *args: str) -> None:
        env = {**self.env, "PATH": minimal_env(self.home)["PATH"], "AGENT_MAIL_SESSION": session}
        subprocess.run([MAIL, *args, "--json"], env=env,
                       capture_output=True, check=True)

    def write(self, relative: str, text: str) -> str:
        path = os.path.join(self.repo, relative)
        with open(path, "w", encoding="utf-8") as stream:
            stream.write(text)
        return path

    def files(self) -> dict[str, bytes]:
        found = {}
        for top in (".local/state", ".cache", ".config"):
            for base, _, names in os.walk(os.path.join(self.home, top)):
                for name in names:
                    path = os.path.join(base, name)
                    if os.path.islink(path):
                        continue
                    with open(path, "rb") as stream:
                        found[os.path.relpath(path, self.home)] = stream.read()
        return found

    def requests(self) -> int:
        return self.hub.proxy.count() if self.hub else 0


@dataclass(frozen=True)
class Outcome:
    exit_code: int
    stdout: bytes
    stderr: bytes
    wall: float
    cpu: float


def execute(argv: list[str], stdin: bytes, env: dict[str, str], cwd: str) -> Outcome:
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    start = time.perf_counter()
    process = subprocess.run(argv, input=stdin, env=env, cwd=cwd, capture_output=True, timeout=HOOK_TIMEOUT)
    wall = time.perf_counter() - start
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    cpu = (after.ru_utime - before.ru_utime) + (after.ru_stime - before.ru_stime)
    return Outcome(process.returncode, process.stdout, process.stderr, wall, cpu)


def shell(command: str) -> list[str]:
    return ["/bin/sh", "-c", command]


Mutation = Callable[["Case", str], str]
OutputRule = Callable[[bytes], None]
StateRule = Callable[["World", dict[str, bytes], dict[str, bytes]], None]


def silent(stdout: bytes) -> None:
    if stdout.strip():
        raise Invalid(f"expected no output, got {len(stdout)} bytes")


def hook_json(stdout: bytes) -> dict[str, object]:
    try:
        data = json.loads(stdout)
    except ValueError:
        raise Invalid("output is not one JSON document") from None
    return as_object(data, "hook output")


def text_field(data: dict[str, object], key: str) -> str:
    value = data.get(key)
    if not isinstance(value, str):
        raise Invalid(f"{key} is not a string")
    return value


def context_text(stdout: bytes, event: str) -> str:
    data = hook_json(stdout)
    if set(data) != {"hookSpecificOutput"}:
        raise Invalid(f"unexpected hook output keys: {sorted(data)}")
    output = as_object(data["hookSpecificOutput"], "hookSpecificOutput")
    if set(output) != {"hookEventName", "additionalContext"}:
        raise Invalid(f"unexpected hookSpecificOutput keys: {sorted(output)}")
    if output["hookEventName"] != event:
        raise Invalid(f"hookEventName {output['hookEventName']!r}, expected {event!r}")
    return text_field(output, "additionalContext")


def context(event: str, *needles: str, prefix: str = "") -> OutputRule:
    def rule(stdout: bytes) -> None:
        text = context_text(stdout, event)
        if not text.startswith(prefix) or any(needle not in text for needle in needles):
            raise Invalid("additionalContext lacks the expected notice")
    return rule


def standards_notice(event: str, *names: str) -> OutputRule:
    listed = re.compile(r"`([a-z0-9-]+)` \(")
    prefix = "Coding standards now apply to this session's edits: "

    def rule(stdout: bytes) -> None:
        text = context_text(stdout, event)
        found = listed.findall(text)
        if not text.startswith(prefix) or found != sorted(names):
            raise Invalid(f"standards {found}, expected {sorted(names)}")
    return rule


def blocked(reason_prefix: str, *needles: str) -> OutputRule:
    def rule(stdout: bytes) -> None:
        data = hook_json(stdout)
        if set(data) != {"decision", "reason"} or data["decision"] != "block":
            raise Invalid(f"expected a block decision, got {sorted(data)}")
        reason = text_field(data, "reason")
        if not reason.startswith(reason_prefix) or any(needle not in reason for needle in needles):
            raise Invalid("block reason differs")
    return rule


SHELLRULE_REPLACEMENTS = {"grep": "rg", "egrep": "rg", "fgrep": "rg", "find": "fd", "jq": "jaq"}


def shellrule_denied(name: str) -> OutputRule:
    instead = SHELLRULE_REPLACEMENTS[name]

    def rule(stdout: bytes) -> None:
        data = hook_json(stdout)
        if set(data) != {"hookSpecificOutput"}:
            raise Invalid(f"unexpected hook output keys: {sorted(data)}")
        output = as_object(data["hookSpecificOutput"], "hookSpecificOutput")
        if set(output) != {"hookEventName", "permissionDecision", "permissionDecisionReason"}:
            raise Invalid(f"unexpected hookSpecificOutput keys: {sorted(output)}")
        if output["hookEventName"] != "PreToolUse" or output["permissionDecision"] != "deny":
            raise Invalid("shell rule did not deny the PreToolUse call")
        if not text_field(output, "permissionDecisionReason").startswith(f"Use {instead} instead of {name}:"):
            raise Invalid(f"deny reason does not name {instead} for {name}")
    return rule


def guard_block(stdout: bytes) -> None:
    if hook_json(stdout) != {"decision": "block", "reason": GUARD_REASON}:
        raise Invalid("guard output is not the policy block decision")


@dataclass(frozen=True)
class Case:
    name: str
    component: str
    event: str
    payload: Callable[[World], bytes]
    output: OutputRule
    files: Callable[[World], set[str]]
    state: StateRule | None = None
    setup: Callable[[World], None] | None = None
    exit_code: int = 0
    stderr: Callable[[bytes], bool] = lambda data: data == b""
    requests: int | None = None
    available: int | None = None
    env: dict[str, str] = field(default_factory=dict)
    mailbox: Literal["none", "hub", "unreachable"] = "none"
    session: str = ""
    fallback: bool = False
    native_only: bool = False

    def command(self, variant: Variant = "reference") -> str:
        if variant == "reference":
            command = reference_command(self.component, self.event)
        else:
            command = production_command(self.component, self.event)
        return counters_command(command) if self.available is not None else command

    def environment(self, world: World) -> dict[str, str]:
        env = dict(world.env)
        if self.available is not None:
            env["HOOK_FASTPATH_STATVFS"] = STATVFS_PRELUDE
            env["HOOK_FASTPATH_AVAILABLE"] = str(self.available)
        if self.session:
            env["AGENT_MAIL_SESSION"] = self.session
        env.update(self.env)
        return env


def event(name: str, **fields: object) -> Callable[[World], bytes]:
    return lambda world: json.dumps({"hook_event_name": name, "session_id": "s1", "cwd": world.repo, **fields}).encode()


def raw(data: bytes) -> Callable[[World], bytes]:
    return lambda world: data


def none(world: World) -> set[str]:
    return set()


def disk_dir() -> str:
    return ".local/state/usr-disk-pressure/" + hashlib.sha256(socket.gethostname().encode()).hexdigest()[:16]


def disk_files(*names: str) -> Callable[[World], set[str]]:
    return lambda world: {f"{disk_dir()}/{name}" for name in names}


def write_notice(stamp: object) -> Callable[[World], None]:
    def setup(world: World) -> None:
        directory = os.path.join(world.home, disk_dir())
        os.makedirs(directory, mode=0o700)
        value = time.time() + stamp if isinstance(stamp, (int, float)) else stamp
        with open(os.path.join(directory, "notice.json"), "w", encoding="utf-8") as stream:
            stream.write(value if isinstance(value, str) else json.dumps({"version": 1, "notified_at": value}) + "\n")
    return setup


def notice_claimed(fresh: bool) -> StateRule:
    def rule(world: World, before: dict[str, bytes], after: dict[str, bytes]) -> None:
        key = f"{disk_dir()}/notice.json"
        if not fresh:
            if after[key] != before[key]:
                raise Invalid("suppressed notice rewrote the shared claim")
            return
        data = json.loads(after[key])
        if data.get("version") != 1 or not 0 <= time.time() - data["notified_at"] < 60:
            raise Invalid("notice claim is not a fresh version 1 timestamp")
    return rule


DISK_NOTICE = ("System disk pressure: ", "15.99 GiB available")


def disk_cases() -> list[Case]:
    tool = {"tool_name": "Bash", "tool_input": {"command": "ls"}}
    notice = context("PostToolUse", DISK_NOTICE[1], prefix=DISK_NOTICE[0])
    claimed = disk_files("notice.json", "notice.lock")
    return [
        Case("disk/healthy", "disk", "PostToolUse", event("PostToolUse", **tool), silent, none, available=HEALTHY),
        Case("disk/low-first", "disk", "PostToolUse", event("PostToolUse", **tool), notice, claimed,
             notice_claimed(True), available=LOW),
        Case("disk/low-session-start", "disk", "SessionStart", event("SessionStart"),
             context("SessionStart", DISK_NOTICE[1], prefix=DISK_NOTICE[0]), claimed, notice_claimed(True), available=LOW),
        Case("disk/low-failure-event", "disk", "PostToolUseFailure", event("PostToolUseFailure", **tool),
             context("PostToolUseFailure", DISK_NOTICE[1], prefix=DISK_NOTICE[0]), claimed, notice_claimed(True), available=LOW),
        Case("disk/low-claimed", "disk", "PostToolUse", event("PostToolUse", **tool), silent, claimed,
             notice_claimed(False), setup=write_notice(-60), available=LOW),
        Case("disk/low-claim-expired", "disk", "PostToolUse", event("PostToolUse", **tool), notice, claimed,
             notice_claimed(True), setup=write_notice(-31 * 60), available=LOW),
        Case("disk/low-corrupt-claim", "disk", "PostToolUse", event("PostToolUse", **tool), notice, claimed,
             notice_claimed(True), setup=write_notice("{not json"), available=LOW),
        Case("disk/recovered", "disk", "PostToolUse", event("PostToolUse", **tool), silent, disk_files("notice.lock"),
             setup=write_notice(-60), available=HEALTHY),
        Case("disk/scoped-worker", "disk", "PostToolUse", event("PostToolUse", **tool), silent, none,
             available=LOW, env={"USR_SCOPED_WORKER": "1"}),
        Case("disk/subagent", "disk", "PostToolUse", event("PostToolUse", agent_id="a1", **tool), silent, none, available=LOW),
        Case("disk/unknown-event", "disk", "PostToolUse", event("Stop"), silent, none, available=LOW),
        Case("disk/malformed", "disk", "PostToolUse", raw(b"{not json"), silent, none, available=LOW, fallback=True),
        Case("disk/nan-low", "disk", "PostToolUse", raw(b'{"hook_event_name": "PostToolUse", "x": NaN}'), notice, claimed,
             notice_claimed(True), available=LOW, fallback=True),
        Case("disk/agent-id-empty", "disk", "PostToolUse", event("PostToolUse", agent_id="", **tool), notice, claimed,
             notice_claimed(True), available=LOW),
        Case("disk/bom-claim", "disk", "PostToolUse", event("PostToolUse", **tool), silent, claimed, notice_claimed(False),
             setup=write_notice("\ufeff" + json.dumps({"version": 1, "notified_at": time.time()})), available=LOW, fallback=True),
        Case("disk/oversized", "disk", "PostToolUse",
             raw(json.dumps({"hook_event_name": "PostToolUse", "pad": "x" * (1 << 20)}).encode()), silent, none, available=LOW),
    ]


def standards_dir(session: str, agent: str = "") -> str:
    return ".cache/standards-hook/" + hashlib.sha256(f"{session}\0{agent}".encode()).hexdigest()


def announced(path: str, *names: str) -> StateRule:
    def rule(world: World, before: dict[str, bytes], after: dict[str, bytes]) -> None:
        if after[path].decode().split() != sorted(names):
            raise Invalid(f"announced set {after[path].decode().split()}, expected {sorted(names)}")
    return rule


def unchanged(world: World, before: dict[str, bytes], after: dict[str, bytes]) -> None:
    if after != before:
        raise Invalid("state changed")


def paths(*relative: str) -> Callable[[World], set[str]]:
    return lambda world: set(relative)


def files_in_repo(world: World) -> None:
    world.write("tool.py", "x = 1\n")
    world.write("notes.txt", "notes\n")
    world.write("run.sh", "echo hi\n")


def standards_notice_for(event: str, *pairs: tuple[str, str]) -> OutputRule:
    """Exact attribution: each announced standard with the first edited file that triggered it, in selection order."""
    listed = re.compile(r"`([a-z0-9-]+)` \([^)]*\.md, for ([^)]*)\)")

    def rule(stdout: bytes) -> None:
        text = context_text(stdout, event)
        if listed.findall(text) != list(pairs):
            raise Invalid(f"standards {listed.findall(text)}, expected {list(pairs)}")
    return rule


STANDARDS_RELATIVE = "dotfiles/base/.agents/standards"
MINI = ("tools/standards/standards.py", "tools/standards/hook-manifest.json", "dotfiles/base/.local/bin/standards")


def mini_repo(world: World, edit: Callable[[str], None] | None = None) -> str:
    """Replace the installed standards link with a scratch copy of the tool and its standards, then let the case edit the copy."""
    mini = os.path.join(world.root, "mini")
    for relative in MINI:
        os.makedirs(os.path.dirname(os.path.join(mini, relative)), exist_ok=True)
        shutil.copyfile(os.path.join(ROOT, relative), os.path.join(mini, relative))
        shutil.copymode(os.path.join(ROOT, relative), os.path.join(mini, relative))
    shutil.copytree(os.path.join(ROOT, STANDARDS_RELATIVE), os.path.join(mini, STANDARDS_RELATIVE))
    link = os.path.join(world.home, ".local/bin/standards")
    os.unlink(link)
    os.symlink(os.path.join(mini, "dotfiles/base/.local/bin/standards"), link)
    if edit:
        edit(mini)
    return mini


def edited_standards(edit: Callable[[str], None]) -> Callable[[World], None]:
    def setup(world: World) -> None:
        files_in_repo(world)
        mini_repo(world, edit)
    return setup


def append_to(relative: str, text: str) -> Callable[[str], None]:
    def edit(mini: str) -> None:
        with open(os.path.join(mini, relative), "a", encoding="utf-8") as stream:
            stream.write(text)
    return edit


def standards_cases() -> list[Case]:
    def absolute(name: str, **fields: object) -> Callable[[World], bytes]:
        return lambda world: event("PostToolUse", tool_name="Edit", tool_input={"file_path": os.path.join(world.repo, name)}, **fields)(world)

    def announce_python(world: World) -> None:
        files_in_repo(world)
        path = os.path.join(world.home, standards_dir("s1"))
        os.makedirs(os.path.dirname(path))
        with open(path, "w", encoding="utf-8") as stream:
            stream.write("python\n")

    def with_files(**contents: str | bytes) -> Callable[[World], None]:
        def setup(world: World) -> None:
            files_in_repo(world)
            for name, data in contents.items():
                path = os.path.join(world.repo, name.replace("__", "/").replace("_dot_", "."))
                os.makedirs(os.path.dirname(path), exist_ok=True)
                with open(path, "wb") as stream:
                    stream.write(data if isinstance(data, bytes) else data.encode())
        return setup

    def aged(name: str, days: float) -> Callable[[World], None]:
        def setup(world: World) -> None:
            announce_python(world)
            path = os.path.join(world.home, ".cache/standards-hook", name)
            with open(path, "w", encoding="utf-8") as stream:
                stream.write("old\n")
            stamp = time.time() - days * 86400
            os.utime(path, (stamp, stamp))
        return setup

    def multi(world: World) -> bytes:
        patch = "*** Begin Patch\n*** Add File: new.rs\n+fn main() {}\n*** Update File: run.sh\n@@\n-echo hi\n+echo bye\n*** End Patch\n"
        return event("PostToolUse", tool_name="apply_patch", tool_input={"file_path": "tool.py", "command": patch})(world)

    def prunable(world: World) -> None:
        aged("stale", 8)(world)
        with open(os.path.join(world.home, ".cache/standards-hook/recent"), "w", encoding="utf-8"):
            pass

    def stale_state(world: World) -> None:
        announce_python(world)
        os.unlink(os.path.join(world.home, standards_dir("s1")))
        os.makedirs(os.path.join(world.home, standards_dir("s1")))

    def drop_manifest(mini: str) -> None:
        os.unlink(os.path.join(mini, MINI[1]))

    def add_standard(mini: str) -> None:
        source = os.path.join(mini, STANDARDS_RELATIVE)
        with open(os.path.join(source, "swift.md"), encoding="utf-8") as stream:
            text = stream.read().replace('name = "swift"', 'name = "extra"').replace('paths = ["*.swift"]', 'paths = ["*.txt"]')
        with open(os.path.join(source, "extra.md"), "w", encoding="utf-8") as stream:
            stream.write(text.replace('"Sources/Bylaws/Rule.swift", "Package.swift", "Tests/BylawsTests/RuleTests.swift"', '"a.txt"')
                         .replace('"README.md", "Sources/shim.c", "Package.resolved"', '"a.c"'))

    def retarget_python(mini: str) -> None:
        path = os.path.join(mini, STANDARDS_RELATIVE, "python.md")
        with open(path, encoding="utf-8") as stream:
            text = stream.read()
        with open(path, "w", encoding="utf-8") as stream:
            stream.write(text.replace('paths = ["*.py", "*.pyi"', 'paths = ["*.txt", "*.py", "*.pyi"', 1))

    def symlinked(world: World) -> None:
        files_in_repo(world)
        os.makedirs(os.path.join(world.repo, "real"))
        world.write("real/impl.py", "x = 1\n")
        os.symlink("real/impl.py", os.path.join(world.repo, "link.txt"))

    patch = "*** Begin Patch\n*** Update File: run.sh\n@@\n-echo hi\n+echo bye\n*** End Patch\n"
    own, other = standards_dir("s1"), standards_dir("s1", "a1")
    peer = standards_dir("s2")
    stale = ".cache/standards-hook/stale"
    recent = ".cache/standards-hook/recent"
    return [
        Case("standards/first-match", "standards", "PostToolUse", absolute("tool.py"),
             standards_notice("PostToolUse", "python"), paths(own), announced(own, "python"), setup=files_in_repo),
        Case("standards/relative-path", "standards", "PostToolUse",
             event("PostToolUse", tool_name="Write", tool_input={"file_path": "tool.py"}),
             standards_notice("PostToolUse", "python"), paths(own), announced(own, "python"), setup=files_in_repo),
        Case("standards/announced-repeat", "standards", "PostToolUse", absolute("tool.py"), silent,
             paths(own), unchanged, setup=announce_python),
        Case("standards/other-agent", "standards", "PostToolUse", absolute("tool.py", agent_id="a1"),
             standards_notice("PostToolUse", "python"), paths(own, other), announced(other, "python"), setup=announce_python),
        Case("standards/other-session", "standards", "PostToolUse", absolute("tool.py", session_id="s2"),
             standards_notice("PostToolUse", "python"), paths(own, peer), announced(peer, "python"), setup=announce_python),
        Case("standards/no-match", "standards", "PostToolUse", absolute("notes.txt"), silent, none, setup=files_in_repo),
        Case("standards/apply-patch", "standards", "PostToolUse",
             event("PostToolUse", tool_name="apply_patch", tool_input={"command": patch}),
             standards_notice("PostToolUse", "portability", "shell"), paths(own), announced(own, "portability", "shell"), setup=files_in_repo),
        Case("standards/multiple-paths", "standards", "PostToolUse", multi,
             standards_notice_for("PostToolUse", ("portability", "run.sh"), ("python", "tool.py"), ("rust", "new.rs"), ("shell", "run.sh")),
             paths(own), announced(own, "portability", "python", "rust", "shell"), setup=with_files(new_dot_rs="fn main() {}\n")),
        Case("standards/content-match", "standards", "PostToolUse", absolute("tool.py"),
             standards_notice("PostToolUse", "cli-interrupt", "design-cli", "python"), paths(own),
             announced(own, "cli-interrupt", "design-cli", "python"), setup=with_files(tool_dot_py="import argparse\n")),
        Case("standards/content-no-match", "standards", "PostToolUse", absolute("tool.py"),
             standards_notice("PostToolUse", "python"), paths(own), announced(own, "python"),
             setup=with_files(tool_dot_py="x = 'unsafely'\nargparser = 1\n")),
        Case("standards/nul-reads-as-empty", "standards", "PostToolUse", absolute("tool.py"),
             standards_notice("PostToolUse", "python"), paths(own), announced(own, "python"),
             setup=with_files(tool_dot_py=b"import argparse\n\0")),
        Case("standards/non-ascii-path", "standards", "PostToolUse",
             event("PostToolUse", tool_name="Write", tool_input={"file_path": "café.py"}),
             standards_notice_for("PostToolUse", ("python", "café.py")), paths(own), announced(own, "python"),
             setup=with_files(**{"café_dot_py": "x = 1\n"})),
        Case("standards/non-ascii-text", "standards", "PostToolUse", absolute("tool.py"),
             standards_notice("PostToolUse", "python"), paths(own), announced(own, "python"),
             setup=with_files(tool_dot_py="x = 'café'\n"), fallback=True),
        Case("standards/oversized", "standards", "PostToolUse", absolute("tool.py"),
             standards_notice("PostToolUse", "python"), paths(own), announced(own, "python"),
             setup=with_files(tool_dot_py="x = 1\n" * 200000), fallback=True),
        Case("standards/symlinked-file", "standards", "PostToolUse",
             event("PostToolUse", tool_name="Edit", tool_input={"file_path": "link.txt"}),
             standards_notice_for("PostToolUse", ("python", "real/impl.py")), paths(own), announced(own, "python"), setup=symlinked),
        Case("standards/missing-file", "standards", "PostToolUse", absolute("gone.py"), silent, none, setup=files_in_repo),
        Case("standards/no-session", "standards", "PostToolUse",
             lambda world: json.dumps({"hook_event_name": "PostToolUse", "cwd": world.repo, "tool_name": "Edit",
                                       "tool_input": {"file_path": os.path.join(world.repo, "tool.py")}}).encode(),
             silent, none, setup=files_in_repo),
        Case("standards/failure-event", "standards", "PostToolUse",
             lambda world: event("PostToolUseFailure", tool_name="Edit", tool_input={"file_path": os.path.join(world.repo, "tool.py")})(world),
             silent, none, setup=files_in_repo),
        Case("standards/malformed", "standards", "PostToolUse", raw(b"{not json"), silent, none, setup=files_in_repo,
             fallback=True),
        Case("standards/null-agent", "standards", "PostToolUse", absolute("tool.py", agent_id=None),
             standards_notice("PostToolUse", "python"), paths(standards_dir("s1", "None")),
             announced(standards_dir("s1", "None"), "python"), setup=files_in_repo, fallback=True),
        Case("standards/prunes-with-notice", "standards", "PostToolUse", absolute("tool.py", session_id="s2"),
             standards_notice("PostToolUse", "python"), paths(own, peer, recent), announced(peer, "python"),
             setup=prunable),
        Case("standards/keeps-old-state-without-notice", "standards", "PostToolUse", absolute("tool.py"), silent,
             paths(own, stale), unchanged, setup=aged("stale", 8)),
        Case("standards/state-is-directory", "standards", "PostToolUse", absolute("tool.py"), silent, none,
             setup=stale_state, fallback=True),
        Case("standards/rules-edited-body", "standards", "PostToolUse", absolute("tool.py"),
             standards_notice("PostToolUse", "python"), paths(own), announced(own, "python"),
             setup=edited_standards(append_to(f"{STANDARDS_RELATIVE}/python.md", "- an added rule\n")), fallback=True),
        Case("standards/rules-edited-trigger", "standards", "PostToolUse", absolute("notes.txt"),
             standards_notice("PostToolUse", "python"), paths(own), announced(own, "python"),
             setup=edited_standards(retarget_python), fallback=True),
        Case("standards/rules-added", "standards", "PostToolUse", absolute("notes.txt"),
             standards_notice("PostToolUse", "extra"), paths(own), announced(own, "extra"),
             setup=edited_standards(add_standard), fallback=True),
        Case("standards/rules-manifest-missing", "standards", "PostToolUse", absolute("tool.py"),
             standards_notice("PostToolUse", "python"), paths(own), announced(own, "python"),
             setup=edited_standards(drop_manifest), fallback=True),
        Case("standards/rules-manifest-current-copy", "standards", "PostToolUse", absolute("tool.py"),
             standards_notice("PostToolUse", "python"), paths(own), announced(own, "python"),
             setup=edited_standards(lambda mini: None)),
    ]


def mail_key(session: str) -> str:
    return ".local/state/agent-mail/" + hashlib.sha256(f"{MAIL_HOST}/{session}".encode()).hexdigest()


CONFIG = ".config/agent-mail/host.json"
AGENT_SCRIPT = """\
import hashlib, os, re, subprocess, sys

names, command = sys.argv[1:sys.argv.index("--")], sys.argv[sys.argv.index("--") + 1]
if names:
    link = os.path.join(os.environ["FIXTURE_AGENTS"], names[0])
    sys.exit(subprocess.call([link, "-I", sys.argv[0], *names[1:], "--", command]))
table = subprocess.check_output(["ps", "-axo", "pid=,ppid=,lstart=,comm="], text=True, env={**os.environ, "LC_ALL": "C"})
row = re.compile(r"^\\s*(\\d+)\\s+(\\d+)\\s+(\\S+\\s+\\S+\\s+\\d+\\s+\\S+\\s+\\d+)\\s+(.+?)\\s*$")
for line in table.splitlines():
    match = row.match(line)
    if match and int(match[1]) == os.getpid():
        digest = hashlib.sha256(match[3].encode()).hexdigest()[:16]
        session = f"{os.path.basename(match[4])}-{os.getpid()}-{digest}"
        break
else:
    sys.exit("fixture agent is not in the process table")
with open(os.environ["FIXTURE_RECORD"], "w") as stream:
    stream.write(session)
if os.environ.get("FIXTURE_MESSAGE"):
    subprocess.run([os.environ["FIXTURE_PYTHON"], "-I", os.environ["FIXTURE_MAIL"], "send", f"fixture/{session}",
                    os.environ["FIXTURE_MESSAGE"], "--json"],
                   env={**os.environ, "AGENT_MAIL_SESSION": "sender"}, check=True, capture_output=True)
sys.exit(subprocess.call(["/bin/sh", "-c", command]))
"""


@dataclass(frozen=True)
class Staged(Case):
    """A mail case whose hook command is wrapped (sequences, concurrency, fixture ancestors) and may need world paths."""
    wrap: Callable[[str], str] = lambda command: command
    staged_env: Callable[[World], dict[str, str]] = lambda world: {}

    def command(self, variant: Variant = "reference") -> str:
        return self.wrap(Case.command(self, variant))

    def environment(self, world: World) -> dict[str, str]:
        return {**Case.environment(self, world), **self.staged_env(world)}


class Flaky(Proxy):
    """Relay to the hub, except that the first connections follow `script`: "503" answers busy, "close" hangs up."""

    BUSY = b'{"error": "store is changing; retry the read"}'

    def __init__(self, upstream: int, script: tuple[str, ...]) -> None:
        self.script = list(script)
        self.guard = threading.Lock()
        super().__init__(upstream)

    def relay(self, client: socket.socket) -> None:
        with self.guard:
            step = self.script.pop(0) if self.script else "relay"
        if step == "relay":
            super().relay(client)
            return
        with client:
            data = b""
            while b"\r\n\r\n" not in data:
                chunk = client.recv(65536)
                if not chunk:
                    return
                data += chunk
            head, _, body = data.partition(b"\r\n\r\n")
            length = re.search(rb"(?i)content-length: *(\d+)", head)
            missing = int(length.group(1)) - len(body) if length else 0
            while missing > 0:
                chunk = client.recv(missing)
                if not chunk:
                    return
                missing -= len(chunk)
            if step == "503":
                client.sendall(b"HTTP/1.1 503 Service Unavailable\r\nContent-Type: application/json\r\nContent-Length: "
                               + str(len(self.BUSY)).encode() + b"\r\nConnection: close\r\n\r\n" + self.BUSY)


def mail_cases() -> list[Case]:
    flakies: dict[str, Flaky] = {}
    base = f"{MAIL_HOST}/"

    def who(session: str | Callable[[World], str], world: World) -> str:
        return session if isinstance(session, str) else session(world)

    def uncounted(world: World) -> None:
        """Setup runs the reference CLI; its interpreter starts are not the hook's."""
        try:
            os.remove(world.python_log)
        except FileNotFoundError:
            pass

    def own(world: World) -> str:
        """An identity no other variant of the case shares: the hub keeps every mailbox for the whole run."""
        return os.path.basename(world.root)

    def alone(world: World) -> dict[str, str]:
        return {"AGENT_MAIL_SESSION": own(world), "FIXTURE_TARGET": own(world)}

    def post(session: str | Callable[[World], str], *texts: str, kind: str = "send") -> Callable[[World], None]:
        def setup(world: World) -> None:
            for text in texts:
                world.mail("sender", kind, base + who(session, world), text)
            uncounted(world)
        return setup

    def delivered(session: str, text: str) -> Callable[[World], None]:
        def setup(world: World) -> None:
            post(session, text)(world)
            first = subprocess.run(shell("agent-mail hook PostToolUse"), input=b"{}", capture_output=True, check=True,
                                   env={**world.env, "AGENT_MAIL_SESSION": session})
            context("PostToolUse", text)(first.stdout)
            uncounted(world)
        return setup

    def after(*setups: Callable[[World], None]) -> Callable[[World], None]:
        def setup(world: World) -> None:
            for step in setups:
                step(world)
        return setup

    def configure(**changes: str) -> Callable[[World], None]:
        def setup(world: World) -> None:
            path = os.path.join(world.home, CONFIG)
            with open(path, encoding="utf-8") as stream:
                data = json.load(stream)
            data.update(changes)
            with open(path, "w", encoding="utf-8") as stream:
                json.dump(data, stream)
        return setup

    def mode(mask: int) -> Callable[[World], None]:
        return lambda world: os.chmod(os.path.join(world.home, CONFIG), mask)

    def seed_cursor(session: str, text: str) -> Callable[[World], None]:
        def setup(world: World) -> None:
            os.makedirs(os.path.join(world.home, ".local/state/agent-mail"), mode=0o700)
            with open(os.path.join(world.home, mail_key(session) + ".json"), "w", encoding="utf-8") as stream:
                stream.write(text)
        return setup

    def via_flaky(*script: str) -> Callable[[World], None]:
        def setup(world: World) -> None:
            assert world.hub is not None
            flaky = Flaky(world.hub.proxy.port, script)
            flakies[world.root] = flaky
            configure(url=f"http://127.0.0.1:{flaky.port}")(world)
        return setup

    def connections(expected: int) -> StateRule:
        def rule(world: World, before: dict[str, bytes], after: dict[str, bytes]) -> None:
            flaky = flakies.pop(world.root)
            seen = flaky.count()
            flaky.close()
            if seen != expected:
                raise Invalid(f"{seen} connections to the hub front, expected {expected}")
        return rule

    def cursor(session: str | Callable[[World], str], minimum: int, changed: bool) -> StateRule:
        def rule(world: World, before: dict[str, bytes], after: dict[str, bytes]) -> None:
            key = mail_key(who(session, world)) + ".json"
            value = json.loads(after[key])
            if not isinstance(value, int) or value < minimum:
                raise Invalid(f"cursor {value!r} did not advance")
            if not changed and before.get(key) != after[key]:
                raise Invalid("cursor moved without delivery")
        return rule

    def unchanged_cursor(session: str) -> StateRule:
        def rule(world: World, before: dict[str, bytes], after: dict[str, bytes]) -> None:
            key = mail_key(session) + ".json"
            if before.get(key) != after.get(key):
                raise Invalid("a cursor the reference rejects was rewritten")
        return rule

    def private_state(session: str | Callable[[World], str]) -> StateRule:
        def rule(world: World, before: dict[str, bytes], after: dict[str, bytes]) -> None:
            key = mail_key(who(session, world))
            for relative, expected in ((".local/state", 0o700), (".local/state/agent-mail", 0o700), (key + ".lock", 0o600)):
                found = os.stat(os.path.join(world.home, relative)).st_mode & 0o777
                if found != expected:
                    raise Invalid(f"{relative} has mode {found:o}, expected {expected:o}")
            if key + ".json" in after and os.stat(os.path.join(world.home, key + ".json")).st_mode & 0o777 != 0o600:
                raise Invalid("cursor is not private")
        return rule

    def both(*rules: StateRule) -> StateRule:
        def rule(world: World, before: dict[str, bytes], after: dict[str, bytes]) -> None:
            for step in rules:
                step(world, before, after)
        return rule

    def holds(session: str | Callable[[World], str], *suffixes: str) -> Callable[[World], set[str]]:
        return lambda world: {CONFIG} | {mail_key(who(session, world)) + suffix for suffix in suffixes}

    def ascii_only(rule: OutputRule) -> OutputRule:
        def check(stdout: bytes) -> None:
            if not stdout.isascii():
                raise Invalid("hook output is not ASCII")
            rule(stdout)
        return check

    def listed(event: str, *texts: str) -> OutputRule:
        pattern = "\n".join(re.escape(f"send from {MAIL_HOST}/sender [") + "[0-9a-f]{32}" + re.escape("]: " + text) for text in texts)

        def rule(stdout: bytes) -> None:
            if stdout.count(b"\n") != 1:
                raise Invalid("hook output is not one line")
            if not re.fullmatch(pattern, context_text(stdout, event), re.S):
                raise Invalid("additionalContext is not the expected messages in order")
        return ascii_only(rule)

    def once(event: str, *texts: str) -> OutputRule:
        def rule(stdout: bytes) -> None:
            seen = []
            for line in stdout.splitlines():
                seen.extend(context_text(line, event).split("\n"))
            found = sorted(entry.split("]: ", 1)[1] for entry in seen)
            if found != sorted(texts):
                raise Invalid(f"delivered {found}, expected each of {sorted(texts)} exactly once")
        return rule

    def refusal(text: str) -> Callable[[bytes], bool]:
        return lambda data: data == f"agent-mail: {text}\n".encode()

    def refusal_prefix(prefix: bytes) -> Callable[[bytes], bool]:
        return lambda data: data.startswith(prefix) and data.count(b"\n") == 1

    def staged(case: Case, wrap: Callable[[str], str] = lambda command: command,
               env: Callable[[World], dict[str, str]] = lambda world: {}) -> Staged:
        return Staged(**{name: getattr(case, name) for name in case.__dataclass_fields__}, wrap=wrap, staged_env=env)

    def sequence(*steps: str) -> Callable[[str], str]:
        return lambda command: " && ".join(step.replace("HOOK", f"( {command} )") for step in steps)

    def concurrently(count: int) -> Callable[[str], str]:
        return lambda command: " ".join(f"( {command} ) &" for _ in range(count)) + " wait"

    sender = (f"AGENT_MAIL_SESSION=sender {shlex.quote(sys.executable)} -I {shlex.quote(os.path.join(ROOT, 'tools/mail/mail.py'))}"
              f' send "{base}$FIXTURE_TARGET" "hello between" --json > /dev/null')

    def under(chain: tuple[str, ...], message: str) -> tuple[Callable[[World], None], Callable[[str], str], Callable[[World], dict[str, str]]]:
        def setup(world: World) -> None:
            agents = os.path.join(world.root, "agents")
            os.makedirs(agents)
            for name in chain:
                os.symlink(os.path.realpath(sys.executable), os.path.join(agents, name))
            with open(os.path.join(world.root, "agent.py"), "w", encoding="utf-8") as stream:
                stream.write(AGENT_SCRIPT)

        def wrap(command: str) -> str:
            return f'exec "$FIXTURE_AGENTS/{chain[0]}" -I "$FIXTURE_SCRIPT" {" ".join(chain[1:])} -- {shlex.quote(command)}'

        def env(world: World) -> dict[str, str]:
            return {"FIXTURE_AGENTS": os.path.join(world.root, "agents"), "FIXTURE_SCRIPT": os.path.join(world.root, "agent.py"),
                    "FIXTURE_RECORD": os.path.join(world.root, "session"), "FIXTURE_MESSAGE": message,
                    "FIXTURE_PYTHON": os.path.realpath(sys.executable), "FIXTURE_MAIL": os.path.join(ROOT, "tools/mail/mail.py")}
        return setup, wrap, env

    def recorded(world: World) -> str:
        with open(os.path.join(world.root, "session"), encoding="utf-8") as stream:
            return stream.read()

    payload = event("PostToolUse", tool_name="Bash", tool_input={"command": "ls"})
    message = "send from fixture/sender ["
    unicode_text = "héllo ✓ \U0001f600 日本語"
    escapes = 'quote " backslash \\ tab \t bell \x07 del \x7f\nsecond line'
    nested = under(("claude", "codex"), "hello nested")
    single = under(("claude",), "hello unset")
    return [
        Case("mail/unconfigured", "mail", "PostToolUse", payload, silent, none, requests=0, session="m-unconfigured"),
        Case("mail/unconfigured-prompt", "mail", "UserPromptSubmit", event("UserPromptSubmit", prompt="go"), silent, none,
             requests=0, session="m-unconfigured"),
        Case("mail/unconfigured-stop", "mail", "Stop", event("Stop"), silent, none, requests=0, session="m-unconfigured"),
        Case("mail/empty", "mail", "PostToolUse", payload, silent, holds("m-empty", ".lock"), private_state("m-empty"),
             requests=1, mailbox="hub", session="m-empty"),
        Case("mail/home-defaults", "mail", "PostToolUse", payload, silent, holds("m-home", ".lock"), private_state("m-home"),
             requests=1, mailbox="hub", session="m-home", env={"XDG_CONFIG_HOME": "", "XDG_STATE_HOME": ""}),
        Case("mail/ignores-payload", "mail", "PostToolUse", raw(b"{not json"), silent, holds("m-garbage", ".lock"),
             requests=1, mailbox="hub", session="m-garbage"),
        Case("mail/ready", "mail", "PostToolUse", payload, context("PostToolUse", message, "]: hello ready"),
             holds("m-ready", ".lock", ".json"), both(cursor("m-ready", 1, True), private_state("m-ready")),
             setup=post("m-ready", "hello ready"), requests=1, mailbox="hub", session="m-ready"),
        Case("mail/delivered-repeat", "mail", "PostToolUse", payload, silent, holds("m-repeat", ".lock", ".json"),
             cursor("m-repeat", 1, False), setup=delivered("m-repeat", "hello repeat"), requests=1, mailbox="hub",
             session="m-repeat"),
        Case("mail/prompt-ready", "mail", "UserPromptSubmit", event("UserPromptSubmit", prompt="go"),
             context("UserPromptSubmit", "]: hello prompt"), holds("m-prompt", ".lock", ".json"),
             cursor("m-prompt", 1, True), setup=post("m-prompt", "hello prompt"), requests=1, mailbox="hub", session="m-prompt"),
        staged(Case("mail/multiple", "mail", "PostToolUse", payload, listed("PostToolUse", "first", "second", "third"),
                    holds(own, ".lock", ".json"), cursor(own, 3, True), setup=post(own, "first", "second", "third"),
                    requests=1, mailbox="hub"),
               env=alone),
        staged(Case("mail/non-ascii", "mail", "PostToolUse", payload, listed("PostToolUse", unicode_text),
                    holds(own, ".lock", ".json"), cursor(own, 1, True), setup=post(own, unicode_text),
                    requests=1, mailbox="hub"),
               env=alone),
        staged(Case("mail/escapes", "mail", "PostToolUse", payload, listed("PostToolUse", escapes),
                    holds(own, ".lock", ".json"), cursor(own, 1, True), setup=post(own, escapes),
                    requests=1, mailbox="hub"),
               env=alone),
        staged(Case("mail/between-tool-calls", "mail", "PostToolUse", payload, context("PostToolUse", "]: hello between"),
                    holds(own, ".lock", ".json"), cursor(own, 1, True), requests=4, mailbox="hub"),
               wrap=sequence("HOOK", sender, "HOOK", "HOOK"), env=alone),
        staged(Case("mail/concurrent", "mail", "PostToolUse", payload, once("PostToolUse", "one", "two", "three"),
                    holds(own, ".lock", ".json"), cursor(own, 3, True), setup=post(own, "one", "two", "three"),
                    requests=4, mailbox="hub"),
               wrap=concurrently(4), env=alone),
        Case("mail/stop-open-ask", "mail", "Stop", event("Stop"),
             blocked("Unanswered asks:\n", " from fixture/sender: question"), holds("m-ask"),
             setup=post("m-ask", "question", kind="ask"), requests=1, mailbox="hub", session="m-ask"),
        Case("mail/stop-open-asks", "mail", "Stop", event("Stop"),
             ascii_only(blocked("Unanswered asks:\n", ": first", ": héllo ✓")), holds("m-asks"),
             setup=post("m-asks", "first", "héllo ✓", kind="ask"), requests=1, mailbox="hub", session="m-asks"),
        Case("mail/stop-clear", "mail", "Stop", event("Stop"), silent, holds("m-stop"), requests=1, mailbox="hub",
             session="m-stop"),
        Case("mail/hub-unreachable", "mail", "PostToolUse", payload, silent, holds("m-down", ".lock"), exit_code=1,
             stderr=refusal_prefix(b"agent-mail: "), requests=0, mailbox="unreachable", session="m-down"),
        Case("mail/unauthorized", "mail", "PostToolUse", payload, silent, holds("m-auth", ".lock"), exit_code=1,
             stderr=refusal("unauthorized"), setup=configure(token="not-the-token"), requests=1, mailbox="hub", session="m-auth"),
        Case("mail/negative-cursor", "mail", "PostToolUse", payload, silent, holds("m-neg", ".lock", ".json"),
             unchanged_cursor("m-neg"), exit_code=1, stderr=refusal("invalid cursor"), setup=seed_cursor("m-neg", "-1"),
             requests=1, mailbox="hub", session="m-neg"),
        Case("mail/hub-busy-then-ok", "mail", "PostToolUse", payload, context("PostToolUse", "]: hello busy"),
             holds("m-busy", ".lock", ".json"), both(cursor("m-busy", 1, True), connections(2)),
             setup=after(post("m-busy", "hello busy"), via_flaky("503")), requests=1, mailbox="hub", session="m-busy"),
        Case("mail/hub-busy-twice", "mail", "PostToolUse", payload, silent, holds("m-busy2", ".lock"), connections(2),
             exit_code=1, stderr=refusal("store is changing; retry the read"), setup=via_flaky("503", "503"), requests=0,
             mailbox="hub", session="m-busy2"),
        Case("mail/hub-hangs-up-then-ok", "mail", "PostToolUse", payload, context("PostToolUse", "]: hello again"),
             holds("m-hangup", ".lock", ".json"), both(cursor("m-hangup", 1, True), connections(2)),
             setup=after(post("m-hangup", "hello again"), via_flaky("close")), requests=1, mailbox="hub", session="m-hangup"),
        Case("mail/hub-hangs-up-twice", "mail", "PostToolUse", payload, silent, holds("m-hangup2", ".lock"), connections(2),
             exit_code=1, stderr=refusal("Remote end closed connection without response"), setup=via_flaky("close", "close"),
             requests=0, mailbox="hub", session="m-hangup2"),
        Case("mail/stop-busy-then-ok", "mail", "Stop", event("Stop"), blocked("Unanswered asks:\n", ": question"),
             holds("m-stopbusy"), connections(2), setup=after(post("m-stopbusy", "question", kind="ask"), via_flaky("503")),
             requests=1, mailbox="hub", session="m-stopbusy"),
        staged(Case("mail/unset-session", "mail", "PostToolUse", payload, context("PostToolUse", "]: hello unset"),
                    holds(recorded, ".lock", ".json"), both(cursor(recorded, 1, True), private_state(recorded)),
                    setup=single[0], requests=2, mailbox="hub", fallback=sys.platform not in ("darwin", "linux")),
               wrap=single[1], env=single[2]),
        staged(Case("mail/unset-session-nearest", "mail", "PostToolUse", payload, context("PostToolUse", "]: hello nested"),
                    holds(recorded, ".lock", ".json"), cursor(recorded, 1, True), setup=nested[0], requests=2, mailbox="hub",
                    fallback=sys.platform not in ("darwin", "linux")),
               wrap=nested[1], env=nested[2]),
        Case("mail/https-reference", "mail", "PostToolUse", payload, silent, holds("m-tls", ".lock"), exit_code=1,
             stderr=refusal_prefix(b"agent-mail: "), setup=configure(url=f"https://127.0.0.1:{free_port()}"),
             requests=0, mailbox="hub", session="m-tls", fallback=True),
        Case("mail/insecure-credential", "mail", "PostToolUse", payload, silent, lambda world: {CONFIG}, exit_code=1,
             stderr=refusal_prefix(b"agent-mail: insecure credential: "), setup=mode(0o644), requests=0, mailbox="hub",
             session="m-insecure", fallback=True),
        Case("mail/invalid-session", "mail", "PostToolUse", payload, silent, lambda world: {CONFIG}, exit_code=1,
             stderr=refusal("invalid name"), requests=0, mailbox="hub", session="bad session", fallback=True),
        Case("mail/corrupt-cursor", "mail", "PostToolUse", payload, silent, holds("m-corrupt", ".lock", ".json"),
             unchanged_cursor("m-corrupt"), exit_code=1,
             stderr=refusal("Expecting value: line 1 column 1 (char 0)"), setup=seed_cursor("m-corrupt", "not json{"),
             requests=0, mailbox="hub", session="m-corrupt", fallback=True),
        Case("mail/non-numeric-cursor", "mail", "PostToolUse", payload, silent, holds("m-text", ".lock", ".json"),
             unchanged_cursor("m-text"), exit_code=1, stderr=refusal("invalid cursor"), setup=seed_cursor("m-text", '"abc"'),
             requests=1, mailbox="hub", session="m-text", fallback=True),
    ]


def guard_cases() -> list[Case]:
    def call(name: str, **tool_input: object) -> Callable[[World], bytes]:
        return event("PreToolUse", tool_name=name, tool_input=tool_input)

    def fields(**data: object) -> Callable[[World], bytes]:
        return raw(json.dumps(data).encode())

    allow, block = silent, guard_block
    table = [
        ("ordinary", call("exec", command="ls -la"), allow, False),
        ("direct", call("exec", command="pi-subagent-bridge status"), block, False),
        ("absolute-path", call("exec", command="/opt/bin/pi-subagent-bridge run"), block, False),
        ("wrapped-shell", call("exec", command="sh -c 'pi-subagent-bridge status'"), block, False),
        ("wrapper-chain", call("exec", command="env FOO=1 nohup pi-subagent-bridge run"), block, False),
        ("env-split", call("exec", command="env -S 'pi-subagent-bridge run'"), block, False),
        ("sudo-user", call("exec", command="sudo -u root pi-subagent-bridge status"), block, False),
        ("after-separator", call("exec", command="cd /src && pi-subagent-bridge status"), block, False),
        ("eval", call("exec", command="eval pi-subagent-bridge status"), block, False),
        ("quoted-concatenation", call("exec", command='pi-subagent-"bridge" status'), block, False),
        ("escaped-concatenation", call("exec", command="pi-subagent\\-bridge status"), block, False),
        ("nested-quotes", call("exec", command="sh -c \"pi-subagent-'bridge' run\""), block, False),
        ("eval-split-quote", call("exec", command="eval \"pi-subagent-'\" \"'bridge\""), allow, False),
        ("unclosed-quote", call("exec", command="echo 'pi-subagent-bridge"), allow, False),
        ("block-before-unclosed-quote", call("exec", command="pi-subagent-bridge; echo 'x"), block, False),
        ("comment", call("exec", command="ls #; pi-subagent-bridge"), allow, False),
        ("argument-mention", call("exec", command="rg pi-subagent-bridge docs"), allow, False),
        ("echo-mention", call("exec", command='echo "pi-subagent-bridge"'), allow, False),
        ("spaced-name", call("exec", command="pi-subagent- bridge"), allow, False),
        ("dollar-quote", call("exec", command="pi-subagent-$'bridge'"), allow, False),
        ("unicode", call("exec", command="echo h\u00e9llo \U0001f600 && ls"), allow, False),
        ("large-command", call("exec", command="echo " + "x" * (1 << 18)), allow, False),
        ("text-input", call("write_to_process", text_input="pi-subagent-bridge status\n"), block, False),
        ("bytes-input", call("write_to_process", bytes_input="pi-subagent-bridge run\n"), block, False),
        ("mcp-tool-name", call("mcp__pi-subagent-bridge__run_subagent"), block, False),
        ("mcp-tool-name-newline", call("mcp__pi_subagent_bridge\n"), block, False),
        ("mcp-call-server", call("mcp_call_tool", server="pi_subagent_bridge", tool="run"), block, False),
        ("mcp-call-tool-field", call("mcp_call_tool", server="x", tool_name="mcp__pi-subagent-bridge__run"), block, False),
        ("mcp-other-server", call("mcp_call_tool", server="agent-mail", tool="send"), allow, False),
        ("mcp-prefix-only", call("mcp__pi-subagent-bridgex__run"), allow, False),
        ("null-tool-name", fields(tool_name=None, tool_input={"command": "pi-subagent-bridge"}), allow, False),
        ("string-tool-input", fields(tool_name="exec", tool_input="pi-subagent-bridge"), allow, False),
        ("list-mcp-input", fields(tool_name="mcp_call_tool", tool_input=["pi_subagent_bridge"]), allow, False),
        ("non-string-command", call("exec", command=["pi-subagent-bridge"]), allow, False),
        ("deep-nesting", raw(b'{"tool_name": "exec", "tool_input": {"command": "ls"}, "x": ' + b"[" * 200 + b"]" * 200 + b"}"), allow, True),
        ("nan", raw(b'{"tool_name": "exec", "tool_input": {"command": "pi-subagent-bridge"}, "x": NaN}'), block, True),
        ("invalid-utf8", raw(b'{"tool_name": "exec", "tool_input": {"command": "ls \xff"}}'), allow, True),
        ("malformed", raw(b"{not json"), allow, True),
        ("non-object", raw(b"[]"), allow, False),
    ]
    nan = raw(b'{"tool_name": "exec", "tool_input": {"command": "pi-subagent-bridge"}, "x": NaN}')
    return [Case(f"guard/{name}", "guard", "PreToolUse", payload, rule, none, fallback=fallback)
            for name, payload, rule, fallback in table] + [
        Case("guard/nan-missing-tmpdir", "guard", "PreToolUse", nan, block, none, fallback=True,
             env={"TMPDIR": "/nonexistent/tmp"})]


def shellrule_cases() -> list[Case]:
    def bash(command: str, **extra: object) -> Callable[[World], bytes]:
        return event("PreToolUse", tool_name="Bash", tool_input={"command": command, **extra})

    allow = silent
    table: list[tuple[str, Callable[[World], bytes], OutputRule]] = [
        ("grep", bash("grep -rn TODO src"), shellrule_denied("grep")),
        ("egrep", bash("egrep 'a|b' file"), shellrule_denied("egrep")),
        ("fgrep", bash("fgrep -x line file"), shellrule_denied("fgrep")),
        ("find", bash("find . -name '*.rs'", description="list sources"), shellrule_denied("find")),
        ("jq", bash("jq .name package.json"), shellrule_denied("jq")),
        ("absolute-path", bash("/usr/bin/grep foo file"), shellrule_denied("grep")),
        ("after-cd", bash("cd tools && grep foo file"), shellrule_denied("grep")),
        ("after-semicolon", bash("make test; find . -newer stamp"), shellrule_denied("find")),
        ("after-newline", bash("ls\njq . file.json"), shellrule_denied("jq")),
        ("after-pipeline-end", bash("ls | wc -l && grep foo file"), shellrule_denied("grep")),
        ("env-assignment", bash("LC_ALL=C grep foo file"), shellrule_denied("grep")),
        ("sudo", bash("sudo -u root find /etc"), shellrule_denied("find")),
        ("env-wrapper", bash("env -i grep foo file"), shellrule_denied("grep")),
        ("sh-c", bash("sh -c 'grep foo file'"), shellrule_denied("grep")),
        ("bash-lc-chain", bash('bash -lc "cd x && find ."'), shellrule_denied("find")),
        ("eval", bash("eval jq . file.json"), shellrule_denied("jq")),
        ("if-condition", bash("if grep -q foo file; then echo yes; fi"), shellrule_denied("grep")),
        ("subshell", bash("(cd x && grep foo file)"), shellrule_denied("grep")),
        ("grep-feeding-pipe", bash("grep foo file | wc -l"), shellrule_denied("grep")),
        ("grep-before-unclosed-quote", bash("grep foo file; echo 'x"), shellrule_denied("grep")),
        ("pipe-filter-grep", bash("git log --oneline | grep -c fix"), allow),
        ("pipe-filter-jq", bash("curl -s https://example.test | jq ."), allow),
        ("pipe-filter-find", bash("cd x && ls | find . -name a"), allow),
        ("pipe-filter-stderr", bash("make 2>&1 |& grep error"), allow),
        ("pipe-filter-chain", bash("cat file | head -3 | grep x | wc -l"), allow),
        ("pipe-filter-newline", bash("cat file |\n  grep x"), allow),
        ("rg-argument", bash("rg grep docs"), allow),
        ("rg-pattern", bash("rg -n 'find|jq' docs"), allow),
        ("git-grep", bash("git grep -n foo"), allow),
        ("git-c-grep", bash("git -C repo grep foo"), allow),
        ("subcommand-find", bash("docker run --rm busybox find /"), allow),
        ("subcommand-find-gh", bash("gh extension find"), allow),
        ("echo-mention", bash('echo "find . -name a"'), allow),
        ("quoted-pattern", bash("printf '%s\\n' 'grep foo'"), allow),
        ("heredoc-body", bash("cat <<EOF > notes.txt\ngrep foo\nfind .\nEOF"), allow),
        ("commit-message", bash("git commit -m \"$(cat <<'EOF'\nfix: find the grep\nEOF\n)\""), allow),
        ("command-lookup", bash("command -v grep"), allow),
        ("comment", bash("ls # grep foo"), allow),
        ("unclosed-quote", bash("echo 'grep foo"), allow),
        ("ordinary", bash("ls -la"), allow),
        ("non-bash-tool", event("PreToolUse", tool_name="Edit", tool_input={"command": "grep foo"}), allow),
        ("non-string-command", event("PreToolUse", tool_name="Bash", tool_input={"command": ["grep", "foo"]}), allow),
        ("string-tool-input", event("PreToolUse", tool_name="Bash", tool_input="grep foo"), allow),
        ("malformed", raw(b"{not json"), allow),
    ]
    return [Case(f"shellrule/{name}", "shellrule", "PreToolUse", payload, rule, none, native_only=True)
            for name, payload, rule in table]


def cases() -> list[Case]:
    return disk_cases() + standards_cases() + mail_cases() + guard_cases() + shellrule_cases()


@contextmanager
def scratch_root() -> Generator[str, None, None]:
    os.makedirs(WORK, exist_ok=True)
    root = tempfile.mkdtemp(prefix="run-", dir=WORK)
    try:
        yield root
    finally:
        shutil.rmtree(root, ignore_errors=True)


def prepare(case: Case, root: str, hub: Hub, native: str | None = None, label: str = "") -> World:
    world = World(os.path.join(root, case.name.replace("/", "-") + label), hub, native)
    if case.mailbox != "none":
        world.enroll(f"http://127.0.0.1:{free_port()}" if case.mailbox == "unreachable" else None)
    if case.setup:
        case.setup(world)
    return world


def judge(case: Case, world: World, result: Outcome, before: dict[str, bytes], after: dict[str, bytes], requests: int) -> None:
    if result.exit_code != case.exit_code:
        raise Invalid(f"exit {result.exit_code}, expected {case.exit_code}")
    if not case.stderr(result.stderr):
        raise Invalid(f"unexpected stderr ({len(result.stderr)} bytes)")
    case.output(result.stdout)
    expected = case.files(world)
    if set(after) != expected:
        raise Invalid(f"state files {sorted(set(after) ^ expected)} differ from the expected set")
    if case.state:
        case.state(world, before, after)
    if case.requests is not None and requests != case.requests:
        raise Invalid(f"{requests} hub requests, expected {case.requests}")


CORRUPT = b"\x7fELF\x02\x01\x01\x00truncated"
STALE_LINE = b"\n# changed after the usr-hook release\n"


def stale_reference(world: World, component: str) -> None:
    """Replace the component's installed reference with a behaviorally identical edit, as a `git pull` would."""
    if component == "mail":
        checkout = os.path.join(world.root, "checkout")
        launcher = os.path.join(checkout, LINKS[".local/bin/agent-mail"])
        os.makedirs(os.path.dirname(launcher))
        with open(os.path.join(ROOT, LINKS[".local/bin/agent-mail"]), "rb") as stream:
            source = stream.read()
        with open(launcher, "wb") as stream:
            stream.write(source + STALE_LINE)
        os.chmod(launcher, 0o755)
        os.symlink(os.path.join(ROOT, "tools"), os.path.join(checkout, "tools"))
        installed = os.path.join(world.home, ".local/bin/agent-mail")
        os.unlink(installed)
        os.symlink(launcher, installed)
        return
    relative = {"disk": ".local/bin/agent-disk-pressure", "guard": ".config/devin/hooks/pi-bridge-guard.py"}[component]
    edited = os.path.join(world.root, "checkout", LINKS[relative])
    os.makedirs(os.path.dirname(edited))
    with open(os.path.join(ROOT, LINKS[relative]), "rb") as stream:
        source = stream.read()
    with open(edited, "wb") as stream:
        stream.write(source + STALE_LINE)
    os.chmod(edited, 0o755)
    installed = os.path.join(world.home, relative)
    os.unlink(installed)
    os.symlink(edited, installed)


def run_case(case: Case, root: str, hub: Hub, mutate: Mutation | None, variant: Variant = "reference",
             native: str | None = None) -> Outcome:
    if variant == "corrupt-binary":
        native = os.path.join(root, "corrupt-usr-hook")
        if not os.path.exists(native):
            with open(native, "wb") as stream:
                stream.write(CORRUPT)
            os.chmod(native, 0o755)
    world = prepare(case, root, hub, native if variant in ("native", "corrupt-binary", "stale-reference") else None,
                    "-" + variant)
    if variant == "stale-reference":
        stale_reference(world, case.component)
    if variant in ("native", "stale-reference"):
        world.count_python()
    if case.native_only and variant != "native":
        case = replace(case, output=silent)
    command = case.command(variant)
    if mutate:
        command = mutate(case, command)
    before = world.files()
    requests = world.requests()
    result = execute(shell(command), case.payload(world), case.environment(world), world.repo)
    if variant == "corrupt-binary":
        if result.exit_code == 0 or not result.stderr or result.stdout:
            raise Invalid(f"a corrupt usr-hook must fail loudly, got exit {result.exit_code}")
        if world.files() != before or world.requests() != requests:
            raise Invalid("a corrupt usr-hook changed state")
        return result
    judge(case, world, result, before, world.files(), world.requests() - requests)
    if variant == "native":
        spawned = world.python_spawns()
        if spawned != int(case.fallback):
            raise Invalid(f"native path started python {spawned} times, expected {int(case.fallback)}")
    if variant == "stale-reference" and world.python_spawns() != 1:
        raise Invalid(f"usr-hook answered against a changed reference ({world.python_spawns()} python starts, expected 1)")
    return result


@dataclass(frozen=True)
class InboxRun:
    case: str
    enabled: bool
    hook_requests: int
    poll_requests: int
    wall_ms: float
    cpu_ms: float


@contextmanager
def polling(world: World, session: str, path: str) -> Generator[None, None, None]:
    env = {**world.env, "AGENT_MAIL_SESSION": session, "AGENT_MAIL_INBOX": "1"}
    with subprocess.Popen([MAIL, "mcp"], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE) as process:
        try:
            assert process.stdin
            process.stdin.write(b'{"jsonrpc":"2.0","id":1,"method":"initialize"}\n')
            process.stdin.flush()
            deadline = time.monotonic() + 5
            while not os.path.exists(path):
                if process.poll() is not None or time.monotonic() >= deadline:
                    raise Invalid("MCP poller did not publish its inbox")
                time.sleep(0.005)
            yield
        finally:
            try:
                output, errors = process.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.communicate()
                raise
        if process.returncode or errors:
            raise Invalid("MCP poller failed")
        messages = [json.loads(line) for line in output.splitlines()]
        if session.startswith("inbox-ready") and [m.get("method") for m in messages] != [None, "notifications/claude/channel"]:
            raise Invalid("missing or repeated MCP notification")


def inbox_run(root: str, hub: Hub, native: str, case: str, enabled: bool) -> InboxRun:
    session = f"inbox-{case}-{int(enabled)}"
    world = World(os.path.join(root, session), hub, native)
    world.enroll()
    path = os.path.join(world.home, mail_key(session) + ".inbox")
    event = "Stop" if case == "ask" else "PostToolUse"
    if case in ("ready", "ask"):
        world.mail("sender", "ask" if case == "ask" else "send", f"{MAIL_HOST}/{session}", "boundary")
    env = {**world.env, "AGENT_MAIL_SESSION": session}
    if enabled:
        env["AGENT_MAIL_INBOX"] = "1"
    if case != "stale":
        env["HOOK_FASTPATH_BOUNDARY_NS"] = str(time.clock_gettime_ns(time.CLOCK_MONOTONIC))
    before = world.requests()
    with polling(world, session, path) if case != "absent" else nullcontext():
        polls = world.requests() - before
        if polls != int(case != "absent"):
            raise Invalid(f"unexpected poll count {polls}")
        if case == "mismatch":
            env["AGENT_MAIL_SESSION"] = session + "-other"
            os.rename(path, os.path.join(world.home, mail_key(env["AGENT_MAIL_SESSION"]) + ".inbox"))
        if case in ("stale", "mismatch"):
            world.mail("sender", "send", f"{MAIL_HOST}/{env['AGENT_MAIL_SESSION']}", "boundary")
        world.count_python()
        env["PATH"] = world.env["PATH"]
        before = world.requests()
        result = execute(shell(production_command("mail", event)), b"{}", env, world.repo)
        requests = world.requests() - before
        expected = int(not enabled or case not in ("empty", "ready"))
        if result.exit_code or result.stderr or world.python_spawns() or requests != expected:
            raise Invalid(f"exit {result.exit_code}, Python starts {world.python_spawns()}, requests {requests}, expected {expected}")
        if case == "ask":
            blocked("Unanswered asks:", "boundary")(result.stdout)
        elif case in ("ready", "stale", "mismatch"):
            context(event, "]: boundary")(result.stdout)
            if world.files().get(mail_key(env["AGENT_MAIL_SESSION"]) + ".json", b"").strip() != b"1":
                raise Invalid("hook cursor did not advance")
        else:
            silent(result.stdout)
    return InboxRun(case, enabled, requests, polls, round(result.wall * 1000, 3), round(result.cpu * 1000, 3))


@dataclass(frozen=True)
class Step:
    tool: str
    tool_input: dict[str, object]
    failed: bool
    components: tuple[str, ...]


JOURNEYS = {
    "claude": (
        Step("Bash", {"command": "printf journey"}, False, ("disk", "mail")),
        Step("Edit", {"file_path": "journey.py"}, False, ("disk", "standards", "mail")),
        Step("Bash", {"command": "exit 3"}, True, ("disk",)),
    ),
    "codex": (
        Step("Bash", {"command": "printf journey"}, False, ("disk",)),
        Step("apply_patch", {"command": "*** Begin Patch\n*** Add File: journey.py\n+x = 1\n*** End Patch\n"}, False, ("disk", "standards")),
        Step("Bash", {"command": "exit 3"}, True, ("disk",)),
    ),
}
FAILURE_EVENT = {"claude": "PostToolUseFailure", "codex": "PostToolUse"}


def run_tool(world: World, step: Step) -> dict[str, object]:
    if step.tool == "Bash":
        result = subprocess.run(shell(str(step.tool_input["command"])), cwd=world.repo, env=world.env, capture_output=True)
        return {"exit_code": result.returncode, "stdout": result.stdout.decode()}
    world.write("journey.py", "x = 1\n")
    return {"success": True}


def disk_low(world: World) -> bool:
    status = subprocess.run(["python3", "-I", "-S", os.path.join(world.home, ".local/bin/agent-disk-pressure"), "status"],
                            env=world.env, capture_output=True)
    if status.returncode not in (0, 1):
        raise Invalid("agent-disk-pressure status could not read the disk")
    return status.returncode == 1


@dataclass(frozen=True)
class HookRun:
    harness: str
    step: int
    tool: str
    event: str
    component: str
    emitted: bool
    wall_ms: float


def journey(root: str, hub: Hub, native: str | None = None) -> list[HookRun]:
    """Emulated harness dispatch: real tools and production hook commands, selected by the checked-in matchers."""
    world = World(os.path.join(root, "journey"), hub, native)
    world.enroll()
    world.mail("sender", "send", f"{MAIL_HOST}/journey-claude", "journey mail")
    low = disk_low(world)
    disk_notices = 0
    records: list[HookRun] = []
    for harness, steps in JOURNEYS.items():
        registrations = subprocess_hooks(harness)
        for index, step in enumerate(steps):
            response = run_tool(world, step)
            expected_result = {"exit_code": 3, "stdout": ""} if step.failed else (
                {"exit_code": 0, "stdout": "journey"} if step.tool == "Bash" else {"success": True})
            if response != expected_result:
                raise Invalid(f"{harness} step {index}: tool result {response}")
            name = FAILURE_EVENT[harness] if step.failed else "PostToolUse"
            chain = [r for r in registrations if r.event == name and (r.matcher is None or re.fullmatch(r.matcher, step.tool))]
            if tuple(r.component for r in chain) != step.components:
                raise Invalid(f"{harness} step {index}: hook chain {[r.component for r in chain]}, expected {list(step.components)}")
            payload = json.dumps({"hook_event_name": name, "session_id": f"journey-{harness}", "cwd": world.repo,
                                  "tool_name": step.tool, "tool_input": step.tool_input, "tool_response": response}).encode()
            for registration in chain:
                env = {**world.env, "AGENT_MAIL_SESSION": f"journey-{harness}"}
                result = execute(shell(registration.command), payload, env, world.repo)
                if result.exit_code != 0 or result.stderr:
                    raise Invalid(f"{harness} step {index} {registration.component}: exit {result.exit_code}")
                if registration.component == "disk":
                    if low and disk_notices == 0:
                        context(name, prefix=DISK_NOTICE[0])(result.stdout)
                        disk_notices += 1
                    else:
                        silent(result.stdout)
                elif registration.component == "standards":
                    standards_notice(name, "python")(result.stdout)
                elif registration.component == "mail":
                    (context(name, "]: journey mail") if index == 0 else silent)(result.stdout)
                records.append(HookRun(harness, index, step.tool, name, registration.component,
                                       bool(result.stdout.strip()), round(result.wall * 1000, 3)))
    return records


@dataclass(frozen=True)
class Failure:
    case: str
    reason: str


@dataclass(frozen=True)
class CheckReport:
    cases: int
    failures: list[Failure]
    inventory: list[HarnessHooks]
    journey: list[HookRun]
    elapsed_s: float
    inbox: list[InboxRun] = field(default_factory=list)
    journey_dispatch: str = "emulated"
    mode: str = "reference"
    variants: tuple[str, ...] = ("reference",)
    schema: int = 2


NATIVE_VARIANTS: tuple[Variant, ...] = ("native", "missing-binary")
STALE_COMPONENTS = ("disk", "guard", "mail")


def run_check(mutate: Mutation | None = None, components: tuple[str, ...] = (), binary: str | None = None) -> CheckReport:
    """Reference mode when no components are named; otherwise judge their production commands natively and by fallback."""
    started = time.perf_counter()
    failures: list[Failure] = []
    selected = [c for c in cases() if (c.component in components if components else not c.native_only)]
    variants: tuple[Variant, ...] = NATIVE_VARIANTS if components else ("reference",)
    rows: list[HarnessHooks] = []
    try:
        rows = inventory()
        drift = codex_trust_drift()
        if drift:
            raise Invalid("Codex hook trust is stale (run replay.py codex-trust --write): " + "; ".join(drift))
        for component in components:
            cut_over(component)
    except Invalid as error:
        failures.append(Failure("inventory", str(error)))
    covered = {c.component for c in cases()}
    for row in rows:
        failures.extend(Failure("inventory", f"no cases for {r.component} ({row.harness} {r.event})")
                        for r in row.registrations if r.component != "session" and r.component not in covered)
    records: list[HookRun] = []
    runs = 0
    inbox: list[InboxRun] = []
    native = (binary or build_native(fixture=True)) if components else None
    with scratch_root() as root, mail_hub(root) as hub:
        if native and "mail" in components:
            for scenario in ("empty", "stale", "absent", "mismatch", "ready", "ask"):
                for enabled in (False, True):
                    runs += 1
                    try:
                        inbox.append(inbox_run(root, hub, native, scenario, enabled))
                    except (Invalid, subprocess.SubprocessError, OSError, ValueError) as error:
                        failures.append(Failure(f"inbox/{scenario} enabled={enabled}", str(error)))
        for case in selected:
            for variant in variants:
                runs += 1
                try:
                    run_case(case, root, hub, mutate, variant, native)
                except Invalid as error:
                    failures.append(Failure(f"{case.name} [{variant}]" if components else case.name, str(error)))
                except (subprocess.SubprocessError, OSError, KeyError, ValueError) as error:
                    failures.append(Failure(case.name, f"{type(error).__name__}: {error}"))
        for component in components:
            probe = next(c for c in selected if c.component == component and not c.fallback)
            runs += 1
            try:
                run_case(probe, root, hub, mutate, "corrupt-binary")
            except Invalid as error:
                failures.append(Failure(f"{probe.name} [corrupt-binary]", str(error)))
            if component in STALE_COMPONENTS:
                runs += 1
                try:
                    run_case(probe, root, hub, mutate, "stale-reference", native)
                except Invalid as error:
                    failures.append(Failure(f"{probe.name} [stale-reference]", str(error)))
        if mutate is None:
            try:
                records = journey(root, hub, native)
            except (Invalid, subprocess.SubprocessError, OSError) as error:
                failures.append(Failure("journey", str(error)))
    mode = "slice:" + ",".join(components) if components else "reference"
    all_variants = variants + (("corrupt-binary", "stale-reference") if components else ())
    return CheckReport(runs, failures, rows, records, round(time.perf_counter() - started, 3), inbox=inbox,
                       mode=mode, variants=all_variants)


@dataclass(frozen=True)
class Arm:
    name: str
    kind: Literal["floor", "profile", "reference", "native", "hookc"]
    argv: Callable[[World], list[str]]
    case: Case | None = None
    fresh_session: bool = False


def floor_arm(name: str, argv: list[str]) -> Arm:
    return Arm(name, "floor", lambda world: argv)


def import_arm(component: str, path: str) -> Arm:
    code = "import runpy, sys; sys.argv = [sys.argv[1]]; runpy.run_path(sys.argv[0], run_name='hook_fastpath_import')"
    flags = ["-I"] if component == "mail" else (["-I", "-S"] if component != "guard" else [])
    return Arm(f"{component}/import-only", "profile", lambda world: ["python3", *flags, "-c", code, os.path.join(ROOT, path)])


def bench_arms() -> list[Arm]:
    by_name = {c.name: c for c in cases()}

    def reference(name: str, fresh: bool = False, label: str = "") -> Arm:
        case = by_name[name]
        return Arm(label or name, "reference", lambda world: shell(case.command()), case, fresh)

    healthy = replace(by_name["disk/healthy"], available=None)
    return [
        floor_arm("floor/exec-true", [shutil.which("true") or "/usr/bin/true"]),
        floor_arm("floor/sh-c-true", shell("true")),
        floor_arm("floor/python-I-S", ["python3", "-I", "-S", "-c", "pass"]),
        floor_arm("floor/python", ["python3", "-c", "pass"]),
        Arm("disk/healthy-production", "reference", lambda world: shell(healthy.command()), healthy),
        import_arm("disk", "dotfiles/base/.local/bin/agent-disk-pressure"),
        reference("standards/no-match"),
        reference("standards/announced-repeat"),
        reference("standards/first-match", fresh=True),
        import_arm("standards", "dotfiles/base/.local/bin/standards"),
        reference("mail/unconfigured"),
        reference("mail/empty"),
        Arm("mail/unconfigured-direct-python", "profile",
            lambda world: ["python3", "-I", os.path.join(ROOT, "tools/mail/mail.py"), "hook", "PostToolUse"], by_name["mail/unconfigured"]),
        import_arm("mail", "tools/mail/mail.py"),
        floor_arm("mail/session-lookup-ps", ["ps", "-axo", "pid=,ppid=,lstart=,comm="]),
        reference("guard/ordinary"),
        reference("guard/wrapped-shell"),
        import_arm("guard", "dotfiles/base/.config/devin/hooks/pi-bridge-guard.py"),
        *(Arm(f"shellrule/{label}", "native", lambda world, c=by_name[f"shellrule/{name}"]: shell(c.command("native")), by_name[f"shellrule/{name}"])
          for label, name in (("allow", "ordinary"), ("deny", "grep"))),
    ]


def quantile(values: list[float], q: float) -> float:
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, max(0, int(-(-q * len(ordered) // 1)) - 1))]


@dataclass(frozen=True)
class ArmSummary:
    arm: str
    kind: str
    samples: int
    wall_ms_p50: float
    wall_ms_p95: float
    wall_ms_p99: float
    cpu_ms_p50: float
    input_bytes: int
    hub_requests_per_call: float | None


@dataclass(frozen=True)
class Unavailable:
    arm: str
    kind: str
    unavailable: str


@dataclass(frozen=True)
class Part:
    part: str
    ms_p50: float


@dataclass(frozen=True)
class Host:
    machine: str
    system: str
    release: str
    libc: str
    cpus: int | None
    python: str
    load_end: tuple[float, ...]


@dataclass(frozen=True)
class PerfGate:
    before: int | None
    after: int | None

    @property
    def quiet(self) -> bool:
        return self.before == 0 and self.after == 0


@dataclass(frozen=True)
class BenchReport:
    revision: str
    seed: int
    rounds: int
    per_round: int
    host: Host
    perf_gate: PerfGate
    arms: list[ArmSummary | Unavailable]
    apportionment: list[Part]
    process_count: str = "not measured"
    hub_cpu: str = "excluded: the hub is a separate process"
    mode: str = "reference"
    comparator: dict[str, str] | None = None
    lanes: list["LaneRun"] = field(default_factory=list)
    gate: "GateResult | None" = None
    schema: int = 2


def summarize(arm: Arm, walls: list[float], cpus: list[float], input_bytes: int, requests: int | None) -> ArmSummary:
    ms = [w * 1000 for w in walls]
    return ArmSummary(arm.name, arm.kind, len(ms), round(statistics.median(ms), 3), round(quantile(ms, 0.95), 3),
                      round(quantile(ms, 0.99), 3), round(statistics.median(cpus) * 1000, 3), input_bytes,
                      None if requests is None else round(requests / len(ms), 3))


def perf_gate(*flags: str) -> int | None:
    gate = shutil.which("perf-gate-ready")
    if not gate:
        return None
    return subprocess.run([gate, *flags], capture_output=True).returncode


def revision() -> str:
    result = subprocess.run(["git", "-C", ROOT, "rev-parse", "HEAD"], capture_output=True, text=True)
    dirty = subprocess.run(["git", "-C", ROOT, "status", "--porcelain", "--untracked-files=no"], capture_output=True, text=True)
    return result.stdout.strip() + ("+dirty" if dirty.stdout.strip() else "")


HOOKC_REVISION = "07c7fc3f5470f5fb64ce4912ba4d57f8f92da812"
HOOKC_CASES = ("guard/ordinary", "guard/wrapped-shell")
# The narrowest sound hookc gate for the guard's command field: shlex can only remove quotes and backslashes.
HOOKC_CONFIG = """[guard]
event = "PreToolUse"
tools = ["exec"]
field = "command"
contains = ["pi-subagent-bridge", "'", '"', '\\']
"""
COMPARE_CASES = ("disk/healthy", "standards/no-match", "standards/announced-repeat", "standards/first-match",
                 "mail/unconfigured", "mail/empty", "guard/ordinary", "guard/wrapped-shell", "guard/mcp-tool-name")


def hookc_command(hookc: str) -> str:
    return f'"{hookc}" guard -- {reference_command("guard", "PreToolUse")}'


def compare_arms(hookc: str | None) -> list[Arm]:
    """Reference and production (native) command per case, hookc where it can do the same work, and spawn floors."""
    by_name = {c.name: c for c in cases()}
    arms = [floor_arm("floor/exec-true", [shutil.which("true") or "/usr/bin/true"]), floor_arm("floor/sh-c-true", shell("true"))]
    for name in COMPARE_CASES:
        case = by_name[name]
        if case.component == "disk":
            case = replace(case, available=None)
        fresh = name == "standards/first-match"
        arms.append(Arm(f"reference:{name}", "reference", lambda world, c=case: shell(c.command("reference")), case, fresh))
        arms.append(Arm(f"native:{name}", "native", lambda world, c=case: shell(c.command("native")), case, fresh))
        if name in HOOKC_CASES and hookc:
            arms.append(Arm(f"hookc:{name}", "hookc", lambda world: shell(hookc_command(hookc)), case, fresh))
    return arms


def run_bench(rounds: int, per_round: int, seed: int, mutate: Mutation | None = None,
              only: tuple[str, ...] = (), arms: list[Arm] | None = None, native: str | None = None,
              hookc: str | None = None, mode: str = "reference") -> BenchReport:
    arms = [a for a in (arms if arms is not None else bench_arms()) if not only or a.name in only]
    walls: dict[str, list[float]] = {a.name: [] for a in arms}
    cpus: dict[str, list[float]] = {a.name: [] for a in arms}
    requests: dict[str, int] = {a.name: 0 for a in arms}
    inputs: dict[str, int] = {}
    unavailable: dict[str, str] = {}
    order = random.Random(seed)
    quiet_before = perf_gate()
    with scratch_root() as root, mail_hub(root) as hub:
        worlds: dict[str, World] = {}
        for arm in arms:
            case = arm.case or Case(arm.name, "floor", "", raw(b""), silent, none)
            world = prepare(replace(case, name="bench-" + arm.name.replace(":", "-")), root, hub,
                            native if arm.kind == "native" else None)
            if arm.kind == "hookc":
                os.makedirs(os.path.join(world.home, ".claude"), exist_ok=True)
                with open(os.path.join(world.home, ".claude/hookc.toml"), "w", encoding="utf-8") as stream:
                    stream.write(HOOKC_CONFIG)
            worlds[arm.name] = world
            if case.component == "disk" and case.available is None and disk_low(world):
                unavailable[arm.name] = "host disk is below the 16 GiB threshold"
        live = [a for a in arms if a.name not in unavailable]
        for round_index in range(rounds):
            order.shuffle(live)
            for arm in live:
                world = worlds[arm.name]
                case = arm.case
                env = case.environment(world) if case else world.env
                for sample in range(per_round):
                    stdin = case.payload(world) if case else b""
                    if arm.fresh_session:
                        data = json.loads(stdin)
                        data["session_id"] = f"bench-{round_index}-{sample}"
                        stdin = json.dumps(data).encode()
                    argv = arm.argv(world)
                    if mutate and case:
                        argv = shell(mutate(case, argv[-1])) if argv[:2] == ["/bin/sh", "-c"] else argv
                    count = world.requests()
                    result = execute(argv, stdin, env, world.repo)
                    requests[arm.name] += world.requests() - count
                    if case:
                        try:
                            if result.exit_code != case.exit_code or not case.stderr(result.stderr):
                                raise Invalid(f"exit {result.exit_code}")
                            case.output(result.stdout)
                        except Invalid as error:
                            raise Invalid(f"{arm.name}: invalid sample: {error}") from None
                    elif result.exit_code != 0:
                        raise Invalid(f"{arm.name}: exit {result.exit_code}")
                    inputs[arm.name] = len(stdin)
                    walls[arm.name].append(result.wall)
                    cpus[arm.name].append(result.cpu)
    quiet_after = perf_gate("-1")
    rows: list[ArmSummary | Unavailable] = []
    for arm in arms:
        if arm.name in unavailable:
            rows.append(Unavailable(arm.name, arm.kind, unavailable[arm.name]))
        else:
            mail = arm.case is not None and arm.case.component == "mail"
            rows.append(summarize(arm, walls[arm.name], cpus[arm.name], inputs[arm.name], requests[arm.name] if mail else None))
    if mode == "compare" and not hookc:
        rows.append(Unavailable("hookc", "hookc", "no --hookc binary given"))
    host = Host(platform.machine(), platform.system(), platform.release(), "-".join(platform.libc_ver()) or "system",
                os.cpu_count(), platform.python_version(), tuple(round(x, 2) for x in os.getloadavg()))
    summaries = [row for row in rows if isinstance(row, ArmSummary)]
    return BenchReport(revision(), seed, rounds, per_round, host, PerfGate(quiet_before, quiet_after), rows, apportion(summaries),
                       mode=mode, comparator=comparator(hookc))


def comparator(hookc: str | None) -> dict[str, str] | None:
    if not hookc:
        return None
    version = subprocess.run([hookc, "--version"], capture_output=True, text=True).stdout.strip()
    with open(hookc, "rb") as stream:
        digest = hashlib.sha256(stream.read()).hexdigest()
    return {"version": version, "source": f"laputa-systems/hookc@{HOOKC_REVISION}", "sha256": digest, "config": HOOKC_CONFIG}


def apportion(rows: list[ArmSummary]) -> list[Part]:
    p50 = {row.arm: row.wall_ms_p50 for row in rows}
    parts: list[tuple[str, str, str]] = [
        ("process spawn", "floor/exec-true", ""),
        ("hook shell wrapper", "floor/sh-c-true", "floor/exec-true"),
        ("python startup (-I -S)", "floor/python-I-S", "floor/exec-true"),
        ("python site import (guard runs without -I -S)", "floor/python", "floor/python-I-S"),
        ("disk module import", "disk/import-only", "floor/python-I-S"),
        ("disk hook body", "disk/healthy-production", "disk/import-only"),
        ("standards module import", "standards/import-only", "floor/python-I-S"),
        ("standards no-match body", "standards/no-match", "standards/import-only"),
        ("standards repeat body (file read, rule parse, selection)", "standards/announced-repeat", "standards/import-only"),
        ("mail sh launcher", "mail/unconfigured", "mail/unconfigured-direct-python"),
        ("mail module import", "mail/import-only", "floor/python-I-S"),
        ("mail enrolled body (config, lock, hub round trip)", "mail/empty", "mail/unconfigured"),
        ("mail session lookup when AGENT_MAIL_SESSION is unset", "mail/session-lookup-ps", ""),
        ("guard module import", "guard/import-only", "floor/python"),
        ("guard body", "guard/wrapped-shell", "guard/import-only"),
        ("shellrule hook over the shell wrapper, allowed call (usr-hook exec, parse)", "shellrule/allow", "floor/sh-c-true"),
        ("shellrule hook over the shell wrapper, denied call", "shellrule/deny", "floor/sh-c-true"),
    ]
    found = [Part(part, round(p50[arm] - (p50[base] if base else 0), 3))
             for part, arm, base in parts if arm in p50 and (not base or base in p50)]
    return sorted(found, key=lambda part: -part.ms_p50)


def regressions(baseline: ArmSummary, candidate: ArmSummary) -> list[str]:
    """Hard-gate rule: p50/p95 may not grow by more than max(5%, 1 ms), p99 by more than 10%."""
    pairs = (("p50", baseline.wall_ms_p50, candidate.wall_ms_p50, 0.05, 1.0),
             ("p95", baseline.wall_ms_p95, candidate.wall_ms_p95, 0.05, 1.0),
             ("p99", baseline.wall_ms_p99, candidate.wall_ms_p99, 0.10, 0.0))
    return [f"{candidate.arm}: {label} {base:.3f} -> {cand:.3f} ms" for label, base, cand, ratio, floor in pairs
            if cand - base > max(base * ratio, floor)]


@dataclass(frozen=True)
class LaneRun:
    arm: str
    lanes: int
    completed: int
    seconds: float
    calls_per_s: float
    wall_ms_p50: float
    wall_ms_p95: float
    wall_ms_p99: float


# Hook chains of one ordinary Claude call, per the checked-in matchers (journey).
MIX = {"Bash": ("disk/healthy", "mail/empty"), "Edit": ("disk/healthy", "standards/announced-repeat", "mail/empty")}


def lane_throughput(arms: list[Arm], native: str | None, lanes: tuple[int, ...], calls: int) -> list[LaneRun]:
    """Concurrent validated hook calls on the ordinary Bash+Edit mix, per arm kind and lane count."""
    by_name = {a.name: a for a in arms}
    runs: list[LaneRun] = []
    with scratch_root() as root, mail_hub(root) as hub:
        for kind in ("reference", "native"):
            chain = [by_name[f"{kind}:{name}"] for tool in ("Bash", "Edit") for name in MIX[tool]]
            worlds = {a.name: prepare(replace(a.case, name=f"lanes-{a.name.replace(':', '-')}"), root, hub,
                                      native if kind == "native" else None) for a in {a.name: a for a in chain}.values() if a.case}
            for count in lanes:
                walls: list[float] = []
                lock = threading.Lock()
                errors: list[str] = []

                def worker(index: int, chain: list[Arm], worlds: dict[str, World], walls: list[float],
                           errors: list[str], lock: threading.Lock) -> None:
                    for call in range(calls):
                        arm = chain[(index + call) % len(chain)]
                        world, case = worlds[arm.name], arm.case
                        assert case is not None
                        result = execute(arm.argv(world), case.payload(world), case.environment(world), world.repo)
                        try:
                            if result.exit_code != case.exit_code:
                                raise Invalid(f"exit {result.exit_code}")
                            case.output(result.stdout)
                        except Invalid as error:
                            errors.append(f"{arm.name}: {error}")
                            return
                        with lock:
                            walls.append(result.wall)

                threads = [threading.Thread(target=worker, args=(i, chain, worlds, walls, errors, lock)) for i in range(count)]
                started = time.perf_counter()
                for thread in threads:
                    thread.start()
                for thread in threads:
                    thread.join()
                elapsed = time.perf_counter() - started
                if errors:
                    raise Invalid(f"{kind} x{count}: {errors[0]}")
                ms = [w * 1000 for w in walls]
                runs.append(LaneRun(kind, count, len(walls), round(elapsed, 3), round(len(walls) / elapsed, 1),
                                    round(statistics.median(ms), 3), round(quantile(ms, 0.95), 3), round(quantile(ms, 0.99), 3)))
    return runs


@dataclass(frozen=True)
class GateResult:
    judged: bool
    regressions: list[str]
    hookc: list[str]
    mix_ms_p50: dict[str, dict[str, float]]
    reductions: dict[str, float]


def gate(report: BenchReport) -> GateResult:
    """Native must not regress any case against the reference, and must meet or beat hookc on equal work."""
    rows = {row.arm: row for row in report.arms if isinstance(row, ArmSummary)}
    found: list[str] = []
    versus: list[str] = []
    for name in COMPARE_CASES:
        reference, native = rows.get(f"reference:{name}"), rows.get(f"native:{name}")
        if reference and native:
            found.extend(regressions(reference, native))
        if f"hookc:{name}" in rows and native:
            versus.extend(r for r in regressions(rows[f"hookc:{name}"], native) if not r.split(": ")[1].startswith("p99"))
    mix: dict[str, dict[str, float]] = {}
    reductions: dict[str, float] = {}
    for tool, chain in MIX.items():
        totals = {kind: sum(rows[f"{kind}:{n}"].wall_ms_p50 for n in chain) for kind in ("reference", "native")
                  if all(f"{kind}:{n}" in rows for n in chain)}
        cpu = {kind + "-cpu": sum(rows[f"{kind}:{n}"].cpu_ms_p50 for n in chain) for kind in ("reference", "native")
               if all(f"{kind}:{n}" in rows for n in chain)}
        mix[tool] = {**totals, **cpu}
        if len(totals) == 2:
            reductions[tool] = round(1 - totals["native"] / totals["reference"], 3)
            reductions[tool + "-cpu"] = round(1 - cpu["native-cpu"] / cpu["reference-cpu"], 3)
    return GateResult(report.perf_gate.quiet, found, versus, mix, reductions)


def render(report: BenchReport) -> str:
    lines = [f"{'arm':<40} {'n':>5} {'p50 ms':>9} {'p95 ms':>9} {'p99 ms':>9} {'cpu ms':>8}"]
    for row in report.arms:
        if isinstance(row, Unavailable):
            lines.append(f"{row.arm:<40} unavailable: {row.unavailable}")
        else:
            lines.append(f"{row.arm:<40} {row.samples:>5} {row.wall_ms_p50:>9.2f} {row.wall_ms_p95:>9.2f} "
                         f"{row.wall_ms_p99:>9.2f} {row.cpu_ms_p50:>8.2f}")
    lines.append("apportionment (median differences, ms):")
    lines.extend(f"  {part.ms_p50:>8.2f}  {part.part}" for part in report.apportionment)
    for run in report.lanes:
        lines.append(f"lanes {run.arm:<10} x{run.lanes:<3} {run.completed:>6} calls {run.calls_per_s:>8.1f}/s "
                     f"p50 {run.wall_ms_p50:.2f} p95 {run.wall_ms_p95:.2f} p99 {run.wall_ms_p99:.2f} ms")
    if report.gate:
        lines.append(f"mix p50 ms: {report.gate.mix_ms_p50}; reductions {report.gate.reductions}")
        lines.extend(f"REGRESSION {r}" for r in report.gate.regressions)
        lines.extend(f"BEHIND HOOKC {r}" for r in report.gate.hookc)
    perf = report.perf_gate
    lines.append(f"perf-gate-ready before={perf.before} after={perf.after} quiet={perf.quiet}")
    return "\n".join(lines)


def document(report: CheckReport | BenchReport) -> str:
    data = asdict(report)
    if isinstance(report, BenchReport):
        data["perf_gate"]["quiet"] = report.perf_gate.quiet
    return json.dumps(data, indent=2)


def run_harness(name: str, native: bool) -> int:
    harness = load_sibling("harness")
    runs, failures = [], []
    binary = build_native(fixture=True) if native else None
    with scratch_root() as root, mail_hub(root) as hub:
        for variant in (None, binary) if native else (None,):
            try:
                runs.append(asdict(harness.run(name, variant, root, hub)))
            except (Invalid, subprocess.SubprocessError, OSError) as error:
                failures.append(f"{name} [{'native' if variant else 'missing-binary'}]: {error}")
    print(json.dumps({"mode": f"harness:{name}", "dispatch": "native harness", "runs": runs, "failures": failures}, indent=2))
    for failure in failures:
        print(f"FAIL {failure}", file=sys.stderr)
    print(f"harness:{name}: {len(runs)} runs, {len(failures)} failures", file=sys.stderr)
    return 1 if failures else 0


def load_sibling(name: str):
    """Import a sibling module; `python3 -I` drops the script directory from sys.path."""
    sys.modules.setdefault("replay", sys.modules[__name__])
    spec = importlib.util.spec_from_file_location(f"hook_fastpath_{name}", os.path.join(ROOT, f"tools/hook-fastpath/{name}.py"))
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="replay.py", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter,
                                     epilog="Examples:\n  python3 -I tools/hook-fastpath/replay.py check --reference\n"
                                            "  python3 -I tools/hook-fastpath/replay.py bench --reference --rounds 5 --per-round 40\n\n"
                                            "Ctrl-C stops the run, removes its scratch home and hub, and exits by SIGINT (130 in a shell).\n"
                                            "Nothing is saved; rerun from the start.")
    commands = parser.add_subparsers(dest="command", required=True)
    trust = commands.add_parser("codex-trust", help="list Codex hook trust drift; --write re-trusts the checked-in hook definitions")
    trust.add_argument("--write", action="store_true", help="rewrite stale trusted_hash entries in the Codex config")
    check = commands.add_parser("check", help="offline conformance of the reference hooks; exit 1 on any mismatch")
    target = check.add_mutually_exclusive_group(required=True)
    target.add_argument("--reference", action="store_true", help="judge the Python reference hooks")
    target.add_argument("--slice", choices=(*COMPONENTS, "shell"), action="append",
                        help="judge a component's production command with usr-hook installed and missing, or the shell shims (repeatable)")
    target.add_argument("--all", action="store_true", help="every component slice")
    target.add_argument("--harness", choices=("claude", "codex"),
                        help="drive the installed harness against a scripted loopback model with the production hooks")
    check.add_argument("--native", action="store_true", help="with --harness: also run with usr-hook installed (zero python3 starts)")
    check.add_argument("--native-binary", metavar="PATH",
                       help="with --slice/--all: a prebuilt fixture usr-hook (cargo build --release --features fixture) instead of building")
    bench = commands.add_parser("bench", help="validated timings; JSON on stdout, table on stderr")
    arms = bench.add_mutually_exclusive_group(required=True)
    arms.add_argument("--reference", action="store_true", help="time the reference hooks beside spawn, interpreter and import floors")
    arms.add_argument("--compare", action="store_true", help="time reference vs production (usr-hook) commands per case, and hookc")
    bench.add_argument("--gate", action="store_true", help="with --compare: exit 1 on a regression or a loss to hookc, 2 on a busy host")
    bench.add_argument("--hookc", metavar="PATH", help=f"hookc built from laputa-systems/hookc@{HOOKC_REVISION[:12]}")
    bench.add_argument("--lanes", default="1,4,16,64", help="with --compare: concurrent lane counts for the mix (default: 1,4,16,64)")
    bench.add_argument("--lane-calls", type=int, default=50, help="validated calls per lane (default: 50)")
    bench.add_argument("--rounds", type=int, default=5, help="interleaved rounds (default: 5)")
    bench.add_argument("--per-round", type=int, default=40, help="samples per arm per round (default: 40)")
    bench.add_argument("--seed", type=int, default=1, help="arm order seed (default: 1)")
    bench.add_argument("--only", default="", help="comma-separated arm names")
    options = parser.parse_args(argv)
    if options.command == "codex-trust":
        if options.write:
            print(f"rewrote {write_codex_trust()} trusted_hash lines", file=sys.stderr)
        drift = codex_trust_drift()
        for line in drift:
            print(line)
        return 1 if drift else 0
    if options.command == "check":
        if options.native and not options.harness:
            parser.error("--native needs --harness")
        if options.harness:
            return run_harness(options.harness, options.native)
        components = COMPONENTS if options.all else tuple(c for c in options.slice or () if c != "shell")
        shell_status = 0
        if "shell" in (options.slice or ()):
            shell_status = int(load_sibling("shell").main(["check"]))
            if not components:
                return shell_status
        try:
            binary = os.path.abspath(options.native_binary) if options.native_binary else None
            checked = run_check(components=components, binary=binary)
        except Invalid as error:
            print(f"check: {error}", file=sys.stderr)
            return 1
        print(document(checked))
        for failure in checked.failures:
            print(f"FAIL {failure.case}: {failure.reason}", file=sys.stderr)
        print(f"{checked.mode}: {checked.cases} runs, {len(checked.failures)} failures, {checked.elapsed_s} s", file=sys.stderr)
        return 1 if checked.failures or shell_status else 0
    if options.rounds < 1 or options.per_round < 1:
        parser.error("--rounds and --per-round must be at least 1")
    if options.gate and not options.compare:
        parser.error("--gate needs --compare")
    hookc = os.path.abspath(options.hookc) if options.hookc else None
    candidates = compare_arms(hookc) if options.compare else bench_arms()
    only = tuple(n for n in options.only.split(",") if n)
    unknown = set(only) - {a.name for a in candidates}
    if unknown:
        parser.error(f"unknown arm: {', '.join(sorted(unknown))}")
    try:
        if options.compare:
            native = build_native(fixture=False)
            report = run_bench(options.rounds, options.per_round, options.seed, only=only, arms=candidates,
                               native=native, hookc=hookc, mode="compare")
            lanes = tuple(int(n) for n in options.lanes.split(",") if n)
            if lanes:
                report = replace(report, lanes=lane_throughput(candidates, native, lanes, options.lane_calls))
            report = replace(report, gate=gate(report))
        else:
            chosen = [a for a in candidates if not only or a.name in only]
            native = build_native(fixture=False) if any(a.kind == "native" for a in chosen) else None
            report = run_bench(options.rounds, options.per_round, options.seed, only=only, native=native)
    except (Invalid, subprocess.SubprocessError, OSError) as error:
        print(f"bench: {error}", file=sys.stderr)
        return 1
    print(document(report))
    print(render(report), file=sys.stderr)
    if options.gate and report.gate:
        if report.gate.regressions or report.gate.hookc:
            return 1
        if not report.gate.judged:
            print("bench: host was busy (perf-gate-ready); timings are observations, not a gate", file=sys.stderr)
            return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("replay: interrupted; scratch removed, nothing saved", file=sys.stderr)
        signal.signal(signal.SIGINT, signal.SIG_DFL)
        os.kill(os.getpid(), signal.SIGINT)
