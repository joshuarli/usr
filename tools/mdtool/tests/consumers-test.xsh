use consumer_findings as consumers

proc main() -> Unit {
  let source_files = ["src/a.rs", "src/b.go", "src/c.js", "pkg/settings.yaml", "pkg/pyproject.toml", "src/names.txt", "src/ignored.rs", "docs/guide.md", "manual/guide.md", "docs/usage.rst", "README.md", "LICENSE.md"]
  let selected = ["docs/guide.md", "docs/usage.rst", "README.md", "LICENSE.md"]
  let content: Map[Str, Str] = {
    "src/a.rs": "é include_str!(\"../docs/guide.md\");\nlet p = \"docs/guide.md\";\ninclude_str!(\"../docs/guide.md\");",
    "src/b.go": "//go:embed ../docs/usage.rst",
    "src/c.js": "loadDoc(\"usage.rst\");\nlet useless = \"guide.md\";\nlet p = \"docs/guide.md\"; let q = \"docs/guide.md\";\n",
    "pkg/settings.yaml": "entry: README.md",
    "pkg/pyproject.toml": "readme = \"../README.md\"",
    "src/names.txt": "open(\"guide.md\"); open(\"manual/guide.md\"); open(\"../LICENSE.md\")",
    "src/ignored.rs": "include_str!(\"README.MD\")",
    "docs/guide.md": "include_str!(\"README.md\")",
    "manual/guide.md": "# other",
    "docs/usage.rst": "Usage",
    "README.md": "# readme",
    "LICENSE.md": "# license",
  }
  let actual = consumers.findings(selected, source_files, content)
  let pairs = [f"{row.file}:{row.line}:{row.col} {row.code} {row.target}" for row in actual]
  assert pairs == [
    "src/a.rs:1:17 C001 docs/guide.md",
    "src/a.rs:3:15 C001 docs/guide.md",
    "src/b.go:1:12 C001 docs/usage.rst",
    "src/c.js:1:10 C002 docs/usage.rst (name only)",
    "src/c.js:3:10 C003 docs/guide.md",
    "pkg/settings.yaml:1:8 C003 README.md",
    "pkg/pyproject.toml:1:11 C003 README.md",
  ]
  assert [row.severity for row in actual] == ["warn", "warn", "warn", "warn", "note", "note", "note"]
  print "mdtool consumer findings passed"
}
