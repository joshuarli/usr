#!/usr/bin/env python3
"""Shell shim conformance and overhead for the tool-call fast path (TFP-5).

check: every shim chain a harness reaches (the sh, bash and zsh shims in ~/.local/bin, and the
Alpine no-bash fallback) runs the same cases as a direct exec of the real shell it resolves to,
in a scratch HOME: argv and quoting, exit status, signals, cwd, exported environment, stdio bytes,
PATH and TTY behaviour.
bench: validated, interleaved timings of direct argv against the shim chain for common tool
workloads, serially and across 1/4/16/64 parallel lanes.
"""
from __future__ import annotations

import argparse
from collections.abc import Generator
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from dataclasses import dataclass, field
import json
import os
import pty
import random
import re
import resource
import select
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import time
from typing import Any

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
WORK = os.path.join(ROOT, ".work/hook-fastpath")
SHIM_SOURCES = {
    "sh": os.path.join(ROOT, "dotfiles/base/.local/bin/sh"),
    "bash": os.path.join(ROOT, "dotfiles/base/.local/bin/bash"),
    "zsh": os.path.join(ROOT, "dotfiles/darwin/.local/bin/zsh"),
}
CONFIG_SOURCE = os.path.join(ROOT, "dotfiles/base/.config/sh/config.sh")
SHELL_TIMEOUT = 30
UTILITIES = ("cat", "env", "sleep", "wc", "tr", "head", "yes", "tee", "tty", "printf", "dd", "echo", "true", "false", "sort")
CONFIG_NOISE = {"_", "SHLVL", "PWD", "OLDPWD"}
GATE_TIMEOUT = 30


class Invalid(Exception):
    pass


@dataclass(frozen=True)
class Failure:
    case: str
    reason: str


@dataclass
class Report:
    cases: int = 0
    failures: list[Failure] = field(default_factory=list)
    skipped: list[str] = field(default_factory=list)
    chains: list[str] = field(default_factory=list)
    elapsed_s: float = 0.0


@dataclass(frozen=True)
class Result:
    status: int
    out: bytes
    err: bytes


@dataclass(frozen=True)
class Chain:
    name: str
    shim: str
    real: str
    env: dict[str, str]
    prefix: tuple[str, ...] = ()
    fallback: bool = False


def utilities() -> dict[str, str]:
    found = {}
    for name in UTILITIES:
        path = shutil.which(name, path="/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin")
        if path:
            found[name] = os.path.realpath(path)
    return found


@contextmanager
def scratch(shims: dict[str, str] | None = None) -> Generator["Fixture", None, None]:
    os.makedirs(WORK, exist_ok=True)
    root = tempfile.mkdtemp(prefix="shell-", dir=WORK)
    try:
        yield Fixture(root, shims or SHIM_SOURCES)
    finally:
        shutil.rmtree(root, ignore_errors=True)


class Fixture:
    def __init__(self, root: str, shims: dict[str, str]):
        self.root = root
        self.effects: dict[tuple[str, tuple[tuple[str, str], ...]], dict[str, str]] = {}
        self.home = os.path.join(root, "home dir")
        self.bin = os.path.join(self.home, ".local/bin")
        self.work = os.path.join(root, "work dir")
        self.tools = os.path.join(root, "tools")
        self.repo = os.path.join(root, "repo")
        self.alpine_home = os.path.join(root, "alpine")
        for path in (self.bin, self.work, self.tools, os.path.join(self.home, ".config/sh")):
            os.makedirs(path)
        for name, source in shims.items():
            if os.path.exists(source):
                os.symlink(source, os.path.join(self.bin, name))
        os.symlink(CONFIG_SOURCE, os.path.join(self.home, ".config/sh/config.sh"))
        for name, target in utilities().items():
            os.symlink(target, os.path.join(self.tools, name))
        self.base_env = {
            "HOME": self.home,
            "PATH": os.pathsep.join((self.bin, "/usr/bin", "/bin", self.tools)),
            "TMPDIR": os.environ.get("TMPDIR", "/tmp"),
            "LC_ALL": "C",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_NOSYSTEM": "1",
        }
        self._alpine()

    def _alpine(self) -> None:
        bin_dir = os.path.join(self.alpine_home, ".local/bin")
        config_dir = os.path.join(self.alpine_home, ".config/sh")
        os.makedirs(bin_dir)
        os.makedirs(config_dir)
        with open(CONFIG_SOURCE, encoding="utf-8") as handle:
            text = handle.read()
        with open(os.path.join(config_dir, "config.sh"), "w", encoding="utf-8") as handle:
            handle.write(text.replace("/opt/homebrew/bin", "/nonexistent/brew-bin"))
        source = os.path.join(self.bin, "bash")
        if os.path.islink(source):
            os.symlink(os.readlink(source), os.path.join(bin_dir, "bash"))

    def tool_repo(self) -> None:
        if os.path.isdir(self.repo):
            return
        os.makedirs(os.path.join(self.repo, "src/deep"))
        for index in range(120):
            directory = "src/deep" if index % 3 == 0 else "src"
            with open(os.path.join(self.repo, directory, f"file{index}.txt"), "w", encoding="utf-8") as handle:
                handle.write(f"line {index}\nneedle {index % 7}\nend\n")
        git = shutil.which("git", path="/usr/bin:/bin:/opt/homebrew/bin") or "git"
        env = {**self.base_env, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.invalid",
               "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.invalid"}
        for argv in ((git, "init", "-q", "-b", "main"), (git, "add", "."), (git, "commit", "-q", "-m", "fixture")):
            subprocess.run(argv, cwd=self.repo, env=env, check=True, capture_output=True, timeout=SHELL_TIMEOUT)
        with open(os.path.join(self.repo, "src/file1.txt"), "a", encoding="utf-8") as handle:
            handle.write("changed\n")

    def link_tool(self, name: str) -> str | None:
        path = shutil.which(name, path=os.environ.get("PATH", ""))
        if path is None:
            return None
        target = os.path.realpath(path)
        link = os.path.join(self.tools, name)
        if not os.path.lexists(link):
            os.symlink(target, link)
        return target


def run(argv: list[str], env: dict[str, str], cwd: str, stdin: bytes | None = b"", timeout: float = SHELL_TIMEOUT,
        ignore: tuple[int, ...] = ()) -> Result:
    def prepare() -> None:
        for number in ignore:
            signal.signal(number, signal.SIG_IGN)

    process = subprocess.Popen(argv, env=env, cwd=cwd, stdin=subprocess.DEVNULL if stdin is None else subprocess.PIPE,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, preexec_fn=prepare if ignore else None)
    try:
        out, err = process.communicate(stdin or None, timeout=timeout)
    except subprocess.TimeoutExpired as error:
        process.kill()
        process.communicate()
        raise Invalid(f"timed out: {argv}") from error
    return Result(process.returncode, out, err)


def run_pty(argv: list[str], env: dict[str, str], cwd: str) -> Result:
    master, slave = pty.openpty()
    try:
        process = subprocess.Popen(argv, env=env, cwd=cwd, stdin=slave, stdout=slave, stderr=slave, start_new_session=True)
    finally:
        os.close(slave)
    chunks = []
    deadline = time.monotonic() + SHELL_TIMEOUT
    try:
        while time.monotonic() < deadline:
            ready, _, _ = select.select([master], [], [], 0.2)
            if ready:
                try:
                    data = os.read(master, 65536)
                except OSError:
                    break
                if not data:
                    break
                chunks.append(data)
            elif process.poll() is not None:
                break
        process.wait(timeout=SHELL_TIMEOUT)
    finally:
        os.close(master)
        if process.poll() is None:
            process.kill()
            process.wait()
    out = b"".join(chunks)
    return Result(process.returncode, re.sub(rb"/dev/tty[a-z0-9]+", b"/dev/tty", out), b"")


def run_signalled(argv: list[str], env: dict[str, str], cwd: str, number: int) -> Result:
    process = subprocess.Popen(argv, env=env, cwd=cwd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, start_new_session=True)
    try:
        assert process.stdout is not None
        if process.stdout.readline() != b"ready\n":
            raise Invalid(f"shell never reported ready: {argv}")
        os.kill(process.pid, number)
        try:
            process.wait(timeout=SHELL_TIMEOUT)
        except subprocess.TimeoutExpired as error:
            raise Invalid(f"shell ignored signal {number}: {argv}") from error
        out = process.stdout.read()
        err = process.stderr.read() if process.stderr else b""
        return Result(process.returncode, out, err)
    finally:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        process.wait()
        for stream in (process.stdout, process.stderr):
            if stream:
                stream.close()


def config_effects(fixture: Fixture, env: dict[str, str], home: str) -> dict[str, str]:
    key = (home, tuple(sorted(env.items())))
    if key not in fixture.effects:
        fixture.effects[key] = probe_config(fixture, env, home)
    return fixture.effects[key]


def probe_config(fixture: Fixture, env: dict[str, str], home: str) -> dict[str, str]:
    probe = subprocess.run(
        ["/bin/sh", "-c", '. "$HOME/.config/sh/config.sh" 2>/dev/null; exec /usr/bin/env -0'],
        env={**env, "HOME": home}, cwd=fixture.work, capture_output=True, timeout=SHELL_TIMEOUT, check=True)
    after = parse_env(probe.stdout)
    effects = {key: value for key, value in after.items() if key not in CONFIG_NOISE and env.get(key) != value}
    return effects


def parse_env(blob: bytes) -> dict[str, str]:
    result = {}
    for entry in blob.split(b"\0"):
        if b"=" in entry:
            key, _, value = entry.partition(b"=")
            result[key.decode("utf-8", "surrogateescape")] = value.decode("utf-8", "surrogateescape")
    return result


def post_config_path(fixture: Fixture, env: dict[str, str], home: str) -> str:
    return config_effects(fixture, env, home).get("PATH", env.get("PATH", ""))


def resolve_real(name: str, path: str, home: str, self_dir: str) -> str | None:
    for directory in (path or "/usr/bin:/bin").split(":"):
        directory = directory or "."
        candidate = os.path.join(directory, name)
        if candidate.startswith(home + "/.local/bin/") or candidate.startswith(self_dir + "/"):
            continue
        if os.access(candidate, os.X_OK) and not os.path.isdir(candidate):
            return candidate
    return None


def build_chains(fixture: Fixture) -> tuple[list[Chain], list[str]]:
    chains: list[Chain] = []
    skipped: list[str] = []
    for name in ("sh", "bash", "zsh"):
        shim = os.path.join(fixture.bin, name)
        if not os.path.exists(shim):
            skipped.append(f"{name}: shim source absent")
            continue
        path = post_config_path(fixture, fixture.base_env, fixture.home)
        real = resolve_real(name, path, fixture.home, fixture.bin)
        if real is None:
            skipped.append(f"{name}: no real shell on PATH")
            continue
        env = dict(fixture.base_env)
        prefix: tuple[str, ...] = ()
        if name == "zsh":
            env["CLAUDECODE"] = "1"
            prefix = ("-o", "SH_WORD_SPLIT")
        chains.append(Chain(name, shim, real, env, prefix))
    bash_shim = os.path.join(fixture.alpine_home, ".local/bin/bash")
    if os.path.islink(bash_shim) and os.path.exists("/bin/sh"):
        alpine_env = {**fixture.base_env, "HOME": fixture.alpine_home,
                      "PATH": os.pathsep.join((os.path.join(fixture.alpine_home, ".local/bin"), fixture.tools))}
        path = post_config_path(fixture, alpine_env, fixture.alpine_home)
        if resolve_real("bash", path, fixture.alpine_home, os.path.dirname(bash_shim)) is None:
            chains.append(Chain("bash-no-bash", bash_shim, "/bin/sh", alpine_env, fallback=True))
        else:
            skipped.append("bash-no-bash: a bash is reachable from the emulated PATH")
    else:
        skipped.append("bash-no-bash: shim or /bin/sh absent")
    return chains, skipped


def rewrite_alpine(flags: tuple[str, ...]) -> tuple[str, ...]:
    result = []
    rewriting = True
    for arg in flags:
        if rewriting:
            if arg in ("-l", "--login"):
                continue
            if arg in ("-lc", "-cl"):
                arg = "-c"
                rewriting = False
            elif arg == "-c":
                rewriting = False
        result.append(arg)
    return tuple(result)


@dataclass(frozen=True)
class Case:
    name: str
    script: str
    args: tuple[str, ...] = ()
    stdin: bytes | None = b""
    env: dict[str, str] = field(default_factory=dict)
    unset: tuple[str, ...] = ()
    cwd: str | None = None
    mode: str = "pipe"
    signal: int = 0
    ignore: tuple[int, ...] = ()
    flavors: tuple[tuple[str, ...], ...] = (("-c",), ("-lc",))
    chains: tuple[str, ...] = ()
    expect_status: int | None = None
    mask_pids: bool = False


STDIN_BLOB = bytes(range(256)) * 4096
ENV_PROBE = "exec /usr/bin/env -0"


def case_list(fixture: Fixture) -> list[Case]:
    odd = ("a b", "", "$HOME", "*", "-n", "--", "'q'", '"dq"', "multi\nline", "ünï", "\\", "-", "~", "a;b", "&", "$(echo no)", "`echo no`")
    cases = [
        Case("argv-quoting", "printf '<%s>' \"$@\"; printf '\\n%s\\n' \"$0\"; printf '%s' \"$#\"", ("name", *odd)),
        Case("argv-no-args", "printf '%s|%s' \"$0\" \"$#\"", ("only-name",)),
        Case("argv-dash-leading-script", "echo ok", ("-x", "--version")),
        Case("argv-long-script", "printf '%s' \"$1\" | wc -c | tr -d ' '", ("n", "x" * 100000)),
        Case("argv-multiline-script", "echo one\necho 'two  spaces'\n  echo \"$1\"\n", ("n", "three")),
        Case("wordsplit", "v='a b  c'; for x in $v; do printf '<%s>' \"$x\"; done; echo", ()),
        Case("shell-identity", 'printf "%s|%s|%s" "${BASH_VERSION-}" "${ZSH_VERSION-}" "$0"', ("n",)),
        Case("stdout-only-no-newline", "printf 'no newline'"),
        Case("exit-0", "exit 0", expect_status=0),
        Case("exit-1", "exit 1", expect_status=1),
        Case("exit-2", "exit 2", expect_status=2),
        Case("exit-42", "exit 42", expect_status=42),
        Case("exit-126", "exit 126", expect_status=126),
        Case("exit-255", "exit 255", expect_status=255),
        Case("exit-last-command", "/usr/bin/false", expect_status=1),
        Case("exit-not-found", "no_such_command_for_shell_check", expect_status=127),
        Case("exit-not-executable", ": > \"$1\"; ./\"$1\"", ("n", "not-executable-file"), expect_status=126),
        Case("exit-syntax-error", "if then", ),
        Case("exit-subshell-chain", "(exit 3) || exit $(( $? + 1 ))", expect_status=4),
        Case("signal-self-term", "kill -TERM $$"),
        Case("signal-self-kill", "kill -KILL $$"),
        Case("signal-self-hup", "kill -HUP $$"),
        Case("signal-child-exit", "sh -c 'kill -9 $$'; echo \"$?\"", mask_pids=True),
        Case("signal-trap", "trap 'echo got-term; exit 7' TERM; echo ready; sleep 5 >/dev/null 2>&1 & wait $!", mode="signal", signal=signal.SIGTERM),
        Case("signal-ignored-inherited", "kill -HUP $$; echo survived", ignore=(signal.SIGHUP,)),
        Case("cwd", "pwd -P; pwd; cd / && pwd; echo \"${PWD}\"", cwd=fixture.work),
        Case("cwd-relative-file", "echo data > rel.txt; cat rel.txt; rm rel.txt", cwd=fixture.work),
        Case("env-exported", ENV_PROBE, env={"USR_T_SPACE": "with space", "USR_T_EMPTY": "", "USR_T_UNI": "ünï",
                                              "USR_T_NL": "a\nb", "USR_T_EQ": "a=b=c", "USR_T_QUOTE": "'\"$`\\"}),
        Case("env-not-exported", "unset USR_T_LOCAL; USR_T_LOCAL=1; /usr/bin/env | grep -c USR_T_LOCAL; true"),
        Case("env-overridden-by-config", ENV_PROBE, env={"EDITOR": "keep-me", "PAGER": "keep-me", "XDG_CACHE_HOME": "/keep"}),
        Case("env-caller-unset-home-vars", ENV_PROBE, unset=("TMPDIR", "LC_ALL")),
        Case("env-export-in-script", "export USR_T_CHILD=1; /usr/bin/env | grep USR_T_CHILD"),
        Case("stdin-binary", "cat", stdin=STDIN_BLOB),
        Case("stdin-devnull", "cat; echo \"$?\"", stdin=None),
        Case("stdin-read-line", "read line; printf 'got:%s\\n' \"$line\"; cat", stdin=b"first\nsecond\nthird\n"),
        Case("stdout-stderr-bytes", "printf 'out\\001\\377\\000x'; printf 'err\\377\\000y' >&2"),
        Case("stdout-stderr-large", "yes abc | head -c 300000; yes err | head -c 300000 >&2"),
        Case("stdout-closed-early", "yes | head -c 5"),
        Case("path-passthrough", "printf '%s\\n' \"$PATH\"", env={"PATH": "/usr/bin:/bin"}),
        Case("path-pinned-first", "printf '%s\\n' \"$PATH\"", env={"PATH": "/opt/homebrew/bin:/usr/bin:/bin"}),
        Case("path-duplicates-and-empty", "printf '%s\\n' \"$PATH\"", env={"PATH": "/usr/bin::/bin:/usr/bin:"}),
        Case("path-resolution", "command -v cat env; type cat >/dev/null && echo found"),
        Case("path-shim-dirs-excluded", "command -v " + "sh bash zsh 2>/dev/null | grep -c '/home dir/.local/bin' || true"),
        Case("tty-all", "for fd in 0 1 2; do if [ -t $fd ]; then echo tty$fd; else echo notty$fd; fi; done; tty", mode="pty"),
        Case("tty-stdin-only", "for fd in 0 1 2; do if [ -t $fd ]; then echo tty$fd; else echo notty$fd; fi; done", stdin=b""),
    ]
    return cases


def case_env(chain: Chain, case: Case) -> dict[str, str]:
    env = dict(chain.env)
    env.update(case.env)
    for key in case.unset:
        env.pop(key, None)
    return env


def direct_env(fixture: Fixture, chain: Chain, env: dict[str, str]) -> dict[str, str]:
    home = os.path.dirname(os.path.dirname(os.path.dirname(chain.shim)))
    effects = config_effects(fixture, env, home)
    return {**env, **effects}


def direct_argv(chain: Chain, flags: tuple[str, ...], case: Case) -> list[str]:
    if chain.fallback:
        flags = rewrite_alpine(flags)
    return [chain.real, *chain.prefix, *flags, case.script, *case.args]


def execute(case: Case, argv: list[str], env: dict[str, str], cwd: str) -> Result:
    if case.mode == "pty":
        return run_pty(argv, env, cwd)
    if case.mode == "signal":
        return run_signalled(argv, env, cwd, case.signal)
    return run(argv, env, cwd, case.stdin, ignore=case.ignore)


def differ(direct: Result, shim: Result) -> str | None:
    parts = []
    if direct.status != shim.status:
        parts.append(f"status direct={direct.status} shim={shim.status}")
    if direct.out != shim.out:
        parts.append(f"stdout direct={direct.out[:120]!r}({len(direct.out)}) shim={shim.out[:120]!r}({len(shim.out)})")
    if direct.err != shim.err:
        parts.append(f"stderr direct={direct.err[:200]!r}({len(direct.err)}) shim={shim.err[:200]!r}({len(shim.err)})")
    return "; ".join(parts) or None


def normalise(case: Case, result: Result) -> Result:
    out, err = result.out, result.err
    if case.script == ENV_PROBE:
        kept = sorted(entry for entry in out.split(b"\0") if entry and entry.partition(b"=")[0] not in (b"_", b"SHLVL"))
        out = b"\0".join(kept)
    if case.mask_pids:
        err = re.sub(rb"\b\d{2,8}\b", b"PID", err)
    return Result(result.status, out, err)


def check_case(fixture: Fixture, chain: Chain, case: Case, flags: tuple[str, ...], report: Report) -> None:
    label = f"{chain.name} {' '.join(flags)} {case.name}"
    cwd = case.cwd or fixture.work
    env = case_env(chain, case)
    reference_env = direct_env(fixture, chain, env)
    reference_env.pop("_", None)
    reference = direct_argv(chain, flags, case)
    report.cases += 1
    try:
        direct = normalise(case, execute(case, reference, reference_env, cwd))
        shim = normalise(case, execute(case, [chain.shim, *flags, case.script, *case.args], env, cwd))
        reason = differ(direct, shim)
        if reason and differ(direct, normalise(case, execute(case, reference, reference_env, cwd))):
            reason = "reference is not deterministic: " + reason
    except Invalid as error:
        report.failures.append(Failure(label, str(error)))
        return
    if reason:
        report.failures.append(Failure(label, reason))
    elif case.expect_status is not None and direct.status != case.expect_status:
        report.failures.append(Failure(label, f"expected status {case.expect_status}, got {direct.status}"))


def check_fallback_cases(fixture: Fixture, chain: Chain, report: Report) -> None:
    for flags in (("-c",), ("-lc",), ("-cl",), ("-l", "-c"), ("--login", "-c")):
        for case in (case_list(fixture)[0], case_list(fixture)[5]):
            check_case(fixture, chain, case, flags, report)
    env = chain.env
    script = os.path.join(fixture.work, "script.sh")
    with open(script, "w", encoding="utf-8") as handle:
        handle.write("echo hi\n")
    report.cases += 1
    result = run([chain.shim, script], env, fixture.work)
    if result.status != 127 or b"no system shell found" not in result.err or result.out:
        report.failures.append(Failure(f"{chain.name} script-without-c", f"expected 127 and a diagnostic, got {result}"))
    report.cases += 1
    result = run([chain.shim], env, fixture.work)
    if result.status != 127:
        report.failures.append(Failure(f"{chain.name} no-args", f"expected 127, got {result.status}"))


def check_missing_config(fixture: Fixture, chain: Chain, report: Report) -> None:
    env = {**chain.env, "XDG_CONFIG_HOME": os.path.join(fixture.root, "nowhere")}
    report.cases += 1
    direct = run([chain.real, *chain.prefix, "-c", "printf '<%s>' \"$@\"", "n", "a b"], env, fixture.work)
    shim = run([chain.shim, "-c", "printf '<%s>' \"$@\"", "n", "a b"], env, fixture.work)
    if shim.status != direct.status or shim.out != direct.out:
        report.failures.append(Failure(f"{chain.name} missing-config", differ(direct, shim) or "differs"))
    if b"not readable, continuing" not in shim.err:
        report.failures.append(Failure(f"{chain.name} missing-config-diagnostic", f"stderr {shim.err!r}"))


def run_check(shims: dict[str, str] | None = None, only: tuple[str, ...] = ()) -> Report:
    started = time.monotonic()
    report = Report()
    with scratch(shims) as fixture:
        chains, report.skipped = build_chains(fixture)
        chains = [chain for chain in chains if not only or chain.name in only]
        report.chains = [chain.name for chain in chains]
        if not chains:
            raise Invalid("no shim chain is available to check")
        cases = case_list(fixture)
        for chain in chains:
            for case in cases:
                for flags in case.flavors:
                    if flags != ("-c",) and chain.fallback:
                        continue
                    if case.mode != "pipe" and flags != ("-c",):
                        continue
                    check_case(fixture, chain, case, flags, report)
            check_missing_config(fixture, chain, report)
            if chain.fallback:
                check_fallback_cases(fixture, chain, report)
    report.elapsed_s = round(time.monotonic() - started, 1)
    return report


def percentile(values: list[float], fraction: float) -> float:
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(fraction * len(ordered)))]


@dataclass(frozen=True)
class Workload:
    name: str
    script: str
    cwd: str
    expect_status: int
    needs: tuple[str, ...] = ()


def workloads(fixture: Fixture) -> tuple[list[Workload], list[str]]:
    fixture.tool_repo()
    notes = []
    for tool in ("git", "rg", "fd"):
        if fixture.link_tool(tool) is None:
            notes.append(f"{tool}: not installed, workload skipped")
    available = set(os.listdir(fixture.tools))
    items = [
        Workload("external", "/bin/echo ok", fixture.work, 0),
        Workload("builtin", "printf '%s\\n' ok", fixture.work, 0),
        Workload("git", "git status --porcelain", fixture.repo, 0, ("git",)),
        Workload("rg", "rg --sort path -n --no-heading 'needle 3' src", fixture.repo, 0, ("rg",)),
        Workload("fd", "fd -j 1 -t f 'file1[0-9]\\.txt' src", fixture.repo, 0, ("fd",)),
        Workload("file", "printf 'hello\\n' > f.txt; cat f.txt; rm f.txt", fixture.work, 0),
        Workload("failing", "/usr/bin/false", fixture.work, 1),
        Workload("pipeline", "printf 'a\\nb\\nc\\n' | wc -l | tr -d ' '", fixture.work, 0),
    ]
    return [item for item in items if all(need in available for need in item.needs)], notes


@dataclass(frozen=True)
class Arm:
    workload: Workload
    chain: Chain
    flags: tuple[str, ...]
    via_shim: bool

    @property
    def name(self) -> str:
        flag = "".join(self.flags).lstrip("-")
        kind = "shim" if self.via_shim else "direct"
        return f"{self.workload.name}:{self.chain.name}-{flag}:{kind}"

    def argv(self, script: str | None = None) -> list[str]:
        script = self.workload.script if script is None else script
        if self.via_shim:
            return [self.chain.shim, *self.flags, script]
        return [self.chain.real, *self.chain.prefix, *self.flags, script]


def sample(argv: list[str], env: dict[str, str], cwd: str) -> tuple[Result, float]:
    began = time.perf_counter_ns()
    done = subprocess.run(argv, env=env, cwd=cwd, stdin=subprocess.DEVNULL, capture_output=True, timeout=SHELL_TIMEOUT)
    elapsed = (time.perf_counter_ns() - began) / 1e6
    return Result(done.returncode, done.stdout, done.stderr), elapsed


def cpu_seconds() -> float:
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return usage.ru_utime + usage.ru_stime


def gate(*flags: str) -> int | None:
    tool = shutil.which("perf-gate-ready") or os.path.join(ROOT, "dotfiles/base/.local/bin/perf-gate-ready")
    try:
        return subprocess.run([tool, *flags], capture_output=True, timeout=GATE_TIMEOUT).returncode
    except (OSError, subprocess.SubprocessError):
        return None


def build_arms(fixture: Fixture, chains: list[Chain], items: list[Workload]) -> list[Arm]:
    arms = []
    for item in items:
        for chain in chains:
            if chain.fallback:
                continue
            flag_sets = [("-c",)]
            if chain.name == "zsh":
                flag_sets.append(("-lc",))
            for flags in flag_sets:
                for via_shim in (False, True):
                    arms.append(Arm(item, chain, flags, via_shim))
    return arms


def summarise(samples: list[float]) -> dict[str, float]:
    return {"n": len(samples), "p50": round(statistics.median(samples), 3), "p95": round(percentile(samples, 0.95), 3),
            "p99": round(percentile(samples, 0.99), 3), "min": round(min(samples), 3), "mean": round(statistics.fmean(samples), 3)}


def run_bench(rounds: int, per_round: int, seed: int, lane_rounds: int, only: tuple[str, ...]) -> dict[str, Any]:
    before = gate()
    random_state = random.Random(seed)
    with scratch() as fixture:
        chains, skipped = build_chains(fixture)
        items, notes = workloads(fixture)
        arms = build_arms(fixture, chains, items)
        if only:
            arms = [arm for arm in arms if any(token in arm.name for token in only)]
        expected: dict[str, tuple[int, bytes]] = {}
        for arm in arms:
            if not arm.via_shim and arm.workload.name not in expected:
                result, _ = sample(arm.argv(), arm.chain.env, arm.workload.cwd)
                expected[arm.workload.name] = (result.status, result.out)
        for arm in arms:
            if arm.workload.expect_status != expected[arm.workload.name][0] and not arm.via_shim:
                raise Invalid(f"{arm.name}: reference returned {expected[arm.workload.name][0]}, wanted {arm.workload.expect_status}")
        times: dict[str, list[float]] = {arm.name: [] for arm in arms}
        by_round: dict[str, list[list[float]]] = {arm.name: [] for arm in arms}
        cpu: dict[str, float] = {arm.name: 0.0 for arm in arms}
        for _ in range(2):
            for arm in arms:
                sample(arm.argv(), arm.chain.env, arm.workload.cwd)
        for _ in range(rounds):
            for arm in arms:
                by_round[arm.name].append([])
            order = [(arm, index) for arm in arms for index in range(per_round)]
            random_state.shuffle(order)
            for arm, _index in order:
                started_cpu = cpu_seconds()
                result, elapsed = sample(arm.argv(), arm.chain.env, arm.workload.cwd)
                cpu[arm.name] += cpu_seconds() - started_cpu
                if (result.status, result.out) != expected[arm.workload.name] or (result.err and arm.workload.expect_status == 0):
                    raise Invalid(f"{arm.name}: invalid sample {result}")
                times[arm.name].append(elapsed)
                by_round[arm.name][-1].append(elapsed)
        arm_report = {}
        for arm in arms:
            record = summarise(times[arm.name])
            record["cpu_ms_per_call"] = round(cpu[arm.name] * 1000 / len(times[arm.name]), 3)
            arm_report[arm.name] = record
        floor = []
        for _ in range(rounds * per_round):
            _, elapsed = sample(["/usr/bin/true"], fixture.base_env, fixture.work)
            floor.append(elapsed)
        overhead = overhead_table(arms, by_round)
        lanes = lane_bench(fixture, chains, lane_rounds, random_state)
    after = gate("-1")
    return {
        "host": {"cpus": os.cpu_count(), "perf_gate_before": before, "perf_gate_after": after,
                 "quiet": before == 0 and after == 0},
        "config": {"rounds": rounds, "per_round": per_round, "samples_per_arm": rounds * per_round, "seed": seed,
                   "lane_rounds": lane_rounds},
        "chains": [chain.name for chain in chains], "skipped": skipped + notes,
        "spawn_floor_ms": summarise(floor), "arms": arm_report, "overhead": overhead, "lanes": lanes,
    }


def overhead_table(arms: list[Arm], by_round: dict[str, list[list[float]]]) -> list[dict[str, Any]]:
    rows = []
    seen = set()
    for arm in arms:
        if arm.via_shim:
            continue
        shim = Arm(arm.workload, arm.chain, arm.flags, True)
        if shim.name not in by_round or arm.name in seen:
            continue
        seen.add(arm.name)
        direct_rounds = by_round[arm.name]
        shim_rounds = by_round[shim.name]
        diffs = [statistics.median(s) - statistics.median(d) for d, s in zip(direct_rounds, shim_rounds)]
        direct_all = [value for chunk in direct_rounds for value in chunk]
        shim_all = [value for chunk in shim_rounds for value in chunk]
        rows.append({
            "workload": arm.workload.name, "chain": f"{arm.chain.name}{''.join(arm.flags)}",
            "direct_p50_ms": round(statistics.median(direct_all), 3), "shim_p50_ms": round(statistics.median(shim_all), 3),
            "overhead_ms": round(statistics.median(shim_all) - statistics.median(direct_all), 3),
            "overhead_pct": round(100 * (statistics.median(shim_all) / statistics.median(direct_all) - 1), 1),
            "round_overhead_ms": [round(value, 2) for value in diffs],
            "rounds_shim_slower": sum(1 for value in diffs if value > 0), "rounds": len(diffs),
        })
    return rows


@dataclass
class LaneCell:
    latency: list[float] = field(default_factory=list)
    throughput: list[float] = field(default_factory=list)
    calls: int = 0


def lane_bench(fixture: Fixture, chains: list[Chain], rounds: int, random_state: random.Random) -> list[dict[str, Any]]:
    cells = []
    for chain in chains:
        if chain.fallback:
            continue
        for lanes in (1, 4, 16, 64):
            for via_shim in (False, True):
                cells.append((chain, lanes, via_shim))
    collected = {(chain.name, lanes, via_shim): LaneCell() for chain, lanes, via_shim in cells}
    for _ in range(rounds):
        order = list(cells)
        random_state.shuffle(order)
        for chain, lanes, via_shim in order:
            calls = max(48, lanes * 4)
            arm = Arm(Workload("external", "/bin/echo ok", fixture.work, 0), chain, ("-c",), via_shim)
            latencies: list[float] = []

            def one(_: int, arm: Arm = arm) -> float:
                result, elapsed = sample(arm.argv(), arm.chain.env, fixture.work)
                if (result.status, result.out) != (0, b"ok\n") or result.err:
                    raise Invalid(f"{arm.name}: invalid lane sample {result}")
                return elapsed

            began = time.perf_counter()
            with ThreadPoolExecutor(max_workers=lanes) as pool:
                latencies = list(pool.map(one, range(calls)))
            wall = time.perf_counter() - began
            record = collected[(chain.name, lanes, via_shim)]
            record.latency.extend(latencies)
            record.throughput.append(calls / wall)
            record.calls += calls
    rows = []
    for (chain_name, lanes, via_shim), record in collected.items():
        summary = summarise(record.latency)
        rows.append({"chain": chain_name, "lanes": lanes, "arm": "shim" if via_shim else "direct",
                     "calls": record.calls, "calls_per_s": round(statistics.median(record.throughput), 1),
                     "latency_p50_ms": summary["p50"], "latency_p95_ms": summary["p95"], "latency_p99_ms": summary["p99"]})
    return rows


def render(report: dict[str, Any]) -> str:
    host = report["host"]
    lines = [f"perf-gate-ready before={host['perf_gate_before']} after={host['perf_gate_after']} quiet={host['quiet']}",
             f"samples per arm {report['config']['samples_per_arm']} ({report['config']['rounds']} rounds x {report['config']['per_round']}); "
             f"spawn floor p50 {report['spawn_floor_ms']['p50']} ms (/usr/bin/true, no shell)"]
    lines.append(f"{'workload':10} {'chain':8} {'direct p50':>10} {'shim p50':>9} {'overhead':>9} {'pct':>6}  slower-rounds")
    for row in report["overhead"]:
        lines.append(f"{row['workload']:10} {row['chain']:8} {row['direct_p50_ms']:10.2f} {row['shim_p50_ms']:9.2f} "
                     f"{row['overhead_ms']:9.2f} {row['overhead_pct']:5.1f}%  {row['rounds_shim_slower']}/{row['rounds']}")
    lines.append(f"{'chain':8} {'lanes':>5} {'arm':6} {'calls/s':>8} {'p50':>8} {'p95':>8} {'p99':>8}")
    for row in report["lanes"]:
        lines.append(f"{row['chain']:8} {row['lanes']:5d} {row['arm']:6} {row['calls_per_s']:8.1f} "
                     f"{row['latency_p50_ms']:8.1f} {row['latency_p95_ms']:8.1f} {row['latency_p99_ms']:8.1f}")
    for note in report["skipped"]:
        lines.append(f"skipped: {note}")
    return "\n".join(lines)


def main_check() -> int:
    try:
        report = run_check()
    except Invalid as error:
        print(f"check: {error}", file=sys.stderr)
        return 1
    print(json.dumps({"mode": "shell", "chains": report.chains, "cases": report.cases, "skipped": report.skipped,
                      "failures": [{"case": f.case, "reason": f.reason} for f in report.failures], "elapsed_s": report.elapsed_s}, indent=2))
    for failure in report.failures:
        print(f"FAIL {failure.case}: {failure.reason}", file=sys.stderr)
    print(f"shell: {report.cases} runs over {', '.join(report.chains)}, {len(report.failures)} failures, {report.elapsed_s} s",
          file=sys.stderr)
    return 1 if report.failures else 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="shell.py", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("check", help="shim conformance against a direct exec of the real shell; exit 1 on any mismatch")
    bench = commands.add_parser("bench", help="validated direct-vs-shim timings; JSON on stdout, table on stderr")
    bench.add_argument("--rounds", type=int, default=8, help="interleaved rounds (default: 8)")
    bench.add_argument("--per-round", type=int, default=10, help="samples per arm per round (default: 10)")
    bench.add_argument("--lane-rounds", type=int, default=3, help="repetitions of each parallel-lane cell (default: 3)")
    bench.add_argument("--seed", type=int, default=1)
    bench.add_argument("--only", default="", help="comma-separated substrings of arm names")
    options = parser.parse_args(argv)
    if options.command == "check":
        return main_check()
    if min(options.rounds, options.per_round, options.lane_rounds) < 1:
        parser.error("--rounds, --per-round and --lane-rounds must be at least 1")
    only = tuple(token for token in options.only.split(",") if token)
    try:
        report = run_bench(options.rounds, options.per_round, options.seed, options.lane_rounds, only)
    except (Invalid, subprocess.SubprocessError, OSError) as error:
        print(f"bench: {error}", file=sys.stderr)
        return 1
    print(json.dumps(report, indent=2))
    print(render(report), file=sys.stderr)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("shell: interrupted; scratch removed, nothing saved", file=sys.stderr)
        signal.signal(signal.SIGINT, signal.SIG_DFL)
        os.kill(os.getpid(), signal.SIGINT)
