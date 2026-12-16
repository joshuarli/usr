##! Native router contract without reading a repository.
use router
let docs: Map[Str] = {
  "AGENTS.md": "# Router\n\n[guide](docs/guide.md)\n[gone](docs/gone.md)\n[tracked](docs/tracked.md)\n",
  "README.rst": "Testing\n=======\n",
  "docs/guide.md": "# Short\n",
  "docs/lost.md": "# Independently unlinked\n",
  "docs/site/lost.md": "# Inside site\n",
  "docs/NEWS.md": "# Excluded\n",
}
let found = router.findings(docs.keys() |> sort(), docs, ["docs/tracked.md"], ["docs/site"], 2)
assert [item.code for item in found] == ["T002", "T004", "T001", "T001", "T005", "T003"]
assert [item.target for item in found] == ["5", "docs/gone.md", "docs/site/", "docs/lost.md", "docs/guide.md", "Testing"]
assert router.findings([], {}, [], [], 150)[0].code == "T000"
let masked = "# Root\n\n``\n## Code-only heading\n" + [ "body" for _i in range(0, 35)].join("\n") + "\n``"
assert router.findings(["AGENTS.md"], {"AGENTS.md": masked}, [], [], 150).is_empty()
let llms = router.findings(["AGENTS.md", "docs/.md", "docs/llms.txt"], {"AGENTS.md": "[LLMs](docs/llms.txt)", "docs/.md": "# Ignored", "docs/llms.txt": "short"}, [], [], 150)
assert [item.target for item in llms] == ["docs/llms.txt"]
print "mdtool router policy passed"
