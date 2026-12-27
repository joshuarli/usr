use duplicate_blocks as duplicates

let paragraph = [f"word{i}" for i in range(0, 45)].join(" ")
let table = "| Name | Kind | Purpose |\n|---|---|---|\n| One | file | state |\n| Two | file | state |\n"
let fenced = "```text\n" + paragraph + "\n```"
let content: Map[Str, Str] = {
  "a.md": paragraph + "\n\n" + table + "\n" + fenced,
  "b.md": paragraph + "\n\n" + table + "\n" + fenced,
  "c.md": paragraph,
  "d.md": [f"other{i}" for i in range(0, 45)].join(" "),
}
let files = ["a.md", "b.md", "c.md", "d.md"]
let ordinary = duplicates.findings(files, content, false)
assert [f"{row.file}:{row.line}={row.target}" for row in ordinary] == ["a.md:1=b.md:1-1, c.md:1-1", "a.md:3=b.md:3-6"]
let code = duplicates.findings(files, content, true)
assert [f"{row.file}:{row.line}={row.target}" for row in code] == ["a.md:1=a.md:8-10, b.md:1-1, b.md:8-10 (+1 more)", "a.md:3=b.md:3-6"]
let copies = duplicates.findings(
  ["f.md", "e.md", "d.md", "c.md", "b.md", "a.md", "LICENSE.md", "NEWS.md", "generated.md"],
  {"a.md": paragraph, "b.md": paragraph, "c.md": paragraph, "d.md": paragraph, "e.md": paragraph, "f.md": paragraph,
   "LICENSE.md": paragraph, "NEWS.md": paragraph, "generated.md": "<!-- DO NOT EDIT -->\n\n" + paragraph},
  false,
)
assert copies == [{
  code: "D001", severity: "note", file: "f.md", line: 1, col: 1,
  target: "e.md:1-1, d.md:1-1, c.md:1-1 (+2 more)",
  message: "documentation blocks substantially overlap; 6 copies",
}]
let a = [f"token{i}" for i in range(0, 80)]
let b = [if i == 40 { "variant" } else { a[i] } for i in range(0, 80)]
let c = [if i == 20 or i == 60 { f"other{i}" } else { a[i] } for i in range(0, 80)]
let near = duplicates.findings(files[..3], {"a.md": a.join(" "), "b.md": b.join(" "), "c.md": c.join(" ")}, false)
assert [row.target for row in near] == ["b.md:1-1"]
let edge = [f"edge{i}" for i in range(0, 45)]
let kept = [if i == 3 { "swap" } else { edge[i] } for i in range(0, 45)]
let lost = [if i == 4 { "swap" } else { edge[i] } for i in range(0, 45)]
let boundary = duplicates.findings(["a.md", "b.md", "c.md"], {"a.md": edge.join(" "), "b.md": kept.join(" "), "c.md": lost.join(" ")}, false)
assert [f"{row.file}={row.target}" for row in boundary] == ["a.md=b.md:1-1"]
let rst = ".. code-block:: text\n\n   " + paragraph + "\n"
assert duplicates.findings(["a.rst", "b.rst"], {"a.rst": rst, "b.rst": rst}, false).is_empty()
assert duplicates.findings(["a.rst", "b.rst"], {"a.rst": rst, "b.rst": rst}, true).len() == 1
let unicode = [f"Élan_{i} ﬁle" for i in range(0, 45)].join(" ")
let decomposed = unicode.replace("Élan", with: "Élan")
let unicode_docs: Map[Str, Str] = {"a.md": unicode, "b.md": unicode, "c.md": decomposed, ".md": unicode}
let unicode_findings = duplicates.findings(["a.md", "b.md", "c.md", ".md"], unicode_docs, false)
assert [row.target for row in unicode_findings] == ["b.md:1-1"]
print "mdtool duplicate blocks passed"
