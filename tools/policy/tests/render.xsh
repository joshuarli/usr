use policy_data as data
use policy_fixture as fixture

let source = fs.cwd()?
let config = Path(args[1]).read_text()?
let policy = data.policy_for(data.parse_switches(config)?, data.parse_route_order(config)?)
for path in fixture.populate(source, Path(args[0]), policy)? { print $path }
