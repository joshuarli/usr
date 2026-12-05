##! HTTP GET for sync's XSH installers; `SYNC_XSH_OFFLINE_URLS` serves a fixture map instead of the network and refuses any other URL.

## One fetched response after redirects.
export type Response = {status: Int, body: Bytes, url: Str}

## A fetch that did not produce a usable response.
export error FetchError = Status | Offline

proc offline(url: Str, fixture_map: Path, max_body_bytes: Int) -> Result[Response, Error] {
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
    let status = if "status" in entry { entry.get("status")?.require(Int)? } else { 200 }
    let body = if "path" in entry { Path(entry.get("path")?.require(Str)?).read_bytes()? } else { bytes.from_text("") }
    return Err(FetchError.Status(f"HTTP status {status}")) when status < 200 or status >= 300
    return Err(FetchError.Status(f"response body exceeds {max_body_bytes} bytes")) when body.len() > max_body_bytes
    return Ok(Response(status: status, body: body, url: target))
  }
  Err(FetchError.Offline(f"too many redirects from {url}"))
}

## GET a URL, following redirects, and fail on a non-2xx status or a body over the limit.
export proc get(url: Str, max_body_bytes: Int) -> Result[Response, Error] {
  let fixture_map = env.get_or("SYNC_XSH_OFFLINE_URLS", "")?
  return offline(url, Path(fixture_map), max_body_bytes) when fixture_map != ""
  let response: NetResponse = net.request({url: url, method: "GET", max_body_bytes: max_body_bytes, fail_status: true,
                                          headers: [{name: "User-Agent", value: "usr-sync"}]})?
  Ok(Response(status: response.status, body: response.body, url: response.effective_url))
}
