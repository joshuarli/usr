#!/usr/bin/env python3
"""Register usr's agent-mail MCP server and retire the Intercom installation.

Claude (~/.claude.json) and Pi (~/.pi/agent/mcp.json) get an owned `agent-mail`
stdio entry; Codex and OpenCode read their tracked configuration entries. Every
run also removes what earlier syncs installed for Intercom: the companion
launchers in ~/.local/bin, the ~/.local/share/agent-intercom installs, the
claude-intercom MCP entry, the Pi broker configuration and an owned OpenCode
plugin registration. Entries and files this tool does not recognize are
preserved and reported.
"""
from __future__ import annotations

import json
import os
import re
from pathlib import Path
import stat
import sys
import tempfile
from typing import NoReturn, cast

sys.path.insert(0, str(Path(__file__).resolve().parent))
from harnesses import read_switches  # noqa: E402

NAME = "agent-mail"
LEGACY_MCP_NAME = "claude-intercom"
LEGACY_TREES = ("agent-intercom-claude", "agent-intercom-codex", "agent-intercom-opencode")
LEGACY_SHIMS = ("claude-intercom-hook", "claude-intercom-mcp", "claude-intercom-worker",
                "cci", "ccim", "codex-intercom-mcp", "codex-intercom-bridge", "coi")
LEGACY_MARKERS = ("agent-intercom", "claude-intercom", "codex-intercom",
                  "claude-server.mjs", "codex-server.mjs")
LEGACY_PI_KEYS = ("brokerCommand", "brokerArgs", "inboundTrigger", "confirmSend",
                  "usrBrokerProfile")
LEGACY_PI_STATE_FILES = ("broker-access.json", "broker-admin.json")
LEGACY_PI_STATE_DIRS = ("inbox", "outbox", "opencode-control")
LEGACY_PI_SOCKETS = ("remote-gateway.sock",)
OPENCODE_SCHEMA = "https://opencode.ai/config.json"


def die(message: str) -> NoReturn:
    raise ValueError(message)


def home_of(env: dict[str, str]) -> Path:
    home = Path(env["HOME"])
    if not home.is_absolute():
        die("HOME must be absolute")
    return home


def _base(env: dict[str, str], variable: str, default: Path) -> Path:
    base = Path(env.get(variable) or default)
    if not base.is_absolute():
        die(f"{variable} must be absolute")
    return base


def bin_dir(env: dict[str, str]) -> Path:
    return home_of(env) / ".local/bin"


def claude_config(env: dict[str, str]) -> Path:
    return home_of(env) / ".claude.json"


def pi_config(env: dict[str, str]) -> Path:
    return home_of(env) / ".pi/agent/mcp.json"


def legacy_root(env: dict[str, str]) -> Path:
    return _base(env, "XDG_DATA_HOME", home_of(env) / ".local/share") / "agent-intercom"


def legacy_pi_dir(env: dict[str, str]) -> Path:
    return home_of(env) / ".pi/agent/intercom"


def legacy_opencode_config(env: dict[str, str]) -> Path:
    return _base(env, "XDG_CONFIG_HOME", home_of(env) / ".config") / "opencode/opencode.jsonc"


def enrolled(env: dict[str, str]) -> bool:
    credential = _base(env, "XDG_CONFIG_HOME", home_of(env) / ".config") / "agent-mail/host.json"
    return credential.is_file() and not credential.is_symlink()


def desired_claude_entry() -> dict[str, object]:
    return {"type": "stdio", "command": NAME, "args": ["mcp"]}


def desired_pi_entry() -> dict[str, object]:
    return {"command": NAME, "args": ["mcp"], "exposure": "direct"}


def mail_entry(entry: object, *, pi: bool) -> bool:
    fields = {"type", "command", "args", "env"}
    if pi:
        fields.add("exposure")
    if not isinstance(entry, dict) or not set(entry).issubset(fields):
        return False
    if "exposure" in entry and entry["exposure"] != "direct":
        return False
    if entry.get("type", "stdio") != "stdio" or entry.get("env"):
        return False
    command = entry.get("command")
    if not isinstance(command, str) or Path(command).name != NAME:
        return False
    return entry.get("args") == ["mcp"]


def legacy_entry(entry: object) -> bool:
    if not isinstance(entry, dict):
        return False
    command = entry.get("command")
    args = entry.get("args")
    if not isinstance(command, str):
        return False
    if Path(command).name in LEGACY_SHIMS:
        return True
    return (Path(command).name == "node" and isinstance(args, list) and len(args) == 1
            and isinstance(args[0], str) and args[0].endswith("/agent-intercom-claude/dist/claude-server.mjs"))


def _read_json(file: Path, label: str) -> tuple[dict[str, object], bytes | None]:
    if file.is_symlink():
        die(f"refusing symlinked {label} configuration: {file}")
    if not file.exists():
        return {}, None
    original = file.read_bytes()
    try:
        value = json.loads(original)
    except (UnicodeError, ValueError) as exc:
        die(f"cannot parse {file}: {exc}")
    if not isinstance(value, dict):
        die(f"{file} must contain an object")
    return cast(dict[str, object], value), original


def _write_json(file: Path, data: dict[str, object], original: bytes | None) -> None:
    file.parent.mkdir(parents=True, exist_ok=True)
    payload = (json.dumps(data, ensure_ascii=False, indent=2) + "\n").encode()
    if original == payload:
        return
    if original is not None and file.read_bytes() != original:
        die(f"{file} changed concurrently; retry sync")
    mode = stat.S_IMODE(file.stat().st_mode) if original is not None and file.exists() else 0o600
    fd, temporary = tempfile.mkstemp(prefix=".mail-mcp.", dir=file.parent)
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "wb") as output:
            output.write(payload)
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, file)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def sync_servers(file: Path, label: str, desired: dict[str, object], action: str) -> str:
    data, original = _read_json(file, label)
    raw = data.get("mcpServers", {})
    if not isinstance(raw, dict):
        die(f"{file} mcpServers must be an object")
    servers = cast(dict[str, object], raw)
    current = servers.get(NAME)
    pi = label == "Pi"
    if current is not None and not mail_entry(current, pi=pi):
        die(f"{file} already names a different {NAME} MCP server; leaving it unchanged")
    needs_exposure = pi and isinstance(current, dict) and "exposure" not in current
    retired = servers.get(LEGACY_MCP_NAME)
    if retired is not None and not legacy_entry(retired):
        retired = None
    if action == "check":
        if current is None:
            die(f"{NAME} MCP registration is missing from {file}")
        if needs_exposure:
            die(f"{NAME} MCP registration in {file} needs direct exposure; run sync")
        if retired is not None:
            die(f"{file} still registers the retired {LEGACY_MCP_NAME} MCP server")
        return "current"
    if action == "remove":
        changed = False
        if retired is not None:
            del servers[LEGACY_MCP_NAME]
            changed = True
        if current is not None:
            del servers[NAME]
            changed = True
        if not changed:
            return "absent"
        if not servers:
            data.pop("mcpServers", None)
        _write_json(file, data, original)
        return "removed"
    changed = False
    if retired is not None:
        del servers[LEGACY_MCP_NAME]
        changed = True
    if needs_exposure and isinstance(current, dict):
        current["exposure"] = desired["exposure"]
        changed = True
    if current is None:
        servers[NAME] = desired
        data["mcpServers"] = servers
        changed = True
    if changed:
        _write_json(file, data, original)
    return "registered" if changed else "current"


def shim_is_ours(launcher: Path) -> bool:
    if launcher.is_symlink():
        return "agent-intercom" in os.readlink(launcher)
    try:
        if not launcher.is_file() or launcher.stat().st_size > 65536:
            return False
        body = launcher.read_text(encoding="utf8", errors="ignore")
    except OSError:
        return False
    return any(marker in body for marker in LEGACY_MARKERS)


def remove_shims(env: dict[str, str]) -> list[str]:
    removed: list[str] = []
    directory = bin_dir(env)
    for name in LEGACY_SHIMS:
        launcher = directory / name
        if not launcher.exists() and not launcher.is_symlink():
            continue
        if shim_is_ours(launcher):
            launcher.unlink()
            removed.append(str(launcher))
        else:
            print(f"sync: keeping unrecognized launcher {launcher}", file=sys.stderr)
    return removed


def tree_is_ours(directory: Path, name: str) -> bool:
    try:
        receipt = json.loads((directory / ".usr-companion.json").read_text())
    except (OSError, ValueError):
        receipt = None
    if isinstance(receipt, dict) and receipt.get("companion") == name:
        return True
    try:
        manifest = json.loads((directory / "package.json").read_text())
    except (OSError, ValueError):
        return False
    return bool(isinstance(manifest, dict) and manifest.get("name") == f"@dataforxyz/{name}")


def remove_tree(directory: Path, name: str) -> bool:
    if directory.is_symlink() or not directory.is_dir():
        print(f"sync: keeping unrecognized install root {directory}", file=sys.stderr)
        return False
    if not tree_is_ours(directory, name):
        print(f"sync: keeping unrecognized install tree {directory}", file=sys.stderr)
        return False
    for path in sorted(directory.rglob("*"), reverse=True):
        if path.is_symlink() or path.is_file():
            path.unlink()
        elif path.is_dir():
            path.rmdir()
    directory.rmdir()
    return True


def remove_legacy_trees(env: dict[str, str]) -> None:
    root = legacy_root(env)
    if root.is_symlink():
        die(f"refusing symlinked legacy install root: {root}")
    for name in LEGACY_TREES:
        directory = root / name
        if not directory.exists() and not directory.is_symlink():
            continue
        remove_tree(directory, name)
    for extra in sorted(root.iterdir()) if root.is_dir() else []:
        print(f"sync: keeping unrecognized install tree {extra}", file=sys.stderr)
    if root.is_dir():
        try:
            root.rmdir()
        except OSError:
            pass


def legacy_pi_state(path: Path) -> bool:
    """Remove one piece of the Pi Intercom broker's runtime state, if it is exactly that."""
    mode = path.lstat().st_mode
    if path.name in LEGACY_PI_STATE_FILES and stat.S_ISREG(mode):
        path.unlink()
        return True
    if path.name in LEGACY_PI_SOCKETS and stat.S_ISSOCK(mode):
        path.unlink()
        return True
    if path.name in LEGACY_PI_STATE_DIRS and stat.S_ISDIR(mode):
        entries = list(path.iterdir())
        if all(stat.S_ISREG(entry.lstat().st_mode) and re.fullmatch(r"[0-9a-f]{64}\.json", entry.name)
               for entry in entries):
            for entry in entries:
                entry.unlink()
            path.rmdir()
            return True
    return False


def remove_legacy_pi(env: dict[str, str]) -> None:
    directory = legacy_pi_dir(env)
    if directory.is_symlink():
        die(f"refusing symlinked legacy Pi configuration: {directory}")
    file = directory / "config.json"
    if file.is_symlink():
        die(f"refusing symlinked legacy Pi configuration: {file}")
    if file.is_file():
        try:
            data = json.loads(file.read_text())
        except (OSError, ValueError):
            data = None
        if isinstance(data, dict) and any(key in data for key in LEGACY_PI_KEYS):
            file.unlink()
        else:
            print(f"sync: keeping unrecognized Pi configuration {file}", file=sys.stderr)
    if directory.is_dir():
        for extra in sorted(directory.iterdir()):
            if not legacy_pi_state(extra):
                print(f"sync: keeping unrecognized Pi configuration {extra}", file=sys.stderr)
        try:
            directory.rmdir()
        except OSError:
            pass


def opencode_plugin_ours(item: object, env: dict[str, str]) -> bool:
    root = str(legacy_root(env) / "agent-intercom-opencode")
    return isinstance(item, str) and (item == root or
                                      (item.startswith(root + "/dist/") and item.endswith(".mjs")))


def remove_legacy_opencode(env: dict[str, str]) -> bool:
    target = legacy_opencode_config(env)
    data, original = _read_json(target, "OpenCode")
    if original is None:
        return False
    values = data.get("plugins", [])
    if not isinstance(values, list) or not all(isinstance(item, str) for item in values):
        die(f"{target} plugins must be a list of paths")
    kept = [item for item in values if not opencode_plugin_ours(item, env)]
    if len(kept) == len(values):
        return False
    if kept:
        data["plugins"] = kept
    else:
        data.pop("plugins", None)
    if data == {"$schema": OPENCODE_SCHEMA}:
        target.unlink()
    else:
        _write_json(target, data, original)
    return True


def enabled() -> tuple[bool, bool]:
    switches = read_switches()
    return switches["claude"], switches["pi"]


def install(env: dict[str, str]) -> int:
    claude, pi = enabled()
    if claude:
        result = sync_servers(claude_config(env), "Claude", desired_claude_entry(), "install")
        if result == "registered":
            print("sync: registered agent-mail MCP server for Claude Code")
    if pi:
        result = sync_servers(pi_config(env), "Pi", desired_pi_entry(), "install")
        if result == "registered":
            print("sync: registered agent-mail MCP server for Pi")
    for path in remove_shims(env):
        print(f"sync: removed retired Intercom launcher {path}")
    remove_legacy_trees(env)
    remove_legacy_pi(env)
    if remove_legacy_opencode(env):
        print("sync: removed retired OpenCode Intercom plugin registration")
    if not enrolled(env):
        print("sync: agent-mail is not enrolled on this host; copy host.json from the hub host "
              "(docs/mail.md)", file=sys.stderr)
    return 0


def check(env: dict[str, str]) -> int:
    claude, pi = enabled()
    if claude:
        sync_servers(claude_config(env), "Claude", desired_claude_entry(), "check")
    if pi:
        sync_servers(pi_config(env), "Pi", desired_pi_entry(), "check")
    if any(shim_is_ours(bin_dir(env) / name) for name in LEGACY_SHIMS):
        die("retired Intercom launchers are still installed")
    if legacy_root(env).exists():
        die(f"retired Intercom install root is still present: {legacy_root(env)}")
    if legacy_pi_dir(env).exists():
        die(f"retired Pi Intercom configuration is still present: {legacy_pi_dir(env)}")
    print("ok: agent-mail MCP registered and Intercom installation retired")
    return 0


def remove(env: dict[str, str]) -> int:
    for path in remove_shims(env):
        print(f"sync: removed retired Intercom launcher {path}")
    remove_legacy_trees(env)
    remove_legacy_pi(env)
    remove_legacy_opencode(env)
    for file, label, desired in ((claude_config(env), "Claude", desired_claude_entry()),
                                 (pi_config(env), "Pi", desired_pi_entry())):
        result = sync_servers(file, label, desired, "remove")
        if result == "removed":
            print(f"sync: unregistered agent-mail MCP server from {file}")
    return 0


def main() -> int:
    actions = {"check": check, "install": install, "remove": remove}
    if len(sys.argv) != 2 or sys.argv[1] not in actions:
        print("usage: mail_mcp.py {check|install|remove}", file=sys.stderr)
        return 2
    try:
        return actions[sys.argv[1]](dict(os.environ))
    except (OSError, ValueError) as exc:
        print(f"sync: agent-mail: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
