use xsh_test

type Fixture = {root: Path, bin: Path}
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
  with_extra({PATH: f"{f.bin}:{system_path}", HOME: f.root.display(), TMPDIR: f.root.display(),
              XSH_PREPARED_CACHE: f"{f.root}/.cache/xsh-prepared"}, extra)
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
  let cache = env.get_or("SYNC_XSH_CACHE", f"{source}/.work/tmp/repo-commands-xsh-cache")?
  for name in ["rg", "awk", "sort", "uniq"] { stub(f, name, "exit 23")? }
  for name in ["a.PDF", "b.pdf", "c.txt"] { (f.root / name).write("") }
  let result = invoke(f, "ecount", extra: {SYNC_XSH_CACHE: cache})?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.has("count", result.out, "2 pdf")?
  xsh_test.same("numeric order", result.out.trim(), "1 txt\n      2 pdf")?
  let check = run.capture --bytes SYNC_XSH_CACHE=$cache sh fp"{tools}/ecount" --help
  xsh_test.expect(check.status.ok and b"Ctrl-C" in check.stdout, "missing interrupt contract")?
  let raw = bytes.concat([f.root.bytes(), b"/line\nname.\xffZ"]) as Path
  match raw.write("") {
    Ok(_) => {
      cd (f.root) {
        let listing = run.capture --bytes SYNC_XSH_CACHE=$cache sh fp"{tools}/ecount"
        xsh_test.expect(listing.status.ok and b"1 \xffz\n" in listing.stdout, "lost raw suffix")?
      }
      raw.unlink()
    }
    Err(_) => {
      # APFS refuses file names that are not valid UTF-8, so the raw suffix case runs only where the filesystem accepts them.
      eprint "skip raw-byte file name: the filesystem refuses it"
    }
  }
  let invalid = invoke(f, "ecount", ["--unknown"], extra: {SYNC_XSH_CACHE: cache})?
  xsh_test.same_int("bad argument", invalid.code, 2)?
  let blocked = f.root / "unreadable"
  blocked.mkdir()
  (blocked / "lost.txt").write("data")
  blocked.chmod(0o000)
  defer { blocked.chmod(0o700) }
  let unreadable = invoke(f, "ecount", extra: {SYNC_XSH_CACHE: cache})?
  fails("incomplete walk", unreadable)?
  xsh_test.same("partial count", unreadable.out, "")?
  leftovers(f, "ecount.*")
}

proc ecount_signal_cleans_up_and_preserves_signal(f: Fixture) -> Result[Unit, Error] {
  let cache = env.get_or("SYNC_XSH_CACHE", f"{source}/.work/tmp/repo-commands-xsh-cache")?
  let variables = environment(f, {SYNC_XSH_CACHE: cache})
  let err = f.root / "stderr"
  fs.mkfifo(f.root / ".rgignore", 0o600)?
  let words = ["/bin/sh", (tools / "ecount").display()]
  let child = spawn process.command_argv("/bin/sh", words, cwd: f.root, stderr: err,
    env: {key: bytes.from_text(value) for {key, value} in variables})?
  defer { let _ = child.cancel(kill_after: 100ms) }
  # Opening the writer waits until the walker is reading its ignore file.
  let sent = xsh_test.exec(["/bin/sh", "-c", r"""exec 3>.rgignore; kill -TERM "$1" """, "signal", f"{child.pid}"],
    f.root, limit: 30s)?
  xsh_test.same_int("send TERM", sent.code, 0)?
  guard let ended = process.wait_timeout([child], 10s)? else { return Err(xsh_test.TestError.Failed("ecount did not stop")) }
  xsh_test.killed_by("ecount", ended.status, 15)?
  xsh_test.has("stderr", err.read_text()?, "interrupted")?
  leftovers(f, "ecount.*")
}

proc encode_batch_and_single_failures(f: Fixture) -> Result[Unit, Error] {
  stub(f, "uname", "echo Darwin")?
  stub(f, "ffmpeg", r"""for last do :; done; printf a > "$last"
""")?
  stub(f, "ffprobe", "echo 60.040000")?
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
  xsh_test.expect(!output.exists()?, "wc failure left a result that later runs skip")?
  stub(f, "awk", "echo 0; exit 23")?
  let second = fp"{media}/another.mov"
  second.write("original")?
  let both = invoke(f, "encode", ["archive-720p-cq52", media.display()])?
  fails("awk failure", both)?
  xsh_test.same_int("videos tried", [line for line in both.out.lines() if line.starts_with("Encoding: ")].len(), 2)?
  let names = [entry.name for entry in fs.children(media)?] |> sort()
  xsh_test.same("files after two failures", names.join(separator: " "), "another.mov video.mov")?
  second.unlink()?
  unstub(f, "awk")?
  xsh_test.expect(!output.exists()?, "awk failure left a result that later runs skip")?
  stub(f, "ffmpeg", "exit 0")?
  fails("no output", invoke(f, "encode", ["archive-720p-cq52", media.display()])?)?
  stub(f, "ffmpeg", r"""for last do :; done; printf longer-than-original > "$last"
""")?
  stub(f, "rm", "exit 24")?
  let result = invoke(f, "encode", ["archive-720p-cq52", media.display()])?
  fails("rm failure", result)?
  xsh_test.lacks("stdout", result.out, "Deleted processed")
}

# ffmpeg exits 0 for a source that is cut short or damaged, so its exit code alone must not cost the original.
proc encode_keeps_an_original_it_could_not_read_whole(f: Fixture) -> Result[Unit, Error] {
  stub(f, "uname", "echo Darwin")?
  stub(f, "trash", f"printf '%s\\n' \"$1\" >> '{f.root}/trashed'")?
  let media = fp"{f.root}/media"
  media.mkdir()?
  let video = fp"{media}/video.mov"
  let output = fp"{media}/video-encoded-archive-720p-cq52.mp4"
  let trashed = fp"{f.root}/trashed"
  let encoder = r"""for last do :; done; printf a > "$last"
"""
  let probe = r"""for last do :; done; case $last in *.mov) echo SOURCE ;; *) echo RESULT ;; esac"""
  for {errors, source, result, message} in [
    {errors: "echo 'File ended prematurely' >&2", source: "60.0", result: "60.0", message: "ffmpeg reported errors"},
    {errors: "", source: "60.9", result: "30.0", message: "the result has 30 of 60 seconds"},
    {errors: "", source: "60.0", result: "N/A", message: "the result has 0 of 60 seconds"},
  ] {
    video.write("original")?
    stub(f, "ffmpeg", encoder + errors)?
    stub(f, "ffprobe", probe.replace("SOURCE", with: source).replace("RESULT", with: result))?
    let ran = invoke(f, "encode", ["archive-720p-cq52", media.display()])?
    fails(message, ran)?
    xsh_test.has("message", ran.err, f"Kept both files ({message})")?
    xsh_test.expect(video.exists()? and output.exists()? and !trashed.exists()?, f"{message}: the original was trashed or the result removed")?
    output.unlink()?
  }
  for {source, result} in [{source: "60.9", result: "59.1"}, {source: "N/A", result: "30.0"}] {
    stub(f, "ffmpeg", encoder)?
    stub(f, "ffprobe", probe.replace("SOURCE", with: source).replace("RESULT", with: result))?
    let ran = invoke(f, "encode", ["archive-720p-cq52", video.display()])?
    xsh_test.same_int(f"source {source}: {ran.err}", ran.code, 0)?
    xsh_test.same("trashed", trashed.read_text()?, f"{video.resolve()?}\n")?
    trashed.unlink()?
    output.unlink()?
  }
  xsh_test.expect([entry.name for entry in fs.children(media)?] == ["video.mov"], "a working folder was left behind")
}

# An interrupted run must stop, and must not leave part of a video under the name that later runs skip.
proc encode_interrupt_stops_the_batch(f: Fixture) -> Result[Unit, Error] {
  stub(f, "uname", "echo Darwin")?
  stub(f, "ffprobe", "echo 60.0")?
  stub(f, "trash", f": > '{f.root}/trashed'")?
  # As at a terminal: both get the signal, and ffmpeg ends its file and exits with a code of its own.
  stub(f, "ffmpeg", f"for last do :; done; printf a > \"$last\"; echo run >> '{f.root}/runs'; kill -INT $PPID; exit 255")?
  let media = fp"{f.root}/media"
  media.mkdir()?
  for name in ["a.mov", "b.mov"] { fp"{media}/{name}".write("original")? }
  let ran = invoke(f, "encode", ["archive-720p-cq52", media.display()])?
  xsh_test.same_int(f"exit: {ran.err}", ran.code, 130)?
  xsh_test.same("ffmpeg runs", fp"{f.root}/runs".read_text()?, "run\n")?
  let names = [entry.name for entry in fs.children(media)?] |> sort()
  xsh_test.same("files", names.join(separator: " "), "a.mov b.mov")?
  xsh_test.expect(!fp"{f.root}/trashed".exists()?, "an original was trashed")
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
  for command in ["xsh /fixture/subagent-bridge/src/mcp.xsh", "node /fixture/subagent-bridge/src/server.ts"] {
    stub(f, "ps", f"case \"$*\" in *command=*-p*|*-p*command=*) echo client;; *) echo '999999 1 {command}';; esac")?
    let listed = invoke(f, "subagent-bridge-reload", ["--all", "--dry-run"])?
    xsh_test.same_int(listed.err, listed.code, 0)?
    xsh_test.has(command, listed.out, "would stop server 999999 (client 1")?
  }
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

proc epub_batch(f: Fixture) -> Result[Unit, Error] {
  stub(f, "rg", "exit 99")?
  stub(f, "xargs", "exit 98")?
  let help = invoke(f, "optimize-epubs", ["--help"])?
  xsh_test.has("usage", help.out, "optimize-epubs DIRECTORY")?
  xsh_test.has("interrupt", help.out, "130 in a shell")?
  xsh_test.has("footer", help.out, "Maintained by Joshua Li")?
  let bare = invoke(f, "optimize-epubs")?
  xsh_test.same_int("bare help", bare.code, 0)?
  xsh_test.same("bare", bare.out, help.out)?
  xsh_test.same_int("extra operand", invoke(f, "optimize-epubs", ["books", "books"])?.code, 2)?
  xsh_test.same("short", invoke(f, "optimize-epubs", ["-h"])?.out, help.out)?
  let digest = hash.sha256(fp"{source}/tools/repo-commands/optimize_epubs.xsh")?.hex().byte_slice(0, length: 16)
  xsh_test.same("version", invoke(f, "optimize-epubs", ["--version"])?.out, f"optimize-epubs 1 (source sha256 {digest})\n")?
  stub(f, "optimize-epub", r"""
printf '%s:%s\n' "$IMG_MEMORY_BUDGET" "$1"
exit "${BOOK_EXIT:-0}"
""")?
  let folder = fp"{f.root}/books"
  folder.mkdir()?
  let empty = invoke(f, "optimize-epubs", ["books"])?
  xsh_test.same_int(empty.err, empty.code, 0)?
  xsh_test.same("empty batch", empty.out, "")?
  fp"{folder}/.rgignore".write("ignored.epub\n")?
  fp"{folder}/.fdignore".write("a b.EpUb\n")?
  for name in ["a b.EpUb", "ignored.epub", ".hidden.epub", "a-optimized.epub", "other.zip"] {
    fp"{folder}/{name}".write("")?
  }
  let result = invoke(f, "optimize-epubs", ["books"], extra: {IMG_MEMORY_BUDGET: ""})?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.same("selected books", result.out, "536870912:books/a b.EpUb\n")?
  let limited = invoke(f, "optimize-epubs", ["books"], extra: {IMG_MEMORY_BUDGET: "123", BOOK_EXIT: "7"})?
  xsh_test.same("custom budget", limited.out, "123:books/a b.EpUb\n")?
  xsh_test.same_int("child failure", limited.code, 123)?
  xsh_test.same_int("fatal child failure", invoke(f, "optimize-epubs", ["books"], extra: {BOOK_EXIT: "255"})?.code, 124)?
  for jobs in ["-1", "0", "a", "+2"] {
    xsh_test.same_int("invalid jobs", invoke(f, "optimize-epubs", ["books"], extra: {OPTIMIZE_EPUB_JOBS: jobs})?.code, 2)?
  }
  xsh_test.same_int("invalid root", invoke(f, "optimize-epubs", ["missing"])?.code, 2)?
  fp"{folder}/next.epub".write("")?
  stub(f, "optimize-epub", r"""
set -eu
cd "$SCENARIO"
if mkdir first 2>/dev/null; then
  trap 'echo stopped >>events; exit 0' INT TERM QUIT
  mkfifo pending
  exec 3<>pending
  echo started >>events
  echo ready >ready
  read -r line <&3
else
  read -r line <ready
  echo second >>events
  if [ "$SCENARIO" = fatal ]; then exit 255; fi
  trap 'exit 0' INT TERM QUIT
  exec 3<>pending
  kill -"$SCENARIO" "$PPID"
  read -r line <&3
fi
""")?
  for scenario in ["fatal", "INT", "TERM", "QUIT"] {
    let dir = fp"{f.root}/{scenario}"
    dir.mkdir()?
    let fifo = run.capture --text mkfifo f"{dir}/ready"
    xsh_test.same_int("control pipe", fifo.status.shell_code()?, 0)?
    let stopped = invoke(f, "optimize-epubs", ["books"], extra: {OPTIMIZE_EPUB_JOBS: "2", SCENARIO: scenario})?
    let expected = if scenario == "fatal" { 124 } else if scenario == "TERM" { -15 } else if scenario == "INT" { -2 } else { -3 }
    if scenario != "fatal" { xsh_test.has("interrupt", stopped.err, "optimize-epubs: interrupted")? }
    xsh_test.same_int(stopped.err, stopped.code, expected)?
    xsh_test.same("cancel sibling", fp"{dir}/events".read_text()?, "started\nsecond\nstopped\n")?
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
    "encode-keeps-an-original-it-could-not-read-whole" => encode_keeps_an_original_it_could_not_read_whole(f)
    "encode-interrupt-stops-the-batch" => encode_interrupt_stops_the_batch(f)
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
    "bridge-reload-requires-successful-server-queries" => bridge_reload_requires_successful_server_queries(f)
    "run-cancellation-preserves-earlier-failures" => run_cancellation_preserves_earlier_failures(f)
    "git-bench-rejects-sort-and-uniq-failure" => git_bench_rejects_sort_and_uniq_failure(f)
    "epub-batch" => epub_batch(f)
    "epub-cleanup-and-original-status" => epub_cleanup_and_original_status(f)
    "review-count-and-signal" => review_count_and_signal(f)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "ecount-checks-all-stages", "ecount-signal-cleans-up-and-preserves-signal", "encode-batch-and-single-failures",
  "encode-keeps-an-original-it-could-not-read-whole", "encode-interrupt-stops-the-batch",
  "stream-parser-failure-and-filter", "memtop-required-sample-and-optional-processes", "memtop-linux-memory-read-failure",
  "bridge-reload-requires-successful-server-queries",
  "run-cancellation-preserves-earlier-failures", "git-bench-rejects-sort-and-uniq-failure",
  "epub-batch", "epub-cleanup-and-original-status", "review-count-and-signal",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
