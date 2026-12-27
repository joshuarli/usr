use reference_spans as refs

let markdown = "é中 `docs/path.md` and ``wrap ` literal``\n" +
  "    `indented-code`\n\n" +
  "Use this in another repo.\n\n" +
  "~~~console\ncaptured output\n$ make run\n% cargo test -p target\n~~~\n\n" +
  "`across\none newline`\n\n" +
  "`cannot\n\ncross blanks`\n\n" +
  "```{bash}\n echo tool\n```\n"
let seen = refs.scan(markdown, false)
let expected: List[refs.Span] = [
  {line: 1, col: 3, text: "docs/path.md", shell: false, elsewhere: null},
  {line: 1, col: 22, text: "wrap ` literal", shell: false, elsewhere: null},
  {line: 12, col: 0, text: "across one newline", shell: false, elsewhere: null},
  {line: 8, col: 2, text: "make run", shell: true, elsewhere: "the text says it runs in another repo"},
  {line: 9, col: 2, text: "cargo test -p target", shell: true, elsewhere: "the text says it runs in another repo"},
  {line: 20, col: 0, text: " echo tool", shell: true, elsewhere: null},
]
assert seen == expected
let items = "- run `a '\\`x\\`'` twice\n- see `docs/after.md` now\n1. and `docs/last.md`\n"
assert [span.text for span in refs.scan(items, false)][-2..] == ["docs/after.md", "docs/last.md"]
let restructured = "é ``docs/path.md``\n\n.. code-block:: sh\n\n   echo tool\n\n.. code-block:: text\n\n   echo no\n"
let expected_rst: List[refs.Span] = [
  {line: 1, col: 2, text: "docs/path.md", shell: false, elsewhere: null},
  {line: 5, col: 3, text: "echo tool", shell: true, elsewhere: null},
]
assert refs.scan(restructured, true) == expected_rst
print "mdtool reference spans passed"
