"""Reconcile the usr home as a graph of typed tasks."""

from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from collections.abc import Mapping
from concurrent.futures import Future, ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from buildlib.dag import Graph, GraphError, Probe, Result, Task, default_jobs
from links import LinkError, discover
from link_plan import plan_links
from link_apply import LinkApplyError, apply as apply_link_plan
from installer import CTRS_GUEST_FILES, Installer, SkipInstall, agent_desktop_bundle_problem, default_tools
from harnesses import bridge_enabled, install_enabled, read_switches
from host_files import host_path
import pi_auth
from pi_extensions import missing as missing_pi_extensions
from report import TaskLine, render, render_json
from ownership import (capture_new, claims_lock, merge_claims, records, ownership_lock, fingerprint, read_manifest,
                       link_location, location, migration, settle)

ROOT = Path(__file__).resolve().parents[2]
BRIDGE = ROOT / "tools/sync/claude-worker.py"
PI_BRIDGE = ROOT / "tools/sync/pi-worker.py"
OPENCODE_BRIDGE = ROOT / "tools/sync/opencode-worker.py"
MAIL = ROOT / "tools/sync/mail_mcp.py"

NODE_RUNTIME_TOOLS = frozenset({"cmd", "cf", "pi", "dsh"})
TOOL_EXECUTABLES = {
    "nodejs": ("node", "npm"), "ffmpeg": ("ffmpeg", "ffprobe"),
    "shuck": ("shellcheck",), "opencode": ("opencode",), "lz": ("less",),
    "ghostty": ("ghostty-custom",), "ghostty-custom": ("ghostty-custom",),
    "player": ("player",), "antigravity": ("agy",), "bctl": ("bctl",),
    "ssh": ("ssh",),
}


@dataclass(frozen=True)
class Context:
    root: Path
    home: Path
    platform: str
    profile: str
    env: dict[str, str]
    target: Path | None = None

    @property
    def link_target(self) -> Path:
        return self.target or self.home

    @property
    def state(self) -> Path:
        """The home's ownership record, which tools, kache and uninstall use."""
        return location(self.env, self.home)

    @property
    def link_state(self) -> Path:
        """The record `links` writes: the home's record, or one inside an alternate `TARGET`."""
        return link_location(self.env, self.home, self.link_target)


def context() -> Context:
    home = Path(os.environ["HOME"])
    target = Path(os.environ.get("TARGET", str(home)))
    if not home.is_absolute() or not target.is_absolute():
        raise GraphError("HOME and TARGET must be absolute paths")
    platform = subprocess.check_output(["uname", "-s"], text=True).strip().lower()
    profile = os.environ.get("DL_PROFILE", "")
    if not profile:
        mode = host_path(os.environ, "/etc/home/install-mode")
        if mode.is_file():
            profile = mode.read_text().strip()
    return Context(ROOT, home, platform, profile, dict(os.environ), target)


def command(ctx: Context, *args: str, capture: bool = False, extra: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    env = ctx.env.copy()
    env.update(extra or {})
    env["HOME"] = str(ctx.home)
    env.setdefault("TMPDIR", str(ctx.root / ".work/tmp"))
    return subprocess.run(args, cwd=ctx.root, env=env, text=True, capture_output=capture, check=False)


def required(result: subprocess.CompletedProcess[str], what: str) -> None:
    if result.returncode:
        raise RuntimeError(f"{what} failed with status {result.returncode}")


def tool_list(ctx: Context) -> list[str]:
    arch = subprocess.check_output(["uname", "-m"], text=True).strip()
    if arch == "arm64":
        arch = "aarch64"
    return default_tools(ctx.platform, arch, ctx.profile,
                         ctx.root / "host/alpine/tools-server.txt",
                         rustup=os.access(ctx.home / ".cargo/bin/rustup", os.X_OK),
                         harness_switches=read_switches(ctx.root))


def migration_line(ctx: Context) -> TaskLine | None:
    """The ownership record the next mutating run would fold or adopt, or why it would refuse; plan and doctor never migrate."""
    try:
        detail = migration(ctx.env, ctx.home)
    except (OSError, ValueError, RuntimeError) as exc:
        return TaskLine("ownership", "conflict", str(exc))
    return None if detail is None else TaskLine("ownership", "apply", detail)


def _link_plan(ctx: Context):
    return plan_links(discover(ctx.root, ctx.link_target, ctx.platform), ctx.link_state)


def link_status(ctx: Context) -> Probe:
    try:
        planned = _link_plan(ctx)
    except (LinkError, OSError, ValueError) as exc:
        return Probe(False, str(exc), True)
    return Probe(planned.converged, "; ".join(planned.lines()) or "links match",
                 bool(planned.conflicts))


def apply_links(ctx: Context) -> None:
    # The retired pinact launcher is the only pre-link migration; do not run
    # unrelated host setup from the filesystem link task.
    with ownership_lock(ctx.link_state), claims_lock():
        required(command(ctx, "sh", str(ctx.root / "dotfiles/migrate-pinact.sh"),
                         str(ctx.link_target), str(ctx.link_state)), "pinact migration")
        plan = _link_plan(ctx)
        if plan.conflicts:
            raise LinkApplyError("link conflicts: " + "; ".join(plan.conflicts))
        for line in apply_link_plan(plan, ctx.link_state):
            print(line)


def installed(ctx: Context, tool: str) -> Probe:
    leaf = Installer(ctx.home, env=ctx.env)
    observed = leaf.observe_usr_hook() if tool == "usr-hook" else leaf.observe_locked(tool)
    if observed is not None:
        return Probe(observed.state == "current", observed.detail)
    names = TOOL_EXECUTABLES.get(tool, (tool,))
    missing = [name for name in names if not os.access(ctx.home / ".local/bin" / name, os.X_OK)]
    if tool == "agent-desktop" and ctx.platform == "darwin" and not missing:
        problem = agent_desktop_bundle_problem(ctx.home / ".local/bin/agent-desktop")
        if problem:
            return Probe(False, problem)
    if tool == "ctrs" and not missing:
        absent = ctrs_absent_parts(ctx)
        if absent:
            return Probe(False, "missing " + ", ".join(absent))
    return Probe(not missing, "installed" if not missing else "missing " + ", ".join(missing))


def desktop_warnings(ctx: Context) -> list[TaskLine]:
    binary = ctx.home / ".local/bin/agent-desktop"
    if ctx.platform != "darwin" or not os.access(binary, os.X_OK):
        return []
    try:
        probe = subprocess.run([str(binary), "permissions"], env={**ctx.env, "HOME": str(ctx.home)},
                               text=True, capture_output=True, timeout=10, check=False)
        grants = json.loads(probe.stdout)["data"]
        missing = [name.replace("_", " ") for name in ("accessibility", "screen_recording")
                   if grants[name]["state"] != "granted"]
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError):
        return [TaskLine("desktop:permissions", "warn", "cannot read permissions; run agent-desktop permissions")]
    if not missing:
        return []
    return [TaskLine("desktop:permissions", "warn",
                     f"{', '.join(missing)} not granted — run agent-desktop permissions --guide")]


def ctrs_absent_parts(ctx: Context) -> list[str]:
    absent = [name for name in ("ctrs-init",) if ctx.platform == "linux"
              and not os.access(ctx.home / ".local/bin" / name, os.X_OK)]
    if ctx.platform == "darwin" and "CTRS_GUEST_DIR" not in ctx.env:
        guest = Path(ctx.env.get("XDG_DATA_HOME") or ctx.home / ".local/share") / "ctrs/guest"
        absent += [name for name in CTRS_GUEST_FILES if not (guest / name).is_file()]
    return absent


def apply_tool(ctx: Context, tool: str) -> None:
    (ctx.root / ".work/tmp").mkdir(parents=True, exist_ok=True)
    with ownership_lock(ctx.state):
        before = records(ctx.state)
    leaf = Installer(ctx.home, env=ctx.env)
    try:
        leaf.install(tool)
    except SkipInstall as exc:
        raise RuntimeError(f"install {tool} skipped: {exc.reason}") from exc
    if leaf.changed:
        with ownership_lock(ctx.state), claims_lock():
            merge_claims(ctx.state, set(leaf.claims), set(leaf.removed))
            capture_new(ctx.state, before, set(leaf.claims))



def pi_extensions_status(ctx: Context) -> Probe:
    try:
        missing = missing_pi_extensions(ctx.root / "dotfiles/base/.pi/agent/settings.json", ctx.home)
    except (OSError, ValueError, TypeError) as exc:
        return Probe(False, "Invalid Pi package profile: " + str(exc), True)
    detail = "; ".join(f"{name}@{version} (installed: {actual or 'missing'})"
                       for _, name, version, actual in missing)
    return Probe(not missing, detail or "Pi extensions are bundled locally (no npm)")


def pi_extensions_apply(ctx: Context) -> None:
    # No package download, registry probe or Pi updater is permitted by sync.
    missing_pi_extensions(ctx.root / "dotfiles/base/.pi/agent/settings.json", ctx.home)


def bridge_status(ctx: Context) -> Probe:
    switches = read_switches(ctx.root)
    mode = () if switches["pi"] else ("--core",)
    r = command(ctx, sys.executable, "-I", str(BRIDGE), "check", *mode, capture=True)
    desired = "bridge registered" if bridge_enabled(switches) else "bridge absent (disabled)"
    return Probe(r.returncode == 0, desired if r.returncode == 0 else (r.stderr.strip() or "bridge configuration stale"))


def bridge_apply(ctx: Context) -> None:
    mode = () if read_switches(ctx.root)["pi"] else ("--core",)
    required(command(ctx, sys.executable, "-I", str(BRIDGE), "install", *mode), "Claude MCP registration")


def pi_bridge_status(ctx: Context) -> Probe:
    r = command(ctx, sys.executable, "-I", str(PI_BRIDGE), "check", capture=True)
    desired = "bridge registered" if bridge_enabled(read_switches(ctx.root)) else "bridge absent (disabled)"
    return Probe(r.returncode == 0, desired if r.returncode == 0 else (r.stderr.strip() or "bridge configuration stale"))


def pi_bridge_apply(ctx: Context) -> None:
    required(command(ctx, sys.executable, "-I", str(PI_BRIDGE), "install"), "Pi MCP registration")


def opencode_bridge_status(ctx: Context) -> Probe:
    r = command(ctx, sys.executable, "-I", str(OPENCODE_BRIDGE), "verify-absent", capture=True)
    return Probe(r.returncode == 0, "bridge absent" if r.returncode == 0 else (r.stderr.strip() or "bridge registered"))


def opencode_bridge_apply(ctx: Context) -> None:
    required(command(ctx, sys.executable, "-I", str(OPENCODE_BRIDGE), "remove"), "OpenCode MCP removal")


def pi_auth_status(ctx: Context) -> Probe:
    return pi_auth.status(ctx.home, ctx.env)


def pi_auth_apply(ctx: Context) -> None:
    pi_auth.apply(ctx.home, ctx.env)


def mail_status(ctx: Context) -> Probe:
    r = command(ctx, sys.executable, "-I", str(MAIL), "check", capture=True)
    return Probe(r.returncode == 0, "agent-mail registered" if r.returncode == 0 else (r.stderr.strip() or "agent-mail missing"))


def mail_apply(ctx: Context) -> None:
    required(command(ctx, sys.executable, "-I", str(MAIL), "install"), "agent-mail MCP registration")


def mac_packages_status(ctx: Context) -> Probe:
    brew = next((str(path) for path in (host_path(ctx.env, "/opt/homebrew/bin/brew"), host_path(ctx.env, "/usr/local/bin/brew")) if path.is_file()), None) or shutil.which("brew")
    if brew is None:
        return Probe(False, "Homebrew absent")
    r = command(ctx, brew, "bundle", "check", "--file=" + str(ctx.root / "host/macos/Brewfile"), capture=True)
    return Probe(r.returncode == 0, "Brewfile packages installed" if r.returncode == 0 else "Brewfile packages missing")


def mac_packages_apply(ctx: Context) -> None:
    required(command(ctx, "sh", str(ctx.root / "host/macos/setup-macos"), "brew", "packages"), "Homebrew setup")


def _unbound_validator(env: Mapping[str, str]) -> Path | None:
    found = shutil.which("unbound-checkconf")
    if found:
        return Path(found)
    for directory in ("/usr/sbin", "/sbin", "/usr/local/sbin"):
        candidate = host_path(env, f"{directory}/unbound-checkconf")
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return candidate
    return None


def alpine_status(ctx: Context) -> Probe:
    file = host_path(ctx.env, "/etc/unbound/unbound.conf")
    validator = _unbound_validator(ctx.env)
    if not file.is_file() or validator is None:
        return Probe(False, "Alpine Unbound not configured")
    r = command(ctx, str(validator), str(file), capture=True)
    return Probe(r.returncode == 0, "Unbound config valid" if r.returncode == 0 else "Unbound config invalid")


def alpine_apply(ctx: Context) -> None:
    required(command(ctx, "sh", str(ctx.root / "host/setup-linux")), "Alpine host setup")


def kache_install_path(ctx: Context) -> Path:
    cargo_home = Path(ctx.env.get("CARGO_HOME", str(ctx.home / ".cargo")))
    if not cargo_home.is_absolute():
        raise ValueError("CARGO_HOME must be an absolute path")
    binary = cargo_home / "bin/kache"
    if not binary.is_relative_to(ctx.home):
        raise ValueError("managed kache must be installed beneath HOME")
    return binary


def kache_record_problem(binary: Path) -> str | None:
    """Return why setup-kache's release record does not vouch for the installed binaries."""
    record = binary.parent / ".kache-release"
    try:
        lines = record.read_text(encoding="utf-8").splitlines()
    except (OSError, UnicodeError):
        return "kache release record missing"
    if not lines or not re.fullmatch(r"release-[0-9a-f]{40}", lines[0]):
        return "kache release record has no release tag"
    digests = {
        name: digest
        for digest, name in (line.split("  ", 1) for line in lines[1:] if re.fullmatch(r"[0-9a-f]{64}  \S+", line))
    }
    for name in ("kache", "kache-engine"):
        if name not in digests:
            return f"kache release record lists no digest for {name}"
        try:
            actual = hashlib.sha256((binary.parent / name).read_bytes()).hexdigest()
        except OSError:
            return f"{name} is missing"
        if actual != digests[name]:
            return f"{name} does not match the kache release record"
    return None


def kache_status(ctx: Context) -> Probe:
    binary = Path(ctx.env.get("KACHE", str(kache_install_path(ctx))))
    if not binary.is_file():
        return Probe(False, "kache missing")
    if read_manifest(ctx.state).get(str(binary)) != {"kind": "K", "fingerprint": fingerprint(binary, "K")}:
        return Probe(os.access(binary, os.X_OK), "kache installed outside sync; left unmanaged")
    problem = kache_record_problem(binary)
    return Probe(problem is None, problem or "kache installed")


def kache_apply(ctx: Context) -> None:
    if ctx.platform == "linux" and not (shutil.which("rustup") or os.access(ctx.home / ".cargo/bin/rustup", os.X_OK)):
        raise RuntimeError("rustup is required for kache, and ~/.cargo/config.toml runs cargo through kache; "
                           "install rustup, then rerun sync")
    binary = kache_install_path(ctx)
    if "KACHE" in ctx.env and Path(ctx.env["KACHE"]) != binary:
        raise RuntimeError("KACHE override differs from the managed kache install path")
    with ownership_lock(ctx.state), claims_lock():
        before = records(ctx.state)
        existed = binary.exists() or binary.is_symlink()
        if existed:
            proof = read_manifest(ctx.state).get(str(binary))
            identity = fingerprint(binary, "K")
            if ("K", binary) not in before or identity is None or proof != {"kind": "K", "fingerprint": identity}:
                raise RuntimeError(f"refusing to adopt pre-existing or modified kache: {binary}")
    result = command(ctx, "sh", str(ctx.root / "dotfiles/base/.local/bin/setup-kache"))
    required(result, "kache setup")
    if not binary.is_file() or binary.is_symlink() or not os.access(binary, os.X_OK):
        raise RuntimeError(f"kache setup did not install a regular executable: {binary}")
    with ownership_lock(ctx.state), claims_lock():
        ctx.state.parent.mkdir(parents=True, exist_ok=True)
        if ("K", binary) not in before:
            with ctx.state.open("a") as stream:
                stream.write(f"K\t{binary}\n")
                stream.flush()
                os.fsync(stream.fileno())
        capture_new(ctx.state, before, {("K", binary)})


def is_alpine(env: Mapping[str, str]) -> bool:
    file = host_path(env, "/etc/os-release")
    return file.is_file() and any(line.strip() == "ID=alpine" for line in file.read_text().splitlines())


def graph(ctx: Context, names: list[str], *, setup: bool, tools_only: bool = False) -> Graph:
    nodes: list[Task] = [Task("links", (), lambda: link_status(ctx),
                              lambda: apply_links(ctx), lambda: link_status(ctx),
                              frozenset({"home-links"}))]
    has_alpine = ctx.platform == "linux" and is_alpine(ctx.env)
    if has_alpine:
        nodes.append(Task("host:alpine", (), lambda: alpine_status(ctx),
                          lambda: alpine_apply(ctx), lambda: alpine_status(ctx),
                          frozenset({"host:packages"}), reconcile=True))
    if ctx.platform == "darwin":
        nodes.append(Task("host:mac-packages", (), lambda: mac_packages_status(ctx),
                          lambda: mac_packages_apply(ctx), lambda: mac_packages_status(ctx),
                          frozenset({"host:packages"})))

    all_tools = set(names) | {"uv", "nodejs", "claude", "opencode", "cmd", "pi"}
    pending = list(all_tools)
    while pending:
        tool = pending.pop()
        prerequisites = set()
        if tool in NODE_RUNTIME_TOOLS:
            prerequisites.add("nodejs")
        if tool == "dsh":
            prerequisites.add("pnpm")
        if tool == "player":
            prerequisites.add("ffmpeg")
        for dependency in prerequisites - all_tools:
            all_tools.add(dependency)
            pending.append(dependency)

    for tool in sorted(all_tools):
        dependencies = ["links"] if setup else []
        if has_alpine and setup:
            dependencies.append("host:alpine")
        if tool in NODE_RUNTIME_TOOLS:
            dependencies.append("tool:nodejs")
        if tool == "dsh":
            dependencies.append("tool:pnpm")
        if tool == "player":
            dependencies.append("tool:ffmpeg")
        nodes.append(Task("tool:" + tool, tuple(dependencies),
                          lambda t=tool: installed(ctx, t),
                          lambda t=tool: apply_tool(ctx, t),
                          lambda t=tool: installed(ctx, t),
                          frozenset({f"tool:{tool}"}), reconcile=True))
    nodes.append(Task("pi-extensions", ("links", "tool:pi"),
                      lambda: pi_extensions_status(ctx), lambda: pi_extensions_apply(ctx),
                      lambda: pi_extensions_status(ctx), frozenset({"pi-config"}), reconcile=True))
    switches = read_switches(ctx.root)
    pi_bridge_deps = ("pi-extensions", "tool:nodejs", "tool:pi") if bridge_enabled(switches) else ("links",)
    claude_bridge_deps = pi_bridge_deps if switches["pi"] else ("links", "tool:nodejs")
    if not bridge_enabled(switches):
        claude_bridge_deps = ("links",)
    nodes.append(Task("claude-mcp", claude_bridge_deps,
                      lambda: bridge_status(ctx), lambda: bridge_apply(ctx),
                      lambda: bridge_status(ctx), frozenset({"claude-config", "pi-sdk-install"})))
    nodes.append(Task("pi-mcp", pi_bridge_deps,
                      lambda: pi_bridge_status(ctx), lambda: pi_bridge_apply(ctx),
                      lambda: pi_bridge_status(ctx), frozenset({"pi-config", "pi-sdk-install"})))
    nodes.append(Task("pi-auth", ("tool:pi",) if tools_only else ("links", "tool:pi"),
                      lambda: pi_auth_status(ctx), lambda: pi_auth_apply(ctx),
                      lambda: pi_auth_status(ctx), frozenset({"pi-config"})))
    nodes.append(Task("opencode-mcp", ("links",),
                      lambda: opencode_bridge_status(ctx), lambda: opencode_bridge_apply(ctx),
                      lambda: opencode_bridge_status(ctx), frozenset({"opencode-config"})))
    nodes.append(Task("mail-mcp", ("links",),
                      lambda: mail_status(ctx), lambda: mail_apply(ctx),
                      lambda: mail_status(ctx), frozenset({"claude-config", "opencode-config", "pi-config"})))
    deps = ("links",)
    if ctx.platform == "darwin":
        deps = ("links", "host:mac-packages")
    nodes.append(Task("kache", deps, lambda: kache_status(ctx),
                      lambda: kache_apply(ctx), lambda: kache_status(ctx),
                      frozenset({"toolchain"})))
    return Graph(nodes)


def tools_goals(ctx: Context, chosen: list[str]) -> list[str]:
    goals = ["tool:" + name for name in chosen]
    switches = read_switches(ctx.root)
    if ("pi" in chosen and switches["pi"] and switches["opencode-go"]
            and not ctx.env.get("PI_CODING_AGENT_DIR")):
        goals.append("pi-auth")
    return goals


def default_goals(ctx: Context) -> list[str]:
    goals = ["links"] + ["tool:" + name for name in tool_list(ctx)]
    if ctx.platform == "darwin":
        goals.append("host:mac-packages")
    if ctx.profile != "server":
        goals.extend(bridge_goals(ctx))
    elif not bridge_enabled(read_switches(ctx.root)):
        # A server can retain MCP entries from an earlier desktop profile.
        # Removing the disabled bridge never installs harness dependencies.
        goals.extend(("claude-mcp", "pi-mcp", "opencode-mcp"))
    if ctx.platform == "darwin" or os.access(ctx.home / ".cargo/bin/rustup", os.X_OK):
        goals.append("kache")
    return goals


def bridge_goals(ctx: Context) -> list[str]:
    switches = read_switches(ctx.root)
    active = bridge_enabled(switches)
    # Cleanup remains selected even when a parent harness is also disabled.
    goals: list[str] = [] if active else ["claude-mcp", "pi-mcp", "opencode-mcp"]
    has_bridge_lane = switches["codex"] or switches["command-code"] or (
        switches["pi"] and (switches["opencode-go"] or switches["devin"]))
    if active and switches["claude"] and has_bridge_lane:
        goals.append("claude-mcp")
    if switches["pi"]:
        if active:
            goals.append("pi-mcp")
        if switches["opencode-go"]:
            goals.append("pi-auth")
    if active and switches["opencode"]:
        goals.append("opencode-mcp")
    if any(switches[name] for name in ("claude", "codex", "opencode", "pi")):
        goals.append("mail-mcp")
    return goals


FLEET_OPS = ("apply", "plan", "doctor")


def output_flags(argv: list[str]) -> tuple[list[str], bool, bool]:
    as_json = "--json" in argv
    show_all = "--show-all" in argv
    return [arg for arg in argv if arg not in ("--json", "--show-all")], as_json, show_all


def all_machines(argv: list[str], command_name: str) -> list[str] | None:
    if "--all" not in argv:
        return None
    rest = [arg for arg in argv if arg != "--all"]
    if command_name not in FLEET_OPS:
        raise GraphError(f"{command_name} --all: --all selects all machines; use 'sh sync hosts apply' to sync every machine")
    if "--json" in rest:
        raise GraphError("--all --json: a fleet run has no JSON output; use 'sh sync plan --json' for this machine")
    show_all = "--show-all" in rest
    rest = [arg for arg in rest if arg != "--show-all"]
    if rest:
        raise GraphError(f"{command_name} --all: unexpected argument '{rest[0]}'; use 'sh sync hosts {command_name} HOST' to select machines")
    return [command_name] + (["--show-all"] if show_all else [])


def main(argv: list[str]) -> int:
    command_name = argv.pop(0) if argv else "apply"
    if command_name == "hosts":
        from fleet import main as fleet_main
        return fleet_main(argv)
    if command_name == "--all":
        raise GraphError("--all needs a command; use 'sh sync apply --all' to sync every machine")
    fleet_argv = all_machines(argv, command_name)
    if fleet_argv is not None:
        from fleet import main as fleet_main
        return fleet_main(fleet_argv)
    if command_name == "launchers":
        for tool in argv:
            names = Installer(Path.home(), env=dict(os.environ)).usr_hook_launchers() if tool == "usr-hook" \
                else TOOL_EXECUTABLES.get(tool, (tool,))
            print(tool, *names)
        return 0
    ctx = context()
    if ctx.link_target.resolve() != ctx.home.resolve() and command_name in {"apply", "tools", "bridge", "uninstall"}:
        raise GraphError(f"{command_name} cannot mutate host tools with TARGET different from HOME; use sync links")
    if command_name in {"apply", "tools", "bridge", "links", "uninstall"} and ctx.link_state == ctx.state:
        settle(ctx.env, ctx.home)

    auth_future: Future[list[TaskLine]] | None = None
    auth_pool: ThreadPoolExecutor | None = None

    def resolve_auth() -> list[TaskLine]:
        nonlocal auth_future, auth_pool
        if auth_future is None:
            return []
        try:
            lines = auth_future.result()
        except Exception as exc:
            lines = [TaskLine("auth:error", "login", f"could not check — {type(exc).__name__}: {exc}")]
        auth_future = None
        if auth_pool is not None:
            auth_pool.shutdown(wait=False)
            auth_pool = None
        return lines

    if command_name in {"apply", "plan", "doctor"}:
        def probes() -> list[TaskLine]:
            from auth import login_lines
            return login_lines(ctx.home, ctx.env, switches=read_switches(ctx.root))

        pool = ThreadPoolExecutor(max_workers=1)
        auth_pool = pool
        auth_future = pool.submit(probes)
    if command_name == "list":
        if argv:
            raise GraphError("sync list does not take arguments")
        print("\n".join(tool_list(ctx)))
        return 0
    if command_name == "uninstall":
        from uninstall import uninstall
        uninstall(ctx)
        return 0
    if command_name == "check":
        import checks
        return checks.main(argv, ctx.root)
    if command_name == "check-parallel":
        required(command(ctx, "sh", "-c", "uvx --python 3.15 --with joshuarli-pytest-parallel==0.4.0 pytest tools dotfiles host/macos"), "parallel checks")
        return 0
    if command_name == "layers":
        all_layers = [ctx.root / "dotfiles/base", ctx.root / "dotfiles" / ctx.platform]
        observed: set[str] = set()
        for layer in all_layers:
            if layer.is_dir():
                r = command(ctx, "git", "ls-files", "--", str(layer.relative_to(ctx.root)), capture=True)
                required(r, "layer listing")
                for line in r.stdout.splitlines():
                    relative = str(Path(line).relative_to(layer.relative_to(ctx.root)))
                    if relative in observed:
                        raise GraphError(f"duplicate link owner: {relative}")
                    observed.add(relative)
        return 0
    if command_name not in {"apply", "plan", "doctor", "links", "tools", "bridge"}:
        raise GraphError("usage: sync [plan|doctor|links|tools NAME...|list|bridge|uninstall|hosts|check|check-parallel|layers] [--all|--show-all] [--json]")
    argv, as_json, show_all = output_flags(argv)
    host = os.uname().nodename.split(".")[0]
    emit = (lambda lines: render_json(command_name, host, lines)) if as_json else (lambda lines: render(command_name, host, lines, show_all))
    defaults = tool_list(ctx) if command_name in ("apply", "plan", "doctor") or (command_name == "tools" and not argv) else []
    chosen = argv if command_name == "tools" and argv else defaults
    zig_state = Path(ctx.env.get("XDG_STATE_HOME") or ctx.home / ".local/state") / "dl/zig"
    inspect_zig = command_name in {"plan", "doctor"} and (zig_state.exists() or zig_state.is_symlink())
    if inspect_zig:
        chosen = [*chosen, "zig"]
    if command_name == "tools" and argv:
        switches = read_switches(ctx.root)
        disabled = [name for name in chosen if not install_enabled(name, switches)]
        if disabled:
            raise GraphError(f"disabled in harnesses.json: {', '.join(disabled)}")
    full = graph(ctx, chosen, setup=command_name in {"apply", "plan", "doctor"},
                 tools_only=command_name == "tools")
    if command_name == "links":
        selected = full.select(["links"])
    elif command_name == "bridge":
        selected = full.select(bridge_goals(ctx))
    elif command_name == "tools":
        selected = full.select(tools_goals(ctx, chosen))
    elif command_name in {"apply", "plan", "doctor"}:
        goals = default_goals(ctx)
        if inspect_zig:
            goals.append("tool:zig")
        selected = full.select(goals)
    else:
        raise AssertionError(command_name)
    if command_name in {"plan", "doctor"}:
        failures = 0
        lines: list[TaskLine] = []
        for task, probe in selected.inspect():
            state = "conflict" if probe.conflict else "apply" if not probe.current else "check" if task.reconcile else "current"
            lines.append(TaskLine(task.name, state, probe.detail))
            if command_name == "doctor" and (not probe.current or probe.conflict):
                failures += 1
            if command_name == "plan" and probe.conflict:
                failures += 1
        unsettled = migration_line(ctx) if ctx.link_state == ctx.state else None
        if unsettled is not None:
            lines.append(unsettled)
            failures += int(command_name == "doctor" or unsettled.state == "conflict")
        lines.extend(resolve_auth())
        if command_name == "doctor":
            lines.extend(desktop_warnings(ctx))
        emit(lines)
        if command_name == "doctor":
            interpreter = os.path.dirname(sys.executable)
            legacy = command(ctx, "sh", str(ctx.root / "dotfiles/doctor"), capture=as_json,
                             extra={"PATH": os.pathsep.join(filter(None, (interpreter, ctx.env.get("PATH", ""))))})
            if legacy.returncode != 0 and as_json:
                text = (legacy.stderr or legacy.stdout or "").strip()
                for line in (text.splitlines() if text else [f"exit {legacy.returncode}"])[-20:]:
                    print(line[:200], file=sys.stderr)
            failures += int(legacy.returncode != 0)
        return 1 if failures else 0
    jobs = int(ctx.env["SYNC_JOBS"]) if "SYNC_JOBS" in ctx.env else default_jobs()
    tolerated = {part.strip() for part in os.environ.get("SYNC_TOLERATE", "").split(",") if part.strip()}
    try:
        with ownership_lock(ctx.link_state):
            results = selected.run(jobs=jobs)
    except OSError as exc:
        results = [Result(task.name, "failed", f"{type(exc).__name__}: {exc}")
                   for task in selected.order()]
    results_by_name = {result.name: result for result in results}
    soft = set(tolerated)
    for task in selected.order():
        result = results_by_name.get(task.name)
        if result is None or result.state != "blocked" or task.name in soft:
            continue
        bad = [dep for dep in task.needs
               if results_by_name.get(dep) is not None
               and results_by_name[dep].state in ("failed", "blocked")]
        if bad and all(dep in soft for dep in bad):
            soft.add(task.name)
    emit([TaskLine(result.name, "tolerated" if result.name in soft and result.state in ("failed", "blocked") else result.state, result.detail)
          for result in results] + resolve_auth())
    hard = [result for result in results if result.state in ("failed", "blocked") and result.name not in soft]
    return 1 if hard else 0


if __name__ == "__main__":
    try:
        raise SystemExit(main(sys.argv[1:]))
    except (GraphError, OSError, RuntimeError, ValueError) as exc:
        print(f"sync: {exc}", file=sys.stderr)
        raise SystemExit(1) from exc
