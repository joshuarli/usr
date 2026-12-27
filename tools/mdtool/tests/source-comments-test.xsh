use source_comments

type Case = {file: Str, source: Str, expected: Str}

const cases: List[Case] = [
  {
    file: "c0.rs",
    source: "let a = r##\"// no\"## ; // yes\nlet b = br#\"x\"#; // after\nfn f<'a>(x: &'a str) {} // lifetime\nlet c = '\"'; // quote\nlet d = '\\u{41}'; /* block\nspans */ let e = \"a // b\nc\"; // tail\n",
    expected: "[{\"line\":1,\"text\":\" yes\"},{\"line\":2,\"text\":\" after\"},{\"line\":3,\"text\":\" lifetime\"},{\"line\":4,\"text\":\" quote\"},{\"line\":5,\"text\":\" block\\nspans \"},{\"line\":7,\"text\":\" tail\"}]",
  },
  {
    file: "c1.rs",
    source: "let x = \"unterminated \\\"\n// real\n/* open",
    expected: "[]",
  },
  {
    file: "c2.c",
    source: "char c = '/'; // one\nconst char *s = \"/* no */\"; /* two */\n/*/ three */\n/**/ // four",
    expected: "[{\"line\":1,\"text\":\" one\"},{\"line\":2,\"text\":\" two \"},{\"line\":3,\"text\":\"/ three \"},{\"line\":4,\"text\":\"\"},{\"line\":4,\"text\":\" four\"}]",
  },
  {
    file: "c3.go",
    source: "x := `a // b\n// c` // d\ny := '\\'' // e",
    expected: "[{\"line\":2,\"text\":\" d\"},{\"line\":3,\"text\":\" e\"}]",
  },
  {
    file: "c4.py",
    source: "\"\"\"doc # no\"\"\"  # one\ns = 'it\\'s # no'  # two\nt = \"a\" \"\" \"\"\"x\n# no\n\"\"\" # three\nu = `a # no` # four",
    expected: "[{\"line\":1,\"text\":\" one\"},{\"line\":2,\"text\":\" two\"},{\"line\":5,\"text\":\" three\"},{\"line\":6,\"text\":\" four\"}]",
  },
  {
    file: "c5.sh",
    source: "echo don't # one\necho \"a # no\nb\" # two\necho 'x # no' # three",
    expected: "[{\"line\":1,\"text\":\" one\"},{\"line\":3,\"text\":\" two\"},{\"line\":4,\"text\":\" three\"}]",
  },
  {
    file: "c6.yaml",
    source: "key: don't # one\nother: 'a # no' # two\nx: \"unterminated\n# three",
    expected: "[{\"line\":1,\"text\":\" one\"},{\"line\":2,\"text\":\" two\"},{\"line\":4,\"text\":\" three\"}]",
  },
  {
    file: "c7.sql",
    source: "select 'a -- no' -- one\n-- two\nselect \"x\"\" -- no\" -- three",
    expected: "[{\"line\":1,\"text\":\" one\"},{\"line\":2,\"text\":\" two\"},{\"line\":3,\"text\":\" three\"}]",
  },
  {
    file: "c8.html",
    source: "<p>a</p><!-- one -->\n<!---->\n<!-->\n<p>'x <!-- no'</p> <!-- two",
    expected: "[{\"line\":1,\"text\":\" one \"},{\"line\":2,\"text\":\"\"},{\"line\":3,\"text\":\">\\n<p>'x <!-- no'</p> <!-- two\"}]",
  },
  {
    file: "c9.js",
    source: "const a = `x // no\n` // one\nconst b = 'it // no' /* two */\nconst c = \"\\\" // no\" // three",
    expected: "[{\"line\":2,\"text\":\" one\"},{\"line\":3,\"text\":\" two \"},{\"line\":4,\"text\":\" three\"}]",
  },
  {
    file: "c10.lua",
    source: "local s = 'a' -- one\nlocal t = \"b -- no\" -- two",
    expected: "[{\"line\":1,\"text\":\" one\"},{\"line\":2,\"text\":\" two\"}]",
  },
  {
    file: "c11.toml",
    source: "a = \"x # no\" # one\nb = 'don' # two\r\nc = \"\"\"\n# no\n\"\"\" # three",
    expected: "[{\"line\":1,\"text\":\" one\"},{\"line\":2,\"text\":\" two\\r\"},{\"line\":5,\"text\":\" three\"}]",
  },
]

for item in cases {
  let actual = json.encode(source_comments.comments(item.file, item.source)?)?
  assert actual == item.expected
}

const line = "let a = \"s\"; // note\n"
let scale = source_comments.comments("big.rs", line.repeat(100000)?)?
assert scale.len() == 100000
assert scale[-1].line == 100000
assert scale[-1].text == " note"
print "mdtool source comments passed"
