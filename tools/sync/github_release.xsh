##! GitHub release helpers for CI: pnpm release metadata, the usr-hook release decision, and draft release publishing.
##! `GITHUB_API_URL` selects the REST base and `GITHUB_TOKEN` supplies the bearer token; uploads use the release's `upload_url`.

use sync_net

const DEFAULT_API_URL = "https://api.github.com"
const BODY_LIMIT = 536870912
const REQUEST_TIMEOUT = 60s
const CONNECT_TIMEOUT = 10s
const SAFE_QUOTE = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-~"
const HEX_DIGITS = "0123456789ABCDEF"
const USAGE = "usage: github-release.sh pnpm [--github-output FILE] | decide [--github-output FILE] | publish --dir DIR"

error ReleaseError = Failed

type Header = {name: Str, value: Str}
type Reply = {status: Int, body: Bytes}
type RepoRef = {owner: Str, repo: Str}
type Decision = {release: Bool, info: List[Str]}

pure quote(text: Str) -> Str {
  var out = ""
  for position in range(text.byte_len()) {
    let code = text.byte_at(position) ?? 0
    let char = text.byte_slice(position, 1)
    if code < 128 and char in SAFE_QUOTE {
      out += char
    } else {
      out += "%" + HEX_DIGITS.byte_slice(code / 16, 1) + HEX_DIGITS.byte_slice(code % 16, 1)
    }
  }
  out
}

proc failure(message: Str) -> Error {
  ReleaseError.Failed(message)
}

proc api_base() -> Result[Str, Error] {
  let raw = env.get_or("GITHUB_API_URL", DEFAULT_API_URL)?
  var trimmed = raw.trim()
  while trimmed.ends_with("/") { trimmed = trimmed.byte_slice(0, trimmed.byte_len() - 1) }
  return Err(failure("GITHUB_API_URL is empty")) when trimmed == ""
  Ok(trimmed)
}

proc message_of(body: Bytes) -> Str {
  let text = body.decode_lossy().trim()
  if text == "" { return "" }
  match json.decode(text) {
    Ok(value) => match value.require(Map[Any]) {
      Ok(table) => match table.get("message") {
        Ok(found) => match found.require(Str) {
          Ok(message) => message
          Err(_) => text
        }
        Err(_) => text
      }
      Err(_) => text
    }
    Err(_) => text
  }
}

proc parse_json(body: Bytes, what: Str) -> Result[Any, Error] {
  let text = match body.utf8() {
    Ok(found) => found
    Err(_) => { return Err(failure(f"{what}: reply is not UTF-8")) }
  }
  match json.decode(text) {
    Ok(value) => Ok(value)
    Err(found) => Err(failure(f"{what}: reply is not JSON: {found.message}"))
  }
}

proc base_headers(token: Str) -> List[Header] {
  var headers: List[Header] = [
    Header(name: "Accept", value: "application/vnd.github+json"),
    Header(name: "User-Agent", value: "usr-github-release"),
    Header(name: "X-GitHub-Api-Version", value: "2022-11-28"),
  ]
  if token != "" { headers = headers.push(Header(name: "Authorization", value: f"Bearer {token}")) }
  headers
}

proc send(method: Str, url: Str, token: Str, content_type: Str, payload: Bytes?) -> Result[Reply, Error] {
  var headers = base_headers(token)
  if let found = payload {
    if content_type != "" { headers = headers.push(Header(name: "Content-Type", value: content_type)) }
    let reply = sync_net.request({method: method, url: url, headers: headers, body: found, timeout: REQUEST_TIMEOUT,
                                  connect_timeout: CONNECT_TIMEOUT, max_body_bytes: BODY_LIMIT, fail_status: false, redirects: 0})?
    return Ok(Reply(status: reply.status, body: reply.body))
  }
  let reply = sync_net.request({method: method, url: url, headers: headers, timeout: REQUEST_TIMEOUT,
                                connect_timeout: CONNECT_TIMEOUT, max_body_bytes: BODY_LIMIT, fail_status: false, redirects: 0})?
  Ok(Reply(status: reply.status, body: reply.body))
}

proc api_request(method: Str, url: Str, token: Str, payload: Bytes?) -> Result[Reply, Error] {
  send(method, url, token, "application/json", payload)
}

proc split_repository(repository: Str) -> Result[RepoRef, Error] {
  let parts = repository.split("/")
  if parts.len() != 2 or parts[0] == "" or parts[1] == "" {
    return Err(failure(f"repository must be OWNER/REPO, got: {repository}"))
  }
  Ok(RepoRef(owner: parts[0], repo: parts[1]))
}

proc release_tag(sha: Str) -> Result[Str, Error] {
  if !regex.compile("^[0-9a-f]{40}$")?.matches(sha) {
    return Err(failure(f"not a full commit sha: {sha}"))
  }
  Ok(f"usr-hook-release-{sha}")
}

proc pnpm_release(api: Str, token: Str) -> Result[Map[Any], Error] {
  let url = f"{api}/repos/pnpm/pnpm/releases/latest"
  let reply = api_request("GET", url, token, null)?
  if reply.status < 200 or reply.status >= 300 {
    return Err(failure(f"get latest pnpm release failed: HTTP {reply.status}: {message_of(reply.body)}"))
  }
  let release = parse_json(reply.body, "latest pnpm release")?.require(Map[Any])?
  let tag_name = release.get("tag_name")?.require(Str)?
  let entries = release.get("assets")?.require(List[Map[Any]])?
  var assets: List[Map[Any]] = []
  for entry in entries {
    let name = entry.get("name")?.require(Str)?
    var asset: Map[Any] = {name: name}
    if "digest" in entry { asset = asset.set("digest", entry.get("digest")?) }
    assets = assets.push(asset)
  }
  Ok({tag_name: tag_name, assets: assets})
}

proc decide(api: Str, token: Str, repository: Str, sha: Str, drifted: Str) -> Result[Decision, Error] {
  let tag = release_tag(sha)?
  if drifted != "true" and drifted != "false" {
    return Err(failure(f"drifted must be true or false, got: {drifted}"))
  }
  if drifted == "false" {
    return Ok(Decision(release: false, info: ["hook sources match the pinned release; nothing to build"]))
  }
  let target = split_repository(repository)?
  let url = f"{api}/repos/{target.owner}/{target.repo}/releases/tags/{tag}"
  let reply = api_request("GET", url, token, null)?
  if reply.status == 404 { return Ok(Decision(release: true, info: [])) }
  if reply.status >= 200 and reply.status < 300 {
    return Ok(Decision(release: false, info: [f"{tag} already exists"]))
  }
  Err(failure(f"lookup {tag} failed: HTTP {reply.status}: {message_of(reply.body)}"))
}

proc upload_asset(base: Str, token: Str, name: Str, file: Path) -> Result[Unit, Error] {
  let data = file.read_bytes()?
  let separator = if "?" in base { "&" } else { "?" }
  let url = base + separator + "name=" + quote(name)
  let reply = send("POST", url, token, "application/octet-stream", data)?
  if reply.status < 200 or reply.status >= 300 {
    return Err(failure(f"upload {name} failed: HTTP {reply.status}: {message_of(reply.body)}"))
  }
  Ok()
}

proc delete_draft(api: Str, token: Str, target: RepoRef, release_id: Int, original: Error) -> Result[Unit, Error] {
  let url = f"{api}/repos/{target.owner}/{target.repo}/releases/{release_id}"
  match api_request("DELETE", url, token, null) {
    Ok(reply) => {
      if reply.status < 200 or reply.status >= 300 {
        return Err(failure(f"delete draft release failed: HTTP {reply.status}: {message_of(reply.body)}"))
      }
      Err(original)
    }
    Err(found) => Err(found)
  }
}

proc publish(api: Str, token: Str, repository: Str, sha: Str, run_id: Str, dir: Path) -> Result[Unit, Error] {
  let tag = release_tag(sha)?
  var names: List[Str] = []
  for entry in fs.children(dir)? { names = names.push(entry.name) }
  let ordered = names |> sort() |> collect()
  let archives = [name for name in ordered if name.ends_with(".tar.xz")]
  if "SHA256SUMS" not in names or archives.is_empty() {
    return Err(failure(f"{dir.display()} needs SHA256SUMS and at least one archive, found: {ordered.join(separator: ", ")}"))
  }
  let target = split_repository(repository)?
  let create_body = json.encode({
    tag_name: tag,
    target_commitish: sha,
    name: tag,
    body: f"Built from {sha} by run {run_id}.",
    prerelease: true,
    draft: true,
  })?
  let create_url = f"{api}/repos/{target.owner}/{target.repo}/releases"
  let created = api_request("POST", create_url, token, bytes.from_text(create_body))?
  if created.status < 200 or created.status >= 300 {
    return Err(failure(f"create release {tag} failed: HTTP {created.status}: {message_of(created.body)}"))
  }
  let release = parse_json(created.body, "create release")?.require(Map[Any])?
  let release_id = release.get("id")?.require(Int)?
  let upload_template = release.get("upload_url")?.require(Str)?
  let template_at = upload_template.find("{")
  let upload_base = if template_at != null { upload_template.byte_slice(0, template_at) } else { upload_template }
  let sequence = archives + ["SHA256SUMS"]
  for name in sequence {
    match upload_asset(upload_base, token, name, dir / name) {
      Ok(_) => print f"uploaded {name}"
      Err(found) => return delete_draft(api, token, target, release_id, found)
    }
  }
  let update_url = f"{api}/repos/{target.owner}/{target.repo}/releases/{release_id}"
  let update_body = json.encode({draft: false})?
  match api_request("PATCH", update_url, token, bytes.from_text(update_body)) {
    Ok(reply) => {
      if reply.status < 200 or reply.status >= 300 {
        let found = failure(f"publish release {tag} failed: HTTP {reply.status}: {message_of(reply.body)}")
        return delete_draft(api, token, target, release_id, found)
      }
      Ok(())
    }
    Err(found) => delete_draft(api, token, target, release_id, found)
  }
}

proc append_output(file: Path, line: Str) -> Result[Unit, Error] {
  let existing = match file.read_text() {
    Ok(text) => text
    Err(_) => ""
  }
  file.write_atomic(existing + line + "\n")
}

proc pnpm_command(api: Str, token: Str, output: Path?) -> Result[Int, Error] {
  let metadata = pnpm_release(api, token)?
  let text = json.encode(metadata)?
  if let file = output {
    append_output(file, f"result={text}")?
  } else {
    print $text
  }
  Ok(0)
}

proc decide_command(api: Str, token: Str, output: Path?) -> Result[Int, Error] {
  let repository = env.get_or("GITHUB_REPOSITORY", "")?
  let sha = env.get_or("SOURCE_SHA", "")?
  let drifted = env.get_or("DRIFTED", "")?
  let decision = decide(api, token, repository, sha, drifted)?
  for line in decision.info { print $line }
  let value = if decision.release { "true" } else { "false" }
  let line = f"release={value}"
  if let file = output {
    append_output(file, line)?
  } else {
    print $line
  }
  Ok(0)
}

proc publish_command(api: Str, token: Str, dir: Path) -> Result[Int, Error] {
  let repository = env.get_or("GITHUB_REPOSITORY", "")?
  let sha = env.get_or("SOURCE_SHA", "")?
  let run_id = env.get_or("GITHUB_RUN_ID", "")?
  publish(api, token, repository, sha, run_id, dir)?
  Ok(0)
}

proc reported(outcome: Result[Int, Error]) -> Result[Int, Error] {
  match outcome {
    Ok(code) => Ok(code)
    Err(found) => {
      eprint f"github-release: {found.message}"
      Ok(1)
    }
  }
}

proc main() -> Result[Int, Error] {
  if args.is_empty() {
    eprint $USAGE
    return Ok(2)
  }
  let command = args[0]
  var output: Path? = null
  var dir: Path? = null
  var index = 1
  while index < args.len() {
    let word = args[index]
    if word == "--github-output" and index + 1 < args.len() {
      output = Path(args[index + 1])
      index += 2
    } else if word == "--dir" and index + 1 < args.len() {
      dir = Path(args[index + 1])
      index += 2
    } else {
      eprint f"unknown argument: {word}"
      eprint $USAGE
      return Ok(2)
    }
  }
  let api = api_base()?
  let token = env.get_or("GITHUB_TOKEN", "")?
  if command == "pnpm" { return reported(pnpm_command(api, token, output)) }
  if command == "decide" { return reported(decide_command(api, token, output)) }
  if command == "publish" {
    guard let target = dir else {
      eprint "publish needs --dir DIR"
      return Ok(2)
    }
    return reported(publish_command(api, token, target))
  }
  eprint f"unknown command: {command}"
  eprint $USAGE
  Ok(2)
}

let code = match main() {
  Ok(value) => value
  Err(found) => {
    eprint f"github-release: {found.message}"
    1
  }
}
exit code
