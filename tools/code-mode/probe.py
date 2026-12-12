"""Code Mode qualification entry point.

    python3 -I tools/code-mode/probe.py inventory           # read-only facts as JSON
    python3 -I tools/code-mode/probe.py check --toggle      # toggle and launch-path behavior
    python3 -I tools/code-mode/probe.py check --claude      # offline startup classification
    python3 -I tools/code-mode/probe.py check --claude --native  # real interactive startup, no prompt sent
    python3 -I tools/code-mode/probe.py check --tools       # agent-mail MCP and todo CLI pilots, loopback only
    python3 -I tools/code-mode/probe.py check --pi          # Pi codemode in the installed runtime, loopback provider
    python3 -I tools/code-mode/probe.py check --all         # every offline check except --pi, which needs an installed runtime

Exit status: 0 passed, 1 failed, 2 usage, 3 blocked on an environment or owner gate (the JSON
`gate` field names it). A blocked check is never reported as passed.
"""

from __future__ import annotations

import importlib.util
import json
import os
import shutil
import signal
import subprocess
import sys
from pathlib import Path
from types import ModuleType

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def load(name: str) -> ModuleType:
    """Import a sibling module; `python3 -I` leaves the script directory off sys.path."""
    spec = importlib.util.spec_from_file_location(name, HERE / f"{name}.py")
    if spec is None or spec.loader is None:
        raise ImportError(f"cannot load {name}.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


admission = load("admission")
toggle = load("toggle")

GATED = 3
LAUNCHERS = {
    "claude": ("interactive native CLI through the harness shim", "supported surface"),
    "claude-api": ("print mode (claude -p) with an API key", "unsupported: Code Mode is interactive-only"),
    "claude-ds": ("DeepSeek through ANTHROPIC_BASE_URL", "unsupported: gateway or proxy"),
    "claude-or": ("OpenRouter through ANTHROPIC_BASE_URL", "unsupported: gateway or proxy"),
}


def claude_binary() -> Path:
    return Path.home() / ".local/bin/claude"


def inventory() -> dict[str, object]:
    settings = json.loads((ROOT / toggle.SETTINGS).read_text())
    binary = claude_binary()
    version: str | None = None
    if os.access(binary, os.X_OK):
        result = subprocess.run([str(binary), "--version"], capture_output=True, text=True, timeout=30)
        if result.returncode != 0:
            raise RuntimeError(f"{binary} --version exited {result.returncode}: {result.stderr.strip()}")
        version = result.stdout.strip()
    env = settings.get("env", {})
    return {
        "claude_version": version,
        "native_binary": str(binary.resolve()) if binary.exists() else None,
        "toggle": "on" if toggle.enabled((ROOT / toggle.SETTINGS).read_text()) else "off",
        "model": settings.get("model"),
        "permission_mode": settings.get("permissions", {}).get("defaultMode"),
        "telemetry_disabled": env.get("DISABLE_TELEMETRY") == "1",
        "api_key_helper": "apiKeyHelper" in settings,
        "launchers": {name: {"route": route, "code_mode": verdict} for name, (route, verdict) in LAUNCHERS.items()},
    }


def unittest_file(path: Path) -> tuple[bool, str]:
    env = {**os.environ, "TMPDIR": os.environ.get("TMPDIR") or str(ROOT / ".work/tmp")}
    Path(env["TMPDIR"]).mkdir(parents=True, exist_ok=True)
    result = subprocess.run([sys.executable, "-I", str(path)], capture_output=True, text=True, env=env, timeout=600)
    return result.returncode == 0, result.stderr.strip().splitlines()[-1] if result.stderr.strip() else ""


def check_tools() -> tuple[bool, str]:
    env = {**os.environ, "TMPDIR": os.environ.get("TMPDIR") or str(ROOT / ".work/tmp")}
    mail = subprocess.run([sys.executable, "-m", "unittest", "discover", "-s", str(ROOT / "tools/mail")],
                          capture_output=True, text=True, env=env, timeout=600)
    registration = subprocess.run(
        ["sh", "bootstrap/buildlib-run", "--", "-P", "-s", "tools/sync/test_xsh_bridges.py"],
        cwd=ROOT, capture_output=True, text=True, env=env, timeout=600,
    )
    registration_detail = (registration.stderr or registration.stdout).strip().splitlines()
    registration_ok = registration.returncode == 0 and bool(registration_detail) and registration_detail[-1] == "OK"
    todo_ok, todo_detail = unittest_file(HERE / "test_tools.py")
    ok = mail.returncode == 0 and registration_ok and todo_ok
    return ok, (f"agent-mail MCP {mail.stderr.strip().splitlines()[-1]}; registration "
                f"{registration_detail[-1] if registration_detail else 'no result'}; todo journey {todo_detail}")


def run_bounded(command: list[str], env: dict[str, str], seconds: float) -> subprocess.CompletedProcess[str] | None:
    """Run a test in its own process group. On timeout, SIGTERM lets its handler stop its children and remove its scratch."""
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env, start_new_session=True) as child:
        try:
            stdout, stderr = child.communicate(timeout=seconds)
        except subprocess.TimeoutExpired:
            for signum, grace in ((signal.SIGTERM, 15), (signal.SIGKILL, None)):
                try:
                    os.killpg(child.pid, signum)
                except ProcessLookupError:
                    break
                try:
                    child.communicate(timeout=grace)
                    break
                except subprocess.TimeoutExpired:
                    continue
            child.wait()
            return None
        except BaseException:
            try:
                os.killpg(child.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            raise
        return subprocess.CompletedProcess(command, child.returncode, stdout, stderr)


PI_CHECKS = (("codemode", "test_pi_codemode.mjs"), ("mail", "test_pi_mail.mjs"), ("subagents", "test_pi_subagents.mjs"),
             ("bench", "test_bench_pi.mjs"))


def check_pi() -> tuple[int, dict[str, object]]:
    runtime = Path(os.environ.get("USR_PI_RUNTIME_DIR") or Path.home() / ".local/share/pi-runtime/current")
    node = shutil.which("node")
    if not (runtime / "node_modules/@earendil-works/pi-codemode").is_dir():
        return GATED, {"gate": f"no Pi runtime with pi-codemode at {runtime}; run sh sync tools pi or set USR_PI_RUNTIME_DIR"}
    if node is None:
        return GATED, {"gate": "node is not on PATH"}
    env = {**os.environ, "TMPDIR": os.environ.get("TMPDIR") or str(ROOT / ".work/tmp")}
    Path(env["TMPDIR"]).mkdir(parents=True, exist_ok=True)
    reports: dict[str, object] = {}
    for name, script in PI_CHECKS:
        result = run_bounded([node, str(HERE / script), str(runtime)], env, 300)
        if result is None:
            return 1, {"runtime": str(runtime), "check": name, "detail": f"{script} exceeded 300 s"}
        lines = result.stdout.strip().splitlines()
        if result.returncode != 0 or not lines:
            return 1, {"runtime": str(runtime), "check": name, "detail": (result.stdout + result.stderr).strip()[-4000:]}
        try:
            reports[name] = json.loads(lines[-1])
        except json.JSONDecodeError:
            return 1, {"runtime": str(runtime), "check": name, "detail": f"unparseable report: {lines[-1][:400]}"}
    return 0, {"runtime": str(runtime), **reports}


def check_native() -> tuple[int, dict[str, object]]:
    env = {key: value for key, value in os.environ.items() if not (key.startswith("CLAUDE_CODE_") or key == "CLAUDECODE")}
    env.update({toggle.VARIABLE: "1", "TERM": "xterm-256color"})
    shim = Path.home() / ".local/lib/harness-shims/claude"
    if not os.access(shim, os.X_OK):
        return GATED, {"gate": f"{shim} is not installed"}
    result, _screen = admission.probe([str(shim)], ROOT, env)
    report: dict[str, object] = {"state": result.state, "detail": result.detail, "seconds": result.seconds}
    if result.state == "on":
        return 0, report
    if result.state == "needs-confirmation":
        report["gate"] = ("owner: start `CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1 claude` once in a terminal and choose "
                          "'Yes, turn on Code Mode', then rerun this check")
        return GATED, report
    if result.state in ("restart", "declined"):
        report["gate"] = "owner: start Claude again with Code Mode requested"
        return GATED, report
    return 1, report


def main(argv: list[str]) -> int:
    if argv == ["inventory"]:
        print(json.dumps(inventory(), indent=2, sort_keys=True))
        return 0
    if not argv or argv[0] != "check":
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 2
    flags = set(argv[1:])
    known = {"--toggle", "--claude", "--native", "--tools", "--pi", "--all"}
    if (not flags or flags - known or ("--native" in flags and flags != {"--claude", "--native"})
            or ("--pi" in flags and flags != {"--pi"})):
        print("usage: probe.py check --toggle | --claude [--native] | --tools | --pi | --all", file=sys.stderr)
        return 2
    if "--pi" in flags:
        status, report = check_pi()
        print(json.dumps(report, sort_keys=True))
        return status
    if "--native" in flags:
        status, report = check_native()
        print(json.dumps(report, sort_keys=True))
        return status
    selected = {"--toggle", "--claude", "--tools"} if "--all" in flags else flags
    results: dict[str, dict[str, object]] = {}
    if "--toggle" in selected:
        ok, detail = unittest_file(HERE / "test_toggle.py")
        results["toggle"] = {"ok": ok, "detail": detail}
    if "--claude" in selected:
        ok, detail = unittest_file(HERE / "test_admission.py")
        results["claude"] = {"ok": ok, "detail": detail, "native": "run check --claude --native"}
    if "--tools" in selected:
        ok, detail = check_tools()
        results["tools"] = {"ok": ok, "detail": detail}
    print(json.dumps(results, indent=2, sort_keys=True))
    return 0 if all(result["ok"] for result in results.values()) else 1


if __name__ == "__main__":
    if shutil.which("git") is None:
        print("probe.py: git is required", file=sys.stderr)
        raise SystemExit(1)
    raise SystemExit(main(sys.argv[1:]))
