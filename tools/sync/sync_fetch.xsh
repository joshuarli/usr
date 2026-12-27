##! HTTP GET for sync's XSH installers; `SYNC_XSH_OFFLINE_URLS` serves a fixture map instead of the network and refuses any other URL.
##! `SYNC_XSH_RECORD_URLS` names a directory that keeps what each live request answered, so a later run can replay it offline: every body below `blobs/` by its SHA-256 and one `Recorded` per URL below `urls/`.
##! An entry whose body is larger than a request's `max_body_bytes` fails that request; a HEAD request returns the headers with no body.
##! A fixture entry may add `etag` for the ETag header, `status_unranged` for the status of a request that sends no Range header, and `authorization` for the exact Authorization header value (empty for none) the request must send or the entry answers status 401. A fixture redirect to another origin drops the Authorization header, as the runtime's `net` does.
##!
##! Owned repositories (owners `joshuarli` and `laputa-systems`) can be served by a private forge instead of GitHub: when `GH_HOST` names a host other than github.com, every `https://github.com/OWNER/...` and `https://api.github.com/repos/OWNER/...` URL of an owned repository is fetched from `https://HOST/OWNER/...` and `https://HOST/api/v3/repos/OWNER/...` instead, with the forge's token (`GH_ENTERPRISE_TOKEN`, else `GITHUB_ENTERPRISE_TOKEN`) sent to that origin only. Other repositories stay on GitHub, and with `GH_HOST` unset nothing changes.

use sync_net

## One fetched response after redirects; `etag` is the response's stripped ETag header, or empty.
export type Response = {status: Int, body: Bytes, url: Str, etag: Str, headers: List[sync_net.Header]}

## A fetch that did not produce a usable response.
export error FetchError = Status | Offline | Forge | Full

## What a live request answered, as `SYNC_XSH_RECORD_URLS` keeps it. SHA256 and SIZE name the whole body below `blobs/`, or are empty and 0 for a probe that read only the headers. ETAG is the ETag header or empty; STATUS is the non-2xx status the origin answered, or 0.
export type Recorded = {url: Str, sha256: Str, size: Int, etag: Str, status: Int}

const PROBE_BODY_BYTES = 65536
const HTTPS_REDIRECTS = 3
const DOWNLOAD_ATTEMPTS = 3
const CONNECT_TIMEOUT = 10s
const REQUEST_TIMEOUT = 20s
const DOWNLOAD_IDLE = 30s
const OWNED_OWNERS = ["joshuarli", "laputa-systems"]
const FORGE_TOKENS = ["GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN"]

## Whether a failure is the forge configuration or credential refusing the request, which no retry or fallback to GitHub can change.
export pure forge_refusal(failure: Error) -> Bool {
  failure is FetchError.Forge
}

## Whether a fetch failure happened before any response bytes, so trying again cannot repeat a partial transfer: name resolution, a refused connection or a connect timeout.
export pure retryable(failure: Error) -> Bool {
  failure is NetError.Dns or failure is NetError.Connect or failure is NetError.ConnectTimeout
}

# Whether the origin or a proxy in front of it answered that it could not serve the request right now.
pure unavailable(failure: Error) -> Bool {
  match failure {
    NetError.Status {status} => (status ?? 0) in [500, 502, 503, 504]
    else => false
  }
}

# A request or download with no overall result yet can also start again after a stall or a server failure: the body is discarded first.
pure restartable(failure: Error) -> Bool {
  retryable(failure) or failure is NetError.Timeout or unavailable(failure)
}

## Name a full disk as the cause when it is why `dest` could not be written, so that no archive or server is blamed for it; any other failure passes.
export pure room(failure: Error, dest: Path) -> Result[Unit, Error] {
  let full = failure.errno == 28 or "(os error 28)" in failure.message or "Disk quota exceeded" in failure.message
  if full { Err(FetchError.Full(f"no space left on the disk that holds {dest}")) } else { Ok() }
}

## Whether a fetch failed because the origin has no such file, rather than because the request did not get through.
export pure absent(failure: Error) -> Bool {
  match failure {
    NetError.Status {status} => (status ?? 0) in [404, 410]
    else => failure is FetchError.Offline or failure.message in ["HTTP status 404", "HTTP status 410"]
  }
}

# The entry a recorded URL is kept in, or null when nothing is recorded.
proc record_entry(url: Str) -> Result[Path?, Error] {
  let dir = env.get_or("SYNC_XSH_RECORD_URLS", "")?
  return Ok(null) when dir == ""
  let urls = fp"{dir}/urls"
  urls.mkdir(parents: true)?
  Ok(fp"{urls}/{bytes.from_text(url).sha256().hex()}.json")
}

# A record never loses what an earlier answer for the URL kept: a probe adds its ETag to a kept body, and a body keeps the
# ETag a probe saw, which a download does not report.
proc keep(url: Str, sha256: Str, size: Int, etag: Str, status: Int) -> Result[Unit, Error] {
  let entry = if let found = record_entry(url)? { found } else { return Ok() }
  var kept = Recorded(url:, sha256:, size:, etag:, status:)
  if fs.stat(entry, follow_symlinks: false) is Ok(_) {
    let earlier = json.read(entry)?.require(Recorded)?
    let seen = if etag != "" { etag } else { earlier.etag }
    kept = if sha256 == "" and earlier.sha256 != "" {
      Recorded(url:, sha256: earlier.sha256, size: earlier.size, etag: seen, status: 0)
    } else {
      Recorded(url:, sha256:, size:, etag: seen, status:)
    }
  }
  entry.write_atomic(json.encode(kept)?)
}

# Where a recorded body with this digest is written first, or null when it is already kept.
proc blob_part(sha256: Str) -> Result[Path?, Error] {
  let blobs = fp"{env.get_or("SYNC_XSH_RECORD_URLS", "")?}/blobs"
  blobs.mkdir(parents: true)?
  return Ok(null) when fs.stat(fp"{blobs}/{sha256}", follow_symlinks: false) is Ok(_)
  Ok(fp"{blobs}/.{sha256}.{process.current_pid()?}")
}

proc publish_blob(part: Path, sha256: Str) -> Result[Unit, Error] {
  part.rename(to: fp"{part.parent()}/{sha256}", overwrite: true)
}

# Keep the body in FILE under its digest, unless a copy is already kept.
proc keep_file(url: Str, file: Path, etag: Str) -> Result[Unit, Error] {
  return Ok() when env.get_or("SYNC_XSH_RECORD_URLS", "")? == ""
  let sha256 = hash.digest_file(file, "sha256")?.hex()
  if let part = blob_part(sha256)? {
    let _ = fs.copy_file(file, part, reflink: "auto")?
    publish_blob(part, sha256)?
  }
  keep(url, sha256, fs.stat(file, follow_symlinks: true)?.size, etag, 0)
}

proc keep_body(url: Str, body: Bytes, etag: Str) -> Result[Unit, Error] {
  return Ok() when env.get_or("SYNC_XSH_RECORD_URLS", "")? == ""
  let sha256 = body.sha256().hex()
  if let part = blob_part(sha256)? {
    part.write(body)?
    publish_blob(part, sha256)?
  }
  keep(url, sha256, body.len(), etag, 0)
}

# Keep the status of a request the origin refused, so an offline replay refuses it the same way.
proc keep_refusal(url: Str, failure: Error) -> Result[Unit, Error] {
  match failure {
    NetError.Status {status} => { if (status ?? 0) != 0 { return keep(url, "", 0, "", status ?? 0) } }
    else => {}
  }
  Ok()
}

proc retry_pause(tries: Int) -> Result[Unit, Error] {
  if tries == 1 { return time.sleep(1s) }
  time.sleep(2s)
}

type Served = {target: Str, entry: Map[Any], status: Int}

proc serve(url: Str, fixture_map: Path, ranged: Bool, authorization: Str) -> Result[Served, Error] {
  let fixtures = json.read(fixture_map)?.require(Map[Map[Any]])?
  var target = url
  var carried = authorization
  var hops = 0
  while hops < 10 {
    hops += 1
    let entry = match fixtures.get(target) {
      Ok(found) => found
      Err(_) => { return Err(FetchError.Offline(f"offline fixture has no {target}")) }
    }
    if "location" in entry {
      let next = entry.get("location")?.require(Str)?
      if origin_of(next)? != origin_of(target)? { carried = "" }
      target = next
      continue
    }
    if "authorization" in entry and entry.get("authorization")?.require(Str)? != carried {
      return Err(status_failure(target, 401)?)
    }
    let unranged = if !ranged and "status_unranged" in entry { entry.get("status_unranged")?.require(Int)? } else { 0 }
    let status = if unranged != 0 { unranged } else if "status" in entry { entry.get("status")?.require(Int)? } else { 200 }
    return Err(status_failure(target, status)?) when status < 200 or status >= 300
    return Ok(Served(target: target, entry: entry, status: status))
  }
  Err(FetchError.Offline(f"too many redirects from {url}"))
}

proc offline(url: Str, fixture_map: Path, max_body_bytes: Int, ranged: Bool, authorization: Str, method: Str) -> Result[Response, Error] {
  let served = serve(url, fixture_map, ranged, authorization)?
  let entry = served.entry
  let source = if "path" in entry { Path(entry.get("path")?.require(Str)?) } else { null }
  let size = if source != null and method == "GET" { fs.stat(source ?? Path(""), follow_symlinks: true)?.size } else { 0 }
  return Err(FetchError.Status(f"response body exceeds {max_body_bytes} bytes")) when size > max_body_bytes
  let body = if source != null and method == "GET" { (source ?? Path("")).read_bytes()? } else { bytes.from_text("") }
  let etag = if "etag" in entry { entry.get("etag")?.require(Str)?.trim() } else { "" }
  var headers: List[sync_net.Header] = []
  if "headers" in entry {
    for pair in entry.get("headers")?.require(Map[Str])? {
      headers = headers.push(sync_net.Header(name: pair.key, value: pair.value))
    }
  }
  Ok(Response(status: served.status, body: body, url: served.target, etag: etag, headers: headers))
}

proc offline_download(url: Str, fixture_map: Path, max_body_bytes: Int, dest: Path, authorization: Str) -> Result[Unit, Error] {
  let served = serve(url, fixture_map, false, authorization)?
  if !("path" in served.entry) {
    dest.write("")?
    return Ok()
  }
  let source = Path(served.entry.get("path")?.require(Str)?)
  return Err(FetchError.Status(f"response body exceeds {max_body_bytes} bytes")) when fs.stat(source, follow_symlinks: true)?.size > max_body_bytes
  let _ = fs.copy_file(source, dest, reflink: "never")?
  Ok()
}

# The scheme of a URL and the host and port its authority names after any user information, or empty for text that is not a URL.
proc scheme_and_hostport(url: Str) -> Result[List[Str], Error] {
  let pieces = url.split("://", maxsplit: 1)
  return Ok([]) when pieces.len() < 2
  return Ok([]) when !regex.compile("^[A-Za-z][A-Za-z0-9+.-]*$")?.matches(pieces[0])
  let netloc = pieces[1].split("/", maxsplit: 1)[0].split("?", maxsplit: 1)[0].split("#", maxsplit: 1)[0]
  let authority = netloc.split("@")
  Ok([pieces[0].lower(), authority[authority.len() - 1].lower()])
}

proc host_of(url: Str) -> Result[Str, Error] {
  let parts = scheme_and_hostport(url)?
  return Ok("") when parts.len() < 2
  return Ok(parts[1]) when parts[1].starts_with("[")
  Ok(parts[1].split(":", maxsplit: 1)[0])
}

# `scheme://host:port` of a URL, or empty for text that is not a URL.
proc origin_of(url: Str) -> Result[Str, Error] {
  let parts = scheme_and_hostport(url)?
  return Ok("") when parts.len() < 2
  Ok(parts[0] + "://" + parts[1])
}

## The configured forge host (host or host:port) GH_HOST names, or empty for GitHub.
export proc forge_host() -> Result[Str, Error] {
  let host = env.get_or("GH_HOST", "")?.trim().lower()
  return Ok("") when host == "" or host == "github.com"
  if !regex.compile("^[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]{1,5})?$")?.matches(host) {
    return Err(FetchError.Forge(f"GH_HOST {host} is not a host name or host:port"))
  }
  Ok(host)
}

## The origin of the forge GH_HOST names, or empty for GitHub.
export proc forge_origin() -> Result[Str, Error] {
  let host = forge_host()?
  Ok(if host == "" { "" } else { f"https://{host}" })
}

## The URL a request goes to: a GitHub URL of an owned repository moves to the configured forge, any other URL stays.
export proc routed(url: Str) -> Result[Str, Error] {
  let web = "https://github.com/"
  let api = "https://api.github.com/repos/"
  for owner in OWNED_OWNERS {
    if url.starts_with(f"{web}{owner}/") {
      let forge = forge_origin()?
      return Ok(if forge == "" { url } else { forge + "/" + url.byte_slice(web.byte_len(), url.byte_len() - web.byte_len()) })
    }
    if url.starts_with(f"{api}{owner}/") {
      let forge = forge_origin()?
      return Ok(if forge == "" { url } else { forge + "/api/v3/repos/" + url.byte_slice(api.byte_len(), url.byte_len() - api.byte_len()) })
    }
  }
  Ok(url)
}

# Whether a URL is served by the configured forge; a GH_HOST that names no host selects none, and only a request for an owned repository reports it.
proc on_forge(url: Str) -> Result[Bool, Error] {
  match forge_origin() {
    Ok(forge) => Ok(forge != "" and origin_of(url)? == forge)
    Err(_) => Ok(false)
  }
}

proc forge_token() -> Result[Str, Error] {
  for name in FORGE_TOKENS {
    let token = env.get_or(name, "")?
    if token != "" { return Ok(token) }
  }
  Ok("")
}

# Why a forge answered HTTP status 401: its credential is missing or refused, which a bare status does not say.
proc unauthorized(url: Str) -> Result[Error, Error] {
  let origin = origin_of(url)?
  if forge_token()? == "" {
    return Ok(FetchError.Forge(f"{origin} answered HTTP status 401 and no forge credential is set; set GH_ENTERPRISE_TOKEN"))
  }
  Ok(FetchError.Forge(f"{origin} answered HTTP status 401: it refused the credential in GH_ENTERPRISE_TOKEN or GITHUB_ENTERPRISE_TOKEN"))
}

## Whether HTTP status is a forge 401 credential refusal, or the plain GitHub status failure.
export proc status_failure(url: Str, status: Int) -> Result[Error, Error] {
  return unauthorized(url) when status == 401 and on_forge(url)?
  Ok(FetchError.Status(f"HTTP status {status}"))
}

## A failed request to the forge reports a 401 through `unauthorized`; any other failure passes.
export proc forge_failure(failure: Error, url: Str) -> Result[Error, Error] {
  match failure {
    NetError.Status {status} => { if (status ?? 0) == 401 and on_forge(url)? { return unauthorized(url) } }
    else => {}
  }
  Ok(failure)
}

proc authorization_for(url: Str, token: Str) -> Result[Str, Error] {
  return Ok("") when token == "" or host_of(url)? != "api.github.com"
  Ok(f"Bearer {token}")
}

## The Authorization header for the configured forge's origin alone; empty for GitHub or any other origin.
export proc forge_authorization(url: Str) -> Result[Str, Error] {
  if !on_forge(url)? { return Ok("") }
  let token = forge_token()?
  Ok(if token == "" { "" } else { f"Bearer {token}" })
}

# The Authorization header a URL takes: the forge's token for the forge's origin alone, else the GitHub token for api.github.com alone.
proc credential(url: Str, github_token: Bool = true) -> Result[Str, Error] {
  if on_forge(url)? { return forge_authorization(url) }
  return Ok("") when !github_token
  let github = env.get_or("GITHUB_TOKEN", "")?
  let token = if github != "" { github } else { env.get_or("GH_TOKEN", "")? }
  authorization_for(url, token)
}

proc request(url: Str, max_body_bytes: Int, ranged: Bool, method: Str, timeout: Duration = REQUEST_TIMEOUT, github_token: Bool = true) -> Result[Response, Error] {
  let target = routed(url)?
  match send(target, max_body_bytes, ranged, method, timeout, github_token: github_token) {
    Ok(response) => Ok(response)
    Err(failure) => Err(forge_failure(failure, target)?)
  }
}

proc send(url: Str, max_body_bytes: Int, ranged: Bool, method: Str, timeout: Duration, github_token: Bool = true) -> Result[Response, Error] {
  let authorization = credential(url, github_token: github_token)?
  let fixture_map = env.get_or("SYNC_XSH_OFFLINE_URLS", "")?
  return offline(url, Path(fixture_map), max_body_bytes, ranged, authorization, method) when fixture_map != ""
  let agent = {name: "User-Agent", value: "usr-sync"}
  let range = {name: "Range", value: "bytes=0-0"}
  var sent = [agent]
  if authorization != "" { sent = sent.push({name: "Authorization", value: authorization}) }
  if ranged { sent = sent.push(range) }
  var tries = 0
  var response: sync_net.Answer? = null
  while response == null {
    tries += 1
    match sync_net.request({url: url, method: method, max_body_bytes: max_body_bytes, fail_status: true, connect_timeout: CONNECT_TIMEOUT, timeout: timeout, headers: sent}) {
      Ok(found) => { response = found }
      Err(failure) => {
        if tries >= DOWNLOAD_ATTEMPTS or !restartable(failure) {
          keep_refusal(url, failure)?
          return Err(failure)
        }
        retry_pause(tries)?
      }
    }
  }
  let final_response = if let found = response { found } else { return Err(FetchError.Offline("retry produced no response")) }
  var headers: List[sync_net.Header] = []
  var etag = ""
  for header in final_response.headers {
    headers = headers.push(sync_net.Header(name: header.name, value: header.value))
    if etag == "" and header.name.lower() == "etag" { etag = header.value.trim() }
  }
  if ranged or method == "HEAD" { keep(url, "", 0, etag, 0)? } else { keep_body(url, final_response.body, etag)? }
  Ok(Response(status: final_response.status, body: final_response.body, url: final_response.effective_url, etag: etag, headers: headers))
}

## GET a URL, following redirects, and fail on a non-2xx status, a body over the limit or an attempt that runs longer than `timeout`.
## `github_token` false keeps the unauthenticated GitHub behavior for callers that never sent the GitHub token themselves; the configured forge still receives its own token.
export proc get(url: Str, max_body_bytes: Int, timeout: Duration = REQUEST_TIMEOUT, github_token: Bool = true) -> Result[Response, Error] {
  request(url, max_body_bytes, false, "GET", timeout: timeout, github_token: github_token)
}

proc body_limit(failure: Error) -> Bool {
  if failure is NetError.Other { return true }
  failure is FetchError.Status and failure.message.starts_with("response body exceeds")
}

## GET the first byte of a URL, as Python sync's `asset_id` does, to read its response headers; read at most 64 KiB of body.
## A server that ignores `Range` and answers with a longer body is asked again with HEAD, which carries the same headers and no body; if HEAD fails too, the GET's failure is reported.
export proc probe(url: Str) -> Result[Response, Error] {
  match request(url, PROBE_BODY_BYTES, true, "GET") {
    Ok(response) => Ok(response)
    Err(failure) => {
      return Err(failure) when !body_limit(failure)
      match request(url, 0, true, "HEAD") {
        Ok(response) => Ok(response)
        Err(_) => Err(failure)
      }
    }
  }
}

## The ETag a ranged probe of a URL answers with, or empty when the request fails or sends none, as Python's `asset_id` does.
export proc asset_id(url: Str) -> Str {
  match probe(url) {
    Ok(response) => response.etag
    Err(_) => ""
  }
}

## Stream a URL's body into `dest`, a new file, following redirects; fail on a non-2xx status, a body over the limit or a server that sends nothing for `idle`.
export proc download(url: Str, max_body_bytes: Int, dest: Path, idle: Duration = DOWNLOAD_IDLE) -> Result[Unit, Error] {
  let target = routed(url)?
  match fetch_to(target, max_body_bytes, dest, idle) {
    Ok(_) => Ok()
    Err(failure) => Err(forge_failure(failure, target)?)
  }
}

proc fetch_to(url: Str, max_body_bytes: Int, dest: Path, idle: Duration) -> Result[Unit, Error] {
  let authorization = credential(url)?
  let fixture_map = env.get_or("SYNC_XSH_OFFLINE_URLS", "")?
  return offline_download(url, Path(fixture_map), max_body_bytes, dest, authorization) when fixture_map != ""
  var sent = [{name: "User-Agent", value: "usr-sync"}]
  if authorization != "" { sent = sent.push({name: "Authorization", value: authorization}) }
  var tries = 0
  while true {
    tries += 1
    match sync_net.download({url: url, dest: dest, max_body_bytes: max_body_bytes, fail_status: true, connect_timeout: CONNECT_TIMEOUT,
                             tls_timeout: idle, headers_timeout: idle, body_idle_timeout: idle, headers: sent}) {
      Ok(_) => return keep_file(url, dest, "")
      Err(failure) => {
        if tries >= DOWNLOAD_ATTEMPTS or !restartable(failure) {
          keep_refusal(url, failure)?
          return Err(failure)
        }
        match dest.remove() {
          Ok(_) => {}
          Err(_) => {}
        }
        retry_pause(tries)?
      }
    }
  }
}

proc https_location(from: Str, location: Str) -> Result[Str, Error] {
  return Ok(location) when location.starts_with("https://")
  if location.starts_with("/") and !location.starts_with("//") {
    let authority = from.split("/", maxsplit: 3)[2]
    return Ok(f"https://{authority}{location}")
  }
  Err(FetchError.Status(f"refusing a redirect from {from} to a non-HTTPS location: {location}"))
}

## Stream an HTTPS URL's body into `dest`, a new file, and fail on a non-2xx status or a body over the limit.
## It follows at most three redirects and only to HTTPS locations, fails a request that takes longer than `connect` to connect, runs longer than `timeout` or stalls in its body for `idle`.
## An owned repository's URL follows the configured forge like `request`, and the forge token goes only to the forge origin, never after a cross-origin redirect; with no forge configured no credentials are sent.
export proc download_https(url: Str, max_body_bytes: Int, dest: Path, timeout: Duration, idle: Duration, connect: Duration = CONNECT_TIMEOUT) -> Result[Unit, Error] {
  return Err(FetchError.Status(f"refusing a non-HTTPS URL: {url}")) when !url.starts_with("https://")
  let initial = routed(url)?
  let fixture_map = env.get_or("SYNC_XSH_OFFLINE_URLS", "")?
  return offline_download(initial, Path(fixture_map), max_body_bytes, dest, forge_authorization(initial)?) when fixture_map != ""
  var target = initial
  var hops = 0
  while true {
    var tries = 0
    var status = -1
    var locations: List[Str] = []
    let authorization = forge_authorization(target)?
    var headers = [{name: "User-Agent", value: "usr-sync"}]
    if authorization != "" { headers = headers.push({name: "Authorization", value: authorization}) }
    while status < 0 {
      tries += 1
      match sync_net.download({url: target, dest: dest, overwrite: true, max_body_bytes: max_body_bytes, fail_status: true,
                               redirects: 0, redirect_limit: "return", timeout: timeout, connect_timeout: connect, body_idle_timeout: idle,
                               headers: headers}) {
        Ok(found) => {
          status = found.status
          locations = [header.value for header in found.headers if header.name.lower() == "location"]
        }
        Err(failure) => {
          if tries >= DOWNLOAD_ATTEMPTS or !retryable(failure) {
            keep_refusal(url, failure)?
            return Err(forge_failure(failure, target)?)
          }
          retry_pause(tries)?
        }
      }
    }
    return keep_file(url, dest, "") when status < 300 or status >= 400
    return Err(FetchError.Status(f"more than {HTTPS_REDIRECTS} redirects from {url}")) when hops == HTTPS_REDIRECTS
    return Err(FetchError.Status(f"redirect from {target} names no location")) when locations.len() != 1
    target = https_location(target, locations[0])?
    hops += 1
  }
}
