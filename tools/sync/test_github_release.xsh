##! Release helpers over a loopback GitHub REST server: pnpm metadata, usr-hook release decisions and draft publishing.
##! The test spawns itself with `--serve DIR` for the fake API and runs the entry script with `GITHUB_API_URL` pointing at it.

error TestError = Failed

const SHA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const TAG = "usr-hook-release-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const HEX64 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const TOKEN = "gh-test-token"
const ARCHIVE_DARWIN = "usr-hook-aarch64-apple-darwin.tar.xz"
const ARCHIVE_LINUX = "usr-hook-x86_64-unknown-linux-musl.tar.xz"

type Header = {name: Str, value: Str}
type Request = {method: Str, target: Str, auth: Str, body: Bytes}
type Call = {method: Str, target: Str, auth: Str, body: Str}
type Server = {handle: ProcessHandle, port: Int, dir: Path}
type Run = {code: Int, stdout: Str, stderr: Str, output: Str}
type Config = {lookup_status: Int, lookup_body: Str, latest_body: Str, upload_fail_name: Str, release_id: Int}

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(TestError.Failed(detail)) when !condition
  Ok()
}

proc same(label: Str, got: Str, want: Str) -> Result[Unit, Error] {
  expect(got == want, f"{label}: expected {json.encode(want)?}, got {json.encode(got)?}")
}

proc has(label: Str, text: Str, needle: Str) -> Result[Unit, Error] {
  expect(needle in text, f"{label}: expected {json.encode(needle)?} in {json.encode(text)?}")
}

pure latest_body() -> Str {
  f"{{\"tag_name\":\"v12.23.0\",\"assets\":[{{\"name\":\"pnpm-darwin-arm64.tar.gz\",\"digest\":\"sha256:{HEX64}\",\"label\":\"macOS\"}}],\"body\":\"release notes\"}}"
}

pure reason_phrase(status: Int) -> Str {
  match status {
    200 => "OK"
    201 => "Created"
    204 => "No Content"
    404 => "Not Found"
    500 => "Internal Server Error"
    else => "Status"
  }
}

proc query_name(target: Str) -> Str {
  let marker = "?name="
  let at = target.find(marker)
  if at == null { return "" }
  let raw = target.byte_slice(at + marker.byte_len())
  raw.percent_decode() ?? raw
}

proc read_request(connection: TcpConnection) -> Result[Request?, Error] {
  var got = b""
  while true {
    let head = net.parse_request_head(got)?
    if head != null {
      var auth = ""
      var length = 0
      for header in head.headers {
        let name = header.name.lower()
        if name == "authorization" { auth = header.value }
        if name == "content-length" { length = header.value as Int }
      }
      if got.len() >= head.consumed + length {
        let body = if length > 0 { got[head.consumed..head.consumed + length] } else { b"" }
        return Ok(Request(method: head.method, target: head.target, auth: auth, body: body))
      }
    }
    let piece = connection.recv(65536, timeout: 5s)?
    return Ok(null) when piece.is_empty()
    got = bytes.concat([got, piece])
  }
  Ok(null)
}

proc answer(dir: Path, port: Int, connection: TcpConnection) -> Result[Unit, Error] {
  guard let request = read_request(connection)? else { return Ok(()) }
  let config = json.decode((dir / "config.json").read_text()?)?.require(Map[Any])?
  let log = dir / "requests.log"
  let earlier = match log.read_text() {
    Ok(text) => text
    Err(_) => ""
  }
  let line = json.encode({method: request.method, target: request.target, auth: request.auth, body: request.body.decode_lossy()})?
  log.write_atomic(f"{earlier}{line}\n")?
  var status = 404
  var response = bytes.from_text("{\"message\":\"Not Found\"}")
  let target = request.target
  if request.method == "GET" and target == "/repos/pnpm/pnpm/releases/latest" {
    status = 200
    response = bytes.from_text(config.get("latest_body")?.require(Str)?)
  } else if request.method == "GET" and target.starts_with("/repos/o/r/releases/tags/") {
    status = config.get("lookup_status")?.require(Int)?
    response = bytes.from_text(config.get("lookup_body")?.require(Str)?)
  } else if request.method == "POST" and target == "/repos/o/r/releases" {
    status = 201
    let id = config.get("release_id")?.require(Int)?
    let upload_url = f"http://127.0.0.1:{port}/upload/{id}{{?name,label}}"
    response = bytes.from_text(json.encode({id: id, upload_url: upload_url})?)
  } else if request.method == "POST" and target.starts_with("/upload/") {
    let name = query_name(target)
    let fail_name = config.get("upload_fail_name")?.require(Str)?
    if name == fail_name {
      status = 500
      response = bytes.from_text("{\"message\":\"upload failed\"}")
    } else {
      status = 201
      response = bytes.from_text(json.encode({id: 1, name: name})?)
    }
  } else if request.method == "PATCH" and target.starts_with("/repos/o/r/releases/") {
    status = 200
    response = bytes.from_text("{}")
  } else if request.method == "DELETE" and target.starts_with("/repos/o/r/releases/") {
    status = 204
    response = bytes.from_text("")
  }
  let head = f"HTTP/1.1 {status} {reason_phrase(status)}\r\nContent-Type: application/json\r\nContent-Length: {response.len()}\r\nConnection: close\r\n\r\n"
  let _ = connection.send(bytes.concat([bytes.from_text(head), response]), timeout: 30s)
  Ok(())
}

proc serve(dir: Path) -> Result[Unit, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  let port = listener.port
  (dir / "port").write_atomic(f"{port}\n")?
  while true {
    let connection = match listener.accept() {
      Ok(found) => found
      Err(_) => { break }
    }
    match answer(dir, port, connection) {
      Ok(_) => {}
      Err(found) => eprint f"github-release test server: {found.message}"
    }
    let _ = connection.close()
  }
  Ok(())
}

proc repository_root() -> Result[Path, Error] {
  guard let script = module.path() else { return Err(TestError.Failed("cannot locate the test script")) }
  Ok(script.parent().parent().parent())
}

proc env_bytes(found: Map[Str]) -> Result[Map[Str, Bytes], Error] {
  var out: Map[Str, Bytes] = {}
  for pair in found { out = out.set(pair.key, bytes.from_text(pair.value)) }
  Ok(out)
}

proc start_server(root: Path, base: Path) -> Result[Server, Error] {
  guard let script = module.path() else { return Err(TestError.Failed("cannot locate the test script")) }
  let dir = base / "server"
  dir.mkdir()?
  let exe = applet.current_exe()?.display()
  let out_file = base / "server.out"
  let err_file = base / "server.err"
  let port_file = dir / "port"
  let plan = process.command_argv(exe, [exe, script.display(), "--serve", dir.display()], cwd: root, stdin: b"", stdout: out_file, stderr: err_file)
  let handle = spawn plan?
  var port = 0
  let deadline = time.monotonic()? + 30000000000
  while port == 0 {
    match port_file.read_text() {
      Ok(text) => match text.trim().parse_int() {
        Ok(found) => { if found > 0 { port = found } }
        Err(_) => {}
      }
      Err(_) => {}
    }
    if port == 0 {
      let finished = process.wait_timeout([handle], 0ms)?
      if finished != null {
        let detail = err_file.read_text() ?? ""
        return Err(TestError.Failed(f"the fake GitHub server exited before listening: {detail}"))
      }
      if time.monotonic()? > deadline {
        let _ = handle.cancel(kill_after: 0ms)
        let detail = err_file.read_text() ?? ""
        return Err(TestError.Failed(f"the fake GitHub server did not listen in 30 s: {detail}"))
      }
      time.sleep(20ms)?
    }
  }
  Ok(Server(handle: handle, port: port, dir: dir))
}

proc reset(server: Server, lookup_status: Int = 404, lookup_body: Str = "{\"message\":\"Not Found\"}", upload_fail_name: Str = "") -> Result[Unit, Error] {
  let config = Config(lookup_status: lookup_status, lookup_body: lookup_body, latest_body: latest_body(), upload_fail_name: upload_fail_name, release_id: 7)
  (server.dir / "config.json").write_atomic(json.encode(config)?)?
  (server.dir / "requests.log").write("")?
  Ok(())
}

proc requests(server: Server) -> Result[List[Call], Error] {
  let log = server.dir / "requests.log"
  let text = match log.read_text() {
    Ok(found) => found
    Err(_) => ""
  }
  var found: List[Call] = []
  for line in text.lines() {
    if line != "" { found = found.push(json.decode(line)?.require(Call)?) }
  }
  Ok(found)
}

proc run_client(root: Path, server: Server, base: Path, label: Str, words: List[Str], overrides: Map[Str]) -> Result[Run, Error] {
  let out_file = base / f"{label}.out"
  let err_file = base / f"{label}.err"
  let output_file = base / f"{label}.github-output"
  output_file.write("")?
  var environment: Map[Str] = {}
  environment = environment.set("GITHUB_API_URL", f"http://127.0.0.1:{server.port}")
  environment = environment.set("GITHUB_TOKEN", TOKEN)
  environment = environment.set("GITHUB_REPOSITORY", "o/r")
  environment = environment.set("SOURCE_SHA", SHA)
  environment = environment.set("GITHUB_RUN_ID", "9")
  environment = environment.set("DRIFTED", "false")
  for pair in overrides { environment = environment.set(pair.key, pair.value) }
  for word in words {
    if TOKEN in word { return Err(TestError.Failed("the token was passed in argv")) }
  }
  var resolved: List[Str] = []
  for word in words {
    resolved = resolved.push(if word == "@github-output" { output_file.display() } else { word })
  }
  for word in resolved {
    if TOKEN in word { return Err(TestError.Failed("the token was passed in argv")) }
  }
  let exe = applet.current_exe()?.display()
  let script = fp"{root}/tools/sync/github_release.xsh"
  let plan = process.command_argv(exe, [exe, script.display()] + resolved, cwd: root, env: env_bytes(environment)?, stdin: b"", stdout: out_file, stderr: err_file)
  let status = process.run(plan)?
  let code = match status.exit_code() {
    Ok(value) => value
    else => -1
  }
  let stdout = out_file.read_text() ?? ""
  let stderr = err_file.read_text() ?? ""
  let output = output_file.read_text() ?? ""
  if TOKEN in stdout or TOKEN in stderr or TOKEN in output {
    return Err(TestError.Failed(f"{label}: the client printed the token"))
  }
  Ok(Run(code: code, stdout: stdout, stderr: stderr, output: output))
}

proc single(key: Str, value: Str) -> Map[Str] {
  let found: Map[Str] = {}
  found.set(key, value)
}

proc write_dist(base: Path, label: Str) -> Result[Path, Error] {
  let dir = base / label
  dir.mkdir()?
  for name in [ARCHIVE_DARWIN, ARCHIVE_LINUX, "SHA256SUMS", "notes.txt"] { (dir / name).write(name)? }
  Ok(dir)
}

proc pnpm_metadata_case(root: Path, server: Server, base: Path) -> Result[Unit, Error] {
  reset(server)?
  let ran = run_client(root, server, base, "pnpm", ["pnpm", "--github-output", "@github-output"], {})?
  same("exit", f"{ran.code}", "0")?
  same("stdout", ran.stdout, "")?
  same("stderr", ran.stderr, "")?
  let expected = f"{{\"assets\":[{{\"digest\":\"sha256:{HEX64}\",\"name\":\"pnpm-darwin-arm64.tar.gz\"}}],\"tag_name\":\"v12.23.0\"}}"
  same("github output", ran.output, f"result={expected}\n")?
  let calls = requests(server)?
  same("call count", f"{calls.len()}", "1")?
  same("method", calls[0].method, "GET")?
  same("target", calls[0].target, "/repos/pnpm/pnpm/releases/latest")?
  same("auth", calls[0].auth, f"Bearer {TOKEN}")?
  Ok()
}

proc matching_hook_sources_case(root: Path, server: Server, base: Path) -> Result[Unit, Error] {
  reset(server)?
  let ran = run_client(root, server, base, "decide-false", ["decide", "--github-output", "@github-output"], {})?
  same("exit", f"{ran.code}", "0")?
  same("stdout", ran.stdout, "hook sources match the pinned release; nothing to build\n")?
  same("stderr", ran.stderr, "")?
  same("github output", ran.output, "release=false\n")?
  same("call count", f"{requests(server)?.len()}", "0")?
  Ok()
}

proc drifted_builds_case(root: Path, server: Server, base: Path) -> Result[Unit, Error] {
  reset(server)?
  let ran = run_client(root, server, base, "decide-true", ["decide", "--github-output", "@github-output"], single("DRIFTED", "true"))?
  same("exit", f"{ran.code}", "0")?
  same("stdout", ran.stdout, "")?
  same("stderr", ran.stderr, "")?
  same("github output", ran.output, "release=true\n")?
  let calls = requests(server)?
  same("call count", f"{calls.len()}", "1")?
  same("method", calls[0].method, "GET")?
  same("target", calls[0].target, f"/repos/o/r/releases/tags/{TAG}")?
  same("auth", calls[0].auth, f"Bearer {TOKEN}")?
  Ok()
}

proc drifted_found_case(root: Path, server: Server, base: Path) -> Result[Unit, Error] {
  reset(server, lookup_status: 200, lookup_body: "{\"id\":1}")?
  let ran = run_client(root, server, base, "decide-found", ["decide", "--github-output", "@github-output"], single("DRIFTED", "true"))?
  same("exit", f"{ran.code}", "0")?
  same("stdout", ran.stdout, f"{TAG} already exists\n")?
  same("stderr", ran.stderr, "")?
  same("github output", ran.output, "release=false\n")?
  let calls = requests(server)?
  same("call count", f"{calls.len()}", "1")?
  same("target", calls[0].target, f"/repos/o/r/releases/tags/{TAG}")?
  same("auth", calls[0].auth, f"Bearer {TOKEN}")?
  Ok()
}

proc lookup_error_case(root: Path, server: Server, base: Path) -> Result[Unit, Error] {
  reset(server, lookup_status: 500, lookup_body: "{\"message\":\"lookup failed\"}")?
  let ran = run_client(root, server, base, "decide-500", ["decide", "--github-output", "@github-output"], single("DRIFTED", "true"))?
  same("exit", f"{ran.code}", "1")?
  same("stdout", ran.stdout, "")?
  same("stderr", ran.stderr, f"github-release: lookup {TAG} failed: HTTP 500: lookup failed\n")?
  same("github output", ran.output, "")?
  let calls = requests(server)?
  same("call count", f"{calls.len()}", "1")?
  same("target", calls[0].target, f"/repos/o/r/releases/tags/{TAG}")?
  same("auth", calls[0].auth, f"Bearer {TOKEN}")?
  Ok()
}

proc bad_drift_case(root: Path, server: Server, base: Path) -> Result[Unit, Error] {
  for value in ["", "maybe"] {
    reset(server)?
    let ran = run_client(root, server, base, f"decide-drift-{value}", ["decide", "--github-output", "@github-output"], single("DRIFTED", value))?
    same("exit", f"{ran.code}", "1")?
    same("stdout", ran.stdout, "")?
    same("stderr", ran.stderr, f"github-release: drifted must be true or false, got: {value}\n")?
    same("github output", ran.output, "")?
    same("call count", f"{requests(server)?.len()}", "0")?
  }
  Ok()
}

proc bad_sha_case(root: Path, server: Server, base: Path) -> Result[Unit, Error] {
  for value in ["abc", "GGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGG"] {
    reset(server)?
    let ran = run_client(root, server, base, f"decide-sha-{value.byte_len()}", ["decide", "--github-output", "@github-output"], single("SOURCE_SHA", value))?
    same("exit", f"{ran.code}", "1")?
    same("stdout", ran.stdout, "")?
    same("stderr", ran.stderr, f"github-release: not a full commit sha: {value}\n")?
    same("github output", ran.output, "")?
    same("call count", f"{requests(server)?.len()}", "0")?
  }
  Ok()
}

proc publish_ok_case(root: Path, server: Server, base: Path) -> Result[Unit, Error] {
  reset(server)?
  let dist = write_dist(base, "dist-ok")?
  let ran = run_client(root, server, base, "publish-ok", ["publish", "--dir", dist.display()], {})?
  same("exit", f"{ran.code}", "0")?
  same("stdout", ran.stdout, f"uploaded {ARCHIVE_DARWIN}\nuploaded {ARCHIVE_LINUX}\nuploaded SHA256SUMS\n")?
  same("stderr", ran.stderr, "")?
  same("github output", ran.output, "")?
  let calls = requests(server)?
  same("call count", f"{calls.len()}", "5")?
  same("create method", calls[0].method, "POST")?
  same("create target", calls[0].target, "/repos/o/r/releases")?
  let expected_create = json.encode({tag_name: TAG, target_commitish: SHA, name: TAG, body: f"Built from {SHA} by run 9.", prerelease: true, draft: true})?
  same("create body", json.encode(json.decode(calls[0].body)?.require(Map[Any])?)?, expected_create)?
  same("upload darwin method", calls[1].method, "POST")?
  same("upload darwin target", calls[1].target, f"/upload/7?name={ARCHIVE_DARWIN}")?
  same("upload darwin body", calls[1].body, ARCHIVE_DARWIN)?
  same("upload linux method", calls[2].method, "POST")?
  same("upload linux target", calls[2].target, f"/upload/7?name={ARCHIVE_LINUX}")?
  same("upload linux body", calls[2].body, ARCHIVE_LINUX)?
  same("upload sums method", calls[3].method, "POST")?
  same("upload sums target", calls[3].target, "/upload/7?name=SHA256SUMS")?
  same("upload sums body", calls[3].body, "SHA256SUMS")?
  same("update method", calls[4].method, "PATCH")?
  same("update target", calls[4].target, "/repos/o/r/releases/7")?
  same("update body", calls[4].body, "{\"draft\":false}")?
  for index in range(calls.len()) {
    same(f"call {index} auth", calls[index].auth, f"Bearer {TOKEN}")?
  }
  Ok()
}

proc publish_upload_failure_case(root: Path, server: Server, base: Path) -> Result[Unit, Error] {
  reset(server, upload_fail_name: ARCHIVE_LINUX)?
  let dist = write_dist(base, "dist-fail")?
  let ran = run_client(root, server, base, "publish-fail", ["publish", "--dir", dist.display()], {})?
  same("exit", f"{ran.code}", "1")?
  same("stdout", ran.stdout, f"uploaded {ARCHIVE_DARWIN}\n")?
  same("stderr", ran.stderr, f"github-release: upload {ARCHIVE_LINUX} failed: HTTP 500: upload failed\n")?
  same("github output", ran.output, "")?
  let calls = requests(server)?
  same("call count", f"{calls.len()}", "4")?
  same("create target", calls[0].target, "/repos/o/r/releases")?
  same("first upload target", calls[1].target, f"/upload/7?name={ARCHIVE_DARWIN}")?
  same("second upload target", calls[2].target, f"/upload/7?name={ARCHIVE_LINUX}")?
  same("delete method", calls[3].method, "DELETE")?
  same("delete target", calls[3].target, "/repos/o/r/releases/7")?
  same("delete body", calls[3].body, "")?
  for index in range(calls.len()) {
    same(f"call {index} auth", calls[index].auth, f"Bearer {TOKEN}")?
  }
  Ok()
}

proc publish_missing_sums_case(root: Path, server: Server, base: Path) -> Result[Unit, Error] {
  reset(server)?
  let without_sums = base / "dist-no-sums"
  without_sums.mkdir()?
  (without_sums / ARCHIVE_DARWIN).write(ARCHIVE_DARWIN)?
  let no_sums = run_client(root, server, base, "publish-no-sums", ["publish", "--dir", without_sums.display()], {})?
  same("no sums exit", f"{no_sums.code}", "1")?
  same("no sums stdout", no_sums.stdout, "")?
  same("no sums stderr", no_sums.stderr, f"github-release: {without_sums.display()} needs SHA256SUMS and at least one archive, found: {ARCHIVE_DARWIN}\n")?
  same("no sums github output", no_sums.output, "")?
  same("no sums call count", f"{requests(server)?.len()}", "0")?
  let without_archive = base / "dist-no-archive"
  without_archive.mkdir()?
  (without_archive / "SHA256SUMS").write("SHA256SUMS")?
  let no_archive = run_client(root, server, base, "publish-no-archive", ["publish", "--dir", without_archive.display()], {})?
  same("no archive exit", f"{no_archive.code}", "1")?
  same("no archive stdout", no_archive.stdout, "")?
  same("no archive stderr", no_archive.stderr, f"github-release: {without_archive.display()} needs SHA256SUMS and at least one archive, found: SHA256SUMS\n")?
  same("no archive github output", no_archive.output, "")?
  same("no archive call count", f"{requests(server)?.len()}", "0")?
  Ok()
}

# The release job checks out only the files that the workflow lists.
proc sparse_checkout_case(root: Path, server: Server, base: Path) -> Result[Unit, Error] {
  reset(server)?
  let sparse = base / "sparse"
  let workflow = (root / ".github/workflows/usr-hook-release.yml").read_text()?
  var listed: List[Str] = []
  for block in workflow.split("sparse-checkout: |\n")[1..] {
    let files = block.split("sparse-checkout-cone-mode")[0].fields()
    if "tools/sync/github-release.sh" in files { listed = files }
  }
  expect(!listed.is_empty(), "no job checks out the release helper")?
  for name in listed {
    (sparse / name).parent().mkdir(parents: true)?
    (root / name).copy(to: sparse / name)?
  }
  for needed in ["bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"] { expect(needed in listed, f"the release job does not check out {needed}")? }
  let ran = run_client(sparse, server, base, "sparse", ["decide", "--github-output", "@github-output"], {})?
  same("stderr", ran.stderr, "")?
  same("exit", f"{ran.code}", "0")?
  same("github output", ran.output, "release=false\n")
}

proc report(name: Str, outcome: Result[Unit, Error]) -> Bool {
  match outcome {
    Ok(_) => {
      print f"PASS {name}"
      true
    }
    Err(found) => {
      eprint f"FAIL {name}: {found.message}"
      false
    }
  }
}

proc main() -> Result[Int, Error] {
  if args.len() >= 2 and args[0] == "--serve" {
    serve(Path(args[1]))?
    return Ok(0)
  }
  let root = repository_root()?
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let base = scratch.host_path()?
  let server = start_server(root, base)?
  defer { let _ = server.handle.cancel(kill_after: 1s) }
  var failures = 0
  if !report("passes-only-public-pnpm-release-metadata-to-host-sync", pnpm_metadata_case(root, server, base)) { failures += 1 }
  if !report("matching-hook-sources-build-nothing-and-make-no-api-call", matching_hook_sources_case(root, server, base)) { failures += 1 }
  if !report("drifted-sources-build-when-no-release-exists-for-the-commit", drifted_builds_case(root, server, base)) { failures += 1 }
  if !report("drifted-sources-build-nothing-when-commit-already-has-a-release", drifted_found_case(root, server, base)) { failures += 1 }
  if !report("a-lookup-error-other-than-404-fails-the-step", lookup_error_case(root, server, base)) { failures += 1 }
  if !report("a-drift-value-other-than-true-or-false-fails-before-any-api-call", bad_drift_case(root, server, base)) { failures += 1 }
  if !report("a-short-or-non-hex-commit-is-refused", bad_sha_case(root, server, base)) { failures += 1 }
  if !report("publish-uploads-every-archive-then-sha256sums-to-a-draft-and-publishes-it-last", publish_ok_case(root, server, base)) { failures += 1 }
  if !report("a-failed-upload-deletes-the-draft-and-never-publishes-it", publish_upload_failure_case(root, server, base)) { failures += 1 }
  if !report("publish-refuses-a-directory-without-sha256sums-before-creating-a-release", publish_missing_sums_case(root, server, base)) { failures += 1 }
  if !report("the-release-job-checks-out-every-file-that-the-helper-loads", sparse_checkout_case(root, server, base)) { failures += 1 }
  Ok(failures)
}

let outcome = main()
let failures = match outcome {
  Ok(value) => value
  Err(found) => {
    eprint f"github-release test: {found.message}"
    1
  }
}
exit if failures > 0 { 1 } else { 0 }
