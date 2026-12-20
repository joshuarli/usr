use metadata

let m = metadata.decode(r"""{"version":1,"sphinx":[{"source":"docs","root_doc":"start","suffixes":[".rst",".md"],"exclude":["_build","drafts/**"],"extensions":["myst_parser"],"autosectionlabel_prefix_document":true}],"docstrings":[{"path":"pkg/a.py","line":4,"text":"See docs/start.rst section 2."}]}""")?
assert m.sphinx.len() == 1
assert m.sphinx[0].source == "docs"
assert m.sphinx[0].root_doc == "start"
assert m.sphinx[0].suffixes == [".rst", ".md"]
assert m.sphinx[0].exclude == ["_build", "drafts/**"]
assert m.sphinx[0].extensions == ["myst_parser"]
assert m.sphinx[0].autosectionlabel_prefix_document
assert m.docstrings.len() == 1
assert m.docstrings[0].path == "pkg/a.py"
assert m.docstrings[0].line == 4
assert m.docstrings[0].text == "See docs/start.rst section 2."
let minimal = metadata.decode(r"""{"version":1}""")?
assert minimal == metadata.empty()
let defaults = metadata.decode(r"""{"version":1,"sphinx":[{"source":"."}]}""")?
assert defaults.sphinx[0].suffixes == [".rst"]
assert defaults.sphinx[0].root_doc == "index"
assert metadata.decode(r"""{"version":1,"records":["docs/log.md","docs/history"]}""")?.records == ["docs/log.md", "docs/history"]
for invalid in [
  "{",
  r"""{"version":true}""",
  r"""{"version":2}""",
  r"""{"version":1,"conf.py":"raise RuntimeError()"}""",
  r"""{"version":1,"sphinx":{}}""",
  r"""{"version":1,"sphinx":[{"source":"../outside"}]}""",
  r"""{"version":1,"sphinx":[{"source":"a//b"}]}""",
  r"""{"version":1,"sphinx":[{"source":"a","root_doc":"../index"}]}""",
  r"""{"version":1,"sphinx":[{"source":"docs"},{"source":"docs"}]}""",
  r"""{"version":1,"sphinx":[{"source":"docs","suffixes":["/rst"]}]}""",
  r"""{"version":1,"records":["../log.md"]}""",
  r"""{"version":1,"docstrings":[{"path":"pkg/a.py","line":0,"text":"Section 2"}]}""",
  r"""{"version":1,"docstrings":[{"path":"/pkg/a.py","line":1,"text":"Section 2"}]}""",
  r"""{"version":1,"docstrings":[{"path":"a.py","line":1,"text":"first"},{"path":"a.py","line":1,"text":"second"}]}""",
] {
  assert metadata.decode(invalid) is Err(_), invalid
}
print "mdtool metadata contract passed"
