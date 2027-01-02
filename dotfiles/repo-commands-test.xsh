##! The repo-commands launchers (gh-thread, pr-watch, repo-status, archive-branch) against a fake gh and scratch repositories.

use xsh_test

let root = p".".resolve()?
let scratch = fs.tempdir_in(fp"{root}/.work/tmp")?
let base_path = env.get_or("PATH", "/usr/bin:/bin")?
let cache = env.get_or("SYNC_XSH_CACHE", fp"{root}/.work/tmp/repo-commands-xsh-cache".display())?

type Reply = {method: Str, target: Str, must: Str, status: Int, body: Str}
type ApiResult = {code: Int, out: Str, err: Str, requests: List[Str]}
type ApiRequest = {method: Str, target: Str, body: Str}

pure enc(value: Any) -> Str {
  match json.encode(value) {
    Ok(text) => text
    Err(_) => ""
  }
}

proc pull_node(head: Str, extra: Map[Any]) -> Map[Any] {
  var base: Map[Any] = {id: "PR_7", number: 7, state: "OPEN", isDraft: false, headRefOid: head, mergeable: "MERGEABLE", mergeStateStatus: "CLEAN", url: "https://example.test/pull/7", autoMergeRequest: null}
  for {key, value} in extra { base = base.set(key, value) }
  base
}

proc repo_node(extra: Map[Any]) -> Map[Any] {
  var base: Map[Any] = {autoMergeAllowed: true, squashMergeAllowed: true, mergeCommitAllowed: true, rebaseMergeAllowed: true}
  for {key, value} in extra { base = base.set(key, value) }
  base
}

proc gql_reply(must: Str, data: Map[Any]) -> Reply {
  Reply(method: "POST", target: "/api/graphql", must: must, status: 200, body: enc({data: data}) + "\n")
}

proc gql_error(must: Str, message: Str) -> Reply {
  Reply(method: "POST", target: "/api/graphql", must: must, status: 200, body: enc({errors: [{message: message}]}) + "\n")
}

proc arm_reply(head: Str, pull_extra: Map[Any], repo_extra: Map[Any]) -> Reply {
  let repository = repo_node(repo_extra).set("pullRequest", pull_node(head, pull_extra))
  gql_reply("autoMergeAllowed", {repository: repository})
}

proc armed_reply() -> Reply {
  gql_reply("enablePullRequestAutoMerge", {enablePullRequestAutoMerge: {pullRequest: {url: "https://example.test/pull/7", autoMergeRequest: {enabledAt: "2027-01-02T00:00:00Z"}}}})
}

proc write_head(dir: Path, head: Str) -> Result[Unit, Error] {
  (dir / "head").write(enc({headRefOid: head}) + "\n")?
  Ok()
}

proc write_checks_at(dir: Path, n: Int, content: Str, code: Int) -> Result[Unit, Error] {
  (dir / f"checks-{n}").write(content + "\n")?
  (dir / f"exit-{n}").write(f"{code}\n")?
  Ok()
}

proc write_checks(dir: Path, content: Str, code: Int) -> Result[Unit, Error] {
  (dir / "checks").write(content + "\n")?
  (dir / "exit").write(f"{code}\n")?
  Ok()
}

const ARM_GH = r"""#!/bin/sh
set -eu
printf '%s\n' "$*" >> "$FAKE_CASE/gh.log"
case "$1 $2" in
  "pr view") cat "$FAKE_CASE/head" ;;
  "pr checks")
    repo=$(printf '%s' "${5:-}" | tr '/' '_')
    f="$FAKE_CASE/checks-$repo-$3"
    ex="$FAKE_CASE/exit-$repo-$3"
    if [ -f "$f" ]; then
      code=$(cat "$ex" 2>/dev/null || echo 0)
    else
      n=$(cat "$FAKE_CASE/n" 2>/dev/null || echo 1)
      printf '%s\n' "$((n + 1))" > "$FAKE_CASE/n"
      f="$FAKE_CASE/checks-$n"
      [ -f "$f" ] || f="$FAKE_CASE/checks"
      if [ -f "$FAKE_CASE/exit-$n" ]; then
        code=$(cat "$FAKE_CASE/exit-$n")
      else
        code=$(cat "$FAKE_CASE/exit" 2>/dev/null || echo 0)
      fi
    fi
    cat "$f"
    exit "$code" ;;
  *) printf 'fake gh: unhandled %s\n' "$*" >&2; exit 3 ;;
esac
"""

let arm_bin = fp"{scratch.host_path()?}/arm-bin"

proc read_request(conn: TcpConnection) -> Result[ApiRequest, Error] {
  var data = b""
  loop {
    if let end = data.find(b"\r\n\r\n", 0) {
      let lines = data[..end].utf8()?.split("\r\n")
      let parts = lines[0].split(" ")
      var length = 0
      for line in lines {
        if line.lower().starts_with("content-length:") { length = line["content-length:".byte_len()..].trim().parse_int() ?? 0 }
      }
      let body = data[end + 4..]
      if body.len() >= length {
        return Ok(ApiRequest(method: parts[0], target: parts[1], body: body[..length].utf8()?))
      }
    }
    let more = conn.recv(65536, timeout: 5s)?
    xsh_test.expect(!more.is_empty(), "connection closed before a full request")?
    data = bytes.concat([data, more])
  }
  Err(xsh_test.TestError.Failed("unreachable"))
}

proc serve_plan(child: ProcessHandle, listener: TcpListener, replies: List[Reply]) -> Result[ApiResult, Error] {
  var requests: List[Str] = []
  var next = 0
  let deadline = time.now()? + 30000
  loop {
    if let ended = process.wait_timeout([child], 1ms)? {
      return Ok(ApiResult(code: ended.status.exit_code() ?? -1, out: "", err: "", requests: requests))
    }
    xsh_test.expect(time.now()? < deadline, "pr-watch did not finish")?
    match listener.accept(timeout: 20ms) {
      Ok(conn) => {
        let request = read_request(conn)?
        xsh_test.expect(next < replies.len(), f"unexpected request {request.method} {request.target} {request.body}")?
        let reply = replies[next]
        xsh_test.same("request method", request.method, reply.method)?
        xsh_test.same("request target", request.target, reply.target)?
        xsh_test.expect(reply.must == "" or reply.must in request.body, f"request body lacks {json.encode(reply.must)?}: {request.body}")?
        requests = requests.push(f"{request.method} {request.target} {request.body}")
        next += 1
        let response = f"HTTP/1.1 {reply.status} Fake\r\nContent-Type: application/json\r\nContent-Length: {reply.body.byte_len()}\r\nConnection: close\r\n\r\n" + reply.body
        conn.send(bytes.from_text(response), timeout: 5s)?
        conn.close()?
      }
      Err(NetError.Timeout {..}) => {}
      Err(failure) => return Err(failure)
    }
  }
  Err(xsh_test.TestError.Failed("unreachable"))
}

proc run_api(dir: Path, argv: List[Str], replies: List[Reply]) -> Result[ApiResult, Error] {
  let out = fp"{dir.display()}/out"
  let err = fp"{dir.display()}/err"
  let listener = net.listen("127.0.0.1", 0)?
  defer { listener.close()? }
  let words = [launcher("pr-watch").display()] + argv
  let variables: Map[Bytes] = {
    PATH: bytes.from_text(f"{arm_bin.display()}:{base_path}"),
    SYNC_XSH_CACHE: bytes.from_text(cache),
    HOME: bytes.from_text(dir.display()),
    TMPDIR: bytes.from_text(dir.display()),
    FAKE_CASE: bytes.from_text(dir.display()),
    GH_HOST: bytes.from_text(""),
    GH_TOKEN: bytes.from_text(""),
    GITHUB_TOKEN: bytes.from_text(""),
    GH_ENTERPRISE_TOKEN: bytes.from_text(""),
    GITHUB_ENTERPRISE_TOKEN: bytes.from_text("test"),
    GITHUB_API_URL: bytes.from_text(f"http://127.0.0.1:{listener.port}/api/v3"),
  }
  let child = spawn process.command_argv(words[0], words, cwd: dir, env: variables, stdin: p"/dev/null", stdout: out, stderr: err)?
  defer { let _ = child.cancel(kill_after: 100ms) }
  let served = serve_plan(child, listener, replies)?
  Ok(ApiResult(code: served.code, out: out.read_text() ?? "", err: err.read_text() ?? "", requests: served.requests))
}

proc arm_dir(name: Str) -> Result[Path, Error] {
  let dir = fp"{scratch.host_path()?}/arm-{name}"
  dir.mkdir(parents: true)?
  Ok(dir)
}

const GREEN_CHECKS = """[{"name":"ci","bucket":"pass","link":"https://example.test/ci"},{"name":"docs","bucket":"skipping","link":"https://example.test/docs"}]"""

arm_bin.mkdir(parents: true)?
xsh_test.write_exec(arm_bin / "gh", ARM_GH)?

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


proc arm_refused(label: Str, flags: List[Str], head: Str, pull_extra: Map[Any], repo_extra: Map[Any], want_reason: Str, want_code: Int, replies: List[Reply]) -> Result[Unit, Error] {
  let dir = arm_dir(label)?
  write_head(dir, head)?
  write_checks(dir, GREEN_CHECKS, 0)?
  let res = run_api(dir, ["owner/repo#7", "--arm"] + flags, replies)?
  xsh_test.same_int(f"{label} exit: {res.err}", res.code, want_code)?
  let report = json.decode(res.out)?.require(Map[Any])?
  xsh_test.same(f"{label} armed", report.get("armed")?.require(Str)?, "refused")?
  xsh_test.same(f"{label} reason", report.get("reason")?.require(Str) ?? "", want_reason)?
  Ok()
}

proc pr_watch_arm_case() -> Result[Unit, Error] {
  let head = "a".repeat(40)?
  let other = "b".repeat(40)?

  let dir = arm_dir("green")?
  write_head(dir, head)?
  write_checks(dir, GREEN_CHECKS, 0)?
  let res = run_api(dir, ["owner/repo#7", "--arm"], [arm_reply(head, {}, {}), armed_reply()])?
  xsh_test.same_int(f"arm exit: {res.err}", res.code, 0)?
  let report = json.decode(res.out)?.require(Map[Any])?
  xsh_test.same("armed", report.get("armed")?.require(Str)?, "armed")?
  xsh_test.same("method", report.get("method")?.require(Str)?, "squash")?
  xsh_test.same("head", report.get("head")?.require(Str)?, head)?
  xsh_test.same("pr", report.get("pr")?.require(Str)?, "owner/repo#7")?
  xsh_test.same("node_id", report.get("node_id")?.require(Str)?, "PR_7")?
  xsh_test.same("url", report.get("url")?.require(Str) ?? "", "https://example.test/pull/7")?
  xsh_test.expect(res.requests.len() == 2, f"expected 2 requests, got {res.requests.len()}")?
  xsh_test.has("query read auto-merge policy", res.requests[0], "autoMergeAllowed")?
  xsh_test.has("mutation method", res.requests[1], "SQUASH")?
  xsh_test.has("mutation expected head", res.requests[1], "\"head\":\"" + head + "\"")?
  xsh_test.has("mutation node id", res.requests[1], "PR_7")?

  # A green PR with mergeable state that cannot merge is refused before mutating.
  arm_refused("closed", [], head, {state: "CLOSED"}, {}, "closed", 4, [arm_reply(head, {state: "CLOSED"}, {})])?
  arm_refused("draft", [], head, {isDraft: true}, {}, "draft", 4, [arm_reply(head, {isDraft: true}, {})])?
  arm_refused("policy-off", [], head, {}, {autoMergeAllowed: false}, "auto_merge_disabled", 4, [arm_reply(head, {}, {autoMergeAllowed: false})])?
  arm_refused("conflicting", [], head, {mergeable: "CONFLICTING", mergeStateStatus: "DIRTY"}, {}, "conflicting", 4, [arm_reply(head, {mergeable: "CONFLICTING", mergeStateStatus: "DIRTY"}, {})])?
  arm_refused("behind", [], head, {mergeStateStatus: "BEHIND"}, {}, "conflicting", 4, [arm_reply(head, {mergeStateStatus: "BEHIND"}, {})])?
  arm_refused("dirty", [], head, {mergeStateStatus: "DIRTY"}, {}, "conflicting", 4, [arm_reply(head, {mergeStateStatus: "DIRTY"}, {})])?

  # --integrated pins the exact qualified head.
  let pinned = arm_dir("pinned")?
  write_head(pinned, head)?
  write_checks(pinned, GREEN_CHECKS, 0)?
  let mismatch = run_api(pinned, ["owner/repo#7", "--arm", "--integrated", other], [])?
  xsh_test.same_int(f"pinned mismatch exit: {mismatch.err}", mismatch.code, 4)?
  let mismatch_report = json.decode(mismatch.out)?.require(Map[Any])?
  xsh_test.same("pinned mismatch armed", mismatch_report.get("armed")?.require(Str)?, "refused")?
  xsh_test.same("pinned mismatch reason", mismatch_report.get("reason")?.require(Str)?, "head_changed")?
  xsh_test.expect(mismatch.requests.len() == 0, "a stale head made an API request")?

  let raced = arm_dir("raced")?
  write_head(raced, head)?
  write_checks(raced, GREEN_CHECKS, 0)?
  let graphql_mismatch = run_api(raced, ["owner/repo#7", "--arm", "--integrated", head], [arm_reply(other, {}, {})])?
  xsh_test.same_int(f"graphql mismatch exit: {graphql_mismatch.err}", graphql_mismatch.code, 4)?
  let raced_report = json.decode(graphql_mismatch.out)?.require(Map[Any])?
  xsh_test.same("graphql mismatch reason", raced_report.get("reason")?.require(Str)?, "head_changed")?
  xsh_test.same("graphql mismatch detail", raced_report.get("detail")?.require(Str)?, other)?

  # Already armed: success with no mutation.
  let armed_dir = arm_dir("already")?
  write_head(armed_dir, head)?
  write_checks(armed_dir, GREEN_CHECKS, 0)?
  let already = run_api(armed_dir, ["owner/repo#7", "--arm"], [arm_reply(head, {autoMergeRequest: {enabledAt: "2027-01-01T00:00:00Z", mergeMethod: "MERGE"}}, {})])?
  xsh_test.same_int(f"already armed exit: {already.err}", already.code, 0)?
  let already_report = json.decode(already.out)?.require(Map[Any])?
  xsh_test.same("already armed", already_report.get("armed")?.require(Str)?, "already-armed")?
  xsh_test.same("already armed method", already_report.get("method")?.require(Str)?, "merge")?
  xsh_test.expect(already.requests.len() == 1, "already armed made a mutation")?

  # A concurrent arm: the mutation errors, the re-read reports already armed.
  let race = arm_dir("race")?
  write_head(race, head)?
  write_checks(race, GREEN_CHECKS, 0)?
  let concurrent = run_api(race, ["owner/repo#7", "--arm"], [
    arm_reply(head, {}, {}),
    gql_error("enablePullRequestAutoMerge", "Pull request is already set to auto-merge"),
    arm_reply(head, {autoMergeRequest: {enabledAt: "2027-01-01T00:00:00Z", mergeMethod: "SQUASH"}}, {}),
  ])?
  xsh_test.same_int(f"concurrent exit: {concurrent.err}", concurrent.code, 0)?
  let concurrent_report = json.decode(concurrent.out)?.require(Map[Any])?
  xsh_test.same("concurrent armed", concurrent_report.get("armed")?.require(Str)?, "already-armed")?

  # A refused mutation is reported, never silently treated as armed.
  let refused = arm_dir("refused")?
  write_head(refused, head)?
  write_checks(refused, GREEN_CHECKS, 0)?
  let mutation_refused = run_api(refused, ["owner/repo#7", "--arm"], [
    arm_reply(head, {}, {}),
    gql_error("enablePullRequestAutoMerge", "Auto-merge is not allowed"),
    arm_reply(head, {}, {}),
  ])?
  xsh_test.same_int(f"mutation refused exit: {mutation_refused.err}", mutation_refused.code, 4)?
  let refused_report = json.decode(mutation_refused.out)?.require(Map[Any])?
  xsh_test.same("mutation refused armed", refused_report.get("armed")?.require(Str)?, "refused")?
  xsh_test.same("mutation refused reason", refused_report.get("reason")?.require(Str)?, "mutation_refused")?
  xsh_test.same("mutation refused detail", refused_report.get("detail")?.require(Str)?, "Auto-merge is not allowed")?
  xsh_test.same("mutation refused method", refused_report.get("method")?.require(Str)?, "squash")?

  # Mergeability settles during the short retry.
  let settling = arm_dir("settling")?
  write_head(settling, head)?
  write_checks(settling, GREEN_CHECKS, 0)?
  let settled = run_api(settling, ["owner/repo#7", "--arm"], [
    arm_reply(head, {mergeable: "UNKNOWN"}, {}),
    arm_reply(head, {}, {}),
    armed_reply(),
  ])?
  xsh_test.same_int(f"settling exit: {settled.err}", settled.code, 0)?
  xsh_test.same("settling armed", json.decode(settled.out)?.require(Map[Any])?.get("armed")?.require(Str)?, "armed")?

  let unknown = arm_dir("unknown")?
  write_head(unknown, head)?
  write_checks(unknown, GREEN_CHECKS, 0)?
  let never_settled = run_api(unknown, ["owner/repo#7", "--arm"], [
    arm_reply(head, {mergeable: "UNKNOWN"}, {}),
    arm_reply(head, {mergeable: "UNKNOWN"}, {}),
    arm_reply(head, {mergeable: "UNKNOWN"}, {}),
  ])?
  xsh_test.same_int(f"unknown exit: {never_settled.err}", never_settled.code, 4)?
  let unknown_report = json.decode(never_settled.out)?.require(Map[Any])?
  xsh_test.same("unknown reason", unknown_report.get("reason")?.require(Str)?, "mergeability_unknown")?
  xsh_test.same("unknown detail", unknown_report.get("detail")?.require(Str)?, "UNKNOWN")?

  # Merge method choice from the repository's allowed methods, with --method override and refusal.
  let squash_dir = arm_dir("method-merge")?
  write_head(squash_dir, head)?
  write_checks(squash_dir, GREEN_CHECKS, 0)?
  let forced = run_api(squash_dir, ["owner/repo#7", "--arm", "--method", "merge"], [arm_reply(head, {}, {}), armed_reply()])?
  xsh_test.same_int(f"method merge exit: {forced.err}", forced.code, 0)?
  xsh_test.same("forced method", json.decode(forced.out)?.require(Map[Any])?.get("method")?.require(Str)?, "merge")?
  xsh_test.has("mutation uses merge", forced.requests[1], "MERGE")?

  let merge_default = arm_dir("method-merge-default")?
  write_head(merge_default, head)?
  write_checks(merge_default, GREEN_CHECKS, 0)?
  let merge_fallback = run_api(merge_default, ["owner/repo#7", "--arm"], [arm_reply(head, {}, {squashMergeAllowed: false}), armed_reply()])?
  xsh_test.same_int(f"merge fallback exit: {merge_fallback.err}", merge_fallback.code, 0)?
  xsh_test.same("merge fallback method", json.decode(merge_fallback.out)?.require(Map[Any])?.get("method")?.require(Str)?, "merge")?
  xsh_test.has("fallback mutation uses merge", merge_fallback.requests[1], "MERGE")?

  let rebase_default = arm_dir("method-rebase-default")?
  write_head(rebase_default, head)?
  write_checks(rebase_default, GREEN_CHECKS, 0)?
  let rebase_fallback = run_api(rebase_default, ["owner/repo#7", "--arm"], [arm_reply(head, {}, {squashMergeAllowed: false, mergeCommitAllowed: false}), armed_reply()])?
  xsh_test.same_int(f"rebase fallback exit: {rebase_fallback.err}", rebase_fallback.code, 0)?
  xsh_test.same("rebase fallback method", json.decode(rebase_fallback.out)?.require(Map[Any])?.get("method")?.require(Str)?, "rebase")?
  xsh_test.has("fallback mutation uses rebase", rebase_fallback.requests[1], "REBASE")?

  arm_refused("method-none", [], head, {}, {squashMergeAllowed: false, mergeCommitAllowed: false, rebaseMergeAllowed: false}, "merge_method_not_allowed", 4, [arm_reply(head, {}, {squashMergeAllowed: false, mergeCommitAllowed: false, rebaseMergeAllowed: false})])?
  let disallowed = arm_refused("method-disallowed", ["--method", "rebase"], head, {}, {rebaseMergeAllowed: false}, "merge_method_not_allowed", 4, [arm_reply(head, {}, {rebaseMergeAllowed: false})])?
  let _ = disallowed
  let disallowed_dir = arm_dir("method-disallowed-detail")?
  write_head(disallowed_dir, head)?
  write_checks(disallowed_dir, GREEN_CHECKS, 0)?
  let disallowed_run = run_api(disallowed_dir, ["owner/repo#7", "--arm", "--method", "rebase"], [arm_reply(head, {}, {rebaseMergeAllowed: false})])?
  xsh_test.same("disallowed detail", json.decode(disallowed_run.out)?.require(Map[Any])?.get("detail")?.require(Str)?, "rebase")?
  xsh_test.expect(disallowed_run.requests.len() == 1, "a disallowed method mutated")?

  # Standalone --arm requires observed checks to be green.
  let pending = arm_dir("checks-pending")?
  write_head(pending, head)?
  write_checks(pending, """[{"name":"ci","bucket":"pending","link":"https://example.test/ci"}]""", 8)?
  let pending_run = run_api(pending, ["owner/repo#7", "--arm"], [])?
  xsh_test.same_int(f"pending exit: {pending_run.err}", pending_run.code, 4)?
  let pending_report = json.decode(pending_run.out)?.require(Map[Any])?
  xsh_test.same("pending reason", pending_report.get("reason")?.require(Str)?, "checks_pending")?
  xsh_test.has("pending check named", pending_report.get("detail")?.require(Str)?, "ci")?
  xsh_test.expect(pending_run.requests.len() == 0, "pending checks made an API request")?

  let failing = arm_dir("checks-failing")?
  write_head(failing, head)?
  write_checks(failing, """[{"name":"ci","bucket":"fail","link":"https://example.test/ci"}]""", 1)?
  let failing_run = run_api(failing, ["owner/repo#7", "--arm"], [])?
  xsh_test.same_int(f"failing exit: {failing_run.err}", failing_run.code, 4)?
  xsh_test.same("failing reason", json.decode(failing_run.out)?.require(Map[Any])?.get("reason")?.require(Str)?, "checks_failed")?

  let empty = arm_dir("checks-empty")?
  write_head(empty, head)?
  write_checks(empty, "[]", 0)?
  let empty_run = run_api(empty, ["owner/repo#7", "--arm"], [])?
  xsh_test.same_int(f"empty exit: {empty_run.err}", empty_run.code, 4)?
  xsh_test.same("empty reason", json.decode(empty_run.out)?.require(Map[Any])?.get("reason")?.require(Str)?, "no_checks")?

  let required = arm_dir("checks-required")?
  write_head(required, head)?
  write_checks(required, GREEN_CHECKS, 0)?
  let required_run = run_api(required, ["owner/repo#7", "--arm", "--required"], [arm_reply(head, {}, {}), armed_reply()])?
  xsh_test.same_int(f"--arm --required exit: {required_run.err}", required_run.code, 0)?
  xsh_test.has("--required reached gh", (required / "gh.log").read_text()?, "--required")?

  # Flag validation keeps existing usage errors.
  let usage_dir = arm_dir("usage")?
  let plain_overlay: Map[Str] = {PATH: f"{arm_bin.display()}:{base_path}", SYNC_XSH_CACHE: cache}
  xsh_test.same_int("--arm with --since", run_tool("pr-watch", ["owner/repo#7", "--arm", "--since", "2026-01-01"], usage_dir, plain_overlay)?.code, 2)?
  xsh_test.same_int("--method bogus", run_tool("pr-watch", ["owner/repo#7", "--arm", "--method", "bogus"], usage_dir, plain_overlay)?.code, 2)?
  xsh_test.same_int("--method without --arm", run_tool("pr-watch", ["owner/repo#7", "--method", "merge"], usage_dir, plain_overlay)?.code, 2)?
  xsh_test.same_int("--arm with bad head", run_tool("pr-watch", ["owner/repo#7", "--arm", "--integrated", "abc"], usage_dir, plain_overlay)?.code, 2)?
  Ok()
}

proc pr_watch_wait_arm_case() -> Result[Unit, Error] {
  let head = "a".repeat(40)?
  let other = "b".repeat(40)?
  let pending_checks = """[{"name":"ci","bucket":"pending","link":"https://example.test/ci"}]"""
  let passing_checks = """[{"name":"ci","bucket":"pass","link":"https://example.test/ci"}]"""
  let failing_checks = """[{"name":"ci","bucket":"fail","link":"https://example.test/ci"}]"""

  let pass_dir = arm_dir("wait-pass")?
  write_head(pass_dir, head)?
  write_checks_at(pass_dir, 1, pending_checks, 8)?
  write_checks_at(pass_dir, 2, passing_checks, 0)?
  write_checks_at(pass_dir, 3, passing_checks, 0)?
  let passed = run_api(pass_dir, ["owner/repo#7", "--wait", "--required", "--arm", "--interval", "0", "--timeout", "10"], [arm_reply(head, {}, {}), armed_reply()])?
  xsh_test.same_int(f"wait arm exit: {passed.err}", passed.code, 0)?
  let passed_report = json.decode(passed.out)?.require(Map[Any])?
  xsh_test.same("wait arm verdict", passed_report.get("verdict")?.require(Str)?, "pass")?
  xsh_test.same("wait arm armed", passed_report.get("armed")?.require(Str)?, "armed")?
  xsh_test.same("wait arm head", passed_report.get("head")?.require(Str)?, head)?
  xsh_test.same("wait arm method", passed_report.get("method")?.require(Str)?, "squash")?
  xsh_test.has("--required reached gh", (pass_dir / "gh.log").read_text()?, "--required")?
  xsh_test.expect(passed.requests.len() == 2, "wait arm did not read and mutate exactly once")?

  let fail_dir = arm_dir("wait-fail")?
  write_head(fail_dir, head)?
  write_checks_at(fail_dir, 1, pending_checks, 8)?
  write_checks_at(fail_dir, 2, failing_checks, 1)?
  let failed = run_api(fail_dir, ["owner/repo#7", "--wait", "--arm", "--interval", "0", "--timeout", "10"], [])?
  xsh_test.same_int(f"wait fail exit: {failed.err}", failed.code, 4)?
  let failed_report = json.decode(failed.out)?.require(Map[Any])?
  xsh_test.same("wait fail verdict", failed_report.get("verdict")?.require(Str)?, "fail")?
  xsh_test.same("wait fail armed", failed_report.get("armed")?.require(Str)?, "refused")?
  xsh_test.same("wait fail reason", failed_report.get("reason")?.require(Str)?, "checks_failed")?
  xsh_test.expect(failed_report.get("failures")?.require(List[Any])?.len() == 1, "wait fail did not name the failure")?
  xsh_test.expect(failed.requests.len() == 0, "failed checks armed auto-merge")?

  let timeout_dir = arm_dir("wait-timeout")?
  write_head(timeout_dir, head)?
  write_checks_at(timeout_dir, 1, pending_checks, 8)?
  let timed_out = run_api(timeout_dir, ["owner/repo#7", "--wait", "--arm", "--interval", "0", "--timeout", "0"], [])?
  xsh_test.same_int(f"wait timeout exit: {timed_out.err}", timed_out.code, 5)?
  let timeout_report = json.decode(timed_out.out)?.require(Map[Any])?
  xsh_test.same("wait timeout verdict", timeout_report.get("verdict")?.require(Str)?, "timeout")?
  xsh_test.same("wait timeout reason", timeout_report.get("reason")?.require(Str)?, "checks_timeout")?
  xsh_test.expect(timed_out.requests.len() == 0, "timeout armed auto-merge")?

  let stale_dir = arm_dir("wait-stale")?
  write_head(stale_dir, other)?
  write_checks_at(stale_dir, 1, passing_checks, 0)?
  write_checks_at(stale_dir, 2, passing_checks, 0)?
  let stale = run_api(stale_dir, ["owner/repo#7", "--wait", "--arm", "--integrated", head, "--interval", "0", "--timeout", "10"], [])?
  xsh_test.same_int(f"wait stale exit: {stale.err}", stale.code, 4)?
  let stale_report = json.decode(stale.out)?.require(Map[Any])?
  xsh_test.same("wait stale reason", stale_report.get("reason")?.require(Str)?, "head_changed")?
  xsh_test.expect(stale.requests.len() == 0, "stale head armed auto-merge")?
  Ok()
}

proc survey_node(number: Int, head: Str, extra: Map[Any]) -> Map[Any] {
  var node: Map[Any] = {number: number, url: f"https://example.test/pull/{number}", isDraft: false, headRefOid: head, mergeable: "MERGEABLE", mergeStateStatus: "CLEAN", autoMergeRequest: null}
  for {key, value} in extra { node = node.set(key, value) }
  node
}

proc survey_reply(nodes: List[Any], auto_merge: Bool) -> Reply {
  let repository = repo_node({autoMergeAllowed: auto_merge}).set("pullRequests", {nodes: nodes})
  gql_reply("SurveyPulls", {repository: repository})
}

proc pr_watch_survey_case() -> Result[Unit, Error] {
  let head = "c".repeat(40)?
  let dir = arm_dir("survey")?
  let one_nodes: List[Any] = [
    survey_node(1, head, {autoMergeRequest: {enabledAt: "2027-01-01T00:00:00Z", mergeMethod: "SQUASH"}}),
    survey_node(2, head, {isDraft: true}),
    survey_node(3, head, {}),
    survey_node(4, head, {}),
    survey_node(5, head, {mergeStateStatus: "BEHIND"}),
    survey_node(6, head, {mergeable: "CONFLICTING", mergeStateStatus: "DIRTY"}),
    survey_node(7, head, {}),
    survey_node(8, head, {}),
  ]
  let three_nodes: List[Any] = [survey_node(3, head, {}), survey_node(1, head, {})]
  let two_nodes: List[Any] = [survey_node(1, head, {})]
  (dir / "checks-owner_one-3").write("""[{"name":"ci","bucket":"pass","link":"https://example.test/ci"}]\n""")?
  (dir / "exit-owner_one-3").write("0\n")?
  (dir / "checks-owner_one-4").write("""[{"name":"ci","bucket":"pending","link":"https://example.test/ci"}]\n""")?
  (dir / "exit-owner_one-4").write("8\n")?
  (dir / "checks-owner_one-7").write("""[{"name":"ci","bucket":"fail","link":"https://example.test/ci"}]\n""")?
  (dir / "exit-owner_one-7").write("1\n")?
  (dir / "checks-owner_one-8").write("""[{"name":"ci","bucket":"pass","link":"https://example.test/ci"},{"name":"docs","bucket":"skipping","link":"https://example.test/docs"}]\n""")?
  (dir / "exit-owner_one-8").write("0\n")?
  (dir / "checks-owner_three-1").write("""[{"name":"ci","bucket":"pass","link":"https://example.test/ci"}]\n""")?
  (dir / "exit-owner_three-1").write("0\n")?
  (dir / "checks-owner_three-3").write("""[{"name":"ci","bucket":"pass","link":"https://example.test/ci"}]\n""")?
  (dir / "exit-owner_three-3").write("0\n")?
  let res = run_api(dir, ["survey", "owner/two", "owner/one", "owner/three"], [
    survey_reply(one_nodes, true),
    survey_reply(three_nodes, true),
    survey_reply(two_nodes, false),
  ])?
  xsh_test.same_int(f"survey exit: {res.err}", res.code, 0)?
  let report = json.decode(res.out)?.require(Map[Any])?
  let rows = report.get("prs")?.require(List[Any])?
  let labels = [row.require(Map[Any])?.get("pr")?.require(Str)? ?? "" for row in rows]
  xsh_test.same("survey order", labels.join(separator: ","), "owner/one#3,owner/one#8,owner/three#1,owner/three#3")?
  let first = rows[0].require(Map[Any])?
  xsh_test.same("survey url", first.get("url")?.require(Str)?, "https://example.test/pull/3")?
  xsh_test.same("survey head", first.get("head")?.require(Str)?, head)?
  xsh_test.same("survey verdict", first.get("verdict")?.require(Str)?, "pass")?
  xsh_test.expect(first.get("armed")? == false and first.get("eligible")? == true and first.get("reason")? == null, f"survey row fields: {json.encode(first)?}")?
  xsh_test.lacks("survey never mutates", res.requests.join(separator: " "), "enablePullRequestAutoMerge")?
  xsh_test.expect(res.requests.len() == 3, "survey made one read per repository")?

  let limited = arm_dir("survey-limit")?
  let limited_run = run_api(limited, ["survey", "owner/one", "--limit", "2"], [survey_reply([survey_node(1, head, {autoMergeRequest: {enabledAt: "x", mergeMethod: "SQUASH"}}), survey_node(2, head, {isDraft: true})], true)])?
  xsh_test.same_int(f"survey limit exit: {limited_run.err}", limited_run.code, 0)?
  xsh_test.has("limit forwarded to GitHub", limited_run.requests[0], "\"first\":2")?
  let limited_report = json.decode(limited_run.out)?.require(Map[Any])?
  xsh_test.expect(limited_report.get("prs")?.require(List[Any])?.len() == 0, "armed and draft rows are not stranded")?
  let survey_usage = arm_dir("survey-usage")?
  let plain_overlay: Map[Str] = {PATH: f"{arm_bin.display()}:{base_path}", SYNC_XSH_CACHE: cache}
  xsh_test.same_int("survey without a repository", run_tool("pr-watch", ["survey"], survey_usage, plain_overlay)?.code, 2)?
  xsh_test.same_int("survey bad repository", run_tool("pr-watch", ["survey", "bogus"], survey_usage, plain_overlay)?.code, 2)?
  xsh_test.same_int("survey bad limit", run_tool("pr-watch", ["survey", "owner/one", "--limit", "0"], survey_usage, plain_overlay)?.code, 2)?
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "gh-thread-reply-resolve-react" => gh_thread_case()
    "pr-watch-filters-since" => pr_watch_case()
    "pr-watch-reads-everything" => pr_watch_reads_everything()
    "pr-watch-waits-for-a-verdict" => pr_wait_case()
    "pr-watch-queue" => queue_case()
    "pr-watch-arms-auto-merge" => pr_watch_arm_case()
    "pr-watch-waits-then-arms" => pr_watch_wait_arm_case()
    "pr-watch-surveys-stranded" => pr_watch_survey_case()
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
  "pr-watch-queue", "pr-watch-arms-auto-merge", "pr-watch-waits-then-arms", "pr-watch-surveys-stranded",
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
