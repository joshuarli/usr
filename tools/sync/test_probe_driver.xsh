##! Probe each URL argument through sync_fetch.probe and print one line per URL for test_xsh_tools_bundles.xsh: `ok STATUS BODY_BYTES ETAG` or `err MESSAGE`.

use sync_fetch

for url in args {
  match sync_fetch.probe(url) {
    Ok(response) => print f"ok {response.status} {response.body.len()} {response.etag}"
    Err(failure) => print f"err {failure.message}"
  }
}
