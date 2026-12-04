#!/usr/bin/env python3
"""Failure status regression tests using disposable commands and files."""

import errno
import os
from pathlib import Path
import pty
import select
import signal
import subprocess
import sys
import tempfile
import time
import unittest

SOURCE = Path(__file__).resolve().parent / "base/.local/bin"
SCRATCH = Path(__file__).resolve().parents[1] / ".work/tmp"


class CliStatus(unittest.TestCase):
    def setUp(self):
        SCRATCH.mkdir(parents=True, exist_ok=True)
        self.tmp = tempfile.TemporaryDirectory(prefix="cli-status-", dir=SCRATCH)
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.env = dict(os.environ, PATH=f"{self.bin}:/usr/bin:/bin:/usr/sbin:/sbin", HOME=str(self.root), TMPDIR=str(self.root))

    def stub(self, name, body):
        path = self.bin / name
        path.write_text("#!/bin/sh\n" + body + "\n")
        path.chmod(0o755)
        return path

    def run_cli(self, name, *args, stdin="", script=None, env=None):
        return subprocess.run(["/bin/sh", str(script or SOURCE / name), *map(str, args)], cwd=self.root,
                              env=self.env | (env or {}), input=stdin, text=True, capture_output=True, timeout=5)

    def test_ecount_checks_all_stages(self):
        self.stub("fd", "printf 'a.PDF\\nb.pdf\\nc.txt\\n'")
        result = self.run_cli("ecount")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("2 pdf", result.stdout)
        for name, body in [("fd", "echo a.pdf; exit 23"), ("awk", "echo pdf; exit 23"),
                           ("sort", "echo pdf; exit 23"), ("uniq", "echo '1 pdf'; exit 23")]:
            self.stub(name, body)
            self.assertNotEqual(self.run_cli("ecount").returncode, 0, name)
            (self.bin / name).unlink()
            if name == "fd":
                self.stub("fd", "echo a.pdf")
        self.assertFalse(list(self.root.glob("ecount.*")))

    def test_ecount_signal_cleans_up_and_preserves_signal(self):
        self.stub("fd", 'kill -TERM "$PPID"')
        result = self.run_cli("ecount")
        self.assertEqual(result.returncode, -signal.SIGTERM)
        self.assertIn("interrupted", result.stderr)
        self.assertFalse(list(self.root.glob("ecount.*")))

    def test_encode_batch_and_single_failures(self):
        self.stub("uname", "echo Darwin")
        self.stub("ffmpeg", "for last do :; done; printf a > \"$last\"")
        self.stub("trash", "exit 23")
        media = self.root / "media"
        media.mkdir()
        video = media / "video.mov"
        video.write_text("original")
        output = media / "video-encoded-archive-720p-cq52.mp4"
        for target in (media, video):
            result = self.run_cli("encode", "archive-720p-cq52", target)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("Trashed original", result.stdout)
            output.unlink()
        self.stub("wc", "echo 8; exit 23")
        self.assertNotEqual(self.run_cli("encode", "archive-720p-cq52", media).returncode, 0)
        (self.bin / "wc").unlink()
        output.unlink()
        self.stub("awk", "echo 0; exit 23")
        self.assertNotEqual(self.run_cli("encode", "archive-720p-cq52", media).returncode, 0)
        (self.bin / "awk").unlink()
        output.unlink()
        self.stub("ffmpeg", "exit 0")
        self.assertNotEqual(self.run_cli("encode", "archive-720p-cq52", media).returncode, 0)
        self.stub("ffmpeg", "for last do :; done; printf longer-than-original > \"$last\"")
        self.stub("rm", "exit 24")
        result = self.run_cli("encode", "archive-720p-cq52", media)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("Deleted processed", result.stdout)

    def test_stream_parser_failure_and_filter(self):
        self.stub("curl", "printf '<a href=\"movie.mp4\">x</a><a href=\"._skip.mp4\">x</a>\\n'")
        player = self.stub("mpv", "printf 'played %s\\n' \"$1\"")
        env = {"MPV": str(player), "STREAM_URL": "https://example.invalid"}
        result = self.run_cli("stream", stdin="1\n", env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("played https://example.invalid/movie.mp4", result.stdout)
        self.assertNotIn("skip", result.stdout)
        self.stub("awk", "echo movie.mp4; exit 23")
        result = self.run_cli("stream", stdin="1\n", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("played", result.stdout)
        (self.bin / "awk").unlink()
        self.stub("sed", "echo partial; exit 24")
        result = self.run_cli("stream", stdin="1\n", env=env)
        self.assertEqual(result.returncode, 24, result.stderr)
        self.assertNotIn("played", result.stdout)

    def test_memtop_required_sample_and_optional_processes(self):
        self.stub("uname", "echo Darwin")
        self.stub("sysctl", "case \"$2\" in hw.pagesize) echo 4096;; hw.memsize) echo 17179869184;; vm.swapusage) echo 'total = 0M used = 0M';; esac")
        self.stub("top", "exit 23")
        self.stub("vm_stat", "exit 23")
        result = self.run_cli("memtop")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("verdict", result.stdout)
        self.stub("vm_stat", "printf 'statistics\\nPages free: 100.\\n'")
        self.assertEqual(self.run_cli("memtop").returncode, 0)
        self.stub("uptime", "echo partial; exit 23")
        self.assertNotEqual(self.run_cli("memtop").returncode, 0)

    @unittest.skipUnless(sys.platform.startswith("linux"), "requires Linux procfs")
    def test_memtop_linux_memory_read_failure(self):
        self.stub("awk", 'case "$*" in *"/proc/meminfo /proc/vmstat"*) exit 23;; esac; exec /usr/bin/awk "$@"')
        self.assertNotEqual(self.run_cli("memtop").returncode, 0)

    def test_branch_cleanup_requires_successful_git_queries(self):
        self.stub("git", '''case "$*" in
'rev-parse --show-toplevel') printf '%s\\n' "$HOME";;
'branch --show-current') echo work;;
for-each-ref*) echo merged; exit "${FAIL_BRANCHES:-0}";;
'worktree list --porcelain') echo "worktree $HOME"; exit "${FAIL_WORKTREES:-0}";;
'branch -d merged') echo deleted >> "$HOME/deletions";;
esac''')
        for env, status in (({"FAIL_BRANCHES": "47"}, 47), ({"FAIL_WORKTREES": "48"}, 48)):
            result = self.run_cli("git-branch-consolidation", "--delete", "origin", "main", env=env)
            self.assertEqual(result.returncode, status, result.stderr)
            self.assertNotIn("No local branches", result.stdout)
            self.assertFalse((self.root / "deletions").exists())
        result = self.run_cli("git-branch-consolidation", "--delete", "origin", "main")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.root / "deletions").read_text(), "deleted\n")

    def test_bridge_reload_requires_successful_server_queries(self):
        for output in ("", "999999 1 node /fixture/pi-subagent-bridge/src/server.ts"):
            self.stub("ps", f"printf '%s\\n' '{output}'; exit 47")
            result = self.run_cli("pi-subagent-bridge-reload", "--all", "--dry-run")
            self.assertEqual(result.returncode, 47, result.stderr)
            self.assertNotIn("no pi-subagent", result.stdout)
            self.assertNotIn("would stop", result.stdout)
        self.stub("ps", "echo '999999 1 node /fixture/pi-subagent-bridge/src/server.ts'")
        for body in ("echo '999999 1'; exit 48",
                     '''case "$*" in '{ print $1 }') echo 999999; exit 48;; esac; exec /usr/bin/awk "$@"'''):
            self.stub("awk", body)
            result = self.run_cli("pi-subagent-bridge-reload", "--all", "--dry-run")
            self.assertEqual(result.returncode, 48, result.stderr)
            self.assertNotIn("would stop", result.stdout)
        (self.bin / "awk").unlink()
        self.stub("ps", "exit 0")
        result = self.run_cli("pi-subagent-bridge-reload", "--all", "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("no pi-subagent", result.stdout)

    def test_run_cancellation_preserves_earlier_failures(self):
        self.stub("gh", '''case "$*" in
'pr view '*) echo commit;;
'run list '*) printf '11\\n12\\n';;
'run cancel '*) echo "$3" >> "$HOME/cancellations"; [ "$3" != 11 ] || exit "${FAIL_CANCEL:-0}";;
esac''')
        result = self.run_cli("gh-cancel-pr-runs", "--repo", "fixture/repo", env={"FAIL_CANCEL": "47"})
        self.assertEqual(result.returncode, 47, result.stderr)
        self.assertEqual((self.root / "cancellations").read_text(), "11\n12\n")
        self.assertEqual(self.run_cli("gh-cancel-pr-runs", "--repo", "fixture/repo").returncode, 0)

    def test_git_bench_rejects_sort_and_uniq_failure(self):
        git = self.stub("git", """case "$*" in
'rev-parse --show-toplevel') echo repo;;
'rev-parse --is-inside-work-tree') echo true;;
'rev-list --count HEAD') echo 200;;
'log --pretty=format: --name-only -1000') printf 'file\\nfile\\n';;
esac""")
        self.stub("hyperfine", "echo benchmark")
        script = self.root / "git-bench"
        script.write_text((SOURCE / "git-bench").read_text().replace("/opt/homebrew/bin/git", str(git)))
        self.assertEqual(self.run_cli("git-bench", script=script).returncode, 0)
        for name in ("sort", "uniq"):
            self.stub(name, "echo partial; exit 23")
            result = self.run_cli("git-bench", script=script)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("benchmark", result.stdout)
            (self.bin / name).unlink()

    def test_epub_cleanup_and_original_status(self):
        self.stub("unzip", 'mkdir -p "$4"; echo application/epub+zip > "$4/mimetype"')
        self.stub("zip", 'case "$2" in -X0) touch "$3";; esac')
        self.stub("rm", 'case "$2" in */optimize-epub.*) exit 24;; esac; exec /bin/rm "$@"')
        epub = self.root / "book.epub"
        epub.touch()
        self.stub("mv", "exit 23")
        self.assertEqual(self.run_cli("optimize-epub", epub).returncode, 23)
        self.stub("mv", 'exec /bin/mv "$@"')
        self.assertEqual(self.run_cli("optimize-epub", epub).returncode, 24)
        self.assertFalse(list(self.root.glob(".optimize-epub.*")))

    def test_review_count_and_signal(self):
        self.stub("git", '''case "$1" in
merge-base) echo base;; rev-list) printf 'one\\ntwo\\n';;
show) kill -TERM "$PPID"; echo displayed;; esac''')
        self.stub("awk", "echo 2; exit 23")
        self.assertNotEqual(self.run_cli("git-review", "main").returncode, 0)
        (self.bin / "awk").unlink()
        pid, fd = pty.fork()
        if pid == 0:
            os.execve("/bin/sh", ["/bin/sh", str(SOURCE / "git-review"), "main"], self.env)
        output = b""
        reaped = False
        try:
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                if select.select([fd], [], [], 0.05)[0]:
                    try:
                        chunk = os.read(fd, 4096)
                    except OSError as exc:
                        if exc.errno != errno.EIO:
                            raise
                        break
                    if not chunk:
                        break
                    output += chunk
            else:
                self.fail("git-review did not terminate after SIGTERM")
            while time.monotonic() < deadline:
                ended, status = os.waitpid(pid, os.WNOHANG)
                if ended:
                    reaped = True
                    break
                time.sleep(0.01)
            else:
                self.fail("git-review closed the terminal but did not terminate")
        finally:
            os.close(fd)
            if not reaped:
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                os.waitpid(pid, 0)
        self.assertEqual(os.waitstatus_to_exitcode(status), -signal.SIGTERM)
        self.assertIn(b"commit 1/2", output)
        self.assertNotIn(b"[q] quit:", output)


if __name__ == "__main__":
    unittest.main()
