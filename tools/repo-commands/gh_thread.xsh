##! Reply to, resolve, or react on a GitHub pull-request review thread or comment, so skills do not retype the GraphQL and REST plumbing (USR-185).

use footer

error GhThreadError = Usage | Command

type Ran = {code: Int, out: Str, err: Str}

const REACTIONS = ["+1", "-1", "laugh", "hooray", "confused", "heart", "rocket", "eyes"]

const USAGE = """
usage: gh-thread <command> [args]
       gh-thread -h | --version

  reply THREAD_ID --body TEXT    reply to a review thread (PRRT_...)
  resolve THREAD_ID              resolve a review thread
  react COMMENT_ID --content R   react to a pull-request review comment
                                 R is one of: +1 -1 laugh hooray confused heart rocket eyes
"""

proc usage(detail: Str) -> Error {
  GhThreadError.Usage(f"{detail}\n{USAGE}")
}

proc run_capture(argv: List[Str]) -> Result[Ran, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/out"
  let err = fp"{scratch.host_path()?}/err"
  let status = process.run(process.command_argv(argv[0], argv, stdout: out, stderr: err))?
  Ok(Ran(code: status.exit_code() ?? 1, out: out.read_text() ?? "", err: err.read_text() ?? ""))
}

proc gh(argv: List[Str]) -> Result[Unit, Error] {
  let ran = run_capture(["gh"] + argv)?
  if ran.code != 0 {
    return Err(GhThreadError.Command(f"gh {argv.join(separator: " ")} failed ({ran.code}): {ran.err.trim()}"))
  }
  Ok()
}

proc flag_value(argv: List[Str], flag: Str) -> Result[Str, Error] {
  var index = 0
  while index < argv.len() {
    if argv[index] == flag {
      if index + 1 >= argv.len() { return Err(usage(f"{flag} requires a value")) }
      return Ok(argv[index + 1])
    }
    index += 1
  }
  Err(usage(f"{flag} is required"))
}

proc dispatch(argv: List[Str]) -> Result[Int, Error] {
  if argv == ["-h"] or argv == ["--help"] {
    footer.help(USAGE)
    return Ok(0)
  }
  if argv.len() == 0 { return Err(usage("a command is required")) }
  let command = argv[0]
  let rest = argv[1..]
  if command == "reply" {
    if rest.len() < 1 { return Err(usage("reply requires a thread id")) }
    let body = flag_value(rest, "--body")?
    let query = "mutation($id:ID!,$body:String!){addPullRequestReviewThreadReply(input:{pullRequestReviewThreadId:$id,body:$body}){comment{id}}}"
    gh(["api", "graphql", "-f", f"query={query}", "-f", f"id={rest[0]}", "-f", f"body={body}"])?
    return Ok(0)
  }
  if command == "resolve" {
    if rest.len() < 1 { return Err(usage("resolve requires a thread id")) }
    let query = "mutation($id:ID!){resolveReviewThread(input:{threadId:$id}){thread{isResolved}}}"
    gh(["api", "graphql", "-f", f"query={query}", "-f", f"id={rest[0]}"])?
    return Ok(0)
  }
  if command == "react" {
    if rest.len() < 1 { return Err(usage("react requires a comment id")) }
    let content = flag_value(rest, "--content")?
    if content not in REACTIONS { return Err(usage(f"unsupported reaction {content}")) }
    gh(["api", "-X", "POST", f"repos/{{owner}}/{{repo}}/pulls/comments/{rest[0]}/reactions", "-f", f"content={content}"])?
    return Ok(0)
  }
  Err(usage(f"unknown command {command}"))
}

match dispatch(args) {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"gh-thread: {failure.message}"
    exit 2 when failure is GhThreadError.Usage
    exit 1
  }
}
