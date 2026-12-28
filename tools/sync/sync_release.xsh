##! Release discovery and pinned downloads shared by sync's XSH installers, matching Python sync's installer helpers.

use sync_fetch
use sync_locked

const MAX_TEXT_BYTES = 16777216

## A release's one matching asset, its version, its digest and the SHA256SUMS text it came from.
export type Listing = {asset: Str, version: Str, sha256: Str, sums: Str}

## A request that did not get through, so it says nothing about what is published: no choice may rest on it.
export error LookupError = Unreached

proc unreached(url: Str, failure: Error) -> Error {
  return failure when sync_fetch.forge_refusal(failure)
  LookupError.Unreached(f"cannot read {url}: {failure.message}")
}

## Fetch a text document that may not exist: empty when the origin has none, an error when the request did not get through.
export proc read_text(url: Str) -> Result[Str, Error] {
  match sync_fetch.get(url, MAX_TEXT_BYTES) {
    Ok(response) => Ok(response.body.utf8() ?? "")
    Err(failure) => if sync_fetch.absent(failure) { Ok("") } else { Err(unreached(url, failure)) }
  }
}

## The ETag of a published asset: empty when the origin has no such file, an error when the request did not get through.
export proc asset_record(url: Str) -> Result[Str, Error] {
  match sync_fetch.probe(url) {
    Ok(response) => {
      for header in response.headers {
        if header.name.lower() == "etag" { return Ok(header.value.trim()) }
      }
      Ok(response.etag)
    }
    Err(failure) => if sync_fetch.absent(failure) { Ok("") } else { Err(unreached(url, failure)) }
  }
}

## Fetch a text document, or empty when it cannot be fetched, as Python's `fetch_text` does.
export proc fetch_text(url: Str) -> Str {
  match sync_fetch.get(url, MAX_TEXT_BYTES) {
    Ok(response) => response.body.utf8() ?? ""
    Err(_) => ""
  }
}

## The digest SHA256SUMS lists for an asset, or empty.
export pure sums_for(sums: Str, asset: Str) -> Str {
  for line in sums.lines() {
    let fields = line.words()
    if fields.len() == 2 and fields[1] == asset { return fields[0] }
  }
  ""
}

pure escape(text: Str) -> Str {
  var escaped = ""
  for part in text.split("") {
    escaped += if part in ["\\", ".", "+", "*", "?", "(", ")", "[", "]", "{", "}", "^", "$", "|"] { "\\" + part } else { part }
  }
  escaped
}

## The release's single `PRODUCT-VERSION-TRIPLE.tar.xz|zip` asset in its SHA256SUMS, or null unless exactly one matches.
export proc release_listing(base: Str, product: Str, triple: Str, version: Str) -> Result[Listing?, Error] {
  let version_pattern = if version == "" { "[0-9][^\\s/]*" } else { escape(version) }
  let pattern = regex.compile(f"^{escape(product)}-({version_pattern})-{escape(triple)}\\.(?:tar\\.xz|zip)$")?
  let sums = read_text(f"{base}/SHA256SUMS")?
  var matched: List[Listing] = []
  for line in sums.lines() {
    let fields = line.words()
    if fields.len() != 2 { continue }
    let found = pattern.captures(fields[1])
    if found.len() > 1 {
      matched = matched.push(Listing(asset: fields[1], version: found[1], sha256: "", sums: sums))
    }
  }
  return Ok(null) when matched.len() != 1
  let listing = matched[0]
  Ok(Listing(asset: listing.asset, version: listing.version, sha256: sums_for(sums, listing.asset), sums: sums))
}

proc field(manifest: Map[Any], name: Str) -> Str {
  match manifest.get(name) {
    Ok(value) => json.encode(value) ?? ""
    Err(_) => ""
  }
}

## Refuse a release whose signed-by-SHA256SUMS manifest does not describe the asset.
export proc check_release_manifest(site: sync_locked.Site, tool: Str, base: Str, tag: Str, product: Str, triple: Str,
                                   version: Str, asset: Str, sums: Str) -> Result[Unit, Error] {
  let manifest_name = f"{product}-{version}-{triple}.manifest.json"
  let expected = sums_for(sums, manifest_name)
  let body = match sync_fetch.get(f"{base}/{manifest_name}", MAX_TEXT_BYTES) {
    Ok(response) => response.body
    Err(failure) => {
      if !sync_fetch.absent(failure) {
        return Err(sync_locked.skip(site, tool, f"{tag} {manifest_name} download failed: {failure.message}"))
      }
      bytes.from_text("")
    }
  }
  let missing = f"{tag} {manifest_name} is missing or does not match SHA256SUMS"
  let decoded = match json.decode(body.utf8() ?? "") {
    Ok(value) => value
    Err(_) => { return Err(sync_locked.skip(site, tool, missing)) }
  }
  let manifest = match decoded.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Err(sync_locked.skip(site, tool, missing)) }
  }
  if expected.count_chars() != 64 or body.sha256().hex() != expected {
    return Err(sync_locked.skip(site, tool, missing))
  }
  if field(manifest, "schema_version") != "1" or field(manifest, "product") != f"\"{product}\""
     or field(manifest, "version") != f"\"{version}\"" or field(manifest, "target") != f"\"{triple}\""
     or field(manifest, "source_revision") != f"\"{tag[8..]}\"" {
    return Err(sync_locked.skip(site, tool, f"{tag} {manifest_name} does not describe {asset}"))
  }
  Ok()
}

## How many of the newest releases an automatic choice examines.
export const RELEASE_CANDIDATES = 10

## An automatic release choice: the newest examined release that publishes the asset ("" when none does), and every tag examined, newest first.
export type Choice = {tag: Str, examined: List[Str]}

## Report on one line that the newest release lacks this host's asset and `tag` is used instead.
export proc report_fallback(site: sync_locked.Site, tool: Str, asset: Str, newest: Str, tag: Str, how: Str) {
  sync_locked.warn(site, f"{tool}: newest release {newest} has no {asset} for {site.platform}/{site.triple.split("-")[0]} ({how}); using {tag}")
}

# The asset names a SHA256SUMS text lists.
pure listed_names(sums: Str) -> List[Str] {
  var listed: List[Str] = []
  for line in sums.lines() {
    let fields = line.words()
    if fields.len() == 2 { listed = listed.push(fields[1]) }
  }
  listed
}

# Whether a release publishes one of `names`: its SHA256SUMS decides when it lists any asset, otherwise each name is probed.
proc publishes(base: Str, listed: List[Str], names: List[Str]) -> Result[Bool, Error] {
  if listed.len() > 0 { return Ok([name for name in names if name in listed].len() > 0) }
  for name in names {
    if asset_record(f"{base}/{name}")? != "" { return Ok(true) }
  }
  Ok(false)
}

## Choose the newest of the latest ten `prefix` releases of `repository` that publishes this host's archive, one of `names`. A producer may publish Linux first and add macOS in a later job that never finishes, so the newest tag is not always complete; skipping it is reported on one line. `tag` is empty when none qualifies and `examined` is empty when the feed lists no release.
export proc newest_complete(site: sync_locked.Site, tool: Str, repository: Str, prefix: Str, names: List[Str]) -> Result[Choice, Error] {
  let tags = release_tags(f"https://github.com/{repository}/releases.atom", prefix, "")?
  var examined: List[Str] = []
  var newest_lists: List[Str] = []
  for tag in tags {
    if examined.len() >= RELEASE_CANDIDATES { break }
    examined = examined.push(tag)
    let base = f"https://github.com/{repository}/releases/download/{tag}"
    let listed = listed_names(read_text(f"{base}/SHA256SUMS")?)
    if examined.len() == 1 { newest_lists = listed }
    if publishes(base, listed, names)? {
      if examined.len() > 1 { report_fallback(site, tool, names[0], examined[0], tag, if newest_lists.len() > 0 { "not in its SHA256SUMS" } else { "not published" }) }
      return Ok(Choice(tag: tag, examined: examined))
    }
  }
  Ok(Choice(tag: "", examined: examined))
}

## Why no examined release publishes `asset` for this host, naming the platform and the releases.
export pure unavailable(site: sync_locked.Site, asset: Str, choice: Choice) -> Str {
  f"{asset} is not available for {site.platform}/{site.triple.split("-")[0]} in the newest {choice.examined.len()} release(s): {choice.examined.join(separator: ", ")}"
}

## What a pinned release does publish, for the message that refuses it when its asset is missing.
export proc holds(base: Str) -> Str {
  let listed = match read_text(f"{base}/SHA256SUMS") {
    Ok(sums) => listed_names(sums)
    Err(_) => { return "its SHA256SUMS could not be read" }
  }
  if listed.len() == 0 { return "it publishes no SHA256SUMS" }
  f"its SHA256SUMS lists {listed.join(separator: ", ")}"
}

## Release tags from a GitHub Atom feed, newest update first, filtered by prefix.
## A feed that could not be read is an error, not an empty feed.
export proc release_tags(feed_url: Str, prefix: Str, exclude_prefix: Str) -> Result[List[Str], Error] {
  feed_tags(read_text(feed_url)?, prefix, exclude_prefix)
}

# The release tags in the text of an Atom feed.
proc feed_tags(text: Str, prefix: Str, exclude_prefix: Str) -> Result[List[Str], Error] {
  let entry = regex.compile("(?s)<entry>.*?</entry>")?
  let updated = regex.compile("<updated>([^<]+)</updated>")?
  let link = regex.compile("releases/tag/([^\"']+)\"")?
  var keyed: List[Str] = []
  var tags: Map[Str] = {}
  var index = 0
  for item in entry.find(text) {
    let stamp = updated.captures(item.text)
    let named = link.captures(item.text)
    if stamp.len() < 2 or named.len() < 2 { continue }
    let name = named[1]
    if prefix != "" and !name.starts_with(prefix) { continue }
    if exclude_prefix != "" and name.starts_with(exclude_prefix) { continue }
    let key = f"{stamp[1]}\t{999999 - index}"
    keyed = keyed.push(key)
    tags = tags.set(key, name)
    index += 1
  }
  let ordered = keyed |> sort
  var newest: List[Str] = []
  var position = ordered.len()
  while position > 0 {
    position -= 1
    newest = newest.push(tags.get(ordered[position])?)
  }
  Ok(newest)
}

pure int_parts(value: Str) -> List[Int] {
  [if part != "" and part.delete("0123456789") == "" { part.parse_int() ?? 0 } else { 0 } for part in value.split(".")]
}

## Whether one dotted version is at least another; a part that is not a number counts as 0.
export pure version_at_least(have: Str, need: Str) -> Bool {
  var left = int_parts(have)
  var right = int_parts(need)
  while left.len() < right.len() { left = left.push(0) }
  while right.len() < left.len() { right = right.push(0) }
  var index = 0
  while index < left.len() {
    if left[index] != right[index] { return left[index] > right[index] }
    index += 1
  }
  true
}

## The highest `vX.Y.Z` tag in the text of an Atom feed, or empty when it lists none. A feed orders releases by date, so its first entry can be a prerelease or a backport to an older line.
export proc newest_stable(feed: Str) -> Result[Str, Error] {
  let stable = regex.compile("^v[0-9]+\\.[0-9]+\\.[0-9]+$")?
  var newest = ""
  for tag in feed_tags(feed, "v", "")? {
    if stable.matches(tag) and (newest == "" or !version_at_least(newest[1..], tag[1..])) { newest = tag }
  }
  Ok(newest)
}

## Whether any archive member is absolute or climbs out with `..`.
export pure archive_paths_bad(names: List[Str]) -> Bool {
  [name for name in names if name.starts_with("/") or ".." in name.split("/")].len() > 0
}

## Stream one pinned asset into `dest`, refusing with Python's `download failed` text when the bytes do not match.
export proc download_pinned(name: Str, url: Str, size: Int?, sha256: Str, dest: Path) -> Result[Unit, Error] {
  let limit = if let pinned = size { pinned + 1 } else { 4294967296 }
  let reason = match sync_fetch.download(url, limit, dest) {
    Ok(_) => {
      if let pinned = size {
        let served = fs.stat(dest)?.size
        if served > pinned {
          f"{name}: {url} served more than the pinned {pinned} bytes"
        } else if served != pinned {
          f"{name}: {url} served {served} bytes, pinned {pinned}"
        } else {
          let digest = hash.sha256(dest)?.hex()
          if digest != sha256 {
            f"{name}: {url} served sha256 {digest}, pinned {sha256}"
          } else {
            return Ok()
          }
        }
      } else {
        let digest = hash.sha256(dest)?.hex()
        if digest != sha256 {
          f"{name}: {url} served sha256 {digest}, pinned {sha256}"
        } else {
          return Ok()
        }
      }
    }
    Err(failure) => f"{name}: {url}: {failure.message}"
  }
  Err(sync_locked.InstallError.Skip(f"download failed: {name}: no URL served the pinned bytes: {reason}"))
}
