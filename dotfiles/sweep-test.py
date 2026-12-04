import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

SWEEP = Path(__file__).resolve().parent / "base/.local/bin/sweep"


class SweepTest(unittest.TestCase):
    def test_build_caches_are_found_and_removed_in_parallel(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            tools = home / ".bin"
            tools.mkdir()
            lsof = tools / "lsof"
            lsof.write_text("#!/bin/sh\nexit 0\n")
            lsof.chmod(0o755)
            caches = (".zig-cache", "zig-cache", "target")
            for project in (home / "project", home / "repo/.work/wt/lane", home / ".hidden/project",
                            home / "Library/project", home / "no-manifest"):
                project.mkdir(parents=True)
                subprocess.run(["git", "init", "-q", project], check=True)
                (project / ".gitignore").write_text(".zig-cache/\nzig-cache/\ntarget/\n")
                if project.name != "no-manifest":
                    (project / "build.zig").touch()
                    (project / "Cargo.toml").touch()
                for cache in caches if project.name != "no-manifest" else ("zig-cache", "target"):
                    (project / cache).mkdir()
            runner = """
import runpy, shutil, sys, threading, time
real_time = time.time
time.time = lambda: real_time() + 8 * 86400
original_remove = shutil.rmtree
both_deleting = threading.Barrier(2, timeout=5)
def remove_together(path):
    both_deleting.wait()
    original_remove(path)
shutil.rmtree = remove_together
remove_together.avoids_symlink_attacks = original_remove.avoids_symlink_attacks
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
"""
            env = dict(os.environ, HOME=str(home), PATH=f"{tools}:{os.environ['PATH']}", GOCACHE="off")
            result = subprocess.run([sys.executable, "-c", runner, SWEEP, "--jobs", "2"],
                                    env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            for cache in caches:
                self.assertFalse((home / "project" / cache).exists())
                self.assertFalse((home / "repo/.work/wt/lane" / cache).exists())
                self.assertTrue((home / ".hidden/project" / cache).is_dir())
                self.assertTrue((home / "Library/project" / cache).is_dir())
            self.assertTrue((home / "no-manifest/zig-cache").is_dir())
            self.assertTrue((home / "no-manifest/target").is_dir())

    def test_recent_worktree_caches_are_removed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            tools = home / ".bin"
            tools.mkdir()
            lsof = tools / "lsof"
            lsof.write_text("#!/bin/sh\nexit 0\n")
            lsof.chmod(0o755)
            caches = (".zig-cache", "zig-cache", "target")
            lane = home / "repo/.work/wt/lane"
            active = home / "repo/active"
            for project in (lane, active):
                project.mkdir(parents=True)
                subprocess.run(["git", "init", "-q", project], check=True)
                (project / ".gitignore").write_text(".zig-cache/\nzig-cache/\ntarget/\n")
                (project / "build.zig").touch()
                (project / "Cargo.toml").touch()
                for cache in caches:
                    (project / cache).mkdir()
            env = dict(os.environ, HOME=str(home), PATH=f"{tools}:{os.environ['PATH']}", GOCACHE="off")
            result = subprocess.run([sys.executable, SWEEP], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            for cache in caches:
                self.assertFalse((lane / cache).exists())
                self.assertTrue((active / cache).is_dir())

    @unittest.skipUnless(shutil.which("go"), "Go unavailable")
    def test_go_build_cache_only(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            cache = home / ".go-cache"
            build = cache / "aa"
            fuzz = cache / "fuzz"
            modules = home / "go/pkg/mod"
            for path in (build, fuzz, modules):
                path.mkdir(parents=True)
                (path / "keep").touch()
            stale = build / ("a" * 64 + "-d")
            recent = build / ("a" * 64 + "-a")
            stale.touch()
            recent.touch()
            old = time.time() - 31 * 86400
            os.utime(stale, (old, old))
            (cache / "README").write_text("This directory holds cached build artifacts from the Go build system.\n")
            processes = home / "ps"
            processes.write_text('#!/bin/sh\nif [ -n "$ACTIVE_GO" ]; then printf "%s /toolchain/bin/go\\n" "$(id -u)"; fi\n')
            processes.chmod(0o755)
            env = dict(os.environ, HOME=str(home), PATH=f"{home}:{os.environ['PATH']}",
                       GOCACHE=str(cache), GOMODCACHE=str(modules), ACTIVE_GO="1")
            active = subprocess.run([sys.executable, SWEEP], env=env, check=True,
                                    capture_output=True, text=True)
            self.assertIn("Skip active Go build cache", active.stdout)
            self.assertTrue(stale.is_file())
            env["ACTIVE_GO"] = ""
            preview = subprocess.run([sys.executable, SWEEP, "--dry-run"], env=env, check=True,
                                     capture_output=True, text=True)
            self.assertIn(f"Would prune 1 stale Go build cache entries at {cache}", preview.stdout)
            self.assertTrue(stale.is_file())
            subprocess.run([sys.executable, SWEEP], env=env, check=True, capture_output=True, text=True)
            self.assertFalse(stale.exists())
            self.assertTrue(recent.is_file())
            self.assertTrue((build / "keep").is_file())
            self.assertTrue((fuzz / "keep").is_file())
            self.assertTrue((modules / "keep").is_file())

    def test_interrupt_stops_package_cache_child(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            (home / ".npm/_cacache").mkdir(parents=True)
            npm = home / "npm"
            npm.write_text(
                '#!/bin/sh\ntrap \'touch "$HOME/stopped"; exit 0\' TERM\n'
                'touch "$HOME/ready"\nwhile :; do sleep 1; done\n'
            )
            npm.chmod(0o755)
            env = dict(os.environ, HOME=str(home), PATH=f"{home}:{os.environ['PATH']}")
            with subprocess.Popen(
                [sys.executable, SWEEP], env=env, stdout=subprocess.DEVNULL,
                stderr=subprocess.PIPE, text=True,
            ) as sweep:
                try:
                    deadline = time.monotonic() + 5
                    while not (home / "ready").is_file() and time.monotonic() < deadline:
                        time.sleep(0.02)
                    self.assertTrue((home / "ready").is_file())
                    sweep.send_signal(signal.SIGTERM)
                    _, stderr = sweep.communicate(timeout=5)
                    self.assertEqual(sweep.returncode, -signal.SIGTERM)
                    self.assertIn("Sweep interrupted", stderr)
                    self.assertTrue((home / "stopped").is_file())
                finally:
                    if sweep.poll() is None:
                        sweep.terminate()
                        sweep.wait(timeout=5)

    def test_project_cleanup(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            tools = home / ".bin"
            tools.mkdir()
            lsof = tools / "lsof"
            lsof.write_text('#!/bin/sh\nprintf "n%s\\000" "$ACTIVE_PATH"\n')
            lsof.chmod(0o755)
            for name in ("stale", "active", "tracked", "unlocked", "nested-repo", "linked"):
                project = home / name
                project.mkdir()
                subprocess.run(["git", "init", "-q", project], check=True)
                (project / ".gitignore").write_text("node_modules/\n")
                (project / "package.json").write_text("{}")
                if name != "unlocked":
                    (project / "package-lock.json").write_text("{}")
                modules = project / "node_modules"
                if name == "linked":
                    modules.symlink_to(home / "active/node_modules", target_is_directory=True)
                    continue
                modules.mkdir()
                (modules / "file").write_text("dependency")
                if name == "tracked":
                    subprocess.run(["git", "-C", project, "add", "-f", "node_modules/file"], check=True)
                if name == "nested-repo":
                    subprocess.run(["git", "init", "-q", modules], check=True)
            stale = home / "stale/node_modules"
            outside = home / "keep.txt"
            outside.touch()
            (stale / "link").symlink_to(outside)
            env = dict(os.environ, HOME=str(home), PATH=f"{tools}:{os.environ['PATH']}",
                       ACTIVE_PATH=str(home / "active/node_modules/file"))
            runner = """
import os, runpy, shutil, sys, time
from pathlib import Path
real_time = time.time
time.time = lambda: real_time() + 31 * 86400
original_remove = shutil.rmtree
def verify_staging(path):
    path = Path(path)
    assert path.name.startswith(".node_modules-sweep-")
    assert not (path.parent / "node_modules").exists()
    print("staged", path.name)
    if os.environ.get("FAIL_SWEEP") == "1":
        (path / "file").unlink()
        raise PermissionError("fixture interrupted deletion")
    original_remove(path)
shutil.rmtree = verify_staging
verify_staging.avoids_symlink_attacks = original_remove.avoids_symlink_attacks
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
"""
            preview = subprocess.run(
                [sys.executable, "-c", runner, SWEEP, "--dry-run"],
                env=env, cwd=tools, check=True, capture_output=True, text=True,
            )
            self.assertIn(f"Would remove {stale}", preview.stdout)
            self.assertTrue((stale / "file").is_file())
            partial = subprocess.run(
                [sys.executable, "-c", runner, SWEEP],
                env=dict(env, FAIL_SWEEP="1"), cwd=tools, capture_output=True, text=True,
            )
            self.assertEqual(partial.returncode, 1, partial.stderr)
            self.assertIn("deletion incomplete", partial.stderr)
            self.assertFalse(stale.exists())
            self.assertEqual(len(list(stale.parent.glob(".node_modules-sweep-*.pending"))), 1)
            applied = subprocess.run(
                [sys.executable, "-c", runner, SWEEP],
                env=env, cwd=tools, check=True, capture_output=True, text=True,
            )
            self.assertRegex(applied.stdout, re.compile(r"staged \.node_modules-sweep-[0-9a-f]{16}\n"))
            self.assertFalse(stale.exists())
            self.assertEqual(list(stale.parent.glob(".node_modules-sweep-*")), [])
            self.assertTrue(outside.is_file())
            for name in ("active", "tracked", "unlocked", "nested-repo", "linked"):
                self.assertTrue((home / name / "node_modules/file").is_file())

    @unittest.skipUnless(sys.platform == "darwin" and os.access("/usr/sbin/lsof", os.X_OK),
                         "macOS system lsof unavailable")
    def test_project_cleanup_finds_system_lsof_off_path(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            tools = home / ".bin"
            tools.mkdir()
            for command in ("fd", "git"):
                source = shutil.which(command)
                if source is None:
                    self.fail(f"{command} unavailable")
                (tools / command).symlink_to(source)
            project = home / "project"
            project.mkdir()
            subprocess.run(["git", "init", "-q", project], check=True)
            (project / ".gitignore").write_text("node_modules/\n")
            (project / "package.json").write_text("{}")
            (project / "package-lock.json").write_text("{}")
            modules = project / "node_modules"
            modules.mkdir()
            (modules / "file").write_text("dependency")
            runner = """
import runpy, sys, time
real_time = time.time
time.time = lambda: real_time() + 8 * 86400
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
"""
            env = dict(os.environ, HOME=str(home), PATH=f"{tools}:/usr/bin:/bin", GOCACHE="off")
            result = subprocess.run([sys.executable, "-c", runner, SWEEP],
                                    env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(modules.exists())


if __name__ == "__main__":
    unittest.main()
