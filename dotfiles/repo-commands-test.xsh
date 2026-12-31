##! The repo-commands launchers (gh-thread, pr-watch, repo-status, archive-branch) against a fake gh and scratch repositories.

use xsh_test

let root = p".".resolve()?
let scratch = fs.tempdir_in(fp"{root}/.work/tmp")?
let base_path = env.get_or("PATH", "/usr/bin:/bin")?
let cache = env.get_or("SYNC_XSH_CACHE", fp"{root}/.work/tmp/repo-commands-xsh-cache".display())?

proc launcher(name: Str) -> Path {
  fp"{root}/dotfiles/base/.local/bin/{name}"
}

proc run_tool(name: Str, args: List[Str], dir: Path, overlay: Map[Str]) -> Result[xsh_test.Run, Error] {
  var env_overlay: Map[Str] = {PATH: base_path, SYNC_XSH_CACHE: cache}
  for {key, value} in overlay {
    env_overlay = env_overlay.set(key, value)
  }
  xsh_test.exec([launcher(name).display()] + args, dir, overlay: env_overlay, limit: 180s)
}

proc write_fake_gh() -> Result[Path, Error] {
  let bin = fp"{scratch.host_path()?}/bin"
  bin.mkdir(parents: true)?
  let script = r"""#!/bin/sh
printf '%s\n' "$*" >> "$GH_LOG"
case "$1 ${2%%\?*}" in
  "api graphql") printf '{"data":{}}\n'; exit 0 ;;
  "api -X") printf '{}\n'; exit 0 ;;
  "api repos/owner/repo/pulls/7/reviews") printf '[{"id":1,"user":{"login":"bot"},"state":"COMMENTED","submitted_at":"2026-01-01T00:00:00Z","html_url":"https://example.test/r1"},{"id":2,"user":{"login":"bot"},"state":"COMMENTED","submitted_at":"2026-06-01T00:00:00Z","html_url":"https://example.test/r2"}]\n'; exit 0 ;;
  "api repos/owner/repo/pulls/7/comments") printf '[{"id":11,"user":{"login":"copilot"},"created_at":"2026-01-02T00:00:00Z","html_url":"https://example.test/c1"},{"id":12,"user":{"login":"copilot"},"created_at":"2026-06-02T00:00:00Z","html_url":"https://example.test/c2"}]\n'; exit 0 ;;
  "api repos/owner/repo/issues/7/comments") printf '[{"id":21,"user":{"login":"bot"},"created_at":"2026-06-03T00:00:00Z","html_url":"https://example.test/i1"}]\n'; exit 0 ;;
  "pr checks") printf '[{"name":"ci","state":"FAILURE","bucket":"fail","startedAt":"2026-01-03T00:00:00Z","completedAt":"2026-01-03T00:01:00Z","link":"https://example.test/ch1"},{"name":"lint","state":"SUCCESS","bucket":"pass","startedAt":"2026-06-04T00:00:00Z","completedAt":"2026-06-04T00:01:00Z","link":"https://example.test/ch2"},{"name":"pending","state":"IN_PROGRESS","bucket":"pending","startedAt":"2026-06-05T00:00:00Z","completedAt":"0001-01-01T00:00:00Z","link":"https://example.test/ch3"}]\n'; exit 8 ;;
esac
printf 'fake gh: unhandled %s\n' "$*" >&2
exit 3
"""
  xsh_test.write_exec(fp"{bin}/gh", script)?
  Ok(bin)
}

proc gh_thread_case() -> Result[Unit, Error] {
  let bin = write_fake_gh()?
  let log = fp"{scratch.host_path()?}/gh.log"
  let overlay: Map[Str] = {PATH: f"{bin.display()}:{base_path}", GH_LOG: log.display()}
  let dir = scratch.host_path()?
  let replied = run_tool("gh-thread", ["reply", "PRRT_1", "--body", "Fixed in abc. Done."], dir, overlay)?
  xsh_test.expect(replied.code == 0, f"reply exit {replied.code}: {replied.err}")?
  let resolved = run_tool("gh-thread", ["resolve", "PRRT_1"], dir, overlay)?
  xsh_test.expect(resolved.code == 0, f"resolve exit {resolved.code}: {resolved.err}")?
  let reacted = run_tool("gh-thread", ["react", "42", "--content", "+1"], dir, overlay)?
  xsh_test.expect(reacted.code == 0, f"react exit {reacted.code}: {reacted.err}")?
  let calls = log.read_text()?
  xsh_test.has("log", calls, "addPullRequestReviewThreadReply")?
  xsh_test.has("log", calls, "resolveReviewThread")?
  xsh_test.has("log", calls, "pulls/comments/42/reactions")?
  let bad = run_tool("gh-thread", ["react", "42", "--content", "bogus"], dir, overlay)?
  xsh_test.expect(bad.code == 2, f"bad reaction exit {bad.code}")?
  let unquoted = run_tool("gh-thread", ["reply", "PRRT_1", "--body", "Fixed", "in", "abc."], dir, overlay)?
  xsh_test.same_int("unquoted body exit", unquoted.code, 2)?
  xsh_test.lacks("log", log.read_text()?, "body=Fixed\n")?
  let unknown = run_tool("gh-thread", ["frobnicate"], dir, overlay)?
  xsh_test.expect(unknown.code == 2, f"unknown command exit {unknown.code}")?
  Ok()
}

proc pr_watch_case() -> Result[Unit, Error] {
  let bin = write_fake_gh()?
  let log = fp"{scratch.host_path()?}/gh2.log"
  let overlay: Map[Str] = {PATH: f"{bin.display()}:{base_path}", GH_LOG: log.display()}
  let dir = scratch.host_path()?
  let all = run_tool("pr-watch", ["owner/repo#7"], dir, overlay)?
  xsh_test.expect(all.code == 0, f"pr-watch exit {all.code}: {all.err}")?
  xsh_test.has("all reviews", all.out, "https://example.test/r1")?
  xsh_test.has("all comments", all.out, "https://example.test/c1")?
  xsh_test.has("all checks", all.out, "https://example.test/ch1")?
  xsh_test.has("pending check despite exit 8", all.out, "https://example.test/ch3")?
  xsh_test.has("pending check state", all.out, "\"state\":\"IN_PROGRESS\"")?
  xsh_test.has("pending check bucket", all.out, "\"bucket\":\"pending\"")?
  xsh_test.has("pending check url from link", all.out, "\"url\":\"https://example.test/ch3\"")?
  xsh_test.has("check completed_at", all.out, "\"completed_at\":\"2026-01-03T00:01:00Z\"")?
  xsh_test.lacks("no conclusion field", all.out, "\"conclusion\"")?
  xsh_test.lacks("no detailsUrl field", all.out, "\"detailsUrl\"")?
  let since = run_tool("pr-watch", ["owner/repo#7", "--since", "2026-05-01T00:00:00Z"], dir, overlay)?
  xsh_test.expect(since.code == 0, f"pr-watch since exit {since.code}: {since.err}")?
  xsh_test.has("new review", since.out, "https://example.test/r2")?
  xsh_test.lacks("old review", since.out, "https://example.test/r1")?
  xsh_test.lacks("old comment", since.out, "https://example.test/c1")?
  xsh_test.has("new check", since.out, "lint")?
  xsh_test.lacks("old check", since.out, "\"ci\"")?
  xsh_test.has("pending check kept by --since", since.out, "\"pending\"")?
  let bad = run_tool("pr-watch", ["bogus"], dir, overlay)?
  xsh_test.expect(bad.code == 2, f"bad spec exit {bad.code}")?
  Ok()
}

# A long discussion on a pull request that has no checks yet: the newest comment is on the third page.
proc pr_watch_reads_everything() -> Result[Unit, Error] {
  let bin = fp"{scratch.host_path()?}/busy-bin"
  bin.mkdir()?
  xsh_test.write_exec(fp"{bin}/gh", r"""#!/bin/sh
case "$1 $2" in
  "pr checks") printf "no checks reported on the 'topic' branch\n" >&2; exit 1 ;;
  "api repos/owner/repo/issues/7/comments"*) total=205 ;;
  *) total=0 ;;
esac
per_page=30 page=1
case "$2" in *per_page=100*) per_page=100 ;; esac
case "$2" in *[?\&]page=*) page=${2##*page=} ;; esac
first=$(((page - 1) * per_page + 1)) last=$((page * per_page))
[ "$last" -le "$total" ] || last=$total
printf '['
while [ "$first" -le "$last" ]; do
  printf '{"id":%s,"user":{"login":"bot"},"created_at":"2026-06-01T00:%02d:%02dZ","html_url":"https://example.test/i%s"}' "$first" "$((first / 60))" "$((first % 60))" "$first"
  [ "$first" -eq "$last" ] || printf ','
  first=$((first + 1))
done
printf ']\n'
""")?
  let dir = scratch.host_path()?
  let overlay = xsh_test.single("PATH", f"{bin}:{base_path}")
  let all = run_tool("pr-watch", ["owner/repo#7"], dir, overlay)?
  xsh_test.same_int(f"exit: {all.err}", all.code, 0)?
  let report = json.decode(all.out)?.require(Map[Any])?
  xsh_test.same_int("comments", report.get("issue_comments")?.require(List[Any])?.len(), 205)?
  xsh_test.same_int("checks", report.get("checks")?.require(List[Any])?.len(), 0)?
  let newest = run_tool("pr-watch", ["owner/repo#7", "--since", "2026-06-01T00:03:25Z"], dir, overlay)?
  xsh_test.has("newest comment", newest.out, "https://example.test/i205")?
  xsh_test.lacks("older comment", newest.out, "https://example.test/i204\"")?
  for since in ["yesterday", "2026-06-01T00:03:25+02:00"] {
    xsh_test.same_int(f"--since {since}", run_tool("pr-watch", ["owner/repo#7", "--since", since], dir, overlay)?.code, 2)?
  }
  Ok()
}

# Each poll takes the next line of the plan: HEAD, then the answer; the last line repeats.
proc waited(label: Str, plan: List[Str], flags: List[Str]) -> Result[xsh_test.Run, Error] {
  let dir = fp"{scratch.host_path()?}/wait-{label}"
  dir.mkdir(parents: true)?
  fp"{dir}/plan".write(plan.join(separator: "\n") + "\n")?
  let script = r"""#!/bin/sh
set -eu
printf '%s\n' "$*" >> "$PLAN_DIR/log"
if [ "$1 $2" = "pr view" ]; then
  n=$(cat "$PLAN_DIR/n" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$PLAN_DIR/n"
fi
line=$(sed -n "$(cat "$PLAN_DIR/n")p" "$PLAN_DIR/plan"); [ -n "$line" ] || line=$(tail -n 1 "$PLAN_DIR/plan")
head=${line%% *}; answer=${line#* }
if [ "$1 $2" = "pr view" ]; then printf '{"headRefOid":"%s"}\n' "$head"; exit 0; fi
case $answer in
  none) echo "no checks reported on the 'topic' branch" >&2; exit 1 ;;
  broken) echo "HTTP 502" >&2; exit 1 ;;
esac
sep=; printf '['
for item in $answer; do printf '%s{"name":"%s","bucket":"%s","link":"https://example.test/%s"}' "$sep" "${item%%=*}" "${item#*=}" "${item%%=*}"; sep=,; done
printf ']\n'
case $answer in *pending*) exit 8 ;; *fail*) exit 1 ;; esac
"""
  fp"{dir}/bin".mkdir(parents: true)?
  xsh_test.write_exec(fp"{dir}/bin/gh", script)?
  run_tool("pr-watch", ["owner/repo#7", "--wait", "--interval", "0"] + flags, dir, {PATH: f"{dir}/bin:{base_path}", PLAN_DIR: dir.display()})
}

proc queue_case() -> Result[Unit, Error] {
  let dir = scratch.host_path()?
  let listener = net.listen("127.0.0.1", 0)?
  defer { listener.close()? }
  let out = dir / "queue.out"
  let err = dir / "queue.err"
  let head = "a".repeat(40)?
  let given = [launcher("pr-watch").display(), "owner/repo#7", "--wait", "--integrated", head, "--interval", "0", "--timeout", "10"]
  let variables: Map[Bytes] = {
    PATH: bytes.from_text(base_path), SYNC_XSH_CACHE: bytes.from_text(cache), HOME: dir.bytes(),
    GITHUB_API_URL: bytes.from_text(f"http://127.0.0.1:{listener.port}/api/v3"), GH_HOST: b"",
    GH_TOKEN: b"", GITHUB_TOKEN: b"", GH_ENTERPRISE_TOKEN: b"", GITHUB_ENTERPRISE_TOKEN: b"",
  }
  let child = spawn process.command_argv(given[0], given, cwd: dir, env: variables, stdin: p"/dev/null", stdout: out, stderr: err)?
  defer { let _ = child.cancel(kill_after: 100ms) }
  let deadline = time.now()? + 30000
  let open = {number: 7, state: "OPEN", isDraft: false, headRefOid: head, isInMergeQueue: true}
  let entry = {id: "first", state: "AWAITING_CHECKS", position: 1, headCommit: null}
  let replies: List[Any] = [
    {...open, mergeQueueEntry: entry},
    {...open, mergeQueueEntry: {...entry, state: "MERGEABLE", headCommit: {oid: "group"}}},
    {...open, state: "MERGED", isInMergeQueue: false, mergeQueueEntry: null},
  ]
  var seen = 0
  while true {
    if let ended = process.wait_timeout([child], 1ms)? {
      xsh_test.same_int(f"queue exit: {err.read_text()?}", ended.status.exit_code() ?? -1, 0)?
      break
    }
    xsh_test.expect(time.now()? < deadline, "queue observation did not terminate")?
    match listener.accept(timeout: 20ms) {
      Ok(conn) => {
        var request = b""
        while true {
          if let head = net.parse_request_head(request)? {
            xsh_test.expect(head.method == "POST" and head.target == "/api/graphql", "unexpected route")?
            let lengths = [item.value for item in head.headers if item.name.lower() == "content-length"]
            xsh_test.expect(lengths.len() == 1, "missing GraphQL request length")?
            let size = lengths[0].parse_int() ?? -1
            xsh_test.expect(size > 0 and size < 65536, "invalid GraphQL request length")?
            if request.len() >= head.consumed + size { break }
          }
          let chunk = conn.recv(65536, timeout: 5s)?
          xsh_test.expect(chunk != b"" and request.len() < 65536, "invalid GraphQL request")?
          request = bytes.concat([request, chunk])
        }
        xsh_test.expect(b"mergeQueueEntry" in request and seen < replies.len(), "unexpected queue observation")?
        let body = json.encode({data: {repository: {pullRequest: replies[seen]}}})?
        let headers = f"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {body.byte_len()}\r\nConnection: close\r\n\r\n"
        conn.send(bytes.from_text(headers + body), timeout: 5s)?
        conn.close()?
        seen += 1
      }
      Err(NetError.Timeout {..}) => {}
      Err(failure) => { return Err(failure) }
    }
  }
  xsh_test.same_int("mergeable is still pending", seen, 3)?
  xsh_test.has("matching head actually merged", out.read_text()?, "\"verdict\":\"merged\"")
}

proc pr_wait_case() -> Result[Unit, Error] {
  let late = waited("late", ["a none", "a ci=pass", "a ci=pass lint=pending", "a ci=pass lint=pass", "b ci=pass lint=pass", "b ci=pass lint=pass docs=skipping"], [])?
  xsh_test.same("late checks and a new head are waited for", late.out, "{\"failures\":[],\"head\":\"b\",\"passed\":3,\"pending\":[],\"pr\":\"owner/repo#7\",\"verdict\":\"pass\"}\n")?
  xsh_test.same_int("pass exit", late.code, 0)?
  let failed = waited("fail", ["a ci=pending lint=pending", "a ci=fail lint=pending"], ["--required"])?
  xsh_test.same("the first failure ends the wait", failed.out, "{\"failures\":[{\"name\":\"ci\",\"url\":\"https://example.test/ci\"}],\"head\":\"a\",\"passed\":0,\"pending\":[\"lint\"],\"pr\":\"owner/repo#7\",\"verdict\":\"fail\"}\n")?
  xsh_test.same_int("fail exit", failed.code, 4)?
  xsh_test.has("--required reaches gh", fp"{scratch.host_path()?}/wait-fail/log".read_text()?, "--required")?
  xsh_test.same_int("failure with no check pending", waited("allfail", ["a ci=fail"], [])?.code, 4)?
  let unknown = waited("unknown", ["a ci=neutral"], [])?
  xsh_test.same_int("an unknown status is not a pass", unknown.code, 1)?
  xsh_test.has("the unknown status is named", unknown.err, "unknown status for ci: neutral")?
  xsh_test.same_int("cancelled exit", waited("cancel", ["a ci=cancel"], [])?.code, 4)?
  let slow = waited("slow", ["a ci=pending"], ["--timeout", "0"])?
  xsh_test.same_int("timeout exit", slow.code, 5)?
  xsh_test.has("timeout names what is pending", slow.out, "\"pending\":[\"ci\"]")?
  xsh_test.same_int("no checks exit", waited("none", ["a none"], [])?.code, 6)?
  xsh_test.same_int("one failed request is retried", waited("flaky", ["a broken", "a ci=pass"], [])?.code, 0)?
  let broken = waited("broken", ["a broken"], [])?
  xsh_test.same_int("repeated request failures exit", broken.code, 1)?
  xsh_test.has("the request failure is shown", broken.err, "HTTP 502")?
  for flags in [["--timeout", "soon"], ["--since", "2026-05-01T00:00:00Z"]] { xsh_test.same_int(flags.join(separator: " "), waited("usage", ["a ci=pass"], flags)?.code, 2)? }
  xsh_test.same_int("--required without --wait", run_tool("pr-watch", ["owner/repo#7", "--required"], scratch.host_path()?, {})?.code, 2)
}

proc git(repo: Path, args: List[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(["git", "-C", repo.display()] + args, repo, overlay: {PATH: base_path}, limit: 60s)
}

proc git_ok(repo: Path, args: List[Str]) -> Result[Str, Error] {
  let ran = git(repo, args)?
  xsh_test.expect(ran.code == 0, f"git {args.join(separator: " ")} failed: {ran.err}")?
  Ok(ran.out.trim())
}

proc scratch_repo(name: Str) -> Result[Path, Error] {
  let repo = fp"{scratch.host_path()?}/{name}"
  repo.mkdir(parents: true)?
  let _ = git_ok(repo, ["init", "-q", "-b", "main"])?
  let _ = git_ok(repo, ["config", "user.name", "Test"])?
  let _ = git_ok(repo, ["config", "user.email", "test@example.com"])?
  fp"{repo}/tracked.txt".write("one\n")?
  let _ = git_ok(repo, ["add", "tracked.txt"])?
  let _ = git_ok(repo, ["commit", "-q", "-m", "init"])?
  Ok(repo)
}

proc repo_status_case() -> Result[Unit, Error] {
  let repo = scratch_repo("status")?
  let _ = git_ok(repo, ["checkout", "-q", "-b", "feature"])?
  fp"{repo}/feature.txt".write("feature\n")?
  let _ = git_ok(repo, ["add", "feature.txt"])?
  let _ = git_ok(repo, ["commit", "-q", "-m", "feature"])?
  let _ = git_ok(repo, ["checkout", "-q", "main"])?
  fp"{repo}/dirty.txt".write("dirty\n")?
  let ran = run_tool("repo-status", [repo.display()], repo, {})?
  xsh_test.expect(ran.code == 0, f"repo-status exit {ran.code}: {ran.err}")?
  let report = json.decode(ran.out)?.require(Map[Any])?
  xsh_test.same("branch", report.get("branch")?.require(Str) ?? "", "main")?
  xsh_test.expect((report.get("head")?.require(Str) ?? "") != "", "head is empty")?
  let dirty = report.get("dirty")?.require(List[Any])?
  xsh_test.expect([line for line in dirty if (line.require(Str) ?? "") == "?? dirty.txt"].len() == 1, f"dirty paths: {json.encode(dirty)?}")?
  let unmerged = report.get("unmerged_branches")?.require(List[Any])?
  xsh_test.expect([line for line in unmerged if (line.require(Str) ?? "") == "feature"].len() == 1, f"unmerged: {json.encode(unmerged)?}")?
  let worktrees = report.get("worktrees")?.require(List[Any])?
  xsh_test.expect(worktrees.len() == 1, f"worktrees: {json.encode(worktrees)?}")?
  Ok()
}

# On a lane branch in a worktree, without origin/HEAD, the base is the main branch and every path keeps its own state.
proc repo_status_on_a_lane() -> Result[Unit, Error] {
  let repo = scratch_repo("lane")?
  let lane = fp"{repo}/.work/lane"
  let _ = git_ok(repo, ["worktree", "add", "-q", "-b", "lane", lane.display()])?
  fp"{lane}/tracked.txt".write("two\n")?
  let _ = git_ok(lane, ["commit", "-q", "-a", "-m", "lane"])?
  fp"{lane}/tracked.txt".write("three\n")?
  fp"{lane}/café.txt".write("new\n")?
  let ran = run_tool("repo-status", [], lane, {})?
  xsh_test.same_int(f"exit: {ran.err}", ran.code, 0)?
  let report = json.decode(ran.out)?.require(Map[Any])?
  xsh_test.same("base", report.get("base")?.require(Str)?, "main")?
  xsh_test.same("dirty", json.encode(report.get("dirty")?)?, "[\" M tracked.txt\",\"?? café.txt\"]")?
  xsh_test.same("unmerged", json.encode(report.get("unmerged_branches")?)?, "[\"lane\"]")?
  let from_main = json.decode(run_tool("repo-status", [], repo, {})?.out)?.require(Map[Any])?
  xsh_test.same("unmerged from main", json.encode(from_main.get("unmerged_branches")?)?, "[\"lane\"]")?
  fp"{repo}/.git/index".write("damaged\n")?
  let damaged = run_tool("repo-status", [], repo, {})?
  xsh_test.same_int("damaged index exit", damaged.code, 1)?
  xsh_test.has("damaged index", damaged.err, "git status failed")
}

proc archive_branch_case() -> Result[Unit, Error] {
  let repo = scratch_repo("archive")?
  fp"{repo}/.work".mkdir(parents: true)?
  fp"{repo}/.work/notes.txt".write("probe results\n")?
  fp"{repo}/.work/secret.txt".write("token=abc123\n")?
  let overlay: Map[Str] = {PATH: base_path}
  let refused = run_tool("archive-branch", ["archive/test-scratch", ".work/notes.txt", ".work/secret.txt"], repo, overlay)?
  xsh_test.expect(refused.code == 1, f"secret refusal exit {refused.code}: {refused.err}")?
  let missing = git(repo, ["rev-parse", "--verify", "--quiet", "refs/heads/archive/test-scratch"])?
  xsh_test.expect(missing.code != 0, "the refused run created the archive branch")?
  fp"{repo}/.work/secret.txt".remove()?
  let done = run_tool("archive-branch", ["archive/test-scratch", "--readme", "Probe results live in .work/notes.txt.", ".work/notes.txt"], repo, overlay)?
  xsh_test.expect(done.code == 0, f"archive-branch exit {done.code}: {done.err}")?
  let tree = git_ok(repo, ["ls-tree", "-r", "--name-only", "archive/test-scratch"])?
  xsh_test.has("tree", tree, ".work/notes.txt")?
  xsh_test.has("tree", tree, "README.md")?
  let head = git_ok(repo, ["branch", "--show-current"])?
  xsh_test.same("checkout branch", head, "main")?
  let status = git_ok(repo, ["status", "--short"])?
  xsh_test.lacks("checkout untouched", status, "notes.txt")?
  Ok()
}

proc archive_branch_keeps_existing_branches() -> Result[Unit, Error] {
  let repo = scratch_repo("archive-existing")?
  fp"{repo}/.work".mkdir(parents: true)?
  fp"{repo}/.work/one.txt".write("one\n")?
  fp"{repo}/.work/two.txt".write("two\n")?
  let overlay: Map[Str] = {PATH: base_path}
  let _ = git_ok(repo, ["branch", "work"])?
  xsh_test.same_int("first archive", run_tool("archive-branch", ["archive/one", ".work/one.txt"], repo, overlay)?.code, 0)?
  let _ = git_ok(repo, ["update-ref", "refs/remotes/origin/archive/pushed", "HEAD"])?
  for branch in ["main", "work", "archive/one", "archive/pushed"] {
    let before = git_ok(repo, ["for-each-ref", "--format=%(refname) %(objectname)"])?
    let ran = run_tool("archive-branch", [branch, ".work/two.txt"], repo, overlay)?
    xsh_test.same_int(f"{branch} exit", ran.code, 1)?
    xsh_test.has(f"{branch} message", ran.err, "refusing to replace refs/")?
    xsh_test.same(f"refs after {branch}", git_ok(repo, ["for-each-ref", "--format=%(refname) %(objectname)"])?, before)?
  }
  let unpushed = run_tool("archive-branch", ["archive/two", "--push", ".work/two.txt"], repo, overlay)?
  xsh_test.same_int("failed push exit", unpushed.code, 1)?
  xsh_test.has("failed push message", unpushed.err, "archived on the local branch archive/two at ")?
  xsh_test.same("kept archive", git_ok(repo, ["ls-tree", "-r", "--name-only", "archive/two"])?, ".work/two.txt")
}

# A file named from a subfolder is the one checked for credentials, stored and named, and its bytes are stored unchanged.
proc archive_branch_stores_the_named_file() -> Result[Unit, Error] {
  let repo = scratch_repo("archive-paths")?
  fp"{repo}/sub".mkdir()?
  fp"{repo}/note.txt".write("from the root\n")?
  fp"{repo}/sub/note.txt".write("from sub\r\n")?
  fp"{repo}/.gitattributes".write("*.txt text eol=lf\n")?
  let overlay: Map[Str] = {PATH: base_path}
  let relative = run_tool("archive-branch", ["archive/relative", "note.txt"], fp"{repo}/sub", overlay)?
  xsh_test.same_int(f"relative exit: {relative.err}", relative.code, 0)?
  xsh_test.same("relative path", git_ok(repo, ["ls-tree", "-r", "--name-only", "archive/relative"])?, "sub/note.txt")?
  xsh_test.same("stored size", git_ok(repo, ["cat-file", "-s", "archive/relative:sub/note.txt"])?, "10")?
  let absolute = run_tool("archive-branch", ["archive/absolute", f"{repo}/sub/note.txt"], repo, overlay)?
  xsh_test.same_int(f"absolute exit: {absolute.err}", absolute.code, 0)?
  xsh_test.same("absolute path", git_ok(repo, ["ls-tree", "-r", "--name-only", "archive/absolute"])?, "sub/note.txt")?
  fp"{repo}/latin1.txt".write(b"caf\xe9 token=abc123\n")?
  fp"{repo}/README.md".write("the project\n")?
  for {key: file, value: message} in {"latin1.txt": "looks like it holds a credential", "README.md": "--readme writes README.md",
                                      [f"{root}/AGENTS.md"]: "outside ", sub: "not a regular file"} {
    let ran = run_tool("archive-branch", ["archive/refused", "--readme", "text", file], repo, overlay)?
    xsh_test.same_int(f"{file} exit", ran.code, 1)?
    xsh_test.has(file, ran.err, message)?
  }
  # Words such as task- and disk- hold the start of a token, but no token.
  fp"{repo}/plan.txt".write(r"task-notes on disk-pressure, npm_config_cache,\ntask-list-for-the-release and desk-research-for-the-next-quarter")?
  let plan = run_tool("archive-branch", ["archive/plan", "plan.txt"], repo, overlay)?
  xsh_test.same_int(f"plain words exit: {plan.err}", plan.code, 0)?
  let filler = "aB3d".repeat(10)?
  for start in ["sk-", "ghs_", "glpat-", "npm_", "tskey-", "KEY_sk-", "%3Dsk-", "%3dsk-", r"a\nsk-", "0sk-", "xnpm_"] {
    fp"{repo}/config.txt".write(f"key: {start}{filler}\n")?
    let ran = run_tool("archive-branch", ["archive/refused", "config.txt"], repo, overlay)?
    xsh_test.same_int(f"{start} exit", ran.code, 1)?
    xsh_test.has(start, ran.err, "it contains an access token")?
    xsh_test.lacks(start, ran.err, filler)?
  }
  for name in ["bad..name", "-x"] {
    xsh_test.same_int(f"branch {name}", run_tool("archive-branch", [name, "note.txt"], repo, overlay)?.code, 2)?
  }
  Ok()
}

proc help_case() -> Result[Unit, Error] {
  for name in ["gh-thread", "pr-watch", "repo-status", "archive-branch"] {
    for flag in ["-h", "--help"] {
      let ran = run_tool(name, [flag], scratch.host_path()?, {})?
      xsh_test.expect(ran.code == 0, f"{name} {flag} exit {ran.code}: {ran.err}")?
      xsh_test.has(name, ran.out, f"usage: {name} ")?
      xsh_test.has(name, ran.out, "Maintained by Joshua Li: https://github.com/joshuarli/usr\n")?
      xsh_test.same(f"{name} stderr", ran.err, "")?
    }
  }
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "gh-thread-reply-resolve-react" => gh_thread_case()
    "pr-watch-filters-since" => pr_watch_case()
    "pr-watch-reads-everything" => pr_watch_reads_everything()
    "pr-watch-waits-for-a-verdict" => pr_wait_case()
    "pr-watch-queue" => queue_case()
    "repo-status-evidence" => repo_status_case()
    "repo-status-on-a-lane" => repo_status_on_a_lane()
    "archive-branch-roundtrip-and-secret-refusal" => archive_branch_case()
    "archive-branch-keeps-existing-branches" => archive_branch_keeps_existing_branches()
    "archive-branch-stores-the-named-file" => archive_branch_stores_the_named_file()
    "help-ends-with-the-maintainer-footer" => help_case()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else { [
  "gh-thread-reply-resolve-react", "pr-watch-filters-since", "pr-watch-reads-everything", "pr-watch-waits-for-a-verdict",
  "pr-watch-queue",
  "repo-status-evidence", "repo-status-on-a-lane", "archive-branch-roundtrip-and-secret-refusal",
  "archive-branch-keeps-existing-branches", "archive-branch-stores-the-named-file", "help-ends-with-the-maintainer-footer",
] }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
scratch.close()?
exit 1 when failures > 0
print f"{cases.len()} cases passed"
