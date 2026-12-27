##! Install tools pinned in a tools lock and print each one's program directory, one per line.
##! Usage: sync_tool_install.xsh TOOL... --lock PATH [--cache PATH] [--target TRIPLE]

use sync_fetch
use tool_install

proc fetch(url: Str, size: Int, dest: Path) -> Result[Unit, Error] {
  sync_fetch.download(url, size + 1, dest)
}

let options = tool_install.parse_options(args, "install")?
match tool_install.install_selected(options, fetch) {
  Ok(_) => { exit 0 }
  Err(failure) => {
    eprint f"sync_tool_install: {failure.message}"
    exit 1
  }
}
