use reference_commands as commands
use reference_spans as refs
use markdown_links as links

let intent: commands.Inventory = {
  has_makefile: true,
  make_targets: {check: true},
  has_package: true,
  scripts: {lint: true, test: true},
  runnable: {vitest: true},
  cargo_packages: {local: true},
}
let source = "`make -j 2 check absent && npm run lnit ; cargo test -p local -p absent`\n" +
  "`npm run --if-present absent` `pnpm vitest` `yarn workspace a run absent`\n" +
  "`make -C elsewhere absent` `bun run ./absent.ts` `npm -w workspace test`"
proc observe(source: Str, intent: commands.Inventory) -> List[links.Finding] {
  var seen: List[links.Finding] = []
  let parsed = refs.scan(source, false)
  for span in parsed {
    let hits = commands.findings("docs/test.md", span, false, intent)
    seen += hits
  }
  seen
}

let seen = observe(source, intent)
assert [f"{row.code} {row.line}:{row.col} {row.target}" for row in seen] == [
  "R002 1:1 absent",
  "R006 1:1 npm lnit",
  "R003 1:1 absent",
  "R006 2:45 yarn absent",
]
assert seen[1].message == "package.json script is not declared; did you mean lint?"
let shell = refs.scan("```sh\nsudo env FOO=2 make absent # cargo test -p ignored\n```", false)[0]
let foreign = commands.findings("docs/test.md", shell, true, intent)
assert foreign.len() == 1 and foreign[0].code == "R002"
assert foreign[0].severity == "note" and foreign[0].message == "make target is not declared; the skill may run in another repo"
print "mdtool reference command findings passed"
