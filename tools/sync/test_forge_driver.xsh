##! Run one sync fetch against the offline fixture map for test_xsh_tools_node.xsh and print one line.
##! `feed URL` prints `ok TAG...` for sync_release.release_tags, `newest URL` the highest stable tag of the feed fetch_text reads, `fetch URL` `ok BODY` for sync_fetch.get, `https URL DEST` `ok BODY` for sync_fetch.download_https, and `pinned URL DEST SHA256` `ok` for sync_release.download_pinned; each failure prints `err MESSAGE`.

use sync_fetch
use sync_release

proc feed(url: Str) {
  match sync_release.release_tags(url, "v", "") {
    Ok(tags) => print f"ok {tags.join(separator: " ")}"
    Err(failure) => print f"err {failure.message}"
  }
}

proc newest(url: Str) {
  match sync_release.newest_stable(sync_release.fetch_text(url)) {
    Ok(tag) => print f"ok {tag}"
    Err(failure) => print f"err {failure.message}"
  }
}

proc fetch(url: Str) {
  match sync_fetch.get(url, 1048576) {
    Ok(response) => print f"ok {response.body.utf8() ?? ""}"
    Err(failure) => print f"err {failure.message}"
  }
}

proc pinned(url: Str, dest: Path, sha256: Str) {
  match sync_release.download_pinned("asset", url, null, sha256, dest) {
    Ok(_) => print "ok"
    Err(failure) => print f"err {failure.message}"
  }
}

proc https(url: Str, dest: Path) {
  match sync_fetch.download_https(url, 1048576, dest, 20s, 10s) {
    Ok(_) => print f"ok {dest.read_text() ?? ""}"
    Err(failure) => print f"err {failure.message}"
  }
}

match args[0] {
  "feed" => feed(args[1])
  "newest" => newest(args[1])
  "fetch" => fetch(args[1])
  "https" => https(args[1], Path(args[2]))
  else => pinned(args[1], Path(args[2]), args[3])
}
