##! Fetch each URL argument through sync_fetch.get and print one line per URL for test_xsh_tools_node.xsh: `ok STATUS` or `err MESSAGE`.

use sync_fetch

for url in args {
  match sync_fetch.get(url, 1048576) {
    Ok(response) => print f"ok {response.status}"
    Err(failure) => print f"err {failure.message}"
  }
}
