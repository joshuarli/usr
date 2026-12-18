use xsh_test

type Fixture = {root: Path, bin: Path}
type Stage = {name: Str, body: Str}
type Failure = {env: Map[Str], status: Int}
type Reaped = {pid: Int, status: Status}

let source = p".".resolve()?
let tools = fp"{source}/dotfiles/base/.local/bin"
let system_path = "/usr/bin:/bin:/usr/sbin:/sbin"

pure with_extra(base: Map[Str], extra: Map[Str]) -> Map[Str] {
  var merged = base
  for {key, value} in extra {
    merged[key] = value
  }
  merged
}

pure environment(f: Fixture, extra: Map[Str]) -> Map[Str] {
  with_extra({PATH: f"{f.bin}:{system_path}", HOME: f.root.display(), TMPDIR: f.root.display()}, extra)
}

proc fixture(root: Path) -> Result[Fixture, Error] {
  let bin = fp"{root}/bin"
  bin.mkdir()?
  Ok(Fixture(root: root, bin: bin))
}

proc make_stub(f: Fixture, name: Str, body: Str) -> Result[Path, Error] {
  let location = fp"{f.bin}/{name}"
  xsh_test.write_exec(location, "#!/bin/sh\n" + body + "\n")?
  Ok(location)
}

proc stub(f: Fixture, name: Str, body: Str) -> Result[Unit, Error] {
  let _ = make_stub(f, name, body)?
  Ok()
}

proc unstub(f: Fixture, name: Str) -> Result[Unit, Error] {
  fp"{f.bin}/{name}".unlink()
}

proc invoke(f: Fixture, name: Str, argv: List[Str] = [], stdin: Str = "", script: Path? = null, extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  let target = script ?? fp"{tools}/{name}"
  xsh_test.exec(["/bin/sh", target.display()] + argv, f.root, overlay: environment(f, extra), input: stdin, limit: 30s)
}

proc fails(label: Str, result: xsh_test.Run) -> Result[Unit, Error] {
  xsh_test.expect(result.code != 0, f"{label}: expected a failure status")
}

proc leftovers(f: Fixture, pattern: Str) -> Result[Unit, Error] {
  xsh_test.same_int(f"leftover {pattern}", f.root.glob(pattern)?.len(), 0)
}

proc ecount_checks_all_stages(f: Fixture) -> Result[Unit, Error] {
  stub(f, "fd", r"printf 'a.PDF\nb.pdf\nc.txt\n'")?
  let result = invoke(f, "ecount")?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.has("count", result.out, "2 pdf")?
  let stages = [
    Stage(name: "fd", body: "echo a.pdf; exit 23"), Stage(name: "awk", body: "echo pdf; exit 23"),
    Stage(name: "sort", body: "echo pdf; exit 23"), Stage(name: "uniq", body: "echo '1 pdf'; exit 23"),
  ]
  for stage in stages {
    stub(f, stage.name, stage.body)?
    fails(stage.name, invoke(f, "ecount")?)?
    unstub(f, stage.name)?
    if stage.name == "fd" {
      stub(f, "fd", "echo a.pdf")?
    }
  }
  leftovers(f, "ecount.*")
}

proc ecount_signal_cleans_up_and_preserves_signal(f: Fixture) -> Result[Unit, Error] {
  stub(f, "fd", r"""kill -TERM "$PPID"
""")?
  let result = invoke(f, "ecount")?
  xsh_test.same_int("status", result.code, -15)?
  xsh_test.has("stderr", result.err, "interrupted")?
  leftovers(f, "ecount.*")
}

proc encode_batch_and_single_failures(f: Fixture) -> Result[Unit, Error] {
  stub(f, "uname", "echo Darwin")?
  stub(f, "ffmpeg", r"""for last do :; done; printf a > "$last"
""")?
  stub(f, "trash", "exit 23")?
  let media = fp"{f.root}/media"
  media.mkdir()?
  let video = fp"{media}/video.mov"
  video.write("original")?
  let output = fp"{media}/video-encoded-archive-720p-cq52.mp4"
  for target in [media, video] {
    let result = invoke(f, "encode", ["archive-720p-cq52", target.display()])?
    fails("trash failure", result)?
    xsh_test.lacks("stdout", result.out, "Trashed original")?
    output.unlink()?
  }
  stub(f, "wc", "echo 8; exit 23")?
  fails("wc failure", invoke(f, "encode", ["archive-720p-cq52", media.display()])?)?
  unstub(f, "wc")?
  output.unlink()?
  stub(f, "awk", "echo 0; exit 23")?
  fails("awk failure", invoke(f, "encode", ["archive-720p-cq52", media.display()])?)?
  unstub(f, "awk")?
  output.unlink()?
  stub(f, "ffmpeg", "exit 0")?
  fails("no output", invoke(f, "encode", ["archive-720p-cq52", media.display()])?)?
  stub(f, "ffmpeg", r"""for last do :; done; printf longer-than-original > "$last"
""")?
  stub(f, "rm", "exit 24")?
  let result = invoke(f, "encode", ["archive-720p-cq52", media.display()])?
  fails("rm failure", result)?
  xsh_test.lacks("stdout", result.out, "Deleted processed")
}

proc stream_parser_failure_and_filter(f: Fixture) -> Result[Unit, Error] {
  stub(f, "curl", r"""printf '<a href="movie.mp4">x</a><a href="._skip.mp4">x</a>\n'""")?
  let player = make_stub(f, "mpv", r"""printf 'played %s\n' "$1"
""")?
  let extra: Map[Str] = {MPV: player.display(), STREAM_URL: "https://example.invalid"}
  let first = invoke(f, "stream", stdin: "1\n", extra: extra)?
  xsh_test.same_int(first.err, first.code, 0)?
  xsh_test.has("played", first.out, "played https://example.invalid/movie.mp4")?
  xsh_test.lacks("filtered", first.out, "skip")?
  stub(f, "awk", "echo movie.mp4; exit 23")?
  let second = invoke(f, "stream", stdin: "1\n", extra: extra)?
  fails("awk failure", second)?
  xsh_test.lacks("played", second.out, "played")?
  unstub(f, "awk")?
  stub(f, "sed", "echo partial; exit 24")?
  let third = invoke(f, "stream", stdin: "1\n", extra: extra)?
  xsh_test.same_int(third.err, third.code, 24)?
  xsh_test.lacks("played", third.out, "played")
}

proc memtop_required_sample_and_optional_processes(f: Fixture) -> Result[Unit, Error] {
  stub(f, "uname", "echo Darwin")?
  stub(f, "sysctl", r"""case "$2" in hw.pagesize) echo 4096;; hw.memsize) echo 17179869184;; vm.swapusage) echo 'total = 0M used = 0M';; esac""")?
  stub(f, "top", "exit 23")?
  stub(f, "vm_stat", "exit 23")?
  let result = invoke(f, "memtop")?
  fails("vm_stat failure", result)?
  xsh_test.lacks("verdict", result.out, "verdict")?
  stub(f, "vm_stat", r"printf 'statistics\nPages free: 100.\n'")?
  xsh_test.same_int("with sample", invoke(f, "memtop")?.code, 0)?
  stub(f, "uptime", "echo partial; exit 23")?
  fails("uptime failure", invoke(f, "memtop")?)
}

proc memtop_linux_memory_read_failure(f: Fixture) -> Result[Unit, Error] {
  stub(f, "awk", r"""case "$*" in *"/proc/meminfo /proc/vmstat"*) exit 23;; esac; exec /usr/bin/awk "$@"
""")?
  fails("meminfo failure", invoke(f, "memtop")?)
}

proc branch_cleanup_requires_successful_git_queries(f: Fixture) -> Result[Unit, Error] {
  stub(f, "git", r"""case "$*" in
'rev-parse --show-toplevel') printf '%s\n' "$HOME";;
'branch --show-current') echo work;;
for-each-ref*) echo merged; exit "${FAIL_BRANCHES:-0}";;
'worktree list --porcelain') echo "worktree $HOME"; exit "${FAIL_WORKTREES:-0}";;
'branch -d merged') echo deleted >> "$HOME/deletions";;
esac""")?
  let deletions = fp"{f.root}/deletions"
  for failure in [Failure(env: {FAIL_BRANCHES: "47"}, status: 47), Failure(env: {FAIL_WORKTREES: "48"}, status: 48)] {
    let result = invoke(f, "git-branch-consolidation", ["--delete", "origin", "main"], extra: failure.env)?
    xsh_test.same_int(result.err, result.code, failure.status)?
    xsh_test.lacks("stdout", result.out, "No local branches")?
    xsh_test.expect(!deletions.exists()?, "deleted a branch after a failed query")?
  }
  let result = invoke(f, "git-branch-consolidation", ["--delete", "origin", "main"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.same("deletions", deletions.read_text()?, "deleted\n")
}

proc bridge_reload_requires_successful_server_queries(f: Fixture) -> Result[Unit, Error] {
  for output in ["", "999999 1 node /fixture/subagent-bridge/src/server.ts"] {
    stub(f, "ps", f"printf '%s\\n' '{output}'; exit 47")?
    let result = invoke(f, "subagent-bridge-reload", ["--all", "--dry-run"])?
    xsh_test.same_int(result.err, result.code, 47)?
    xsh_test.lacks("stdout", result.out, "no subagent-bridge server")?
    xsh_test.lacks("stdout", result.out, "would stop")?
  }
  stub(f, "ps", "echo '999999 1 node /fixture/subagent-bridge/src/server.ts'")?
  for body in ["echo '999999 1'; exit 48",
               r"""case "$*" in '{ print $1 }') echo 999999; exit 48;; esac; exec /usr/bin/awk "$@"
"""] {
    stub(f, "awk", body)?
    let result = invoke(f, "subagent-bridge-reload", ["--all", "--dry-run"])?
    xsh_test.same_int(result.err, result.code, 48)?
    xsh_test.lacks("stdout", result.out, "would stop")?
  }
  unstub(f, "awk")?
  stub(f, "ps", "exit 0")?
  let result = invoke(f, "subagent-bridge-reload", ["--all", "--dry-run"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.has("stdout", result.out, "no subagent-bridge server")
}

proc run_cancellation_preserves_earlier_failures(f: Fixture) -> Result[Unit, Error] {
  stub(f, "gh", r"""case "$*" in
'pr view '*) echo commit;;
'run list '*) printf '11\n12\n';;
'run cancel '*) echo "$3" >> "$HOME/cancellations"; [ "$3" != 11 ] || exit "${FAIL_CANCEL:-0}";;
esac""")?
  let result = invoke(f, "gh-cancel-pr-runs", ["--repo", "fixture/repo"], extra: {FAIL_CANCEL: "47"})?
  xsh_test.same_int(result.err, result.code, 47)?
  xsh_test.same("cancellations", fp"{f.root}/cancellations".read_text()?, "11\n12\n")?
  xsh_test.same_int("without failure", invoke(f, "gh-cancel-pr-runs", ["--repo", "fixture/repo"])?.code, 0)
}

proc git_bench_rejects_sort_and_uniq_failure(f: Fixture) -> Result[Unit, Error] {
  let git = make_stub(f, "git", r"""case "$*" in
'rev-parse --show-toplevel') echo repo;;
'rev-parse --is-inside-work-tree') echo true;;
'rev-list --count HEAD') echo 200;;
'log --pretty=format: --name-only -1000') printf 'file\nfile\n';;
esac""")?
  stub(f, "hyperfine", "echo benchmark")?
  let script = fp"{f.root}/git-bench"
  script.write(fp"{tools}/git-bench".read_text()?.replace("/opt/homebrew/bin/git", with: git.display()))?
  xsh_test.same_int("baseline", invoke(f, "git-bench", script: script)?.code, 0)?
  for name in ["sort", "uniq"] {
    stub(f, name, "echo partial; exit 23")?
    let result = invoke(f, "git-bench", script: script)?
    fails(name, result)?
    xsh_test.lacks("stdout", result.out, "benchmark")?
    unstub(f, name)?
  }
  Ok()
}

proc epub_cleanup_and_original_status(f: Fixture) -> Result[Unit, Error] {
  stub(f, "unzip", r"""mkdir -p "$4"; echo application/epub+zip > "$4/mimetype"
""")?
  stub(f, "zip", r"""case "$2" in -X0) touch "$3";; esac""")?
  stub(f, "rm", r"""case "$2" in */optimize-epub.*) exit 24;; esac; exec /bin/rm "$@"
""")?
  let epub = fp"{f.root}/book.epub"
  epub.touch()?
  stub(f, "mv", "exit 23")?
  xsh_test.same_int("mv failure", invoke(f, "optimize-epub", [epub.display()])?.code, 23)?
  stub(f, "mv", r"""exec /bin/mv "$@"
""")?
  xsh_test.same_int("rm failure", invoke(f, "optimize-epub", [epub.display()])?.code, 24)?
  leftovers(f, ".optimize-epub.*")
}

proc review_count_and_signal(f: Fixture) -> Result[Unit, Error] {
  stub(f, "git", r"""case "$1" in
merge-base) echo base;; rev-list) printf 'one\ntwo\n';;
show) kill -TERM "$PPID"; echo displayed;; esac""")?
  stub(f, "awk", "echo 2; exit 23")?
  fails("awk failure", invoke(f, "git-review", ["main"])?)?
  unstub(f, "awk")?
  let pty = unix.open_pty()?
  defer { unix.close_fd(pty.master)? }
  let review = process.command_argv("/bin/sh", ["/bin/sh", fp"{tools}/git-review".display(), "main"], cwd: f.root,
                                    env: {key: bytes.from_text(value) for {key, value} in environment(f, {})})
  let child = unix.spawn_with_tty(review, pty.name)?
  unix.close_fd(pty.replica)?
  var output = ""
  var closed = false
  for _ in range(200) {
    break when closed
    let events = unix.poll_fd(pty.master, ["readable"], 50)?
    if "readable" in events {
      match unix.read_fd(pty.master, 4096) {
        Ok(chunk) => {
          if chunk.is_empty() { closed = true } else { output += chunk.utf8()? }
        }
        Err(_) => { closed = true }
      }
    } else if "hangup" in events {
      closed = true
    }
  }
  xsh_test.expect(closed, "git-review did not terminate after SIGTERM")?
  var ended: List[Reaped] = []
  for _ in range(200) {
    ended = [event for event in unix.reap_child_events()? if event.pid == child.pid]
    break when ended.len() > 0
    time.sleep(25ms)?
  }
  xsh_test.same_int("reaped children", ended.len(), 1)?
  xsh_test.killed_by("git-review", ended[0].status, 15)?
  xsh_test.has("output", output, "commit 1/2")?
  xsh_test.lacks("output", output, "[q] quit:")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let f = fixture(scratch.host_path()?)?
  match name {
    "ecount-checks-all-stages" => ecount_checks_all_stages(f)
    "ecount-signal-cleans-up-and-preserves-signal" => ecount_signal_cleans_up_and_preserves_signal(f)
    "encode-batch-and-single-failures" => encode_batch_and_single_failures(f)
    "stream-parser-failure-and-filter" => stream_parser_failure_and_filter(f)
    "memtop-required-sample-and-optional-processes" => memtop_required_sample_and_optional_processes(f)
    "memtop-linux-memory-read-failure" => {
      let host = run.text uname -s
      if host.trim() != "Linux" {
        print "SKIP requires Linux procfs"
        return Ok()
      }
      memtop_linux_memory_read_failure(f)
    }
    "branch-cleanup-requires-successful-git-queries" => branch_cleanup_requires_successful_git_queries(f)
    "bridge-reload-requires-successful-server-queries" => bridge_reload_requires_successful_server_queries(f)
    "run-cancellation-preserves-earlier-failures" => run_cancellation_preserves_earlier_failures(f)
    "git-bench-rejects-sort-and-uniq-failure" => git_bench_rejects_sort_and_uniq_failure(f)
    "epub-cleanup-and-original-status" => epub_cleanup_and_original_status(f)
    "review-count-and-signal" => review_count_and_signal(f)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "ecount-checks-all-stages", "ecount-signal-cleans-up-and-preserves-signal", "encode-batch-and-single-failures",
  "stream-parser-failure-and-filter", "memtop-required-sample-and-optional-processes", "memtop-linux-memory-read-failure",
  "branch-cleanup-requires-successful-git-queries", "bridge-reload-requires-successful-server-queries",
  "run-cancellation-preserves-earlier-failures", "git-bench-rejects-sort-and-uniq-failure",
  "epub-cleanup-and-original-status", "review-count-and-signal",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
