use policy_data as data
use policy_fixture as fixture

let source = fs.cwd()?
let policy = data.policy_for(data.parse_switches(Path(args[1]).read_text()?)?)
for path in fixture.populate(source, Path(args[0]), policy)? { print $path }
