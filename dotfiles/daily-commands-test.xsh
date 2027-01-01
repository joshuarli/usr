##! Commands that a person runs at the terminal: git-review, ecount, stream, freeport, vdl, mdl, safari-cloud-tabs, optimize-epub, git-bench, git-tune, git push, the tmux keys and the Tailscale policy, with the input they meet in everyday use.

use xsh_test

type Fixture = {root: Path, bin: Path}

let source = p".".resolve()?
let tools = fp"{source}/dotfiles/base/.local/bin"
let system_path = "/usr/bin:/bin:/usr/sbin:/sbin"
let xsh_cache = env.get_or("SYNC_XSH_CACHE", f"{source}/.work/tmp/repo-commands-xsh-cache")?
let xsh_prepared = f"{source}/.work/tmp/repo-commands-xsh-prepared"

proc fixture(root: Path) -> Result[Fixture, Error] {
  let bin = fp"{root}/bin"
  bin.mkdir()?
  fp"{root}/tmp".mkdir()?
  Ok(Fixture(root: root, bin: bin))
}

pure environment(f: Fixture) -> Map[Str] {
  {PATH: f"{f.bin}:{system_path}", HOME: f.root.display(), TMPDIR: f"{f.root}/tmp", SYNC_XSH_CACHE: xsh_cache, XSH_PREPARED_CACHE: xsh_prepared,
   MPV: "", PAGER: "", GIT_PAGER: "head -n 1", GIT_CONFIG_NOSYSTEM: "1", GIT_CONFIG_GLOBAL: f"{f.root}/.gitconfig", TERM: "xterm"}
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

# The commits that git-review shows, as the numbers of its headings and the subjects below them.
proc reviewed(f: Fixture) -> Result[Str, Error] {
  let pty = unix.open_pty()?
  defer { unix.close_fd(pty.master)? }
  let review = process.command_argv("/bin/sh", ["/bin/sh", fp"{tools}/git-review".display()], cwd: f.root,
                                    env: {key: bytes.from_text(value) for {key, value} in environment(f)})
  let _ = unix.spawn_with_tty(review, pty.name)?
  unix.close_fd(pty.replica)?
  let first = xsh_test.pty_read(pty.master, "quit: ", 200)?
  if !first.closed { let _ = unix.write_fd(pty.master, b"q")? }
  Ok(first.text)
}

# A fetch moves origin/main and leaves the local main behind, so others' merged commits are no part of the review.
proc review_starts_at_the_remote_branch(f: Fixture) -> Result[Unit, Error] {
  git(f, ["init", "-q", "-b", "main", "."])?
  commit(f, "base", "base\n")?
  git(f, ["checkout", "-q", "-b", "topic"])?
  commit(f, "theirs", "theirs\n")?
  git(f, ["update-ref", "refs/remotes/origin/main", "HEAD"])?
  commit(f, "mine", "mine\n")?
  let topic = reviewed(f)?
  xsh_test.has("only the branch's own commit", topic, "--- commit 1/1 ---")?
  xsh_test.lacks("a commit that origin/main has", topic, "theirs")?
  git(f, ["checkout", "-q", "-B", "main"])?
  xsh_test.has("unpushed commit on main", reviewed(f)?, "--- commit 1/1 ---")?
  git(f, ["update-ref", "refs/remotes/origin/main", "HEAD"])?
  xsh_test.has("nothing to review", reviewed(f)?, "No commits between origin/main and HEAD.")
}

proc ecount_reads_only_file_names(f: Fixture) -> Result[Unit, Error] {
  stub(f, "rg", "exit 23")?
  (f.root / "my.app/v1.2").mkdir(true)?
  for name in ["my.app/README", "my.app/v1.2/main.RS", "lib.rs", "Makefile", ".hidden.txt", "skip.pdf"] {
    (f.root / name).write("")
  }
  (f.root / ".rgignore").write("skip.pdf\n")
  (f.root / ".fdignore").write("lib.rs\n")
  let result = xsh_test.exec(["/bin/sh", (tools / "ecount").display()], f.root, overlay: environment(f), limit: 180s)?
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

proc vdl_and_mdl_save_into_the_current_folder(f: Fixture) -> Result[Unit, Error] {
  let missing = invoke(f, fp"{tools}/vdl", argv: ["https://youtu.be/1"])?
  xsh_test.same_int("without dl", missing.code, 1)?
  xsh_test.has("the missing command", missing.err, "repos/extensions/dl is missing")?
  fp"{f.root}/repos/extensions".mkdir(parents: true)?
  xsh_test.write_exec(fp"{f.root}/repos/extensions/dl", "#!/bin/sh\nprintf '<%s>' \"$@\"\n")?
  let video = invoke(f, fp"{tools}/vdl", argv: ["https://youtu.be/1?a=b c", "--max-height", "480"])?
  xsh_test.same_int(video.err, video.code, 0)?
  xsh_test.same("vdl", video.out, "<youtube><download><https://youtu.be/1?a=b c><--max-height><480><--out><.>")?
  let music = invoke(f, fp"{tools}/mdl", argv: ["https://youtu.be/1"])?
  xsh_test.same_int(music.err, music.code, 0)?
  xsh_test.same("mdl", music.out, "<youtube><download><https://youtu.be/1><--audio><--out><.>")
}

# sqlite3 3.41 and later can be built to take "http%" for a column name.
proc safari_cloud_tabs_quotes_text_as_text(f: Fixture) -> Result[Unit, Error] {
  stub(f, "sqlite3", r"""printf '%s\n' "$2" """)?
  let asked = invoke(f, fp"{source}/dotfiles/darwin/.local/bin/safari-cloud-tabs")?
  xsh_test.same_int(asked.err, asked.code, 0)?
  xsh_test.has("the pattern", asked.out, "LIKE 'http%'")
}

# Types `keys` into tmux with the tracked configuration, waits for `shown`, and returns what `query` prints.
proc tmux_typing(f: Fixture, keys: Str, shown: Str, query: List[Str]) -> Result[Str, Error] {
  let config = fp"{source}/dotfiles/base/.config/tmux/tmux.conf".read_text()?
  # tmux before 3.5 stops at this option.
  fp"{f.root}/tmux.conf".write([line + "\n" for line in config.lines() if !line.starts_with("set -g extended-keys-format")].join(""))?
  let base = [process.which("tmux")?.display(), "-S", "s", "-f", "tmux.conf"]
  let pty = unix.open_pty()?
  defer { unix.close_fd(pty.master)? }
  let client = process.command_argv("/usr/bin/env", ["/usr/bin/env"] + base + ["new-session", "sleep 60"], cwd: f.root,
                                    env: {key: bytes.from_text(value) for {key, value} in environment(f)})
  let _ = unix.spawn_with_tty(client, pty.name)?
  unix.close_fd(pty.replica)?
  defer { let _ = xsh_test.exec(base + ["kill-server"], f.root, overlay: environment(f))? }
  xsh_test.has("tmux", xsh_test.pty_read(pty.master, "1:sleep", 200)?.text, "1:sleep")?
  # tmux takes keys that come all at once for a paste.
  for key in keys {
    let _ = unix.write_fd(pty.master, bytes.from_text(key))?
    time.sleep(20ms)
  }
  let _ = xsh_test.pty_read(pty.master, shown, 200)?
  Ok(xsh_test.exec(base + query, f.root, overlay: environment(f))?.out)
}

pure tmux_prompts(config: Str, commands: List[Str]) -> List[Str] {
  [line for line in config.lines() if "command-prompt" in line and ([command for command in commands if command in line].len() > 0)]
}

# Without tmux only the bindings' text is checked.
proc tmux_takes_any_window_name(f: Fixture) -> Result[Unit, Error] {
  let named = tmux_prompts(fp"{source}/dotfiles/base/.config/tmux/tmux.conf".read_text()?, ["rename-window", "new-window"])
  xsh_test.same_int("prompts for a window name", named.len(), 2)?
  for line in named { xsh_test.has("the name with its quotes escaped", line, r"""\"%%%\" """.trim())? }
  if process.which("tmux") is Err(_) { return Ok() }
  let listed = tmux_typing(f, "\u{1}rjosh's \"box\"\r\u{1}nit's 2\r", "2:it's 2", ["list-windows", "-F", "#W"])?
  xsh_test.same("window names", listed, "josh's \"box\"\nit's 2\n")
}

# A bare number names a pane of the current window before it names a window, so with two panes "1" was the pane itself.
proc tmux_moves_a_pane_to_the_window(f: Fixture) -> Result[Unit, Error] {
  let moves = tmux_prompts(fp"{source}/dotfiles/base/.config/tmux/tmux.conf".read_text()?, ["join-pane"])
  xsh_test.same_int("prompts for a window number", moves.len(), 1)?
  xsh_test.has("the number as a window", moves[0], r"""-t ':%%'""")?
  if process.which("tmux") is Err(_) { return Ok() }
  let listed = tmux_typing(f, "\u{1}nwork\r\u{1}-\u{1}m1\r\u{1}2", "#[fg=green]2:work", ["list-panes", "-s", "-F", "#I"])?
  xsh_test.same("the windows of the panes", listed, "1\n1\n2\n")
}

# With branch.autoSetupMerge=always a branch made from the local master had this repository as its remote: git push
# answered "Everything up-to-date" and sent nothing.
proc a_new_branch_is_pushed_to_origin(f: Fixture) -> Result[Unit, Error] {
  # git before 2.44 does not know this value.
  fp"{f.root}/.gitconfig".write(fp"{source}/dotfiles/base/.config/git/config".read_text()?.replace("allowPackReuse = multi", with: "allowPackReuse = true"))?
  git(f, ["init", "-q", "--bare", "-b", "master", "origin.git"])?
  git(f, ["init", "-q", "-b", "master", "."])?
  git(f, ["remote", "add", "origin", "origin.git"])?
  commit(f, "base", "base\n")?
  git(f, ["push", "-q"])?
  for {name, start} in [{name: "from-local", start: "master"}, {name: "from-origin", start: "origin/master"}] {
    git(f, ["checkout", "-q", "-b", name, start])?
    commit(f, name, name)?
    git(f, ["push", "-q"])?
    git(f, ["--git-dir=origin.git", "cat-file", "-e", f"{name}:{name}"])?
  }
  # The default branch stays where it was.
  let base = xsh_test.exec(["git", "--git-dir=origin.git", "log", "--format=%s", "master"], f.root, overlay: environment(f))?
  xsh_test.same("master on origin", base.out, "base\n")
}

# unzip takes the name of the archive for a pattern: "Dune [1].epub" is also "Dune 1.epub", another book.
proc optimize_epub_reads_the_named_book(f: Fixture) -> Result[Unit, Error] {
  for name in ["zip", "unzip"] {
    if process.which(name) is Err(_) {
      print f"SKIP {name} unavailable"
      return Ok()
    }
  }
  fp"{f.root}/mimetype".write("application/epub+zip")?
  for book in ["Dune 1", "Dune [1]", "-n"] {
    fp"{f.root}/title".write(book)?
    let made = xsh_test.exec(["zip", "-q", "-X", f"./{book}.epub", "mimetype", "title"], f.root, overlay: environment(f))?
    xsh_test.same_int(made.err, made.code, 0)?
  }
  for book in ["Dune [1]", "-n"] {
    let done = invoke(f, fp"{tools}/optimize-epub", argv: [f"{book}.epub"])?
    xsh_test.same_int(f"{book}: {done.err}", done.code, 0)?
    fp"{f.root}/{book}-optimized.epub".copy(to: fp"{f.root}/result.zip", overwrite: true)?
    xsh_test.same("the title inside", xsh_test.exec(["unzip", "-p", "result.zip", "title"], f.root, overlay: environment(f))?.out, book)?
  }
  Ok()
}

# git names files from the top of the repository, but a path after "--" counts from the working directory.
proc git_bench_measures_the_file_it_names(f: Fixture) -> Result[Unit, Error] {
  git(f, ["init", "-q", "-b", "main", "."])?
  fp"{f.root}/sub".mkdir()?
  for n in range(101) { commit(f, "sub/hot file", f"{n}\n")? }
  let found = process.which("git")?
  stub(f, "hyperfine", r"""for command; do :; done
case $command in *" -- "*) sh -c "${command%>*}" > "$HOME/measured" ;; esac""")?
  let script = fp"{f.root}/git-bench"
  script.write(fp"{tools}/git-bench".read_text()?.replace("/opt/homebrew/bin/git", with: found.display()))?
  let done = xsh_test.exec(["/bin/sh", script.display()], fp"{f.root}/sub", overlay: environment(f))?
  xsh_test.same_int(done.err, done.code, 0)?
  xsh_test.has("the file", done.out, "hot path: sub/hot file (101 edits")?
  xsh_test.same_int("commits measured", fp"{f.root}/measured".read_text()?.lines().len(), 101)
}

proc git_tune_takes_yes(f: Fixture) -> Result[Unit, Error] {
  stub(f, "git", f"""[ "$1" != --version ] || {{ echo 'git version 2.56.0'; exit 0; }}
exec {process.which("git")?} "$@" """)?
  let environment = environment(f).set("GIT", f"{f.bin}/git")
  for {answer, applied} in [{answer: "no", applied: false}, {answer: "yes", applied: true}] {
    let done = xsh_test.exec(["/bin/sh", fp"{tools}/git-tune".display(), "--globals-only"], f.root, overlay: environment, input: answer + "\n")?
    xsh_test.same_int(done.err, done.code, 0)?
    xsh_test.expect(fp"{f.root}/.gitconfig".exists()? == applied, f"after {answer}: {done.out}")?
  }
  Ok()
}

# Applying the policy must not undo an edit made in the admin console since the last look at it.
proc tailscale_apply_refuses_a_changed_policy(f: Fixture) -> Result[Unit, Error] {
  stub(f, "vault", "echo key")?
  stub(f, "jaq", "exit 0")?
  stub(f, "iac", "echo '{}'")?
  stub(f, "rg", "exec grep \"$@\"")?
  stub(f, "curl", r"""printf '%s\n' "$@" >> calls
case "$*" in
*'-D -'*) [ ! -e offline ] || exit 7; printf 'HTTP/2 200\r\netag: "abc123"\r\n\r\n' ;;
*application/json*) [ ! -e unreachable ] || { echo 'could not connect' >&2; exit 7; }
    echo '{"message":"API token invalid"}'; exit 22 ;;
esac""")?
  fp"{f.root}/policy.json".write("{}\n")?
  let make = ["make", "-f", f"{source}/tailscale/Makefile"]
  let applied = xsh_test.exec(make + ["apply"], f.root, overlay: environment(f))?
  xsh_test.same_int(f"apply: {applied.err}", applied.code, 0)?
  let calls = fp"{f.root}/calls".read_text()?
  xsh_test.has("the header", calls, "-H\nIf-Match: \"abc123\"\n--data-binary\n@policy.json\n")?
  fp"{f.root}/calls".write("")?
  fp"{f.root}/offline".write("")?
  let refused = xsh_test.exec(make + ["apply"], f.root, overlay: environment(f))?
  xsh_test.expect(refused.code != 0, "an unread live policy was replaced")?
  xsh_test.lacks("offline calls", fp"{f.root}/calls".read_text()?, "--data-binary")?
  let fetched = xsh_test.exec(make + ["fetch"], f.root, overlay: environment(f))?
  xsh_test.expect(fetched.code != 0, "a refused fetch passed")?
  xsh_test.has("fetch", fetched.err, "API token invalid")?
  # A policy from an earlier fetch is not Tailscale's answer to this one.
  let kept = fp"{f.root}/.work/tmp/policy.remote.json"
  kept.write("earlier policy\n")?
  fp"{f.root}/unreachable".write("")?
  let cut_off = xsh_test.exec(make + ["fetch"], f.root, overlay: environment(f))?
  xsh_test.expect(cut_off.code != 0, "a fetch without an answer passed")?
  xsh_test.has("unreachable", cut_off.err, "could not connect")?
  xsh_test.lacks("unreachable", cut_off.out + cut_off.err, "earlier policy")?
  xsh_test.same("the earlier policy", kept.read_text()?, "earlier policy\n")
}

proc bridge_reload_stops_only_servers(f: Fixture) -> Result[Unit, Error] {
  let runtime = "0123456789abcdef".repeat(4)?
  let mcp = "/opt/subagent-bridge/src/mcp.xsh"
  let table = [
    f"999901 1 /home/hawke/.cache/usr-xsh/{runtime} /home/hawke/subagent-bridge/src/mcp.xsh --",
    "999902 1 bun run /opt/subagent-bridge/src/cli.ts mcp",
    f"999903 1 vim {mcp}",
    f"999904 1 /bin/zsh -c git diff {mcp} && subagent-bridge-reload --all",
    f"999905 1 node /opt/lint.js {mcp}",
    "999906 1 bun run /opt/subagent-bridge/src/cli.ts inspect",
  ]
  fp"{f.root}/table".write(table.join("\n") + "\n")?
  stub(f, "ps", f"case \"$*\" in *-p*) echo client;; *) cat '{f.root}/table';; esac")?
  let result = invoke(f, fp"{tools}/subagent-bridge-reload", ["--all", "--dry-run"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.same("servers", result.out, "would stop server 999901 (client 1: client)\nwould stop server 999902 (client 1: client)\n")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let f = fixture(scratch.host_path()?)?
  match name {
    "review-goes-on-after-the-pager-is-left" => review_goes_on_after_the_pager_is_left(f)
    "review-starts-at-the-remote-branch" => review_starts_at_the_remote_branch(f)
    "ecount-reads-only-file-names" => ecount_reads_only_file_names(f)
    "stream-shows-names-and-cleans-up" => stream_shows_names_and_cleans_up(f)
    "freeport-leaves-clients-alone" => freeport_leaves_clients_alone(f)
    "vdl-and-mdl-save-into-the-current-folder" => vdl_and_mdl_save_into_the_current_folder(f)
    "safari-cloud-tabs-quotes-text-as-text" => safari_cloud_tabs_quotes_text_as_text(f)
    "tmux-takes-any-window-name" => tmux_takes_any_window_name(f)
    "tmux-moves-a-pane-to-the-window" => tmux_moves_a_pane_to_the_window(f)
    "a-new-branch-is-pushed-to-origin" => a_new_branch_is_pushed_to_origin(f)
    "optimize-epub-reads-the-named-book" => optimize_epub_reads_the_named_book(f)
    "git-bench-measures-the-file-it-names" => git_bench_measures_the_file_it_names(f)
    "git-tune-takes-yes" => git_tune_takes_yes(f)
    "tailscale-apply-refuses-a-changed-policy" => tailscale_apply_refuses_a_changed_policy(f)
    "bridge-reload-stops-only-servers" => bridge_reload_stops_only_servers(f)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "review-goes-on-after-the-pager-is-left", "review-starts-at-the-remote-branch", "ecount-reads-only-file-names", "stream-shows-names-and-cleans-up",
  "freeport-leaves-clients-alone", "vdl-and-mdl-save-into-the-current-folder", "tmux-takes-any-window-name",
  "safari-cloud-tabs-quotes-text-as-text", "tmux-moves-a-pane-to-the-window", "a-new-branch-is-pushed-to-origin",
  "optimize-epub-reads-the-named-book", "git-bench-measures-the-file-it-names", "git-tune-takes-yes",
  "tailscale-apply-refuses-a-changed-policy", "bridge-reload-stops-only-servers",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
