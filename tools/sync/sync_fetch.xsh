##! HTTP GET for sync's XSH installers; `SYNC_XSH_OFFLINE_URLS` serves a fixture map instead of the network and refuses any other URL.
##! A fixture entry may add `etag` for the ETag header, `status_unranged` for the status of a request that sends no Range header, and `authorization` for the exact Authorization header value (empty for none) the request must send or the entry answers status 401.

## One response header.
export type Header = {name: Str, value: Str}

## One fetched response after redirects; `etag` is the response's stripped ETag header, or empty.
export type Response = {status: Int, body: Bytes, url: Str, etag: Str, headers: List[Header]}

## A fetch that did not produce a usable response.
export error FetchError = Status | Offline

proc offline(url: Str, fixture_map: Path, max_body_bytes: Int, ranged: Bool, authorization: Str) -> Result[Response, Error] {
  let fixtures = json.read(fixture_map)?.require(Map[Map[Any]])?
  var target = url
  var hops = 0
  while hops < 10 {
    hops += 1
    let entry = match fixtures.get(target) {
      Ok(found) => found
      Err(_) => { return Err(FetchError.Offline(f"offline fixture has no {target}")) }
    }
    if "location" in entry {
      target = entry.get("location")?.require(Str)?
      continue
    }
    if "authorization" in entry and entry.get("authorization")?.require(Str)? != authorization {
      return Err(FetchError.Status("HTTP status 401"))
    }
    let unranged = if !ranged and "status_unranged" in entry { entry.get("status_unranged")?.require(Int)? } else { 0 }
    let status = if unranged != 0 { unranged } else if "status" in entry { entry.get("status")?.require(Int)? } else { 200 }
    let body = if "path" in entry { Path(entry.get("path")?.require(Str)?).read_bytes()? } else { bytes.from_text("") }
    return Err(FetchError.Status(f"HTTP status {status}")) when status < 200 or status >= 300
    return Err(FetchError.Status(f"response body exceeds {max_body_bytes} bytes")) when body.len() > max_body_bytes
    let etag = if "etag" in entry { entry.get("etag")?.require(Str)?.trim() } else { "" }
    var headers: List[Header] = []
    if "headers" in entry {
      for pair in entry.get("headers")?.require(Map[Str])? {
        headers = headers.push(Header(name: pair.key, value: pair.value))
      }
    }
    return Ok(Response(status: status, body: body, url: target, etag: etag, headers: headers))
  }
  Err(FetchError.Offline(f"too many redirects from {url}"))
}

proc host_of(url: Str) -> Result[Str, Error] {
  let pieces = url.split("://", maxsplit: 1)
  return Ok("") when pieces.len() < 2
  return Ok("") when !regex.compile("^[A-Za-z][A-Za-z0-9+.-]*$")?.matches(pieces[0])
  let netloc = pieces[1].split("/", maxsplit: 1)[0].split("?", maxsplit: 1)[0].split("#", maxsplit: 1)[0]
  let authority = netloc.split("@")
  let hostport = authority[authority.len() - 1]
  return Ok(hostport.lower()) when hostport.starts_with("[")
  Ok(hostport.split(":", maxsplit: 1)[0].lower())
}

proc authorization_for(url: Str, token: Str) -> Result[Str, Error] {
  return Ok("") when token == "" or host_of(url)? != "api.github.com"
  Ok(f"Bearer {token}")
}

proc request(url: Str, max_body_bytes: Int, ranged: Bool) -> Result[Response, Error] {
  let github = env.get_or("GITHUB_TOKEN", "")?
  let token = if github != "" { github } else { env.get_or("GH_TOKEN", "")? }
  let authorization = authorization_for(url, token)?
  let fixture_map = env.get_or("SYNC_XSH_OFFLINE_URLS", "")?
  return offline(url, Path(fixture_map), max_body_bytes, ranged, authorization) when fixture_map != ""
  let agent = {name: "User-Agent", value: "usr-sync"}
  let range = {name: "Range", value: "bytes=0-0"}
  var sent = [agent]
  if authorization != "" { sent = sent.push({name: "Authorization", value: authorization}) }
  if ranged { sent = sent.push(range) }
  let response: NetResponse = net.request({url: url, method: "GET", max_body_bytes: max_body_bytes, fail_status: true, headers: sent})?
  var headers: List[Header] = []
  var etag = ""
  for header in response.headers {
    headers = headers.push(Header(name: header.name, value: header.value))
    if etag == "" and header.name.lower() == "etag" { etag = header.value.trim() }
  }
  Ok(Response(status: response.status, body: response.body, url: response.effective_url, etag: etag, headers: headers))
}

## GET a URL, following redirects, and fail on a non-2xx status or a body over the limit.
export proc get(url: Str, max_body_bytes: Int) -> Result[Response, Error] {
  request(url, max_body_bytes, false)
}

## GET the first byte of a URL, as Python sync's `asset_id` does, to read its response headers.
export proc get_ranged(url: Str, max_body_bytes: Int) -> Result[Response, Error] {
  request(url, max_body_bytes, true)
}

## The ETag a ranged GET of a URL answers with, or empty when the request fails or sends none, as Python's `asset_id` does.
export proc asset_id(url: Str) -> Str {
  match request(url, 4294967296, true) {
    Ok(response) => response.etag
    Err(_) => ""
  }
}
