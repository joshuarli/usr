##! Drive sync_fleet from test_xsh_fleet.xsh with short limits so a timeout is observable; args are ROOT PULL_SECONDS SYNC_SECONDS then the `hosts` arguments.

use sync_fleet

let status = sync_fleet.hosts_within(Path(args[0]), args[3..], time.seconds(args[1].parse_int()?), time.seconds(args[2].parse_int()?))?
exit status
