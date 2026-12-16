use reference_audit as refs
use reference_paths as paths

let context: refs.Context = {
  paths: paths.index(["docs/run.md", "docs/readme.md", "scripts/existing.sh", "Makefile", "Cargo.toml", "package.json"], []),
  commands: {
    has_makefile: true, make_targets: {good: true}, has_package: true,
    scripts: {lint: true}, runnable: {}, cargo_packages: {local: true},
  },
  foreign_skill: false, reader_page: false, own_origin: "our/repo",
}
let body = "Run `docs/missing.md` then `make bad` and `./scripts/missing.sh`.\nCreate `docs/create.md`.\nOther repo: `docs/upstream.md`\n\n```sh\nsh scripts/live.sh\ncargo test -p absent\n```\n"
let plan = refs.prepare("docs/run.md", body, context)
assert "scripts/live.sh" in plan.disk_candidates and "docs/scripts/live.sh" in plan.disk_candidates
let done = refs.finish(plan, {"scripts/live.sh": true})
assert [f"{row.code} {row.severity} {row.line}:{row.col} {row.target}" for row in done] == [
  "R001 warn 1:5 docs/missing.md",
  "R002 warn 1:28 bad",
  "R004 warn 1:43 scripts/missing.sh",
  "R001 note 2:8 docs/create.md",
  "R001 note 3:13 docs/upstream.md",
  "R003 note 7:1 absent",
]
assert done[3].message == "repo path is not tracked; the text has the reader create it"
assert done[4].message == "repo path is not tracked; the line names another repo"
assert done[5].message == "cargo package is not declared; the text says it runs in another repo"
print "mdtool reference audit passed"

