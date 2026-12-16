use markdown_references as refs

let text = "[text][ STRASSE ] [missing][Some   Name] [x][] [short] [bad][unknown]\n\n" +
  "[straße]: old.md\n[STRASSE]: new.md\n[x]: <nested/seen.md>\n[unused]:\n  <unused.md> 'title'\n" +
  "[short]: seen.md\n[multi line]: multi.md\n\n[multi\nline]\n" +
  "\u{60}[not][inside-code]\u{60}\n\n" +
  "    [not][indented]\n\n~~~md\n[not][fenced]\n~~~"
let scan = refs.scan("index.md", text)
assert [f"{row.line}:{row.col} {row.target}" for row in scan.missing] == [
  "1:19 some name",
  "1:56 unknown",
]
assert [f"{row.line}:{row.col} {row.target}" for row in scan.unused] == ["6:1 unused"]
assert [row.target for row in scan.targets] == [
  "new.md", "nested/seen.md", "seen.md", "old.md", "new.md", "nested/seen.md", "unused.md", "seen.md", "multi.md",
]
print "mdtool Markdown reference scan passed"
