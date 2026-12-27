##! In-process mdtool smoke checks. No checkout, subprocesses, or test runner.

use markdown_anchors as markdown
use markdown_links as links
use rst_anchors as rst
use rst_references as references
use duplicate_blocks as duplicates
use metadata
use cli_options

type Check = {name: Str, ok: Bool}

proc checks() -> List[Check] {
  let md = markdown.scan("# Repeat\n# Repeat\n~~~\n# Not a heading\n~~~\n", false, "")
  let rst_source = "Heading\n=======\n\nSee missing_.\n\n.. _unused: https://example.invalid/\n"
  let rst_doc = rst.headings(rst_source)
  let rst_refs = references.check("guide.rst", rst.scan(rst_source).clean, [row.title for row in rst_doc.headings])
  let paragraph = [f"word{i}" for i in range(0, 45)].join(" ")
  let dups = duplicates.findings(["a.md", "b.md", "LICENSE.md"],
    {"a.md": paragraph, "b.md": paragraph, "LICENSE.md": paragraph}, false)
  let config = metadata.decode(r"""{"version":1,"sphinx":[{"source":"docs"}]}""")
  let config_defaults = if let Ok(value) = config {
    value.sphinx.len() == 1 and value.sphinx[0].root_doc == "index" and value.sphinx[0].suffixes == [".rst"]
  } else { false }
  let parsed = cli_options.parse(["--quiet", "dups", "--code", "--", "-example.md"])
  let argument_boundary = if let Ok(value) = parsed {
    value.command == "dups" and value.quiet and value.code and value.paths == ["-example.md"]
  } else { false }
  [
    {name: "Markdown heading order and fenced-code exclusion",
      ok: [f"{row.line}:{row.slug}" for row in md.headings] == ["1:repeat", "2:repeat-1"]},
    {name: "RST heading discovery",
      ok: [f"{row.line}:{row.slug}" for row in rst_doc.headings] == ["1:heading"]},
    {name: "Missing and unused generic RST references",
      ok: [f"{row.code}:{row.line}:{row.col}:{row.target}" for row in rst_refs] == ["L005:4:5:missing", "L006:6:1:unused"]},
    {name: "Relative link normalization and checkout boundary",
      ok: links.normalized("docs/start.md", "../README.md") == "README.md" and links.normalized("docs/start.md", "../../secret") == null},
    {name: "Duplicate reporting and legal-file exclusion",
      ok: [f"{row.code}:{row.file}:{row.target}" for row in dups] == ["D001:a.md:b.md:1-1"]},
    {name: "Sphinx defaults and metadata rejection",
      ok: config_defaults and metadata.decode(r"""{"version":1,"sphinx":[{"source":"../outside"}]}""") is Err(_)},
    {name: "Shared CLI option boundary", ok: argument_boundary},
  ]
}

## Return 1 on a failed native smoke check, otherwise 0. This is not the CI suite.
export proc smoke() -> Int {
  let rows = checks()
  let failures = [row.name for row in rows if !row.ok]
  for name in failures { eprint f"mdtool selftest: FAIL {name}" }
  let passed = rows.len() - failures.len()
  eprint f"mdtool selftest: {passed}/{rows.len()} checks passed"
  if failures.is_empty() { 0 } else { 1 }
}
