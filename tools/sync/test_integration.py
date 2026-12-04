"""Exercise the public shell facade with disposable homes and fake leaf installers."""

from __future__ import annotations

import os
import sys
import time
from pathlib import Path
import json
import shutil
import subprocess
import tempfile
import unittest

SOURCE = Path(__file__).resolve().parent
sys.path.insert(0, str(SOURCE))
SYNC = SOURCE.parents[1] / "sync"


class SyncIntegrationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        for relative in ("tools/sync", "dotfiles/base", "dotfiles/linux", "bin", "home"):
            (self.root / relative).mkdir(parents=True, exist_ok=True)
        for name in ("main.py", "uninstall.py", "ownership.py", "links.py", "link_plan.py", "link_apply.py", "link_recovery.py", "pi_extensions.py", "report.py", "auth.py", "pi_auth.py", "harnesses.py"):
            shutil.copy2(SOURCE / name, self.root / "tools/sync" / name)
        shutil.copy2(SOURCE.parents[1] / "harnesses.json", self.root / "harnesses.json")
        switches = json.loads((self.root / "harnesses.json").read_text())
        (self.root / "harnesses.json").write_text(json.dumps(dict.fromkeys(switches, True)))
        shutil.copy2(SYNC, self.root / "sync")
        (self.root / "bootstrap").mkdir()
        self._script("bootstrap/buildlib-run", f'#!/bin/sh\n[ "$1" != -- ] || shift\nexec "{sys.executable}" "$@"\n')
        self._script("bin/uname", '#!/bin/sh\nprintf "Linux\\n"\n')
        self._script("dotfiles/migrate-pinact.sh", "#!/bin/sh\nexit 0\n")
        (self.root / "tools/sync/installer.py").write_text('''from pathlib import Path
import time

CTRS_GUEST_FILES = ("Image", "initramfs.cpio", "data.img")


class SkipInstall(Exception):
    def __init__(self, tool, reason):
        super().__init__(f"{tool}: {reason}")
        self.tool = tool
        self.reason = reason


def default_tools(os_name, arch, profile, server_tools=None, *, rustup=False, harness_switches=None):
    return ["nodejs", "cmd", "parallel-a", "parallel-b"]


def agent_desktop_bundle_problem(binary):
    raise AssertionError("unexpected desktop probe")


class Installer:
    def __init__(self, home, env=None):
        self.home = Path(home)
        self.env = env or {}
        self.claims = []
        self.removed = set()
        self.changed = False

    def _write(self, name):
        path = self.home / ".local/bin" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("#!/bin/sh\\nexit 0\\n")
        path.chmod(0o755)
        return path

    def observe_locked(self, tool):
        return None

    def install(self, tool):
        home = self.home
        if tool == "lease-tool":
            (home / "installer-ready").touch()
            while not (home / "installer-release").exists():
                time.sleep(0.02)
            path = self._write("lease-tool")
            self.claims.append(("F", path))
            self.changed = True
            return
        if tool in ("parallel-a", "parallel-b"):
            (home / f"started-{tool}").touch()
            other = "parallel-b" if tool == "parallel-a" else "parallel-a"
            for _ in range(250):
                if (home / f"started-{other}").exists():
                    break
                time.sleep(0.02)
            else:
                raise SkipInstall(tool, "barrier timeout")
            path = self._write(tool)
            self.claims.append(("F", path))
            self.changed = True
            with (home / "installed").open("a") as stream:
                stream.write(tool + "\\n")
            return
        with (home / "installed").open("a") as stream:
            stream.write(tool + "\\n")
        for name in (["node", "npm"] if tool == "nodejs" else [tool]):
            self._write(name)
''')
        self.env = dict(os.environ, HOME=str(self.root / "home"),
                        XDG_CONFIG_HOME=str(self.root / "home/.config"),
                        XDG_CACHE_HOME=str(self.root / "home/.cache"),
                        XDG_DATA_HOME=str(self.root / "home/.local/share"),
                        XDG_STATE_HOME=str(self.root / "home/.local/state"),
                        PATH=str(self.root / "bin") + os.pathsep + os.environ.get("PATH", ""),
                        DL_PROFILE="server", TARGET=str(self.root / "home"))

    def _script(self, path: str, content: str) -> None:
        file = self.root / path
        file.write_text(content)
        file.chmod(0o755)

    def run_sync(self, *args: str, success: bool = True):
        result = subprocess.run(["sh", str(self.root / "sync"), *args], env=self.env,
                                text=True, capture_output=True, timeout=20)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return result

    def test_named_command_installs_only_dependency_closure(self):
        self.run_sync("tools", "cmd")
        self.assertEqual((self.root / "home/installed").read_text().splitlines(), ["nodejs", "cmd"])
        self.run_sync("tools", "cmd")
        self.assertEqual((self.root / "home/installed").read_text().splitlines(),
                         ["nodejs", "cmd", "nodejs", "cmd"])

    def test_zig_plan_and_doctor_report_managed_optional_tool(self):
        home = self.root / "home"
        state = home / ".local/state/dl/zig"
        state.parent.mkdir(parents=True)
        state.write_text("{}\n")
        self._script("dotfiles/doctor", "#!/bin/sh\nexit 0\n")
        for command in ("plan", "doctor"):
            result = self.run_sync(command, "--json", "--show-all", success=(command == "plan"))
            report = json.loads(result.stdout.strip().splitlines()[-1])
            zig = next(item for item in report["tasks"] if item["name"] == "tool:zig")
            self.assertEqual(zig["state"], "apply")
            self.assertIn("zig", zig["detail"])

    def test_cold_offline_plan_doctor_and_links(self):
        self._script("dotfiles/doctor", "#!/bin/sh\nexit 0\n")
        self._script("bin/curl", "#!/bin/sh\ntouch \"$HOME/network-attempt\"\nexit 1\n")
        source = self.root / "dotfiles/base/cold-start"
        source.write_text("ready")
        self.run_sync("plan")
        self.run_sync("doctor", success=False)
        self.run_sync("links")
        self.assertEqual((self.root / "home/cold-start").read_text(), "ready")
        self.assertFalse((self.root / "home/network-attempt").exists())
        self.assertFalse((self.root / "home/.local/share/buildlib").exists())

    def test_links_plan_and_apply_without_sym_shell(self):
        source = self.root / "dotfiles/base/.config/app.conf"
        source.parent.mkdir(parents=True, exist_ok=True)
        source.write_text("hello")
        plan = self.run_sync("plan").stdout
        self.assertIn("LINK:", plan)
        self.assertFalse((self.root / "home/.config/app.conf").exists())
        self.run_sync("links")
        link = self.root / "home/.config/app.conf"
        self.assertTrue(link.is_symlink())
        self.assertEqual(link.read_text(), "hello")
        self.run_sync("links")
        report = json.loads(self.run_sync("plan", "--json").stdout.strip().splitlines()[-1])
        self.assertEqual({task["name"]: task["state"] for task in report["tasks"]}["links"], "current")

    def test_links_foreign_file_blocks_entire_apply(self):
        self.root.joinpath("dotfiles/base/first").write_text("first")
        self.root.joinpath("dotfiles/base/second").write_text("second")
        self.root.joinpath("home/second").write_text("custom")
        self.run_sync("links", success=False)
        self.assertEqual(self.root.joinpath("home/second").read_text(), "custom")
        self.assertFalse(self.root.joinpath("home/first").exists())

    def test_link_and_tool_sync_share_one_interprocess_ownership_lease(self):
        from ownership import records, read_manifest
        source = self.root / "dotfiles/base/.profile"
        source.write_text("source")
        tool = subprocess.Popen(["sh", str(self.root / "sync"), "tools", "lease-tool"], env=self.env,
                                text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        ready = self.root / "home/installer-ready"
        released = self.root / "home/installer-release"
        link = None
        try:
            for _ in range(150):
                if ready.exists(): break
                self.assertIsNone(tool.poll(), "installer exited before readiness")
                time.sleep(0.02)
            self.assertTrue(ready.exists(), "installer did not reach locked state")
            link = subprocess.Popen(["sh", str(self.root / "sync"), "links"], env=self.env,
                                    text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            time.sleep(0.12)
            self.assertIsNone(link.poll(), "link sync must block on tool's ownership lease")
            self.assertFalse((self.root / "home/.profile").exists())
        finally:
            released.touch()
            tool_out, tool_err = tool.communicate(timeout=12)
            self.assertEqual(tool.returncode, 0, tool_out + tool_err)
            if link is not None:
                link_out, link_err = link.communicate(timeout=12)
                self.assertEqual(link.returncode, 0, link_out + link_err)
        ownership = self.root / "home/.local/state/sync/dl-owned"
        found = records(ownership)
        self.assertIn(("F", self.root / "home/.local/bin/lease-tool"), found)
        self.assertIn(("F", self.root / "home/.profile"), found)
        proofs = read_manifest(ownership)
        self.assertIn(str(self.root / "home/.profile"), proofs)
        self.assertIn(str(self.root / "home/.local/bin/lease-tool"), proofs)

    def test_symlinked_ownership_lease_is_refused(self):
        self.root.joinpath("dotfiles/base/.profile").write_text("source")
        state = self.root / "home/.local/state/sync"
        state.mkdir(parents=True)
        outside = self.root / "foreign-lock"
        outside.write_text("keep")
        (state / "dl-owned.lock").symlink_to(outside)
        result = self.run_sync("links", success=False)
        self.assertIn("failed", result.stdout.lower())
        self.assertEqual(outside.read_text(), "keep")
        self.assertFalse((self.root / "home/.profile").exists())

    def test_parallel_tools_meet_at_barrier(self):
        self.run_sync("tools", "parallel-a", "parallel-b")
        self.assertEqual(sorted((self.root / "home/installed").read_text().splitlines()),
                         ["parallel-a", "parallel-b"])
        from ownership import records
        found = records(self.root / "home/.local/state/sync/dl-owned")
        self.assertIn(("F", self.root / "home/.local/bin/parallel-a"), found)
        self.assertIn(("F", self.root / "home/.local/bin/parallel-b"), found)

    def test_merge_claims_dedupes_and_removes_superseded_records(self):
        from ownership import merge_claims, records
        ownership = self.root / "home/.local/state/sync/dl-owned"
        ownership.parent.mkdir(parents=True, exist_ok=True)
        ownership.write_text("F\t/home/old\nD\t/home/old-dir\nE\t/home/empty\n")
        merge_claims(ownership, {("F", Path("/home/old")), ("F", Path("/home/new")),
                                 ("E", Path("/home/empty"))}, {Path("/home/old-dir")})
        self.assertEqual(records(ownership), {("F", Path("/home/old")),
                                              ("F", Path("/home/new")),
                                              ("E", Path("/home/empty"))})
        merge_claims(ownership, {("F", Path("/home/new"))})
        self.assertEqual(len(ownership.read_text().splitlines()), 3)

    def test_plan_does_not_change_home(self):
        self.assertIn("nodejs", self.run_sync("list").stdout)
        plan = self.run_sync("plan").stdout
        self.assertRegex(plan, r"(?m)^  apply +tool:nodejs ")
        self.assertRegex(plan, r"(?m)^  apply +tool:cmd ")
        self.assertFalse((self.root / "home/installed").exists())

    def test_fleet_doctor_matches_real_probe_exit_codes(self):
        import io
        import fleet
        git_env = {"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
                   "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}

        def git(*args, cwd=None):
            subprocess.run(["git", "-C", str(cwd or self.root), *args], check=True,
                           capture_output=True, text=True, env={**os.environ, **git_env})

        def fleet_doctor():
            def runner(host, script, timeout):
                return subprocess.run(["sh", "-c", script], cwd=self.root, capture_output=True, text=True,
                                      check=False, timeout=60, env={**self.env, **git_env})
            out = io.StringIO()
            original = sys.stdout
            sys.stdout = out
            try:
                code = fleet.main(["doctor"], run=runner, policy={"hosts": {"work": "100.0.0.1"}}, mine={"100.0.0.1"})
            finally:
                sys.stdout = original
            return code, out.getvalue()

        bare = self.root / "origin.git"
        self._script("dotfiles/doctor", "#!/bin/sh\nexit 0\n")
        shared = self.root / "home/.config/sh"
        shared.mkdir(parents=True, exist_ok=True)
        (shared / "config.sh").write_text("# fixture stub\n")
        (self.root / ".gitignore").write_text("origin.git/\n")
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(bare)], check=True,
                       capture_output=True, env={**os.environ, **git_env})
        git("init", "-q", "-b", "main")
        git("add", ".")
        git("commit", "-q", "-m", "fixture")
        git("remote", "add", "origin", str(bare))
        git("push", "-q", "-u", "origin", "main")

        code, text = fleet_doctor()
        self.assertEqual(code, 1)
        self.assertIn("✗", text)
        self.run_sync("apply")
        git("add", ".")
        git("commit", "-q", "-m", "applied")
        git("push", "-q", "origin", "main")
        code, text = fleet_doctor()
        self.assertEqual(code, 0, text)
        self.assertIn("✓", text)

        self._script("dotfiles/doctor", "#!/bin/sh\nprintf 'problem: simulated legacy failure\\n'\nexit 1\n")
        code, text = fleet_doctor()
        self.assertEqual(code, 1)
        self.assertIn("sync doctor: problem: simulated legacy failure", text)
        self.assertNotIn("✓", text)


if __name__ == "__main__":
    unittest.main()
