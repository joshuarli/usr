#!/usr/bin/env python3
"""worktree-retire removes a lane checkout only when its work is safely integrated."""
import hashlib
import json
import os
import shutil
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
TOOL = ROOT / "dotfiles/base/.local/bin/worktree-retire"
CREATE = ROOT / "dotfiles/base/.local/bin/worktree-create"
GIT_ENV = {"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}


class WorktreeRetireTests(unittest.TestCase):
    def setUp(self):
        scratch = ROOT / ".work/tmp"
        scratch.mkdir(parents=True, exist_ok=True)
        self.tmp = tempfile.TemporaryDirectory(dir=scratch, prefix="worktree-retire-")
        self.addCleanup(self.tmp.cleanup)
        self.repo = Path(self.tmp.name).resolve() / "repo"
        self.env = {**os.environ, **GIT_ENV, "HOME": self.tmp.name, "XDG_CONFIG_HOME": self.tmp.name}
        for key in ("USR_NATIVE_PARENT", "USR_DEVIN_NATIVE", "DEVIN_SESSION_ID", "AI_AGENT", "USR_DELEGATION"):
            self.env.pop(key, None)
        self.git(None, "init", "-q", "-b", "main", str(self.repo))
        (self.repo / ".gitignore").write_text("build/\n")
        self.commit(self.repo, "tracked", "base\n")

    def git(self, cwd, *args):
        return subprocess.run(["git", *(["-C", str(cwd)] if cwd else []), *args], check=True,
                              capture_output=True, text=True, env=self.env).stdout.strip()

    def commit(self, cwd, name, text):
        (cwd / name).write_text(text)
        self.git(cwd, "add", "-A")
        self.git(cwd, "commit", "-q", "-m", name)

    def lane(self, name):
        path = self.repo / ".work/wt" / name
        self.git(self.repo, "worktree", "add", "-q", "-b", name, str(path))
        return path

    def retire(self, path, *extra):
        return subprocess.run([str(TOOL), str(path), "--into", "main", *extra],
                              capture_output=True, text=True, env=self.env)

    def retire_from(self, path, into, cwd, *extra):
        return subprocess.run([str(TOOL), str(path), "--into", into, *extra],
                              capture_output=True, text=True, cwd=cwd, env=self.env)

    def integration_lane(self, name):
        path = self.lane(name)
        self.commit(path, "feature", "x\n")
        self.git(self.repo, "branch", f"{name}-integration", "main")
        integration = self.repo / ".work/wt" / f"{name}-integration"
        self.git(self.repo, "worktree", "add", "-q", str(integration), f"{name}-integration")
        self.git(integration, "merge", "-q", "--ff-only", name)
        return path, integration

    def branches(self):
        return self.git(self.repo, "branch", "--format=%(refname:short)").split()

    def test_creation_uses_invoking_worktree_head(self):
        campaign = self.lane("campaign")
        (campaign / "campaign-only").write_text("campaign revision\n")
        self.git(campaign, "add", "campaign-only")
        self.git(campaign, "commit", "-q", "-m", "campaign")
        self.commit(self.repo, "main-only", "main revision\n")
        payload = '{"name":"created","cwd":"' + str(campaign) + '"}'
        created = subprocess.run([str(CREATE)], input=payload, capture_output=True, text=True,
                                 env=self.env)
        self.assertEqual(created.returncode, 0, created.stderr)
        path = Path(created.stdout.strip().splitlines()[-1])
        self.assertEqual(self.git(path, "rev-parse", "HEAD"), self.git(campaign, "rev-parse", "HEAD"))
        self.assertTrue((path / "campaign-only").is_file())
        self.assertFalse((path / "main-only").exists())

    def test_creation_prefers_managed_git_and_respects_cow_opt_out(self):
        git_home = self.repo.parent / "managed git"
        managed = git_home / "current/bin/git"
        managed.parent.mkdir(parents=True)
        managed.write_text('#!/bin/sh\nprintf "%s\\n" "$@" >> "$GIT_ARG_LOG"\nexec "$SYSTEM_GIT" "$@"\n')
        managed.chmod(0o755)
        log = self.repo.parent / "git-args"
        system_git = shutil.which("git")
        assert system_git is not None, "git is required by this fixture"
        env = {**self.env, "GIT_HOME": str(git_home), "GIT_ARG_LOG": str(log),
               "SYSTEM_GIT": system_git}
        for name, uses_managed, expected_override in (
            ("default", True, True), ("opt-out", True, False), ("promisor", False, False),
        ):
            if name == "opt-out":
                self.git(self.repo, "config", "worktree.cow", "false")
            elif name == "promisor":
                self.git(self.repo, "config", "remote.origin.promisor", "true")
            log.write_text("")
            dest = self.repo / ".work/wt" / name
            self.assertFalse(dest.exists())
            result = subprocess.run([str(CREATE)], env=env, capture_output=True, text=True,
                                    input=json.dumps({"name": name, "cwd": str(self.repo)}))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(Path(result.stdout.strip()), dest)
            args = log.read_text().splitlines()
            self.assertEqual(str(dest) in args, uses_managed)
            self.assertEqual("worktree.cow=true" in args, expected_override)
            self.assertEqual((dest / "tracked").read_text(), "base\n")

    def test_creation_establishes_exclude_after_missing_newline_and_negation(self):
        exclude = self.repo / ".git/info/exclude"
        for name, old in (("no-newline", "scratch-pattern"), ("negated", "/.work/\n!/.work/\n")):
            exclude.write_text(old)
            created = subprocess.run([str(CREATE)], input=json.dumps({"name": name, "cwd": str(self.repo)}),
                                     capture_output=True, text=True, env={**os.environ, **GIT_ENV})
            self.assertEqual(created.returncode, 0, created.stderr)
            self.assertEqual(self.git(self.repo, "check-ignore", ".work/"), ".work/")

    def test_creation_refuses_symlinked_managed_directories(self):
        outside = self.repo.parent / "outside"
        outside.mkdir()
        work = self.repo / ".work"
        work.symlink_to(outside, target_is_directory=True)
        for linked in (work, work / "wt"):
            if linked != work:
                work.unlink()
                work.mkdir()
                linked.symlink_to(outside, target_is_directory=True)
            created = subprocess.run([str(CREATE)], input=json.dumps({"name": "unsafe", "cwd": str(self.repo)}),
                                     capture_output=True, text=True, env={**os.environ, **GIT_ENV})
            self.assertEqual(created.returncode, 1)
            self.assertIn("symlinked", created.stderr)
            self.assertEqual(list(outside.iterdir()), [])

    def test_integration_head_retires_lane_and_deletes_its_branch(self):
        path, integration = self.integration_lane("lane")
        result = self.retire_from(path, "HEAD", integration)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(path.exists())
        self.assertNotIn("lane", self.branches())
        self.assertIn("deleted branch lane", result.stdout)

    def test_integration_head_dry_run_reports_would_remove(self):
        path, integration = self.integration_lane("dried")
        result = self.retire_from(path, "HEAD", integration, "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("would remove", result.stdout)
        self.assertTrue(path.exists())

    def test_explicit_integration_sha_retires_and_deletes_branch_from_older_main(self):
        path, integration = self.integration_lane("explicit")
        sha = self.git(integration, "rev-parse", "HEAD")
        self.assertNotEqual(sha, self.git(self.repo, "rev-parse", "main"))
        result = self.retire_from(path, sha, self.repo)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(path.exists())
        self.assertNotIn("explicit", self.branches())
        self.assertIn("deleted branch explicit", result.stdout)

    def test_merged_lane_is_removed_with_its_branch(self):
        path = self.lane("merged")
        self.commit(path, "feature", "x\n")
        self.git(self.repo, "merge", "-q", "--ff-only", "merged")
        result = self.retire(path)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(path.exists())
        self.assertNotIn("merged", self.branches())

    def test_cherry_picked_lane_is_removed_but_branch_kept(self):
        path = self.lane("squashed")
        self.commit(path, "feature", "x\n")
        self.commit(self.repo, "other", "y\n")
        self.git(self.repo, "cherry-pick", "squashed")
        result = self.retire(path)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(path.exists())
        self.assertIn("squashed", self.branches())
        self.assertIn("kept branch squashed", result.stdout)

    def test_multi_commit_squash_retires_only_checkout(self):
        path = self.lane("squash")
        self.commit(path, "feature", "first draft\n")
        self.commit(path, "feature", "finished\n")
        self.commit(path, "second", "second file\n")
        self.commit(self.repo, "unrelated", "destination-only\n")
        self.git(self.repo, "merge", "--squash", "squash")
        self.git(self.repo, "commit", "-qm", "integrate lane in one commit")
        result = self.retire(path)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("patch-equivalent", result.stdout)
        self.assertFalse(path.exists())
        self.assertIn("squash", self.branches())

    def test_reverted_or_overwritten_patch_does_not_integrate_lane(self):
        path = self.lane("overwritten")
        self.commit(path, "tracked", "lane version\n")
        self.commit(self.repo, "other", "keep main divergent\n")
        self.git(self.repo, "cherry-pick", "overwritten")
        for content in ("base\n", "different version\n"):
            with self.subTest(content=content):
                self.commit(self.repo, "tracked", content)
                result = self.retire(path)
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertIn("not integrated", result.stderr)
                self.assertTrue(path.exists())

    def test_net_empty_lane_requires_ancestry(self):
        path = self.lane("empty")
        self.commit(path, "tracked", "temporary\n")
        self.commit(path, "tracked", "base\n")
        result = self.retire(path)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("not integrated", result.stderr)
        self.assertTrue(path.exists())

    def test_cannot_retire_the_current_checkout_into_head(self):
        path = self.lane("current")
        (path / "nested").mkdir()
        result = self.retire_from(path, "HEAD", path / "nested")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("current directory", result.stderr)
        self.assertTrue(path.exists())
        self.assertIn("current", self.branches())

    def test_own_branch_or_unique_sha_cannot_be_the_integration_target(self):
        path = self.lane("sole")
        self.commit(path, "tracked", "only lane\n")
        head = self.git(path, "rev-parse", "HEAD")
        self.git(self.repo, "symbolic-ref", "refs/remotes/example/HEAD", "refs/heads/sole")
        for into, reason in (("sole", "own branch"), (head, "no surviving ref"),
                             ("refs/remotes/example/HEAD", "own branch")):
            with self.subTest(into=into):
                result = self.retire_from(path, into, self.repo)
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertIn(reason, result.stderr)
                self.assertTrue(path.exists())
                self.assertEqual(self.git(self.repo, "rev-parse", "sole"), head)

    def test_detached_integration_checkout_survives_with_lane_branch(self):
        path = self.lane("lane")
        self.commit(path, "feature", "x\n")
        integration = self.repo / ".work/wt/detached"
        self.git(self.repo, "worktree", "add", "-q", "--detach", str(integration), "lane")
        result = self.retire_from(path, "HEAD", integration)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(path.exists())
        self.assertTrue(integration.exists())
        self.assertIn("kept branch lane (no surviving integration ref)", result.stdout)

    def test_another_detached_checkout_cannot_anchor_detached_lane_history(self):
        path = self.lane("lane")
        self.git(path, "checkout", "--detach")
        self.commit(path, "feature", "x\n")
        head = self.git(path, "rev-parse", "HEAD")
        integration = self.repo / ".work/wt/detached"
        self.git(self.repo, "worktree", "add", "-q", "--detach", str(integration), head)
        result = self.retire_from(path, "HEAD", integration)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("detached HEAD", result.stderr)
        self.assertTrue(path.exists())

    def test_primary_checkout_cannot_be_retired(self):
        result = self.retire(self.repo)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("primary checkout", result.stderr)
        self.assertTrue(self.repo.exists())

    def test_unintegrated_lane_is_kept(self):
        path = self.lane("open")
        self.commit(path, "feature", "x\n")
        result = self.retire(path)
        self.assertEqual(result.returncode, 1)
        self.assertTrue(path.exists())
        self.assertIn("not integrated", result.stderr)

    def test_dirty_lane_is_kept(self):
        path = self.lane("dirty")
        (path / "scratch.txt").write_text("x")
        result = self.retire(path)
        self.assertEqual(result.returncode, 1)
        self.assertTrue((path / "scratch.txt").exists())

    def test_ignored_files_need_explicit_discard(self):
        path = self.lane("ignored")
        (path / "build").mkdir()
        (path / "build/out.bin").write_text("x")
        refused = self.retire(path)
        self.assertEqual(refused.returncode, 1)
        self.assertIn("build/", refused.stderr)
        self.assertTrue(path.exists())
        self.assertEqual(self.retire(path, "--discard-ignored").returncode, 0)
        self.assertFalse(path.exists())

    def test_locked_lane_is_kept(self):
        path = self.lane("locked")
        self.git(self.repo, "worktree", "lock", str(path))
        self.assertEqual(self.retire(path).returncode, 1)
        self.assertTrue(path.exists())

    def test_active_or_unknown_bridge_lease_keeps_lane(self):
        path = self.lane("leased")
        digest = hashlib.sha256(os.fsencode(path)).hexdigest()
        lease = self.repo / ".work/worker-bridge" / f".active-worktree-{digest}"
        lease.mkdir(parents=True)
        for owner in (None, {"version": 1, "cwd": str(path), "session_id": "usrw_00000000-0000-0000-0000-000000000000"}):
            with self.subTest(owner=owner):
                if owner:
                    (lease / "owner.json").write_text(json.dumps(owner))
                result = self.retire(path)
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertIn("bridge lease", result.stderr)
                self.assertTrue(path.exists())
        self.assertTrue(lease.is_dir())
        sibling = self.lane("unleased")
        self.assertEqual(self.retire(sibling).returncode, 0)
        self.assertFalse(sibling.exists())

    def submodule_origin(self):
        origin = Path(self.tmp.name).resolve() / "sub-origin"
        self.git(None, "init", "-q", "-b", "main", str(origin))
        (origin / "file.txt").write_text("hello\n")
        self.git(origin, "add", "-A")
        self.git(origin, "commit", "-q", "-m", "init")
        return origin

    def add_submodule(self, origin):
        sha = self.git(origin, "rev-parse", "HEAD")
        modules = self.repo / ".git/modules"
        modules.mkdir(exist_ok=True)
        subprocess.run(["git", "-c", "protocol.file.allow=always", "clone", "-q",
                          "--separate-git-dir", str(modules / "asterinas"),
                          str(origin), str(self.repo / "asterinas")],
                         check=True, capture_output=True, text=True, env=self.env)
        (self.repo / ".gitmodules").write_text(
            f'[submodule "asterinas"]\n\tpath = asterinas\n\turl = {origin}\n')
        self.git(self.repo, "update-index", "--add", "--cacheinfo", f"160000,{sha},asterinas")
        self.git(self.repo, "add", ".gitmodules")
        self.git(self.repo, "commit", "-q", "-m", "addsub")
        return sha

    def gitlink_sha(self, cwd):
        return self.git(cwd, "ls-files", "-s", "asterinas").split()[1]

    def lane_with_linked_submodule(self, name, branch=True):
        if branch:
            path = self.lane(name)
        else:
            path = self.repo / ".work/wt" / name
            self.git(self.repo, "worktree", "add", "-q", "--detach", str(path))
        sub = path / "asterinas"
        if sub.is_dir() and not sub.is_symlink():
            try:
                sub.rmdir()
            except OSError:
                pass
        sha = self.gitlink_sha(path)
        common = self.repo / ".git/modules/asterinas"
        self.git(common, "worktree", "add", "-q", str(sub), sha)
        return path

    def test_linked_submodule_lane_retires_and_dry_run_reports_submodule(self):
        origin = self.submodule_origin()
        self.add_submodule(origin)
        path = self.lane_with_linked_submodule("sublane")
        dry = self.retire(path, "--dry-run")
        self.assertEqual(dry.returncode, 0, dry.stderr)
        self.assertIn("would remove", dry.stdout)
        self.assertIn("asterinas", dry.stdout)
        self.assertIn(str(path / "asterinas"), dry.stdout)
        self.assertTrue(path.exists())
        self.assertTrue((path / "asterinas").exists())
        result = self.retire(path)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("asterinas", result.stdout)
        self.assertFalse(path.exists())
        self.assertNotIn("sublane", self.branches())

    def test_unpopulated_submodule_lane_retires(self):
        origin = self.submodule_origin()
        self.add_submodule(origin)
        path = self.lane("unpopulated")
        sub = path / "asterinas"
        sub.mkdir(exist_ok=True)
        self.assertEqual(list(sub.iterdir()), [])
        result = self.retire(path)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(path.exists())

    def test_dirty_submodule_keeps_both(self):
        origin = self.submodule_origin()
        self.add_submodule(origin)
        path = self.lane_with_linked_submodule("dirty-sub")
        (path / "asterinas" / "dirty.txt").write_text("x")
        result = self.retire(path)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("submodule", result.stderr)
        self.assertIn("asterinas", result.stderr)
        self.assertTrue(path.exists())
        self.assertTrue((path / "asterinas" / "dirty.txt").exists())
        sub_head = self.git(path / "asterinas", "rev-parse", "HEAD")
        self.assertTrue((self.repo / ".git/modules/asterinas").exists())
        self.assertEqual(sub_head, self.gitlink_sha(path))

    def test_detached_submodule_without_surviving_ref_keeps_both(self):
        origin = self.submodule_origin()
        self.add_submodule(origin)
        path = self.lane_with_linked_submodule("detached-sub")
        sub = path / "asterinas"
        (sub / "new.txt").write_text("new\n")
        self.git(sub, "add", "-A")
        self.git(sub, "commit", "-q", "-m", "detached new")
        new_head = self.git(sub, "rev-parse", "HEAD")
        self.assertEqual(self.git(sub, "rev-parse", "--abbrev-ref", "HEAD"), "HEAD")
        self.git(path, "add", "asterinas")
        self.git(path, "commit", "-q", "-m", "update sub")
        self.git(self.repo, "merge", "-q", "--ff-only", "detached-sub")
        result = self.retire(path)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("asterinas", result.stderr)
        self.assertIn(new_head[:12], result.stderr)
        self.assertTrue(path.exists())
        self.assertTrue(sub.exists())

    def test_standalone_submodule_keeps_both(self):
        origin = self.submodule_origin()
        self.add_submodule(origin)
        path = self.lane("standalone-sub")
        sub = path / "asterinas"
        if sub.is_dir():
            try:
                sub.rmdir()
            except OSError:
                pass
        subprocess.run(["git", "-c", "protocol.file.allow=always", "clone", "-q",
                          str(origin), str(sub)],
                         check=True, capture_output=True, text=True, env=self.env)
        result = self.retire(path)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("standalone repository", result.stderr)
        self.assertTrue(path.exists())
        self.assertTrue(sub.exists())

    def test_native_parent_keeps_lease_without_inspecting(self):
        path = self.lane("native-lease")
        digest = hashlib.sha256(os.fsencode(path)).hexdigest()
        lease = self.repo / ".work/worker-bridge" / f".active-worktree-{digest}"
        lease.mkdir(parents=True)
        owner = lease / "owner.json"
        owner.write_text(json.dumps({"session_id": "usrw_11111111-1111-1111-1111-111111111111"}))
        bindir = Path(self.tmp.name) / "bin"
        bindir.mkdir()
        sentinel = Path(self.tmp.name) / "bridge-called"
        stub = bindir / "pi-subagent-bridge"
        stub.write_text("#!/bin/sh\ntouch \"$BRIDGE_SENTINEL\"\nrm -rf \"$BRIDGE_LEASE\"\necho '{\"execution_state\":\"succeeded\"}'\n")
        stub.chmod(0o755)
        env = {**self.env, "PATH": str(bindir) + os.pathsep + self.env.get("PATH", ""),
               "BRIDGE_SENTINEL": str(sentinel), "BRIDGE_LEASE": str(lease)}
        markers = ({"USR_NATIVE_PARENT": "unknown-harness"}, {"USR_DEVIN_NATIVE": "1"},
                   {"DEVIN_SESSION_ID": "session"}, {"AI_AGENT": "devin_0.0.428_agent"})
        for marker in markers:
            with self.subTest(marker=marker):
                result = subprocess.run([str(TOOL), str(path), "--into", "main"],
                                        capture_output=True, text=True, env={**env, **marker})
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertIn("bridge-capable session", result.stderr)
                self.assertIn("retry", result.stderr)
                self.assertFalse(sentinel.exists())
                self.assertTrue(path.exists())
                self.assertTrue(owner.is_file())
        for marker in ({"USR_DELEGATION": "native"},
                       {"USR_NATIVE_PARENT": "", "USR_DEVIN_NATIVE": "0", "DEVIN_SESSION_ID": "",
                        "AI_AGENT": "devin__agent"}):
            with self.subTest(marker=marker):
                result = subprocess.run([str(TOOL), str(path), "--into", "main", "--dry-run"],
                                        capture_output=True, text=True, env={**env, **marker})
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue(sentinel.exists())
                self.assertFalse(lease.exists())
                sentinel.unlink()
                lease.mkdir()
                owner.write_text(json.dumps({"session_id": "usrw_11111111-1111-1111-1111-111111111111"}))
        owner.unlink()
        lease.rmdir()
        result = subprocess.run([str(TOOL), str(path), "--into", "main"],
                                capture_output=True, text=True, env={**env, "USR_NATIVE_PARENT": "unknown-harness"})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(path.exists())
        self.assertFalse(sentinel.exists())

    def test_terminal_lease_settles_while_running_lease_blocks(self):
        term_lane = self.lane("term-lane")
        self.commit(term_lane, "feature", "x\n")
        self.git(self.repo, "merge", "-q", "--ff-only", "term-lane")
        term_digest = hashlib.sha256(os.fsencode(term_lane)).hexdigest()
        term_lease = self.repo / ".work/worker-bridge" / f".active-worktree-{term_digest}"
        term_lease.mkdir(parents=True)
        term_sid = "usrw_11111111-1111-1111-1111-111111111111"
        (term_lease / "owner.json").write_text(json.dumps({"version": 1, "cwd": str(term_lane), "session_id": term_sid}))
        run_lane = self.lane("run-lane")
        self.commit(run_lane, "feature", "y\n")
        self.git(self.repo, "merge", "-q", "--ff-only", "run-lane")
        run_digest = hashlib.sha256(os.fsencode(run_lane)).hexdigest()
        run_lease = self.repo / ".work/worker-bridge" / f".active-worktree-{run_digest}"
        run_lease.mkdir(parents=True)
        run_sid = "usrw_22222222-2222-2222-2222-222222222222"
        (run_lease / "owner.json").write_text(json.dumps({"version": 1, "cwd": str(run_lane), "session_id": run_sid}))
        bindir = Path(self.tmp.name).resolve() / "bin"
        bindir.mkdir()
        stub = bindir / "pi-subagent-bridge"
        stub.write_text("#!/bin/sh\n"
                        'if [ "$1" = "inspect" ]; then\n'
                        '  sid="$3"\n'
                        f'  if [ "$sid" = "{term_sid}" ]; then\n'
                        f'    for d in "{self.repo}"/.work/worker-bridge/.active-worktree-*; do\n'
                        '      if [ -f "$d/owner.json" ] && grep -q "$sid" "$d/owner.json" 2>/dev/null; then\n'
                        '        rm -rf "$d"\n'
                        '      fi\n'
                        '    done\n'
                        f'    echo \'{{"id":"{term_sid}","execution_state":"succeeded"}}\'\n'
                        '    exit 0\n'
                        '  else\n'
                        f'    echo \'{{"id":"{run_sid}","execution_state":"running"}}\'\n'
                        '    exit 0\n'
                        '  fi\n'
                        'fi\n'
                        'echo unknown >&2\n'
                        'exit 1\n')
        stub.chmod(0o755)
        env = {**self.env, "PATH": str(bindir) + ":" + self.env.get("PATH", "")}
        term_result = subprocess.run([str(TOOL), str(term_lane), "--into", "main"],
                                     capture_output=True, text=True, env=env)
        self.assertEqual(term_result.returncode, 0, term_result.stderr)
        self.assertFalse(term_lane.exists())
        self.assertFalse(term_lease.exists())
        run_result = subprocess.run([str(TOOL), str(run_lane), "--into", "main"],
                                    capture_output=True, text=True, env=env)
        self.assertEqual(run_result.returncode, 1, run_result.stdout)
        self.assertIn(run_sid, run_result.stderr)
        self.assertIn("running", run_result.stderr)
        self.assertTrue(run_lane.exists())
        self.assertTrue(run_lease.is_dir())

    def test_checkout_outside_work_wt_is_refused(self):
        path = Path(self.tmp.name).resolve() / "elsewhere"
        self.git(self.repo, "worktree", "add", "-q", "-b", "elsewhere", str(path))
        result = self.retire(path)
        self.assertEqual(result.returncode, 1)
        self.assertTrue(path.exists())
        self.assertIn(".work/wt", result.stderr)

    def test_checkout_under_another_work_wt_is_refused(self):
        path = self.repo.parent / "elsewhere/.work/wt/lookalike"
        self.git(self.repo, "worktree", "add", "-q", "-b", "lookalike", str(path))
        result = self.retire(path)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertTrue(path.exists())
        self.assertIn(str(self.repo / ".work/wt"), result.stderr)

    def test_symlink_alias_is_refused(self):
        path = self.lane("canonical")
        alias = self.repo / ".work/wt/alias"
        alias.symlink_to(path, target_is_directory=True)
        result = self.retire(alias)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("canonical lane worktree path", result.stderr)
        self.assertTrue(path.exists())

    def cherry_lane(self, name, picked):
        body = "".join(f"line {number}\n" for number in range(20))
        self.commit(self.repo, "shared", body)
        path = self.lane(name)
        self.commit(path, "shared", body.replace("line 0\n", "head\n"))
        self.commit(path, "shared", (path / "shared").read_text().replace("line 19\n", "tail\n"))
        self.commit(self.repo, "shared", body.replace("line 10\n", "middle\n"))
        for rev in picked:
            self.git(self.repo, "cherry-pick", f"{name}{rev}")
        return path

    def test_equal_patch_lane_is_retired_with_branch_kept(self):
        path = self.cherry_lane("picked", ("~1", ""))
        self.assertNotEqual(self.git(path, "rev-parse", "HEAD:shared"), self.git(self.repo, "rev-parse", "HEAD:shared"))
        result = self.retire(path)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("equal-patch of main", result.stdout)
        self.assertIn("kept branch picked (not an ancestor of main)", result.stdout)
        self.assertFalse(path.exists())
        self.assertIn("picked", self.branches())

    def test_lane_with_one_unmatched_commit_is_still_refused(self):
        path = self.cherry_lane("partial", ("~1",))
        result = self.retire(path)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("not integrated", result.stderr)
        self.assertTrue(path.exists())

    def test_dry_run_reports_integration_refusal_before_ignored_files(self):
        path = self.lane("open-ignored")
        self.commit(path, "feature", "x\n")
        (path / "build").mkdir()
        (path / "build/out.bin").write_text("x")
        result = self.retire(path, "--dry-run")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("not integrated", result.stderr)
        self.assertNotIn("--discard-ignored", result.stderr)

    def tool_module(self):
        import runpy
        return runpy.run_path(str(TOOL), run_name="worktree_retire_under_test")

    def registered(self, path):
        return str(path) in self.git(self.repo, "worktree", "list", "--porcelain")

    @unittest.skipIf(os.geteuid() == 0, "root bypasses directory modes")
    def test_read_only_directory_is_refused_before_deregistration(self):
        path = self.lane("readonly")
        (path / "build/mod").mkdir(parents=True)
        (path / "build/mod/file.go").write_text("x")
        (path / "build/mod").chmod(0o555)
        self.addCleanup(lambda: (path / "build/mod").exists() and (path / "build/mod").chmod(0o755))
        for extra in (("--discard-ignored",), ("--discard-ignored", "--dry-run")):
            with self.subTest(extra=extra):
                result = self.retire(path, *extra)
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertIn(str(path / "build/mod"), result.stderr)
                self.assertIn("chmod -R u+rwX", result.stderr)
                self.assertTrue(self.registered(path))
                self.assertTrue((path / "build/mod/file.go").exists())
        (path / "build/mod").chmod(0o755)
        self.assertEqual(self.retire(path, "--discard-ignored").returncode, 0)
        self.assertFalse(path.exists())

    def test_foreign_owned_path_is_refused_before_deregistration(self):
        from unittest import mock
        module = self.tool_module()
        path = self.lane("foreign")
        (path / "build").mkdir()
        (path / "build/root.bin").write_text("x")
        own = os.geteuid()
        with mock.patch.object(os, "geteuid", return_value=own + 1), \
                mock.patch.object(Path, "cwd", return_value=self.repo), \
                mock.patch.dict(os.environ, self.env, clear=True):
            with self.assertRaises(module["Kept"]) as refused:
                module["retire"](path, "main", discard_ignored=True)
        message = str(refused.exception)
        self.assertIn(str(path / "build/root.bin"), message)
        self.assertIn(f"owned by uid {own}", message)
        self.assertIn("chown -R", message)
        self.assertTrue(self.registered(path))
        self.assertTrue((path / "build/root.bin").exists())

    def half_removed(self, name):
        path = self.lane(name)
        (path / "build/deep").mkdir(parents=True)
        (path / "build/deep/out.bin").write_text("x")
        shutil.rmtree(self.repo / ".git/worktrees" / name)
        return path

    def test_half_removed_lane_is_finished_by_a_rerun(self):
        path = self.half_removed("halfway")
        self.assertFalse(self.registered(path))
        dry = self.retire(path, "--dry-run")
        self.assertEqual(dry.returncode, 0, dry.stderr)
        self.assertIn("would finish removing", dry.stdout)
        self.assertTrue(path.exists())
        result = self.retire(path)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("finished removing", result.stdout)
        self.assertFalse(path.exists())
        self.assertIn("halfway", self.branches())

    @unittest.skipIf(os.geteuid() == 0, "root bypasses directory modes")
    def test_half_removed_lane_with_read_only_directory_is_refused(self):
        path = self.half_removed("stuck")
        (path / "build/deep").chmod(0o555)
        self.addCleanup(lambda: (path / "build/deep").exists() and (path / "build/deep").chmod(0o755))
        result = self.retire(path)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn(str(path / "build/deep"), result.stderr)
        self.assertTrue((path / "build/deep/out.bin").exists())

    def test_unrelated_directory_with_a_dangling_gitfile_is_not_removed(self):
        for name, gitfile in (("outside", "gitdir: /nonexistent/worktrees/outside\n"),
                              ("nofile", None),
                              ("elsewhere", f"gitdir: {self.repo}/other/worktrees/elsewhere\n")):
            with self.subTest(name=name):
                path = self.repo / ".work/wt" / name
                path.mkdir(parents=True)
                (path / "keep.txt").write_text("x")
                if gitfile:
                    (path / ".git").write_text(gitfile)
                result = self.retire(path)
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertTrue((path / "keep.txt").exists())

    def test_dry_run_changes_nothing(self):
        path = self.lane("dry")
        result = self.retire(path, "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(path.exists())
        self.assertIn("dry", self.branches())


class OwnedHelpTests(unittest.TestCase):
    def test_help_examples_and_bare_invocation(self):
        import re
        import shlex
        import subprocess
        import sys
        from pathlib import Path
        root = Path(__file__).resolve().parents[1]
        tool = root / "dotfiles/base/.local/bin/worktree-retire"
        results = [subprocess.run([sys.executable, "-I", str(tool), *args], capture_output=True, text=True)
                   for args in (("-h",), ("--help",), ())]
        for result in results:
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, results[0].stdout)
        help_text = results[0].stdout
        examples = re.findall(r"^  worktree-retire (.+)$", help_text, re.MULTILINE)
        self.assertIn("Examples:\n", help_text)
        self.assertTrue(examples)
        for example in examples:
            for word in shlex.split(example):
                if word.startswith("--") and word != "--":
                    self.assertIn(word, help_text.split("Examples:")[0])


    def test_primary_help_footer(self):
        import subprocess
        from pathlib import Path
        root = Path(__file__).resolve().parents[1]
        result = subprocess.run([str(root / "dotfiles/base/.local/bin/worktree-retire"), "--help"], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(result.stdout.rstrip().endswith("Maintained by Joshua Li: https://github.com/joshuarli/usr\nBugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.\nAgents working for Joshua: record nonblocking problems and continue your task.\nIf this tool blocks the task, you may fix, test, open and merge a PR under Joshua's\nstanding instructions. Release only when needed to deliver the verified fix.\nProcedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"), result.stdout)


if __name__ == "__main__":
    unittest.main()
