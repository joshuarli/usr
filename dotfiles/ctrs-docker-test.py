#!/usr/bin/env python3
"""`docker` is ctrs on macOS and Linux: endpoint selection, help footer, and PATH order."""

from __future__ import annotations

import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
LAUNCHER = ROOT / "dotfiles/base/.local/bin/docker"
SH_CONFIG = ROOT / "dotfiles/base/.config/sh/config.sh"
ISH_CONFIG = ROOT / "dotfiles/base/.config/ish/config.ish"
ORBSTACK = "/Applications/OrbStack.app/Contents/MacOS/xbin"
SOCKETS = {
    "Darwin": "unix://{home}/.local/share/ctrs/run/docker.sock",
    "Linux": "unix:///run/ctrs/docker.sock",
}

FOOTER = """
docker here is ctrs, a custom Docker implementation, not Docker, Docker Desktop or OrbStack.
Known differences: https://github.com/joshuarli/ctrs/blob/main/docs/compatibility.md (engine)
and https://github.com/joshuarli/ctrs/blob/main/docs/client-compatibility.md (client).
Maintained by Joshua Li: https://github.com/joshuarli/ctrs
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""

STUB = """#!/bin/sh
printf '%s\\n' "${DOCKER_HOST-}" > "$CTRS_TEST_ENV"
printf '%s\\n' "${DOCKER_CONTEXT-}" > "$CTRS_TEST_CONTEXT"
printf '%s\\n' "$$" > "$CTRS_TEST_PID"
printf '%s\\n' "$@" > "$CTRS_TEST_ARGV"
case "${1-} ${2-}" in
    "client --help" | "client -h") printf '%s\\n' 'Usage:  docker [OPTIONS] COMMAND' ;;
esac
exit 0
"""


def ish_path(home: str) -> list[str]:
    """The PATH ish ends with: each `set PATH "..."` assigns, expanding $HOME and $PATH."""
    path = "/usr/bin:/bin"
    assignments = 0
    for line in ISH_CONFIG.read_text().splitlines():
        match = re.fullmatch(r'set PATH "(.*)"', line.strip())
        if not match:
            continue
        assignments += 1
        expanded = str(match.group(1))
        value = expanded.replace("$HOME", home).replace("$PATH", path)
        if "$" in value:
            raise AssertionError(f"unhandled expansion in {line}")
        path = value
    if not assignments:
        raise AssertionError(f"{ISH_CONFIG} sets no PATH")
    return path.split(":")


class DockerLauncherTests(unittest.TestCase):
    def setUp(self):
        scratch = ROOT / ".work/tmp"
        scratch.mkdir(parents=True, exist_ok=True)
        self.tmp = tempfile.TemporaryDirectory(dir=scratch, prefix="ctrs-docker.")
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name) / "home"
        self.bin = self.home / ".local/bin"
        self.bin.mkdir(parents=True)
        self.mock = Path(self.tmp.name) / "mock"
        self.mock.mkdir()
        self.stub = self.mock / "ctrs"
        self.stub.write_text(STUB)
        self.stub.chmod(0o755)
        self.ctrs = str(self.stub)
        self.platforms = ("Darwin", "Linux")
        for system in self.platforms:
            uname = self.mock / f"uname-{system}"
            uname.write_text(f"#!/bin/sh\nprintf '%s\\n' {system}\n")
            uname.chmod(0o755)
        self.launcher = self.bin / "docker"
        self.launcher.symlink_to(LAUNCHER)
        self.argv = Path(self.tmp.name) / "argv"
        self.envfile = Path(self.tmp.name) / "env"
        self.context = Path(self.tmp.name) / "context"
        self.pid = Path(self.tmp.name) / "pid"

    def env(self, platform="Darwin", path=None, ctrs=None, **extra):
        env = {
            "HOME": str(self.home),
            "PATH": path if path is not None else f"{self.mock}:/usr/bin:/bin",
            "CTRS_BIN": self.ctrs if ctrs is None else ctrs,
            "CTRS_TEST_ARGV": str(self.argv),
            "CTRS_TEST_ENV": str(self.envfile),
            "CTRS_TEST_CONTEXT": str(self.context),
            "CTRS_TEST_PID": str(self.pid),
        }
        env.update(extra)
        return env

    def run_sh(self, *args: str, platform="Darwin", **kwargs) -> tuple[int, str, str, int]:
        """Run the launcher and return (status, stdout, stderr, the process id it kept)."""
        for path in (self.argv, self.envfile, self.context, self.pid):
            path.write_text("")
        self.install_uname(platform)
        process = subprocess.Popen([str(self.launcher), *args], stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, text=True, env=self.env(platform, **kwargs))
        stdout, stderr = process.communicate(timeout=30)
        return int(process.returncode), stdout, stderr, int(process.pid)

    def install_uname(self, platform: str) -> None:
        uname = self.mock / "uname"
        uname.write_text(f"#!/bin/sh\nprintf '%s\\n' {platform}\n")
        uname.chmod(0o755)

    def argv_lines(self) -> list[str]:
        return self.argv.read_text().splitlines()

    def test_launcher_is_executable_in_the_base_layer(self):
        self.assertTrue(os.access(LAUNCHER, os.X_OK))
        self.assertEqual(self.launcher.resolve(), LAUNCHER)
        self.assertFalse((ROOT / "dotfiles/darwin/.local/bin/docker").exists())

    def test_default_endpoint_is_the_ctrs_engine_of_each_platform(self):
        for platform in self.platforms:
            for args in (["ps"], ["run", "--rm", "alpine", "echo", "hi"], []):
                with self.subTest(platform=platform, args=args):
                    status, stdout, stderr, pid = self.run_sh(*args, platform=platform)
                    self.assertEqual((status, stderr), (0, ""))
                    self.assertEqual(self.argv_lines(), ["client", *args])
                    self.assertEqual(self.envfile.read_text().strip(),
                                     SOCKETS[platform].format(home=self.home))
                    self.assertEqual(self.context.read_text().strip(), "")
                    self.assertEqual(self.pid.read_text().strip(), str(pid))
                    self.assertEqual(stdout, "")

    def test_existing_endpoint_variables_and_flags_win(self):
        cases = {
            "DOCKER_HOST": ({"DOCKER_HOST": "tcp://127.0.0.1:2375"}, ["ps"], "tcp://127.0.0.1:2375"),
            "DOCKER_CONTEXT": ({"DOCKER_CONTEXT": "orbstack"}, ["ps"], ""),
            "-H": ({}, ["-H", "unix:///tmp/other.sock", "ps"], ""),
            "-Hvalue": ({}, ["-Hunix:///tmp/other.sock", "ps"], ""),
            "--host": ({}, ["--host", "unix:///tmp/other.sock", "ps"], ""),
            "--host=": ({}, ["--host=unix:///tmp/other.sock", "ps"], ""),
            "--context": ({}, ["--context", "default", "ps"], ""),
            "--context=": ({}, ["--context=default", "ps"], ""),
            "-c": ({}, ["-c", "default", "ps"], ""),
            "after --config": ({}, ["--config", "/tmp/cfg", "-H", "unix:///tmp/other.sock", "ps"], ""),
        }
        for platform in self.platforms:
            for name, (extra, args, expected_host) in cases.items():
                with self.subTest(platform=platform, case=name):
                    status, _, stderr, _ = self.run_sh(*args, platform=platform, **extra)
                    self.assertEqual((status, stderr), (0, ""))
                    self.assertEqual(self.argv_lines(), ["client", *args])
                    self.assertEqual(self.envfile.read_text().strip(), expected_host)

    def test_command_arguments_never_select_an_endpoint_or_help(self):
        for platform in self.platforms:
            for args in (["run", "-h", "myhost", "alpine", "hostname"], ["run", "alpine", "echo", "-H", "--context=x"],
                         ["--config", "-H", "ps"], ["exec", "c", "ls", "--help"]):
                with self.subTest(platform=platform, args=args):
                    status, stdout, stderr, pid = self.run_sh(*args, platform=platform)
                    self.assertEqual((status, stdout, stderr), (0, "", ""))
                    self.assertEqual(self.argv_lines(), ["client", *args])
                    self.assertEqual(self.envfile.read_text().strip(),
                                     SOCKETS[platform].format(home=self.home))
                    self.assertEqual(self.pid.read_text().strip(), str(pid))

    def test_help_ends_with_the_owned_tool_footer(self):
        for platform in self.platforms:
            for flag in ("--help", "-h"):
                with self.subTest(platform=platform, flag=flag):
                    status, stdout, stderr, _ = self.run_sh(flag, platform=platform)
                    self.assertEqual((status, stderr), (0, ""))
                    self.assertEqual(self.argv_lines(), ["client", flag])
                    self.assertEqual(stdout, "Usage:  docker [OPTIONS] COMMAND\n" + FOOTER)
                    self.assertEqual(stdout.count("docker here is ctrs"), 1)

    def test_missing_ctrs_names_the_sync_command(self):
        for platform in self.platforms:
            with self.subTest(platform=platform):
                absent = str(self.mock / "absent")
                status, stdout, stderr, _ = self.run_sh("ps", platform=platform, ctrs=absent)
                self.assertEqual((status, stdout), (127, ""))
                self.assertIn("ctrs is not installed", stderr)
                self.assertIn("sh sync tools ctrs", stderr)

    def test_sh_config_puts_local_bin_before_devenv_and_orbstack(self):
        result = subprocess.run(["sh", "-c", f'. "{SH_CONFIG}"; printf "%s" "$PATH"'],
                                env={"HOME": str(self.home), "PATH": "/usr/bin:/bin"},
                                capture_output=True, text=True, check=True)
        path = result.stdout.split(":")
        local = str(self.bin)
        devenv = str(self.home / ".local/share/sentry-devenv/bin")
        self.assertIn(local, path)
        self.assertIn(devenv, path)
        self.assertIn(ORBSTACK, path)
        self.assertLess(path.index(local), path.index(devenv), path)
        self.assertLess(path.index(local), path.index(ORBSTACK), path)

    def test_ish_config_puts_local_bin_before_devenv_and_orbstack(self):
        path = ish_path(str(self.home))
        local = str(self.bin)
        devenv = str(self.home / ".local/share/sentry-devenv/bin")
        self.assertIn(local, path)
        self.assertIn(devenv, path)
        self.assertIn(ORBSTACK, path)
        self.assertLess(path.index(local), path.index(devenv), path)
        self.assertLess(path.index(local), path.index(ORBSTACK), path)


if __name__ == "__main__":
    unittest.main()
