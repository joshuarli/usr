##! Commands that a person runs at the terminal: git-review, ecount, stream, freeport, vdl, safari-cloud-tabs and the tmux keys, with the input they meet in everyday use.

use xsh_test

type Fixture = {root: Path, bin: Path}

let source = p".".resolve()?
let tools = fp"{source}/dotfiles/base/.local/bin"
let system_path = "/usr/bin:/bin:/usr/sbin:/sbin"

proc fixture(root: Path) -> Result[Fixture, Error] {
  let bin = fp"{root}/bin"
  bin.mkdir()?
  fp"{root}/tmp".mkdir()?
  Ok(Fixture(root: root, bin: bin))
}

pure environment(f: Fixture) -> Map[Str] {
  {PATH: f"{f.bin}:{system_path}", HOME: f.root.display(), TMPDIR: f"{f.root}/tmp", MPV: "", PAGER: "", GIT_PAGER: "head -n 1",
   GIT_CONFIG_NOSYSTEM: "1", TERM: "xterm"}
}

proc stub(f: Fixture, name: Str, body: Str) -> Result[Unit, Error] {
  xsh_test.write_exec(fp"{f.bin}/{name}", "#!/bin/sh\n" + body + "\n")
}

proc invoke(f: Fixture, script: Path, argv: List[Str] = [], stdin: Str = "") -> Result[xsh_test.Run, Error] {
  xsh_test.exec(["/bin/sh", script.display()] + argv, f.root, overlay: environment(f), input: stdin)
}

proc git(f: Fixture, args: List[Str]) -> Result[Unit, Error] {
  let done = xsh_test.exec(["git", "-c", "user.name=T", "-c", "user.email=t@example.test"] + args, f.root, overlay: environment(f))?
  xsh_test.same_int(f"git {args[0]}: {done.err}", done.code, 0)
}

proc commit(f: Fixture, name: Str, text: Str) -> Result[Unit, Error] {
  fp"{f.root}/{name}".write(text)?
  git(f, ["add", name])?
  git(f, ["commit", "-q", "-m", name])
}

# Leaving the pager inside a long commit ends git with SIGPIPE; the review goes on to its prompt and the next commit.
proc review_goes_on_after_the_pager_is_left(f: Fixture) -> Result[Unit, Error] {
  git(f, ["init", "-q", "-b", "main", "."])?
  commit(f, "base", "base\n")?
  git(f, ["checkout", "-q", "-b", "topic"])?
  commit(f, "long", [f"line {n}\n" for n in range(100000)].join(""))?
  commit(f, "last", "last\n")?
  let pty = unix.open_pty()?
  defer { unix.close_fd(pty.master)? }
  let review = process.command_argv("/bin/sh", ["/bin/sh", fp"{tools}/git-review".display()], cwd: f.root,
                                    env: {key: bytes.from_text(value) for {key, value} in environment(f)})
  let _ = unix.spawn_with_tty(review, pty.name)?
  unix.close_fd(pty.replica)?
  let first = xsh_test.pty_read(pty.master, "quit: ", 200)?
  xsh_test.has("first commit", first.text, "[j/Enter/→] next  [k/←] prev")?
  let _ = unix.write_fd(pty.master, b"j")?
  let second = xsh_test.pty_read(pty.master, "quit: ", 200)?
  xsh_test.has("second commit", second.text, "--- commit 2/2 ---")?
  let _ = unix.write_fd(pty.master, b"q")?
  xsh_test.expect(xsh_test.pty_read(pty.master, "", 200)?.closed, "git-review did not end")
}

proc ecount_reads_only_file_names(f: Fixture) -> Result[Unit, Error] {
  stub(f, "rg", r"printf 'my.app/README\nmy.app/v1.2/main.RS\nsrc/lib.rs\nMakefile\n'")?
  let result = invoke(f, fp"{tools}/ecount")?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.same("counts", result.out.trim(), "2 rs")
}

proc stream_shows_names_and_cleans_up(f: Fixture) -> Result[Unit, Error] {
  stub(f, "curl", r"""cat <<'HTML'
<pre>
<a href="Am%C3%A9lie%20%282001%29.mkv">x</a>
<a href="It%27s%20100%25%20Fine%5C1%0A.mp4">x</a>
</pre>
HTML""")?
  stub(f, "mpv", "echo \"play $1\"")?
  let menu = invoke(f, fp"{tools}/stream", stdin: "1\n")?
  xsh_test.same_int(menu.err, menu.code, 0)?
  xsh_test.same("menu", menu.out, "1) Amélie (2001).mkv\n2) It's 100% Fine\\1%0a.mp4\nplay http://box:8080/Am%C3%A9lie%20%282001%29.mkv\n")?
  stub(f, "fz", "tail -n 1")?
  let picked = invoke(f, fp"{tools}/stream")?
  xsh_test.same("picked", picked.out, "play http://box:8080/It%27s%20100%25%20Fine%5C1%0A.mp4\n")?
  xsh_test.same_int("files left behind", fp"{f.root}/tmp".glob("*")?.len(), 0)
}

# Process 101 is a client of a server on port 8080, as a browser is; it never holds the port here.
proc freeport_leaves_clients_alone(f: Fixture) -> Result[Unit, Error] {
  let freeport = fp"{source}/dotfiles/darwin/.local/bin/freeport"
  stub(f, "ps", "echo \"$2 command\"")?
  stub(f, "lsof", r"""case "$*" in
*LISTEN*) [ ! -e server ] || cat server ;;
*-Fpn*) printf 'p101\nf5\nn127.0.0.1:50123->127.0.0.1:8080\n'; [ ! -e udp ] || printf 'p102\nf3\nn*:8080\n' ;;
*) echo 101 ;;
esac""")?
  let unused = invoke(f, freeport, argv: ["8080"], stdin: "n\n")?
  xsh_test.same("only a client", unused.out, "Nothing listening on port 8080.\n")?
  fp"{f.root}/udp".write("")?
  xsh_test.has("a UDP socket", invoke(f, freeport, argv: ["08080"], stdin: "n\n")?.out, "Kill 102 on port 08080?")?
  fp"{f.root}/udp".remove()?
  let server = xsh_test.hold("60")?
  fp"{f.root}/server".write(f"{server.pid}\n")?
  let freed = invoke(f, freeport, argv: ["8080"], stdin: "y\n")?
  xsh_test.same_int(f"exit: {freed.err}", freed.code, 0)?
  xsh_test.has("the port", freed.out, "Port 8080 is free.")
}

# yt-dlp matches each --sub-langs pattern against the whole language name; YouTube calls the original one en-orig.
proc vdl_asks_for_the_original_subtitles(f: Fixture) -> Result[Unit, Error] {
  fp"{tools}/vdl".copy(to: fp"{f.bin}/vdl")?
  stub(f, "yt-dlp", r"""printf '%s\n' "$@" """)?
  let asked = invoke(f, fp"{f.bin}/vdl", argv: ["https://example.test/watch?v=1"])?
  xsh_test.same_int(asked.err, asked.code, 0)?
  let words = asked.out.lines()
  let at = [n for n in range(words.len()) if words[n] == "--sub-langs"]
  xsh_test.same_int("--sub-langs", at.len(), 1)?
  let wanted = regex.compile(f"^(?:{words[at[0] + 1]})$")?
  xsh_test.expect(wanted.matches("en-orig") and wanted.matches("pt-BR-orig"), "the original language is not asked for")?
  xsh_test.expect(!wanted.matches("en") and !wanted.matches("de"), "translations are asked for")
}

# sqlite3 3.41 and later can be built to take "http%" for a column name.
proc safari_cloud_tabs_quotes_text_as_text(f: Fixture) -> Result[Unit, Error] {
  stub(f, "sqlite3", r"""printf '%s\n' "$2" """)?
  let asked = invoke(f, fp"{source}/dotfiles/darwin/.local/bin/safari-cloud-tabs")?
  xsh_test.same_int(asked.err, asked.code, 0)?
  xsh_test.has("the pattern", asked.out, "LIKE 'http%'")
}

# Without tmux only the bindings' text is checked.
proc tmux_takes_any_window_name(f: Fixture) -> Result[Unit, Error] {
  let config = fp"{source}/dotfiles/base/.config/tmux/tmux.conf".read_text()?
  let named = [line for line in config.lines() if "command-prompt" in line and ("rename-window" in line or "new-window" in line)]
  xsh_test.same_int("prompts for a window name", named.len(), 2)?
  for line in named { xsh_test.has("the name with its quotes escaped", line, r"""\"%%%\" """.trim())? }
  if process.which("tmux") is Err(_) { return Ok() }
  # tmux before 3.5 stops at this option.
  fp"{f.root}/tmux.conf".write([line + "\n" for line in config.lines() if !line.starts_with("set -g extended-keys-format")].join(""))?
  let base = ["tmux", "-S", "s", "-f", "tmux.conf"]
  let pty = unix.open_pty()?
  defer { unix.close_fd(pty.master)? }
  let client = process.command_argv("/usr/bin/env", ["/usr/bin/env"] + base + ["new-session", "sleep 60"], cwd: f.root,
                                    env: {key: bytes.from_text(value) for {key, value} in environment(f)})
  let _ = unix.spawn_with_tty(client, pty.name)?
  unix.close_fd(pty.replica)?
  defer { let _ = xsh_test.exec(base + ["kill-server"], f.root, overlay: environment(f))? }
  xsh_test.has("tmux", xsh_test.pty_read(pty.master, "1:sleep", 200)?.text, "1:sleep")?
  # tmux takes keys that come all at once for a paste.
  for key in "\u{1}rjosh's \"box\"\r\u{1}nit's 2\r" {
    let _ = unix.write_fd(pty.master, bytes.from_text(key))?
    time.sleep(20ms)
  }
  let _ = xsh_test.pty_read(pty.master, "2:it's 2", 200)?
  let listed = xsh_test.exec(base + ["list-windows", "-F", "#W"], f.root, overlay: environment(f))?
  xsh_test.same("window names", listed.out, "josh's \"box\"\nit's 2\n")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let f = fixture(scratch.host_path()?)?
  match name {
    "review-goes-on-after-the-pager-is-left" => review_goes_on_after_the_pager_is_left(f)
    "ecount-reads-only-file-names" => ecount_reads_only_file_names(f)
    "stream-shows-names-and-cleans-up" => stream_shows_names_and_cleans_up(f)
    "freeport-leaves-clients-alone" => freeport_leaves_clients_alone(f)
    "vdl-asks-for-the-original-subtitles" => vdl_asks_for_the_original_subtitles(f)
    "safari-cloud-tabs-quotes-text-as-text" => safari_cloud_tabs_quotes_text_as_text(f)
    "tmux-takes-any-window-name" => tmux_takes_any_window_name(f)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "review-goes-on-after-the-pager-is-left", "ecount-reads-only-file-names", "stream-shows-names-and-cleans-up",
  "freeport-leaves-clients-alone", "vdl-asks-for-the-original-subtitles", "tmux-takes-any-window-name",
  "safari-cloud-tabs-quotes-text-as-text",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
