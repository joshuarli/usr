##! Print sync_auth's login lines for test_xsh_auth.py as one JSON list.

use sync_auth
use sync_links

let lines = sync_auth.login_lines(Path(args[0]), sync_links.read_switches(Path(args[1]))?)?
let text = json.encode([{name: line.name, state: line.state, detail: line.detail} for line in lines])?
print $text
