"""Repository check registry: the suite, the changed-file planner and the docs table share it."""
from __future__ import annotations

import fnmatch
import hashlib
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
import zipfile
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Iterable, Literal, Optional, Sequence

sys.path.insert(0, str(Path(__file__).resolve().parent))
import xsh_prepared  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
DOC = "docs/development.md"
BEGIN = "<!-- checks:begin -->"
END = "<!-- checks:end -->"
TAIL = 4000
LINT_PINS = dict(line.split() for line in (ROOT / "bootstrap/python-lint.pin").read_text().splitlines())
RUFF = f"ruff@{LINT_PINS['ruff']}"
TY = f"ty@{LINT_PINS['ty']}"

Platform = Literal["any", "darwin", "linux"]


@dataclass(frozen=True)
class Area:
    label: str
    note: str = ""


@dataclass(frozen=True)
class Check:
    id: str
    areas: tuple[Area, ...]
    argv: tuple[str, ...]
    covers: tuple[str, ...]
    cwd: str = "."
    tmpdir: bool = False
    needs: tuple[str, ...] = ()
    platform: Platform = "any"
    per_file: bool = False
    sh_shebang: bool = False
    lint: bool = False
    xsh: bool = False
    slow: bool = False
    note: str = ""


def py(*args: str) -> tuple[str, ...]:
    return ("python3", "-I", *args)


def bl(*args: str) -> tuple[str, ...]:
    return ("sh", "bootstrap/buildlib-run", "--", "-P", "-s", *args)


def xs(path: str, *tests: str) -> tuple[str, ...]:
    return ("sh", "tools/sync/run-xsh.sh", Path(path).stem, *tests)


SBX = Area("`dotfiles/base/.local/bin/sbx` or its policy spec")
DECIDE = Area("`tools/decide`")
DOCTOR = Area("`sync doctor` and default tool inventory")
GUARD = Area("Pi Git tool-call guard")
PI_RELEASE = Area("Pi release pin, installer, launcher, or SDK closure")
CPUGUARD = Area("`cpu-guard`")
CPUSLOT = Area("`cpu-slot`")
ALPINE = Area("Alpine provisioner (`host/alpine`)", "run `sh host/alpine/tests/vm.sh` for behavior changes")
PI_BRIDGE_INSTALL = Area("Pi bridge installation or MCP registration")
MAIL_CLIENT = Area("Agent mail hub, clients, and hooks")
BRIDGE = Area("`tools/pi-subagent-bridge`", "run `./dev-install.sh` once first")
PI_PROFILE = Area("Pi profile and extensions")
DAG = Area("`sync` DAG/bootstrap")
CHECK_PLANNING = Area("`sync check` planner and check registry")
INSTALLER = Area("Private tool installer")
OWNED_HELP = Area("owned shell tool help")
CTRS = Area("`docker` (ctrs) launcher, ctrs install, or shell PATH")
KACHE = Area("`kache` setup")
WORKFLOW_LOCK = Area("GitHub Actions workflows and lockfile")
WORKFLOW_LINT = Area("`workflow-lint` and GitHub Actions workflow and action metadata")
YTDLP = Area("`yt-dlp` shim")
PK = Area("`pk` process picker")
SPKILL = Area("`spkill` safe pkill")
DSH = Area("DeepSeek launcher")
CLAUDE_API = Area("Claude API launcher")
CLAUDE_GATEWAYS = Area("Claude gateway launchers (`claude-or`, `claude-ds`)")
CODEX_API = Area("Codex API launcher")
PI_CODEX_API = Area("Pi direct OpenAI API launcher")
CLI_STATUS = Area("CLI failure propagation")
HARNESS_SHIMS = Area("Lean harness launchers and shell PATH")
GHOSTTY = Area("`ghostty-fda-check`")
CLEANUP_SESSIONS = Area("`cleanup-sessions`")
MODEL_ATTEST = Area("`model-attest`")
SESSION_SUPERVISOR = Area("`session-supervisor`")
DRIVE_ARTIFACTS = Area("`drive-artifacts` Drive-staged artifact registry")
SWEEP = Area("`sweep`")
SKILLS = Area("a skill or agent definition", "`node tools/skills/skills.ts generate` refreshes invocation adapters; use the focused check for other agent configuration")
POLICY = Area("model routes, native Pi policy, or generated policy blocks", "use `make generate` to refresh projections")
ORCHESTRATE = Area("`orchestrate` skill")
INSTRUCTIONS = Area("instruction profiles and their harness adapters")
HOOKS = Area("git hooks and worktree helpers")
PUSH_GUARD = Area("the repository pre-push hook (`.githooks`)")
PY_ALLOWLIST = Area("a Python file or the Python allowlist (`tools/python-allowlist`)")
XSH_FS_LINT = Area("an XSH file under `tools/sync` or the file-system lint baseline (`tools/xsh-fs-lint`)")
ZSH = Area("zsh shim")
SH_SHIM = Area("`sh` shim and shared shell environment")
MDTOOL = Area("a hook or `mdtool`")
PERF_GATE = Area("`perf-gate-ready`")
GPU_GATE = Area("`gpu-gate-ready`")
WOL = Area("`src/wol.py`")
WIFI = Area("`wifi` benchmark and SSID profiles (`wifi/`)")
SETUP_LINUX = Area("`host/setup-linux`")
MACOS_SYNC = Area("macOS sync side effects")
POWER = Area("Linux `power-policy` or its test harness")
SHELL = Area("a shell script")
PYTHON = Area("a Python script", "both read `ruff.toml` and `ty.toml`; `bootstrap/python-lint.pin` pins their versions for these checks and `./lint`")
MACOS_TOOLS = Area("macOS tools")
BENCH = Area("`make bench` workloads (`tools/bench`)", "run `make bench` for a timed run")
EXPERIMENT = Area("`tools/experiment` candidate-versus-accepted runner", "run `experiment run --hypothesis TEXT`")
CI_CAMPAIGN = Area("`ci-campaign` GitHub Actions evidence and experiment records")
SESSION = Area("`tools/session` session inspector")
TODO = Area("`todo` backlog tool (`tools/todo`)")
AGENT_RUN = Area("`agent-run` lane launcher (`tools/agent-run`)")
USAGE_TOOL = Area("`usage` quota reader (`tools/usage`)")
CLOSE_STALE_PRS = Area("`close-stale-prs`")
STANDARDS = Area("coding standards or the `standards` selector")
WORKFLOW_SCRIPTS = Area("`actions/github-script` modules (`.github/scripts`)")
USR_HOOK = Area("`usr-hook` native hooks (`tools/usr-hook`)")
HOOK_FASTPATH = Area("tool-call hooks or their replay oracle (`tools/hook-fastpath`)",
                     "run `python3 -I tools/hook-fastpath/replay.py bench --reference` for a timed run")
CODE_MODE = Area("Claude Code Mode toggle or qualification probe (`tools/code-mode`)",
                 "run `sh tools/code-mode/probe check --claude --native` for the real interactive startup; "
                 "`sh tools/code-mode/ci-pi.sh host` (or `linux/arm64`, which needs docker) installs the pinned Pi runtime and runs `check --pi` as CI does")
EXPORT_COOKIES = Area("`export-cookies`")
DEVIN_PROVIDER = Area("Devin provider preflight (`tools/pi-subagent-bridge/src/devin-provider.ts`)")
MARKDOWN = Area("Markdown", "see below for `mdtool refs`, `router`, and `check`")
XSH = Area("XSH `sync` executor (`tools/sync/*.xsh`), its runtime pins or its test environment",
           "a check is skipped when the pinned XSH runtime cannot be obtained, and `--changed` names a slow one instead of running it: "
           "run those before merging an executor change")

SKILL_PATHS = ("dotfiles/base/.agents/skills/", ".agents/skills/", "tools/skills/", "SKILLS.md")
CONTRACT_PROJECTIONS = ("dotfiles/base/.commandcode/AGENTS.md", "dotfiles/base/.copilot/copilot-instructions.md", "dotfiles/base/.config/devin/AGENTS.md",
                        "dotfiles/base/.config/muse/AGENTS.md", "dotfiles/base/.config/opencode/AGENTS.md", "dotfiles/base/.dsh/AGENTS.md",
                        "dotfiles/base/.fx/AGENTS.md", "dotfiles/base/.gemini/config/AGENTS.md", "dotfiles/base/.pi/agent/AGENTS.md")
CONTRACTS = ("dotfiles/base/.agents/instructions/", "dotfiles/base/.codex/AGENTS.override.md", "dotfiles/base/.claude/CLAUDE.md",
             *CONTRACT_PROJECTIONS)
GENERATED_POLICY = (*CONTRACT_PROJECTIONS, "dotfiles/base/.agents/instructions/lean.md", "dotfiles/base/.agents/instructions/lean.claude.md", "dotfiles/base/.agents/instructions/normal.claude.md", "dotfiles/base/.agents/instructions/AGENTS.md", "dotfiles/base/.agents/skills/orchestrate/SKILL.md",
                    "dotfiles/base/.copilot/agents/", "dotfiles/base/.commandcode/agents/", "dotfiles/base/.config/devin/agents/", "dotfiles/base/.gemini/config/agents/",
                    "dotfiles/base/.pi/agent/", "dotfiles/base/.codex/config.toml", "dotfiles/base/.config/devin/config.json", "dotfiles/base/.config/opencode/opencode.json", "tools/pi-subagent-bridge/README.md", "docs/pi.md", "docs/agent-setup.md")
HARNESS_SWITCHES = ("harnesses.json", "tools/sync/harnesses.py", "dotfiles/base/.local/bin/harness-enabled")
DEVIN_GUARD = Area("Devin native bridge guard")
USR_HOOK_RELEASE_INPUTS = tuple("tools/usr-hook/" if path == "tools/usr-hook" else path
                                for path in (ROOT / "tools/sync/usr-hook-release-inputs.txt").read_text().split())
STANDARDS_INPUTS = ("tools/standards/", "dotfiles/base/.local/bin/standards", "dotfiles/base/.agents/standards/",
                    "dotfiles/base/.agents/instructions/coding-standards.md", "tools/sync/sync_json_text.xsh", "bootstrap/xsh-runtime.lock", "bootstrap/xsh-run")
BOOTSTRAP = ("bootstrap/buildlib-run", "bootstrap/python.lock")
WORKER_REG = ("tools/sync/claude-worker.py", "tools/sync/pi-worker.py", "tools/pi/sync_bridge.py")
XSH_RUNTIME = ("bootstrap/xsh-runtime.lock", "bootstrap/xsh-library.lock", "bootstrap/xsh-run", "bootstrap/xsh-library-run",
               "tools/sync/xsh_prepared.py", "tools/sync/test_runtime_driver.xsh")
WORKFLOW_LINT_INPUTS = ("tools/workflow-lint/", "dotfiles/base/.local/bin/workflow-lint", "bootstrap/xsh-runtime.lock", "bootstrap/xsh-run")
FIXTURE = ("tools/sync/test_integration.py",)
RELEASE_FIXTURE = (*FIXTURE, "tools/sync/test_xsh_tools_release.py")
ARCHIVE_FIXTURE = (*RELEASE_FIXTURE, "tools/sync/test_xsh_tools_archive.py", "tools/sync/build.pin.json")
RECOVERY_FIXTURE = (*ARCHIVE_FIXTURE, "tools/sync/test_xsh_recovery.py")


def xsh_check(check_id: str, module: str, *tests: str, fixture: tuple[str, ...] = (), slow: bool = False, run: Callable[..., tuple[str, ...]] = bl,
              replayed: bool = False) -> Check:
    path = f"tools/sync/{module}"
    suite = ("sync", *XSH_RUNTIME, "tools/sync/*.xsh")
    if run is xs:
        suite = (*suite, "tools/sync/run-xsh.sh")
    if replayed:
        suite = (*suite, f"tools/sync/fixtures/{Path(module).stem}/", "tools/sync/fixtures/update")
    return Check(check_id, (XSH,), run(path, *tests), (*suite, *fixture, path), tmpdir=True, xsh=True, slow=slow)

XSH_TEST = ("dotfiles/xsh-test.sh", "dotfiles/xsh_test.xsh", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock")


def xt(name: str, *cases: str) -> tuple[str, ...]:
    return ("sh", "dotfiles/xsh-test.sh", name, *cases)


REGISTRY: tuple[Check, ...] = (
    Check("sync-checks", (CHECK_PLANNING,), py("tools/sync/test_checks.py"), ("tools/sync/checks.py", "tools/sync/test_checks.py", "bootstrap/python-lint.pin"), tmpdir=True),
    Check("sbx", (SBX,), xt("sbx"), ("dotfiles/base/.local/bin/sbx", "dotfiles/sbx-test.xsh", *XSH_TEST, "docs/sbx-spec.md"), tmpdir=True),
    Check("sbx-live", (SBX,), xt("sbx", "--live"), ("dotfiles/base/.local/bin/sbx", "dotfiles/sbx-test.xsh", *XSH_TEST, "docs/sbx-spec.md"), tmpdir=True, platform="darwin"),
    Check("sync-integration", (DAG,), bl("tools/sync/test_integration.py", "HermeticEnvironmentTests", "FixtureTreeTests"),
          ("tools/sync/test_integration.py", "tools/sync/xsh_prepared.py", "tools/sync/fixtures/update")),
    Check("decide", (DECIDE,), ("sh", "tools/decide/tests/test.sh"),
          ("tools/decide/", "dotfiles/base/.local/bin/decide", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock",
           "tools/sync/sync_json_text.xsh", *CONTRACTS, "dotfiles/base/.agents/skills/do/", "dotfiles/base/.agents/skills/orchestrate/"), tmpdir=True),
    Check("pi-git-guard", (GUARD,), ("node", "dotfiles/pi-git-guard-test.mjs"), ("dotfiles/pi-git-guard-test.mjs", "dotfiles/base/.pi/agent/extensions/git-guard"), needs=("node",), note="no Pi login or network"),
    Check("pi-release-install", (PI_RELEASE,), bl("tools/pi/test_release_install.py"), ("tools/pi/",), tmpdir=True),
    Check("pi-offline", (PI_RELEASE,), ("sh", "tools/pi/tests/test.sh", "offline"),
          ("tools/pi/", "tools/sync/sync_*.xsh", *XSH_TEST, *XSH_RUNTIME), tmpdir=True),
    Check("pi-runtime-profiles", (PI_RELEASE,), ("sh", "tools/pi/tests/test.sh", "runtime_profiles"),
          ("tools/pi/tests/", "tools/pi/runtime.pin.json", "tools/sync/sync_*.xsh", *XSH_TEST, *XSH_RUNTIME), tmpdir=True),
    Check("pi-sync-bridge-offline", (PI_BRIDGE_INSTALL,), bl("tools/pi/test_sync_bridge_offline.py"),
          (*WORKER_REG, *HARNESS_SWITCHES, *XSH_RUNTIME, "sync", "tools/sync/*.xsh", "tools/pi/test_sync_bridge_offline.py",
           "tools/pi/runtime.pin.json", "tools/pi/release_cache.py"), note="in a disposable checkout"),
    Check("claude-worker", (PI_BRIDGE_INSTALL,), py("tools/sync/claude-worker-test.py"), ("tools/sync/claude-worker.py", "tools/sync/claude-worker-test.py")),
    Check("pi-worker", (PI_BRIDGE_INSTALL,), py("tools/sync/pi-worker-test.py"), ("tools/sync/pi-worker.py", "tools/sync/pi-worker-test.py")),
    Check("mail", (MAIL_CLIENT,), ("python3", "-m", "unittest", "discover", "-s", "tools/mail"),
          ("tools/mail/", "dotfiles/base/.local/bin/agent-mail", "dotfiles/base/.local/bin/agent-mail-check", "docs/mail.md", "dotfiles/base/.pi/agent/extensions/agent-mail.js", "dotfiles/base/.codex/config.toml", "dotfiles/base/.claude/settings.json", "harnesses.json"), tmpdir=True),
    Check("worker-env", (BRIDGE,), ("node", "--experimental-strip-types", "--test", "tools/pi-subagent-bridge/test/worker-env.test.ts"),
          ("tools/pi-subagent-bridge/src/worker-env.ts", "tools/pi-subagent-bridge/src/pi-port.ts", "tools/pi-subagent-bridge/src/sdk-worker.ts",
           "tools/pi-subagent-bridge/src/codex.ts", "tools/pi-subagent-bridge/src/command.ts",
           "tools/pi-subagent-bridge/test/worker-env.test.ts"), needs=("node",)),
    Check("bridge", (BRIDGE,), ("npm", "test"), ("tools/pi-subagent-bridge/", "harnesses.json"), cwd="tools/pi-subagent-bridge", tmpdir=True, needs=("npm",)),
    Check("devin-provider", (DEVIN_PROVIDER,), ("node", "--experimental-strip-types", "--test", "tools/pi-subagent-bridge/test/devin-provider.test.ts"),
          ("harnesses.json", "tools/pi-subagent-bridge/src/devin-provider.ts", "tools/pi-subagent-bridge/src/harnesses.ts",
           "tools/pi-subagent-bridge/src/tier-policy.ts", "tools/pi-subagent-bridge/test/devin-provider.test.ts"), needs=("node",)),
    Check("pi-profile", (PI_PROFILE,), xt("pi"), ("dotfiles/base/.pi/", "dotfiles/pi-test.xsh", *XSH_TEST, "tools/policy/policy.generated.json", "dotfiles/base/.agents/skills/orchestrate/")),
    Check("pi-provider-switches", (PI_PROFILE,), ("node", "dotfiles/pi-provider-switches-test.mjs"),
          (*HARNESS_SWITCHES, "tools/pi-subagent-bridge/src/harnesses.ts", "dotfiles/base/.pi/agent/extensions/provider-switches.js", "dotfiles/pi-provider-switches-test.mjs"), needs=("node",)),
    Check("pi-provider-switches-sdk", (PI_PROFILE,), ("node", "tools/pi/test_provider_switches.mjs"),
          (*HARNESS_SWITCHES, "tools/pi-subagent-bridge/src/harnesses.ts", "dotfiles/base/.pi/agent/extensions/provider-switches.js", "tools/pi/test_provider_switches.mjs"),
          needs=("node",), note="requires bridge development install; no provider requests"),
    Check("alpine-tuning", (ALPINE,), ("sh", "host/alpine/tests/static.sh", "tuning"), ("host/alpine/tuning.xsh", "host/alpine/tuning-test.xsh", "host/alpine/tests/static.sh", "host/alpine/config/sysctl.conf", *XSH_RUNTIME), tmpdir=True),
    Check("alpine-provision", (ALPINE,), ("sh", "host/alpine/provision.sh", "--test"), ("host/alpine/*.xsh", "host/alpine/*.sh", "host/alpine/*.txt", "host/alpine/config/*", "host/alpine/services/*", "tools/sync/ctrs.pin.json", "dotfiles/base/.local/bin/docker", "sync", "tools/sync/*.xsh", "tools/sync/tools.lock.json", *XSH_RUNTIME), tmpdir=True),
    Check("cpu-guard", (CPUGUARD,), xt("cpu-guard"), ("dotfiles/base/.local/bin/cpu-guard", "dotfiles/cpu-guard-test.xsh", *XSH_TEST), tmpdir=True),
    Check("cpu-slot", (CPUSLOT,), xt("cpu-slot"), ("dotfiles/linux/.local/bin/cpu-slot", "dotfiles/cpu-slot-test.xsh", *XSH_TEST, "docs/cpu-slot.md"), tmpdir=True, platform="linux"),
    Check("sync-sh-syntax", (DAG,), ("sh", "-n", "sync"), ("sync",)),
    Check("xsh-run", (XSH,), ("sh", "bootstrap/xsh-run-test.sh"), ("bootstrap/xsh-run", "bootstrap/xsh-run-test.sh"), tmpdir=True),
    xsh_check("xsh-lock", "test_xsh_lock.xsh", run=xs),
    Check("sync-launcher", (DAG,), xs("tools/sync/test_launcher.xsh"),
          ("sync", *BOOTSTRAP, *XSH_RUNTIME, "tools/sync/test_launcher.xsh", "tools/sync/run-xsh.sh", "tools/sync/xsh_prepared.xsh"), tmpdir=True, xsh=True),
    xsh_check("xsh-json-text", "test_json_text.xsh", run=xs, replayed=True),
    xsh_check("xsh-prepared", "test_xsh_prepared.xsh", run=xs, replayed=True),
    xsh_check("xsh-capabilities", "test_xsh_capabilities.xsh", run=xs, replayed=True),
    xsh_check("xsh-auth", "test_xsh_auth.xsh", run=xs, replayed=True),
    xsh_check("xsh-pi-tasks", "test_xsh_pi_tasks.xsh", run=xs, replayed=True),
    xsh_check("xsh-host", "test_xsh_host.xsh", run=xs, replayed=True),
    xsh_check("xsh-fleet", "test_xsh_fleet.py", fixture=FIXTURE, replayed=True),
    xsh_check("xsh-uninstall", "test_xsh_uninstall.py", fixture=FIXTURE, replayed=True),
    xsh_check("xsh-recovery", "test_xsh_recovery.py", fixture=ARCHIVE_FIXTURE, replayed=True),
    xsh_check("xsh-rollback", "test_xsh_rollback.py", fixture=RECOVERY_FIXTURE, replayed=True),
    xsh_check("xsh-tools-bundles", "test_xsh_tools_bundles.py", fixture=(*FIXTURE, "tools/sync/test_xsh_uninstall.py"), replayed=True),
    xsh_check("xsh-tools-harness-a", "test_xsh_tools_harness_a.py", fixture=RELEASE_FIXTURE, replayed=True),
    xsh_check("xsh-tools-harness-b", "test_xsh_tools_harness_b.py", fixture=RELEASE_FIXTURE, replayed=True),
    xsh_check("xsh-tools-node", "test_xsh_tools_node.py", fixture=FIXTURE, replayed=True),
    xsh_check("xsh-tools-pi", "test_xsh_tools_pi.py", fixture=(*FIXTURE, "tools/sync/test_xsh_tools_node.py"), replayed=True),
    xsh_check("xsh-tools-release", "test_xsh_tools_release.py", fixture=(*FIXTURE, "tools/sync/test_xsh_uninstall.py"), replayed=True),
    xsh_check("xsh-ownership", "test_xsh_ownership.py", fixture=FIXTURE, replayed=True),
    xsh_check("xsh-concurrency", "test_xsh_concurrency.py", fixture=RECOVERY_FIXTURE, replayed=True),
    xsh_check("xsh-acquire", "test_xsh_acquire.py", fixture=("sync", "harnesses.json", "tools/sync/tools.lock.json", "host/alpine/tools-server.txt"), run=py),
    xsh_check("xsh-links", "test_links.py", "XshLinkTests", run=py, replayed=True),
    xsh_check("xsh-integration", "test_integration.py", "XshLinksIntegrationTests", "XshToolsIntegrationTests", "XshHomeIntegrationTests", replayed=True),
    xsh_check("xsh-bridges", "test_xsh_bridges.py", slow=True, replayed=True),
    xsh_check("xsh-doctor", "test_xsh_doctor.py", fixture=FIXTURE, slow=True, replayed=True),
    xsh_check("xsh-tools-archive", "test_xsh_tools_archive.py", fixture=ARCHIVE_FIXTURE, slow=True, replayed=True),
    Check("fx-node-mirror", (Area("FX Alpine Node mirror pins"),),
          ("sh", "tools/pi-subagent-bridge/experiment/fx/run-xsh.sh", "node-mirror-test.xsh"),
          ("tools/pi-subagent-bridge/experiment/fx/", "tools/sync/sync_node.xsh", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"),
          tmpdir=True, xsh=True),
    Check("usr-hook-release", (INSTALLER,), ("sh", "tools/sync/usr-hook-release.sh", "--test"),
          ("tools/sync/usr-hook-release.sh", "tools/sync/usr_hook_release.xsh", "tools/sync/usr_hook_release_cli.xsh", "tools/sync/test_usr_hook_release.xsh",
           "tools/sync/usr-hook-release-inputs.txt", "tools/sync/sync_usr_hook.xsh", "tools/sync/usr-hook.pin.json", ".github/workflows/usr-hook-release.yml",
           ".github/scripts/require-green-ci.mts", "bootstrap/xsh-library-run", "bootstrap/xsh-library.lock", "bootstrap/xsh-runtime.lock", "bootstrap/xsh-run",
           *USR_HOOK_RELEASE_INPUTS), tmpdir=True, xsh=True),
    Check("owned-help", (OWNED_HELP,), ("sh", "dotfiles/owned-help-test.sh"), (
        "dotfiles/base/.local/bin/drive-artifacts",
        "dotfiles/base/.local/bin/pk",
        "dotfiles/base/.local/bin/memtop",
        "dotfiles/base/.local/bin/ecount",
        "dotfiles/base/.local/bin/gr",
        "dotfiles/base/.local/bin/git-bench",
        "dotfiles/base/.local/bin/git-branch-consolidation",
        "dotfiles/base/.local/bin/git-tune",
        "dotfiles/base/.local/bin/gh-cancel-pr-runs",
        "dotfiles/base/.local/bin/ghostty-fda-check",
        "dotfiles/base/.local/bin/gpu-gate-ready",
        "dotfiles/base/.local/bin/perf-gate-ready",
        "dotfiles/base/.local/bin/reset-agent-home",
        "dotfiles/base/.local/bin/reset-agents",
        "dotfiles/base/.local/bin/setup-git-client.sh",
        "dotfiles/base/.local/bin/setup-kache",
        "dotfiles/base/.local/bin/worktree-create",
        "dotfiles/base/.local/bin/worktree-remove",
        "dotfiles/linux/.local/bin/setup-mold",
        "dotfiles/owned-help-test.sh",
    )),
    Check("ctrs-docker", (CTRS,), xt("ctrs-docker"),
          ("dotfiles/base/.local/bin/docker", "dotfiles/darwin/.local/bin/docker", "dotfiles/ctrs-docker-test.xsh", *XSH_TEST,
           "dotfiles/base/.config/ish/config.ish", "dotfiles/base/.config/sh/config.sh"), tmpdir=True),
    Check("setup-kache", (KACHE,), xt("setup-kache"), ("dotfiles/base/.local/bin/setup-kache", "dotfiles/setup-kache-test.xsh", *XSH_TEST), tmpdir=True),
    Check("cargo-wrappers", (KACHE,), ("sh", "dotfiles/cargo-wrappers-test.sh"),
          ("dotfiles/cargo-wrappers-test.sh", "dotfiles/base/.cargo/config.toml")),
    Check("actions-lock", (WORKFLOW_LOCK,), ("gh", "actions-lock", "--verify-local", "--fail-on-warning"),
          (".github/workflows/",), needs=("gh",)),
    Check("workflow-lint-parity", (WORKFLOW_LINT,), ("sh", "tools/workflow-lint/check.sh", "parity"),
          WORKFLOW_LINT_INPUTS, tmpdir=True),
    Check("workflow-lint", (WORKFLOW_LINT,), ("sh", "tools/workflow-lint/check.sh", "default"),
          (*WORKFLOW_LINT_INPUTS, ".github/workflows/", "action.yml", "action.yaml", "*/action.yml", "*/action.yaml"),
          tmpdir=True),
    Check("yt-dlp", (YTDLP,), ("sh", "dotfiles/yt-dlp-shim-test.sh"), ("dotfiles/base/.local/bin/yt-dlp", "dotfiles/yt-dlp-shim-test.sh")),
    Check("yt-dlp-shellcheck", (YTDLP,), ("shellcheck", "-s", "sh", "dotfiles/base/.local/bin/yt-dlp", "dotfiles/yt-dlp-shim-test.sh"), ("dotfiles/base/.local/bin/yt-dlp", "dotfiles/yt-dlp-shim-test.sh"), needs=("shellcheck",)),
    Check("cleanup-sessions", (CLEANUP_SESSIONS,), xt("cleanup-sessions"),
          ("dotfiles/base/.local/bin/cleanup-sessions", "dotfiles/cleanup-sessions-test.xsh", *XSH_TEST), tmpdir=True),
    Check("session-supervisor", (SESSION_SUPERVISOR,), xt("session-supervisor"),
          ("dotfiles/base/.local/bin/session-supervisor", "dotfiles/session-supervisor-test.xsh", *XSH_TEST), tmpdir=True),
    Check("model-attest", (MODEL_ATTEST,), xt("model-attest"),
          ("dotfiles/base/.local/bin/model-attest", "dotfiles/model-attest-test.xsh", *XSH_TEST)),
    Check("sweep", (SWEEP,), xt("sweep"), ("dotfiles/base/.local/bin/sweep", "dotfiles/sweep-test.xsh", *XSH_TEST), tmpdir=True),
    Check("export-cookies", (EXPORT_COOKIES,), xt("export-cookies"),
          ("tools/export-cookies/", "dotfiles/darwin/.local/bin/export-cookies", "dotfiles/export-cookies-test.xsh", *XSH_TEST),
          tmpdir=True, platform="darwin"),
    Check("pk", (PK,), xt("pk"), ("dotfiles/base/.local/bin/pk", "dotfiles/pk-test.xsh", *XSH_TEST), tmpdir=True),
    Check("spkill", (SPKILL,), xt("spkill"), ("dotfiles/base/.local/bin/spkill", "dotfiles/spkill-test.xsh", *XSH_TEST), xsh=True),
    Check("pk-sh-syntax", (PK,), ("sh", "-n", "dotfiles/base/.local/bin/pk"), ("dotfiles/base/.local/bin/pk",)),
    Check("pk-dash-syntax", (PK,), ("dash", "-n", "dotfiles/base/.local/bin/pk"), ("dotfiles/base/.local/bin/pk",), needs=("dash",)),
    Check("pk-shellcheck", (PK,), ("shellcheck", "-s", "sh", "dotfiles/base/.local/bin/pk"), ("dotfiles/base/.local/bin/pk",), needs=("shellcheck",)),
    Check("dsh", (DSH,), ("sh", "dotfiles/dsh-launcher-test.sh"), ("dotfiles/base/.local/bin/dsh", "dotfiles/dsh-launcher-test.sh")),
    Check("dsh-shellcheck", (DSH,), ("shellcheck", "-s", "sh", "dotfiles/base/.local/bin/dsh", "dotfiles/dsh-launcher-test.sh"), ("dotfiles/base/.local/bin/dsh", "dotfiles/dsh-launcher-test.sh"), needs=("shellcheck",)),
    Check("claude-api", (CLAUDE_API,), ("sh", "dotfiles/claude-api-test.sh"), ("dotfiles/base/.local/bin/claude-api", "dotfiles/claude-api-test.sh")),
    Check("claude-api-shellcheck", (CLAUDE_API,), ("shellcheck", "-s", "sh", "dotfiles/base/.local/bin/claude-api", "dotfiles/claude-api-test.sh"), ("dotfiles/base/.local/bin/claude-api", "dotfiles/claude-api-test.sh"), needs=("shellcheck",)),
    Check("claude-gateways", (CLAUDE_GATEWAYS,), ("sh", "dotfiles/claude-gateways-test.sh"), ("dotfiles/base/.local/bin/claude-or", "dotfiles/base/.local/bin/claude-ds", "dotfiles/claude-gateways-test.sh")),
    Check("codex-api", (CODEX_API,), xt("codex-api"),
          ("dotfiles/base/.local/bin/codex-api", "dotfiles/codex-api-test.xsh", *XSH_TEST, "tools/policy/policy.generated.json"), tmpdir=True),
    Check("pi-codex-api", (PI_CODEX_API,), xt("pi-codex-api"),
          ("dotfiles/base/.local/bin/pi-codex-api", "dotfiles/pi-codex-api-test.xsh", "dotfiles/pi_launcher.xsh", *XSH_TEST, "tools/pi/runtime.pin.json", "tools/pi/codex-api*.mjs",
           "tools/sync/pi_offline.py", "tools/sync/pi_release.py", "harnesses.json"), tmpdir=True),
    Check("pi-codex-api-interactive", (PI_CODEX_API,), xt("pi-codex-api-interactive"),
          ("dotfiles/base/.local/bin/pi-codex-api*", "dotfiles/pi-codex-api-interactive-test.xsh", "dotfiles/pi_launcher.xsh", *XSH_TEST, "tools/pi/runtime.pin.json",
           "tools/pi/codex-api*.mjs", "tools/sync/pi_offline.py", "tools/sync/pi_release.py", "harnesses.json"), tmpdir=True),
    Check("cli-status", (CLI_STATUS,), xt("cli-status"),
          ("dotfiles/cli-status-test.xsh", *XSH_TEST, "dotfiles/base/.local/bin/ecount", "dotfiles/base/.local/bin/encode",
           "dotfiles/base/.local/bin/stream", "dotfiles/base/.local/bin/memtop", "dotfiles/base/.local/bin/git-bench",
           "dotfiles/base/.local/bin/optimize-epub", "dotfiles/base/.local/bin/git-review",
           "dotfiles/base/.local/bin/git-branch-consolidation", "dotfiles/base/.local/bin/pi-subagent-bridge-reload",
           "dotfiles/base/.local/bin/gh-cancel-pr-runs"), tmpdir=True),
    Check("harness-lean", (HARNESS_SHIMS,), xt("harness-lean"),
          (*HARNESS_SWITCHES, "dotfiles/base/.local/lib/harness-shims/", "dotfiles/harness-lean-test.xsh", *XSH_TEST,
           "dotfiles/base/.config/sh/config.sh", "dotfiles/base/.config/ish/config.ish", "dotfiles/base/.config/xshi/config.ini"), tmpdir=True),
    Check("harness-shims-shellcheck", (HARNESS_SHIMS,), ("shellcheck", "-s", "sh", "{file}"),
          ("dotfiles/base/.local/lib/harness-shims/*",), needs=("shellcheck",), per_file=True),
    Check("devin-guard", (DEVIN_GUARD,), xt("devin-guard"),
          ("dotfiles/base/.config/devin/config.json", "dotfiles/base/.config/devin/hooks/", "dotfiles/devin-guard-test.xsh", *XSH_TEST), xsh=True),
    Check("ghostty-fda", (GHOSTTY,), ("sh", "dotfiles/ghostty-fda-test.sh"), ("dotfiles/base/.local/bin/ghostty-fda-check", "dotfiles/ghostty-fda-test.sh")),
    Check("ghostty-fda-shellcheck", (GHOSTTY,), ("shellcheck", "-s", "sh", "dotfiles/base/.local/bin/ghostty-fda-check", "dotfiles/ghostty-fda-test.sh"), ("dotfiles/base/.local/bin/ghostty-fda-check", "dotfiles/ghostty-fda-test.sh"), needs=("shellcheck",)),
    Check("drive-artifacts", (DRIVE_ARTIFACTS,), ("sh", "dotfiles/drive-artifacts-test.sh"), ("dotfiles/base/.local/bin/drive-artifacts", "dotfiles/drive-artifacts-test.sh")),
    Check("drive-artifacts-shellcheck", (DRIVE_ARTIFACTS,), ("shellcheck", "-s", "sh", "dotfiles/base/.local/bin/drive-artifacts", "dotfiles/drive-artifacts-test.sh"), ("dotfiles/base/.local/bin/drive-artifacts", "dotfiles/drive-artifacts-test.sh"), needs=("shellcheck",)),
    Check("skills", (SKILLS,), ("node", "tools/skills/skills.ts", "check"), SKILL_PATHS, needs=("node",)),
    Check("project-skills", (SKILLS,), ("node", "tools/skills/skills.ts", "check", "--root", ".agents/skills"), SKILL_PATHS, needs=("node",)),
    Check("skills-tool", (SKILLS,), ("node", "--test", "tools/skills/skills.test.ts"), ("tools/skills/",), needs=("node",)),
    Check("skills-campaign", (SKILLS,), xt("skills-campaign"), (*SKILL_PATHS, *CONTRACTS, "dotfiles/skills-campaign-test.xsh", "dotfiles/skill_fixtures.xsh", "dotfiles/skill-evals/", "dotfiles/scratch-check.sh", *XSH_TEST), tmpdir=True),
    Check("standards", (STANDARDS,), ("dotfiles/base/.local/bin/standards", "check"), STANDARDS_INPUTS, tmpdir=True),
    Check("standards-manifest", (STANDARDS,), ("dotfiles/base/.local/bin/standards", "manifest", "--check"), STANDARDS_INPUTS, tmpdir=True),
    Check("standards-xsh", (STANDARDS,), ("sh", "tools/standards/reference-corpus.sh", "check"), STANDARDS_INPUTS),
    Check("policy-generated", (POLICY,), ("node", "tools/policy/generate.ts", "--check"), ("harnesses.json", "tools/pi-subagent-bridge/src/harnesses.ts", "tools/policy/", "tools/pi-subagent-bridge/src/policy.ts", "tools/pi-subagent-bridge/src/capabilities.ts", "tools/pi-subagent-bridge/src/tier-policy.ts", *GENERATED_POLICY), needs=("node",)),
    Check("policy-generator", (POLICY,), ("node", "--test", "tools/policy/generate.test.ts", "tools/policy/capabilities.test.ts", "tools/policy/toggle-pi-subagent-bridge.test.ts", "tools/policy/toggle-pi-code-mode.test.ts", "tools/policy/claim.test.ts"), ("harnesses.json", "tools/pi-subagent-bridge/src/harnesses.ts", "tools/pi-subagent-bridge/src/capabilities.ts", "tools/pi-subagent-bridge/src/policy.ts", "tools/pi-subagent-bridge/src/tier-policy.ts", "tools/policy/"), needs=("node",)),
    Check("capability-inventory", (POLICY, DOCTOR), py("tools/sync/test_capabilities.py"), ("tools/sync/capabilities.py", "tools/sync/test_capabilities.py", "tools/pi-subagent-bridge/src/capabilities.ts", "tools/policy/policy.generated.json", "harnesses.json")),
    Check("policy-visualization", (POLICY,), ("node", "tools/policy/subagent-visualization.ts", "--check"),
          ("harnesses.json", "tools/pi-subagent-bridge/src/harnesses.ts", "tools/policy/subagent-visualization.ts", "tools/pi-subagent-bridge/src/policy.ts", "tools/pi-subagent-bridge/src/tier-policy.ts", "docs/subagents.html"), needs=("node",)),
    Check("policy-visualization-test", (POLICY,), ("node", "--test", "tools/policy/subagent-visualization.test.ts"),
          ("harnesses.json", "tools/pi-subagent-bridge/src/harnesses.ts", "tools/policy/subagent-visualization.ts", "tools/policy/subagent-visualization.test.ts", "tools/pi-subagent-bridge/src/policy.ts", "tools/pi-subagent-bridge/src/tier-policy.ts"), needs=("node",)),
    Check("orchestrate", (ORCHESTRATE,), xt("orchestrate"),
          ("dotfiles/base/.agents/skills/orchestrate/", "dotfiles/orchestrate-test.xsh", *XSH_TEST, *CONTRACTS, "tools/policy/policy.generated.json",
           "dotfiles/base/.copilot/", "dotfiles/base/.commandcode/agents/", "dotfiles/base/.codex/config.toml",
           "dotfiles/base/.claude/settings.json", "dotfiles/base/.config/opencode/opencode.json", "dotfiles/base/.config/devin/"), tmpdir=True),
    Check("instructions", (INSTRUCTIONS,), xt("instructions"), (*CONTRACTS, "tools/agent-instructions/", "dotfiles/base/.local/bin/agent-instructions", "dotfiles/instructions-test.xsh", "dotfiles/base/.claude/settings.json", "dotfiles/base/.codex/config.toml", "dotfiles/scratch-check.sh", *XSH_TEST, "harnesses.json"), tmpdir=True),
    Check("reset-agents", (HOOKS,), ("sh", "dotfiles/reset-agents-test.sh"), ("dotfiles/base/.local/bin/reset-agents", "dotfiles/base/.local/bin/reset-agent-home", "dotfiles/reset-agents-test.sh")),
    Check("pre-push", (HOOKS,), ("sh", "pre-push-test.sh"), ("dotfiles/base/.config/git/hooks/", "dotfiles/pre-push-test.sh"), cwd="dotfiles"),
    Check("pre-push-checks", (PUSH_GUARD,), ("sh", ".githooks/pre-push-test.sh"), (".githooks/",), tmpdir=True),
    Check("python-allowlist", (PY_ALLOWLIST,), ("sh", "tools/python-allowlist/check.sh"), ("*.py", "tools/python-allowlist/"), lint=True),
    Check("python-allowlist-test", (PY_ALLOWLIST,), ("sh", "tools/python-allowlist/check-test.sh"), ("tools/python-allowlist/",), tmpdir=True),
    Check("xsh-fs-lint", (XSH_FS_LINT,), ("sh", "tools/xsh-fs-lint/check.sh"), ("tools/sync/*.xsh", "tools/xsh-fs-lint/"), lint=True),
    Check("xsh-fs-lint-test", (XSH_FS_LINT,), ("sh", "tools/xsh-fs-lint/check-test.sh"), ("tools/xsh-fs-lint/",), tmpdir=True),
    Check("worktree-remove", (HOOKS,), ("sh", "worktree-remove-test.sh"), ("dotfiles/base/.local/bin/worktree-remove", "dotfiles/base/.local/bin/worktree-retire", "dotfiles/worktree-remove-test.sh"), cwd="dotfiles"),
    Check("worktree-retire", (HOOKS,), xt("worktree-retire"), ("dotfiles/base/.local/bin/worktree-create", "dotfiles/base/.local/bin/worktree-retire", "dotfiles/worktree-retire-test.xsh", *XSH_TEST), tmpdir=True),
    Check("worktree-prepare", (HOOKS,), xt("worktree-prepare"), ("dotfiles/base/.local/bin/worktree-create", "dotfiles/base/.local/bin/worktree-prepare", "dotfiles/worktree-prepare-test.xsh", *XSH_TEST, "docs/worktree-cow.md", "docs/sync.md"), tmpdir=True),
    Check("disk-pressure", (HOOKS,), xt("disk-pressure"), ("dotfiles/base/.local/bin/agent-disk-pressure", "dotfiles/disk-pressure-test.xsh", *XSH_TEST, "dotfiles/base/.codex/config.toml", "dotfiles/base/.claude/settings.json", "docs/agent-disk-pressure.md"), tmpdir=True),
    Check("pi-disk-pressure", (HOOKS,), ("node", "dotfiles/pi-disk-pressure-test.mjs"), ("dotfiles/base/.pi/agent/extensions/disk-pressure.js", "dotfiles/pi-disk-pressure-test.mjs"), needs=("node",)),
    Check("campaign-closeout", (HOOKS,), ("sh", "dotfiles/codex-campaign-closeout-test.sh"),
          ("dotfiles/base/.local/bin/codex-campaign-closeout", "dotfiles/base/.local/bin/codex_campaign_closeout.xsh",
           "dotfiles/codex-campaign-closeout-test.sh", "dotfiles/codex-campaign-closeout-test.xsh",
           "tools/sync/sync_json_text.xsh", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"), tmpdir=True),
    Check("sh-shim", (SH_SHIM,), ("sh", "dotfiles/sh-shim-test.sh"), ("dotfiles/base/.local/bin/sh", "dotfiles/base/.config/sh/config.sh", "dotfiles/sh-shim-test.sh", "dotfiles/dsh-launcher-test.sh", "dotfiles/base/.local/bin/dsh")),
    Check("zshenv", (ZSH,), ("sh", "zshenv-test.sh"), ("dotfiles/base/.zshenv", "dotfiles/base/.zprofile", "dotfiles/base/.config/sh/config.sh", "dotfiles/zshenv-test.sh"), cwd="dotfiles"),
    Check("zsh-shim", (ZSH,), ("sh", "zsh-shim-test.sh"), ("dotfiles/darwin/.local/bin/zsh", "dotfiles/base/.local/bin/bash", "dotfiles/base/.config/sh/config.sh", "dotfiles/zsh-shim-test.sh"), cwd="dotfiles"),
    Check("mdtool-selftest", (MDTOOL,), py("tools/mdtool/src/mdtool.py", "selftest"), ("tools/mdtool/", "dotfiles/base/.local/bin/mdtool")),
    Check("mdtool-suite", (MDTOOL,), ("sh", "tools/mdtool/tests/mdtool-test.sh"), ("tools/mdtool/src/", "tools/mdtool/tests/mdtool-test.sh", "dotfiles/base/.local/bin/mdtool")),
    Check("mdtool-hook-test", (MDTOOL,), ("sh", "{file}"), ("tools/mdtool/tests/*-test.sh",), per_file=True),
    Check("perf-gate-ready", (PERF_GATE,), ("sh", "dotfiles/perf-gate-ready-test.sh"), ("dotfiles/base/.local/bin/perf-gate-ready", "dotfiles/perf-gate-ready-test.sh")),
    Check("perf-gate-ready-dash", (PERF_GATE,), ("dash", "dotfiles/perf-gate-ready-test.sh"), ("dotfiles/base/.local/bin/perf-gate-ready", "dotfiles/perf-gate-ready-test.sh"), needs=("dash",)),
    Check("gpu-gate-ready", (GPU_GATE,), ("sh", "dotfiles/gpu-gate-ready-test.sh"), ("dotfiles/base/.local/bin/gpu-gate-ready", "dotfiles/gpu-gate-ready-test.sh")),
    Check("gpu-gate-ready-dash", (GPU_GATE,), ("dash", "dotfiles/gpu-gate-ready-test.sh"), ("dotfiles/base/.local/bin/gpu-gate-ready", "dotfiles/gpu-gate-ready-test.sh"), needs=("dash",)),
    Check("wol", (WOL,), py("src/test_wol.py"), ("src/wol.py", "src/test_wol.py"), tmpdir=True),
    Check("wifi", (WIFI,), xt("wifi"), ("wifi/bin/", "dotfiles/wifi-test.xsh", *XSH_TEST), tmpdir=True, platform="darwin"),
    Check("setup-linux", (SETUP_LINUX,), ("sh", "host/setup-linux-test.sh"), ("host/setup-linux", "host/setup-linux-test.sh")),
    Check("setup-linux-shellcheck", (SETUP_LINUX,), ("shellcheck", "-s", "sh", "host/setup-linux", "host/setup-linux-test.sh"), ("host/setup-linux", "host/setup-linux-test.sh"), needs=("shellcheck",)),
    Check("macos-sync", (MACOS_SYNC,), ("sh", "host/macos/test.sh", "sync-test.xsh"), ("host/macos/", "tools/sync/sync_host.xsh", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"), tmpdir=True),
    Check("power-policy", (POWER,), ("sh", "dotfiles/power-policy-test.sh"), ("dotfiles/linux/.local/bin/power-policy", "dotfiles/power-policy-test.sh")),
    Check("power-policy-dash", (POWER,), ("dash", "dotfiles/power-policy-test.sh"), ("dotfiles/linux/.local/bin/power-policy", "dotfiles/power-policy-test.sh"), needs=("dash",)),
    Check("power-policy-busybox", (POWER,), ("busybox", "ash", "dotfiles/power-policy-test.sh"), ("dotfiles/linux/.local/bin/power-policy", "dotfiles/power-policy-test.sh"), needs=("busybox",)),
    Check("power-policy-shellcheck", (POWER,), ("shellcheck", "-s", "sh", "dotfiles/linux/.local/bin/power-policy", "dotfiles/power-policy-test.sh"), ("dotfiles/linux/.local/bin/power-policy", "dotfiles/power-policy-test.sh"), needs=("shellcheck",)),
    Check("shellcheck", (SHELL,), ("shellcheck", "-S", "warning", "-e", "SC3013", "-s", "sh", "{file}"), ("*",), needs=("shellcheck",), per_file=True, sh_shebang=True),
    Check("ruff", (PYTHON,), ("uvx", RUFF, "check", "{file}"), ("*.py",), needs=("uvx",), per_file=True, lint=True),
    Check("ty", (PYTHON,), ("uvx", TY, "check", "{file}"), ("*.py",), needs=("uvx",), per_file=True, lint=True),
    Check("markdown-links", (MARKDOWN,), py("dotfiles/base/.local/bin/mdtool", "links", "--untracked", "{file}"), ("*.md",), per_file=True),
    Check("hook-fastpath", (HOOK_FASTPATH,), py("tools/hook-fastpath/test_replay.py"),
          ("tools/hook-fastpath/", "harnesses.json", "dotfiles/base/.claude/settings.json", "dotfiles/base/.codex/config.toml",
           "dotfiles/base/.config/devin/", "dotfiles/base/.local/bin/agent-disk-pressure", "dotfiles/base/.local/bin/standards",
           "dotfiles/base/.local/bin/agent-mail", "tools/mail/mail.py", "tools/standards/",
           "dotfiles/base/.agents/standards/"), tmpdir=True),
    Check("workflow-scripts", (WORKFLOW_SCRIPTS,), ("node", "--test", ".github/scripts/pnpm-release.test.mts", ".github/scripts/require-green-ci.test.mts"),
          (".github/scripts/",), needs=("node",)),
    Check("usr-hook", (USR_HOOK,), ("env", "CARGO_TARGET_DIR=.work/target-usr-hook-test", "cargo", "test", "--quiet", "--release", "--locked", "--manifest-path", "tools/usr-hook/Cargo.toml"),
          ("tools/usr-hook/",), needs=("cargo",)),
    Check("usr-hook-notices", (USR_HOOK,), py("tools/usr-hook/test_notices.py"), ("tools/usr-hook/",), tmpdir=True, needs=("cargo",)),
    Check("usr-hook-standards", (USR_HOOK, STANDARDS), xt("standards-native"),
          ("tools/usr-hook/", "tools/standards/", "dotfiles/base/.local/bin/standards", "dotfiles/base/.agents/standards/", "dotfiles/standards-native-test.xsh", *XSH_TEST),
          tmpdir=True, needs=("cargo",), xsh=True),
    Check("code-mode-toggle", (CODE_MODE,), ("sh", "tools/code-mode/tests/test.sh", "toggle"),
          ("tools/code-mode/", "dotfiles/base/.claude/settings.json", "dotfiles/base/.local/lib/harness-shims/claude", *XSH_TEST), tmpdir=True),
    Check("code-mode-admission", (CODE_MODE,), ("sh", "tools/code-mode/tests/test.sh", "admission"), ("tools/code-mode/", *XSH_TEST), tmpdir=True),
    Check("code-mode-probe", (CODE_MODE,), ("sh", "tools/code-mode/tests/test.sh", "probe"), ("tools/code-mode/", *XSH_TEST), tmpdir=True),
    Check("code-mode-journey", (CODE_MODE,), ("sh", "tools/code-mode/tests/test.sh", "journey"), ("tools/code-mode/", *XSH_TEST), tmpdir=True),
    Check("code-mode-lifecycle", (CODE_MODE,), ("sh", "tools/code-mode/tests/test.sh", "lifecycle"), ("tools/code-mode/", *XSH_TEST), tmpdir=True),
    Check("code-mode-matrix", (CODE_MODE,), ("sh", "tools/code-mode/tests/test.sh", "matrix"), ("tools/code-mode/", *XSH_TEST), tmpdir=True),
    Check("code-mode-tools", (CODE_MODE,), ("sh", "tools/code-mode/tests/test.sh", "tools"),
          ("tools/code-mode/", "tools/todo/", "dotfiles/base/.local/bin/todo", *XSH_TEST), tmpdir=True),
    Check("todo", (TODO,), ("sh", "tools/todo/tests/parity.sh"),
          ("tools/todo/", "dotfiles/base/.local/bin/todo", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock",
           "tools/sync/sync_json_text.xsh"), tmpdir=True),
    Check("agent-run", (AGENT_RUN,), ("sh", "tools/agent-run/tests/test.sh"),
          ("tools/agent-run/", "dotfiles/base/.local/bin/agent-run", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock",
           "tools/sync/sync_json_text.xsh", "tools/policy/policy.generated.json"), tmpdir=True),
    Check("usage", (USAGE_TOOL,), xt("usage"),
          ("tools/usage/", "dotfiles/base/.local/bin/usage", "dotfiles/usage-test.xsh", *XSH_TEST), tmpdir=True),
    Check("close-stale-prs", (CLOSE_STALE_PRS,), xt("close-stale-prs"),
          ("tools/close-stale-prs/", "dotfiles/base/.local/bin/close-stale-prs", "dotfiles/close-stale-prs-test.xsh", *XSH_TEST), tmpdir=True),
    Check("bench", (BENCH,), ("sh", "tools/bench/tests/test.sh"),
          ("tools/bench/", "tools/sync/sync_inventory.xsh", "tools/sync/sync_links.xsh", "tools/sync/sync_ownership.xsh", "bootstrap/xsh-run",
           "bootstrap/xsh-runtime.lock"), tmpdir=True),
    Check("experiment", (EXPERIMENT,), ("sh", "tools/experiment/tests/test.sh"),
          ("tools/experiment/", "experiments/", "dotfiles/base/.local/bin/experiment", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"),
          tmpdir=True),
    Check("ci-campaign", (CI_CAMPAIGN,), ("sh", "tools/ci-campaign/tests/test.sh"),
          ("tools/ci-campaign/", "dotfiles/base/.local/bin/ci-campaign", "dotfiles/base/.agents/skills/optimize-ci/",
           "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock", "tools/sync/sync_json_text.xsh"), tmpdir=True),
    Check("session", (SESSION,), ("sh", "tools/session/tests/test.sh"),
          ("tools/session/", "dotfiles/base/.local/bin/session-inspect", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock",
           "dotfiles/base/.agents/skills/resume-session/", "dotfiles/base/.agents/skills/session-handoff/"), tmpdir=True),
    Check("macos-tool", (MACOS_TOOLS,), ("sh", "host/macos/test.sh", "macos-test.xsh"), ("host/macos/macos", "host/macos/macos.xsh", "host/macos/macos_args.xsh", "host/macos/macos_prefs.xsh", "host/macos/plist.xsh", "host/macos/lean.xsh", "host/macos/lean-worker.xsh", "host/macos/macos-test.xsh", "host/macos/test.sh", *XSH_RUNTIME), tmpdir=True),
    Check("macos-lean", (MACOS_TOOLS,), ("sh", "host/macos/test.sh", "lean-test.xsh"), ("host/macos/lean.xsh", "host/macos/lean-worker.xsh", "host/macos/plist.xsh", "host/macos/lean-test.xsh", "host/macos/test.sh", *XSH_RUNTIME), tmpdir=True),
)

SUITE: tuple[str, ...] = (
    "ci-campaign", "xsh-tools-pi", "xsh-tools-harness-b", "xsh-tools-bundles", "xsh-tools-harness-a", "xsh-tools-node", "xsh-acquire",
    "xsh-tools-release", "experiment", "xsh-recovery", "pi-offline", "xsh-fleet", "mail", "xsh-links", "xsh-ownership", "skills-campaign",
    "xsh-uninstall", "xsh-integration", "xsh-concurrency", "worktree-retire", "harness-lean", "pi-sync-bridge-offline",
    "pi-release-install", "pk-sh-syntax", "pk", "export-cookies", "pi-runtime-profiles", "macos-sync", "claude-worker", "pi-worker",
    "sync-integration", "xsh-json-text", "xsh-lock", "xsh-prepared", "xsh-capabilities", "xsh-auth", "xsh-pi-tasks", "xsh-host", "xsh-rollback", "pi-git-guard", "actions-lock",
    "workflow-lint-parity", "workflow-lint", "pi-profile", "policy-generated", "policy-generator", "policy-visualization-test", "devin-provider",
    "orchestrate", "instructions", "sbx", "reset-agents", "pre-push", "pre-push-checks", "python-allowlist", "python-allowlist-test", "xsh-fs-lint",
    "xsh-fs-lint-test", "worktree-remove", "disk-pressure", "pi-disk-pressure", "campaign-closeout", "zsh-shim", "zshenv", "mdtool-suite", "decide",
    "session", "skills", "project-skills", "wol", "wifi",
)

BY_ID = {check.id: check for check in REGISTRY}


@dataclass(frozen=True)
class Change:
    path: str
    deleted: bool = False


@dataclass(frozen=True)
class Host:
    platform: Platform
    commands: frozenset[str]
    xsh_unavailable: Callable[[], Optional[str]]
    has_actions_lock: Callable[[], bool]


@dataclass(frozen=True)
class Planned:
    check: Check
    argv: tuple[str, ...]
    reasons: tuple[tuple[str, str], ...]
    skip: Optional[str]


@dataclass(frozen=True)
class Plan:
    checks: tuple[Planned, ...]
    unmapped: tuple[str, ...]
    index_differs: tuple[str, ...] = ()


def matches(pattern: str, path: str) -> bool:
    if pattern.endswith("/"):
        return path.startswith(pattern)
    if any(c in pattern for c in "*?["):
        return fnmatch.fnmatchcase(path, pattern) or ("/" not in pattern and fnmatch.fnmatchcase(path.rsplit("/", 1)[-1], pattern))
    return path == pattern


def unmet(check: Check, host: Host) -> Optional[str]:
    if check.platform != "any" and check.platform != host.platform:
        return f"requires {check.platform}"
    missing = [c for c in check.needs if c not in host.commands]
    if missing:
        return f"requires {', '.join(missing)} on PATH"
    if check.id == "actions-lock" and not host.has_actions_lock():
        return "requires gh actions-lock; run sh sync tools gh"
    if check.slow:
        return f"slow; run `{render_argv(check, check.argv)}` before merging"
    if check.xsh and (reason := host.xsh_unavailable()):
        return f"requires the pinned XSH runtime: {reason}"
    return None


def plan(changes: Sequence[Change], host: Host, first_line: Callable[[str], str],
         registry: Sequence[Check] = REGISTRY, index_differs: tuple[str, ...] = ()) -> Plan:
    planned: list[Planned] = []
    covered: set[str] = set()
    for check in registry:
        hits = [(c, p) for c in changes for p in check.covers if matches(p, c.path)]
        if check.per_file:
            hits = [(c, p) for c, p in hits if not c.deleted and (not check.sh_shebang or c.path.endswith(".sh") or first_line(c.path).startswith("#!/bin/sh"))]
        if not hits:
            continue
        if not check.lint:
            covered.update(c.path for c, _ in hits)
        skip = unmet(check, host)
        if check.per_file:
            for change, pattern in hits:
                argv = tuple(change.path if a == "{file}" else a for a in check.argv)
                planned.append(Planned(check, argv, ((change.path, pattern),), skip))
        else:
            reasons = tuple(dict.fromkeys((c.path, p) for c, p in hits))
            planned.append(Planned(check, check.argv, reasons, skip))
    unmapped = tuple(sorted({c.path for c in changes} - covered))
    return Plan(tuple(planned), unmapped, index_differs)


def git(root: Path, *args: str) -> bytes:
    return subprocess.run(["git", "-c", "core.fsmonitor=false", *args], cwd=root, check=True, capture_output=True).stdout


def parse_name_status(diff: bytes, untracked: bytes) -> list[Change]:
    fields = diff.split(b"\0")
    result: list[Change] = []
    i = 0
    while i < len(fields) and fields[i]:
        status = fields[i].decode()
        if status[0] in "RC":
            old, new = fields[i + 1].decode(), fields[i + 2].decode()
            if status[0] == "R":
                result.append(Change(old, deleted=True))
            result.append(Change(new))
            i += 3
        else:
            result.append(Change(fields[i + 1].decode(), deleted=status[0] == "D"))
            i += 2
    result.extend(Change(path.decode()) for path in untracked.split(b"\0") if path)
    return result


def changed(root: Path, bases: Sequence[str]) -> list[Change]:
    sources = [
        git(root, "diff", "--cached", "-M", "--name-status", "-z", "HEAD"),
        git(root, "diff", "-M", "--name-status", "-z"),
    ]
    untracked = git(root, "ls-files", "--others", "--exclude-standard", "-z")
    paths = {change.path for source in sources for change in parse_name_status(source, b"")}
    committed = [{change.path for change in parse_name_status(git(root, "diff", "-M", "--name-status", "-z", base, "HEAD"), b"")} for base in bases]
    if committed:
        paths.update(set.intersection(*committed))
    paths.update(change.path for change in parse_name_status(b"", untracked))
    return [Change(path, deleted=not os.path.lexists(root / path)) for path in sorted(paths)]


def index_differs(root: Path) -> tuple[str, ...]:
    output = git(root, "diff", "--no-renames", "--name-only", "-z")
    return tuple(sorted(os.fsdecode(path) for path in output.split(b"\0") if path))


def host_facts(registry: Iterable[Check] = REGISTRY) -> Host:
    platform: Platform = "darwin" if sys.platform == "darwin" else "linux" if sys.platform.startswith("linux") else "any"
    needed = {c for check in registry for c in check.needs}
    return Host(platform, frozenset(c for c in needed if shutil.which(c)), xsh_unavailable, has_actions_lock)


def has_actions_lock() -> bool:
    try:
        result = subprocess.run(("gh", "actions-lock", "--version"), stdin=subprocess.DEVNULL,
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return False
    return result.returncode == 0


def xsh_unavailable() -> Optional[str]:
    return xsh_prepared.unavailable() or None


def first_line_of(root: Path) -> Callable[[str], str]:
    def read(path: str) -> str:
        try:
            with open(root / path, "rb") as handle:
                return handle.readline().decode(errors="replace")
        except OSError:
            return ""
    return read


def plan_json(result: Plan) -> dict[str, object]:
    return {
        "checks": [{
            "id": p.check.id, "argv": list(p.argv), "cwd": p.check.cwd,
            "why": [{"path": path, "pattern": pattern} for path, pattern in p.reasons],
            "runnable": p.skip is None, "skip_reason": p.skip,
        } for p in result.checks],
        "unmapped": list(result.unmapped),
        "index_differs": list(result.index_differs),
    }


def environment(root: Path, check: Check) -> dict[str, str]:
    env = dict(os.environ)
    if check.tmpdir:
        tmp = Path(os.environ.get("TMPDIR") or root / ".work/tmp")
        tmp.mkdir(parents=True, exist_ok=True)
        env["TMPDIR"] = str(tmp.resolve())
    return env


def fingerprint(root: Path) -> str:
    digest = hashlib.sha256()
    def add(data: bytes) -> None:
        digest.update(len(data).to_bytes(8, "big"))
        digest.update(data)

    add(git(root, "rev-parse", "HEAD"))
    add(git(root, "status", "--porcelain=v1", "-z"))
    add(git(root, "diff", "HEAD", "--binary"))
    add(git(root, "diff", "--cached", "--binary"))
    paths = git(root, "ls-files", "--others", "--exclude-standard", "-z").split(b"\0")
    for raw_path in sorted(path for path in paths if path):
        path = root / os.fsdecode(raw_path)
        mode = path.lstat().st_mode
        add(raw_path)
        add(str(stat.S_IFMT(mode)).encode())
        if stat.S_ISLNK(mode):
            add(os.fsencode(os.readlink(path)))
        elif stat.S_ISREG(mode):
            add(path.read_bytes())
    return digest.hexdigest()


def execute(root: Path, check: Check, argv: Sequence[str]) -> dict[str, object]:
    head = git(root, "rev-parse", "HEAD").decode().strip()
    tree = fingerprint(root)
    started = time.time()
    try:
        proc = subprocess.run(list(argv), cwd=root / check.cwd, env=environment(root, check),
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        exit_code, output = proc.returncode, proc.stdout.decode(errors="replace")
    except OSError as error:
        exit_code, output = 127, str(error)
    finished = time.time()
    return {
        "id": check.id, "argv": list(argv), "cwd": check.cwd, "head": head, "tree_fingerprint": tree,
        "started_at": iso(started), "finished_at": iso(finished), "exit_code": exit_code, "output_tail": output[-TAIL:],
    }


def iso(seconds: float) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(seconds))


BUILDLIB_TYPES = Path(".work/buildlib")


def unpack_wheel(wheel: Path, root: Path) -> Path:
    """Point root/BUILDLIB_TYPES at an unpacked copy of `wheel`, which ty can read; return the copy."""
    identity = hashlib.sha256(wheel.read_bytes()).hexdigest()
    store = root / ".work/buildlib-wheels"
    unpacked = store / identity
    store.mkdir(parents=True, exist_ok=True)
    if not unpacked.is_dir():
        staging = Path(tempfile.mkdtemp(dir=store, prefix=".unpack."))
        try:
            with zipfile.ZipFile(wheel) as archive:
                archive.extractall(staging)
            try:
                os.rename(staging, unpacked)
            except OSError:
                if not unpacked.is_dir():
                    raise
        finally:
            shutil.rmtree(staging, ignore_errors=True)
    link = root / BUILDLIB_TYPES
    if not (link.is_symlink() and Path(os.readlink(link)) == unpacked):
        staged_link = store / f".link.{os.getpid()}"
        staged_link.unlink(missing_ok=True)
        staged_link.symlink_to(unpacked)
        os.replace(staged_link, link)
    return unpacked


def unpack_buildlib(root: Path) -> None:
    import buildlib
    wheel = Path(buildlib.__file__).parents[1]
    if wheel.suffix == ".whl":
        unpack_wheel(wheel, root)


def suite_jobs() -> int:
    raw = os.environ.get("SYNC_CHECK_JOBS", "")
    if raw:
        if not raw.isdecimal() or int(raw) < 1:
            raise SystemExit(f"SYNC_CHECK_JOBS must be a positive integer: {raw}")
        return int(raw)
    return max(1, os.cpu_count() or 1)


def run_suite(root: Path, jobs: Optional[int] = None) -> int:
    host = host_facts()
    runnable: list[Check] = []
    for check_id in SUITE:
        check = BY_ID[check_id]
        if (check.xsh or check.id == "actions-lock") and (reason := unmet(check, host)):
            print(f"skipped {check.id}: {reason}")
            continue
        runnable.append(check)
    report, guard = threading.Lock(), threading.Lock()
    live: set[subprocess.Popen[bytes]] = set()
    stopping = threading.Event()

    def run(check: Check) -> tuple[str, int, float]:
        if stopping.is_set():
            return check.id, 130, 0.0
        started = time.monotonic()
        proc = subprocess.Popen(list(check.argv), cwd=root / check.cwd, env=environment(root, check), stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        with guard:
            live.add(proc)
            if stopping.is_set():
                proc.terminate()
        with proc:
            output = proc.communicate()[0].decode(errors="replace")
        elapsed = time.monotonic() - started
        code = int(proc.returncode)
        with guard:
            live.discard(proc)
        with report:
            if output:
                print(f"== {check.id}\n{output}", end="" if output.endswith("\n") else "\n", flush=True)
            if code:
                print(f"check failed: {check.id}: {render_argv(check, check.argv)}", file=sys.stderr, flush=True)
        return check.id, code, elapsed

    pool = ThreadPoolExecutor(max_workers=jobs or suite_jobs())
    try:
        results = list(pool.map(run, runnable))
    except BaseException:
        with guard:
            stopping.set()
            for proc in live:
                proc.terminate()
        pool.shutdown(wait=True, cancel_futures=True)
        raise
    pool.shutdown()
    print("suite summary:", file=sys.stderr)
    for check_id, code, seconds in results:
        print(f"  {check_id}: exit {code} ({seconds:.2f}s)", file=sys.stderr)
    failed = [check_id for check_id, code, _ in results if code]
    if failed:
        print(f"suite failed: {', '.join(failed)}", file=sys.stderr)
    return 1 if failed else 0


def passed_marker(root: Path, check: Check, argv: Sequence[str], tree: str) -> Path:
    identity = hashlib.sha256(json.dumps([check.id, list(argv), check.cwd, tree]).encode()).hexdigest()
    return root / git(root, "rev-parse", "--git-path", "sync-check-passes").decode().strip() / identity


def run_one(root: Path, p: Planned, tree: str) -> dict[str, object]:
    if p.skip:
        return {"id": p.check.id, "argv": list(p.argv), "skipped": p.skip}
    marker = passed_marker(root, p.check, p.argv, tree)
    if marker.exists():
        return {"id": p.check.id, "argv": list(p.argv), "cwd": p.check.cwd, "tree_fingerprint": tree, "exit_code": 0, "reused": True}
    record = execute(root, p.check, p.argv)
    if record["exit_code"] == 0 and record["tree_fingerprint"] == tree:
        marker.parent.mkdir(parents=True, exist_ok=True)
        marker.touch()
    return record


def progress_of(check_id: str, record: dict[str, object], elapsed: float) -> str:
    if "skipped" in record:
        return f"{check_id}: skipped"
    if record.get("reused"):
        return f"{check_id}: exit 0 (reused)"
    return f"{check_id}: exit {record['exit_code']} ({elapsed:.0f}s)"


def run_changed(root: Path, bases: Sequence[str], as_json: bool, registry: Sequence[Check] = REGISTRY,
                jobs: int = max(1, (os.cpu_count() or 2) // 2)) -> int:
    result = plan(changed(root, bases), host_facts(registry), first_line_of(root), registry, index_differs(root))
    if any(p.check.id == "ty" and not p.skip for p in result.checks):
        unpack_buildlib(root)
    tree = fingerprint(root)
    total = len(result.checks)
    runnable = sum(1 for p in result.checks if not p.skip)
    print(f"checks: running {runnable} of {total} checks with {jobs} workers", file=sys.stderr)
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        pending = {pool.submit(run_one, root, planned, tree): (number, time.monotonic())
                   for number, planned in enumerate(result.checks)}
        finished: dict[int, dict[str, object]] = {}
        done = 0
        for future in as_completed(pending):
            number, started = pending[future]
            finished[number] = future.result()
            done += 1
            print(f"checks: [{done}/{total}] {progress_of(result.checks[number].check.id, finished[number], time.monotonic() - started)}",
                  file=sys.stderr)
        records = [finished[number] for number in range(total)]
    if as_json:
        print(json.dumps({"results": records, "unmapped": list(result.unmapped)}, indent=2))
    else:
        for r in records:
            if "skipped" in r:
                print(f"skipped {r['id']}: {r['skipped']}")
            else:
                print(f"{r['id']}: exit {r['exit_code']}{' (passed on this tree before)' if r.get('reused') else ''}")
                if r["exit_code"]:
                    print(r["output_tail"])
        for path in result.unmapped:
            print(f"unmapped: {path}")
    return 1 if any(r.get("exit_code") for r in records) else 0


def show_plan(root: Path, bases: Sequence[str], as_json: bool) -> int:
    result = plan(changed(root, bases), host_facts(), first_line_of(root), index_differs=index_differs(root))
    if as_json:
        print(json.dumps(plan_json(result), indent=2))
        return 0
    for p in result.checks:
        paths = sorted({path for path, _ in p.reasons})
        why = ", ".join(paths[:3]) + (f", and {len(paths) - 3} more" if len(paths) > 3 else "")
        state = f" (skipped: {p.skip})" if p.skip else ""
        print(f"{p.check.id}: {' '.join(p.argv)}{state}\n  because {why}")
    for path in result.unmapped:
        print(f"unmapped: {path}")
    for path in result.index_differs:
        print(f"index differs from working tree: {path}")
    return 0


def render_argv(check: Check, argv: Sequence[str]) -> str:
    text = " ".join("FILE" if a == "{file}" else a for a in argv)
    if check.cwd != ".":
        tmp = 'export TMPDIR="$PWD/.work/tmp"; ' if check.tmpdir else ""
        return f"({tmp}cd {check.cwd} && {text})"
    if check.tmpdir:
        text = 'TMPDIR="$PWD/.work/tmp" ' + text
    return text


def render_check(check: Check) -> str:
    text = f"`{render_argv(check, check.argv)}`"
    if check.platform == "darwin":
        text = "on macOS " + text
    elif check.platform == "linux":
        text = "on Linux " + text
    if check.per_file:
        text += " for each changed match"
    if check.slow:
        text += " (slow)"
    if check.note:
        text += f" ({check.note})"
    return text


def join_words(items: list[str]) -> str:
    if len(items) <= 2:
        return " and ".join(items)
    return ", ".join(items[:-1]) + ", and " + items[-1]


def render_table(registry: Sequence[Check] = REGISTRY) -> str:
    areas: dict[Area, list[Check]] = {}
    for check in registry:
        for area in check.areas:
            areas.setdefault(area, []).append(check)
    lines = [BEGIN, "| Changed | Run |", "| --- | --- |"]
    for area, checks in areas.items():
        cell = join_words([render_check(c) for c in checks])
        if area.note:
            cell += "; " + area.note
        lines.append(f"| {area.label} | {cell} |")
    lines.append(END)
    return "\n".join(lines)


def render_doc(text: str, registry: Sequence[Check] = REGISTRY) -> str:
    start, end = text.find(BEGIN), text.find(END)
    if start < 0 or end < start or text.count(BEGIN) != 1 or text.count(END) != 1:
        raise ValueError(f"{DOC} needs exactly one {BEGIN} ... {END} region")
    return text[:start] + render_table(registry) + text[end + len(END):]


def docs(root: Path, check_only: bool) -> int:
    path = root / DOC
    current = path.read_text(encoding="utf-8")
    rendered = render_doc(current)
    if rendered == current:
        return 0
    if check_only:
        print(f"{DOC} is stale; run python3 -I tools/sync/checks.py docs", file=sys.stderr)
        return 1
    path.write_text(rendered, encoding="utf-8")
    return 0


USAGE = "usage: sync check [--plan|--changed] [--json] [--base REV]..."


def main(argv: list[str], root: Path = ROOT) -> int:
    if argv[:1] == ["docs"]:
        rest = argv[1:]
        if rest not in ([], ["--check"]):
            raise SystemExit("usage: checks.py docs [--check]")
        return docs(root, bool(rest))
    mode, as_json, bases = "suite", False, []
    args = list(argv)
    while args:
        arg = args.pop(0)
        if arg in ("--plan", "--changed") and mode == "suite":
            mode = arg[2:]
        elif arg == "--json":
            as_json = True
        elif arg == "--base" and args:
            bases.append(args.pop(0))
        else:
            raise SystemExit(USAGE)
    if mode == "suite":
        if as_json or bases:
            raise SystemExit(USAGE)
        return run_suite(root)
    if mode == "plan":
        return show_plan(root, bases, as_json)
    return run_changed(root, bases, as_json)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
