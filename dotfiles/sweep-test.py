import importlib.machinery
import importlib.util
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
from unittest import mock

SWEEP = Path(__file__).resolve().parent / "base/.local/bin/sweep"
LOADER = importlib.machinery.SourceFileLoader("sweep", str(SWEEP))
SPEC = importlib.util.spec_from_loader("sweep", LOADER)  # ty: ignore[invalid-argument-type] # typeshed LoaderProtocol still requires legacy load_module, which spec_from_loader never calls
assert SPEC is not None
SWEEP_MODULE = importlib.util.module_from_spec(SPEC)
sys.modules["sweep"] = SWEEP_MODULE
LOADER.exec_module(SWEEP_MODULE)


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

    def test_macos_privacy_directories_are_skipped_only_on_macos(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            protected = ("Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures")
            for name in (*protected, "Projects"):
                (home / name / "project/node_modules").mkdir(parents=True)
            nested = home / "Nested/Desktop/project/node_modules"
            nested.mkdir(parents=True)
            device = home.stat().st_dev
            scans = {}
            for platform in ("darwin", "linux"):
                with mock.patch.object(sys, "platform", platform):
                    caches, _markers = SWEEP_MODULE.scan_home(home, device, jobs=2)
                scans[platform] = {candidate.path for candidate in caches}
            ordinary = home / "Projects/project/node_modules"
            self.assertIn(ordinary, scans["darwin"])
            self.assertIn(ordinary, scans["linux"])
            self.assertIn(nested, scans["darwin"])
            self.assertIn(nested, scans["linux"])
            for name in protected:
                cache = home / name / "project/node_modules"
                self.assertNotIn(cache, scans["darwin"])
                self.assertIn(cache, scans["linux"])

    def test_git_garbage_collection(self) -> None:
        with tempfile.TemporaryDirectory() as directory, tempfile.TemporaryDirectory() as external_directory:
            home = Path(directory)
            tools = home / ".bin"
            tools.mkdir()
            real_git = shutil.which("git")
            if real_git is None:
                self.fail("git unavailable")
            wrapper = tools / "git"
            wrapper.write_text("""#!/usr/bin/env python3
import os, sys
args = sys.argv[1:]
if "gc" in args:
    root = args[args.index("-C") + 1]
    with open(os.environ["GC_LOG"], "a") as log:
        log.write(root + "\\n")
    if root == os.environ.get("FAIL_GC"):
        print("simulated gc failure", file=sys.stderr)
        sys.exit(42)
os.execv(os.environ["REAL_GIT"], [os.environ["REAL_GIT"], *args])
""")
            wrapper.chmod(0o755)
            main = home / "main"
            lane = home / "lane"
            bare = home / "bare.git"
            broken = home / "broken"
            hidden = home / ".hidden/repo"
            library = home / "Library/repo"
            for repository in (main, broken, hidden, library):
                repository.mkdir(parents=True)
                subprocess.run([real_git, "init", "-q", repository], check=True)
            subprocess.run([real_git, "init", "-q", "--bare", bare], check=True)
            subprocess.run([real_git, "-C", main, "-c", "user.name=fixture",
                            "-c", "user.email=fixture@example.com", "commit", "-q",
                            "--allow-empty", "-m", "initial"], check=True)
            subprocess.run([real_git, "-C", main, "worktree", "add", "-q", lane], check=True)
            external = home / "external-object-store"
            subprocess.run([real_git, "init", "-q", "--separate-git-dir",
                            str(Path(external_directory) / "gitdir"), external], check=True)
            not_a_repository = home / "not-a-repository"
            not_a_repository.mkdir()
            (not_a_repository / "HEAD").touch()
            outer = home / "outer"
            fixture = outer / ":(top)fixture.git"
            nested = outer / "nested"
            separate = home / "separate"
            tracked_gitdir = outer / "tracked-gitdir"
            inner = outer / "inner"
            deep_fixture = inner / "deep-fixture.git"
            parent = outer / "parent.git"
            interrupted = parent / "interrupted.git"
            outer.mkdir()
            inner.mkdir()
            subprocess.run([real_git, "init", "-q", outer], check=True)
            subprocess.run([real_git, "-C", outer, "config", "advice.addEmbeddedRepo", "false"],
                           check=True)
            subprocess.run([real_git, "init", "-q", "--bare", fixture], check=True)
            subprocess.run([real_git, "init", "-q", "--bare", deep_fixture], check=True)
            subprocess.run([real_git, "init", "-q", "--bare", parent], check=True)
            subprocess.run([real_git, "init", "-q", "--bare", interrupted], check=True)
            subprocess.run([real_git, "init", "-q", nested], check=True)
            subprocess.run([real_git, "init", "-q", "--separate-git-dir", tracked_gitdir, separate],
                           check=True)
            subprocess.run([real_git, "-C", nested, "-c", "user.name=fixture",
                            "-c", "user.email=fixture@example.com", "commit", "-q",
                            "--allow-empty", "-m", "initial"], check=True)
            subprocess.run([real_git, "-c", "advice.addEmbeddedRepo=false", "-C", outer,
                            "add", ":(literal):(top)fixture.git", "tracked-gitdir",
                            "inner/deep-fixture.git", "parent.git"], check=True)
            subprocess.run([real_git, "-c", "advice.addEmbeddedRepo=false",
                            "-C", outer, "add", "nested"], check=True)
            subprocess.run([real_git, "init", "-q", inner], check=True)
            log = home / "gc-log"
            env = dict(os.environ, HOME=str(home), PATH=f"{tools}:{os.environ['PATH']}",
                       GOCACHE="off", REAL_GIT=real_git, GC_LOG=str(log))
            preview = subprocess.run([sys.executable, SWEEP, "--dry-run"], env=env,
                                     capture_output=True, text=True)
            self.assertEqual(preview.returncode, 0, preview.stderr)
            planned = [line.removeprefix("Would run git gc in ")
                       for line in preview.stdout.splitlines()
                       if line.startswith("Would run git gc in ")]
            self.assertIn(str(bare), planned)
            self.assertIn(str(broken), planned)
            self.assertIn(str(outer), planned)
            self.assertIn(str(nested), planned)
            self.assertIn(str(inner), planned)
            self.assertEqual(sum(path in {str(main), str(lane)} for path in planned), 1)
            self.assertNotIn(str(fixture), planned)
            self.assertNotIn(str(separate), planned)
            self.assertNotIn(str(deep_fixture), planned)
            self.assertNotIn(str(parent), planned)
            self.assertNotIn(str(interrupted), planned)
            self.assertNotIn(str(external), planned)
            self.assertFalse(log.exists())
            result = subprocess.run([sys.executable, SWEEP], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            collected = log.read_text().splitlines()
            self.assertEqual(len(collected), 6)
            self.assertIn(str(bare), collected)
            self.assertIn(str(broken), collected)
            self.assertIn(str(outer), collected)
            self.assertIn(str(nested), collected)
            self.assertIn(str(inner), collected)
            self.assertEqual(sum(path in {str(main), str(lane)} for path in collected), 1)
            self.assertNotIn(str(fixture), collected)
            self.assertNotIn(str(separate), collected)
            self.assertNotIn(str(deep_fixture), collected)
            self.assertNotIn(str(parent), collected)
            self.assertNotIn(str(interrupted), collected)
            self.assertNotIn(str(hidden), collected)
            self.assertNotIn(str(library), collected)
            self.assertNotIn(str(external), collected)
            failed = subprocess.run([sys.executable, SWEEP],
                                    env=dict(env, FAIL_GC=str(broken)), capture_output=True, text=True)
            self.assertEqual(failed.returncode, 1)
            self.assertIn(f"Skip {broken}: git gc failed", failed.stderr)
            self.assertIn("simulated gc failure", failed.stderr)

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

    def test_interrupt_stops_git_gc_child(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            tools = home / ".bin"
            tools.mkdir()
            real_git = shutil.which("git")
            if real_git is None:
                self.fail("git unavailable")
            repository = home / "repository"
            repository.mkdir()
            subprocess.run([real_git, "init", "-q", repository], check=True)
            wrapper = tools / "git"
            wrapper.write_text("""#!/usr/bin/env python3
import os, signal, sys, time
args = sys.argv[1:]
if "gc" in args:
    def stopped(signum, frame):
        open(os.environ["GC_STOPPED"], "w").close()
        sys.exit(0)
    signal.signal(signal.SIGTERM, stopped)
    signal.signal(signal.SIGINT, stopped)
    open(os.environ["GC_READY"], "w").close()
    while True:
        time.sleep(1)
os.execv(os.environ["REAL_GIT"], [os.environ["REAL_GIT"], *args])
""")
            wrapper.chmod(0o755)
            env = dict(os.environ, HOME=str(home), PATH=f"{tools}:{os.environ['PATH']}",
                       GOCACHE="off", REAL_GIT=real_git, GC_READY=str(home / "ready"),
                       GC_STOPPED=str(home / "stopped"))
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
